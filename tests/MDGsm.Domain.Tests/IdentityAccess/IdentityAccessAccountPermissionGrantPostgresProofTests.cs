using MDGsm.IdentityAccess.Application;
using MDGsm.IdentityAccess.Domain;
using MDGsm.IdentityAccess.Contracts;
using MDGsm.Infrastructure.IdentityAccess;
using MDGsm.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;
using Npgsql;
using NpgsqlTypes;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

[Collection("IdentityAccessPostgres")]
public sealed class IdentityAccessAccountPermissionGrantPostgresProofTests
{
    [Fact]
    [Trait("Category", "Integration")]
    public async Task Per_account_global_overrides_are_applied_to_live_sessions_and_scoped_selectors_do_not_become_global()
    {
        var connectionString = await OpenMarkedDisposableDatabaseAsync();
        var accountId = Guid.CreateVersion7();
        var sessionId = Guid.CreateVersion7();
        var clientInstanceId = Guid.CreateVersion7();
        var tokenDigest = System.Security.Cryptography.SHA256.HashData(Guid.NewGuid().ToByteArray());

        try
        {
            await ExecuteAsync(connectionString, """
                INSERT INTO identity.accounts
                    (account_id, login_name, login_name_normalized, password_hash, password_hash_version,
                     must_change_password, is_enabled, is_bootstrap_account, credential_version,
                     failed_attempt_count, display_name, created_at_utc, updated_at_utc)
                VALUES
                    (@account, @login, @normalized, 'test-only-hash', 1,
                     false, true, false, 1, 0, 'Permission grant proof',
                     clock_timestamp(), clock_timestamp());

                INSERT INTO identity.account_roles(account_id, role_id, assigned_at_utc, assignment_reason)
                SELECT @account, role_id, clock_timestamp(), 'disposable permission grant proof'
                  FROM identity.roles
                 WHERE role_key = 'viewer';

                INSERT INTO identity.sessions
                    (session_id, account_id, token_digest, created_at_utc, last_seen_at_utc,
                     lease_expires_at_utc, credential_version_at_issue, client_instance_id)
                VALUES
                    (@session, @account, @digest, clock_timestamp(), clock_timestamp(),
                     clock_timestamp() + interval '10 minutes', 1, @client);
                """,
                ("account", accountId),
                ("login", "grantproof" + accountId.ToString("N")[..12]),
                ("normalized", ("grantproof" + accountId.ToString("N")[..12]).ToUpperInvariant()),
                ("session", sessionId),
                ("digest", tokenDigest),
                ("client", clientInstanceId));

            var options = new DbContextOptionsBuilder<MdGsmDbContext>()
                .UseNpgsql(connectionString)
                .Options;
            await using var db = new MdGsmDbContext(options);
            var store = new PostgresIdentityAccessStores(db);
            var account = AccountId.From(accountId);

            // The API permission context and Desktop navigation use exactly this
            // live-session effective list; explicit overrides must change it immediately.
            var effectivePermissions = await ReadEffectivePermissionsAsync(
                connectionString, accountId, sessionId, 1);
            Assert.Contains("dashboard.read", effectivePermissions);
            Assert.Contains("reports.read", effectivePermissions);
            Assert.DoesNotContain("finance.voucher.post", effectivePermissions);

            // The seeded Viewer role grants report read and denies finance posting.
            Assert.True(await store.HasPermissionAsync(account, "reports.read", default));
            Assert.True(await store.HasPermissionForLiveSessionAsync(
                account, sessionId, 1, "reports.read", default));

            await using (var transactionConnection = new NpgsqlConnection(connectionString))
            {
                await transactionConnection.OpenAsync();
                await using var transaction = await transactionConnection.BeginTransactionAsync();
                var authorization = new IdentityAccessAuthorizationContractAdapter(
                    new TestPrincipalAccessor(accountId, sessionId, 1), store);
                var decision = await authorization.EvaluateCurrentPermissionInTransactionAsync(
                    "reports.read", transactionConnection, transaction, default);
                Assert.True(decision.IsAllowed);
                await transaction.RollbackAsync();
            }
            Assert.False(await store.HasPermissionAsync(account, "finance.voucher.post", default));
            Assert.False(await store.HasPermissionForLiveSessionAsync(
                account, sessionId, 1, "finance.voucher.post", default));

            // A global explicit deny overrides an inherited role allow.
            await InsertGrantAsync(connectionString, accountId, accountId,
                "reports.read", "deny", "global", null);
            Assert.False(await store.HasPermissionAsync(account, "reports.read", default));
            Assert.False(await store.HasPermissionForLiveSessionAsync(
                account, sessionId, 1, "reports.read", default));
            effectivePermissions = await ReadEffectivePermissionsAsync(
                connectionString, accountId, sessionId, 1);
            Assert.DoesNotContain("reports.read", effectivePermissions);
            await using (var transactionConnection = new NpgsqlConnection(connectionString))
            {
                await transactionConnection.OpenAsync();
                await using var transaction = await transactionConnection.BeginTransactionAsync();
                var authorization = new IdentityAccessAuthorizationContractAdapter(
                    new TestPrincipalAccessor(accountId, sessionId, 1), store);
                var decision = await authorization.EvaluateCurrentPermissionInTransactionAsync(
                    "reports.read", transactionConnection, transaction, default);
                Assert.False(decision.IsAllowed);
                await transaction.RollbackAsync();
            }

            // A global explicit allow adds a permission absent from the Viewer role.
            await InsertGrantAsync(connectionString, accountId, accountId,
                "finance.voucher.post", "allow", "global", null);
            Assert.True(await store.HasPermissionAsync(account, "finance.voucher.post", default));
            Assert.True(await store.HasPermissionForLiveSessionAsync(
                account, sessionId, 1, "finance.voucher.post", default));
            effectivePermissions = await ReadEffectivePermissionsAsync(
                connectionString, accountId, sessionId, 1);
            Assert.Contains("finance.voucher.post", effectivePermissions);

            // Branch-scoped grant metadata is deliberately not treated as a global
            // permission result. Organization must resolve the branch and assignment
            // before a source module may use such a selector for row access.
            await InsertGrantAsync(connectionString, accountId, accountId,
                "repairs.create", "allow", "branch", Guid.CreateVersion7());
            Assert.False(await store.HasPermissionAsync(account, "repairs.create", default));
            Assert.False(await store.HasPermissionForLiveSessionAsync(
                account, sessionId, 1, "repairs.create", default));
            var selectedBranch = await ReadLatestScopeIdAsync(connectionString, accountId, "repairs.create");
            Assert.True(await store.HasPermissionForLiveSessionInScopeAsync(
                account, sessionId, 1, "repairs.create", "branch", selectedBranch, default));
            Assert.False(await store.HasPermissionForLiveSessionInScopeAsync(
                account, sessionId, 1, "repairs.create", "branch", Guid.CreateVersion7(), default));
            Assert.False(await store.HasPermissionForLiveSessionInScopeAsync(
                account, sessionId, 1, "repairs.create", "warehouse", selectedBranch, default));

            // Bootstrap-only authority remains an unconditional hard deny even if
            // a malformed historical grant row is inserted directly in the fixture.
            await ExecuteAsync(connectionString, """
                INSERT INTO identity.account_permission_grants
                    (account_permission_grant_id, account_id, permission_id, effect, scope_kind,
                     scope_id, granted_by_account_id, granted_at_utc, grant_reason)
                SELECT uuidv7(), @account, permission_id, 'allow', 'global', NULL,
                       @account, clock_timestamp(), 'bootstrap hard-deny negative proof'
                  FROM identity.permissions
                 WHERE permission_key = 'organization.bootstrap.assign_initial_owner_resources';
                """, ("account", accountId));
            Assert.False(await store.HasPermissionAsync(
                account, PermissionCatalog.BootstrapInitialOwnerResourceAssignments, default));
            Assert.False(await store.HasPermissionForLiveSessionAsync(
                account, sessionId, 1, PermissionCatalog.BootstrapInitialOwnerResourceAssignments, default));

            // Revocation and credential-version changes invalidate the existing
            // session immediately, not merely after the technical lease expires.
            await ExecuteAsync(connectionString,
                "UPDATE identity.sessions SET revoked_at_utc=clock_timestamp(), revoke_reason='proof' WHERE session_id=@session;",
                ("session", sessionId));
            Assert.False(await store.HasPermissionForLiveSessionAsync(
                account, sessionId, 1, "finance.voucher.post", default));
            Assert.Empty(await ReadEffectivePermissionsAsync(
                connectionString, accountId, sessionId, 1));
        }
        finally
        {
            await ExecuteAsync(connectionString,
                "DELETE FROM identity.account_permission_grants WHERE account_id=@account;",
                ("account", accountId));
            await ExecuteAsync(connectionString,
                "DELETE FROM identity.sessions WHERE session_id=@session;",
                ("session", sessionId));
            await ExecuteAsync(connectionString,
                "DELETE FROM identity.account_roles WHERE account_id=@account;",
                ("account", accountId));
            await ExecuteAsync(connectionString,
                "DELETE FROM identity.accounts WHERE account_id=@account;",
                ("account", accountId));
        }
    }

    private static async Task<HashSet<string>> ReadEffectivePermissionsAsync(
        string connectionString, Guid accountId, Guid sessionId, long credentialVersion)
    {
        await using var connection = new NpgsqlConnection(connectionString);
        await connection.OpenAsync();
        await using var command = new NpgsqlCommand(
            "SELECT permission_key FROM identity.list_live_account_permissions(@account, @session, @version);",
            connection);
        command.Parameters.AddWithValue("account", accountId);
        command.Parameters.AddWithValue("session", sessionId);
        command.Parameters.AddWithValue("version", credentialVersion);
        await using var reader = await command.ExecuteReaderAsync();
        var values = new HashSet<string>(StringComparer.Ordinal);
        while (await reader.ReadAsync())
            values.Add(reader.GetString(0));
        return values;
    }

    private static async Task InsertGrantAsync(
        string connectionString,
        Guid accountId,
        Guid grantedByAccountId,
        string permissionKey,
        string effect,
        string scopeKind,
        Guid? scopeId)
    {
        await ExecuteAsync(connectionString, """
            INSERT INTO identity.account_permission_grants
                (account_permission_grant_id, account_id, permission_id, effect, scope_kind, scope_id,
                 granted_by_account_id, granted_at_utc, grant_reason)
            SELECT uuidv7(), @account, permission_id, @effect, @scope_kind, @scope_id,
                   @granted_by, clock_timestamp(), 'disposable per-account permission proof'
              FROM identity.permissions
             WHERE permission_key = @permission_key
               AND is_active;
            """,
            ("account", accountId),
            ("effect", effect),
            ("scope_kind", scopeKind),
            ("scope_id", new NpgsqlParameter("scope_id", NpgsqlDbType.Uuid)
            {
                Value = scopeId is null ? DBNull.Value : scopeId.Value
            }),
            ("granted_by", grantedByAccountId),
            ("permission_key", permissionKey));
    }

    private static async Task<Guid> ReadLatestScopeIdAsync(string connectionString, Guid accountId, string permissionKey)
    {
        await using var connection = new NpgsqlConnection(connectionString);
        await connection.OpenAsync();
        await using var command = new NpgsqlCommand("""
            SELECT scope_id
              FROM identity.account_permission_grants grant_row
              JOIN identity.permissions permission ON permission.permission_id = grant_row.permission_id
             WHERE grant_row.account_id = @account
               AND permission.permission_key = @permission
               AND grant_row.scope_kind = 'branch'
               AND grant_row.revoked_at_utc IS NULL;
            """, connection);
        command.Parameters.AddWithValue("account", accountId);
        command.Parameters.AddWithValue("permission", permissionKey);
        return (Guid)(await command.ExecuteScalarAsync())!;
    }

    private sealed class TestPrincipalAccessor(Guid accountId, Guid sessionId, long credentialVersion)
        : IValidatedRequestPrincipalAccessor
    {
        public Guid AccountId => accountId;
        public Guid SessionId => sessionId;
        public long CredentialVersion => credentialVersion;
        public DateTimeOffset AuthenticatedAtUtc => DateTimeOffset.UtcNow;
    }

    private static async Task<string> OpenMarkedDisposableDatabaseAsync()
    {
        var connectionString = Environment.GetEnvironmentVariable("IdentityAccessTestConnectionString");
        Assert.False(string.IsNullOrWhiteSpace(connectionString),
            "IdentityAccess permission integration proof requires the isolated migration-backed PostgreSQL database.");

        var builder = new NpgsqlConnectionStringBuilder(connectionString);
        Assert.Contains(builder.Host, new[] { "127.0.0.1", "localhost", "::1" });
        Assert.Matches("^mdgsm_identityaccess_disposable_[0-9]+_[0-9]+$", builder.Database);
        await using var connection = new NpgsqlConnection(connectionString);
        await connection.OpenAsync();
        await using var marker = new NpgsqlCommand(
            "SELECT shobj_description(oid, 'pg_database') FROM pg_database WHERE datname=current_database();",
            connection);
        Assert.StartsWith("MDGSM_DISPOSABLE_TEST_DB; IdentityAccess integration test only",
            (string?)await marker.ExecuteScalarAsync());
        await using var migration = new NpgsqlCommand(
            "SELECT count(*) FROM mdgsm_migration_history WHERE migration_version=33 AND migration_name='0033_identityaccess_account_permission_grants';",
            connection);
        Assert.Equal(1L, (long)(await migration.ExecuteScalarAsync())!);
        return connectionString!;
    }

    private static async Task ExecuteAsync(
        string connectionString,
        string sql,
        params (string Name, object Value)[] parameters)
    {
        await using var connection = new NpgsqlConnection(connectionString);
        await connection.OpenAsync();
        await using var command = new NpgsqlCommand(sql, connection);
        foreach (var (name, value) in parameters)
        {
            if (value is NpgsqlParameter typedParameter)
                command.Parameters.Add(typedParameter);
            else
                command.Parameters.AddWithValue(name, value);
        }
        await command.ExecuteNonQueryAsync();
    }
}
