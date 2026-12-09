using MDGsm.Application.SetupLifecycle;

namespace MDGsm.Domain.Tests.Platform;

public sealed class CentralSetupLifecycleCoordinatorTests
{
    private static readonly Guid InstallationId = Guid.Parse("01945b3a-7c20-7000-8000-000000000001");
    private static readonly Guid OperationId = Guid.Parse("01945b3a-7c20-7000-8000-000000000002");

    [Fact]
    public async Task First_run_requires_owner_organization_fiscal_period_then_explicit_completion()
    {
        var store = new InMemoryStore(CreateInitialState());
        var coordinator = new CentralSetupLifecycleCoordinator(store, TimeProvider.System);

        var owner = await coordinator.RecordReceiptAsync(Request(SetupLifecycleStage.OwnerBound, 10, 110), CancellationToken.None);
        Assert.Equal(SetupLifecycleCommandCode.Applied, owner.Code);
        Assert.Equal(SetupLifecycleStatus.OwnerBound, owner.Snapshot!.Status);

        var organization = await coordinator.RecordReceiptAsync(Request(SetupLifecycleStage.OrganizationCreated, 20, 120), CancellationToken.None);
        Assert.Equal(SetupLifecycleCommandCode.Applied, organization.Code);
        Assert.Equal(SetupLifecycleStatus.OrganizationCreated, organization.Snapshot!.Status);

        var fiscalPeriod = await coordinator.RecordReceiptAsync(Request(SetupLifecycleStage.InitialFiscalPeriodCreated, 30, 130), CancellationToken.None);
        Assert.Equal(SetupLifecycleCommandCode.Applied, fiscalPeriod.Code);
        Assert.Equal(SetupLifecycleStatus.InitialFiscalPeriodCreated, fiscalPeriod.Snapshot!.Status);
        Assert.Null(fiscalPeriod.Snapshot.CompletedAtUtc);

        var completed = await coordinator.MarkCompletedAsync(InstallationId, OperationId, CancellationToken.None);
        Assert.Equal(SetupLifecycleCommandCode.Applied, completed.Code);
        Assert.Equal(SetupLifecycleStatus.Completed, completed.Snapshot!.Status);
        Assert.NotNull(completed.Snapshot.CompletedAtUtc);
        Assert.Equal(3, completed.Snapshot.Receipts.Count);
    }

    [Fact]
    public async Task Out_of_order_receipt_is_rejected_without_changing_state()
    {
        var store = new InMemoryStore(CreateInitialState());
        var coordinator = new CentralSetupLifecycleCoordinator(store, TimeProvider.System);

        var result = await coordinator.RecordReceiptAsync(Request(SetupLifecycleStage.OrganizationCreated, 20, 120), CancellationToken.None);

        Assert.Equal(SetupLifecycleCommandCode.InvalidTransition, result.Code);
        Assert.Equal(SetupLifecycleStatus.NotStarted, (await store.ReadAsync(CancellationToken.None)).Snapshot.Status);
    }

    [Fact]
    public async Task Exact_receipt_replay_is_idempotent_but_conflicting_replay_is_rejected()
    {
        var store = new InMemoryStore(CreateInitialState());
        var coordinator = new CentralSetupLifecycleCoordinator(store, TimeProvider.System);
        var request = Request(SetupLifecycleStage.OwnerBound, 10, 110);

        Assert.Equal(SetupLifecycleCommandCode.Applied,
            (await coordinator.RecordReceiptAsync(request, CancellationToken.None)).Code);
        Assert.Equal(SetupLifecycleCommandCode.AlreadyApplied,
            (await coordinator.RecordReceiptAsync(request, CancellationToken.None)).Code);

        var conflicting = request with { ReceiptId = Uuid7(999) };
        Assert.Equal(SetupLifecycleCommandCode.ConflictingReplay,
            (await coordinator.RecordReceiptAsync(conflicting, CancellationToken.None)).Code);
    }

    [Fact]
    public async Task Installation_and_operation_identity_must_match_the_persisted_setup()
    {
        var store = new InMemoryStore(CreateInitialState());
        var coordinator = new CentralSetupLifecycleCoordinator(store, TimeProvider.System);
        var wrongInstallation = Request(SetupLifecycleStage.OwnerBound, 10, 110) with { InstallationId = Uuid7(99) };
        var wrongOperation = Request(SetupLifecycleStage.OwnerBound, 10, 110) with { SetupOperationId = Uuid7(98) };

        Assert.Equal(SetupLifecycleCommandCode.IdentityMismatch,
            (await coordinator.RecordReceiptAsync(wrongInstallation, CancellationToken.None)).Code);
        Assert.Equal(SetupLifecycleCommandCode.IdentityMismatch,
            (await coordinator.RecordReceiptAsync(wrongOperation, CancellationToken.None)).Code);
    }

    [Fact]
    public async Task Recovery_required_state_never_advances_automatically()
    {
        var state = CreateInitialState() with
        {
            SetupOperationId = null,
            Status = SetupLifecycleStatus.RecoveryRequired,
            RecoveryReason = "legacy-installation-requires-setup-reconciliation"
        };
        var store = new InMemoryStore(state);
        var coordinator = new CentralSetupLifecycleCoordinator(store, TimeProvider.System);

        var result = await coordinator.RecordReceiptAsync(Request(SetupLifecycleStage.OwnerBound, 10, 110), CancellationToken.None);

        Assert.Equal(SetupLifecycleCommandCode.RecoveryRequired, result.Code);
        Assert.Equal(SetupLifecycleStatus.RecoveryRequired, (await store.ReadAsync(CancellationToken.None)).Snapshot.Status);
    }

    [Fact]
    public async Task Completion_is_rejected_when_any_committed_receipt_is_missing()
    {
        var invalidState = CreateInitialState() with { Status = SetupLifecycleStatus.InitialFiscalPeriodCreated };
        var store = new InMemoryStore(invalidState);
        var coordinator = new CentralSetupLifecycleCoordinator(store, TimeProvider.System);

        var result = await coordinator.MarkCompletedAsync(InstallationId, OperationId, CancellationToken.None);

        Assert.Equal(SetupLifecycleCommandCode.InvalidState, result.Code);
    }

    private static Guid Uuid7(int suffix) =>
        Guid.Parse($"01945b3a-7c20-7000-8000-{suffix:000000000000}");

    private static RecordSetupLifecycleReceipt Request(string stage, int receipt, int subject) =>
        new(stage, InstallationId, OperationId, Uuid7(receipt), Uuid7(subject));

    private static SetupLifecycleSnapshot CreateInitialState() =>
        new(
            1,
            InstallationId,
            OperationId,
            SetupLifecycleStatus.NotStarted,
            new Dictionary<string, SetupLifecycleReceipt>(StringComparer.Ordinal),
            null,
            DateTimeOffset.Parse("2026-12-09T00:00:00+00:00"),
            DateTimeOffset.Parse("2026-12-09T00:00:00+00:00"),
            null);

    private sealed class InMemoryStore(SetupLifecycleSnapshot initial) : ICentralSetupLifecycleStore
    {
        private SetupLifecycleSnapshot _snapshot = initial;
        private int _revision;

        public Task<SetupLifecycleReadResult> ReadAsync(CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            return Task.FromResult(new SetupLifecycleReadResult(
                _revision.ToString(System.Globalization.CultureInfo.InvariantCulture),
                Clone(_snapshot)));
        }

        public Task<bool> TryWriteAsync(
            string expectedRevision,
            SetupLifecycleSnapshot next,
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            if (!string.Equals(expectedRevision, _revision.ToString(System.Globalization.CultureInfo.InvariantCulture), StringComparison.Ordinal))
                return Task.FromResult(false);
            _snapshot = Clone(next);
            _revision++;
            return Task.FromResult(true);
        }

        private static SetupLifecycleSnapshot Clone(SetupLifecycleSnapshot source) =>
            source with
            {
                Receipts = new Dictionary<string, SetupLifecycleReceipt>(source.Receipts, StringComparer.Ordinal)
            };
    }
}
