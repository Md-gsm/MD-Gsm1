[CmdletBinding()]
param(
 [Parameter(Mandatory=$true)][string]$PsqlPath,
 [Parameter(Mandatory=$true)][int]$Port,
 [Parameter(Mandatory=$true)][string]$DatabaseName,
 [Parameter(Mandatory=$true)][string]$MigratorProject
)
$ErrorActionPreference='Stop'
if($DatabaseName -notmatch '^mdgsm_ci_disposable_[0-9]+_[0-9]+$' -and $DatabaseName -notmatch '^mdgsm_identityaccess_disposable_[0-9]+_[0-9]+$'){
 throw "Refusing Migration 0046 checksum test on non-disposable database: $DatabaseName"
}
if([string]::IsNullOrWhiteSpace($env:ConnectionStrings__MDGsmDatabase)){throw 'Migration runner connection string is required.'}
if($env:MDGSM_MIGRATION_LOGIN_ROLE -cne 'migration_runner' -or $env:MDGSM_MIGRATION_OWNER_ROLE -cne 'mdgsm_schema_owner'){
 throw 'Migration 0046 replay requires the registered migration_runner/mdgsm_schema_owner role contract.'
}
if($env:ConnectionStrings__MDGsmDatabase -notmatch '(?i)(?:^|;)Username=migration_runner(?:;|$)'){
 throw 'Migration 0046 replay must authenticate as the dedicated migration_runner LOGIN.'
}
$repoRoot=(Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$migrationPath=Join-Path $repoRoot 'database\migrations\0046_accounting_coa_subledger_reconciliation.sql'
$proofPath=Join-Path $repoRoot 'tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\chart-of-accounts-0046-subledger-reconciliation-proof.sql'
$validatorPath=Join-Path $PSScriptRoot 'validate_coa_subledger_reconciliation_0046.py'
$manifestPath=Join-Path $repoRoot 'SHA256SUMS.txt'
$registryPath=Join-Path $repoRoot 'docs\data\MIGRATION_SEQUENCE_REGISTRY_FA.md'
$runnerPath=Join-Path $repoRoot 'scripts\Invoke-PostgreSQL18WindowsMigrationTest.ps1'
$personsWorkflowPath=Join-Path $repoRoot '.github\workflows\persons-module-gates.yml'
$o20WorkflowPath=Join-Path $repoRoot '.github\workflows\o20-database-security.yml'
$installerGuardPath=Join-Path $PSScriptRoot 'Invoke-O46SetupCompletionE2E.ps1'
$domainPath=Join-Path $repoRoot 'src\Modules\Accounting\Domain\SubledgerReconciliation.cs'
$testsPath=Join-Path $repoRoot 'tests\MDGsm.Domain.Tests\Accounting\SubledgerReconciliationTests.cs'
foreach($path in @($migrationPath,$proofPath,$validatorPath,$manifestPath,$registryPath,$runnerPath,$personsWorkflowPath,$o20WorkflowPath,$installerGuardPath,$domainPath,$testsPath)){
 if(-not(Test-Path -LiteralPath $path)){throw "Required COA 0046 file missing: $path"}
}
& python $validatorPath --migration $migrationPath --proof $proofPath --domain $domainPath --tests $testsPath --registry $registryPath --windows-runner $runnerPath --persons-workflow $personsWorkflowPath --o20-workflow $o20WorkflowPath --installer-guard $installerGuardPath
if($LASTEXITCODE -ne 0){throw 'COA 0046 static ownership/reconciliation validation failed on Windows.'}

$actualSha=(Get-FileHash -LiteralPath $migrationPath -Algorithm SHA256).Hash.ToLowerInvariant()
$manifestMatches=@(Get-Content -LiteralPath $manifestPath|Where-Object{$_.EndsWith('  database/migrations/0046_accounting_coa_subledger_reconciliation.sql',[StringComparison]::Ordinal)})
if($manifestMatches.Count -ne 1 -or ($manifestMatches[0]-split '\s+')[0] -ne $actualSha){throw 'COA 0046 SHA-256 differs from SHA256SUMS.txt.'}
$registryMatches=@(Get-Content -LiteralPath $registryPath|Where-Object{$_.StartsWith('| 0046 |',[StringComparison]::Ordinal)})
if($registryMatches.Count -ne 1){throw 'Expected one Migration 0046 registry row.'}
$registryShaMatch=[regex]::Match($registryMatches[0], 'SQL SHA-256 \x60([0-9a-f]{64})\x60')
if(-not $registryShaMatch.Success){throw 'Migration 0046 registry row has no exact SQL SHA-256 fingerprint.'}
$registryStatus=$registryMatches[0].Split('|')[4].Trim()
if($registryShaMatch.Groups[1].Value -ne $actualSha -or $registryStatus -notmatch '^(?:AUTHORIZED_IN_PR|VERIFIED_DISPOSABLE)(?:\s|—|$)'){throw 'Migration 0046 registry checksum/authorization is invalid.'}
$marker=& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d postgres -t -A -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid,'pg_database'),'') FROM pg_database WHERE datname='$DatabaseName';"
if($LASTEXITCODE -ne 0 -or "$marker" -notmatch 'MDGSM_DISPOSABLE_TEST_DB'){throw 'Migration 0046 checksum test requires the marked disposable database.'}

$stored=& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT sha256 FROM mdgsm_migration_history WHERE migration_version=46;"
if($LASTEXITCODE -ne 0 -or "$stored".Trim() -ne $actualSha){throw 'Migration 0046 checksum witness does not match the SQL bytes.'}
$history=& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;"
if($LASTEXITCODE -ne 0 -or "$history".Trim() -ne '40|49'){throw "Migration 0046 history is not complete: '$history'."}

$replay=@(& dotnet run --project $MigratorProject --configuration Release --no-build --no-restore 2>&1)
$replayExitCode=$LASTEXITCODE
$replayText=($replay | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
if($replayExitCode -ne 0 -or $replayText -notmatch 'newlyApplied=0;'){
 $safeReplay=@($replay | ForEach-Object { [string]$_ } | Where-Object { $_ -match '^(?:PASS: migration run completed;|FAIL: database migration runner stopped)' } | Select-Object -Last 4)
 if($safeReplay.Count -eq 0){$safeReplay=@('No allow-listed DbMigrator diagnostic line was emitted.')}
 throw ('Migration 0046 replay failed. ExitCode=' + $replayExitCode + '; Diagnostics=' + ($safeReplay -join ' | '))
}
$original="$stored".Trim()
$corrupted=$false
try{
 & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256=repeat('0',64) WHERE migration_version=46;"
 if($LASTEXITCODE -ne 0){throw 'Could not corrupt disposable Migration 0046 checksum witness.'}
 $corrupted=$true
 $result=@(& dotnet run --project $MigratorProject --configuration Release --no-build --no-restore 2>&1)
 $resultExitCode=$LASTEXITCODE
 $resultText=($result | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
 if($resultExitCode -eq 0 -or $resultText -notmatch 'name or checksum mismatch'){
  $safeResult=@($result | ForEach-Object { [string]$_ } | Where-Object { $_ -match '^(?:PASS: migration run completed;|FAIL: database migration runner stopped)' } | Select-Object -Last 4)
  if($safeResult.Count -eq 0){$safeResult=@('No allow-listed DbMigrator diagnostic line was emitted.')}
  throw ('Changed Migration 0046 checksum was not rejected. ExitCode=' + $resultExitCode + '; Diagnostics=' + ($safeResult -join ' | '))
 }
 Write-Host 'PASS: Migration runner rejects changed Migration 0046 checksum.' -ForegroundColor Green
}
finally{
 if($corrupted){
  & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256='$original' WHERE migration_version=46;"
  if($LASTEXITCODE -ne 0){throw 'Could not restore disposable Migration 0046 checksum witness.'}
 }
}
