using System.Net.Mail;
using System.Security.Cryptography;
using MDGsm.IdentityAccess.Domain;

namespace MDGsm.IdentityAccess.Application;

public sealed record PasswordRecoveryRequest(string Username);
public sealed record CompletePasswordRecoveryRequest(string Username, string RecoveryCode, string NewPassword);

/// <summary>
/// Sends an opaque, one-time email challenge only to the email address already
/// stored for the immutable Product Owner account. The caller cannot provide
/// or change the recovery destination.
/// </summary>
public sealed class RequestPasswordRecoveryHandler(
    IIdentityAccessUnitOfWork unitOfWork,
    IAccountStore accounts,
    IRecoveryContactStore contacts,
    IRecoveryStore recoveryStore,
    IProductOwnerBindingLookup ownerBindingLookup,
    IRecoveryCodeDigest recoveryCodeDigest,
    IRecoveryEmailSender emailSender,
    IAuditWriter audit,
    IDatabaseClock databaseClock)
{
    private const string Channel = "email";
    private static readonly TimeSpan ChallengeLifetime = TimeSpan.FromMinutes(10);

    public async Task HandleAsync(
        string username,
        byte[] sourceDigest,
        string correlationId,
        CancellationToken cancellationToken)
    {
        if (!emailSender.IsAvailable || !recoveryCodeDigest.IsAvailable ||
            sourceDigest is not { Length: 32 } ||
            string.IsNullOrWhiteSpace(username) || username.Length > 256)
            return;

        PendingRecoveryDelivery? pending = null;
        pending = await unitOfWork.ExecuteAsync(async token =>
            {
                Username parsed;
                try { parsed = Username.Parse(username); }
                catch (Exception exception) when (exception is FormatException or ArgumentNullException)
                {
                    return null;
                }

                var account = await accounts.FindByNormalizedUsernameAsync(parsed.NormalizedValue, token);
                if (account is null || !account.IsEnabled)
                    return null;

                ProductOwnerBindingLookupStatus bindingStatus;
                try
                {
                    bindingStatus = await ownerBindingLookup.GetStatusAsync(account.Id, token);
                }
                catch (Exception exception) when (exception is not OperationCanceledException)
                {
                    _ = exception;
                    return null;
                }

                // Email self-service recovery is specifically for the bound
                // Product Owner. It never becomes an alternate employee reset.
                if (bindingStatus != ProductOwnerBindingLookupStatus.BoundOwner)
                    return null;

                var email = await contacts.FindEmailAddressAsync(account.Id, token);
                if (!IsSingleMailboxAddress(email))
                    return null;

                var now = await databaseClock.GetUtcNowAsync(token);
                var rawCode = RandomNumberGenerator.GetBytes(32);
                var digest = recoveryCodeDigest.ComputeCodeDigest(rawCode);
                var expiresAt = now.Add(ChallengeLifetime);

                try
                {
                    var inserted = await recoveryStore.TryCreateChallengeAsync(
                        account.Id, digest, sourceDigest, Channel, expiresAt, now, token);
                    if (!inserted)
                    {
                        CryptographicOperations.ZeroMemory(rawCode);
                        CryptographicOperations.ZeroMemory(digest);
                        return null;
                    }

                    await audit.AppendAsync(
                        "identity.recovery.requested",
                        null,
                        account.Id,
                        "challenge_created",
                        correlationId,
                        token);

                    return new PendingRecoveryDelivery(
                        account.Id, email!, Base64UrlEncode(rawCode), rawCode, digest, expiresAt);
                }
                catch
                {
                    CryptographicOperations.ZeroMemory(rawCode);
                    CryptographicOperations.ZeroMemory(digest);
                    throw;
                }
            }, cancellationToken);

        if (pending is null)
            return;

        var delivered = false;
        try
        {
            try
            {
                await emailSender.SendOwnerRecoveryCodeAsync(
                    pending.Email, pending.Code, pending.ExpiresAtUtc, cancellationToken);
                delivered = true;
            }
            catch (Exception exception) when (exception is not OperationCanceledException)
            {
                // Keep the public response indistinguishable from an unknown
                // username. The challenge is revoked in the finally block.
            }
        }
        finally
        {
            try
            {
                if (!delivered)
                {
                    try
                    {
                        await unitOfWork.ExecuteAsync(async token =>
                        {
                            var now = await databaseClock.GetUtcNowAsync(token);
                            await recoveryStore.ConsumeChallengeAsync(
                                pending.AccountId, pending.Digest, Channel, now, token);
                            await audit.AppendAsync(
                                "identity.recovery.delivery_failed",
                                null,
                                pending.AccountId,
                                "challenge_revoked",
                                correlationId,
                                token);
                            return true;
                        }, CancellationToken.None);
                    }
                    catch (Exception exception) when (exception is not OperationCanceledException)
                    {
                        _ = exception;
                        // Failure to revoke is contained by the short expiry and
                        // one-time verifier; no challenge material is logged.
                    }
                }
            }
            finally
            {
                CryptographicOperations.ZeroMemory(pending.RawCode);
                CryptographicOperations.ZeroMemory(pending.Digest);
            }
        }
    }

    private static bool IsSingleMailboxAddress(string? value)
    {
        if (string.IsNullOrWhiteSpace(value) || value.Length > 320 ||
            value.Contains('\r') || value.Contains('\n'))
            return false;

        try
        {
            var parsed = new MailAddress(value);
            return string.Equals(parsed.Address, value, StringComparison.OrdinalIgnoreCase);
        }
        catch (FormatException)
        {
            return false;
        }
    }

    internal static string Base64UrlEncode(ReadOnlySpan<byte> value) =>
        Convert.ToBase64String(value).TrimEnd('=').Replace('+', '-').Replace('/', '_');

    private sealed record PendingRecoveryDelivery(
        AccountId AccountId,
        string Email,
        string Code,
        byte[] RawCode,
        byte[] Digest,
        DateTimeOffset ExpiresAtUtc);
}

/// <summary>
/// Completes recovery for the existing immutable Product Owner account. The
/// challenge consume, password change, session revocation and audit append all
/// share one IdentityAccess unit of work.
/// </summary>
public sealed class CompletePasswordRecoveryHandler(
    IIdentityAccessUnitOfWork unitOfWork,
    IAccountStore accounts,
    IRecoveryStore recoveryStore,
    IProductOwnerBindingLookup ownerBindingLookup,
    IRecoveryCodeDigest recoveryCodeDigest,
    IPasswordHasher passwordHasher,
    ISessionStore sessions,
    IAuditWriter audit,
    IDatabaseClock databaseClock)
{
    private const string Channel = "email";

    public async Task<bool> HandleAsync(
        string username,
        string recoveryCode,
        string newPassword,
        byte[] sourceDigest,
        string correlationId,
        CancellationToken cancellationToken)
    {
        if (!recoveryCodeDigest.IsAvailable ||
            sourceDigest is not { Length: 32 } ||
            !PasswordPolicy.IsValid(newPassword) ||
            string.IsNullOrWhiteSpace(username) || username.Length > 256 ||
            !TryDecodeRecoveryCode(recoveryCode, out var rawCode))
            return false;

        byte[]? digest = null;
        try
        {
            digest = recoveryCodeDigest.ComputeCodeDigest(rawCode);
            return await unitOfWork.ExecuteAsync(async token =>
            {
                Username parsed;
                try { parsed = Username.Parse(username); }
                catch (Exception exception) when (exception is FormatException or ArgumentNullException)
                {
                    return false;
                }

                var account = await accounts.FindByNormalizedUsernameAsync(parsed.NormalizedValue, token);
                if (account is null || !account.IsEnabled)
                    return false;

                ProductOwnerBindingLookupStatus bindingStatus;
                try
                {
                    bindingStatus = await ownerBindingLookup.GetStatusAsync(account.Id, token);
                }
                catch (Exception exception) when (exception is not OperationCanceledException)
                {
                    _ = exception;
                    return false;
                }

                if (bindingStatus != ProductOwnerBindingLookupStatus.BoundOwner)
                    return false;

                // Reject password reuse before consuming the challenge.
                if (passwordHasher.Verify(account.PasswordHash, newPassword))
                    return false;

                var now = await databaseClock.GetUtcNowAsync(token);
                if (!await recoveryStore.TryConsumeChallengeAsync(
                        account.Id, digest, sourceDigest, Channel, now, token))
                    return false;

                var newHash = passwordHasher.Hash(newPassword);
                if (string.IsNullOrWhiteSpace(newHash))
                    throw new InvalidOperationException("The configured password hasher returned an empty recovery hash.");

                account.ChangePassword(newHash, passwordHasher.CurrentVersion);
                await accounts.SaveAsync(account, token);
                await sessions.RevokeAllForAccountAsync(
                    account.Id, now, "owner_email_recovery", token);
                await audit.AppendAsync(
                    "identity.password.recovered",
                    account.Id,
                    account.Id,
                    "success",
                    correlationId,
                    token);
                return true;
            }, cancellationToken);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(rawCode);
            if (digest is not null)
                CryptographicOperations.ZeroMemory(digest);
        }
    }

    private static bool TryDecodeRecoveryCode(string? value, out byte[] rawCode)
    {
        rawCode = Array.Empty<byte>();
        if (value is not { Length: 43 })
            return false;

        foreach (var character in value)
        {
            if (!(character is >= 'A' and <= 'Z' or >= 'a' and <= 'z' or
                  >= '0' and <= '9' or '-' or '_'))
                return false;
        }

        try
        {
            var base64 = value.Replace('-', '+').Replace('_', '/') + "=";
            var decoded = Convert.FromBase64String(base64);
            if (decoded.Length != 32 ||
                !string.Equals(
                    RequestPasswordRecoveryHandler.Base64UrlEncode(decoded),
                    value,
                    StringComparison.Ordinal))
            {
                CryptographicOperations.ZeroMemory(decoded);
                return false;
            }

            rawCode = decoded;
            return true;
        }
        catch (FormatException)
        {
            return false;
        }
    }
}
