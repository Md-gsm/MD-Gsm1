using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Security.Cryptography;

namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

/// <summary>
/// Monotonic sequence-counter port used by the durable O-46 Journal. The
/// production hardware adapter is a TPM NV counter; a separate software adapter
/// may be used only when the installation has explicitly selected and persisted
/// the rollbackable software assurance profile. Implementations never reset
/// themselves after missing or malformed state.
/// </summary>
public interface IO46MonotonicCounter
{
    Task<ulong> ReadAsync(CancellationToken cancellationToken);
    Task IncrementOnceAsync(CancellationToken cancellationToken);
}

/// <summary>
/// Validates the protected NTFS location used for the O-46 Journal.
/// Test implementations must be clearly marked test-only and must never be
/// registered by the Windows Service host.
/// </summary>
public interface IO46JournalDirectoryPolicy
{
    void ValidateRoot(string directory, Guid installationId);
    void ValidateInheritedChild(string directory);

    // Counter/profile files must retain the exact inherited SYSTEM + product
    // Service-SID boundary. Test-only policies must opt in explicitly.
    void ValidateInheritedFile(string filePath) =>
        throw new NotSupportedException("This Journal policy does not validate inherited file security.");
}

/// <summary>
/// Production NTFS policy: the per-installation Journal folder must be under
/// ProgramData, not a reparse point, have a protected DACL, and contain exactly
/// explicit FullControl ACEs for the product Service SID and SYSTEM. The
/// owner must be SYSTEM or the product Service SID. Child folders must inherit
/// only those two ACEs from the protected root.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class O46WindowsJournalDirectoryPolicy(SecurityIdentifier serviceSid)
    : IO46JournalDirectoryPolicy
{
    private static readonly SecurityIdentifier SystemSid =
        new(WellKnownSidType.LocalSystemSid, null);

    public void ValidateRoot(string directory, Guid installationId)
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("The O-46 Journal directory requires Windows NTFS ACLs.");

        ArgumentNullException.ThrowIfNull(serviceSid);
        if (!serviceSid.Value.StartsWith("S-1-5-80-", StringComparison.Ordinal))
            throw new ArgumentException("The O-46 Journal must be bound to the product Windows Service SID.", nameof(serviceSid));
        if (installationId == Guid.Empty)
            throw new ArgumentException("The O-46 Journal installation identifier is empty.", nameof(installationId));

        var expected = Path.GetFullPath(Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
            "MD-Gsm", "IdentityAccess", "O46", "Journal", installationId.ToString("N")));
        var actual = Path.GetFullPath(directory);
        var driveRoot = Path.GetPathRoot(actual)
            ?? throw new UnauthorizedAccessException("The O-46 Journal path has no volume root.");
        var drive = new DriveInfo(driveRoot);
        if (!string.Equals(drive.DriveFormat, "NTFS", StringComparison.OrdinalIgnoreCase))
            throw new UnauthorizedAccessException("The O-46 durable Journal requires an NTFS volume.");
        if (!string.Equals(actual, expected, StringComparison.OrdinalIgnoreCase))
            throw new UnauthorizedAccessException("The O-46 Journal path is outside the fixed product-owned ProgramData location.");

        EnsureNoReparsePath(actual);
        if (!Directory.Exists(actual))
            throw new DirectoryNotFoundException("The pre-provisioned O-46 Journal directory does not exist.");

        var security = new DirectoryInfo(actual).GetAccessControl(
            AccessControlSections.Access | AccessControlSections.Owner);
        if (!security.AreAccessRulesProtected)
            throw new UnauthorizedAccessException("The O-46 Journal root DACL is not protected from inheritance.");

        var owner = security.GetOwner(typeof(SecurityIdentifier)) as SecurityIdentifier
            ?? throw new UnauthorizedAccessException("The O-46 Journal root owner SID could not be established.");
        if (!owner.Equals(SystemSid) && !owner.Equals(serviceSid))
            throw new UnauthorizedAccessException("The O-46 Journal root owner is outside the Service/SYSTEM boundary.");

        ValidateExactAces(
            security.GetAccessRules(includeExplicit: true, includeInherited: true,
                targetType: typeof(SecurityIdentifier))
                .Cast<FileSystemAccessRule>(),
            requireInherited: false);
    }

    public void ValidateInheritedChild(string directory)
    {
        EnsureNoReparsePath(directory);
        if (!Directory.Exists(directory))
            throw new DirectoryNotFoundException("An O-46 Journal child directory is missing.");

        var security = new DirectoryInfo(directory).GetAccessControl(AccessControlSections.Access);
        if (security.AreAccessRulesProtected)
            throw new UnauthorizedAccessException("An O-46 Journal child directory must inherit the protected root DACL.");

        ValidateExactAces(
            security.GetAccessRules(includeExplicit: true, includeInherited: true,
                targetType: typeof(SecurityIdentifier))
                .Cast<FileSystemAccessRule>(),
            requireInherited: true);
    }

    public void ValidateInheritedFile(string filePath)
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("The O-46 Journal file policy requires Windows NTFS ACLs.");

        var fullPath = Path.GetFullPath(filePath ?? throw new ArgumentNullException(nameof(filePath)));
        var parent = Path.GetDirectoryName(fullPath)
            ?? throw new UnauthorizedAccessException("The O-46 Journal file has no parent directory.");
        if (!Guid.TryParseExact(Path.GetFileName(parent), "N", out var installationId) ||
            installationId == Guid.Empty)
        {
            throw new UnauthorizedAccessException("An O-46 Journal data file must be directly beneath its InstallationId directory.");
        }

        // Re-run the complete root/ancestor check for each file operation.
        ValidateRoot(parent, installationId);

        FileAttributes attributes;
        try
        {
            attributes = File.GetAttributes(fullPath);
        }
        catch (FileNotFoundException)
        {
            throw new FileNotFoundException("An O-46 Journal file is missing.", fullPath);
        }

        if ((attributes & (FileAttributes.Directory | FileAttributes.ReparsePoint)) != 0)
            throw new UnauthorizedAccessException("An O-46 Journal data file must be a regular, non-reparse NTFS file.");

        var security = new FileInfo(fullPath).GetAccessControl(
            AccessControlSections.Access | AccessControlSections.Owner);
        if (security.AreAccessRulesProtected)
            throw new UnauthorizedAccessException("An O-46 Journal data file must inherit its protected parent DACL.");

        var owner = security.GetOwner(typeof(SecurityIdentifier)) as SecurityIdentifier
            ?? throw new UnauthorizedAccessException("The O-46 Journal file owner SID could not be established.");
        // A service process running as LocalService may become the NTFS owner
        // of a counter file atomically published by that process. The exact
        // inherited DACL below remains the actual data-access boundary.
        var localServiceSid = new SecurityIdentifier(WellKnownSidType.LocalServiceSid, null);
        if (!owner.Equals(SystemSid) && !owner.Equals(serviceSid) && !owner.Equals(localServiceSid))
            throw new UnauthorizedAccessException("The O-46 Journal file owner is outside the Setup/Service identity boundary.");

        var entries = security.GetAccessRules(includeExplicit: true, includeInherited: true,
            targetType: typeof(SecurityIdentifier))
            .Cast<FileSystemAccessRule>()
            .ToArray();
        if (entries.Length != 2)
            throw new UnauthorizedAccessException("An O-46 Journal file must contain exactly two inherited SYSTEM/Service ACEs.");

        var serviceCount = 0;
        var systemCount = 0;
        foreach (var rule in entries)
        {
            if (!rule.IsInherited ||
                rule.AccessControlType != AccessControlType.Allow ||
                rule.FileSystemRights != FileSystemRights.FullControl ||
                rule.InheritanceFlags != InheritanceFlags.None ||
                rule.PropagationFlags != PropagationFlags.None ||
                rule.IdentityReference is not SecurityIdentifier sid)
            {
                throw new UnauthorizedAccessException("An O-46 Journal file contains an unexpected ACE or explicit permission.");
            }

            if (sid.Equals(SystemSid)) systemCount++;
            else if (sid.Equals(serviceSid)) serviceCount++;
            else throw new UnauthorizedAccessException("An O-46 Journal file grants access to an unexpected SID.");
        }

        if (systemCount != 1 || serviceCount != 1)
            throw new UnauthorizedAccessException("An O-46 Journal file must inherit exactly one SYSTEM and one product Service SID ACE.");
    }

    private void ValidateExactAces(IEnumerable<FileSystemAccessRule> rules, bool requireInherited)
    {
        var entries = rules.ToArray();
        if (entries.Length != 2)
            throw new UnauthorizedAccessException("The O-46 Journal DACL must contain exactly two Service/SYSTEM ACEs.");

        var serviceCount = 0;
        var systemCount = 0;
        foreach (var rule in entries)
        {
            if (rule.AccessControlType != AccessControlType.Allow ||
                rule.FileSystemRights != FileSystemRights.FullControl ||
                rule.PropagationFlags != PropagationFlags.None ||
                rule.IsInherited != requireInherited)
            {
                throw new UnauthorizedAccessException("The O-46 Journal DACL contains an unexpected ACE type, rights, inheritance or propagation.");
            }

            if (rule.IdentityReference is not SecurityIdentifier sid)
                throw new UnauthorizedAccessException("The O-46 Journal ACL contains a non-SID identity.");

            if (sid.Equals(serviceSid))
            {
                serviceCount++;
                if (!requireInherited &&
                    rule.InheritanceFlags != (InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit))
                    throw new UnauthorizedAccessException("The O-46 Service SID ACE must inherit to files and child directories.");
            }
            else if (sid.Equals(SystemSid))
            {
                systemCount++;
                if (!requireInherited &&
                    rule.InheritanceFlags != (InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit))
                    throw new UnauthorizedAccessException("The O-46 SYSTEM ACE must inherit to files and child directories.");
            }
            else
            {
                throw new UnauthorizedAccessException("The O-46 Journal DACL grants access to a SID outside the Service/SYSTEM boundary.");
            }
        }

        if (serviceCount != 1 || systemCount != 1)
            throw new UnauthorizedAccessException("The O-46 Journal DACL must contain one Service SID and one SYSTEM ACE.");
    }

    private static void EnsureNoReparsePath(string path)
    {
        var current = new DirectoryInfo(Path.GetFullPath(path));
        while (current is not null)
        {
            if (current.Exists && (current.Attributes & FileAttributes.ReparsePoint) != 0)
                throw new UnauthorizedAccessException("The O-46 Journal path contains a reparse-point directory.");
            current = current.Parent;
        }
    }
}

public sealed record O46DurableJournalSnapshot(
    O46JournalRecoverySnapshot Recovery,
    O46DecodedJournalRecord? PreparedRecord,
    O46DecodedJournalRecord? LatestCommittedRecord = null);

/// <summary>
/// The TPM increment command may have completed but its acknowledgement or
/// subsequent NV read was unavailable. The caller must not issue a new
/// transition; it must re-read/classify the same PREPARED record.
/// </summary>
public sealed class O46TpmCounterOutcomeUnknownException(string message, Exception? inner = null)
    : InvalidOperationException(message, inner);

/// <summary>
/// Durable per-installation PREPARED/COMMITTED Journal file store. It requires
/// a pre-provisioned NTFS directory with the exact Service/SYSTEM DACL and an
/// externally reviewed TPM NV counter adapter. It never creates or resets TPM
/// material and it never repairs partial/corrupt state.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class O46DurableJournalFileStore : IAsyncDisposable
{
    public const string GenesisPreviousHash = O46JournalConstants.GenesisPreviousHash;

    private const uint MoveFileWriteThrough = 0x00000008;
    private static readonly TimeSpan LockTimeout = TimeSpan.FromSeconds(15);
    private static readonly TimeSpan LockRetryDelay = TimeSpan.FromMilliseconds(50);

    private readonly string _rootDirectory;
    private readonly string _committedDirectory;
    private readonly string _preparedDirectory;
    private readonly string _preparedFile;
    private readonly string _lockFile;
    private readonly Guid _installationId;
    private readonly O46JournalRecordCodec _codec;
    private readonly IO46MonotonicCounter _counter;
    private readonly IO46JournalDirectoryPolicy _directoryPolicy;
    private int _disposed;

    public O46DurableJournalFileStore(
        string installationDirectory,
        Guid installationId,
        O46JournalRecordCodec codec,
        IO46MonotonicCounter counter,
        IO46JournalDirectoryPolicy directoryPolicy)
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("The O-46 durable Journal store uses Windows NTFS write-through publication.");

        if (string.IsNullOrWhiteSpace(installationDirectory))
            throw new ArgumentException("The O-46 Journal directory is required.", nameof(installationDirectory));
        if (installationId == Guid.Empty)
            throw new ArgumentException("The O-46 InstallationId is required.", nameof(installationId));

        _installationId = installationId;
        _codec = codec ?? throw new ArgumentNullException(nameof(codec));
        _counter = counter ?? throw new ArgumentNullException(nameof(counter));
        _directoryPolicy = directoryPolicy ?? throw new ArgumentNullException(nameof(directoryPolicy));
        _rootDirectory = Path.GetFullPath(installationDirectory);
        _directoryPolicy.ValidateRoot(_rootDirectory, _installationId);

        _committedDirectory = Path.Combine(_rootDirectory, "committed");
        _preparedDirectory = Path.Combine(_rootDirectory, "prepared");
        _preparedFile = Path.Combine(_preparedDirectory, "pending.jrn");
        _lockFile = Path.Combine(_rootDirectory, "journal.lock");

        Directory.CreateDirectory(_committedDirectory);
        Directory.CreateDirectory(_preparedDirectory);
        _directoryPolicy.ValidateInheritedChild(_committedDirectory);
        _directoryPolicy.ValidateInheritedChild(_preparedDirectory);
    }

    /// <summary>
    /// Creates the sequence-zero committed genesis record only when the
    /// authoritative pre-provisioned TPM counter is already zero. NV index
    /// creation/initialization is deliberately outside this implementation.
    /// </summary>
    public async Task<O46JournalRecord> CreateGenesisAsync(
        O46ProtectedJournalRecord genesisRecord,
        CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(genesisRecord);
        await using var journalLock = await AcquireLockAsync(cancellationToken);

        var records = LoadCommittedRecords();
        var prepared = LoadPreparedRecord();
        if (records.Count != 0 || prepared is not null ||
            Directory.EnumerateFileSystemEntries(_committedDirectory).Any() ||
            Directory.EnumerateFileSystemEntries(_preparedDirectory).Any())
            throw new InvalidOperationException("The O-46 Journal is not empty; genesis cannot be recreated or repaired.");

        if (await _counter.ReadAsync(cancellationToken) != 0)
            throw new InvalidOperationException("The TPM NV counter is not at zero; O-46 Journal genesis cannot be recreated.");

        var metadata = genesisRecord.Metadata;
        if (metadata.InstallationId != _installationId ||
            metadata.Sequence != 0 ||
            metadata.State != O46JournalRecordState.Committed ||
            metadata.PreviousRecordHash != GenesisPreviousHash)
            throw new InvalidDataException("The O-46 genesis record does not match the fixed InstallationId, sequence, state or genesis hash.");

        var decodedGenesis = _codec.Unprotect(genesisRecord);
        if (decodedGenesis.Payload.Phase != O46BootstrapJournalPhase.PreparedForIssue ||
            decodedGenesis.Payload.ReceiptId is not null)
        {
            throw new InvalidDataException(
                "The O-46 genesis payload must be a fresh PreparedForIssue operation without a Claim receipt.");
        }

        var path = GetCommittedPath(0);
        WriteRecordAtomicallyAndVerify(genesisRecord, path);
        var verified = ReadProtectedRecord(path);
        return _codec.Unprotect(verified).Metadata;
    }

    /// <summary>
    /// Publishes one exact pending transition only after confirming that the
    /// TPM counter equals the latest COMMITTED sequence and there is no other
    /// pending record. The PREPARED file is flushed, atomically moved on the
    /// same volume, reopened and cryptographically verified before return.
    /// </summary>
    public async Task<O46JournalRecord> PublishPreparedAsync(
        O46ProtectedJournalRecord preparedRecord,
        CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(preparedRecord);
        await using var journalLock = await AcquireLockAsync(cancellationToken);

        var snapshot = await LoadSnapshotCoreAsync(cancellationToken);
        var decision = O46JournalRecoveryClassifier.Classify(snapshot.Recovery);
        if (decision.Disposition != O46JournalRecoveryDisposition.Healthy)
            throw new InvalidDataException("The O-46 Journal is not healthy; a new PREPARED transition is blocked.");

        var latest = snapshot.Recovery.CommittedRecords
            .OrderBy(x => x.Sequence)
            .LastOrDefault();
        if (latest is null || snapshot.PreparedRecord is not null)
            throw new InvalidOperationException("The O-46 Journal has no committed anchor or already has a pending transition.");

        var counter = snapshot.Recovery.AuthoritativeTpmCounter;
        if (counter != (ulong)latest.Sequence)
            throw new InvalidOperationException("The authoritative TPM counter does not match the latest COMMITTED Journal record.");

        var metadata = preparedRecord.Metadata;
        if (latest.Sequence == long.MaxValue ||
            metadata.InstallationId != _installationId ||
            metadata.Sequence != latest.Sequence + 1 ||
            metadata.State != O46JournalRecordState.Prepared ||
            !string.Equals(metadata.PreviousRecordHash, latest.RecordHash, StringComparison.Ordinal) ||
            metadata.SetupOperationId != latest.SetupOperationId)
            throw new InvalidDataException("The PREPARED record does not exactly extend the latest COMMITTED record for the same operation.");

        var decodedNext = _codec.Unprotect(preparedRecord);
        var decodedPrevious = _codec.Unprotect(
            ReadProtectedRecord(GetCommittedPath(latest.Sequence)));
        ValidateBusinessTransition(decodedPrevious.Payload, decodedNext.Payload);

        if (File.Exists(_preparedFile))
            throw new InvalidOperationException("An O-46 PREPARED record already exists; no second pending transition is permitted.");

        WriteRecordAtomicallyAndVerify(preparedRecord, _preparedFile);
        var readBack = ReadProtectedRecord(_preparedFile);
        return _codec.Unprotect(readBack).Metadata;
    }

    /// <summary>
    /// Issues one TPM NV increment for the already authenticated pending
    /// transition. If the command response is lost, the authoritative counter
    /// is read before returning; the increment is never blindly repeated.
    /// The caller must call FinalizePreparedAsync only when the returned
    /// disposition is FinalizeExactPreparedRecord.
    /// </summary>
    public async Task<O46JournalRecoveryDecision> IncrementPendingCounterOnceAsync(
        CancellationToken cancellationToken = default)
    {
        await using var journalLock = await AcquireLockAsync(cancellationToken);

        var snapshot = await LoadSnapshotCoreAsync(cancellationToken);
        var before = O46JournalRecoveryClassifier.Classify(snapshot.Recovery);
        if (before.Disposition != O46JournalRecoveryDisposition.RetryExactPendingTransition ||
            before.PendingSequence is null ||
            snapshot.PreparedRecord is null ||
            snapshot.PreparedRecord.Metadata.Sequence != before.PendingSequence.Value)
        {
            throw new InvalidDataException("The O-46 Journal does not contain one exact pending transition eligible for a TPM increment.");
        }

        Exception? incrementFailure = null;
        try
        {
            await _counter.IncrementOnceAsync(cancellationToken);
        }
        catch (Exception exception)
        {
            // A TPM command response may be lost after the NV counter advances.
            // Always read the authoritative counter before deciding whether a
            // retry is safe. Never submit the increment twice in this method.
            incrementFailure = exception;
        }

        ulong authoritativeCounter;
        try
        {
            authoritativeCounter = await _counter.ReadAsync(CancellationToken.None);
        }
        catch (Exception readException)
        {
            throw new O46TpmCounterOutcomeUnknownException(
                "The O-46 TPM increment outcome is unknown because the authoritative NV counter could not be read. Do not retry with a new transition.",
                incrementFailure is null
                    ? readException
                    : new AggregateException(incrementFailure, readException));
        }

        var after = O46JournalRecoveryClassifier.Classify(
            snapshot.Recovery with { AuthoritativeTpmCounter = authoritativeCounter });

        if (after.Disposition is O46JournalRecoveryDisposition.FinalizeExactPreparedRecord
            or O46JournalRecoveryDisposition.RetryExactPendingTransition)
        {
            return after;
        }

        throw new InvalidDataException(
            "The authoritative TPM counter and exact PREPARED record are inconsistent; O-46 remains blocked.");
    }

    /// <summary>
    /// Finalizes only the already persisted PREPARED payload after the
    /// authoritative counter proves that its sequence has been incremented.
    /// It re-authenticates the same immutable plaintext under COMMITTED state,
    /// publishes and verifies the new COMMITTED file, and only then removes the
    /// pending file. The previous COMMITTED file is never overwritten.
    /// </summary>
    public async Task<O46JournalRecord> FinalizePreparedAsync(
        CancellationToken cancellationToken = default)
    {
        await using var journalLock = await AcquireLockAsync(cancellationToken);

        var preparedProtected = LoadPreparedRecord()
            ?? throw new InvalidOperationException("No O-46 PREPARED record exists to finalize.");
        var prepared = _codec.Unprotect(preparedProtected);
        var metadata = prepared.Metadata;

        if (metadata.InstallationId != _installationId)
            throw new InvalidDataException("The pending O-46 record belongs to a different installation.");

        var snapshot = await LoadSnapshotCoreAsync(cancellationToken);
        var latest = snapshot.Recovery.CommittedRecords
            .OrderBy(x => x.Sequence)
            .LastOrDefault();

        // Idempotent cleanup path: COMMITTED may have been fully published and
        // read-back verified before the previous process failed to remove the
        // matching PREPARED file. Never re-encrypt or replace that COMMITTED file.
        if (latest is not null && latest.Sequence == metadata.Sequence)
        {
            var existingPath = GetCommittedPath(metadata.Sequence);
            var existing = _codec.Unprotect(ReadProtectedRecord(existingPath));
            if (existing.Metadata.State != O46JournalRecordState.Committed ||
                existing.Metadata.InstallationId != metadata.InstallationId ||
                existing.Metadata.SetupOperationId != metadata.SetupOperationId ||
                !string.Equals(existing.Metadata.PreviousRecordHash, metadata.PreviousRecordHash, StringComparison.Ordinal) ||
                !string.Equals(existing.Metadata.RequestFingerprint, metadata.RequestFingerprint, StringComparison.Ordinal) ||
                !PayloadsMatch(existing.Payload, prepared.Payload) ||
                snapshot.Recovery.AuthoritativeTpmCounter != (ulong)metadata.Sequence)
            {
                throw new InvalidDataException("The existing COMMITTED record is not an exact match for the pending PREPARED bytes.");
            }

            try
            {
                if (File.Exists(_preparedFile))
                    File.Delete(_preparedFile);
            }
            catch (IOException)
            {
                throw new IOException("The exact COMMITTED record is valid, but the stale PREPARED file could not be removed.");
            }
            catch (UnauthorizedAccessException)
            {
                throw new UnauthorizedAccessException("The exact COMMITTED record is valid, but the stale PREPARED file could not be removed.");
            }

            return existing.Metadata;
        }

        var decision = O46JournalRecoveryClassifier.Classify(snapshot.Recovery);
        if (decision.Disposition != O46JournalRecoveryDisposition.FinalizeExactPreparedRecord ||
            decision.PendingSequence != metadata.Sequence ||
            snapshot.PreparedRecord is null)
        {
            throw new InvalidDataException("The TPM counter and PREPARED Journal do not authorize exact finalization.");
        }

        var committed = _codec.Protect(
            metadata.Sequence,
            O46JournalRecordState.Committed,
            metadata.PreviousRecordHash,
            prepared.Payload);

        if (committed.Metadata.InstallationId != metadata.InstallationId ||
            committed.Metadata.SetupOperationId != metadata.SetupOperationId ||
            !string.Equals(committed.Metadata.RequestFingerprint, metadata.RequestFingerprint, StringComparison.Ordinal))
        {
            throw new CryptographicException("The COMMITTED Journal record no longer matches the exact PREPARED payload.");
        }

        var path = GetCommittedPath(metadata.Sequence);
        if (File.Exists(path))
        {
            throw new InvalidDataException("A COMMITTED record already occupies the pending Journal sequence but was not an exact finalized state.");
        }

        WriteRecordAtomicallyAndVerify(committed, path);
        var verifiedCommitted = _codec.Unprotect(ReadProtectedRecord(path));
        if (!PayloadsMatch(verifiedCommitted.Payload, prepared.Payload) ||
            verifiedCommitted.Metadata.SetupOperationId != metadata.SetupOperationId ||
            verifiedCommitted.Metadata.Sequence != metadata.Sequence ||
            verifiedCommitted.Metadata.State != O46JournalRecordState.Committed)
        {
            throw new CryptographicException("The new COMMITTED Journal file failed exact payload read-back verification.");
        }

        // If deletion fails, the next read will fail closed rather than treating
        // two state variants as healthy. The exact duplicate can be cleaned only
        // by this same method after its metadata and plaintext have been verified.
        try
        {
            File.Delete(_preparedFile);
        }
        catch (IOException)
        {
            throw new IOException("The new COMMITTED Journal record is verified, but PREPARED cleanup failed.");
        }
        catch (UnauthorizedAccessException)
        {
            throw new UnauthorizedAccessException("The new COMMITTED Journal record is verified, but PREPARED cleanup failed.");
        }

        return verifiedCommitted.Metadata;
    }

    public async Task<O46DurableJournalSnapshot> ReadSnapshotAsync(
        CancellationToken cancellationToken = default)
    {
        await using var journalLock = await AcquireLockAsync(cancellationToken);
        return await LoadSnapshotCoreAsync(cancellationToken);
    }

    private async Task<O46DurableJournalSnapshot> LoadSnapshotCoreAsync(CancellationToken cancellationToken)
    {
        var committed = LoadCommittedRecords();
        var prepared = LoadPreparedRecord();

        var counter = await _counter.ReadAsync(cancellationToken);
        var decodedCommitted = committed.Select(x => _codec.Unprotect(x)).OrderBy(x => x.Metadata.Sequence).ToArray();
        var decodedPrepared = prepared is null ? null : _codec.Unprotect(prepared);

        if (decodedCommitted.Length > 0)
        {
            if (decodedCommitted[0].Payload.Phase != O46BootstrapJournalPhase.PreparedForIssue ||
                decodedCommitted[0].Payload.ReceiptId is not null)
            {
                throw new InvalidDataException(
                    "The authenticated O-46 Genesis payload is not a fresh PreparedForIssue operation.");
            }

            for (var index = 1; index < decodedCommitted.Length; index++)
            {
                ValidateBusinessTransition(
                    decodedCommitted[index - 1].Payload,
                    decodedCommitted[index].Payload);
            }
        }

        // Recover only the harmless case where COMMITTED was already fully
        // published and verified but deletion of the identical PREPARED source
        // was interrupted. The same TPM sequence and byte-identical plaintext
        // are mandatory; every other mismatch remains a classifier Blocked state.
        if (decodedPrepared is not null && decodedCommitted.Length > 0)
        {
            var latest = decodedCommitted[^1];
            if (decodedPrepared.Metadata.Sequence == latest.Metadata.Sequence &&
                counter == (ulong)latest.Metadata.Sequence &&
                decodedPrepared.Metadata.SetupOperationId == latest.Metadata.SetupOperationId &&
                string.Equals(decodedPrepared.Metadata.PreviousRecordHash,
                    latest.Metadata.PreviousRecordHash, StringComparison.Ordinal) &&
                PayloadsMatch(decodedPrepared.Payload, latest.Payload))
            {
                File.Delete(_preparedFile);
                decodedPrepared = null;
                prepared = null;
            }
            else
            {
                // A non-duplicate PREPARED record must be the one legal next
                // business transition, including the narrowly-scoped reissue
                // case. Authenticate and validate it before any caller can
                // request a TPM increment.
                ValidateBusinessTransition(latest.Payload, decodedPrepared.Payload);
            }
        }

        var recovery = new O46JournalRecoverySnapshot(
            _installationId,
            counter,
            decodedCommitted.Select(x => x.Metadata).ToArray(),
            decodedPrepared is null ? Array.Empty<O46JournalRecord>() : [decodedPrepared.Metadata]);

        return new O46DurableJournalSnapshot(
            recovery,
            decodedPrepared,
            decodedCommitted.LastOrDefault());
    }

    private IReadOnlyList<O46ProtectedJournalRecord> LoadCommittedRecords()
    {
        var entries = Directory.EnumerateFileSystemEntries(_committedDirectory, "*", SearchOption.TopDirectoryOnly).ToArray();
        var records = new List<O46ProtectedJournalRecord>(entries.Length);
        foreach (var file in entries)
        {
            EnsureRegularFile(file);
            var name = Path.GetFileName(file);
            if (!TryParseCommittedFileName(name, out var sequence))
                throw new InvalidDataException("The O-46 committed Journal directory contains an unexpected file name.");

            var record = ReadProtectedRecord(file);
            if (record.Metadata.InstallationId != _installationId ||
                record.Metadata.Sequence != sequence ||
                record.Metadata.State != O46JournalRecordState.Committed)
                throw new InvalidDataException("An O-46 committed Journal file does not match its filename or immutable state.");

            records.Add(record);
        }

        return records.OrderBy(x => x.Metadata.Sequence).ToArray();
    }

    private O46ProtectedJournalRecord? LoadPreparedRecord()
    {
        var entries = Directory.EnumerateFileSystemEntries(
            _preparedDirectory, "*", SearchOption.TopDirectoryOnly).ToArray();
        if (entries.Length == 0)
            return null;

        if (entries.Length != 1 ||
            !string.Equals(
                Path.GetFullPath(entries[0]),
                Path.GetFullPath(_preparedFile),
                StringComparison.OrdinalIgnoreCase) ||
            !File.Exists(_preparedFile))
        {
            throw new InvalidDataException("The O-46 PREPARED directory contains an unexpected filesystem entry.");
        }

        EnsureRegularFile(_preparedFile);
        var record = ReadProtectedRecord(_preparedFile);
        if (record.Metadata.InstallationId != _installationId ||
            record.Metadata.State != O46JournalRecordState.Prepared)
            throw new InvalidDataException("The O-46 pending Journal file has an invalid InstallationId or state.");

        return record;
    }

    private O46ProtectedJournalRecord ReadProtectedRecord(string path)
    {
        EnsureRegularFile(path);
        var length = new FileInfo(path).Length;
        if (length is < 1 or > 5 * 1024 * 1024)
            throw new InvalidDataException("The O-46 Journal file length is outside the fixed limit.");

        var bytes = File.ReadAllBytes(path);
        try
        {
            return _codec.DeserializeProtectedRecord(bytes);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(bytes);
        }
    }

    private void WriteRecordAtomicallyAndVerify(O46ProtectedJournalRecord record, string destination)
    {
        var directory = Path.GetDirectoryName(destination)
            ?? throw new InvalidOperationException("The O-46 Journal destination has no parent directory.");
        if (!Directory.Exists(directory))
            throw new DirectoryNotFoundException("The O-46 Journal destination directory is missing.");

        var serialized = _codec.SerializeProtectedRecord(record);
        var temporary = Path.Combine(directory,
            "." + Path.GetFileName(destination) + "." + Guid.NewGuid().ToString("N") + ".tmp");
        try
        {
            using (var stream = new FileStream(
                temporary,
                FileMode.CreateNew,
                FileAccess.Write,
                FileShare.None,
                bufferSize: 64 * 1024,
                options: FileOptions.WriteThrough))
            {
                stream.Write(serialized, 0, serialized.Length);
                stream.Flush(flushToDisk: true);
            }

            if (!MoveFileEx(temporary, destination, MoveFileWriteThrough))
                throw new Win32Exception(Marshal.GetLastWin32Error(),
                    "The O-46 Journal atomic same-volume publication failed.");

            var readBackBytes = File.ReadAllBytes(destination);
            try
            {
                if (!CryptographicOperations.FixedTimeEquals(serialized, readBackBytes))
                    throw new CryptographicException("The O-46 Journal read-back bytes differ from the published record.");

                var decoded = _codec.DeserializeProtectedRecord(readBackBytes);
                var verified = _codec.Unprotect(decoded);
                if (verified.Metadata.RecordHash != record.Metadata.RecordHash ||
                    verified.Metadata.Sequence != record.Metadata.Sequence ||
                    verified.Metadata.State != record.Metadata.State)
                    throw new CryptographicException("The O-46 Journal read-back metadata differs from the intended record.");
            }
            finally
            {
                CryptographicOperations.ZeroMemory(readBackBytes);
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(serialized);
            if (File.Exists(temporary))
                File.Delete(temporary);
        }
    }

    private string GetCommittedPath(long sequence) =>
        Path.Combine(_committedDirectory, "record-" + sequence.ToString("D20", System.Globalization.CultureInfo.InvariantCulture) + ".jrn");

    private static bool TryParseCommittedFileName(string name, out long sequence)
    {
        sequence = default;
        const string prefix = "record-";
        const string suffix = ".jrn";
        if (!name.StartsWith(prefix, StringComparison.Ordinal) ||
            !name.EndsWith(suffix, StringComparison.Ordinal))
            return false;

        var number = name[prefix.Length..^suffix.Length];
        return number.Length == 20 &&
            long.TryParse(number, System.Globalization.NumberStyles.None,
                System.Globalization.CultureInfo.InvariantCulture, out sequence) &&
            sequence >= 0;
    }

    private async Task<FileStream> AcquireLockAsync(CancellationToken cancellationToken)
    {
        ObjectDisposedException.ThrowIf(Volatile.Read(ref _disposed) != 0, this);
        _directoryPolicy.ValidateRoot(_rootDirectory, _installationId);
        _directoryPolicy.ValidateInheritedChild(_committedDirectory);
        _directoryPolicy.ValidateInheritedChild(_preparedDirectory);
        EnsureDirectoryAndAncestorsNoReparse(_rootDirectory);
        if (File.Exists(_lockFile))
            EnsureRegularFile(_lockFile);

        var stopwatch = Stopwatch.StartNew();
        while (true)
        {
            cancellationToken.ThrowIfCancellationRequested();
            try
            {
                EnsureDirectoryAndAncestorsNoReparse(_rootDirectory);
                return new FileStream(
                    _lockFile,
                    FileMode.OpenOrCreate,
                    FileAccess.ReadWrite,
                    FileShare.None,
                    bufferSize: 1,
                    options: FileOptions.WriteThrough);
            }
            catch (IOException) when (stopwatch.Elapsed < LockTimeout)
            {
                await Task.Delay(LockRetryDelay, cancellationToken);
            }

            if (stopwatch.Elapsed >= LockTimeout)
                throw new TimeoutException("The O-46 Journal cross-process writer lock could not be acquired within the fixed timeout.");
        }
    }

    private static void ValidateBusinessTransition(
        O46JournalPayload previous,
        O46JournalPayload next)
    {
        ArgumentNullException.ThrowIfNull(previous);
        ArgumentNullException.ThrowIfNull(next);

        var coldRecoveryServiceRebind =
            previous.Phase == O46BootstrapJournalPhase.PreparedForClaim &&
            next.Phase is (O46BootstrapJournalPhase.PreparedForIssue or O46BootstrapJournalPhase.Claimed) &&
            previous.ClientBinding.ServiceInstanceId != next.ClientBinding.ServiceInstanceId &&
            previous.ClientBinding.IsSameWindowsLogonSession(next.ClientBinding);

        var sameOwnerOperation =
            previous.InstallationId == next.InstallationId &&
            previous.SetupOperationId == next.SetupOperationId &&
            previous.AccountId == next.AccountId &&
            string.Equals(previous.ContractVersion, next.ContractVersion, StringComparison.Ordinal) &&
            string.Equals(previous.Purpose, next.Purpose, StringComparison.Ordinal) &&
            string.Equals(previous.ClaimRequestFingerprint, next.ClaimRequestFingerprint, StringComparison.Ordinal) &&
            string.Equals(previous.Username, next.Username, StringComparison.Ordinal) &&
            string.Equals(previous.PasswordHash, next.PasswordHash, StringComparison.Ordinal) &&
            previous.PasswordHashVersion == next.PasswordHashVersion &&
            string.Equals(previous.DisplayName, next.DisplayName, StringComparison.Ordinal) &&
            string.Equals(previous.PhoneE164, next.PhoneE164, StringComparison.Ordinal) &&
            string.Equals(previous.LegacyEmail, next.LegacyEmail, StringComparison.Ordinal) &&
            (previous.ClientBinding == next.ClientBinding || coldRecoveryServiceRebind);

        if (!sameOwnerOperation)
            throw new InvalidDataException(
                "An O-46 Journal transition attempted to change immutable installation, setup operation, owner, credential, profile, claim fingerprint or Windows-session data.");

        var sameChallengeAttempt =
            previous.ChallengeRequestId == next.ChallengeRequestId &&
            previous.ChallengeId == next.ChallengeId &&
            string.Equals(previous.IssueRequestFingerprint, next.IssueRequestFingerprint, StringComparison.Ordinal);

        var reissuesLostChallenge =
            (previous.Phase is O46BootstrapJournalPhase.PreparedForIssue or O46BootstrapJournalPhase.Issued or O46BootstrapJournalPhase.PreparedForClaim) &&
            next.Phase == O46BootstrapJournalPhase.PreparedForIssue &&
            previous.ReceiptId is null &&
            next.ReceiptId is null &&
            previous.ChallengeRequestId != next.ChallengeRequestId &&
            previous.ChallengeId != next.ChallengeId &&
            !string.Equals(previous.IssueRequestFingerprint, next.IssueRequestFingerprint, StringComparison.Ordinal);

        if (!sameChallengeAttempt && !reissuesLostChallenge)
            throw new InvalidDataException(
                "An O-46 Journal transition changed challenge identifiers outside the one permitted lost-challenge reissue path.");

        var regularPhaseTransition = (previous.Phase, next.Phase) switch
        {
            (O46BootstrapJournalPhase.PreparedForIssue, O46BootstrapJournalPhase.Issued) => true,
            (O46BootstrapJournalPhase.Issued, O46BootstrapJournalPhase.PreparedForClaim) => true,
            (O46BootstrapJournalPhase.PreparedForClaim, O46BootstrapJournalPhase.Claimed) => true,
            _ => false
        };
        var validPhaseTransition = reissuesLostChallenge ||
            (sameChallengeAttempt && regularPhaseTransition);

        if (!validPhaseTransition)
            throw new InvalidDataException(
                $"The O-46 business phase transition '{previous.Phase}' -> '{next.Phase}' is not permitted.");
    }

    private static bool PayloadsMatch(O46JournalPayload left, O46JournalPayload right)
    {
        var leftBytes = System.Text.Json.JsonSerializer.SerializeToUtf8Bytes(left);
        var rightBytes = System.Text.Json.JsonSerializer.SerializeToUtf8Bytes(right);
        try
        {
            return CryptographicOperations.FixedTimeEquals(leftBytes, rightBytes);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(leftBytes);
            CryptographicOperations.ZeroMemory(rightBytes);
        }
    }

    private static void EnsureDirectoryAndAncestorsNoReparse(string directory)
    {
        var current = new DirectoryInfo(directory);
        while (current is not null)
        {
            if (current.Exists && (current.Attributes & FileAttributes.ReparsePoint) != 0)
                throw new UnauthorizedAccessException("The O-46 Journal path contains a reparse-point directory.");
            current = current.Parent;
        }
    }

    private static void EnsureRegularFile(string path)
    {
        var attributes = File.GetAttributes(path);
        if ((attributes & FileAttributes.Directory) != 0 ||
            (attributes & FileAttributes.ReparsePoint) != 0)
            throw new UnauthorizedAccessException("The O-46 Journal entry is not a regular file.");
    }

    public ValueTask DisposeAsync()
    {
        Interlocked.Exchange(ref _disposed, 1);
        return ValueTask.CompletedTask;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true,
        EntryPoint = "MoveFileExW")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool MoveFileEx(
        string existingFileName,
        string newFileName,
        uint flags);
}
