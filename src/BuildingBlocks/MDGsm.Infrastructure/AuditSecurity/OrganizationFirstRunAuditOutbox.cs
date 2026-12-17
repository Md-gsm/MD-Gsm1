using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Data.Common;
using MDGsm.AuditSecurity.Contracts;
using MDGsm.Organization.Application;
using MDGsm.Organization.Domain;

namespace MDGsm.Infrastructure.AuditSecurity;

/// <summary>
/// Maps the six accepted first-run History facts to source-local AuditSecurity intents.
/// No default stream, event registration or outcome is supplied: composition must provide
/// values accepted by Organization, AuditSecurity, Platform and Security before activation.
/// </summary>
public sealed class OrganizationFirstRunAuditOutboxOptions
{
    public required Guid AuditStreamId { get; init; }
    public required string SourceModuleCode { get; init; }
    public required string OutcomeCode { get; init; }
    public required IReadOnlyDictionary<string, string> RegisteredEventTypesByHistoryOperation { get; init; }
}

public sealed class OrganizationFirstRunAuditOutbox(
    IAuditEventOutboxWriter writer,
    OrganizationFirstRunAuditOutboxOptions options) : IOrganizationFirstRunAuditOutbox
{
    private static readonly string[] RequiredOperations =
    [
        "organization.first.run.created",
        "organization.unit.first.run.created",
        "organization.branch.first.run.created",
        "organization.warehouse.first.run.created",
        "organization.assignment.branch.first.run.created",
        "organization.assignment.warehouse.first.run.created"
    ];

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

        var byOperation = historyRecords.ToDictionary(x => x.OperationCode, StringComparer.Ordinal);
        if (byOperation.Count != RequiredOperations.Length
            || RequiredOperations.Any(operation => !byOperation.ContainsKey(operation)))
            throw new InvalidOperationException("The first-run audit fact set is not the accepted six-fact set.");

        foreach (var operation in RequiredOperations)
        {
            var history = byOperation[operation];
            var eventType = options.RegisteredEventTypesByHistoryOperation[operation];
            var isAssignment = operation.StartsWith("organization.assignment.", StringComparison.Ordinal);
            var submission = new AuditEventSubmission(
                Guid.CreateVersion7(),
                options.AuditStreamId,
                1,
                1,
                "SHA-256",
                eventType,
                history.OccurredAtUtc,
                "account",
                history.Actor.Value,
                isAssignment ? "account" : null,
                isAssignment ? history.Subject?.Value ?? history.Actor.Value : null,
                options.SourceModuleCode,
                history.EventId,
                history.CorrelationId,
                null,
                options.OutcomeCode,
                new Dictionary<string, string>(),
                ModuleContractVersion.Current);

            await writer.EnqueueAsync(connection, transaction, submission, cancellationToken);
        }
    }

    private void ValidateOptions()
    {
        if (options.AuditStreamId == Guid.Empty)
            throw new InvalidOperationException("Organization AuditStreamId has not been accepted and configured.");
        ArgumentException.ThrowIfNullOrWhiteSpace(options.SourceModuleCode);
        ArgumentException.ThrowIfNullOrWhiteSpace(options.OutcomeCode);
        ArgumentNullException.ThrowIfNull(options.RegisteredEventTypesByHistoryOperation);

        if (options.RegisteredEventTypesByHistoryOperation.Count != RequiredOperations.Length
            || RequiredOperations.Any(operation =>
                !options.RegisteredEventTypesByHistoryOperation.TryGetValue(operation, out var code)
                || string.IsNullOrWhiteSpace(code)))
            throw new InvalidOperationException("All six AuditSecurity event types must be explicitly registered before Outbox activation.");

        var values = options.RegisteredEventTypesByHistoryOperation.Values.ToArray();
        if (values.Distinct(StringComparer.Ordinal).Count() != values.Length)
            throw new InvalidOperationException("First-run AuditSecurity event type registrations must be unique.");
    }
}
