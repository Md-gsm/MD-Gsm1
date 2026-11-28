[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string] $InstallDirectory,
    [string] $ProtectedConnectionFile = (Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi')
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Security -ErrorAction Stop
$pgServiceName = 'MDGsmPostgreSQL18'
$pgInstallRoot = Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18'
$pgDataRoot = Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18'
$pgDataDirectory = Join-Path $pgDataRoot 'data'
$provisioningRoot = Join-Path $env:ProgramData 'MD-Gsm\Provisioning'
$stateDirectory = Join-Path $provisioningRoot 'PostgreSQL'
$statePath = Join-Path $stateDirectory 'cluster-state.json'
$adminSecretPath = Join-Path $stateDirectory 'cluster-admin.dpapi'
$installerUrl = 'https://get.enterprisedb.com/postgresql/postgresql-18.6-5-windows-x64.exe'
$expectedInstallerSha256 = '227e2bc08091b4c2b8338c7d61b11d057f895711480b006f90bfcfcd2410a58a'
$databaseName = 'mdgsm'
$runtimeLogin = 'mdgsm_api_runtime'
$runtimeGroup = 'mdgsm_runtime'
$apiServiceSid = 'NT SERVICE\MDGsmApi'
$psqlPath = Join-Path $pgInstallRoot 'bin\psql.exe'
$pgIsReadyPath = Join-Path $pgInstallRoot 'bin\pg_isready.exe'

function Get-CurrentAdminSid {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Central database provisioning requires an elevated local administrator.'
    }
    return $identity.User
}

function Get-AccountSid([string] $Account) {
    if ([string]::IsNullOrWhiteSpace($Account)) {
        throw 'Account name is empty.'
    }

    $servicePrefix = 'NT SERVICE\'
    if ($Account.StartsWith($servicePrefix, [StringComparison]::OrdinalIgnoreCase)) {
        $serviceName = $Account.Substring($servicePrefix.Length)
        if ([string]::IsNullOrWhiteSpace($serviceName)) {
            throw 'Service account name is empty.'
        }

        $scOutput = & sc.exe showsid $serviceName 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw "Service Control Manager could not resolve service SID for '$serviceName'."
        }

        $outputText = $scOutput -join [Environment]::NewLine
        $sidMatch = [regex]::Match($outputText, 'S-1-5-80-(?:[0-9]+-){4}[0-9]+')
        if (-not $sidMatch.Success) {
            throw "Service Control Manager returned no valid service SID for '$serviceName'."
        }

        return [Security.Principal.SecurityIdentifier]::new($sidMatch.Value)
    }

    if ($Account -eq 'MDGsmPgSvc' -or $Account -match '^(?:\.|[^\\]+)\\MDGsmPgSvc$') {
        $localUser = Get-LocalUser -Name 'MDGsmPgSvc' -ErrorAction Stop
        if ($null -eq $localUser -or $null -eq $localUser.SID) {
            throw 'The managed PostgreSQL local service account could not be resolved to a SID.'
        }
        return [Security.Principal.SecurityIdentifier]::new([string]$localUser.SID)
    }

    return ([Security.Principal.NTAccount]::new($Account)).Translate([Security.Principal.SecurityIdentifier])
}
function Set-RestrictedDirectoryAcl([string] $Path, [bool] $AllowApiService) {
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
    }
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
        $rule = [System.Security.AccessControl.FileSystemAccessRule]::new(
            $serviceSid, [System.Security.AccessControl.FileSystemRights]::Read,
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

function Set-PostgresDataRootAcl {
    $serviceRecord = Get-CimInstance -ClassName Win32_Service -Filter "Name='$pgServiceName'" -ErrorAction SilentlyContinue
    $accountName = if ($null -ne $serviceRecord) { ([string]$serviceRecord.StartName).Trim() } else { '.\MDGsmPgSvc' }
    $allowedServiceAccounts = @('MDGsmPgSvc', '.\MDGsmPgSvc', ("{0}\MDGsmPgSvc" -f $env:COMPUTERNAME))
    $isExpectedServiceAccount = @($allowedServiceAccounts | Where-Object {
        [string]::Equals($_, $accountName, [System.StringComparison]::OrdinalIgnoreCase)
    }).Count -gt 0
    if (-not $isExpectedServiceAccount) {
        throw 'The managed PostgreSQL Windows service is not running under the product-owned local MDGsmPgSvc account; refusing to adopt another service identity.'
    }

    $managedServiceUser = Get-LocalUser -Name 'MDGsmPgSvc' -ErrorAction Stop
    if ($null -eq $managedServiceUser -or -not [bool]$managedServiceUser.Enabled) {
        throw 'The product-managed PostgreSQL service account is missing or disabled.'
    }
    $accountSid = Get-AccountSid $accountName
    if ([string]$accountSid -ne [string]$managedServiceUser.SID) {
        throw 'The PostgreSQL service logon SID does not match the product-managed local service account.'
    }

    $administratorsGroup = Get-LocalGroup -SID ([System.Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')) -ErrorAction Stop
    $administratorMembers = @(Get-LocalGroupMember -Group $administratorsGroup.Name -ErrorAction Stop)
    $isAdministrator = @($administratorMembers | Where-Object {
        $null -ne $_.SID -and [string]$_.SID -eq [string]$managedServiceUser.SID
    }).Count -gt 0
    if ($isAdministrator) {
        throw 'The PostgreSQL service account is a member of local Administrators; refusing to run PostgreSQL with an elevated local identity.'
    }

    if (-not (Test-Path -LiteralPath $pgDataRoot -PathType Container)) {
        New-Item -ItemType Directory -Path $pgDataRoot -Force | Out-Null
    }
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
    $serviceRule = [System.Security.AccessControl.FileSystemAccessRule]::new(
        $accountSid, [System.Security.AccessControl.FileSystemRights]::Modify,
        [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [System.Security.AccessControl.InheritanceFlags]::ObjectInherit,
        [System.Security.AccessControl.PropagationFlags]::None,
        [System.Security.AccessControl.AccessControlType]::Allow)
    $acl.AddAccessRule($serviceRule)
    [System.IO.Directory]::SetAccessControl($pgDataRoot, $acl)
}

function Ensure-PostgresServiceAccount {
    $accountName = 'MDGsmPgSvc'
    $managedDescription = 'MD-Gsm managed PostgreSQL 18 service account'
    $localUser = Get-LocalUser -Name $accountName -ErrorAction SilentlyContinue

    if ($null -ne $localUser) {
        # A newly-created provisioning state is not proof that a pre-existing
        # Windows account belongs to this product. Only a state file that was
        # already present when this invocation began can authorize resuming an
        # interrupted account creation.
        if (-not $script:resumeProvisioning -or $state.Status -ne 'provisioning') {
            throw 'An existing local PostgreSQL service account is not proven to belong to an interrupted MD-Gsm provisioning operation; refusing to modify it.'
        }
        if ([string]$localUser.Description -ne $managedDescription) {
            throw 'The existing local PostgreSQL service account marker does not match; refusing to modify it.'
        }
        if (-not [bool]$localUser.Enabled) {
            throw 'The existing managed PostgreSQL service account is disabled; refusing to enable or modify it during Repair.'
        }

        $administratorsGroup = Get-LocalGroup -SID ([System.Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')) -ErrorAction Stop
        $administratorMembers = @(Get-LocalGroupMember -Group $administratorsGroup.Name -ErrorAction Stop)
        $isAdministrator = @($administratorMembers | Where-Object {
            $null -ne $_.SID -and [string]$_.SID -eq [string]$localUser.SID
        }).Count -gt 0
        if ($isAdministrator) {
            throw 'The existing managed PostgreSQL service account is a member of local Administrators; refusing to reuse or change it.'
        }
    }

    $securePassword = [System.Security.SecureString]::new()
    foreach ($character in $script:clusterSecrets.ServicePassword.ToCharArray()) {
        $securePassword.AppendChar($character)
    }
    $securePassword.MakeReadOnly()
    if ($null -eq $localUser) {
        New-LocalUser -Name $accountName -Password $securePassword -AccountNeverExpires -PasswordNeverExpires -UserMayNotChangePassword -Description $managedDescription | Out-Null
    }
    else {
        # Re-apply the already protected product-generated password only after
        # the interrupted-install state, product marker, enabled state and
        # non-administrator membership have all been verified.
        Set-LocalUser -Name $accountName -Password $securePassword
    }

    $localUser = Get-LocalUser -Name $accountName -ErrorAction Stop
    if ([string]$localUser.Description -ne $managedDescription -or -not [bool]$localUser.Enabled) {
        throw 'The managed PostgreSQL service account failed its post-provisioning identity checks.'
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
    for ($candidate = 5432; $candidate -le 5500; $candidate++) {
        $listener = Get-NetTCPConnection -LocalPort $candidate -State Listen -ErrorAction SilentlyContinue
        if (-not $listener) { return $candidate }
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
    if ($version -notmatch '^18\.') { throw 'The managed PostgreSQL service is not major version 18.' }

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

function Invoke-InstallPostgreSql {
    $downloadRoot = Join-Path $provisioningRoot 'download'
    Set-RestrictedDirectoryAcl $downloadRoot $false
    $installerPath = Join-Path $downloadRoot 'postgresql-18.6-5-windows-x64.exe'
    Write-Host 'Downloading the pinned PostgreSQL 18.6-5 installer and verifying its SHA-256...'
    Invoke-WebRequest -Uri $installerUrl -OutFile $installerPath -UseBasicParsing
    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    try {
        $installerStream = [System.IO.File]::OpenRead($installerPath)
        try {
            $actualHash = [System.BitConverter]::ToString(
                $sha256.ComputeHash($installerStream)).Replace('-', '').ToLowerInvariant()
        }
        finally {
            $installerStream.Dispose()
        }
    }
    finally {
        $sha256.Dispose()
    }
    if ($actualHash -ne $expectedInstallerSha256) {
        Remove-Item -LiteralPath $installerPath -Force -ErrorAction SilentlyContinue
        throw 'The PostgreSQL installer checksum did not match the approved SHA-256.'
    }

    $optionFile = Join-Path $provisioningRoot 'postgresql-installer-options.txt'
    $options = @(
        'mode=unattended',
        'unattendedmodeui=none',
        'superaccount=postgres',
        "superpassword=$($script:clusterSecrets.SuperuserPassword)",
        'serviceaccount=MDGsmPgSvc',
        "servicepassword=$($script:clusterSecrets.ServicePassword)",
        "serverport=$($state.Port)",
        "prefix=$pgInstallRoot",
        "datadir=$pgDataDirectory",
        "servicename=$pgServiceName",
        'enable-components=server,commandlinetools',
        'enable_acledit=1'
    )
    Write-RestrictedTextFile $optionFile ($options -join [Environment]::NewLine)
    try {
        $process = Start-Process -FilePath $installerPath -ArgumentList @('--mode', 'unattended', '--unattendedmodeui', 'none', '--optionfile', $optionFile) -Wait -PassThru -NoNewWindow
        if ($process.ExitCode -ne 0) {
            throw "The verified PostgreSQL installer failed with exit code $($process.ExitCode)."
        }
    }
    finally {
        Remove-Item -LiteralPath $optionFile -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $installerPath -Force -ErrorAction SilentlyContinue
    }
}

try {
    $null = Get-CurrentAdminSid
    $service = Get-Service -Name $pgServiceName -ErrorAction SilentlyContinue
    # Determine resume authority before touching any existing product path or ACL.
    # An installer-created state file must never authorize taking over an
    # unrelated pre-existing account, binary directory, or data directory.
    $script:resumeProvisioning = Test-Path -LiteralPath $statePath -PathType Leaf

    if (-not $script:resumeProvisioning) {
        $existingServiceAccount = Get-LocalUser -Name 'MDGsmPgSvc' -ErrorAction SilentlyContinue
        if ($null -ne $existingServiceAccount) {
            throw 'A local MDGsmPgSvc account already exists without a pre-existing product provisioning state; refusing to modify it.'
        }
        $unregisteredPaths = @($provisioningRoot, $pgDataRoot, $pgInstallRoot) |
            Where-Object { Test-Path -LiteralPath $_ }
        if ($null -ne $service -or $unregisteredPaths.Count -gt 0) {
            throw 'Unregistered PostgreSQL service or product provisioning path already exists without a valid state file; refusing to adopt, modify, overwrite or reinitialize it.'
        }
    }

    Set-RestrictedDirectoryAcl $provisioningRoot $false
    Set-RestrictedDirectoryAcl $stateDirectory $false
    if (-not (Test-Path -LiteralPath $pgDataRoot -PathType Container)) {
        New-Item -ItemType Directory -Path $pgDataRoot -Force | Out-Null
    }

    if ($script:resumeProvisioning) {
        $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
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
                throw 'The managed PostgreSQL service is missing while its data directory exists. Setup will preserve the cluster and will not reinitialize it.'
            }
            if ($state.Status -eq 'ready') {
                throw 'The PostgreSQL service is missing from a completed installation; Repair will not recreate it automatically.'
            }
        }
        elseif (-not (Test-Path -LiteralPath $pgDataDirectory -PathType Container)) {
            throw 'The managed PostgreSQL data directory is missing; refusing to create a new empty cluster during Repair.'
        }
        $script:clusterSecrets = (Unprotect-Text $adminSecretPath) | ConvertFrom-Json
        if ([string]::IsNullOrWhiteSpace($script:clusterSecrets.SuperuserPassword) -or [string]::IsNullOrWhiteSpace($script:clusterSecrets.ServicePassword)) {
            throw 'The protected PostgreSQL maintenance secret bundle is invalid.'
        }
    }
    else {
        if ($null -ne $service -or (Test-Path -LiteralPath $pgDataDirectory)) {
            throw 'An unregistered PostgreSQL 18 service or data directory already exists. Setup will not adopt, overwrite, or reinitialize it.'
        }
        $state = [ordered]@{
            SchemaVersion = 1
            Status = 'provisioning'
            ServiceName = $pgServiceName
            InstallRoot = $pgInstallRoot
            DataDirectory = $pgDataDirectory
            Port = Get-FreeLocalPort
            DatabaseName = $databaseName
            RuntimeLogin = $runtimeLogin
            PostgreSqlMajor = 18
            ProvisioningAdminSid = [string](Get-CurrentAdminSid)
            CreatedAtUtc = [DateTime]::UtcNow.ToString('o')
        }
        $script:clusterSecrets = [ordered]@{
            SuperuserPassword = New-RandomPassword
            ServicePassword = New-RandomPassword
        }
        Protect-Text ($script:clusterSecrets | ConvertTo-Json -Compress) $adminSecretPath $false
        Write-State $state
    }

    if ($null -eq $service) {
        Ensure-PostgresServiceAccount
        Set-PostgresDataRootAcl
        Invoke-InstallPostgreSql
        $service = Get-Service -Name $pgServiceName -ErrorAction Stop
    }
    Set-PostgresDataRootAcl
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
        Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword 'CREATE DATABASE mdgsm OWNER postgres;'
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
        Protect-Text $connectionString $ProtectedConnectionFile $true
    }

    $runtimeExists = Get-RoleExists $runtimeLogin $script:clusterSecrets.SuperuserPassword
    if (-not $runtimeExists) {
        if ($state.Status -eq 'ready') {
            throw 'The API LOGIN is missing from a completed installation; Repair will not silently recreate it.'
        }
        if (-not (Get-RoleExists $runtimeGroup $script:clusterSecrets.SuperuserPassword)) {
            Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "CREATE ROLE mdgsm_runtime NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;" | Out-Null
        }
        $sql = "CREATE ROLE mdgsm_api_runtime LOGIN PASSWORD '$apiPassword' NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS INHERIT;"
        Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword $sql | Out-Null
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

    # Create the membership only when absent. Existing correct membership is
    # already provisioned; repeating GRANT only produces a PostgreSQL NOTICE.
    # An existing membership with unexpected options is rejected fail-closed.
    $membershipQuery = "SELECT CASE WHEN count(*) = 0 THEN 'missing' WHEN bool_and(m.inherit_option AND NOT m.set_option AND NOT m.admin_option) THEN 'true' ELSE 'invalid' END FROM pg_auth_members m JOIN pg_roles parent ON parent.oid=m.roleid JOIN pg_roles member ON member.oid=m.member WHERE parent.rolname='mdgsm_runtime' AND member.rolname='mdgsm_api_runtime';"
    $membership = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword $membershipQuery
    if ($membership -eq 'missing') {
        Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "GRANT mdgsm_runtime TO mdgsm_api_runtime WITH INHERIT TRUE, SET FALSE, ADMIN FALSE;" | Out-Null
        $membership = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword $membershipQuery
    }
    if ($membership -ne 'true') {
        throw 'The API LOGIN membership is missing or has options outside the approved least-privilege runtime policy.'
    }

    Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "GRANT CONNECT ON DATABASE mdgsm TO mdgsm_api_runtime;" | Out-Null

    $apiIdentity = Invoke-Psql 'mdgsm' 'mdgsm_api_runtime' $apiPassword "SELECT session_user || '|' || current_user || '|' || current_database() || '|' || (current_setting('server_version_num')::integer / 10000)::text || '|' || host(inet_server_addr());"
    $expectedApiIdentity = 'mdgsm_api_runtime|mdgsm_api_runtime|mdgsm|18|127.0.0.1'
    if ($apiIdentity -cne $expectedApiIdentity) {
        throw ("The generated API LOGIN identity proof did not match. Actual safe identity tuple: [{0}]. Expected: [{1}]." -f $apiIdentity, $expectedApiIdentity)
    }

    $state.Status = 'ready'
    $state.RuntimeIdentityVerifiedAtUtc = [DateTime]::UtcNow.ToString('o')
    Write-State $state
    Write-Host 'PASS: managed PostgreSQL 18 verified; mdgsm database and least-privilege API LOGIN provisioned; connection secret DPAPI-protected and ACL-restricted.'
    Write-Host 'No application schema migrations were executed.'
}
catch {
    $failure = $_
    $safeMessage = [string]$failure.Exception.Message
    $secretValues = @()
    if ($null -ne $script:clusterSecrets) {
        $secretValues += [string]$script:clusterSecrets.SuperuserPassword
        $secretValues += [string]$script:clusterSecrets.ServicePassword
    }
    if (-not [string]::IsNullOrWhiteSpace([string]$apiPassword)) {
        $secretValues += [string]$apiPassword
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
    if ($null -ne $env:PGPASSWORD) { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue }
}
) {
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

function Invoke-InstallPostgreSql {
    $downloadRoot = Join-Path $provisioningRoot 'download'
    Set-RestrictedDirectoryAcl $downloadRoot $false
    $installerPath = Join-Path $downloadRoot 'postgresql-18.6-5-windows-x64.exe'
    Write-Host 'Downloading the pinned PostgreSQL 18.6-5 installer and verifying its SHA-256...'
    Invoke-WebRequest -Uri $installerUrl -OutFile $installerPath -UseBasicParsing
    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    try {
        $installerStream = [System.IO.File]::OpenRead($installerPath)
        try {
            $actualHash = [System.BitConverter]::ToString(
                $sha256.ComputeHash($installerStream)).Replace('-', '').ToLowerInvariant()
        }
        finally {
            $installerStream.Dispose()
        }
    }
    finally {
        $sha256.Dispose()
    }
    if ($actualHash -ne $expectedInstallerSha256) {
        Remove-Item -LiteralPath $installerPath -Force -ErrorAction SilentlyContinue
        throw 'The PostgreSQL installer checksum did not match the approved SHA-256.'
    }

    $optionFile = Join-Path $provisioningRoot 'postgresql-installer-options.txt'
    $options = @(
        'mode=unattended',
        'unattendedmodeui=none',
        'superaccount=postgres',
        "superpassword=$($script:clusterSecrets.SuperuserPassword)",
        'serviceaccount=MDGsmPgSvc',
        "servicepassword=$($script:clusterSecrets.ServicePassword)",
        "serverport=$($state.Port)",
        "prefix=$pgInstallRoot",
        "datadir=$pgDataDirectory",
        "servicename=$pgServiceName",
        'enable-components=server,commandlinetools',
        'enable_acledit=1'
    )
    Write-RestrictedTextFile $optionFile ($options -join [Environment]::NewLine)
    try {
        $process = Start-Process -FilePath $installerPath -ArgumentList @('--mode', 'unattended', '--unattendedmodeui', 'none', '--optionfile', $optionFile) -Wait -PassThru -NoNewWindow
        if ($process.ExitCode -ne 0) {
            throw "The verified PostgreSQL installer failed with exit code $($process.ExitCode)."
        }
    }
    finally {
        Remove-Item -LiteralPath $optionFile -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $installerPath -Force -ErrorAction SilentlyContinue
    }
}

try {
    $null = Get-CurrentAdminSid
    Set-RestrictedDirectoryAcl $provisioningRoot $false
    Set-RestrictedDirectoryAcl $stateDirectory $false
    if (-not (Test-Path -LiteralPath $pgDataRoot -PathType Container)) {
        New-Item -ItemType Directory -Path $pgDataRoot -Force | Out-Null
    }
    $service = Get-Service -Name $pgServiceName -ErrorAction SilentlyContinue
    # Capture this before creating any state. A state file created by this run
    # cannot authorize takeover of a Windows account that pre-dated provisioning.
    $script:resumeProvisioning = Test-Path -LiteralPath $statePath -PathType Leaf

    if ($script:resumeProvisioning) {
        $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        if ($state.SchemaVersion -ne 1 -or $state.ServiceName -ne $pgServiceName -or $state.DatabaseName -ne $databaseName -or $state.RuntimeLogin -ne $runtimeLogin) {
            throw 'The existing PostgreSQL installation state is invalid or does not match this product.'
        }
        if ($null -eq $service) {
            if (Test-Path -LiteralPath $pgDataDirectory -PathType Container) {
                throw 'The managed PostgreSQL service is missing while its data directory exists. Setup will preserve the cluster and will not reinitialize it.'
            }
            if ($state.Status -eq 'ready') {
                throw 'The PostgreSQL service is missing from a completed installation; Repair will not recreate it automatically.'
            }
        }
        elseif (-not (Test-Path -LiteralPath $pgDataDirectory -PathType Container)) {
            throw 'The managed PostgreSQL data directory is missing; refusing to create a new empty cluster during Repair.'
        }
        $script:clusterSecrets = (Unprotect-Text $adminSecretPath) | ConvertFrom-Json
        if ([string]::IsNullOrWhiteSpace($script:clusterSecrets.SuperuserPassword) -or [string]::IsNullOrWhiteSpace($script:clusterSecrets.ServicePassword)) {
            throw 'The protected PostgreSQL maintenance secret bundle is invalid.'
        }
    }
    else {
        if ($null -ne $service -or (Test-Path -LiteralPath $pgDataDirectory)) {
            throw 'An unregistered PostgreSQL 18 service or data directory already exists. Setup will not adopt, overwrite, or reinitialize it.'
        }
        $state = [ordered]@{
            SchemaVersion = 1
            Status = 'provisioning'
            ServiceName = $pgServiceName
            InstallRoot = $pgInstallRoot
            DataDirectory = $pgDataDirectory
            Port = Get-FreeLocalPort
            DatabaseName = $databaseName
            RuntimeLogin = $runtimeLogin
            PostgreSqlMajor = 18
            CreatedAtUtc = [DateTime]::UtcNow.ToString('o')
        }
        $script:clusterSecrets = [ordered]@{
            SuperuserPassword = New-RandomPassword
            ServicePassword = New-RandomPassword
        }
        Protect-Text ($script:clusterSecrets | ConvertTo-Json -Compress) $adminSecretPath $false
        Write-State $state
    }

    if ($null -eq $service) {
        Ensure-PostgresServiceAccount
        Set-PostgresDataRootAcl
        Invoke-InstallPostgreSql
        $service = Get-Service -Name $pgServiceName -ErrorAction Stop
    }
    Set-PostgresDataRootAcl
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
        Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword 'CREATE DATABASE mdgsm OWNER postgres;'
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
        Protect-Text $connectionString $ProtectedConnectionFile $true
    }

    $runtimeExists = Get-RoleExists $runtimeLogin $script:clusterSecrets.SuperuserPassword
    if (-not $runtimeExists) {
        if ($state.Status -eq 'ready') {
            throw 'The API LOGIN is missing from a completed installation; Repair will not silently recreate it.'
        }
        if (-not (Get-RoleExists $runtimeGroup $script:clusterSecrets.SuperuserPassword)) {
            Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "CREATE ROLE mdgsm_runtime NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;" | Out-Null
        }
        $sql = "CREATE ROLE mdgsm_api_runtime LOGIN PASSWORD '$apiPassword' NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS INHERIT;"
        Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword $sql | Out-Null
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

    # Create the membership only when absent. Existing correct membership is
    # already provisioned; repeating GRANT only produces a PostgreSQL NOTICE.
    # An existing membership with unexpected options is rejected fail-closed.
    $membershipQuery = "SELECT CASE WHEN count(*) = 0 THEN 'missing' WHEN bool_and(m.inherit_option AND NOT m.set_option AND NOT m.admin_option) THEN 'true' ELSE 'invalid' END FROM pg_auth_members m JOIN pg_roles parent ON parent.oid=m.roleid JOIN pg_roles member ON member.oid=m.member WHERE parent.rolname='mdgsm_runtime' AND member.rolname='mdgsm_api_runtime';"
    $membership = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword $membershipQuery
    if ($membership -eq 'missing') {
        Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "GRANT mdgsm_runtime TO mdgsm_api_runtime WITH INHERIT TRUE, SET FALSE, ADMIN FALSE;" | Out-Null
        $membership = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword $membershipQuery
    }
    if ($membership -ne 'true') {
        throw 'The API LOGIN membership is missing or has options outside the approved least-privilege runtime policy.'
    }

    Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "GRANT CONNECT ON DATABASE mdgsm TO mdgsm_api_runtime;" | Out-Null

    $apiIdentity = Invoke-Psql 'mdgsm' 'mdgsm_api_runtime' $apiPassword "SELECT session_user || '|' || current_user || '|' || current_database() || '|' || (current_setting('server_version_num')::integer / 10000)::text || '|' || host(inet_server_addr());"
    $expectedApiIdentity = 'mdgsm_api_runtime|mdgsm_api_runtime|mdgsm|18|127.0.0.1'
    if ($apiIdentity -cne $expectedApiIdentity) {
        throw ("The generated API LOGIN identity proof did not match. Actual safe identity tuple: [{0}]. Expected: [{1}]." -f $apiIdentity, $expectedApiIdentity)
    }

    $state.Status = 'ready'
    $state.RuntimeIdentityVerifiedAtUtc = [DateTime]::UtcNow.ToString('o')
    Write-State $state
    Write-Host 'PASS: managed PostgreSQL 18 verified; mdgsm database and least-privilege API LOGIN provisioned; connection secret DPAPI-protected and ACL-restricted.'
    Write-Host 'No application schema migrations were executed.'
}
catch {
    $failure = $_
    $safeMessage = [string]$failure.Exception.Message
    $secretValues = @()
    if ($null -ne $script:clusterSecrets) {
        $secretValues += [string]$script:clusterSecrets.SuperuserPassword
        $secretValues += [string]$script:clusterSecrets.ServicePassword
    }
    if (-not [string]::IsNullOrWhiteSpace([string]$apiPassword)) {
        $secretValues += [string]$apiPassword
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
    if ($null -ne $env:PGPASSWORD) { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue }
}
) {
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

function Invoke-InstallPostgreSql {
    $downloadRoot = Join-Path $provisioningRoot 'download'
    Set-RestrictedDirectoryAcl $downloadRoot $false
    $installerPath = Join-Path $downloadRoot 'postgresql-18.6-5-windows-x64.exe'
    Write-Host 'Downloading the pinned PostgreSQL 18.6-5 installer and verifying its SHA-256...'
    Invoke-WebRequest -Uri $installerUrl -OutFile $installerPath -UseBasicParsing
    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    try {
        $installerStream = [System.IO.File]::OpenRead($installerPath)
        try {
            $actualHash = [System.BitConverter]::ToString(
                $sha256.ComputeHash($installerStream)).Replace('-', '').ToLowerInvariant()
        }
        finally {
            $installerStream.Dispose()
        }
    }
    finally {
        $sha256.Dispose()
    }
    if ($actualHash -ne $expectedInstallerSha256) {
        Remove-Item -LiteralPath $installerPath -Force -ErrorAction SilentlyContinue
        throw 'The PostgreSQL installer checksum did not match the approved SHA-256.'
    }

    $optionFile = Join-Path $provisioningRoot 'postgresql-installer-options.txt'
    $options = @(
        'mode=unattended',
        'unattendedmodeui=none',
        'superaccount=postgres',
        "superpassword=$($script:clusterSecrets.SuperuserPassword)",
        'serviceaccount=MDGsmPgSvc',
        "servicepassword=$($script:clusterSecrets.ServicePassword)",
        "serverport=$($state.Port)",
        "prefix=$pgInstallRoot",
        "datadir=$pgDataDirectory",
        "servicename=$pgServiceName",
        'enable-components=server,commandlinetools',
        'enable_acledit=1'
    )
    Write-RestrictedTextFile $optionFile ($options -join [Environment]::NewLine)
    try {
        $process = Start-Process -FilePath $installerPath -ArgumentList @('--mode', 'unattended', '--unattendedmodeui', 'none', '--optionfile', $optionFile) -Wait -PassThru -NoNewWindow
        if ($process.ExitCode -ne 0) {
            throw "The verified PostgreSQL installer failed with exit code $($process.ExitCode)."
        }
    }
    finally {
        Remove-Item -LiteralPath $optionFile -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $installerPath -Force -ErrorAction SilentlyContinue
    }
}

try {
    $null = Get-CurrentAdminSid
    $service = Get-Service -Name $pgServiceName -ErrorAction SilentlyContinue
    # Determine resume authority before touching any existing product path or ACL.
    # An installer-created state file must never authorize taking over an
    # unrelated pre-existing account, binary directory, or data directory.
    $script:resumeProvisioning = Test-Path -LiteralPath $statePath -PathType Leaf

    if (-not $script:resumeProvisioning) {
        $existingServiceAccount = Get-LocalUser -Name 'MDGsmPgSvc' -ErrorAction SilentlyContinue
        if ($null -ne $existingServiceAccount) {
            throw 'A local MDGsmPgSvc account already exists without a pre-existing product provisioning state; refusing to modify it.'
        }
        $unregisteredPaths = @($provisioningRoot, $pgDataRoot, $pgInstallRoot) |
            Where-Object { Test-Path -LiteralPath $_ }
        if ($null -ne $service -or $unregisteredPaths.Count -gt 0) {
            throw 'Unregistered PostgreSQL service or product provisioning path already exists without a valid state file; refusing to adopt, modify, overwrite or reinitialize it.'
        }
    }

    Set-RestrictedDirectoryAcl $provisioningRoot $false
    Set-RestrictedDirectoryAcl $stateDirectory $false
    if (-not (Test-Path -LiteralPath $pgDataRoot -PathType Container)) {
        New-Item -ItemType Directory -Path $pgDataRoot -Force | Out-Null
    }

    if ($script:resumeProvisioning) {
        $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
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
                throw 'The managed PostgreSQL service is missing while its data directory exists. Setup will preserve the cluster and will not reinitialize it.'
            }
            if ($state.Status -eq 'ready') {
                throw 'The PostgreSQL service is missing from a completed installation; Repair will not recreate it automatically.'
            }
        }
        elseif (-not (Test-Path -LiteralPath $pgDataDirectory -PathType Container)) {
            throw 'The managed PostgreSQL data directory is missing; refusing to create a new empty cluster during Repair.'
        }
        $script:clusterSecrets = (Unprotect-Text $adminSecretPath) | ConvertFrom-Json
        if ([string]::IsNullOrWhiteSpace($script:clusterSecrets.SuperuserPassword) -or [string]::IsNullOrWhiteSpace($script:clusterSecrets.ServicePassword)) {
            throw 'The protected PostgreSQL maintenance secret bundle is invalid.'
        }
    }
    else {
        if ($null -ne $service -or (Test-Path -LiteralPath $pgDataDirectory)) {
            throw 'An unregistered PostgreSQL 18 service or data directory already exists. Setup will not adopt, overwrite, or reinitialize it.'
        }
        $state = [ordered]@{
            SchemaVersion = 1
            Status = 'provisioning'
            ServiceName = $pgServiceName
            InstallRoot = $pgInstallRoot
            DataDirectory = $pgDataDirectory
            Port = Get-FreeLocalPort
            DatabaseName = $databaseName
            RuntimeLogin = $runtimeLogin
            PostgreSqlMajor = 18
            ProvisioningAdminSid = [string](Get-CurrentAdminSid)
            CreatedAtUtc = [DateTime]::UtcNow.ToString('o')
        }
        $script:clusterSecrets = [ordered]@{
            SuperuserPassword = New-RandomPassword
            ServicePassword = New-RandomPassword
        }
        Protect-Text ($script:clusterSecrets | ConvertTo-Json -Compress) $adminSecretPath $false
        Write-State $state
    }

    if ($null -eq $service) {
        Ensure-PostgresServiceAccount
        Set-PostgresDataRootAcl
        Invoke-InstallPostgreSql
        $service = Get-Service -Name $pgServiceName -ErrorAction Stop
    }
    Set-PostgresDataRootAcl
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
        Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword 'CREATE DATABASE mdgsm OWNER postgres;'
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
        Protect-Text $connectionString $ProtectedConnectionFile $true
    }

    $runtimeExists = Get-RoleExists $runtimeLogin $script:clusterSecrets.SuperuserPassword
    if (-not $runtimeExists) {
        if ($state.Status -eq 'ready') {
            throw 'The API LOGIN is missing from a completed installation; Repair will not silently recreate it.'
        }
        if (-not (Get-RoleExists $runtimeGroup $script:clusterSecrets.SuperuserPassword)) {
            Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "CREATE ROLE mdgsm_runtime NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;" | Out-Null
        }
        $sql = "CREATE ROLE mdgsm_api_runtime LOGIN PASSWORD '$apiPassword' NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS INHERIT;"
        Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword $sql | Out-Null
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

    # Create the membership only when absent. Existing correct membership is
    # already provisioned; repeating GRANT only produces a PostgreSQL NOTICE.
    # An existing membership with unexpected options is rejected fail-closed.
    $membershipQuery = "SELECT CASE WHEN count(*) = 0 THEN 'missing' WHEN bool_and(m.inherit_option AND NOT m.set_option AND NOT m.admin_option) THEN 'true' ELSE 'invalid' END FROM pg_auth_members m JOIN pg_roles parent ON parent.oid=m.roleid JOIN pg_roles member ON member.oid=m.member WHERE parent.rolname='mdgsm_runtime' AND member.rolname='mdgsm_api_runtime';"
    $membership = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword $membershipQuery
    if ($membership -eq 'missing') {
        Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "GRANT mdgsm_runtime TO mdgsm_api_runtime WITH INHERIT TRUE, SET FALSE, ADMIN FALSE;" | Out-Null
        $membership = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword $membershipQuery
    }
    if ($membership -ne 'true') {
        throw 'The API LOGIN membership is missing or has options outside the approved least-privilege runtime policy.'
    }

    Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "GRANT CONNECT ON DATABASE mdgsm TO mdgsm_api_runtime;" | Out-Null

    $apiIdentity = Invoke-Psql 'mdgsm' 'mdgsm_api_runtime' $apiPassword "SELECT session_user || '|' || current_user || '|' || current_database() || '|' || (current_setting('server_version_num')::integer / 10000)::text || '|' || host(inet_server_addr());"
    $expectedApiIdentity = 'mdgsm_api_runtime|mdgsm_api_runtime|mdgsm|18|127.0.0.1'
    if ($apiIdentity -cne $expectedApiIdentity) {
        throw ("The generated API LOGIN identity proof did not match. Actual safe identity tuple: [{0}]. Expected: [{1}]." -f $apiIdentity, $expectedApiIdentity)
    }

    $state.Status = 'ready'
    $state.RuntimeIdentityVerifiedAtUtc = [DateTime]::UtcNow.ToString('o')
    Write-State $state
    Write-Host 'PASS: managed PostgreSQL 18 verified; mdgsm database and least-privilege API LOGIN provisioned; connection secret DPAPI-protected and ACL-restricted.'
    Write-Host 'No application schema migrations were executed.'
}
catch {
    $failure = $_
    $safeMessage = [string]$failure.Exception.Message
    $secretValues = @()
    if ($null -ne $script:clusterSecrets) {
        $secretValues += [string]$script:clusterSecrets.SuperuserPassword
        $secretValues += [string]$script:clusterSecrets.ServicePassword
    }
    if (-not [string]::IsNullOrWhiteSpace([string]$apiPassword)) {
        $secretValues += [string]$apiPassword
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
    if ($null -ne $env:PGPASSWORD) { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue }
}
) {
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

function Invoke-InstallPostgreSql {
    $downloadRoot = Join-Path $provisioningRoot 'download'
    Set-RestrictedDirectoryAcl $downloadRoot $false
    $installerPath = Join-Path $downloadRoot 'postgresql-18.6-5-windows-x64.exe'
    Write-Host 'Downloading the pinned PostgreSQL 18.6-5 installer and verifying its SHA-256...'
    Invoke-WebRequest -Uri $installerUrl -OutFile $installerPath -UseBasicParsing
    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    try {
        $installerStream = [System.IO.File]::OpenRead($installerPath)
        try {
            $actualHash = [System.BitConverter]::ToString(
                $sha256.ComputeHash($installerStream)).Replace('-', '').ToLowerInvariant()
        }
        finally {
            $installerStream.Dispose()
        }
    }
    finally {
        $sha256.Dispose()
    }
    if ($actualHash -ne $expectedInstallerSha256) {
        Remove-Item -LiteralPath $installerPath -Force -ErrorAction SilentlyContinue
        throw 'The PostgreSQL installer checksum did not match the approved SHA-256.'
    }

    $optionFile = Join-Path $provisioningRoot 'postgresql-installer-options.txt'
    $options = @(
        'mode=unattended',
        'unattendedmodeui=none',
        'superaccount=postgres',
        "superpassword=$($script:clusterSecrets.SuperuserPassword)",
        'serviceaccount=MDGsmPgSvc',
        "servicepassword=$($script:clusterSecrets.ServicePassword)",
        "serverport=$($state.Port)",
        "prefix=$pgInstallRoot",
        "datadir=$pgDataDirectory",
        "servicename=$pgServiceName",
        'enable-components=server,commandlinetools',
        'enable_acledit=1'
    )
    Write-RestrictedTextFile $optionFile ($options -join [Environment]::NewLine)
    try {
        $process = Start-Process -FilePath $installerPath -ArgumentList @('--mode', 'unattended', '--unattendedmodeui', 'none', '--optionfile', $optionFile) -Wait -PassThru -NoNewWindow
        if ($process.ExitCode -ne 0) {
            throw "The verified PostgreSQL installer failed with exit code $($process.ExitCode)."
        }
    }
    finally {
        Remove-Item -LiteralPath $optionFile -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $installerPath -Force -ErrorAction SilentlyContinue
    }
}

try {
    $null = Get-CurrentAdminSid
    Set-RestrictedDirectoryAcl $provisioningRoot $false
    Set-RestrictedDirectoryAcl $stateDirectory $false
    if (-not (Test-Path -LiteralPath $pgDataRoot -PathType Container)) {
        New-Item -ItemType Directory -Path $pgDataRoot -Force | Out-Null
    }
    $service = Get-Service -Name $pgServiceName -ErrorAction SilentlyContinue
    # Capture this before creating any state. A state file created by this run
    # cannot authorize takeover of a Windows account that pre-dated provisioning.
    $script:resumeProvisioning = Test-Path -LiteralPath $statePath -PathType Leaf

    if ($script:resumeProvisioning) {
        $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        if ($state.SchemaVersion -ne 1 -or $state.ServiceName -ne $pgServiceName -or $state.DatabaseName -ne $databaseName -or $state.RuntimeLogin -ne $runtimeLogin) {
            throw 'The existing PostgreSQL installation state is invalid or does not match this product.'
        }
        if ($null -eq $service) {
            if (Test-Path -LiteralPath $pgDataDirectory -PathType Container) {
                throw 'The managed PostgreSQL service is missing while its data directory exists. Setup will preserve the cluster and will not reinitialize it.'
            }
            if ($state.Status -eq 'ready') {
                throw 'The PostgreSQL service is missing from a completed installation; Repair will not recreate it automatically.'
            }
        }
        elseif (-not (Test-Path -LiteralPath $pgDataDirectory -PathType Container)) {
            throw 'The managed PostgreSQL data directory is missing; refusing to create a new empty cluster during Repair.'
        }
        $script:clusterSecrets = (Unprotect-Text $adminSecretPath) | ConvertFrom-Json
        if ([string]::IsNullOrWhiteSpace($script:clusterSecrets.SuperuserPassword) -or [string]::IsNullOrWhiteSpace($script:clusterSecrets.ServicePassword)) {
            throw 'The protected PostgreSQL maintenance secret bundle is invalid.'
        }
    }
    else {
        if ($null -ne $service -or (Test-Path -LiteralPath $pgDataDirectory)) {
            throw 'An unregistered PostgreSQL 18 service or data directory already exists. Setup will not adopt, overwrite, or reinitialize it.'
        }
        $state = [ordered]@{
            SchemaVersion = 1
            Status = 'provisioning'
            ServiceName = $pgServiceName
            InstallRoot = $pgInstallRoot
            DataDirectory = $pgDataDirectory
            Port = Get-FreeLocalPort
            DatabaseName = $databaseName
            RuntimeLogin = $runtimeLogin
            PostgreSqlMajor = 18
            CreatedAtUtc = [DateTime]::UtcNow.ToString('o')
        }
        $script:clusterSecrets = [ordered]@{
            SuperuserPassword = New-RandomPassword
            ServicePassword = New-RandomPassword
        }
        Protect-Text ($script:clusterSecrets | ConvertTo-Json -Compress) $adminSecretPath $false
        Write-State $state
    }

    if ($null -eq $service) {
        Ensure-PostgresServiceAccount
        Set-PostgresDataRootAcl
        Invoke-InstallPostgreSql
        $service = Get-Service -Name $pgServiceName -ErrorAction Stop
    }
    Set-PostgresDataRootAcl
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
        Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword 'CREATE DATABASE mdgsm OWNER postgres;'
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
        Protect-Text $connectionString $ProtectedConnectionFile $true
    }

    $runtimeExists = Get-RoleExists $runtimeLogin $script:clusterSecrets.SuperuserPassword
    if (-not $runtimeExists) {
        if ($state.Status -eq 'ready') {
            throw 'The API LOGIN is missing from a completed installation; Repair will not silently recreate it.'
        }
        if (-not (Get-RoleExists $runtimeGroup $script:clusterSecrets.SuperuserPassword)) {
            Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "CREATE ROLE mdgsm_runtime NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;" | Out-Null
        }
        $sql = "CREATE ROLE mdgsm_api_runtime LOGIN PASSWORD '$apiPassword' NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS INHERIT;"
        Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword $sql | Out-Null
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

    # Create the membership only when absent. Existing correct membership is
    # already provisioned; repeating GRANT only produces a PostgreSQL NOTICE.
    # An existing membership with unexpected options is rejected fail-closed.
    $membershipQuery = "SELECT CASE WHEN count(*) = 0 THEN 'missing' WHEN bool_and(m.inherit_option AND NOT m.set_option AND NOT m.admin_option) THEN 'true' ELSE 'invalid' END FROM pg_auth_members m JOIN pg_roles parent ON parent.oid=m.roleid JOIN pg_roles member ON member.oid=m.member WHERE parent.rolname='mdgsm_runtime' AND member.rolname='mdgsm_api_runtime';"
    $membership = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword $membershipQuery
    if ($membership -eq 'missing') {
        Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "GRANT mdgsm_runtime TO mdgsm_api_runtime WITH INHERIT TRUE, SET FALSE, ADMIN FALSE;" | Out-Null
        $membership = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword $membershipQuery
    }
    if ($membership -ne 'true') {
        throw 'The API LOGIN membership is missing or has options outside the approved least-privilege runtime policy.'
    }

    Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "GRANT CONNECT ON DATABASE mdgsm TO mdgsm_api_runtime;" | Out-Null

    $apiIdentity = Invoke-Psql 'mdgsm' 'mdgsm_api_runtime' $apiPassword "SELECT session_user || '|' || current_user || '|' || current_database() || '|' || (current_setting('server_version_num')::integer / 10000)::text || '|' || host(inet_server_addr());"
    $expectedApiIdentity = 'mdgsm_api_runtime|mdgsm_api_runtime|mdgsm|18|127.0.0.1'
    if ($apiIdentity -cne $expectedApiIdentity) {
        throw ("The generated API LOGIN identity proof did not match. Actual safe identity tuple: [{0}]. Expected: [{1}]." -f $apiIdentity, $expectedApiIdentity)
    }

    $state.Status = 'ready'
    $state.RuntimeIdentityVerifiedAtUtc = [DateTime]::UtcNow.ToString('o')
    Write-State $state
    Write-Host 'PASS: managed PostgreSQL 18 verified; mdgsm database and least-privilege API LOGIN provisioned; connection secret DPAPI-protected and ACL-restricted.'
    Write-Host 'No application schema migrations were executed.'
}
catch {
    $failure = $_
    $safeMessage = [string]$failure.Exception.Message
    $secretValues = @()
    if ($null -ne $script:clusterSecrets) {
        $secretValues += [string]$script:clusterSecrets.SuperuserPassword
        $secretValues += [string]$script:clusterSecrets.ServicePassword
    }
    if (-not [string]::IsNullOrWhiteSpace([string]$apiPassword)) {
        $secretValues += [string]$apiPassword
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
    if ($null -ne $env:PGPASSWORD) { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue }
}
