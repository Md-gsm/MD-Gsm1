[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][ValidateRange(5432, 5500)][int] $Port,
    [Parameter(Mandatory = $true)][string] $ClusterAdminSecretPath,
    [Parameter(Mandatory = $true)][string] $OperationsSqlDirectory,
    [Parameter(Mandatory = $true)][string] $DatabaseMigratorPath,
    [string] $MigrationSecretPath = (Join-Path $env:ProgramData 'MD-Gsm\Secrets\Migration\migration-login.dpapi'),
    [switch] $IsFreshInstall
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Security -ErrorAction Stop

$psqlPath = Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18\bin\psql.exe'
$tempDirectory = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL'
$script:createdMigrationSecret = $false
$script:createdMigrationSecretDirectory = $false
$script:adminPassword = $null
$script:migrationPassword = $null
$script:savedPgPassword = $env:PGPASSWORD

function Get-SetupAdminSid {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Application migration activation requires elevated Setup.'
    }
    return $identity.User
}

function Assert-PrivateDirectory([string] $Path, [bool] $Create) {
    $adminSid = Get-SetupAdminSid
    $systemSid = [System.Security.Principal.SecurityIdentifier]::new('S-1-5-18')
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        if (-not $Create) { throw 'The protected migration secret directory is missing.' }
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
        $script:createdMigrationSecretDirectory = $true
        $acl = [System.Security.AccessControl.DirectorySecurity]::new()
        $acl.SetAccessRuleProtection($true, $false)
        $acl.SetOwner($adminSid)
        foreach ($sid in @($adminSid, $systemSid)) {
            $rule = [System.Security.AccessControl.FileSystemAccessRule]::new(
                $sid,
                [System.Security.AccessControl.FileSystemRights]::FullControl,
                [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [System.Security.AccessControl.InheritanceFlags]::ObjectInherit,
                [System.Security.AccessControl.PropagationFlags]::None,
                [System.Security.AccessControl.AccessControlType]::Allow)
            $acl.AddAccessRule($rule)
        }
        [System.IO.Directory]::SetAccessControl($Path, $acl)
        return
    }

    $existing = Get-Acl -LiteralPath $Path -ErrorAction Stop
    if (-not $existing.AreAccessRulesProtected) {
        throw 'The existing migration secret directory inherits access; refusing to widen or rewrite it.'
    }
    $rules = @($existing.Access)
    if ($rules.Count -ne 2) {
        throw 'The existing migration secret directory ACL is not the exact Setup/SYSTEM boundary.'
    }
    $seen = @{}
    foreach ($rule in $rules) {
        $sid = $rule.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value
        if ($sid -notin @($adminSid.Value, $systemSid.Value) -or
            $rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow -or
            $rule.IsInherited -or
            [int]$rule.FileSystemRights -ne [int][System.Security.AccessControl.FileSystemRights]::FullControl) {
            throw 'The existing migration secret directory ACL contains an unexpected principal or right.'
        }
        $seen[$sid] = $true
    }
    if (-not $seen.ContainsKey($adminSid.Value) -or -not $seen.ContainsKey($systemSid.Value)) {
        throw 'The existing migration secret directory is missing the exact Setup or SYSTEM principal.'
    }
}

function Set-PrivateFileAcl([string] $Path) {
    $adminSid = Get-SetupAdminSid
    $systemSid = [System.Security.Principal.SecurityIdentifier]::new('S-1-5-18')
    $acl = [System.Security.AccessControl.FileSecurity]::new()
    $acl.SetAccessRuleProtection($true, $false)
    $acl.SetOwner($adminSid)
    foreach ($sid in @($adminSid, $systemSid)) {
        $rule = [System.Security.AccessControl.FileSystemAccessRule]::new(
            $sid, [System.Security.AccessControl.FileSystemRights]::FullControl,
            [System.Security.AccessControl.AccessControlType]::Allow)
        $acl.AddAccessRule($rule)
    }
    [System.IO.File]::SetAccessControl($Path, $acl)
}

function Protect-MigrationSecret([string] $Value, [string] $Path) {
    $parent = Split-Path -Parent $Path
    $createDirectory = -not (Test-Path -LiteralPath $parent -PathType Container)
    Assert-PrivateDirectory $parent $createDirectory
    if (Test-Path -LiteralPath $Path) {
        throw 'The migration credential already exists; Setup will not overwrite or rotate it.'
    }
    $plain = [System.Text.Encoding]::UTF8.GetBytes($Value)
    $cipher = [System.Security.Cryptography.ProtectedData]::Protect(
        $plain, $null, [System.Security.Cryptography.DataProtectionScope]::LocalMachine)
    try {
        $stream = [System.IO.File]::Open(
            $Path, [System.IO.FileMode]::CreateNew,
            [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        $script:createdMigrationSecret = $true
        try { $stream.Write($cipher, 0, $cipher.Length) }
        finally { $stream.Dispose() }
        Set-PrivateFileAcl $Path
    }
    finally {
        [System.Array]::Clear($plain, 0, $plain.Length)
        [System.Array]::Clear($cipher, 0, $cipher.Length)
    }
}

function Unprotect-Secret([string] $Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw 'A required DPAPI-protected Setup credential is missing.'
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

function New-MigrationPassword {
    $bytes = [byte[]]::new(48)
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) }
    finally { $rng.Dispose() }
    try {
        return [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
    }
    finally { [System.Array]::Clear($bytes, 0, $bytes.Length) }
}

function ConvertTo-SqlLiteral([string] $Value) {
    return "'" + $Value.Replace("'", "''") + "'"
}

function Invoke-Psql([string] $Database, [string] $User, [string] $Password, [string] $Sql) {
    $path = Join-Path $tempDirectory ('migration-' + [Guid]::NewGuid().ToString('N') + '.sql')
    try {
        [System.IO.File]::WriteAllText($path, $Sql, [System.Text.UTF8Encoding]::new($false))
        Set-PrivateFileAcl $path
        $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
        $startInfo.FileName = $psqlPath
        $startInfo.Arguments = '-X -w -h 127.0.0.1 -p ' + $Port +
            ' -U "' + $User + '" -d "' + $Database +
            '" -v ON_ERROR_STOP=1 -t -A -f "' + $path + '"'
        $startInfo.UseShellExecute = $false
        $startInfo.CreateNoWindow = $true
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true
        $startInfo.EnvironmentVariables['PGPASSWORD'] = $Password
        $process = [System.Diagnostics.Process]::new()
        $process.StartInfo = $startInfo
        try {
            if (-not $process.Start()) { throw 'Could not start the PostgreSQL command-line client.' }
            $stdoutTask = $process.StandardOutput.ReadToEndAsync()
            $stderrTask = $process.StandardError.ReadToEndAsync()
            $process.WaitForExit()
            $stdout = $stdoutTask.GetAwaiter().GetResult()
            if ($process.ExitCode -ne 0) {
                throw 'A PostgreSQL migration-provisioning SQL operation failed; database diagnostics were suppressed.'
            }
            return $stdout.Trim()
        }
        finally { $process.Dispose() }
    }
    finally {
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
        }
    }
}

function Get-RoleAttribute([string] $Role, [string] $Password) {
    $sql = @"
SELECT CASE
    WHEN NOT rolcanlogin AND NOT rolsuper AND NOT rolcreatedb
         AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls
         AND NOT rolinherit THEN 'owner'
    WHEN rolcanlogin AND NOT rolsuper AND NOT rolcreatedb
         AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls
         AND NOT rolinherit THEN 'login'
    ELSE 'invalid'
END
FROM pg_catalog.pg_roles
WHERE rolname = '$Role';
"@
    return Invoke-Psql 'postgres' 'postgres' $Password $sql
}

try {
    if (-not (Test-Path -LiteralPath $psqlPath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $DatabaseMigratorPath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $ClusterAdminSecretPath -PathType Leaf)) {
        throw 'A required PostgreSQL binary, migration executable or protected cluster credential is missing.'
    }
    if (-not (Test-Path -LiteralPath $OperationsSqlDirectory -PathType Container)) {
        throw 'The bundled application Runtime grants directory is missing.'
    }
    foreach ($name in @(
        'identityaccess-runtime-role-grants.sql',
        'organization-first-run-runtime-role-grants.sql',
        'accounting-first-run-runtime-role-grants.sql'
    )) {
        $file = Join-Path $OperationsSqlDirectory $name
        if (-not (Test-Path -LiteralPath $file -PathType Leaf) -or
            (Get-Item -LiteralPath $file).Length -le 0) {
            throw ('A required application Runtime grants file is missing or empty: ' + $name)
        }
    }

    $migrationDirectory = Split-Path -Parent $MigrationSecretPath
    Assert-PrivateDirectory $migrationDirectory (-not (Test-Path -LiteralPath $migrationDirectory -PathType Container))
    $adminBundle = Unprotect-Secret $ClusterAdminSecretPath | ConvertFrom-Json
    $script:adminPassword = [string]$adminBundle.SuperuserPassword
    if ([string]::IsNullOrWhiteSpace($script:adminPassword)) {
        throw 'The protected PostgreSQL maintenance credential is invalid.'
    }

    $ownerExists = Invoke-Psql 'postgres' 'postgres' $script:adminPassword "SELECT count(*)::text FROM pg_catalog.pg_roles WHERE rolname='mdgsm_schema_owner';"
    $loginExists = Invoke-Psql 'postgres' 'postgres' $script:adminPassword "SELECT count(*)::text FROM pg_catalog.pg_roles WHERE rolname='migration_runner';"
    $secretExists = Test-Path -LiteralPath $MigrationSecretPath -PathType Leaf
    if (($ownerExists -eq '1' -or $loginExists -eq '1') -and -not $secretExists) {
        throw 'A migration role already exists but its protected credential is missing; Setup will not reset or adopt it.'
    }

    if ($secretExists) {
        $script:migrationPassword = Unprotect-Secret $MigrationSecretPath
        if ($script:migrationPassword -notmatch '^[A-Za-z0-9_-]{40,80}$') {
            throw 'The protected migration LOGIN credential is invalid.'
        }
        $acl = Get-Acl -LiteralPath $MigrationSecretPath -ErrorAction Stop
        $adminSid = (Get-SetupAdminSid).Value
        $expectedSids = @($adminSid, 'S-1-5-18')
        if (-not $acl.AreAccessRulesProtected -or @($acl.Access).Count -ne 2) {
            throw 'The existing migration credential file ACL is not the exact Setup/SYSTEM boundary.'
        }
        $seenSids = @{}
        foreach ($rule in $acl.Access) {
            $sid = $rule.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value
            if ($sid -notin $expectedSids -or
                $rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow -or
                $rule.IsInherited -or
                [int]$rule.FileSystemRights -ne [int][System.Security.AccessControl.FileSystemRights]::FullControl) {
                throw 'The existing migration credential file ACL contains an unexpected principal or right.'
            }
            $seenSids[$sid] = $true
        }
        if (-not $seenSids.ContainsKey($adminSid) -or -not $seenSids.ContainsKey('S-1-5-18')) {
            throw 'The existing migration credential file ACL is missing Setup or SYSTEM.'
        }
    }
    else {
        $script:migrationPassword = New-MigrationPassword
        Protect-MigrationSecret $script:migrationPassword $MigrationSecretPath
        $script:createdMigrationSecret = $true
    }

    $ownerAttribute = Get-RoleAttribute 'mdgsm_schema_owner' $script:adminPassword
    if ([string]::IsNullOrWhiteSpace($ownerAttribute)) {
        Invoke-Psql 'postgres' 'postgres' $script:adminPassword 'CREATE ROLE mdgsm_schema_owner NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;' | Out-Null
        $ownerAttribute = Get-RoleAttribute 'mdgsm_schema_owner' $script:adminPassword
    }
    if ($ownerAttribute -ne 'owner') {
        throw 'The existing schema-owner role has unexpected attributes; Setup will not repair or broaden it.'
    }

    $loginAttribute = Get-RoleAttribute 'migration_runner' $script:adminPassword
    if ([string]::IsNullOrWhiteSpace($loginAttribute)) {
        $passwordLiteral = ConvertTo-SqlLiteral $script:migrationPassword
        $createLogin = 'CREATE ROLE migration_runner LOGIN PASSWORD ' + $passwordLiteral +
            ' NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;'
        Invoke-Psql 'postgres' 'postgres' $script:adminPassword $createLogin | Out-Null
        $loginAttribute = Get-RoleAttribute 'migration_runner' $script:adminPassword
    }
    if ($loginAttribute -ne 'login') {
        throw 'The existing migration LOGIN has unexpected attributes; Setup will not repair or broaden it.'
    }

    $membership = Invoke-Psql 'postgres' 'postgres' $script:adminPassword @"
SELECT CASE
    WHEN count(*) = 0 THEN 'none'
    WHEN count(*) = 1 AND count(*) FILTER (
        WHERE granted.rolname='mdgsm_schema_owner'
          AND NOT m.inherit_option AND m.set_option AND NOT m.admin_option
    ) = 1 THEN 'exact'
    ELSE 'invalid'
END
FROM pg_catalog.pg_auth_members m
JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
JOIN pg_catalog.pg_roles member ON member.oid=m.member
WHERE member.rolname='migration_runner';
"@
    if ($membership -eq 'none') {
        Invoke-Psql 'postgres' 'postgres' $script:adminPassword 'GRANT mdgsm_schema_owner TO migration_runner WITH ADMIN FALSE, INHERIT FALSE, SET TRUE;' | Out-Null
        $membership = Invoke-Psql 'postgres' 'postgres' $script:adminPassword @"
SELECT CASE WHEN count(*) = 1 AND count(*) FILTER (
    WHERE granted.rolname='mdgsm_schema_owner'
      AND NOT m.inherit_option AND m.set_option AND NOT m.admin_option
) = 1 THEN 'exact' ELSE 'invalid' END
FROM pg_catalog.pg_auth_members m
JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
JOIN pg_catalog.pg_roles member ON member.oid=m.member
WHERE member.rolname='migration_runner';
"@
    }
    if ($membership -ne 'exact') {
        throw 'The migration LOGIN does not have the one exact SET-only schema-owner membership.'
    }

    $ownerMembershipCount = Invoke-Psql 'postgres' 'postgres' $script:adminPassword "SELECT count(*)::text FROM pg_catalog.pg_auth_members m JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid WHERE granted.rolname='mdgsm_schema_owner';"
    $loginInboundCount = Invoke-Psql 'postgres' 'postgres' $script:adminPassword "SELECT count(*)::text FROM pg_catalog.pg_auth_members m JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid WHERE granted.rolname='migration_runner';"
    if ($ownerMembershipCount -ne '1' -or $loginInboundCount -ne '0') {
        throw 'The migration role graph contains an unexpected membership.'
    }

    Invoke-Psql 'postgres' 'postgres' $script:adminPassword 'GRANT CONNECT ON DATABASE mdgsm TO migration_runner;' | Out-Null
    Invoke-Psql 'mdgsm' 'postgres' $script:adminPassword 'REVOKE CREATE ON DATABASE mdgsm FROM PUBLIC; REVOKE CREATE ON DATABASE mdgsm FROM mdgsm_runtime; REVOKE CREATE ON SCHEMA public FROM PUBLIC; REVOKE CREATE ON SCHEMA public FROM mdgsm_runtime; GRANT CREATE ON DATABASE mdgsm TO mdgsm_schema_owner; GRANT CREATE ON SCHEMA public TO mdgsm_schema_owner;' | Out-Null

    $identityBoundary = Invoke-Psql 'mdgsm' 'postgres' $script:adminPassword @'
SELECT (
    has_database_privilege('mdgsm_schema_owner','mdgsm','CREATE')
    AND has_schema_privilege('mdgsm_schema_owner','public','CREATE')
    AND NOT has_database_privilege('migration_runner','mdgsm','CREATE')
    AND NOT has_schema_privilege('migration_runner','public','CREATE')
    AND NOT has_database_privilege('mdgsm_runtime','mdgsm','CREATE')
    AND NOT has_schema_privilege('mdgsm_runtime','public','CREATE')
)::text;
'@
    if ($identityBoundary -ne 'true') {
        throw 'The migration LOGIN does not have the exact no-CREATE boundary outside SET ROLE.'
    }

    $savedConnectionString = $env:ConnectionStrings__MDGsmDatabase
    $savedLoginRole = $env:MDGSM_MIGRATION_LOGIN_ROLE
    $savedOwnerRole = $env:MDGSM_MIGRATION_OWNER_ROLE
    $savedConfirmation = $env:MDGSM_UNMARKED_DB_CONFIRMATION
    try {
        $env:ConnectionStrings__MDGsmDatabase = 'Host=127.0.0.1;Port=' + $Port +
            ';Database=mdgsm;Username=migration_runner;Password=' + $script:migrationPassword +
            ';Timeout=15;Command Timeout=120'
        $env:MDGSM_MIGRATION_LOGIN_ROLE = 'migration_runner'
        $env:MDGSM_MIGRATION_OWNER_ROLE = 'mdgsm_schema_owner'
        $env:MDGSM_UNMARKED_DB_CONFIRMATION = 'APPLY-TO-NON-DISPOSABLE-DATABASE'

        $firstOutput = @(& $DatabaseMigratorPath '--allow-unmarked-database' 2>&1)
        $firstExit = $LASTEXITCODE
        if ($firstExit -ne 0 -or
            (($firstOutput -join '|') -notmatch 'PASS: migration run completed; database=mdgsm; sessionLogin=migration_runner; effectiveOwner=mdgsm_schema_owner; newlyApplied=')) {
            throw 'The application-owned DatabaseMigrationRunner failed against the exact managed PostgreSQL database.'
        }
        Write-Host 'PASS: application migrations applied by migration_runner with SET-only schema-owner authority.'

        $databaseMarker = Invoke-Psql 'mdgsm' 'postgres' $script:adminPassword "SELECT COALESCE(shobj_description(oid,'pg_database'),'') FROM pg_database WHERE datname='mdgsm';"
        $migrationCiRunId = [string]$env:GITHUB_RUN_ID
        $migrationCiRunAttempt = [string]$env:GITHUB_RUN_ATTEMPT
        $isDisposableCiDatabase = (
            $env:GITHUB_ACTIONS -ceq 'true' -and
            $env:MDGSM_WINDOWS_INSTALLER_CI_DISPOSABLE -ceq 'true' -and
            -not [string]::IsNullOrWhiteSpace($migrationCiRunId) -and
            $migrationCiRunId -notmatch '[^0-9]' -and
            -not [string]::IsNullOrWhiteSpace($migrationCiRunAttempt) -and
            $migrationCiRunAttempt -notmatch '[^0-9]' -and
            $databaseMarker -ceq ('MDGSM_DISPOSABLE_TEST_DB;windows-preview-installer-ci;' +
                $migrationCiRunId + ';' + $migrationCiRunAttempt)
        )
        $expectedHistory = if ($isDisposableCiDatabase) { '53|62' } else { '52|61' }
        $history = Invoke-Psql 'mdgsm' 'postgres' $script:adminPassword "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;"
        if ($history -ne $expectedHistory) {
            throw "The application migration history '$history' does not match the authorized deployment boundary '$expectedHistory'."
        }
        if (-not $isDisposableCiDatabase -and (($firstOutput -join '|') -notmatch 'skippedDisposableOnly=62')) {
            throw 'The deployment migrator did not explicitly report skipping disposable-only Migration 0062.'
        }
        $coaStatusMatrix = Invoke-Psql 'mdgsm' 'postgres' $script:adminPassword "SELECT count(*)::text || '|' || count(*) FILTER (WHERE account_status='INACTIVE')::text || '|' || count(*) FILTER (WHERE account_status='DRAFT')::text || '|' || count(*) FILTER (WHERE account_status='UNRESOLVED')::text || '|' || count(*) FILTER (WHERE account_status='ACTIVE')::text || '|' || count(*) FILTER (WHERE account_status='BLOCKED')::text || '|' || count(*) FILTER (WHERE account_status='RETIRED')::text || '|' || count(*) FILTER (WHERE posting_eligibility='BLOCKED' AND postable IS NOT TRUE AND direct_posting_allowed IS NOT TRUE)::text FROM accounting.coa_current_account_definitions;"
        if ($coaStatusMatrix -ne '81|0|0|0|81|0|0|81') {
            throw 'The Accounting COA lifecycle status matrix must show 81 ACTIVE accounts while all 81 Posting states remain fail-closed.'
        }

        $secondOutput = @(& $DatabaseMigratorPath '--allow-unmarked-database' 2>&1)
        $secondExit = $LASTEXITCODE
        if ($secondExit -ne 0 -or (($secondOutput -join '|') -notmatch 'newlyApplied=0;')) {
            throw 'The second application migration run was not idempotent.'
        }
        Write-Host 'PASS: application Migration Runner replay verified newlyApplied=0.'

        $migrationIdentity = Invoke-Psql 'mdgsm' 'migration_runner' $script:migrationPassword "SELECT session_user || '|' || current_user || '|' || current_database() || '|' || (current_setting('server_version_num')::integer / 10000)::text;"
        if ($migrationIdentity -ne 'migration_runner|migration_runner|mdgsm|18') {
            throw 'The migration LOGIN did not prove its exact live PostgreSQL identity.'
        }
    }
    finally {
        if ($null -eq $savedConnectionString) { Remove-Item Env:ConnectionStrings__MDGsmDatabase -ErrorAction SilentlyContinue }
        else { $env:ConnectionStrings__MDGsmDatabase = $savedConnectionString }
        if ($null -eq $savedLoginRole) { Remove-Item Env:MDGSM_MIGRATION_LOGIN_ROLE -ErrorAction SilentlyContinue }
        else { $env:MDGSM_MIGRATION_LOGIN_ROLE = $savedLoginRole }
        if ($null -eq $savedOwnerRole) { Remove-Item Env:MDGSM_MIGRATION_OWNER_ROLE -ErrorAction SilentlyContinue }
        else { $env:MDGSM_MIGRATION_OWNER_ROLE = $savedOwnerRole }
        if ($null -eq $savedConfirmation) { Remove-Item Env:MDGSM_UNMARKED_DB_CONFIRMATION -ErrorAction SilentlyContinue }
        else { $env:MDGSM_UNMARKED_DB_CONFIRMATION = $savedConfirmation }
    }

    foreach ($name in @(
        'identityaccess-runtime-role-grants.sql',
        'organization-first-run-runtime-role-grants.sql',
        'accounting-first-run-runtime-role-grants.sql'
    )) {
        $sqlPath = Join-Path $OperationsSqlDirectory $name
        $sql = [System.IO.File]::ReadAllText($sqlPath, [System.Text.Encoding]::UTF8)
        Invoke-Psql 'mdgsm' 'postgres' $script:adminPassword $sql | Out-Null
        Write-Host ('PASS: restricted Runtime privileges applied: ' + $name)
    }

    $postcondition = Invoke-Psql 'mdgsm' 'postgres' $script:adminPassword @'
SELECT (
    (SELECT count(*) FROM pg_catalog.pg_namespace n
      WHERE n.nspname IN ('identity','organization','accounting')
        AND pg_catalog.pg_get_userbyid(n.nspowner)='mdgsm_schema_owner') = 3
    AND to_regclass('organization.audit_outbox_events') IS NOT NULL
    AND to_regclass('organization.audit_outbox_delivery') IS NOT NULL
    AND to_regclass('organization.first_run_receipts') IS NOT NULL
    AND to_regclass('accounting.initial_fiscal_period_receipts') IS NOT NULL
    AND has_schema_privilege('mdgsm_runtime','organization','USAGE')
    AND NOT has_schema_privilege('mdgsm_runtime','organization','CREATE')
    AND has_table_privilege('mdgsm_runtime','organization.audit_outbox_events','SELECT')
    AND has_table_privilege('mdgsm_runtime','organization.audit_outbox_events','INSERT')
    AND NOT has_table_privilege('mdgsm_runtime','organization.audit_outbox_events','UPDATE')
    AND has_schema_privilege('mdgsm_runtime','accounting','USAGE')
    AND NOT has_schema_privilege('mdgsm_runtime','accounting','CREATE')
    AND has_schema_privilege('mdgsm_runtime','identity','USAGE')
    AND NOT has_schema_privilege('mdgsm_runtime','identity','CREATE')
    AND has_table_privilege('mdgsm_runtime','accounting.fiscal_periods','INSERT')
    AND NOT has_table_privilege('mdgsm_runtime','accounting.fiscal_periods','UPDATE')
    AND has_table_privilege('mdgsm_runtime','identity.accounts','SELECT')
    AND NOT has_table_privilege('mdgsm_runtime','identity.accounts','INSERT')
    AND has_function_privilege(
        'mdgsm_runtime',
        'identity.resolve_initial_owner_binding_evidence(uuid, uuid)',
        'EXECUTE')
    AND (
        SELECT pg_catalog.pg_get_userbyid(proowner)='mdgsm_schema_owner'
        FROM pg_catalog.pg_proc
        WHERE oid='identity.resolve_initial_owner_binding_evidence(uuid, uuid)'::regprocedure
    )
    AND NOT has_table_privilege('mdgsm_runtime','identity.product_owner_bindings','SELECT')
    AND NOT has_table_privilege('mdgsm_runtime','identity.product_owner_bindings','UPDATE')
    AND NOT has_table_privilege('mdgsm_runtime','identity.bootstrap_operations','SELECT')
    AND NOT has_table_privilege('mdgsm_runtime','identity.bootstrap_operations','UPDATE')
    AND NOT has_table_privilege('mdgsm_runtime','identity.bootstrap_challenges','SELECT')
    AND NOT has_table_privilege('mdgsm_runtime','identity.bootstrap_challenges','UPDATE')
)::text;
'@
    if ($postcondition -ne 'true') {
        throw 'Post-migration IdentityAccess/Organization/Accounting Runtime ACL or O-46 reader proof failed.'
    }

    Write-Host 'PASS: all application schemas, Organization Outbox and restricted module Runtime ACLs are live in database mdgsm.'
}
catch {
    if ($script:createdMigrationSecret -and
        (Test-Path -LiteralPath $MigrationSecretPath -PathType Leaf)) {
        Remove-Item -LiteralPath $MigrationSecretPath -Force -ErrorAction SilentlyContinue
        $directory = Split-Path -Parent $MigrationSecretPath
        if ($script:createdMigrationSecretDirectory -and
            (Test-Path -LiteralPath $directory -PathType Container) -and
            @(Get-ChildItem -LiteralPath $directory -Force -ErrorAction SilentlyContinue).Count -eq 0) {
            Remove-Item -LiteralPath $directory -Force -ErrorAction SilentlyContinue
        }
    }
    Write-Output 'APPLICATION_MIGRATIONS_FAILURE: database activation stopped; secrets and SQL diagnostics were suppressed.'
    throw [System.InvalidOperationException]::new('Application migrations or module Runtime grant activation failed.')
}
finally {
    if ($null -eq $script:savedPgPassword) { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue }
    else { $env:PGPASSWORD = $script:savedPgPassword }
    $script:adminPassword = $null
    $script:migrationPassword = $null
}
 -and
            $env:GITHUB_RUN_ATTEMPT -match '^[0-9]+        $expectedHistory = if ($isDisposableCiDatabase) { '53|62' } else { '52|61' }
        $history = Invoke-Psql 'mdgsm' 'postgres' $script:adminPassword "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;"
        if ($history -ne $expectedHistory) {
            throw "The application migration history '$history' does not match the authorized deployment boundary '$expectedHistory'."
        }
        if (-not $isDisposableCiDatabase -and (($firstOutput -join '|') -notmatch 'skippedDisposableOnly=62')) {
            throw 'The deployment migrator did not explicitly report skipping disposable-only Migration 0062.'
        }
        $coaStatusMatrix = Invoke-Psql 'mdgsm' 'postgres' $script:adminPassword "SELECT count(*)::text || '|' || count(*) FILTER (WHERE account_status='INACTIVE')::text || '|' || count(*) FILTER (WHERE account_status='DRAFT')::text || '|' || count(*) FILTER (WHERE account_status='UNRESOLVED')::text || '|' || count(*) FILTER (WHERE account_status='ACTIVE')::text || '|' || count(*) FILTER (WHERE account_status='BLOCKED')::text || '|' || count(*) FILTER (WHERE account_status='RETIRED')::text || '|' || count(*) FILTER (WHERE posting_eligibility='BLOCKED' AND postable IS NOT TRUE AND direct_posting_allowed IS NOT TRUE)::text FROM accounting.coa_current_account_definitions;"
        if ($coaStatusMatrix -ne '81|0|0|0|81|0|0|81') {
            throw 'The Accounting COA lifecycle status matrix must show 81 ACTIVE accounts while all 81 Posting states remain fail-closed.'
        }

        $secondOutput = @(& $DatabaseMigratorPath '--allow-unmarked-database' 2>&1)
        $secondExit = $LASTEXITCODE
        if ($secondExit -ne 0 -or (($secondOutput -join '|') -notmatch 'newlyApplied=0;')) {
            throw 'The second application migration run was not idempotent.'
        }
        Write-Host 'PASS: application Migration Runner replay verified newlyApplied=0.'

        $migrationIdentity = Invoke-Psql 'mdgsm' 'migration_runner' $script:migrationPassword "SELECT session_user || '|' || current_user || '|' || current_database() || '|' || (current_setting('server_version_num')::integer / 10000)::text;"
        if ($migrationIdentity -ne 'migration_runner|migration_runner|mdgsm|18') {
            throw 'The migration LOGIN did not prove its exact live PostgreSQL identity.'
        }
    }
    finally {
        if ($null -eq $savedConnectionString) { Remove-Item Env:ConnectionStrings__MDGsmDatabase -ErrorAction SilentlyContinue }
        else { $env:ConnectionStrings__MDGsmDatabase = $savedConnectionString }
        if ($null -eq $savedLoginRole) { Remove-Item Env:MDGSM_MIGRATION_LOGIN_ROLE -ErrorAction SilentlyContinue }
        else { $env:MDGSM_MIGRATION_LOGIN_ROLE = $savedLoginRole }
        if ($null -eq $savedOwnerRole) { Remove-Item Env:MDGSM_MIGRATION_OWNER_ROLE -ErrorAction SilentlyContinue }
        else { $env:MDGSM_MIGRATION_OWNER_ROLE = $savedOwnerRole }
        if ($null -eq $savedConfirmation) { Remove-Item Env:MDGSM_UNMARKED_DB_CONFIRMATION -ErrorAction SilentlyContinue }
        else { $env:MDGSM_UNMARKED_DB_CONFIRMATION = $savedConfirmation }
    }

    foreach ($name in @(
        'identityaccess-runtime-role-grants.sql',
        'organization-first-run-runtime-role-grants.sql',
        'accounting-first-run-runtime-role-grants.sql'
    )) {
        $sqlPath = Join-Path $OperationsSqlDirectory $name
        $sql = [System.IO.File]::ReadAllText($sqlPath, [System.Text.Encoding]::UTF8)
        Invoke-Psql 'mdgsm' 'postgres' $script:adminPassword $sql | Out-Null
        Write-Host ('PASS: restricted Runtime privileges applied: ' + $name)
    }

    $postcondition = Invoke-Psql 'mdgsm' 'postgres' $script:adminPassword @'
SELECT (
    (SELECT count(*) FROM pg_catalog.pg_namespace n
      WHERE n.nspname IN ('identity','organization','accounting')
        AND pg_catalog.pg_get_userbyid(n.nspowner)='mdgsm_schema_owner') = 3
    AND to_regclass('organization.audit_outbox_events') IS NOT NULL
    AND to_regclass('organization.audit_outbox_delivery') IS NOT NULL
    AND to_regclass('organization.first_run_receipts') IS NOT NULL
    AND to_regclass('accounting.initial_fiscal_period_receipts') IS NOT NULL
    AND has_schema_privilege('mdgsm_runtime','organization','USAGE')
    AND NOT has_schema_privilege('mdgsm_runtime','organization','CREATE')
    AND has_table_privilege('mdgsm_runtime','organization.audit_outbox_events','SELECT')
    AND has_table_privilege('mdgsm_runtime','organization.audit_outbox_events','INSERT')
    AND NOT has_table_privilege('mdgsm_runtime','organization.audit_outbox_events','UPDATE')
    AND has_schema_privilege('mdgsm_runtime','accounting','USAGE')
    AND NOT has_schema_privilege('mdgsm_runtime','accounting','CREATE')
    AND has_schema_privilege('mdgsm_runtime','identity','USAGE')
    AND NOT has_schema_privilege('mdgsm_runtime','identity','CREATE')
    AND has_table_privilege('mdgsm_runtime','accounting.fiscal_periods','INSERT')
    AND NOT has_table_privilege('mdgsm_runtime','accounting.fiscal_periods','UPDATE')
    AND has_table_privilege('mdgsm_runtime','identity.accounts','SELECT')
    AND NOT has_table_privilege('mdgsm_runtime','identity.accounts','INSERT')
    AND has_function_privilege(
        'mdgsm_runtime',
        'identity.resolve_initial_owner_binding_evidence(uuid, uuid)',
        'EXECUTE')
    AND (
        SELECT pg_catalog.pg_get_userbyid(proowner)='mdgsm_schema_owner'
        FROM pg_catalog.pg_proc
        WHERE oid='identity.resolve_initial_owner_binding_evidence(uuid, uuid)'::regprocedure
    )
    AND NOT has_table_privilege('mdgsm_runtime','identity.product_owner_bindings','SELECT')
    AND NOT has_table_privilege('mdgsm_runtime','identity.product_owner_bindings','UPDATE')
    AND NOT has_table_privilege('mdgsm_runtime','identity.bootstrap_operations','SELECT')
    AND NOT has_table_privilege('mdgsm_runtime','identity.bootstrap_operations','UPDATE')
    AND NOT has_table_privilege('mdgsm_runtime','identity.bootstrap_challenges','SELECT')
    AND NOT has_table_privilege('mdgsm_runtime','identity.bootstrap_challenges','UPDATE')
)::text;
'@
    if ($postcondition -ne 'true') {
        throw 'Post-migration IdentityAccess/Organization/Accounting Runtime ACL or O-46 reader proof failed.'
    }

    Write-Host 'PASS: all application schemas, Organization Outbox and restricted module Runtime ACLs are live in database mdgsm.'
}
catch {
    if ($script:createdMigrationSecret -and
        (Test-Path -LiteralPath $MigrationSecretPath -PathType Leaf)) {
        Remove-Item -LiteralPath $MigrationSecretPath -Force -ErrorAction SilentlyContinue
        $directory = Split-Path -Parent $MigrationSecretPath
        if ($script:createdMigrationSecretDirectory -and
            (Test-Path -LiteralPath $directory -PathType Container) -and
            @(Get-ChildItem -LiteralPath $directory -Force -ErrorAction SilentlyContinue).Count -eq 0) {
            Remove-Item -LiteralPath $directory -Force -ErrorAction SilentlyContinue
        }
    }
    Write-Output 'APPLICATION_MIGRATIONS_FAILURE: database activation stopped; secrets and SQL diagnostics were suppressed.'
    throw [System.InvalidOperationException]::new('Application migrations or module Runtime grant activation failed.')
}
finally {
    if ($null -eq $script:savedPgPassword) { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue }
    else { $env:PGPASSWORD = $script:savedPgPassword }
    $script:adminPassword = $null
    $script:migrationPassword = $null
}
 -and
            $databaseMarker -ceq ('MDGSM_DISPOSABLE_TEST_DB;windows-preview-installer-ci;' +
                [string]$env:GITHUB_RUN_ID + ';' + [string]$env:GITHUB_RUN_ATTEMPT)
        )
        $expectedHistory = if ($isDisposableCiDatabase) { '53|62' } else { '52|61' }
        $history = Invoke-Psql 'mdgsm' 'postgres' $script:adminPassword "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;"
        if ($history -ne $expectedHistory) {
            throw "The application migration history '$history' does not match the authorized deployment boundary '$expectedHistory'."
        }
        if (-not $isDisposableCiDatabase -and (($firstOutput -join '|') -notmatch 'skippedDisposableOnly=62')) {
            throw 'The deployment migrator did not explicitly report skipping disposable-only Migration 0062.'
        }
        $coaStatusMatrix = Invoke-Psql 'mdgsm' 'postgres' $script:adminPassword "SELECT count(*)::text || '|' || count(*) FILTER (WHERE account_status='INACTIVE')::text || '|' || count(*) FILTER (WHERE account_status='DRAFT')::text || '|' || count(*) FILTER (WHERE account_status='UNRESOLVED')::text || '|' || count(*) FILTER (WHERE account_status='ACTIVE')::text || '|' || count(*) FILTER (WHERE account_status='BLOCKED')::text || '|' || count(*) FILTER (WHERE account_status='RETIRED')::text || '|' || count(*) FILTER (WHERE posting_eligibility='BLOCKED' AND postable IS NOT TRUE AND direct_posting_allowed IS NOT TRUE)::text FROM accounting.coa_current_account_definitions;"
        if ($coaStatusMatrix -ne '81|0|0|0|81|0|0|81') {
            throw 'The Accounting COA lifecycle status matrix must show 81 ACTIVE accounts while all 81 Posting states remain fail-closed.'
        }

        $secondOutput = @(& $DatabaseMigratorPath '--allow-unmarked-database' 2>&1)
        $secondExit = $LASTEXITCODE
        if ($secondExit -ne 0 -or (($secondOutput -join '|') -notmatch 'newlyApplied=0;')) {
            throw 'The second application migration run was not idempotent.'
        }
        Write-Host 'PASS: application Migration Runner replay verified newlyApplied=0.'

        $migrationIdentity = Invoke-Psql 'mdgsm' 'migration_runner' $script:migrationPassword "SELECT session_user || '|' || current_user || '|' || current_database() || '|' || (current_setting('server_version_num')::integer / 10000)::text;"
        if ($migrationIdentity -ne 'migration_runner|migration_runner|mdgsm|18') {
            throw 'The migration LOGIN did not prove its exact live PostgreSQL identity.'
        }
    }
    finally {
        if ($null -eq $savedConnectionString) { Remove-Item Env:ConnectionStrings__MDGsmDatabase -ErrorAction SilentlyContinue }
        else { $env:ConnectionStrings__MDGsmDatabase = $savedConnectionString }
        if ($null -eq $savedLoginRole) { Remove-Item Env:MDGSM_MIGRATION_LOGIN_ROLE -ErrorAction SilentlyContinue }
        else { $env:MDGSM_MIGRATION_LOGIN_ROLE = $savedLoginRole }
        if ($null -eq $savedOwnerRole) { Remove-Item Env:MDGSM_MIGRATION_OWNER_ROLE -ErrorAction SilentlyContinue }
        else { $env:MDGSM_MIGRATION_OWNER_ROLE = $savedOwnerRole }
        if ($null -eq $savedConfirmation) { Remove-Item Env:MDGSM_UNMARKED_DB_CONFIRMATION -ErrorAction SilentlyContinue }
        else { $env:MDGSM_UNMARKED_DB_CONFIRMATION = $savedConfirmation }
    }

    foreach ($name in @(
        'identityaccess-runtime-role-grants.sql',
        'organization-first-run-runtime-role-grants.sql',
        'accounting-first-run-runtime-role-grants.sql'
    )) {
        $sqlPath = Join-Path $OperationsSqlDirectory $name
        $sql = [System.IO.File]::ReadAllText($sqlPath, [System.Text.Encoding]::UTF8)
        Invoke-Psql 'mdgsm' 'postgres' $script:adminPassword $sql | Out-Null
        Write-Host ('PASS: restricted Runtime privileges applied: ' + $name)
    }

    $postcondition = Invoke-Psql 'mdgsm' 'postgres' $script:adminPassword @'
SELECT (
    (SELECT count(*) FROM pg_catalog.pg_namespace n
      WHERE n.nspname IN ('identity','organization','accounting')
        AND pg_catalog.pg_get_userbyid(n.nspowner)='mdgsm_schema_owner') = 3
    AND to_regclass('organization.audit_outbox_events') IS NOT NULL
    AND to_regclass('organization.audit_outbox_delivery') IS NOT NULL
    AND to_regclass('organization.first_run_receipts') IS NOT NULL
    AND to_regclass('accounting.initial_fiscal_period_receipts') IS NOT NULL
    AND has_schema_privilege('mdgsm_runtime','organization','USAGE')
    AND NOT has_schema_privilege('mdgsm_runtime','organization','CREATE')
    AND has_table_privilege('mdgsm_runtime','organization.audit_outbox_events','SELECT')
    AND has_table_privilege('mdgsm_runtime','organization.audit_outbox_events','INSERT')
    AND NOT has_table_privilege('mdgsm_runtime','organization.audit_outbox_events','UPDATE')
    AND has_schema_privilege('mdgsm_runtime','accounting','USAGE')
    AND NOT has_schema_privilege('mdgsm_runtime','accounting','CREATE')
    AND has_schema_privilege('mdgsm_runtime','identity','USAGE')
    AND NOT has_schema_privilege('mdgsm_runtime','identity','CREATE')
    AND has_table_privilege('mdgsm_runtime','accounting.fiscal_periods','INSERT')
    AND NOT has_table_privilege('mdgsm_runtime','accounting.fiscal_periods','UPDATE')
    AND has_table_privilege('mdgsm_runtime','identity.accounts','SELECT')
    AND NOT has_table_privilege('mdgsm_runtime','identity.accounts','INSERT')
    AND has_function_privilege(
        'mdgsm_runtime',
        'identity.resolve_initial_owner_binding_evidence(uuid, uuid)',
        'EXECUTE')
    AND (
        SELECT pg_catalog.pg_get_userbyid(proowner)='mdgsm_schema_owner'
        FROM pg_catalog.pg_proc
        WHERE oid='identity.resolve_initial_owner_binding_evidence(uuid, uuid)'::regprocedure
    )
    AND NOT has_table_privilege('mdgsm_runtime','identity.product_owner_bindings','SELECT')
    AND NOT has_table_privilege('mdgsm_runtime','identity.product_owner_bindings','UPDATE')
    AND NOT has_table_privilege('mdgsm_runtime','identity.bootstrap_operations','SELECT')
    AND NOT has_table_privilege('mdgsm_runtime','identity.bootstrap_operations','UPDATE')
    AND NOT has_table_privilege('mdgsm_runtime','identity.bootstrap_challenges','SELECT')
    AND NOT has_table_privilege('mdgsm_runtime','identity.bootstrap_challenges','UPDATE')
)::text;
'@
    if ($postcondition -ne 'true') {
        throw 'Post-migration IdentityAccess/Organization/Accounting Runtime ACL or O-46 reader proof failed.'
    }

    Write-Host 'PASS: all application schemas, Organization Outbox and restricted module Runtime ACLs are live in database mdgsm.'
}
catch {
    if ($script:createdMigrationSecret -and
        (Test-Path -LiteralPath $MigrationSecretPath -PathType Leaf)) {
        Remove-Item -LiteralPath $MigrationSecretPath -Force -ErrorAction SilentlyContinue
        $directory = Split-Path -Parent $MigrationSecretPath
        if ($script:createdMigrationSecretDirectory -and
            (Test-Path -LiteralPath $directory -PathType Container) -and
            @(Get-ChildItem -LiteralPath $directory -Force -ErrorAction SilentlyContinue).Count -eq 0) {
            Remove-Item -LiteralPath $directory -Force -ErrorAction SilentlyContinue
        }
    }
    Write-Output 'APPLICATION_MIGRATIONS_FAILURE: database activation stopped; secrets and SQL diagnostics were suppressed.'
    throw [System.InvalidOperationException]::new('Application migrations or module Runtime grant activation failed.')
}
finally {
    if ($null -eq $script:savedPgPassword) { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue }
    else { $env:PGPASSWORD = $script:savedPgPassword }
    $script:adminPassword = $null
    $script:migrationPassword = $null
}
