using System.Buffers.Binary;
using System.Security.Cryptography;
using System.Globalization;
using System.Text;

namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

/// <summary>
/// Canonical, operation-specific O-46 request fingerprints. These digests are
/// idempotency identifiers only, not authentication factors or password verifiers.
/// </summary>
public static class O46RequestFingerprint
{
    public const ushort CanonicalizationVersion = 1;
    public const string IssueDomain = "MDGSM-O46-ISSUE-FP";
    public const string ClaimDomain = "MDGSM-O46-CLAIM-REQUEST-FP";
    private static readonly UTF8Encoding StrictUtf8 = new(false, true);

    public static string CreateIssue(Guid installationId, Guid setupOperationId,
        Guid challengeRequestId, Guid challengeId, string localSid, string purpose,
        ReadOnlySpan<byte> verifier, string contractVersion)
    {
        ValidateIdentifiers(installationId, setupOperationId, challengeRequestId, challengeId);
        ValidateDigest(verifier, nameof(verifier));
        ValidateSid(localSid);
        if (!string.Equals(purpose, O46PostgresRoutineExecutor.BootstrapPurpose, StringComparison.Ordinal))
            throw new ArgumentException("O-46 purpose is fixed.", nameof(purpose));
        if (!string.Equals(contractVersion, O46JournalPayload.CurrentContractVersion, StringComparison.Ordinal))
            throw new ArgumentException("O-46 contract version is unsupported.", nameof(contractVersion));

        using var buffer = new MemoryStream();
        WriteDomain(buffer, IssueDomain);
        WriteGuid(buffer, installationId);
        WriteGuid(buffer, setupOperationId);
        WriteGuid(buffer, challengeRequestId);
        WriteGuid(buffer, challengeId);
        WriteString(buffer, localSid);
        WriteString(buffer, purpose);
        WriteString(buffer, contractVersion);
        buffer.Write(verifier);
        return HashHex(buffer);
    }

    public static string CreateClaim(Guid installationId, Guid setupOperationId, Guid challengeId,
        string localSid, string purpose, ReadOnlySpan<byte> rawChallenge, Guid accountId,
        string normalizedUsername, string displayName, string email, string finalPasswordHash,
        short passwordHashVersion, string contractVersion)
    {
        ValidateIdentifiers(installationId, setupOperationId, challengeId, accountId);
        ValidateDigest(rawChallenge, nameof(rawChallenge));
        ValidateSid(localSid);
        if (!string.Equals(purpose, O46PostgresRoutineExecutor.BootstrapPurpose, StringComparison.Ordinal))
            throw new ArgumentException("O-46 purpose is fixed.", nameof(purpose));
        if (!string.Equals(contractVersion, O46JournalPayload.CurrentContractVersion, StringComparison.Ordinal))
            throw new ArgumentException("O-46 contract version is unsupported.", nameof(contractVersion));
        if (passwordHashVersion != O46JournalPayload.CurrentPasswordHashVersion)
            throw new ArgumentOutOfRangeException(nameof(passwordHashVersion), "Only the fixed O-46 v1 password-hash version is accepted.");

        var parsed = MDGsm.IdentityAccess.Domain.Username.Parse(normalizedUsername);
        if (!string.Equals(parsed.NormalizedValue, normalizedUsername, StringComparison.Ordinal))
            throw new ArgumentException("The username supplied to O-46 Claim must already be IdentityAccess-normalized.", nameof(normalizedUsername));
        RequireText(displayName, nameof(displayName));
        RequireText(email, nameof(email));
        RequireText(finalPasswordHash, nameof(finalPasswordHash));

        // The fingerprint covers every fixed Claim routine input (except itself):
        // operation scope, challenge/session context, raw challenge, owner identity,
        // exact profile, final salted hash and versioned protocol contract.
        using var buffer = new MemoryStream();
        WriteDomain(buffer, ClaimDomain);
        WriteGuid(buffer, installationId);
        WriteGuid(buffer, setupOperationId);
        WriteGuid(buffer, challengeId);
        WriteString(buffer, localSid);
        WriteString(buffer, purpose);
        buffer.Write(rawChallenge);
        WriteGuid(buffer, accountId);
        WriteString(buffer, normalizedUsername);
        WriteString(buffer, displayName);
        WriteString(buffer, email);
        WriteString(buffer, finalPasswordHash);
        WriteString(buffer, contractVersion);
        Span<byte> version = stackalloc byte[sizeof(ushort)];
        BinaryPrimitives.WriteUInt16BigEndian(version, checked((ushort)passwordHashVersion));
        buffer.Write(version);
        return HashHex(buffer);
    }

    public static bool Matches(ReadOnlySpan<byte> actualDigest, string expectedHex)
    {
        if (actualDigest.Length != 32 || !O46JournalRecordCodec.IsSha256Hex(expectedHex))
            return false;
        var expected = Convert.FromHexString(expectedHex);
        try { return CryptographicOperations.FixedTimeEquals(actualDigest, expected); }
        finally { CryptographicOperations.ZeroMemory(expected); }
    }

    public static bool MatchesHex(string actualHex, string expectedHex)
    {
        if (!O46JournalRecordCodec.IsSha256Hex(actualHex) || !O46JournalRecordCodec.IsSha256Hex(expectedHex))
            return false;
        var actual = Convert.FromHexString(actualHex);
        try { return Matches(actual, expectedHex); }
        finally { CryptographicOperations.ZeroMemory(actual); }
    }

    private static void WriteDomain(Stream stream, string domain)
    {
        stream.Write(Encoding.ASCII.GetBytes(domain));
        Span<byte> version = stackalloc byte[sizeof(ushort)];
        BinaryPrimitives.WriteUInt16BigEndian(version, CanonicalizationVersion);
        stream.Write(version);
    }

    private static void WriteGuid(Stream stream, Guid value)
    {
        if (value == Guid.Empty) throw new ArgumentException("O-46 fingerprint identifiers cannot be empty.", nameof(value));
        // RFC 4122/network octet order, independent of Guid's mixed-endian byte layout.
        var bytes = Convert.FromHexString(value.ToString("N"));
        stream.Write(bytes);
        CryptographicOperations.ZeroMemory(bytes);
    }

    private static void WriteString(Stream stream, string value)
    {
        RequireText(value, nameof(value));
        var bytes = StrictUtf8.GetBytes(value);
        try
        {
            Span<byte> length = stackalloc byte[sizeof(uint)];
            BinaryPrimitives.WriteUInt32BigEndian(length, checked((uint)bytes.Length));
            stream.Write(length);
            stream.Write(bytes);
        }
        finally { CryptographicOperations.ZeroMemory(bytes); }
    }

    private static string HashHex(MemoryStream buffer)
    {
        var payload = buffer.ToArray();
        try { return Convert.ToHexString(SHA256.HashData(payload)).ToLowerInvariant(); }
        finally { CryptographicOperations.ZeroMemory(payload); }
    }

    private static void ValidateIdentifiers(params Guid[] values)
    {
        if (values.Any(value => value == Guid.Empty)) throw new ArgumentException("O-46 fingerprint identifiers cannot be empty.");
    }

    private static void ValidateDigest(ReadOnlySpan<byte> digest, string name)
    {
        if (digest.Length != 32) throw new ArgumentException("O-46 verifier must be exactly 32 bytes.", name);
    }

    private static void ValidateSid(string sid)
    {
        if (string.IsNullOrWhiteSpace(sid) || sid.Length > 184 ||
            !sid.StartsWith("S-1-5-", StringComparison.Ordinal))
            throw new ArgumentException("O-46 requires a canonical Windows SID.", nameof(sid));

        var parts = sid.Split('-');
        if (parts.Length is < 4 or > 18 || parts[0] != "S" || parts[1] != "1" || parts[2] != "5")
            throw new ArgumentException("O-46 requires a canonical Windows SID.", nameof(sid));

        // SECURITY_AUTHORITY_NT (5) with one to fifteen decimal sub-authorities.
        // Reformatting each numeric component rejects signs, whitespace and leading-zero aliases.
        for (var index = 3; index < parts.Length; index++)
        {
            if (!uint.TryParse(parts[index], NumberStyles.None, CultureInfo.InvariantCulture, out var value) ||
                !string.Equals(value.ToString(CultureInfo.InvariantCulture), parts[index], StringComparison.Ordinal))
                throw new ArgumentException("O-46 requires a canonical Windows SID.", nameof(sid));
        }
    }

    private static void RequireText(string value, string name)
    {
        if (string.IsNullOrEmpty(value)) throw new ArgumentException("O-46 fingerprint text fields cannot be empty.", name);
    }
}
