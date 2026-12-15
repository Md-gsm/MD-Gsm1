using System;
using System.Threading.Tasks;
using MDGsm.Infrastructure.IdentityAccess;
using MDGsm.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;
using Npgsql;
using Xunit;

namespace MDGsm.Domain.Tests.Security;

/// <summary>
/// Integration proof for the IdentityAccess request authorization query.
/// It verifies that an exact permission grant is allowed only while the same
/// session, account and credential version remain live in PostgreSQL.
/// </summary>
[Collection("IdentityAccessPostgres")]
public sealed class IdentityAccessLiveSessionPermissionPostgresProofTests
{
    [Fact]
    [Trait("Category", "Integration")]
    public async Task Permission_requires_live_session_enabled_account_matching_credential_version_and_active_grant()
    {
        var cs = await OpenMarkedDisposableDatabaseAsync();
        var accountId = Guid.NewGuid();
        var roleId = Guid.NewGuid();
        var permissionId = Guid.Empty;
        var bootstrapPermissionId = Guid.Empty;
        var ownerOnlyPermissionId = Guid.Empty;
        var createdPermission = false;
        var createdOwnerOnlyPermission = false;
        var existingPermissionWasActive = true;
        var existingOwnerOnlyPermissionWasActive = true;
        var sessionId = Guid.NewGuid();
        var clientInstanceId = Guid.NewGuid();
        var installationId = Guid.NewGuid();
        var setupOperationId = Guid.NewGuid();
        var tokenDigest = System.Security.Cryptography.SHA256.HashData(Guid.NewGuid().ToByteArray());
        var suffix = Guid.NewGuid().ToString("N");
        var loginName = "o20session" + suffix;
        var loginNormalized = loginName.ToUpperInvariant();
        var roleKey = "o20-session-" + suffix;
        var permissionKey = "persons.read";

        try
        {
            await ExecuteAsync(cs, """
                INSERT INTO identity.accounts
                    (account_id,login_name,login_name_normalized,password_hash,password_hash_version,
                     must_change_password,is_enabled,is_bootstrap_account,credential_version,failed_attempt_count,
                     created_at_utc,updated_at_utc)
                VALUES (@account,@login,@normalized,'test-only-hash',1,false,true,false,2,0,clock_timestamp(),clock_timestamp());
                """,
                ("account", accountId), ("login", loginName), ("normalized", loginNormalized));

            await ExecuteAsync(cs, """
                INSERT INTO identity.product_owner_bindings
                    (installation_id, account_id, setup_operation_id)
                VALUES (@installation, @account, @operation);
                """,
                ("installation", installationId), ("account", accountId), ("operation", setupOperationId));

            await ExecuteAsync(cs, """
                INSERT INTO identity.roles
                    (role_id,role_key,display_name,is_system_role,is_assignable,created_at_utc,updated_at_utc)
                VALUES (@role,@role_key,'O20 session authorization proof',false,true,clock_timestamp(),clock_timestamp());
                """,
                ("role", roleId), ("role_key", roleKey));

            await using (var permissionConnection = new NpgsqlConnection(cs))
            {
                await permissionConnection.OpenAsync();
                await using var permissionLookup = new NpgsqlCommand(
                    "SELECT permission_id,is_active FROM identity.permissions WHERE permission_key=@key;",
                    permissionConnection);
                permissionLookup.Parameters.AddWithValue("key", permissionKey);
                await using var permissionReader = await permissionLookup.ExecuteReaderAsync();
                if (await permissionReader.ReadAsync())
                {
                    permissionId = permissionReader.GetGuid(0);
                    existingPermissionWasActive = permissionReader.GetBoolean(1);
                    await permissionReader.CloseAsync();
                    await ExecuteAsync(cs,
                        "UPDATE identity.permissions SET is_active=true WHERE permission_id=@id;",
                        ("id", permissionId));
                }
                else
                {
                    permissionId = Guid.NewGuid();
                    createdPermission = true;
                    await permissionReader.CloseAsync();
                    await ExecuteAsync(cs, """
                        INSERT INTO identity.permissions(permission_id,permission_key,display_name,risk_level,is_active)
                        VALUES (@permission,@permission_key,'O20 session proof permission','standard',true);
                        """,
                        ("permission", permissionId), ("permission_key", permissionKey));
                }
            }

            await using (var ownerPermissionConnection = new NpgsqlConnection(cs))
            {
                await ownerPermissionConnection.OpenAsync();
                await using var ownerPermissionLookup = new NpgsqlCommand(
                    "SELECT permission_id,is_active FROM identity.permissions WHERE permission_key=@key;",
                    ownerPermissionConnection);
                ownerPermissionLookup.Parameters.AddWithValue("key", "reports.read");
                await using var ownerPermissionReader = await ownerPermissionLookup.ExecuteReaderAsync();
                if (await ownerPermissionReader.ReadAsync())
                {
                    ownerOnlyPermissionId = ownerPermissionReader.GetGuid(0);
                    existingOwnerOnlyPermissionWasActive = ownerPermissionReader.GetBoolean(1);
                    await ownerPermissionReader.CloseAsync();
                    await ExecuteAsync(cs,
                        "UPDATE identity.permissions SET is_active=true WHERE permission_id=@id;",
                        ("id", ownerOnlyPermissionId));
                }
                else
                {
                    ownerOnlyPermissionId = Guid.NewGuid();
                    createdOwnerOnlyPermission = true;
                    await ownerPermissionReader.CloseAsync();
                    await ExecuteAsync(cs, """
                        INSERT INTO identity.permissions(permission_id,permission_key,display_name,risk_level,is_active)
                        VALUES (@permission,'reports.read','Owner-only permission proof','standard',true);
                        """,
                        ("permission", ownerOnlyPermissionId));
                }
            }

            await ExecuteAsync(cs, """
                INSERT INTO identity.account_roles(account_id,role_id,assigned_at_utc,assignment_reason)
                VALUES (@account,@role,clock_timestamp(),'disposable integration test');
                """,
                ("account", accountId), ("role", roleId));
            await ExecuteAsync(cs, """
                INSERT INTO identity.role_permissions(role_id,permission_id)
                VALUES (@role,@permission);
                """,
                ("role", roleId), ("permission", permissionId));

            await ExecuteAsync(cs, """
                INSERT INTO identity.sessions
                    (session_id,account_id,token_digest,created_at_utc,last_seen_at_utc,lease_expires_at_utc,
                     credential_version_at_issue,client_instance_id)
                VALUES
                    (@session,@account,@digest,clock_timestamp(),clock_timestamp(),
                     clock_timestamp()+interval '5 minutes',2,@client);
                """,
                ("session", sessionId), ("account", accountId), ("digest", tokenDigest), ("client", clientInstanceId));

            var options = new DbContextOptionsBuilder<MdGsmDbContext>()
                .UseNpgsql(cs)
                .Options;
            await using var db = new MdGsmDbContext(options);
            var store = new PostgresIdentityAccessStores(db);
            var account = MDGsm.IdentityAccess.Domain.AccountId.From(accountId);

            Assert.True(await store.HasPermissionForLiveSessionAsync(
                account, sessionId, 2, permissionKey, default));

            // The immutable Owner binding grants every known ordinary permission even
            // when no corresponding role/grant row exists. It still requires a live session.
            const string ownerOnlyPermissionKey = "reports.read";
            Assert.True(await store.HasPermissionAsync(account, ownerOnlyPermissionKey, default));
            Assert.True(await store.HasPermissionForLiveSessionAsync(
                account, sessionId, 2, ownerOnlyPermissionKey, default));

            await ExecuteAsync(cs,
                "UPDATE identity.permissions SET is_active=false WHERE permission_id=@id;",
                ("id", ownerOnlyPermissionId));
            Assert.False(await store.HasPermissionAsync(account, ownerOnlyPermissionKey, default));
            // The product Owner binding is immutable and grants every known,
            // active ordinary permission independently of employee role grants.
            // Disabling the unrelated persons.read catalog key must not remove
            // the Owner's still-active reports.read authority.
            Assert.True(await store.HasPermissionForLiveSessionAsync(
                account, sessionId, 2, ownerOnlyPermissionKey, default));
            Assert.True(await store.HasPermissionAsync(account, ownerOnlyPermissionKey, default));
            await ExecuteAsync(cs,
                "UPDATE identity.permissions SET is_active=true WHERE permission_id=@id;",
                ("id", ownerOnlyPermissionId));

            // Even a manually inserted stale/malicious role grant cannot authorize
            // a BOOTSTRAP_ONLY key through either normal persistence-backed lookup.
            bootstrapPermissionId = Guid.NewGuid();
            var bootstrapOnlyKey = MDGsm.IdentityAccess.Domain.PermissionCatalog.BootstrapInitialOwnerResourceAssignments;
            await ExecuteAsync(cs, """
                INSERT INTO identity.permissions(permission_id,permission_key,display_name,risk_level,is_active)
                VALUES (@permission,@permission_key,'Bootstrap-only hard-deny proof','standard',true);
                """,
                ("permission", bootstrapPermissionId), ("permission_key", bootstrapOnlyKey));
            await ExecuteAsync(cs, """
                INSERT INTO identity.role_permissions(role_id,permission_id)
                VALUES (@role,@permission);
                """,
                ("role", roleId), ("permission", bootstrapPermissionId));

            Assert.False(await store.HasPermissionAsync(account, bootstrapOnlyKey, default));
            Assert.False(await store.HasPermissionForLiveSessionAsync(
                account, sessionId, 2, bootstrapOnlyKey, default));

            await ExecuteAsync(cs,
                "UPDATE identity.sessions SET last_seen_at_utc=clock_timestamp()-interval '16 minutes' WHERE session_id=@session;",
                ("session", sessionId));
            Assert.False(await store.HasPermissionForLiveSessionAsync(
                account, sessionId, 2, permissionKey, default));

            await ExecuteAsync(cs,
                "UPDATE identity.sessions SET last_seen_at_utc=clock_timestamp(),created_at_utc=clock_timestamp()-interval '13 hours' WHERE session_id=@session;",
                ("session", sessionId));
            Assert.False(await store.HasPermissionForLiveSessionAsync(
                account, sessionId, 2, permissionKey, default));

            await ExecuteAsync(cs,
                "UPDATE identity.sessions SET created_at_utc=clock_timestamp(),last_seen_at_utc=clock_timestamp() WHERE session_id=@session;",
                ("session", sessionId));
            Assert.True(await store.HasPermissionForLiveSessionAsync(
                account, sessionId, 2, permissionKey, default));

            await ExecuteAsync(cs,
                "UPDATE identity.sessions SET revoked_at_utc=clock_timestamp(),revoke_reason='proof' WHERE session_id=@session;",
                ("session", sessionId));
            Assert.False(await store.HasPermissionForLiveSessionAsync(
                account, sessionId, 2, permissionKey, default));
            Assert.False(await store.HasPermissionForLiveSessionAsync(
                account, sessionId, 2, ownerOnlyPermissionKey, default));

            await ExecuteAsync(cs,
                "UPDATE identity.sessions SET revoked_at_utc=NULL,revoke_reason=NULL,lease_expires_at_utc=clock_timestamp()-interval '1 second' WHERE session_id=@session;",
                ("session", sessionId));
            Assert.False(await store.HasPermissionForLiveSessionAsync(
                account, sessionId, 2, permissionKey, default));

            await ExecuteAsync(cs,
                "UPDATE identity.sessions SET lease_expires_at_utc=clock_timestamp()+interval '5 minutes' WHERE session_id=@session;",
                ("session", sessionId));
            await ExecuteAsync(cs,
                "UPDATE identity.accounts SET credential_version=3 WHERE account_id=@account;",
                ("account", accountId));
            Assert.False(await store.HasPermissionForLiveSessionAsync(
                account, sessionId, 2, permissionKey, default));

            await ExecuteAsync(cs,
                "UPDATE identity.accounts SET credential_version=2,is_enabled=false WHERE account_id=@account;",
                ("account", accountId));
            Assert.False(await store.HasPermissionForLiveSessionAsync(
                account, sessionId, 2, permissionKey, default));

            await ExecuteAsync(cs,
                "UPDATE identity.accounts SET is_enabled=true WHERE account_id=@account;",
                ("account", accountId));
            await ExecuteAsync(cs,
                "UPDATE identity.permissions SET is_active=false WHERE permission_id=@permission;",
                ("permission", permissionId));
            Assert.False(await store.HasPermissionForLiveSessionAsync(
                account, sessionId, 2, permissionKey, default));
            Assert.False(await store.HasPermissionForLiveSessionAsync(
                account, sessionId, 2, ownerOnlyPermissionKey, default));
        }
        finally
        {
            await ExecuteAsync(cs, "DELETE FROM identity.product_owner_bindings WHERE installation_id=@id;", ("id", installationId));
            await ExecuteAsync(cs, "DELETE FROM identity.sessions WHERE session_id=@id;", ("id", sessionId));
            if (createdOwnerOnlyPermission)
                await ExecuteAsync(cs, "DELETE FROM identity.permissions WHERE permission_id=@id;", ("id", ownerOnlyPermissionId));
            else if (ownerOnlyPermissionId != Guid.Empty)
                await ExecuteAsync(cs, "UPDATE identity.permissions SET is_active=@active WHERE permission_id=@id;",
                    ("active", existingOwnerOnlyPermissionWasActive), ("id", ownerOnlyPermissionId));
            await ExecuteAsync(cs, "DELETE FROM identity.account_roles WHERE account_id=@id;", ("id", accountId));
            await ExecuteAsync(cs, "DELETE FROM identity.role_permissions WHERE role_id=@id;", ("id", roleId));
            if (bootstrapPermissionId != Guid.Empty)
                await ExecuteAsync(cs, "DELETE FROM identity.permissions WHERE permission_id=@id;", ("id", bootstrapPermissionId));
            if (createdPermission)
                await ExecuteAsync(cs, "DELETE FROM identity.permissions WHERE permission_id=@id;", ("id", permissionId));
            else
                await ExecuteAsync(cs, "UPDATE identity.permissions SET is_active=@active WHERE permission_id=@id;",
                    ("active", existingPermissionWasActive), ("id", permissionId));
            await ExecuteAsync(cs, "DELETE FROM identity.roles WHERE role_id=@id;", ("id", roleId));
            await ExecuteAsync(cs, "DELETE FROM identity.accounts WHERE account_id=@id;", ("id", accountId));
        }
    }

    private static async Task<string> OpenMarkedDisposableDatabaseAsync()
    {
        var cs = Environment.GetEnvironmentVariable("IdentityAccessTestConnectionString");
        Assert.False(string.IsNullOrWhiteSpace(cs));
        var builder = new NpgsqlConnectionStringBuilder(cs);
        Assert.Contains(builder.Host, new[] { "127.0.0.1", "localhost", "::1" });
        Assert.Matches("^mdgsm_identityaccess_disposable_[0-9]+_[0-9]+$", builder.Database);
        await using var connection = new NpgsqlConnection(cs);
        await connection.OpenAsync();
        await using var marker = new NpgsqlCommand(
            "SELECT shobj_description(oid, 'pg_database') FROM pg_database WHERE datname=current_database();",
            connection);
        Assert.StartsWith("MDGSM_DISPOSABLE_TEST_DB;", (string?)await marker.ExecuteScalarAsync());
        return cs!;
    }

    private static async Task ExecuteAsync(string cs, string sql, params (string Name, object Value)[] parameters)
    {
        await using var connection = new NpgsqlConnection(cs);
        await connection.OpenAsync();
        await using var command = new NpgsqlCommand(sql, connection);
        foreach (var (name, value) in parameters) command.Parameters.AddWithValue(name, value);
        await command.ExecuteNonQueryAsync();
    }
}
