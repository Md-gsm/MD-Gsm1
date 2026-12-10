[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string] $InstallDirectory,
    [Parameter(Mandatory = $true)][string] $InstallationId,
    [Parameter(Mandatory = $true)][string] $SetupSid,
    [string] $ServiceName = 'MDGsmApi'
)
$ErrorActionPreference = 'Stop'
$apiExe = Join-Path $InstallDirectory 'Api\MDGsm.Api.exe'
$desktopSettingsPath = Join-Path $InstallDirectory 'appsettings.json'
$networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
$networkRoot = Split-Path -Parent $networkConfigPath
$journalDirectory = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\IdentityAccess\O46\Journal') ([Guid]::ParseExact($InstallationId, 'D').ToString('N'))
$choicePath = Join-Path $journalDirectory 'security-profile.choice.o46'
$profilePath = Join-Path $journalDirectory 'security-profile.o46'

if ($InstallationId -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$') {
    throw 'O-46 requires the exact persisted RFC 9562 UUIDv7 InstallationId.'
}
$setupSidObject = [System.Security.Principal.SecurityIdentifier]::new($SetupSid)
$authorizedOperatorSid = $setupSidObject.Value
if (-not (Test-Path -LiteralPath $apiExe -PathType Leaf)) { throw 'The published MDGsm.Api executable is missing.' }

function Invoke-O46SystemCli([string] $Command, [string[]] $Arguments) {
    $root = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\O46\SystemTasks'
    New-Item -ItemType Directory -Path $root -Force | Out-Null
    $icacls = Join-Path $env:windir 'System32\icacls.exe'
    & $icacls $root '/inheritance:r' '/grant:r' '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Could not restrict the O-46 SYSTEM task directory.' }

    $id = [Guid]::NewGuid().ToString('N')
    $taskName = 'MDGsmO46-' + $id
    $payloadPath = Join-Path $root ($id + '.payload.json')
    $resultPath = Join-Path $root ($id + '.result.json')
    $runnerPath = Join-Path $root ($id + '.runner.ps1')
    $ps = Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $payload = [ordered]@{ Api = [System.IO.Path]::GetFullPath($apiExe); Command = $Command; Arguments = @($Arguments); Result = $resultPath }
    [System.IO.File]::WriteAllText($payloadPath, ($payload | ConvertTo-Json -Depth 4 -Compress), [System.Text.UTF8Encoding]::new($false))
    $runner = @'
param([string]$PayloadPath)
$ErrorActionPreference = 'Stop'
$p = Get-Content -LiteralPath $PayloadPath -Raw | ConvertFrom-Json
$argsList = @([string]$p.Command) + @($p.Arguments | ForEach-Object { [string]$_ })
try {
    $out = & ([string]$p.Api) @argsList 2>&1
    $result = [ordered]@{ ExitCode = [int]$LASTEXITCODE; Output = @($out | ForEach-Object { [string]$_ }); ErrorType = $null }
} catch {
    $result = [ordered]@{ ExitCode = 9009; Output = @(); ErrorType = $_.Exception.GetType().Name }
}
$tmp = [string]$p.Result + '.tmp'
[System.IO.File]::WriteAllText($tmp, ($result | ConvertTo-Json -Depth 4 -Compress), [System.Text.UTF8Encoding]::new($false))
Move-Item -LiteralPath $tmp -Destination ([string]$p.Result) -Force
exit [int]$result.ExitCode
'@
    [System.IO.File]::WriteAllText($runnerPath, $runner, [System.Text.UTF8Encoding]::new($false))
    $action = New-ScheduledTaskAction -Execute $ps -Argument ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $runnerPath + '" -PayloadPath "' + $payloadPath + '"')
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 10)
    $registered = $false
    try {
        Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal -Settings $settings -Description 'One-time MD-Gsm O-46 machine security operation.' -Force | Out-Null
        $registered = $true
        Start-ScheduledTask -TaskName $taskName -ErrorAction Stop
        $deadline = [DateTime]::UtcNow.AddMinutes(5)
        while (-not (Test-Path -LiteralPath $resultPath -PathType Leaf) -and [DateTime]::UtcNow -lt $deadline) { Start-Sleep -Seconds 1 }
        if (-not (Test-Path -LiteralPath $resultPath -PathType Leaf)) {
            $info = Get-ScheduledTaskInfo -TaskName $taskName -ErrorAction SilentlyContinue
            $code = if ($null -eq $info) { 'unknown' } else { ('0x{0:X8}' -f [uint32]$info.LastTaskResult) }
            throw ('O-46 SYSTEM task timed out; Scheduler result=' + $code + '.')
        }
        $r = Get-Content -LiteralPath $resultPath -Raw | ConvertFrom-Json
        if ([int]$r.ExitCode -ne 0) {
            $kind = [string]$r.ErrorType
            if ([string]::IsNullOrWhiteSpace($kind)) { $kind = 'NativeProcessFailure' }
            throw ('O-46 SYSTEM command failed (' + $kind + ', exit ' + [int]$r.ExitCode + ').')
        }
        return [string[]]@($r.Output | ForEach-Object { [string]$_ })
    } finally {
        if ($registered) {
            $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
            if ($null -ne $task -and $task.State -eq 'Running') { Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue }
            Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
        }
        foreach ($file in @($payloadPath,$resultPath,$runnerPath)) {
            if (Test-Path -LiteralPath $file -PathType Leaf) { Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue }
        }
    }
}


function Set-O46JsonConfigurationAtomically(
    [string] $DestinationPath,
    [string] $JsonContent,
    [scriptblock] $Validator
) {
    $destination = [System.IO.Path]::GetFullPath($DestinationPath)
    $directory = [System.IO.Path]::GetDirectoryName($destination)
    if (-not [System.IO.Directory]::Exists($directory)) {
        throw 'The protected configuration directory does not exist.'
    }
    if (-not [System.IO.File]::Exists($destination)) {
        throw 'The expected existing configuration file is missing; Setup will not create or replace it implicitly.'
    }
    $destinationAttributes = [System.IO.File]::GetAttributes($destination)
    if (($destinationAttributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw 'The configuration destination is a reparse point; Setup will not replace a redirected file.'
    }
    if ($null -eq $Validator) {
        throw 'An exact configuration readback validator is required before an O-46 configuration can be replaced.'
    }
    if ([string]::IsNullOrWhiteSpace($JsonContent)) {
        throw 'The O-46 configuration JSON is empty; the existing file will be preserved.'
    }
    try {
        $null = ConvertFrom-Json -InputObject $JsonContent -ErrorAction Stop
    } catch {
        throw 'The new O-46 configuration content is not valid JSON; the existing file will be preserved.'
    }

    # File.Replace requires a valid backup path on Windows/.NET. Keep the
    # temporary, backup and recovery files beside the destination so all
    # renames stay on the same volume and preserve the directory ACL boundary.
    $token = [Guid]::NewGuid().ToString('N')
    $temporaryPath = Join-Path $directory ([System.IO.Path]::GetFileName($destination) + '.' + $token + '.tmp')
    $backupPath = Join-Path $directory ([System.IO.Path]::GetFileName($destination) + '.' + $token + '.bak')
    $recoveryPath = Join-Path $directory ([System.IO.Path]::GetFileName($destination) + '.' + $token + '.recovery')
    try {
        [System.IO.File]::WriteAllText(
            $temporaryPath,
            $JsonContent,
            [System.Text.UTF8Encoding]::new($false))

        [System.IO.File]::Replace($temporaryPath, $destination, $backupPath, $true)
        if (-not [System.IO.File]::Exists($backupPath)) {
            throw 'The atomic configuration replacement did not preserve its previous file as a backup.'
        }

        $readbackText = [System.IO.File]::ReadAllText($destination, [System.Text.UTF8Encoding]::new($false))
        $readback = ConvertFrom-Json -InputObject $readbackText
        & $Validator $readback

        # The new file is fully readable and passed the caller's exact semantic
        # validation. The backup is no longer needed.
        Remove-Item -LiteralPath $backupPath -Force -ErrorAction SilentlyContinue
    } catch {
        $originalFailure = $_
        if ([System.IO.File]::Exists($backupPath)) {
            try {
                if ([System.IO.File]::Exists($destination)) {
                    [System.IO.File]::Replace($backupPath, $destination, $recoveryPath, $true)
                    if ([System.IO.File]::Exists($recoveryPath)) {
                        Remove-Item -LiteralPath $recoveryPath -Force -ErrorAction SilentlyContinue
                    }
                } else {
                    [System.IO.File]::Move($backupPath, $destination)
                }
            } catch {
                throw ('Atomic configuration validation failed and automatic restoration also failed. Preserve the previous file at "' +
                    $backupPath + '". Validation failure: ' + $originalFailure.Exception.Message +
                    '. Restoration failure: ' + $_.Exception.Message)
            }
        }
        throw $originalFailure
    } finally {
        if ([System.IO.File]::Exists($temporaryPath)) {
            Remove-Item -LiteralPath $temporaryPath -Force -ErrorAction SilentlyContinue
        }
    }
}

function Set-DesktopWizardConfiguration([bool] $Enabled, [string] $SecurityProfile) {
    if (-not (Test-Path -LiteralPath $desktopSettingsPath -PathType Leaf)) {
        throw 'The packaged Desktop appsettings.json is missing; the Owner Wizard cannot be safely configured.'
    }
    $desktopSettings = Get-Content -LiteralPath $desktopSettingsPath -Raw | ConvertFrom-Json
    if ($null -eq $desktopSettings.PSObject.Properties['IdentityAccess'] -or $null -eq $desktopSettings.IdentityAccess) {
        $desktopSettings | Add-Member -MemberType NoteProperty -Name IdentityAccess -Value ([pscustomobject]@{}) -Force
    }
    $desktopIdentity = $desktopSettings.IdentityAccess
    if ($null -eq $desktopIdentity.PSObject.Properties['O46Bootstrap'] -or $null -eq $desktopIdentity.O46Bootstrap) {
        $desktopIdentity | Add-Member -MemberType NoteProperty -Name O46Bootstrap -Value ([pscustomobject]@{}) -Force
    }
    $desktopBootstrap = $desktopIdentity.O46Bootstrap
    $existingInstallation = [string]$desktopBootstrap.InstallationId
    if (-not [string]::IsNullOrWhiteSpace($existingInstallation) -and $existingInstallation -cne $InstallationId) {
        throw 'The Desktop O-46 configuration belongs to another InstallationId; Setup will not replace it.'
    }
    $installationProperty = $desktopBootstrap.PSObject.Properties['InstallationId']
    if ($null -eq $installationProperty) { $desktopBootstrap | Add-Member -MemberType NoteProperty -Name InstallationId -Value $InstallationId }
    else { $desktopBootstrap.InstallationId = $InstallationId }
    $showWizardProperty = $desktopBootstrap.PSObject.Properties['ShowWizard']
    if ($null -eq $showWizardProperty) { $desktopBootstrap | Add-Member -MemberType NoteProperty -Name ShowWizard -Value $Enabled }
    else { $desktopBootstrap.ShowWizard = $Enabled }
    if ($Enabled) {
        if ([string]::IsNullOrWhiteSpace($SecurityProfile)) {
            throw 'The Desktop Wizard cannot be enabled without the exact validated O-46 security profile.'
        }
        $profileProperty = $desktopBootstrap.PSObject.Properties['SecurityProfile']
        if ($null -eq $profileProperty) { $desktopBootstrap | Add-Member -MemberType NoteProperty -Name SecurityProfile -Value $SecurityProfile }
        else { $desktopBootstrap.SecurityProfile = $SecurityProfile }
    }

    Set-O46JsonConfigurationAtomically -DestinationPath $desktopSettingsPath -JsonContent ($desktopSettings | ConvertTo-Json -Depth 16) -Validator {
        param($desktopReadback)
        $desktopActual = $desktopReadback.IdentityAccess.O46Bootstrap
        if ([string]$desktopActual.InstallationId -cne $InstallationId -or
            $desktopActual.ShowWizard -isnot [bool] -or
            [bool]$desktopActual.ShowWizard -ne $Enabled -or
            ($Enabled -and [string]$desktopActual.SecurityProfile -cne $SecurityProfile)) {
            throw 'The Desktop first-run Wizard settings failed exact readback.'
        }
    }
}

# Initialize or verify the immutable first-run state under LocalSystem so
# the protected directory/file can retain SYSTEM ownership without requiring
# the interactive administrator token to carry SeRestorePrivilege.
$setupStateDirectory = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup'
$setupStatePath = Join-Path $setupStateDirectory 'setup-state.json'
$wizardLaunchProofPath = Join-Path $setupStateDirectory 'wizard-launch.ready'
$setupStateOutput = @(Invoke-O46SystemCli '--initialize-central-setup-state' @($InstallationId, $SetupSid))
$setupStateMarkers = @($setupStateOutput | Where-Object {
    $_ -ceq 'O46_SETUP_STATE=CREATED' -or $_ -ceq 'O46_SETUP_STATE=ALREADY_EXACT'
})
$setupStateInstallation = @($setupStateOutput | Where-Object {
    $_ -ceq ('O46_INSTALLATION_ID=' + $InstallationId)
})
if ($setupStateMarkers.Count -ne 1 -or $setupStateInstallation.Count -ne 1) {
    throw 'The LocalSystem Central Setup lifecycle initializer did not return exact state and InstallationId evidence.'
}
if (-not [System.IO.Directory]::Exists($setupStateDirectory)) {
    throw 'The protected Central Setup lifecycle directory is missing.'
}
$setupDirectoryAttributes = [System.IO.File]::GetAttributes($setupStateDirectory)
if (($setupDirectoryAttributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
    throw 'The Central Setup lifecycle directory is a reparse point.'
}
if ([System.IO.File]::Exists($wizardLaunchProofPath)) {
    $oldProofAttributes = [System.IO.File]::GetAttributes($wizardLaunchProofPath)
    if (($oldProofAttributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw 'The previous Wizard readiness receipt is a reparse point; Setup will not follow or replace it.'
    }
    [System.IO.File]::Delete($wizardLaunchProofPath)
}
$setupLifecycleState = Get-Content -LiteralPath $setupStatePath -Raw | ConvertFrom-Json
$setupOperationId = [string]$setupLifecycleState.SetupOperationId
if ([string]$setupLifecycleState.InstallationId -cne $InstallationId -or
    $setupOperationId -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$') {
    throw 'The Central Setup lifecycle state does not match the exact InstallationId/SetupOperationId required for Wizard launch.'
}
Write-Output $setupStateMarkers[0]

# Bind the persisted InstallationId to the already-protected API config.
if (-not (Test-Path -LiteralPath $networkConfigPath -PathType Leaf)) { throw 'The HTTPS API network configuration is missing.' }
$config = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
if ($null -eq $config.PSObject.Properties['IdentityAccess'] -or $null -eq $config.IdentityAccess) {
    $config | Add-Member -MemberType NoteProperty -Name IdentityAccess -Value ([pscustomobject]@{}) -Force
}
$identityAccess = $config.IdentityAccess
if ($null -eq $identityAccess.PSObject.Properties['O46Bootstrap'] -or $null -eq $identityAccess.O46Bootstrap) {
    $identityAccess | Add-Member -MemberType NoteProperty -Name O46Bootstrap -Value ([pscustomobject]@{}) -Force
}
$bootstrap = $identityAccess.O46Bootstrap
$installationIdProperty = $bootstrap.PSObject.Properties['InstallationId']
$existingId = if ($null -eq $installationIdProperty) { '' } else { [string]$installationIdProperty.Value }
if (-not [string]::IsNullOrWhiteSpace($existingId) -and $existingId -cne $InstallationId) {
    throw 'The existing API O-46 binding belongs to another InstallationId; Setup will not replace it.'
}
if ($null -eq $installationIdProperty) {
    $bootstrap | Add-Member -MemberType NoteProperty -Name InstallationId -Value $InstallationId
} else {
    $bootstrap.InstallationId = $InstallationId
}
foreach ($flag in @('EnablePipe','ShowWizard')) {
    $property = $bootstrap.PSObject.Properties[$flag]
    if ($null -eq $property) { $bootstrap | Add-Member -MemberType NoteProperty -Name $flag -Value $false }
    elseif ($property.Value -isnot [bool]) { throw ('The existing O-46 ' + $flag + ' setting is not Boolean.') }
    else { $bootstrap.$flag = $false }
}
$existingOperatorSid = [string]$bootstrap.AuthorizedOperatorSid
if (-not [string]::IsNullOrWhiteSpace($existingOperatorSid) -and $existingOperatorSid -cne $authorizedOperatorSid) {
    throw 'The existing O-46 authorized operator SID differs from the original Setup identity; Setup will not replace it.'
}
$tmpConfig = $networkConfigPath + '.' + [Guid]::NewGuid().ToString('N') + '.tmp'
try {
    [System.IO.File]::WriteAllText($tmpConfig, ($config | ConvertTo-Json -Depth 16), [System.Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $tmpConfig -Destination $networkConfigPath -Force -ErrorAction Stop
} finally {
    if (Test-Path -LiteralPath $tmpConfig -PathType Leaf) { Remove-Item -LiteralPath $tmpConfig -Force -ErrorAction SilentlyContinue }
}
$readback = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
$actual = $readback.IdentityAccess.O46Bootstrap
if ([string]$actual.InstallationId -cne $InstallationId -or $actual.EnablePipe -isnot [bool] -or [bool]$actual.EnablePipe -or $actual.ShowWizard -isnot [bool] -or [bool]$actual.ShowWizard) {
    throw 'The machine-local O-46 API binding did not pass exact readback with Pipe and Wizard temporarily disabled.'
}
Set-DesktopWizardConfiguration -Enabled:$false -SecurityProfile:''
$serviceSid = [System.Security.Principal.NTAccount]::new('NT SERVICE', $ServiceName).Translate([System.Security.Principal.SecurityIdentifier])

# Configure-MDGsmNetwork.ps1 has already replaced the network directory DACL
# with the exact SYSTEM/Administrators/MDGsmApi Service-SID contract and made
# it inheritance-protected. The API config temp file is created in that same
# directory and atomically renamed into place without setting any explicit ACEs,
# so Windows supplies the same inherited read-only Service-SID boundary.
$networkDirectory = [System.IO.DirectoryInfo]::new($networkRoot)
if (-not $networkDirectory.Exists -or
    (($networkDirectory.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)) {
    throw 'The protected API network directory is missing or is a reparse point.'
}
$icacls = Join-Path $env:windir 'System32\icacls.exe'
$aclValidation = @(& $icacls $networkRoot '/verify' 2>&1)
$aclValidationExitCode = $LASTEXITCODE
if ($aclValidationExitCode -ne 0) {
    throw 'The API network directory DACL failed Windows ACL canonicality validation.'
}


# Product Owner decision 2026-12-10:
# A physical PCP/TPM run is no longer a prerequisite for starting the first-run
# Owner Wizard. A genuinely new installation therefore proposes the explicitly
# rollbackable Software KSP profile, even when Windows reports a TPM present.
# The LocalSystem selector still preserves any existing immutable profile
# choice; this is not a silent downgrade of an already selected Hardware profile.
$candidate = 'SOFTWARE_KSP_ROLLBACKABLE'

$selection = @(Invoke-O46SystemCli '--select-o46-security-profile' @($InstallationId, $serviceSid.Value, $candidate))
$selectedMarkers = @($selection | Where-Object { $_ -ceq 'O46_SECURITY_PROFILE=SOFTWARE_KSP_ROLLBACKABLE' -or $_ -ceq 'O46_SECURITY_PROFILE=HARDWARE_PCP_TPM' })
$selectedInstallation = @($selection | Where-Object { $_ -ceq ('O46_INSTALLATION_ID=' + $InstallationId) })
if ($selectedMarkers.Count -ne 1 -or $selectedInstallation.Count -ne 1) { throw 'The immutable O-46 provider choice did not pass exact SYSTEM selection/readback.' }
$selected = [string]$selectedMarkers[0]
if ($selected -ceq 'O46_SECURITY_PROFILE=HARDWARE_PCP_TPM') {
    $provision = @(Invoke-O46SystemCli '--provision-o46-tpm' @($InstallationId, $SetupSid))
} else {
    $provision = @(Invoke-O46SystemCli '--provision-o46-software-security-profile' @($InstallationId, $serviceSid.Value))
}
$provisionMarkers = @($provision | Where-Object { $_ -ceq $selected })
$provisionInstallation = @($provision | Where-Object { $_ -ceq ('O46_INSTALLATION_ID=' + $InstallationId) })
if ($provisionMarkers.Count -ne 1 -or $provisionInstallation.Count -ne 1) { throw 'O-46 provisioning did not return exact immutable profile evidence.' }
$validation = @(Invoke-O46SystemCli '--validate-o46-security-profile' @($InstallationId, $serviceSid.Value))
$validatedKind = if ($selected -ceq 'O46_SECURITY_PROFILE=SOFTWARE_KSP_ROLLBACKABLE') { 'O46_SECURITY_PROFILE=SoftwareKsp' } else { 'O46_SECURITY_PROFILE=HardwarePcpTpm' }
$validatedProfile = @($validation | Where-Object { $_ -ceq $validatedKind })
$validatedInstallation = @($validation | Where-Object { $_ -ceq ('O46_INSTALLATION_ID=' + $InstallationId) })
if ($validatedProfile.Count -ne 1 -or $validatedInstallation.Count -ne 1) { throw 'O-46 profile exact readback validation failed; API startup remains blocked.' }

# Open the one-time endpoint only after the selected Journal keys, counter and
# immutable profile have all passed LocalSystem provisioning and exact readback.
# The operator SID is the original Setup identity, not a caller-supplied value.
$finalConfig = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
$finalBootstrap = $finalConfig.IdentityAccess.O46Bootstrap
foreach ($entry in @(
    [pscustomobject]@{ Name = 'InstallationId'; Value = $InstallationId },
    [pscustomobject]@{ Name = 'AuthorizedOperatorSid'; Value = $authorizedOperatorSid },
    [pscustomobject]@{ Name = 'SecurityProfile'; Value = $selected }
)) {
    $property = $finalBootstrap.PSObject.Properties[$entry.Name]
    if ($null -eq $property) {
        $finalBootstrap | Add-Member -MemberType NoteProperty -Name $entry.Name -Value $entry.Value
    } else {
        $property.Value = $entry.Value
    }
}
$finalBootstrap.EnablePipe = $true
$finalBootstrap.ShowWizard = $true
Set-O46JsonConfigurationAtomically -DestinationPath $networkConfigPath -JsonContent ($finalConfig | ConvertTo-Json -Depth 16) -Validator {
    param($finalReadback)
    $finalActual = $finalReadback.IdentityAccess.O46Bootstrap
    if ([string]$finalActual.InstallationId -cne $InstallationId -or
        [string]$finalActual.AuthorizedOperatorSid -cne $authorizedOperatorSid -or
        [string]$finalActual.SecurityProfile -cne $selected -or
        $finalActual.EnablePipe -isnot [bool] -or -not [bool]$finalActual.EnablePipe -or
        $finalActual.ShowWizard -isnot [bool] -or -not [bool]$finalActual.ShowWizard) {
        throw 'The final protected API O-46 binding failed exact Pipe/Wizard/operator/profile readback.'
    }
}

Set-DesktopWizardConfiguration -Enabled:$true -SecurityProfile:$selected

# Create the launch receipt only after both protected API settings and packaged
# Desktop settings have passed exact readback. Inno consumes this explicit
# evidence, avoiding any dependency on JSON whitespace/serialization.
$wizardProofLines = @(
    'O46_WIZARD_READY_V1',
    ('InstallationId=' + $InstallationId),
    ('SetupOperationId=' + $setupOperationId),
    ('AuthorizedOperatorSid=' + $authorizedOperatorSid),
    ('SecurityProfile=' + $selected),
    'EnablePipe=true',
    'ShowWizard=true',
    'DesktopWizard=true'
)
$wizardProofContent = [string]::Join([System.Environment]::NewLine, $wizardProofLines) + [System.Environment]::NewLine
$wizardProofBytes = [System.Text.UTF8Encoding]::new($false).GetBytes($wizardProofContent)
$wizardProofStream = $null
try {
    $wizardProofStream = [System.IO.FileStream]::new(
        $wizardLaunchProofPath,
        [System.IO.FileMode]::CreateNew,
        [System.IO.FileAccess]::Write,
        [System.IO.FileShare]::None,
        4096,
        [System.IO.FileOptions]::WriteThrough)
    $wizardProofStream.Write($wizardProofBytes, 0, $wizardProofBytes.Length)
    $wizardProofStream.Flush($true)
} finally {
    if ($null -ne $wizardProofStream) { $wizardProofStream.Dispose() }
}
$wizardProofReadback = [System.IO.File]::ReadAllText(
    $wizardLaunchProofPath, [System.Text.UTF8Encoding]::new($false))
if (-not [string]::Equals($wizardProofReadback, $wizardProofContent, [StringComparison]::Ordinal)) {
    [System.IO.File]::Delete($wizardLaunchProofPath)
    throw 'The durable first-run Wizard readiness receipt failed exact readback.'
}
Write-Output 'O46_WIZARD_LAUNCH_READY=VERIFIED'
Write-Output $selected
Write-Output ('O46_INSTALLATION_ID=' + $InstallationId)
Write-Output 'O46_OWNER_BOOTSTRAP=ENABLED_LOCAL_ONLY'
) {
    throw 'The Central Setup lifecycle state does not match the exact InstallationId/SetupOperationId required for Wizard launch.'
}
Write-Output $setupStateMarkers[0]

# Bind the persisted InstallationId to the already-protected API config.
if (-not (Test-Path -LiteralPath $networkConfigPath -PathType Leaf)) { throw 'The HTTPS API network configuration is missing.' }
$config = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
if ($null -eq $config.PSObject.Properties['IdentityAccess'] -or $null -eq $config.IdentityAccess) {
    $config | Add-Member -MemberType NoteProperty -Name IdentityAccess -Value ([pscustomobject]@{}) -Force
}
$identityAccess = $config.IdentityAccess
if ($null -eq $identityAccess.PSObject.Properties['O46Bootstrap'] -or $null -eq $identityAccess.O46Bootstrap) {
    $identityAccess | Add-Member -MemberType NoteProperty -Name O46Bootstrap -Value ([pscustomobject]@{}) -Force
}
$bootstrap = $identityAccess.O46Bootstrap
$installationIdProperty = $bootstrap.PSObject.Properties['InstallationId']
$existingId = if ($null -eq $installationIdProperty) { '' } else { [string]$installationIdProperty.Value }
if (-not [string]::IsNullOrWhiteSpace($existingId) -and $existingId -cne $InstallationId) {
    throw 'The existing API O-46 binding belongs to another InstallationId; Setup will not replace it.'
}
if ($null -eq $installationIdProperty) {
    $bootstrap | Add-Member -MemberType NoteProperty -Name InstallationId -Value $InstallationId
} else {
    $bootstrap.InstallationId = $InstallationId
}
foreach ($flag in @('EnablePipe','ShowWizard')) {
    $property = $bootstrap.PSObject.Properties[$flag]
    if ($null -eq $property) { $bootstrap | Add-Member -MemberType NoteProperty -Name $flag -Value $false }
    elseif ($property.Value -isnot [bool]) { throw ('The existing O-46 ' + $flag + ' setting is not Boolean.') }
    else { $bootstrap.$flag = $false }
}
$existingOperatorSid = [string]$bootstrap.AuthorizedOperatorSid
if (-not [string]::IsNullOrWhiteSpace($existingOperatorSid) -and $existingOperatorSid -cne $authorizedOperatorSid) {
    throw 'The existing O-46 authorized operator SID differs from the original Setup identity; Setup will not replace it.'
}
$tmpConfig = $networkConfigPath + '.' + [Guid]::NewGuid().ToString('N') + '.tmp'
try {
    [System.IO.File]::WriteAllText($tmpConfig, ($config | ConvertTo-Json -Depth 16), [System.Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $tmpConfig -Destination $networkConfigPath -Force -ErrorAction Stop
} finally {
    if (Test-Path -LiteralPath $tmpConfig -PathType Leaf) { Remove-Item -LiteralPath $tmpConfig -Force -ErrorAction SilentlyContinue }
}
$readback = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
$actual = $readback.IdentityAccess.O46Bootstrap
if ([string]$actual.InstallationId -cne $InstallationId -or $actual.EnablePipe -isnot [bool] -or [bool]$actual.EnablePipe -or $actual.ShowWizard -isnot [bool] -or [bool]$actual.ShowWizard) {
    throw 'The machine-local O-46 API binding did not pass exact readback with Pipe and Wizard temporarily disabled.'
}
Set-DesktopWizardConfiguration -Enabled:$false -SecurityProfile:''
$serviceSid = [System.Security.Principal.NTAccount]::new('NT SERVICE', $ServiceName).Translate([System.Security.Principal.SecurityIdentifier])

# Configure-MDGsmNetwork.ps1 has already replaced the network directory DACL
# with the exact SYSTEM/Administrators/MDGsmApi Service-SID contract and made
# it inheritance-protected. The API config temp file is created in that same
# directory and atomically renamed into place without setting any explicit ACEs,
# so Windows supplies the same inherited read-only Service-SID boundary.
$networkDirectory = [System.IO.DirectoryInfo]::new($networkRoot)
if (-not $networkDirectory.Exists -or
    (($networkDirectory.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)) {
    throw 'The protected API network directory is missing or is a reparse point.'
}
$icacls = Join-Path $env:windir 'System32\icacls.exe'
$aclValidation = @(& $icacls $networkRoot '/verify' 2>&1)
$aclValidationExitCode = $LASTEXITCODE
if ($aclValidationExitCode -ne 0) {
    throw 'The API network directory DACL failed Windows ACL canonicality validation.'
}


# Product Owner decision 2026-12-10:
# A physical PCP/TPM run is no longer a prerequisite for starting the first-run
# Owner Wizard. A genuinely new installation therefore proposes the explicitly
# rollbackable Software KSP profile, even when Windows reports a TPM present.
# The LocalSystem selector still preserves any existing immutable profile
# choice; this is not a silent downgrade of an already selected Hardware profile.
$candidate = 'SOFTWARE_KSP_ROLLBACKABLE'

$selection = @(Invoke-O46SystemCli '--select-o46-security-profile' @($InstallationId, $serviceSid.Value, $candidate))
$selectedMarkers = @($selection | Where-Object { $_ -ceq 'O46_SECURITY_PROFILE=SOFTWARE_KSP_ROLLBACKABLE' -or $_ -ceq 'O46_SECURITY_PROFILE=HARDWARE_PCP_TPM' })
$selectedInstallation = @($selection | Where-Object { $_ -ceq ('O46_INSTALLATION_ID=' + $InstallationId) })
if ($selectedMarkers.Count -ne 1 -or $selectedInstallation.Count -ne 1) { throw 'The immutable O-46 provider choice did not pass exact SYSTEM selection/readback.' }
$selected = [string]$selectedMarkers[0]
if ($selected -ceq 'O46_SECURITY_PROFILE=HARDWARE_PCP_TPM') {
    $provision = @(Invoke-O46SystemCli '--provision-o46-tpm' @($InstallationId, $SetupSid))
} else {
    $provision = @(Invoke-O46SystemCli '--provision-o46-software-security-profile' @($InstallationId, $serviceSid.Value))
}
$provisionMarkers = @($provision | Where-Object { $_ -ceq $selected })
$provisionInstallation = @($provision | Where-Object { $_ -ceq ('O46_INSTALLATION_ID=' + $InstallationId) })
if ($provisionMarkers.Count -ne 1 -or $provisionInstallation.Count -ne 1) { throw 'O-46 provisioning did not return exact immutable profile evidence.' }
$validation = @(Invoke-O46SystemCli '--validate-o46-security-profile' @($InstallationId, $serviceSid.Value))
$validatedKind = if ($selected -ceq 'O46_SECURITY_PROFILE=SOFTWARE_KSP_ROLLBACKABLE') { 'O46_SECURITY_PROFILE=SoftwareKsp' } else { 'O46_SECURITY_PROFILE=HardwarePcpTpm' }
$validatedProfile = @($validation | Where-Object { $_ -ceq $validatedKind })
$validatedInstallation = @($validation | Where-Object { $_ -ceq ('O46_INSTALLATION_ID=' + $InstallationId) })
if ($validatedProfile.Count -ne 1 -or $validatedInstallation.Count -ne 1) { throw 'O-46 profile exact readback validation failed; API startup remains blocked.' }

# Open the one-time endpoint only after the selected Journal keys, counter and
# immutable profile have all passed LocalSystem provisioning and exact readback.
# The operator SID is the original Setup identity, not a caller-supplied value.
$finalConfig = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
$finalBootstrap = $finalConfig.IdentityAccess.O46Bootstrap
foreach ($entry in @(
    [pscustomobject]@{ Name = 'InstallationId'; Value = $InstallationId },
    [pscustomobject]@{ Name = 'AuthorizedOperatorSid'; Value = $authorizedOperatorSid },
    [pscustomobject]@{ Name = 'SecurityProfile'; Value = $selected }
)) {
    $property = $finalBootstrap.PSObject.Properties[$entry.Name]
    if ($null -eq $property) {
        $finalBootstrap | Add-Member -MemberType NoteProperty -Name $entry.Name -Value $entry.Value
    } else {
        $property.Value = $entry.Value
    }
}
$finalBootstrap.EnablePipe = $true
$finalBootstrap.ShowWizard = $true
Set-O46JsonConfigurationAtomically -DestinationPath $networkConfigPath -JsonContent ($finalConfig | ConvertTo-Json -Depth 16) -Validator {
    param($finalReadback)
    $finalActual = $finalReadback.IdentityAccess.O46Bootstrap
    if ([string]$finalActual.InstallationId -cne $InstallationId -or
        [string]$finalActual.AuthorizedOperatorSid -cne $authorizedOperatorSid -or
        [string]$finalActual.SecurityProfile -cne $selected -or
        $finalActual.EnablePipe -isnot [bool] -or -not [bool]$finalActual.EnablePipe -or
        $finalActual.ShowWizard -isnot [bool] -or -not [bool]$finalActual.ShowWizard) {
        throw 'The final protected API O-46 binding failed exact Pipe/Wizard/operator/profile readback.'
    }
}

Set-DesktopWizardConfiguration -Enabled:$true -SecurityProfile:$selected

# Create the launch receipt only after exact readback of both the protected API
# flags and the packaged Desktop settings. The parent directory was created
# and ACL-validated by the LocalSystem lifecycle initializer.
$wizardProofLines = @(
    'O46_WIZARD_READY_V1',
    ('InstallationId=' + $InstallationId),
    ('SetupOperationId=' + $setupOperationId),
    ('AuthorizedOperatorSid=' + $authorizedOperatorSid),
    ('SecurityProfile=' + $selected),
    'EnablePipe=true',
    'ShowWizard=true',
    'DesktopWizard=true'
)
$wizardProofContent = [string]::Join([System.Environment]::NewLine, $wizardProofLines) + [System.Environment]::NewLine
$wizardProofBytes = [System.Text.UTF8Encoding]::new($false).GetBytes($wizardProofContent)
$wizardProofStream = $null
try {
    $wizardProofStream = [System.IO.FileStream]::new(
        $wizardLaunchProofPath,
        [System.IO.FileMode]::CreateNew,
        [System.IO.FileAccess]::Write,
        [System.IO.FileShare]::None,
        4096,
        [System.IO.FileOptions]::WriteThrough)
    $wizardProofStream.Write($wizardProofBytes, 0, $wizardProofBytes.Length)
    $wizardProofStream.Flush($true)
} finally {
    if ($null -ne $wizardProofStream) { $wizardProofStream.Dispose() }
    [System.Array]::Clear($wizardProofBytes, 0, $wizardProofBytes.Length)
}
$wizardProofReadback = [System.IO.File]::ReadAllText(
    $wizardLaunchProofPath, [System.Text.UTF8Encoding]::new($false))
if (-not [string]::Equals($wizardProofReadback, $wizardProofContent, [StringComparison]::Ordinal)) {
    [System.IO.File]::Delete($wizardLaunchProofPath)
    throw 'The durable first-run Wizard readiness receipt failed exact readback.'
}
Write-Output 'O46_WIZARD_LAUNCH_READY=VERIFIED'
Write-Output $selected
Write-Output ('O46_INSTALLATION_ID=' + $InstallationId)
Write-Output 'O46_OWNER_BOOTSTRAP=ENABLED_LOCAL_ONLY'
