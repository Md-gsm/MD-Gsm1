using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using MDGsm.Application.Setup;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;

namespace MDGsm.Api;

/// <summary>
/// Records the immutable first-owner database receipt into the installer-owned
/// Central Setup lifecycle file. It never creates or resets Setup state and
/// never advances the lifecycle beyond OwnerBound.
/// </summary>
public sealed class O46FileOwnerBootstrapSetupReceiptWriter : IO46OwnerBootstrapSetupReceiptWriter
{
    private const int MaximumSetupStateBytes = 64 * 1024;
    private static readonly Regex UuidV7Pattern = new(
        "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$",
        RegexOptions.CultureInvariant | RegexOptions.Compiled);

    private readonly string _setupStatePath;
    private readonly Guid _installationId;
    private readonly Guid? _setupOperationId;

    public O46FileOwnerBootstrapSetupReceiptWriter(string setupStatePath, Guid installationId)
        : this(setupStatePath, installationId, null)
    {
    }

    public O46FileOwnerBootstrapSetupReceiptWriter(
        string setupStatePath,
        Guid installationId,
        Guid setupOperationId)
        : this(setupStatePath, installationId, (Guid?)setupOperationId)
    {
    }

    private O46FileOwnerBootstrapSetupReceiptWriter(
        string setupStatePath,
        Guid installationId,
        Guid? setupOperationId)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(setupStatePath);
        if (installationId == Guid.Empty)
            throw new ArgumentException("A valid installer-bound InstallationId is required.", nameof(installationId));
        if (setupOperationId == Guid.Empty)
            throw new ArgumentException("A valid installer-bound SetupOperationId is required.", nameof(setupOperationId));

        _setupStatePath = Path.GetFullPath(setupStatePath);
        _installationId = installationId;
        _setupOperationId = setupOperationId;
    }

    public async Task<O46OwnerBootstrapSetupGateStatus> GetSetupGateStatusAsync(
        CancellationToken cancellationToken = default)
    {
        var setupOperationId = _setupOperationId
            ?? throw new InvalidOperationException(
                "The O-46 Owner mutation gate requires the immutable installer SetupOperationId.");

        // Use the canonical Platform store so gate inspection performs the same
        // strict schema validation and shared-backup recovery as all other readers.
        // This read is authoritative for the local mutation gate; it does not
        // infer authorization from a successful API startup or O-46 Journal alone.
        var lifecycleStore = new O46FileInitialSetupLifecycleStore(_setupStatePath, _installationId);
        var lifecycle = await lifecycleStore.LoadAsync(
            _installationId, setupOperationId, cancellationToken).ConfigureAwait(false)
            ?? throw new FileNotFoundException(
                "The installer-owned Central Setup lifecycle file is missing.", _setupStatePath);

        if (lifecycle.Stage == InitialSetupStage.RecoveryRequired ||
            lifecycle.PendingAttempt?.Status == SetupAttemptStatus.OutcomeUnknown)
            return O46OwnerBootstrapSetupGateStatus.RecoveryRequired;

        if (lifecycle.Stage != InitialSetupStage.NotStarted || lifecycle.Receipts.Count != 0)
            return O46OwnerBootstrapSetupGateStatus.OwnerAlreadyBound;

        if (lifecycle.PendingAttempt is null)
            return O46OwnerBootstrapSetupGateStatus.OwnerBootstrapAllowed;

        return lifecycle.PendingAttempt.ExpectedStage == InitialSetupStage.OwnerBound &&
            lifecycle.PendingAttempt.ExpectedOwner == SetupReceiptOwner.IdentityAccess &&
            lifecycle.PendingAttempt.Status == SetupAttemptStatus.InProgress
                ? O46OwnerBootstrapSetupGateStatus.OwnerBootstrapAllowed
                : O46OwnerBootstrapSetupGateStatus.RecoveryRequired;
    }

    public async Task<bool> IsOwnerBoundReceiptCommittedAsync(
        Guid accountId,
        Guid receiptId,
        CancellationToken cancellationToken = default)
    {
        if (accountId == Guid.Empty || receiptId == Guid.Empty)
            throw new ArgumentException("The exact Owner AccountId and ReceiptId are required.");

        await using var readLease = await CentralSetupStateWriteLock.AcquireAsync(
            _setupStatePath, _installationId, cancellationToken).ConfigureAwait(false);
        return await IsOwnerBoundReceiptCommittedUnderLockAsync(
            accountId, receiptId, readLease.Stream, cancellationToken).ConfigureAwait(false);
    }

    private async Task<bool> IsOwnerBoundReceiptCommittedUnderLockAsync(
        Guid accountId,
        Guid receiptId,
        FileStream stateStream,
        CancellationToken cancellationToken)
    {
        if (!File.Exists(_setupStatePath))
            return false;

        var bytes = await ReadSetupStateBytesAsync(stateStream, cancellationToken).ConfigureAwait(false);
        try
        {
            try
            {
                using var document = JsonDocument.Parse(
                    bytes,
                    new JsonDocumentOptions { MaxDepth = 8, AllowTrailingCommas = false, CommentHandling = JsonCommentHandling.Disallow });
                EnsureUniqueProperties(document.RootElement);
                O46CentralSetupStateDocument.Validate(bytes, _installationId);
                var root = document.RootElement;
                if (root.ValueKind != JsonValueKind.Object ||
                    ReadInt32(root, "SchemaVersion") is not (1 or 2) ||
                    ParseUuidV7(ReadString(root, "InstallationId"), "InstallationId") != _installationId ||
                    ParseUuidV7(ReadString(root, "SetupOperationId"), "SetupOperationId") != receiptId ||
                    ReadString(root, "Status") is not ("NotStarted" or "OwnerBound" or "OrganizationCreated" or "InitialFiscalPeriodCreated" or "Completed" or "RecoveryRequired"))
                    throw new InvalidDataException("The Central Setup state is not bound to the exact O-46 installation receipt.");

                if (!root.TryGetProperty("Receipts", out var receipts) ||
                    receipts.ValueKind != JsonValueKind.Object)
                    throw new InvalidDataException("The Central Setup receipt collection is missing or malformed.");

                if (!receipts.TryGetProperty("OwnerBound", out var owner))
                {
                    var currentStatus = ReadString(root, "Status");
                    if (currentStatus is "NotStarted" or "RecoveryRequired" &&
                        !receipts.EnumerateObject().Any())
                        return false;
                    throw new InvalidDataException("The Central Setup lifecycle status requires an OwnerBound receipt that is missing.");
                }

                if (owner.ValueKind != JsonValueKind.Object)
                    throw new InvalidDataException("The Central Setup OwnerBound receipt is malformed.");
                if (ReadString(root, "Status") == "NotStarted")
                    throw new InvalidDataException("The Central Setup state cannot remain NotStarted after an OwnerBound receipt exists.");

                return ReadString(owner, "Status") == "Committed" &&
                    ParseUuidV7(ReadString(owner, "InstallationId"), "OwnerBound.InstallationId") == _installationId &&
                    ParseUuidV7(ReadString(owner, "SetupOperationId"), "OwnerBound.SetupOperationId") == receiptId &&
                    ParseUuidV7(ReadString(owner, "ReceiptId"), "OwnerBound.ReceiptId") == receiptId &&
                    Guid.TryParseExact(ReadString(owner, "AccountId"), "D", out var storedAccountId) &&
                    storedAccountId == accountId;
            }
            catch (Exception exception) when (exception is JsonException or InvalidDataException)
            {
                // A write-through in-place update retains the SYSTEM-owned file
                // object. If power/service loss interrupts that update, a separate
                // bounded backup allows the explicit local Owner recovery action
                // to restore the prior NotStarted document. This read-only status
                // check never performs that restoration itself.
                if (await HasValidRecoverySnapshotAsync(receiptId, cancellationToken).ConfigureAwait(false))
                    return false;
                throw;
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(bytes);
        }
    }

    public Task RecordOwnerBoundAsync(
        Guid accountId,
        Guid receiptId,
        CancellationToken cancellationToken = default) =>
        RecordOwnerBoundCoreAsync(accountId, receiptId, null, cancellationToken);

    public Task RecordOwnerBoundAsync(
        Guid accountId,
        Guid receiptId,
        string payloadFingerprint,
        CancellationToken cancellationToken = default)
    {
        if (!IsSha256Fingerprint(payloadFingerprint))
            throw new ArgumentException("The committed IdentityAccess Claim fingerprint must be a SHA-256 digest.", nameof(payloadFingerprint));
        return RecordOwnerBoundCoreAsync(
            accountId, receiptId, payloadFingerprint.ToLowerInvariant(), cancellationToken);
    }

    private async Task RecordOwnerBoundCoreAsync(
        Guid accountId,
        Guid receiptId,
        string? payloadFingerprint,
        CancellationToken cancellationToken)
    {
        if (accountId == Guid.Empty)
            throw new ArgumentException("The committed Owner AccountId is required.", nameof(accountId));
        if (receiptId == Guid.Empty)
            throw new ArgumentException("The committed Owner ReceiptId is required.", nameof(receiptId));

        await using var writeLease = await CentralSetupStateWriteLock.AcquireAsync(
            _setupStatePath, _installationId, cancellationToken).ConfigureAwait(false);
        cancellationToken.ThrowIfCancellationRequested();
        // Reconcile the single shared backup protocol used by both the
        // Platform lifecycle store and this O-46 receipt writer.
        var lifecycleStore = new O46FileInitialSetupLifecycleStore(_setupStatePath, _installationId);
        await lifecycleStore.RecoverSharedBackupUnderLockAsync(receiptId, writeLease.Stream, cancellationToken).ConfigureAwait(false);

        if (!File.Exists(_setupStatePath))
            throw new FileNotFoundException(
                "The installer-owned Central Setup lifecycle state is missing; the Owner claim cannot be reported as completed.",
                _setupStatePath);

        var originalBytes = await ReadSetupStateBytesAsync(writeLease.Stream, cancellationToken).ConfigureAwait(false);
        try
        {
            using var document = JsonDocument.Parse(
                originalBytes,
                new JsonDocumentOptions { MaxDepth = 12, AllowTrailingCommas = false, CommentHandling = JsonCommentHandling.Disallow });
            EnsureUniqueProperties(document.RootElement);
            O46CentralSetupStateDocument.Validate(originalBytes, _installationId);
            var state = JsonNode.Parse(originalBytes) as JsonObject
                ?? throw new InvalidDataException("The Central Setup lifecycle state is not a JSON object.");

            var schemaVersion = ReadInt32(state, "SchemaVersion");
            var setupInstallationId = ParseUuidV7(ReadString(state, "InstallationId"), "InstallationId");
            var setupOperationId = ParseUuidV7(ReadString(state, "SetupOperationId"), "SetupOperationId");
            var status = ReadString(state, "Status");

            if (schemaVersion is not (1 or 2) || setupInstallationId != _installationId)
                throw new InvalidDataException("The Central Setup lifecycle state is not bound to this installation or supported schema.");
            if (schemaVersion == 1 && payloadFingerprint is not null)
                throw new InvalidDataException("The installer-owned lifecycle state must be migrated to schema v2 before a fingerprint-bound Owner receipt can be recorded.");
            if (receiptId != setupOperationId)
                throw new InvalidDataException("The PostgreSQL Owner receipt must equal the installer-owned SetupOperationId.");

            if (state["Receipts"] is not JsonObject receipts)
                throw new InvalidDataException("The Central Setup receipt collection is missing or malformed.");

            if (receipts["OwnerBound"] is JsonObject existingOwner)
            {
                ValidateOwnerReceipt(existingOwner, setupInstallationId, setupOperationId, accountId, receiptId);
                if (status is not ("OwnerBound" or "OrganizationCreated" or "InitialFiscalPeriodCreated" or "Completed" or "RecoveryRequired"))
                    throw new InvalidDataException("The Central Setup lifecycle state conflicts with its existing OwnerBound receipt.");
                if (schemaVersion == 2 && payloadFingerprint is not null)
                {
                    var existingFingerprint = ReadJsonString(existingOwner, "PayloadFingerprint");
                    if (!IsSha256Fingerprint(existingFingerprint) ||
                        !string.Equals(existingFingerprint, payloadFingerprint, StringComparison.OrdinalIgnoreCase))
                        throw new InvalidDataException("The existing OwnerBound receipt belongs to a different IdentityAccess Claim fingerprint.");
                }
                DeleteWriteBackupIfPresent();
                return;
            }

            var recoveryRequired = status == "RecoveryRequired";
            if (!recoveryRequired && (status != "NotStarted" || receipts.Count != 0))
                throw new InvalidDataException("The Central Setup lifecycle cannot advance to OwnerBound from its current or partially populated state.");

            if (recoveryRequired)
            {
                if (schemaVersion != 2 || receipts.Count != 0 ||
                    state["PendingAttempt"] is not JsonObject recoveryAttempt ||
                    ReadJsonString(recoveryAttempt, "ExpectedStage") != "OwnerBound" ||
                    ReadJsonString(recoveryAttempt, "ExpectedOwner") != "IdentityAccess" ||
                    ReadJsonString(recoveryAttempt, "InstallationId") != setupInstallationId.ToString("D") ||
                    ReadJsonString(recoveryAttempt, "SetupOperationId") != setupOperationId.ToString("D") ||
                    ReadJsonString(recoveryAttempt, "Status") != "OutcomeUnknown")
                    throw new InvalidDataException("RecoveryRequired can project an Owner receipt only for the exact persisted OwnerBound OutcomeUnknown attempt.");
                var recoveryCode = ReadJsonString(state, "RecoveryCode");
                if (recoveryCode.Length > 64 || recoveryCode.Any(char.IsControl))
                    throw new InvalidDataException("The Central Setup recovery code is outside its allowed shape.");
            }

            DeleteWriteBackupIfPresent();

            var now = DateTimeOffset.UtcNow.ToString("O", CultureInfo.InvariantCulture);
            var ownerReceipt = new JsonObject
            {
                ["Status"] = "Committed",
                ["InstallationId"] = setupInstallationId.ToString("D"),
                ["SetupOperationId"] = setupOperationId.ToString("D"),
                ["ReceiptId"] = receiptId.ToString("D"),
                ["AccountId"] = accountId.ToString("D"),
                ["CreatedAtUtc"] = now
            };

            if (schemaVersion == 2)
            {
                string fingerprint;
                if (state["PendingAttempt"] is JsonObject pending)
                {
                    if (ReadJsonString(pending, "ExpectedStage") != "OwnerBound" ||
                        ReadJsonString(pending, "InstallationId") != setupInstallationId.ToString("D") ||
                        ReadJsonString(pending, "SetupOperationId") != setupOperationId.ToString("D"))
                        throw new InvalidDataException("The pending Platform attempt does not authorize this Owner receipt projection.");
                    fingerprint = ReadJsonString(pending, "PayloadFingerprint");
                    if (!IsSha256Fingerprint(fingerprint) ||
                        payloadFingerprint is null ||
                        !string.Equals(fingerprint, payloadFingerprint, StringComparison.OrdinalIgnoreCase))
                        throw new InvalidDataException("The IdentityAccess Claim fingerprint does not match the exact pending OwnerBound attempt.");
                    // Keep the Platform version unchanged. The later exact receipt
                    // reconciliation clears this pending attempt and advances Version.
                }
                else
                {
                    fingerprint = payloadFingerprint ??
                        ComputeOwnerProjectionFingerprint(setupInstallationId, setupOperationId, accountId, receiptId);
                    var currentVersion = state["Version"]?.GetValue<long>() ?? 0L;
                    state["Version"] = Math.Max(currentVersion, 2L);
                }

                ownerReceipt["Owner"] = "IdentityAccess";
                ownerReceipt["ModuleReceiptId"] = receiptId.ToString("D");
                ownerReceipt["PayloadFingerprint"] = fingerprint.ToLowerInvariant();
                ownerReceipt["CommittedAtUtc"] = now;
                ownerReceipt["ResourceReferences"] = new JsonObject
                {
                    ["AccountId"] = accountId.ToString("D")
                };
            }

            receipts["OwnerBound"] = ownerReceipt;
            // Do not clear RecoveryRequired here. O-46 proves only the
            // IdentityAccess receipt; Platform must still reconcile the exact
            // module receipt and atomically resolve the recovery snapshot.
            if (!recoveryRequired)
                state["Status"] = "OwnerBound";
            state["UpdatedAtUtc"] = now;

            var serialized = Encoding.UTF8.GetBytes(state.ToJsonString(new JsonSerializerOptions
            {
                WriteIndented = true
            }));
            try
            {
                await CreateWriteBackupAsync(originalBytes, cancellationToken).ConfigureAwait(false);
                try
                {
                    // In-place write-through keeps the original SYSTEM-owned file
                    // object and its exact inherited/protected security descriptor.
                    await WriteExistingStateFileAsync(writeLease.Stream, serialized, cancellationToken).ConfigureAwait(false);
                    if (!await IsOwnerBoundReceiptCommittedUnderLockAsync(accountId, receiptId, writeLease.Stream, CancellationToken.None).ConfigureAwait(false))
                        throw new InvalidDataException("The in-place Central Setup Owner receipt did not pass exact readback validation.");
                    DeleteWriteBackupIfPresent();
                }
                catch
                {
                    try
                    {
                        await WriteExistingStateFileAsync(writeLease.Stream, originalBytes, CancellationToken.None).ConfigureAwait(false);
                        var restoredBytes = await ReadSetupStateBytesAsync(writeLease.Stream, CancellationToken.None).ConfigureAwait(false);
                        try
                        {
                            if (!CryptographicOperations.FixedTimeEquals(restoredBytes, originalBytes))
                                throw new IOException("The original Central Setup state could not be restored byte-for-byte.");
                        }
                        finally
                        {
                            CryptographicOperations.ZeroMemory(restoredBytes);
                        }
                        DeleteWriteBackupIfPresent();
                    }
                    catch (Exception restoreException)
                    {
                        throw new IOException(
                            "The Owner receipt write was interrupted and the protected recovery snapshot was retained for explicit local recovery.",
                            restoreException);
                    }
                    throw;
                }
            }
            finally
            {
                CryptographicOperations.ZeroMemory(serialized);
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(originalBytes);
        }
    }

    private static bool IsSha256Fingerprint(string? value) =>
        value is { Length: 64 } && value.All(Uri.IsHexDigit);

    private static string ComputeOwnerProjectionFingerprint(
        Guid installationId,
        Guid setupOperationId,
        Guid accountId,
        Guid receiptId)
    {
        var canonical = string.Join("|", "MDGSM-O46-OWNER-RECEIPT-PROJECTION-V1",
            installationId.ToString("D"), setupOperationId.ToString("D"),
            accountId.ToString("D"), receiptId.ToString("D"));
        return Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(canonical))).ToLowerInvariant();
    }

    private static string ReadJsonString(JsonObject value, string propertyName) =>
        value[propertyName]?.GetValue<string>()
        ?? throw new InvalidDataException("Central Setup property '" + propertyName + "' is missing.");

    private string GetWriteBackupPath() => _setupStatePath + ".owner-write-backup";

    private async Task<bool> HasValidRecoverySnapshotAsync(Guid receiptId, CancellationToken cancellationToken)
    {
        var backupPath = GetWriteBackupPath();
        if (!File.Exists(backupPath))
            return false;

        var backupBytes = await ReadWriteBackupAsync(cancellationToken).ConfigureAwait(false);
        try
        {
            return IsValidNotStartedSnapshot(backupBytes, receiptId);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(backupBytes);
        }
    }

    private async Task RecoverInterruptedWriteAsync(Guid receiptId, FileStream stateStream, CancellationToken cancellationToken)
    {
        var backupPath = GetWriteBackupPath();
        if (!File.Exists(backupPath))
            return;
        if (!File.Exists(_setupStatePath))
            throw new InvalidDataException("The interrupted Owner receipt backup exists but the SYSTEM-owned Setup state file is missing.");

        var currentBytes = await ReadSetupStateBytesAsync(stateStream, cancellationToken).ConfigureAwait(false);
        try
        {
            if (IsValidBoundStateSnapshot(currentBytes, receiptId))
                return;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(currentBytes);
        }

        var backupBytes = await ReadWriteBackupAsync(cancellationToken).ConfigureAwait(false);
        try
        {
            if (!IsValidNotStartedSnapshot(backupBytes, receiptId))
                throw new InvalidDataException("The interrupted Owner receipt backup is not an exact installer-bound NotStarted state.");

            await WriteExistingStateFileAsync(stateStream, backupBytes, CancellationToken.None).ConfigureAwait(false);
            var restoredBytes = await ReadSetupStateBytesAsync(stateStream, CancellationToken.None).ConfigureAwait(false);
            try
            {
                if (!CryptographicOperations.FixedTimeEquals(restoredBytes, backupBytes))
                    throw new IOException("The interrupted Owner receipt recovery did not restore the exact prior state.");
            }
            finally
            {
                CryptographicOperations.ZeroMemory(restoredBytes);
            }
            DeleteWriteBackupIfPresent();
        }
        finally
        {
            CryptographicOperations.ZeroMemory(backupBytes);
        }
    }

    private async Task<byte[]> ReadSetupStateBytesAsync(FileStream stateStream, CancellationToken cancellationToken) 
    {
        if (!File.Exists(_setupStatePath))
            throw new FileNotFoundException("The Central Setup lifecycle file is missing.", _setupStatePath);
        var attributes = File.GetAttributes(_setupStatePath);
        if ((attributes & (FileAttributes.Directory | FileAttributes.ReparsePoint)) != 0)
            throw new InvalidDataException("Central Setup lifecycle path is not a regular non-reparse file.");

        if (stateStream.Length is <= 0 or > 64 * 1024)
            throw new InvalidDataException("Central Setup lifecycle file is outside its fixed size limit.");
        stateStream.Position = 0;
        using var buffer = new MemoryStream(checked((int)stateStream.Length));
        await stateStream.CopyToAsync(buffer, cancellationToken).ConfigureAwait(false);
        var bytes = buffer.ToArray();
        if (bytes.Length is <= 0 or > 64 * 1024)
        {
            CryptographicOperations.ZeroMemory(bytes);
            throw new InvalidDataException("Central Setup lifecycle file changed size while being read.");
        }
        return bytes;
    }

    private async Task<byte[]> ReadWriteBackupAsync(CancellationToken cancellationToken)
    {
        var backupPath = GetWriteBackupPath();
        var attributes = File.GetAttributes(backupPath);
        if ((attributes & FileAttributes.ReparsePoint) != 0 ||
            (attributes & FileAttributes.Directory) != 0)
            throw new InvalidDataException("The interrupted Owner receipt recovery snapshot is not a regular file.");

        var info = new FileInfo(backupPath);
        if (!info.Exists || info.Length is <= 0 or > MaximumSetupStateBytes)
            throw new InvalidDataException("The interrupted Owner receipt recovery snapshot is missing or outside its fixed size limit.");

        var bytes = await File.ReadAllBytesAsync(backupPath, cancellationToken).ConfigureAwait(false);
        if (bytes.Length is <= 0 or > MaximumSetupStateBytes)
        {
            CryptographicOperations.ZeroMemory(bytes);
            throw new InvalidDataException("The interrupted Owner receipt recovery snapshot changed size while being read.");
        }
        return bytes;
    }

    private bool IsValidBoundStateSnapshot(byte[] bytes, Guid receiptId)
    {
        try
        {
            using var document = JsonDocument.Parse(
                bytes,
                new JsonDocumentOptions { MaxDepth = 8, AllowTrailingCommas = false, CommentHandling = JsonCommentHandling.Disallow });
            EnsureUniqueProperties(document.RootElement);
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object ||
                ReadInt32(root, "SchemaVersion") is not (1 or 2) ||
                ParseUuidV7(ReadString(root, "InstallationId"), "InstallationId") != _installationId ||
                ParseUuidV7(ReadString(root, "SetupOperationId"), "SetupOperationId") != receiptId ||
                !root.TryGetProperty("Receipts", out var receipts) ||
                receipts.ValueKind != JsonValueKind.Object)
                return false;

            var status = ReadString(root, "Status");
            if (status == "NotStarted")
                return !receipts.EnumerateObject().Any();

            if (status is not ("OwnerBound" or "OrganizationCreated" or "InitialFiscalPeriodCreated" or "Completed") ||
                !receipts.TryGetProperty("OwnerBound", out var owner) ||
                owner.ValueKind != JsonValueKind.Object)
                return false;

            return ReadString(owner, "Status") == "Committed" &&
                ParseUuidV7(ReadString(owner, "InstallationId"), "OwnerBound.InstallationId") == _installationId &&
                ParseUuidV7(ReadString(owner, "SetupOperationId"), "OwnerBound.SetupOperationId") == receiptId &&
                ParseUuidV7(ReadString(owner, "ReceiptId"), "OwnerBound.ReceiptId") == receiptId &&
                Guid.TryParseExact(ReadString(owner, "AccountId"), "D", out var accountId) &&
                accountId != Guid.Empty;
        }
        catch (Exception exception) when (exception is JsonException or InvalidDataException or FormatException or ArgumentException)
        {
            return false;
        }
    }

    private bool IsValidNotStartedSnapshot(byte[] bytes, Guid receiptId)
    {
        if (!IsValidBoundStateSnapshot(bytes, receiptId))
            return false;

        try
        {
            using var document = JsonDocument.Parse(
                bytes,
                new JsonDocumentOptions { MaxDepth = 8, AllowTrailingCommas = false, CommentHandling = JsonCommentHandling.Disallow });
            var root = document.RootElement;
            return ReadString(root, "Status") == "NotStarted" &&
                root.GetProperty("Receipts").EnumerateObject().Any() == false;
        }
        catch (Exception exception) when (exception is JsonException or InvalidDataException)
        {
            return false;
        }
    }

    private async Task CreateWriteBackupAsync(byte[] originalBytes, CancellationToken cancellationToken)
    {
        var backupPath = GetWriteBackupPath();
        if (File.Exists(backupPath))
            throw new InvalidDataException("An earlier Owner receipt recovery snapshot must be reconciled before a new write.");
        var temporaryPath = backupPath + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            await using (var stream = new FileStream(temporaryPath, new FileStreamOptions
            {
                Mode = FileMode.CreateNew,
                Access = FileAccess.Write,
                Share = FileShare.None,
                BufferSize = 4096,
                Options = FileOptions.WriteThrough | FileOptions.Asynchronous
            }))
            {
                await stream.WriteAsync(originalBytes, cancellationToken).ConfigureAwait(false);
                await stream.FlushAsync(cancellationToken).ConfigureAwait(false);
                stream.Flush(flushToDisk: true);
            }
            File.Move(temporaryPath, backupPath);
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

    private static async Task WriteExistingStateFileAsync(
        FileStream stateStream,
        byte[] bytes,
        CancellationToken cancellationToken)
    {
        if (bytes.Length is <= 0 or > MaximumSetupStateBytes)
            throw new InvalidDataException("The Central Setup write payload is outside its fixed size limit.");

        cancellationToken.ThrowIfCancellationRequested();
        stateStream.Position = 0;
        stateStream.SetLength(0);
        stateStream.Position = 0;
        // Once the shared locked handle is already open for its write-through
        // update, finish this bounded payload even if the request token cancels.
        // Process termination is handled by the shared protected recovery snapshot.
        await stateStream.WriteAsync(bytes, CancellationToken.None).ConfigureAwait(false);
        await stateStream.FlushAsync(CancellationToken.None).ConfigureAwait(false);
        stateStream.Flush(flushToDisk: true);
    }

    private void DeleteWriteBackupIfPresent()
    {
        var backupPath = GetWriteBackupPath();
        if (!File.Exists(backupPath))
            return;

        var attributes = File.GetAttributes(backupPath);
        if ((attributes & FileAttributes.ReparsePoint) != 0 ||
            (attributes & FileAttributes.Directory) != 0)
            throw new InvalidDataException("The Owner receipt recovery snapshot is not a regular file.");

        var info = new FileInfo(backupPath);
        if (!info.Exists || info.Length is <= 0 or > MaximumSetupStateBytes)
            throw new InvalidDataException("The Owner receipt recovery snapshot is outside its fixed size limit.");

        File.Delete(backupPath);
    }

    private static void ValidateOwnerReceipt(
        JsonObject receipt,
        Guid installationId,
        Guid setupOperationId,
        Guid accountId,
        Guid receiptId)
    {
        if (ReadString(receipt, "Status") != "Committed" ||
            ReadString(receipt, "InstallationId") != installationId.ToString("D") ||
            ReadString(receipt, "SetupOperationId") != setupOperationId.ToString("D") ||
            ReadString(receipt, "AccountId") != accountId.ToString("D") ||
            ReadString(receipt, "ReceiptId") != receiptId.ToString("D") ||
            receiptId != setupOperationId)
        {
            throw new InvalidDataException("The Central Setup OwnerBound receipt conflicts with the committed O-46 Claim result.");
        }
    }

    private static Guid ParseUuidV7(string value, string name)
    {
        if (!UuidV7Pattern.IsMatch(value) ||
            !Guid.TryParseExact(value, "D", out var parsed) ||
            parsed == Guid.Empty)
            throw new InvalidDataException("The Central Setup " + name + " is not a valid RFC 9562 UUIDv7.");
        return parsed;
    }

    private static string ReadString(JsonElement value, string name)
    {
        if (value.ValueKind != JsonValueKind.Object ||
            !value.TryGetProperty(name, out var property) ||
            property.ValueKind != JsonValueKind.String ||
            string.IsNullOrWhiteSpace(property.GetString()))
            throw new InvalidDataException("The Central Setup lifecycle property '" + name + "' is missing or invalid.");
        return property.GetString()!;
    }

    private static int ReadInt32(JsonElement value, string name)
    {
        if (value.ValueKind != JsonValueKind.Object ||
            !value.TryGetProperty(name, out var property) ||
            property.ValueKind != JsonValueKind.Number ||
            !property.TryGetInt32(out var number))
            throw new InvalidDataException("The Central Setup lifecycle property '" + name + "' is missing or invalid.");
        return number;
    }

    private static string ReadString(JsonObject value, string name)
    {
        if (value[name] is not JsonValue jsonValue ||
            !jsonValue.TryGetValue<string>(out var text) ||
            string.IsNullOrWhiteSpace(text))
            throw new InvalidDataException("The Central Setup lifecycle property '" + name + "' is missing or invalid.");
        return text;
    }

    private static int ReadInt32(JsonObject value, string name)
    {
        if (value[name] is not JsonValue jsonValue ||
            !jsonValue.TryGetValue<int>(out var number))
            throw new InvalidDataException("The Central Setup lifecycle property '" + name + "' is missing or invalid.");
        return number;
    }

    private static void EnsureUniqueProperties(JsonElement element)
    {
        if (element.ValueKind == JsonValueKind.Object)
        {
            var names = new HashSet<string>(StringComparer.Ordinal);
            foreach (var property in element.EnumerateObject())
            {
                if (!names.Add(property.Name))
                    throw new InvalidDataException("The Central Setup lifecycle state contains a duplicate JSON property.");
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
