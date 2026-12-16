using System.Diagnostics;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Security.Cryptography;
using MDGsm.Application.Setup;
using System.Text.Json;

namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

/// <summary>
/// Creates or validates the machine-owned first-run state consumed by the
/// O-46 Owner receipt writer. Repair is verification-only: this operation never
/// replaces an existing InstallationId, SetupOperationId, receipt or status.
/// </summary>
[SupportedOSPlatform("windows")]
public static class O46CentralSetupStateProvisioner
{
    private const string ServiceName = "MDGsmApi";
    private const uint TokenAdjustPrivileges = 0x0020;
    private const uint TokenQuery = 0x0008;
    private const uint SePrivilegeEnabled = 0x00000002;
    private const int ErrorNotAllAssigned = 1300;
    private static readonly SecurityIdentifier SystemSid =
        new(WellKnownSidType.LocalSystemSid, null);
    private static readonly string RestorePrivilegeMutexName =
        @"Local\MDGsm.SeRestorePrivilege.ProcessToken." +
        Environment.ProcessId.ToString(CultureInfo.InvariantCulture);

    /// <summary>
    /// Initializes the durable state for the exact InstallationId and original
    /// elevated Setup SID. Returns CREATED or ALREADY_EXACT for installer logging.
    /// </summary>
    public static string Initialize(string installationIdText, string setupSidText)
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("Central Setup lifecycle state provisioning is Windows-only.");
        var installationId = ParseUuidV7(installationIdText, "InstallationId");
        SecurityIdentifier setupSid;
        try { setupSid = new SecurityIdentifier(setupSidText); }
        catch (ArgumentException exception)
        {
            throw new ArgumentException("The original Setup SID is invalid.", nameof(setupSidText), exception);
        }
        if (setupSid.Equals(SystemSid))
            throw new ArgumentException("The original Setup SID must be the exact interactive Setup identity, not SYSTEM.", nameof(setupSidText));

        using var identity = WindowsIdentity.GetCurrent(TokenAccessLevels.Query);
        var isExactOriginalSetupIdentity =
            identity.User is not null &&
            identity.User.Equals(setupSid) &&
            new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator);
        if (!isExactOriginalSetupIdentity && !identity.IsSystem)
        {
            throw new UnauthorizedAccessException(
                "Central Setup state may be initialized only by the exact original elevated Setup identity persisted by PostgreSQL or its privileged LocalSystem Setup executor.");
        }

        var serviceSid = new NTAccount("NT SERVICE", ServiceName)
            .Translate(typeof(SecurityIdentifier)) as SecurityIdentifier
            ?? throw new InvalidOperationException("The MDGsmApi Windows Service SID could not be resolved.");
        if (!serviceSid.Value.StartsWith("S-1-5-80-", StringComparison.Ordinal) ||
            serviceSid.Equals(setupSid) || serviceSid.Equals(SystemSid))
        {
            throw new InvalidOperationException("The resolved MDGsmApi Service SID is invalid or overlaps another Setup principal.");
        }

        var setupDirectory = Path.GetFullPath(Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
            "MD-Gsm", "Provisioning", "Setup"));
        var statePath = Path.Combine(setupDirectory, "setup-state.json");

        return WithRestorePrivilege(() =>
        {
            EnsureNoReparsePath(setupDirectory, expectDirectory: true);
            EnsureProtectedDirectory(setupDirectory, setupSid, serviceSid);
            EnsureNoReparsePath(statePath, expectDirectory: false);

            if (File.Exists(statePath))
            {
                ValidateFileSecurity(statePath, setupSid, serviceSid);
                var existing = ReadState(statePath);
                O46CentralSetupStateDocument.Validate(existing, installationId);
                CryptographicOperations.ZeroMemory(existing);
                return "ALREADY_EXACT";
            }

            var bytes = O46CentralSetupStateDocument.CreateInitialState(installationId);
            var temporaryPath = statePath + "." + Guid.NewGuid().ToString("N") + ".tmp";
            try
            {
                using (var stream = new FileStream(
                    temporaryPath,
                    FileMode.CreateNew,
                    FileAccess.Write,
                    FileShare.None,
                    4096,
                    FileOptions.WriteThrough))
                {
                    stream.Write(bytes);
                    stream.Flush(flushToDisk: true);
                }

                ApplyFileSecurity(temporaryPath, setupSid, serviceSid);
                ValidateFileSecurity(temporaryPath, setupSid, serviceSid);
                try
                {
                    // Same-directory rename is atomic and never replaces an
                    // existing lifecycle file. A concurrent creator is verified
                    // against the same InstallationId instead of being overwritten.
                    File.Move(temporaryPath, statePath, overwrite: false);
                    temporaryPath = string.Empty;
                    ValidateFileSecurity(statePath, setupSid, serviceSid);
                    var committed = ReadState(statePath);
                    try { O46CentralSetupStateDocument.Validate(committed, installationId); }
                    finally { CryptographicOperations.ZeroMemory(committed); }
                    return "CREATED";
                }
                catch (IOException) when (File.Exists(statePath))
                {
                    ValidateFileSecurity(statePath, setupSid, serviceSid);
                    var raced = ReadState(statePath);
                    try { O46CentralSetupStateDocument.Validate(raced, installationId); }
                    finally { CryptographicOperations.ZeroMemory(raced); }
                    return "ALREADY_EXACT";
                }
            }
            finally
            {
                CryptographicOperations.ZeroMemory(bytes);
                if (!string.IsNullOrEmpty(temporaryPath))
                {
                    try { File.Delete(temporaryPath); } catch { }
                }
            }
        });
    }

    private static void EnsureProtectedDirectory(
        string path,
        SecurityIdentifier setupSid,
        SecurityIdentifier serviceSid)
    {
        if (!Directory.Exists(path))
        {
            var security = new DirectorySecurity();
            security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
            security.SetOwner(SystemSid);
            var inheritance = InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit;
            AddFullControlRule(security, SystemSid, inheritance);
            AddFullControlRule(security, serviceSid, inheritance);
            AddFullControlRule(security, setupSid, inheritance);
            new DirectoryInfo(path).Create(security);
        }

        if (!Directory.Exists(path))
            throw new DirectoryNotFoundException("The protected Central Setup lifecycle directory could not be created.");
        ValidateDirectorySecurity(path, setupSid, serviceSid);
    }

    private static void ApplyFileSecurity(
        string path,
        SecurityIdentifier setupSid,
        SecurityIdentifier serviceSid)
    {
        var security = new FileSecurity();
        security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
        security.SetOwner(SystemSid);
        AddFullControlRule(security, SystemSid, InheritanceFlags.None);
        AddFullControlRule(security, serviceSid, InheritanceFlags.None);
        AddFullControlRule(security, setupSid, InheritanceFlags.None);
        new FileInfo(path).SetAccessControl(security);
    }

    private static void ValidateDirectorySecurity(
        string path,
        SecurityIdentifier setupSid,
        SecurityIdentifier serviceSid)
    {
        var security = new DirectoryInfo(path).GetAccessControl(
            AccessControlSections.Access | AccessControlSections.Owner);
        ValidateExactSecurity(security, setupSid, serviceSid, isDirectory: true);
    }

    private static void ValidateFileSecurity(
        string path,
        SecurityIdentifier setupSid,
        SecurityIdentifier serviceSid)
    {
        var security = new FileInfo(path).GetAccessControl(
            AccessControlSections.Access | AccessControlSections.Owner);
        ValidateExactSecurity(security, setupSid, serviceSid, isDirectory: false);
    }

    private static void ValidateExactSecurity(
        FileSystemSecurity security,
        SecurityIdentifier setupSid,
        SecurityIdentifier serviceSid,
        bool isDirectory)
    {
        if (!security.AreAccessRulesProtected)
            throw new UnauthorizedAccessException("Central Setup lifecycle state DACL inheritance must be protected.");
        var owner = security.GetOwner(typeof(SecurityIdentifier)) as SecurityIdentifier;
        if (owner is null || !owner.Equals(SystemSid))
            throw new UnauthorizedAccessException("Central Setup lifecycle state owner must be SYSTEM.");

        var rules = security.GetAccessRules(true, true, typeof(SecurityIdentifier))
            .Cast<FileSystemAccessRule>()
            .ToArray();
        if (rules.Length != 3 ||
            rules.Any(rule => rule.IsInherited || rule.AccessControlType != AccessControlType.Allow))
        {
            throw new UnauthorizedAccessException(
                "Central Setup lifecycle state must contain only explicit SYSTEM, MDGsmApi Service SID and original Setup SID Allow ACEs.");
        }

        var expectedInheritance = isDirectory
            ? InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit
            : InheritanceFlags.None;
        foreach (var sid in new[] { SystemSid, serviceSid, setupSid })
        {
            var rule = rules.SingleOrDefault(candidate => candidate.IdentityReference.Equals(sid));
            if (rule is null ||
                rule.FileSystemRights != FileSystemRights.FullControl ||
                rule.InheritanceFlags != expectedInheritance ||
                rule.PropagationFlags != PropagationFlags.None)
            {
                throw new UnauthorizedAccessException(
                    "Central Setup lifecycle state ACL differs from the exact three-principal contract.");
            }
        }
    }

    private static void AddFullControlRule(
        FileSystemSecurity security,
        SecurityIdentifier sid,
        InheritanceFlags inheritance) =>
        security.AddAccessRule(new FileSystemAccessRule(
            sid,
            FileSystemRights.FullControl,
            inheritance,
            PropagationFlags.None,
            AccessControlType.Allow));

    private static void EnsureNoReparsePath(string path, bool expectDirectory)
    {
        var fullPath = Path.GetFullPath(path);
        var root = Path.GetPathRoot(fullPath)
            ?? throw new InvalidOperationException("The Central Setup path has no volume root.");
        var current = root;
        var components = fullPath[root.Length..]
            .Split(new[] { Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar },
                StringSplitOptions.RemoveEmptyEntries);

        for (var index = 0; index < components.Length; index++)
        {
            current = Path.Combine(current, components[index]);
            FileAttributes attributes;
            try { attributes = File.GetAttributes(current); }
            catch (FileNotFoundException) { continue; }
            catch (DirectoryNotFoundException) { continue; }

            if ((attributes & FileAttributes.ReparsePoint) != 0)
                throw new UnauthorizedAccessException("The Central Setup lifecycle path contains a reparse point.");
            var isDirectory = (attributes & FileAttributes.Directory) != 0;
            var isTarget = index == components.Length - 1;
            if (isTarget && isDirectory != expectDirectory)
                throw new IOException("The Central Setup lifecycle path component has an unexpected file-system type.");
            if (!isTarget && !isDirectory)
                throw new IOException("A Central Setup lifecycle parent path component is not a directory.");
        }
    }

    private static byte[] ReadState(string path)
    {
        var info = new FileInfo(path);
        if (!info.Exists || info.Length is <= 0 or > 64 * 1024)
            throw new InvalidDataException("The Central Setup lifecycle state is missing or outside its fixed size limit.");
        var bytes = File.ReadAllBytes(path);
        if (bytes.Length is <= 0 or > 64 * 1024)
        {
            CryptographicOperations.ZeroMemory(bytes);
            throw new InvalidDataException("The Central Setup lifecycle state changed size while being read.");
        }
        return bytes;
    }

    private static Guid ParseUuidV7(string value, string name)
    {
        if (!Guid.TryParseExact(value, "D", out var parsed) ||
            parsed == Guid.Empty ||
            parsed.ToString("D")[14] != '7' ||
            parsed.ToString("D")[19] is not ('8' or '9' or 'a' or 'b'))
        {
            throw new ArgumentException("The Central Setup " + name + " must be a non-empty RFC 9562 UUIDv7.", name);
        }
        return parsed;
    }

    private static T WithRestorePrivilege<T>(Func<T> action)
    {
        ArgumentNullException.ThrowIfNull(action);
        using var mutex = new Mutex(false, RestorePrivilegeMutexName);
        try { mutex.WaitOne(); }
        catch (AbandonedMutexException) { }

        try
        {
            using var process = Process.GetCurrentProcess();
            if (!Native.OpenProcessToken(process.Handle, TokenAdjustPrivileges | TokenQuery, out var token))
                throw new System.ComponentModel.Win32Exception(
                    Marshal.GetLastWin32Error(), "Could not open the original elevated Setup token.");

            try
            {
                if (!Native.LookupPrivilegeValue(null, "SeRestorePrivilege", out var luid))
                    throw new System.ComponentModel.Win32Exception(
                        Marshal.GetLastWin32Error(), "Could not resolve SeRestorePrivilege.");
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
                        "The original elevated Setup identity lacks SeRestorePrivilege; refusing to assign SYSTEM ownership.");
                }

                T? result = default;
                Exception? failure = null;
                try { result = action(); }
                catch (Exception exception) { failure = exception; }

                var previousState = previous;
                if (!Native.AdjustTokenPrivileges(
                        token, false, ref previousState, (uint)Marshal.SizeOf<TokenPrivileges>(),
                        out _, out _))
                {
                    var restoreFailure = new System.ComponentModel.Win32Exception(
                        Marshal.GetLastWin32Error(), "Could not restore the original Setup token privilege state.");
                    if (failure is not null)
                        throw new AggregateException("Central Setup lifecycle provisioning failed and token privileges could not be restored.", failure, restoreFailure);
                    throw restoreFailure;
                }

                if (failure is not null)
                    System.Runtime.ExceptionServices.ExceptionDispatchInfo.Capture(failure).Throw();
                return result!;
            }
            finally
            {
                _ = Native.CloseHandle(token);
            }
        }
        finally
        {
            mutex.ReleaseMutex();
        }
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

/// <summary>
/// Portable schema codec for the installer-owned Central Setup lifecycle file.
/// </summary>
public static class O46CentralSetupStateDocument
{
    private static readonly string[] KnownStatuses =
    [
        "NotStarted", "OwnerBound", "OrganizationCreated",
        "InitialFiscalPeriodCreated", "Completed", "RecoveryRequired"
    ];

    public static byte[] CreateInitialState(Guid installationId)
    {
        if (installationId == Guid.Empty ||
            installationId.ToString("D")[14] != '7' ||
            installationId.ToString("D")[19] is not ('8' or '9' or 'a' or 'b'))
        {
            throw new ArgumentException("A valid RFC 9562 UUIDv7 InstallationId is required.", nameof(installationId));
        }

        var now = DateTimeOffset.UtcNow.ToString("O", CultureInfo.InvariantCulture);
        var state = new
        {
            SchemaVersion = 1,
            InstallationId = installationId.ToString("D"),
            SetupOperationId = Guid.CreateVersion7().ToString("D"),
            Status = "NotStarted",
            Receipts = new Dictionary<string, object>(),
            RecoveryReason = (string?)null,
            CreatedAtUtc = now,
            UpdatedAtUtc = now,
            CompletedAtUtc = (string?)null
        };
        return JsonSerializer.SerializeToUtf8Bytes(state, new JsonSerializerOptions
        {
            WriteIndented = true
        });
    }

    public static Guid ReadSetupOperationId(ReadOnlySpan<byte> content, Guid expectedInstallationId) =>
        ReadSetupOperationIdCore(content, expectedInstallationId, allowRecoveryForStartup: false);

    /// <summary>
    /// Returns only the installer-owned operation identity so the API process
    /// can start its read-only recovery path. This is not authorization for an
    /// Owner claim or any business-module command.
    /// </summary>
    public static Guid ReadSetupOperationIdForServiceStartup(
        ReadOnlySpan<byte> content,
        Guid expectedInstallationId) =>
        ReadSetupOperationIdCore(content, expectedInstallationId, allowRecoveryForStartup: true);

    private static Guid ReadSetupOperationIdCore(
        ReadOnlySpan<byte> content,
        Guid expectedInstallationId,
        bool allowRecoveryForStartup)
    {
        Validate(content, expectedInstallationId);
        var copy = content.ToArray();
        try
        {
            using var document = JsonDocument.Parse(copy, new JsonDocumentOptions
            {
                MaxDepth = 8,
                AllowTrailingCommas = false,
                CommentHandling = JsonCommentHandling.Disallow
            });
            var root = document.RootElement;
            var setupOperationId = ReadUuidV7(root, "SetupOperationId");
            var status = root.GetProperty("Status").GetString();
            if (string.Equals(status, "RecoveryRequired", StringComparison.Ordinal))
            {
                if (!allowRecoveryForStartup)
                    throw new InvalidDataException("The Central Setup lifecycle requires recovery; normal Owner mutation is blocked.");
                return setupOperationId;
            }

            if (!string.Equals(status, "NotStarted", StringComparison.Ordinal))
                ValidateCommittedOwnerReceipt(root.GetProperty("Receipts"), expectedInstallationId, setupOperationId);

            return setupOperationId;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(copy);
        }
    }

    private static void ValidateCommittedOwnerReceipt(
        JsonElement receipts,
        Guid installationId,
        Guid setupOperationId)
    {
        if (!receipts.TryGetProperty("OwnerBound", out var ownerReceipt) ||
            ownerReceipt.ValueKind != JsonValueKind.Object ||
            !ownerReceipt.TryGetProperty("Status", out var ownerStatus) ||
            ownerStatus.ValueKind != JsonValueKind.String ||
            !string.Equals(ownerStatus.GetString(), "Committed", StringComparison.Ordinal) ||
            ReadUuidV7(ownerReceipt, "InstallationId") != installationId ||
            ReadUuidV7(ownerReceipt, "SetupOperationId") != setupOperationId ||
            ReadUuidV7(ownerReceipt, "ReceiptId") != setupOperationId ||
            ReadUuidV7(ownerReceipt, "AccountId") == Guid.Empty)
        {
            throw new InvalidDataException("The Central Setup lifecycle has no exact, committed OwnerBound receipt for its immutable operation.");
        }
    }

    public static void Validate(ReadOnlySpan<byte> content, Guid expectedInstallationId)
    {
        if (content.Length is <= 0 or > 64 * 1024)
            throw new InvalidDataException("The Central Setup lifecycle state length is invalid.");
        if (expectedInstallationId == Guid.Empty ||
            expectedInstallationId.ToString("D")[14] != '7' ||
            expectedInstallationId.ToString("D")[19] is not ('8' or '9' or 'a' or 'b'))
            throw new ArgumentException("The expected InstallationId must be RFC 9562 UUIDv7.", nameof(expectedInstallationId));

        var copy = content.ToArray();
        try
        {
            using var document = JsonDocument.Parse(copy, new JsonDocumentOptions
            {
                MaxDepth = 8,
                AllowTrailingCommas = false,
                CommentHandling = JsonCommentHandling.Disallow
            });
            EnsureUniqueProperties(document.RootElement);
            if (document.RootElement.ValueKind != JsonValueKind.Object)
                throw new InvalidDataException("The Central Setup lifecycle state root must be an object.");

            var root = document.RootElement;
            if (!root.TryGetProperty("SchemaVersion", out var schema) ||
                schema.ValueKind != JsonValueKind.Number || !schema.TryGetInt32(out var schemaVersion) ||
                schemaVersion is not (1 or 2))
                throw new InvalidDataException("The Central Setup lifecycle schema version is unsupported.");

            var storedInstallationId = ReadUuidV7(root, "InstallationId");
            if (storedInstallationId != expectedInstallationId)
                throw new InvalidDataException("The Central Setup lifecycle state belongs to another installation.");
            _ = ReadUuidV7(root, "SetupOperationId");

            if (!root.TryGetProperty("Status", out var statusElement) ||
                statusElement.ValueKind != JsonValueKind.String ||
                statusElement.GetString() is not { } status ||
                !KnownStatuses.Contains(status, StringComparer.Ordinal))
                throw new InvalidDataException("The Central Setup lifecycle status is missing or unsupported.");

            if (!root.TryGetProperty("Receipts", out var receipts) ||
                receipts.ValueKind != JsonValueKind.Object)
                throw new InvalidDataException("The Central Setup lifecycle receipt collection is missing or malformed.");
            if (status == "NotStarted" && receipts.EnumerateObject().Any())
                throw new InvalidDataException("A NotStarted Central Setup lifecycle cannot contain committed receipts.");


            ValidateTimestamp(root, "CreatedAtUtc");
            ValidateTimestamp(root, "UpdatedAtUtc");

            if (schemaVersion == 2)
                ValidateVersionTwo(root, expectedInstallationId, storedInstallationId);

        }
        finally
        {
            CryptographicOperations.ZeroMemory(copy);
        }
    }


    private static void ValidateVersionTwo(
        JsonElement root,
        Guid expectedInstallationId,
        Guid storedInstallationId)
    {
        if (storedInstallationId != expectedInstallationId)
            throw new InvalidDataException("Central Setup installation identity mismatch.");

        if (!root.TryGetProperty("Version", out var versionElement) ||
            versionElement.ValueKind != JsonValueKind.Number ||
            !versionElement.TryGetInt64(out var version) || version < 0)
            throw new InvalidDataException("Central Setup lifecycle Version must be a non-negative integer.");

        var status = root.GetProperty("Status").GetString()
            ?? throw new InvalidDataException("Central Setup lifecycle Status is missing.");
        var receipts = root.GetProperty("Receipts");
        var operationId = ReadUuidV7(root, "SetupOperationId");
        ValidateFirstRunInputs(root, expectedInstallationId, operationId);

        var recoveryCode = root.TryGetProperty("RecoveryCode", out var recoveryElement) &&
            recoveryElement.ValueKind == JsonValueKind.String
            ? recoveryElement.GetString()
            : null;
        if (status == "RecoveryRequired")
        {
            if (string.IsNullOrWhiteSpace(recoveryCode) ||
                recoveryCode!.Length > 64 ||
                recoveryCode.Any(char.IsControl))
                throw new InvalidDataException("RecoveryRequired Central Setup state needs a bounded non-secret RecoveryCode.");
        }
        else if (recoveryCode is not null)
        {
            throw new InvalidDataException("RecoveryCode is only valid for a RecoveryRequired state.");
        }

        var owner = FindReceipt(receipts, "OwnerBound");
        var organization = FindReceipt(receipts, "OrganizationCreated");
        var fiscalPeriod = FindReceipt(receipts, "InitialFiscalPeriodCreated");
        var completed = FindReceipt(receipts, "Completed");
        var hasOwner = owner is not null;
        var hasOrganization = organization is not null;
        var hasFiscalPeriod = fiscalPeriod is not null;
        var hasCompleted = completed is not null;
        var anyReceipt = hasOwner || hasOrganization || hasFiscalPeriod || hasCompleted;

        if (hasOrganization && !hasOwner)
            throw new InvalidDataException("OrganizationCreated receipt cannot exist without OwnerBound.");
        if (hasFiscalPeriod && !hasOrganization)
            throw new InvalidDataException("InitialFiscalPeriodCreated receipt cannot exist without OrganizationCreated.");
        if (hasCompleted && (!hasOwner || !hasOrganization || !hasFiscalPeriod))
            throw new InvalidDataException("Completed receipt requires the full contiguous module receipt prefix.");

        switch (status)
        {
            case "NotStarted":
                if (anyReceipt)
                    throw new InvalidDataException("NotStarted Central Setup state cannot contain committed receipts.");
                break;
            case "OwnerBound":
                if (!hasOwner || hasOrganization || hasFiscalPeriod || hasCompleted)
                    throw new InvalidDataException("OwnerBound status must contain exactly the OwnerBound receipt.");
                break;
            case "OrganizationCreated":
                if (!hasOwner || !hasOrganization || hasFiscalPeriod || hasCompleted)
                    throw new InvalidDataException("OrganizationCreated status must contain exactly the Owner and Organization receipts.");
                break;
            case "InitialFiscalPeriodCreated":
                if (!hasOwner || !hasOrganization || !hasFiscalPeriod || hasCompleted)
                    throw new InvalidDataException("InitialFiscalPeriodCreated status must contain the contiguous Owner, Organization and FiscalPeriod receipts.");
                break;
            case "Completed":
                if (!hasOwner || !hasOrganization || !hasFiscalPeriod || !hasCompleted)
                    throw new InvalidDataException("Completed status must contain every required module receipt.");
                break;
            case "RecoveryRequired":
                if (hasCompleted)
                    throw new InvalidDataException("A terminal Completed receipt cannot be downgraded to RecoveryRequired.");
                break;
            default:
                throw new InvalidDataException("Central Setup lifecycle Status is unsupported.");
        }

        Guid? accountId = null;
        Guid? organizationId = null;
        if (owner is not null)
        {
            ValidateReceiptCommon(owner.Value, expectedInstallationId, operationId);
            if (!string.Equals(RequireString(owner.Value, "Owner"), "IdentityAccess", StringComparison.Ordinal))
                throw new InvalidDataException("OwnerBound receipt must be owned by IdentityAccess.");
            if (ReadUuidV7(owner.Value, "ReceiptId") != operationId)
                throw new InvalidDataException("IdentityAccess Owner receipt ID must equal SetupOperationId.");
            accountId = ReadUuidV7(owner.Value, "AccountId");
        }

        if (organization is not null)
        {
            ValidateReceiptCommon(organization.Value, expectedInstallationId, operationId);
            if (!string.Equals(RequireString(organization.Value, "Owner"), "Organization", StringComparison.Ordinal))
                throw new InvalidDataException("OrganizationCreated receipt must be owned by Organization.");
            organizationId = ReadUuidV7(organization.Value, "OrganizationId");
            _ = ReadUuidV7(organization.Value, "OrganizationUnitId");
            _ = ReadUuidV7(organization.Value, "BranchId");
            _ = ReadUuidV7(organization.Value, "WarehouseId");
            if (accountId is null || ReadUuidV7(organization.Value, "OwnerAccountId") != accountId.Value)
                throw new InvalidDataException("Organization OwnerAccountId does not match the IdentityAccess AccountId.");
            _ = ReadUuidV7(organization.Value, "AccountBranchAssignmentId");
            _ = ReadUuidV7(organization.Value, "AccountWarehouseAssignmentId");
        }

        if (fiscalPeriod is not null)
        {
            ValidateReceiptCommon(fiscalPeriod.Value, expectedInstallationId, operationId);
            if (!string.Equals(RequireString(fiscalPeriod.Value, "Owner"), "Accounting", StringComparison.Ordinal))
                throw new InvalidDataException("InitialFiscalPeriodCreated receipt must be owned by Accounting.");
            if (organizationId is null || ReadUuidV7(fiscalPeriod.Value, "OrganizationId") != organizationId.Value)
                throw new InvalidDataException("FiscalPeriod receipt is not bound to the committed OrganizationId.");
            _ = ReadUuidV7(fiscalPeriod.Value, "FiscalPeriodId");
        }

        if (completed is not null)
        {
            ValidateReceiptCommon(completed.Value, expectedInstallationId, operationId);
            if (!string.Equals(RequireString(completed.Value, "Owner"), "Platform", StringComparison.Ordinal))
                throw new InvalidDataException("Completed receipt must be owned by Platform.");
            if (ReadUuidV7(completed.Value, "AccountId") != accountId ||
                ReadUuidV7(completed.Value, "OwnerAccountId") != accountId ||
                ReadUuidV7(completed.Value, "OrganizationId") != organizationId ||
                ReadUuidV7(completed.Value, "OrganizationUnitId") != ReadUuidV7(organization!.Value, "OrganizationUnitId") ||
                ReadUuidV7(completed.Value, "BranchId") != ReadUuidV7(organization.Value, "BranchId") ||
                ReadUuidV7(completed.Value, "WarehouseId") != ReadUuidV7(organization.Value, "WarehouseId") ||
                ReadUuidV7(completed.Value, "AccountBranchAssignmentId") != ReadUuidV7(organization.Value, "AccountBranchAssignmentId") ||
                ReadUuidV7(completed.Value, "AccountWarehouseAssignmentId") != ReadUuidV7(organization.Value, "AccountWarehouseAssignmentId") ||
                ReadUuidV7(completed.Value, "FiscalPeriodId") != ReadUuidV7(fiscalPeriod!.Value, "FiscalPeriodId"))
                throw new InvalidDataException("Platform Completed receipt references do not match all module-owned receipts.");
            ValidateTimestamp(root, "CompletedAtUtc");
        }
        else if (root.TryGetProperty("CompletedAtUtc", out var completedAt) &&
                 completedAt.ValueKind != JsonValueKind.Null)
        {
            throw new InvalidDataException("A non-Completed lifecycle cannot carry CompletedAtUtc.");
        }

        var committedStage = hasCompleted ? InitialSetupStage.Completed
            : hasFiscalPeriod ? InitialSetupStage.InitialFiscalPeriodCreated
            : hasOrganization ? InitialSetupStage.OrganizationCreated
            : hasOwner ? InitialSetupStage.OwnerBound
            : InitialSetupStage.NotStarted;

        if (root.TryGetProperty("PendingAttempt", out var pending) &&
            pending.ValueKind != JsonValueKind.Null)
        {
            if (pending.ValueKind != JsonValueKind.Object)
                throw new InvalidDataException("PendingAttempt must be null or a JSON object.");
            if (ReadUuidV7(pending, "InstallationId") != expectedInstallationId ||
                ReadUuidV7(pending, "SetupOperationId") != operationId)
                throw new InvalidDataException("PendingAttempt is bound to another installation or operation.");
            _ = ReadUuidV7(pending, "AttemptId");
            _ = ReadUuidV7(pending, "ProcessInstanceId");

            var expectedStageText = RequireString(pending, "ExpectedStage");
            var expectedOwnerText = RequireString(pending, "ExpectedOwner");
            if (!Enum.TryParse<InitialSetupStage>(expectedStageText, false, out var expectedStage) ||
                expectedStage is InitialSetupStage.NotStarted or InitialSetupStage.RecoveryRequired ||
                !Enum.TryParse<SetupReceiptOwner>(expectedOwnerText, false, out var expectedOwner))
                throw new InvalidDataException("PendingAttempt stage or owner is invalid.");
            var requiredOwner = expectedStage switch
            {
                InitialSetupStage.OwnerBound => SetupReceiptOwner.IdentityAccess,
                InitialSetupStage.OrganizationCreated => SetupReceiptOwner.Organization,
                InitialSetupStage.InitialFiscalPeriodCreated => SetupReceiptOwner.Accounting,
                InitialSetupStage.Completed => SetupReceiptOwner.Platform,
                _ => throw new InvalidDataException("PendingAttempt expected stage is unsupported.")
            };
            if (expectedOwner != requiredOwner)
                throw new InvalidDataException("PendingAttempt owner does not own its expected stage.");

            var fingerprint = RequireString(pending, "PayloadFingerprint");
            if (fingerprint.Length != 64 || fingerprint.Any(c => !Uri.IsHexDigit(c)))
                throw new InvalidDataException("PendingAttempt fingerprint must be a SHA-256 hexadecimal digest.");
            ValidateTimestamp(pending, "StartedAtUtc");
            var attemptStatus = RequireString(pending, "Status");
            if (attemptStatus is not ("InProgress" or "OutcomeUnknown"))
                throw new InvalidDataException("PendingAttempt status is unsupported.");
            if (status == "RecoveryRequired" && attemptStatus != "OutcomeUnknown")
                throw new InvalidDataException("A RecoveryRequired pending attempt must be OutcomeUnknown.");
            if (status == "Completed")
                throw new InvalidDataException("Completed Central Setup state cannot retain a pending attempt.");

            var nextStage = committedStage switch
            {
                InitialSetupStage.NotStarted => InitialSetupStage.OwnerBound,
                InitialSetupStage.OwnerBound => InitialSetupStage.OrganizationCreated,
                InitialSetupStage.OrganizationCreated => InitialSetupStage.InitialFiscalPeriodCreated,
                InitialSetupStage.InitialFiscalPeriodCreated => InitialSetupStage.Completed,
                _ => throw new InvalidDataException("Completed lifecycle cannot have a next pending attempt.")
            };
            if (expectedStage != committedStage && expectedStage != nextStage)
                throw new InvalidDataException("PendingAttempt must target the current projected receipt or the exact next lifecycle stage.");

            var pendingReceipt = expectedStage switch
            {
                InitialSetupStage.OwnerBound => owner,
                InitialSetupStage.OrganizationCreated => organization,
                InitialSetupStage.InitialFiscalPeriodCreated => fiscalPeriod,
                InitialSetupStage.Completed => completed,
                _ => null
            };
            if (pendingReceipt is not null &&
                !string.Equals(RequireString(pendingReceipt.Value, "PayloadFingerprint"), fingerprint, StringComparison.OrdinalIgnoreCase))
                throw new InvalidDataException("PendingAttempt fingerprint differs from the module receipt already projected for the same stage.");
        }

        if (version == 0 && (status != "NotStarted" || anyReceipt ||
            (root.TryGetProperty("PendingAttempt", out var zeroPending) && zeroPending.ValueKind != JsonValueKind.Null)))
            throw new InvalidDataException("A non-empty lifecycle must have a positive Version.");
        foreach (var receipt in receipts.EnumerateObject())
        {
            if (receipt.Name is not ("OwnerBound" or "OrganizationCreated" or "InitialFiscalPeriodCreated" or "Completed"))
                throw new InvalidDataException("Central Setup contains an unknown module receipt key.");
            if (receipt.Value.ValueKind != JsonValueKind.Object)
                throw new InvalidDataException("Central Setup module receipt must be an object.");
        }
    }

    private static JsonElement? FindReceipt(JsonElement receipts, string name) =>
        receipts.TryGetProperty(name, out var receipt) ? receipt : null;

    private static void ValidateFirstRunInputs(
        JsonElement root,
        Guid expectedInstallationId,
        Guid setupOperationId)
    {
        if (!root.TryGetProperty("FirstRunInputs", out var inputs) ||
            inputs.ValueKind == JsonValueKind.Null)
            return;
        if (inputs.ValueKind != JsonValueKind.Object ||
            !inputs.TryGetProperty("ContractVersion", out var contractVersion) ||
            contractVersion.ValueKind != JsonValueKind.Number ||
            !contractVersion.TryGetInt32(out var version) ||
            version != 1)
            throw new InvalidDataException("Central Setup FirstRunInputs contract is malformed or unsupported.");

        if (ReadUuidV7(inputs, "InstallationId") != expectedInstallationId ||
            ReadUuidV7(inputs, "SetupOperationId") != setupOperationId)
            throw new InvalidDataException("Central Setup FirstRunInputs is bound to another installation or operation.");

        var shopDisplayName = RequireString(inputs, "ShopDisplayName");
        if (shopDisplayName.Length > 200 ||
            !string.Equals(shopDisplayName, shopDisplayName.Trim(), StringComparison.Ordinal) ||
            shopDisplayName.Any(char.IsControl))
            throw new InvalidDataException("Central Setup ShopDisplayName must be trimmed, control-free and at most 200 characters.");

        if (!inputs.TryGetProperty("JalaliFiscalYear", out var jalaliYearElement) ||
            jalaliYearElement.ValueKind != JsonValueKind.Number ||
            !jalaliYearElement.TryGetInt32(out var jalaliYear))
            throw new InvalidDataException("Central Setup JalaliFiscalYear must be an integer.");
        _ = new PersianCalendar().GetDaysInMonth(jalaliYear, 12);
        ValidateTimestamp(inputs, "CapturedAtUtc");

        var snapshot = InitialSetupInputSnapshot.Create(
            expectedInstallationId,
            setupOperationId,
            shopDisplayName,
            jalaliYear,
            DateTimeOffset.Parse(
                RequireString(inputs, "CapturedAtUtc"),
                CultureInfo.InvariantCulture,
                DateTimeStyles.RoundtripKind));
        var storedFingerprint = RequireString(inputs, "PayloadFingerprint");
        if (!string.Equals(snapshot.PayloadFingerprint, storedFingerprint, StringComparison.Ordinal))
            throw new InvalidDataException("Central Setup FirstRunInputs fingerprint does not match its canonical non-secret values.");
    }

    private static void ValidateReceiptCommon(JsonElement receipt, Guid installationId, Guid operationId)
    {
        if (!string.Equals(RequireString(receipt, "Status"), "Committed", StringComparison.Ordinal))
            throw new InvalidDataException("Central Setup receipt is not committed.");
        if (ReadUuidV7(receipt, "InstallationId") != installationId ||
            ReadUuidV7(receipt, "SetupOperationId") != operationId)
            throw new InvalidDataException("Central Setup receipt is bound to another installation or operation.");
        var owner = RequireString(receipt, "Owner");
        if (owner.Length == 0)
            throw new InvalidDataException("Central Setup receipt owner is missing.");
        var fingerprint = RequireString(receipt, "PayloadFingerprint");
        if (fingerprint.Length != 64 || fingerprint.Any(c => !Uri.IsHexDigit(c)))
            throw new InvalidDataException("Central Setup receipt fingerprint must be a SHA-256 hexadecimal digest.");
        ValidateTimestamp(receipt, "CommittedAtUtc");
    }

    private static string RequireString(JsonElement root, string propertyName)
    {
        if (!root.TryGetProperty(propertyName, out var element) ||
            element.ValueKind != JsonValueKind.String ||
            string.IsNullOrWhiteSpace(element.GetString()))
            throw new InvalidDataException("Central Setup property '" + propertyName + "' is required.");
        return element.GetString()!;
    }

    private static Guid ReadUuidV7(JsonElement root, string propertyName)
    {
        if (!root.TryGetProperty(propertyName, out var element) ||
            element.ValueKind != JsonValueKind.String ||
            !Guid.TryParseExact(element.GetString(), "D", out var parsed) ||
            parsed == Guid.Empty ||
            parsed.ToString("D")[14] != '7' ||
            parsed.ToString("D")[19] is not ('8' or '9' or 'a' or 'b'))
        {
            throw new InvalidDataException("The Central Setup lifecycle property '" + propertyName + "' must be RFC 9562 UUIDv7.");
        }
        return parsed;
    }

    private static void ValidateTimestamp(JsonElement root, string propertyName)
    {
        if (!root.TryGetProperty(propertyName, out var element) ||
            element.ValueKind != JsonValueKind.String ||
            !DateTimeOffset.TryParse(
                element.GetString(),
                CultureInfo.InvariantCulture,
                DateTimeStyles.RoundtripKind,
                out _))
            throw new InvalidDataException("The Central Setup lifecycle timestamp '" + propertyName + "' is invalid.");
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