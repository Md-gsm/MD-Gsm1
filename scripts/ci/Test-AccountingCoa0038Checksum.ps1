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
