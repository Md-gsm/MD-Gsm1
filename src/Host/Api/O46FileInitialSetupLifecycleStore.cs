using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using MDGsm.Application.Setup;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;

namespace MDGsm.Api;

/// <summary>
/// Durable Platform projection over the one installer-owned Central Setup file.
/// Module-owned receipts remain projections only: the coordinator must reconcile
/// them with the authoritative IdentityAccess, Organization and Accounting stores.
/// </summary>
public sealed class O46FileInitialSetupLifecycleStore : IInitialSetupLifecycleStore, IInitialSetupInputSnapshotStore
{
    private const int MaximumStateBytes = 64 * 1024;
    private const string LifecycleBackupSuffix = ".owner-write-backup";
    private const string OwnerBackupSuffix = ".owner-write-backup";
    private static readonly JsonDocumentOptions JsonOptions = new()
    {
        MaxDepth = 12,
        AllowTrailingCommas = false,
        CommentHandling = JsonCommentHandling.Disallow
    };

    private readonly string _setupStatePath;
    private readonly Guid _installationId;

    public O46FileInitialSetupLifecycleStore(string setupStatePath, Guid installationId)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(setupStatePath);
        if (installationId == Guid.Empty)
            throw new ArgumentException("Installer-bound InstallationId is required.", nameof(installationId));
        _setupStatePath = Path.GetFullPath(setupStatePath);
        _installationId = installationId;
    }

    public async ValueTask<InitialSetupInputSnapshot> SaveAsync(
        string shopDisplayName,
        int jalaliFiscalYear,
        CancellationToken cancellationToken)
    {
        await using var writeLease = await CentralSetupStateWriteLock.AcquireAsync(
            _setupStatePath, _installationId, cancellationToken).ConfigureAwait(false);
        var setupOperationId = await ReadOperationIdFromStateFileAsync(writeLease.Stream, cancellationToken).ConfigureAwait(false);
        await RecoverInterruptedLifecycleWriteAsync(setupOperationId, writeLease.Stream, cancellationToken).ConfigureAwait(false);
        if (File.Exists(_setupStatePath + OwnerBackupSuffix))
            throw new InvalidDataException("An interrupted O-46 Owner receipt write must be reconciled before first-run inputs can be changed.");

        var lifecycle = await LoadLockedAsync(setupOperationId, writeLease.Stream, cancellationToken).ConfigureAwait(false)
            ?? throw new FileNotFoundException("The installer-owned Central Setup lifecycle file is missing.", _setupStatePath);
        var originalBytes = await ReadStateBytesAsync(writeLease.Stream, cancellationToken).ConfigureAwait(false);
        try
        {
            var snapshot = InitialSetupInputSnapshot.Create(
                _installationId, setupOperationId, shopDisplayName, jalaliFiscalYear, DateTimeOffset.UtcNow);
            var existing = ReadInputSnapshot(originalBytes, setupOperationId);
            if (existing is not null && existing.Matches(snapshot))
                return existing;

            var hasOrganizationReceipt = lifecycle.Receipts.Any(receipt =>
                receipt.Stage is InitialSetupStage.OrganizationCreated or
                    InitialSetupStage.InitialFiscalPeriodCreated or InitialSetupStage.Completed);
            // The snapshot is frozen as soon as the Owner receipt is committed.
            // Exact replay was handled above; only the initial NotStarted state may
            // stage or replace non-secret inputs before IdentityAccess begins.
            var canReplace = lifecycle.Stage == InitialSetupStage.NotStarted &&
                lifecycle.PendingAttempt is null &&
                !hasOrganizationReceipt;
            if (!canReplace)
                throw new InvalidOperationException(
                    "First-run inputs are immutable after an Organization attempt, recovery transition or later module receipt has started.");

            await PersistInputSnapshotLockedAsync(
                writeLease.Stream, originalBytes, snapshot, cancellationToken).ConfigureAwait(false);
            return snapshot;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(originalBytes);
        }
    }

    public async ValueTask<InitialSetupInputSnapshot?> ReadAsync(CancellationToken cancellationToken)
    {
        await using var writeLease = await CentralSetupStateWriteLock.AcquireAsync(
            _setupStatePath, _installationId, cancellationToken).ConfigureAwait(false);
        var setupOperationId = await ReadOperationIdFromStateFileAsync(writeLease.Stream, cancellationToken).ConfigureAwait(false);
        await RecoverInterruptedLifecycleWriteAsync(setupOperationId, writeLease.Stream, cancellationToken).ConfigureAwait(false);
        if (File.Exists(_setupStatePath + OwnerBackupSuffix))
            throw new InvalidDataException("An interrupted O-46 Owner receipt write must be reconciled before first-run input reads.");

        _ = await LoadLockedAsync(setupOperationId, writeLease.Stream, cancellationToken).ConfigureAwait(false);
        var bytes = await ReadStateBytesAsync(writeLease.Stream, cancellationToken).ConfigureAwait(false);
        try
        {
            return ReadInputSnapshot(bytes, setupOperationId);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(bytes);
        }
    }

    private async ValueTask<Guid> ReadOperationIdFromStateFileAsync(
        FileStream stateStream,
        CancellationToken cancellationToken)
    {
        byte[]? current = null;
        Exception? currentFailure = null;
        try
        {
            current = await ReadStateBytesAsync(stateStream, cancellationToken).ConfigureAwait(false);
            return O46CentralSetupStateDocument.ReadSetupOperationIdForServiceStartup(current, _installationId);
        }
        catch (Exception exception) when (exception is IOException or InvalidDataException or JsonException or ArgumentException or FormatException)
        {
            currentFailure = exception;
        }
        finally
        {
            if (current is not null)
                CryptographicOperations.ZeroMemory(current);
        }

        // If a prior in-place write was interrupted, either writer's protected
        // backup carries the immutable operation ID needed for reconciliation.
        foreach (var backupPath in new[]
        {
            _setupStatePath + LifecycleBackupSuffix,
            _setupStatePath + OwnerBackupSuffix
        })
        {
            if (!File.Exists(backupPath))
                continue;
            var attributes = File.GetAttributes(backupPath);
            if ((attributes & (FileAttributes.Directory | FileAttributes.ReparsePoint)) != 0)
                throw new InvalidDataException("Central Setup recovery snapshot is not a regular file.");
            var backup = await File.ReadAllBytesAsync(backupPath, cancellationToken).ConfigureAwait(false);
            try
            {
                if (backup.Length is <= 0 or > MaximumStateBytes)
                    throw new InvalidDataException("Central Setup recovery snapshot exceeds its fixed size limit.");
                return O46CentralSetupStateDocument.ReadSetupOperationIdForServiceStartup(backup, _installationId);
            }
            catch (Exception exception) when (
                exception is IOException or InvalidDataException or JsonException or ArgumentException or FormatException)
            {
                currentFailure = exception;
            }
            finally
            {
                CryptographicOperations.ZeroMemory(backup);
            }
        }

        throw new InvalidDataException(
            "Central Setup state is unreadable and no valid protected recovery snapshot is available.",
            currentFailure);
    }

    public async ValueTask<InitialSetupLifecycle?> LoadAsync(
        Guid installationId,
        Guid setupOperationId,
        CancellationToken cancellationToken)
    {
        ValidateScope(installationId, setupOperationId);
        await using var writeLease = await CentralSetupStateWriteLock.AcquireAsync(
            _setupStatePath, _installationId, cancellationToken).ConfigureAwait(false);
        await RecoverInterruptedLifecycleWriteAsync(setupOperationId, writeLease.Stream, cancellationToken).ConfigureAwait(false);
        if (File.Exists(_setupStatePath + OwnerBackupSuffix))
            throw new InvalidDataException("An interrupted O-46 Owner receipt write must be reconciled before Platform lifecycle reads.");
        return await LoadLockedAsync(setupOperationId, writeLease.Stream, cancellationToken).ConfigureAwait(false);
    }

    public ValueTask<bool> TryBeginAttemptAsync(
        InitialSetupLifecycle expected,
        Guid attemptId,
        InitialSetupStage expectedStage,
        SetupReceiptOwner expectedOwner,
        string payloadFingerprint,
        DateTimeOffset startedAtUtc,
        CancellationToken cancellationToken) =>
        TryTransitionAsync(expected,
            current => current.BeginAttempt(
                current.Version, attemptId, expectedStage, expectedOwner,
                payloadFingerprint, startedAtUtc),
            cancellationToken);

    public ValueTask<bool> TryMarkAttemptOutcomeUnknownAsync(
        InitialSetupLifecycle expected,
        Guid attemptId,
        CancellationToken cancellationToken) =>
        TryTransitionAsync(expected,
            current => current.MarkAttemptOutcomeUnknown(current.Version, attemptId),
            cancellationToken);

    public ValueTask<bool> TryAppendAsync(
        InitialSetupLifecycle expected,
        SetupStepReceipt receipt,
        CancellationToken cancellationToken) =>
        TryTransitionAsync(expected, current => current.Apply(receipt), cancellationToken);

    public ValueTask<bool> TryRequireRecoveryAsync(
        InitialSetupLifecycle expected,
        string recoveryCode,
        CancellationToken cancellationToken) =>
        TryTransitionAsync(expected, current => current.RequireRecovery(recoveryCode), cancellationToken);

    public ValueTask<bool> TryResolveRecoveryAsync(
        InitialSetupLifecycle expected,
        IReadOnlyCollection<SetupStepReceipt> verifiedModuleReceipts,
        CancellationToken cancellationToken) =>
        TryTransitionAsync(expected,
            current => current.ResolveRecovery(verifiedModuleReceipts),
            cancellationToken);

    private async ValueTask<bool> TryTransitionAsync(
        InitialSetupLifecycle expected,
        Func<InitialSetupLifecycle, InitialSetupLifecycle> transition,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(expected);
        ArgumentNullException.ThrowIfNull(transition);
        ValidateScope(expected.InstallationId, expected.SetupOperationId);

        await using var writeLease = await CentralSetupStateWriteLock.AcquireAsync(
            _setupStatePath, _installationId, cancellationToken).ConfigureAwait(false);
        await RecoverInterruptedLifecycleWriteAsync(expected.SetupOperationId, writeLease.Stream, cancellationToken).ConfigureAwait(false);
        if (File.Exists(_setupStatePath + OwnerBackupSuffix))
            throw new InvalidDataException("An interrupted O-46 Owner receipt write must be reconciled before Platform lifecycle mutations.");

        var current = await LoadLockedAsync(expected.SetupOperationId, writeLease.Stream, cancellationToken).ConfigureAwait(false)
            ?? throw new FileNotFoundException("The installer-owned Central Setup lifecycle file is missing.", _setupStatePath);
        if (!expected.MatchesSnapshot(current))
            return false;

        var next = transition(current);
        if (next.MatchesSnapshot(current))
            return true;

        var originalBytes = await ReadStateBytesAsync(writeLease.Stream, cancellationToken).ConfigureAwait(false);
        try
        {
            await PersistLockedAsync(writeLease.Stream, originalBytes, next, cancellationToken).ConfigureAwait(false);
            return true;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(originalBytes);
        }
    }

    private async ValueTask<InitialSetupLifecycle?> LoadLockedAsync(
        Guid setupOperationId,
        FileStream stateStream,
        CancellationToken cancellationToken)
    {
        if (!File.Exists(_setupStatePath))
            return null;

        var bytes = await ReadStateBytesAsync(stateStream, cancellationToken).ConfigureAwait(false);
        try
        {
            using var document = JsonDocument.Parse(bytes, JsonOptions);
            EnsureUniqueProperties(document.RootElement);
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object)
                throw new InvalidDataException("Central Setup lifecycle root must be a JSON object.");

            var schemaVersion = ReadInt32(root, "SchemaVersion");
            var state = schemaVersion switch
            {
                1 => ReadVersionOne(root, setupOperationId),
                2 => ReadVersionTwo(root, setupOperationId),
                _ => throw new InvalidDataException("Central Setup lifecycle schema version is unsupported.")
            };

            if (schemaVersion == 1)
            {
                // Bounded migration: only the current v1 states emitted by the
                // installer and O-46 writer are upgraded. Unknown/partial future
                // states fail closed and remain byte-for-byte untouched.
                var original = bytes.ToArray();
                try
                {
                    await PersistLockedAsync(stateStream, original, state, cancellationToken).ConfigureAwait(false);
                }
                finally
                {
                    CryptographicOperations.ZeroMemory(original);
                }
            }
            else if (state.PendingAttempt is { Status: SetupAttemptStatus.InProgress } pending &&
                     pending.ProcessInstanceId != InitialSetupLifecycle.RunningProcessInstanceId)
            {
                // InProgress is process-scoped. Once a different process loads
                // the durable snapshot, the previous command may have committed
                // without returning its acknowledgement. Persist OutcomeUnknown
                // before any coordinator can issue another module command.
                var recovery = state.MarkProcessRestartRecovery(state.Version, pending.AttemptId);
                var original = bytes.ToArray();
                try
                {
                    await PersistLockedAsync(stateStream, original, recovery, cancellationToken).ConfigureAwait(false);
                }
                finally
                {
                    CryptographicOperations.ZeroMemory(original);
                }
                state = recovery;
            }

            return state;
        }
        catch (JsonException exception)
        {
            throw new InvalidDataException("Central Setup lifecycle JSON is malformed.", exception);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(bytes);
        }
    }

    private InitialSetupLifecycle ReadVersionOne(JsonElement root, Guid setupOperationId)
    {
        O46CentralSetupStateDocument.Validate(JsonSerializer.SerializeToUtf8Bytes(root), _installationId);
        var operation = ReadUuid(root, "SetupOperationId");
        if (operation != setupOperationId)
            throw new InvalidDataException("Central Setup file is bound to another SetupOperationId.");

        var status = ReadString(root, "Status");
        var receipts = ReadReceipts(root, schemaVersion: 1);
        var stage = ParseStage(status);
        var recoveryCode = stage == InitialSetupStage.RecoveryRequired
            ? ReadOptionalString(root, "RecoveryCode") ?? ReadOptionalString(root, "RecoveryReason") ?? "legacy-recovery-required"
            : null;
        var version = checked(receipts.Count * 2L + (stage == InitialSetupStage.RecoveryRequired ? 1L : 0L));

        return InitialSetupLifecycle.RestoreFromDurableSnapshot(
            _installationId, setupOperationId, stage, version, receipts, recoveryCode, null);
    }

    private InitialSetupLifecycle ReadVersionTwo(JsonElement root, Guid setupOperationId)
    {
        O46CentralSetupStateDocument.Validate(JsonSerializer.SerializeToUtf8Bytes(root), _installationId);
        if (ReadUuid(root, "SetupOperationId") != setupOperationId)
            throw new InvalidDataException("Central Setup file is bound to another SetupOperationId.");

        var status = ParseStage(ReadString(root, "Status"));
        var version = ReadInt64(root, "Version");
        var recoveryCode = ReadOptionalString(root, "RecoveryCode");
        if (status == InitialSetupStage.RecoveryRequired && string.IsNullOrWhiteSpace(recoveryCode))
            recoveryCode = ReadOptionalString(root, "RecoveryReason") ?? "recovery-required";
        if (status != InitialSetupStage.RecoveryRequired && recoveryCode is not null)
            throw new InvalidDataException("A non-recovery Central Setup state cannot contain RecoveryCode.");

        var receipts = ReadReceipts(root, schemaVersion: 2);
        var pending = ReadPendingAttempt(root);
        return InitialSetupLifecycle.RestoreFromDurableSnapshot(
            _installationId, setupOperationId, status, version, receipts, recoveryCode, pending);
    }

    private List<SetupStepReceipt> ReadReceipts(JsonElement root, int schemaVersion)
    {
        if (!root.TryGetProperty("Receipts", out var collection) ||
            collection.ValueKind != JsonValueKind.Object)
            throw new InvalidDataException("Central Setup receipts must be a JSON object.");

        var results = new List<SetupStepReceipt>();
        foreach (var item in collection.EnumerateObject())
        {
            var stage = ParseStage(item.Name);
            if (stage is InitialSetupStage.NotStarted or InitialSetupStage.RecoveryRequired)
                throw new InvalidDataException("A lifecycle control state cannot be stored as a module receipt.");

            var receipt = item.Value;
            if (receipt.ValueKind != JsonValueKind.Object ||
                ReadString(receipt, "Status") != "Committed")
                throw new InvalidDataException($"The {item.Name} receipt is not a committed object.");

            var owner = GetExpectedOwner(stage);
            var persistedOwner = ReadOptionalString(receipt, "Owner");
            if (persistedOwner is not null &&
                !string.Equals(persistedOwner, owner.ToString(), StringComparison.Ordinal))
                throw new InvalidDataException($"The {item.Name} receipt owner is invalid.");

            var installation = ReadOptionalUuid(receipt, "InstallationId") ?? _installationId;
            var operation = ReadOptionalUuid(receipt, "SetupOperationId") ?? ReadUuid(root, "SetupOperationId");
            if (installation != _installationId || operation != ReadUuid(root, "SetupOperationId"))
                throw new InvalidDataException($"The {item.Name} receipt belongs to another installation or operation.");

            var moduleReceiptId = ReadOptionalUuid(receipt, "ModuleReceiptId")
                ?? ReadOptionalUuid(receipt, "ReceiptId")
                ?? throw new InvalidDataException($"The {item.Name} receipt identifier is missing.");
            var resourceReferences = ReadResourceReferences(receipt, stage);
            var fingerprint = ReadOptionalString(receipt, "PayloadFingerprint")
                ?? ComputeProjectionFingerprint(stage, installation, operation, moduleReceiptId, resourceReferences);
            var committedAt = ReadOptionalTimestamp(receipt, "CommittedAtUtc")
                ?? ReadOptionalTimestamp(receipt, "CreatedAtUtc")
                ?? ReadOptionalTimestamp(root, "UpdatedAtUtc")
                ?? throw new InvalidDataException($"The {item.Name} receipt timestamp is missing.");

            if (schemaVersion == 1 &&
                !string.Equals(ReadString(receipt, "Status"), "Committed", StringComparison.Ordinal))
                throw new InvalidDataException("Legacy Central Setup receipt state is invalid.");

            results.Add(new SetupStepReceipt(
                installation, operation, stage, owner, moduleReceiptId,
                fingerprint, committedAt, resourceReferences));
        }

        return results.OrderBy(x => x.Stage).ToList();
    }

    private InitialSetupPendingAttempt? ReadPendingAttempt(JsonElement root)
    {
        if (!root.TryGetProperty("PendingAttempt", out var pending) ||
            pending.ValueKind == JsonValueKind.Null)
            return null;
        if (pending.ValueKind != JsonValueKind.Object)
            throw new InvalidDataException("Central Setup PendingAttempt must be null or an object.");

        var stage = ParseStage(ReadString(pending, "ExpectedStage"));
        var owner = Enum.TryParse<SetupReceiptOwner>(ReadString(pending, "ExpectedOwner"), ignoreCase: false, out var parsedOwner)
            ? parsedOwner
            : throw new InvalidDataException("PendingAttempt ExpectedOwner is invalid.");
        var status = Enum.TryParse<SetupAttemptStatus>(ReadString(pending, "Status"), ignoreCase: false, out var parsedStatus)
            ? parsedStatus
            : throw new InvalidDataException("PendingAttempt Status is invalid.");

        return new InitialSetupPendingAttempt(
            ReadUuid(pending, "InstallationId"),
            ReadUuid(pending, "SetupOperationId"),
            stage,
            owner,
            ReadUuid(pending, "AttemptId"),
            ReadUuid(pending, "ProcessInstanceId"),
            ReadString(pending, "PayloadFingerprint"),
            ReadTimestamp(pending, "StartedAtUtc"),
            status);
    }

    private static SetupResourceReferences ReadResourceReferences(JsonElement receipt, InitialSetupStage stage)
    {
        var resources = receipt.TryGetProperty("ResourceReferences", out var nested) &&
            nested.ValueKind == JsonValueKind.Object
            ? nested
            : receipt;

        var accountId = ReadOptionalUuid(resources, "AccountId")
            ?? ReadOptionalUuid(receipt, "AccountId")
            ?? ReadOptionalUuid(resources, "OwnerAccountId");
        var organizationId = ReadOptionalUuid(resources, "OrganizationId");
        var unitId = ReadOptionalUuid(resources, "OrganizationUnitId");
        var branchId = ReadOptionalUuid(resources, "BranchId");
        var warehouseId = ReadOptionalUuid(resources, "WarehouseId");
        var ownerAccountId = ReadOptionalUuid(resources, "OwnerAccountId");
        var branchAssignmentId = ReadOptionalUuid(resources, "AccountBranchAssignmentId")
            ?? ReadOptionalUuid(resources, "OwnerBranchAssignmentId");
        var warehouseAssignmentId = ReadOptionalUuid(resources, "AccountWarehouseAssignmentId")
            ?? ReadOptionalUuid(resources, "OwnerWarehouseAssignmentId");
        var periodId = ReadOptionalUuid(resources, "FiscalPeriodId");

        if (stage == InitialSetupStage.OwnerBound && accountId is null)
            accountId = ReadOptionalUuid(receipt, "AccountId");

        return new SetupResourceReferences(
            accountId, organizationId, unitId, branchId, warehouseId,
            ownerAccountId, branchAssignmentId, warehouseAssignmentId, periodId);
    }

    private static string ComputeProjectionFingerprint(
        InitialSetupStage stage,
        Guid installationId,
        Guid setupOperationId,
        Guid moduleReceiptId,
        SetupResourceReferences resources)
    {
        var canonical = string.Join("|",
            "MDGSM-CENTRAL-SETUP-RECEIPT-V1",
            stage.ToString(),
            installationId.ToString("D"),
            setupOperationId.ToString("D"),
            moduleReceiptId.ToString("D"),
            resources.AccountId?.ToString("D") ?? "-",
            resources.OrganizationId?.ToString("D") ?? "-",
            resources.OrganizationUnitId?.ToString("D") ?? "-",
            resources.BranchId?.ToString("D") ?? "-",
            resources.WarehouseId?.ToString("D") ?? "-",
            resources.OwnerAccountId?.ToString("D") ?? "-",
            resources.AccountBranchAssignmentId?.ToString("D") ?? "-",
            resources.AccountWarehouseAssignmentId?.ToString("D") ?? "-",
            resources.FiscalPeriodId?.ToString("D") ?? "-");
        return Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(canonical))).ToLowerInvariant();
    }

    private static InitialSetupInputSnapshot? ReadInputSnapshot(
        byte[] bytes,
        Guid setupOperationId)
    {
        using var document = JsonDocument.Parse(bytes, JsonOptions);
        var root = document.RootElement;
        if (!root.TryGetProperty("FirstRunInputs", out var inputs) ||
            inputs.ValueKind == JsonValueKind.Null)
            return null;
        if (inputs.ValueKind != JsonValueKind.Object ||
            ReadInt32(inputs, "ContractVersion") != 1)
            throw new InvalidDataException("Central Setup FirstRunInputs contract is malformed or unsupported.");

        var installationId = ReadUuid(inputs, "InstallationId");
        var storedOperationId = ReadUuid(inputs, "SetupOperationId");
        if (storedOperationId != setupOperationId)
            throw new InvalidDataException("Central Setup FirstRunInputs belongs to another operation.");
        var snapshot = InitialSetupInputSnapshot.Create(
            installationId,
            storedOperationId,
            ReadString(inputs, "ShopDisplayName"),
            ReadInt32(inputs, "JalaliFiscalYear"),
            ReadTimestamp(inputs, "CapturedAtUtc"));
        var storedFingerprint = ReadString(inputs, "PayloadFingerprint");
        if (!string.Equals(snapshot.PayloadFingerprint, storedFingerprint, StringComparison.Ordinal))
            throw new InvalidDataException("Central Setup FirstRunInputs fingerprint does not match its canonical non-secret values.");
        return snapshot;
    }

    private async ValueTask PersistInputSnapshotLockedAsync(
        FileStream stateStream,
        byte[] originalBytes,
        InitialSetupInputSnapshot snapshot,
        CancellationToken cancellationToken)
    {
        using var originalDocument = JsonDocument.Parse(originalBytes, JsonOptions);
        EnsureUniqueProperties(originalDocument.RootElement);
        if (ReadUuid(originalDocument.RootElement, "InstallationId") != _installationId ||
            ReadUuid(originalDocument.RootElement, "SetupOperationId") != snapshot.SetupOperationId)
            throw new InvalidDataException("First-run input snapshot does not match the installer-owned Central Setup operation.");

        var root = JsonNode.Parse(originalBytes) as JsonObject
            ?? throw new InvalidDataException("Central Setup lifecycle root must be a JSON object.");
        root["FirstRunInputs"] = new JsonObject
        {
            ["ContractVersion"] = 1,
            ["InstallationId"] = snapshot.InstallationId.ToString("D"),
            ["SetupOperationId"] = snapshot.SetupOperationId.ToString("D"),
            ["ShopDisplayName"] = snapshot.ShopDisplayName,
            ["JalaliFiscalYear"] = snapshot.JalaliFiscalYear,
            ["PayloadFingerprint"] = snapshot.PayloadFingerprint,
            ["CapturedAtUtc"] = snapshot.CapturedAtUtc.ToString("O", CultureInfo.InvariantCulture)
        };
        var bytes = Encoding.UTF8.GetBytes(root.ToJsonString(new JsonSerializerOptions { WriteIndented = true }));
        if (bytes.Length is <= 0 or > MaximumStateBytes)
            throw new InvalidDataException("Central Setup first-run input snapshot exceeds its fixed size limit.");

        try
        {
            await CreateLifecycleBackupAsync(originalBytes, cancellationToken).ConfigureAwait(false);
            try
            {
                await WriteExistingStateFileAsync(stateStream, bytes, cancellationToken).ConfigureAwait(false);
                var readback = await ReadStateBytesAsync(stateStream, CancellationToken.None).ConfigureAwait(false);
                try
                {
                    O46CentralSetupStateDocument.Validate(readback, _installationId);
                    var verified = ReadInputSnapshot(readback, snapshot.SetupOperationId);
                    if (verified is null || !snapshot.Matches(verified))
                        throw new InvalidDataException("Central Setup first-run input snapshot exact read-back failed.");
                }
                finally
                {
                    CryptographicOperations.ZeroMemory(readback);
                }
                DeleteLifecycleBackup();
            }
            catch
            {
                try
                {
                    await WriteExistingStateFileAsync(stateStream, originalBytes, CancellationToken.None).ConfigureAwait(false);
                    var restored = await ReadStateBytesAsync(stateStream, CancellationToken.None).ConfigureAwait(false);
                    try
                    {
                        if (!CryptographicOperations.FixedTimeEquals(restored, originalBytes))
                            throw new IOException("Central Setup input snapshot rollback could not restore the exact original bytes.");
                    }
                    finally
                    {
                        CryptographicOperations.ZeroMemory(restored);
                    }
                    DeleteLifecycleBackup();
                }
                catch (Exception restoreException)
                {
                    throw new IOException(
                        "Central Setup input snapshot write failed and its protected recovery snapshot was retained.",
                        restoreException);
                }
                throw;
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(bytes);
        }
    }

    private async ValueTask PersistLockedAsync(
        FileStream stateStream,
        byte[] originalBytes,
        InitialSetupLifecycle lifecycle,
        CancellationToken cancellationToken)
    {
        if (File.Exists(_setupStatePath + OwnerBackupSuffix))
            throw new InvalidDataException("An interrupted O-46 Owner receipt write must be reconciled before Platform lifecycle writes.");

        using var originalDocument = JsonDocument.Parse(originalBytes, JsonOptions);
        EnsureUniqueProperties(originalDocument.RootElement);
        if (ReadUuid(originalDocument.RootElement, "InstallationId") != _installationId ||
            ReadUuid(originalDocument.RootElement, "SetupOperationId") != lifecycle.SetupOperationId)
            throw new InvalidDataException("Central Setup writer scope does not match the installer-owned file.");

        var root = JsonNode.Parse(originalBytes) as JsonObject
            ?? throw new InvalidDataException("Central Setup lifecycle root must be a JSON object.");
        var serialized = ApplyLifecycleProjection(root, lifecycle);
        var bytes = Encoding.UTF8.GetBytes(serialized.ToJsonString(new JsonSerializerOptions { WriteIndented = true }));
        if (bytes.Length is <= 0 or > MaximumStateBytes)
            throw new InvalidDataException("Central Setup lifecycle write exceeds its fixed size limit.");

        try
        {
            await CreateLifecycleBackupAsync(originalBytes, cancellationToken).ConfigureAwait(false);
            try
            {
                await WriteExistingStateFileAsync(stateStream, bytes, cancellationToken).ConfigureAwait(false);
                var readback = await ReadStateBytesAsync(stateStream, CancellationToken.None).ConfigureAwait(false);
                try
                {
                    var verified = ReadVersionTwoDocument(readback, lifecycle.SetupOperationId);
                    if (!lifecycle.MatchesSnapshot(verified))
                        throw new InvalidDataException("Central Setup lifecycle exact read-back did not match the requested versioned snapshot.");
                }
                finally
                {
                    CryptographicOperations.ZeroMemory(readback);
                }
                DeleteLifecycleBackup();
            }
            catch
            {
                try
                {
                    await WriteExistingStateFileAsync(stateStream, originalBytes, CancellationToken.None).ConfigureAwait(false);
                    var restored = await ReadStateBytesAsync(stateStream, CancellationToken.None).ConfigureAwait(false);
                    try
                    {
                        if (!CryptographicOperations.FixedTimeEquals(restored, originalBytes))
                            throw new IOException("Central Setup lifecycle rollback could not restore the exact original bytes.");
                    }
                    finally
                    {
                        CryptographicOperations.ZeroMemory(restored);
                    }
                    DeleteLifecycleBackup();
                }
                catch (Exception restoreException)
                {
                    throw new IOException(
                        "Central Setup lifecycle write failed and its protected recovery snapshot was retained.",
                        restoreException);
                }
                throw;
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(bytes);
        }
    }

    private InitialSetupLifecycle ReadVersionTwoDocument(byte[] bytes, Guid setupOperationId)
    {
        using var document = JsonDocument.Parse(bytes, JsonOptions);
        EnsureUniqueProperties(document.RootElement);
        return ReadVersionTwo(document.RootElement, setupOperationId);
    }

    private JsonObject ApplyLifecycleProjection(JsonObject root, InitialSetupLifecycle lifecycle)
    {
        root["SchemaVersion"] = 2;
        root["Version"] = lifecycle.Version;
        root["Status"] = lifecycle.Stage.ToString();
        root["RecoveryCode"] = lifecycle.RecoveryCode;
        root["RecoveryReason"] = lifecycle.RecoveryCode;
        root["PendingAttempt"] = SerializePendingAttempt(lifecycle.PendingAttempt);
        root["UpdatedAtUtc"] = DateTimeOffset.UtcNow.ToString("O", CultureInfo.InvariantCulture);
        root["CompletedAtUtc"] = lifecycle.Stage == InitialSetupStage.Completed
            ? root["CompletedAtUtc"]?.GetValue<string>() ?? DateTimeOffset.UtcNow.ToString("O", CultureInfo.InvariantCulture)
            : null;

        if (root["Receipts"] is not JsonObject receipts)
            receipts = new JsonObject();
        var knownNames = Enum.GetNames<InitialSetupStage>();
        foreach (var existing in receipts.Select(x => x.Key).ToArray())
        {
            if (!knownNames.Contains(existing, StringComparer.Ordinal))
                throw new InvalidDataException("Central Setup contains an unknown receipt key; refusing to discard it.");
            if (!lifecycle.Receipts.Any(x => x.Stage.ToString() == existing))
                receipts.Remove(existing);
        }
        foreach (var receipt in lifecycle.Receipts)
            receipts[receipt.Stage.ToString()] = SerializeReceipt(receipt);
        root["Receipts"] = receipts;
        return root;
    }

    private static JsonObject? SerializePendingAttempt(InitialSetupPendingAttempt? pending)
    {
        if (pending is null)
            return null;
        return new JsonObject
        {
            ["InstallationId"] = pending.InstallationId.ToString("D"),
            ["SetupOperationId"] = pending.SetupOperationId.ToString("D"),
            ["ExpectedStage"] = pending.ExpectedStage.ToString(),
            ["ExpectedOwner"] = pending.ExpectedOwner.ToString(),
            ["AttemptId"] = pending.AttemptId.ToString("D"),
            ["ProcessInstanceId"] = pending.ProcessInstanceId.ToString("D"),
            ["PayloadFingerprint"] = pending.PayloadFingerprint,
            ["StartedAtUtc"] = pending.StartedAtUtc.ToString("O", CultureInfo.InvariantCulture),
            ["Status"] = pending.Status.ToString()
        };
    }

    private static JsonObject SerializeReceipt(SetupStepReceipt receipt)
    {
        var resources = receipt.ResourceReferences;
        var resourceNode = new JsonObject
        {
            ["AccountId"] = ToString(resources.AccountId),
            ["OrganizationId"] = ToString(resources.OrganizationId),
            ["OrganizationUnitId"] = ToString(resources.OrganizationUnitId),
            ["BranchId"] = ToString(resources.BranchId),
            ["WarehouseId"] = ToString(resources.WarehouseId),
            ["OwnerAccountId"] = ToString(resources.OwnerAccountId),
            ["AccountBranchAssignmentId"] = ToString(resources.AccountBranchAssignmentId),
            ["AccountWarehouseAssignmentId"] = ToString(resources.AccountWarehouseAssignmentId),
            ["FiscalPeriodId"] = ToString(resources.FiscalPeriodId)
        };
        var result = new JsonObject
        {
            ["Status"] = "Committed",
            ["InstallationId"] = receipt.InstallationId.ToString("D"),
            ["SetupOperationId"] = receipt.SetupOperationId.ToString("D"),
            ["Owner"] = receipt.Owner.ToString(),
            ["ModuleReceiptId"] = receipt.ModuleReceiptId.ToString("D"),
            ["PayloadFingerprint"] = receipt.PayloadFingerprint,
            ["CommittedAtUtc"] = receipt.CommittedAtUtc.ToString("O", CultureInfo.InvariantCulture),
            // Keep canonical references at the receipt root for the Central Setup
            // validator and as a nested typed object for Lifecycle rehydration.
            ["AccountId"] = ToString(resources.AccountId),
            ["OrganizationId"] = ToString(resources.OrganizationId),
            ["OrganizationUnitId"] = ToString(resources.OrganizationUnitId),
            ["BranchId"] = ToString(resources.BranchId),
            ["WarehouseId"] = ToString(resources.WarehouseId),
            ["OwnerAccountId"] = ToString(resources.OwnerAccountId),
            ["AccountBranchAssignmentId"] = ToString(resources.AccountBranchAssignmentId),
            ["AccountWarehouseAssignmentId"] = ToString(resources.AccountWarehouseAssignmentId),
            ["FiscalPeriodId"] = ToString(resources.FiscalPeriodId),
            ["ResourceReferences"] = resourceNode
        };
        if (receipt.Stage == InitialSetupStage.OwnerBound)
        {
            result["ReceiptId"] = receipt.ModuleReceiptId.ToString("D");
            result["AccountId"] = ToString(resources.AccountId);
            result["CreatedAtUtc"] = receipt.CommittedAtUtc.ToString("O", CultureInfo.InvariantCulture);
        }
        return result;
    }

    // Caller must already hold CentralSetupStateWriteLock for this InstallationId.
    internal ValueTask RecoverSharedBackupUnderLockAsync(
        Guid setupOperationId,
        FileStream stateStream,
        CancellationToken cancellationToken)
    {
        ValidateScope(_installationId, setupOperationId);
        return RecoverInterruptedLifecycleWriteAsync(setupOperationId, stateStream, cancellationToken);
    }

    private async ValueTask RecoverInterruptedLifecycleWriteAsync(Guid setupOperationId, FileStream stateStream, CancellationToken cancellationToken)
    {
        var backupPath = _setupStatePath + LifecycleBackupSuffix;
        if (!File.Exists(backupPath))
            return;

        if ((File.GetAttributes(backupPath) & (FileAttributes.Directory | FileAttributes.ReparsePoint)) != 0)
            throw new InvalidDataException("Central Setup shared recovery snapshot is not a regular file.");

        var backup = await File.ReadAllBytesAsync(backupPath, cancellationToken).ConfigureAwait(false);
        try
        {
            if (backup.Length is <= 0 or > MaximumStateBytes)
                throw new InvalidDataException("Central Setup shared recovery snapshot exceeds its fixed size limit.");
            var backupLifecycle = ReadSnapshotLifecycle(backup, setupOperationId);
            var backupVersion = backupLifecycle.Version;
            var backupSchema = ReadSchemaVersion(backup);
            var backupHasOwnerReceipt = HasOwnerBoundReceipt(backup, setupOperationId);

            byte[]? current = null;
            InitialSetupLifecycle? currentLifecycle = null;
            var currentValid = false;
            long currentVersion = -1;
            var currentSchema = 0;
            var currentHasOwnerReceipt = false;
            try
            {
                current = await ReadStateBytesAsync(stateStream, cancellationToken).ConfigureAwait(false);
                currentSchema = ReadSchemaVersion(current);
                currentLifecycle = ReadSnapshotLifecycle(current, setupOperationId);
                currentVersion = currentLifecycle.Version;
                currentHasOwnerReceipt = HasOwnerBoundReceipt(current, setupOperationId);
                currentValid = true;
            }
            catch (Exception exception) when (exception is JsonException or InvalidDataException or IOException)
            {
                // A partial in-place write is restored from the shared prior snapshot.
            }

            try
            {
                if (currentValid)
                {
                    if (currentSchema == 2 && backupSchema == 1 &&
                        currentLifecycle!.MatchesSnapshot(backupLifecycle))
                    {
                        // The v1→v2 migration is itself a committed file transition;
                        // it intentionally keeps the lifecycle Version unchanged.
                        DeleteLifecycleBackup();
                        return;
                    }

                    if (currentLifecycle!.MatchesSnapshot(backupLifecycle))
                    {
                        DeleteLifecycleBackup();
                        return;
                    }

                    if (IsMonotonicExtension(backupLifecycle, currentLifecycle!))
                    {
                        var ownerProjectionCommitted = currentSchema == 2 && backupSchema == 2 &&
                            currentVersion == backupVersion && currentHasOwnerReceipt && !backupHasOwnerReceipt;
                        if (currentVersion > backupVersion || ownerProjectionCommitted)
                        {
                            // A later Platform Version or the O-46 receipt projection is
                            // committed. All prior receipts and pending attempt identity
                            // must still be a monotonic extension of the backup.
                            DeleteLifecycleBackup();
                            return;
                        }
                    }

                    throw new InvalidDataException("Central Setup shared recovery snapshot conflicts with the current lifecycle snapshot.");
                }

                await WriteExistingStateFileAsync(stateStream, backup, CancellationToken.None).ConfigureAwait(false);
                var restored = await ReadStateBytesAsync(stateStream, CancellationToken.None).ConfigureAwait(false);
                try
                {
                    if (!CryptographicOperations.FixedTimeEquals(restored, backup))
                        throw new IOException("Central Setup recovery did not restore the exact previous snapshot.");
                }
                finally
                {
                    CryptographicOperations.ZeroMemory(restored);
                }
                DeleteLifecycleBackup();
            }
            finally
            {
                if (current is not null)
                    CryptographicOperations.ZeroMemory(current);
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(backup);
        }
    }

    private bool HasOwnerBoundReceipt(byte[] bytes, Guid setupOperationId)
    {
        using var document = JsonDocument.Parse(bytes, JsonOptions);
        var root = document.RootElement;
        if (ReadUuid(root, "InstallationId") != _installationId ||
            ReadUuid(root, "SetupOperationId") != setupOperationId)
            throw new InvalidDataException("Central Setup recovery snapshot belongs to another installation or operation.");
        if (!root.TryGetProperty("Receipts", out var receipts) ||
            receipts.ValueKind != JsonValueKind.Object ||
            !receipts.TryGetProperty("OwnerBound", out var owner) ||
            owner.ValueKind != JsonValueKind.Object)
            return false;
        return string.Equals(ReadString(owner, "Status"), "Committed", StringComparison.Ordinal) &&
            ReadOptionalUuid(owner, "ReceiptId") == setupOperationId &&
            ReadOptionalUuid(owner, "SetupOperationId") == setupOperationId;
    }


    private InitialSetupLifecycle ReadSnapshotLifecycle(byte[] bytes, Guid setupOperationId)
    {
        using var document = JsonDocument.Parse(bytes, JsonOptions);
        var schema = ReadInt32(document.RootElement, "SchemaVersion");
        return schema switch
        {
            1 => ReadVersionOne(document.RootElement, setupOperationId),
            2 => ReadVersionTwo(document.RootElement, setupOperationId),
            _ => throw new InvalidDataException("Central Setup snapshot schema is unsupported.")
        };
    }

    private static bool IsMonotonicExtension(
        InitialSetupLifecycle previous,
        InitialSetupLifecycle current)
    {
        if (previous.InstallationId != current.InstallationId ||
            previous.SetupOperationId != current.SetupOperationId ||
            current.Version < previous.Version)
            return false;

        foreach (var oldReceipt in previous.Receipts)
        {
            if (!current.Receipts.Any(newReceipt => newReceipt == oldReceipt))
                return false;
        }

        if (ProgressRank(current) < ProgressRank(previous))
            return false;

        if (previous.PendingAttempt is { } oldPending)
        {
            if (current.PendingAttempt is { } newPending)
            {
                if (newPending.AttemptId != oldPending.AttemptId ||
                    newPending.ProcessInstanceId != oldPending.ProcessInstanceId ||
                    newPending.ExpectedStage != oldPending.ExpectedStage ||
                    newPending.ExpectedOwner != oldPending.ExpectedOwner ||
                    !string.Equals(newPending.PayloadFingerprint, oldPending.PayloadFingerprint, StringComparison.Ordinal) ||
                    newPending.StartedAtUtc != oldPending.StartedAtUtc ||
                    (oldPending.Status == SetupAttemptStatus.OutcomeUnknown &&
                     newPending.Status != SetupAttemptStatus.OutcomeUnknown))
                    return false;
            }
            else if (!current.Receipts.Any(receipt => PendingMatchesReceipt(oldPending, receipt)))
            {
                return false;
            }
        }

        return true;
    }

    private static bool PendingMatchesReceipt(
        InitialSetupPendingAttempt pending,
        SetupStepReceipt receipt) =>
        pending.InstallationId == receipt.InstallationId &&
        pending.SetupOperationId == receipt.SetupOperationId &&
        pending.ExpectedStage == receipt.Stage &&
        pending.ExpectedOwner == receipt.Owner &&
        string.Equals(pending.PayloadFingerprint, receipt.PayloadFingerprint, StringComparison.Ordinal);

    private static int ProgressRank(InitialSetupLifecycle lifecycle)
    {
        var stage = lifecycle.Stage == InitialSetupStage.RecoveryRequired
            ? lifecycle.Receipts.OrderBy(x => x.Stage).LastOrDefault()?.Stage ?? InitialSetupStage.NotStarted
            : lifecycle.Stage;
        return stage switch
        {
            InitialSetupStage.NotStarted => 0,
            InitialSetupStage.OwnerBound => 1,
            InitialSetupStage.OrganizationCreated => 2,
            InitialSetupStage.InitialFiscalPeriodCreated => 3,
            InitialSetupStage.Completed => 4,
            _ => throw new InvalidDataException("Central Setup lifecycle progress stage is invalid.")
        };
    }

    private long ReadSnapshotVersion(byte[] bytes, Guid setupOperationId) =>
        ReadSnapshotLifecycle(bytes, setupOperationId).Version;

    private static int ReadSchemaVersion(byte[] bytes)
    {
        using var document = JsonDocument.Parse(bytes, JsonOptions);
        return ReadInt32(document.RootElement, "SchemaVersion");
    }

    private async ValueTask CreateLifecycleBackupAsync(byte[] originalBytes, CancellationToken cancellationToken)
    {
        var backupPath = _setupStatePath + LifecycleBackupSuffix;
        if (File.Exists(backupPath))
            throw new InvalidDataException("An earlier Central Setup lifecycle recovery snapshot must be reconciled first.");

        var temporaryPath = backupPath + "." + Guid.CreateVersion7().ToString("N") + ".tmp";
        try
        {
            await using (var stream = new FileStream(
                temporaryPath, FileMode.CreateNew, FileAccess.Write, FileShare.ReadWrite,
                4096, FileOptions.WriteThrough | FileOptions.Asynchronous))
            {
                await stream.WriteAsync(originalBytes, cancellationToken).ConfigureAwait(false);
                await stream.FlushAsync(cancellationToken).ConfigureAwait(false);
                stream.Flush(flushToDisk: true);
            }
            File.Move(temporaryPath, backupPath, overwrite: false);
            temporaryPath = string.Empty;
        }
        finally
        {
            if (!string.IsNullOrEmpty(temporaryPath))
            {
                try { File.Delete(temporaryPath); } catch { }
            }
        }
    }

    private async ValueTask WriteExistingStateFileAsync(FileStream stateStream, byte[] bytes, CancellationToken cancellationToken)
    {
        if (bytes.Length is <= 0 or > MaximumStateBytes)
            throw new InvalidDataException("Central Setup lifecycle write payload is outside its size limit.");

        cancellationToken.ThrowIfCancellationRequested();
        stateStream.Position = 0;
        stateStream.SetLength(0);
        stateStream.Position = 0;
        await stateStream.WriteAsync(bytes, cancellationToken).ConfigureAwait(false);
        await stateStream.FlushAsync(cancellationToken).ConfigureAwait(false);
        stateStream.Flush(flushToDisk: true);
    }

    private static bool IsTransientSharingViolation(IOException exception)
    {
        var nativeError = exception.HResult & 0xFFFF;
        return OperatingSystem.IsWindows()
            ? nativeError is 32 or 33
            : nativeError is 11 or 13;
    }

    private async ValueTask<byte[]> ReadStateBytesAsync(FileStream stateStream, CancellationToken cancellationToken)
    {
        EnsureRegularStateFile();
        var info = new FileInfo(_setupStatePath);
        if (!info.Exists || info.Length is <= 0 or > MaximumStateBytes)
            throw new InvalidDataException("Central Setup lifecycle file is missing or outside its fixed size limit.");

        if (stateStream.Length is <= 0 or > MaximumStateBytes)
            throw new InvalidDataException("Central Setup lifecycle file is outside its fixed size limit.");

        stateStream.Position = 0;
        using var buffer = new MemoryStream(checked((int)stateStream.Length));
        await stateStream.CopyToAsync(buffer, cancellationToken).ConfigureAwait(false);
        var bytes = buffer.ToArray();
        if (bytes.Length is <= 0 or > MaximumStateBytes)
        {
            CryptographicOperations.ZeroMemory(bytes);
            throw new InvalidDataException("Central Setup lifecycle file changed size while being read.");
        }
        return bytes;
    }

    private void EnsureRegularStateFile()
    {
        var attributes = File.GetAttributes(_setupStatePath);
        if ((attributes & (FileAttributes.Directory | FileAttributes.ReparsePoint)) != 0)
            throw new InvalidDataException("Central Setup lifecycle path is not a regular non-reparse file.");
    }

    private void DeleteLifecycleBackup()
    {
        var backupPath = _setupStatePath + LifecycleBackupSuffix;
        if (!File.Exists(backupPath))
            return;
        var attributes = File.GetAttributes(backupPath);
        if ((attributes & (FileAttributes.Directory | FileAttributes.ReparsePoint)) != 0)
            throw new InvalidDataException("Central Setup lifecycle backup is not a regular file.");
        var info = new FileInfo(backupPath);
        if (!info.Exists || info.Length is <= 0 or > MaximumStateBytes)
            throw new InvalidDataException("Central Setup lifecycle backup exceeds its fixed size limit.");
        File.Delete(backupPath);
    }

    private void ValidateScope(Guid installationId, Guid setupOperationId)
    {
        if (installationId == Guid.Empty || installationId != _installationId)
            throw new InvalidOperationException("Central Setup store is bound to another InstallationId.");
        if (setupOperationId == Guid.Empty)
            throw new ArgumentException("SetupOperationId is required.", nameof(setupOperationId));
    }

    private static SetupReceiptOwner GetExpectedOwner(InitialSetupStage stage) => stage switch
    {
        InitialSetupStage.OwnerBound => SetupReceiptOwner.IdentityAccess,
        InitialSetupStage.OrganizationCreated => SetupReceiptOwner.Organization,
        InitialSetupStage.InitialFiscalPeriodCreated => SetupReceiptOwner.Accounting,
        InitialSetupStage.Completed => SetupReceiptOwner.Platform,
        _ => throw new InvalidDataException("Lifecycle stage cannot own a module receipt.")
    };

    private static InitialSetupStage ParseStage(string value) =>
        Enum.TryParse<InitialSetupStage>(value, ignoreCase: false, out var result)
            ? result
            : throw new InvalidDataException("Central Setup lifecycle status or receipt stage is unsupported.");

    private static Guid ReadUuid(JsonElement root, string propertyName)
    {
        if (!root.TryGetProperty(propertyName, out var element) ||
            element.ValueKind != JsonValueKind.String ||
            !Guid.TryParseExact(element.GetString(), "D", out var id) ||
            id == Guid.Empty)
            throw new InvalidDataException($"Central Setup property {propertyName} must be a non-empty GUID.");
        return id;
    }

    private static Guid? ReadOptionalUuid(JsonElement root, string propertyName)
    {
        if (!root.TryGetProperty(propertyName, out var element) || element.ValueKind == JsonValueKind.Null)
            return null;
        if (element.ValueKind != JsonValueKind.String ||
            !Guid.TryParseExact(element.GetString(), "D", out var id) ||
            id == Guid.Empty)
            throw new InvalidDataException($"Central Setup property {propertyName} must be a non-empty GUID or null.");
        return id;
    }

    private static int ReadInt32(JsonElement root, string propertyName)
    {
        if (!root.TryGetProperty(propertyName, out var element) ||
            element.ValueKind != JsonValueKind.Number ||
            !element.TryGetInt32(out var value))
            throw new InvalidDataException($"Central Setup property {propertyName} must be an integer.");
        return value;
    }

    private static long ReadInt64(JsonElement root, string propertyName)
    {
        if (!root.TryGetProperty(propertyName, out var element) ||
            element.ValueKind != JsonValueKind.Number ||
            !element.TryGetInt64(out var value) ||
            value < 0)
            throw new InvalidDataException($"Central Setup property {propertyName} must be a non-negative integer.");
        return value;
    }

    private static string ReadString(JsonElement root, string propertyName) =>
        ReadOptionalString(root, propertyName)
        ?? throw new InvalidDataException($"Central Setup property {propertyName} is required.");

    private static string? ReadOptionalString(JsonElement root, string propertyName)
    {
        if (!root.TryGetProperty(propertyName, out var element) || element.ValueKind == JsonValueKind.Null)
            return null;
        if (element.ValueKind != JsonValueKind.String || string.IsNullOrWhiteSpace(element.GetString()))
            throw new InvalidDataException($"Central Setup property {propertyName} must be a non-empty string or null.");
        return element.GetString();
    }

    private static DateTimeOffset ReadTimestamp(JsonElement root, string propertyName) =>
        ReadOptionalTimestamp(root, propertyName)
        ?? throw new InvalidDataException($"Central Setup timestamp {propertyName} is required.");

    private static DateTimeOffset? ReadOptionalTimestamp(JsonElement root, string propertyName)
    {
        var text = ReadOptionalString(root, propertyName);
        if (text is null)
            return null;
        if (!DateTimeOffset.TryParse(text, CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, out var value) ||
            value.Offset != TimeSpan.Zero)
            throw new InvalidDataException($"Central Setup timestamp {propertyName} must be UTC.");
        return value;
    }

    private static string? ToString(Guid? value) => value?.ToString("D");

    private static void EnsureUniqueProperties(JsonElement element)
    {
        if (element.ValueKind == JsonValueKind.Object)
        {
            var names = new HashSet<string>(StringComparer.Ordinal);
            foreach (var property in element.EnumerateObject())
            {
                if (!names.Add(property.Name))
                    throw new InvalidDataException("Central Setup JSON contains duplicate properties.");
                EnsureUniqueProperties(property.Value);
            }
        }
        else if (element.ValueKind == JsonValueKind.Array)
        {
            foreach (var item in element.EnumerateArray())
                EnsureUniqueProperties(item);
        }
    }
}
