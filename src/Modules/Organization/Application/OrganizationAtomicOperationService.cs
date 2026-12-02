using System;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.Organization.Domain;

namespace MDGsm.Organization.Application;

public enum OrganizationAtomicOperationStatus
{
    Committed = 1,
    Replayed = 2,
    IdempotencyConflict = 3,
    RetentionBlocked = 4
}

public sealed record OrganizationAtomicOperationResult(
    OrganizationAtomicOperationStatus Status,
    Guid? ResultId,
    OrganizationRetentionEvaluation? Retention,
    string? ReasonCode)
{
    public bool IsSuccess =>
        Status is OrganizationAtomicOperationStatus.Committed or OrganizationAtomicOperationStatus.Replayed;
}

/// <summary>
/// Coordinates one application operation across its owner-controlled persistence
/// participants. The callback receives the one transaction opened here; it must not
/// create, commit, roll back or dispose another transaction.
/// </summary>
public sealed class OrganizationAtomicOperationService
{
    private readonly IOrganizationUnitOfWork _unitOfWork;
    private readonly IOrganizationResourceIdempotencyStore _idempotency;
    private readonly IOrganizationRetentionPolicy _retention;
    private readonly IOrganizationHistoryWriter _history;

    public OrganizationAtomicOperationService(
        IOrganizationUnitOfWork unitOfWork,
        IOrganizationResourceIdempotencyStore idempotency,
        IOrganizationRetentionPolicy retention,
        IOrganizationHistoryWriter history)
    {
        _unitOfWork = unitOfWork ?? throw new ArgumentNullException(nameof(unitOfWork));
        _idempotency = idempotency ?? throw new ArgumentNullException(nameof(idempotency));
        _retention = retention ?? throw new ArgumentNullException(nameof(retention));
        _history = history ?? throw new ArgumentNullException(nameof(history));
    }

    /// <summary>
    /// Runs a resource mutation, its History event, the idempotency receipt and the
    /// Retention/Legal Hold preflight inside one transaction. When disposal authorization
    /// is required, the mutation is not invoked unless the policy explicitly returns
    /// CanDispose=true. The current policy always returns false by design.
    /// </summary>
    public async ValueTask<OrganizationAtomicOperationResult> ExecuteAsync(
        OrganizationRequestContext context,
        OrganizationResourceReference resource,
        string operationCode,
        string canonicalPayload,
        bool requiresDisposalAuthorization,
        Func<IOrganizationTransaction, CancellationToken, ValueTask<OrganizationHistoryRecord>> mutation,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(context);
        ArgumentNullException.ThrowIfNull(resource);
        ArgumentNullException.ThrowIfNull(mutation);

        if (string.IsNullOrWhiteSpace(context.IdempotencyKey))
            throw new ArgumentException("Atomic Organization operations require an idempotency key.", nameof(context));
        if (!IsCanonicalOperationCode(operationCode))
            throw new ArgumentException("Operation code must be lowercase dot-separated ASCII.", nameof(operationCode));
        if (string.IsNullOrWhiteSpace(canonicalPayload))
            throw new ArgumentException("Canonical command payload is required.", nameof(canonicalPayload));

        var fingerprint = Fingerprint(context, resource, operationCode, canonicalPayload);
        await using var transaction = await _unitOfWork.BeginAsync(cancellationToken);

        try
        {
            var prior = await _idempotency.FindAsync(
                resource, context.IdempotencyKey, transaction, cancellationToken);
            if (prior is not null)
            {
                await transaction.RollbackAsync(cancellationToken);
                return StringComparer.Ordinal.Equals(prior.Fingerprint, fingerprint)
                    ? new OrganizationAtomicOperationResult(
                        OrganizationAtomicOperationStatus.Replayed, prior.ResultId, null, null)
                    : new OrganizationAtomicOperationResult(
                        OrganizationAtomicOperationStatus.IdempotencyConflict, null, null,
                        "idempotency_payload_conflict");
            }

            // OrganizationRetentionPolicyService passes this exact transaction to both
            // PostgresOrganizationRetentionEvidenceReader and the Legal Hold policy/store.
            var retention = await _retention.EvaluateAsync(
                resource, context.RequestedAtUtc, transaction, cancellationToken);
            ArgumentNullException.ThrowIfNull(retention);

            if (requiresDisposalAuthorization && !retention.CanDispose)
            {
                await transaction.RollbackAsync(cancellationToken);
                return new OrganizationAtomicOperationResult(
                    OrganizationAtomicOperationStatus.RetentionBlocked,
                    null,
                    retention,
                    retention.ReasonCode);
            }

            var record = await mutation(transaction, cancellationToken);
            ArgumentNullException.ThrowIfNull(record);
            if (record.Resource != resource
                || !StringComparer.Ordinal.Equals(record.OperationCode, operationCode)
                || record.Actor != context.Actor
                || record.CorrelationId != context.CorrelationId
                || !StringComparer.Ordinal.Equals(record.IdempotencyKey, context.IdempotencyKey))
                throw new InvalidOperationException("Mutation History record does not match the atomic operation context.");

            await _history.AppendAsync(record, transaction, cancellationToken);
            await _idempotency.RecordAsync(
                resource, context.IdempotencyKey, fingerprint, record.EventId, transaction, cancellationToken);
            await transaction.CommitAsync(cancellationToken);

            return new OrganizationAtomicOperationResult(
                OrganizationAtomicOperationStatus.Committed, record.EventId, retention, null);
        }
        catch
        {
            await transaction.RollbackAsync(CancellationToken.None);
            throw;
        }
    }

    private static string Fingerprint(
        OrganizationRequestContext context,
        OrganizationResourceReference resource,
        string operationCode,
        string canonicalPayload)
    {
        var canonical = JsonSerializer.Serialize(new
        {
            operationCode,
            resourceKind = (short)resource.Kind,
            resourceId = resource.Id,
            actor = context.Actor.Value,
            expectedVersion = context.ExpectedVersion,
            payload = canonicalPayload.Trim()
        });
        return Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(canonical))).ToLowerInvariant();
    }

    private static bool IsCanonicalOperationCode(string value)
    {
        if (string.IsNullOrWhiteSpace(value)) return false;
        var segments = value.Split('.');
        return segments.Length >= 2 && segments.All(segment =>
            segment.Length > 0
            && segment[0] is >= 'a' and <= 'z'
            && segment.Skip(1).All(character =>
                character is >= 'a' and <= 'z' or >= '0' and <= '9'));
    }
}
