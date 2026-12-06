[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory = $true)][Guid] $InstallationId,
    [Parameter(Mandatory = $true)][switch] $OperatorConfirmsDesignatedHost,
    [Parameter(Mandatory = $true)][ValidateLength(20, 200)][string] $TypedHostConfirmation
)

$ErrorActionPreference = 'Stop'
$serviceName = 'MDGsmApi'
$systemSid = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-18')
$serviceSid = $null
$journalStage = 'VALIDATE_INPUT'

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

        // GetAccessControl/GetFileSecurity opens a path without backup intent.
        // That path is denied by the deliberately SYSTEM/Service-only DACL even
        // when SeBackupPrivilege is enabled. Open the directory with
        // FILE_FLAG_BACKUP_SEMANTICS, then read its owner+DACL from that handle.
        // The caller must keep the bounded SeBackupPrivilege window active.
        public static byte[] ReadDirectorySecurityDescriptor(string path)
        {
            if (String.IsNullOrWhiteSpace(path))
                throw new ArgumentException("A Journal directory path is required.", "path");

            const uint ReadControl = 0x00020000;
            const uint ShareRead = 0x00000001;
            const uint ShareWrite = 0x00000002;
            const uint ShareDelete = 0x00000004;
            const uint OpenExisting = 3;
            const uint FileFlagBackupSemantics = 0x02000000;
            const uint OwnerSecurityInformation = 0x00000001;
            const uint DaclSecurityInformation = 0x00000004;
            const int SeFileObject = 1;

            IntPtr handle = Native.CreateFile(
                path, ReadControl, ShareRead | ShareWrite | ShareDelete,
                IntPtr.Zero, OpenExisting, FileFlagBackupSemantics, IntPtr.Zero);
            if (handle == new IntPtr(-1))
                throw new Win32Exception(
                    Marshal.GetLastWin32Error(),
                    "Could not open the protected O-46 Journal directory with backup intent for read-only ACL verification.");

            try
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
                        "Could not read the protected O-46 Journal owner and DACL from its backup-intent handle.");

                try
                {
                    uint length = Native.GetSecurityDescriptorLength(securityDescriptor);
                    if (length < 20 || length > 65536)
                        throw new InvalidOperationException("The O-46 Journal security descriptor length is invalid.");

                    byte[] descriptor = new byte[(int)length];
                    Marshal.Copy(securityDescriptor, descriptor, 0, descriptor.Length);
                    return descriptor;
                }
                finally
                {
                    if (securityDescriptor != IntPtr.Zero)
                        Native.LocalFree(securityDescriptor);
                }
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
    $current = New-Object System.IO.DirectoryInfo([System.IO.Path]::GetFullPath($Path))
    while ($null -ne $current) {
        if ($current.Exists -and (($current.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)) {
            throw 'The O-46 Journal path contains a reparse-point directory.'
        }
        $current = $current.Parent
    }
}

function Get-ProductServiceSid {
    $service = Get-CimInstance -ClassName Win32_Service -Filter "Name='$serviceName'" -ErrorAction Stop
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

function Get-DirectoryAcl([string] $Path) {
    # Use a native backup-intent handle so SeBackupPrivilege can bypass the
    # Journal's intentionally restrictive DACL without granting the operator
    # an ACE or changing the protected security descriptor.
    $descriptor = [MDGsm.O46JournalRestorePrivilege]::ReadDirectorySecurityDescriptor($Path)
    $acl = New-Object System.Security.AccessControl.DirectorySecurity
    $sections = [System.Security.AccessControl.AccessControlSections]::Owner -bor
        [System.Security.AccessControl.AccessControlSections]::Access
    $acl.SetSecurityDescriptorBinaryForm($descriptor, $sections)
    return $acl
}

function Assert-RootAcl([string] $Path) {
    $acl = Get-DirectoryAcl $Path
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

function Assert-InheritedChildAcl([string] $Path) {
    Assert-NoReparsePath $Path
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        throw 'An O-46 Journal child directory is missing.'
    }

    $acl = Get-DirectoryAcl $Path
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
    if ($InstallationId -eq [Guid]::Empty) {
        throw 'The O-46 InstallationId cannot be empty.'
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

    $journalStage = 'RESOLVE_SERVICE_SID'
    $serviceSid = Get-ProductServiceSid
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

    $journalStage = 'VERIFY_JOURNAL_PATH'
    Assert-NoReparsePath $journalBase
    if (Test-Path -LiteralPath $journalRoot) {
        if (-not (Test-Path -LiteralPath $journalRoot -PathType Container)) {
            throw 'The O-46 Journal root exists but is not a directory.'
        }
        # Existing state is verification-only; never repair partial state.
        # The protected DACL intentionally excludes the Setup identity, so use
        # only the bounded SeBackupPrivilege window for read-only verification
        # and restore the original token state before returning.
        $verifyExistingJournal = [System.Action] {
            $script:journalStage = 'VERIFY_ROOT_DACL'
            Assert-RootAcl $journalRoot
            $script:journalStage = 'VERIFY_EXISTING_CHILD_DACLS'
            Assert-InheritedChildAcl (Join-Path $journalRoot 'committed')
            Assert-InheritedChildAcl (Join-Path $journalRoot 'prepared')
        }
        [MDGsm.O46JournalRestorePrivilege]::RunBackup($verifyExistingJournal)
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
            [System.IO.Directory]::CreateDirectory($journalRoot, $rootSecurity) | Out-Null

            # SeRestorePrivilege remains enabled only for this bounded
            # create/verify transaction so Setup can finish child creation and
            # read back the final SYSTEM/Service-only security descriptors.
            $script:journalStage = 'VERIFY_ROOT_DACL'
            Assert-RootAcl $journalRoot

            $script:journalStage = 'CREATE_CHILD_DIRECTORIES'
            $committedDirectory = Join-Path $journalRoot 'committed'
            $preparedDirectory = Join-Path $journalRoot 'prepared'
            [System.IO.Directory]::CreateDirectory($committedDirectory) | Out-Null
            [System.IO.Directory]::CreateDirectory($preparedDirectory) | Out-Null
            $script:journalStage = 'VERIFY_NEW_CHILD_DACLS'
            Assert-InheritedChildAcl $committedDirectory
            Assert-InheritedChildAcl $preparedDirectory
        }
        [MDGsm.O46JournalRestorePrivilege]::Run($createAndVerifyJournal)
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
