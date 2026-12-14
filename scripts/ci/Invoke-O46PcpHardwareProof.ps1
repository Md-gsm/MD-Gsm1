[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$results = Join-Path $root 'TestResults'
New-Item -ItemType Directory -Path $results -Force | Out-Null
$statusPath = Join-Path $results 'o46-pcp-hardware-probe-status.json'

function Write-ProbeStatus([string] $Status, [string] $Reason) {
    $payload = [ordered]@{
        schemaVersion = 1
        status = $Status
        reason = $Reason
        runner = $env:RUNNER_NAME
        operatingSystem = [System.Environment]::OSVersion.VersionString
        timestampUtc = [DateTimeOffset]::UtcNow.ToString('O')
        tpmNvProvisioning = 'NOT_TESTED'
        productionActivation = 'NOT_AUTHORIZED_BY_CI'
    } | ConvertTo-Json -Depth 4
    [System.IO.File]::WriteAllText(
        $statusPath,
        $payload,
        [System.Text.UTF8Encoding]::new($false))

    if (-not [string]::IsNullOrWhiteSpace($env:GITHUB_OUTPUT)) {
        "qualification=$Status" | Add-Content -LiteralPath $env:GITHUB_OUTPUT
    }
    if (-not [string]::IsNullOrWhiteSpace($env:GITHUB_STEP_SUMMARY)) {
        @(
            '## O-46 PCP/CNG hosted-runner qualification'
            ''
            "**Result:** $Status"
            ''
            "**Reason:** $Reason"
            ''
            'TPM NV provisioning and production activation were not performed by this workflow.'
        ) | Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY
    }
    Write-Output "O46_PCP_CNG_QUALIFICATION=$Status"
    Write-Output "O46_PCP_CNG_REASON=$Reason"
}

try {
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [System.Security.Principal.WindowsPrincipal]::new($identity)
    if ($null -eq $identity.User -or
        -not $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'The hosted Windows Actions runner did not provide an elevated administrator token; PCP key creation and disposable SCM service tests cannot run.'
    }

    Write-Output "Runner identity: $($identity.Name) / $($identity.User.Value)"
    Write-Output "Windows: $((Get-CimInstance Win32_OperatingSystem).Caption)"

    $tpm = $null
    $tpmError = $null
    try {
        $tpm = Get-Tpm -ErrorAction Stop
    }
    catch {
        $tpmError = $_.Exception.GetType().Name
    }

    if ($null -eq $tpm) {
        Write-ProbeStatus 'NOT_AVAILABLE' ("TPM status could not be queried on this hosted runner ($tpmError). No PCP keys or TPM objects were created.")
        return
    }

    Write-Output "TPM: present=$($tpm.TpmPresent); ready=$($tpm.TpmReady); spec=$($tpm.SpecVersion)"
    if (-not $tpm.TpmPresent -or -not $tpm.TpmReady -or
        $tpm.SpecVersion -notmatch '(^|[, ]+)2\.0([, ]|$)') {
        $reason = "Hosted runner has no ready TPM 2.0 (present=$($tpm.TpmPresent); ready=$($tpm.TpmReady); spec=$($tpm.SpecVersion))."
        Write-ProbeStatus 'NOT_AVAILABLE' ($reason + ' No PCP keys or TPM objects were created.')
        return
    }

    if (Get-Service -Name 'MDGsmApi' -ErrorAction SilentlyContinue) {
        throw 'The hosted runner already has an MDGsmApi service. Refusing to modify or replace it.'
    }

    $runId = "$env:GITHUB_RUN_ID-$env:GITHUB_RUN_ATTEMPT"
    if ([string]::IsNullOrWhiteSpace($env:GITHUB_RUN_ID)) {
        $runId = [guid]::NewGuid().ToString('N')
    }
    $runId = ($runId -replace '[^A-Za-z0-9-]', '')
    if ($runId.Length -gt 32) { $runId = $runId.Substring(0, 32) }
    $env:O46_PCP_PROBE_ID = $runId

    Write-Output 'Starting the real Microsoft Platform Crypto Provider probe using only uniquely named disposable machine keys and disposable LocalService test services.'
    Write-Output 'The probe does not run TPM NV define/write/increment commands and does not create production O-46 key names.'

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
        if ($LASTEXITCODE -ne 0) {
            Write-ProbeStatus 'FAILED' "The actual PCP/CNG Windows service probe failed (dotnet exit $LASTEXITCODE)."
            throw "PCP/CNG hosted-runner probe failed; dotnet exit code $LASTEXITCODE."
        }
    }
    finally {
        Pop-Location
    }

    Write-ProbeStatus 'PASSED' 'The actual PCP provider created/read back disposable machine keys; the LocalService product SID signed/decrypted after restart; unrelated Service SID denial and private-key export denial passed. TPM NV provisioning remains untested.'
}
catch {
    if (-not (Test-Path -LiteralPath $statusPath)) {
        Write-ProbeStatus 'FAILED' ("Probe could not complete: " + $_.Exception.GetType().Name)
    }
    throw
}