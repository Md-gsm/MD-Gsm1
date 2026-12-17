function Get-MDGsmMigrationIdentityState([string] $AdminPassword) {
    $query = @'
SELECT CASE
    WHEN (SELECT count(*) FROM pg_catalog.pg_roles
          WHERE rolname IN ('migration_runner','mdgsm_schema_owner')) <> 2 THEN 'invalid'
    WHEN NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles
        WHERE rolname='migration_runner'
          AND rolcanlogin AND NOT rolsuper AND NOT rolcreatedb
          AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls
          AND NOT rolinherit
    ) THEN 'invalid'
    WHEN NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles
        WHERE rolname='mdgsm_schema_owner'
          AND NOT rolcanlogin AND NOT rolsuper AND NOT rolcreatedb
          AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls
          AND NOT rolinherit
    ) THEN 'invalid'
    WHEN (SELECT count(*) FROM pg_catalog.pg_auth_members m
          JOIN pg_catalog.pg_roles member ON member.oid=m.member
          WHERE member.rolname='migration_runner') <> 1 THEN 'invalid'
    WHEN NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles member ON member.oid=m.member
        JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
        WHERE member.rolname='migration_runner'
          AND granted.rolname='mdgsm_schema_owner'
          AND NOT m.admin_option AND NOT m.inherit_option AND m.set_option
    ) THEN 'invalid'
    WHEN EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles member ON member.oid=m.member
        WHERE member.rolname='mdgsm_schema_owner'
    ) THEN 'invalid'
    WHEN (SELECT count(*) FROM pg_catalog.pg_auth_members m
          JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
          WHERE granted.rolname='mdgsm_schema_owner') <> 1 THEN 'invalid'
    WHEN NOT pg_catalog.has_database_privilege('migration_runner','mdgsm','CONNECT') THEN 'invalid'
    WHEN pg_catalog.has_database_privilege('migration_runner','mdgsm','CREATE') THEN 'invalid'
    WHEN EXISTS (
        SELECT 1 FROM pg_catalog.pg_namespace n
        WHERE pg_catalog.has_schema_privilege('migration_runner', n.oid, 'CREATE')
    ) THEN 'invalid'
    WHEN NOT pg_catalog.has_database_privilege('mdgsm_schema_owner','mdgsm','CREATE') THEN 'invalid'
    WHEN NOT pg_catalog.has_schema_privilege('mdgsm_schema_owner','public','USAGE') THEN 'invalid'
    WHEN NOT pg_catalog.has_schema_privilege('mdgsm_schema_owner','public','CREATE') THEN 'invalid'
    WHEN EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r
        WHERE r.rolname='mdgsm_api_runtime'
          AND EXISTS (
              SELECT 1 FROM pg_catalog.pg_auth_members m
              JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
              WHERE m.member=r.oid
                AND granted.rolname IN ('migration_runner','mdgsm_schema_owner')
          )
    ) THEN 'invalid'
    WHEN EXISTS (
        SELECT 1 FROM pg_catalog.pg_namespace n
        WHERE n.nspname='identity_bootstrap'
          AND pg_catalog.has_schema_privilege('migration_runner', n.oid, 'USAGE')
    ) THEN 'invalid'
    ELSE 'exact'
END;
'@
    return Invoke-Psql 'mdgsm' 'postgres' $AdminPassword $query
}

function Ensure-MDGsmMigrationIdentity(
    [string] $AdminPassword,
    [string] $MigrationSecretPath
) {
    $loginExists = Get-RoleExists 'migration_runner' $AdminPassword
    $ownerExists = Get-RoleExists 'mdgsm_schema_owner' $AdminPassword
    $secretExists = Test-Path -LiteralPath $MigrationSecretPath -PathType Leaf

    if ($loginExists -ne $ownerExists) {
        throw 'Migration identity is partially provisioned; Repair will not create, drop, or repair only one role.'
    }

    if ($secretExists) {
        $password = Unprotect-Text $MigrationSecretPath
    }
    else {
        if ($loginExists) {
            throw 'The migration LOGIN exists but its protected credential is missing; Setup will not rotate or reset it.'
        }
        $password = New-RandomPassword
        Protect-Text $password $MigrationSecretPath $false
    }

    if ([string]::IsNullOrWhiteSpace($password) -or $password -notmatch '^[A-Za-z0-9_-]{40,80}$') {
        throw 'The protected migration LOGIN credential is invalid.'
    }

    if (-not $loginExists) {
        $createRolesSql = @"
BEGIN;
CREATE ROLE mdgsm_schema_owner
    NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;
CREATE ROLE migration_runner
    LOGIN PASSWORD $(ConvertTo-SqlLiteral $password)
    NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;
GRANT mdgsm_schema_owner TO migration_runner
    WITH ADMIN FALSE, INHERIT FALSE, SET TRUE;
GRANT CONNECT ON DATABASE mdgsm TO migration_runner;
GRANT CREATE ON DATABASE mdgsm TO mdgsm_schema_owner;
GRANT USAGE, CREATE ON SCHEMA public TO mdgsm_schema_owner;
COMMIT;
"@
        Invoke-Psql 'mdgsm' 'postgres' $AdminPassword $createRolesSql | Out-Null
    }

    $identityState = Get-MDGsmMigrationIdentityState $AdminPassword
    if ($identityState -cne 'exact') {
        throw 'The migration_runner → mdgsm_schema_owner identity, membership, or effective-privilege boundary is not exact; Setup will not widen or repair it.'
    }

    return $password
}

function Invoke-MDGsmMigratorProcess(
    [string] $Password,
    [string] $DatabaseName,
    [int] $DatabasePort,
    [string] $MigratorPath,
    [string] $Label
) {
    if (-not (Test-Path -LiteralPath $MigratorPath -PathType Leaf)) {
        throw 'The self-contained application migration runner is missing from the Setup payload.'
    }
    if ([string]::IsNullOrWhiteSpace($Password)) {
        throw 'The protected migration LOGIN credential is unavailable.'
    }

    $connectionString = 'Host=127.0.0.1;Port=' + [string]$DatabasePort +
        ';Database=' + $DatabaseName + ';Username=migration_runner;Password=' + $Password +
        ';Timeout=15;Command Timeout=120;Pooling=false'
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = [System.IO.Path]::GetFullPath($MigratorPath)
    $startInfo.Arguments = '--allow-unmarked-database'
    $startInfo.WorkingDirectory = [System.IO.Path]::GetDirectoryName([System.IO.Path]::GetFullPath($MigratorPath))
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.EnvironmentVariables['ConnectionStrings__MDGsmDatabase'] = $connectionString
    $startInfo.EnvironmentVariables['MDGSM_MIGRATION_LOGIN_ROLE'] = 'migration_runner'
    $startInfo.EnvironmentVariables['MDGSM_MIGRATION_OWNER_ROLE'] = 'mdgsm_schema_owner'
    $startInfo.EnvironmentVariables['MDGSM_UNMARKED_DB_CONFIRMATION'] = 'APPLY-TO-NON-DISPOSABLE-DATABASE'

    $process = New-Object System.Diagnostics.Process
    try {
        $process.StartInfo = $startInfo
        if (-not $process.Start()) {
            throw 'The self-contained application migration runner could not be started.'
        }
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(600000)) {
            try { $process.Kill() } catch { }
            throw 'The application migration runner exceeded its ten-minute execution limit.'
        }
        $stdout = $stdoutTask.GetAwaiter().GetResult()
        $stderr = $stderrTask.GetAwaiter().GetResult()
        if ($process.ExitCode -ne 0) {
            $stderrLines = @($stderr -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }).Count
            throw ('Application migration runner failed during ' + $Label +
                '; exitCode=' + [string]$process.ExitCode +
                '; stderrLines=' + [string]$stderrLines + '.')
        }

        $summary = [regex]::Match(
            $stdout,
            '(?m)^PASS: migration run completed; database=mdgsm; sessionLogin=migration_runner; effectiveOwner=mdgsm_schema_owner; newlyApplied=(?<new>[0-9]+); previouslyApplied=(?<previous>[0-9]+); versions=.*$')
        if (-not $summary.Success) {
            throw ('Application migration runner did not return its exact safe success summary during ' + $Label + '.')
        }
        Write-Host ('PASS: application migrations (' + $Label + '); sessionLogin=migration_runner; effectiveOwner=mdgsm_schema_owner; newlyApplied=' +
            $summary.Groups['new'].Value + '; previouslyApplied=' + $summary.Groups['previous'].Value + '.')
        return [int]$summary.Groups['new'].Value
    }
    finally {
        $startInfo.EnvironmentVariables.Remove('ConnectionStrings__MDGsmDatabase')
        $startInfo.EnvironmentVariables.Remove('MDGSM_MIGRATION_LOGIN_ROLE')
        $startInfo.EnvironmentVariables.Remove('MDGSM_MIGRATION_OWNER_ROLE')
        $startInfo.EnvironmentVariables.Remove('MDGSM_UNMARKED_DB_CONFIRMATION')
        $process.Dispose()
        $connectionString = $null
    }
}

function Invoke-MDGsmApprovedRuntimeGrants(
    [string] $AdminPassword,
    [string] $ProvisioningSqlDirectory
) {
    $identityGrants = Get-ProvisioningSql 'identityaccess-runtime-role-grants.sql'
    Invoke-Psql 'mdgsm' 'postgres' $AdminPassword $identityGrants | Out-Null
    Write-Host 'PASS: IdentityAccess runtime grants applied from the fixed bundled operations script.'

    $organizationOutboxExists = Invoke-Psql 'mdgsm' 'postgres' $AdminPassword @'
SELECT (
    pg_catalog.to_regclass('organization.audit_outbox_events') IS NOT NULL
    AND pg_catalog.to_regclass('organization.audit_outbox_delivery') IS NOT NULL
)::text;
'@
    if ($organizationOutboxExists -eq 'true') {
        $organizationGrants = Get-ProvisioningSql 'organization-first-run-runtime-role-grants.sql'
        Invoke-Psql 'mdgsm' 'postgres' $AdminPassword $organizationGrants | Out-Null
        Write-Host 'PASS: Organization first-run and source-Outbox runtime grants applied.'
    }
    else {
        Write-Host 'Organization source-Outbox runtime grants will be applied when its registered migration is installed.'
    }
}

function Invoke-MDGsmApplicationMigrations {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string] $AdminPassword,
        [Parameter(Mandatory = $true)][string] $DatabaseName,
        [Parameter(Mandatory = $true)][int] $DatabasePort,
        [Parameter(Mandatory = $true)][string] $MigrationSecretPath,
        [Parameter(Mandatory = $true)][string] $MigratorPath,
        [Parameter(Mandatory = $true)][string] $ProvisioningSqlDirectory
    )

    $migrationPassword = $null
    try {
        $migrationPassword = Ensure-MDGsmMigrationIdentity $AdminPassword $MigrationSecretPath
        $firstApplied = Invoke-MDGsmMigratorProcess $migrationPassword $DatabaseName $DatabasePort $MigratorPath 'initial application-schema migration'
        $repeatApplied = Invoke-MDGsmMigratorProcess $migrationPassword $DatabaseName $DatabasePort $MigratorPath 'idempotent migration replay'
        if ($repeatApplied -ne 0) {
            throw 'The repeated application migration run was not idempotent; database readiness is withheld.'
        }

        $historyState = Invoke-Psql $DatabaseName 'postgres' $AdminPassword @'
SELECT CASE
    WHEN to_regclass('public.mdgsm_migration_history') IS NULL THEN 'missing'
    WHEN (SELECT count(*) FROM public.mdgsm_migration_history) < 19 THEN 'incomplete'
    WHEN NOT EXISTS (SELECT 1 FROM public.mdgsm_migration_history WHERE migration_version=18)
      OR NOT EXISTS (SELECT 1 FROM public.mdgsm_migration_history WHERE migration_version=19)
      OR NOT EXISTS (SELECT 1 FROM public.mdgsm_migration_history WHERE migration_version=20)
      OR NOT EXISTS (SELECT 1 FROM public.mdgsm_migration_history WHERE migration_version=29)
    THEN 'incomplete'
    WHEN to_regclass('organization.audit_outbox_events') IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM public.mdgsm_migration_history WHERE migration_version=30)
    THEN 'incomplete'
    WHEN pg_catalog.pg_get_userbyid(c.relowner) <> 'mdgsm_schema_owner' THEN 'owner-mismatch'
    ELSE 'verified'
END
FROM pg_catalog.pg_class c
JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname='public' AND c.relname='mdgsm_migration_history' AND c.relkind='r';
'@
        if ($historyState -cne 'verified') {
            throw ('Application migration history verification failed: ' + $historyState + '.')
        }

        $identityState = Get-MDGsmMigrationIdentityState $AdminPassword
        if ($identityState -cne 'exact') {
            throw 'The migration LOGIN privilege boundary changed after migration execution.'
        }

        Invoke-MDGsmApprovedRuntimeGrants $AdminPassword $ProvisioningSqlDirectory
        Write-Host ('PASS: central PostgreSQL application schema ready; newlyApplied=' + $firstApplied + '; repeatApplied=' + $repeatApplied + '.')
    }
    catch {
        # The migration password is never included in the raised error or Setup logs.
        $safeMessage = [string]$_.Exception.Message
        if (-not [string]::IsNullOrWhiteSpace($migrationPassword)) {
            $safeMessage = $safeMessage.Replace($migrationPassword, '[REDACTED]')
        }
        $safeMessage = $safeMessage -replace '(?i)(password|pwd)\s*=\s*[^;,\s]+', '$1=[REDACTED]'
        throw [System.InvalidOperationException]::new("Application database migration/verification failed: $safeMessage")
    }
    finally {
        $migrationPassword = $null
    }
}
