[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory = $true)][Guid] $InstallationId,
    [Parameter(Mandatory = $true)][switch] $OperatorConfirmsDesignatedHost,
    [Parameter(Mandatory = $true)][ValidateLength(20, 200)][string] $TypedHostConfirmation,
    [System.Security.Principal.SecurityIdentifier] $ExpectedServiceSid
)

$ErrorActionPreference = 'Stop'
$serviceName = 'MDGsmApi'
$systemSid = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-18')
$serviceSid = $null
$journalStage = 'VALIDATE_INPUT'
$script:journalDescriptorHashes = @{}

$restorePrivilegeSource = @'
using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.ExceptionServices;
using System.Runtime.InteropServices;

namespace MDGsm
{
    public static class O46JournalRestorePrivilege
    {
        public sealed class DirectorySnapshot
        {
            public bool Exists { get; private set; }
            public bool IsDirectory { get; private set; }
            public bool IsReparsePoint { get; private set; }
            public byte[] SecurityDescriptor { get; private set; }

            internal DirectorySnapshot(bool exists, bool isDirectory, bool isReparsePoint, byte[] securityDescriptor)
            {
                Exists = exists;
                IsDirectory = isDirectory;
                IsReparsePoint = isReparsePoint;
                SecurityDescriptor = securityDescriptor;
            }
        }
        private const uint TokenAdjustPrivileges = 0x0020;
        private const uint TokenQuery = 0x0008;
        private const uint SePrivilegeEnabled = 0x00000002;
        private const int ErrorNotAllAssigned = 1300;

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
            public LuidAndAttributes Privilege0;
            public LuidAndAttributes Privilege1;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct FileAttributeTagInfo
        {
            public uint FileAttributes;
            public uint ReparseTag;
        }

        private static class Native
        {
            [DllImport("advapi32.dll", SetLastError = true)]
            [return: MarshalAs(UnmanagedType.Bool)]
            internal static extern bool OpenProcessToken(IntPtr processHandle, uint desiredAccess, out IntPtr tokenHandle);

            [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
            [return: MarshalAs(UnmanagedType.Bool)]
            internal static extern bool LookupPrivilegeValue(string systemName, string name, out Luid luid);

            [DllImport("advapi32.dll", SetLastError = true)]
            [return: MarshalAs(UnmanagedType.Bool)]
            internal static extern bool AdjustTokenPrivileges(
                IntPtr tokenHandle,
                [MarshalAs(UnmanagedType.Bool)] bool disableAllPrivileges,
                ref TokenPrivileges newState,
                uint bufferLength,
                out TokenPrivileges previousState,
                out uint returnLength);

            [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
            internal static extern IntPtr CreateFile(
                string fileName, uint desiredAccess, uint shareMode, IntPtr securityAttributes,
                uint creationDisposition, uint flagsAndAttributes, IntPtr templateFile);

            [DllImport("advapi32.dll", SetLastError = true)]
            internal static extern uint GetSecurityInfo(
                IntPtr handle, int objectType, uint securityInformation,
                out IntPtr owner, out IntPtr group, out IntPtr dacl, out IntPtr sacl,
                out IntPtr securityDescriptor);

            [DllImport("advapi32.dll", SetLastError = true)]
            internal static extern uint GetSecurityDescriptorLength(IntPtr securityDescriptor);

            [DllImport("kernel32.dll", SetLastError = true)]
            internal static extern IntPtr LocalFree(IntPtr memory);

            [DllImport("kernel32.dll", SetLastError = true)]
            [return: MarshalAs(UnmanagedType.Bool)]
            internal static extern bool GetFileInformationByHandleEx(
                IntPtr handle, int informationClass, out FileAttributeTagInfo information, uint bufferSize);

            [DllImport("kernel32.dll", SetLastError = true)]
            [return: MarshalAs(UnmanagedType.Bool)]
            internal static extern bool CloseHandle(IntPtr handle);
        }

        public static void Run(Action action)
        {
            RunWithPrivileges(action, true);
        }

        public static void RunBackup(Action action)
        {
            RunWithPrivileges(action, false);
        }

        private static void RunWithPrivileges(Action action, bool includeRestorePrivilege)
        {
            if (action == null)
                throw new ArgumentNullException("action");

            using (Process process = Process.GetCurrentProcess())
            {
                IntPtr token;
                if (!Native.OpenProcessToken(process.Handle, TokenAdjustPrivileges | TokenQuery, out token))
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "Could not open the Setup token for O-46 Journal owner assignment.");

                try
                {
                    Luid restoreLuid = new Luid();
                    if (includeRestorePrivilege &&
                        !Native.LookupPrivilegeValue(null, "SeRestorePrivilege", out restoreLuid))
                        throw new Win32Exception(Marshal.GetLastWin32Error(), "Could not resolve SeRestorePrivilege for O-46 Journal owner assignment.");

                    Luid backupLuid;
                    if (!Native.LookupPrivilegeValue(null, "SeBackupPrivilege", out backupLuid))
                        throw new Win32Exception(Marshal.GetLastWin32Error(), "Could not resolve SeBackupPrivilege for O-46 Journal ACL verification.");

                    TokenPrivileges requested = new TokenPrivileges();
                    requested.PrivilegeCount = includeRestorePrivilege ? 2u : 1u;
                    if (includeRestorePrivilege)
                    {
                        requested.Privilege0.Luid = restoreLuid;
                        requested.Privilege0.Attributes = SePrivilegeEnabled;
                        requested.Privilege1.Luid = backupLuid;
                        requested.Privilege1.Attributes = SePrivilegeEnabled;
                    }
                    else
                    {
                        requested.Privilege0.Luid = backupLuid;
                        requested.Privilege0.Attributes = SePrivilegeEnabled;
                    }

                    TokenPrivileges previous;
                    uint returnLength;
                    if (!Native.AdjustTokenPrivileges(
                            token, false, ref requested, (uint)Marshal.SizeOf(typeof(TokenPrivileges)),
                            out previous, out returnLength))
                        throw new Win32Exception(Marshal.GetLastWin32Error(), "Could not enable the bounded O-46 Journal restore/backup privilege set.");

                    int privilegeAssignmentError = Marshal.GetLastWin32Error();
                    if (privilegeAssignmentError == ErrorNotAllAssigned)
                    {
                        // AdjustTokenPrivileges may have enabled a subset of the
                        // requested privileges. Restore that partial state before
                        // refusing to continue.
                        TokenPrivileges partiallyAssignedPrevious = previous;
                        TokenPrivileges ignoredPartialPrevious;
                        uint ignoredPartialLength;
                        if (!Native.AdjustTokenPrivileges(
                                token, false, ref partiallyAssignedPrevious,
                                (uint)Marshal.SizeOf(typeof(TokenPrivileges)),
                                out ignoredPartialPrevious, out ignoredPartialLength))
                        {
                            int partialRestoreError = Marshal.GetLastWin32Error();
                            throw new AggregateException(
                                "The Setup identity lacks the complete O-46 Journal privilege set and the partially changed token state could not be restored.",
                                new UnauthorizedAccessException("Both SeRestorePrivilege and SeBackupPrivilege are required for the bounded Journal operation."),
                                new Win32Exception(partialRestoreError, "Could not restore partially assigned O-46 Journal privileges."));
                        }
                        throw new UnauthorizedAccessException(
                            includeRestorePrivilege
                                ? "The Setup identity must hold both SeRestorePrivilege and SeBackupPrivilege for Journal creation."
                                : "The Setup identity must hold SeBackupPrivilege for read-only Journal ACL verification.");
                    }

                    Exception applyFailure = null;
                    try
                    {
                        action();
                    }
                    catch (Exception exception)
                    {
                        applyFailure = exception;
                    }

                    TokenPrivileges previousState = previous;
                    TokenPrivileges ignoredPrevious;
                    uint ignoredLength;
                    if (!Native.AdjustTokenPrivileges(
                            token, false, ref previousState, (uint)Marshal.SizeOf(typeof(TokenPrivileges)),
                            out ignoredPrevious, out ignoredLength))
                    {
                        Win32Exception restoreFailure = new Win32Exception(
                            Marshal.GetLastWin32Error(), "Could not restore the Setup token privilege state after O-46 Journal create/verify.");
                        if (applyFailure != null)
                            throw new AggregateException("O-46 Journal create/verify failed and its original token privilege state could not be restored.", applyFailure, restoreFailure);
                        throw restoreFailure;
                    }

                    if (applyFailure != null)
                        ExceptionDispatchInfo.Capture(applyFailure).Throw();
                }
                finally
                {
                    Native.CloseHandle(token);
                }
            }
        }

        // Probe the final path component through a backup-intent handle. OPEN_REPARSE_POINT
        // makes the handle describe the directory entry itself, not a reparse target.
        // ERROR_FILE_NOT_FOUND / ERROR_PATH_NOT_FOUND are the only "missing" results;
        // ACCESS_DENIED and every other native failure remain hard failures.
        public static DirectorySnapshot ReadDirectorySnapshot(string path, bool includeSecurityDescriptor)
        {
            if (String.IsNullOrWhiteSpace(path))
                throw new ArgumentException("A Journal directory path is required.", "path");

            const uint FileReadAttributes = 0x00000080;
            const uint ReadControl = 0x00020000;
            const uint ShareRead = 0x00000001;
            const uint ShareWrite = 0x00000002;
            const uint ShareDelete = 0x00000004;
            const uint OpenExisting = 3;
            const uint FileFlagBackupSemantics = 0x02000000;
            const uint FileFlagOpenReparsePoint = 0x00200000;
            const int FileAttributeTagInfoClass = 9;
            const uint DirectoryAttribute = 0x00000010;
            const uint ReparsePointAttribute = 0x00000400;
            const uint OwnerSecurityInformation = 0x00000001;
            const uint DaclSecurityInformation = 0x00000004;
            const int SeFileObject = 1;

            IntPtr handle = Native.CreateFile(
                path, FileReadAttributes | ReadControl, ShareRead | ShareWrite | ShareDelete,
                IntPtr.Zero, OpenExisting,
                FileFlagBackupSemantics | FileFlagOpenReparsePoint, IntPtr.Zero);
            if (handle == new IntPtr(-1))
            {
                int error = Marshal.GetLastWin32Error();
                if (error == 2 || error == 3)
                    return new DirectorySnapshot(false, false, false, null);
                throw new Win32Exception(
                    error,
                    "Could not open an O-46 Journal path component with backup intent for safe directory verification.");
            }

            try
            {
                FileAttributeTagInfo attributes;
                if (!Native.GetFileInformationByHandleEx(
                        handle, FileAttributeTagInfoClass, out attributes,
                        (uint)Marshal.SizeOf(typeof(FileAttributeTagInfo))))
                    throw new Win32Exception(
                        Marshal.GetLastWin32Error(),
                        "Could not read O-46 Journal directory attributes from the opened handle.");

                bool isDirectory = (attributes.FileAttributes & DirectoryAttribute) != 0;
                bool isReparsePoint = (attributes.FileAttributes & ReparsePointAttribute) != 0;
                byte[] descriptor = null;

                if (includeSecurityDescriptor && isDirectory && !isReparsePoint)
                {
                    IntPtr owner;
                    IntPtr group;
                    IntPtr dacl;
                    IntPtr sacl;
                    IntPtr securityDescriptor;
                    uint status = Native.GetSecurityInfo(
                        handle, SeFileObject, OwnerSecurityInformation | DaclSecurityInformation,
                        out owner, out group, out dacl, out sacl, out securityDescriptor);
                    if (status != 0)
                        throw new Win32Exception(
                            unchecked((int)status),
                            "Could not read the O-46 Journal owner and DACL from its backup-intent directory handle.");

                    try
                    {
                        if (securityDescriptor == IntPtr.Zero)
                            throw new InvalidOperationException("The O-46 Journal security descriptor handle is null.");
                        uint length = Native.GetSecurityDescriptorLength(securityDescriptor);
                        if (length < 20 || length > 65536)
                            throw new InvalidOperationException("The O-46 Journal security descriptor length is invalid.");

                        descriptor = new byte[(int)length];
                        Marshal.Copy(securityDescriptor, descriptor, 0, descriptor.Length);
                    }
                    finally
                    {
                        if (securityDescriptor != IntPtr.Zero)
                            Native.LocalFree(securityDescriptor);
                    }
                }

                return new DirectorySnapshot(true, isDirectory, isReparsePoint, descriptor);
            }
            finally
            {
                Native.CloseHandle(handle);
            }
        }
    }
}
'@

function Assert-Administrator {
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object System.Security.Principal.WindowsPrincipal($identity)
    if (-not $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'O-46 Journal directory preparation requires an elevated local administrator.'
    }
    return $identity.User.Value
}

function Assert-NoReparsePath([string] $Path) {
    # Never use DirectoryInfo.Exists, Directory.Exists or Test-Path for the
    # protected Journal ancestry: inaccessible and missing paths are distinct.
    # Open each component itself with backup intent and OPEN_REPARSE_POINT.
    $fullPath = [System.IO.Path]::GetFullPath($Path)
    $volumeRoot = [System.IO.Path]::GetPathRoot($fullPath)
    $current = $fullPath
    while ($true) {
        $snapshot = [MDGsm.O46JournalRestorePrivilege]::ReadDirectorySnapshot($current, $false)
        # Directory.CreateDirectory may have to create one or more missing
        # ancestors on the first installation. Missing (native error 2/3) is
        # therefore allowed while walking upward; access denied and all other
        # errors still throw from ReadDirectorySnapshot. Existing components
        # must all be directories and must not be reparse points.
        if ($snapshot.Exists) {
            if (-not $snapshot.IsDirectory) {
                throw 'An O-46 Journal path component is not a directory.'
            }
            if ($snapshot.IsReparsePoint) {
                throw 'The O-46 Journal path contains a reparse-point directory.'
            }
        }

        if ([string]::Equals($current, $volumeRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
            break
        }
        $trimmed = $current.TrimEnd([char[]]@('\', '/'))
        $parent = [System.IO.Path]::GetDirectoryName($trimmed)
        if ([string]::IsNullOrWhiteSpace($parent) -or
            [string]::Equals($parent, $current, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw 'The O-46 Journal ancestry could not be resolved safely.'
        }
        $current = $parent
    }
}

function Get-ProductServiceSid([System.Security.Principal.SecurityIdentifier] $ReadOnlyExpectedSid = $null) {
    # After an API-only uninstall, the protected Journal intentionally survives
    # while the MDGsmApi service registration is removed. A read-only WhatIf
    # verifier may therefore use the exact SID attested by the successful
    # Central Setup log. This path can never create/repair directories or ACLs.
    if ($null -ne $ReadOnlyExpectedSid) {
        if (-not $WhatIfPreference) {
            throw 'An externally supplied O-46 service SID is accepted only for a WhatIf read-only Journal verification.'
        }
        if ($ReadOnlyExpectedSid.Value -notmatch '^S-1-5-80-(?:[0-9]+-){4}[0-9]+$') {
            throw 'The read-only Journal verification identity is not a canonical Windows Service SID.'
        }
        return $ReadOnlyExpectedSid
    }

    $service = Get-CimInstance -ClassName Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
    if ($null -eq $service) {
        throw 'MDGsmApi must be registered before Central Setup can create or verify its Journal.'
    }
    if ($null -eq $service -or
        -not [string]::Equals(([string]$service.StartName).Trim(),
            'NT AUTHORITY\LocalService', [System.StringComparison]::OrdinalIgnoreCase)) {
        throw 'MDGsmApi is missing or does not run as the approved LocalService identity.'
    }

    $sidOutput = & sc.exe qsidtype $serviceName 2>&1
    $sidText = [string]::Join([System.Environment]::NewLine, @($sidOutput))
    if ($LASTEXITCODE -ne 0 -or $sidText -notmatch '(?i)UNRESTRICTED') {
        throw 'The MDGsmApi service SID type is not UNRESTRICTED.'
    }

    try {
        $account = New-Object System.Security.Principal.NTAccount('NT SERVICE\' + $serviceName)
        $sid = $account.Translate([System.Security.Principal.SecurityIdentifier])
    }
    catch {
        throw 'The MDGsmApi service SID could not be resolved.'
    }

    if ($null -eq $sid -or -not $sid.Value.StartsWith('S-1-5-80-', [System.StringComparison]::Ordinal)) {
        throw 'The resolved MDGsmApi identity is not a Windows Service SID.'
    }
    return $sid
}

function Get-DirectoryAcl([string] $Path, [string] $Label, [object] $Snapshot = $null) {
    # The descriptor and reparse attributes come from the same native handle,
    # avoiding a path reopen between the reparse check and ACL read.
    if ($null -eq $Snapshot) {
        $Snapshot = [MDGsm.O46JournalRestorePrivilege]::ReadDirectorySnapshot($Path, $true)
    }
    if (-not $Snapshot.Exists) {
        throw 'An O-46 Journal directory is missing.'
    }
    if (-not $Snapshot.IsDirectory) {
        throw 'An O-46 Journal path exists but is not a directory.'
    }
    if ($Snapshot.IsReparsePoint) {
        throw 'An O-46 Journal directory must not be a reparse point.'
    }
    if ($null -eq $Snapshot.SecurityDescriptor -or $Snapshot.SecurityDescriptor.Length -lt 20) {
        throw 'An O-46 Journal directory security descriptor could not be read.'
    }

    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    try {
        $descriptorHash = [System.BitConverter]::ToString(
            $sha256.ComputeHash($Snapshot.SecurityDescriptor)).Replace('-', '').ToLowerInvariant()
    }
    finally {
        $sha256.Dispose()
    }
    $script:journalDescriptorHashes[$Label] = $descriptorHash

    $acl = New-Object System.Security.AccessControl.DirectorySecurity
    $sections = [System.Security.AccessControl.AccessControlSections]::Owner -bor
        [System.Security.AccessControl.AccessControlSections]::Access
    $acl.SetSecurityDescriptorBinaryForm($Snapshot.SecurityDescriptor, $sections)
    return $acl
}

function Assert-RootAcl([string] $Path, [object] $Snapshot) {
    $acl = Get-DirectoryAcl $Path 'ROOT' $Snapshot
    if (-not $acl.AreAccessRulesProtected) {
        throw 'The O-46 Journal root DACL is not protected from inheritance.'
    }
    $owner = $acl.GetOwner([System.Security.Principal.SecurityIdentifier])
    if (-not $owner.Equals($systemSid)) {
        throw 'The O-46 Journal root owner must be SYSTEM.'
    }

    $rules = @($acl.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]))
    if ($rules.Count -ne 2) {
        throw 'The O-46 Journal root must contain exactly two explicit ACEs.'
    }

    $systemCount = 0
    $serviceCount = 0
    $inheritance = [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor
        [System.Security.AccessControl.InheritanceFlags]::ObjectInherit
    foreach ($rule in $rules) {
        if ($rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow -or
            $rule.FileSystemRights -ne [System.Security.AccessControl.FileSystemRights]::FullControl -or
            $rule.IsInherited -or
            $rule.PropagationFlags -ne [System.Security.AccessControl.PropagationFlags]::None -or
            $rule.InheritanceFlags -ne $inheritance) {
            throw 'The O-46 Journal root contains an unexpected ACE type, rights, or inheritance.'
        }
        if ($rule.IdentityReference.Equals($systemSid)) {
            $systemCount++
        }
        elseif ($rule.IdentityReference.Equals($serviceSid)) {
            $serviceCount++
        }
        else {
            throw 'The O-46 Journal root grants access to a SID outside the Service/SYSTEM boundary.'
        }
    }

    if ($systemCount -ne 1 -or $serviceCount -ne 1) {
        throw 'The O-46 Journal root must contain exactly one SYSTEM and one Service SID ACE.'
    }
}
function Assert-InheritedChildAcl([string] $Path, [string] $Label) {
    $acl = Get-DirectoryAcl $Path $Label
    if ($acl.AreAccessRulesProtected) {
        throw 'An O-46 Journal child directory must inherit the protected root DACL.'
    }
    $rules = @($acl.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]))
    if ($rules.Count -ne 2) {
        throw 'An O-46 Journal child directory must contain exactly two inherited ACEs.'
    }

    $systemCount = 0
    $serviceCount = 0
    foreach ($rule in $rules) {
        if ($rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow -or
            $rule.FileSystemRights -ne [System.Security.AccessControl.FileSystemRights]::FullControl -or
            -not $rule.IsInherited -or
            $rule.PropagationFlags -ne [System.Security.AccessControl.PropagationFlags]::None) {
            throw 'An O-46 Journal child directory contains an unexpected inherited ACE.'
        }

        if ($rule.IdentityReference.Equals($systemSid)) {
            $systemCount++
        }
        elseif ($rule.IdentityReference.Equals($serviceSid)) {
            $serviceCount++
        }
        else {
            throw 'An O-46 Journal child directory inherits access for an unexpected SID.'
        }
    }

    if ($systemCount -ne 1 -or $serviceCount -ne 1) {
        throw 'An O-46 Journal child directory must inherit exactly the Service/SYSTEM ACE pair.'
    }
}

function Write-JournalSecurityDescriptorMarkers {
    foreach ($entry in @(
        @{ Name = 'ROOT'; Marker = 'O46_JOURNAL_ROOT_SECURITY_SHA256=' },
        @{ Name = 'COMMITTED'; Marker = 'O46_JOURNAL_COMMITTED_SECURITY_SHA256=' },
        @{ Name = 'PREPARED'; Marker = 'O46_JOURNAL_PREPARED_SECURITY_SHA256=' }
    )) {
        $hash = [string]$script:journalDescriptorHashes[$entry.Name]
        if ($hash -notmatch '^[0-9a-f]{64}$') {
            throw 'The O-46 Journal security descriptor fingerprint set is incomplete.'
        }
        Write-Output ($entry.Marker + $hash)
    }
}

try {
    $journalStage = 'LOAD_RESTORE_PRIVILEGE_HELPER'
    if (-not ('MDGsm.O46JournalRestorePrivilege' -as [type])) {
        Add-Type -TypeDefinition $restorePrivilegeSource -Language CSharp -ErrorAction Stop
    }
    $journalStage = 'VALIDATE_INPUT'
    if ($env:OS -ne 'Windows_NT') {
        throw 'O-46 Journal directory preparation is Windows-only.'
    }
    # Use the .NET NTFS ACL API directly. The installer invokes Windows
    # PowerShell 5.1 with -NoProfile, and must not depend on optional shell modules.
    $journalStage = 'VALIDATE_INPUT'
    $installationIdText = $InstallationId.ToString('D')
    if ($InstallationId -eq [Guid]::Empty -or
        $installationIdText -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$') {
        throw 'The O-46 InstallationId must be a non-empty RFC 9562 UUIDv7 value.'
    }
    if (-not $OperatorConfirmsDesignatedHost) {
        throw 'This operation requires explicit designated-host confirmation.'
    }

    $journalStage = 'VERIFY_ADMINISTRATOR'
    $adminSid = Assert-Administrator
    $journalStage = 'READ_INSTALLER_STATE'
    $statePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
    if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) {
        throw 'The immutable central PostgreSQL installer state is missing.'
    }
    $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    if ($state.Status -ne 'ready' -or
        [string]$state.ProvisioningAdminSid -cne $adminSid -or
        [string]$state.ServiceStartName -cne 'NT AUTHORITY\LocalService') {
        throw 'The original provisioning administrator or approved service identity could not be established.'
    }
    $storedInstallationId = [string]$state.InstallationId
    if ($storedInstallationId -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$' -or
        [Guid]::ParseExact($storedInstallationId, 'D') -ne $InstallationId) {
        throw 'The requested Journal InstallationId does not match the immutable UUIDv7 stored by Central Server Setup.'
    }

    $journalStage = 'RESOLVE_SERVICE_SID'
    $serviceSid = Get-ProductServiceSid -ReadOnlyExpectedSid $ExpectedServiceSid
    $journalBase = Join-Path $env:ProgramData 'MD-Gsm\IdentityAccess\O46\Journal'
    $journalRoot = [System.IO.Path]::GetFullPath((Join-Path $journalBase $InstallationId.ToString('N')))
    $journalStage = 'VERIFY_NTFS_VOLUME'
    $volumeRoot = [System.IO.Path]::GetPathRoot($journalRoot)
    $volume = New-Object -TypeName System.IO.DriveInfo -ArgumentList $volumeRoot
    if (-not [string]::Equals($volume.DriveFormat, 'NTFS', [System.StringComparison]::OrdinalIgnoreCase)) {
        throw 'The O-46 Journal must reside on an NTFS volume; no directory was created.'
    }
    $expectedConfirmation = 'CREATE O46 JOURNAL DIRECTORY ON ' + $env:COMPUTERNAME +
        ' FOR ' + $InstallationId.ToString('D')
    if ($TypedHostConfirmation -cne $expectedConfirmation) {
        throw 'The typed target-host/InstallationId confirmation did not match.'
    }

    $journalStage = 'VERIFY_JOURNAL_ANCESTORS'
    $script:journalDescriptorHashes = @{}
    $script:journalExists = $false
    $verifyOrProbeJournal = [System.Action] {
        $script:journalStage = 'VERIFY_JOURNAL_ANCESTORS'
        Assert-NoReparsePath $journalBase

        # The root is deliberately inaccessible to the interactive Setup
        # identity. Probe it only after SeBackupPrivilege is enabled, using a
        # backup-intent handle that reports Missing separately from AccessDenied.
        $script:journalStage = 'PROBE_JOURNAL_ROOT'
        $rootSnapshot = [MDGsm.O46JournalRestorePrivilege]::ReadDirectorySnapshot($journalRoot, $true)
        if (-not $rootSnapshot.Exists) {
            $script:journalExists = $false
            return
        }
        if (-not $rootSnapshot.IsDirectory) {
            throw 'The O-46 Journal root exists but is not a directory.'
        }
        if ($rootSnapshot.IsReparsePoint) {
            throw 'The O-46 Journal root must not be a reparse point.'
        }

        # Existing state is verification-only; never repair partial state.
        $script:journalStage = 'VERIFY_ROOT_DACL'
        Assert-RootAcl $journalRoot $rootSnapshot
        $script:journalStage = 'VERIFY_COMMITTED_DIRECTORY'
        Assert-InheritedChildAcl (Join-Path $journalRoot 'committed') 'COMMITTED'
        $script:journalStage = 'VERIFY_PREPARED_DIRECTORY'
        Assert-InheritedChildAcl (Join-Path $journalRoot 'prepared') 'PREPARED'
        $script:journalExists = $true
    }
    [MDGsm.O46JournalRestorePrivilege]::RunBackup($verifyOrProbeJournal)

    if ($script:journalExists) {
        Write-JournalSecurityDescriptorMarkers
        Write-Output 'O46_JOURNAL_DIRECTORY=ALREADY_EXACT'
    }
    elseif ($PSCmdlet.ShouldProcess(
        $journalRoot,
        'Create protected O-46 Journal root and committed/prepared directories')) {
        # Supply the protected DACL at directory creation time; do not expose
        # a default-ACL Journal root between CreateDirectory and Set-Acl.
        $journalStage = 'CREATE_PROTECTED_ROOT'
        $rootSecurity = New-Object System.Security.AccessControl.DirectorySecurity
        $rootSecurity.SetAccessRuleProtection($true, $false)
        $rootSecurity.SetOwner($systemSid)
        $inheritance = [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor
            [System.Security.AccessControl.InheritanceFlags]::ObjectInherit
        $fullControl = [System.Security.AccessControl.FileSystemRights]::FullControl
        $allow = [System.Security.AccessControl.AccessControlType]::Allow
        $systemRule = New-Object -TypeName System.Security.AccessControl.FileSystemAccessRule -ArgumentList @(
            $systemSid, $fullControl, $inheritance,
            [System.Security.AccessControl.PropagationFlags]::None, $allow)
        $serviceRule = New-Object -TypeName System.Security.AccessControl.FileSystemAccessRule -ArgumentList @(
            $serviceSid, $fullControl, $inheritance,
            [System.Security.AccessControl.PropagationFlags]::None, $allow)
        $rootSecurity.AddAccessRule($systemRule)
        $rootSecurity.AddAccessRule($serviceRule)
        $createAndVerifyJournal = [System.Action] {
            # Recheck under the same privilege window used for creation. If
            # another actor created the root after the read-only probe, fail
            # closed instead of treating or repairing that state as ours.
            $script:journalStage = 'RECHECK_JOURNAL_ROOT_BEFORE_CREATE'
            Assert-NoReparsePath $journalBase
            $recheck = [MDGsm.O46JournalRestorePrivilege]::ReadDirectorySnapshot($journalRoot, $false)
            if ($recheck.Exists) {
                throw 'The O-46 Journal root appeared after preflight; rerun verification without modifying existing state.'
            }

            [System.IO.Directory]::CreateDirectory($journalRoot, $rootSecurity) | Out-Null

            # SeRestorePrivilege remains enabled only for this bounded
            # create/verify operation. Read back attributes, owner and DACL
            # from native handles before emitting success.
            $script:journalStage = 'VERIFY_ROOT_DACL'
            $createdRootSnapshot = [MDGsm.O46JournalRestorePrivilege]::ReadDirectorySnapshot($journalRoot, $true)
            if (-not $createdRootSnapshot.Exists -or -not $createdRootSnapshot.IsDirectory -or $createdRootSnapshot.IsReparsePoint) {
                throw 'The newly created O-46 Journal root is missing, not a directory, or a reparse point.'
            }
            Assert-RootAcl $journalRoot $createdRootSnapshot

            $script:journalStage = 'CREATE_CHILD_DIRECTORIES'
            $committedDirectory = Join-Path $journalRoot 'committed'
            $preparedDirectory = Join-Path $journalRoot 'prepared'
            [System.IO.Directory]::CreateDirectory($committedDirectory) | Out-Null
            [System.IO.Directory]::CreateDirectory($preparedDirectory) | Out-Null
            $script:journalStage = 'VERIFY_COMMITTED_DIRECTORY'
            Assert-InheritedChildAcl $committedDirectory 'COMMITTED'
            $script:journalStage = 'VERIFY_PREPARED_DIRECTORY'
            Assert-InheritedChildAcl $preparedDirectory 'PREPARED'
        }
        [MDGsm.O46JournalRestorePrivilege]::Run($createAndVerifyJournal)
        Write-JournalSecurityDescriptorMarkers
        # Emit the success marker in the parent PowerShell scope only after the
        # delegate has returned successfully; Action delegates do not forward
        # PowerShell success-stream output to the caller.
        Write-Output 'O46_JOURNAL_DIRECTORY=CREATED_AND_VERIFIED'
    }
    else {
        Write-Output 'O46_JOURNAL_DIRECTORY=NOT_CREATED'
    }

    $journalStage = 'COMPLETE'
    Write-Output ('O46_INSTALLATION_ID=' + $InstallationId.ToString('D'))
    Write-Output ('O46_SERVICE_SID=' + $serviceSid.Value)
    Write-Output 'O46_CNG_KEYS=NOT_CREATED'
    Write-Output 'O46_TPM_NV=NOT_CREATED'
    Write-Output 'O46_RUNTIME=NOT_ACTIVATED'
}
catch {
    $journalErrorRecord = $_
    $journalException = $journalErrorRecord.Exception
    $journalRootCause = $journalException
    while ($null -ne $journalRootCause.InnerException) { $journalRootCause = $journalRootCause.InnerException }
    Write-Output ('O46_JOURNAL_STAGE=' + $journalStage)
    Write-Output ('O46_JOURNAL_ERROR_TYPE=' + $journalException.GetType().Name)
    Write-Output ('O46_JOURNAL_ROOT_CAUSE_TYPE=' + $journalRootCause.GetType().Name)
    Write-Output ('O46_JOURNAL_ROOT_CAUSE_HRESULT=0x' + ([int]$journalRootCause.HResult).ToString('X8'))
    if ($journalRootCause -is [System.ComponentModel.Win32Exception]) {
        Write-Output ('O46_JOURNAL_WIN32_ERROR_CODE=' + [string]$journalRootCause.NativeErrorCode)
    }
    $journalErrorId = [string]$journalErrorRecord.FullyQualifiedErrorId
    if ($journalErrorId.Length -le 128 -and $journalErrorId -notmatch '[^A-Za-z0-9_.-]') { Write-Output ('O46_JOURNAL_ERROR_ID=' + $journalErrorId) }
    $journalErrorCategory = [string]$journalErrorRecord.CategoryInfo.Category
    if ($journalErrorCategory.Length -le 64 -and $journalErrorCategory -notmatch '[^A-Za-z0-9_.-]') { Write-Output ('O46_JOURNAL_ERROR_CATEGORY=' + $journalErrorCategory) }
    $journalErrorReason = [string]$journalErrorRecord.CategoryInfo.Reason
    if ($journalErrorReason.Length -le 128 -and $journalErrorReason -notmatch '[^A-Za-z0-9_.-]') { Write-Output ('O46_JOURNAL_ERROR_REASON=' + $journalErrorReason) }
    $journalCommandName = [string]$journalErrorRecord.InvocationInfo.MyCommand.Name
    if ($journalCommandName.Length -le 128 -and $journalCommandName -notmatch '[^A-Za-z0-9_.-]') { Write-Output ('O46_JOURNAL_COMMAND=' + $journalCommandName) }
    throw
}
