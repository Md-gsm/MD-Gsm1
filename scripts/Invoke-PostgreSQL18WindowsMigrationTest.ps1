[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'

# EDB PostgreSQL 18.6-5 Windows x64 installer. EDB confirmed this SHA-256:
# https://github.com/EnterpriseDB/edb-installers/issues/746
$installerUrl = 'https://get.enterprisedb.com/postgresql/postgresql-18.6-5-windows-x64.exe'
$expectedSha256 = '227e2bc08091b4c2b8338c7d61b11d057f895711480b006f90bfcfcd2410a58a'
$port = 55432
$serviceName = 'mdgsm-postgresql-x64-18-ci'
$installRoot = 'C:\MDGsm-CI\PostgreSQL\18'
$dataDirectory = Join-Path $installRoot 'data'
$downloadDirectory = Join-Path $env:RUNNER_TEMP 'mdgsm-postgresql18-installer'
$installerPath = Join-Path $downloadDirectory 'postgresql-18.6-5-windows-x64.exe'
$runId = if ($env:GITHUB_RUN_ID -match '^[0-9]+$') { $env:GITHUB_RUN_ID } else { '1' }
$runAttempt = if ($env:GITHUB_RUN_ATTEMPT -match '^[0-9]+$') { $env:GITHUB_RUN_ATTEMPT } else { '1' }
$databaseName = "mdgsm_ci_disposable_{0}_{1}" -f $runId, $runAttempt
$identityDatabaseName = "mdgsm_identityaccess_disposable_{0}_{1}" -f $runId, $runAttempt
$restoreDatabaseName = "mdgsm_restore_disposable_{0}_{1}" -f $runId, $runAttempt
if ($databaseName -notmatch '^mdgsm_ci_disposable_[0-9]+_[0-9]+$') { throw 'Disposable database name guard failed.' }
if ($identityDatabaseName -notmatch '^mdgsm_identityaccess_disposable_[0-9]+_[0-9]+$') { throw 'IdentityAccess database name guard failed.' }
if ($restoreDatabaseName -notmatch '^mdgsm_restore_disposable_[0-9]+_[0-9]+$') { throw 'Restore database name guard failed.' }

# Independent credentials for this isolated hosted-runner instance.
# The EDB installer receives them through a temporary ACL-restricted option file,
# not command-line arguments. The file is deleted immediately after installation.
$databasePassword = 'MdGsmDb' + [Guid]::NewGuid().ToString('N')
$migrationPassword = [Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(32)).ToLowerInvariant()
$servicePassword = 'MdGsmSvc' + [Guid]::NewGuid().ToString('N')
$optionFilePath = Join-Path $downloadDirectory 'postgresql-installer-options.txt'
$previousPgPassword = $env:PGPASSWORD
$previousConnectionString = $env:ConnectionStrings__MDGsmDatabase
$previousIdentityAccessTestConnectionString = $env:IdentityAccessTestConnectionString
$previousMigrationLoginRole = $env:MDGSM_MIGRATION_LOGIN_ROLE
$previousMigrationOwnerRole = $env:MDGSM_MIGRATION_OWNER_ROLE
$previousProgressPreference = $ProgressPreference
$installerProcess = $null
$databaseCreated = $false
$identityDatabaseCreated = $false
$restoreDatabaseCreated = $false
$restoreBackupPath = Join-Path $env:RUNNER_TEMP 'mdgsm-organization-0018-windows.backup'
$psqlPath = Join-Path $installRoot 'bin\psql.exe'
$pgIsReadyPath = Join-Path $installRoot 'bin\pg_isready.exe'
$pgDumpPath = Join-Path $installRoot 'bin\pg_dump.exe'
$pgRestorePath = Join-Path $installRoot 'bin\pg_restore.exe'
$createdbPath = Join-Path $installRoot 'bin\createdb.exe'
$dropdbPath = Join-Path $installRoot 'bin\dropdb.exe'

try {
    New-Item -ItemType Directory -Path $downloadDirectory -Force | Out-Null
    Write-Host 'Downloading the pinned PostgreSQL 18.6-5 Windows installer (four-minute network timeout)...'
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest -Uri $installerUrl -OutFile $installerPath -UseBasicParsing -TimeoutSec 240
    if (-not (Test-Path -LiteralPath $installerPath) -or (Get-Item -LiteralPath $installerPath).Length -lt 100MB) {
        throw 'PostgreSQL installer download is missing or unexpectedly small.'
    }
    $actualSha256 = (Get-FileHash -LiteralPath $installerPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actualSha256 -ne $expectedSha256) {
        throw "PostgreSQL installer SHA-256 mismatch. Expected $expectedSha256; received $actualSha256."
    }

    if (Test-Path -LiteralPath $installRoot) {
        throw "PostgreSQL installation directory already exists on this runner: $installRoot"
    }

    # Create an empty response file, lock down its ACL, and only then write per-run values.
    $file = [System.IO.File]::Create($optionFilePath)
    $file.Dispose()
    $currentUserSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
    $fileAcl = New-Object System.Security.AccessControl.FileSecurity
    $fileAcl.SetOwner($currentUserSid)
    $fileAcl.SetAccessRuleProtection($true, $false)
    $ownerRule = New-Object System.Security.AccessControl.FileSystemAccessRule(
        $currentUserSid,
        [System.Security.AccessControl.FileSystemRights]::FullControl,
        [System.Security.AccessControl.AccessControlType]::Allow
    )
    $fileAcl.AddAccessRule($ownerRule)
    Set-Acl -LiteralPath $optionFilePath -AclObject $fileAcl

    $installerOptions = @(
        'mode=unattended',
        'unattendedmodeui=none',
        'superaccount=postgres',
        "superpassword=$databasePassword",
        'serviceaccount=postgres',
        "servicepassword=$servicePassword",
        "serverport=$port",
        "prefix=$installRoot",
        "datadir=$dataDirectory",
        "servicename=$serviceName",
        'enable-components=server,commandlinetools',
        'enable_acledit=1'
    )
    [System.IO.File]::WriteAllLines($optionFilePath, $installerOptions, [System.Text.Encoding]::ASCII)

    Write-Host 'Installing the verified PostgreSQL 18 server and command-line tools using a protected option file...'
    $installerProcess = Start-Process -FilePath $installerPath -ArgumentList @('--mode', 'unattended', '--unattendedmodeui', 'none', '--optionfile', $optionFilePath) -PassThru -NoNewWindow
    # Do not allow a child installer to occupy the whole workflow job indefinitely.
    # The job timeout is 25 minutes; the installer itself gets at most 15 minutes.
    if (-not $installerProcess.WaitForExit(900000)) {
        try { $installerProcess.Kill($true) } catch { }
        throw 'PostgreSQL Windows installer exceeded its 15-minute process deadline.'
    }
    $installerProcess.Refresh()
    if (Test-Path -LiteralPath $optionFilePath) {
        Remove-Item -LiteralPath $optionFilePath -Force
    }
    if ($installerProcess.ExitCode -ne 0) {
        throw "PostgreSQL installer exited with code $($installerProcess.ExitCode)."
    }
    $installerProcess.Dispose()
    $installerProcess = $null

    $service = Get-Service -Name $serviceName -ErrorAction Stop
    if ($service.Status -ne 'Running') { Start-Service -Name $serviceName }
    $requiredPostgreSqlTools = @($psqlPath, $pgIsReadyPath, $pgDumpPath, $pgRestorePath, $createdbPath, $dropdbPath)
    $missingPostgreSqlTools = @($requiredPostgreSqlTools | Where-Object { -not (Test-Path -LiteralPath $_) })
    if ($missingPostgreSqlTools.Count -gt 0) {
        throw "PostgreSQL 18 command-line tools were not found after installation: $($missingPostgreSqlTools -join ', ')"
    }

    $env:PGPASSWORD = $databasePassword
    $ready = $false
    for ($attempt = 0; $attempt -lt 60; $attempt++) {
        & $pgIsReadyPath -h 127.0.0.1 -p "$port" -U postgres -d postgres | Out-Null
        if ($LASTEXITCODE -eq 0) { $ready = $true; break }
        Start-Sleep -Seconds 2
    }
    if (-not $ready) { throw 'PostgreSQL 18 Windows service did not become ready within 120 seconds.' }

    $version = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -t -A -v ON_ERROR_STOP=1 -c 'SHOW server_version;'
    if ($LASTEXITCODE -ne 0 -or "$version".Trim() -notmatch '^18\.') {
        throw "Expected a PostgreSQL 18 server; received '$version'."
    }
    Write-Host "PostgreSQL server verified: $("$version".Trim())"

    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "CREATE ROLE mdgsm_schema_owner NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the NOLOGIN migration schema-owner role.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "CREATE ROLE migration_runner LOGIN PASSWORD '$migrationPassword' NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the dedicated migration LOGIN.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "GRANT mdgsm_schema_owner TO migration_runner WITH ADMIN FALSE, INHERIT FALSE, SET TRUE;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not register the explicit SET ROLE membership.' }

    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "CREATE DATABASE $databaseName;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the uniquely named disposable PostgreSQL database.' }
    $databaseCreated = $true
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "COMMENT ON DATABASE $databaseName IS 'MDGSM_DISPOSABLE_TEST_DB; PostgreSQL 18 Windows CI';"
    if ($LASTEXITCODE -ne 0) { throw 'Could not apply the disposable database marker.' }

    # IdentityAccess PostgreSQL integration runs against a separate marked database.
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "CREATE DATABASE $identityDatabaseName;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the IdentityAccess disposable database.' }
    $identityDatabaseCreated = $true
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "COMMENT ON DATABASE $identityDatabaseName IS 'MDGSM_DISPOSABLE_TEST_DB; IdentityAccess integration test only';"
    if ($LASTEXITCODE -ne 0) { throw 'Could not mark the IdentityAccess disposable database.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -c "GRANT CREATE ON DATABASE $databaseName TO mdgsm_schema_owner;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not grant database CREATE to the NOLOGIN schema owner.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -c "GRANT CREATE ON SCHEMA public TO mdgsm_schema_owner;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not grant public-schema CREATE to the NOLOGIN schema owner.' }

    # The migrator authenticates as the dedicated LOGIN and assumes the registered NOLOGIN owner.
    $env:ConnectionStrings__MDGsmDatabase = "Host=127.0.0.1;Port=$port;Database=$databaseName;Username=migration_runner;Password=$migrationPassword;Timeout=15;Command Timeout=120"
    $env:MDGSM_MIGRATION_LOGIN_ROLE = 'migration_runner'
    $env:MDGSM_MIGRATION_OWNER_ROLE = 'mdgsm_schema_owner'
    $migratorProject = Join-Path $PSScriptRoot '..\tools\MDGsm.DbMigrator\MDGsm.DbMigrator.csproj'
    if (-not (Test-Path -LiteralPath $migratorProject)) { throw "Application migrator project not found: $migratorProject" }

    Write-Host 'Executing the application-owned migration runner for the first time...'
    $firstRun = @(& dotnet run --project $migratorProject --configuration Release 2>&1)
    $firstExitCode = $LASTEXITCODE
    $firstRun | ForEach-Object { Write-Host $_ }
    if ($firstExitCode -ne 0 -or (($firstRun -join "`n") -notmatch 'newlyApplied=14')) {
        throw 'The first application migration run did not apply all fourteen registered migrations.'
    }

    Write-Host 'Re-running the application-owned migration runner to verify idempotence and checksum validation...'
    $secondRun = @(& dotnet run --project $migratorProject --configuration Release 2>&1)
    $secondExitCode = $LASTEXITCODE
    $secondRun | ForEach-Object { Write-Host $_ }
    if ($secondExitCode -ne 0 -or (($secondRun -join "`n") -notmatch 'newlyApplied=0')) {
        throw 'The second application migration run was not idempotent.'
    }

    $history = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;"
    if ($LASTEXITCODE -ne 0 -or "$history".Trim() -ne '14|18') { throw "Migration history verification failed: '$history'." }
    $schemaVersion = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(version)::text FROM mdgsm_schema_version;"
    if ($LASTEXITCODE -ne 0 -or "$schemaVersion".Trim() -ne '1|1') { throw "Infrastructure schema version verification failed: '$schemaVersion'." }

    $roleChecks = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT (r.rolcanlogin AND NOT r.rolsuper AND NOT r.rolcreatedb AND NOT r.rolcreaterole AND NOT r.rolreplication AND NOT r.rolbypassrls AND NOT r.rolinherit)::text || '|' || has_database_privilege('migration_runner',current_database(),'CREATE')::text || '|' || has_schema_privilege('migration_runner','public','CREATE')::text || '|' || (SELECT count(*) FROM pg_auth_members m WHERE m.member=r.oid)::text FROM pg_roles r WHERE r.rolname='migration_runner';"
    if ($LASTEXITCODE -ne 0 -or "$roleChecks".Trim() -ne 'true|false|false|1') { throw "Migration LOGIN privilege boundary failed: '$roleChecks'." }

    $databaseMarker = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid, 'pg_database'), '') FROM pg_database WHERE datname=current_database();"
    if ($LASTEXITCODE -ne 0 -or "$databaseMarker" -notmatch 'MDGSM_DISPOSABLE_TEST_DB') {
        throw 'Migration 0018 verification refused a database without the disposable marker.'
    }

    $organizationProof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Organization\PostgreSQL\organization_migration_0018_proof.sql'
    if (-not (Test-Path -LiteralPath $organizationProof)) { throw "Migration 0018 PostgreSQL proof not found: $organizationProof" }
    Write-Host 'Running the bounded Organization Migration 0018 PostgreSQL 18 lifecycle/immutability/retention proof on Windows...'
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $organizationProof
    if ($LASTEXITCODE -ne 0) { throw 'Organization Migration 0018 disposable proof failed on Windows PostgreSQL 18.' }

    Write-Host 'Creating and restoring a PostgreSQL 18 backup to verify Migration 0018 schema and evidence guards on Windows...'
    & $pgDumpPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName --format=custom --file $restoreBackupPath
    if ($LASTEXITCODE -ne 0) { throw 'Windows PostgreSQL 18 Migration 0018 backup failed.' }
    & $createdbPath -h 127.0.0.1 -p "$port" -U postgres $restoreDatabaseName
    if ($LASTEXITCODE -ne 0) { throw 'Windows PostgreSQL 18 disposable restore database creation failed.' }
    $restoreDatabaseCreated = $true
    & $pgRestorePath -h 127.0.0.1 -p "$port" -U postgres --exit-on-error --dbname $restoreDatabaseName $restoreBackupPath
    if ($LASTEXITCODE -ne 0) { throw 'Windows PostgreSQL 18 Migration 0018 backup restore failed.' }

    $restoredHistory = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $restoreDatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;"
    if ($LASTEXITCODE -ne 0 -or "$restoredHistory".Trim() -ne '14|18') { throw "Windows restored migration history failed: '$restoredHistory'." }
    $restoredOrganizationTables = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $restoreDatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM information_schema.tables WHERE table_schema='organization' AND table_type='BASE TABLE';"
    if ($LASTEXITCODE -ne 0 -or "$restoredOrganizationTables".Trim() -ne '11') { throw "Windows restored Organization table count failed: '$restoredOrganizationTables'." }
    $restoredOrganizationGuards = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $restoreDatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pg_trigger WHERE NOT tgisinternal AND tgname IN ('tr_organization_history_immutable','tr_organization_legal_hold_decision_insert','tr_organization_retention_trigger_immutable');"
    if ($LASTEXITCODE -ne 0 -or "$restoredOrganizationGuards".Trim() -ne '3') { throw "Windows restored Organization immutability trigger count failed: '$restoredOrganizationGuards'." }
    & $dropdbPath -h 127.0.0.1 -p "$port" -U postgres --if-exists $restoreDatabaseName
    if ($LASTEXITCODE -ne 0) { throw 'Windows PostgreSQL 18 disposable restore database cleanup failed.' }
    $restoreDatabaseCreated = $false
    Remove-Item -LiteralPath $restoreBackupPath -Force -ErrorAction SilentlyContinue

    Write-Host 'Running the seeded Migration 0016 archive parity/immutability integration proof on Windows...'
    $testsProject = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\MDGsm.Domain.Tests.csproj'
    if (-not (Test-Path -LiteralPath $testsProject)) { throw "Domain test project not found: $testsProject" }
    & dotnet restore $testsProject
    if ($LASTEXITCODE -ne 0) { throw 'Could not restore the integration test project on Windows.' }
    & dotnet test $testsProject --configuration Release --no-restore --filter "FullyQualifiedName~PersonsFinancialFieldArchiveMigrationTests" --logger "console;verbosity=normal"
    if ($LASTEXITCODE -ne 0) { throw 'Seeded Migration 0016 archive integration proof failed on Windows PostgreSQL 18.' }

    # Adapter integration tests run only against this marked, uniquely named CI database.
    # No production database, login, credential or host registration is involved.
    $env:ConnectionStrings__MDGsmDatabase = "Host=127.0.0.1;Port=$port;Database=$databaseName;Username=postgres;Password=$databasePassword;Timeout=15;Command Timeout=120"
    Write-Host 'Running Organization shared-transaction, History, Legal Hold and Retention adapter proofs on Windows PostgreSQL 18...'
    & dotnet test $testsProject --configuration Release --no-restore --filter "FullyQualifiedName~PostgresOrganizationAdaptersIntegrationTests" --logger "console;verbosity=normal"
    if ($LASTEXITCODE -ne 0) { throw 'Organization PostgreSQL adapter integration proof failed on Windows PostgreSQL 18.' }

    $env:IdentityAccessTestConnectionString = "Host=127.0.0.1;Port=$port;Database=$identityDatabaseName;Username=postgres;Password=$databasePassword;Timeout=15;Command Timeout=120"
    Write-Host 'Running IdentityAccess lockout, session capacity, heartbeat, inactivity, absolute lifetime, revocation and live-permission proofs on Windows PostgreSQL 18...'
    & dotnet test $testsProject --configuration Release --no-restore --filter "FullyQualifiedName~IdentityAccessPostgresIntegrationTests" --logger "console;verbosity=normal"
    if ($LASTEXITCODE -ne 0) { throw 'IdentityAccess PostgreSQL integration proof failed on Windows PostgreSQL 18.' }

    Write-Host 'PASS: PostgreSQL 18 on Windows, Migration 0018, backup/restore, Organization adapters and IdentityAccess session/lockout integration proofs.' -ForegroundColor Green
}
finally {
    if ($null -ne $installerProcess) {
        try {
            if (-not $installerProcess.HasExited) { $installerProcess.Kill($true) }
        } catch { }
        try { $installerProcess.Dispose() } catch { }
    }
    if ($restoreDatabaseCreated -and (Test-Path -LiteralPath $dropdbPath) -and $restoreDatabaseName -match '^mdgsm_restore_disposable_[0-9]+_[0-9]+$') {
        try {
            & $dropdbPath -h 127.0.0.1 -p "$port" -U postgres --if-exists $restoreDatabaseName | Out-Null
        } catch { }
    }
    if (Test-Path -LiteralPath $restoreBackupPath) {
        Remove-Item -LiteralPath $restoreBackupPath -Force -ErrorAction SilentlyContinue
    }

    if ($identityDatabaseCreated -and (Test-Path -LiteralPath $dropdbPath) -and $identityDatabaseName -match '^mdgsm_identityaccess_disposable_[0-9]+_[0-9]+$') {
        try {
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$identityDatabaseName' AND pid <> pg_backend_pid();" | Out-Null
            & $dropdbPath -h 127.0.0.1 -p "$port" -U postgres --if-exists $identityDatabaseName | Out-Null
        } catch {
            Write-Warning 'IdentityAccess disposable database cleanup did not complete; the hosted runner VM is temporary.'
        }
    }

    if ($databaseCreated -and (Test-Path -LiteralPath $psqlPath) -and $databaseName -match '^mdgsm_ci_disposable_[0-9]+_[0-9]+$') {
        try {
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$databaseName' AND pid <> pg_backend_pid();" | Out-Null
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS $databaseName;" | Out-Null
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "DROP ROLE IF EXISTS migration_runner; DROP ROLE IF EXISTS mdgsm_schema_owner;" | Out-Null
        } catch {
            Write-Warning 'Disposable PostgreSQL database cleanup did not complete; the hosted runner VM is temporary.'
        }
    }

    if ($null -eq $previousPgPassword) { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue }
    else { $env:PGPASSWORD = $previousPgPassword }
    if ($null -eq $previousConnectionString) { Remove-Item Env:ConnectionStrings__MDGsmDatabase -ErrorAction SilentlyContinue }
    else { $env:ConnectionStrings__MDGsmDatabase = $previousConnectionString }
    if ($null -eq $previousIdentityAccessTestConnectionString) { Remove-Item Env:IdentityAccessTestConnectionString -ErrorAction SilentlyContinue }
    else { $env:IdentityAccessTestConnectionString = $previousIdentityAccessTestConnectionString }
    if ($null -eq $previousMigrationLoginRole) { Remove-Item Env:MDGSM_MIGRATION_LOGIN_ROLE -ErrorAction SilentlyContinue }
    else { $env:MDGSM_MIGRATION_LOGIN_ROLE = $previousMigrationLoginRole }
    if ($null -eq $previousMigrationOwnerRole) { Remove-Item Env:MDGSM_MIGRATION_OWNER_ROLE -ErrorAction SilentlyContinue }
    else { $env:MDGSM_MIGRATION_OWNER_ROLE = $previousMigrationOwnerRole }
    if ($null -eq $previousProgressPreference) { Remove-Variable ProgressPreference -ErrorAction SilentlyContinue }
    else { $ProgressPreference = $previousProgressPreference }
    if (Test-Path -LiteralPath $optionFilePath) { Remove-Item -LiteralPath $optionFilePath -Force -ErrorAction SilentlyContinue }
    $databasePassword = $null
    $migrationPassword = $null
    $servicePassword = $null
    Remove-Item -LiteralPath $downloadDirectory -Recurse -Force -ErrorAction SilentlyContinue
}
) { throw 'Disposable database name guard failed.' }
if ($identityDatabaseName -notmatch '^mdgsm_identityaccess_disposable_[0-9]+_[0-9]+
if ($restoreDatabaseName -notmatch '^mdgsm_restore_disposable_[0-9]+_[0-9]+$') { throw 'Restore database name guard failed.' }

# Independent credentials for this isolated hosted-runner instance.
# The EDB installer receives them through a temporary ACL-restricted option file,
# not command-line arguments. The file is deleted immediately after installation.
$databasePassword = 'MdGsmDb' + [Guid]::NewGuid().ToString('N')
$migrationPassword = [Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(32)).ToLowerInvariant()
$servicePassword = 'MdGsmSvc' + [Guid]::NewGuid().ToString('N')
$optionFilePath = Join-Path $downloadDirectory 'postgresql-installer-options.txt'
$previousPgPassword = $env:PGPASSWORD
$previousConnectionString = $env:ConnectionStrings__MDGsmDatabase
$previousMigrationLoginRole = $env:MDGSM_MIGRATION_LOGIN_ROLE
$previousMigrationOwnerRole = $env:MDGSM_MIGRATION_OWNER_ROLE
$previousProgressPreference = $ProgressPreference
$installerProcess = $null
$databaseCreated = $false
$restoreDatabaseCreated = $false
$restoreBackupPath = Join-Path $env:RUNNER_TEMP 'mdgsm-organization-0018-windows.backup'
$psqlPath = Join-Path $installRoot 'bin\psql.exe'
$pgIsReadyPath = Join-Path $installRoot 'bin\pg_isready.exe'
$pgDumpPath = Join-Path $installRoot 'bin\pg_dump.exe'
$pgRestorePath = Join-Path $installRoot 'bin\pg_restore.exe'
$createdbPath = Join-Path $installRoot 'bin\createdb.exe'
$dropdbPath = Join-Path $installRoot 'bin\dropdb.exe'

try {
    New-Item -ItemType Directory -Path $downloadDirectory -Force | Out-Null
    Write-Host 'Downloading the pinned PostgreSQL 18.6-5 Windows installer (four-minute network timeout)...'
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest -Uri $installerUrl -OutFile $installerPath -UseBasicParsing -TimeoutSec 240
    if (-not (Test-Path -LiteralPath $installerPath) -or (Get-Item -LiteralPath $installerPath).Length -lt 100MB) {
        throw 'PostgreSQL installer download is missing or unexpectedly small.'
    }
    $actualSha256 = (Get-FileHash -LiteralPath $installerPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actualSha256 -ne $expectedSha256) {
        throw "PostgreSQL installer SHA-256 mismatch. Expected $expectedSha256; received $actualSha256."
    }

    if (Test-Path -LiteralPath $installRoot) {
        throw "PostgreSQL installation directory already exists on this runner: $installRoot"
    }

    # Create an empty response file, lock down its ACL, and only then write per-run values.
    $file = [System.IO.File]::Create($optionFilePath)
    $file.Dispose()
    $currentUserSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
    $fileAcl = New-Object System.Security.AccessControl.FileSecurity
    $fileAcl.SetOwner($currentUserSid)
    $fileAcl.SetAccessRuleProtection($true, $false)
    $ownerRule = New-Object System.Security.AccessControl.FileSystemAccessRule(
        $currentUserSid,
        [System.Security.AccessControl.FileSystemRights]::FullControl,
        [System.Security.AccessControl.AccessControlType]::Allow
    )
    $fileAcl.AddAccessRule($ownerRule)
    Set-Acl -LiteralPath $optionFilePath -AclObject $fileAcl

    $installerOptions = @(
        'mode=unattended',
        'unattendedmodeui=none',
        'superaccount=postgres',
        "superpassword=$databasePassword",
        'serviceaccount=postgres',
        "servicepassword=$servicePassword",
        "serverport=$port",
        "prefix=$installRoot",
        "datadir=$dataDirectory",
        "servicename=$serviceName",
        'enable-components=server,commandlinetools',
        'enable_acledit=1'
    )
    [System.IO.File]::WriteAllLines($optionFilePath, $installerOptions, [System.Text.Encoding]::ASCII)

    Write-Host 'Installing the verified PostgreSQL 18 server and command-line tools using a protected option file...'
    $installerProcess = Start-Process -FilePath $installerPath -ArgumentList @('--mode', 'unattended', '--unattendedmodeui', 'none', '--optionfile', $optionFilePath) -PassThru -NoNewWindow
    # Do not allow a child installer to occupy the whole workflow job indefinitely.
    # The job timeout is 25 minutes; the installer itself gets at most 15 minutes.
    if (-not $installerProcess.WaitForExit(900000)) {
        try { $installerProcess.Kill($true) } catch { }
        throw 'PostgreSQL Windows installer exceeded its 15-minute process deadline.'
    }
    $installerProcess.Refresh()
    if (Test-Path -LiteralPath $optionFilePath) {
        Remove-Item -LiteralPath $optionFilePath -Force
    }
    if ($installerProcess.ExitCode -ne 0) {
        throw "PostgreSQL installer exited with code $($installerProcess.ExitCode)."
    }
    $installerProcess.Dispose()
    $installerProcess = $null

    $service = Get-Service -Name $serviceName -ErrorAction Stop
    if ($service.Status -ne 'Running') { Start-Service -Name $serviceName }
    $requiredPostgreSqlTools = @($psqlPath, $pgIsReadyPath, $pgDumpPath, $pgRestorePath, $createdbPath, $dropdbPath)
    $missingPostgreSqlTools = @($requiredPostgreSqlTools | Where-Object { -not (Test-Path -LiteralPath $_) })
    if ($missingPostgreSqlTools.Count -gt 0) {
        throw "PostgreSQL 18 command-line tools were not found after installation: $($missingPostgreSqlTools -join ', ')"
    }

    $env:PGPASSWORD = $databasePassword
    $ready = $false
    for ($attempt = 0; $attempt -lt 60; $attempt++) {
        & $pgIsReadyPath -h 127.0.0.1 -p "$port" -U postgres -d postgres | Out-Null
        if ($LASTEXITCODE -eq 0) { $ready = $true; break }
        Start-Sleep -Seconds 2
    }
    if (-not $ready) { throw 'PostgreSQL 18 Windows service did not become ready within 120 seconds.' }

    $version = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -t -A -v ON_ERROR_STOP=1 -c 'SHOW server_version;'
    if ($LASTEXITCODE -ne 0 -or "$version".Trim() -notmatch '^18\.') {
        throw "Expected a PostgreSQL 18 server; received '$version'."
    }
    Write-Host "PostgreSQL server verified: $("$version".Trim())"

    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "CREATE ROLE mdgsm_schema_owner NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the NOLOGIN migration schema-owner role.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "CREATE ROLE migration_runner LOGIN PASSWORD '$migrationPassword' NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the dedicated migration LOGIN.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "GRANT mdgsm_schema_owner TO migration_runner WITH ADMIN FALSE, INHERIT FALSE, SET TRUE;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not register the explicit SET ROLE membership.' }

    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "CREATE DATABASE $databaseName;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the uniquely named disposable PostgreSQL database.' }
    $databaseCreated = $true
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "COMMENT ON DATABASE $databaseName IS 'MDGSM_DISPOSABLE_TEST_DB; PostgreSQL 18 Windows CI';"
    if ($LASTEXITCODE -ne 0) { throw 'Could not apply the disposable database marker.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -c "GRANT CREATE ON DATABASE $databaseName TO mdgsm_schema_owner;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not grant database CREATE to the NOLOGIN schema owner.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -c "GRANT CREATE ON SCHEMA public TO mdgsm_schema_owner;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not grant public-schema CREATE to the NOLOGIN schema owner.' }

    # The migrator authenticates as the dedicated LOGIN and assumes the registered NOLOGIN owner.
    $env:ConnectionStrings__MDGsmDatabase = "Host=127.0.0.1;Port=$port;Database=$databaseName;Username=migration_runner;Password=$migrationPassword;Timeout=15;Command Timeout=120"
    $env:MDGSM_MIGRATION_LOGIN_ROLE = 'migration_runner'
    $env:MDGSM_MIGRATION_OWNER_ROLE = 'mdgsm_schema_owner'
    $migratorProject = Join-Path $PSScriptRoot '..\tools\MDGsm.DbMigrator\MDGsm.DbMigrator.csproj'
    if (-not (Test-Path -LiteralPath $migratorProject)) { throw "Application migrator project not found: $migratorProject" }

    Write-Host 'Executing the application-owned migration runner for the first time...'
    $firstRun = @(& dotnet run --project $migratorProject --configuration Release 2>&1)
    $firstExitCode = $LASTEXITCODE
    $firstRun | ForEach-Object { Write-Host $_ }
    if ($firstExitCode -ne 0 -or (($firstRun -join "`n") -notmatch 'newlyApplied=14')) {
        throw 'The first application migration run did not apply all fourteen registered migrations.'
    }

    Write-Host 'Re-running the application-owned migration runner to verify idempotence and checksum validation...'
    $secondRun = @(& dotnet run --project $migratorProject --configuration Release 2>&1)
    $secondExitCode = $LASTEXITCODE
    $secondRun | ForEach-Object { Write-Host $_ }
    if ($secondExitCode -ne 0 -or (($secondRun -join "`n") -notmatch 'newlyApplied=0')) {
        throw 'The second application migration run was not idempotent.'
    }

    $history = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;"
    if ($LASTEXITCODE -ne 0 -or "$history".Trim() -ne '14|18') { throw "Migration history verification failed: '$history'." }
    $schemaVersion = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(version)::text FROM mdgsm_schema_version;"
    if ($LASTEXITCODE -ne 0 -or "$schemaVersion".Trim() -ne '1|1') { throw "Infrastructure schema version verification failed: '$schemaVersion'." }

    $roleChecks = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT (r.rolcanlogin AND NOT r.rolsuper AND NOT r.rolcreatedb AND NOT r.rolcreaterole AND NOT r.rolreplication AND NOT r.rolbypassrls AND NOT r.rolinherit)::text || '|' || has_database_privilege('migration_runner',current_database(),'CREATE')::text || '|' || has_schema_privilege('migration_runner','public','CREATE')::text || '|' || (SELECT count(*) FROM pg_auth_members m WHERE m.member=r.oid)::text FROM pg_roles r WHERE r.rolname='migration_runner';"
    if ($LASTEXITCODE -ne 0 -or "$roleChecks".Trim() -ne 'true|false|false|1') { throw "Migration LOGIN privilege boundary failed: '$roleChecks'." }

    $databaseMarker = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid, 'pg_database'), '') FROM pg_database WHERE datname=current_database();"
    if ($LASTEXITCODE -ne 0 -or "$databaseMarker" -notmatch 'MDGSM_DISPOSABLE_TEST_DB') {
        throw 'Migration 0018 verification refused a database without the disposable marker.'
    }

    $organizationProof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Organization\PostgreSQL\organization_migration_0018_proof.sql'
    if (-not (Test-Path -LiteralPath $organizationProof)) { throw "Migration 0018 PostgreSQL proof not found: $organizationProof" }
    Write-Host 'Running the bounded Organization Migration 0018 PostgreSQL 18 lifecycle/immutability/retention proof on Windows...'
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $organizationProof
    if ($LASTEXITCODE -ne 0) { throw 'Organization Migration 0018 disposable proof failed on Windows PostgreSQL 18.' }

    Write-Host 'Creating and restoring a PostgreSQL 18 backup to verify Migration 0018 schema and evidence guards on Windows...'
    & $pgDumpPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName --format=custom --file $restoreBackupPath
    if ($LASTEXITCODE -ne 0) { throw 'Windows PostgreSQL 18 Migration 0018 backup failed.' }
    & $createdbPath -h 127.0.0.1 -p "$port" -U postgres $restoreDatabaseName
    if ($LASTEXITCODE -ne 0) { throw 'Windows PostgreSQL 18 disposable restore database creation failed.' }
    $restoreDatabaseCreated = $true
    & $pgRestorePath -h 127.0.0.1 -p "$port" -U postgres --exit-on-error --dbname $restoreDatabaseName $restoreBackupPath
    if ($LASTEXITCODE -ne 0) { throw 'Windows PostgreSQL 18 Migration 0018 backup restore failed.' }

    $restoredHistory = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $restoreDatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;"
    if ($LASTEXITCODE -ne 0 -or "$restoredHistory".Trim() -ne '14|18') { throw "Windows restored migration history failed: '$restoredHistory'." }
    $restoredOrganizationTables = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $restoreDatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM information_schema.tables WHERE table_schema='organization' AND table_type='BASE TABLE';"
    if ($LASTEXITCODE -ne 0 -or "$restoredOrganizationTables".Trim() -ne '11') { throw "Windows restored Organization table count failed: '$restoredOrganizationTables'." }
    $restoredOrganizationGuards = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $restoreDatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pg_trigger WHERE NOT tgisinternal AND tgname IN ('tr_organization_history_immutable','tr_organization_legal_hold_decision_insert','tr_organization_retention_trigger_immutable');"
    if ($LASTEXITCODE -ne 0 -or "$restoredOrganizationGuards".Trim() -ne '3') { throw "Windows restored Organization immutability trigger count failed: '$restoredOrganizationGuards'." }
    & $dropdbPath -h 127.0.0.1 -p "$port" -U postgres --if-exists $restoreDatabaseName
    if ($LASTEXITCODE -ne 0) { throw 'Windows PostgreSQL 18 disposable restore database cleanup failed.' }
    $restoreDatabaseCreated = $false
    Remove-Item -LiteralPath $restoreBackupPath -Force -ErrorAction SilentlyContinue

    Write-Host 'Running the seeded Migration 0016 archive parity/immutability integration proof on Windows...'
    $testsProject = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\MDGsm.Domain.Tests.csproj'
    if (-not (Test-Path -LiteralPath $testsProject)) { throw "Domain test project not found: $testsProject" }
    & dotnet restore $testsProject
    if ($LASTEXITCODE -ne 0) { throw 'Could not restore the integration test project on Windows.' }
    & dotnet test $testsProject --configuration Release --no-restore --filter "FullyQualifiedName~PersonsFinancialFieldArchiveMigrationTests" --logger "console;verbosity=normal"
    if ($LASTEXITCODE -ne 0) { throw 'Seeded Migration 0016 archive integration proof failed on Windows PostgreSQL 18.' }

    # Adapter integration tests run only against this marked, uniquely named CI database.
    # No production database, login, credential or host registration is involved.
    $env:ConnectionStrings__MDGsmDatabase = "Host=127.0.0.1;Port=$port;Database=$databaseName;Username=postgres;Password=$databasePassword;Timeout=15;Command Timeout=120"
    Write-Host 'Running Organization shared-transaction, History, Legal Hold and Retention adapter proofs on Windows PostgreSQL 18...'
    & dotnet test $testsProject --configuration Release --no-restore --filter "FullyQualifiedName~PostgresOrganizationAdaptersIntegrationTests" --logger "console;verbosity=normal"
    if ($LASTEXITCODE -ne 0) { throw 'Organization PostgreSQL adapter integration proof failed on Windows PostgreSQL 18.' }

    Write-Host 'PASS: PostgreSQL 18 on Windows, Migration 0018 schema/lifecycle/immutability proof, checksum history, idempotent rerun, backup/restore and Migration 0016 seeded archive test and Organization adapters.' -ForegroundColor Green
}
finally {
    if ($null -ne $installerProcess) {
        try {
            if (-not $installerProcess.HasExited) { $installerProcess.Kill($true) }
        } catch { }
        try { $installerProcess.Dispose() } catch { }
    }
    if ($restoreDatabaseCreated -and (Test-Path -LiteralPath $dropdbPath) -and $restoreDatabaseName -match '^mdgsm_restore_disposable_[0-9]+_[0-9]+$') {
        try {
            & $dropdbPath -h 127.0.0.1 -p "$port" -U postgres --if-exists $restoreDatabaseName | Out-Null
        } catch { }
    }
    if (Test-Path -LiteralPath $restoreBackupPath) {
        Remove-Item -LiteralPath $restoreBackupPath -Force -ErrorAction SilentlyContinue
    }

    if ($databaseCreated -and (Test-Path -LiteralPath $psqlPath) -and $databaseName -match '^mdgsm_ci_disposable_[0-9]+_[0-9]+$') {
        try {
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$databaseName' AND pid <> pg_backend_pid();" | Out-Null
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS $databaseName;" | Out-Null
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "DROP ROLE IF EXISTS migration_runner; DROP ROLE IF EXISTS mdgsm_schema_owner;" | Out-Null
        } catch {
            Write-Warning 'Disposable PostgreSQL database cleanup did not complete; the hosted runner VM is temporary.'
        }
    }

    if ($null -eq $previousPgPassword) { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue }
    else { $env:PGPASSWORD = $previousPgPassword }
    if ($null -eq $previousConnectionString) { Remove-Item Env:ConnectionStrings__MDGsmDatabase -ErrorAction SilentlyContinue }
    else { $env:ConnectionStrings__MDGsmDatabase = $previousConnectionString }
    if ($null -eq $previousMigrationLoginRole) { Remove-Item Env:MDGSM_MIGRATION_LOGIN_ROLE -ErrorAction SilentlyContinue }
    else { $env:MDGSM_MIGRATION_LOGIN_ROLE = $previousMigrationLoginRole }
    if ($null -eq $previousMigrationOwnerRole) { Remove-Item Env:MDGSM_MIGRATION_OWNER_ROLE -ErrorAction SilentlyContinue }
    else { $env:MDGSM_MIGRATION_OWNER_ROLE = $previousMigrationOwnerRole }
    if ($null -eq $previousProgressPreference) { Remove-Variable ProgressPreference -ErrorAction SilentlyContinue }
    else { $ProgressPreference = $previousProgressPreference }
    if (Test-Path -LiteralPath $optionFilePath) { Remove-Item -LiteralPath $optionFilePath -Force -ErrorAction SilentlyContinue }
    $databasePassword = $null
    $migrationPassword = $null
    $servicePassword = $null
    Remove-Item -LiteralPath $downloadDirectory -Recurse -Force -ErrorAction SilentlyContinue
}
) { throw 'IdentityAccess database name guard failed.' }
if ($restoreDatabaseName -notmatch '^mdgsm_restore_disposable_[0-9]+_[0-9]+$') { throw 'Restore database name guard failed.' }

# Independent credentials for this isolated hosted-runner instance.
# The EDB installer receives them through a temporary ACL-restricted option file,
# not command-line arguments. The file is deleted immediately after installation.
$databasePassword = 'MdGsmDb' + [Guid]::NewGuid().ToString('N')
$migrationPassword = [Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(32)).ToLowerInvariant()
$servicePassword = 'MdGsmSvc' + [Guid]::NewGuid().ToString('N')
$optionFilePath = Join-Path $downloadDirectory 'postgresql-installer-options.txt'
$previousPgPassword = $env:PGPASSWORD
$previousConnectionString = $env:ConnectionStrings__MDGsmDatabase
$previousMigrationLoginRole = $env:MDGSM_MIGRATION_LOGIN_ROLE
$previousMigrationOwnerRole = $env:MDGSM_MIGRATION_OWNER_ROLE
$previousProgressPreference = $ProgressPreference
$installerProcess = $null
$databaseCreated = $false
$restoreDatabaseCreated = $false
$restoreBackupPath = Join-Path $env:RUNNER_TEMP 'mdgsm-organization-0018-windows.backup'
$psqlPath = Join-Path $installRoot 'bin\psql.exe'
$pgIsReadyPath = Join-Path $installRoot 'bin\pg_isready.exe'
$pgDumpPath = Join-Path $installRoot 'bin\pg_dump.exe'
$pgRestorePath = Join-Path $installRoot 'bin\pg_restore.exe'
$createdbPath = Join-Path $installRoot 'bin\createdb.exe'
$dropdbPath = Join-Path $installRoot 'bin\dropdb.exe'

try {
    New-Item -ItemType Directory -Path $downloadDirectory -Force | Out-Null
    Write-Host 'Downloading the pinned PostgreSQL 18.6-5 Windows installer (four-minute network timeout)...'
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest -Uri $installerUrl -OutFile $installerPath -UseBasicParsing -TimeoutSec 240
    if (-not (Test-Path -LiteralPath $installerPath) -or (Get-Item -LiteralPath $installerPath).Length -lt 100MB) {
        throw 'PostgreSQL installer download is missing or unexpectedly small.'
    }
    $actualSha256 = (Get-FileHash -LiteralPath $installerPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actualSha256 -ne $expectedSha256) {
        throw "PostgreSQL installer SHA-256 mismatch. Expected $expectedSha256; received $actualSha256."
    }

    if (Test-Path -LiteralPath $installRoot) {
        throw "PostgreSQL installation directory already exists on this runner: $installRoot"
    }

    # Create an empty response file, lock down its ACL, and only then write per-run values.
    $file = [System.IO.File]::Create($optionFilePath)
    $file.Dispose()
    $currentUserSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
    $fileAcl = New-Object System.Security.AccessControl.FileSecurity
    $fileAcl.SetOwner($currentUserSid)
    $fileAcl.SetAccessRuleProtection($true, $false)
    $ownerRule = New-Object System.Security.AccessControl.FileSystemAccessRule(
        $currentUserSid,
        [System.Security.AccessControl.FileSystemRights]::FullControl,
        [System.Security.AccessControl.AccessControlType]::Allow
    )
    $fileAcl.AddAccessRule($ownerRule)
    Set-Acl -LiteralPath $optionFilePath -AclObject $fileAcl

    $installerOptions = @(
        'mode=unattended',
        'unattendedmodeui=none',
        'superaccount=postgres',
        "superpassword=$databasePassword",
        'serviceaccount=postgres',
        "servicepassword=$servicePassword",
        "serverport=$port",
        "prefix=$installRoot",
        "datadir=$dataDirectory",
        "servicename=$serviceName",
        'enable-components=server,commandlinetools',
        'enable_acledit=1'
    )
    [System.IO.File]::WriteAllLines($optionFilePath, $installerOptions, [System.Text.Encoding]::ASCII)

    Write-Host 'Installing the verified PostgreSQL 18 server and command-line tools using a protected option file...'
    $installerProcess = Start-Process -FilePath $installerPath -ArgumentList @('--mode', 'unattended', '--unattendedmodeui', 'none', '--optionfile', $optionFilePath) -PassThru -NoNewWindow
    # Do not allow a child installer to occupy the whole workflow job indefinitely.
    # The job timeout is 25 minutes; the installer itself gets at most 15 minutes.
    if (-not $installerProcess.WaitForExit(900000)) {
        try { $installerProcess.Kill($true) } catch { }
        throw 'PostgreSQL Windows installer exceeded its 15-minute process deadline.'
    }
    $installerProcess.Refresh()
    if (Test-Path -LiteralPath $optionFilePath) {
        Remove-Item -LiteralPath $optionFilePath -Force
    }
    if ($installerProcess.ExitCode -ne 0) {
        throw "PostgreSQL installer exited with code $($installerProcess.ExitCode)."
    }
    $installerProcess.Dispose()
    $installerProcess = $null

    $service = Get-Service -Name $serviceName -ErrorAction Stop
    if ($service.Status -ne 'Running') { Start-Service -Name $serviceName }
    $requiredPostgreSqlTools = @($psqlPath, $pgIsReadyPath, $pgDumpPath, $pgRestorePath, $createdbPath, $dropdbPath)
    $missingPostgreSqlTools = @($requiredPostgreSqlTools | Where-Object { -not (Test-Path -LiteralPath $_) })
    if ($missingPostgreSqlTools.Count -gt 0) {
        throw "PostgreSQL 18 command-line tools were not found after installation: $($missingPostgreSqlTools -join ', ')"
    }

    $env:PGPASSWORD = $databasePassword
    $ready = $false
    for ($attempt = 0; $attempt -lt 60; $attempt++) {
        & $pgIsReadyPath -h 127.0.0.1 -p "$port" -U postgres -d postgres | Out-Null
        if ($LASTEXITCODE -eq 0) { $ready = $true; break }
        Start-Sleep -Seconds 2
    }
    if (-not $ready) { throw 'PostgreSQL 18 Windows service did not become ready within 120 seconds.' }

    $version = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -t -A -v ON_ERROR_STOP=1 -c 'SHOW server_version;'
    if ($LASTEXITCODE -ne 0 -or "$version".Trim() -notmatch '^18\.') {
        throw "Expected a PostgreSQL 18 server; received '$version'."
    }
    Write-Host "PostgreSQL server verified: $("$version".Trim())"

    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "CREATE ROLE mdgsm_schema_owner NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the NOLOGIN migration schema-owner role.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "CREATE ROLE migration_runner LOGIN PASSWORD '$migrationPassword' NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the dedicated migration LOGIN.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "GRANT mdgsm_schema_owner TO migration_runner WITH ADMIN FALSE, INHERIT FALSE, SET TRUE;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not register the explicit SET ROLE membership.' }

    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "CREATE DATABASE $databaseName;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the uniquely named disposable PostgreSQL database.' }
    $databaseCreated = $true
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "COMMENT ON DATABASE $databaseName IS 'MDGSM_DISPOSABLE_TEST_DB; PostgreSQL 18 Windows CI';"
    if ($LASTEXITCODE -ne 0) { throw 'Could not apply the disposable database marker.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -c "GRANT CREATE ON DATABASE $databaseName TO mdgsm_schema_owner;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not grant database CREATE to the NOLOGIN schema owner.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -c "GRANT CREATE ON SCHEMA public TO mdgsm_schema_owner;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not grant public-schema CREATE to the NOLOGIN schema owner.' }

    # The migrator authenticates as the dedicated LOGIN and assumes the registered NOLOGIN owner.
    $env:ConnectionStrings__MDGsmDatabase = "Host=127.0.0.1;Port=$port;Database=$databaseName;Username=migration_runner;Password=$migrationPassword;Timeout=15;Command Timeout=120"
    $env:MDGSM_MIGRATION_LOGIN_ROLE = 'migration_runner'
    $env:MDGSM_MIGRATION_OWNER_ROLE = 'mdgsm_schema_owner'
    $migratorProject = Join-Path $PSScriptRoot '..\tools\MDGsm.DbMigrator\MDGsm.DbMigrator.csproj'
    if (-not (Test-Path -LiteralPath $migratorProject)) { throw "Application migrator project not found: $migratorProject" }

    Write-Host 'Executing the application-owned migration runner for the first time...'
    $firstRun = @(& dotnet run --project $migratorProject --configuration Release 2>&1)
    $firstExitCode = $LASTEXITCODE
    $firstRun | ForEach-Object { Write-Host $_ }
    if ($firstExitCode -ne 0 -or (($firstRun -join "`n") -notmatch 'newlyApplied=14')) {
        throw 'The first application migration run did not apply all fourteen registered migrations.'
    }

    Write-Host 'Re-running the application-owned migration runner to verify idempotence and checksum validation...'
    $secondRun = @(& dotnet run --project $migratorProject --configuration Release 2>&1)
    $secondExitCode = $LASTEXITCODE
    $secondRun | ForEach-Object { Write-Host $_ }
    if ($secondExitCode -ne 0 -or (($secondRun -join "`n") -notmatch 'newlyApplied=0')) {
        throw 'The second application migration run was not idempotent.'
    }

    $history = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;"
    if ($LASTEXITCODE -ne 0 -or "$history".Trim() -ne '14|18') { throw "Migration history verification failed: '$history'." }
    $schemaVersion = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(version)::text FROM mdgsm_schema_version;"
    if ($LASTEXITCODE -ne 0 -or "$schemaVersion".Trim() -ne '1|1') { throw "Infrastructure schema version verification failed: '$schemaVersion'." }

    $roleChecks = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT (r.rolcanlogin AND NOT r.rolsuper AND NOT r.rolcreatedb AND NOT r.rolcreaterole AND NOT r.rolreplication AND NOT r.rolbypassrls AND NOT r.rolinherit)::text || '|' || has_database_privilege('migration_runner',current_database(),'CREATE')::text || '|' || has_schema_privilege('migration_runner','public','CREATE')::text || '|' || (SELECT count(*) FROM pg_auth_members m WHERE m.member=r.oid)::text FROM pg_roles r WHERE r.rolname='migration_runner';"
    if ($LASTEXITCODE -ne 0 -or "$roleChecks".Trim() -ne 'true|false|false|1') { throw "Migration LOGIN privilege boundary failed: '$roleChecks'." }

    $databaseMarker = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid, 'pg_database'), '') FROM pg_database WHERE datname=current_database();"
    if ($LASTEXITCODE -ne 0 -or "$databaseMarker" -notmatch 'MDGSM_DISPOSABLE_TEST_DB') {
        throw 'Migration 0018 verification refused a database without the disposable marker.'
    }

    $organizationProof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Organization\PostgreSQL\organization_migration_0018_proof.sql'
    if (-not (Test-Path -LiteralPath $organizationProof)) { throw "Migration 0018 PostgreSQL proof not found: $organizationProof" }
    Write-Host 'Running the bounded Organization Migration 0018 PostgreSQL 18 lifecycle/immutability/retention proof on Windows...'
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $organizationProof
    if ($LASTEXITCODE -ne 0) { throw 'Organization Migration 0018 disposable proof failed on Windows PostgreSQL 18.' }

    Write-Host 'Creating and restoring a PostgreSQL 18 backup to verify Migration 0018 schema and evidence guards on Windows...'
    & $pgDumpPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName --format=custom --file $restoreBackupPath
    if ($LASTEXITCODE -ne 0) { throw 'Windows PostgreSQL 18 Migration 0018 backup failed.' }
    & $createdbPath -h 127.0.0.1 -p "$port" -U postgres $restoreDatabaseName
    if ($LASTEXITCODE -ne 0) { throw 'Windows PostgreSQL 18 disposable restore database creation failed.' }
    $restoreDatabaseCreated = $true
    & $pgRestorePath -h 127.0.0.1 -p "$port" -U postgres --exit-on-error --dbname $restoreDatabaseName $restoreBackupPath
    if ($LASTEXITCODE -ne 0) { throw 'Windows PostgreSQL 18 Migration 0018 backup restore failed.' }

    $restoredHistory = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $restoreDatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;"
    if ($LASTEXITCODE -ne 0 -or "$restoredHistory".Trim() -ne '14|18') { throw "Windows restored migration history failed: '$restoredHistory'." }
    $restoredOrganizationTables = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $restoreDatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM information_schema.tables WHERE table_schema='organization' AND table_type='BASE TABLE';"
    if ($LASTEXITCODE -ne 0 -or "$restoredOrganizationTables".Trim() -ne '11') { throw "Windows restored Organization table count failed: '$restoredOrganizationTables'." }
    $restoredOrganizationGuards = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $restoreDatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pg_trigger WHERE NOT tgisinternal AND tgname IN ('tr_organization_history_immutable','tr_organization_legal_hold_decision_insert','tr_organization_retention_trigger_immutable');"
    if ($LASTEXITCODE -ne 0 -or "$restoredOrganizationGuards".Trim() -ne '3') { throw "Windows restored Organization immutability trigger count failed: '$restoredOrganizationGuards'." }
    & $dropdbPath -h 127.0.0.1 -p "$port" -U postgres --if-exists $restoreDatabaseName
    if ($LASTEXITCODE -ne 0) { throw 'Windows PostgreSQL 18 disposable restore database cleanup failed.' }
    $restoreDatabaseCreated = $false
    Remove-Item -LiteralPath $restoreBackupPath -Force -ErrorAction SilentlyContinue

    Write-Host 'Running the seeded Migration 0016 archive parity/immutability integration proof on Windows...'
    $testsProject = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\MDGsm.Domain.Tests.csproj'
    if (-not (Test-Path -LiteralPath $testsProject)) { throw "Domain test project not found: $testsProject" }
    & dotnet restore $testsProject
    if ($LASTEXITCODE -ne 0) { throw 'Could not restore the integration test project on Windows.' }
    & dotnet test $testsProject --configuration Release --no-restore --filter "FullyQualifiedName~PersonsFinancialFieldArchiveMigrationTests" --logger "console;verbosity=normal"
    if ($LASTEXITCODE -ne 0) { throw 'Seeded Migration 0016 archive integration proof failed on Windows PostgreSQL 18.' }

    # Adapter integration tests run only against this marked, uniquely named CI database.
    # No production database, login, credential or host registration is involved.
    $env:ConnectionStrings__MDGsmDatabase = "Host=127.0.0.1;Port=$port;Database=$databaseName;Username=postgres;Password=$databasePassword;Timeout=15;Command Timeout=120"
    Write-Host 'Running Organization shared-transaction, History, Legal Hold and Retention adapter proofs on Windows PostgreSQL 18...'
    & dotnet test $testsProject --configuration Release --no-restore --filter "FullyQualifiedName~PostgresOrganizationAdaptersIntegrationTests" --logger "console;verbosity=normal"
    if ($LASTEXITCODE -ne 0) { throw 'Organization PostgreSQL adapter integration proof failed on Windows PostgreSQL 18.' }

    Write-Host 'PASS: PostgreSQL 18 on Windows, Migration 0018 schema/lifecycle/immutability proof, checksum history, idempotent rerun, backup/restore and Migration 0016 seeded archive test and Organization adapters.' -ForegroundColor Green
}
finally {
    if ($null -ne $installerProcess) {
        try {
            if (-not $installerProcess.HasExited) { $installerProcess.Kill($true) }
        } catch { }
        try { $installerProcess.Dispose() } catch { }
    }
    if ($restoreDatabaseCreated -and (Test-Path -LiteralPath $dropdbPath) -and $restoreDatabaseName -match '^mdgsm_restore_disposable_[0-9]+_[0-9]+$') {
        try {
            & $dropdbPath -h 127.0.0.1 -p "$port" -U postgres --if-exists $restoreDatabaseName | Out-Null
        } catch { }
    }
    if (Test-Path -LiteralPath $restoreBackupPath) {
        Remove-Item -LiteralPath $restoreBackupPath -Force -ErrorAction SilentlyContinue
    }

    if ($databaseCreated -and (Test-Path -LiteralPath $psqlPath) -and $databaseName -match '^mdgsm_ci_disposable_[0-9]+_[0-9]+$') {
        try {
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$databaseName' AND pid <> pg_backend_pid();" | Out-Null
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS $databaseName;" | Out-Null
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "DROP ROLE IF EXISTS migration_runner; DROP ROLE IF EXISTS mdgsm_schema_owner;" | Out-Null
        } catch {
            Write-Warning 'Disposable PostgreSQL database cleanup did not complete; the hosted runner VM is temporary.'
        }
    }

    if ($null -eq $previousPgPassword) { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue }
    else { $env:PGPASSWORD = $previousPgPassword }
    if ($null -eq $previousConnectionString) { Remove-Item Env:ConnectionStrings__MDGsmDatabase -ErrorAction SilentlyContinue }
    else { $env:ConnectionStrings__MDGsmDatabase = $previousConnectionString }
    if ($null -eq $previousMigrationLoginRole) { Remove-Item Env:MDGSM_MIGRATION_LOGIN_ROLE -ErrorAction SilentlyContinue }
    else { $env:MDGSM_MIGRATION_LOGIN_ROLE = $previousMigrationLoginRole }
    if ($null -eq $previousMigrationOwnerRole) { Remove-Item Env:MDGSM_MIGRATION_OWNER_ROLE -ErrorAction SilentlyContinue }
    else { $env:MDGSM_MIGRATION_OWNER_ROLE = $previousMigrationOwnerRole }
    if ($null -eq $previousProgressPreference) { Remove-Variable ProgressPreference -ErrorAction SilentlyContinue }
    else { $ProgressPreference = $previousProgressPreference }
    if (Test-Path -LiteralPath $optionFilePath) { Remove-Item -LiteralPath $optionFilePath -Force -ErrorAction SilentlyContinue }
    $databasePassword = $null
    $migrationPassword = $null
    $servicePassword = $null
    Remove-Item -LiteralPath $downloadDirectory -Recurse -Force -ErrorAction SilentlyContinue
}
) {
        try {
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$identityDatabaseName' AND pid <> pg_backend_pid();" | Out-Null
            & $dropdbPath -h 127.0.0.1 -p "$port" -U postgres --if-exists $identityDatabaseName | Out-Null
        } catch {
            Write-Warning 'IdentityAccess disposable database cleanup did not complete; the hosted runner VM is temporary.'
        }
    }

    if ($databaseCreated -and (Test-Path -LiteralPath $psqlPath) -and $databaseName -match '^mdgsm_ci_disposable_[0-9]+_[0-9]+
        try {
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$databaseName' AND pid <> pg_backend_pid();" | Out-Null
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS $databaseName;" | Out-Null
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "DROP ROLE IF EXISTS migration_runner; DROP ROLE IF EXISTS mdgsm_schema_owner;" | Out-Null
        } catch {
            Write-Warning 'Disposable PostgreSQL database cleanup did not complete; the hosted runner VM is temporary.'
        }
    }

    if ($null -eq $previousPgPassword) { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue }
    else { $env:PGPASSWORD = $previousPgPassword }
    if ($null -eq $previousConnectionString) { Remove-Item Env:ConnectionStrings__MDGsmDatabase -ErrorAction SilentlyContinue }
    else { $env:ConnectionStrings__MDGsmDatabase = $previousConnectionString }
    if ($null -eq $previousMigrationLoginRole) { Remove-Item Env:MDGSM_MIGRATION_LOGIN_ROLE -ErrorAction SilentlyContinue }
    else { $env:MDGSM_MIGRATION_LOGIN_ROLE = $previousMigrationLoginRole }
    if ($null -eq $previousMigrationOwnerRole) { Remove-Item Env:MDGSM_MIGRATION_OWNER_ROLE -ErrorAction SilentlyContinue }
    else { $env:MDGSM_MIGRATION_OWNER_ROLE = $previousMigrationOwnerRole }
    if ($null -eq $previousProgressPreference) { Remove-Variable ProgressPreference -ErrorAction SilentlyContinue }
    else { $ProgressPreference = $previousProgressPreference }
    if (Test-Path -LiteralPath $optionFilePath) { Remove-Item -LiteralPath $optionFilePath -Force -ErrorAction SilentlyContinue }
    $databasePassword = $null
    $migrationPassword = $null
    $servicePassword = $null
    Remove-Item -LiteralPath $downloadDirectory -Recurse -Force -ErrorAction SilentlyContinue
}
) { throw 'Disposable database name guard failed.' }
if ($identityDatabaseName -notmatch '^mdgsm_identityaccess_disposable_[0-9]+_[0-9]+
if ($restoreDatabaseName -notmatch '^mdgsm_restore_disposable_[0-9]+_[0-9]+$') { throw 'Restore database name guard failed.' }

# Independent credentials for this isolated hosted-runner instance.
# The EDB installer receives them through a temporary ACL-restricted option file,
# not command-line arguments. The file is deleted immediately after installation.
$databasePassword = 'MdGsmDb' + [Guid]::NewGuid().ToString('N')
$migrationPassword = [Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(32)).ToLowerInvariant()
$servicePassword = 'MdGsmSvc' + [Guid]::NewGuid().ToString('N')
$optionFilePath = Join-Path $downloadDirectory 'postgresql-installer-options.txt'
$previousPgPassword = $env:PGPASSWORD
$previousConnectionString = $env:ConnectionStrings__MDGsmDatabase
$previousMigrationLoginRole = $env:MDGSM_MIGRATION_LOGIN_ROLE
$previousMigrationOwnerRole = $env:MDGSM_MIGRATION_OWNER_ROLE
$previousProgressPreference = $ProgressPreference
$installerProcess = $null
$databaseCreated = $false
$restoreDatabaseCreated = $false
$restoreBackupPath = Join-Path $env:RUNNER_TEMP 'mdgsm-organization-0018-windows.backup'
$psqlPath = Join-Path $installRoot 'bin\psql.exe'
$pgIsReadyPath = Join-Path $installRoot 'bin\pg_isready.exe'
$pgDumpPath = Join-Path $installRoot 'bin\pg_dump.exe'
$pgRestorePath = Join-Path $installRoot 'bin\pg_restore.exe'
$createdbPath = Join-Path $installRoot 'bin\createdb.exe'
$dropdbPath = Join-Path $installRoot 'bin\dropdb.exe'

try {
    New-Item -ItemType Directory -Path $downloadDirectory -Force | Out-Null
    Write-Host 'Downloading the pinned PostgreSQL 18.6-5 Windows installer (four-minute network timeout)...'
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest -Uri $installerUrl -OutFile $installerPath -UseBasicParsing -TimeoutSec 240
    if (-not (Test-Path -LiteralPath $installerPath) -or (Get-Item -LiteralPath $installerPath).Length -lt 100MB) {
        throw 'PostgreSQL installer download is missing or unexpectedly small.'
    }
    $actualSha256 = (Get-FileHash -LiteralPath $installerPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actualSha256 -ne $expectedSha256) {
        throw "PostgreSQL installer SHA-256 mismatch. Expected $expectedSha256; received $actualSha256."
    }

    if (Test-Path -LiteralPath $installRoot) {
        throw "PostgreSQL installation directory already exists on this runner: $installRoot"
    }

    # Create an empty response file, lock down its ACL, and only then write per-run values.
    $file = [System.IO.File]::Create($optionFilePath)
    $file.Dispose()
    $currentUserSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
    $fileAcl = New-Object System.Security.AccessControl.FileSecurity
    $fileAcl.SetOwner($currentUserSid)
    $fileAcl.SetAccessRuleProtection($true, $false)
    $ownerRule = New-Object System.Security.AccessControl.FileSystemAccessRule(
        $currentUserSid,
        [System.Security.AccessControl.FileSystemRights]::FullControl,
        [System.Security.AccessControl.AccessControlType]::Allow
    )
    $fileAcl.AddAccessRule($ownerRule)
    Set-Acl -LiteralPath $optionFilePath -AclObject $fileAcl

    $installerOptions = @(
        'mode=unattended',
        'unattendedmodeui=none',
        'superaccount=postgres',
        "superpassword=$databasePassword",
        'serviceaccount=postgres',
        "servicepassword=$servicePassword",
        "serverport=$port",
        "prefix=$installRoot",
        "datadir=$dataDirectory",
        "servicename=$serviceName",
        'enable-components=server,commandlinetools',
        'enable_acledit=1'
    )
    [System.IO.File]::WriteAllLines($optionFilePath, $installerOptions, [System.Text.Encoding]::ASCII)

    Write-Host 'Installing the verified PostgreSQL 18 server and command-line tools using a protected option file...'
    $installerProcess = Start-Process -FilePath $installerPath -ArgumentList @('--mode', 'unattended', '--unattendedmodeui', 'none', '--optionfile', $optionFilePath) -PassThru -NoNewWindow
    # Do not allow a child installer to occupy the whole workflow job indefinitely.
    # The job timeout is 25 minutes; the installer itself gets at most 15 minutes.
    if (-not $installerProcess.WaitForExit(900000)) {
        try { $installerProcess.Kill($true) } catch { }
        throw 'PostgreSQL Windows installer exceeded its 15-minute process deadline.'
    }
    $installerProcess.Refresh()
    if (Test-Path -LiteralPath $optionFilePath) {
        Remove-Item -LiteralPath $optionFilePath -Force
    }
    if ($installerProcess.ExitCode -ne 0) {
        throw "PostgreSQL installer exited with code $($installerProcess.ExitCode)."
    }
    $installerProcess.Dispose()
    $installerProcess = $null

    $service = Get-Service -Name $serviceName -ErrorAction Stop
    if ($service.Status -ne 'Running') { Start-Service -Name $serviceName }
    $requiredPostgreSqlTools = @($psqlPath, $pgIsReadyPath, $pgDumpPath, $pgRestorePath, $createdbPath, $dropdbPath)
    $missingPostgreSqlTools = @($requiredPostgreSqlTools | Where-Object { -not (Test-Path -LiteralPath $_) })
    if ($missingPostgreSqlTools.Count -gt 0) {
        throw "PostgreSQL 18 command-line tools were not found after installation: $($missingPostgreSqlTools -join ', ')"
    }

    $env:PGPASSWORD = $databasePassword
    $ready = $false
    for ($attempt = 0; $attempt -lt 60; $attempt++) {
        & $pgIsReadyPath -h 127.0.0.1 -p "$port" -U postgres -d postgres | Out-Null
        if ($LASTEXITCODE -eq 0) { $ready = $true; break }
        Start-Sleep -Seconds 2
    }
    if (-not $ready) { throw 'PostgreSQL 18 Windows service did not become ready within 120 seconds.' }

    $version = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -t -A -v ON_ERROR_STOP=1 -c 'SHOW server_version;'
    if ($LASTEXITCODE -ne 0 -or "$version".Trim() -notmatch '^18\.') {
        throw "Expected a PostgreSQL 18 server; received '$version'."
    }
    Write-Host "PostgreSQL server verified: $("$version".Trim())"

    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "CREATE ROLE mdgsm_schema_owner NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the NOLOGIN migration schema-owner role.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "CREATE ROLE migration_runner LOGIN PASSWORD '$migrationPassword' NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the dedicated migration LOGIN.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "GRANT mdgsm_schema_owner TO migration_runner WITH ADMIN FALSE, INHERIT FALSE, SET TRUE;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not register the explicit SET ROLE membership.' }

    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "CREATE DATABASE $databaseName;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the uniquely named disposable PostgreSQL database.' }
    $databaseCreated = $true
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "COMMENT ON DATABASE $databaseName IS 'MDGSM_DISPOSABLE_TEST_DB; PostgreSQL 18 Windows CI';"
    if ($LASTEXITCODE -ne 0) { throw 'Could not apply the disposable database marker.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -c "GRANT CREATE ON DATABASE $databaseName TO mdgsm_schema_owner;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not grant database CREATE to the NOLOGIN schema owner.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -c "GRANT CREATE ON SCHEMA public TO mdgsm_schema_owner;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not grant public-schema CREATE to the NOLOGIN schema owner.' }

    # The migrator authenticates as the dedicated LOGIN and assumes the registered NOLOGIN owner.
    $env:ConnectionStrings__MDGsmDatabase = "Host=127.0.0.1;Port=$port;Database=$databaseName;Username=migration_runner;Password=$migrationPassword;Timeout=15;Command Timeout=120"
    $env:MDGSM_MIGRATION_LOGIN_ROLE = 'migration_runner'
    $env:MDGSM_MIGRATION_OWNER_ROLE = 'mdgsm_schema_owner'
    $migratorProject = Join-Path $PSScriptRoot '..\tools\MDGsm.DbMigrator\MDGsm.DbMigrator.csproj'
    if (-not (Test-Path -LiteralPath $migratorProject)) { throw "Application migrator project not found: $migratorProject" }

    Write-Host 'Executing the application-owned migration runner for the first time...'
    $firstRun = @(& dotnet run --project $migratorProject --configuration Release 2>&1)
    $firstExitCode = $LASTEXITCODE
    $firstRun | ForEach-Object { Write-Host $_ }
    if ($firstExitCode -ne 0 -or (($firstRun -join "`n") -notmatch 'newlyApplied=14')) {
        throw 'The first application migration run did not apply all fourteen registered migrations.'
    }

    Write-Host 'Re-running the application-owned migration runner to verify idempotence and checksum validation...'
    $secondRun = @(& dotnet run --project $migratorProject --configuration Release 2>&1)
    $secondExitCode = $LASTEXITCODE
    $secondRun | ForEach-Object { Write-Host $_ }
    if ($secondExitCode -ne 0 -or (($secondRun -join "`n") -notmatch 'newlyApplied=0')) {
        throw 'The second application migration run was not idempotent.'
    }

    $history = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;"
    if ($LASTEXITCODE -ne 0 -or "$history".Trim() -ne '14|18') { throw "Migration history verification failed: '$history'." }
    $schemaVersion = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(version)::text FROM mdgsm_schema_version;"
    if ($LASTEXITCODE -ne 0 -or "$schemaVersion".Trim() -ne '1|1') { throw "Infrastructure schema version verification failed: '$schemaVersion'." }

    $roleChecks = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT (r.rolcanlogin AND NOT r.rolsuper AND NOT r.rolcreatedb AND NOT r.rolcreaterole AND NOT r.rolreplication AND NOT r.rolbypassrls AND NOT r.rolinherit)::text || '|' || has_database_privilege('migration_runner',current_database(),'CREATE')::text || '|' || has_schema_privilege('migration_runner','public','CREATE')::text || '|' || (SELECT count(*) FROM pg_auth_members m WHERE m.member=r.oid)::text FROM pg_roles r WHERE r.rolname='migration_runner';"
    if ($LASTEXITCODE -ne 0 -or "$roleChecks".Trim() -ne 'true|false|false|1') { throw "Migration LOGIN privilege boundary failed: '$roleChecks'." }

    $databaseMarker = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid, 'pg_database'), '') FROM pg_database WHERE datname=current_database();"
    if ($LASTEXITCODE -ne 0 -or "$databaseMarker" -notmatch 'MDGSM_DISPOSABLE_TEST_DB') {
        throw 'Migration 0018 verification refused a database without the disposable marker.'
    }

    $organizationProof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Organization\PostgreSQL\organization_migration_0018_proof.sql'
    if (-not (Test-Path -LiteralPath $organizationProof)) { throw "Migration 0018 PostgreSQL proof not found: $organizationProof" }
    Write-Host 'Running the bounded Organization Migration 0018 PostgreSQL 18 lifecycle/immutability/retention proof on Windows...'
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $organizationProof
    if ($LASTEXITCODE -ne 0) { throw 'Organization Migration 0018 disposable proof failed on Windows PostgreSQL 18.' }

    Write-Host 'Creating and restoring a PostgreSQL 18 backup to verify Migration 0018 schema and evidence guards on Windows...'
    & $pgDumpPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName --format=custom --file $restoreBackupPath
    if ($LASTEXITCODE -ne 0) { throw 'Windows PostgreSQL 18 Migration 0018 backup failed.' }
    & $createdbPath -h 127.0.0.1 -p "$port" -U postgres $restoreDatabaseName
    if ($LASTEXITCODE -ne 0) { throw 'Windows PostgreSQL 18 disposable restore database creation failed.' }
    $restoreDatabaseCreated = $true
    & $pgRestorePath -h 127.0.0.1 -p "$port" -U postgres --exit-on-error --dbname $restoreDatabaseName $restoreBackupPath
    if ($LASTEXITCODE -ne 0) { throw 'Windows PostgreSQL 18 Migration 0018 backup restore failed.' }

    $restoredHistory = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $restoreDatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;"
    if ($LASTEXITCODE -ne 0 -or "$restoredHistory".Trim() -ne '14|18') { throw "Windows restored migration history failed: '$restoredHistory'." }
    $restoredOrganizationTables = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $restoreDatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM information_schema.tables WHERE table_schema='organization' AND table_type='BASE TABLE';"
    if ($LASTEXITCODE -ne 0 -or "$restoredOrganizationTables".Trim() -ne '11') { throw "Windows restored Organization table count failed: '$restoredOrganizationTables'." }
    $restoredOrganizationGuards = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $restoreDatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pg_trigger WHERE NOT tgisinternal AND tgname IN ('tr_organization_history_immutable','tr_organization_legal_hold_decision_insert','tr_organization_retention_trigger_immutable');"
    if ($LASTEXITCODE -ne 0 -or "$restoredOrganizationGuards".Trim() -ne '3') { throw "Windows restored Organization immutability trigger count failed: '$restoredOrganizationGuards'." }
    & $dropdbPath -h 127.0.0.1 -p "$port" -U postgres --if-exists $restoreDatabaseName
    if ($LASTEXITCODE -ne 0) { throw 'Windows PostgreSQL 18 disposable restore database cleanup failed.' }
    $restoreDatabaseCreated = $false
    Remove-Item -LiteralPath $restoreBackupPath -Force -ErrorAction SilentlyContinue

    Write-Host 'Running the seeded Migration 0016 archive parity/immutability integration proof on Windows...'
    $testsProject = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\MDGsm.Domain.Tests.csproj'
    if (-not (Test-Path -LiteralPath $testsProject)) { throw "Domain test project not found: $testsProject" }
    & dotnet restore $testsProject
    if ($LASTEXITCODE -ne 0) { throw 'Could not restore the integration test project on Windows.' }
    & dotnet test $testsProject --configuration Release --no-restore --filter "FullyQualifiedName~PersonsFinancialFieldArchiveMigrationTests" --logger "console;verbosity=normal"
    if ($LASTEXITCODE -ne 0) { throw 'Seeded Migration 0016 archive integration proof failed on Windows PostgreSQL 18.' }

    # Adapter integration tests run only against this marked, uniquely named CI database.
    # No production database, login, credential or host registration is involved.
    $env:ConnectionStrings__MDGsmDatabase = "Host=127.0.0.1;Port=$port;Database=$databaseName;Username=postgres;Password=$databasePassword;Timeout=15;Command Timeout=120"
    Write-Host 'Running Organization shared-transaction, History, Legal Hold and Retention adapter proofs on Windows PostgreSQL 18...'
    & dotnet test $testsProject --configuration Release --no-restore --filter "FullyQualifiedName~PostgresOrganizationAdaptersIntegrationTests" --logger "console;verbosity=normal"
    if ($LASTEXITCODE -ne 0) { throw 'Organization PostgreSQL adapter integration proof failed on Windows PostgreSQL 18.' }

    Write-Host 'PASS: PostgreSQL 18 on Windows, Migration 0018 schema/lifecycle/immutability proof, checksum history, idempotent rerun, backup/restore and Migration 0016 seeded archive test and Organization adapters.' -ForegroundColor Green
}
finally {
    if ($null -ne $installerProcess) {
        try {
            if (-not $installerProcess.HasExited) { $installerProcess.Kill($true) }
        } catch { }
        try { $installerProcess.Dispose() } catch { }
    }
    if ($restoreDatabaseCreated -and (Test-Path -LiteralPath $dropdbPath) -and $restoreDatabaseName -match '^mdgsm_restore_disposable_[0-9]+_[0-9]+$') {
        try {
            & $dropdbPath -h 127.0.0.1 -p "$port" -U postgres --if-exists $restoreDatabaseName | Out-Null
        } catch { }
    }
    if (Test-Path -LiteralPath $restoreBackupPath) {
        Remove-Item -LiteralPath $restoreBackupPath -Force -ErrorAction SilentlyContinue
    }

    if ($databaseCreated -and (Test-Path -LiteralPath $psqlPath) -and $databaseName -match '^mdgsm_ci_disposable_[0-9]+_[0-9]+$') {
        try {
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$databaseName' AND pid <> pg_backend_pid();" | Out-Null
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS $databaseName;" | Out-Null
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "DROP ROLE IF EXISTS migration_runner; DROP ROLE IF EXISTS mdgsm_schema_owner;" | Out-Null
        } catch {
            Write-Warning 'Disposable PostgreSQL database cleanup did not complete; the hosted runner VM is temporary.'
        }
    }

    if ($null -eq $previousPgPassword) { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue }
    else { $env:PGPASSWORD = $previousPgPassword }
    if ($null -eq $previousConnectionString) { Remove-Item Env:ConnectionStrings__MDGsmDatabase -ErrorAction SilentlyContinue }
    else { $env:ConnectionStrings__MDGsmDatabase = $previousConnectionString }
    if ($null -eq $previousMigrationLoginRole) { Remove-Item Env:MDGSM_MIGRATION_LOGIN_ROLE -ErrorAction SilentlyContinue }
    else { $env:MDGSM_MIGRATION_LOGIN_ROLE = $previousMigrationLoginRole }
    if ($null -eq $previousMigrationOwnerRole) { Remove-Item Env:MDGSM_MIGRATION_OWNER_ROLE -ErrorAction SilentlyContinue }
    else { $env:MDGSM_MIGRATION_OWNER_ROLE = $previousMigrationOwnerRole }
    if ($null -eq $previousProgressPreference) { Remove-Variable ProgressPreference -ErrorAction SilentlyContinue }
    else { $ProgressPreference = $previousProgressPreference }
    if (Test-Path -LiteralPath $optionFilePath) { Remove-Item -LiteralPath $optionFilePath -Force -ErrorAction SilentlyContinue }
    $databasePassword = $null
    $migrationPassword = $null
    $servicePassword = $null
    Remove-Item -LiteralPath $downloadDirectory -Recurse -Force -ErrorAction SilentlyContinue
}
) { throw 'IdentityAccess database name guard failed.' }
if ($restoreDatabaseName -notmatch '^mdgsm_restore_disposable_[0-9]+_[0-9]+$') { throw 'Restore database name guard failed.' }

# Independent credentials for this isolated hosted-runner instance.
# The EDB installer receives them through a temporary ACL-restricted option file,
# not command-line arguments. The file is deleted immediately after installation.
$databasePassword = 'MdGsmDb' + [Guid]::NewGuid().ToString('N')
$migrationPassword = [Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(32)).ToLowerInvariant()
$servicePassword = 'MdGsmSvc' + [Guid]::NewGuid().ToString('N')
$optionFilePath = Join-Path $downloadDirectory 'postgresql-installer-options.txt'
$previousPgPassword = $env:PGPASSWORD
$previousConnectionString = $env:ConnectionStrings__MDGsmDatabase
$previousMigrationLoginRole = $env:MDGSM_MIGRATION_LOGIN_ROLE
$previousMigrationOwnerRole = $env:MDGSM_MIGRATION_OWNER_ROLE
$previousProgressPreference = $ProgressPreference
$installerProcess = $null
$databaseCreated = $false
$restoreDatabaseCreated = $false
$restoreBackupPath = Join-Path $env:RUNNER_TEMP 'mdgsm-organization-0018-windows.backup'
$psqlPath = Join-Path $installRoot 'bin\psql.exe'
$pgIsReadyPath = Join-Path $installRoot 'bin\pg_isready.exe'
$pgDumpPath = Join-Path $installRoot 'bin\pg_dump.exe'
$pgRestorePath = Join-Path $installRoot 'bin\pg_restore.exe'
$createdbPath = Join-Path $installRoot 'bin\createdb.exe'
$dropdbPath = Join-Path $installRoot 'bin\dropdb.exe'

try {
    New-Item -ItemType Directory -Path $downloadDirectory -Force | Out-Null
    Write-Host 'Downloading the pinned PostgreSQL 18.6-5 Windows installer (four-minute network timeout)...'
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest -Uri $installerUrl -OutFile $installerPath -UseBasicParsing -TimeoutSec 240
    if (-not (Test-Path -LiteralPath $installerPath) -or (Get-Item -LiteralPath $installerPath).Length -lt 100MB) {
        throw 'PostgreSQL installer download is missing or unexpectedly small.'
    }
    $actualSha256 = (Get-FileHash -LiteralPath $installerPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actualSha256 -ne $expectedSha256) {
        throw "PostgreSQL installer SHA-256 mismatch. Expected $expectedSha256; received $actualSha256."
    }

    if (Test-Path -LiteralPath $installRoot) {
        throw "PostgreSQL installation directory already exists on this runner: $installRoot"
    }

    # Create an empty response file, lock down its ACL, and only then write per-run values.
    $file = [System.IO.File]::Create($optionFilePath)
    $file.Dispose()
    $currentUserSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
    $fileAcl = New-Object System.Security.AccessControl.FileSecurity
    $fileAcl.SetOwner($currentUserSid)
    $fileAcl.SetAccessRuleProtection($true, $false)
    $ownerRule = New-Object System.Security.AccessControl.FileSystemAccessRule(
        $currentUserSid,
        [System.Security.AccessControl.FileSystemRights]::FullControl,
        [System.Security.AccessControl.AccessControlType]::Allow
    )
    $fileAcl.AddAccessRule($ownerRule)
    Set-Acl -LiteralPath $optionFilePath -AclObject $fileAcl

    $installerOptions = @(
        'mode=unattended',
        'unattendedmodeui=none',
        'superaccount=postgres',
        "superpassword=$databasePassword",
        'serviceaccount=postgres',
        "servicepassword=$servicePassword",
        "serverport=$port",
        "prefix=$installRoot",
        "datadir=$dataDirectory",
        "servicename=$serviceName",
        'enable-components=server,commandlinetools',
        'enable_acledit=1'
    )
    [System.IO.File]::WriteAllLines($optionFilePath, $installerOptions, [System.Text.Encoding]::ASCII)

    Write-Host 'Installing the verified PostgreSQL 18 server and command-line tools using a protected option file...'
    $installerProcess = Start-Process -FilePath $installerPath -ArgumentList @('--mode', 'unattended', '--unattendedmodeui', 'none', '--optionfile', $optionFilePath) -PassThru -NoNewWindow
    # Do not allow a child installer to occupy the whole workflow job indefinitely.
    # The job timeout is 25 minutes; the installer itself gets at most 15 minutes.
    if (-not $installerProcess.WaitForExit(900000)) {
        try { $installerProcess.Kill($true) } catch { }
        throw 'PostgreSQL Windows installer exceeded its 15-minute process deadline.'
    }
    $installerProcess.Refresh()
    if (Test-Path -LiteralPath $optionFilePath) {
        Remove-Item -LiteralPath $optionFilePath -Force
    }
    if ($installerProcess.ExitCode -ne 0) {
        throw "PostgreSQL installer exited with code $($installerProcess.ExitCode)."
    }
    $installerProcess.Dispose()
    $installerProcess = $null

    $service = Get-Service -Name $serviceName -ErrorAction Stop
    if ($service.Status -ne 'Running') { Start-Service -Name $serviceName }
    $requiredPostgreSqlTools = @($psqlPath, $pgIsReadyPath, $pgDumpPath, $pgRestorePath, $createdbPath, $dropdbPath)
    $missingPostgreSqlTools = @($requiredPostgreSqlTools | Where-Object { -not (Test-Path -LiteralPath $_) })
    if ($missingPostgreSqlTools.Count -gt 0) {
        throw "PostgreSQL 18 command-line tools were not found after installation: $($missingPostgreSqlTools -join ', ')"
    }

    $env:PGPASSWORD = $databasePassword
    $ready = $false
    for ($attempt = 0; $attempt -lt 60; $attempt++) {
        & $pgIsReadyPath -h 127.0.0.1 -p "$port" -U postgres -d postgres | Out-Null
        if ($LASTEXITCODE -eq 0) { $ready = $true; break }
        Start-Sleep -Seconds 2
    }
    if (-not $ready) { throw 'PostgreSQL 18 Windows service did not become ready within 120 seconds.' }

    $version = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -t -A -v ON_ERROR_STOP=1 -c 'SHOW server_version;'
    if ($LASTEXITCODE -ne 0 -or "$version".Trim() -notmatch '^18\.') {
        throw "Expected a PostgreSQL 18 server; received '$version'."
    }
    Write-Host "PostgreSQL server verified: $("$version".Trim())"

    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "CREATE ROLE mdgsm_schema_owner NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the NOLOGIN migration schema-owner role.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "CREATE ROLE migration_runner LOGIN PASSWORD '$migrationPassword' NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the dedicated migration LOGIN.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "GRANT mdgsm_schema_owner TO migration_runner WITH ADMIN FALSE, INHERIT FALSE, SET TRUE;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not register the explicit SET ROLE membership.' }

    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "CREATE DATABASE $databaseName;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the uniquely named disposable PostgreSQL database.' }
    $databaseCreated = $true
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "COMMENT ON DATABASE $databaseName IS 'MDGSM_DISPOSABLE_TEST_DB; PostgreSQL 18 Windows CI';"
    if ($LASTEXITCODE -ne 0) { throw 'Could not apply the disposable database marker.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -c "GRANT CREATE ON DATABASE $databaseName TO mdgsm_schema_owner;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not grant database CREATE to the NOLOGIN schema owner.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -c "GRANT CREATE ON SCHEMA public TO mdgsm_schema_owner;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not grant public-schema CREATE to the NOLOGIN schema owner.' }

    # The migrator authenticates as the dedicated LOGIN and assumes the registered NOLOGIN owner.
    $env:ConnectionStrings__MDGsmDatabase = "Host=127.0.0.1;Port=$port;Database=$databaseName;Username=migration_runner;Password=$migrationPassword;Timeout=15;Command Timeout=120"
    $env:MDGSM_MIGRATION_LOGIN_ROLE = 'migration_runner'
    $env:MDGSM_MIGRATION_OWNER_ROLE = 'mdgsm_schema_owner'
    $migratorProject = Join-Path $PSScriptRoot '..\tools\MDGsm.DbMigrator\MDGsm.DbMigrator.csproj'
    if (-not (Test-Path -LiteralPath $migratorProject)) { throw "Application migrator project not found: $migratorProject" }

    Write-Host 'Executing the application-owned migration runner for the first time...'
    $firstRun = @(& dotnet run --project $migratorProject --configuration Release 2>&1)
    $firstExitCode = $LASTEXITCODE
    $firstRun | ForEach-Object { Write-Host $_ }
    if ($firstExitCode -ne 0 -or (($firstRun -join "`n") -notmatch 'newlyApplied=14')) {
        throw 'The first application migration run did not apply all fourteen registered migrations.'
    }

    Write-Host 'Re-running the application-owned migration runner to verify idempotence and checksum validation...'
    $secondRun = @(& dotnet run --project $migratorProject --configuration Release 2>&1)
    $secondExitCode = $LASTEXITCODE
    $secondRun | ForEach-Object { Write-Host $_ }
    if ($secondExitCode -ne 0 -or (($secondRun -join "`n") -notmatch 'newlyApplied=0')) {
        throw 'The second application migration run was not idempotent.'
    }

    $history = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;"
    if ($LASTEXITCODE -ne 0 -or "$history".Trim() -ne '14|18') { throw "Migration history verification failed: '$history'." }
    $schemaVersion = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(version)::text FROM mdgsm_schema_version;"
    if ($LASTEXITCODE -ne 0 -or "$schemaVersion".Trim() -ne '1|1') { throw "Infrastructure schema version verification failed: '$schemaVersion'." }

    $roleChecks = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT (r.rolcanlogin AND NOT r.rolsuper AND NOT r.rolcreatedb AND NOT r.rolcreaterole AND NOT r.rolreplication AND NOT r.rolbypassrls AND NOT r.rolinherit)::text || '|' || has_database_privilege('migration_runner',current_database(),'CREATE')::text || '|' || has_schema_privilege('migration_runner','public','CREATE')::text || '|' || (SELECT count(*) FROM pg_auth_members m WHERE m.member=r.oid)::text FROM pg_roles r WHERE r.rolname='migration_runner';"
    if ($LASTEXITCODE -ne 0 -or "$roleChecks".Trim() -ne 'true|false|false|1') { throw "Migration LOGIN privilege boundary failed: '$roleChecks'." }

    $databaseMarker = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid, 'pg_database'), '') FROM pg_database WHERE datname=current_database();"
    if ($LASTEXITCODE -ne 0 -or "$databaseMarker" -notmatch 'MDGSM_DISPOSABLE_TEST_DB') {
        throw 'Migration 0018 verification refused a database without the disposable marker.'
    }

    $organizationProof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Organization\PostgreSQL\organization_migration_0018_proof.sql'
    if (-not (Test-Path -LiteralPath $organizationProof)) { throw "Migration 0018 PostgreSQL proof not found: $organizationProof" }
    Write-Host 'Running the bounded Organization Migration 0018 PostgreSQL 18 lifecycle/immutability/retention proof on Windows...'
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $organizationProof
    if ($LASTEXITCODE -ne 0) { throw 'Organization Migration 0018 disposable proof failed on Windows PostgreSQL 18.' }

    Write-Host 'Creating and restoring a PostgreSQL 18 backup to verify Migration 0018 schema and evidence guards on Windows...'
    & $pgDumpPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName --format=custom --file $restoreBackupPath
    if ($LASTEXITCODE -ne 0) { throw 'Windows PostgreSQL 18 Migration 0018 backup failed.' }
    & $createdbPath -h 127.0.0.1 -p "$port" -U postgres $restoreDatabaseName
    if ($LASTEXITCODE -ne 0) { throw 'Windows PostgreSQL 18 disposable restore database creation failed.' }
    $restoreDatabaseCreated = $true
    & $pgRestorePath -h 127.0.0.1 -p "$port" -U postgres --exit-on-error --dbname $restoreDatabaseName $restoreBackupPath
    if ($LASTEXITCODE -ne 0) { throw 'Windows PostgreSQL 18 Migration 0018 backup restore failed.' }

    $restoredHistory = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $restoreDatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;"
    if ($LASTEXITCODE -ne 0 -or "$restoredHistory".Trim() -ne '14|18') { throw "Windows restored migration history failed: '$restoredHistory'." }
    $restoredOrganizationTables = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $restoreDatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM information_schema.tables WHERE table_schema='organization' AND table_type='BASE TABLE';"
    if ($LASTEXITCODE -ne 0 -or "$restoredOrganizationTables".Trim() -ne '11') { throw "Windows restored Organization table count failed: '$restoredOrganizationTables'." }
    $restoredOrganizationGuards = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $restoreDatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pg_trigger WHERE NOT tgisinternal AND tgname IN ('tr_organization_history_immutable','tr_organization_legal_hold_decision_insert','tr_organization_retention_trigger_immutable');"
    if ($LASTEXITCODE -ne 0 -or "$restoredOrganizationGuards".Trim() -ne '3') { throw "Windows restored Organization immutability trigger count failed: '$restoredOrganizationGuards'." }
    & $dropdbPath -h 127.0.0.1 -p "$port" -U postgres --if-exists $restoreDatabaseName
    if ($LASTEXITCODE -ne 0) { throw 'Windows PostgreSQL 18 disposable restore database cleanup failed.' }
    $restoreDatabaseCreated = $false
    Remove-Item -LiteralPath $restoreBackupPath -Force -ErrorAction SilentlyContinue

    Write-Host 'Running the seeded Migration 0016 archive parity/immutability integration proof on Windows...'
    $testsProject = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\MDGsm.Domain.Tests.csproj'
    if (-not (Test-Path -LiteralPath $testsProject)) { throw "Domain test project not found: $testsProject" }
    & dotnet restore $testsProject
    if ($LASTEXITCODE -ne 0) { throw 'Could not restore the integration test project on Windows.' }
    & dotnet test $testsProject --configuration Release --no-restore --filter "FullyQualifiedName~PersonsFinancialFieldArchiveMigrationTests" --logger "console;verbosity=normal"
    if ($LASTEXITCODE -ne 0) { throw 'Seeded Migration 0016 archive integration proof failed on Windows PostgreSQL 18.' }

    # Adapter integration tests run only against this marked, uniquely named CI database.
    # No production database, login, credential or host registration is involved.
    $env:ConnectionStrings__MDGsmDatabase = "Host=127.0.0.1;Port=$port;Database=$databaseName;Username=postgres;Password=$databasePassword;Timeout=15;Command Timeout=120"
    Write-Host 'Running Organization shared-transaction, History, Legal Hold and Retention adapter proofs on Windows PostgreSQL 18...'
    & dotnet test $testsProject --configuration Release --no-restore --filter "FullyQualifiedName~PostgresOrganizationAdaptersIntegrationTests" --logger "console;verbosity=normal"
    if ($LASTEXITCODE -ne 0) { throw 'Organization PostgreSQL adapter integration proof failed on Windows PostgreSQL 18.' }

    Write-Host 'PASS: PostgreSQL 18 on Windows, Migration 0018 schema/lifecycle/immutability proof, checksum history, idempotent rerun, backup/restore and Migration 0016 seeded archive test and Organization adapters.' -ForegroundColor Green
}
finally {
    if ($null -ne $installerProcess) {
        try {
            if (-not $installerProcess.HasExited) { $installerProcess.Kill($true) }
        } catch { }
        try { $installerProcess.Dispose() } catch { }
    }
    if ($restoreDatabaseCreated -and (Test-Path -LiteralPath $dropdbPath) -and $restoreDatabaseName -match '^mdgsm_restore_disposable_[0-9]+_[0-9]+$') {
        try {
            & $dropdbPath -h 127.0.0.1 -p "$port" -U postgres --if-exists $restoreDatabaseName | Out-Null
        } catch { }
    }
    if (Test-Path -LiteralPath $restoreBackupPath) {
        Remove-Item -LiteralPath $restoreBackupPath -Force -ErrorAction SilentlyContinue
    }

    if ($databaseCreated -and (Test-Path -LiteralPath $psqlPath) -and $databaseName -match '^mdgsm_ci_disposable_[0-9]+_[0-9]+$') {
        try {
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$databaseName' AND pid <> pg_backend_pid();" | Out-Null
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS $databaseName;" | Out-Null
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "DROP ROLE IF EXISTS migration_runner; DROP ROLE IF EXISTS mdgsm_schema_owner;" | Out-Null
        } catch {
            Write-Warning 'Disposable PostgreSQL database cleanup did not complete; the hosted runner VM is temporary.'
        }
    }

    if ($null -eq $previousPgPassword) { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue }
    else { $env:PGPASSWORD = $previousPgPassword }
    if ($null -eq $previousConnectionString) { Remove-Item Env:ConnectionStrings__MDGsmDatabase -ErrorAction SilentlyContinue }
    else { $env:ConnectionStrings__MDGsmDatabase = $previousConnectionString }
    if ($null -eq $previousMigrationLoginRole) { Remove-Item Env:MDGSM_MIGRATION_LOGIN_ROLE -ErrorAction SilentlyContinue }
    else { $env:MDGSM_MIGRATION_LOGIN_ROLE = $previousMigrationLoginRole }
    if ($null -eq $previousMigrationOwnerRole) { Remove-Item Env:MDGSM_MIGRATION_OWNER_ROLE -ErrorAction SilentlyContinue }
    else { $env:MDGSM_MIGRATION_OWNER_ROLE = $previousMigrationOwnerRole }
    if ($null -eq $previousProgressPreference) { Remove-Variable ProgressPreference -ErrorAction SilentlyContinue }
    else { $ProgressPreference = $previousProgressPreference }
    if (Test-Path -LiteralPath $optionFilePath) { Remove-Item -LiteralPath $optionFilePath -Force -ErrorAction SilentlyContinue }
    $databasePassword = $null
    $migrationPassword = $null
    $servicePassword = $null
    Remove-Item -LiteralPath $downloadDirectory -Recurse -Force -ErrorAction SilentlyContinue
}
) {
        try {
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$databaseName' AND pid <> pg_backend_pid();" | Out-Null
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS $databaseName;" | Out-Null
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "DROP ROLE IF EXISTS migration_runner; DROP ROLE IF EXISTS mdgsm_schema_owner;" | Out-Null
        } catch {
            Write-Warning 'Disposable PostgreSQL database cleanup did not complete; the hosted runner VM is temporary.'
        }
    }

    if ($null -eq $previousPgPassword) { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue }
    else { $env:PGPASSWORD = $previousPgPassword }
    if ($null -eq $previousConnectionString) { Remove-Item Env:ConnectionStrings__MDGsmDatabase -ErrorAction SilentlyContinue }
    else { $env:ConnectionStrings__MDGsmDatabase = $previousConnectionString }
    if ($null -eq $previousMigrationLoginRole) { Remove-Item Env:MDGSM_MIGRATION_LOGIN_ROLE -ErrorAction SilentlyContinue }
    else { $env:MDGSM_MIGRATION_LOGIN_ROLE = $previousMigrationLoginRole }
    if ($null -eq $previousMigrationOwnerRole) { Remove-Item Env:MDGSM_MIGRATION_OWNER_ROLE -ErrorAction SilentlyContinue }
    else { $env:MDGSM_MIGRATION_OWNER_ROLE = $previousMigrationOwnerRole }
    if ($null -eq $previousProgressPreference) { Remove-Variable ProgressPreference -ErrorAction SilentlyContinue }
    else { $ProgressPreference = $previousProgressPreference }
    if (Test-Path -LiteralPath $optionFilePath) { Remove-Item -LiteralPath $optionFilePath -Force -ErrorAction SilentlyContinue }
    $databasePassword = $null
    $migrationPassword = $null
    $servicePassword = $null
    Remove-Item -LiteralPath $downloadDirectory -Recurse -Force -ErrorAction SilentlyContinue
}
) { throw 'Disposable database name guard failed.' }
if ($identityDatabaseName -notmatch '^mdgsm_identityaccess_disposable_[0-9]+_[0-9]+
if ($restoreDatabaseName -notmatch '^mdgsm_restore_disposable_[0-9]+_[0-9]+$') { throw 'Restore database name guard failed.' }

# Independent credentials for this isolated hosted-runner instance.
# The EDB installer receives them through a temporary ACL-restricted option file,
# not command-line arguments. The file is deleted immediately after installation.
$databasePassword = 'MdGsmDb' + [Guid]::NewGuid().ToString('N')
$migrationPassword = [Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(32)).ToLowerInvariant()
$servicePassword = 'MdGsmSvc' + [Guid]::NewGuid().ToString('N')
$optionFilePath = Join-Path $downloadDirectory 'postgresql-installer-options.txt'
$previousPgPassword = $env:PGPASSWORD
$previousConnectionString = $env:ConnectionStrings__MDGsmDatabase
$previousMigrationLoginRole = $env:MDGSM_MIGRATION_LOGIN_ROLE
$previousMigrationOwnerRole = $env:MDGSM_MIGRATION_OWNER_ROLE
$previousProgressPreference = $ProgressPreference
$installerProcess = $null
$databaseCreated = $false
$restoreDatabaseCreated = $false
$restoreBackupPath = Join-Path $env:RUNNER_TEMP 'mdgsm-organization-0018-windows.backup'
$psqlPath = Join-Path $installRoot 'bin\psql.exe'
$pgIsReadyPath = Join-Path $installRoot 'bin\pg_isready.exe'
$pgDumpPath = Join-Path $installRoot 'bin\pg_dump.exe'
$pgRestorePath = Join-Path $installRoot 'bin\pg_restore.exe'
$createdbPath = Join-Path $installRoot 'bin\createdb.exe'
$dropdbPath = Join-Path $installRoot 'bin\dropdb.exe'

try {
    New-Item -ItemType Directory -Path $downloadDirectory -Force | Out-Null
    Write-Host 'Downloading the pinned PostgreSQL 18.6-5 Windows installer (four-minute network timeout)...'
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest -Uri $installerUrl -OutFile $installerPath -UseBasicParsing -TimeoutSec 240
    if (-not (Test-Path -LiteralPath $installerPath) -or (Get-Item -LiteralPath $installerPath).Length -lt 100MB) {
        throw 'PostgreSQL installer download is missing or unexpectedly small.'
    }
    $actualSha256 = (Get-FileHash -LiteralPath $installerPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actualSha256 -ne $expectedSha256) {
        throw "PostgreSQL installer SHA-256 mismatch. Expected $expectedSha256; received $actualSha256."
    }

    if (Test-Path -LiteralPath $installRoot) {
        throw "PostgreSQL installation directory already exists on this runner: $installRoot"
    }

    # Create an empty response file, lock down its ACL, and only then write per-run values.
    $file = [System.IO.File]::Create($optionFilePath)
    $file.Dispose()
    $currentUserSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
    $fileAcl = New-Object System.Security.AccessControl.FileSecurity
    $fileAcl.SetOwner($currentUserSid)
    $fileAcl.SetAccessRuleProtection($true, $false)
    $ownerRule = New-Object System.Security.AccessControl.FileSystemAccessRule(
        $currentUserSid,
        [System.Security.AccessControl.FileSystemRights]::FullControl,
        [System.Security.AccessControl.AccessControlType]::Allow
    )
    $fileAcl.AddAccessRule($ownerRule)
    Set-Acl -LiteralPath $optionFilePath -AclObject $fileAcl

    $installerOptions = @(
        'mode=unattended',
        'unattendedmodeui=none',
        'superaccount=postgres',
        "superpassword=$databasePassword",
        'serviceaccount=postgres',
        "servicepassword=$servicePassword",
        "serverport=$port",
        "prefix=$installRoot",
        "datadir=$dataDirectory",
        "servicename=$serviceName",
        'enable-components=server,commandlinetools',
        'enable_acledit=1'
    )
    [System.IO.File]::WriteAllLines($optionFilePath, $installerOptions, [System.Text.Encoding]::ASCII)

    Write-Host 'Installing the verified PostgreSQL 18 server and command-line tools using a protected option file...'
    $installerProcess = Start-Process -FilePath $installerPath -ArgumentList @('--mode', 'unattended', '--unattendedmodeui', 'none', '--optionfile', $optionFilePath) -PassThru -NoNewWindow
    # Do not allow a child installer to occupy the whole workflow job indefinitely.
    # The job timeout is 25 minutes; the installer itself gets at most 15 minutes.
    if (-not $installerProcess.WaitForExit(900000)) {
        try { $installerProcess.Kill($true) } catch { }
        throw 'PostgreSQL Windows installer exceeded its 15-minute process deadline.'
    }
    $installerProcess.Refresh()
    if (Test-Path -LiteralPath $optionFilePath) {
        Remove-Item -LiteralPath $optionFilePath -Force
    }
    if ($installerProcess.ExitCode -ne 0) {
        throw "PostgreSQL installer exited with code $($installerProcess.ExitCode)."
    }
    $installerProcess.Dispose()
    $installerProcess = $null

    $service = Get-Service -Name $serviceName -ErrorAction Stop
    if ($service.Status -ne 'Running') { Start-Service -Name $serviceName }
    $requiredPostgreSqlTools = @($psqlPath, $pgIsReadyPath, $pgDumpPath, $pgRestorePath, $createdbPath, $dropdbPath)
    $missingPostgreSqlTools = @($requiredPostgreSqlTools | Where-Object { -not (Test-Path -LiteralPath $_) })
    if ($missingPostgreSqlTools.Count -gt 0) {
        throw "PostgreSQL 18 command-line tools were not found after installation: $($missingPostgreSqlTools -join ', ')"
    }

    $env:PGPASSWORD = $databasePassword
    $ready = $false
    for ($attempt = 0; $attempt -lt 60; $attempt++) {
        & $pgIsReadyPath -h 127.0.0.1 -p "$port" -U postgres -d postgres | Out-Null
        if ($LASTEXITCODE -eq 0) { $ready = $true; break }
        Start-Sleep -Seconds 2
    }
    if (-not $ready) { throw 'PostgreSQL 18 Windows service did not become ready within 120 seconds.' }

    $version = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -t -A -v ON_ERROR_STOP=1 -c 'SHOW server_version;'
    if ($LASTEXITCODE -ne 0 -or "$version".Trim() -notmatch '^18\.') {
        throw "Expected a PostgreSQL 18 server; received '$version'."
    }
    Write-Host "PostgreSQL server verified: $("$version".Trim())"

    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "CREATE ROLE mdgsm_schema_owner NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the NOLOGIN migration schema-owner role.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "CREATE ROLE migration_runner LOGIN PASSWORD '$migrationPassword' NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the dedicated migration LOGIN.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "GRANT mdgsm_schema_owner TO migration_runner WITH ADMIN FALSE, INHERIT FALSE, SET TRUE;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not register the explicit SET ROLE membership.' }

    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "CREATE DATABASE $databaseName;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the uniquely named disposable PostgreSQL database.' }
    $databaseCreated = $true
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "COMMENT ON DATABASE $databaseName IS 'MDGSM_DISPOSABLE_TEST_DB; PostgreSQL 18 Windows CI';"
    if ($LASTEXITCODE -ne 0) { throw 'Could not apply the disposable database marker.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -c "GRANT CREATE ON DATABASE $databaseName TO mdgsm_schema_owner;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not grant database CREATE to the NOLOGIN schema owner.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -c "GRANT CREATE ON SCHEMA public TO mdgsm_schema_owner;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not grant public-schema CREATE to the NOLOGIN schema owner.' }

    # The migrator authenticates as the dedicated LOGIN and assumes the registered NOLOGIN owner.
    $env:ConnectionStrings__MDGsmDatabase = "Host=127.0.0.1;Port=$port;Database=$databaseName;Username=migration_runner;Password=$migrationPassword;Timeout=15;Command Timeout=120"
    $env:MDGSM_MIGRATION_LOGIN_ROLE = 'migration_runner'
    $env:MDGSM_MIGRATION_OWNER_ROLE = 'mdgsm_schema_owner'
    $migratorProject = Join-Path $PSScriptRoot '..\tools\MDGsm.DbMigrator\MDGsm.DbMigrator.csproj'
    if (-not (Test-Path -LiteralPath $migratorProject)) { throw "Application migrator project not found: $migratorProject" }

    Write-Host 'Executing the application-owned migration runner for the first time...'
    $firstRun = @(& dotnet run --project $migratorProject --configuration Release 2>&1)
    $firstExitCode = $LASTEXITCODE
    $firstRun | ForEach-Object { Write-Host $_ }
    if ($firstExitCode -ne 0 -or (($firstRun -join "`n") -notmatch 'newlyApplied=14')) {
        throw 'The first application migration run did not apply all fourteen registered migrations.'
    }

    Write-Host 'Re-running the application-owned migration runner to verify idempotence and checksum validation...'
    $secondRun = @(& dotnet run --project $migratorProject --configuration Release 2>&1)
    $secondExitCode = $LASTEXITCODE
    $secondRun | ForEach-Object { Write-Host $_ }
    if ($secondExitCode -ne 0 -or (($secondRun -join "`n") -notmatch 'newlyApplied=0')) {
        throw 'The second application migration run was not idempotent.'
    }

    $history = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;"
    if ($LASTEXITCODE -ne 0 -or "$history".Trim() -ne '14|18') { throw "Migration history verification failed: '$history'." }
    $schemaVersion = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(version)::text FROM mdgsm_schema_version;"
    if ($LASTEXITCODE -ne 0 -or "$schemaVersion".Trim() -ne '1|1') { throw "Infrastructure schema version verification failed: '$schemaVersion'." }

    $roleChecks = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT (r.rolcanlogin AND NOT r.rolsuper AND NOT r.rolcreatedb AND NOT r.rolcreaterole AND NOT r.rolreplication AND NOT r.rolbypassrls AND NOT r.rolinherit)::text || '|' || has_database_privilege('migration_runner',current_database(),'CREATE')::text || '|' || has_schema_privilege('migration_runner','public','CREATE')::text || '|' || (SELECT count(*) FROM pg_auth_members m WHERE m.member=r.oid)::text FROM pg_roles r WHERE r.rolname='migration_runner';"
    if ($LASTEXITCODE -ne 0 -or "$roleChecks".Trim() -ne 'true|false|false|1') { throw "Migration LOGIN privilege boundary failed: '$roleChecks'." }

    $databaseMarker = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid, 'pg_database'), '') FROM pg_database WHERE datname=current_database();"
    if ($LASTEXITCODE -ne 0 -or "$databaseMarker" -notmatch 'MDGSM_DISPOSABLE_TEST_DB') {
        throw 'Migration 0018 verification refused a database without the disposable marker.'
    }

    $organizationProof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Organization\PostgreSQL\organization_migration_0018_proof.sql'
    if (-not (Test-Path -LiteralPath $organizationProof)) { throw "Migration 0018 PostgreSQL proof not found: $organizationProof" }
    Write-Host 'Running the bounded Organization Migration 0018 PostgreSQL 18 lifecycle/immutability/retention proof on Windows...'
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $organizationProof
    if ($LASTEXITCODE -ne 0) { throw 'Organization Migration 0018 disposable proof failed on Windows PostgreSQL 18.' }

    Write-Host 'Creating and restoring a PostgreSQL 18 backup to verify Migration 0018 schema and evidence guards on Windows...'
    & $pgDumpPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName --format=custom --file $restoreBackupPath
    if ($LASTEXITCODE -ne 0) { throw 'Windows PostgreSQL 18 Migration 0018 backup failed.' }
    & $createdbPath -h 127.0.0.1 -p "$port" -U postgres $restoreDatabaseName
    if ($LASTEXITCODE -ne 0) { throw 'Windows PostgreSQL 18 disposable restore database creation failed.' }
    $restoreDatabaseCreated = $true
    & $pgRestorePath -h 127.0.0.1 -p "$port" -U postgres --exit-on-error --dbname $restoreDatabaseName $restoreBackupPath
    if ($LASTEXITCODE -ne 0) { throw 'Windows PostgreSQL 18 Migration 0018 backup restore failed.' }

    $restoredHistory = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $restoreDatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;"
    if ($LASTEXITCODE -ne 0 -or "$restoredHistory".Trim() -ne '14|18') { throw "Windows restored migration history failed: '$restoredHistory'." }
    $restoredOrganizationTables = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $restoreDatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM information_schema.tables WHERE table_schema='organization' AND table_type='BASE TABLE';"
    if ($LASTEXITCODE -ne 0 -or "$restoredOrganizationTables".Trim() -ne '11') { throw "Windows restored Organization table count failed: '$restoredOrganizationTables'." }
    $restoredOrganizationGuards = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $restoreDatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pg_trigger WHERE NOT tgisinternal AND tgname IN ('tr_organization_history_immutable','tr_organization_legal_hold_decision_insert','tr_organization_retention_trigger_immutable');"
    if ($LASTEXITCODE -ne 0 -or "$restoredOrganizationGuards".Trim() -ne '3') { throw "Windows restored Organization immutability trigger count failed: '$restoredOrganizationGuards'." }
    & $dropdbPath -h 127.0.0.1 -p "$port" -U postgres --if-exists $restoreDatabaseName
    if ($LASTEXITCODE -ne 0) { throw 'Windows PostgreSQL 18 disposable restore database cleanup failed.' }
    $restoreDatabaseCreated = $false
    Remove-Item -LiteralPath $restoreBackupPath -Force -ErrorAction SilentlyContinue

    Write-Host 'Running the seeded Migration 0016 archive parity/immutability integration proof on Windows...'
    $testsProject = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\MDGsm.Domain.Tests.csproj'
    if (-not (Test-Path -LiteralPath $testsProject)) { throw "Domain test project not found: $testsProject" }
    & dotnet restore $testsProject
    if ($LASTEXITCODE -ne 0) { throw 'Could not restore the integration test project on Windows.' }
    & dotnet test $testsProject --configuration Release --no-restore --filter "FullyQualifiedName~PersonsFinancialFieldArchiveMigrationTests" --logger "console;verbosity=normal"
    if ($LASTEXITCODE -ne 0) { throw 'Seeded Migration 0016 archive integration proof failed on Windows PostgreSQL 18.' }

    # Adapter integration tests run only against this marked, uniquely named CI database.
    # No production database, login, credential or host registration is involved.
    $env:ConnectionStrings__MDGsmDatabase = "Host=127.0.0.1;Port=$port;Database=$databaseName;Username=postgres;Password=$databasePassword;Timeout=15;Command Timeout=120"
    Write-Host 'Running Organization shared-transaction, History, Legal Hold and Retention adapter proofs on Windows PostgreSQL 18...'
    & dotnet test $testsProject --configuration Release --no-restore --filter "FullyQualifiedName~PostgresOrganizationAdaptersIntegrationTests" --logger "console;verbosity=normal"
    if ($LASTEXITCODE -ne 0) { throw 'Organization PostgreSQL adapter integration proof failed on Windows PostgreSQL 18.' }

    Write-Host 'PASS: PostgreSQL 18 on Windows, Migration 0018 schema/lifecycle/immutability proof, checksum history, idempotent rerun, backup/restore and Migration 0016 seeded archive test and Organization adapters.' -ForegroundColor Green
}
finally {
    if ($null -ne $installerProcess) {
        try {
            if (-not $installerProcess.HasExited) { $installerProcess.Kill($true) }
        } catch { }
        try { $installerProcess.Dispose() } catch { }
    }
    if ($restoreDatabaseCreated -and (Test-Path -LiteralPath $dropdbPath) -and $restoreDatabaseName -match '^mdgsm_restore_disposable_[0-9]+_[0-9]+$') {
        try {
            & $dropdbPath -h 127.0.0.1 -p "$port" -U postgres --if-exists $restoreDatabaseName | Out-Null
        } catch { }
    }
    if (Test-Path -LiteralPath $restoreBackupPath) {
        Remove-Item -LiteralPath $restoreBackupPath -Force -ErrorAction SilentlyContinue
    }

    if ($databaseCreated -and (Test-Path -LiteralPath $psqlPath) -and $databaseName -match '^mdgsm_ci_disposable_[0-9]+_[0-9]+$') {
        try {
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$databaseName' AND pid <> pg_backend_pid();" | Out-Null
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS $databaseName;" | Out-Null
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "DROP ROLE IF EXISTS migration_runner; DROP ROLE IF EXISTS mdgsm_schema_owner;" | Out-Null
        } catch {
            Write-Warning 'Disposable PostgreSQL database cleanup did not complete; the hosted runner VM is temporary.'
        }
    }

    if ($null -eq $previousPgPassword) { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue }
    else { $env:PGPASSWORD = $previousPgPassword }
    if ($null -eq $previousConnectionString) { Remove-Item Env:ConnectionStrings__MDGsmDatabase -ErrorAction SilentlyContinue }
    else { $env:ConnectionStrings__MDGsmDatabase = $previousConnectionString }
    if ($null -eq $previousMigrationLoginRole) { Remove-Item Env:MDGSM_MIGRATION_LOGIN_ROLE -ErrorAction SilentlyContinue }
    else { $env:MDGSM_MIGRATION_LOGIN_ROLE = $previousMigrationLoginRole }
    if ($null -eq $previousMigrationOwnerRole) { Remove-Item Env:MDGSM_MIGRATION_OWNER_ROLE -ErrorAction SilentlyContinue }
    else { $env:MDGSM_MIGRATION_OWNER_ROLE = $previousMigrationOwnerRole }
    if ($null -eq $previousProgressPreference) { Remove-Variable ProgressPreference -ErrorAction SilentlyContinue }
    else { $ProgressPreference = $previousProgressPreference }
    if (Test-Path -LiteralPath $optionFilePath) { Remove-Item -LiteralPath $optionFilePath -Force -ErrorAction SilentlyContinue }
    $databasePassword = $null
    $migrationPassword = $null
    $servicePassword = $null
    Remove-Item -LiteralPath $downloadDirectory -Recurse -Force -ErrorAction SilentlyContinue
}
) { throw 'IdentityAccess database name guard failed.' }
if ($restoreDatabaseName -notmatch '^mdgsm_restore_disposable_[0-9]+_[0-9]+$') { throw 'Restore database name guard failed.' }

# Independent credentials for this isolated hosted-runner instance.
# The EDB installer receives them through a temporary ACL-restricted option file,
# not command-line arguments. The file is deleted immediately after installation.
$databasePassword = 'MdGsmDb' + [Guid]::NewGuid().ToString('N')
$migrationPassword = [Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(32)).ToLowerInvariant()
$servicePassword = 'MdGsmSvc' + [Guid]::NewGuid().ToString('N')
$optionFilePath = Join-Path $downloadDirectory 'postgresql-installer-options.txt'
$previousPgPassword = $env:PGPASSWORD
$previousConnectionString = $env:ConnectionStrings__MDGsmDatabase
$previousMigrationLoginRole = $env:MDGSM_MIGRATION_LOGIN_ROLE
$previousMigrationOwnerRole = $env:MDGSM_MIGRATION_OWNER_ROLE
$previousProgressPreference = $ProgressPreference
$installerProcess = $null
$databaseCreated = $false
$restoreDatabaseCreated = $false
$restoreBackupPath = Join-Path $env:RUNNER_TEMP 'mdgsm-organization-0018-windows.backup'
$psqlPath = Join-Path $installRoot 'bin\psql.exe'
$pgIsReadyPath = Join-Path $installRoot 'bin\pg_isready.exe'
$pgDumpPath = Join-Path $installRoot 'bin\pg_dump.exe'
$pgRestorePath = Join-Path $installRoot 'bin\pg_restore.exe'
$createdbPath = Join-Path $installRoot 'bin\createdb.exe'
$dropdbPath = Join-Path $installRoot 'bin\dropdb.exe'

try {
    New-Item -ItemType Directory -Path $downloadDirectory -Force | Out-Null
    Write-Host 'Downloading the pinned PostgreSQL 18.6-5 Windows installer (four-minute network timeout)...'
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest -Uri $installerUrl -OutFile $installerPath -UseBasicParsing -TimeoutSec 240
    if (-not (Test-Path -LiteralPath $installerPath) -or (Get-Item -LiteralPath $installerPath).Length -lt 100MB) {
        throw 'PostgreSQL installer download is missing or unexpectedly small.'
    }
    $actualSha256 = (Get-FileHash -LiteralPath $installerPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actualSha256 -ne $expectedSha256) {
        throw "PostgreSQL installer SHA-256 mismatch. Expected $expectedSha256; received $actualSha256."
    }

    if (Test-Path -LiteralPath $installRoot) {
        throw "PostgreSQL installation directory already exists on this runner: $installRoot"
    }

    # Create an empty response file, lock down its ACL, and only then write per-run values.
    $file = [System.IO.File]::Create($optionFilePath)
    $file.Dispose()
    $currentUserSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
    $fileAcl = New-Object System.Security.AccessControl.FileSecurity
    $fileAcl.SetOwner($currentUserSid)
    $fileAcl.SetAccessRuleProtection($true, $false)
    $ownerRule = New-Object System.Security.AccessControl.FileSystemAccessRule(
        $currentUserSid,
        [System.Security.AccessControl.FileSystemRights]::FullControl,
        [System.Security.AccessControl.AccessControlType]::Allow
    )
    $fileAcl.AddAccessRule($ownerRule)
    Set-Acl -LiteralPath $optionFilePath -AclObject $fileAcl

    $installerOptions = @(
        'mode=unattended',
        'unattendedmodeui=none',
        'superaccount=postgres',
        "superpassword=$databasePassword",
        'serviceaccount=postgres',
        "servicepassword=$servicePassword",
        "serverport=$port",
        "prefix=$installRoot",
        "datadir=$dataDirectory",
        "servicename=$serviceName",
        'enable-components=server,commandlinetools',
        'enable_acledit=1'
    )
    [System.IO.File]::WriteAllLines($optionFilePath, $installerOptions, [System.Text.Encoding]::ASCII)

    Write-Host 'Installing the verified PostgreSQL 18 server and command-line tools using a protected option file...'
    $installerProcess = Start-Process -FilePath $installerPath -ArgumentList @('--mode', 'unattended', '--unattendedmodeui', 'none', '--optionfile', $optionFilePath) -PassThru -NoNewWindow
    # Do not allow a child installer to occupy the whole workflow job indefinitely.
    # The job timeout is 25 minutes; the installer itself gets at most 15 minutes.
    if (-not $installerProcess.WaitForExit(900000)) {
        try { $installerProcess.Kill($true) } catch { }
        throw 'PostgreSQL Windows installer exceeded its 15-minute process deadline.'
    }
    $installerProcess.Refresh()
    if (Test-Path -LiteralPath $optionFilePath) {
        Remove-Item -LiteralPath $optionFilePath -Force
    }
    if ($installerProcess.ExitCode -ne 0) {
        throw "PostgreSQL installer exited with code $($installerProcess.ExitCode)."
    }
    $installerProcess.Dispose()
    $installerProcess = $null

    $service = Get-Service -Name $serviceName -ErrorAction Stop
    if ($service.Status -ne 'Running') { Start-Service -Name $serviceName }
    $requiredPostgreSqlTools = @($psqlPath, $pgIsReadyPath, $pgDumpPath, $pgRestorePath, $createdbPath, $dropdbPath)
    $missingPostgreSqlTools = @($requiredPostgreSqlTools | Where-Object { -not (Test-Path -LiteralPath $_) })
    if ($missingPostgreSqlTools.Count -gt 0) {
        throw "PostgreSQL 18 command-line tools were not found after installation: $($missingPostgreSqlTools -join ', ')"
    }

    $env:PGPASSWORD = $databasePassword
    $ready = $false
    for ($attempt = 0; $attempt -lt 60; $attempt++) {
        & $pgIsReadyPath -h 127.0.0.1 -p "$port" -U postgres -d postgres | Out-Null
        if ($LASTEXITCODE -eq 0) { $ready = $true; break }
        Start-Sleep -Seconds 2
    }
    if (-not $ready) { throw 'PostgreSQL 18 Windows service did not become ready within 120 seconds.' }

    $version = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -t -A -v ON_ERROR_STOP=1 -c 'SHOW server_version;'
    if ($LASTEXITCODE -ne 0 -or "$version".Trim() -notmatch '^18\.') {
        throw "Expected a PostgreSQL 18 server; received '$version'."
    }
    Write-Host "PostgreSQL server verified: $("$version".Trim())"

    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "CREATE ROLE mdgsm_schema_owner NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the NOLOGIN migration schema-owner role.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "CREATE ROLE migration_runner LOGIN PASSWORD '$migrationPassword' NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the dedicated migration LOGIN.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "GRANT mdgsm_schema_owner TO migration_runner WITH ADMIN FALSE, INHERIT FALSE, SET TRUE;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not register the explicit SET ROLE membership.' }

    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "CREATE DATABASE $databaseName;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the uniquely named disposable PostgreSQL database.' }
    $databaseCreated = $true
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "COMMENT ON DATABASE $databaseName IS 'MDGSM_DISPOSABLE_TEST_DB; PostgreSQL 18 Windows CI';"
    if ($LASTEXITCODE -ne 0) { throw 'Could not apply the disposable database marker.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -c "GRANT CREATE ON DATABASE $databaseName TO mdgsm_schema_owner;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not grant database CREATE to the NOLOGIN schema owner.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -c "GRANT CREATE ON SCHEMA public TO mdgsm_schema_owner;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not grant public-schema CREATE to the NOLOGIN schema owner.' }

    # The migrator authenticates as the dedicated LOGIN and assumes the registered NOLOGIN owner.
    $env:ConnectionStrings__MDGsmDatabase = "Host=127.0.0.1;Port=$port;Database=$databaseName;Username=migration_runner;Password=$migrationPassword;Timeout=15;Command Timeout=120"
    $env:MDGSM_MIGRATION_LOGIN_ROLE = 'migration_runner'
    $env:MDGSM_MIGRATION_OWNER_ROLE = 'mdgsm_schema_owner'
    $migratorProject = Join-Path $PSScriptRoot '..\tools\MDGsm.DbMigrator\MDGsm.DbMigrator.csproj'
    if (-not (Test-Path -LiteralPath $migratorProject)) { throw "Application migrator project not found: $migratorProject" }

    Write-Host 'Executing the application-owned migration runner for the first time...'
    $firstRun = @(& dotnet run --project $migratorProject --configuration Release 2>&1)
    $firstExitCode = $LASTEXITCODE
    $firstRun | ForEach-Object { Write-Host $_ }
    if ($firstExitCode -ne 0 -or (($firstRun -join "`n") -notmatch 'newlyApplied=14')) {
        throw 'The first application migration run did not apply all fourteen registered migrations.'
    }

    Write-Host 'Re-running the application-owned migration runner to verify idempotence and checksum validation...'
    $secondRun = @(& dotnet run --project $migratorProject --configuration Release 2>&1)
    $secondExitCode = $LASTEXITCODE
    $secondRun | ForEach-Object { Write-Host $_ }
    if ($secondExitCode -ne 0 -or (($secondRun -join "`n") -notmatch 'newlyApplied=0')) {
        throw 'The second application migration run was not idempotent.'
    }

    $history = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;"
    if ($LASTEXITCODE -ne 0 -or "$history".Trim() -ne '14|18') { throw "Migration history verification failed: '$history'." }
    $schemaVersion = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(version)::text FROM mdgsm_schema_version;"
    if ($LASTEXITCODE -ne 0 -or "$schemaVersion".Trim() -ne '1|1') { throw "Infrastructure schema version verification failed: '$schemaVersion'." }

    $roleChecks = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT (r.rolcanlogin AND NOT r.rolsuper AND NOT r.rolcreatedb AND NOT r.rolcreaterole AND NOT r.rolreplication AND NOT r.rolbypassrls AND NOT r.rolinherit)::text || '|' || has_database_privilege('migration_runner',current_database(),'CREATE')::text || '|' || has_schema_privilege('migration_runner','public','CREATE')::text || '|' || (SELECT count(*) FROM pg_auth_members m WHERE m.member=r.oid)::text FROM pg_roles r WHERE r.rolname='migration_runner';"
    if ($LASTEXITCODE -ne 0 -or "$roleChecks".Trim() -ne 'true|false|false|1') { throw "Migration LOGIN privilege boundary failed: '$roleChecks'." }

    $databaseMarker = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid, 'pg_database'), '') FROM pg_database WHERE datname=current_database();"
    if ($LASTEXITCODE -ne 0 -or "$databaseMarker" -notmatch 'MDGSM_DISPOSABLE_TEST_DB') {
        throw 'Migration 0018 verification refused a database without the disposable marker.'
    }

    $organizationProof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Organization\PostgreSQL\organization_migration_0018_proof.sql'
    if (-not (Test-Path -LiteralPath $organizationProof)) { throw "Migration 0018 PostgreSQL proof not found: $organizationProof" }
    Write-Host 'Running the bounded Organization Migration 0018 PostgreSQL 18 lifecycle/immutability/retention proof on Windows...'
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $organizationProof
    if ($LASTEXITCODE -ne 0) { throw 'Organization Migration 0018 disposable proof failed on Windows PostgreSQL 18.' }

    Write-Host 'Creating and restoring a PostgreSQL 18 backup to verify Migration 0018 schema and evidence guards on Windows...'
    & $pgDumpPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName --format=custom --file $restoreBackupPath
    if ($LASTEXITCODE -ne 0) { throw 'Windows PostgreSQL 18 Migration 0018 backup failed.' }
    & $createdbPath -h 127.0.0.1 -p "$port" -U postgres $restoreDatabaseName
    if ($LASTEXITCODE -ne 0) { throw 'Windows PostgreSQL 18 disposable restore database creation failed.' }
    $restoreDatabaseCreated = $true
    & $pgRestorePath -h 127.0.0.1 -p "$port" -U postgres --exit-on-error --dbname $restoreDatabaseName $restoreBackupPath
    if ($LASTEXITCODE -ne 0) { throw 'Windows PostgreSQL 18 Migration 0018 backup restore failed.' }

    $restoredHistory = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $restoreDatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;"
    if ($LASTEXITCODE -ne 0 -or "$restoredHistory".Trim() -ne '14|18') { throw "Windows restored migration history failed: '$restoredHistory'." }
    $restoredOrganizationTables = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $restoreDatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM information_schema.tables WHERE table_schema='organization' AND table_type='BASE TABLE';"
    if ($LASTEXITCODE -ne 0 -or "$restoredOrganizationTables".Trim() -ne '11') { throw "Windows restored Organization table count failed: '$restoredOrganizationTables'." }
    $restoredOrganizationGuards = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $restoreDatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pg_trigger WHERE NOT tgisinternal AND tgname IN ('tr_organization_history_immutable','tr_organization_legal_hold_decision_insert','tr_organization_retention_trigger_immutable');"
    if ($LASTEXITCODE -ne 0 -or "$restoredOrganizationGuards".Trim() -ne '3') { throw "Windows restored Organization immutability trigger count failed: '$restoredOrganizationGuards'." }
    & $dropdbPath -h 127.0.0.1 -p "$port" -U postgres --if-exists $restoreDatabaseName
    if ($LASTEXITCODE -ne 0) { throw 'Windows PostgreSQL 18 disposable restore database cleanup failed.' }
    $restoreDatabaseCreated = $false
    Remove-Item -LiteralPath $restoreBackupPath -Force -ErrorAction SilentlyContinue

    Write-Host 'Running the seeded Migration 0016 archive parity/immutability integration proof on Windows...'
    $testsProject = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\MDGsm.Domain.Tests.csproj'
    if (-not (Test-Path -LiteralPath $testsProject)) { throw "Domain test project not found: $testsProject" }
    & dotnet restore $testsProject
    if ($LASTEXITCODE -ne 0) { throw 'Could not restore the integration test project on Windows.' }
    & dotnet test $testsProject --configuration Release --no-restore --filter "FullyQualifiedName~PersonsFinancialFieldArchiveMigrationTests" --logger "console;verbosity=normal"
    if ($LASTEXITCODE -ne 0) { throw 'Seeded Migration 0016 archive integration proof failed on Windows PostgreSQL 18.' }

    # Adapter integration tests run only against this marked, uniquely named CI database.
    # No production database, login, credential or host registration is involved.
    $env:ConnectionStrings__MDGsmDatabase = "Host=127.0.0.1;Port=$port;Database=$databaseName;Username=postgres;Password=$databasePassword;Timeout=15;Command Timeout=120"
    Write-Host 'Running Organization shared-transaction, History, Legal Hold and Retention adapter proofs on Windows PostgreSQL 18...'
    & dotnet test $testsProject --configuration Release --no-restore --filter "FullyQualifiedName~PostgresOrganizationAdaptersIntegrationTests" --logger "console;verbosity=normal"
    if ($LASTEXITCODE -ne 0) { throw 'Organization PostgreSQL adapter integration proof failed on Windows PostgreSQL 18.' }

    Write-Host 'PASS: PostgreSQL 18 on Windows, Migration 0018 schema/lifecycle/immutability proof, checksum history, idempotent rerun, backup/restore and Migration 0016 seeded archive test and Organization adapters.' -ForegroundColor Green
}
finally {
    if ($null -ne $installerProcess) {
        try {
            if (-not $installerProcess.HasExited) { $installerProcess.Kill($true) }
        } catch { }
        try { $installerProcess.Dispose() } catch { }
    }
    if ($restoreDatabaseCreated -and (Test-Path -LiteralPath $dropdbPath) -and $restoreDatabaseName -match '^mdgsm_restore_disposable_[0-9]+_[0-9]+$') {
        try {
            & $dropdbPath -h 127.0.0.1 -p "$port" -U postgres --if-exists $restoreDatabaseName | Out-Null
        } catch { }
    }
    if (Test-Path -LiteralPath $restoreBackupPath) {
        Remove-Item -LiteralPath $restoreBackupPath -Force -ErrorAction SilentlyContinue
    }

    if ($databaseCreated -and (Test-Path -LiteralPath $psqlPath) -and $databaseName -match '^mdgsm_ci_disposable_[0-9]+_[0-9]+$') {
        try {
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$databaseName' AND pid <> pg_backend_pid();" | Out-Null
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS $databaseName;" | Out-Null
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "DROP ROLE IF EXISTS migration_runner; DROP ROLE IF EXISTS mdgsm_schema_owner;" | Out-Null
        } catch {
            Write-Warning 'Disposable PostgreSQL database cleanup did not complete; the hosted runner VM is temporary.'
        }
    }

    if ($null -eq $previousPgPassword) { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue }
    else { $env:PGPASSWORD = $previousPgPassword }
    if ($null -eq $previousConnectionString) { Remove-Item Env:ConnectionStrings__MDGsmDatabase -ErrorAction SilentlyContinue }
    else { $env:ConnectionStrings__MDGsmDatabase = $previousConnectionString }
    if ($null -eq $previousMigrationLoginRole) { Remove-Item Env:MDGSM_MIGRATION_LOGIN_ROLE -ErrorAction SilentlyContinue }
    else { $env:MDGSM_MIGRATION_LOGIN_ROLE = $previousMigrationLoginRole }
    if ($null -eq $previousMigrationOwnerRole) { Remove-Item Env:MDGSM_MIGRATION_OWNER_ROLE -ErrorAction SilentlyContinue }
    else { $env:MDGSM_MIGRATION_OWNER_ROLE = $previousMigrationOwnerRole }
    if ($null -eq $previousProgressPreference) { Remove-Variable ProgressPreference -ErrorAction SilentlyContinue }
    else { $ProgressPreference = $previousProgressPreference }
    if (Test-Path -LiteralPath $optionFilePath) { Remove-Item -LiteralPath $optionFilePath -Force -ErrorAction SilentlyContinue }
    $databasePassword = $null
    $migrationPassword = $null
    $servicePassword = $null
    Remove-Item -LiteralPath $downloadDirectory -Recurse -Force -ErrorAction SilentlyContinue
}
