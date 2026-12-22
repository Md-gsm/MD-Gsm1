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
function Get-WindowAutomationRoot($Process) {
    # WPF can replace its HWND while switching from Login to an owned modal,
    # especially immediately after installer Repair. Process.MainWindowHandle
    # may briefly return the stale HWND; UIA then throws COMException
    # (E_FAIL / "Unrecognized error"). Treat only that transient window race as
    # not-yet-ready and let the caller retry against the current process handle.
    try {
        $Process.Refresh()
        if ($Process.HasExited) { return $null }
        $handle = $Process.MainWindowHandle
        if ($handle -eq [IntPtr]::Zero) { return $null }
        return [System.Windows.Automation.AutomationElement]::FromHandle($handle)
    }
    catch [System.Runtime.InteropServices.COMException] {
        return $null
    }
    catch [System.Windows.Automation.ElementNotAvailableException] {
        return $null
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
function Find-TopLevelWindowOptional([int] $ProcessId, [string] $Title) {
    if ($ProcessId -lt 1 -or [string]::IsNullOrWhiteSpace($Title)) {
        throw 'A real Desktop process identifier and exact modal window title are required.'
    }

    $processCondition = [System.Windows.Automation.PropertyCondition]::new(
        [System.Windows.Automation.AutomationElement]::ProcessIdProperty, $ProcessId)
    # WPF ShowDialog creates an owned top-level HWND. Depending on the UIA
    # provider/Windows build, an owned modal can be exposed below its owner in
    # the Automation tree rather than as an immediate Desktop child. Search the
    # full process-scoped subtree and accept only Window control types.
    $windows = [System.Windows.Automation.AutomationElement]::RootElement.FindAll(
        [System.Windows.Automation.TreeScope]::Descendants, $processCondition)
    foreach ($window in $windows) {
        try {
            if ($window.Current.ControlType -eq [System.Windows.Automation.ControlType]::Window -and
                $window.Current.Name -ceq $Title) {
                return $window
            }
        }
        catch [System.Windows.Automation.ElementNotAvailableException] {
            # A modal window may close while the UI Automation tree is enumerated.
        }
    }

    return $null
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
function Get-CanonicalGuidText([object] $Value, [string] $Name) {
    $parsed = [Guid]::Empty
    if (-not [Guid]::TryParseExact([string]$Value, 'D', [ref]$parsed) -or $parsed -eq [Guid]::Empty) {
        throw ('The durable Organization receipt has an invalid ' + $Name + ' reference.')
    }
    return $parsed.ToString('D')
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

    # The exact staged inputs are the source of truth for the real Organization
    # and Accounting writes. Validate their operation binding before constructing
    # the disposable proof query; do not infer expected values from DB output.
    $setupDocument = Get-Content -LiteralPath $SetupStatePath -Raw | ConvertFrom-Json -ErrorAction Stop
    $firstRunInputs = $setupDocument.FirstRunInputs
    if ($null -eq $firstRunInputs -or
        [int]$firstRunInputs.ContractVersion -ne 1 -or
        [Guid]::ParseExact([string]$firstRunInputs.InstallationId, 'D') -ne [Guid]::ParseExact([string]$s.InstallationId, 'D') -or
        [Guid]::ParseExact([string]$firstRunInputs.SetupOperationId, 'D') -ne [Guid]::ParseExact([string]$s.SetupOperationId, 'D')) {
        throw 'The persisted first-run input snapshot is missing or is not bound to the exact installation/setup operation.'
    }

    $expectedShopName = [string]$firstRunInputs.ShopDisplayName
    $jalaliFiscalYear = [int]$firstRunInputs.JalaliFiscalYear
    if ([string]::IsNullOrWhiteSpace($expectedShopName) -or $expectedShopName -cne $expectedShopName.Trim()) {
        throw 'The persisted first-run shop name is empty or non-canonical.'
    }

    $persianCalendar = New-Object System.Globalization.PersianCalendar
    try {
        $lastDayOfYear = $persianCalendar.GetDaysInMonth($jalaliFiscalYear, 12)
        $expectedPeriodStart = $persianCalendar.ToDateTime($jalaliFiscalYear, 1, 1, 0, 0, 0, 0).ToString(
            'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
        $expectedPeriodEnd = $persianCalendar.ToDateTime($jalaliFiscalYear, 12, $lastDayOfYear, 0, 0, 0, 0).ToString(
            'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
    } catch {
        $failureType = $_.Exception.GetType().FullName
        $failureMessage = $_.Exception.Message
        throw ('The persisted Jalali fiscal year cannot be converted to a valid inclusive Gregorian date range. ' +
            'FailureType=' + $failureType + '; Failure=' + $failureMessage)
    }

    $installationIdSql = Get-CanonicalGuidText $s.InstallationId 'InstallationId'
    $setupOperationIdSql = Get-CanonicalGuidText $s.SetupOperationId 'SetupOperationId'
    $shopNameSql = $expectedShopName.Replace("'", "''")

    # Bind Platform's module receipt projection to the exact immutable
    # Organization receipt and every resource/assignment committed in PostgreSQL.
    $organizationReceipt = $s.Receipts.OrganizationCreated
    $organizationReferences = $organizationReceipt.ResourceReferences
    if ($null -eq $organizationReferences) {
        throw 'The durable Platform OrganizationCreated receipt has no resource references.'
    }
    $ownerAccountIdSql = Get-CanonicalGuidText $s.Receipts.OwnerBound.ResourceReferences.AccountId 'Owner AccountId'
    $organizationReceiptIdSql = Get-CanonicalGuidText $organizationReceipt.ModuleReceiptId 'Organization receipt ID'
    $organizationIdSql = Get-CanonicalGuidText $organizationReferences.OrganizationId 'OrganizationId'
    $organizationUnitIdSql = Get-CanonicalGuidText $organizationReferences.OrganizationUnitId 'OrganizationUnitId'
    $branchIdSql = Get-CanonicalGuidText $organizationReferences.BranchId 'BranchId'
    $warehouseIdSql = Get-CanonicalGuidText $organizationReferences.WarehouseId 'WarehouseId'
    $organizationOwnerAccountIdSql = Get-CanonicalGuidText $organizationReferences.OwnerAccountId 'Organization OwnerAccountId'
    $organizationAccountIdSql = Get-CanonicalGuidText $organizationReferences.AccountId 'Organization AccountId'
    $branchAssignmentIdSql = Get-CanonicalGuidText $organizationReferences.AccountBranchAssignmentId 'Branch assignment ID'
    $warehouseAssignmentIdSql = Get-CanonicalGuidText $organizationReferences.AccountWarehouseAssignmentId 'Warehouse assignment ID'
    $accountingReceipt = $s.Receipts.InitialFiscalPeriodCreated
    if ($null -eq $accountingReceipt) {
        throw 'The durable Platform InitialFiscalPeriodCreated receipt is missing.'
    }
    $accountingReferences = $accountingReceipt.ResourceReferences
    if ($null -eq $accountingReferences) {
        throw 'The durable Platform InitialFiscalPeriodCreated receipt has no resource references.'
    }
    $accountingReceiptIdSql = Get-CanonicalGuidText $accountingReceipt.ModuleReceiptId 'Accounting receipt ID'
    $accountingFiscalPeriodIdSql = Get-CanonicalGuidText $accountingReferences.FiscalPeriodId 'FiscalPeriodId'
    $accountingOrganizationIdSql = Get-CanonicalGuidText $accountingReferences.OrganizationId 'Accounting OrganizationId'
    $accountingFingerprintSql = ([string]$accountingReceipt.PayloadFingerprint).ToLowerInvariant()
    $accountingCreatedAt = [DateTimeOffset]::Parse(
        [string]$accountingReceipt.CommittedAtUtc,
        [System.Globalization.CultureInfo]::InvariantCulture).ToUniversalTime()
    $accountingCreatedAtSql = $accountingCreatedAt.ToString(
        'yyyy-MM-ddTHH:mm:ss.ffffffzzz',
        [System.Globalization.CultureInfo]::InvariantCulture)
    $organizationFingerprintSql = ([string]$organizationReceipt.PayloadFingerprint).ToLowerInvariant()
    $accountingCanonicalPayload = 'MDGSM.ACCOUNTING.INITIAL_FISCAL_PERIOD|v1|PERSIAN|' +
        $organizationIdSql.ToLowerInvariant() + '|' +
        $jalaliFiscalYear.ToString('D4', [System.Globalization.CultureInfo]::InvariantCulture) + '|' +
        $expectedPeriodStart + '|' + $expectedPeriodEnd
    $expectedAccountingFingerprint = [Convert]::ToHexString(
        [System.Security.Cryptography.SHA256]::HashData(
            [System.Text.Encoding]::UTF8.GetBytes($accountingCanonicalPayload))).ToLowerInvariant()
    if ($accountingReceiptIdSql -cne $setupOperationIdSql -or
        $accountingOrganizationIdSql -cne $organizationIdSql -or
        $accountingFingerprintSql -notmatch '^[0-9a-f]{64}    if ($organizationFingerprintSql -notmatch '^[0-9a-f]{64}$' -or
        $organizationAccountIdSql -cne $ownerAccountIdSql -or
        $organizationOwnerAccountIdSql -cne $ownerAccountIdSql -or
        $accountingOrganizationIdSql -cne $organizationIdSql) {
        throw 'The Platform Organization/Accounting receipts do not carry the same verified Owner and Organization identities.'
    }

    $admin = Unprotect-AdminSecret
    $old = [Environment]::GetEnvironmentVariable('PGPASSWORD', 'Process')
    try {
        [Environment]::SetEnvironmentVariable('PGPASSWORD', [string]$admin.SuperuserPassword, 'Process')
        $sql = @"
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
 (SELECT count(*) FROM accounting.initial_fiscal_period_receipts)::text || '|' ||
 (SELECT count(*)
    FROM organization.organization_units AS unit
    JOIN organization.organizations AS org ON org.organization_id = unit.organization_id
   WHERE org.installation_id = '$installationIdSql'
     AND unit.unit_name = '$shopNameSql')::text || '|' ||
 (SELECT count(*)
    FROM accounting.initial_fiscal_period_receipts AS receipt
    JOIN accounting.fiscal_periods AS period
      ON period.period_id = receipt.period_id
     AND period.organization_id = receipt.organization_id
   WHERE receipt.installation_id = '$installationIdSql'
     AND receipt.setup_operation_id = '$setupOperationIdSql'
     AND receipt.organization_id = '$organizationIdSql'
     AND receipt.period_id = '$accountingFiscalPeriodIdSql'
     AND receipt.payload_fingerprint_version = 1
     AND encode(receipt.payload_fingerprint, 'hex') = '$accountingFingerprintSql'
     AND receipt.created_at_utc = TIMESTAMPTZ '$accountingCreatedAtSql'
     AND isfinite(receipt.created_at_utc)
     AND period.period_id = '$accountingFiscalPeriodIdSql'
     AND period.organization_id = '$organizationIdSql'
     AND period.starts_on = DATE '$expectedPeriodStart'
     AND period.ends_on = DATE '$expectedPeriodEnd'
     AND period.status = 'Open'
     AND period.version = 1)::text || '|' ||
 (SELECT count(*)
    FROM accounting.initial_fiscal_period_receipts AS accounting_receipt
   WHERE accounting_receipt.setup_operation_id = '$accountingReceiptIdSql'
     AND accounting_receipt.installation_id = '$installationIdSql'
     AND accounting_receipt.organization_id = '$organizationIdSql'
     AND accounting_receipt.period_id = '$accountingFiscalPeriodIdSql'
     AND accounting_receipt.payload_fingerprint_version = 1
     AND encode(accounting_receipt.payload_fingerprint, 'hex') = '$accountingFingerprintSql'
     AND accounting_receipt.created_at_utc = TIMESTAMPTZ '$accountingCreatedAtSql'
     AND isfinite(accounting_receipt.created_at_utc))::text || '|' ||
 (SELECT count(*)
    FROM organization.first_run_receipts AS org_receipt
   WHERE org_receipt.receipt_id = '$organizationReceiptIdSql'
     AND org_receipt.installation_id = '$installationIdSql'
     AND org_receipt.setup_operation_id = '$setupOperationIdSql'
     AND org_receipt.step_code = 'OrganizationCreated'
     AND org_receipt.contract_version = 2
     AND org_receipt.organization_id = '$organizationIdSql'
     AND org_receipt.organization_unit_id = '$organizationUnitIdSql'
     AND org_receipt.branch_id = '$branchIdSql'
     AND org_receipt.warehouse_id = '$warehouseIdSql'
     AND org_receipt.owner_account_id = '$ownerAccountIdSql'
     AND org_receipt.account_branch_assignment_id = '$branchAssignmentIdSql'
     AND org_receipt.account_warehouse_assignment_id = '$warehouseAssignmentIdSql'
     AND encode(org_receipt.payload_fingerprint, 'hex') = '$organizationFingerprintSql')::text || '|' ||
 (SELECT count(*)
    FROM organization.organizations AS org
   WHERE org.organization_id = '$organizationIdSql'
     AND org.installation_id = '$installationIdSql'
     AND org.status_code = 'ACTIVE')::text || '|' ||
 (SELECT count(*)
    FROM organization.organization_units AS unit
   WHERE unit.organization_unit_id = '$organizationUnitIdSql'
     AND unit.organization_id = '$organizationIdSql'
     AND unit.unit_code = 'SHOP'
     AND unit.unit_name = '$shopNameSql'
     AND unit.status_code = 'ACTIVE')::text || '|' ||
 (SELECT count(*)
    FROM organization.branches AS branch
   WHERE branch.branch_id = '$branchIdSql'
     AND branch.organization_id = '$organizationIdSql'
     AND branch.branch_code = 'MAIN'
     AND branch.lifecycle_state = 'ACTIVE')::text || '|' ||
 (SELECT count(*)
    FROM organization.warehouses AS warehouse
   WHERE warehouse.warehouse_id = '$warehouseIdSql'
     AND warehouse.organization_id = '$organizationIdSql'
     AND warehouse.branch_id = '$branchIdSql'
     AND warehouse.warehouse_code = 'DEFAULT'
     AND warehouse.lifecycle_state = 'ACTIVE')::text || '|' ||
 (SELECT count(*)
    FROM organization.account_branch_assignments AS branch_assignment
   WHERE branch_assignment.assignment_id = '$branchAssignmentIdSql'
     AND branch_assignment.account_id = '$ownerAccountIdSql'
     AND branch_assignment.branch_id = '$branchIdSql'
     AND branch_assignment.lifecycle_state = 'ACTIVE'
     AND branch_assignment.assigned_by_account_id = '$ownerAccountIdSql'
     AND branch_assignment.assignment_reason = 'Initial first-run Organization bootstrap'
     AND branch_assignment.correlation_id = '$setupOperationIdSql'
     AND branch_assignment.revoked_at_utc IS NULL
     AND branch_assignment.revoked_by_account_id IS NULL
     AND branch_assignment.revocation_reason IS NULL)::text || '|' ||
 (SELECT count(*)
    FROM organization.account_warehouse_assignments AS warehouse_assignment
   WHERE warehouse_assignment.assignment_id = '$warehouseAssignmentIdSql'
     AND warehouse_assignment.account_id = '$ownerAccountIdSql'
     AND warehouse_assignment.warehouse_id = '$warehouseIdSql'
     AND warehouse_assignment.lifecycle_state = 'ACTIVE'
     AND warehouse_assignment.assigned_by_account_id = '$ownerAccountIdSql'
     AND warehouse_assignment.assignment_reason = 'Initial first-run Organization bootstrap'
     AND warehouse_assignment.correlation_id = '$setupOperationIdSql'
     AND warehouse_assignment.revoked_at_utc IS NULL
     AND warehouse_assignment.revoked_by_account_id IS NULL
     AND warehouse_assignment.revocation_reason IS NULL)::text || '|' ||
 (SELECT count(*)
    FROM organization.relationship_history AS history
   WHERE history.correlation_id = '$setupOperationIdSql'
     AND history.actor_account_id = '$ownerAccountIdSql'
     AND (
        (history.resource_kind = 1 AND history.resource_id = '$organizationIdSql'
            AND history.operation_code = 'organization.first.run.created')
        OR (history.resource_kind = 2 AND history.resource_id = '$organizationUnitIdSql'
            AND history.operation_code = 'organization.unit.first.run.created')
        OR (history.resource_kind = 5 AND history.resource_id = '$branchIdSql'
            AND history.operation_code = 'organization.branch.first.run.created')
        OR (history.resource_kind = 6 AND history.resource_id = '$warehouseIdSql'
            AND history.operation_code = 'organization.warehouse.first.run.created')
        OR (history.resource_kind = 8 AND history.resource_id = '$branchAssignmentIdSql'
            AND history.operation_code = 'organization.assignment.branch.first.run.created')
        OR (history.resource_kind = 9 AND history.resource_id = '$warehouseAssignmentIdSql'
            AND history.operation_code = 'organization.assignment.warehouse.first.run.created')
     ))::text || '|' ||
 (SELECT count(DISTINCT history.resource_id)
    FROM organization.relationship_history AS history
   WHERE history.correlation_id = '$setupOperationIdSql'
     AND history.actor_account_id = '$ownerAccountIdSql'
     AND (
        (history.resource_kind = 1 AND history.resource_id = '$organizationIdSql'
            AND history.operation_code = 'organization.first.run.created')
        OR (history.resource_kind = 2 AND history.resource_id = '$organizationUnitIdSql'
            AND history.operation_code = 'organization.unit.first.run.created')
        OR (history.resource_kind = 5 AND history.resource_id = '$branchIdSql'
            AND history.operation_code = 'organization.branch.first.run.created')
        OR (history.resource_kind = 6 AND history.resource_id = '$warehouseIdSql'
            AND history.operation_code = 'organization.warehouse.first.run.created')
        OR (history.resource_kind = 8 AND history.resource_id = '$branchAssignmentIdSql'
            AND history.operation_code = 'organization.assignment.branch.first.run.created')
        OR (history.resource_kind = 9 AND history.resource_id = '$warehouseAssignmentIdSql'
            AND history.operation_code = 'organization.assignment.warehouse.first.run.created')
     ))::text || '|' ||
 (SELECT count(*)
    FROM organization.audit_outbox_events AS event
    JOIN organization.relationship_history AS history
      ON history.event_id = event.source_event_id
   WHERE event.source_module_code = 'organization'
     AND event.correlation_id = '$setupOperationIdSql'
     AND event.audit_stream_id = '$organizationIdSql'
     AND history.correlation_id = event.correlation_id
     AND history.actor_account_id = '$ownerAccountIdSql'
     AND event.actor_type_code = 'account'
     AND event.actor_id = history.actor_account_id
     AND event.source_event_id = history.event_id
     AND event.event_type_code = CASE history.operation_code
         WHEN 'organization.first.run.created' THEN 'organization.first.run.root.created'
         WHEN 'organization.unit.first.run.created' THEN 'organization.first.run.shop.unit.created'
         WHEN 'organization.branch.first.run.created' THEN 'organization.first.run.main.branch.created'
         WHEN 'organization.warehouse.first.run.created' THEN 'organization.first.run.default.warehouse.created'
         WHEN 'organization.assignment.branch.first.run.created' THEN 'organization.first.run.product.owner.direct.branch.assignment.created'
         WHEN 'organization.assignment.warehouse.first.run.created' THEN 'organization.first.run.product.owner.direct.warehouse.assignment.created'
         ELSE ''
     END
     AND event.schema_version = 1
     AND event.canonicalization_version = 1
     AND event.hash_algorithm_code = 'SHA-256'
     AND event.contract_version = '1.0'
     AND octet_length(event.intent_digest) = 32
     AND event.outcome_code = 'succeeded'
     AND event.metadata_json = '{}'::jsonb
     AND event.causation_id IS NULL
     AND (
         (history.approval_mode = 3 AND event.subject_type_code = 'account'
             AND event.subject_id = history.subject_account_id)
         OR (history.approval_mode = 1 AND event.subject_type_code IS NULL
             AND event.subject_id IS NULL)
     ))::text || '|' ||
 (SELECT count(*)
    FROM organization.audit_outbox_delivery AS delivery
    JOIN organization.audit_outbox_events AS event USING (event_id)
   WHERE event.source_module_code = 'organization'
     AND event.correlation_id = '$setupOperationIdSql'
     AND event.audit_stream_id = '$organizationIdSql')::text;
"@
        $result = & $PsqlPath -X -w -h 127.0.0.1 -p ([string]$port) -U postgres -d mdgsm -v ON_ERROR_STOP=1 -t -A -q -c $sql 2>&1
        $code = $LASTEXITCODE
        $actual = (@($result | ForEach-Object { [string]$_ }) -join '').Trim()
        $expected = '1|1|1|1|1|1|1|1|6|6|1|1|1|1|1|1|1|1|1|1|1|1|6|6|6|6'
        if ($code -ne 0 -or $actual -cne $expected) {
            throw ('PostgreSQL first-run row/value proof failed. ExitCode=' + $code + '; Expected=' + $expected + '; Actual=' + $actual)
        }

        Write-Host 'PASS: Platform OrganizationCreated receipt ID/fingerprint and all resource references exactly match the immutable PostgreSQL receipt, resources and Owner assignments.'
        Write-Host 'PASS: the Platform Accounting receipt ID, PeriodId, OrganizationId, fingerprint and database UTC timestamp exactly match the immutable PostgreSQL receipt and FiscalPeriod.'
        Write-Host ('PASS: exact WPF shop name was committed by Organization and Jalali fiscal year ' +
            $jalaliFiscalYear + ' was committed by Accounting as ' + $expectedPeriodStart + ' through ' +
            $expectedPeriodEnd + ' (inclusive).')
    } finally {
        [Environment]::SetEnvironmentVariable('PGPASSWORD', $old, 'Process')
        $admin = $null
    }
}
function Assert-NoOpeningFinanceInventoryDocuments {
    # Query the real PostgreSQL catalog, not a hard-coded list of table names.
    # All rows in Finance, Inventory and Stock module tables are forbidden during
    # first-run. Accounting may contain only the two setup-owned FiscalPeriod rows.
    # The final predicate also catches recognizable financial/stock document tables
    # if a later migration places them outside their owning module schema.
    $sql = @'
DO $$
DECLARE
    candidate record;
    candidate_rows bigint;
BEGIN
    FOR candidate IN
        SELECT namespace.nspname, relation.relname
          FROM pg_catalog.pg_class AS relation
          JOIN pg_catalog.pg_namespace AS namespace ON namespace.oid = relation.relnamespace
         WHERE relation.relkind IN ('r', 'p')
           AND (
                namespace.nspname IN ('finance', 'inventory', 'stock')
                OR (
                    namespace.nspname = 'accounting'
                    AND relation.relname NOT IN ('fiscal_periods', 'initial_fiscal_period_receipts')
                )
                OR (
                    namespace.nspname NOT IN (
                        'pg_catalog', 'information_schema', 'identity', 'identity_bootstrap',
                        'organization', 'audit_security', 'auditsecurity', 'persons',
                        'finance', 'accounting', 'inventory', 'stock')
                    AND lower(relation.relname) ~
                        '(journal|voucher|transaction|posting|ledger|opening.?balance|balance|stock|inventory|valuation|movement|position|quantity|count|invoice|payment|receipt|cash|bank)'
                )
           )
    LOOP
        EXECUTE pg_catalog.format(
            'SELECT count(*) FROM %I.%I',
            candidate.nspname,
            candidate.relname)
        INTO candidate_rows;

        IF candidate_rows <> 0 THEN
            RAISE EXCEPTION
                'First-run created forbidden Finance/Inventory rows: %.% contains % row(s).',
                candidate.nspname, candidate.relname, candidate_rows
                USING ERRCODE = 'P0001';
        END IF;
    END LOOP;
END
$$;
SELECT 'no-opening-finance-inventory-rows';
'@
    $actual = Invoke-SetupDatabaseQuery -Sql $sql
    if ($actual -cne 'no-opening-finance-inventory-rows') {
        throw ('The first-run Finance/Inventory negative PostgreSQL assertion returned an unexpected result: ' + $actual)
    }
    Write-Host 'PASS: PostgreSQL catalog scan found no Finance/Inventory/Stock rows, no additional Accounting tables with rows, and no recognized financial or inventory document rows outside those schemas.'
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
function Get-NormalizedOwnerProofUsername([string] $Username) {
    $normalized = $Username.Normalize([System.Text.NormalizationForm]::FormC).ToUpperInvariant()
    if ($normalized -notmatch '^CIOWNER[0-9A-F]{12}$') {
        throw 'Owner recovery-key proof username is outside the generated CI-only identifier shape.'
    }
    return $normalized
}

function Revoke-OwnerRecoveryKeyForNormalLoginProof([string] $Username) {
    $normalized = Get-NormalizedOwnerProofUsername $Username
    # This proof runs for multiple Login/restart cycles. Revoke exactly once,
    # then verify the already-revoked state on later cycles.
    $ownerSql = @"
SELECT account.account_id::text || '|' ||
       count(recovery_key.recovery_key_id)::text || '|' ||
       count(recovery_key.recovery_key_id)
           FILTER (WHERE recovery_key.revoked_at_utc IS NULL)::text
FROM identity.accounts AS account
JOIN identity.product_owner_bindings AS owner_binding
  ON owner_binding.account_id = account.account_id
LEFT JOIN identity.owner_offline_recovery_keys AS recovery_key
  ON recovery_key.account_id = account.account_id
WHERE account.is_bootstrap_account = TRUE
  AND account.login_name_normalized = '$normalized'
GROUP BY account.account_id;
"@
    $ownerProof = Invoke-SetupDatabaseQuery -Sql $ownerSql
    $ownerParts = @($ownerProof -split '\|')
    if ($ownerParts.Count -ne 3) {
        throw 'The disposable Login-independence fixture did not resolve exactly one immutable bound Owner.'
    }
    $accountId = [Guid]::Empty
    if (-not [Guid]::TryParse($ownerParts[0], [ref]$accountId) -or $accountId -eq [Guid]::Empty) {
        throw 'The disposable Login-independence fixture returned an invalid bound Owner account identifier.'
    }
    if ($ownerParts[1] -cne '1' -or $ownerParts[2] -notin @('0', '1')) {
        throw ('Expected exactly one Owner recovery-key row. TotalRows=' + $ownerParts[1] +
            '; ActiveRows=' + $ownerParts[2])
    }

    if ($ownerParts[2] -ceq '1') {
        $revokeSql = @"
WITH revoked AS (
    UPDATE identity.owner_offline_recovery_keys
       SET revoked_at_utc = clock_timestamp()
     WHERE account_id = '$($accountId.ToString())'::uuid
       AND revoked_at_utc IS NULL
     RETURNING recovery_key_id
)
SELECT count(*)::text FROM revoked;
"@
        $revokedCount = Invoke-SetupDatabaseQuery -Sql $revokeSql
        if ($revokedCount -cne '1') {
            throw ('Failed to revoke exactly one active Owner recovery key by immutable AccountId. RevokedRows=' + $revokedCount)
        }
    }

    # A fresh psql invocation independently verifies the committed database state.
    $verificationSql = @"
SELECT count(*)::text || '|' ||
       count(*) FILTER (WHERE revoked_at_utc IS NULL)::text || '|' ||
       count(*) FILTER (WHERE revoked_at_utc IS NOT NULL)::text
FROM identity.owner_offline_recovery_keys
WHERE account_id = '$($accountId.ToString())'::uuid;
"@
    $verifiedState = Invoke-SetupDatabaseQuery -Sql $verificationSql
    if ($verifiedState -cne '1|0|1') {
        throw ('Expected one revoked and zero active Owner recovery keys. SafeCounts=' + $verifiedState)
    }
}

function Assert-OwnerRecoveryKeyInactiveDuringNormalLogin([string] $Username) {
    $normalized = Get-NormalizedOwnerProofUsername $Username
    $sql = @"
SELECT
 count(*)::text || '|' ||
 count(*) FILTER (WHERE recovery_key.revoked_at_utc IS NULL)::text || '|' ||
 count(*) FILTER (WHERE recovery_key.revoked_at_utc IS NOT NULL)::text
FROM identity.owner_offline_recovery_keys AS recovery_key
JOIN identity.accounts AS account ON account.account_id = recovery_key.account_id
WHERE account.is_bootstrap_account = TRUE
  AND account.login_name_normalized = '$normalized';
"@
    $actual = Invoke-SetupDatabaseQuery -Sql $sql
    if ($actual -cne '1|0|1') {
        throw ('Normal Login unexpectedly depended on an active Owner recovery key. SafeCounts=' + $actual)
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
    Revoke-OwnerRecoveryKeyForNormalLoginProof -Username $proof.Username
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
            $candidateRoot = Get-WindowAutomationRoot $LoginProcess
            if ($null -ne $candidateRoot) {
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
                    Assert-OwnerRecoveryKeyInactiveDuringNormalLogin -Username $proof.Username
                    $dashboard = $candidate
                    break
                }
                if ($candidate.MainWindowTitle -ceq $loginTitle) {
                    $loginRoot = Get-WindowAutomationRoot $candidate
                    if ($null -eq $loginRoot) {
                        Start-Sleep -Milliseconds 100
                        continue
                    }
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
        $dashboardRoot = $null
        $ownerStatus = $null
        $dashboardRootDeadline = [DateTime]::UtcNow.AddSeconds(10)
        do {
            $dashboardRoot = Get-WindowAutomationRoot $dashboard
            if ($null -ne $dashboardRoot) {
                $ownerStatus = Find-ControlOptional $dashboardRoot 'Dashboard.Status'
                if ($null -ne $ownerStatus) { break }
            }
            Start-Sleep -Milliseconds 100
        } while ([DateTime]::UtcNow -lt $dashboardRootDeadline)
        if ($null -eq $dashboardRoot -or $null -eq $ownerStatus) {
            throw 'The authenticated Owner Dashboard HWND/UI Automation root did not stabilize within 10 seconds.'
        }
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
    $shell = New-Object -ComObject WScript.Shell
    if (-not $shell.AppActivate([int]$wizard.Id)) {
        throw 'Could not activate the resumed WPF Wizard before entering the Owner credential proof.'
    }
    Start-Sleep -Milliseconds 250
    $proofForWizard = Read-OwnerLoginProof
    $root = [System.Windows.Automation.AutomationElement]::FromHandle($wizard.MainWindowHandle)
    $button = Find-Control $root 'O46.Submit'
    $recoveryEnrollmentLabel = 'ثبت کلید بازیابی و ادامه راه‌اندازی'
    if ($button.Current.Name -cne $recoveryEnrollmentLabel) {
        throw ('Resumed OwnerBound Wizard did not request its Wizard-only recovery-key status check. Observed=' + [string]$button.Current.Name)
    }

    $wizardUsername = Find-Control $root 'O46.Username'
    $wizardPassword = Find-Control $root 'O46.Password'
    $wizardUsernameValue = [System.Windows.Automation.ValuePattern]$wizardUsername.GetCurrentPattern(
        [System.Windows.Automation.ValuePattern]::Pattern)
    $wizardUsernameValue.SetValue([string]$proofForWizard.Username)
    $wizardPassword.SetFocus()
    [System.Windows.Forms.SendKeys]::SendWait([string]$proofForWizard.Password)
    if ($wizardUsernameValue.Current.Value -cne [string]$proofForWizard.Username -or
        -not $button.Current.IsEnabled) {
        throw 'The resumed Wizard did not accept the original Owner authentication proof for its recovery-key status check.'
    }

    $button.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    $wizardKeyCheckDeadline = [DateTime]::UtcNow.AddSeconds(75)
    $keyDialogDuringResume = $null
    do {
        $keyDialogDuringResume = Find-TopLevelWindowOptional -ProcessId $wizard.Id -Title 'MD-Gsm · کلید بازیابی مالک'
        if ($null -ne $keyDialogDuringResume) {
            throw 'The resumed Wizard attempted to generate a second recovery key although the first-run E2E must already have enrolled one.'
        }

        $wizard.Refresh()
        if ($wizard.HasExited -or $wizard.MainWindowHandle -eq [IntPtr]::Zero) {
            throw 'The resumed Wizard exited during its recovery-key status check.'
        }
        $root = Get-WindowAutomationRoot $wizard
        if ($null -ne $root) {
            $button = Find-Control $root 'O46.Submit'
            if ($button.Current.Name -ceq $continueLabel) { break }
        }
        Start-Sleep -Milliseconds 250
    } while ([DateTime]::UtcNow -lt $wizardKeyCheckDeadline)

    $proofForWizard.Password = $null
    $proofForWizard = $null
    if ($button.Current.Name -cne $continueLabel -or -not $button.Current.IsEnabled) {
        throw 'The resumed Wizard did not verify the already-enrolled recovery key and return to the explicit Continue action.'
    }
    Write-Host 'PASS: the resumed OwnerBound Wizard verified the existing recovery-key enrollment and did not generate or display a second key.'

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
    Assert-NoOpeningFinanceInventoryDocuments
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
    Assert-NoOpeningFinanceInventoryDocuments
    Write-Host ('PASS: completed installation opened Login directly after Repair/Reinstall. SetupOperationId=' + [string]$completed.SetupOperationId)
    $dashboard = Invoke-OwnerLoginAndAssertDashboard $login
    Close-DashboardAndAssertLogout $dashboard
    Write-Host 'PASS: Wizard-created Owner credentials remained valid after Repair/Reinstall and opened Dashboard; logout revoked the session.'
}
 -or
        $accountingFingerprintSql -cne $expectedAccountingFingerprint) {
        throw 'The Platform Accounting receipt identity or canonical payload fingerprint is inconsistent.'
    }
    if ($organizationFingerprintSql -notmatch '^[0-9a-f]{64}$' -or
        $organizationAccountIdSql -cne $ownerAccountIdSql -or
        $organizationOwnerAccountIdSql -cne $ownerAccountIdSql -or
        $accountingOrganizationIdSql -cne $organizationIdSql) {
        throw 'The Platform Organization/Accounting receipts do not carry the same verified Owner and Organization identities.'
    }

    $admin = Unprotect-AdminSecret
    $old = [Environment]::GetEnvironmentVariable('PGPASSWORD', 'Process')
    try {
        [Environment]::SetEnvironmentVariable('PGPASSWORD', [string]$admin.SuperuserPassword, 'Process')
        $sql = @"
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
 (SELECT count(*) FROM accounting.initial_fiscal_period_receipts)::text || '|' ||
 (SELECT count(*)
    FROM organization.organization_units AS unit
    JOIN organization.organizations AS org ON org.organization_id = unit.organization_id
   WHERE org.installation_id = '$installationIdSql'
     AND unit.unit_name = '$shopNameSql')::text || '|' ||
 (SELECT count(*)
    FROM accounting.initial_fiscal_period_receipts AS receipt
    JOIN accounting.fiscal_periods AS period
      ON period.period_id = receipt.period_id
     AND period.organization_id = receipt.organization_id
   WHERE receipt.installation_id = '$installationIdSql'
     AND receipt.setup_operation_id = '$setupOperationIdSql'
     AND period.starts_on = DATE '$expectedPeriodStart'
     AND period.ends_on = DATE '$expectedPeriodEnd'
     AND period.status = 'Open'
     AND period.version = 1)::text || '|' ||
 (SELECT count(*)
    FROM accounting.initial_fiscal_period_receipts AS accounting_receipt
   WHERE accounting_receipt.installation_id = '$installationIdSql'
     AND accounting_receipt.setup_operation_id = '$setupOperationIdSql'
     AND accounting_receipt.organization_id = '$organizationIdSql')::text || '|' ||
 (SELECT count(*)
    FROM organization.first_run_receipts AS org_receipt
   WHERE org_receipt.receipt_id = '$organizationReceiptIdSql'
     AND org_receipt.installation_id = '$installationIdSql'
     AND org_receipt.setup_operation_id = '$setupOperationIdSql'
     AND org_receipt.step_code = 'OrganizationCreated'
     AND org_receipt.contract_version = 2
     AND org_receipt.organization_id = '$organizationIdSql'
     AND org_receipt.organization_unit_id = '$organizationUnitIdSql'
     AND org_receipt.branch_id = '$branchIdSql'
     AND org_receipt.warehouse_id = '$warehouseIdSql'
     AND org_receipt.owner_account_id = '$ownerAccountIdSql'
     AND org_receipt.account_branch_assignment_id = '$branchAssignmentIdSql'
     AND org_receipt.account_warehouse_assignment_id = '$warehouseAssignmentIdSql'
     AND encode(org_receipt.payload_fingerprint, 'hex') = '$organizationFingerprintSql')::text || '|' ||
 (SELECT count(*)
    FROM organization.organizations AS org
   WHERE org.organization_id = '$organizationIdSql'
     AND org.installation_id = '$installationIdSql'
     AND org.status_code = 'ACTIVE')::text || '|' ||
 (SELECT count(*)
    FROM organization.organization_units AS unit
   WHERE unit.organization_unit_id = '$organizationUnitIdSql'
     AND unit.organization_id = '$organizationIdSql'
     AND unit.unit_code = 'SHOP'
     AND unit.unit_name = '$shopNameSql'
     AND unit.status_code = 'ACTIVE')::text || '|' ||
 (SELECT count(*)
    FROM organization.branches AS branch
   WHERE branch.branch_id = '$branchIdSql'
     AND branch.organization_id = '$organizationIdSql'
     AND branch.branch_code = 'MAIN'
     AND branch.lifecycle_state = 'ACTIVE')::text || '|' ||
 (SELECT count(*)
    FROM organization.warehouses AS warehouse
   WHERE warehouse.warehouse_id = '$warehouseIdSql'
     AND warehouse.organization_id = '$organizationIdSql'
     AND warehouse.branch_id = '$branchIdSql'
     AND warehouse.warehouse_code = 'DEFAULT'
     AND warehouse.lifecycle_state = 'ACTIVE')::text || '|' ||
 (SELECT count(*)
    FROM organization.account_branch_assignments AS branch_assignment
   WHERE branch_assignment.assignment_id = '$branchAssignmentIdSql'
     AND branch_assignment.account_id = '$ownerAccountIdSql'
     AND branch_assignment.branch_id = '$branchIdSql'
     AND branch_assignment.lifecycle_state = 'ACTIVE'
     AND branch_assignment.assigned_by_account_id = '$ownerAccountIdSql'
     AND branch_assignment.assignment_reason = 'Initial first-run Organization bootstrap'
     AND branch_assignment.correlation_id = '$setupOperationIdSql'
     AND branch_assignment.revoked_at_utc IS NULL
     AND branch_assignment.revoked_by_account_id IS NULL
     AND branch_assignment.revocation_reason IS NULL)::text || '|' ||
 (SELECT count(*)
    FROM organization.account_warehouse_assignments AS warehouse_assignment
   WHERE warehouse_assignment.assignment_id = '$warehouseAssignmentIdSql'
     AND warehouse_assignment.account_id = '$ownerAccountIdSql'
     AND warehouse_assignment.warehouse_id = '$warehouseIdSql'
     AND warehouse_assignment.lifecycle_state = 'ACTIVE'
     AND warehouse_assignment.assigned_by_account_id = '$ownerAccountIdSql'
     AND warehouse_assignment.assignment_reason = 'Initial first-run Organization bootstrap'
     AND warehouse_assignment.correlation_id = '$setupOperationIdSql'
     AND warehouse_assignment.revoked_at_utc IS NULL
     AND warehouse_assignment.revoked_by_account_id IS NULL
     AND warehouse_assignment.revocation_reason IS NULL)::text || '|' ||
 (SELECT count(*)
    FROM organization.relationship_history AS history
   WHERE history.correlation_id = '$setupOperationIdSql'
     AND history.actor_account_id = '$ownerAccountIdSql'
     AND (
        (history.resource_kind = 1 AND history.resource_id = '$organizationIdSql'
            AND history.operation_code = 'organization.first.run.created')
        OR (history.resource_kind = 2 AND history.resource_id = '$organizationUnitIdSql'
            AND history.operation_code = 'organization.unit.first.run.created')
        OR (history.resource_kind = 5 AND history.resource_id = '$branchIdSql'
            AND history.operation_code = 'organization.branch.first.run.created')
        OR (history.resource_kind = 6 AND history.resource_id = '$warehouseIdSql'
            AND history.operation_code = 'organization.warehouse.first.run.created')
        OR (history.resource_kind = 8 AND history.resource_id = '$branchAssignmentIdSql'
            AND history.operation_code = 'organization.assignment.branch.first.run.created')
        OR (history.resource_kind = 9 AND history.resource_id = '$warehouseAssignmentIdSql'
            AND history.operation_code = 'organization.assignment.warehouse.first.run.created')
     ))::text || '|' ||
 (SELECT count(DISTINCT history.resource_id)
    FROM organization.relationship_history AS history
   WHERE history.correlation_id = '$setupOperationIdSql'
     AND history.actor_account_id = '$ownerAccountIdSql'
     AND (
        (history.resource_kind = 1 AND history.resource_id = '$organizationIdSql'
            AND history.operation_code = 'organization.first.run.created')
        OR (history.resource_kind = 2 AND history.resource_id = '$organizationUnitIdSql'
            AND history.operation_code = 'organization.unit.first.run.created')
        OR (history.resource_kind = 5 AND history.resource_id = '$branchIdSql'
            AND history.operation_code = 'organization.branch.first.run.created')
        OR (history.resource_kind = 6 AND history.resource_id = '$warehouseIdSql'
            AND history.operation_code = 'organization.warehouse.first.run.created')
        OR (history.resource_kind = 8 AND history.resource_id = '$branchAssignmentIdSql'
            AND history.operation_code = 'organization.assignment.branch.first.run.created')
        OR (history.resource_kind = 9 AND history.resource_id = '$warehouseAssignmentIdSql'
            AND history.operation_code = 'organization.assignment.warehouse.first.run.created')
     ))::text || '|' ||
 (SELECT count(*)
    FROM organization.audit_outbox_events AS event
    JOIN organization.relationship_history AS history
      ON history.event_id = event.source_event_id
   WHERE event.source_module_code = 'organization'
     AND event.correlation_id = '$setupOperationIdSql'
     AND event.audit_stream_id = '$organizationIdSql'
     AND history.correlation_id = event.correlation_id
     AND history.actor_account_id = '$ownerAccountIdSql'
     AND event.actor_type_code = 'account'
     AND event.actor_id = history.actor_account_id
     AND event.source_event_id = history.event_id
     AND event.event_type_code = CASE history.operation_code
         WHEN 'organization.first.run.created' THEN 'organization.first.run.root.created'
         WHEN 'organization.unit.first.run.created' THEN 'organization.first.run.shop.unit.created'
         WHEN 'organization.branch.first.run.created' THEN 'organization.first.run.main.branch.created'
         WHEN 'organization.warehouse.first.run.created' THEN 'organization.first.run.default.warehouse.created'
         WHEN 'organization.assignment.branch.first.run.created' THEN 'organization.first.run.product.owner.direct.branch.assignment.created'
         WHEN 'organization.assignment.warehouse.first.run.created' THEN 'organization.first.run.product.owner.direct.warehouse.assignment.created'
         ELSE ''
     END
     AND event.schema_version = 1
     AND event.canonicalization_version = 1
     AND event.hash_algorithm_code = 'SHA-256'
     AND event.contract_version = '1.0'
     AND octet_length(event.intent_digest) = 32
     AND event.outcome_code = 'succeeded'
     AND event.metadata_json = '{}'::jsonb
     AND event.causation_id IS NULL
     AND (
         (history.approval_mode = 3 AND event.subject_type_code = 'account'
             AND event.subject_id = history.subject_account_id)
         OR (history.approval_mode = 1 AND event.subject_type_code IS NULL
             AND event.subject_id IS NULL)
     ))::text || '|' ||
 (SELECT count(*)
    FROM organization.audit_outbox_delivery AS delivery
    JOIN organization.audit_outbox_events AS event USING (event_id)
   WHERE event.source_module_code = 'organization'
     AND event.correlation_id = '$setupOperationIdSql'
     AND event.audit_stream_id = '$organizationIdSql')::text;
"@
        $result = & $PsqlPath -X -w -h 127.0.0.1 -p ([string]$port) -U postgres -d mdgsm -v ON_ERROR_STOP=1 -t -A -q -c $sql 2>&1
        $code = $LASTEXITCODE
        $actual = (@($result | ForEach-Object { [string]$_ }) -join '').Trim()
        $expected = '1|1|1|1|1|1|1|1|6|6|1|1|1|1|1|1|1|1|1|1|1|1|6|6|6|6'
        if ($code -ne 0 -or $actual -cne $expected) {
            throw ('PostgreSQL first-run row/value proof failed. ExitCode=' + $code + '; Expected=' + $expected + '; Actual=' + $actual)
        }

        Write-Host 'PASS: Platform OrganizationCreated receipt ID/fingerprint and all resource references exactly match the immutable PostgreSQL receipt, resources and Owner assignments.'
        Write-Host ('PASS: exact WPF shop name was committed by Organization and Jalali fiscal year ' +
            $jalaliFiscalYear + ' was committed by Accounting as ' + $expectedPeriodStart + ' through ' +
            $expectedPeriodEnd + ' (inclusive).')
    } finally {
        [Environment]::SetEnvironmentVariable('PGPASSWORD', $old, 'Process')
        $admin = $null
    }
}
function Assert-NoOpeningFinanceInventoryDocuments {
    # Query the real PostgreSQL catalog, not a hard-coded list of table names.
    # All rows in Finance, Inventory and Stock module tables are forbidden during
    # first-run. Accounting may contain only the two setup-owned FiscalPeriod rows.
    # The final predicate also catches recognizable financial/stock document tables
    # if a later migration places them outside their owning module schema.
    $sql = @'
DO $$
DECLARE
    candidate record;
    candidate_rows bigint;
BEGIN
    FOR candidate IN
        SELECT namespace.nspname, relation.relname
          FROM pg_catalog.pg_class AS relation
          JOIN pg_catalog.pg_namespace AS namespace ON namespace.oid = relation.relnamespace
         WHERE relation.relkind IN ('r', 'p')
           AND (
                namespace.nspname IN ('finance', 'inventory', 'stock')
                OR (
                    namespace.nspname = 'accounting'
                    AND relation.relname NOT IN ('fiscal_periods', 'initial_fiscal_period_receipts')
                )
                OR (
                    namespace.nspname NOT IN (
                        'pg_catalog', 'information_schema', 'identity', 'identity_bootstrap',
                        'organization', 'audit_security', 'auditsecurity', 'persons',
                        'finance', 'accounting', 'inventory', 'stock')
                    AND lower(relation.relname) ~
                        '(journal|voucher|transaction|posting|ledger|opening.?balance|balance|stock|inventory|valuation|movement|position|quantity|count|invoice|payment|receipt|cash|bank)'
                )
           )
    LOOP
        EXECUTE pg_catalog.format(
            'SELECT count(*) FROM %I.%I',
            candidate.nspname,
            candidate.relname)
        INTO candidate_rows;

        IF candidate_rows <> 0 THEN
            RAISE EXCEPTION
                'First-run created forbidden Finance/Inventory rows: %.% contains % row(s).',
                candidate.nspname, candidate.relname, candidate_rows
                USING ERRCODE = 'P0001';
        END IF;
    END LOOP;
END
$$;
SELECT 'no-opening-finance-inventory-rows';
'@
    $actual = Invoke-SetupDatabaseQuery -Sql $sql
    if ($actual -cne 'no-opening-finance-inventory-rows') {
        throw ('The first-run Finance/Inventory negative PostgreSQL assertion returned an unexpected result: ' + $actual)
    }
    Write-Host 'PASS: PostgreSQL catalog scan found no Finance/Inventory/Stock rows, no additional Accounting tables with rows, and no recognized financial or inventory document rows outside those schemas.'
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
function Get-NormalizedOwnerProofUsername([string] $Username) {
    $normalized = $Username.Normalize([System.Text.NormalizationForm]::FormC).ToUpperInvariant()
    if ($normalized -notmatch '^CIOWNER[0-9A-F]{12}$') {
        throw 'Owner recovery-key proof username is outside the generated CI-only identifier shape.'
    }
    return $normalized
}

function Revoke-OwnerRecoveryKeyForNormalLoginProof([string] $Username) {
    $normalized = Get-NormalizedOwnerProofUsername $Username
    # This proof runs for multiple Login/restart cycles. Revoke exactly once,
    # then verify the already-revoked state on later cycles.
    $ownerSql = @"
SELECT account.account_id::text || '|' ||
       count(recovery_key.recovery_key_id)::text || '|' ||
       count(recovery_key.recovery_key_id)
           FILTER (WHERE recovery_key.revoked_at_utc IS NULL)::text
FROM identity.accounts AS account
JOIN identity.product_owner_bindings AS owner_binding
  ON owner_binding.account_id = account.account_id
LEFT JOIN identity.owner_offline_recovery_keys AS recovery_key
  ON recovery_key.account_id = account.account_id
WHERE account.is_bootstrap_account = TRUE
  AND account.login_name_normalized = '$normalized'
GROUP BY account.account_id;
"@
    $ownerProof = Invoke-SetupDatabaseQuery -Sql $ownerSql
    $ownerParts = @($ownerProof -split '\|')
    if ($ownerParts.Count -ne 3) {
        throw 'The disposable Login-independence fixture did not resolve exactly one immutable bound Owner.'
    }
    $accountId = [Guid]::Empty
    if (-not [Guid]::TryParse($ownerParts[0], [ref]$accountId) -or $accountId -eq [Guid]::Empty) {
        throw 'The disposable Login-independence fixture returned an invalid bound Owner account identifier.'
    }
    if ($ownerParts[1] -cne '1' -or $ownerParts[2] -notin @('0', '1')) {
        throw ('Expected exactly one Owner recovery-key row. TotalRows=' + $ownerParts[1] +
            '; ActiveRows=' + $ownerParts[2])
    }

    if ($ownerParts[2] -ceq '1') {
        $revokeSql = @"
WITH revoked AS (
    UPDATE identity.owner_offline_recovery_keys
       SET revoked_at_utc = clock_timestamp()
     WHERE account_id = '$($accountId.ToString())'::uuid
       AND revoked_at_utc IS NULL
     RETURNING recovery_key_id
)
SELECT count(*)::text FROM revoked;
"@
        $revokedCount = Invoke-SetupDatabaseQuery -Sql $revokeSql
        if ($revokedCount -cne '1') {
            throw ('Failed to revoke exactly one active Owner recovery key by immutable AccountId. RevokedRows=' + $revokedCount)
        }
    }

    # A fresh psql invocation independently verifies the committed database state.
    $verificationSql = @"
SELECT count(*)::text || '|' ||
       count(*) FILTER (WHERE revoked_at_utc IS NULL)::text || '|' ||
       count(*) FILTER (WHERE revoked_at_utc IS NOT NULL)::text
FROM identity.owner_offline_recovery_keys
WHERE account_id = '$($accountId.ToString())'::uuid;
"@
    $verifiedState = Invoke-SetupDatabaseQuery -Sql $verificationSql
    if ($verifiedState -cne '1|0|1') {
        throw ('Expected one revoked and zero active Owner recovery keys. SafeCounts=' + $verifiedState)
    }
}

function Assert-OwnerRecoveryKeyInactiveDuringNormalLogin([string] $Username) {
    $normalized = Get-NormalizedOwnerProofUsername $Username
    $sql = @"
SELECT
 count(*)::text || '|' ||
 count(*) FILTER (WHERE recovery_key.revoked_at_utc IS NULL)::text || '|' ||
 count(*) FILTER (WHERE recovery_key.revoked_at_utc IS NOT NULL)::text
FROM identity.owner_offline_recovery_keys AS recovery_key
JOIN identity.accounts AS account ON account.account_id = recovery_key.account_id
WHERE account.is_bootstrap_account = TRUE
  AND account.login_name_normalized = '$normalized';
"@
    $actual = Invoke-SetupDatabaseQuery -Sql $sql
    if ($actual -cne '1|0|1') {
        throw ('Normal Login unexpectedly depended on an active Owner recovery key. SafeCounts=' + $actual)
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
    Revoke-OwnerRecoveryKeyForNormalLoginProof -Username $proof.Username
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
            $candidateRoot = Get-WindowAutomationRoot $LoginProcess
            if ($null -ne $candidateRoot) {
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
                    Assert-OwnerRecoveryKeyInactiveDuringNormalLogin -Username $proof.Username
                    $dashboard = $candidate
                    break
                }
                if ($candidate.MainWindowTitle -ceq $loginTitle) {
                    $loginRoot = Get-WindowAutomationRoot $candidate
                    if ($null -eq $loginRoot) {
                        Start-Sleep -Milliseconds 100
                        continue
                    }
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
        $dashboardRoot = $null
        $ownerStatus = $null
        $dashboardRootDeadline = [DateTime]::UtcNow.AddSeconds(10)
        do {
            $dashboardRoot = Get-WindowAutomationRoot $dashboard
            if ($null -ne $dashboardRoot) {
                $ownerStatus = Find-ControlOptional $dashboardRoot 'Dashboard.Status'
                if ($null -ne $ownerStatus) { break }
            }
            Start-Sleep -Milliseconds 100
        } while ([DateTime]::UtcNow -lt $dashboardRootDeadline)
        if ($null -eq $dashboardRoot -or $null -eq $ownerStatus) {
            throw 'The authenticated Owner Dashboard HWND/UI Automation root did not stabilize within 10 seconds.'
        }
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
    $shell = New-Object -ComObject WScript.Shell
    if (-not $shell.AppActivate([int]$wizard.Id)) {
        throw 'Could not activate the resumed WPF Wizard before entering the Owner credential proof.'
    }
    Start-Sleep -Milliseconds 250
    $proofForWizard = Read-OwnerLoginProof
    $root = [System.Windows.Automation.AutomationElement]::FromHandle($wizard.MainWindowHandle)
    $button = Find-Control $root 'O46.Submit'
    $recoveryEnrollmentLabel = 'ثبت کلید بازیابی و ادامه راه‌اندازی'
    if ($button.Current.Name -cne $recoveryEnrollmentLabel) {
        throw ('Resumed OwnerBound Wizard did not request its Wizard-only recovery-key status check. Observed=' + [string]$button.Current.Name)
    }

    $wizardUsername = Find-Control $root 'O46.Username'
    $wizardPassword = Find-Control $root 'O46.Password'
    $wizardUsernameValue = [System.Windows.Automation.ValuePattern]$wizardUsername.GetCurrentPattern(
        [System.Windows.Automation.ValuePattern]::Pattern)
    $wizardUsernameValue.SetValue([string]$proofForWizard.Username)
    $wizardPassword.SetFocus()
    [System.Windows.Forms.SendKeys]::SendWait([string]$proofForWizard.Password)
    if ($wizardUsernameValue.Current.Value -cne [string]$proofForWizard.Username -or
        -not $button.Current.IsEnabled) {
        throw 'The resumed Wizard did not accept the original Owner authentication proof for its recovery-key status check.'
    }

    $button.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    $wizardKeyCheckDeadline = [DateTime]::UtcNow.AddSeconds(75)
    $keyDialogDuringResume = $null
    do {
        $keyDialogDuringResume = Find-TopLevelWindowOptional -ProcessId $wizard.Id -Title 'MD-Gsm · کلید بازیابی مالک'
        if ($null -ne $keyDialogDuringResume) {
            throw 'The resumed Wizard attempted to generate a second recovery key although the first-run E2E must already have enrolled one.'
        }

        $wizard.Refresh()
        if ($wizard.HasExited -or $wizard.MainWindowHandle -eq [IntPtr]::Zero) {
            throw 'The resumed Wizard exited during its recovery-key status check.'
        }
        $root = Get-WindowAutomationRoot $wizard
        if ($null -ne $root) {
            $button = Find-Control $root 'O46.Submit'
            if ($button.Current.Name -ceq $continueLabel) { break }
        }
        Start-Sleep -Milliseconds 250
    } while ([DateTime]::UtcNow -lt $wizardKeyCheckDeadline)

    $proofForWizard.Password = $null
    $proofForWizard = $null
    if ($button.Current.Name -cne $continueLabel -or -not $button.Current.IsEnabled) {
        throw 'The resumed Wizard did not verify the already-enrolled recovery key and return to the explicit Continue action.'
    }
    Write-Host 'PASS: the resumed OwnerBound Wizard verified the existing recovery-key enrollment and did not generate or display a second key.'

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
    Assert-NoOpeningFinanceInventoryDocuments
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
    Assert-NoOpeningFinanceInventoryDocuments
    Write-Host ('PASS: completed installation opened Login directly after Repair/Reinstall. SetupOperationId=' + [string]$completed.SetupOperationId)
    $dashboard = Invoke-OwnerLoginAndAssertDashboard $login
    Close-DashboardAndAssertLogout $dashboard
    Write-Host 'PASS: Wizard-created Owner credentials remained valid after Repair/Reinstall and opened Dashboard; logout revoked the session.'
}
