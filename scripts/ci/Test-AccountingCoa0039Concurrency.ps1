[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$PsqlPath,
    [Parameter(Mandatory=$true)][int]$Port,
    [Parameter(Mandatory=$true)][string]$DatabaseName
)
$ErrorActionPreference = 'Stop'
if ($DatabaseName -notmatch '^mdgsm_ci_disposable_[0-9]+_[0-9]+$') {
    throw "Refusing COA 0039 concurrency proof on non-disposable database: $DatabaseName"
}
$firstSql = Join-Path $PSScriptRoot '..\..\tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\coa-0039-concurrency-first.sql'
$secondSql = Join-Path $PSScriptRoot '..\..\tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\coa-0039-concurrency-second.sql'
if (-not (Test-Path -LiteralPath $firstSql) -or -not (Test-Path -LiteralPath $secondSql)) {
    throw 'COA 0039 concurrency SQL proof files are missing.'
}
$temp = Join-Path $env:RUNNER_TEMP ('coa0039-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $temp | Out-Null
try {
    $firstOut = Join-Path $temp 'first.out'
    $firstErr = Join-Path $temp 'first.err'
    $secondOut = Join-Path $temp 'second.out'
    $secondErr = Join-Path $temp 'second.err'
    $firstArgs = "-h 127.0.0.1 -p $Port -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -f `"$firstSql`""
    $first = Start-Process -FilePath $PsqlPath -ArgumentList $firstArgs -PassThru -NoNewWindow -RedirectStandardOutput $firstOut -RedirectStandardError $firstErr
    $locked = $false
    for ($attempt = 0; $attempt -lt 50; $attempt++) {
        $active = & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pg_stat_activity WHERE datname=current_database() AND state='active' AND query LIKE 'SELECT pg_sleep(5)%';"
        if ($LASTEXITCODE -eq 0 -and "$active".Trim() -eq '1') { $locked = $true; break }
        Start-Sleep -Milliseconds 100
    }
    if (-not $locked) {
        Stop-Process -Id $first.Id -Force -ErrorAction SilentlyContinue
        throw 'First COA 0039 concurrent writer did not reach its lock-holding phase.'
    }
    $secondArgs = "-h 127.0.0.1 -p $Port -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -f `"$secondSql`""
    $second = Start-Process -FilePath $PsqlPath -ArgumentList $secondArgs -PassThru -NoNewWindow -RedirectStandardOutput $secondOut -RedirectStandardError $secondErr -Wait
    $first.WaitForExit()
    if ($first.ExitCode -ne 0) { throw "First COA 0039 writer failed: $(Get-Content -Raw $firstErr)" }
    if ($second.ExitCode -eq 0) { throw 'Second concurrent COA 0039 writer unexpectedly accepted the duplicate version.' }
    $secondError = Get-Content -Raw $secondErr
    if ($secondError -notmatch 'definition version must advance exactly once') {
        throw "Second COA 0039 writer failed for an unexpected reason: $secondError"
    }
    $state = & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(definition_version)::text FROM accounting.coa_account_definitions WHERE account_code='2101';"
    $expectedState = & $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT max(definition_version)::text || '|' || max(definition_version)::text FROM accounting.coa_account_definitions WHERE account_code='2101';"
    if ($LASTEXITCODE -ne 0 -or "$state".Trim() -ne "$expectedState".Trim()) { throw "Concurrent version state mismatch: expected '$expectedState', found '$state'." }
    Write-Host 'PASS: PostgreSQL 18 concurrent COA 0039 definition writers are serialized.' -ForegroundColor Green
}
finally {
    if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Recurse -Force }
}
