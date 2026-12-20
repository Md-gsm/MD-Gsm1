using System.Security.Cryptography;
using Microsoft.Extensions.Configuration;
using MDGsm.Api.Security;
using MDGsm.IdentityAccess.Application;
using MDGsm.IdentityAccess.Contracts;
using MDGsm.IdentityAccess.Domain;
using Npgsql;
using NpgsqlTypes;

namespace MDGsm.Api;

/// <summary>
/// Owner-only offline recovery. The unauthenticated support request and completion
/// routes never create/transfer an Owner; the database routines can mutate only the
/// account that already owns the immutable InstallationId binding.
/// </summary>
public static class OwnerOfflineRecoveryEndpoints
{
    private const string SupportPublicKeysConfigurationPath = "IdentityAccess:SupportRecovery:PublicKeys";

    public static IEndpointRouteBuilder MapOwnerOfflineRecoveryEndpoints(
        this IEndpointRouteBuilder endpoints)
    {
        ArgumentNullException.ThrowIfNull(endpoints);

        endpoints.MapGet(
            "/api/v1/identity/owner/recovery-key/status",
            ReadOwnerRecoveryKeyStatusAsync);
        endpoints.MapPost(
            "/api/v1/identity/owner/recovery-key/enroll",
            EnrollOwnerRecoveryKeyAsync);
        endpoints.MapPost(
            "/api/v1/identity/recovery/support/request",
            IssueSupportRecoveryRequestAsync);
        endpoints.MapPost(
            "/api/v1/identity/recovery/offline/complete",
            CompleteOfflineOwnerRecoveryAsync);

        return endpoints;
    }

    private static async Task<IResult> ReadOwnerRecoveryKeyStatusAsync(
        NpgsqlDataSource dataSource,
        IAuthenticatedActorContext actor,
        CancellationToken cancellationToken)
    {
        try
        {
            await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
            await using var command = new NpgsqlCommand(
                "SELECT identity.owner_offline_recovery_key_status(@actor, @session, @credential_version);",
                connection);
            AddActor(command, actor);
            var registered = await command.ExecuteScalarAsync(cancellationToken) as bool? ?? false;
            return Results.Ok(new OwnerOfflineRecoveryKeyStatusResponse(registered));
        }
        catch (NpgsqlException)
        {
            return Results.Json(new { error = "owner_recovery_status_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
    }

    private static async Task<IResult> EnrollOwnerRecoveryKeyAsync(
        OwnerOfflineRecoveryKeyEnrollmentRequest request,
        NpgsqlDataSource dataSource,
        IAuthenticatedActorContext actor,
        CancellationToken cancellationToken)
    {
        if (!OwnerOfflineRecoveryProtocol.TryDecodeOwnerRecoveryKey(request.RecoveryKey, out var rawKey))
            return Results.BadRequest(new { error = "owner_recovery_key_invalid" });

        byte[]? digest = null;
        try
        {
            digest = OwnerOfflineRecoveryProtocol.ComputeOwnerRecoveryKeyDigest(rawKey);
            await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
            await using var command = new NpgsqlCommand(
                "SELECT identity.owner_enroll_offline_recovery_key(@actor, @session, @credential_version, @key_digest);",
                connection);
            AddActor(command, actor);
            command.Parameters.Add("@key_digest", NpgsqlDbType.Bytea).Value = digest;
            var enrolled = await command.ExecuteScalarAsync(cancellationToken) as bool? ?? false;
            return enrolled
                ? Results.NoContent()
                : Results.Conflict(new { error = "owner_recovery_key_already_registered_or_not_authorized" });
        }
        catch (NpgsqlException)
        {
            return Results.Json(new { error = "owner_recovery_enrollment_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(rawKey);
            if (digest is not null)
                CryptographicOperations.ZeroMemory(digest);
        }
    }

    private static async Task<IResult> IssueSupportRecoveryRequestAsync(
        OwnerSupportRecoveryRequestInput request,
        NpgsqlDataSource dataSource,
        ILoginAttemptStore attempts,
        IPrivacyDigest privacyDigest,
        IDatabaseClock databaseClock,
        HttpContext context,
        CancellationToken cancellationToken)
    {
        var normalizedLogin = TryNormalizeUsername(request.Username);
        var sourceText = context.Connection.RemoteIpAddress?.ToString() ?? "unknown";
        byte[] sourceDigest;
        byte[] loginDigest;
        try
        {
            // Keep recovery throttling independent from normal Login. A noisy
            // pre-login recovery caller must not consume the shop's Login budget.
            sourceDigest = privacyDigest.ComputeSha256("owner-recovery:" + sourceText);
            loginDigest = privacyDigest.ComputeSha256(
                normalizedLogin ?? "mdgsm-owner-support-recovery-request");
        }
        catch (InvalidOperationException)
        {
            return Results.Json(new { error = "owner_support_recovery_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }

        try
        {
            var now = await databaseClock.GetUtcNowAsync(cancellationToken);
            var sourceKey = Convert.ToHexString(sourceDigest);
            if (await attempts.IsSourceRateLimitedAsync(sourceKey, now, cancellationToken))
                return Results.Json(new { error = "owner_support_recovery_rate_limited" },
                    statusCode: StatusCodes.Status429TooManyRequests);

            var requestId = Guid.CreateVersion7();
            var nonce = RandomNumberGenerator.GetBytes(OwnerOfflineRecoveryProtocol.SecretLength);
            var nonceDigest = SHA256.HashData(nonce);
            try
            {
                var installationId = Guid.CreateVersion7();
                var accountId = Guid.CreateVersion7();
                var issuedAt = now;
                var expiresAt = now.Add(OwnerOfflineRecoveryProtocol.SupportRequestLifetime);

                if (normalizedLogin is not null)
                {
                    try
                    {
                        await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
                        await using var command = new NpgsqlCommand(
                            """
                            SELECT account_id, installation_id, issued_at_utc, expires_at_utc
                              FROM identity.owner_issue_support_recovery_request(@normalized_login, @request_id, @nonce_digest);
                            """,
                            connection);
                        command.Parameters.Add("@normalized_login", NpgsqlDbType.Text).Value = normalizedLogin;
                        command.Parameters.Add("@request_id", NpgsqlDbType.Uuid).Value = requestId;
                        command.Parameters.Add("@nonce_digest", NpgsqlDbType.Bytea).Value = nonceDigest;
                        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
                        if (await reader.ReadAsync(cancellationToken))
                        {
                            accountId = reader.GetGuid(0);
                            installationId = reader.GetGuid(1);
                            issuedAt = ReadUtcTimestamp(reader, 2);
                            expiresAt = ReadUtcTimestamp(reader, 3);
                        }
                    }
                    catch (NpgsqlException)
                    {
                        return Results.Json(new { error = "owner_support_recovery_unavailable" },
                            statusCode: StatusCodes.Status503ServiceUnavailable);
                    }
                }

                // For invalid/unknown/unbound names, return a valid-looking decoy
                // request with fresh random identifiers. The database has no
                // matching pending challenge, so no support response can reset an account.
                var requestText = OwnerOfflineRecoveryProtocol.CreateSupportRequest(
                    requestId, installationId, accountId, nonce, issuedAt, expiresAt);

                await attempts.RecordAsync(
                    Convert.ToHexString(loginDigest),
                    sourceKey,
                    "failure",
                    now,
                    cancellationToken);

                return Results.Accepted(value: new OwnerSupportRecoveryRequestResponse(
                    requestText,
                    expiresAt));
            }
            finally
            {
                CryptographicOperations.ZeroMemory(nonce);
                CryptographicOperations.ZeroMemory(nonceDigest);
            }
        }
        catch (NpgsqlException)
        {
            return Results.Json(new { error = "owner_support_recovery_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(sourceDigest);
            CryptographicOperations.ZeroMemory(loginDigest);
        }
    }

    private static async Task<IResult> CompleteOfflineOwnerRecoveryAsync(
        CompleteOfflineOwnerRecoveryRequest request,
        NpgsqlDataSource dataSource,
        IConfiguration configuration,
        IPasswordHasher passwordHasher,
        ILoginAttemptStore attempts,
        IPrivacyDigest privacyDigest,
        IDatabaseClock databaseClock,
        HttpContext context,
        CancellationToken cancellationToken)
    {
        var normalizedLogin = TryNormalizeUsername(request.Username);
        if (normalizedLogin is null || !PasswordPolicy.IsValid(request.NewPassword))
            return Results.BadRequest(new { error = "recovery_invalid_or_expired" });

        var sourceText = context.Connection.RemoteIpAddress?.ToString() ?? "unknown";
        byte[] sourceDigest;
        byte[] loginDigest;
        try
        {
            // Keep recovery throttling independent from normal Login. A noisy
            // pre-login recovery caller must not consume the shop's Login budget.
            sourceDigest = privacyDigest.ComputeSha256("owner-recovery:" + sourceText);
            loginDigest = privacyDigest.ComputeSha256(normalizedLogin);
        }
        catch (InvalidOperationException)
        {
            return Results.Json(new { error = "owner_offline_recovery_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }

        try
        {
            var now = await databaseClock.GetUtcNowAsync(cancellationToken);
            var sourceKey = Convert.ToHexString(sourceDigest);
            if (await attempts.IsSourceRateLimitedAsync(sourceKey, now, cancellationToken))
                return Results.Json(new { error = "owner_offline_recovery_rate_limited" },
                    statusCode: StatusCodes.Status429TooManyRequests);

            var passwordHash = passwordHasher.Hash(request.NewPassword);
            if (string.IsNullOrWhiteSpace(passwordHash))
                return Results.Json(new { error = "owner_offline_recovery_unavailable" },
                    statusCode: StatusCodes.Status503ServiceUnavailable);

            var completed = false;
            if (OwnerOfflineRecoveryProtocol.TryDecodeOwnerRecoveryKey(request.Proof, out var rawKey))
            {
                byte[]? keyDigest = null;
                try
                {
                    keyDigest = OwnerOfflineRecoveryProtocol.ComputeOwnerRecoveryKeyDigest(rawKey);
                    await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
                    await using var command = new NpgsqlCommand(
                        """
                        SELECT identity.owner_recover_password_with_offline_key(
                            @normalized_login, @key_digest, @password_hash, @password_hash_version, @correlation_id);
                        """,
                        connection);
                    command.Parameters.Add("@normalized_login", NpgsqlDbType.Text).Value = normalizedLogin;
                    command.Parameters.Add("@key_digest", NpgsqlDbType.Bytea).Value = keyDigest;
                    command.Parameters.Add("@password_hash", NpgsqlDbType.Text).Value = passwordHash;
                    command.Parameters.Add("@password_hash_version", NpgsqlDbType.Smallint).Value = passwordHasher.CurrentVersion;
                    command.Parameters.Add("@correlation_id", NpgsqlDbType.Text).Value = BoundCorrelationId(context.TraceIdentifier);
                    completed = await command.ExecuteScalarAsync(cancellationToken) as bool? ?? false;
                }
                finally
                {
                    CryptographicOperations.ZeroMemory(rawKey);
                    if (keyDigest is not null)
                        CryptographicOperations.ZeroMemory(keyDigest);
                }
            }
            else
            {
                var trustedKeys = configuration
                    .GetSection(SupportPublicKeysConfigurationPath)
                    .Get<Dictionary<string, string>>()
                    ?? new Dictionary<string, string>(StringComparer.Ordinal);

                if (!OwnerOfflineRecoveryProtocol.TryVerifySupportResponse(
                        request.Proof,
                        trustedKeys,
                        now,
                        out var supportProof))
                {
                    await attempts.RecordAsync(
                        Convert.ToHexString(loginDigest), sourceKey, "failure", now, cancellationToken);
                    return Results.BadRequest(new { error = "recovery_invalid_or_expired" });
                }

                try
                {
                    await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
                    await using var command = new NpgsqlCommand(
                        """
                        SELECT identity.owner_recover_password_with_support(
                            @normalized_login, @request_id, @installation_id, @account_id,
                            @nonce_digest, @support_key_id, @support_case_id,
                            @password_hash, @password_hash_version, @correlation_id);
                        """,
                        connection);
                    command.Parameters.Add("@normalized_login", NpgsqlDbType.Text).Value = normalizedLogin;
                    command.Parameters.Add("@request_id", NpgsqlDbType.Uuid).Value = supportProof.RequestId;
                    command.Parameters.Add("@installation_id", NpgsqlDbType.Uuid).Value = supportProof.InstallationId;
                    command.Parameters.Add("@account_id", NpgsqlDbType.Uuid).Value = supportProof.AccountId;
                    command.Parameters.Add("@nonce_digest", NpgsqlDbType.Bytea).Value = supportProof.NonceDigest;
                    command.Parameters.Add("@support_key_id", NpgsqlDbType.Text).Value = supportProof.KeyId;
                    command.Parameters.Add("@support_case_id", NpgsqlDbType.Text).Value = supportProof.CaseId;
                    command.Parameters.Add("@password_hash", NpgsqlDbType.Text).Value = passwordHash;
                    command.Parameters.Add("@password_hash_version", NpgsqlDbType.Smallint).Value = passwordHasher.CurrentVersion;
                    command.Parameters.Add("@correlation_id", NpgsqlDbType.Text).Value = BoundCorrelationId(context.TraceIdentifier);
                    completed = await command.ExecuteScalarAsync(cancellationToken) as bool? ?? false;
                }
                finally
                {
                    CryptographicOperations.ZeroMemory(supportProof.NonceDigest);
                }
            }

            await attempts.RecordAsync(
                Convert.ToHexString(loginDigest),
                sourceKey,
                completed ? "success" : "failure",
                now,
                cancellationToken);

            return completed
                ? Results.NoContent()
                : Results.BadRequest(new { error = "recovery_invalid_or_expired" });
        }
        catch (NpgsqlException)
        {
            return Results.Json(new { error = "owner_offline_recovery_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
        catch (CryptographicException)
        {
            return Results.Json(new { error = "owner_offline_recovery_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(sourceDigest);
            CryptographicOperations.ZeroMemory(loginDigest);
        }
    }

    private static void AddActor(NpgsqlCommand command, IAuthenticatedActorContext actor)
    {
        command.Parameters.Add("@actor", NpgsqlDbType.Uuid).Value = actor.AccountId;
        command.Parameters.Add("@session", NpgsqlDbType.Uuid).Value = actor.SessionId;
        command.Parameters.Add("@credential_version", NpgsqlDbType.Bigint).Value = actor.CredentialVersion;
    }

    private static DateTimeOffset ReadUtcTimestamp(NpgsqlDataReader reader, int ordinal)
    {
        var value = reader.GetDateTime(ordinal);
        return new DateTimeOffset(DateTime.SpecifyKind(value, DateTimeKind.Utc));
    }

    private static string? TryNormalizeUsername(string? username)
    {
        try
        {
            if (string.IsNullOrWhiteSpace(username) || username.Length > 256)
                return null;
            return Username.Parse(username).NormalizedValue;
        }
        catch (ArgumentException)
        {
            return null;
        }
    }

    private static string BoundCorrelationId(string? value) =>
        string.IsNullOrWhiteSpace(value)
            ? Guid.CreateVersion7().ToString("N")
            : value.Length <= 128 ? value : value[..128];
}

