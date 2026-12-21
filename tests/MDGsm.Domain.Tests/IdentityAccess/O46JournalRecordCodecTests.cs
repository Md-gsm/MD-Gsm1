using System.Security.Cryptography;
using System.Text;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

/// <summary>
/// Uses a test-only AES-GCM protector to exercise metadata/AAD binding. These
/// tests do not represent TPM, CNG provider, NV counter, or power-loss evidence.
/// </summary>
public sealed class O46JournalRecordCodecTests
{
    private static readonly Guid InstallationId =
        Guid.Parse("632c46e0-0d63-4b13-8765-44bc20c7e0a1");
    private static readonly Guid SetupOperationId =
        Guid.Parse("d78c81f6-06f4-4f27-ae3d-4cbd7d1b3c18");
    private static readonly Guid ChallengeRequestId = Guid.Parse("00000000-0000-7000-8000-000000000003");
    private static readonly Guid ChallengeId = Guid.Parse("00000000-0000-7000-8000-000000000004");
    private static readonly Guid AccountId = Guid.Parse("00000000-0000-7000-8000-000000000005");
    private const string OwnerSid = "S-1-5-21-1-2-3-1001";
    private const string OwnerName = "OWNER";
    private const string OwnerHash = "versioned-final-password-hash";
    private static readonly byte[] IssueVerifierInput = Enumerable.Repeat((byte)0x5C, 32).ToArray();
    private static readonly string IssueFingerprint = O46RequestFingerprint.CreateIssue(
        InstallationId, SetupOperationId, ChallengeRequestId, ChallengeId, OwnerSid,
        O46JournalPayload.CurrentPurpose, IssueVerifierInput, O46JournalPayload.CurrentContractVersion);
    private static readonly string ClaimFingerprint = O46RequestFingerprint.CreateClaim(
        InstallationId, SetupOperationId, AccountId, OwnerName, "Initial Owner",
        "+989120000000", OwnerHash, O46JournalPayload.CurrentPasswordHashVersion);
    private static readonly string GenesisHash = new('0', 64);

    private static string Digest(string value) =>
        Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(value))).ToLowerInvariant();

    private static O46JournalPayload CreatePayload() =>
        new(
            InstallationId,
            SetupOperationId,
            ChallengeRequestId,
            ChallengeId,
            O46JournalPayload.CurrentContractVersion,
            O46JournalPayload.CurrentPurpose,
            IssueFingerprint,
            ClaimFingerprint,
            AccountId,
            OwnerName,
            OwnerHash,
            O46JournalPayload.CurrentPasswordHashVersion,
            "Initial Owner",
            "+989120000000",
            new WindowsLogonSessionBinding(
                OwnerSid, 0x1234, 1, Guid.Parse("00000000-0000-7000-8000-000000000006")),
            O46BootstrapJournalPhase.PreparedForIssue,
            null);

    [Fact]
    public void Journal_payload_schema_excludes_raw_challenge_and_verifier_digest()
    {
        var propertyNames = typeof(O46JournalPayload).GetProperties()
            .Select(property => property.Name)
            .ToHashSet(StringComparer.Ordinal);

        Assert.DoesNotContain("RawChallenge", propertyNames);
        Assert.DoesNotContain("ChallengeVerifier", propertyNames);

        var json = System.Text.Json.JsonSerializer.Serialize(CreatePayload());
        Assert.DoesNotContain("rawChallenge", json, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("challengeVerifier", json, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void Durable_journal_envelope_hides_password_hash_and_owner_profile_but_recovers_exact_hash()
    {
        var codec = new O46JournalRecordCodec(new TestOnlyAesGcmProtector());
        var protectedRecord = codec.Protect(
            1, O46JournalRecordState.Prepared, GenesisHash, CreatePayload());
        byte[]? serialized = null;
        try
        {
            serialized = codec.SerializeProtectedRecord(protectedRecord);
            var durableJson = Encoding.UTF8.GetString(serialized);
            var protectedEnvelope = Encoding.UTF8.GetString(protectedRecord.ProtectedPayload);

            Assert.DoesNotContain(OwnerHash, durableJson, StringComparison.Ordinal);
            Assert.DoesNotContain(OwnerName, durableJson, StringComparison.Ordinal);
            Assert.DoesNotContain("Initial Owner", durableJson, StringComparison.Ordinal);
            Assert.DoesNotContain("+989120000000", durableJson, StringComparison.Ordinal);
            Assert.DoesNotContain(OwnerHash, protectedEnvelope, StringComparison.Ordinal);
            Assert.DoesNotContain("+989120000000", protectedEnvelope, StringComparison.Ordinal);

            var restored = codec.DeserializeProtectedRecord(serialized);
            var decoded = codec.Unprotect(restored);
            Assert.Equal(OwnerHash, decoded.Payload.PasswordHash);
            Assert.Equal("+989120000000", decoded.Payload.PhoneE164);
        }
        finally
        {
            if (serialized is not null)
                CryptographicOperations.ZeroMemory(serialized);
            CryptographicOperations.ZeroMemory(protectedRecord.ProtectedPayload);
        }
    }

    [Fact]
    public void Legacy_v1_email_journal_remains_authenticated_and_readable_after_mobile_contract_upgrade()
    {
        const string legacyEmail = "owner@example.invalid";
        var legacyIssueFingerprint = O46RequestFingerprint.CreateLegacyEmailIssue(
            InstallationId,
            SetupOperationId,
            ChallengeRequestId,
            ChallengeId,
            OwnerSid,
            O46JournalPayload.CurrentPurpose,
            IssueVerifierInput);
        var legacyClaimFingerprint = O46RequestFingerprint.CreateLegacyEmailClaim(
            InstallationId,
            SetupOperationId,
            AccountId,
            OwnerName,
            "Initial Owner",
            legacyEmail,
            OwnerHash,
            O46JournalPayload.CurrentPasswordHashVersion);
        var legacyPayload = new O46JournalPayload(
            InstallationId,
            SetupOperationId,
            ChallengeRequestId,
            ChallengeId,
            O46JournalPayload.LegacyEmailContractVersion,
            O46JournalPayload.CurrentPurpose,
            legacyIssueFingerprint,
            legacyClaimFingerprint,
            AccountId,
            OwnerName,
            OwnerHash,
            O46JournalPayload.CurrentPasswordHashVersion,
            "Initial Owner",
            null!,
            new WindowsLogonSessionBinding(
                OwnerSid, 0x1234, 1, Guid.Parse("00000000-0000-7000-8000-000000000006")),
            O46BootstrapJournalPhase.Claimed,
            Guid.Parse("00000000-0000-7000-8000-000000000007"))
        {
            LegacyEmail = legacyEmail
        };

        var codec = new O46JournalRecordCodec(new TestOnlyAesGcmProtector());
        var protectedRecord = codec.Protect(
            1, O46JournalRecordState.Prepared, GenesisHash, legacyPayload);
        byte[]? serialized = null;
        try
        {
            serialized = codec.SerializeProtectedRecord(protectedRecord);
            var untrusted = codec.DeserializeProtectedRecord(serialized);
            var restored = codec.Unprotect(untrusted);

            Assert.True(restored.Metadata.AuthenticationVerified);
            Assert.Equal(O46JournalPayload.LegacyEmailContractVersion, restored.Payload.ContractVersion);
            Assert.Equal(legacyEmail, restored.Payload.LegacyEmail);
            Assert.True(string.IsNullOrEmpty(restored.Payload.PhoneE164));

            var storedJson = Encoding.UTF8.GetString(serialized);
            Assert.DoesNotContain("phoneE164", storedJson, StringComparison.Ordinal);
        }
        finally
        {
            if (serialized is not null)
                CryptographicOperations.ZeroMemory(serialized);
            CryptographicOperations.ZeroMemory(protectedRecord.ProtectedPayload);
        }
    }

    [Fact]
    public void Protect_and_unprotect_round_trip_marks_only_verified_metadata_authenticated()
    {
        var codec = new O46JournalRecordCodec(new TestOnlyAesGcmProtector());
        var protectedRecord = codec.Protect(
            1, O46JournalRecordState.Prepared, GenesisHash, CreatePayload());

        Assert.False(protectedRecord.Metadata.AuthenticationVerified);

        var decoded = codec.Unprotect(protectedRecord);

        Assert.True(decoded.Metadata.AuthenticationVerified);
        Assert.Equal(InstallationId, decoded.Metadata.InstallationId);
        Assert.Equal(SetupOperationId, decoded.Metadata.SetupOperationId);
        Assert.Equal(IssueFingerprint, decoded.Metadata.RequestFingerprint);
        Assert.Equal(IssueFingerprint, decoded.Payload.IssueRequestFingerprint);
        Assert.Equal(ClaimFingerprint, decoded.Payload.ClaimRequestFingerprint);
        Assert.Equal(O46BootstrapJournalPhase.PreparedForIssue, decoded.Payload.Phase);
        Assert.Equal(64, decoded.Metadata.RecordHash.Length);
    }

    [Fact]
    public void Changing_sequence_state_operation_or_previous_hash_invalidates_the_record()
    {
        var codec = new O46JournalRecordCodec(new TestOnlyAesGcmProtector());
        var protectedRecord = codec.Protect(
            4, O46JournalRecordState.Prepared, GenesisHash, CreatePayload());

        Assert.Throws<CryptographicException>(() =>
            codec.Unprotect(protectedRecord with
            {
                Metadata = protectedRecord.Metadata with { Sequence = 5 }
            }));

        Assert.Throws<CryptographicException>(() =>
            codec.Unprotect(protectedRecord with
            {
                Metadata = protectedRecord.Metadata with { State = O46JournalRecordState.Committed }
            }));

        Assert.Throws<CryptographicException>(() =>
            codec.Unprotect(protectedRecord with
            {
                Metadata = protectedRecord.Metadata with { SetupOperationId = Guid.NewGuid() }
            }));

        Assert.Throws<CryptographicException>(() =>
            codec.Unprotect(protectedRecord with
            {
                Metadata = protectedRecord.Metadata with { PreviousRecordHash = Digest("other-parent") }
            }));
    }

    [Fact]
    public void Journal_metadata_uses_issue_or_claim_fingerprint_according_to_the_business_phase()
    {
        var codec = new O46JournalRecordCodec(new TestOnlyAesGcmProtector());
        var valid = CreatePayload();
        var issue = codec.Protect(1, O46JournalRecordState.Prepared, GenesisHash, valid);
        var claim = codec.Protect(2, O46JournalRecordState.Prepared, issue.Metadata.RecordHash,
            valid with { Phase = O46BootstrapJournalPhase.PreparedForClaim });

        Assert.Equal(IssueFingerprint, issue.Metadata.RequestFingerprint);
        Assert.Equal(ClaimFingerprint, claim.Metadata.RequestFingerprint);
        Assert.NotEqual(issue.Metadata.RequestFingerprint, claim.Metadata.RequestFingerprint);
        Assert.Equal(ClaimFingerprint, codec.Unprotect(claim).Payload.RequestFingerprint);
    }

    [Fact]
    public void Changing_protected_payload_bytes_invalidates_the_record_hash()
    {
        var codec = new O46JournalRecordCodec(new TestOnlyAesGcmProtector());
        var protectedRecord = codec.Protect(
            1, O46JournalRecordState.Prepared, GenesisHash, CreatePayload());
        var mutated = protectedRecord.ProtectedPayload.ToArray();
        mutated[^1] ^= 0x80;

        Assert.Throws<CryptographicException>(() =>
            codec.Unprotect(protectedRecord with { ProtectedPayload = mutated }));
    }

    [Fact]
    public void Invalid_payload_identifiers_fingerprint_and_phase_are_rejected_before_protection()
    {
        var codec = new O46JournalRecordCodec(new TestOnlyAesGcmProtector());
        var valid = CreatePayload();

        Assert.Throws<InvalidDataException>(() =>
            codec.Protect(1, O46JournalRecordState.Prepared, GenesisHash,
                valid with { InstallationId = Guid.Empty }));
        Assert.Throws<InvalidDataException>(() =>
            codec.Protect(1, O46JournalRecordState.Prepared, GenesisHash,
                valid with { IssueRequestFingerprint = "not-a-digest" }));
        Assert.Throws<InvalidDataException>(() =>
            codec.Protect(1, O46JournalRecordState.Prepared, GenesisHash,
                valid with { ClaimRequestFingerprint = "not-a-digest" }));
        Assert.Throws<InvalidDataException>(() =>
            codec.Protect(1, O46JournalRecordState.Prepared, GenesisHash,
                valid with { Phase = (O46BootstrapJournalPhase)99 }));
    }

    [Fact]
    public void Claimed_payload_requires_receipt_and_preclaim_payload_rejects_receipt()
    {
        var codec = new O46JournalRecordCodec(new TestOnlyAesGcmProtector());
        var valid = CreatePayload();

        Assert.Throws<InvalidDataException>(() =>
            codec.Protect(1, O46JournalRecordState.Prepared, GenesisHash,
                valid with { Phase = O46BootstrapJournalPhase.Claimed, ReceiptId = null }));

        Assert.Throws<InvalidDataException>(() =>
            codec.Protect(1, O46JournalRecordState.Prepared, GenesisHash,
                valid with { ReceiptId = Guid.NewGuid() }));
    }

    private sealed class TestOnlyAesGcmProtector : IO46JournalProtector
    {
        private static readonly byte[] TestKey =
            SHA256.HashData(Encoding.UTF8.GetBytes("O46-TEST-ONLY-NOT-A-PRODUCTION-KEY"));

        public byte[] Protect(ReadOnlySpan<byte> plaintext, ReadOnlySpan<byte> associatedData)
        {
            var nonce = RandomNumberGenerator.GetBytes(12);
            var tag = new byte[16];
            var ciphertext = new byte[plaintext.Length];
            using (var aes = new AesGcm(TestKey, 16))
            {
                aes.Encrypt(nonce, plaintext, ciphertext, tag, associatedData);
            }

            var envelope = new byte[nonce.Length + tag.Length + ciphertext.Length];
            nonce.CopyTo(envelope, 0);
            tag.CopyTo(envelope, nonce.Length);
            ciphertext.CopyTo(envelope, nonce.Length + tag.Length);
            CryptographicOperations.ZeroMemory(nonce);
            CryptographicOperations.ZeroMemory(tag);
            CryptographicOperations.ZeroMemory(ciphertext);
            return envelope;
        }

        public byte[] Unprotect(ReadOnlySpan<byte> protectedEnvelope, ReadOnlySpan<byte> expectedAssociatedData)
        {
            if (protectedEnvelope.Length < 28)
                throw new CryptographicException("The test-only envelope is truncated.");

            var nonce = protectedEnvelope[..12];
            var tag = protectedEnvelope.Slice(12, 16);
            var ciphertext = protectedEnvelope[28..];
            var plaintext = new byte[ciphertext.Length];
            try
            {
                using var aes = new AesGcm(TestKey, 16);
                aes.Decrypt(nonce, ciphertext, tag, plaintext, expectedAssociatedData);
                return plaintext;
            }
            catch
            {
                CryptographicOperations.ZeroMemory(plaintext);
                throw;
            }
        }
    }
}
