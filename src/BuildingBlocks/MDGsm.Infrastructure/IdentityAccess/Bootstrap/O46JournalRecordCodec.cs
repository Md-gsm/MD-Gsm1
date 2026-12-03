using System.Buffers.Binary;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

public interface IO46JournalProtector
{
    byte[] Protect(ReadOnlySpan<byte> plaintext, ReadOnlySpan<byte> associatedData);
    byte[] Unprotect(ReadOnlySpan<byte> protectedEnvelope, ReadOnlySpan<byte> expectedAssociatedData);
}

public enum O46BootstrapJournalPhase
{
    PreparedForIssue = 1,
    Issued = 2,
    PreparedForClaim = 3,
    Claimed = 4
}

/// <summary>
/// Complete owner-bootstrap state stored only inside the protected Journal
/// envelope. The password itself is never persisted; only the final versioned
/// password hash and its encoded parameters are retained for exact Claim replay.
/// </summary>
public sealed record O46JournalPayload(
    Guid InstallationId,
    Guid SetupOperationId,
    Guid ChallengeRequestId,
    Guid ChallengeId,
    string ContractVersion,
    string Purpose,
    byte[] RawChallenge,
    byte[] ChallengeVerifier,
    string IssueRequestFingerprint,
    string ClaimRequestFingerprint,
    Guid AccountId,
    string Username,
    string PasswordHash,
    short PasswordHashVersion,
    string DisplayName,
    string Email,
    WindowsLogonSessionBinding ClientBinding,
    O46BootstrapJournalPhase Phase,
    Guid? ReceiptId)
{
    public const string CurrentContractVersion = "O46-OWNER-BOOTSTRAP-V1";
    public const string CurrentPurpose = "OWNER_BOOTSTRAP";
    public const short CurrentPasswordHashVersion = 1;

    [JsonIgnore]
    public string RequestFingerprint => Phase switch
    {
        O46BootstrapJournalPhase.PreparedForIssue or O46BootstrapJournalPhase.Issued => IssueRequestFingerprint,
        O46BootstrapJournalPhase.PreparedForClaim or O46BootstrapJournalPhase.Claimed => ClaimRequestFingerprint,
        _ => throw new InvalidDataException("The O-46 Journal phase has no request fingerprint.")
    };

    public void Validate()
    {
        if (InstallationId == Guid.Empty || SetupOperationId == Guid.Empty ||
            ChallengeRequestId == Guid.Empty || ChallengeId == Guid.Empty || AccountId == Guid.Empty)
            throw new InvalidDataException("The O-46 Journal payload has an empty immutable identifier.");

        if (!string.Equals(ContractVersion, CurrentContractVersion, StringComparison.Ordinal) ||
            !string.Equals(Purpose, CurrentPurpose, StringComparison.Ordinal))
            throw new InvalidDataException("The O-46 Journal payload contract version or purpose is not supported.");

        if (RawChallenge is null || RawChallenge.Length != 32 ||
            ChallengeVerifier is null || ChallengeVerifier.Length != 32 ||
            !O46JournalRecordCodec.IsSha256Hex(IssueRequestFingerprint) ||
            !O46JournalRecordCodec.IsSha256Hex(ClaimRequestFingerprint))
            throw new InvalidDataException("The O-46 Journal challenge or operation-specific request-fingerprint material is malformed.");

        if (PasswordHashVersion != CurrentPasswordHashVersion)
            throw new InvalidDataException("The O-46 Journal password-hash version is not supported by the fixed v1 Claim contract.");

        if (string.IsNullOrWhiteSpace(Username) ||
            string.IsNullOrWhiteSpace(PasswordHash) ||
            string.IsNullOrWhiteSpace(DisplayName) ||
            string.IsNullOrWhiteSpace(Email))
            throw new InvalidDataException("The O-46 Journal owner profile or final password hash is incomplete.");

        ClientBinding.Validate();

        var expectedIssueFingerprint = O46RequestFingerprint.CreateIssue(
            InstallationId, SetupOperationId, ChallengeRequestId, ChallengeId,
            ClientBinding.UserSid, Purpose, ChallengeVerifier, ContractVersion);
        if (!O46RequestFingerprint.MatchesHex(IssueRequestFingerprint, expectedIssueFingerprint))
            throw new InvalidDataException("The O-46 Journal Issue fingerprint does not match its immutable request inputs.");

        var expectedClaimFingerprint = O46RequestFingerprint.CreateClaim(
            InstallationId, SetupOperationId, ChallengeId, ClientBinding.UserSid, Purpose,
            RawChallenge, AccountId, Username, DisplayName, Email, PasswordHash,
            PasswordHashVersion, ContractVersion);
        if (!O46RequestFingerprint.MatchesHex(ClaimRequestFingerprint, expectedClaimFingerprint))
            throw new InvalidDataException("The O-46 Journal Claim fingerprint does not match its complete immutable request inputs.");

        if (!Enum.IsDefined(Phase))
            throw new InvalidDataException("The O-46 Journal business phase is invalid.");

        if (Phase == O46BootstrapJournalPhase.Claimed && (ReceiptId is null || ReceiptId == Guid.Empty))
            throw new InvalidDataException("A claimed O-46 Journal record must include a valid immutable receipt.");
        if (Phase != O46BootstrapJournalPhase.Claimed && ReceiptId is not null)
            throw new InvalidDataException("A pre-Claim O-46 Journal record cannot contain a receipt.");
    }
}

public sealed record O46ProtectedJournalRecord(
    O46JournalRecord Metadata,
    byte[] ProtectedPayload);

public sealed record O46DecodedJournalRecord(
    O46JournalRecord Metadata,
    O46JournalPayload Payload);

/// <summary>
/// Binds the clear Journal index fields to the encrypted/signed payload. The
/// associated-data bytes include installation, sequence, record state,
/// SetupOperationId, request fingerprint and previous-record hash. The record
/// hash covers both those bytes and the complete authenticated envelope.
/// </summary>
public sealed class O46JournalRecordCodec(IO46JournalProtector protector)
{
    private static readonly byte[] Magic = Encoding.ASCII.GetBytes("MDGSM-O46-JRN-V2");
    private const int FormatVersion = 2;
    private const int MaximumProtectedRecordBytes = 3 * 1024 * 1024;
    private const int MaximumPlaintextRecordBytes = 2 * 1024 * 1024;

    private static readonly JsonSerializerOptions SerializerOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow,
        MaxDepth = 16
    };

    /// <summary>
    /// Serializes the untrusted metadata and authenticated envelope for durable
    /// storage. AuthenticationVerified is never persisted as trusted state;
    /// every read must pass through Unprotect before classification.
    /// </summary>
    public byte[] SerializeProtectedRecord(O46ProtectedJournalRecord record)
    {
        ArgumentNullException.ThrowIfNull(record);
        ArgumentNullException.ThrowIfNull(record.Metadata);
        ArgumentNullException.ThrowIfNull(record.ProtectedPayload);

        if (record.ProtectedPayload.Length is < 1 or > MaximumProtectedRecordBytes)
            throw new InvalidDataException("The O-46 protected Journal record exceeds its fixed size limit.");

        var normalized = record with
        {
            Metadata = record.Metadata with { AuthenticationVerified = false }
        };
        return JsonSerializer.SerializeToUtf8Bytes(normalized, SerializerOptions);
    }

    /// <summary>
    /// Deserializes an on-disk record as untrusted. Call Unprotect to verify its
    /// record hash, signature, AEAD tag, associated data and payload metadata.
    /// </summary>
    public O46ProtectedJournalRecord DeserializeProtectedRecord(ReadOnlySpan<byte> bytes)
    {
        if (bytes.Length is < 1 or > 5 * 1024 * 1024)
            throw new InvalidDataException("The O-46 serialized Journal record length is invalid.");

        O46ProtectedJournalRecord record;
        try
        {
            record = JsonSerializer.Deserialize<O46ProtectedJournalRecord>(bytes, SerializerOptions)
                ?? throw new InvalidDataException("The O-46 serialized Journal record is empty.");
        }
        catch (JsonException exception)
        {
            throw new InvalidDataException("The O-46 serialized Journal record is malformed.", exception);
        }

        if (record.Metadata is null || record.ProtectedPayload is null ||
            record.ProtectedPayload.Length is < 1 or > MaximumProtectedRecordBytes)
            throw new InvalidDataException("The O-46 serialized Journal record is incomplete.");

        return record with
        {
            Metadata = record.Metadata with { AuthenticationVerified = false }
        };
    }

    public O46ProtectedJournalRecord Protect(
        long sequence,
        O46JournalRecordState state,
        string previousRecordHash,
        O46JournalPayload payload)
    {
        ArgumentNullException.ThrowIfNull(payload);
        payload.Validate();

        if (sequence < 0 ||
            !IsSha256Hex(previousRecordHash) ||
            !Enum.IsDefined(state))
            throw new ArgumentOutOfRangeException(nameof(sequence),
                "The O-46 Journal sequence, state, or previous-record hash is invalid.");

        var fingerprintBytes = Convert.FromHexString(payload.RequestFingerprint);
        var previousHashBytes = Convert.FromHexString(previousRecordHash);
        var associatedData = BuildAssociatedData(
            payload.InstallationId,
            sequence,
            state,
            payload.SetupOperationId,
            fingerprintBytes,
            previousHashBytes);

        byte[]? plaintext = null;
        byte[]? protectedPayload = null;
        try
        {
            plaintext = JsonSerializer.SerializeToUtf8Bytes(payload, SerializerOptions);
            if (plaintext.Length is < 1 or > MaximumPlaintextRecordBytes)
                throw new InvalidDataException("The O-46 Journal plaintext record exceeds its fixed size limit.");

            protectedPayload = protector.Protect(plaintext, associatedData);
            if (protectedPayload.Length is < 1 or > MaximumProtectedRecordBytes)
                throw new InvalidDataException("The O-46 protected Journal record exceeds its fixed size limit.");

            var recordHash = ComputeRecordHash(associatedData, protectedPayload);
            var metadata = new O46JournalRecord(
                payload.InstallationId,
                sequence,
                state,
                recordHash,
                previousRecordHash,
                payload.SetupOperationId,
                payload.RequestFingerprint,
                AuthenticationVerified: false);

            var result = new O46ProtectedJournalRecord(metadata, protectedPayload);
            protectedPayload = null;
            return result;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(fingerprintBytes);
            CryptographicOperations.ZeroMemory(previousHashBytes);
            CryptographicOperations.ZeroMemory(associatedData);
            if (plaintext is not null) CryptographicOperations.ZeroMemory(plaintext);
            if (protectedPayload is not null) CryptographicOperations.ZeroMemory(protectedPayload);
        }
    }

    /// <summary>
    /// Returns metadata as authenticated only after the record hash, provider
    /// signature/AEAD tag, associated data, payload identifiers and request
    /// fingerprint all verify. A caller must not set AuthenticationVerified
    /// directly from file metadata.
    /// </summary>
    public O46DecodedJournalRecord Unprotect(O46ProtectedJournalRecord record)
    {
        ArgumentNullException.ThrowIfNull(record);
        ArgumentNullException.ThrowIfNull(record.Metadata);
        ArgumentNullException.ThrowIfNull(record.ProtectedPayload);

        var metadata = record.Metadata;
        if (metadata.Sequence < 0 ||
            metadata.InstallationId == Guid.Empty ||
            metadata.SetupOperationId == Guid.Empty ||
            !IsSha256Hex(metadata.RecordHash) ||
            !IsSha256Hex(metadata.PreviousRecordHash) ||
            !IsSha256Hex(metadata.RequestFingerprint) ||
            !Enum.IsDefined(metadata.State) ||
            record.ProtectedPayload.Length is < 1 or > MaximumProtectedRecordBytes)
            throw new InvalidDataException("The O-46 Journal metadata is malformed.");

        var fingerprintBytes = Convert.FromHexString(metadata.RequestFingerprint);
        var previousHashBytes = Convert.FromHexString(metadata.PreviousRecordHash);
        var associatedData = BuildAssociatedData(
            metadata.InstallationId,
            metadata.Sequence,
            metadata.State,
            metadata.SetupOperationId,
            fingerprintBytes,
            previousHashBytes);

        byte[]? protectedHash = null;
        byte[]? expectedHash = null;
        byte[]? plaintext = null;
        try
        {
            expectedHash = Convert.FromHexString(metadata.RecordHash);
            protectedHash = Convert.FromHexString(ComputeRecordHash(associatedData, record.ProtectedPayload));
            if (!CryptographicOperations.FixedTimeEquals(expectedHash, protectedHash))
                throw new CryptographicException("The O-46 Journal record hash does not match its protected bytes.");

            plaintext = protector.Unprotect(record.ProtectedPayload, associatedData);
            if (plaintext.Length is < 1 or > MaximumPlaintextRecordBytes)
                throw new InvalidDataException("The O-46 Journal plaintext record exceeds its fixed size limit.");

            O46JournalPayload payload;
            try
            {
                payload = JsonSerializer.Deserialize<O46JournalPayload>(plaintext, SerializerOptions)
                    ?? throw new InvalidDataException("The O-46 Journal payload is empty.");
            }
            catch (JsonException exception)
            {
                throw new InvalidDataException("The O-46 Journal payload is malformed.", exception);
            }

            payload.Validate();
            if (payload.InstallationId != metadata.InstallationId ||
                payload.SetupOperationId != metadata.SetupOperationId ||
                !string.Equals(payload.RequestFingerprint, metadata.RequestFingerprint, StringComparison.Ordinal))
                throw new CryptographicException("The O-46 Journal payload does not match its authenticated metadata.");

            var authenticatedMetadata = metadata with { AuthenticationVerified = true };
            return new O46DecodedJournalRecord(authenticatedMetadata, payload);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(fingerprintBytes);
            CryptographicOperations.ZeroMemory(previousHashBytes);
            CryptographicOperations.ZeroMemory(associatedData);
            if (expectedHash is not null) CryptographicOperations.ZeroMemory(expectedHash);
            if (protectedHash is not null) CryptographicOperations.ZeroMemory(protectedHash);
            if (plaintext is not null) CryptographicOperations.ZeroMemory(plaintext);
        }
    }

    internal static bool IsSha256Hex(string value)
    {
        if (value is null || value.Length != 64)
            return false;

        foreach (var character in value)
        {
            if (!((character >= '0' && character <= '9') ||
                  (character >= 'a' && character <= 'f')))
                return false;
        }

        return true;
    }

    private static byte[] BuildAssociatedData(
        Guid installationId,
        long sequence,
        O46JournalRecordState state,
        Guid setupOperationId,
        ReadOnlySpan<byte> requestFingerprint,
        ReadOnlySpan<byte> previousRecordHash)
    {
        if (requestFingerprint.Length != 32 || previousRecordHash.Length != 32)
            throw new InvalidDataException("O-46 Journal associated-data digests must be 32 bytes.");

        var result = new byte[Magic.Length + sizeof(int) + 16 + sizeof(long) + sizeof(byte) + 16 + 32 + 32];
        var offset = 0;
        Magic.CopyTo(result, offset);
        offset += Magic.Length;

        BinaryPrimitives.WriteInt32BigEndian(result.AsSpan(offset, sizeof(int)), FormatVersion);
        offset += sizeof(int);

        installationId.TryWriteBytes(result.AsSpan(offset, 16));
        offset += 16;

        BinaryPrimitives.WriteInt64BigEndian(result.AsSpan(offset, sizeof(long)), sequence);
        offset += sizeof(long);

        result[offset++] = checked((byte)state);

        setupOperationId.TryWriteBytes(result.AsSpan(offset, 16));
        offset += 16;

        requestFingerprint.CopyTo(result.AsSpan(offset, 32));
        offset += 32;

        previousRecordHash.CopyTo(result.AsSpan(offset, 32));
        return result;
    }

    private static string ComputeRecordHash(ReadOnlySpan<byte> associatedData, ReadOnlySpan<byte> protectedPayload)
    {
        var combined = new byte[associatedData.Length + protectedPayload.Length];
        try
        {
            associatedData.CopyTo(combined);
            protectedPayload.CopyTo(combined.AsSpan(associatedData.Length));
            return Convert.ToHexString(SHA256.HashData(combined)).ToLowerInvariant();
        }
        finally
        {
            CryptographicOperations.ZeroMemory(combined);
        }
    }
}
