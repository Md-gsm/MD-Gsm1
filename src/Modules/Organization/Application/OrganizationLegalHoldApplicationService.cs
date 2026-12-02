using System;
using System.Collections.Generic;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.Organization.Domain;

namespace MDGsm.Organization.Application;

public enum OrganizationLegalHoldCommand
{
    Request = 1,
    Activate = 2,
    Reject = 3,
    RequestRelease = 4,
    Release = 5
}

public sealed record OrganizationLegalHoldIdempotencyRecord(string Fingerprint, Guid ResultId);

/// <summary>
/// The implementation must resolve exact approved IdentityAccess permissions and
/// current Product Owner / records-authority policy inside the supplied transaction.
/// Missing, unknown or unavailable policy must return Deny/Unavailable.
/// </summary>
public interface IOrganizationLegalHoldCommandAuthorizer
{
    ValueTask<OrganizationAuthorizationDecision> AuthorizeAsync(
        OrganizationRequestContext context,
        OrganizationLegalHoldCommand command,
        OrganizationResourceReference resource,
        IOrganizationTransaction transaction,
        CancellationToken cancellationToken);
}

/// <summary>Verifies authority evidence from its canonical source; never trusts client claims.</summary>
public interface IOrganizationLegalHoldEvidenceVerifier
{
    ValueTask<OrganizationLegalHoldAuthorityEvidence?> VerifyAsync(
        OrganizationRequestContext context,
        OrganizationResourceReference resource,
        string evidenceReference,
        IOrganizationTransaction transaction,
        CancellationToken cancellationToken);
}

/// <summary>
/// Repository must persist the aggregate snapshot and every immutable decision row
/// atomically in the supplied transaction. Decision rows have no update/delete path.
/// </summary>
public interface IOrganizationLegalHoldCaseRepository
{
    ValueTask<OrganizationLegalHoldCase?> GetAsync(
        Guid id,
        IOrganizationTransaction transaction,
        CancellationToken cancellationToken);

    ValueTask AddAsync(
        OrganizationLegalHoldCase hold,
        IOrganizationTransaction transaction,
        CancellationToken cancellationToken);

    ValueTask UpdateAsync(
        OrganizationLegalHoldCase hold,
        long expectedVersion,
        IOrganizationTransaction transaction,
        CancellationToken cancellationToken);
}

/// <summary>
/// Stores command fingerprints and results in the same transaction as the aggregate
/// transition, providing replay safety and changed-payload conflict detection.
/// </summary>
public interface IOrganizationLegalHoldIdempotencyStore
{
    ValueTask<OrganizationLegalHoldIdempotencyRecord?> FindAsync(
        OrganizationResourceReference resource,
        string idempotencyKey,
        IOrganizationTransaction transaction,
        CancellationToken cancellationToken);

    ValueTask RecordAsync(
        OrganizationResourceReference resource,
        string idempotencyKey,
        string fingerprint,
        Guid resultId,
        IOrganizationTransaction transaction,
        CancellationToken cancellationToken);
}

/// <summary>
/// Transactional Legal Hold command orchestration. This service is not host-registered
/// until the exact permission matrix, legal authority verifier and PostgreSQL adapters
/// are available; absent dependencies therefore cannot become an implicit Allow.
/// </summary>
public sealed class OrganizationLegalHoldApplicationService
{
    private readonly IOrganizationUnitOfWork _unitOfWork;
    private readonly IOrganizationLegalHoldCommandAuthorizer _authorizer;
    private readonly IOrganizationLegalHoldEvidenceVerifier _evidenceVerifier;
    private readonly IOrganizationLegalHoldCaseRepository _repository;
    private readonly IOrganizationLegalHoldIdempotencyStore _idempotency;

    public OrganizationLegalHoldApplicationService(
        IOrganizationUnitOfWork unitOfWork,
        IOrganizationLegalHoldCommandAuthorizer authorizer,
        IOrganizationLegalHoldEvidenceVerifier evidenceVerifier,
        IOrganizationLegalHoldCaseRepository repository,
        IOrganizationLegalHoldIdempotencyStore idempotency)
    {
        _unitOfWork = unitOfWork ?? throw new ArgumentNullException(nameof(unitOfWork));
        _authorizer = authorizer ?? throw new ArgumentNullException(nameof(authorizer));
        _evidenceVerifier = evidenceVerifier ?? throw new ArgumentNullException(nameof(evidenceVerifier));
        _repository = repository ?? throw new ArgumentNullException(nameof(repository));
        _idempotency = idempotency ?? throw new ArgumentNullException(nameof(idempotency));
    }

    public ValueTask<OrganizationOperationResult<Guid>> RequestAsync(
        OrganizationRequestContext context,
        Guid holdId,
        OrganizationResourceReference resource,
        string reason,
        string requestEvidenceReference,
        CancellationToken cancellationToken) =>
        ExecuteAsync(context, OrganizationLegalHoldCommand.Request, resource,
            Fingerprint(OrganizationLegalHoldCommand.Request, context, holdId, resource, reason, requestEvidenceReference),
            async tx =>
            {
                var hold = OrganizationLegalHoldCase.Request(holdId, resource, context.Actor, reason,
                    requestEvidenceReference, context.IdempotencyKey!, context.RequestedAtUtc);
                await _repository.AddAsync(hold, tx, cancellationToken);
                return hold.Id;
            }, cancellationToken);

    public ValueTask<OrganizationOperationResult<Guid>> ActivateAsync(
        OrganizationRequestContext context,
        Guid holdId,
        string authorityEvidenceReference,
        string reason,
        CancellationToken cancellationToken) =>
        TransitionAsync(context, OrganizationLegalHoldCommand.Activate, holdId, authorityEvidenceReference, reason,
            (hold, evidence) => { hold.Activate(evidence, context.Actor, reason, context.RequestedAtUtc, RequireVersion(context)); return Task.CompletedTask; },
            cancellationToken);

    public ValueTask<OrganizationOperationResult<Guid>> RejectAsync(
        OrganizationRequestContext context,
        Guid holdId,
        string authorityEvidenceReference,
        string reason,
        CancellationToken cancellationToken) =>
        TransitionAsync(context, OrganizationLegalHoldCommand.Reject, holdId, authorityEvidenceReference, reason,
            (hold, evidence) => { hold.Reject(evidence, context.Actor, reason, context.RequestedAtUtc, RequireVersion(context)); return Task.CompletedTask; },
            cancellationToken);

    public ValueTask<OrganizationOperationResult<Guid>> RequestReleaseAsync(
        OrganizationRequestContext context,
        Guid holdId,
        string evidenceReference,
        string reason,
        CancellationToken cancellationToken) =>
        ExecuteForExistingAsync(context, OrganizationLegalHoldCommand.RequestRelease, holdId, evidenceReference, reason,
            async (hold, tx) =>
            {
                var expected = RequireVersion(context);
                hold.RequestRelease(context.Actor, reason, evidenceReference, context.RequestedAtUtc, expected);
                await _repository.UpdateAsync(hold, expected, tx, cancellationToken);
                return hold.Id;
            }, cancellationToken);

    public ValueTask<OrganizationOperationResult<Guid>> ReleaseAsync(
        OrganizationRequestContext context,
        Guid holdId,
        string authorityEvidenceReference,
        string reason,
        CancellationToken cancellationToken) =>
        TransitionAsync(context, OrganizationLegalHoldCommand.Release, holdId, authorityEvidenceReference, reason,
            (hold, evidence) => { hold.Release(evidence, context.Actor, reason, context.RequestedAtUtc, RequireVersion(context)); return Task.CompletedTask; },
            cancellationToken);

    private ValueTask<OrganizationOperationResult<Guid>> TransitionAsync(
        OrganizationRequestContext context,
        OrganizationLegalHoldCommand command,
        Guid holdId,
        string evidenceReference,
        string reason,
        Func<OrganizationLegalHoldCase, OrganizationLegalHoldAuthorityEvidence, Task> transition,
        CancellationToken cancellationToken) =>
        ExecuteForExistingAsync(context, command, holdId, evidenceReference, reason,
            async (hold, tx) =>
            {
                var evidence = await _evidenceVerifier.VerifyAsync(context, hold.Resource, evidenceReference, tx, cancellationToken);
                if (evidence is null || evidence.VerifiedBy != context.Actor)
                    throw new UnauthorizedAccessException("Legal Hold authority evidence is not verified for the current actor.");
                var expected = RequireVersion(context);
                await transition(hold, evidence);
                await _repository.UpdateAsync(hold, expected, tx, cancellationToken);
                return hold.Id;
            }, cancellationToken);

    private async ValueTask<OrganizationOperationResult<Guid>> ExecuteForExistingAsync(
        OrganizationRequestContext context,
        OrganizationLegalHoldCommand command,
        Guid holdId,
        string evidenceReference,
        string reason,
        Func<OrganizationLegalHoldCase, IOrganizationTransaction, Task<Guid>> action,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(context);
        if (string.IsNullOrWhiteSpace(context.IdempotencyKey))
            return OrganizationOperationResult<Guid>.Failure(OrganizationOperationStatus.ValidationFailed, "idempotency_key_required");

        await using var transaction = await _unitOfWork.BeginAsync(cancellationToken);
        try
        {
            var hold = await _repository.GetAsync(holdId, transaction, cancellationToken);
            if (hold is null)
            {
                await transaction.RollbackAsync(cancellationToken);
                return OrganizationOperationResult<Guid>.Failure(OrganizationOperationStatus.NotFound, "legal_hold_not_found");
            }

            var authorization = await _authorizer.AuthorizeAsync(context, command, hold.Resource, transaction, cancellationToken);
            if (authorization is null || !authorization.IsAllowed)
            {
                await transaction.RollbackAsync(cancellationToken);
                return OrganizationOperationResult<Guid>.Failure(OrganizationOperationStatus.Forbidden,
                    authorization?.DenialCode ?? "organization_legal_hold_authorization_unavailable");
            }

            var fingerprint = Fingerprint(command, context, holdId, hold.Resource, reason, evidenceReference);
            var prior = await _idempotency.FindAsync(hold.Resource, context.IdempotencyKey, transaction, cancellationToken);
            if (prior is not null)
            {
                await transaction.RollbackAsync(cancellationToken);
                return StringComparer.Ordinal.Equals(prior.Fingerprint, fingerprint)
                    ? OrganizationOperationResult<Guid>.Success(prior.ResultId)
                    : OrganizationOperationResult<Guid>.Failure(OrganizationOperationStatus.IdempotencyConflict, "idempotency_payload_conflict");
            }

            var resultId = await action(hold, transaction);
            await _idempotency.RecordAsync(hold.Resource, context.IdempotencyKey, fingerprint, resultId, transaction, cancellationToken);
            await transaction.CommitAsync(cancellationToken);
            return OrganizationOperationResult<Guid>.Success(resultId);
        }
        catch (UnauthorizedAccessException)
        {
            await transaction.RollbackAsync(cancellationToken);
            return OrganizationOperationResult<Guid>.Failure(OrganizationOperationStatus.Forbidden, "legal_hold_authority_evidence_denied");
        }
        catch (ArgumentException)
        {
            await transaction.RollbackAsync(cancellationToken);
            return OrganizationOperationResult<Guid>.Failure(OrganizationOperationStatus.ValidationFailed, "legal_hold_validation_failed");
        }
        catch (InvalidOperationException)
        {
            await transaction.RollbackAsync(cancellationToken);
            return OrganizationOperationResult<Guid>.Failure(OrganizationOperationStatus.Conflict, "legal_hold_state_or_version_conflict");
        }
        catch
        {
            await transaction.RollbackAsync(cancellationToken);
            throw;
        }
    }

    private async ValueTask<OrganizationOperationResult<Guid>> ExecuteAsync(
        OrganizationRequestContext context,
        OrganizationLegalHoldCommand command,
        OrganizationResourceReference authorizationResource,
        string fingerprint,
        Func<IOrganizationTransaction, Task<Guid>> action,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(context);
        ArgumentNullException.ThrowIfNull(authorizationResource);
        if (string.IsNullOrWhiteSpace(context.IdempotencyKey))
            return OrganizationOperationResult<Guid>.Failure(OrganizationOperationStatus.ValidationFailed, "idempotency_key_required");

        await using var transaction = await _unitOfWork.BeginAsync(cancellationToken);
        try
        {
            var authorization = await _authorizer.AuthorizeAsync(context, command, authorizationResource, transaction, cancellationToken);
            if (authorization is null || !authorization.IsAllowed)
            {
                await transaction.RollbackAsync(cancellationToken);
                return OrganizationOperationResult<Guid>.Failure(OrganizationOperationStatus.Forbidden,
                    authorization?.DenialCode ?? "organization_legal_hold_authorization_unavailable");
            }

            var prior = await _idempotency.FindAsync(authorizationResource, context.IdempotencyKey, transaction, cancellationToken);
            if (prior is not null)
            {
                await transaction.RollbackAsync(cancellationToken);
                return StringComparer.Ordinal.Equals(prior.Fingerprint, fingerprint)
                    ? OrganizationOperationResult<Guid>.Success(prior.ResultId)
                    : OrganizationOperationResult<Guid>.Failure(OrganizationOperationStatus.IdempotencyConflict, "idempotency_payload_conflict");
            }

            var resultId = await action(transaction);
            await _idempotency.RecordAsync(authorizationResource, context.IdempotencyKey, fingerprint, resultId, transaction, cancellationToken);
            await transaction.CommitAsync(cancellationToken);
            return OrganizationOperationResult<Guid>.Success(resultId);
        }
        catch (UnauthorizedAccessException)
        {
            await transaction.RollbackAsync(cancellationToken);
            return OrganizationOperationResult<Guid>.Failure(OrganizationOperationStatus.Forbidden, "legal_hold_authority_evidence_denied");
        }
        catch (KeyNotFoundException)
        {
            await transaction.RollbackAsync(cancellationToken);
            return OrganizationOperationResult<Guid>.Failure(OrganizationOperationStatus.NotFound, "legal_hold_not_found");
        }
        catch (ArgumentException)
        {
            await transaction.RollbackAsync(cancellationToken);
            return OrganizationOperationResult<Guid>.Failure(OrganizationOperationStatus.ValidationFailed, "legal_hold_validation_failed");
        }
        catch (InvalidOperationException)
        {
            await transaction.RollbackAsync(cancellationToken);
            return OrganizationOperationResult<Guid>.Failure(OrganizationOperationStatus.Conflict, "legal_hold_state_or_version_conflict");
        }
        catch
        {
            await transaction.RollbackAsync(cancellationToken);
            throw;
        }
    }

    private static long RequireVersion(OrganizationRequestContext context) =>
        context.ExpectedVersion ?? throw new ArgumentException("Expected Legal Hold case version is required.", nameof(context));

    private static string Fingerprint(
        OrganizationLegalHoldCommand command,
        OrganizationRequestContext context,
        Guid holdId,
        OrganizationResourceReference? resource,
        string reason,
        string evidenceReference)
    {
        var canonical = JsonSerializer.Serialize(new
        {
            command = (int)command,
            holdId,
            resourceKind = resource is null ? (int?)null : (int)resource.Kind,
            resourceId = resource?.Id,
            actor = context.Actor.Value,
            expectedVersion = context.ExpectedVersion,
            reason = reason?.Trim(),
            evidenceReference = evidenceReference?.Trim()
        });
        return Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(canonical))).ToLowerInvariant();
    }
}
