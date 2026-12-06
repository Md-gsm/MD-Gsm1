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

/// <summary>
/// Read-only port for the DPAPI-protected O-46 TPM metadata payload. The
/// implementation must enforce the actual service token and exact NTFS ACL.
/// </summary>
public interface IO46TpmMetadataSecretStore
{
    byte[] ReadMetadataForCurrentService();
}

/// <summary>
/// One-time, installation-bound Windows DPAPI LocalMachine envelope for O-46
/// TPM object/NV AuthValues. NTFS DACL is the primary access boundary; DPAPI
/// LocalMachine is not a service-SID encryption scope.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class O46WindowsDpapiMachineSecretStore : IO46TpmMetadataSecretStore
{
    private static readonly byte[] Magic = Encoding.ASCII.GetBytes("MDGO46DP");
    private static readonly SecurityIdentifier SystemSid =
        new(WellKnownSidType.LocalSystemSid, null);
    private static readonly SecurityIdentifier LocalServiceSid =
        new(WellKnownSidType.LocalServiceSid, null);

    private const byte FormatVersion = 1;
    private const int HeaderLength = 29;
    private const int MaximumPlaintextBytes = 8192;
    private const int MaximumProtectedBytes = 16 * 1024;
    private const uint MoveFileWriteThroughFlag = 0x00000008;
    private const uint TokenAdjustPrivileges = 0x0020;
    private const uint TokenQuery = 0x0008;
    private const uint SePrivilegeEnabled = 0x00000002;
    private const int ErrorNotAllAssigned = 1300;
    // The privilege is process-token state. Share the gate across assemblies
    // in this process without coupling unrelated processes or user sessions.
    private static readonly string RestorePrivilegeMutexName =
        @"Local\MDGsm.SeRestorePrivilege.ProcessToken." +
        Environment.ProcessId.ToString(System.Globalization.CultureInfo.InvariantCulture);
    private const string ApprovedServiceName = "MDGsmApi";

    private readonly string _directory;
    private readonly string _filePath;
    private readonly Guid _installationId;
    private readonly SecurityIdentifier _serviceSid;

    public O46WindowsDpapiMachineSecretStore(
        string directory,
        Guid installationId,
        SecurityIdentifier serviceSid)
    {
        EnsureWindows();
        if (installationId == Guid.Empty)
            throw new ArgumentException("The O-46 InstallationId is required.", nameof(installationId));
        ArgumentNullException.ThrowIfNull(serviceSid);
        ValidateServiceSid(serviceSid);

        _installationId = installationId;
        _serviceSid = serviceSid;
        _directory = ValidateDirectory(directory, installationId);
        _filePath = Path.Combine(_directory, "tpm-auth.o46");
    }

    /// <summary>
    /// Explicit one-time setup operation. It never replaces an existing secret
    /// directory or file. The Windows service must already exist and its service
    /// SID must be enabled before this method is called.
    /// </summary>
    public static void ProvisionNewMetadataForService(
        string directory,
        Guid installationId,
        string serviceName,
        ReadOnlySpan<byte> plaintextMetadata)
    {
        EnsureWindows();
        if (!string.Equals(serviceName, ApprovedServiceName, StringComparison.Ordinal))
            throw new InvalidOperationException("O-46 metadata may only be provisioned for the approved MDGsmApi service.");

        var serviceSid = new NTAccount("NT SERVICE", serviceName)
            .Translate(typeof(SecurityIdentifier)) as SecurityIdentifier
            ?? throw new InvalidOperationException("The MDGsmApi Service SID could not be resolved.");

        ProvisionNewMetadata(directory, installationId, serviceSid, plaintextMetadata);
    }

    /// <summary>
    /// Test seam. Production setup must call ProvisionNewMetadataForService,
    /// which resolves the approved service SID from SCM by its canonical name.
    /// </summary>
    internal static void ProvisionNewMetadata(
        string directory,
        Guid installationId,
        SecurityIdentifier serviceSid,
        ReadOnlySpan<byte> plaintextMetadata)
    {
        EnsureWindows();
        ValidateServiceSid(serviceSid);
        if (installationId == Guid.Empty)
            throw new ArgumentException("The O-46 InstallationId is required.", nameof(installationId));
        if (plaintextMetadata.IsEmpty || plaintextMetadata.Length > MaximumPlaintextBytes)
            throw new ArgumentOutOfRangeException(nameof(plaintextMetadata));

        var targetDirectory = ValidateDirectory(directory, installationId);
        var targetPath = Path.Combine(targetDirectory, "tpm-auth.o46");
        var temporaryPath = Path.Combine(targetDirectory, "tpm-auth.o46.provisioning");
        if (Directory.Exists(targetDirectory) || File.Exists(targetPath) || File.Exists(temporaryPath))
            throw new IOException("O-46 TPM metadata already exists or a prior incomplete provisioning directory remains; it will not be overwritten.");

        var setupSid = WindowsIdentity.GetCurrent().User
            ?? throw new InvalidOperationException("The elevated Setup process has no Windows SID.");

        var protectedPlaintext = plaintextMetadata.ToArray();
        byte[]? protectedBlob = null;
        byte[]? fileBytes = null;
        byte[]? verify = null;
        var directoryCreated = false;

        try
        {
            protectedBlob = ProtectMetadata(protectedPlaintext, installationId);
            if (protectedBlob.Length is 0 or > MaximumProtectedBytes)
                throw new CryptographicException("DPAPI returned an invalid O-46 TPM metadata envelope length.");

            fileBytes = new byte[checked(HeaderLength + protectedBlob.Length)];
            Magic.CopyTo(fileBytes, 0);
            fileBytes[8] = FormatVersion;
            installationId.TryWriteBytes(fileBytes.AsSpan(9, 16));
            BinaryPrimitives.WriteInt32LittleEndian(
                fileBytes.AsSpan(25, sizeof(int)), protectedBlob.Length);
            protectedBlob.CopyTo(fileBytes, HeaderLength);

            Directory.CreateDirectory(targetDirectory);
            directoryCreated = true;
            SetTemporaryDirectoryAcl(targetDirectory, setupSid);

            using (var stream = new FileStream(
                       temporaryPath,
                       FileMode.CreateNew,
                       FileAccess.Write,
                       FileShare.None,
                       4096,
                       FileOptions.WriteThrough))
            {
                stream.Write(fileBytes);
                stream.Flush(flushToDisk: true);
            }

            verify = UnprotectMetadata(protectedBlob, installationId);
            if (verify.Length != plaintextMetadata.Length ||
                !CryptographicOperations.FixedTimeEquals(verify, plaintextMetadata))
            {
                throw new CryptographicException("O-46 DPAPI provisioning readback did not match the original metadata.");
            }

            SetFileAcl(temporaryPath, serviceSid);
            MoveFileWriteThrough(temporaryPath, targetPath);
            SetFinalDirectoryAcl(targetDirectory, serviceSid);
            // The final DACL intentionally excludes the interactive Setup SID.
            // The actual service token performs mandatory readback validation
            // before the API worker or Named Pipe may start.
        }
        catch
        {
            // Only the newly-created per-installation directory is eligible for
            // cleanup. Existing installations are never modified or replaced.
            try
            {
                if (directoryCreated && Directory.Exists(targetDirectory))
                {
                    SetTemporaryDirectoryAcl(targetDirectory, setupSid);
                    if (File.Exists(temporaryPath))
                        File.Delete(temporaryPath);
                    if (File.Exists(targetPath))
                    {
                        SetTemporaryFileAcl(targetPath, setupSid);
                        File.Delete(targetPath);
                    }
                    Directory.Delete(targetDirectory, recursive: false);
                }
            }
            catch
            {
                // Preserve the original error. A partial directory remains
                // fail-closed and the next setup attempt refuses to overwrite it.
            }
            throw;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(protectedPlaintext);
            if (protectedBlob is not null) CryptographicOperations.ZeroMemory(protectedBlob);
            if (fileBytes is not null) CryptographicOperations.ZeroMemory(fileBytes);
            if (verify is not null) CryptographicOperations.ZeroMemory(verify);
        }
    }

    /// <summary>
    /// Opens and unprotects the existing O-46 metadata as the actual MDGsmApi
    /// service token. It validates the installation binding and exact NTFS ACL
    /// on every read. The returned byte[] is caller-owned sensitive plaintext.
    /// </summary>
    public byte[] ReadMetadataForCurrentService()
    {
        EnsureRuntimeServiceToken(_serviceSid);
        ValidateDirectoryAndFileAcl(_directory, _filePath, _serviceSid);

        var info = new FileInfo(_filePath);
        if (!info.Exists ||
            (info.Attributes & FileAttributes.ReparsePoint) != 0 ||
            info.Length is < HeaderLength or > HeaderLength + MaximumProtectedBytes)
        {
            throw new CryptographicException("The O-46 TPM metadata file is missing, a reparse point, or outside the fixed size bounds.");
        }

        byte[]? fileBytes = null;
        byte[]? protectedBlob = null;
        byte[]? plaintext = null;
        try
        {
            using (var stream = new FileStream(
                       _filePath, FileMode.Open, FileAccess.Read, FileShare.Read,
                       4096, FileOptions.SequentialScan))
            {
                if (stream.Length is < HeaderLength or > HeaderLength + MaximumProtectedBytes)
                    throw new InvalidDataException("The O-46 TPM metadata file length changed during open.");
                fileBytes = new byte[checked((int)stream.Length)];
                stream.ReadExactly(fileBytes);
            }

            if (!CryptographicOperations.FixedTimeEquals(
                    fileBytes.AsSpan(0, Magic.Length), Magic) ||
                fileBytes[8] != FormatVersion)
            {
                throw new InvalidDataException("The O-46 TPM metadata magic or version is invalid.");
            }

            var storedInstallationId = new Guid(fileBytes.AsSpan(9, 16));
            var protectedLength = BinaryPrimitives.ReadInt32LittleEndian(
                fileBytes.AsSpan(25, sizeof(int)));
            if (storedInstallationId != _installationId ||
                protectedLength is <= 0 or > MaximumProtectedBytes ||
                fileBytes.Length != HeaderLength + protectedLength)
            {
                throw new CryptographicException("The O-46 TPM metadata file is bound to another installation or has an invalid envelope length.");
            }

            protectedBlob = fileBytes.AsSpan(HeaderLength, protectedLength).ToArray();
            plaintext = UnprotectMetadata(protectedBlob, _installationId);

            if (plaintext.Length is 0 or > MaximumPlaintextBytes)
                throw new CryptographicException("The O-46 TPM metadata plaintext length is invalid.");

            var result = plaintext;
            plaintext = null;
            return result;
        }
        finally
        {
            if (fileBytes is not null) CryptographicOperations.ZeroMemory(fileBytes);
            if (protectedBlob is not null) CryptographicOperations.ZeroMemory(protectedBlob);
            if (plaintext is not null) CryptographicOperations.ZeroMemory(plaintext);
        }
    }

    /// <summary>
    /// One-time metadata publication with recovery for crashes before the
    /// atomic final rename. The DPAPI-protected .provisioning file is only a
    /// temporary, uncommitted artifact; the durable TPM Provisioning Intent
    /// remains its source of truth. If no final file exists, only a directory
    /// with the exact temporary Setup/SYSTEM ACL and known temporary filename
    /// may be discarded and recreated from the same Intent bytes.
    /// </summary>
    public static void ProvisionOrRecoverMetadataForService(
        string directory,
        Guid installationId,
        string serviceName,
        ReadOnlySpan<byte> plaintextMetadata)
    {
        EnsureWindows();
        if (!string.Equals(serviceName, ApprovedServiceName, StringComparison.Ordinal))
            throw new InvalidOperationException("O-46 metadata may only be provisioned for the approved MDGsmApi service.");

        var targetDirectory = ValidateDirectory(directory, installationId);
        var targetPath = Path.Combine(targetDirectory, "tpm-auth.o46");
        var temporaryPath = Path.Combine(targetDirectory, "tpm-auth.o46.provisioning");

        if (File.Exists(targetPath))
        {
            if (File.Exists(temporaryPath))
                throw new IOException("Both final and temporary O-46 metadata files exist; automatic recovery refuses to choose between them.");

            VerifyExistingMetadataForProvisioner(
                targetDirectory, installationId, serviceName, plaintextMetadata);
            return;
        }

        if (Directory.Exists(targetDirectory))
        {
            var setupSid = WindowsIdentity.GetCurrent().User
                ?? throw new InvalidOperationException("The elevated Setup process has no Windows SID.");

            EnsureNoReparsePath(targetDirectory);
            ValidateTemporaryDirectorySecurity(targetDirectory, setupSid);
            var entries = Directory.EnumerateFileSystemEntries(targetDirectory)
                .Select(Path.GetFileName)
                .Where(name => !string.IsNullOrEmpty(name))
                .ToArray();

            if (entries.Any(name => !string.Equals(
                    name, Path.GetFileName(temporaryPath), StringComparison.Ordinal)))
            {
                throw new UnauthorizedAccessException("The incomplete O-46 metadata directory contains an unrecognized entry.");
            }

            if (File.Exists(temporaryPath))
            {
                EnsureNoReparsePath(temporaryPath);
                SetTemporaryFileAcl(temporaryPath, setupSid);
                ValidateTemporaryFileSecurity(temporaryPath, setupSid);
                File.Delete(temporaryPath);
            }

            // The final file does not exist. The temporary file is not a
            // committed runtime secret and can be safely discarded because
            // the same AuthValues and Names are still protected by the durable
            // TPM Provisioning Intent. The directory is empty and its exact
            // temporary ACL was validated before deletion.
            if (Directory.EnumerateFileSystemEntries(targetDirectory).Any())
                throw new IOException("The incomplete O-46 metadata directory is not empty after temporary-file cleanup.");
            Directory.Delete(targetDirectory, recursive: false);
        }

        ProvisionNewMetadataForService(
            targetDirectory, installationId, serviceName, plaintextMetadata);
        VerifyExistingMetadataForProvisioner(
            targetDirectory, installationId, serviceName, plaintextMetadata);
    }

    private static void ValidateTemporaryDirectorySecurity(
        string directory,
        SecurityIdentifier setupSid)
    {
        var security = new DirectoryInfo(directory).GetAccessControl(
            AccessControlSections.Access | AccessControlSections.Owner);
        ValidateTemporarySecurity(security, setupSid, isDirectory: true);
    }

    private static void ValidateTemporaryFileSecurity(
        string path,
        SecurityIdentifier setupSid)
    {
        var security = new FileInfo(path).GetAccessControl(
            AccessControlSections.Access | AccessControlSections.Owner);
        ValidateTemporarySecurity(security, setupSid, isDirectory: false);
    }

    private static void ValidateTemporarySecurity(
        FileSystemSecurity security,
        SecurityIdentifier setupSid,
        bool isDirectory)
    {
        if (!security.AreAccessRulesProtected)
            throw new UnauthorizedAccessException("The incomplete O-46 metadata DACL is not protected from inheritance.");

        var owner = security.GetOwner(typeof(SecurityIdentifier)) as SecurityIdentifier;
        if (owner is null || !owner.Equals(setupSid))
            throw new UnauthorizedAccessException("The incomplete O-46 metadata owner differs from the original Setup identity.");

        var rules = security.GetAccessRules(true, true, typeof(SecurityIdentifier))
            .Cast<FileSystemAccessRule>()
            .ToArray();
        var expectedCount = setupSid.Equals(SystemSid) ? 1 : 2;
        if (rules.Length != expectedCount ||
            rules.Any(rule => rule.IsInherited || rule.AccessControlType != AccessControlType.Allow))
            throw new UnauthorizedAccessException("The incomplete O-46 metadata DACL contains unexpected principals or inherited entries.");

        var setupRule = rules.SingleOrDefault(rule => rule.IdentityReference.Equals(setupSid));
        var systemRule = rules.SingleOrDefault(rule => rule.IdentityReference.Equals(SystemSid));
        if (setupRule is null || systemRule is null ||
            setupRule.FileSystemRights != (isDirectory ? FileSystemRights.Modify : FileSystemRights.FullControl) ||
            systemRule.FileSystemRights != FileSystemRights.FullControl)
            throw new UnauthorizedAccessException("The incomplete O-46 metadata DACL differs from the fixed temporary Setup/SYSTEM contract.");

        var expectedInheritance = isDirectory
            ? InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit
            : InheritanceFlags.None;
        if (setupRule.InheritanceFlags != expectedInheritance ||
            systemRule.InheritanceFlags != expectedInheritance ||
            setupRule.PropagationFlags != PropagationFlags.None ||
            systemRule.PropagationFlags != PropagationFlags.None)
            throw new UnauthorizedAccessException("The incomplete O-46 metadata DACL inheritance or propagation flags differ from the fixed temporary contract.");
    }

    /// <summary>
    /// Setup-only recovery verification for the crash window after the final
    /// metadata file was atomically published but before Intent retirement.
    /// The original exact SYSTEM/Service DACL is verified first. Setup access
    /// is granted only for the bounded readback window, then the exact final
    /// DACL is restored and validated in a finally block. The secret file is
    /// never replaced or rewritten.
    /// </summary>
    internal static void VerifyExistingMetadataForProvisioner(
        string directory,
        Guid installationId,
        string serviceName,
        ReadOnlySpan<byte> expectedPlaintext)
    {
        EnsureWindows();
        if (installationId == Guid.Empty)
            throw new ArgumentException("The O-46 InstallationId is required.", nameof(installationId));
        if (!string.Equals(serviceName, ApprovedServiceName, StringComparison.Ordinal))
            throw new InvalidOperationException("O-46 metadata recovery is restricted to the approved MDGsmApi service.");

        var serviceSid = new NTAccount("NT SERVICE", serviceName)
            .Translate(typeof(SecurityIdentifier)) as SecurityIdentifier
            ?? throw new InvalidOperationException("The MDGsmApi Service SID could not be resolved.");
        var targetDirectory = ValidateDirectory(directory, installationId);
        var targetPath = Path.Combine(targetDirectory, "tpm-auth.o46");
        ValidateDirectoryAndFileAcl(targetDirectory, targetPath, serviceSid);

        var setupSid = WindowsIdentity.GetCurrent().User
            ?? throw new InvalidOperationException("The elevated Setup process has no Windows SID.");
        if (setupSid.Equals(serviceSid))
            throw new UnauthorizedAccessException("The API Service SID is not a valid provisioning Setup identity.");

        var directoryTemporarilyOpened = false;
        var fileTemporarilyOpened = false;
        byte[]? fileBytes = null;
        byte[]? protectedBlob = null;
        byte[]? actualPlaintext = null;

        try
        {
            // Validate the final DACL above before these tightly scoped changes.
            directoryTemporarilyOpened = true;
            SetTemporaryDirectoryAcl(targetDirectory, setupSid);
            fileTemporarilyOpened = true;
            SetTemporaryFileAcl(targetPath, setupSid);

            EnsureNoReparsePath(targetDirectory);
            EnsureNoReparsePath(targetPath);
            var info = new FileInfo(targetPath);
            if (!info.Exists || info.Length is < HeaderLength or > HeaderLength + MaximumProtectedBytes)
                throw new InvalidDataException("The existing O-46 metadata file is missing or outside the fixed envelope bounds.");

            using (var stream = new FileStream(
                       targetPath, FileMode.Open, FileAccess.Read, FileShare.Read,
                       4096, FileOptions.SequentialScan))
            {
                if (stream.Length is < HeaderLength or > HeaderLength + MaximumProtectedBytes)
                    throw new InvalidDataException("The existing O-46 metadata file length changed while opening.");
                fileBytes = new byte[checked((int)stream.Length)];
                stream.ReadExactly(fileBytes);
            }

            if (!CryptographicOperations.FixedTimeEquals(fileBytes.AsSpan(0, Magic.Length), Magic) ||
                fileBytes[8] != FormatVersion ||
                new Guid(fileBytes.AsSpan(9, 16)) != installationId)
            {
                throw new CryptographicException("The existing O-46 metadata file magic, version or InstallationId binding is invalid.");
            }

            var protectedLength = BinaryPrimitives.ReadInt32LittleEndian(
                fileBytes.AsSpan(25, sizeof(int)));
            if (protectedLength is <= 0 or > MaximumProtectedBytes ||
                fileBytes.Length != HeaderLength + protectedLength)
            {
                throw new InvalidDataException("The existing O-46 metadata envelope length is invalid.");
            }

            protectedBlob = fileBytes.AsSpan(HeaderLength, protectedLength).ToArray();
            actualPlaintext = UnprotectMetadata(protectedBlob, installationId);
            if (actualPlaintext.Length != expectedPlaintext.Length ||
                !CryptographicOperations.FixedTimeEquals(actualPlaintext, expectedPlaintext))
            {
                throw new CryptographicException("The existing O-46 runtime metadata does not match the recoverable provisioning Intent.");
            }
        }
        finally
        {
            if (actualPlaintext is not null) CryptographicOperations.ZeroMemory(actualPlaintext);
            if (protectedBlob is not null) CryptographicOperations.ZeroMemory(protectedBlob);
            if (fileBytes is not null) CryptographicOperations.ZeroMemory(fileBytes);

            Exception? restoreFailure = null;
            try
            {
                if (fileTemporarilyOpened && File.Exists(targetPath))
                    SetFileAcl(targetPath, serviceSid);
            }
            catch (Exception exception)
            {
                restoreFailure = exception;
            }

            try
            {
                if (directoryTemporarilyOpened && Directory.Exists(targetDirectory))
                    SetFinalDirectoryAcl(targetDirectory, serviceSid);
            }
            catch (Exception exception)
            {
                restoreFailure = restoreFailure is null
                    ? exception
                    : new AggregateException(restoreFailure, exception);
            }

            if (restoreFailure is not null)
                throw new UnauthorizedAccessException(
                    "The O-46 runtime metadata final DACL could not be restored after Setup readback; provisioning remains fail-closed.",
                    restoreFailure);

            ValidateDirectoryAndFileAcl(targetDirectory, targetPath, serviceSid);
        }
    }

    internal static void ValidateDirectoryAndFileAcl(
        string directory,
        string filePath,
        SecurityIdentifier serviceSid)
    {
        ValidateServiceSid(serviceSid);
        EnsureNoReparsePath(directory);
        EnsureNoReparsePath(filePath);

        var driveRoot = Path.GetPathRoot(directory)
            ?? throw new UnauthorizedAccessException("The O-46 secret path has no volume root.");
        if (!string.Equals(new DriveInfo(driveRoot).DriveFormat, "NTFS", StringComparison.OrdinalIgnoreCase))
            throw new UnauthorizedAccessException("O-46 TPM metadata requires NTFS ACL enforcement.");

        if (!Directory.Exists(directory) || !File.Exists(filePath))
            throw new FileNotFoundException("The O-46 TPM metadata directory or file is missing.");

        var directorySecurity = new DirectoryInfo(directory).GetAccessControl(
            AccessControlSections.Access | AccessControlSections.Owner);
        var fileSecurity = new FileInfo(filePath).GetAccessControl(
            AccessControlSections.Access | AccessControlSections.Owner);

        ValidateExactSecurity(directorySecurity, serviceSid, isDirectory: true);
        ValidateExactSecurity(fileSecurity, serviceSid, isDirectory: false);
    }

    internal static void ValidateExactSecurity(
        FileSystemSecurity security,
        SecurityIdentifier serviceSid,
        bool isDirectory)
    {
        ArgumentNullException.ThrowIfNull(security);
        ValidateServiceSid(serviceSid);
        if (!security.AreAccessRulesProtected)
            throw new UnauthorizedAccessException("The O-46 TPM metadata DACL is not protected from inheritance.");

        var owner = security.GetOwner(typeof(SecurityIdentifier)) as SecurityIdentifier;
        if (owner is null || !owner.Equals(SystemSid))
            throw new UnauthorizedAccessException("The O-46 TPM metadata owner must be LocalSystem.");

        var rules = security.GetAccessRules(true, true, typeof(SecurityIdentifier))
            .Cast<FileSystemAccessRule>()
            .ToArray();
        if (rules.Length != 2 || rules.Any(rule =>
                rule.IsInherited || rule.AccessControlType != AccessControlType.Allow))
        {
            throw new UnauthorizedAccessException("The O-46 TPM metadata DACL must contain exactly two explicit Allow ACEs.");
        }

        var serviceRule = rules.SingleOrDefault(rule => rule.IdentityReference.Equals(serviceSid));
        var systemRule = rules.SingleOrDefault(rule => rule.IdentityReference.Equals(SystemSid));
        if (serviceRule is null || systemRule is null)
            throw new UnauthorizedAccessException("The O-46 TPM metadata DACL contains a principal outside the exact Service/SYSTEM boundary.");

        // Windows ACL readback includes SYNCHRONIZE with file/directory
        // read access. Require exactly that mapped mask; no additional rights.
        var expectedServiceRights = (isDirectory
            ? FileSystemRights.ReadAndExecute
            : FileSystemRights.Read) | FileSystemRights.Synchronize;
        var expectedInheritance = isDirectory
            ? InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit
            : InheritanceFlags.None;

        if (serviceRule.FileSystemRights != expectedServiceRights ||
            systemRule.FileSystemRights != FileSystemRights.FullControl ||
            serviceRule.InheritanceFlags != expectedInheritance ||
            systemRule.InheritanceFlags != expectedInheritance ||
            serviceRule.PropagationFlags != PropagationFlags.None ||
            systemRule.PropagationFlags != PropagationFlags.None)
        {
            throw new UnauthorizedAccessException(
                $"The O-46 TPM metadata DACL differs from the fixed contract: serviceRights=0x{(int)serviceRule.FileSystemRights:X8}, systemRights=0x{(int)systemRule.FileSystemRights:X8}, expectedServiceRights=0x{(int)expectedServiceRights:X8}, serviceInheritance={serviceRule.InheritanceFlags}, systemInheritance={systemRule.InheritanceFlags}, expectedInheritance={expectedInheritance}, servicePropagation={serviceRule.PropagationFlags}, systemPropagation={systemRule.PropagationFlags}.");
        }
    }

    private static void SetTemporaryDirectoryAcl(string directory, SecurityIdentifier setupSid)
    {
        var security = new DirectorySecurity();
        security.SetAccessRuleProtection(true, false);
        security.SetOwner(setupSid);
        security.AddAccessRule(new FileSystemAccessRule(
            setupSid, FileSystemRights.Modify,
            InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit,
            PropagationFlags.None, AccessControlType.Allow));
        security.AddAccessRule(new FileSystemAccessRule(
            SystemSid, FileSystemRights.FullControl,
            InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit,
            PropagationFlags.None, AccessControlType.Allow));
        ApplyWithRestorePrivilege(() => new DirectoryInfo(directory).SetAccessControl(security));
    }

    private static void SetFinalDirectoryAcl(string directory, SecurityIdentifier serviceSid)
    {
        ApplyWithRestorePrivilege(() =>
            O46WindowsDpapiNtfsSecurity.SetSystemOwnedDirectoryAcl(
                directory,
                (serviceSid, FileSystemRights.ReadAndExecute),
                (SystemSid, FileSystemRights.FullControl)));
    }

    private static void SetFileAcl(string path, SecurityIdentifier serviceSid)
    {
        ApplyWithRestorePrivilege(() =>
            O46WindowsDpapiNtfsSecurity.SetSystemOwnedFileAcl(
                path,
                (serviceSid, FileSystemRights.Read),
                (SystemSid, FileSystemRights.FullControl)));
    }

    private static void SetTemporaryFileAcl(string path, SecurityIdentifier setupSid)
    {
        var security = new FileSecurity();
        security.SetAccessRuleProtection(true, false);
        security.SetOwner(setupSid);
        security.AddAccessRule(new FileSystemAccessRule(setupSid, FileSystemRights.FullControl, AccessControlType.Allow));
        security.AddAccessRule(new FileSystemAccessRule(SystemSid, FileSystemRights.FullControl, AccessControlType.Allow));
        ApplyWithRestorePrivilege(() => new FileInfo(path).SetAccessControl(security));
    }

    internal static byte[] ProtectMetadata(ReadOnlySpan<byte> plaintext, Guid installationId)
    {
        EnsureWindows();
        if (installationId == Guid.Empty)
            throw new ArgumentException("The O-46 InstallationId is required.", nameof(installationId));
        if (plaintext.IsEmpty || plaintext.Length > MaximumPlaintextBytes)
            throw new ArgumentOutOfRangeException(nameof(plaintext));

        var input = plaintext.ToArray();
        var entropy = CreateEntropy(installationId);
        try
        {
            return ProtectedData.Protect(input, entropy, DataProtectionScope.LocalMachine);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(input);
            CryptographicOperations.ZeroMemory(entropy);
        }
    }

    internal static byte[] UnprotectMetadata(ReadOnlySpan<byte> protectedBlob, Guid installationId)
    {
        EnsureWindows();
        if (installationId == Guid.Empty)
            throw new ArgumentException("The O-46 InstallationId is required.", nameof(installationId));
        if (protectedBlob.IsEmpty || protectedBlob.Length > MaximumProtectedBytes)
            throw new ArgumentOutOfRangeException(nameof(protectedBlob));

        var input = protectedBlob.ToArray();
        var entropy = CreateEntropy(installationId);
        try
        {
            var plaintext = ProtectedData.Unprotect(input, entropy, DataProtectionScope.LocalMachine);
            if (plaintext.Length is 0 or > MaximumPlaintextBytes)
            {
                CryptographicOperations.ZeroMemory(plaintext);
                throw new CryptographicException("The O-46 TPM metadata plaintext length is invalid.");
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
            $"MD-Gsm/O46/TPM-Authorization/DPAPI/LocalMachine/v1/{installationId:N}");
        try { return SHA256.HashData(context); }
        finally { CryptographicOperations.ZeroMemory(context); }
    }

    private static string ValidateDirectory(string directory, Guid installationId)
    {
        if (string.IsNullOrWhiteSpace(directory))
            throw new ArgumentException("The O-46 TPM metadata directory is required.", nameof(directory));

        var expected = Path.GetFullPath(Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
            "MD-Gsm", "IdentityAccess", "O46", "Secrets", installationId.ToString("N")));
        var actual = Path.GetFullPath(directory);
        if (!string.Equals(actual, expected, StringComparison.OrdinalIgnoreCase))
            throw new UnauthorizedAccessException("The O-46 TPM metadata directory is outside the fixed ProgramData installation path.");
        return actual;
    }

    private static void EnsureRuntimeServiceToken(SecurityIdentifier serviceSid)
    {
        using var identity = WindowsIdentity.GetCurrent(TokenAccessLevels.Query);
        if (identity.User is null || !identity.User.Equals(LocalServiceSid) ||
            identity.Groups is null || !identity.Groups.Contains(serviceSid))
        {
            throw new UnauthorizedAccessException(
                "O-46 TPM metadata can only be opened by LocalService with the exact MDGsmApi Service SID enabled in its token.");
        }
    }

    private static void ValidateServiceSid(SecurityIdentifier serviceSid)
    {
        ArgumentNullException.ThrowIfNull(serviceSid);
        if (!serviceSid.Value.StartsWith("S-1-5-80-", StringComparison.Ordinal))
            throw new ArgumentException("The O-46 metadata ACL must bind to a Windows Service SID.", nameof(serviceSid));
    }

    private static void EnsureNoReparsePath(string path)
    {
        var full = Path.GetFullPath(path);
        if (File.Exists(full) &&
            (File.GetAttributes(full) & FileAttributes.ReparsePoint) != 0)
            throw new UnauthorizedAccessException("The O-46 metadata file is a reparse point.");

        var current = new DirectoryInfo(File.Exists(full) ? Path.GetDirectoryName(full)! : full);
        while (current is not null)
        {
            if (current.Exists && (current.Attributes & FileAttributes.ReparsePoint) != 0)
                throw new UnauthorizedAccessException("The O-46 metadata path contains a reparse-point directory.");
            current = current.Parent;
        }
    }

    private static void MoveFileWriteThrough(string source, string destination)
    {
        if (!Native.MoveFileEx(source, destination, MoveFileWriteThroughFlag))
            throw new Win32Exception(Marshal.GetLastWin32Error(), "The O-46 TPM metadata file could not be atomically published.");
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
            throw new Win32Exception(Marshal.GetLastWin32Error(), "Could not open Setup token for O-46 ACL provisioning.");

        try
        {
            if (!Native.LookupPrivilegeValue(null, "SeRestorePrivilege", out var luid))
                throw new Win32Exception(Marshal.GetLastWin32Error(), "Could not resolve SeRestorePrivilege for O-46 ACL provisioning.");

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
                    "The elevated Setup identity does not hold SeRestorePrivilege; refusing to assign LocalSystem ownership.");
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
                    Marshal.GetLastWin32Error(), "Could not restore Setup token privileges after O-46 ACL provisioning.");
                if (applyFailure is not null)
                    throw new AggregateException("O-46 ACL update failed and SeRestorePrivilege could not be restored.", applyFailure, restoreFailure);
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
            throw new PlatformNotSupportedException("O-46 TPM metadata protection requires Windows DPAPI and NTFS.");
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
