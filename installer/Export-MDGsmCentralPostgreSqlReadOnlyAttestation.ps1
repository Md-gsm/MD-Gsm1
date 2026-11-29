[CmdletBinding()]
param(
    [string] $OutputPath = (Join-Path (Join-Path $env:ProgramData 'MD-Gsm\Attestations') (
        'postgresql-api-readonly-' + [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ') + '.json')),
    [switch] $OperatorConfirmsDesignatedCentralHost
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Security -ErrorAction Stop

$serviceName = 'MDGsmApi'
$connectionFile = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
$statePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'

function Assert-ElevatedAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Read-only PostgreSQL attestation requires an elevated local administrator to inspect protected installer state.'
    }
}

function Get-ServiceSid([string] $Name) {
    $output = & (Join-Path $env:windir 'System32\sc.exe') showsid $Name 2>&1
    if ($LASTEXITCODE -ne 0) { throw ("Service Control Manager could not resolve the service SID for " + $Name + ".") }
    $match = [regex]::Match(($output -join [Environment]::NewLine), 'S-1-5-80-(?:[0-9]+-){4}[0-9]+')
    if (-not $match.Success) { throw ("Service Control Manager returned no service SID for " + $Name + ".") }
    return $match.Value
}

function Get-Sid([System.Security.Principal.IdentityReference] $IdentityReference) {
    try { return $IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value }
    catch { return [string]$IdentityReference.Value }
}

function Protect-AttestationDirectory([string] $Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
    }
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Attestation output directory protection requires an elevated local administrator.'
    }
    $adminSid = $identity.User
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
    [System.IO.Directory]::SetAccessControl($Path, $acl)
}

function Unprotect-ConnectionString([string] $Path, [string] $InstallerSid) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw 'The protected API database connection file is missing.'
    }

    $acl = Get-Acl -LiteralPath $Path
    $serviceSid = Get-ServiceSid $serviceName
    $systemSid = 'S-1-5-18'
    try {
        $expectedInstallerSid = [System.Security.Principal.SecurityIdentifier]::new($InstallerSid).Value
    }
    catch {
        throw 'The installer state does not contain a valid provisioning administrator SID for the protected credential ACL.'
    }
    $allowedSids = @($serviceSid, $systemSid, $expectedInstallerSid) | Select-Object -Unique
    $access = @($acl.Access)

    if (-not $acl.AreAccessRulesProtected) {
        throw 'The protected API connection file inherits ACLs; explicit protected ACLs are required.'
    }
    foreach ($ace in $access) {
        $sid = Get-Sid $ace.IdentityReference
        if ($ace.IsInherited -or
            $ace.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow -or
            $allowedSids -notcontains $sid) {
            throw 'The protected API connection file contains an inherited, denied, or unapproved ACL entry.'
        }
    }

    $serviceAces = @($access | Where-Object { (Get-Sid $_.IdentityReference) -eq $serviceSid })
    $systemAces = @($access | Where-Object { (Get-Sid $_.IdentityReference) -eq $systemSid })
    $installerAces = @($access | Where-Object { (Get-Sid $_.IdentityReference) -eq $expectedInstallerSid })
    if ($serviceAces.Count -ne 1 -or $systemAces.Count -ne 1 -or $installerAces.Count -ne 1) {
        throw 'The protected API connection file must contain exactly one service, SYSTEM and original installer identity ACL entry.'
    }

    $readRights = [int][System.Security.AccessControl.FileSystemRights]::Read
    $synchronizeRights = [int][System.Security.AccessControl.FileSystemRights]::Synchronize
    $expectedServiceReadRights = $readRights -bor $synchronizeRights
    $fullControlRights = [int][System.Security.AccessControl.FileSystemRights]::FullControl
    if ([int]$serviceAces[0].FileSystemRights -ne $expectedServiceReadRights -or
        [int]$systemAces[0].FileSystemRights -ne $fullControlRights -or
        [int]$installerAces[0].FileSystemRights -ne $fullControlRights) {
        throw ('The protected API connection file ACL rights are not exact: service must be Read plus Synchronize (mask ' +
            $expectedServiceReadRights + '); SYSTEM and original installer must have FullControl.')
    }
    $ownerSid = $acl.GetOwner([System.Security.Principal.SecurityIdentifier]).Value
    if ($ownerSid -cne $expectedInstallerSid) {
        throw 'The protected API connection file owner does not match the recorded original provisioning administrator.'
    }

    $cipher = [System.IO.File]::ReadAllBytes($Path)
    $plain = $null
    try {
        $plain = [System.Security.Cryptography.ProtectedData]::Unprotect(
            $cipher, $null, [System.Security.Cryptography.DataProtectionScope]::LocalMachine)
        $protectedText = [System.Text.Encoding]::UTF8.GetString($plain)
        return [pscustomobject]@{
            ConnectionString = $protectedText
            OwnerSid = $ownerSid
            FileAcl = @($acl.Access | ForEach-Object {
                $rightsMask = [int]$_.FileSystemRights
                $rightsLabel = [string]$_.FileSystemRights
                if ($rightsMask -eq $expectedServiceReadRights) {
                    $rightsLabel = 'Read'
                }
                [pscustomobject]@{
                    Sid = (Get-Sid $_.IdentityReference)
                    Rights = $rightsLabel
                    RightsMask = $rightsMask
                    AccessType = [string]$_.AccessControlType
                    Inherited = [bool]$_.IsInherited
                }
            })
        }
    }
    finally {
        [System.Array]::Clear($cipher, 0, $cipher.Length)
        if ($null -ne $plain) { [System.Array]::Clear($plain, 0, $plain.Length) }
    }
}

function Invoke-ApiLoginReadOnlyCatalog([string] $PsqlPath, [string] $Port, [string] $Password, [string] $SqlPath) {
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $PsqlPath
    $startInfo.Arguments = '-X -w -h 127.0.0.1 -p ' + $Port +
        ' -U mdgsm_api_runtime -d mdgsm -v ON_ERROR_STOP=1 -t -A -q -f "' + $SqlPath + '"'
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.EnvironmentVariables['PGPASSWORD'] = $Password

    $process = New-Object System.Diagnostics.Process
    try {
        $process.StartInfo = $startInfo
        if (-not $process.Start()) { throw 'The PostgreSQL read-only catalog query could not be started.' }
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        $process.WaitForExit()
        $stdout = $stdoutTask.GetAwaiter().GetResult()
        $stderr = $stderrTask.GetAwaiter().GetResult()
        if ($process.ExitCode -ne 0) {
            throw ("The API LOGIN read-only catalog query failed (psql exit " + $process.ExitCode + "). No raw diagnostics or credentials were retained.")
        }
        try { return ($stdout | ConvertFrom-Json -ErrorAction Stop) }
        catch { throw 'The API LOGIN read-only catalog query did not return valid JSON evidence.' }
    }
    finally {
        $startInfo.EnvironmentVariables.Remove('PGPASSWORD')
        $process.Dispose()
    }
}

Assert-ElevatedAdministrator

$service = Get-CimInstance -ClassName Win32_Service -Filter "Name='$serviceName'" -ErrorAction Stop
if ($service.State -ne 'Running' -or
    -not [string]::Equals([string]$service.StartName, 'NT AUTHORITY\LocalService', [System.StringComparison]::OrdinalIgnoreCase)) {
    throw 'The MDGsmApi Windows service is not running under the approved LocalService identity.'
}

$state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
if ($state.Status -ne 'ready' -or $state.DatabaseName -ne 'mdgsm' -or
    $state.RuntimeLogin -ne 'mdgsm_api_runtime' -or [int]$state.PostgreSqlMajor -ne 18 -or
    [string]$state.PostgreSqlFullVersion -ne '18.7' -or
    [string]$state.ServiceStartName -ne 'NT AUTHORITY\LocalService' -or
    [string]$state.PostgreSqlSystemIdentifier -notmatch '^\d{10,20}
    throw 'The local PostgreSQL installer state is incomplete or does not carry the immutable cluster identity.'
}

$pgRoot = Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18'
$psqlPath = Join-Path $pgRoot 'bin\psql.exe'
$pgControlDataPath = Join-Path $pgRoot 'bin\pg_controldata.exe'
$pgDataDirectory = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18') 'data'
if (-not (Test-Path -LiteralPath $psqlPath -PathType Leaf) -or
    -not (Test-Path -LiteralPath $pgControlDataPath -PathType Leaf)) {
    throw 'The managed PostgreSQL psql or pg_controldata executable is missing.'
}

# Independently bind the running Windows service to the product binary/data paths
# and read PostgreSQL's on-disk immutable system identifier. This avoids treating
# the installer state marker alone as evidence of the currently installed cluster.
$postgresService = Get-CimInstance -ClassName Win32_Service -Filter "Name='MDGsmPostgreSQL18'" -ErrorAction Stop
$expectedPgCtlPath = [System.IO.Path]::GetFullPath((Join-Path $pgRoot 'bin\pg_ctl.exe'))
$servicePath = [string]$postgresService.PathName
if ($postgresService.State -ne 'Running' -or
    -not [string]::Equals(([string]$postgresService.StartName).Trim(), 'NT AUTHORITY\LocalService', [StringComparison]::OrdinalIgnoreCase) -or
    $servicePath -notmatch [regex]::Escape($expectedPgCtlPath) -or
    $servicePath -notmatch [regex]::Escape([System.IO.Path]::GetFullPath($pgDataDirectory))) {
    throw 'The live PostgreSQL Windows service is not bound to the product LocalService identity, binary and data directory.'
}
$postgresServiceSidType = & (Join-Path $env:windir 'System32\sc.exe') qsidtype 'MDGsmPostgreSQL18' 2>&1
if ($LASTEXITCODE -ne 0 -or -not (($postgresServiceSidType -join ' ') -match '(?i)UNRESTRICTED')) {
    throw 'The PostgreSQL service does not have its dedicated unrestricted service SID enabled.'
}

$controlDataOutput = & $pgControlDataPath $pgDataDirectory 2>$null
$controlDataExitCode = $LASTEXITCODE
$systemIdentifierMatch = [regex]::Match((@($controlDataOutput) -join [Environment]::NewLine), '(?m)^\s*Database system identifier:\s*(\d{10,20})\s*$')
if ($controlDataExitCode -ne 0 -or -not $systemIdentifierMatch.Success) {
    throw 'pg_controldata could not read a valid PostgreSQL system identifier from the product data directory.'
}
$onDiskSystemIdentifier = $systemIdentifierMatch.Groups[1].Value
if ($onDiskSystemIdentifier -cne [string]$state.PostgreSqlSystemIdentifier) {
    throw 'The on-disk PostgreSQL system identifier does not match the immutable installer state marker.'
}

# Verify the product data-root DACL independently from the API connection-secret
# DACL. The PostgreSQL OS service may Modify its data root but must not be able
# to change ACLs/ownership; only the original installer and SYSTEM get FullControl.
$expectedInstallerSid = [System.Security.Principal.SecurityIdentifier]::new([string]$state.ProvisioningAdminSid).Value
$postgresServiceSid = Get-ServiceSid 'MDGsmPostgreSQL18'
$postgresDataRoot = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL') '18'
$postgresDataRootAcl = Get-Acl -LiteralPath $postgresDataRoot -ErrorAction Stop
$postgresDataRootOwnerSid = $postgresDataRootAcl.GetOwner([System.Security.Principal.SecurityIdentifier]).Value
$postgresSystemSid = 'S-1-5-18'
$postgresAllowedSids = @($expectedInstallerSid, $postgresSystemSid, $postgresServiceSid)
$postgresDataRootAces = @($postgresDataRootAcl.Access)
if (-not $postgresDataRootAcl.AreAccessRulesProtected -or $postgresDataRootOwnerSid -cne $expectedInstallerSid) {
    throw 'The PostgreSQL data-root directory must have protected ACLs and remain owned by the original provisioning administrator.'
}
foreach ($ace in $postgresDataRootAces) {
    $sid = Get-Sid $ace.IdentityReference
    if ($ace.IsInherited -or
        $ace.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow -or
        $postgresAllowedSids -notcontains $sid) {
        throw 'The PostgreSQL data-root directory contains an inherited, denied, or unapproved ACL entry.'
    }
}
$postgresAdminAces = @($postgresDataRootAces | Where-Object { (Get-Sid $_.IdentityReference) -eq $expectedInstallerSid })
$postgresSystemAces = @($postgresDataRootAces | Where-Object { (Get-Sid $_.IdentityReference) -eq $postgresSystemSid })
$postgresServiceAces = @($postgresDataRootAces | Where-Object { (Get-Sid $_.IdentityReference) -eq $postgresServiceSid })
if ($postgresAdminAces.Count -ne 1 -or $postgresSystemAces.Count -ne 1 -or $postgresServiceAces.Count -ne 1) {
    throw 'The PostgreSQL data-root ACL must contain exactly one original installer, SYSTEM and service-account entry.'
}
$fullControlRights = [int][System.Security.AccessControl.FileSystemRights]::FullControl
$modifyRights = [int][System.Security.AccessControl.FileSystemRights]::Modify
$synchronizeRights = [int][System.Security.AccessControl.FileSystemRights]::Synchronize
# FileSystemAccessRule automatically adds Synchronize to allowed ACEs that
# require create-file/create-directory operations. Compare the complete
# canonical mask instead of incorrectly rejecting that required standard bit.
$expectedServiceRights = $modifyRights -bor $synchronizeRights
if ([int]$postgresAdminAces[0].FileSystemRights -ne $fullControlRights -or
    [int]$postgresSystemAces[0].FileSystemRights -ne $fullControlRights -or
    [int]$postgresServiceAces[0].FileSystemRights -ne $expectedServiceRights) {
    throw 'The PostgreSQL data-root ACL rights are not exact: installer/SYSTEM FullControl and service Modify plus Synchronize are required.'
}
# The operating-system identity is the built-in LocalService account; the only
# write-capable data-root ACE is the dedicated PostgreSQL service SID, not the
# shared LocalService account SID. This avoids granting access to peer services.
$postgresDataRootAclEvidence = @($postgresDataRootAces | ForEach-Object {
    $rightsMask = [int]$_.FileSystemRights
    $rightsLabel = [string]$_.FileSystemRights
    if ($rightsMask -eq $expectedServiceRights) { $rightsLabel = 'Modify' }
    [ordered]@{
        sid = (Get-Sid $_.IdentityReference)
        rights = $rightsLabel
        rightsMask = $rightsMask
        accessType = [string]$_.AccessControlType
        inherited = [bool]$_.IsInherited
    }
})

# Verify the actual cluster directory independently: applying a parent DACL
# does not retroactively grant inherited ACEs to an already-created child.
$postgresDataDirectoryAcl = Get-Acl -LiteralPath $pgDataDirectory -ErrorAction Stop
$postgresDataDirectoryOwnerSid = $postgresDataDirectoryAcl.GetOwner([System.Security.Principal.SecurityIdentifier]).Value
$postgresDataDirectoryAces = @($postgresDataDirectoryAcl.Access)
if (-not $postgresDataDirectoryAcl.AreAccessRulesProtected -or
    $postgresDataDirectoryOwnerSid -cne $expectedInstallerSid) {
    throw 'The PostgreSQL cluster directory must have protected ACLs and remain owned by the original provisioning administrator.'
}
foreach ($ace in $postgresDataDirectoryAces) {
    $sid = Get-Sid $ace.IdentityReference
    if ($ace.IsInherited -or
        $ace.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow -or
        $postgresAllowedSids -notcontains $sid) {
        throw 'The PostgreSQL cluster directory contains an inherited, denied, or unapproved ACL entry.'
    }
}
$dataDirectoryInstallerAces = @($postgresDataDirectoryAces | Where-Object { (Get-Sid $_.IdentityReference) -eq $expectedInstallerSid })
$dataDirectorySystemAces = @($postgresDataDirectoryAces | Where-Object { (Get-Sid $_.IdentityReference) -eq $postgresSystemSid })
$dataDirectoryServiceAces = @($postgresDataDirectoryAces | Where-Object { (Get-Sid $_.IdentityReference) -eq $postgresServiceSid })
if ($dataDirectoryInstallerAces.Count -ne 1 -or $dataDirectorySystemAces.Count -ne 1 -or $dataDirectoryServiceAces.Count -ne 1 -or
    [int]$dataDirectoryInstallerAces[0].FileSystemRights -ne $fullControlRights -or
    [int]$dataDirectorySystemAces[0].FileSystemRights -ne $fullControlRights -or
    [int]$dataDirectoryServiceAces[0].FileSystemRights -ne $expectedServiceRights) {
    throw 'The PostgreSQL cluster directory ACL must be exactly installer/SYSTEM FullControl and dedicated service Modify plus Synchronize.'
}
$postgresDataDirectoryAclEvidence = @($postgresDataDirectoryAces | ForEach-Object {
    $rightsMask = [int]$_.FileSystemRights
    $rightsLabel = if ($rightsMask -eq $expectedServiceRights) { 'Modify' } else { [string]$_.FileSystemRights }
    [ordered]@{
        sid = (Get-Sid $_.IdentityReference)
        rights = $rightsLabel
        rightsMask = $rightsMask
        accessType = [string]$_.AccessControlType
        inherited = [bool]$_.IsInherited
    }
})

$protectedConnection = Unprotect-ConnectionString $connectionFile ([string]$state.ProvisioningAdminSid)

$connectionString = [string]$protectedConnection.ConnectionString
$connectionFileAcl = @($protectedConnection.FileAcl)
$pattern = '^Host=127\.0\.0\.1;Port=(\d{4,5});Database=mdgsm;Username=mdgsm_api_runtime;Password=([A-Za-z0-9_-]{40,80});Timeout=15;Command Timeout=30;Pooling=true$'
if ($connectionString -notmatch $pattern -or [int]$Matches[1] -ne [int]$state.Port) {
    throw 'The protected API connection string does not match the fixed local PostgreSQL runtime identity.'
}
$apiPassword = [string]$Matches[2]
$reportDirectory = [System.IO.Path]::GetDirectoryName([System.IO.Path]::GetFullPath($OutputPath))
Protect-AttestationDirectory $reportDirectory
$sqlPath = Join-Path $reportDirectory ('catalog-readonly-' + [Guid]::NewGuid().ToString('N') + '.sql')
$serviceSid = Get-ServiceSid $serviceName
$targetDesignation = if ($OperatorConfirmsDesignatedCentralHost) {
    'OPERATOR_CONFIRMED_DESIGNATED_CENTRAL_HOST'
} else {
    'NOT_CONFIRMED_BY_SCRIPT'
}

$sql = @'
BEGIN READ ONLY;
SELECT pg_catalog.jsonb_pretty(pg_catalog.jsonb_build_object(
    'evidenceScope', 'API_LOGIN_READ_ONLY_CATALOG',
    'transactionReadOnly', pg_catalog.current_setting('transaction_read_only'),
    'identity', pg_catalog.jsonb_build_object(
        'session_user', session_user,
        'current_user', current_user,
        'database', current_database(),
        'server_version', pg_catalog.version(),
        'server_version_num', pg_catalog.current_setting('server_version_num'),
        'server_address', pg_catalog.host(pg_catalog.inet_server_addr()),
        'server_port', pg_catalog.inet_server_port(),
        'transaction_isolation', pg_catalog.current_setting('transaction_isolation')
    ),
    'database', (
        SELECT pg_catalog.jsonb_build_object(
            'name', d.datname,
            'owner', pg_catalog.pg_get_userbyid(d.datdba),
            'acl', d.datacl::text,
            'encoding', pg_catalog.pg_encoding_to_char(d.encoding),
            'collation', d.datcollate,
            'character_type', d.datctype,
            'allow_connections', d.datallowconn
        )
        FROM pg_catalog.pg_database d
        WHERE d.datname = pg_catalog.current_database()
    ),
    'roles', COALESCE((
        SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'name', r.rolname,
            'can_login', r.rolcanlogin,
            'superuser', r.rolsuper,
            'create_database', r.rolcreatedb,
            'create_role', r.rolcreaterole,
            'replication', r.rolreplication,
            'bypass_rls', r.rolbypassrls,
            'inherit', r.rolinherit,
            'connection_limit', r.rolconnlimit,
            'valid_until', r.rolvaliduntil,
            'configuration', r.rolconfig
        ) ORDER BY r.rolname)
        FROM pg_catalog.pg_roles r
        WHERE r.rolname IN (
            session_user, 'mdgsm_runtime', 'mdgsm_schema_owner',
            'mdgsm_identity_bootstrap_fn_owner', 'mdgsm_bootstrap_executor',
            'migration_runner', 'postgres'
        )
    ), '[]'::jsonb),
    'role_memberships', COALESCE((
        SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'member', member.rolname,
            'granted_role', granted.rolname,
            'admin_option', m.admin_option,
            'inherit_option', m.inherit_option,
            'set_option', m.set_option
        ) ORDER BY member.rolname, granted.rolname)
        FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles member ON member.oid = m.member
        JOIN pg_catalog.pg_roles granted ON granted.oid = m.roleid
        WHERE member.rolname = session_user
           OR member.rolname IN ('mdgsm_bootstrap_executor','mdgsm_identity_bootstrap_fn_owner')
           OR granted.rolname IN ('mdgsm_bootstrap_executor','mdgsm_identity_bootstrap_fn_owner')
    ), '[]'::jsonb),
    'schemas', COALESCE((
        SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'name', n.nspname,
            'owner', pg_catalog.pg_get_userbyid(n.nspowner),
            'acl', n.nspacl::text,
            'effective_usage_for_session_user', pg_catalog.has_schema_privilege(session_user, n.oid, 'USAGE'),
            'effective_create_for_session_user', pg_catalog.has_schema_privilege(session_user, n.oid, 'CREATE'),
            'executor_usage', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_schema_privilege('mdgsm_bootstrap_executor', n.oid, 'USAGE') ELSE false END,
            'executor_create', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_schema_privilege('mdgsm_bootstrap_executor', n.oid, 'CREATE') ELSE false END,
            'function_owner_usage', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner')
                THEN pg_catalog.has_schema_privilege('mdgsm_identity_bootstrap_fn_owner', n.oid, 'USAGE') ELSE false END,
            'function_owner_create', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner')
                THEN pg_catalog.has_schema_privilege('mdgsm_identity_bootstrap_fn_owner', n.oid, 'CREATE') ELSE false END
        ) ORDER BY n.nspname)
        FROM pg_catalog.pg_namespace n
        WHERE n.nspname IN ('identity','identity_bootstrap','public')
    ), '[]'::jsonb),
    'relations', COALESCE((
        SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'schema', n.nspname,
            'name', c.relname,
            'kind', c.relkind::text,
            'owner', pg_catalog.pg_get_userbyid(c.relowner),
            'acl', c.relacl::text,
            'row_security_enabled', c.relrowsecurity,
            'row_security_forced', c.relforcerowsecurity,
            'effective_select_for_session_user', pg_catalog.has_table_privilege(session_user, c.oid, 'SELECT'),
            'effective_insert_for_session_user', pg_catalog.has_table_privilege(session_user, c.oid, 'INSERT'),
            'effective_update_for_session_user', pg_catalog.has_table_privilege(session_user, c.oid, 'UPDATE'),
            'effective_delete_for_session_user', pg_catalog.has_table_privilege(session_user, c.oid, 'DELETE'),
            'executor_select', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_table_privilege('mdgsm_bootstrap_executor', c.oid, 'SELECT') ELSE false END,
            'executor_insert', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_table_privilege('mdgsm_bootstrap_executor', c.oid, 'INSERT') ELSE false END,
            'executor_update', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_table_privilege('mdgsm_bootstrap_executor', c.oid, 'UPDATE') ELSE false END,
            'executor_delete', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_table_privilege('mdgsm_bootstrap_executor', c.oid, 'DELETE') ELSE false END
        ) ORDER BY n.nspname,c.relname)
        FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname IN ('identity','identity_bootstrap')
          AND c.relkind IN ('r','p','v','m','f')
    ), '[]'::jsonb),
    'sequences', COALESCE((
        SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'schema', n.nspname,
            'name', c.relname,
            'owner', pg_catalog.pg_get_userbyid(c.relowner),
            'acl', c.relacl::text,
            'effective_select_for_session_user', pg_catalog.has_sequence_privilege(session_user, c.oid, 'SELECT'),
            'effective_usage_for_session_user', pg_catalog.has_sequence_privilege(session_user, c.oid, 'USAGE'),
            'effective_update_for_session_user', pg_catalog.has_sequence_privilege(session_user, c.oid, 'UPDATE'),
            'executor_select', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_sequence_privilege('mdgsm_bootstrap_executor', c.oid, 'SELECT') ELSE false END,
            'executor_usage', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_sequence_privilege('mdgsm_bootstrap_executor', c.oid, 'USAGE') ELSE false END,
            'executor_update', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_sequence_privilege('mdgsm_bootstrap_executor', c.oid, 'UPDATE') ELSE false END
        ) ORDER BY n.nspname,c.relname)
        FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname IN ('identity','identity_bootstrap')
          AND c.relkind = 'S'
    ), '[]'::jsonb),
    'column_privileges', COALESCE((
        SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'schema', n.nspname,
            'relation', c.relname,
            'column', a.attname,
            'acl', a.attacl::text,
            'effective_select_for_session_user', pg_catalog.has_column_privilege(session_user, c.oid, a.attnum, 'SELECT'),
            'effective_insert_for_session_user', pg_catalog.has_column_privilege(session_user, c.oid, a.attnum, 'INSERT'),
            'effective_update_for_session_user', pg_catalog.has_column_privilege(session_user, c.oid, a.attnum, 'UPDATE'),
            'executor_select', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_column_privilege('mdgsm_bootstrap_executor', c.oid, a.attnum, 'SELECT') ELSE false END,
            'executor_insert', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_column_privilege('mdgsm_bootstrap_executor', c.oid, a.attnum, 'INSERT') ELSE false END,
            'executor_update', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_column_privilege('mdgsm_bootstrap_executor', c.oid, a.attnum, 'UPDATE') ELSE false END,
            'function_owner_select', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner')
                THEN pg_catalog.has_column_privilege('mdgsm_identity_bootstrap_fn_owner', c.oid, a.attnum, 'SELECT') ELSE false END,
            'function_owner_insert', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner')
                THEN pg_catalog.has_column_privilege('mdgsm_identity_bootstrap_fn_owner', c.oid, a.attnum, 'INSERT') ELSE false END,
            'function_owner_update', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner')
                THEN pg_catalog.has_column_privilege('mdgsm_identity_bootstrap_fn_owner', c.oid, a.attnum, 'UPDATE') ELSE false END
        ) ORDER BY n.nspname,c.relname,a.attnum)
        FROM pg_catalog.pg_attribute a
        JOIN pg_catalog.pg_class c ON c.oid = a.attrelid
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname IN ('identity','identity_bootstrap')
          AND c.relkind IN ('r','p','v','m','f')
          AND a.attnum > 0
          AND NOT a.attisdropped
    ), '[]'::jsonb),
    'routines', COALESCE((
        SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'schema', n.nspname,
            'name', p.proname,
            'identity_arguments', pg_catalog.pg_get_function_identity_arguments(p.oid),
            'owner', pg_catalog.pg_get_userbyid(p.proowner),
            'volatility', p.provolatile::text,
            'security_definer', p.prosecdef,
            'configuration', p.proconfig,
            'acl', p.proacl::text,
            'effective_execute_for_session_user', pg_catalog.has_function_privilege(session_user, p.oid, 'EXECUTE'),
            'effective_execute_for_executor', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_function_privilege('mdgsm_bootstrap_executor', p.oid, 'EXECUTE') ELSE false END,
            'public_execute', COALESCE((
                SELECT pg_catalog.bool_or(x.grantee = 0 AND x.privilege_type = 'EXECUTE')
                FROM pg_catalog.aclexplode(COALESCE(p.proacl, pg_catalog.acldefault('f', p.proowner))) x
            ), false),
            'definition', pg_catalog.pg_get_functiondef(p.oid)
        ) ORDER BY n.nspname,p.proname,pg_catalog.pg_get_function_identity_arguments(p.oid))
        FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'identity_bootstrap'
           OR p.proname IN ('issue_initial_owner_challenge_v1','claim_initial_product_owner_v1')
    ), '[]'::jsonb),
    'effective_bootstrap_capabilities', pg_catalog.jsonb_build_object(
        'identity_schema_exists', EXISTS (SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname='identity'),
        'identity_bootstrap_schema_exists', EXISTS (SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap'),
        'identity_bootstrap_schema_usage', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap')
            THEN pg_catalog.has_schema_privilege(session_user, 'identity_bootstrap', 'USAGE') ELSE false END,
        'executor_role_exists', EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor'),
        'executor_set_capability', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
            THEN pg_catalog.pg_has_role(session_user, (SELECT oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor'), 'SET') ELSE false END,
        'issue_routine_exists', EXISTS (
            SELECT 1 FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
            WHERE n.nspname='identity_bootstrap' AND p.proname='issue_initial_owner_challenge_v1'),
        'claim_routine_exists', EXISTS (
            SELECT 1 FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
            WHERE n.nspname='identity_bootstrap' AND p.proname='claim_initial_product_owner_v1')
    )
));
COMMIT;
'@

try {
    [System.IO.File]::WriteAllText($sqlPath, $sql, [System.Text.UTF8Encoding]::new($false))
    $databaseEvidence = Invoke-ApiLoginReadOnlyCatalog $psqlPath ([string]$state.Port) $apiPassword $sqlPath

    # Keep function bodies out of the evidence file. Store a SHA-256 digest of
    # each catalog definition so the reviewer can compare exact source versions
    # without distributing implementation text with the deployment attestation.
    foreach ($routine in @($databaseEvidence.routines)) {
        if ($null -ne $routine -and $routine.PSObject.Properties.Name -contains 'definition') {
            $definitionBytes = [System.Text.Encoding]::UTF8.GetBytes([string]$routine.definition)
            $definitionSha = [System.Security.Cryptography.SHA256]::Create()
            try {
                $routine | Add-Member -MemberType NoteProperty -Name definitionSha256 -Value (
                    [System.BitConverter]::ToString($definitionSha.ComputeHash($definitionBytes)).Replace('-', '').ToLowerInvariant()) -Force
            }
            finally {
                [System.Array]::Clear($definitionBytes, 0, $definitionBytes.Length)
                $definitionSha.Dispose()
            }
            $routine.PSObject.Properties.Remove('definition')
        }
    }

    if ($databaseEvidence.evidenceScope -ne 'API_LOGIN_READ_ONLY_CATALOG' -or
        $databaseEvidence.transactionReadOnly -ne 'on' -or
        $databaseEvidence.identity.session_user -ne 'mdgsm_api_runtime' -or
        $databaseEvidence.identity.current_user -ne 'mdgsm_api_runtime' -or
        $databaseEvidence.identity.database -ne 'mdgsm' -or
        ([int]$databaseEvidence.identity.server_version_num -lt 180000 -or [int]$databaseEvidence.identity.server_version_num -ge 190000) -or
        $databaseEvidence.identity.server_address -ne '127.0.0.1' -or
        [int]$databaseEvidence.identity.server_port -ne [int]$state.Port) {
        throw 'The live API LOGIN identity tuple did not match the central PostgreSQL runtime requirements.'
    }

    $report = [ordered]@{
        schemaVersion = 1
        evidenceScope = 'HOST_LOCAL_INSTALLATION_READ_ONLY_ATTESTATION'
        collectedAtUtc = [DateTime]::UtcNow.ToString('o')
        targetDesignation = $targetDesignation
        machine = [ordered]@{
            computerName = $env:COMPUTERNAME
            domain = $env:USERDOMAIN
            operatingSystem = (Get-CimInstance -ClassName Win32_OperatingSystem).Caption
            githubActionsRunner = ($env:GITHUB_ACTIONS -eq 'true')
        }
        windowsService = [ordered]@{
            name = $serviceName
            state = [string]$service.State
            startName = [string]$service.StartName
            serviceSid = $serviceSid
        }
        postgresqlService = [ordered]@{
            name = [string]$postgresService.Name
            state = [string]$postgresService.State
            startName = [string]$postgresService.StartName
            serviceSid = $postgresServiceSid
            serviceSidType = (($postgresServiceSidType -join ' ') -replace '\s+', ' ').Trim()
            serviceBinaryPath = $servicePath
            expectedBinaryPath = $expectedPgCtlPath
            expectedDataDirectory = $pgDataDirectory
        }
        onDiskClusterIdentity = [ordered]@{
            method = 'pg_controldata'
            systemIdentifier = $onDiskSystemIdentifier
            dataDirectory = $pgDataDirectory
            executable = $pgControlDataPath
        }
        postgresqlDataRootAcl = [ordered]@{
            path = $postgresDataRoot
            ownerSid = $postgresDataRootOwnerSid
            serviceAccountSid = $postgresServiceSid
            serviceAccountIsLocalAdministrator = $false
            accessControlEntries = $postgresDataRootAclEvidence
        }
        postgresqlDataDirectoryAcl = [ordered]@{
            path = $pgDataDirectory
            ownerSid = $postgresDataDirectoryOwnerSid
            serviceAccountSid = $postgresServiceSid
            accessControlEntries = $postgresDataDirectoryAclEvidence
        }
        protectedConnectionFileOwnerSid = [string]$protectedConnection.OwnerSid
        protectedConnectionFileAcl = $connectionFileAcl
        installerState = [ordered]@{
            databaseName = [string]$state.DatabaseName
            runtimeLogin = [string]$state.RuntimeLogin
            postgreSqlMajor = [int]$state.PostgreSqlMajor
            port = [int]$state.Port
            postgreSqlSystemIdentifier = [string]$state.PostgreSqlSystemIdentifier
            runtimeIdentityVerifiedAtUtc = [string]$state.RuntimeIdentityVerifiedAtUtc
        }
        database = $databaseEvidence
        statement = 'Catalog-only queries executed inside BEGIN READ ONLY / COMMIT using session_user mdgsm_api_runtime. No DDL, DML, role changes, migration, or schema writes were issued.'
    }

    $json = $report | ConvertTo-Json -Depth 24
    $tempOutput = $OutputPath + '.tmp'
    [System.IO.File]::WriteAllText($tempOutput, $json, [System.Text.UTF8Encoding]::new($false))
    $fileAcl = [System.Security.AccessControl.FileSecurity]::new()
    $currentSid = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $systemSid = [Security.Principal.SecurityIdentifier]::new('S-1-5-18')
    $fileAcl.SetAccessRuleProtection($true, $false)
    $fileAcl.SetOwner($currentSid)
    foreach ($sid in @($currentSid, $systemSid)) {
        $rule = [System.Security.AccessControl.FileSystemAccessRule]::new(
            $sid, [System.Security.AccessControl.FileSystemRights]::FullControl,
            [System.Security.AccessControl.AccessControlType]::Allow)
        $fileAcl.AddAccessRule($rule)
    }
    [System.IO.File]::SetAccessControl($tempOutput, $fileAcl)
    if (Test-Path -LiteralPath $OutputPath) { throw 'The read-only attestation output already exists; refusing to overwrite evidence.' }
    [System.IO.File]::Move($tempOutput, $OutputPath)

    $reportHash = (Get-FileHash -LiteralPath $OutputPath -Algorithm SHA256).Hash.ToLowerInvariant()
    Write-Output ('ATTESTATION_FILE=' + $OutputPath)
    Write-Output ('ATTESTATION_SHA256=' + $reportHash)
    Write-Output 'API PostgreSQL identity verified: session_user=mdgsm_api_runtime; current_user=mdgsm_api_runtime; database=mdgsm; major=18; server=127.0.0.1.'
    Write-Output 'All PostgreSQL catalog queries ran in a READ ONLY transaction under the API LOGIN.'
}
finally {
    if (Test-Path -LiteralPath $sqlPath) { Remove-Item -LiteralPath $sqlPath -Force -ErrorAction SilentlyContinue }
    if (Test-Path -LiteralPath ($OutputPath + '.tmp')) { Remove-Item -LiteralPath ($OutputPath + '.tmp') -Force -ErrorAction SilentlyContinue }
    $apiPassword = $null
    $connectionString = $null
    $protectedConnection = $null
    $databaseEvidence = $null
}
) {
    throw 'The local PostgreSQL installer state is incomplete or does not carry the immutable cluster identity.'
}

$pgRoot = Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18'
$psqlPath = Join-Path $pgRoot 'bin\psql.exe'
$pgControlDataPath = Join-Path $pgRoot 'bin\pg_controldata.exe'
$pgDataDirectory = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18') 'data'
if (-not (Test-Path -LiteralPath $psqlPath -PathType Leaf) -or
    -not (Test-Path -LiteralPath $pgControlDataPath -PathType Leaf)) {
    throw 'The managed PostgreSQL psql or pg_controldata executable is missing.'
}

# Independently bind the running Windows service to the product binary/data paths
# and read PostgreSQL's on-disk immutable system identifier. This avoids treating
# the installer state marker alone as evidence of the currently installed cluster.
$postgresService = Get-CimInstance -ClassName Win32_Service -Filter "Name='MDGsmPostgreSQL18'" -ErrorAction Stop
$expectedPgCtlPath = [System.IO.Path]::GetFullPath((Join-Path $pgRoot 'bin\pg_ctl.exe'))
$servicePath = [string]$postgresService.PathName
if ($postgresService.State -ne 'Running' -or
    [string]$postgresService.StartName -notmatch '(?i)(^|\\)MDGsmPgSvc$' -or
    $servicePath -notmatch [regex]::Escape($expectedPgCtlPath) -or
    $servicePath -notmatch [regex]::Escape([System.IO.Path]::GetFullPath($pgDataDirectory))) {
    throw 'The live PostgreSQL Windows service is not bound to the product-owned MDGsmPgSvc account, binary and data directory.'
}

$controlDataOutput = & $pgControlDataPath $pgDataDirectory 2>$null
$controlDataExitCode = $LASTEXITCODE
$systemIdentifierMatch = [regex]::Match((@($controlDataOutput) -join [Environment]::NewLine), '(?m)^\s*Database system identifier:\s*(\d{10,20})\s*$')
if ($controlDataExitCode -ne 0 -or -not $systemIdentifierMatch.Success) {
    throw 'pg_controldata could not read a valid PostgreSQL system identifier from the product data directory.'
}
$onDiskSystemIdentifier = $systemIdentifierMatch.Groups[1].Value
if ($onDiskSystemIdentifier -cne [string]$state.PostgreSqlSystemIdentifier) {
    throw 'The on-disk PostgreSQL system identifier does not match the immutable installer state marker.'
}

# Verify the product data-root DACL independently from the API connection-secret
# DACL. The PostgreSQL OS service may Modify its data root but must not be able
# to change ACLs/ownership; only the original installer and SYSTEM get FullControl.
$expectedInstallerSid = [System.Security.Principal.SecurityIdentifier]::new([string]$state.ProvisioningAdminSid).Value
$postgresServiceUser = Get-LocalUser -Name 'MDGsmPgSvc' -ErrorAction Stop
if (-not [bool]$postgresServiceUser.Enabled) {
    throw 'The product PostgreSQL service account is disabled; refusing to attest a non-running managed identity.'
}
$postgresServiceSid = $postgresServiceUser.SID.Value
$postgresDataRoot = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL') '18'
$postgresDataRootAcl = Get-Acl -LiteralPath $postgresDataRoot -ErrorAction Stop
$postgresDataRootOwnerSid = $postgresDataRootAcl.GetOwner([System.Security.Principal.SecurityIdentifier]).Value
$postgresSystemSid = 'S-1-5-18'
$postgresAllowedSids = @($expectedInstallerSid, $postgresSystemSid, $postgresServiceSid)
$postgresDataRootAces = @($postgresDataRootAcl.Access)
if (-not $postgresDataRootAcl.AreAccessRulesProtected -or $postgresDataRootOwnerSid -cne $expectedInstallerSid) {
    throw 'The PostgreSQL data-root directory must have protected ACLs and remain owned by the original provisioning administrator.'
}
foreach ($ace in $postgresDataRootAces) {
    $sid = Get-Sid $ace.IdentityReference
    if ($ace.IsInherited -or
        $ace.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow -or
        $postgresAllowedSids -notcontains $sid) {
        throw 'The PostgreSQL data-root directory contains an inherited, denied, or unapproved ACL entry.'
    }
}
$postgresAdminAces = @($postgresDataRootAces | Where-Object { (Get-Sid $_.IdentityReference) -eq $expectedInstallerSid })
$postgresSystemAces = @($postgresDataRootAces | Where-Object { (Get-Sid $_.IdentityReference) -eq $postgresSystemSid })
$postgresServiceAces = @($postgresDataRootAces | Where-Object { (Get-Sid $_.IdentityReference) -eq $postgresServiceSid })
if ($postgresAdminAces.Count -ne 1 -or $postgresSystemAces.Count -ne 1 -or $postgresServiceAces.Count -ne 1) {
    throw 'The PostgreSQL data-root ACL must contain exactly one original installer, SYSTEM and service-account entry.'
}
$fullControlRights = [int][System.Security.AccessControl.FileSystemRights]::FullControl
$modifyRights = [int][System.Security.AccessControl.FileSystemRights]::Modify
$synchronizeRights = [int][System.Security.AccessControl.FileSystemRights]::Synchronize
# FileSystemAccessRule automatically adds Synchronize to allowed ACEs that
# require create-file/create-directory operations. Compare the complete
# canonical mask instead of incorrectly rejecting that required standard bit.
$expectedServiceRights = $modifyRights -bor $synchronizeRights
if ([int]$postgresAdminAces[0].FileSystemRights -ne $fullControlRights -or
    [int]$postgresSystemAces[0].FileSystemRights -ne $fullControlRights -or
    [int]$postgresServiceAces[0].FileSystemRights -ne $expectedServiceRights) {
    throw 'The PostgreSQL data-root ACL rights are not exact: installer/SYSTEM FullControl and service Modify plus Synchronize are required.'
}
$administratorsGroup = Get-LocalGroup -SID ([System.Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')) -ErrorAction Stop
$postgresAdministrators = @(Get-LocalGroupMember -Group $administratorsGroup.Name -ErrorAction Stop)
if (@($postgresAdministrators | Where-Object {
    $null -ne $_.SID -and [string]$_.SID -eq [string]$postgresServiceUser.SID
}).Count -gt 0) {
    throw 'The PostgreSQL service account is a member of local Administrators; refusing to attest an elevated database service.'
}
$postgresDataRootAclEvidence = @($postgresDataRootAces | ForEach-Object {
    $rightsMask = [int]$_.FileSystemRights
    $rightsLabel = [string]$_.FileSystemRights
    if ($rightsMask -eq $expectedServiceRights) {
        # Keep a canonical human-readable label while retaining the raw mask.
        $rightsLabel = 'Modify'
    }
    [ordered]@{
        sid = (Get-Sid $_.IdentityReference)
        rights = $rightsLabel
        rightsMask = $rightsMask
        accessType = [string]$_.AccessControlType
        inherited = [bool]$_.IsInherited
    }
})

$protectedConnection = Unprotect-ConnectionString $connectionFile ([string]$state.ProvisioningAdminSid)

$connectionString = [string]$protectedConnection.ConnectionString
$connectionFileAcl = @($protectedConnection.FileAcl)
$pattern = '^Host=127\.0\.0\.1;Port=(\d{4,5});Database=mdgsm;Username=mdgsm_api_runtime;Password=([A-Za-z0-9_-]{40,80});Timeout=15;Command Timeout=30;Pooling=true$'
if ($connectionString -notmatch $pattern -or [int]$Matches[1] -ne [int]$state.Port) {
    throw 'The protected API connection string does not match the fixed local PostgreSQL runtime identity.'
}
$apiPassword = [string]$Matches[2]
$reportDirectory = [System.IO.Path]::GetDirectoryName([System.IO.Path]::GetFullPath($OutputPath))
Protect-AttestationDirectory $reportDirectory
$sqlPath = Join-Path $reportDirectory ('catalog-readonly-' + [Guid]::NewGuid().ToString('N') + '.sql')
$serviceSid = Get-ServiceSid $serviceName
$targetDesignation = if ($OperatorConfirmsDesignatedCentralHost) {
    'OPERATOR_CONFIRMED_DESIGNATED_CENTRAL_HOST'
} else {
    'NOT_CONFIRMED_BY_SCRIPT'
}

$sql = @'
BEGIN READ ONLY;
SELECT pg_catalog.jsonb_pretty(pg_catalog.jsonb_build_object(
    'evidenceScope', 'API_LOGIN_READ_ONLY_CATALOG',
    'transactionReadOnly', pg_catalog.current_setting('transaction_read_only'),
    'identity', pg_catalog.jsonb_build_object(
        'session_user', session_user,
        'current_user', current_user,
        'database', current_database(),
        'server_version', pg_catalog.version(),
        'server_version_num', pg_catalog.current_setting('server_version_num'),
        'server_address', pg_catalog.host(pg_catalog.inet_server_addr()),
        'server_port', pg_catalog.inet_server_port(),
        'transaction_isolation', pg_catalog.current_setting('transaction_isolation')
    ),
    'database', (
        SELECT pg_catalog.jsonb_build_object(
            'name', d.datname,
            'owner', pg_catalog.pg_get_userbyid(d.datdba),
            'acl', d.datacl::text,
            'encoding', pg_catalog.pg_encoding_to_char(d.encoding),
            'collation', d.datcollate,
            'character_type', d.datctype,
            'allow_connections', d.datallowconn
        )
        FROM pg_catalog.pg_database d
        WHERE d.datname = pg_catalog.current_database()
    ),
    'roles', COALESCE((
        SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'name', r.rolname,
            'can_login', r.rolcanlogin,
            'superuser', r.rolsuper,
            'create_database', r.rolcreatedb,
            'create_role', r.rolcreaterole,
            'replication', r.rolreplication,
            'bypass_rls', r.rolbypassrls,
            'inherit', r.rolinherit,
            'connection_limit', r.rolconnlimit,
            'valid_until', r.rolvaliduntil,
            'configuration', r.rolconfig
        ) ORDER BY r.rolname)
        FROM pg_catalog.pg_roles r
        WHERE r.rolname IN (
            session_user, 'mdgsm_runtime', 'mdgsm_schema_owner',
            'mdgsm_identity_bootstrap_fn_owner', 'mdgsm_bootstrap_executor',
            'migration_runner', 'postgres'
        )
    ), '[]'::jsonb),
    'role_memberships', COALESCE((
        SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'member', member.rolname,
            'granted_role', granted.rolname,
            'admin_option', m.admin_option,
            'inherit_option', m.inherit_option,
            'set_option', m.set_option
        ) ORDER BY member.rolname, granted.rolname)
        FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles member ON member.oid = m.member
        JOIN pg_catalog.pg_roles granted ON granted.oid = m.roleid
        WHERE member.rolname = session_user
           OR member.rolname IN ('mdgsm_bootstrap_executor','mdgsm_identity_bootstrap_fn_owner')
           OR granted.rolname IN ('mdgsm_bootstrap_executor','mdgsm_identity_bootstrap_fn_owner')
    ), '[]'::jsonb),
    'schemas', COALESCE((
        SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'name', n.nspname,
            'owner', pg_catalog.pg_get_userbyid(n.nspowner),
            'acl', n.nspacl::text,
            'effective_usage_for_session_user', pg_catalog.has_schema_privilege(session_user, n.oid, 'USAGE'),
            'effective_create_for_session_user', pg_catalog.has_schema_privilege(session_user, n.oid, 'CREATE'),
            'executor_usage', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_schema_privilege('mdgsm_bootstrap_executor', n.oid, 'USAGE') ELSE false END,
            'executor_create', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_schema_privilege('mdgsm_bootstrap_executor', n.oid, 'CREATE') ELSE false END,
            'function_owner_usage', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner')
                THEN pg_catalog.has_schema_privilege('mdgsm_identity_bootstrap_fn_owner', n.oid, 'USAGE') ELSE false END,
            'function_owner_create', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner')
                THEN pg_catalog.has_schema_privilege('mdgsm_identity_bootstrap_fn_owner', n.oid, 'CREATE') ELSE false END
        ) ORDER BY n.nspname)
        FROM pg_catalog.pg_namespace n
        WHERE n.nspname IN ('identity','identity_bootstrap','public')
    ), '[]'::jsonb),
    'relations', COALESCE((
        SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'schema', n.nspname,
            'name', c.relname,
            'kind', c.relkind::text,
            'owner', pg_catalog.pg_get_userbyid(c.relowner),
            'acl', c.relacl::text,
            'row_security_enabled', c.relrowsecurity,
            'row_security_forced', c.relforcerowsecurity,
            'effective_select_for_session_user', pg_catalog.has_table_privilege(session_user, c.oid, 'SELECT'),
            'effective_insert_for_session_user', pg_catalog.has_table_privilege(session_user, c.oid, 'INSERT'),
            'effective_update_for_session_user', pg_catalog.has_table_privilege(session_user, c.oid, 'UPDATE'),
            'effective_delete_for_session_user', pg_catalog.has_table_privilege(session_user, c.oid, 'DELETE'),
            'executor_select', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_table_privilege('mdgsm_bootstrap_executor', c.oid, 'SELECT') ELSE false END,
            'executor_insert', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_table_privilege('mdgsm_bootstrap_executor', c.oid, 'INSERT') ELSE false END,
            'executor_update', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_table_privilege('mdgsm_bootstrap_executor', c.oid, 'UPDATE') ELSE false END,
            'executor_delete', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_table_privilege('mdgsm_bootstrap_executor', c.oid, 'DELETE') ELSE false END
        ) ORDER BY n.nspname,c.relname)
        FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname IN ('identity','identity_bootstrap')
          AND c.relkind IN ('r','p','v','m','f')
    ), '[]'::jsonb),
    'sequences', COALESCE((
        SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'schema', n.nspname,
            'name', c.relname,
            'owner', pg_catalog.pg_get_userbyid(c.relowner),
            'acl', c.relacl::text,
            'effective_select_for_session_user', pg_catalog.has_sequence_privilege(session_user, c.oid, 'SELECT'),
            'effective_usage_for_session_user', pg_catalog.has_sequence_privilege(session_user, c.oid, 'USAGE'),
            'effective_update_for_session_user', pg_catalog.has_sequence_privilege(session_user, c.oid, 'UPDATE'),
            'executor_select', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_sequence_privilege('mdgsm_bootstrap_executor', c.oid, 'SELECT') ELSE false END,
            'executor_usage', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_sequence_privilege('mdgsm_bootstrap_executor', c.oid, 'USAGE') ELSE false END,
            'executor_update', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_sequence_privilege('mdgsm_bootstrap_executor', c.oid, 'UPDATE') ELSE false END
        ) ORDER BY n.nspname,c.relname)
        FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname IN ('identity','identity_bootstrap')
          AND c.relkind = 'S'
    ), '[]'::jsonb),
    'column_privileges', COALESCE((
        SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'schema', n.nspname,
            'relation', c.relname,
            'column', a.attname,
            'acl', a.attacl::text,
            'effective_select_for_session_user', pg_catalog.has_column_privilege(session_user, c.oid, a.attnum, 'SELECT'),
            'effective_insert_for_session_user', pg_catalog.has_column_privilege(session_user, c.oid, a.attnum, 'INSERT'),
            'effective_update_for_session_user', pg_catalog.has_column_privilege(session_user, c.oid, a.attnum, 'UPDATE'),
            'executor_select', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_column_privilege('mdgsm_bootstrap_executor', c.oid, a.attnum, 'SELECT') ELSE false END,
            'executor_insert', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_column_privilege('mdgsm_bootstrap_executor', c.oid, a.attnum, 'INSERT') ELSE false END,
            'executor_update', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_column_privilege('mdgsm_bootstrap_executor', c.oid, a.attnum, 'UPDATE') ELSE false END,
            'function_owner_select', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner')
                THEN pg_catalog.has_column_privilege('mdgsm_identity_bootstrap_fn_owner', c.oid, a.attnum, 'SELECT') ELSE false END,
            'function_owner_insert', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner')
                THEN pg_catalog.has_column_privilege('mdgsm_identity_bootstrap_fn_owner', c.oid, a.attnum, 'INSERT') ELSE false END,
            'function_owner_update', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner')
                THEN pg_catalog.has_column_privilege('mdgsm_identity_bootstrap_fn_owner', c.oid, a.attnum, 'UPDATE') ELSE false END
        ) ORDER BY n.nspname,c.relname,a.attnum)
        FROM pg_catalog.pg_attribute a
        JOIN pg_catalog.pg_class c ON c.oid = a.attrelid
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname IN ('identity','identity_bootstrap')
          AND c.relkind IN ('r','p','v','m','f')
          AND a.attnum > 0
          AND NOT a.attisdropped
    ), '[]'::jsonb),
    'routines', COALESCE((
        SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'schema', n.nspname,
            'name', p.proname,
            'identity_arguments', pg_catalog.pg_get_function_identity_arguments(p.oid),
            'owner', pg_catalog.pg_get_userbyid(p.proowner),
            'volatility', p.provolatile::text,
            'security_definer', p.prosecdef,
            'configuration', p.proconfig,
            'acl', p.proacl::text,
            'effective_execute_for_session_user', pg_catalog.has_function_privilege(session_user, p.oid, 'EXECUTE'),
            'effective_execute_for_executor', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_function_privilege('mdgsm_bootstrap_executor', p.oid, 'EXECUTE') ELSE false END,
            'public_execute', COALESCE((
                SELECT pg_catalog.bool_or(x.grantee = 0 AND x.privilege_type = 'EXECUTE')
                FROM pg_catalog.aclexplode(COALESCE(p.proacl, pg_catalog.acldefault('f', p.proowner))) x
            ), false),
            'definition', pg_catalog.pg_get_functiondef(p.oid)
        ) ORDER BY n.nspname,p.proname,pg_catalog.pg_get_function_identity_arguments(p.oid))
        FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'identity_bootstrap'
           OR p.proname IN ('issue_initial_owner_challenge_v1','claim_initial_product_owner_v1')
    ), '[]'::jsonb),
    'effective_bootstrap_capabilities', pg_catalog.jsonb_build_object(
        'identity_schema_exists', EXISTS (SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname='identity'),
        'identity_bootstrap_schema_exists', EXISTS (SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap'),
        'identity_bootstrap_schema_usage', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap')
            THEN pg_catalog.has_schema_privilege(session_user, 'identity_bootstrap', 'USAGE') ELSE false END,
        'executor_role_exists', EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor'),
        'executor_set_capability', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
            THEN pg_catalog.pg_has_role(session_user, (SELECT oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor'), 'SET') ELSE false END,
        'issue_routine_exists', EXISTS (
            SELECT 1 FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
            WHERE n.nspname='identity_bootstrap' AND p.proname='issue_initial_owner_challenge_v1'),
        'claim_routine_exists', EXISTS (
            SELECT 1 FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
            WHERE n.nspname='identity_bootstrap' AND p.proname='claim_initial_product_owner_v1')
    )
));
COMMIT;
'@

try {
    [System.IO.File]::WriteAllText($sqlPath, $sql, [System.Text.UTF8Encoding]::new($false))
    $databaseEvidence = Invoke-ApiLoginReadOnlyCatalog $psqlPath ([string]$state.Port) $apiPassword $sqlPath

    # Keep function bodies out of the evidence file. Store a SHA-256 digest of
    # each catalog definition so the reviewer can compare exact source versions
    # without distributing implementation text with the deployment attestation.
    foreach ($routine in @($databaseEvidence.routines)) {
        if ($null -ne $routine -and $routine.PSObject.Properties.Name -contains 'definition') {
            $definitionBytes = [System.Text.Encoding]::UTF8.GetBytes([string]$routine.definition)
            $definitionSha = [System.Security.Cryptography.SHA256]::Create()
            try {
                $routine | Add-Member -MemberType NoteProperty -Name definitionSha256 -Value (
                    [System.BitConverter]::ToString($definitionSha.ComputeHash($definitionBytes)).Replace('-', '').ToLowerInvariant()) -Force
            }
            finally {
                [System.Array]::Clear($definitionBytes, 0, $definitionBytes.Length)
                $definitionSha.Dispose()
            }
            $routine.PSObject.Properties.Remove('definition')
        }
    }

    if ($databaseEvidence.evidenceScope -ne 'API_LOGIN_READ_ONLY_CATALOG' -or
        $databaseEvidence.transactionReadOnly -ne 'on' -or
        $databaseEvidence.identity.session_user -ne 'mdgsm_api_runtime' -or
        $databaseEvidence.identity.current_user -ne 'mdgsm_api_runtime' -or
        $databaseEvidence.identity.database -ne 'mdgsm' -or
        ([int]$databaseEvidence.identity.server_version_num -lt 180000 -or [int]$databaseEvidence.identity.server_version_num -ge 190000) -or
        $databaseEvidence.identity.server_address -ne '127.0.0.1' -or
        [int]$databaseEvidence.identity.server_port -ne [int]$state.Port) {
        throw 'The live API LOGIN identity tuple did not match the central PostgreSQL runtime requirements.'
    }

    $report = [ordered]@{
        schemaVersion = 1
        evidenceScope = 'HOST_LOCAL_INSTALLATION_READ_ONLY_ATTESTATION'
        collectedAtUtc = [DateTime]::UtcNow.ToString('o')
        targetDesignation = $targetDesignation
        machine = [ordered]@{
            computerName = $env:COMPUTERNAME
            domain = $env:USERDOMAIN
            operatingSystem = (Get-CimInstance -ClassName Win32_OperatingSystem).Caption
            githubActionsRunner = ($env:GITHUB_ACTIONS -eq 'true')
        }
        windowsService = [ordered]@{
            name = $serviceName
            state = [string]$service.State
            startName = [string]$service.StartName
            serviceSid = $serviceSid
        }
        postgresqlService = [ordered]@{
            name = [string]$postgresService.Name
            state = [string]$postgresService.State
            startName = [string]$postgresService.StartName
            serviceBinaryPath = $servicePath
            expectedBinaryPath = $expectedPgCtlPath
            expectedDataDirectory = $pgDataDirectory
        }
        onDiskClusterIdentity = [ordered]@{
            method = 'pg_controldata'
            systemIdentifier = $onDiskSystemIdentifier
            dataDirectory = $pgDataDirectory
            executable = $pgControlDataPath
        }
        postgresqlDataRootAcl = [ordered]@{
            path = $postgresDataRoot
            ownerSid = $postgresDataRootOwnerSid
            serviceAccountSid = $postgresServiceSid
            serviceAccountIsLocalAdministrator = $false
            accessControlEntries = $postgresDataRootAclEvidence
        }
        protectedConnectionFileOwnerSid = [string]$protectedConnection.OwnerSid
        protectedConnectionFileAcl = $connectionFileAcl
        installerState = [ordered]@{
            databaseName = [string]$state.DatabaseName
            runtimeLogin = [string]$state.RuntimeLogin
            postgreSqlMajor = [int]$state.PostgreSqlMajor
            port = [int]$state.Port
            postgreSqlSystemIdentifier = [string]$state.PostgreSqlSystemIdentifier
            runtimeIdentityVerifiedAtUtc = [string]$state.RuntimeIdentityVerifiedAtUtc
        }
        database = $databaseEvidence
        statement = 'Catalog-only queries executed inside BEGIN READ ONLY / COMMIT using session_user mdgsm_api_runtime. No DDL, DML, role changes, migration, or schema writes were issued.'
    }

    $json = $report | ConvertTo-Json -Depth 24
    $tempOutput = $OutputPath + '.tmp'
    [System.IO.File]::WriteAllText($tempOutput, $json, [System.Text.UTF8Encoding]::new($false))
    $fileAcl = [System.Security.AccessControl.FileSecurity]::new()
    $currentSid = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $systemSid = [Security.Principal.SecurityIdentifier]::new('S-1-5-18')
    $fileAcl.SetAccessRuleProtection($true, $false)
    $fileAcl.SetOwner($currentSid)
    foreach ($sid in @($currentSid, $systemSid)) {
        $rule = [System.Security.AccessControl.FileSystemAccessRule]::new(
            $sid, [System.Security.AccessControl.FileSystemRights]::FullControl,
            [System.Security.AccessControl.AccessControlType]::Allow)
        $fileAcl.AddAccessRule($rule)
    }
    [System.IO.File]::SetAccessControl($tempOutput, $fileAcl)
    if (Test-Path -LiteralPath $OutputPath) { throw 'The read-only attestation output already exists; refusing to overwrite evidence.' }
    [System.IO.File]::Move($tempOutput, $OutputPath)

    $reportHash = (Get-FileHash -LiteralPath $OutputPath -Algorithm SHA256).Hash.ToLowerInvariant()
    Write-Output ('ATTESTATION_FILE=' + $OutputPath)
    Write-Output ('ATTESTATION_SHA256=' + $reportHash)
    Write-Output 'API PostgreSQL identity verified: session_user=mdgsm_api_runtime; current_user=mdgsm_api_runtime; database=mdgsm; major=18; server=127.0.0.1.'
    Write-Output 'All PostgreSQL catalog queries ran in a READ ONLY transaction under the API LOGIN.'
}
finally {
    if (Test-Path -LiteralPath $sqlPath) { Remove-Item -LiteralPath $sqlPath -Force -ErrorAction SilentlyContinue }
    if (Test-Path -LiteralPath ($OutputPath + '.tmp')) { Remove-Item -LiteralPath ($OutputPath + '.tmp') -Force -ErrorAction SilentlyContinue }
    $apiPassword = $null
    $connectionString = $null
    $protectedConnection = $null
    $databaseEvidence = $null
}
) {
    throw 'The local PostgreSQL installer state is incomplete or does not carry the immutable cluster identity.'
}

$pgRoot = Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18'
$psqlPath = Join-Path $pgRoot 'bin\psql.exe'
$pgControlDataPath = Join-Path $pgRoot 'bin\pg_controldata.exe'
$pgDataDirectory = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18') 'data'
if (-not (Test-Path -LiteralPath $psqlPath -PathType Leaf) -or
    -not (Test-Path -LiteralPath $pgControlDataPath -PathType Leaf)) {
    throw 'The managed PostgreSQL psql or pg_controldata executable is missing.'
}

# Independently bind the running Windows service to the product binary/data paths
# and read PostgreSQL's on-disk immutable system identifier. This avoids treating
# the installer state marker alone as evidence of the currently installed cluster.
$postgresService = Get-CimInstance -ClassName Win32_Service -Filter "Name='MDGsmPostgreSQL18'" -ErrorAction Stop
$expectedPgCtlPath = [System.IO.Path]::GetFullPath((Join-Path $pgRoot 'bin\pg_ctl.exe'))
$servicePath = [string]$postgresService.PathName
if ($postgresService.State -ne 'Running' -or
    -not [string]::Equals(([string]$postgresService.StartName).Trim(), 'NT AUTHORITY\LocalService', [StringComparison]::OrdinalIgnoreCase) -or
    $servicePath -notmatch [regex]::Escape($expectedPgCtlPath) -or
    $servicePath -notmatch [regex]::Escape([System.IO.Path]::GetFullPath($pgDataDirectory))) {
    throw 'The live PostgreSQL Windows service is not bound to the product LocalService identity, binary and data directory.'
}
$postgresServiceSidType = & (Join-Path $env:windir 'System32\sc.exe') qsidtype 'MDGsmPostgreSQL18' 2>&1
if ($LASTEXITCODE -ne 0 -or -not (($postgresServiceSidType -join ' ') -match '(?i)UNRESTRICTED')) {
    throw 'The PostgreSQL service does not have its dedicated unrestricted service SID enabled.'
}

$controlDataOutput = & $pgControlDataPath $pgDataDirectory 2>$null
$controlDataExitCode = $LASTEXITCODE
$systemIdentifierMatch = [regex]::Match((@($controlDataOutput) -join [Environment]::NewLine), '(?m)^\s*Database system identifier:\s*(\d{10,20})\s*$')
if ($controlDataExitCode -ne 0 -or -not $systemIdentifierMatch.Success) {
    throw 'pg_controldata could not read a valid PostgreSQL system identifier from the product data directory.'
}
$onDiskSystemIdentifier = $systemIdentifierMatch.Groups[1].Value
if ($onDiskSystemIdentifier -cne [string]$state.PostgreSqlSystemIdentifier) {
    throw 'The on-disk PostgreSQL system identifier does not match the immutable installer state marker.'
}

# Verify the product data-root DACL independently from the API connection-secret
# DACL. The PostgreSQL OS service may Modify its data root but must not be able
# to change ACLs/ownership; only the original installer and SYSTEM get FullControl.
$expectedInstallerSid = [System.Security.Principal.SecurityIdentifier]::new([string]$state.ProvisioningAdminSid).Value
$postgresServiceSid = Get-ServiceSid 'MDGsmPostgreSQL18'
$postgresDataRoot = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL') '18'
$postgresDataRootAcl = Get-Acl -LiteralPath $postgresDataRoot -ErrorAction Stop
$postgresDataRootOwnerSid = $postgresDataRootAcl.GetOwner([System.Security.Principal.SecurityIdentifier]).Value
$postgresSystemSid = 'S-1-5-18'
$postgresAllowedSids = @($expectedInstallerSid, $postgresSystemSid, $postgresServiceSid)
$postgresDataRootAces = @($postgresDataRootAcl.Access)
if (-not $postgresDataRootAcl.AreAccessRulesProtected -or $postgresDataRootOwnerSid -cne $expectedInstallerSid) {
    throw 'The PostgreSQL data-root directory must have protected ACLs and remain owned by the original provisioning administrator.'
}
foreach ($ace in $postgresDataRootAces) {
    $sid = Get-Sid $ace.IdentityReference
    if ($ace.IsInherited -or
        $ace.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow -or
        $postgresAllowedSids -notcontains $sid) {
        throw 'The PostgreSQL data-root directory contains an inherited, denied, or unapproved ACL entry.'
    }
}
$postgresAdminAces = @($postgresDataRootAces | Where-Object { (Get-Sid $_.IdentityReference) -eq $expectedInstallerSid })
$postgresSystemAces = @($postgresDataRootAces | Where-Object { (Get-Sid $_.IdentityReference) -eq $postgresSystemSid })
$postgresServiceAces = @($postgresDataRootAces | Where-Object { (Get-Sid $_.IdentityReference) -eq $postgresServiceSid })
if ($postgresAdminAces.Count -ne 1 -or $postgresSystemAces.Count -ne 1 -or $postgresServiceAces.Count -ne 1) {
    throw 'The PostgreSQL data-root ACL must contain exactly one original installer, SYSTEM and service-account entry.'
}
$fullControlRights = [int][System.Security.AccessControl.FileSystemRights]::FullControl
$modifyRights = [int][System.Security.AccessControl.FileSystemRights]::Modify
$synchronizeRights = [int][System.Security.AccessControl.FileSystemRights]::Synchronize
# FileSystemAccessRule automatically adds Synchronize to allowed ACEs that
# require create-file/create-directory operations. Compare the complete
# canonical mask instead of incorrectly rejecting that required standard bit.
$expectedServiceRights = $modifyRights -bor $synchronizeRights
if ([int]$postgresAdminAces[0].FileSystemRights -ne $fullControlRights -or
    [int]$postgresSystemAces[0].FileSystemRights -ne $fullControlRights -or
    [int]$postgresServiceAces[0].FileSystemRights -ne $expectedServiceRights) {
    throw 'The PostgreSQL data-root ACL rights are not exact: installer/SYSTEM FullControl and service Modify plus Synchronize are required.'
}
# The operating-system identity is the built-in LocalService account; the only
# write-capable data-root ACE is the dedicated PostgreSQL service SID, not the
# shared LocalService account SID. This avoids granting access to peer services.
$postgresDataRootAclEvidence = @($postgresDataRootAces | ForEach-Object {
    $rightsMask = [int]$_.FileSystemRights
    $rightsLabel = [string]$_.FileSystemRights
    if ($rightsMask -eq $expectedServiceRights) { $rightsLabel = 'Modify' }
    [ordered]@{
        sid = (Get-Sid $_.IdentityReference)
        rights = $rightsLabel
        rightsMask = $rightsMask
        accessType = [string]$_.AccessControlType
        inherited = [bool]$_.IsInherited
    }
})

# Verify the actual cluster directory independently: applying a parent DACL
# does not retroactively grant inherited ACEs to an already-created child.
$postgresDataDirectoryAcl = Get-Acl -LiteralPath $pgDataDirectory -ErrorAction Stop
$postgresDataDirectoryOwnerSid = $postgresDataDirectoryAcl.GetOwner([System.Security.Principal.SecurityIdentifier]).Value
$postgresDataDirectoryAces = @($postgresDataDirectoryAcl.Access)
if (-not $postgresDataDirectoryAcl.AreAccessRulesProtected -or
    $postgresDataDirectoryOwnerSid -cne $expectedInstallerSid) {
    throw 'The PostgreSQL cluster directory must have protected ACLs and remain owned by the original provisioning administrator.'
}
foreach ($ace in $postgresDataDirectoryAces) {
    $sid = Get-Sid $ace.IdentityReference
    if ($ace.IsInherited -or
        $ace.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow -or
        $postgresAllowedSids -notcontains $sid) {
        throw 'The PostgreSQL cluster directory contains an inherited, denied, or unapproved ACL entry.'
    }
}
$dataDirectoryInstallerAces = @($postgresDataDirectoryAces | Where-Object { (Get-Sid $_.IdentityReference) -eq $expectedInstallerSid })
$dataDirectorySystemAces = @($postgresDataDirectoryAces | Where-Object { (Get-Sid $_.IdentityReference) -eq $postgresSystemSid })
$dataDirectoryServiceAces = @($postgresDataDirectoryAces | Where-Object { (Get-Sid $_.IdentityReference) -eq $postgresServiceSid })
if ($dataDirectoryInstallerAces.Count -ne 1 -or $dataDirectorySystemAces.Count -ne 1 -or $dataDirectoryServiceAces.Count -ne 1 -or
    [int]$dataDirectoryInstallerAces[0].FileSystemRights -ne $fullControlRights -or
    [int]$dataDirectorySystemAces[0].FileSystemRights -ne $fullControlRights -or
    [int]$dataDirectoryServiceAces[0].FileSystemRights -ne $expectedServiceRights) {
    throw 'The PostgreSQL cluster directory ACL must be exactly installer/SYSTEM FullControl and dedicated service Modify plus Synchronize.'
}
$postgresDataDirectoryAclEvidence = @($postgresDataDirectoryAces | ForEach-Object {
    $rightsMask = [int]$_.FileSystemRights
    $rightsLabel = if ($rightsMask -eq $expectedServiceRights) { 'Modify' } else { [string]$_.FileSystemRights }
    [ordered]@{
        sid = (Get-Sid $_.IdentityReference)
        rights = $rightsLabel
        rightsMask = $rightsMask
        accessType = [string]$_.AccessControlType
        inherited = [bool]$_.IsInherited
    }
})

$protectedConnection = Unprotect-ConnectionString $connectionFile ([string]$state.ProvisioningAdminSid)

$connectionString = [string]$protectedConnection.ConnectionString
$connectionFileAcl = @($protectedConnection.FileAcl)
$pattern = '^Host=127\.0\.0\.1;Port=(\d{4,5});Database=mdgsm;Username=mdgsm_api_runtime;Password=([A-Za-z0-9_-]{40,80});Timeout=15;Command Timeout=30;Pooling=true$'
if ($connectionString -notmatch $pattern -or [int]$Matches[1] -ne [int]$state.Port) {
    throw 'The protected API connection string does not match the fixed local PostgreSQL runtime identity.'
}
$apiPassword = [string]$Matches[2]
$reportDirectory = [System.IO.Path]::GetDirectoryName([System.IO.Path]::GetFullPath($OutputPath))
Protect-AttestationDirectory $reportDirectory
$sqlPath = Join-Path $reportDirectory ('catalog-readonly-' + [Guid]::NewGuid().ToString('N') + '.sql')
$serviceSid = Get-ServiceSid $serviceName
$targetDesignation = if ($OperatorConfirmsDesignatedCentralHost) {
    'OPERATOR_CONFIRMED_DESIGNATED_CENTRAL_HOST'
} else {
    'NOT_CONFIRMED_BY_SCRIPT'
}

$sql = @'
BEGIN READ ONLY;
SELECT pg_catalog.jsonb_pretty(pg_catalog.jsonb_build_object(
    'evidenceScope', 'API_LOGIN_READ_ONLY_CATALOG',
    'transactionReadOnly', pg_catalog.current_setting('transaction_read_only'),
    'identity', pg_catalog.jsonb_build_object(
        'session_user', session_user,
        'current_user', current_user,
        'database', current_database(),
        'server_version', pg_catalog.version(),
        'server_version_num', pg_catalog.current_setting('server_version_num'),
        'server_address', pg_catalog.host(pg_catalog.inet_server_addr()),
        'server_port', pg_catalog.inet_server_port(),
        'transaction_isolation', pg_catalog.current_setting('transaction_isolation')
    ),
    'database', (
        SELECT pg_catalog.jsonb_build_object(
            'name', d.datname,
            'owner', pg_catalog.pg_get_userbyid(d.datdba),
            'acl', d.datacl::text,
            'encoding', pg_catalog.pg_encoding_to_char(d.encoding),
            'collation', d.datcollate,
            'character_type', d.datctype,
            'allow_connections', d.datallowconn
        )
        FROM pg_catalog.pg_database d
        WHERE d.datname = pg_catalog.current_database()
    ),
    'roles', COALESCE((
        SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'name', r.rolname,
            'can_login', r.rolcanlogin,
            'superuser', r.rolsuper,
            'create_database', r.rolcreatedb,
            'create_role', r.rolcreaterole,
            'replication', r.rolreplication,
            'bypass_rls', r.rolbypassrls,
            'inherit', r.rolinherit,
            'connection_limit', r.rolconnlimit,
            'valid_until', r.rolvaliduntil,
            'configuration', r.rolconfig
        ) ORDER BY r.rolname)
        FROM pg_catalog.pg_roles r
        WHERE r.rolname IN (
            session_user, 'mdgsm_runtime', 'mdgsm_schema_owner',
            'mdgsm_identity_bootstrap_fn_owner', 'mdgsm_bootstrap_executor',
            'migration_runner', 'postgres'
        )
    ), '[]'::jsonb),
    'role_memberships', COALESCE((
        SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'member', member.rolname,
            'granted_role', granted.rolname,
            'admin_option', m.admin_option,
            'inherit_option', m.inherit_option,
            'set_option', m.set_option
        ) ORDER BY member.rolname, granted.rolname)
        FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles member ON member.oid = m.member
        JOIN pg_catalog.pg_roles granted ON granted.oid = m.roleid
        WHERE member.rolname = session_user
           OR member.rolname IN ('mdgsm_bootstrap_executor','mdgsm_identity_bootstrap_fn_owner')
           OR granted.rolname IN ('mdgsm_bootstrap_executor','mdgsm_identity_bootstrap_fn_owner')
    ), '[]'::jsonb),
    'schemas', COALESCE((
        SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'name', n.nspname,
            'owner', pg_catalog.pg_get_userbyid(n.nspowner),
            'acl', n.nspacl::text,
            'effective_usage_for_session_user', pg_catalog.has_schema_privilege(session_user, n.oid, 'USAGE'),
            'effective_create_for_session_user', pg_catalog.has_schema_privilege(session_user, n.oid, 'CREATE'),
            'executor_usage', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_schema_privilege('mdgsm_bootstrap_executor', n.oid, 'USAGE') ELSE false END,
            'executor_create', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_schema_privilege('mdgsm_bootstrap_executor', n.oid, 'CREATE') ELSE false END,
            'function_owner_usage', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner')
                THEN pg_catalog.has_schema_privilege('mdgsm_identity_bootstrap_fn_owner', n.oid, 'USAGE') ELSE false END,
            'function_owner_create', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner')
                THEN pg_catalog.has_schema_privilege('mdgsm_identity_bootstrap_fn_owner', n.oid, 'CREATE') ELSE false END
        ) ORDER BY n.nspname)
        FROM pg_catalog.pg_namespace n
        WHERE n.nspname IN ('identity','identity_bootstrap','public')
    ), '[]'::jsonb),
    'relations', COALESCE((
        SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'schema', n.nspname,
            'name', c.relname,
            'kind', c.relkind::text,
            'owner', pg_catalog.pg_get_userbyid(c.relowner),
            'acl', c.relacl::text,
            'row_security_enabled', c.relrowsecurity,
            'row_security_forced', c.relforcerowsecurity,
            'effective_select_for_session_user', pg_catalog.has_table_privilege(session_user, c.oid, 'SELECT'),
            'effective_insert_for_session_user', pg_catalog.has_table_privilege(session_user, c.oid, 'INSERT'),
            'effective_update_for_session_user', pg_catalog.has_table_privilege(session_user, c.oid, 'UPDATE'),
            'effective_delete_for_session_user', pg_catalog.has_table_privilege(session_user, c.oid, 'DELETE'),
            'executor_select', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_table_privilege('mdgsm_bootstrap_executor', c.oid, 'SELECT') ELSE false END,
            'executor_insert', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_table_privilege('mdgsm_bootstrap_executor', c.oid, 'INSERT') ELSE false END,
            'executor_update', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_table_privilege('mdgsm_bootstrap_executor', c.oid, 'UPDATE') ELSE false END,
            'executor_delete', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_table_privilege('mdgsm_bootstrap_executor', c.oid, 'DELETE') ELSE false END
        ) ORDER BY n.nspname,c.relname)
        FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname IN ('identity','identity_bootstrap')
          AND c.relkind IN ('r','p','v','m','f')
    ), '[]'::jsonb),
    'sequences', COALESCE((
        SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'schema', n.nspname,
            'name', c.relname,
            'owner', pg_catalog.pg_get_userbyid(c.relowner),
            'acl', c.relacl::text,
            'effective_select_for_session_user', pg_catalog.has_sequence_privilege(session_user, c.oid, 'SELECT'),
            'effective_usage_for_session_user', pg_catalog.has_sequence_privilege(session_user, c.oid, 'USAGE'),
            'effective_update_for_session_user', pg_catalog.has_sequence_privilege(session_user, c.oid, 'UPDATE'),
            'executor_select', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_sequence_privilege('mdgsm_bootstrap_executor', c.oid, 'SELECT') ELSE false END,
            'executor_usage', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_sequence_privilege('mdgsm_bootstrap_executor', c.oid, 'USAGE') ELSE false END,
            'executor_update', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_sequence_privilege('mdgsm_bootstrap_executor', c.oid, 'UPDATE') ELSE false END
        ) ORDER BY n.nspname,c.relname)
        FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname IN ('identity','identity_bootstrap')
          AND c.relkind = 'S'
    ), '[]'::jsonb),
    'column_privileges', COALESCE((
        SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'schema', n.nspname,
            'relation', c.relname,
            'column', a.attname,
            'acl', a.attacl::text,
            'effective_select_for_session_user', pg_catalog.has_column_privilege(session_user, c.oid, a.attnum, 'SELECT'),
            'effective_insert_for_session_user', pg_catalog.has_column_privilege(session_user, c.oid, a.attnum, 'INSERT'),
            'effective_update_for_session_user', pg_catalog.has_column_privilege(session_user, c.oid, a.attnum, 'UPDATE'),
            'executor_select', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_column_privilege('mdgsm_bootstrap_executor', c.oid, a.attnum, 'SELECT') ELSE false END,
            'executor_insert', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_column_privilege('mdgsm_bootstrap_executor', c.oid, a.attnum, 'INSERT') ELSE false END,
            'executor_update', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_column_privilege('mdgsm_bootstrap_executor', c.oid, a.attnum, 'UPDATE') ELSE false END,
            'function_owner_select', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner')
                THEN pg_catalog.has_column_privilege('mdgsm_identity_bootstrap_fn_owner', c.oid, a.attnum, 'SELECT') ELSE false END,
            'function_owner_insert', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner')
                THEN pg_catalog.has_column_privilege('mdgsm_identity_bootstrap_fn_owner', c.oid, a.attnum, 'INSERT') ELSE false END,
            'function_owner_update', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner')
                THEN pg_catalog.has_column_privilege('mdgsm_identity_bootstrap_fn_owner', c.oid, a.attnum, 'UPDATE') ELSE false END
        ) ORDER BY n.nspname,c.relname,a.attnum)
        FROM pg_catalog.pg_attribute a
        JOIN pg_catalog.pg_class c ON c.oid = a.attrelid
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname IN ('identity','identity_bootstrap')
          AND c.relkind IN ('r','p','v','m','f')
          AND a.attnum > 0
          AND NOT a.attisdropped
    ), '[]'::jsonb),
    'routines', COALESCE((
        SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'schema', n.nspname,
            'name', p.proname,
            'identity_arguments', pg_catalog.pg_get_function_identity_arguments(p.oid),
            'owner', pg_catalog.pg_get_userbyid(p.proowner),
            'volatility', p.provolatile::text,
            'security_definer', p.prosecdef,
            'configuration', p.proconfig,
            'acl', p.proacl::text,
            'effective_execute_for_session_user', pg_catalog.has_function_privilege(session_user, p.oid, 'EXECUTE'),
            'effective_execute_for_executor', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_function_privilege('mdgsm_bootstrap_executor', p.oid, 'EXECUTE') ELSE false END,
            'public_execute', COALESCE((
                SELECT pg_catalog.bool_or(x.grantee = 0 AND x.privilege_type = 'EXECUTE')
                FROM pg_catalog.aclexplode(COALESCE(p.proacl, pg_catalog.acldefault('f', p.proowner))) x
            ), false),
            'definition', pg_catalog.pg_get_functiondef(p.oid)
        ) ORDER BY n.nspname,p.proname,pg_catalog.pg_get_function_identity_arguments(p.oid))
        FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'identity_bootstrap'
           OR p.proname IN ('issue_initial_owner_challenge_v1','claim_initial_product_owner_v1')
    ), '[]'::jsonb),
    'effective_bootstrap_capabilities', pg_catalog.jsonb_build_object(
        'identity_schema_exists', EXISTS (SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname='identity'),
        'identity_bootstrap_schema_exists', EXISTS (SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap'),
        'identity_bootstrap_schema_usage', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap')
            THEN pg_catalog.has_schema_privilege(session_user, 'identity_bootstrap', 'USAGE') ELSE false END,
        'executor_role_exists', EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor'),
        'executor_set_capability', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
            THEN pg_catalog.pg_has_role(session_user, (SELECT oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor'), 'SET') ELSE false END,
        'issue_routine_exists', EXISTS (
            SELECT 1 FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
            WHERE n.nspname='identity_bootstrap' AND p.proname='issue_initial_owner_challenge_v1'),
        'claim_routine_exists', EXISTS (
            SELECT 1 FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
            WHERE n.nspname='identity_bootstrap' AND p.proname='claim_initial_product_owner_v1')
    )
));
COMMIT;
'@

try {
    [System.IO.File]::WriteAllText($sqlPath, $sql, [System.Text.UTF8Encoding]::new($false))
    $databaseEvidence = Invoke-ApiLoginReadOnlyCatalog $psqlPath ([string]$state.Port) $apiPassword $sqlPath

    # Keep function bodies out of the evidence file. Store a SHA-256 digest of
    # each catalog definition so the reviewer can compare exact source versions
    # without distributing implementation text with the deployment attestation.
    foreach ($routine in @($databaseEvidence.routines)) {
        if ($null -ne $routine -and $routine.PSObject.Properties.Name -contains 'definition') {
            $definitionBytes = [System.Text.Encoding]::UTF8.GetBytes([string]$routine.definition)
            $definitionSha = [System.Security.Cryptography.SHA256]::Create()
            try {
                $routine | Add-Member -MemberType NoteProperty -Name definitionSha256 -Value (
                    [System.BitConverter]::ToString($definitionSha.ComputeHash($definitionBytes)).Replace('-', '').ToLowerInvariant()) -Force
            }
            finally {
                [System.Array]::Clear($definitionBytes, 0, $definitionBytes.Length)
                $definitionSha.Dispose()
            }
            $routine.PSObject.Properties.Remove('definition')
        }
    }

    if ($databaseEvidence.evidenceScope -ne 'API_LOGIN_READ_ONLY_CATALOG' -or
        $databaseEvidence.transactionReadOnly -ne 'on' -or
        $databaseEvidence.identity.session_user -ne 'mdgsm_api_runtime' -or
        $databaseEvidence.identity.current_user -ne 'mdgsm_api_runtime' -or
        $databaseEvidence.identity.database -ne 'mdgsm' -or
        ([int]$databaseEvidence.identity.server_version_num -lt 180000 -or [int]$databaseEvidence.identity.server_version_num -ge 190000) -or
        $databaseEvidence.identity.server_address -ne '127.0.0.1' -or
        [int]$databaseEvidence.identity.server_port -ne [int]$state.Port) {
        throw 'The live API LOGIN identity tuple did not match the central PostgreSQL runtime requirements.'
    }

    $report = [ordered]@{
        schemaVersion = 1
        evidenceScope = 'HOST_LOCAL_INSTALLATION_READ_ONLY_ATTESTATION'
        collectedAtUtc = [DateTime]::UtcNow.ToString('o')
        targetDesignation = $targetDesignation
        machine = [ordered]@{
            computerName = $env:COMPUTERNAME
            domain = $env:USERDOMAIN
            operatingSystem = (Get-CimInstance -ClassName Win32_OperatingSystem).Caption
            githubActionsRunner = ($env:GITHUB_ACTIONS -eq 'true')
        }
        windowsService = [ordered]@{
            name = $serviceName
            state = [string]$service.State
            startName = [string]$service.StartName
            serviceSid = $serviceSid
        }
        postgresqlService = [ordered]@{
            name = [string]$postgresService.Name
            state = [string]$postgresService.State
            startName = [string]$postgresService.StartName
            serviceSid = $postgresServiceSid
            serviceSidType = (($postgresServiceSidType -join ' ') -replace '\s+', ' ').Trim()
            serviceBinaryPath = $servicePath
            expectedBinaryPath = $expectedPgCtlPath
            expectedDataDirectory = $pgDataDirectory
        }
        onDiskClusterIdentity = [ordered]@{
            method = 'pg_controldata'
            systemIdentifier = $onDiskSystemIdentifier
            dataDirectory = $pgDataDirectory
            executable = $pgControlDataPath
        }
        postgresqlDataRootAcl = [ordered]@{
            path = $postgresDataRoot
            ownerSid = $postgresDataRootOwnerSid
            serviceAccountSid = $postgresServiceSid
            serviceAccountIsLocalAdministrator = $false
            accessControlEntries = $postgresDataRootAclEvidence
        }
        postgresqlDataDirectoryAcl = [ordered]@{
            path = $pgDataDirectory
            ownerSid = $postgresDataDirectoryOwnerSid
            serviceAccountSid = $postgresServiceSid
            accessControlEntries = $postgresDataDirectoryAclEvidence
        }
        protectedConnectionFileOwnerSid = [string]$protectedConnection.OwnerSid
        protectedConnectionFileAcl = $connectionFileAcl
        installerState = [ordered]@{
            databaseName = [string]$state.DatabaseName
            runtimeLogin = [string]$state.RuntimeLogin
            postgreSqlMajor = [int]$state.PostgreSqlMajor
            port = [int]$state.Port
            postgreSqlSystemIdentifier = [string]$state.PostgreSqlSystemIdentifier
            runtimeIdentityVerifiedAtUtc = [string]$state.RuntimeIdentityVerifiedAtUtc
        }
        database = $databaseEvidence
        statement = 'Catalog-only queries executed inside BEGIN READ ONLY / COMMIT using session_user mdgsm_api_runtime. No DDL, DML, role changes, migration, or schema writes were issued.'
    }

    $json = $report | ConvertTo-Json -Depth 24
    $tempOutput = $OutputPath + '.tmp'
    [System.IO.File]::WriteAllText($tempOutput, $json, [System.Text.UTF8Encoding]::new($false))
    $fileAcl = [System.Security.AccessControl.FileSecurity]::new()
    $currentSid = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $systemSid = [Security.Principal.SecurityIdentifier]::new('S-1-5-18')
    $fileAcl.SetAccessRuleProtection($true, $false)
    $fileAcl.SetOwner($currentSid)
    foreach ($sid in @($currentSid, $systemSid)) {
        $rule = [System.Security.AccessControl.FileSystemAccessRule]::new(
            $sid, [System.Security.AccessControl.FileSystemRights]::FullControl,
            [System.Security.AccessControl.AccessControlType]::Allow)
        $fileAcl.AddAccessRule($rule)
    }
    [System.IO.File]::SetAccessControl($tempOutput, $fileAcl)
    if (Test-Path -LiteralPath $OutputPath) { throw 'The read-only attestation output already exists; refusing to overwrite evidence.' }
    [System.IO.File]::Move($tempOutput, $OutputPath)

    $reportHash = (Get-FileHash -LiteralPath $OutputPath -Algorithm SHA256).Hash.ToLowerInvariant()
    Write-Output ('ATTESTATION_FILE=' + $OutputPath)
    Write-Output ('ATTESTATION_SHA256=' + $reportHash)
    Write-Output 'API PostgreSQL identity verified: session_user=mdgsm_api_runtime; current_user=mdgsm_api_runtime; database=mdgsm; major=18; server=127.0.0.1.'
    Write-Output 'All PostgreSQL catalog queries ran in a READ ONLY transaction under the API LOGIN.'
}
finally {
    if (Test-Path -LiteralPath $sqlPath) { Remove-Item -LiteralPath $sqlPath -Force -ErrorAction SilentlyContinue }
    if (Test-Path -LiteralPath ($OutputPath + '.tmp')) { Remove-Item -LiteralPath ($OutputPath + '.tmp') -Force -ErrorAction SilentlyContinue }
    $apiPassword = $null
    $connectionString = $null
    $protectedConnection = $null
    $databaseEvidence = $null
}
) {
    throw 'The local PostgreSQL installer state is incomplete or does not carry the immutable cluster identity.'
}

$pgRoot = Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18'
$psqlPath = Join-Path $pgRoot 'bin\psql.exe'
$pgControlDataPath = Join-Path $pgRoot 'bin\pg_controldata.exe'
$pgDataDirectory = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18') 'data'
if (-not (Test-Path -LiteralPath $psqlPath -PathType Leaf) -or
    -not (Test-Path -LiteralPath $pgControlDataPath -PathType Leaf)) {
    throw 'The managed PostgreSQL psql or pg_controldata executable is missing.'
}

# Independently bind the running Windows service to the product binary/data paths
# and read PostgreSQL's on-disk immutable system identifier. This avoids treating
# the installer state marker alone as evidence of the currently installed cluster.
$postgresService = Get-CimInstance -ClassName Win32_Service -Filter "Name='MDGsmPostgreSQL18'" -ErrorAction Stop
$expectedPgCtlPath = [System.IO.Path]::GetFullPath((Join-Path $pgRoot 'bin\pg_ctl.exe'))
$servicePath = [string]$postgresService.PathName
if ($postgresService.State -ne 'Running' -or
    [string]$postgresService.StartName -notmatch '(?i)(^|\\)MDGsmPgSvc$' -or
    $servicePath -notmatch [regex]::Escape($expectedPgCtlPath) -or
    $servicePath -notmatch [regex]::Escape([System.IO.Path]::GetFullPath($pgDataDirectory))) {
    throw 'The live PostgreSQL Windows service is not bound to the product-owned MDGsmPgSvc account, binary and data directory.'
}

$controlDataOutput = & $pgControlDataPath $pgDataDirectory 2>$null
$controlDataExitCode = $LASTEXITCODE
$systemIdentifierMatch = [regex]::Match((@($controlDataOutput) -join [Environment]::NewLine), '(?m)^\s*Database system identifier:\s*(\d{10,20})\s*$')
if ($controlDataExitCode -ne 0 -or -not $systemIdentifierMatch.Success) {
    throw 'pg_controldata could not read a valid PostgreSQL system identifier from the product data directory.'
}
$onDiskSystemIdentifier = $systemIdentifierMatch.Groups[1].Value
if ($onDiskSystemIdentifier -cne [string]$state.PostgreSqlSystemIdentifier) {
    throw 'The on-disk PostgreSQL system identifier does not match the immutable installer state marker.'
}

# Verify the product data-root DACL independently from the API connection-secret
# DACL. The PostgreSQL OS service may Modify its data root but must not be able
# to change ACLs/ownership; only the original installer and SYSTEM get FullControl.
$expectedInstallerSid = [System.Security.Principal.SecurityIdentifier]::new([string]$state.ProvisioningAdminSid).Value
$postgresServiceUser = Get-LocalUser -Name 'MDGsmPgSvc' -ErrorAction Stop
if (-not [bool]$postgresServiceUser.Enabled) {
    throw 'The product PostgreSQL service account is disabled; refusing to attest a non-running managed identity.'
}
$postgresServiceSid = $postgresServiceUser.SID.Value
$postgresDataRoot = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL') '18'
$postgresDataRootAcl = Get-Acl -LiteralPath $postgresDataRoot -ErrorAction Stop
$postgresDataRootOwnerSid = $postgresDataRootAcl.GetOwner([System.Security.Principal.SecurityIdentifier]).Value
$postgresSystemSid = 'S-1-5-18'
$postgresAllowedSids = @($expectedInstallerSid, $postgresSystemSid, $postgresServiceSid)
$postgresDataRootAces = @($postgresDataRootAcl.Access)
if (-not $postgresDataRootAcl.AreAccessRulesProtected -or $postgresDataRootOwnerSid -cne $expectedInstallerSid) {
    throw 'The PostgreSQL data-root directory must have protected ACLs and remain owned by the original provisioning administrator.'
}
foreach ($ace in $postgresDataRootAces) {
    $sid = Get-Sid $ace.IdentityReference
    if ($ace.IsInherited -or
        $ace.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow -or
        $postgresAllowedSids -notcontains $sid) {
        throw 'The PostgreSQL data-root directory contains an inherited, denied, or unapproved ACL entry.'
    }
}
$postgresAdminAces = @($postgresDataRootAces | Where-Object { (Get-Sid $_.IdentityReference) -eq $expectedInstallerSid })
$postgresSystemAces = @($postgresDataRootAces | Where-Object { (Get-Sid $_.IdentityReference) -eq $postgresSystemSid })
$postgresServiceAces = @($postgresDataRootAces | Where-Object { (Get-Sid $_.IdentityReference) -eq $postgresServiceSid })
if ($postgresAdminAces.Count -ne 1 -or $postgresSystemAces.Count -ne 1 -or $postgresServiceAces.Count -ne 1) {
    throw 'The PostgreSQL data-root ACL must contain exactly one original installer, SYSTEM and service-account entry.'
}
$fullControlRights = [int][System.Security.AccessControl.FileSystemRights]::FullControl
$modifyRights = [int][System.Security.AccessControl.FileSystemRights]::Modify
$synchronizeRights = [int][System.Security.AccessControl.FileSystemRights]::Synchronize
# FileSystemAccessRule automatically adds Synchronize to allowed ACEs that
# require create-file/create-directory operations. Compare the complete
# canonical mask instead of incorrectly rejecting that required standard bit.
$expectedServiceRights = $modifyRights -bor $synchronizeRights
if ([int]$postgresAdminAces[0].FileSystemRights -ne $fullControlRights -or
    [int]$postgresSystemAces[0].FileSystemRights -ne $fullControlRights -or
    [int]$postgresServiceAces[0].FileSystemRights -ne $expectedServiceRights) {
    throw 'The PostgreSQL data-root ACL rights are not exact: installer/SYSTEM FullControl and service Modify plus Synchronize are required.'
}
$administratorsGroup = Get-LocalGroup -SID ([System.Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')) -ErrorAction Stop
$postgresAdministrators = @(Get-LocalGroupMember -Group $administratorsGroup.Name -ErrorAction Stop)
if (@($postgresAdministrators | Where-Object {
    $null -ne $_.SID -and [string]$_.SID -eq [string]$postgresServiceUser.SID
}).Count -gt 0) {
    throw 'The PostgreSQL service account is a member of local Administrators; refusing to attest an elevated database service.'
}
$postgresDataRootAclEvidence = @($postgresDataRootAces | ForEach-Object {
    $rightsMask = [int]$_.FileSystemRights
    $rightsLabel = [string]$_.FileSystemRights
    if ($rightsMask -eq $expectedServiceRights) {
        # Keep a canonical human-readable label while retaining the raw mask.
        $rightsLabel = 'Modify'
    }
    [ordered]@{
        sid = (Get-Sid $_.IdentityReference)
        rights = $rightsLabel
        rightsMask = $rightsMask
        accessType = [string]$_.AccessControlType
        inherited = [bool]$_.IsInherited
    }
})

$protectedConnection = Unprotect-ConnectionString $connectionFile ([string]$state.ProvisioningAdminSid)

$connectionString = [string]$protectedConnection.ConnectionString
$connectionFileAcl = @($protectedConnection.FileAcl)
$pattern = '^Host=127\.0\.0\.1;Port=(\d{4,5});Database=mdgsm;Username=mdgsm_api_runtime;Password=([A-Za-z0-9_-]{40,80});Timeout=15;Command Timeout=30;Pooling=true$'
if ($connectionString -notmatch $pattern -or [int]$Matches[1] -ne [int]$state.Port) {
    throw 'The protected API connection string does not match the fixed local PostgreSQL runtime identity.'
}
$apiPassword = [string]$Matches[2]
$reportDirectory = [System.IO.Path]::GetDirectoryName([System.IO.Path]::GetFullPath($OutputPath))
Protect-AttestationDirectory $reportDirectory
$sqlPath = Join-Path $reportDirectory ('catalog-readonly-' + [Guid]::NewGuid().ToString('N') + '.sql')
$serviceSid = Get-ServiceSid $serviceName
$targetDesignation = if ($OperatorConfirmsDesignatedCentralHost) {
    'OPERATOR_CONFIRMED_DESIGNATED_CENTRAL_HOST'
} else {
    'NOT_CONFIRMED_BY_SCRIPT'
}

$sql = @'
BEGIN READ ONLY;
SELECT pg_catalog.jsonb_pretty(pg_catalog.jsonb_build_object(
    'evidenceScope', 'API_LOGIN_READ_ONLY_CATALOG',
    'transactionReadOnly', pg_catalog.current_setting('transaction_read_only'),
    'identity', pg_catalog.jsonb_build_object(
        'session_user', session_user,
        'current_user', current_user,
        'database', current_database(),
        'server_version', pg_catalog.version(),
        'server_version_num', pg_catalog.current_setting('server_version_num'),
        'server_address', pg_catalog.host(pg_catalog.inet_server_addr()),
        'server_port', pg_catalog.inet_server_port(),
        'transaction_isolation', pg_catalog.current_setting('transaction_isolation')
    ),
    'database', (
        SELECT pg_catalog.jsonb_build_object(
            'name', d.datname,
            'owner', pg_catalog.pg_get_userbyid(d.datdba),
            'acl', d.datacl::text,
            'encoding', pg_catalog.pg_encoding_to_char(d.encoding),
            'collation', d.datcollate,
            'character_type', d.datctype,
            'allow_connections', d.datallowconn
        )
        FROM pg_catalog.pg_database d
        WHERE d.datname = pg_catalog.current_database()
    ),
    'roles', COALESCE((
        SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'name', r.rolname,
            'can_login', r.rolcanlogin,
            'superuser', r.rolsuper,
            'create_database', r.rolcreatedb,
            'create_role', r.rolcreaterole,
            'replication', r.rolreplication,
            'bypass_rls', r.rolbypassrls,
            'inherit', r.rolinherit,
            'connection_limit', r.rolconnlimit,
            'valid_until', r.rolvaliduntil,
            'configuration', r.rolconfig
        ) ORDER BY r.rolname)
        FROM pg_catalog.pg_roles r
        WHERE r.rolname IN (
            session_user, 'mdgsm_runtime', 'mdgsm_schema_owner',
            'mdgsm_identity_bootstrap_fn_owner', 'mdgsm_bootstrap_executor',
            'migration_runner', 'postgres'
        )
    ), '[]'::jsonb),
    'role_memberships', COALESCE((
        SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'member', member.rolname,
            'granted_role', granted.rolname,
            'admin_option', m.admin_option,
            'inherit_option', m.inherit_option,
            'set_option', m.set_option
        ) ORDER BY member.rolname, granted.rolname)
        FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles member ON member.oid = m.member
        JOIN pg_catalog.pg_roles granted ON granted.oid = m.roleid
        WHERE member.rolname = session_user
           OR member.rolname IN ('mdgsm_bootstrap_executor','mdgsm_identity_bootstrap_fn_owner')
           OR granted.rolname IN ('mdgsm_bootstrap_executor','mdgsm_identity_bootstrap_fn_owner')
    ), '[]'::jsonb),
    'schemas', COALESCE((
        SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'name', n.nspname,
            'owner', pg_catalog.pg_get_userbyid(n.nspowner),
            'acl', n.nspacl::text,
            'effective_usage_for_session_user', pg_catalog.has_schema_privilege(session_user, n.oid, 'USAGE'),
            'effective_create_for_session_user', pg_catalog.has_schema_privilege(session_user, n.oid, 'CREATE'),
            'executor_usage', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_schema_privilege('mdgsm_bootstrap_executor', n.oid, 'USAGE') ELSE false END,
            'executor_create', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_schema_privilege('mdgsm_bootstrap_executor', n.oid, 'CREATE') ELSE false END,
            'function_owner_usage', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner')
                THEN pg_catalog.has_schema_privilege('mdgsm_identity_bootstrap_fn_owner', n.oid, 'USAGE') ELSE false END,
            'function_owner_create', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner')
                THEN pg_catalog.has_schema_privilege('mdgsm_identity_bootstrap_fn_owner', n.oid, 'CREATE') ELSE false END
        ) ORDER BY n.nspname)
        FROM pg_catalog.pg_namespace n
        WHERE n.nspname IN ('identity','identity_bootstrap','public')
    ), '[]'::jsonb),
    'relations', COALESCE((
        SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'schema', n.nspname,
            'name', c.relname,
            'kind', c.relkind::text,
            'owner', pg_catalog.pg_get_userbyid(c.relowner),
            'acl', c.relacl::text,
            'row_security_enabled', c.relrowsecurity,
            'row_security_forced', c.relforcerowsecurity,
            'effective_select_for_session_user', pg_catalog.has_table_privilege(session_user, c.oid, 'SELECT'),
            'effective_insert_for_session_user', pg_catalog.has_table_privilege(session_user, c.oid, 'INSERT'),
            'effective_update_for_session_user', pg_catalog.has_table_privilege(session_user, c.oid, 'UPDATE'),
            'effective_delete_for_session_user', pg_catalog.has_table_privilege(session_user, c.oid, 'DELETE'),
            'executor_select', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_table_privilege('mdgsm_bootstrap_executor', c.oid, 'SELECT') ELSE false END,
            'executor_insert', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_table_privilege('mdgsm_bootstrap_executor', c.oid, 'INSERT') ELSE false END,
            'executor_update', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_table_privilege('mdgsm_bootstrap_executor', c.oid, 'UPDATE') ELSE false END,
            'executor_delete', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_table_privilege('mdgsm_bootstrap_executor', c.oid, 'DELETE') ELSE false END
        ) ORDER BY n.nspname,c.relname)
        FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname IN ('identity','identity_bootstrap')
          AND c.relkind IN ('r','p','v','m','f')
    ), '[]'::jsonb),
    'sequences', COALESCE((
        SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'schema', n.nspname,
            'name', c.relname,
            'owner', pg_catalog.pg_get_userbyid(c.relowner),
            'acl', c.relacl::text,
            'effective_select_for_session_user', pg_catalog.has_sequence_privilege(session_user, c.oid, 'SELECT'),
            'effective_usage_for_session_user', pg_catalog.has_sequence_privilege(session_user, c.oid, 'USAGE'),
            'effective_update_for_session_user', pg_catalog.has_sequence_privilege(session_user, c.oid, 'UPDATE'),
            'executor_select', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_sequence_privilege('mdgsm_bootstrap_executor', c.oid, 'SELECT') ELSE false END,
            'executor_usage', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_sequence_privilege('mdgsm_bootstrap_executor', c.oid, 'USAGE') ELSE false END,
            'executor_update', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_sequence_privilege('mdgsm_bootstrap_executor', c.oid, 'UPDATE') ELSE false END
        ) ORDER BY n.nspname,c.relname)
        FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname IN ('identity','identity_bootstrap')
          AND c.relkind = 'S'
    ), '[]'::jsonb),
    'column_privileges', COALESCE((
        SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'schema', n.nspname,
            'relation', c.relname,
            'column', a.attname,
            'acl', a.attacl::text,
            'effective_select_for_session_user', pg_catalog.has_column_privilege(session_user, c.oid, a.attnum, 'SELECT'),
            'effective_insert_for_session_user', pg_catalog.has_column_privilege(session_user, c.oid, a.attnum, 'INSERT'),
            'effective_update_for_session_user', pg_catalog.has_column_privilege(session_user, c.oid, a.attnum, 'UPDATE'),
            'executor_select', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_column_privilege('mdgsm_bootstrap_executor', c.oid, a.attnum, 'SELECT') ELSE false END,
            'executor_insert', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_column_privilege('mdgsm_bootstrap_executor', c.oid, a.attnum, 'INSERT') ELSE false END,
            'executor_update', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_column_privilege('mdgsm_bootstrap_executor', c.oid, a.attnum, 'UPDATE') ELSE false END,
            'function_owner_select', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner')
                THEN pg_catalog.has_column_privilege('mdgsm_identity_bootstrap_fn_owner', c.oid, a.attnum, 'SELECT') ELSE false END,
            'function_owner_insert', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner')
                THEN pg_catalog.has_column_privilege('mdgsm_identity_bootstrap_fn_owner', c.oid, a.attnum, 'INSERT') ELSE false END,
            'function_owner_update', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner')
                THEN pg_catalog.has_column_privilege('mdgsm_identity_bootstrap_fn_owner', c.oid, a.attnum, 'UPDATE') ELSE false END
        ) ORDER BY n.nspname,c.relname,a.attnum)
        FROM pg_catalog.pg_attribute a
        JOIN pg_catalog.pg_class c ON c.oid = a.attrelid
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname IN ('identity','identity_bootstrap')
          AND c.relkind IN ('r','p','v','m','f')
          AND a.attnum > 0
          AND NOT a.attisdropped
    ), '[]'::jsonb),
    'routines', COALESCE((
        SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'schema', n.nspname,
            'name', p.proname,
            'identity_arguments', pg_catalog.pg_get_function_identity_arguments(p.oid),
            'owner', pg_catalog.pg_get_userbyid(p.proowner),
            'volatility', p.provolatile::text,
            'security_definer', p.prosecdef,
            'configuration', p.proconfig,
            'acl', p.proacl::text,
            'effective_execute_for_session_user', pg_catalog.has_function_privilege(session_user, p.oid, 'EXECUTE'),
            'effective_execute_for_executor', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                THEN pg_catalog.has_function_privilege('mdgsm_bootstrap_executor', p.oid, 'EXECUTE') ELSE false END,
            'public_execute', COALESCE((
                SELECT pg_catalog.bool_or(x.grantee = 0 AND x.privilege_type = 'EXECUTE')
                FROM pg_catalog.aclexplode(COALESCE(p.proacl, pg_catalog.acldefault('f', p.proowner))) x
            ), false),
            'definition', pg_catalog.pg_get_functiondef(p.oid)
        ) ORDER BY n.nspname,p.proname,pg_catalog.pg_get_function_identity_arguments(p.oid))
        FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'identity_bootstrap'
           OR p.proname IN ('issue_initial_owner_challenge_v1','claim_initial_product_owner_v1')
    ), '[]'::jsonb),
    'effective_bootstrap_capabilities', pg_catalog.jsonb_build_object(
        'identity_schema_exists', EXISTS (SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname='identity'),
        'identity_bootstrap_schema_exists', EXISTS (SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap'),
        'identity_bootstrap_schema_usage', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap')
            THEN pg_catalog.has_schema_privilege(session_user, 'identity_bootstrap', 'USAGE') ELSE false END,
        'executor_role_exists', EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor'),
        'executor_set_capability', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
            THEN pg_catalog.pg_has_role(session_user, (SELECT oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor'), 'SET') ELSE false END,
        'issue_routine_exists', EXISTS (
            SELECT 1 FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
            WHERE n.nspname='identity_bootstrap' AND p.proname='issue_initial_owner_challenge_v1'),
        'claim_routine_exists', EXISTS (
            SELECT 1 FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
            WHERE n.nspname='identity_bootstrap' AND p.proname='claim_initial_product_owner_v1')
    )
));
COMMIT;
'@

try {
    [System.IO.File]::WriteAllText($sqlPath, $sql, [System.Text.UTF8Encoding]::new($false))
    $databaseEvidence = Invoke-ApiLoginReadOnlyCatalog $psqlPath ([string]$state.Port) $apiPassword $sqlPath

    # Keep function bodies out of the evidence file. Store a SHA-256 digest of
    # each catalog definition so the reviewer can compare exact source versions
    # without distributing implementation text with the deployment attestation.
    foreach ($routine in @($databaseEvidence.routines)) {
        if ($null -ne $routine -and $routine.PSObject.Properties.Name -contains 'definition') {
            $definitionBytes = [System.Text.Encoding]::UTF8.GetBytes([string]$routine.definition)
            $definitionSha = [System.Security.Cryptography.SHA256]::Create()
            try {
                $routine | Add-Member -MemberType NoteProperty -Name definitionSha256 -Value (
                    [System.BitConverter]::ToString($definitionSha.ComputeHash($definitionBytes)).Replace('-', '').ToLowerInvariant()) -Force
            }
            finally {
                [System.Array]::Clear($definitionBytes, 0, $definitionBytes.Length)
                $definitionSha.Dispose()
            }
            $routine.PSObject.Properties.Remove('definition')
        }
    }

    if ($databaseEvidence.evidenceScope -ne 'API_LOGIN_READ_ONLY_CATALOG' -or
        $databaseEvidence.transactionReadOnly -ne 'on' -or
        $databaseEvidence.identity.session_user -ne 'mdgsm_api_runtime' -or
        $databaseEvidence.identity.current_user -ne 'mdgsm_api_runtime' -or
        $databaseEvidence.identity.database -ne 'mdgsm' -or
        ([int]$databaseEvidence.identity.server_version_num -lt 180000 -or [int]$databaseEvidence.identity.server_version_num -ge 190000) -or
        $databaseEvidence.identity.server_address -ne '127.0.0.1' -or
        [int]$databaseEvidence.identity.server_port -ne [int]$state.Port) {
        throw 'The live API LOGIN identity tuple did not match the central PostgreSQL runtime requirements.'
    }

    $report = [ordered]@{
        schemaVersion = 1
        evidenceScope = 'HOST_LOCAL_INSTALLATION_READ_ONLY_ATTESTATION'
        collectedAtUtc = [DateTime]::UtcNow.ToString('o')
        targetDesignation = $targetDesignation
        machine = [ordered]@{
            computerName = $env:COMPUTERNAME
            domain = $env:USERDOMAIN
            operatingSystem = (Get-CimInstance -ClassName Win32_OperatingSystem).Caption
            githubActionsRunner = ($env:GITHUB_ACTIONS -eq 'true')
        }
        windowsService = [ordered]@{
            name = $serviceName
            state = [string]$service.State
            startName = [string]$service.StartName
            serviceSid = $serviceSid
        }
        postgresqlService = [ordered]@{
            name = [string]$postgresService.Name
            state = [string]$postgresService.State
            startName = [string]$postgresService.StartName
            serviceBinaryPath = $servicePath
            expectedBinaryPath = $expectedPgCtlPath
            expectedDataDirectory = $pgDataDirectory
        }
        onDiskClusterIdentity = [ordered]@{
            method = 'pg_controldata'
            systemIdentifier = $onDiskSystemIdentifier
            dataDirectory = $pgDataDirectory
            executable = $pgControlDataPath
        }
        postgresqlDataRootAcl = [ordered]@{
            path = $postgresDataRoot
            ownerSid = $postgresDataRootOwnerSid
            serviceAccountSid = $postgresServiceSid
            serviceAccountIsLocalAdministrator = $false
            accessControlEntries = $postgresDataRootAclEvidence
        }
        protectedConnectionFileOwnerSid = [string]$protectedConnection.OwnerSid
        protectedConnectionFileAcl = $connectionFileAcl
        installerState = [ordered]@{
            databaseName = [string]$state.DatabaseName
            runtimeLogin = [string]$state.RuntimeLogin
            postgreSqlMajor = [int]$state.PostgreSqlMajor
            port = [int]$state.Port
            postgreSqlSystemIdentifier = [string]$state.PostgreSqlSystemIdentifier
            runtimeIdentityVerifiedAtUtc = [string]$state.RuntimeIdentityVerifiedAtUtc
        }
        database = $databaseEvidence
        statement = 'Catalog-only queries executed inside BEGIN READ ONLY / COMMIT using session_user mdgsm_api_runtime. No DDL, DML, role changes, migration, or schema writes were issued.'
    }

    $json = $report | ConvertTo-Json -Depth 24
    $tempOutput = $OutputPath + '.tmp'
    [System.IO.File]::WriteAllText($tempOutput, $json, [System.Text.UTF8Encoding]::new($false))
    $fileAcl = [System.Security.AccessControl.FileSecurity]::new()
    $currentSid = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $systemSid = [Security.Principal.SecurityIdentifier]::new('S-1-5-18')
    $fileAcl.SetAccessRuleProtection($true, $false)
    $fileAcl.SetOwner($currentSid)
    foreach ($sid in @($currentSid, $systemSid)) {
        $rule = [System.Security.AccessControl.FileSystemAccessRule]::new(
            $sid, [System.Security.AccessControl.FileSystemRights]::FullControl,
            [System.Security.AccessControl.AccessControlType]::Allow)
        $fileAcl.AddAccessRule($rule)
    }
    [System.IO.File]::SetAccessControl($tempOutput, $fileAcl)
    if (Test-Path -LiteralPath $OutputPath) { throw 'The read-only attestation output already exists; refusing to overwrite evidence.' }
    [System.IO.File]::Move($tempOutput, $OutputPath)

    $reportHash = (Get-FileHash -LiteralPath $OutputPath -Algorithm SHA256).Hash.ToLowerInvariant()
    Write-Output ('ATTESTATION_FILE=' + $OutputPath)
    Write-Output ('ATTESTATION_SHA256=' + $reportHash)
    Write-Output 'API PostgreSQL identity verified: session_user=mdgsm_api_runtime; current_user=mdgsm_api_runtime; database=mdgsm; major=18; server=127.0.0.1.'
    Write-Output 'All PostgreSQL catalog queries ran in a READ ONLY transaction under the API LOGIN.'
}
finally {
    if (Test-Path -LiteralPath $sqlPath) { Remove-Item -LiteralPath $sqlPath -Force -ErrorAction SilentlyContinue }
    if (Test-Path -LiteralPath ($OutputPath + '.tmp')) { Remove-Item -LiteralPath ($OutputPath + '.tmp') -Force -ErrorAction SilentlyContinue }
    $apiPassword = $null
    $connectionString = $null
    $protectedConnection = $null
    $databaseEvidence = $null
}
