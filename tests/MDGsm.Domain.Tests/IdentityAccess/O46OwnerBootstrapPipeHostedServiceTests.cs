using MDGsm.Api;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

public sealed class O46OwnerBootstrapPipeHostedServiceTests
{
    private static readonly Guid InstallationId =
        Guid.Parse("018f0000-0000-7000-8000-000000000046");
    private static readonly Guid SetupOperationId =
        Guid.Parse("018f0000-0000-7000-8000-000000000047");
    private static readonly Guid ChallengeRequestId =
        Guid.Parse("018f0000-0000-7000-8000-000000000048");
    private static readonly Guid ChallengeId =
        Guid.Parse("018f0000-0000-7000-8000-000000000049");
    private static readonly Guid AccountId =
        Guid.Parse("018f0000-0000-7000-8000-000000000050");
    private static readonly Guid ReceiptId = SetupOperationId;

    [Fact]
    public async Task Terminal_owner_journal_is_not_reconciled_to_setup_during_service_startup()
    {
        if (!OperatingSystem.IsWindows())
            return;

        var binding = new WindowsLogonSessionBinding(
            "S-1-5-21-100-200-300-1001",
            0x0000000100000042,
            3,
            Guid.Parse("7d0f96c6-1b1d-4c8f-a5ab-1db5d2f15a90"));
        var payload = new O46JournalPayload(
            InstallationId,
            SetupOperationId,
            ChallengeRequestId,
            ChallengeId,
            O46JournalPayload.CurrentContractVersion,
            O46JournalPayload.CurrentPurpose,
            new string('a', 64),
            new string('b', 64),
            AccountId,
            "owner",
            "test-only-versioned-password-hash",
            O46JournalPayload.CurrentPasswordHashVersion,
            "Owner",
            "owner@example.test",
            binding,
            O46BootstrapJournalPhase.Claimed,
            ReceiptId);
        var metadata = new O46JournalRecord(
            InstallationId,
            0,
            O46JournalRecordState.Committed,
            new string('c', 64),
            O46JournalConstants.GenesisPreviousHash,
            SetupOperationId,
            new string('b', 64),
            AuthenticationVerified: true);
        var journal = new FakeJournal(new O46DecodedJournalRecord(metadata, payload));
        var writer = new FakeReceiptWriter();
        using var services = new ServiceCollection().BuildServiceProvider();
        using var hosted = new O46OwnerBootstrapPipeHostedService(
            services,
            journal,
            writer,
            NullLogger<O46OwnerBootstrapPipeHostedService>.Instance);

        try
        {
            await hosted.StartAsync(CancellationToken.None);
        }
        catch (InvalidOperationException)
        {
            // This focused test intentionally supplies no active Pipe worker.
        }
        await journal.ReadCompleted.Task.WaitAsync(TimeSpan.FromSeconds(5));
        Assert.Equal(0, writer.WriteCalls);
        try
        {
            await hosted.StopAsync(CancellationToken.None);
        }
        catch (InvalidOperationException)
        {
            // The absent Pipe worker is expected in this startup-classification test.
        }

        Assert.Equal(1, journal.ReadCalls);
        Assert.Equal(0, writer.WriteCalls);
    }

    [Fact]
    public async Task Already_committed_setup_receipt_keeps_terminal_owner_pipe_closed_without_writing()
    {
        if (!OperatingSystem.IsWindows())
            return;

        var binding = new WindowsLogonSessionBinding(
            "S-1-5-21-100-200-300-1001",
            0x0000000100000042,
            3,
            Guid.Parse("7d0f96c6-1b1d-4c8f-a5ab-1db5d2f15a90"));
        var payload = new O46JournalPayload(
            InstallationId, SetupOperationId, ChallengeRequestId, ChallengeId,
            O46JournalPayload.CurrentContractVersion, O46JournalPayload.CurrentPurpose,
            new string('a', 64), new string('b', 64), AccountId,
            "owner", "test-only-versioned-password-hash",
            O46JournalPayload.CurrentPasswordHashVersion, "Owner", "owner@example.test",
            binding, O46BootstrapJournalPhase.Claimed, ReceiptId);
        var metadata = new O46JournalRecord(
            InstallationId, 0, O46JournalRecordState.Committed, new string('c', 64),
            O46JournalConstants.GenesisPreviousHash, SetupOperationId, new string('b', 64),
            AuthenticationVerified: true);
        var journal = new FakeJournal(new O46DecodedJournalRecord(metadata, payload));
        var writer = new FakeReceiptWriter { ReceiptAlreadyCommitted = true };
        using var services = new ServiceCollection().BuildServiceProvider();
        using var hosted = new O46OwnerBootstrapPipeHostedService(
            services, journal, writer,
            NullLogger<O46OwnerBootstrapPipeHostedService>.Instance);

        await hosted.StartAsync(CancellationToken.None);
        await journal.ReadCompleted.Task.WaitAsync(TimeSpan.FromSeconds(5));
        await hosted.StopAsync(CancellationToken.None);

        Assert.Equal(1, journal.ReadCalls);
        Assert.Equal(0, writer.WriteCalls);
        Assert.Equal(AccountId, writer.StatusCheckAccountId);
        Assert.Equal(ReceiptId, writer.StatusCheckReceiptId);
    }

    private sealed class FakeReceiptWriter : IO46OwnerBootstrapSetupReceiptWriter
    {
        public int WriteCalls { get; private set; }
        public bool ReceiptAlreadyCommitted { get; init; }
        public Guid StatusCheckAccountId { get; private set; }
        public Guid StatusCheckReceiptId { get; private set; }
        public Guid AccountId { get; private set; }
        public Guid ReceiptId { get; private set; }
        public TaskCompletionSource WriteCompleted { get; } =
            new(TaskCreationOptions.RunContinuationsAsynchronously);

        public Task<bool> IsOwnerBoundReceiptCommittedAsync(
            Guid accountId,
            Guid receiptId,
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();
            StatusCheckAccountId = accountId;
            StatusCheckReceiptId = receiptId;
            return Task.FromResult(ReceiptAlreadyCommitted);
        }

        public Task RecordOwnerBoundAsync(
            Guid accountId,
            Guid receiptId,
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();
            WriteCalls++;
            AccountId = accountId;
            ReceiptId = receiptId;
            WriteCompleted.TrySetResult();
            return Task.CompletedTask;
        }
    }

    private sealed class FakeJournal(O46DecodedJournalRecord record) : IO46OwnerBootstrapJournal
    {
        public int ReadCalls { get; private set; }
        public TaskCompletionSource ReadCompleted { get; } =
            new(TaskCreationOptions.RunContinuationsAsynchronously);

        public Task<O46DecodedJournalRecord?> ReadLatestCommittedAsync(
            CancellationToken cancellationToken = default,
            WindowsLogonSessionBinding? authenticatedClientBinding = null,
            bool allowColdRecovery = false,
            bool readOnlyInspection = false)
        {
            cancellationToken.ThrowIfCancellationRequested();
            ReadCalls++;
            ReadCompleted.TrySetResult();
            return Task.FromResult<O46DecodedJournalRecord?>(record);
        }

        public Task InitializeAsync(
            O46JournalPayload initialPayload,
            CancellationToken cancellationToken = default) =>
            throw new NotSupportedException();

        public Task AppendAsync(
            O46JournalPayload payload,
            CancellationToken cancellationToken = default) =>
            throw new NotSupportedException();
    }
}
