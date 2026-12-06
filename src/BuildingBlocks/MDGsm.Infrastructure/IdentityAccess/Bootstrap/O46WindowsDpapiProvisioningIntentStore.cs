using System.Buffers.Binary;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Threading;

namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

public interface IO46TpmProvisioningIntentStore
{
    O46TpmProvisioningIntent? TryLoad(O46TpmNvCounterBinding binding);
    void Create(O46TpmProvisioningIntent intent, O46TpmNvCounterBinding binding);
    void Advance(
        O46TpmProvisioningIntent current,
        O46TpmProvisioningIntent next,
        O46TpmNvCounterBinding binding);
    void Retire(Guid provisioningId, O46TpmNvCounterBinding binding);
}

/// <summary>
/// Durable DPAPI LocalMachine store for the one-time O-46 TPM provisioning
/// intent. Unlike the final runtime secret file, the intent grants no access to
/// the API Service SID: it is readable only by the installing Setup identity
/// and LocalSystem. The next-file protocol is recoverable after a process or
/// power failure and never accepts a stage regression or changed AuthValue.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class O46WindowsDpapiProvisioningIntentStore : IO46TpmProvisioningIntentStore
{
    private static readonly byte[] Magic = Encoding.ASCII.GetBytes("MDGO46IT");
    private static readonly SecurityIdentifier SystemSid =
        new(WellKnownSidType.LocalSystemSid, null);
    private const byte FormatVersion = 1;
    private const int HeaderLength = 29;
    private const int MaximumProtectedBytes = 4096;
    private const uint MoveFileReplaceExisting = 0x00000001;
    private const uint MoveFileWriteThrough = 0x00000008;
    private const uint TokenAdjustPrivileges = 0x0020;
    private const uint TokenQuery = 0x0008;
    private const uint SePrivilegeEnabled = 0x00000002;
    private const int ErrorNotAllAssigned = 1300;
    // The privilege is process-token state. Share the gate across assemblies
    // in this process without coupling unrelated processes or user sessions.
    private static readonly string RestorePrivilegeMutexName =
        @"Local\MDGsm.SeRestorePrivilege.ProcessToken." +
        Environment.ProcessId.ToString(System.Globalization.CultureInfo.InvariantCulture);
    private const string IntentFileName = "intent.o46";
    private const string NextFileName = "intent.o46.next";

    private readonly Guid _installationId;
    private readonly SecurityIdentifier _setupSid;
    private readonly string _rootDirectory;
    private readonly string _directory;
    private readonly string _intentPath;
    private readonly string _nextPath;

    public O46WindowsDpapiProvisioningIntentStore(
        Guid installationId,
        SecurityIdentifier setupSid)
    {
        EnsureWindows();
        if (installationId == Guid.Empty)
            throw new ArgumentException("The O-46 InstallationId is required.", nameof(installationId));
        ArgumentNullException.ThrowIfNull(setupSid);
        if (setupSid.Value == new SecurityIdentifier(WellKnownSidType.WorldSid, null).Value ||
            setupSid.Value == new SecurityIdentifier(WellKnownSidType.AuthenticatedUserSid, null).Value)
            throw new ArgumentException("O-46 provisioning Intent cannot be assigned to a broad Windows principal.", nameof(setupSid));

        _installationId = installationId;
        _setupSid = setupSid;
        _rootDirectory = Path.GetFullPath(Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
            "MD-Gsm", "IdentityAccess", "O46", "Provisioning"));
        _directory = Path.GetFullPath(Path.Combine(_rootDirectory, installationId.ToString("N")));
        _intentPath = Path.Combine(_directory, IntentFileName);
        _nextPath = Path.Combine(_directory, NextFileName);
        EnsureAuthorizedSetupToken();
    }

    public O46TpmProvisioningIntent? TryLoad(O46TpmNvCounterBinding binding)
    {
        EnsureAuthorizedSetupToken();
        ValidateBinding(binding);
        if (!Directory.Exists(_directory))
            return null;

        ValidateRootAndInstallationDirectory();
        var entries = Directory.EnumerateFileSystemEntries(_directory)
            .Select(Path.GetFileName)
            .Where(name => !string.IsNullOrEmpty(name))
            .OrderBy(name => name, StringComparer.Ordinal)
            .ToArray();

        if (entries.Any(name => name is not IntentFileName and not NextFileName))
            throw new UnauthorizedAccessException("The O-46 provisioning directory contains an unrecognized file or directory.");

        var hasIntent = File.Exists(_intentPath);
        var hasNext = File.Exists(_nextPath);
        if (!hasIntent && !hasNext)
            return null;

        if (hasNext)
        {
            using var next = ReadIntentFile(_nextPath, binding);
            if (hasIntent)
            {
                using var current = ReadIntentFile(_intentPath, binding);
                EnsureSameProvisioningAndSecrets(current, next);
                if ((byte)next.Stage != (byte)current.Stage + 1)
                    throw new InvalidDataException("The O-46 pending Intent file is not the exact next monotonic stage.");
                PublishNextFile(replaceExisting: true);
            }
            else
            {
                if (next.Stage != O46TpmProvisioningStage.Prepared)
                    throw new InvalidDataException("An O-46 next Intent file without a current file must be the initial Prepared stage.");
                PublishNextFile(replaceExisting: false);
            }
        }

        return ReadIntentFile(_intentPath, binding);
    }

    public void Create(O46TpmProvisioningIntent intent, O46TpmNvCounterBinding binding)
    {
        EnsureAuthorizedSetupToken();
        ArgumentNullException.ThrowIfNull(intent);
        ValidateBinding(binding);
        intent.Validate(binding, _installationId);

        using var existing = TryLoad(binding);
        if (existing is not null)
            throw new IOException("An O-46 provisioning Intent already exists; use exact recovery instead of replacing it.");

        EnsureProvisioningRoot();
        if (!Directory.Exists(_directory))
        {
            Directory.CreateDirectory(_directory);
            SetDirectorySecurity(_directory);
        }
        else
        {
            ValidateInstallationDirectory();
            if (Directory.EnumerateFileSystemEntries(_directory).Any())
                throw new IOException("The O-46 provisioning directory is not empty but no valid Intent could be recovered.");
        }

        WriteNextFile(intent);
        PublishNextFile(replaceExisting: false);
        using var readback = ReadIntentFile(_intentPath, binding);
        EnsureSameProvisioningAndSecrets(intent, readback);
        if (readback.Stage != intent.Stage)
            throw new CryptographicException("The first O-46 provisioning Intent failed durable readback verification.");
    }

    public void Advance(
        O46TpmProvisioningIntent current,
        O46TpmProvisioningIntent next,
        O46TpmNvCounterBinding binding)
    {
        EnsureAuthorizedSetupToken();
        ArgumentNullException.ThrowIfNull(current);
        ArgumentNullException.ThrowIfNull(next);
        ValidateBinding(binding);
        current.Validate(binding, _installationId);
        next.Validate(binding, _installationId);
        EnsureSameProvisioningAndSecrets(current, next);
        if ((byte)next.Stage != (byte)current.Stage + 1)
            throw new InvalidOperationException("The O-46 provisioning Intent must advance exactly one stage.");

        using var persisted = TryLoad(binding)
            ?? throw new FileNotFoundException("The O-46 provisioning Intent is missing.");
        EnsureSameProvisioningAndSecrets(current, persisted);
        var persistedBytes = persisted.Encode();
        var currentBytes = current.Encode();
        try
        {
            if (persistedBytes.Length != currentBytes.Length ||
                !CryptographicOperations.FixedTimeEquals(persistedBytes, currentBytes))
            {
                throw new CryptographicException("The persisted O-46 Intent does not match the caller's exact current state.");
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(persistedBytes);
            CryptographicOperations.ZeroMemory(currentBytes);
        }

        WriteNextFile(next);
        PublishNextFile(replaceExisting: true);
        using var readback = ReadIntentFile(_intentPath, binding);
        EnsureSameProvisioningAndSecrets(next, readback);
        if (readback.Stage != next.Stage)
            throw new CryptographicException("The O-46 provisioning Intent failed durable stage readback verification.");
    }

    internal void WritePendingReplacementForTesting(
        O46TpmProvisioningIntent next,
        O46TpmNvCounterBinding binding)
    {
        EnsureAuthorizedSetupToken();
        ArgumentNullException.ThrowIfNull(next);
        ValidateBinding(binding);
        next.Validate(binding, _installationId);
        WriteNextFile(next);
    }

    public void Retire(Guid provisioningId, O46TpmNvCounterBinding binding)
    {
        EnsureAuthorizedSetupToken();
        ValidateBinding(binding);
        if (provisioningId == Guid.Empty)
            throw new ArgumentException("The O-46 ProvisioningId is required.", nameof(provisioningId));

        using var current = TryLoad(binding)
            ?? throw new FileNotFoundException("The O-46 provisioning Intent is missing.");
        if (current.ProvisioningId != provisioningId ||
            current.Stage != O46TpmProvisioningStage.MetadataCommitted)
        {
            throw new InvalidOperationException("O-46 Intent retirement requires the exact MetadataCommitted provisioning operation.");
        }

        var finalSecretDirectory = Path.GetFullPath(Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
            "MD-Gsm", "IdentityAccess", "O46", "Secrets", _installationId.ToString("N")));
        var finalSecretPath = Path.Combine(finalSecretDirectory, "tpm-auth.o46");
        if (!File.Exists(finalSecretPath))
            throw new FileNotFoundException("The final O-46 runtime TPM metadata file must exist before the provisioning Intent can be retired.");

        EnsureNoReparse(finalSecretDirectory);
        File.Delete(_intentPath);
        if (File.Exists(_nextPath))
            throw new IOException("An O-46 next Intent file unexpectedly remains after stage recovery.");
        Directory.Delete(_directory, recursive: false);
    }

    private O46TpmProvisioningIntent ReadIntentFile(
        string path,
        O46TpmNvCounterBinding binding)
    {
        ValidateFileSecurity(path);
        EnsureNoReparse(path);

        var info = new FileInfo(path);
        if (!info.Exists || info.Length is < HeaderLength or > HeaderLength + MaximumProtectedBytes)
            throw new InvalidDataException("The O-46 provisioning Intent file is missing or outside the fixed envelope bounds.");

        byte[]? fileBytes = null;
        byte[]? protectedBlob = null;
        byte[]? plaintext = null;
        try
        {
            using (var stream = new FileStream(
                       path, FileMode.Open, FileAccess.Read, FileShare.Read,
                       4096, FileOptions.SequentialScan))
            {
                if (stream.Length is < HeaderLength or > HeaderLength + MaximumProtectedBytes)
                    throw new InvalidDataException("The O-46 provisioning Intent file length changed while opening.");
                fileBytes = new byte[checked((int)stream.Length)];
                stream.ReadExactly(fileBytes);
            }

            if (!CryptographicOperations.FixedTimeEquals(fileBytes.AsSpan(0, Magic.Length), Magic) ||
                fileBytes[8] != FormatVersion)
            {
                throw new InvalidDataException("The O-46 provisioning Intent file magic or version is invalid.");
            }

            var storedInstallationId = new Guid(fileBytes.AsSpan(9, 16));
            var protectedLength = BinaryPrimitives.ReadInt32LittleEndian(fileBytes.AsSpan(25, sizeof(int)));
            if (storedInstallationId != _installationId ||
                protectedLength is <= 0 or > MaximumProtectedBytes ||
                fileBytes.Length != HeaderLength + protectedLength)
            {
                throw new CryptographicException("The O-46 provisioning Intent file belongs to another installation or has an invalid envelope length.");
            }

            protectedBlob = fileBytes.AsSpan(HeaderLength, protectedLength).ToArray();
            plaintext = UnprotectIntent(protectedBlob, _installationId);
            return O46TpmProvisioningIntent.Decode(plaintext, _installationId, binding);
        }
        finally
        {
            if (fileBytes is not null) CryptographicOperations.ZeroMemory(fileBytes);
            if (protectedBlob is not null) CryptographicOperations.ZeroMemory(protectedBlob);
            if (plaintext is not null) CryptographicOperations.ZeroMemory(plaintext);
        }
    }

    private void WriteNextFile(O46TpmProvisioningIntent intent)
    {
        if (File.Exists(_nextPath))
            throw new IOException("An O-46 pending Intent file already exists; recovery must validate it before writing another stage.");

        var plaintext = intent.Encode();
        byte[]? protectedBlob = null;
        byte[]? fileBytes = null;
        try
        {
            protectedBlob = ProtectIntent(plaintext, _installationId);
            if (protectedBlob.Length is <= 0 or > MaximumProtectedBytes)
                throw new CryptographicException("DPAPI returned an invalid O-46 provisioning Intent envelope length.");

            fileBytes = new byte[checked(HeaderLength + protectedBlob.Length)];
            Magic.CopyTo(fileBytes, 0);
            fileBytes[8] = FormatVersion;
            _installationId.TryWriteBytes(fileBytes.AsSpan(9, 16));
            BinaryPrimitives.WriteInt32LittleEndian(fileBytes.AsSpan(25, sizeof(int)), protectedBlob.Length);
            protectedBlob.CopyTo(fileBytes, HeaderLength);

            using (var stream = new FileStream(
                       _nextPath, FileMode.CreateNew, FileAccess.Write, FileShare.None,
                       4096, FileOptions.WriteThrough))
            {
                stream.Write(fileBytes);
                stream.Flush(flushToDisk: true);
            }

            SetFileSecurity(_nextPath);
            ValidateFileSecurity(_nextPath);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(plaintext);
            if (protectedBlob is not null) CryptographicOperations.ZeroMemory(protectedBlob);
            if (fileBytes is not null) CryptographicOperations.ZeroMemory(fileBytes);
        }
    }

    private void PublishNextFile(bool replaceExisting)
    {
        var flags = MoveFileWriteThrough | (replaceExisting ? MoveFileReplaceExisting : 0u);
        if (!Native.MoveFileEx(_nextPath, _intentPath, flags))
            throw new Win32Exception(Marshal.GetLastWin32Error(), "The O-46 provisioning Intent stage could not be atomically published.");
    }

    private void EnsureProvisioningRoot()
    {
        EnsureNoReparse(_rootDirectory);
        if (!Directory.Exists(_rootDirectory))
        {
            Directory.CreateDirectory(_rootDirectory);
            SetDirectorySecurity(_rootDirectory);
        }
        else
        {
            ValidateDirectorySecurity(_rootDirectory);
        }
    }

    private void ValidateRootAndInstallationDirectory()
    {
        EnsureProvisioningRoot();
        ValidateInstallationDirectory();
    }

    private void ValidateInstallationDirectory()
    {
        EnsureNoReparse(_directory);
        if (!Directory.Exists(_directory))
            throw new DirectoryNotFoundException("The O-46 provisioning Intent directory is missing.");
        ValidateDirectorySecurity(_directory);
    }

    private void SetDirectorySecurity(string directory)
    {
        var entries = _setupSid.Equals(SystemSid)
            ? new[] { (SystemSid, FileSystemRights.FullControl) }
            : new[] { (SystemSid, FileSystemRights.FullControl), (_setupSid, FileSystemRights.FullControl) };
        ApplyWithRestorePrivilege(() =>
            O46WindowsDpapiNtfsSecurity.SetSystemOwnedDirectoryAcl(directory, entries));
    }

    private void SetFileSecurity(string path)
    {
        var entries = _setupSid.Equals(SystemSid)
            ? new[] { (SystemSid, FileSystemRights.FullControl) }
            : new[] { (SystemSid, FileSystemRights.FullControl), (_setupSid, FileSystemRights.FullControl) };
        ApplyWithRestorePrivilege(() =>
            O46WindowsDpapiNtfsSecurity.SetSystemOwnedFileAcl(path, entries));
    }

    private void ValidateDirectorySecurity(string directory)
    {
        var security = new DirectoryInfo(directory).GetAccessControl(
            AccessControlSections.Access | AccessControlSections.Owner);
        ValidateExactSecurity(security, isDirectory: true);
    }

    private void ValidateFileSecurity(string path)
    {
        var security = new FileInfo(path).GetAccessControl(
            AccessControlSections.Access | AccessControlSections.Owner);
        ValidateExactSecurity(security, isDirectory: false);
    }

    private void ValidateExactSecurity(FileSystemSecurity security, bool isDirectory)
    {
        if (!security.AreAccessRulesProtected)
            throw new UnauthorizedAccessException("The O-46 provisioning Intent ACL is not protected from inheritance.");
        var owner = security.GetOwner(typeof(SecurityIdentifier)) as SecurityIdentifier;
        if (owner is null || !owner.Equals(SystemSid))
            throw new UnauthorizedAccessException("The O-46 provisioning Intent owner must be LocalSystem.");

        var rules = security.GetAccessRules(true, true, typeof(SecurityIdentifier))
            .Cast<FileSystemAccessRule>()
            .ToArray();
        var expectedCount = _setupSid.Equals(SystemSid) ? 1 : 2;
        if (rules.Length != expectedCount ||
            rules.Any(rule => rule.IsInherited || rule.AccessControlType != AccessControlType.Allow))
            throw new UnauthorizedAccessException("The O-46 provisioning Intent ACL must contain only exact explicit Setup and SYSTEM Allow ACEs.");

        var systemRule = rules.SingleOrDefault(rule => rule.IdentityReference.Equals(SystemSid));
        var setupRule = _setupSid.Equals(SystemSid)
            ? systemRule
            : rules.SingleOrDefault(rule => rule.IdentityReference.Equals(_setupSid));
        if (systemRule is null || setupRule is null ||
            systemRule.FileSystemRights != FileSystemRights.FullControl ||
            setupRule.FileSystemRights != FileSystemRights.FullControl)
            throw new UnauthorizedAccessException("The O-46 provisioning Intent ACL grants access outside the Setup/SYSTEM boundary.");

        var expectedInheritance = isDirectory
            ? InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit
            : InheritanceFlags.None;
        if (systemRule.InheritanceFlags != expectedInheritance ||
            setupRule.InheritanceFlags != expectedInheritance ||
            systemRule.PropagationFlags != PropagationFlags.None ||
            setupRule.PropagationFlags != PropagationFlags.None)
            throw new UnauthorizedAccessException("The O-46 provisioning Intent ACL inheritance or propagation flags differ from the fixed contract.");
    }

    private static void EnsureNoReparse(string path)
    {
        var full = Path.GetFullPath(path);
        var current = new DirectoryInfo(Directory.Exists(full) ? full : Path.GetDirectoryName(full)!);
        while (current is not null)
        {
            if (current.Exists && (current.Attributes & FileAttributes.ReparsePoint) != 0)
                throw new UnauthorizedAccessException("The O-46 provisioning Intent path contains a reparse point.");
            current = current.Parent;
        }

        if (File.Exists(full) && (File.GetAttributes(full) & FileAttributes.ReparsePoint) != 0)
            throw new UnauthorizedAccessException("The O-46 provisioning Intent file is a reparse point.");
    }

    private static void ValidateBinding(O46TpmNvCounterBinding binding)
    {
        ArgumentNullException.ThrowIfNull(binding);
        binding.Validate();
        if (binding.AuthorizationMode != O46TpmNvAuthorizationMode.NvIndexAuthValue)
            throw new ArgumentException("O-46 provisioning Intent requires an NV-index AuthValue binding.", nameof(binding));
    }

    private static void EnsureSameProvisioningAndSecrets(
        O46TpmProvisioningIntent expected,
        O46TpmProvisioningIntent actual)
    {
        var baselineCanBeCommitted =
            expected.Stage == O46TpmProvisioningStage.WrappingObjectPersisted &&
            actual.Stage == O46TpmProvisioningStage.NvCounterBound &&
            expected.NvCounterBaseline == 0 &&
            actual.NvCounterBaseline > 0;
        if (expected.InstallationId != actual.InstallationId ||
            expected.ProvisioningId != actual.ProvisioningId ||
            expected.NvIndex != actual.NvIndex ||
            expected.NvAttributes != actual.NvAttributes ||
            (expected.NvCounterBaseline != actual.NvCounterBaseline && !baselineCanBeCommitted))
            throw new CryptographicException("O-46 provisioning Intent identity, NV contract or monotonic-counter baseline changed outside its single commit transition.");

        var expectedSigning = expected.CopySigningAuthValue();
        var expectedWrapping = expected.CopyWrappingAuthValue();
        var expectedNv = expected.CopyNvAuthValue();
        var actualSigning = actual.CopySigningAuthValue();
        var actualWrapping = actual.CopyWrappingAuthValue();
        var actualNv = actual.CopyNvAuthValue();
        try
        {
            if (!CryptographicOperations.FixedTimeEquals(expectedSigning, actualSigning) ||
                !CryptographicOperations.FixedTimeEquals(expectedWrapping, actualWrapping) ||
                !CryptographicOperations.FixedTimeEquals(expectedNv, actualNv))
                throw new CryptographicException("O-46 provisioning Intent AuthValues changed between stages.");
        }
        finally
        {
            CryptographicOperations.ZeroMemory(expectedSigning);
            CryptographicOperations.ZeroMemory(expectedWrapping);
            CryptographicOperations.ZeroMemory(expectedNv);
            CryptographicOperations.ZeroMemory(actualSigning);
            CryptographicOperations.ZeroMemory(actualWrapping);
            CryptographicOperations.ZeroMemory(actualNv);
        }

        var allowObjectNamesToBeCommitted =
            expected.Stage == O46TpmProvisioningStage.Prepared &&
            actual.Stage == O46TpmProvisioningStage.ObjectsPrepared;
        var allowNvNameToBeCommitted =
            expected.Stage == O46TpmProvisioningStage.WrappingObjectPersisted &&
            actual.Stage == O46TpmProvisioningStage.NvCounterBound;

        var expectedSigningName = expected.CopySigningName();
        var actualSigningName = actual.CopySigningName();
        var expectedWrappingName = expected.CopyWrappingName();
        var actualWrappingName = actual.CopyWrappingName();
        var expectedNvName = expected.CopyNvName();
        var actualNvName = actual.CopyNvName();
        try
        {
            if (!NamesMatchMonotonic(
                    expectedSigningName, actualSigningName, allowObjectNamesToBeCommitted) ||
                !NamesMatchMonotonic(
                    expectedWrappingName, actualWrappingName, allowObjectNamesToBeCommitted) ||
                !NamesMatchMonotonic(
                    expectedNvName, actualNvName, allowNvNameToBeCommitted))
            {
                throw new CryptographicException("O-46 provisioning Intent TPM Names changed outside their single permitted commit transition.");
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(expectedSigningName);
            CryptographicOperations.ZeroMemory(actualSigningName);
            CryptographicOperations.ZeroMemory(expectedWrappingName);
            CryptographicOperations.ZeroMemory(actualWrappingName);
            CryptographicOperations.ZeroMemory(expectedNvName);
            CryptographicOperations.ZeroMemory(actualNvName);
        }
    }

    private static bool NamesMatchMonotonic(
        ReadOnlySpan<byte> previous,
        ReadOnlySpan<byte> next,
        bool mayPopulate)
    {
        if (CryptographicOperations.FixedTimeEquals(previous, next))
            return true;

        var wasAbsent = previous.Length == O46TpmPersistentObjectMetadata.TpmSha256NameLength &&
            previous.IndexOfAnyExcept((byte)0) < 0;
        var isValidName = next.Length == O46TpmPersistentObjectMetadata.TpmSha256NameLength &&
            next[0] == 0x00 && next[1] == 0x0B;
        return mayPopulate && wasAbsent && isValidName;
    }

    private static byte[] ProtectIntent(ReadOnlySpan<byte> plaintext, Guid installationId)
    {
        var input = plaintext.ToArray();
        var entropy = CreateEntropy(installationId);
        try { return ProtectedData.Protect(input, entropy, DataProtectionScope.LocalMachine); }
        finally
        {
            CryptographicOperations.ZeroMemory(input);
            CryptographicOperations.ZeroMemory(entropy);
        }
    }

    private static byte[] UnprotectIntent(ReadOnlySpan<byte> protectedBlob, Guid installationId)
    {
        var input = protectedBlob.ToArray();
        var entropy = CreateEntropy(installationId);
        try
        {
            var plaintext = ProtectedData.Unprotect(input, entropy, DataProtectionScope.LocalMachine);
            if (plaintext.Length != O46TpmProvisioningIntent.EncodedLength)
            {
                CryptographicOperations.ZeroMemory(plaintext);
                throw new CryptographicException("The O-46 provisioning Intent plaintext has an invalid exact length.");
            }
            return plaintext;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(input);
            CryptographicOperations.ZeroMemory(entropy);
        }
    }

    private static byte[] CreateEntropy(Guid installationId)
    {
        var context = Encoding.UTF8.GetBytes(
            $"MD-Gsm/O46/TPM-Provisioning-Intent/DPAPI/LocalMachine/v1/{installationId:N}");
        try { return SHA256.HashData(context); }
        finally { CryptographicOperations.ZeroMemory(context); }
    }

    private void EnsureAuthorizedSetupToken()
    {
        EnsureWindows();
        using var identity = WindowsIdentity.GetCurrent(TokenAccessLevels.Query);
        if (identity.User is null ||
            (!identity.User.Equals(_setupSid) && !identity.User.Equals(SystemSid)))
        {
            throw new UnauthorizedAccessException("O-46 provisioning Intent access is restricted to the exact Setup identity or LocalSystem.");
        }
    }

    private static void ApplyWithRestorePrivilege(Action apply)
    {
        ArgumentNullException.ThrowIfNull(apply);
        using var privilegeMutex = new Mutex(false, RestorePrivilegeMutexName);
        try
        {
            privilegeMutex.WaitOne();
        }
        catch (AbandonedMutexException)
        {
            // WaitOne grants ownership when the prior owner abandoned the mutex.
            // Continue so the process-token privilege state can be restored.
        }

        try
        {
            ApplyWithRestorePrivilegeCore(apply);
        }
        finally
        {
            privilegeMutex.ReleaseMutex();
        }
    }

    private static void ApplyWithRestorePrivilegeCore(Action apply)
    {
        ArgumentNullException.ThrowIfNull(apply);
        using var process = Process.GetCurrentProcess();
        if (!Native.OpenProcessToken(process.Handle, TokenAdjustPrivileges | TokenQuery, out var token))
            throw new Win32Exception(Marshal.GetLastWin32Error(), "Could not open Setup token for O-46 provisioning Intent ACL setup.");

        try
        {
            if (!Native.LookupPrivilegeValue(null, "SeRestorePrivilege", out var luid))
                throw new Win32Exception(Marshal.GetLastWin32Error(), "Could not resolve SeRestorePrivilege for O-46 provisioning Intent ACL setup.");

            var requested = new TokenPrivileges
            {
                PrivilegeCount = 1,
                Privileges = new LuidAndAttributes { Luid = luid, Attributes = SePrivilegeEnabled }
            };
            if (!Native.AdjustTokenPrivileges(
                    token, false, ref requested, (uint)Marshal.SizeOf<TokenPrivileges>(),
                    out var previous, out _) ||
                Marshal.GetLastWin32Error() == ErrorNotAllAssigned)
            {
                throw new UnauthorizedAccessException(
                    "The O-46 provisioning Setup identity does not hold SeRestorePrivilege; refusing to assign LocalSystem ownership.");
            }

            Exception? applyFailure = null;
            try { apply(); }
            catch (Exception exception) { applyFailure = exception; }

            var previousState = previous;
            if (!Native.AdjustTokenPrivileges(
                    token, false, ref previousState, (uint)Marshal.SizeOf<TokenPrivileges>(),
                    out _, out _))
            {
                var restoreFailure = new Win32Exception(
                    Marshal.GetLastWin32Error(), "Could not restore Setup token privileges after O-46 provisioning Intent ACL setup.");
                if (applyFailure is not null)
                    throw new AggregateException("O-46 provisioning Intent ACL setup failed and SeRestorePrivilege could not be restored.", applyFailure, restoreFailure);
                throw restoreFailure;
            }

            if (applyFailure is not null)
                System.Runtime.ExceptionServices.ExceptionDispatchInfo.Capture(applyFailure).Throw();
        }
        finally
        {
            _ = Native.CloseHandle(token);
        }
    }

    private static void EnsureWindows()
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("O-46 provisioning Intent protection requires Windows DPAPI and NTFS.");
    }

    private static class Native
    {
        [DllImport("advapi32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        internal static extern bool OpenProcessToken(IntPtr processHandle, uint desiredAccess, out IntPtr tokenHandle);

        [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        internal static extern bool LookupPrivilegeValue(string? systemName, string name, out Luid luid);

        [DllImport("advapi32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        internal static extern bool AdjustTokenPrivileges(
            IntPtr tokenHandle,
            [MarshalAs(UnmanagedType.Bool)] bool disableAllPrivileges,
            ref TokenPrivileges newState,
            uint bufferLength,
            out TokenPrivileges previousState,
            out uint returnLength);

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        internal static extern bool CloseHandle(IntPtr handle);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true, EntryPoint = "MoveFileExW")]
        [return: MarshalAs(UnmanagedType.Bool)]
        internal static extern bool MoveFileEx(string existingFileName, string newFileName, uint flags);
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Luid
    {
        public uint LowPart;
        public int HighPart;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct LuidAndAttributes
    {
        public Luid Luid;
        public uint Attributes;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct TokenPrivileges
    {
        public uint PrivilegeCount;
        public LuidAndAttributes Privileges;
    }
}
