[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)]
    [ValidateSet('Preflight','Provision','Install','Activate','Verify','Reconcile','Revoke','VerifyRevocation')]
    [string]$Operation
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# This repository file is source scaffolding, not a signed release package.
throw 'O-46 Maintenance source dispatcher is unsigned and disabled. Only the independently verified signed release may be used; see GitHub issue #154. Do not execute this source tree against any production or designated central database.'

# This package deliberately accepts no DSN, host, port, database, role name,
# SQL text, password or file path from the caller. It targets only local
# PostgreSQL on loopback and the fixed mdgsm database.
if (-not [System.Runtime.InteropServices.RuntimeInformation]::IsOSPlatform(
    [System.Runtime.InteropServices.OSPlatform]::Windows)) {
    throw 'O-46 Maintenance is supported only on the designated Windows Server.'
}
if (-not [string]::IsNullOrWhiteSpace($env:PGPASSWORD)) {
    throw 'PGPASSWORD must be unset; credentials must never be supplied via environment variables.'
}
if (-not [string]::IsNullOrWhiteSpace($env:PGSERVICE)) {
    throw 'PGSERVICE must be unset; connection service indirection is not accepted.'
}

# Schema/role mutation must never race the live API process. The service
# name is the same fixed installer identity used by Program.cs.
if ($Operation -in @('Provision','Install','Activate','Revoke')) {
    $apiService = Get-Service -Name 'MDGsmApi' -ErrorAction Stop
    if ($apiService.Status -ne 'Stopped') {
        throw "Stop the MDGsmApi Windows Service before O-46 $Operation."
    }
}

$psql = Get-Command 'psql.exe' -ErrorAction Stop
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$scriptPath = switch ($Operation) {
    'Preflight' { Join-Path $PSScriptRoot 'o46-maintenance-preflight.sql' }
    'Provision' { Join-Path $PSScriptRoot 'o46-provision.sql' }
    'Install'   { Join-Path $PSScriptRoot 'o46-install-routines.sql' }
    'Activate'  { Join-Path $PSScriptRoot 'o46-activate-executor.sql' }
    'Verify'    { Join-Path $PSScriptRoot 'o46-verify-deployment.sql' }
    'Reconcile' { Join-Path $PSScriptRoot 'o46-reconcile-operation.sql' }
    'Revoke'    { Join-Path $PSScriptRoot 'o46-revoke-executor.sql' }
    'VerifyRevocation' { Join-Path $PSScriptRoot 'o46-verify-revocation.sql' }
}
if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) {
    throw "The fixed O-46 Maintenance SQL resource is missing: $scriptPath"
}

Push-Location $root
try {
    # -W prompts on the interactive console. No password is passed in argv,
    # command text, connection string, process environment or log output.
    & $psql.Source -X -h '127.0.0.1' -p '5432' -U 'postgres' -d 'mdgsm' -W -v 'ON_ERROR_STOP=1' -f $scriptPath
    if ($LASTEXITCODE -ne 0) {
        throw "O-46 Maintenance operation '$Operation' failed with psql exit code $LASTEXITCODE."
    }
}
finally {
    Pop-Location
}
