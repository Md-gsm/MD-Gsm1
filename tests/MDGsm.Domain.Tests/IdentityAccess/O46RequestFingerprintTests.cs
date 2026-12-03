using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

public sealed class O46RequestFingerprintTests
{
    private static readonly Guid InstallationId = Guid.Parse("018f0000-0000-7000-8000-000000000046");
    private static readonly Guid OperationId = Guid.Parse("018f0000-0000-7000-8000-000000000047");
    private static readonly Guid ChallengeRequestId = Guid.Parse("018f0000-0000-7000-8000-000000000048");
    private static readonly Guid ChallengeId = Guid.Parse("018f0000-0000-7000-8000-000000000049");
    private static readonly Guid AccountId = Guid.Parse("018f0000-0000-7000-8000-00000000004a");
    private const string Sid = "S-1-5-21-1-2-3-1001";

    [Fact]
    public void Issue_fingerprint_is_deterministic_and_binds_every_issue_input()
    {
        var verifier = Enumerable.Repeat((byte)0xA5, 32).ToArray();
        var first = O46RequestFingerprint.CreateIssue(InstallationId, OperationId, ChallengeRequestId,
            ChallengeId, Sid, O46PostgresRoutineExecutor.BootstrapPurpose, verifier, O46JournalPayload.CurrentContractVersion);
        Assert.Equal(first, O46RequestFingerprint.CreateIssue(InstallationId, OperationId, ChallengeRequestId,
            ChallengeId, Sid, O46PostgresRoutineExecutor.BootstrapPurpose, verifier, O46JournalPayload.CurrentContractVersion));
        Assert.NotEqual(first, O46RequestFingerprint.CreateIssue(InstallationId, OperationId, ChallengeRequestId,
            Guid.NewGuid(), Sid, O46PostgresRoutineExecutor.BootstrapPurpose, verifier, O46JournalPayload.CurrentContractVersion));
        var changed = verifier.ToArray(); changed[0] ^= 0x01;
        Assert.NotEqual(first, O46RequestFingerprint.CreateIssue(InstallationId, OperationId, ChallengeRequestId,
            ChallengeId, Sid, O46PostgresRoutineExecutor.BootstrapPurpose, changed, O46JournalPayload.CurrentContractVersion));
    }

    [Fact]
    public void Claim_fingerprint_is_deterministic_and_binds_the_final_hash_and_profile()
    {
        const string user = "OWNER", hash = "PBKDF2-V1-FINAL-HASH";
        var first = O46RequestFingerprint.CreateClaim(InstallationId, OperationId, AccountId,
            user, "Initial Owner", "owner@example.invalid", hash, O46JournalPayload.CurrentPasswordHashVersion);
        Assert.Equal(first, O46RequestFingerprint.CreateClaim(InstallationId, OperationId, AccountId,
            user, "Initial Owner", "owner@example.invalid", hash, O46JournalPayload.CurrentPasswordHashVersion));
        Assert.NotEqual(first, O46RequestFingerprint.CreateClaim(InstallationId, OperationId, AccountId,
            user, "Initial Owner", "owner@example.invalid", hash + "-changed", O46JournalPayload.CurrentPasswordHashVersion));
        Assert.NotEqual(first, O46RequestFingerprint.CreateClaim(InstallationId, OperationId, AccountId,
            user, "Changed Owner", "owner@example.invalid", hash, O46JournalPayload.CurrentPasswordHashVersion));
    }

    [Fact]
    public void Invalid_ids_sid_and_hash_version_are_rejected()
    {
        var verifier = new byte[32];
        Assert.Throws<ArgumentException>(() => O46RequestFingerprint.CreateIssue(Guid.Empty, OperationId,
            ChallengeRequestId, ChallengeId, Sid, O46PostgresRoutineExecutor.BootstrapPurpose, verifier,
            O46JournalPayload.CurrentContractVersion));
        Assert.Throws<ArgumentException>(() => O46RequestFingerprint.CreateIssue(InstallationId, OperationId,
            ChallengeRequestId, ChallengeId, "owner", O46PostgresRoutineExecutor.BootstrapPurpose, verifier,
            O46JournalPayload.CurrentContractVersion));
        Assert.Throws<ArgumentException>(() => O46RequestFingerprint.CreateIssue(InstallationId, OperationId,
            ChallengeRequestId, ChallengeId, "S-1-5-21-0001-2-3-1001",
            O46PostgresRoutineExecutor.BootstrapPurpose, verifier, O46JournalPayload.CurrentContractVersion));
        Assert.Throws<ArgumentOutOfRangeException>(() => O46RequestFingerprint.CreateClaim(InstallationId,
            OperationId, AccountId, "OWNER", "Initial Owner", "owner@example.invalid", "hash", 2));
    }
}
