using System.Data.Common;
using System.Text.Json;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using MDGsm.IdentityAccess.Application;
using MDGsm.Application.Setup;
using MDGsm.IdentityAccess.Domain;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

public sealed class O46InitialProductOwnerBootstrapCoordinatorTests
{
    private static readonly Guid InstallationId =
        Guid.Parse("018f0000-0000-7000-8000-000000000046");
    private static readonly Guid SetupOperationId =
        Guid.Parse("018f0000-0000-7000-8000-000000000047");
    private static readonly WindowsLogonSessionBinding ValidBinding =
        new("S-1-5-21-1-2-3-1001", 0x1234, 1, Guid.NewGuid());

    private static readonly O46InitialProductOwnerInput ValidInput =
        new("owner", "LongEnoughPassword!2026", "Initial Owner", "owner@example.invalid");

    [Fact]
    public async Task Initial_owner_operation_uses_installer_setup_id_and_persists_the_submitted_profile()
    {
        var service = new O46ServiceProcessIdentity();
        var binding = ValidBinding with { ServiceInstanceId = service.ServiceInstanceId };
        var journal = new FakeJournal();
        var routines = new FakeRoutinePort();
        var hasher = new FakePasswordHasher();
        var coordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, hasher, service, InstallationId, SetupOperationId);

        using var issued = await coordinator.IssueInitialOwnerAsync(ValidInput, binding);

        Assert.Equal(SetupOperationId, journal.Latest!.Payload.SetupOperationId);
        Assert.Equal(SetupOperationId, routines.IssueRequests.Single().SetupOperationId);
        Assert.Equal(ValidInput.DisplayName, journal.Latest.Payload.DisplayName);
        Assert.Equal(ValidInput.Email, journal.Latest.Payload.Email);
        Assert.True(EmailAddressPolicy.IsSingleMailboxAddress(journal.Latest.Payload.Email));
    }

    [Theory]
    [InlineData("not-an-email")]
    [InlineData("Owner <owner@example.invalid>")]
    [InlineData("owner@example.invalid,other@example.invalid")]
    [InlineData(" owner@example.invalid")]
    [InlineData("owner@example.invalid\r\nBcc:other@example.invalid")]
    public async Task Issue_rejects_non_single_mailbox_recovery_address_before_hash_or_database(string email)
    {
        var service = new O46ServiceProcessIdentity();
        var binding = ValidBinding with { ServiceInstanceId = service.ServiceInstanceId };
        var journal = new FakeJournal();
        var routines = new FakeRoutinePort();
        var hasher = new FakePasswordHasher();
        var coordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, hasher, service, InstallationId, SetupOperationId);

        await Assert.ThrowsAsync<ArgumentException>(() =>
            coordinator.IssueInitialOwnerAsync(ValidInput with { Email = email }, binding));

        Assert.Null(journal.Latest);
        Assert.Equal(0, hasher.HashCalls);
        Assert.Empty(routines.IssueRequests);
    }

    [Fact]
    public async Task Issue_rejects_null_recovery_email_before_hash_or_database()
    {
        var service = new O46ServiceProcessIdentity();
        var binding = ValidBinding with { ServiceInstanceId = service.ServiceInstanceId };
        var journal = new FakeJournal();
        var routines = new FakeRoutinePort();
        var hasher = new FakePasswordHasher();
        var coordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, hasher, service, InstallationId, SetupOperationId);

        await Assert.ThrowsAsync<ArgumentException>(() =>
            coordinator.IssueInitialOwnerAsync(ValidInput with { Email = null! }, binding));

        Assert.Null(journal.Latest);
        Assert.Equal(0, hasher.HashCalls);
        Assert.Empty(routines.IssueRequests);
    }

    [Fact]
    public async Task Issue_rejects_missing_display_name_before_hash_or_database()
    {
        var service = new O46ServiceProcessIdentity();
        var binding = ValidBinding with { ServiceInstanceId = service.ServiceInstanceId };
        var journal = new FakeJournal();
        var routines = new FakeRoutinePort();
        var hasher = new FakePasswordHasher();
        var coordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, hasher, service, InstallationId, SetupOperationId);

        await Assert.ThrowsAsync<ArgumentException>(() =>
            coordinator.IssueInitialOwnerAsync(ValidInput with { DisplayName = " " }, binding));

        Assert.Null(journal.Latest);
        Assert.Equal(0, hasher.HashCalls);
        Assert.Empty(routines.IssueRequests);
    }

    [Fact]
    public async Task Issue_and_claim_replay_only_exact_requests_and_hash_password_once()
    {
        var service = new O46ServiceProcessIdentity();
        var binding = ValidBinding with { ServiceInstanceId = service.ServiceInstanceId };
        var journal = new FakeJournal();
        var routines = new FakeRoutinePort
        {
            ThrowUnknownOnFirstIssue = true,
            ThrowUnknownOnFirstClaim = true
        };
        var hasher = new FakePasswordHasher();
        var coordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, hasher, service, InstallationId, SetupOperationId);

        using var issued = await coordinator.IssueInitialOwnerAsync(ValidInput, binding);

        Assert.Equal(2, routines.IssueRequests.Count);
        AssertIssueRequestsAreIdentical(routines.IssueRequests[0], routines.IssueRequests[1]);
        Assert.Equal(1, hasher.HashCalls);
        Assert.Equal(O46BootstrapJournalPhase.Issued, journal.Latest!.Payload.Phase);
        Assert.Equal(issued.ChallengeId, routines.IssueRequests[0].ChallengeId);
        Assert.Equal(32, issued.RawChallenge.Length);

        var rawForClaim = issued.RawChallenge.ToArray();
        var expectedRawChallenge = rawForClaim.ToArray();
        try
        {
            var claim = await coordinator.ClaimInitialOwnerAsync(
                issued.ChallengeId, rawForClaim, binding);

            Assert.Equal(2, routines.ClaimRequests.Count);
            AssertClaimRequestsAreIdentical(routines.ClaimRequests[0], routines.ClaimRequests[1]);
            Assert.Equal(expectedRawChallenge, routines.ClaimRequests[0].RawChallenge);
            Assert.Equal(1, hasher.HashCalls);
            Assert.Equal(journal.Latest!.Payload.AccountId, claim.AccountId);
            Assert.Equal(O46BootstrapJournalPhase.Claimed, journal.Latest.Payload.Phase);
            Assert.Equal(claim.ReceiptId, journal.Latest.Payload.ReceiptId);
            Assert.All(rawForClaim, value => Assert.Equal(0, value));

            var replayChallenge = issued.RawChallenge.ToArray();
            try
            {
                var replayed = await coordinator.ClaimInitialOwnerAsync(
                    issued.ChallengeId, replayChallenge, binding);
                Assert.Equal(claim.AccountId, replayed.AccountId);
                Assert.Equal(claim.ReceiptId, replayed.ReceiptId);
                Assert.Equal(3, routines.ClaimRequests.Count);
                AssertClaimRequestsAreIdentical(routines.ClaimRequests[1], routines.ClaimRequests[2]);
                Assert.Equal(O46BootstrapJournalPhase.Claimed, journal.Latest!.Payload.Phase);
                Assert.Equal(4, journal.Phases.Count);
                Assert.All(replayChallenge, value => Assert.Equal(0, value));
            }
            finally
            {
                CryptographicOperations.ZeroMemory(replayChallenge);
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(expectedRawChallenge);
            CryptographicOperations.ZeroMemory(rawForClaim);
        }

        AssertJournalNeverContainsChallengeMaterial(journal.Latest!.Payload);
        Assert.Equal(
            new[]
            {
                O46BootstrapJournalPhase.PreparedForIssue,
                O46BootstrapJournalPhase.Issued,
                O46BootstrapJournalPhase.PreparedForClaim,
                O46BootstrapJournalPhase.Claimed
            },
            journal.Phases);
    }

    [Fact]
    public async Task Pipe_dispatcher_completes_one_issue_and_claim_exchange_without_echoing_secrets()
    {
        var service = new O46ServiceProcessIdentity();
        var binding = ValidBinding with { ServiceInstanceId = service.ServiceInstanceId };
        var journal = new FakeJournal();
        var routines = new FakeRoutinePort();
        var hasher = new FakePasswordHasher();
        var application = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, hasher, service, InstallationId, SetupOperationId);
        var setupReceiptWriter = new CapturingSetupReceiptWriter();
        var dispatcher = new O46OwnerBootstrapPipeDispatcher(application, setupReceiptWriter, new FakeInputSnapshotStore());

        byte[] issueRequest = Encoding.UTF8.GetBytes(
            """{"protocolVersion":1,"operation":"issue","username":"owner","password":"LongEnoughPassword!2026","displayName":"Initial Owner","email":"owner@example.invalid"}""");
        byte[]? issueReply = null;
        byte[]? challenge = null;
        byte[]? claimRequest = null;
        byte[]? claimReply = null;
        try
        {
            issueReply = await dispatcher.DispatchAsync(issueRequest, binding);
            Assert.All(issueRequest, value => Assert.Equal(0, value));

            using (var issueDocument = JsonDocument.Parse(issueReply))
            {
                var root = issueDocument.RootElement;
                Assert.Equal("challenge-issued", root.GetProperty("status").GetString());
                Assert.Equal(O46OwnerBootstrapPipeDispatcher.ProtocolVersion,
                    root.GetProperty("protocolVersion").GetInt32());
                Assert.True(root.TryGetProperty("challenge", out var challengeElement));
                challenge = challengeElement.GetBytesFromBase64();
                Assert.Equal(32, challenge.Length);
                Assert.False(root.TryGetProperty("password", out _));
                Assert.False(root.TryGetProperty("passwordHash", out _));
            }

            var challengeId = routines.IssueRequests.Single().ChallengeId;
            var claimObject = new
            {
                protocolVersion = O46OwnerBootstrapPipeDispatcher.ProtocolVersion,
                operation = "claim",
                challengeId = challengeId.ToString("D"),
                challenge = Convert.ToBase64String(challenge)
            };
            claimRequest = JsonSerializer.SerializeToUtf8Bytes(
                claimObject,
                new JsonSerializerOptions { PropertyNamingPolicy = JsonNamingPolicy.CamelCase });

            claimReply = await dispatcher.DispatchAsync(claimRequest, binding);
            Assert.All(claimRequest, value => Assert.Equal(0, value));

            using var claimDocument = JsonDocument.Parse(claimReply);
            var claimRoot = claimDocument.RootElement;
            Assert.Equal("claimed", claimRoot.GetProperty("status").GetString());
            Assert.Equal(O46BootstrapJournalPhase.Claimed, journal.Latest!.Payload.Phase);
            Assert.Equal(1, setupReceiptWriter.WriteCalls);
            Assert.Equal(journal.Latest.Payload.AccountId, setupReceiptWriter.AccountId);
            Assert.Equal(journal.Latest.Payload.ReceiptId, setupReceiptWriter.ReceiptId);
            Assert.Equal(challenge, routines.ClaimRequests.Single().RawChallenge);
            Assert.False(claimRoot.TryGetProperty("challenge", out _));
            Assert.False(claimRoot.TryGetProperty("passwordHash", out _));
            Assert.Equal(1, hasher.HashCalls);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(issueRequest);
            if (issueReply is not null) CryptographicOperations.ZeroMemory(issueReply);
            if (challenge is not null) CryptographicOperations.ZeroMemory(challenge);
            if (claimRequest is not null) CryptographicOperations.ZeroMemory(claimRequest);
            if (claimReply is not null) CryptographicOperations.ZeroMemory(claimReply);
        }
    }

    [Fact]
    public async Task Pipe_dispatcher_maps_database_failures_to_sanitized_unavailable_and_clears_request()
    {
        var dispatcher = new O46OwnerBootstrapPipeDispatcher(
            new FailingDatabaseBootstrapApplication(), new CapturingSetupReceiptWriter(), new FakeInputSnapshotStore());
        var binding = ValidBinding;
        byte[] request = Encoding.UTF8.GetBytes(
            """{"protocolVersion":1,"operation":"issue","username":"owner","password":"Sensitive-Password-Sentinel","displayName":"Initial Owner","email":"owner@example.invalid"}""");

        var response = await dispatcher.DispatchAsync(request, binding);
        try
        {
            Assert.All(request, value => Assert.Equal(0, value));
            using var document = JsonDocument.Parse(response);
            Assert.Equal("unavailable", document.RootElement.GetProperty("status").GetString());
            var replyText = Encoding.UTF8.GetString(response);
            Assert.DoesNotContain("database-secret-sentinel", replyText, StringComparison.Ordinal);
            Assert.DoesNotContain("Sensitive-Password-Sentinel", replyText, StringComparison.Ordinal);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(response);
        }
    }

    [Fact]
    public async Task Pipe_dispatcher_rejects_duplicate_or_unexpected_properties_before_any_operation()
    {
        var service = new O46ServiceProcessIdentity();
        var binding = ValidBinding with { ServiceInstanceId = service.ServiceInstanceId };
        var journal = new FakeJournal();
        var routines = new FakeRoutinePort();
        var application = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, new FakePasswordHasher(), service, InstallationId);
        var dispatcher = new O46OwnerBootstrapPipeDispatcher(application);

        byte[] duplicateRequest = Encoding.UTF8.GetBytes(
            """{"protocolVersion":1,"operation":"issue","operation":"claim","username":"owner","password":"LongEnoughPassword!2026"}""");
        byte[] unexpectedRequest = Encoding.UTF8.GetBytes(
            """{"protocolVersion":1,"operation":"issue","username":"owner","password":"LongEnoughPassword!2026","rawChallenge":"forbidden"}""");
        try
        {
            var duplicateReply = await dispatcher.DispatchAsync(duplicateRequest, binding);
            var unexpectedReply = await dispatcher.DispatchAsync(unexpectedRequest, binding);

            Assert.All(duplicateRequest, value => Assert.Equal(0, value));
            Assert.All(unexpectedRequest, value => Assert.Equal(0, value));
            using var duplicateDocument = JsonDocument.Parse(duplicateReply);
            using var unexpectedDocument = JsonDocument.Parse(unexpectedReply);
            Assert.Equal("invalid-request", duplicateDocument.RootElement.GetProperty("status").GetString());
            Assert.Equal("invalid-request", unexpectedDocument.RootElement.GetProperty("status").GetString());
            Assert.Empty(routines.IssueRequests);
            Assert.Equal(0, journal.InitializeCalls);

            CryptographicOperations.ZeroMemory(duplicateReply);
            CryptographicOperations.ZeroMemory(unexpectedReply);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(duplicateRequest);
            CryptographicOperations.ZeroMemory(unexpectedRequest);
        }
    }

    [Fact]
    public async Task Lost_raw_challenge_is_reissued_with_new_challenge_ids_but_same_owner_and_final_hash()
    {
        var service = new O46ServiceProcessIdentity();
        var binding = ValidBinding with { ServiceInstanceId = service.ServiceInstanceId };
        var journal = new FakeJournal();
        var routines = new FakeRoutinePort();
        var hasher = new FakePasswordHasher();
        var coordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, hasher, service, InstallationId);

        using var first = await coordinator.IssueInitialOwnerAsync(ValidInput, binding);
        var firstPayload = journal.Latest!.Payload;
        var firstRequest = routines.IssueRequests.Single();
        var staleChallengeId = first.ChallengeId;
        var staleRawChallenge = first.RawChallenge.ToArray();
        first.Dispose(); // The first raw Challenge was not delivered/was lost.

        using var second = await coordinator.IssueInitialOwnerAsync(ValidInput, binding);
        var secondPayload = journal.Latest!.Payload;
        var secondRequest = routines.IssueRequests.Last();

        await Assert.ThrowsAsync<UnauthorizedAccessException>(() =>
            coordinator.ClaimInitialOwnerAsync(staleChallengeId, staleRawChallenge, binding));
        Assert.All(staleRawChallenge, value => Assert.Equal(0, value));

        Assert.Equal(first.SetupOperationId, second.SetupOperationId);
        Assert.NotEqual(first.ChallengeId, second.ChallengeId);
        Assert.NotEqual(firstRequest.ChallengeRequestId, secondRequest.ChallengeRequestId);
        Assert.NotEqual(firstRequest.ChallengeId, secondRequest.ChallengeId);
        Assert.NotEqual(firstRequest.RequestFingerprint, secondRequest.RequestFingerprint);
        Assert.NotEqual(firstRequest.Verifier, secondRequest.Verifier);

        Assert.Equal(firstPayload.AccountId, secondPayload.AccountId);
        Assert.Equal(firstPayload.Username, secondPayload.Username);
        Assert.Equal(firstPayload.PasswordHash, secondPayload.PasswordHash);
        Assert.Equal(firstPayload.PasswordHashVersion, secondPayload.PasswordHashVersion);
        Assert.Equal(firstPayload.ClaimRequestFingerprint, secondPayload.ClaimRequestFingerprint);
        Assert.Equal(firstPayload.SetupOperationId, secondPayload.SetupOperationId);
        Assert.Equal(1, hasher.HashCalls);
        Assert.Equal(1, hasher.VerifyCalls);
        Assert.Equal(2, routines.IssueRequests.Count);
        Assert.Equal(
            new[]
            {
                O46BootstrapJournalPhase.PreparedForIssue,
                O46BootstrapJournalPhase.Issued,
                O46BootstrapJournalPhase.PreparedForIssue,
                O46BootstrapJournalPhase.Issued
            },
            journal.Phases);
    }

    [Fact]
    public async Task Read_only_status_reports_claim_recovery_without_touching_database_or_journal()
    {
        var service = new O46ServiceProcessIdentity();
        var binding = ValidBinding with { ServiceInstanceId = service.ServiceInstanceId };
        var journal = new FakeJournal();
        var routines = new FakeRoutinePort();
        var hasher = new FakePasswordHasher();
        var coordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, hasher, service, InstallationId);

        using var issued = await coordinator.IssueInitialOwnerAsync(ValidInput, binding);
        await journal.AppendAsync(journal.Latest!.Payload with { Phase = O46BootstrapJournalPhase.PreparedForClaim });
        var phasesBefore = journal.Phases.ToArray();

        var status = await coordinator.InspectRecoveryStatusAsync(binding);

        Assert.Equal(O46OwnerBootstrapRecoveryStatus.RecoveryRequired, status);
        Assert.Equal(phasesBefore, journal.Phases);
        Assert.Empty(routines.ClaimRequests);
        Assert.Single(routines.IssueRequests);
        Assert.Equal(1, hasher.HashCalls);
        Assert.Equal(0, hasher.VerifyCalls);
    }

    [Fact]
    public async Task Explicit_recovery_refuses_preclaim_issue_phase_without_mutating_journal_or_database()
    {
        var service = new O46ServiceProcessIdentity();
        var binding = ValidBinding with { ServiceInstanceId = service.ServiceInstanceId };
        var journal = new FakeJournal();
        var routines = new FakeRoutinePort();
        var hasher = new FakePasswordHasher();
        var payload = CreatePayload(binding, O46BootstrapJournalPhase.PreparedForIssue);
        var coordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, hasher, service, InstallationId, payload.SetupOperationId);

        await journal.InitializeAsync(payload);
        await journal.AppendAsync(journal.Latest!.Payload with { Phase = O46BootstrapJournalPhase.Issued });

        await Assert.ThrowsAsync<O46BootstrapRecoveryNotAvailableException>(
            () => coordinator.RecoverInitialOwnerAsync(binding));
        var otherLogon = binding with { UserSid = "S-1-5-21-999-888-777-1002" };
        await Assert.ThrowsAsync<UnauthorizedAccessException>(
            () => coordinator.RecoverInitialOwnerAsync(otherLogon));

        Assert.Equal(O46BootstrapJournalPhase.Issued, journal.Latest!.Payload.Phase);
        Assert.Empty(routines.ClaimRequests);
        Assert.Empty(routines.IssueRequests);
        Assert.Equal(0, hasher.HashCalls);
        Assert.Equal(0, hasher.VerifyCalls);
    }

    [Fact]
    public async Task Ordinary_issue_resume_cannot_reconcile_a_prepared_claim_without_explicit_owner_action()
    {
        var service = new O46ServiceProcessIdentity();
        var binding = ValidBinding with { ServiceInstanceId = service.ServiceInstanceId };
        var journal = new FakeJournal();
        var routines = new FakeRoutinePort();
        var hasher = new FakePasswordHasher();
        var payload = CreatePayload(binding, O46BootstrapJournalPhase.PreparedForIssue);
        var coordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, hasher, service, InstallationId, payload.SetupOperationId);

        await journal.InitializeAsync(payload);
        await journal.AppendAsync(journal.Latest!.Payload with { Phase = O46BootstrapJournalPhase.Issued });
        await journal.AppendAsync(journal.Latest!.Payload with { Phase = O46BootstrapJournalPhase.PreparedForClaim });

        await Assert.ThrowsAsync<O46BootstrapRecoveryActionRequiredException>(
            () => coordinator.ResumeInitialOwnerAsync(ValidInput, binding));

        Assert.Equal(O46BootstrapJournalPhase.PreparedForClaim, journal.Latest!.Payload.Phase);
        Assert.Equal(3, journal.Phases.Count);
        Assert.Empty(routines.ClaimRequests);
        Assert.Empty(routines.IssueRequests);
        Assert.Equal(0, hasher.VerifyCalls);
        Assert.Equal(0, hasher.HashCalls);
    }

    [Fact]
    public async Task Cold_resume_after_prepared_claim_revokes_old_challenge_and_reissues_same_owner_operation()
    {
        var service = new O46ServiceProcessIdentity();
        var binding = ValidBinding with { ServiceInstanceId = service.ServiceInstanceId };
        var journal = new FakeJournal();
        var routines = new FakeRoutinePort();
        var hasher = new FakePasswordHasher();
        var coordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, hasher, service, InstallationId);

        using var first = await coordinator.IssueInitialOwnerAsync(ValidInput, binding);
        var original = journal.Latest!.Payload;
        await journal.AppendAsync(original with { Phase = O46BootstrapJournalPhase.PreparedForClaim });

        var resumed = await coordinator.RecoverInitialOwnerAsync(binding);
        Assert.NotNull(resumed.Challenge);
        Assert.Null(resumed.Claim);
        Assert.Equal(first.SetupOperationId, resumed.Challenge!.SetupOperationId);
        Assert.NotEqual(first.ChallengeId, resumed.Challenge.ChallengeId);
        Assert.Equal(original.AccountId, journal.Latest!.Payload.AccountId);
        Assert.Equal(original.PasswordHash, journal.Latest.Payload.PasswordHash);
        Assert.Equal(original.ClaimRequestFingerprint, journal.Latest.Payload.ClaimRequestFingerprint);
        Assert.Equal(O46BootstrapJournalPhase.Issued, journal.Latest.Payload.Phase);
        Assert.Null(routines.ClaimRequests[0].RawChallenge);
        Assert.Equal(2, routines.IssueRequests.Count);
        Assert.Equal(1, hasher.HashCalls);
        Assert.Equal(0, hasher.VerifyCalls);
        Assert.Equal(first.SetupOperationId, routines.IssueRequests[1].SetupOperationId);
        Assert.NotEqual(first.ChallengeId, routines.IssueRequests[1].ChallengeId);
        resumed.Challenge.Dispose();
    }

    [Fact]
    public async Task Cold_resume_after_database_commit_returns_only_exact_committed_match()
    {
        var service = new O46ServiceProcessIdentity();
        var binding = ValidBinding with { ServiceInstanceId = service.ServiceInstanceId };
        var journal = new FakeJournal();
        var routines = new FakeRoutinePort();
        var hasher = new FakePasswordHasher();
        var coordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, hasher, service, InstallationId);

        using var issued = await coordinator.IssueInitialOwnerAsync(ValidInput, binding);
        var original = journal.Latest!.Payload;
        await journal.AppendAsync(original with { Phase = O46BootstrapJournalPhase.PreparedForClaim });

        var rawChallenge = issued.RawChallenge.ToArray();
        var claimFingerprint = Convert.FromHexString(original.ClaimRequestFingerprint);
        O46ClaimOwnerResult simulatedCommit;
        try
        {
            simulatedCommit = await routines.ClaimAsync(new O46ClaimOwnerRequest(
                original.InstallationId,
                original.SetupOperationId,
                original.ChallengeId,
                binding.UserSid,
                original.Purpose,
                rawChallenge,
                original.AccountId,
                original.Username,
                original.PasswordHash,
                original.DisplayName,
                original.Email,
                claimFingerprint));
        }
        finally
        {
            CryptographicOperations.ZeroMemory(rawChallenge);
            CryptographicOperations.ZeroMemory(claimFingerprint);
        }

        // Simulate the durable Journal still ending at PREPARED_FOR_CLAIM
        // after PostgreSQL committed but before the local COMMITTED append,
        // followed by a service restart in the exact same Windows logon session.
        journal.SimulateServiceRestartForTest(Guid.CreateVersion7());
        var restartedService = new O46ServiceProcessIdentity();
        var restartedBinding = binding with { ServiceInstanceId = restartedService.ServiceInstanceId };
        var restartedCoordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, hasher, restartedService, InstallationId, original.SetupOperationId);
        var resumed = await restartedCoordinator.RecoverInitialOwnerAsync(restartedBinding);
        Assert.Null(resumed.Challenge);
        Assert.NotNull(resumed.Claim);
        Assert.Equal("COMMITTED_MATCH", resumed.Claim!.Outcome);
        Assert.Equal(original.AccountId, resumed.Claim.AccountId);
        Assert.Equal(simulatedCommit.ReceiptId, resumed.Claim.ReceiptId);
        Assert.Equal(O46BootstrapJournalPhase.Claimed, journal.Latest!.Payload.Phase);
        Assert.Equal(resumed.Claim.ReceiptId, journal.Latest.Payload.ReceiptId);
        Assert.Equal(restartedService.ServiceInstanceId, journal.Latest.Payload.ClientBinding.ServiceInstanceId);
        Assert.Null(routines.ClaimRequests.Last().RawChallenge);
        Assert.Single(routines.IssueRequests);
        Assert.Equal(1, hasher.HashCalls);
        Assert.Equal(0, hasher.VerifyCalls);
    }

    [Fact]
    public async Task Claimed_owner_resume_after_service_restart_returns_only_exact_database_receipt()
    {
        var originalService = new O46ServiceProcessIdentity();
        var originalBinding = ValidBinding with { ServiceInstanceId = originalService.ServiceInstanceId };
        var journal = new FakeJournal();
        var routines = new FakeRoutinePort();
        var hasher = new FakePasswordHasher();
        var originalCoordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, hasher, originalService, InstallationId, SetupOperationId);

        using var issued = await originalCoordinator.IssueInitialOwnerAsync(ValidInput, originalBinding);
        var rawChallenge = issued.RawChallenge.ToArray();
        try
        {
            var committed = await originalCoordinator.ClaimInitialOwnerAsync(
                issued.ChallengeId, rawChallenge, originalBinding);
            Assert.Equal(SetupOperationId, committed.ReceiptId);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(rawChallenge);
        }

        journal.SimulateServiceRestartForTest(Guid.CreateVersion7());
        var restartedService = new O46ServiceProcessIdentity();
        var restartedBinding = originalBinding with { ServiceInstanceId = restartedService.ServiceInstanceId };
        var restartedCoordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, hasher, restartedService, InstallationId, SetupOperationId);

        var resumed = await restartedCoordinator.RecoverInitialOwnerAsync(restartedBinding);

        Assert.Null(resumed.Challenge);
        Assert.NotNull(resumed.Claim);
        Assert.Equal("COMMITTED_MATCH", resumed.Claim!.Outcome);
        Assert.Equal(SetupOperationId, resumed.Claim.ReceiptId);
        Assert.Equal(O46BootstrapJournalPhase.Claimed, journal.Latest!.Payload.Phase);
        Assert.Equal(SetupOperationId, journal.Latest.Payload.SetupOperationId);
        Assert.Single(routines.IssueRequests);
        Assert.Equal(2, routines.ClaimRequests.Count);
        Assert.Null(routines.ClaimRequests.Last().RawChallenge);
        Assert.Equal(1, hasher.HashCalls);
        Assert.Equal(0, hasher.VerifyCalls);
    }

    [Fact]
    public async Task Lost_raw_challenge_reissue_requires_the_original_password_and_exact_profile()
    {
        var service = new O46ServiceProcessIdentity();
        var binding = ValidBinding with { ServiceInstanceId = service.ServiceInstanceId };
        var journal = new FakeJournal();
        var routines = new FakeRoutinePort();
        var hasher = new FakePasswordHasher();
        var coordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, hasher, service, InstallationId);
        using var first = await coordinator.IssueInitialOwnerAsync(ValidInput, binding);
        first.Dispose();

        await Assert.ThrowsAsync<UnauthorizedAccessException>(() =>
            coordinator.IssueInitialOwnerAsync(
                ValidInput with { Password = "DifferentPassword!2026" }, binding));
        await Assert.ThrowsAsync<UnauthorizedAccessException>(() =>
            coordinator.IssueInitialOwnerAsync(
                ValidInput with { DisplayName = "Changed Owner" }, binding));
        await Assert.ThrowsAsync<UnauthorizedAccessException>(() =>
            coordinator.IssueInitialOwnerAsync(
                ValidInput with { Email = "changed@example.invalid" }, binding));

        using var reissued = await coordinator.IssueInitialOwnerAsync(ValidInput, binding);
        Assert.Equal(first.SetupOperationId, reissued.SetupOperationId);
        Assert.Equal(ValidInput.DisplayName, journal.Latest!.Payload.DisplayName);
        Assert.Equal(ValidInput.Email, journal.Latest.Payload.Email);

        Assert.Equal(1, hasher.HashCalls);
        Assert.Equal(2, hasher.VerifyCalls);
        Assert.Equal(2, routines.IssueRequests.Count);
        Assert.Equal(first.SetupOperationId, routines.IssueRequests[1].SetupOperationId);
        Assert.Equal(first.AccountId, routines.IssueRequests[1].AccountId);
        Assert.NotEqual(first.ChallengeId, routines.IssueRequests[1].ChallengeId);
        Assert.Equal(O46BootstrapJournalPhase.Issued, journal.Latest!.Payload.Phase);
    }

    [Theory]
    [InlineData(-1)]
    [InlineData(31)]
    public async Task Issue_rejects_challenge_expiry_outside_the_30_minute_contract(int minutesFromNow)
    {
        var service = new O46ServiceProcessIdentity();
        var binding = ValidBinding with { ServiceInstanceId = service.ServiceInstanceId };
        var journal = new FakeJournal();
        var routines = new FakeRoutinePort
        {
            IssueExpiresAtUtc = DateTime.UtcNow.AddMinutes(minutesFromNow)
        };
        var hasher = new FakePasswordHasher();
        var coordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, hasher, service, InstallationId);

        await Assert.ThrowsAsync<InvalidDataException>(
            () => coordinator.IssueInitialOwnerAsync(ValidInput, binding));

        Assert.Equal(O46BootstrapJournalPhase.PreparedForIssue, journal.Latest!.Payload.Phase);
        Assert.Equal(1, journal.InitializeCalls);
        Assert.Single(routines.IssueRequests);
        Assert.Equal(1, hasher.HashCalls);
    }

    [Fact]
    public async Task Issue_rejects_an_existing_operation_without_hashing_or_creating_a_second_owner()
    {
        var service = new O46ServiceProcessIdentity();
        var binding = ValidBinding with { ServiceInstanceId = service.ServiceInstanceId };
        var journal = new FakeJournal();
        var routines = new FakeRoutinePort();
        var hasher = new FakePasswordHasher();
        var initial = CreatePayload(binding, O46BootstrapJournalPhase.PreparedForIssue);
        await journal.InitializeAsync(initial);
        var coordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, hasher, service, InstallationId, initial.SetupOperationId);

        await Assert.ThrowsAsync<UnauthorizedAccessException>(
            () => coordinator.IssueInitialOwnerAsync(ValidInput, binding));

        Assert.Equal(0, hasher.HashCalls);
        Assert.Equal(1, hasher.VerifyCalls);
        Assert.Empty(routines.IssueRequests);
        Assert.Equal(1, journal.InitializeCalls);
    }

    [Fact]
    public async Task Journal_failure_after_database_Issue_cannot_reenroll_a_second_owner()
    {
        var service = new O46ServiceProcessIdentity();
        var binding = ValidBinding with { ServiceInstanceId = service.ServiceInstanceId };
        var journal = new FakeJournal
        {
            AppendFailure = new IOException("test-only Journal finalize failure")
        };
        var routines = new FakeRoutinePort();
        var hasher = new FakePasswordHasher();
        var coordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, hasher, service, InstallationId);

        await Assert.ThrowsAsync<IOException>(
            () => coordinator.IssueInitialOwnerAsync(ValidInput, binding));

        Assert.Equal(O46BootstrapJournalPhase.PreparedForIssue, journal.Latest!.Payload.Phase);
        Assert.Equal(1, journal.InitializeCalls);
        Assert.Single(routines.IssueRequests);
        Assert.Equal(1, hasher.HashCalls);

        // A later attempt may rotate only the unconsumed Challenge, but the
        // Journal write failure must stop it before issuing another DB request.
        await Assert.ThrowsAsync<IOException>(
            () => coordinator.IssueInitialOwnerAsync(ValidInput, binding));

        Assert.Equal(1, journal.InitializeCalls);
        Assert.Single(routines.IssueRequests);
        Assert.Equal(1, hasher.HashCalls);
        Assert.Equal(1, hasher.VerifyCalls);
    }

    [Fact]
    public async Task Existing_issue_operation_is_suspended_after_service_restart_even_in_the_same_logon_session()
    {
        var currentService = new O46ServiceProcessIdentity();
        var currentBinding = ValidBinding with { ServiceInstanceId = currentService.ServiceInstanceId };
        var priorServiceInstanceId = Guid.NewGuid();
        Assert.NotEqual(priorServiceInstanceId, currentService.ServiceInstanceId);

        var journal = new FakeJournal();
        var routines = new FakeRoutinePort();
        var hasher = new FakePasswordHasher();
        var coordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, hasher, currentService, InstallationId);

        using var firstChallenge = await coordinator.IssueInitialOwnerAsync(ValidInput, currentBinding);
        var previous = journal.Latest!.Payload;
        firstChallenge.Dispose();
        journal.SimulateServiceRestartForTest(priorServiceInstanceId);

        await Assert.ThrowsAsync<O46BootstrapSuspendedAfterServiceRestartException>(
            () => coordinator.IssueInitialOwnerAsync(ValidInput, currentBinding));

        Assert.Equal(previous.SetupOperationId, journal.Latest!.Payload.SetupOperationId);
        Assert.Equal(previous.AccountId, journal.Latest.Payload.AccountId);
        Assert.Equal(previous.PasswordHash, journal.Latest.Payload.PasswordHash);
        Assert.Equal(previous.ClaimRequestFingerprint, journal.Latest.Payload.ClaimRequestFingerprint);
        Assert.Single(routines.IssueRequests);
        Assert.Equal(1, hasher.HashCalls);
        Assert.Equal(0, hasher.VerifyCalls);
        Assert.Equal(1, journal.InitializeCalls);
    }

    [Fact]
    public async Task Existing_issue_operation_does_not_resume_from_a_different_windows_logon_session_in_same_service_process()
    {
        var currentService = new O46ServiceProcessIdentity();
        var priorBinding = ValidBinding with { ServiceInstanceId = currentService.ServiceInstanceId };
        var journal = new FakeJournal();
        await journal.InitializeAsync(
            CreatePayload(priorBinding, O46BootstrapJournalPhase.PreparedForIssue));

        var differentLogon = priorBinding with
        {
            AuthenticationId = priorBinding.AuthenticationId + 1
        };
        var coordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, new FakeRoutinePort(), new FakePasswordHasher(), currentService, InstallationId);

        await Assert.ThrowsAsync<UnauthorizedAccessException>(
            () => coordinator.IssueInitialOwnerAsync(ValidInput, differentLogon));

        Assert.Single(journal.Phases);
        Assert.Equal(O46BootstrapJournalPhase.PreparedForIssue, journal.Latest!.Payload.Phase);
    }

    [Fact]
    public async Task Prepared_claim_recovery_rejects_a_different_logon_session_before_routine_access()
    {
        var currentService = new O46ServiceProcessIdentity();
        var originalBinding = ValidBinding with { ServiceInstanceId = currentService.ServiceInstanceId };
        var journal = new FakeJournal();
        var routines = new FakeRoutinePort();
        var hasher = new FakePasswordHasher();
        var coordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, hasher, currentService, InstallationId);

        await journal.InitializeAsync(
            CreatePayload(originalBinding, O46BootstrapJournalPhase.PreparedForIssue));
        await journal.AppendAsync(
            journal.Latest!.Payload with { Phase = O46BootstrapJournalPhase.Issued });
        await journal.AppendAsync(
            journal.Latest!.Payload with { Phase = O46BootstrapJournalPhase.PreparedForClaim });

        var restartedService = new O46ServiceProcessIdentity();
        var otherLogon = originalBinding with
        {
            AuthenticationId = originalBinding.AuthenticationId + 1,
            ServiceInstanceId = restartedService.ServiceInstanceId
        };
        var restartedCoordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, hasher, restartedService, InstallationId);

        await Assert.ThrowsAsync<UnauthorizedAccessException>(
            () => restartedCoordinator.ResumeInitialOwnerAsync(ValidInput, otherLogon));

        Assert.Equal(O46BootstrapJournalPhase.PreparedForClaim, journal.Latest!.Payload.Phase);
        Assert.Equal(3, journal.Phases.Count);
        Assert.Empty(routines.ClaimRequests);
        Assert.Empty(routines.IssueRequests);
        Assert.Equal(0, hasher.VerifyCalls);
        Assert.Equal(0, hasher.HashCalls);
    }

    [Fact]
    public async Task Prepared_claim_cold_recovery_after_service_restart_revokes_old_challenge_and_reissues_same_owner()
    {
        var currentService = new O46ServiceProcessIdentity();
        var currentBinding = ValidBinding with { ServiceInstanceId = currentService.ServiceInstanceId };
        var priorServiceInstanceId = Guid.NewGuid();
        Assert.NotEqual(priorServiceInstanceId, currentService.ServiceInstanceId);

        var journal = new FakeJournal();
        var routines = new FakeRoutinePort();
        var hasher = new FakePasswordHasher();
        var coordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, hasher, currentService, InstallationId);
        using var issued = await coordinator.IssueInitialOwnerAsync(ValidInput, currentBinding);
        var preparedClaim = journal.Latest!.Payload with
        {
            Phase = O46BootstrapJournalPhase.PreparedForClaim
        };
        await journal.AppendAsync(preparedClaim);
        journal.SimulateServiceRestartForTest(priorServiceInstanceId);

        var restartedService = new O46ServiceProcessIdentity();
        var restartedBinding = currentBinding with { ServiceInstanceId = restartedService.ServiceInstanceId };
        var restartedCoordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, hasher, restartedService, InstallationId, preparedClaim.SetupOperationId);

        var resumed = await restartedCoordinator.RecoverInitialOwnerAsync(restartedBinding);

        Assert.NotNull(resumed.Challenge);
        Assert.Null(resumed.Claim);
        Assert.Equal(preparedClaim.SetupOperationId, resumed.Challenge!.SetupOperationId);
        Assert.NotEqual(preparedClaim.ChallengeId, resumed.Challenge.ChallengeId);
        Assert.Equal(O46BootstrapJournalPhase.Issued, journal.Latest!.Payload.Phase);
        Assert.Equal(preparedClaim.SetupOperationId, journal.Latest.Payload.SetupOperationId);
        Assert.Equal(preparedClaim.AccountId, journal.Latest.Payload.AccountId);
        Assert.Equal(preparedClaim.PasswordHash, journal.Latest.Payload.PasswordHash);
        Assert.Equal(restartedService.ServiceInstanceId, journal.Latest.Payload.ClientBinding.ServiceInstanceId);
        Assert.Single(routines.ClaimRequests);
        Assert.Null(routines.ClaimRequests[0].RawChallenge);
        Assert.Equal(2, routines.IssueRequests.Count);
        Assert.Equal(1, hasher.HashCalls);
        Assert.Equal(0, hasher.VerifyCalls);

        var replacementRawChallenge = resumed.Challenge.RawChallenge.ToArray();
        try
        {
            var claimed = await restartedCoordinator.ClaimInitialOwnerAsync(
                resumed.Challenge.ChallengeId, replacementRawChallenge, restartedBinding);
            Assert.Equal("CLAIMED_NOW", claimed.Outcome);
            Assert.Equal(preparedClaim.AccountId, claimed.AccountId);
            Assert.Equal(preparedClaim.SetupOperationId, claimed.ReceiptId);
            Assert.Equal(O46BootstrapJournalPhase.Claimed, journal.Latest!.Payload.Phase);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(replacementRawChallenge);
            resumed.Challenge.Dispose();
        }
    }

    [Fact]
    public async Task Invalid_length_challenge_does_not_advance_Issued_Journal_state()
    {
        var service = new O46ServiceProcessIdentity();
        var binding = ValidBinding with { ServiceInstanceId = service.ServiceInstanceId };
        var journal = new FakeJournal();
        var routines = new FakeRoutinePort();
        var coordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, new FakePasswordHasher(), service, InstallationId);
        using var issued = await coordinator.IssueInitialOwnerAsync(ValidInput, binding);
        var invalidChallenge = new byte[31];

        await Assert.ThrowsAsync<UnauthorizedAccessException>(
            () => coordinator.ClaimInitialOwnerAsync(issued.ChallengeId, invalidChallenge, binding));

        Assert.Equal(O46BootstrapJournalPhase.Issued, journal.Latest!.Payload.Phase);
        Assert.Equal(2, journal.Phases.Count);
        Assert.Empty(routines.ClaimRequests);
        Assert.All(invalidChallenge, value => Assert.Equal(0, value));
    }

    [Fact]
    public async Task Already_claimed_replay_still_requires_the_original_challenge_digest()
    {
        var service = new O46ServiceProcessIdentity();
        var binding = ValidBinding with { ServiceInstanceId = service.ServiceInstanceId };
        var journal = new FakeJournal();
        var routines = new FakeRoutinePort();
        var coordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, new FakePasswordHasher(), service, InstallationId);
        using var issued = await coordinator.IssueInitialOwnerAsync(ValidInput, binding);

        var firstChallenge = issued.RawChallenge.ToArray();
        await coordinator.ClaimInitialOwnerAsync(issued.ChallengeId, firstChallenge, binding);
        Assert.All(firstChallenge, value => Assert.Equal(0, value));

        var wrongChallenge = RandomNumberGenerator.GetBytes(32);
        await Assert.ThrowsAsync<UnauthorizedAccessException>(
            () => coordinator.ClaimInitialOwnerAsync(issued.ChallengeId, wrongChallenge, binding));

        Assert.Equal(O46BootstrapJournalPhase.Claimed, journal.Latest!.Payload.Phase);
        Assert.Equal(2, routines.ClaimRequests.Count);
        Assert.All(wrongChallenge, value => Assert.Equal(0, value));
    }

    [Fact]
    public async Task Claim_rejects_a_different_logon_session_and_clears_supplied_challenge()
    {
        var service = new O46ServiceProcessIdentity();
        var originalBinding = ValidBinding with { ServiceInstanceId = service.ServiceInstanceId };
        var journal = new FakeJournal();
        var routines = new FakeRoutinePort();
        var hasher = new FakePasswordHasher();
        var coordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, hasher, service, InstallationId);
        var payload = CreatePayload(originalBinding, O46BootstrapJournalPhase.PreparedForIssue);
        await journal.InitializeAsync(payload);
        payload = payload with { Phase = O46BootstrapJournalPhase.Issued };
        await journal.AppendAsync(payload);

        var differentLogon = originalBinding with { AuthenticationId = originalBinding.AuthenticationId + 1 };
        var suppliedChallenge = RandomNumberGenerator.GetBytes(32);

        await Assert.ThrowsAsync<UnauthorizedAccessException>(
            () => coordinator.ClaimInitialOwnerAsync(payload.ChallengeId, suppliedChallenge, differentLogon));

        Assert.All(suppliedChallenge, value => Assert.Equal(0, value));
        Assert.Empty(routines.ClaimRequests);
    }

    [Fact]
    public async Task Issued_challenge_zeroes_raw_bytes_when_disposed()
    {
        var service = new O46ServiceProcessIdentity();
        var binding = ValidBinding with { ServiceInstanceId = service.ServiceInstanceId };
        var journal = new FakeJournal();
        var coordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, new FakeRoutinePort(), new FakePasswordHasher(), service, InstallationId);

        var issued = await coordinator.IssueInitialOwnerAsync(ValidInput, binding);
        Assert.True(MemoryMarshal.TryGetArray(issued.RawChallenge, out ArraySegment<byte> segment));
        var backingArray = segment.Array ?? throw new InvalidOperationException("Challenge backing array missing.");

        issued.Dispose();

        Assert.All(backingArray.AsSpan(segment.Offset, segment.Count).ToArray(),
            value => Assert.Equal(0, value));
        Assert.Throws<ObjectDisposedException>(() => _ = issued.RawChallenge);
    }

    private static O46JournalPayload CreatePayload(
        WindowsLogonSessionBinding binding,
        O46BootstrapJournalPhase phase)
    {
        const string username = "OWNER";
        const string hash = "fake-versioned-password-hash";
        var operation = Guid.CreateVersion7();
        var account = Guid.CreateVersion7();
        var challengeRequest = Guid.CreateVersion7();
        var challenge = Guid.CreateVersion7();
        var digest = RandomNumberGenerator.GetBytes(32);
        try
        {
            var issue = O46RequestFingerprint.CreateIssue(
                InstallationId, operation, challengeRequest, challenge,
                binding.UserSid, O46JournalPayload.CurrentPurpose, digest,
                O46JournalPayload.CurrentContractVersion);
            var claim = O46RequestFingerprint.CreateClaim(
                InstallationId, operation, account, username, "Initial Owner",
                "owner@example.invalid", hash, O46JournalPayload.CurrentPasswordHashVersion);
            return new O46JournalPayload(
                InstallationId, operation, challengeRequest, challenge,
                O46JournalPayload.CurrentContractVersion, O46JournalPayload.CurrentPurpose,
                issue, claim, account, username, hash,
                O46JournalPayload.CurrentPasswordHashVersion,
                "Initial Owner", "owner@example.invalid", binding, phase,
                phase == O46BootstrapJournalPhase.Claimed ? Guid.NewGuid() : null);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(digest);
        }
    }

    private static void AssertIssueRequestsAreIdentical(
        O46IssueChallengeRequest first, O46IssueChallengeRequest second)
    {
        Assert.Equal(first.InstallationId, second.InstallationId);
        Assert.Equal(first.SetupOperationId, second.SetupOperationId);
        Assert.Equal(first.ChallengeRequestId, second.ChallengeRequestId);
        Assert.Equal(first.ChallengeId, second.ChallengeId);
        Assert.Equal(first.LocalSid, second.LocalSid);
        Assert.Equal(first.Purpose, second.Purpose);
        Assert.Equal(first.Verifier, second.Verifier);
        Assert.Equal(first.RequestFingerprint, second.RequestFingerprint);
    }

    private static void AssertClaimRequestsAreIdentical(
        O46ClaimOwnerRequest first, O46ClaimOwnerRequest second)
    {
        Assert.Equal(first.InstallationId, second.InstallationId);
        Assert.Equal(first.SetupOperationId, second.SetupOperationId);
        Assert.Equal(first.ChallengeId, second.ChallengeId);
        Assert.Equal(first.LocalSid, second.LocalSid);
        Assert.Equal(first.Purpose, second.Purpose);
        Assert.Equal(first.RawChallenge, second.RawChallenge);
        Assert.Equal(first.AccountId, second.AccountId);
        Assert.Equal(first.Username, second.Username);
        Assert.Equal(first.PasswordHash, second.PasswordHash);
        Assert.Equal(first.DisplayName, second.DisplayName);
        Assert.Equal(first.Email, second.Email);
        Assert.Equal(first.RequestFingerprint, second.RequestFingerprint);
    }

    private static void AssertJournalNeverContainsChallengeMaterial(O46JournalPayload payload)
    {
        var properties = typeof(O46JournalPayload).GetProperties()
            .Select(property => property.Name)
            .ToHashSet(StringComparer.Ordinal);

        Assert.DoesNotContain("RawChallenge", properties);
        Assert.DoesNotContain("ChallengeVerifier", properties);
        var json = JsonSerializer.Serialize(payload);
        Assert.DoesNotContain("rawChallenge", json, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("challengeVerifier", json, StringComparison.OrdinalIgnoreCase);
    }

    private sealed class FakeInputSnapshotStore : IInitialSetupInputSnapshotStore
    {
        private InitialSetupInputSnapshot? _snapshot =
            InitialSetupInputSnapshot.Create(
                InstallationId,
                SetupOperationId,
                "فروشگاه آزمون",
                1405,
                DateTimeOffset.UtcNow);

        public ValueTask<InitialSetupInputSnapshot> SaveAsync(
            string shopDisplayName,
            int jalaliFiscalYear,
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            var snapshot = InitialSetupInputSnapshot.Create(
                InstallationId, O46InitialProductOwnerBootstrapCoordinatorTests.SetupOperationId, shopDisplayName, jalaliFiscalYear, DateTimeOffset.UtcNow);
            _snapshot = snapshot;
            return ValueTask.FromResult(snapshot);
        }

        public ValueTask<InitialSetupInputSnapshot?> ReadAsync(CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            return ValueTask.FromResult(_snapshot);
        }
    }

    private sealed class CapturingSetupReceiptWriter : IO46OwnerBootstrapSetupReceiptWriter
    {
        public int WriteCalls { get; private set; }
        public Guid AccountId { get; private set; }
        public Guid ReceiptId { get; private set; }

        public Task<O46OwnerBootstrapSetupGateStatus> GetSetupGateStatusAsync(
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();
            return Task.FromResult(O46OwnerBootstrapSetupGateStatus.OwnerBootstrapAllowed);
        }

        public Task RecordOwnerBoundAsync(
            Guid accountId,
            Guid receiptId,
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();
            if (accountId == Guid.Empty || receiptId == Guid.Empty)
                throw new InvalidOperationException("The test dispatcher supplied an empty Owner receipt.");
            WriteCalls++;
            AccountId = accountId;
            ReceiptId = receiptId;
            return Task.CompletedTask;
        }
    }

    private sealed class FailingDatabaseBootstrapApplication : IO46OwnerBootstrapApplication
    {
        public Task<O46IssuedChallenge> IssueInitialOwnerAsync(
            O46InitialProductOwnerInput input,
            WindowsLogonSessionBinding clientBinding,
            CancellationToken cancellationToken = default) =>
            Task.FromException<O46IssuedChallenge>(
                new SimulatedDatabaseException("database-secret-sentinel"));

        public Task<O46ClaimOwnerResult> ClaimInitialOwnerAsync(
            Guid challengeId,
            byte[] rawChallenge,
            WindowsLogonSessionBinding clientBinding,
            CancellationToken cancellationToken = default) =>
            Task.FromException<O46ClaimOwnerResult>(
                new SimulatedDatabaseException("database-secret-sentinel"));
    }

    private sealed class SimulatedDatabaseException(string message) : DbException(message)
    {
    }

    private sealed class FakePasswordHasher : IPasswordHasher
    {
        private readonly Dictionary<string, string> _knownPasswords = new(StringComparer.Ordinal);

        public short CurrentVersion => O46JournalPayload.CurrentPasswordHashVersion;
        public string DummyHash => "fake-dummy-hash";
        public int HashCalls { get; private set; }
        public int VerifyCalls { get; private set; }

        public string Hash(string password)
        {
            HashCalls++;
            var hash = $"fake-hash-{HashCalls}-{password.Length}";
            _knownPasswords.Add(hash, password);
            return hash;
        }

        public bool Verify(string hash, string password)
        {
            VerifyCalls++;
            return _knownPasswords.TryGetValue(hash, out var original) &&
                string.Equals(original, password, StringComparison.Ordinal);
        }
    }

    private sealed class FakeRoutinePort : IO46OwnerBootstrapRoutinePort
    {
        private byte[]? _issuedVerifier;
        private O46IssueChallengeRequest? _lastIssueRequest;
        private Guid? _receiptId;

        public bool ThrowUnknownOnFirstIssue { get; init; }
        public bool ThrowUnknownOnFirstClaim { get; init; }
        public DateTime? IssueExpiresAtUtc { get; init; }
        public List<O46IssueChallengeRequest> IssueRequests { get; } = [];
        public List<O46ClaimOwnerRequest> ClaimRequests { get; } = [];

        public Task<O46IssueChallengeResult> IssueAsync(
            O46IssueChallengeRequest request,
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();
            IssueRequests.Add(request with
            {
                Verifier = request.Verifier.ToArray(),
                RequestFingerprint = request.RequestFingerprint.ToArray()
            });
            if (_lastIssueRequest is null)
            {
                _issuedVerifier = request.Verifier.ToArray();
            }
            else if (_lastIssueRequest.ChallengeRequestId == request.ChallengeRequestId)
            {
                if (_lastIssueRequest.ChallengeId != request.ChallengeId ||
                    !_lastIssueRequest.RequestFingerprint.AsSpan().SequenceEqual(request.RequestFingerprint) ||
                    !_lastIssueRequest.Verifier.AsSpan().SequenceEqual(request.Verifier))
                {
                    throw new UnauthorizedAccessException("test-only exact Issue replay changed immutable request inputs");
                }
            }
            else
            {
                if (_lastIssueRequest.SetupOperationId != request.SetupOperationId ||
                    _lastIssueRequest.ChallengeRequestId == request.ChallengeRequestId ||
                    _lastIssueRequest.ChallengeId == request.ChallengeId ||
                    CryptographicOperations.FixedTimeEquals(_lastIssueRequest.Verifier, request.Verifier))
                {
                    throw new UnauthorizedAccessException("test-only replacement Issue did not rotate only the challenge within the same setup operation");
                }

                CryptographicOperations.ZeroMemory(_issuedVerifier!);
                _issuedVerifier = request.Verifier.ToArray();
            }

            _lastIssueRequest = request with
            {
                Verifier = request.Verifier.ToArray(),
                RequestFingerprint = request.RequestFingerprint.ToArray()
            };

            if (ThrowUnknownOnFirstIssue && IssueRequests.Count == 1)
                throw new O46CommitOutcomeUnknownException("test-only lost Issue commit acknowledgement");

            return Task.FromResult(new O46IssueChallengeResult(
                "ISSUED", request.ChallengeId, IssueExpiresAtUtc ?? DateTime.UtcNow.AddMinutes(15)));
        }

        public Task<O46ClaimOwnerResult> ClaimAsync(
            O46ClaimOwnerRequest request,
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();
            ClaimRequests.Add(request with
            {
                RawChallenge = request.RawChallenge?.ToArray(),
                RequestFingerprint = request.RequestFingerprint.ToArray()
            });

            if (request.RawChallenge is null)
            {
                if (_receiptId is not null)
                    return Task.FromResult(new O46ClaimOwnerResult(
                        "COMMITTED_MATCH", request.AccountId, _receiptId.Value)
                    {
                        PayloadFingerprint = Convert.ToHexString(request.RequestFingerprint).ToLowerInvariant()
                    });

                _issuedVerifier = null;
                return Task.FromResult(new O46ClaimOwnerResult(
                    "NOT_COMMITTED_REVOKED", request.AccountId, null));
            }

            var computedVerifier = SHA256.HashData(request.RawChallenge);
            try
            {
                if (_issuedVerifier is null ||
                    !CryptographicOperations.FixedTimeEquals(_issuedVerifier, computedVerifier))
                    throw new UnauthorizedAccessException("test-only Claim challenge proof mismatch");
            }
            finally
            {
                CryptographicOperations.ZeroMemory(computedVerifier);
            }

            _receiptId ??= request.SetupOperationId;
            if (ThrowUnknownOnFirstClaim && ClaimRequests.Count == 1)
                throw new O46CommitOutcomeUnknownException("test-only lost Claim commit acknowledgement");

            return Task.FromResult(new O46ClaimOwnerResult(
                ClaimRequests.Count > 2 ? "COMMITTED_MATCH" : "CLAIMED_NOW",
                request.AccountId,
                _receiptId.Value)
            {
                PayloadFingerprint = Convert.ToHexString(request.RequestFingerprint).ToLowerInvariant()
            });
        }
    }

    private sealed class FakeJournal : IO46OwnerBootstrapJournal
    {
        private O46DecodedJournalRecord? _latest;
        public Exception? AppendFailure { get; init; }
        private long _sequence = -1;
        private string _previousHash = O46JournalConstants.GenesisPreviousHash;

        public List<O46BootstrapJournalPhase> Phases { get; } = [];
        public int InitializeCalls { get; private set; }
        public O46DecodedJournalRecord? Latest => _latest;

        public void SimulateServiceRestartForTest(Guid previousServiceInstanceId)
        {
            if (_latest is null || previousServiceInstanceId == Guid.Empty ||
                previousServiceInstanceId == _latest.Payload.ClientBinding.ServiceInstanceId)
                throw new InvalidOperationException("test-only service restart fixture is invalid");

            _latest = _latest with
            {
                Payload = _latest.Payload with
                {
                    ClientBinding = _latest.Payload.ClientBinding with
                    {
                        ServiceInstanceId = previousServiceInstanceId
                    }
                }
            };
        }

        public Task<O46DecodedJournalRecord?> ReadLatestCommittedAsync(
            CancellationToken cancellationToken = default,
            WindowsLogonSessionBinding? authenticatedClientBinding = null,
            bool allowColdRecovery = false,
            bool readOnlyInspection = false)
        {
            cancellationToken.ThrowIfCancellationRequested();
            if (_latest is not null &&
                authenticatedClientBinding is { } currentBinding &&
                !currentBinding.IsSameWindowsLogonSession(_latest.Payload.ClientBinding))
            {
                return Task.FromException<O46DecodedJournalRecord?>(
                    new UnauthorizedAccessException("test-only Journal recovery session mismatch"));
            }

            return Task.FromResult(_latest);
        }

        public Task InitializeAsync(
            O46JournalPayload initialPayload,
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();
            if (_latest is not null || initialPayload.Phase != O46BootstrapJournalPhase.PreparedForIssue)
                throw new InvalidOperationException("test-only Journal already initialized or wrong Genesis phase");

            InitializeCalls++;
            _sequence = 0;
            CommitPayload(initialPayload);
            return Task.CompletedTask;
        }

        public Task AppendAsync(
            O46JournalPayload payload,
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();
            if (AppendFailure is not null)
                return Task.FromException(AppendFailure);
            if (_latest is null)
                throw new InvalidOperationException("test-only Journal not initialized");

            var previous = _latest.Payload;
            var sameOwnerOperation =
                previous.InstallationId == payload.InstallationId &&
                previous.SetupOperationId == payload.SetupOperationId &&
                previous.AccountId == payload.AccountId &&
                previous.ClaimRequestFingerprint == payload.ClaimRequestFingerprint &&
                previous.Username == payload.Username &&
                previous.PasswordHash == payload.PasswordHash &&
                previous.PasswordHashVersion == payload.PasswordHashVersion &&
                previous.DisplayName == payload.DisplayName &&
                previous.Email == payload.Email &&
                (previous.ClientBinding == payload.ClientBinding ||
                 (previous.Phase == O46BootstrapJournalPhase.PreparedForClaim &&
                  payload.Phase is (O46BootstrapJournalPhase.PreparedForIssue or O46BootstrapJournalPhase.Claimed) &&
                  previous.ClientBinding.ServiceInstanceId != payload.ClientBinding.ServiceInstanceId &&
                  previous.ClientBinding.IsSameWindowsLogonSession(payload.ClientBinding))) &&
                previous.ContractVersion == payload.ContractVersion &&
                previous.Purpose == payload.Purpose;
            if (!sameOwnerOperation)
                throw new InvalidDataException("test-only Journal owner operation mutation rejected");

            var isReissue =
                (previous.Phase is O46BootstrapJournalPhase.PreparedForIssue or O46BootstrapJournalPhase.Issued or O46BootstrapJournalPhase.PreparedForClaim) &&
                payload.Phase == O46BootstrapJournalPhase.PreparedForIssue &&
                previous.ReceiptId is null &&
                payload.ReceiptId is null &&
                previous.ChallengeRequestId != payload.ChallengeRequestId &&
                previous.ChallengeId != payload.ChallengeId &&
                previous.IssueRequestFingerprint != payload.IssueRequestFingerprint;

            var sameAttempt =
                previous.ChallengeRequestId == payload.ChallengeRequestId &&
                previous.ChallengeId == payload.ChallengeId &&
                previous.IssueRequestFingerprint == payload.IssueRequestFingerprint;

            var regularTransition = (previous.Phase, payload.Phase) switch
            {
                (O46BootstrapJournalPhase.PreparedForIssue, O46BootstrapJournalPhase.Issued) => true,
                (O46BootstrapJournalPhase.Issued, O46BootstrapJournalPhase.PreparedForClaim) => true,
                (O46BootstrapJournalPhase.PreparedForClaim, O46BootstrapJournalPhase.Claimed) => true,
                _ => false
            };
            var validTransition = isReissue || (sameAttempt && regularTransition);
            if (!validTransition)
                throw new InvalidDataException("test-only Journal transition rejected");

            if (isReissue)
            {
                Assert.Equal(previous with
                {
                    ChallengeRequestId = payload.ChallengeRequestId,
                    ChallengeId = payload.ChallengeId,
                    IssueRequestFingerprint = payload.IssueRequestFingerprint,
                    ClientBinding = payload.ClientBinding,
                    Phase = payload.Phase,
                    ReceiptId = null
                }, payload);
            }
            else
            {
                Assert.Equal(previous with
                {
                    ClientBinding = payload.ClientBinding,
                    Phase = payload.Phase,
                    ReceiptId = payload.ReceiptId
                }, payload);
            }
            _sequence++;
            CommitPayload(payload);
            return Task.CompletedTask;
        }

        private void CommitPayload(O46JournalPayload payload)
        {
            payload.Validate();
            var hash = Convert.ToHexString(SHA256.HashData(
                Encoding.UTF8.GetBytes($"{_sequence}:{payload.SetupOperationId}:{payload.Phase}")))
                .ToLowerInvariant();
            _latest = new O46DecodedJournalRecord(
                new O46JournalRecord(
                    payload.InstallationId,
                    _sequence,
                    O46JournalRecordState.Committed,
                    hash,
                    _previousHash,
                    payload.SetupOperationId,
                    payload.RequestFingerprint,
                    true),
                payload);
            _previousHash = hash;
            Phases.Add(payload.Phase);
        }
    }
}
