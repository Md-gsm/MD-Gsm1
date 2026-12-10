[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string] $InstallDirectory,
    [Parameter(Mandatory = $true)][string] $ServiceStatePath,
    [string] $SetupLogPath = (Join-Path $env:TEMP 'MD-Gsm-ApiServiceSetup.log'),
    [string] $PostgreSqlArchivePath,
    [string] $ProvisionerPath,
    [string] $ProvisioningSqlDirectory,
    [ValidateSet('Prepare', 'Database', 'Install', 'Restore')][string] $Phase = 'Install'
)

$ErrorActionPreference = 'Stop'
$serviceName = 'MDGsmApi'
$serviceAccount = 'NT AUTHORITY\LocalService'
$apiExe = Join-Path $InstallDirectory 'Api\MDGsm.Api.exe'
$scExe = Join-Path $env:windir 'System32\sc.exe'
$quotedApiExe = [string]([char]34) + $apiExe + [char]34
$keyFile = Join-Path (Join-Path $env:ProgramFiles 'MD-Gsm-Data\Keys\Persons\MDGsmApi') 'workflow-key.dpapi'
$keyMarkerPath = 'HKLM:\SOFTWARE\MD-Gsm\Persons\WorkflowEncryption'
$keyMarkerName = 'Provisioned'

$script:setupLogPath = [System.IO.Path]::GetFullPath($SetupLogPath)
$setupLogDirectory = [System.IO.Path]::GetDirectoryName($script:setupLogPath)
if (-not [System.IO.Directory]::Exists($setupLogDirectory)) {
    [System.IO.Directory]::CreateDirectory($setupLogDirectory) | Out-Null
}
$script:setupStage = 'initializing'
try {
    Set-Content -LiteralPath $script:setupLogPath -Value ("{0:o} setup script started; phase={1}" -f (Get-Date), $Phase) -Encoding UTF8
} catch {
    # Continue with installation; logging must not mask the operational result.
}

function Write-SetupLog([string] $Message) {
    try {
        Add-Content -LiteralPath $script:setupLogPath -Value ("{0:o} [{1}] {2}" -f (Get-Date), $script:setupStage, $Message) -Encoding UTF8
    } catch {
        # Logging must never grant broader access or mask the installation exception.
    }
}

function Invoke-Sc([string[]] $Arguments) {
    Write-SetupLog ("SCM command: sc.exe " + ($Arguments -join ' '))
    $output = & $scExe @Arguments 2>&1
    $exitCode = $LASTEXITCODE
    Write-SetupLog ("SCM exit code: " + $exitCode)
    foreach ($line in @($output)) { Write-SetupLog ("SCM output: " + [string]$line) }
    if ($exitCode -ne 0) {
        throw "Service Control Manager operation '$($Arguments[0])' failed (exit $exitCode): $($output -join ' ')"
    }
}

function Get-ServiceRecord {
    return Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
}

function Wait-ServiceState([string] $ExpectedState, [int] $TimeoutSeconds = 40) {
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    do {
        $service = Get-ServiceRecord
        if ($null -eq $service) {
            if ($ExpectedState -eq 'Absent') { return }
            throw "MDGsmApi service registration disappeared while waiting for state '$ExpectedState'."
        }
        if ($service.State -eq $ExpectedState) { return }
        Start-Sleep -Milliseconds 500
    } while ((Get-Date) -lt $deadline)
    $service = Get-ServiceRecord
    $actual = if ($null -eq $service) { 'Absent' } else { $service.State }
    throw "MDGsmApi did not reach '$ExpectedState' state; current state is '$actual'."
}

function Get-StartupArgument([string] $StartMode) {
    switch ($StartMode) {
        'Auto' { return 'auto' }
        'Manual' { return 'demand' }
        'Disabled' { return 'disabled' }
        default { throw "Unsupported existing MDGsmApi startup mode '$StartMode'." }
    }
}

function Get-ConfiguredExecutable([string] $PathName) {
    $value = $PathName.Trim()
    if ($value.StartsWith([string][char]34)) {
        $closingQuote = $value.IndexOf([char]34, 1)
        if ($closingQuote -lt 2 -or $value.Substring($closingQuote + 1).Trim().Length -ne 0) {
            throw "The existing MDGsmApi service has an unexpected command line."
        }
        $value = $value.Substring(1, $closingQuote - 1)
    }
    return [System.IO.Path]::GetFullPath($value)
}

function Read-ServiceState {
    if (-not [System.IO.File]::Exists($ServiceStatePath)) {
        throw "The installer service-state record is missing; refusing to guess the pre-install service state."
    }
    $json = [System.IO.File]::ReadAllText($ServiceStatePath, [System.Text.Encoding]::UTF8)
    $state = $json | ConvertFrom-Json
    if ($state.SchemaVersion -ne 1 -or $null -eq $state.ServiceExisted -or $null -eq $state.WasRunning) {
        throw "The installer service-state record is invalid."
    }
    return $state
}

function Write-ServiceState($State) {
    $parent = [System.IO.Path]::GetDirectoryName([System.IO.Path]::GetFullPath($ServiceStatePath))
    if (-not [System.IO.Directory]::Exists($parent)) {
        [System.IO.Directory]::CreateDirectory($parent) | Out-Null
    }
    $json = $State | ConvertTo-Json -Depth 4
    [System.IO.File]::WriteAllText(
        [System.IO.Path]::GetFullPath($ServiceStatePath),
        $json,
        [System.Text.UTF8Encoding]::new($false))
}

function Test-KeyProvisionedMarker {
    if (-not (Test-Path -LiteralPath $keyMarkerPath)) { return $false }
    $marker = Get-ItemProperty -LiteralPath $keyMarkerPath -Name $keyMarkerName -ErrorAction SilentlyContinue
    return ($null -ne $marker -and [int]$marker.$keyMarkerName -eq 1)
}

function Set-KeyProvisionedMarker {
    New-Item -Path $keyMarkerPath -Force | Out-Null
    New-ItemProperty -LiteralPath $keyMarkerPath -Name $keyMarkerName -PropertyType DWord -Value 1 -Force | Out-Null
    Write-SetupLog 'Non-secret HKLM key-provisioned marker was committed. The DPAPI blob remains in the separate Program Files MD-Gsm-Data key root and is never read by Setup.'
}

function Get-ConfiguredApiBaseUrl {
    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    if (-not (Test-Path -LiteralPath $networkConfigPath -PathType Leaf)) {
        throw 'The machine-local HTTPS network configuration is missing; HTTP compatibility fallback is disabled.'
    }
    $networkConfig = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
    $network = $networkConfig.Network
    $rootThumbprint = ([string]$network.RootCaThumbprint -replace '[^0-9A-Fa-f]', '')
    if ($network.Mode -ne 'Https' -or
        [int]$network.Port -ne 5081 -or
        [string]::IsNullOrWhiteSpace([string]$network.ApiBaseUrl) -or
        [string]::IsNullOrWhiteSpace([string]$network.CertificateThumbprint) -or
        $rootThumbprint.Length -ne 40) {
        throw 'The installed API network configuration is incomplete or does not pin HTTPS and its Root CA.'
    }

    $apiUri = $null
    if (-not [Uri]::TryCreate([string]$network.ApiBaseUrl, [UriKind]::Absolute, [ref]$apiUri) -or
        $apiUri.Scheme -ne 'https' -or $apiUri.Port -ne 5081 -or
        $apiUri.Host -ne [string]$network.ServerName -or
        $apiUri.AbsolutePath -ne '/') {
        throw 'The configured API endpoint does not match the pinned HTTPS server name and port.'
    }
    return $apiUri.AbsoluteUri
}

function Wait-ApiLiveness {
    $baseUri = [Uri](Get-ConfiguredApiBaseUrl)
    $healthUri = [Uri]::new($baseUri, 'health/live').AbsoluteUri
    $deadline = (Get-Date).AddSeconds(40)
    $healthy = $false
    while (-not $healthy -and (Get-Date) -lt $deadline) {
        try {
            $response = Invoke-WebRequest -UseBasicParsing -Uri $healthUri -TimeoutSec 4
            $healthy = ($response.StatusCode -eq 200)
        } catch {
            Start-Sleep -Milliseconds 500
        }
    }
    if (-not $healthy) { throw 'MDGsmApi did not return HTTP 200 from its configured API liveness endpoint.' }
}

function Wait-ApiReadiness {
    $baseUri = [Uri](Get-ConfiguredApiBaseUrl)
    $healthUri = [Uri]::new($baseUri, 'health/ready').AbsoluteUri
    $deadline = (Get-Date).AddSeconds(90)
    $healthy = $false
    while (-not $healthy -and (Get-Date) -lt $deadline) {
        try {
            $response = Invoke-WebRequest -UseBasicParsing -Uri $healthUri -TimeoutSec 5
            if ($response.StatusCode -eq 200) {
                $payload = $response.Content | ConvertFrom-Json
                $healthy = ($payload.status -eq 'ready' -and
                    $payload.dependency -eq 'postgresql' -and
                    $payload.identity -eq 'verified' -and
                    $payload.serverMajor -eq 18)
            }
        } catch {
            Start-Sleep -Milliseconds 1000
        }
    }
    if (-not $healthy) {
        throw 'MDGsmApi did not prove PostgreSQL 18 readiness over the configured HTTPS listener within 90 seconds.'
    }
}

function Assert-InstallationIdV7([string] $Value) {
    if ([string]::IsNullOrWhiteSpace($Value) -or
        $Value -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$') {
        throw 'The protected central provisioning state has no valid RFC 9562 UUIDv7 InstallationId.'
    }
    try {
        $parsed = [Guid]::ParseExact($Value, 'D')
    }
    catch {
        throw 'The protected central provisioning state has an invalid InstallationId encoding.'
    }
    if ($parsed -eq [Guid]::Empty) {
        throw 'The central InstallationId must not be empty.'
    }
    return $parsed
}

function Invoke-O46JournalDirectoryPhase([string] $ExpectedInstallationId) {
    $script:setupStage = 'prepare protected O-46 Journal directory inside Central Server Setup'
    $expectedGuid = Assert-InstallationIdV7 $ExpectedInstallationId

    $statePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
    if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) {
        throw 'Central Setup cannot prepare the O-46 Journal without its protected installation state.'
    }
    $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    $stateGuid = Assert-InstallationIdV7 ([string]$state.InstallationId)
    if ($state.Status -ne 'ready' -or $stateGuid -ne $expectedGuid) {
        throw 'Central Setup Journal preparation found an unready or mismatched persistent InstallationId.'
    }

    $journalScriptPath = Join-Path $InstallDirectory 'Initialize-MDGsmO46JournalDirectory.ps1'
    if (-not (Test-Path -LiteralPath $journalScriptPath -PathType Leaf)) {
        throw 'The packaged O-46 Journal directory preparer is missing; Central Setup cannot report success.'
    }

    # Selecting Central Server Setup is the designated-host confirmation.
    # This internal phase supplies the exact host/InstallationId binding and
    # suppresses the helper's standalone ShouldProcess prompt; no second tool,
    # PowerShell command or customer-facing workflow is exposed.
    $typedHostConfirmation = 'CREATE O46 JOURNAL DIRECTORY ON ' + $env:COMPUTERNAME +
        ' FOR ' + $expectedGuid.ToString('D')
    $journalParameters = @{
        InstallationId = $expectedGuid
        OperatorConfirmsDesignatedHost = $true
        TypedHostConfirmation = $typedHostConfirmation
        Confirm = $false
    }

    $journalOutput = @()
    $journalFailureType = $null
    try {
        $journalOutput = @(& $journalScriptPath @journalParameters 2>&1)
    }
    catch {
        $journalFailureType = $_.Exception.GetType().Name
    }

    $outputErrorCount = @($journalOutput | Where-Object {
        $_ -is [System.Management.Automation.ErrorRecord]
    }).Count
    $lines = @($journalOutput | ForEach-Object { [string]$_ })
    $safeLines = @($lines | Where-Object {
        $_ -match '^(O46_JOURNAL_DIRECTORY=(CREATED_AND_VERIFIED|ALREADY_EXACT)|O46_INSTALLATION_ID=[0-9a-fA-F-]{36}|O46_SERVICE_SID=S-1-5-80-(?:[0-9]+-){4}[0-9]+|O46_CNG_KEYS=NOT_CREATED|O46_TPM_NV=NOT_CREATED|O46_RUNTIME=NOT_ACTIVATED|O46_JOURNAL_(ROOT|COMMITTED|PREPARED)_SECURITY_SHA256=[0-9a-f]{64}|O46_JOURNAL_STAGE=[A-Z0-9_]+|O46_JOURNAL_ERROR_TYPE=[A-Za-z0-9_.]+|O46_JOURNAL_ROOT_CAUSE_TYPE=[A-Za-z0-9_.]+|O46_JOURNAL_ROOT_CAUSE_HRESULT=0x[0-9A-Fa-f]{8})$'
    })
    foreach ($line in $safeLines) {
        Write-SetupLog ('Central Setup Journal evidence: ' + $line)
    }

    $directoryMarkers = @($lines | Where-Object { $_ -match '^O46_JOURNAL_DIRECTORY=' })
    $installationMarkers = @($lines | Where-Object { $_ -match '^O46_INSTALLATION_ID=' })
    $serviceSidMarkers = @($lines | Where-Object { $_ -match '^O46_SERVICE_SID=' })
    $cngMarkers = @($lines | Where-Object { $_ -match '^O46_CNG_KEYS=' })
    $tpmMarkers = @($lines | Where-Object { $_ -match '^O46_TPM_NV=' })
    $runtimeMarkers = @($lines | Where-Object { $_ -match '^O46_RUNTIME=' })

    $descriptorContractValid = $true
    foreach ($descriptorName in @('ROOT', 'COMMITTED', 'PREPARED')) {
        $descriptorMarkers = @($lines | Where-Object {
            $_ -match ('^O46_JOURNAL_' + $descriptorName + '_SECURITY_SHA256=[0-9a-f]{64}$')
        })
        if ($descriptorMarkers.Count -ne 1) { $descriptorContractValid = $false }
    }

    $success = ($null -eq $journalFailureType -and $outputErrorCount -eq 0 -and
        $directoryMarkers.Count -eq 1 -and
        $directoryMarkers[0] -match '^O46_JOURNAL_DIRECTORY=(CREATED_AND_VERIFIED|ALREADY_EXACT)$' -and
        $installationMarkers.Count -eq 1 -and
        $installationMarkers[0] -ceq ('O46_INSTALLATION_ID=' + $ExpectedInstallationId) -and
        $serviceSidMarkers.Count -eq 1 -and
        $serviceSidMarkers[0] -match '^O46_SERVICE_SID=S-1-5-80-(?:[0-9]+-){4}[0-9]+$' -and
        $cngMarkers.Count -eq 1 -and $cngMarkers[0] -ceq 'O46_CNG_KEYS=NOT_CREATED' -and
        $tpmMarkers.Count -eq 1 -and $tpmMarkers[0] -ceq 'O46_TPM_NV=NOT_CREATED' -and
        $runtimeMarkers.Count -eq 1 -and $runtimeMarkers[0] -ceq 'O46_RUNTIME=NOT_ACTIVATED' -and
        $descriptorContractValid)
    if (-not $success) {
        $failure = if ($null -ne $journalFailureType) { $journalFailureType } elseif ($outputErrorCount -gt 0) { 'PowerShellErrorRecord' } else { 'EvidenceContractMismatch' }
        throw ('Integrated O-46 Journal preparation failed closed during Central Setup (' + $failure + '). The server is not reported ready.')
    }
    Write-SetupLog 'PASS: one Central Server Setup created or verified the protected O-46 Journal for the persisted InstallationId. CNG keys, TPM NV and O-46 Runtime remain deliberately uncreated/unactivated pending their separate hardware and authorization gates.'
}


function Set-O46BootstrapConfiguration([string] $ExpectedInstallationId) {
    $script:setupStage = 'persist protected O-46 bootstrap runtime configuration'
    $null = Assert-InstallationIdV7 $ExpectedInstallationId
    $networkRoot = Join-Path $env:ProgramData 'MD-Gsm\Network'
    $networkConfigPath = Join-Path $networkRoot 'api-network.json'
    if (-not (Test-Path -LiteralPath $networkConfigPath -PathType Leaf)) {
        throw 'O-46 bootstrap configuration cannot be written because the machine-local API network file is missing.'
    }

    $configuration = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
    if ($null -eq $configuration.PSObject.Properties['IdentityAccess'] -or $null -eq $configuration.IdentityAccess) {
        $identityAccess = [pscustomobject]@{}
        if ($null -eq $configuration.PSObject.Properties['IdentityAccess']) {
            $configuration | Add-Member -MemberType NoteProperty -Name IdentityAccess -Value $identityAccess
        } else {
            $configuration.IdentityAccess = $identityAccess
        }
    } else {
        $identityAccess = $configuration.IdentityAccess
    }

    if ($null -eq $identityAccess.PSObject.Properties['O46Bootstrap'] -or $null -eq $identityAccess.O46Bootstrap) {
        $bootstrap = [pscustomobject]@{}
        if ($null -eq $identityAccess.PSObject.Properties['O46Bootstrap']) {
            $identityAccess | Add-Member -MemberType NoteProperty -Name O46Bootstrap -Value $bootstrap
        } else {
            $identityAccess.O46Bootstrap = $bootstrap
        }
    } else {
        $bootstrap = $identityAccess.O46Bootstrap
    }

    $existingInstallationId = [string]$bootstrap.InstallationId
    if (-not [string]::IsNullOrWhiteSpace($existingInstallationId) -and $existingInstallationId -cne $ExpectedInstallationId) {
        throw 'The existing O-46 API configuration is bound to another InstallationId; Setup will not replace it.'
    }
    $bootstrap.InstallationId = $ExpectedInstallationId
    foreach ($flagName in @('EnablePipe', 'ShowWizard')) {
        $flagProperty = $bootstrap.PSObject.Properties[$flagName]
        if ($null -eq $flagProperty) {
            $bootstrap | Add-Member -MemberType NoteProperty -Name $flagName -Value $false
        } elseif ($flagProperty.Value -isnot [bool] -or [bool]$flagProperty.Value) {
            throw ('The existing O-46 ' + $flagName + ' setting is not the approved disabled state; Setup will not activate or silently override it.')
        }
    }

    $temporaryPath = $networkConfigPath + '.' + [Guid]::NewGuid().ToString('N') + '.tmp'
    try {
        $json = $configuration | ConvertTo-Json -Depth 16
        [System.IO.File]::WriteAllText($temporaryPath, $json, [System.Text.UTF8Encoding]::new($false))
        Move-Item -LiteralPath $temporaryPath -Destination $networkConfigPath -Force -ErrorAction Stop
    }
    finally {
        if (Test-Path -LiteralPath $temporaryPath -PathType Leaf) {
            Remove-Item -LiteralPath $temporaryPath -Force -ErrorAction SilentlyContinue
        }
    }

    $readback = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
    $bootstrapReadback = $readback.IdentityAccess.O46Bootstrap
    if ([string]$bootstrapReadback.InstallationId -cne $ExpectedInstallationId -or
        $bootstrapReadback.EnablePipe -isnot [bool] -or [bool]$bootstrapReadback.EnablePipe -or
        $bootstrapReadback.ShowWizard -isnot [bool] -or [bool]$bootstrapReadback.ShowWizard) {
        throw 'The machine-local O-46 bootstrap configuration did not pass exact readback with Pipe and Wizard disabled.'
    }

    $serviceSid = [System.Security.Principal.NTAccount]::new('NT SERVICE', $serviceName).Translate([System.Security.Principal.SecurityIdentifier])
    $acl = Get-Acl -LiteralPath $networkConfigPath
    $rules = @($acl.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]) |
        ForEach-Object { [System.Security.AccessControl.FileSystemAccessRule]$_ })
    if ($acl.AreAccessRulesProtected -or $rules.Count -ne 3) {
        throw 'The O-46 API configuration file does not inherit the exact protected Network-directory access boundary.'
    }

    $observed = @{}
    foreach ($rule in $rules) {
        if (-not $rule.IsInherited -or $rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow) {
            throw 'The O-46 API configuration file contains an explicit or denied access rule.'
        }
        $observed[$rule.IdentityReference.Value] = [int]$rule.FileSystemRights
    }
    if ($observed.Count -ne 3 -or
        -not $observed.ContainsKey('S-1-5-18') -or
        -not $observed.ContainsKey('S-1-5-32-544') -or
        -not $observed.ContainsKey($serviceSid.Value) -or
        $observed['S-1-5-18'] -ne [int][System.Security.AccessControl.FileSystemRights]::FullControl -or
        $observed['S-1-5-32-544'] -ne [int][System.Security.AccessControl.FileSystemRights]::FullControl) {
        throw 'The O-46 API configuration file ACL must be inherited from SYSTEM/Administrators/MDGsmApi Service-SID-only Network directory.'
    }
    $serviceRights = [System.Security.AccessControl.FileSystemRights]$observed[$serviceSid.Value]
    $requiredRead = [System.Security.AccessControl.FileSystemRights]::ReadAndExecute
    $forbiddenWrite = [System.Security.AccessControl.FileSystemRights]::WriteData -bor
        [System.Security.AccessControl.FileSystemRights]::AppendData -bor
        [System.Security.AccessControl.FileSystemRights]::WriteExtendedAttributes -bor
        [System.Security.AccessControl.FileSystemRights]::WriteAttributes -bor
        [System.Security.AccessControl.FileSystemRights]::Delete -bor
        [System.Security.AccessControl.FileSystemRights]::DeleteSubdirectoriesAndFiles -bor
        [System.Security.AccessControl.FileSystemRights]::ChangePermissions -bor
        [System.Security.AccessControl.FileSystemRights]::TakeOwnership
    if (($serviceRights -band $requiredRead) -ne $requiredRead -or ($serviceRights -band $forbiddenWrite) -ne 0) {
        throw 'The O-46 API service must have read-only access to the machine-local bootstrap configuration.'
    }
    Write-SetupLog 'PASS: machine-local O-46 InstallationId is bound to PostgreSQL; EnablePipe=false and ShowWizard=false; API Service SID is read-only.'
}

function ConvertTo-O46PowerShellLiteral([string] $Value) {
    return "'" + $Value.Replace("'", "''") + "'"
}

function Invoke-O46SystemCli([string] $Command, [string[]] $Arguments) {
    $script:setupStage = 'run O-46 security profile operation under LocalSystem'
    $taskRoot = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\O46\SystemTasks'
    New-Item -ItemType Directory -Path $taskRoot -Force | Out-Null
    $icacls = Join-Path $env:windir 'System32\icacls.exe'
    & $icacls $taskRoot '/inheritance:r' '/grant:r' '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw 'Could not restrict the O-46 LocalSystem task-result directory to SYSTEM and Administrators.'
    }

    $taskId = [Guid]::NewGuid().ToString('N')
    $taskName = 'MD-Gsm O46 Setup ' + $taskId
    $resultPath = Join-Path $taskRoot ($taskId + '.json')
    $powerShellPath = Join-Path $PSHOME 'powershell.exe'
    if (-not (Test-Path -LiteralPath $apiExe -PathType Leaf) -or -not (Test-Path -LiteralPath $powerShellPath -PathType Leaf)) {
        throw 'The O-46 LocalSystem task requires the packaged API executable and Windows PowerShell.'
    }

    $nativeArguments = [System.Collections.Generic.List[string]]::new()
    $nativeArguments.Add([System.IO.Path]::GetFullPath($apiExe))
    $nativeArguments.Add($Command)
    foreach ($argument in $Arguments) { $nativeArguments.Add([string]$argument) }
    $nativeInvocation = '& ' + (($nativeArguments | ForEach-Object {
        ConvertTo-O46PowerShellLiteral ([string]$_)
    }) -join ' ')
    $resultPathLiteral = ConvertTo-O46PowerShellLiteral $resultPath

    $taskScript = @'
$ErrorActionPreference = 'Stop'
try {
    $captured = @(__O46_NATIVE_INVOCATION__ 2>&1)
    $nativeExitCode = [int]$LASTEXITCODE
    $result = [ordered]@{
        ExitCode = $nativeExitCode
        Output = @($captured | ForEach-Object { [string]$_ })
        ErrorType = $null
    }
} catch {
    $result = [ordered]@{
        ExitCode = 9009
        Output = @()
        ErrorType = $_.Exception.GetType().Name
    }
}
[System.IO.File]::WriteAllText(
    __O46_RESULT_PATH__,
    ($result | ConvertTo-Json -Depth 4 -Compress),
    [System.Text.UTF8Encoding]::new($false))
exit [int]$result.ExitCode
'@
    $taskScript = $taskScript.Replace('__O46_NATIVE_INVOCATION__', $nativeInvocation).Replace('__O46_RESULT_PATH__', $resultPathLiteral)
    $encodedCommand = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($taskScript))
    $action = New-ScheduledTaskAction -Execute $powerShellPath -Argument ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand ' + $encodedCommand)
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 10)

    $registered = $false
    try {
        Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal -Settings $settings -Description 'One-time MD-Gsm O-46 machine security provisioning.' -Force | Out-Null
        $registered = $true
        Start-ScheduledTask -TaskName $taskName -ErrorAction Stop
        $deadline = [DateTime]::UtcNow.AddMinutes(5)
        while (-not (Test-Path -LiteralPath $resultPath -PathType Leaf) -and [DateTime]::UtcNow -lt $deadline) {
            Start-Sleep -Seconds 1
        }
        if (-not (Test-Path -LiteralPath $resultPath -PathType Leaf)) {
            $taskInfo = Get-ScheduledTaskInfo -TaskName $taskName -ErrorAction SilentlyContinue
            $taskResult = if ($null -eq $taskInfo) { 'unknown' } else { ('0x{0:X8}' -f [uint32]$taskInfo.LastTaskResult) }
            throw ('The O-46 LocalSystem task did not publish its result before timeout; Scheduler result=' + $taskResult + '.')
        }
        $result = Get-Content -LiteralPath $resultPath -Raw | ConvertFrom-Json
        if ([int]$result.ExitCode -ne 0) {
            $errorType = [string]$result.ErrorType
            if ([string]::IsNullOrWhiteSpace($errorType)) { $errorType = 'NativeProcessFailure' }
            throw ('The O-46 LocalSystem command failed (' + $errorType + ', exit ' + [int]$result.ExitCode + ').')
        }
        return [string[]]@($result.Output | ForEach-Object { [string]$_ })
    }
    finally {
        if ($registered) {
            $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
            if ($null -ne $task -and $task.State -eq 'Running') {
                Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
            }
            Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
        }
        if (Test-Path -LiteralPath $resultPath -PathType Leaf) {
            Remove-Item -LiteralPath $resultPath -Force -ErrorAction SilentlyContinue
        }
    }
}

function Invoke-O46SecurityProfilePhase([string] $ExpectedInstallationId, [string] $ExpectedSetupSid) {
    $script:setupStage = 'select or validate O-46 security profile automatically'
    $null = Assert-InstallationIdV7 $ExpectedInstallationId
    if ([string]::IsNullOrWhiteSpace($ExpectedSetupSid) -or $ExpectedSetupSid -notmatch '^S-1-[0-9-]+
    $state = Read-ServiceState
    $service = Get-ServiceRecord

    if (-not [bool]$state.ServiceExisted) {
        if ($null -ne $service) {
            $actualExe = Get-ConfiguredExecutable ([string]$service.PathName)
            if ($service.StartName -ne $serviceAccount -or
                -not [string]::Equals($actualExe, [System.IO.Path]::GetFullPath($apiExe), [System.StringComparison]::OrdinalIgnoreCase)) {
                throw "Rollback found an unexpected MDGsmApi service identity; refusing to remove or take over that service."
            }
            if ($service.State -ne 'Stopped') {
                Invoke-Sc @('stop', $serviceName)
                Wait-ServiceState 'Stopped' 30
            }
            Invoke-Sc @('delete', $serviceName)
            Wait-ServiceState 'Absent' 30
            Write-SetupLog 'Rollback removed MDGsmApi because no service existed before Setup.'
        }
    } else {
        $startup = Get-StartupArgument ([string]$state.StartMode)
        $priorPath = [string]$state.PathName
        if ($null -ne $service) {
            $priorExecutable = Get-ConfiguredExecutable $priorPath
            $currentExecutable = Get-ConfiguredExecutable ([string]$service.PathName)
            if ($service.StartName -ne [string]$state.StartName -or
                -not [string]::Equals($currentExecutable, $priorExecutable, [System.StringComparison]::OrdinalIgnoreCase)) {
                throw "Rollback found that the pre-existing MDGsmApi registration was replaced; refusing to reconfigure an unexpected service."
            }
        }
        if (-not $priorPath.StartsWith([string][char]34)) {
            $priorPath = [string][char]34 + $priorPath + [string][char]34
        }
        if ($null -eq $service) {
            Invoke-Sc @('create', $serviceName, 'binPath=', $priorPath, 'start=', $startup, 'obj=', $serviceAccount, 'DisplayName=', ('"' + [string]$state.DisplayName + '"'))
            Write-SetupLog 'Rollback restored the pre-existing MDGsmApi service registration.'
        } else {
            Invoke-Sc @('config', $serviceName, 'binPath=', $priorPath, 'start=', $startup, 'obj=', $serviceAccount, 'DisplayName=', ('"' + [string]$state.DisplayName + '"'))
        }
        Invoke-Sc @('sidtype', $serviceName, 'unrestricted')

        $service = Get-ServiceRecord
        if ([bool]$state.WasRunning) {
            if ($service.State -ne 'Running') {
                Invoke-Sc @('start', $serviceName)
                Wait-ServiceState 'Running' 40
            }
            Wait-ApiLiveness
            Write-SetupLog 'Rollback restored the pre-install Running state and loopback API health.'
        } else {
            if ($service.State -ne 'Stopped') {
                Invoke-Sc @('stop', $serviceName)
                Wait-ServiceState 'Stopped' 30
            }
            Write-SetupLog 'Rollback restored the pre-install Stopped state.'
        }
    }

    Remove-Item -LiteralPath $ServiceStatePath -Force -ErrorAction Stop
}

function Invoke-PreparePhase {
    if ([System.IO.File]::Exists($ServiceStatePath)) {
        $script:setupStage = 'recover prior interrupted setup state'
        Write-SetupLog 'A prior service-state record exists. Restoring it before capturing this setup attempt.'
        Restore-ServiceState
        Write-SetupLog 'Prior interrupted Setup state restored; a fresh pre-install snapshot will be captured.'
    }

    $script:setupStage = 'capture pre-install service state'
    Write-SetupLog 'Capturing MDGsmApi service identity and state before any Program Files replacement.'
    $service = Get-ServiceRecord
    $state = [ordered]@{
        SchemaVersion = 1
        ServiceExisted = ($null -ne $service)
        WasRunning = ($null -ne $service -and $service.State -eq 'Running')
        StartMode = if ($null -ne $service) { [string]$service.StartMode } else { 'Auto' }
        StartName = if ($null -ne $service) { [string]$service.StartName } else { $serviceAccount }
        PathName = if ($null -ne $service) { [string]$service.PathName } else { $quotedApiExe }
        DisplayName = if ($null -ne $service) { [string]$service.DisplayName } else { 'MD-Gsm API' }
    }

    if ($null -ne $service) {
        if ($service.StartName -ne $serviceAccount) {
            throw "An existing MDGsmApi registration uses an unapproved logon account; Setup will not take it over."
        }
        $actualExe = Get-ConfiguredExecutable ([string]$service.PathName)
        if (-not [string]::Equals($actualExe, [System.IO.Path]::GetFullPath($apiExe), [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "An existing MDGsmApi registration points to an unexpected executable; Setup will not take it over."
        }
        if ($service.StartMode -notin @('Auto', 'Manual', 'Disabled')) {
            throw "An existing MDGsmApi registration has an unsupported startup mode."
        }
    }
    Write-ServiceState $state

    # Legacy installations created before the marker existed are attested by
    # starting the already-registered service and requiring its own startup key
    # validation plus loopback health. Setup never probes the protected file.
    if ($null -ne $service -and -not (Test-KeyProvisionedMarker)) {
        $script:setupStage = 'attest existing key through the service identity'
        if ($service.State -ne 'Running') {
            Invoke-Sc @('start', $serviceName)
            Wait-ServiceState 'Running' 40
        }
        Wait-ApiLiveness
        Set-KeyProvisionedMarker
        Write-SetupLog 'Existing key was attested by the API service before repair; provisioning will remain disabled.'
    }

    $service = Get-ServiceRecord
    if ($null -ne $service -and $service.State -ne 'Stopped') {
        $script:setupStage = 'stop service before file replacement'
        Invoke-Sc @('stop', $serviceName)
        Wait-ServiceState 'Stopped' 30
    }
    Write-SetupLog 'Prepare phase completed; MDGsmApi is stopped before Inno Setup replaces Program Files files.'
}

function Remove-NetworkExposureAfterFailedInstall {
    # A failed first install or Repair must not leave a partially configured
    # remote endpoint. Remove firewall, trust publication and machine network config;
    # Production then refuses to start. Preserve non-exportable machine keys and DB data.
    try {
        Get-NetFirewallRule -Name 'MDGsmApiHttps5081' -ErrorAction SilentlyContinue |
            Remove-NetFirewallRule -ErrorAction SilentlyContinue
        Unregister-ScheduledTask -TaskName 'MD-Gsm API TLS Certificate Renewal' -Confirm:$false -ErrorAction SilentlyContinue

        $networkRoot = Join-Path $env:ProgramData 'MD-Gsm\Network'
        Remove-Item -LiteralPath (Join-Path $networkRoot 'api-network.json') -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath (Join-Path $networkRoot 'MD-Gsm-Client-Connection.mdgsm.json') -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath (Join-Path $env:PUBLIC 'Documents\MD-Gsm-Client-Connection.mdgsm.json') -Force -ErrorAction SilentlyContinue

        $machineStore = [System.Security.Cryptography.X509Certificates.X509Store]::new(
            [System.Security.Cryptography.X509Certificates.StoreName]::My,
            [System.Security.Cryptography.X509Certificates.StoreLocation]::LocalMachine)
        $rootStore = [System.Security.Cryptography.X509Certificates.X509Store]::new(
            [System.Security.Cryptography.X509Certificates.StoreName]::Root,
            [System.Security.Cryptography.X509Certificates.StoreLocation]::LocalMachine)
        $machineStoreOpened = $false
        $rootStoreOpened = $false
        try {
            $machineStore.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadOnly)
            $machineStoreOpened = $true
            $rootStore.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadWrite)
            $rootStoreOpened = $true
            $machineRoots = @($machineStore.Certificates |
                Where-Object { $_.Subject -eq 'CN=MD-Gsm Internal API Root CA' -and $_.HasPrivateKey })
            foreach ($machineRoot in $machineRoots) {
                $trusted = $rootStore.Certificates.Find(
                    [System.Security.Cryptography.X509Certificates.X509FindType]::FindByThumbprint,
                    $machineRoot.Thumbprint, $false)
                foreach ($certificate in $trusted) { $rootStore.Remove($certificate) }
            }
        } finally {
            if ($rootStoreOpened) { $rootStore.Close() }
            if ($machineStoreOpened) { $machineStore.Close() }
            $rootStore.Dispose()
            $machineStore.Dispose()
        }
        Write-SetupLog 'Failed-install/Repair rollback removed HTTPS firewall exposure, renewal task, client bundle, network config and public root trust. Non-exportable machine keys and PostgreSQL data were preserved.'
    } catch {
        Write-SetupLog ('WARNING: first-install network cleanup was incomplete: ' + $_.Exception.Message)
    }
}

function Invoke-DatabasePhase {
    $script:setupStage = 'provision embedded PostgreSQL 18.7 and API LOGIN'
    if ([string]::IsNullOrWhiteSpace($PostgreSqlArchivePath) -or
        -not (Test-Path -LiteralPath $PostgreSqlArchivePath -PathType Leaf)) {
        throw 'The bundled PostgreSQL binaries archive was not extracted; the target host must not download database dependencies.'
    }
    if ([string]::IsNullOrWhiteSpace($ProvisionerPath) -or
        -not (Test-Path -LiteralPath $ProvisionerPath -PathType Leaf)) {
        throw 'The embedded PostgreSQL provisioning script is missing from Setup temporary files.'
    }
    if ([string]::IsNullOrWhiteSpace($ProvisioningSqlDirectory) -or
        -not (Test-Path -LiteralPath $ProvisioningSqlDirectory -PathType Container)) {
        throw 'The bundled SQL provisioning directory is missing from Setup temporary files.'
    }

    Write-SetupLog 'Running offline PostgreSQL 18.7 provisioning from the archive embedded in the signed Setup package. No target-host download or application schema migration is performed.'
    $stdoutPath = Join-Path $env:TEMP ('MDGsm-Postgres-Provision-' + [Guid]::NewGuid().ToString('N') + '.out.log')
    $stderrPath = Join-Path $env:TEMP ('MDGsm-Postgres-Provision-' + [Guid]::NewGuid().ToString('N') + '.err.log')
    $powerShellPath = Join-Path $PSHOME 'powershell.exe'
    $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $ProvisionerPath +
        '" -InstallDirectory "' + $InstallDirectory +
        '" -PostgreSqlArchivePath "' + $PostgreSqlArchivePath +
        '" -ProvisioningSqlDirectory "' + $ProvisioningSqlDirectory + '"'
    $startInfo = @{
        FilePath = $powerShellPath
        ArgumentList = $arguments
        Wait = $true
        PassThru = $true
        NoNewWindow = $true
        RedirectStandardOutput = $stdoutPath
        RedirectStandardError = $stderrPath
    }
    try {
        $process = Start-Process @startInfo
        $exitCode = $process.ExitCode
    }
    finally {
        foreach ($logPath in @($stdoutPath, $stderrPath)) {
            if (Test-Path -LiteralPath $logPath -PathType Leaf) {
                foreach ($line in Get-Content -LiteralPath $logPath) {
                    Write-SetupLog ('PostgreSQL offline provisioner: ' + [string]$line)
                }
                Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue
            }
        }
    }
    if ($exitCode -ne 0) {
        throw "Offline PostgreSQL provisioning failed (exit $exitCode); API installation and startup remain blocked."
    }

    $statePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
    $connectionPath = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
    if (-not (Test-Path -LiteralPath $statePath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $connectionPath -PathType Leaf)) {
        throw 'PostgreSQL provisioning returned success without the protected installation state and API connection credential.'
    }
    $dbState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    $databaseInstallationId = [string]$dbState.InstallationId
    $null = Assert-InstallationIdV7 $databaseInstallationId
    Write-SetupLog ('PASS: stable RFC 9562 UUIDv7 InstallationId is persisted: ' + $databaseInstallationId)
    $dbService = Get-CimInstance Win32_Service -Filter "Name='MDGsmPostgreSQL18'" -ErrorAction SilentlyContinue
    if ($dbState.Status -ne 'ready' -or
        [int]$dbState.PostgreSqlMajor -ne 18 -or
        [string]$dbState.PostgreSqlFullVersion -ne '18.7' -or
        $null -eq $dbService -or $dbService.State -ne 'Running' -or
        -not [string]::Equals(([string]$dbService.StartName).Trim(), 'NT AUTHORITY\LocalService', [StringComparison]::OrdinalIgnoreCase)) {
        throw 'The PostgreSQL provisioning postconditions did not prove a running 18.7 LocalService cluster and ready API LOGIN.'
    }
    Write-SetupLog 'PASS: offline PostgreSQL archive, managed Windows service, cluster state and protected API LOGIN are ready.'
}

function Invoke-InstallPhase {
    $state = Read-ServiceState
    $serviceExistedAtStart = [bool]$state.ServiceExisted

    try {
        $script:setupStage = 'validate installation and elevation'
        Write-SetupLog 'Validating API executable and elevated setup identity.'
        if (-not (Test-Path -LiteralPath $apiExe -PathType Leaf)) {
            throw "The API executable was not found under the selected Program Files installation."
        }
        $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
        if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
            throw "The MD-Gsm service installer must run elevated."
        }

        $script:setupStage = 'create or configure Windows service'
        $existingService = Get-ServiceRecord
        if ($serviceExistedAtStart) {
            if ($null -eq $existingService) {
                throw "The pre-existing MDGsmApi registration disappeared between Prepare and Install."
            }
            if ($existingService.State -ne 'Stopped') {
                throw "MDGsmApi was not stopped by the Prepare phase before file replacement."
            }
            Invoke-Sc @('config', $serviceName, 'binPath=', $quotedApiExe, 'start=', 'auto', 'obj=', $serviceAccount, 'DisplayName=', '"MD-Gsm API"')
        } else {
            if ($null -ne $existingService) {
                throw "An unexpected MDGsmApi service appeared after the Prepare phase."
            }
            Invoke-Sc @('create', $serviceName, 'binPath=', $quotedApiExe, 'start=', 'auto', 'obj=', $serviceAccount, 'DisplayName=', '"MD-Gsm API"')
        }

        $script:setupStage = 'configure service SID and recovery policy'
        Write-SetupLog 'Configuring service SID, description, and recovery actions.'
        Invoke-Sc @('sidtype', $serviceName, 'unrestricted')
        Invoke-Sc @('description', $serviceName, 'MD-Gsm local API. Runs as LocalService with a dedicated service SID.')
        Invoke-Sc @('failure', $serviceName, 'reset=', '86400', 'actions=', 'restart/5000/restart/15000/restart/60000')

        $script:setupStage = 'provision or preserve DPAPI key'
        if (-not (Test-KeyProvisionedMarker)) {
            if ($serviceExistedAtStart) {
                throw "An existing installation did not attest its protected key during Prepare; refusing to provision or replace it."
            }
            Write-SetupLog 'No trusted key-provisioned marker exists on first installation; invoking one-time provisioning.'
            $provisionOutput = & $apiExe '--provision-persons-workflow-key' $keyFile $serviceName 2>&1
            $provisionExitCode = $LASTEXITCODE
            foreach ($line in @($provisionOutput)) {
                Write-SetupLog ('Provisioning output: ' + [string]$line)
            }
            Write-SetupLog ('Provisioning exit code: ' + $provisionExitCode)
            if ($provisionExitCode -ne 0) {
                throw "One-time DPAPI key provisioning failed; the key was not replaced."
            }
            # Set the marker immediately after FileMode.CreateNew provisioning succeeds.
            # If startup later fails, a retry must validate the existing key, never replace it.
            Set-KeyProvisionedMarker
        } else {
            Write-SetupLog 'Existing DPAPI key-provisioned marker found; one-time provisioning skipped. The service will validate the protected blob and DACL at startup.'
        }

        $script:setupStage = 'register Windows Application Event Log source'
        $eventSource = 'MDGsm.Api'
        Write-SetupLog ("Ensuring Application Event Log source exists: " + $eventSource)
        if ([System.Diagnostics.EventLog]::SourceExists($eventSource)) {
            $eventLogName = [System.Diagnostics.EventLog]::LogNameFromSourceName($eventSource, '.')
            if ($eventLogName -ne 'Application') {
                throw "The MDGsm.Api event source is already registered to an unexpected Windows Event Log."
            }
            Write-SetupLog 'Application Event Log source already exists.'
        } else {
            # Setup is elevated; never ask the LocalService runtime identity to
            # create machine-wide Event Log registry entries.
            [System.Diagnostics.EventLog]::CreateEventSource($eventSource, 'Application')
            Write-SetupLog 'Application Event Log source was created by elevated Setup.'
        }

        $script:setupStage = 'verify pre-provisioned PostgreSQL and API LOGIN'
        $databaseStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
        $databaseConnectionPath = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
        if (-not (Test-Path -LiteralPath $databaseStatePath -PathType Leaf) -or
            -not (Test-Path -LiteralPath $databaseConnectionPath -PathType Leaf)) {
            throw 'The offline PostgreSQL Database phase did not leave its protected ready state; API service start is blocked.'
        }
        $databaseState = Get-Content -LiteralPath $databaseStatePath -Raw | ConvertFrom-Json
        $installationIdText = [string]$databaseState.InstallationId
        $null = Assert-InstallationIdV7 $installationIdText
        $postgresService = Get-CimInstance Win32_Service -Filter "Name='MDGsmPostgreSQL18'" -ErrorAction SilentlyContinue
        if ($databaseState.Status -ne 'ready' -or
            [string]$databaseState.PostgreSqlFullVersion -ne '18.7' -or
            $null -eq $postgresService -or $postgresService.State -ne 'Running' -or
            -not [string]::Equals(([string]$postgresService.StartName).Trim(), 'NT AUTHORITY\LocalService', [StringComparison]::OrdinalIgnoreCase)) {
            throw 'The Database phase did not prove the expected ready PostgreSQL 18.7 service and API LOGIN.'
        }
        Write-SetupLog 'PASS: offline PostgreSQL 18.7 and API LOGIN preconditions verified before API startup.'

        $script:setupStage = 'discover private network and provision API HTTPS'
        $networkScriptPath = Join-Path $InstallDirectory 'Configure-MDGsmNetwork.ps1'
        if (-not (Test-Path -LiteralPath $networkScriptPath -PathType Leaf)) {
            throw 'The central HTTPS network configuration script is missing from the installation package.'
        }
        Write-SetupLog 'Automatically inspecting Windows network profiles, selecting the lowest-metric private network, provisioning a machine-local TLS certificate and scoping Windows Firewall. Public profiles and ambiguous interfaces remain loopback-only.'
        $networkStdout = Join-Path $env:TEMP ('MDGsm-Network-Provision-' + [Guid]::NewGuid().ToString('N') + '.out.log')
        $networkStderr = Join-Path $env:TEMP ('MDGsm-Network-Provision-' + [Guid]::NewGuid().ToString('N') + '.err.log')
        # Resolve the inbox Windows PowerShell executable in this scope.
        # $powerShellPath inside Invoke-DatabasePhase is function-local and must
        # not be referenced here; an unset variable made Start-Process fail.
        $networkPowerShellPath = Join-Path $PSHOME 'powershell.exe'
        if (-not (Test-Path -LiteralPath $networkPowerShellPath -PathType Leaf)) {
            throw 'The Windows PowerShell executable required for network provisioning was not found.'
        }
        $networkArguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' +
            $networkScriptPath + '" -InstallDirectory "' + $InstallDirectory + '"'
        $networkStart = @{
            FilePath = $networkPowerShellPath
            ArgumentList = $networkArguments
            Wait = $true
            PassThru = $true
            NoNewWindow = $true
            RedirectStandardOutput = $networkStdout
            RedirectStandardError = $networkStderr
        }
        $networkOutput = [System.Collections.Generic.List[string]]::new()
        try {
            $networkProcess = Start-Process @networkStart
            $networkExitCode = $networkProcess.ExitCode
        }
        finally {
            foreach ($networkLog in @($networkStdout, $networkStderr)) {
                if (Test-Path -LiteralPath $networkLog -PathType Leaf) {
                    foreach ($line in Get-Content -LiteralPath $networkLog) {
                        $networkOutput.Add([string]$line)
                    }
                    Remove-Item -LiteralPath $networkLog -Force -ErrorAction SilentlyContinue
                }
            }
        }
        $insideNetworkFatal = $false
        foreach ($line in $networkOutput) {
            $text = [string]$line
            if ($text -eq 'NETWORK_SCRIPT_FATAL_BEGIN') {
                $insideNetworkFatal = $true
                Write-SetupLog 'Network provisioner emitted a structured fatal diagnostic:'
                continue
            } elseif ($text -eq 'NETWORK_SCRIPT_FATAL_END') {
                $insideNetworkFatal = $false
                Write-SetupLog 'Network provisioner structured fatal diagnostic ended.'
                continue
            } elseif ($insideNetworkFatal) {
                Write-SetupLog ('Network provisioner FATAL: ' + $text)
                continue
            } elseif ($text -match '^MDGSM_CLIENT_CONNECTION_BUNDLE=') {
                Write-SetupLog ('Client connection bundle created: ' + ($text -replace '^MDGSM_CLIENT_CONNECTION_BUNDLE=', ''))
            } elseif ($text -match '^MDGSM_REMOTE_API_URL=') {
                Write-SetupLog ('API network endpoint: ' + ($text -replace '^MDGSM_REMOTE_API_URL=', ''))
            } else {
                Write-SetupLog ('Network provisioner: ' + $text)
            }
        }
        if ($networkExitCode -ne 0) {
            $networkSetupLog = Join-Path $env:ProgramData 'MD-Gsm\Network\network-setup.log'
            if (Test-Path -LiteralPath $networkSetupLog -PathType Leaf) {
                Write-SetupLog 'Network provisioner persistent diagnostic log (tail):'
                foreach ($line in Get-Content -LiteralPath $networkSetupLog -Tail 100) {
                    Write-SetupLog ('Network setup log: ' + [string]$line)
                }
            }
            throw "Central API HTTPS network provisioning failed (exit $networkExitCode); the service will not be started."
        }

        $script:setupStage = 'initialize protected Central Setup lifecycle state'
        $setupSid = [string]$databaseState.ProvisioningAdminSid
        $currentSetupSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        if ([string]::IsNullOrWhiteSpace($setupSid) -or $setupSid -cne $currentSetupSid) {
            throw 'The original PostgreSQL Setup administrator SID does not match the current elevated installer identity.'
        }

        Write-SetupLog ('Initializing or verifying the immutable first-run Setup state for InstallationId ' + $installationIdText)
        $setupStateOutput = @(& $apiExe '--initialize-central-setup-state' $installationIdText $setupSid 2>&1)
        $setupStateExitCode = $LASTEXITCODE
        $setupStateLines = @()
        foreach ($setupLine in $setupStateOutput) {
            $setupStateLines += [string]$setupLine
        }

        $setupStateMarkers = @()
        $setupInstallationMarkers = @()
        foreach ($line in $setupStateLines) {
            if ($line.StartsWith('O46_SETUP_STATE=CREATED', [StringComparison]::Ordinal) -or
                $line.StartsWith('O46_SETUP_STATE=ALREADY_EXACT', [StringComparison]::Ordinal)) {
                $setupStateMarkers += $line
                Write-SetupLog ('Central Setup lifecycle evidence: ' + $line)
            }
            if ($line -ceq ('O46_INSTALLATION_ID=' + $installationIdText)) {
                $setupInstallationMarkers += $line
                Write-SetupLog ('Central Setup lifecycle evidence: ' + $line)
            }
        }
        if ($setupStateExitCode -ne 0 -or
            $setupStateMarkers.Count -ne 1 -or
            $setupInstallationMarkers.Count -ne 1) {
            throw 'The protected Central Setup lifecycle state was not initialized or exact-readback verified; API service startup is blocked.'
        }

        Set-O46BootstrapConfiguration $installationIdText

        $script:setupStage = 'validate service account and start service'
        $service = Get-ServiceRecord
        if ($service.StartName -ne $serviceAccount) {
            throw "MDGsmApi is not configured to run as the approved LocalService account."
        }
        Write-SetupLog 'Requesting MDGsmApi start through Service Control Manager.'
        Invoke-Sc @('start', $serviceName)
        Wait-ServiceState 'Running' 40

        $script:setupStage = 'verify loopback API liveness'
        Wait-ApiLiveness
        $script:setupStage = 'verify actual PostgreSQL runtime readiness'
        Wait-ApiReadiness

        # The Journal is prepared inside this same Central Server Setup only
        # after the persisted InstallationId, exact PostgreSQL state, service
        # identity, HTTPS and API readiness have all been verified.
        Invoke-O46JournalDirectoryPhase $installationIdText
        Invoke-O46SecurityProfilePhase $installationIdText $setupSid

        Write-SetupLog 'Central Server Setup completed its PostgreSQL/API/HTTPS foundation, protected Journal directory and automatic O-46 security profile provisioning/validation phase.'
        Write-SetupLog 'O-46 security profile is persisted. Owner Bootstrap Pipe, Wizard and Runtime remain NOT_ACTIVATED; Pipe and Wizard remain disabled pending the separate authorization and release gates.'
        Remove-Item -LiteralPath $ServiceStatePath -Force -ErrorAction Stop
        Write-Host 'MD-Gsm API service is running as LocalService with the MDGsmApi service SID.'
        Write-Host 'The DPAPI key remains under the separate Program Files MD-Gsm-Data key root; Setup did not read the protected key file.'
    } catch {
        $originalFailure = $_
        Write-SetupLog ("FATAL: " + $originalFailure.Exception.ToString())
        Write-SetupLog ("FATAL category: " + [string]$originalFailure.CategoryInfo)
        Write-SetupLog ("FATAL script stack: " + [string]$originalFailure.ScriptStackTrace)
        Remove-NetworkExposureAfterFailedInstall
        try {
            $script:setupStage = 'restore pre-install service state'
            Restore-ServiceState
        } catch {
            Write-SetupLog ("Rollback failed; original installation error is preserved. Rollback error: " + $_.Exception.ToString())
        }
        throw
    }
}

try {
    switch ($Phase) {
        'Database' {
            try {
                Invoke-DatabasePhase
                exit 0
            } catch {
                Write-SetupLog ("DATABASE FATAL: " + $_.Exception.ToString())
                throw
            }
        }
        'Prepare' {
            try {
                Invoke-PreparePhase
                exit 0
            } catch {
                Write-SetupLog ("PREPARE FATAL: " + $_.Exception.ToString())
                throw
            }
        }
        'Restore' {
            try {
                $script:setupStage = 'restore service after interrupted Setup'
                Restore-ServiceState
                Write-SetupLog 'Setup interruption rollback completed.'
                exit 0
            } catch {
                Write-SetupLog ("RESTORE FATAL: " + $_.Exception.ToString())
                throw
            }
        }
        'Install' {
            Invoke-InstallPhase
        }
    }
} catch {
    throw
}
) {
        throw 'The persisted original Setup SID is malformed; O-46 security provisioning is blocked.'
    }

    $serviceSid = [System.Security.Principal.NTAccount]::new('NT SERVICE', $serviceName).Translate([System.Security.Principal.SecurityIdentifier])
    $installationGuid = [Guid]::ParseExact($ExpectedInstallationId, 'D')
    $journalDirectory = Join-Path $env:ProgramData ('MD-Gsm\IdentityAccess\O46\Journal\' + $installationGuid.ToString('N'))
    $profilePath = Join-Path $journalDirectory 'security-profile.o46'
    $existingProfile = Test-Path -LiteralPath $profilePath
    if ($existingProfile -and -not (Test-Path -LiteralPath $profilePath -PathType Leaf)) {
        throw 'The existing O-46 security profile path is not a regular file; refusing automatic replacement.'
    }

    if ($existingProfile) {
        Write-SetupLog 'An immutable O-46 security profile already exists; Repair/Update validates it without reselecting or replacing keys.'
    } else {
        $tpmState = $null
        try {
            $tpmRecords = @(Get-Tpm -ErrorAction Stop)
            if ($tpmRecords.Count -ne 1 -or $null -eq $tpmRecords[0].PSObject.Properties['TpmPresent'] -or $null -eq $tpmRecords[0].PSObject.Properties['TpmReady']) {
                throw 'Windows Get-Tpm did not return one complete TPM presence/readiness record.'
            }
            $tpmState = $tpmRecords[0]
        } catch {
            throw ('TPM capability detection failed; Setup cannot safely choose a security profile. ' + $_.Exception.GetType().Name)
        }

        $useHardware = $false
        $selectionReason = ''
        if (-not [bool]$tpmState.TpmPresent) {
            $selectionReason = 'No TPM is present; selecting the explicitly rollbackable Software KSP profile.'
        } elseif (-not [bool]$tpmState.TpmReady) {
            $selectionReason = 'TPM is present but not ready; selecting the explicitly rollbackable Software KSP profile.'
        } else {
            $tpmRecords = @(Get-CimInstance -Namespace 'root/CIMV2/Security/MicrosoftTpm' -ClassName 'Win32_Tpm' -ErrorAction Stop)
            if ($tpmRecords.Count -ne 1 -or $null -eq $tpmRecords[0].PSObject.Properties['SpecVersion']) {
                throw 'A present and ready TPM could not be uniquely identified as TPM 2.0; Setup will not silently downgrade.'
            }
            $specVersion = [string]$tpmRecords[0].SpecVersion
            if ([string]::IsNullOrWhiteSpace($specVersion)) {
                throw 'The present TPM returned no specification version; Setup cannot safely select a security profile.'
            }
            if ($specVersion -match '^\s*2\.0(?:\s*[,;]|\s*$)') {
                $useHardware = $true
                $selectionReason = 'A ready TPM 2.0 is present; selecting PCP/CNG hardware-backed provisioning.'
            } else {
                $selectionReason = ('TPM specification is not 2.0 (' + $specVersion + '); selecting rollbackable Software KSP.')
            }
        }

        Write-SetupLog $selectionReason
        $candidateProfileKind = if ($useHardware) { 'HARDWARE_PCP_TPM' } else { 'SOFTWARE_KSP_ROLLBACKABLE' }
        $selectionOutput = @(Invoke-O46SystemCli '--select-o46-security-profile' @(
            $ExpectedInstallationId, $serviceSid.Value, $candidateProfileKind))
        $selectedProfileMarkers = @($selectionOutput | Where-Object {
            $_ -ceq 'O46_SECURITY_PROFILE=SOFTWARE_KSP_ROLLBACKABLE' -or
            $_ -ceq 'O46_SECURITY_PROFILE=HARDWARE_PCP_TPM'
        })
        $selectionInstallationMarkers = @($selectionOutput | Where-Object {
            $_ -ceq ('O46_INSTALLATION_ID=' + $ExpectedInstallationId)
        })
        if ($selectedProfileMarkers.Count -ne 1 -or $selectionInstallationMarkers.Count -ne 1) {
            throw 'The immutable O-46 profile choice could not be created or exact-readback validated.'
        }

        # The durable LocalSystem-owned choice is authoritative. If an earlier
        # interrupted attempt selected Hardware PCP/TPM, a later TPM probe that
        # reports unavailable must not silently downgrade that installation.
        $useHardware = $selectedProfileMarkers[0] -ceq 'O46_SECURITY_PROFILE=HARDWARE_PCP_TPM'
        Write-SetupLog ('Immutable provider choice committed: ' + $selectedProfileMarkers[0] +
            '. Setup retries keep this selection even if TPM readiness changes.')

        if ($useHardware) {
            $provisionOutput = @(Invoke-O46SystemCli '--provision-o46-tpm' @($ExpectedInstallationId, $ExpectedSetupSid))
            $expectedProvisionMarker = 'O46_SECURITY_PROFILE=HARDWARE_PCP_TPM'
        } else {
            $provisionOutput = @(Invoke-O46SystemCli '--provision-o46-software-security-profile' @($ExpectedInstallationId, $serviceSid.Value))
            $expectedProvisionMarker = 'O46_SECURITY_PROFILE=SOFTWARE_KSP_ROLLBACKABLE'
        }
        $profileMarkers = @($provisionOutput | Where-Object { $_ -match '^O46_SECURITY_PROFILE=' })
        $installationMarkers = @($provisionOutput | Where-Object { $_ -ceq ('O46_INSTALLATION_ID=' + $ExpectedInstallationId) })
        if ($profileMarkers.Count -ne 1 -or $profileMarkers[0] -cne $expectedProvisionMarker -or $installationMarkers.Count -ne 1) {
            throw 'O-46 security provisioning did not return the exact selected profile and InstallationId evidence.'
        }
    }

    $validationOutput = @(Invoke-O46SystemCli '--validate-o46-security-profile' @($ExpectedInstallationId, $serviceSid.Value))
    $validatedProfileMarkers = @($validationOutput | Where-Object {
        $_ -ceq 'O46_SECURITY_PROFILE=SoftwareKsp' -or $_ -ceq 'O46_SECURITY_PROFILE=HardwarePcpTpm'
    })
    $validationInstallationMarkers = @($validationOutput | Where-Object { $_ -ceq ('O46_INSTALLATION_ID=' + $ExpectedInstallationId) })
    if ($validatedProfileMarkers.Count -ne 1 -or $validationInstallationMarkers.Count -ne 1 -or
        -not (Test-Path -LiteralPath $profilePath -PathType Leaf)) {
        throw 'O-46 security profile exact readback failed; Central Server Setup cannot report a ready profile.'
    }

    if ($validatedProfileMarkers[0] -ceq 'O46_SECURITY_PROFILE=SoftwareKsp') {
        Write-SetupLog 'PASS: immutable Software KSP profile is provisioned and exact-readback validated; assurance is software-protected and rollbackable, not TPM anti-rollback.'
    } else {
        Write-SetupLog 'PASS: immutable PCP/TPM profile is provisioned and exact-readback validated. Physical TPM runtime proof remains a separate acceptance gate.'
    }
}

function Restore-ServiceState {
    $state = Read-ServiceState
    $service = Get-ServiceRecord

    if (-not [bool]$state.ServiceExisted) {
        if ($null -ne $service) {
            $actualExe = Get-ConfiguredExecutable ([string]$service.PathName)
            if ($service.StartName -ne $serviceAccount -or
                -not [string]::Equals($actualExe, [System.IO.Path]::GetFullPath($apiExe), [System.StringComparison]::OrdinalIgnoreCase)) {
                throw "Rollback found an unexpected MDGsmApi service identity; refusing to remove or take over that service."
            }
            if ($service.State -ne 'Stopped') {
                Invoke-Sc @('stop', $serviceName)
                Wait-ServiceState 'Stopped' 30
            }
            Invoke-Sc @('delete', $serviceName)
            Wait-ServiceState 'Absent' 30
            Write-SetupLog 'Rollback removed MDGsmApi because no service existed before Setup.'
        }
    } else {
        $startup = Get-StartupArgument ([string]$state.StartMode)
        $priorPath = [string]$state.PathName
        if ($null -ne $service) {
            $priorExecutable = Get-ConfiguredExecutable $priorPath
            $currentExecutable = Get-ConfiguredExecutable ([string]$service.PathName)
            if ($service.StartName -ne [string]$state.StartName -or
                -not [string]::Equals($currentExecutable, $priorExecutable, [System.StringComparison]::OrdinalIgnoreCase)) {
                throw "Rollback found that the pre-existing MDGsmApi registration was replaced; refusing to reconfigure an unexpected service."
            }
        }
        if (-not $priorPath.StartsWith([string][char]34)) {
            $priorPath = [string][char]34 + $priorPath + [string][char]34
        }
        if ($null -eq $service) {
            Invoke-Sc @('create', $serviceName, 'binPath=', $priorPath, 'start=', $startup, 'obj=', $serviceAccount, 'DisplayName=', ('"' + [string]$state.DisplayName + '"'))
            Write-SetupLog 'Rollback restored the pre-existing MDGsmApi service registration.'
        } else {
            Invoke-Sc @('config', $serviceName, 'binPath=', $priorPath, 'start=', $startup, 'obj=', $serviceAccount, 'DisplayName=', ('"' + [string]$state.DisplayName + '"'))
        }
        Invoke-Sc @('sidtype', $serviceName, 'unrestricted')

        $service = Get-ServiceRecord
        if ([bool]$state.WasRunning) {
            if ($service.State -ne 'Running') {
                Invoke-Sc @('start', $serviceName)
                Wait-ServiceState 'Running' 40
            }
            Wait-ApiLiveness
            Write-SetupLog 'Rollback restored the pre-install Running state and loopback API health.'
        } else {
            if ($service.State -ne 'Stopped') {
                Invoke-Sc @('stop', $serviceName)
                Wait-ServiceState 'Stopped' 30
            }
            Write-SetupLog 'Rollback restored the pre-install Stopped state.'
        }
    }

    Remove-Item -LiteralPath $ServiceStatePath -Force -ErrorAction Stop
}

function Invoke-PreparePhase {
    if ([System.IO.File]::Exists($ServiceStatePath)) {
        $script:setupStage = 'recover prior interrupted setup state'
        Write-SetupLog 'A prior service-state record exists. Restoring it before capturing this setup attempt.'
        Restore-ServiceState
        Write-SetupLog 'Prior interrupted Setup state restored; a fresh pre-install snapshot will be captured.'
    }

    $script:setupStage = 'capture pre-install service state'
    Write-SetupLog 'Capturing MDGsmApi service identity and state before any Program Files replacement.'
    $service = Get-ServiceRecord
    $state = [ordered]@{
        SchemaVersion = 1
        ServiceExisted = ($null -ne $service)
        WasRunning = ($null -ne $service -and $service.State -eq 'Running')
        StartMode = if ($null -ne $service) { [string]$service.StartMode } else { 'Auto' }
        StartName = if ($null -ne $service) { [string]$service.StartName } else { $serviceAccount }
        PathName = if ($null -ne $service) { [string]$service.PathName } else { $quotedApiExe }
        DisplayName = if ($null -ne $service) { [string]$service.DisplayName } else { 'MD-Gsm API' }
    }

    if ($null -ne $service) {
        if ($service.StartName -ne $serviceAccount) {
            throw "An existing MDGsmApi registration uses an unapproved logon account; Setup will not take it over."
        }
        $actualExe = Get-ConfiguredExecutable ([string]$service.PathName)
        if (-not [string]::Equals($actualExe, [System.IO.Path]::GetFullPath($apiExe), [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "An existing MDGsmApi registration points to an unexpected executable; Setup will not take it over."
        }
        if ($service.StartMode -notin @('Auto', 'Manual', 'Disabled')) {
            throw "An existing MDGsmApi registration has an unsupported startup mode."
        }
    }
    Write-ServiceState $state

    # Legacy installations created before the marker existed are attested by
    # starting the already-registered service and requiring its own startup key
    # validation plus loopback health. Setup never probes the protected file.
    if ($null -ne $service -and -not (Test-KeyProvisionedMarker)) {
        $script:setupStage = 'attest existing key through the service identity'
        if ($service.State -ne 'Running') {
            Invoke-Sc @('start', $serviceName)
            Wait-ServiceState 'Running' 40
        }
        Wait-ApiLiveness
        Set-KeyProvisionedMarker
        Write-SetupLog 'Existing key was attested by the API service before repair; provisioning will remain disabled.'
    }

    $service = Get-ServiceRecord
    if ($null -ne $service -and $service.State -ne 'Stopped') {
        $script:setupStage = 'stop service before file replacement'
        Invoke-Sc @('stop', $serviceName)
        Wait-ServiceState 'Stopped' 30
    }
    Write-SetupLog 'Prepare phase completed; MDGsmApi is stopped before Inno Setup replaces Program Files files.'
}

function Remove-NetworkExposureAfterFailedInstall {
    # A failed first install or Repair must not leave a partially configured
    # remote endpoint. Remove firewall, trust publication and machine network config;
    # Production then refuses to start. Preserve non-exportable machine keys and DB data.
    try {
        Get-NetFirewallRule -Name 'MDGsmApiHttps5081' -ErrorAction SilentlyContinue |
            Remove-NetFirewallRule -ErrorAction SilentlyContinue
        Unregister-ScheduledTask -TaskName 'MD-Gsm API TLS Certificate Renewal' -Confirm:$false -ErrorAction SilentlyContinue

        $networkRoot = Join-Path $env:ProgramData 'MD-Gsm\Network'
        Remove-Item -LiteralPath (Join-Path $networkRoot 'api-network.json') -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath (Join-Path $networkRoot 'MD-Gsm-Client-Connection.mdgsm.json') -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath (Join-Path $env:PUBLIC 'Documents\MD-Gsm-Client-Connection.mdgsm.json') -Force -ErrorAction SilentlyContinue

        $machineStore = [System.Security.Cryptography.X509Certificates.X509Store]::new(
            [System.Security.Cryptography.X509Certificates.StoreName]::My,
            [System.Security.Cryptography.X509Certificates.StoreLocation]::LocalMachine)
        $rootStore = [System.Security.Cryptography.X509Certificates.X509Store]::new(
            [System.Security.Cryptography.X509Certificates.StoreName]::Root,
            [System.Security.Cryptography.X509Certificates.StoreLocation]::LocalMachine)
        $machineStoreOpened = $false
        $rootStoreOpened = $false
        try {
            $machineStore.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadOnly)
            $machineStoreOpened = $true
            $rootStore.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadWrite)
            $rootStoreOpened = $true
            $machineRoots = @($machineStore.Certificates |
                Where-Object { $_.Subject -eq 'CN=MD-Gsm Internal API Root CA' -and $_.HasPrivateKey })
            foreach ($machineRoot in $machineRoots) {
                $trusted = $rootStore.Certificates.Find(
                    [System.Security.Cryptography.X509Certificates.X509FindType]::FindByThumbprint,
                    $machineRoot.Thumbprint, $false)
                foreach ($certificate in $trusted) { $rootStore.Remove($certificate) }
            }
        } finally {
            if ($rootStoreOpened) { $rootStore.Close() }
            if ($machineStoreOpened) { $machineStore.Close() }
            $rootStore.Dispose()
            $machineStore.Dispose()
        }
        Write-SetupLog 'Failed-install/Repair rollback removed HTTPS firewall exposure, renewal task, client bundle, network config and public root trust. Non-exportable machine keys and PostgreSQL data were preserved.'
    } catch {
        Write-SetupLog ('WARNING: first-install network cleanup was incomplete: ' + $_.Exception.Message)
    }
}

function Invoke-DatabasePhase {
    $script:setupStage = 'provision embedded PostgreSQL 18.7 and API LOGIN'
    if ([string]::IsNullOrWhiteSpace($PostgreSqlArchivePath) -or
        -not (Test-Path -LiteralPath $PostgreSqlArchivePath -PathType Leaf)) {
        throw 'The bundled PostgreSQL binaries archive was not extracted; the target host must not download database dependencies.'
    }
    if ([string]::IsNullOrWhiteSpace($ProvisionerPath) -or
        -not (Test-Path -LiteralPath $ProvisionerPath -PathType Leaf)) {
        throw 'The embedded PostgreSQL provisioning script is missing from Setup temporary files.'
    }
    if ([string]::IsNullOrWhiteSpace($ProvisioningSqlDirectory) -or
        -not (Test-Path -LiteralPath $ProvisioningSqlDirectory -PathType Container)) {
        throw 'The bundled SQL provisioning directory is missing from Setup temporary files.'
    }

    Write-SetupLog 'Running offline PostgreSQL 18.7 provisioning from the archive embedded in the signed Setup package. No target-host download or application schema migration is performed.'
    $stdoutPath = Join-Path $env:TEMP ('MDGsm-Postgres-Provision-' + [Guid]::NewGuid().ToString('N') + '.out.log')
    $stderrPath = Join-Path $env:TEMP ('MDGsm-Postgres-Provision-' + [Guid]::NewGuid().ToString('N') + '.err.log')
    $powerShellPath = Join-Path $PSHOME 'powershell.exe'
    $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $ProvisionerPath +
        '" -InstallDirectory "' + $InstallDirectory +
        '" -PostgreSqlArchivePath "' + $PostgreSqlArchivePath +
        '" -ProvisioningSqlDirectory "' + $ProvisioningSqlDirectory + '"'
    $startInfo = @{
        FilePath = $powerShellPath
        ArgumentList = $arguments
        Wait = $true
        PassThru = $true
        NoNewWindow = $true
        RedirectStandardOutput = $stdoutPath
        RedirectStandardError = $stderrPath
    }
    try {
        $process = Start-Process @startInfo
        $exitCode = $process.ExitCode
    }
    finally {
        foreach ($logPath in @($stdoutPath, $stderrPath)) {
            if (Test-Path -LiteralPath $logPath -PathType Leaf) {
                foreach ($line in Get-Content -LiteralPath $logPath) {
                    Write-SetupLog ('PostgreSQL offline provisioner: ' + [string]$line)
                }
                Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue
            }
        }
    }
    if ($exitCode -ne 0) {
        throw "Offline PostgreSQL provisioning failed (exit $exitCode); API installation and startup remain blocked."
    }

    $statePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
    $connectionPath = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
    if (-not (Test-Path -LiteralPath $statePath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $connectionPath -PathType Leaf)) {
        throw 'PostgreSQL provisioning returned success without the protected installation state and API connection credential.'
    }
    $dbState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    $databaseInstallationId = [string]$dbState.InstallationId
    $null = Assert-InstallationIdV7 $databaseInstallationId
    Write-SetupLog ('PASS: stable RFC 9562 UUIDv7 InstallationId is persisted: ' + $databaseInstallationId)
    $dbService = Get-CimInstance Win32_Service -Filter "Name='MDGsmPostgreSQL18'" -ErrorAction SilentlyContinue
    if ($dbState.Status -ne 'ready' -or
        [int]$dbState.PostgreSqlMajor -ne 18 -or
        [string]$dbState.PostgreSqlFullVersion -ne '18.7' -or
        $null -eq $dbService -or $dbService.State -ne 'Running' -or
        -not [string]::Equals(([string]$dbService.StartName).Trim(), 'NT AUTHORITY\LocalService', [StringComparison]::OrdinalIgnoreCase)) {
        throw 'The PostgreSQL provisioning postconditions did not prove a running 18.7 LocalService cluster and ready API LOGIN.'
    }
    Write-SetupLog 'PASS: offline PostgreSQL archive, managed Windows service, cluster state and protected API LOGIN are ready.'
}

function Invoke-InstallPhase {
    $state = Read-ServiceState
    $serviceExistedAtStart = [bool]$state.ServiceExisted

    try {
        $script:setupStage = 'validate installation and elevation'
        Write-SetupLog 'Validating API executable and elevated setup identity.'
        if (-not (Test-Path -LiteralPath $apiExe -PathType Leaf)) {
            throw "The API executable was not found under the selected Program Files installation."
        }
        $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
        if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
            throw "The MD-Gsm service installer must run elevated."
        }

        $script:setupStage = 'create or configure Windows service'
        $existingService = Get-ServiceRecord
        if ($serviceExistedAtStart) {
            if ($null -eq $existingService) {
                throw "The pre-existing MDGsmApi registration disappeared between Prepare and Install."
            }
            if ($existingService.State -ne 'Stopped') {
                throw "MDGsmApi was not stopped by the Prepare phase before file replacement."
            }
            Invoke-Sc @('config', $serviceName, 'binPath=', $quotedApiExe, 'start=', 'auto', 'obj=', $serviceAccount, 'DisplayName=', '"MD-Gsm API"')
        } else {
            if ($null -ne $existingService) {
                throw "An unexpected MDGsmApi service appeared after the Prepare phase."
            }
            Invoke-Sc @('create', $serviceName, 'binPath=', $quotedApiExe, 'start=', 'auto', 'obj=', $serviceAccount, 'DisplayName=', '"MD-Gsm API"')
        }

        $script:setupStage = 'configure service SID and recovery policy'
        Write-SetupLog 'Configuring service SID, description, and recovery actions.'
        Invoke-Sc @('sidtype', $serviceName, 'unrestricted')
        Invoke-Sc @('description', $serviceName, 'MD-Gsm local API. Runs as LocalService with a dedicated service SID.')
        Invoke-Sc @('failure', $serviceName, 'reset=', '86400', 'actions=', 'restart/5000/restart/15000/restart/60000')

        $script:setupStage = 'provision or preserve DPAPI key'
        if (-not (Test-KeyProvisionedMarker)) {
            if ($serviceExistedAtStart) {
                throw "An existing installation did not attest its protected key during Prepare; refusing to provision or replace it."
            }
            Write-SetupLog 'No trusted key-provisioned marker exists on first installation; invoking one-time provisioning.'
            $provisionOutput = & $apiExe '--provision-persons-workflow-key' $keyFile $serviceName 2>&1
            $provisionExitCode = $LASTEXITCODE
            foreach ($line in @($provisionOutput)) {
                Write-SetupLog ('Provisioning output: ' + [string]$line)
            }
            Write-SetupLog ('Provisioning exit code: ' + $provisionExitCode)
            if ($provisionExitCode -ne 0) {
                throw "One-time DPAPI key provisioning failed; the key was not replaced."
            }
            # Set the marker immediately after FileMode.CreateNew provisioning succeeds.
            # If startup later fails, a retry must validate the existing key, never replace it.
            Set-KeyProvisionedMarker
        } else {
            Write-SetupLog 'Existing DPAPI key-provisioned marker found; one-time provisioning skipped. The service will validate the protected blob and DACL at startup.'
        }

        $script:setupStage = 'register Windows Application Event Log source'
        $eventSource = 'MDGsm.Api'
        Write-SetupLog ("Ensuring Application Event Log source exists: " + $eventSource)
        if ([System.Diagnostics.EventLog]::SourceExists($eventSource)) {
            $eventLogName = [System.Diagnostics.EventLog]::LogNameFromSourceName($eventSource, '.')
            if ($eventLogName -ne 'Application') {
                throw "The MDGsm.Api event source is already registered to an unexpected Windows Event Log."
            }
            Write-SetupLog 'Application Event Log source already exists.'
        } else {
            # Setup is elevated; never ask the LocalService runtime identity to
            # create machine-wide Event Log registry entries.
            [System.Diagnostics.EventLog]::CreateEventSource($eventSource, 'Application')
            Write-SetupLog 'Application Event Log source was created by elevated Setup.'
        }

        $script:setupStage = 'verify pre-provisioned PostgreSQL and API LOGIN'
        $databaseStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
        $databaseConnectionPath = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
        if (-not (Test-Path -LiteralPath $databaseStatePath -PathType Leaf) -or
            -not (Test-Path -LiteralPath $databaseConnectionPath -PathType Leaf)) {
            throw 'The offline PostgreSQL Database phase did not leave its protected ready state; API service start is blocked.'
        }
        $databaseState = Get-Content -LiteralPath $databaseStatePath -Raw | ConvertFrom-Json
        $installationIdText = [string]$databaseState.InstallationId
        $null = Assert-InstallationIdV7 $installationIdText
        $postgresService = Get-CimInstance Win32_Service -Filter "Name='MDGsmPostgreSQL18'" -ErrorAction SilentlyContinue
        if ($databaseState.Status -ne 'ready' -or
            [string]$databaseState.PostgreSqlFullVersion -ne '18.7' -or
            $null -eq $postgresService -or $postgresService.State -ne 'Running' -or
            -not [string]::Equals(([string]$postgresService.StartName).Trim(), 'NT AUTHORITY\LocalService', [StringComparison]::OrdinalIgnoreCase)) {
            throw 'The Database phase did not prove the expected ready PostgreSQL 18.7 service and API LOGIN.'
        }
        Write-SetupLog 'PASS: offline PostgreSQL 18.7 and API LOGIN preconditions verified before API startup.'

        $script:setupStage = 'discover private network and provision API HTTPS'
        $networkScriptPath = Join-Path $InstallDirectory 'Configure-MDGsmNetwork.ps1'
        if (-not (Test-Path -LiteralPath $networkScriptPath -PathType Leaf)) {
            throw 'The central HTTPS network configuration script is missing from the installation package.'
        }
        Write-SetupLog 'Automatically inspecting Windows network profiles, selecting the lowest-metric private network, provisioning a machine-local TLS certificate and scoping Windows Firewall. Public profiles and ambiguous interfaces remain loopback-only.'
        $networkStdout = Join-Path $env:TEMP ('MDGsm-Network-Provision-' + [Guid]::NewGuid().ToString('N') + '.out.log')
        $networkStderr = Join-Path $env:TEMP ('MDGsm-Network-Provision-' + [Guid]::NewGuid().ToString('N') + '.err.log')
        # Resolve the inbox Windows PowerShell executable in this scope.
        # $powerShellPath inside Invoke-DatabasePhase is function-local and must
        # not be referenced here; an unset variable made Start-Process fail.
        $networkPowerShellPath = Join-Path $PSHOME 'powershell.exe'
        if (-not (Test-Path -LiteralPath $networkPowerShellPath -PathType Leaf)) {
            throw 'The Windows PowerShell executable required for network provisioning was not found.'
        }
        $networkArguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' +
            $networkScriptPath + '" -InstallDirectory "' + $InstallDirectory + '"'
        $networkStart = @{
            FilePath = $networkPowerShellPath
            ArgumentList = $networkArguments
            Wait = $true
            PassThru = $true
            NoNewWindow = $true
            RedirectStandardOutput = $networkStdout
            RedirectStandardError = $networkStderr
        }
        $networkOutput = [System.Collections.Generic.List[string]]::new()
        try {
            $networkProcess = Start-Process @networkStart
            $networkExitCode = $networkProcess.ExitCode
        }
        finally {
            foreach ($networkLog in @($networkStdout, $networkStderr)) {
                if (Test-Path -LiteralPath $networkLog -PathType Leaf) {
                    foreach ($line in Get-Content -LiteralPath $networkLog) {
                        $networkOutput.Add([string]$line)
                    }
                    Remove-Item -LiteralPath $networkLog -Force -ErrorAction SilentlyContinue
                }
            }
        }
        $insideNetworkFatal = $false
        foreach ($line in $networkOutput) {
            $text = [string]$line
            if ($text -eq 'NETWORK_SCRIPT_FATAL_BEGIN') {
                $insideNetworkFatal = $true
                Write-SetupLog 'Network provisioner emitted a structured fatal diagnostic:'
                continue
            } elseif ($text -eq 'NETWORK_SCRIPT_FATAL_END') {
                $insideNetworkFatal = $false
                Write-SetupLog 'Network provisioner structured fatal diagnostic ended.'
                continue
            } elseif ($insideNetworkFatal) {
                Write-SetupLog ('Network provisioner FATAL: ' + $text)
                continue
            } elseif ($text -match '^MDGSM_CLIENT_CONNECTION_BUNDLE=') {
                Write-SetupLog ('Client connection bundle created: ' + ($text -replace '^MDGSM_CLIENT_CONNECTION_BUNDLE=', ''))
            } elseif ($text -match '^MDGSM_REMOTE_API_URL=') {
                Write-SetupLog ('API network endpoint: ' + ($text -replace '^MDGSM_REMOTE_API_URL=', ''))
            } else {
                Write-SetupLog ('Network provisioner: ' + $text)
            }
        }
        if ($networkExitCode -ne 0) {
            $networkSetupLog = Join-Path $env:ProgramData 'MD-Gsm\Network\network-setup.log'
            if (Test-Path -LiteralPath $networkSetupLog -PathType Leaf) {
                Write-SetupLog 'Network provisioner persistent diagnostic log (tail):'
                foreach ($line in Get-Content -LiteralPath $networkSetupLog -Tail 100) {
                    Write-SetupLog ('Network setup log: ' + [string]$line)
                }
            }
            throw "Central API HTTPS network provisioning failed (exit $networkExitCode); the service will not be started."
        }

        $script:setupStage = 'initialize protected Central Setup lifecycle state'
        $setupSid = [string]$databaseState.ProvisioningAdminSid
        $currentSetupSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        if ([string]::IsNullOrWhiteSpace($setupSid) -or $setupSid -cne $currentSetupSid) {
            throw 'The original PostgreSQL Setup administrator SID does not match the current elevated installer identity.'
        }

        Write-SetupLog ('Initializing or verifying the immutable first-run Setup state for InstallationId ' + $installationIdText)
        $setupStateOutput = @(& $apiExe '--initialize-central-setup-state' $installationIdText $setupSid 2>&1)
        $setupStateExitCode = $LASTEXITCODE
        $setupStateLines = @()
        foreach ($setupLine in $setupStateOutput) {
            $setupStateLines += [string]$setupLine
        }

        $setupStateMarkers = @()
        $setupInstallationMarkers = @()
        foreach ($line in $setupStateLines) {
            if ($line.StartsWith('O46_SETUP_STATE=CREATED', [StringComparison]::Ordinal) -or
                $line.StartsWith('O46_SETUP_STATE=ALREADY_EXACT', [StringComparison]::Ordinal)) {
                $setupStateMarkers += $line
                Write-SetupLog ('Central Setup lifecycle evidence: ' + $line)
            }
            if ($line -ceq ('O46_INSTALLATION_ID=' + $installationIdText)) {
                $setupInstallationMarkers += $line
                Write-SetupLog ('Central Setup lifecycle evidence: ' + $line)
            }
        }
        if ($setupStateExitCode -ne 0 -or
            $setupStateMarkers.Count -ne 1 -or
            $setupInstallationMarkers.Count -ne 1) {
            throw 'The protected Central Setup lifecycle state was not initialized or exact-readback verified; API service startup is blocked.'
        }

        $script:setupStage = 'validate service account and start service'
        $service = Get-ServiceRecord
        if ($service.StartName -ne $serviceAccount) {
            throw "MDGsmApi is not configured to run as the approved LocalService account."
        }
        Write-SetupLog 'Requesting MDGsmApi start through Service Control Manager.'
        Invoke-Sc @('start', $serviceName)
        Wait-ServiceState 'Running' 40

        $script:setupStage = 'verify loopback API liveness'
        Wait-ApiLiveness
        $script:setupStage = 'verify actual PostgreSQL runtime readiness'
        Wait-ApiReadiness

        # The Journal is prepared inside this same Central Server Setup only
        # after the persisted InstallationId, exact PostgreSQL state, service
        # identity, HTTPS and API readiness have all been verified.
        Invoke-O46JournalDirectoryPhase $installationIdText

        Write-SetupLog 'Central Server Setup completed its PostgreSQL/API/HTTPS foundation and protected Journal-directory phase.'
        Write-SetupLog 'O-46 CNG keys and TPM NV remain NOT_CREATED; Owner Bootstrap, Wizard and Runtime remain NOT_ACTIVATED until the separate PCP/CNG hardware proof and authorization gates are accepted.'
        Remove-Item -LiteralPath $ServiceStatePath -Force -ErrorAction Stop
        Write-Host 'MD-Gsm API service is running as LocalService with the MDGsmApi service SID.'
        Write-Host 'The DPAPI key remains under the separate Program Files MD-Gsm-Data key root; Setup did not read the protected key file.'
    } catch {
        $originalFailure = $_
        Write-SetupLog ("FATAL: " + $originalFailure.Exception.ToString())
        Write-SetupLog ("FATAL category: " + [string]$originalFailure.CategoryInfo)
        Write-SetupLog ("FATAL script stack: " + [string]$originalFailure.ScriptStackTrace)
        Remove-NetworkExposureAfterFailedInstall
        try {
            $script:setupStage = 'restore pre-install service state'
            Restore-ServiceState
        } catch {
            Write-SetupLog ("Rollback failed; original installation error is preserved. Rollback error: " + $_.Exception.ToString())
        }
        throw
    }
}

try {
    switch ($Phase) {
        'Database' {
            try {
                Invoke-DatabasePhase
                exit 0
            } catch {
                Write-SetupLog ("DATABASE FATAL: " + $_.Exception.ToString())
                throw
            }
        }
        'Prepare' {
            try {
                Invoke-PreparePhase
                exit 0
            } catch {
                Write-SetupLog ("PREPARE FATAL: " + $_.Exception.ToString())
                throw
            }
        }
        'Restore' {
            try {
                $script:setupStage = 'restore service after interrupted Setup'
                Restore-ServiceState
                Write-SetupLog 'Setup interruption rollback completed.'
                exit 0
            } catch {
                Write-SetupLog ("RESTORE FATAL: " + $_.Exception.ToString())
                throw
            }
        }
        'Install' {
            Invoke-InstallPhase
        }
    }
} catch {
    throw
}
