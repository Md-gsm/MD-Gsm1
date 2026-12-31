[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$PsqlPath,
    [Parameter(Mandatory=$true)][int]$Port,
    [Parameter(Mandatory=$true)][string]$DatabaseName
)
$ErrorActionPreference = 'Stop'

if ($DatabaseName -notmatch '^mdgsm_ci_disposable_[0-9]+_[0-9]+$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$firstSql = Join-Path $root 'tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\coa-conflict-resolution-0062-concurrency-first.sql'
$secondSql = Join-Path $root 'tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\coa-conflict-resolution-0062-concurrency-second.sql'
foreach ($file in @($firstSql,$secondSql)) {
    if (-not (Test-Path -LiteralPath $file)) { throw "Migration 0062 concurrency fixture is missing: $file" }
}

$temp = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $temp | Out-Null
$firstOut = Join-Path $temp 'first.stdout.log'
$firstErr = Join-Path $temp 'first.stderr.log'
$secondOut = Join-Path $temp 'second.stdout.log'
$secondErr = Join-Path $temp 'second.stderr.log'
$firstProcess = $null
try {
    $arguments = @('-X','-h','127.0.0.1','-p',"$Port",'-U','postgres','-d',$DatabaseName,'-v','ON_ERROR_STOP=1','-f',$firstSql)
    $firstProcess = Start-Process -FilePath $PsqlPath -ArgumentList $arguments -PassThru -NoNewWindow -RedirectStandardOutput $firstOut -RedirectStandardError $firstErr
    $lockHeld = $false
    for ($attempt = 0; $attempt -lt 100; $attempt++) {
        $firstProcess.Refresh()
        if ($firstProcess.HasExited) {
            throw "Migration 0062 concurrency winner exited before acquiring the shared account lock. $((Get-Content $firstOut -Raw -ErrorAction SilentlyContinue)) $((Get-Content $firstErr -Raw -ErrorAction SilentlyContinue))"
        }

        $lockProbe = & $PsqlPath -X -t -A -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -c "SELECT NOT pg_try_advisory_xact_lock(hashtext('110701'),370037);"
        $probeExitCode = $LASTEXITCODE
        if ($probeExitCode -ne 0) { throw "Migration 0062 advisory-lock readiness probe failed: $lockProbe" }
        if ("$lockProbe".Trim() -eq 't') {
            $lockHeld = $true
            break
        }
        Start-Sleep -Milliseconds 200
    }
    if (-not $lockHeld) {
        throw "Migration 0062 concurrency winner did not acquire the expected shared account lock within 20 seconds. $((Get-Content $firstOut -Raw -ErrorAction SilentlyContinue)) $((Get-Content $firstErr -Raw -ErrorAction SilentlyContinue))"
    }

    & $PsqlPath -X -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -f $secondSql 1> $secondOut 2> $secondErr
    if ($LASTEXITCODE -ne 0) {
        throw "Migration 0062 concurrency loser failed: $((Get-Content $secondOut -Raw -ErrorAction SilentlyContinue)) $((Get-Content $secondErr -Raw -ErrorAction SilentlyContinue))"
    }

    $firstProcess.WaitForExit()
    if ($firstProcess.ExitCode -ne 0) {
        throw "Migration 0062 concurrency winner failed: $((Get-Content $firstOut -Raw -ErrorAction SilentlyContinue)) $((Get-Content $firstErr -Raw -ErrorAction SilentlyContinue))"
    }
    $secondText = (Get-Content $secondOut -Raw -ErrorAction SilentlyContinue) + (Get-Content $secondErr -Raw -ErrorAction SilentlyContinue)
    if ($secondText -notmatch 'PASS: Migration 0062 stale evidence waited') {
        throw "Migration 0062 two-session stale-evidence proof marker is missing: $secondText"
    }
    Write-Host 'PASS: Migration 0062 PostgreSQL 18 Windows two-session shared advisory-lock race; stale AccountDefinition evidence was rejected.' -ForegroundColor Green
}
finally {
    if ($null -ne $firstProcess) {
        $firstProcess.Refresh()
        if (-not $firstProcess.HasExited) {
            try { Stop-Process -Id $firstProcess.Id -Force -ErrorAction SilentlyContinue } catch { }
        }
    }
    Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
}
) {
    throw "Refusing Migration 0062 concurrency proof on non-disposable database: $DatabaseName"
}

$databaseMarker = (& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d postgres -t -A -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid,'pg_database'),'') FROM pg_database WHERE datname='$DatabaseName';").Trim()
if ($LASTEXITCODE -ne 0 -or $databaseMarker -notlike 'MDGSM_DISPOSABLE_TEST_DB;*') {
    throw 'Migration 0062 concurrency proof requires the explicit run-scoped disposable database marker.'
}
$serverMajor = (& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT current_setting('server_version_num')::integer / 10000;").Trim()
if ($LASTEXITCODE -ne 0 -or $serverMajor -cne '18') {
    throw "Migration 0062 concurrency proof requires PostgreSQL 18; found '$serverMajor'."
}
$history = (& $PsqlPath -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -t -A -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;").Trim()
if ($LASTEXITCODE -ne 0 -or $history -cne '53|62') {
    throw "Migration 0062 concurrency proof requires exact migration history 53|62; found '$history'."
}
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$firstSql = Join-Path $root 'tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\coa-conflict-resolution-0062-concurrency-first.sql'
$secondSql = Join-Path $root 'tests\MDGsm.Domain.Tests\Accounting\PostgreSQL\coa-conflict-resolution-0062-concurrency-second.sql'
foreach ($file in @($firstSql,$secondSql)) {
    if (-not (Test-Path -LiteralPath $file)) { throw "Migration 0062 concurrency fixture is missing: $file" }
}

$temp = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $temp | Out-Null
$firstOut = Join-Path $temp 'first.stdout.log'
$firstErr = Join-Path $temp 'first.stderr.log'
$secondOut = Join-Path $temp 'second.stdout.log'
$secondErr = Join-Path $temp 'second.stderr.log'
$firstProcess = $null
try {
    $arguments = @('-X','-h','127.0.0.1','-p',"$Port",'-U','postgres','-d',$DatabaseName,'-v','ON_ERROR_STOP=1','-f',$firstSql)
    $firstProcess = Start-Process -FilePath $PsqlPath -ArgumentList $arguments -PassThru -NoNewWindow -RedirectStandardOutput $firstOut -RedirectStandardError $firstErr
    $lockHeld = $false
    for ($attempt = 0; $attempt -lt 100; $attempt++) {
        $firstProcess.Refresh()
        if ($firstProcess.HasExited) {
            throw "Migration 0062 concurrency winner exited before acquiring the shared account lock. $((Get-Content $firstOut -Raw -ErrorAction SilentlyContinue)) $((Get-Content $firstErr -Raw -ErrorAction SilentlyContinue))"
        }

        $lockProbe = & $PsqlPath -X -t -A -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -c "SELECT NOT pg_try_advisory_xact_lock(hashtext('110701'),370037);"
        $probeExitCode = $LASTEXITCODE
        if ($probeExitCode -ne 0) { throw "Migration 0062 advisory-lock readiness probe failed: $lockProbe" }
        if ("$lockProbe".Trim() -eq 't') {
            $lockHeld = $true
            break
        }
        Start-Sleep -Milliseconds 200
    }
    if (-not $lockHeld) {
        throw "Migration 0062 concurrency winner did not acquire the expected shared account lock within 20 seconds. $((Get-Content $firstOut -Raw -ErrorAction SilentlyContinue)) $((Get-Content $firstErr -Raw -ErrorAction SilentlyContinue))"
    }

    & $PsqlPath -X -h 127.0.0.1 -p "$Port" -U postgres -d $DatabaseName -v ON_ERROR_STOP=1 -f $secondSql 1> $secondOut 2> $secondErr
    if ($LASTEXITCODE -ne 0) {
        throw "Migration 0062 concurrency loser failed: $((Get-Content $secondOut -Raw -ErrorAction SilentlyContinue)) $((Get-Content $secondErr -Raw -ErrorAction SilentlyContinue))"
    }

    $firstProcess.WaitForExit()
    if ($firstProcess.ExitCode -ne 0) {
        throw "Migration 0062 concurrency winner failed: $((Get-Content $firstOut -Raw -ErrorAction SilentlyContinue)) $((Get-Content $firstErr -Raw -ErrorAction SilentlyContinue))"
    }
    $secondText = (Get-Content $secondOut -Raw -ErrorAction SilentlyContinue) + (Get-Content $secondErr -Raw -ErrorAction SilentlyContinue)
    if ($secondText -notmatch 'PASS: Migration 0062 stale evidence waited') {
        throw "Migration 0062 two-session stale-evidence proof marker is missing: $secondText"
    }
    Write-Host 'PASS: Migration 0062 PostgreSQL 18 Windows two-session shared advisory-lock race; stale AccountDefinition evidence was rejected.' -ForegroundColor Green
}
finally {
    if ($null -ne $firstProcess) {
        $firstProcess.Refresh()
        if (-not $firstProcess.HasExited) {
            try { Stop-Process -Id $firstProcess.Id -Force -ErrorAction SilentlyContinue } catch { }
        }
    }
    Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
}
