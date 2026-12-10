[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string] $InstallDirectory,
    [Parameter(Mandatory = $true)][string] $InstallationId,
    [Parameter(Mandatory = $true)][string] $SetupSid,
    [string] $ServiceName = 'MDGsmApi'
)
$ErrorActionPreference = 'Stop'
$apiExe = Join-Path $InstallDirectory 'Api\MDGsm.Api.exe'
$networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
$journalDirectory = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\IdentityAccess\O46\Journal') ([Guid]::ParseExact($InstallationId, 'D').ToString('N'))
$choicePath = Join-Path $journalDirectory 'security-profile.choice.o46'
$profilePath = Join-Path $journalDirectory 'security-profile.o46'

if ($InstallationId -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$') {
    throw 'O-46 requires the exact persisted RFC 9562 UUIDv7 InstallationId.'
}
$null = [System.Security.Principal.SecurityIdentifier]::new($SetupSid)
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

# Initialize or verify the immutable first-run state under LocalSystem so
# the protected directory/file can retain SYSTEM ownership without requiring
# the interactive administrator token to carry SeRestorePrivilege.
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
    elseif ($property.Value -isnot [bool] -or [bool]$property.Value) { throw ('The existing O-46 ' + $flag + ' setting is not the approved disabled state.') }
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
    throw 'The machine-local O-46 API binding did not pass exact readback with Pipe and Wizard disabled.'
}
$serviceSid = [System.Security.Principal.NTAccount]::new('NT SERVICE', $ServiceName).Translate([System.Security.Principal.SecurityIdentifier])
$acl = Get-Acl -LiteralPath $networkConfigPath
$rules = @($acl.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]))
if ($acl.AreAccessRulesProtected -or $rules.Count -ne 3) { throw 'The API network configuration does not inherit the exact Service-SID-only access boundary.' }
$rights = @{}
foreach ($rule in $rules) {
    if (-not $rule.IsInherited -or $rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow) { throw 'The API network configuration contains an explicit or denied access rule.' }
    $rights[$rule.IdentityReference.Value] = [int]$rule.FileSystemRights
}
$full = [int][System.Security.AccessControl.FileSystemRights]::FullControl
$read = [int][System.Security.AccessControl.FileSystemRights]::ReadAndExecute
$write = [int]([System.Security.AccessControl.FileSystemRights]::WriteData -bor [System.Security.AccessControl.FileSystemRights]::AppendData -bor [System.Security.AccessControl.FileSystemRights]::WriteExtendedAttributes -bor [System.Security.AccessControl.FileSystemRights]::WriteAttributes -bor [System.Security.AccessControl.FileSystemRights]::Delete -bor [System.Security.AccessControl.FileSystemRights]::DeleteSubdirectoriesAndFiles -bor [System.Security.AccessControl.FileSystemRights]::ChangePermissions -bor [System.Security.AccessControl.FileSystemRights]::TakeOwnership)
if ($rights['S-1-5-18'] -ne $full -or $rights['S-1-5-32-544'] -ne $full -or -not $rights.ContainsKey($serviceSid.Value) -or (($rights[$serviceSid.Value] -band $read) -ne $read) -or (($rights[$serviceSid.Value] -band $write) -ne 0)) {
    throw 'The API Service SID must retain inherited read-only access to the machine-local O-46 binding.'
}

# An existing durable choice wins over any new TPM observation.
if ((Test-Path -LiteralPath $choicePath) -or (Test-Path -LiteralPath $profilePath)) {
    $candidate = 'SOFTWARE_KSP_ROLLBACKABLE'
} else {
    try {
        $tpm = @(Get-Tpm -ErrorAction Stop)
        if ($tpm.Count -ne 1 -or $null -eq $tpm[0].PSObject.Properties['TpmPresent'] -or $null -eq $tpm[0].PSObject.Properties['TpmReady']) {
            throw 'Windows Get-Tpm did not return one complete presence/readiness record.'
        }
        if (-not [bool]$tpm[0].TpmPresent -or -not [bool]$tpm[0].TpmReady) {
            $candidate = 'SOFTWARE_KSP_ROLLBACKABLE'
        } else {
            $records = @(Get-CimInstance -Namespace 'root/CIMV2/Security/MicrosoftTpm' -ClassName 'Win32_Tpm' -ErrorAction Stop)
            if ($records.Count -ne 1 -or $null -eq $records[0].PSObject.Properties['SpecVersion'] -or [string]::IsNullOrWhiteSpace([string]$records[0].SpecVersion)) {
                throw 'A present and ready TPM could not be uniquely identified by its specification version.'
            }
            $candidate = if ([string]$records[0].SpecVersion -match '^\s*2\.0(?:\s*[,;]|\s*$)') { 'HARDWARE_PCP_TPM' } else { 'SOFTWARE_KSP_ROLLBACKABLE' }
        }
    } catch {
        throw ('TPM capability detection failed before a durable profile choice existed; Setup fails closed. ' + $_.Exception.GetType().Name)
    }
}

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
Write-Output $selected
Write-Output ('O46_INSTALLATION_ID=' + $InstallationId)
