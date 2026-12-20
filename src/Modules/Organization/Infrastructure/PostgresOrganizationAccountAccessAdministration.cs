using System;
using System.Buffers.Binary;
using System.Collections.Generic;
using System.Data;
using System.Data.Common;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.AuditSecurity.Contracts;
using MDGsm.IdentityAccess.Contracts;
using MDGsm.Organization.Application;
using MDGsm.Organization.Contracts;
using MDGsm.Organization.Domain;
using Npgsql;
using NpgsqlTypes;

namespace MDGsm.Organization.Infrastructure;

/// <summary>
/// PostgreSQL account-to-Branch/Warehouse assignment lifecycle. The caller owns the
/// connection and transaction so account creation, both default assignments, immutable
/// History and Outbox intents can commit or roll back as one unit.
/// </summary>
public sealed class PostgresOrganizationAccountAccessAdministration : IOrganizationAccountAccessAdministration
{
    private readonly IIdentityAccessAuthorizationContract _identityAccess;
    private readonly IOrganizationHistoryWriter _history;
    private readonly IAuditEventOutboxWriter _auditOutbox;

    public PostgresOrganizationAccountAccessAdministration(
        IIdentityAccessAuthorizationContract identityAccess,
        IOrganizationHistoryWriter history,
        IAuditEventOutboxWriter auditOutbox)
    {
        _identityAccess = identityAccess ?? throw new ArgumentNullException(nameof(identityAccess));
        _history = history ?? throw new ArgumentNullException(nameof(history));
        _auditOutbox = auditOutbox ?? throw new ArgumentNullException(nameof(auditOutbox));
    }

    public async Task<OrganizationAccountAccessSnapshot> ReadAsync(
        Guid accountId,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken)
    {
        EnsureAccountId(accountId);
        var postgres = RequireTransaction(connection, transaction);
        await RequireProductOwnerAsync("identity.accounts.read", connection, transaction, cancellationToken);
        return await ReadSnapshotAsync(accountId, postgres.Connection, postgres.Transaction, cancellationToken);
    }

    public async Task<OrganizationAccountAccessSnapshot> EnsureDefaultAccessForNewAccountAsync(
        Guid accountId,
        string reason,
        Guid correlationId,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken)
    {
        EnsureAccountId(accountId);
        EnsureReason(reason);
        EnsureCorrelationId(correlationId);
        var postgres = RequireTransaction(connection, transaction);
        var actorAccountId = await RequireProductOwnerAsync(
            "identity.accounts.create", connection, transaction, cancellationToken);

        if (actorAccountId == accountId)
            throw new InvalidOperationException("A newly-created employee account cannot reuse the Product Owner account.");

        return await EnsureDefaultAccessCoreAsync(
            accountId, actorAccountId, reason.Trim(), correlationId,
            postgres.Connection, postgres.Transaction, cancellationToken);
    }

    public async Task<OrganizationAccountAccessSnapshot> RestoreDefaultAccessAsync(
        Guid accountId,
        string reason,
        Guid correlationId,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken)
    {
        EnsureAccountId(accountId);
        EnsureReason(reason);
        EnsureCorrelationId(correlationId);
        var postgres = RequireTransaction(connection, transaction);
        var actorAccountId = await RequireProductOwnerAsync(
            "identity.accounts.update", connection, transaction, cancellationToken);

        return await EnsureDefaultAccessCoreAsync(
            accountId, actorAccountId, reason.Trim(), correlationId,
            postgres.Connection, postgres.Transaction, cancellationToken);
    }

    public async Task<OrganizationAccountAccessSnapshot> RevokeBranchAccessAsync(
        Guid accountId,
        string reason,
        Guid correlationId,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken)
    {
        EnsureAccountId(accountId);
        EnsureReason(reason);
        EnsureCorrelationId(correlationId);
        var postgres = RequireTransaction(connection, transaction);
        var actorAccountId = await RequireProductOwnerAsync(
            "identity.accounts.update", connection, transaction, cancellationToken);

        return await RevokeAssignmentCoreAsync(
            accountId,
            actorAccountId,
            OrganizationAccountAssignmentKind.Branch,
            reason.Trim(),
            correlationId,
            postgres.Connection,
            postgres.Transaction,
            cancellationToken);
    }

    public async Task<OrganizationAccountAccessSnapshot> RevokeWarehouseAccessAsync(
        Guid accountId,
        string reason,
        Guid correlationId,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken)
    {
        EnsureAccountId(accountId);
        EnsureReason(reason);
        EnsureCorrelationId(correlationId);
        var postgres = RequireTransaction(connection, transaction);
        var actorAccountId = await RequireProductOwnerAsync(
            "identity.accounts.update", connection, transaction, cancellationToken);

        return await RevokeAssignmentCoreAsync(
            accountId,
            actorAccountId,
            OrganizationAccountAssignmentKind.Warehouse,
            reason.Trim(),
            correlationId,
            postgres.Connection,
            postgres.Transaction,
            cancellationToken);
    }

    private async Task<Guid> RequireProductOwnerAsync(
        string permissionKey,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken)
    {
        // The permission is re-evaluated on the exact caller transaction. The separate
        // immutable owner-binding decision is then matched to the same validated session.
        // Runtime registration remains disabled until Platform accepts the global
        // IdentityAccess -> Organization -> History -> Outbox lock order.
        var permission = await _identityAccess.EvaluateCurrentPermissionInTransactionAsync(
            permissionKey, connection, transaction, cancellationToken);
        var owner = await _identityAccess.ResolveCurrentProductOwnerAuthorityAsync(cancellationToken);

        if (!permission.IsAllowed
            || !owner.IsBoundOwner
            || permission.PrincipalAccountId is not { } permissionAccountId
            || permission.PrincipalSessionId is not { } permissionSessionId
            || owner.PrincipalAccountId != permissionAccountId
            || owner.PrincipalSessionId != permissionSessionId)
        {
            throw new UnauthorizedAccessException("A live Product Owner session and the exact IdentityAccess permission are required.");
        }

        return permissionAccountId;
    }

    private async Task<OrganizationAccountAccessSnapshot> EnsureDefaultAccessCoreAsync(
        Guid accountId,
        Guid actorAccountId,
        string reason,
        Guid correlationId,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        // Lock order: IdentityAccess permission rows (above), Organization root,
        // active Branch, active Warehouse, account assignments, History, then Outbox.
        var resources = await LoadDefaultResourcesForUpdateAsync(connection, transaction, cancellationToken);
        await AcquireAccountAssignmentLockAsync(connection, transaction, accountId, cancellationToken);

        var branchAssignments = await ReadActiveBranchAssignmentsForUpdateAsync(
            accountId, connection, transaction, cancellationToken);
        if (branchAssignments.Count > 1
            || (branchAssignments.Count == 1 && branchAssignments[0].BranchId != resources.BranchId))
        {
            throw new InvalidOperationException(
                "The account has an active Branch assignment outside the single active default Branch.");
        }

        if (branchAssignments.Count == 1)
        {
            await EnsureAssignmentEvidenceAsync(
                OrganizationResourceKind.AccountBranchAssignment,
                branchAssignments[0].AssignmentId,
                "organization.assignment.branch.first.run.created",
                "organization.first.run.product.owner.direct.branch.assignment.created",
                "organization.account.branch.assignment.created",
                connection,
                transaction,
                cancellationToken);
        }
        else
        {
            var assignmentId = Guid.CreateVersion7();
            var now = await ReadDatabaseTimeAsync(connection, transaction, cancellationToken);
            await InsertBranchAssignmentAsync(
                assignmentId, accountId, resources.BranchId, actorAccountId,
                reason, correlationId, now, connection, transaction, cancellationToken);

            var record = CreateAssignmentHistory(
                assignmentId,
                actorAccountId,
                accountId,
                OrganizationResourceKind.AccountBranchAssignment,
                "organization.account.branch.assignment.created",
                reason,
                now,
                1,
                correlationId,
                OrganizationHistoryField.BranchId,
                resources.BranchId);
            await AppendHistoryAndAuditAsync(
                record,
                resources.OrganizationId,
                "organization.account.branch.assignment.created",
                connection,
                transaction,
                cancellationToken);
        }

        var warehouseAssignments = await ReadActiveWarehouseAssignmentsForUpdateAsync(
            accountId, connection, transaction, cancellationToken);
        if (warehouseAssignments.Count > 1
            || (warehouseAssignments.Count == 1 && warehouseAssignments[0].WarehouseId != resources.WarehouseId))
        {
            throw new InvalidOperationException(
                "The account has an active Warehouse assignment outside the single active default Warehouse.");
        }

        if (warehouseAssignments.Count == 1)
        {
            await EnsureAssignmentEvidenceAsync(
                OrganizationResourceKind.AccountWarehouseAssignment,
                warehouseAssignments[0].AssignmentId,
                "organization.assignment.warehouse.first.run.created",
                "organization.first.run.product.owner.direct.warehouse.assignment.created",
                "organization.account.warehouse.assignment.created",
                connection,
                transaction,
                cancellationToken);
        }
        else
        {
            var assignmentId = Guid.CreateVersion7();
            var now = await ReadDatabaseTimeAsync(connection, transaction, cancellationToken);
            await InsertWarehouseAssignmentAsync(
                assignmentId, accountId, resources.WarehouseId, actorAccountId,
                reason, correlationId, now, connection, transaction, cancellationToken);

            var record = CreateAssignmentHistory(
                assignmentId,
                actorAccountId,
                accountId,
                OrganizationResourceKind.AccountWarehouseAssignment,
                "organization.account.warehouse.assignment.created",
                reason,
                now,
                1,
                correlationId,
                OrganizationHistoryField.WarehouseId,
                resources.WarehouseId);
            await AppendHistoryAndAuditAsync(
                record,
                resources.OrganizationId,
                "organization.account.warehouse.assignment.created",
                connection,
                transaction,
                cancellationToken);
        }

        return await ReadSnapshotAsync(accountId, connection, transaction, cancellationToken);
    }

    private async Task<OrganizationAccountAccessSnapshot> RevokeAssignmentCoreAsync(
        Guid accountId,
        Guid actorAccountId,
        OrganizationAccountAssignmentKind kind,
        string reason,
        Guid correlationId,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        var candidate = await FindActiveAssignmentCandidateAsync(
            accountId, kind, connection, transaction, cancellationToken);
        if (candidate is null)
            return await ReadSnapshotAsync(accountId, connection, transaction, cancellationToken);

        var organizationId = await LockSingleOrganizationAsync(connection, transaction, cancellationToken);
        await LockBranchAsync(candidate.BranchId, connection, transaction, cancellationToken);
        if (kind == OrganizationAccountAssignmentKind.Warehouse)
            await LockWarehouseAsync(candidate.ResourceId, connection, transaction, cancellationToken);

        await AcquireAccountAssignmentLockAsync(connection, transaction, accountId, cancellationToken);

        var locked = await LockActiveAssignmentAsync(
            accountId, candidate.AssignmentId, kind, connection, transaction, cancellationToken);
        if (locked is null)
            return await ReadSnapshotAsync(accountId, connection, transaction, cancellationToken);

        var now = await ReadDatabaseTimeAsync(connection, transaction, cancellationToken);
        var newVersion = await RevokeAssignmentRowAsync(
            locked.AssignmentId,
            actorAccountId,
            reason,
            now,
            kind,
            connection,
            transaction,
            cancellationToken);

        var resourceKind = kind == OrganizationAccountAssignmentKind.Branch
            ? OrganizationResourceKind.AccountBranchAssignment
            : OrganizationResourceKind.AccountWarehouseAssignment;
        var operation = kind == OrganizationAccountAssignmentKind.Branch
            ? "organization.account.branch.assignment.revoked"
            : "organization.account.warehouse.assignment.revoked";
        var eventType = operation;

        var record = OrganizationHistoryRecord.Create(
            Guid.CreateVersion7(),
            AccountReference.From(actorAccountId),
            AccountReference.From(accountId),
            null,
            OrganizationHistoryApprovalMode.ProductOwnerDirect,
            new OrganizationResourceReference(resourceKind, locked.AssignmentId),
            operation,
            reason,
            now,
            now,
            newVersion,
            $"organization.account.assignment.revoke:{locked.AssignmentId:N}:{newVersion}",
            correlationId,
            [
                OrganizationHistoryChange.Create(
                    OrganizationHistoryField.AssignmentStatus,
                    "ACTIVE",
                    "REVOKED")
            ]);

        await AppendHistoryAndAuditAsync(
            record, organizationId, eventType, connection, transaction, cancellationToken);

        return await ReadSnapshotAsync(accountId, connection, transaction, cancellationToken);
    }

    private async Task AppendHistoryAndAuditAsync(
        OrganizationHistoryRecord record,
        Guid organizationId,
        string eventTypeCode,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var participant = new EnlistedOrganizationTransaction(connection, transaction);
        await _history.AppendAsync(record, participant, cancellationToken);

        var subject = record.Subject
            ?? throw new InvalidOperationException("Assignment History must identify its account subject.");
        var submission = new AuditEventSubmission(
            Guid.CreateVersion7(),
            organizationId,
            SchemaVersion: 1,
            CanonicalizationVersion: 1,
            HashAlgorithmCode: "SHA-256",
            EventTypeCode: eventTypeCode,
            OccurredAtUtc: record.OccurredAtUtc,
            ActorTypeCode: "account",
            ActorId: record.Actor.Value,
            SubjectTypeCode: "account",
            SubjectId: subject.Value,
            SourceModuleCode: "organization",
            SourceEventId: record.EventId,
            CorrelationId: record.CorrelationId,
            CausationId: null,
            OutcomeCode: "succeeded",
            Metadata: new Dictionary<string, string>(StringComparer.Ordinal),
            ContractVersion: "1.0");

        await _auditOutbox.EnqueueAsync(connection, transaction, submission, cancellationToken);
    }

    private async Task EnsureAssignmentEvidenceAsync(
        OrganizationResourceKind resourceKind,
        Guid assignmentId,
        string firstRunOperation,
        string firstRunEventType,
        string ordinaryEventType,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            SELECT EXISTS (
                SELECT 1
                  FROM organization.relationship_history h
                  JOIN organization.audit_outbox_events o
                    ON o.source_event_id = h.event_id
                 WHERE h.resource_kind = @resource_kind
                   AND h.resource_id = @assignment_id
                   AND (
                       (h.operation_code = @first_run_operation
                        AND o.event_type_code = @first_run_event_type)
                       OR
                       (h.operation_code = @ordinary_event_type
                        AND o.event_type_code = @ordinary_event_type)
                   )
            );
            """, connection, transaction);
        command.Parameters.AddWithValue("resource_kind", (short)resourceKind);
        command.Parameters.AddWithValue("assignment_id", assignmentId);
        command.Parameters.AddWithValue("first_run_operation", firstRunOperation);
        command.Parameters.AddWithValue("first_run_event_type", firstRunEventType);
        command.Parameters.AddWithValue("ordinary_event_type", ordinaryEventType);
        var exists = (bool)(await command.ExecuteScalarAsync(cancellationToken)
            ?? throw new InvalidOperationException("Assignment audit evidence query returned no result."));
        if (!exists)
            throw new InvalidOperationException("An active Organization assignment is missing its immutable History or Outbox evidence.");
    }

    private static OrganizationHistoryRecord CreateAssignmentHistory(
        Guid assignmentId,
        Guid actorAccountId,
        Guid subjectAccountId,
        OrganizationResourceKind resourceKind,
        string operationCode,
        string reason,
        DateTimeOffset now,
        long aggregateVersion,
        Guid correlationId,
        OrganizationHistoryField resourceField,
        Guid resourceId)
    {
        return OrganizationHistoryRecord.Create(
            Guid.CreateVersion7(),
            AccountReference.From(actorAccountId),
            AccountReference.From(subjectAccountId),
            null,
            OrganizationHistoryApprovalMode.ProductOwnerDirect,
            new OrganizationResourceReference(resourceKind, assignmentId),
            operationCode,
            reason,
            now,
            now,
            aggregateVersion,
            $"organization.account.assignment.create:{assignmentId:N}",
            correlationId,
            [
                OrganizationHistoryChange.Create(
                    OrganizationHistoryField.AccountReference,
                    null,
                    subjectAccountId.ToString("D")),
                OrganizationHistoryChange.Create(
                    resourceField,
                    null,
                    resourceId.ToString("D")),
                OrganizationHistoryChange.Create(
                    OrganizationHistoryField.AssignmentStatus,
                    null,
                    "ACTIVE")
            ]);
    }

    private static async Task<DefaultResources> LoadDefaultResourcesForUpdateAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        var organizationId = await LockSingleOrganizationAsync(connection, transaction, cancellationToken);

        var branches = new List<DefaultBranch>();
        await using (var command = new NpgsqlCommand("""
            SELECT branch_id, branch_code, branch_name
              FROM organization.branches
             WHERE organization_id = @organization_id
               AND lifecycle_state = 'ACTIVE'
             ORDER BY branch_id
             FOR SHARE;
            """, connection, transaction))
        {
            command.Parameters.AddWithValue("organization_id", organizationId);
            await using var reader = await command.ExecuteReaderAsync(cancellationToken);
            while (await reader.ReadAsync(cancellationToken))
                branches.Add(new DefaultBranch(reader.GetGuid(0), reader.GetString(1), reader.GetString(2)));
        }

        if (branches.Count != 1)
            throw new InvalidOperationException("Organization must have exactly one active Branch before an account can be assigned.");

        var warehouses = new List<DefaultWarehouse>();
        await using (var command = new NpgsqlCommand("""
            SELECT warehouse_id, branch_id, warehouse_code, warehouse_name
              FROM organization.warehouses
             WHERE organization_id = @organization_id
               AND lifecycle_state = 'ACTIVE'
             ORDER BY warehouse_id
             FOR SHARE;
            """, connection, transaction))
        {
            command.Parameters.AddWithValue("organization_id", organizationId);
            await using var reader = await command.ExecuteReaderAsync(cancellationToken);
            while (await reader.ReadAsync(cancellationToken))
                warehouses.Add(new DefaultWarehouse(
                    reader.GetGuid(0), reader.GetGuid(1), reader.GetString(2), reader.GetString(3)));
        }

        if (warehouses.Count != 1)
            throw new InvalidOperationException("Organization must have exactly one active Warehouse before an account can be assigned.");

        var branch = branches[0];
        var warehouse = warehouses[0];
        if (warehouse.BranchId != branch.BranchId)
            throw new InvalidOperationException("The only active Warehouse does not belong to the active Branch.");

        return new DefaultResources(
            organizationId,
            branch.BranchId,
            branch.Code,
            branch.Name,
            warehouse.WarehouseId,
            warehouse.BranchId,
            warehouse.Code,
            warehouse.Name);
    }

    private static async Task<Guid> LockSingleOrganizationAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        var ids = new List<Guid>();
        await using var command = new NpgsqlCommand("""
            SELECT organization_id
              FROM organization.organizations
             WHERE status_code = 'ACTIVE'
             ORDER BY organization_id
             FOR SHARE;
            """, connection, transaction);
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        while (await reader.ReadAsync(cancellationToken))
            ids.Add(reader.GetGuid(0));

        if (ids.Count != 1)
            throw new InvalidOperationException("Exactly one active Organization is required for account scope assignment.");
        return ids[0];
    }

    private static async Task LockBranchAsync(
        Guid branchId,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            SELECT branch_id
              FROM organization.branches
             WHERE branch_id = @branch_id
             FOR SHARE;
            """, connection, transaction);
        command.Parameters.AddWithValue("branch_id", branchId);
        var result = await command.ExecuteScalarAsync(cancellationToken);
        if (result is not Guid)
            throw new InvalidOperationException("The assignment Branch no longer exists.");
    }

    private static async Task LockWarehouseAsync(
        Guid warehouseId,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            SELECT warehouse_id
              FROM organization.warehouses
             WHERE warehouse_id = @warehouse_id
             FOR SHARE;
            """, connection, transaction);
        command.Parameters.AddWithValue("warehouse_id", warehouseId);
        var result = await command.ExecuteScalarAsync(cancellationToken);
        if (result is not Guid)
            throw new InvalidOperationException("The assignment Warehouse no longer exists.");
    }

    private async Task<OrganizationAccountAccessSnapshot> ReadSnapshotAsync(
        Guid accountId,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        var organizationId = await LockSingleOrganizationAsyncForRead(
            connection, transaction, cancellationToken);
        var defaultBranch = await ReadSingleActiveBranchAsync(
            organizationId, connection, transaction, cancellationToken);
        var defaultWarehouse = await ReadSingleActiveWarehouseAsync(
            organizationId, connection, transaction, cancellationToken);

        var branchAssignments = new List<OrganizationAccountAccessAssignment>();
        await using (var command = new NpgsqlCommand("""
            SELECT a.assignment_id, a.branch_id, b.branch_code, b.branch_name,
                   a.lifecycle_state, a.row_version, a.assigned_at_utc,
                   a.assigned_by_account_id, a.assignment_reason, a.revoked_at_utc,
                   a.revoked_by_account_id, a.revocation_reason, b.lifecycle_state
              FROM organization.account_branch_assignments a
              JOIN organization.branches b ON b.branch_id = a.branch_id
             WHERE a.account_id = @account_id
             ORDER BY a.assigned_at_utc, a.assignment_id;
            """, connection, transaction))
        {
            command.Parameters.AddWithValue("account_id", accountId);
            await using var reader = await command.ExecuteReaderAsync(cancellationToken);
            while (await reader.ReadAsync(cancellationToken))
            {
                var branchId = reader.GetGuid(1);
                var state = reader.GetString(12);
                branchAssignments.Add(new OrganizationAccountAccessAssignment(
                    OrganizationAccountAssignmentKind.Branch,
                    reader.GetGuid(0),
                    branchId,
                    reader.GetString(2),
                    reader.GetString(3),
                    reader.GetString(4),
                    reader.GetInt64(5),
                    reader.GetFieldValue<DateTimeOffset>(6),
                    reader.GetGuid(7),
                    reader.GetString(8),
                    reader.IsDBNull(9) ? null : reader.GetFieldValue<DateTimeOffset>(9),
                    reader.IsDBNull(10) ? null : reader.GetGuid(10),
                    reader.IsDBNull(11) ? null : reader.GetString(11),
                    StringComparer.Ordinal.Equals(state, "ACTIVE"),
                    branchId,
                    StringComparer.Ordinal.Equals(state, "ACTIVE")));
            }
        }

        var warehouseAssignments = new List<OrganizationAccountAccessAssignment>();
        await using (var command = new NpgsqlCommand("""
            SELECT a.assignment_id, a.warehouse_id, w.warehouse_code, w.warehouse_name,
                   a.lifecycle_state, a.row_version, a.assigned_at_utc,
                   a.assigned_by_account_id, a.assignment_reason, a.revoked_at_utc,
                   a.revoked_by_account_id, a.revocation_reason, w.lifecycle_state,
                   w.branch_id, b.lifecycle_state
              FROM organization.account_warehouse_assignments a
              JOIN organization.warehouses w ON w.warehouse_id = a.warehouse_id
              JOIN organization.branches b ON b.branch_id = w.branch_id
             WHERE a.account_id = @account_id
             ORDER BY a.assigned_at_utc, a.assignment_id;
            """, connection, transaction))
        {
            command.Parameters.AddWithValue("account_id", accountId);
            await using var reader = await command.ExecuteReaderAsync(cancellationToken);
            while (await reader.ReadAsync(cancellationToken))
            {
                var warehouseState = reader.GetString(12);
                var branchState = reader.GetString(14);
                warehouseAssignments.Add(new OrganizationAccountAccessAssignment(
                    OrganizationAccountAssignmentKind.Warehouse,
                    reader.GetGuid(0),
                    reader.GetGuid(1),
                    reader.GetString(2),
                    reader.GetString(3),
                    reader.GetString(4),
                    reader.GetInt64(5),
                    reader.GetFieldValue<DateTimeOffset>(6),
                    reader.GetGuid(7),
                    reader.GetString(8),
                    reader.IsDBNull(9) ? null : reader.GetFieldValue<DateTimeOffset>(9),
                    reader.IsDBNull(10) ? null : reader.GetGuid(10),
                    reader.IsDBNull(11) ? null : reader.GetString(11),
                    StringComparer.Ordinal.Equals(warehouseState, "ACTIVE"),
                    reader.GetGuid(13),
                    StringComparer.Ordinal.Equals(branchState, "ACTIVE")));
            }
        }

        return new OrganizationAccountAccessSnapshot(
            accountId,
            organizationId,
            defaultBranch?.BranchId,
            defaultBranch?.Code,
            defaultBranch?.Name,
            defaultBranch is not null,
            defaultWarehouse?.WarehouseId,
            defaultWarehouse?.Code,
            defaultWarehouse?.Name,
            defaultWarehouse?.BranchId,
            defaultWarehouse is not null
                && defaultBranch is not null
                && defaultWarehouse.BranchId == defaultBranch.BranchId,
            branchAssignments,
            warehouseAssignments);
    }

    private static async Task<Guid> LockSingleOrganizationAsyncForRead(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            SELECT organization_id
              FROM organization.organizations
             WHERE status_code = 'ACTIVE'
             ORDER BY organization_id
             LIMIT 2;
            """, connection, transaction);
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            throw new InvalidOperationException("No active Organization exists.");
        var organizationId = reader.GetGuid(0);
        if (await reader.ReadAsync(cancellationToken))
            throw new InvalidOperationException("More than one active Organization exists.");
        return organizationId;
    }

    private static async Task<DefaultBranch?> ReadSingleActiveBranchAsync(
        Guid organizationId,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            SELECT branch_id, branch_code, branch_name
              FROM organization.branches
             WHERE organization_id = @organization_id
               AND lifecycle_state = 'ACTIVE'
             ORDER BY branch_id
             LIMIT 2;
            """, connection, transaction);
        command.Parameters.AddWithValue("organization_id", organizationId);
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            return null;
        var branch = new DefaultBranch(reader.GetGuid(0), reader.GetString(1), reader.GetString(2));
        if (await reader.ReadAsync(cancellationToken))
            throw new InvalidOperationException("More than one active Branch exists.");
        return branch;
    }

    private static async Task<DefaultWarehouse?> ReadSingleActiveWarehouseAsync(
        Guid organizationId,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            SELECT warehouse_id, branch_id, warehouse_code, warehouse_name
              FROM organization.warehouses
             WHERE organization_id = @organization_id
               AND lifecycle_state = 'ACTIVE'
             ORDER BY warehouse_id
             LIMIT 2;
            """, connection, transaction);
        command.Parameters.AddWithValue("organization_id", organizationId);
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            return null;
        var warehouse = new DefaultWarehouse(
            reader.GetGuid(0), reader.GetGuid(1), reader.GetString(2), reader.GetString(3));
        if (await reader.ReadAsync(cancellationToken))
            throw new InvalidOperationException("More than one active Warehouse exists.");
        return warehouse;
    }

    private static async Task<List<ActiveBranchAssignment>> ReadActiveBranchAssignmentsForUpdateAsync(
        Guid accountId,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            SELECT assignment_id, branch_id, row_version
              FROM organization.account_branch_assignments
             WHERE account_id = @account_id
               AND lifecycle_state = 'ACTIVE'
               AND revoked_at_utc IS NULL
             ORDER BY assigned_at_utc, assignment_id
             FOR UPDATE;
            """, connection, transaction);
        command.Parameters.AddWithValue("account_id", accountId);
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        var rows = new List<ActiveBranchAssignment>();
        while (await reader.ReadAsync(cancellationToken))
            rows.Add(new ActiveBranchAssignment(reader.GetGuid(0), reader.GetGuid(1), reader.GetInt64(2)));
        return rows;
    }

    private static async Task<List<ActiveWarehouseAssignment>> ReadActiveWarehouseAssignmentsForUpdateAsync(
        Guid accountId,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            SELECT assignment_id, warehouse_id, row_version
              FROM organization.account_warehouse_assignments
             WHERE account_id = @account_id
               AND lifecycle_state = 'ACTIVE'
               AND revoked_at_utc IS NULL
             ORDER BY assigned_at_utc, assignment_id
             FOR UPDATE;
            """, connection, transaction);
        command.Parameters.AddWithValue("account_id", accountId);
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        var rows = new List<ActiveWarehouseAssignment>();
        while (await reader.ReadAsync(cancellationToken))
            rows.Add(new ActiveWarehouseAssignment(reader.GetGuid(0), reader.GetGuid(1), reader.GetInt64(2)));
        return rows;
    }

    private static async Task InsertBranchAssignmentAsync(
        Guid assignmentId,
        Guid accountId,
        Guid branchId,
        Guid actorAccountId,
        string reason,
        Guid correlationId,
        DateTimeOffset now,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            INSERT INTO organization.account_branch_assignments
                (assignment_id, account_id, branch_id, lifecycle_state, row_version,
                 assigned_at_utc, assigned_by_account_id, assignment_reason, correlation_id)
            VALUES
                (@assignment_id, @account_id, @branch_id, 'ACTIVE', 1,
                 @assigned_at, @actor, @reason, @correlation_id);
            """, connection, transaction);
        command.Parameters.AddWithValue("assignment_id", assignmentId);
        command.Parameters.AddWithValue("account_id", accountId);
        command.Parameters.AddWithValue("branch_id", branchId);
        command.Parameters.Add("assigned_at", NpgsqlDbType.TimestampTz).Value = now;
        command.Parameters.AddWithValue("actor", actorAccountId);
        command.Parameters.AddWithValue("reason", reason);
        command.Parameters.AddWithValue("correlation_id", correlationId);
        await command.ExecuteNonQueryAsync(cancellationToken);
    }

    private static async Task InsertWarehouseAssignmentAsync(
        Guid assignmentId,
        Guid accountId,
        Guid warehouseId,
        Guid actorAccountId,
        string reason,
        Guid correlationId,
        DateTimeOffset now,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            INSERT INTO organization.account_warehouse_assignments
                (assignment_id, account_id, warehouse_id, lifecycle_state, row_version,
                 assigned_at_utc, assigned_by_account_id, assignment_reason, correlation_id)
            VALUES
                (@assignment_id, @account_id, @warehouse_id, 'ACTIVE', 1,
                 @assigned_at, @actor, @reason, @correlation_id);
            """, connection, transaction);
        command.Parameters.AddWithValue("assignment_id", assignmentId);
        command.Parameters.AddWithValue("account_id", accountId);
        command.Parameters.AddWithValue("warehouse_id", warehouseId);
        command.Parameters.Add("assigned_at", NpgsqlDbType.TimestampTz).Value = now;
        command.Parameters.AddWithValue("actor", actorAccountId);
        command.Parameters.AddWithValue("reason", reason);
        command.Parameters.AddWithValue("correlation_id", correlationId);
        await command.ExecuteNonQueryAsync(cancellationToken);
    }

    private static async Task<AssignmentCandidate?> FindActiveAssignmentCandidateAsync(
        Guid accountId,
        OrganizationAccountAssignmentKind kind,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        var sql = kind == OrganizationAccountAssignmentKind.Branch
            ? """
              SELECT a.assignment_id, a.branch_id, a.branch_id
                FROM organization.account_branch_assignments a
               WHERE a.account_id = @account_id
                 AND a.lifecycle_state = 'ACTIVE'
                 AND a.revoked_at_utc IS NULL
               ORDER BY a.assigned_at_utc, a.assignment_id
               LIMIT 2;
              """
            : """
              SELECT a.assignment_id, a.warehouse_id, w.branch_id
                FROM organization.account_warehouse_assignments a
                JOIN organization.warehouses w ON w.warehouse_id = a.warehouse_id
               WHERE a.account_id = @account_id
                 AND a.lifecycle_state = 'ACTIVE'
                 AND a.revoked_at_utc IS NULL
               ORDER BY a.assigned_at_utc, a.assignment_id
               LIMIT 2;
              """;

        await using var command = new NpgsqlCommand(sql, connection, transaction);
        command.Parameters.AddWithValue("account_id", accountId);
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            return null;
        var candidate = new AssignmentCandidate(reader.GetGuid(0), reader.GetGuid(1), reader.GetGuid(2));
        if (await reader.ReadAsync(cancellationToken))
            throw new InvalidOperationException("The account has multiple active assignments of the same kind; refusing an ambiguous revoke.");
        return candidate;
    }

    private static async Task<AssignmentCandidate?> LockActiveAssignmentAsync(
        Guid accountId,
        Guid assignmentId,
        OrganizationAccountAssignmentKind kind,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        var sql = kind == OrganizationAccountAssignmentKind.Branch
            ? """
              SELECT assignment_id, branch_id, branch_id
                FROM organization.account_branch_assignments
               WHERE assignment_id = @assignment_id
                 AND account_id = @account_id
                 AND lifecycle_state = 'ACTIVE'
                 AND revoked_at_utc IS NULL
               FOR UPDATE;
              """
            : """
              SELECT a.assignment_id, a.warehouse_id, w.branch_id
                FROM organization.account_warehouse_assignments a
                JOIN organization.warehouses w ON w.warehouse_id = a.warehouse_id
               WHERE a.assignment_id = @assignment_id
                 AND a.account_id = @account_id
                 AND a.lifecycle_state = 'ACTIVE'
                 AND a.revoked_at_utc IS NULL
               FOR UPDATE OF a;
              """;
        await using var command = new NpgsqlCommand(sql, connection, transaction);
        command.Parameters.AddWithValue("assignment_id", assignmentId);
        command.Parameters.AddWithValue("account_id", accountId);
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            return null;
        return new AssignmentCandidate(reader.GetGuid(0), reader.GetGuid(1), reader.GetGuid(2));
    }

    private static async Task<long> RevokeAssignmentRowAsync(
        Guid assignmentId,
        Guid actorAccountId,
        string reason,
        DateTimeOffset now,
        OrganizationAccountAssignmentKind kind,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        var table = kind == OrganizationAccountAssignmentKind.Branch
            ? "organization.account_branch_assignments"
            : "organization.account_warehouse_assignments";
        await using var command = new NpgsqlCommand($"""
            UPDATE {table}
               SET lifecycle_state = 'REVOKED',
                   row_version = row_version + 1,
                   revoked_at_utc = @revoked_at,
                   revoked_by_account_id = @actor,
                   revocation_reason = @reason
             WHERE assignment_id = @assignment_id
               AND lifecycle_state = 'ACTIVE'
               AND revoked_at_utc IS NULL
            RETURNING row_version;
            """, connection, transaction);
        command.Parameters.Add("revoked_at", NpgsqlDbType.TimestampTz).Value = now;
        command.Parameters.AddWithValue("actor", actorAccountId);
        command.Parameters.AddWithValue("reason", reason);
        command.Parameters.AddWithValue("assignment_id", assignmentId);
        var result = await command.ExecuteScalarAsync(cancellationToken);
        if (result is not long version || version <= 1)
            throw new InvalidOperationException("The active Organization assignment could not be revoked atomically.");
        return version;
    }

    private static async Task<DateTimeOffset> ReadDatabaseTimeAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("SELECT clock_timestamp();", connection, transaction);
        return (DateTimeOffset)(await command.ExecuteScalarAsync(cancellationToken)
            ?? throw new InvalidOperationException("PostgreSQL did not return the assignment timestamp."));
    }

    private static async Task AcquireAccountAssignmentLockAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        Guid accountId,
        CancellationToken cancellationToken)
    {
        var digest = SHA256.HashData(Encoding.UTF8.GetBytes(
            $"MDGsm.Organization.AccountAssignments.v1|{accountId:D}"));
        var lockKey = BinaryPrimitives.ReadInt64BigEndian(digest);
        await using var command = new NpgsqlCommand(
            "SELECT pg_advisory_xact_lock(@lock_key);",
            connection,
            transaction);
        command.Parameters.AddWithValue("lock_key", lockKey);
        await command.ExecuteScalarAsync(cancellationToken);
    }

    private static IPostgresOrganizationTransaction RequireTransaction(
        DbConnection connection,
        DbTransaction transaction)
    {
        ArgumentNullException.ThrowIfNull(connection);
        ArgumentNullException.ThrowIfNull(transaction);
        if (connection is not NpgsqlConnection postgresConnection
            || transaction is not NpgsqlTransaction postgresTransaction
            || postgresConnection.State != ConnectionState.Open
            || !ReferenceEquals(postgresTransaction.Connection, postgresConnection))
        {
            throw new InvalidOperationException("A live Npgsql connection and its exact active transaction are required.");
        }

        return new EnlistedOrganizationTransaction(postgresConnection, postgresTransaction);
    }

    private static void EnsureAccountId(Guid accountId)
    {
        if (accountId == Guid.Empty)
            throw new ArgumentException("AccountId cannot be empty.", nameof(accountId));
    }

    private static void EnsureCorrelationId(Guid correlationId)
    {
        if (correlationId == Guid.Empty)
            throw new ArgumentException("CorrelationId cannot be empty.", nameof(correlationId));
    }

    private static void EnsureReason(string reason)
    {
        if (string.IsNullOrWhiteSpace(reason) || reason.Trim().Length > 500)
            throw new ArgumentException("A non-empty assignment reason up to 500 characters is required.", nameof(reason));
    }

    private sealed record DefaultBranch(Guid BranchId, string Code, string Name);
    private sealed record DefaultWarehouse(Guid WarehouseId, Guid BranchId, string Code, string Name);
    private sealed record DefaultResources(
        Guid OrganizationId,
        Guid BranchId,
        string BranchCode,
        string BranchName,
        Guid WarehouseId,
        Guid WarehouseBranchId,
        string WarehouseCode,
        string WarehouseName);
    private sealed record ActiveBranchAssignment(Guid AssignmentId, Guid BranchId, long RowVersion);
    private sealed record ActiveWarehouseAssignment(Guid AssignmentId, Guid WarehouseId, long RowVersion);
    private sealed record AssignmentCandidate(Guid AssignmentId, Guid ResourceId, Guid BranchId);

    /// <summary>
    /// Borrowed transaction participant. It lets the canonical History writer use the exact
    /// host transaction without taking ownership or committing/disposing it.
    /// </summary>
    private sealed class EnlistedOrganizationTransaction(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction) : IPostgresOrganizationTransaction
    {
        public NpgsqlConnection Connection { get; } = connection;
        public NpgsqlTransaction Transaction { get; } = transaction;
        public bool IsCompleted =>
            Connection.State != ConnectionState.Open
            || !ReferenceEquals(Transaction.Connection, Connection);

        public ValueTask CommitAsync(CancellationToken cancellationToken) =>
            throw new InvalidOperationException("An enlisted Organization transaction is owned by its host.");

        public ValueTask RollbackAsync(CancellationToken cancellationToken) =>
            throw new InvalidOperationException("An enlisted Organization transaction is owned by its host.");

        public ValueTask DisposeAsync() => ValueTask.CompletedTask;
    }
}
