[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$PsqlPath,
    [Parameter(Mandatory=$true)][int]$Port,
    [Parameter(Mandatory=$true)][string]$DatabaseName,
    [Parameter(Mandatory=$true)][string]$MigratorProject
)
$ErrorActionPreference = 'Stop'
if ($DatabaseName -notmatch '^mdgsm_ci_disposable_[0-9]+_[0-9]+$') {
    throw "Refusing Migration 0038 checksum test on non-disposable database: $DatabaseName"
}
if ([string]::IsNullOrWhiteSpace($env:ConnectionStrings__MDGsmDatabase)) {
    throw 'The migration runner connection string is not configured for the checksum proof.'
}

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$migrationPath = Join-Path $repoRoot 'database\migrations\0038_accounting_coa_headers.sql'
$manifestPath = Join-Path $repoRoot 'SHA256SUMS.txt'
$registryPath = Join-Path $repoRoot 'docs\data\MIGRATION_SEQUENCE_REGISTRY_FA.md'
$actualSha = (Get-FileHash -LiteralPath $migrationPath -Algorithm SHA256).Hash.ToLowerInvariant()
$manifestMatches = @(Get-Content -LiteralPath $manifestPath | Where-Object { $_ -match '^([0-9a-f]{64})\s+database/migrations/0038_accounting_coa_headers\.sql$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$migrationPath = Join-Path $repoRoot 'database\migrations\0038_accounting_coa_headers.sql'
$manifestPath = Join-Path $repoRoot 'SHA256SUMS.txt'
$registryPath = Join-Path $repoRoot 'docs\data\MIGRATION_SEQUENCE_REGISTRY_FA.md'
$actualSha = (Get-FileHash -LiteralPath $migrationPath -Algorithm SHA256).Hash.ToLowerInvariant()
$manifestMatches = @(Get-Content -LiteralPath $manifestPath | Where-Object { $_.EndsWith('  database/migrations/0038_accounting_coa_headers.sql', [StringComparison]::Ordinal) })
if ($manifestMatches.Count -ne 1) {
    throw 'Expected exactly one Migration 0038 entry in SHA256SUMS.txt.'
}
$manifestSha = ($manifestMatches[0] -split '\s+')[0]
if ($manifestSha -ne $actualSha) {
    throw 'COA 0038 SQL SHA-256 does not match SHA256SUMS.txt.'
}
$registryMatches = @(Get-Content -LiteralPath $registryPath | Where-Object { $_.StartsWith('| 0038 |', [StringComparison]::Ordinal) })
if ($registryMatches.Count -ne 1) {
    throw 'Expected exactly one Migration 0038 row in the migration sequence registry.'
}
$registryShaMatch = [regex]::Match($registryMatches[0], 'SQL SHA-256 `([0-9a-f]{64})`')
if (-not $registryShaMatch.Success -or $registryShaMatch.Groups[1].Value -ne $actualSha -or -not $registryMatches[0].Contains('| VERIFIED_DISPOSABLE |')) {
    throw 'COA 0038 migration registry state/checksum is missing, stale, or inconsistent with the SQL file.'
}
Write-Host 'PASS: COA 0038 SQL checksum matches both SHA256SUMS.txt and VERIFIED_DISPOSABLE migration registry.' -ForegroundColor Green
$stored = & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT sha256 FROM mdgsm_migration_history WHERE migration_version=38;"
if ($LASTEXITCODE -ne 0 -or "$stored".Trim() -notmatch '^[0-9a-f]{64}$') {
    throw 'Migration 0038 checksum witness is missing or malformed.'
}
$original = "$stored".Trim()
$replayOutput = @(& dotnet run --project $MigratorProject --configuration Release --no-build --no-restore 2>&1)
$replayExitCode = $LASTEXITCODE
$replayText = $replayOutput -join "`n"
$replayOutput | ForEach-Object { Write-Host $_ }
if ($replayExitCode -ne 0 -or $replayText -notmatch 'newlyApplied=0;') {
    throw 'Migration 0038 exact replay did not report newlyApplied=0.'
}
$corrupted = $false
try {
    & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256=repeat('0',64) WHERE migration_version=38;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not tamper with the disposable Migration 0038 checksum witness.' }
    $corrupted = $true
    $runnerOutput = @(& dotnet run --project $MigratorProject --configuration Release --no-build --no-restore 2>&1)
    $runnerExitCode = $LASTEXITCODE
    $runnerOutput | ForEach-Object { Write-Host $_ }
    if ($runnerExitCode -eq 0 -or (($runnerOutput -join "`n") -notmatch 'name or checksum mismatch')) {
        throw 'Migration runner did not reject a changed applied Migration 0038 checksum.'
    }
    Write-Host 'PASS: Migration runner rejects changed Migration 0038 checksum.' -ForegroundColor Green
}
finally {
    if ($corrupted) {
        & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256='$original' WHERE migration_version=38;"
        if ($LASTEXITCODE -ne 0) { throw 'Could not restore the disposable Migration 0038 checksum witness.' }
    }
}
 })
$registryMatches = @(Get-Content -LiteralPath $registryPath | Where-Object { $_ -like '*| 0038 |*' })
if ($manifestMatches.Count -ne 1 -or $manifestMatches[0] -notmatch '^([0-9a-f]{64})' -or $Matches[1] -ne $actualSha) {
    throw 'COA 0038 SQL SHA-256 does not match exactly one SHA256SUMS.txt entry.'
}
if ($registryMatches.Count -ne 1 -or $registryMatches[0] -notmatch 'SQL SHA-256 `([0-9a-f]{64})`' -or $Matches[1] -ne $actualSha -or $registryMatches[0] -notmatch '\| VERIFIED_DISPOSABLE \|') {
    throw 'COA 0038 migration registry state/checksum is missing, stale, or inconsistent with the SQL file.'
}
Write-Host 'PASS: COA 0038 SQL checksum matches both SHA256SUMS.txt and VERIFIED_DISPOSABLE migration registry.' -ForegroundColor Green
$stored = & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT sha256 FROM mdgsm_migration_history WHERE migration_version=38;"
if ($LASTEXITCODE -ne 0 -or "$stored".Trim() -notmatch '^[0-9a-f]{64}$') {
    throw 'Migration 0038 checksum witness is missing or malformed.'
}
$original = "$stored".Trim()
$replayOutput = @(& dotnet run --project $MigratorProject --configuration Release --no-build --no-restore 2>&1)
$replayExitCode = $LASTEXITCODE
$replayText = $replayOutput -join "`n"
$replayOutput | ForEach-Object { Write-Host $_ }
if ($replayExitCode -ne 0 -or $replayText -notmatch 'newlyApplied=0;') {
    throw 'Migration 0038 exact replay did not report newlyApplied=0.'
}
$corrupted = $false
try {
    & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256=repeat('0',64) WHERE migration_version=38;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not tamper with the disposable Migration 0038 checksum witness.' }
    $corrupted = $true
    $runnerOutput = @(& dotnet run --project $MigratorProject --configuration Release --no-build --no-restore 2>&1)
    $runnerExitCode = $LASTEXITCODE
    $runnerOutput | ForEach-Object { Write-Host $_ }
    if ($runnerExitCode -eq 0 -or (($runnerOutput -join "`n") -notmatch 'name or checksum mismatch')) {
        throw 'Migration runner did not reject a changed applied Migration 0038 checksum.'
    }
    Write-Host 'PASS: Migration runner rejects changed Migration 0038 checksum.' -ForegroundColor Green
}
finally {
    if ($corrupted) {
        & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256='$original' WHERE migration_version=38;"
        if ($LASTEXITCODE -ne 0) { throw 'Could not restore the disposable Migration 0038 checksum witness.' }
    }
}
