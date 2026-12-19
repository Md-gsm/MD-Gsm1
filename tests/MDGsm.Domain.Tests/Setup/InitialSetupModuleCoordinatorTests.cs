using System.Security.Cryptography;
using System.Text;
using MDGsm.Application.Setup;
using Xunit;

namespace MDGsm.Domain.Tests.Setup;

public sealed class InitialSetupModuleCoordinatorTests
{
    private static readonly Guid InstallationId = Guid.CreateVersion7();
    private static readonly Guid OperationId = Guid.CreateVersion7();
    private static readonly DateTimeOffset Now = DateTimeOffset.UtcNow;

    [Fact]
    public async Task Continue_executes_owner_organization_accounting_and_platform_completion_in_order()
    {
        var fixture = new Fixture();
        var result = await fixture.Coordinator.ContinueAsync(InstallationId, OperationId, CancellationToken.None);

        Assert.Equal(InitialSetupCoordinatorStatus.Completed, result.Status);
        Assert.Equal(InitialSetupStage.Completed, result.Stage);
        Assert.Equal(4, fixture.Store.State!.Receipts.Count);
        Assert.Equal(1, fixture.Organization.ExecuteCount);
        Assert.Equal(1, fixture.Accounting.ExecuteCount);
        Assert.Null(fixture.Store.State.PendingAttempt);
    }

    [Fact]
    public async Task Continue_accepts_identityaccess_owner_commit_timestamp_distinct_from_platform_projection()
    {
        var authoritativeCommitTime = Now.AddMilliseconds(-25);
        var fixture = new Fixture(authoritativeOwnerCommittedAtUtc: authoritativeCommitTime);

        var result = await fixture.Coordinator.ContinueAsync(
            InstallationId, OperationId, CancellationToken.None);

        Assert.Equal(InitialSetupCoordinatorStatus.Completed, result.Status);
        Assert.Equal(InitialSetupStage.Completed, result.Stage);
        Assert.Equal(1, fixture.Organization.ExecuteCount);
        Assert.Equal(1, fixture.Accounting.ExecuteCount);
        Assert.Equal(4, fixture.Store.State!.Receipts.Count);
        Assert.Null(fixture.Store.State.PendingAttempt);
    }

    [Fact]
    public async Task Exact_replay_after_completed_does_not_reinvoke_module_commands()
    {
        var fixture = new Fixture();
        var first = await fixture.Coordinator.ContinueAsync(InstallationId, OperationId, CancellationToken.None);
        var second = await fixture.Coordinator.ContinueAsync(InstallationId, OperationId, CancellationToken.None);

        Assert.Equal(InitialSetupCoordinatorStatus.Completed, first.Status);
        Assert.Equal(InitialSetupCoordinatorStatus.Completed, second.Status);
        Assert.Equal(1, fixture.Organization.ExecuteCount);
        Assert.Equal(1, fixture.Accounting.ExecuteCount);
    }

    [Fact]
    public async Task Unknown_organization_commit_is_reconciled_from_owner_receipt_after_restart()
    {
        var fixture = new Fixture();
        fixture.Organization.ThrowAfterCommitOnce = true;

        var interrupted = await fixture.Coordinator.ContinueAsync(
            InstallationId, OperationId, CancellationToken.None);
        Assert.Equal(InitialSetupCoordinatorStatus.RecoveryRequired, interrupted.Status);
        Assert.Equal(InitialSetupStage.RecoveryRequired, interrupted.Stage);
        Assert.NotNull(fixture.Store.State!.PendingAttempt);
        Assert.Equal(SetupAttemptStatus.OutcomeUnknown, fixture.Store.State.PendingAttempt!.Status);
        Assert.NotNull(fixture.Organization.Receipt);
        Assert.Equal(0, fixture.Accounting.ExecuteCount);

        var recovered = await fixture.Coordinator.ContinueAsync(
            InstallationId, OperationId, CancellationToken.None);

        Assert.Equal(InitialSetupCoordinatorStatus.Completed, recovered.Status);
        Assert.Equal(InitialSetupStage.Completed, recovered.Stage);
        Assert.Equal(1, fixture.Organization.ExecuteCount);
        Assert.Equal(1, fixture.Accounting.ExecuteCount);
    }

    [Fact]
    public async Task Completion_write_ahead_intent_is_reused_after_restart_before_final_append()
    {
        var fixture = new Fixture();
        fixture.Store.RejectCompletedAppendOnce = true;

        var interrupted = await fixture.Coordinator.ContinueAsync(
            InstallationId, OperationId, CancellationToken.None);

        Assert.Equal(InitialSetupCoordinatorStatus.Conflict, interrupted.Status);
        Assert.Equal(InitialSetupStage.InitialFiscalPeriodCreated, interrupted.Stage);
        Assert.Equal(InitialSetupStage.Completed, fixture.Store.State!.PendingAttempt!.ExpectedStage);

        var completed = await fixture.Coordinator.ContinueAsync(
            InstallationId, OperationId, CancellationToken.None);

        Assert.Equal(InitialSetupCoordinatorStatus.Completed, completed.Status);
        Assert.Equal(InitialSetupStage.Completed, completed.Stage);
        Assert.Null(fixture.Store.State!.PendingAttempt);
        Assert.Equal(1, fixture.Organization.ExecuteCount);
        Assert.Equal(1, fixture.Accounting.ExecuteCount);
    }

    [Fact]
    public async Task Missing_owner_receipt_never_creates_organization_or_accounting_records()
    {
        var fixture = new Fixture { OwnerReceiptMissing = true };
        var result = await fixture.Coordinator.ContinueAsync(
            InstallationId, OperationId, CancellationToken.None);

        Assert.Equal(InitialSetupCoordinatorStatus.WaitingForOwner, result.Status);
        Assert.Equal(0, fixture.Organization.ExecuteCount);
        Assert.Equal(0, fixture.Accounting.ExecuteCount);
    }

    private sealed class Fixture
    {
        public InMemoryLifecycleStore Store { get; }
        public InputStore Inputs { get; }
        public OwnerReader Owner { get; }
        public OrganizationPort Organization { get; }
        public AccountingPort Accounting { get; }
        public InitialSetupModuleCoordinator Coordinator { get; }
        public bool OwnerReceiptMissing { get; init; }

        public Fixture(DateTimeOffset? authoritativeOwnerCommittedAtUtc = null)
        {
            var ownerReceipt = CreateOwnerReceipt();
            Store = new InMemoryLifecycleStore(
                InitialSetupLifecycle.Start(InstallationId, OperationId)
                    .BeginAttempt(0, Guid.CreateVersion7(), InitialSetupStage.OwnerBound,
                        SetupReceiptOwner.IdentityAccess, ownerReceipt.PayloadFingerprint, Now)
                    .Apply(ownerReceipt));
            Inputs = new InputStore(InitialSetupInputSnapshot.Create(
                InstallationId, OperationId, "فروشگاه آزمایشی", 1405, Now));
            var authoritativeOwnerReceipt = authoritativeOwnerCommittedAtUtc is { } committedAtUtc
                ? new SetupStepReceipt(
                    ownerReceipt.InstallationId,
                    ownerReceipt.SetupOperationId,
                    ownerReceipt.Stage,
                    ownerReceipt.Owner,
                    ownerReceipt.ModuleReceiptId,
                    ownerReceipt.PayloadFingerprint,
                    committedAtUtc,
                    ownerReceipt.ResourceReferences)
                : ownerReceipt;
            Owner = new OwnerReader(authoritativeOwnerReceipt, () => OwnerReceiptMissing);
            Organization = new OrganizationPort(ownerReceipt.ResourceReferences.AccountId!.Value);
            Accounting = new AccountingPort();
            Coordinator = new InitialSetupModuleCoordinator(Store, Inputs, Owner, Organization, Accounting);
        }

        private static SetupStepReceipt CreateOwnerReceipt() =>
            new(InstallationId, OperationId, InitialSetupStage.OwnerBound,
                SetupReceiptOwner.IdentityAccess, OperationId,
                Fingerprint("owner-claim"), Now,
                new SetupResourceReferences(AccountId: Guid.CreateVersion7()));
    }

    private sealed class InMemoryLifecycleStore : IInitialSetupLifecycleStore
    {
        public InitialSetupLifecycle? State { get; private set; }
        public bool RejectCompletedAppendOnce { get; set; }
        public InMemoryLifecycleStore(InitialSetupLifecycle state) => State = state;

        public ValueTask<InitialSetupLifecycle?> LoadAsync(Guid installationId, Guid setupOperationId, CancellationToken cancellationToken) =>
            ValueTask.FromResult(State);

        public ValueTask<bool> TryBeginAttemptAsync(InitialSetupLifecycle expected, Guid attemptId,
            InitialSetupStage expectedStage, SetupReceiptOwner expectedOwner, string payloadFingerprint,
            DateTimeOffset startedAtUtc, CancellationToken cancellationToken)
        {
            if (State is null || !State.MatchesSnapshot(expected)) return ValueTask.FromResult(false);
            State = State.BeginAttempt(expected.Version, attemptId, expectedStage, expectedOwner, payloadFingerprint, startedAtUtc);
            return ValueTask.FromResult(true);
        }

        public ValueTask<bool> TryMarkAttemptOutcomeUnknownAsync(InitialSetupLifecycle expected, Guid attemptId, CancellationToken cancellationToken)
        {
            if (State is null || !State.MatchesSnapshot(expected)) return ValueTask.FromResult(false);
            State = State.MarkAttemptOutcomeUnknown(expected.Version, attemptId);
            return ValueTask.FromResult(true);
        }

        public ValueTask<bool> TryAppendAsync(InitialSetupLifecycle expected, SetupStepReceipt receipt, CancellationToken cancellationToken)
        {
            if (State is null || !State.MatchesSnapshot(expected)) return ValueTask.FromResult(false);
            if (receipt.Stage == InitialSetupStage.Completed && RejectCompletedAppendOnce)
            {
                RejectCompletedAppendOnce = false;
                return ValueTask.FromResult(false);
            }
            State = State.Apply(receipt);
            return ValueTask.FromResult(true);
        }

        public ValueTask<bool> TryRequireRecoveryAsync(InitialSetupLifecycle expected, string recoveryCode, CancellationToken cancellationToken)
        {
            if (State is null || !State.MatchesSnapshot(expected)) return ValueTask.FromResult(false);
            State = State.RequireRecovery(recoveryCode);
            return ValueTask.FromResult(true);
        }

        public ValueTask<bool> TryResolveRecoveryAsync(InitialSetupLifecycle expected,
            IReadOnlyCollection<SetupStepReceipt> verifiedModuleReceipts, CancellationToken cancellationToken)
        {
            if (State is null || !State.MatchesSnapshot(expected)) return ValueTask.FromResult(false);
            State = State.ResolveRecovery(verifiedModuleReceipts);
            return ValueTask.FromResult(true);
        }
    }

    private sealed class InputStore(InitialSetupInputSnapshot snapshot) : IInitialSetupInputSnapshotStore
    {
        public ValueTask<InitialSetupInputSnapshot> SaveAsync(string shopDisplayName, int jalaliFiscalYear, CancellationToken cancellationToken) =>
            ValueTask.FromResult(InitialSetupInputSnapshot.Create(
                snapshot.InstallationId, snapshot.SetupOperationId, shopDisplayName, jalaliFiscalYear, DateTimeOffset.UtcNow));

        public ValueTask<InitialSetupInputSnapshot?> ReadAsync(CancellationToken cancellationToken) =>
            ValueTask.FromResult<InitialSetupInputSnapshot?>(snapshot);
    }

    private sealed class OwnerReader(SetupStepReceipt receipt, Func<bool> missing) : IInitialSetupOwnerReceiptReader
    {
        public ValueTask<SetupStepReceipt?> ReadCommittedOwnerReceiptAsync(Guid installationId, Guid setupOperationId, CancellationToken cancellationToken) =>
            ValueTask.FromResult<SetupStepReceipt?>(missing() ? null : receipt);
    }

    private sealed class OrganizationPort(Guid accountId) : IInitialSetupOrganizationBootstrapPort
    {
        public int ExecuteCount { get; private set; }
        public bool ThrowAfterCommitOnce { get; set; }
        public SetupStepReceipt? Receipt { get; private set; }

        public string CreatePayloadFingerprint(Guid installationId, Guid setupOperationId, string shopDisplayName, Guid verifiedOwnerAccountId) =>
            Fingerprint($"organization|{installationId:D}|{setupOperationId:D}|{shopDisplayName}|{verifiedOwnerAccountId:D}");

        public ValueTask ExecuteAsync(Guid installationId, Guid setupOperationId, string shopDisplayName, Guid verifiedOwnerAccountId, CancellationToken cancellationToken)
        {
            ExecuteCount++;
            var fingerprint = CreatePayloadFingerprint(installationId, setupOperationId, shopDisplayName, verifiedOwnerAccountId);
            var organizationId = Guid.CreateVersion7();
            Receipt = new SetupStepReceipt(installationId, setupOperationId,
                InitialSetupStage.OrganizationCreated, SetupReceiptOwner.Organization,
                Guid.CreateVersion7(), fingerprint, DateTimeOffset.UtcNow,
                new SetupResourceReferences(
                    AccountId: accountId,
                    OrganizationId: organizationId,
                    OrganizationUnitId: Guid.CreateVersion7(),
                    BranchId: Guid.CreateVersion7(),
                    WarehouseId: Guid.CreateVersion7(),
                    OwnerAccountId: verifiedOwnerAccountId,
                    AccountBranchAssignmentId: Guid.CreateVersion7(),
                    AccountWarehouseAssignmentId: Guid.CreateVersion7()));
            if (ThrowAfterCommitOnce)
            {
                ThrowAfterCommitOnce = false;
                throw new IOException("Simulated lost response after module commit.");
            }
            return ValueTask.CompletedTask;
        }

        public ValueTask<SetupStepReceipt?> ReadCommittedReceiptAsync(Guid installationId, Guid setupOperationId, CancellationToken cancellationToken) =>
            ValueTask.FromResult(Receipt);
    }

    private sealed class AccountingPort : IInitialSetupFiscalPeriodBootstrapPort
    {
        public int ExecuteCount { get; private set; }
        public SetupStepReceipt? Receipt { get; private set; }

        public string CreatePayloadFingerprint(Guid installationId, Guid setupOperationId, int jalaliFiscalYear, Guid verifiedOrganizationId) =>
            Fingerprint($"accounting|{installationId:D}|{setupOperationId:D}|{jalaliFiscalYear}|{verifiedOrganizationId:D}");

        public ValueTask ExecuteAsync(Guid installationId, Guid setupOperationId, int jalaliFiscalYear, Guid verifiedOrganizationId, CancellationToken cancellationToken)
        {
            ExecuteCount++;
            var fingerprint = CreatePayloadFingerprint(installationId, setupOperationId, jalaliFiscalYear, verifiedOrganizationId);
            Receipt = new SetupStepReceipt(installationId, setupOperationId,
                InitialSetupStage.InitialFiscalPeriodCreated, SetupReceiptOwner.Accounting,
                Guid.CreateVersion7(), fingerprint, DateTimeOffset.UtcNow,
                new SetupResourceReferences(
                    OrganizationId: verifiedOrganizationId,
                    FiscalPeriodId: Guid.CreateVersion7()));
            return ValueTask.CompletedTask;
        }

        public ValueTask<SetupStepReceipt?> ReadCommittedReceiptAsync(Guid installationId, Guid setupOperationId, CancellationToken cancellationToken) =>
            ValueTask.FromResult(Receipt);
    }

    private static string Fingerprint(string value)
    {
        var digest = SHA256.HashData(Encoding.UTF8.GetBytes(value));
        try { return Convert.ToHexString(digest).ToLowerInvariant(); }
        finally { CryptographicOperations.ZeroMemory(digest); }
    }
}
