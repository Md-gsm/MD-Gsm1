[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$PsqlPath,
    [Parameter(Mandatory=$true)][int]$Port,
    [Parameter(Mandatory=$true)][string]$DatabaseName,
    [Parameter(Mandatory=$true)][string]$MigratorProject
)
$ErrorActionPreference = 'Stop'
if ($DatabaseName -notmatch '^mdgsm_ci_disposable_[0-9]+_[0-9]+$') {
    throw "Refusing Migration 0042 checksum test on non-disposable database: $DatabaseName"
}
if ([string]::IsNullOrWhiteSpace($env:ConnectionStrings__MDGsmDatabase)) {
    throw 'The migration runner connection string is not configured for the checksum proof.'
}

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$migrationPath = Join-Path $repoRoot 'database\migrations\0042_accounting_coa_stage1_audit_register.sql'
$proofPath = Join-Path $repoRoot 'tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\chart-of-accounts-0042-proof.sql'
$validatorPath = Join-Path $repoRoot 'scripts\ci\validate_coa_stage1_audit_0042.py'
$firstRunE2eScriptPath = Join-Path $repoRoot 'scripts\ci\Invoke-O46SetupCompletionE2E.ps1'
$manifestPath = Join-Path $repoRoot 'SHA256SUMS.txt'
$registryPath = Join-Path $repoRoot 'docs\data\MIGRATION_SEQUENCE_REGISTRY_FA.md'

if (-not (Test-Path -LiteralPath $migrationPath) -or
    -not (Test-Path -LiteralPath $proofPath) -or
    -not (Test-Path -LiteralPath $validatorPath) -or
    -not (Test-Path -LiteralPath $firstRunE2eScriptPath)) {
    throw 'COA 0042 migration, proof, static validator or first-run negative-scan script is missing.'
}
& python $validatorPath --migration $migrationPath --proof $proofPath --first-run-e2e-script $firstRunE2eScriptPath
if ($LASTEXITCODE -ne 0) { throw 'COA 0042 static integrity validation failed on Windows.' }

$actualSha = (Get-FileHash -LiteralPath $migrationPath -Algorithm SHA256).Hash.ToLowerInvariant()
$manifestMatches = @(Get-Content -LiteralPath $manifestPath | Where-Object {
    $_.EndsWith('  database/migrations/0042_accounting_coa_stage1_audit_register.sql', [StringComparison]::Ordinal)
})
if ($manifestMatches.Count -ne 1) { throw 'Expected exactly one Migration 0042 entry in SHA256SUMS.txt.' }
$manifestSha = ($manifestMatches[0] -split '\s+')[0]
if ($manifestSha -ne $actualSha) { throw 'COA 0042 SQL SHA-256 does not match SHA256SUMS.txt.' }

$registryMatches = @(Get-Content -LiteralPath $registryPath | Where-Object {
    $_.StartsWith('| 0042 |', [StringComparison]::Ordinal)
})
if ($registryMatches.Count -ne 1) { throw 'Expected exactly one Migration 0042 row in the migration sequence registry.' }
$registryLabel = 'SQL SHA-256 '
$registryLabelIndex = $registryMatches[0].IndexOf($registryLabel, [StringComparison]::Ordinal)
if ($registryLabelIndex -lt 0) { throw 'Migration 0042 registry row has no SQL SHA-256 value.' }
$registrySha = $registryMatches[0].Substring($registryLabelIndex + $registryLabel.Length + 1, 64)
$registryStatus = $registryMatches[0].Split('|')[4].Trim()
if ($registrySha -ne $actualSha -or $registryStatus -notmatch '^(?:AUTHORIZED_IN_PR|VERIFIED_DISPOSABLE)(?:\s|—|$)') {
    throw 'COA 0042 migration authorization/checksum is missing, stale, or inconsistent with the SQL file.'
}

$marker = & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d postgres -t -A -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid,'pg_database'),'') FROM pg_database WHERE datname='$DatabaseName';"
if ($LASTEXITCODE -ne 0 -or "$marker" -notmatch 'MDGSM_DISPOSABLE_TEST_DB') {
    throw 'Migration 0042 checksum proof requires the marked disposable database.'
}
$stored = & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT sha256 FROM mdgsm_migration_history WHERE migration_version=42;"
if ($LASTEXITCODE -ne 0 -or "$stored".Trim() -notmatch '^[0-9a-f]{64}$') {
    throw 'Migration 0042 checksum witness is missing or malformed.'
}
$original = "$stored".Trim()

$replayOutput = @(& dotnet run --project $MigratorProject --configuration Release --no-build --no-restore 2>&1)
$replayExitCode = $LASTEXITCODE
$replayText = $replayOutput -join [Environment]::NewLine
$replayOutput | ForEach-Object { Write-Host $_ }
if ($replayExitCode -ne 0 -or $replayText -notmatch 'newlyApplied=0;') {
    throw 'Migration 0042 exact replay did not report newlyApplied=0.'
}

$corrupted = $false
try {
    & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256=repeat('0',64) WHERE migration_version=42;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not tamper with the disposable Migration 0042 checksum witness.' }
    $corrupted = $true

    $runnerOutput = @(& dotnet run --project $MigratorProject --configuration Release --no-build --no-restore 2>&1)
    $runnerExitCode = $LASTEXITCODE
    $runnerOutput | ForEach-Object { Write-Host $_ }
    if ($runnerExitCode -eq 0 -or (($runnerOutput -join [Environment]::NewLine) -notmatch 'name or checksum mismatch')) {
        throw 'Migration runner did not reject a changed applied Migration 0042 checksum.'
    }
    Write-Host 'PASS: Migration runner rejects changed Migration 0042 checksum.' -ForegroundColor Green
}
finally {
    if ($corrupted) {
        & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256='$original' WHERE migration_version=42;"
        if ($LASTEXITCODE -ne 0) { throw 'Could not restore the disposable Migration 0042 checksum witness.' }
    }
}
