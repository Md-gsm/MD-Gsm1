using System.Threading;
using System.Threading.Tasks;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using MDGsm.Setup.Contracts;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

public sealed class InitialSetupLocalContinuationProofTests
{
    private static readonly Guid InstallationId = Guid.CreateVersion7();
    private static readonly Guid SetupOperationId = Guid.CreateVersion7();
    private static readonly Guid AccountId = Guid.CreateVersion7();
    private static readonly string UserSid = "S-1-5-21-100-200-300-1001";

    [Fact]
    public async Task Same_original_logon_session_can_reestablish_after_service_restart_with_fresh_service_binding()
    {
        var service = new O46ServiceProcessIdentity();
        var originalServiceInstance = Guid.NewGuid();
        var original = new WindowsLogonSessionBinding(UserSid, 0x0000000100000042, 7, originalServiceInstance);
        var freshPipeBinding = original with { ServiceInstanceId = service.ServiceInstanceId };
        var journal = new FakeJournal(CreateClaimedJournal(original));
        var receiptWriter = new FakeReceiptWriter
        {
            ExpectedAccountId = AccountId,
            ExpectedReceiptId = SetupOperationId,
            IsCommitted = true
        };
        var verifier = CreateVerifier(journal, receiptWriter, service);
        var client = new AuthenticatedLocalSetupPipeClient(freshPipeBinding);

        var result = await verifier.VerifyAsync(client);

        Assert.Equal(InitialSetupLocalContinuationStatus.AuthenticatedLocalOperator, result.Status);
        Assert.True(result.HasAuthenticatedLocalOperator);
        Assert.NotNull(result.Proof);
        Assert.Equal(InstallationId, result.Proof.InstallationId);
        Assert.Equal(SetupOperationId, result.Proof.SetupOperationId);
        Assert.Equal(AccountId, result.Proof.AccountId);
        Assert.Equal(SetupOperationId, result.Proof.OwnerReceiptId);
        Assert.Equal(service.ServiceInstanceId, result.Proof.CurrentServiceInstanceId);
        Assert.Equal(InitialSetupLocalContinuationContractVersion.Current, result.Proof.BindingContractVersion);
        var successfulConsumes = 0;
        Parallel.For(0, 64, _ =>
        {
            if (result.Proof.TryConsume())
                Interlocked.Increment(ref successfulConsumes);
        });
        Assert.Equal(1, successfulConsumes);
        Assert.False(result.Proof.TryConsume());
        Assert.Equal(1, journal.ReadCalls);
        Assert.True(journal.LastReadOnlyInspection);
        Assert.Equal(1, receiptWriter.ReadCalls);
    }

    [Theory]
    [InlineData(0x0000000100000043UL, 7)]
    [InlineData(0x0000000100000042UL, 8)]
    public async Task Different_authentication_luid_or_terminal_session_is_denied(
        ulong authenticationId,
        uint terminalSessionId)
    {
        var service = new O46ServiceProcessIdentity();
        var original = new WindowsLogonSessionBinding(UserSid, 0x0000000100000042, 7, Guid.NewGuid());
        var changed = new WindowsLogonSessionBinding(
            UserSid, authenticationId, terminalSessionId, service.ServiceInstanceId);
        var journal = new FakeJournal(CreateClaimedJournal(original));
        var receiptWriter = new FakeReceiptWriter { IsCommitted = true };
        var verifier = CreateVerifier(journal, receiptWriter, service);

        var result = await verifier.VerifyAsync(new AuthenticatedLocalSetupPipeClient(changed));

        Assert.Equal(InitialSetupLocalContinuationStatus.Denied, result.Status);
        Assert.False(result.HasAuthenticatedLocalOperator);
        Assert.Equal(0, receiptWriter.ReadCalls);
    }

    [Fact]
    public async Task Different_windows_user_sid_is_denied_even_when_luid_and_session_match()
    {
        var service = new O46ServiceProcessIdentity();
        var original = new WindowsLogonSessionBinding(UserSid, 0x42, 7, Guid.NewGuid());
        var changed = new WindowsLogonSessionBinding("S-1-5-21-100-200-300-1002", 0x42, 7, service.ServiceInstanceId);
        var journal = new FakeJournal(CreateClaimedJournal(original));
        var receiptWriter = new FakeReceiptWriter { IsCommitted = true };
        var verifier = CreateVerifier(journal, receiptWriter, service);

        var result = await verifier.VerifyAsync(new AuthenticatedLocalSetupPipeClient(changed));

        Assert.Equal(InitialSetupLocalContinuationStatus.Denied, result.Status);
        Assert.Equal("windows_logon_session_mismatch", result.ReasonCode);
        Assert.Equal(0, receiptWriter.ReadCalls);
    }

    [Fact]
    public async Task A_new_service_binding_is_required_and_a_stale_service_instance_is_denied()
    {
        var service = new O46ServiceProcessIdentity();
        var original = new WindowsLogonSessionBinding(UserSid, 0x42, 7, Guid.NewGuid());
        var stale = original with { ServiceInstanceId = Guid.NewGuid() };
        var journal = new FakeJournal(CreateClaimedJournal(original));
        var receiptWriter = new FakeReceiptWriter { IsCommitted = true };
        var verifier = CreateVerifier(journal, receiptWriter, service);

        var result = await verifier.VerifyAsync(new AuthenticatedLocalSetupPipeClient(stale));

        Assert.Equal(InitialSetupLocalContinuationStatus.Denied, result.Status);
        Assert.Equal("local_handshake_service_instance_mismatch", result.ReasonCode);
        Assert.Equal(0, journal.ReadCalls);
    }

    [Fact]
    public async Task Missing_or_mismatched_central_setup_owner_receipt_requires_recovery()
    {
        var service = new O46ServiceProcessIdentity();
        var original = new WindowsLogonSessionBinding(UserSid, 0x42, 7, Guid.NewGuid());
        var fresh = original with { ServiceInstanceId = service.ServiceInstanceId };
        var journal = new FakeJournal(CreateClaimedJournal(original));
        var receiptWriter = new FakeReceiptWriter
        {
            ExpectedAccountId = AccountId,
            ExpectedReceiptId = SetupOperationId,
            IsCommitted = false
        };
        var verifier = CreateVerifier(journal, receiptWriter, service);

        var result = await verifier.VerifyAsync(new AuthenticatedLocalSetupPipeClient(fresh));

        Assert.Equal(InitialSetupLocalContinuationStatus.RecoveryRequired, result.Status);
        Assert.Equal("platform_owner_bound_receipt_missing_or_mismatched", result.ReasonCode);
        Assert.False(result.HasAuthenticatedLocalOperator);
    }

    [Fact]
    public async Task Prepared_claim_requires_explicit_recovery_and_never_authenticates_continuation()
    {
        var service = new O46ServiceProcessIdentity();
        var original = new WindowsLogonSessionBinding(UserSid, 0x42, 7, Guid.NewGuid());
        var fresh = original with { ServiceInstanceId = service.ServiceInstanceId };
        var journal = new FakeJournal(null)
        {
            ReadException = new O46BootstrapRecoveryActionRequiredException()
        };
        var receiptWriter = new FakeReceiptWriter { IsCommitted = true };
        var verifier = CreateVerifier(journal, receiptWriter, service);

        var result = await verifier.VerifyAsync(new AuthenticatedLocalSetupPipeClient(fresh));

        Assert.Equal(InitialSetupLocalContinuationStatus.RecoveryRequired, result.Status);
        Assert.Equal("owner_claim_recovery_action_required", result.ReasonCode);
        Assert.Equal(0, receiptWriter.ReadCalls);
    }

    [Fact]
    public async Task A_local_handshake_context_is_one_use()
    {
        var service = new O46ServiceProcessIdentity();
        var original = new WindowsLogonSessionBinding(UserSid, 0x42, 7, Guid.NewGuid());
        var fresh = original with { ServiceInstanceId = service.ServiceInstanceId };
        var journal = new FakeJournal(CreateClaimedJournal(original));
        var receiptWriter = new FakeReceiptWriter
        {
            ExpectedAccountId = AccountId,
            ExpectedReceiptId = SetupOperationId,
            IsCommitted = true
        };
        var verifier = CreateVerifier(journal, receiptWriter, service);
        var client = new AuthenticatedLocalSetupPipeClient(fresh);

        var first = await verifier.VerifyAsync(client);
        var second = await verifier.VerifyAsync(client);

        Assert.Equal(InitialSetupLocalContinuationStatus.AuthenticatedLocalOperator, first.Status);
        Assert.Equal(InitialSetupLocalContinuationStatus.Denied, second.Status);
        Assert.Equal("local_handshake_context_already_consumed", second.ReasonCode);
        Assert.Equal(1, journal.ReadCalls);
    }

    [Fact]
    public async Task Expired_local_handshake_context_is_denied_without_reading_journal_or_receipt()
    {
        var service = new O46ServiceProcessIdentity();
        var original = new WindowsLogonSessionBinding(UserSid, 0x42, 7, Guid.NewGuid());
        var fresh = original with { ServiceInstanceId = service.ServiceInstanceId };
        var journal = new FakeJournal(CreateClaimedJournal(original));
        var receiptWriter = new FakeReceiptWriter
        {
            ExpectedAccountId = AccountId,
            ExpectedReceiptId = SetupOperationId,
            IsCommitted = true
        };
        var verifier = CreateVerifier(journal, receiptWriter, service);
        var clock = new AdvancingTimeProvider();
        var client = new AuthenticatedLocalSetupPipeClient(fresh, clock, TimeSpan.FromSeconds(60));
        clock.Advance(TimeSpan.FromSeconds(60));

        var result = await verifier.VerifyAsync(client);

        Assert.Equal(InitialSetupLocalContinuationStatus.Denied, result.Status);
        Assert.Equal("local_handshake_context_expired", result.ReasonCode);
        Assert.Equal(0, journal.ReadCalls);
        Assert.Equal(0, receiptWriter.ReadCalls);
    }

    private static InitialSetupLocalContinuationVerifier CreateVerifier(
        FakeJournal journal,
        FakeReceiptWriter receiptWriter,
        O46ServiceProcessIdentity service) =>
        new(journal, receiptWriter, service, InstallationId, SetupOperationId);

    private static O46DecodedJournalRecord CreateClaimedJournal(WindowsLogonSessionBinding originalBinding)
    {
        const string username = "OWNER";
        const string passwordHash = "test-only-versioned-password-hash";
        const short passwordHashVersion = 1;
        const string displayName = "Initial Owner";
        const string phoneE164 = "+989120000000";

        var claimFingerprint = O46RequestFingerprint.CreateClaim(
            InstallationId,
            SetupOperationId,
            AccountId,
            username,
            displayName,
            phoneE164,
            passwordHash,
            passwordHashVersion);

        var payload = new O46JournalPayload(
            InstallationId,
            SetupOperationId,
            Guid.CreateVersion7(),
            Guid.CreateVersion7(),
            O46JournalPayload.CurrentContractVersion,
            O46JournalPayload.CurrentPurpose,
            new string('b', 64),
            claimFingerprint,
            AccountId,
            username,
            passwordHash,
            passwordHashVersion,
            displayName,
            phoneE164,
            originalBinding,
            O46BootstrapJournalPhase.Claimed,
            SetupOperationId);

        var metadata = new O46JournalRecord(
            InstallationId,
            3,
            O46JournalRecordState.Committed,
            new string('c', 64),
            O46JournalConstants.GenesisPreviousHash,
            SetupOperationId,
            claimFingerprint,
            AuthenticationVerified: true);

        return new O46DecodedJournalRecord(metadata, payload);
    }

    private sealed class AdvancingTimeProvider : TimeProvider
    {
        private long _timestamp;

        public override long TimestampFrequency => TimeSpan.TicksPerSecond;

        public override long GetTimestamp() => _timestamp;

        public void Advance(TimeSpan elapsed) => _timestamp += elapsed.Ticks;
    }

    private sealed class FakeJournal(O46DecodedJournalRecord? latest) : IO46OwnerBootstrapJournal
    {
        public int ReadCalls { get; private set; }
        public bool LastReadOnlyInspection { get; private set; }
        public Exception? ReadException { get; init; }

        public Task<O46DecodedJournalRecord?> ReadLatestCommittedAsync(
            CancellationToken cancellationToken = default,
            WindowsLogonSessionBinding? authenticatedClientBinding = null,
            bool allowColdRecovery = false,
            bool readOnlyInspection = false)
        {
            cancellationToken.ThrowIfCancellationRequested();
            ReadCalls++;
            LastReadOnlyInspection = readOnlyInspection;
            if (ReadException is not null)
                return Task.FromException<O46DecodedJournalRecord?>(ReadException);
            return Task.FromResult(latest);
        }

        public Task InitializeAsync(O46JournalPayload initialPayload, CancellationToken cancellationToken = default) =>
            Task.FromException(new NotSupportedException());

        public Task AppendAsync(O46JournalPayload payload, CancellationToken cancellationToken = default) =>
            Task.FromException(new NotSupportedException());
    }

    private sealed class FakeReceiptWriter : IO46OwnerBootstrapSetupReceiptWriter
    {
        public Guid ExpectedAccountId { get; init; }
        public Guid ExpectedReceiptId { get; init; }
        public bool IsCommitted { get; init; }
        public int ReadCalls { get; private set; }

        public Task<bool> IsOwnerBoundReceiptCommittedAsync(
            Guid accountId,
            Guid receiptId,
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();
            ReadCalls++;
            return Task.FromResult(IsCommitted
                && accountId == ExpectedAccountId
                && receiptId == ExpectedReceiptId);
        }

        public Task RecordOwnerBoundAsync(
            Guid accountId,
            Guid receiptId,
            CancellationToken cancellationToken = default) =>
            Task.FromException(new NotSupportedException());
    }
}
