using System.Runtime.Versioning;
using System.Security.Cryptography;
using System.Text;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

/// <summary>
/// Exercises the Windows file-store ordering with a test-only directory policy,
/// software AES-GCM protector and in-memory counter. It does NOT prove NTFS
/// power-loss durability, real TPM NV semantics, CNG key ACLs, or hardware reset.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class O46DurableJournalFileStoreTests
{
    private static readonly Guid InstallationId =
        Guid.Parse("632c46e0-0d63-4b13-8765-44bc20c7e0a1");
    private static readonly Guid SetupOperationId =
        Guid.Parse("d78c81f6-06f4-4f27-ae3d-4cbd7d1b3c18");
    private static readonly Guid ServiceInstanceId =
        Guid.Parse("00000000-0000-7000-8000-000000000006");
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
        "owner@example.invalid", OwnerHash, O46JournalPayload.CurrentPasswordHashVersion);

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Uninitialized_TPM_counter_does_not_create_a_zero_baseline_or_publish_genesis()
    {
        if (!OperatingSystem.IsWindows())
            return;

        var fixture = CreateFixture();
        try
        {
            await using var store = fixture.Store;
            fixture.Counter.ReadFailure =
                new InvalidOperationException("TPM_RC_NV_UNINITIALIZED");

            var genesisPayload = CreatePayload(O46BootstrapJournalPhase.PreparedForIssue);
            var proposedGenesis = fixture.Codec.Protect(
                0, O46JournalRecordState.Committed, O46JournalConstants.GenesisPreviousHash,
                genesisPayload);

            var error = await Assert.ThrowsAsync<InvalidOperationException>(
                () => store.CreateGenesisAsync(proposedGenesis));

            Assert.Contains("TPM_RC_NV_UNINITIALIZED", error.Message);
            Assert.Empty(Directory.EnumerateFiles(Path.Combine(fixture.Root, "committed")));
            Assert.Empty(Directory.EnumerateFiles(Path.Combine(fixture.Root, "prepared")));
            Assert.Equal(0, fixture.Counter.IncrementCallCount);
        }
        finally
        {
            fixture.Delete();
        }
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Genesis_rejects_an_operation_that_has_already_advanced_past_PreparedForIssue()
    {
        if (!OperatingSystem.IsWindows())
            return;

        var fixture = CreateFixture();
        try
        {
            await using var store = fixture.Store;
            var alreadyIssued = fixture.Codec.Protect(
                0, O46JournalRecordState.Committed,
                O46JournalConstants.GenesisPreviousHash,
                CreatePayload(O46BootstrapJournalPhase.Issued));

            await Assert.ThrowsAsync<InvalidDataException>(
                () => store.CreateGenesisAsync(alreadyIssued));

            Assert.Empty(Directory.EnumerateFiles(Path.Combine(fixture.Root, "committed")));
        }
        finally
        {
            fixture.Delete();
        }
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Journal_rejects_skipping_Issued_before_preparing_Claim()
    {
        if (!OperatingSystem.IsWindows())
            return;

        var fixture = CreateFixture();
        try
        {
            await using var store = fixture.Store;
            var genesis = await CreateGenesisAsync(fixture.Codec, store);
            var skipped = fixture.Codec.Protect(
                1, O46JournalRecordState.Prepared, genesis.RecordHash,
                CreatePayload(O46BootstrapJournalPhase.PreparedForClaim));

            await Assert.ThrowsAsync<InvalidDataException>(
                () => store.PublishPreparedAsync(skipped));

            Assert.False(File.Exists(Path.Combine(fixture.Root, "prepared", "pending.jrn")));
            var snapshot = await store.ReadSnapshotAsync();
            Assert.Equal(0UL, snapshot.Recovery.AuthoritativeTpmCounter);
            Assert.Equal(O46BootstrapJournalPhase.PreparedForIssue,
                snapshot.Recovery.CommittedRecords.Count == 1
                    ? fixture.Codec.Unprotect(
                        fixture.Codec.DeserializeProtectedRecord(
                            File.ReadAllBytes(Path.Combine(fixture.Root, "committed",
                                "record-00000000000000000000.jrn")))).Payload.Phase
                    : (O46BootstrapJournalPhase)0);
        }
        finally
        {
            fixture.Delete();
        }
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Journal_rejects_mutating_owner_hash_between_issue_and_claim()
    {
        if (!OperatingSystem.IsWindows())
            return;

        var fixture = CreateFixture();
        try
        {
            await using var store = fixture.Store;
            var genesis = await CreateGenesisAsync(fixture.Codec, store);
            var changedHash = "different-versioned-final-password-hash";
            var mutatedPayload = CreatePayload(O46BootstrapJournalPhase.Issued) with
            {
                PasswordHash = changedHash,
                ClaimRequestFingerprint = O46RequestFingerprint.CreateClaim(
                    InstallationId, SetupOperationId, AccountId, OwnerName, "Initial Owner",
                    "owner@example.invalid", changedHash, O46JournalPayload.CurrentPasswordHashVersion)
            };
            var mutated = fixture.Codec.Protect(
                1, O46JournalRecordState.Prepared, genesis.RecordHash, mutatedPayload);

            await Assert.ThrowsAsync<InvalidDataException>(
                () => store.PublishPreparedAsync(mutated));

            Assert.False(File.Exists(Path.Combine(fixture.Root, "prepared", "pending.jrn")));
            Assert.Equal(0UL, (await store.ReadSnapshotAsync()).Recovery.AuthoritativeTpmCounter);
        }
        finally
        {
            fixture.Delete();
        }
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Journal_adapter_reconciles_exact_pending_transition_inside_the_same_service_process()
    {
        if (!OperatingSystem.IsWindows())
            return;

        var fixture = CreateFixture();
        var serviceIdentity = new O46ServiceProcessIdentity();
        try
        {
            await using var store = fixture.Store;
            var journal = new O46DurableOwnerBootstrapJournal(
                store, fixture.Codec, serviceIdentity, InstallationId);
            var genesisPayload = CreatePayload(
                O46BootstrapJournalPhase.PreparedForIssue,
                serviceIdentity.ServiceInstanceId);
            await journal.InitializeAsync(genesisPayload);

            var genesis = (await journal.ReadLatestCommittedAsync())!;
            var issuedPayload = genesisPayload with { Phase = O46BootstrapJournalPhase.Issued };
            var prepared = fixture.Codec.Protect(
                1, O46JournalRecordState.Prepared,
                genesis.Metadata.RecordHash, issuedPayload);
            await store.PublishPreparedAsync(prepared);

            var recovered = await journal.ReadLatestCommittedAsync(
                authenticatedClientBinding: genesisPayload.ClientBinding);

            Assert.NotNull(recovered);
            Assert.Equal(O46BootstrapJournalPhase.Issued, recovered!.Payload.Phase);
            Assert.Equal(1UL, fixture.Counter.Value);
            Assert.Equal(1, fixture.Counter.IncrementCallCount);
            Assert.False(File.Exists(Path.Combine(fixture.Root, "prepared", "pending.jrn")));
            Assert.Equal(2, Directory.EnumerateFiles(Path.Combine(fixture.Root, "committed")).Count());
        }
        finally
        {
            fixture.Delete();
        }
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Journal_adapter_recovers_prepared_claim_after_service_restart_only_for_exact_same_logon_session()
    {
        if (!OperatingSystem.IsWindows())
            return;

        var fixture = CreateFixture();
        var serviceIdentity = new O46ServiceProcessIdentity();
        var previousServiceInstanceId = Guid.NewGuid();
        try
        {
            await using var store = fixture.Store;
            var genesisPayload = CreatePayload(
                O46BootstrapJournalPhase.PreparedForIssue,
                previousServiceInstanceId);
            var genesis = fixture.Codec.Protect(
                0, O46JournalRecordState.Committed,
                O46JournalConstants.GenesisPreviousHash, genesisPayload);
            await store.CreateGenesisAsync(genesis);

            var issuedPayload = genesisPayload with { Phase = O46BootstrapJournalPhase.Issued };
            var preparedIssue = fixture.Codec.Protect(
                1, O46JournalRecordState.Prepared,
                genesis.Metadata.RecordHash, issuedPayload);
            await store.PublishPreparedAsync(preparedIssue);
            await store.IncrementPendingCounterOnceAsync();
            await store.FinalizePreparedAsync();

            var latest = await store.ReadSnapshotAsync();
            var claimPayload = issuedPayload with { Phase = O46BootstrapJournalPhase.PreparedForClaim };
            var preparedClaim = fixture.Codec.Protect(
                2, O46JournalRecordState.Prepared,
                latest.LatestCommittedRecord!.Metadata.RecordHash, claimPayload);
            await store.PublishPreparedAsync(preparedClaim);

            var journal = new O46DurableOwnerBootstrapJournal(
                store, fixture.Codec, serviceIdentity, InstallationId);
            var authenticatedRestartBinding = genesisPayload.ClientBinding with
            {
                ServiceInstanceId = serviceIdentity.ServiceInstanceId
            };

            var recovered = await journal.ReadLatestCommittedAsync(
                authenticatedClientBinding: authenticatedRestartBinding,
                allowColdRecovery: true);

            Assert.Equal(O46BootstrapJournalPhase.PreparedForClaim, recovered!.Payload.Phase);
            Assert.Equal(2UL, fixture.Counter.Value);
            Assert.Equal(2, fixture.Counter.IncrementCallCount);
            Assert.False(File.Exists(Path.Combine(fixture.Root, "prepared", "pending.jrn")));
            Assert.Equal(3, Directory.EnumerateFiles(Path.Combine(fixture.Root, "committed")).Count());
        }
        finally
        {
            fixture.Delete();
        }
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Journal_adapter_keeps_prepared_issue_suspended_after_service_restart()
    {
        if (!OperatingSystem.IsWindows())
            return;

        var fixture = CreateFixture();
        var serviceIdentity = new O46ServiceProcessIdentity();
        var previousServiceInstanceId = Guid.NewGuid();
        try
        {
            await using var store = fixture.Store;
            var genesisPayload = CreatePayload(
                O46BootstrapJournalPhase.PreparedForIssue,
                previousServiceInstanceId);
            var genesis = fixture.Codec.Protect(
                0, O46JournalRecordState.Committed,
                O46JournalConstants.GenesisPreviousHash, genesisPayload);
            await store.CreateGenesisAsync(genesis);

            var preparedIssue = fixture.Codec.Protect(
                1, O46JournalRecordState.Prepared,
                genesis.Metadata.RecordHash,
                genesisPayload with { Phase = O46BootstrapJournalPhase.Issued });
            await store.PublishPreparedAsync(preparedIssue);

            var journal = new O46DurableOwnerBootstrapJournal(
                store, fixture.Codec, serviceIdentity, InstallationId);
            var restartedBinding = genesisPayload.ClientBinding with
            {
                ServiceInstanceId = serviceIdentity.ServiceInstanceId
            };

            await Assert.ThrowsAsync<O46BootstrapSuspendedAfterServiceRestartException>(
                () => journal.ReadLatestCommittedAsync(
                    authenticatedClientBinding: restartedBinding));

            Assert.Equal(0UL, fixture.Counter.Value);
            Assert.Equal(0, fixture.Counter.IncrementCallCount);
            Assert.True(File.Exists(Path.Combine(fixture.Root, "prepared", "pending.jrn")));
        }
        finally
        {
            fixture.Delete();
        }
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Startup_inspection_and_wrong_logon_do_not_advance_a_pending_claim()
    {
        if (!OperatingSystem.IsWindows())
            return;

        var fixture = CreateFixture();
        var serviceIdentity = new O46ServiceProcessIdentity();
        var previousServiceInstanceId = serviceIdentity.ServiceInstanceId;
        try
        {
            await using var store = fixture.Store;
            var genesisPayload = CreatePayload(
                O46BootstrapJournalPhase.PreparedForIssue,
                previousServiceInstanceId);
            var genesis = fixture.Codec.Protect(
                0, O46JournalRecordState.Committed,
                O46JournalConstants.GenesisPreviousHash, genesisPayload);
            await store.CreateGenesisAsync(genesis);

            var issuedPayload = genesisPayload with { Phase = O46BootstrapJournalPhase.Issued };
            var preparedIssue = fixture.Codec.Protect(
                1, O46JournalRecordState.Prepared,
                genesis.Metadata.RecordHash, issuedPayload);
            await store.PublishPreparedAsync(preparedIssue);
            await store.IncrementPendingCounterOnceAsync();
            await store.FinalizePreparedAsync();

            var latest = await store.ReadSnapshotAsync();
            var preparedClaimPayload = issuedPayload with
            {
                Phase = O46BootstrapJournalPhase.PreparedForClaim
            };
            var preparedClaim = fixture.Codec.Protect(
                2, O46JournalRecordState.Prepared,
                latest.LatestCommittedRecord!.Metadata.RecordHash, preparedClaimPayload);
            await store.PublishPreparedAsync(preparedClaim);

            var journal = new O46DurableOwnerBootstrapJournal(
                store, fixture.Codec, serviceIdentity, InstallationId);

            // Service startup may inspect a valid pending record, but this
            // unauthenticated read must not advance TPM or finalize the file.
            var startupView = await journal.ReadLatestCommittedAsync();
            Assert.Equal(O46BootstrapJournalPhase.Issued, startupView!.Payload.Phase);
            Assert.Equal(1UL, fixture.Counter.Value);
            Assert.Equal(1, fixture.Counter.IncrementCallCount);
            Assert.True(File.Exists(Path.Combine(fixture.Root, "prepared", "pending.jrn")));

            var matchingSession = preparedClaimPayload.ClientBinding with
            {
                ServiceInstanceId = serviceIdentity.ServiceInstanceId
            };
            var wrongSession = matchingSession with
            {
                AuthenticationId = matchingSession.AuthenticationId + 1
            };

            await Assert.ThrowsAsync<UnauthorizedAccessException>(
                () => journal.ReadLatestCommittedAsync(authenticatedClientBinding: wrongSession));

            // A valid caller may inspect the recovery state, but status inspection
            // must not increment the TPM counter or finalize the pending Journal.
            await Assert.ThrowsAsync<O46BootstrapRecoveryActionRequiredException>(
                () => journal.ReadLatestCommittedAsync(
                    authenticatedClientBinding: matchingSession,
                    readOnlyInspection: true));

            // Both the wrong-session denial and read-only status inspection are side-effect free.
            Assert.Equal(1UL, fixture.Counter.Value);
            Assert.Equal(1, fixture.Counter.IncrementCallCount);
            Assert.True(File.Exists(Path.Combine(fixture.Root, "prepared", "pending.jrn")));

            var recovered = await journal.ReadLatestCommittedAsync(
                authenticatedClientBinding: matchingSession,
                allowColdRecovery: true);
            Assert.Equal(O46BootstrapJournalPhase.PreparedForClaim, recovered!.Payload.Phase);
            Assert.Equal(2UL, fixture.Counter.Value);
            Assert.Equal(2, fixture.Counter.IncrementCallCount);
            Assert.False(File.Exists(Path.Combine(fixture.Root, "prepared", "pending.jrn")));
        }
        finally
        {
            fixture.Delete();
        }
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Journal_accepts_only_narrow_challenge_reissue_with_same_owner_hash_and_setup_operation()
    {
        if (!OperatingSystem.IsWindows())
            return;

        var fixture = CreateFixture();
        var verifier = RandomNumberGenerator.GetBytes(32);
        var nextRequestId = Guid.CreateVersion7();
        var nextChallengeId = Guid.CreateVersion7();
        try
        {
            await using var store = fixture.Store;
            var originalPayload = CreatePayload(O46BootstrapJournalPhase.PreparedForIssue);
            var genesis = await CreateGenesisAsync(fixture.Codec, store);
            var replacementPayload = CreatePayload(
                O46BootstrapJournalPhase.PreparedForIssue,
                serviceInstanceId: ServiceInstanceId,
                challengeRequestId: nextRequestId,
                challengeId: nextChallengeId,
                issueVerifier: verifier);

            Assert.Equal(originalPayload.AccountId, replacementPayload.AccountId);
            Assert.Equal(originalPayload.SetupOperationId, replacementPayload.SetupOperationId);
            Assert.Equal(originalPayload.PasswordHash, replacementPayload.PasswordHash);
            Assert.Equal(originalPayload.ClaimRequestFingerprint, replacementPayload.ClaimRequestFingerprint);
            Assert.NotEqual(originalPayload.IssueRequestFingerprint, replacementPayload.IssueRequestFingerprint);

            var prepared = fixture.Codec.Protect(
                1, O46JournalRecordState.Prepared, genesis.RecordHash, replacementPayload);
            await store.PublishPreparedAsync(prepared);
            var increment = await store.IncrementPendingCounterOnceAsync();
            Assert.Equal(O46JournalRecoveryDisposition.FinalizeExactPreparedRecord, increment.Disposition);
            await store.FinalizePreparedAsync();

            var snapshot = await store.ReadSnapshotAsync();
            Assert.Equal(2, snapshot.Recovery.CommittedRecords.Count);
            Assert.Equal(O46BootstrapJournalPhase.PreparedForIssue,
                snapshot.LatestCommittedRecord!.Payload.Phase);
            Assert.Equal(nextRequestId, snapshot.LatestCommittedRecord.Payload.ChallengeRequestId);
            Assert.Equal(nextChallengeId, snapshot.LatestCommittedRecord.Payload.ChallengeId);
            Assert.Equal(originalPayload.AccountId, snapshot.LatestCommittedRecord.Payload.AccountId);
            Assert.Equal(originalPayload.PasswordHash, snapshot.LatestCommittedRecord.Payload.PasswordHash);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(verifier);
            fixture.Delete();
        }
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Journal_allows_only_same_session_service_rebind_when_reissuing_after_not_committed_claim()
    {
        if (!OperatingSystem.IsWindows())
            return;

        var fixture = CreateFixture();
        var verifier = RandomNumberGenerator.GetBytes(32);
        var nextRequestId = Guid.CreateVersion7();
        var nextChallengeId = Guid.CreateVersion7();
        var oldServiceInstanceId = Guid.NewGuid();
        var newServiceInstanceId = Guid.NewGuid();
        try
        {
            await using var store = fixture.Store;
            var genesisPayload = CreatePayload(
                O46BootstrapJournalPhase.PreparedForIssue,
                oldServiceInstanceId);
            var genesis = fixture.Codec.Protect(
                0, O46JournalRecordState.Committed,
                O46JournalConstants.GenesisPreviousHash, genesisPayload);
            await store.CreateGenesisAsync(genesis);

            var issuedPayload = genesisPayload with { Phase = O46BootstrapJournalPhase.Issued };
            var issued = fixture.Codec.Protect(
                1, O46JournalRecordState.Prepared,
                genesis.Metadata.RecordHash, issuedPayload);
            await store.PublishPreparedAsync(issued);
            await store.IncrementPendingCounterOnceAsync();
            var committedIssue = await store.FinalizePreparedAsync();

            var preparedClaimPayload = issuedPayload with
            {
                Phase = O46BootstrapJournalPhase.PreparedForClaim
            };
            var preparedClaim = fixture.Codec.Protect(
                2, O46JournalRecordState.Prepared,
                committedIssue.RecordHash, preparedClaimPayload);
            await store.PublishPreparedAsync(preparedClaim);
            await store.IncrementPendingCounterOnceAsync();
            var committedPreparedClaim = await store.FinalizePreparedAsync();

            var replacement = CreatePayload(
                O46BootstrapJournalPhase.PreparedForIssue,
                newServiceInstanceId,
                nextRequestId,
                nextChallengeId,
                verifier) with
            {
                ClaimRequestFingerprint = preparedClaimPayload.ClaimRequestFingerprint,
                AccountId = preparedClaimPayload.AccountId,
                Username = preparedClaimPayload.Username,
                PasswordHash = preparedClaimPayload.PasswordHash,
                PasswordHashVersion = preparedClaimPayload.PasswordHashVersion,
                DisplayName = preparedClaimPayload.DisplayName,
                Email = preparedClaimPayload.Email
            };
            Assert.True(replacement.ClientBinding.IsSameWindowsLogonSession(
                preparedClaimPayload.ClientBinding));
            Assert.NotEqual(
                replacement.ClientBinding.ServiceInstanceId,
                preparedClaimPayload.ClientBinding.ServiceInstanceId);

            var pendingReplacement = fixture.Codec.Protect(
                3, O46JournalRecordState.Prepared,
                committedPreparedClaim.RecordHash, replacement);
            await store.PublishPreparedAsync(pendingReplacement);
            var increment = await store.IncrementPendingCounterOnceAsync();
            Assert.Equal(O46JournalRecoveryDisposition.FinalizeExactPreparedRecord, increment.Disposition);
            var committedReplacement = await store.FinalizePreparedAsync();

            var finalSnapshot = await store.ReadSnapshotAsync();
            var decodedReplacement = finalSnapshot.LatestCommittedRecord!;
            Assert.Equal(O46BootstrapJournalPhase.PreparedForIssue, decodedReplacement.Payload.Phase);
            Assert.Equal(newServiceInstanceId, decodedReplacement.Payload.ClientBinding.ServiceInstanceId);
            Assert.Equal(preparedClaimPayload.SetupOperationId, decodedReplacement.Payload.SetupOperationId);
            Assert.Equal(preparedClaimPayload.AccountId, decodedReplacement.Payload.AccountId);
            Assert.Equal(preparedClaimPayload.PasswordHash, decodedReplacement.Payload.PasswordHash);
            Assert.Equal(preparedClaimPayload.ClaimRequestFingerprint, decodedReplacement.Payload.ClaimRequestFingerprint);
            Assert.Equal(nextRequestId, decodedReplacement.Payload.ChallengeRequestId);
            Assert.Equal(nextChallengeId, decodedReplacement.Payload.ChallengeId);
            Assert.Equal(4, finalSnapshot.Recovery.CommittedRecords.Count);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(verifier);
            fixture.Delete();
        }
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Journal_allows_exact_same_session_service_rebind_when_recording_committed_owner_receipt()
    {
        if (!OperatingSystem.IsWindows())
            return;

        var fixture = CreateFixture();
        var oldServiceInstanceId = Guid.NewGuid();
        var newServiceInstanceId = Guid.NewGuid();
        try
        {
            await using var store = fixture.Store;
            var genesisPayload = CreatePayload(
                O46BootstrapJournalPhase.PreparedForIssue,
                oldServiceInstanceId);
            var genesis = fixture.Codec.Protect(
                0, O46JournalRecordState.Committed,
                O46JournalConstants.GenesisPreviousHash, genesisPayload);
            await store.CreateGenesisAsync(genesis);

            var issuedPayload = genesisPayload with { Phase = O46BootstrapJournalPhase.Issued };
            var issued = fixture.Codec.Protect(
                1, O46JournalRecordState.Prepared,
                genesis.Metadata.RecordHash, issuedPayload);
            await store.PublishPreparedAsync(issued);
            await store.IncrementPendingCounterOnceAsync();
            var committedIssue = await store.FinalizePreparedAsync();

            var preparedClaimPayload = issuedPayload with
            {
                Phase = O46BootstrapJournalPhase.PreparedForClaim
            };
            var preparedClaim = fixture.Codec.Protect(
                2, O46JournalRecordState.Prepared,
                committedIssue.RecordHash, preparedClaimPayload);
            await store.PublishPreparedAsync(preparedClaim);
            await store.IncrementPendingCounterOnceAsync();
            var committedPreparedClaim = await store.FinalizePreparedAsync();

            var terminalPayload = preparedClaimPayload with
            {
                ClientBinding = preparedClaimPayload.ClientBinding with
                {
                    ServiceInstanceId = newServiceInstanceId
                },
                Phase = O46BootstrapJournalPhase.Claimed,
                ReceiptId = SetupOperationId
            };
            Assert.True(terminalPayload.ClientBinding.IsSameWindowsLogonSession(
                preparedClaimPayload.ClientBinding));
            Assert.NotEqual(
                terminalPayload.ClientBinding.ServiceInstanceId,
                preparedClaimPayload.ClientBinding.ServiceInstanceId);

            var pendingTerminal = fixture.Codec.Protect(
                3, O46JournalRecordState.Prepared,
                committedPreparedClaim.RecordHash, terminalPayload);
            await store.PublishPreparedAsync(pendingTerminal);
            var increment = await store.IncrementPendingCounterOnceAsync();
            Assert.Equal(O46JournalRecoveryDisposition.FinalizeExactPreparedRecord, increment.Disposition);
            await store.FinalizePreparedAsync();

            var finalSnapshot = await store.ReadSnapshotAsync();
            var decodedTerminal = finalSnapshot.LatestCommittedRecord!;
            Assert.Equal(O46BootstrapJournalPhase.Claimed, decodedTerminal.Payload.Phase);
            Assert.Equal(SetupOperationId, decodedTerminal.Payload.ReceiptId);
            Assert.Equal(newServiceInstanceId, decodedTerminal.Payload.ClientBinding.ServiceInstanceId);
            Assert.Equal(4, finalSnapshot.Recovery.CommittedRecords.Count);
        }
        finally
        {
            fixture.Delete();
        }
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Journal_rejects_reissue_that_reuses_request_id_or_changes_owner_hash()
    {
        if (!OperatingSystem.IsWindows())
            return;

        var fixture = CreateFixture();
        var verifier = RandomNumberGenerator.GetBytes(32);
        try
        {
            await using var store = fixture.Store;
            var originalPayload = CreatePayload(O46BootstrapJournalPhase.PreparedForIssue);
            var genesis = await CreateGenesisAsync(fixture.Codec, store);
            var reusedRequestId = CreatePayload(
                O46BootstrapJournalPhase.PreparedForIssue,
                serviceInstanceId: ServiceInstanceId,
                challengeRequestId: ChallengeRequestId,
                challengeId: Guid.CreateVersion7(),
                issueVerifier: verifier);
            var preparedReused = fixture.Codec.Protect(
                1, O46JournalRecordState.Prepared, genesis.RecordHash, reusedRequestId);

            await Assert.ThrowsAsync<InvalidDataException>(
                () => store.PublishPreparedAsync(preparedReused));
            Assert.False(File.Exists(Path.Combine(fixture.Root, "prepared", "pending.jrn")));

            var changedHash = "changed-owner-final-hash";
            var mutatedOwner = CreatePayload(
                O46BootstrapJournalPhase.PreparedForIssue,
                serviceInstanceId: ServiceInstanceId,
                challengeRequestId: Guid.CreateVersion7(),
                challengeId: Guid.CreateVersion7(),
                issueVerifier: verifier) with
            {
                PasswordHash = changedHash,
                ClaimRequestFingerprint = O46RequestFingerprint.CreateClaim(
                    InstallationId, SetupOperationId, AccountId, OwnerName, "Initial Owner",
                    "owner@example.invalid", changedHash, O46JournalPayload.CurrentPasswordHashVersion)
            };
            var preparedMutated = fixture.Codec.Protect(
                1, O46JournalRecordState.Prepared, genesis.RecordHash, mutatedOwner);

            await Assert.ThrowsAsync<InvalidDataException>(
                () => store.PublishPreparedAsync(preparedMutated));
            Assert.False(File.Exists(Path.Combine(fixture.Root, "prepared", "pending.jrn")));
            Assert.Equal(0UL, (await store.ReadSnapshotAsync()).Recovery.AuthoritativeTpmCounter);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(verifier);
            fixture.Delete();
        }
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Genesis_prepared_increment_and_finalize_preserve_exact_monotonic_chain()
    {
        if (!OperatingSystem.IsWindows())
            return;

        var fixture = CreateFixture();
        try
        {
            await using var store = fixture.Store;
            var genesis = await CreateGenesisAsync(fixture.Codec, store);
            var prepared = ProtectNext(fixture.Codec, 1, genesis.RecordHash);

            var preparedMetadata = await store.PublishPreparedAsync(prepared);
            Assert.Equal(O46JournalRecordState.Prepared, preparedMetadata.State);
            Assert.Equal(0UL, fixture.Counter.Value);

            var counterDecision = await store.IncrementPendingCounterOnceAsync();
            Assert.Equal(O46JournalRecoveryDisposition.FinalizeExactPreparedRecord,
                counterDecision.Disposition);
            Assert.Equal(1UL, fixture.Counter.Value);

            var committed = await store.FinalizePreparedAsync();
            Assert.Equal(O46JournalRecordState.Committed, committed.State);
            Assert.Equal(1L, committed.Sequence);

            var snapshot = await store.ReadSnapshotAsync();
            var decision = O46JournalRecoveryClassifier.Classify(snapshot.Recovery);
            Assert.Equal(O46JournalRecoveryDisposition.Healthy, decision.Disposition);
            Assert.Equal(1UL, snapshot.Recovery.AuthoritativeTpmCounter);
            Assert.Equal(2, snapshot.Recovery.CommittedRecords.Count);
            Assert.Null(snapshot.PreparedRecord);
        }
        finally
        {
            fixture.Delete();
        }
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Lost_TPM_increment_acknowledgement_is_resolved_by_counter_read_without_second_increment()
    {
        if (!OperatingSystem.IsWindows())
            return;

        var fixture = CreateFixture();
        try
        {
            await using var store = fixture.Store;
            var genesis = await CreateGenesisAsync(fixture.Codec, store);
            await store.PublishPreparedAsync(ProtectNext(fixture.Codec, 1, genesis.RecordHash));

            fixture.Counter.ThrowAfterIncrement = true;
            var decision = await store.IncrementPendingCounterOnceAsync();

            Assert.Equal(O46JournalRecoveryDisposition.FinalizeExactPreparedRecord, decision.Disposition);
            Assert.Equal(1UL, fixture.Counter.Value);
            Assert.Equal(1, fixture.Counter.IncrementCallCount);

            var committed = await store.FinalizePreparedAsync();
            Assert.Equal(O46JournalRecordState.Committed, committed.State);
            Assert.Equal(1L, committed.Sequence);

            var snapshot = await store.ReadSnapshotAsync();
            Assert.Equal(O46JournalRecoveryDisposition.Healthy,
                O46JournalRecoveryClassifier.Classify(snapshot.Recovery).Disposition);
            Assert.Equal(1, fixture.Counter.IncrementCallCount);
        }
        finally
        {
            fixture.Delete();
        }
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Unchanged_TPM_counter_allows_only_same_pending_transition_retry()
    {
        if (!OperatingSystem.IsWindows())
            return;

        var fixture = CreateFixture();
        try
        {
            await using var store = fixture.Store;
            var genesis = await CreateGenesisAsync(fixture.Codec, store);
            await store.PublishPreparedAsync(ProtectNext(fixture.Codec, 1, genesis.RecordHash));

            fixture.Counter.ThrowBeforeIncrement = true;
            var firstDecision = await store.IncrementPendingCounterOnceAsync();
            Assert.Equal(O46JournalRecoveryDisposition.RetryExactPendingTransition,
                firstDecision.Disposition);
            Assert.Equal(0UL, fixture.Counter.Value);
            Assert.Equal(1, fixture.Counter.IncrementCallCount);

            fixture.Counter.ThrowBeforeIncrement = false;
            var retryDecision = await store.IncrementPendingCounterOnceAsync();
            Assert.Equal(O46JournalRecoveryDisposition.FinalizeExactPreparedRecord,
                retryDecision.Disposition);
            Assert.Equal(1UL, fixture.Counter.Value);
            Assert.Equal(2, fixture.Counter.IncrementCallCount);

            await store.FinalizePreparedAsync();
            var snapshot = await store.ReadSnapshotAsync();
            Assert.Equal(O46JournalRecoveryDisposition.Healthy,
                O46JournalRecoveryClassifier.Classify(snapshot.Recovery).Disposition);
        }
        finally
        {
            fixture.Delete();
        }
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Unexpected_committed_directory_entry_is_rejected_fail_closed()
    {
        if (!OperatingSystem.IsWindows())
            return;

        var fixture = CreateFixture();
        try
        {
            await using var store = fixture.Store;
            await CreateGenesisAsync(fixture.Codec, store);
            var committedDirectory = Path.Combine(fixture.Root, "committed");
            Directory.CreateDirectory(Path.Combine(committedDirectory, "unexpected-subdirectory"));

            await Assert.ThrowsAsync<UnauthorizedAccessException>(
                async () => await store.ReadSnapshotAsync());
        }
        finally
        {
            fixture.Delete();
        }
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Repeated_finalize_cleans_only_the_exact_stale_prepared_copy()
    {
        if (!OperatingSystem.IsWindows())
            return;

        var fixture = CreateFixture();
        try
        {
            await using var store = fixture.Store;
            var genesis = await CreateGenesisAsync(fixture.Codec, store);
            var prepared = ProtectNext(fixture.Codec, 1, genesis.RecordHash);
            await store.PublishPreparedAsync(prepared);
            var counterDecision = await store.IncrementPendingCounterOnceAsync();
            Assert.Equal(O46JournalRecoveryDisposition.FinalizeExactPreparedRecord,
                counterDecision.Disposition);

            var firstCommitted = await store.FinalizePreparedAsync();

            // Simulate process interruption after COMMITTED publication but
            // before the PREPARED file was deleted.
            var stalePreparedPath = Path.Combine(fixture.Root, "prepared", "pending.jrn");
            var stalePreparedBytes = fixture.Codec.SerializeProtectedRecord(prepared);
            try
            {
                await File.WriteAllBytesAsync(stalePreparedPath, stalePreparedBytes);
            }
            finally
            {
                CryptographicOperations.ZeroMemory(stalePreparedBytes);
            }

            var repeated = await store.FinalizePreparedAsync();
            Assert.Equal(firstCommitted.RecordHash, repeated.RecordHash);
            Assert.False(File.Exists(stalePreparedPath));

            var snapshot = await store.ReadSnapshotAsync();
            Assert.Equal(O46JournalRecoveryDisposition.Healthy,
                O46JournalRecoveryClassifier.Classify(snapshot.Recovery).Disposition);
            Assert.Equal(2, snapshot.Recovery.CommittedRecords.Count);
        }
        finally
        {
            fixture.Delete();
        }
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Counter_ahead_without_exact_prepared_record_is_never_reconstructed()
    {
        if (!OperatingSystem.IsWindows())
            return;

        var fixture = CreateFixture();
        try
        {
            await using var store = fixture.Store;
            await CreateGenesisAsync(fixture.Codec, store);
            fixture.Counter.Value = 2;

            var snapshot = await store.ReadSnapshotAsync();
            Assert.Equal(O46JournalRecoveryDisposition.Blocked,
                O46JournalRecoveryClassifier.Classify(snapshot.Recovery).Disposition);
        }
        finally
        {
            fixture.Delete();
        }
    }

    private static async Task<O46JournalRecord> CreateGenesisAsync(
        O46JournalRecordCodec codec,
        O46DurableJournalFileStore store)
    {
        var genesis = codec.Protect(
            0,
            O46JournalRecordState.Committed,
            O46JournalConstants.GenesisPreviousHash,
            CreatePayload(O46BootstrapJournalPhase.PreparedForIssue));

        return await store.CreateGenesisAsync(genesis);
    }

    private static O46ProtectedJournalRecord ProtectNext(
        O46JournalRecordCodec codec,
        long sequence,
        string previousHash) =>
        codec.Protect(
            sequence,
            O46JournalRecordState.Prepared,
            previousHash,
            CreatePayload(O46BootstrapJournalPhase.Issued));

    private static O46JournalPayload CreatePayload(
        O46BootstrapJournalPhase phase,
        Guid? serviceInstanceId = null,
        Guid? challengeRequestId = null,
        Guid? challengeId = null,
        byte[]? issueVerifier = null) =>
        new(
            InstallationId,
            SetupOperationId,
            challengeRequestId ?? ChallengeRequestId,
            challengeId ?? ChallengeId,
            O46JournalPayload.CurrentContractVersion,
            O46JournalPayload.CurrentPurpose,
            issueVerifier is null
                ? IssueFingerprint
                : O46RequestFingerprint.CreateIssue(
                    InstallationId, SetupOperationId,
                    challengeRequestId ?? ChallengeRequestId,
                    challengeId ?? ChallengeId, OwnerSid,
                    O46JournalPayload.CurrentPurpose, issueVerifier,
                    O46JournalPayload.CurrentContractVersion),
            ClaimFingerprint,
            AccountId,
            OwnerName,
            OwnerHash,
            O46JournalPayload.CurrentPasswordHashVersion,
            "Initial Owner",
            "owner@example.invalid",
            new WindowsLogonSessionBinding(
                OwnerSid, 0x1234, 1, serviceInstanceId ?? ServiceInstanceId),
            phase,
            null);

    private static string Digest(string value) =>
        Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(value))).ToLowerInvariant();

    private static Fixture CreateFixture()
    {
        var root = Path.Combine(Path.GetTempPath(), "MDGsm-O46-Store-Test-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        var codec = new O46JournalRecordCodec(new TestOnlyAesGcmProtector());
        var counter = new TestOnlyMonotonicCounter();
        var policy = new TestOnlyDirectoryPolicy(root, InstallationId);
        var store = new O46DurableJournalFileStore(root, InstallationId, codec, counter, policy);
        return new Fixture(root, codec, counter, store);
    }

    private sealed record Fixture(
        string Root,
        O46JournalRecordCodec Codec,
        TestOnlyMonotonicCounter Counter,
        O46DurableJournalFileStore Store)
    {
        public void Delete()
        {
            try
            {
                if (Directory.Exists(Root))
                    Directory.Delete(Root, recursive: true);
            }
            catch
            {
                // Best-effort cleanup of an isolated CI temp directory only.
            }
        }
    }

    private sealed class TestOnlyDirectoryPolicy(string root, Guid installationId)
        : IO46JournalDirectoryPolicy
    {
        public void ValidateRoot(string directory, Guid requestedInstallationId)
        {
            if (requestedInstallationId != installationId ||
                !string.Equals(Path.GetFullPath(directory), Path.GetFullPath(root), StringComparison.OrdinalIgnoreCase) ||
                !Directory.Exists(root))
                throw new UnauthorizedAccessException("Test-only Journal root validation failed.");
        }

        public void ValidateInheritedChild(string directory)
        {
            if (!Directory.Exists(directory) ||
                (File.GetAttributes(directory) & FileAttributes.ReparsePoint) != 0)
                throw new UnauthorizedAccessException("Test-only Journal child validation failed.");
        }
    }

    private sealed class TestOnlyMonotonicCounter : IO46MonotonicCounter
    {
        public ulong Value { get; set; }
        public bool ThrowAfterIncrement { get; set; }
        public bool ThrowBeforeIncrement { get; set; }
        public int IncrementCallCount { get; private set; }

        public Exception? ReadFailure { get; set; }

        public Task<ulong> ReadAsync(CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            if (ReadFailure is not null)
                return Task.FromException<ulong>(ReadFailure);
            return Task.FromResult(Value);
        }

        public Task IncrementOnceAsync(CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            IncrementCallCount++;
            if (ThrowBeforeIncrement)
                throw new IOException("test-only lost/failed increment response before counter advance");

            Value++;
            if (ThrowAfterIncrement)
                throw new IOException("test-only lost increment acknowledgement after counter advance");

            return Task.CompletedTask;
        }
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

            var plaintext = new byte[protectedEnvelope.Length - 28];
            try
            {
                using var aes = new AesGcm(TestKey, 16);
                aes.Decrypt(
                    protectedEnvelope[..12],
                    protectedEnvelope[28..],
                    protectedEnvelope.Slice(12, 16),
                    plaintext,
                    expectedAssociatedData);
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
