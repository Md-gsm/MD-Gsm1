[CmdletBinding()]
param(
    [ValidateSet('Complete', 'LoginOnly')][string] $Mode = 'Complete',
    [Parameter(Mandatory = $true)][string] $DesktopPath,
    [Parameter(Mandatory = $true)][string] $SetupStatePath,
    [Parameter(Mandatory = $true)][string] $DatabaseStatePath,
    [Parameter(Mandatory = $true)][string] $DatabaseAdminSecretPath,
    [Parameter(Mandatory = $true)][string] $PsqlPath,
    [Parameter(Mandatory = $true)][string] $ExpectedUser,
    [Parameter(Mandatory = $true)][int] $ExpectedSessionId
)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -cne 'true' -or [string]::IsNullOrWhiteSpace($env:RUNNER_TEMP)) {
    throw 'This WPF completion E2E is restricted to a disposable GitHub Actions Windows runner.'
}
foreach ($path in @($DesktopPath, $SetupStatePath, $DatabaseStatePath, $DatabaseAdminSecretPath, $PsqlPath)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw ('Required E2E input missing: ' + [IO.Path]::GetFileName($path)) }
}
if ($ExpectedSessionId -lt 1 -or [string]::IsNullOrWhiteSpace($ExpectedUser)) { throw 'Exact interactive user/session is required.' }
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -AssemblyName System.Security

$wizardTitle = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('2LHYp9mH4oCM2KfZhtiv2KfYstuMINin2YjZhNuM2Ycg2LPYsdmI2LEg4oCUIE1ELUdzbQ=='))
$loginTitle = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('TUQtR3NtIMK3INmI2LHZiNiv'))
$continueLabel = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('2KfYr9in2YXZhyDYsdin2YfigIzYp9mG2K/Yp9iy24w='))

function Read-State([switch] $Transient) {
    try {
        $raw = Get-Content -LiteralPath $SetupStatePath -Raw -ErrorAction Stop
        if ([string]::IsNullOrWhiteSpace($raw)) { throw 'Empty lifecycle state.' }
        return ($raw | ConvertFrom-Json -ErrorAction Stop)
    } catch {
        if ($Transient) { return $null }
        throw
    }
}
function Get-DesktopProcesses {
    $result = @()
    foreach ($p in @(Get-Process -Name 'MDGsm.Desktop' -ErrorAction SilentlyContinue)) {
        try {
            $p.Refresh()
            if (-not $p.HasExited -and $p.SessionId -eq $ExpectedSessionId) { $result += $p }
        } catch { }
    }
    return $result
}
function Assert-DesktopOwner($Process) {
    $Process.Refresh()
    if ($Process.HasExited -or $Process.SessionId -ne $ExpectedSessionId) { throw 'Desktop is not in the original Windows session.' }
    $cim = Get-CimInstance Win32_Process -Filter ('ProcessId={0}' -f $Process.Id) -ErrorAction Stop
    $owner = Invoke-CimMethod -InputObject $cim -MethodName GetOwner -ErrorAction Stop
    $actual = [string]$owner.Domain + '\' + [string]$owner.User
    if ($owner.ReturnValue -ne 0 -or -not [string]::Equals($actual, $ExpectedUser, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Desktop is not running as the exact original Setup user.'
    }
}
function Start-DesktopIfMissing {
    if (@(Get-DesktopProcesses).Count -eq 0) {
        $p = Start-Process -FilePath $DesktopPath -PassThru -ErrorAction Stop
        Write-Host ('Started installed Desktop. PID=' + $p.Id)
    }
}
function Wait-Window([string] $Title, [int] $Seconds = 90, [switch] $RejectWizard) {
    $until = [DateTime]::UtcNow.AddSeconds($Seconds)
    do {
        foreach ($p in @(Get-DesktopProcesses)) {
            try {
                $p.Refresh()
                $observed = [string]$p.MainWindowTitle
                if ($RejectWizard -and $observed -ceq $wizardTitle) { throw 'Completed installation reopened the first-run Wizard.' }
                if ($observed -ceq $Title) { Assert-DesktopOwner $p; return $p }
            } catch {
                if ($_.Exception.Message -like 'Completed installation reopened*') { throw }
            }
        }
        Start-Sleep -Milliseconds 250
    } while ([DateTime]::UtcNow -lt $until)
    $titles = @((Get-DesktopProcesses | ForEach-Object { $_.Refresh(); 'PID=' + $_.Id + '; Title=' + $_.MainWindowTitle }) -join ' | ')
    throw ("Expected Desktop window '" + $Title + "' did not appear. Observed: " + $titles)
}
function Find-Control($Root, [string] $Id) {
    $condition = [System.Windows.Automation.PropertyCondition]::new(
        [System.Windows.Automation.AutomationElement]::AutomationIdProperty, $Id)
    $element = $Root.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $condition)
    if ($null -eq $element) { throw ('Wizard AutomationId not found: ' + $Id) }
    return $element
}
function Assert-Receipt($Receipt, [string] $Owner, [string] $InstallationId, [string] $OperationId) {
    if ($null -eq $Receipt -or [string]$Receipt.Status -cne 'Committed' -or
        [string]$Receipt.InstallationId -cne $InstallationId -or
        [string]$Receipt.SetupOperationId -cne $OperationId -or
        [string]$Receipt.Owner -cne $Owner -or
        [string]$Receipt.PayloadFingerprint -notmatch '^[0-9a-fA-F]{64}$') {
        throw ('The durable receipt is invalid for owner ' + $Owner)
    }
    $receiptId = [Guid]::Empty
    if (-not [Guid]::TryParseExact([string]$Receipt.ModuleReceiptId, 'D', [ref]$receiptId) -or $receiptId -eq [Guid]::Empty) {
        throw ('The module receipt identifier is invalid for ' + $Owner)
    }
    $committed = [DateTimeOffset]::MinValue
    if (-not [DateTimeOffset]::TryParse([string]$Receipt.CommittedAtUtc,
        [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$committed) -or
        $committed.Offset -ne [TimeSpan]::Zero) { throw ('The receipt timestamp is not UTC for ' + $Owner) }
}
function Assert-CompletedState {
    $s = Read-State
    if ([int]$s.SchemaVersion -ne 2 -or [string]$s.Status -cne 'Completed' -or $null -ne $s.PendingAttempt) {
        throw 'The persistent Setup lifecycle is not terminal schema-v2 Completed.'
    }
    $installation = [Guid]::Empty
    $operation = [Guid]::Empty
    if (-not [Guid]::TryParseExact([string]$s.InstallationId, 'D', [ref]$installation) -or $installation -eq [Guid]::Empty -or
        -not [Guid]::TryParseExact([string]$s.SetupOperationId, 'D', [ref]$operation) -or $operation -eq [Guid]::Empty) {
        throw 'Completed Setup identifiers are invalid.'
    }
    Assert-Receipt $s.Receipts.OwnerBound 'IdentityAccess' $installation.ToString('D') $operation.ToString('D')
    Assert-Receipt $s.Receipts.OrganizationCreated 'Organization' $installation.ToString('D') $operation.ToString('D')
    Assert-Receipt $s.Receipts.InitialFiscalPeriodCreated 'Accounting' $installation.ToString('D') $operation.ToString('D')
    Assert-Receipt $s.Receipts.Completed 'Platform' $installation.ToString('D') $operation.ToString('D')
    return $s
}
function Wait-Completed([int] $Seconds = 360) {
    $until = [DateTime]::UtcNow.AddSeconds($Seconds)
    $last = '(unreadable)'
    do {
        $s = Read-State -Transient
        if ($null -ne $s) {
            $last = [string]$s.Status
            if ($last -ceq 'Completed') { return (Assert-CompletedState) }
        }
        Start-Sleep -Milliseconds 400
    } while ([DateTime]::UtcNow -lt $until)
    $message = '(Wizard status unavailable)'
    foreach ($p in @(Get-DesktopProcesses)) {
        try {
            $p.Refresh()
            if ($p.MainWindowHandle -ne [IntPtr]::Zero -and $p.MainWindowTitle -ceq $wizardTitle) {
                $ui = [System.Windows.Automation.AutomationElement]::FromHandle($p.MainWindowHandle)
                $message = [string](Find-Control $ui 'O46.Status').Current.Name
            }
        } catch { }
    }
    throw ('Real Setup did not reach Completed. LastStatus=' + $last + '; UIStatus=' + $message)
}
function Unprotect-AdminSecret {
    $cipher = [System.IO.File]::ReadAllBytes($DatabaseAdminSecretPath)
    $plain = $null
    try {
        $plain = [System.Security.Cryptography.ProtectedData]::Unprotect(
            $cipher, $null, [System.Security.Cryptography.DataProtectionScope]::LocalMachine)
        return ([System.Text.Encoding]::UTF8.GetString($plain) | ConvertFrom-Json)
    } finally {
        [System.Array]::Clear($cipher, 0, $cipher.Length)
        if ($null -ne $plain) { [System.Array]::Clear($plain, 0, $plain.Length) }
    }
}
function Assert-PostgreSqlRows {
    $db = Get-Content -LiteralPath $DatabaseStatePath -Raw | ConvertFrom-Json
    $s = Read-State
    if ($db.Status -ne 'ready' -or $db.DatabaseName -cne 'mdgsm' -or [int]$db.PostgreSqlMajor -ne 18 -or
        [string]$db.InstallationId -cne [string]$s.InstallationId) { throw 'PostgreSQL database is not bound to this installation.' }
    $port = [int]$db.Port
    if ($port -lt 5432 -or $port -gt 5500) { throw 'PostgreSQL port is outside the product range.' }
    $admin = Unprotect-AdminSecret
    $old = [Environment]::GetEnvironmentVariable('PGPASSWORD', 'Process')
    try {
        [Environment]::SetEnvironmentVariable('PGPASSWORD', [string]$admin.SuperuserPassword, 'Process')
        $sql = @'
SELECT
 (SELECT count(*) FROM identity.accounts WHERE is_bootstrap_account=TRUE)::text || '|' ||
 (SELECT count(*) FROM organization.organizations)::text || '|' ||
 (SELECT count(*) FROM organization.organization_units)::text || '|' ||
 (SELECT count(*) FROM organization.branches)::text || '|' ||
 (SELECT count(*) FROM organization.warehouses)::text || '|' ||
 (SELECT count(*) FROM organization.account_branch_assignments)::text || '|' ||
 (SELECT count(*) FROM organization.account_warehouse_assignments)::text || '|' ||
 (SELECT count(*) FROM organization.first_run_receipts)::text || '|' ||
 (SELECT count(*) FROM organization.relationship_history)::text || '|' ||
 (SELECT count(*) FROM organization.audit_outbox_events WHERE source_module_code='organization')::text || '|' ||
 (SELECT count(*) FROM organization.audit_outbox_delivery d
    JOIN organization.audit_outbox_events e USING(event_id)
   WHERE e.source_module_code='organization' AND d.state='PENDING')::text || '|' ||
 (SELECT count(*) FROM accounting.fiscal_periods)::text || '|' ||
 (SELECT count(*) FROM accounting.initial_fiscal_period_receipts)::text;
'@
        $result = & $PsqlPath -X -w -h 127.0.0.1 -p ([string]$port) -U postgres -d mdgsm -v ON_ERROR_STOP=1 -t -A -q -c $sql 2>&1
        $code = $LASTEXITCODE
        $actual = (@($result | ForEach-Object { [string]$_ }) -join '').Trim()
        $expected = '1|1|1|1|1|1|1|1|6|6|6|1|1'
        if ($code -ne 0 -or $actual -cne $expected) {
            throw ('PostgreSQL first-run row proof failed. ExitCode=' + $code + '; Expected=' + $expected + '; Actual=' + $actual)
        }
    } finally {
        [Environment]::SetEnvironmentVariable('PGPASSWORD', $old, 'Process')
        $admin = $null
    }
}
function Close-Login($Process) {
    $Process.Refresh()
    if (-not $Process.HasExited) {
        if (-not $Process.CloseMainWindow() -or -not $Process.WaitForExit(15000)) { throw 'The ordinary Login window did not close normally.' }
    }
}
function Assert-LoginAfterRestart {
    $before = Assert-CompletedState
    Start-DesktopIfMissing
    $login = Wait-Window $loginTitle 90 -RejectWizard
    $after = Assert-CompletedState
    if ([string]$before.InstallationId -cne [string]$after.InstallationId -or
        [string]$before.SetupOperationId -cne [string]$after.SetupOperationId) { throw 'Setup identity changed during Desktop restart.' }
    Close-Login $login
}

$startingState = Read-State
if ($Mode -eq 'Complete') {
    if ([string]$startingState.Status -cne 'OwnerBound' -or
        $null -eq $startingState.Receipts.OwnerBound -or
        $null -ne $startingState.Receipts.OrganizationCreated -or
        $null -ne $startingState.Receipts.InitialFiscalPeriodCreated) {
        throw 'Complete mode requires the genuine OwnerBound-only state.'
    }
    Start-DesktopIfMissing
    $wizard = Wait-Window $wizardTitle 90
    $root = [System.Windows.Automation.AutomationElement]::FromHandle($wizard.MainWindowHandle)
    $button = $null
    $until = [DateTime]::UtcNow.AddSeconds(30)
    do {
        $wizard.Refresh()
        if ($wizard.HasExited -or $wizard.MainWindowHandle -eq [IntPtr]::Zero) { throw 'The real Setup Wizard exited before Continue.' }
        $root = [System.Windows.Automation.AutomationElement]::FromHandle($wizard.MainWindowHandle)
        $button = Find-Control $root 'O46.Submit'
        if ($button.Current.Name -cne $continueLabel) { throw 'Wizard is not showing the post-OwnerBound Continue action.' }
        if ($button.Current.IsEnabled) { break }
        Start-Sleep -Milliseconds 200
    } while ([DateTime]::UtcNow -lt $until)
    if ($null -eq $button -or -not $button.Current.IsEnabled) { throw 'Post-OwnerBound Continue action remained disabled.' }
    Write-Host 'Starting the real WPF Continue action using Windows UI Automation.'
    $completionDeadline = [DateTime]::UtcNow.AddSeconds(360)
    $lastContinueInvocation = [DateTime]::MinValue
    $completed = $null
    do {
        $currentState = Read-State -Transient
        if ($null -ne $currentState -and [string]$currentState.Status -ceq 'Completed') {
            $completed = Assert-CompletedState
            break
        }

        $wizard.Refresh()
        if ($wizard.HasExited -or $wizard.MainWindowHandle -eq [IntPtr]::Zero) {
            $loginProcess = @((Get-DesktopProcesses) | Where-Object {
                $_.Refresh()
                $_.MainWindowTitle -ceq $loginTitle
            } | Select-Object -First 1)
            if ($loginProcess.Count -gt 0) {
                throw 'The Desktop displayed Login before the durable Completed receipt could be read back.'
            }
            throw 'The real Setup Wizard exited before durable completion was verified.'
        }

        if ($wizard.MainWindowTitle -cne $wizardTitle) {
            throw ('The real Setup Wizard changed to an unexpected window before Completed: ' + $wizard.MainWindowTitle)
        }

        $root = [System.Windows.Automation.AutomationElement]::FromHandle($wizard.MainWindowHandle)
        $button = Find-Control $root 'O46.Submit'
        if ($button.Current.Name -cne $continueLabel) {
            throw 'The real WPF Wizard lost the explicit post-OwnerBound Continue action.'
        }
        if ($button.Current.IsEnabled -and
            ([DateTime]::UtcNow - $lastContinueInvocation).TotalSeconds -ge 3) {
            $button.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
            $lastContinueInvocation = [DateTime]::UtcNow
            Write-Host 'Invoked the real WPF Continue/Retry action; waiting for the durable module receipts.'
        }

        Start-Sleep -Milliseconds 500
    } while ([DateTime]::UtcNow -lt $completionDeadline)

    if ($null -eq $completed) {
        $completed = Wait-Completed 1
    }
    Assert-PostgreSqlRows
    $login = Wait-Window $loginTitle 90 -RejectWizard
    if ($login.Id -ne $wizard.Id) {
        throw 'The first-run Wizard and ordinary Login were not displayed by the same Desktop process.'
    }
    Write-Host ('PASS: OwnerBound -> OrganizationCreated -> InitialFiscalPeriodCreated -> durable Completed. SetupOperationId=' + [string]$completed.SetupOperationId)
    Write-Host 'PASS: PostgreSQL 18 first-run records: Owner=1, Organization=1, Unit=1, Branch=1, Warehouse=1, Owner assignments=2, History=6, Outbox=6, PENDING deliveries=6, FiscalPeriod=1, Accounting receipt=1.'
    Write-Host 'PASS: the same WPF process handed off from Setup Wizard to the ordinary Login window.'
    Close-Login $login
    Assert-LoginAfterRestart
    Write-Host 'PASS: after closing and restarting Desktop, Login opens directly; the first-run Wizard is not re-entered.'
}
else {
    $completed = Assert-CompletedState
    Start-DesktopIfMissing
    $login = Wait-Window $loginTitle 90 -RejectWizard
    Assert-CompletedState | Out-Null
    Write-Host ('PASS: completed installation opened Login directly after Repair/Reinstall. SetupOperationId=' + [string]$completed.SetupOperationId)
    Close-Login $login
}
