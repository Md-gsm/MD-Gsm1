[CmdletBinding()]
param(
 [Parameter(Mandatory=$true)][string]$PsqlPath,
 [Parameter(Mandatory=$true)][int]$Port,
 [Parameter(Mandatory=$true)][string]$DatabaseName,
 [Parameter(Mandatory=$true)][string]$MigratorProject
)
$ErrorActionPreference='Stop'
if($DatabaseName -notmatch '^mdgsm_ci_disposable_[0-9]+_[0-9]+$'){throw "Refusing Migration 0043 checksum test on non-disposable database: $DatabaseName"}
if([string]::IsNullOrWhiteSpace($env:ConnectionStrings__MDGsmDatabase)){throw 'Migration runner connection string is required.'}
$repoRoot=(Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$migrationPath=Join-Path $repoRoot 'database\migrations\0043_accounting_coa_account_hierarchy.sql'
$proofPath=Join-Path $repoRoot 'tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\chart-of-accounts-0043-hierarchy-proof.sql'
$validatorPath=Join-Path $repoRoot 'scripts\ci\validate_coa_hierarchy_0043.py'
$manifestPath=Join-Path $repoRoot 'SHA256SUMS.txt'
$registryPath=Join-Path $repoRoot 'docs\data\MIGRATION_SEQUENCE_REGISTRY_FA.md'
$runnerPath=Join-Path $PSScriptRoot '..\Invoke-PostgreSQL18WindowsMigrationTest.ps1'
$workflowPath=Join-Path $repoRoot '.github\workflows\persons-module-gates.yml'
$domainDefinitionPath=Join-Path $repoRoot 'src\Modules\Accounting\Domain\AccountDefinition.cs'
$domainValidatorPath=Join-Path $repoRoot 'src\Modules\Accounting\Domain\AccountRegistryValidator.cs'
$domainTestsPath=Join-Path $repoRoot 'tests\MDGsm.Domain.Tests\Accounting\AccountRegistryValidatorTests.cs'
foreach($path in @($migrationPath,$proofPath,$validatorPath,$manifestPath,$registryPath,$runnerPath,$workflowPath,$domainDefinitionPath,$domainValidatorPath,$domainTestsPath)){
 if(-not(Test-Path -LiteralPath $path)){throw "Required COA 0043 file missing: $path"}
}
& python $validatorPath --migration $migrationPath --proof $proofPath --windows-runner $runnerPath --workflow $workflowPath --registry $registryPath --domain-definition $domainDefinitionPath --domain-validator $domainValidatorPath --domain-tests $domainTestsPath
if($LASTEXITCODE -ne 0){throw 'COA 0043 static hierarchy validation failed on Windows.'}
$actualSha=(Get-FileHash -LiteralPath $migrationPath -Algorithm SHA256).Hash.ToLowerInvariant()
$manifestMatches=@(Get-Content -LiteralPath $manifestPath|Where-Object{$_.EndsWith('  database/migrations/0043_accounting_coa_account_hierarchy.sql',[StringComparison]::Ordinal)})
if($manifestMatches.Count -ne 1 -or ($manifestMatches[0]-split '\s+')[0] -ne $actualSha){throw 'COA 0043 SHA-256 differs from SHA256SUMS.txt.'}
$registryMatches=@(Get-Content -LiteralPath $registryPath|Where-Object{$_.StartsWith('| 0043 |',[StringComparison]::Ordinal)})
if($registryMatches.Count -ne 1){throw 'Expected one Migration 0043 registry row.'}
$shaIndex=$registryMatches[0].IndexOf('SQL SHA-256 ',[StringComparison]::Ordinal)
$registrySha=$registryMatches[0].Substring($shaIndex+12,64)
$registryStatus=$registryMatches[0].Split('|')[4].Trim()
if($registrySha -ne $actualSha -or $registryStatus -notmatch '^(?:AUTHORIZED_IN_PR|VERIFIED_DISPOSABLE)(?:\s|—|$)'){throw 'Migration 0043 registry checksum/authorization is invalid.'}
$marker=& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d postgres -t -A -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid,'pg_database'),'') FROM pg_database WHERE datname='$DatabaseName';"
if($LASTEXITCODE -ne 0 -or "$marker" -notmatch 'MDGSM_DISPOSABLE_TEST_DB'){throw 'Migration 0043 checksum test requires the marked disposable database.'}
$stored=& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT sha256 FROM mdgsm_migration_history WHERE migration_version=43;"
if($LASTEXITCODE -ne 0 -or "$stored".Trim() -notmatch '^[0-9a-f]{64}$'){throw 'Migration 0043 checksum witness is missing.'}
$original="$stored".Trim()
$replay=@(& dotnet run --project $MigratorProject --configuration Release --no-build --no-restore 2>&1)
if($LASTEXITCODE -ne 0 -or (($replay -join [Environment]::NewLine) -notmatch 'newlyApplied=0;')){throw 'Migration 0043 replay is not idempotent.'}
$corrupted=$false
try{
 & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256=repeat('0',64) WHERE migration_version=43;"
 if($LASTEXITCODE -ne 0){throw 'Could not corrupt disposable checksum witness.'}
 $corrupted=$true
 $result=@(& dotnet run --project $MigratorProject --configuration Release --no-build --no-restore 2>&1)
 if($LASTEXITCODE -eq 0 -or (($result -join [Environment]::NewLine) -notmatch 'name or checksum mismatch')){throw 'Changed Migration 0043 checksum was not rejected.'}
 Write-Host 'PASS: Migration runner rejects changed Migration 0043 checksum.' -ForegroundColor Green
}
finally{
 if($corrupted){
  & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256='$original' WHERE migration_version=43;"
  if($LASTEXITCODE -ne 0){throw 'Could not restore disposable checksum witness.'}
 }
}
