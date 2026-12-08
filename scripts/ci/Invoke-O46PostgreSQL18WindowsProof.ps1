[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path

# EnterpriseDB PostgreSQL 18.6-5 Windows x64 installer; same vendor-confirmed
# artifact and SHA-256 used by the established Windows migration proof.
$installerUrl = 'https://get.enterprisedb.com/postgresql/postgresql-18.6-5-windows-x64.exe'
$expectedSha256 = '227e2bc08091b4c2b8338c7d61b11d057f895711480b006f90bfcfcd2410a58a'
$port = 5432
$serviceName = 'mdgsm-o46-pg18-ci'
$installRoot = 'C:\MDGsm-CI\O46-PostgreSQL18'
$dataDirectory = Join-Path $installRoot 'data'
$downloadDirectory = Join-Path $env:RUNNER_TEMP 'mdgsm-o46-postgresql18'
$installerPath = Join-Path $downloadDirectory 'postgresql-18.6-5-windows-x64.exe'
$optionFilePath = Join-Path $downloadDirectory 'postgresql-installer-options.txt'
$script:psqlPath = Join-Path $installRoot 'bin\psql.exe'
$pgIsReadyPath = Join-Path $installRoot 'bin\pg_isready.exe'
$postgresPassword = 'MdGsmO46Db' + [Guid]::NewGuid().ToString('N')
$servicePassword = 'MdGsmO46Svc' + [Guid]::NewGuid().ToString('N')
$environmentNames = @(
    'PATH', 'PGHOST', 'PGPORT', 'PGUSER', 'PGDATABASE',
    'PGPASSWORD', 'PGSSLMODE', 'MDGSM_O46_TEST_CONNECTION_STRING',
    'MDGSM_O46_REQUIRE_POSTGRES_TESTS'
)
$previousEnvironment = @{}
foreach ($name in $environmentNames) {
    $previousEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
}

function Invoke-O46Psql {
    param(
        [Parameter(Mandatory = $true)][string[]] $Arguments,
        [Parameter(Mandatory = $true)][string] $FailureMessage
    )
    $output = & $script:psqlPath @Arguments 2>&1
    $exitCode = $LASTEXITCODE
    foreach ($line in @($output)) {
        Write-Host ([string]$line)
    }
    if ($exitCode -ne 0) {
        throw "$FailureMessage (psql exit $exitCode)."
    }
    return $output
}

try {
    if ([string]::IsNullOrWhiteSpace($env:RUNNER_TEMP)) {
        throw 'RUNNER_TEMP is required for the disposable PostgreSQL installer.'
    }
    if (Test-Path -LiteralPath $installRoot) {
        throw "The dedicated O-46 PostgreSQL install directory already exists: $installRoot"
    }
    if (Get-Service -Name $serviceName -ErrorAction SilentlyContinue) {
        throw "The dedicated O-46 PostgreSQL service already exists: $serviceName"
    }

    $listenerProbe = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $port)
    try {
        $listenerProbe.Start()
    }
    catch {
        throw "Port $port is already occupied; refusing to attach to an existing PostgreSQL or other service."
    }
    finally {
        $listenerProbe.Stop()
    }

    New-Item -ItemType Directory -Path $downloadDirectory -Force | Out-Null
    Write-Host 'Downloading the pinned EnterpriseDB PostgreSQL 18.6-5 Windows installer...'
    Invoke-WebRequest -Uri $installerUrl -OutFile $installerPath -UseBasicParsing
    $actualSha256 = (Get-FileHash -LiteralPath $installerPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actualSha256 -ne $expectedSha256) {
        throw "PostgreSQL installer SHA-256 mismatch. Expected $expectedSha256; received $actualSha256."
    }

    # The installer option file contains ephemeral credentials. Its DACL is
    # protected and limited to the current hosted-runner identity before secrets
    # are written; the file is deleted immediately after installer completion.
    $file = [System.IO.File]::Create($optionFilePath)
    $file.Dispose()
    $currentUserSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
    $fileAcl = New-Object System.Security.AccessControl.FileSecurity
    $fileAcl.SetOwner($currentUserSid)
    $fileAcl.SetAccessRuleProtection($true, $false)
    $ownerRule = New-Object System.Security.AccessControl.FileSystemAccessRule(
        $currentUserSid,
        [System.Security.AccessControl.FileSystemRights]::FullControl,
        [System.Security.AccessControl.AccessControlType]::Allow
    )
    $fileAcl.AddAccessRule($ownerRule)
    Set-Acl -LiteralPath $optionFilePath -AclObject $fileAcl

    $installerOptions = @(
        'mode=unattended',
        'unattendedmodeui=none',
        'superaccount=postgres',
        "superpassword=$postgresPassword",
        'serviceaccount=postgres',
        "servicepassword=$servicePassword",
        "serverport=$port",
        "prefix=$installRoot",
        "datadir=$dataDirectory",
        "servicename=$serviceName",
        'enable-components=server,commandlinetools',
        'enable_acledit=1'
    )
    [System.IO.File]::WriteAllLines($optionFilePath, $installerOptions, [System.Text.Encoding]::ASCII)

    Write-Host 'Installing the verified PostgreSQL 18 Windows service with the protected option file...'
    $installerArguments = @('--mode', 'unattended', '--unattendedmodeui', 'none', '--optionfile', $optionFilePath)
    $installerProcess = Start-Process -FilePath $installerPath -ArgumentList $installerArguments -Wait -PassThru -NoNewWindow
    if (Test-Path -LiteralPath $optionFilePath) {
        Remove-Item -LiteralPath $optionFilePath -Force
    }
    if ($installerProcess.ExitCode -ne 0) {
        throw "PostgreSQL installer exited with code $($installerProcess.ExitCode)."
    }

    $service = Get-Service -Name $serviceName -ErrorAction Stop
    if ($service.Status -ne 'Running') {
        Start-Service -Name $serviceName -ErrorAction Stop
    }
    if (-not (Test-Path -LiteralPath $script:psqlPath) -or
        -not (Test-Path -LiteralPath $pgIsReadyPath)) {
        throw 'PostgreSQL 18 command-line tools were not found after installation.'
    }

    $postgresqlConfigPath = Join-Path $dataDirectory 'postgresql.conf'
    $pgHbaPath = Join-Path $dataDirectory 'pg_hba.conf'
    if (-not (Test-Path -LiteralPath $postgresqlConfigPath) -or
        -not (Test-Path -LiteralPath $pgHbaPath)) {
        throw 'The installed PostgreSQL data directory is missing its server configuration.'
    }

    # This disposable PostgreSQL instance listens only on IPv4 loopback.
    # Trust authentication is allowed only from 127.0.0.1 and rejected elsewhere.
    $configurationAddition = [Environment]::NewLine +
        "# O-46 Windows CI disposable proof" + [Environment]::NewLine +
        "listen_addresses = '127.0.0.1'" + [Environment]::NewLine +
        "port = $port" + [Environment]::NewLine
    [System.IO.File]::AppendAllText(
        $postgresqlConfigPath,
        $configurationAddition,
        [System.Text.Encoding]::ASCII
    )
    $pgHbaRules = [string[]]@(
        '# O-46 Windows CI: authentication is trusted only on IPv4 loopback.',
        'host all all 127.0.0.1/32 trust',
        'host all all 0.0.0.0/0 reject',
        'host all all ::/0 reject'
    )
    [System.IO.File]::WriteAllLines($pgHbaPath, $pgHbaRules, [System.Text.Encoding]::ASCII)

    Write-Host 'Restarting the isolated PostgreSQL service with loopback-only listener and authentication...'
    Restart-Service -Name $serviceName -Force -ErrorAction Stop

    $env:PATH = (Join-Path $installRoot 'bin') + [System.IO.Path]::PathSeparator + $env:PATH
    $env:PGHOST = '127.0.0.1'
    $env:PGPORT = [string]$port
    $env:PGUSER = 'postgres'
    $env:PGDATABASE = 'postgres'
    $env:PGPASSWORD = $postgresPassword
    $env:PGSSLMODE = 'disable'

    $ready = $false
    for ($attempt = 0; $attempt -lt 60; $attempt++) {
        & $pgIsReadyPath -h 127.0.0.1 -p "$port" -U postgres -d postgres | Out-Null
        if ($LASTEXITCODE -eq 0) {
            $ready = $true
            break
        }
        Start-Sleep -Seconds 2
    }
    if (-not $ready) {
        throw 'The PostgreSQL 18.6 Windows service did not become ready within 120 seconds.'
    }

    $serverInfo = Invoke-O46Psql -Arguments @(
        '-X', '-h', '127.0.0.1', '-p', "$port", '-U', 'postgres', '-d', 'postgres',
        '-v', 'ON_ERROR_STOP=1', '-Atqc',
        "SELECT current_setting('server_version') || '|' || current_setting('server_version_num');"
    ) -FailureMessage 'Could not verify the PostgreSQL 18 Windows server'
    $serverInfoText = (@($serverInfo) -join '').Trim()
    if ($serverInfoText -notmatch '^18\.6[^|]*\|180006$') {
        throw "Expected PostgreSQL 18.6 (180006); received '$serverInfoText'."
    }

    $listenAddresses = Invoke-O46Psql -Arguments @(
        '-X', '-h', '127.0.0.1', '-p', "$port", '-U', 'postgres', '-d', 'postgres',
        '-v', 'ON_ERROR_STOP=1', '-Atqc', 'SHOW listen_addresses;'
    ) -FailureMessage 'Could not verify PostgreSQL listener binding'
    if ((@($listenAddresses) -join '').Trim() -ne '127.0.0.1') {
        throw 'The disposable PostgreSQL proof server is not restricted to IPv4 loopback.'
    }

    $bashCommand = Get-Command bash.exe -ErrorAction Stop
    if ([string]::IsNullOrWhiteSpace($bashCommand.Source)) {
        throw 'Git Bash was not found on the Windows hosted runner.'
    }
    Write-Host "PostgreSQL verified: $serverInfoText; listener: 127.0.0.1:$port"
    Write-Host 'Running the actual O-46 PostgreSQL 18 proof and O46PostgresRoutineExecutor integration tests on Windows...'

    Push-Location $repositoryRoot
    try {
        & $bashCommand.Source 'scripts/ci/test_o46_executor_invoker_proof.sh'
        $proofExitCode = $LASTEXITCODE
        if ($proofExitCode -ne 0) {
            throw "The O-46 PostgreSQL 18 Windows executor proof failed (bash exit $proofExitCode)."
        }
    }
    finally {
        Pop-Location
    }

    if (-not (Test-Path -LiteralPath (Join-Path $repositoryRoot 'o46-executor-invoker-proof-summary.txt'))) {
        throw 'The O-46 PostgreSQL proof summary was not created.'
    }
    Write-Host 'PASS: O-46 PostgreSQL 18.6 real-routine, privilege-boundary, rollback, replay/concurrency and adapter proof completed on Windows.' -ForegroundColor Green
}
finally {
    # Delete the disposable database before stopping the service. No application
    # or production database is read or modified by this CI-only proof.
    if (Test-Path -LiteralPath $script:psqlPath) {
        try {
            $env:PGHOST = '127.0.0.1'
            $env:PGPORT = [string]$port
            $env:PGUSER = 'postgres'
            $env:PGDATABASE = 'postgres'
            $env:PGPASSWORD = $postgresPassword
            $env:PGSSLMODE = 'disable'
            & $script:psqlPath -X -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname='mdgsm' AND pid<>pg_backend_pid();" | Out-Null
            & $script:psqlPath -X -h 127.0.0.1 -p "$port" -U postgres -d postgres -v ON_ERROR_STOP=1 -c 'DROP DATABASE IF EXISTS mdgsm;' | Out-Null
        }
        catch {
            Write-Warning 'The disposable O-46 PostgreSQL database cleanup did not complete; the hosted runner VM is temporary.'
        }
    }

    try {
        $service = Get-Service -Name $serviceName -ErrorAction SilentlyContinue
        if ($null -ne $service) {
            if ($service.Status -ne 'Stopped') {
                Stop-Service -Name $serviceName -Force -ErrorAction Stop
                (Get-Service -Name $serviceName).WaitForStatus(
                    [System.ServiceProcess.ServiceControllerStatus]::Stopped,
                    [TimeSpan]::FromSeconds(30)
                )
            }
            $scPath = Join-Path $env:windir 'System32\sc.exe'
            & $scPath delete $serviceName | Out-Null
            for ($attempt = 0; $attempt -lt 30; $attempt++) {
                if (-not (Get-Service -Name $serviceName -ErrorAction SilentlyContinue)) {
                    break
                }
                Start-Sleep -Seconds 1
            }
        }
    }
    catch {
        Write-Warning 'The disposable O-46 PostgreSQL Windows service cleanup did not complete.'
    }

    if (Test-Path -LiteralPath $installRoot) {
        Remove-Item -LiteralPath $installRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path -LiteralPath $downloadDirectory) {
        Remove-Item -LiteralPath $downloadDirectory -Recurse -Force -ErrorAction SilentlyContinue
    }

    foreach ($name in $environmentNames) {
        [Environment]::SetEnvironmentVariable($name, $previousEnvironment[$name], 'Process')
    }
}
