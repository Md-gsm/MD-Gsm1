using System;
using System.IO;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.Api;
using MDGsm.Client.Setup;
using MDGsm.Application.Setup;
using Xunit;

namespace MDGsm.Domain.Tests.Setup;

public sealed class InitialSetupPersistentCompletionTests
{
    private static readonly DateTimeOffset Now = new(2026, 12, 17, 0, 0, 0, TimeSpan.Zero);
    private const string OwnerFingerprint = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    private const string OrganizationFingerprint = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
    private const string FiscalFingerprint = "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc";

    [Fact]
    public async Task Completed_setup_survives_store_recreation_and_retry_and_rejects_all_backward_transitions()
    {
        var installationId = Guid.CreateVersion7();
        var operationId = Guid.CreateVersion7();
        var directory = Path.Combine(Path.GetTempPath(), "mdgsm-setup-completed-" + Guid.CreateVersion7().ToString("N"));
        Directory.CreateDirectory(directory);
        var statePath = Path.Combine(directory, "setup-state.json");

        try
        {
            var v1 = $$"""
            {
              "SchemaVersion": 1,
              "InstallationId": "{{installationId:D}}",
              "SetupOperationId": "{{operationId:D}}",
              "Status": "NotStarted",
              "CreatedAtUtc": "{{Now:O}}",
              "UpdatedAtUtc": "{{Now:O}}",
              "RecoveryReason": null,
              "Receipts": {}
            }
            """;
            await File.WriteAllTextAsync(statePath, v1, new UTF8Encoding(encoderShouldEmitUTF8Identifier: false));

            var firstStore = new O46FileInitialSetupLifecycleStore(statePath, installationId);
            _ = await firstStore.LoadAsync(installationId, operationId, CancellationToken.None);
            _ = await firstStore.SaveAsync("فروشگاه پایدار", 1405, CancellationToken.None);

            var accountId = Guid.CreateVersion7();
            var organizationId = Guid.CreateVersion7();
            var ownerReceipt = new SetupStepReceipt(
                installationId, operationId, InitialSetupStage.OwnerBound,
                SetupReceiptOwner.IdentityAccess, operationId, OwnerFingerprint, Now,
                new SetupResourceReferences(AccountId: accountId));
            var organizationReceipt = new SetupStepReceipt(
                installationId, operationId, InitialSetupStage.OrganizationCreated,
                SetupReceiptOwner.Organization, Guid.CreateVersion7(), OrganizationFingerprint, Now.AddMinutes(1),
                new SetupResourceReferences(
                    AccountId: accountId,
                    OrganizationId: organizationId,
                    OrganizationUnitId: Guid.CreateVersion7(),
                    BranchId: Guid.CreateVersion7(),
                    WarehouseId: Guid.CreateVersion7(),
                    OwnerAccountId: accountId,
                    AccountBranchAssignmentId: Guid.CreateVersion7(),
                    AccountWarehouseAssignmentId: Guid.CreateVersion7()));
            var fiscalReceipt = new SetupStepReceipt(
                installationId, operationId, InitialSetupStage.InitialFiscalPeriodCreated,
                SetupReceiptOwner.Accounting, operationId, FiscalFingerprint, Now.AddMinutes(2),
                new SetupResourceReferences(
                    OrganizationId: organizationId,
                    FiscalPeriodId: Guid.CreateVersion7()));

            var owner = new OwnerReader(ownerReceipt);
            var organization = new OrganizationPort(organizationReceipt, OrganizationFingerprint);
            var accounting = new AccountingPort(fiscalReceipt, FiscalFingerprint);
            var coordinator = new InitialSetupModuleCoordinator(
                firstStore, firstStore, owner, organization, accounting);

            var completed = await coordinator.ContinueAsync(installationId, operationId, CancellationToken.None);
            Assert.Equal(InitialSetupCoordinatorStatus.Completed, completed.Status);
            Assert.Equal(InitialSetupStage.Completed, completed.Stage);
            Assert.Equal(1, organization.ExecuteCount);
            Assert.Equal(1, accounting.ExecuteCount);

            // Simulate process close/restart and installer Repair: a new store
            // instance must load the same terminal state from the same file.
            var restartedStore = new O46FileInitialSetupLifecycleStore(statePath, installationId);
            var restored = await restartedStore.LoadAsync(installationId, operationId, CancellationToken.None);
            Assert.NotNull(restored);
            Assert.Equal(InitialSetupStage.Completed, restored.Stage);
            Assert.True(restored.IsSetupComplete);
            Assert.True(restored.MustHandOffToLogin);
            Assert.Null(restored.PendingAttempt);
            Assert.Equal(4, restored.Receipts.Count);
            Assert.Equal(
                InitialSetupStartupRoute.Login,
                InitialSetupStartupRouter.Classify(
                    lifecycleStateValid: true,
                    setupCompleted: restored.MustHandOffToLogin,
                    showWizardHint: true,
                    securityProfileValid: true,
                    installationIdentityValid: true));

            var restartedCoordinator = new InitialSetupModuleCoordinator(
                restartedStore, restartedStore, owner, organization, accounting);
            var replay = await restartedCoordinator.ContinueAsync(installationId, operationId, CancellationToken.None);
            Assert.Equal(InitialSetupCoordinatorStatus.Completed, replay.Status);
            Assert.Equal(InitialSetupStage.Completed, replay.Stage);
            Assert.Equal(1, organization.ExecuteCount);
            Assert.Equal(1, accounting.ExecuteCount);

            await Assert.ThrowsAsync<InvalidOperationException>(async () =>
            {
                await restartedStore.TryBeginAttemptAsync(
                    restored, Guid.CreateVersion7(), InitialSetupStage.OwnerBound,
                    SetupReceiptOwner.IdentityAccess, OwnerFingerprint, Now.AddMinutes(3),
                    CancellationToken.None);
            });

            await Assert.ThrowsAsync<InvalidOperationException>(async () =>
            {
                await restartedStore.TryRequireRecoveryAsync(
                    restored, "late-recovery-after-completion", CancellationToken.None);
            });

            var changedOwnerReceipt = new SetupStepReceipt(
                installationId, operationId, InitialSetupStage.OwnerBound,
                SetupReceiptOwner.IdentityAccess, Guid.CreateVersion7(),
                new string('d', 64), Now.AddMinutes(4),
                ownerReceipt.ResourceReferences);
            await Assert.ThrowsAsync<InvalidOperationException>(async () =>
            {
                await restartedStore.TryAppendAsync(
                    restored, changedOwnerReceipt, CancellationToken.None);
            });
        }
        finally
        {
            Directory.Delete(directory, recursive: true);
        }
    }

    private sealed class OwnerReader(SetupStepReceipt receipt) : IInitialSetupOwnerReceiptReader
    {
        public ValueTask<SetupStepReceipt?> ReadCommittedOwnerReceiptAsync(
            Guid installationId, Guid setupOperationId, CancellationToken cancellationToken) =>
            ValueTask.FromResult<SetupStepReceipt?>(receipt);
    }

    private sealed class OrganizationPort(SetupStepReceipt receipt, string fingerprint)
        : IInitialSetupOrganizationBootstrapPort
    {
        private bool _committed;
        public int ExecuteCount { get; private set; }

        public string CreatePayloadFingerprint(Guid installationId, Guid setupOperationId,
            string shopDisplayName, Guid verifiedOwnerAccountId) => fingerprint;

        public ValueTask ExecuteAsync(Guid installationId, Guid setupOperationId,
            string shopDisplayName, Guid verifiedOwnerAccountId, CancellationToken cancellationToken)
        {
            ExecuteCount++;
            _committed = true;
            return ValueTask.CompletedTask;
        }

        public ValueTask<SetupStepReceipt?> ReadCommittedReceiptAsync(
            Guid installationId, Guid setupOperationId, CancellationToken cancellationToken) =>
            ValueTask.FromResult(_committed ? receipt : null);
    }

    private sealed class AccountingPort(SetupStepReceipt receipt, string fingerprint)
        : IInitialSetupFiscalPeriodBootstrapPort
    {
        private bool _committed;
        public int ExecuteCount { get; private set; }

        public string CreatePayloadFingerprint(Guid installationId, Guid setupOperationId,
            int jalaliFiscalYear, Guid verifiedOrganizationId) => fingerprint;

        public ValueTask ExecuteAsync(Guid installationId, Guid setupOperationId,
            int jalaliFiscalYear, Guid verifiedOrganizationId, CancellationToken cancellationToken)
        {
            ExecuteCount++;
            _committed = true;
            return ValueTask.CompletedTask;
        }

        public ValueTask<SetupStepReceipt?> ReadCommittedReceiptAsync(
            Guid installationId, Guid setupOperationId, CancellationToken cancellationToken) =>
            ValueTask.FromResult(_committed ? receipt : null);
    }
}
