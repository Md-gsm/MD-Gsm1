[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][ValidateRange(5432, 5500)][int] $Port,
    [Parameter(Mandatory = $true)][string] $ClusterAdminSecretPath,
    [Parameter(Mandatory = $true)][string] $ProtectedApiSecretsDirectory,
    [Parameter(Mandatory = $true)][string] $ProvisioningAdminSid,
    [Parameter(Mandatory = $true)][string] $PsqlPath,
    [Parameter(Mandatory = $true)][string] $ProvisioningSqlPath
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Security -ErrorAction Stop

$ingestionFile = Join-Path $ProtectedApiSecretsDirectory 'audit-ingestion-connection.dpapi'
$workerFile = Join-Path $ProtectedApiSecretsDirectory 'audit-outbox-worker-connection.dpapi'
$temporaryDirectory = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\AuditSecurity'

function Get-CurrentAdminSid {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'AuditSecurity identity provisioning requires an elevated local administrator.'
    }
    return $identity.User.Value
}

function Get-ServiceSid {
    $scPath = Join-Path $env:windir 'System32\sc.exe'
    $output = & $scPath showsid 'MDGsmApi' 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw 'Service Control Manager could not resolve the MDGsmApi service SID.'
    }
    $match = [regex]::Match(($output -join [Environment]::NewLine), 'S-1-5-80-(?:[0-9]+-){4}[0-9]+')
    if (-not $match.Success) {
        throw 'Service Control Manager returned no valid MDGsmApi service SID.'
    }
    return $match.Value
}

function Get-AccessControl([string] $Path, [bool] $Directory) {
    if ($Directory) { return [System.IO.Directory]::GetAccessControl($Path) }
    return [System.IO.File]::GetAccessControl($Path)
}

function Assert-ExactAcl([string] $Path, [bool] $Directory, [string] $ExpectedAdminSid, [string] $ServiceSid) {
    $acl = Get-AccessControl $Path $Directory
    if (-not $acl.AreAccessRulesProtected) {
        throw 'An AuditSecurity protected path inherits access; refusing to use or widen it.'
    }
    $ownerSid = ([Security.Principal.NTAccount]::new([string]$acl.Owner)).Translate(
        [Security.Principal.SecurityIdentifier]).Value
    if ($ownerSid -cne $ExpectedAdminSid) {
        throw 'An AuditSecurity protected path is not owned by the original Setup administrator.'
    }

    $systemSid = 'S-1-5-18'
    $rules = @($acl.Access)
    if ($rules.Count -ne 3) {
        throw 'An AuditSecurity protected path must contain exactly three explicit ACL entries.'
    }
    $full = [int][Security.AccessControl.FileSystemRights]::FullControl
    $serviceRights = if ($Directory) {
        [int]([Security.AccessControl.FileSystemRights]::ReadAndExecute -bor
            [Security.AccessControl.FileSystemRights]::Synchronize)
    } else {
        [int]([Security.AccessControl.FileSystemRights]::Read -bor
            [Security.AccessControl.FileSystemRights]::Synchronize)
    }
    $directoryInheritance = [Security.AccessControl.InheritanceFlags]::ContainerInherit -bor
        [Security.AccessControl.InheritanceFlags]::ObjectInherit
    $seen = @{}
    foreach ($rule in $rules) {
        $sid = $rule.IdentityReference.Translate(
            [Security.Principal.SecurityIdentifier]).Value
        if ($sid -notin @($ExpectedAdminSid, $systemSid, $ServiceSid) -or
            $rule.AccessControlType -ne [Security.AccessControl.AccessControlType]::Allow -or
            $rule.IsInherited -or
            $rule.PropagationFlags -ne [Security.AccessControl.PropagationFlags]::None -or
            $seen.ContainsKey($sid)) {
            throw 'An AuditSecurity protected path has an unexpected, inherited, deny or duplicate ACL entry.'
        }
        if ($Directory) {
            if ($rule.InheritanceFlags -ne $directoryInheritance) {
                throw 'The AuditSecurity protected directory has unexpected inheritance flags.'
            }
        } elseif ($rule.InheritanceFlags -ne [Security.AccessControl.InheritanceFlags]::None) {
            throw 'An AuditSecurity protected file unexpectedly inherits ACL permissions.'
        }
        $expectedRights = if ($sid -eq $ServiceSid) { $serviceRights } else { $full }
        if ([int]$rule.FileSystemRights -ne $expectedRights) {
            throw ('An AuditSecurity protected path grants unexpected filesystem permissions. Path=' + $Path + '; SID=' + $sid + '; Actual=' + [int]$rule.FileSystemRights + '; Expected=' + $expectedRights)
        }
        $seen[$sid] = $true
    }
    foreach ($sid in @($ExpectedAdminSid, $systemSid, $ServiceSid)) {
        if (-not $seen.ContainsKey($sid)) {
            throw 'An AuditSecurity protected path is missing an authorized principal.'
        }
    }
}

function Set-ExactAcl([string] $Path, [bool] $Directory, [string] $AdminSid, [string] $ServiceSid) {
    if ($Directory) {
        if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
            New-Item -ItemType Directory -Path $Path -Force | Out-Null
        }
        $acl = [Security.AccessControl.DirectorySecurity]::new()
    } else {
        $acl = [Security.AccessControl.FileSecurity]::new()
    }
    $acl.SetAccessRuleProtection($true, $false)
    $admin = [Security.Principal.SecurityIdentifier]::new($AdminSid)
    $system = [Security.Principal.SecurityIdentifier]::new('S-1-5-18')
    $service = [Security.Principal.SecurityIdentifier]::new($ServiceSid)
    $acl.SetOwner($admin)

    if ($Directory) {
        $inheritance = [Security.AccessControl.InheritanceFlags]::ContainerInherit -bor
            [Security.AccessControl.InheritanceFlags]::ObjectInherit
        foreach ($sid in @($admin, $system)) {
            $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
                $sid, [Security.AccessControl.FileSystemRights]::FullControl, $inheritance,
                [Security.AccessControl.PropagationFlags]::None,
                [Security.AccessControl.AccessControlType]::Allow))
        }
        $serviceRights = [Security.AccessControl.FileSystemRights]::ReadAndExecute -bor
            [Security.AccessControl.FileSystemRights]::Synchronize
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
            $service, $serviceRights, $inheritance,
            [Security.AccessControl.PropagationFlags]::None,
            [Security.AccessControl.AccessControlType]::Allow))
        [System.IO.Directory]::SetAccessControl($Path, $acl)
    } else {
        foreach ($sid in @($admin, $system)) {
            $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
                $sid, [Security.AccessControl.FileSystemRights]::FullControl,
                [Security.AccessControl.AccessControlType]::Allow))
        }
        $serviceRights = [Security.AccessControl.FileSystemRights]::Read -bor
            [Security.AccessControl.FileSystemRights]::Synchronize
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
            $service, $serviceRights, [Security.AccessControl.AccessControlType]::Allow))
        [System.IO.File]::SetAccessControl($Path, $acl)
    }
    Assert-ExactAcl $Path $Directory $AdminSid $ServiceSid
}

function Unprotect-Text([string] $Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw 'A required protected AuditSecurity connection file is missing.'
    }
    $cipher = [System.IO.File]::ReadAllBytes($Path)
    $plain = $null
    try {
        if ($cipher.Length -lt 32 -or $cipher.Length -gt 16384) {
            throw 'A protected AuditSecurity connection file has an invalid size.'
        }
        $plain = [Security.Cryptography.ProtectedData]::Unprotect(
            $cipher, $null, [Security.Cryptography.DataProtectionScope]::LocalMachine)
        return [Text.UTF8Encoding]::new($false, $true).GetString($plain)
    } finally {
        [System.Array]::Clear($cipher, 0, $cipher.Length)
        if ($null -ne $plain) { [System.Array]::Clear($plain, 0, $plain.Length) }
    }
}

function Protect-Text([string] $Text, [string] $Path, [string] $AdminSid, [string] $ServiceSid) {
    if (Test-Path -LiteralPath $Path) {
        throw 'Refusing to overwrite an existing AuditSecurity protected connection file.'
    }
    $plain = [Text.Encoding]::UTF8.GetBytes($Text)
    $cipher = $null
    try {
        $cipher = [Security.Cryptography.ProtectedData]::Protect(
            $plain, $null, [Security.Cryptography.DataProtectionScope]::LocalMachine)
        $stream = [System.IO.File]::Open(
            $Path, [System.IO.FileMode]::CreateNew,
            [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        try { $stream.Write($cipher, 0, $cipher.Length) }
        finally { $stream.Dispose() }
        Set-ExactAcl $Path $false $AdminSid $ServiceSid
    } finally {
        [System.Array]::Clear($plain, 0, $plain.Length)
        if ($null -ne $cipher) { [System.Array]::Clear($cipher, 0, $cipher.Length) }
    }
}

function Get-PasswordFromProtectedConnection(
    [string] $Path, [string] $Login, [string] $AdminSid, [string] $ServiceSid
) {
    Assert-ExactAcl $Path $false $AdminSid $ServiceSid
    $connectionString = Unprotect-Text $Path
    $pattern = '^Host=127\.0\.0\.1;Port=' + [string]$Port +
        ';Database=mdgsm;Username=' + [regex]::Escape($Login) +
        ';Password=([A-Za-z0-9_-]{64});Timeout=15;Command Timeout=120;Pooling=true;Maximum Pool Size=20$'
    if ($connectionString -notmatch $pattern) {
        throw 'A protected AuditSecurity connection file does not match the fixed local identity contract.'
    }
    return $Matches[1]
}

function New-Password {
    $bytes = [byte[]]::new(48)
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) }
    finally { $rng.Dispose() }
    try {
        return [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
    } finally {
        [System.Array]::Clear($bytes, 0, $bytes.Length)
    }
}

function Invoke-Psql(
    [string] $Database,
    [string] $User,
    [string] $Password,
    [string] $Sql,
    [string] $SqlFile = $null,
    [hashtable] $Environment = @{}
) {
    $temporarySql = $null
    if ([string]::IsNullOrWhiteSpace($SqlFile)) {
        if (-not (Test-Path -LiteralPath $temporaryDirectory -PathType Container)) {
            New-Item -ItemType Directory -Path $temporaryDirectory -Force | Out-Null
            Set-ExactAcl $temporaryDirectory $true $script:adminSid $script:serviceSid
        } else {
            Assert-ExactAcl $temporaryDirectory $true $script:adminSid $script:serviceSid
        }
        $temporarySql = Join-Path $temporaryDirectory ([Guid]::NewGuid().ToString('N') + '.sql')
        [System.IO.File]::WriteAllText($temporarySql, $Sql, [Text.UTF8Encoding]::new($false))
        Set-ExactAcl $temporarySql $false $script:adminSid $script:serviceSid
        $SqlFile = $temporarySql
    }

    $process = $null
    try {
        $startInfo = [Diagnostics.ProcessStartInfo]::new()
        $startInfo.FileName = $PsqlPath
        $startInfo.Arguments = '-X -w -q -h 127.0.0.1 -p ' + [string]$Port +
            ' -U "' + $User.Replace('"', '\"') + '" -d "' + $Database.Replace('"', '\"') +
            '" -v ON_ERROR_STOP=1 -t -A -f "' + $SqlFile + '"'
        $startInfo.UseShellExecute = $false
        $startInfo.CreateNoWindow = $true
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true
        $startInfo.EnvironmentVariables['PGPASSWORD'] = $Password
        foreach ($key in $Environment.Keys) {
            $startInfo.EnvironmentVariables[[string]$key] = [string]$Environment[$key]
        }

        $process = [Diagnostics.Process]::new()
        $process.StartInfo = $startInfo
        if (-not $process.Start()) { throw 'PostgreSQL provisioning process could not be started.' }
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        $process.WaitForExit()
        $stdout = $stdoutTask.GetAwaiter().GetResult()
        $stderr = $stderrTask.GetAwaiter().GetResult()
        if ($process.ExitCode -ne 0) {
            throw ('PostgreSQL AuditSecurity identity operation failed (psql exit ' +
                [string]$process.ExitCode + '); SQL diagnostics were suppressed.')
        }
        return $stdout.Trim()
    } finally {
        if ($null -ne $process) { $process.Dispose() }
        if ($null -ne $temporarySql -and (Test-Path -LiteralPath $temporarySql)) {
            Remove-Item -LiteralPath $temporarySql -Force -ErrorAction SilentlyContinue
        }
    }
}

$adminPassword = $null
$ingestionPassword = $null
$workerPassword = $null
try {
    if (-not (Test-Path -LiteralPath $PsqlPath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $ProvisioningSqlPath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $ClusterAdminSecretPath -PathType Leaf)) {
        throw 'AuditSecurity identity provisioning inputs are incomplete.'
    }
    $script:adminSid = Get-CurrentAdminSid
    $expectedAdminSid = [Security.Principal.SecurityIdentifier]::new($ProvisioningAdminSid).Value
    if ($script:adminSid -cne $expectedAdminSid) {
        throw 'AuditSecurity identity provisioning must run under the original Setup administrator.'
    }
    $script:serviceSid = Get-ServiceSid
    if (-not (Test-Path -LiteralPath $ProtectedApiSecretsDirectory -PathType Container)) {
        throw 'The installer-owned API secrets directory is missing before AuditSecurity identity provisioning.'
    }
    Assert-ExactAcl $ProtectedApiSecretsDirectory $true $expectedAdminSid $script:serviceSid

    $cipher = [System.IO.File]::ReadAllBytes($ClusterAdminSecretPath)
    $plain = $null
    try {
        $plain = [Security.Cryptography.ProtectedData]::Unprotect(
            $cipher, $null, [Security.Cryptography.DataProtectionScope]::LocalMachine)
        $secretBundleText = [Text.UTF8Encoding]::new($false, $true).GetString($plain)
        $secretBundle = $secretBundleText | ConvertFrom-Json
        $adminPassword = [string]$secretBundle.SuperuserPassword
        $secretBundleText = $null
        $secretBundle = $null
    } finally {
        [System.Array]::Clear($cipher, 0, $cipher.Length)
        if ($null -ne $plain) { [System.Array]::Clear($plain, 0, $plain.Length) }
    }
    if ([string]::IsNullOrWhiteSpace($adminPassword)) {
        throw 'The protected PostgreSQL cluster administrator secret is empty.'
    }

    $roleCount = [int](Invoke-Psql 'postgres' 'postgres' $adminPassword @"
SELECT count(*)::text
FROM pg_catalog.pg_roles
WHERE rolname IN (
    'audit_ingestion',
    'mdgsm_audit_ingestion_writer',
    'audit_delivery_worker',
    'mdgsm_audit_delivery_worker'
);
"@)
    $ingestionExists = Test-Path -LiteralPath $ingestionFile -PathType Leaf
    $workerExists = Test-Path -LiteralPath $workerFile -PathType Leaf
    $fileCount = [int]([int]$ingestionExists + [int]$workerExists)
    if ($roleCount -notin @(0, 4) -or $fileCount -notin @(0, 2) -or
        ($roleCount -eq 4 -and $fileCount -ne 2)) {
        throw 'AuditSecurity delivery identity state is partial; Repair will not adopt, rotate or recreate credentials.'
    }

    if ($fileCount -eq 0) {
        $ingestionPassword = New-Password
        $workerPassword = New-Password
        $ingestionConnection = 'Host=127.0.0.1;Port=' + [string]$Port +
            ';Database=mdgsm;Username=audit_ingestion;Password=' + $ingestionPassword +
            ';Timeout=15;Command Timeout=120;Pooling=true;Maximum Pool Size=20'
        $workerConnection = 'Host=127.0.0.1;Port=' + [string]$Port +
            ';Database=mdgsm;Username=audit_delivery_worker;Password=' + $workerPassword +
            ';Timeout=15;Command Timeout=120;Pooling=true;Maximum Pool Size=20'
        $createdIngestion = $false
        try {
            Protect-Text $ingestionConnection $ingestionFile $expectedAdminSid $script:serviceSid
            $createdIngestion = $true
            Protect-Text $workerConnection $workerFile $expectedAdminSid $script:serviceSid
        } catch {
            if ($createdIngestion -and (Test-Path -LiteralPath $ingestionFile)) {
                Remove-Item -LiteralPath $ingestionFile -Force -ErrorAction SilentlyContinue
            }
            if (Test-Path -LiteralPath $workerFile) {
                Remove-Item -LiteralPath $workerFile -Force -ErrorAction SilentlyContinue
            }
            throw
        }
    }

    $ingestionPassword = Get-PasswordFromProtectedConnection $ingestionFile 'audit_ingestion' $expectedAdminSid $script:serviceSid
    $workerPassword = Get-PasswordFromProtectedConnection $workerFile 'audit_delivery_worker' $expectedAdminSid $script:serviceSid

    if ($roleCount -eq 0) {
        $null = Invoke-Psql 'postgres' 'postgres' $adminPassword '' $ProvisioningSqlPath @{
            MDGSM_AUDIT_INGESTION_PASSWORD = $ingestionPassword
            MDGSM_AUDIT_WORKER_PASSWORD = $workerPassword
        }
    }

    $roleContract = Invoke-Psql 'postgres' 'postgres' $adminPassword @'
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
        throw 'AuditSecurity LOGIN attributes or exact SET-only membership contract failed.'
    }

    $null = Invoke-Psql 'postgres' 'postgres' $adminPassword "GRANT CONNECT ON DATABASE mdgsm TO audit_ingestion, audit_delivery_worker;"

    $ingestionIdentity = Invoke-Psql 'mdgsm' 'audit_ingestion' $ingestionPassword "SELECT session_user || '|' || current_user || '|' || current_database();"
    if ($ingestionIdentity -cne 'audit_ingestion|audit_ingestion|mdgsm') {
        throw 'AuditSecurity ingestion LOGIN could not prove its exact live PostgreSQL identity.'
    }
    $ingestionSetRole = Invoke-Psql 'mdgsm' 'audit_ingestion' $ingestionPassword "SET ROLE mdgsm_audit_ingestion_writer; SELECT session_user || '|' || current_user; RESET ROLE;"
    if ($ingestionSetRole -cne 'audit_ingestion|mdgsm_audit_ingestion_writer') {
        throw ('AuditSecurity ingestion LOGIN could not enter its exact NOLOGIN capability role. Result=' + $ingestionSetRole)
    }

    $workerIdentity = Invoke-Psql 'mdgsm' 'audit_delivery_worker' $workerPassword "SELECT session_user || '|' || current_user || '|' || current_database();"
    if ($workerIdentity -cne 'audit_delivery_worker|audit_delivery_worker|mdgsm') {
        throw 'AuditSecurity worker LOGIN could not prove its exact live PostgreSQL identity.'
    }
    $workerSetRole = Invoke-Psql 'mdgsm' 'audit_delivery_worker' $workerPassword "SET ROLE mdgsm_audit_delivery_worker; SELECT session_user || '|' || current_user; RESET ROLE;"
    if ($workerSetRole -cne 'audit_delivery_worker|mdgsm_audit_delivery_worker') {
        throw ('AuditSecurity worker LOGIN could not enter its exact NOLOGIN capability role. Result=' + $workerSetRole)
    }

    Write-Output 'PASS: AuditSecurity ingestion and Outbox worker LOGINs use separate DPAPI LocalMachine files with exact Admin/SYSTEM/MDGsmApi ACLs and SET-only NOLOGIN capability roles.'
} finally {
    $adminPassword = $null
    $ingestionPassword = $null
    $workerPassword = $null
}
