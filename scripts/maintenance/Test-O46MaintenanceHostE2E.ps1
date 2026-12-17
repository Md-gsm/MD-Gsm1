[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Prepare', 'Cleanup')]
    [string] $Mode,

    [string] $PostgreSqlArchivePath
)

$ErrorActionPreference = 'Stop'
$expectedArchiveSha256 = '74f3740a2e7844118857f297c2067d226f8f2b0652de96022ce54bb27cd60a79'
$apiServiceName = 'MDGsmApi'
$postgreSqlServiceName = 'MDGsmPostgreSQL18'
$programFiles = [Environment]::GetFolderPath([Environment+SpecialFolder]::ProgramFiles)
$programData = [Environment]::GetFolderPath([Environment+SpecialFolder]::CommonApplicationData)
$runnerTemp = $env:RUNNER_TEMP
if ([string]::IsNullOrWhiteSpace($runnerTemp)) {
    throw 'The disposable O-46 E2E workflow must provide RUNNER_TEMP.'
}
$sentinelPath = Join-Path $runnerTemp 'mdgsm-o46-maintenance-host-e2e-owned.json'
$installDirectory = Join-Path $programFiles 'MD-Gsm'
$maintenanceDirectory = Join-Path $installDirectory 'Maintenance'
$postgreSqlRoot = Join-Path $programFiles 'MD-Gsm-PostgreSQL\18'
$postgreSqlDataRoot = Join-Path $programData 'MD-Gsm\PostgreSQL\18'
$postgreSqlStateDirectory = Join-Path $programData 'MD-Gsm\Provisioning\PostgreSQL'
$apiSecretsDirectory = Join-Path $programData 'MD-Gsm\Secrets\Api'
$scExe = Join-Path $env:windir 'System32\sc.exe'

function Assert-ElevatedAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'The disposable O-46 Maintenance Host proof requires an elevated Windows runner.'
    }
}

function Invoke-Sc([string[]] $Arguments, [string] $Operation) {
    $output = @(& $scExe @Arguments 2>&1)
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
        $safe = @($output | ForEach-Object {
            $line = [string]$_
            if ($line.Length -gt 300) { $line.Substring(0, 300) } else { $line }
        })
        throw ("Service Control Manager operation failed: " + $Operation + "; exit=" + $exitCode +
            "; " + ($safe -join ' | '))
    }
}

function Remove-E2EService([string] $Name) {
    $service = Get-Service -Name $Name -ErrorAction SilentlyContinue
    if ($null -eq $service) { return }
    if ($service.Status -ne [System.ServiceProcess.ServiceControllerStatus]::Stopped) {
        try {
            Stop-Service -Name $Name -Force -ErrorAction Stop
            (Get-Service -Name $Name).WaitForStatus(
                [System.ServiceProcess.ServiceControllerStatus]::Stopped,
                [TimeSpan]::FromSeconds(30))
        }
        catch {
            throw ("Could not stop the disposable test service " + $Name + ".")
        }
    }

    $output = @(& $scExe delete $Name 2>&1)
    if ($LASTEXITCODE -ne 0 -and
        -not (($output -join [Environment]::NewLine) -match 'marked for deletion')) {
        throw ("Could not delete the disposable test service " + $Name + ".")
    }
}

function Cleanup-OwnedE2EEnvironment {
    if (-not (Test-Path -LiteralPath $sentinelPath -PathType Leaf)) {
        Write-Host 'No O-46 disposable environment ownership marker exists; cleanup made no changes.'
        return
    }

    $sentinel = Get-Content -LiteralPath $sentinelPath -Raw | ConvertFrom-Json
    $expectedRoot = [System.IO.Path]::GetFullPath($programData)
    if ($sentinel.SchemaVersion -ne 1 -or
        $sentinel.ProgramFilesRoot -cne [System.IO.Path]::GetFullPath($programFiles) -or
        $sentinel.ProgramDataRoot -cne $expectedRoot -or
        $sentinel.PostgreSqlServiceName -cne $postgreSqlServiceName -or
        $sentinel.ApiServiceName -cne $apiServiceName) {
        throw 'The O-46 E2E ownership marker does not match the fixed disposable product paths; refusing cleanup.'
    }

    Remove-E2EService $apiServiceName
    Remove-E2EService $postgreSqlServiceName

    foreach ($path in @(
        $maintenanceDirectory,
        $postgreSqlRoot,
        $postgreSqlDataRoot,
        $postgreSqlStateDirectory,
        $apiSecretsDirectory
    )) {
        if (Test-Path -LiteralPath $path) {
            Remove-Item -LiteralPath $path -Recurse -Force
        }
    }

    foreach ($directory in @(
        (Join-Path $programData 'MD-Gsm\Secrets'),
        (Join-Path $programData 'MD-Gsm\Provisioning'),
        (Join-Path $programData 'MD-Gsm\PostgreSQL'),
        (Join-Path $programData 'MD-Gsm'),
        $installDirectory
    )) {
        if ((Test-Path -LiteralPath $directory -PathType Container) -and
            @(Get-ChildItem -LiteralPath $directory -Force -ErrorAction Stop).Count -eq 0) {
            Remove-Item -LiteralPath $directory -Force
        }
    }

    Remove-Item -LiteralPath $sentinelPath -Force
    Write-Host 'PASS: disposable MD-Gsm PostgreSQL and Maintenance test state removed.'
}

if ($Mode -eq 'Cleanup') {
    Assert-ElevatedAdministrator
    Cleanup-OwnedE2EEnvironment
    exit 0
}

Assert-ElevatedAdministrator

if ([string]::IsNullOrWhiteSpace($PostgreSqlArchivePath) -or
    -not (Test-Path -LiteralPath $PostgreSqlArchivePath -PathType Leaf)) {
    throw 'The pinned PostgreSQL 18.7 Windows binary archive is required.'
}

$actualArchiveSha256 = (Get-FileHash -LiteralPath $PostgreSqlArchivePath -Algorithm SHA256).Hash.ToLowerInvariant()
if ($actualArchiveSha256 -cne $expectedArchiveSha256) {
    throw 'The disposable Host proof PostgreSQL archive does not match the approved EDB 18.7 SHA-256.'
}

$ownedPaths = @(
    $maintenanceDirectory,
    $postgreSqlRoot,
    $postgreSqlDataRoot,
    $postgreSqlStateDirectory,
    $apiSecretsDirectory
)
foreach ($path in $ownedPaths) {
    if (Test-Path -LiteralPath $path) {
        throw ("Refusing to overwrite an existing non-disposable MD-Gsm path: " + $path)
    }
}
foreach ($serviceName in @($apiServiceName, $postgreSqlServiceName)) {
    if (Get-Service -Name $serviceName -ErrorAction SilentlyContinue) {
        throw ("Refusing to adopt an existing Windows service in the disposable Host proof: " + $serviceName)
    }
}
if (Test-Path -LiteralPath $sentinelPath) {
    throw 'A previous O-46 E2E ownership marker exists; cleanup must complete before a new test environment is prepared.'
}

$sentinel = [ordered]@{
    SchemaVersion = 1
    ProgramFilesRoot = [System.IO.Path]::GetFullPath($programFiles)
    ProgramDataRoot = [System.IO.Path]::GetFullPath($programData)
    ApiServiceName = $apiServiceName
    PostgreSqlServiceName = $postgreSqlServiceName
    CreatedAtUtc = [DateTime]::UtcNow.ToString('o')
}
[System.IO.File]::WriteAllText(
    $sentinelPath,
    ($sentinel | ConvertTo-Json -Depth 3),
    [System.Text.UTF8Encoding]::new($false))

try {
    New-Item -ItemType Directory -Path $installDirectory -Force | Out-Null

    $apiServiceImage = Join-Path $env:windir 'System32\cmd.exe'
    $apiServiceBinary = '"' + $apiServiceImage + '" /c exit 0'
    Invoke-Sc @(
        'create', $apiServiceName,
        'binPath=', $apiServiceBinary,
        'start=', 'demand',
        'obj=', 'NT AUTHORITY\LocalService',
        'DisplayName=', 'MD-Gsm API E2E stopped stub'
    ) 'create the stopped API service stub'
    Invoke-Sc @('sidtype', $apiServiceName, 'unrestricted') 'enable the API service SID for isolated ACL provisioning'

    $repositoryRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
    $provisioner = Join-Path $repositoryRoot 'installer\Provision-MDGsmCentralDatabase.ps1'
    $sqlProvisioningDirectory = Join-Path $repositoryRoot 'database\provisioning'
    if (-not (Test-Path -LiteralPath $provisioner -PathType Leaf) -or
        -not (Test-Path -LiteralPath (Join-Path $sqlProvisioningDirectory '0000-create-database.sql') -PathType Leaf)) {
        throw 'The authoritative MD-Gsm Central PostgreSQL provisioner or SQL bundle is missing.'
    }

    # Central Setup launches this provisioner through Windows PowerShell 5.1.
    # Use the same host here: its .NET Framework ACL APIs are part of the actual
    # supported installer runtime and must not be substituted by PowerShell 7.
    $windowsPowerShell = Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if (-not (Test-Path -LiteralPath $windowsPowerShell -PathType Leaf)) {
        throw 'The Windows PowerShell 5.1 host used by Central Setup is missing.'
    }

    $provisionerStart = [System.Diagnostics.ProcessStartInfo]::new()
    $provisionerStart.FileName = $windowsPowerShell
    $provisionerStart.UseShellExecute = $false
    $provisionerStart.CreateNoWindow = $true
    $provisionerStart.RedirectStandardOutput = $true
    $provisionerStart.RedirectStandardError = $true
    foreach ($argument in @(
        '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass',
        '-File', $provisioner,
        '-InstallDirectory', $installDirectory,
        '-PostgreSqlArchivePath', $PostgreSqlArchivePath,
        '-ProvisioningSqlDirectory', $sqlProvisioningDirectory,
        '-SkipApplicationMigrations'
    )) {
        $provisionerStart.ArgumentList.Add([string]$argument)
    }

    $provisionerProcess = $null
    try {
        $provisionerProcess = [System.Diagnostics.Process]::Start($provisionerStart)
        if ($null -eq $provisionerProcess) {
            throw 'The Windows PowerShell Central PostgreSQL provisioner could not be started.'
        }

        $provisionerStdoutTask = $provisionerProcess.StandardOutput.ReadToEndAsync()
        $provisionerStderrTask = $provisionerProcess.StandardError.ReadToEndAsync()
        if (-not $provisionerProcess.WaitForExit(600000)) {
            $provisionerProcess.Kill($true)
            throw 'The Windows PowerShell Central PostgreSQL provisioner timed out.'
        }

        $provisionerStdout = $provisionerStdoutTask.GetAwaiter().GetResult()
        $provisionerStderr = $provisionerStderrTask.GetAwaiter().GetResult()
        if ($provisionerProcess.ExitCode -ne 0) {
            # Forward the provisioner's deliberately redacted failure line from
            # either stream. If the script failed before its catch ran (for
            # example, a Windows PowerShell 5.1 parse/binding error), surface
            # only narrowly filtered host diagnostics with secret-like values
            # removed; never echo raw child output.
            $childLines = @($provisionerStdout -split '\r?\n') + @($provisionerStderr -split '\r?\n')
            $safeFailureLines = @($childLines |
                Where-Object { $_ -match '^PROVISIONING FAILURE: ' } |
                ForEach-Object {
                    $line = [string]$_
                    $line = $line -replace '(?i)(password|pwd|PGPASSWORD)(\s*[:=]\s*)[^; ,]+', '$1$2[REDACTED]'
                    if ($line.Length -gt 1200) { $line.Substring(0, 1200) } else { $line }
                })
            if ($safeFailureLines.Count -eq 0) {
                $safeFailureLines = @($childLines |
                    Where-Object {
                        $_ -match 'ParserError|A parameter cannot be found|Unexpected token|Missing closing|At .*\.ps1|FullyQualifiedErrorId|CategoryInfo'
                    } |
                    ForEach-Object {
                        $line = [string]$_
                        $line = $line -replace '(?i)(password|pwd|PGPASSWORD)(\s*[:=]\s*)[^; ,]+', '$1$2[REDACTED]'
                        if ($line.Length -gt 500) { $line.Substring(0, 500) } else { $line }
                    } |
                    Select-Object -First 12)
            }
            $failureSummary = if ($safeFailureLines.Count -gt 0) {
                $safeFailureLines -join ' | '
            } else {
                'No redacted provisioner or PowerShell host diagnostic was emitted.'
            }
            throw ('The Windows PowerShell Central PostgreSQL provisioner failed with exit code ' +
                [string]$provisionerProcess.ExitCode + '. ' + $failureSummary)
        }

        if ($provisionerStdout -notmatch 'PASS: managed PostgreSQL 18\.7 verified') {
            throw 'The Windows PowerShell provisioner exited successfully without its final PostgreSQL 18.7 success attestation.'
        }
    }
    finally {
        if ($null -ne $provisionerProcess) { $provisionerProcess.Dispose() }
    }
    $statePath = Join-Path $postgreSqlStateDirectory 'cluster-state.json'
    $credentialPath = Join-Path $postgreSqlStateDirectory 'cluster-admin.dpapi'
    if (-not (Test-Path -LiteralPath $statePath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $credentialPath -PathType Leaf)) {
        throw 'Central PostgreSQL provisioning did not produce the protected product installation state and credential.'
    }

    $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    if ($state.Status -ne 'ready' -or
        $state.PostgreSqlFullVersion -ne '18.7' -or
        $state.DatabaseName -ne 'mdgsm' -or
        $state.ServiceName -ne $postgreSqlServiceName -or
        [int]$state.Port -lt 5432 -or [int]$state.Port -gt 5500 -or
        [string]::IsNullOrWhiteSpace([string]$state.PostgreSqlSystemIdentifier) -or
        [string]::IsNullOrWhiteSpace([string]$state.InstallationId)) {
        throw 'The disposable Central PostgreSQL installation state does not match the production product contract.'
    }

    Add-Type -AssemblyName System.Security -ErrorAction Stop
    $cipher = [System.IO.File]::ReadAllBytes($credentialPath)
    $plain = $null
    $password = $null
    try {
        $plain = [System.Security.Cryptography.ProtectedData]::Unprotect(
            $cipher, $null, [System.Security.Cryptography.DataProtectionScope]::LocalMachine)
        $bundle = [System.Text.Encoding]::UTF8.GetString($plain) | ConvertFrom-Json
        $password = [string]$bundle.SuperuserPassword
        if ([string]::IsNullOrWhiteSpace($password)) {
            throw 'The Central PostgreSQL protected cluster credential is empty.'
        }

        $psqlPath = Join-Path $postgreSqlRoot 'bin\psql.exe'
        foreach ($migration in @(
            '0003_identityaccess_core.sql',
            '0010_identityaccess_owner_bootstrap.sql'
        )) {
            $migrationPath = Join-Path $repositoryRoot ('database\migrations\' + $migration)
            if (-not (Test-Path -LiteralPath $migrationPath -PathType Leaf)) {
                throw ("Required IdentityAccess migration is missing: " + $migration)
            }

            $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
            $startInfo.FileName = $psqlPath
            $startInfo.WorkingDirectory = $postgreSqlRoot
            $startInfo.UseShellExecute = $false
            $startInfo.CreateNoWindow = $true
            $startInfo.RedirectStandardOutput = $true
            $startInfo.RedirectStandardError = $true
            foreach ($argument in @(
                '-X', '-w', '-h', '127.0.0.1',
                '-p', [string]$state.Port,
                '-U', 'postgres', '-d', 'mdgsm',
                '-v', 'ON_ERROR_STOP=1', '-f', $migrationPath
            )) {
                $startInfo.ArgumentList.Add([string]$argument)
            }

            foreach ($key in @($startInfo.Environment.Keys | Where-Object {
                $_.StartsWith('PG', [StringComparison]::OrdinalIgnoreCase)
            })) {
                $startInfo.Environment.Remove($key)
            }
            $startInfo.Environment['PGPASSWORD'] = $password

            $process = $null
            try {
                $process = [System.Diagnostics.Process]::Start($startInfo)
                if ($null -eq $process) {
                    throw ("Could not start the disposable migration process for " + $migration)
                }
                $stdoutTask = $process.StandardOutput.ReadToEndAsync()
                $stderrTask = $process.StandardError.ReadToEndAsync()
                if (-not $process.WaitForExit(120000)) {
                    $process.Kill($true)
                    throw ("Disposable IdentityAccess migration timed out: " + $migration)
                }
                $stdout = $stdoutTask.GetAwaiter().GetResult()
                $stderr = $stderrTask.GetAwaiter().GetResult()
                $exitCode = $process.ExitCode
                if ($exitCode -ne 0) {
                    throw ("Disposable IdentityAccess migration failed with psql exit " + $exitCode + ": " + $migration +
                        ". Raw PostgreSQL diagnostics were discarded.")
                }
                Write-Host ("PASS: applied exact required IdentityAccess schema migration " + $migration)
            }
            finally {
                $startInfo.Environment.Remove('PGPASSWORD')
                if ($null -ne $process) { $process.Dispose() }
            }
        }
    }
    finally {
        if ($null -ne $cipher) { [System.Array]::Clear($cipher, 0, $cipher.Length) }
        if ($null -ne $plain) { [System.Array]::Clear($plain, 0, $plain.Length) }
        $password = $null
    }

    Write-Host 'PASS: an isolated product-managed PostgreSQL 18.7 cluster, the authentic Central Setup state/DPAPI credential, and only IdentityAccess migrations 0003/0010 are ready for signed Maintenance Host E2E.'
}
catch {
    $failure = $_
    try { Cleanup-OwnedE2EEnvironment }
    catch {
        Write-Warning ('Disposable E2E cleanup failed: ' + $_.Exception.GetType().Name)
    }
    throw $failure
}
