[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string] $InstallDirectory
)

$ErrorActionPreference = 'Stop'
$desktopPath = Join-Path $InstallDirectory 'MDGsm.Desktop.exe'
$configPath = Join-Path $InstallDirectory 'appsettings.json'

if (-not (Test-Path -LiteralPath $desktopPath -PathType Leaf)) {
    throw "Installed Persons Desktop executable is missing: $desktopPath"
}
if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) {
    throw "Installed Desktop API configuration is missing: $configPath"
}

$config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
$baseUrl = [string] $config.Api.BaseUrl
$timeoutSeconds = [int] $config.Api.TimeoutSeconds
$uri = $null
if (-not [Uri]::TryCreate($baseUrl, [UriKind]::Absolute, [ref] $uri)) {
    throw 'Installed Desktop API BaseUrl is not an absolute URI.'
}
$isHttpLoopback = $uri.Scheme -eq 'http' -and $uri.IsLoopback
if (($uri.Scheme -ne 'https' -and -not $isHttpLoopback) -or
    -not [string]::IsNullOrEmpty($uri.UserInfo) -or
    -not [string]::IsNullOrEmpty($uri.Query) -or
    -not [string]::IsNullOrEmpty($uri.Fragment)) {
    throw 'Installed Desktop API endpoint violates the HTTPS/loopback-only policy or embeds credentials/query/fragment.'
}
if ($timeoutSeconds -lt 1 -or $timeoutSeconds -gt 60) {
    throw 'Installed Desktop API TimeoutSeconds must be between 1 and 60.'
}
Write-Host "PASS: installed API endpoint policy validated ($($uri.Scheme), loopback=$($uri.IsLoopback)); no remote listener was enabled."

$process = $null
try {
    $process = Start-Process -FilePath $desktopPath -WorkingDirectory $InstallDirectory -PassThru
    $deadline = (Get-Date).AddSeconds(30)
    do {
        Start-Sleep -Milliseconds 500
        $process.Refresh()
        if ($process.HasExited) {
            throw "Installed Desktop exited during startup with code $($process.ExitCode)."
        }
    } while ($process.MainWindowHandle -eq 0 -and (Get-Date) -lt $deadline)

    $process.Refresh()
    if ($process.MainWindowHandle -eq 0) {
        throw 'Installed Desktop did not create a visible WPF main window within 30 seconds.'
    }
    if ([string]::IsNullOrWhiteSpace($process.MainWindowTitle) -or
        $process.MainWindowTitle -notmatch 'MD-Gsm') {
        throw "Installed Desktop main-window title was unexpected: '$($process.MainWindowTitle)'."
    }

    Write-Host "PASS: installed WPF Desktop started from Program Files and created its main window: $($process.MainWindowTitle)"
}
finally {
    if ($null -ne $process) {
        $process.Refresh()
        if (-not $process.HasExited) {
            [void] $process.CloseMainWindow()
            if (-not $process.WaitForExit(10000)) {
                Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
                $process.WaitForExit()
            }
        }
    }
}
