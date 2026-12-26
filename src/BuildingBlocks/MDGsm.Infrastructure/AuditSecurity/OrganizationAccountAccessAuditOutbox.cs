using System.Data;
using System.Data.Common;
using MDGsm.AuditSecurity.Contracts;
using MDGsm.Organization.Application;
using MDGsm.Organization.Domain;
using Npgsql;

namespace MDGsm.Infrastructure.AuditSecurity;

/// <summary>
/// Converts accepted Organization assignment History facts into source-local AuditIntent rows.
/// The exact History and Outbox writes enlist in the caller's transaction.
/// </summary>
public sealed class OrganizationAccountAccessAuditOutbox(IAuditEventOutboxWriter writer)
    : IOrganizationAccountAccessAuditOutbox
{
    private static readonly IReadOnlyDictionary<string, string> AcceptedOperations =
        new Dictionary<string, string>(StringComparer.Ordinal)
        {
            ["organization.account.assignment.approval.requested"] = "organization.account.assignment.approval.requested",
            ["organization.account.assignment.approval.approved"] = "organization.account.assignment.approval.approved",
            ["organization.account.assignment.approval.rejected"] = "organization.account.assignment.approval.rejected",
            ["organization.account.assignment.approval.expired"] = "organization.account.assignment.approval.expired",
            ["organization.account.branch.assignment.created"] = "organization.account.branch.assignment.created",
            ["organization.account.branch.assignment.changed"] = "organization.account.branch.assignment.changed",
            ["organization.account.branch.assignment.revoked"] = "organization.account.branch.assignment.revoked",
            ["organization.account.warehouse.assignment.created"] = "organization.account.warehouse.assignment.created",
            ["organization.account.warehouse.assignment.changed"] = "organization.account.warehouse.assignment.changed",
            ["organization.account.warehouse.assignment.revoked"] = "organization.account.warehouse.assignment.revoked"
        };

    private readonly IAuditEventOutboxWriter _writer =
        writer ?? throw new ArgumentNullException(nameof(writer));

    public async ValueTask EnqueueAsync(
        DbConnection connection,
        DbTransaction transaction,
        OrganizationHistoryRecord record,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(connection);
        ArgumentNullException.ThrowIfNull(transaction);
        ArgumentNullException.ThrowIfNull(record);

        if (connection is not NpgsqlConnection postgres
            || transaction is not NpgsqlTransaction postgresTransaction
            || postgres.State != ConnectionState.Open
            || !ReferenceEquals(postgresTransaction.Connection, postgres))
            throw new InvalidOperationException("Organization Audit Outbox requires the exact live caller-owned Npgsql transaction.");

        if (!AcceptedOperations.TryGetValue(record.OperationCode, out var eventType))
            throw new InvalidOperationException("The Organization History operation has no accepted AuditSecurity event registration.");

        var isApproval = record.OperationCode.StartsWith(
            "organization.account.assignment.approval.", StringComparison.Ordinal);

        if (isApproval)
        {
            if (record.Resource.Kind != OrganizationResourceKind.Organization
                || record.Subject is null)
                throw new InvalidOperationException("Organization assignment approval AuditIntent requires the Organization root and target Account.");
        }
        else
        {
            var expectedKind = record.OperationCode.Contains(".branch.", StringComparison.Ordinal)
                ? OrganizationResourceKind.AccountBranchAssignment
                : OrganizationResourceKind.AccountWarehouseAssignment;
            if (record.Resource.Kind != expectedKind || record.Subject is null)
                throw new InvalidOperationException("Organization assignment AuditIntent resource kind does not match the exact assignment.");
        }

        var metadata = new Dictionary<string, string>(StringComparer.Ordinal);
        if (record.ApprovalMode == OrganizationHistoryApprovalMode.DistinctSecondApprover)
        {
            if (record.Approver is not { } approver
                || approver.Value == record.Actor.Value
                || approver.Value == record.Subject?.Value)
                throw new InvalidOperationException("Second-approver AuditIntent attribution is incomplete or violates separation of duties.");
            metadata.Add("approver_account_id", approver.Value.ToString("D"));
        }
        else if (record.Approver is not null)
        {
            throw new InvalidOperationException("Product Owner direct and unapproved AuditIntent facts cannot carry a second approver.");
        }

        if (record.OperationCode.EndsWith(".approval.requested", StringComparison.Ordinal)
            && (record.ApprovalMode != OrganizationHistoryApprovalMode.NotRequired || metadata.Count != 0))
            throw new InvalidOperationException("Assignment request AuditIntent must not claim a second approver.");
        if (record.OperationCode.EndsWith(".approval.approved", StringComparison.Ordinal)
            || record.OperationCode.EndsWith(".approval.rejected", StringComparison.Ordinal))
        {
            if (record.ApprovalMode != OrganizationHistoryApprovalMode.DistinctSecondApprover || metadata.Count != 1)
                throw new InvalidOperationException("Approval decision AuditIntent requires exact distinct approver metadata.");
        }
        else if (!isApproval
            && record.ApprovalMode is not OrganizationHistoryApprovalMode.ProductOwnerDirect
                and not OrganizationHistoryApprovalMode.DistinctSecondApprover)
        {
            throw new InvalidOperationException("Assignment mutation AuditIntent requires Product Owner or second-approver evidence.");
        }

        Guid auditStreamId;
        await using (var stream = new NpgsqlCommand("""
            SELECT organization_id
              FROM organization.organizations
             WHERE status_code = 'ACTIVE'
             ORDER BY organization_id
             FOR SHARE;
            """, postgres, postgresTransaction))
        await using (var reader = await stream.ExecuteReaderAsync(cancellationToken))
        {
            if (!await reader.ReadAsync(cancellationToken))
                throw new InvalidOperationException("No active Organization AuditStream exists.");
            auditStreamId = reader.GetGuid(0);
            if (await reader.ReadAsync(cancellationToken))
                throw new InvalidOperationException("Organization AuditStream is ambiguous.");
        }

        var submission = new AuditEventSubmission(
            Guid.CreateVersion7(),
            auditStreamId,
            1,
            1,
            "SHA-256",
            eventType,
            record.OccurredAtUtc,
            "account",
            record.Actor.Value,
            "account",
            record.Subject!.Value.Value,
            "organization",
            record.EventId,
            record.CorrelationId,
            null,
            "succeeded",
            metadata,
            ModuleContractVersion.Current);

        await _writer.EnqueueAsync(postgres, postgresTransaction, submission, cancellationToken);
    }
}
