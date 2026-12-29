[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$PsqlPath,
    [Parameter(Mandatory=$true)][int]$Port,
    [Parameter(Mandatory=$true)][string]$DatabaseName,
    [Parameter(Mandatory=$true)][string]$MigratorProject
)
$ErrorActionPreference = 'Stop'

if ($DatabaseName -notmatch '^mdgsm_ci_disposable_[0-9]+_[0-9]+$' -and
    $DatabaseName -notmatch '^mdgsm_identityaccess_disposable_[0-9]+_[0-9]+$') {
    throw "Refusing Migration 0058 checksum proof on non-disposable database: $DatabaseName"
}
if ([string]::IsNullOrWhiteSpace($env:ConnectionStrings__MDGsmDatabase)) {
    throw 'Migration runner connection string is required.'
}
if ($env:MDGSM_MIGRATION_LOGIN_ROLE -cne 'migration_runner' -or
    $env:MDGSM_MIGRATION_OWNER_ROLE -cne 'mdgsm_schema_owner' -or
    $env:ConnectionStrings__MDGsmDatabase -notmatch '(?i)(?:^|;)Username=migration_runner(?:;|$)') {
    throw 'Migration 0058 checksum proof requires the registered migration_runner/mdgsm_schema_owner role contract.'
}

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$migrationPath = Join-Path $repoRoot 'database\migrations\0058_accounting_coa_effective_access_read_model.sql'
$manifestPath = Join-Path $repoRoot 'SHA256SUMS.txt'
$registryPath = Join-Path $repoRoot 'docs\data\MIGRATION_SEQUENCE_REGISTRY_FA.md'
$runtimeGrantPath = Join-Path $repoRoot 'database\operations\accounting-first-run-runtime-role-grants.sql'
$runtimeProofPath = Join-Path $repoRoot 'tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\chart-of-accounts-effective-access-0058-proof.sql'
foreach ($file in @($migrationPath,$manifestPath,$registryPath,$runtimeGrantPath,$runtimeProofPath)) {
    if (-not (Test-Path -LiteralPath $file)) { throw "Required COA 0058 file missing: $file" }
}

$actualSha = (Get-FileHash -LiteralPath $migrationPath -Algorithm SHA256).Hash.ToLowerInvariant()
$manifestMatches = @(Get-Content -LiteralPath $manifestPath | Where-Object {
    $_.EndsWith('  database/migrations/0058_accounting_coa_effective_access_read_model.sql',[StringComparison]::Ordinal)
})
if ($manifestMatches.Count -ne 1 -or ($manifestMatches[0] -split '\s+')[0] -ne $actualSha) {
    throw 'Migration 0058 SHA-256 differs from SHA256SUMS.txt.'
}

$registryMatches = @(Get-Content -LiteralPath $registryPath | Where-Object {
    $_.StartsWith('| 0058 |',[StringComparison]::Ordinal)
})
if ($registryMatches.Count -ne 1) { throw 'Expected exactly one Migration 0058 registry row.' }
$registryShaMatch = [regex]::Match($registryMatches[0], 'SQL SHA-256 `([0-9a-f]{64})`')
$registryStatus = $registryMatches[0].Split('|')[4].Trim()
if (-not $registryShaMatch.Success -or $registryShaMatch.Groups[1].Value -ne $actualSha -or
    $registryStatus -notmatch '^AUTHORIZED_IN_PR(?:\s|—|$)') {
    throw 'Migration 0058 registry checksum or authorization state is invalid.'
}

$marker = & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d postgres -t -A -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid,'pg_database'),'') FROM pg_database WHERE datname='$DatabaseName';"
if ($LASTEXITCODE -ne 0 -or "$marker" -notmatch 'MDGSM_DISPOSABLE_TEST_DB') {
    throw 'Migration 0058 checksum proof requires the marked disposable PostgreSQL database.'
}
$stored = & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT sha256 FROM mdgsm_migration_history WHERE migration_version=58;"
if ($LASTEXITCODE -ne 0 -or "$stored".Trim() -ne $actualSha) {
    throw 'Migration 0058 checksum witness does not match the SQL bytes.'
}
$history = & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;"
if ($LASTEXITCODE -ne 0 -or "$history".Trim() -ne '49|58') {
    throw "Migration 0058 history is not complete after the 0058 access projection: '$history'."
}

$replay = @(& dotnet run --project $MigratorProject --configuration Release --no-build --no-restore 2>&1)
$replayExit = $LASTEXITCODE
$replayText = ($replay | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
if ($replayExit -ne 0 -or $replayText -notmatch 'newlyApplied=0;') {
    throw 'Migration 0058 replay is not idempotent.'
}

$originalSha = "$stored".Trim()
$corrupted = $false
try {
    & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256=repeat('0',64) WHERE migration_version=58;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not corrupt the disposable Migration 0058 checksum witness.' }
    $corrupted = $true

    $result = @(& dotnet run --project $MigratorProject --configuration Release --no-build --no-restore 2>&1)
    $resultExit = $LASTEXITCODE
    $resultText = ($result | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
    if ($resultExit -eq 0 -or $resultText -notmatch 'name or checksum mismatch') {
        throw 'Changed Migration 0058 checksum was not rejected by the application migration runner.'
    }
    Write-Host 'PASS: Migration runner rejects changed Migration 0058 checksum.' -ForegroundColor Green
}
finally {
    if ($corrupted) {
        & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256='$originalSha' WHERE migration_version=58;"
        if ($LASTEXITCODE -ne 0) {
            throw 'Could not restore the disposable Migration 0058 checksum witness.'
        }
    }
}
