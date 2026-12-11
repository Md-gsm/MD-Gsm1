[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string] $InstallDirectory,
    [Parameter(Mandatory = $true)][string] $ServiceStatePath,
    [string] $SetupLogPath = (Join-Path $env:TEMP 'MD-Gsm-ApiServiceSetup.log'),
    [string] $PostgreSqlArchivePath,
    [string] $ProvisionerPath,
    [string] $ProvisioningSqlDirectory,
    [string] $VCRedistPath,
    [ValidateSet('Prepare', 'Database', 'Install', 'Restore')][string] $Phase = 'Install'
)

$ErrorActionPreference = 'Stop'

# Inno Setup may be launched by a PowerShell 7 orchestration process. Its
# Windows PowerShell 5.1 child then inherits the PowerShell 7 module directory,
# whose Microsoft.PowerShell.Security type data is incompatible with 5.1.
# Keep this installer process on the standard Windows PowerShell module roots
# before any ACL cmdlet can trigger module auto-loading.
if ($PSVersionTable.PSEdition -eq 'Desktop') {
    $windowsPowerShellModulePaths = [System.Collections.Generic.List[string]]::new()
    foreach ($candidatePath in @(
        (Join-Path $PSHOME 'Modules'),
        (Join-Path $env:ProgramFiles 'WindowsPowerShell\Modules'),
        (Join-Path $env:USERPROFILE 'Documents\WindowsPowerShell\Modules')
    )) {
        if (-not [System.IO.Directory]::Exists($candidatePath)) { continue }
        $normalizedPath = [System.IO.Path]::GetFullPath($candidatePath)
        if (-not ($windowsPowerShellModulePaths | Where-Object {
            [string]::Equals($_, $normalizedPath, [StringComparison]::OrdinalIgnoreCase)
        })) {
            $windowsPowerShellModulePaths.Add($normalizedPath)
        }
    }
    if ($windowsPowerShellModulePaths.Count -eq 0) {
        throw 'The Windows PowerShell 5.1 module roots could not be resolved; ACL cmdlets and Setup cannot continue safely.'
    }
    $env:PSModulePath = $windowsPowerShellModulePaths -join [System.IO.Path]::PathSeparator
}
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


function Get-InstalledVCRuntimeVersion {
    $bestVersion = $null
    $registryPaths = @(
        'HKLM:\SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\x64',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\VisualStudio\14.0\VC\Runtimes\x64'
    )
    foreach ($registryPath in $registryPaths) {
        try {
            $runtime = Get-ItemProperty -LiteralPath $registryPath -ErrorAction Stop
            if ([int]$runtime.Installed -ne 1) { continue }
            $version = $null
            $versionMatch = [regex]::Match([string]$runtime.Version, '(?<version>\d+\.\d+\.\d+(?:\.\d+)?)')
            if ($versionMatch.Success) {
                $version = [version]$versionMatch.Groups['version'].Value
            } elseif ($null -ne $runtime.Major -and $null -ne $runtime.Minor -and $null -ne $runtime.Bld) {
                $revision = if ($null -ne $runtime.Rbld) { [int]$runtime.Rbld } else { 0 }
                $version = [version]::new([int]$runtime.Major, [int]$runtime.Minor, [int]$runtime.Bld, $revision)
            }
            if ($null -ne $version -and ($null -eq $bestVersion -or $version -gt $bestVersion)) {
                $bestVersion = $version
            }
        } catch {
            # An absent registry view is expected on some Windows configurations.
        }
    }
    return $bestVersion
}

function Ensure-OfflineVCRuntime {
    $requiredVersion = [version]'14.50.35710.0'
    $installedVersion = Get-InstalledVCRuntimeVersion
    if ($null -ne $installedVersion -and $installedVersion -ge $requiredVersion) {
        Write-SetupLog ("Microsoft Visual C++ x64 Runtime already satisfies the PostgreSQL prerequisite: " + $installedVersion)
        return
    }

    if ([string]::IsNullOrWhiteSpace($VCRedistPath) -or
        -not (Test-Path -LiteralPath $VCRedistPath -PathType Leaf)) {
        throw 'The offline Microsoft Visual C++ x64 Redistributable is missing; PostgreSQL cannot be started and Setup will stop.'
    }

    $script:setupStage = 'install signed offline Microsoft Visual C++ x64 Runtime prerequisite'
    Write-SetupLog ("Installing the Microsoft-signed offline Visual C++ x64 Runtime. Installed version before setup: " + [string]$installedVersion)
    $process = Start-Process -FilePath $VCRedistPath -ArgumentList '/install /quiet /norestart' -Wait -PassThru
    $exitCode = [int]$process.ExitCode
    $installedAfter = Get-InstalledVCRuntimeVersion

    if ($exitCode -eq 3010) {
        throw 'Microsoft Visual C++ Runtime installation requires a Windows restart (exit 3010). Restart the server and run MD-Gsm Setup again; database provisioning and API installation have not continued.'
    }
    if ($exitCode -ne 0 -and $exitCode -ne 1638) {
        throw ("Microsoft Visual C++ Runtime installation failed (exit {0}); PostgreSQL provisioning and API installation remain blocked." -f $exitCode)
    }
    if ($null -eq $installedAfter -or $installedAfter -lt $requiredVersion) {
        throw ("Microsoft Visual C++ Runtime did not reach the required version {0}; detected={1}; installer exit={2}. PostgreSQL provisioning and API installation remain blocked." -f $requiredVersion, [string]$installedAfter, $exitCode)
    }
    Write-SetupLog ("PASS: offline Microsoft Visual C++ x64 Runtime is installed and verified: " + $installedAfter)
}

function Invoke-DatabasePhase {
    $script:setupStage = 'provision embedded PostgreSQL 18.7 and API LOGIN'
    if ([string]::IsNullOrWhiteSpace($ProvisioningSqlDirectory) -or
        -not (Test-Path -LiteralPath $ProvisioningSqlDirectory -PathType Container)) {
        throw 'The bundled SQL provisioning directory is missing from Setup temporary files.'
    }
    foreach ($sqlName in @('0000-create-database.sql', '0001-create-runtime-group.sql',
            '0002-create-api-login.sql', '0003-grant-connect.sql')) {
        $sqlPath = Join-Path $ProvisioningSqlDirectory $sqlName
        if (-not (Test-Path -LiteralPath $sqlPath -PathType Leaf) -or
            (Get-Item -LiteralPath $sqlPath).Length -le 0) {
            throw ("A required bundled SQL provisioning file is missing or empty: " + $sqlName + ". Setup stops before PostgreSQL or API installation.")
        }
    }

    # The EDB binaries archive is not the EDB full installer: it does not run
    # EDB's VC++ prerequisite stage. Install the Microsoft-signed runtime from
    # this offline Setup package before attempting postgres.exe --version.
    Ensure-OfflineVCRuntime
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

function Set-SetupLifecycleApiWriterAcl {
    $databaseStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
    $setupDirectory = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup'
    $setupStatePath = Join-Path $setupDirectory 'setup-state.json'
    if (-not (Test-Path -LiteralPath $databaseStatePath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $setupDirectory -PathType Container) -or
        -not (Test-Path -LiteralPath $setupStatePath -PathType Leaf)) {
        throw 'The protected Central Setup lifecycle state is missing; API write access will not be provisioned.'
    }

    $databaseState = Get-Content -LiteralPath $databaseStatePath -Raw | ConvertFrom-Json
    $adminSid = [System.Security.Principal.SecurityIdentifier]::new(
        [string]$databaseState.ProvisioningAdminSid)
    $systemSid = [System.Security.Principal.SecurityIdentifier]::new('S-1-5-18')
    $scExe = Join-Path $env:windir 'System32\sc.exe'
    $sidOutput = & $scExe showsid $serviceName 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw 'Service Control Manager could not resolve the MDGsmApi service SID for Setup lifecycle access.'
    }
    $sidMatch = [regex]::Match(($sidOutput -join [Environment]::NewLine), 'S-1-5-80-(?:[0-9]+-){4}[0-9]+')
    if (-not $sidMatch.Success) {
        throw 'Service Control Manager returned no valid MDGsmApi service SID for Setup lifecycle access.'
    }
    $apiSid = [System.Security.Principal.SecurityIdentifier]::new($sidMatch.Value)
    $modify = [System.Security.AccessControl.FileSystemRights]::Modify
    $inherit = [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor
        [System.Security.AccessControl.InheritanceFlags]::ObjectInherit

    $directoryAcl = Get-Acl -LiteralPath $setupDirectory -ErrorAction Stop
    $directoryOwner = $directoryAcl.Owner
    $directoryOwnerSid = ([System.Security.Principal.NTAccount]::new($directoryOwner)).Translate(
        [System.Security.Principal.SecurityIdentifier])
    if ($directoryOwnerSid.Value -cne $adminSid.Value -or -not $directoryAcl.AreAccessRulesProtected) {
        throw 'The Central Setup directory owner or protected DACL does not match the recorded provisioning administrator.'
    }
    $directoryAcl.SetAccessRuleProtection($true, $false)
    $directoryAcl.PurgeAccessRules($apiSid)
    $directoryRule = [System.Security.AccessControl.FileSystemAccessRule]::new(
        $apiSid, $modify, $inherit,
        [System.Security.AccessControl.PropagationFlags]::None,
        [System.Security.AccessControl.AccessControlType]::Allow)
    $directoryAcl.AddAccessRule($directoryRule)
    Set-Acl -LiteralPath $setupDirectory -AclObject $directoryAcl -ErrorAction Stop

    $fileAcl = Get-Acl -LiteralPath $setupStatePath -ErrorAction Stop
    $fileOwnerSid = ([System.Security.Principal.NTAccount]::new($fileAcl.Owner)).Translate(
        [System.Security.Principal.SecurityIdentifier])
    if ($fileOwnerSid.Value -cne $adminSid.Value -or -not $fileAcl.AreAccessRulesProtected) {
        throw 'The Central Setup state file owner or protected DACL does not match the recorded provisioning administrator.'
    }
    $fileAcl.SetAccessRuleProtection($true, $false)
    $fileAcl.PurgeAccessRules($apiSid)
    $fileRule = [System.Security.AccessControl.FileSystemAccessRule]::new(
        $apiSid, $modify, [System.Security.AccessControl.AccessControlType]::Allow)
    $fileAcl.AddAccessRule($fileRule)
    Set-Acl -LiteralPath $setupStatePath -AclObject $fileAcl -ErrorAction Stop

    foreach ($target in @(
        [pscustomobject]@{ Path = $setupDirectory; IsDirectory = $true },
        [pscustomobject]@{ Path = $setupStatePath; IsDirectory = $false }
    )) {
        $acl = Get-Acl -LiteralPath $target.Path -ErrorAction Stop
        $rules = @($acl.Access)
        if (-not $acl.AreAccessRulesProtected -or $rules.Count -ne 3) {
            throw ('The Central Setup lifecycle ACL has an unexpected rule count or inheritance state: ' + $target.Path)
        }
        $seen = @{}
        foreach ($rule in $rules) {
            $sid = $rule.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value
            if ($rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow -or
                $rule.IsInherited -or $seen.ContainsKey($sid)) {
                throw ('The Central Setup lifecycle ACL contains a duplicate, inherited or non-allow ACE: ' + $target.Path)
            }
            $seen[$sid] = $true
            if ($sid -in @($adminSid.Value, $systemSid.Value)) {
                if ([int]$rule.FileSystemRights -ne [int][System.Security.AccessControl.FileSystemRights]::FullControl) {
                    throw ('The Central Setup lifecycle administrator/SYSTEM ACE is not FullControl: ' + $target.Path)
                }
                if ($target.IsDirectory -and
                    $rule.InheritanceFlags -ne $inherit) {
                    throw ('The Central Setup lifecycle owner/SYSTEM directory ACE does not inherit to its children: ' + $target.Path)
                }
                if (-not $target.IsDirectory -and
                    $rule.InheritanceFlags -ne [System.Security.AccessControl.InheritanceFlags]::None) {
                    throw ('The Central Setup lifecycle file ACE unexpectedly inherits: ' + $target.Path)
                }
            }
            elseif ($sid -eq $apiSid.Value) {
                if (([int]$rule.FileSystemRights -band [int]$modify) -ne [int]$modify) {
                    throw ('The MDGsmApi service ACE does not include Modify: ' + $target.Path)
                }
                if ($target.IsDirectory -and $rule.InheritanceFlags -ne $inherit) {
                    throw ('The MDGsmApi service ACE does not inherit to Setup lifecycle files: ' + $target.Path)
                }
                if (-not $target.IsDirectory -and
                    $rule.InheritanceFlags -ne [System.Security.AccessControl.InheritanceFlags]::None) {
                    throw ('The MDGsmApi service file ACE unexpectedly inherits: ' + $target.Path)
                }
            }
            else {
                throw ('The Central Setup lifecycle ACL contains an unexpected SID: ' + $target.Path)
            }
        }
        foreach ($requiredSid in @($adminSid.Value, $systemSid.Value, $apiSid.Value)) {
            if (-not $seen.ContainsKey($requiredSid)) {
                throw ('The Central Setup lifecycle ACL is missing a required principal: ' + $requiredSid)
            }
        }
    }

    Write-SetupLog ('PASS: Central Setup lifecycle write access is limited to SYSTEM, the recorded provisioning administrator and MDGsmApi Service SID ' + $apiSid.Value + '.')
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

        $script:setupStage = 'protect durable Central Setup lifecycle receipts'
        Set-SetupLifecycleApiWriterAcl

        $script:setupStage = 'discover private network and provision API HTTPS'
        $networkScriptPath = Join-Path $InstallDirectory 'Configure-MDGsmNetwork.ps1'
        if (-not (Test-Path -LiteralPath $networkScriptPath -PathType Leaf)) {
            throw 'The central HTTPS network configuration script is missing from the installation package.'
        }
        Write-SetupLog 'The network provisioner verifies the protected Central Setup Completed state and all three matching durable receipts before considering a LAN listener. Until then it configures HTTPS loopback-only; a Private Windows profile alone never opens the network.'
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

        Write-SetupLog 'Central Server Setup completed the PostgreSQL/API/HTTPS infrastructure foundation and protected Journal-directory phase only.'
        Write-SetupLog 'First-owner, Organization and initial FiscalPeriod onboarding remain incomplete. The API remains loopback-only and no client bundle is exported until matching durable module receipts set the Central Setup lifecycle to Completed.'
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
