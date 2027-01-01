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
    throw "Refusing Accounting COA Migration 0064 proof on non-run-scoped disposable database: $DatabaseName"
}
$runId = $databaseMatch.Groups[1].Value
$runAttempt = $databaseMatch.Groups[2].Value
$expectedMarker = "MDGSM_DISPOSABLE_TEST_DB;windows-postgresql18-migration;$runId;$runAttempt"

if ($env:MDGSM_MIGRATION_LOGIN_ROLE -cne 'migration_runner' -or
    $env:MDGSM_MIGRATION_OWNER_ROLE -cne 'mdgsm_schema_owner' -or
    $env:ConnectionStrings__MDGsmDatabase -notmatch '(?i)(?:^|;)Username=migration_runner(?:;|$)') {
    throw 'Migration 0064 checksum replay requires the registered migration_runner/mdgsm_schema_owner role contract.'
}

$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$migration = Join-Path $root 'database\migrations\0064_accounting_coa_owner_decision_field_bindings.sql'
$proof = Join-Path $root 'tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\coa-owner-decision-field-bindings-0064-proof.sql'
$validator = Join-Path $root 'scripts\ci\validate_accounting_coa_owner_decision_field_bindings_0064.py'
foreach ($requiredFile in @($migration,$proof,$validator)) {
    if (-not (Test-Path -LiteralPath $requiredFile)) { throw "Accounting COA Migration 0064 proof file not found: $requiredFile" }
}
$actualSha = (Get-FileHash -LiteralPath $migration -Algorithm SHA256).Hash.ToLowerInvariant()
$serverMajor = (& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT current_setting('server_version_num')::integer / 10000;").Trim()
if ($LASTEXITCODE -ne 0 -or $serverMajor -cne '18') {
    throw "Migration 0064 proof requires PostgreSQL 18; found '$serverMajor'."
}
$databaseMarker = (& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d postgres -t -A -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid,'pg_database'),'') FROM pg_database WHERE datname='$DatabaseName';").Trim()
if ($LASTEXITCODE -ne 0 -or $databaseMarker -cne $expectedMarker) {
    throw "Migration 0064 checksum proof requires the exact run-scoped disposable marker '$expectedMarker'; found '$databaseMarker'."
}
$history = (& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;").Trim()
if ($LASTEXITCODE -ne 0 -or $history -cne '55|64') {
    throw "Migration 0064 requires exact migration history 55|64; found '$history'."
}
$storedSha = (& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT sha256 FROM mdgsm_migration_history WHERE migration_version=64;").Trim()
if ($LASTEXITCODE -ne 0 -or $storedSha -cne $actualSha) {
    throw "Migration 0064 SHA-256 does not match the application migration ledger. actual=$actualSha stored=$storedSha"
}

& python (Join-Path $root 'scripts\ci\validate_accounting_coa_owner_decision_field_bindings_0064.py') --repo-root $root
if ($LASTEXITCODE -ne 0) { throw 'Migration 0064 static/source-lineage validation failed on Windows.' }
& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -f $proof
if ($LASTEXITCODE -ne 0) { throw 'Migration 0064 PostgreSQL 18 evidence proof failed on Windows.' }

$replay = @(& dotnet run --project $MigratorProject --configuration Release --no-build --no-restore 2>&1)
if ($LASTEXITCODE -ne 0 -or (($replay -join [Environment]::NewLine) -notmatch 'newlyApplied=0;')) {
    throw "Migration 0064 exact replay was not a no-op: $($replay -join [Environment]::NewLine)"
}

$corrupted = $false
try {
    & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256=repeat('0',64) WHERE migration_version=64;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not set the disposable Migration 0064 checksum fault.' }
    $corrupted = $true

    $changed = @(& dotnet run --project $MigratorProject --configuration Release --no-build --no-restore 2>&1)
    $changedText = $changed -join [Environment]::NewLine
    if ($LASTEXITCODE -eq 0 -or $changedText -notmatch 'name or checksum mismatch') {
        throw "Application migration runner did not reject changed Migration 0064 bytes: $changedText"
    }
}
finally {
    if ($corrupted) {
        & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256='$storedSha' WHERE migration_version=64;"
        if ($LASTEXITCODE -ne 0) { throw 'Could not restore the disposable Migration 0064 checksum after negative proof.' }
    }
}
$finalReplay = @(& dotnet run --project $MigratorProject --configuration Release --no-build --no-restore 2>&1)
if ($LASTEXITCODE -ne 0 -or (($finalReplay -join [Environment]::NewLine) -notmatch 'newlyApplied=0;')) {
    throw 'Migration 0064 checksum restoration did not return the application runner to exact no-op replay.'
}
Write-Host 'PASS: Migration 0064 exact source/ledger hash, PostgreSQL 18 proof, no-op replay and changed-checksum rejection.' -ForegroundColor Green
