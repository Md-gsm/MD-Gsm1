[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$PsqlPath,
    [Parameter(Mandatory=$true)][string]$DatabaseName,
    [int]$Port = 5432,
    [string]$PostgresHost = '127.0.0.1'
)
$ErrorActionPreference = 'Stop'
if ($DatabaseName -notmatch '^mdgsm_ci_disposable_[0-9]+_[0-9]+$') {
    throw "Refusing FiscalPeriod concurrency proof outside a run-scoped disposable database: $DatabaseName"
}
$marker = & $PsqlPath -h $PostgresHost -p "$Port" -U postgres -d postgres -XAt -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid,'pg_database'),'') FROM pg_database WHERE datname='$DatabaseName';"
if ($LASTEXITCODE -ne 0 -or "$marker" -notlike '*MDGSM_DISPOSABLE_TEST_DB*') { throw 'Refusing unmarked PostgreSQL database.' }

function Invoke-Psql([string]$Sql) {
    $out = & $PsqlPath -h $PostgresHost -p "$Port" -U postgres -d $DatabaseName -XAt -v ON_ERROR_STOP=1 -c $Sql 2>&1
    return [pscustomobject]@{ ExitCode=$LASTEXITCODE; Output=($out -join [Environment]::NewLine) }
}
function Invoke-PsqlFile([string]$Path) {
    $out = & $PsqlPath -h $PostgresHost -p "$Port" -U postgres -d $DatabaseName -X -v ON_ERROR_STOP=1 -f $Path 2>&1
    return [pscustomobject]@{ ExitCode=$LASTEXITCODE; Output=($out -join [Environment]::NewLine) }
}
function Get-Scalar([string]$Sql) {
    $r = Invoke-Psql $Sql
    if ($r.ExitCode -ne 0) { throw $r.Output }
    return $r.Output.Trim()
}
function Start-PsqlFile([string]$Path,[string]$ApplicationName) {
    $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
    $startInfo.FileName = $PsqlPath
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.Environment['PGAPPNAME'] = $ApplicationName
    foreach ($argument in @(
        '-h',$PostgresHost,'-p',"$Port",'-U','postgres','-d',$DatabaseName,
        '-X','-v','ON_ERROR_STOP=1','-f',$Path
    )) {
        [void]$startInfo.ArgumentList.Add([string]$argument)
    }
    $process = [System.Diagnostics.Process]::new()
    $process.StartInfo = $startInfo
    if (-not $process.Start()) {
        throw "Could not start PostgreSQL client for $ApplicationName."
    }
    # Drain both redirected streams asynchronously to prevent a full pipe from
    # blocking the transaction before it can reach the deterministic lock barrier.
    $stdoutTask = $process.StandardOutput.ReadToEndAsync()
    $stderrTask = $process.StandardError.ReadToEndAsync()
    $process | Add-Member -NotePropertyName StdoutTask -NotePropertyValue $stdoutTask
    $process | Add-Member -NotePropertyName StderrTask -NotePropertyValue $stderrTask
    return $process
}
function Complete-PsqlFile([System.Diagnostics.Process]$Process,[string]$ApplicationName) {
    # The client may finish between the database assertion and this call.
    # Process.WaitForExit is idempotent for an already-exited child; Wait-Process
    # incorrectly throws when the PID has already disappeared from the process table.
    if (-not $Process.WaitForExit(30000)) {
        try {
            $Process.Kill($true)
            [void]$Process.WaitForExit(5000)
        }
        catch { }
        throw "Transaction $ApplicationName did not exit within 30 seconds."
    }
    $stdout = $Process.StdoutTask.GetAwaiter().GetResult()
    $stderr = $Process.StderrTask.GetAwaiter().GetResult()
    $exitCode = $Process.ExitCode
    if ($exitCode -ne 0) {
        throw "Transaction $ApplicationName failed (exit $exitCode). stdout: $stdout stderr: $stderr"
    }
    return [pscustomobject]@{ ExitCode=$exitCode; Stdout=$stdout; Stderr=$stderr }
}

function Wait-ForPgSleep([string]$ApplicationName,[System.Diagnostics.Process]$Process) {
    for ($i=0; $i -lt 150; $i++) {
        if ((Get-Scalar "SELECT count(*) FROM pg_stat_activity WHERE application_name='$ApplicationName' AND state='active' AND query ILIKE '%pg_sleep%';") -eq '1') { return }
        $Process.Refresh()
        if ($Process.HasExited) {
            $stdout = $Process.StdoutTask.GetAwaiter().GetResult()
            $stderr = $Process.StderrTask.GetAwaiter().GetResult()
            throw "Transaction $ApplicationName exited before its lock barrier (exit $($Process.ExitCode)). stdout: $stdout stderr: $stderr"
        }
        Start-Sleep -Milliseconds 100
    }
    $Process.Refresh()
    $stdout = if ($Process.HasExited) { $Process.StdoutTask.GetAwaiter().GetResult() } else { '' }
    $stderr = if ($Process.HasExited) { $Process.StderrTask.GetAwaiter().GetResult() } else { '' }
    throw "Transaction $ApplicationName did not reach its lock barrier. stdout: $stdout stderr: $stderr"
}

$fixture = Get-Scalar @'
SELECT a.account_id::text || '|' || s.session_id::text || '|' ||
       (SELECT period_id::text FROM accounting.fiscal_periods WHERE starts_on=DATE '2054-03-21') || '|' ||
       (SELECT period_id::text FROM accounting.fiscal_periods WHERE starts_on=DATE '2055-03-21')
  FROM identity.accounts a JOIN identity.sessions s ON s.account_id=a.account_id
 WHERE a.login_name_normalized='FP_PROOF_ACCOUNTANT' AND s.revoked_at_utc IS NULL
 ORDER BY s.created_at_utc DESC LIMIT 1;
'@
$parts = $fixture.Split('|')
if ($parts.Count -ne 4 -or @($parts | Where-Object { $_ -notmatch '^[0-9a-fA-F-]{36}$' }).Count -ne 0) { throw "Invalid FiscalPeriod fixtures: $fixture" }
$actor,$session,$insertPeriod,$closePeriod = $parts
$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("fp-lifecycle-" + [Guid]::NewGuid().ToString('N'))
[void][System.IO.Directory]::CreateDirectory($tempRoot)
$utf8 = [System.Text.UTF8Encoding]::new($false)
try {
    $insertFirst = @"
BEGIN;
SET application_name = 'fp-lifecycle-insert-first';
DO `$race`$
DECLARE v_document_id uuid := uuidv7(); v_event_id uuid := uuidv7();
BEGIN
 INSERT INTO accounting.audit_outbox_events(event_id,event_type,aggregate_id,aggregate_version,actor_reference,correlation_reference,payload)
 VALUES(v_event_id,'OpeningBalanceDocumentCreated',v_document_id,1,'$actor',uuidv7()::text,jsonb_build_object('proof','insert first'));
 INSERT INTO accounting.audit_outbox_delivery(event_id) VALUES(v_event_id);
 INSERT INTO accounting.opening_balance_documents(document_id,organization_id,fiscal_period_id,document_kind,document_date,source_document_reference,status,created_by,created_audit_intent_id)
 SELECT v_document_id,organization_id,period_id,'OPENING',starts_on,'FP-RACE-INSERT-'||v_document_id::text,'DRAFT','$actor',v_event_id
 FROM accounting.fiscal_periods WHERE period_id='$insertPeriod'::uuid;
END;
`$race`$;
SELECT pg_sleep(2);
COMMIT;
"@
    $insertFile = Join-Path $tempRoot 'insert-first.sql'
    [IO.File]::WriteAllText($insertFile,$insertFirst,$utf8)
    $insertProc = Start-PsqlFile $insertFile 'fp-lifecycle-insert-first'
    Wait-ForPgSleep 'fp-lifecycle-insert-first' $insertProc
    $closeResult = Invoke-Psql "SELECT * FROM accounting.close_fiscal_period('$actor'::uuid,'$session'::uuid,1,uuidv7(),'$insertPeriod'::uuid,1,repeat('b',64),'Insert-first race close',TRUE,TRUE,TRUE,TRUE,TRUE,TRUE,TRUE,TRUE);"
    $insertProcessResult = Complete-PsqlFile $insertProc 'insert-first'
    if ($insertProcessResult.ExitCode -ne 0 -or $closeResult.ExitCode -eq 0 -or $closeResult.Output -notmatch 'FiscalPeriod cannot close while draft Journals or opening-balance documents remain') { throw "Insert-first race failed: $($closeResult.Output)" }
    if ((Get-Scalar "SELECT status || '|' || (SELECT count(*) FROM accounting.opening_balance_documents d WHERE d.fiscal_period_id=p.period_id AND d.status='DRAFT') FROM accounting.fiscal_periods p WHERE p.period_id='$insertPeriod'::uuid;") -ne 'Open|1') { throw 'Insert-first race produced an unexpected period/document state.' }

    $closeFirst = @"
BEGIN;
SET application_name = 'fp-lifecycle-close-first';
SELECT * FROM accounting.close_fiscal_period('$actor'::uuid,'$session'::uuid,1,uuidv7(),'$closePeriod'::uuid,1,repeat('c',64),'Close-first race',TRUE,TRUE,TRUE,TRUE,TRUE,TRUE,TRUE,TRUE);
SELECT pg_sleep(2);
COMMIT;
"@
    $closeFile = Join-Path $tempRoot 'close-first.sql'
    [IO.File]::WriteAllText($closeFile,$closeFirst,$utf8)
    $closeProc = Start-PsqlFile $closeFile 'fp-lifecycle-close-first'
    Wait-ForPgSleep 'fp-lifecycle-close-first' $closeProc

    $insertAfter = @"
BEGIN;
DO `$race`$
DECLARE v_document_id uuid := uuidv7(); v_event_id uuid := uuidv7();
BEGIN
 INSERT INTO accounting.audit_outbox_events(event_id,event_type,aggregate_id,aggregate_version,actor_reference,correlation_reference,payload)
 VALUES(v_event_id,'OpeningBalanceDocumentCreated',v_document_id,1,'$actor',uuidv7()::text,jsonb_build_object('proof','closed period insert'));
 INSERT INTO accounting.audit_outbox_delivery(event_id) VALUES(v_event_id);
 INSERT INTO accounting.opening_balance_documents(document_id,organization_id,fiscal_period_id,document_kind,document_date,source_document_reference,status,created_by,created_audit_intent_id)
 SELECT v_document_id,organization_id,period_id,'OPENING',starts_on,'FP-RACE-CLOSED-'||v_document_id::text,'DRAFT','$actor',v_event_id
 FROM accounting.fiscal_periods WHERE period_id='$closePeriod'::uuid;
END;
`$race`$;
COMMIT;
"@
    $afterFile = Join-Path $tempRoot 'insert-after-close.sql'
    [IO.File]::WriteAllText($afterFile,$insertAfter,$utf8)
    $insertResult = Invoke-PsqlFile $afterFile
    $closeProcessResult = Complete-PsqlFile $closeProc 'close-first'
    if ($closeProcessResult.ExitCode -ne 0 -or $insertResult.ExitCode -eq 0 -or $insertResult.Output -notmatch 'FiscalPeriod|period is not open|not Open') { throw "Close-first race failed: $($insertResult.Output)" }
    if ((Get-Scalar "SELECT status || '|' || (SELECT count(*) FROM accounting.opening_balance_documents d WHERE d.fiscal_period_id=p.period_id) FROM accounting.fiscal_periods p WHERE p.period_id='$closePeriod'::uuid;") -ne 'Closed|0') { throw 'Close-first race produced an unexpected period/document state.' }
    Write-Host 'PASS: PostgreSQL 18 Windows FiscalPeriod insert-first and close-first lock races.' -ForegroundColor Green
}
finally { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue }
