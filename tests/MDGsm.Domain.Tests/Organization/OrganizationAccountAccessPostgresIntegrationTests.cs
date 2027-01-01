using System;
using System.Data.Common;
using System.Linq;
using System.Net;
using System.Net.Http.Json;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.Api;
using MDGsm.Api.Security;
using MDGsm.IdentityAccess.Application;
using MDGsm.IdentityAccess.Contracts;
using MDGsm.IdentityAccess.Domain;
using MDGsm.Infrastructure.IdentityAccess;
using MDGsm.Infrastructure.AuditSecurity;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.TestHost;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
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
    public async Task Account_access_assignments_are_created_replayed_revoked_independently_and_restored()
    {
        await using var database = await TestDatabase.CreateAsync();
        var migration = await database.ApplyMigrationsAsync();
        Assert.Equal(55, migration.NewlyAppliedVersions.Count);
        Assert.Contains(61, migration.NewlyAppliedVersions);
        Assert.Contains(63, migration.NewlyAppliedVersions);
        Assert.Contains(64, migration.NewlyAppliedVersions);
        Assert.Equal(64, migration.NewlyAppliedVersions.Max());

        var ownerAccountId = Guid.CreateVersion7();
        var targetAccountId = Guid.CreateVersion7();
        var resources = await SeedOrganizationAccountAccessResourcesAsync(
            database.ConnectionString, ownerAccountId);

        await using var dataSource = NpgsqlDataSource.Create(database.ConnectionString);
        var administration = new PostgresOrganizationAccountAccessAdministration(
            new TestOrganizationAccountAccessAuthorization(ownerAccountId),
            new PostgresOrganizationHistoryStore(dataSource),
            new OrganizationAccountAccessAuditOutbox(
                new PostgresAuditEventOutboxStore(dataSource, "organization")));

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
            Assert.Single(replay.BranchAssignments, x => x.IsUsable);
            Assert.Single(replay.WarehouseAssignments, x => x.IsUsable);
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
            Assert.Single(restored.BranchAssignments, x => x.IsUsable).AssignmentId);
        Assert.NotEqual(originalWarehouseAssignment.AssignmentId,
            Assert.Single(restored.WarehouseAssignments, x => x.IsUsable).AssignmentId);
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
    public async Task Explicit_branch_and_warehouse_grants_are_independent_and_replay_safe()
    {
        await using var database = await TestDatabase.CreateAsync();
        await database.ApplyMigrationsAsync();
        var ownerAccountId = Guid.CreateVersion7();
        var targetAccountId = Guid.CreateVersion7();
        var resources = await SeedOrganizationAccountAccessResourcesAsync(
            database.ConnectionString, ownerAccountId);

        await using var dataSource = NpgsqlDataSource.Create(database.ConnectionString);
        var administration = new PostgresOrganizationAccountAccessAdministration(
            new TestOrganizationAccountAccessAuthorization(ownerAccountId),
            new PostgresOrganizationHistoryStore(dataSource),
            new OrganizationAccountAccessAuditOutbox(
                new PostgresAuditEventOutboxStore(dataSource, "organization")));
        var resolver = new PostgresOrganizationScopeResolver();

        var branchCorrelationId = Guid.CreateVersion7();
        const string branchGrantReason = "Explicit Branch assignment";
        OrganizationAccountAccessSnapshot branchOnly;
        await using (var connection = new NpgsqlConnection(database.ConnectionString))
        {
            await connection.OpenAsync();
            await using var transaction = await connection.BeginTransactionAsync();
            branchOnly = await administration.GrantBranchAccessAsync(
                targetAccountId, resources.BranchId, branchGrantReason,
                branchCorrelationId, connection, transaction, CancellationToken.None);
            await transaction.CommitAsync();
        }

        await using (var connection = new NpgsqlConnection(database.ConnectionString))
        {
            await connection.OpenAsync();
            await using var transaction = await connection.BeginTransactionAsync();
            var replay = await administration.GrantBranchAccessAsync(
                targetAccountId, resources.BranchId, branchGrantReason,
                branchCorrelationId, connection, transaction, CancellationToken.None);
            await transaction.CommitAsync();
            Assert.Single(replay.BranchAssignments, x => x.IsUsable);
        }

        Assert.True(branchOnly.HasBranchAccess);
        Assert.False(branchOnly.HasWarehouseAccess);
        Assert.Single(branchOnly.BranchAssignments, x => x.IsUsable);
        Assert.Empty(branchOnly.WarehouseAssignments);

        // A Branch grant alone must not resolve the Warehouse, even when that
        // Warehouse belongs to the granted Branch and is the Organization default.
        await using (var connection = new NpgsqlConnection(database.ConnectionString))
        {
            await connection.OpenAsync();
            await using var transaction = await connection.BeginTransactionAsync();
            var branchScope = await resolver.ResolveBranchAsync(
                AccountReference.From(targetAccountId), BranchId.From(resources.BranchId),
                connection, transaction, CancellationToken.None);
            var warehouseScope = await resolver.ResolveWarehouseAsync(
                AccountReference.From(targetAccountId), WarehouseId.From(resources.WarehouseId),
                connection, transaction, CancellationToken.None);
            Assert.Equal(OrganizationScopeResolutionStatus.Resolved, branchScope.Status);
            Assert.Equal(OrganizationScopeResolutionStatus.Denied, warehouseScope.Status);
            Assert.Null(warehouseScope.ResourceId);
            await transaction.CommitAsync();
        }

        var warehouseCorrelationId = Guid.CreateVersion7();
        const string warehouseGrantReason = "Explicit Warehouse assignment";
        OrganizationAccountAccessSnapshot withWarehouse;
        await using (var connection = new NpgsqlConnection(database.ConnectionString))
        {
            await connection.OpenAsync();
            await using var transaction = await connection.BeginTransactionAsync();
            withWarehouse = await administration.GrantWarehouseAccessAsync(
                targetAccountId, resources.WarehouseId, warehouseGrantReason,
                warehouseCorrelationId, connection, transaction, CancellationToken.None);
            await transaction.CommitAsync();
        }

        Assert.True(withWarehouse.HasBranchAccess);
        Assert.True(withWarehouse.HasWarehouseAccess);
        Assert.Single(withWarehouse.WarehouseAssignments, x => x.IsUsable);

        // Exact same target grant is idempotent while its assignment is active:
        // no duplicate assignment identity or duplicate immutable History is added.
        await using (var connection = new NpgsqlConnection(database.ConnectionString))
        {
            await connection.OpenAsync();
            await using var transaction = await connection.BeginTransactionAsync();
            var replay = await administration.GrantWarehouseAccessAsync(
                targetAccountId, resources.WarehouseId, warehouseGrantReason,
                warehouseCorrelationId, connection, transaction, CancellationToken.None);
            await transaction.CommitAsync();
            Assert.Single(replay.WarehouseAssignments, x => x.IsUsable);
        }

        await using (var connection = new NpgsqlConnection(database.ConnectionString))
        {
            await connection.OpenAsync();
            await using var transaction = await connection.BeginTransactionAsync();
            var branchRevoked = await administration.RevokeBranchAccessAsync(
                targetAccountId, "Branch revoked independently", Guid.CreateVersion7(),
                connection, transaction, CancellationToken.None);
            await transaction.CommitAsync();
            Assert.False(branchRevoked.HasBranchAccess);
            Assert.True(branchRevoked.HasWarehouseAccess);
        }

        await using (var connection = new NpgsqlConnection(database.ConnectionString))
        {
            await connection.OpenAsync();
            await using var transaction = await connection.BeginTransactionAsync();
            var warehouseScope = await resolver.ResolveWarehouseAsync(
                AccountReference.From(targetAccountId), WarehouseId.From(resources.WarehouseId),
                connection, transaction, CancellationToken.None);
            Assert.Equal(OrganizationScopeResolutionStatus.Resolved, warehouseScope.Status);
            var warehouseRevoked = await administration.RevokeWarehouseAccessAsync(
                targetAccountId, "Warehouse revoked independently", Guid.CreateVersion7(),
                connection, transaction, CancellationToken.None);
            Assert.False(warehouseRevoked.HasWarehouseAccess);
            Assert.False(warehouseRevoked.HasBranchAccess);
            await transaction.CommitAsync();
        }

        await AssertOrganizationAssignmentCountsAsync(
            database.ConnectionString, targetAccountId,
            expectedBranchRows: 1, expectedWarehouseRows: 1,
            expectedHistoryRows: 4, expectedOutboxRows: 4);
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Warehouse_only_grant_does_not_create_branch_access()
    {
        await using var database = await TestDatabase.CreateAsync();
        await database.ApplyMigrationsAsync();
        var ownerAccountId = Guid.CreateVersion7();
        var warehouseOnlyAccountId = Guid.CreateVersion7();
        var resources = await SeedOrganizationAccountAccessResourcesAsync(
            database.ConnectionString, ownerAccountId);
        await using var dataSource = NpgsqlDataSource.Create(database.ConnectionString);
        var administration = new PostgresOrganizationAccountAccessAdministration(
            new TestOrganizationAccountAccessAuthorization(ownerAccountId),
            new PostgresOrganizationHistoryStore(dataSource),
            new OrganizationAccountAccessAuditOutbox(
                new PostgresAuditEventOutboxStore(dataSource, "organization")));
        var resolver = new PostgresOrganizationScopeResolver();

        await using (var connection = new NpgsqlConnection(database.ConnectionString))
        {
            await connection.OpenAsync();
            await using var transaction = await connection.BeginTransactionAsync();
            var snapshot = await administration.GrantWarehouseAccessAsync(
                warehouseOnlyAccountId, resources.WarehouseId, "Warehouse only",
                Guid.CreateVersion7(), connection, transaction, CancellationToken.None);
            Assert.False(snapshot.HasBranchAccess);
            Assert.True(snapshot.HasWarehouseAccess);
            Assert.Empty(snapshot.BranchAssignments);
            Assert.Single(snapshot.WarehouseAssignments, x => x.IsUsable);
            await transaction.CommitAsync();
        }

        await using (var connection = new NpgsqlConnection(database.ConnectionString))
        {
            await connection.OpenAsync();
            await using var transaction = await connection.BeginTransactionAsync();
            var branchScope = await resolver.ResolveBranchAsync(
                AccountReference.From(warehouseOnlyAccountId), BranchId.From(resources.BranchId),
                connection, transaction, CancellationToken.None);
            var warehouseScope = await resolver.ResolveWarehouseAsync(
                AccountReference.From(warehouseOnlyAccountId), WarehouseId.From(resources.WarehouseId),
                connection, transaction, CancellationToken.None);
            Assert.Equal(OrganizationScopeResolutionStatus.Denied, branchScope.Status);
            Assert.Equal(OrganizationScopeResolutionStatus.Resolved, warehouseScope.Status);
            await transaction.CommitAsync();
        }

        await using (var connection = new NpgsqlConnection(database.ConnectionString))
        {
            await connection.OpenAsync();
            await using var transaction = await connection.BeginTransactionAsync();
            var snapshot = await administration.RevokeWarehouseAccessAsync(
                warehouseOnlyAccountId, "Warehouse only revoked", Guid.CreateVersion7(),
                connection, transaction, CancellationToken.None);
            Assert.False(snapshot.HasBranchAccess);
            Assert.False(snapshot.HasWarehouseAccess);
            await transaction.CommitAsync();
        }

        await AssertOrganizationAssignmentCountsAsync(
            database.ConnectionString, warehouseOnlyAccountId,
            expectedBranchRows: 0, expectedWarehouseRows: 1,
            expectedHistoryRows: 2, expectedOutboxRows: 2);
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Concurrent_exact_branch_grants_create_one_assignment_and_one_history_event()
    {
        await using var database = await TestDatabase.CreateAsync();
        await database.ApplyMigrationsAsync();
        var ownerAccountId = Guid.CreateVersion7();
        var targetAccountId = Guid.CreateVersion7();
        var resources = await SeedOrganizationAccountAccessResourcesAsync(
            database.ConnectionString, ownerAccountId);
        await using var dataSource = NpgsqlDataSource.Create(database.ConnectionString);
        var administration = new PostgresOrganizationAccountAccessAdministration(
            new TestOrganizationAccountAccessAuthorization(ownerAccountId),
            new PostgresOrganizationHistoryStore(dataSource),
            new OrganizationAccountAccessAuditOutbox(
                new PostgresAuditEventOutboxStore(dataSource, "organization")));

        async Task<OrganizationAccountAccessSnapshot> GrantAsync()
        {
            await using var connection = new NpgsqlConnection(database.ConnectionString);
            await connection.OpenAsync();
            await using var transaction = await connection.BeginTransactionAsync();
            var snapshot = await administration.GrantBranchAccessAsync(
                targetAccountId, resources.BranchId, "Concurrent exact Branch grant",
                Guid.CreateVersion7(), connection, transaction, CancellationToken.None);
            await transaction.CommitAsync();
            return snapshot;
        }

        var results = await Task.WhenAll(GrantAsync(), GrantAsync());
        Assert.All(results, result => Assert.True(result.HasBranchAccess));
        Assert.Single(results.SelectMany(x => x.BranchAssignments).Where(x => x.IsUsable)
            .Select(x => x.AssignmentId).Distinct());
        await AssertOrganizationAssignmentCountsAsync(
            database.ConnectionString, targetAccountId,
            expectedBranchRows: 1, expectedWarehouseRows: 0,
            expectedHistoryRows: 1, expectedOutboxRows: 1);
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Inactive_resource_ids_cannot_be_granted()
    {
        await using var database = await TestDatabase.CreateAsync();
        await database.ApplyMigrationsAsync();
        var ownerAccountId = Guid.CreateVersion7();
        var targetAccountId = Guid.CreateVersion7();
        var resources = await SeedOrganizationAccountAccessResourcesAsync(
            database.ConnectionString, ownerAccountId);
        var inactiveBranchId = Guid.CreateVersion7();
        var inactiveWarehouseId = Guid.CreateVersion7();
        var now = DateTimeOffset.UtcNow;

        await using (var connection = new NpgsqlConnection(database.ConnectionString))
        {
            await connection.OpenAsync();
            await using var transaction = await connection.BeginTransactionAsync();
            await using (var branch = new NpgsqlCommand("""
                INSERT INTO organization.branches
                    (branch_id, organization_id, branch_code, branch_name, lifecycle_state, row_version,
                     created_at_utc, created_by_account_id, updated_at_utc, updated_by_account_id)
                VALUES
                    (@branch, @organization, @code, 'Inactive Branch', 'INACTIVE', 1,
                     @created, @actor, @updated, @updated_by);
                """, connection, transaction))
            {
                branch.Parameters.AddWithValue("branch", inactiveBranchId);
                branch.Parameters.AddWithValue("organization", resources.OrganizationId);
                branch.Parameters.AddWithValue("code", "I-" + Guid.NewGuid().ToString("N")[..12]);
                branch.Parameters.Add("created", NpgsqlDbType.TimestampTz).Value = now;
                branch.Parameters.AddWithValue("actor", ownerAccountId);
                branch.Parameters.Add("updated", NpgsqlDbType.TimestampTz).Value = now;
                branch.Parameters.AddWithValue("updated_by", ownerAccountId);
                await branch.ExecuteNonQueryAsync();
            }

            await using (var warehouse = new NpgsqlCommand("""
                INSERT INTO organization.warehouses
                    (warehouse_id, organization_id, branch_id, warehouse_code, warehouse_name,
                     lifecycle_state, row_version, created_at_utc, created_by_account_id,
                     updated_at_utc, updated_by_account_id)
                VALUES
                    (@warehouse, @organization, @branch, @code, 'Inactive Warehouse',
                     'INACTIVE', 1, @created, @actor, @updated, @updated_by);
                """, connection, transaction))
            {
                warehouse.Parameters.AddWithValue("warehouse", inactiveWarehouseId);
                warehouse.Parameters.AddWithValue("organization", resources.OrganizationId);
                warehouse.Parameters.AddWithValue("branch", resources.BranchId);
                warehouse.Parameters.AddWithValue("code", "I-" + Guid.NewGuid().ToString("N")[..12]);
                warehouse.Parameters.Add("created", NpgsqlDbType.TimestampTz).Value = now;
                warehouse.Parameters.AddWithValue("actor", ownerAccountId);
                warehouse.Parameters.Add("updated", NpgsqlDbType.TimestampTz).Value = now;
                warehouse.Parameters.AddWithValue("updated_by", ownerAccountId);
                await warehouse.ExecuteNonQueryAsync();
            }
            await transaction.CommitAsync();
        }

        await using var dataSource = NpgsqlDataSource.Create(database.ConnectionString);
        var administration = new PostgresOrganizationAccountAccessAdministration(
            new TestOrganizationAccountAccessAuthorization(ownerAccountId),
            new PostgresOrganizationHistoryStore(dataSource),
            new OrganizationAccountAccessAuditOutbox(
                new PostgresAuditEventOutboxStore(dataSource, "organization")));

        await using (var connection = new NpgsqlConnection(database.ConnectionString))
        {
            await connection.OpenAsync();
            await using var transaction = await connection.BeginTransactionAsync();
            await Assert.ThrowsAsync<InvalidOperationException>(() => administration.GrantBranchAccessAsync(
                targetAccountId, inactiveBranchId, "Inactive Branch", Guid.CreateVersion7(),
                connection, transaction, CancellationToken.None));
            await transaction.RollbackAsync();
        }

        await using (var connection = new NpgsqlConnection(database.ConnectionString))
        {
            await connection.OpenAsync();
            await using var transaction = await connection.BeginTransactionAsync();
            await Assert.ThrowsAsync<InvalidOperationException>(() => administration.GrantWarehouseAccessAsync(
                targetAccountId, inactiveWarehouseId, "Inactive Warehouse", Guid.CreateVersion7(),
                connection, transaction, CancellationToken.None));
            await transaction.RollbackAsync();
        }

        await AssertOrganizationAssignmentCountsAsync(
            database.ConnectionString, targetAccountId,
            expectedBranchRows: 0, expectedWarehouseRows: 0,
            expectedHistoryRows: 0, expectedOutboxRows: 0);
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task IdentityAccess_organization_adapter_requires_the_transaction_scoped_owner_proof()
    {
        await using var database = await TestDatabase.CreateAsync();
        var actorAccountId = Guid.CreateVersion7();
        var actorSessionId = Guid.CreateVersion7();

        await using var connection = new NpgsqlConnection(database.ConnectionString);
        await connection.OpenAsync();
        await using var transaction = await connection.BeginTransactionAsync();

        var permission = new PermissionDecision(
            PermissionDecisionStatus.Allowed,
            "identity.accounts.update",
            actorAccountId,
            actorSessionId,
            1,
            MDGsm.IdentityAccess.Contracts.ModuleContractVersion.Current,
            "immutable_installation_owner_binding");
        var owner = new ProductOwnerAuthorityDecision(
            ProductOwnerAuthorityStatus.BoundOwner,
            actorAccountId,
            actorSessionId,
            1,
            MDGsm.IdentityAccess.Contracts.ModuleContractVersion.Current,
            "test_bound_owner");

        var allowedAdapter = new IdentityAccessOrganizationAccountAccessAuthorizationAdapter(
            new FixedIdentityAccessAuthorizationContract(permission, owner));
        var allowed = await allowedAdapter.AuthorizeProductOwnerInTransactionAsync(
            "identity.accounts.update", connection, transaction, CancellationToken.None);

        Assert.Equal(OrganizationAccountAccessAuthorizationStatus.Allowed, allowed.Status);
        Assert.Equal(actorAccountId, allowed.ActorAccountId);

        var nonOwnerPermission = permission with
        {
            ReasonCode = "live_account_permission_override_or_role_locked_until_transaction_end"
        };
        var deniedAdapter = new IdentityAccessOrganizationAccountAccessAuthorizationAdapter(
            new FixedIdentityAccessAuthorizationContract(nonOwnerPermission, owner));
        var denied = await deniedAdapter.AuthorizeProductOwnerInTransactionAsync(
            "identity.accounts.update", connection, transaction, CancellationToken.None);

        Assert.Equal(OrganizationAccountAccessAuthorizationStatus.Denied, denied.Status);
        Assert.Null(denied.ActorAccountId);
        await transaction.RollbackAsync();
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Owner_branch_revoke_http_endpoint_returns_503_when_identityaccess_authorization_is_unavailable()
    {
        await using var database = await TestDatabase.CreateAsync();
        var dataSource = NpgsqlDataSource.Create(database.ConnectionString);
        var actorAccountId = Guid.CreateVersion7();
        var actorSessionId = Guid.CreateVersion7();

        var unavailablePermission = new PermissionDecision(
            PermissionDecisionStatus.Unavailable,
            "identity.accounts.update",
            actorAccountId,
            actorSessionId,
            1,
            MDGsm.IdentityAccess.Contracts.ModuleContractVersion.Current,
            "simulated_identityaccess_outage");
        var boundOwner = new ProductOwnerAuthorityDecision(
            ProductOwnerAuthorityStatus.BoundOwner,
            actorAccountId,
            actorSessionId,
            1,
            MDGsm.IdentityAccess.Contracts.ModuleContractVersion.Current,
            "test_bound_owner");
        var administration = new PostgresOrganizationAccountAccessAdministration(
            new IdentityAccessOrganizationAccountAccessAuthorizationAdapter(
                new FixedIdentityAccessAuthorizationContract(unavailablePermission, boundOwner)),
            new PostgresOrganizationHistoryStore(dataSource),
            new OrganizationAccountAccessAuditOutbox(
                new PostgresAuditEventOutboxStore(dataSource, "organization")));

        var builder = WebApplication.CreateBuilder();
        builder.WebHost.UseTestServer();
        builder.Configuration.AddInMemoryCollection(new Dictionary<string, string?>
        {
            ["Organization:AccountAccessRuntimeEnabled"] = "true"
        });
        builder.Services.AddSingleton(dataSource);
        builder.Services.AddSingleton<IOrganizationAccountAccessAdministration>(administration);
        builder.Services.AddSingleton<IAccountStore>(new UnusedAccountStore());
        builder.Services.AddSingleton<IPasswordHasher>(new EndpointMetadataOnlyPasswordHasher());
        builder.Services.AddSingleton<IIdentityAccessAuthorizationContract>(
            new FixedIdentityAccessAuthorizationContract(unavailablePermission, boundOwner));
        builder.Services.AddSingleton<IAuthenticatedActorContext>(
            new TestAuthenticatedActorContext(actorAccountId, actorSessionId));

        await using var app = builder.Build();
        app.MapIdentityAccessOwnerAdministration();
        await app.StartAsync();

        using var client = app.GetTestClient();
        using var response = await client.PostAsJsonAsync(
            $"/api/v1/identity/owner/accounts/{Guid.CreateVersion7():D}/organization-access/branch/revoke",
            new IdentityAccessOwnerAdministrationEndpoints.OwnerOrganizationAccountAccessChangeRequest(
                Guid.CreateVersion7(),
                "Verify unavailable authorization maps to 503"));

        Assert.Equal(HttpStatusCode.ServiceUnavailable, response.StatusCode);
        var payload = await response.Content.ReadFromJsonAsync<Dictionary<string, string>>();
        Assert.NotNull(payload);
        Assert.Equal("organization_account_access_unavailable", payload["error"]);
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Non_owner_authorization_cannot_create_branch_or_warehouse_assignments()
    {
        await using var database = await TestDatabase.CreateAsync();
        await database.ApplyMigrationsAsync();
        var ownerAccountId = Guid.CreateVersion7();
        var targetAccountId = Guid.CreateVersion7();
        var resources = await SeedOrganizationAccountAccessResourcesAsync(database.ConnectionString, ownerAccountId);

        await using var dataSource = NpgsqlDataSource.Create(database.ConnectionString);
        var administration = new PostgresOrganizationAccountAccessAdministration(
            new TestOrganizationAccountAccessAuthorization(ownerAccountId, allow: false),
            new PostgresOrganizationHistoryStore(dataSource),
            new OrganizationAccountAccessAuditOutbox(
                new PostgresAuditEventOutboxStore(dataSource, "organization")));

        await using (var connection = new NpgsqlConnection(database.ConnectionString))
        {
            await connection.OpenAsync();
            await using var transaction = await connection.BeginTransactionAsync();
            await Assert.ThrowsAsync<UnauthorizedAccessException>(() =>
                administration.EnsureDefaultAccessForNewAccountAsync(
                    targetAccountId,
                    "Untrusted provisioning attempt",
                    Guid.CreateVersion7(),
                    connection,
                    transaction,
                    CancellationToken.None));
            await transaction.RollbackAsync();
        }

        await using (var connection = new NpgsqlConnection(database.ConnectionString))
        {
            await connection.OpenAsync();
            await using var transaction = await connection.BeginTransactionAsync();
            await Assert.ThrowsAsync<UnauthorizedAccessException>(() =>
                administration.GrantBranchAccessAsync(
                    targetAccountId, resources.BranchId, "Untrusted Branch grant", Guid.CreateVersion7(),
                    connection, transaction, CancellationToken.None));
            await transaction.RollbackAsync();
        }

        await using (var connection = new NpgsqlConnection(database.ConnectionString))
        {
            await connection.OpenAsync();
            await using var transaction = await connection.BeginTransactionAsync();
            await Assert.ThrowsAsync<UnauthorizedAccessException>(() =>
                administration.GrantWarehouseAccessAsync(
                    targetAccountId, resources.WarehouseId, "Untrusted Warehouse grant", Guid.CreateVersion7(),
                    connection, transaction, CancellationToken.None));
            await transaction.RollbackAsync();
        }

        await AssertOrganizationAssignmentCountsAsync(
            database.ConnectionString, targetAccountId,
            expectedBranchRows: 0, expectedWarehouseRows: 0,
            expectedHistoryRows: 0, expectedOutboxRows: 0);
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Account_and_both_scope_assignments_roll_back_when_second_history_append_fails()
    {
        await using var database = await TestDatabase.CreateAsync();
        await database.ApplyMigrationsAsync();
        var ownerAccountId = Guid.CreateVersion7();
        var targetAccountId = Guid.CreateVersion7();
        await SeedOrganizationAccountAccessResourcesAsync(database.ConnectionString, ownerAccountId);

        await using var dataSource = NpgsqlDataSource.Create(database.ConnectionString);
        var history = new PostgresOrganizationHistoryStore(dataSource);
        var failingHistory = new FailOnSecondOrganizationHistoryAppend(history);
        var administration = new PostgresOrganizationAccountAccessAdministration(
            new TestOrganizationAccountAccessAuthorization(ownerAccountId),
            failingHistory,
            new OrganizationAccountAccessAuditOutbox(
                new PostgresAuditEventOutboxStore(dataSource, "organization")));

        await using (var connection = new NpgsqlConnection(database.ConnectionString))
        {
            await connection.OpenAsync();
            await using var transaction = await connection.BeginTransactionAsync();
            await Assert.ThrowsAsync<InvalidOperationException>(() =>
                administration.EnsureDefaultAccessForNewAccountAsync(
                    targetAccountId,
                    "Intentional History failure",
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
        var administration = new PostgresOrganizationAccountAccessAdministration(
            new TestOrganizationAccountAccessAuthorization(ownerAccountId),
            new PostgresOrganizationHistoryStore(dataSource),
            new OrganizationAccountAccessAuditOutbox(
                new PostgresAuditEventOutboxStore(dataSource, "organization")));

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
            Assert.Single(attempt.BranchAssignments, x => x.IsUsable);
            Assert.Single(attempt.WarehouseAssignments, x => x.IsUsable);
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

    private sealed class EndpointMetadataOnlyPasswordHasher : IPasswordHasher
    {
        public short CurrentVersion => 1;
        public string DummyHash => "endpoint-metadata-only";
        public string Hash(string password) =>
            throw new InvalidOperationException("Password hashing is not part of this route test.");
        public bool Verify(string hash, string password) =>
            throw new InvalidOperationException("Password verification is not part of this route test.");
    }

    private sealed class TestAuthenticatedActorContext(Guid accountId, Guid sessionId)
        : IAuthenticatedActorContext
    {
        public Guid AccountId { get; } = accountId;
        public Guid SessionId { get; } = sessionId;
        public long CredentialVersion => 1;
        public DateTimeOffset AuthenticatedAtUtc => DateTimeOffset.UtcNow;
    }

    private sealed class UnusedAccountStore : IAccountStore
    {
        public Task<Account?> FindByNormalizedUsernameAsync(
            string normalizedUsername,
            CancellationToken cancellationToken) =>
            throw new InvalidOperationException("Account lookup must not run after authorization becomes unavailable.");

        public Task<Account?> FindByIdAsync(AccountId id, CancellationToken cancellationToken) =>
            throw new InvalidOperationException("Account lookup must not run after authorization becomes unavailable.");

        public Task SaveAsync(Account account, CancellationToken cancellationToken) =>
            throw new InvalidOperationException("Account writes are not part of this test.");
    }

    private sealed class FixedIdentityAccessAuthorizationContract(
        PermissionDecision permission,
        ProductOwnerAuthorityDecision owner) : IIdentityAccessAuthorizationContract
    {
        public Task<CurrentPrincipalDecision> ResolveCurrentPrincipalAsync(
            CancellationToken cancellationToken) =>
            throw new NotSupportedException("The Organization adapter does not use principal snapshots.");

        public Task<PermissionDecision> EvaluateCurrentPermissionAsync(
            string permissionKey,
            CancellationToken cancellationToken) =>
            throw new NotSupportedException("The Organization adapter requires transaction-scoped permission evaluation.");

        public Task<PermissionDecision> EvaluateCurrentPermissionInTransactionAsync(
            string permissionKey,
            DbConnection connection,
            DbTransaction transaction,
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            if (connection.State != System.Data.ConnectionState.Open
                || !ReferenceEquals(transaction.Connection, connection))
                throw new InvalidOperationException("The test must use the exact open caller transaction.");
            return Task.FromResult(permission with { PermissionKey = permissionKey });
        }

        public Task<ProductOwnerAuthorityDecision> ResolveCurrentProductOwnerAuthorityAsync(
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            _ = owner;
            throw new NotSupportedException(
                "Organization authorization must use the transaction-scoped IdentityAccess Owner proof.");
        }
    }

    private sealed class TestOrganizationAccountAccessAuthorization(
        Guid ownerAccountId,
        bool allow = true) : IOrganizationAccountAccessAuthorization
    {
        public ValueTask<OrganizationAccountAccessAuthorizationDecision>
            AuthorizeProductOwnerInTransactionAsync(
                string permissionKey,
                DbConnection connection,
                DbTransaction transaction,
                CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            if (connection.State != System.Data.ConnectionState.Open
                || !ReferenceEquals(transaction.Connection, connection))
            {
                return ValueTask.FromResult(new OrganizationAccountAccessAuthorizationDecision(
                    OrganizationAccountAccessAuthorizationStatus.Unavailable,
                    null,
                    "transaction_connection_mismatch"));
            }

            return ValueTask.FromResult(new OrganizationAccountAccessAuthorizationDecision(
                allow
                    ? OrganizationAccountAccessAuthorizationStatus.Allowed
                    : OrganizationAccountAccessAuthorizationStatus.Denied,
                allow ? ownerAccountId : null,
                allow ? "test_owner_permission:" + permissionKey : "test_non_owner"));
        }
    }

    private sealed class FailOnSecondOrganizationHistoryAppend(IOrganizationHistoryWriter inner)
        : IOrganizationHistoryWriter
    {
        private int _calls;

        public ValueTask AppendAsync(
            OrganizationHistoryRecord record,
            IOrganizationTransaction transaction,
            CancellationToken cancellationToken)
        {
            if (Interlocked.Increment(ref _calls) == 2)
                throw new InvalidOperationException("Intentional second History append failure.");
            return inner.AppendAsync(record, transaction, cancellationToken);
        }
    }
}
