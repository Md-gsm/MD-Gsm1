[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$PsqlPath,
    [Parameter(Mandatory=$true)][int]$Port,
    [Parameter(Mandatory=$true)][string]$DatabaseName,
    [Parameter(Mandatory=$true)][string]$MigratorProject
)
$ErrorActionPreference = 'Stop'

if ($DatabaseName -notmatch '^mdgsm_ci_disposable_([0-9]+)_([0-9]+)
if ($env:MDGSM_MIGRATION_LOGIN_ROLE -cne 'migration_runner' -or
    $env:MDGSM_MIGRATION_OWNER_ROLE -cne 'mdgsm_schema_owner' -or
    $env:ConnectionStrings__MDGsmDatabase -notmatch '(?i)(?:^|;)Username=migration_runner(?:;|$)') {
    throw 'Migration 0062 checksum replay requires the registered migration_runner/mdgsm_schema_owner role contract.'
}

$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$migration = Join-Path $root 'database\migrations\0062_accounting_coa_conflict_resolution_evidence.sql'
$proof = Join-Path $root 'tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\coa-conflict-resolution-evidence-0062-proof.sql'
if (-not (Test-Path -LiteralPath $migration) -or -not (Test-Path -LiteralPath $proof)) {
    throw 'Accounting COA Migration 0062 SQL or PostgreSQL proof file is missing.'
}

$actualSha = (Get-FileHash -LiteralPath $migration -Algorithm SHA256).Hash.ToLowerInvariant()
$serverMajor = (& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT current_setting('server_version_num')::integer / 10000;").Trim()
if ($LASTEXITCODE -ne 0 -or $serverMajor -cne '18') {
    throw "Migration 0062 proof requires PostgreSQL 18; found '$serverMajor'."
}
$databaseMarker = (& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d postgres -t -A -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid,'pg_database'),'') FROM pg_database WHERE datname='$DatabaseName';")
if ($LASTEXITCODE -ne 0 -or $databaseMarker -cne $expectedMarker) {
    throw "Migration 0062 checksum proof requires the exact run-scoped disposable marker '$expectedMarker'; found '$databaseMarker'."
}
$history = (& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;").Trim()
if ($LASTEXITCODE -ne 0 -or $history -cne '53|62') {
    throw "Migration 0062 requires exact migration history 53|62; found '$history'."
}
$storedSha = (& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT sha256 FROM mdgsm_migration_history WHERE migration_version=62;").Trim()
if ($LASTEXITCODE -ne 0 -or $storedSha -cne $actualSha) {
    throw "Migration 0062 SHA-256 does not match the application migration ledger. actual=$actualSha stored=$storedSha"
}

& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -f $proof
if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0062 PostgreSQL 18 proof failed on Windows.' }

$replay = @(& dotnet run --project $MigratorProject --configuration Release --no-build --no-restore 2>&1)
if ($LASTEXITCODE -ne 0 -or (($replay -join [Environment]::NewLine) -notmatch 'newlyApplied=0;')) {
    throw "Migration 0062 exact replay was not a no-op: $($replay -join [Environment]::NewLine)"
}

$corrupted = $false
try {
    & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256=repeat('0',64) WHERE migration_version=62;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not set the disposable Migration 0062 checksum fault.' }
    $corrupted = $true

    $changed = @(& dotnet run --project $MigratorProject --configuration Release --no-build --no-restore 2>&1)
    $changedText = $changed -join [Environment]::NewLine
    if ($LASTEXITCODE -eq 0 -or $changedText -notmatch 'name or checksum mismatch') {
        throw "Application migration runner did not reject changed Migration 0062 bytes: $changedText"
    }
}
finally {
    if ($corrupted) {
        & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256='$storedSha' WHERE migration_version=62;"
        if ($LASTEXITCODE -ne 0) { throw 'Could not restore the disposable Migration 0062 checksum after negative proof.' }
    }
}

$finalReplay = @(& dotnet run --project $MigratorProject --configuration Release --no-build --no-restore 2>&1)
if ($LASTEXITCODE -ne 0 -or (($finalReplay -join [Environment]::NewLine) -notmatch 'newlyApplied=0;')) {
    throw 'Migration 0062 checksum restoration did not return the application runner to exact no-op replay.'
}
Write-Host 'PASS: Migration 0062 exact source/ledger hash, PostgreSQL 18 schema proof, no-op replay and changed-checksum rejection.' -ForegroundColor Green
) {
    throw "Refusing Accounting COA Migration 0062 proof on non-run-scoped disposable database: $DatabaseName"
}
$runId = $Matches[1]
$runAttempt = $Matches[2]
$expectedMarker = "MDGSM_DISPOSABLE_TEST_DB;windows-postgresql18-migration;$runId;$runAttempt"
if ($env:MDGSM_MIGRATION_LOGIN_ROLE -cne 'migration_runner' -or
    $env:MDGSM_MIGRATION_OWNER_ROLE -cne 'mdgsm_schema_owner' -or
    $env:ConnectionStrings__MDGsmDatabase -notmatch '(?i)(?:^|;)Username=migration_runner(?:;|$)') {
    throw 'Migration 0062 checksum replay requires the registered migration_runner/mdgsm_schema_owner role contract.'
}

$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$migration = Join-Path $root 'database\migrations\0062_accounting_coa_conflict_resolution_evidence.sql'
$proof = Join-Path $root 'tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\coa-conflict-resolution-evidence-0062-proof.sql'
if (-not (Test-Path -LiteralPath $migration) -or -not (Test-Path -LiteralPath $proof)) {
    throw 'Accounting COA Migration 0062 SQL or PostgreSQL proof file is missing.'
}

$actualSha = (Get-FileHash -LiteralPath $migration -Algorithm SHA256).Hash.ToLowerInvariant()
$serverMajor = (& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT current_setting('server_version_num')::integer / 10000;").Trim()
if ($LASTEXITCODE -ne 0 -or $serverMajor -cne '18') {
    throw "Migration 0062 proof requires PostgreSQL 18; found '$serverMajor'."
}
$databaseMarker = (& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d postgres -t -A -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid,'pg_database'),'') FROM pg_database WHERE datname='$DatabaseName';")
if ($LASTEXITCODE -ne 0 -or $databaseMarker -notlike '*MDGSM_DISPOSABLE_TEST_DB*') {
    throw 'Migration 0062 checksum proof requires the explicit disposable database marker.'
}
$history = (& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;").Trim()
if ($LASTEXITCODE -ne 0 -or $history -cne '53|62') {
    throw "Migration 0062 requires exact migration history 53|62; found '$history'."
}
$storedSha = (& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT sha256 FROM mdgsm_migration_history WHERE migration_version=62;").Trim()
if ($LASTEXITCODE -ne 0 -or $storedSha -cne $actualSha) {
    throw "Migration 0062 SHA-256 does not match the application migration ledger. actual=$actualSha stored=$storedSha"
}

& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -f $proof
if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0062 PostgreSQL 18 proof failed on Windows.' }

$replay = @(& dotnet run --project $MigratorProject --configuration Release --no-build --no-restore 2>&1)
if ($LASTEXITCODE -ne 0 -or (($replay -join [Environment]::NewLine) -notmatch 'newlyApplied=0;')) {
    throw "Migration 0062 exact replay was not a no-op: $($replay -join [Environment]::NewLine)"
}

$corrupted = $false
try {
    & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256=repeat('0',64) WHERE migration_version=62;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not set the disposable Migration 0062 checksum fault.' }
    $corrupted = $true

    $changed = @(& dotnet run --project $MigratorProject --configuration Release --no-build --no-restore 2>&1)
    $changedText = $changed -join [Environment]::NewLine
    if ($LASTEXITCODE -eq 0 -or $changedText -notmatch 'name or checksum mismatch') {
        throw "Application migration runner did not reject changed Migration 0062 bytes: $changedText"
    }
}
finally {
    if ($corrupted) {
        & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256='$storedSha' WHERE migration_version=62;"
        if ($LASTEXITCODE -ne 0) { throw 'Could not restore the disposable Migration 0062 checksum after negative proof.' }
    }
}

$finalReplay = @(& dotnet run --project $MigratorProject --configuration Release --no-build --no-restore 2>&1)
if ($LASTEXITCODE -ne 0 -or (($finalReplay -join [Environment]::NewLine) -notmatch 'newlyApplied=0;')) {
    throw 'Migration 0062 checksum restoration did not return the application runner to exact no-op replay.'
}
Write-Host 'PASS: Migration 0062 exact source/ledger hash, PostgreSQL 18 schema proof, no-op replay and changed-checksum rejection.' -ForegroundColor Green
