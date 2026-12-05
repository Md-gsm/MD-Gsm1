[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string] $InstallDirectory,
    [Parameter(Mandatory = $true)][string] $ServiceStatePath,
    [ValidateSet('Prepare', 'Install', 'Restore')][string] $Phase = 'Install'
)

$ErrorActionPreference = 'Stop'
$serviceName = 'MDGsmApi'
$serviceAccount = 'NT AUTHORITY\LocalService'
$apiExe = Join-Path $InstallDirectory 'Api\MDGsm.Api.exe'
$scExe = Join-Path $env:windir 'System32\sc.exe'
$quotedApiExe = [string]([char]34) + $apiExe + [char]34
$keyFile = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\Keys\Persons\MDGsmApi') 'workflow-key.dpapi'
$keyMarkerPath = 'HKLM:\SOFTWARE\MD-Gsm\Persons\WorkflowEncryption'
$keyMarkerName = 'Provisioned'
$o46RegistryPath = 'HKLM:\SOFTWARE\MD-Gsm\IdentityAccess\O46'
$o46ProgramDataRoot = Join-Path $env:ProgramData 'MD-Gsm\IdentityAccess\O46'

$script:setupLogPath = Join-Path $env:TEMP 'MD-Gsm-ApiServiceSetup.log'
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
    Write-SetupLog 'Non-secret HKLM key-provisioned marker was committed. The DPAPI blob remains under ProgramData and is never read by Setup.'
}

function Get-O46ProvisioningState {
    $currentSid = [Security.Principal.WindowsIdentity]::GetCurrent().User
    if ($null -eq $currentSid) {
        throw 'The elevated O-46 Setup process has no Windows SID.'
    }

    $existing = Get-ItemProperty -LiteralPath $o46RegistryPath -ErrorAction SilentlyContinue
    if ($null -ne $existing) {
        $installationId = [string]$existing.InstallationId
        $authorizedSid = [string]$existing.AuthorizedOperatorSid
        if ([string]::IsNullOrWhiteSpace($installationId) -or
            [string]::IsNullOrWhiteSpace($authorizedSid)) {
            throw 'The existing O-46 installer registry state is incomplete; refusing to generate another InstallationId.'
        }

        $parsedId = [Guid]::Empty
        if (-not [Guid]::TryParseExact($installationId, 'D', [ref]$parsedId) -or
            $parsedId -eq [Guid]::Empty) {
            throw 'The existing O-46 InstallationId is invalid.'
        }
        $storedSid = [Security.Principal.SecurityIdentifier]::new($authorizedSid)
        if (-not $storedSid.Equals($currentSid)) {
            throw 'O-46 provisioning is bound to the original Setup SID. A different administrator cannot replace or rotate that identity during repair.'
        }

        $provisioned = 0
        if ($null -ne $existing.Provisioned) {
            $provisioned = [int]$existing.Provisioned
        }
        if ($provisioned -notin @(0, 1)) {
            throw 'The O-46 provisioning completion marker is invalid.'
        }

        return [pscustomobject]@{
            InstallationId = $parsedId.ToString('D')
            AuthorizedOperatorSid = $storedSid.Value
            Provisioned = $provisioned
        }
    }

    # Never infer an InstallationId from a directory or generate a new one
    # when remnants indicate an interrupted/older O-46 attempt.
    foreach ($child in @('Provisioning', 'Secrets', 'Journal')) {
        $directory = Join-Path $o46ProgramDataRoot $child
        if (Test-Path -LiteralPath $directory) {
            $entries = @(Get-ChildItem -LiteralPath $directory -Force -ErrorAction Stop)
            if ($entries.Count -gt 0) {
                throw "O-46 ProgramData '$child' artifacts exist without the immutable HKLM InstallationId; manual recovery is required and no new TPM identity will be generated."
            }
        }
    }

    New-Item -Path $o46RegistryPath -Force | Out-Null
    $newInstallationId = [Guid]::NewGuid().ToString('D')
    New-ItemProperty -LiteralPath $o46RegistryPath -Name 'InstallationId' -PropertyType String -Value $newInstallationId -Force | Out-Null
    New-ItemProperty -LiteralPath $o46RegistryPath -Name 'AuthorizedOperatorSid' -PropertyType String -Value $currentSid.Value -Force | Out-Null
    New-ItemProperty -LiteralPath $o46RegistryPath -Name 'Provisioned' -PropertyType DWord -Value 0 -Force | Out-Null

    $registry = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey(
        'SOFTWARE\MD-Gsm\IdentityAccess\O46', $true)
    if ($null -eq $registry) {
        throw 'The O-46 installer registry state could not be reopened for durable flush.'
    }
    try { $registry.Flush() } finally { $registry.Dispose() }

    Write-SetupLog ("Created immutable O-46 InstallationId {0} for the current Setup SID." -f $newInstallationId)
    return [pscustomobject]@{
        InstallationId = $newInstallationId
        AuthorizedOperatorSid = $currentSid.Value
        Provisioned = 0
    }
}

function Set-JsonPropertyIfMissingOrEqual(
    $Object,
    [string] $Name,
    [string] $Expected,
    [bool] $IgnoreCase = $false,
    [string[]] $EmptyValues = @()) {
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) {
        $Object | Add-Member -NotePropertyName $Name -NotePropertyValue $Expected
        return
    }

    $existing = [string]$property.Value
    $isPlaceholder = [string]::IsNullOrWhiteSpace($existing) -or
        ($EmptyValues -contains $existing)
    if (-not $isPlaceholder) {
        $comparison = if ($IgnoreCase) {
            [System.StringComparison]::OrdinalIgnoreCase
        } else {
            [System.StringComparison]::Ordinal
        }
        if (-not [string]::Equals($existing, $Expected, $comparison)) {
            throw "The existing API configuration value '$Name' differs from the immutable O-46 Setup binding."
        }
    }
    $property.Value = $Expected
}

function Set-JsonUInt32IfMissingOrEqual($Object, [string] $Name, [uint32] $Expected) {
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) {
        $Object | Add-Member -NotePropertyName $Name -NotePropertyValue $Expected
        return
    }

    $existingText = [string]$property.Value
    if (-not [string]::IsNullOrWhiteSpace($existingText) -and $existingText -ne '0') {
        $existingNumber = [uint32]0
        if (-not [uint32]::TryParse($existingText, [ref]$existingNumber) -or
            $existingNumber -ne $Expected) {
            throw "The existing API configuration value '$Name' differs from the immutable O-46 TPM public contract."
        }
    }
    $property.Value = $Expected
}

function Update-O46ApiConfiguration($State, $Binding) {
    $configPath = Join-Path $InstallDirectory 'Api\appsettings.json'
    if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) {
        throw 'The published MDGsmApi appsettings.json file is missing; O-46 installer provisioning cannot continue.'
    }

    $config = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($null -eq $config.IdentityAccess) {
        $config | Add-Member -NotePropertyName IdentityAccess -NotePropertyValue ([pscustomobject]@{})
    }
    if ($null -eq $config.IdentityAccess.O46Bootstrap) {
        $config.IdentityAccess | Add-Member -NotePropertyName O46Bootstrap -NotePropertyValue ([pscustomobject]@{})
    }

    $bootstrap = $config.IdentityAccess.O46Bootstrap
    if ($null -ne $bootstrap.EnablePipe -and [bool]$bootstrap.EnablePipe) {
        throw 'O-46 EnablePipe must remain disabled until hardware, database and owner-bootstrap end-to-end gates are explicitly accepted.'
    }
    Set-JsonPropertyIfMissingOrEqual $bootstrap 'InstallationId' $State.InstallationId $true
    Set-JsonPropertyIfMissingOrEqual $bootstrap 'AuthorizedOperatorSid' $State.AuthorizedOperatorSid
    Set-JsonUInt32IfMissingOrEqual $bootstrap 'TpmNvIndex' ([uint32]$Binding.TpmNvIndex)
    Set-JsonPropertyIfMissingOrEqual $bootstrap 'TpmNvExpectedNameHex' ([string]$Binding.TpmNvExpectedNameHex) $true
    Set-JsonUInt32IfMissingOrEqual $bootstrap 'TpmNvExpectedAttributes' ([uint32]$Binding.TpmNvExpectedAttributes)

    # EnablePipe must remain a JSON boolean false and must not be activated by Setup.
    $enablePipe = $bootstrap.PSObject.Properties['EnablePipe']
    if ($null -eq $enablePipe) {
        $bootstrap | Add-Member -NotePropertyName EnablePipe -NotePropertyValue $false
    } elseif ($enablePipe.Value -isnot [bool] -or $enablePipe.Value -ne $false) {
        throw 'O-46 EnablePipe must remain the literal JSON boolean false.'
    }

    $temporaryPath = $configPath + '.o46.tmp'
    if (Test-Path -LiteralPath $temporaryPath) {
        throw 'An unexpected O-46 API configuration temporary file already exists.'
    }

    $json = $config | ConvertTo-Json -Depth 32
    try {
        [System.IO.File]::WriteAllText(
            $temporaryPath, $json, [System.Text.UTF8Encoding]::new($false))
        [System.IO.File]::Replace($temporaryPath, $configPath, $null, $true)
    } finally {
        if (Test-Path -LiteralPath $temporaryPath) {
            Remove-Item -LiteralPath $temporaryPath -Force -ErrorAction SilentlyContinue
        }
    }

    Write-SetupLog 'Updated only non-secret O-46 InstallationId, authorized Setup SID and deterministic NV public binding in the API appsettings.'
}

function Invoke-O46TpmProvisioning {
    # Hosted installer integration tests have no physical TPM and deliberately
    # set this test-only opt-out. Production Setup never sets this variable.
    if ([string]::Equals(
            [string]$env:MDGSM_SKIP_O46_TPM_PROVISIONING, '1',
            [System.StringComparison]::Ordinal)) {
        Write-SetupLog 'O-46 physical TPM provisioning was skipped by the explicit hosted-test opt-out; EnablePipe remains false.'
        return
    }

    $script:setupStage = 'prepare immutable O-46 installer identity'
    $state = Get-O46ProvisioningState
    $script:setupStage = 'discover exact O-46 TPM NV public binding'
    $bindingOutput = & $apiExe '--describe-o46-tpm-binding' 2>&1
    $bindingExitCode = $LASTEXITCODE
    if ($bindingExitCode -ne 0) {
        throw "The API could not describe the fixed O-46 TPM NV contract (exit $bindingExitCode): $($bindingOutput -join ' ')"
    }
    $binding = ($bindingOutput -join [Environment]::NewLine) | ConvertFrom-Json
    if ($null -eq $binding -or
        [uint32]$binding.TpmNvIndex -eq 0 -or
        [string]::IsNullOrWhiteSpace([string]$binding.TpmNvExpectedNameHex) -or
        [uint32]$binding.TpmNvExpectedAttributes -eq 0) {
        throw 'The API returned an incomplete O-46 TPM NV public binding.'
    }

    $script:setupStage = 'persist immutable O-46 API configuration'
    Update-O46ApiConfiguration $state $binding

    $script:setupStage = 'provision or recover one-time O-46 TPM objects'
    $output = & $apiExe '--provision-o46-tpm' $state.InstallationId $state.AuthorizedOperatorSid 2>&1
    $exitCode = $LASTEXITCODE
    foreach ($line in @($output)) {
        Write-SetupLog ('O-46 provisioning output: ' + [string]$line)
    }
    Write-SetupLog ('O-46 provisioning exit code: ' + $exitCode)
    if ($exitCode -ne 0) {
        throw "One-time O-46 TPM provisioning/recovery failed (exit $exitCode). The immutable Intent and TPM state were left for exact retry; no key or NV slot was replaced."
    }

    $committed = Get-ItemProperty -LiteralPath $o46RegistryPath -ErrorAction Stop
    if ([string]$committed.InstallationId -ne $state.InstallationId -or
        [string]$committed.AuthorizedOperatorSid -ne $state.AuthorizedOperatorSid -or
        [int]$committed.Provisioned -ne 1) {
        throw 'The O-46 one-time TPM provisioning did not durably commit its exact installer marker.'
    }
    Write-SetupLog ("O-46 TPM provisioning/recovery completed for InstallationId {0}." -f $state.InstallationId)
}

function Wait-ApiLiveness {
    $healthUri = 'http://127.0.0.1:5080/health/live'
    $deadline = (Get-Date).AddSeconds(30)
    $healthy = $false
    while (-not $healthy -and (Get-Date) -lt $deadline) {
        try {
            $response = Invoke-WebRequest -UseBasicParsing -Uri $healthUri -TimeoutSec 3
            $healthy = ($response.StatusCode -eq 200)
        } catch {
            Start-Sleep -Milliseconds 500
        }
    }
    if (-not $healthy) { throw "MDGsmApi did not return HTTP 200 from its loopback liveness endpoint." }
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

        $script:setupStage = 'provision or recover one-time O-46 TPM identity'
        Invoke-O46TpmProvisioning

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
        Write-SetupLog 'Installation completed successfully; service running and loopback liveness verified.'
        Remove-Item -LiteralPath $ServiceStatePath -Force -ErrorAction Stop
        Write-Host 'MD-Gsm API service is running as LocalService with the MDGsmApi service SID.'
        Write-Host 'The DPAPI key remains under ProgramData; Setup did not read the protected key file.'
    } catch {
        $originalFailure = $_
        Write-SetupLog ("FATAL: " + $originalFailure.Exception.ToString())
        Write-SetupLog ("FATAL category: " + [string]$originalFailure.CategoryInfo)
        Write-SetupLog ("FATAL script stack: " + [string]$originalFailure.ScriptStackTrace)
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
