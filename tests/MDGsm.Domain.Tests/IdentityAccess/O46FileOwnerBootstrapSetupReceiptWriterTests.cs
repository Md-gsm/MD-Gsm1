using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Nodes;
using MDGsm.Api;
using MDGsm.Application.Setup;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

public sealed class O46FileOwnerBootstrapSetupReceiptWriterTests
{
    private static readonly Guid InstallationId =
        Guid.Parse("018f0000-0000-7000-8000-000000000046");
    private static readonly Guid SetupOperationId =
        Guid.Parse("018f0000-0000-7000-8000-000000000047");
    private static readonly Guid AccountId =
        Guid.Parse("018f0000-0000-7000-8000-000000000048");
    private static readonly Guid ReceiptId = SetupOperationId;

    [Fact]
    public async Task Owner_bound_receipt_advances_only_not_started_state_and_binds_both_ids()
    {
        using var fixture = new SetupStateFixture("NotStarted");
        var writer = new O46FileOwnerBootstrapSetupReceiptWriter(fixture.Path, InstallationId);

        await writer.RecordOwnerBoundAsync(AccountId, ReceiptId);

        using var document = JsonDocument.Parse(await File.ReadAllTextAsync(fixture.Path));
        var root = document.RootElement;
        Assert.Equal("OwnerBound", root.GetProperty("Status").GetString());
        var receipt = root.GetProperty("Receipts").GetProperty("OwnerBound");
        Assert.Equal("Committed", receipt.GetProperty("Status").GetString());
        Assert.Equal(InstallationId, receipt.GetProperty("InstallationId").GetGuid());
        Assert.Equal(SetupOperationId, receipt.GetProperty("SetupOperationId").GetGuid());
        Assert.Equal(AccountId, receipt.GetProperty("AccountId").GetGuid());
        Assert.Equal(ReceiptId, receipt.GetProperty("ReceiptId").GetGuid());
    }

    [Fact]
    public async Task Owner_receipt_projection_requires_the_exact_pending_identityaccess_claim_fingerprint()
    {
        using var fixture = new SetupStateFixture("NotStarted");
        var lifecycleStore = new O46FileInitialSetupLifecycleStore(fixture.Path, InstallationId);
        var initial = (await lifecycleStore.LoadAsync(
            InstallationId, SetupOperationId, CancellationToken.None))!;
        const string claimFingerprint =
            "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
        const string wrongFingerprint =
            "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
        var attemptId = Guid.CreateVersion7();

        Assert.True(await lifecycleStore.TryBeginAttemptAsync(
            initial,
            attemptId,
            InitialSetupStage.OwnerBound,
            SetupReceiptOwner.IdentityAccess,
            claimFingerprint,
            DateTimeOffset.UtcNow,
            CancellationToken.None));

        var writer = new O46FileOwnerBootstrapSetupReceiptWriter(
            fixture.Path, InstallationId, SetupOperationId);
        var pendingBytes = await File.ReadAllBytesAsync(fixture.Path);

        await Assert.ThrowsAsync<InvalidDataException>(() =>
            writer.RecordOwnerBoundAsync(AccountId, ReceiptId, wrongFingerprint));

        Assert.Equal(pendingBytes, await File.ReadAllBytesAsync(fixture.Path));

        await writer.RecordOwnerBoundAsync(AccountId, ReceiptId, claimFingerprint);
        using var document = JsonDocument.Parse(await File.ReadAllTextAsync(fixture.Path));
        var root = document.RootElement;
        Assert.Equal("OwnerBound", root.GetProperty("Status").GetString());
        var receipt = root.GetProperty("Receipts").GetProperty("OwnerBound");
        Assert.Equal(claimFingerprint, receipt.GetProperty("PayloadFingerprint").GetString());
        Assert.Equal(attemptId, root.GetProperty("PendingAttempt").GetProperty("AttemptId").GetGuid());

        var reloaded = (await lifecycleStore.LoadAsync(
            InstallationId, SetupOperationId, CancellationToken.None))!;
        Assert.Equal(InitialSetupStage.OwnerBound, reloaded.Stage);
        Assert.Equal(attemptId, reloaded.PendingAttempt!.AttemptId);
        Assert.Equal(claimFingerprint, reloaded.PendingAttempt.PayloadFingerprint);
        Assert.Equal(SetupAttemptStatus.InProgress, reloaded.PendingAttempt.Status);
    }

    [Fact]
    public async Task Exact_owner_receipt_replay_is_idempotent_and_does_not_change_later_setup_status()
    {
        using var fixture = new SetupStateFixture("NotStarted");
        var writer = new O46FileOwnerBootstrapSetupReceiptWriter(fixture.Path, InstallationId);
        await writer.RecordOwnerBoundAsync(AccountId, ReceiptId);

        var ownerBoundBytes = await File.ReadAllBytesAsync(fixture.Path);
        await writer.RecordOwnerBoundAsync(AccountId, ReceiptId);
        Assert.Equal(ownerBoundBytes, await File.ReadAllBytesAsync(fixture.Path));

        var laterState = JsonNode.Parse(await File.ReadAllTextAsync(fixture.Path))!.AsObject();
        laterState["Status"] = "OrganizationCreated";
        await File.WriteAllTextAsync(fixture.Path, laterState.ToJsonString());
        var organizationCreatedBytes = await File.ReadAllBytesAsync(fixture.Path);

        await writer.RecordOwnerBoundAsync(AccountId, ReceiptId);

        Assert.Equal(organizationCreatedBytes, await File.ReadAllBytesAsync(fixture.Path));
    }

    [Fact]
    public async Task Read_only_owner_receipt_check_matches_exact_ids_without_mutating_setup_state()
    {
        using var fixture = new SetupStateFixture("NotStarted");
        var writer = new O46FileOwnerBootstrapSetupReceiptWriter(fixture.Path, InstallationId);
        var before = await File.ReadAllBytesAsync(fixture.Path);

        Assert.False(await writer.IsOwnerBoundReceiptCommittedAsync(AccountId, ReceiptId));
        Assert.Equal(before, await File.ReadAllBytesAsync(fixture.Path));

        await writer.RecordOwnerBoundAsync(AccountId, ReceiptId);
        var committed = await File.ReadAllBytesAsync(fixture.Path);

        Assert.True(await writer.IsOwnerBoundReceiptCommittedAsync(AccountId, ReceiptId));
        Assert.False(await writer.IsOwnerBoundReceiptCommittedAsync(
            Guid.Parse("018f0000-0000-7000-8000-000000000053"), ReceiptId));
        Assert.Equal(committed, await File.ReadAllBytesAsync(fixture.Path));
    }

    [Fact]
    public async Task Owner_receipt_write_preserves_the_existing_file_security_descriptor_on_windows()
    {
        if (!OperatingSystem.IsWindows())
            return;

        using var fixture = new SetupStateFixture("NotStarted");
        var writer = new O46FileOwnerBootstrapSetupReceiptWriter(fixture.Path, InstallationId);
        var sections = AccessControlSections.Access | AccessControlSections.Owner;
        var before = new FileInfo(fixture.Path).GetAccessControl(sections)
            .GetSecurityDescriptorSddlForm(sections);

        await writer.RecordOwnerBoundAsync(AccountId, ReceiptId);

        var after = new FileInfo(fixture.Path).GetAccessControl(sections)
            .GetSecurityDescriptorSddlForm(sections);
        Assert.Equal(before, after);
    }

    [Fact]
    public async Task Interrupted_in_place_write_is_classified_read_only_and_recovered_only_by_explicit_record()
    {
        using var fixture = new SetupStateFixture("NotStarted");
        var writer = new O46FileOwnerBootstrapSetupReceiptWriter(fixture.Path, InstallationId);
        var originalBytes = await File.ReadAllBytesAsync(fixture.Path);
        var backupPath = fixture.Path + ".owner-write-backup";
        try
        {
            await File.WriteAllBytesAsync(backupPath, originalBytes);
            var partialOwnerState = new JsonObject
            {
                ["SchemaVersion"] = 1,
                ["InstallationId"] = InstallationId.ToString("D"),
                ["SetupOperationId"] = SetupOperationId.ToString("D"),
                ["Status"] = "OwnerBound",
                ["Receipts"] = new JsonObject
                {
                    ["OwnerBound"] = new JsonObject { ["Status"] = "Committed" }
                }
            };
            await File.WriteAllTextAsync(fixture.Path, partialOwnerState.ToJsonString());
            var interruptedBytes = await File.ReadAllBytesAsync(fixture.Path);

            Assert.False(await writer.IsOwnerBoundReceiptCommittedAsync(AccountId, ReceiptId));
            Assert.Equal(interruptedBytes, await File.ReadAllBytesAsync(fixture.Path));

            await writer.RecordOwnerBoundAsync(AccountId, ReceiptId);

            using var document = JsonDocument.Parse(await File.ReadAllTextAsync(fixture.Path));
            Assert.Equal("OwnerBound", document.RootElement.GetProperty("Status").GetString());
            Assert.False(File.Exists(backupPath));
            Assert.True(await writer.IsOwnerBoundReceiptCommittedAsync(AccountId, ReceiptId));
        }
        finally
        {
            CryptographicOperations.ZeroMemory(originalBytes);
        }
    }

    [Fact]
    public async Task Receipt_id_must_equal_the_installer_setup_operation_id()
    {
        using var fixture = new SetupStateFixture("NotStarted");
        var writer = new O46FileOwnerBootstrapSetupReceiptWriter(fixture.Path, InstallationId);
        var before = await File.ReadAllBytesAsync(fixture.Path);

        await Assert.ThrowsAsync<InvalidDataException>(() =>
            writer.RecordOwnerBoundAsync(AccountId, Guid.Parse("018f0000-0000-7000-8000-000000000052")));

        Assert.Equal(before, await File.ReadAllBytesAsync(fixture.Path));
    }

    [Fact]
    public async Task Conflicting_receipt_or_installation_identity_is_rejected_without_rewriting_state()
    {
        using var fixture = new SetupStateFixture("NotStarted");
        var writer = new O46FileOwnerBootstrapSetupReceiptWriter(fixture.Path, InstallationId);
        await writer.RecordOwnerBoundAsync(AccountId, ReceiptId);
        var before = await File.ReadAllBytesAsync(fixture.Path);

        await Assert.ThrowsAsync<InvalidDataException>(() =>
            writer.RecordOwnerBoundAsync(AccountId, Guid.Parse("018f0000-0000-7000-8000-000000000050")));
        Assert.Equal(before, await File.ReadAllBytesAsync(fixture.Path));

        var wrongInstallationWriter = new O46FileOwnerBootstrapSetupReceiptWriter(
            fixture.Path,
            Guid.Parse("018f0000-0000-7000-8000-000000000051"));
        await Assert.ThrowsAsync<InvalidDataException>(() =>
            wrongInstallationWriter.RecordOwnerBoundAsync(AccountId, ReceiptId));
        Assert.Equal(before, await File.ReadAllBytesAsync(fixture.Path));
    }

    [Fact]
    public async Task Recovery_required_or_partially_populated_state_is_never_promoted_to_owner_bound()
    {
        using var recoveryFixture = new SetupStateFixture("RecoveryRequired");
        var recoveryWriter = new O46FileOwnerBootstrapSetupReceiptWriter(recoveryFixture.Path, InstallationId);
        await Assert.ThrowsAsync<InvalidDataException>(() =>
            recoveryWriter.RecordOwnerBoundAsync(AccountId, ReceiptId));

        using var partialFixture = new SetupStateFixture("NotStarted", includeUnexpectedReceipt: true);
        var partialWriter = new O46FileOwnerBootstrapSetupReceiptWriter(partialFixture.Path, InstallationId);
        await Assert.ThrowsAsync<InvalidDataException>(() =>
            partialWriter.RecordOwnerBoundAsync(AccountId, ReceiptId));
    }

    [Fact]
    public async Task Missing_or_invalid_setup_file_fails_closed()
    {
        using var fixture = new SetupStateFixture("NotStarted", createFile: false);
        var writer = new O46FileOwnerBootstrapSetupReceiptWriter(fixture.Path, InstallationId);
        await Assert.ThrowsAsync<FileNotFoundException>(() =>
            writer.RecordOwnerBoundAsync(AccountId, ReceiptId));

        using var invalidFixture = new SetupStateFixture("NotStarted");
        await File.WriteAllTextAsync(invalidFixture.Path, "{\"SchemaVersion\":1,\"InstallationId\":\"bad\"}");
        var invalidWriter = new O46FileOwnerBootstrapSetupReceiptWriter(invalidFixture.Path, InstallationId);
        await Assert.ThrowsAsync<InvalidDataException>(() =>
            invalidWriter.RecordOwnerBoundAsync(AccountId, ReceiptId));
    }

    private sealed class SetupStateFixture : IDisposable
    {
        private readonly string _directory;

        public SetupStateFixture(
            string status,
            bool includeUnexpectedReceipt = false,
            bool createFile = true)
        {
            _directory = System.IO.Path.Combine(System.IO.Path.GetTempPath(), "mdgsm-o46-setup-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(_directory);
            Path = System.IO.Path.Combine(_directory, "setup-state.json");
            if (!createFile)
                return;

            var receipts = new Dictionary<string, object>();
            if (includeUnexpectedReceipt)
                receipts["OrganizationCreated"] = new { Status = "Committed" };
            var state = new
            {
                SchemaVersion = 1,
                InstallationId = InstallationId.ToString("D"),
                SetupOperationId = SetupOperationId.ToString("D"),
                Status = status,
                Receipts = receipts,
                RecoveryReason = (string?)null,
                CreatedAtUtc = DateTimeOffset.UtcNow.ToString("O"),
                UpdatedAtUtc = DateTimeOffset.UtcNow.ToString("O"),
                CompletedAtUtc = (string?)null
            };
            File.WriteAllText(Path, JsonSerializer.Serialize(state));
        }

        public string Path { get; }

        public void Dispose()
        {
            try { Directory.Delete(_directory, recursive: true); } catch { }
        }
    }
}
