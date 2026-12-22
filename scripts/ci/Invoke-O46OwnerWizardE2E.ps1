[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][int] $WizardProcessId,
    [Parameter(Mandatory = $true)][string] $WizardExpectedUser,
    [Parameter(Mandatory = $true)][int] $WizardExpectedSessionId,
    [Parameter(Mandatory = $true)][string] $SetupStatePath,
    [Parameter(Mandatory = $true)][string] $DatabaseStatePath,
    [Parameter(Mandatory = $true)][string] $DatabaseAdminSecretPath,
    [Parameter(Mandatory = $true)][string] $PsqlPath,
    [Parameter(Mandatory = $true)][string] $ApiServiceName,
    [Parameter(Mandatory = $true)][string] $OwnerCredentialProofPath
)

$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -cne 'true' -or [string]::IsNullOrWhiteSpace($env:RUNNER_TEMP)) {
    throw 'The real WPF Owner end-to-end fixture is restricted to a disposable GitHub Actions Windows runner.'
}
Add-Type -AssemblyName System.Security

$repositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\\..')).Path
$fixtureScripts = @(
    (Join-Path $repositoryRoot 'scripts\maintenance\o46-provision.sql'),
    (Join-Path $repositoryRoot 'scripts\maintenance\o46-install-routines.sql'),
    (Join-Path $repositoryRoot 'scripts\maintenance\o46-activate-executor.sql')
)
foreach ($path in $fixtureScripts) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw 'A required O-46 CI database fixture source is missing.'
    }
}
foreach ($path in @($SetupStatePath, $DatabaseStatePath, $DatabaseAdminSecretPath, $PsqlPath)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw 'A required installer-owned database or Setup evidence file is missing.'
    }
}

$wizard = Get-Process -Id $WizardProcessId -ErrorAction Stop
$wizard.Refresh()
if ([string]::IsNullOrWhiteSpace($WizardExpectedUser) -or
    $WizardExpectedSessionId -lt 1 -or
    $wizard.SessionId -ne $WizardExpectedSessionId -or
    $wizard.MainWindowHandle -eq [IntPtr]::Zero -or
    $wizard.MainWindowTitle -cne 'راه‌اندازی اولیه سرور — MD-Gsm') {
    throw 'The retained WPF Owner Wizard is not in the exact previously verified Setup session.'
}
$wizardCim = Get-CimInstance Win32_Process -Filter ("ProcessId={0}" -f $WizardProcessId) -ErrorAction Stop
$wizardOwner = Invoke-CimMethod -InputObject $wizardCim -MethodName GetOwner
if ($wizardOwner.ReturnValue -ne 0) {
    throw 'The retained WPF Owner Wizard process owner could not be revalidated.'
}
$actualWizardUser = [string]$wizardOwner.Domain + '\' + [string]$wizardOwner.User
if (-not [string]::Equals($actualWizardUser, $WizardExpectedUser, [StringComparison]::OrdinalIgnoreCase)) {
    throw 'The retained WPF Owner Wizard identity differs from the original Setup identity.'
}

function Read-O46SetupStateJson {
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [ValidateRange(1, 30000)][int] $LockTimeoutMilliseconds = 5000,
        [switch] $ReturnNullWhenBusy
    )

    # O46FileOwnerBootstrapSetupReceiptWriter deliberately takes an exclusive
    # FileShare.None lease while it updates the SYSTEM-owned lifecycle file.
    # This CI observer must wait for that lease; it must not weaken the
    # production writer lock or fail the live Wizard test on a transient read.
    $deadline = [DateTime]::UtcNow.AddMilliseconds($LockTimeoutMilliseconds)
    $readShare = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
    do {
        $stream = $null
        $reader = $null
        try {
            $stream = [System.IO.File]::Open(
                $Path,
                [System.IO.FileMode]::Open,
                [System.IO.FileAccess]::Read,
                $readShare)
            $reader = [System.IO.StreamReader]::new(
                $stream,
                [System.Text.Encoding]::UTF8,
                $true)
            $jsonText = $reader.ReadToEnd()
            $reader.Dispose()
            $reader = $null
            $stream = $null

            if ([string]::IsNullOrWhiteSpace($jsonText)) {
                throw 'The installer-owned Central Setup state file is empty.'
            }
            return (ConvertFrom-Json -InputObject $jsonText -ErrorAction Stop)
        }
        catch [System.IO.IOException] {
            if ([DateTime]::UtcNow -ge $deadline) {
                if ($ReturnNullWhenBusy) {
                    return $null
                }
                throw 'The installer-owned Central Setup state remained exclusively locked beyond the bounded read window.'
            }
            Start-Sleep -Milliseconds 100
        }
        finally {
            if ($null -ne $reader) {
                $reader.Dispose()
            }
            elseif ($null -ne $stream) {
                $stream.Dispose()
            }
        }
    } while ([DateTime]::UtcNow -lt $deadline)

    if ($ReturnNullWhenBusy) {
        return $null
    }
    throw 'The installer-owned Central Setup state could not be read within the bounded read window.'
}

$databaseState = Get-Content -LiteralPath $DatabaseStatePath -Raw | ConvertFrom-Json
$setupState = Read-O46SetupStateJson -Path $SetupStatePath -LockTimeoutMilliseconds 5000
if ($databaseState.Status -ne 'ready' -or
    $databaseState.DatabaseName -ne 'mdgsm' -or
    [int]$databaseState.PostgreSqlMajor -ne 18 -or
    [string]$databaseState.PostgreSqlFullVersion -ne '18.7' -or
    [string]::IsNullOrWhiteSpace([string]$databaseState.InstallationId) -or
    [string]$databaseState.InstallationId -cne [string]$setupState.InstallationId -or
    [string]::IsNullOrWhiteSpace([string]$setupState.SetupOperationId)) {
    throw 'The disposable installer PostgreSQL identity does not match the retained Central Setup state.'
}
$installationId = [Guid]::ParseExact([string]$databaseState.InstallationId, 'D')
$setupOperationId = [Guid]::ParseExact([string]$setupState.SetupOperationId, 'D')
if ($installationId -eq [Guid]::Empty -or $setupOperationId -eq [Guid]::Empty) {
    throw 'The persisted O-46 installation/operation identifiers are invalid.'
}
if ($null -ne $setupState.Receipts -and $null -ne $setupState.Receipts.OwnerBound) {
    throw 'The disposable E2E fixture unexpectedly contains an OwnerBound receipt before the first claim.'
}

$pgPort = [int]$databaseState.Port
if ($pgPort -lt 5432 -or $pgPort -gt 5500) {
    throw 'The managed PostgreSQL port is outside the product-owned local port range.'
}

Add-Type -AssemblyName System.Security
$encryptedAdmin = [System.IO.File]::ReadAllBytes($DatabaseAdminSecretPath)
$adminPlain = $null
$adminPassword = $null
$adminBundle = $null
$previousPgPassword = [Environment]::GetEnvironmentVariable('PGPASSWORD', 'Process')
$serviceWasRunning = $false

function Invoke-O46FixturePsqlFile {
    param([string] $Database, [string] $Path)
    $output = & $PsqlPath -X -w -h 127.0.0.1 -p ([string]$pgPort) -U postgres -d $Database -v ON_ERROR_STOP=1 -f $Path 2>&1
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
        $lineCount = @($output | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) }).Count
        throw ('O-46 disposable SQL fixture failed. File=' + [System.IO.Path]::GetFileName($Path) +
            '; ExitCode=' + [string]$exitCode + '; DiagnosticLineCount=' + [string]$lineCount +
            '. Raw database output is intentionally suppressed.')
    }
}

function Invoke-O46FixturePsqlQuery {
    param([string] $Database, [string] $Sql)
    $output = & $PsqlPath -X -w -h 127.0.0.1 -p ([string]$pgPort) -U postgres -d $Database -v ON_ERROR_STOP=1 -t -A -q -c $Sql 2>&1
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
        $lineCount = @($output | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) }).Count
        throw ('O-46 disposable PostgreSQL verification query failed. ExitCode=' +
            [string]$exitCode + '; DiagnosticLineCount=' + [string]$lineCount + '.')
    }
    return ((@($output | ForEach-Object { [string]$_ }) -join '').Trim())
}

function Invoke-O46StatusPipeProbe {
    param([int] $ConnectTimeoutMilliseconds = 2500)
    $rights = [System.IO.Pipes.PipeAccessRights]::ReadData -bor
        [System.IO.Pipes.PipeAccessRights]::WriteData -bor
        [System.IO.Pipes.PipeAccessRights]::ReadAttributes -bor
        [System.IO.Pipes.PipeAccessRights]::Synchronize
    $pipe = [System.IO.Pipes.NamedPipeClientStream]::new(
        '.',
        'MDGsm.O46.OwnerBootstrap.v1',
        $rights,
        [System.IO.Pipes.PipeOptions]::Asynchronous,
        [System.Security.Principal.TokenImpersonationLevel]::Impersonation,
        [System.IO.HandleInheritability]::None)
    $request = $null
    $header = $null
    $responseHeader = $null
    try {
        $pipe.Connect($ConnectTimeoutMilliseconds)
        $request = [System.Text.Encoding]::UTF8.GetBytes('{"protocolVersion":1,"operation":"status"}')
        $header = [byte[]]::new(4)
        $header = [BitConverter]::GetBytes([uint32]$request.Length)
        $pipe.Write($header, 0, $header.Length)
        $pipe.Write($request, 0, $request.Length)
        $pipe.Flush()
        $responseHeader = [byte[]]::new(4)
        $pipe.ReadExactly($responseHeader, 0, $responseHeader.Length)
        $responseLength = [BitConverter]::ToUInt32($responseHeader, 0)
        if ($responseLength -eq 0 -or $responseLength -gt 65536) {
            throw 'The O-46 status Pipe response length is invalid.'
        }
        $response = [byte[]]::new([int]$responseLength)
        try {
            $pipe.ReadExactly($response, 0, $response.Length)
            $reply = [System.Text.Encoding]::UTF8.GetString($response) | ConvertFrom-Json -ErrorAction Stop
            if ([int]$reply.protocolVersion -ne 1 -or [string]$reply.status -cne 'no-recovery-required') {
                throw 'The restarted O-46 Pipe did not return the expected empty-Journal status.'
            }
        }
        finally {
            [System.Array]::Clear($response, 0, $response.Length)
        }
    }
    finally {
        $pipe.Dispose()
        if ($null -ne $request) { [System.Array]::Clear($request, 0, $request.Length) }
        if ($null -ne $header) { [System.Array]::Clear($header, 0, $header.Length) }
        if ($null -ne $responseHeader) { [System.Array]::Clear($responseHeader, 0, $responseHeader.Length) }
    }
}

function Get-O46AutomationElement {
    param($Root, [string] $AutomationId)
    $condition = [System.Windows.Automation.PropertyCondition]::new(
        [System.Windows.Automation.AutomationElement]::AutomationIdProperty,
        $AutomationId)
    $element = $Root.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $condition)
    if ($null -eq $element) {
        throw ('The real WPF Wizard is missing the required automation control: ' + $AutomationId)
    }
    return $element
}

function Find-O46TopLevelWindowOptional {
    param([int] $ProcessId, [string] $Title)
    $processCondition = [System.Windows.Automation.PropertyCondition]::new(
        [System.Windows.Automation.AutomationElement]::ProcessIdProperty, $ProcessId)
    $windows = [System.Windows.Automation.AutomationElement]::RootElement.FindAll(
        [System.Windows.Automation.TreeScope]::Descendants, $processCondition)
    foreach ($window in $windows) {
        try {
            if ($window.Current.ControlType -eq [System.Windows.Automation.ControlType]::Window -and
                $window.Current.Name -ceq $Title) {
                return $window
            }
        }
        catch [System.Windows.Automation.ElementNotAvailableException] { }
    }
    return $null
}

try {
    $adminPlain = [System.Security.Cryptography.ProtectedData]::Unprotect(
        $encryptedAdmin, $null, [System.Security.Cryptography.DataProtectionScope]::LocalMachine)
    $adminBundle = [System.Text.Encoding]::UTF8.GetString($adminPlain) | ConvertFrom-Json -ErrorAction Stop
    $adminPassword = [string]$adminBundle.SuperuserPassword
    if ([string]::IsNullOrWhiteSpace($adminPassword)) {
        throw 'The installer-owned PostgreSQL Maintenance credential could not be verified.'
    }
    $env:PGPASSWORD = $adminPassword

    # Central Setup now runs all application-owned migrations before starting
    # the API. The O-46 Owner E2E must therefore require the migrated IdentityAccess
    # contract and an unused first-run state; it must never demand or recreate an
    # empty application schema after successful installation.
    $initialSchemaState = Invoke-O46FixturePsqlQuery -Database 'mdgsm' -Sql @'
SELECT CASE
    WHEN pg_catalog.to_regclass('identity.accounts') IS NOT NULL
     AND pg_catalog.to_regclass('identity.bootstrap_challenges') IS NOT NULL
     AND pg_catalog.to_regclass('identity.product_owner_bindings') IS NOT NULL
     AND pg_catalog.to_regclass('identity.bootstrap_operations') IS NOT NULL
     AND pg_catalog.to_regclass('identity.security_audit_events') IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM identity.accounts WHERE is_bootstrap_account)
     AND NOT EXISTS (SELECT 1 FROM identity.bootstrap_challenges)
     AND NOT EXISTS (SELECT 1 FROM identity.product_owner_bindings)
     AND NOT EXISTS (SELECT 1 FROM identity.bootstrap_operations)
    THEN 'MIGRATED_EMPTY'
    ELSE 'MIGRATION_OR_FIRST_RUN_STATE_INVALID'
END;
'@
    if ($initialSchemaState -cne 'MIGRATED_EMPTY') {
        throw 'The E2E fixture requires the application-owned IdentityAccess migrations and a pristine first-Owner state; it will not drop, recreate, or alter an existing application schema.'
    }

    # The preceding test exercised the explicit, idempotent CI-only DBA
    # initializer. Return its role/schema setup to the exact dormant state
    # required by the reviewed Provision -> Install -> Activate sequence.
    # Application migrations are already installed by Central Setup and are
    # intentionally not replayed here. Provision deliberately rejects a
    # pre-granted Executor schema USAGE; the official Install step re-grants
    # that capability after the two routines exist.
    Invoke-O46FixturePsqlQuery -Database 'postgres' -Sql 'REVOKE mdgsm_bootstrap_executor FROM mdgsm_api_runtime;' | Out-Null
    Invoke-O46FixturePsqlQuery -Database 'mdgsm' -Sql 'REVOKE USAGE ON SCHEMA identity_bootstrap FROM mdgsm_bootstrap_executor;' | Out-Null

    $dormantPreProvisionState = Invoke-O46FixturePsqlQuery -Database 'mdgsm' -Sql @'
SELECT CASE
    WHEN (SELECT count(*) FROM pg_catalog.pg_auth_members m
          JOIN pg_catalog.pg_roles member ON member.oid=m.member
          WHERE member.rolname='mdgsm_api_runtime') = 1
     AND NOT pg_catalog.has_schema_privilege('mdgsm_bootstrap_executor','identity_bootstrap','USAGE')
     AND NOT pg_catalog.has_schema_privilege('mdgsm_api_runtime','identity_bootstrap','USAGE')
     AND NOT pg_catalog.has_schema_privilege('mdgsm_runtime','identity_bootstrap','USAGE')
    THEN 'DORMANT'
    ELSE 'NOT_DORMANT'
END;
'@
    if ($dormantPreProvisionState -cne 'DORMANT') {
        throw 'The CI-only DBA fixture did not return to the exact dormant O-46 Provision boundary.'
    }

    # Migrations 0003/0010 are supplied by the real application migrator
    # during Setup. Only the separately reviewed O-46 runtime routines are
    # installed by this isolated CI phase.
    Invoke-O46FixturePsqlFile -Database 'mdgsm' -Path (Join-Path $repositoryRoot 'scripts\maintenance\o46-provision.sql')
    Invoke-O46FixturePsqlFile -Database 'mdgsm' -Path (Join-Path $repositoryRoot 'scripts\maintenance\o46-install-routines.sql')

    $apiService = Get-Service -Name $ApiServiceName -ErrorAction Stop
    $serviceWasRunning = $apiService.Status -eq 'Running'
    if (-not $serviceWasRunning) {
        throw 'The central API service was not running before the isolated O-46 activation phase.'
    }
    Stop-Service -Name $ApiServiceName -Force -ErrorAction Stop
    $stopDeadline = [DateTime]::UtcNow.AddSeconds(30)
    do {
        $apiService = Get-Service -Name $ApiServiceName -ErrorAction Stop
        if ($apiService.Status -eq 'Stopped') { break }
        Start-Sleep -Milliseconds 250
    } while ([DateTime]::UtcNow -lt $stopDeadline)
    if ($apiService.Status -ne 'Stopped') {
        throw 'The API service did not stop and release its PostgreSQL connection pool before Executor activation.'
    }

    Invoke-O46FixturePsqlFile -Database 'mdgsm' -Path (Join-Path $repositoryRoot 'scripts\maintenance\o46-activate-executor.sql')
    Start-Service -Name $ApiServiceName -ErrorAction Stop
    $startDeadline = [DateTime]::UtcNow.AddSeconds(40)
    do {
        $apiService = Get-Service -Name $ApiServiceName -ErrorAction Stop
        if ($apiService.Status -eq 'Running') { break }
        Start-Sleep -Milliseconds 250
    } while ([DateTime]::UtcNow -lt $startDeadline)
    if ($apiService.Status -ne 'Running') {
        throw 'The API service did not restart after the disposable O-46 Executor activation.'
    }

    $pipeReady = $false
    $pipeDeadline = [DateTime]::UtcNow.AddSeconds(45)
    while ([DateTime]::UtcNow -lt $pipeDeadline) {
        try {
            Invoke-O46StatusPipeProbe -ConnectTimeoutMilliseconds 2000
            $pipeReady = $true
            break
        }
        catch {
            Start-Sleep -Milliseconds 500
        }
    }
    if (-not $pipeReady) {
        throw 'The O-46 Named Pipe did not return a valid status after the service restart and database fixture activation.'
    }

    Add-Type -AssemblyName UIAutomationClient
    Add-Type -AssemblyName UIAutomationTypes
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class MDGsmO46WizardNativeWindow {
    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool SetForegroundWindow(IntPtr hWnd);
}
'@ -ErrorAction Stop

    $wizard.Refresh()
    if ($wizard.HasExited -or $wizard.MainWindowHandle -eq [IntPtr]::Zero) {
        throw 'The actual WPF Owner Wizard exited before the form-entry phase.'
    }
    [void][MDGsmO46WizardNativeWindow]::SetForegroundWindow($wizard.MainWindowHandle)
    Start-Sleep -Milliseconds 300
    $automationRoot = [System.Windows.Automation.AutomationElement]::FromHandle($wizard.MainWindowHandle)
    $usernameControl = Get-O46AutomationElement -Root $automationRoot -AutomationId 'O46.Username'
    $passwordControl = Get-O46AutomationElement -Root $automationRoot -AutomationId 'O46.Password'
    $displayNameControl = Get-O46AutomationElement -Root $automationRoot -AutomationId 'O46.DisplayName'
    $phoneControl = Get-O46AutomationElement -Root $automationRoot -AutomationId 'O46.Phone'
    $shopNameControl = Get-O46AutomationElement -Root $automationRoot -AutomationId 'Setup.ShopName'
    $fiscalYearControl = Get-O46AutomationElement -Root $automationRoot -AutomationId 'Setup.JalaliFiscalYear'
    $submitControl = Get-O46AutomationElement -Root $automationRoot -AutomationId 'O46.Submit'

    $suffix = [Guid]::NewGuid().ToString('N').Substring(0, 12)
    $testUsername = 'ciowner' + $suffix
    $expectedNormalizedUsername = $testUsername.Normalize([System.Text.NormalizationForm]::FormC).ToUpperInvariant()
    $testPassword = 'CIOwner' + $suffix
    $expectedDisplayName = 'مدیر'
    $expectedDisplayNameUtf8Hex = [Convert]::ToHexString([System.Text.Encoding]::UTF8.GetBytes($expectedDisplayName)).ToLowerInvariant()
    $ownerPhoneInput = '09120000000'
    $expectedOwnerPhone = '+989120000000'
    $testShopName = 'MD-Gsm CI Store ' + $suffix
    $persianCalendar = New-Object System.Globalization.PersianCalendar
    $testFiscalYear = $persianCalendar.GetYear([DateTime]::Now).ToString([System.Globalization.CultureInfo]::InvariantCulture)
    $expectedDefaultFiscalYear = -join ($testFiscalYear.ToCharArray() | ForEach-Object {
        $digit = [int]$_
        if ($digit -ge 48 -and $digit -le 57) { [char](1776 + $digit - 48) } else { $_ }
    })

    $usernameValue = [System.Windows.Automation.ValuePattern]$usernameControl.GetCurrentPattern(
        [System.Windows.Automation.ValuePattern]::Pattern)
    $shopNameValue = [System.Windows.Automation.ValuePattern]$shopNameControl.GetCurrentPattern(
        [System.Windows.Automation.ValuePattern]::Pattern)
    $fiscalYearValue = [System.Windows.Automation.ValuePattern]$fiscalYearControl.GetCurrentPattern(
        [System.Windows.Automation.ValuePattern]::Pattern)
    $displayNameValue = [System.Windows.Automation.ValuePattern]$displayNameControl.GetCurrentPattern(
        [System.Windows.Automation.ValuePattern]::Pattern)
    $phoneValue = [System.Windows.Automation.ValuePattern]$phoneControl.GetCurrentPattern(
        [System.Windows.Automation.ValuePattern]::Pattern)

    # The Jalali year is a one-time default captured when the form is created.
    # Prove the initial value before editing any other input; do not overwrite it.
    if ($fiscalYearValue.Current.Value -cne $expectedDefaultFiscalYear) {
        throw 'The initial Wizard fiscal-year default does not match the current PersianCalendar year.'
    }
    $usernameValue.SetValue($testUsername)
    $shopNameValue.SetValue($testShopName)
    $phoneValue.SetValue($ownerPhoneInput)
    $passwordControl.SetFocus()
    [System.Windows.Forms.SendKeys]::SendWait($testPassword)
    Start-Sleep -Milliseconds 500

    if ($usernameValue.Current.Value -cne $testUsername -or
        $shopNameValue.Current.Value -cne $testShopName -or
        $fiscalYearValue.Current.Value -cne $expectedDefaultFiscalYear -or
        $displayNameValue.Current.Value -cne $expectedDisplayName -or
        $phoneValue.Current.Value -cne $ownerPhoneInput) {
        throw 'The real six-field WPF Owner form did not retain the entered values and both required prefilled Owner profile defaults.'
    }
    if ($fiscalYearValue.Current.Value -cne $expectedDefaultFiscalYear) {
        throw 'The untouched default Jalali fiscal year changed while the six-field form remained open.'
    }
    if ($displayNameValue.Current.IsReadOnly -or $phoneValue.Current.IsReadOnly) {
        throw 'The prefilled Owner display name and owner mobile number must both remain editable before OwnerBound.'
    }
    if (-not $submitControl.Current.IsEnabled) {
        throw 'The real WPF Owner submit control remained disabled after the local Pipe status became ready.'
    }

    $submitPattern = [System.Windows.Automation.InvokePattern]$submitControl.GetCurrentPattern(
        [System.Windows.Automation.InvokePattern]::Pattern)
    $submitPattern.Invoke()

    $receiptDeadline = [DateTime]::UtcNow.AddSeconds(90)
    $ownerReceipt = $null
    while ([DateTime]::UtcNow -lt $receiptDeadline) {
        $wizard.Refresh()
        if ($wizard.HasExited) {
            throw 'The actual WPF Owner Wizard exited during the first Owner registration.'
        }
        $currentSetupState = Read-O46SetupStateJson -Path $SetupStatePath -LockTimeoutMilliseconds 500 -ReturnNullWhenBusy
        if ($null -ne $currentSetupState -and
            $null -ne $currentSetupState.Receipts -and
            $null -ne $currentSetupState.Receipts.OwnerBound) {
            $candidateReceipt = $currentSetupState.Receipts.OwnerBound
            if ($candidateReceipt.Status -eq 'Committed') {
                $ownerReceipt = $candidateReceipt
                break
            }
        }
        Start-Sleep -Milliseconds 400
    }
    if ($null -eq $ownerReceipt) {
        $statusControl = Get-O46AutomationElement -Root $automationRoot -AutomationId 'O46.Status'
        $safeUiStatus = [string]$statusControl.Current.Name
        if ($safeUiStatus.Length -gt 240) { $safeUiStatus = $safeUiStatus.Substring(0, 240) }
        throw ('The real WPF form did not produce an OwnerBound receipt within 90 seconds. UIStatus=' + $safeUiStatus)
    }

    $accountId = [Guid]::ParseExact([string]$ownerReceipt.AccountId, 'D')
    $receiptId = [Guid]::ParseExact([string]$ownerReceipt.ReceiptId, 'D')
    if ($accountId -eq [Guid]::Empty -or
        $receiptId -ne $setupOperationId -or
        [string]$ownerReceipt.InstallationId -cne $installationId.ToString('D') -or
        [string]$ownerReceipt.SetupOperationId -cne $setupOperationId.ToString('D')) {
        throw 'The Central Setup OwnerBound receipt did not match the exact InstallationId, SetupOperationId and PostgreSQL AccountId.'
    }

    # First Owner claim is committed by IdentityAccess before the recovery-key
    # handoff. Cancel the first unregistered key, verify the short-lived setup
    # session is logged out, then terminate Desktop and restart the same Wizard.
    $recoveryKeyWindow = $null
    $recoveryKeyDeadline = [DateTime]::UtcNow.AddSeconds(45)
    do {
        $recoveryKeyWindow = Find-O46TopLevelWindowOptional -ProcessId $wizard.Id -Title 'MD-Gsm · کلید بازیابی مالک'
        if ($null -ne $recoveryKeyWindow) { break }
        Start-Sleep -Milliseconds 100
    } while ([DateTime]::UtcNow -lt $recoveryKeyDeadline)
    if ($null -eq $recoveryKeyWindow) {
        throw 'The First-Run Wizard did not reach the post-OwnerBound recovery-key handoff.'
    }

    $preRestartState = Read-O46SetupStateJson -Path $SetupStatePath -LockTimeoutMilliseconds 10000
    $firstRunInputNames = @($preRestartState.FirstRunInputs.PSObject.Properties.Name | Sort-Object)
    $expectedFirstRunInputNames = @(
        'CapturedAtUtc', 'ContractVersion', 'InstallationId', 'JalaliFiscalYear',
        'PayloadFingerprint', 'SetupOperationId', 'ShopDisplayName'
    )
    if (($firstRunInputNames -join '|') -cne ($expectedFirstRunInputNames -join '|') -or
        [int]$preRestartState.FirstRunInputs.ContractVersion -ne 1 -or
        [string]$preRestartState.FirstRunInputs.InstallationId -cne $installationId.ToString('D') -or
        [string]$preRestartState.FirstRunInputs.SetupOperationId -cne $setupOperationId.ToString('D') -or
        [string]$preRestartState.FirstRunInputs.PayloadFingerprint -notmatch '^[0-9a-f]{64}
        throw 'Platform FirstRunInputs did not contain exactly the non-secret Shop/FiscalYear handoff fields and their installation binding.'
    }

    $preRestartStateText = [System.IO.File]::ReadAllText($SetupStatePath)
    if ($preRestartStateText.Contains($testPassword, [StringComparison]::Ordinal) -or
        $preRestartStateText.Contains($testUsername, [StringComparison]::Ordinal) -or
        $preRestartStateText.Contains($ownerPhoneInput, [StringComparison]::Ordinal) -or
        $preRestartStateText.Contains($expectedOwnerPhone, [StringComparison]::Ordinal) -or
        $preRestartStateText.Contains($expectedDisplayName, [StringComparison]::Ordinal) -or
        $preRestartStateText -match '(?i)"[^"]*(?:password|username|phone|displayname)[^"]*"\s*:') {
        throw 'A credential or IdentityAccess-owned Owner profile field leaked into the Platform setup-state file.'
    }

    $ownerPreRestartSql = @"
SELECT
    (SELECT count(*) FROM identity.accounts WHERE is_bootstrap_account=TRUE)::text || '|' ||
    (SELECT count(*) FROM identity.product_owner_bindings
      WHERE installation_id='$($installationId.ToString('D'))'
        AND account_id='$($accountId.ToString('D'))'
        AND setup_operation_id='$($setupOperationId.ToString('D'))')::text || '|' ||
    (SELECT count(*) FROM identity.bootstrap_operations
      WHERE installation_id='$($installationId.ToString('D'))'
        AND account_id='$($accountId.ToString('D'))'
        AND setup_operation_id='$($setupOperationId.ToString('D'))')::text || '|' ||
    (SELECT count(*) FROM identity.security_audit_events
      WHERE event_type='ProductOwnerBootstrapClaimed'
        AND correlation_id='$($setupOperationId.ToString('D'))')::text || '|' ||
    (SELECT count(*) FROM identity.accounts
      WHERE account_id='$($accountId.ToString('D'))'
        AND is_bootstrap_account=TRUE
        AND password_hash IS NOT NULL AND length(password_hash) > 0
        AND password_hash_version > 0)::text || '|' ||
    (SELECT count(*) FROM identity.owner_offline_recovery_keys
      WHERE account_id='$($accountId.ToString('D'))')::text || '|' ||
    (SELECT count(*) FROM identity.sessions
      WHERE account_id='$($accountId.ToString('D'))'
        AND revoked_at_utc IS NULL
        AND lease_expires_at_utc > clock_timestamp()
        AND last_seen_at_utc > clock_timestamp() - interval '15 minutes')::text;
"@
    $ownerPreRestartDatabaseProof = Invoke-O46FixturePsqlQuery -Database 'mdgsm' -Sql $ownerPreRestartSql
    if ($ownerPreRestartDatabaseProof -cne '1|1|1|1|1|0|1') {
        throw ('IdentityAccess did not commit exactly one Owner before recovery-key enrollment. SafeCounts=' + $ownerPreRestartDatabaseProof)
    }

    $preRestartStateHash = (Get-FileHash -LiteralPath $SetupStatePath -Algorithm SHA256).Hash
    $preRestartReceiptJson = $preRestartState.Receipts.OwnerBound | ConvertTo-Json -Compress -Depth 12
    $wizardExecutablePath = [string]$wizardCim.ExecutablePath
    if ([string]::IsNullOrWhiteSpace($wizardExecutablePath)) {
        $wizard.Refresh()
        try { $wizardExecutablePath = [string]$wizard.MainModule.FileName } catch { }
    }
    if ([string]::IsNullOrWhiteSpace($wizardExecutablePath) -or
        -not (Test-Path -LiteralPath $wizardExecutablePath -PathType Leaf)) {
        throw 'The original Wizard executable path could not be verified for the process-restart proof.'
    }

    # The cancelled key is not enrolled. Its temporary owner session must be
    # explicitly logged out by EnsureOwnerRecoveryKeyEnrolledAsync before exit.
    $cancelRecoveryKeyControl = Get-O46AutomationElement -Root $recoveryKeyWindow -AutomationId 'IdentityAccess.OwnerRecoveryKey.Cancel'
    $cancelRecoveryKeyControl.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    $cancelDeadline = [DateTime]::UtcNow.AddSeconds(20)
    do {
        $remainingRecoveryKeyWindow = Find-O46TopLevelWindowOptional -ProcessId $wizard.Id -Title 'MD-Gsm · کلید بازیابی مالک'
        if ($null -eq $remainingRecoveryKeyWindow) { break }
        Start-Sleep -Milliseconds 100
    } while ([DateTime]::UtcNow -lt $cancelDeadline)
    if ($null -ne $remainingRecoveryKeyWindow) {
        throw 'The unregistered Owner recovery-key handoff did not close after explicit cancellation.'
    }

    $automationRoot = [System.Windows.Automation.AutomationElement]::FromHandle($wizard.MainWindowHandle)
    $pendingSubmit = Get-O46AutomationElement -Root $automationRoot -AutomationId 'O46.Submit'
    if ($pendingSubmit.Current.Name -cne 'ثبت کلید بازیابی و ادامه راه‌اندازی' -or
        -not $pendingSubmit.Current.IsEnabled) {
        throw 'Cancelling an unregistered recovery-key handoff did not preserve the resumable OwnerBound Wizard state.'
    }

    $ownerAfterCancelSql = @"
SELECT count(*) FILTER (
           WHERE revoked_at_utc IS NULL
             AND lease_expires_at_utc > clock_timestamp()
             AND last_seen_at_utc > clock_timestamp() - interval '15 minutes')::text
FROM identity.sessions
WHERE account_id='$($accountId.ToString('D'))';
"@
    $ownerAfterCancelSessions = Invoke-O46FixturePsqlQuery -Database 'mdgsm' -Sql $ownerAfterCancelSql
    if ($ownerAfterCancelSessions -cne '0') {
        throw 'The temporary Wizard-only IdentityAccess session was not logged out after the recovery-key dialog was cancelled.'
    }

    $afterCancelStateHash = (Get-FileHash -LiteralPath $SetupStatePath -Algorithm SHA256).Hash
    if ($afterCancelStateHash -cne $preRestartStateHash) {
        throw 'Cancelling the unregistered recovery-key handoff unexpectedly changed the durable Owner or Platform input receipts.'
    }

    Stop-Process -Id $wizard.Id -Force -ErrorAction Stop
    $exitDeadline = [DateTime]::UtcNow.AddSeconds(15)
    while ($null -ne (Get-Process -Id $wizard.Id -ErrorAction SilentlyContinue) -and
           [DateTime]::UtcNow -lt $exitDeadline) {
        Start-Sleep -Milliseconds 100
    }
    if ($null -ne (Get-Process -Id $wizard.Id -ErrorAction SilentlyContinue)) {
        throw 'The original Desktop process did not terminate for the Owner receipt restart proof.'
    }

    # Do not let the disposable PostgreSQL superuser password flow into the
    # restarted Desktop process through the inherited PGPASSWORD environment.
    $restorePgPassword = [Environment]::GetEnvironmentVariable('PGPASSWORD', 'Process')
    [Environment]::SetEnvironmentVariable('PGPASSWORD', $null, 'Process')
    try {
        $restartedWizard = Start-Process -FilePath $wizardExecutablePath -WorkingDirectory ([System.IO.Path]::GetDirectoryName($wizardExecutablePath)) -PassThru -ErrorAction Stop
    }
    finally {
        [Environment]::SetEnvironmentVariable('PGPASSWORD', $restorePgPassword, 'Process')
        $restorePgPassword = $null
    }
    $WizardProcessId = $restartedWizard.Id
    $restartDeadline = [DateTime]::UtcNow.AddSeconds(75)
    $wizardReady = $false
    do {
        $candidateWizard = Get-Process -Id $WizardProcessId -ErrorAction SilentlyContinue
        if ($null -ne $candidateWizard) {
            $candidateWizard.Refresh()
            if ($candidateWizard.SessionId -ne $WizardExpectedSessionId) {
                throw 'The restarted Wizard did not remain in the original interactive Windows session.'
            }
            if (-not $candidateWizard.HasExited -and
                $candidateWizard.MainWindowHandle -ne [IntPtr]::Zero -and
                $candidateWizard.MainWindowTitle -ceq 'راه‌اندازی اولیه سرور — MD-Gsm') {
                $wizard = $candidateWizard
                $wizardReady = $true
                break
            }
        }
        Start-Sleep -Milliseconds 200
    } while ([DateTime]::UtcNow -lt $restartDeadline)
    if (-not $wizardReady) {
        throw 'The Desktop process did not reopen the incomplete First-Run Wizard after the Owner claim restart.'
    }

    $restartedWizardCim = Get-CimInstance Win32_Process -Filter ('ProcessId={0}' -f $WizardProcessId) -ErrorAction Stop
    $restartedWizardOwner = Invoke-CimMethod -InputObject $restartedWizardCim -MethodName GetOwner
    $restartedWizardUser = [string]$restartedWizardOwner.Domain + [char]92 + [string]$restartedWizardOwner.User
    if ($restartedWizardOwner.ReturnValue -ne 0 -or
        -not [string]::Equals($restartedWizardUser, $WizardExpectedUser, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'The restarted Wizard process is not running as the exact original Setup user.'
    }

    $afterRestartState = Read-O46SetupStateJson -Path $SetupStatePath -LockTimeoutMilliseconds 10000
    $afterRestartStateHash = (Get-FileHash -LiteralPath $SetupStatePath -Algorithm SHA256).Hash
    $afterRestartReceiptJson = $afterRestartState.Receipts.OwnerBound | ConvertTo-Json -Compress -Depth 12
    if ($afterRestartStateHash -cne $preRestartStateHash -or
        $afterRestartReceiptJson -cne $preRestartReceiptJson -or
        $afterRestartState.Status -cne 'OwnerBound') {
        throw 'The OwnerBound IdentityAccess receipt or non-secret Platform inputs changed across the Desktop process restart.'
    }

    $ownerAfterRestartDatabaseProof = Invoke-O46FixturePsqlQuery -Database 'mdgsm' -Sql $ownerPreRestartSql
    if ($ownerAfterRestartDatabaseProof -cne '1|1|1|1|1|0|0') {
        throw ('Desktop restart did not recover the same one-time IdentityAccess Owner claim without a second session or recovery key. SafeCounts=' + $ownerAfterRestartDatabaseProof)
    }

    [void][MDGsmO46WizardNativeWindow]::SetForegroundWindow($wizard.MainWindowHandle)
    Start-Sleep -Milliseconds 300
    $automationRoot = [System.Windows.Automation.AutomationElement]::FromHandle($wizard.MainWindowHandle)
    $resumedUsernameControl = Get-O46AutomationElement -Root $automationRoot -AutomationId 'O46.Username'
    $resumedPasswordControl = Get-O46AutomationElement -Root $automationRoot -AutomationId 'O46.Password'
    $resumedPhoneControl = Get-O46AutomationElement -Root $automationRoot -AutomationId 'O46.Phone'
    $resumedDisplayNameControl = Get-O46AutomationElement -Root $automationRoot -AutomationId 'O46.DisplayName'
    $resumedShopNameControl = Get-O46AutomationElement -Root $automationRoot -AutomationId 'Setup.ShopName'
    $resumedFiscalYearControl = Get-O46AutomationElement -Root $automationRoot -AutomationId 'Setup.JalaliFiscalYear'
    $submitControl = Get-O46AutomationElement -Root $automationRoot -AutomationId 'O46.Submit'
    $recoverAfterRestartControl = Get-O46AutomationElement -Root $automationRoot -AutomationId 'O46.Recover'

    if ($submitControl.Current.Name -cne 'ثبت کلید بازیابی و ادامه راه‌اندازی' -or
        -not $submitControl.Current.IsEnabled -or
        -not $resumedUsernameControl.Current.IsEnabled -or
        -not $resumedPasswordControl.Current.IsEnabled -or
        $resumedPhoneControl.Current.IsEnabled -or
        $resumedDisplayNameControl.Current.IsEnabled -or
        $resumedShopNameControl.Current.IsEnabled -or
        $resumedFiscalYearControl.Current.IsEnabled -or
        $recoverAfterRestartControl.Current.IsEnabled) {
        throw 'The restarted Wizard did not restore the pending OwnerBound/key-enrollment-only form state.'
    }

    $resumedShopNameValue = [System.Windows.Automation.ValuePattern]$resumedShopNameControl.GetCurrentPattern(
        [System.Windows.Automation.ValuePattern]::Pattern)
    $resumedFiscalYearValue = [System.Windows.Automation.ValuePattern]$resumedFiscalYearControl.GetCurrentPattern(
        [System.Windows.Automation.ValuePattern]::Pattern)
    if ($resumedShopNameValue.Current.Value -cne $testShopName -or
        $resumedFiscalYearValue.Current.Value -cne $expectedDefaultFiscalYear) {
        throw 'The restarted Wizard did not restore the exact Platform-owned Shop and original default Jalali year.'
    }

    $resumedUsernameValue = [System.Windows.Automation.ValuePattern]$resumedUsernameControl.GetCurrentPattern(
        [System.Windows.Automation.ValuePattern]::Pattern)
    $resumedUsernameValue.SetValue($testUsername)
    $resumedPasswordControl.SetFocus()
    [System.Windows.Forms.SendKeys]::SendWait($testPassword)
    if ($resumedUsernameValue.Current.Value -cne $testUsername -or
        -not $submitControl.Current.IsEnabled) {
        throw 'The restarted OwnerBound Wizard did not accept the existing Owner identity proof for key enrollment.'
    }

    $submitControl.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    $recoveryKeyWindow = $null
    $recoveryKeyDeadline = [DateTime]::UtcNow.AddSeconds(75)
    do {
        $recoveryKeyWindow = Find-O46TopLevelWindowOptional -ProcessId $wizard.Id -Title 'MD-Gsm · کلید بازیابی مالک'
        if ($null -ne $recoveryKeyWindow) { break }
        $wizard.Refresh()
        if ($wizard.HasExited) { throw 'The restarted Wizard exited before completing the IdentityAccess recovery-key handoff.' }
        Start-Sleep -Milliseconds 150
    } while ([DateTime]::UtcNow -lt $recoveryKeyDeadline)
    if ($null -eq $recoveryKeyWindow) {
        throw 'The restarted OwnerBound Wizard did not authenticate the existing Owner and reopen the recovery-key handoff.'
    }

    $recoveryKeyControl = Get-O46AutomationElement -Root $recoveryKeyWindow -AutomationId 'IdentityAccess.OwnerRecoveryKey.Value'
    $recoverySuffixControl = Get-O46AutomationElement -Root $recoveryKeyWindow -AutomationId 'IdentityAccess.OwnerRecoveryKey.ConfirmSuffix'
    $recoverySaveControl = Get-O46AutomationElement -Root $recoveryKeyWindow -AutomationId 'IdentityAccess.OwnerRecoveryKey.Save'
    $recoveryKeyText = [string]([System.Windows.Automation.ValuePattern]$recoveryKeyControl.GetCurrentPattern(
        [System.Windows.Automation.ValuePattern]::Pattern)).Current.Value
    if ($recoveryKeyText -notmatch '^MDG-OWNER-KEY-1\.[A-Za-z0-9_-]{43}$') {
        throw 'The restarted Wizard did not generate a valid 256-bit offline Owner recovery key.'
    }

    # The cancelled pre-restart key was never enrolled. Only the newly generated
    # post-restart key is submitted, and the raw value never enters an artifact.
    $recoverySuffix = $recoveryKeyText.Substring($recoveryKeyText.Length - 6, 6)
    $recoveryKeyText = $null
    $recoverySuffixValue = [System.Windows.Automation.ValuePattern]$recoverySuffixControl.GetCurrentPattern(
        [System.Windows.Automation.ValuePattern]::Pattern)
    $recoverySuffixValue.SetValue($recoverySuffix)
    if ($recoverySuffixValue.Current.Value -ine $recoverySuffix -or
        -not $recoverySaveControl.Current.IsEnabled) {
        throw 'The restarted Wizard recovery-key suffix confirmation did not enable enrollment.'
    }
    $recoverySaveControl.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    $recoveryCloseDeadline = [DateTime]::UtcNow.AddSeconds(30)
    do {
        Start-Sleep -Milliseconds 200
        $remainingRecoveryKeyWindow = Find-O46TopLevelWindowOptional -ProcessId $wizard.Id -Title 'MD-Gsm · کلید بازیابی مالک'
    } while ($null -ne $remainingRecoveryKeyWindow -and [DateTime]::UtcNow -lt $recoveryCloseDeadline)
    if ($null -ne $remainingRecoveryKeyWindow) {
        throw 'The restarted Wizard recovery-key dialog did not close after durable PostgreSQL enrollment.'
    }

    Write-Host 'PASS: the Wizard kept the default Jalali fiscal year unchanged while the six-field form remained open.'
    Write-Host 'PASS: Platform FirstRunInputs retained only the non-secret Shop/FiscalYear handoff and did not store any IdentityAccess Owner credentials/profile fields.'
    Write-Host 'PASS: IdentityAccess committed one Owner and one real claim before recovery-key enrollment; cancelling the key modal logged out the setup session.'
    Write-Host 'PASS: a forced Desktop process termination/restart recovered the exact OwnerBound receipt and did not create a second Owner, operation or audit event.'
    Write-Host 'PASS: the resumed Wizard restored the same Shop/FiscalYear values and accepted the existing Owner only for the pending key-enrollment step.'

    $ownerSql = @"
SELECT
    (SELECT count(*) FROM identity.accounts WHERE is_bootstrap_account=TRUE)::text || '|' ||
    (SELECT count(*) FROM identity.product_owner_bindings
      WHERE installation_id='$($installationId.ToString('D'))'
        AND account_id='$($accountId.ToString('D'))'
        AND setup_operation_id='$($setupOperationId.ToString('D'))')::text || '|' ||
    (SELECT count(*) FROM identity.bootstrap_operations
      WHERE installation_id='$($installationId.ToString('D'))'
        AND account_id='$($accountId.ToString('D'))'
        AND setup_operation_id='$($setupOperationId.ToString('D'))')::text || '|' ||
    (SELECT count(*) FROM identity.bootstrap_challenges c
       JOIN identity.bootstrap_operations o ON o.challenge_id=c.challenge_id
      WHERE o.setup_operation_id='$($setupOperationId.ToString('D'))'
        AND c.consumed_at_utc IS NOT NULL AND c.revoked_at_utc IS NULL)::text || '|' ||
    (SELECT count(*) FROM identity.security_audit_events
      WHERE event_type='ProductOwnerBootstrapClaimed'
        AND correlation_id='$($setupOperationId.ToString('D'))')::text || '|' ||
    (SELECT count(*) FROM identity.accounts
      WHERE account_id='$($accountId.ToString('D'))'
        AND login_name='$expectedNormalizedUsername')::text || '|' ||
    (SELECT count(*) FROM identity.accounts
      WHERE account_id='$($accountId.ToString('D'))'
        AND login_name_normalized='$expectedNormalizedUsername')::text || '|' ||
    (SELECT count(*) FROM identity.accounts
      WHERE account_id='$($accountId.ToString('D'))'
        AND encode(convert_to(display_name, 'UTF8'), 'hex')='$expectedDisplayNameUtf8Hex')::text || '|' ||
    (SELECT count(*) FROM identity.accounts
      WHERE account_id='$($accountId.ToString('D'))'
        AND phone_e164='$expectedOwnerPhone' AND email IS NULL)::text || '|' ||
    (SELECT count(*) FROM identity.accounts
      WHERE account_id='$($accountId.ToString('D'))'
        AND is_bootstrap_account=TRUE)::text || '|' ||
    (SELECT count(*) FROM identity.owner_offline_recovery_keys
      WHERE account_id='$($accountId.ToString('D'))'
        AND revoked_at_utc IS NULL AND octet_length(key_digest)=32)::text;
"@
    $ownerDatabaseProof = Invoke-O46FixturePsqlQuery -Database 'mdgsm' -Sql $ownerSql
    if ($ownerDatabaseProof -cne '1|1|1|1|1|1|1|1|1|1|1') {
        throw ('The PostgreSQL Owner claim field-by-field verification failed. Username follows NFC + invariant uppercase normalization. SafeCounts=' + $ownerDatabaseProof)
    }

    # Persist only a CurrentUser-DPAPI envelope so the later WPF Login test can
    # use the exact Wizard credentials without arguments, plaintext files or logs.
    $proofFullPath = [System.IO.Path]::GetFullPath($OwnerCredentialProofPath)
    $runnerTempFullPath = [System.IO.Path]::GetFullPath($env:RUNNER_TEMP)
    $proofParent = [System.IO.Path]::GetDirectoryName($proofFullPath)
    $separatorChars = [char[]]@([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)
    if (-not [string]::Equals($proofParent.TrimEnd($separatorChars), $runnerTempFullPath.TrimEnd($separatorChars),
        [System.StringComparison]::OrdinalIgnoreCase) -or (Test-Path -LiteralPath $proofFullPath)) {
        throw 'The encrypted Owner Login proof must be a new file directly inside the disposable runner temp directory.'
    }
    $proofJson = [ordered]@{ SchemaVersion = 1; Username = $testUsername; Password = $testPassword } | ConvertTo-Json -Compress
    $proofPlainBytes = [System.Text.Encoding]::UTF8.GetBytes($proofJson)
    $proofCipherBytes = $null
    $proofStream = $null
    try {
        $proofCipherBytes = [System.Security.Cryptography.ProtectedData]::Protect(
            $proofPlainBytes, $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
        $proofStream = [System.IO.FileStream]::new(
            $proofFullPath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write,
            [System.IO.FileShare]::None, 4096, [System.IO.FileOptions]::WriteThrough)
        $proofStream.Write($proofCipherBytes, 0, $proofCipherBytes.Length)
        $proofStream.Flush($true)
    }
    finally {
        if ($null -ne $proofStream) { $proofStream.Dispose() }
        [System.Array]::Clear($proofPlainBytes, 0, $proofPlainBytes.Length)
        if ($null -ne $proofCipherBytes) { [System.Array]::Clear($proofCipherBytes, 0, $proofCipherBytes.Length) }
        $proofJson = $null
    }

    $finalSetupState = Read-O46SetupStateJson -Path $SetupStatePath -LockTimeoutMilliseconds 10000
    $finalReceipt = $finalSetupState.Receipts.OwnerBound
    if ($finalSetupState.Status -cne 'OwnerBound' -or
        $finalSetupState.Status -eq 'Completed' -or
        $finalSetupState.Status -eq 'CompletedSuccessfully' -or
        $null -ne $finalSetupState.Receipts.OrganizationCreated -or
        $null -ne $finalSetupState.Receipts.InitialFiscalPeriodCreated) {
        throw 'Owner claim incorrectly marked the entire Central Setup complete or fabricated a downstream business receipt.'
    }
    if ($finalReceipt.Status -ne 'Committed' -or
        [string]$finalReceipt.AccountId -cne $accountId.ToString('D')) {
        throw 'The persisted Central Setup OwnerBound receipt changed after the PostgreSQL readback.'
    }

    foreach ($logPath in @(
        (Join-Path $env:TEMP 'MD-Gsm-ApiServiceSetup.log'),
        (Join-Path $env:TEMP 'MD-Gsm-Setup-initial-install.log')
    )) {
        if (Test-Path -LiteralPath $logPath -PathType Leaf) {
            $logText = Get-Content -LiteralPath $logPath -Raw
            if ($logText.Contains($testPassword, [StringComparison]::Ordinal)) {
                throw 'The disposable Owner password was found in an installer/service log.'
            }
        }
    }

    $wizard.Refresh()
    Start-Sleep -Milliseconds 750

    # OwnerBound permanently locks every captured input. Submit changes purpose
    # to the explicit Continue/Retry action; it must not be asserted disabled.
    $ownerInputIds = @(
        'O46.Username',
        'O46.Password',
        'O46.DisplayName',
        'O46.Phone',
        'Setup.ShopName',
        'Setup.JalaliFiscalYear'
    )
    foreach ($automationId in $ownerInputIds) {
        $ownerInput = Get-O46AutomationElement -Root $automationRoot -AutomationId $automationId
        if ($ownerInput.Current.IsEnabled) {
            throw ('The OwnerBound form left a captured first-run input editable: ' + $automationId)
        }
    }

    $recoverControl = Get-O46AutomationElement -Root $automationRoot -AutomationId 'O46.Recover'
    if ($recoverControl.Current.IsEnabled) {
        throw 'Owner recovery remained available after the immutable OwnerBound receipt was committed.'
    }

    $continueDeadline = [DateTime]::UtcNow.AddSeconds(15)
    $submitAfterClaim = $null
    do {
        $wizard.Refresh()
        $submitAfterClaim = Get-O46AutomationElement -Root $automationRoot -AutomationId 'O46.Submit'
        if ($submitAfterClaim.Current.Name -cne 'ادامه راه‌اندازی') {
            throw 'The post-OwnerBound action was not relabeled as the explicit setup continuation.'
        }
        if ($submitAfterClaim.Current.IsEnabled) { break }
        Start-Sleep -Milliseconds 200
    } while ([DateTime]::UtcNow -lt $continueDeadline)

    if (-not $submitAfterClaim.Current.IsEnabled) {
        throw 'The setup continuation did not return to an enabled retry state within the bounded UI window.'
    }

    $postUiSetupState = Read-O46SetupStateJson -Path $SetupStatePath -LockTimeoutMilliseconds 10000
    if ($postUiSetupState.Status -eq 'Completed' -or
        $postUiSetupState.Status -eq 'CompletedSuccessfully' -or
        $null -ne $postUiSetupState.Receipts.OrganizationCreated -or
        $null -ne $postUiSetupState.Receipts.InitialFiscalPeriodCreated) {
        throw 'The Owner-only installer fixture unexpectedly completed Setup or fabricated a downstream module receipt.'
    }

    $closedPipeProbe = [System.IO.Pipes.NamedPipeClientStream]::new(
        '.',
        'MDGsm.O46.OwnerBootstrap.v1',
        [System.IO.Pipes.PipeDirection]::InOut,
        [System.IO.Pipes.PipeOptions]::None,
        [System.Security.Principal.TokenImpersonationLevel]::Impersonation)
    $pipeStillOpen = $false
    try {
        $closedPipeProbe.Connect(1800)
        $pipeStillOpen = $true
    }
    catch [System.TimeoutException] {
        $pipeStillOpen = $false
    }
    catch [System.IO.IOException] {
        $pipeStillOpen = $false
    }
    finally {
        $closedPipeProbe.Dispose()
    }
    if ($pipeStillOpen) {
        throw 'The one-time O-46 Named Pipe remained connectable after the first Owner was committed.'
    }
    $serviceAfterClaim = Get-Service -Name $ApiServiceName -ErrorAction Stop
    if ($serviceAfterClaim.Status -ne 'Running') {
        throw 'The API service did not remain healthy after the one-time O-46 Pipe was closed.'
    }
    $testPassword = $null

    if (-not $wizard.CloseMainWindow()) {
        throw 'The successfully completed WPF Owner Wizard could not be closed cleanly after verification.'
    }
    if (-not $wizard.WaitForExit(10000)) {
        Stop-Process -Id $WizardProcessId -Force -ErrorAction SilentlyContinue
        throw 'The completed WPF Owner Wizard did not exit after its window-close request.'
    }

    Write-Host 'PASS: the six-field Wizard displayed all inputs; the test-only Iranian mobile number and «مدیر» display-name default were editable and persisted canonically in PostgreSQL with the Owner claim.'
    Write-Host 'PASS: PostgreSQL 18.7 committed one bootstrap Account, one immutable Owner Binding, one operation, one consumed Challenge and one append-only audit event.'
    Write-Host 'PASS: Wizard-created Owner credentials were carried only in a CurrentUser-DPAPI encrypted runner-temp proof for the actual Login E2E.'
    Write-Host 'PASS: the same InstallationId/SetupOperationId received the SYSTEM-owned Central Setup OwnerBound receipt; Organization and FiscalPeriod remain uncreated.'
    Write-Host 'PASS: all four first-run inputs and the one-time Owner bootstrap Pipe were locked after OwnerBound; the explicit setup Continue/Retry remained available and no password entered installer/service logs.'
}
finally {
    if ($serviceWasRunning) {
        try {
            $service = Get-Service -Name $ApiServiceName -ErrorAction SilentlyContinue
            if ($null -ne $service -and $service.Status -ne 'Running') {
                Start-Service -Name $ApiServiceName -ErrorAction SilentlyContinue
            }
        }
        catch { }
    }
    try {
        $remainingWizard = Get-Process -Id $WizardProcessId -ErrorAction SilentlyContinue
        if ($null -ne $remainingWizard -and -not $remainingWizard.HasExited) {
            $remainingWizard.Refresh()
            if ($remainingWizard.MainWindowHandle -ne [IntPtr]::Zero) {
                [void]$remainingWizard.CloseMainWindow()
                if (-not $remainingWizard.WaitForExit(5000)) {
                    Stop-Process -Id $WizardProcessId -Force -ErrorAction SilentlyContinue
                }
            }
        }
    }
    catch { }
    [Environment]::SetEnvironmentVariable('PGPASSWORD', $previousPgPassword, 'Process')
    $adminPassword = $null
    $adminBundle = $null
    if ($null -ne $adminPlain) { [System.Array]::Clear($adminPlain, 0, $adminPlain.Length) }
    if ($null -ne $encryptedAdmin) { [System.Array]::Clear($encryptedAdmin, 0, $encryptedAdmin.Length) }
}
 -or
        [string]$preRestartState.FirstRunInputs.ShopDisplayName -cne $testShopName -or
        [int]$preRestartState.FirstRunInputs.JalaliFiscalYear -ne [int]$testFiscalYear) {
        throw 'Platform FirstRunInputs did not contain exactly the non-secret Shop/FiscalYear handoff fields and their installation binding.'
    }

    $preRestartStateText = [System.IO.File]::ReadAllText($SetupStatePath)
    if ($preRestartStateText.Contains($testPassword, [StringComparison]::Ordinal) -or
        $preRestartStateText.Contains($testUsername, [StringComparison]::Ordinal) -or
        $preRestartStateText.Contains($ownerPhoneInput, [StringComparison]::Ordinal) -or
        $preRestartStateText.Contains($expectedOwnerPhone, [StringComparison]::Ordinal) -or
        $preRestartStateText.Contains($expectedDisplayName, [StringComparison]::Ordinal) -or
        $preRestartStateText -match '(?i)"[^"]*(?:password|username|phone|displayname)[^"]*"\s*:') {
        throw 'A credential or IdentityAccess-owned Owner profile field leaked into the Platform setup-state file.'
    }

    $ownerPreRestartSql = @"
SELECT
    (SELECT count(*) FROM identity.accounts WHERE is_bootstrap_account=TRUE)::text || '|' ||
    (SELECT count(*) FROM identity.product_owner_bindings
      WHERE installation_id='$($installationId.ToString('D'))'
        AND account_id='$($accountId.ToString('D'))'
        AND setup_operation_id='$($setupOperationId.ToString('D'))')::text || '|' ||
    (SELECT count(*) FROM identity.bootstrap_operations
      WHERE installation_id='$($installationId.ToString('D'))'
        AND account_id='$($accountId.ToString('D'))'
        AND setup_operation_id='$($setupOperationId.ToString('D'))')::text || '|' ||
    (SELECT count(*) FROM identity.security_audit_events
      WHERE event_type='ProductOwnerBootstrapClaimed'
        AND correlation_id='$($setupOperationId.ToString('D'))')::text || '|' ||
    (SELECT count(*) FROM identity.owner_offline_recovery_keys
      WHERE account_id='$($accountId.ToString('D'))')::text || '|' ||
    (SELECT count(*) FROM identity.sessions
      WHERE account_id='$($accountId.ToString('D'))'
        AND revoked_at_utc IS NULL
        AND lease_expires_at_utc > clock_timestamp()
        AND last_seen_at_utc > clock_timestamp() - interval '15 minutes')::text;
"@
    $ownerPreRestartDatabaseProof = Invoke-O46FixturePsqlQuery -Database 'mdgsm' -Sql $ownerPreRestartSql
    if ($ownerPreRestartDatabaseProof -cne '1|1|1|1|0|1') {
        throw ('IdentityAccess did not commit exactly one Owner before recovery-key enrollment. SafeCounts=' + $ownerPreRestartDatabaseProof)
    }

    $preRestartStateHash = (Get-FileHash -LiteralPath $SetupStatePath -Algorithm SHA256).Hash
    $preRestartReceiptJson = $preRestartState.Receipts.OwnerBound | ConvertTo-Json -Compress -Depth 12
    $wizardExecutablePath = [string]$wizardCim.ExecutablePath
    if ([string]::IsNullOrWhiteSpace($wizardExecutablePath)) {
        $wizard.Refresh()
        try { $wizardExecutablePath = [string]$wizard.MainModule.FileName } catch { }
    }
    if ([string]::IsNullOrWhiteSpace($wizardExecutablePath) -or
        -not (Test-Path -LiteralPath $wizardExecutablePath -PathType Leaf)) {
        throw 'The original Wizard executable path could not be verified for the process-restart proof.'
    }

    # The cancelled key is not enrolled. Its temporary owner session must be
    # explicitly logged out by EnsureOwnerRecoveryKeyEnrolledAsync before exit.
    $cancelRecoveryKeyControl = Get-O46AutomationElement -Root $recoveryKeyWindow -AutomationId 'IdentityAccess.OwnerRecoveryKey.Cancel'
    $cancelRecoveryKeyControl.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    $cancelDeadline = [DateTime]::UtcNow.AddSeconds(20)
    do {
        $remainingRecoveryKeyWindow = Find-O46TopLevelWindowOptional -ProcessId $wizard.Id -Title 'MD-Gsm · کلید بازیابی مالک'
        if ($null -eq $remainingRecoveryKeyWindow) { break }
        Start-Sleep -Milliseconds 100
    } while ([DateTime]::UtcNow -lt $cancelDeadline)
    if ($null -ne $remainingRecoveryKeyWindow) {
        throw 'The unregistered Owner recovery-key handoff did not close after explicit cancellation.'
    }

    $automationRoot = [System.Windows.Automation.AutomationElement]::FromHandle($wizard.MainWindowHandle)
    $pendingSubmit = Get-O46AutomationElement -Root $automationRoot -AutomationId 'O46.Submit'
    if ($pendingSubmit.Current.Name -cne 'ثبت کلید بازیابی و ادامه راه‌اندازی' -or
        -not $pendingSubmit.Current.IsEnabled) {
        throw 'Cancelling an unregistered recovery-key handoff did not preserve the resumable OwnerBound Wizard state.'
    }

    $ownerAfterCancelSql = @"
SELECT count(*) FILTER (
           WHERE revoked_at_utc IS NULL
             AND lease_expires_at_utc > clock_timestamp()
             AND last_seen_at_utc > clock_timestamp() - interval '15 minutes')::text
FROM identity.sessions
WHERE account_id='$($accountId.ToString('D'))';
"@
    $ownerAfterCancelSessions = Invoke-O46FixturePsqlQuery -Database 'mdgsm' -Sql $ownerAfterCancelSql
    if ($ownerAfterCancelSessions -cne '0') {
        throw 'The temporary Wizard-only IdentityAccess session was not logged out after the recovery-key dialog was cancelled.'
    }

    $afterCancelStateHash = (Get-FileHash -LiteralPath $SetupStatePath -Algorithm SHA256).Hash
    if ($afterCancelStateHash -cne $preRestartStateHash) {
        throw 'Cancelling the unregistered recovery-key handoff unexpectedly changed the durable Owner or Platform input receipts.'
    }

    Stop-Process -Id $wizard.Id -Force -ErrorAction Stop
    $exitDeadline = [DateTime]::UtcNow.AddSeconds(15)
    while ($null -ne (Get-Process -Id $wizard.Id -ErrorAction SilentlyContinue) -and
           [DateTime]::UtcNow -lt $exitDeadline) {
        Start-Sleep -Milliseconds 100
    }
    if ($null -ne (Get-Process -Id $wizard.Id -ErrorAction SilentlyContinue)) {
        throw 'The original Desktop process did not terminate for the Owner receipt restart proof.'
    }

    $restartedWizard = Start-Process -FilePath $wizardExecutablePath -WorkingDirectory ([System.IO.Path]::GetDirectoryName($wizardExecutablePath)) -PassThru -ErrorAction Stop
    $WizardProcessId = $restartedWizard.Id
    $restartDeadline = [DateTime]::UtcNow.AddSeconds(75)
    $wizardReady = $false
    do {
        $candidateWizard = Get-Process -Id $WizardProcessId -ErrorAction SilentlyContinue
        if ($null -ne $candidateWizard) {
            $candidateWizard.Refresh()
            if ($candidateWizard.SessionId -ne $WizardExpectedSessionId) {
                throw 'The restarted Wizard did not remain in the original interactive Windows session.'
            }
            if (-not $candidateWizard.HasExited -and
                $candidateWizard.MainWindowHandle -ne [IntPtr]::Zero -and
                $candidateWizard.MainWindowTitle -ceq 'راه‌اندازی اولیه سرور — MD-Gsm') {
                $wizard = $candidateWizard
                $wizardReady = $true
                break
            }
        }
        Start-Sleep -Milliseconds 200
    } while ([DateTime]::UtcNow -lt $restartDeadline)
    if (-not $wizardReady) {
        throw 'The Desktop process did not reopen the incomplete First-Run Wizard after the Owner claim restart.'
    }

    $restartedWizardCim = Get-CimInstance Win32_Process -Filter ('ProcessId={0}' -f $WizardProcessId) -ErrorAction Stop
    $restartedWizardOwner = Invoke-CimMethod -InputObject $restartedWizardCim -MethodName GetOwner
    $restartedWizardUser = [string]$restartedWizardOwner.Domain + [char]92 + [string]$restartedWizardOwner.User
    if ($restartedWizardOwner.ReturnValue -ne 0 -or
        -not [string]::Equals($restartedWizardUser, $WizardExpectedUser, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'The restarted Wizard process is not running as the exact original Setup user.'
    }

    $afterRestartState = Read-O46SetupStateJson -Path $SetupStatePath -LockTimeoutMilliseconds 10000
    $afterRestartStateHash = (Get-FileHash -LiteralPath $SetupStatePath -Algorithm SHA256).Hash
    $afterRestartReceiptJson = $afterRestartState.Receipts.OwnerBound | ConvertTo-Json -Compress -Depth 12
    if ($afterRestartStateHash -cne $preRestartStateHash -or
        $afterRestartReceiptJson -cne $preRestartReceiptJson -or
        $afterRestartState.Status -cne 'OwnerBound') {
        throw 'The OwnerBound IdentityAccess receipt or non-secret Platform inputs changed across the Desktop process restart.'
    }

    $ownerAfterRestartDatabaseProof = Invoke-O46FixturePsqlQuery -Database 'mdgsm' -Sql $ownerPreRestartSql
    if ($ownerAfterRestartDatabaseProof -cne '1|1|1|1|0|0') {
        throw ('Desktop restart did not recover the same one-time IdentityAccess Owner claim without a second session or recovery key. SafeCounts=' + $ownerAfterRestartDatabaseProof)
    }

    [void][MDGsmO46WizardNativeWindow]::SetForegroundWindow($wizard.MainWindowHandle)
    Start-Sleep -Milliseconds 300
    $automationRoot = [System.Windows.Automation.AutomationElement]::FromHandle($wizard.MainWindowHandle)
    $resumedUsernameControl = Get-O46AutomationElement -Root $automationRoot -AutomationId 'O46.Username'
    $resumedPasswordControl = Get-O46AutomationElement -Root $automationRoot -AutomationId 'O46.Password'
    $resumedPhoneControl = Get-O46AutomationElement -Root $automationRoot -AutomationId 'O46.Phone'
    $resumedDisplayNameControl = Get-O46AutomationElement -Root $automationRoot -AutomationId 'O46.DisplayName'
    $resumedShopNameControl = Get-O46AutomationElement -Root $automationRoot -AutomationId 'Setup.ShopName'
    $resumedFiscalYearControl = Get-O46AutomationElement -Root $automationRoot -AutomationId 'Setup.JalaliFiscalYear'
    $submitControl = Get-O46AutomationElement -Root $automationRoot -AutomationId 'O46.Submit'
    $recoverAfterRestartControl = Get-O46AutomationElement -Root $automationRoot -AutomationId 'O46.Recover'

    if ($submitControl.Current.Name -cne 'ثبت کلید بازیابی و ادامه راه‌اندازی' -or
        -not $submitControl.Current.IsEnabled -or
        -not $resumedUsernameControl.Current.IsEnabled -or
        -not $resumedPasswordControl.Current.IsEnabled -or
        $resumedPhoneControl.Current.IsEnabled -or
        $resumedDisplayNameControl.Current.IsEnabled -or
        $resumedShopNameControl.Current.IsEnabled -or
        $resumedFiscalYearControl.Current.IsEnabled -or
        $recoverAfterRestartControl.Current.IsEnabled) {
        throw 'The restarted Wizard did not restore the pending OwnerBound/key-enrollment-only form state.'
    }

    $resumedShopNameValue = [System.Windows.Automation.ValuePattern]$resumedShopNameControl.GetCurrentPattern(
        [System.Windows.Automation.ValuePattern]::Pattern)
    $resumedFiscalYearValue = [System.Windows.Automation.ValuePattern]$resumedFiscalYearControl.GetCurrentPattern(
        [System.Windows.Automation.ValuePattern]::Pattern)
    if ($resumedShopNameValue.Current.Value -cne $testShopName -or
        $resumedFiscalYearValue.Current.Value -cne $expectedDefaultFiscalYear) {
        throw 'The restarted Wizard did not restore the exact Platform-owned Shop and original default Jalali year.'
    }

    $resumedUsernameValue = [System.Windows.Automation.ValuePattern]$resumedUsernameControl.GetCurrentPattern(
        [System.Windows.Automation.ValuePattern]::Pattern)
    $resumedUsernameValue.SetValue($testUsername)
    $resumedPasswordControl.SetFocus()
    [System.Windows.Forms.SendKeys]::SendWait($testPassword)
    if ($resumedUsernameValue.Current.Value -cne $testUsername -or
        -not $submitControl.Current.IsEnabled) {
        throw 'The restarted OwnerBound Wizard did not accept the existing Owner identity proof for key enrollment.'
    }

    $submitControl.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    $recoveryKeyWindow = $null
    $recoveryKeyDeadline = [DateTime]::UtcNow.AddSeconds(75)
    do {
        $recoveryKeyWindow = Find-O46TopLevelWindowOptional -ProcessId $wizard.Id -Title 'MD-Gsm · کلید بازیابی مالک'
        if ($null -ne $recoveryKeyWindow) { break }
        $wizard.Refresh()
        if ($wizard.HasExited) { throw 'The restarted Wizard exited before completing the IdentityAccess recovery-key handoff.' }
        Start-Sleep -Milliseconds 150
    } while ([DateTime]::UtcNow -lt $recoveryKeyDeadline)
    if ($null -eq $recoveryKeyWindow) {
        throw 'The restarted OwnerBound Wizard did not authenticate the existing Owner and reopen the recovery-key handoff.'
    }

    $recoveryKeyControl = Get-O46AutomationElement -Root $recoveryKeyWindow -AutomationId 'IdentityAccess.OwnerRecoveryKey.Value'
    $recoverySuffixControl = Get-O46AutomationElement -Root $recoveryKeyWindow -AutomationId 'IdentityAccess.OwnerRecoveryKey.ConfirmSuffix'
    $recoverySaveControl = Get-O46AutomationElement -Root $recoveryKeyWindow -AutomationId 'IdentityAccess.OwnerRecoveryKey.Save'
    $recoveryKeyText = [string]([System.Windows.Automation.ValuePattern]$recoveryKeyControl.GetCurrentPattern(
        [System.Windows.Automation.ValuePattern]::Pattern)).Current.Value
    if ($recoveryKeyText -notmatch '^MDG-OWNER-KEY-1\.[A-Za-z0-9_-]{43}$') {
        throw 'The restarted Wizard did not generate a valid 256-bit offline Owner recovery key.'
    }

    # The cancelled pre-restart key was never enrolled. Only the newly generated
    # post-restart key is submitted, and the raw value never enters an artifact.
    $recoverySuffix = $recoveryKeyText.Substring($recoveryKeyText.Length - 6, 6)
    $recoveryKeyText = $null
    $recoverySuffixValue = [System.Windows.Automation.ValuePattern]$recoverySuffixControl.GetCurrentPattern(
        [System.Windows.Automation.ValuePattern]::Pattern)
    $recoverySuffixValue.SetValue($recoverySuffix)
    if ($recoverySuffixValue.Current.Value -ine $recoverySuffix -or
        -not $recoverySaveControl.Current.IsEnabled) {
        throw 'The restarted Wizard recovery-key suffix confirmation did not enable enrollment.'
    }
    $recoverySaveControl.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    $recoveryCloseDeadline = [DateTime]::UtcNow.AddSeconds(30)
    do {
        Start-Sleep -Milliseconds 200
        $remainingRecoveryKeyWindow = Find-O46TopLevelWindowOptional -ProcessId $wizard.Id -Title 'MD-Gsm · کلید بازیابی مالک'
    } while ($null -ne $remainingRecoveryKeyWindow -and [DateTime]::UtcNow -lt $recoveryCloseDeadline)
    if ($null -ne $remainingRecoveryKeyWindow) {
        throw 'The restarted Wizard recovery-key dialog did not close after durable PostgreSQL enrollment.'
    }

    Write-Host 'PASS: the Wizard kept the default Jalali fiscal year unchanged while the six-field form remained open.'
    Write-Host 'PASS: Platform FirstRunInputs retained only the non-secret Shop/FiscalYear handoff and did not store any IdentityAccess Owner credentials/profile fields.'
    Write-Host 'PASS: IdentityAccess committed one Owner and one real claim before recovery-key enrollment; cancelling the key modal logged out the setup session.'
    Write-Host 'PASS: a forced Desktop process termination/restart recovered the exact OwnerBound receipt and did not create a second Owner, operation or audit event.'
    Write-Host 'PASS: the resumed Wizard restored the same Shop/FiscalYear values and accepted the existing Owner only for the pending key-enrollment step.'

    $ownerSql = @"
SELECT
    (SELECT count(*) FROM identity.accounts WHERE is_bootstrap_account=TRUE)::text || '|' ||
    (SELECT count(*) FROM identity.product_owner_bindings
      WHERE installation_id='$($installationId.ToString('D'))'
        AND account_id='$($accountId.ToString('D'))'
        AND setup_operation_id='$($setupOperationId.ToString('D'))')::text || '|' ||
    (SELECT count(*) FROM identity.bootstrap_operations
      WHERE installation_id='$($installationId.ToString('D'))'
        AND account_id='$($accountId.ToString('D'))'
        AND setup_operation_id='$($setupOperationId.ToString('D'))')::text || '|' ||
    (SELECT count(*) FROM identity.bootstrap_challenges c
       JOIN identity.bootstrap_operations o ON o.challenge_id=c.challenge_id
      WHERE o.setup_operation_id='$($setupOperationId.ToString('D'))'
        AND c.consumed_at_utc IS NOT NULL AND c.revoked_at_utc IS NULL)::text || '|' ||
    (SELECT count(*) FROM identity.security_audit_events
      WHERE event_type='ProductOwnerBootstrapClaimed'
        AND correlation_id='$($setupOperationId.ToString('D'))')::text || '|' ||
    (SELECT count(*) FROM identity.accounts
      WHERE account_id='$($accountId.ToString('D'))'
        AND login_name='$expectedNormalizedUsername')::text || '|' ||
    (SELECT count(*) FROM identity.accounts
      WHERE account_id='$($accountId.ToString('D'))'
        AND login_name_normalized='$expectedNormalizedUsername')::text || '|' ||
    (SELECT count(*) FROM identity.accounts
      WHERE account_id='$($accountId.ToString('D'))'
        AND encode(convert_to(display_name, 'UTF8'), 'hex')='$expectedDisplayNameUtf8Hex')::text || '|' ||
    (SELECT count(*) FROM identity.accounts
      WHERE account_id='$($accountId.ToString('D'))'
        AND phone_e164='$expectedOwnerPhone' AND email IS NULL)::text || '|' ||
    (SELECT count(*) FROM identity.accounts
      WHERE account_id='$($accountId.ToString('D'))'
        AND is_bootstrap_account=TRUE)::text || '|' ||
    (SELECT count(*) FROM identity.owner_offline_recovery_keys
      WHERE account_id='$($accountId.ToString('D'))'
        AND revoked_at_utc IS NULL AND octet_length(key_digest)=32)::text;
"@
    $ownerDatabaseProof = Invoke-O46FixturePsqlQuery -Database 'mdgsm' -Sql $ownerSql
    if ($ownerDatabaseProof -cne '1|1|1|1|1|1|1|1|1|1|1') {
        throw ('The PostgreSQL Owner claim field-by-field verification failed. Username follows NFC + invariant uppercase normalization. SafeCounts=' + $ownerDatabaseProof)
    }

    # Persist only a CurrentUser-DPAPI envelope so the later WPF Login test can
    # use the exact Wizard credentials without arguments, plaintext files or logs.
    $proofFullPath = [System.IO.Path]::GetFullPath($OwnerCredentialProofPath)
    $runnerTempFullPath = [System.IO.Path]::GetFullPath($env:RUNNER_TEMP)
    $proofParent = [System.IO.Path]::GetDirectoryName($proofFullPath)
    $separatorChars = [char[]]@([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)
    if (-not [string]::Equals($proofParent.TrimEnd($separatorChars), $runnerTempFullPath.TrimEnd($separatorChars),
        [System.StringComparison]::OrdinalIgnoreCase) -or (Test-Path -LiteralPath $proofFullPath)) {
        throw 'The encrypted Owner Login proof must be a new file directly inside the disposable runner temp directory.'
    }
    $proofJson = [ordered]@{ SchemaVersion = 1; Username = $testUsername; Password = $testPassword } | ConvertTo-Json -Compress
    $proofPlainBytes = [System.Text.Encoding]::UTF8.GetBytes($proofJson)
    $proofCipherBytes = $null
    $proofStream = $null
    try {
        $proofCipherBytes = [System.Security.Cryptography.ProtectedData]::Protect(
            $proofPlainBytes, $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
        $proofStream = [System.IO.FileStream]::new(
            $proofFullPath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write,
            [System.IO.FileShare]::None, 4096, [System.IO.FileOptions]::WriteThrough)
        $proofStream.Write($proofCipherBytes, 0, $proofCipherBytes.Length)
        $proofStream.Flush($true)
    }
    finally {
        if ($null -ne $proofStream) { $proofStream.Dispose() }
        [System.Array]::Clear($proofPlainBytes, 0, $proofPlainBytes.Length)
        if ($null -ne $proofCipherBytes) { [System.Array]::Clear($proofCipherBytes, 0, $proofCipherBytes.Length) }
        $proofJson = $null
    }

    $finalSetupState = Read-O46SetupStateJson -Path $SetupStatePath -LockTimeoutMilliseconds 10000
    $finalReceipt = $finalSetupState.Receipts.OwnerBound
    if ($finalSetupState.Status -cne 'OwnerBound' -or
        $finalSetupState.Status -eq 'Completed' -or
        $finalSetupState.Status -eq 'CompletedSuccessfully' -or
        $null -ne $finalSetupState.Receipts.OrganizationCreated -or
        $null -ne $finalSetupState.Receipts.InitialFiscalPeriodCreated) {
        throw 'Owner claim incorrectly marked the entire Central Setup complete or fabricated a downstream business receipt.'
    }
    if ($finalReceipt.Status -ne 'Committed' -or
        [string]$finalReceipt.AccountId -cne $accountId.ToString('D')) {
        throw 'The persisted Central Setup OwnerBound receipt changed after the PostgreSQL readback.'
    }

    foreach ($logPath in @(
        (Join-Path $env:TEMP 'MD-Gsm-ApiServiceSetup.log'),
        (Join-Path $env:TEMP 'MD-Gsm-Setup-initial-install.log')
    )) {
        if (Test-Path -LiteralPath $logPath -PathType Leaf) {
            $logText = Get-Content -LiteralPath $logPath -Raw
            if ($logText.Contains($testPassword, [StringComparison]::Ordinal)) {
                throw 'The disposable Owner password was found in an installer/service log.'
            }
        }
    }

    $wizard.Refresh()
    Start-Sleep -Milliseconds 750

    # OwnerBound permanently locks every captured input. Submit changes purpose
    # to the explicit Continue/Retry action; it must not be asserted disabled.
    $ownerInputIds = @(
        'O46.Username',
        'O46.Password',
        'O46.DisplayName',
        'O46.Phone',
        'Setup.ShopName',
        'Setup.JalaliFiscalYear'
    )
    foreach ($automationId in $ownerInputIds) {
        $ownerInput = Get-O46AutomationElement -Root $automationRoot -AutomationId $automationId
        if ($ownerInput.Current.IsEnabled) {
            throw ('The OwnerBound form left a captured first-run input editable: ' + $automationId)
        }
    }

    $recoverControl = Get-O46AutomationElement -Root $automationRoot -AutomationId 'O46.Recover'
    if ($recoverControl.Current.IsEnabled) {
        throw 'Owner recovery remained available after the immutable OwnerBound receipt was committed.'
    }

    $continueDeadline = [DateTime]::UtcNow.AddSeconds(15)
    $submitAfterClaim = $null
    do {
        $wizard.Refresh()
        $submitAfterClaim = Get-O46AutomationElement -Root $automationRoot -AutomationId 'O46.Submit'
        if ($submitAfterClaim.Current.Name -cne 'ادامه راه‌اندازی') {
            throw 'The post-OwnerBound action was not relabeled as the explicit setup continuation.'
        }
        if ($submitAfterClaim.Current.IsEnabled) { break }
        Start-Sleep -Milliseconds 200
    } while ([DateTime]::UtcNow -lt $continueDeadline)

    if (-not $submitAfterClaim.Current.IsEnabled) {
        throw 'The setup continuation did not return to an enabled retry state within the bounded UI window.'
    }

    $postUiSetupState = Read-O46SetupStateJson -Path $SetupStatePath -LockTimeoutMilliseconds 10000
    if ($postUiSetupState.Status -eq 'Completed' -or
        $postUiSetupState.Status -eq 'CompletedSuccessfully' -or
        $null -ne $postUiSetupState.Receipts.OrganizationCreated -or
        $null -ne $postUiSetupState.Receipts.InitialFiscalPeriodCreated) {
        throw 'The Owner-only installer fixture unexpectedly completed Setup or fabricated a downstream module receipt.'
    }

    $closedPipeProbe = [System.IO.Pipes.NamedPipeClientStream]::new(
        '.',
        'MDGsm.O46.OwnerBootstrap.v1',
        [System.IO.Pipes.PipeDirection]::InOut,
        [System.IO.Pipes.PipeOptions]::None,
        [System.Security.Principal.TokenImpersonationLevel]::Impersonation)
    $pipeStillOpen = $false
    try {
        $closedPipeProbe.Connect(1800)
        $pipeStillOpen = $true
    }
    catch [System.TimeoutException] {
        $pipeStillOpen = $false
    }
    catch [System.IO.IOException] {
        $pipeStillOpen = $false
    }
    finally {
        $closedPipeProbe.Dispose()
    }
    if ($pipeStillOpen) {
        throw 'The one-time O-46 Named Pipe remained connectable after the first Owner was committed.'
    }
    $serviceAfterClaim = Get-Service -Name $ApiServiceName -ErrorAction Stop
    if ($serviceAfterClaim.Status -ne 'Running') {
        throw 'The API service did not remain healthy after the one-time O-46 Pipe was closed.'
    }
    $testPassword = $null

    if (-not $wizard.CloseMainWindow()) {
        throw 'The successfully completed WPF Owner Wizard could not be closed cleanly after verification.'
    }
    if (-not $wizard.WaitForExit(10000)) {
        Stop-Process -Id $WizardProcessId -Force -ErrorAction SilentlyContinue
        throw 'The completed WPF Owner Wizard did not exit after its window-close request.'
    }

    Write-Host 'PASS: the six-field Wizard displayed all inputs; the test-only Iranian mobile number and «مدیر» display-name default were editable and persisted canonically in PostgreSQL with the Owner claim.'
    Write-Host 'PASS: PostgreSQL 18.7 committed one bootstrap Account, one immutable Owner Binding, one operation, one consumed Challenge and one append-only audit event.'
    Write-Host 'PASS: Wizard-created Owner credentials were carried only in a CurrentUser-DPAPI encrypted runner-temp proof for the actual Login E2E.'
    Write-Host 'PASS: the same InstallationId/SetupOperationId received the SYSTEM-owned Central Setup OwnerBound receipt; Organization and FiscalPeriod remain uncreated.'
    Write-Host 'PASS: all four first-run inputs and the one-time Owner bootstrap Pipe were locked after OwnerBound; the explicit setup Continue/Retry remained available and no password entered installer/service logs.'
}
finally {
    if ($serviceWasRunning) {
        try {
            $service = Get-Service -Name $ApiServiceName -ErrorAction SilentlyContinue
            if ($null -ne $service -and $service.Status -ne 'Running') {
                Start-Service -Name $ApiServiceName -ErrorAction SilentlyContinue
            }
        }
        catch { }
    }
    try {
        $remainingWizard = Get-Process -Id $WizardProcessId -ErrorAction SilentlyContinue
        if ($null -ne $remainingWizard -and -not $remainingWizard.HasExited) {
            $remainingWizard.Refresh()
            if ($remainingWizard.MainWindowHandle -ne [IntPtr]::Zero) {
                [void]$remainingWizard.CloseMainWindow()
                if (-not $remainingWizard.WaitForExit(5000)) {
                    Stop-Process -Id $WizardProcessId -Force -ErrorAction SilentlyContinue
                }
            }
        }
    }
    catch { }
    [Environment]::SetEnvironmentVariable('PGPASSWORD', $previousPgPassword, 'Process')
    $adminPassword = $null
    $adminBundle = $null
    if ($null -ne $adminPlain) { [System.Array]::Clear($adminPlain, 0, $adminPlain.Length) }
    if ($null -ne $encryptedAdmin) { [System.Array]::Clear($encryptedAdmin, 0, $encryptedAdmin.Length) }
}
