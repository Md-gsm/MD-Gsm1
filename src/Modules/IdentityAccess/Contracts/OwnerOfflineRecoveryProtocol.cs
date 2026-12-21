using System.Linq;
using System.Security.Cryptography;
using System.Text;

namespace MDGsm.IdentityAccess.Contracts;

/// <summary>
/// Wire formats shared by the Desktop client, API and offline Support Recovery tool.
/// This class contains no secrets; the support private signing key is never part of
/// this assembly or the customer package.
/// </summary>
public static class OwnerOfflineRecoveryProtocol
{
    public const string OwnerKeyPrefix = "MDG-OWNER-KEY-1.";
    public const string SupportRequestPrefix = "MDG-SUPPORT-REQUEST-1.";
    public const string SupportResponsePrefix = "MDG-SUPPORT-RESPONSE-1.";
    public const string SupportPurpose = "OWNER_PASSWORD_RESET";
    public const int SecretLength = 32;
    public static readonly TimeSpan SupportRequestLifetime = TimeSpan.FromHours(24);

    public static string GenerateOwnerRecoveryKey()
    {
        var secret = RandomNumberGenerator.GetBytes(SecretLength);
        try
        {
            return OwnerKeyPrefix + Base64UrlEncode(secret);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(secret);
        }
    }

    public static bool TryDecodeOwnerRecoveryKey(string? value, out byte[] secret)
    {
        secret = Array.Empty<byte>();
        if (string.IsNullOrWhiteSpace(value))
            return false;

        var normalized = value.Trim();
        if (!normalized.StartsWith(OwnerKeyPrefix, StringComparison.Ordinal))
            return false;

        var encoded = normalized[OwnerKeyPrefix.Length..];
        if (encoded.Length != 43 || !IsBase64Url(encoded))
            return false;

        try
        {
            var decoded = Base64UrlDecode(encoded);
            if (decoded.Length != SecretLength ||
                !string.Equals(Base64UrlEncode(decoded), encoded, StringComparison.Ordinal))
            {
                CryptographicOperations.ZeroMemory(decoded);
                return false;
            }

            secret = decoded;
            return true;
        }
        catch (FormatException)
        {
            return false;
        }
    }

    public static byte[] ComputeOwnerRecoveryKeyDigest(ReadOnlySpan<byte> secret)
    {
        if (secret.Length != SecretLength)
            throw new ArgumentException("The Owner recovery key must contain exactly 256 bits.", nameof(secret));
        return SHA256.HashData(secret);
    }

    public static string CreateSupportRequest(
        Guid requestId,
        Guid installationId,
        Guid accountId,
        ReadOnlySpan<byte> nonce,
        DateTimeOffset issuedAtUtc,
        DateTimeOffset expiresAtUtc)
    {
        if (requestId == Guid.Empty || installationId == Guid.Empty || accountId == Guid.Empty)
            throw new ArgumentException("Support recovery identifiers must be non-empty.");
        if (nonce.Length != SecretLength)
            throw new ArgumentException("The support request nonce must contain exactly 256 bits.", nameof(nonce));
        if (issuedAtUtc.Offset != TimeSpan.Zero || expiresAtUtc.Offset != TimeSpan.Zero ||
            expiresAtUtc <= issuedAtUtc || expiresAtUtc - issuedAtUtc > SupportRequestLifetime)
            throw new ArgumentException("The support recovery request lifetime is invalid.");

        var payload = string.Join('|',
            "MDGSRQ1",
            requestId.ToString("N"),
            installationId.ToString("N"),
            accountId.ToString("N"),
            Base64UrlEncode(nonce),
            issuedAtUtc.ToUnixTimeSeconds().ToString(System.Globalization.CultureInfo.InvariantCulture),
            expiresAtUtc.ToUnixTimeSeconds().ToString(System.Globalization.CultureInfo.InvariantCulture),
            SupportPurpose);
        return SupportRequestPrefix + Base64UrlEncode(Encoding.ASCII.GetBytes(payload));
    }

    public static bool TryParseSupportRequest(
        string? requestText,
        DateTimeOffset nowUtc,
        out SupportRecoveryRequest request)
    {
        request = default!;
        if (string.IsNullOrWhiteSpace(requestText) ||
            nowUtc.Offset != TimeSpan.Zero ||
            !requestText.StartsWith(SupportRequestPrefix, StringComparison.Ordinal))
            return false;

        var encodedPayload = requestText[SupportRequestPrefix.Length..].Trim();
        if (encodedPayload.Length is < 80 or > 1024 || !IsBase64Url(encodedPayload))
            return false;

        byte[] payloadBytes;
        try
        {
            payloadBytes = Base64UrlDecode(encodedPayload);
        }
        catch (FormatException)
        {
            return false;
        }

        try
        {
            // Reject non-canonical Base64Url encodings. Without this round-trip
            // check, changing only unused padding bits in the final character can
            // produce a different request string that decodes to the same payload.
            if (!string.Equals(Base64UrlEncode(payloadBytes), encodedPayload, StringComparison.Ordinal) ||
                payloadBytes.Any(value => value is < 0x20 or > 0x7e))
                return false;

            var fields = Encoding.ASCII.GetString(payloadBytes).Split('|');
            if (fields.Length != 8 || fields[0] != "MDGSRQ1" || fields[7] != SupportPurpose ||
                !Guid.TryParseExact(fields[1], "N", out var requestId) || requestId == Guid.Empty ||
                !Guid.TryParseExact(fields[2], "N", out var installationId) || installationId == Guid.Empty ||
                !Guid.TryParseExact(fields[3], "N", out var accountId) || accountId == Guid.Empty ||
                !TryUnixSeconds(fields[5], out var issuedAt) ||
                !TryUnixSeconds(fields[6], out var expiresAt) ||
                !TryDecodeNonce(fields[4], out var nonce))
                return false;

            if (expiresAt <= issuedAt ||
                expiresAt - issuedAt > SupportRequestLifetime ||
                issuedAt > nowUtc.AddMinutes(2) ||
                expiresAt <= nowUtc)
            {
                CryptographicOperations.ZeroMemory(nonce);
                return false;
            }

            request = new SupportRecoveryRequest(
                requestId, installationId, accountId, nonce, issuedAt, expiresAt, encodedPayload);
            return true;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(payloadBytes);
        }
    }

    public static string CreateSupportResponse(
        string requestText,
        string keyId,
        string caseId,
        ECDsa signingKey,
        DateTimeOffset nowUtc)
    {
        ArgumentNullException.ThrowIfNull(signingKey);
        if (!IsKeyId(keyId))
            throw new ArgumentException("The support key identifier is invalid.", nameof(keyId));
        if (!IsCaseId(caseId))
            throw new ArgumentException("A short support case identifier is required.", nameof(caseId));
        if (!TryParseSupportRequest(requestText, nowUtc, out var parsedRequest))
            throw new ArgumentException("The support request is malformed, expired or outside the supported lifetime.", nameof(requestText));

        try
        {
            var encodedPayload = requestText.Trim()[SupportRequestPrefix.Length..];
            var encodedCaseId = Base64UrlEncode(Encoding.ASCII.GetBytes(caseId));
            var signingText = CreateSigningText(keyId, encodedPayload, encodedCaseId);
            var signature = signingKey.SignData(Encoding.ASCII.GetBytes(signingText), HashAlgorithmName.SHA256);
            try
            {
                return string.Join('.',
                    SupportResponsePrefix[..^1],
                    keyId,
                    encodedPayload,
                    encodedCaseId,
                    Base64UrlEncode(signature));
            }
            finally
            {
                CryptographicOperations.ZeroMemory(signature);
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(parsedRequest.Nonce);
        }
    }

    public static bool TryVerifySupportResponse(
        string? responseText,
        IReadOnlyDictionary<string, string> trustedPublicKeys,
        DateTimeOffset nowUtc,
        out VerifiedSupportRecoveryProof proof)
    {
        proof = default!;
        if (string.IsNullOrWhiteSpace(responseText) ||
            trustedPublicKeys is null ||
            trustedPublicKeys.Count == 0 ||
            nowUtc.Offset != TimeSpan.Zero)
            return false;

        var parts = responseText.Trim().Split('.');
        if (parts.Length != 5 ||
            parts[0] != SupportResponsePrefix[..^1] ||
            !IsKeyId(parts[1]) ||
            !IsBase64Url(parts[2]) ||
            !IsBase64Url(parts[3]) ||
            !IsBase64Url(parts[4]) ||
            !trustedPublicKeys.TryGetValue(parts[1], out var publicKeyText))
            return false;

        if (!TryParseSupportRequest(
                SupportRequestPrefix + parts[2], nowUtc, out var request))
            return false;

        byte[]? publicKey = null;
        byte[]? signature = null;
        byte[]? caseBytes = null;
        try
        {
            publicKey = Convert.FromBase64String(publicKeyText);
            signature = Base64UrlDecode(parts[4]);
            caseBytes = Base64UrlDecode(parts[3]);
            if (signature.Length is < 64 or > 80 ||
                caseBytes.Length is < 3 or > 64 ||
                caseBytes.Any(value => value is < 0x21 or > 0x7e))
                return false;

            var caseId = Encoding.ASCII.GetString(caseBytes);
            if (!IsCaseId(caseId))
                return false;

            using var verifier = ECDsa.Create();
            verifier.ImportSubjectPublicKeyInfo(publicKey, out var bytesRead);
            if (bytesRead != publicKey.Length)
                return false;

            var signingText = CreateSigningText(parts[1], parts[2], parts[3]);
            if (!verifier.VerifyData(
                    Encoding.ASCII.GetBytes(signingText),
                    signature,
                    HashAlgorithmName.SHA256))
                return false;

            var nonceDigest = SHA256.HashData(request.Nonce);
            proof = new VerifiedSupportRecoveryProof(
                request.RequestId,
                request.InstallationId,
                request.AccountId,
                nonceDigest,
                caseId,
                request.ExpiresAtUtc,
                parts[1]);
            return true;
        }
        catch (CryptographicException)
        {
            return false;
        }
        catch (FormatException)
        {
            return false;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(request.Nonce);
            if (publicKey is not null) CryptographicOperations.ZeroMemory(publicKey);
            if (signature is not null) CryptographicOperations.ZeroMemory(signature);
            if (caseBytes is not null) CryptographicOperations.ZeroMemory(caseBytes);
        }
    }

    private static string CreateSigningText(string keyId, string encodedPayload, string encodedCaseId) =>
        string.Join('\n', "MDGSR1", keyId, encodedPayload, encodedCaseId);

    private static bool TryDecodeNonce(string encoded, out byte[] nonce)
    {
        nonce = Array.Empty<byte>();
        if (encoded.Length != 43 || !IsBase64Url(encoded))
            return false;
        try
        {
            var value = Base64UrlDecode(encoded);
            if (value.Length != SecretLength)
            {
                CryptographicOperations.ZeroMemory(value);
                return false;
            }
            nonce = value;
            return true;
        }
        catch (FormatException)
        {
            return false;
        }
    }

    private static bool TryUnixSeconds(string value, out DateTimeOffset result)
    {
        result = default;
        if (!long.TryParse(value, System.Globalization.NumberStyles.None,
                System.Globalization.CultureInfo.InvariantCulture, out var seconds))
            return false;
        try { result = DateTimeOffset.FromUnixTimeSeconds(seconds); return true; }
        catch (ArgumentOutOfRangeException) { return false; }
    }

    private static bool IsKeyId(string value) =>
        value.Length is >= 1 and <= 32 &&
        value.All(character => character is >= 'A' and <= 'Z' or >= '0' and <= '9' or '-' or '_');

    private static bool IsCaseId(string value) =>
        value.Length is >= 3 and <= 64 &&
        value.All(character => character is >= 'A' and <= 'Z' or >= 'a' and <= 'z' or
            >= '0' and <= '9' or '-' or '_' or '/');

    private static bool IsBase64Url(string value) =>
        value.Length > 0 &&
        value.All(character => character is >= 'A' and <= 'Z' or >= 'a' and <= 'z' or
            >= '0' and <= '9' or '-' or '_');

    private static string Base64UrlEncode(ReadOnlySpan<byte> value) =>
        Convert.ToBase64String(value).TrimEnd('=').Replace('+', '-').Replace('/', '_');

    private static byte[] Base64UrlDecode(string value) =>
        Convert.FromBase64String(value.Replace('-', '+').Replace('_', '/') +
            new string('=', (4 - value.Length % 4) % 4));
}

public sealed record SupportRecoveryRequest(
    Guid RequestId,
    Guid InstallationId,
    Guid AccountId,
    byte[] Nonce,
    DateTimeOffset IssuedAtUtc,
    DateTimeOffset ExpiresAtUtc,
    string EncodedPayload);

public sealed record VerifiedSupportRecoveryProof(
    Guid RequestId,
    Guid InstallationId,
    Guid AccountId,
    byte[] NonceDigest,
    string CaseId,
    DateTimeOffset ExpiresAtUtc,
    string KeyId);
