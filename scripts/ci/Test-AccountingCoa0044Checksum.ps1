[CmdletBinding()]
param(
 [Parameter(Mandatory=$true)][string]$PsqlPath,
 [Parameter(Mandatory=$true)][int]$Port,
 [Parameter(Mandatory=$true)][string]$DatabaseName,
 [Parameter(Mandatory=$true)][string]$MigratorProject
)
$ErrorActionPreference='Stop'
if($DatabaseName -notmatch '^mdgsm_ci_disposable_[0-9]+_[0-9]+$' -and $DatabaseName -notmatch '^mdgsm_identityaccess_disposable_[0-9]+_[0-9]+$'){
 throw "Refusing Migration 0044 checksum test on non-disposable database: $DatabaseName"
}
if([string]::IsNullOrWhiteSpace($env:ConnectionStrings__MDGsmDatabase)){throw 'Migration runner connection string is required.'}
$repoRoot=(Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$migrationPath=Join-Path $repoRoot 'database\migrations\0044_accounting_coa_canonical_features.sql'
$proofPath=Join-Path $repoRoot 'tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\chart-of-accounts-0044-canonical-features-proof.sql'
$validatorPath=Join-Path $repoRoot 'scripts\ci\validate_coa_canonical_features_0044.py'
$manifestPath=Join-Path $repoRoot 'SHA256SUMS.txt'
$registryPath=Join-Path $repoRoot 'docs\data\MIGRATION_SEQUENCE_REGISTRY_FA.md'
$runnerPath=Join-Path $PSScriptRoot '..\Invoke-PostgreSQL18WindowsMigrationTest.ps1'
$workflowPath=Join-Path $repoRoot '.github\workflows\persons-module-gates.yml'
$domainDefinitionPath=Join-Path $repoRoot 'src\Modules\Accounting\Domain\AccountDefinition.cs'
$domainTestsPath=Join-Path $repoRoot 'tests\MDGsm.Domain.Tests\Accounting\AccountCanonicalGateTests.cs'
foreach($path in @($migrationPath,$proofPath,$validatorPath,$manifestPath,$registryPath,$runnerPath,$workflowPath,$domainDefinitionPath,$domainTestsPath)){
 if(-not(Test-Path -LiteralPath $path)){throw "Required COA 0044 file missing: $path"}
}
& python $validatorPath --migration $migrationPath --proof $proofPath --domain-definition $domainDefinitionPath --domain-tests $domainTestsPath --registry $registryPath --windows-runner $runnerPath --workflow $workflowPath
if($LASTEXITCODE -ne 0){throw 'COA 0044 static canonical-feature validation failed on Windows.'}

$actualSha=(Get-FileHash -LiteralPath $migrationPath -Algorithm SHA256).Hash.ToLowerInvariant()
$manifestMatches=@(Get-Content -LiteralPath $manifestPath|Where-Object{$_.EndsWith('  database/migrations/0044_accounting_coa_canonical_features.sql',[StringComparison]::Ordinal)})
if($manifestMatches.Count -ne 1 -or ($manifestMatches[0]-split '\s+')[0] -ne $actualSha){throw 'COA 0044 SHA-256 differs from SHA256SUMS.txt.'}
$registryMatches=@(Get-Content -LiteralPath $registryPath|Where-Object{$_.StartsWith('| 0044 |',[StringComparison]::Ordinal)})
if($registryMatches.Count -ne 1){throw 'Expected one Migration 0044 registry row.'}
$shaIndex=$registryMatches[0].IndexOf('SQL SHA-256 ',[StringComparison]::Ordinal)
$registrySha=$registryMatches[0].Substring($shaIndex+13,64)
$registryStatus=$registryMatches[0].Split('|')[4].Trim()
if($registrySha -ne $actualSha -or $registryStatus -notmatch '^(?:AUTHORIZED_IN_PR|VERIFIED_DISPOSABLE)(?:\s|—|$)'){throw 'Migration 0044 registry checksum/authorization is invalid.'}
$marker=& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d postgres -t -A -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid,'pg_database'),'') FROM pg_database WHERE datname='$DatabaseName';"
if($LASTEXITCODE -ne 0 -or "$marker" -notmatch 'MDGSM_DISPOSABLE_TEST_DB'){throw 'Migration 0044 checksum test requires the marked disposable database.'}

$stored=& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT sha256 FROM mdgsm_migration_history WHERE migration_version=44;"
if($LASTEXITCODE -ne 0 -or "$stored".Trim() -ne $actualSha){throw 'Migration 0044 checksum witness does not match the SQL bytes.'}
$history=& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;"
if($LASTEXITCODE -ne 0 -or "$history".Trim() -ne '36|45'){throw "Migration 0044 history is not complete: '$history'."}

$replay=@(& dotnet run --project $MigratorProject --configuration Release --no-build --no-restore 2>&1)
if($LASTEXITCODE -ne 0 -or (($replay -join [Environment]::NewLine) -notmatch 'newlyApplied=0;')){throw 'Migration 0044 replay is not idempotent.'}
$original="$stored".Trim()
$corrupted=$false
try{
 & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256=repeat('0',64) WHERE migration_version=44;"
 if($LASTEXITCODE -ne 0){throw 'Could not corrupt disposable Migration 0044 checksum witness.'}
 $corrupted=$true
 $result=@(& dotnet run --project $MigratorProject --configuration Release --no-build --no-restore 2>&1)
 if($LASTEXITCODE -eq 0 -or (($result -join [Environment]::NewLine) -notmatch 'name or checksum mismatch')){throw 'Changed Migration 0044 checksum was not rejected.'}
 Write-Host 'PASS: Migration runner rejects changed Migration 0044 checksum.' -ForegroundColor Green
}
finally{
 if($corrupted){
  & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256='$original' WHERE migration_version=44;"
  if($LASTEXITCODE -ne 0){throw 'Could not restore disposable Migration 0044 checksum witness.'}
 }
}
