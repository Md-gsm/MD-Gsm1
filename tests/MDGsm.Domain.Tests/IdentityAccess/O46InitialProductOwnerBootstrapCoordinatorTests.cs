using System.Data.Common;
using System.Text.Json;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using MDGsm.IdentityAccess.Application;
using MDGsm.IdentityAccess.Domain;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

public sealed class O46InitialProductOwnerBootstrapCoordinatorTests
{
    private static readonly Guid InstallationId =
        Guid.Parse("018f0000-0000-7000-8000-000000000046");
    private static readonly WindowsLogonSessionBinding ValidBinding =
        new("S-1-5-21-1-2-3-1001", 0x1234, 1, Guid.NewGuid());

    private static readonly O46InitialProductOwnerInput ValidInput =
        new("owner", "LongEnoughPassword!2026", "Initial Owner", "owner@example.invalid");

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
            journal, routines, hasher, service, InstallationId);

        using var issued = await coordinator.IssueInitialOwnerAsync(ValidInput, binding);

        Assert.Equal(2, routines.IssueRequests.Count);
        AssertIssueRequestsAreIdentical(routines.IssueRequests[0], routines.IssueRequests[1]);
        Assert.Equal(1, hasher.HashCalls);
        Assert.Equal(O46BootstrapJournalPhase.Issued, journal.Latest!.Payload.Phase);
        Assert.Equal(issued.ChallengeId, routines.IssueRequests[0].ChallengeId);
        Assert.Equal(32, issued.RawChallenge.Length);

        var rawForClaim = issued.RawChallenge.ToArray();
        var expectedDigest = SHA256.HashData(rawForClaim);
        try
        {
            var claim = await coordinator.ClaimInitialOwnerAsync(
                issued.ChallengeId, rawForClaim, binding);

            Assert.Equal(2, routines.ClaimRequests.Count);
            AssertClaimRequestsAreIdentical(routines.ClaimRequests[0], routines.ClaimRequests[1]);
            Assert.Equal(expectedDigest, routines.ClaimRequests[0].ChallengeDigest);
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
            CryptographicOperations.ZeroMemory(expectedDigest);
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
            journal, routines, hasher, service, InstallationId);
        var dispatcher = new O46OwnerBootstrapPipeDispatcher(application);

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
            var expectedDigest = SHA256.HashData(challenge);
            try
            {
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
                Assert.Equal(expectedDigest, routines.ClaimRequests.Single().ChallengeDigest);
                Assert.False(claimRoot.TryGetProperty("challenge", out _));
                Assert.False(claimRoot.TryGetProperty("passwordHash", out _));
                Assert.Equal(1, hasher.HashCalls);
            }
            finally
            {
                CryptographicOperations.ZeroMemory(expectedDigest);
            }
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
        var dispatcher = new O46OwnerBootstrapPipeDispatcher(new FailingDatabaseBootstrapApplication());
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
            """{"protocolVersion":1,"operation":"issue","operation":"claim","username":"owner","password":"LongEnoughPassword!2026","displayName":"Initial Owner","email":"owner@example.invalid"}""");
        byte[] unexpectedRequest = Encoding.UTF8.GetBytes(
            """{"protocolVersion":1,"operation":"issue","username":"owner","password":"LongEnoughPassword!2026","displayName":"Initial Owner","email":"owner@example.invalid","rawChallenge":"forbidden"}""");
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
    public async Task Issue_rejects_an_existing_operation_without_hashing_or_creating_a_second_owner()
    {
        var service = new O46ServiceProcessIdentity();
        var binding = ValidBinding with { ServiceInstanceId = service.ServiceInstanceId };
        var journal = new FakeJournal();
        var routines = new FakeRoutinePort();
        var hasher = new FakePasswordHasher();
        var coordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, hasher, service, InstallationId);

        var initial = CreatePayload(binding, O46BootstrapJournalPhase.PreparedForIssue);
        await journal.InitializeAsync(initial);

        await Assert.ThrowsAsync<InvalidOperationException>(
            () => coordinator.IssueInitialOwnerAsync(ValidInput, binding));

        Assert.Equal(0, hasher.HashCalls);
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
        Assert.Equal(1, routines.IssueRequests.Count);
        Assert.Equal(1, hasher.HashCalls);

        // A subsequent Wizard attempt sees the already-persisted installation
        // operation and fails closed before hashing, issuing or generating IDs.
        await Assert.ThrowsAsync<InvalidOperationException>(
            () => coordinator.IssueInitialOwnerAsync(ValidInput, binding));

        Assert.Equal(1, journal.InitializeCalls);
        Assert.Equal(1, routines.IssueRequests.Count);
        Assert.Equal(1, hasher.HashCalls);
    }

    [Fact]
    public async Task Existing_operation_from_a_previous_service_process_is_suspended_not_reenrolled()
    {
        var priorServiceInstanceId = Guid.NewGuid();
        var priorBinding = ValidBinding with { ServiceInstanceId = priorServiceInstanceId };
        var journal = new FakeJournal();
        await journal.InitializeAsync(
            CreatePayload(priorBinding, O46BootstrapJournalPhase.PreparedForIssue));

        var currentService = new O46ServiceProcessIdentity();
        Assert.NotEqual(priorServiceInstanceId, currentService.ServiceInstanceId);
        var currentBinding = priorBinding with { ServiceInstanceId = currentService.ServiceInstanceId };
        var routines = new FakeRoutinePort();
        var hasher = new FakePasswordHasher();
        var coordinator = new O46InitialProductOwnerBootstrapCoordinator(
            journal, routines, hasher, currentService, InstallationId);

        await Assert.ThrowsAsync<O46BootstrapSuspendedAfterServiceRestartException>(
            () => coordinator.IssueInitialOwnerAsync(ValidInput, currentBinding));

        Assert.Equal(0, hasher.HashCalls);
        Assert.Empty(routines.IssueRequests);
        Assert.Equal(1, journal.InitializeCalls);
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
        Assert.Equal(first.ChallengeDigest, second.ChallengeDigest);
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
        public short CurrentVersion => O46JournalPayload.CurrentPasswordHashVersion;
        public string DummyHash => "fake-dummy-hash";
        public int HashCalls { get; private set; }

        public string Hash(string password)
        {
            HashCalls++;
            return $"fake-hash-{HashCalls}-{password.Length}";
        }

        public bool Verify(string hash, string password) => false;
    }

    private sealed class FakeRoutinePort : IO46OwnerBootstrapRoutinePort
    {
        private byte[]? _issuedVerifier;
        private Guid? _receiptId;

        public bool ThrowUnknownOnFirstIssue { get; init; }
        public bool ThrowUnknownOnFirstClaim { get; init; }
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
            if (_issuedVerifier is null)
                _issuedVerifier = request.Verifier.ToArray();
            else if (!CryptographicOperations.FixedTimeEquals(_issuedVerifier, request.Verifier))
                throw new UnauthorizedAccessException("test-only Issue replay changed its verifier");

            if (ThrowUnknownOnFirstIssue && IssueRequests.Count == 1)
                throw new O46CommitOutcomeUnknownException("test-only lost Issue commit acknowledgement");

            return Task.FromResult(new O46IssueChallengeResult(
                "issued", request.ChallengeId, DateTime.UtcNow.AddMinutes(15)));
        }

        public Task<O46ClaimOwnerResult> ClaimAsync(
            O46ClaimOwnerRequest request,
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();
            ClaimRequests.Add(request with
            {
                ChallengeDigest = request.ChallengeDigest.ToArray(),
                RequestFingerprint = request.RequestFingerprint.ToArray()
            });

            if (_issuedVerifier is null ||
                !CryptographicOperations.FixedTimeEquals(_issuedVerifier, request.ChallengeDigest))
                throw new UnauthorizedAccessException("test-only Claim challenge proof mismatch");

            _receiptId ??= Guid.CreateVersion7();
            if (ThrowUnknownOnFirstClaim && ClaimRequests.Count == 1)
                throw new O46CommitOutcomeUnknownException("test-only lost Claim commit acknowledgement");

            return Task.FromResult(new O46ClaimOwnerResult(
                ClaimRequests.Count > 2 ? "already_claimed" : "claimed",
                request.AccountId,
                _receiptId.Value));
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

        public Task<O46DecodedJournalRecord?> ReadLatestCommittedAsync(
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();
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
            var validTransition = (previous.Phase, payload.Phase) switch
            {
                (O46BootstrapJournalPhase.PreparedForIssue, O46BootstrapJournalPhase.Issued) => true,
                (O46BootstrapJournalPhase.Issued, O46BootstrapJournalPhase.PreparedForClaim) => true,
                (O46BootstrapJournalPhase.PreparedForClaim, O46BootstrapJournalPhase.Claimed) => true,
                _ => false
            };
            if (!validTransition)
                throw new InvalidDataException("test-only Journal transition rejected");

            Assert.Equal(previous with { Phase = payload.Phase, ReceiptId = payload.ReceiptId }, payload);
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
