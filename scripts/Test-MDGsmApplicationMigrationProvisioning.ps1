[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string] $Phase
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Security -ErrorAction Stop

$pgRoot = Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18'
$psql = Join-Path $pgRoot 'bin\psql.exe'
$stateDirectory = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL'
$statePath = Join-Path $stateDirectory 'cluster-state.json'
$adminSecretPath = Join-Path $stateDirectory 'cluster-admin.dpapi'
$migrationSecretPath = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Migration\migration-login.dpapi'
$runtimeSecretPath = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'

foreach ($required in @($psql,$statePath,$adminSecretPath,$migrationSecretPath,$runtimeSecretPath)) {
    if (-not (Test-Path -LiteralPath $required -PathType Leaf)) {
        throw 'Migration proof is missing a required protected database file.'
    }
}

function Unprotect-MigrationProofSecret([string] $Path) {
    $cipher = [System.IO.File]::ReadAllBytes($Path)
    $plain = $null
    try {
        $plain = [System.Security.Cryptography.ProtectedData]::Unprotect(
            $cipher, $null, [System.Security.Cryptography.DataProtectionScope]::LocalMachine)
        return [System.Text.Encoding]::UTF8.GetString($plain)
    }
    finally {
        [System.Array]::Clear($cipher,0,$cipher.Length)
        if ($null -ne $plain) { [System.Array]::Clear($plain,0,$plain.Length) }
    }
}

$state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
$adminBundle = Unprotect-MigrationProofSecret $adminSecretPath | ConvertFrom-Json
$migrationPassword = Unprotect-MigrationProofSecret $migrationSecretPath
$runtimeConnection = Unprotect-MigrationProofSecret $runtimeSecretPath
$runtimePattern = '^Host=127\.0\.0\.1;Port=(?<port>\d{4,5});Database=mdgsm;Username=mdgsm_api_runtime;Password=(?<password>[A-Za-z0-9_-]{40,80});Timeout=15;Command Timeout=30;Pooling=true$'
if ($runtimeConnection -notmatch $runtimePattern -or [int]$Matches['port'] -ne [int]$state.Port) {
    throw 'The protected API credential does not match the live installation database target.'
}
$runtimePassword = $Matches['password']
$adminPassword = [string]$adminBundle.SuperuserPassword
if ($migrationPassword -notmatch '^[A-Za-z0-9_-]{40,80}$' -or
    [string]::IsNullOrWhiteSpace($adminPassword)) {
    throw 'A protected database operation credential is invalid.'
}

$migrationAcl = Get-Acl -LiteralPath $migrationSecretPath
$migrationAclIdentities = @($migrationAcl.Access | ForEach-Object { $_.IdentityReference.Value })
if (($migrationAclIdentities -contains 'NT SERVICE\MDGsmApi') -or
    ($migrationAclIdentities -match 'BUILTIN\\Users|Everyone|Authenticated Users').Count -gt 0) {
    throw 'The migration credential file is accessible to the API service or a broad Windows principal.'
}

$oldPassword = $env:PGPASSWORD
try {
    $identityStateSql = @'
SELECT CASE
    WHEN (SELECT count(*) FROM pg_catalog.pg_roles WHERE rolname IN ('migration_runner','mdgsm_schema_owner')) <> 2 THEN 'invalid'
    WHEN NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='migration_runner' AND rolcanlogin AND NOT rolsuper AND NOT rolcreatedb AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls AND NOT rolinherit) THEN 'invalid'
    WHEN NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_schema_owner' AND NOT rolcanlogin AND NOT rolsuper AND NOT rolcreatedb AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls AND NOT rolinherit) THEN 'invalid'
    WHEN (SELECT count(*) FROM pg_catalog.pg_auth_members m JOIN pg_catalog.pg_roles u ON u.oid=m.member WHERE u.rolname='migration_runner') <> 1 THEN 'invalid'
    WHEN NOT EXISTS (SELECT 1 FROM pg_catalog.pg_auth_members m JOIN pg_catalog.pg_roles u ON u.oid=m.member JOIN pg_catalog.pg_roles g ON g.oid=m.roleid WHERE u.rolname='migration_runner' AND g.rolname='mdgsm_schema_owner' AND NOT m.admin_option AND NOT m.inherit_option AND m.set_option) THEN 'invalid'
    WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_auth_members m JOIN pg_catalog.pg_roles u ON u.oid=m.member WHERE u.rolname='mdgsm_schema_owner') THEN 'invalid'
    WHEN (SELECT count(*) FROM pg_catalog.pg_auth_members m JOIN pg_catalog.pg_roles g ON g.oid=m.roleid WHERE g.rolname='mdgsm_schema_owner') <> 1 THEN 'invalid'
    WHEN NOT pg_catalog.has_database_privilege('migration_runner','mdgsm','CONNECT') OR pg_catalog.has_database_privilege('migration_runner','mdgsm','CREATE') THEN 'invalid'
    WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_namespace n WHERE pg_catalog.has_schema_privilege('migration_runner',n.oid,'CREATE')) THEN 'invalid'
    WHEN NOT pg_catalog.has_database_privilege('mdgsm_schema_owner','mdgsm','CREATE') OR NOT pg_catalog.has_schema_privilege('mdgsm_schema_owner','public','CREATE') THEN 'invalid'
    WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_namespace n WHERE n.nspname='identity_bootstrap' AND pg_catalog.has_schema_privilege('migration_runner',n.oid,'USAGE')) THEN 'invalid'
    WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles r WHERE r.rolname='mdgsm_api_runtime' AND EXISTS (SELECT 1 FROM pg_catalog.pg_auth_members m JOIN pg_catalog.pg_roles g ON g.oid=m.roleid WHERE m.member=r.oid AND g.rolname IN ('migration_runner','mdgsm_schema_owner'))) THEN 'invalid'
    ELSE 'exact'
END;
'@
    $env:PGPASSWORD = $adminPassword
    $roleState = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c $identityStateSql
    if ($LASTEXITCODE -ne 0 -or "$roleState".Trim() -cne 'exact') {
        throw 'The migration identity/effective privilege proof failed.'
    }

    $historySummarySql = @'
SELECT
    (SELECT count(*) FROM public.mdgsm_migration_history)::text || '|' ||
    (SELECT max(migration_version) FROM public.mdgsm_migration_history)::text || '|' ||
    (SELECT count(*) FROM public.mdgsm_migration_history WHERE migration_version IN (18,19,20,29))::text || '|' ||
    pg_catalog.pg_get_userbyid(c.relowner)
FROM pg_catalog.pg_class c
JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname='public' AND c.relname='mdgsm_migration_history' AND c.relkind='r';
'@
    $historySummary = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c $historySummarySql
    if ($LASTEXITCODE -ne 0) { throw 'The application migration-history ledger could not be queried.' }
    $historyParts = (@($historySummary) -join '').Trim().Split('|')
    if ($historyParts.Count -ne 4 -or
        [int]$historyParts[0] -lt 19 -or
        [int]$historyParts[1] -lt 29 -or
        [int]$historyParts[2] -ne 4 -or
        $historyParts[3] -cne 'mdgsm_schema_owner') {
        throw 'The application migration history is incomplete or has incorrect ownership.'
    }

    $repositoryRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
    $hasMigration0030 = Test-Path -LiteralPath (Join-Path $repositoryRoot 'database\migrations\0030_organization_audit_outbox.sql') -PathType Leaf
    $outboxExists = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT (to_regclass('organization.audit_outbox_events') IS NOT NULL AND to_regclass('organization.audit_outbox_delivery') IS NOT NULL)::text;"
    if ($LASTEXITCODE -ne 0) { throw 'Organization source-Outbox presence could not be checked.' }
    if ($hasMigration0030 -and "$outboxExists".Trim() -ne 'true') {
        throw 'Migration 0030 is part of the installer source but its two Outbox tables are absent from the installed database.'
    }
    if ("$outboxExists".Trim() -eq 'true') {
        $outboxHistory = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT count(*) FROM public.mdgsm_migration_history WHERE migration_version=30;"
        if ($LASTEXITCODE -ne 0 -or "$outboxHistory".Trim() -ne '1') {
            throw 'The Organization Outbox tables exist without the canonical Migration 0030 history record.'
        }
    }

    $env:PGPASSWORD = $migrationPassword
    $migrationIdentity = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U migration_runner -d mdgsm -t -A -c "SELECT session_user || '|' || current_user || '|' || current_database() || '|' || host(inet_server_addr());"
    if ($LASTEXITCODE -ne 0 -or (@($migrationIdentity) -join '').Trim() -cne 'migration_runner|migration_runner|mdgsm|127.0.0.1') {
        throw 'The protected migration LOGIN cannot authenticate to the exact local PostgreSQL database.'
    }
    # Prove the SET-only membership through PostgreSQL itself. Quiet mode suppresses
    # SET/ROLLBACK command tags so the only success output is current_user. ON_ERROR_STOP
    # makes an actual SET ROLE privilege error fail the probe instead of allowing psql
    # to continue with later statements and obscure the root cause.
    $setRoleProbe = & $psql -X -q -w -v ON_ERROR_STOP=1 -h 127.0.0.1 -p ([string]$state.Port) -U migration_runner -d mdgsm -t -A -c 'BEGIN; SET LOCAL ROLE mdgsm_schema_owner; SELECT current_user; ROLLBACK;' 2>&1
    $setRoleExitCode = $LASTEXITCODE
    $setRoleOutput = (@($setRoleProbe | ForEach-Object { [string]$_ }) -join [Environment]::NewLine).Trim()
    if ($setRoleExitCode -ne 0 -or $setRoleOutput -cne 'mdgsm_schema_owner') {
        Write-Host ('MIGRATION_SET_ROLE_PROBE_FAILED: exit=' + $setRoleExitCode)
        foreach ($diagnosticLine in ($setRoleOutput -split '\\r?\\n')) {
            if (-not [string]::IsNullOrWhiteSpace($diagnosticLine)) {
                Write-Host ('MIGRATION_SET_ROLE_DIAGNOSTIC: ' + $diagnosticLine)
            }
        }
        throw 'The migration LOGIN cannot SET ROLE to the approved schema owner; see the safe PostgreSQL probe diagnostic above.'
    }
    Write-Host 'PASS: migration_runner performed SET LOCAL ROLE mdgsm_schema_owner in a disposable transaction.'

    if ("$outboxExists".Trim() -eq 'true') {
        $outboxRuntimeSql = @'
SELECT CASE WHEN bool_and(
    pg_catalog.has_table_privilege('mdgsm_api_runtime', t.table_name, 'SELECT')
    AND pg_catalog.has_table_privilege('mdgsm_api_runtime', t.table_name, 'INSERT')
    AND NOT pg_catalog.has_table_privilege('mdgsm_api_runtime', t.table_name, 'UPDATE')
    AND NOT pg_catalog.has_table_privilege('mdgsm_api_runtime', t.table_name, 'DELETE')
    AND NOT pg_catalog.has_table_privilege('mdgsm_api_runtime', t.table_name, 'TRUNCATE')
    AND NOT pg_catalog.has_table_privilege('mdgsm_api_runtime', t.table_name, 'REFERENCES')
    AND NOT pg_catalog.has_table_privilege('mdgsm_api_runtime', t.table_name, 'TRIGGER')
) THEN 'exact' ELSE 'invalid' END
FROM (VALUES
    ('organization.organizations'::text),
    ('organization.organization_units'),
    ('organization.branches'),
    ('organization.warehouses'),
    ('organization.account_branch_assignments'),
    ('organization.account_warehouse_assignments'),
    ('organization.relationship_history'),
    ('organization.relationship_history_changes'),
    ('organization.first_run_receipts'),
    ('organization.audit_outbox_events'),
    ('organization.audit_outbox_delivery')
) AS t(table_name);
'@
        $env:PGPASSWORD = $adminPassword
        $runtimeOutboxState = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c $outboxRuntimeSql
        if ($LASTEXITCODE -ne 0 -or "$runtimeOutboxState".Trim() -cne 'exact') {
            throw 'The API runtime Outbox privilege boundary is not exactly SELECT/INSERT on the Organization first-run tables.'
        }
    }

    # Exercise the fixed Owner readers using the exact LOGIN and protected credential
    # consumed by the running API service. This proves effective inherited grants and
    # the SECURITY DEFINER function body, not merely mdgsm_runtime's ACL in isolation.
    $apiRuntimeReaderSql = @'
SELECT
    session_user || '|' || current_user || '|' ||
    pg_catalog.has_schema_privilege(current_user,'identity','USAGE')::text || '|' ||
    pg_catalog.has_function_privilege(current_user,'identity.is_product_owner_account(uuid)','EXECUTE')::text || '|' ||
    pg_catalog.has_function_privilege(current_user,'identity.has_live_product_owner_permission(uuid,uuid,bigint,text)','EXECUTE')::text || '|' ||
    identity.is_product_owner_account('00000000-0000-7000-8000-000000000001'::uuid)::text || '|' ||
    identity.has_live_product_owner_permission(
        '00000000-0000-7000-8000-000000000001'::uuid,
        '00000000-0000-7000-8000-000000000002'::uuid,
        1,
        'reports.read')::text;
'@
    $env:PGPASSWORD = $runtimePassword
    $apiRuntimeReaderProbe = & $psql -X -q -w -v ON_ERROR_STOP=1 -h 127.0.0.1 -p ([string]$state.Port) -U mdgsm_api_runtime -d mdgsm -t -A -c $apiRuntimeReaderSql 2>&1
    $apiRuntimeReaderExitCode = $LASTEXITCODE
    $apiRuntimeReaderOutput = (@($apiRuntimeReaderProbe | ForEach-Object { [string]$_ }) -join '').Trim()
    if ($apiRuntimeReaderExitCode -ne 0 -or
        $apiRuntimeReaderOutput -cne 'mdgsm_api_runtime|mdgsm_api_runtime|true|true|true|false|false') {
        Write-Host ('API_OWNER_READER_PROBE_FAILED: exit=' + $apiRuntimeReaderExitCode)
        throw 'The exact API LOGIN cannot execute the bounded IdentityAccess Owner readers or their SECURITY DEFINER body.'
    }
    Write-Host 'PASS: actual mdgsm_api_runtime LOGIN executes both fixed Owner readers with inherited Runtime ACLs and no direct Owner-table grants.'

    Write-Host ("PASS: real PostgreSQL migration ledger, migration_runner SET-only identity, owner ACLs, DPAPI credential custody and API grants verified after '{0}'." -f $Phase)
}
finally {
    if ($null -eq $oldPassword) { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue }
    else { $env:PGPASSWORD = $oldPassword }
    $migrationPassword = $null
    $runtimePassword = $null
    $adminPassword = $null
    $runtimeConnection = $null
}
