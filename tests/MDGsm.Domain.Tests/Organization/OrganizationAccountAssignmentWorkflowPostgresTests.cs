using System.Data.Common;
using System.Security.Cryptography;
using MDGsm.Infrastructure.AuditSecurity;
using MDGsm.Organization.Application;
using MDGsm.Organization.Contracts;
using MDGsm.Organization.Domain;
using MDGsm.Organization.Infrastructure;
using Npgsql;
using NpgsqlTypes;
using Xunit;

namespace MDGsm.Domain.Tests.Organization;

public sealed partial class FirstRunOrganizationPostgresIntegrationTests
{
    [Fact]
    [Trait("Category", "Integration")]
    public async Task Ordinary_branch_assignment_is_maker_checker_idempotent_and_outbox_atomic()
    {
        await using var database = await TestDatabase.CreateAsync();
        var migration = await database.ApplyMigrationsAsync();
        Assert.Equal(55, migration.NewlyAppliedVersions.Count);
        Assert.Contains(61, migration.NewlyAppliedVersions);
        Assert.Contains(63, migration.NewlyAppliedVersions);
        Assert.Contains(64, migration.NewlyAppliedVersions);
        Assert.Equal(64, migration.NewlyAppliedVersions.Max());

        var identities = await SeedAssignmentWorkflowIdentitiesAsync(database.ConnectionString);
        var resources = await SeedOrganizationAccountAccessResourcesAsync(
            database.ConnectionString, identities.Requester.AccountId);

        await using var dataSource = NpgsqlDataSource.Create(database.ConnectionString);
        var history = new PostgresOrganizationHistoryStore(dataSource);
        var auditOutbox = new OrganizationAccountAccessAuditOutbox(
            new PostgresAuditEventOutboxStore(dataSource, "organization"));
        var resolver = new PostgresOrganizationScopeResolver();

        var requestCommand = new OrganizationAccountAssignmentRequestCommand(
            identities.Target.AccountId,
            OrganizationAccountAssignmentKind.Branch,
            OrganizationAssignmentAction.Grant,
            resources.BranchId,
            null,
            null,
            Guid.CreateVersion7(),
            "Provide the technician access to the Main Branch");

        async Task<OrganizationAccountAssignmentWorkflowReceipt> RequestAsync()
        {
            var service = new PostgresOrganizationAccountAssignmentWorkflow(
                new TestOrganizationAssignmentUserAuthorization(identities.Requester),
                history,
                auditOutbox);
            await using var connection = await dataSource.OpenConnectionAsync();
            await using var transaction = await connection.BeginTransactionAsync();
            var receipt = await service.RequestAsync(
                requestCommand, connection, transaction, CancellationToken.None);
            await transaction.CommitAsync();
            return receipt;
        }

        // Two concurrent submissions with the same idempotency key and exact payload
        // must create one request, one receipt and one request AuditIntent.
        var requestResults = await Task.WhenAll(RequestAsync(), RequestAsync());
        var firstRequest = Assert.Single(requestResults, x => !x.IsReplay);
        var replayRequest = Assert.Single(requestResults, x => x.IsReplay);
        Assert.Equal(firstRequest.RequestId, replayRequest.RequestId);
        Assert.Equal("PENDING", firstRequest.StatusCode);

        var conflictService = new PostgresOrganizationAccountAssignmentWorkflow(
            new TestOrganizationAssignmentUserAuthorization(identities.Requester),
            history,
            auditOutbox);
        await using (var connection = await dataSource.OpenConnectionAsync())
        await using (var transaction = await connection.BeginTransactionAsync())
        {
            var changedPayload = requestCommand with { Reason = "Different reason under the same key" };
            await Assert.ThrowsAsync<InvalidOperationException>(() =>
                conflictService.RequestAsync(changedPayload, connection, transaction, CancellationToken.None));
            await transaction.RollbackAsync();
        }

        // No scope is available while an approval is pending.
        await using (var connection = await dataSource.OpenConnectionAsync())
        await using (var transaction = await connection.BeginTransactionAsync())
        {
            var beforeApproval = await resolver.ResolveBranchAsync(
                AccountReference.From(identities.Target.AccountId),
                BranchId.From(resources.BranchId),
                connection,
                transaction,
                CancellationToken.None);
            var warehouseBeforeApproval = await resolver.ResolveWarehouseAsync(
                AccountReference.From(identities.Target.AccountId),
                WarehouseId.From(resources.WarehouseId),
                connection,
                transaction,
                CancellationToken.None);
            Assert.Equal(OrganizationScopeResolutionStatus.Denied, beforeApproval.Status);
            Assert.Equal(OrganizationScopeResolutionStatus.Denied, warehouseBeforeApproval.Status);
            await transaction.CommitAsync();
        }

        // Both the maker and the destination Account possess the approval permission
        // in this fixture; the separation-of-duties rule itself must still deny them.
        var makerApproval = new PostgresOrganizationAccountAssignmentWorkflow(
            new TestOrganizationAssignmentUserAuthorization(identities.Requester),
            history,
            auditOutbox);
        await using (var connection = await dataSource.OpenConnectionAsync())
        await using (var transaction = await connection.BeginTransactionAsync())
        {
            await Assert.ThrowsAsync<UnauthorizedAccessException>(() =>
                makerApproval.ApproveAsync(
                    new OrganizationAccountAssignmentDecisionCommand(
                        firstRequest.RequestId, Guid.CreateVersion7(), "Maker cannot self-approve"),
                    connection, transaction, CancellationToken.None));
            await transaction.RollbackAsync();
        }

        var targetApproval = new PostgresOrganizationAccountAssignmentWorkflow(
            new TestOrganizationAssignmentUserAuthorization(identities.Target),
            history,
            auditOutbox);
        await using (var connection = await dataSource.OpenConnectionAsync())
        await using (var transaction = await connection.BeginTransactionAsync())
        {
            await Assert.ThrowsAsync<UnauthorizedAccessException>(() =>
                targetApproval.ApproveAsync(
                    new OrganizationAccountAssignmentDecisionCommand(
                        firstRequest.RequestId, Guid.CreateVersion7(), "Target cannot approve itself"),
                    connection, transaction, CancellationToken.None));
            await transaction.RollbackAsync();
        }

        var approverService = new PostgresOrganizationAccountAssignmentWorkflow(
            new TestOrganizationAssignmentUserAuthorization(identities.Approver),
            history,
            auditOutbox);
        var decisionCommand = new OrganizationAccountAssignmentDecisionCommand(
            firstRequest.RequestId, Guid.CreateVersion7(), "Supervisor approved the exact Branch assignment");
        OrganizationAccountAssignmentWorkflowReceipt approved;
        await using (var connection = await dataSource.OpenConnectionAsync())
        await using (var transaction = await connection.BeginTransactionAsync())
        {
            approved = await approverService.ApproveAsync(
                decisionCommand, connection, transaction, CancellationToken.None);
            await transaction.CommitAsync();
        }

        Assert.Equal("APPROVED", approved.StatusCode);
        Assert.NotNull(approved.ResultAssignmentId);
        Assert.False(approved.IsReplay);

        // A repeated decision with the same key and payload returns the original
        // durable result without duplicating assignment, History or Outbox rows.
        await using (var connection = await dataSource.OpenConnectionAsync())
        await using (var transaction = await connection.BeginTransactionAsync())
        {
            var replay = await approverService.ApproveAsync(
                decisionCommand, connection, transaction, CancellationToken.None);
            Assert.True(replay.IsReplay);
            Assert.Equal(approved.RequestId, replay.RequestId);
            Assert.Equal(approved.ResultAssignmentId, replay.ResultAssignmentId);
            await transaction.CommitAsync();
        }

        // Replaying the original REQUEST after the assignment has been approved
        // must return the original pending receipt, not leak the later assignment id.
        await using (var connection = await dataSource.OpenConnectionAsync())
        await using (var transaction = await connection.BeginTransactionAsync())
        {
            var requestReplay = await conflictService.RequestAsync(
                requestCommand, connection, transaction, CancellationToken.None);
            Assert.True(requestReplay.IsReplay);
            Assert.Equal(firstRequest.RequestId, requestReplay.RequestId);
            Assert.Equal("PENDING", requestReplay.StatusCode);
            Assert.Null(requestReplay.ResultAssignmentId);
            await transaction.CommitAsync();
        }

        await using (var connection = await dataSource.OpenConnectionAsync())
        await using (var transaction = await connection.BeginTransactionAsync())
        {
            var branchAfterApproval = await resolver.ResolveBranchAsync(
                AccountReference.From(identities.Target.AccountId),
                BranchId.From(resources.BranchId),
                connection,
                transaction,
                CancellationToken.None);
            var warehouseAfterBranchApproval = await resolver.ResolveWarehouseAsync(
                AccountReference.From(identities.Target.AccountId),
                WarehouseId.From(resources.WarehouseId),
                connection,
                transaction,
                CancellationToken.None);
            Assert.Equal(OrganizationScopeResolutionStatus.Resolved, branchAfterApproval.Status);
            Assert.Equal(OrganizationScopeResolutionStatus.Denied, warehouseAfterBranchApproval.Status);
            await transaction.CommitAsync();
        }

        // Revoke is also a maker-checker request and removes only the exact Branch
        // assignment. It must not synthesize or remove a Warehouse grant.
        var revokeCommand = new OrganizationAccountAssignmentRequestCommand(
            identities.Target.AccountId,
            OrganizationAccountAssignmentKind.Branch,
            OrganizationAssignmentAction.Revoke,
            resources.BranchId,
            approved.ResultAssignmentId,
            resources.BranchId,
            Guid.CreateVersion7(),
            "Remove the technician's Branch access");
        OrganizationAccountAssignmentWorkflowReceipt revokeRequest;
        await using (var connection = await dataSource.OpenConnectionAsync())
        await using (var transaction = await connection.BeginTransactionAsync())
        {
            revokeRequest = await conflictService.RequestAsync(
                revokeCommand, connection, transaction, CancellationToken.None);
            await transaction.CommitAsync();
        }
        OrganizationAccountAssignmentWorkflowReceipt revoked;
        await using (var connection = await dataSource.OpenConnectionAsync())
        await using (var transaction = await connection.BeginTransactionAsync())
        {
            revoked = await approverService.ApproveAsync(
                new OrganizationAccountAssignmentDecisionCommand(
                    revokeRequest.RequestId, Guid.CreateVersion7(), "Supervisor approved exact Branch revocation"),
                connection, transaction, CancellationToken.None);
            await transaction.CommitAsync();
        }
        Assert.Equal("APPROVED", revoked.StatusCode);
        Assert.Null(revoked.ResultAssignmentId);

        await using (var connection = await dataSource.OpenConnectionAsync())
        await using (var transaction = await connection.BeginTransactionAsync())
        {
            var branchAfterRevoke = await resolver.ResolveBranchAsync(
                AccountReference.From(identities.Target.AccountId),
                BranchId.From(resources.BranchId),
                connection,
                transaction,
                CancellationToken.None);
            var warehouseAfterRevoke = await resolver.ResolveWarehouseAsync(
                AccountReference.From(identities.Target.AccountId),
                WarehouseId.From(resources.WarehouseId),
                connection,
                transaction,
                CancellationToken.None);
            Assert.Equal(OrganizationScopeResolutionStatus.Denied, branchAfterRevoke.Status);
            Assert.Equal(OrganizationScopeResolutionStatus.Denied, warehouseAfterRevoke.Status);
            await transaction.CommitAsync();
        }

        await AssertAssignmentWorkflowEvidenceAsync(
            database.ConnectionString,
            firstRequest.RequestId,
            revokeRequest.RequestId,
            identities.Target.AccountId,
            expectedRequests: 2,
            expectedReceipts: 4,
            expectedHistory: 6,
            expectedOutbox: 6,
            expectedBranchRows: 1,
            expectedWarehouseRows: 0);
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Ordinary_warehouse_assignment_can_be_rejected_without_creating_any_scope()
    {
        await using var database = await TestDatabase.CreateAsync();
        await database.ApplyMigrationsAsync();
        var identities = await SeedAssignmentWorkflowIdentitiesAsync(database.ConnectionString);
        var resources = await SeedOrganizationAccountAccessResourcesAsync(
            database.ConnectionString, identities.Requester.AccountId);

        await using var dataSource = NpgsqlDataSource.Create(database.ConnectionString);
        var history = new PostgresOrganizationHistoryStore(dataSource);
        var auditOutbox = new OrganizationAccountAccessAuditOutbox(
            new PostgresAuditEventOutboxStore(dataSource, "organization"));
        var maker = new PostgresOrganizationAccountAssignmentWorkflow(
            new TestOrganizationAssignmentUserAuthorization(identities.Requester),
            history,
            auditOutbox);
        var approver = new PostgresOrganizationAccountAssignmentWorkflow(
            new TestOrganizationAssignmentUserAuthorization(identities.Approver),
            history,
            auditOutbox);

        var request = new OrganizationAccountAssignmentRequestCommand(
            identities.Target.AccountId,
            OrganizationAccountAssignmentKind.Warehouse,
            OrganizationAssignmentAction.Grant,
            resources.WarehouseId,
            null,
            null,
            Guid.CreateVersion7(),
            "Request a specific Warehouse assignment");

        OrganizationAccountAssignmentWorkflowReceipt pending;
        await using (var connection = await dataSource.OpenConnectionAsync())
        await using (var transaction = await connection.BeginTransactionAsync())
        {
            pending = await maker.RequestAsync(request, connection, transaction, CancellationToken.None);
            await transaction.CommitAsync();
        }

        OrganizationAccountAssignmentWorkflowReceipt rejected;
        await using (var connection = await dataSource.OpenConnectionAsync())
        await using (var transaction = await connection.BeginTransactionAsync())
        {
            rejected = await approver.RejectAsync(
                new OrganizationAccountAssignmentDecisionCommand(
                    pending.RequestId, Guid.CreateVersion7(), "Warehouse request rejected"),
                connection, transaction, CancellationToken.None);
            await transaction.CommitAsync();
        }
        Assert.Equal("REJECTED", rejected.StatusCode);

        await using (var connection = await dataSource.OpenConnectionAsync())
        await using (var transaction = await connection.BeginTransactionAsync())
        {
            var branch = await new PostgresOrganizationScopeResolver().ResolveBranchAsync(
                AccountReference.From(identities.Target.AccountId),
                BranchId.From(resources.BranchId), connection, transaction, CancellationToken.None);
            var warehouse = await new PostgresOrganizationScopeResolver().ResolveWarehouseAsync(
                AccountReference.From(identities.Target.AccountId),
                WarehouseId.From(resources.WarehouseId), connection, transaction, CancellationToken.None);
            Assert.Equal(OrganizationScopeResolutionStatus.Denied, branch.Status);
            Assert.Equal(OrganizationScopeResolutionStatus.Denied, warehouse.Status);
            await transaction.CommitAsync();
        }

        await AssertAssignmentWorkflowEvidenceAsync(
            database.ConnectionString,
            pending.RequestId,
            null,
            identities.Target.AccountId,
            expectedRequests: 1,
            expectedReceipts: 2,
            expectedHistory: 2,
            expectedOutbox: 2,
            expectedBranchRows: 0,
            expectedWarehouseRows: 0);
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Expired_pending_request_is_terminalized_before_a_replacement_request()
    {
        await using var database = await TestDatabase.CreateAsync();
        await database.ApplyMigrationsAsync();
        var identities = await SeedAssignmentWorkflowIdentitiesAsync(database.ConnectionString);
        var resources = await SeedOrganizationAccountAccessResourcesAsync(
            database.ConnectionString, identities.Requester.AccountId);

        await using var dataSource = NpgsqlDataSource.Create(database.ConnectionString);
        var history = new PostgresOrganizationHistoryStore(dataSource);
        var auditOutbox = new OrganizationAccountAccessAuditOutbox(
            new PostgresAuditEventOutboxStore(dataSource, "organization"));
        var shortLivedMaker = new PostgresOrganizationAccountAssignmentWorkflow(
            new TestOrganizationAssignmentUserAuthorization(identities.Requester),
            history,
            auditOutbox,
            TimeSpan.FromMilliseconds(1));
        var regularMaker = new PostgresOrganizationAccountAssignmentWorkflow(
            new TestOrganizationAssignmentUserAuthorization(identities.Requester),
            history,
            auditOutbox);

        var firstCommand = new OrganizationAccountAssignmentRequestCommand(
            identities.Target.AccountId,
            OrganizationAccountAssignmentKind.Warehouse,
            OrganizationAssignmentAction.Grant,
            resources.WarehouseId,
            null,
            null,
            Guid.CreateVersion7(),
            "Request the exact Warehouse assignment that will expire");

        OrganizationAccountAssignmentWorkflowReceipt first;
        await using (var connection = await dataSource.OpenConnectionAsync())
        await using (var transaction = await connection.BeginTransactionAsync())
        {
            first = await shortLivedMaker.RequestAsync(
                firstCommand, connection, transaction, CancellationToken.None);
            await transaction.CommitAsync();
        }
        await Task.Delay(25);

        OrganizationAccountAssignmentWorkflowReceipt replacement;
        await using (var connection = await dataSource.OpenConnectionAsync())
        await using (var transaction = await connection.BeginTransactionAsync())
        {
            replacement = await regularMaker.RequestAsync(
                firstCommand with
                {
                    CorrelationId = Guid.CreateVersion7(),
                    Reason = "Request a replacement after the stale request expired"
                },
                connection,
                transaction,
                CancellationToken.None);
            await transaction.CommitAsync();
        }

        Assert.Equal("PENDING", replacement.StatusCode);
        Assert.NotEqual(first.RequestId, replacement.RequestId);

        var statuses = await ReadAssignmentRequestStatusesAsync(
            database.ConnectionString, first.RequestId, replacement.RequestId);
        Assert.Equal("EXPIRED", statuses.First);
        Assert.Equal("PENDING", statuses.Second);

        await AssertAssignmentWorkflowEvidenceAsync(
            database.ConnectionString,
            first.RequestId,
            replacement.RequestId,
            identities.Target.AccountId,
            expectedRequests: 2,
            expectedReceipts: 2,
            expectedHistory: 3,
            expectedOutbox: 3,
            expectedBranchRows: 0,
            expectedWarehouseRows: 0);
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Attempted_decision_after_expiry_records_expired_receipt_and_replays_safely()
    {
        await using var database = await TestDatabase.CreateAsync();
        await database.ApplyMigrationsAsync();
        var identities = await SeedAssignmentWorkflowIdentitiesAsync(database.ConnectionString);
        var resources = await SeedOrganizationAccountAccessResourcesAsync(
            database.ConnectionString, identities.Requester.AccountId);

        await using var dataSource = NpgsqlDataSource.Create(database.ConnectionString);
        var history = new PostgresOrganizationHistoryStore(dataSource);
        var auditOutbox = new OrganizationAccountAccessAuditOutbox(
            new PostgresAuditEventOutboxStore(dataSource, "organization"));
        var maker = new PostgresOrganizationAccountAssignmentWorkflow(
            new TestOrganizationAssignmentUserAuthorization(identities.Requester),
            history,
            auditOutbox,
            TimeSpan.FromMilliseconds(1));
        var approver = new PostgresOrganizationAccountAssignmentWorkflow(
            new TestOrganizationAssignmentUserAuthorization(identities.Approver),
            history,
            auditOutbox);

        OrganizationAccountAssignmentWorkflowReceipt pendingRequest;
        await using (var connection = await dataSource.OpenConnectionAsync())
        await using (var transaction = await connection.BeginTransactionAsync())
        {
            pendingRequest = await maker.RequestAsync(
                new OrganizationAccountAssignmentRequestCommand(
                    identities.Target.AccountId,
                    OrganizationAccountAssignmentKind.Branch,
                    OrganizationAssignmentAction.Grant,
                    resources.BranchId,
                    null,
                    null,
                    Guid.CreateVersion7(),
                    "Request a Branch assignment that expires before approval"),
                connection,
                transaction,
                CancellationToken.None);
            await transaction.CommitAsync();
        }

        await Task.Delay(25);
        var decision = new OrganizationAccountAssignmentDecisionCommand(
            pendingRequest.RequestId,
            Guid.CreateVersion7(),
            "Attempted approval after the request expired");
        OrganizationAccountAssignmentWorkflowReceipt expired;
        await using (var connection = await dataSource.OpenConnectionAsync())
        await using (var transaction = await connection.BeginTransactionAsync())
        {
            expired = await approver.ApproveAsync(decision, connection, transaction, CancellationToken.None);
            await transaction.CommitAsync();
        }

        Assert.Equal("EXPIRED", expired.StatusCode);
        Assert.Null(expired.ResultAssignmentId);
        Assert.False(expired.IsReplay);

        await using (var connection = await dataSource.OpenConnectionAsync())
        await using (var transaction = await connection.BeginTransactionAsync())
        {
            var replay = await approver.ApproveAsync(decision, connection, transaction, CancellationToken.None);
            Assert.True(replay.IsReplay);
            Assert.Equal("EXPIRED", replay.StatusCode);
            Assert.Null(replay.ResultAssignmentId);
            await transaction.CommitAsync();
        }

        await AssertAssignmentWorkflowEvidenceAsync(
            database.ConnectionString,
            pendingRequest.RequestId,
            null,
            identities.Target.AccountId,
            expectedRequests: 1,
            expectedReceipts: 2,
            expectedHistory: 2,
            expectedOutbox: 2,
            expectedBranchRows: 0,
            expectedWarehouseRows: 0);
    }

    private static async Task<(string First, string Second)> ReadAssignmentRequestStatusesAsync(
        string connectionString,
        Guid firstRequestId,
        Guid secondRequestId)
    {
        await using var connection = new NpgsqlConnection(connectionString);
        await connection.OpenAsync();
        await using var command = new NpgsqlCommand("""
            SELECT
                (SELECT status_code FROM organization.account_assignment_approval_requests WHERE request_id = @first),
                (SELECT status_code FROM organization.account_assignment_approval_requests WHERE request_id = @second);
            """, connection);
        command.Parameters.AddWithValue("first", firstRequestId);
        command.Parameters.AddWithValue("second", secondRequestId);
        await using var reader = await command.ExecuteReaderAsync();
        Assert.True(await reader.ReadAsync());
        return (reader.GetString(0), reader.GetString(1));
    }

    private static async Task<(WorkflowActor Requester, WorkflowActor Approver, WorkflowActor Target)>
        SeedAssignmentWorkflowIdentitiesAsync(string connectionString)
    {
        var requester = new WorkflowActor(Guid.CreateVersion7(), Guid.CreateVersion7(), 1);
        var approver = new WorkflowActor(Guid.CreateVersion7(), Guid.CreateVersion7(), 1);
        var target = new WorkflowActor(Guid.CreateVersion7(), Guid.CreateVersion7(), 1);
        var now = DateTimeOffset.UtcNow;

        await using var connection = new NpgsqlConnection(connectionString);
        await connection.OpenAsync();
        await using var transaction = await connection.BeginTransactionAsync();

        foreach (var actor in new[] { requester, approver, target })
        {
            await using var account = new NpgsqlCommand("""
                INSERT INTO identity.accounts
                    (account_id, login_name, login_name_normalized, password_hash,
                     password_hash_version, is_enabled, credential_version,
                     created_at_utc, updated_at_utc)
                VALUES
                    (@account_id, @login_name, @login_normalized, 'integration-test-hash',
                     1, true, @credential_version, @created_at, @updated_at);
                """, connection, transaction);
            account.Parameters.AddWithValue("account_id", actor.AccountId);
            account.Parameters.AddWithValue("login_name", "wf-" + actor.AccountId.ToString("N"));
            account.Parameters.AddWithValue("login_normalized", "wf-" + actor.AccountId.ToString("N"));
            account.Parameters.AddWithValue("credential_version", actor.CredentialVersion);
            account.Parameters.Add("created_at", NpgsqlDbType.TimestampTz).Value = now;
            account.Parameters.Add("updated_at", NpgsqlDbType.TimestampTz).Value = now;
            await account.ExecuteNonQueryAsync();

            await using var session = new NpgsqlCommand("""
                INSERT INTO identity.sessions
                    (session_id, account_id, token_digest, created_at_utc, last_seen_at_utc,
                     lease_expires_at_utc, credential_version_at_issue, client_instance_id)
                VALUES
                    (@session_id, @account_id, @token_digest, @created_at, @last_seen,
                     @lease_expires, @credential_version, @client_instance_id);
                """, connection, transaction);
            session.Parameters.AddWithValue("session_id", actor.SessionId);
            session.Parameters.AddWithValue("account_id", actor.AccountId);
            session.Parameters.Add("token_digest", NpgsqlDbType.Bytea).Value =
                SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(actor.AccountId.ToString("D")));
            session.Parameters.Add("created_at", NpgsqlDbType.TimestampTz).Value = now;
            session.Parameters.Add("last_seen", NpgsqlDbType.TimestampTz).Value = now;
            session.Parameters.Add("lease_expires", NpgsqlDbType.TimestampTz).Value = now.AddHours(2);
            session.Parameters.AddWithValue("credential_version", actor.CredentialVersion);
            session.Parameters.AddWithValue("client_instance_id", Guid.CreateVersion7());
            await session.ExecuteNonQueryAsync();
        }

        await using (var grants = new NpgsqlCommand("""
            INSERT INTO identity.account_permission_grants
                (account_permission_grant_id, account_id, permission_id, effect, scope_kind,
                 scope_id, granted_by_account_id, granted_at_utc, grant_reason)
            SELECT uuidv7(), grant_spec.account_id, permission.permission_id, 'allow', 'global',
                   NULL, grant_spec.granted_by, @granted_at, 'PostgreSQL maker-checker integration fixture'
              FROM (VALUES
                    (@requester, 'organization.assignments.create', @approver),
                    (@requester, 'organization.assignments.revoke', @approver),
                    (@requester, 'organization.assignments.approve', @approver),
                    (@approver, 'organization.assignments.approve', @requester),
                    (@target, 'organization.assignments.approve', @requester)
              ) AS grant_spec(account_id, permission_key, granted_by)
              JOIN identity.permissions permission
                ON permission.permission_key = grant_spec.permission_key
               AND permission.is_active;
            """, connection, transaction))
        {
            grants.Parameters.AddWithValue("requester", requester.AccountId);
            grants.Parameters.AddWithValue("approver", approver.AccountId);
            grants.Parameters.AddWithValue("target", target.AccountId);
            grants.Parameters.Add("granted_at", NpgsqlDbType.TimestampTz).Value = now;
            Assert.Equal(5, await grants.ExecuteNonQueryAsync());
        }

        await transaction.CommitAsync();
        return (requester, approver, target);
    }

    private static async Task AssertAssignmentWorkflowEvidenceAsync(
        string connectionString,
        Guid firstRequestId,
        Guid? secondRequestId,
        Guid targetAccountId,
        int expectedRequests,
        int expectedReceipts,
        int expectedHistory,
        int expectedOutbox,
        int expectedBranchRows,
        int expectedWarehouseRows)
    {
        await using var connection = new NpgsqlConnection(connectionString);
        await connection.OpenAsync();
        await using var command = new NpgsqlCommand("""
            SELECT
                (SELECT count(*)::integer
                   FROM organization.account_assignment_approval_requests
                  WHERE target_account_id = @target),
                (SELECT count(*)::integer
                   FROM organization.account_assignment_command_receipts receipt
                   JOIN organization.account_assignment_approval_requests request
                     ON request.request_id = receipt.request_id
                  WHERE request.target_account_id = @target),
                (SELECT count(*)::integer
                   FROM organization.relationship_history
                  WHERE subject_account_id = @target),
                (SELECT count(*)::integer
                   FROM organization.audit_outbox_events outbox
                   JOIN organization.relationship_history history
                     ON history.event_id = outbox.source_event_id
                  WHERE history.subject_account_id = @target),
                (SELECT count(*)::integer
                   FROM organization.account_branch_assignments
                  WHERE account_id = @target),
                (SELECT count(*)::integer
                   FROM organization.account_warehouse_assignments
                  WHERE account_id = @target),
                (SELECT count(*)::integer
                   FROM organization.account_assignment_approval_requests
                  WHERE request_id = @first_request),
                (SELECT CASE WHEN @second_request IS NULL THEN 0 ELSE count(*)::integer END
                   FROM organization.account_assignment_approval_requests
                  WHERE request_id = @second_request);
            """, connection);
        command.Parameters.AddWithValue("target", targetAccountId);
        command.Parameters.AddWithValue("first_request", firstRequestId);
        command.Parameters.Add("second_request", NpgsqlDbType.Uuid).Value =
            secondRequestId.HasValue ? secondRequestId.Value : DBNull.Value;
        await using var reader = await command.ExecuteReaderAsync();
        Assert.True(await reader.ReadAsync());
        Assert.Equal(expectedRequests, reader.GetInt32(0));
        Assert.Equal(expectedReceipts, reader.GetInt32(1));
        Assert.Equal(expectedHistory, reader.GetInt32(2));
        Assert.Equal(expectedOutbox, reader.GetInt32(3));
        Assert.Equal(expectedBranchRows, reader.GetInt32(4));
        Assert.Equal(expectedWarehouseRows, reader.GetInt32(5));
        Assert.Equal(1, reader.GetInt32(6));
        Assert.Equal(secondRequestId.HasValue ? 1 : 0, reader.GetInt32(7));
    }

    private sealed record WorkflowActor(Guid AccountId, Guid SessionId, long CredentialVersion);

    private sealed class TestOrganizationAssignmentUserAuthorization(WorkflowActor actor)
        : IOrganizationAccountAccessUserAuthorization
    {
        public async ValueTask<OrganizationAccountAccessUserAuthorizationDecision>
            AuthorizePermissionInTransactionAsync(
                string permissionKey,
                DbConnection connection,
                DbTransaction transaction,
                CancellationToken cancellationToken)
        {
            if (connection is not NpgsqlConnection postgres
                || transaction is not NpgsqlTransaction postgresTransaction
                || !ReferenceEquals(postgresTransaction.Connection, postgres)
                || postgres.State != System.Data.ConnectionState.Open)
                return new OrganizationAccountAccessUserAuthorizationDecision(
                    OrganizationAccountAccessUserAuthorizationStatus.Unavailable,
                    null, null, null, "transaction_connection_mismatch");

            await using var command = new NpgsqlCommand("""
                SELECT identity.has_live_account_permission(
                    @account_id, @session_id, @credential_version, @permission_key);
                """, postgres, postgresTransaction);
            command.Parameters.AddWithValue("account_id", actor.AccountId);
            command.Parameters.AddWithValue("session_id", actor.SessionId);
            command.Parameters.AddWithValue("credential_version", actor.CredentialVersion);
            command.Parameters.AddWithValue("permission_key", permissionKey);
            var allowed = await command.ExecuteScalarAsync(cancellationToken) is true;
            return new OrganizationAccountAccessUserAuthorizationDecision(
                allowed
                    ? OrganizationAccountAccessUserAuthorizationStatus.Allowed
                    : OrganizationAccountAccessUserAuthorizationStatus.Denied,
                allowed ? actor.AccountId : null,
                allowed ? actor.SessionId : null,
                allowed ? actor.CredentialVersion : null,
                allowed ? "live_exact_user_grant" : "permission_or_session_not_active");
        }
    }
}
