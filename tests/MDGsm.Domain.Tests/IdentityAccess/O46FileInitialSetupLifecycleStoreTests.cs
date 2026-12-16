using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using MDGsm.Api;
using MDGsm.Application.Setup;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

public sealed class O46FileInitialSetupLifecycleStoreTests
{
    private static readonly DateTimeOffset Now = new(2026, 12, 15, 18, 0, 0, TimeSpan.Zero);
    private const string Fingerprint = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";

    private static (string Directory, string Path, Guid InstallationId, Guid OperationId) NewFixture()
    {
        var directory = System.IO.Path.Combine(System.IO.Path.GetTempPath(), "mdgsm-first-run-" + Guid.CreateVersion7().ToString("N"));
        Directory.CreateDirectory(directory);
        return (directory, System.IO.Path.Combine(directory, "setup-state.json"), Guid.CreateVersion7(), Guid.CreateVersion7());
    }

    private static byte[] CreateV1State(
        Guid installationId,
        Guid operationId,
        string status = "NotStarted",
        JsonObject? receipts = null,
        string? recoveryReason = null)
    {
        var root = new JsonObject
        {
            ["SchemaVersion"] = 1,
            ["InstallationId"] = installationId.ToString("D"),
            ["SetupOperationId"] = operationId.ToString("D"),
            ["Status"] = status,
            ["CreatedAtUtc"] = Now.ToString("O"),
            ["UpdatedAtUtc"] = Now.ToString("O"),
            ["RecoveryReason"] = recoveryReason,
            ["InstallerOnlyMarker"] = "preserve-this-value",
            ["Receipts"] = receipts ?? new JsonObject()
        };
        return Encoding.UTF8.GetBytes(root.ToJsonString(new JsonSerializerOptions { WriteIndented = true }));
    }

    [Fact]
    public async Task Load_migrates_v1_notstarted_state_to_v2_and_preserves_installer_properties()
    {
        var fixture = NewFixture();
        try
        {
            await File.WriteAllBytesAsync(fixture.Path, CreateV1State(fixture.InstallationId, fixture.OperationId));
            var store = new O46FileInitialSetupLifecycleStore(fixture.Path, fixture.InstallationId);

            var lifecycle = await store.LoadAsync(fixture.InstallationId, fixture.OperationId, CancellationToken.None);

            Assert.NotNull(lifecycle);
            Assert.Equal(InitialSetupStage.NotStarted, lifecycle.Stage);
            Assert.Equal(0, lifecycle.Version);
            Assert.Null(lifecycle.PendingAttempt);

            using var persisted = JsonDocument.Parse(await File.ReadAllBytesAsync(fixture.Path));
            Assert.Equal(2, persisted.RootElement.GetProperty("SchemaVersion").GetInt32());
            Assert.Equal(0, persisted.RootElement.GetProperty("Version").GetInt64());
            Assert.Equal("preserve-this-value", persisted.RootElement.GetProperty("InstallerOnlyMarker").GetString());
            Assert.True(persisted.RootElement.GetProperty("Receipts").EnumerateObject().Any() == false);
        }
        finally
        {
            Directory.Delete(fixture.Directory, recursive: true);
        }
    }

    [Fact]
    public async Task First_run_inputs_are_persisted_and_restored_after_store_recreation()
    {
        var fixture = NewFixture();
        try
        {
            await File.WriteAllBytesAsync(fixture.Path, CreateV1State(fixture.InstallationId, fixture.OperationId));
            var firstStore = new O46FileInitialSetupLifecycleStore(fixture.Path, fixture.InstallationId);

            var saved = await firstStore.SaveAsync("فروشگاه نمونه", 1405, CancellationToken.None);

            var restartedStore = new O46FileInitialSetupLifecycleStore(fixture.Path, fixture.InstallationId);
            var restored = await restartedStore.ReadAsync(CancellationToken.None);

            Assert.NotNull(restored);
            Assert.Equal(fixture.InstallationId, restored.InstallationId);
            Assert.Equal(fixture.OperationId, restored.SetupOperationId);
            Assert.Equal("فروشگاه نمونه", restored.ShopDisplayName);
            Assert.Equal(1405, restored.JalaliFiscalYear);
            Assert.Equal(saved.PayloadFingerprint, restored.PayloadFingerprint);

            using var persisted = JsonDocument.Parse(await File.ReadAllBytesAsync(fixture.Path));
            var inputs = persisted.RootElement.GetProperty("FirstRunInputs");
            Assert.Equal(1, inputs.GetProperty("ContractVersion").GetInt32());
            Assert.Equal("فروشگاه نمونه", inputs.GetProperty("ShopDisplayName").GetString());
            Assert.Equal(1405, inputs.GetProperty("JalaliFiscalYear").GetInt32());
        }
        finally
        {
            Directory.Delete(fixture.Directory, recursive: true);
        }
    }

    [Fact]
    public async Task First_run_inputs_are_idempotent_but_immutable_after_owner_attempt_begins()
    {
        var fixture = NewFixture();
        try
        {
            await File.WriteAllBytesAsync(fixture.Path, CreateV1State(fixture.InstallationId, fixture.OperationId));
            var store = new O46FileInitialSetupLifecycleStore(fixture.Path, fixture.InstallationId);
            var saved = await store.SaveAsync("فروشگاه نمونه", 1405, CancellationToken.None);

            var initial = (await store.LoadAsync(
                fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;
            Assert.True(await store.TryBeginAttemptAsync(
                initial,
                Guid.CreateVersion7(),
                InitialSetupStage.OwnerBound,
                SetupReceiptOwner.IdentityAccess,
                Fingerprint,
                Now,
                CancellationToken.None));

            var replay = await store.SaveAsync("فروشگاه نمونه", 1405, CancellationToken.None);
            Assert.Equal(saved.PayloadFingerprint, replay.PayloadFingerprint);
            await Assert.ThrowsAsync<InvalidOperationException>(async () =>
                await store.SaveAsync("نام فروشگاه دیگر", 1406, CancellationToken.None));
        }
        finally
        {
            Directory.Delete(fixture.Directory, recursive: true);
        }
    }

    [Fact]
    public async Task First_run_inputs_remain_immutable_after_owner_receipt_is_committed()
    {
        var fixture = NewFixture();
        var accountId = Guid.CreateVersion7();
        try
        {
            await File.WriteAllBytesAsync(
                fixture.Path,
                CreateV1State(fixture.InstallationId, fixture.OperationId));
            var store = new O46FileInitialSetupLifecycleStore(
                fixture.Path, fixture.InstallationId);
            var saved = await store.SaveAsync(
                "فروشگاه نمونه", 1405, CancellationToken.None);

            var initial = (await store.LoadAsync(
                fixture.InstallationId,
                fixture.OperationId,
                CancellationToken.None))!;
            Assert.True(await store.TryBeginAttemptAsync(
                initial,
                Guid.CreateVersion7(),
                InitialSetupStage.OwnerBound,
                SetupReceiptOwner.IdentityAccess,
                Fingerprint,
                Now,
                CancellationToken.None));

            var ownerWriter = new O46FileOwnerBootstrapSetupReceiptWriter(
                fixture.Path, fixture.InstallationId);
            await ownerWriter.RecordOwnerBoundAsync(
                accountId,
                fixture.OperationId,
                Fingerprint,
                CancellationToken.None);

            var exactReplay = await store.SaveAsync(
                "فروشگاه نمونه", 1405, CancellationToken.None);
            Assert.Equal(saved.PayloadFingerprint, exactReplay.PayloadFingerprint);

            await Assert.ThrowsAsync<InvalidOperationException>(async () =>
                await store.SaveAsync(
                    "نام فروشگاه تغییر یافته", 1406, CancellationToken.None));

            var restored = await store.ReadAsync(CancellationToken.None);
            Assert.NotNull(restored);
            Assert.Equal(saved.PayloadFingerprint, restored.PayloadFingerprint);
            Assert.Equal("فروشگاه نمونه", restored.ShopDisplayName);
            Assert.Equal(1405, restored.JalaliFiscalYear);
        }
        finally
        {
            Directory.Delete(fixture.Directory, recursive: true);
        }
    }

    [Fact]
    public async Task V1_owner_receipt_migration_preserves_account_receipt_and_timestamp()
    {
        var fixture = NewFixture();
        var accountId = Guid.CreateVersion7();
        var ownerReceipt = new JsonObject
        {
            ["Status"] = "Committed",
            ["InstallationId"] = fixture.InstallationId.ToString("D"),
            ["SetupOperationId"] = fixture.OperationId.ToString("D"),
            ["ReceiptId"] = fixture.OperationId.ToString("D"),
            ["AccountId"] = accountId.ToString("D"),
            ["CreatedAtUtc"] = Now.ToString("O")
        };
        var receipts = new JsonObject { ["OwnerBound"] = ownerReceipt };

        try
        {
            await File.WriteAllBytesAsync(fixture.Path, CreateV1State(
                fixture.InstallationId, fixture.OperationId, "OwnerBound", receipts));
            var store = new O46FileInitialSetupLifecycleStore(fixture.Path, fixture.InstallationId);

            var lifecycle = await store.LoadAsync(fixture.InstallationId, fixture.OperationId, CancellationToken.None);

            Assert.NotNull(lifecycle);
            Assert.Equal(InitialSetupStage.OwnerBound, lifecycle.Stage);
            Assert.Equal(2, lifecycle.Version);
            var receipt = Assert.Single(lifecycle.Receipts);
            Assert.Equal(accountId, receipt.ResourceReferences.AccountId);
            Assert.Equal(fixture.OperationId, receipt.ModuleReceiptId);
            Assert.Equal(Now, receipt.CommittedAtUtc);

            using var persisted = JsonDocument.Parse(await File.ReadAllBytesAsync(fixture.Path));
            var owner = persisted.RootElement.GetProperty("Receipts").GetProperty("OwnerBound");
            Assert.Equal("IdentityAccess", owner.GetProperty("Owner").GetString());
            Assert.Equal(64, owner.GetProperty("PayloadFingerprint").GetString()!.Length);
            Assert.Equal(accountId.ToString("D"), owner.GetProperty("ResourceReferences").GetProperty("AccountId").GetString());
        }
        finally
        {
            Directory.Delete(fixture.Directory, recursive: true);
        }
    }

    [Fact]
    public async Task Pending_attempt_is_durable_and_stale_version_writer_is_rejected()
    {
        var fixture = NewFixture();
        try
        {
            await File.WriteAllBytesAsync(fixture.Path, CreateV1State(fixture.InstallationId, fixture.OperationId));
            var store = new O46FileInitialSetupLifecycleStore(fixture.Path, fixture.InstallationId);
            var initial = (await store.LoadAsync(fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;
            var attemptId = Guid.CreateVersion7();

            Assert.True(await store.TryBeginAttemptAsync(
                initial, attemptId, InitialSetupStage.OwnerBound,
                SetupReceiptOwner.IdentityAccess, Fingerprint, Now, CancellationToken.None));
            Assert.False(await store.TryBeginAttemptAsync(
                initial, Guid.CreateVersion7(), InitialSetupStage.OwnerBound,
                SetupReceiptOwner.IdentityAccess, Fingerprint, Now, CancellationToken.None));

            var reloaded = (await store.LoadAsync(fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;
            Assert.Equal(1, reloaded.Version);
            Assert.Equal(attemptId, reloaded.PendingAttempt!.AttemptId);
            Assert.Equal(Fingerprint, reloaded.PendingAttempt.PayloadFingerprint);
            Assert.Equal(SetupAttemptStatus.InProgress, reloaded.PendingAttempt.Status);
            var persistedBytes = await File.ReadAllBytesAsync(fixture.Path);
            try
            {
                Assert.Equal(fixture.OperationId,
                    O46CentralSetupStateDocument.ReadSetupOperationId(persistedBytes, fixture.InstallationId));
            }
            finally
            {
                System.Security.Cryptography.CryptographicOperations.ZeroMemory(persistedBytes);
            }
        }
        finally
        {
            Directory.Delete(fixture.Directory, recursive: true);
        }
    }

    [Fact]
    public async Task O46_owner_receipt_and_platform_lifecycle_reconcile_through_one_shared_writer_gate()
    {
        var fixture = NewFixture();
        var accountId = Guid.CreateVersion7();
        try
        {
            await File.WriteAllBytesAsync(fixture.Path, CreateV1State(fixture.InstallationId, fixture.OperationId));
            var store = new O46FileInitialSetupLifecycleStore(fixture.Path, fixture.InstallationId);
            var initial = (await store.LoadAsync(fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;
            var attemptId = Guid.CreateVersion7();

            Assert.True(await store.TryBeginAttemptAsync(
                initial, attemptId, InitialSetupStage.OwnerBound,
                SetupReceiptOwner.IdentityAccess, Fingerprint, Now, CancellationToken.None));

            var ownerWriter = new O46FileOwnerBootstrapSetupReceiptWriter(fixture.Path, fixture.InstallationId);
            var beforeOwnerProjection = await File.ReadAllBytesAsync(fixture.Path);
            try
            {
                await ownerWriter.RecordOwnerBoundAsync(accountId, fixture.OperationId, Fingerprint, CancellationToken.None);
                // Simulate process death after the committed in-place write but
                // before cleanup of the one shared .owner-write-backup.
                await File.WriteAllBytesAsync(fixture.Path + ".owner-write-backup", beforeOwnerProjection);
            }
            finally
            {
                System.Security.Cryptography.CryptographicOperations.ZeroMemory(beforeOwnerProjection);
            }
            var ownerBytes = await File.ReadAllBytesAsync(fixture.Path);
            try
            {
                Assert.Equal(fixture.OperationId,
                    O46CentralSetupStateDocument.ReadSetupOperationId(ownerBytes, fixture.InstallationId));
            }
            finally
            {
                System.Security.Cryptography.CryptographicOperations.ZeroMemory(ownerBytes);
            }

            var projected = (await store.LoadAsync(fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;
            Assert.False(File.Exists(fixture.Path + ".owner-write-backup"));
            Assert.Equal(InitialSetupStage.OwnerBound, projected.Stage);
            Assert.Equal(1, projected.Version);
            Assert.Equal(attemptId, projected.PendingAttempt!.AttemptId);
            var ownerReceipt = Assert.Single(projected.Receipts);
            Assert.Equal(Fingerprint, ownerReceipt.PayloadFingerprint);
            Assert.Equal(accountId, ownerReceipt.ResourceReferences.AccountId);

            Assert.True(await store.TryAppendAsync(projected, ownerReceipt, CancellationToken.None));
            var reconciled = (await store.LoadAsync(fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;
            Assert.Equal(InitialSetupStage.OwnerBound, reconciled.Stage);
            Assert.Equal(2, reconciled.Version);
            Assert.Null(reconciled.PendingAttempt);
            Assert.Single(reconciled.Receipts);
        }
        finally
        {
            Directory.Delete(fixture.Directory, recursive: true);
        }
    }

    [Fact]
    public async Task Outcome_unknown_and_recovery_code_survive_process_recreation()
    {
        var fixture = NewFixture();
        try
        {
            await File.WriteAllBytesAsync(fixture.Path, CreateV1State(fixture.InstallationId, fixture.OperationId));
            var store = new O46FileInitialSetupLifecycleStore(fixture.Path, fixture.InstallationId);
            var state = (await store.LoadAsync(fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;
            var attemptId = Guid.CreateVersion7();

            Assert.True(await store.TryBeginAttemptAsync(
                state, attemptId, InitialSetupStage.OwnerBound,
                SetupReceiptOwner.IdentityAccess, Fingerprint, Now, CancellationToken.None));
            state = (await store.LoadAsync(fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;
            Assert.True(await store.TryMarkAttemptOutcomeUnknownAsync(state, attemptId, CancellationToken.None));
            state = (await store.LoadAsync(fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;
            Assert.Equal(SetupAttemptStatus.OutcomeUnknown, state.PendingAttempt!.Status);
            Assert.True(await store.TryRequireRecoveryAsync(state, "owner-claim-outcome-unknown", CancellationToken.None));

            state = (await store.LoadAsync(fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;
            Assert.Equal(InitialSetupStage.RecoveryRequired, state.Stage);
            Assert.Equal(SetupAttemptStatus.OutcomeUnknown, state.PendingAttempt!.Status);
            var recovery = (await store.LoadAsync(fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;
            Assert.Equal(InitialSetupStage.RecoveryRequired, recovery.Stage);
            Assert.Equal("owner-claim-outcome-unknown", recovery.RecoveryCode);
            Assert.Equal(attemptId, recovery.PendingAttempt!.AttemptId);
            Assert.Equal(SetupAttemptStatus.OutcomeUnknown, recovery.PendingAttempt.Status);
        }
        finally
        {
            Directory.Delete(fixture.Directory, recursive: true);
        }
    }

    [Fact]
    public async Task Load_after_process_restart_marks_old_inprogress_attempt_outcome_unknown_once()
    {
        var fixture = NewFixture();
        try
        {
            await File.WriteAllBytesAsync(fixture.Path, CreateV1State(fixture.InstallationId, fixture.OperationId));
            var store = new O46FileInitialSetupLifecycleStore(fixture.Path, fixture.InstallationId);
            var initial = (await store.LoadAsync(
                fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;
            var attemptId = Guid.CreateVersion7();

            Assert.True(await store.TryBeginAttemptAsync(
                initial, attemptId, InitialSetupStage.OwnerBound,
                SetupReceiptOwner.IdentityAccess, Fingerprint, Now, CancellationToken.None));
            var pending = (await store.LoadAsync(
                fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;
            var originalProcessId = pending.PendingAttempt!.ProcessInstanceId;
            Assert.Equal(InitialSetupLifecycle.RunningProcessInstanceId, originalProcessId);
            var originalVersion = pending.Version;

            // Simulate a durable snapshot written by a different process incarnation.
            var json = JsonNode.Parse(await File.ReadAllTextAsync(fixture.Path))!.AsObject();
            var pendingNode = json["PendingAttempt"]!.AsObject();
            var restartedProcessId = Guid.CreateVersion7();
            Assert.NotEqual(originalProcessId, restartedProcessId);
            pendingNode["ProcessInstanceId"] = restartedProcessId.ToString("D");
            await File.WriteAllTextAsync(fixture.Path, json.ToJsonString());

            var restartedStore = new O46FileInitialSetupLifecycleStore(fixture.Path, fixture.InstallationId);
            var recovered = (await restartedStore.LoadAsync(
                fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;

            Assert.Equal(InitialSetupStage.RecoveryRequired, recovered.Stage);
            Assert.Equal("process-incarnation-changed", recovered.RecoveryCode);
            Assert.Equal(originalVersion + 1, recovered.Version);
            Assert.Equal(attemptId, recovered.PendingAttempt!.AttemptId);
            Assert.Equal(restartedProcessId, recovered.PendingAttempt.ProcessInstanceId);
            Assert.Equal(Fingerprint, recovered.PendingAttempt.PayloadFingerprint);
            Assert.Equal(SetupAttemptStatus.OutcomeUnknown, recovered.PendingAttempt.Status);

            // Repeated reads in the same process do not keep advancing the revision.
            var secondRead = (await restartedStore.LoadAsync(
                fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;
            Assert.Equal(recovered.Version, secondRead.Version);
            Assert.Equal(SetupAttemptStatus.OutcomeUnknown, secondRead.PendingAttempt!.Status);
        }
        finally
        {
            Directory.Delete(fixture.Directory, recursive: true);
        }
    }

    [Fact]
    public async Task O46_owner_receipt_projection_preserves_recovery_until_platform_reconciles_exact_attempt()
    {
        var fixture = NewFixture();
        try
        {
            await File.WriteAllBytesAsync(fixture.Path, CreateV1State(fixture.InstallationId, fixture.OperationId));
            var store = new O46FileInitialSetupLifecycleStore(fixture.Path, fixture.InstallationId);
            var state = (await store.LoadAsync(fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;
            var attemptId = Guid.CreateVersion7();

            Assert.True(await store.TryBeginAttemptAsync(
                state, attemptId, InitialSetupStage.OwnerBound,
                SetupReceiptOwner.IdentityAccess, Fingerprint, Now, CancellationToken.None));
            state = (await store.LoadAsync(fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;
            Assert.True(await store.TryMarkAttemptOutcomeUnknownAsync(state, attemptId, CancellationToken.None));
            state = (await store.LoadAsync(fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;
            Assert.True(await store.TryRequireRecoveryAsync(
                state, "owner-claim-outcome-unknown", CancellationToken.None));

            var recovery = (await store.LoadAsync(fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;
            var accountId = Guid.CreateVersion7();
            var ownerWriter = new O46FileOwnerBootstrapSetupReceiptWriter(fixture.Path, fixture.InstallationId);
            Assert.False(await ownerWriter.IsOwnerBoundReceiptCommittedAsync(
                accountId, fixture.OperationId, CancellationToken.None));
            await ownerWriter.RecordOwnerBoundAsync(accountId, fixture.OperationId, Fingerprint, CancellationToken.None);

            Assert.True(await ownerWriter.IsOwnerBoundReceiptCommittedAsync(
                accountId, fixture.OperationId, CancellationToken.None));

            var projected = (await store.LoadAsync(fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;
            Assert.Equal(InitialSetupStage.RecoveryRequired, projected.Stage);
            Assert.Equal("owner-claim-outcome-unknown", projected.RecoveryCode);
            Assert.Equal(attemptId, projected.PendingAttempt!.AttemptId);
            Assert.Equal(SetupAttemptStatus.OutcomeUnknown, projected.PendingAttempt.Status);
            var ownerReceipt = Assert.Single(projected.Receipts);
            Assert.Equal(accountId, ownerReceipt.ResourceReferences.AccountId);
            Assert.Null(ownerReceipt.ResourceReferences.OwnerAccountId);

            Assert.True(await store.TryResolveRecoveryAsync(
                projected, new[] { ownerReceipt }, CancellationToken.None));

            var resolved = (await store.LoadAsync(fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;
            Assert.Equal(InitialSetupStage.OwnerBound, resolved.Stage);
            Assert.Null(resolved.RecoveryCode);
            Assert.Null(resolved.PendingAttempt);
            Assert.Single(resolved.Receipts);
        }
        finally
        {
            Directory.Delete(fixture.Directory, recursive: true);
        }
    }

    [Fact]
    public async Task Recovery_reconciliation_with_multiple_module_receipts_survives_reload_at_single_new_revision()
    {
        var fixture = NewFixture();
        try
        {
            await File.WriteAllBytesAsync(fixture.Path, CreateV1State(fixture.InstallationId, fixture.OperationId));
            var store = new O46FileInitialSetupLifecycleStore(fixture.Path, fixture.InstallationId);
            var initial = (await store.LoadAsync(fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;
            Assert.True(await store.TryRequireRecoveryAsync(
                initial, "reconcile-existing-module-receipts", CancellationToken.None));

            var recovery = (await store.LoadAsync(fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;
            var accountId = Guid.CreateVersion7();
            var organizationId = Guid.CreateVersion7();
            var ownerReceipt = new SetupStepReceipt(
                fixture.InstallationId, fixture.OperationId,
                InitialSetupStage.OwnerBound, SetupReceiptOwner.IdentityAccess,
                fixture.OperationId, Fingerprint, Now,
                new SetupResourceReferences(AccountId: accountId));
            var organizationReceipt = new SetupStepReceipt(
                fixture.InstallationId, fixture.OperationId,
                InitialSetupStage.OrganizationCreated, SetupReceiptOwner.Organization,
                Guid.CreateVersion7(), Fingerprint, Now.AddMinutes(1),
                new SetupResourceReferences(
                    AccountId: accountId,
                    OrganizationId: organizationId,
                    OrganizationUnitId: Guid.CreateVersion7(),
                    BranchId: Guid.CreateVersion7(),
                    WarehouseId: Guid.CreateVersion7(),
                    OwnerAccountId: accountId,
                    AccountBranchAssignmentId: Guid.CreateVersion7(),
                    AccountWarehouseAssignmentId: Guid.CreateVersion7()));

            Assert.True(await store.TryResolveRecoveryAsync(
                recovery, new[] { ownerReceipt, organizationReceipt }, CancellationToken.None));

            var resolved = (await store.LoadAsync(fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;
            Assert.Equal(InitialSetupStage.OrganizationCreated, resolved.Stage);
            Assert.Equal(2, resolved.Version);
            Assert.Equal(2, resolved.Receipts.Count);
            var persistedOwner = Assert.Single(resolved.Receipts, x => x.Stage == InitialSetupStage.OwnerBound);
            var persistedOrganization = Assert.Single(resolved.Receipts, x => x.Stage == InitialSetupStage.OrganizationCreated);
            Assert.Equal(accountId, persistedOwner.ResourceReferences.AccountId);
            Assert.Null(persistedOwner.ResourceReferences.OwnerAccountId);
            Assert.Equal(accountId, persistedOrganization.ResourceReferences.OwnerAccountId);
            Assert.Null(resolved.PendingAttempt);
        }
        finally
        {
            Directory.Delete(fixture.Directory, recursive: true);
        }
    }

    [Fact]
    public async Task Owner_pipe_gate_tracks_notstarted_inprogress_unknown_and_committed_owner_states()
    {
        var fixture = NewFixture();
        try
        {
            await File.WriteAllBytesAsync(fixture.Path, CreateV1State(fixture.InstallationId, fixture.OperationId));
            var store = new O46FileInitialSetupLifecycleStore(fixture.Path, fixture.InstallationId);
            var ownerWriter = new O46FileOwnerBootstrapSetupReceiptWriter(
                fixture.Path, fixture.InstallationId, fixture.OperationId);

            Assert.Equal(
                O46OwnerBootstrapSetupGateStatus.OwnerBootstrapAllowed,
                await ownerWriter.GetSetupGateStatusAsync());

            var state = (await store.LoadAsync(fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;
            var attemptId = Guid.CreateVersion7();
            Assert.True(await store.TryBeginAttemptAsync(
                state, attemptId, InitialSetupStage.OwnerBound,
                SetupReceiptOwner.IdentityAccess, Fingerprint, Now, CancellationToken.None));
            Assert.Equal(
                O46OwnerBootstrapSetupGateStatus.OwnerBootstrapAllowed,
                await ownerWriter.GetSetupGateStatusAsync());

            state = (await store.LoadAsync(fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;
            Assert.True(await store.TryMarkAttemptOutcomeUnknownAsync(
                state, attemptId, CancellationToken.None));
            Assert.Equal(
                O46OwnerBootstrapSetupGateStatus.RecoveryRequired,
                await ownerWriter.GetSetupGateStatusAsync());

            state = (await store.LoadAsync(fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;
            Assert.True(await store.TryRequireRecoveryAsync(
                state, "owner-claim-outcome-unknown", CancellationToken.None));
            var accountId = Guid.CreateVersion7();
            await ownerWriter.RecordOwnerBoundAsync(accountId, fixture.OperationId, Fingerprint, CancellationToken.None);

            var projectedBytes = await File.ReadAllBytesAsync(fixture.Path);
            try
            {
                // O-46 may replay COMMITTED_MATCH after a service/process restart.
                // The exact existing Owner receipt must be an idempotent no-op,
                // while the Platform RecoveryRequired marker remains unchanged.
                await ownerWriter.RecordOwnerBoundAsync(
                    accountId, fixture.OperationId, Fingerprint, CancellationToken.None);
                Assert.Equal(projectedBytes, await File.ReadAllBytesAsync(fixture.Path));
            }
            finally
            {
                System.Security.Cryptography.CryptographicOperations.ZeroMemory(projectedBytes);
            }

            Assert.Equal(
                O46OwnerBootstrapSetupGateStatus.RecoveryRequired,
                await ownerWriter.GetSetupGateStatusAsync());

            var projected = (await store.LoadAsync(fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;
            var ownerReceipt = Assert.Single(projected.Receipts);
            Assert.True(await store.TryResolveRecoveryAsync(
                projected, new[] { ownerReceipt }, CancellationToken.None));

            Assert.Equal(
                O46OwnerBootstrapSetupGateStatus.OwnerAlreadyBound,
                await ownerWriter.GetSetupGateStatusAsync());
        }
        finally
        {
            Directory.Delete(fixture.Directory, recursive: true);
        }
    }

    [Fact]
    public async Task Concurrent_expected_version_writers_allow_only_one_pending_attempt()
    {
        var fixture = NewFixture();
        try
        {
            await File.WriteAllBytesAsync(fixture.Path, CreateV1State(fixture.InstallationId, fixture.OperationId));
            var store = new O46FileInitialSetupLifecycleStore(fixture.Path, fixture.InstallationId);
            var initial = (await store.LoadAsync(fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;

            var results = await Task.WhenAll(
                store.TryBeginAttemptAsync(initial, Guid.CreateVersion7(), InitialSetupStage.OwnerBound,
                    SetupReceiptOwner.IdentityAccess, Fingerprint, Now, CancellationToken.None).AsTask(),
                store.TryBeginAttemptAsync(initial, Guid.CreateVersion7(), InitialSetupStage.OwnerBound,
                    SetupReceiptOwner.IdentityAccess, Fingerprint, Now, CancellationToken.None).AsTask());

            Assert.Single(results, x => x);
            Assert.Single(results, x => !x);
            var persisted = (await store.LoadAsync(fixture.InstallationId, fixture.OperationId, CancellationToken.None))!;
            Assert.Equal(1, persisted.Version);
            Assert.NotNull(persisted.PendingAttempt);
        }
        finally
        {
            Directory.Delete(fixture.Directory, recursive: true);
        }
    }

    [Fact]
    public async Task Interrupted_lifecycle_write_restores_exact_backup_then_upgrades()
    {
        var fixture = NewFixture();
        try
        {
            var original = CreateV1State(fixture.InstallationId, fixture.OperationId);
            await File.WriteAllBytesAsync(fixture.Path, Encoding.UTF8.GetBytes("{"));
            await File.WriteAllBytesAsync(fixture.Path + ".owner-write-backup", original);
            var store = new O46FileInitialSetupLifecycleStore(fixture.Path, fixture.InstallationId);

            var lifecycle = await store.LoadAsync(fixture.InstallationId, fixture.OperationId, CancellationToken.None);

            Assert.NotNull(lifecycle);
            Assert.Equal(InitialSetupStage.NotStarted, lifecycle.Stage);
            Assert.False(File.Exists(fixture.Path + ".owner-write-backup"));
            using var persisted = JsonDocument.Parse(await File.ReadAllBytesAsync(fixture.Path));
            Assert.Equal(2, persisted.RootElement.GetProperty("SchemaVersion").GetInt32());
        }
        finally
        {
            Directory.Delete(fixture.Directory, recursive: true);
        }
    }

    [Fact]
    public async Task Unsupported_legacy_status_fails_closed_without_rewriting_original_bytes()
    {
        var fixture = NewFixture();
        try
        {
            var invalid = CreateV1State(fixture.InstallationId, fixture.OperationId, "InitialFiscalPeriodCreated");
            await File.WriteAllBytesAsync(fixture.Path, invalid);
            var store = new O46FileInitialSetupLifecycleStore(fixture.Path, fixture.InstallationId);

            await Assert.ThrowsAsync<InvalidDataException>(async () =>
                await store.LoadAsync(fixture.InstallationId, fixture.OperationId, CancellationToken.None));

            Assert.Equal(invalid, await File.ReadAllBytesAsync(fixture.Path));
        }
        finally
        {
            Directory.Delete(fixture.Directory, recursive: true);
        }
    }
}
