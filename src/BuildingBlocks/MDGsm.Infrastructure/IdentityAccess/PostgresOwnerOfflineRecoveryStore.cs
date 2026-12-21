using MDGsm.IdentityAccess.Application;
using MDGsm.IdentityAccess.Contracts;
using Npgsql;
using NpgsqlTypes;

namespace MDGsm.Infrastructure.IdentityAccess;

/// <summary>
/// PostgreSQL adapter for the fixed, least-privilege Migration 0034 routines.
/// No recovery-table SQL is issued by this adapter.
/// </summary>
public sealed class PostgresOwnerOfflineRecoveryStore(NpgsqlDataSource dataSource) : IOwnerOfflineRecoveryStore
{
    public async Task<bool> IsRecoveryKeyRegisteredAsync(
        Guid accountId,
        Guid sessionId,
        long credentialVersion,
        CancellationToken cancellationToken)
    {
        await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
        await using var command = new NpgsqlCommand(
            "SELECT identity.owner_offline_recovery_key_status(@actor, @session, @credential_version);",
            connection);
        command.Parameters.Add("@actor", NpgsqlDbType.Uuid).Value = accountId;
        command.Parameters.Add("@session", NpgsqlDbType.Uuid).Value = sessionId;
        command.Parameters.Add("@credential_version", NpgsqlDbType.Bigint).Value = credentialVersion;
        return await command.ExecuteScalarAsync(cancellationToken) as bool? ?? false;
    }

    public async Task<bool> EnrollRecoveryKeyAsync(
        Guid accountId,
        Guid sessionId,
        long credentialVersion,
        byte[] keyDigest,
        CancellationToken cancellationToken)
    {
        if (keyDigest is not { Length: 32 })
            return false;

        await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
        await using var command = new NpgsqlCommand(
            "SELECT identity.owner_enroll_offline_recovery_key(@actor, @session, @credential_version, @key_digest);",
            connection);
        command.Parameters.Add("@actor", NpgsqlDbType.Uuid).Value = accountId;
        command.Parameters.Add("@session", NpgsqlDbType.Uuid).Value = sessionId;
        command.Parameters.Add("@credential_version", NpgsqlDbType.Bigint).Value = credentialVersion;
        command.Parameters.Add("@key_digest", NpgsqlDbType.Bytea).Value = keyDigest;
        return await command.ExecuteScalarAsync(cancellationToken) as bool? ?? false;
    }

    public async Task<OwnerSupportRecoveryIssueResult?> IssueSupportRequestAsync(
        string normalizedLoginName,
        Guid requestId,
        byte[] nonceDigest,
        CancellationToken cancellationToken)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(normalizedLoginName);
        if (requestId == Guid.Empty || nonceDigest is not { Length: 32 })
            return null;

        await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
        await using var command = new NpgsqlCommand(
            """
            SELECT account_id, installation_id, issued_at_utc, expires_at_utc
              FROM identity.owner_issue_support_recovery_request(@normalized_login, @request_id, @nonce_digest);
            """,
            connection);
        command.Parameters.Add("@normalized_login", NpgsqlDbType.Text).Value = normalizedLoginName;
        command.Parameters.Add("@request_id", NpgsqlDbType.Uuid).Value = requestId;
        command.Parameters.Add("@nonce_digest", NpgsqlDbType.Bytea).Value = nonceDigest;
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            return null;

        return new OwnerSupportRecoveryIssueResult(
            reader.GetGuid(0),
            reader.GetGuid(1),
            ReadUtcTimestamp(reader, 2),
            ReadUtcTimestamp(reader, 3));
    }

    public async Task<bool> CompleteWithOfflineKeyAsync(
        string normalizedLoginName,
        byte[] keyDigest,
        string passwordHash,
        short passwordHashVersion,
        string correlationId,
        CancellationToken cancellationToken)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(normalizedLoginName);
        ArgumentException.ThrowIfNullOrWhiteSpace(passwordHash);
        if (keyDigest is not { Length: 32 })
            return false;

        await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
        await using var command = new NpgsqlCommand(
            """
            SELECT identity.owner_recover_password_with_offline_key(
                @normalized_login, @key_digest, @password_hash, @password_hash_version, @correlation_id);
            """,
            connection);
        command.Parameters.Add("@normalized_login", NpgsqlDbType.Text).Value = normalizedLoginName;
        command.Parameters.Add("@key_digest", NpgsqlDbType.Bytea).Value = keyDigest;
        command.Parameters.Add("@password_hash", NpgsqlDbType.Text).Value = passwordHash;
        command.Parameters.Add("@password_hash_version", NpgsqlDbType.Smallint).Value = passwordHashVersion;
        command.Parameters.Add("@correlation_id", NpgsqlDbType.Text).Value = BoundCorrelationId(correlationId);
        return await command.ExecuteScalarAsync(cancellationToken) as bool? ?? false;
    }

    public async Task<bool> CompleteWithSupportAsync(
        string normalizedLoginName,
        VerifiedSupportRecoveryProof proof,
        string passwordHash,
        short passwordHashVersion,
        string correlationId,
        CancellationToken cancellationToken)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(normalizedLoginName);
        ArgumentNullException.ThrowIfNull(proof);
        ArgumentException.ThrowIfNullOrWhiteSpace(passwordHash);
        if (proof.RequestId == Guid.Empty || proof.InstallationId == Guid.Empty ||
            proof.AccountId == Guid.Empty || proof.NonceDigest is not { Length: 32 })
            return false;

        await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
        await using var command = new NpgsqlCommand(
            """
            SELECT identity.owner_recover_password_with_support(
                @normalized_login, @request_id, @installation_id, @account_id,
                @nonce_digest, @support_key_id, @support_case_id,
                @password_hash, @password_hash_version, @correlation_id);
            """,
            connection);
        command.Parameters.Add("@normalized_login", NpgsqlDbType.Text).Value = normalizedLoginName;
        command.Parameters.Add("@request_id", NpgsqlDbType.Uuid).Value = proof.RequestId;
        command.Parameters.Add("@installation_id", NpgsqlDbType.Uuid).Value = proof.InstallationId;
        command.Parameters.Add("@account_id", NpgsqlDbType.Uuid).Value = proof.AccountId;
        command.Parameters.Add("@nonce_digest", NpgsqlDbType.Bytea).Value = proof.NonceDigest;
        command.Parameters.Add("@support_key_id", NpgsqlDbType.Text).Value = proof.KeyId;
        command.Parameters.Add("@support_case_id", NpgsqlDbType.Text).Value = proof.CaseId;
        command.Parameters.Add("@password_hash", NpgsqlDbType.Text).Value = passwordHash;
        command.Parameters.Add("@password_hash_version", NpgsqlDbType.Smallint).Value = passwordHashVersion;
        command.Parameters.Add("@correlation_id", NpgsqlDbType.Text).Value = BoundCorrelationId(correlationId);
        return await command.ExecuteScalarAsync(cancellationToken) as bool? ?? false;
    }

    private static DateTimeOffset ReadUtcTimestamp(NpgsqlDataReader reader, int ordinal)
    {
        var value = reader.GetDateTime(ordinal);
        return new DateTimeOffset(DateTime.SpecifyKind(value, DateTimeKind.Utc));
    }

    private static string BoundCorrelationId(string? value) =>
        string.IsNullOrWhiteSpace(value)
            ? Guid.CreateVersion7().ToString("N")
            : value.Length <= 128 ? value : value[..128];
}
