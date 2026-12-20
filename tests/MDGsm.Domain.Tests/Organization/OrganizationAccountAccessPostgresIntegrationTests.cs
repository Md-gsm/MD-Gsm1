using System;
using System.Data.Common;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.AuditSecurity.Contracts;
using MDGsm.IdentityAccess.Contracts;
using MDGsm.Infrastructure.AuditSecurity;
using MDGsm.Organization.Application;
using MDGsm.Organization.Contracts;
using MDGsm.Organization.Infrastructure;
using Npgsql;
using NpgsqlTypes;
using Xunit;

namespace MDGsm.Domain.Tests.Organization;

public sealed partial class FirstRunOrganizationPostgresIntegrationTests
{
    [Fact]
    [Trait("Category", "Integration")]
    public async Task Account_access_assignments_are_created_replayed_revoked_independently_and_restored()
    {
        await using var database = await TestDatabase.CreateAsync();
        var migration = await database.ApplyMigrationsAsync();
        Assert.Equal(34, migration.NewlyAppliedVersions.Max());

        var ownerAccountId = Guid.CreateVersion7();
        var targetAccountId = Guid.CreateVersion7();
        var resources = await SeedOrganizationAccountAccessResourcesAsync(
            database.ConnectionString, ownerAccountId);

        await using var dataSource = NpgsqlDataSource.Create(database.ConnectionString);
        var writer = new PostgresAuditEventOutboxStore(dataSource, "organization");
        var administration = new PostgresOrganizationAccountAccessAdministration(
            new TestOwnerAuthorizationContract(ownerAccountId),
            new PostgresOrganizationHistoryStore(dataSource),
            writer);

        OrganizationAccountAccessSnapshot created;
        await using (var connection = new NpgsqlConnection(database.ConnectionString))
        {
            await connection.OpenAsync();
            await using var transaction = await connection.BeginTransactionAsync();
            created = await administration.EnsureDefaultAccessForNewAccountAsync(
                targetAccountId,
                "Owner created the employee account",
                Guid.CreateVersion7(),
                connection,
                transaction,
                CancellationToken.None);
            await transaction.CommitAsync();
        }

        Assert.Equal(targetAccountId, created.AccountId);
        Assert.Equal(resources.OrganizationId, created.OrganizationId);
        Assert.Equal(resources.BranchId, created.DefaultBranchId);
        Assert.Equal(resources.WarehouseId, created.DefaultWarehouseId);
        Assert.True(created.HasBranchAccess);
        Assert.True(created.HasWarehouseAccess);
        var originalBranchAssignment = Assert.Single(created.BranchAssignments);
        var originalWarehouseAssignment = Assert.Single(created.WarehouseAssignments);
        Assert.True(originalBranchAssignment.IsUsable);
        Assert.True(originalWarehouseAssignment.IsUsable);

        // A retry reads and proves the existing independent assignments. It must not
        // create a second active assignment, History event or Outbox intent.
        await using (var connection = new NpgsqlConnection(database.ConnectionString))
        {
            await connection.OpenAsync();
            await using var transaction = await connection.BeginTransactionAsync();
            var replay = await administration.EnsureDefaultAccessForNewAccountAsync(
                targetAccountId,
                "Owner created the employee account",
                Guid.CreateVersion7(),
                connection,
                transaction,
                CancellationToken.None);
            await transaction.CommitAsync();
            Assert.Single(replay.BranchAssignments.Where(x => x.IsUsable));
            Assert.Single(replay.WarehouseAssignments.Where(x => x.IsUsable));
        }
        await AssertOrganizationAssignmentCountsAsync(
            database.ConnectionString, targetAccountId,
            expectedBranchRows: 1, expectedWarehouseRows: 1,
            expectedHistoryRows: 2, expectedOutboxRows: 2);

        // Branch and Warehouse are separately revocable; revoking one must never
        // manufacture or revoke the other assignment as a side effect.
        await using (var connection = new NpgsqlConnection(database.ConnectionString))
        {
            await connection.OpenAsync();
            await using var transaction = await connection.BeginTransactionAsync();
            var afterBranchRevoke = await administration.RevokeBranchAccessAsync(
                targetAccountId,
                "Branch access removed",
                Guid.CreateVersion7(),
                connection,
                transaction,
                CancellationToken.None);
            await transaction.CommitAsync();
            Assert.False(afterBranchRevoke.HasBranchAccess);
            Assert.True(afterBranchRevoke.HasWarehouseAccess);
            Assert.Equal("REVOKED", Assert.Single(afterBranchRevoke.BranchAssignments).AssignmentState);
            Assert.Equal("ACTIVE", Assert.Single(afterBranchRevoke.WarehouseAssignments).AssignmentState);
        }

        await using (var connection = new NpgsqlConnection(database.ConnectionString))
        {
            await connection.OpenAsync();
            await using var transaction = await connection.BeginTransactionAsync();
            var afterWarehouseRevoke = await administration.RevokeWarehouseAccessAsync(
                targetAccountId,
                "Warehouse access removed",
                Guid.CreateVersion7(),
                connection,
                transaction,
                CancellationToken.None);
            await transaction.CommitAsync();
            Assert.False(afterWarehouseRevoke.HasBranchAccess);
            Assert.False(afterWarehouseRevoke.HasWarehouseAccess);
            Assert.Equal("REVOKED", Assert.Single(afterWarehouseRevoke.WarehouseAssignments).AssignmentState);
        }

        // Reinstatement creates new immutable assignment identities and preserves the
        // revoked rows, their actors, reasons and timestamps.
        OrganizationAccountAccessSnapshot restored;
        await using (var connection = new NpgsqlConnection(database.ConnectionString))
        {
            await connection.OpenAsync();
            await using var transaction = await connection.BeginTransactionAsync();
            restored = await administration.RestoreDefaultAccessAsync(
                targetAccountId,
                "Owner restored default employee access",
                Guid.CreateVersion7(),
                connection,
                transaction,
                CancellationToken.None);
            await transaction.CommitAsync();
        }

        Assert.True(restored.HasBranchAccess);
        Assert.True(restored.HasWarehouseAccess);
        Assert.Equal(2, restored.BranchAssignments.Count);
        Assert.Equal(2, restored.WarehouseAssignments.Count);
        Assert.NotEqual(originalBranchAssignment.AssignmentId,
            Assert.Single(restored.BranchAssignments.Where(x => x.IsUsable)).AssignmentId);
        Assert.NotEqual(originalWarehouseAssignment.AssignmentId,
            Assert.Single(restored.WarehouseAssignments.Where(x => x.IsUsable)).AssignmentId);
        Assert.Equal(1, restored.BranchAssignments.Count(x => x.AssignmentState == "REVOKED"));
        Assert.Equal(1, restored.WarehouseAssignments.Count(x => x.AssignmentState == "REVOKED"));

        await AssertOrganizationAssignmentCountsAsync(
            database.ConnectionString, targetAccountId,
            expectedBranchRows: 2, expectedWarehouseRows: 2,
            expectedHistoryRows: 6, expectedOutboxRows: 6);
        await AssertDatabaseErrorAsync(
            database.ConnectionString,
            "UPDATE organization.account_branch_assignments SET assignment_reason = 'tampered' WHERE assignment_id = @id;",
            "55000",
            ("id", originalBranchAssignment.AssignmentId));
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Account_and_both_scope_assignments_roll_back_when_second_outbox_insert_fails()
    {
        await using var database = await TestDatabase.CreateAsync();
        await database.ApplyMigrationsAsync();
        var ownerAccountId = Guid.CreateVersion7();
        var targetAccountId = Guid.CreateVersion7();
        await SeedOrganizationAccountAccessResourcesAsync(database.ConnectionString, ownerAccountId);

        await using var dataSource = NpgsqlDataSource.Create(database.ConnectionString);
        var writer = new PostgresAuditEventOutboxStore(dataSource, "organization");
        var failingWriter = new FailOnSecondOrganizationAuditWrite(writer);
        var administration = new PostgresOrganizationAccountAccessAdministration(
            new TestOwnerAuthorizationContract(ownerAccountId),
            new PostgresOrganizationHistoryStore(dataSource),
            failingWriter);

        await using (var connection = new NpgsqlConnection(database.ConnectionString))
        {
            await connection.OpenAsync();
            await using var transaction = await connection.BeginTransactionAsync();
            await Assert.ThrowsAsync<InvalidOperationException>(() =>
                administration.EnsureDefaultAccessForNewAccountAsync(
                    targetAccountId,
                    "Intentional Outbox failure",
                    Guid.CreateVersion7(),
                    connection,
                    transaction,
                    CancellationToken.None));
            await transaction.RollbackAsync();
        }

        await AssertOrganizationAssignmentCountsAsync(
            database.ConnectionString, targetAccountId,
            expectedBranchRows: 0, expectedWarehouseRows: 0,
            expectedHistoryRows: 0, expectedOutboxRows: 0);
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Concurrent_default_scope_provisioning_creates_exactly_one_branch_and_warehouse_assignment()
    {
        await using var database = await TestDatabase.CreateAsync();
        await database.ApplyMigrationsAsync();
        var ownerAccountId = Guid.CreateVersion7();
        var targetAccountId = Guid.CreateVersion7();
        await SeedOrganizationAccountAccessResourcesAsync(database.ConnectionString, ownerAccountId);

        await using var dataSource = NpgsqlDataSource.Create(database.ConnectionString);
        var writer = new PostgresAuditEventOutboxStore(dataSource, "organization");
        var administration = new PostgresOrganizationAccountAccessAdministration(
            new TestOwnerAuthorizationContract(ownerAccountId),
            new PostgresOrganizationHistoryStore(dataSource),
            writer);

        async Task<OrganizationAccountAccessSnapshot> AttemptAsync()
        {
            await using var connection = await dataSource.OpenConnectionAsync();
            await using var transaction = await connection.BeginTransactionAsync();
            var result = await administration.EnsureDefaultAccessForNewAccountAsync(
                targetAccountId,
                "Concurrent account provisioning",
                Guid.CreateVersion7(),
                connection,
                transaction,
                CancellationToken.None);
            await transaction.CommitAsync();
            return result;
        }

        var attempts = await Task.WhenAll(AttemptAsync(), AttemptAsync());
        Assert.All(attempts, attempt =>
        {
            Assert.Single(attempt.BranchAssignments.Where(x => x.IsUsable));
            Assert.Single(attempt.WarehouseAssignments.Where(x => x.IsUsable));
        });

        await AssertOrganizationAssignmentCountsAsync(
            database.ConnectionString, targetAccountId,
            expectedBranchRows: 1, expectedWarehouseRows: 1,
            expectedHistoryRows: 2, expectedOutboxRows: 2);
    }

    private static async Task<(Guid OrganizationId, Guid BranchId, Guid WarehouseId)>
        SeedOrganizationAccountAccessResourcesAsync(string connectionString, Guid actorAccountId)
    {
        var organizationId = Guid.CreateVersion7();
        var installationId = Guid.CreateVersion7();
        var branchId = Guid.CreateVersion7();
        var warehouseId = Guid.CreateVersion7();
        var now = DateTimeOffset.UtcNow;

        await using var connection = new NpgsqlConnection(connectionString);
        await connection.OpenAsync();

        await using (var organization = new NpgsqlCommand("""
            INSERT INTO organization.organizations
                (organization_id, installation_id, status_code, row_version,
                 created_at_utc, created_by_account_id, updated_at_utc, updated_by_account_id)
            VALUES
                (@organization, @installation, 'ACTIVE', 1,
                 @created, @actor, @updated, @updated_by);
            """, connection))
        {
            organization.Parameters.AddWithValue("organization", organizationId);
            organization.Parameters.AddWithValue("installation", installationId);
            organization.Parameters.Add("created", NpgsqlDbType.TimestampTz).Value = now;
            organization.Parameters.AddWithValue("actor", actorAccountId);
            organization.Parameters.Add("updated", NpgsqlDbType.TimestampTz).Value = now;
            organization.Parameters.AddWithValue("updated_by", actorAccountId);
            await organization.ExecuteNonQueryAsync();
        }

        await using (var branch = new NpgsqlCommand("""
            INSERT INTO organization.branches
                (branch_id, organization_id, branch_code, branch_name, lifecycle_state, row_version,
                 created_at_utc, created_by_account_id, updated_at_utc, updated_by_account_id)
            VALUES
                (@branch, @organization, 'MAIN', 'Main Branch', 'ACTIVE', 1,
                 @created, @actor, @updated, @updated_by);
            """, connection))
        {
            branch.Parameters.AddWithValue("branch", branchId);
            branch.Parameters.AddWithValue("organization", organizationId);
            branch.Parameters.Add("created", NpgsqlDbType.TimestampTz).Value = now;
            branch.Parameters.AddWithValue("actor", actorAccountId);
            branch.Parameters.Add("updated", NpgsqlDbType.TimestampTz).Value = now;
            branch.Parameters.AddWithValue("updated_by", actorAccountId);
            await branch.ExecuteNonQueryAsync();
        }

        await using (var warehouse = new NpgsqlCommand("""
            INSERT INTO organization.warehouses
                (warehouse_id, organization_id, branch_id, warehouse_code, warehouse_name,
                 lifecycle_state, row_version, created_at_utc, created_by_account_id,
                 updated_at_utc, updated_by_account_id)
            VALUES
                (@warehouse, @organization, @branch, 'DEFAULT', 'Default Warehouse',
                 'ACTIVE', 1, @created, @actor, @updated, @updated_by);
            """, connection))
        {
            warehouse.Parameters.AddWithValue("warehouse", warehouseId);
            warehouse.Parameters.AddWithValue("organization", organizationId);
            warehouse.Parameters.AddWithValue("branch", branchId);
            warehouse.Parameters.Add("created", NpgsqlDbType.TimestampTz).Value = now;
            warehouse.Parameters.AddWithValue("actor", actorAccountId);
            warehouse.Parameters.Add("updated", NpgsqlDbType.TimestampTz).Value = now;
            warehouse.Parameters.AddWithValue("updated_by", actorAccountId);
            await warehouse.ExecuteNonQueryAsync();
        }

        return (organizationId, branchId, warehouseId);
    }

    private static async Task AssertOrganizationAssignmentCountsAsync(
        string connectionString,
        Guid accountId,
        int expectedBranchRows,
        int expectedWarehouseRows,
        int expectedHistoryRows,
        int expectedOutboxRows)
    {
        await using var connection = new NpgsqlConnection(connectionString);
        await connection.OpenAsync();

        await using var command = new NpgsqlCommand("""
            SELECT
                (SELECT count(*)::integer FROM organization.account_branch_assignments WHERE account_id = @account),
                (SELECT count(*)::integer FROM organization.account_warehouse_assignments WHERE account_id = @account),
                (SELECT count(*)::integer FROM organization.relationship_history
                  WHERE subject_account_id = @account
                    AND operation_code IN (
                        'organization.account.branch.assignment.created',
                        'organization.account.branch.assignment.revoked',
                        'organization.account.warehouse.assignment.created',
                        'organization.account.warehouse.assignment.revoked')),
                (SELECT count(*)::integer FROM organization.audit_outbox_events e
                  JOIN organization.relationship_history h ON h.event_id = e.source_event_id
                 WHERE h.subject_account_id = @account
                   AND h.operation_code IN (
                        'organization.account.branch.assignment.created',
                        'organization.account.branch.assignment.revoked',
                        'organization.account.warehouse.assignment.created',
                        'organization.account.warehouse.assignment.revoked'));
            """, connection);
        command.Parameters.AddWithValue("account", accountId);
        await using var reader = await command.ExecuteReaderAsync();
        Assert.True(await reader.ReadAsync());
        Assert.Equal(expectedBranchRows, reader.GetInt32(0));
        Assert.Equal(expectedWarehouseRows, reader.GetInt32(1));
        Assert.Equal(expectedHistoryRows, reader.GetInt32(2));
        Assert.Equal(expectedOutboxRows, reader.GetInt32(3));
    }

    private sealed class TestOwnerAuthorizationContract(Guid ownerAccountId)
        : IIdentityAccessAuthorizationContract
    {
        private readonly Guid _sessionId = Guid.CreateVersion7();

        public Task<CurrentPrincipalDecision> ResolveCurrentPrincipalAsync(CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            return Task.FromResult(new CurrentPrincipalDecision(
                PrincipalDecisionStatus.Authenticated,
                ownerAccountId,
                _sessionId,
                1,
                "ENABLED",
                "ACTIVE",
                DateTimeOffset.UtcNow,
                MDGsm.IdentityAccess.Contracts.ModuleContractVersion.Current,
                "test_owner_session"));
        }

        public Task<PermissionDecision> EvaluateCurrentPermissionAsync(
            string permissionKey,
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            return Task.FromResult(Allowed(permissionKey));
        }

        public Task<PermissionDecision> EvaluateCurrentPermissionInTransactionAsync(
            string permissionKey,
            DbConnection connection,
            DbTransaction transaction,
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            if (connection.State != System.Data.ConnectionState.Open
                || !ReferenceEquals(transaction.Connection, connection))
                return Task.FromResult(new PermissionDecision(
                    PermissionDecisionStatus.Unavailable, permissionKey, ownerAccountId, _sessionId,
                    1, MDGsm.IdentityAccess.Contracts.ModuleContractVersion.Current, "transaction_connection_mismatch"));
            return Task.FromResult(Allowed(permissionKey));
        }

        public Task<ProductOwnerAuthorityDecision> ResolveCurrentProductOwnerAuthorityAsync(
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            return Task.FromResult(new ProductOwnerAuthorityDecision(
                ProductOwnerAuthorityStatus.BoundOwner,
                ownerAccountId,
                _sessionId,
                1,
                MDGsm.IdentityAccess.Contracts.ModuleContractVersion.Current,
                "test_owner_binding"));
        }

        private PermissionDecision Allowed(string permissionKey) => new(
            PermissionDecisionStatus.Allowed,
            permissionKey,
            ownerAccountId,
            _sessionId,
            1,
            MDGsm.IdentityAccess.Contracts.ModuleContractVersion.Current,
            "test_live_product_owner_permission");
    }

    private sealed class FailOnSecondOrganizationAuditWrite(IAuditEventOutboxWriter inner)
        : IAuditEventOutboxWriter
    {
        private int _calls;

        public Task EnqueueAsync(
            DbConnection sourceConnection,
            DbTransaction sourceTransaction,
            AuditEventSubmission submission,
            CancellationToken cancellationToken)
        {
            if (Interlocked.Increment(ref _calls) == 2)
                throw new InvalidOperationException("Intentional second Outbox write failure.");
            return inner.EnqueueAsync(sourceConnection, sourceTransaction, submission, cancellationToken);
        }
    }
}
