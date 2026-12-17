using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Linq;
using System.Data.Common;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.AuditSecurity.Contracts;
using MDGsm.Organization.Application;
using MDGsm.Organization.Domain;

namespace MDGsm.Infrastructure.AuditSecurity;

/// <summary>
/// Explicit event registration facts supplied only by an accepted AuditSecurity/Platform composition.
/// CausationId is required as a decision field; null is an explicit no-causation decision, not an implicit default.
/// </summary>
public sealed record OrganizationFirstRunAuditEventRegistration
{
    public required string EventTypeCode { get; init; }
    public required short SchemaVersion { get; init; }
    public required short CanonicalizationVersion { get; init; }
    public required string OutcomeCode { get; init; }
    public required Guid? CausationId { get; init; }
}

public sealed class OrganizationFirstRunAuditOutboxOptions
{
    public required Guid AuditStreamId { get; init; }
    public Func<IReadOnlyList<OrganizationHistoryRecord>, Guid>? AuditStreamIdResolver { get; init; }
    public required string SourceModuleCode { get; init; }
    public required IReadOnlyDictionary<string, OrganizationFirstRunAuditEventRegistration> AcceptedRegistrationsByHistoryOperation { get; init; }
}

/// <summary>
/// Maps the six accepted first-run History facts to source-local AuditSecurity intents.
/// No default stream, event registration or outcome is supplied: composition must provide
/// values accepted by Organization, AuditSecurity, Platform and Security before activation.
/// </summary>
public sealed class OrganizationFirstRunAuditOutbox : IOrganizationFirstRunAuditOutbox
{
    private sealed record FirstRunFactDefinition(
        OrganizationResourceKind ResourceKind,
        OrganizationHistoryApprovalMode ApprovalMode,
        bool IsOwnerSelfAssignment,
        string CandidateEventTypeCode);

    private static readonly string[] RequiredOperations =
    [
        "organization.first.run.created",
        "organization.unit.first.run.created",
        "organization.branch.first.run.created",
        "organization.warehouse.first.run.created",
        "organization.assignment.branch.first.run.created",
        "organization.assignment.warehouse.first.run.created"
    ];

    private static readonly IReadOnlyDictionary<string, FirstRunFactDefinition> RequiredFacts =
        new Dictionary<string, FirstRunFactDefinition>(StringComparer.Ordinal)
        {
            ["organization.first.run.created"] =
                new(OrganizationResourceKind.Organization, OrganizationHistoryApprovalMode.NotRequired, false, "organization.first.run.root.created"),
            ["organization.unit.first.run.created"] =
                new(OrganizationResourceKind.OrganizationUnit, OrganizationHistoryApprovalMode.NotRequired, false, "organization.first.run.shop.unit.created"),
            ["organization.branch.first.run.created"] =
                new(OrganizationResourceKind.Branch, OrganizationHistoryApprovalMode.NotRequired, false, "organization.first.run.main.branch.created"),
            ["organization.warehouse.first.run.created"] =
                new(OrganizationResourceKind.Warehouse, OrganizationHistoryApprovalMode.NotRequired, false, "organization.first.run.default.warehouse.created"),
            ["organization.assignment.branch.first.run.created"] =
                new(OrganizationResourceKind.AccountBranchAssignment, OrganizationHistoryApprovalMode.ProductOwnerDirect, true, "organization.first.run.product.owner.direct.branch.assignment.created"),
            ["organization.assignment.warehouse.first.run.created"] =
                new(OrganizationResourceKind.AccountWarehouseAssignment, OrganizationHistoryApprovalMode.ProductOwnerDirect, true, "organization.first.run.product.owner.direct.warehouse.assignment.created")
        };

    private readonly IAuditEventOutboxWriter _writer;
    private readonly OrganizationFirstRunAuditOutboxOptions _options;
    private readonly IReadOnlyDictionary<string, OrganizationFirstRunAuditEventRegistration> _registrations;

    public OrganizationFirstRunAuditOutbox(
        IAuditEventOutboxWriter writer,
        OrganizationFirstRunAuditOutboxOptions options)
    {
        _writer = writer ?? throw new ArgumentNullException(nameof(writer));
        _options = options ?? throw new ArgumentNullException(nameof(options));
        ArgumentNullException.ThrowIfNull(options.AcceptedRegistrationsByHistoryOperation);
        var registrationSnapshot = options.AcceptedRegistrationsByHistoryOperation.ToDictionary(
            item => item.Key,
            item => item.Value,
            StringComparer.Ordinal);
        _registrations = new ReadOnlyDictionary<string, OrganizationFirstRunAuditEventRegistration>(
            registrationSnapshot);
    }

    public async Task EnqueueAsync(
        DbConnection connection,
        DbTransaction transaction,
        IReadOnlyList<OrganizationHistoryRecord> historyRecords,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(connection);
        ArgumentNullException.ThrowIfNull(transaction);
        ArgumentNullException.ThrowIfNull(historyRecords);
        ValidateOptions();

        if (connection.State != System.Data.ConnectionState.Open
            || !ReferenceEquals(transaction.Connection, connection))
            throw new InvalidOperationException("Organization Outbox requires the exact open caller transaction.");

        if (historyRecords.Count != RequiredOperations.Length)
            throw new InvalidOperationException("The first-run audit fact set is incomplete.");
        if (historyRecords.Any(record => record is null))
            throw new InvalidOperationException("The first-run audit fact set cannot contain null records.");
        if (historyRecords.Select(record => record.OperationCode).Distinct(StringComparer.Ordinal).Count()
                != RequiredOperations.Length
            || historyRecords.Select(record => record.EventId).Distinct().Count() != RequiredOperations.Length
            || historyRecords.Select(record => record.IdempotencyKey).Distinct(StringComparer.Ordinal).Count()
                != RequiredOperations.Length)
            throw new InvalidOperationException("First-run History operation, EventId and idempotency identities must be unique.");

        var byOperation = historyRecords.ToDictionary(x => x.OperationCode, StringComparer.Ordinal);
        if (RequiredOperations.Any(operation => !byOperation.ContainsKey(operation)))
            throw new InvalidOperationException("The first-run audit fact set is not the accepted six-fact set.");

        var first = historyRecords[0];
        if (historyRecords.Any(record =>
                record.Actor != first.Actor || record.CorrelationId != first.CorrelationId))
            throw new InvalidOperationException("All first-run History facts must share the same verified Owner actor and SetupOperation correlation.");

        // Validate the entire six-fact envelope before the first Writer call.
        // This prevents a malformed later fact from producing a partial set of
        // source intents when the caller inspects/catches the validation failure.
        foreach (var operation in RequiredOperations)
        {
            ValidateHistoryFact(operation, RequiredFacts[operation], byOperation[operation]);
        }

        var auditStreamId = _options.AuditStreamIdResolver is null
            ? _options.AuditStreamId
            : _options.AuditStreamIdResolver(historyRecords);
        if (auditStreamId == Guid.Empty)
            throw new InvalidOperationException("The Organization root AuditStreamId could not be resolved.");

        foreach (var operation in RequiredOperations)
        {
            var history = byOperation[operation];
            var definition = RequiredFacts[operation];
            var registration = _registrations[operation];
            var isAssignment = definition.IsOwnerSelfAssignment;
            var submission = new AuditEventSubmission(
                Guid.CreateVersion7(),
                auditStreamId,
                registration.SchemaVersion,
                registration.CanonicalizationVersion,
                "SHA-256",
                registration.EventTypeCode,
                history.OccurredAtUtc,
                "account",
                history.Actor.Value,
                isAssignment ? "account" : null,
                isAssignment
                    ? history.Subject?.Value ?? throw new InvalidOperationException("A Product Owner assignment audit fact requires its subject Account.")
                    : null,
                _options.SourceModuleCode,
                history.EventId,
                history.CorrelationId,
                registration.CausationId,
                registration.OutcomeCode,
                new Dictionary<string, string>(),
                ModuleContractVersion.Current);

            await _writer.EnqueueAsync(connection, transaction, submission, cancellationToken);
        }
    }

    private static void ValidateHistoryFact(
        string operation,
        FirstRunFactDefinition definition,
        OrganizationHistoryRecord history)
    {
        if (history.Resource.Kind != definition.ResourceKind
            || history.ApprovalMode != definition.ApprovalMode)
            throw new InvalidOperationException("First-run History resource or approval attribution does not match operation " + operation + ".");
        if (!definition.IsOwnerSelfAssignment)
        {
            if (history.Subject is not null || history.Approver is not null)
                throw new InvalidOperationException("Non-assignment first-run facts cannot carry subject or approver attribution.");
            return;
        }

        if (history.Subject is null || history.Subject.Value != history.Actor || history.Approver is not null)
            throw new InvalidOperationException("Initial Product Owner assignments must preserve the verified Owner as actor and subject without a second approver.");
    }

    private void ValidateOptions()
    {
        if (_options.AuditStreamId == Guid.Empty && _options.AuditStreamIdResolver is null)
            throw new InvalidOperationException("Organization AuditStreamId has not been accepted and configured.");
        // Exact literal source-module code is owned by AuditSecurity registration.
        // Organization supplies that accepted value through composition; this mapper
        // does not invent or default a code before the cross-owner registration gate.
        ArgumentException.ThrowIfNullOrWhiteSpace(_options.SourceModuleCode);
        ArgumentNullException.ThrowIfNull(_registrations);

        if (_registrations.Count != RequiredOperations.Length)
            throw new InvalidOperationException("Exactly six accepted AuditSecurity first-run event registrations are required.");

        foreach (var operation in RequiredOperations)
        {
            if (!_registrations.TryGetValue(operation, out var registration)
                || registration is null)
                throw new InvalidOperationException("A required accepted AuditSecurity registration is missing for " + operation + ".");
            if (!string.Equals(registration.EventTypeCode, RequiredFacts[operation].CandidateEventTypeCode, StringComparison.Ordinal))
                throw new InvalidOperationException("The accepted AuditSecurity EventTypeCode does not match the reviewed first-run fact mapping for " + operation + ".");
            if (registration.SchemaVersion < 1 || registration.CanonicalizationVersion < 1)
                throw new InvalidOperationException("AuditSecurity schema and canonicalization versions must be positive and explicitly accepted.");
            if (registration.CausationId == Guid.Empty)
                throw new InvalidOperationException("A configured CausationId must be a non-empty accepted identifier; use explicit null only when that decision is accepted.");
            // The exact success literal is registered per EventType by AuditSecurity.
            // Require an explicit non-empty accepted value without guessing that literal here.
            ArgumentException.ThrowIfNullOrWhiteSpace(registration.OutcomeCode);
        }
    }
}
