[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$results = Join-Path $root 'TestResults'
New-Item -ItemType Directory -Path $results -Force | Out-Null

try {
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    if ($null -eq $identity.User -or $identity.User.Value -ne 'S-1-5-18') {
        throw 'Run this hardware proof only as LocalSystem on the isolated TPM lab runner.'
    }

    $tpm = Get-Tpm -ErrorAction Stop
    if (-not $tpm.TpmPresent -or -not $tpm.TpmReady -or
        $tpm.SpecVersion -notmatch '(^|[, ]+)2\.0([, ]|$)') {
        throw "A ready TPM 2.0 is required. Present=$($tpm.TpmPresent); Ready=$($tpm.TpmReady); Spec=$($tpm.SpecVersion)."
    }

    if (Get-Service -Name 'MDGsmApi' -ErrorAction SilentlyContinue) {
        throw 'The isolated TPM proof runner already has an MDGsmApi service. Refusing to modify or replace it.'
    }

    $runId = "$env:GITHUB_RUN_ID-$env:GITHUB_RUN_ATTEMPT"
    if ([string]::IsNullOrWhiteSpace($env:GITHUB_RUN_ID)) {
        $runId = [guid]::NewGuid().ToString('N')
    }
    $runId = ($runId -replace '[^A-Za-z0-9-]', '')
    if ($runId.Length -gt 32) { $runId = $runId.Substring(0, 32) }

    $env:O46_PCP_PROBE_ID = $runId

    Write-Output "Runner: $($identity.Name) / $($identity.User.Value)"
    Write-Output "Windows: $((Get-CimInstance Win32_OperatingSystem).Caption)"
    Write-Output "TPM: present=$($tpm.TpmPresent); ready=$($tpm.TpmReady); spec=$($tpm.SpecVersion)"
    Write-Output 'The test creates and removes only a disposable MDGsmApi LocalService service and two PCP machine keys; it issues no TPM NV commands.'

    Push-Location $root
    try {
        $arguments = @(
            'test'
            'tests/MDGsm.Domain.Tests/MDGsm.Domain.Tests.csproj'
            '--configuration'
            'Release'
            '--filter'
            'FullyQualifiedName~O46WindowsPcpHardwareProbeTests'
            '--logger'
            'console;verbosity=normal'
            '--logger'
            'trx;LogFileName=o46-pcp-hardware-probe.trx'
            '--results-directory'
            $results
        )
        & dotnet @arguments
        if ($LASTEXITCODE -ne 0) { throw "PCP hardware probe failed; dotnet exit code $LASTEXITCODE." }
    }
    finally {
        Pop-Location
    }
} catch {
    throw
}
