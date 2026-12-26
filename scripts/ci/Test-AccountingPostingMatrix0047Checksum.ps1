[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$PsqlPath,
    [Parameter(Mandatory=$true)][int]$Port,
    [Parameter(Mandatory=$true)][string]$DatabaseName,
    [Parameter(Mandatory=$true)][string]$MigratorProject
)
$ErrorActionPreference='Stop'
if($DatabaseName -notmatch '^mdgsm_ci_disposable_[0-9]+_[0-9]+$' -and $DatabaseName -notmatch '^mdgsm_identityaccess_disposable_[0-9]+_[0-9]+$'){
    throw "Refusing Migration 0047 checksum test on non-disposable database: $DatabaseName"
}
if([string]::IsNullOrWhiteSpace($env:ConnectionStrings__MDGsmDatabase)){throw 'Migration runner connection string is required.'}
if($env:MDGSM_MIGRATION_LOGIN_ROLE -cne 'migration_runner' -or $env:MDGSM_MIGRATION_OWNER_ROLE -cne 'mdgsm_schema_owner'){
    throw 'Migration 0047 replay requires the registered migration_runner/mdgsm_schema_owner role contract.'
}
if($env:ConnectionStrings__MDGsmDatabase -notmatch '(?i)(?:^|;)Username=migration_runner(?:;|$)'){
    throw 'Migration 0047 replay must authenticate as the dedicated migration_runner LOGIN.'
}
$repoRoot=(Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$migrationPath=Join-Path $repoRoot 'database\migrations\0047_accounting_coa_posting_matrix_design.sql'
$matrixPath=Join-Path $repoRoot 'src\Modules\Accounting\Domain\PostingMatrix\coa-7b-v1.json'
$proofPath=Join-Path $repoRoot 'tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\chart-of-accounts-0047-posting-matrix-proof.sql'
$validatorPath=Join-Path $PSScriptRoot 'validate_accounting_posting_matrix_0047.py'
$manifestPath=Join-Path $repoRoot 'SHA256SUMS.txt'
$registryPath=Join-Path $repoRoot 'docs\data\MIGRATION_SEQUENCE_REGISTRY_FA.md'
$runnerPath=Join-Path $repoRoot 'scripts\Invoke-PostgreSQL18WindowsMigrationTest.ps1'
$personsWorkflowPath=Join-Path $repoRoot '.github\workflows\persons-module-gates.yml'
$o20WorkflowPath=Join-Path $repoRoot '.github\workflows\o20-database-security.yml'
$domainPath=Join-Path $repoRoot 'src\Modules\Accounting\Domain\PostingMatrixDesign.cs'
$domainProjectPath=Join-Path $repoRoot 'src\Modules\Accounting\Domain\MDGsm.Accounting.Domain.csproj'
$testsPath=Join-Path $repoRoot 'tests\MDGsm.Domain.Tests\Accounting\PostingMatrixDesignTests.cs'
$files=@($migrationPath,$matrixPath,$proofPath,$validatorPath,$manifestPath,$registryPath,$runnerPath,$personsWorkflowPath,$o20WorkflowPath,$domainPath,$domainProjectPath,$testsPath)
foreach($path in $files){if(-not(Test-Path -LiteralPath $path)){throw "Required COA 0047 file missing: $path"}}

& python $validatorPath --matrix $matrixPath --migration $migrationPath --proof $proofPath --domain $domainPath --domain-project $domainProjectPath --tests $testsPath --registry $registryPath --manifest $manifestPath --windows-runner $runnerPath --windows-checksum $PSCommandPath --persons-workflow $personsWorkflowPath --o20-workflow $o20WorkflowPath --installer-provision (Join-Path $repoRoot 'installer\Provision-MDGsmCentralDatabase.ps1') --installer-apply (Join-Path $repoRoot 'installer\Apply-MDGsmApplicationMigrations.ps1') --windows-service-tests (Join-Path $repoRoot 'scripts\Test-WindowsServiceInstaller.ps1') --disposable-script (Join-Path $repoRoot 'scripts\Start-MDGsm-DisposableTest.ps1') --smoke-script (Join-Path $repoRoot 'scripts\Invoke-Stage7-PostgresSmokeTest.ps1') --validator-0043 (Join-Path $PSScriptRoot 'validate_coa_hierarchy_0043.py') --shell-0044 (Join-Path $PSScriptRoot 'test_accounting_coa_0044.sh') --shell-0045 (Join-Path $PSScriptRoot 'test_accounting_coa_0045.sh') --shell-0046 (Join-Path $PSScriptRoot 'test_accounting_coa_0046.sh') --checksum-0045 (Join-Path $PSScriptRoot 'Test-AccountingCoa0045Checksum.ps1') --checksum-0046 (Join-Path $PSScriptRoot 'Test-AccountingCoa0046Checksum.ps1') --organization-tests (Join-Path $repoRoot 'tests\MDGsm.Domain.Tests\Organization\FirstRunOrganizationPostgresIntegrationTests.cs')
if($LASTEXITCODE -ne 0){throw 'COA 0047 static Posting Matrix validation failed on Windows.'}

$actualSha=(Get-FileHash -LiteralPath $migrationPath -Algorithm SHA256).Hash.ToLowerInvariant()
$matrixSha=(Get-FileHash -LiteralPath $matrixPath -Algorithm SHA256).Hash.ToLowerInvariant()
$manifestMatches=@(Get-Content -LiteralPath $manifestPath|Where-Object{$_.EndsWith('  database/migrations/0047_accounting_coa_posting_matrix_design.sql',[StringComparison]::Ordinal)})
$matrixManifestMatches=@(Get-Content -LiteralPath $manifestPath|Where-Object{$_.EndsWith('  src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v1.json',[StringComparison]::Ordinal)})
if($manifestMatches.Count -ne 1 -or ($manifestMatches[0]-split '\s+')[0] -ne $actualSha){throw 'COA 0047 migration SHA-256 differs from SHA256SUMS.txt.'}
if($matrixManifestMatches.Count -ne 1 -or ($matrixManifestMatches[0]-split '\s+')[0] -ne $matrixSha){throw 'COA 7B JSON source SHA-256 differs from SHA256SUMS.txt.'}
$registryMatches=@(Get-Content -LiteralPath $registryPath|Where-Object{$_.StartsWith('| 0047 |',[StringComparison]::Ordinal)})
if($registryMatches.Count -ne 1){throw 'Expected one Migration 0047 registry row.'}
$registryShaMatch=[regex]::Match($registryMatches[0], 'SQL SHA-256 \x60([0-9a-f]{64})\x60')
if(-not $registryShaMatch.Success -or $registryShaMatch.Groups[1].Value -ne $actualSha){throw 'Migration 0047 registry checksum is invalid.'}
$registryStatus=$registryMatches[0].Split('|')[4].Trim()
if($registryStatus -notmatch '^AUTHORIZED_IN_PR(?:\s|—|$)'){throw 'Migration 0047 registry authorization status is invalid.'}

$marker=& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d postgres -t -A -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid,'pg_database'),'') FROM pg_database WHERE datname='$DatabaseName';"
if($LASTEXITCODE -ne 0 -or "$marker" -notmatch 'MDGSM_DISPOSABLE_TEST_DB'){throw 'Migration 0047 checksum test requires the marked disposable database.'}
$stored=& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT sha256 FROM mdgsm_migration_history WHERE migration_version=47;"
if($LASTEXITCODE -ne 0 -or "$stored".Trim() -ne $actualSha){throw 'Migration 0047 checksum witness does not match the SQL bytes.'}
$history=& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;"
if($LASTEXITCODE -ne 0 -or "$history".Trim() -ne '40|49'){throw "Migration 0047 history is not complete: '$history'."}

$replay=@(& dotnet run --project $MigratorProject --configuration Release --no-build --no-restore 2>&1)
$replayExitCode=$LASTEXITCODE
$replayText=($replay|ForEach-Object{[string]$_}) -join [Environment]::NewLine
if($replayExitCode -ne 0 -or $replayText -notmatch 'newlyApplied=0;'){throw 'Migration 0047 replay is not idempotent.'}
$original="$stored".Trim()
$corrupted=$false
try{
    & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256=repeat('0',64) WHERE migration_version=47;"
    if($LASTEXITCODE -ne 0){throw 'Could not corrupt disposable Migration 0047 checksum witness.'}
    $corrupted=$true
    $result=@(& dotnet run --project $MigratorProject --configuration Release --no-build --no-restore 2>&1)
    $resultExitCode=$LASTEXITCODE
    $resultText=($result|ForEach-Object{[string]$_}) -join [Environment]::NewLine
    if($resultExitCode -eq 0 -or $resultText -notmatch 'name or checksum mismatch'){throw 'Changed Migration 0047 checksum was not rejected.'}
    Write-Host 'PASS: Migration runner rejects changed Migration 0047 checksum.' -ForegroundColor Green
}
finally{
    if($corrupted){
        & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256='$original' WHERE migration_version=47;"
        if($LASTEXITCODE -ne 0){throw 'Could not restore disposable Migration 0047 checksum witness.'}
    }
}
