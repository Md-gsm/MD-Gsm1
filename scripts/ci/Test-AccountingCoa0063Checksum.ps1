[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$PsqlPath,
    [Parameter(Mandatory=$true)][int]$Port,
    [Parameter(Mandatory=$true)][string]$DatabaseName,
    [Parameter(Mandatory=$true)][string]$MigratorProject
)
$ErrorActionPreference = 'Stop'

$databaseMatch = [regex]::Match($DatabaseName, '^mdgsm_ci_disposable_([0-9]+)_([0-9]+)\z')
if (-not $databaseMatch.Success) {
    throw "Refusing Accounting COA Migration 0063 proof on non-run-scoped disposable database: $DatabaseName"
}
$runId = $databaseMatch.Groups[1].Value
$runAttempt = $databaseMatch.Groups[2].Value
$expectedMarker = "MDGSM_DISPOSABLE_TEST_DB;windows-postgresql18-migration;$runId;$runAttempt"

if ($env:MDGSM_MIGRATION_LOGIN_ROLE -cne 'migration_runner' -or
    $env:MDGSM_MIGRATION_OWNER_ROLE -cne 'mdgsm_schema_owner' -or
    $env:ConnectionStrings__MDGsmDatabase -notmatch '(?i)(?:^|;)Username=migration_runner(?:;|$)') {
    throw 'Migration 0063 checksum replay requires the registered migration_runner/mdgsm_schema_owner role contract.'
}

$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$migration = Join-Path $root 'database\migrations\0063_accounting_coa_not_applicable_evidence_guard.sql'
$proof = Join-Path $root 'tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\coa-not-applicable-evidence-0063-proof.sql'
if (-not (Test-Path -LiteralPath $migration) -or -not (Test-Path -LiteralPath $proof)) {
    throw 'Accounting COA Migration 0063 SQL or PostgreSQL proof file is missing.'
}

$actualSha = (Get-FileHash -LiteralPath $migration -Algorithm SHA256).Hash.ToLowerInvariant()
$serverMajor = (& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT current_setting('server_version_num')::integer / 10000;").Trim()
if ($LASTEXITCODE -ne 0 -or $serverMajor -cne '18') {
    throw "Migration 0063 proof requires PostgreSQL 18; found '$serverMajor'."
}
$databaseMarker = (& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d postgres -t -A -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid,'pg_database'),'') FROM pg_database WHERE datname='$DatabaseName';").Trim()
if ($LASTEXITCODE -ne 0 -or $databaseMarker -cne $expectedMarker) {
    throw "Migration 0063 checksum proof requires the exact run-scoped disposable marker '$expectedMarker'; found '$databaseMarker'."
}
$history = (& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;").Trim()
if ($LASTEXITCODE -ne 0 -or $history -cne '54|63') {
    throw "Migration 0063 requires exact migration history 54|63; found '$history'."
}
$storedSha = (& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT sha256 FROM mdgsm_migration_history WHERE migration_version=63;").Trim()
if ($LASTEXITCODE -ne 0 -or $storedSha -cne $actualSha) {
    throw "Migration 0063 SHA-256 does not match the application migration ledger. actual=$actualSha stored=$storedSha"
}

& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -f $proof
if ($LASTEXITCODE -ne 0) { throw 'Accounting COA Migration 0063 PostgreSQL 18 proof failed on Windows.' }

$replay = @(& dotnet run --project $MigratorProject --configuration Release --no-build --no-restore 2>&1)
if ($LASTEXITCODE -ne 0 -or (($replay -join [Environment]::NewLine) -notmatch 'newlyApplied=0;')) {
    throw "Migration 0063 exact replay was not a no-op: $($replay -join [Environment]::NewLine)"
}

$previousConfirmation = $env:MDGSM_UNMARKED_DB_CONFIRMATION
$markerRemoved = $false
try {
    & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "COMMENT ON DATABASE $DatabaseName IS NULL;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not temporarily remove the disposable marker for the fail-closed replay proof.' }
    $markerRemoved = $true
    $env:MDGSM_UNMARKED_DB_CONFIRMATION = 'APPLY-TO-NON-DISPOSABLE-DATABASE'
    $unmarked = @(& dotnet run --project $MigratorProject --configuration Release --no-build --no-restore -- --allow-unmarked-database 2>&1)
    $unmarkedExitCode = $LASTEXITCODE
    $unmarkedText = $unmarked -join [Environment]::NewLine
    if ($unmarkedExitCode -eq 0 -or $unmarkedText -notmatch 'already contains disposable-only migration 62') {
        throw "Application migration runner did not reject already-applied disposable-only migration history after marker removal: $unmarkedText"
    }
}
finally {
    if ($markerRemoved) {
        & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "COMMENT ON DATABASE $DatabaseName IS '$expectedMarker';"
        if ($LASTEXITCODE -ne 0) { throw 'Could not restore the exact disposable marker after fail-closed replay proof.' }
    }
    if ($null -eq $previousConfirmation) {
        Remove-Item Env:MDGSM_UNMARKED_DB_CONFIRMATION -ErrorAction SilentlyContinue
    } else {
        $env:MDGSM_UNMARKED_DB_CONFIRMATION = $previousConfirmation
    }
}
Write-Host 'PASS: Migration 0063 disposable-only boundary is rejected after marker removal; original marker restored.' -ForegroundColor Green

$corrupted = $false
try {
    & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256=repeat('0',64) WHERE migration_version=63;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not set the disposable Migration 0063 checksum fault.' }
    $corrupted = $true

    $changed = @(& dotnet run --project $MigratorProject --configuration Release --no-build --no-restore 2>&1)
    $changedText = $changed -join [Environment]::NewLine
    if ($LASTEXITCODE -eq 0 -or $changedText -notmatch 'name or checksum mismatch') {
        throw "Application migration runner did not reject changed Migration 0063 bytes: $changedText"
    }
}
finally {
    if ($corrupted) {
        & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256='$storedSha' WHERE migration_version=63;"
        if ($LASTEXITCODE -ne 0) { throw 'Could not restore the disposable Migration 0063 checksum after negative proof.' }
    }
}

$finalReplay = @(& dotnet run --project $MigratorProject --configuration Release --no-build --no-restore 2>&1)
if ($LASTEXITCODE -ne 0 -or (($finalReplay -join [Environment]::NewLine) -notmatch 'newlyApplied=0;')) {
    throw 'Migration 0063 checksum restoration did not return the application runner to exact no-op replay.'
}
Write-Host 'PASS: Migration 0063 exact source/ledger hash, PostgreSQL 18 schema proof, no-op replay and changed-checksum rejection.' -ForegroundColor Green
