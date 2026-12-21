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
    public const string ClaimDomain = "MDGSM-O46-OWNER-CLAIM-FP-V2";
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

    /// <summary>
    /// Read-only compatibility fingerprint for the Issue half of an existing
    /// email-based O-46 v1 Journal. New Issue requests always use CreateIssue (v2).
    /// </summary>
    public static string CreateLegacyEmailIssue(
        Guid installationId,
        Guid setupOperationId,
        Guid challengeRequestId,
        Guid challengeId,
        string localSid,
        string purpose,
        ReadOnlySpan<byte> verifier)
    {
        ValidateIdentifiers(installationId, setupOperationId, challengeRequestId, challengeId);
        ValidateDigest(verifier, nameof(verifier));
        ValidateSid(localSid);
        if (!string.Equals(purpose, O46PostgresRoutineExecutor.BootstrapPurpose, StringComparison.Ordinal))
            throw new ArgumentException("O-46 purpose is fixed.", nameof(purpose));

        using var buffer = new MemoryStream();
        WriteDomain(buffer, IssueDomain);
        WriteGuid(buffer, installationId);
        WriteGuid(buffer, setupOperationId);
        WriteGuid(buffer, challengeRequestId);
        WriteGuid(buffer, challengeId);
        WriteString(buffer, localSid);
        WriteString(buffer, purpose);
        WriteString(buffer, O46JournalPayload.LegacyEmailContractVersion);
        buffer.Write(verifier);
        return HashHex(buffer);
    }

    public static string CreateClaim(Guid installationId, Guid setupOperationId, Guid accountId,
        string normalizedUsername, string displayName, string phoneE164, string finalPasswordHash,
        short passwordHashVersion)
    {
        ValidateIdentifiers(installationId, setupOperationId, accountId);
        if (passwordHashVersion != O46JournalPayload.CurrentPasswordHashVersion)
            throw new ArgumentOutOfRangeException(nameof(passwordHashVersion), "Only the fixed O-46 v1 password-hash version is accepted.");

        var parsed = MDGsm.IdentityAccess.Domain.Username.Parse(normalizedUsername);
        if (!string.Equals(parsed.NormalizedValue, normalizedUsername, StringComparison.Ordinal))
            throw new ArgumentException("The username supplied to O-46 Claim must already be IdentityAccess-normalized.", nameof(normalizedUsername));
        RequireText(displayName, nameof(displayName));
        if (!MDGsm.IdentityAccess.Domain.IranianMobileNumberPolicy.IsCanonicalE164(phoneE164))
            throw new ArgumentException("The O-46 Claim mobile number must already be canonical Iranian E.164.", nameof(phoneE164));
        RequireText(finalPasswordHash, nameof(finalPasswordHash));

        // O-46 Claim Fingerprint v2 binds the canonical Owner mobile contact instead of an email address. This binds the exact persisted
        // credential/profile tuple. ChallengeId, SID, purpose and raw challenge
        // are independently verified by the fixed Claim routine and are not
        // part of this credential-payload fingerprint.
        using var buffer = new MemoryStream();
        WriteDomain(buffer, ClaimDomain);
        WriteGuid(buffer, installationId);
        WriteGuid(buffer, setupOperationId);
        WriteGuid(buffer, accountId);
        WriteString(buffer, normalizedUsername);
        WriteString(buffer, displayName);
        WriteString(buffer, phoneE164);
        WriteString(buffer, finalPasswordHash);
        Span<byte> version = stackalloc byte[sizeof(ushort)];
        BinaryPrimitives.WriteUInt16BigEndian(version, checked((ushort)passwordHashVersion));
        buffer.Write(version);
        return HashHex(buffer);
    }

    /// <summary>
    /// Read-only compatibility fingerprint for already-created O-46 v1 Journals.
    /// New Owner bootstrap operations must use CreateClaim (v2, mobile contact).
    /// </summary>
    public static string CreateLegacyEmailClaim(
        Guid installationId,
        Guid setupOperationId,
        Guid accountId,
        string normalizedUsername,
        string displayName,
        string email,
        string finalPasswordHash,
        short passwordHashVersion)
    {
        ValidateIdentifiers(installationId, setupOperationId, accountId);
        if (passwordHashVersion != O46JournalPayload.CurrentPasswordHashVersion)
            throw new ArgumentOutOfRangeException(nameof(passwordHashVersion));
        var parsed = MDGsm.IdentityAccess.Domain.Username.Parse(normalizedUsername);
        if (!string.Equals(parsed.NormalizedValue, normalizedUsername, StringComparison.Ordinal))
            throw new ArgumentException("The legacy O-46 username must already be normalized.", nameof(normalizedUsername));
        RequireText(displayName, nameof(displayName));
        if (!MDGsm.IdentityAccess.Domain.EmailAddressPolicy.IsSingleMailboxAddress(email))
            throw new ArgumentException("The legacy O-46 email must be one mailbox address.", nameof(email));
        RequireText(finalPasswordHash, nameof(finalPasswordHash));

        using var buffer = new MemoryStream();
        WriteDomain(buffer, "MDGSM-O46-OWNER-CLAIM-FP");
        WriteGuid(buffer, installationId);
        WriteGuid(buffer, setupOperationId);
        WriteGuid(buffer, accountId);
        WriteString(buffer, normalizedUsername);
        WriteString(buffer, displayName);
        WriteString(buffer, email);
        WriteString(buffer, finalPasswordHash);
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
