using System.Data.Common;
using MDGsm.IdentityAccess.Contracts;
using MDGsm.IdentityAccess.Application;
using System.Security.Cryptography;
using MDGsm.Infrastructure.IdentityAccess;
using MDGsm.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Npgsql;
using NpgsqlTypes;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

[Collection("IdentityAccessPostgres")]
public sealed class IdentityAccessResourceResolverPostgresTests
{
    [Fact, Trait("Category", "Integration")]
    public async Task Record_access_checks_exact_permission_before_resolving_resource_in_the_same_transaction()
    {
        await using var connection = await OpenAsync();
        var actor = Guid.CreateVersion7();
        var target = Guid.CreateVersion7();
        await using (var seed = await connection.BeginTransactionAsync())
        {
            await InsertAccount(connection, seed, actor, "record-access-actor");
            await InsertAccount(connection, seed, target, "record-access-target");
            await seed.CommitAsync();
        }

        await using var transaction = await connection.BeginTransactionAsync();
        var principal = new CurrentPrincipalDecision(
            PrincipalDecisionStatus.Authenticated,
            actor,
            Guid.CreateVersion7(),
            1,
            "ENABLED",
            "ACTIVE",
            DateTimeOffset.UtcNow,
            ModuleContractVersion.Current,
            "test-server-session");
        var authorization = new FakeAuthorizationContract(principal, PermissionDecisionStatus.Allowed);
        var recordAccess = new IdentityAccessRecordAccessResolver(
            authorization, new PostgresIdentityAccessResourceResolver());

        var decision = await recordAccess.ResolveAccountAsync(
            target, IdentityAccessResourceScope.Business, connection, transaction);

        Assert.Equal(IdentityAccessRecordAccessStatus.Allowed, decision.Status);
        Assert.Equal("identity.accounts.read", decision.PermissionKey);
        Assert.Equal(target, decision.Resource!.AccountId);
        Assert.Equal("identity.accounts.read", authorization.LastPermissionKey);
        Assert.Same(connection, authorization.LastConnection);
        Assert.Same(transaction, authorization.LastTransaction);
        Assert.Equal(1, authorization.PermissionChecks);
        await transaction.RollbackAsync();
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Record_access_denies_missing_permission_before_source_lookup()
    {
        await using var connection = await OpenAsync();
        await using var transaction = await connection.BeginTransactionAsync();
        var principal = new CurrentPrincipalDecision(
            PrincipalDecisionStatus.Authenticated,
            Guid.CreateVersion7(),
            Guid.CreateVersion7(),
            1,
            "ENABLED",
            "ACTIVE",
            DateTimeOffset.UtcNow,
            ModuleContractVersion.Current,
            "test-server-session");
        var authorization = new FakeAuthorizationContract(principal, PermissionDecisionStatus.Denied);
        var recordAccess = new IdentityAccessRecordAccessResolver(
            authorization, new PostgresIdentityAccessResourceResolver());

        var decision = await recordAccess.ResolveAccountAsync(
            Guid.CreateVersion7(), IdentityAccessResourceScope.Business, connection, transaction);

        Assert.Equal(IdentityAccessRecordAccessStatus.Denied, decision.Status);
        Assert.Null(decision.Resource);
        Assert.Equal("identity.accounts.read", authorization.LastPermissionKey);
        Assert.Equal(1, authorization.PermissionChecks);
        await transaction.RollbackAsync();
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Record_access_requires_bound_owner_for_business_recovery_and_session_policy()
    {
        await using var connection = await OpenAsync();
        await using var transaction = await connection.BeginTransactionAsync();
        var actor = Guid.CreateVersion7();
        var principal = new CurrentPrincipalDecision(
            PrincipalDecisionStatus.Authenticated,
            actor,
            Guid.CreateVersion7(),
            1,
            "ENABLED",
            "ACTIVE",
            DateTimeOffset.UtcNow,
            ModuleContractVersion.Current,
            "test-server-session");
        var authorization = new FakeAuthorizationContract(
            principal,
            PermissionDecisionStatus.Allowed,
            ProductOwnerAuthorityStatus.Unavailable);
        var recordAccess = new IdentityAccessRecordAccessResolver(
            authorization, new PostgresIdentityAccessResourceResolver());

        var recovery = await recordAccess.ResolveRecoveryChallengeAsync(
            Guid.CreateVersion7(), Guid.CreateVersion7(), IdentityAccessResourceScope.Business,
            connection, transaction);
        var selfRecovery = await recordAccess.ResolveRecoveryChallengeAsync(
            actor, Guid.CreateVersion7(), IdentityAccessResourceScope.Self,
            connection, transaction);
        var policy = await recordAccess.ResolveSessionPolicyAsync(
            IdentityAccessResourceScope.Business, connection, transaction);

        Assert.Equal(IdentityAccessRecordAccessStatus.Unavailable, recovery.Status);
        Assert.Equal(IdentityAccessRecordAccessStatus.Unavailable, selfRecovery.Status);
        Assert.Equal(IdentityAccessRecordAccessStatus.Unavailable, policy.Status);
        Assert.Null(recovery.Resource);
        Assert.Null(selfRecovery.Resource);
        Assert.Null(policy.Resource);
        Assert.Equal(3, authorization.PermissionChecks);
        Assert.Equal("identity.sessions.settings.manage", authorization.LastPermissionKey);
        await transaction.RollbackAsync();
    }


    [Fact, Trait("Category", "Integration")]
    public async Task Record_access_requires_immutable_owner_binding_for_every_owner_only_identity_resource()
    {
        await using var connection = await OpenAsync();
        await using var transaction = await connection.BeginTransactionAsync();
        var actor = Guid.CreateVersion7();
        var session = Guid.CreateVersion7();
        var target = Guid.CreateVersion7();
        var role = Guid.CreateVersion7();
        var principal = new CurrentPrincipalDecision(
            PrincipalDecisionStatus.Authenticated,
            actor,
            session,
            1,
            "ENABLED",
            "ACTIVE",
            DateTimeOffset.UtcNow,
            ModuleContractVersion.Current,
            "test-server-session");
        var authorization = new FakeAuthorizationContract(
            principal,
            PermissionDecisionStatus.Allowed,
            ProductOwnerAuthorityStatus.NotOwner);
        var recordAccess = new IdentityAccessRecordAccessResolver(
            authorization, new PostgresIdentityAccessResourceResolver());

        var sessionDecision = await recordAccess.ResolveSessionAsync(
            target, Guid.CreateVersion7(), IdentityAccessResourceScope.Business, connection, transaction);
        var selfRecoveryDecision = await recordAccess.ResolveRecoveryChallengeAsync(
            actor, Guid.CreateVersion7(), IdentityAccessResourceScope.Self, connection, transaction);
        var businessRecoveryDecision = await recordAccess.ResolveRecoveryChallengeAsync(
            target, Guid.CreateVersion7(), IdentityAccessResourceScope.Business, connection, transaction);
        var roleAssignmentDecision = await recordAccess.ResolveRoleAssignmentAsync(
            target, role, IdentityAccessResourceScope.Business, connection, transaction);
        var permissionPolicyDecision = await recordAccess.ResolvePermissionPolicyAsync(
            role, "identity.accounts.read", IdentityAccessResourceScope.Business, connection, transaction);
        var sessionPolicyDecision = await recordAccess.ResolveSessionPolicyAsync(
            IdentityAccessResourceScope.Business, connection, transaction);

        AssertOwnerDenied(sessionDecision);
        AssertOwnerDenied(selfRecoveryDecision);
        AssertOwnerDenied(businessRecoveryDecision);
        AssertOwnerDenied(roleAssignmentDecision);
        AssertOwnerDenied(permissionPolicyDecision);
        AssertOwnerDenied(sessionPolicyDecision);

        Assert.Equal("identity.sessions.revoke", sessionDecision.PermissionKey);
        Assert.Equal("identity.recovery.execute", selfRecoveryDecision.PermissionKey);
        Assert.Equal("identity.credentials.reset", businessRecoveryDecision.PermissionKey);
        Assert.Equal("identity.roles.assign", roleAssignmentDecision.PermissionKey);
        Assert.Equal("identity.permissions.manage", permissionPolicyDecision.PermissionKey);
        Assert.Equal("identity.sessions.settings.manage", sessionPolicyDecision.PermissionKey);

        await transaction.RollbackAsync();

        static void AssertOwnerDenied<T>(IdentityAccessRecordAccessDecision<T> decision) where T : class
        {
            Assert.Equal(IdentityAccessRecordAccessStatus.Denied, decision.Status);
            Assert.Equal("BOUND_PRODUCT_OWNER_REQUIRED", decision.ReasonCode);
            Assert.Null(decision.Resource);
        }
    }


    [Fact, Trait("Category", "Integration")]
    public async Task Record_access_allows_only_the_exact_session_bound_product_owner()
    {
        await using var connection = await OpenAsync();
        await using var transaction = await connection.BeginTransactionAsync();
        var actor = Guid.CreateVersion7();
        var session = Guid.CreateVersion7();
        var principal = new CurrentPrincipalDecision(
            PrincipalDecisionStatus.Authenticated,
            actor,
            session,
            1,
            "ENABLED",
            "ACTIVE",
            DateTimeOffset.UtcNow,
            ModuleContractVersion.Current,
            "test-server-session");
        await InsertAccount(connection, transaction, actor, "bound-owner-session-policy");
        await using (var seed = new NpgsqlCommand("""
            INSERT INTO identity.system_settings
                (settings_id, max_active_users, heartbeat_interval_seconds, session_lease_seconds, updated_at_utc)
            VALUES (1, 5, 30, 180, now())
            ON CONFLICT (settings_id) DO UPDATE SET updated_at_utc = EXCLUDED.updated_at_utc;
            """, connection, transaction))
            await seed.ExecuteNonQueryAsync();

        var authorization = new FakeAuthorizationContract(
            principal,
            PermissionDecisionStatus.Allowed,
            ProductOwnerAuthorityStatus.BoundOwner);
        var recordAccess = new IdentityAccessRecordAccessResolver(
            authorization, new PostgresIdentityAccessResourceResolver());

        var decision = await recordAccess.ResolveSessionPolicyAsync(
            IdentityAccessResourceScope.Business, connection, transaction);

        Assert.Equal(IdentityAccessRecordAccessStatus.Allowed, decision.Status);
        Assert.Equal("identity.sessions.settings.manage", decision.PermissionKey);
        Assert.Equal(5, decision.Resource!.MaxActiveUsers);
        Assert.Equal(30, decision.Resource.HeartbeatIntervalSeconds);
        Assert.Equal(180, decision.Resource.SessionLeaseSeconds);
        Assert.Equal(1, authorization.PermissionChecks);
        Assert.Same(connection, authorization.LastConnection);
        Assert.Same(transaction, authorization.LastTransaction);
        await transaction.RollbackAsync();
    }


    [Fact, Trait("Category", "Integration")]
    public async Task Record_access_allows_bound_owner_for_every_owner_only_resource_in_the_same_transaction()
    {
        await using var connection = await OpenAsync();
        await using var transaction = await connection.BeginTransactionAsync();

        var actor = Guid.CreateVersion7();
        var ownerSession = Guid.CreateVersion7();
        var target = Guid.CreateVersion7();
        var targetSession = Guid.CreateVersion7();
        var role = Guid.CreateVersion7();
        var permissionId = Guid.CreateVersion7();
        var selfChallengeId = Guid.CreateVersion7();
        var businessChallengeId = Guid.CreateVersion7();
        var client = Guid.CreateVersion7();
        var now = DateTimeOffset.UtcNow;

        await InsertAccount(connection, transaction, actor, "record-access-bound-owner");
        await InsertAccount(connection, transaction, target, "record-access-managed-account");
        await InsertRole(connection, transaction, role);

        await using (var sessionSeed = new NpgsqlCommand("""
            INSERT INTO identity.sessions
              (session_id, account_id, token_digest, created_at_utc, last_seen_at_utc,
               lease_expires_at_utc, credential_version_at_issue, client_instance_id)
            VALUES (@sid, @aid, @digest, @created, @lastSeen, @lease, 1, @client);
            """, connection, transaction))
        {
            sessionSeed.Parameters.AddWithValue("sid", targetSession);
            sessionSeed.Parameters.AddWithValue("aid", target);
            sessionSeed.Parameters.AddWithValue("digest", NpgsqlDbType.Bytea, RandomNumberGenerator.GetBytes(32));
            sessionSeed.Parameters.AddWithValue("created", NpgsqlDbType.TimestampTz, now.AddHours(-13));
            sessionSeed.Parameters.AddWithValue("lastSeen", NpgsqlDbType.TimestampTz, now.AddMinutes(-20));
            sessionSeed.Parameters.AddWithValue("lease", NpgsqlDbType.TimestampTz, now.AddMinutes(2));
            sessionSeed.Parameters.AddWithValue("client", client);
            await sessionSeed.ExecuteNonQueryAsync();
        }

        foreach (var (challengeId, accountId) in new[]
                 {
                     (selfChallengeId, actor),
                     (businessChallengeId, target)
                 })
        {
            await using var challengeSeed = new NpgsqlCommand("""
                INSERT INTO identity.recovery_challenges
                    (challenge_id, account_id, challenge_digest, channel, created_at_utc, expires_at_utc)
                VALUES (@id, @account, @digest, 'email', @created, @expires);
                """, connection, transaction);
            challengeSeed.Parameters.AddWithValue("id", challengeId);
            challengeSeed.Parameters.AddWithValue("account", accountId);
            challengeSeed.Parameters.AddWithValue("digest", NpgsqlDbType.Bytea, RandomNumberGenerator.GetBytes(32));
            challengeSeed.Parameters.AddWithValue("created", NpgsqlDbType.TimestampTz, now);
            challengeSeed.Parameters.AddWithValue("expires", NpgsqlDbType.TimestampTz, now.AddMinutes(10));
            await challengeSeed.ExecuteNonQueryAsync();
        }

        await using (var roleAssignmentSeed = new NpgsqlCommand("""
            INSERT INTO identity.account_roles
                (account_id, role_id, assignment_reason, assigned_at_utc)
            VALUES (@account, @role, 'bound-owner RecordAccess integration test', @assigned);
            """, connection, transaction))
        {
            roleAssignmentSeed.Parameters.AddWithValue("account", target);
            roleAssignmentSeed.Parameters.AddWithValue("role", role);
            roleAssignmentSeed.Parameters.AddWithValue("assigned", NpgsqlDbType.TimestampTz, now);
            await roleAssignmentSeed.ExecuteNonQueryAsync();
        }

        await using (var permissionSeed = new NpgsqlCommand("""
            INSERT INTO identity.permissions
                (permission_id, permission_key, display_name, risk_level, is_active)
            VALUES (@id, 'identity.accounts.read', 'Read identity accounts', 'standard', true);
            """, connection, transaction))
        {
            permissionSeed.Parameters.AddWithValue("id", permissionId);
            await permissionSeed.ExecuteNonQueryAsync();
        }

        await using (var rolePermissionSeed = new NpgsqlCommand("""
            INSERT INTO identity.role_permissions (role_id, permission_id)
            VALUES (@role, @permission);
            """, connection, transaction))
        {
            rolePermissionSeed.Parameters.AddWithValue("role", role);
            rolePermissionSeed.Parameters.AddWithValue("permission", permissionId);
            await rolePermissionSeed.ExecuteNonQueryAsync();
        }

        await using (var settingsSeed = new NpgsqlCommand("""
            INSERT INTO identity.system_settings
                (settings_id, max_active_users, heartbeat_interval_seconds, session_lease_seconds, updated_at_utc)
            VALUES (1, 5, 30, 180, @now)
            ON CONFLICT (settings_id) DO UPDATE SET
                max_active_users = EXCLUDED.max_active_users,
                heartbeat_interval_seconds = EXCLUDED.heartbeat_interval_seconds,
                session_lease_seconds = EXCLUDED.session_lease_seconds,
                updated_at_utc = EXCLUDED.updated_at_utc;
            """, connection, transaction))
        {
            settingsSeed.Parameters.AddWithValue("now", NpgsqlDbType.TimestampTz, now);
            await settingsSeed.ExecuteNonQueryAsync();
        }

        var principal = new CurrentPrincipalDecision(
            PrincipalDecisionStatus.Authenticated,
            actor,
            ownerSession,
            1,
            "ENABLED",
            "ACTIVE",
            now,
            ModuleContractVersion.Current,
            "test-server-session");
        var authorization = new FakeAuthorizationContract(
            principal,
            PermissionDecisionStatus.Allowed,
            ProductOwnerAuthorityStatus.BoundOwner);
        var recordAccess = new IdentityAccessRecordAccessResolver(
            authorization, new PostgresIdentityAccessResourceResolver());

        var sessionDecision = await recordAccess.ResolveSessionAsync(
            target, targetSession, IdentityAccessResourceScope.Business, connection, transaction);
        var selfRecoveryDecision = await recordAccess.ResolveRecoveryChallengeAsync(
            actor, selfChallengeId, IdentityAccessResourceScope.Self, connection, transaction);
        var businessRecoveryDecision = await recordAccess.ResolveRecoveryChallengeAsync(
            target, businessChallengeId, IdentityAccessResourceScope.Business, connection, transaction);
        var roleAssignmentDecision = await recordAccess.ResolveRoleAssignmentAsync(
            target, role, IdentityAccessResourceScope.Business, connection, transaction);
        var permissionPolicyDecision = await recordAccess.ResolvePermissionPolicyAsync(
            role, "identity.accounts.read", IdentityAccessResourceScope.Business, connection, transaction);
        var sessionPolicyDecision = await recordAccess.ResolveSessionPolicyAsync(
            IdentityAccessResourceScope.Business, connection, transaction);

        Assert.Equal(IdentityAccessRecordAccessStatus.Allowed, sessionDecision.Status);
        Assert.Equal(targetSession, sessionDecision.Resource!.SessionId);
        Assert.Equal("identity.sessions.revoke", sessionDecision.PermissionKey);

        Assert.Equal(IdentityAccessRecordAccessStatus.Allowed, selfRecoveryDecision.Status);
        Assert.Equal(selfChallengeId, selfRecoveryDecision.Resource!.ChallengeId);
        Assert.Equal("identity.recovery.execute", selfRecoveryDecision.PermissionKey);

        Assert.Equal(IdentityAccessRecordAccessStatus.Allowed, businessRecoveryDecision.Status);
        Assert.Equal(businessChallengeId, businessRecoveryDecision.Resource!.ChallengeId);
        Assert.Equal("identity.credentials.reset", businessRecoveryDecision.PermissionKey);

        Assert.Equal(IdentityAccessRecordAccessStatus.Allowed, roleAssignmentDecision.Status);
        Assert.Equal(role, roleAssignmentDecision.Resource!.RoleId);
        Assert.Equal("identity.roles.assign", roleAssignmentDecision.PermissionKey);

        Assert.Equal(IdentityAccessRecordAccessStatus.Allowed, permissionPolicyDecision.Status);
        Assert.Equal("identity.accounts.read", permissionPolicyDecision.Resource!.PermissionKey);
        Assert.Equal("identity.permissions.manage", permissionPolicyDecision.PermissionKey);

        Assert.Equal(IdentityAccessRecordAccessStatus.Allowed, sessionPolicyDecision.Status);
        Assert.Equal(5, sessionPolicyDecision.Resource!.MaxActiveUsers);
        Assert.Equal(30, sessionPolicyDecision.Resource.HeartbeatIntervalSeconds);
        Assert.Equal(180, sessionPolicyDecision.Resource.SessionLeaseSeconds);
        Assert.Equal("identity.sessions.settings.manage", sessionPolicyDecision.PermissionKey);

        Assert.Equal(6, authorization.PermissionChecks);
        Assert.Same(connection, authorization.LastConnection);
        Assert.Same(transaction, authorization.LastTransaction);
        await transaction.RollbackAsync();
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Record_access_rejects_owner_decision_for_another_account_or_session()
    {
        await using var connection = await OpenAsync();
        await using var transaction = await connection.BeginTransactionAsync();
        var actor = Guid.CreateVersion7();
        var session = Guid.CreateVersion7();
        var principal = new CurrentPrincipalDecision(
            PrincipalDecisionStatus.Authenticated,
            actor,
            session,
            1,
            "ENABLED",
            "ACTIVE",
            DateTimeOffset.UtcNow,
            ModuleContractVersion.Current,
            "test-server-session");
        var authorization = new FakeAuthorizationContract(
            principal,
            PermissionDecisionStatus.Allowed,
            ProductOwnerAuthorityStatus.BoundOwner,
            ownerAccountId: Guid.CreateVersion7(),
            ownerSessionId: session);
        var recordAccess = new IdentityAccessRecordAccessResolver(
            authorization, new PostgresIdentityAccessResourceResolver());

        var decision = await recordAccess.ResolveSessionPolicyAsync(
            IdentityAccessResourceScope.Business, connection, transaction);

        Assert.Equal(IdentityAccessRecordAccessStatus.Unavailable, decision.Status);
        Assert.Null(decision.Resource);
        Assert.Equal("OWNER_BINDING_UNAVAILABLE_OR_MISMATCHED", decision.ReasonCode);

        var wrongSessionAuthorization = new FakeAuthorizationContract(
            principal,
            PermissionDecisionStatus.Allowed,
            ProductOwnerAuthorityStatus.BoundOwner,
            ownerAccountId: actor,
            ownerSessionId: Guid.CreateVersion7());
        var wrongSessionRecordAccess = new IdentityAccessRecordAccessResolver(
            wrongSessionAuthorization, new PostgresIdentityAccessResourceResolver());
        var wrongSessionDecision = await wrongSessionRecordAccess.ResolveSessionPolicyAsync(
            IdentityAccessResourceScope.Business, connection, transaction);

        Assert.Equal(IdentityAccessRecordAccessStatus.Unavailable, wrongSessionDecision.Status);
        Assert.Null(wrongSessionDecision.Resource);
        Assert.Equal("OWNER_BINDING_UNAVAILABLE_OR_MISMATCHED", wrongSessionDecision.ReasonCode);
        Assert.Equal(1, wrongSessionAuthorization.PermissionChecks);
        await transaction.RollbackAsync();
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Record_access_keeps_offline_recovery_codes_disabled()
    {
        await using var connection = await OpenAsync();
        await using var transaction = await connection.BeginTransactionAsync();
        var principal = new CurrentPrincipalDecision(
            PrincipalDecisionStatus.Authenticated,
            Guid.CreateVersion7(),
            Guid.CreateVersion7(),
            1,
            "ENABLED",
            "ACTIVE",
            DateTimeOffset.UtcNow,
            ModuleContractVersion.Current,
            "test-server-session");
        var authorization = new FakeAuthorizationContract(principal, PermissionDecisionStatus.Allowed);
        var recordAccess = new IdentityAccessRecordAccessResolver(
            authorization, new PostgresIdentityAccessResourceResolver());

        var decision = await recordAccess.ResolveRecoveryCodeAsync(
            principal.AccountId!.Value, Guid.CreateVersion7(), IdentityAccessResourceScope.Self,
            connection, transaction);

        Assert.Equal(IdentityAccessRecordAccessStatus.Denied, decision.Status);
        Assert.Equal("RECOVERY_CODE_FLOW_DISABLED", decision.ReasonCode);
        Assert.Equal(0, authorization.PermissionChecks);
        await transaction.RollbackAsync();
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Record_access_rejects_mismatched_caller_transaction_before_permission_evaluation()
    {
        await using var connection = await OpenAsync();
        await using var otherConnection = await OpenAsync();
        await using var transaction = await connection.BeginTransactionAsync();
        await using var otherTransaction = await otherConnection.BeginTransactionAsync();
        var principal = new CurrentPrincipalDecision(
            PrincipalDecisionStatus.Authenticated,
            Guid.CreateVersion7(),
            Guid.CreateVersion7(),
            1,
            "ENABLED",
            "ACTIVE",
            DateTimeOffset.UtcNow,
            ModuleContractVersion.Current,
            "test-server-session");
        var authorization = new FakeAuthorizationContract(principal, PermissionDecisionStatus.Allowed);
        var recordAccess = new IdentityAccessRecordAccessResolver(
            authorization, new PostgresIdentityAccessResourceResolver());

        var decision = await recordAccess.ResolveAccountAsync(
            Guid.CreateVersion7(), IdentityAccessResourceScope.Business, otherConnection, transaction);

        Assert.Equal(IdentityAccessRecordAccessStatus.Unavailable, decision.Status);
        Assert.Equal("CALLER_TRANSACTION_UNAVAILABLE", decision.ReasonCode);
        Assert.Equal(0, authorization.PermissionChecks);
        await transaction.RollbackAsync();
        await otherTransaction.RollbackAsync();
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Record_access_uses_the_real_transaction_scoped_permission_contract_before_source_resolution()
    {
        await using var connection = await OpenAsync();
        var actor = Guid.CreateVersion7();
        var target = Guid.CreateVersion7();
        var session = Guid.CreateVersion7();
        var role = Guid.CreateVersion7();
        var permission = Guid.CreateVersion7();
        var client = Guid.CreateVersion7();
        var tokenDigest = RandomNumberGenerator.GetBytes(32);
        var now = DateTimeOffset.UtcNow;

        await using (var seed = await connection.BeginTransactionAsync())
        {
            await InsertAccount(connection, seed, actor, "record-access-real-actor");
            await InsertAccount(connection, seed, target, "record-access-real-target");
            await InsertRole(connection, seed, role);
            await using (var permissionRow = new NpgsqlCommand("""
                INSERT INTO identity.permissions
                    (permission_id, permission_key, display_name, risk_level, is_active)
                VALUES (@id, 'identity.accounts.read', 'Read identity accounts', 'standard', true);
                """, connection, seed))
            {
                permissionRow.Parameters.AddWithValue("id", permission);
                await permissionRow.ExecuteNonQueryAsync();
            }
            await using (var assignment = new NpgsqlCommand("""
                INSERT INTO identity.account_roles
                    (account_id, role_id, assigned_at_utc, assignment_reason)
                VALUES (@account, @role, @now, 'record-access integration test');
                """, connection, seed))
            {
                assignment.Parameters.AddWithValue("account", actor);
                assignment.Parameters.AddWithValue("role", role);
                assignment.Parameters.AddWithValue("now", NpgsqlDbType.TimestampTz, now);
                await assignment.ExecuteNonQueryAsync();
            }
            await using (var rolePermission = new NpgsqlCommand("""
                INSERT INTO identity.role_permissions (role_id, permission_id)
                VALUES (@role, @permission);
                """, connection, seed))
            {
                rolePermission.Parameters.AddWithValue("role", role);
                rolePermission.Parameters.AddWithValue("permission", permission);
                await rolePermission.ExecuteNonQueryAsync();
            }
            await using (var sessionRow = new NpgsqlCommand("""
                INSERT INTO identity.sessions
                    (session_id, account_id, token_digest, created_at_utc, last_seen_at_utc,
                     lease_expires_at_utc, credential_version_at_issue, client_instance_id)
                VALUES (@session, @account, @digest, @created, @lastSeen, @lease, 1, @client);
                """, connection, seed))
            {
                sessionRow.Parameters.AddWithValue("session", session);
                sessionRow.Parameters.AddWithValue("account", actor);
                sessionRow.Parameters.AddWithValue("digest", NpgsqlDbType.Bytea, tokenDigest);
                sessionRow.Parameters.AddWithValue("created", NpgsqlDbType.TimestampTz, now);
                sessionRow.Parameters.AddWithValue("lastSeen", NpgsqlDbType.TimestampTz, now);
                sessionRow.Parameters.AddWithValue("lease", NpgsqlDbType.TimestampTz, now.AddMinutes(5));
                sessionRow.Parameters.AddWithValue("client", client);
                await sessionRow.ExecuteNonQueryAsync();
            }
            await seed.CommitAsync();
        }

        try
        {
            var principalAccessor = new FakeValidatedPrincipalAccessor(actor, session, 1);
            var authorization = new IdentityAccessAuthorizationContractAdapter(
                principalAccessor, new UnavailableRequestAuthorizationStore());
            var recordAccess = new IdentityAccessRecordAccessResolver(
                authorization, new PostgresIdentityAccessResourceResolver());

            await using var transaction = await connection.BeginTransactionAsync();
            // A recent session, caller transaction and exact grant authorize the source lookup.
            var decision = await recordAccess.ResolveAccountAsync(
                target, IdentityAccessResourceScope.Business, connection, transaction);

            Assert.Equal(IdentityAccessRecordAccessStatus.Allowed, decision.Status);
            Assert.Equal("identity.accounts.read", decision.PermissionKey);
            Assert.Equal(target, decision.Resource!.AccountId);

            await using (var age = new NpgsqlCommand("""
                UPDATE identity.sessions
                SET last_seen_at_utc = clock_timestamp() - interval '16 minutes'
                WHERE session_id = @session;
                """, connection, transaction))
            {
                age.Parameters.AddWithValue("session", session);
                await age.ExecuteNonQueryAsync();
            }
            var idleDenied = await recordAccess.ResolveAccountAsync(
                target, IdentityAccessResourceScope.Business, connection, transaction);
            Assert.Equal(IdentityAccessRecordAccessStatus.Denied, idleDenied.Status);
            Assert.Null(idleDenied.Resource);

            await using (var age = new NpgsqlCommand("""
                UPDATE identity.sessions
                SET last_seen_at_utc = clock_timestamp(),
                    created_at_utc = clock_timestamp() - interval '13 hours'
                WHERE session_id = @session;
                """, connection, transaction))
            {
                age.Parameters.AddWithValue("session", session);
                await age.ExecuteNonQueryAsync();
            }
            var absoluteDenied = await recordAccess.ResolveAccountAsync(
                target, IdentityAccessResourceScope.Business, connection, transaction);
            Assert.Equal(IdentityAccessRecordAccessStatus.Denied, absoluteDenied.Status);
            Assert.Null(absoluteDenied.Resource);

            await using var competing = await OpenAsync();
            await using var competingTransaction = await competing.BeginTransactionAsync();
            await using var lockCommand = new NpgsqlCommand(
                "SELECT account_id FROM identity.accounts WHERE account_id = @target FOR UPDATE NOWAIT;",
                competing, competingTransaction);
            lockCommand.Parameters.AddWithValue("target", target);
            var lockFailure = await Assert.ThrowsAsync<PostgresException>(
                () => lockCommand.ExecuteScalarAsync());
            Assert.Equal("55P03", lockFailure.SqlState);

            await competingTransaction.RollbackAsync();
            await transaction.RollbackAsync();
        }
        finally
        {
            CryptographicOperations.ZeroMemory(tokenDigest);
        }
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Record_access_does_not_lock_or_resolve_target_when_the_real_permission_query_denies()
    {
        await using var connection = await OpenAsync();
        var actor = Guid.CreateVersion7();
        var target = Guid.CreateVersion7();
        var session = Guid.CreateVersion7();
        var client = Guid.CreateVersion7();
        var tokenDigest = RandomNumberGenerator.GetBytes(32);
        var now = DateTimeOffset.UtcNow;

        await using (var seed = await connection.BeginTransactionAsync())
        {
            await InsertAccount(connection, seed, actor, "record-access-denied-actor");
            await InsertAccount(connection, seed, target, "record-access-denied-target");
            await using (var insert = new NpgsqlCommand("""
                INSERT INTO identity.sessions
                    (session_id, account_id, token_digest, created_at_utc, last_seen_at_utc,
                     lease_expires_at_utc, credential_version_at_issue, client_instance_id)
                VALUES (@session, @account, @digest, @now, @now, @lease, 1, @client);
                """, connection, seed))
            {
                insert.Parameters.AddWithValue("session", session);
                insert.Parameters.AddWithValue("account", actor);
                insert.Parameters.AddWithValue("digest", NpgsqlDbType.Bytea, tokenDigest);
                insert.Parameters.AddWithValue("now", NpgsqlDbType.TimestampTz, now);
                insert.Parameters.AddWithValue("lease", NpgsqlDbType.TimestampTz, now.AddMinutes(5));
                insert.Parameters.AddWithValue("client", client);
                await insert.ExecuteNonQueryAsync();
            }
            await seed.CommitAsync();
        }

        try
        {
            var authorization = new IdentityAccessAuthorizationContractAdapter(
                new FakeValidatedPrincipalAccessor(actor, session, 1),
                new UnavailableRequestAuthorizationStore());
            var recordAccess = new IdentityAccessRecordAccessResolver(
                authorization, new PostgresIdentityAccessResourceResolver());

            await using var transaction = await connection.BeginTransactionAsync();
            var denied = await recordAccess.ResolveAccountAsync(
                target, IdentityAccessResourceScope.Business, connection, transaction);

            Assert.Equal(IdentityAccessRecordAccessStatus.Denied, denied.Status);
            Assert.Null(denied.Resource);
            Assert.Equal("identity.accounts.read", denied.PermissionKey);

            // The Permission query locks only the current actor/session rows. Since
            // the denied result short-circuits before the source Resolver, the target
            // Account is not locked and remains independently updateable.
            await using var competing = await OpenAsync();
            await using var competingTransaction = await competing.BeginTransactionAsync();
            await using var lockCommand = new NpgsqlCommand(
                "SELECT account_id FROM identity.accounts WHERE account_id = @target FOR UPDATE NOWAIT;",
                competing, competingTransaction);
            lockCommand.Parameters.AddWithValue("target", target);
            Assert.Equal(target, await lockCommand.ExecuteScalarAsync());

            await competingTransaction.RollbackAsync();
            await transaction.RollbackAsync();
        }
        finally
        {
            CryptographicOperations.ZeroMemory(tokenDigest);
        }
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Account_resolver_enforces_self_selector_excludes_credential_material_and_holds_share_lock()
    {
        await using var connection = await OpenAsync();
        var actor = Guid.CreateVersion7();
        var target = Guid.CreateVersion7();
        // Commit fixture identities first so the competing connection can see the same rows.
        await using (var seedTx = await connection.BeginTransactionAsync())
        {
            await InsertAccount(connection, seedTx, actor, "actor");
            await InsertAccount(connection, seedTx, target, "target");
            await seedTx.CommitAsync();
        }
        await using var tx = await connection.BeginTransactionAsync();
        var resolver = new PostgresIdentityAccessResourceResolver();

        var self = await resolver.ResolveAccountAsync(actor, actor, IdentityAccessResourceScope.Self, connection, tx);
        var denied = await resolver.ResolveAccountAsync(actor, target, IdentityAccessResourceScope.Self, connection, tx);
        var business = await resolver.ResolveAccountAsync(actor, target, IdentityAccessResourceScope.Business, connection, tx);
        Assert.Equal(IdentityAccessResourceResolutionStatus.Resolved, self.Status);
        Assert.Equal(actor, self.Resource!.AccountId);
        Assert.Equal(IdentityAccessResourceResolutionStatus.Denied, denied.Status);
        Assert.Null(denied.Resource);
        Assert.Equal(IdentityAccessResourceResolutionStatus.Resolved, business.Status);
        Assert.Equal(target, business.Resource!.AccountId);
        var props = typeof(IdentityAccountResource).GetProperties().Select(x => x.Name).ToArray();
        Assert.DoesNotContain("PasswordHash", props);
        Assert.DoesNotContain("Email", props);
        Assert.DoesNotContain("PhoneE164", props);

        await using var competing = await OpenAsync();
        await using var competingTx = await competing.BeginTransactionAsync();
        await using var lockCmd = new NpgsqlCommand(
            "SELECT account_id FROM identity.accounts WHERE account_id = @id FOR UPDATE NOWAIT;",
            competing, competingTx);
        lockCmd.Parameters.AddWithValue("id", actor);
        var lockFailure = await Assert.ThrowsAsync<PostgresException>(() => lockCmd.ExecuteScalarAsync());
        Assert.Equal("55P03", lockFailure.SqlState);
        await competingTx.RollbackAsync();
        await tx.RollbackAsync();
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Session_resolver_denies_revoked_or_stale_session_and_preserves_password_change_restriction()
    {
        await using var connection = await OpenAsync();
        await using var tx = await connection.BeginTransactionAsync();
        var actor = Guid.CreateVersion7();
        var target = Guid.CreateVersion7();
        var sessionId = Guid.CreateVersion7();
        await InsertAccount(connection, tx, actor, "session-actor");
        await InsertAccount(connection, tx, target, "session-target", mustChange: true, version: 4);
        var now = DateTimeOffset.UtcNow;

        await using (var cmd = new NpgsqlCommand("""
            INSERT INTO identity.sessions
              (session_id, account_id, token_digest, created_at_utc, last_seen_at_utc,
               lease_expires_at_utc, credential_version_at_issue, client_instance_id)
            VALUES (@sid, @aid, @digest, @now, @now, @lease, 4, @client);
            """, connection, tx))
        {
            cmd.Parameters.AddWithValue("sid", sessionId);
            cmd.Parameters.AddWithValue("aid", target);
            cmd.Parameters.AddWithValue("digest", NpgsqlDbType.Bytea, RandomNumberGenerator.GetBytes(32));
            cmd.Parameters.AddWithValue("now", NpgsqlDbType.TimestampTz, now);
            cmd.Parameters.AddWithValue("lease", NpgsqlDbType.TimestampTz, now.AddMinutes(2));
            cmd.Parameters.AddWithValue("client", Guid.CreateVersion7());
            await cmd.ExecuteNonQueryAsync();
        }

        var resolver = new PostgresIdentityAccessResourceResolver();
        var selfDenied = await resolver.ResolveSessionAsync(actor, target, sessionId, IdentityAccessResourceScope.Self, connection, tx);
        var active = await resolver.ResolveSessionAsync(actor, target, sessionId, IdentityAccessResourceScope.Business, connection, tx);
        Assert.Equal(IdentityAccessResourceResolutionStatus.Denied, selfDenied.Status);
        Assert.Equal(IdentityAccessResourceResolutionStatus.Resolved, active.Status);
        Assert.True(active.Resource!.RestrictedForPasswordChange);

        await using (var bump = new NpgsqlCommand(
            "UPDATE identity.accounts SET credential_version = 5 WHERE account_id = @id;", connection, tx))
        {
            bump.Parameters.AddWithValue("id", target);
            await bump.ExecuteNonQueryAsync();
        }

        var stale = await resolver.ResolveSessionAsync(actor, target, sessionId, IdentityAccessResourceScope.Business, connection, tx);
        Assert.Equal(IdentityAccessResourceResolutionStatus.Denied, stale.Status);

        await using (var revoke = new NpgsqlCommand(
            "UPDATE identity.sessions SET revoked_at_utc = clock_timestamp(), revoke_reason = 'test' WHERE session_id = @sid;",
            connection, tx))
        {
            revoke.Parameters.AddWithValue("sid", sessionId);
            await revoke.ExecuteNonQueryAsync();
        }

        var revoked = await resolver.ResolveSessionAsync(actor, target, sessionId, IdentityAccessResourceScope.Business, connection, tx);
        Assert.Equal(IdentityAccessResourceResolutionStatus.Denied, revoked.Status);
        Assert.Null(revoked.Resource);
        await tx.RollbackAsync();
    }


    [Fact, Trait("Category", "Integration")]
    public async Task Session_resolver_enforces_inactivity_and_absolute_lifetime_even_with_a_live_lease()
    {
        await using var connection = await OpenAsync();
        await using var transaction = await connection.BeginTransactionAsync();
        var actor = Guid.CreateVersion7();
        var target = Guid.CreateVersion7();
        var sessionId = Guid.CreateVersion7();
        await InsertAccount(connection, transaction, actor, "session-policy-actor");
        await InsertAccount(connection, transaction, target, "session-policy-target", version: 3);
        var now = DateTimeOffset.UtcNow;

        await using (var command = new NpgsqlCommand("""
            INSERT INTO identity.sessions
              (session_id, account_id, token_digest, created_at_utc, last_seen_at_utc,
               lease_expires_at_utc, credential_version_at_issue, client_instance_id)
            VALUES (@sid, @aid, @digest, @created, @lastSeen, @lease, 3, @client);
            """, connection, transaction))
        {
            command.Parameters.AddWithValue("sid", sessionId);
            command.Parameters.AddWithValue("aid", target);
            command.Parameters.AddWithValue("digest", NpgsqlDbType.Bytea, RandomNumberGenerator.GetBytes(32));
            command.Parameters.AddWithValue("created", NpgsqlDbType.TimestampTz, now);
            command.Parameters.AddWithValue("lastSeen", NpgsqlDbType.TimestampTz, now);
            command.Parameters.AddWithValue("lease", NpgsqlDbType.TimestampTz, now.AddMinutes(2));
            command.Parameters.AddWithValue("client", Guid.CreateVersion7());
            await command.ExecuteNonQueryAsync();
        }

        var resolver = new PostgresIdentityAccessResourceResolver();
        var live = await resolver.ResolveSessionAsync(
            actor, target, sessionId, IdentityAccessResourceScope.Business, connection, transaction);
        Assert.Equal(IdentityAccessResourceResolutionStatus.Resolved, live.Status);

        await using (var idle = new NpgsqlCommand("""
            UPDATE identity.sessions SET last_seen_at_utc = clock_timestamp() - interval '16 minutes'
            WHERE session_id = @sid;
            """, connection, transaction))
        {
            idle.Parameters.AddWithValue("sid", sessionId);
            await idle.ExecuteNonQueryAsync();
        }
        var inactivityExpired = await resolver.ResolveSessionAsync(
            actor, target, sessionId, IdentityAccessResourceScope.Business, connection, transaction);
        Assert.Equal(IdentityAccessResourceResolutionStatus.Denied, inactivityExpired.Status);
        Assert.Null(inactivityExpired.Resource);

        await using (var absolute = new NpgsqlCommand("""
            UPDATE identity.sessions
            SET last_seen_at_utc = clock_timestamp(),
                created_at_utc = clock_timestamp() - interval '13 hours'
            WHERE session_id = @sid;
            """, connection, transaction))
        {
            absolute.Parameters.AddWithValue("sid", sessionId);
            await absolute.ExecuteNonQueryAsync();
        }
        var absoluteExpired = await resolver.ResolveSessionAsync(
            actor, target, sessionId, IdentityAccessResourceScope.Business, connection, transaction);
        Assert.Equal(IdentityAccessResourceResolutionStatus.Denied, absoluteExpired.Status);
        Assert.Null(absoluteExpired.Resource);

        await transaction.RollbackAsync();
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Recovery_resolver_returns_challenge_and_code_state_without_secret_digests()
    {
        await using var connection = await OpenAsync();
        await using var tx = await connection.BeginTransactionAsync();
        var account = Guid.CreateVersion7();
        var challengeId = Guid.CreateVersion7();
        var codeId = Guid.CreateVersion7();
        await InsertAccount(connection, tx, account, "recovery");
        var now = DateTimeOffset.UtcNow;

        await using (var challenge = new NpgsqlCommand(
            "INSERT INTO identity.recovery_challenges (challenge_id, account_id, challenge_digest, channel, created_at_utc, expires_at_utc) VALUES (@id, @account, @digest, 'email', @now, @expiry);",
            connection, tx))
        {
            challenge.Parameters.AddWithValue("id", challengeId);
            challenge.Parameters.AddWithValue("account", account);
            challenge.Parameters.AddWithValue("digest", NpgsqlDbType.Bytea, RandomNumberGenerator.GetBytes(32));
            challenge.Parameters.AddWithValue("now", NpgsqlDbType.TimestampTz, now);
            challenge.Parameters.AddWithValue("expiry", NpgsqlDbType.TimestampTz, now.AddMinutes(10));
            await challenge.ExecuteNonQueryAsync();
        }

        await using (var code = new NpgsqlCommand(
            "INSERT INTO identity.recovery_codes (recovery_code_id, account_id, code_digest, created_at_utc) VALUES (@id, @account, @digest, @now);",
            connection, tx))
        {
            code.Parameters.AddWithValue("id", codeId);
            code.Parameters.AddWithValue("account", account);
            code.Parameters.AddWithValue("digest", NpgsqlDbType.Bytea, RandomNumberGenerator.GetBytes(32));
            code.Parameters.AddWithValue("now", NpgsqlDbType.TimestampTz, now);
            await code.ExecuteNonQueryAsync();
        }

        var resolver = new PostgresIdentityAccessResourceResolver();
        var challengeResult = await resolver.ResolveRecoveryChallengeAsync(account, account, challengeId, IdentityAccessResourceScope.Self, connection, tx);
        var codeResult = await resolver.ResolveRecoveryCodeAsync(account, account, codeId, IdentityAccessResourceScope.Self, connection, tx);
        Assert.Equal(IdentityAccessResourceResolutionStatus.Resolved, challengeResult.Status);
        Assert.Equal("email", challengeResult.Resource!.Channel);
        Assert.False(challengeResult.Resource.IsExpired);
        Assert.Equal(IdentityAccessResourceResolutionStatus.Resolved, codeResult.Status);
        Assert.False(codeResult.Resource!.IsUsed);
        Assert.DoesNotContain(typeof(IdentityRecoveryChallengeResource).GetProperties(),
            x => x.Name.Contains("Digest", StringComparison.OrdinalIgnoreCase));
        Assert.DoesNotContain(typeof(IdentityRecoveryCodeResource).GetProperties(),
            x => x.Name.Contains("Digest", StringComparison.OrdinalIgnoreCase));
        await tx.RollbackAsync();
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Role_assignment_resolver_reads_exact_current_account_role_relationship()
    {
        await using var connection = await OpenAsync();
        await using var tx = await connection.BeginTransactionAsync();
        var actor = Guid.CreateVersion7();
        var target = Guid.CreateVersion7();
        var role = Guid.CreateVersion7();
        await InsertAccount(connection, tx, actor, "role-actor");
        await InsertAccount(connection, tx, target, "role-target");
        await InsertRole(connection, tx, role);

        await using (var cmd = new NpgsqlCommand(
            "INSERT INTO identity.account_roles (account_id, role_id, assignment_reason, assigned_at_utc) VALUES (@account, @role, 'test', now());",
            connection, tx))
        {
            cmd.Parameters.AddWithValue("account", target);
            cmd.Parameters.AddWithValue("role", role);
            await cmd.ExecuteNonQueryAsync();
        }

        var resolver = new PostgresIdentityAccessResourceResolver();
        var found = await resolver.ResolveRoleAssignmentAsync(actor, target, role, connection, tx);
        var absent = await resolver.ResolveRoleAssignmentAsync(actor, target, Guid.CreateVersion7(), connection, tx);
        Assert.Equal(IdentityAccessResourceResolutionStatus.Resolved, found.Status);
        Assert.Equal(role, found.Resource!.RoleId);
        Assert.Equal(IdentityAccessResourceResolutionStatus.Denied, absent.Status);
        await tx.RollbackAsync();
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Permission_policy_resolver_requires_a_known_key_and_resolves_exact_grant_pair()
    {
        await using var connection = await OpenAsync();
        await using var tx = await connection.BeginTransactionAsync();
        var actor = Guid.CreateVersion7();
        var role = Guid.CreateVersion7();
        var permission = Guid.CreateVersion7();
        await InsertAccount(connection, tx, actor, "permission-actor");
        await InsertRole(connection, tx, role);

        await using (var addPermission = new NpgsqlCommand(
            "INSERT INTO identity.permissions (permission_id, permission_key, display_name, risk_level, is_active) VALUES (@id, 'identity.accounts.read', 'Read identity accounts', 'standard', true);",
            connection, tx))
        {
            addPermission.Parameters.AddWithValue("id", permission);
            await addPermission.ExecuteNonQueryAsync();
        }
        await using (var addLink = new NpgsqlCommand(
            "INSERT INTO identity.role_permissions (role_id, permission_id) VALUES (@role, @permission);",
            connection, tx))
        {
            addLink.Parameters.AddWithValue("role", role);
            addLink.Parameters.AddWithValue("permission", permission);
            await addLink.ExecuteNonQueryAsync();
        }

        var resolver = new PostgresIdentityAccessResourceResolver();
        var found = await resolver.ResolvePermissionPolicyAsync(actor, role, "identity.accounts.read", connection, tx);
        var unknown = await resolver.ResolvePermissionPolicyAsync(actor, role, "identity.unknown.read", connection, tx);
        Assert.Equal(IdentityAccessResourceResolutionStatus.Resolved, found.Status);
        Assert.True(found.Resource!.IsActive);
        Assert.Equal(IdentityAccessResourceResolutionStatus.Denied, unknown.Status);
        await tx.RollbackAsync();
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Session_policy_resolver_reads_the_singleton_policy_without_asserting_owner_authority()
    {
        await using var connection = await OpenAsync();
        await using var tx = await connection.BeginTransactionAsync();
        var actor = Guid.CreateVersion7();
        await InsertAccount(connection, tx, actor, "session-policy-actor");
        await using (var seed = new NpgsqlCommand("""
            INSERT INTO identity.system_settings
                (settings_id, max_active_users, heartbeat_interval_seconds, session_lease_seconds, updated_at_utc)
            VALUES (1, 5, 30, 180, now())
            ON CONFLICT (settings_id) DO UPDATE SET updated_at_utc = EXCLUDED.updated_at_utc;
            """, connection, tx))
            await seed.ExecuteNonQueryAsync();

        var result = await new PostgresIdentityAccessResourceResolver().ResolveSessionPolicyAsync(actor, connection, tx);
        Assert.Equal(IdentityAccessResourceResolutionStatus.Resolved, result.Status);
        Assert.Equal(5, result.Resource!.MaxActiveUsers);
        Assert.Equal(30, result.Resource.HeartbeatIntervalSeconds);
        Assert.Equal(180, result.Resource.SessionLeaseSeconds);
        await tx.RollbackAsync();
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Resolver_rejects_mismatched_caller_transaction_without_fallback()
    {
        await using var connection = await OpenAsync();
        await using var other = await OpenAsync();
        await using var tx = await connection.BeginTransactionAsync();
        await using var otherTx = await other.BeginTransactionAsync();
        var result = await new PostgresIdentityAccessResourceResolver().ResolveSessionPolicyAsync(Guid.CreateVersion7(), other, tx);
        Assert.Equal(IdentityAccessResourceResolutionStatus.Unavailable, result.Status);
        Assert.Null(result.Resource);
        await tx.RollbackAsync();
        await otherTx.RollbackAsync();
    }

    private sealed class FakeValidatedPrincipalAccessor(
        Guid accountId,
        Guid sessionId,
        long credentialVersion) : IValidatedRequestPrincipalAccessor
    {
        public Guid AccountId => accountId;
        public Guid SessionId => sessionId;
        public long CredentialVersion => credentialVersion;
        public DateTimeOffset AuthenticatedAtUtc { get; } = DateTimeOffset.UtcNow;
    }

    private sealed class FakeAuthorizationContract(
        CurrentPrincipalDecision principal,
        PermissionDecisionStatus permissionStatus,
        ProductOwnerAuthorityStatus ownerStatus = ProductOwnerAuthorityStatus.NotOwner,
        Guid? ownerAccountId = null,
        Guid? ownerSessionId = null) : IIdentityAccessAuthorizationContract
    {
        public int PermissionChecks { get; private set; }
        public string? LastPermissionKey { get; private set; }
        public DbConnection? LastConnection { get; private set; }
        public DbTransaction? LastTransaction { get; private set; }

        public Task<CurrentPrincipalDecision> ResolveCurrentPrincipalAsync(CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            return Task.FromResult(principal);
        }

        public Task<PermissionDecision> EvaluateCurrentPermissionAsync(
            string permissionKey, CancellationToken cancellationToken) =>
            throw new NotSupportedException("RecordAccess must use the caller-transaction authorization method.");

        public Task<PermissionDecision> EvaluateCurrentPermissionInTransactionAsync(
            string permissionKey,
            DbConnection connection,
            DbTransaction transaction,
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            PermissionChecks++;
            LastPermissionKey = permissionKey;
            LastConnection = connection;
            LastTransaction = transaction;
            return Task.FromResult(new PermissionDecision(
                permissionStatus,
                permissionKey,
                principal.AccountId,
                principal.SessionId,
                principal.PrincipalVersion,
                ModuleContractVersion.Current,
                permissionStatus == PermissionDecisionStatus.Allowed ? "test-permission-allowed" : "test-permission-denied"));
        }

        public Task<ProductOwnerAuthorityDecision> ResolveCurrentProductOwnerAuthorityAsync(
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            return Task.FromResult(new ProductOwnerAuthorityDecision(
                ownerStatus,
                ownerStatus == ProductOwnerAuthorityStatus.BoundOwner ? ownerAccountId ?? principal.AccountId : null,
                ownerStatus == ProductOwnerAuthorityStatus.BoundOwner ? ownerSessionId ?? principal.SessionId : null,
                ownerStatus == ProductOwnerAuthorityStatus.BoundOwner ? 1 : null,
                ModuleContractVersion.Current,
                ownerStatus == ProductOwnerAuthorityStatus.BoundOwner ? "test-owner-bound" : "test-owner-unavailable"));
        }
    }

    private static async Task<NpgsqlConnection> OpenAsync()
    {
        var cs = Environment.GetEnvironmentVariable("IdentityAccessTestConnectionString");
        Assert.False(string.IsNullOrWhiteSpace(cs), "IdentityAccess Resolver tests require the dedicated disposable PostgreSQL database.");
        var builder = new NpgsqlConnectionStringBuilder(cs);
        Assert.Contains(builder.Host, new[] { "127.0.0.1", "localhost", "::1" });
        Assert.Matches("^mdgsm_identityaccess_disposable_[0-9]+_[0-9]+$", builder.Database);
        await using (var guard = new NpgsqlConnection(cs))
        {
            await guard.OpenAsync();
            await using var marker = new NpgsqlCommand(
                "SELECT shobj_description(oid, 'pg_database') FROM pg_database WHERE datname=current_database();", guard);
            Assert.StartsWith("MDGSM_DISPOSABLE_TEST_DB; IdentityAccess integration test only", (string?)await marker.ExecuteScalarAsync());
        }

        var services = new ServiceCollection();
        var config = new ConfigurationBuilder().AddInMemoryCollection(new Dictionary<string, string?>
        {
            ["ConnectionStrings:MDGsmDatabase"] = cs
        }).Build();
        services.AddMdGsmPersistence(config);
        await using (var provider = services.BuildServiceProvider())
        await using (var scope = provider.CreateAsyncScope())
            await scope.ServiceProvider.GetRequiredService<MdGsmDbContext>().Database.EnsureCreatedAsync();

        var connection = new NpgsqlConnection(cs);
        await connection.OpenAsync();
        return connection;
    }

    private static async Task InsertAccount(
        NpgsqlConnection connection, NpgsqlTransaction transaction, Guid accountId, string prefix,
        bool isEnabled = true, bool mustChange = false, long version = 1)
    {
        var suffix = accountId.ToString("N");
        await using var cmd = new NpgsqlCommand("""
            INSERT INTO identity.accounts
              (account_id, login_name, login_name_normalized, password_hash, password_hash_version,
               is_enabled, is_bootstrap_account, must_change_password, credential_version, failed_attempt_count, created_at_utc, updated_at_utc)
            VALUES (@id, @login, @normalized, 'test-only-not-a-real-hash', 1, @enabled, false, @must, @version, 0, now(), now());
            """, connection, transaction);
        cmd.Parameters.AddWithValue("id", accountId);
        cmd.Parameters.AddWithValue("login", prefix + "-" + suffix);
        cmd.Parameters.AddWithValue("normalized", (prefix + "-" + suffix).ToUpperInvariant());
        cmd.Parameters.AddWithValue("enabled", isEnabled);
        cmd.Parameters.AddWithValue("must", mustChange);
        cmd.Parameters.AddWithValue("version", version);
        await cmd.ExecuteNonQueryAsync();
    }

    private static async Task InsertRole(NpgsqlConnection connection, NpgsqlTransaction transaction, Guid roleId)
    {
        await using var cmd = new NpgsqlCommand("""
            INSERT INTO identity.roles
              (role_id, role_key, display_name, is_system_role, is_assignable, created_at_utc, updated_at_utc)
            VALUES (@id, @key, 'Resolver test role', false, true, now(), now());
            """, connection, transaction);
        cmd.Parameters.AddWithValue("id", roleId);
        cmd.Parameters.AddWithValue("key", "resolver-test-" + roleId.ToString("N"));
        await cmd.ExecuteNonQueryAsync();
    }
}
