using System.Data;
using System.Data.Common;
using System.Security.Cryptography;
using System.Text;
using MDGsm.Organization.Application;
using MDGsm.Organization.Contracts;
using MDGsm.Organization.Domain;
using Npgsql;
using NpgsqlTypes;

namespace MDGsm.Organization.Infrastructure;

/// <summary>
/// PostgreSQL maker-checker workflow for ordinary account-to-Branch/Warehouse assignments.
/// Every command participates in the caller's transaction; authorization, assignment rows,
/// approval state, immutable History, command receipts and AuditIntent are atomic.
/// </summary>
public sealed class PostgresOrganizationAccountAssignmentWorkflow(
    IOrganizationAccountAccessUserAuthorization userAuthorization,
    IOrganizationHistoryWriter history,
    IOrganizationAccountAccessAuditOutbox auditOutbox,
    TimeSpan? requestLifetime = null)
    : IOrganizationAccountAssignmentWorkflow
{
    private readonly IOrganizationAccountAccessUserAuthorization _userAuthorization =
        userAuthorization ?? throw new ArgumentNullException(nameof(userAuthorization));
    private readonly IOrganizationHistoryWriter _history =
        history ?? throw new ArgumentNullException(nameof(history));
    private readonly IOrganizationAccountAccessAuditOutbox _auditOutbox =
        auditOutbox ?? throw new ArgumentNullException(nameof(auditOutbox));
    private readonly TimeSpan _requestLifetime = requestLifetime switch
    {
        null => TimeSpan.FromMinutes(30),
        { } lifetime when lifetime > TimeSpan.Zero && lifetime <= TimeSpan.FromDays(7) => lifetime,
        _ => throw new ArgumentOutOfRangeException(nameof(requestLifetime),
            "Organization assignment request lifetime must be greater than zero and at most seven days.")
    };

    public async Task<OrganizationAccountAssignmentWorkflowReceipt> RequestAsync(
        OrganizationAccountAssignmentRequestCommand command,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(command);
        var postgres = RequireTransaction(connection, transaction);
        ValidateRequestCommand(command);
        var reason = NormalizeReason(command.Reason);
        var permissionKey = PermissionFor(command.Action);
        var authorization = await AuthorizeAsync(
            permissionKey, postgres.Connection, postgres.Transaction, cancellationToken);
        var actor = authorization.ActorAccountId!.Value;
        var session = authorization.SessionId!.Value;
        var credentialVersion = authorization.CredentialVersion!.Value;

        if (actor == command.TargetAccountId)
            throw new UnauthorizedAccessException("An account cannot request its own Organization assignment.");

        var payloadDigest = ComputeDigest(
            actor, session, credentialVersion,
            command.TargetAccountId, command.AssignmentKind, command.Action,
            command.ResourceId, command.CurrentAssignmentId, command.ExpectedResourceId, reason);

        await AcquireNamedLockAsync(
            postgres.Connection, postgres.Transaction,
            "MDGsm.Organization.Assignment.Command.v1|" + command.CorrelationId.ToString("D"),
            cancellationToken);

        var replay = await ReadReceiptAsync(
            command.CorrelationId, postgres.Connection, postgres.Transaction, cancellationToken);
        if (replay is not null)
            return ValidateReplay(replay, actor, "REQUEST", payloadDigest);

        await AcquireAccountLockAsync(
            command.TargetAccountId, postgres.Connection, postgres.Transaction, cancellationToken);
        var organizationId = await LockSingleActiveOrganizationAsync(
            postgres.Connection, postgres.Transaction, cancellationToken);

        await EnsureTargetAccountEnabledAsync(
            command.TargetAccountId, postgres.Connection, postgres.Transaction, cancellationToken);
        await EnsureActiveResourceAsync(
            command.AssignmentKind, command.ResourceId, organizationId,
            postgres.Connection, postgres.Transaction, cancellationToken);

        var now = await ReadDatabaseTimeAsync(postgres.Connection, postgres.Transaction, cancellationToken);
        await ExpireStalePendingRequestAsync(
            command.TargetAccountId,
            command.AssignmentKind,
            organizationId,
            now,
            postgres.Connection,
            postgres.Transaction,
            cancellationToken);

        var activeCount = await CountActiveAssignmentsAsync(
            command.TargetAccountId, command.AssignmentKind,
            postgres.Connection, postgres.Transaction, cancellationToken);
        CurrentAssignment? current = null;

        switch (command.Action)
        {
            case OrganizationAssignmentAction.Grant:
                if (command.CurrentAssignmentId is not null || command.ExpectedResourceId is not null)
                    throw new ArgumentException("A grant cannot include an existing assignment reference.");
                if (activeCount != 0)
                    throw new InvalidOperationException("An active assignment of this kind already exists; use Change or Revoke.");
                break;

            case OrganizationAssignmentAction.Change:
                if (command.CurrentAssignmentId is not { } changeId
                    || command.ExpectedResourceId is not { } expected
                    || expected == command.ResourceId
                    || activeCount != 1)
                    throw new ArgumentException("A change requires one exact current assignment and a different active target resource.");
                current = await LockCurrentAssignmentAsync(
                    command.TargetAccountId, changeId, command.AssignmentKind,
                    organizationId, postgres.Connection, postgres.Transaction, cancellationToken);
                if (current.ResourceId != expected)
                    throw new InvalidOperationException("The current assignment changed; reload before requesting a change.");
                break;

            case OrganizationAssignmentAction.Revoke:
                if (command.CurrentAssignmentId is not { } revokeId
                    || command.ExpectedResourceId is not { } revokeExpected
                    || revokeExpected != command.ResourceId
                    || activeCount != 1)
                    throw new ArgumentException("A revoke requires the exact active assignment and resource.");
                current = await LockCurrentAssignmentAsync(
                    command.TargetAccountId, revokeId, command.AssignmentKind,
                    organizationId, postgres.Connection, postgres.Transaction, cancellationToken);
                if (current.ResourceId != revokeExpected)
                    throw new InvalidOperationException("The current assignment changed; reload before requesting revocation.");
                break;

            default:
                throw new ArgumentOutOfRangeException(nameof(command.Action));
        }

        var requestId = Guid.CreateVersion7();
        var expiresAt = now.Add(_requestLifetime);

        await using (var insert = new NpgsqlCommand("""
            INSERT INTO organization.account_assignment_approval_requests
            (
                request_id, organization_id, target_account_id, assignment_kind, action_code,
                resource_id, current_assignment_id, expected_resource_id,
                requested_by_account_id, requested_by_session_id, requested_by_credential_version,
                requested_permission_key, reason, request_correlation_id, request_payload_digest,
                requested_at_utc, expires_at_utc
            )
            VALUES
            (
                @request_id, @organization_id, @target_account_id, @assignment_kind, @action_code,
                @resource_id, @current_assignment_id, @expected_resource_id,
                @actor, @session, @credential_version, @permission, @reason,
                @correlation_id, @payload_digest, @requested_at, @expires_at
            );
            """, postgres.Connection, postgres.Transaction))
        {
            insert.Parameters.AddWithValue("request_id", requestId);
            insert.Parameters.AddWithValue("organization_id", organizationId);
            insert.Parameters.AddWithValue("target_account_id", command.TargetAccountId);
            insert.Parameters.AddWithValue("assignment_kind", KindCode(command.AssignmentKind));
            insert.Parameters.AddWithValue("action_code", ActionCode(command.Action));
            insert.Parameters.AddWithValue("resource_id", command.ResourceId);
            AddNullableGuid(insert, "current_assignment_id", command.CurrentAssignmentId);
            AddNullableGuid(insert, "expected_resource_id", command.ExpectedResourceId);
            insert.Parameters.AddWithValue("actor", actor);
            insert.Parameters.AddWithValue("session", session);
            insert.Parameters.AddWithValue("credential_version", credentialVersion);
            insert.Parameters.AddWithValue("permission", permissionKey);
            insert.Parameters.AddWithValue("reason", reason);
            insert.Parameters.AddWithValue("correlation_id", command.CorrelationId);
            insert.Parameters.AddWithValue("payload_digest", payloadDigest);
            insert.Parameters.AddWithValue("requested_at", now);
            insert.Parameters.AddWithValue("expires_at", expiresAt);
            await insert.ExecuteNonQueryAsync(cancellationToken);
        }

        var requestedResourceBefore = command.Action switch
        {
            OrganizationAssignmentAction.Change => command.ExpectedResourceId!.Value.ToString("D"),
            OrganizationAssignmentAction.Revoke => command.ExpectedResourceId!.Value.ToString("D"),
            _ => null
        };
        var requestedResourceAfter = command.Action == OrganizationAssignmentAction.Revoke
            ? null
            : command.ResourceId.ToString("D");
        var changes = new List<OrganizationHistoryChange>
        {
            OrganizationHistoryChange.Create(OrganizationHistoryField.AccountReference, null,
                command.TargetAccountId.ToString("D")),
            OrganizationHistoryChange.Create(OrganizationHistoryField.AssignmentStatus, null, "PENDING")
        };
        changes.Add(OrganizationHistoryChange.Create(ResourceField(command.AssignmentKind),
            requestedResourceBefore, requestedResourceAfter));

        var requestHistory = OrganizationHistoryRecord.Create(
            Guid.CreateVersion7(),
            AccountReference.From(actor),
            AccountReference.From(command.TargetAccountId),
            null,
            OrganizationHistoryApprovalMode.NotRequired,
            new OrganizationResourceReference(OrganizationResourceKind.Organization, organizationId),
            "organization.account.assignment.approval.requested",
            reason,
            now,
            now,
            await NextAggregateVersionAsync(
                OrganizationResourceKind.Organization, organizationId,
                postgres.Connection, postgres.Transaction, cancellationToken),
            "organization.account.assignment.request:" + requestId.ToString("D"),
            command.CorrelationId,
            changes);
        await AppendHistoryAsync(
            requestHistory, postgres.Connection, postgres.Transaction, cancellationToken);

        await InsertReceiptAsync(
            command.CorrelationId, requestId, actor, "REQUEST", payloadDigest, "PENDING",
            postgres.Connection, postgres.Transaction, cancellationToken);

        return new OrganizationAccountAssignmentWorkflowReceipt(requestId, "PENDING", null, false);
    }

    public Task<OrganizationAccountAssignmentWorkflowReceipt> ApproveAsync(
        OrganizationAccountAssignmentDecisionCommand command,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken) =>
        DecideAsync(command, approve: true, connection, transaction, cancellationToken);

    public Task<OrganizationAccountAssignmentWorkflowReceipt> RejectAsync(
        OrganizationAccountAssignmentDecisionCommand command,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken) =>
        DecideAsync(command, approve: false, connection, transaction, cancellationToken);

    public async Task<IReadOnlyList<OrganizationAccountAssignmentRequestView>> ReadPendingAsync(
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken)
    {
        var postgres = RequireTransaction(connection, transaction);
        await AuthorizeAsync(
            "organization.assignments.read", postgres.Connection, postgres.Transaction, cancellationToken);

        await using var command = new NpgsqlCommand("""
            SELECT request_id, organization_id, target_account_id, assignment_kind,
                   action_code, resource_id, current_assignment_id, expected_resource_id,
                   requested_by_account_id, reason, requested_at_utc, expires_at_utc, status_code
              FROM organization.account_assignment_approval_requests
             WHERE status_code = 'PENDING'
               AND expires_at_utc > clock_timestamp()
               AND organization_id IN (
                   SELECT organization_id
                     FROM organization.organizations
                    WHERE status_code = 'ACTIVE'
               )
             ORDER BY requested_at_utc, request_id
             LIMIT 100;
            """, postgres.Connection, postgres.Transaction);
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        var result = new List<OrganizationAccountAssignmentRequestView>();
        while (await reader.ReadAsync(cancellationToken))
        {
            result.Add(new OrganizationAccountAssignmentRequestView(
                reader.GetGuid(0),
                reader.GetGuid(1),
                reader.GetGuid(2),
                ParseKind(reader.GetString(3)),
                ParseAction(reader.GetString(4)),
                reader.GetGuid(5),
                reader.IsDBNull(6) ? null : reader.GetGuid(6),
                reader.IsDBNull(7) ? null : reader.GetGuid(7),
                reader.GetGuid(8),
                reader.GetString(9),
                AsUtc(reader.GetDateTime(10)),
                AsUtc(reader.GetDateTime(11)),
                reader.GetString(12)));
        }
        return result;
    }

    private async Task<OrganizationAccountAssignmentWorkflowReceipt> DecideAsync(
        OrganizationAccountAssignmentDecisionCommand command,
        bool approve,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(command);
        if (command.RequestId == Guid.Empty || command.CorrelationId == Guid.Empty)
            throw new ArgumentException("RequestId and CorrelationId are required.");
        var reason = NormalizeReason(command.Reason);
        var postgres = RequireTransaction(connection, transaction);
        var authorization = await AuthorizeAsync(
            "organization.assignments.approve", postgres.Connection, postgres.Transaction, cancellationToken);
        var approver = authorization.ActorAccountId!.Value;
        var session = authorization.SessionId!.Value;
        var credentialVersion = authorization.CredentialVersion!.Value;
        var commandCode = approve ? "APPROVE" : "REJECT";
        var digest = ComputeDecisionDigest(
            approver, session, credentialVersion, command.RequestId, commandCode, reason);

        await AcquireNamedLockAsync(
            postgres.Connection, postgres.Transaction,
            "MDGsm.Organization.Assignment.Command.v1|" + command.CorrelationId.ToString("D"),
            cancellationToken);

        var replay = await ReadReceiptAsync(
            command.CorrelationId, postgres.Connection, postgres.Transaction, cancellationToken);
        if (replay is not null)
            return ValidateReplay(replay, approver, commandCode, digest);

        var target = await ReadRequestTargetSnapshotAsync(
            command.RequestId, postgres.Connection, postgres.Transaction, cancellationToken);
        if (target is null)
            throw new KeyNotFoundException("Organization assignment approval request was not found.");
        if (approver == target.Value.RequestedByAccountId || approver == target.Value.TargetAccountId)
            throw new UnauthorizedAccessException("The request maker and target Account cannot approve or reject the same request.");

        await AcquireAccountLockAsync(
            target.Value.TargetAccountId, postgres.Connection, postgres.Transaction, cancellationToken);
        var organizationId = await LockSingleActiveOrganizationAsync(
            postgres.Connection, postgres.Transaction, cancellationToken);
        if (organizationId != target.Value.OrganizationId)
            throw new InvalidOperationException("The request belongs to a different or inactive Organization.");

        var request = await ReadRequestForUpdateAsync(
            command.RequestId, postgres.Connection, postgres.Transaction, cancellationToken)
            ?? throw new KeyNotFoundException("Organization assignment approval request was not found.");

        if (!StringComparer.Ordinal.Equals(request.StatusCode, "PENDING"))
            throw new InvalidOperationException("Only a PENDING assignment request can receive a decision.");

        var now = await ReadDatabaseTimeAsync(postgres.Connection, postgres.Transaction, cancellationToken);
        if (now >= request.ExpiresAtUtc)
        {
            await ExpirePendingRequestAsync(
                request,
                command.CorrelationId,
                digest,
                "The assignment approval request expired before a second decision was made.",
                now,
                approver,
                commandCode,
                postgres.Connection,
                postgres.Transaction,
                cancellationToken);
            return new OrganizationAccountAssignmentWorkflowReceipt(
                request.RequestId, "EXPIRED", null, false);
        }

        Guid? resultAssignmentId = null;
        if (approve)
        {
            await EnsureTargetAccountEnabledAsync(
                request.TargetAccountId, postgres.Connection, postgres.Transaction, cancellationToken);
            var originalPermissionIsLive = await IsOriginalRequesterPermissionLiveAsync(
                request, postgres.Connection, postgres.Transaction, cancellationToken);
            if (!originalPermissionIsLive)
                throw new UnauthorizedAccessException("The request maker's original permission or session is no longer active.");

            await EnsureActiveResourceAsync(
                request.AssignmentKind, request.ResourceId, organizationId,
                postgres.Connection, postgres.Transaction, cancellationToken);
            var current = await RevalidateCurrentAssignmentAsync(
                request, postgres.Connection, postgres.Transaction, cancellationToken);
            resultAssignmentId = await ApplyApprovedAssignmentAsync(
                request, current, approver, reason, now,
                postgres.Connection, postgres.Transaction, cancellationToken);
        }

        await using (var update = new NpgsqlCommand("""
            UPDATE organization.account_assignment_approval_requests
               SET status_code = @status,
                   decided_by_account_id = @approver,
                   decision_reason = @reason,
                   decision_correlation_id = @correlation_id,
                   decision_payload_digest = @payload_digest,
                   decided_at_utc = @decided_at,
                   result_assignment_id = @result_assignment_id
             WHERE request_id = @request_id
               AND status_code = 'PENDING';
            """, postgres.Connection, postgres.Transaction))
        {
            update.Parameters.AddWithValue("status", approve ? "APPROVED" : "REJECTED");
            update.Parameters.AddWithValue("approver", approver);
            update.Parameters.AddWithValue("reason", reason);
            update.Parameters.AddWithValue("correlation_id", command.CorrelationId);
            update.Parameters.AddWithValue("payload_digest", digest);
            update.Parameters.AddWithValue("decided_at", now);
            AddNullableGuid(update, "result_assignment_id", resultAssignmentId);
            update.Parameters.AddWithValue("request_id", request.RequestId);
            if (await update.ExecuteNonQueryAsync(cancellationToken) != 1)
                throw new InvalidOperationException("The pending Organization approval request changed during its decision.");
        }

        var decisionHistory = OrganizationHistoryRecord.Create(
            Guid.CreateVersion7(),
            AccountReference.From(request.RequestedByAccountId),
            AccountReference.From(request.TargetAccountId),
            AccountReference.From(approver),
            OrganizationHistoryApprovalMode.DistinctSecondApprover,
            new OrganizationResourceReference(OrganizationResourceKind.Organization, organizationId),
            approve
                ? "organization.account.assignment.approval.approved"
                : "organization.account.assignment.approval.rejected",
            reason,
            now,
            now,
            await NextAggregateVersionAsync(
                OrganizationResourceKind.Organization, organizationId,
                postgres.Connection, postgres.Transaction, cancellationToken),
            "organization.account.assignment.decision:" + command.CorrelationId.ToString("D"),
            command.CorrelationId,
            [
                OrganizationHistoryChange.Create(
                    OrganizationHistoryField.AssignmentStatus,
                    "PENDING",
                    approve ? "APPROVED" : "REJECTED")
            ]);
        await AppendHistoryAsync(
            decisionHistory, postgres.Connection, postgres.Transaction, cancellationToken);

        var status = approve ? "APPROVED" : "REJECTED";
        await InsertReceiptAsync(
            command.CorrelationId, request.RequestId, approver, commandCode, digest, status,
            postgres.Connection, postgres.Transaction, cancellationToken);

        return new OrganizationAccountAssignmentWorkflowReceipt(
            request.RequestId, status, resultAssignmentId, false);
    }

    private async Task<Guid?> ApplyApprovedAssignmentAsync(
        ApprovalRequest request,
        CurrentAssignment? current,
        Guid approverAccountId,
        string decisionReason,
        DateTimeOffset now,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        if (request.ActionCode is "CHANGE" or "REVOKE")
        {
            if (current is null)
                throw new InvalidOperationException("The exact current assignment no longer exists.");
            await RevokeAssignmentRowAsync(
                current.AssignmentId, approverAccountId, decisionReason, now,
                request.AssignmentKind, connection, transaction, cancellationToken);
            await AppendAssignmentHistoryAsync(
                request,
                current.AssignmentId,
                request.AssignmentKind,
                "organization.account." + KindCode(request.AssignmentKind).ToLowerInvariant() + ".assignment.revoked",
                current.ResourceId,
                null,
                "ACTIVE",
                "REVOKED",
                now,
                approverAccountId,
                connection,
                transaction,
                cancellationToken);
        }

        if (request.ActionCode == "REVOKE")
            return null;

        var newAssignmentId = Guid.CreateVersion7();
        await InsertAssignmentAsync(
            newAssignmentId,
            request.TargetAccountId,
            request.AssignmentKind,
            request.ResourceId,
            approverAccountId,
            request.Reason,
            request.RequestCorrelationId,
            now,
            connection,
            transaction,
            cancellationToken);

        await AppendAssignmentHistoryAsync(
            request,
            newAssignmentId,
            request.AssignmentKind,
            request.ActionCode == "CHANGE"
                ? "organization.account." + KindCode(request.AssignmentKind).ToLowerInvariant() + ".assignment.changed"
                : "organization.account." + KindCode(request.AssignmentKind).ToLowerInvariant() + ".assignment.created",
            request.ActionCode == "CHANGE" ? request.ExpectedResourceId : null,
            request.ResourceId,
            null,
            "ACTIVE",
            now,
            approverAccountId,
            connection,
            transaction,
            cancellationToken);

        return newAssignmentId;
    }

    private async Task AppendAssignmentHistoryAsync(
        ApprovalRequest request,
        Guid assignmentId,
        OrganizationAccountAssignmentKind kind,
        string operationCode,
        Guid? resourceBefore,
        Guid? resourceAfter,
        string? statusBefore,
        string? statusAfter,
        DateTimeOffset now,
        Guid approverAccountId,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        var changes = new List<OrganizationHistoryChange>
        {
            OrganizationHistoryChange.Create(
                OrganizationHistoryField.AssignmentStatus, statusBefore, statusAfter)
        };
        if (resourceBefore != resourceAfter)
            changes.Add(OrganizationHistoryChange.Create(
                ResourceField(kind),
                resourceBefore?.ToString("D"),
                resourceAfter?.ToString("D")));
        if (operationCode.EndsWith(".created", StringComparison.Ordinal)
            || operationCode.EndsWith(".changed", StringComparison.Ordinal))
            changes.Add(OrganizationHistoryChange.Create(
                OrganizationHistoryField.AccountReference, null, request.TargetAccountId.ToString("D")));

        var resourceKind = kind == OrganizationAccountAssignmentKind.Branch
            ? OrganizationResourceKind.AccountBranchAssignment
            : OrganizationResourceKind.AccountWarehouseAssignment;
        var record = OrganizationHistoryRecord.Create(
            Guid.CreateVersion7(),
            AccountReference.From(request.RequestedByAccountId),
            AccountReference.From(request.TargetAccountId),
            AccountReference.From(approverAccountId),
            OrganizationHistoryApprovalMode.DistinctSecondApprover,
            new OrganizationResourceReference(resourceKind, assignmentId),
            operationCode,
            request.Reason,
            now,
            now,
            await NextAggregateVersionAsync(resourceKind, assignmentId, connection, transaction, cancellationToken),
            "organization.account.assignment.applied:" + assignmentId.ToString("D") + ":" + operationCode,
            request.RequestCorrelationId,
            changes);
        await AppendHistoryAsync(record, connection, transaction, cancellationToken);
    }

    private async Task<CurrentAssignment?> RevalidateCurrentAssignmentAsync(
        ApprovalRequest request,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        var activeCount = await CountActiveAssignmentsAsync(
            request.TargetAccountId, request.AssignmentKind, connection, transaction, cancellationToken);

        if (request.ActionCode == "GRANT")
        {
            if (activeCount != 0
                || request.CurrentAssignmentId is not null
                || request.ExpectedResourceId is not null)
                throw new InvalidOperationException("The target now has an active assignment; the original grant request is stale.");
            return null;
        }

        if (activeCount != 1
            || request.CurrentAssignmentId is not { } assignmentId
            || request.ExpectedResourceId is not { } expectedResource)
            throw new InvalidOperationException("The exact current assignment is no longer active.");

        var current = await LockCurrentAssignmentAsync(
            request.TargetAccountId, assignmentId, request.AssignmentKind,
            request.OrganizationId, connection, transaction, cancellationToken);
        if (current.ResourceId != expectedResource)
            throw new InvalidOperationException("The exact current assignment was changed after the request was submitted.");
        return current;
    }

    private async Task<CurrentAssignment> LockCurrentAssignmentAsync(
        Guid accountId,
        Guid assignmentId,
        OrganizationAccountAssignmentKind kind,
        Guid organizationId,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        var sql = kind == OrganizationAccountAssignmentKind.Branch
            ? """
              SELECT assignment.assignment_id, assignment.branch_id
                FROM organization.account_branch_assignments assignment
                JOIN organization.branches branch ON branch.branch_id = assignment.branch_id
               WHERE assignment.assignment_id = @assignment_id
                 AND assignment.account_id = @account_id
                 AND assignment.lifecycle_state = 'ACTIVE'
                 AND assignment.revoked_at_utc IS NULL
                 AND branch.organization_id = @organization_id
                 AND branch.lifecycle_state = 'ACTIVE'
               FOR UPDATE OF assignment, branch;
              """
            : """
              SELECT assignment.assignment_id, assignment.warehouse_id
                FROM organization.account_warehouse_assignments assignment
                JOIN organization.warehouses warehouse ON warehouse.warehouse_id = assignment.warehouse_id
                JOIN organization.branches branch ON branch.branch_id = warehouse.branch_id
               WHERE assignment.assignment_id = @assignment_id
                 AND assignment.account_id = @account_id
                 AND assignment.lifecycle_state = 'ACTIVE'
                 AND assignment.revoked_at_utc IS NULL
                 AND warehouse.organization_id = @organization_id
                 AND warehouse.lifecycle_state = 'ACTIVE'
                 AND branch.organization_id = @organization_id
                 AND branch.lifecycle_state = 'ACTIVE'
               FOR UPDATE OF assignment, warehouse, branch;
              """;

        await using var command = new NpgsqlCommand(sql, connection, transaction);
        command.Parameters.AddWithValue("assignment_id", assignmentId);
        command.Parameters.AddWithValue("account_id", accountId);
        command.Parameters.AddWithValue("organization_id", organizationId);
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            throw new InvalidOperationException("The exact current Branch/Warehouse assignment is not active.");
        var current = new CurrentAssignment(reader.GetGuid(0), reader.GetGuid(1));
        if (await reader.ReadAsync(cancellationToken))
            throw new InvalidOperationException("The exact current assignment identifier is not unique.");
        return current;
    }

    private static async Task EnsureActiveResourceAsync(
        OrganizationAccountAssignmentKind kind,
        Guid resourceId,
        Guid organizationId,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        var sql = kind == OrganizationAccountAssignmentKind.Branch
            ? """
              SELECT branch.branch_id
                FROM organization.branches branch
               WHERE branch.branch_id = @resource_id
                 AND branch.organization_id = @organization_id
                 AND branch.lifecycle_state = 'ACTIVE'
               FOR SHARE OF branch;
              """
            : """
              SELECT warehouse.warehouse_id
                FROM organization.warehouses warehouse
                JOIN organization.branches branch ON branch.branch_id = warehouse.branch_id
               WHERE warehouse.warehouse_id = @resource_id
                 AND warehouse.organization_id = @organization_id
                 AND warehouse.lifecycle_state = 'ACTIVE'
                 AND branch.organization_id = @organization_id
                 AND branch.lifecycle_state = 'ACTIVE'
               FOR SHARE OF warehouse, branch;
              """;
        await using var command = new NpgsqlCommand(sql, connection, transaction);
        command.Parameters.AddWithValue("resource_id", resourceId);
        command.Parameters.AddWithValue("organization_id", organizationId);
        if (await command.ExecuteScalarAsync(cancellationToken) is not Guid)
            throw new InvalidOperationException("The exact Branch/Warehouse or its active parent Branch does not exist.");
    }

    private static async Task<Guid> LockSingleActiveOrganizationAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            SELECT organization_id
              FROM organization.organizations
             WHERE status_code = 'ACTIVE'
             ORDER BY organization_id
             FOR UPDATE;
            """, connection, transaction);
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            throw new InvalidOperationException("No active Organization is available.");
        var organizationId = reader.GetGuid(0);
        if (await reader.ReadAsync(cancellationToken))
            throw new InvalidOperationException("Organization assignment workflow requires exactly one active Organization.");
        return organizationId;
    }

    private static async Task EnsureTargetAccountEnabledAsync(
        Guid accountId,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand(
            "SELECT identity.is_enabled_account(@account_id);", connection, transaction);
        command.Parameters.AddWithValue("account_id", accountId);
        if (await command.ExecuteScalarAsync(cancellationToken) is not true)
            throw new InvalidOperationException("The target IdentityAccess Account does not exist or is disabled.");
    }

    private static async Task<bool> IsOriginalRequesterPermissionLiveAsync(
        ApprovalRequest request,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            SELECT identity.has_live_account_permission(
                @account_id, @session_id, @credential_version, @permission_key);
            """, connection, transaction);
        command.Parameters.AddWithValue("account_id", request.RequestedByAccountId);
        command.Parameters.AddWithValue("session_id", request.RequestedBySessionId);
        command.Parameters.AddWithValue("credential_version", request.RequestedByCredentialVersion);
        command.Parameters.AddWithValue("permission_key", request.RequestedPermissionKey);
        return await command.ExecuteScalarAsync(cancellationToken) is true;
    }

    private async ValueTask<OrganizationAccountAccessUserAuthorizationDecision> AuthorizeAsync(
        string permissionKey,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        var decision = await _userAuthorization.AuthorizePermissionInTransactionAsync(
            permissionKey, connection, transaction, cancellationToken);
        if (decision.Status == OrganizationAccountAccessUserAuthorizationStatus.Unavailable)
            throw new OrganizationAssignmentAuthorizationUnavailableException(decision.ReasonCode);
        if (!decision.IsAllowed)
            throw new UnauthorizedAccessException("A current exact IdentityAccess User Grant is required.");
        return decision;
    }

    private async ValueTask AppendHistoryAsync(
        OrganizationHistoryRecord record,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var enlisted = new EnlistedOrganizationTransaction(connection, transaction);
        await _history.AppendAsync(record, enlisted, cancellationToken);
        await _auditOutbox.EnqueueAsync(connection, transaction, record, cancellationToken);
    }

    private static async Task<RequestTarget?> ReadRequestTargetSnapshotAsync(
        Guid requestId,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            SELECT target_account_id, organization_id, requested_by_account_id
              FROM organization.account_assignment_approval_requests
             WHERE request_id = @request_id;
            """, connection, transaction);
        command.Parameters.AddWithValue("request_id", requestId);
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            return null;
        return new RequestTarget(reader.GetGuid(0), reader.GetGuid(1), reader.GetGuid(2));
    }

    private static async Task<ApprovalRequest?> ReadRequestForUpdateAsync(
        Guid requestId,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            SELECT request_id, organization_id, target_account_id, assignment_kind, action_code,
                   resource_id, current_assignment_id, expected_resource_id,
                   requested_by_account_id, requested_by_session_id, requested_by_credential_version,
                   requested_permission_key, reason, request_correlation_id, status_code, expires_at_utc
              FROM organization.account_assignment_approval_requests
             WHERE request_id = @request_id
             FOR UPDATE;
            """, connection, transaction);
        command.Parameters.AddWithValue("request_id", requestId);
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            return null;
        return new ApprovalRequest(
            reader.GetGuid(0),
            reader.GetGuid(1),
            reader.GetGuid(2),
            ParseKind(reader.GetString(3)),
            reader.GetString(4),
            reader.GetGuid(5),
            reader.IsDBNull(6) ? null : reader.GetGuid(6),
            reader.IsDBNull(7) ? null : reader.GetGuid(7),
            reader.GetGuid(8),
            reader.GetGuid(9),
            reader.GetInt64(10),
            reader.GetString(11),
            reader.GetString(12),
            reader.GetGuid(13),
            reader.GetString(14),
            AsUtc(reader.GetDateTime(15)));
    }

    private static async Task<int> CountActiveAssignmentsAsync(
        Guid accountId,
        OrganizationAccountAssignmentKind kind,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        var table = kind == OrganizationAccountAssignmentKind.Branch
            ? "organization.account_branch_assignments"
            : "organization.account_warehouse_assignments";
        await using var command = new NpgsqlCommand($"""
            SELECT count(*)::integer
              FROM {table}
             WHERE account_id = @account_id
               AND lifecycle_state = 'ACTIVE'
               AND revoked_at_utc IS NULL;
            """, connection, transaction);
        command.Parameters.AddWithValue("account_id", accountId);
        return (int)(await command.ExecuteScalarAsync(cancellationToken)
            ?? throw new InvalidOperationException("Active assignment count was not returned."));
    }

    private static async Task InsertAssignmentAsync(
        Guid assignmentId,
        Guid accountId,
        OrganizationAccountAssignmentKind kind,
        Guid resourceId,
        Guid assignedByAccountId,
        string reason,
        Guid correlationId,
        DateTimeOffset now,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        var table = kind == OrganizationAccountAssignmentKind.Branch
            ? "organization.account_branch_assignments"
            : "organization.account_warehouse_assignments";
        var resourceColumn = kind == OrganizationAccountAssignmentKind.Branch ? "branch_id" : "warehouse_id";
        await using var command = new NpgsqlCommand($"""
            INSERT INTO {table}
                (assignment_id, account_id, {resourceColumn}, lifecycle_state, row_version,
                 assigned_at_utc, assigned_by_account_id, assignment_reason, correlation_id)
            VALUES
                (@assignment_id, @account_id, @resource_id, 'ACTIVE', 1,
                 @assigned_at, @actor, @reason, @correlation_id);
            """, connection, transaction);
        command.Parameters.AddWithValue("assignment_id", assignmentId);
        command.Parameters.AddWithValue("account_id", accountId);
        command.Parameters.AddWithValue("resource_id", resourceId);
        command.Parameters.AddWithValue("assigned_at", now);
        command.Parameters.AddWithValue("actor", assignedByAccountId);
        command.Parameters.AddWithValue("reason", reason);
        command.Parameters.AddWithValue("correlation_id", correlationId);
        await command.ExecuteNonQueryAsync(cancellationToken);
    }

    private static async Task RevokeAssignmentRowAsync(
        Guid assignmentId,
        Guid revokedByAccountId,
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
               AND revoked_at_utc IS NULL;
            """, connection, transaction);
        command.Parameters.AddWithValue("revoked_at", now);
        command.Parameters.AddWithValue("actor", revokedByAccountId);
        command.Parameters.AddWithValue("reason", reason);
        command.Parameters.AddWithValue("assignment_id", assignmentId);
        if (await command.ExecuteNonQueryAsync(cancellationToken) != 1)
            throw new InvalidOperationException("The exact active assignment could not be revoked.");
    }

    private static async Task<long> NextAggregateVersionAsync(
        OrganizationResourceKind kind,
        Guid resourceId,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            SELECT COALESCE(max(aggregate_version), 0) + 1
              FROM organization.relationship_history
             WHERE resource_kind = @resource_kind
               AND resource_id = @resource_id;
            """, connection, transaction);
        command.Parameters.AddWithValue("resource_kind", (short)kind);
        command.Parameters.AddWithValue("resource_id", resourceId);
        return (long)(await command.ExecuteScalarAsync(cancellationToken)
            ?? throw new InvalidOperationException("Organization History aggregate version was not returned."));
    }

    private static async Task<DateTimeOffset> ReadDatabaseTimeAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("SELECT clock_timestamp();", connection, transaction);
        var value = await command.ExecuteScalarAsync(cancellationToken);
        if (value is not DateTime utc || utc.Kind != DateTimeKind.Utc)
            throw new InvalidOperationException("PostgreSQL did not return a UTC timestamp.");
        return new DateTimeOffset(utc);
    }

    private static async Task AcquireAccountLockAsync(
        Guid accountId,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken) =>
        await AcquireNamedLockAsync(
            connection, transaction,
            "MDGsm.Organization.AccountAssignments.v1|" + accountId.ToString("D"),
            cancellationToken);

    private static async Task AcquireNamedLockAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        string key,
        CancellationToken cancellationToken)
    {
        var digest = SHA256.HashData(Encoding.UTF8.GetBytes(key));
        var lockKey = System.Buffers.Binary.BinaryPrimitives.ReadInt64BigEndian(digest);
        await using var command = new NpgsqlCommand("SELECT pg_advisory_xact_lock(@lock_key);", connection, transaction);
        command.Parameters.AddWithValue("lock_key", lockKey);
        await command.ExecuteNonQueryAsync(cancellationToken);
    }

    private static async Task<ReceiptInfo?> ReadReceiptAsync(
        Guid correlationId,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            SELECT receipt.request_id, receipt.actor_account_id, receipt.command_code,
                   receipt.payload_digest, receipt.result_status_code,
                   CASE WHEN receipt.command_code = 'REQUEST'
                        THEN NULL
                        ELSE request.result_assignment_id
                   END
              FROM organization.account_assignment_command_receipts receipt
              JOIN organization.account_assignment_approval_requests request
                ON request.request_id = receipt.request_id
             WHERE receipt.correlation_id = @correlation_id
             FOR UPDATE OF receipt, request;
            """, connection, transaction);
        command.Parameters.AddWithValue("correlation_id", correlationId);
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            return null;
        return new ReceiptInfo(
            reader.GetGuid(0),
            reader.GetGuid(1),
            reader.GetString(2),
            (byte[])reader[3],
            reader.GetString(4),
            reader.IsDBNull(5) ? null : reader.GetGuid(5));
    }

    private static OrganizationAccountAssignmentWorkflowReceipt ValidateReplay(
        ReceiptInfo receipt,
        Guid actorAccountId,
        string commandCode,
        byte[] digest)
    {
        if (receipt.ActorAccountId != actorAccountId
            || !StringComparer.Ordinal.Equals(receipt.CommandCode, commandCode)
            || receipt.PayloadDigest.Length != digest.Length
            || !CryptographicOperations.FixedTimeEquals(receipt.PayloadDigest, digest))
            throw new InvalidOperationException("The idempotency correlation was already used for a different actor or payload.");

        return new OrganizationAccountAssignmentWorkflowReceipt(
            receipt.RequestId, receipt.ResultStatusCode, receipt.ResultAssignmentId, true);
    }

    private static async Task InsertReceiptAsync(
        Guid correlationId,
        Guid requestId,
        Guid actorAccountId,
        string commandCode,
        byte[] payloadDigest,
        string resultStatus,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            INSERT INTO organization.account_assignment_command_receipts
                (correlation_id, request_id, actor_account_id, command_code,
                 payload_digest, result_status_code)
            VALUES
                (@correlation_id, @request_id, @actor, @command, @digest, @result_status);
            """, connection, transaction);
        command.Parameters.AddWithValue("correlation_id", correlationId);
        command.Parameters.AddWithValue("request_id", requestId);
        command.Parameters.AddWithValue("actor", actorAccountId);
        command.Parameters.AddWithValue("command", commandCode);
        command.Parameters.AddWithValue("digest", payloadDigest);
        command.Parameters.AddWithValue("result_status", resultStatus);
        await command.ExecuteNonQueryAsync(cancellationToken);
    }

    private async Task ExpireStalePendingRequestAsync(
        Guid targetAccountId,
        OrganizationAccountAssignmentKind assignmentKind,
        Guid organizationId,
        DateTimeOffset now,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        Guid? expiredRequestId = null;
        await using (var find = new NpgsqlCommand("""
            SELECT request_id
              FROM organization.account_assignment_approval_requests
             WHERE organization_id = @organization_id
               AND target_account_id = @target_account_id
               AND assignment_kind = @assignment_kind
               AND status_code = 'PENDING'
               AND expires_at_utc <= @now
             ORDER BY requested_at_utc, request_id
             FOR UPDATE;
            """, connection, transaction))
        {
            find.Parameters.AddWithValue("organization_id", organizationId);
            find.Parameters.AddWithValue("target_account_id", targetAccountId);
            find.Parameters.AddWithValue("assignment_kind", KindCode(assignmentKind));
            find.Parameters.AddWithValue("now", now);
            await using var reader = await find.ExecuteReaderAsync(cancellationToken);
            if (await reader.ReadAsync(cancellationToken))
            {
                expiredRequestId = reader.GetGuid(0);
                if (await reader.ReadAsync(cancellationToken))
                    throw new InvalidOperationException("More than one pending Organization assignment request exists for the locked Account and assignment kind.");
            }
        }

        if (expiredRequestId is not { } requestId)
            return;

        var request = await ReadRequestForUpdateAsync(
            requestId, connection, transaction, cancellationToken)
            ?? throw new InvalidOperationException("The expired Organization assignment request disappeared while its Account lock was held.");
        var correlationId = Guid.CreateVersion7();
        var digest = ComputeExpiryDigest(request.RequestId, correlationId, now);
        await ExpirePendingRequestAsync(
            request,
            correlationId,
            digest,
            "The assignment approval request expired before a second decision was made.",
            now,
            null,
            null,
            connection,
            transaction,
            cancellationToken);
    }

    private async Task ExpirePendingRequestAsync(
        ApprovalRequest request,
        Guid correlationId,
        byte[] payloadDigest,
        string decisionReason,
        DateTimeOffset now,
        Guid? receiptActorAccountId,
        string? receiptCommandCode,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        if (correlationId == Guid.Empty || payloadDigest.Length != 32)
            throw new ArgumentException("Organization assignment expiry requires a correlation ID and SHA-256 payload digest.");

        await using (var update = new NpgsqlCommand("""
            UPDATE organization.account_assignment_approval_requests
               SET status_code = 'EXPIRED',
                   decision_reason = @reason,
                   decision_correlation_id = @correlation_id,
                   decision_payload_digest = @payload_digest,
                   decided_at_utc = @decided_at
             WHERE request_id = @request_id
               AND status_code = 'PENDING';
            """, connection, transaction))
        {
            update.Parameters.AddWithValue("reason", decisionReason);
            update.Parameters.AddWithValue("correlation_id", correlationId);
            update.Parameters.AddWithValue("payload_digest", payloadDigest);
            update.Parameters.AddWithValue("decided_at", now);
            update.Parameters.AddWithValue("request_id", request.RequestId);
            if (await update.ExecuteNonQueryAsync(cancellationToken) != 1)
                throw new InvalidOperationException("The pending Organization assignment request changed before it could be expired.");
        }

        var history = OrganizationHistoryRecord.Create(
            Guid.CreateVersion7(),
            AccountReference.From(request.RequestedByAccountId),
            AccountReference.From(request.TargetAccountId),
            null,
            OrganizationHistoryApprovalMode.NotRequired,
            new OrganizationResourceReference(OrganizationResourceKind.Organization, request.OrganizationId),
            "organization.account.assignment.approval.expired",
            decisionReason,
            now,
            now,
            await NextAggregateVersionAsync(
                OrganizationResourceKind.Organization,
                request.OrganizationId,
                connection,
                transaction,
                cancellationToken),
            "organization.account.assignment.expired:" + request.RequestId.ToString("D"),
            correlationId,
            [
                OrganizationHistoryChange.Create(
                    OrganizationHistoryField.AssignmentStatus,
                    "PENDING",
                    "EXPIRED")
            ]);
        await AppendHistoryAsync(history, connection, transaction, cancellationToken);

        if (receiptActorAccountId is { } receiptActor || receiptCommandCode is not null)
        {
            if (receiptActorAccountId is not { } actor || string.IsNullOrWhiteSpace(receiptCommandCode))
                throw new InvalidOperationException("Expiry command receipt actor and command code must be supplied together.");
            await InsertReceiptAsync(
                correlationId,
                request.RequestId,
                actor,
                receiptCommandCode,
                payloadDigest,
                "EXPIRED",
                connection,
                transaction,
                cancellationToken);
        }
    }

    private static byte[] ComputeExpiryDigest(
        Guid requestId,
        Guid correlationId,
        DateTimeOffset expiredAtUtc)
    {
        var canonical = string.Join("|",
            "organization.assignment.expired.v1",
            requestId.ToString("D"),
            correlationId.ToString("D"),
            expiredAtUtc.ToUniversalTime().ToString("O", System.Globalization.CultureInfo.InvariantCulture));
        return SHA256.HashData(Encoding.UTF8.GetBytes(canonical));
    }

    private static async Task<RequestTarget?> ReadRequestTargetAsync(
        Guid requestId,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            SELECT target_account_id, organization_id, requested_by_account_id
              FROM organization.account_assignment_approval_requests
             WHERE request_id = @request_id;
            """, connection, transaction);
        command.Parameters.AddWithValue("request_id", requestId);
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            return null;
        return new RequestTarget(reader.GetGuid(0), reader.GetGuid(1), reader.GetGuid(2));
    }

    private static byte[] ComputeDigest(
        Guid actor,
        Guid session,
        long credentialVersion,
        Guid target,
        OrganizationAccountAssignmentKind kind,
        OrganizationAssignmentAction action,
        Guid resource,
        Guid? currentAssignment,
        Guid? expectedResource,
        string reason)
    {
        var canonical = string.Join("|",
            actor.ToString("D"),
            session.ToString("D"),
            credentialVersion.ToString(System.Globalization.CultureInfo.InvariantCulture),
            target.ToString("D"),
            KindCode(kind),
            ActionCode(action),
            resource.ToString("D"),
            currentAssignment?.ToString("D") ?? "-",
            expectedResource?.ToString("D") ?? "-",
            reason);
        return SHA256.HashData(Encoding.UTF8.GetBytes(canonical));
    }

    private static byte[] ComputeDecisionDigest(
        Guid actor,
        Guid session,
        long credentialVersion,
        Guid requestId,
        string commandCode,
        string reason)
    {
        var canonical = string.Join("|",
            actor.ToString("D"),
            session.ToString("D"),
            credentialVersion.ToString(System.Globalization.CultureInfo.InvariantCulture),
            requestId.ToString("D"),
            commandCode,
            reason);
        return SHA256.HashData(Encoding.UTF8.GetBytes(canonical));
    }

    private static void ValidateRequestCommand(OrganizationAccountAssignmentRequestCommand command)
    {
        if (command.TargetAccountId == Guid.Empty || command.ResourceId == Guid.Empty
            || command.CorrelationId == Guid.Empty)
            throw new ArgumentException("Target Account, Resource and Correlation identifiers are required.");
        if (!Enum.IsDefined(command.AssignmentKind) || !Enum.IsDefined(command.Action))
            throw new ArgumentOutOfRangeException(nameof(command));
    }

    private static string NormalizeReason(string reason)
    {
        ArgumentNullException.ThrowIfNull(reason);
        var normalized = reason.Trim().Normalize(NormalizationForm.FormC);
        if (normalized.Length is < 3 or > 500 || normalized.Any(char.IsControl))
            throw new ArgumentException("Reason must contain 3 to 500 printable characters.", nameof(reason));
        return normalized;
    }

    private static string PermissionFor(OrganizationAssignmentAction action) => action switch
    {
        OrganizationAssignmentAction.Grant => "organization.assignments.create",
        OrganizationAssignmentAction.Change => "organization.assignments.change",
        OrganizationAssignmentAction.Revoke => "organization.assignments.revoke",
        _ => throw new ArgumentOutOfRangeException(nameof(action))
    };

    private static string KindCode(OrganizationAccountAssignmentKind kind) => kind switch
    {
        OrganizationAccountAssignmentKind.Branch => "BRANCH",
        OrganizationAccountAssignmentKind.Warehouse => "WAREHOUSE",
        _ => throw new ArgumentOutOfRangeException(nameof(kind))
    };

    private static OrganizationAccountAssignmentKind ParseKind(string value) => value switch
    {
        "BRANCH" => OrganizationAccountAssignmentKind.Branch,
        "WAREHOUSE" => OrganizationAccountAssignmentKind.Warehouse,
        _ => throw new InvalidOperationException("Unknown Organization assignment kind in the database.")
    };

    private static string ActionCode(OrganizationAssignmentAction action) => action switch
    {
        OrganizationAssignmentAction.Grant => "GRANT",
        OrganizationAssignmentAction.Change => "CHANGE",
        OrganizationAssignmentAction.Revoke => "REVOKE",
        _ => throw new ArgumentOutOfRangeException(nameof(action))
    };

    private static OrganizationAssignmentAction ParseAction(string value) => value switch
    {
        "GRANT" => OrganizationAssignmentAction.Grant,
        "CHANGE" => OrganizationAssignmentAction.Change,
        "REVOKE" => OrganizationAssignmentAction.Revoke,
        _ => throw new InvalidOperationException("Unknown Organization assignment action in the database.")
    };

    private static OrganizationHistoryField ResourceField(OrganizationAccountAssignmentKind kind) =>
        kind == OrganizationAccountAssignmentKind.Branch
            ? OrganizationHistoryField.BranchId
            : OrganizationHistoryField.WarehouseId;

    private static DateTimeOffset AsUtc(DateTime value) =>
        new(DateTime.SpecifyKind(value, DateTimeKind.Utc));

    private static void AddNullableGuid(NpgsqlCommand command, string name, Guid? value) =>
        command.Parameters.Add(name, NpgsqlDbType.Uuid).Value = value.HasValue ? value.Value : DBNull.Value;

    private static IPostgresOrganizationTransaction RequireTransaction(
        DbConnection connection,
        DbTransaction transaction)
    {
        ArgumentNullException.ThrowIfNull(connection);
        ArgumentNullException.ThrowIfNull(transaction);
        if (connection is not NpgsqlConnection postgres
            || transaction is not NpgsqlTransaction postgresTransaction
            || postgres.State != ConnectionState.Open
            || !ReferenceEquals(postgresTransaction.Connection, postgres))
            throw new ArgumentException("Organization assignment workflow requires the exact caller-owned PostgreSQL transaction.");
        return new EnlistedOrganizationTransaction(postgres, postgresTransaction);
    }

    private sealed record CurrentAssignment(Guid AssignmentId, Guid ResourceId);

    private readonly record struct RequestTarget(
        Guid TargetAccountId,
        Guid OrganizationId,
        Guid RequestedByAccountId);

    private sealed record ApprovalRequest(
        Guid RequestId,
        Guid OrganizationId,
        Guid TargetAccountId,
        OrganizationAccountAssignmentKind AssignmentKind,
        string ActionCode,
        Guid ResourceId,
        Guid? CurrentAssignmentId,
        Guid? ExpectedResourceId,
        Guid RequestedByAccountId,
        Guid RequestedBySessionId,
        long RequestedByCredentialVersion,
        string RequestedPermissionKey,
        string Reason,
        Guid RequestCorrelationId,
        string StatusCode,
        DateTimeOffset ExpiresAtUtc);

    private sealed record ReceiptInfo(
        Guid RequestId,
        Guid ActorAccountId,
        string CommandCode,
        byte[] PayloadDigest,
        string ResultStatusCode,
        Guid? ResultAssignmentId);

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
            ValueTask.FromException(new InvalidOperationException("The workflow does not own the caller transaction."));
        public ValueTask RollbackAsync(CancellationToken cancellationToken) =>
            ValueTask.FromException(new InvalidOperationException("The workflow does not own the caller transaction."));
        public ValueTask DisposeAsync() => ValueTask.CompletedTask;
    }
}

public sealed class OrganizationAssignmentAuthorizationUnavailableException(string reasonCode)
    : InvalidOperationException("Organization assignment authorization is unavailable: " + reasonCode);
