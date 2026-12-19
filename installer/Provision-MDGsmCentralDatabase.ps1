[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string] $InstallDirectory,
    [Parameter(Mandatory = $true)][string] $PostgreSqlArchivePath,
    [Parameter(Mandatory = $true)][string] $ProvisioningSqlDirectory,
    [string] $OperationsSqlDirectory,
    [string] $DatabaseMigratorPath,
    [string] $ApplicationMigrationScriptPath,
    [switch] $SkipApplicationMigrations,
    [string] $ProtectedConnectionFile = (Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi')
)

$ErrorActionPreference = 'Stop'

# File.GetAccessControl and Directory.GetAccessControl return the same FileSystemSecurity
# model consumed by the existing owner, inheritance and exact-ACE verification below.
# Read filesystem ACLs through the .NET Framework APIs used by the supported
# Windows PowerShell 5.1 installer host. Importing Microsoft.PowerShell.Security
# can fail before provisioning starts when its format data is already loaded.
function Get-PathAccessControl([string] $Path, [bool] $IsDirectory = $false) {
    if ([string]::IsNullOrWhiteSpace($Path)) { throw 'An ACL path is required.' }
    if ($IsDirectory) { return [System.IO.Directory]::GetAccessControl($Path) }
    return [System.IO.File]::GetAccessControl($Path)
}

# Windows PowerShell 5.1 evaluates parameter defaults before $PSScriptRoot
# is populated. Resolve script-relative defaults only after parameter binding.
$provisionerDirectory = Split-Path -Parent $MyInvocation.MyCommand.Path
if ([string]::IsNullOrWhiteSpace($provisionerDirectory)) {
    throw 'The central PostgreSQL provisioner script path could not be resolved.'
}
if ([string]::IsNullOrWhiteSpace($OperationsSqlDirectory)) {
    $OperationsSqlDirectory = [System.IO.Path]::GetFullPath(
        (Join-Path $provisionerDirectory '..\database\operations'))
}
if ([string]::IsNullOrWhiteSpace($DatabaseMigratorPath)) {
    $DatabaseMigratorPath = Join-Path $provisionerDirectory '..\artifacts\windows-publish\migrator\MDGsm.DbMigrator.exe'
}
if ([string]::IsNullOrWhiteSpace($ApplicationMigrationScriptPath)) {
    $ApplicationMigrationScriptPath = Join-Path $provisionerDirectory 'Apply-MDGsmApplicationMigrations.ps1'
}

Add-Type -AssemblyName System.Security -ErrorAction Stop
$pgServiceName = 'MDGsmPostgreSQL18'
$pgInstallRoot = Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18'
$pgDataRoot = Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18'
$pgDataDirectory = Join-Path $pgDataRoot 'data'
$provisioningRoot = Join-Path $env:ProgramData 'MD-Gsm\Provisioning'
$stateDirectory = Join-Path $provisioningRoot 'PostgreSQL'
$statePath = Join-Path $stateDirectory 'cluster-state.json'
$setupStateDirectory = Join-Path $provisioningRoot 'Setup'
$setupStatePath = Join-Path $setupStateDirectory 'setup-state.json'
$adminSecretPath = Join-Path $stateDirectory 'cluster-admin.dpapi'
$migrationSecretsDirectory = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Migration'
$migrationSecretPath = Join-Path $migrationSecretsDirectory 'migration-login.dpapi'
$archiveName = 'postgresql-18.7-2-windows-x64-binaries.zip'
$expectedPostgreSqlVersion = '18.7'
$expectedArchiveSha256 = '74f3740a2e7844118857f297c2067d226f8f2b0652de96022ce54bb27cd60a79'
$postgresServiceAccount = 'NT AUTHORITY\LocalService'
$databaseName = 'mdgsm'
$runtimeLogin = 'mdgsm_api_runtime'
$runtimeGroup = 'mdgsm_runtime'
$apiServiceSid = 'NT SERVICE\MDGsmApi'
$apiSecretsDirectory = Split-Path -Parent $ProtectedConnectionFile
$auditIngestionConnectionFile = Join-Path $apiSecretsDirectory 'audit-ingestion-connection.dpapi'
$auditWorkerConnectionFile = Join-Path $apiSecretsDirectory 'audit-outbox-worker-connection.dpapi'
$identityAccessPrivacyHmacKeyFile = Join-Path $apiSecretsDirectory 'identityaccess-privacy-hmac.dpapi'
$psqlPath = Join-Path $pgInstallRoot 'bin\psql.exe'
$pgIsReadyPath = Join-Path $pgInstallRoot 'bin\pg_isready.exe'
$script:freshInstallAttempt = $false
$script:createdProvisioningRoot = $false
$script:createdPostgreSqlStateDirectory = $false
$script:createdPostgreSqlInstallRoot = $false
$script:createdPostgreSqlDataRoot = $false
$script:createdProtectedConnectionFile = $false
$script:createdIdentityAccessPrivacyHmacKeyFile = $false
$script:createdSecretsDirectory = $false
$script:createdApiSecretsDirectory = $false
$script:createdMigrationSecretsDirectory = $false

function Get-CurrentAdminSid {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Central database provisioning requires an elevated local administrator.'
    }
    return $identity.User
}

function Get-AccountSid([string] $Account) {
    if ([string]::IsNullOrWhiteSpace($Account)) { throw 'Account name is empty.' }
    $servicePrefix = 'NT SERVICE\'
    if ($Account.StartsWith($servicePrefix, [StringComparison]::OrdinalIgnoreCase)) {
        $serviceName = $Account.Substring($servicePrefix.Length)
        if ([string]::IsNullOrWhiteSpace($serviceName)) { throw 'Service account name is empty.' }
        $scOutput = & (Join-Path $env:windir 'System32\sc.exe') showsid $serviceName 2>&1
        if ($LASTEXITCODE -ne 0) { throw "Service Control Manager could not resolve service SID for '$serviceName'." }
        $sidMatch = [regex]::Match(($scOutput -join [Environment]::NewLine), 'S-1-5-80-(?:[0-9]+-){4}[0-9]+')
        if (-not $sidMatch.Success) { throw "Service Control Manager returned no valid service SID for '$serviceName'." }
        return [Security.Principal.SecurityIdentifier]::new($sidMatch.Value)
    }
    return ([Security.Principal.NTAccount]::new($Account)).Translate([Security.Principal.SecurityIdentifier])
}
function Set-RestrictedDirectoryAcl([string] $Path, [bool] $AllowApiService, [bool] $AllowPostgresService = $false) {
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) { New-Item -ItemType Directory -Path $Path -Force | Out-Null }
    $adminSid = Get-CurrentAdminSid
    $systemSid = [Security.Principal.SecurityIdentifier]::new('S-1-5-18')
    $acl = [System.Security.AccessControl.DirectorySecurity]::new()
    $acl.SetAccessRuleProtection($true, $false)
    $acl.SetOwner($adminSid)
    foreach ($sid in @($adminSid, $systemSid)) {
        $rule = [System.Security.AccessControl.FileSystemAccessRule]::new(
            $sid, [System.Security.AccessControl.FileSystemRights]::FullControl,
            [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [System.Security.AccessControl.InheritanceFlags]::ObjectInherit,
            [System.Security.AccessControl.PropagationFlags]::None,
            [System.Security.AccessControl.AccessControlType]::Allow)
        $acl.AddAccessRule($rule)
    }
    if ($AllowApiService) {
        $serviceSid = Get-AccountSid $apiServiceSid
        $rule = [System.Security.AccessControl.FileSystemAccessRule]::new(
            $serviceSid, [System.Security.AccessControl.FileSystemRights]::ReadAndExecute,
            [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [System.Security.AccessControl.InheritanceFlags]::ObjectInherit,
            [System.Security.AccessControl.PropagationFlags]::None,
            [System.Security.AccessControl.AccessControlType]::Allow)
        $acl.AddAccessRule($rule)
    }
    if ($AllowPostgresService) {
        $serviceSid = Get-AccountSid ("NT SERVICE\" + $pgServiceName)
        $rule = [System.Security.AccessControl.FileSystemAccessRule]::new(
            $serviceSid, [System.Security.AccessControl.FileSystemRights]::ReadAndExecute,
            [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [System.Security.AccessControl.InheritanceFlags]::ObjectInherit,
            [System.Security.AccessControl.PropagationFlags]::None,
            [System.Security.AccessControl.AccessControlType]::Allow)
        $acl.AddAccessRule($rule)
    }
    [System.IO.Directory]::SetAccessControl($Path, $acl)
}

function Set-RestrictedFileAcl([string] $Path, [bool] $AllowApiService) {
    $adminSid = Get-CurrentAdminSid
    $systemSid = [Security.Principal.SecurityIdentifier]::new('S-1-5-18')
    $acl = [System.Security.AccessControl.FileSecurity]::new()
    $acl.SetAccessRuleProtection($true, $false)
    $acl.SetOwner($adminSid)
    foreach ($sid in @($adminSid, $systemSid)) {
        $rule = [System.Security.AccessControl.FileSystemAccessRule]::new(
            $sid, [System.Security.AccessControl.FileSystemRights]::FullControl,
            [System.Security.AccessControl.AccessControlType]::Allow)
        $acl.AddAccessRule($rule)
    }
    if ($AllowApiService) {
        $serviceSid = Get-AccountSid $apiServiceSid
        # Allowed file ACEs receive Synchronize automatically when omitted.
        # Specify the complete read-only mask explicitly for deterministic attestation.
        $serviceReadRights = [System.Security.AccessControl.FileSystemRights]::Read -bor
            [System.Security.AccessControl.FileSystemRights]::Synchronize
        $rule = [System.Security.AccessControl.FileSystemAccessRule]::new(
            $serviceSid, $serviceReadRights,
            [System.Security.AccessControl.AccessControlType]::Allow)
        $acl.AddAccessRule($rule)
    }
    [System.IO.File]::SetAccessControl($Path, $acl)
}

function Protect-Text([string] $Text, [string] $Path, [bool] $AllowApiService) {
    $parent = [System.IO.Path]::GetDirectoryName([System.IO.Path]::GetFullPath($Path))
    Set-RestrictedDirectoryAcl $parent $AllowApiService
    if (Test-Path -LiteralPath $Path) {
        throw "Protected provisioning file already exists; refusing to overwrite it: $([System.IO.Path]::GetFileName($Path))"
    }
    $plain = [System.Text.Encoding]::UTF8.GetBytes($Text)
    $cipher = [System.Security.Cryptography.ProtectedData]::Protect(
        $plain, $null, [System.Security.Cryptography.DataProtectionScope]::LocalMachine)
    try {
        $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        try { $stream.Write($cipher, 0, $cipher.Length) } finally { $stream.Dispose() }
        Set-RestrictedFileAcl $Path $AllowApiService
    }
    finally {
        [System.Array]::Clear($plain, 0, $plain.Length)
        [System.Array]::Clear($cipher, 0, $cipher.Length)
    }
}

function Unprotect-Text([string] $Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Required protected provisioning file is missing: $([System.IO.Path]::GetFileName($Path))"
    }
    $cipher = [System.IO.File]::ReadAllBytes($Path)
    $plain = $null
    try {
        $plain = [System.Security.Cryptography.ProtectedData]::Unprotect(
            $cipher, $null, [System.Security.Cryptography.DataProtectionScope]::LocalMachine)
        return [System.Text.Encoding]::UTF8.GetString($plain)
    }
    finally {
        [System.Array]::Clear($cipher, 0, $cipher.Length)
        if ($null -ne $plain) { [System.Array]::Clear($plain, 0, $plain.Length) }
    }
}

function Assert-IdentityAccessPrivacyHmacKeyFile(
    [string] $Path,
    [string] $ExpectedProvisioningAdminSid
) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw 'The protected IdentityAccess privacy HMAC key file is missing.'
    }

    $encoded = $null
    $keyBytes = $null
    try {
        $encoded = Unprotect-Text $Path
        $keyBytes = [Convert]::FromBase64String($encoded)
        if ($keyBytes.Length -ne 32 -or
            -not [string]::Equals(
                [Convert]::ToBase64String($keyBytes), $encoded, [StringComparison]::Ordinal)) {
            throw 'The protected IdentityAccess privacy HMAC key is not canonical Base64 for exactly 256 random bits.'
        }
    }
    catch {
        throw 'The protected IdentityAccess privacy HMAC key failed DPAPI or 256-bit format validation; refusing to replace it.'
    }
    finally {
        if ($null -ne $keyBytes) {
            [System.Array]::Clear($keyBytes, 0, $keyBytes.Length)
        }
        $encoded = $null
    }

    $acl = Get-PathAccessControl -Path $Path
    if (-not $acl.AreAccessRulesProtected) {
        throw 'The protected IdentityAccess privacy HMAC key file inherits access; refusing to use it.'
    }

    try {
        $ownerSid = ([System.Security.Principal.NTAccount]::new([string]$acl.Owner)).Translate(
            [System.Security.Principal.SecurityIdentifier]).Value
        $adminSid = [System.Security.Principal.SecurityIdentifier]::new(
            $ExpectedProvisioningAdminSid).Value
    }
    catch {
        throw 'The protected IdentityAccess privacy HMAC key file has no valid recorded owner identity.'
    }

    $systemSid = 'S-1-5-18'
    $serviceSid = (Get-AccountSid $apiServiceSid).Value
    if ($ownerSid -cne $adminSid) {
        throw 'The protected IdentityAccess privacy HMAC key file owner differs from the original provisioning administrator.'
    }

    $rules = @($acl.Access)
    if ($rules.Count -ne 3) {
        throw 'The protected IdentityAccess privacy HMAC key ACL must contain exactly three explicit entries.'
    }

    $fullControl = [int][System.Security.AccessControl.FileSystemRights]::FullControl
    $serviceRead = [int]([System.Security.AccessControl.FileSystemRights]::Read -bor
        [System.Security.AccessControl.FileSystemRights]::Synchronize)
    $seen = @{}
    foreach ($rule in $rules) {
        $sid = $rule.IdentityReference.Translate(
            [System.Security.Principal.SecurityIdentifier]).Value
        if ($sid -notin @($adminSid, $systemSid, $serviceSid) -or
            $rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow -or
            $rule.IsInherited -or
            $rule.InheritanceFlags -ne [System.Security.AccessControl.InheritanceFlags]::None -or
            $rule.PropagationFlags -ne [System.Security.AccessControl.PropagationFlags]::None -or
            $seen.ContainsKey($sid)) {
            throw 'The protected IdentityAccess privacy HMAC key ACL contains an unexpected, inherited, deny or duplicate entry.'
        }

        $expectedRights = if ($sid -eq $serviceSid) { $serviceRead } else { $fullControl }
        if ([int]$rule.FileSystemRights -ne $expectedRights) {
            throw 'The protected IdentityAccess privacy HMAC key ACL grants an unexpected permission.'
        }
        $seen[$sid] = $true
    }

    foreach ($sid in @($adminSid, $systemSid, $serviceSid)) {
        if (-not $seen.ContainsKey($sid)) {
            throw 'The protected IdentityAccess privacy HMAC key ACL is missing an authorized principal.'
        }
    }
}

function New-AuditSecurityPassword {
    $bytes = [byte[]]::new(48)
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) }
    finally { $rng.Dispose() }
    try {
        return [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
    }
    finally { [System.Array]::Clear($bytes, 0, $bytes.Length) }
}

function Assert-AuditSecurityProtectedConnectionFile(
    [string] $Path,
    [string] $ExpectedProvisioningAdminSid,
    [string] $ExpectedLogin
) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw 'A protected AuditSecurity service connection file is missing.'
    }

    $connectionString = Unprotect-Text $Path
    $pattern = '^Host=127\.0\.0\.1;Port=(\d{4,5});Database=mdgsm;Username=' +
        [regex]::Escape($ExpectedLogin) +
        ';Password=([A-Za-z0-9_-]{40,80});Timeout=15;Command Timeout=120;Pooling=true    [string] $Path,
    [string] $ExpectedProvisioningAdminSid
) {
    if (-not $script:freshInstallAttempt) {
        throw 'The IdentityAccess privacy HMAC key is missing on an existing installation; Repair will not silently create or rotate it.'
    }
    if (Test-Path -LiteralPath $Path) {
        throw 'The IdentityAccess privacy HMAC key already exists; Setup will not overwrite or rotate it.'
    }
    $currentProvisioningAdminSid = (Get-CurrentAdminSid).Value
    if ($currentProvisioningAdminSid -cne ([System.Security.Principal.SecurityIdentifier]::new(
            $ExpectedProvisioningAdminSid)).Value) {
        throw 'The interrupted IdentityAccess privacy HMAC provisioning must resume under the original provisioning administrator.'
    }

    $keyBytes = [byte[]]::new(32)
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $encoded = $null
    try {
        $rng.GetBytes($keyBytes)
        $encoded = [Convert]::ToBase64String($keyBytes)
        # Mark ownership before CreateNew so a partial file is removed by
        # first-install rollback. Protect-Text uses DPAPI LocalMachine and the
        # exact Admin/SYSTEM/API-service read-only ACL used for the DB secret.
        $script:createdIdentityAccessPrivacyHmacKeyFile = $true
        Protect-Text $encoded $Path $true
        Assert-IdentityAccessPrivacyHmacKeyFile $Path $ExpectedProvisioningAdminSid
    }
    finally {
        $rng.Dispose()
        [System.Array]::Clear($keyBytes, 0, $keyBytes.Length)
        $encoded = $null
    }
}

function Set-PostgresDataRootAcl {
    $serviceRecord = Get-CimInstance -ClassName Win32_Service -Filter "Name='$pgServiceName'" -ErrorAction Stop
    if (-not [string]::Equals(([string]$serviceRecord.StartName).Trim(), $postgresServiceAccount, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'The PostgreSQL service must run as NT AUTHORITY\LocalService.'
    }
    $serviceSid = Get-AccountSid ("NT SERVICE\" + $pgServiceName)
    $adminSid = Get-CurrentAdminSid
    $systemSid = [Security.Principal.SecurityIdentifier]::new('S-1-5-18')

    # The data directory may have been created before the service registration
    # completed. Protect both the root and data directory explicitly so the
    # service SID receives the same narrowly-scoped inherited rights on the
    # actual cluster files, not only on the parent directory.
    foreach ($directory in @($pgDataRoot, $pgDataDirectory)) {
        if (-not (Test-Path -LiteralPath $directory -PathType Container)) {
            New-Item -ItemType Directory -Path $directory -Force | Out-Null
        }
        $acl = [System.Security.AccessControl.DirectorySecurity]::new()
        $acl.SetAccessRuleProtection($true, $false)
        $acl.SetOwner($adminSid)
        foreach ($sid in @($adminSid, $systemSid)) {
            $rule = [System.Security.AccessControl.FileSystemAccessRule]::new(
                $sid, [System.Security.AccessControl.FileSystemRights]::FullControl,
                [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [System.Security.AccessControl.InheritanceFlags]::ObjectInherit,
                [System.Security.AccessControl.PropagationFlags]::None,
                [System.Security.AccessControl.AccessControlType]::Allow)
            $acl.AddAccessRule($rule)
        }
        $rights = [System.Security.AccessControl.FileSystemRights]::Modify -bor [System.Security.AccessControl.FileSystemRights]::Synchronize
        $serviceRule = [System.Security.AccessControl.FileSystemAccessRule]::new(
            $serviceSid, $rights,
            [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [System.Security.AccessControl.InheritanceFlags]::ObjectInherit,
            [System.Security.AccessControl.PropagationFlags]::None,
            [System.Security.AccessControl.AccessControlType]::Allow)
        $acl.AddAccessRule($serviceRule)
        [System.IO.Directory]::SetAccessControl($directory, $acl)
    }
}

function Write-State($State) {
    Set-RestrictedDirectoryAcl $stateDirectory $false
    $tempPath = $statePath + '.tmp'
    $json = $State | ConvertTo-Json -Depth 5
    [System.IO.File]::WriteAllText($tempPath, $json, [System.Text.UTF8Encoding]::new($false))
    Set-RestrictedFileAcl $tempPath $false
    if (Test-Path -LiteralPath $statePath) {
        $backupPath = $statePath + '.' + [Guid]::NewGuid().ToString('N') + '.bak'
        try {
            [System.IO.File]::Replace($tempPath, $statePath, $backupPath, $true)
        }
        finally {
            if (Test-Path -LiteralPath $backupPath) {
                Remove-Item -LiteralPath $backupPath -Force -ErrorAction SilentlyContinue
            }
        }
    } else {
        [System.IO.File]::Move($tempPath, $statePath)
    }
}

 # Central Setup lifecycle creation and mutation belong exclusively to the O-46 LocalSystem initializer.
function New-InstallationIdV7 {
    $randomBytes = New-Object byte[] 16
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($randomBytes) }
    finally { $rng.Dispose() }

    $timestamp = [long][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    if ($timestamp -lt 0 -or $timestamp -gt 281474976710655) {
        throw 'The current UTC timestamp cannot be represented in a UUIDv7 InstallationId.'
    }

    # UUIDv7 stores the Unix timestamp in the first 48 RFC-order bits.
    $rfcBytes = New-Object byte[] 16
    [System.Array]::Copy($randomBytes, $rfcBytes, 16)
    $rfcBytes[0] = [byte](($timestamp -shr 40) -band 0xFF)
    $rfcBytes[1] = [byte](($timestamp -shr 32) -band 0xFF)
    $rfcBytes[2] = [byte](($timestamp -shr 24) -band 0xFF)
    $rfcBytes[3] = [byte](($timestamp -shr 16) -band 0xFF)
    $rfcBytes[4] = [byte](($timestamp -shr 8) -band 0xFF)
    $rfcBytes[5] = [byte]($timestamp -band 0xFF)
    $rfcBytes[6] = [byte](($rfcBytes[6] -band 0x0F) -bor 0x70)
    $rfcBytes[8] = [byte](($rfcBytes[8] -band 0x3F) -bor 0x80)

    # System.Guid(byte[]) uses mixed-endian fields for the first 8 bytes.
    $guidBytes = [byte[]]@(
        $rfcBytes[3], $rfcBytes[2], $rfcBytes[1], $rfcBytes[0],
        $rfcBytes[5], $rfcBytes[4], $rfcBytes[7], $rfcBytes[6],
        $rfcBytes[8], $rfcBytes[9], $rfcBytes[10], $rfcBytes[11],
        $rfcBytes[12], $rfcBytes[13], $rfcBytes[14], $rfcBytes[15]
    )
    $value = ([Guid]::new($guidBytes)).ToString('D').ToLowerInvariant()
    if (-not (Test-InstallationIdV7 $value)) {
        throw 'The UUIDv7 InstallationId generator produced an invalid RFC 9562 value.'
    }
    return $value
}

function Test-InstallationIdV7([string] $Value) {
    if ([string]::IsNullOrWhiteSpace($Value) -or
        $Value -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$') {
        return $false
    }
    try {
        $parsed = [Guid]::ParseExact($Value, 'D')
        return ($parsed -ne [Guid]::Empty)
    }
    catch {
        return $false
    }
}

function Assert-SetupLifecycleAcl(
    [string] $Path,
    [bool] $IsDirectory,
    [string] $ExpectedAdminSid,
    [string] $ExpectedApiServiceSid
) {
    if ([string]::IsNullOrWhiteSpace($ExpectedApiServiceSid)) {
        throw 'The exact MDGsmApi Service SID is required to verify the O-46 lifecycle ACL.'
    }
    $acl = Get-PathAccessControl -Path $Path -IsDirectory:$IsDirectory
    if (-not $acl.AreAccessRulesProtected) {
        throw 'The existing Central Setup lifecycle ACL is not protected from inheritance.'
    }

    $ownerSid = ([System.Security.Principal.NTAccount]::new([string]$acl.Owner)).Translate(
        [System.Security.Principal.SecurityIdentifier])
    if ($ownerSid.Value -cne 'S-1-5-18') {
        throw 'The existing Central Setup lifecycle file and directory must be owned by LocalSystem.'
    }

    $setupSid = [System.Security.Principal.SecurityIdentifier]::new($ExpectedAdminSid).Value
    $apiSid = [System.Security.Principal.SecurityIdentifier]::new($ExpectedApiServiceSid).Value
    $requiredSids = @('S-1-5-18', $setupSid, $apiSid)
    if ($requiredSids.Count -ne 3) {
        throw 'The original Setup and API service principals must be distinct from SYSTEM and each other.'
    }
    $rules = @($acl.Access)
    if ($rules.Count -ne 3) {
        throw 'The existing Central Setup lifecycle ACL must contain exactly three principals.'
    }

    $seen = @{}
    $directoryInheritance = [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor
        [System.Security.AccessControl.InheritanceFlags]::ObjectInherit
    foreach ($rule in $rules) {
        $sid = $rule.IdentityReference.Translate(
            [System.Security.Principal.SecurityIdentifier]).Value
        if ($sid -notin $requiredSids -or
            $rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow -or
            $rule.IsInherited -or
            $rule.PropagationFlags -ne [System.Security.AccessControl.PropagationFlags]::None -or
            $seen.ContainsKey($sid)) {
            throw 'The existing Central Setup lifecycle ACL contains an unexpected, inherited, duplicate or deny ACE.'
        }
        $seen[$sid] = $true

        if ($IsDirectory) {
            if ($rule.InheritanceFlags -ne $directoryInheritance) {
                throw 'The existing Central Setup lifecycle directory ACE has unexpected inheritance flags.'
            }
        }
        elseif ($rule.InheritanceFlags -ne [System.Security.AccessControl.InheritanceFlags]::None) {
            throw 'The existing Central Setup lifecycle file ACE unexpectedly inherits.'
        }

        if ([int]$rule.FileSystemRights -ne [int][System.Security.AccessControl.FileSystemRights]::FullControl) {
            throw 'The existing Central Setup lifecycle ACE is not exact FullControl for its authorized principal.'
        }
    }

    foreach ($sid in $requiredSids) {
        if (-not $seen.ContainsKey($sid)) {
            throw 'The existing Central Setup lifecycle ACL is missing a required principal.'
        }
    }
}

function Get-ExistingSetupLifecycleInstallationId($State) {
    if (-not (Test-Path -LiteralPath $setupStatePath -PathType Leaf)) {
        return $null
    }

    $adminSidText = [string]$State.ProvisioningAdminSid
    try {
        $adminSid = [System.Security.Principal.SecurityIdentifier]::new($adminSidText).Value
    }
    catch {
        throw 'The legacy PostgreSQL State has no valid recorded provisioning administrator SID for Setup identity recovery.'
    }

    $apiService = Get-CimInstance Win32_Service -Filter "Name='MDGsmApi'" -ErrorAction SilentlyContinue
    if ($null -eq $apiService) {
        throw 'The MDGsmApi service is not registered; refusing to recover a legacy InstallationId from an unverified lifecycle ACL.'
    }
    $scExe = Join-Path $env:windir 'System32\sc.exe'
    $sidOutput = & $scExe showsid 'MDGsmApi' 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw 'Service Control Manager could not verify the API Service SID while recovering Central Setup identity.'
    }
    $sidMatch = [regex]::Match(($sidOutput -join [Environment]::NewLine), 'S-1-5-80-(?:[0-9]+-){4}[0-9]+')
    if (-not $sidMatch.Success) {
        throw 'Service Control Manager returned no valid API Service SID while recovering Central Setup identity.'
    }
    $apiServiceSid = [System.Security.Principal.SecurityIdentifier]::new($sidMatch.Value).Value

    Assert-SetupLifecycleAcl -Path $setupStateDirectory -IsDirectory $true -ExpectedAdminSid $adminSid -ExpectedApiServiceSid $apiServiceSid
    Assert-SetupLifecycleAcl -Path $setupStatePath -IsDirectory $false -ExpectedAdminSid $adminSid -ExpectedApiServiceSid $apiServiceSid

    try {
        $setupState = [System.IO.File]::ReadAllText(
            $setupStatePath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    }
    catch {
        throw 'The existing Central Setup lifecycle state is unreadable; refusing to generate a replacement installation identity.'
    }

    $installationId = [string]$setupState.InstallationId
    if ([int]$setupState.SchemaVersion -ne 1 -or
        -not (Test-InstallationIdV7 $installationId) -or
        [string]$setupState.Status -notin @('NotStarted', 'OwnerBound', 'OrganizationCreated', 'InitialFiscalPeriodCreated', 'Completed', 'RecoveryRequired') -or
        $null -eq $setupState.Receipts) {
        throw 'The existing Central Setup lifecycle state is invalid; refusing to generate a replacement installation identity.'
    }
    if ([string]$setupState.Status -ne 'RecoveryRequired' -and
        -not (Test-InstallationIdV7 ([string]$setupState.SetupOperationId))) {
        throw 'The existing Central Setup lifecycle has no valid stable SetupOperationId; refusing to generate a replacement installation identity.'
    }

    Write-Host ('RECOVERY: restored the legacy PostgreSQL InstallationId from the ACL-verified Central Setup lifecycle state: ' + $installationId)
    return $installationId
}

function Ensure-InstallationId($State) {
    $hasProperty = $false
    $value = $null
    if ($State -is [System.Collections.IDictionary]) {
        $hasProperty = $State.Contains('InstallationId')
        if ($hasProperty) { $value = [string]$State['InstallationId'] }
    }
    else {
        $property = $State.PSObject.Properties['InstallationId']
        $hasProperty = ($null -ne $property)
        if ($hasProperty) { $value = [string]$property.Value }
    }

    # A missing property identifies a legacy state created before InstallationId
    # existed. Add it once and atomically persist it. An existing empty or
    # malformed value is corruption and must never be silently replaced.
    if (-not $hasProperty) {
        # The protected Setup lifecycle file is the durable identity authority
        # for installations created after the central Setup state was introduced.
        # Recover its exact InstallationId before considering a new UUIDv7.
        $value = Get-ExistingSetupLifecycleInstallationId $State
        if ([string]::IsNullOrWhiteSpace([string]$value)) {
            $value = New-InstallationIdV7
        }
        if ($State -is [System.Collections.IDictionary]) {
            $State['InstallationId'] = $value
        }
        else {
            $State | Add-Member -MemberType NoteProperty -Name InstallationId -Value $value
        }
        Write-State $State
        return $value
    }

    if (-not (Test-InstallationIdV7 $value)) {
        throw 'The existing central InstallationId is empty or invalid; refusing to replace or adopt a different installation identity.'
    }
    return $value
}

function New-RandomPassword {
    $bytes = [byte[]]::new(48)
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) }
    finally { $rng.Dispose() }
    try {
        return [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
    }
    finally { [System.Array]::Clear($bytes, 0, $bytes.Length) }
}

function Get-FreeLocalPort {
    # Probe with the .NET socket API instead of Get-NetTCPConnection. The
    # provisioner is launched by the inbox Windows PowerShell host, where
    # optional NetTCPIP module auto-loading is not a deployment dependency.
    for ($candidate = 5432; $candidate -le 5500; $candidate++) {
        $probe = $null
        try {
            $probe = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $candidate)
            $probe.Start()
            return $candidate
        }
        catch [System.Net.Sockets.SocketException] {
            # This port is already bound; continue to the next approved port.
        }
        finally {
            if ($null -ne $probe) { $probe.Stop() }
        }
    }
    throw 'No free local PostgreSQL port was found in the approved 5432-5500 range.'
}

function Write-RestrictedTextFile([string] $Path, [string] $Text) {
    $parent = [System.IO.Path]::GetDirectoryName([System.IO.Path]::GetFullPath($Path))
    Set-RestrictedDirectoryAcl $parent $false
    [System.IO.File]::WriteAllText($Path, $Text, [System.Text.Encoding]::ASCII)
    Set-RestrictedFileAcl $Path $false
}

function Invoke-Psql([string] $Database, [string] $User, [string] $Password, [string] $Sql) {
    $sqlPath = Join-Path $provisioningRoot ('sql-' + [Guid]::NewGuid().ToString('N') + '.txt')
    $process = $null
    try {
        Set-RestrictedDirectoryAcl $provisioningRoot $false
        Write-RestrictedTextFile $sqlPath $Sql

        # Keep native stderr separate from PowerShell's error stream. PostgreSQL
        # can emit a harmless NOTICE for an existing grant; with ErrorActionPreference
        # set to Stop, merging 2>&1 can abort before psql's exit status is checked.
        $startInfo = New-Object System.Diagnostics.ProcessStartInfo
        $startInfo.FileName = $psqlPath
        $startInfo.Arguments = '-X -w -h 127.0.0.1 -p ' + [string]$state.Port +
            ' -U "' + $User.Replace('"', '\"') + '" -d "' + $Database.Replace('"', '\"') +
            '" -v ON_ERROR_STOP=1 -t -A -f "' + $sqlPath + '"'
        $startInfo.UseShellExecute = $false
        $startInfo.CreateNoWindow = $true
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true
        # Scope the credential to the child process, not the installer environment
        # or command-line arguments.
        $startInfo.EnvironmentVariables['PGPASSWORD'] = $Password

        $process = New-Object System.Diagnostics.Process
        $process.StartInfo = $startInfo
        if (-not $process.Start()) {
            throw 'The PostgreSQL command process could not be started.'
        }

        # Drain both pipes asynchronously to avoid blocking on a full pipe.
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        $process.WaitForExit()
        $standardOutput = $stdoutTask.GetAwaiter().GetResult()
        $standardError = $stderrTask.GetAwaiter().GetResult()
        $exitCode = $process.ExitCode
        if ($exitCode -ne 0) {
            # Never include SQL, passwords, or raw provider diagnostics in the error.
            throw "A PostgreSQL provisioning operation failed (psql exit $exitCode). Sensitive SQL output was suppressed."
        }

        # stderr NOTICE/WARNING output is informational when psql exits successfully.
        # Only stdout is returned to callers that parse query results.
        return $standardOutput.Trim()
    }
    finally {
        if ($null -ne $process) { $process.Dispose() }
        Remove-Item -LiteralPath $sqlPath -Force -ErrorAction SilentlyContinue
    }
}

function Wait-PostgresReady {
    for ($attempt = 0; $attempt -lt 60; $attempt++) {
        & $pgIsReadyPath -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres | Out-Null
        if ($LASTEXITCODE -eq 0) { return }
        Start-Sleep -Seconds 2
    }
    throw 'The managed PostgreSQL 18 Windows service did not become ready within 120 seconds.'
}

function Get-ProvisioningSql([string] $FileName, [hashtable] $Tokens = @{}) {
    if ([System.IO.Path]::GetFileName($FileName) -ne $FileName) { throw 'Provisioning SQL file names must not contain a path.' }
    $path = Join-Path $ProvisioningSqlDirectory $FileName
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw ("A required bundled SQL provisioning file is missing: " + $FileName) }
    $sql = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
    foreach ($token in $Tokens.Keys) { $sql = $sql.Replace([string]$token, [string]$Tokens[$token]) }
    if ($sql -match '__MDGSM_[A-Z0-9_]+__') { throw ("A bundled SQL template contains an unresolved token: " + $FileName) }
    return $sql
}

function Assert-ProvisioningSqlBundle {
    foreach ($fileName in @('0000-create-database.sql','0001-create-runtime-group.sql','0002-create-api-login.sql','0003-grant-connect.sql','0003-auditsecurity-delivery-identities.sql')) {
        $sql = if ($fileName -eq '0002-create-api-login.sql') {
            Get-ProvisioningSql $fileName @{ '__MDGSM_API_PASSWORD_SQL_LITERAL__' = (ConvertTo-SqlLiteral 'MDGSM_PREFLIGHT_ONLY') }
        } else {
            Get-ProvisioningSql $fileName
        }
        if ([string]::IsNullOrWhiteSpace([string]$sql)) {
            throw ("A required bundled SQL provisioning file is empty: " + $fileName)
        }
    }
    if (-not $SkipApplicationMigrations) {
        foreach ($fileName in @(
            'identityaccess-runtime-role-grants.sql',
            'organization-first-run-runtime-role-grants.sql',
            'accounting-first-run-runtime-role-grants.sql'
        )) {
            $path = Join-Path $OperationsSqlDirectory $fileName
            if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or
                (Get-Item -LiteralPath $path).Length -le 0) {
                throw ("A required application Runtime grants file is missing or empty: " + $fileName)
            }
        }
        if (-not (Test-Path -LiteralPath $DatabaseMigratorPath -PathType Leaf)) {
            throw 'The self-contained application database migrator is missing from Setup.'
        }
        if (-not (Test-Path -LiteralPath $ApplicationMigrationScriptPath -PathType Leaf)) {
            throw 'The application migration activation script is missing from Setup.'
        }
    }
}

function ConvertTo-SqlLiteral([string] $Value) {
    if ($null -eq $Value) { throw 'A required SQL literal is null.' }
    return ("'" + $Value.Replace("'", "''") + "'")
}

function Get-RoleExists([string] $Role, [string] $AdminPassword) {
    $result = Invoke-Psql 'postgres' 'postgres' $AdminPassword "SELECT count(*) FROM pg_roles WHERE rolname = '$Role';"
    return ($result -eq '1')
}

function Get-DatabaseExists([string] $AdminPassword) {
    $result = Invoke-Psql 'postgres' 'postgres' $AdminPassword "SELECT count(*) FROM pg_database WHERE datname = '$databaseName';"
    return ($result -eq '1')
}

function Test-ManagedCluster([string] $AdminPassword) {
    $version = Invoke-Psql 'postgres' 'postgres' $AdminPassword 'SHOW server_version;'
    if ($version -notmatch ('^' + [regex]::Escape($expectedPostgreSqlVersion) + '(?:\s|$)')) {
        throw ("The managed PostgreSQL service must be exactly version " + $expectedPostgreSqlVersion + ".")
    }

    # Service name, port and major version do not uniquely identify a cluster.
    # Prove the server is using this installer's exact data directory and retain
    # PostgreSQL's immutable system identifier across Repair/reinstall.
    $actualDataDirectory = Invoke-Psql 'postgres' 'postgres' $AdminPassword 'SHOW data_directory;'
    $expectedDataDirectory = [System.IO.Path]::GetFullPath($pgDataDirectory).TrimEnd('\')
    $normalizedDataDirectory = [System.IO.Path]::GetFullPath($actualDataDirectory.Replace('/', '\')).TrimEnd('\')
    if (-not [string]::Equals($normalizedDataDirectory, $expectedDataDirectory, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw 'The PostgreSQL service is connected to an unexpected data directory; refusing to adopt or modify this cluster.'
    }

    $actualPort = Invoke-Psql 'postgres' 'postgres' $AdminPassword 'SHOW port;'
    if ([int]$actualPort -ne [int]$state.Port) {
        throw 'The PostgreSQL service is not listening on the product-owned port recorded in installation state.'
    }

    $systemIdentifier = Invoke-Psql 'postgres' 'postgres' $AdminPassword 'SELECT system_identifier::text FROM pg_control_system();'
    if ($systemIdentifier -notmatch '^\d{10,20}$') {
        throw 'PostgreSQL returned an invalid cluster system identifier; refusing to attest this cluster.'
    }

    $storedSystemIdentifier = [string]$state.PostgreSqlSystemIdentifier
    if (-not [string]::IsNullOrWhiteSpace($storedSystemIdentifier)) {
        if ($storedSystemIdentifier -cne $systemIdentifier) {
            throw 'The PostgreSQL cluster system identifier changed; refusing to adopt a different or reinitialized cluster.'
        }
    }
    elseif ($state.Status -eq 'ready') {
        throw 'The completed installation state has no PostgreSQL cluster system identifier; refusing an unverified Repair/adoption.'
    }
    else {
        if ($state -is [System.Collections.IDictionary]) {
            $state['PostgreSqlSystemIdentifier'] = $systemIdentifier
        }
        else {
            $state | Add-Member -MemberType NoteProperty -Name PostgreSqlSystemIdentifier -NotePropertyValue $systemIdentifier -Force
        }
        Write-State $state
    }

    $listen = Invoke-Psql 'postgres' 'postgres' $AdminPassword 'SHOW listen_addresses;'
    if ($listen -ne '127.0.0.1') {
        Invoke-Psql 'postgres' 'postgres' $AdminPassword "ALTER SYSTEM SET listen_addresses = '127.0.0.1';"
        Restart-Service -Name $pgServiceName -Force
        Wait-PostgresReady
    }
}

function Test-ApiConnectionString([string] $ConnectionString) {
    $pattern = '^Host=127\.0\.0\.1;Port=(\d{4,5});Database=mdgsm;Username=mdgsm_api_runtime;Password=([A-Za-z0-9_-]{40,80});Timeout=15;Command Timeout=30;Pooling=true$'
    if ($ConnectionString -notmatch $pattern) {
        throw 'The protected API connection string does not match the fixed local runtime configuration.'
    }
    if ([int]$Matches[1] -ne [int]$state.Port) {
        throw 'The protected API connection string port does not match the managed cluster.'
    }
    return $Matches[2]
}

function Get-Sha256Hex([string] $Path) {
    # Use .NET directly so archive verification does not depend on importing
    # the optional Microsoft.PowerShell.Utility module in the child host.
    $algorithm = [System.Security.Cryptography.SHA256]::Create()
    $stream = $null
    try {
        $stream = [System.IO.File]::OpenRead($Path)
        $digest = $algorithm.ComputeHash($stream)
        return ([System.BitConverter]::ToString($digest).Replace('-', '').ToLowerInvariant())
    }
    finally {
        if ($null -ne $stream) { $stream.Dispose() }
        $algorithm.Dispose()
    }
}

function Assert-EmbeddedPostgreSqlArchive {
    if (-not (Test-Path -LiteralPath $PostgreSqlArchivePath -PathType Leaf)) {
        throw ("The embedded PostgreSQL archive is missing: " + $archiveName + ". Network download is intentionally disabled.")
    }
    $actualHash = Get-Sha256Hex $PostgreSqlArchivePath
    if ($actualHash -cne $expectedArchiveSha256) { throw 'The embedded PostgreSQL archive SHA-256 does not match the approved EDB release.' }
}
function Invoke-PostgresNativeCommand([string] $Executable, [string[]] $Arguments, [string] $Operation) {
    $logDirectory = Join-Path $stateDirectory 'logs'
    Set-RestrictedDirectoryAcl $logDirectory $false
    $logId = [Guid]::NewGuid().ToString('N')
    $stdoutPath = Join-Path $logDirectory ($logId + '.stdout.log')
    $stderrPath = Join-Path $logDirectory ($logId + '.stderr.log')
    try {
        $process = Start-Process -FilePath $Executable -ArgumentList $Arguments -Wait -PassThru -NoNewWindow -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
        $stdout = if (Test-Path -LiteralPath $stdoutPath) { Get-Content -LiteralPath $stdoutPath -Raw } else { '' }
        $stderr = if (Test-Path -LiteralPath $stderrPath) { Get-Content -LiteralPath $stderrPath -Raw } else { '' }
        if ($process.ExitCode -ne 0) {
            $diagnostic = ($stdout + [Environment]::NewLine + $stderr).Trim()
            if ($diagnostic.Length -gt 5000) { $diagnostic = $diagnostic.Substring(0,5000) }
            throw ("{0} failed with exit code {1}. {2}" -f $Operation,$process.ExitCode,$diagnostic)
        }
        Write-Output ("PASS: " + $Operation + " (exit 0).")
        foreach ($line in (($stdout + [Environment]::NewLine + $stderr) -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })) {
            if ($line -notmatch '(?i)password|pwd\s*=|PGPASSWORD') { Write-Output ($Operation + ': ' + $line) }
        }
    }
    finally {
        if (Test-Path -LiteralPath $stdoutPath) { Remove-Item -LiteralPath $stdoutPath -Force -ErrorAction SilentlyContinue }
        if (Test-Path -LiteralPath $stderrPath) { Remove-Item -LiteralPath $stderrPath -Force -ErrorAction SilentlyContinue }
    }
}
function Ensure-PostgreSqlClusterInitialized {
    if (-not (Test-Path -LiteralPath $pgDataDirectory -PathType Container)) { New-Item -ItemType Directory -Path $pgDataDirectory -Force | Out-Null }
    $versionFile = Join-Path $pgDataDirectory 'PG_VERSION'
    if (Test-Path -LiteralPath $versionFile -PathType Leaf) {
        $dataMajor = ([System.IO.File]::ReadAllText($versionFile)).Trim()
        if ($dataMajor -ne '18') { throw 'The existing product data directory is not PostgreSQL 18; refusing reinitialization.' }
        $controlData = & (Join-Path $pgInstallRoot 'bin\pg_controldata.exe') $pgDataDirectory 2>$null
        if ($LASTEXITCODE -ne 0) { throw 'The existing PostgreSQL data directory is incomplete or unreadable; preserving it.' }
        $idMatch = [regex]::Match((@($controlData) -join [Environment]::NewLine), '(?m)^\s*Database system identifier:\s*(\d{10,20})\s*$')
        if (-not $idMatch.Success) { throw 'The existing PostgreSQL data directory has no verifiable system identifier.' }
        $diskId = $idMatch.Groups[1].Value
        $storedId = [string]$state.PostgreSqlSystemIdentifier
        if (-not [string]::IsNullOrWhiteSpace($storedId) -and $storedId -cne $diskId) { throw 'The on-disk PostgreSQL system identifier differs from installer state; refusing adoption.' }
        if ([string]::IsNullOrWhiteSpace($storedId)) {
            if ($state.Status -eq 'ready') { throw 'Completed installer state is missing its cluster system identifier.' }
            $state.PostgreSqlSystemIdentifier = $diskId
            Write-State $state
        }
        return
    }
    $existingFiles = @(Get-ChildItem -LiteralPath $pgDataDirectory -Force -ErrorAction Stop)
    if ($existingFiles.Count -gt 0) { throw 'PostgreSQL initialization left partial data files without PG_VERSION; preserving them for diagnosis instead of overwriting.' }
    $passwordFile = Join-Path $stateDirectory 'postgres-superuser-password.tmp'
    Write-RestrictedTextFile $passwordFile ([string]$script:clusterSecrets.SuperuserPassword)
    try {
        $initdbPath = Join-Path $pgInstallRoot 'bin\initdb.exe'
        Invoke-PostgresNativeCommand $initdbPath @(
            '-D', ('"' + $pgDataDirectory + '"'),
            '-U', 'postgres',
            ('--pwfile="' + $passwordFile + '"'),
            '--auth-host=scram-sha-256',
            '--auth-local=scram-sha-256',
            '--encoding=UTF8',
            '--no-locale'
        ) 'PostgreSQL 18.7 initdb'
    }
    finally { if (Test-Path -LiteralPath $passwordFile) { Remove-Item -LiteralPath $passwordFile -Force -ErrorAction SilentlyContinue } }
    $configPath = Join-Path $pgDataDirectory 'postgresql.conf'
    $configText = [System.IO.File]::ReadAllText($configPath)
    if ($configText -notmatch '(?m)^# MD-Gsm managed settings$') {
        $managedConfig = @('', '# MD-Gsm managed settings', "listen_addresses = '127.0.0.1'", "port = $([int]$state.Port)", "password_encryption = 'scram-sha-256'") -join [Environment]::NewLine
        [System.IO.File]::AppendAllText($configPath, $managedConfig + [Environment]::NewLine, [System.Text.Encoding]::ASCII)
    }
    $controlData = & (Join-Path $pgInstallRoot 'bin\pg_controldata.exe') $pgDataDirectory 2>$null
    if ($LASTEXITCODE -ne 0) { throw 'pg_controldata could not read the freshly initialized PostgreSQL cluster.' }
    $idMatch = [regex]::Match((@($controlData) -join [Environment]::NewLine), '(?m)^\s*Database system identifier:\s*(\d{10,20})\s*$')
    if (-not $idMatch.Success) { throw 'The freshly initialized cluster returned no valid immutable system identifier.' }
    $state.PostgreSqlSystemIdentifier = $idMatch.Groups[1].Value
    Write-State $state
}
function Assert-InstalledPostgreSqlBinaries {
    foreach ($binary in @('postgres.exe','pg_ctl.exe','initdb.exe','psql.exe','pg_isready.exe','pg_controldata.exe')) {
        if (-not (Test-Path -LiteralPath (Join-Path $pgInstallRoot ('bin\' + $binary)) -PathType Leaf)) { throw ("The PostgreSQL binary set is incomplete; missing " + $binary + ".") }
    }
    $versionOutput = & (Join-Path $pgInstallRoot 'bin\postgres.exe') --version 2>&1
    $versionExitCode = $LASTEXITCODE
    $versionDiagnostic = (@($versionOutput) -join [Environment]::NewLine).Trim()
    if ($versionExitCode -ne 0) {
        throw ("The installed postgres.exe --version probe failed (exit {0}). Output: {1}. A missing Microsoft Visual C++ Runtime or another Windows loader dependency may be responsible." -f $versionExitCode, $versionDiagnostic)
    }
    if ($versionDiagnostic -notmatch ('^postgres \(PostgreSQL\) ' + [regex]::Escape($expectedPostgreSqlVersion) + '$')) {
        throw ("Installed PostgreSQL version/banner is not the exact approved {0}. Actual output: {1}" -f $expectedPostgreSqlVersion, $versionDiagnostic)
    }
}
function Invoke-InstallPostgreSql {
    Assert-EmbeddedPostgreSqlArchive
    if (-not (Test-Path -LiteralPath $pgInstallRoot)) {
        $stagingRoot = $pgInstallRoot + '.staging-' + [Guid]::NewGuid().ToString('N')
        try {
            Set-RestrictedDirectoryAcl $stagingRoot $false
            Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
            [System.IO.Compression.ZipFile]::ExtractToDirectory($PostgreSqlArchivePath, $stagingRoot)
            $nestedEdbRoot = Join-Path $stagingRoot 'pgsql'
            if (Test-Path -LiteralPath (Join-Path $nestedEdbRoot 'bin\postgres.exe') -PathType Leaf) {
                foreach ($child in @(Get-ChildItem -LiteralPath $nestedEdbRoot -Force)) {
                    $destination = Join-Path $stagingRoot $child.Name
                    if (Test-Path -LiteralPath $destination) { throw ("Unexpected duplicate EDB archive root entry: " + $child.Name) }
                    Move-Item -LiteralPath $child.FullName -Destination $destination -Force
                }
                Remove-Item -LiteralPath $nestedEdbRoot -Force
            }
            foreach ($binary in @('postgres.exe','pg_ctl.exe','initdb.exe','psql.exe','pg_isready.exe','pg_controldata.exe')) {
                if (-not (Test-Path -LiteralPath (Join-Path $stagingRoot ('bin\' + $binary)) -PathType Leaf)) { throw ("The embedded PostgreSQL archive is incomplete; missing " + $binary + ".") }
            }
            $versionOutput = & (Join-Path $stagingRoot 'bin\postgres.exe') --version 2>&1
            $versionExitCode = $LASTEXITCODE
            $versionDiagnostic = (@($versionOutput) -join [Environment]::NewLine).Trim()
            if ($versionExitCode -ne 0) {
                throw ("The embedded postgres.exe --version probe failed (exit {0}). Output: {1}. A missing Microsoft Visual C++ Runtime or another Windows loader dependency may be responsible." -f $versionExitCode, $versionDiagnostic)
            }
            if ($versionDiagnostic -notmatch ('^postgres \(PostgreSQL\) ' + [regex]::Escape($expectedPostgreSqlVersion) + '$')) {
                throw ("Embedded PostgreSQL version/banner is not the exact approved {0}. Actual output: {1}" -f $expectedPostgreSqlVersion, $versionDiagnostic)
            }
            Move-Item -LiteralPath $stagingRoot -Destination $pgInstallRoot
            $script:createdPostgreSqlInstallRoot = $true
        }
        catch {
            if (Test-Path -LiteralPath $stagingRoot) { Remove-Item -LiteralPath $stagingRoot -Recurse -Force -ErrorAction SilentlyContinue }
            throw
        }
    }
    Assert-InstalledPostgreSqlBinaries
    if (-not (Test-Path -LiteralPath $pgDataRoot -PathType Container)) {
        $script:createdPostgreSqlDataRoot = $true
        Set-RestrictedDirectoryAcl $pgDataRoot $false
    }
    if (-not (Test-Path -LiteralPath $pgDataDirectory -PathType Container)) { New-Item -ItemType Directory -Path $pgDataDirectory -Force | Out-Null }
    $service = Get-Service -Name $pgServiceName -ErrorAction SilentlyContinue
    if ($null -eq $service) {
        $pgCtl = Join-Path $pgInstallRoot 'bin\pg_ctl.exe'
        Invoke-PostgresNativeCommand $pgCtl @(
            'register','-N',$pgServiceName,
            '-D',('"' + $pgDataDirectory + '"'),
            '-U',('"' + $postgresServiceAccount + '"'),
            '-S','auto','-e',$pgServiceName,
            '-o',('"-p ' + [int]$state.Port + '"')
        ) 'PostgreSQL Windows service registration'
        $scExe = Join-Path $env:windir 'System32\sc.exe'
        $scOutput = & $scExe sidtype $pgServiceName unrestricted 2>&1
        if ($LASTEXITCODE -ne 0) { throw ("Could not assign a dedicated PostgreSQL service SID: " + (@($scOutput) -join ' ')) }
        $scOutput = & $scExe description $pgServiceName 'MD-Gsm managed PostgreSQL 18.7 database service; LocalService with a dedicated service SID.' 2>&1
        if ($LASTEXITCODE -ne 0) { throw ("Could not describe the managed PostgreSQL service: " + (@($scOutput) -join ' ')) }
        $scOutput = & $scExe failure $pgServiceName reset= 86400 actions= restart/5000/restart/15000/restart/60000 2>&1
        if ($LASTEXITCODE -ne 0) { throw ("Could not configure PostgreSQL service recovery actions: " + (@($scOutput) -join ' ')) }
    }
    else {
        $serviceRecord = Get-CimInstance -ClassName Win32_Service -Filter "Name='$pgServiceName'" -ErrorAction Stop
        if (-not [string]::Equals(([string]$serviceRecord.StartName).Trim(), $postgresServiceAccount, [StringComparison]::OrdinalIgnoreCase) -or
            ($serviceRecord.PathName -notmatch [regex]::Escape((Join-Path $pgInstallRoot 'bin\pg_ctl.exe'))) -or
            ($serviceRecord.PathName -notmatch [regex]::Escape($pgDataDirectory))) {
            throw 'The existing PostgreSQL service does not match the product-owned LocalService binary/data identity; refusing adoption.'
        }
    }
    Set-RestrictedDirectoryAcl $pgInstallRoot $false $true
    Set-PostgresDataRootAcl
    Ensure-PostgreSqlClusterInitialized
}


function Invoke-FreshPostgreSqlProvisioningRollback {
    if (-not $script:freshInstallAttempt) { return }
    $service = Get-Service -Name $pgServiceName -ErrorAction SilentlyContinue
    if ($null -ne $service) {
        $record = Get-CimInstance -ClassName Win32_Service -Filter ("Name='{0}'" -f $pgServiceName) -ErrorAction Stop
        $expectedPgCtl = [System.IO.Path]::GetFullPath((Join-Path $pgInstallRoot 'bin\pg_ctl.exe'))
        $expectedData = [System.IO.Path]::GetFullPath($pgDataDirectory)
        if (-not [string]::Equals(([string]$record.StartName).Trim(), $postgresServiceAccount, [StringComparison]::OrdinalIgnoreCase) -or
            [string]$record.PathName -notmatch [regex]::Escape($expectedPgCtl) -or
            [string]$record.PathName -notmatch [regex]::Escape($expectedData)) {
            throw 'Rollback found a PostgreSQL service that does not match the product binary, data path and LocalService identity; nothing was removed.'
        }
        if ($service.Status -ne 'Stopped') {
            Stop-Service -Name $pgServiceName -Force -ErrorAction Stop
            $deadline = (Get-Date).AddSeconds(40)
            do { Start-Sleep -Milliseconds 500; $service = Get-Service -Name $pgServiceName -ErrorAction SilentlyContinue }
            while ($null -ne $service -and $service.Status -ne 'Stopped' -and (Get-Date) -lt $deadline)
            if ($null -ne $service -and $service.Status -ne 'Stopped') { throw 'Rollback could not stop PostgreSQL; data was preserved.' }
        }
        $scExe = Join-Path $env:windir 'System32\sc.exe'
        $deleteOutput = & $scExe delete $pgServiceName 2>&1
        $deleteExit = $LASTEXITCODE
        $deadline = (Get-Date).AddSeconds(30)
        do { Start-Sleep -Milliseconds 500; $service = Get-Service -Name $pgServiceName -ErrorAction SilentlyContinue }
        while ($null -ne $service -and (Get-Date) -lt $deadline)
        if ($null -ne $service) { throw ("Rollback could not unregister PostgreSQL (sc.exe exit {0}): {1}. Data was preserved." -f $deleteExit, (@($deleteOutput) -join ' ')) }
    }
    $failures = [System.Collections.Generic.List[string]]::new()
    $targets = @()
    if ($script:createdProtectedConnectionFile) { $targets += $ProtectedConnectionFile }
    if ($script:createdIdentityAccessPrivacyHmacKeyFile) { $targets += $identityAccessPrivacyHmacKeyFile }
    if (Test-Path -LiteralPath $migrationSecretPath -PathType Leaf) { $targets += $migrationSecretPath }
    if ($script:createdPostgreSqlStateDirectory) { $targets += $stateDirectory }
    if ($script:createdPostgreSqlInstallRoot) { $targets += $pgInstallRoot }
    if ($script:createdPostgreSqlDataRoot) { $targets += $pgDataRoot }
    if ($script:createdProvisioningRoot) { $targets += $provisioningRoot }
    foreach ($target in $targets) {
        if (Test-Path -LiteralPath $target) {
            try { Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction Stop; Write-Output ("ROLLBACK: removed first-install artifact: " + $target) }
            catch { $failures.Add(($target + ': ' + $_.Exception.Message)) }
        }
    }
    $apiSecretsDirectory = Split-Path -Parent $ProtectedConnectionFile
    $secretsDirectory = Split-Path -Parent $apiSecretsDirectory
    if ($script:createdMigrationSecretsDirectory -and
        (Test-Path -LiteralPath $migrationSecretsDirectory -PathType Container) -and
        @(Get-ChildItem -LiteralPath $migrationSecretsDirectory -Force -ErrorAction SilentlyContinue).Count -eq 0) {
        try { Remove-Item -LiteralPath $migrationSecretsDirectory -Force -ErrorAction Stop }
        catch { $failures.Add(($migrationSecretsDirectory + ': ' + $_.Exception.Message)) }
    }
    if ($script:createdApiSecretsDirectory -and
        (Test-Path -LiteralPath $apiSecretsDirectory -PathType Container) -and
        @(Get-ChildItem -LiteralPath $apiSecretsDirectory -Force -ErrorAction SilentlyContinue).Count -eq 0) {
        try { Remove-Item -LiteralPath $apiSecretsDirectory -Force -ErrorAction Stop }
        catch { $failures.Add(($apiSecretsDirectory + ': ' + $_.Exception.Message)) }
    }
    if ($script:createdSecretsDirectory -and
        (Test-Path -LiteralPath $secretsDirectory -PathType Container) -and
        @(Get-ChildItem -LiteralPath $secretsDirectory -Force -ErrorAction SilentlyContinue).Count -eq 0) {
        try { Remove-Item -LiteralPath $secretsDirectory -Force -ErrorAction Stop }
        catch { $failures.Add(($secretsDirectory + ': ' + $_.Exception.Message)) }
    }
    if ($failures.Count -gt 0) { throw ('Fresh-install rollback was incomplete: ' + ($failures -join ' | ')) }
    Write-Output 'ROLLBACK: first-install PostgreSQL service, binaries, data, provisioning state, maintenance secret, API credential and new IdentityAccess privacy HMAC key removed; existing ready installations are preserved.'
}



try {
    $null = Get-CurrentAdminSid
    $service = Get-Service -Name $pgServiceName -ErrorAction SilentlyContinue
    # Determine resume authority before touching any existing product path or ACL.
    # An installer-created state file must never authorize taking over an
    # unrelated pre-existing account, binary directory, or data directory.
    $script:resumeProvisioning = Test-Path -LiteralPath $statePath -PathType Leaf

    if (-not $script:resumeProvisioning) {
        $unregisteredPaths = @($provisioningRoot, $pgDataRoot, $pgInstallRoot) |
            Where-Object { Test-Path -LiteralPath $_ }
        if ($null -ne $service -or $unregisteredPaths.Count -gt 0) {
            throw 'Unregistered PostgreSQL service or product provisioning path already exists without a valid state file; refusing to adopt, modify, overwrite or reinitialize it.'
        }
        if (Test-Path -LiteralPath $ProtectedConnectionFile -PathType Leaf) {
            throw 'A protected API database credential exists without the matching PostgreSQL state file; refusing to adopt or delete it.'
        }
        if (Test-Path -LiteralPath $identityAccessPrivacyHmacKeyFile -PathType Leaf) {
            throw 'A protected IdentityAccess privacy HMAC key exists without the matching PostgreSQL state file; refusing to adopt or delete it.'
        }
        if ((Test-Path -LiteralPath $auditIngestionConnectionFile -PathType Leaf) -or
            (Test-Path -LiteralPath $auditWorkerConnectionFile -PathType Leaf)) {
            throw 'Protected AuditSecurity connection files exist without the matching PostgreSQL state file; refusing to adopt or delete them.'
        }
        Assert-ProvisioningSqlBundle
        $apiSecretsDirectory = Split-Path -Parent $ProtectedConnectionFile
        $secretsDirectory = Split-Path -Parent $apiSecretsDirectory
        $script:createdApiSecretsDirectory = -not (Test-Path -LiteralPath $apiSecretsDirectory -PathType Container)
        $script:createdSecretsDirectory = -not (Test-Path -LiteralPath $secretsDirectory -PathType Container)
        $script:createdMigrationSecretsDirectory = -not (Test-Path -LiteralPath $migrationSecretsDirectory -PathType Container)
        $script:freshInstallAttempt = $true
    }

    # Do not change any product-path ACL or create data paths until an
    # existing state file and its protected maintenance secret are validated.
    if ($script:resumeProvisioning) {
        $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        # Older/partially completed installations may have a state file created
        # before PostgreSqlSystemIdentifier was added to the provisioning schema.
        # Add the optional field before EnsurePostgreSqlClusterInitialized writes it.
        if ($state -is [System.Collections.IDictionary]) {
            if (-not $state.Contains('PostgreSqlSystemIdentifier')) {
                $state['PostgreSqlSystemIdentifier'] = $null
            }
        }
        elseif ($null -eq $state.PSObject.Properties['PostgreSqlSystemIdentifier']) {
            $state | Add-Member -MemberType NoteProperty -Name PostgreSqlSystemIdentifier -Value $null
        }
        if ($state -is [System.Collections.IDictionary]) {
            if (-not $state.Contains('RuntimeIdentityVerifiedAtUtc')) {
                $state['RuntimeIdentityVerifiedAtUtc'] = $null
            }
        }
        elseif ($null -eq $state.PSObject.Properties['RuntimeIdentityVerifiedAtUtc']) {
            $state | Add-Member -MemberType NoteProperty -Name RuntimeIdentityVerifiedAtUtc -Value $null
        }
        if ($state.SchemaVersion -ne 1 -or $state.ServiceName -ne $pgServiceName -or
            $state.InstallRoot -ne $pgInstallRoot -or $state.DataDirectory -ne $pgDataDirectory -or
            $state.DatabaseName -ne $databaseName -or $state.RuntimeLogin -ne $runtimeLogin -or
            [int]$state.PostgreSqlMajor -ne 18 -or [int]$state.Port -lt 5432 -or [int]$state.Port -gt 5500) {
            throw 'The existing PostgreSQL installation state is invalid or does not match this product.'
        }
        try {
            $null = [System.Security.Principal.SecurityIdentifier]::new([string]$state.ProvisioningAdminSid)
        }
        catch {
            throw 'The existing PostgreSQL installation state has no valid recorded provisioning administrator SID; refusing to infer or replace the secret-file owner.'
        }
        if ([string]::IsNullOrWhiteSpace([string]$state.ProvisioningAdminSid)) {
            throw 'The existing PostgreSQL installation state has no recorded provisioning administrator SID.'
        }
        if ($null -eq $service) {
            if (Test-Path -LiteralPath $pgDataDirectory -PathType Container) {
                $dataFiles = @(Get-ChildItem -LiteralPath $pgDataDirectory -Force -ErrorAction Stop)
                if ($dataFiles.Count -gt 0 -or $state.Status -eq 'ready') {
                    throw 'The managed PostgreSQL service is missing while product data files exist. Setup preserves the cluster and will not adopt or reinitialize it.'
                }
            }
            if ($state.Status -eq 'ready') {
                throw 'The PostgreSQL service is missing from a completed installation; Repair will not recreate it automatically.'
            }
        }
        elseif (-not (Test-Path -LiteralPath $pgDataDirectory -PathType Container)) {
            throw 'The managed PostgreSQL data directory is missing; refusing to create a new empty cluster during Repair.'
        }
        $script:clusterSecrets = (Unprotect-Text $adminSecretPath) | ConvertFrom-Json
        if ([string]::IsNullOrWhiteSpace($script:clusterSecrets.SuperuserPassword)) { throw 'The protected PostgreSQL maintenance secret bundle is invalid.' }
        if ([string]$state.Status -eq 'provisioning') {
            $script:freshInstallAttempt = $true
            # State proves this PostgreSQL child directory is the interrupted
            # product provisioning area. Do not claim ownership of the shared
            # Provisioning root when resuming an existing interrupted attempt.
            $script:createdPostgreSqlStateDirectory = $true
            $script:createdPostgreSqlInstallRoot = (Test-Path -LiteralPath $pgInstallRoot)
            $script:createdPostgreSqlDataRoot = (Test-Path -LiteralPath $pgDataRoot)
            $script:createdProtectedConnectionFile = (Test-Path -LiteralPath $ProtectedConnectionFile -PathType Leaf)
            $script:createdIdentityAccessPrivacyHmacKeyFile = (Test-Path -LiteralPath $identityAccessPrivacyHmacKeyFile -PathType Leaf)
            $script:createdMigrationSecretsDirectory = -not (Test-Path -LiteralPath $migrationSecretsDirectory -PathType Container)
        }
        Assert-ProvisioningSqlBundle
        if ($null -eq $state.ProvisionerVersion -and $null -eq $service -and
            -not (Test-Path -LiteralPath $pgDataDirectory -PathType Container)) {
            $state | Add-Member -MemberType NoteProperty -Name ProvisionerVersion -Value 2 -Force
            $state | Add-Member -MemberType NoteProperty -Name ServiceStartName -Value $postgresServiceAccount -Force
            $state | Add-Member -MemberType NoteProperty -Name PostgreSqlFullVersion -Value $expectedPostgreSqlVersion -Force
            $state | Add-Member -MemberType NoteProperty -Name PostgreSqlArchiveSha256 -Value $expectedArchiveSha256 -Force
            Write-State $state
        }
    }
    else {
        if ($null -ne $service -or (Test-Path -LiteralPath $pgDataDirectory)) {
            throw 'An unregistered PostgreSQL service or data directory already exists. Setup will not adopt, overwrite, or reinitialize it.'
        }
        Assert-EmbeddedPostgreSqlArchive
        $state = [ordered]@{
            SchemaVersion = 1
            ProvisionerVersion = 2
            Status = 'provisioning'
            ServiceName = $pgServiceName
            ServiceStartName = $postgresServiceAccount
            InstallRoot = $pgInstallRoot
            DataDirectory = $pgDataDirectory
            Port = Get-FreeLocalPort
            DatabaseName = $databaseName
            RuntimeLogin = $runtimeLogin
            PostgreSqlMajor = 18
            PostgreSqlFullVersion = $expectedPostgreSqlVersion
            PostgreSqlArchiveSha256 = $expectedArchiveSha256
            PostgreSqlSystemIdentifier = $null
            InstallationId = New-InstallationIdV7
            RuntimeIdentityVerifiedAtUtc = $null
            ProvisioningAdminSid = [string](Get-CurrentAdminSid)
            CreatedAtUtc = [DateTime]::UtcNow.ToString('o')
        }
        $script:clusterSecrets = [ordered]@{ SuperuserPassword = New-RandomPassword }
        $script:createdProvisioningRoot = $true
        Protect-Text ($script:clusterSecrets | ConvertTo-Json -Compress) $adminSecretPath $false
        Write-State $state
    }

    $installationId = Ensure-InstallationId $state
    # O-46 creates or verifies setup-state.json later, under LocalSystem, after
    # the MDGsmApi service SID exists. PostgreSQL provisioning never creates,
    # replaces, or ACL-rewrites that owner-bootstrap lifecycle file.

    # For Repair/resume these operations are deliberately after state identity
    # and DPAPI secret validation. First install has already passed the
    # no-state/no-existing-path preflight above.
    Set-RestrictedDirectoryAcl $provisioningRoot $false
    Set-RestrictedDirectoryAcl $stateDirectory $false

    if ($null -eq $service) {
        Invoke-InstallPostgreSql
        $service = Get-Service -Name $pgServiceName -ErrorAction Stop
    }
    else {
        Assert-InstalledPostgreSqlBinaries
        $serviceRecord = Get-CimInstance -ClassName Win32_Service -Filter "Name='$pgServiceName'" -ErrorAction Stop
        if (-not [string]::Equals(([string]$serviceRecord.StartName).Trim(), $postgresServiceAccount, [StringComparison]::OrdinalIgnoreCase) -or
            ($serviceRecord.PathName -notmatch [regex]::Escape((Join-Path $pgInstallRoot 'bin\pg_ctl.exe'))) -or
            ($serviceRecord.PathName -notmatch [regex]::Escape($pgDataDirectory))) {
            throw 'The existing PostgreSQL service is not bound to the exact product binaries/data directory and LocalService identity.'
        }
        Set-RestrictedDirectoryAcl $pgInstallRoot $false $true
        Set-PostgresDataRootAcl
        Ensure-PostgreSqlClusterInitialized
    }
    if ($service.Status -ne 'Running') { Start-Service -Name $pgServiceName }
    Wait-PostgresReady

    if (-not (Test-Path -LiteralPath $psqlPath -PathType Leaf)) {
        throw 'The PostgreSQL 18 psql client is missing from the managed installation.'
    }
    Test-ManagedCluster $script:clusterSecrets.SuperuserPassword

    $dbExists = Get-DatabaseExists $script:clusterSecrets.SuperuserPassword
    if (-not $dbExists) {
        if ($state.Status -eq 'ready') {
            throw 'The product database is missing from a completed installation; Repair will not recreate it silently.'
        }
        $createDatabaseSql = Get-ProvisioningSql '0000-create-database.sql'
        Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword $createDatabaseSql | Out-Null
    }

    $connectionString = $null
    $apiPassword = $null
    if (Test-Path -LiteralPath $ProtectedConnectionFile -PathType Leaf) {
        $connectionString = Unprotect-Text $ProtectedConnectionFile
        $apiPassword = Test-ApiConnectionString $connectionString
    }
    else {
        if (Get-RoleExists $runtimeLogin $script:clusterSecrets.SuperuserPassword) {
            throw 'The API LOGIN exists but its protected connection credential is missing; Setup will not rotate or reset it.'
        }
        $apiPassword = New-RandomPassword
        $connectionString = "Host=127.0.0.1;Port=$($state.Port);Database=mdgsm;Username=mdgsm_api_runtime;Password=$apiPassword;Timeout=15;Command Timeout=30;Pooling=true"
        # The fresh-install preflight proved this file did not exist. Mark it
        # owned before CreateNew/ACL so rollback also removes a partial write.
        $script:createdProtectedConnectionFile = $true
        Protect-Text $connectionString $ProtectedConnectionFile $true
    }

    if (Test-Path -LiteralPath $identityAccessPrivacyHmacKeyFile -PathType Leaf) {
        # Existing HMAC identities are immutable. Verify DPAPI, exact 256-bit
        # material, original Setup owner, and service-read-only ACL on every
        # Repair/resume; never silently replace a lost or malformed key.
        Assert-IdentityAccessPrivacyHmacKeyFile $identityAccessPrivacyHmacKeyFile ([string]$state.ProvisioningAdminSid)
        Write-Host 'PASS: existing IdentityAccess privacy HMAC key decrypted and its exact service-read-only ACL verified; no rotation performed.'
    }
    else {
        New-IdentityAccessPrivacyHmacKeyFile $identityAccessPrivacyHmacKeyFile ([string]$state.ProvisioningAdminSid)
        Write-Host 'PASS: independent 256-bit IdentityAccess privacy HMAC key was created once, DPAPI-protected and ACL-restricted for MDGsmApi.'
    }

    $runtimeExists = Get-RoleExists $runtimeLogin $script:clusterSecrets.SuperuserPassword
    if (-not $runtimeExists) {
        if ($state.Status -eq 'ready') {
            throw 'The API LOGIN is missing from a completed installation; Repair will not silently recreate it.'
        }
        if (-not (Get-RoleExists $runtimeGroup $script:clusterSecrets.SuperuserPassword)) {
            $createRuntimeGroupSql = Get-ProvisioningSql '0001-create-runtime-group.sql'
            Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword $createRuntimeGroupSql | Out-Null
        }
        $createApiLoginSql = Get-ProvisioningSql '0002-create-api-login.sql' @{
            '__MDGSM_API_PASSWORD_SQL_LITERAL__' = (ConvertTo-SqlLiteral $apiPassword)
        }
        Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword $createApiLoginSql | Out-Null
    }
    else {
        $roleAttributes = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "SELECT (rolcanlogin AND NOT rolsuper AND NOT rolcreatedb AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls AND rolinherit)::text FROM pg_roles WHERE rolname = 'mdgsm_api_runtime';"
        if ($roleAttributes -ne 'true') { throw 'The existing API LOGIN has unexpected PostgreSQL role attributes.' }
        if (-not (Get-RoleExists $runtimeGroup $script:clusterSecrets.SuperuserPassword)) {
            throw 'The existing API LOGIN has no approved mdgsm_runtime group role; Repair will not broaden or recreate role policy.'
        }
    }

    $groupAttributes = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "SELECT (NOT rolcanlogin AND NOT rolsuper AND NOT rolcreatedb AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls AND NOT rolinherit)::text FROM pg_roles WHERE rolname = 'mdgsm_runtime';"
    if ($groupAttributes -ne 'true') { throw 'The mdgsm_runtime group role has unexpected PostgreSQL role attributes.' }

    # The normal API role edge remains unchanged. O-46 optionally adds exactly one
    # non-inheriting SET-only membership after the separately authorized local DBA
    # operation. The installer never creates that edge or any O-46 principal/schema.
    $membershipQuery = @"
SELECT CASE
    WHEN count(*) = 0 THEN 'missing'
    WHEN count(*) = 1
         AND count(*) FILTER (WHERE parent.rolname='mdgsm_runtime'
                              AND m.inherit_option AND NOT m.set_option AND NOT m.admin_option) = 1
        THEN 'base-only'
    WHEN count(*) = 2
         AND count(*) FILTER (WHERE parent.rolname='mdgsm_runtime'
                              AND m.inherit_option AND NOT m.set_option AND NOT m.admin_option) = 1
         AND count(*) FILTER (WHERE parent.rolname='mdgsm_bootstrap_executor'
                              AND NOT m.inherit_option AND m.set_option AND NOT m.admin_option) = 1
        THEN 'base-plus-o46'
    ELSE 'invalid'
END
FROM pg_catalog.pg_auth_members m
JOIN pg_catalog.pg_roles parent ON parent.oid=m.roleid
JOIN pg_catalog.pg_roles member ON member.oid=m.member
WHERE member.rolname='mdgsm_api_runtime';
"@
    $membership = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword $membershipQuery
    if ($membership -eq 'missing') {
        Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "GRANT mdgsm_runtime TO mdgsm_api_runtime WITH INHERIT TRUE, SET FALSE, ADMIN FALSE;" | Out-Null
        $membership = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword $membershipQuery
    }
    if ($membership -notin @('base-only', 'base-plus-o46')) {
        throw 'The API LOGIN role-membership graph is not one of the two explicitly accepted states; Repair will not add, remove, or repair any unexpected role edge.'
    }

    $runtimeGroupMembershipCount = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "SELECT count(*)::text FROM pg_catalog.pg_auth_members m JOIN pg_catalog.pg_roles member ON member.oid=m.member WHERE member.rolname='mdgsm_runtime';"
    if ($runtimeGroupMembershipCount -ne '0') {
        throw 'The mdgsm_runtime group role has unexpected parent-role memberships; runtime transitive capabilities are not accepted.'
    }

    $apiLoginInboundMembershipCount = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "SELECT count(*)::text FROM pg_catalog.pg_auth_members m JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid WHERE granted.rolname='mdgsm_api_runtime';"
    if ($apiLoginInboundMembershipCount -ne '0') {
        throw 'Another PostgreSQL role has been granted mdgsm_api_runtime; API LOGIN privileges must not be inherited or SET by other roles.'
    }

    $runtimeGroupUnexpectedMemberCount = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "SELECT count(*)::text FROM pg_catalog.pg_auth_members m JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid JOIN pg_catalog.pg_roles member ON member.oid=m.member WHERE granted.rolname='mdgsm_runtime' AND member.rolname <> 'mdgsm_api_runtime';"
    if ($runtimeGroupUnexpectedMemberCount -ne '0') {
        throw 'The mdgsm_runtime group role has unexpected member roles; mdgsm_api_runtime must be its only member.'
    }

    $o46ExecutorExists = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "SELECT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')::text;"
    $o46FunctionOwnerExists = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "SELECT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner')::text;"
    $o46SchemaExists = Invoke-Psql 'mdgsm' 'postgres' $script:clusterSecrets.SuperuserPassword "SELECT EXISTS (SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap')::text;"
    $o46FunctionOwnerMemberCount = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "SELECT count(*)::text FROM pg_catalog.pg_auth_members m JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid WHERE granted.rolname='mdgsm_identity_bootstrap_fn_owner';"
    if ($o46FunctionOwnerMemberCount -ne '0') {
        throw 'The O-46 function-owner role has an unexpected member; central provisioning and Repair are blocked.'
    }

    if ($o46ExecutorExists -eq 'false' -and $o46FunctionOwnerExists -eq 'false' -and
        $o46SchemaExists -eq 'false') {
        if ($membership -ne 'base-only') {
            throw 'An O-46 membership exists without its approved O-46 roles and schema; partial state is blocked.'
        }
    }
    elseif ($o46ExecutorExists -eq 'true' -and $o46FunctionOwnerExists -eq 'true' -and
        $o46SchemaExists -eq 'true') {
        if ($membership -ne 'base-plus-o46') {
            throw 'O-46 roles/schema exist without the exact SET-only API membership; partial state is blocked.'
        }

        $o46ExecutorAttributes = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "SELECT (NOT rolcanlogin AND NOT rolsuper AND NOT rolcreatedb AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls AND NOT rolinherit)::text FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor';"
        $o46FunctionOwnerAttributes = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "SELECT (NOT rolcanlogin AND NOT rolsuper AND NOT rolcreatedb AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls AND NOT rolinherit)::text FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner';"
        if ($o46ExecutorAttributes -ne 'true' -or $o46FunctionOwnerAttributes -ne 'true') {
            throw 'O-46 NOLOGIN role attributes have drifted; installer Repair will not modify them.'
        }

        $o46SchemaContract = Invoke-Psql 'mdgsm' 'postgres' $script:clusterSecrets.SuperuserPassword @"
SELECT (
    pg_catalog.pg_get_userbyid(n.nspowner)='mdgsm_identity_bootstrap_fn_owner'
    AND pg_catalog.has_schema_privilege('mdgsm_bootstrap_executor', n.oid, 'USAGE')
    AND NOT pg_catalog.has_schema_privilege('mdgsm_bootstrap_executor', n.oid, 'CREATE')
    AND NOT pg_catalog.has_schema_privilege('mdgsm_api_runtime', n.oid, 'USAGE')
    AND NOT pg_catalog.has_schema_privilege('mdgsm_runtime', n.oid, 'USAGE')
    AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r
        WHERE r.rolname='migration_runner'
          AND pg_catalog.has_schema_privilege(r.oid, n.oid, 'USAGE')
    )
    AND NOT EXISTS (
        SELECT 1
        FROM pg_catalog.aclexplode(
            COALESCE(n.nspacl, pg_catalog.acldefault('n', n.nspowner))
        ) a
        WHERE a.grantee=0
           OR (a.grantee <> n.nspowner
               AND a.grantee <> (SELECT oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor'))
           OR (a.grantee=(SELECT oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
               AND (a.privilege_type <> 'USAGE' OR a.is_grantable))
           OR (a.grantee=n.nspowner
               AND (a.privilege_type NOT IN ('USAGE','CREATE') OR a.is_grantable))
    )
)::text
FROM pg_catalog.pg_namespace n
WHERE n.nspname='identity_bootstrap';
"@
        if ($o46SchemaContract -ne 'true') {
            throw 'The identity_bootstrap schema owner/ACL does not match the O-46 v0.6 boundary; installer Repair will not widen or repair it.'
        }

        $o46RoutineContract = Invoke-Psql 'mdgsm' 'postgres' $script:clusterSecrets.SuperuserPassword @"
SELECT CASE
    WHEN count(*)=0 THEN 'none'
    WHEN count(*)=2
         AND count(*) FILTER (
             WHERE p.proname='issue_initial_owner_challenge_v1'
               AND pg_catalog.oidvectortypes(p.proargtypes)='uuid, uuid, uuid, uuid, text, text, bytea, bytea'
         )=1
         AND count(*) FILTER (
             WHERE p.proname='claim_initial_product_owner_v1'
               AND pg_catalog.oidvectortypes(p.proargtypes)='uuid, uuid, uuid, text, text, bytea, uuid, text, text, text, text, bytea'
         )=1
         AND bool_and(pg_catalog.pg_get_userbyid(p.proowner)='mdgsm_identity_bootstrap_fn_owner')
         AND bool_and(p.provolatile='v' AND p.prosecdef)
         AND bool_and('search_path=pg_catalog, pg_temp'=ANY(COALESCE(p.proconfig, ARRAY[]::text[])))
         AND bool_and(NOT pg_catalog.has_function_privilege('mdgsm_api_runtime', p.oid, 'EXECUTE'))
         AND bool_and(pg_catalog.has_function_privilege('mdgsm_bootstrap_executor', p.oid, 'EXECUTE'))
         AND NOT EXISTS (
             SELECT 1
             FROM pg_catalog.pg_proc x
             JOIN pg_catalog.pg_namespace xn ON xn.oid=x.pronamespace
             CROSS JOIN LATERAL pg_catalog.aclexplode(
                 COALESCE(x.proacl, pg_catalog.acldefault('f', x.proowner))
             ) a
             WHERE xn.nspname='identity_bootstrap'
               AND a.grantee=0 AND a.privilege_type='EXECUTE'
         )
    THEN 'exact'
    ELSE 'invalid'
END
FROM pg_catalog.pg_proc p
JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
WHERE n.nspname='identity_bootstrap';
"@
        if ($o46RoutineContract -notin @('none', 'exact')) {
            throw 'The identity_bootstrap function set or its SECURITY DEFINER/EXECUTE contract is invalid; Repair will not alter routine ownership or ACLs.'
        }
    }
    else {
        throw 'O-46 roles/schema are only partially provisioned; installer Repair is fail-closed and will not complete or repair the DBA operation.'
    }

    if (-not $SkipApplicationMigrations) {
        New-AuditSecurityDeliveryIdentities ([string]$state.ProvisioningAdminSid)
        $migrationArguments = @{
            Port = [int]$state.Port
            ClusterAdminSecretPath = $adminSecretPath
            OperationsSqlDirectory = $OperationsSqlDirectory
            DatabaseMigratorPath = $DatabaseMigratorPath
            MigrationSecretPath = $migrationSecretPath
        }
        if ($script:freshInstallAttempt) { $migrationArguments['IsFreshInstall'] = $true }
        $migrationStageOutput = @(& $ApplicationMigrationScriptPath @migrationArguments)
        foreach ($migrationLine in $migrationStageOutput) { Write-Host ('Application migration stage: ' + [string]$migrationLine) }
        $migrationVerifiedAtUtc = [DateTime]::UtcNow.ToString('o')
        if ($state -is [System.Collections.IDictionary]) {
            $state['ApplicationMigrationCount'] = 24
            $state['ApplicationMigrationMaxVersion'] = 32
            $state['ApplicationMigrationsVerifiedAtUtc'] = $migrationVerifiedAtUtc
        } else {
            $state | Add-Member -MemberType NoteProperty -Name ApplicationMigrationCount -Value 21 -Force
            $state | Add-Member -MemberType NoteProperty -Name ApplicationMigrationMaxVersion -Value 31 -Force
            $state | Add-Member -MemberType NoteProperty -Name ApplicationMigrationsVerifiedAtUtc -Value $migrationVerifiedAtUtc -Force
        }
    } else {
        Write-Host 'Application migrations intentionally skipped for the isolated PostgreSQL maintenance-host proof.'
    }

    $grantConnectSql = Get-ProvisioningSql '0003-grant-connect.sql'
    Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword $grantConnectSql | Out-Null

    $apiIdentity = Invoke-Psql 'mdgsm' 'mdgsm_api_runtime' $apiPassword "SELECT session_user || '|' || current_user || '|' || current_database() || '|' || (current_setting('server_version_num')::integer / 10000)::text || '|' || host(inet_server_addr());"
    $expectedApiIdentity = 'mdgsm_api_runtime|mdgsm_api_runtime|mdgsm|18|127.0.0.1'
    if ($apiIdentity -cne $expectedApiIdentity) {
        throw ("The generated API LOGIN identity proof did not match. Actual safe identity tuple: [{0}]. Expected: [{1}]." -f $apiIdentity, $expectedApiIdentity)
    }

    $state.Status = 'ready'
    $state.RuntimeIdentityVerifiedAtUtc = [DateTime]::UtcNow.ToString('o')
    Write-State $state
    Write-Host 'PASS: managed PostgreSQL 18.7 verified; mdgsm database and least-privilege API LOGIN provisioned; database, IdentityAccess privacy HMAC and AuditSecurity delivery connection secrets DPAPI-protected and ACL-restricted.'
    $script:freshInstallAttempt = $false
    if (-not $SkipApplicationMigrations) {
        Write-Host 'Application migrations 0001-0032 and restricted IdentityAccess/Organization/Accounting/AuditSecurity delivery ACLs are applied and verified.'
    }
}
catch {
    $failure = $_
    $rollbackMessage = $null
    if ($script:freshInstallAttempt) {
        try { Invoke-FreshPostgreSqlProvisioningRollback | ForEach-Object { Write-Output ([string]$_) } }
        catch { $rollbackMessage = [string]$_.Exception.Message; Write-Output ('PROVISIONING ROLLBACK WARNING: ' + $rollbackMessage) }
    }
    $safeMessage = [string]$failure.Exception.Message
    if (-not [string]::IsNullOrWhiteSpace($rollbackMessage)) { $safeMessage += ' Rollback warning: ' + $rollbackMessage }
    $secretValues = @()
    if ($null -ne $script:clusterSecrets) { $secretValues += [string]$script:clusterSecrets.SuperuserPassword }
    if (-not [string]::IsNullOrWhiteSpace([string]$apiPassword)) {
        $secretValues += [string]$apiPassword
    }
    if (-not [string]::IsNullOrWhiteSpace([string]$encoded)) {
        $secretValues += [string]$encoded
    }
    foreach ($secretValue in $secretValues) {
        if (-not [string]::IsNullOrWhiteSpace($secretValue)) {
            $safeMessage = $safeMessage.Replace($secretValue, '[REDACTED]')
        }
    }
    $safeMessage = $safeMessage -replace '(?i)(password|pwd)\s*=\s*[^;,\s]+', '$1=[REDACTED]'
    $safeMessage = $safeMessage -replace '(?i)PGPASSWORD\s*=\s*[^;,\s]+', 'PGPASSWORD=[REDACTED]'
    Write-Output ('PROVISIONING FAILURE: {0}: {1}' -f $failure.Exception.GetType().Name, $safeMessage)
    throw [System.InvalidOperationException]::new("Central PostgreSQL provisioning failed: $safeMessage")
}
finally {
    $script:clusterSecrets = $null
    $apiPassword = $null
    $connectionString = $null
    $encoded = $null
    if ($null -ne $env:PGPASSWORD) { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue }
}

    if ($connectionString -notmatch $pattern -or [int]$Matches[1] -ne [int]$state.Port) {
        throw 'The protected AuditSecurity connection file does not match the fixed local PostgreSQL 18 identity contract.'
    }

    $acl = Get-PathAccessControl -Path $Path
    if (-not $acl.AreAccessRulesProtected) {
        throw 'The protected AuditSecurity connection file inherits access; refusing to use it.'
    }
    try {
        $ownerSid = ([System.Security.Principal.NTAccount]::new([string]$acl.Owner)).Translate(
            [System.Security.Principal.SecurityIdentifier]).Value
        $adminSid = [System.Security.Principal.SecurityIdentifier]::new(
            $ExpectedProvisioningAdminSid).Value
    } catch {
        throw 'The protected AuditSecurity connection file has no valid recorded owner identity.'
    }
    $systemSid = 'S-1-5-18'
    $serviceSid = (Get-AccountSid $apiServiceSid).Value
    if ($ownerSid -cne $adminSid) {
        throw 'The protected AuditSecurity connection file owner differs from the original Setup administrator.'
    }
    $rules = @($acl.Access)
    if ($rules.Count -ne 3) {
        throw 'The protected AuditSecurity connection file ACL must contain exactly three explicit entries.'
    }
    $fullControl = [int][System.Security.AccessControl.FileSystemRights]::FullControl
    $serviceRead = [int]([System.Security.AccessControl.FileSystemRights]::Read -bor
        [System.Security.AccessControl.FileSystemRights]::Synchronize)
    $seen = @{}
    foreach ($rule in $rules) {
        $sid = $rule.IdentityReference.Translate(
            [System.Security.Principal.SecurityIdentifier]).Value
        if ($sid -notin @($adminSid, $systemSid, $serviceSid) -or
            $rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow -or
            $rule.IsInherited -or
            $rule.InheritanceFlags -ne [System.Security.AccessControl.InheritanceFlags]::None -or
            $rule.PropagationFlags -ne [System.Security.AccessControl.PropagationFlags]::None -or
            $seen.ContainsKey($sid)) {
            throw 'The protected AuditSecurity connection file ACL contains an unexpected, inherited, deny or duplicate entry.'
        }
        $expectedRights = if ($sid -eq $serviceSid) { $serviceRead } else { $fullControl }
        if ([int]$rule.FileSystemRights -ne $expectedRights) {
            throw 'The protected AuditSecurity connection file ACL grants an unexpected permission.'
        }
        $seen[$sid] = $true
    }
    foreach ($sid in @($adminSid, $systemSid, $serviceSid)) {
        if (-not $seen.ContainsKey($sid)) {
            throw 'The protected AuditSecurity connection file ACL is missing an authorized principal.'
        }
    }
    return $Matches[2]
}

function New-AuditSecurityDeliveryIdentities([string] $ExpectedProvisioningAdminSid) {
    $roleCount = [int](Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword @"
SELECT count(*)::text
FROM pg_catalog.pg_roles
WHERE rolname IN (
    'audit_ingestion',
    'mdgsm_audit_ingestion_writer',
    'audit_delivery_worker',
    'mdgsm_audit_delivery_worker'
);
"@)
    $ingestionFileExists = Test-Path -LiteralPath $auditIngestionConnectionFile -PathType Leaf
    $workerFileExists = Test-Path -LiteralPath $auditWorkerConnectionFile -PathType Leaf
    $fileCount = [int]([int]$ingestionFileExists + [int]$workerFileExists)

    if ($roleCount -notin @(0, 4) -or $fileCount -notin @(0, 2)) {
        throw 'AuditSecurity service identity provisioning is partial; Repair will not adopt, rotate or broaden a partial role/file set.'
    }
    if ($roleCount -eq 4 -and $fileCount -ne 2) {
        throw 'AuditSecurity PostgreSQL roles exist but protected connection files are missing; refusing credential reset or recreation.'
    }
    if ($roleCount -eq 0 -and $fileCount -eq 0) {
        throw 'AuditSecurity service identities are missing on a completed installation; Repair will not silently create new identities.'
    }

    if ($fileCount -eq 0) {
        $ingestionPassword = New-AuditSecurityPassword
        $workerPassword = New-AuditSecurityPassword
        $ingestionConnectionString = 'Host=127.0.0.1;Port=' + [string]$state.Port +
            ';Database=mdgsm;Username=audit_ingestion;Password=' + $ingestionPassword +
            ';Timeout=15;Command Timeout=120;Pooling=true;Maximum Pool Size=20'
        $workerConnectionString = 'Host=127.0.0.1;Port=' + [string]$state.Port +
            ';Database=mdgsm;Username=audit_delivery_worker;Password=' + $workerPassword +
            ';Timeout=15;Command Timeout=120;Pooling=true;Maximum Pool Size=20'
        $createdIngestionFile = $false
        try {
            Protect-Text $ingestionConnectionString $auditIngestionConnectionFile $true
            $createdIngestionFile = $true
            Protect-Text $workerConnectionString $auditWorkerConnectionFile $true
        } catch {
            if ($createdIngestionFile -and (Test-Path -LiteralPath $auditIngestionConnectionFile)) {
                Remove-Item -LiteralPath $auditIngestionConnectionFile -Force -ErrorAction SilentlyContinue
            }
            if (Test-Path -LiteralPath $auditWorkerConnectionFile) {
                Remove-Item -LiteralPath $auditWorkerConnectionFile -Force -ErrorAction SilentlyContinue
            }
            throw
        }
    }

    $ingestionPassword = Assert-AuditSecurityProtectedConnectionFile $auditIngestionConnectionFile $ExpectedProvisioningAdminSid 'audit_ingestion'
    $workerPassword = Assert-AuditSecurityProtectedConnectionFile $auditWorkerConnectionFile $ExpectedProvisioningAdminSid 'audit_delivery_worker'

    if ($roleCount -eq 0) {
        $env:MDGSM_AUDIT_INGESTION_PASSWORD = $ingestionPassword
        $env:MDGSM_AUDIT_WORKER_PASSWORD = $workerPassword
        try {
            $provisioningSql = Get-ProvisioningSql '0003-auditsecurity-delivery-identities.sql'
            Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword $provisioningSql | Out-Null
        } finally {
            Remove-Item Env:MDGSM_AUDIT_INGESTION_PASSWORD -ErrorAction SilentlyContinue
            Remove-Item Env:MDGSM_AUDIT_WORKER_PASSWORD -ErrorAction SilentlyContinue
        }
    }

    $roleContract = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword @'
SELECT (
    (SELECT rolcanlogin AND NOT rolsuper AND NOT rolcreatedb AND NOT rolcreaterole
            AND NOT rolreplication AND NOT rolbypassrls AND NOT rolinherit
     FROM pg_catalog.pg_roles WHERE rolname='audit_ingestion')
    AND
    (SELECT rolcanlogin AND NOT rolsuper AND NOT rolcreatedb AND NOT rolcreaterole
            AND NOT rolreplication AND NOT rolbypassrls AND NOT rolinherit
     FROM pg_catalog.pg_roles WHERE rolname='audit_delivery_worker')
    AND
    (SELECT NOT rolcanlogin AND NOT rolsuper AND NOT rolcreatedb AND NOT rolcreaterole
            AND NOT rolreplication AND NOT rolbypassrls AND NOT rolinherit
     FROM pg_catalog.pg_roles WHERE rolname='mdgsm_audit_ingestion_writer')
    AND
    (SELECT NOT rolcanlogin AND NOT rolsuper AND NOT rolcreatedb AND NOT rolcreaterole
            AND NOT rolreplication AND NOT rolbypassrls AND NOT rolinherit
     FROM pg_catalog.pg_roles WHERE rolname='mdgsm_audit_delivery_worker')
    AND
    (SELECT count(*)=1 FROM pg_catalog.pg_auth_members m
     JOIN pg_catalog.pg_roles member ON member.oid=m.member
     JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
     WHERE member.rolname='audit_ingestion' AND granted.rolname='mdgsm_audit_ingestion_writer'
       AND NOT m.inherit_option AND m.set_option AND NOT m.admin_option)
    AND
    (SELECT count(*)=1 FROM pg_catalog.pg_auth_members m
     JOIN pg_catalog.pg_roles member ON member.oid=m.member
     JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
     WHERE member.rolname='audit_delivery_worker' AND granted.rolname='mdgsm_audit_delivery_worker'
       AND NOT m.inherit_option AND m.set_option AND NOT m.admin_option)
)::text;
'@
    if ($roleContract -ne 'true') {
        throw 'AuditSecurity LOGIN attributes or exact SET-only membership contract failed; refusing to activate Migration 0032.'
    }

    $ingestionIdentity = Invoke-Psql 'mdgsm' 'audit_ingestion' $ingestionPassword "SELECT session_user || '|' || current_user || '|' || current_database();"
    if ($ingestionIdentity -cne 'audit_ingestion|audit_ingestion|mdgsm') {
        throw 'AuditSecurity ingestion LOGIN could not prove its exact live PostgreSQL identity.'
    }
    $ingestionSetRole = Invoke-Psql 'mdgsm' 'audit_ingestion' $ingestionPassword "SET ROLE mdgsm_audit_ingestion_writer; SELECT session_user || '|' || current_user; RESET ROLE;"
    if ($ingestionSetRole -cne 'audit_ingestion|mdgsm_audit_ingestion_writer') {
        throw 'AuditSecurity ingestion LOGIN could not enter its exact NOLOGIN capability role.'
    }

    $workerIdentity = Invoke-Psql 'mdgsm' 'audit_delivery_worker' $workerPassword "SELECT session_user || '|' || current_user || '|' || current_database();"
    if ($workerIdentity -cne 'audit_delivery_worker|audit_delivery_worker|mdgsm') {
        throw 'AuditSecurity worker LOGIN could not prove its exact live PostgreSQL identity.'
    }
    $workerSetRole = Invoke-Psql 'mdgsm' 'audit_delivery_worker' $workerPassword "SET ROLE mdgsm_audit_delivery_worker; SELECT session_user || '|' || current_user; RESET ROLE;"
    if ($workerSetRole -cne 'audit_delivery_worker|mdgsm_audit_delivery_worker') {
        throw 'AuditSecurity worker LOGIN could not enter its exact NOLOGIN capability role.'
    }

    Write-Host 'PASS: AuditSecurity ingestion and delivery LOGINs are separate, DPAPI-protected, service-SID-readable, and restricted to exact SET-only NOLOGIN capability roles.'
}

function New-IdentityAccessPrivacyHmacKeyFile(
    [string] $Path,
    [string] $ExpectedProvisioningAdminSid
) {
    if (-not $script:freshInstallAttempt) {
        throw 'The IdentityAccess privacy HMAC key is missing on an existing installation; Repair will not silently create or rotate it.'
    }
    if (Test-Path -LiteralPath $Path) {
        throw 'The IdentityAccess privacy HMAC key already exists; Setup will not overwrite or rotate it.'
    }
    $currentProvisioningAdminSid = (Get-CurrentAdminSid).Value
    if ($currentProvisioningAdminSid -cne ([System.Security.Principal.SecurityIdentifier]::new(
            $ExpectedProvisioningAdminSid)).Value) {
        throw 'The interrupted IdentityAccess privacy HMAC provisioning must resume under the original provisioning administrator.'
    }

    $keyBytes = [byte[]]::new(32)
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $encoded = $null
    try {
        $rng.GetBytes($keyBytes)
        $encoded = [Convert]::ToBase64String($keyBytes)
        # Mark ownership before CreateNew so a partial file is removed by
        # first-install rollback. Protect-Text uses DPAPI LocalMachine and the
        # exact Admin/SYSTEM/API-service read-only ACL used for the DB secret.
        $script:createdIdentityAccessPrivacyHmacKeyFile = $true
        Protect-Text $encoded $Path $true
        Assert-IdentityAccessPrivacyHmacKeyFile $Path $ExpectedProvisioningAdminSid
    }
    finally {
        $rng.Dispose()
        [System.Array]::Clear($keyBytes, 0, $keyBytes.Length)
        $encoded = $null
    }
}

function Set-PostgresDataRootAcl {
    $serviceRecord = Get-CimInstance -ClassName Win32_Service -Filter "Name='$pgServiceName'" -ErrorAction Stop
    if (-not [string]::Equals(([string]$serviceRecord.StartName).Trim(), $postgresServiceAccount, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'The PostgreSQL service must run as NT AUTHORITY\LocalService.'
    }
    $serviceSid = Get-AccountSid ("NT SERVICE\" + $pgServiceName)
    $adminSid = Get-CurrentAdminSid
    $systemSid = [Security.Principal.SecurityIdentifier]::new('S-1-5-18')

    # The data directory may have been created before the service registration
    # completed. Protect both the root and data directory explicitly so the
    # service SID receives the same narrowly-scoped inherited rights on the
    # actual cluster files, not only on the parent directory.
    foreach ($directory in @($pgDataRoot, $pgDataDirectory)) {
        if (-not (Test-Path -LiteralPath $directory -PathType Container)) {
            New-Item -ItemType Directory -Path $directory -Force | Out-Null
        }
        $acl = [System.Security.AccessControl.DirectorySecurity]::new()
        $acl.SetAccessRuleProtection($true, $false)
        $acl.SetOwner($adminSid)
        foreach ($sid in @($adminSid, $systemSid)) {
            $rule = [System.Security.AccessControl.FileSystemAccessRule]::new(
                $sid, [System.Security.AccessControl.FileSystemRights]::FullControl,
                [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [System.Security.AccessControl.InheritanceFlags]::ObjectInherit,
                [System.Security.AccessControl.PropagationFlags]::None,
                [System.Security.AccessControl.AccessControlType]::Allow)
            $acl.AddAccessRule($rule)
        }
        $rights = [System.Security.AccessControl.FileSystemRights]::Modify -bor [System.Security.AccessControl.FileSystemRights]::Synchronize
        $serviceRule = [System.Security.AccessControl.FileSystemAccessRule]::new(
            $serviceSid, $rights,
            [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [System.Security.AccessControl.InheritanceFlags]::ObjectInherit,
            [System.Security.AccessControl.PropagationFlags]::None,
            [System.Security.AccessControl.AccessControlType]::Allow)
        $acl.AddAccessRule($serviceRule)
        [System.IO.Directory]::SetAccessControl($directory, $acl)
    }
}

function Write-State($State) {
    Set-RestrictedDirectoryAcl $stateDirectory $false
    $tempPath = $statePath + '.tmp'
    $json = $State | ConvertTo-Json -Depth 5
    [System.IO.File]::WriteAllText($tempPath, $json, [System.Text.UTF8Encoding]::new($false))
    Set-RestrictedFileAcl $tempPath $false
    if (Test-Path -LiteralPath $statePath) {
        $backupPath = $statePath + '.' + [Guid]::NewGuid().ToString('N') + '.bak'
        try {
            [System.IO.File]::Replace($tempPath, $statePath, $backupPath, $true)
        }
        finally {
            if (Test-Path -LiteralPath $backupPath) {
                Remove-Item -LiteralPath $backupPath -Force -ErrorAction SilentlyContinue
            }
        }
    } else {
        [System.IO.File]::Move($tempPath, $statePath)
    }
}

 # Central Setup lifecycle creation and mutation belong exclusively to the O-46 LocalSystem initializer.
function New-InstallationIdV7 {
    $randomBytes = New-Object byte[] 16
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($randomBytes) }
    finally { $rng.Dispose() }

    $timestamp = [long][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    if ($timestamp -lt 0 -or $timestamp -gt 281474976710655) {
        throw 'The current UTC timestamp cannot be represented in a UUIDv7 InstallationId.'
    }

    # UUIDv7 stores the Unix timestamp in the first 48 RFC-order bits.
    $rfcBytes = New-Object byte[] 16
    [System.Array]::Copy($randomBytes, $rfcBytes, 16)
    $rfcBytes[0] = [byte](($timestamp -shr 40) -band 0xFF)
    $rfcBytes[1] = [byte](($timestamp -shr 32) -band 0xFF)
    $rfcBytes[2] = [byte](($timestamp -shr 24) -band 0xFF)
    $rfcBytes[3] = [byte](($timestamp -shr 16) -band 0xFF)
    $rfcBytes[4] = [byte](($timestamp -shr 8) -band 0xFF)
    $rfcBytes[5] = [byte]($timestamp -band 0xFF)
    $rfcBytes[6] = [byte](($rfcBytes[6] -band 0x0F) -bor 0x70)
    $rfcBytes[8] = [byte](($rfcBytes[8] -band 0x3F) -bor 0x80)

    # System.Guid(byte[]) uses mixed-endian fields for the first 8 bytes.
    $guidBytes = [byte[]]@(
        $rfcBytes[3], $rfcBytes[2], $rfcBytes[1], $rfcBytes[0],
        $rfcBytes[5], $rfcBytes[4], $rfcBytes[7], $rfcBytes[6],
        $rfcBytes[8], $rfcBytes[9], $rfcBytes[10], $rfcBytes[11],
        $rfcBytes[12], $rfcBytes[13], $rfcBytes[14], $rfcBytes[15]
    )
    $value = ([Guid]::new($guidBytes)).ToString('D').ToLowerInvariant()
    if (-not (Test-InstallationIdV7 $value)) {
        throw 'The UUIDv7 InstallationId generator produced an invalid RFC 9562 value.'
    }
    return $value
}

function Test-InstallationIdV7([string] $Value) {
    if ([string]::IsNullOrWhiteSpace($Value) -or
        $Value -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$') {
        return $false
    }
    try {
        $parsed = [Guid]::ParseExact($Value, 'D')
        return ($parsed -ne [Guid]::Empty)
    }
    catch {
        return $false
    }
}

function Assert-SetupLifecycleAcl(
    [string] $Path,
    [bool] $IsDirectory,
    [string] $ExpectedAdminSid,
    [string] $ExpectedApiServiceSid
) {
    if ([string]::IsNullOrWhiteSpace($ExpectedApiServiceSid)) {
        throw 'The exact MDGsmApi Service SID is required to verify the O-46 lifecycle ACL.'
    }
    $acl = Get-PathAccessControl -Path $Path -IsDirectory:$IsDirectory
    if (-not $acl.AreAccessRulesProtected) {
        throw 'The existing Central Setup lifecycle ACL is not protected from inheritance.'
    }

    $ownerSid = ([System.Security.Principal.NTAccount]::new([string]$acl.Owner)).Translate(
        [System.Security.Principal.SecurityIdentifier])
    if ($ownerSid.Value -cne 'S-1-5-18') {
        throw 'The existing Central Setup lifecycle file and directory must be owned by LocalSystem.'
    }

    $setupSid = [System.Security.Principal.SecurityIdentifier]::new($ExpectedAdminSid).Value
    $apiSid = [System.Security.Principal.SecurityIdentifier]::new($ExpectedApiServiceSid).Value
    $requiredSids = @('S-1-5-18', $setupSid, $apiSid)
    if ($requiredSids.Count -ne 3) {
        throw 'The original Setup and API service principals must be distinct from SYSTEM and each other.'
    }
    $rules = @($acl.Access)
    if ($rules.Count -ne 3) {
        throw 'The existing Central Setup lifecycle ACL must contain exactly three principals.'
    }

    $seen = @{}
    $directoryInheritance = [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor
        [System.Security.AccessControl.InheritanceFlags]::ObjectInherit
    foreach ($rule in $rules) {
        $sid = $rule.IdentityReference.Translate(
            [System.Security.Principal.SecurityIdentifier]).Value
        if ($sid -notin $requiredSids -or
            $rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow -or
            $rule.IsInherited -or
            $rule.PropagationFlags -ne [System.Security.AccessControl.PropagationFlags]::None -or
            $seen.ContainsKey($sid)) {
            throw 'The existing Central Setup lifecycle ACL contains an unexpected, inherited, duplicate or deny ACE.'
        }
        $seen[$sid] = $true

        if ($IsDirectory) {
            if ($rule.InheritanceFlags -ne $directoryInheritance) {
                throw 'The existing Central Setup lifecycle directory ACE has unexpected inheritance flags.'
            }
        }
        elseif ($rule.InheritanceFlags -ne [System.Security.AccessControl.InheritanceFlags]::None) {
            throw 'The existing Central Setup lifecycle file ACE unexpectedly inherits.'
        }

        if ([int]$rule.FileSystemRights -ne [int][System.Security.AccessControl.FileSystemRights]::FullControl) {
            throw 'The existing Central Setup lifecycle ACE is not exact FullControl for its authorized principal.'
        }
    }

    foreach ($sid in $requiredSids) {
        if (-not $seen.ContainsKey($sid)) {
            throw 'The existing Central Setup lifecycle ACL is missing a required principal.'
        }
    }
}

function Get-ExistingSetupLifecycleInstallationId($State) {
    if (-not (Test-Path -LiteralPath $setupStatePath -PathType Leaf)) {
        return $null
    }

    $adminSidText = [string]$State.ProvisioningAdminSid
    try {
        $adminSid = [System.Security.Principal.SecurityIdentifier]::new($adminSidText).Value
    }
    catch {
        throw 'The legacy PostgreSQL State has no valid recorded provisioning administrator SID for Setup identity recovery.'
    }

    $apiService = Get-CimInstance Win32_Service -Filter "Name='MDGsmApi'" -ErrorAction SilentlyContinue
    if ($null -eq $apiService) {
        throw 'The MDGsmApi service is not registered; refusing to recover a legacy InstallationId from an unverified lifecycle ACL.'
    }
    $scExe = Join-Path $env:windir 'System32\sc.exe'
    $sidOutput = & $scExe showsid 'MDGsmApi' 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw 'Service Control Manager could not verify the API Service SID while recovering Central Setup identity.'
    }
    $sidMatch = [regex]::Match(($sidOutput -join [Environment]::NewLine), 'S-1-5-80-(?:[0-9]+-){4}[0-9]+')
    if (-not $sidMatch.Success) {
        throw 'Service Control Manager returned no valid API Service SID while recovering Central Setup identity.'
    }
    $apiServiceSid = [System.Security.Principal.SecurityIdentifier]::new($sidMatch.Value).Value

    Assert-SetupLifecycleAcl -Path $setupStateDirectory -IsDirectory $true -ExpectedAdminSid $adminSid -ExpectedApiServiceSid $apiServiceSid
    Assert-SetupLifecycleAcl -Path $setupStatePath -IsDirectory $false -ExpectedAdminSid $adminSid -ExpectedApiServiceSid $apiServiceSid

    try {
        $setupState = [System.IO.File]::ReadAllText(
            $setupStatePath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    }
    catch {
        throw 'The existing Central Setup lifecycle state is unreadable; refusing to generate a replacement installation identity.'
    }

    $installationId = [string]$setupState.InstallationId
    if ([int]$setupState.SchemaVersion -ne 1 -or
        -not (Test-InstallationIdV7 $installationId) -or
        [string]$setupState.Status -notin @('NotStarted', 'OwnerBound', 'OrganizationCreated', 'InitialFiscalPeriodCreated', 'Completed', 'RecoveryRequired') -or
        $null -eq $setupState.Receipts) {
        throw 'The existing Central Setup lifecycle state is invalid; refusing to generate a replacement installation identity.'
    }
    if ([string]$setupState.Status -ne 'RecoveryRequired' -and
        -not (Test-InstallationIdV7 ([string]$setupState.SetupOperationId))) {
        throw 'The existing Central Setup lifecycle has no valid stable SetupOperationId; refusing to generate a replacement installation identity.'
    }

    Write-Host ('RECOVERY: restored the legacy PostgreSQL InstallationId from the ACL-verified Central Setup lifecycle state: ' + $installationId)
    return $installationId
}

function Ensure-InstallationId($State) {
    $hasProperty = $false
    $value = $null
    if ($State -is [System.Collections.IDictionary]) {
        $hasProperty = $State.Contains('InstallationId')
        if ($hasProperty) { $value = [string]$State['InstallationId'] }
    }
    else {
        $property = $State.PSObject.Properties['InstallationId']
        $hasProperty = ($null -ne $property)
        if ($hasProperty) { $value = [string]$property.Value }
    }

    # A missing property identifies a legacy state created before InstallationId
    # existed. Add it once and atomically persist it. An existing empty or
    # malformed value is corruption and must never be silently replaced.
    if (-not $hasProperty) {
        # The protected Setup lifecycle file is the durable identity authority
        # for installations created after the central Setup state was introduced.
        # Recover its exact InstallationId before considering a new UUIDv7.
        $value = Get-ExistingSetupLifecycleInstallationId $State
        if ([string]::IsNullOrWhiteSpace([string]$value)) {
            $value = New-InstallationIdV7
        }
        if ($State -is [System.Collections.IDictionary]) {
            $State['InstallationId'] = $value
        }
        else {
            $State | Add-Member -MemberType NoteProperty -Name InstallationId -Value $value
        }
        Write-State $State
        return $value
    }

    if (-not (Test-InstallationIdV7 $value)) {
        throw 'The existing central InstallationId is empty or invalid; refusing to replace or adopt a different installation identity.'
    }
    return $value
}

function New-RandomPassword {
    $bytes = [byte[]]::new(48)
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) }
    finally { $rng.Dispose() }
    try {
        return [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
    }
    finally { [System.Array]::Clear($bytes, 0, $bytes.Length) }
}

function Get-FreeLocalPort {
    # Probe with the .NET socket API instead of Get-NetTCPConnection. The
    # provisioner is launched by the inbox Windows PowerShell host, where
    # optional NetTCPIP module auto-loading is not a deployment dependency.
    for ($candidate = 5432; $candidate -le 5500; $candidate++) {
        $probe = $null
        try {
            $probe = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $candidate)
            $probe.Start()
            return $candidate
        }
        catch [System.Net.Sockets.SocketException] {
            # This port is already bound; continue to the next approved port.
        }
        finally {
            if ($null -ne $probe) { $probe.Stop() }
        }
    }
    throw 'No free local PostgreSQL port was found in the approved 5432-5500 range.'
}

function Write-RestrictedTextFile([string] $Path, [string] $Text) {
    $parent = [System.IO.Path]::GetDirectoryName([System.IO.Path]::GetFullPath($Path))
    Set-RestrictedDirectoryAcl $parent $false
    [System.IO.File]::WriteAllText($Path, $Text, [System.Text.Encoding]::ASCII)
    Set-RestrictedFileAcl $Path $false
}

function Invoke-Psql([string] $Database, [string] $User, [string] $Password, [string] $Sql) {
    $sqlPath = Join-Path $provisioningRoot ('sql-' + [Guid]::NewGuid().ToString('N') + '.txt')
    $process = $null
    try {
        Set-RestrictedDirectoryAcl $provisioningRoot $false
        Write-RestrictedTextFile $sqlPath $Sql

        # Keep native stderr separate from PowerShell's error stream. PostgreSQL
        # can emit a harmless NOTICE for an existing grant; with ErrorActionPreference
        # set to Stop, merging 2>&1 can abort before psql's exit status is checked.
        $startInfo = New-Object System.Diagnostics.ProcessStartInfo
        $startInfo.FileName = $psqlPath
        $startInfo.Arguments = '-X -w -h 127.0.0.1 -p ' + [string]$state.Port +
            ' -U "' + $User.Replace('"', '\"') + '" -d "' + $Database.Replace('"', '\"') +
            '" -v ON_ERROR_STOP=1 -t -A -f "' + $sqlPath + '"'
        $startInfo.UseShellExecute = $false
        $startInfo.CreateNoWindow = $true
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true
        # Scope the credential to the child process, not the installer environment
        # or command-line arguments.
        $startInfo.EnvironmentVariables['PGPASSWORD'] = $Password

        $process = New-Object System.Diagnostics.Process
        $process.StartInfo = $startInfo
        if (-not $process.Start()) {
            throw 'The PostgreSQL command process could not be started.'
        }

        # Drain both pipes asynchronously to avoid blocking on a full pipe.
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        $process.WaitForExit()
        $standardOutput = $stdoutTask.GetAwaiter().GetResult()
        $standardError = $stderrTask.GetAwaiter().GetResult()
        $exitCode = $process.ExitCode
        if ($exitCode -ne 0) {
            # Never include SQL, passwords, or raw provider diagnostics in the error.
            throw "A PostgreSQL provisioning operation failed (psql exit $exitCode). Sensitive SQL output was suppressed."
        }

        # stderr NOTICE/WARNING output is informational when psql exits successfully.
        # Only stdout is returned to callers that parse query results.
        return $standardOutput.Trim()
    }
    finally {
        if ($null -ne $process) { $process.Dispose() }
        Remove-Item -LiteralPath $sqlPath -Force -ErrorAction SilentlyContinue
    }
}

function Wait-PostgresReady {
    for ($attempt = 0; $attempt -lt 60; $attempt++) {
        & $pgIsReadyPath -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres | Out-Null
        if ($LASTEXITCODE -eq 0) { return }
        Start-Sleep -Seconds 2
    }
    throw 'The managed PostgreSQL 18 Windows service did not become ready within 120 seconds.'
}

function Get-ProvisioningSql([string] $FileName, [hashtable] $Tokens = @{}) {
    if ([System.IO.Path]::GetFileName($FileName) -ne $FileName) { throw 'Provisioning SQL file names must not contain a path.' }
    $path = Join-Path $ProvisioningSqlDirectory $FileName
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw ("A required bundled SQL provisioning file is missing: " + $FileName) }
    $sql = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
    foreach ($token in $Tokens.Keys) { $sql = $sql.Replace([string]$token, [string]$Tokens[$token]) }
    if ($sql -match '__MDGSM_[A-Z0-9_]+__') { throw ("A bundled SQL template contains an unresolved token: " + $FileName) }
    return $sql
}

function Assert-ProvisioningSqlBundle {
    foreach ($fileName in @('0000-create-database.sql','0001-create-runtime-group.sql','0002-create-api-login.sql','0003-grant-connect.sql')) {
        $sql = if ($fileName -eq '0002-create-api-login.sql') {
            Get-ProvisioningSql $fileName @{ '__MDGSM_API_PASSWORD_SQL_LITERAL__' = (ConvertTo-SqlLiteral 'MDGSM_PREFLIGHT_ONLY') }
        } else {
            Get-ProvisioningSql $fileName
        }
        if ([string]::IsNullOrWhiteSpace([string]$sql)) {
            throw ("A required bundled SQL provisioning file is empty: " + $fileName)
        }
    }
    if (-not $SkipApplicationMigrations) {
        foreach ($fileName in @(
            'identityaccess-runtime-role-grants.sql',
            'organization-first-run-runtime-role-grants.sql',
            'accounting-first-run-runtime-role-grants.sql'
        )) {
            $path = Join-Path $OperationsSqlDirectory $fileName
            if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or
                (Get-Item -LiteralPath $path).Length -le 0) {
                throw ("A required application Runtime grants file is missing or empty: " + $fileName)
            }
        }
        if (-not (Test-Path -LiteralPath $DatabaseMigratorPath -PathType Leaf)) {
            throw 'The self-contained application database migrator is missing from Setup.'
        }
        if (-not (Test-Path -LiteralPath $ApplicationMigrationScriptPath -PathType Leaf)) {
            throw 'The application migration activation script is missing from Setup.'
        }
    }
}

function ConvertTo-SqlLiteral([string] $Value) {
    if ($null -eq $Value) { throw 'A required SQL literal is null.' }
    return ("'" + $Value.Replace("'", "''") + "'")
}

function Get-RoleExists([string] $Role, [string] $AdminPassword) {
    $result = Invoke-Psql 'postgres' 'postgres' $AdminPassword "SELECT count(*) FROM pg_roles WHERE rolname = '$Role';"
    return ($result -eq '1')
}

function Get-DatabaseExists([string] $AdminPassword) {
    $result = Invoke-Psql 'postgres' 'postgres' $AdminPassword "SELECT count(*) FROM pg_database WHERE datname = '$databaseName';"
    return ($result -eq '1')
}

function Test-ManagedCluster([string] $AdminPassword) {
    $version = Invoke-Psql 'postgres' 'postgres' $AdminPassword 'SHOW server_version;'
    if ($version -notmatch ('^' + [regex]::Escape($expectedPostgreSqlVersion) + '(?:\s|$)')) {
        throw ("The managed PostgreSQL service must be exactly version " + $expectedPostgreSqlVersion + ".")
    }

    # Service name, port and major version do not uniquely identify a cluster.
    # Prove the server is using this installer's exact data directory and retain
    # PostgreSQL's immutable system identifier across Repair/reinstall.
    $actualDataDirectory = Invoke-Psql 'postgres' 'postgres' $AdminPassword 'SHOW data_directory;'
    $expectedDataDirectory = [System.IO.Path]::GetFullPath($pgDataDirectory).TrimEnd('\')
    $normalizedDataDirectory = [System.IO.Path]::GetFullPath($actualDataDirectory.Replace('/', '\')).TrimEnd('\')
    if (-not [string]::Equals($normalizedDataDirectory, $expectedDataDirectory, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw 'The PostgreSQL service is connected to an unexpected data directory; refusing to adopt or modify this cluster.'
    }

    $actualPort = Invoke-Psql 'postgres' 'postgres' $AdminPassword 'SHOW port;'
    if ([int]$actualPort -ne [int]$state.Port) {
        throw 'The PostgreSQL service is not listening on the product-owned port recorded in installation state.'
    }

    $systemIdentifier = Invoke-Psql 'postgres' 'postgres' $AdminPassword 'SELECT system_identifier::text FROM pg_control_system();'
    if ($systemIdentifier -notmatch '^\d{10,20}$') {
        throw 'PostgreSQL returned an invalid cluster system identifier; refusing to attest this cluster.'
    }

    $storedSystemIdentifier = [string]$state.PostgreSqlSystemIdentifier
    if (-not [string]::IsNullOrWhiteSpace($storedSystemIdentifier)) {
        if ($storedSystemIdentifier -cne $systemIdentifier) {
            throw 'The PostgreSQL cluster system identifier changed; refusing to adopt a different or reinitialized cluster.'
        }
    }
    elseif ($state.Status -eq 'ready') {
        throw 'The completed installation state has no PostgreSQL cluster system identifier; refusing an unverified Repair/adoption.'
    }
    else {
        if ($state -is [System.Collections.IDictionary]) {
            $state['PostgreSqlSystemIdentifier'] = $systemIdentifier
        }
        else {
            $state | Add-Member -MemberType NoteProperty -Name PostgreSqlSystemIdentifier -NotePropertyValue $systemIdentifier -Force
        }
        Write-State $state
    }

    $listen = Invoke-Psql 'postgres' 'postgres' $AdminPassword 'SHOW listen_addresses;'
    if ($listen -ne '127.0.0.1') {
        Invoke-Psql 'postgres' 'postgres' $AdminPassword "ALTER SYSTEM SET listen_addresses = '127.0.0.1';"
        Restart-Service -Name $pgServiceName -Force
        Wait-PostgresReady
    }
}

function Test-ApiConnectionString([string] $ConnectionString) {
    $pattern = '^Host=127\.0\.0\.1;Port=(\d{4,5});Database=mdgsm;Username=mdgsm_api_runtime;Password=([A-Za-z0-9_-]{40,80});Timeout=15;Command Timeout=30;Pooling=true$'
    if ($ConnectionString -notmatch $pattern) {
        throw 'The protected API connection string does not match the fixed local runtime configuration.'
    }
    if ([int]$Matches[1] -ne [int]$state.Port) {
        throw 'The protected API connection string port does not match the managed cluster.'
    }
    return $Matches[2]
}

function Get-Sha256Hex([string] $Path) {
    # Use .NET directly so archive verification does not depend on importing
    # the optional Microsoft.PowerShell.Utility module in the child host.
    $algorithm = [System.Security.Cryptography.SHA256]::Create()
    $stream = $null
    try {
        $stream = [System.IO.File]::OpenRead($Path)
        $digest = $algorithm.ComputeHash($stream)
        return ([System.BitConverter]::ToString($digest).Replace('-', '').ToLowerInvariant())
    }
    finally {
        if ($null -ne $stream) { $stream.Dispose() }
        $algorithm.Dispose()
    }
}

function Assert-EmbeddedPostgreSqlArchive {
    if (-not (Test-Path -LiteralPath $PostgreSqlArchivePath -PathType Leaf)) {
        throw ("The embedded PostgreSQL archive is missing: " + $archiveName + ". Network download is intentionally disabled.")
    }
    $actualHash = Get-Sha256Hex $PostgreSqlArchivePath
    if ($actualHash -cne $expectedArchiveSha256) { throw 'The embedded PostgreSQL archive SHA-256 does not match the approved EDB release.' }
}
function Invoke-PostgresNativeCommand([string] $Executable, [string[]] $Arguments, [string] $Operation) {
    $logDirectory = Join-Path $stateDirectory 'logs'
    Set-RestrictedDirectoryAcl $logDirectory $false
    $logId = [Guid]::NewGuid().ToString('N')
    $stdoutPath = Join-Path $logDirectory ($logId + '.stdout.log')
    $stderrPath = Join-Path $logDirectory ($logId + '.stderr.log')
    try {
        $process = Start-Process -FilePath $Executable -ArgumentList $Arguments -Wait -PassThru -NoNewWindow -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
        $stdout = if (Test-Path -LiteralPath $stdoutPath) { Get-Content -LiteralPath $stdoutPath -Raw } else { '' }
        $stderr = if (Test-Path -LiteralPath $stderrPath) { Get-Content -LiteralPath $stderrPath -Raw } else { '' }
        if ($process.ExitCode -ne 0) {
            $diagnostic = ($stdout + [Environment]::NewLine + $stderr).Trim()
            if ($diagnostic.Length -gt 5000) { $diagnostic = $diagnostic.Substring(0,5000) }
            throw ("{0} failed with exit code {1}. {2}" -f $Operation,$process.ExitCode,$diagnostic)
        }
        Write-Output ("PASS: " + $Operation + " (exit 0).")
        foreach ($line in (($stdout + [Environment]::NewLine + $stderr) -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })) {
            if ($line -notmatch '(?i)password|pwd\s*=|PGPASSWORD') { Write-Output ($Operation + ': ' + $line) }
        }
    }
    finally {
        if (Test-Path -LiteralPath $stdoutPath) { Remove-Item -LiteralPath $stdoutPath -Force -ErrorAction SilentlyContinue }
        if (Test-Path -LiteralPath $stderrPath) { Remove-Item -LiteralPath $stderrPath -Force -ErrorAction SilentlyContinue }
    }
}
function Ensure-PostgreSqlClusterInitialized {
    if (-not (Test-Path -LiteralPath $pgDataDirectory -PathType Container)) { New-Item -ItemType Directory -Path $pgDataDirectory -Force | Out-Null }
    $versionFile = Join-Path $pgDataDirectory 'PG_VERSION'
    if (Test-Path -LiteralPath $versionFile -PathType Leaf) {
        $dataMajor = ([System.IO.File]::ReadAllText($versionFile)).Trim()
        if ($dataMajor -ne '18') { throw 'The existing product data directory is not PostgreSQL 18; refusing reinitialization.' }
        $controlData = & (Join-Path $pgInstallRoot 'bin\pg_controldata.exe') $pgDataDirectory 2>$null
        if ($LASTEXITCODE -ne 0) { throw 'The existing PostgreSQL data directory is incomplete or unreadable; preserving it.' }
        $idMatch = [regex]::Match((@($controlData) -join [Environment]::NewLine), '(?m)^\s*Database system identifier:\s*(\d{10,20})\s*$')
        if (-not $idMatch.Success) { throw 'The existing PostgreSQL data directory has no verifiable system identifier.' }
        $diskId = $idMatch.Groups[1].Value
        $storedId = [string]$state.PostgreSqlSystemIdentifier
        if (-not [string]::IsNullOrWhiteSpace($storedId) -and $storedId -cne $diskId) { throw 'The on-disk PostgreSQL system identifier differs from installer state; refusing adoption.' }
        if ([string]::IsNullOrWhiteSpace($storedId)) {
            if ($state.Status -eq 'ready') { throw 'Completed installer state is missing its cluster system identifier.' }
            $state.PostgreSqlSystemIdentifier = $diskId
            Write-State $state
        }
        return
    }
    $existingFiles = @(Get-ChildItem -LiteralPath $pgDataDirectory -Force -ErrorAction Stop)
    if ($existingFiles.Count -gt 0) { throw 'PostgreSQL initialization left partial data files without PG_VERSION; preserving them for diagnosis instead of overwriting.' }
    $passwordFile = Join-Path $stateDirectory 'postgres-superuser-password.tmp'
    Write-RestrictedTextFile $passwordFile ([string]$script:clusterSecrets.SuperuserPassword)
    try {
        $initdbPath = Join-Path $pgInstallRoot 'bin\initdb.exe'
        Invoke-PostgresNativeCommand $initdbPath @(
            '-D', ('"' + $pgDataDirectory + '"'),
            '-U', 'postgres',
            ('--pwfile="' + $passwordFile + '"'),
            '--auth-host=scram-sha-256',
            '--auth-local=scram-sha-256',
            '--encoding=UTF8',
            '--no-locale'
        ) 'PostgreSQL 18.7 initdb'
    }
    finally { if (Test-Path -LiteralPath $passwordFile) { Remove-Item -LiteralPath $passwordFile -Force -ErrorAction SilentlyContinue } }
    $configPath = Join-Path $pgDataDirectory 'postgresql.conf'
    $configText = [System.IO.File]::ReadAllText($configPath)
    if ($configText -notmatch '(?m)^# MD-Gsm managed settings$') {
        $managedConfig = @('', '# MD-Gsm managed settings', "listen_addresses = '127.0.0.1'", "port = $([int]$state.Port)", "password_encryption = 'scram-sha-256'") -join [Environment]::NewLine
        [System.IO.File]::AppendAllText($configPath, $managedConfig + [Environment]::NewLine, [System.Text.Encoding]::ASCII)
    }
    $controlData = & (Join-Path $pgInstallRoot 'bin\pg_controldata.exe') $pgDataDirectory 2>$null
    if ($LASTEXITCODE -ne 0) { throw 'pg_controldata could not read the freshly initialized PostgreSQL cluster.' }
    $idMatch = [regex]::Match((@($controlData) -join [Environment]::NewLine), '(?m)^\s*Database system identifier:\s*(\d{10,20})\s*$')
    if (-not $idMatch.Success) { throw 'The freshly initialized cluster returned no valid immutable system identifier.' }
    $state.PostgreSqlSystemIdentifier = $idMatch.Groups[1].Value
    Write-State $state
}
function Assert-InstalledPostgreSqlBinaries {
    foreach ($binary in @('postgres.exe','pg_ctl.exe','initdb.exe','psql.exe','pg_isready.exe','pg_controldata.exe')) {
        if (-not (Test-Path -LiteralPath (Join-Path $pgInstallRoot ('bin\' + $binary)) -PathType Leaf)) { throw ("The PostgreSQL binary set is incomplete; missing " + $binary + ".") }
    }
    $versionOutput = & (Join-Path $pgInstallRoot 'bin\postgres.exe') --version 2>&1
    $versionExitCode = $LASTEXITCODE
    $versionDiagnostic = (@($versionOutput) -join [Environment]::NewLine).Trim()
    if ($versionExitCode -ne 0) {
        throw ("The installed postgres.exe --version probe failed (exit {0}). Output: {1}. A missing Microsoft Visual C++ Runtime or another Windows loader dependency may be responsible." -f $versionExitCode, $versionDiagnostic)
    }
    if ($versionDiagnostic -notmatch ('^postgres \(PostgreSQL\) ' + [regex]::Escape($expectedPostgreSqlVersion) + '$')) {
        throw ("Installed PostgreSQL version/banner is not the exact approved {0}. Actual output: {1}" -f $expectedPostgreSqlVersion, $versionDiagnostic)
    }
}
function Invoke-InstallPostgreSql {
    Assert-EmbeddedPostgreSqlArchive
    if (-not (Test-Path -LiteralPath $pgInstallRoot)) {
        $stagingRoot = $pgInstallRoot + '.staging-' + [Guid]::NewGuid().ToString('N')
        try {
            Set-RestrictedDirectoryAcl $stagingRoot $false
            Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
            [System.IO.Compression.ZipFile]::ExtractToDirectory($PostgreSqlArchivePath, $stagingRoot)
            $nestedEdbRoot = Join-Path $stagingRoot 'pgsql'
            if (Test-Path -LiteralPath (Join-Path $nestedEdbRoot 'bin\postgres.exe') -PathType Leaf) {
                foreach ($child in @(Get-ChildItem -LiteralPath $nestedEdbRoot -Force)) {
                    $destination = Join-Path $stagingRoot $child.Name
                    if (Test-Path -LiteralPath $destination) { throw ("Unexpected duplicate EDB archive root entry: " + $child.Name) }
                    Move-Item -LiteralPath $child.FullName -Destination $destination -Force
                }
                Remove-Item -LiteralPath $nestedEdbRoot -Force
            }
            foreach ($binary in @('postgres.exe','pg_ctl.exe','initdb.exe','psql.exe','pg_isready.exe','pg_controldata.exe')) {
                if (-not (Test-Path -LiteralPath (Join-Path $stagingRoot ('bin\' + $binary)) -PathType Leaf)) { throw ("The embedded PostgreSQL archive is incomplete; missing " + $binary + ".") }
            }
            $versionOutput = & (Join-Path $stagingRoot 'bin\postgres.exe') --version 2>&1
            $versionExitCode = $LASTEXITCODE
            $versionDiagnostic = (@($versionOutput) -join [Environment]::NewLine).Trim()
            if ($versionExitCode -ne 0) {
                throw ("The embedded postgres.exe --version probe failed (exit {0}). Output: {1}. A missing Microsoft Visual C++ Runtime or another Windows loader dependency may be responsible." -f $versionExitCode, $versionDiagnostic)
            }
            if ($versionDiagnostic -notmatch ('^postgres \(PostgreSQL\) ' + [regex]::Escape($expectedPostgreSqlVersion) + '$')) {
                throw ("Embedded PostgreSQL version/banner is not the exact approved {0}. Actual output: {1}" -f $expectedPostgreSqlVersion, $versionDiagnostic)
            }
            Move-Item -LiteralPath $stagingRoot -Destination $pgInstallRoot
            $script:createdPostgreSqlInstallRoot = $true
        }
        catch {
            if (Test-Path -LiteralPath $stagingRoot) { Remove-Item -LiteralPath $stagingRoot -Recurse -Force -ErrorAction SilentlyContinue }
            throw
        }
    }
    Assert-InstalledPostgreSqlBinaries
    if (-not (Test-Path -LiteralPath $pgDataRoot -PathType Container)) {
        $script:createdPostgreSqlDataRoot = $true
        Set-RestrictedDirectoryAcl $pgDataRoot $false
    }
    if (-not (Test-Path -LiteralPath $pgDataDirectory -PathType Container)) { New-Item -ItemType Directory -Path $pgDataDirectory -Force | Out-Null }
    $service = Get-Service -Name $pgServiceName -ErrorAction SilentlyContinue
    if ($null -eq $service) {
        $pgCtl = Join-Path $pgInstallRoot 'bin\pg_ctl.exe'
        Invoke-PostgresNativeCommand $pgCtl @(
            'register','-N',$pgServiceName,
            '-D',('"' + $pgDataDirectory + '"'),
            '-U',('"' + $postgresServiceAccount + '"'),
            '-S','auto','-e',$pgServiceName,
            '-o',('"-p ' + [int]$state.Port + '"')
        ) 'PostgreSQL Windows service registration'
        $scExe = Join-Path $env:windir 'System32\sc.exe'
        $scOutput = & $scExe sidtype $pgServiceName unrestricted 2>&1
        if ($LASTEXITCODE -ne 0) { throw ("Could not assign a dedicated PostgreSQL service SID: " + (@($scOutput) -join ' ')) }
        $scOutput = & $scExe description $pgServiceName 'MD-Gsm managed PostgreSQL 18.7 database service; LocalService with a dedicated service SID.' 2>&1
        if ($LASTEXITCODE -ne 0) { throw ("Could not describe the managed PostgreSQL service: " + (@($scOutput) -join ' ')) }
        $scOutput = & $scExe failure $pgServiceName reset= 86400 actions= restart/5000/restart/15000/restart/60000 2>&1
        if ($LASTEXITCODE -ne 0) { throw ("Could not configure PostgreSQL service recovery actions: " + (@($scOutput) -join ' ')) }
    }
    else {
        $serviceRecord = Get-CimInstance -ClassName Win32_Service -Filter "Name='$pgServiceName'" -ErrorAction Stop
        if (-not [string]::Equals(([string]$serviceRecord.StartName).Trim(), $postgresServiceAccount, [StringComparison]::OrdinalIgnoreCase) -or
            ($serviceRecord.PathName -notmatch [regex]::Escape((Join-Path $pgInstallRoot 'bin\pg_ctl.exe'))) -or
            ($serviceRecord.PathName -notmatch [regex]::Escape($pgDataDirectory))) {
            throw 'The existing PostgreSQL service does not match the product-owned LocalService binary/data identity; refusing adoption.'
        }
    }
    Set-RestrictedDirectoryAcl $pgInstallRoot $false $true
    Set-PostgresDataRootAcl
    Ensure-PostgreSqlClusterInitialized
}


function Invoke-FreshPostgreSqlProvisioningRollback {
    if (-not $script:freshInstallAttempt) { return }
    $service = Get-Service -Name $pgServiceName -ErrorAction SilentlyContinue
    if ($null -ne $service) {
        $record = Get-CimInstance -ClassName Win32_Service -Filter ("Name='{0}'" -f $pgServiceName) -ErrorAction Stop
        $expectedPgCtl = [System.IO.Path]::GetFullPath((Join-Path $pgInstallRoot 'bin\pg_ctl.exe'))
        $expectedData = [System.IO.Path]::GetFullPath($pgDataDirectory)
        if (-not [string]::Equals(([string]$record.StartName).Trim(), $postgresServiceAccount, [StringComparison]::OrdinalIgnoreCase) -or
            [string]$record.PathName -notmatch [regex]::Escape($expectedPgCtl) -or
            [string]$record.PathName -notmatch [regex]::Escape($expectedData)) {
            throw 'Rollback found a PostgreSQL service that does not match the product binary, data path and LocalService identity; nothing was removed.'
        }
        if ($service.Status -ne 'Stopped') {
            Stop-Service -Name $pgServiceName -Force -ErrorAction Stop
            $deadline = (Get-Date).AddSeconds(40)
            do { Start-Sleep -Milliseconds 500; $service = Get-Service -Name $pgServiceName -ErrorAction SilentlyContinue }
            while ($null -ne $service -and $service.Status -ne 'Stopped' -and (Get-Date) -lt $deadline)
            if ($null -ne $service -and $service.Status -ne 'Stopped') { throw 'Rollback could not stop PostgreSQL; data was preserved.' }
        }
        $scExe = Join-Path $env:windir 'System32\sc.exe'
        $deleteOutput = & $scExe delete $pgServiceName 2>&1
        $deleteExit = $LASTEXITCODE
        $deadline = (Get-Date).AddSeconds(30)
        do { Start-Sleep -Milliseconds 500; $service = Get-Service -Name $pgServiceName -ErrorAction SilentlyContinue }
        while ($null -ne $service -and (Get-Date) -lt $deadline)
        if ($null -ne $service) { throw ("Rollback could not unregister PostgreSQL (sc.exe exit {0}): {1}. Data was preserved." -f $deleteExit, (@($deleteOutput) -join ' ')) }
    }
    $failures = [System.Collections.Generic.List[string]]::new()
    $targets = @()
    if ($script:createdProtectedConnectionFile) { $targets += $ProtectedConnectionFile }
    if ($script:createdIdentityAccessPrivacyHmacKeyFile) { $targets += $identityAccessPrivacyHmacKeyFile }
    if (Test-Path -LiteralPath $migrationSecretPath -PathType Leaf) { $targets += $migrationSecretPath }
    if ($script:createdPostgreSqlStateDirectory) { $targets += $stateDirectory }
    if ($script:createdPostgreSqlInstallRoot) { $targets += $pgInstallRoot }
    if ($script:createdPostgreSqlDataRoot) { $targets += $pgDataRoot }
    if ($script:createdProvisioningRoot) { $targets += $provisioningRoot }
    foreach ($target in $targets) {
        if (Test-Path -LiteralPath $target) {
            try { Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction Stop; Write-Output ("ROLLBACK: removed first-install artifact: " + $target) }
            catch { $failures.Add(($target + ': ' + $_.Exception.Message)) }
        }
    }
    $apiSecretsDirectory = Split-Path -Parent $ProtectedConnectionFile
    $secretsDirectory = Split-Path -Parent $apiSecretsDirectory
    if ($script:createdMigrationSecretsDirectory -and
        (Test-Path -LiteralPath $migrationSecretsDirectory -PathType Container) -and
        @(Get-ChildItem -LiteralPath $migrationSecretsDirectory -Force -ErrorAction SilentlyContinue).Count -eq 0) {
        try { Remove-Item -LiteralPath $migrationSecretsDirectory -Force -ErrorAction Stop }
        catch { $failures.Add(($migrationSecretsDirectory + ': ' + $_.Exception.Message)) }
    }
    if ($script:createdApiSecretsDirectory -and
        (Test-Path -LiteralPath $apiSecretsDirectory -PathType Container) -and
        @(Get-ChildItem -LiteralPath $apiSecretsDirectory -Force -ErrorAction SilentlyContinue).Count -eq 0) {
        try { Remove-Item -LiteralPath $apiSecretsDirectory -Force -ErrorAction Stop }
        catch { $failures.Add(($apiSecretsDirectory + ': ' + $_.Exception.Message)) }
    }
    if ($script:createdSecretsDirectory -and
        (Test-Path -LiteralPath $secretsDirectory -PathType Container) -and
        @(Get-ChildItem -LiteralPath $secretsDirectory -Force -ErrorAction SilentlyContinue).Count -eq 0) {
        try { Remove-Item -LiteralPath $secretsDirectory -Force -ErrorAction Stop }
        catch { $failures.Add(($secretsDirectory + ': ' + $_.Exception.Message)) }
    }
    if ($failures.Count -gt 0) { throw ('Fresh-install rollback was incomplete: ' + ($failures -join ' | ')) }
    Write-Output 'ROLLBACK: first-install PostgreSQL service, binaries, data, provisioning state, maintenance secret, API credential and new IdentityAccess privacy HMAC key removed; existing ready installations are preserved.'
}



try {
    $null = Get-CurrentAdminSid
    $service = Get-Service -Name $pgServiceName -ErrorAction SilentlyContinue
    # Determine resume authority before touching any existing product path or ACL.
    # An installer-created state file must never authorize taking over an
    # unrelated pre-existing account, binary directory, or data directory.
    $script:resumeProvisioning = Test-Path -LiteralPath $statePath -PathType Leaf

    if (-not $script:resumeProvisioning) {
        $unregisteredPaths = @($provisioningRoot, $pgDataRoot, $pgInstallRoot) |
            Where-Object { Test-Path -LiteralPath $_ }
        if ($null -ne $service -or $unregisteredPaths.Count -gt 0) {
            throw 'Unregistered PostgreSQL service or product provisioning path already exists without a valid state file; refusing to adopt, modify, overwrite or reinitialize it.'
        }
        if (Test-Path -LiteralPath $ProtectedConnectionFile -PathType Leaf) {
            throw 'A protected API database credential exists without the matching PostgreSQL state file; refusing to adopt or delete it.'
        }
        if (Test-Path -LiteralPath $identityAccessPrivacyHmacKeyFile -PathType Leaf) {
            throw 'A protected IdentityAccess privacy HMAC key exists without the matching PostgreSQL state file; refusing to adopt or delete it.'
        }
        Assert-ProvisioningSqlBundle
        $apiSecretsDirectory = Split-Path -Parent $ProtectedConnectionFile
        $secretsDirectory = Split-Path -Parent $apiSecretsDirectory
        $script:createdApiSecretsDirectory = -not (Test-Path -LiteralPath $apiSecretsDirectory -PathType Container)
        $script:createdSecretsDirectory = -not (Test-Path -LiteralPath $secretsDirectory -PathType Container)
        $script:createdMigrationSecretsDirectory = -not (Test-Path -LiteralPath $migrationSecretsDirectory -PathType Container)
        $script:freshInstallAttempt = $true
    }

    # Do not change any product-path ACL or create data paths until an
    # existing state file and its protected maintenance secret are validated.
    if ($script:resumeProvisioning) {
        $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        # Older/partially completed installations may have a state file created
        # before PostgreSqlSystemIdentifier was added to the provisioning schema.
        # Add the optional field before EnsurePostgreSqlClusterInitialized writes it.
        if ($state -is [System.Collections.IDictionary]) {
            if (-not $state.Contains('PostgreSqlSystemIdentifier')) {
                $state['PostgreSqlSystemIdentifier'] = $null
            }
        }
        elseif ($null -eq $state.PSObject.Properties['PostgreSqlSystemIdentifier']) {
            $state | Add-Member -MemberType NoteProperty -Name PostgreSqlSystemIdentifier -Value $null
        }
        if ($state -is [System.Collections.IDictionary]) {
            if (-not $state.Contains('RuntimeIdentityVerifiedAtUtc')) {
                $state['RuntimeIdentityVerifiedAtUtc'] = $null
            }
        }
        elseif ($null -eq $state.PSObject.Properties['RuntimeIdentityVerifiedAtUtc']) {
            $state | Add-Member -MemberType NoteProperty -Name RuntimeIdentityVerifiedAtUtc -Value $null
        }
        if ($state.SchemaVersion -ne 1 -or $state.ServiceName -ne $pgServiceName -or
            $state.InstallRoot -ne $pgInstallRoot -or $state.DataDirectory -ne $pgDataDirectory -or
            $state.DatabaseName -ne $databaseName -or $state.RuntimeLogin -ne $runtimeLogin -or
            [int]$state.PostgreSqlMajor -ne 18 -or [int]$state.Port -lt 5432 -or [int]$state.Port -gt 5500) {
            throw 'The existing PostgreSQL installation state is invalid or does not match this product.'
        }
        try {
            $null = [System.Security.Principal.SecurityIdentifier]::new([string]$state.ProvisioningAdminSid)
        }
        catch {
            throw 'The existing PostgreSQL installation state has no valid recorded provisioning administrator SID; refusing to infer or replace the secret-file owner.'
        }
        if ([string]::IsNullOrWhiteSpace([string]$state.ProvisioningAdminSid)) {
            throw 'The existing PostgreSQL installation state has no recorded provisioning administrator SID.'
        }
        if ($null -eq $service) {
            if (Test-Path -LiteralPath $pgDataDirectory -PathType Container) {
                $dataFiles = @(Get-ChildItem -LiteralPath $pgDataDirectory -Force -ErrorAction Stop)
                if ($dataFiles.Count -gt 0 -or $state.Status -eq 'ready') {
                    throw 'The managed PostgreSQL service is missing while product data files exist. Setup preserves the cluster and will not adopt or reinitialize it.'
                }
            }
            if ($state.Status -eq 'ready') {
                throw 'The PostgreSQL service is missing from a completed installation; Repair will not recreate it automatically.'
            }
        }
        elseif (-not (Test-Path -LiteralPath $pgDataDirectory -PathType Container)) {
            throw 'The managed PostgreSQL data directory is missing; refusing to create a new empty cluster during Repair.'
        }
        $script:clusterSecrets = (Unprotect-Text $adminSecretPath) | ConvertFrom-Json
        if ([string]::IsNullOrWhiteSpace($script:clusterSecrets.SuperuserPassword)) { throw 'The protected PostgreSQL maintenance secret bundle is invalid.' }
        if ([string]$state.Status -eq 'provisioning') {
            $script:freshInstallAttempt = $true
            # State proves this PostgreSQL child directory is the interrupted
            # product provisioning area. Do not claim ownership of the shared
            # Provisioning root when resuming an existing interrupted attempt.
            $script:createdPostgreSqlStateDirectory = $true
            $script:createdPostgreSqlInstallRoot = (Test-Path -LiteralPath $pgInstallRoot)
            $script:createdPostgreSqlDataRoot = (Test-Path -LiteralPath $pgDataRoot)
            $script:createdProtectedConnectionFile = (Test-Path -LiteralPath $ProtectedConnectionFile -PathType Leaf)
            $script:createdIdentityAccessPrivacyHmacKeyFile = (Test-Path -LiteralPath $identityAccessPrivacyHmacKeyFile -PathType Leaf)
            $script:createdMigrationSecretsDirectory = -not (Test-Path -LiteralPath $migrationSecretsDirectory -PathType Container)
        }
        Assert-ProvisioningSqlBundle
        if ($null -eq $state.ProvisionerVersion -and $null -eq $service -and
            -not (Test-Path -LiteralPath $pgDataDirectory -PathType Container)) {
            $state | Add-Member -MemberType NoteProperty -Name ProvisionerVersion -Value 2 -Force
            $state | Add-Member -MemberType NoteProperty -Name ServiceStartName -Value $postgresServiceAccount -Force
            $state | Add-Member -MemberType NoteProperty -Name PostgreSqlFullVersion -Value $expectedPostgreSqlVersion -Force
            $state | Add-Member -MemberType NoteProperty -Name PostgreSqlArchiveSha256 -Value $expectedArchiveSha256 -Force
            Write-State $state
        }
    }
    else {
        if ($null -ne $service -or (Test-Path -LiteralPath $pgDataDirectory)) {
            throw 'An unregistered PostgreSQL service or data directory already exists. Setup will not adopt, overwrite, or reinitialize it.'
        }
        Assert-EmbeddedPostgreSqlArchive
        $state = [ordered]@{
            SchemaVersion = 1
            ProvisionerVersion = 2
            Status = 'provisioning'
            ServiceName = $pgServiceName
            ServiceStartName = $postgresServiceAccount
            InstallRoot = $pgInstallRoot
            DataDirectory = $pgDataDirectory
            Port = Get-FreeLocalPort
            DatabaseName = $databaseName
            RuntimeLogin = $runtimeLogin
            PostgreSqlMajor = 18
            PostgreSqlFullVersion = $expectedPostgreSqlVersion
            PostgreSqlArchiveSha256 = $expectedArchiveSha256
            PostgreSqlSystemIdentifier = $null
            InstallationId = New-InstallationIdV7
            RuntimeIdentityVerifiedAtUtc = $null
            ProvisioningAdminSid = [string](Get-CurrentAdminSid)
            CreatedAtUtc = [DateTime]::UtcNow.ToString('o')
        }
        $script:clusterSecrets = [ordered]@{ SuperuserPassword = New-RandomPassword }
        $script:createdProvisioningRoot = $true
        Protect-Text ($script:clusterSecrets | ConvertTo-Json -Compress) $adminSecretPath $false
        Write-State $state
    }

    $installationId = Ensure-InstallationId $state
    # O-46 creates or verifies setup-state.json later, under LocalSystem, after
    # the MDGsmApi service SID exists. PostgreSQL provisioning never creates,
    # replaces, or ACL-rewrites that owner-bootstrap lifecycle file.

    # For Repair/resume these operations are deliberately after state identity
    # and DPAPI secret validation. First install has already passed the
    # no-state/no-existing-path preflight above.
    Set-RestrictedDirectoryAcl $provisioningRoot $false
    Set-RestrictedDirectoryAcl $stateDirectory $false

    if ($null -eq $service) {
        Invoke-InstallPostgreSql
        $service = Get-Service -Name $pgServiceName -ErrorAction Stop
    }
    else {
        Assert-InstalledPostgreSqlBinaries
        $serviceRecord = Get-CimInstance -ClassName Win32_Service -Filter "Name='$pgServiceName'" -ErrorAction Stop
        if (-not [string]::Equals(([string]$serviceRecord.StartName).Trim(), $postgresServiceAccount, [StringComparison]::OrdinalIgnoreCase) -or
            ($serviceRecord.PathName -notmatch [regex]::Escape((Join-Path $pgInstallRoot 'bin\pg_ctl.exe'))) -or
            ($serviceRecord.PathName -notmatch [regex]::Escape($pgDataDirectory))) {
            throw 'The existing PostgreSQL service is not bound to the exact product binaries/data directory and LocalService identity.'
        }
        Set-RestrictedDirectoryAcl $pgInstallRoot $false $true
        Set-PostgresDataRootAcl
        Ensure-PostgreSqlClusterInitialized
    }
    if ($service.Status -ne 'Running') { Start-Service -Name $pgServiceName }
    Wait-PostgresReady

    if (-not (Test-Path -LiteralPath $psqlPath -PathType Leaf)) {
        throw 'The PostgreSQL 18 psql client is missing from the managed installation.'
    }
    Test-ManagedCluster $script:clusterSecrets.SuperuserPassword

    $dbExists = Get-DatabaseExists $script:clusterSecrets.SuperuserPassword
    if (-not $dbExists) {
        if ($state.Status -eq 'ready') {
            throw 'The product database is missing from a completed installation; Repair will not recreate it silently.'
        }
        $createDatabaseSql = Get-ProvisioningSql '0000-create-database.sql'
        Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword $createDatabaseSql | Out-Null
    }

    $connectionString = $null
    $apiPassword = $null
    if (Test-Path -LiteralPath $ProtectedConnectionFile -PathType Leaf) {
        $connectionString = Unprotect-Text $ProtectedConnectionFile
        $apiPassword = Test-ApiConnectionString $connectionString
    }
    else {
        if (Get-RoleExists $runtimeLogin $script:clusterSecrets.SuperuserPassword) {
            throw 'The API LOGIN exists but its protected connection credential is missing; Setup will not rotate or reset it.'
        }
        $apiPassword = New-RandomPassword
        $connectionString = "Host=127.0.0.1;Port=$($state.Port);Database=mdgsm;Username=mdgsm_api_runtime;Password=$apiPassword;Timeout=15;Command Timeout=30;Pooling=true"
        # The fresh-install preflight proved this file did not exist. Mark it
        # owned before CreateNew/ACL so rollback also removes a partial write.
        $script:createdProtectedConnectionFile = $true
        Protect-Text $connectionString $ProtectedConnectionFile $true
    }

    if (Test-Path -LiteralPath $identityAccessPrivacyHmacKeyFile -PathType Leaf) {
        # Existing HMAC identities are immutable. Verify DPAPI, exact 256-bit
        # material, original Setup owner, and service-read-only ACL on every
        # Repair/resume; never silently replace a lost or malformed key.
        Assert-IdentityAccessPrivacyHmacKeyFile $identityAccessPrivacyHmacKeyFile ([string]$state.ProvisioningAdminSid)
        Write-Host 'PASS: existing IdentityAccess privacy HMAC key decrypted and its exact service-read-only ACL verified; no rotation performed.'
    }
    else {
        New-IdentityAccessPrivacyHmacKeyFile $identityAccessPrivacyHmacKeyFile ([string]$state.ProvisioningAdminSid)
        Write-Host 'PASS: independent 256-bit IdentityAccess privacy HMAC key was created once, DPAPI-protected and ACL-restricted for MDGsmApi.'
    }

    $runtimeExists = Get-RoleExists $runtimeLogin $script:clusterSecrets.SuperuserPassword
    if (-not $runtimeExists) {
        if ($state.Status -eq 'ready') {
            throw 'The API LOGIN is missing from a completed installation; Repair will not silently recreate it.'
        }
        if (-not (Get-RoleExists $runtimeGroup $script:clusterSecrets.SuperuserPassword)) {
            $createRuntimeGroupSql = Get-ProvisioningSql '0001-create-runtime-group.sql'
            Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword $createRuntimeGroupSql | Out-Null
        }
        $createApiLoginSql = Get-ProvisioningSql '0002-create-api-login.sql' @{
            '__MDGSM_API_PASSWORD_SQL_LITERAL__' = (ConvertTo-SqlLiteral $apiPassword)
        }
        Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword $createApiLoginSql | Out-Null
    }
    else {
        $roleAttributes = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "SELECT (rolcanlogin AND NOT rolsuper AND NOT rolcreatedb AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls AND rolinherit)::text FROM pg_roles WHERE rolname = 'mdgsm_api_runtime';"
        if ($roleAttributes -ne 'true') { throw 'The existing API LOGIN has unexpected PostgreSQL role attributes.' }
        if (-not (Get-RoleExists $runtimeGroup $script:clusterSecrets.SuperuserPassword)) {
            throw 'The existing API LOGIN has no approved mdgsm_runtime group role; Repair will not broaden or recreate role policy.'
        }
    }

    $groupAttributes = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "SELECT (NOT rolcanlogin AND NOT rolsuper AND NOT rolcreatedb AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls AND NOT rolinherit)::text FROM pg_roles WHERE rolname = 'mdgsm_runtime';"
    if ($groupAttributes -ne 'true') { throw 'The mdgsm_runtime group role has unexpected PostgreSQL role attributes.' }

    # The normal API role edge remains unchanged. O-46 optionally adds exactly one
    # non-inheriting SET-only membership after the separately authorized local DBA
    # operation. The installer never creates that edge or any O-46 principal/schema.
    $membershipQuery = @"
SELECT CASE
    WHEN count(*) = 0 THEN 'missing'
    WHEN count(*) = 1
         AND count(*) FILTER (WHERE parent.rolname='mdgsm_runtime'
                              AND m.inherit_option AND NOT m.set_option AND NOT m.admin_option) = 1
        THEN 'base-only'
    WHEN count(*) = 2
         AND count(*) FILTER (WHERE parent.rolname='mdgsm_runtime'
                              AND m.inherit_option AND NOT m.set_option AND NOT m.admin_option) = 1
         AND count(*) FILTER (WHERE parent.rolname='mdgsm_bootstrap_executor'
                              AND NOT m.inherit_option AND m.set_option AND NOT m.admin_option) = 1
        THEN 'base-plus-o46'
    ELSE 'invalid'
END
FROM pg_catalog.pg_auth_members m
JOIN pg_catalog.pg_roles parent ON parent.oid=m.roleid
JOIN pg_catalog.pg_roles member ON member.oid=m.member
WHERE member.rolname='mdgsm_api_runtime';
"@
    $membership = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword $membershipQuery
    if ($membership -eq 'missing') {
        Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "GRANT mdgsm_runtime TO mdgsm_api_runtime WITH INHERIT TRUE, SET FALSE, ADMIN FALSE;" | Out-Null
        $membership = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword $membershipQuery
    }
    if ($membership -notin @('base-only', 'base-plus-o46')) {
        throw 'The API LOGIN role-membership graph is not one of the two explicitly accepted states; Repair will not add, remove, or repair any unexpected role edge.'
    }

    $runtimeGroupMembershipCount = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "SELECT count(*)::text FROM pg_catalog.pg_auth_members m JOIN pg_catalog.pg_roles member ON member.oid=m.member WHERE member.rolname='mdgsm_runtime';"
    if ($runtimeGroupMembershipCount -ne '0') {
        throw 'The mdgsm_runtime group role has unexpected parent-role memberships; runtime transitive capabilities are not accepted.'
    }

    $apiLoginInboundMembershipCount = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "SELECT count(*)::text FROM pg_catalog.pg_auth_members m JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid WHERE granted.rolname='mdgsm_api_runtime';"
    if ($apiLoginInboundMembershipCount -ne '0') {
        throw 'Another PostgreSQL role has been granted mdgsm_api_runtime; API LOGIN privileges must not be inherited or SET by other roles.'
    }

    $runtimeGroupUnexpectedMemberCount = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "SELECT count(*)::text FROM pg_catalog.pg_auth_members m JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid JOIN pg_catalog.pg_roles member ON member.oid=m.member WHERE granted.rolname='mdgsm_runtime' AND member.rolname <> 'mdgsm_api_runtime';"
    if ($runtimeGroupUnexpectedMemberCount -ne '0') {
        throw 'The mdgsm_runtime group role has unexpected member roles; mdgsm_api_runtime must be its only member.'
    }

    $o46ExecutorExists = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "SELECT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')::text;"
    $o46FunctionOwnerExists = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "SELECT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner')::text;"
    $o46SchemaExists = Invoke-Psql 'mdgsm' 'postgres' $script:clusterSecrets.SuperuserPassword "SELECT EXISTS (SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap')::text;"
    $o46FunctionOwnerMemberCount = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "SELECT count(*)::text FROM pg_catalog.pg_auth_members m JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid WHERE granted.rolname='mdgsm_identity_bootstrap_fn_owner';"
    if ($o46FunctionOwnerMemberCount -ne '0') {
        throw 'The O-46 function-owner role has an unexpected member; central provisioning and Repair are blocked.'
    }

    if ($o46ExecutorExists -eq 'false' -and $o46FunctionOwnerExists -eq 'false' -and
        $o46SchemaExists -eq 'false') {
        if ($membership -ne 'base-only') {
            throw 'An O-46 membership exists without its approved O-46 roles and schema; partial state is blocked.'
        }
    }
    elseif ($o46ExecutorExists -eq 'true' -and $o46FunctionOwnerExists -eq 'true' -and
        $o46SchemaExists -eq 'true') {
        if ($membership -ne 'base-plus-o46') {
            throw 'O-46 roles/schema exist without the exact SET-only API membership; partial state is blocked.'
        }

        $o46ExecutorAttributes = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "SELECT (NOT rolcanlogin AND NOT rolsuper AND NOT rolcreatedb AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls AND NOT rolinherit)::text FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor';"
        $o46FunctionOwnerAttributes = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "SELECT (NOT rolcanlogin AND NOT rolsuper AND NOT rolcreatedb AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls AND NOT rolinherit)::text FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner';"
        if ($o46ExecutorAttributes -ne 'true' -or $o46FunctionOwnerAttributes -ne 'true') {
            throw 'O-46 NOLOGIN role attributes have drifted; installer Repair will not modify them.'
        }

        $o46SchemaContract = Invoke-Psql 'mdgsm' 'postgres' $script:clusterSecrets.SuperuserPassword @"
SELECT (
    pg_catalog.pg_get_userbyid(n.nspowner)='mdgsm_identity_bootstrap_fn_owner'
    AND pg_catalog.has_schema_privilege('mdgsm_bootstrap_executor', n.oid, 'USAGE')
    AND NOT pg_catalog.has_schema_privilege('mdgsm_bootstrap_executor', n.oid, 'CREATE')
    AND NOT pg_catalog.has_schema_privilege('mdgsm_api_runtime', n.oid, 'USAGE')
    AND NOT pg_catalog.has_schema_privilege('mdgsm_runtime', n.oid, 'USAGE')
    AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r
        WHERE r.rolname='migration_runner'
          AND pg_catalog.has_schema_privilege(r.oid, n.oid, 'USAGE')
    )
    AND NOT EXISTS (
        SELECT 1
        FROM pg_catalog.aclexplode(
            COALESCE(n.nspacl, pg_catalog.acldefault('n', n.nspowner))
        ) a
        WHERE a.grantee=0
           OR (a.grantee <> n.nspowner
               AND a.grantee <> (SELECT oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor'))
           OR (a.grantee=(SELECT oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
               AND (a.privilege_type <> 'USAGE' OR a.is_grantable))
           OR (a.grantee=n.nspowner
               AND (a.privilege_type NOT IN ('USAGE','CREATE') OR a.is_grantable))
    )
)::text
FROM pg_catalog.pg_namespace n
WHERE n.nspname='identity_bootstrap';
"@
        if ($o46SchemaContract -ne 'true') {
            throw 'The identity_bootstrap schema owner/ACL does not match the O-46 v0.6 boundary; installer Repair will not widen or repair it.'
        }

        $o46RoutineContract = Invoke-Psql 'mdgsm' 'postgres' $script:clusterSecrets.SuperuserPassword @"
SELECT CASE
    WHEN count(*)=0 THEN 'none'
    WHEN count(*)=2
         AND count(*) FILTER (
             WHERE p.proname='issue_initial_owner_challenge_v1'
               AND pg_catalog.oidvectortypes(p.proargtypes)='uuid, uuid, uuid, uuid, text, text, bytea, bytea'
         )=1
         AND count(*) FILTER (
             WHERE p.proname='claim_initial_product_owner_v1'
               AND pg_catalog.oidvectortypes(p.proargtypes)='uuid, uuid, uuid, text, text, bytea, uuid, text, text, text, text, bytea'
         )=1
         AND bool_and(pg_catalog.pg_get_userbyid(p.proowner)='mdgsm_identity_bootstrap_fn_owner')
         AND bool_and(p.provolatile='v' AND p.prosecdef)
         AND bool_and('search_path=pg_catalog, pg_temp'=ANY(COALESCE(p.proconfig, ARRAY[]::text[])))
         AND bool_and(NOT pg_catalog.has_function_privilege('mdgsm_api_runtime', p.oid, 'EXECUTE'))
         AND bool_and(pg_catalog.has_function_privilege('mdgsm_bootstrap_executor', p.oid, 'EXECUTE'))
         AND NOT EXISTS (
             SELECT 1
             FROM pg_catalog.pg_proc x
             JOIN pg_catalog.pg_namespace xn ON xn.oid=x.pronamespace
             CROSS JOIN LATERAL pg_catalog.aclexplode(
                 COALESCE(x.proacl, pg_catalog.acldefault('f', x.proowner))
             ) a
             WHERE xn.nspname='identity_bootstrap'
               AND a.grantee=0 AND a.privilege_type='EXECUTE'
         )
    THEN 'exact'
    ELSE 'invalid'
END
FROM pg_catalog.pg_proc p
JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
WHERE n.nspname='identity_bootstrap';
"@
        if ($o46RoutineContract -notin @('none', 'exact')) {
            throw 'The identity_bootstrap function set or its SECURITY DEFINER/EXECUTE contract is invalid; Repair will not alter routine ownership or ACLs.'
        }
    }
    else {
        throw 'O-46 roles/schema are only partially provisioned; installer Repair is fail-closed and will not complete or repair the DBA operation.'
    }

    if (-not $SkipApplicationMigrations) {
        $migrationArguments = @{
            Port = [int]$state.Port
            ClusterAdminSecretPath = $adminSecretPath
            OperationsSqlDirectory = $OperationsSqlDirectory
            DatabaseMigratorPath = $DatabaseMigratorPath
            MigrationSecretPath = $migrationSecretPath
        }
        if ($script:freshInstallAttempt) { $migrationArguments['IsFreshInstall'] = $true }
        $migrationStageOutput = @(& $ApplicationMigrationScriptPath @migrationArguments)
        foreach ($migrationLine in $migrationStageOutput) { Write-Host ('Application migration stage: ' + [string]$migrationLine) }
        $migrationVerifiedAtUtc = [DateTime]::UtcNow.ToString('o')
        if ($state -is [System.Collections.IDictionary]) {
            $state['ApplicationMigrationCount'] = 24
            $state['ApplicationMigrationMaxVersion'] = 32
            $state['ApplicationMigrationsVerifiedAtUtc'] = $migrationVerifiedAtUtc
        } else {
            $state | Add-Member -MemberType NoteProperty -Name ApplicationMigrationCount -Value 21 -Force
            $state | Add-Member -MemberType NoteProperty -Name ApplicationMigrationMaxVersion -Value 31 -Force
            $state | Add-Member -MemberType NoteProperty -Name ApplicationMigrationsVerifiedAtUtc -Value $migrationVerifiedAtUtc -Force
        }
    } else {
        Write-Host 'Application migrations intentionally skipped for the isolated PostgreSQL maintenance-host proof.'
    }

    $grantConnectSql = Get-ProvisioningSql '0003-grant-connect.sql'
    Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword $grantConnectSql | Out-Null

    $apiIdentity = Invoke-Psql 'mdgsm' 'mdgsm_api_runtime' $apiPassword "SELECT session_user || '|' || current_user || '|' || current_database() || '|' || (current_setting('server_version_num')::integer / 10000)::text || '|' || host(inet_server_addr());"
    $expectedApiIdentity = 'mdgsm_api_runtime|mdgsm_api_runtime|mdgsm|18|127.0.0.1'
    if ($apiIdentity -cne $expectedApiIdentity) {
        throw ("The generated API LOGIN identity proof did not match. Actual safe identity tuple: [{0}]. Expected: [{1}]." -f $apiIdentity, $expectedApiIdentity)
    }

    $state.Status = 'ready'
    $state.RuntimeIdentityVerifiedAtUtc = [DateTime]::UtcNow.ToString('o')
    Write-State $state
    Write-Host 'PASS: managed PostgreSQL 18.7 verified; mdgsm database and least-privilege API LOGIN provisioned; database and independent IdentityAccess privacy HMAC secrets DPAPI-protected and ACL-restricted.'
    $script:freshInstallAttempt = $false
    if (-not $SkipApplicationMigrations) {
        Write-Host 'Application migrations 0001-0032 and restricted IdentityAccess/Organization/Accounting/AuditSecurity delivery ACLs are applied and verified.'
    }
}
catch {
    $failure = $_
    $rollbackMessage = $null
    if ($script:freshInstallAttempt) {
        try { Invoke-FreshPostgreSqlProvisioningRollback | ForEach-Object { Write-Output ([string]$_) } }
        catch { $rollbackMessage = [string]$_.Exception.Message; Write-Output ('PROVISIONING ROLLBACK WARNING: ' + $rollbackMessage) }
    }
    $safeMessage = [string]$failure.Exception.Message
    if (-not [string]::IsNullOrWhiteSpace($rollbackMessage)) { $safeMessage += ' Rollback warning: ' + $rollbackMessage }
    $secretValues = @()
    if ($null -ne $script:clusterSecrets) { $secretValues += [string]$script:clusterSecrets.SuperuserPassword }
    if (-not [string]::IsNullOrWhiteSpace([string]$apiPassword)) {
        $secretValues += [string]$apiPassword
    }
    if (-not [string]::IsNullOrWhiteSpace([string]$encoded)) {
        $secretValues += [string]$encoded
    }
    foreach ($secretValue in $secretValues) {
        if (-not [string]::IsNullOrWhiteSpace($secretValue)) {
            $safeMessage = $safeMessage.Replace($secretValue, '[REDACTED]')
        }
    }
    $safeMessage = $safeMessage -replace '(?i)(password|pwd)\s*=\s*[^;,\s]+', '$1=[REDACTED]'
    $safeMessage = $safeMessage -replace '(?i)PGPASSWORD\s*=\s*[^;,\s]+', 'PGPASSWORD=[REDACTED]'
    Write-Output ('PROVISIONING FAILURE: {0}: {1}' -f $failure.Exception.GetType().Name, $safeMessage)
    throw [System.InvalidOperationException]::new("Central PostgreSQL provisioning failed: $safeMessage")
}
finally {
    $script:clusterSecrets = $null
    $apiPassword = $null
    $connectionString = $null
    $encoded = $null
    if ($null -ne $env:PGPASSWORD) { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue }
}
