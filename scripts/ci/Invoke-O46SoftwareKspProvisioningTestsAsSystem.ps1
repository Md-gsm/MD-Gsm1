[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string] $Workspace,
    [Parameter(Mandatory = $true)]
    [string] $DotNetPath,
    [Parameter(Mandatory = $true)]
    [string] $TestProject,
    [Parameter(Mandatory = $true)]
    [string] $ResultsDirectory
)

$ErrorActionPreference = 'Stop'
$taskName = 'MDGsm-O46-SoftwareKsp-' + [guid]::NewGuid().ToString('N')
$runnerScript = Join-Path $env:RUNNER_TEMP ($taskName + '.ps1')
$logPath = Join-Path $env:RUNNER_TEMP ($taskName + '.log')
$statusPath = Join-Path $env:RUNNER_TEMP ($taskName + '.exit')
$powerShellPath = Join-Path $PSHOME 'pwsh.exe'
if (-not (Test-Path -LiteralPath $powerShellPath -PathType Leaf)) {
    $powerShellPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
}
if (-not (Test-Path -LiteralPath $powerShellPath -PathType Leaf)) {
    throw 'No supported PowerShell executable was found for the LocalSystem test task.'
}

function ConvertTo-PowerShellLiteral([string] $Value) {
    return "'" + $Value.Replace("'", "''") + "'"
}

$workspaceLiteral = ConvertTo-PowerShellLiteral (Resolve-Path -LiteralPath $Workspace).Path
$dotnetLiteral = ConvertTo-PowerShellLiteral (Resolve-Path -LiteralPath $DotNetPath).Path
$projectLiteral = ConvertTo-PowerShellLiteral $TestProject
$resultsLiteral = ConvertTo-PowerShellLiteral ([IO.Path]::GetFullPath($ResultsDirectory))
$probeIdLiteral = ConvertTo-PowerShellLiteral ([guid]::NewGuid().ToString('N'))
$logLiteral = ConvertTo-PowerShellLiteral $logPath
$statusLiteral = ConvertTo-PowerShellLiteral $statusPath

$innerScript = @'
$ErrorActionPreference = 'Stop'
try {
    Set-Location -LiteralPath __WORKSPACE__
    $env:O46_SOFTWARE_KSP_SERVICE_PROBE = __PROBE_ID__
    & __DOTNET__ test __PROJECT__ --configuration Release --no-build --no-restore --filter 'FullyQualifiedName~O46WindowsSoftwareKspJournalKeyProvisionerTests|FullyQualifiedName~O46WindowsSoftwareKspServiceIdentityTests' --logger 'console;verbosity=normal' --logger 'trx;LogFileName=o46-software-ksp-provisioning.trx' --results-directory __RESULTS__ *> __LOG__
    $exitCode = $LASTEXITCODE
}
catch {
    $_ | Out-File -LiteralPath __LOG__ -Append -Encoding utf8
    $exitCode = 1
}
[IO.File]::WriteAllText(__STATUS__, [string]$exitCode, [Text.Encoding]::ASCII)
exit $exitCode
'@

$innerScript = $innerScript.Replace('__WORKSPACE__', $workspaceLiteral).
    Replace('__DOTNET__', $dotnetLiteral).
    Replace('__PROJECT__', $projectLiteral).
    Replace('__RESULTS__', $resultsLiteral).
    Replace('__PROBE_ID__', $probeIdLiteral).
    Replace('__LOG__', $logLiteral).
    Replace('__STATUS__', $statusLiteral)
Set-Content -LiteralPath $runnerScript -Value $innerScript -Encoding UTF8

$action = New-ScheduledTaskAction -Execute $powerShellPath -Argument (
    '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $runnerScript + '"'
)
$principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 5) -StartWhenAvailable
$taskRegistered = $false

try {
    Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal -Settings $settings -Force | Out-Null
    $taskRegistered = $true
    Start-ScheduledTask -TaskName $taskName

    $deadline = [DateTime]::UtcNow.AddMinutes(4)
    while (-not (Test-Path -LiteralPath $statusPath)) {
        if ([DateTime]::UtcNow -ge $deadline) {
            try { Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue } catch { }
            throw 'The LocalSystem Software KSP provisioning test did not publish an exit status before timeout.'
        }
        Start-Sleep -Seconds 1
    }

    $output = if (Test-Path -LiteralPath $logPath) { Get-Content -LiteralPath $logPath -Raw } else { '' }
    if (-not [string]::IsNullOrWhiteSpace($output)) { Write-Output $output }

    $exitCode = [int](Get-Content -LiteralPath $statusPath -Raw)
    if ($exitCode -ne 0) {
        throw "The LocalSystem Software KSP provisioning tests failed with exit code $exitCode."
    }
}
finally {
    if ($taskRegistered) {
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
    }
    Remove-Item -LiteralPath $runnerScript -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $statusPath -Force -ErrorAction SilentlyContinue
}
