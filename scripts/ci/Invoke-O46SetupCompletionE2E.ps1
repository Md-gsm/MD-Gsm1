[CmdletBinding()]
param(
    [ValidateSet('Complete', 'LoginOnly')][string] $Mode = 'Complete',
    [Parameter(Mandatory = $true)][string] $DesktopPath,
    [Parameter(Mandatory = $true)][string] $SetupStatePath,
    [Parameter(Mandatory = $true)][string] $DatabaseStatePath,
    [Parameter(Mandatory = $true)][string] $DatabaseAdminSecretPath,
    [Parameter(Mandatory = $true)][string] $PsqlPath,
    [Parameter(Mandatory = $true)][string] $ExpectedUser,
    [Parameter(Mandatory = $true)][int] $ExpectedSessionId,
    [Parameter(Mandatory = $true)][string] $OwnerCredentialProofPath
)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -cne 'true' -or [string]::IsNullOrWhiteSpace($env:RUNNER_TEMP)) {
    throw 'This WPF completion E2E is restricted to a disposable GitHub Actions Windows runner.'
}
foreach ($path in @($DesktopPath, $SetupStatePath, $DatabaseStatePath, $DatabaseAdminSecretPath, $PsqlPath, $OwnerCredentialProofPath)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw ('Required E2E input missing: ' + [IO.Path]::GetFileName($path)) }
}
if ($ExpectedSessionId -lt 1 -or [string]::IsNullOrWhiteSpace($ExpectedUser)) { throw 'Exact interactive user/session is required.' }
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -AssemblyName System.Security
Add-Type -AssemblyName System.Windows.Forms

$wizardTitle = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('2LHYp9mH4oCM2KfZhtiv2KfYstuMINin2YjZhNuM2Ycg2LPYsdmI2LEg4oCUIE1ELUdzbQ=='))
$loginTitle = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('TUQtR3NtIMK3INmI2LHZiNiv'))
$dashboardTitle = 'MD-Gsm'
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
function Wait-Window(
    [string] $Title,
    [int] $Seconds = 90,
    [switch] $RejectWizard
) {
    $until = [DateTime]::UtcNow.AddSeconds($Seconds)
    do {
        foreach ($p in @(Get-DesktopProcesses)) {
            try {
                $p.Refresh()
                $observed = [string]$p.MainWindowTitle
                if ($RejectWizard -and $observed -ceq $wizardTitle) {
                    throw 'Completed installation reopened the first-run Wizard.'
                }
                if ($observed -ceq $Title) {
                    Assert-DesktopOwner $p
                    return $p
                }
            } catch {
                if ($_.Exception.Message -like 'Completed installation reopened*') { throw }
            }
        }
        Start-Sleep -Milliseconds 250
    } while ([DateTime]::UtcNow -lt $until)
    $titles = @((Get-DesktopProcesses | ForEach-Object { $_.Refresh(); 'PID=' + $_.Id + '; Title=' + $_.MainWindowTitle }) -join ' | ')
    throw ("Expected Desktop window '" + $Title + "' did not appear. Observed: " + $titles)
}
function Find-ControlOptional($Root, [string] $Id) {
    $condition = [System.Windows.Automation.PropertyCondition]::new(
        [System.Windows.Automation.AutomationElement]::AutomationIdProperty, $Id)
    return $Root.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $condition)
}
function Find-TopLevelWindowOptional([string] $Id) {
    $condition = [System.Windows.Automation.PropertyCondition]::new(
        [System.Windows.Automation.AutomationElement]::AutomationIdProperty, $Id)
    return [System.Windows.Automation.AutomationElement]::RootElement.FindFirst(
        [System.Windows.Automation.TreeScope]::Children, $condition)
}
function Find-Control($Root, [string] $Id) {
    $element = Find-ControlOptional $Root $Id
    if ($null -eq $element) { throw ('WPF AutomationId not found: ' + $Id) }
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
function Read-OwnerLoginProof {
    $proofFullPath = [System.IO.Path]::GetFullPath($OwnerCredentialProofPath)
    $runnerTempFullPath = [System.IO.Path]::GetFullPath($env:RUNNER_TEMP)
    $proofParent = [System.IO.Path]::GetDirectoryName($proofFullPath)
    $separatorChars = [char[]]@([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)
    if (-not [string]::Equals($proofParent.TrimEnd($separatorChars), $runnerTempFullPath.TrimEnd($separatorChars),
        [System.StringComparison]::OrdinalIgnoreCase)) {
        throw 'The encrypted Owner Login proof is outside the disposable runner temp directory.'
    }
    $currentIdentity = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
    if (-not [string]::Equals($currentIdentity, $ExpectedUser, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw 'Owner Login proof decryption must run as the exact original interactive Setup user.'
    }
    $cipher = [System.IO.File]::ReadAllBytes($proofFullPath)
    $plain = $null
    $jsonText = $null
    $payload = $null
    try {
        $plain = [System.Security.Cryptography.ProtectedData]::Unprotect(
            $cipher, $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
        $jsonText = [System.Text.Encoding]::UTF8.GetString($plain)
        $payload = ConvertFrom-Json -InputObject $jsonText -ErrorAction Stop
        if ([int]$payload.SchemaVersion -ne 1 -or
            [string]$payload.Username -notmatch '^ciowner[0-9a-f]{12}$' -or
            [string]$payload.Password -notmatch '^CIOwner[0-9a-f]{12}$') {
            throw 'The encrypted Owner Login proof has an invalid schema or test credential shape.'
        }
        return [pscustomobject]@{ Username = [string]$payload.Username; Password = [string]$payload.Password }
    }
    finally {
        [System.Array]::Clear($cipher, 0, $cipher.Length)
        if ($null -ne $plain) { [System.Array]::Clear($plain, 0, $plain.Length) }
        $jsonText = $null
        $payload = $null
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
 (SELECT count(*) FROM accounting.fiscal_periods)::text || '|' ||
 (SELECT count(*) FROM accounting.initial_fiscal_period_receipts)::text;
'@
        $result = & $PsqlPath -X -w -h 127.0.0.1 -p ([string]$port) -U postgres -d mdgsm -v ON_ERROR_STOP=1 -t -A -q -c $sql 2>&1
        $code = $LASTEXITCODE
        $actual = (@($result | ForEach-Object { [string]$_ }) -join '').Trim()
        $expected = '1|1|1|1|1|1|1|1|6|6|1|1'
        if ($code -ne 0 -or $actual -cne $expected) {
            throw ('PostgreSQL first-run row proof failed. ExitCode=' + $code + '; Expected=' + $expected + '; Actual=' + $actual)
        }
    } finally {
        [Environment]::SetEnvironmentVariable('PGPASSWORD', $old, 'Process')
        $admin = $null
    }
}
function Assert-AuditSecurityDelivery([int] $TimeoutSeconds = 120) {
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    $lastState = 'not_checked'
    $sql = @'
SELECT
 (SELECT count(*) FROM organization.audit_outbox_delivery d
    JOIN organization.audit_outbox_events e USING(event_id)
   WHERE e.source_module_code='organization' AND d.state='PENDING')::text || '|' ||
 (SELECT count(*) FROM organization.audit_outbox_delivery d
    JOIN organization.audit_outbox_events e USING(event_id)
   WHERE e.source_module_code='organization' AND d.state='IN_FLIGHT')::text || '|' ||
 (SELECT count(*) FROM organization.audit_outbox_delivery d
    JOIN organization.audit_outbox_events e USING(event_id)
   WHERE e.source_module_code='organization' AND d.state='ACKNOWLEDGED')::text || '|' ||
 (SELECT count(*) FROM organization.audit_outbox_delivery d
    JOIN organization.audit_outbox_events e USING(event_id)
   WHERE e.source_module_code='organization' AND d.state='QUARANTINED')::text || '|' ||
 (SELECT count(*) FROM audit_security.events WHERE source_module_code='organization')::text || '|' ||
 (SELECT count(*) FROM audit_security.acknowledgements a
    JOIN audit_security.events e USING(event_id)
   WHERE e.source_module_code='organization')::text;
'@
    do {
        $lastState = Invoke-SetupDatabaseQuery $sql
        if ($lastState -ceq '0|0|6|0|6|6') {
            Write-Host 'PASS: all six Organization source Outbox events were delivered over pinned mTLS, committed to the immutable central AuditSecurity ledger, durably acknowledged and marked ACKNOWLEDGED locally.'
            return
        }
        Start-Sleep -Milliseconds 500
    } while ([DateTime]::UtcNow -lt $deadline)

    throw ('AuditSecurity end-to-end delivery did not reach six matching durable acknowledgements. SafeStateCounts=' + $lastState)
}

function Close-Login($Process) {
    $Process.Refresh()
    if (-not $Process.HasExited) {
        if (-not $Process.CloseMainWindow() -or -not $Process.WaitForExit(15000)) { throw 'The ordinary Login window did not close normally.' }
    }
}
function Invoke-SetupDatabaseQuery([string] $Sql) {
    $db = Get-Content -LiteralPath $DatabaseStatePath -Raw | ConvertFrom-Json
    if ($db.Status -ne 'ready' -or $db.DatabaseName -cne 'mdgsm' -or [int]$db.PostgreSqlMajor -ne 18) {
        throw 'The installed PostgreSQL cluster is not ready for Owner Login verification.'
    }
    $port = [int]$db.Port
    if ($port -lt 5432 -or $port -gt 5500) { throw 'PostgreSQL port is outside the product range.' }
    $admin = Unprotect-AdminSecret
    $old = [Environment]::GetEnvironmentVariable('PGPASSWORD', 'Process')
    try {
        [Environment]::SetEnvironmentVariable('PGPASSWORD', [string]$admin.SuperuserPassword, 'Process')
        $output = & $PsqlPath -X -w -h 127.0.0.1 -p ([string]$port) -U postgres -d mdgsm -v ON_ERROR_STOP=1 -t -A -q -c $Sql 2>&1
        $exitCode = $LASTEXITCODE
        if ($exitCode -ne 0) {
            $diagnosticLines = @($output | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) }).Count
            throw ('Owner Login PostgreSQL proof query failed. ExitCode=' + [string]$exitCode +
                '; DiagnosticLineCount=' + [string]$diagnosticLines + '.')
        }
        return ((@($output | ForEach-Object { [string]$_ }) -join '').Trim())
    }
    finally {
        [Environment]::SetEnvironmentVariable('PGPASSWORD', $old, 'Process')
        $admin = $null
    }
}
function Assert-OwnerDatabaseSession([string] $Username, [bool] $ExpectLiveSession) {
    $normalized = $Username.Normalize([System.Text.NormalizationForm]::FormC).ToUpperInvariant()
    if ($normalized -notmatch '^CIOWNER[0-9A-F]{12}$') {
        throw 'Owner Login proof username is outside the generated CI-only identifier shape.'
    }
    $sql = @"
SELECT
 count(DISTINCT a.account_id)::text || '|' ||
 count(DISTINCT a.account_id) FILTER (WHERE a.is_enabled AND a.is_bootstrap_account)::text || '|' ||
 count(DISTINCT b.account_id)::text || '|' ||
 count(DISTINCT s.session_id) FILTER (
   WHERE s.revoked_at_utc IS NULL
     AND s.lease_expires_at_utc > clock_timestamp()
     AND s.last_seen_at_utc > clock_timestamp() - interval '15 minutes'
     AND s.created_at_utc > clock_timestamp() - interval '12 hours'
 )::text || '|' ||
 count(DISTINCT s.session_id) FILTER (WHERE s.revoked_at_utc IS NOT NULL)::text
FROM identity.accounts a
LEFT JOIN identity.product_owner_bindings b ON b.account_id = a.account_id
LEFT JOIN identity.sessions s ON s.account_id = a.account_id
WHERE a.is_bootstrap_account = TRUE
  AND a.login_name_normalized = '$normalized';
"@
    $actual = Invoke-SetupDatabaseQuery -Sql $sql
    $parts = @($actual -split '\|')
    if ($parts.Count -ne 5 -or $parts[0] -cne '1' -or $parts[1] -cne '1' -or $parts[2] -cne '1') {
        throw ('PostgreSQL did not prove exactly one enabled, immutably bound Owner account. SafeCounts=' + $actual)
    }
    $liveSessions = [int]$parts[3]
    $revokedSessions = [int]$parts[4]
    if ($ExpectLiveSession) {
        if ($liveSessions -ne 1) {
            throw ('Successful Owner Login did not create exactly one live PostgreSQL session. SafeCounts=' + $actual)
        }
    }
    elseif ($liveSessions -ne 0 -or $revokedSessions -lt 1) {
        throw ('Dashboard close did not revoke the Owner PostgreSQL session. SafeCounts=' + $actual)
    }
}
function Assert-OwnerRecoveryKeyEnrollment([string] $Username) {
    $normalized = $Username.Normalize([System.Text.NormalizationForm]::FormC).ToUpperInvariant()
    if ($normalized -notmatch '^CIOWNER[0-9A-F]{12}
    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    if (-not (Test-Path -LiteralPath $networkConfigPath -PathType Leaf)) {
        throw 'Machine-local API network configuration is missing before the Owner Login proof.'
    }

    $networkConfig = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
    $network = $networkConfig.Network
    $apiUri = $null
    if ($network.Mode -cne 'Https' -or [int]$network.Port -ne 5081 -or
        [string]::IsNullOrWhiteSpace([string]$network.ApiBaseUrl) -or
        [string]::IsNullOrWhiteSpace([string]$network.ServerName) -or
        -not [Uri]::TryCreate([string]$network.ApiBaseUrl, [UriKind]::Absolute, [ref]$apiUri) -or
        $apiUri.Scheme -cne 'https' -or $apiUri.Port -ne 5081 -or
        $apiUri.Host -cne [string]$network.ServerName -or $apiUri.AbsolutePath -cne '/') {
        throw 'The API endpoint configuration is not the exact machine-local HTTPS identity expected by the Owner Login proof.'
    }

    # Verify the exact appsettings.json endpoint that Desktop reads at LoginWindow
    # construction. The machine-local network configuration is authoritative;
    # stale desktop settings must never be treated as a successful readiness check.
    $desktopSettingsPath = Join-Path (Split-Path -Parent $DesktopPath) 'appsettings.json'
    if (-not (Test-Path -LiteralPath $desktopSettingsPath -PathType Leaf)) {
        throw 'Installed Desktop appsettings.json is missing before Owner Login.'
    }
    $desktopSettings = Get-Content -LiteralPath $desktopSettingsPath -Raw | ConvertFrom-Json
    $desktopApiUri = $null
    if ([string]::IsNullOrWhiteSpace([string]$desktopSettings.Api.BaseUrl) -or
        -not [Uri]::TryCreate([string]$desktopSettings.Api.BaseUrl, [UriKind]::Absolute, [ref]$desktopApiUri) -or
        $desktopApiUri.AbsoluteUri -cne $apiUri.AbsoluteUri) {
        throw 'Installed Desktop API endpoint does not exactly match the machine-local HTTPS endpoint.'
    }

    # Probe using the same direct, no-proxy, no-redirect transport contract as
    # DesktopApiConnection. Invoke-WebRequest alone may use a different ambient
    # proxy stack and is not sufficient proof for the actual WPF HttpClient.
    $handler = [System.Net.Http.HttpClientHandler]::new()
    $handler.UseProxy = $false
    $handler.AllowAutoRedirect = $false
    $httpClient = [System.Net.Http.HttpClient]::new($handler, $true)
    $httpClient.BaseAddress = $apiUri
    $httpClient.Timeout = [TimeSpan]::FromSeconds(5)
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    $lastFailureType = 'not_checked'
    try {
        do {
            $response = $null
            try {
                $response = $httpClient.GetAsync('health/ready').GetAwaiter().GetResult()
                if ($response.StatusCode -eq [System.Net.HttpStatusCode]::OK) {
                    $payloadText = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
                    $payload = $payloadText | ConvertFrom-Json
                    if ($payload.status -eq 'ready' -and
                        $payload.dependency -eq 'postgresql' -and
                        $payload.identity -eq 'verified' -and
                        $payload.identityAccess -eq 'ready' -and
                        [int]$payload.serverMajor -eq 18) {
                        Write-Host 'PASS: installed Desktop appsettings matches the machine-pinned HTTPS endpoint and a direct no-proxy HttpClient verified PostgreSQL 18/IdentityAccess readiness.'
                        return
                    }
                    $lastFailureType = 'readiness_contract_mismatch'
                } else {
                    $lastFailureType = 'http_status_' + [string][int]$response.StatusCode
                }
            } catch {
                $lastFailureType = $_.Exception.GetType().Name
            } finally {
                if ($null -ne $response) { $response.Dispose() }
            }
            Start-Sleep -Milliseconds 500
        } while ([DateTime]::UtcNow -lt $deadline)
    } finally {
        $httpClient.Dispose()
    }

    throw ('The direct Desktop-equivalent HTTPS HttpClient did not reach IdentityAccess/PostgreSQL readiness. LastFailureType=' + $lastFailureType)
}
function Invoke-OwnerLoginAndAssertDashboard($LoginProcess) {
    Wait-ApiReadyForOwnerLogin
    $proof = Read-OwnerLoginProof
    $result = $null
    try {
        $shell = New-Object -ComObject WScript.Shell
        if (-not $shell.AppActivate([int]$LoginProcess.Id)) {
            throw 'Could not activate the actual WPF Login window in the original interactive Setup session.'
        }
        Start-Sleep -Milliseconds 250

        # Wait for the newly created WPF window's UI Automation tree to be published.
        # MainWindowTitle can become visible before all AutomationIds are available,
        # particularly after an installer Repair has restarted the Desktop process.
        $controlDeadline = [DateTime]::UtcNow.AddSeconds(20)
        $root = $null
        $usernameControl = $null
        $passwordControl = $null
        $submitControl = $null
        do {
            $LoginProcess.Refresh()
            if ($LoginProcess.MainWindowHandle -ne [IntPtr]::Zero) {
                $candidateRoot = [System.Windows.Automation.AutomationElement]::FromHandle(
                    $LoginProcess.MainWindowHandle)
                $candidateUsername = Find-ControlOptional $candidateRoot 'IdentityAccess.Login.Username'
                $candidatePassword = Find-ControlOptional $candidateRoot 'IdentityAccess.Login.Password'
                $candidateSubmit = Find-ControlOptional $candidateRoot 'IdentityAccess.Login.Submit'
                if ($null -ne $candidateUsername -and
                    $null -ne $candidatePassword -and
                    $null -ne $candidateSubmit) {
                    $root = $candidateRoot
                    $usernameControl = $candidateUsername
                    $passwordControl = $candidatePassword
                    $submitControl = $candidateSubmit
                    break
                }
            }
            Start-Sleep -Milliseconds 200
        } while ([DateTime]::UtcNow -lt $controlDeadline)

        if ($null -eq $submitControl) {
            throw 'The WPF Login window did not publish its username, password and submit AutomationIds within 20 seconds.'
        }
        $usernameValue = [System.Windows.Automation.ValuePattern]$usernameControl.GetCurrentPattern(
            [System.Windows.Automation.ValuePattern]::Pattern)
        $usernameValue.SetValue($proof.Username)

        $passwordControl.SetFocus()
        $focusDeadline = [DateTime]::UtcNow.AddSeconds(5)
        while (-not $passwordControl.Current.HasKeyboardFocus -and [DateTime]::UtcNow -lt $focusDeadline) {
            $null = $shell.AppActivate([int]$LoginProcess.Id)
            $passwordControl.SetFocus()
            Start-Sleep -Milliseconds 100
        }
        if (-not $passwordControl.Current.HasKeyboardFocus) {
            throw 'The actual WPF PasswordBox did not acquire keyboard focus; the test will not submit an empty password.'
        }
        # The generated test password is strictly ASCII alphanumeric, so SendKeys
        # has no reserved metacharacters (+, ^, %, ~, braces or parentheses).
        [System.Windows.Forms.SendKeys]::SendWait($proof.Password)
        Start-Sleep -Milliseconds 200
        if ($usernameValue.Current.Value -cne $proof.Username -or -not $submitControl.Current.IsEnabled) {
            throw 'The actual WPF Login form did not retain the generated Owner username or enable its submit control.'
        }

        $submitControl.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
        $dashboard = $null
        $loginDeadline = [DateTime]::UtcNow.AddSeconds(90)
        $lastLoginMessage = ''
        $passwordChangeSubmitted = $false
        $recoveryKeySetupSubmitted = $false
        do {
            foreach ($candidate in @(Get-DesktopProcesses)) {
                $candidate.Refresh()
                if ($candidate.MainWindowTitle -ceq $dashboardTitle) {
                    Assert-DesktopOwner $candidate
                    # Never accept a Dashboard transition unless the mandatory
                    # offline recovery verifier is present in PostgreSQL.
                    Assert-OwnerRecoveryKeyEnrollment -Username $proof.Username
                    $dashboard = $candidate
                    break
                }
                if ($candidate.MainWindowTitle -ceq $loginTitle) {
                    # LoginWindow intentionally blocks Dashboard until the Owner has
                    # saved and confirmed a new offline recovery key. It is a second
                    # top-level modal window, so Process.MainWindowTitle remains Login.
                    $recoveryKeyWindow = Find-TopLevelWindowOptional 'IdentityAccess.OwnerRecoveryKey.Window'
                    if ($null -ne $recoveryKeyWindow) {
                        if ($recoveryKeySetupSubmitted) {
                            throw 'The mandatory Owner recovery-key dialog remained open after the enrollment request was submitted.'
                        }

                        $keyControl = Find-Control $recoveryKeyWindow 'IdentityAccess.OwnerRecoveryKey.Value'
                        $suffixControl = Find-Control $recoveryKeyWindow 'IdentityAccess.OwnerRecoveryKey.ConfirmSuffix'
                        $saveControl = Find-Control $recoveryKeyWindow 'IdentityAccess.OwnerRecoveryKey.Save'
                        $keyValue = [System.Windows.Automation.ValuePattern]$keyControl.GetCurrentPattern(
                            [System.Windows.Automation.ValuePattern]::Pattern)
                        $keyText = [string]$keyValue.Current.Value
                        if ($keyText -notmatch '^MDG-OWNER-KEY-1\.[A-Za-z0-9_-]{43}$') {
                            throw 'The mandatory Owner recovery-key dialog did not expose a well-formed 256-bit one-time key.'
                        }

                        # The test reads the secret only from the actual dialog, enters
                        # its confirmation suffix, and never writes the key to CI output.
                        $confirmationSuffix = $keyText.Substring($keyText.Length - 6, 6)
                        $suffixValue = [System.Windows.Automation.ValuePattern]$suffixControl.GetCurrentPattern(
                            [System.Windows.Automation.ValuePattern]::Pattern)
                        $suffixValue.SetValue($confirmationSuffix)
                        if ($suffixValue.Current.Value -ine $confirmationSuffix -or
                            -not $saveControl.Current.IsEnabled) {
                            throw 'The actual Owner recovery-key dialog did not accept the matching six-character confirmation.'
                        }

                        $saveControl.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
                        $recoveryKeySetupSubmitted = $true
                        $recoveryKeyCloseDeadline = [DateTime]::UtcNow.AddSeconds(30)
                        do {
                            Start-Sleep -Milliseconds 200
                            $remainingRecoveryKeyWindow = Find-TopLevelWindowOptional 'IdentityAccess.OwnerRecoveryKey.Window'
                        } while ($null -ne $remainingRecoveryKeyWindow -and
                                 [DateTime]::UtcNow -lt $recoveryKeyCloseDeadline)

                        if ($null -ne $remainingRecoveryKeyWindow) {
                            throw 'The mandatory Owner recovery-key dialog did not close after the server enrollment response.'
                        }

                        Assert-OwnerRecoveryKeyEnrollment -Username $proof.Username
                        Write-Host 'PASS: the real first-login Owner recovery-key dialog was confirmed and exactly one active 256-bit verifier was persisted; the secret was not logged.'
                        continue
                    }

                    $loginRoot = [System.Windows.Automation.AutomationElement]::FromHandle($candidate.MainWindowHandle)
                    # First-login Owner credentials are temporary. IdentityAccess correctly
                    # collapses LoginPanel and exposes the mandatory password-change panel.
                    # In that state Login.Submit is absent from UI Automation by design.
                    $changeButton = Find-ControlOptional $loginRoot 'IdentityAccess.Login.PasswordChange.Submit'
                    if ($null -ne $changeButton -and -not $passwordChangeSubmitted) {
                        $newControl = Find-Control $loginRoot 'IdentityAccess.Login.PasswordChange.New'
                        $confirmControl = Find-Control $loginRoot 'IdentityAccess.Login.PasswordChange.Confirm'
                        $newOwnerPassword = 'CIOwner' + [Guid]::NewGuid().ToString('N').Substring(0, 12)
                        foreach ($control in @($newControl, $confirmControl)) {
                            $control.SetFocus()
                            [System.Windows.Forms.SendKeys]::SendWait('^a')
                            [System.Windows.Forms.SendKeys]::SendWait($newOwnerPassword)
                        }
                        # LoginWindow pre-populates CurrentPasswordBox with the exact
                        # credential that created the pending authenticated token.
                        if (-not $changeButton.Current.IsEnabled) {
                            throw 'The mandatory Owner password-change form did not enable submit after matching valid values were entered.'
                        }
                        $changeButton.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
                        $proof.Password = $newOwnerPassword
                        $passwordChangeSubmitted = $true
                        Write-Host 'Invoked the real mandatory first-login Owner password-change flow; waiting for server-validated Dashboard.'
                    } else {
                        $messageElement = Find-ControlOptional $loginRoot 'IdentityAccess.Login.Message'
                        $loginMessage = if ($null -ne $messageElement) {
                            [string]$messageElement.Current.Name
                        } else { '' }
                        $loginButton = Find-ControlOptional $loginRoot 'IdentityAccess.Login.Submit'
                        if ($null -ne $loginButton) {
                            if (-not [string]::IsNullOrWhiteSpace($loginMessage)) {
                                $lastLoginMessage = $loginMessage
                            }
                            if ($loginButton.Current.IsEnabled -and
                                -not [string]::IsNullOrWhiteSpace($lastLoginMessage) -and
                                $lastLoginMessage -cne 'در حال اعتبارسنجی حساب و نشست...') {
                                throw ('The real WPF Login rejected the Owner attempt. Safe UI status: ' + $lastLoginMessage)
                            }
                        } elseif ($passwordChangeSubmitted -and -not [string]::IsNullOrWhiteSpace($loginMessage)) {
                            $lastLoginMessage = $loginMessage
                        }
                    }
                }
            }
            if ($null -ne $dashboard) { break }
            Start-Sleep -Milliseconds 250
        } while ([DateTime]::UtcNow -lt $loginDeadline)

        if ($null -eq $dashboard) {
            if (-not [string]::IsNullOrWhiteSpace($lastLoginMessage)) {
                throw ('The real WPF Login did not transition to Dashboard. Last safe UI status: ' + $lastLoginMessage)
            }
            throw 'The real WPF Login did not transition to Dashboard within 90 seconds; no safe UI error message was exposed.'
        }
        if ($dashboard.Id -ne $LoginProcess.Id) {
            throw 'The ordinary Login-to-Dashboard transition created or selected a different Desktop process.'
        }
        $dashboardRoot = [System.Windows.Automation.AutomationElement]::FromHandle($dashboard.MainWindowHandle)
        $ownerStatus = Find-Control $dashboardRoot 'Dashboard.Status'
        if ($ownerStatus.Current.Name -cne 'مالک اصلی وارد شده است.') {
            throw 'The Dashboard did not receive the server-validated immutable Product Owner authority.'
        }
        Assert-OwnerDatabaseSession -Username $proof.Username -ExpectLiveSession $true
        $result = [pscustomobject]@{ Process = $dashboard; Username = [string]$proof.Username }
        Write-Host 'PASS: real WPF Login accepted the Wizard-created Owner credentials; IdentityAccess verified the immutable Owner Binding and the same Desktop process displayed the Owner Dashboard.'
        Write-Host 'PASS: PostgreSQL 18 contains exactly one enabled bound Owner and one live session for successful Login.'
    }
    finally {
        if ($null -ne $proof) {
            $proof.Password = $null
            $proof.Username = $null
        }
        $proof = $null
    }
    return $result
}
function Close-DashboardAndAssertLogout($DashboardResult) {
    $process = $DashboardResult.Process
    $username = [string]$DashboardResult.Username
    $process.Refresh()
    if (-not $process.HasExited) {
        if (-not $process.CloseMainWindow() -or -not $process.WaitForExit(30000)) {
            throw 'The authenticated Owner Dashboard did not close normally and revoke its session.'
        }
    }
    Start-Sleep -Milliseconds 400
    Assert-OwnerDatabaseSession -Username $username -ExpectLiveSession $false
    Write-Host 'PASS: closing the real Owner Dashboard revoked its PostgreSQL-backed IdentityAccess session.'
}
function Assert-LoginAfterRestart {
    $before = Assert-CompletedState
    Start-DesktopIfMissing
    $login = Wait-Window $loginTitle 90 -RejectWizard
    $after = Assert-CompletedState
    if ([string]$before.InstallationId -cne [string]$after.InstallationId -or
        [string]$before.SetupOperationId -cne [string]$after.SetupOperationId) { throw 'Setup identity changed during Desktop restart.' }
    $dashboard = Invoke-OwnerLoginAndAssertDashboard $login
    Close-DashboardAndAssertLogout $dashboard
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
    # Kill Desktop immediately after durable Completed read-back. The next
    # process must derive Login from the persisted module receipt chain, not UI state.
    $completedStateHash = (Get-FileHash -LiteralPath $SetupStatePath -Algorithm SHA256).Hash
    $beforeCrash = Assert-CompletedState
    $wizard.Refresh()
    $preCrashWindowTitle = [string]$wizard.MainWindowTitle
    if ($wizard.HasExited -or $wizard.MainWindowHandle -eq [IntPtr]::Zero) {
        throw 'The Desktop process exited before the post-Completed crash/restart proof could terminate the exact process.'
    }
    Stop-Process -Id $wizard.Id -Force -ErrorAction Stop
    $processExitDeadline = [DateTime]::UtcNow.AddSeconds(15)
    while ($null -ne (Get-Process -Id $wizard.Id -ErrorAction SilentlyContinue) -and
           [DateTime]::UtcNow -lt $processExitDeadline) {
        Start-Sleep -Milliseconds 100
    }
    if ($null -ne (Get-Process -Id $wizard.Id -ErrorAction SilentlyContinue)) {
        throw 'The exact Desktop process did not terminate after the post-Completed crash injection.'
    }
    if (@(Get-DesktopProcesses).Count -ne 0) {
        throw 'A second Desktop process appeared during the single-process crash/restart proof.'
    }
    Start-DesktopIfMissing
    $login = Wait-Window $loginTitle 90 -RejectWizard
    $afterCrash = Assert-CompletedState
    $afterCrashStateHash = (Get-FileHash -LiteralPath $SetupStatePath -Algorithm SHA256).Hash
    if ([string]$beforeCrash.InstallationId -cne [string]$afterCrash.InstallationId -or
        [string]$beforeCrash.SetupOperationId -cne [string]$afterCrash.SetupOperationId -or
        $completedStateHash -cne $afterCrashStateHash) {
        throw 'The completed lifecycle or its immutable installation/operation identity changed across the post-Completed process crash.'
    }
    Assert-PostgreSqlRows
    Assert-AuditSecurityDelivery
    Write-Host ('PASS: OwnerBound -> OrganizationCreated -> InitialFiscalPeriodCreated -> durable Completed. SetupOperationId=' + [string]$completed.SetupOperationId)
    Write-Host 'PASS: PostgreSQL 18 first-run records: Owner=1, Organization=1, Unit=1, Branch=1, Warehouse=1, Owner assignments=2, History=6, Outbox=6, FiscalPeriod=1, Accounting receipt=1.'
    Write-Host ('PASS: Desktop was terminated after Completed (pre-crash window=' + $preCrashWindowTitle + '); fresh Startup opened Login directly without Wizard and preserved exact lifecycle bytes.')
    $dashboard = Invoke-OwnerLoginAndAssertDashboard $login
    Close-DashboardAndAssertLogout $dashboard
    Assert-LoginAfterRestart
    Write-Host 'PASS: after Desktop restart, the Wizard did not re-enter and the Wizard-created Owner authenticated to Dashboard again.'
}
else {
    $completed = Assert-CompletedState
    Start-DesktopIfMissing
    $login = Wait-Window $loginTitle 90 -RejectWizard
    Assert-CompletedState | Out-Null
    Write-Host ('PASS: completed installation opened Login directly after Repair/Reinstall. SetupOperationId=' + [string]$completed.SetupOperationId)
    $dashboard = Invoke-OwnerLoginAndAssertDashboard $login
    Close-DashboardAndAssertLogout $dashboard
    Write-Host 'PASS: Wizard-created Owner credentials remained valid after Repair/Reinstall and opened Dashboard; logout revoked the session.'
}
) {
        throw 'Owner recovery-key proof username is outside the generated CI-only identifier shape.'
    }

    $sql = @"
SELECT
 count(*)::text || '|' ||
 count(*) FILTER (WHERE recovery_key.revoked_at_utc IS NULL)::text || '|' ||
 count(*) FILTER (WHERE octet_length(recovery_key.key_digest) = 32)::text
FROM identity.owner_offline_recovery_keys AS recovery_key
JOIN identity.accounts AS account ON account.account_id = recovery_key.account_id
WHERE account.is_bootstrap_account = TRUE
  AND account.login_name_normalized = '$normalized';
"@
    $actual = Invoke-SetupDatabaseQuery -Sql $sql
    if ($actual -cne '1|1|1') {
        throw ('The mandatory Owner recovery-key enrollment did not persist exactly one active 256-bit verifier. SafeCounts=' + $actual)
    }
}

function Wait-ApiReadyForOwnerLogin([int] $TimeoutSeconds = 90) {
    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    if (-not (Test-Path -LiteralPath $networkConfigPath -PathType Leaf)) {
        throw 'Machine-local API network configuration is missing before the Owner Login proof.'
    }

    $networkConfig = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
    $network = $networkConfig.Network
    $apiUri = $null
    if ($network.Mode -cne 'Https' -or [int]$network.Port -ne 5081 -or
        [string]::IsNullOrWhiteSpace([string]$network.ApiBaseUrl) -or
        [string]::IsNullOrWhiteSpace([string]$network.ServerName) -or
        -not [Uri]::TryCreate([string]$network.ApiBaseUrl, [UriKind]::Absolute, [ref]$apiUri) -or
        $apiUri.Scheme -cne 'https' -or $apiUri.Port -ne 5081 -or
        $apiUri.Host -cne [string]$network.ServerName -or $apiUri.AbsolutePath -cne '/') {
        throw 'The API endpoint configuration is not the exact machine-local HTTPS identity expected by the Owner Login proof.'
    }

    # Verify the exact appsettings.json endpoint that Desktop reads at LoginWindow
    # construction. The machine-local network configuration is authoritative;
    # stale desktop settings must never be treated as a successful readiness check.
    $desktopSettingsPath = Join-Path (Split-Path -Parent $DesktopPath) 'appsettings.json'
    if (-not (Test-Path -LiteralPath $desktopSettingsPath -PathType Leaf)) {
        throw 'Installed Desktop appsettings.json is missing before Owner Login.'
    }
    $desktopSettings = Get-Content -LiteralPath $desktopSettingsPath -Raw | ConvertFrom-Json
    $desktopApiUri = $null
    if ([string]::IsNullOrWhiteSpace([string]$desktopSettings.Api.BaseUrl) -or
        -not [Uri]::TryCreate([string]$desktopSettings.Api.BaseUrl, [UriKind]::Absolute, [ref]$desktopApiUri) -or
        $desktopApiUri.AbsoluteUri -cne $apiUri.AbsoluteUri) {
        throw 'Installed Desktop API endpoint does not exactly match the machine-local HTTPS endpoint.'
    }

    # Probe using the same direct, no-proxy, no-redirect transport contract as
    # DesktopApiConnection. Invoke-WebRequest alone may use a different ambient
    # proxy stack and is not sufficient proof for the actual WPF HttpClient.
    $handler = [System.Net.Http.HttpClientHandler]::new()
    $handler.UseProxy = $false
    $handler.AllowAutoRedirect = $false
    $httpClient = [System.Net.Http.HttpClient]::new($handler, $true)
    $httpClient.BaseAddress = $apiUri
    $httpClient.Timeout = [TimeSpan]::FromSeconds(5)
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    $lastFailureType = 'not_checked'
    try {
        do {
            $response = $null
            try {
                $response = $httpClient.GetAsync('health/ready').GetAwaiter().GetResult()
                if ($response.StatusCode -eq [System.Net.HttpStatusCode]::OK) {
                    $payloadText = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
                    $payload = $payloadText | ConvertFrom-Json
                    if ($payload.status -eq 'ready' -and
                        $payload.dependency -eq 'postgresql' -and
                        $payload.identity -eq 'verified' -and
                        $payload.identityAccess -eq 'ready' -and
                        [int]$payload.serverMajor -eq 18) {
                        Write-Host 'PASS: installed Desktop appsettings matches the machine-pinned HTTPS endpoint and a direct no-proxy HttpClient verified PostgreSQL 18/IdentityAccess readiness.'
                        return
                    }
                    $lastFailureType = 'readiness_contract_mismatch'
                } else {
                    $lastFailureType = 'http_status_' + [string][int]$response.StatusCode
                }
            } catch {
                $lastFailureType = $_.Exception.GetType().Name
            } finally {
                if ($null -ne $response) { $response.Dispose() }
            }
            Start-Sleep -Milliseconds 500
        } while ([DateTime]::UtcNow -lt $deadline)
    } finally {
        $httpClient.Dispose()
    }

    throw ('The direct Desktop-equivalent HTTPS HttpClient did not reach IdentityAccess/PostgreSQL readiness. LastFailureType=' + $lastFailureType)
}
function Invoke-OwnerLoginAndAssertDashboard($LoginProcess) {
    Wait-ApiReadyForOwnerLogin
    $proof = Read-OwnerLoginProof
    $result = $null
    try {
        $shell = New-Object -ComObject WScript.Shell
        if (-not $shell.AppActivate([int]$LoginProcess.Id)) {
            throw 'Could not activate the actual WPF Login window in the original interactive Setup session.'
        }
        Start-Sleep -Milliseconds 250

        # Wait for the newly created WPF window's UI Automation tree to be published.
        # MainWindowTitle can become visible before all AutomationIds are available,
        # particularly after an installer Repair has restarted the Desktop process.
        $controlDeadline = [DateTime]::UtcNow.AddSeconds(20)
        $root = $null
        $usernameControl = $null
        $passwordControl = $null
        $submitControl = $null
        do {
            $LoginProcess.Refresh()
            if ($LoginProcess.MainWindowHandle -ne [IntPtr]::Zero) {
                $candidateRoot = [System.Windows.Automation.AutomationElement]::FromHandle(
                    $LoginProcess.MainWindowHandle)
                $candidateUsername = Find-ControlOptional $candidateRoot 'IdentityAccess.Login.Username'
                $candidatePassword = Find-ControlOptional $candidateRoot 'IdentityAccess.Login.Password'
                $candidateSubmit = Find-ControlOptional $candidateRoot 'IdentityAccess.Login.Submit'
                if ($null -ne $candidateUsername -and
                    $null -ne $candidatePassword -and
                    $null -ne $candidateSubmit) {
                    $root = $candidateRoot
                    $usernameControl = $candidateUsername
                    $passwordControl = $candidatePassword
                    $submitControl = $candidateSubmit
                    break
                }
            }
            Start-Sleep -Milliseconds 200
        } while ([DateTime]::UtcNow -lt $controlDeadline)

        if ($null -eq $submitControl) {
            throw 'The WPF Login window did not publish its username, password and submit AutomationIds within 20 seconds.'
        }
        $usernameValue = [System.Windows.Automation.ValuePattern]$usernameControl.GetCurrentPattern(
            [System.Windows.Automation.ValuePattern]::Pattern)
        $usernameValue.SetValue($proof.Username)

        $passwordControl.SetFocus()
        $focusDeadline = [DateTime]::UtcNow.AddSeconds(5)
        while (-not $passwordControl.Current.HasKeyboardFocus -and [DateTime]::UtcNow -lt $focusDeadline) {
            $null = $shell.AppActivate([int]$LoginProcess.Id)
            $passwordControl.SetFocus()
            Start-Sleep -Milliseconds 100
        }
        if (-not $passwordControl.Current.HasKeyboardFocus) {
            throw 'The actual WPF PasswordBox did not acquire keyboard focus; the test will not submit an empty password.'
        }
        # The generated test password is strictly ASCII alphanumeric, so SendKeys
        # has no reserved metacharacters (+, ^, %, ~, braces or parentheses).
        [System.Windows.Forms.SendKeys]::SendWait($proof.Password)
        Start-Sleep -Milliseconds 200
        if ($usernameValue.Current.Value -cne $proof.Username -or -not $submitControl.Current.IsEnabled) {
            throw 'The actual WPF Login form did not retain the generated Owner username or enable its submit control.'
        }

        $submitControl.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
        $dashboard = $null
        $loginDeadline = [DateTime]::UtcNow.AddSeconds(90)
        $lastLoginMessage = ''
        $passwordChangeSubmitted = $false
        do {
            foreach ($candidate in @(Get-DesktopProcesses)) {
                $candidate.Refresh()
                if ($candidate.MainWindowTitle -ceq $dashboardTitle) {
                    Assert-DesktopOwner $candidate
                    # Never accept a Dashboard transition unless the mandatory
                    # offline recovery verifier is present in PostgreSQL.
                    Assert-OwnerRecoveryKeyEnrollment -Username $proof.Username
                    $dashboard = $candidate
                    break
                }
                if ($candidate.MainWindowTitle -ceq $loginTitle) {
                    $loginRoot = [System.Windows.Automation.AutomationElement]::FromHandle($candidate.MainWindowHandle)
                    # First-login Owner credentials are temporary. IdentityAccess correctly
                    # collapses LoginPanel and exposes the mandatory password-change panel.
                    # In that state Login.Submit is absent from UI Automation by design.
                    $changeButton = Find-ControlOptional $loginRoot 'IdentityAccess.Login.PasswordChange.Submit'
                    if ($null -ne $changeButton -and -not $passwordChangeSubmitted) {
                        $newControl = Find-Control $loginRoot 'IdentityAccess.Login.PasswordChange.New'
                        $confirmControl = Find-Control $loginRoot 'IdentityAccess.Login.PasswordChange.Confirm'
                        $newOwnerPassword = 'CIOwner' + [Guid]::NewGuid().ToString('N').Substring(0, 12)
                        foreach ($control in @($newControl, $confirmControl)) {
                            $control.SetFocus()
                            [System.Windows.Forms.SendKeys]::SendWait('^a')
                            [System.Windows.Forms.SendKeys]::SendWait($newOwnerPassword)
                        }
                        # LoginWindow pre-populates CurrentPasswordBox with the exact
                        # credential that created the pending authenticated token.
                        if (-not $changeButton.Current.IsEnabled) {
                            throw 'The mandatory Owner password-change form did not enable submit after matching valid values were entered.'
                        }
                        $changeButton.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
                        $proof.Password = $newOwnerPassword
                        $passwordChangeSubmitted = $true
                        Write-Host 'Invoked the real mandatory first-login Owner password-change flow; waiting for server-validated Dashboard.'
                    } else {
                        $messageElement = Find-ControlOptional $loginRoot 'IdentityAccess.Login.Message'
                        $loginMessage = if ($null -ne $messageElement) {
                            [string]$messageElement.Current.Name
                        } else { '' }
                        $loginButton = Find-ControlOptional $loginRoot 'IdentityAccess.Login.Submit'
                        if ($null -ne $loginButton) {
                            if (-not [string]::IsNullOrWhiteSpace($loginMessage)) {
                                $lastLoginMessage = $loginMessage
                            }
                            if ($loginButton.Current.IsEnabled -and
                                -not [string]::IsNullOrWhiteSpace($lastLoginMessage) -and
                                $lastLoginMessage -cne 'در حال اعتبارسنجی حساب و نشست...') {
                                throw ('The real WPF Login rejected the Owner attempt. Safe UI status: ' + $lastLoginMessage)
                            }
                        } elseif ($passwordChangeSubmitted -and -not [string]::IsNullOrWhiteSpace($loginMessage)) {
                            $lastLoginMessage = $loginMessage
                        }
                    }
                }
            }
            if ($null -ne $dashboard) { break }
            Start-Sleep -Milliseconds 250
        } while ([DateTime]::UtcNow -lt $loginDeadline)

        if ($null -eq $dashboard) {
            if (-not [string]::IsNullOrWhiteSpace($lastLoginMessage)) {
                throw ('The real WPF Login did not transition to Dashboard. Last safe UI status: ' + $lastLoginMessage)
            }
            throw 'The real WPF Login did not transition to Dashboard within 90 seconds; no safe UI error message was exposed.'
        }
        if ($dashboard.Id -ne $LoginProcess.Id) {
            throw 'The ordinary Login-to-Dashboard transition created or selected a different Desktop process.'
        }
        $dashboardRoot = [System.Windows.Automation.AutomationElement]::FromHandle($dashboard.MainWindowHandle)
        $ownerStatus = Find-Control $dashboardRoot 'Dashboard.Status'
        if ($ownerStatus.Current.Name -cne 'مالک اصلی وارد شده است.') {
            throw 'The Dashboard did not receive the server-validated immutable Product Owner authority.'
        }
        Assert-OwnerDatabaseSession -Username $proof.Username -ExpectLiveSession $true
        $result = [pscustomobject]@{ Process = $dashboard; Username = [string]$proof.Username }
        Write-Host 'PASS: real WPF Login accepted the Wizard-created Owner credentials; IdentityAccess verified the immutable Owner Binding and the same Desktop process displayed the Owner Dashboard.'
        Write-Host 'PASS: PostgreSQL 18 contains exactly one enabled bound Owner and one live session for successful Login.'
    }
    finally {
        if ($null -ne $proof) {
            $proof.Password = $null
            $proof.Username = $null
        }
        $proof = $null
    }
    return $result
}
function Close-DashboardAndAssertLogout($DashboardResult) {
    $process = $DashboardResult.Process
    $username = [string]$DashboardResult.Username
    $process.Refresh()
    if (-not $process.HasExited) {
        if (-not $process.CloseMainWindow() -or -not $process.WaitForExit(30000)) {
            throw 'The authenticated Owner Dashboard did not close normally and revoke its session.'
        }
    }
    Start-Sleep -Milliseconds 400
    Assert-OwnerDatabaseSession -Username $username -ExpectLiveSession $false
    Write-Host 'PASS: closing the real Owner Dashboard revoked its PostgreSQL-backed IdentityAccess session.'
}
function Assert-LoginAfterRestart {
    $before = Assert-CompletedState
    Start-DesktopIfMissing
    $login = Wait-Window $loginTitle 90 -RejectWizard
    $after = Assert-CompletedState
    if ([string]$before.InstallationId -cne [string]$after.InstallationId -or
        [string]$before.SetupOperationId -cne [string]$after.SetupOperationId) { throw 'Setup identity changed during Desktop restart.' }
    $dashboard = Invoke-OwnerLoginAndAssertDashboard $login
    Close-DashboardAndAssertLogout $dashboard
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
    # Kill Desktop immediately after durable Completed read-back. The next
    # process must derive Login from the persisted module receipt chain, not UI state.
    $completedStateHash = (Get-FileHash -LiteralPath $SetupStatePath -Algorithm SHA256).Hash
    $beforeCrash = Assert-CompletedState
    $wizard.Refresh()
    $preCrashWindowTitle = [string]$wizard.MainWindowTitle
    if ($wizard.HasExited -or $wizard.MainWindowHandle -eq [IntPtr]::Zero) {
        throw 'The Desktop process exited before the post-Completed crash/restart proof could terminate the exact process.'
    }
    Stop-Process -Id $wizard.Id -Force -ErrorAction Stop
    $processExitDeadline = [DateTime]::UtcNow.AddSeconds(15)
    while ($null -ne (Get-Process -Id $wizard.Id -ErrorAction SilentlyContinue) -and
           [DateTime]::UtcNow -lt $processExitDeadline) {
        Start-Sleep -Milliseconds 100
    }
    if ($null -ne (Get-Process -Id $wizard.Id -ErrorAction SilentlyContinue)) {
        throw 'The exact Desktop process did not terminate after the post-Completed crash injection.'
    }
    if (@(Get-DesktopProcesses).Count -ne 0) {
        throw 'A second Desktop process appeared during the single-process crash/restart proof.'
    }
    Start-DesktopIfMissing
    $login = Wait-Window $loginTitle 90 -RejectWizard
    $afterCrash = Assert-CompletedState
    $afterCrashStateHash = (Get-FileHash -LiteralPath $SetupStatePath -Algorithm SHA256).Hash
    if ([string]$beforeCrash.InstallationId -cne [string]$afterCrash.InstallationId -or
        [string]$beforeCrash.SetupOperationId -cne [string]$afterCrash.SetupOperationId -or
        $completedStateHash -cne $afterCrashStateHash) {
        throw 'The completed lifecycle or its immutable installation/operation identity changed across the post-Completed process crash.'
    }
    Assert-PostgreSqlRows
    Assert-AuditSecurityDelivery
    Write-Host ('PASS: OwnerBound -> OrganizationCreated -> InitialFiscalPeriodCreated -> durable Completed. SetupOperationId=' + [string]$completed.SetupOperationId)
    Write-Host 'PASS: PostgreSQL 18 first-run records: Owner=1, Organization=1, Unit=1, Branch=1, Warehouse=1, Owner assignments=2, History=6, Outbox=6, FiscalPeriod=1, Accounting receipt=1.'
    Write-Host ('PASS: Desktop was terminated after Completed (pre-crash window=' + $preCrashWindowTitle + '); fresh Startup opened Login directly without Wizard and preserved exact lifecycle bytes.')
    $dashboard = Invoke-OwnerLoginAndAssertDashboard $login
    Close-DashboardAndAssertLogout $dashboard
    Assert-LoginAfterRestart
    Write-Host 'PASS: after Desktop restart, the Wizard did not re-enter and the Wizard-created Owner authenticated to Dashboard again.'
}
else {
    $completed = Assert-CompletedState
    Start-DesktopIfMissing
    $login = Wait-Window $loginTitle 90 -RejectWizard
    Assert-CompletedState | Out-Null
    Write-Host ('PASS: completed installation opened Login directly after Repair/Reinstall. SetupOperationId=' + [string]$completed.SetupOperationId)
    $dashboard = Invoke-OwnerLoginAndAssertDashboard $login
    Close-DashboardAndAssertLogout $dashboard
    Write-Host 'PASS: Wizard-created Owner credentials remained valid after Repair/Reinstall and opened Dashboard; logout revoked the session.'
}
