using System.Data.Common;
using System.Globalization;
using MDGsm.Accounting.Application;
using MDGsm.Accounting.Contracts;
using MDGsm.Accounting.Domain;
using Xunit;

namespace MDGsm.Domain.Tests.Accounting;

public sealed class FiscalPeriodLifecycleServiceTests
{
    [Fact]
    public async Task Create_derives_the_inclusive_Gregorian_range_from_the_selected_Jalali_year()
    {
        var store = new CapturingStore();
        var service = new FiscalPeriodLifecycleService(store);
        var actor = new FiscalPeriodActor(Guid.NewGuid(), Guid.NewGuid(), 1);
        var command = new CreateFiscalPeriodCommand(
            Guid.NewGuid(), Guid.NewGuid(), 1405, "افتتاح دوره مالی جدید");

        var result = await service.CreateAsync(
            connection: null!,
            transaction: null!,
            actor,
            command,
            CancellationToken.None);

        Assert.Equal("CREATED", result.Outcome);
        Assert.NotNull(store.LastInput);
        Assert.Equal(1405, store.LastInput!.JalaliYear);
        Assert.Equal(InitialFiscalCalendarMode.Persian, store.LastInput.CalendarMode);
        Assert.True(store.LastInput.StartsOn < store.LastInput.EndsOn);

        var calendar = new PersianCalendar();
        Assert.Equal(1405, calendar.GetYear(store.LastInput.StartsOn.ToDateTime(TimeOnly.MinValue)));
        Assert.Equal(1405, calendar.GetYear(store.LastInput.EndsOn.ToDateTime(TimeOnly.MinValue)));
        Assert.Equal(store.LastInput.EndsOn.AddDays(1),
            InitialFiscalPeriodInput.CreateFromPersianYear(1406).StartsOn);
        Assert.Equal(64, store.LastRequestSha256!.Length);
        Assert.All(store.LastRequestSha256, character =>
            Assert.True(character is >= '0' and <= '9' or >= 'a' and <= 'f'));
    }

    [Fact]
    public async Task Close_rejects_each_incomplete_attestation_before_opening_a_persistence_command()
    {
        var store = new CapturingStore();
        var service = new FiscalPeriodLifecycleService(store);
        var actor = new FiscalPeriodActor(Guid.NewGuid(), Guid.NewGuid(), 1);
        var commandId = Guid.NewGuid();
        var periodId = Guid.NewGuid();

        var incomplete = new PeriodCloseEvidence(
            BankReconciled: true,
            CashReconciled: true,
            PartySubledgersReconciled: true,
            InventoryReconciled: true,
            TaxReconciled: true,
            SuspenseAccountsResolved: true,
            NoPendingJournals: true,
            NoPendingApprovalManualJournals: false);

        await Assert.ThrowsAsync<InvalidOperationException>(async () =>
            await service.CloseAsync(
                null!, null!, actor,
                new CloseFiscalPeriodCommand(commandId, periodId, 1, "دوره بسته شود", incomplete),
                CancellationToken.None));

        Assert.Equal(0, store.CloseCalls);
    }

    private sealed class CapturingStore : IFiscalPeriodLifecycleStore
    {
        public InitialFiscalPeriodInput? LastInput { get; private set; }
        public string? LastRequestSha256 { get; private set; }
        public int CloseCalls { get; private set; }

        public Task<FiscalPeriodCommandResult> CreateAsync(
            DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor,
            CreateFiscalPeriodCommand command, InitialFiscalPeriodInput input, string requestSha256,
            CancellationToken cancellationToken)
        {
            LastInput = input;
            LastRequestSha256 = requestSha256;
            return Task.FromResult(new FiscalPeriodCommandResult(
                "CREATED", command.PeriodId, Guid.NewGuid(), null, "Open", 1));
        }

        public Task<FiscalPeriodCommandResult> CloseAsync(
            DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor,
            CloseFiscalPeriodCommand command, string requestSha256, CancellationToken cancellationToken)
        {
            CloseCalls++;
            throw new NotSupportedException();
        }

        public Task<FiscalPeriodCommandResult> RequestReopenAsync(
            DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor,
            RequestFiscalPeriodReopenCommand command, string requestSha256, CancellationToken cancellationToken) =>
            throw new NotSupportedException();

        public Task<FiscalPeriodCommandResult> ApproveReopenAsync(
            DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor,
            DecideFiscalPeriodReopenCommand command, string requestSha256, CancellationToken cancellationToken) =>
            throw new NotSupportedException();

        public Task<FiscalPeriodCommandResult> RejectReopenAsync(
            DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor,
            DecideFiscalPeriodReopenCommand command, string requestSha256, CancellationToken cancellationToken) =>
            throw new NotSupportedException();

        public Task<IReadOnlyList<FiscalPeriodDto>> ReadPeriodsAsync(
            DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor, CancellationToken cancellationToken) =>
            Task.FromResult<IReadOnlyList<FiscalPeriodDto>>(Array.Empty<FiscalPeriodDto>());

        public Task<IReadOnlyList<FiscalPeriodTransitionDto>> ReadHistoryAsync(
            DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor, Guid periodId, CancellationToken cancellationToken) =>
            Task.FromResult<IReadOnlyList<FiscalPeriodTransitionDto>>(Array.Empty<FiscalPeriodTransitionDto>());

        public Task<IReadOnlyList<FiscalPeriodReopenRequestDto>> ReadPendingReopenRequestsAsync(
            DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor, CancellationToken cancellationToken) =>
            Task.FromResult<IReadOnlyList<FiscalPeriodReopenRequestDto>>(Array.Empty<FiscalPeriodReopenRequestDto>());
    }
}
