[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string] $InstallDirectory,
    [string] $PostgreSqlArchivePath,
    [string] $ProvisioningSqlDirectory = (Join-Path $InstallDirectory 'Database\Provisioning'),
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
$archiveName = 'postgresql-18.7-2-windows-x64-binaries.zip'
$expectedPostgreSqlVersion = '18.7'
$expectedArchiveSha256 = '74f3740a2e7844118857f297c2067d226f8f2b0652de96022ce54bb27cd60a79'
$postgresServiceAccount = 'NT AUTHORITY\LocalService'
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
function Set-RestrictedDirectoryAcl([string] $Path, [bool] $AllowApiService, [bool] $AllowPostgresService = $false) {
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

function Set-PostgresDataRootAcl {
    $serviceRecord = Get-CimInstance -ClassName Win32_Service -Filter "Name='$pgServiceName'" -ErrorAction SilentlyContinue
    if ($null -eq $serviceRecord) {
        throw 'The managed PostgreSQL Windows service is not registered; refusing to set a guessed service ACL.'
    }
    if (-not [string]::Equals(([string]$serviceRecord.StartName).Trim(), $postgresServiceAccount, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'The managed PostgreSQL Windows service must run as the low-privilege LocalService identity.'
    }

    $serviceSid = Get-AccountSid ("NT SERVICE\" + $pgServiceName)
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

    # Grant Modify only to this PostgreSQL service SID, not to every LocalService process.
    $serviceRights = [System.Security.AccessControl.FileSystemRights]::Modify -bor
        [System.Security.AccessControl.FileSystemRights]::Synchronize
    $serviceRule = [System.Security.AccessControl.FileSystemAccessRule]::new(
        $serviceSid, $serviceRights,
        [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [System.Security.AccessControl.InheritanceFlags]::ObjectInherit,
        [System.Security.AccessControl.PropagationFlags]::None,
        [System.Security.AccessControl.AccessControlType]::Allow)
    $acl.AddAccessRule($serviceRule)
    [System.IO.Directory]::SetAccessControl($pgDataRoot, $acl)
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

function Get-ProvisioningSql([string] $FileName, [hashtable] $Tokens = @{}) {
    if ([System.IO.Path]::GetFileName($FileName) -ne $FileName) {
        throw 'Provisioning SQL file names must not contain a path.'
    }
    $path = Join-Path $ProvisioningSqlDirectory $FileName
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw ("A required bundled SQL provisioning file is missing: " + $FileName)
    }
    $sql = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
    foreach ($token in $Tokens.Keys) {
        $sql = $sql.Replace([string]$token, [string]$Tokens[$token])
    }
    if ($sql -match '__MDGSM_[A-Z0-9_]+__') {
        throw ("A bundled SQL provisioning template contains an unresolved token: " + $FileName)
    }
    return $sql
}

function ConvertTo-SqlLiteral([string] $Value) {
    if ($null -eq $Value) { throw 'A required SQL literal value is null.' }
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

function Assert-EmbeddedPostgreSqlArchive {
    if ([string]::IsNullOrWhiteSpace($PostgreSqlArchivePath) -or
        -not (Test-Path -LiteralPath $PostgreSqlArchivePath -PathType Leaf)) {
        throw 'The embedded PostgreSQL 18.7 binary archive is missing. This installer must contain all database dependencies; network download is not supported.'
    }
    $actualHash = (Get-FileHash -LiteralPath $PostgreSqlArchivePath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actualHash -cne $expectedArchiveSha256) {
        throw 'The embedded PostgreSQL binary archive SHA-256 does not match the approved EDB release.'
    }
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
            throw ("{0} failed with exit code {1}. {2}" -f $Operation, $process.ExitCode, $diagnostic)
        }
        Write-Output ("PASS: " + $Operation + " (exit 0).")
        if (-not [string]::IsNullOrWhiteSpace($stdout)) {
            foreach ($line in ($stdout -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })) {
                Write-Output ($Operation + ": " + $line)
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($stderr)) {
            foreach ($line in ($stderr -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })) {
                Write-Output ($Operation + " notice: " + $line)
            }
        }
    }
    finally {
        if (Test-Path -LiteralPath $stdoutPath) { Remove-Item -LiteralPath $stdoutPath -Force -ErrorAction SilentlyContinue }
        if (Test-Path -LiteralPath $stderrPath) { Remove-Item -LiteralPath $stderrPath -Force -ErrorAction SilentlyContinue }
    }
}

function Ensure-PostgreSqlClusterInitialized {
    if (-not (Test-Path -LiteralPath $pgDataDirectory -PathType Container)) {
        New-Item -ItemType Directory -Path $pgDataDirectory -Force | Out-Null
    }

    $versionFile = Join-Path $pgDataDirectory 'PG_VERSION'
    if (Test-Path -LiteralPath $versionFile -PathType Leaf) {
        $dataMajor = ([System.IO.File]::ReadAllText($versionFile)).Trim()
        if ($dataMajor -ne '18') {
            throw 'The existing product data directory is not PostgreSQL 18; refusing reinitialization or adoption.'
        }
        $controlData = & (Join-Path $pgInstallRoot 'bin\pg_controldata.exe') $pgDataDirectory 2>$null
        if ($LASTEXITCODE -ne 0) {
            throw 'The existing PostgreSQL data directory is incomplete or unreadable; it will be preserved for diagnosis.'
        }
        $idMatch = [regex]::Match((@($controlData) -join [Environment]::NewLine), '(?m)^\s*Database system identifier:\s*(\d{10,20})\s*$')
        if (-not $idMatch.Success) {
            throw 'The existing PostgreSQL data directory has no verifiable system identifier; it will be preserved for diagnosis.'
        }
        $diskId = $idMatch.Groups[1].Value
        $storedId = [string]$state.PostgreSqlSystemIdentifier
        if (-not [string]::IsNullOrWhiteSpace($storedId) -and $storedId -cne $diskId) {
            throw 'The on-disk PostgreSQL system identifier differs from installer state; refusing adoption.'
        }
        if ([string]::IsNullOrWhiteSpace($storedId)) {
            if ([int]$state.ProvisionerVersion -ne 2) {
                throw 'An existing PostgreSQL data directory from an older or unknown provisioning attempt cannot be adopted automatically; it is preserved.'
            }
            if ($state -is [System.Collections.IDictionary]) {
                $state['PostgreSqlSystemIdentifier'] = $diskId
            } else {
                $state | Add-Member -MemberType NoteProperty -Name PostgreSqlSystemIdentifier -Value $diskId -Force
            }
            Write-State $state
        }
        return
    }

    if (-not (Test-Path -LiteralPath $pgDataDirectory -PathType Container)) {
        New-Item -ItemType Directory -Path $pgDataDirectory -Force | Out-Null
    }
    $existingFiles = @(Get-ChildItem -LiteralPath $pgDataDirectory -Force -ErrorAction Stop)
    if (-not (Test-Path -LiteralPath $versionFile -PathType Leaf)) {
        if ($existingFiles.Count -gt 0) {
            throw 'The PostgreSQL data directory contains partial files but no PG_VERSION; refusing to overwrite or reinitialize it.'
        }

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
        finally {
            if (Test-Path -LiteralPath $passwordFile) { Remove-Item -LiteralPath $passwordFile -Force -ErrorAction SilentlyContinue }
        }
    }

    $configPath = Join-Path $pgDataDirectory 'postgresql.conf'
    $configText = [System.IO.File]::ReadAllText($configPath)
    if ($configText -notmatch '(?m)^# MD-Gsm managed settings

    $controlData = & (Join-Path $pgInstallRoot 'bin\pg_controldata.exe') $pgDataDirectory 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw 'pg_controldata could not read the freshly initialized PostgreSQL cluster.'
    }
    $idMatch = [regex]::Match((@($controlData) -join [Environment]::NewLine), '(?m)^\s*Database system identifier:\s*(\d{10,20})\s*$')
    if (-not $idMatch.Success) {
        throw 'The freshly initialized PostgreSQL cluster returned no valid immutable system identifier.'
    }
    if ($state -is [System.Collections.IDictionary]) {
        $state['PostgreSqlSystemIdentifier'] = $idMatch.Groups[1].Value
    } else {
        $state | Add-Member -MemberType NoteProperty -Name PostgreSqlSystemIdentifier -Value $idMatch.Groups[1].Value -Force
    }
    Write-State $state
}

function Invoke-InstallPostgreSql {
    Assert-EmbeddedPostgreSqlArchive

    if (Test-Path -LiteralPath $pgInstallRoot) {
        $existingPostgresExe = Join-Path $pgInstallRoot 'bin\postgres.exe'
        if (-not (Test-Path -LiteralPath $existingPostgresExe -PathType Leaf)) {
            throw 'The PostgreSQL product binary directory already exists but is incomplete; preserving it rather than overwriting it.'
        }
        $versionOutput = & $existingPostgresExe --version 2>$null
        if ($LASTEXITCODE -ne 0 -or ([string]$versionOutput -notmatch ('^postgres \(PostgreSQL\) ' + [regex]::Escape($expectedPostgreSqlVersion) + '$'))) {
            throw 'The existing PostgreSQL binary directory is not the exact bundled 18.7 release; preserving it rather than overwriting it.'
        }
    }
    else {
        Set-RestrictedDirectoryAcl $pgInstallRoot $false
        Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
        [System.IO.Compression.ZipFile]::ExtractToDirectory($PostgreSqlArchivePath, $pgInstallRoot)
        $nestedEdbRoot = Join-Path $pgInstallRoot 'pgsql'
        if ((Test-Path -LiteralPath (Join-Path $nestedEdbRoot 'bin\postgres.exe') -PathType Leaf) -and
            -not (Test-Path -LiteralPath (Join-Path $pgInstallRoot 'bin\postgres.exe') -PathType Leaf)) {
            foreach ($child in @(Get-ChildItem -LiteralPath $nestedEdbRoot -Force)) {
                $destination = Join-Path $pgInstallRoot $child.Name
                if (Test-Path -LiteralPath $destination) {
                    throw ("The EDB binaries archive contains an unexpected duplicate root entry: " + $child.Name)
                }
                Move-Item -LiteralPath $child.FullName -Destination $destination -Force
            }
            Remove-Item -LiteralPath $nestedEdbRoot -Force
        }
    }

    foreach ($requiredBinary in @('postgres.exe','pg_ctl.exe','initdb.exe','psql.exe','pg_isready.exe','pg_controldata.exe')) {
        if (-not (Test-Path -LiteralPath (Join-Path $pgInstallRoot ('bin\' + $requiredBinary)) -PathType Leaf)) {
            throw ("The bundled PostgreSQL binaries archive is incomplete; missing " + $requiredBinary + ".")
        }
    }
    $versionOutput = & (Join-Path $pgInstallRoot 'bin\postgres.exe') --version 2>$null
    if ($LASTEXITCODE -ne 0 -or ([string]$versionOutput -notmatch ('^postgres \(PostgreSQL\) ' + [regex]::Escape($expectedPostgreSqlVersion) + '$'))) {
        throw 'The extracted PostgreSQL binary version does not match the approved 18.7 package.'
    }

    if (-not (Test-Path -LiteralPath $pgDataRoot -PathType Container)) {
        Set-RestrictedDirectoryAcl $pgDataRoot $false
    }

    $service = Get-Service -Name $pgServiceName -ErrorAction SilentlyContinue
    if ($null -eq $service) {
        $pgCtl = Join-Path $pgInstallRoot 'bin\pg_ctl.exe'
        Invoke-PostgresNativeCommand $pgCtl @(
            'register',
            '-N', $pgServiceName,
            '-D', ('"' + $pgDataDirectory + '"'),
            '-U', ('"' + $postgresServiceAccount + '"'),
            '-S', 'auto',
            '-e', $pgServiceName,
            '-o', ('"-p ' + [int]$state.Port + '"')
        ) 'PostgreSQL Windows service registration'

        $scOutput = & (Join-Path $env:windir 'System32\sc.exe') sidtype $pgServiceName unrestricted 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw ("Could not assign a dedicated PostgreSQL service SID: " + (@($scOutput) -join ' '))
        }
        $scOutput = & (Join-Path $env:windir 'System32\sc.exe') description $pgServiceName 'MD-Gsm managed PostgreSQL 18.7 database service; LocalService with a dedicated service SID.' 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw ("Could not describe the managed PostgreSQL service: " + (@($scOutput) -join ' '))
        }
        $scOutput = & (Join-Path $env:windir 'System32\sc.exe') failure $pgServiceName reset= 86400 actions= restart/5000/restart/15000/restart/60000 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw ("Could not configure PostgreSQL service recovery actions: " + (@($scOutput) -join ' '))
        }
    } else {
        $serviceRecord = Get-CimInstance -ClassName Win32_Service -Filter "Name='$pgServiceName'" -ErrorAction Stop
        if (-not [string]::Equals(([string]$serviceRecord.StartName).Trim(), $postgresServiceAccount, [StringComparison]::OrdinalIgnoreCase) -or
            ([string]$serviceRecord.PathName -notmatch [regex]::Escape((Join-Path $pgInstallRoot 'bin\pg_ctl.exe'))) -or
            ([string]$serviceRecord.PathName -notmatch [regex]::Escape($pgDataDirectory))) {
            throw 'An existing PostgreSQL service does not match the product-owned LocalService binary/data identity; refusing to adopt or modify it.'
        }
    }

    Set-RestrictedDirectoryAcl $pgInstallRoot $false $true
    Set-PostgresDataRootAcl
    Ensure-PostgreSqlClusterInitialized
}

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
        $unregisteredPaths = @($provisioningRoot, $pgDataRoot, $pgInstallRoot) |
            Where-Object { Test-Path -LiteralPath $_ }
        if ($null -ne $service -or $unregisteredPaths.Count -gt 0) {
            throw 'Unregistered PostgreSQL service or product provisioning path already exists without a valid state file; refusing to adopt, modify, overwrite or reinitialize it.'
        }
    }

    # Do not change any product-path ACL or create data paths until an
    # existing state file and its protected maintenance secret are validated.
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
                if ([int]$state.ProvisionerVersion -ne 2) {
                    throw 'The managed PostgreSQL service is missing while an older or unversioned data directory exists. Setup preserves it and will not adopt or reinitialize it.'
                }
                $versionFile = Join-Path $pgDataDirectory 'PG_VERSION'
                if (-not (Test-Path -LiteralPath $versionFile -PathType Leaf)) {
                    $partialFiles = @(Get-ChildItem -LiteralPath $pgDataDirectory -Force -ErrorAction Stop)
                    if ($partialFiles.Count -gt 0) {
                        throw 'An interrupted PostgreSQL initialization left partial data files. They are preserved for diagnosis and will not be overwritten.'
                    }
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
        if ([string]::IsNullOrWhiteSpace($script:clusterSecrets.SuperuserPassword)) {
            throw 'The protected PostgreSQL maintenance secret bundle is invalid.'
        }
        if ($null -eq $service -and -not (Test-Path -LiteralPath $pgDataDirectory -PathType Container)) {
            Assert-EmbeddedPostgreSqlArchive
        }
        if ([int]$state.ProvisionerVersion -ne 2 -and
            $null -eq $service -and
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
            ProvisioningAdminSid = [string](Get-CurrentAdminSid)
            CreatedAtUtc = [DateTime]::UtcNow.ToString('o')
        }
        $script:clusterSecrets = [ordered]@{
            SuperuserPassword = New-RandomPassword
        }
        Protect-Text ($script:clusterSecrets | ConvertTo-Json -Compress) $adminSecretPath $false
        Write-State $state
    }

    # For Repair/resume these operations are deliberately after state identity
    # and DPAPI secret validation. First install has already passed the
    # no-state/no-existing-path preflight above.
    Set-RestrictedDirectoryAcl $provisioningRoot $false
    Set-RestrictedDirectoryAcl $stateDirectory $false

    if ($null -eq $service) {
        Invoke-InstallPostgreSql
        $service = Get-Service -Name $pgServiceName -ErrorAction Stop
    }
    Set-RestrictedDirectoryAcl $pgInstallRoot $false $true
    Set-PostgresDataRootAcl
    if (-not (Test-Path -LiteralPath (Join-Path $pgDataDirectory 'PG_VERSION') -PathType Leaf)) {
        if ($state.Status -ne 'provisioning' -or [int]$state.ProvisionerVersion -ne 2) {
            throw 'The PostgreSQL data directory is not initialized for this product release; it is preserved for diagnosis.'
        }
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
        Protect-Text $connectionString $ProtectedConnectionFile $true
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

    # The API LOGIN must have exactly one direct membership edge: mdgsm_runtime
    # with INHERIT=true, SET=false and ADMIN=false. No other direct or transitive
    # role edge may expand the runtime capability. The mdgsm_runtime group itself
    # must not be a member of any other role.
    $membershipQuery = "SELECT CASE WHEN count(*) = 0 THEN 'missing' WHEN count(*) = 1 AND bool_and(parent.rolname='mdgsm_runtime' AND m.inherit_option AND NOT m.set_option AND NOT m.admin_option) THEN 'true' ELSE 'invalid' END FROM pg_auth_members m JOIN pg_roles parent ON parent.oid=m.roleid JOIN pg_roles member ON member.oid=m.member WHERE member.rolname='mdgsm_api_runtime';"
    $membership = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword $membershipQuery
    if ($membership -eq 'missing') {
        Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "GRANT mdgsm_runtime TO mdgsm_api_runtime WITH INHERIT TRUE, SET FALSE, ADMIN FALSE;" | Out-Null
        $membership = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword $membershipQuery
    }
    if ($membership -ne 'true') {
        throw 'The API LOGIN must have exactly one direct mdgsm_runtime membership with INHERIT=true, SET=false and ADMIN=false; unexpected role memberships are not accepted.'
    }

    $runtimeGroupMembershipCount = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "SELECT count(*)::text FROM pg_auth_members m JOIN pg_roles member ON member.oid=m.member WHERE member.rolname='mdgsm_runtime';"
    if ($runtimeGroupMembershipCount -ne '0') {
        throw 'The mdgsm_runtime group role has unexpected parent-role memberships; runtime transitive capabilities are not accepted.'
    }

    $apiLoginInboundMembershipCount = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "SELECT count(*)::text FROM pg_auth_members m JOIN pg_roles granted ON granted.oid=m.roleid WHERE granted.rolname='mdgsm_api_runtime';"
    if ($apiLoginInboundMembershipCount -ne '0') {
        throw 'Another PostgreSQL role has been granted mdgsm_api_runtime; API LOGIN privileges must not be inherited or SET by other roles.'
    }

    $runtimeGroupUnexpectedMemberCount = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "SELECT count(*)::text FROM pg_auth_members m JOIN pg_roles granted ON granted.oid=m.roleid JOIN pg_roles member ON member.oid=m.member WHERE granted.rolname='mdgsm_runtime' AND member.rolname <> 'mdgsm_api_runtime';"
    if ($runtimeGroupUnexpectedMemberCount -ne '0') {
        throw 'The mdgsm_runtime group role has unexpected member roles; mdgsm_api_runtime must be its only member.'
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
    Write-Host 'PASS: managed PostgreSQL 18 verified; mdgsm database and least-privilege API LOGIN provisioned; connection secret DPAPI-protected and ACL-restricted.'
    Write-Host 'No application schema migrations were executed.'
}
catch {
    $failure = $_
    $safeMessage = [string]$failure.Exception.Message
    $secretValues = @()
    if ($null -ne $script:clusterSecrets) {
        $secretValues += [string]$script:clusterSecrets.SuperuserPassword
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
        $managedConfig = @(
            '',
            '# MD-Gsm managed settings',
            "listen_addresses = '127.0.0.1'",
            "port = $([int]$state.Port)",
            "password_encryption = 'scram-sha-256'"
        ) -join [Environment]::NewLine
        [System.IO.File]::AppendAllText($configPath, $managedConfig + [Environment]::NewLine, [System.Text.Encoding]::ASCII)
    }

    $controlData = & (Join-Path $pgInstallRoot 'bin\pg_controldata.exe') $pgDataDirectory 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw 'pg_controldata could not read the freshly initialized PostgreSQL cluster.'
    }
    $idMatch = [regex]::Match((@($controlData) -join [Environment]::NewLine), '(?m)^\s*Database system identifier:\s*(\d{10,20})\s*$')
    if (-not $idMatch.Success) {
        throw 'The freshly initialized PostgreSQL cluster returned no valid immutable system identifier.'
    }
    if ($state -is [System.Collections.IDictionary]) {
        $state['PostgreSqlSystemIdentifier'] = $idMatch.Groups[1].Value
    } else {
        $state | Add-Member -MemberType NoteProperty -Name PostgreSqlSystemIdentifier -Value $idMatch.Groups[1].Value -Force
    }
    Write-State $state
}

function Invoke-InstallPostgreSql {
    Assert-EmbeddedPostgreSqlArchive

    if (Test-Path -LiteralPath $pgInstallRoot) {
        $existingPostgresExe = Join-Path $pgInstallRoot 'bin\postgres.exe'
        if (-not (Test-Path -LiteralPath $existingPostgresExe -PathType Leaf)) {
            throw 'The PostgreSQL product binary directory already exists but is incomplete; preserving it rather than overwriting it.'
        }
        $versionOutput = & $existingPostgresExe --version 2>$null
        if ($LASTEXITCODE -ne 0 -or ([string]$versionOutput -notmatch ('^postgres \(PostgreSQL\) ' + [regex]::Escape($expectedPostgreSqlVersion) + '$'))) {
            throw 'The existing PostgreSQL binary directory is not the exact bundled 18.7 release; preserving it rather than overwriting it.'
        }
    }
    else {
        Set-RestrictedDirectoryAcl $pgInstallRoot $false
        Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
        [System.IO.Compression.ZipFile]::ExtractToDirectory($PostgreSqlArchivePath, $pgInstallRoot)
    }

    foreach ($requiredBinary in @('postgres.exe','pg_ctl.exe','initdb.exe','psql.exe','pg_isready.exe','pg_controldata.exe')) {
        if (-not (Test-Path -LiteralPath (Join-Path $pgInstallRoot ('bin\' + $requiredBinary)) -PathType Leaf)) {
            throw ("The bundled PostgreSQL binaries archive is incomplete; missing " + $requiredBinary + ".")
        }
    }
    $versionOutput = & (Join-Path $pgInstallRoot 'bin\postgres.exe') --version 2>$null
    if ($LASTEXITCODE -ne 0 -or ([string]$versionOutput -notmatch ('^postgres \(PostgreSQL\) ' + [regex]::Escape($expectedPostgreSqlVersion) + '$'))) {
        throw 'The extracted PostgreSQL binary version does not match the approved 18.7 package.'
    }

    if (-not (Test-Path -LiteralPath $pgDataRoot -PathType Container)) {
        Set-RestrictedDirectoryAcl $pgDataRoot $false
    }
    if (-not (Test-Path -LiteralPath $pgDataDirectory -PathType Container)) {
        New-Item -ItemType Directory -Path $pgDataDirectory -Force | Out-Null
    }

    $service = Get-Service -Name $pgServiceName -ErrorAction SilentlyContinue
    if ($null -eq $service) {
        $pgCtl = Join-Path $pgInstallRoot 'bin\pg_ctl.exe'
        Invoke-PostgresNativeCommand $pgCtl @(
            'register',
            '-N', $pgServiceName,
            '-D', ('"' + $pgDataDirectory + '"'),
            '-U', $postgresServiceAccount,
            '-S', 'auto',
            '-e', $pgServiceName,
            '-o', ('"-p ' + [int]$state.Port + '"')
        ) 'PostgreSQL Windows service registration'

        $scOutput = & (Join-Path $env:windir 'System32\sc.exe') sidtype $pgServiceName unrestricted 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw ("Could not assign a dedicated PostgreSQL service SID: " + (@($scOutput) -join ' '))
        }
        $scOutput = & (Join-Path $env:windir 'System32\sc.exe') description $pgServiceName 'MD-Gsm managed PostgreSQL 18.7 database service; LocalService with a dedicated service SID.' 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw ("Could not describe the managed PostgreSQL service: " + (@($scOutput) -join ' '))
        }
        $scOutput = & (Join-Path $env:windir 'System32\sc.exe') failure $pgServiceName reset= 86400 actions= restart/5000/restart/15000/restart/60000 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw ("Could not configure PostgreSQL service recovery actions: " + (@($scOutput) -join ' '))
        }
    } else {
        $serviceRecord = Get-CimInstance -ClassName Win32_Service -Filter "Name='$pgServiceName'" -ErrorAction Stop
        if (-not [string]::Equals(([string]$serviceRecord.StartName).Trim(), $postgresServiceAccount, [StringComparison]::OrdinalIgnoreCase) -or
            ([string]$serviceRecord.PathName -notmatch [regex]::Escape((Join-Path $pgInstallRoot 'bin\pg_ctl.exe'))) -or
            ([string]$serviceRecord.PathName -notmatch [regex]::Escape($pgDataDirectory))) {
            throw 'An existing PostgreSQL service does not match the product-owned LocalService binary/data identity; refusing to adopt or modify it.'
        }
    }

    Set-RestrictedDirectoryAcl $pgInstallRoot $false $true
    Set-PostgresDataRootAcl
    Ensure-PostgreSqlClusterInitialized
}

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
        $unregisteredPaths = @($provisioningRoot, $pgDataRoot, $pgInstallRoot) |
            Where-Object { Test-Path -LiteralPath $_ }
        if ($null -ne $service -or $unregisteredPaths.Count -gt 0) {
            throw 'Unregistered PostgreSQL service or product provisioning path already exists without a valid state file; refusing to adopt, modify, overwrite or reinitialize it.'
        }
    }

    # Do not change any product-path ACL or create data paths until an
    # existing state file and its protected maintenance secret are validated.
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
                if ([int]$state.ProvisionerVersion -ne 2) {
                    throw 'The managed PostgreSQL service is missing while an older or unversioned data directory exists. Setup preserves it and will not adopt or reinitialize it.'
                }
                $versionFile = Join-Path $pgDataDirectory 'PG_VERSION'
                if (-not (Test-Path -LiteralPath $versionFile -PathType Leaf)) {
                    $partialFiles = @(Get-ChildItem -LiteralPath $pgDataDirectory -Force -ErrorAction Stop)
                    if ($partialFiles.Count -gt 0) {
                        throw 'An interrupted PostgreSQL initialization left partial data files. They are preserved for diagnosis and will not be overwritten.'
                    }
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
        if ([string]::IsNullOrWhiteSpace($script:clusterSecrets.SuperuserPassword)) {
            throw 'The protected PostgreSQL maintenance secret bundle is invalid.'
        }
        if ($null -eq $service -and -not (Test-Path -LiteralPath $pgDataDirectory -PathType Container)) {
            Assert-EmbeddedPostgreSqlArchive
        }
        if ([int]$state.ProvisionerVersion -ne 2 -and
            $null -eq $service -and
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
            ProvisioningAdminSid = [string](Get-CurrentAdminSid)
            CreatedAtUtc = [DateTime]::UtcNow.ToString('o')
        }
        $script:clusterSecrets = [ordered]@{
            SuperuserPassword = New-RandomPassword
        }
        Protect-Text ($script:clusterSecrets | ConvertTo-Json -Compress) $adminSecretPath $false
        Write-State $state
    }

    # For Repair/resume these operations are deliberately after state identity
    # and DPAPI secret validation. First install has already passed the
    # no-state/no-existing-path preflight above.
    Set-RestrictedDirectoryAcl $provisioningRoot $false
    Set-RestrictedDirectoryAcl $stateDirectory $false

    if ($null -eq $service) {
        Invoke-InstallPostgreSql
        $service = Get-Service -Name $pgServiceName -ErrorAction Stop
    }
    Set-RestrictedDirectoryAcl $pgInstallRoot $false $true
    Set-PostgresDataRootAcl
    if (-not (Test-Path -LiteralPath (Join-Path $pgDataDirectory 'PG_VERSION') -PathType Leaf)) {
        if ($state.Status -ne 'provisioning' -or [int]$state.ProvisionerVersion -ne 2) {
            throw 'The PostgreSQL data directory is not initialized for this product release; it is preserved for diagnosis.'
        }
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
        Protect-Text $connectionString $ProtectedConnectionFile $true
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

    # The API LOGIN must have exactly one direct membership edge: mdgsm_runtime
    # with INHERIT=true, SET=false and ADMIN=false. No other direct or transitive
    # role edge may expand the runtime capability. The mdgsm_runtime group itself
    # must not be a member of any other role.
    $membershipQuery = "SELECT CASE WHEN count(*) = 0 THEN 'missing' WHEN count(*) = 1 AND bool_and(parent.rolname='mdgsm_runtime' AND m.inherit_option AND NOT m.set_option AND NOT m.admin_option) THEN 'true' ELSE 'invalid' END FROM pg_auth_members m JOIN pg_roles parent ON parent.oid=m.roleid JOIN pg_roles member ON member.oid=m.member WHERE member.rolname='mdgsm_api_runtime';"
    $membership = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword $membershipQuery
    if ($membership -eq 'missing') {
        Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "GRANT mdgsm_runtime TO mdgsm_api_runtime WITH INHERIT TRUE, SET FALSE, ADMIN FALSE;" | Out-Null
        $membership = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword $membershipQuery
    }
    if ($membership -ne 'true') {
        throw 'The API LOGIN must have exactly one direct mdgsm_runtime membership with INHERIT=true, SET=false and ADMIN=false; unexpected role memberships are not accepted.'
    }

    $runtimeGroupMembershipCount = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "SELECT count(*)::text FROM pg_auth_members m JOIN pg_roles member ON member.oid=m.member WHERE member.rolname='mdgsm_runtime';"
    if ($runtimeGroupMembershipCount -ne '0') {
        throw 'The mdgsm_runtime group role has unexpected parent-role memberships; runtime transitive capabilities are not accepted.'
    }

    $apiLoginInboundMembershipCount = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "SELECT count(*)::text FROM pg_auth_members m JOIN pg_roles granted ON granted.oid=m.roleid WHERE granted.rolname='mdgsm_api_runtime';"
    if ($apiLoginInboundMembershipCount -ne '0') {
        throw 'Another PostgreSQL role has been granted mdgsm_api_runtime; API LOGIN privileges must not be inherited or SET by other roles.'
    }

    $runtimeGroupUnexpectedMemberCount = Invoke-Psql 'postgres' 'postgres' $script:clusterSecrets.SuperuserPassword "SELECT count(*)::text FROM pg_auth_members m JOIN pg_roles granted ON granted.oid=m.roleid JOIN pg_roles member ON member.oid=m.member WHERE granted.rolname='mdgsm_runtime' AND member.rolname <> 'mdgsm_api_runtime';"
    if ($runtimeGroupUnexpectedMemberCount -ne '0') {
        throw 'The mdgsm_runtime group role has unexpected member roles; mdgsm_api_runtime must be its only member.'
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
    Write-Host 'PASS: managed PostgreSQL 18 verified; mdgsm database and least-privilege API LOGIN provisioned; connection secret DPAPI-protected and ACL-restricted.'
    Write-Host 'No application schema migrations were executed.'
}
catch {
    $failure = $_
    $safeMessage = [string]$failure.Exception.Message
    $secretValues = @()
    if ($null -ne $script:clusterSecrets) {
        $secretValues += [string]$script:clusterSecrets.SuperuserPassword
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
