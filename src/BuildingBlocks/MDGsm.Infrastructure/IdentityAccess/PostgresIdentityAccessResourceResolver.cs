using System.Data;
using MDGsm.IdentityAccess.Domain;
using Npgsql;
using NpgsqlTypes;

namespace MDGsm.Infrastructure.IdentityAccess;

public enum IdentityAccessResourceResolutionStatus { Resolved = 1, Denied = 2, Unavailable = 3 }
public enum IdentityAccessResourceScope { Self = 1, Business = 2 }

public sealed record IdentityAccessResourceResolution<T>(
    IdentityAccessResourceResolutionStatus Status, T? Resource, string ReasonCode) where T : class;

public sealed record IdentityAccountResource(
    Guid AccountId, bool MustChangePassword, long CredentialVersion, bool IsBootstrapAccount,
    DateTimeOffset CreatedAtUtc, DateTimeOffset UpdatedAtUtc);

public sealed record IdentitySessionResource(
    Guid SessionId, Guid AccountId, DateTimeOffset CreatedAtUtc, DateTimeOffset LastSeenAtUtc,
    DateTimeOffset LeaseExpiresAtUtc, long CredentialVersionAtIssue, bool RestrictedForPasswordChange);

public sealed record IdentityRecoveryChallengeResource(
    Guid ChallengeId, Guid AccountId, string Channel, DateTimeOffset CreatedAtUtc,
    DateTimeOffset ExpiresAtUtc, bool IsExpired, bool IsConsumed, bool IsRevoked);

public sealed record IdentityRecoveryCodeResource(
    Guid RecoveryCodeId, Guid AccountId, DateTimeOffset CreatedAtUtc, bool IsUsed, bool IsRevoked);

public sealed record IdentityRoleAssignmentResource(
    Guid AccountId, Guid RoleId, string RoleKey, bool IsSystemRole, bool IsAssignable, DateTimeOffset AssignedAtUtc);

public sealed record IdentityPermissionPolicyResource(
    Guid RoleId, string RoleKey, Guid PermissionId, string PermissionKey, string RiskLevel, bool IsActive);

public sealed record IdentitySessionPolicyResource(
    int MaxActiveUsers, int HeartbeatIntervalSeconds, int SessionLeaseSeconds, DateTimeOffset UpdatedAtUtc);

/// <summary>
/// Read-only IdentityAccess resource lookups. The actor AccountId must come from the server-validated
/// current session, never a request field. These methods return source facts only: they do not
/// evaluate Permission, mutate Role/Grant or authorize a production host.
/// </summary>
public sealed class PostgresIdentityAccessResourceResolver
{
    public async Task<IdentityAccessResourceResolution<IdentityAccountResource>> ResolveAccountAsync(
        Guid actorAccountId, Guid targetAccountId, IdentityAccessResourceScope scope,
        NpgsqlConnection connection, NpgsqlTransaction transaction, CancellationToken ct = default)
    {
        if (!ValidSelector(actorAccountId) || !ValidSelector(targetAccountId) ||
            !ValidScope(actorAccountId, targetAccountId, scope))
            return Denied<IdentityAccountResource>("ACCOUNT_SELECTOR_DENIED");
        if (!TryTransaction(connection, transaction))
            return Unavailable<IdentityAccountResource>("CALLER_TRANSACTION_UNAVAILABLE");

        try
        {
            if (!await LockEnabledAccountsAsync(actorAccountId, targetAccountId, connection, transaction, ct))
                return Denied<IdentityAccountResource>("ACCOUNT_NOT_AVAILABLE");

            await using var cmd = new NpgsqlCommand("""
                SELECT account_id, must_change_password, credential_version, is_bootstrap_account,
                       created_at_utc, updated_at_utc
                FROM identity.accounts
                WHERE account_id = @target AND is_enabled
                FOR SHARE;
                """, connection, transaction);
            cmd.Parameters.AddWithValue("target", NpgsqlDbType.Uuid, targetAccountId);

            await using var reader = await cmd.ExecuteReaderAsync(ct);
            if (!await reader.ReadAsync(ct))
                return Denied<IdentityAccountResource>("ACCOUNT_NOT_AVAILABLE");

            var row = new IdentityAccountResource(
                reader.GetGuid(0), reader.GetBoolean(1), reader.GetInt64(2), reader.GetBoolean(3),
                Utc(reader.GetDateTime(4)), Utc(reader.GetDateTime(5)));
            if (await reader.ReadAsync(ct))
                return Unavailable<IdentityAccountResource>("ACCOUNT_INTEGRITY_CONFLICT");

            return Resolved(row, "ACCOUNT_RESOLVED");
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception) { return Unavailable<IdentityAccountResource>("ACCOUNT_SOURCE_UNAVAILABLE"); }
    }

    public async Task<IdentityAccessResourceResolution<IdentitySessionResource>> ResolveSessionAsync(
        Guid actorAccountId, Guid targetAccountId, Guid sessionId, IdentityAccessResourceScope scope,
        NpgsqlConnection connection, NpgsqlTransaction transaction, CancellationToken ct = default)
    {
        if (!ValidSelector(actorAccountId) || !ValidSelector(targetAccountId) || !ValidSelector(sessionId) ||
            !ValidScope(actorAccountId, targetAccountId, scope))
            return Denied<IdentitySessionResource>("SESSION_SELECTOR_DENIED");
        if (!TryTransaction(connection, transaction))
            return Unavailable<IdentitySessionResource>("CALLER_TRANSACTION_UNAVAILABLE");

        try
        {
            if (!await LockEnabledAccountsAsync(actorAccountId, targetAccountId, connection, transaction, ct))
                return Denied<IdentitySessionResource>("ACCOUNT_NOT_AVAILABLE");

            await using var cmd = new NpgsqlCommand("""
                SELECT s.session_id, s.account_id, s.created_at_utc, s.last_seen_at_utc,
                       s.lease_expires_at_utc, s.credential_version_at_issue, a.must_change_password
                FROM identity.sessions s
                JOIN identity.accounts a ON a.account_id = s.account_id
                WHERE s.session_id = @session AND s.account_id = @target
                  AND s.revoked_at_utc IS NULL
                  AND s.lease_expires_at_utc > clock_timestamp()
                  AND s.last_seen_at_utc > clock_timestamp() - interval '15 minutes'
                  AND s.created_at_utc > clock_timestamp() - interval '12 hours'
                  AND a.is_enabled
                  AND s.credential_version_at_issue = a.credential_version
                FOR SHARE OF s, a;
                """, connection, transaction);
            cmd.Parameters.AddWithValue("session", NpgsqlDbType.Uuid, sessionId);
            cmd.Parameters.AddWithValue("target", NpgsqlDbType.Uuid, targetAccountId);

            await using var reader = await cmd.ExecuteReaderAsync(ct);
            if (!await reader.ReadAsync(ct))
                return Denied<IdentitySessionResource>("SESSION_NOT_LIVE");

            var row = new IdentitySessionResource(
                reader.GetGuid(0), reader.GetGuid(1), Utc(reader.GetDateTime(2)),
                Utc(reader.GetDateTime(3)), Utc(reader.GetDateTime(4)), reader.GetInt64(5), reader.GetBoolean(6));
            if (await reader.ReadAsync(ct))
                return Unavailable<IdentitySessionResource>("SESSION_INTEGRITY_CONFLICT");

            return Resolved(row, "SESSION_RESOLVED");
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception) { return Unavailable<IdentitySessionResource>("SESSION_SOURCE_UNAVAILABLE"); }
    }

    public async Task<IdentityAccessResourceResolution<IdentityRecoveryChallengeResource>> ResolveRecoveryChallengeAsync(
        Guid actorAccountId, Guid targetAccountId, Guid challengeId, IdentityAccessResourceScope scope,
        NpgsqlConnection connection, NpgsqlTransaction transaction, CancellationToken ct = default)
    {
        if (!ValidSelector(actorAccountId) || !ValidSelector(targetAccountId) || !ValidSelector(challengeId) ||
            !ValidScope(actorAccountId, targetAccountId, scope))
            return Denied<IdentityRecoveryChallengeResource>("RECOVERY_SELECTOR_DENIED");
        if (!TryTransaction(connection, transaction))
            return Unavailable<IdentityRecoveryChallengeResource>("CALLER_TRANSACTION_UNAVAILABLE");

        try
        {
            if (!await LockEnabledAccountsAsync(actorAccountId, targetAccountId, connection, transaction, ct))
                return Denied<IdentityRecoveryChallengeResource>("ACCOUNT_NOT_AVAILABLE");

            await using var cmd = new NpgsqlCommand("""
                SELECT challenge_id, account_id, channel, created_at_utc, expires_at_utc,
                       expires_at_utc <= clock_timestamp(), consumed_at_utc IS NOT NULL, revoked_at_utc IS NOT NULL
                FROM identity.recovery_challenges
                WHERE challenge_id = @challenge AND account_id = @target
                FOR SHARE;
                """, connection, transaction);
            cmd.Parameters.AddWithValue("challenge", NpgsqlDbType.Uuid, challengeId);
            cmd.Parameters.AddWithValue("target", NpgsqlDbType.Uuid, targetAccountId);

            await using var reader = await cmd.ExecuteReaderAsync(ct);
            if (!await reader.ReadAsync(ct))
                return Denied<IdentityRecoveryChallengeResource>("RECOVERY_CHALLENGE_NOT_FOUND");

            var row = new IdentityRecoveryChallengeResource(
                reader.GetGuid(0), reader.GetGuid(1), reader.GetString(2),
                Utc(reader.GetDateTime(3)), Utc(reader.GetDateTime(4)),
                reader.GetBoolean(5), reader.GetBoolean(6), reader.GetBoolean(7));
            if (await reader.ReadAsync(ct))
                return Unavailable<IdentityRecoveryChallengeResource>("RECOVERY_INTEGRITY_CONFLICT");

            return Resolved(row, "RECOVERY_CHALLENGE_RESOLVED");
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception) { return Unavailable<IdentityRecoveryChallengeResource>("RECOVERY_SOURCE_UNAVAILABLE"); }
    }

    public async Task<IdentityAccessResourceResolution<IdentityRecoveryCodeResource>> ResolveRecoveryCodeAsync(
        Guid actorAccountId, Guid targetAccountId, Guid recoveryCodeId, IdentityAccessResourceScope scope,
        NpgsqlConnection connection, NpgsqlTransaction transaction, CancellationToken ct = default)
    {
        if (!ValidSelector(actorAccountId) || !ValidSelector(targetAccountId) || !ValidSelector(recoveryCodeId) ||
            !ValidScope(actorAccountId, targetAccountId, scope))
            return Denied<IdentityRecoveryCodeResource>("RECOVERY_SELECTOR_DENIED");
        if (!TryTransaction(connection, transaction))
            return Unavailable<IdentityRecoveryCodeResource>("CALLER_TRANSACTION_UNAVAILABLE");

        try
        {
            if (!await LockEnabledAccountsAsync(actorAccountId, targetAccountId, connection, transaction, ct))
                return Denied<IdentityRecoveryCodeResource>("ACCOUNT_NOT_AVAILABLE");

            await using var cmd = new NpgsqlCommand("""
                SELECT recovery_code_id, account_id, created_at_utc,
                       used_at_utc IS NOT NULL, revoked_at_utc IS NOT NULL
                FROM identity.recovery_codes
                WHERE recovery_code_id = @code AND account_id = @target
                FOR SHARE;
                """, connection, transaction);
            cmd.Parameters.AddWithValue("code", NpgsqlDbType.Uuid, recoveryCodeId);
            cmd.Parameters.AddWithValue("target", NpgsqlDbType.Uuid, targetAccountId);

            await using var reader = await cmd.ExecuteReaderAsync(ct);
            if (!await reader.ReadAsync(ct))
                return Denied<IdentityRecoveryCodeResource>("RECOVERY_CODE_NOT_FOUND");

            var row = new IdentityRecoveryCodeResource(
                reader.GetGuid(0), reader.GetGuid(1), Utc(reader.GetDateTime(2)),
                reader.GetBoolean(3), reader.GetBoolean(4));
            if (await reader.ReadAsync(ct))
                return Unavailable<IdentityRecoveryCodeResource>("RECOVERY_INTEGRITY_CONFLICT");

            return Resolved(row, "RECOVERY_CODE_RESOLVED");
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception) { return Unavailable<IdentityRecoveryCodeResource>("RECOVERY_SOURCE_UNAVAILABLE"); }
    }

    public async Task<IdentityAccessResourceResolution<IdentityRoleAssignmentResource>> ResolveRoleAssignmentAsync(
        Guid actorAccountId, Guid targetAccountId, Guid roleId,
        NpgsqlConnection connection, NpgsqlTransaction transaction, CancellationToken ct = default)
    {
        if (!ValidSelector(actorAccountId) || !ValidSelector(targetAccountId) || !ValidSelector(roleId))
            return Denied<IdentityRoleAssignmentResource>("ROLE_ASSIGNMENT_SELECTOR_DENIED");
        if (!TryTransaction(connection, transaction))
            return Unavailable<IdentityRoleAssignmentResource>("CALLER_TRANSACTION_UNAVAILABLE");

        try
        {
            if (!await LockEnabledAccountsAsync(actorAccountId, targetAccountId, connection, transaction, ct))
                return Denied<IdentityRoleAssignmentResource>("ACCOUNT_NOT_AVAILABLE");

            await using var cmd = new NpgsqlCommand("""
                SELECT ar.account_id, ar.role_id, r.role_key, r.is_system_role, r.is_assignable, ar.assigned_at_utc
                FROM identity.account_roles ar
                JOIN identity.accounts a ON a.account_id = ar.account_id AND a.is_enabled
                JOIN identity.roles r ON r.role_id = ar.role_id
                WHERE ar.account_id = @target AND ar.role_id = @role
                FOR SHARE OF ar, a, r;
                """, connection, transaction);
            cmd.Parameters.AddWithValue("target", NpgsqlDbType.Uuid, targetAccountId);
            cmd.Parameters.AddWithValue("role", NpgsqlDbType.Uuid, roleId);

            await using var reader = await cmd.ExecuteReaderAsync(ct);
            if (!await reader.ReadAsync(ct))
                return Denied<IdentityRoleAssignmentResource>("ROLE_ASSIGNMENT_NOT_FOUND");

            var row = new IdentityRoleAssignmentResource(
                reader.GetGuid(0), reader.GetGuid(1), reader.GetString(2),
                reader.GetBoolean(3), reader.GetBoolean(4), Utc(reader.GetDateTime(5)));
            if (await reader.ReadAsync(ct))
                return Unavailable<IdentityRoleAssignmentResource>("ROLE_ASSIGNMENT_INTEGRITY_CONFLICT");

            return Resolved(row, "ROLE_ASSIGNMENT_RESOLVED");
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception) { return Unavailable<IdentityRoleAssignmentResource>("ROLE_ASSIGNMENT_SOURCE_UNAVAILABLE"); }
    }

    public async Task<IdentityAccessResourceResolution<IdentityPermissionPolicyResource>> ResolvePermissionPolicyAsync(
        Guid actorAccountId, Guid roleId, string permissionKey,
        NpgsqlConnection connection, NpgsqlTransaction transaction, CancellationToken ct = default)
    {
        if (!ValidSelector(actorAccountId) || !ValidSelector(roleId) ||
            string.IsNullOrWhiteSpace(permissionKey) || !PermissionCatalog.IsKnown(permissionKey))
            return Denied<IdentityPermissionPolicyResource>("PERMISSION_POLICY_SELECTOR_DENIED");
        if (!TryTransaction(connection, transaction))
            return Unavailable<IdentityPermissionPolicyResource>("CALLER_TRANSACTION_UNAVAILABLE");

        try
        {
            if (!await LockEnabledAccountAsync(actorAccountId, connection, transaction, ct))
                return Denied<IdentityPermissionPolicyResource>("ACTOR_UNAVAILABLE");

            await using var cmd = new NpgsqlCommand("""
                SELECT r.role_id, r.role_key, p.permission_id, p.permission_key, p.risk_level, p.is_active
                FROM identity.roles r
                JOIN identity.role_permissions rp ON rp.role_id = r.role_id
                JOIN identity.permissions p ON p.permission_id = rp.permission_id
                WHERE r.role_id = @role AND p.permission_key = @permission
                FOR SHARE OF r, rp, p;
                """, connection, transaction);
            cmd.Parameters.AddWithValue("role", NpgsqlDbType.Uuid, roleId);
            cmd.Parameters.AddWithValue("permission", NpgsqlDbType.Text, permissionKey);

            await using var reader = await cmd.ExecuteReaderAsync(ct);
            if (!await reader.ReadAsync(ct))
                return Denied<IdentityPermissionPolicyResource>("PERMISSION_POLICY_NOT_FOUND");

            var row = new IdentityPermissionPolicyResource(
                reader.GetGuid(0), reader.GetString(1), reader.GetGuid(2),
                reader.GetString(3), reader.GetString(4), reader.GetBoolean(5));
            if (await reader.ReadAsync(ct))
                return Unavailable<IdentityPermissionPolicyResource>("PERMISSION_POLICY_INTEGRITY_CONFLICT");

            return Resolved(row, "PERMISSION_POLICY_RESOLVED");
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception) { return Unavailable<IdentityPermissionPolicyResource>("PERMISSION_POLICY_SOURCE_UNAVAILABLE"); }
    }

    public async Task<IdentityAccessResourceResolution<IdentitySessionPolicyResource>> ResolveSessionPolicyAsync(
        Guid actorAccountId, NpgsqlConnection connection, NpgsqlTransaction transaction, CancellationToken ct = default)
    {
        if (!ValidSelector(actorAccountId))
            return Denied<IdentitySessionPolicyResource>("SESSION_POLICY_ACTOR_INVALID");
        if (!TryTransaction(connection, transaction))
            return Unavailable<IdentitySessionPolicyResource>("CALLER_TRANSACTION_UNAVAILABLE");

        try
        {
            if (!await LockEnabledAccountAsync(actorAccountId, connection, transaction, ct))
                return Denied<IdentitySessionPolicyResource>("ACTOR_UNAVAILABLE");

            await using var cmd = new NpgsqlCommand("""
                SELECT max_active_users, heartbeat_interval_seconds, session_lease_seconds, updated_at_utc
                FROM identity.system_settings WHERE settings_id = 1 FOR SHARE;
                """, connection, transaction);
            await using var reader = await cmd.ExecuteReaderAsync(ct);
            if (!await reader.ReadAsync(ct))
                return Unavailable<IdentitySessionPolicyResource>("SESSION_POLICY_MISSING");

            var row = new IdentitySessionPolicyResource(
                reader.GetInt32(0), reader.GetInt32(1), reader.GetInt32(2), Utc(reader.GetDateTime(3)));
            if (row.MaxActiveUsers < 1 || row.HeartbeatIntervalSeconds < 1 ||
                row.SessionLeaseSeconds <= row.HeartbeatIntervalSeconds || await reader.ReadAsync(ct))
                return Unavailable<IdentitySessionPolicyResource>("SESSION_POLICY_INTEGRITY_CONFLICT");

            return Resolved(row, "SESSION_POLICY_RESOLVED");
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception) { return Unavailable<IdentitySessionPolicyResource>("SESSION_POLICY_SOURCE_UNAVAILABLE"); }
    }

    private static async Task<bool> LockEnabledAccountAsync(
        Guid accountId, NpgsqlConnection connection, NpgsqlTransaction transaction, CancellationToken ct)
    {
        await using var cmd = new NpgsqlCommand(
            "SELECT 1 FROM identity.accounts WHERE account_id = @account AND is_enabled FOR SHARE;",
            connection, transaction);
        cmd.Parameters.AddWithValue("account", NpgsqlDbType.Uuid, accountId);
        return await cmd.ExecuteScalarAsync(ct) is not null;
    }

    private static async Task<bool> LockEnabledAccountsAsync(
        Guid first, Guid second, NpgsqlConnection connection, NpgsqlTransaction transaction, CancellationToken ct)
    {
        var ordered = new[] { first, second }
            .Distinct()
            .OrderBy(x => x.ToString("N"), StringComparer.Ordinal)
            .ToArray();
        await using var cmd = new NpgsqlCommand("""
            SELECT account_id FROM identity.accounts
            WHERE account_id = ANY(@accounts) AND is_enabled
            ORDER BY account_id
            FOR SHARE;
            """, connection, transaction);
        cmd.Parameters.AddWithValue("accounts", NpgsqlDbType.Array | NpgsqlDbType.Uuid, ordered);
        await using var reader = await cmd.ExecuteReaderAsync(ct);
        var count = 0;
        while (await reader.ReadAsync(ct)) count++;
        return count == ordered.Length;
    }

    private static bool ValidScope(Guid actor, Guid target, IdentityAccessResourceScope scope) =>
        scope == IdentityAccessResourceScope.Business ||
        (scope == IdentityAccessResourceScope.Self && actor == target);

    private static bool ValidSelector(Guid id) => id != Guid.Empty;

    private static bool TryTransaction(
        NpgsqlConnection connection, NpgsqlTransaction transaction) =>
        connection is not null && transaction is not null &&
        connection.State == ConnectionState.Open && ReferenceEquals(transaction.Connection, connection);

    private static DateTimeOffset Utc(DateTime value) =>
        new(DateTime.SpecifyKind(value, DateTimeKind.Utc));

    private static IdentityAccessResourceResolution<T> Resolved<T>(T row, string code) where T : class =>
        new(IdentityAccessResourceResolutionStatus.Resolved, row, code);

    private static IdentityAccessResourceResolution<T> Denied<T>(string code) where T : class =>
        new(IdentityAccessResourceResolutionStatus.Denied, null, code);

    private static IdentityAccessResourceResolution<T> Unavailable<T>(string code) where T : class =>
        new(IdentityAccessResourceResolutionStatus.Unavailable, null, code);
}
