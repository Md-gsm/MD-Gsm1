using System.Security.Cryptography;
using MDGsm.IdentityAccess.Contracts;
using MDGsm.IdentityAccess.Domain;

namespace MDGsm.IdentityAccess.Application;

public sealed class GetOwnerOfflineRecoveryKeyStatusHandler(IOwnerOfflineRecoveryStore store)
{
    public Task<bool> HandleAsync(
        Guid accountId, Guid sessionId, long credentialVersion, CancellationToken cancellationToken) =>
        store.IsRecoveryKeyRegisteredAsync(accountId, sessionId, credentialVersion, cancellationToken);
}

public sealed class EnrollOwnerOfflineRecoveryKeyHandler(IOwnerOfflineRecoveryStore store)
{
    public async Task<bool> HandleAsync(
        Guid accountId,
        Guid sessionId,
        long credentialVersion,
        string recoveryKey,
        CancellationToken cancellationToken)
    {
        if (!OwnerOfflineRecoveryProtocol.TryDecodeOwnerRecoveryKey(recoveryKey, out var rawKey))
            return false;

        byte[]? digest = null;
        try
        {
            digest = OwnerOfflineRecoveryProtocol.ComputeOwnerRecoveryKeyDigest(rawKey);
            return await store.EnrollRecoveryKeyAsync(
                accountId, sessionId, credentialVersion, digest, cancellationToken);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(rawKey);
            if (digest is not null)
                CryptographicOperations.ZeroMemory(digest);
        }
    }
}

public sealed class IssueOwnerSupportRecoveryRequestHandler(
    IOwnerOfflineRecoveryStore store,
    ILoginAttemptStore attempts,
    IPrivacyDigest privacyDigest,
    IDatabaseClock databaseClock)
{
    public async Task<OwnerSupportRecoveryRequestResponse> HandleAsync(
        string? username,
        string? sourceAddress,
        string correlationId,
        CancellationToken cancellationToken)
    {
        Username? parsed = null;
        try
        {
            if (!string.IsNullOrWhiteSpace(username) && username.Length <= 256)
                parsed = Username.Parse(username);
        }
        catch (Exception exception) when (exception is ArgumentException or FormatException)
        {
            // Keep unknown/malformed usernames indistinguishable from unbound accounts.
        }

        var sourceText = string.IsNullOrWhiteSpace(sourceAddress) ? "unknown" : sourceAddress;
        byte[] sourceDigest = privacyDigest.ComputeSha256("owner-recovery:" + sourceText);
        byte[] loginDigest = privacyDigest.ComputeSha256(
            parsed?.NormalizedValue ?? "mdgsm-owner-support-recovery-request");
        try
        {
            var now = await databaseClock.GetUtcNowAsync(cancellationToken);
            var sourceKey = Convert.ToHexString(sourceDigest);
            if (await attempts.IsSourceRateLimitedAsync(sourceKey, now, cancellationToken))
                throw new OwnerRecoveryRateLimitException();

            var requestId = Guid.CreateVersion7();
            var nonce = RandomNumberGenerator.GetBytes(OwnerOfflineRecoveryProtocol.SecretLength);
            var nonceDigest = SHA256.HashData(nonce);
            try
            {
                var installationId = Guid.CreateVersion7();
                var accountId = Guid.CreateVersion7();
                var issuedAt = now;
                var expiresAt = now.Add(OwnerOfflineRecoveryProtocol.SupportRequestLifetime);

                if (parsed is not null)
                {
                    var issued = await store.IssueSupportRequestAsync(
                        parsed.NormalizedValue, requestId, nonceDigest, cancellationToken);
                    if (issued is not null)
                    {
                        accountId = issued.AccountId;
                        installationId = issued.InstallationId;
                        issuedAt = issued.IssuedAtUtc;
                        expiresAt = issued.ExpiresAtUtc;
                    }
                }

                // Unknown/unbound names receive a syntactically valid decoy request,
                // but no matching database challenge exists for it to complete.
                var request = OwnerOfflineRecoveryProtocol.CreateSupportRequest(
                    requestId, installationId, accountId, nonce, issuedAt, expiresAt);

                await attempts.RecordAsync(
                    Convert.ToHexString(loginDigest), sourceKey, "failure", now, cancellationToken);

                return new OwnerSupportRecoveryRequestResponse(request, expiresAt);
            }
            finally
            {
                CryptographicOperations.ZeroMemory(nonce);
                CryptographicOperations.ZeroMemory(nonceDigest);
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(sourceDigest);
            CryptographicOperations.ZeroMemory(loginDigest);
        }
    }
}

public sealed class CompleteOwnerOfflineRecoveryHandler(
    IOwnerOfflineRecoveryStore store,
    IAccountStore accounts,
    IPasswordHasher passwordHasher,
    ILoginAttemptStore attempts,
    IPrivacyDigest privacyDigest,
    IDatabaseClock databaseClock)
{
    public async Task<bool> HandleAsync(
        string? username,
        string? proof,
        string? newPassword,
        string? sourceAddress,
        string? correlationId,
        IReadOnlyDictionary<string, string> trustedSupportPublicKeys,
        CancellationToken cancellationToken)
    {
        Username? parsed = null;
        try
        {
            if (!string.IsNullOrWhiteSpace(username) && username.Length <= 256)
                parsed = Username.Parse(username);
        }
        catch (Exception exception) when (exception is ArgumentException or FormatException)
        {
            return false;
        }

        if (parsed is null || string.IsNullOrEmpty(newPassword) || !PasswordPolicy.IsValid(newPassword))
            return false;

        var sourceText = string.IsNullOrWhiteSpace(sourceAddress) ? "unknown" : sourceAddress;
        byte[] sourceDigest = privacyDigest.ComputeSha256("owner-recovery:" + sourceText);
        byte[] loginDigest = privacyDigest.ComputeSha256(parsed.NormalizedValue);
        try
        {
            var now = await databaseClock.GetUtcNowAsync(cancellationToken);
            var sourceKey = Convert.ToHexString(sourceDigest);
            if (await attempts.IsSourceRateLimitedAsync(sourceKey, now, cancellationToken))
                throw new OwnerRecoveryRateLimitException();

            var existingAccount = await accounts.FindByNormalizedUsernameAsync(
                parsed.NormalizedValue, cancellationToken);
            if (existingAccount is null || !existingAccount.IsEnabled ||
                passwordHasher.Verify(existingAccount.PasswordHash, newPassword!))
            {
                await attempts.RecordAsync(
                    Convert.ToHexString(loginDigest), sourceKey, "failure", now, cancellationToken);
                return false;
            }

            var passwordHash = passwordHasher.Hash(newPassword!);
            if (string.IsNullOrWhiteSpace(passwordHash))
                throw new InvalidOperationException("The configured password hasher returned an empty recovery hash.");

            bool completed;
            if (OwnerOfflineRecoveryProtocol.TryDecodeOwnerRecoveryKey(proof, out var rawKey))
            {
                byte[]? keyDigest = null;
                try
                {
                    keyDigest = OwnerOfflineRecoveryProtocol.ComputeOwnerRecoveryKeyDigest(rawKey);
                    completed = await store.CompleteWithOfflineKeyAsync(
                        parsed.NormalizedValue,
                        keyDigest,
                        passwordHash,
                        passwordHasher.CurrentVersion,
                        BoundCorrelationId(correlationId),
                        cancellationToken);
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
                if (!OwnerOfflineRecoveryProtocol.TryVerifySupportResponse(
                        proof,
                        trustedSupportPublicKeys,
                        now,
                        out var supportProof))
                {
                    await attempts.RecordAsync(
                        Convert.ToHexString(loginDigest), sourceKey, "failure", now, cancellationToken);
                    return false;
                }

                try
                {
                    completed = await store.CompleteWithSupportAsync(
                        parsed.NormalizedValue,
                        supportProof,
                        passwordHash,
                        passwordHasher.CurrentVersion,
                        BoundCorrelationId(correlationId),
                        cancellationToken);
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
            return completed;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(sourceDigest);
            CryptographicOperations.ZeroMemory(loginDigest);
        }
    }

    private static string BoundCorrelationId(string? value) =>
        string.IsNullOrWhiteSpace(value)
            ? Guid.CreateVersion7().ToString("N")
            : value.Length <= 128 ? value : value[..128];
}

public sealed class OwnerRecoveryRateLimitException() : Exception("Owner recovery request rate limit reached.");
