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
$auditDatabaseName = "mdgsm_identityaccess_disposable_{0}_{1}" -f $runId, $runAttempt
if ($databaseName -notmatch '^mdgsm_ci_disposable_[0-9]+_[0-9]+$') { throw 'Disposable database name guard failed.' }
if ($auditDatabaseName -notmatch '^mdgsm_identityaccess_disposable_[0-9]+_[0-9]+$') { throw 'AuditSecurity disposable database name guard failed.' }

# Independent credentials for this isolated hosted-runner instance.
# The EDB installer receives them through a temporary ACL-restricted option file,
# not command-line arguments. The file is deleted immediately after installation.
$databasePassword = 'MdGsmDb' + [Guid]::NewGuid().ToString('N')
$migrationPassword = [Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(32)).ToLowerInvariant()
$servicePassword = 'MdGsmSvc' + [Guid]::NewGuid().ToString('N')
$optionFilePath = Join-Path $downloadDirectory 'postgresql-installer-options.txt'
$previousPgPassword = $env:PGPASSWORD
$previousConnectionString = $env:ConnectionStrings__MDGsmDatabase
$previousAuditConnectionString = $env:IdentityAccessTestConnectionString
$previousFirstRunAclConnectionString = $env:MDGSM_FIRST_RUN_ACL_CONNECTION_STRING
$previousAccountingTestConnectionString = $env:MDGSM_ACCOUNTING_TEST_CONNECTION_STRING
$previousMigrationLoginRole = $env:MDGSM_MIGRATION_LOGIN_ROLE
$previousMigrationOwnerRole = $env:MDGSM_MIGRATION_OWNER_ROLE
$databaseCreated = $false
$auditDatabaseCreated = $false
$psqlPath = Join-Path $installRoot 'bin\psql.exe'
$pgIsReadyPath = Join-Path $installRoot 'bin\pg_isready.exe'

try {
    New-Item -ItemType Directory -Path $downloadDirectory -Force | Out-Null
    Write-Host 'Downloading the pinned PostgreSQL 18.6-5 Windows installer...'
    Invoke-WebRequest -Uri $installerUrl -OutFile $installerPath -UseBasicParsing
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
    $installerProcess = Start-Process -FilePath $installerPath -ArgumentList @('--mode', 'unattended', '--unattendedmodeui', 'none', '--optionfile', $optionFilePath) -Wait -PassThru -NoNewWindow
    if (Test-Path -LiteralPath $optionFilePath) {
        Remove-Item -LiteralPath $optionFilePath -Force
    }
    if ($installerProcess.ExitCode -ne 0) {
        throw "PostgreSQL installer exited with code $($installerProcess.ExitCode)."
    }

    $service = Get-Service -Name $serviceName -ErrorAction Stop
    if ($service.Status -ne 'Running') { Start-Service -Name $serviceName }
    if (-not (Test-Path -LiteralPath $psqlPath) -or -not (Test-Path -LiteralPath $pgIsReadyPath)) {
        throw 'PostgreSQL 18 command-line tools were not found after installation.'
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
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "COMMENT ON DATABASE $databaseName IS 'MDGSM_DISPOSABLE_TEST_DB;windows-postgresql18-migration;$runId;$runAttempt';"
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
    if ($firstExitCode -ne 0 -or (($firstRun -join "`n") -notmatch 'newlyApplied=55')) {
        throw 'The first application migration run did not apply all fifty-five registered migrations.'
    }

    Write-Host 'Re-running the application-owned migration runner to verify idempotence and checksum validation...'
    $secondRun = @(& dotnet run --project $migratorProject --configuration Release 2>&1)
    $secondExitCode = $LASTEXITCODE
    $secondRun | ForEach-Object { Write-Host $_ }
    if ($secondExitCode -ne 0 -or (($secondRun -join "`n") -notmatch 'newlyApplied=0')) {
        throw 'The second application migration run was not idempotent.'
    }

    $history = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;"
    if ($LASTEXITCODE -ne 0 -or "$history".Trim() -ne '55|65') { throw "Migration history verification failed: '$history'." }
    Write-Host 'Running the Migration 0009 initial FiscalPeriod and durable receipt PostgreSQL proof on Windows...'
    $fiscalPeriodProof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\initial-fiscal-period-0009-proof.sql'
    if (-not (Test-Path -LiteralPath $fiscalPeriodProof)) { throw "Migration 0009 proof file not found: $fiscalPeriodProof" }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $fiscalPeriodProof
    if ($LASTEXITCODE -ne 0) { throw 'Migration 0009 initial FiscalPeriod/receipt proof failed on Windows PostgreSQL 18.' }

    $schemaVersion = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(version)::text FROM mdgsm_schema_version;"
    if ($LASTEXITCODE -ne 0 -or "$schemaVersion".Trim() -ne '1|1') { throw "Infrastructure schema version verification failed: '$schemaVersion'." }

    $roleChecks = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT (r.rolcanlogin AND NOT r.rolsuper AND NOT r.rolcreatedb AND NOT r.rolcreaterole AND NOT r.rolreplication AND NOT r.rolbypassrls AND NOT r.rolinherit)::text || '|' || has_database_privilege('migration_runner',current_database(),'CREATE')::text || '|' || has_schema_privilege('migration_runner','public','CREATE')::text || '|' || (SELECT count(*) FROM pg_auth_members m WHERE m.member=r.oid)::text FROM pg_roles r WHERE r.rolname='migration_runner';"
    if ($LASTEXITCODE -ne 0 -or "$roleChecks".Trim() -ne 'true|false|false|1') { throw "Migration LOGIN privilege boundary failed: '$roleChecks'." }

    Write-Host 'Running the seeded Migration 0016 archive parity/immutability integration proof on Windows...'
    $testsProject = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\MDGsm.Domain.Tests.csproj'
    if (-not (Test-Path -LiteralPath $testsProject)) { throw "Domain test project not found: $testsProject" }
    & dotnet restore $testsProject
    if ($LASTEXITCODE -ne 0) { throw 'Could not restore the integration test project on Windows.' }
    & dotnet test $testsProject --configuration Release --no-restore --filter "FullyQualifiedName~PersonsFinancialFieldArchiveMigrationTests" --logger "console;verbosity=normal"
    if ($LASTEXITCODE -ne 0) { throw 'Seeded Migration 0016 archive integration proof failed on Windows PostgreSQL 18.' }

    Write-Host 'Applying least-privilege IdentityAccess, Organization and Accounting first-run runtime grants on Windows PostgreSQL 18...'
    $identityGrantsPath = Join-Path $PSScriptRoot '..\database\operations\identityaccess-runtime-role-grants.sql'
    $organizationGrantsPath = Join-Path $PSScriptRoot '..\database\operations\organization-first-run-runtime-role-grants.sql'
    $accountingGrantsPath = Join-Path $PSScriptRoot '..\database\operations\accounting-first-run-runtime-role-grants.sql'
    foreach ($grantFile in @($identityGrantsPath, $organizationGrantsPath, $accountingGrantsPath)) {
        if (-not (Test-Path -LiteralPath $grantFile)) { throw "Runtime grant script not found: $grantFile" }
        & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $grantFile
        if ($LASTEXITCODE -ne 0) { throw "Runtime least-privilege grant script failed: $grantFile" }
    }

    $runtimeGrantProof = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT (has_schema_privilege('mdgsm_runtime','identity','USAGE') AND has_schema_privilege('mdgsm_runtime','organization','USAGE') AND has_schema_privilege('mdgsm_runtime','accounting','USAGE') AND NOT has_schema_privilege('mdgsm_runtime','organization','CREATE') AND NOT has_schema_privilege('mdgsm_runtime','accounting','CREATE') AND NOT has_schema_privilege('mdgsm_runtime','identity','CREATE') AND has_table_privilege('mdgsm_runtime','organization.audit_outbox_events','SELECT') AND has_table_privilege('mdgsm_runtime','organization.audit_outbox_events','INSERT') AND NOT has_table_privilege('mdgsm_runtime','organization.audit_outbox_events','UPDATE') AND has_table_privilege('mdgsm_runtime','accounting.fiscal_periods','SELECT') AND has_table_privilege('mdgsm_runtime','accounting.fiscal_periods','INSERT') AND NOT has_table_privilege('mdgsm_runtime','accounting.fiscal_periods','UPDATE') AND has_table_privilege('mdgsm_runtime','identity.accounts','SELECT') AND NOT has_table_privilege('mdgsm_runtime','identity.accounts','INSERT'))::text;"
    if ($LASTEXITCODE -ne 0 -or "$runtimeGrantProof".Trim() -ne 'true') { throw 'IdentityAccess/Organization/Accounting Runtime ACL proof failed on Windows PostgreSQL 18.' }

    # Resolve Python before the first static validator invocation; the later assignment
    # belongs to the legacy Accounting validation block and was too late for Migration 0063.
    $pythonPath = (Get-Command python -ErrorAction Stop).Source
    Write-Host 'Running Accounting COA Migration 0063 exact NOT_APPLICABLE evidence guard and PostgreSQL 18 proof on Windows...'
    $accountingCoa0063Validator = Join-Path $PSScriptRoot 'ci\validate_accounting_coa_not_applicable_evidence_0063.py'
    $accountingCoa0063Checksum = Join-Path $PSScriptRoot 'ci\Test-AccountingCoa0063Checksum.ps1'
    $accountingCoa0063Proof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\coa-not-applicable-evidence-0063-proof.sql'
    foreach ($requiredFile in @($accountingCoa0063Validator,$accountingCoa0063Checksum,$accountingCoa0063Proof)) {
        if (-not (Test-Path -LiteralPath $requiredFile)) { throw "Accounting COA Migration 0063 proof file not found: $requiredFile" }
    }
    & $pythonPath $accountingCoa0063Validator --repo-root (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0063 static/source-lineage validation failed on Windows.' }
    & $accountingCoa0063Checksum -PsqlPath $psqlPath -Port $port -DatabaseName $databaseName -MigratorProject $migratorProject
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0063 PostgreSQL 18 exact N/A evidence/replay/changed-checksum proof failed on Windows.' }

    Write-Host 'Running Accounting COA Migration 0064 exact Owner-decision field binding and AccountClass vocabulary proof on Windows PostgreSQL 18...'
    $accountingCoa0064Validator = Join-Path $PSScriptRoot 'ci\validate_accounting_coa_owner_decision_field_bindings_0064.py'
    $accountingCoa0064Checksum = Join-Path $PSScriptRoot 'ci\Test-AccountingCoa0064Checksum.ps1'
    $accountingCoa0064Proof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\coa-owner-decision-field-bindings-0064-proof.sql'
    foreach ($requiredFile in @($accountingCoa0064Validator,$accountingCoa0064Checksum,$accountingCoa0064Proof)) {
        if (-not (Test-Path -LiteralPath $requiredFile)) { throw "Accounting COA Migration 0064 proof file not found: $requiredFile" }
    }
    & $pythonPath $accountingCoa0064Validator --repo-root (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0064 static/source-lineage validation failed on Windows.' }
    & $accountingCoa0064Checksum -PsqlPath $psqlPath -Port $port -DatabaseName $databaseName -MigratorProject $migratorProject
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0064 PostgreSQL 18 exact field-binding/replay/changed-checksum proof failed on Windows.' }

    $chartOfAccountsRuntimeProof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\chart-of-accounts-runtime-read-privileges-0052-proof.sql'
    if (-not (Test-Path -LiteralPath $chartOfAccountsRuntimeProof)) { throw "Chart of Accounts runtime read proof was not found: $chartOfAccountsRuntimeProof" }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $chartOfAccountsRuntimeProof
    if ($LASTEXITCODE -ne 0) { throw 'Chart of Accounts runtime read-only ACL proof failed on Windows PostgreSQL 18.' }

    Write-Host 'Running Accounting COA Migration 0058 effective-access EXECUTE-only Runtime proof on Windows PostgreSQL 18...'
    $chartOfAccountsEffectiveAccess0058Proof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\chart-of-accounts-effective-access-0058-proof.sql'
    if (-not (Test-Path -LiteralPath $chartOfAccountsEffectiveAccess0058Proof)) { throw "Accounting COA Migration 0058 proof was not found: $chartOfAccountsEffectiveAccess0058Proof" }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $chartOfAccountsEffectiveAccess0058Proof
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0058 effective-access Runtime proof failed on Windows PostgreSQL 18.' }

    Write-Host 'Running IdentityAccess Migration 0033 owner-managed account and permission PostgreSQL proof on Windows...'
    $identityAccessPermissionProof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\IdentityAccess\PostgreSQL\identityaccess-migration-0033-proof.sql'
    if (-not (Test-Path -LiteralPath $identityAccessPermissionProof)) { throw "IdentityAccess Migration 0033 proof file was not found: $identityAccessPermissionProof" }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $identityAccessPermissionProof
    if ($LASTEXITCODE -ne 0) { throw 'IdentityAccess Migration 0033 owner administration and permission PostgreSQL proof failed on Windows PostgreSQL 18.' }

    Write-Host 'Running IdentityAccess Migration 0034 offline Owner recovery key, Support signature binding, replay, session and ACL PostgreSQL proof on Windows...'
    $ownerRecoveryProof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\IdentityAccess\PostgreSQL\identityaccess-migration-0034-proof.sql'
    if (-not (Test-Path -LiteralPath $ownerRecoveryProof)) { throw "IdentityAccess Migration 0034 proof file was not found: $ownerRecoveryProof" }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $ownerRecoveryProof
    if ($LASTEXITCODE -ne 0) { throw 'IdentityAccess Migration 0034 offline Owner recovery PostgreSQL proof failed on Windows PostgreSQL 18.' }

    Write-Host 'Running IdentityAccess Migration 0035 Owner mobile profile and legacy-account compatibility proof on Windows PostgreSQL 18...'
    $ownerMobileProof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\IdentityAccess\PostgreSQL\identityaccess-migration-0035-proof.sql'
    if (-not (Test-Path -LiteralPath $ownerMobileProof)) { throw "IdentityAccess Migration 0035 proof file was not found: $ownerMobileProof" }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $ownerMobileProof
    if ($LASTEXITCODE -ne 0) { throw 'IdentityAccess Migration 0035 Owner mobile profile PostgreSQL proof failed on Windows PostgreSQL 18.' }

    Write-Host 'Running IdentityAccess Migration 0036 deferred SMS-only challenge schema proof on Windows PostgreSQL 18...'
    $ownerSmsSchemaProof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\IdentityAccess\PostgreSQL\identityaccess-migration-0036-proof.sql'
    if (-not (Test-Path -LiteralPath $ownerSmsSchemaProof)) { throw "IdentityAccess Migration 0036 proof file was not found: $ownerSmsSchemaProof" }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $ownerSmsSchemaProof
    if ($LASTEXITCODE -ne 0) { throw 'IdentityAccess Migration 0036 deferred SMS-only challenge schema proof failed on Windows PostgreSQL 18.' }

    Write-Host 'Running Accounting COA Stage 1 v3 Migration 0037 registry, lineage, fail-closed and immutability proof on Windows PostgreSQL 18...'
    $coa0037Proof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\chart-of-accounts-0037-proof.sql'
    if (-not (Test-Path -LiteralPath $coa0037Proof)) { throw "Accounting COA Migration 0037 proof file was not found: $coa0037Proof" }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $coa0037Proof
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0037 PostgreSQL 18 proof failed on Windows.' }
    $coaConcurrencyProof = Join-Path $PSScriptRoot 'ci\Test-AccountingCoa0037Concurrency.ps1'
    if (-not (Test-Path -LiteralPath $coaConcurrencyProof)) { throw "Accounting COA concurrency proof script was not found: $coaConcurrencyProof" }
    & $coaConcurrencyProof -PsqlPath $psqlPath -Port $port -DatabaseName $databaseName
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0037 concurrent-writer PostgreSQL 18 proof failed on Windows.' }

    Write-Host 'Proving the application migration runner rejects a changed Migration 0037 checksum...'
    $coaChecksumProof = Join-Path $PSScriptRoot 'ci\Test-AccountingCoa0037Checksum.ps1'
    if (-not (Test-Path -LiteralPath $coaChecksumProof)) { throw "Accounting COA checksum proof script was not found: $coaChecksumProof" }
    & $coaChecksumProof -PsqlPath $psqlPath -Port $port -DatabaseName $databaseName -MigratorProject $migratorProject
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0037 changed-checksum rejection proof failed on Windows.' }

    Write-Host 'Running Accounting COA Migration 0038 four-header, lineage, fail-closed, history and rollback proof on Windows PostgreSQL 18...'
    $coa0038Proof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\chart-of-accounts-0038-proof.sql'
    if (-not (Test-Path -LiteralPath $coa0038Proof)) { throw "Accounting COA Migration 0038 proof file was not found: $coa0038Proof" }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $coa0038Proof
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0038 PostgreSQL 18 proof failed on Windows.' }

    $coa0038ConcurrencyProof = Join-Path $PSScriptRoot 'ci\Test-AccountingCoa0038Concurrency.ps1'
    if (-not (Test-Path -LiteralPath $coa0038ConcurrencyProof)) { throw "Accounting COA 0038 concurrency proof script was not found: $coa0038ConcurrencyProof" }
    & $coa0038ConcurrencyProof -PsqlPath $psqlPath -Port $port -DatabaseName $databaseName
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0038 concurrent-writer PostgreSQL 18 proof failed on Windows.' }

    Write-Host 'Proving the application migration runner rejects a changed Migration 0038 checksum...'
    $coa0038ChecksumProof = Join-Path $PSScriptRoot 'ci\Test-AccountingCoa0038Checksum.ps1'
    if (-not (Test-Path -LiteralPath $coa0038ChecksumProof)) { throw "Accounting COA 0038 checksum proof script was not found: $coa0038ChecksumProof" }
    & $coa0038ChecksumProof -PsqlPath $psqlPath -Port $port -DatabaseName $databaseName -MigratorProject $migratorProject
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0038 changed-checksum rejection proof failed on Windows.' }

    Write-Host 'Running Accounting COA Migration 0039 lifecycle status, source lineage, immutable version history and fail-closed proof on Windows PostgreSQL 18...'
    $coa0039Proof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\chart-of-accounts-0039-proof.sql'
    if (-not (Test-Path -LiteralPath $coa0039Proof)) { throw "Accounting COA Migration 0039 proof file was not found: $coa0039Proof" }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $coa0039Proof
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0039 PostgreSQL 18 lifecycle proof failed on Windows.' }

    $coa0039ConcurrencyProof = Join-Path $PSScriptRoot 'ci\Test-AccountingCoa0039Concurrency.ps1'
    if (-not (Test-Path -LiteralPath $coa0039ConcurrencyProof)) { throw "Accounting COA 0039 concurrency proof script was not found: $coa0039ConcurrencyProof" }
    & $coa0039ConcurrencyProof -PsqlPath $psqlPath -Port $port -DatabaseName $databaseName
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0039 concurrent-writer PostgreSQL 18 proof failed on Windows.' }

    Write-Host 'Proving the application migration runner rejects a changed Migration 0039 checksum...'
    $coa0039ChecksumProof = Join-Path $PSScriptRoot 'ci\Test-AccountingCoa0039Checksum.ps1'
    if (-not (Test-Path -LiteralPath $coa0039ChecksumProof)) { throw "Accounting COA 0039 checksum proof script was not found: $coa0039ChecksumProof" }
    & $coa0039ChecksumProof -PsqlPath $psqlPath -Port $port -DatabaseName $databaseName -MigratorProject $migratorProject
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0039 changed-checksum rejection proof failed on Windows.' }

    Write-Host 'Running Accounting COA Migration 0040 design-attribute, exact-lineage, immutable-history and fail-closed proof on Windows PostgreSQL 18...'
    $coa0040Proof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\chart-of-accounts-0040-proof.sql'
    if (-not (Test-Path -LiteralPath $coa0040Proof)) { throw "Accounting COA Migration 0040 proof file was not found: $coa0040Proof" }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $coa0040Proof
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0040 PostgreSQL 18 proof failed on Windows.' }

    Write-Host 'Proving the application migration runner rejects a changed Migration 0040 checksum...'
    $coa0040ChecksumProof = Join-Path $PSScriptRoot 'ci\Test-AccountingCoa0040Checksum.ps1'
    if (-not (Test-Path -LiteralPath $coa0040ChecksumProof)) { throw "Accounting COA 0040 checksum proof script was not found: $coa0040ChecksumProof" }
    & $coa0040ChecksumProof -PsqlPath $psqlPath -Port $port -DatabaseName $databaseName -MigratorProject $migratorProject
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0040 changed-checksum rejection proof failed on Windows.' }

    Write-Host 'Running Accounting COA Migration 0041 approved-title and immutable bilingual lineage proof on Windows PostgreSQL 18...'
    $coa0041Proof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\chart-of-accounts-0041-proof.sql'
    if (-not (Test-Path -LiteralPath $coa0041Proof)) { throw "Accounting COA Migration 0041 proof file was not found: $coa0041Proof" }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $coa0041Proof
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0041 PostgreSQL 18 title proof failed on Windows.' }

    Write-Host 'Proving the application migration runner rejects a changed Migration 0041 checksum...'
    $coa0041ChecksumProof = Join-Path $PSScriptRoot 'ci\Test-AccountingCoa0041Checksum.ps1'
    if (-not (Test-Path -LiteralPath $coa0041ChecksumProof)) { throw "Accounting COA 0041 checksum proof script was not found: $coa0041ChecksumProof" }
    & $coa0041ChecksumProof -PsqlPath $psqlPath -Port $port -DatabaseName $databaseName -MigratorProject $migratorProject
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0041 changed-checksum rejection proof failed on Windows.' }

    Write-Host 'Running Accounting COA Migration 0042 full Stage 1 audit-register proof on Windows PostgreSQL 18...'
    $coa0042Proof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\chart-of-accounts-0042-proof.sql'
    if (-not (Test-Path -LiteralPath $coa0042Proof)) { throw "Accounting COA Migration 0042 proof file was not found: $coa0042Proof" }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $coa0042Proof
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0042 PostgreSQL 18 audit-register proof failed on Windows.' }

    Write-Host 'Proving the application migration runner rejects a changed Migration 0042 checksum...'
    $coa0042ChecksumProof = Join-Path $PSScriptRoot 'ci\Test-AccountingCoa0042Checksum.ps1'
    if (-not (Test-Path -LiteralPath $coa0042ChecksumProof)) { throw "Accounting COA 0042 checksum proof script was not found: $coa0042ChecksumProof" }
    & $coa0042ChecksumProof -PsqlPath $psqlPath -Port $port -DatabaseName $databaseName -MigratorProject $migratorProject
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0042 changed-checksum rejection proof failed on Windows.' }

    Write-Host 'Running Accounting COA Migration 0043 Stage 2 hierarchy proof on Windows PostgreSQL 18...'
    $coa0043Proof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\chart-of-accounts-0043-hierarchy-proof.sql'
    if (-not (Test-Path -LiteralPath $coa0043Proof)) { throw "Accounting COA Migration 0043 proof file was not found: $coa0043Proof" }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $coa0043Proof
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0043 PostgreSQL 18 hierarchy proof failed on Windows.' }

    $coa0043ChecksumProof = Join-Path $PSScriptRoot 'ci\Test-AccountingCoa0043Checksum.ps1'
    if (-not (Test-Path -LiteralPath $coa0043ChecksumProof)) { throw "Accounting COA Migration 0043 checksum proof script was not found: $coa0043ChecksumProof" }
    & $coa0043ChecksumProof -PsqlPath $psqlPath -Port $port -DatabaseName $databaseName -MigratorProject $migratorProject
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0043 changed-checksum rejection proof failed on Windows.' }

    Write-Host 'Running Accounting COA Migration 0044 Stage 3 canonical-feature proof on Windows PostgreSQL 18...'
    $coa0044Proof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\chart-of-accounts-0044-canonical-features-proof.sql'
    if (-not (Test-Path -LiteralPath $coa0044Proof)) { throw "Accounting COA Migration 0044 proof file was not found: $coa0044Proof" }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $coa0044Proof
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0044 PostgreSQL 18 canonical-feature proof failed on Windows.' }

    $coa0044ChecksumProof = Join-Path $PSScriptRoot 'ci\Test-AccountingCoa0044Checksum.ps1'
    if (-not (Test-Path -LiteralPath $coa0044ChecksumProof)) { throw "Accounting COA 0044 checksum proof script was not found: $coa0044ChecksumProof" }
    & $coa0044ChecksumProof -PsqlPath $psqlPath -Port $port -DatabaseName $databaseName -MigratorProject $migratorProject
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0044 changed-checksum rejection proof failed on Windows.' }

    Write-Host 'Running the bounded Organization Migration 0018 schema and invariant proof on Windows PostgreSQL 18...'
    $organizationProofPath = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Organization\PostgreSQL\organization_migration_0018_proof.sql'
    if (-not (Test-Path -LiteralPath $organizationProofPath)) { throw "Organization Migration 0018 SQL proof was not found: $organizationProofPath" }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $organizationProofPath
    if ($LASTEXITCODE -ne 0) { throw 'Organization Migration 0018 schema, lifecycle, append-only, authority evidence, retention evidence and rollback proof failed on Windows PostgreSQL 18.' }

    # The migration LOGIN is deliberately least-privileged. Adapter proofs use the
    # runner-created, marker-verified disposable database with its local CI superuser.
    $env:ConnectionStrings__MDGsmDatabase = "Host=127.0.0.1;Port=$port;Database=$databaseName;Username=postgres;Password=$databasePassword;Timeout=15;Command Timeout=120"
    $env:MDGSM_FIRST_RUN_ACL_CONNECTION_STRING = "Host=127.0.0.1;Port=$port;Database=$databaseName;Username=migration_runner;Password=$migrationPassword;Timeout=15;Command Timeout=120"
    # The first-run proof creates and drops its own marked disposable database. Use
    # the verified runner DB only as the trusted PostgreSQL cluster connection from
    # which that short-lived database can be created.
    $env:IdentityAccessTestConnectionString = "Host=127.0.0.1;Port=$port;Database=$databaseName;Username=postgres;Password=$databasePassword;Timeout=15;Command Timeout=120"
    Write-Host 'Running Organization Migration 0030 source Outbox schema proof on Windows PostgreSQL 18...'
    $outboxProofPath = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Organization\PostgreSQL\organization_migration_0030_proof.sql'
    if (-not (Test-Path -LiteralPath $outboxProofPath)) { throw "Organization Migration 0030 proof file was not found: $outboxProofPath" }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $outboxProofPath
    if ($LASTEXITCODE -ne 0) { throw 'Organization Migration 0030 source Outbox schema proof failed on Windows PostgreSQL 18.' }

    Write-Host 'Running First-Run Organization PostgreSQL 18 persistence, atomicity, replay, binding and concurrency proof on Windows...'
    & dotnet test $testsProject --configuration Release --no-restore --filter "FullyQualifiedName~FirstRunOrganizationPostgresIntegrationTests" --logger "console;verbosity=normal"
    if ($LASTEXITCODE -ne 0) { throw 'First-Run Organization PostgreSQL 18 persistence proof failed on Windows.' }

    Write-Host 'Running Organization PostgreSQL history, Legal Hold, retention and atomic-operation adapter integration tests on Windows...'
    & dotnet test $testsProject --configuration Release --no-restore --filter "FullyQualifiedName~PostgresOrganizationAdaptersIntegrationTests" --logger "console;verbosity=normal"
    if ($LASTEXITCODE -ne 0) { throw 'Organization PostgreSQL persistence adapter integration proof failed on Windows PostgreSQL 18.' }

    Write-Host 'Running Accounting initial FiscalPeriod PostgreSQL persistence integration proof on Windows PostgreSQL 18...'
    & dotnet test $testsProject --configuration Release --no-restore --filter "FullyQualifiedName~InitialFiscalPeriodPostgresIntegrationTests" --logger "console;verbosity=normal"
    if ($LASTEXITCODE -ne 0) { throw 'Accounting initial FiscalPeriod persistence integration proof failed on Windows PostgreSQL 18.' }

    Write-Host 'Running first-run PostgreSQL 18 engine-mechanics proofs on Windows...'
    & dotnet test $testsProject --configuration Release --no-restore --filter "FullyQualifiedName~PostgresFirstRunEngineMechanicsTests" --logger "console;verbosity=normal"
    if ($LASTEXITCODE -ne 0) { throw 'First-run PostgreSQL 18 engine-mechanics proof failed on Windows.' }

    Write-Host 'Proving the actual AuditSecurity 0011/0022 migrations, durable ACK replay and immutability on the migrated disposable PostgreSQL database...'
    $env:IdentityAccessTestConnectionString = "Host=127.0.0.1;Port=$port;Database=$databaseName;Username=postgres;Password=$databasePassword;Timeout=15;Command Timeout=120"
    $env:MDGSM_AUDITSECURITY_MIGRATION_PROOF = "true"
    & dotnet test $testsProject --configuration Release --no-restore --filter "FullyQualifiedName~AuditSecurityLedgerMigrationIntegrationTests" --logger "console;verbosity=normal"
    if ($LASTEXITCODE -ne 0) { throw 'AuditSecurity migrations 0011/0022 durable acknowledgement and immutability proof failed on Windows PostgreSQL 18.' }
    Remove-Item Env:MDGSM_AUDITSECURITY_MIGRATION_PROOF -ErrorAction SilentlyContinue

    Write-Host 'Creating a separate marker-verified PostgreSQL 18 database for the AuditSecurity adapter parity proof...'
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "CREATE DATABASE $auditDatabaseName;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the AuditSecurity disposable PostgreSQL database.' }
    $auditDatabaseCreated = $true
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "COMMENT ON DATABASE $auditDatabaseName IS 'MDGSM_DISPOSABLE_TEST_DB; AuditSecurity PostgreSQL 18 Windows proof';"
    if ($LASTEXITCODE -ne 0) { throw 'Could not apply the AuditSecurity disposable database marker.' }

    $env:IdentityAccessTestConnectionString = "Host=127.0.0.1;Port=$port;Database=$auditDatabaseName;Username=postgres;Password=$databasePassword;Timeout=15;Command Timeout=120"
    Write-Host 'Running the AuditSecurity PostgreSQL adapter, source Outbox and least-privilege integration proof on Windows...'
    & dotnet test $testsProject --configuration Release --no-restore --filter "FullyQualifiedName~AuditSecurityPostgresAdapterTests" --logger "console;verbosity=normal"
    if ($LASTEXITCODE -ne 0) { throw 'AuditSecurity PostgreSQL adapter/Outbox integration proof failed on Windows PostgreSQL 18.' }

    Write-Host 'Running Accounting COA Migration 0045 Stage 4 sensitive-conflict contract proof on Windows PostgreSQL 18...'
    $coa0045Proof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\chart-of-accounts-0045-sensitive-conflicts-proof.sql'
    if (-not (Test-Path -LiteralPath $coa0045Proof)) { throw "Accounting COA Migration 0045 proof file was not found: $coa0045Proof" }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $coa0045Proof
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0045 PostgreSQL 18 sensitive-conflict proof failed on Windows.' }
    # DbMigrator requires session_user=migration_runner and SET ROLE mdgsm_schema_owner.
    # The preceding AuditSecurity adapter proof temporarily switches the process
    # connection to postgres; restore the dedicated migration identity before replay.
    if ($env:MDGSM_MIGRATION_LOGIN_ROLE -cne 'migration_runner' -or
        $env:MDGSM_MIGRATION_OWNER_ROLE -cne 'mdgsm_schema_owner') {
        throw 'Migration 0045 checksum replay requires the registered migration_runner/mdgsm_schema_owner role contract.'
    }
    $env:ConnectionStrings__MDGsmDatabase = "Host=127.0.0.1;Port=$port;Database=$databaseName;Username=migration_runner;Password=$migrationPassword;Timeout=15;Command Timeout=120"
    $coa0045ChecksumProof = Join-Path $PSScriptRoot 'ci\Test-AccountingCoa0045Checksum.ps1'
    if (-not (Test-Path -LiteralPath $coa0045ChecksumProof)) { throw "Accounting COA Migration 0045 checksum proof file was not found: $coa0045ChecksumProof" }
    & $coa0045ChecksumProof -PsqlPath $psqlPath -Port $port -DatabaseName $databaseName -MigratorProject $migratorProject
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0045 changed-checksum rejection proof failed on Windows.' }
    Write-Host 'Running Accounting COA Migration 0046 Stage 5 per-account subledger ownership/reconciliation proof on Windows PostgreSQL 18...'
    $coa0046Proof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\chart-of-accounts-0046-subledger-reconciliation-proof.sql'
    if (-not (Test-Path -LiteralPath $coa0046Proof)) { throw "Accounting COA Migration 0046 proof file was not found: $coa0046Proof" }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $coa0046Proof
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0046 PostgreSQL 18 subledger reconciliation proof failed on Windows.' }
    if ($env:MDGSM_MIGRATION_LOGIN_ROLE -cne 'migration_runner' -or
        $env:MDGSM_MIGRATION_OWNER_ROLE -cne 'mdgsm_schema_owner') {
        throw 'Migration 0046 checksum replay requires the registered migration_runner/mdgsm_schema_owner role contract.'
    }
    if ($env:ConnectionStrings__MDGsmDatabase -notmatch '(?i)(?:^|;)Username=migration_runner(?:;|$)') {
        throw 'Migration 0046 checksum proof requires the migration_runner LOGIN established for the Stage 4 replay.'
    }
    $coa0046ChecksumProof = Join-Path $PSScriptRoot 'ci\Test-AccountingCoa0046Checksum.ps1'
    if (-not (Test-Path -LiteralPath $coa0046ChecksumProof)) { throw "Accounting COA Migration 0046 checksum proof file was not found: $coa0046ChecksumProof" }
    & $coa0046ChecksumProof -PsqlPath $psqlPath -Port $port -DatabaseName $databaseName -MigratorProject $migratorProject
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0046 changed-checksum rejection proof failed on Windows.' }
    Write-Host 'Running Accounting COA Migration 0047 Stage 6 7B Posting Matrix design proof on Windows PostgreSQL 18...'
    $coa0047Proof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\chart-of-accounts-0047-posting-matrix-proof.sql'
    if (-not (Test-Path -LiteralPath $coa0047Proof)) { throw "Accounting COA Migration 0047 proof file was not found: $coa0047Proof" }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $coa0047Proof
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0047 PostgreSQL 18 7B Posting Matrix proof failed on Windows.' }
    Write-Host 'Running Accounting COA Migration 0051 all-81 lifecycle activation proof on Windows PostgreSQL 18...'
    $coa0051Proof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\chart-of-accounts-0051-all-active-proof.sql'
    if (-not (Test-Path -LiteralPath $coa0051Proof)) { throw "Accounting COA Migration 0051 proof file was not found: $coa0051Proof" }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $coa0051Proof
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0051 all-81 activation proof failed on Windows PostgreSQL 18.' }

    Write-Host 'Running Accounting COA Migration 0052 exact replay and changed-checksum rejection proof on Windows PostgreSQL 18...'
    $coa0052ChecksumProof = Join-Path $PSScriptRoot 'ci\Test-AccountingCoa0052Checksum.ps1'
    if (-not (Test-Path -LiteralPath $coa0052ChecksumProof)) { throw "Accounting COA Migration 0052 checksum proof file was not found: $coa0052ChecksumProof" }
    & $coa0052ChecksumProof -PsqlPath $psqlPath -Port $port -DatabaseName $databaseName -MigratorProject $migratorProject
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0052 replay/checksum rejection proof failed on Windows PostgreSQL 18.' }
    Write-Host 'Running Accounting COA Migration 0058 replay and changed-checksum rejection proof on Windows PostgreSQL 18...'
    $coa0058ChecksumProof = Join-Path $PSScriptRoot 'ci\Test-AccountingCoa0058Checksum.ps1'
    if (-not (Test-Path -LiteralPath $coa0058ChecksumProof)) { throw "Accounting Migration 0058 checksum proof was not found: $coa0058ChecksumProof" }
    & $coa0058ChecksumProof -PsqlPath $psqlPath -Port $port -DatabaseName $databaseName -MigratorProject $migratorProject
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0058 replay/checksum rejection proof failed on Windows PostgreSQL 18.' }

    Write-Host 'Running Accounting General Posting Migration 0053 replay and changed-checksum rejection proof on Windows PostgreSQL 18...'
    $posting0053ChecksumProof = Join-Path $PSScriptRoot 'ci\Test-AccountingPostingCore0053Checksum.ps1'
    if (-not (Test-Path -LiteralPath $posting0053ChecksumProof)) { throw "Accounting Migration 0053 checksum proof file was not found: $posting0053ChecksumProof" }
    & $posting0053ChecksumProof -PsqlPath $psqlPath -Port $port -DatabaseName $databaseName -MigratorProject $migratorProject
    if ($LASTEXITCODE -ne 0) { throw 'Accounting Migration 0053 replay/checksum rejection proof failed on Windows PostgreSQL 18.' }
    if ($env:MDGSM_MIGRATION_LOGIN_ROLE -cne 'migration_runner' -or
        $env:MDGSM_MIGRATION_OWNER_ROLE -cne 'mdgsm_schema_owner' -or
        $env:ConnectionStrings__MDGsmDatabase -notmatch '(?i)(?:^|;)Username=migration_runner(?:;|$)') {
        throw 'Migration 0047 checksum proof requires the registered migration_runner/mdgsm_schema_owner role contract.'
    }
    $coa0047ChecksumProof = Join-Path $PSScriptRoot 'ci\Test-AccountingPostingMatrix0047Checksum.ps1'
    if (-not (Test-Path -LiteralPath $coa0047ChecksumProof)) { throw "Accounting COA Migration 0047 checksum proof file was not found: $coa0047ChecksumProof" }
    & $coa0047ChecksumProof -PsqlPath $psqlPath -Port $port -DatabaseName $databaseName -MigratorProject $migratorProject
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0047 changed-checksum rejection proof failed on Windows.' }

    Write-Host 'Running Migration 0050 opening-balance/Journaling schema proof on Windows PostgreSQL 18...'
    $openingBalance0050Proof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\opening-balance-0050-proof.sql'
    if (-not (Test-Path -LiteralPath $openingBalance0050Proof)) { throw "Migration 0050 proof file was not found: $openingBalance0050Proof" }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $openingBalance0050Proof
    if ($LASTEXITCODE -ne 0) { throw 'Migration 0050 opening-balance/Journaling schema proof failed on Windows PostgreSQL 18.' }

    Write-Host 'Running Accounting COA Migration 0054 Canonical completion and channel fail-closed proof on Windows PostgreSQL 18...'
    $coa0054Proof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\coa-canonical-0054-proof.sql'
    if (-not (Test-Path -LiteralPath $coa0054Proof)) { throw "Accounting COA Migration 0054 proof file was not found: $coa0054Proof" }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $coa0054Proof
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0054 Canonical completion proof failed on Windows PostgreSQL 18.' }

    Write-Host 'Running FiscalPeriod lifecycle Migration 0055/0056 PostgreSQL 18 disposable proof on Windows...'
    $fiscalPeriodLifecycleProof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\fiscal-period-lifecycle-0055-proof.sql'
    if (-not (Test-Path -LiteralPath $fiscalPeriodLifecycleProof)) { throw "FiscalPeriod lifecycle proof file not found: $fiscalPeriodLifecycleProof" }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $fiscalPeriodLifecycleProof
    if ($LASTEXITCODE -ne 0) { throw 'FiscalPeriod lifecycle PostgreSQL 18 proof failed on Windows.' }

    Write-Host 'Running Accounting Manual Journal Migration 0057 static and PostgreSQL 18 disposable proof on Windows...'
    $manualJournalValidator = Join-Path $PSScriptRoot 'ci\validate_accounting_manual_journal_0057.py'
    $manualJournalProof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\manual-journal-lifecycle-0057-proof.sql'
    if (-not (Test-Path -LiteralPath $manualJournalValidator)) { throw "Manual Journal validator not found: $manualJournalValidator" }
    if (-not (Test-Path -LiteralPath $manualJournalProof)) { throw "Manual Journal PostgreSQL proof not found: $manualJournalProof" }
    $pythonPath = (Get-Command python -ErrorAction Stop).Source
    & $pythonPath $manualJournalValidator --repo-root (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    if ($LASTEXITCODE -ne 0) { throw 'Manual Journal Migration 0057 static validation failed on Windows.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $manualJournalProof
    if ($LASTEXITCODE -ne 0) { throw 'Manual Journal Migration 0057 PostgreSQL 18 proof failed on Windows.' }

    Write-Host 'Running Manual Journal Migration 0059 Canonical evidence/decision-link and Runtime ACL proof on Windows PostgreSQL 18...'
    $manualJournal0059Validator = Join-Path $PSScriptRoot 'ci\validate_accounting_manual_journal_0059.py'
    $manualJournal0059Proof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\manual-journal-canonical-evidence-0059-proof.sql'
    $manualJournal0059Checksum = Join-Path $PSScriptRoot 'ci\Test-AccountingManualJournal0059Checksum.ps1'
    foreach ($requiredFile in @($manualJournal0059Validator,$manualJournal0059Proof,$manualJournal0059Checksum)) {
        if (-not (Test-Path -LiteralPath $requiredFile)) { throw "Manual Journal Migration 0059 proof file not found: $requiredFile" }
    }
    & $pythonPath $manualJournal0059Validator --repo-root (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    if ($LASTEXITCODE -ne 0) { throw 'Manual Journal Migration 0059 static validation failed on Windows.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $manualJournal0059Proof
    if ($LASTEXITCODE -ne 0) { throw 'Manual Journal Migration 0059 canonical evidence/decision-link PostgreSQL proof failed on Windows.' }
    & $manualJournal0059Checksum -PsqlPath $psqlPath -Port $port -DatabaseName $databaseName -MigratorProject $migratorProject
    if ($LASTEXITCODE -ne 0) { throw 'Manual Journal Migration 0059 replay/changed-checksum proof failed on Windows.' }

    Write-Host 'Running Accounting COA Migration 0060 30-field Domain Canonical evidence proof on Windows PostgreSQL 18...'
    $accountingCoa0060Validator = Join-Path $PSScriptRoot 'ci\validate_accounting_coa_domain_fields_0060.py'
    $accountingCoa0060Proof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\coa-domain-field-evidence-0060-proof.sql'
    $accountingCoa0060Checksum = Join-Path $PSScriptRoot 'ci\Test-AccountingCoa0060Checksum.ps1'
    foreach ($requiredFile in @($accountingCoa0060Validator,$accountingCoa0060Proof,$accountingCoa0060Checksum)) {
        if (-not (Test-Path -LiteralPath $requiredFile)) { throw "Accounting COA Migration 0060 proof file not found: $requiredFile" }
    }
    & $pythonPath $accountingCoa0060Validator --repo-root (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0060 static validation failed on Windows.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $accountingCoa0060Proof
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0060 81x30 Domain field PostgreSQL proof failed on Windows.' }
    & $accountingCoa0060Checksum -PsqlPath $psqlPath -Port $port -DatabaseName $databaseName -MigratorProject $migratorProject
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0060 replay/changed-checksum proof failed on Windows.' }

    Write-Host 'Running Accounting COA Migration 0061 four-header Nature/NormalBalance NOT_APPLICABLE proof on Windows PostgreSQL 18...'
    $accountingCoa0061Validator = Join-Path $PSScriptRoot 'ci\validate_accounting_coa_header_attributes_0061.py'
    $accountingCoa0061Proof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\coa-header-nature-balance-0061-proof.sql'
    $accountingCoa0061Checksum = Join-Path $PSScriptRoot 'ci\Test-AccountingCoa0061Checksum.ps1'
    foreach ($requiredFile in @($accountingCoa0061Validator,$accountingCoa0061Proof,$accountingCoa0061Checksum)) {
        if (-not (Test-Path -LiteralPath $requiredFile)) { throw "Accounting COA Migration 0061 proof file not found: $requiredFile" }
    }
    & $pythonPath $accountingCoa0061Validator --repo-root (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0061 static validation failed on Windows.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $accountingCoa0061Proof
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0061 four-header Nature/NormalBalance PostgreSQL proof failed on Windows.' }
    & $accountingCoa0061Checksum -PsqlPath $psqlPath -Port $port -DatabaseName $databaseName -MigratorProject $migratorProject
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0061 replay/changed-checksum proof failed on Windows.' }

    $fiscalPeriodConcurrencyScript = Join-Path $PSScriptRoot 'ci\Test-AccountingFiscalPeriod0055Concurrency.ps1'
    if (-not (Test-Path -LiteralPath $fiscalPeriodConcurrencyScript)) { throw "FiscalPeriod concurrency script not found: $fiscalPeriodConcurrencyScript" }
    & $fiscalPeriodConcurrencyScript -PsqlPath $psqlPath -DatabaseName $databaseName -Port $port -PostgresHost '127.0.0.1'
    if ($LASTEXITCODE -ne 0) { throw 'FiscalPeriod insert/close concurrency proof failed on Windows.' }

    Write-Host 'Running IdentityAccess Migration 0048 and Organization Migration 0049 maker-checker/Outbox schema proofs on Windows PostgreSQL 18...'
    $identityAccess0048Proof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\IdentityAccess\PostgreSQL\identityaccess-migration-0048-proof.sql'
    $organization0049Proof = Join-Path $PSScriptRoot '..\tests\MDGsm.Domain.Tests\Organization\PostgreSQL\organization_migration_0049_proof.sql'
    if (-not (Test-Path -LiteralPath $identityAccess0048Proof)) { throw "IdentityAccess Migration 0048 proof was not found: $identityAccess0048Proof" }
    if (-not (Test-Path -LiteralPath $organization0049Proof)) { throw "Organization Migration 0049 proof was not found: $organization0049Proof" }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $identityAccess0048Proof
    if ($LASTEXITCODE -ne 0) { throw 'IdentityAccess Migration 0048 permission catalog proof failed on Windows PostgreSQL 18.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $organization0049Proof
    if ($LASTEXITCODE -ne 0) { throw 'Organization Migration 0049 maker-checker and source Outbox proof failed on Windows PostgreSQL 18.' }
    Write-Host 'Running Accounting PostgreSQL 18 writer and chart-of-accounts integration proofs on Windows...'
    $env:MDGSM_ACCOUNTING_TEST_CONNECTION_STRING = "Host=127.0.0.1;Port=$port;Database=$databaseName;Username=postgres;Password=$databasePassword;Timeout=15;Command Timeout=120"
    & dotnet test $testsProject --configuration Release --no-restore --filter "FullyQualifiedName~OpeningBalancePostgresIntegrationTests|FullyQualifiedName~ChartOfAccountsPostgresIntegrationTests|FullyQualifiedName~AccountClassVocabularyPostgresIntegrationTests" --logger "console;verbosity=normal"
    if ($LASTEXITCODE -ne 0) { throw 'Accounting PostgreSQL 18 integration proofs failed on Windows.' }

    Write-Host 'Running generic Posting deterministic writer and fail-closed unit tests on Windows...'
    & dotnet test $testsProject --configuration Release --no-restore --filter "FullyQualifiedName~GenericPostingWriterTests" --logger "console;verbosity=normal"
    if ($LASTEXITCODE -ne 0) { throw 'Generic Posting writer unit tests failed on Windows.' }

    Write-Host 'Running generic Posting PostgreSQL 18 fail-closed/catalog integration proof on Windows...'
    & dotnet test $testsProject --configuration Release --no-restore --filter "FullyQualifiedName~GenericPostingPostgresIntegrationTests" --logger "console;verbosity=normal"
    if ($LASTEXITCODE -ne 0) { throw 'Migration 0053 Generic Posting PostgreSQL 18 integration proof failed on Windows.' }

    Write-Host 'Running Accounting COA Migration 0062 static, source-lineage, immutable-evidence, PostgreSQL 18 and checksum proof on Windows...'
    $accountingCoa0062Validator = Join-Path $PSScriptRoot 'ci\validate_accounting_coa_conflict_resolution_0062.py'
    $accountingCoa0062Checksum = Join-Path $PSScriptRoot 'ci\Test-AccountingCoa0062Checksum.ps1'
    $accountingCoa0062Concurrency = Join-Path $PSScriptRoot 'ci\Test-AccountingCoa0062Concurrency.ps1'
    foreach ($requiredFile in @($accountingCoa0062Validator,$accountingCoa0062Checksum,$accountingCoa0062Concurrency)) {
        if (-not (Test-Path -LiteralPath $requiredFile)) { throw "Accounting COA Migration 0062 proof file not found: $requiredFile" }
    }
    & $pythonPath $accountingCoa0062Validator --repo-root (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0062 static/source-lineage validation failed on Windows.' }
    & $accountingCoa0062Checksum -PsqlPath $psqlPath -Port $port -DatabaseName $databaseName -MigratorProject $migratorProject
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0062 PostgreSQL 18 evidence/replay/changed-checksum proof failed on Windows.' }
    & $accountingCoa0062Concurrency -PsqlPath $psqlPath -Port $port -DatabaseName $databaseName
    if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0062 two-session advisory-lock race proof failed on Windows.' }

    Write-Host 'Proving a fresh unmarked deployment database applies only production-authorized migrations and skips disposable-only Migrations 0062, 0063 and 0064...'
    $deploymentSkipDatabaseName = "mdgsm_ci_deploy_skip_$PID"
    $deploymentSkipDatabaseCreated = $false
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "CREATE DATABASE $deploymentSkipDatabaseName;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the fresh unmarked deployment-scope database.' }
    $deploymentSkipDatabaseCreated = $true
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "COMMENT ON DATABASE $deploymentSkipDatabaseName IS NULL;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not keep the fresh deployment-scope database unmarked.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "GRANT CONNECT ON DATABASE $deploymentSkipDatabaseName TO migration_runner; GRANT CREATE ON DATABASE $deploymentSkipDatabaseName TO mdgsm_schema_owner;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not grant the exact migration LOGIN/owner database boundary to the fresh deployment database.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $deploymentSkipDatabaseName -v ON_ERROR_STOP=1 -c "GRANT CREATE ON SCHEMA public TO mdgsm_schema_owner;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not grant public-schema CREATE to the NOLOGIN schema owner in the fresh deployment database.' }
    $savedMigrationConnectionString = $env:ConnectionStrings__MDGsmDatabase
    $savedUnmarkedConfirmation = $env:MDGSM_UNMARKED_DB_CONFIRMATION
    try {
        $env:ConnectionStrings__MDGsmDatabase = "Host=127.0.0.1;Port=$port;Database=$deploymentSkipDatabaseName;Username=migration_runner;Password=$migrationPassword;Timeout=15;Command Timeout=120"
        $env:MDGSM_UNMARKED_DB_CONFIRMATION = 'APPLY-TO-NON-DISPOSABLE-DATABASE'
        $deploymentSkipOutput = @(& dotnet run --project $migratorProject --configuration Release -- --allow-unmarked-database 2>&1)
        $deploymentSkipExit = $LASTEXITCODE
        $deploymentSkipOutput | ForEach-Object { Write-Host $_ }
        $deploymentSkipText = $deploymentSkipOutput -join '|'
        if ($deploymentSkipExit -ne 0 -or
            $deploymentSkipText -notmatch 'newlyApplied=52; previouslyApplied=0;' -or
            $deploymentSkipText -notmatch 'skippedDisposableOnly=62,63,64') {
            throw 'The fresh unmarked deployment migration runner did not apply exactly the 52 production-authorized migrations and skip only disposable-only Migrations 0062, 0063 and 0064.'
        }
        $deploymentSkipHistory = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $deploymentSkipDatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;"
        if ($LASTEXITCODE -ne 0 -or "$deploymentSkipHistory".Trim() -ne '52|61') {
            throw "The fresh unmarked deployment migration history crossed or corrupted the disposable-only 0062/0063 boundary: '$deploymentSkipHistory'."
        }
        $deploymentSkipEvidenceTables = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $deploymentSkipDatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM information_schema.tables WHERE table_schema='accounting' AND table_name IN ('coa_conflict_catalog_sources','coa_conflict_catalog_account_links','coa_conflict_resolution_evidence');"
        if ($LASTEXITCODE -ne 0 -or "$deploymentSkipEvidenceTables".Trim() -ne '0') {
            throw "The unmarked deployment database unexpectedly contains Migration 0062 evidence tables: '$deploymentSkipEvidenceTables'."
        }
        $deploymentSkipOwnerDecisions = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $deploymentSkipDatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM accounting.coa_decision_evidence WHERE decision_ref IN ('COA-STAGE1-CONFLICT-RESOLUTION-OWNER-001','COA-STAGE1-REMAINING-ACTIVATION-OWNER-001') AND decision_version=1;"
        if ($LASTEXITCODE -ne 0 -or "$deploymentSkipOwnerDecisions".Trim() -ne '0') {
            throw "The unmarked deployment database unexpectedly contains Migration 0062 Owner Decision seeds: '$deploymentSkipOwnerDecisions'."
        }
        $deploymentSkip0063Functions = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $deploymentSkipDatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='accounting' AND p.proname IN ('coa_domain_na_evidence_is_authoritative_0063','coa_domain_na_field_guard_0063');"
        if ($LASTEXITCODE -ne 0 -or "$deploymentSkip0063Functions".Trim() -ne '0') {
            throw "The unmarked deployment database unexpectedly contains Migration 0063 helper functions: '$deploymentSkip0063Functions'."
        }
        $deploymentSkip0064Objects = & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $deploymentSkipDatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM information_schema.tables WHERE table_schema='accounting' AND table_name IN ('coa_owner_decision_field_bindings','coa_account_class_vocabulary')) || '|' || (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='accounting' AND p.proname IN ('coa_owner_decision_field_binding_guard_0064','coa_account_class_vocabulary_guard_0064','coa_owner_decision_field_binding_reject_mutation_0064'));"
        if ($LASTEXITCODE -ne 0 -or "$deploymentSkip0064Objects".Trim() -ne '0|0') {
            throw "The unmarked deployment database unexpectedly contains Migration 0064 binding/vocabulary objects: '$deploymentSkip0064Objects'."
        }
        Write-Host 'PASS: fresh unmarked deployment database applied exactly 52 migrations through 0061, retained 52|61 history, created no 0062/0063/0064 disposable evidence objects, and skipped disposable-only Migrations 0062, 0063 and 0064.' -ForegroundColor Green
    }
    finally {
        if ($null -eq $savedMigrationConnectionString) { Remove-Item Env:ConnectionStrings__MDGsmDatabase -ErrorAction SilentlyContinue }
        else { $env:ConnectionStrings__MDGsmDatabase = $savedMigrationConnectionString }
        if ($null -eq $savedUnmarkedConfirmation) { Remove-Item Env:MDGSM_UNMARKED_DB_CONFIRMATION -ErrorAction SilentlyContinue }
        else { $env:MDGSM_UNMARKED_DB_CONFIRMATION = $savedUnmarkedConfirmation }
    }

    Write-Host 'Running Accounting Migration 0065 tax-field ownership and Canonical v2 proof on Windows PostgreSQL 18...'
    $accountingTax0065Validator = Join-Path $PSScriptRoot 'ci\\validate_accounting_tax_field_ownership_0065.py'
    $accountingTax0065Proof = Join-Path $PSScriptRoot '..\\tests\\MDGsm.Domain.Tests\\Accounting\\PostgreSQL\\tax-field-ownership-0065-proof.sql'
    foreach ($requiredFile in @($accountingTax0065Validator,$accountingTax0065Proof)) {
        if (-not (Test-Path -LiteralPath $requiredFile)) { throw "Accounting Migration 0065 proof file not found: $requiredFile" }
    }
    & $pythonPath $accountingTax0065Validator --repo-root (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    if ($LASTEXITCODE -ne 0) { throw 'Accounting Migration 0065 static validation failed on Windows.' }
    & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d $databaseName -v ON_ERROR_STOP=1 -f $accountingTax0065Proof
    if ($LASTEXITCODE -ne 0) { throw 'Accounting Migration 0065 tax-field ownership PostgreSQL proof failed on Windows.' }

    Write-Host 'PASS: PostgreSQL 18 on Windows, application migration replay/idempotence through Migration 0065, Migration 0050 opening-balance Journal schema/writer proofs, COA 0037-0065 read-model/completion/effective-access/Domain-field/header-attribute/conflict-evidence/Owner-field-binding proofs, Migration 0052/0053/0054/0058 changed-checksum rejection, migration checksum protections, Persons Migration 0016, IdentityAccess/Organization/Accounting Runtime ACLs, Organization Migration 0018/0030 proofs, and AuditSecurity adapter/Outbox parity proof.' -ForegroundColor Green
}
finally {
    if ($auditDatabaseCreated -and (Test-Path -LiteralPath $psqlPath) -and $auditDatabaseName -match '^mdgsm_identityaccess_disposable_[0-9]+_[0-9]+$') {
        try {
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$auditDatabaseName' AND pid <> pg_backend_pid();" | Out-Null
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS $auditDatabaseName;" | Out-Null
        } catch {
            Write-Warning 'AuditSecurity disposable PostgreSQL database cleanup did not complete; the hosted runner VM is temporary.'
        }
    }

    if ($deploymentSkipDatabaseCreated -and $deploymentSkipDatabaseName -and (Test-Path -LiteralPath $psqlPath) -and $deploymentSkipDatabaseName -match '^mdgsm_ci_deploy_skip_[0-9]+$') {
        try {
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$deploymentSkipDatabaseName' AND pid <> pg_backend_pid();" | Out-Null
            & $psqlPath -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS $deploymentSkipDatabaseName;" | Out-Null
        } catch {
            Write-Warning 'Deployment-scope clone cleanup did not complete; the hosted runner VM is temporary.'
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
    if ($null -eq $previousAuditConnectionString) { Remove-Item Env:IdentityAccessTestConnectionString -ErrorAction SilentlyContinue }
    else { $env:IdentityAccessTestConnectionString = $previousAuditConnectionString }
    if ($null -eq $previousFirstRunAclConnectionString) { Remove-Item Env:MDGSM_FIRST_RUN_ACL_CONNECTION_STRING -ErrorAction SilentlyContinue }
    else { $env:MDGSM_FIRST_RUN_ACL_CONNECTION_STRING = $previousFirstRunAclConnectionString }
    if ($null -eq $previousAccountingTestConnectionString) { Remove-Item Env:MDGSM_ACCOUNTING_TEST_CONNECTION_STRING -ErrorAction SilentlyContinue }
    else { $env:MDGSM_ACCOUNTING_TEST_CONNECTION_STRING = $previousAccountingTestConnectionString }
    if ($null -eq $previousMigrationLoginRole) { Remove-Item Env:MDGSM_MIGRATION_LOGIN_ROLE -ErrorAction SilentlyContinue }
    else { $env:MDGSM_MIGRATION_LOGIN_ROLE = $previousMigrationLoginRole }
    if ($null -eq $previousMigrationOwnerRole) { Remove-Item Env:MDGSM_MIGRATION_OWNER_ROLE -ErrorAction SilentlyContinue }
    else { $env:MDGSM_MIGRATION_OWNER_ROLE = $previousMigrationOwnerRole }
    if (Test-Path -LiteralPath $optionFilePath) { Remove-Item -LiteralPath $optionFilePath -Force -ErrorAction SilentlyContinue }
    $databasePassword = $null
    $migrationPassword = $null
    $servicePassword = $null
    Remove-Item -LiteralPath $downloadDirectory -Recurse -Force -ErrorAction SilentlyContinue
}
