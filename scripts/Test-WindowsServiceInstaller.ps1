[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string] $InstallerPath,
    [Parameter(Mandatory = $true)][string] $ClientInstallerPath,
    [Parameter(Mandatory = $true)][string] $DatabaseFailureInstallerPath
)

$ErrorActionPreference = 'Stop'
$serviceName = 'MDGsmApi'
$installDirectory = Join-Path $env:ProgramFiles 'MD-Gsm'
$o46DbaTool = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\installer\Initialize-MDGsmO46DatabaseAuthorization.ps1'))
$o46JournalDirectoryTool = Join-Path $installDirectory 'Initialize-MDGsmO46JournalDirectory.ps1'
$keyFile = Join-Path (Join-Path $env:ProgramFiles 'MD-Gsm-Data\Keys\Persons\MDGsmApi') 'workflow-key.dpapi'
$keyMarkerPath = 'HKLM:\SOFTWARE\MD-Gsm\Persons\WorkflowEncryption'
$keyMarkerName = 'Provisioned'
$serviceSetupScript = Join-Path $installDirectory 'Install-MDGsmApiService.ps1'
$serviceStatePath = Join-Path $env:TEMP 'MD-Gsm-Service-Rollback-Test.json'
$script:initialInstallationId = $null
$script:initialMigrationCredentialHash = $null
$script:initialWizardProcess = $null
$script:initialWizardUser = $null
$script:initialWizardSessionId = $null
$script:initialMigrationCredentialHash = $null
if ([string]::IsNullOrWhiteSpace($env:RUNNER_TEMP)) {
    throw 'The Windows installer integration requires the disposable GitHub Actions runner temp directory.'
}
$ownerCredentialProofPath = Join-Path $env:RUNNER_TEMP 'MDGsm-O46-OwnerLoginProof.dpapi'
if (Test-Path -LiteralPath $ownerCredentialProofPath) {
    Remove-Item -LiteralPath $ownerCredentialProofPath -Force -ErrorAction Stop
}

$powerShell51 = Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\powershell.exe'

# Parse every setup/runtime PowerShell entry point before any installer side effect.
# This catches malformed scripts in the build phase instead of reaching a partial
# provisioning attempt on the disposable runner.
$syntaxTargets = @(
    (Join-Path $PSScriptRoot '..\installer\Provision-MDGsmCentralDatabase.ps1'),
    (Join-Path $PSScriptRoot '..\installer\Apply-MDGsmApplicationMigrations.ps1'),
    (Join-Path $PSScriptRoot '..\installer\Export-MDGsmCentralPostgreSqlReadOnlyAttestation.ps1'),
    (Join-Path $PSScriptRoot '..\installer\Install-MDGsmApiService.ps1'),
    (Join-Path $PSScriptRoot '..\installer\Invoke-MDGsmO46SecurityProfile.ps1'),
    (Join-Path $PSScriptRoot '..\installer\Uninstall-MDGsmApiService.ps1'),
    (Join-Path $PSScriptRoot '..\installer\Configure-MDGsmNetwork.ps1'),
    (Join-Path $PSScriptRoot '..\installer\Initialize-MDGsmCertificateProvider.ps1'),
    (Join-Path $PSScriptRoot '..\installer\Initialize-MDGsmO46DatabaseAuthorization.ps1'),
    (Join-Path $PSScriptRoot '..\installer\Initialize-MDGsmO46JournalDirectory.ps1'),
    (Join-Path $PSScriptRoot 'ci\Invoke-O46OwnerWizardE2E.ps1'),
    (Join-Path $PSScriptRoot 'ci\Invoke-O46SetupCompletionE2E.ps1')
)
foreach ($syntaxTarget in $syntaxTargets) {
    $resolvedSyntaxTarget = [System.IO.Path]::GetFullPath($syntaxTarget)
    if (-not (Test-Path -LiteralPath $resolvedSyntaxTarget -PathType Leaf)) {
        throw ("Required PowerShell installer script is missing: " + $resolvedSyntaxTarget)
    }
    $syntaxTokens = $null
    $syntaxErrors = $null
    [System.Management.Automation.Language.Parser]::ParseFile(
        $resolvedSyntaxTarget, [ref]$syntaxTokens, [ref]$syntaxErrors) | Out-Null
    if ($syntaxErrors.Count -gt 0) {
        $firstError = $syntaxErrors[0]
        throw ("PowerShell syntax validation failed in " + $resolvedSyntaxTarget +
            " at line " + $firstError.Extent.StartLineNumber +
            ", column " + $firstError.Extent.StartColumnNumber + ": " +
            $firstError.Message)
    }
}
Write-Host ("PASS: PowerShell syntax parser validated " + $syntaxTargets.Count + " installer/runtime scripts before installation.")

# The O-46 DBA helper is invoked by Windows PowerShell 5.1 below. Parse the
# exact same sources in that host as well; PowerShell 7 parsing is not a
# substitute for validating the legacy Windows PowerShell parser.
$ps51SyntaxProbePath = Join-Path $env:TEMP ('MDGsm-O46-PS51-Syntax-' + [Guid]::NewGuid().ToString('N') + '.ps1')
$resolvedPs51Targets = @($syntaxTargets | ForEach-Object { [System.IO.Path]::GetFullPath($_) })
$probeLines = @(
    '$ErrorActionPreference = ''Stop'''
    '$targets = @('
) + @($resolvedPs51Targets | ForEach-Object { "    '" + $_.Replace("'", "''") + "'" }) + @(
    ')'
    'foreach ($target in $targets) {'
    '    $tokens = $null'
    '    $parseErrors = $null'
    '    [System.Management.Automation.Language.Parser]::ParseFile($target, [ref]$tokens, [ref]$parseErrors) | Out-Null'
    '    if ($parseErrors.Count -gt 0) {'
    '        foreach ($parseError in $parseErrors) {'
    '            Write-Output ("PS51_PARSE_ERROR=" + [System.IO.Path]::GetFileName($target) + ":" + $parseError.Extent.StartLineNumber + ":" + $parseError.Extent.StartColumnNumber + ":" + $parseError.Message)'
    '        }'
    '        exit 1'
    '    }'
    '}'
    'Write-Output ("PS51_PARSE_PASS_COUNT=" + $targets.Count)'
)
try {
    [System.IO.File]::WriteAllLines($ps51SyntaxProbePath, $probeLines, [System.Text.UTF8Encoding]::new($false))
    $ps51ProbeOutput = @(& $powerShell51 -NoProfile -ExecutionPolicy Bypass -File $ps51SyntaxProbePath 2>&1)
    $ps51ProbeExitCode = $LASTEXITCODE
    $ps51ProbeText = $ps51ProbeOutput -join [Environment]::NewLine
    if ($ps51ProbeExitCode -ne 0 -or $ps51ProbeText -notmatch ('PS51_PARSE_PASS_COUNT=' + $resolvedPs51Targets.Count)) {
        $safeProbeLines = @($ps51ProbeOutput | ForEach-Object {
            if ($_ -is [string] -and $_.StartsWith('PS51_PARSE_ERROR=', [System.StringComparison]::Ordinal)) {
                if ($_.Length -le 400) { $_ } else { $_.Substring(0, 400) }
            }
            elseif ($_ -is [System.Management.Automation.ErrorRecord]) {
                'PS51_HOST_ERROR=' + $_.Exception.GetType().Name
            }
        })
        throw ('Windows PowerShell 5.1 source parsing failed. ExitCode=' + [string]$ps51ProbeExitCode +
            '; SafeDiagnostics=' + ($safeProbeLines -join ' | '))
    }
    Write-Host ("PASS: Windows PowerShell 5.1 parsed " + $resolvedPs51Targets.Count + " installer/runtime scripts.")
}
finally {
    if (Test-Path -LiteralPath $ps51SyntaxProbePath -PathType Leaf) {
        Remove-Item -LiteralPath $ps51SyntaxProbePath -Force -ErrorAction SilentlyContinue
    }
}

$certificateBootstrapPath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\installer\Initialize-MDGsmCertificateProvider.ps1'))
if (-not (Test-Path -LiteralPath $certificateBootstrapPath -PathType Leaf)) {
    throw 'The certificate-provider bootstrap script is missing from the source checkout.'
}
. $certificateBootstrapPath
Initialize-MDGsmCertificateProvider

function Assert-CertificateProviderNoProfileBootstrap {
    $escapedHelperPath = $certificateBootstrapPath.Replace("'", "''")
    $probeScript = @'
$ErrorActionPreference = 'Stop'
Write-Output ("CHILD_HOST: PSVersion={0}; PSEdition={1}; PSHOME={2}; PSModulePath={3}" -f $PSVersionTable.PSVersion, $PSVersionTable.PSEdition, $PSHOME, $env:PSModulePath)
$injectedCoreModulePath = '__POISON_MODULE_PATH__'
$childModulePaths = @($env:PSModulePath -split [regex]::Escape([string][System.IO.Path]::PathSeparator))
if (-not ($childModulePaths | Where-Object { [string]::Equals($_, $injectedCoreModulePath, [System.StringComparison]::OrdinalIgnoreCase) })) {
    throw 'The test did not preserve the injected PowerShell 7 module path in the child process environment.'
}
$initialProviderCount = @(Get-PSProvider | Where-Object { $_.Name -eq 'Certificate' }).Count
$initialSecurityModuleCount = @(Get-Module -Name Microsoft.PowerShell.Security).Count
Write-Output ("PREBOOTSTRAP: CertificateProviderCount={0}; SecurityModuleLoaded={1}" -f $initialProviderCount, $initialSecurityModuleCount)
. '__HELPER_PATH__'
$existingDrive = Get-PSDrive -Name Cert -ErrorAction SilentlyContinue
if ($null -ne $existingDrive) {
    Remove-PSDrive -Name Cert -Force -ErrorAction Stop
}
if ($null -ne (Get-PSDrive -Name Cert -ErrorAction SilentlyContinue)) {
    throw 'The test could not establish the missing-Cert-drive precondition.'
}
Initialize-MDGsmCertificateProvider
Initialize-MDGsmCertificateProvider
$securityModule = Get-Module -Name Microsoft.PowerShell.Security
$pkiModule = Get-Module -Name PKI
$expectedSecurityManifest = [System.IO.Path]::GetFullPath((Join-Path (Join-Path (Join-Path $PSHOME 'Modules') 'Microsoft.PowerShell.Security') 'Microsoft.PowerShell.Security.psd1'))
$expectedPkiManifest = [System.IO.Path]::GetFullPath((Join-Path (Join-Path (Join-Path $PSHOME 'Modules') 'PKI') 'PKI.psd1'))
if (-not [string]::Equals([System.IO.Path]::GetFullPath([string]$securityModule.Path), $expectedSecurityManifest, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw ("Security module was not loaded from the Windows PowerShell host manifest. Actual: " + $securityModule.Path + "; expected: " + $expectedSecurityManifest)
}
if (-not [string]::Equals([System.IO.Path]::GetFullPath([string]$pkiModule.Path), $expectedPkiManifest, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw ("PKI module was not loaded from the Windows PowerShell host manifest. Actual: " + $pkiModule.Path + "; expected: " + $expectedPkiManifest)
}
Write-Output ("LOADED_MODULES: Security={0}; PKI={1}" -f $securityModule.Path, $pkiModule.Path)
if (-not (Test-Path -LiteralPath 'Cert:\LocalMachine\My' -ErrorAction Stop)) {
    throw 'The LocalMachine My certificate store was not mounted after explicit provider bootstrap.'
}
Remove-PSDrive -Name Cert -Force -ErrorAction Stop
Initialize-MDGsmCertificateProvider
if (-not (Test-Path -LiteralPath 'Cert:\LocalMachine\Root' -ErrorAction Stop)) {
    throw 'The LocalMachine Root certificate store was not remounted after a second drive removal.'
}
$probeCertificate = $null
$probeStore = [System.Security.Cryptography.X509Certificates.X509Store]::new(
    [System.Security.Cryptography.X509Certificates.StoreName]::My,
    [System.Security.Cryptography.X509Certificates.StoreLocation]::CurrentUser)
try {
    $probeCertificate = New-SelfSignedCertificate -Type Custom -Subject 'CN=MD-Gsm Certificate Provider Bootstrap Probe' -CertStoreLocation 'Cert:\CurrentUser\My' -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 -KeyExportPolicy Exportable -NotAfter (Get-Date).AddDays(1)
    $probeStore.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadWrite)
    $matches = $probeStore.Certificates.Find(
        [System.Security.Cryptography.X509Certificates.X509FindType]::FindByThumbprint,
        $probeCertificate.Thumbprint, $false)
    foreach ($match in $matches) { $probeStore.Remove($match) }
    Write-Output 'PASS: Windows PowerShell 5.1 -NoProfile ignored the injected PowerShell 7 module path, loaded its own Security/PKI modules, recreated Cert: idempotently and created/removed a disposable certificate.'
} finally {
    $probeStore.Close()
    $probeStore.Dispose()
    if ($null -ne $probeCertificate) { $probeCertificate.Dispose() }
}
'@
    $escapedCoreModulePath = (Join-Path $PSHOME 'Modules').Replace("'", "''")
    if (-not (Test-Path -LiteralPath $escapedCoreModulePath -PathType Container)) {
        throw 'The current PowerShell 7 module directory could not be located for the cross-runtime isolation regression test.'
    }
    $probeScript = $probeScript.Replace('__HELPER_PATH__', $escapedHelperPath)
    $probeScript = $probeScript.Replace('__POISON_MODULE_PATH__', $escapedCoreModulePath)
    $encodedProbe = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($probeScript))
    $probeLog = Join-Path $env:TEMP 'MD-Gsm-CertificateProvider-NoProfile.log'
    $probeErrorLog = $probeLog + '.err'
    try {
        $originalPSModulePath = $env:PSModulePath
        try {
            $inheritedModulePaths = @($escapedCoreModulePath) + @($originalPSModulePath -split [regex]::Escape([string][System.IO.Path]::PathSeparator) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) -and -not [string]::Equals($_, $escapedCoreModulePath, [System.StringComparison]::OrdinalIgnoreCase) })
            $env:PSModulePath = $inheritedModulePaths -join [string][System.IO.Path]::PathSeparator
            Write-Host ("CI regression: injected PowerShell 7 module directory first in child PSModulePath: " + $escapedCoreModulePath)
            $probeProcess = Start-Process -FilePath $powerShell51 -ArgumentList ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand ' + $encodedProbe) -PassThru -Wait -WindowStyle Hidden -RedirectStandardOutput $probeLog -RedirectStandardError $probeErrorLog
        } finally {
            $env:PSModulePath = $originalPSModulePath
        }
        if ($probeProcess.ExitCode -ne 0) {
            $details = ''
            if (Test-Path -LiteralPath $probeLog) { $details += Get-Content -LiteralPath $probeLog -Raw }
            if (Test-Path -LiteralPath $probeErrorLog) { $details += Get-Content -LiteralPath $probeErrorLog -Raw }
            throw ("Windows PowerShell 5.1 -NoProfile certificate-provider bootstrap failed. " + $details)
        }
        Write-Host 'PASS: Windows PowerShell 5.1 -NoProfile certificate-provider bootstrap.'
    } finally {
        Remove-Item -LiteralPath $probeLog -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $probeErrorLog -Force -ErrorAction SilentlyContinue
    }
}

Assert-CertificateProviderNoProfileBootstrap

# The hosted runner is disposable. Mark only default-route Public interfaces Private
# so CI exercises the eligible private-LAN code path. Production installation never
# changes a customer's Public network profile.
$script:originalNetworkCategories = @()
$defaultRouteIndexes = @(Get-NetRoute -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
    Select-Object -ExpandProperty InterfaceIndex -Unique)
foreach ($interfaceIndex in $defaultRouteIndexes) {
    $profile = Get-NetConnectionProfile -InterfaceIndex $interfaceIndex -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($null -ne $profile -and $profile.NetworkCategory -eq 'Public') {
        $script:originalNetworkCategories += [pscustomobject]@{
            InterfaceIndex = [int]$interfaceIndex
            NetworkCategory = [string]$profile.NetworkCategory
        }
        Set-NetConnectionProfile -InterfaceIndex $interfaceIndex -NetworkCategory Private -ErrorAction Stop
        Write-Host ("CI-only: marked default-route interface {0} as Private for HTTPS installer integration testing." -f $interfaceIndex)
    }
}


if (-not ('MDGsmIntegration.TemporaryTlsServer' -as [type])) {
    Add-Type -Language CSharp -TypeDefinition @'
using System;
using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Authentication;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace MDGsmIntegration
{
    public sealed class TemporaryTlsServer : IDisposable
    {
        private readonly TcpListener _listener;
        private readonly X509Certificate2 _certificate;
        private readonly CancellationTokenSource _stop = new CancellationTokenSource();
        private readonly Task _acceptLoop;

        public int Port { get { return ((IPEndPoint)_listener.LocalEndpoint).Port; } }

        public TemporaryTlsServer(IPAddress address, X509Certificate2 certificate)
        {
            _certificate = certificate;
            if (certificate == null) throw new ArgumentNullException("certificate");
            _listener = new TcpListener(address, 0);
            _listener.Start();
            _acceptLoop = Task.Run((Func<Task>)AcceptLoopAsync);
        }

        private async Task AcceptLoopAsync()
        {
            while (!_stop.IsCancellationRequested)
            {
                TcpClient client = null;
                try
                {
                    client = await _listener.AcceptTcpClientAsync().ConfigureAwait(false);
                }
                catch (ObjectDisposedException) { break; }
                catch (SocketException) { if (_stop.IsCancellationRequested) break; }
                if (client != null)
                    GC.KeepAlive(Task.Run(() => HandleClientAsync(client)));
            }
        }

        private async Task HandleClientAsync(TcpClient client)
        {
            using (client)
            using (var stream = new SslStream(client.GetStream(), false))
            {
                try
                {
                    await stream.AuthenticateAsServerAsync(
                        _certificate, false, SslProtocols.Tls12, false).ConfigureAwait(false);
                    var buffer = new byte[4096];
                    var count = await stream.ReadAsync(buffer, 0, buffer.Length, CancellationToken.None).ConfigureAwait(false);
                    if (count > 0)
                    {
                        var response = Encoding.ASCII.GetBytes(
                            "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nOK");
                        await stream.WriteAsync(response, 0, response.Length, CancellationToken.None).ConfigureAwait(false);
                    }
                }
                catch { }
            }
        }

        public void Dispose()
        {
            _stop.Cancel();
            _listener.Stop();
            try { _acceptLoop.Wait(TimeSpan.FromSeconds(2)); } catch { }
            _stop.Dispose();
        }
    }
}
'@
}


# The hosted runner is disposable. Mark only its active default-route interfaces
# Private so the installer exercises the same scoped-LAN path used by a customer
# office network. The production installer itself never promotes Public profiles.
$script:originalNetworkCategories = @()
$defaultRouteIndexes = @(Get-NetRoute -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
    Select-Object -ExpandProperty InterfaceIndex -Unique)
foreach ($interfaceIndex in $defaultRouteIndexes) {
    $profile = Get-NetConnectionProfile -InterfaceIndex $interfaceIndex -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($null -ne $profile -and $profile.NetworkCategory -eq 'Public') {
        $script:originalNetworkCategories += [pscustomobject]@{
            InterfaceIndex = [int]$interfaceIndex
            NetworkCategory = [string]$profile.NetworkCategory
        }
        Set-NetConnectionProfile -InterfaceIndex $interfaceIndex -NetworkCategory Private -ErrorAction Stop
        Write-Host ("CI-only: changed disposable runner interface {0} to Private for scoped HTTPS integration testing." -f $interfaceIndex)
    }
}

if (-not (Test-Path -LiteralPath $InstallerPath -PathType Leaf)) {
    throw 'Installer file not found.'
}
if (-not (Test-Path -LiteralPath $ClientInstallerPath -PathType Leaf)) {
    throw 'Client-only installer file not found.'
}

function Assert-OfflineProvisioningContract {
    $repositoryRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
    $archive = Join-Path $repositoryRoot 'artifacts\dependencies\postgresql-18.7-2-windows-x64-binaries.zip'
    $sqlDirectory = Join-Path $repositoryRoot 'database\provisioning'
    $operationsDirectory = Join-Path $repositoryRoot 'database\operations'
    $migratorExe = Join-Path $repositoryRoot 'artifacts\windows-publish\migrator\MDGsm.DbMigrator.exe'
    $migrationSetupScript = Join-Path $repositoryRoot 'installer\Apply-MDGsmApplicationMigrations.ps1'
    $provisionerPath = Join-Path $repositoryRoot 'installer\Provision-MDGsmCentralDatabase.ps1'
    $migratorProject = Join-Path $repositoryRoot 'tools\MDGsm.DbMigrator\MDGsm.DbMigrator.csproj'
    $migratorExecutable = Join-Path $repositoryRoot 'artifacts\windows-publish\migrator\MDGsm.DbMigrator.exe'
    $expectedArchiveHash = '74f3740a2e7844118857f297c2067d226f8f2b0652de96022ce54bb27cd60a79'

    if (-not (Test-Path -LiteralPath $archive -PathType Leaf)) {
        throw 'The Windows build did not stage the embedded PostgreSQL 18.7 archive for integration testing.'
    }
    $archiveHash = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($archiveHash -cne $expectedArchiveHash) {
        throw 'The staged PostgreSQL archive does not match the pinned official EDB SHA-256.'
    }
    if (-not (Test-Path -LiteralPath $sqlDirectory -PathType Container)) {
        throw 'The SQL provisioning templates are not present in the source package.'
    }
    foreach ($sqlFile in @('0000-create-database.sql','0001-create-runtime-group.sql','0002-create-api-login.sql','0003-grant-connect.sql')) {
        if (-not (Test-Path -LiteralPath (Join-Path $sqlDirectory $sqlFile) -PathType Leaf)) {
            throw ("A bundled SQL provisioning template is missing: " + $sqlFile)
        }
    }
    if (-not (Test-Path -LiteralPath $migratorExe -PathType Leaf) -or
        -not (Test-Path -LiteralPath $migrationSetupScript -PathType Leaf)) {
        throw 'The Windows build did not stage the self-contained database migrator and migration activation script.'
    }
    foreach ($grantFile in @('identityaccess-runtime-role-grants.sql','organization-first-run-runtime-role-grants.sql','accounting-first-run-runtime-role-grants.sql','auditsecurity-runtime-role-grants.sql')) {
        if (-not (Test-Path -LiteralPath (Join-Path $operationsDirectory $grantFile) -PathType Leaf)) {
            throw ('A required application Runtime grants file is missing: ' + $grantFile)
        }
    }

    $migrationExecutorSource = Get-Content -LiteralPath $migrationSetupScript -Raw
    if ($migrationExecutorSource -notmatch 'migration_runner' -or
        $migrationExecutorSource -notmatch 'mdgsm_schema_owner' -or
        $migrationExecutorSource -notmatch 'APPLY-TO-NON-DISPOSABLE-DATABASE' -or
        $migrationExecutorSource -notmatch 'ReadToEndAsync') {
        throw 'The application migration executor does not satisfy the protected-credential, fixed-identity and bounded-run contract.'
    }

    $source = Get-Content -LiteralPath $provisionerPath -Raw
    $apiInstallerPath = Join-Path $repositoryRoot 'installer\Install-MDGsmApiService.ps1'
    $apiInstallerSource = Get-Content -LiteralPath $apiInstallerPath -Raw
    $networkProvisionerPath = Join-Path $repositoryRoot 'installer\Configure-MDGsmNetwork.ps1'
    $networkProvisionerSource = Get-Content -LiteralPath $networkProvisionerPath -Raw
    if ($source -notmatch 'auditsecurity-runtime-role-grants\.sql' -or
        $source -notmatch 'audit_security_ingest' -or
        $source -notmatch 'mdgsm_audit_delivery_worker' -or
        $apiInstallerSource -notmatch 'auditsecurity-runtime-role-grants\.sql') {
        throw 'The offline installer does not provision and require the dedicated AuditSecurity database identities and grants.'
    }
    if ($networkProvisionerSource -notmatch 'Get-OrCreateAuditSecurityClientCertificate' -or
        $networkProvisionerSource -notmatch 'ClientCertificateSha256Fingerprint' -or
        $networkProvisionerSource -notmatch 'Add-ServiceReadAccessToPrivateKey') {
        throw 'The offline network provisioner does not create and protect the pinned AuditSecurity mTLS client certificate.'
    }
    if ($source -match '(?i)Invoke-WebRequest|get\.enterprisedb\.com|MDGsmPgSvc|ServicePassword') {
        throw 'The end-user PostgreSQL provisioner still contains an online download or product-owned Windows password account path.'
    }
    if ($source -notmatch 'PostgreSqlArchivePath' -or
        $source -notmatch 'ProvisioningSqlDirectory' -or
        $source -notmatch 'DatabaseMigratorPath' -or
        $source -notmatch 'ApplicationMigrationScriptPath' -or
        $source -notmatch 'Apply-MDGsmApplicationMigrations' -or
        $source -match 'No application schema migrations were executed' -or
        $source -notmatch 'postgresql-18\.7-2-windows-x64-binaries\.zip') {
        throw 'The central PostgreSQL provisioner does not bind to the embedded archive and bundled SQL directory.'
    }

    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
    $archiveHandle = [System.IO.Compression.ZipFile]::OpenRead($archive)
    try {
        $entries = @($archiveHandle.Entries | ForEach-Object { $_.FullName })
        foreach ($binary in @('postgres.exe','pg_ctl.exe','initdb.exe','psql.exe','pg_isready.exe','pg_controldata.exe')) {
            if ($entries -notcontains ("pgsql/bin/" + $binary)) {
                throw ("The embedded archive is missing the required EDB binary: " + $binary)
            }
        }
    } finally { $archiveHandle.Dispose() }
    Write-Host 'PASS: offline PostgreSQL archive SHA-256, EDB binary set, bundled SQL templates, migration executable/script, module Runtime grants and no target-host downloader.'
}

Assert-OfflineProvisioningContract

function Assert-InvalidPostgresStateCannotChangeAcl {
    $provisioningRoot = Join-Path $env:ProgramData 'MD-Gsm\Provisioning'
    $stateDirectory = Join-Path $provisioningRoot 'PostgreSQL'
    $statePath = Join-Path $stateDirectory 'cluster-state.json'
    $postgresDataRoot = Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18'
    $postgresInstallRoot = Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18'

    if ((Test-Path -LiteralPath $provisioningRoot) -or
        (Test-Path -LiteralPath $postgresDataRoot) -or
        (Test-Path -LiteralPath $postgresInstallRoot) -or
        $null -ne (Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue)) {
        throw 'The invalid-state ACL regression requires a clean disposable Windows runner.'
    }

    $provisionerPath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\installer\Provision-MDGsmCentralDatabase.ps1'))
    New-Item -ItemType Directory -Path $stateDirectory -Force | Out-Null
    try {
        # Existing state path is the resume signal, but invalid content must
        # not grant permission to modify ACLs or create any other product path.
        [System.IO.File]::WriteAllText($statePath, '{}', [System.Text.UTF8Encoding]::new($false))
        $rootSddlBefore = (Get-Acl -LiteralPath $provisioningRoot -ErrorAction Stop).Sddl
        $stateDirectorySddlBefore = (Get-Acl -LiteralPath $stateDirectory -ErrorAction Stop).Sddl
        $stateFileSddlBefore = (Get-Acl -LiteralPath $statePath -ErrorAction Stop).Sddl

        $embeddedArchive = Join-Path $PSScriptRoot '..\artifacts\dependencies\postgresql-18.7-2-windows-x64-binaries.zip'
        $sqlDirectory = Join-Path $PSScriptRoot '..\database\provisioning'
        $output = & $powerShell51 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $provisionerPath -InstallDirectory $installDirectory -PostgreSqlArchivePath $embeddedArchive -ProvisioningSqlDirectory $sqlDirectory 2>&1
        $exitCode = $LASTEXITCODE
        if ($exitCode -eq 0) {
            throw 'The central PostgreSQL provisioner accepted a malformed pre-existing state file.'
        }

        $diagnostic = @($output | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
        if ($diagnostic -notmatch '(?i)installation state is invalid or does not match this product') {
            throw ('The provisioner rejected malformed state for an unexpected reason: ' + $diagnostic)
        }

        $rootSddlAfter = (Get-Acl -LiteralPath $provisioningRoot -ErrorAction Stop).Sddl
        $stateDirectorySddlAfter = (Get-Acl -LiteralPath $stateDirectory -ErrorAction Stop).Sddl
        $stateFileSddlAfter = (Get-Acl -LiteralPath $statePath -ErrorAction Stop).Sddl
        if ($rootSddlAfter -cne $rootSddlBefore -or
            $stateDirectorySddlAfter -cne $stateDirectorySddlBefore -or
            $stateFileSddlAfter -cne $stateFileSddlBefore) {
            throw 'The provisioner changed an existing provisioning/state ACL before rejecting the malformed state file.'
        }
        if ((Test-Path -LiteralPath $postgresDataRoot) -or
            (Test-Path -LiteralPath $postgresInstallRoot) -or
            $null -ne (Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue)) {
            throw 'The provisioner created a PostgreSQL service, service account, binary path or data path after rejecting malformed state.'
        }
        Write-Host 'PASS: malformed PostgreSQL provisioning state was rejected without changing existing ACLs or creating service/account/data/install paths.'
    }
    finally {
        Remove-Item -LiteralPath $provisioningRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Assert-InvalidPostgresStateCannotChangeAcl

$initialMarker = Get-ItemProperty -LiteralPath $keyMarkerPath -Name $keyMarkerName -ErrorAction SilentlyContinue
if ($null -ne $initialMarker -and [int]$initialMarker.$keyMarkerName -eq 1) {
    throw 'The hosted Windows runner is expected to be clean; refusing to reuse a prior key-provisioned marker.'
}

$resolvedInstaller = (Resolve-Path -LiteralPath $InstallerPath).Path
$uninstaller = Join-Path $installDirectory 'unins000.exe'

function Invoke-ServiceSetupPhase([string] $Phase) {
    if (-not (Test-Path -LiteralPath $serviceSetupScript -PathType Leaf)) {
        throw "The service setup script is missing while testing phase '$Phase'."
    }
    $output = & $powerShell51 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $serviceSetupScript -InstallDirectory $installDirectory -ServiceStatePath $serviceStatePath -Phase $Phase 2>&1
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
        throw ("Service setup phase '$Phase' failed with exit code $exitCode." + [Environment]::NewLine + ($output -join [Environment]::NewLine))
    }
    Write-Host ("PASS: service setup phase '$Phase' completed.")
}

function Assert-KeyProvisionedMarker([string] $Phase) {
    $marker = Get-ItemProperty -LiteralPath $keyMarkerPath -Name $keyMarkerName -ErrorAction SilentlyContinue
    if ($null -eq $marker -or [int]$marker.$keyMarkerName -ne 1) {
        throw "The non-secret key-provisioned registry marker is missing after phase '$Phase'."
    }
}

function Invoke-SystemInstaller([string] $Phase, [switch] $WizardLaunchSmoke) {
    $log = Join-Path $env:TEMP ("MD-Gsm-Setup-" + $Phase + ".log")
    if (Test-Path -LiteralPath $log) { Remove-Item -LiteralPath $log -Force }
    $arguments = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /DIR="' +
        $installDirectory + '" /LOG="' + $log + '"'
    if ($WizardLaunchSmoke) {
        $arguments += ' /O46WizardLaunchSmoke=1'
    }

    # Do not use Start-Process -Wait here. PowerShell waits for the entire
    # process tree with -Wait, including the interactive Desktop Wizard that
    # Inno Setup deliberately launches with ExecAsOriginalUser/ewNoWait.
    # WaitForExit on this exact Process handle waits only for the Inno Setup
    # process. The Wizard is launched by CurStepChanged(ssDone), so inspect it
    # only after Setup has completed its own final step and returned.
    $process = Start-Process -FilePath $resolvedInstaller -ArgumentList $arguments -PassThru
    if ($null -eq $process) {
        throw "Installer phase '$Phase' did not return a process handle."
    }

    try {
        $timeoutMilliseconds = 20 * 60 * 1000
        if (-not $process.WaitForExit($timeoutMilliseconds)) {
            $tail = if (Test-Path -LiteralPath $log) {
                (Get-Content -LiteralPath $log -Tail 100) -join [Environment]::NewLine
            } else {
                'Inno Setup did not create an installation log.'
            }
            $diagnostics = ''
            try {
                $diagnostics = Get-ServiceFailureDiagnostics $Phase
            } catch {
                $diagnostics = "Could not collect service setup diagnostics: " + $_.Exception.ToString()
            }
            throw ("Installer phase '" + $Phase + "' did not exit within 1200 seconds." +
                [Environment]::NewLine + $tail +
                [Environment]::NewLine + "=== PREPARE / SERVICE SETUP DIAGNOSTICS ===" +
                [Environment]::NewLine + $diagnostics)
        }

        $process.Refresh()
        if ($process.ExitCode -ne 0) {
            $tail = if (Test-Path -LiteralPath $log) {
                (Get-Content -LiteralPath $log -Tail 100) -join [Environment]::NewLine
            } else {
                'Inno Setup did not create an installation log.'
            }
            $diagnostics = ''
            try {
                $diagnostics = Get-ServiceFailureDiagnostics $Phase
            } catch {
                $diagnostics = "Could not collect service setup diagnostics: " + $_.Exception.ToString()
            }
            throw ("Installer phase '" + $Phase + "' failed with exit code " + $process.ExitCode + "." +
                [Environment]::NewLine + $tail +
                [Environment]::NewLine + "=== PREPARE / SERVICE SETUP DIAGNOSTICS ===" +
                [Environment]::NewLine + $diagnostics)
        }

        if (-not (Test-Path -LiteralPath $log -PathType Leaf)) {
            throw "Installer phase '$Phase' returned success without an Inno Setup log."
        }
        Write-Host ("PASS: installer phase '" + $Phase + "' completed with exit code " + $process.ExitCode)

        if ($WizardLaunchSmoke) {
            # Inno Setup calls CurStepChanged(ssDone) after copying the files,
            # provisioning the API service and writing the Wizard readiness
            # receipt. Its ExecAsOriginalUser launch occurs there, immediately
            # before Setup exits. Searching before WaitForExit races that
            # launch and falsely reports that no Wizard was displayed.
            Write-Host 'Central Setup completed; waiting for its real WPF first-run Wizard in the original interactive session.'
            Assert-InteractiveWizardWindow
            Write-Host 'PASS: the interactive WPF Wizard is retained under the verified original Setup user for the O-46 Owner claim E2E.'
        }
    }
    catch {
        # The runner is disposable. Stop only the exact Setup process if its
        # own bounded wait or the Wizard assertion failed; do not kill unrelated
        # Desktop processes or wait on all descendants.
        try {
            $process.Refresh()
            if (-not $process.HasExited) {
                Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
                $null = $process.WaitForExit(10000)
            }
        } catch {
            # Preserve the original installer/test failure.
        }
        throw
    }
    finally {
        $process.Dispose()
    }
}

function Assert-InteractiveWizardWindow {
    $expectedTitle = 'راه‌اندازی اولیه سرور — MD-Gsm'
    $expectedUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
    $expectedSessionId = [System.Diagnostics.Process]::GetCurrentProcess().SessionId
    $deadline = [DateTime]::UtcNow.AddSeconds(25)
    $wizardProcess = $null

    while ([DateTime]::UtcNow -lt $deadline) {
        foreach ($candidate in @(Get-Process -Name 'MDGsm.Desktop' -ErrorAction SilentlyContinue)) {
            try {
                $candidate.Refresh()
                if ($candidate.SessionId -eq $expectedSessionId -and
                    $candidate.MainWindowHandle -ne [IntPtr]::Zero -and
                    [string]::Equals($candidate.MainWindowTitle, $expectedTitle, [StringComparison]::Ordinal)) {
                    $wizardProcess = $candidate
                    break
                }
            } catch {
                # Allow the WPF message loop to finish creating its main window.
            }
        }
        if ($null -ne $wizardProcess) { break }
        Start-Sleep -Milliseconds 250
    }

    if ($null -eq $wizardProcess) {
        $observed = @(Get-Process -Name 'MDGsm.Desktop' -ErrorAction SilentlyContinue |
            ForEach-Object {
                $_.Refresh()
                'PID=' + $_.Id + '; Session=' + $_.SessionId +
                    '; HWND=' + $_.MainWindowHandle + '; Title=' + $_.MainWindowTitle
            })
        $explorer = @(Get-Process -Name 'explorer' -ErrorAction SilentlyContinue |
            ForEach-Object { 'PID=' + $_.Id + '; Session=' + $_.SessionId })
        $setupLogPath = Join-Path $env:TEMP 'MD-Gsm-Setup-initial-install.log'
        $setupLogTail = if (Test-Path -LiteralPath $setupLogPath) {
            (Get-Content -LiteralPath $setupLogPath -Tail 100) -join [Environment]::NewLine
        } else {
            'Inno Setup log was not found at: ' + $setupLogPath
        }
        $tokenGroups = (& (Join-Path $env:windir 'System32\whoami.exe') /groups 2>&1 |
            Where-Object { [string]$_ -match 'S-1-16-|Mandatory Label|Label' }) -join '; '
        throw ("Central Setup did not display the WPF first-run Wizard in the original interactive session. " +
            "ExpectedTitle='" + $expectedTitle + "'; Session=" + $expectedSessionId +
            "; Observed=" + ($observed -join ' | ') +
            "; Explorer=" + ($explorer -join ' | ') +
            "; TokenLabels=" + $tokenGroups +
            [Environment]::NewLine + "=== INNO SETUP LOG TAIL ===" +
            [Environment]::NewLine + $setupLogTail)
    }

    $processInfo = Get-CimInstance Win32_Process -Filter ("ProcessId={0}" -f $wizardProcess.Id)
    if ($null -eq $processInfo) {
        Stop-Process -Id $wizardProcess.Id -Force -ErrorAction SilentlyContinue
        throw 'The first-run Wizard process could not be inspected after window creation.'
    }
    $owner = Invoke-CimMethod -InputObject $processInfo -MethodName GetOwner
    if ($owner.ReturnValue -ne 0) {
        Stop-Process -Id $wizardProcess.Id -Force -ErrorAction SilentlyContinue
        throw 'The first-run Wizard process owner could not be established.'
    }
    $actualUser = [string]$owner.Domain + '\' + [string]$owner.User
    if (-not [string]::Equals($actualUser, $expectedUser, [StringComparison]::OrdinalIgnoreCase)) {
        Stop-Process -Id $wizardProcess.Id -Force -ErrorAction SilentlyContinue
        throw ("ExecAsOriginalUser launched the Wizard under an unexpected identity. Expected='" +
            $expectedUser + "'; Actual='" + $actualUser + "'.")
    }

    $script:initialWizardProcess = $wizardProcess
    $script:initialWizardUser = $actualUser
    $script:initialWizardSessionId = [int]$wizardProcess.SessionId
    Write-Host ("PASS: Central Setup ExecAsOriginalUser displayed the actual WPF first-run Wizard and retained it for the end-to-end Owner claim. " +
        "PID=" + $wizardProcess.Id + "; Session=" + $wizardProcess.SessionId +
        "; User=" + $actualUser + "; Title='" + $wizardProcess.MainWindowTitle + "'.")
}

function Get-ServiceFailureDiagnostics([string] $Phase) {
    $sections = [System.Collections.Generic.List[string]]::new()
    $service = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
    if ($null -eq $service) {
        $sections.Add("Win32_Service: MDGsmApi registration not found.")
    } else {
        $sections.Add("Win32_Service details:")
        $sections.Add(($service | Select-Object Name, State, Status, StartName, StartMode, ProcessId,
            ExitCode, ServiceSpecificExitCode, PathName | Format-List | Out-String))
    }

    $scExe = Join-Path $env:windir 'System32\sc.exe'
    $sections.Add("sc.exe queryex:")
    $sections.Add((& $scExe queryex $serviceName 2>&1 | Out-String))
    $sections.Add("sc.exe qc:")
    $sections.Add((& $scExe qc $serviceName 2>&1 | Out-String))

    try {
        $listeners = @(Get-NetTCPConnection -LocalPort 5081 -State Listen -ErrorAction Stop)
        if ($listeners.Count -eq 0) {
            $sections.Add("TCP listener: no process is listening on HTTPS port 5081.")
        }
        foreach ($listener in $listeners) {
            $owner = Get-CimInstance Win32_Process -Filter ("ProcessId={0}" -f $listener.OwningProcess)
            $sections.Add(("HTTPS listener: Address={0}; Port={1}; PID={2}; Process={3}; Executable={4}" -f
                $listener.LocalAddress, $listener.LocalPort, $listener.OwningProcess, $owner.Name, $owner.ExecutablePath))
        }
    } catch {
        $sections.Add("Could not inspect TCP listener ownership: $($_.Exception.Message)")
    }

    $eventStart = (Get-Date).AddMinutes(-10)
    foreach ($logName in @('System', 'Application')) {
        try {
            # Capture all recent warnings/errors, regardless of provider/source name.
            # EventLog provider source names can differ across Windows/.NET versions.
            $events = Get-WinEvent -FilterHashtable @{
                LogName = $logName
                StartTime = $eventStart
                Level = @(1, 2, 3)
            } -ErrorAction Stop |
                Sort-Object TimeCreated -Descending |
                Select-Object -First 30
            if ($events.Count -gt 0) {
                $sections.Add("Recent $logName events:")
                foreach ($event in $events) {
                    $message = [string]$event.Message
                    if ($message.Length -gt 3000) { $message = $message.Substring(0, 3000) }
                    $sections.Add(("{0:o} [{1}] EventId={2} Level={3}{4}{5}" -f
                        $event.TimeCreated, $event.ProviderName, $event.Id, $event.LevelDisplayName,
                        [Environment]::NewLine, $message))

                    # Some EventLog providers emit an EventId=0 record whose
                    # localized Message is empty. Preserve its structured data.
                    if ([string]::IsNullOrWhiteSpace($message) -and
                        $event.ProviderName -match 'Application|MD-Gsm|\.NET Runtime') {
                        $properties = @($event.Properties | ForEach-Object { [string]$_.Value }) -join ' | '
                        if ($properties.Length -gt 3000) { $properties = $properties.Substring(0, 3000) }
                        $sections.Add("Event property data: " + $properties)
                        $eventXml = [string]$event.ToXml()
                        if ($eventXml.Length -gt 6000) { $eventXml = $eventXml.Substring(0, 6000) }
                        $sections.Add("Event XML: " + $eventXml)
                    }
                }
            } else {
                $sections.Add("No matching recent events in $logName.")
            }
        } catch {
            $sections.Add("Could not read $logName event log: $($_.Exception.Message)")
        }
    }

    $serviceSetupLog = Join-Path $env:TEMP 'MD-Gsm-ApiServiceSetup.log'
    if (Test-Path -LiteralPath $serviceSetupLog -PathType Leaf) {
        $sections.Add("PowerShell API service setup log:")
        $sections.Add((Get-Content -LiteralPath $serviceSetupLog -Tail 120 | Out-String))
    }

    $setupLog = Join-Path $env:TEMP ("MD-Gsm-Setup-" + $Phase + ".log")
    if (Test-Path -LiteralPath $setupLog -PathType Leaf) {
        $sections.Add("Inno Setup log tail:")
        $sections.Add((Get-Content -LiteralPath $setupLog -Tail 50 | Out-String))
    }

    return ($sections -join [Environment]::NewLine)
}

function Get-ExpectedIpv4Cidr([string] $Address, [int] $PrefixLength) {
    $bytes = [System.Net.IPAddress]::Parse($Address).GetAddressBytes()
    $networkBytes = [byte[]]::new(4)
    for ($index = 0; $index -lt 4; $index++) {
        $bits = [Math]::Max(0, [Math]::Min(8, $PrefixLength - (8 * $index)))
        if ($bits -eq 0) { $networkBytes[$index] = 0 }
        elseif ($bits -eq 8) { $networkBytes[$index] = $bytes[$index] }
        else {
            $mask = (0xff -shl (8 - $bits)) -band 0xff
            $networkBytes[$index] = [byte]($bytes[$index] -band $mask)
        }
    }
    return ('{0}/{1}' -f ([System.Net.IPAddress]::new($networkBytes).ToString()), $PrefixLength)
}

# Normalize the equivalent IPv4 subnet formats exposed by Windows Firewall.
# An address without a prefix represents one exact host (/32).
function ConvertTo-CanonicalIpv4Network([string] $AddressSpecification) {
    if ([string]::IsNullOrWhiteSpace($AddressSpecification)) {
        throw 'A firewall address filter contains an empty address specification.'
    }

    $parts = $AddressSpecification.Trim() -split '/', 2
    $address = [System.Net.IPAddress]::Parse($parts[0].Trim())
    if ($address.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
        throw ("Firewall address is not IPv4: " + $AddressSpecification)
    }

    if ($parts.Count -eq 1) {
        $prefixLength = 32
    } else {
        $prefixText = $parts[1].Trim()
        if ($prefixText -match '^\d{1,2}$') {
            $prefixLength = [int]$prefixText
            if ($prefixLength -lt 0 -or $prefixLength -gt 32) {
                throw ("Firewall IPv4 prefix is outside 0..32: " + $AddressSpecification)
            }
        } else {
            $maskAddress = [System.Net.IPAddress]::Parse($prefixText)
            if ($maskAddress.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
                throw ("Firewall subnet mask is not IPv4: " + $AddressSpecification)
            }
            $prefixLength = 0
            $zeroBitSeen = $false
            foreach ($octet in $maskAddress.GetAddressBytes()) {
                for ($bit = 7; $bit -ge 0; $bit--) {
                    $isSet = (($octet -band (1 -shl $bit)) -ne 0)
                    if ($isSet) {
                        if ($zeroBitSeen) {
                            throw ("Firewall subnet mask is not contiguous: " + $AddressSpecification)
                        }
                        $prefixLength++
                    } else {
                        $zeroBitSeen = $true
                    }
                }
            }
        }
    }

    $addressBytes = $address.GetAddressBytes()
    $networkBytes = [byte[]]::new(4)
    for ($index = 0; $index -lt 4; $index++) {
        $bits = [Math]::Max(0, [Math]::Min(8, $prefixLength - (8 * $index)))
        if ($bits -eq 0) { $networkBytes[$index] = 0 }
        elseif ($bits -eq 8) { $networkBytes[$index] = $addressBytes[$index] }
        else {
            $mask = (0xff -shl (8 - $bits)) -band 0xff
            $networkBytes[$index] = [byte]($addressBytes[$index] -band $mask)
        }
    }

    return ('{0}/{1}' -f ([System.Net.IPAddress]::new($networkBytes).ToString()), $prefixLength)
}

function Read-MachineLocalNetworkConfiguration([int] $TimeoutSeconds = 15) {
    # Configure-MDGsmNetwork.ps1 commits api-network.json with a same-directory
    # atomic replacement. A SYSTEM reconciliation can briefly hold the target
    # while File.Replace swaps it. Readers must retry that short sharing window
    # and parse a complete snapshot instead of failing installer readiness.
    if ($TimeoutSeconds -lt 1 -or $TimeoutSeconds -gt 60) {
        throw 'The machine-local network configuration read timeout must be between 1 and 60 seconds.'
    }

    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    $lastError = 'No read attempt was made.'
    do {
        try {
            if (-not (Test-Path -LiteralPath $networkConfigPath -PathType Leaf)) {
                throw 'The machine-local HTTPS network configuration is not present yet.'
            }

            $json = [System.IO.File]::ReadAllText($networkConfigPath, [System.Text.Encoding]::UTF8)
            if ([string]::IsNullOrWhiteSpace($json)) {
                throw 'The machine-local HTTPS network configuration is temporarily empty.'
            }

            $configuration = ConvertFrom-Json -InputObject $json -ErrorAction Stop
            if ($null -eq $configuration -or $null -eq $configuration.Network) {
                throw 'The machine-local HTTPS network configuration has no Network section.'
            }

            return $configuration
        } catch {
            $lastError = $_.Exception.Message
        }

        if ([DateTime]::UtcNow -lt $deadline) {
            Start-Sleep -Milliseconds 200
        }
    } while ([DateTime]::UtcNow -lt $deadline)

    throw ("The machine-local HTTPS network configuration did not become readable and valid within " +
        "$TimeoutSeconds seconds. LastError=$lastError")
}

function Wait-ForStableApiService([string] $Phase) {
    # A privileged network re-evaluation writes the new HTTPS configuration
    # before it restarts MDGsmApi. The test must not mistake that intentional
    # stop/start window for a failed service. Require a live HTTPS response and
    # the same Running service PID on consecutive SCM observations.
    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $deadline = [DateTime]::UtcNow.AddSeconds(60)
    $lastObservedState = 'NotObserved'
    do {
        $candidate = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
        $lastObservedState = if ($null -eq $candidate) { 'Absent' } else { [string]$candidate.State }
        if ($null -ne $candidate -and
            $candidate.State -eq 'Running' -and
            [string]::Equals(([string]$candidate.StartName).Trim(), 'NT AUTHORITY\LocalService', [StringComparison]::OrdinalIgnoreCase) -and
            [int]$candidate.ProcessId -gt 0) {
            try {
                if (Test-Path -LiteralPath $networkConfigPath -PathType Leaf) {
                    $networkConfig = Read-MachineLocalNetworkConfiguration -TimeoutSeconds 2
                    $apiUri = [Uri]([string]$networkConfig.Network.ApiBaseUrl)
                    if ($apiUri.Scheme -eq 'https' -and $apiUri.Port -eq 5081) {
                        $healthUri = [Uri]::new($apiUri, 'health/live').AbsoluteUri
                        $response = Invoke-WebRequest -UseBasicParsing -Uri $healthUri -TimeoutSec 4 -ErrorAction Stop
                        if ($response.StatusCode -eq 200) {
                            $confirmed = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
                            if ($null -ne $confirmed -and
                                $confirmed.State -eq 'Running' -and
                                [string]::Equals(([string]$confirmed.StartName).Trim(), 'NT AUTHORITY\LocalService', [StringComparison]::OrdinalIgnoreCase) -and
                                [int]$confirmed.ProcessId -eq [int]$candidate.ProcessId) {
                                return $confirmed
                            }
                            if ($null -eq $confirmed) { $lastObservedState = 'AbsentAfterHealthProbe' }
                            else { $lastObservedState = [string]$confirmed.State + '/PidChanged' }
                        }
                    }
                }
            } catch {
                # Service startup, listener rebinding or TLS readiness may still
                # be settling. Retry until the bounded deadline; never disable
                # certificate validation or accept an HTTP fallback.
            }
        }
        Start-Sleep -Milliseconds 500
    } while ([DateTime]::UtcNow -lt $deadline)

    $diagnostics = Get-ServiceFailureDiagnostics $Phase
    Write-Host ("SERVICE STABILITY DIAGNOSTICS after phase '$Phase': LastObservedState=" +
        $lastObservedState + [Environment]::NewLine + $diagnostics)
    throw "MDGsmApi did not reach stable Running + HTTPS liveness after phase '$Phase'."
}

function Assert-ServiceReady([string] $Phase) {
    $service = Wait-ForStableApiService $Phase
    $configuredServiceAccount = ([string]$service.StartName).Trim()
    if ($null -eq $service -or
        -not [string]::Equals($configuredServiceAccount, 'NT AUTHORITY\LocalService', [StringComparison]::OrdinalIgnoreCase)) {
        $diagnostics = Get-ServiceFailureDiagnostics $Phase
        Write-Host ("SERVICE IDENTITY DIAGNOSTICS after phase '$Phase':" + [Environment]::NewLine + $diagnostics)
        throw ("MDGsmApi is not running as LocalService after phase '{0}'. StartName='{1}'." -f $Phase, $configuredServiceAccount)
    }

    try {
        $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
        $networkConfig = Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15
        $network = $networkConfig.Network
        if ([bool]$network.RemoteAccessEnabled) {
            $interfaceAddress = Get-NetIPAddress -IPAddress ([string]$network.BindAddress) -AddressFamily IPv4 -ErrorAction Stop |
                Where-Object { $_.InterfaceAlias -eq [string]$network.InterfaceAlias } |
                Select-Object -First 1
            if ($null -eq $interfaceAddress) {
                throw 'The selected HTTPS bind address does not belong to the recorded Windows interface.'
            }
            $expectedCidr = Get-ExpectedIpv4Cidr -Address ([string]$network.BindAddress) -PrefixLength ([int]$interfaceAddress.PrefixLength)
            if ($expectedCidr -ne [string]$network.NetworkCidr) {
                throw ("The installer calculated an incorrect network CIDR. Expected=" + $expectedCidr + "; actual=" + [string]$network.NetworkCidr)
            }
        }
        if ($network.Mode -ne 'Https' -or [int]$network.Port -ne 5081 -or
            [string]::IsNullOrWhiteSpace([string]$network.CertificateThumbprint) -or
            ([string]$network.RootCaThumbprint -replace '[^0-9A-Fa-f]', '') -notmatch '^[0-9A-Fa-f]{40}
            [string]::IsNullOrWhiteSpace([string]$network.ApiBaseUrl)) {
            throw 'The installed API network configuration does not prove a selected HTTPS listener, leaf certificate and pinned root CA.'
        }

        $rootSigningCertificate = Get-Item -LiteralPath ("Cert:\LocalMachine\My\" + [string]$network.RootCaThumbprint) -ErrorAction Stop
        if (-not $rootSigningCertificate.HasPrivateKey) {
            throw 'The pinned MD-Gsm root signing certificate is not retained in LocalMachine My.'
        }
        $rootTrustMatches = @(Get-ChildItem -Path Cert:\LocalMachine\Root |
            Where-Object { $_.Thumbprint -eq [string]$network.RootCaThumbprint })
        if ($rootTrustMatches.Count -ne 1 -or $rootTrustMatches[0].HasPrivateKey) {
            throw 'LocalMachine Root must contain exactly one public-only copy of the pinned MD-Gsm root CA.'
        }
        $leafCertificate = Get-Item -LiteralPath ("Cert:\LocalMachine\My\" + [string]$network.CertificateThumbprint) -ErrorAction Stop
        if (-not $leafCertificate.HasPrivateKey -or $leafCertificate.Issuer -ne $rootSigningCertificate.Subject) {
            throw 'The configured API TLS leaf certificate is not held in LocalMachine My or is not issued by the pinned MD-Gsm CA.'
        }

        $apiUri = [Uri]$network.ApiBaseUrl
        if ($apiUri.Scheme -ne 'https' -or $apiUri.Port -ne 5081) {
            throw 'The central API base URL is not HTTPS on the approved port 5081.'
        }
        $healthUri = [Uri]::new($apiUri, 'health/live').AbsoluteUri
        $response = Invoke-WebRequest -UseBasicParsing -Uri $healthUri -TimeoutSec 8
        if ($response.StatusCode -ne 200) {
            throw "MDGsmApi liveness returned HTTP $($response.StatusCode)."
        }
        $payload = $response.Content | ConvertFrom-Json
        if ($payload.product -ne 'MD-Gsm' -or $payload.status -ne 'alive' -or
            $payload.scope -ne 'process-liveness-only') {
            throw 'The liveness endpoint did not return the expected MD-Gsm process identity payload.'
        }

        $systemUri = [Uri]::new($apiUri, '/api/v1/system/info').AbsoluteUri
        $systemResponse = Invoke-WebRequest -UseBasicParsing -Uri $systemUri -TimeoutSec 8
        if ($systemResponse.StatusCode -ne 200) {
            throw "The independent system-info route returned HTTP $($systemResponse.StatusCode)."
        }
        $systemPayload = $systemResponse.Content | ConvertFrom-Json
        if ($systemPayload.data.product -ne 'MD-Gsm') {
            throw 'The independent system-info route did not identify MD-Gsm.'
        }

        $readyUri = [Uri]::new($apiUri, 'health/ready').AbsoluteUri
        $readyResponse = Invoke-WebRequest -UseBasicParsing -Uri $readyUri -TimeoutSec 10
        if ($readyResponse.StatusCode -ne 200) {
            throw "The API readiness endpoint returned HTTP $($readyResponse.StatusCode); the installer must not report success without PostgreSQL."
        }
        $readyPayload = $readyResponse.Content | ConvertFrom-Json
        if ($readyPayload.status -ne 'ready' -or $readyPayload.dependency -ne 'postgresql' -or
            $readyPayload.identity -ne 'verified' -or $readyPayload.serverMajor -ne 18) {
            throw 'The API readiness response did not prove PostgreSQL 18 runtime identity.'
        }

        # Two independent PowerShell client processes issue requests at the same
        # time. This proves the central HTTPS listener accepts concurrent clients.
        $parallelJobs = @(
            Start-Job -ScriptBlock {
                param($Target)
                (Invoke-WebRequest -UseBasicParsing -Uri $Target -TimeoutSec 12).StatusCode
            } -ArgumentList $healthUri
            Start-Job -ScriptBlock {
                param($Target)
                (Invoke-WebRequest -UseBasicParsing -Uri $Target -TimeoutSec 12).StatusCode
            } -ArgumentList $healthUri
        )
        try {
            $null = Wait-Job -Job $parallelJobs -Timeout 20
            if (@($parallelJobs | Where-Object { $_.State -ne 'Completed' }).Count -gt 0) {
                throw 'Two concurrent HTTPS clients did not both complete within 20 seconds.'
            }
            $parallelStatuses = @($parallelJobs | Receive-Job -ErrorAction Stop)
            if ($parallelStatuses.Count -ne 2 -or @($parallelStatuses | Where-Object { [int]$_ -ne 200 }).Count -gt 0) {
                throw 'The two concurrent HTTPS clients did not both receive HTTP 200.'
            }
        } finally {
            $parallelJobs | Remove-Job -Force -ErrorAction SilentlyContinue
        }

        $listeners = @(Get-NetTCPConnection -LocalPort ([int]$network.Port) -State Listen -ErrorAction Stop)
        if (-not ($listeners.OwningProcess -contains [uint32]$service.ProcessId)) {
            throw "HTTPS port $($network.Port) is not owned by the registered MDGsmApi service process (service PID $($service.ProcessId))."
        }
        if (-not ($listeners.LocalAddress -contains [string]$network.BindAddress)) {
            throw 'The HTTPS listener is not bound to the exact address selected from Windows network configuration.'
        }

        $legacyHttpListeners = @(Get-NetTCPConnection -LocalPort 5080 -State Listen -ErrorAction SilentlyContinue)
        if ($legacyHttpListeners.Count -gt 0) {
            throw 'The legacy HTTP API listener on port 5080 is still active; an HTTP downgrade path remains.'
        }

        $firewallRules = @(Get-NetFirewallRule -PolicyStore ActiveStore -Name 'MDGsmApiHttps5081' -ErrorAction SilentlyContinue)
        $firewallRule = if ($firewallRules.Count -eq 1) { $firewallRules[0] } else { $null }
        if ([bool]$network.RemoteAccessEnabled) {
            if ($null -eq $firewallRule) {
                $relatedRules = @(Get-NetFirewallRule -ErrorAction SilentlyContinue |
                    Where-Object { $_.Name -match 'MDGsm|MD-Gsm' -or $_.DisplayName -match 'MD-Gsm|MDGsm' } |
                    Select-Object -First 12 Name, DisplayName, Enabled, Direction, Action, Profile)
                $relatedSummary = ($relatedRules | ConvertTo-Json -Depth 4 -Compress)
                throw ('Remote HTTPS is configured but the exact MDGsmApiHttps5081 firewall rule is missing. ' +
                    'BindAddress=' + [string]$network.BindAddress +
                    '; NetworkCidr=' + [string]$network.NetworkCidr +
                    '; InterfaceAlias=' + [string]$network.InterfaceAlias +
                    '; WindowsProfile=' + [string]$network.WindowsProfile +
                    '; RelatedRules=' + $relatedSummary)
            }
            if ($firewallRule.Enabled -ne 'True' -or
                $firewallRule.Direction -ne 'Inbound' -or
                $firewallRule.Action -ne 'Allow' -or
                [string]$firewallRule.Profile -ne [string]$network.WindowsProfile) {
                throw ('The effective MDGsmApiHttps5081 firewall rule does not match the enabled inbound Allow profile. ' +
                    'Enabled=' + [string]$firewallRule.Enabled +
                    '; Direction=' + [string]$firewallRule.Direction +
                    '; Action=' + [string]$firewallRule.Action +
                    '; Profile=' + [string]$firewallRule.Profile +
                    '; ExpectedProfile=' + [string]$network.WindowsProfile)
            }
            if ($network.BindAddress -in @('127.0.0.1', '::1') -or
                [string]::IsNullOrWhiteSpace([string]$network.NetworkCidr)) {
                throw ('Remote HTTPS is enabled without a usable private bind address and CIDR. ' +
                    'BindAddress=' + [string]$network.BindAddress +
                    '; NetworkCidr=' + [string]$network.NetworkCidr)
            }
            $addressFilter = @()
            $addressFilterError = $null
            $addressFilterDeadline = [DateTime]::UtcNow.AddSeconds(8)
            do {
                try {
                    $addressFilter = @($firewallRule | Get-NetFirewallAddressFilter -PolicyStore ActiveStore -ErrorAction Stop)
                    $addressFilterError = $null
                } catch {
                    $addressFilter = @()
                    $addressFilterError = $_.Exception.Message
                }

                if ($addressFilter.Count -eq 1) { break }
                if ([DateTime]::UtcNow -lt $addressFilterDeadline) {
                    Start-Sleep -Milliseconds 200
                }
            } while ([DateTime]::UtcNow -lt $addressFilterDeadline)

            if ($addressFilter.Count -ne 1) {
                throw ('The effective ActiveStore firewall rule did not expose exactly one associated address filter after bounded readback retry. ' +
                    'LastError=' + [string]$addressFilterError)
            }
            $actualLocalRaw = @($addressFilter | ForEach-Object { $_.LocalAddress } | ForEach-Object { [string]$_ })
            $actualRemoteRaw = @($addressFilter | ForEach-Object { $_.RemoteAddress } | ForEach-Object { [string]$_ })
            $expectedLocalCanonical = ConvertTo-CanonicalIpv4Network -AddressSpecification ([string]$network.BindAddress)
            $expectedRemoteCanonical = ConvertTo-CanonicalIpv4Network -AddressSpecification ([string]$network.NetworkCidr)
            try {
                $actualLocalCanonical = @($actualLocalRaw | ForEach-Object {
                    ConvertTo-CanonicalIpv4Network -AddressSpecification $_
                } | Sort-Object -Unique)
                $actualRemoteCanonical = @($actualRemoteRaw | ForEach-Object {
                    ConvertTo-CanonicalIpv4Network -AddressSpecification $_
                } | Sort-Object -Unique)
            } catch {
                throw ("The HTTPS firewall address filter could not be normalized safely. " +
                    "ExpectedLocal=$expectedLocalCanonical; ActualLocalRaw=$($actualLocalRaw -join ', '); " +
                    "ExpectedRemote=$expectedRemoteCanonical; ActualRemoteRaw=$($actualRemoteRaw -join ', '); " +
                    "Reason=$($_.Exception.Message)")
            }

            # Require exactly one local host and one remote subnet. A correct
            # entry accompanied by Any or another broader range must still fail.
            if ($actualLocalCanonical.Count -ne 1 -or
                $actualLocalCanonical[0] -ne $expectedLocalCanonical -or
                $actualRemoteCanonical.Count -ne 1 -or
                $actualRemoteCanonical[0] -ne $expectedRemoteCanonical) {
                throw ("The HTTPS firewall scope is not exact. " +
                    "ExpectedLocal=$expectedLocalCanonical; ActualLocalRaw=$($actualLocalRaw -join ', '); " +
                    "ActualLocalCanonical=$($actualLocalCanonical -join ', '); " +
                    "ExpectedRemote=$expectedRemoteCanonical; ActualRemoteRaw=$($actualRemoteRaw -join ', '); " +
                    "ActualRemoteCanonical=$($actualRemoteCanonical -join ', ').")
            }
            $interfaceFilter = @($firewallRule | Get-NetFirewallInterfaceFilter -PolicyStore ActiveStore -ErrorAction Stop)
            if (-not (@($interfaceFilter.InterfaceAlias) -contains [string]$network.InterfaceAlias)) {
                throw 'The HTTPS firewall rule is not restricted to the detected Windows network interface.'
            }
            $portFilter = @($firewallRule | Get-NetFirewallPortFilter -PolicyStore ActiveStore -ErrorAction Stop)
            if ($portFilter.Count -ne 1 -or [string]$portFilter[0].LocalPort -ne '5081' -or
                [string]$portFilter[0].Protocol -ne 'TCP') {
                throw 'The HTTPS firewall rule is not limited to exactly TCP 5081.'
            }
            $applicationFilter = @($firewallRule | Get-NetFirewallApplicationFilter -PolicyStore ActiveStore -ErrorAction Stop)
            $expectedApiPath = [System.IO.Path]::GetFullPath((Join-Path $installDirectory 'Api\MDGsm.Api.exe'))
            if ($applicationFilter.Count -ne 1 -or
                [string]::Compare([System.IO.Path]::GetFullPath([string]$applicationFilter[0].Program),
                    $expectedApiPath, [System.StringComparison]::OrdinalIgnoreCase) -ne 0) {
                throw 'The HTTPS firewall rule is not restricted to exactly the installed MD-Gsm API executable.'
            }
        } else {
            if ($null -ne $firewallRule -or $network.BindAddress -ne '127.0.0.1' -or
                -not [string]::IsNullOrWhiteSpace([string]$network.NetworkCidr)) {
                throw 'Loopback fallback unexpectedly exposed a network firewall rule or non-loopback binding.'
            }
        }
    } catch {
        $diagnostics = Get-ServiceFailureDiagnostics $Phase
        Write-Host ("SERVICE HTTPS DIAGNOSTICS after phase '$Phase':" + [Environment]::NewLine + $diagnostics)
        throw "MDGsmApi HTTPS/readiness failed after phase '$Phase': $($_.Exception.Message)"
    }
    Write-Host ("PASS: MDGsmApi is running as LocalService after phase '$Phase' with verified HTTPS, PostgreSQL readiness and two concurrent clients.")
}
function Assert-DatabaseProvisioning([string] $Phase) {
    $pgService = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
    if ($null -eq $pgService -or $pgService.Status -ne 'Running') {
        throw "Managed PostgreSQL 18 is not running after '$Phase'."
    }

    $pgRoot = Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18'
    $psql = Join-Path $pgRoot 'bin\psql.exe'
    $postgresServiceRecord = Get-CimInstance Win32_Service -Filter "Name='MDGsmPostgreSQL18'" -ErrorAction Stop
    $expectedPgCtl = [System.IO.Path]::GetFullPath((Join-Path $pgRoot 'bin\pg_ctl.exe'))
    $expectedPgData = [System.IO.Path]::GetFullPath((Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18\data'))
    if ($postgresServiceRecord.State -ne 'Running' -or
        -not [string]::Equals(([string]$postgresServiceRecord.StartName).Trim(), 'NT AUTHORITY\LocalService', [StringComparison]::OrdinalIgnoreCase) -or
        [string]$postgresServiceRecord.PathName -notmatch [regex]::Escape($expectedPgCtl) -or
        [string]$postgresServiceRecord.PathName -notmatch [regex]::Escape($expectedPgData)) {
        throw 'PostgreSQL service must run as LocalService from the exact product pg_ctl executable and data directory.'
    }
    $pgServiceSidOutput = & (Join-Path $env:windir 'System32\sc.exe') showsid 'MDGsmPostgreSQL18' 2>&1
    if ($LASTEXITCODE -ne 0) { throw 'Windows did not return the PostgreSQL service SID.' }
    $pgServiceSidMatch = [regex]::Match(($pgServiceSidOutput -join [Environment]::NewLine), 'S-1-5-80-(?:[0-9]+-){4}[0-9]+')
    $pgServiceSidType = & (Join-Path $env:windir 'System32\sc.exe') qsidtype 'MDGsmPostgreSQL18' 2>&1
    if (-not $pgServiceSidMatch.Success -or $LASTEXITCODE -ne 0 -or -not (($pgServiceSidType -join ' ') -match '(?i)UNRESTRICTED')) {
        throw 'PostgreSQL service must have its dedicated unrestricted service SID enabled.'
    }
    $statePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
    $adminSecretPath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-admin.dpapi'
    $connectionFile = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
    $migrationCredentialFile = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Migration\migration-login.dpapi'
    foreach ($required in @($psql, $statePath, $adminSecretPath, $connectionFile, $migrationCredentialFile, $o46DbaTool)) {
        if (-not (Test-Path -LiteralPath $required -PathType Leaf)) {
            throw "A required central database provisioning file is missing after '$Phase'."
        }
    }

    $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    if ($state.Status -ne 'ready' -or $state.PostgreSqlMajor -ne 18 -or
        [string]$state.PostgreSqlFullVersion -ne '18.7' -or
        [string]$state.ServiceStartName -ne 'NT AUTHORITY\LocalService' -or
        $state.DatabaseName -ne 'mdgsm' -or $state.RuntimeLogin -ne 'mdgsm_api_runtime' -or
        [string]::IsNullOrWhiteSpace([string]$state.PostgreSqlSystemIdentifier) -or
        [string]$state.PostgreSqlSystemIdentifier -notmatch '^\d{10,20}$' -or
        [string]::IsNullOrWhiteSpace([string]$state.InstallationId) -or
        [string]$state.InstallationId -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$' -or
        [int]$state.ApplicationMigrationCount -ne 41 -or
        [int]$state.ApplicationMigrationMaxVersion -ne 51 -or
        [string]::IsNullOrWhiteSpace([string]$state.ApplicationMigrationsVerifiedAtUtc)) {
        throw "The central PostgreSQL state does not record the approved ready identity, immutable cluster ID and UUIDv7 InstallationId after '$Phase'."
    }
    if ($null -eq $script:initialInstallationId) {
        $script:initialInstallationId = [string]$state.InstallationId
    }
    elseif ([string]$state.InstallationId -cne [string]$script:initialInstallationId) {
        throw "The stable InstallationId changed during '$Phase'; Repair/reinstall must preserve it."
    }
    # Hash the protected connection blob itself; never hash the uninitialized local variable.
    $connectionHash = (Get-FileHash -LiteralPath $connectionFile -Algorithm SHA256).Hash
    if ($null -eq $script:initialRuntimeConnectionHash) {
        $script:initialRuntimeConnectionHash = $connectionHash
    } elseif ($connectionHash -ne $script:initialRuntimeConnectionHash) {
        throw "The protected API database credential changed during '$Phase'; Repair/Reinstall must preserve it."
    }
    $migrationCredentialPath = $migrationCredentialFile
    if (-not (Test-Path -LiteralPath $migrationCredentialPath -PathType Leaf)) {
        throw "The protected migration LOGIN credential is missing after '$Phase'."
    }
    $migrationCredentialHash = (Get-FileHash -LiteralPath $migrationCredentialPath -Algorithm SHA256).Hash
    if ($null -eq $script:initialMigrationCredentialHash) {
        $script:initialMigrationCredentialHash = $migrationCredentialHash
    } elseif ($migrationCredentialHash -ne $script:initialMigrationCredentialHash) {
        throw "The protected migration LOGIN credential changed during '$Phase'; Repair/Reinstall must preserve it."
    }

    $adminBundle = (Unprotect-TestSecret $adminSecretPath) | ConvertFrom-Json
    $connectionString = Unprotect-TestSecret $connectionFile
    $migrationPassword = Unprotect-TestSecret $migrationCredentialFile
    if ($migrationPassword -notmatch '^[A-Za-z0-9_-]{40,80}$') { throw 'The protected Setup migration credential is malformed.' }
    $migrationCredentialHash = (Get-FileHash -LiteralPath $migrationCredentialFile -Algorithm SHA256).Hash
    if ($null -eq $script:initialMigrationCredentialHash) {
        $script:initialMigrationCredentialHash = $migrationCredentialHash
    } elseif ($migrationCredentialHash -ne $script:initialMigrationCredentialHash) {
        throw 'The protected migration LOGIN credential changed during Repair/reinstall.'
    }
    $pattern = '^Host=127\.0\.0\.1;Port=(\d{4,5});Database=mdgsm;Username=mdgsm_api_runtime;Password=([A-Za-z0-9_-]{40,80});Timeout=15;Command Timeout=30;Pooling=true$'
    if ($connectionString -notmatch $pattern -or [int]$Matches[1] -ne [int]$state.Port) {
        throw "The protected API connection secret does not match the expected local product identity after '$Phase'."
    }
    $runtimePassword = $Matches[2]
    $adminPassword = [string]$adminBundle.SuperuserPassword
    if ([string]::IsNullOrWhiteSpace($adminPassword)) { throw 'The protected PostgreSQL maintenance credential is invalid.' }

    $oldPassword = $env:PGPASSWORD
    try {
        $env:PGPASSWORD = $adminPassword
        $listen = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c 'SHOW listen_addresses;'
        if ($LASTEXITCODE -ne 0 -or "$listen".Trim() -ne '127.0.0.1') {
            throw 'PostgreSQL is not restricted to IPv4 loopback.'
        }
        $actualDataDirectory = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c 'SHOW data_directory;'
        if ($LASTEXITCODE -ne 0 -or [System.IO.Path]::GetFullPath(([string]$actualDataDirectory).Trim().Replace('/', '\')).TrimEnd('\') -ne [System.IO.Path]::GetFullPath((Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18\data')).TrimEnd('\')) {
            throw 'PostgreSQL is not using the exact product-owned data directory.'
        }
        $actualSystemIdentifier = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c 'SELECT system_identifier::text FROM pg_control_system();'
        if ($LASTEXITCODE -ne 0 -or "$actualSystemIdentifier".Trim() -cne [string]$state.PostgreSqlSystemIdentifier) {
            throw 'The live PostgreSQL system identifier does not match the immutable installer state marker.'
        }
        $role = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c "SELECT (rolcanlogin AND NOT rolsuper AND NOT rolcreatedb AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls AND rolinherit)::text FROM pg_roles WHERE rolname='mdgsm_api_runtime';"
        if ($LASTEXITCODE -ne 0 -or "$role".Trim() -ne 'true') {
            throw 'The API LOGIN does not have the required least-privilege role attributes.'
        }
        $membershipState = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c "SELECT CASE WHEN count(*)=1 AND count(*) FILTER (WHERE p.rolname='mdgsm_runtime' AND m.inherit_option AND NOT m.set_option AND NOT m.admin_option)=1 THEN 'base-only' WHEN count(*)=2 AND count(*) FILTER (WHERE p.rolname='mdgsm_runtime' AND m.inherit_option AND NOT m.set_option AND NOT m.admin_option)=1 AND count(*) FILTER (WHERE p.rolname='mdgsm_bootstrap_executor' AND NOT m.inherit_option AND m.set_option AND NOT m.admin_option)=1 THEN 'base-plus-o46' ELSE 'invalid' END FROM pg_catalog.pg_auth_members m JOIN pg_catalog.pg_roles p ON p.oid=m.roleid JOIN pg_catalog.pg_roles u ON u.oid=m.member WHERE u.rolname='mdgsm_api_runtime';"
        if ($LASTEXITCODE -ne 0 -or "$membershipState".Trim() -notin @('base-only','base-plus-o46')) {
            throw 'The API LOGIN role-membership graph must be either the base runtime edge only or the exact additional O-46 SET-only edge.'
        }
        $o46ExecutorExists = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c "SELECT EXISTS(SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')::text;"
        $o46FunctionOwnerExists = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c "SELECT EXISTS(SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner')::text;"
        $o46SchemaExists = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT EXISTS(SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap')::text;"
        if ($LASTEXITCODE -ne 0) { throw 'The O-46 read-only identity preflight query failed.' }
        $o46PresentCount = 0
        foreach ($o46PresenceValue in @([string]$o46ExecutorExists, [string]$o46FunctionOwnerExists, [string]$o46SchemaExists)) {
            if ($o46PresenceValue.Trim() -eq 'true') { $o46PresentCount++ }
        }
        if (($o46PresentCount -eq 0 -and $membershipState.Trim() -ne 'base-only') -or
            ($o46PresentCount -eq 3 -and $membershipState.Trim() -ne 'base-plus-o46') -or
            ($o46PresentCount -notin @(0,3))) {
            throw 'O-46 role/schema/membership state is partial or inconsistent; installer verification fails closed.'
        }
        $runtimeGroupMembershipCount = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c "SELECT count(*)::text FROM pg_auth_members m JOIN pg_roles u ON u.oid=m.member WHERE u.rolname='mdgsm_runtime';"
        if ($LASTEXITCODE -ne 0 -or "$runtimeGroupMembershipCount".Trim() -ne '0') {
            throw 'The mdgsm_runtime group role has unexpected parent-role memberships.'
        }
        $apiLoginInboundMembershipCount = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c "SELECT count(*)::text FROM pg_auth_members m JOIN pg_roles granted ON granted.oid=m.roleid WHERE granted.rolname='mdgsm_api_runtime';"
        if ($LASTEXITCODE -ne 0 -or "$apiLoginInboundMembershipCount".Trim() -ne '0') {
            throw 'Another PostgreSQL role has been granted mdgsm_api_runtime.'
        }
        $runtimeGroupUnexpectedMemberCount = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c "SELECT count(*)::text FROM pg_auth_members m JOIN pg_roles granted ON granted.oid=m.roleid JOIN pg_roles member ON member.oid=m.member WHERE granted.rolname='mdgsm_runtime' AND member.rolname <> 'mdgsm_api_runtime';"
        if ($LASTEXITCODE -ne 0 -or "$runtimeGroupUnexpectedMemberCount".Trim() -ne '0') {
            throw 'The mdgsm_runtime role has members other than mdgsm_api_runtime.'
        }
        $migrationHistory = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;"
        if ($LASTEXITCODE -ne 0 -or "$migrationHistory".Trim() -ne '41|51') {
            throw 'The installer did not apply all registered migrations through 0051.'
        }

        $coaStatusMatrix = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT count(*)::text || '|' || count(*) FILTER (WHERE account_status='INACTIVE')::text || '|' || count(*) FILTER (WHERE account_status='DRAFT')::text || '|' || count(*) FILTER (WHERE account_status='UNRESOLVED')::text || '|' || count(*) FILTER (WHERE account_status='ACTIVE')::text || '|' || count(*) FILTER (WHERE account_status='BLOCKED')::text || '|' || count(*) FILTER (WHERE account_status='RETIRED')::text || '|' || count(*) FILTER (WHERE posting_eligibility='BLOCKED' AND postable IS NOT TRUE AND direct_posting_allowed IS NOT TRUE)::text FROM accounting.coa_current_account_definitions;"
        if ($LASTEXITCODE -ne 0 -or "$coaStatusMatrix".Trim() -ne '81|0|0|0|81|0|0|81') {
            throw 'The installer must persist all 81 COA lifecycle statuses as ACTIVE while keeping every Posting state blocked.'
        }

        $schemaOwnerCount = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT count(*)::text FROM pg_catalog.pg_namespace n WHERE n.nspname IN ('identity','organization','accounting') AND pg_catalog.pg_get_userbyid(n.nspowner)='mdgsm_schema_owner';"
        if ($LASTEXITCODE -ne 0 -or "$schemaOwnerCount".Trim() -ne '3') { throw 'IdentityAccess, Organization and Accounting schemas are not owned by mdgsm_schema_owner.' }
        $migrationObjects = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT (to_regclass('organization.audit_outbox_events') IS NOT NULL AND to_regclass('organization.audit_outbox_delivery') IS NOT NULL AND to_regclass('accounting.initial_fiscal_period_receipts') IS NOT NULL AND to_regclass('identity.product_owner_bindings') IS NOT NULL)::text;"
        if ($LASTEXITCODE -ne 0 -or "$migrationObjects".Trim() -ne 'true') {
            throw 'The installed database is missing Organization Outbox, Accounting receipt or IdentityAccess owner-binding schema.'
        }
        $runtimeApplicationGrants = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT (has_schema_privilege('mdgsm_runtime','organization','USAGE') AND NOT has_schema_privilege('mdgsm_runtime','organization','CREATE') AND has_table_privilege('mdgsm_runtime','organization.audit_outbox_events','SELECT') AND has_table_privilege('mdgsm_runtime','organization.audit_outbox_events','INSERT') AND NOT has_table_privilege('mdgsm_runtime','organization.audit_outbox_events','UPDATE') AND has_schema_privilege('mdgsm_runtime','accounting','USAGE') AND NOT has_schema_privilege('mdgsm_runtime','accounting','CREATE') AND has_schema_privilege('mdgsm_runtime','identity','USAGE') AND NOT has_schema_privilege('mdgsm_runtime','identity','CREATE') AND NOT has_database_privilege('mdgsm_runtime','mdgsm','CREATE') AND has_table_privilege('mdgsm_runtime','accounting.fiscal_periods','INSERT') AND NOT has_table_privilege('mdgsm_runtime','accounting.fiscal_periods','UPDATE') AND has_table_privilege('mdgsm_runtime','identity.accounts','SELECT') AND NOT has_table_privilege('mdgsm_runtime','identity.accounts','INSERT'))::text;"
        if ($LASTEXITCODE -ne 0 -or "$runtimeApplicationGrants".Trim() -ne 'true') {
            throw 'Least-privilege IdentityAccess/Organization/Accounting Runtime ACL verification failed.'
        }
        $env:PGPASSWORD = $migrationPassword
        $migrationIdentity = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U migration_runner -d mdgsm -t -A -c "SELECT session_user || '|' || current_user || '|' || current_database() || '|' || (current_setting('server_version_num')::integer / 10000)::text;"
        if ($LASTEXITCODE -ne 0 -or (@($migrationIdentity) -join '').Trim() -ne 'migration_runner|migration_runner|mdgsm|18') {
            throw 'The protected migration LOGIN failed its live PostgreSQL identity proof.'
        }

        $env:PGPASSWORD = $runtimePassword
        # inet_server_addr() is inet and its text form can include a /32 mask.
        # host() returns only the address, matching the API readiness query.
        $identity = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U mdgsm_api_runtime -d mdgsm -t -A -c "SELECT session_user || '|' || current_user || '|' || current_database() || '|' || (current_setting('server_version_num')::integer / 10000)::text || '|' || host(inet_server_addr());"
        $identityExitCode = $LASTEXITCODE
        $identityText = (@($identity) -join '').Trim()
        $expectedIdentity = 'mdgsm_api_runtime|mdgsm_api_runtime|mdgsm|18|127.0.0.1'
        if ($identityExitCode -ne 0 -or $identityText -ne $expectedIdentity) {
            $observedIdentity = if ([string]::IsNullOrWhiteSpace($identityText)) { '(empty)' } else { $identityText }
            throw "The API PostgreSQL LOGIN failed the exact identity, version and loopback proof. ExitCode=$identityExitCode; observed='$observedIdentity'."
        }
    }
    finally {
        if ($null -eq $oldPassword) { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue }
        else { $env:PGPASSWORD = $oldPassword }
        $runtimePassword = $null
        $migrationPassword = $null
        $adminPassword = $null
        $connectionString = $null
        $adminBundle = $null
    }

    $migrationSecretAcl = Get-Acl -LiteralPath $migrationCredentialFile
    $expectedMigrationSids = @([string]$state.ProvisioningAdminSid, 'S-1-5-18')
    $seenMigrationSids = @{}
    if (-not $migrationSecretAcl.AreAccessRulesProtected -or @($migrationSecretAcl.Access).Count -ne 2) {
        throw 'The migration DPAPI credential ACL must be protected and contain exactly two explicit principals.'
    }
    foreach ($rule in $migrationSecretAcl.Access) {
        $sid = $rule.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value
        if ($sid -notin $expectedMigrationSids -or
            $rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow -or
            $rule.IsInherited -or
            [int]$rule.FileSystemRights -ne [int][System.Security.AccessControl.FileSystemRights]::FullControl) {
            throw 'The migration DPAPI credential ACL contains an unexpected principal or right.'
        }
        $seenMigrationSids[$sid] = $true
    }
    if (-not $seenMigrationSids.ContainsKey([string]$state.ProvisioningAdminSid) -or
        -not $seenMigrationSids.ContainsKey('S-1-5-18')) {
        throw 'The migration DPAPI credential ACL must be restricted to the original Setup administrator and SYSTEM.'
    }
    $secretAcl = Get-Acl -LiteralPath $connectionFile
    $identities = @($secretAcl.Access | ForEach-Object { $_.IdentityReference.Value })
    if (-not ($identities -contains 'NT SERVICE\MDGsmApi') -or
        ($identities -match 'BUILTIN\\Users|Everyone|Authenticated Users').Count -gt 0) {
        throw 'The protected API connection file ACL does not restrict access to the exact service SID.'
    }

    $collectorPath = Join-Path $installDirectory 'Export-MDGsmCentralPostgreSqlReadOnlyAttestation.ps1'
    if (-not (Test-Path -LiteralPath $collectorPath -PathType Leaf)) {
        throw 'The API-login read-only PostgreSQL catalog attestation tool was not included in the central installer.'
    }
    $attestationDirectory = Join-Path $env:ProgramData 'MD-Gsm\Attestations'
    $attestationPath = Join-Path $attestationDirectory ('ci-readonly-' + $Phase + '-' + [Guid]::NewGuid().ToString('N') + '.json')
    try {
        $collectorOutput = & $powerShell51 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $collectorPath -OutputPath $attestationPath 2>&1
        $collectorExitCode = $LASTEXITCODE
        if ($collectorExitCode -ne 0 -or -not (Test-Path -LiteralPath $attestationPath -PathType Leaf)) {
            throw ('The API-login read-only catalog attestation failed (exit ' + $collectorExitCode + '). ' + (@($collectorOutput) -join ' '))
        }
        $attestation = Get-Content -LiteralPath $attestationPath -Raw | ConvertFrom-Json
        if ($attestation.evidenceScope -ne 'HOST_LOCAL_INSTALLATION_READ_ONLY_ATTESTATION' -or
            $attestation.database.evidenceScope -ne 'API_LOGIN_READ_ONLY_CATALOG' -or
            $attestation.database.transactionReadOnly -ne 'on' -or
            $attestation.database.identity.session_user -ne 'mdgsm_api_runtime' -or
            $attestation.database.identity.current_user -ne 'mdgsm_api_runtime' -or
            $attestation.database.identity.database -ne 'mdgsm' -or
            ([int]$attestation.database.identity.server_version_num -lt 180000 -or [int]$attestation.database.identity.server_version_num -ge 190000) -or
            $attestation.database.identity.server_address -ne '127.0.0.1' -or
            [int]$attestation.database.identity.server_port -ne [int]$state.Port) {
            throw 'The read-only attestation did not capture the exact approved API LOGIN identity and transaction-read-only state.'
        }
        if ([string]$attestation.installerState.postgreSqlSystemIdentifier -cne [string]$state.PostgreSqlSystemIdentifier -or
            [string]$attestation.onDiskClusterIdentity.systemIdentifier -cne [string]$state.PostgreSqlSystemIdentifier -or
            [string]$attestation.onDiskClusterIdentity.method -cne 'pg_controldata' -or
            [string]$attestation.onDiskClusterIdentity.dataDirectory -cne (Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18\data')) {
            throw 'The read-only attestation does not independently verify the immutable on-disk PostgreSQL cluster identity.'
        }
        $o46Capabilities = $attestation.database.effective_bootstrap_capabilities
        if ([string]$o46Capabilities.o46_authorization_state -notin @('UNINITIALIZED','PROVISIONED_NO_ROUTINES','ROUTINES_PRESENT')) {
            throw 'The read-only attestation reports O-46 authorization drift or an invalid partial state.'
        }
        if ([string]$o46Capabilities.o46_authorization_state -eq 'UNINITIALIZED' -and
            ($membershipState.Trim() -ne 'base-only' -or
             [bool]$o46Capabilities.executor_role_exists -or
             [bool]$o46Capabilities.function_owner_role_exists -or
             [bool]$o46Capabilities.identity_bootstrap_schema_exists)) {
            throw 'An uninitialized O-46 state must not contain O-46 roles, schema, or API role edge.'
        }
        if ([string]$o46Capabilities.o46_authorization_state -in @('PROVISIONED_NO_ROUTINES','ROUTINES_PRESENT') -and
            ($membershipState.Trim() -ne 'base-plus-o46' -or
             -not [bool]$o46Capabilities.executor_role_attributes_exact -or
             -not [bool]$o46Capabilities.function_owner_role_attributes_exact -or
             -not [bool]$o46Capabilities.api_runtime_role_attributes_exact -or
             -not [bool]$o46Capabilities.runtime_group_role_attributes_exact -or
             -not [bool]$o46Capabilities.api_runtime_base_membership_exact -or
             -not [bool]$o46Capabilities.api_executor_membership_exact -or
             -not [bool]$o46Capabilities.api_executor_set_capability -or
             [bool]$o46Capabilities.api_executor_inherited_usage -or
             -not [bool]$o46Capabilities.schema_owner_is_function_owner -or
             -not [bool]$o46Capabilities.executor_schema_usage -or
             [bool]$o46Capabilities.executor_schema_create -or
             [bool]$o46Capabilities.runtime_schema_usage -or
             [bool]$o46Capabilities.migration_runner_schema_usage -or
             -not [bool]$o46Capabilities.schema_acl_exact -or
             -not [bool]$o46Capabilities.executor_has_no_direct_relation_privileges -or
             -not [bool]$o46Capabilities.executor_has_no_sequence_privileges -or
             -not [bool]$o46Capabilities.function_owner_default_acl_clean -or
             -not [bool]$o46Capabilities.o46_membership_graph_exact)) {
            throw 'The read-only O-46 catalog evidence does not satisfy the exact v0.6 role, membership, schema and executor capability boundary.'
        }
        if ([string]$o46Capabilities.o46_authorization_state -eq 'ROUTINES_PRESENT' -and
            -not [bool]$o46Capabilities.routine_set_contract_exact) {
            throw 'The O-46 routine set is present but its function-owner/SECURITY DEFINER/EXECUTE contract is invalid.'
        }
        if ([string]$o46Capabilities.o46_authorization_state -eq 'PROVISIONED_NO_ROUTINES' -and
            ([bool]$o46Capabilities.issue_routine_exists -or [bool]$o46Capabilities.claim_routine_exists)) {
            throw 'The provisioned-no-routines state unexpectedly contains one of the O-46 routines.'
        }
        $postgresDataRootAcl = $attestation.postgresqlDataRootAcl
        $expectedPgCtlPath = [System.IO.Path]::GetFullPath((Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18\bin\pg_ctl.exe'))
        $expectedPgDataDirectory = [System.IO.Path]::GetFullPath((Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18\data'))
        if ($attestation.postgresqlService.state -ne 'Running' -or
            -not [string]::Equals(([string]$attestation.postgresqlService.startName).Trim(), 'NT AUTHORITY\LocalService', [StringComparison]::OrdinalIgnoreCase) -or
            [string]$attestation.postgresqlService.serviceSid -ne [string]$postgresDataRootAcl.serviceAccountSid -or
            [string]$attestation.postgresqlService.serviceSidType -notmatch '(?i)UNRESTRICTED' -or
            [string]$attestation.postgresqlService.serviceBinaryPath -notmatch [regex]::Escape($expectedPgCtlPath) -or
            [string]$attestation.postgresqlService.serviceBinaryPath -notmatch [regex]::Escape($expectedPgDataDirectory)) {
            throw 'The read-only attestation did not prove the live PostgreSQL LocalService identity, dedicated SID, binary and data-directory binding.'
        }

        if ([string]$attestation.protectedConnectionFileOwnerSid -cne [string]$state.ProvisioningAdminSid) {
            throw 'The read-only attestation does not match the original provisioning administrator that owns the protected API credential file.'
        }

        $connectionFileAces = @($attestation.protectedConnectionFileAcl)
        $connectionServiceSid = [string]$attestation.windowsService.serviceSid
        $connectionServiceAces = @($connectionFileAces | Where-Object { [string]$_.sid -eq $connectionServiceSid })
        $connectionSystemAces = @($connectionFileAces | Where-Object { [string]$_.sid -eq 'S-1-5-18' })
        $connectionInstallerAces = @($connectionFileAces | Where-Object { [string]$_.sid -eq [string]$state.ProvisioningAdminSid })
        $expectedConnectionReadMask = [int][System.Security.AccessControl.FileSystemRights]::Read -bor
            [int][System.Security.AccessControl.FileSystemRights]::Synchronize
        $expectedConnectionFullControlMask = [int][System.Security.AccessControl.FileSystemRights]::FullControl
        if ($connectionFileAces.Count -ne 3 -or
            $connectionServiceAces.Count -ne 1 -or $connectionSystemAces.Count -ne 1 -or $connectionInstallerAces.Count -ne 1 -or
            [string]$connectionServiceAces[0].rights -ne 'Read' -or
            [int]$connectionServiceAces[0].rightsMask -ne $expectedConnectionReadMask -or
            [string]$connectionSystemAces[0].rights -ne 'FullControl' -or
            [int]$connectionSystemAces[0].rightsMask -ne $expectedConnectionFullControlMask -or
            [string]$connectionInstallerAces[0].rights -ne 'FullControl' -or
            [int]$connectionInstallerAces[0].rightsMask -ne $expectedConnectionFullControlMask -or
            @($connectionFileAces | Where-Object { [bool]$_.inherited }).Count -ne 0) {
            throw 'The protected API connection file ACL must be exactly three explicit entries: service Read, SYSTEM and original installer FullControl.'
        }

        $privacyHmacKeyPath = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api') 'identityaccess-privacy-hmac.dpapi'
        $privacyHmacKeyAces = @($attestation.identityAccessPrivacyHmacKeyFileAcl)
        $privacyHmacKeyServiceAces = @($privacyHmacKeyAces | Where-Object { [string]$_.sid -eq $connectionServiceSid })
        $privacyHmacKeySystemAces = @($privacyHmacKeyAces | Where-Object { [string]$_.sid -eq 'S-1-5-18' })
        $privacyHmacKeyInstallerAces = @($privacyHmacKeyAces | Where-Object { [string]$_.sid -eq [string]$state.ProvisioningAdminSid })
        if (-not (Test-Path -LiteralPath $privacyHmacKeyPath -PathType Leaf) -or
            [string]$attestation.identityAccessPrivacyHmacKeyStatus -cne 'VALID_256_BIT' -or
            [string]$attestation.identityAccessPrivacyHmacKeyOwnerSid -cne [string]$state.ProvisioningAdminSid -or
            $privacyHmacKeyAces.Count -ne 3 -or
            $privacyHmacKeyServiceAces.Count -ne 1 -or $privacyHmacKeySystemAces.Count -ne 1 -or $privacyHmacKeyInstallerAces.Count -ne 1 -or
            [string]$privacyHmacKeyServiceAces[0].rights -ne 'Read' -or
            [int]$privacyHmacKeyServiceAces[0].rightsMask -ne $expectedConnectionReadMask -or
            [string]$privacyHmacKeySystemAces[0].rights -ne 'FullControl' -or
            [int]$privacyHmacKeySystemAces[0].rightsMask -ne $expectedConnectionFullControlMask -or
            [string]$privacyHmacKeyInstallerAces[0].rights -ne 'FullControl' -or
            [int]$privacyHmacKeyInstallerAces[0].rightsMask -ne $expectedConnectionFullControlMask -or
            @($privacyHmacKeyAces | Where-Object { [bool]$_.inherited }).Count -ne 0) {
            throw 'The protected IdentityAccess privacy HMAC key must be a validated 256-bit DPAPI secret with the exact service Read / SYSTEM and original installer FullControl ACL.'
        }

        $dataRootAces = @($postgresDataRootAcl.accessControlEntries)
        $installerAces = @($dataRootAces | Where-Object { [string]$_.sid -eq [string]$state.ProvisioningAdminSid })
        $systemAces = @($dataRootAces | Where-Object { [string]$_.sid -eq 'S-1-5-18' })
        $serviceAces = @($dataRootAces | Where-Object { [string]$_.sid -eq [string]$postgresDataRootAcl.serviceAccountSid })
        $expectedServiceRightsMask = [int][System.Security.AccessControl.FileSystemRights]::Modify -bor
            [int][System.Security.AccessControl.FileSystemRights]::Synchronize
        if ([string]$postgresDataRootAcl.path -cne (Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18') -or
            [string]$postgresDataRootAcl.ownerSid -cne [string]$state.ProvisioningAdminSid -or
            [bool]$postgresDataRootAcl.serviceAccountIsLocalAdministrator -or
            $dataRootAces.Count -ne 3 -or
            $installerAces.Count -ne 1 -or $systemAces.Count -ne 1 -or $serviceAces.Count -ne 1 -or
            [string]$installerAces[0].rights -ne 'FullControl' -or
            [string]$systemAces[0].rights -ne 'FullControl' -or
            [string]$serviceAces[0].rights -ne 'Modify' -or
            [int]$serviceAces[0].rightsMask -ne $expectedServiceRightsMask -or
            @($dataRootAces | Where-Object { [bool]$_.inherited }).Count -ne 0) {
            throw 'The read-only attestation did not prove the exact PostgreSQL data-root owner and three-entry protected ACL.'
        }

        $dataDirectoryAcl = $attestation.postgresqlDataDirectoryAcl
        $dataDirectoryAces = @($dataDirectoryAcl.accessControlEntries)
        $dataDirectoryInstallerAces = @($dataDirectoryAces | Where-Object { [string]$_.sid -eq [string]$state.ProvisioningAdminSid })
        $dataDirectorySystemAces = @($dataDirectoryAces | Where-Object { [string]$_.sid -eq 'S-1-5-18' })
        $dataDirectoryServiceAces = @($dataDirectoryAces | Where-Object { [string]$_.sid -eq [string]$postgresDataRootAcl.serviceAccountSid })
        if ([string]$dataDirectoryAcl.path -cne (Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18\data') -or
            [string]$dataDirectoryAcl.ownerSid -cne [string]$state.ProvisioningAdminSid -or
            $dataDirectoryAces.Count -ne 3 -or
            $dataDirectoryInstallerAces.Count -ne 1 -or $dataDirectorySystemAces.Count -ne 1 -or $dataDirectoryServiceAces.Count -ne 1 -or
            [string]$dataDirectoryInstallerAces[0].rights -ne 'FullControl' -or
            [string]$dataDirectorySystemAces[0].rights -ne 'FullControl' -or
            [string]$dataDirectoryServiceAces[0].rights -ne 'Modify' -or
            [int]$dataDirectoryServiceAces[0].rightsMask -ne $expectedServiceRightsMask -or
            @($dataDirectoryAces | Where-Object { [bool]$_.inherited }).Count -ne 0) {
            throw 'The PostgreSQL cluster data-directory DACL must match the exact installer/SYSTEM/service SID permission contract.'
        }

        $attestationText = Get-Content -LiteralPath $attestationPath -Raw
        if ($attestationText -match '(?i)Password=|PGPASSWORD=|cluster-admin\.dpapi|database-connection\.dpapi') {
            throw 'The read-only attestation unexpectedly contains credential or secret-file material.'
        }
        Write-Host 'PASS: API LOGIN read-only catalog attestation verified session_user/current_user, PostgreSQL version/database, schema/relation/function ACL inventory and transaction_read_only=on.'
    }
    finally {
        if (Test-Path -LiteralPath $attestationPath) {
            Remove-Item -LiteralPath $attestationPath -Force -ErrorAction SilentlyContinue
        }
    }

    $apiSettings = Get-Content -LiteralPath (Join-Path $installDirectory 'Api\appsettings.Production.json') -Raw
    if ($apiSettings -match 'Password=|mdgsm_api_runtime.{0,30}Password') {
        throw 'The API checked-in production configuration contains a database credential.'
    }
    $migrationProvisioningProof = Join-Path $PSScriptRoot 'Test-MDGsmApplicationMigrationProvisioning.ps1'
    if (-not (Test-Path -LiteralPath $migrationProvisioningProof -PathType Leaf)) {
        throw 'The Windows real-migration provisioning proof script is missing.'
    }
    & $migrationProvisioningProof -Phase $Phase
    Write-Host ("PASS: PostgreSQL 18.7 identity, application migrations, migration_runner → mdgsm_schema_owner, API LOGIN/membership, protected secret preservation, read-only catalog export and exact service/DACL checks verified after '$Phase'.")
}

function Unprotect-TestSecret([string] $Path) {
    $cipher = [System.IO.File]::ReadAllBytes($Path)
    $plain = $null
    try {
        $plain = [System.Security.Cryptography.ProtectedData]::Unprotect(
            $cipher, $null, [System.Security.Cryptography.DataProtectionScope]::LocalMachine)
        return [System.Text.Encoding]::UTF8.GetString($plain)
    }
    finally {
        [System.Array]::Clear($cipher, 0, $cipher.Length)
        if ($null -ne $plain) { [System.Array]::Clear($plain, 0, $plain.Length) }
    }
}

function Invoke-SystemUninstaller([string] $Phase) {
    if (-not (Test-Path -LiteralPath $uninstaller -PathType Leaf)) {
        throw "Inno Setup uninstaller was not found during phase '$Phase'."
    }
    $process = Start-Process -FilePath $uninstaller -ArgumentList '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' -Wait -PassThru
    if ($null -eq $process -or $process.ExitCode -ne 0) {
        $code = if ($null -eq $process) { 'no-process-result' } else { [string]$process.ExitCode }
        throw "Uninstaller phase '$Phase' failed with exit code $code."
    }

    $deadline = (Get-Date).AddSeconds(30)
    do {
        Start-Sleep -Milliseconds 500
        $service = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
    } while ($null -ne $service -and (Get-Date) -lt $deadline)
    if ($null -ne $service) { throw "Windows service registration remains after uninstall phase '$Phase'." }
    if (Test-Path -LiteralPath $installDirectory) { throw "Program Files directory remains after uninstall phase '$Phase'." }
    Write-Host ("PASS: service and Program Files removed during phase '" + $Phase + "'.")
}

function Invoke-ExpectedImporterFailure([string] $ImporterPath, [string] $BundlePath, [string] $InstallDirectory, [string] $Label) {
    $null = & $powerShell51 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $ImporterPath -ConnectionFile $BundlePath -InstallDirectory $InstallDirectory 2>&1
    $exitCode = $LASTEXITCODE
    if ($exitCode -eq 0) {
        throw "The client trust importer accepted a negative certificate case: $Label."
    }
    Write-Host ("PASS: client trust importer rejected " + $Label + ".")
}

function Assert-DefaultTlsRejected([string] $Uri, [string] $Label) {
    $client = [System.Net.Http.HttpClient]::new()
    $client.Timeout = [TimeSpan]::FromSeconds(6)
    $response = $null
    $failure = $null
    try {
        $response = $client.GetAsync($Uri).GetAwaiter().GetResult()
    } catch {
        $failure = $_.Exception
    } finally {
        if ($null -ne $response) { $response.Dispose() }
        $client.Dispose()
    }

    if ($null -eq $failure) {
        throw "The platform TLS client accepted $Label; certificate validation may have been bypassed."
    }
    Write-Host ("PASS: platform TLS validation rejected " + $Label + ".")
}

function Assert-ApiTlsLoaderFailsClosed([string] $Thumbprint, [string] $ExpectedText, [string] $Label) {
    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $originalConfig = [System.IO.File]::ReadAllText($networkConfigPath, [System.Text.Encoding]::UTF8)
    $log = Join-Path $env:TEMP ('MD-Gsm-TlsLoader-' + [Guid]::NewGuid().ToString('N') + '.log')
    $temporaryConfig = $networkConfigPath + '.test-tmp'
    $process = $null
    try {
        $config = $originalConfig | ConvertFrom-Json
        $config.Network.CertificateThumbprint = $Thumbprint
        [System.IO.File]::WriteAllText($temporaryConfig, ($config | ConvertTo-Json -Depth 8), [System.Text.UTF8Encoding]::new($false))
        Move-Item -LiteralPath $temporaryConfig -Destination $networkConfigPath -Force

        $apiExe = Join-Path $env:ProgramFiles 'MD-Gsm\Api\MDGsm.Api.exe'
        $process = Start-Process -FilePath $apiExe -PassThru -RedirectStandardOutput $log -RedirectStandardError ($log + '.err')
        # A cold Windows runner can take longer than the old 12-second bound to
        # initialize the certificate provider. A timeout is inconclusive; it is
        # not evidence that the API accepted the invalid certificate.
        $startupTimeoutMilliseconds = 45000
        if (-not $process.WaitForExit($startupTimeoutMilliseconds)) {
            $processId = $process.Id
            Stop-Process -Id $processId -Force -ErrorAction SilentlyContinue
            $null = $process.WaitForExit(5000)

            $timeoutOutput = ''
            if (Test-Path -LiteralPath $log) { $timeoutOutput += Get-Content -LiteralPath $log -Raw }
            if (Test-Path -LiteralPath ($log + '.err')) { $timeoutOutput += Get-Content -LiteralPath ($log + '.err') -Raw }
            if ($timeoutOutput.Length -gt 4096) {
                $timeoutOutput = $timeoutOutput.Substring($timeoutOutput.Length - 4096)
            }
            throw ("API TLS rejection probe timed out after 45 seconds for " + $Label +
                "; fail-closed startup was not confirmed. ProcessId=" + $processId +
                "; output=" + $timeoutOutput)
        }

        $combinedOutput = ''
        if (Test-Path -LiteralPath $log) { $combinedOutput += Get-Content -LiteralPath $log -Raw }
        if (Test-Path -LiteralPath ($log + '.err')) { $combinedOutput += Get-Content -LiteralPath ($log + '.err') -Raw }
        if ($process.ExitCode -eq 0 -or $combinedOutput -notlike ('*' + $ExpectedText + '*')) {
            throw ("API TLS certificate loader did not fail closed for " + $Label + ". ExitCode=" + $process.ExitCode + "; output=" + $combinedOutput)
        }
        Write-Host ("PASS: API startup rejected " + $Label + " before opening its HTTPS listener.")
    } finally {
        if ($null -ne $process) {
            try {
                $process.Refresh()
                if (-not $process.HasExited) {
                    Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
                    $null = $process.WaitForExit(5000)
                }
            } catch {
                # The child may have exited between Refresh() and HasExited.
            }
            $process.Dispose()
        }
        if (Test-Path -LiteralPath $temporaryConfig) { Remove-Item -LiteralPath $temporaryConfig -Force -ErrorAction SilentlyContinue }
        [System.IO.File]::WriteAllText($networkConfigPath, $originalConfig, [System.Text.UTF8Encoding]::new($false))
        Remove-Item -LiteralPath $log -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath ($log + '.err') -Force -ErrorAction SilentlyContinue
    }
}

function Invoke-TlsNegativeProbes([string] $RootThumbprint) {
    $rootCertificate = Get-Item -LiteralPath ("Cert:\LocalMachine\My\" + $RootThumbprint) -ErrorAction Stop
    if (-not $rootCertificate.HasPrivateKey) {
        throw 'The server root CA signing key is not available for disposable TLS negative probes.'
    }

    $temporaryMachineThumbprints = [System.Collections.Generic.List[string]]::new()
    $temporaryUserThumbprints = [System.Collections.Generic.List[string]]::new()
    try {
        $wrongNameCertificate = New-SelfSignedCertificate -Type SSLServerAuthentication -Subject 'CN=wrong-host.invalid' -DnsName 'wrong-host.invalid' -Signer $rootCertificate -CertStoreLocation Cert:\LocalMachine\My -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA256 -KeyExportPolicy Exportable -NotAfter (Get-Date).AddDays(30)
        $temporaryMachineThumbprints.Add($wrongNameCertificate.Thumbprint)
        Assert-ApiTlsLoaderFailsClosed $wrongNameCertificate.Thumbprint 'subject alternative name does not match' 'a trusted TLS certificate with the wrong server identity'
        $wrongNameServer = [MDGsmIntegration.TemporaryTlsServer]::new([System.Net.IPAddress]::Loopback, $wrongNameCertificate)
        try {
            Assert-DefaultTlsRejected ('https://127.0.0.1:{0}/health/live' -f $wrongNameServer.Port) 'a trusted certificate with a mismatched host name'
        } finally {
            $wrongNameServer.Dispose()
        }

        $sha1LeafCertificate = New-SelfSignedCertificate -Type SSLServerAuthentication -Subject 'CN=127.0.0.1' -Signer $rootCertificate -CertStoreLocation Cert:\LocalMachine\My -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA1 -KeyExportPolicy Exportable -NotAfter (Get-Date).AddDays(30) -TextExtension @('2.5.29.17={text}IPAddress=127.0.0.1')
        $temporaryMachineThumbprints.Add($sha1LeafCertificate.Thumbprint)
        Assert-ApiTlsLoaderFailsClosed $sha1LeafCertificate.Thumbprint 'signature algorithm is not SHA-256 with RSA' 'a SHA-1-signed TLS server certificate'

        $expiredLeafCertificate = New-SelfSignedCertificate -Type SSLServerAuthentication -Subject 'CN=127.0.0.1' -Signer $rootCertificate -CertStoreLocation Cert:\LocalMachine\My -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 -KeyExportPolicy Exportable -NotBefore (Get-Date).AddDays(-30) -NotAfter (Get-Date).AddDays(-1) -TextExtension @('2.5.29.17={text}IPAddress=127.0.0.1')
        $temporaryMachineThumbprints.Add($expiredLeafCertificate.Thumbprint)
        Assert-ApiTlsLoaderFailsClosed $expiredLeafCertificate.Thumbprint 'configured API TLS certificate is not currently valid' 'an expired machine-store server certificate'
        Assert-ApiTlsLoaderFailsClosed ('0000000000000000000000000000000000000000') 'configured API TLS certificate is missing or ambiguous' 'a missing machine-store certificate thumbprint'
        $expiredServer = [MDGsmIntegration.TemporaryTlsServer]::new([System.Net.IPAddress]::Loopback, $expiredLeafCertificate)
        try {
            Assert-DefaultTlsRejected ('https://127.0.0.1:{0}/health/live' -f $expiredServer.Port) 'an expired TLS server certificate'
        } finally {
            $expiredServer.Dispose()
        }

        $untrustedCertificate = New-SelfSignedCertificate -Type SSLServerAuthentication -Subject 'CN=127.0.0.1' -CertStoreLocation Cert:\CurrentUser\My -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 -KeyExportPolicy Exportable -NotAfter (Get-Date).AddDays(30) -TextExtension @('2.5.29.17={text}IPAddress=127.0.0.1')
        $temporaryUserThumbprints.Add($untrustedCertificate.Thumbprint)
        $untrustedServer = [MDGsmIntegration.TemporaryTlsServer]::new([System.Net.IPAddress]::Loopback, $untrustedCertificate)
        try {
            Assert-DefaultTlsRejected ('https://127.0.0.1:{0}/health/live' -f $untrustedServer.Port) 'a self-signed certificate that is not trusted'
        } finally {
            $untrustedServer.Dispose()
        }

        $probeListener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
        $probeListener.Start()
        $closedPort = ([System.Net.IPEndPoint]$probeListener.LocalEndpoint).Port
        $probeListener.Stop()
        Assert-DefaultTlsRejected ('https://127.0.0.1:{0}/health/live' -f $closedPort) 'a disconnected API endpoint'
    } finally {
        foreach ($thumbprint in $temporaryMachineThumbprints) {
            Remove-Item -LiteralPath ("Cert:\LocalMachine\My\" + $thumbprint) -Force -ErrorAction SilentlyContinue
        }
        foreach ($thumbprint in $temporaryUserThumbprints) {
            Remove-Item -LiteralPath ("Cert:\CurrentUser\My\" + $thumbprint) -Force -ErrorAction SilentlyContinue
        }
    }
}

function Assert-ProductionRequiresHttpsConfiguration {
    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $hiddenConfigPath = $networkConfigPath + '.production-negative-test'
    $apiExe = Join-Path $installDirectory 'Api\MDGsm.Api.exe'
    $stdoutPath = Join-Path $env:TEMP 'MD-Gsm-NoNetworkConfig.stdout.log'
    $stderrPath = Join-Path $env:TEMP 'MD-Gsm-NoNetworkConfig.stderr.log'
    $oldEnvironment = $env:ASPNETCORE_ENVIRONMENT
    $oldDotnetEnvironment = $env:DOTNET_ENVIRONMENT
    $networkEnvironmentNames = @(
        'Network__Mode',
        'Network__BindAddress',
        'Network__Port',
        'Network__ServerName',
        'Network__CertificateThumbprint',
        'Network__RootCaThumbprint',
        'Network__ApiBaseUrl',
        'Network__RemoteAccessEnabled',
        'Network__InterfaceAlias',
        'Network__NetworkCidr',
        'Network__WindowsProfile'
    )
    $oldNetworkEnvironment = @{}
    foreach ($name in $networkEnvironmentNames) {
        $existingValue = Get-Item -Path ('Env:' + $name) -ErrorAction SilentlyContinue
        $oldNetworkEnvironment[$name] = [pscustomobject]@{
            Present = ($null -ne $existingValue)
            Value = if ($null -eq $existingValue) { $null } else { [string]$existingValue.Value }
        }
    }

    $networkTaskNames = @(
        'MD-Gsm Setup Network Reconcile',
        'MD-Gsm API TLS Certificate Renewal'
    )
    $networkTaskStates = @()
    foreach ($taskName in $networkTaskNames) {
        $task = Get-ScheduledTask -TaskName $taskName -ErrorAction Stop
        $networkTaskStates += [pscustomobject]@{
            Name = $taskName
            WasEnabled = [bool]$task.Settings.Enabled
        }
    }

    try {
        Stop-Service -Name $serviceName -Force
        $deadline = (Get-Date).AddSeconds(30)
        do {
            Start-Sleep -Milliseconds 500
            $service = Get-Service -Name $serviceName
        } while ($service.Status -ne 'Stopped' -and (Get-Date) -lt $deadline)
        if ($service.Status -ne 'Stopped') {
            throw 'Could not stop the API before the production no-network-config test.'
        }

        # Both SYSTEM tasks can rewrite api-network.json. Wait for any active
        # invocation to finish and pause both writers for this isolated test.
        $taskDeadline = (Get-Date).AddSeconds(60)
        $allNetworkTasksIdle = $false
        do {
            $allNetworkTasksIdle = $true
            foreach ($taskState in $networkTaskStates) {
                $task = Get-ScheduledTask -TaskName $taskState.Name -ErrorAction Stop
                if ($task.State -ne 'Ready' -and
                    -not ($task.State -eq 'Disabled' -and -not $taskState.WasEnabled)) {
                    $allNetworkTasksIdle = $false
                    break
                }
            }
            if (-not $allNetworkTasksIdle) { Start-Sleep -Milliseconds 500 }
        } while (-not $allNetworkTasksIdle -and (Get-Date) -lt $taskDeadline)
        if (-not $allNetworkTasksIdle) {
            throw 'A SYSTEM network configuration task did not become idle before the negative configuration test.'
        }

        foreach ($taskState in $networkTaskStates) {
            if ($taskState.WasEnabled) {
                Disable-ScheduledTask -TaskName $taskState.Name -ErrorAction Stop | Out-Null
            }
            $task = Get-ScheduledTask -TaskName $taskState.Name -ErrorAction Stop
            if ([bool]$task.Settings.Enabled) {
                throw ('The SYSTEM network configuration task remained enabled during the negative test: ' + $taskState.Name)
            }
        }

        # Retain the real, valid HTTPS values as an adversarial generic
        # configuration source. With the machine file hidden, these values
        # must not be accepted as a substitute for the installer-owned file.
        $machineNetworkConfig = Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15
        $machineNetwork = $machineNetworkConfig.Network
        if ($machineNetwork.Mode -ne 'Https' -or
            [string]::IsNullOrWhiteSpace([string]$machineNetwork.BindAddress) -or
            [int]$machineNetwork.Port -lt 1024 -or [int]$machineNetwork.Port -gt 65535 -or
            [string]::IsNullOrWhiteSpace([string]$machineNetwork.ServerName) -or
            [string]::IsNullOrWhiteSpace([string]$machineNetwork.CertificateThumbprint) -or
            [string]::IsNullOrWhiteSpace([string]$machineNetwork.RootCaThumbprint)) {
            throw 'The negative test requires a complete valid HTTPS fixture before hiding the machine-local file.'
        }

        # Clear inherited overrides, then deliberately repopulate the exact
        # valid machine HTTPS values as process environment variables.
        foreach ($name in $networkEnvironmentNames) {
            Remove-Item -Path ('Env:' + $name) -ErrorAction SilentlyContinue
        }
        $env:Network__Mode = [string]$machineNetwork.Mode
        $env:Network__BindAddress = [string]$machineNetwork.BindAddress
        $env:Network__Port = [string]$machineNetwork.Port
        $env:Network__ServerName = [string]$machineNetwork.ServerName
        $env:Network__CertificateThumbprint = [string]$machineNetwork.CertificateThumbprint
        $env:Network__RootCaThumbprint = [string]$machineNetwork.RootCaThumbprint
        $env:Network__ApiBaseUrl = [string]$machineNetwork.ApiBaseUrl
        $env:ASPNETCORE_ENVIRONMENT = 'Production'
        $env:DOTNET_ENVIRONMENT = 'Production'

        if (Test-Path -LiteralPath $hiddenConfigPath) {
            throw 'A stale hidden network configuration fixture exists; refusing to overwrite it.'
        }
        Move-Item -LiteralPath $networkConfigPath -Destination $hiddenConfigPath -Force
        if (-not (Test-Path -LiteralPath $hiddenConfigPath -PathType Leaf) -or
            (Test-Path -LiteralPath $networkConfigPath)) {
            throw 'The negative test could not establish an absent machine-local HTTPS configuration file.'
        }

        $process = Start-Process -FilePath $apiExe -PassThru -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
        if (-not $process.WaitForExit(12000)) {
            $startupOutput = ''
            if (Test-Path -LiteralPath $stdoutPath) { $startupOutput += Get-Content -LiteralPath $stdoutPath -Raw }
            if (Test-Path -LiteralPath $stderrPath) { $startupOutput += Get-Content -LiteralPath $stderrPath -Raw }
            $networkConfigReappeared = Test-Path -LiteralPath $networkConfigPath -PathType Leaf
            Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
            $process.WaitForExit(5000)
            throw ('The Production API continued running when its HTTPS network configuration was absent. ' +
                'MachineConfigReappeared=' + [string]$networkConfigReappeared +
                '; StartupOutput=' + $startupOutput)
        }

        $output = ''
        if (Test-Path -LiteralPath $stdoutPath) { $output += Get-Content -LiteralPath $stdoutPath -Raw }
        if (Test-Path -LiteralPath $stderrPath) { $output += Get-Content -LiteralPath $stderrPath -Raw }
        if ($process.ExitCode -eq 0 -or
            $output -notlike '*Production API startup requires the machine-local HTTPS network configuration*') {
            throw ('Production API did not fail closed with the expected startup error. ExitCode=' + $process.ExitCode + '; output=' + $output)
        }

        if (@(Get-NetTCPConnection -LocalPort 5080 -State Listen -ErrorAction SilentlyContinue).Count -gt 0 -or
            @(Get-NetTCPConnection -LocalPort 5081 -State Listen -ErrorAction SilentlyContinue).Count -gt 0) {
            throw 'An API TCP listener remained active after the Production HTTPS configuration was removed.'
        }
        Write-Host 'PASS: Production API requires a complete machine-local HTTPS configuration; generic environment overrides cannot replace the file.'
    } finally {
        if (Test-Path -LiteralPath $hiddenConfigPath) {
            Move-Item -LiteralPath $hiddenConfigPath -Destination $networkConfigPath -Force
        }
        foreach ($entry in $oldNetworkEnvironment.GetEnumerator()) {
            if ($entry.Value.Present) {
                Set-Item -Path ('Env:' + $entry.Key) -Value $entry.Value.Value
            } else {
                Remove-Item -Path ('Env:' + $entry.Key) -ErrorAction SilentlyContinue
            }
        }
        if ($null -eq $oldEnvironment) { Remove-Item Env:ASPNETCORE_ENVIRONMENT -ErrorAction SilentlyContinue }
        else { $env:ASPNETCORE_ENVIRONMENT = $oldEnvironment }
        if ($null -eq $oldDotnetEnvironment) { Remove-Item Env:DOTNET_ENVIRONMENT -ErrorAction SilentlyContinue }
        else { $env:DOTNET_ENVIRONMENT = $oldDotnetEnvironment }

        foreach ($taskState in $networkTaskStates) {
            if ($taskState.WasEnabled) {
                Enable-ScheduledTask -TaskName $taskState.Name -ErrorAction Stop | Out-Null
            } else {
                Disable-ScheduledTask -TaskName $taskState.Name -ErrorAction Stop | Out-Null
            }
        }

        Remove-Item -LiteralPath $stdoutPath -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $stderrPath -Force -ErrorAction SilentlyContinue
        Start-Service -Name $serviceName
        $restartDeadline = (Get-Date).AddSeconds(40)
        do {
            Start-Sleep -Milliseconds 500
            $service = Get-Service -Name $serviceName
        } while ($service.Status -ne 'Running' -and (Get-Date) -lt $restartDeadline)
        if ($service.Status -ne 'Running') {
            throw 'The API did not return to Running after the Production no-network-config test.'
        }
    }

    Assert-ServiceReady 'production-requires-https-config-restored'
}
function Invoke-NetworkProvisioner([string] $Label) {
    $networkScript = Join-Path $installDirectory 'Configure-MDGsmNetwork.ps1'
    $output = & $powerShell51 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $networkScript -InstallDirectory $installDirectory -RenewOnly 2>&1
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
        $serviceDiagnostics = ''
        try {
            $serviceDiagnostics = Get-ServiceFailureDiagnostics $Label
        } catch {
            $serviceDiagnostics = 'Service diagnostic collection failed: ' + $_.Exception.GetType().FullName
        }
        $serviceDiagnostics = [regex]::Replace(
            [string]$serviceDiagnostics,
            '(?im)(password|passwd|secret|token|connectionstring)\s*[:=]\s*[^;\r\n]+',
            '$1=<redacted>')
        throw ("Network provisioner failed during " + $Label + " (exit " + $exitCode + ")." +
            [Environment]::NewLine + ($output -join [Environment]::NewLine) +
            [Environment]::NewLine + '=== SERVICE START FAILURE DIAGNOSTICS ===' +
            [Environment]::NewLine + $serviceDiagnostics)
    }
    Write-Host ("PASS: automatic network provisioner completed during " + $Label + ".")
}


function Write-ExistingSetupStateBytes([string] $Path, [byte[]] $Bytes) {
    if (-not [System.IO.File]::Exists($Path) -or $null -eq $Bytes -or $Bytes.Length -eq 0) {
        throw 'The existing installer-owned Setup state file and non-empty replacement bytes are required.'
    }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw 'The Setup state fixture path is a reparse point; refusing to write through it.'
    }

    $beforeAcl = Get-Acl -LiteralPath $Path -ErrorAction Stop
    $beforeOwner = $beforeAcl.GetOwner([System.Security.Principal.SecurityIdentifier]).Value
    if ($beforeOwner -cne 'S-1-5-18' -or -not $beforeAcl.AreAccessRulesProtected) {
        throw 'The pre-existing Setup state fixture does not have the exact protected SYSTEM ownership boundary.'
    }
    $securitySections = [System.Security.AccessControl.AccessControlSections]::Access -bor
        [System.Security.AccessControl.AccessControlSections]::Owner
    $beforeSecurity = $beforeAcl.GetSecurityDescriptorSddlForm($securitySections)

    # This is a disposable CI fixture only. Open the already SYSTEM-owned file
    # and replace its bytes in place; do not File.Replace it with a temp file
    # created by the Administrator test process, because ReplaceFile preserves
    # DACLs but does not promise to preserve the original file owner.
    $stream = $null
    $openDeadline = [DateTime]::UtcNow.AddSeconds(10)
    do {
        try {
            $stream = [System.IO.File]::Open(
                $Path,
                [System.IO.FileMode]::Open,
                [System.IO.FileAccess]::Write,
                [System.IO.FileShare]::None)
        } catch [System.IO.IOException] {
            if ([DateTime]::UtcNow -ge $openDeadline) { throw }
            Start-Sleep -Milliseconds 100
        }
    } while ($null -eq $stream)
    try {
        $stream.SetLength(0)
        $stream.Write($Bytes, 0, $Bytes.Length)
        $stream.Flush($true)
    } finally {
        $stream.Dispose()
    }

    $afterAcl = Get-Acl -LiteralPath $Path -ErrorAction Stop
    $afterOwner = $afterAcl.GetOwner([System.Security.Principal.SecurityIdentifier]).Value
    $afterSecurity = $afterAcl.GetSecurityDescriptorSddlForm($securitySections)
    if ($afterOwner -cne $beforeOwner -or
        -not $afterAcl.AreAccessRulesProtected -or
        $afterSecurity -cne $beforeSecurity) {
        throw 'The Setup state fixture write changed its pre-existing SYSTEM owner or protected DACL.'
    }
}

function Restore-TestSetupLifecycleState {
    if ($null -eq $script:setupLifecycleOriginalBytes) { return }
    $statePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup\setup-state.json'
    try {
        Write-ExistingSetupStateBytes -Path $statePath -Bytes $script:setupLifecycleOriginalBytes
        $deadline = [DateTime]::UtcNow.AddMinutes(2)
        do {
            Start-Sleep -Seconds 1
            $networkPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
            $networkState = (Read-MachineLocalNetworkConfiguration -TimeoutSeconds 2).Network
            $rule = Get-NetFirewallRule -Name 'MDGsmApiHttps5081' -ErrorAction SilentlyContinue
            $bundle = Join-Path $env:PUBLIC 'Documents\MD-Gsm-Client-Connection.mdgsm.json'
        } while (([bool]$networkState.RemoteAccessEnabled -or $null -ne $rule -or (Test-Path -LiteralPath $bundle)) -and [DateTime]::UtcNow -lt $deadline)
        if ([bool]$networkState.RemoteAccessEnabled -or $null -ne $rule -or (Test-Path -LiteralPath $bundle)) {
            throw 'The LocalSystem network re-evaluation task did not close remote exposure after restoring the incomplete real Setup state.'
        }
        Write-Host 'PASS: restoring the genuine OwnerBound-only Central Setup state automatically returned the server to HTTPS loopback-only mode.'
    } finally {
        [System.Array]::Clear($script:setupLifecycleOriginalBytes, 0, $script:setupLifecycleOriginalBytes.Length)
        $script:setupLifecycleOriginalBytes = $null
    }
}

function Invoke-SetupCompletionNetworkActivationTest {
    $statePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup\setup-state.json'
    $networkPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $bundlePath = Join-Path $env:PUBLIC 'Documents\MD-Gsm-Client-Connection.mdgsm.json'
    $script:setupLifecycleOriginalBytes = [System.IO.File]::ReadAllBytes($statePath)
    try {
        $initialState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        $initialNetwork = (Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15).Network
        $initialRule = Get-NetFirewallRule -Name 'MDGsmApiHttps5081' -ErrorAction SilentlyContinue
        $installationId = [string]$initialState.InstallationId
        $setupOperationId = [string]$initialState.SetupOperationId
        $ownerReceipt = $initialState.Receipts.OwnerBound
        if ([string]$initialState.Status -cne 'OwnerBound' -or
            $null -eq $ownerReceipt -or
            [string]$ownerReceipt.Status -cne 'Committed' -or
            [string]$ownerReceipt.InstallationId -cne $installationId -or
            [string]$ownerReceipt.SetupOperationId -cne $setupOperationId -or
            [string]$ownerReceipt.ReceiptId -cne $setupOperationId -or
            [Guid]::Empty -eq [Guid]::Parse([string]$ownerReceipt.AccountId) -or
            $null -ne $initialState.Receipts.OrganizationCreated -or
            $null -ne $initialState.Receipts.InitialFiscalPeriodCreated) {
            throw 'The network-gate test requires the genuine OwnerBound receipt and no Organization/FiscalPeriod receipts.'
        }
        if ([bool]$initialNetwork.RemoteAccessEnabled -or
            [string]$initialNetwork.BindAddress -cne '127.0.0.1' -or
            $null -ne $initialRule -or
            (Test-Path -LiteralPath $bundlePath)) {
            throw 'The genuine OwnerBound receipt alone opened LAN access before Organization and FiscalPeriod receipts existed.'
        }

        $createdAt = [DateTimeOffset]::UtcNow.ToString('O')
        $ownerAccountId = [string]$ownerReceipt.AccountId
        $organizationReceiptId = '018f0000-0000-7000-8000-000000000091'
        $fiscalPeriodReceiptId = '018f0000-0000-7000-8000-000000000092'
        $completedReceiptId = '018f0000-0000-7000-8000-000000000093'
        $organizationId = '018f0000-0000-7000-8000-000000000094'
        $organizationUnitId = '018f0000-0000-7000-8000-000000000095'
        $branchId = '018f0000-0000-7000-8000-000000000096'
        $warehouseId = '018f0000-0000-7000-8000-000000000097'
        $branchAssignmentId = '018f0000-0000-7000-8000-000000000098'
        $warehouseAssignmentId = '018f0000-0000-7000-8000-000000000099'
        $fiscalPeriodId = '018f0000-0000-7000-8000-00000000009a'
        $organizationFingerprint = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
        $fiscalPeriodFingerprint = 'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc'
        $completedFingerprint = 'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd'

        # Build a complete disposable v2 lifecycle fixture. The privileged network
        # task independently validates the owner-issued receipt, every module
        # receipt, resource continuity and the Platform Completed projection.
        $initialState.SchemaVersion = 2
        $initialState.Version = 8
        $initialState.PendingAttempt = $null
        $initialState.RecoveryCode = $null
        $initialState.RecoveryReason = $null
        $initialState.Status = 'Completed'
        $initialState.UpdatedAtUtc = $createdAt
        $initialState.CompletedAtUtc = $createdAt
        $initialState.Receipts = [pscustomobject][ordered]@{
            OwnerBound = $ownerReceipt
            OrganizationCreated = [pscustomobject][ordered]@{
                Status = 'Committed'; InstallationId = $installationId; SetupOperationId = $setupOperationId
                Owner = 'Organization'; ReceiptId = $organizationReceiptId; ModuleReceiptId = $organizationReceiptId
                PayloadFingerprint = $organizationFingerprint; CommittedAtUtc = $createdAt; CreatedAtUtc = $createdAt
                OrganizationId = $organizationId; OrganizationUnitId = $organizationUnitId
                BranchId = $branchId; WarehouseId = $warehouseId; OwnerAccountId = $ownerAccountId
                AccountBranchAssignmentId = $branchAssignmentId; AccountWarehouseAssignmentId = $warehouseAssignmentId
                ResourceReferences = [pscustomobject][ordered]@{
                    AccountId = $ownerAccountId; OrganizationId = $organizationId
                    OrganizationUnitId = $organizationUnitId; BranchId = $branchId; WarehouseId = $warehouseId
                    OwnerAccountId = $ownerAccountId; AccountBranchAssignmentId = $branchAssignmentId
                    AccountWarehouseAssignmentId = $warehouseAssignmentId
                }
            }
            InitialFiscalPeriodCreated = [pscustomobject][ordered]@{
                Status = 'Committed'; InstallationId = $installationId; SetupOperationId = $setupOperationId
                Owner = 'Accounting'; ReceiptId = $fiscalPeriodReceiptId; ModuleReceiptId = $fiscalPeriodReceiptId
                PayloadFingerprint = $fiscalPeriodFingerprint; CommittedAtUtc = $createdAt; CreatedAtUtc = $createdAt
                OrganizationId = $organizationId; FiscalPeriodId = $fiscalPeriodId
                ResourceReferences = [pscustomobject][ordered]@{
                    OrganizationId = $organizationId; FiscalPeriodId = $fiscalPeriodId
                }
            }
            Completed = [pscustomobject][ordered]@{
                Status = 'Committed'; InstallationId = $installationId; SetupOperationId = $setupOperationId
                Owner = 'Platform'; ReceiptId = $completedReceiptId; ModuleReceiptId = $completedReceiptId
                PayloadFingerprint = $completedFingerprint; CommittedAtUtc = $createdAt; CreatedAtUtc = $createdAt
                AccountId = $ownerAccountId; OwnerAccountId = $ownerAccountId
                OrganizationId = $organizationId; OrganizationUnitId = $organizationUnitId
                BranchId = $branchId; WarehouseId = $warehouseId
                AccountBranchAssignmentId = $branchAssignmentId
                AccountWarehouseAssignmentId = $warehouseAssignmentId
                FiscalPeriodId = $fiscalPeriodId
                ResourceReferences = [pscustomobject][ordered]@{
                    AccountId = $ownerAccountId; OwnerAccountId = $ownerAccountId
                    OrganizationId = $organizationId; OrganizationUnitId = $organizationUnitId
                    BranchId = $branchId; WarehouseId = $warehouseId
                    AccountBranchAssignmentId = $branchAssignmentId
                    AccountWarehouseAssignmentId = $warehouseAssignmentId
                    FiscalPeriodId = $fiscalPeriodId
                }
            }
        }

        # These are disposable CI receipts only. Update the existing SYSTEM-owned
        # state file in place so the synthetic fixture cannot change its owner/DACL.
        # No business rows or production SQL are created by this network-gate test.
        $completedStateBytes = [System.Text.UTF8Encoding]::new($false).GetBytes(
            ($initialState | ConvertTo-Json -Depth 12))
        try {
            Write-ExistingSetupStateBytes -Path $statePath -Bytes $completedStateBytes
        } finally {
            [System.Array]::Clear($completedStateBytes, 0, $completedStateBytes.Length)
        }

        # RemoteAccessEnabled is written before the public bundle, firewall rule,
        # service restart and HTTPS health probe. It is not a completion signal.
        # Wait for the complete fixed SYSTEM task and every externally visible
        # activation artifact before evaluating the disposable receipt fixture.
        $activationDeadline = [DateTime]::UtcNow.AddMinutes(5)
        $networkState = $null
        $firewallRule = $null
        $bundleReady = $false
        $taskState = 'Unknown'
        $taskResult = [uint32]::MaxValue
        $taskLastRun = 'unknown'
        $networkReady = $false
        $taskCompletedSuccessfully = $false
        do {
            Start-Sleep -Seconds 1

            try {
                $networkState = (Read-MachineLocalNetworkConfiguration -TimeoutSeconds 2).Network
            } catch {
                $networkState = $null
            }
            $networkReady = ($null -ne $networkState -and
                [bool]$networkState.RemoteAccessEnabled -and
                [string]$networkState.BindAddress -ne '127.0.0.1')
            $firewallRule = Get-NetFirewallRule -Name 'MDGsmApiHttps5081' -ErrorAction SilentlyContinue
            $bundleReady = Test-Path -LiteralPath $bundlePath -PathType Leaf

            try {
                $task = Get-ScheduledTask -TaskName 'MD-Gsm Setup Network Reconcile' -ErrorAction Stop
                $taskInfo = Get-ScheduledTaskInfo -TaskName 'MD-Gsm Setup Network Reconcile' -ErrorAction Stop
                $taskState = [string]$task.State
                $taskResult = [uint32]$taskInfo.LastTaskResult
                $taskLastRun = $taskInfo.LastRunTime.ToUniversalTime().ToString('o')
                $taskCompletedSuccessfully = ($taskState -eq 'Ready' -and $taskResult -eq 0)
            } catch {
                $taskState = 'QueryFailed:' + $_.Exception.GetType().Name
                $taskResult = [uint32]::MaxValue
                $taskCompletedSuccessfully = $false
            }
        } while ((-not $networkReady -or
            $null -eq $firewallRule -or
            -not $bundleReady -or
            -not $taskCompletedSuccessfully) -and
            [DateTime]::UtcNow -lt $activationDeadline)

        if (-not $networkReady -or
            $null -eq $firewallRule -or
            -not $bundleReady -or
            -not $taskCompletedSuccessfully) {
            $taskDiagnostic = 'State=' + $taskState +
                '; LastTaskResult=0x' + $taskResult.ToString('X8') +
                '; LastRunTime=' + $taskLastRun
            $networkDiagnostic = if ($null -eq $networkState) {
                'NetworkState=Unavailable'
            } else {
                'RemoteAccessEnabled=' + [string][bool]$networkState.RemoteAccessEnabled +
                    '; BindAddress=' + [string]$networkState.BindAddress
            }
            $networkLog = Join-Path $env:ProgramData 'MD-Gsm\Network\network-setup.log'
            $networkLogTail = if (Test-Path -LiteralPath $networkLog -PathType Leaf) {
                (Get-Content -LiteralPath $networkLog -Tail 16 -ErrorAction SilentlyContinue) -join ' | '
            } else {
                '<missing>'
            }
            throw ('The fixed LocalSystem task did not complete the LAN activation contract for the disposable matching receipts fixture. ' +
                $taskDiagnostic +
                '; FirewallPresent=' + [string]($null -ne $firewallRule) +
                '; BundlePresent=' + [string]$bundleReady +
                '; ' + $networkDiagnostic +
                '; NetworkLogTail=' + $networkLogTail)
        }
        Assert-ServiceReady 'synthetic-setup-completion-network-activation'
        Write-Host 'PASS: a changed Central Setup lifecycle file triggered the fixed LocalSystem task; the genuine OwnerBound receipt was preserved and only disposable Organization/FiscalPeriod receipts completed the three-receipt network fixture. No business records or production SQL were created.'
    } catch {
        try { Restore-TestSetupLifecycleState } catch { }
        throw
    }
}

function Invoke-PublicNetworkFallbackTest {
    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $before = Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15
    $interfaceAlias = [string]$before.Network.InterfaceAlias
    if ([string]::IsNullOrWhiteSpace($interfaceAlias) -or -not [bool]$before.Network.RemoteAccessEnabled) {
        throw 'Cannot run Public-profile fallback proof because the initial setup did not select a private interface.'
    }
    $selectedAddress = Get-NetIPAddress -IPAddress ([string]$before.Network.BindAddress) -AddressFamily IPv4 -ErrorAction Stop |
        Where-Object { $_.InterfaceAlias -eq $interfaceAlias } | Select-Object -First 1
    if ($null -eq $selectedAddress) { throw 'The selected network interface no longer owns the API bind address.' }
    $interfaceIndex = [int]$selectedAddress.InterfaceIndex
    $profile = Get-NetConnectionProfile -InterfaceIndex $interfaceIndex -ErrorAction Stop | Select-Object -First 1
    if ($null -eq $profile -or $profile.NetworkCategory -ne 'Private') {
        throw 'CI fallback test expected the selected runner interface to be Private.'
    }

    try {
        Set-NetConnectionProfile -InterfaceIndex $interfaceIndex -NetworkCategory Public -ErrorAction Stop
        Invoke-NetworkProvisioner 'Public-profile fallback'

        $fallback = (Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15).Network
        if ([bool]$fallback.RemoteAccessEnabled -or $fallback.BindAddress -ne '127.0.0.1' -or
            $fallback.ServerName -ne '127.0.0.1' -or
            -not [string]::IsNullOrWhiteSpace([string]$fallback.NetworkCidr)) {
            throw 'The installer did not fail closed to HTTPS loopback on a Public network profile.'
        }
        if (Get-NetFirewallRule -Name 'MDGsmApiHttps5081' -ErrorAction SilentlyContinue) {
            throw 'The installer retained an inbound HTTPS firewall rule on a Public network.'
        }
        if (Test-Path -LiteralPath (Join-Path $env:PUBLIC 'Documents\MD-Gsm-Client-Connection.mdgsm.json')) {
            throw 'The installer exported a client connection bundle while the selected network was Public.'
        }

        $listener = @(Get-NetTCPConnection -LocalPort 5081 -State Listen -ErrorAction Stop)
        if ($listener.Count -ne 1 -or $listener[0].LocalAddress -ne '127.0.0.1') {
            throw 'The Public-profile fallback left a non-loopback HTTPS listener active.'
        }
        $fallbackUri = [Uri]$fallback.ApiBaseUrl
        $live = Invoke-WebRequest -UseBasicParsing -Uri ([Uri]::new($fallbackUri, 'health/live').AbsoluteUri) -TimeoutSec 8
        if ($live.StatusCode -ne 200) { throw 'The loopback-only HTTPS service did not remain healthy after Public-profile fallback.' }
        Write-Host 'PASS: Public Windows network profile automatically removed remote firewall/bundle exposure and retained loopback-only HTTPS.'
    } finally {
        Set-NetConnectionProfile -InterfaceIndex $interfaceIndex -NetworkCategory Private -ErrorAction Stop
        Invoke-NetworkProvisioner 'Private-profile recovery'
    }

    $restored = (Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15).Network
    if (-not [bool]$restored.RemoteAccessEnabled -or
        $restored.BindAddress -ne [string]$before.Network.BindAddress -or
        $restored.NetworkCidr -ne [string]$before.Network.NetworkCidr -or
        -not (Test-Path -LiteralPath (Join-Path $env:PUBLIC 'Documents\MD-Gsm-Client-Connection.mdgsm.json'))) {
        throw 'The installer did not restore the original scoped HTTPS configuration after returning to a Private network.'
    }
    Assert-ServiceReady 'private-profile-recovery'
    $ruleBeforeRepeat = @(Get-NetFirewallRule -PolicyStore ActiveStore -Name 'MDGsmApiHttps5081' -ErrorAction Stop)
    if ($ruleBeforeRepeat.Count -ne 1 -or
        [string]::IsNullOrWhiteSpace([string]$ruleBeforeRepeat[0].InstanceID)) {
        throw 'Private-profile recovery did not leave exactly one identifiable ActiveStore HTTPS rule.'
    }
    $ruleInstanceBeforeRepeat = [string]$ruleBeforeRepeat[0].InstanceID

    # A Completed Setup service restart can queue another fixed SYSTEM
    # reconciliation. A repeat with identical receipts/profile/scope must be
    # idempotent and preserve the same Windows Firewall rule instance.
    Invoke-NetworkProvisioner 'Idempotent private-profile revalidation'
    $ruleAfterRepeat = @(Get-NetFirewallRule -PolicyStore ActiveStore -Name 'MDGsmApiHttps5081' -ErrorAction Stop)
    if ($ruleAfterRepeat.Count -ne 1 -or
        [string]$ruleAfterRepeat[0].InstanceID -cne $ruleInstanceBeforeRepeat) {
        throw 'An idempotent private-network reconciliation recreated or replaced the already-exact HTTPS firewall rule.'
    }
    Assert-ServiceReady 'idempotent-private-profile-revalidation'
    Write-Host 'PASS: repeated exact network reconciliation preserved the same ActiveStore firewall rule instance.'
}
function Invoke-ClientOnlyInstallerTest {
    $apiServiceBefore = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
    $postgresServiceBefore = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
    if ($null -eq $apiServiceBefore -or $apiServiceBefore.State -ne 'Running' -or
        $null -eq $postgresServiceBefore -or $postgresServiceBefore.Status -ne 'Running') {
        throw 'The central API and PostgreSQL must be running before the client-only installation test.'
    }

    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $network = (Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15).Network
    if (-not [bool]$network.RemoteAccessEnabled) {
        throw 'CI did not provide one unambiguous Private/Domain network; remote HTTPS client acceptance cannot be proven.'
    }

    $bundlePath = Join-Path $env:PUBLIC 'Documents\MD-Gsm-Client-Connection.mdgsm.json'
    if (-not (Test-Path -LiteralPath $bundlePath -PathType Leaf)) {
        throw 'The central server did not export its public client connection bundle.'
    }
    $bundle = Get-Content -LiteralPath $bundlePath -Raw | ConvertFrom-Json
    if ($bundle.apiBaseUrl -ne $network.ApiBaseUrl -or
        [string]::IsNullOrWhiteSpace([string]$bundle.rootCaCertificateBase64)) {
        throw 'The client bundle does not match the detected central HTTPS endpoint or its public root CA.'
    }

    # Exercise first-time client trust establishment: remove only the public CA
    # trust entry (the non-exportable signing private key remains in LocalMachine\\My).
    $rootBytes = [Convert]::FromBase64String([string]$bundle.rootCaCertificateBase64)
    $rootCertificate = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new([byte[]]$rootBytes)
    $rootStore = [System.Security.Cryptography.X509Certificates.X509Store]::new(
        [System.Security.Cryptography.X509Certificates.StoreName]::Root,
        [System.Security.Cryptography.X509Certificates.StoreLocation]::LocalMachine)
    try {
        $rootStore.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadWrite)
        $trusted = $rootStore.Certificates.Find(
            [System.Security.Cryptography.X509Certificates.X509FindType]::FindByThumbprint,
            [string]$bundle.rootCaThumbprint, $false)
        if ($trusted.Count -ne 1) { throw 'The central server root CA was not installed exactly once before client bootstrap testing.' }
        $rootStore.Remove($trusted[0])
    } finally {
        $rootStore.Close()
        $rootCertificate.Dispose()
        [Array]::Clear($rootBytes, 0, $rootBytes.Length)
    }

    $clientDirectory = Join-Path $env:ProgramFiles 'MD-Gsm-ClientTest'
    $clientUninstaller = Join-Path $clientDirectory 'unins000.exe'
    $resolvedClientInstaller = (Resolve-Path -LiteralPath $ClientInstallerPath).Path
    $log = Join-Path $env:TEMP 'MD-Gsm-Client-Install.log'
    $oldConnectionFile = $env:MDGSM_CLIENT_CONNECTION_FILE
    $oldApiServicePid = [uint32]$apiServiceBefore.ProcessId
    $oldDatabaseConnectionHash = (Get-FileHash -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi') -Algorithm SHA256).Hash
    try {
        $env:MDGSM_CLIENT_CONNECTION_FILE = $bundlePath
        $arguments = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /DIR="' +
            $clientDirectory + '" /LOG="' + $log + '"'
        $process = Start-Process -FilePath $resolvedClientInstaller -ArgumentList $arguments -Wait -PassThru
        if ($null -eq $process -or $process.ExitCode -ne 0) {
            $tail = if (Test-Path -LiteralPath $log) { (Get-Content -LiteralPath $log -Tail 80) -join [Environment]::NewLine } else { 'No Inno Setup log was created.' }
            throw ("The client-only installer failed in unattended CI mode." + [Environment]::NewLine + $tail)
        }
        if (-not (Test-Path -LiteralPath (Join-Path $clientDirectory 'MDGsm.Desktop.exe') -PathType Leaf)) {
            throw 'Client-only setup did not install the Desktop executable.'
        }
        if (Test-Path -LiteralPath (Join-Path $clientDirectory 'Api')) {
            throw 'Client-only setup incorrectly installed central API files.'
        }

        $clientConfig = Get-Content -LiteralPath (Join-Path $clientDirectory 'appsettings.json') -Raw | ConvertFrom-Json
        if ($clientConfig.Api.BaseUrl -ne [string]$network.ApiBaseUrl) {
            throw 'Client-only setup did not persist the verified central HTTPS API endpoint.'
        }
        $rootStore.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadOnly)
        $trustedAfterImport = $rootStore.Certificates.Find(
            [System.Security.Cryptography.X509Certificates.X509FindType]::FindByThumbprint,
            [string]$bundle.rootCaThumbprint, $false)
        if ($trustedAfterImport.Count -ne 1) {
            throw 'Client setup did not install the exact public root CA into LocalMachine Root.'
        }
        $rootStore.Close()

        $apiServiceAfter = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
        $postgresServiceAfter = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
        if ($null -eq $apiServiceAfter -or $apiServiceAfter.State -ne 'Running' -or
            [uint32]$apiServiceAfter.ProcessId -ne $oldApiServicePid -or
            $null -eq $postgresServiceAfter -or $postgresServiceAfter.Status -ne 'Running') {
            throw 'Client-only installation changed or stopped the central API or PostgreSQL service.'
        }
        if ((Get-FileHash -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi') -Algorithm SHA256).Hash -ne $oldDatabaseConnectionHash) {
            throw 'Client-only installation changed the central database credential.'
        }

        # HTTP downgrade must be rejected before trust/configuration changes.
        $downgradeBundle = [ordered]@{
            schemaVersion = $bundle.schemaVersion
            apiBaseUrl = ([string]$bundle.apiBaseUrl -replace '^https:', 'http:')
            rootCaThumbprint = $bundle.rootCaThumbprint
            rootCaSubject = $bundle.rootCaSubject
            rootCaNotAfterUtc = $bundle.rootCaNotAfterUtc
            rootCaCertificateBase64 = $bundle.rootCaCertificateBase64
        }
        $downgradePath = Join-Path $env:TEMP 'MD-Gsm-Client-Downgrade-Test.json'
        [System.IO.File]::WriteAllText($downgradePath, ($downgradeBundle | ConvertTo-Json -Depth 4), [System.Text.UTF8Encoding]::new($false))
        $importer = Join-Path $clientDirectory 'Import-MDGsmClientConnection.ps1'
        $negativeOutput = & $powerShell51 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $importer -ConnectionFile $downgradePath -InstallDirectory $clientDirectory 2>&1
        $negativeExitCode = $LASTEXITCODE
        Remove-Item -LiteralPath $downgradePath -Force -ErrorAction SilentlyContinue
        if ($negativeExitCode -eq 0) {
            throw 'The client trust importer accepted an HTTP downgrade endpoint.'
        }
        Write-Host 'PASS: client trust importer rejected an HTTP downgrade endpoint.'

        # The importer must also reject malformed and expired trust anchors before
        # changing the client endpoint or machine certificate store.
        $importer = Join-Path $clientDirectory 'Import-MDGsmClientConnection.ps1'
        $invalidBundle = [ordered]@{
            schemaVersion = $bundle.schemaVersion
            apiBaseUrl = $bundle.apiBaseUrl
            rootCaThumbprint = $bundle.rootCaThumbprint
            rootCaSubject = $bundle.rootCaSubject
            rootCaCertificateBase64 = [Convert]::ToBase64String([byte[]]@(1, 2, 3, 4))
        }
        $invalidBundlePath = Join-Path $env:TEMP 'MD-Gsm-Invalid-Certificate-Test.json'
        [System.IO.File]::WriteAllText($invalidBundlePath, ($invalidBundle | ConvertTo-Json -Depth 4), [System.Text.UTF8Encoding]::new($false))
        Invoke-ExpectedImporterFailure $importer $invalidBundlePath $clientDirectory 'a malformed X.509 root certificate'
        Remove-Item -LiteralPath $invalidBundlePath -Force -ErrorAction SilentlyContinue

        $expiredRoot = New-SelfSignedCertificate -Type Custom -Subject 'CN=MD-Gsm Internal API Root CA' -CertStoreLocation Cert:\CurrentUser\My -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 -KeyUsage CertSign, CRLSign -KeyExportPolicy Exportable -NotBefore (Get-Date).AddDays(-30) -NotAfter (Get-Date).AddDays(-1) -TextExtension @('2.5.29.19={critical}{text}ca=1&pathlength=0')
        $expiredBundle = [ordered]@{
            schemaVersion = $bundle.schemaVersion
            apiBaseUrl = $bundle.apiBaseUrl
            rootCaThumbprint = $expiredRoot.Thumbprint
            rootCaSubject = $expiredRoot.Subject
            rootCaNotAfterUtc = $expiredRoot.NotAfter.ToUniversalTime().ToString('o')
            rootCaCertificateBase64 = [Convert]::ToBase64String($expiredRoot.RawData)
        }
        $expiredBundlePath = Join-Path $env:TEMP 'MD-Gsm-Expired-Certificate-Test.json'
        [System.IO.File]::WriteAllText($expiredBundlePath, ($expiredBundle | ConvertTo-Json -Depth 4), [System.Text.UTF8Encoding]::new($false))
        Invoke-ExpectedImporterFailure $importer $expiredBundlePath $clientDirectory 'an expired root certificate'
        Remove-Item -LiteralPath $expiredBundlePath -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath ("Cert:\CurrentUser\My\" + $expiredRoot.Thumbprint) -Force -ErrorAction SilentlyContinue

        $sha1Root = New-SelfSignedCertificate -Type Custom -Subject 'CN=MD-Gsm Internal API Root CA' -CertStoreLocation Cert:\CurrentUser\My -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA1 -KeyUsage CertSign, CRLSign -KeyExportPolicy Exportable -NotAfter (Get-Date).AddYears(5) -TextExtension @('2.5.29.19={critical}{text}ca=1&pathlength=0')
        $sha1RootBundle = [ordered]@{
            schemaVersion = $bundle.schemaVersion
            apiBaseUrl = $bundle.apiBaseUrl
            rootCaThumbprint = $sha1Root.Thumbprint
            rootCaSubject = $sha1Root.Subject
            rootCaNotAfterUtc = $sha1Root.NotAfter.ToUniversalTime().ToString('o')
            rootCaCertificateBase64 = [Convert]::ToBase64String($sha1Root.RawData)
        }
        $sha1RootBundlePath = Join-Path $env:TEMP 'MD-Gsm-SHA1-Root-Test.json'
        [System.IO.File]::WriteAllText($sha1RootBundlePath, ($sha1RootBundle | ConvertTo-Json -Depth 4), [System.Text.UTF8Encoding]::new($false))
        Invoke-ExpectedImporterFailure $importer $sha1RootBundlePath $clientDirectory 'a SHA-1-signed Root CA'
        Remove-Item -LiteralPath $sha1RootBundlePath -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath ("Cert:\CurrentUser\My\" + $sha1Root.Thumbprint) -Force -ErrorAction SilentlyContinue

        # The default platform TLS stack must reject all certificate and network failures.
        Invoke-TlsNegativeProbes ([string]$bundle.rootCaThumbprint)

        if (-not (Test-Path -LiteralPath $clientUninstaller -PathType Leaf)) {
            throw 'Client-only setup did not create its uninstaller.'
        }
        $uninstall = Start-Process -FilePath $clientUninstaller -ArgumentList '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' -Wait -PassThru
        if ($null -eq $uninstall -or $uninstall.ExitCode -ne 0 -or (Test-Path -LiteralPath $clientDirectory)) {
            throw 'Client-only uninstall did not remove its Program Files client directory.'
        }
        Write-Host 'PASS: client-only install imported public CA trust, verified HTTPS hostname and API identity, rejected HTTP downgrade, and left central services/database untouched.'
    }
    finally {
        if ($null -eq $oldConnectionFile) { Remove-Item Env:MDGSM_CLIENT_CONNECTION_FILE -ErrorAction SilentlyContinue }
        else { $env:MDGSM_CLIENT_CONNECTION_FILE = $oldConnectionFile }
        if (Test-Path -LiteralPath $clientUninstaller) {
            Start-Process -FilePath $clientUninstaller -ArgumentList '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' -Wait -PassThru | Out-Null
        }
        try { $rootStore.Close() } catch { }
        $rootStore.Dispose()
    }
}


function Get-TestPostgreSqlSystemIdentifier([string] $DataDirectory) {
    $controlDataPath = Join-Path (Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18') 'bin\pg_controldata.exe'
    if (-not (Test-Path -LiteralPath $controlDataPath -PathType Leaf)) {
        throw 'pg_controldata is missing while verifying the interrupted PostgreSQL cluster.'
    }
    $controlData = & $controlDataPath $DataDirectory 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw ('pg_controldata could not read the interrupted PostgreSQL cluster: ' + ($controlData -join ' '))
    }
    $match = [regex]::Match(
        ($controlData -join [Environment]::NewLine),
        '(?m)^\s*Database system identifier:\s*(\d{10,20})\s*$')
    if (-not $match.Success) {
        throw 'The interrupted PostgreSQL cluster has no valid on-disk system identifier.'
    }
    return $match.Groups[1].Value
}

function Invoke-TestO46SystemCli {
    param(
        [Parameter(Mandatory = $true)][string] $ApiPath,
        [Parameter(Mandatory = $true)][string] $Command,
        [Parameter(Mandatory = $true)][string[]] $Arguments
    )

    $root = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\O46\SystemTasks'
    New-Item -ItemType Directory -Path $root -Force | Out-Null
    $icacls = Join-Path $env:windir 'System32\icacls.exe'
    & $icacls $root '/inheritance:r' '/grant:r' '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw 'The test could not restrict the O-46 SYSTEM task directory.'
    }

    $id = [Guid]::NewGuid().ToString('N')
    $taskName = 'MDGsmO46-CI-' + $id
    $payloadPath = Join-Path $root ($id + '.payload.json')
    $resultPath = Join-Path $root ($id + '.result.json')
    $runnerPath = Join-Path $root ($id + '.runner.ps1')
    $powershell = Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $payload = [ordered]@{
        Api = [System.IO.Path]::GetFullPath($ApiPath)
        Command = $Command
        Arguments = @($Arguments)
        Result = $resultPath
    }
    [System.IO.File]::WriteAllText(
        $payloadPath,
        ($payload | ConvertTo-Json -Depth 4 -Compress),
        [System.Text.UTF8Encoding]::new($false))

    $runner = @'
param([string]$PayloadPath)
$ErrorActionPreference = 'Stop'
$p = Get-Content -LiteralPath $PayloadPath -Raw | ConvertFrom-Json
$argsList = @([string]$p.Command) + @($p.Arguments | ForEach-Object { [string]$_ })
try {
    $out = & ([string]$p.Api) @argsList 2>&1
    $result = [ordered]@{
        ExitCode = [int]$LASTEXITCODE
        Output = @($out | ForEach-Object { [string]$_ })
        ErrorType = $null
    }
} catch {
    $result = [ordered]@{
        ExitCode = 9009
        Output = @()
        ErrorType = $_.Exception.GetType().Name
    }
}
$tmp = [string]$p.Result + '.tmp'
[System.IO.File]::WriteAllText(
    $tmp,
    ($result | ConvertTo-Json -Depth 4 -Compress),
    [System.Text.UTF8Encoding]::new($false))
Move-Item -LiteralPath $tmp -Destination ([string]$p.Result) -Force
exit [int]$result.ExitCode
'@
    [System.IO.File]::WriteAllText($runnerPath, $runner, [System.Text.UTF8Encoding]::new($false))

    $action = New-ScheduledTaskAction -Execute $powershell -Argument (
        '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $runnerPath +
        '" -PayloadPath "' + $payloadPath + '"')
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 5)
    $registered = $false
    try {
        Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal -Settings $settings -Description 'One-time MD-Gsm O-46 Windows integration-test operation.' -Force | Out-Null
        $registered = $true
        Start-ScheduledTask -TaskName $taskName -ErrorAction Stop
        $deadline = [DateTime]::UtcNow.AddMinutes(2)
        while (-not (Test-Path -LiteralPath $resultPath -PathType Leaf) -and [DateTime]::UtcNow -lt $deadline) {
            Start-Sleep -Milliseconds 500
        }
        if (-not (Test-Path -LiteralPath $resultPath -PathType Leaf)) {
            $info = Get-ScheduledTaskInfo -TaskName $taskName -ErrorAction SilentlyContinue
            $code = if ($null -eq $info) { 'unknown' } else { ('0x{0:X8}' -f [uint32]$info.LastTaskResult) }
            throw ('The O-46 SYSTEM test task timed out; Scheduler result=' + $code + '.')
        }

        $result = Get-Content -LiteralPath $resultPath -Raw | ConvertFrom-Json
        if ([int]$result.ExitCode -ne 0) {
            $kind = [string]$result.ErrorType
            if ([string]::IsNullOrWhiteSpace($kind)) { $kind = 'NativeProcessFailure' }
            throw ('The O-46 SYSTEM test command failed (' + $kind + ', exit ' + [int]$result.ExitCode + ').')
        }
        return [string[]]@($result.Output | ForEach-Object { [string]$_ })
    }
    finally {
        if ($registered) {
            $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
            if ($null -ne $task -and $task.State -eq 'Running') {
                Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
            }
            Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
        }
        foreach ($file in @($payloadPath, $resultPath, $runnerPath)) {
            if (Test-Path -LiteralPath $file -PathType Leaf) {
                Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

function Invoke-LegacyStateResumeRegression {
    Write-Host '== Regression: fresh PostgreSQL provisioning rolls back on SQL failure; legacy ready State resumes without cluster reinitialization =='
    $provisioningRoot = Join-Path $env:ProgramData 'MD-Gsm\Provisioning'
    $postgresDataRoot = Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18'
    $dataDirectory = Join-Path $postgresDataRoot 'data'
    $pgInstallRoot = Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18'
    $statePath = Join-Path (Join-Path $provisioningRoot 'PostgreSQL') 'cluster-state.json'
    $connectionFile = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
    $postgresServiceName = 'MDGsmPostgreSQL18'
    $apiServiceName = 'MDGsmApi'
    $archivePath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\artifacts\dependencies\postgresql-18.7-2-windows-x64-binaries.zip'))
    $provisionerPath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\installer\Provision-MDGsmCentralDatabase.ps1'))
    $sourceProvisioningDirectory = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\database\provisioning'))
    $sourceOperationsDirectory = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\database\operations'))
    $testRoot = Join-Path $env:TEMP ('MDGsm-FreshProvisioning-Rollback-' + [Guid]::NewGuid().ToString('N'))
    $sourceSqlDirectory = Join-Path $testRoot 'complete-sql-bundle'
    $migratorPath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\artifacts\windows-publish\migrator\MDGsm.DbMigrator.exe'))
    $migrationSetupScript = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\installer\Apply-MDGsmApplicationMigrations.ps1'))
    $migrationCredentialFile = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Migration\migration-login.dpapi'
    $missingSqlDirectory = Join-Path $testRoot 'missing-sql'
    $invalidSqlDirectory = Join-Path $testRoot 'invalid-sql'
    $forbiddenPaths = @($provisioningRoot, $postgresDataRoot, $pgInstallRoot, $connectionFile)
    $legacyFixtureServiceCreated = $false
    $legacyFixtureStateCreated = $false

    foreach ($path in @($provisioningRoot, $postgresDataRoot, $pgInstallRoot, $connectionFile, $migrationCredentialFile)) {
        if (Test-Path -LiteralPath $path) {
            throw ('Fresh-provisioning rollback regression requires an untouched runner; refusing to alter pre-existing path: ' + $path)
        }
    }
    foreach ($serviceName in @($postgresServiceName, $apiServiceName)) {
        if ($null -ne (Get-Service -Name $serviceName -ErrorAction SilentlyContinue)) {
            throw ('Fresh-provisioning rollback regression requires no pre-existing product service: ' + $serviceName)
        }
    }
    foreach ($requiredPath in @($archivePath, $provisionerPath, $migratorPath, $migrationSetupScript,
            (Join-Path $sourceProvisioningDirectory '0000-create-database.sql'),
            (Join-Path $sourceProvisioningDirectory '0001-create-runtime-group.sql'),
            (Join-Path $sourceProvisioningDirectory '0002-create-api-login.sql'),
            (Join-Path $sourceProvisioningDirectory '0003-grant-connect.sql'),
            (Join-Path $sourceOperationsDirectory 'identityaccess-runtime-role-grants.sql'),
            (Join-Path $sourceOperationsDirectory 'organization-first-run-runtime-role-grants.sql'),
            (Join-Path $sourceOperationsDirectory 'accounting-first-run-runtime-role-grants.sql'),
            (Join-Path $sourceOperationsDirectory 'auditsecurity-runtime-role-grants.sql'))) {
        if (-not (Test-Path -LiteralPath $requiredPath -PathType Leaf)) {
            throw ('A required regression input is missing: ' + $requiredPath)
        }
    }

    New-Item -ItemType Directory -Path $sourceSqlDirectory -Force | Out-Null
    Copy-Item -Path (Join-Path $sourceProvisioningDirectory '*') -Destination $sourceSqlDirectory -Force
    New-Item -ItemType Directory -Path $missingSqlDirectory -Force | Out-Null
    New-Item -ItemType Directory -Path $invalidSqlDirectory -Force | Out-Null
    Copy-Item -Path (Join-Path $sourceSqlDirectory '*') -Destination $missingSqlDirectory -Force
    Copy-Item -Path (Join-Path $sourceSqlDirectory '*') -Destination $invalidSqlDirectory -Force

    try {
        # Missing SQL must fail before PostgreSQL binaries, service, state or
        # credentials are created.
        Remove-Item -LiteralPath (Join-Path $missingSqlDirectory '0003-grant-connect.sql') -Force
        $missingArguments = @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$provisionerPath,
            '-InstallDirectory',$installDirectory,'-PostgreSqlArchivePath',$archivePath,'-ProvisioningSqlDirectory',$missingSqlDirectory,
            '-OperationsSqlDirectory',$sourceOperationsDirectory,'-DatabaseMigratorPath',$migratorPath,
            '-ApplicationMigrationScriptPath',$migrationSetupScript)
        $missingOutput = & $powerShell51 @missingArguments 2>&1
        $missingExitCode = $LASTEXITCODE
        $missingDiagnostic = @($missingOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
        if ($missingExitCode -eq 0 -or $missingDiagnostic -notmatch '(?i)0003-grant-connect\.sql') {
            throw ('Missing SQL was not rejected by the provisioning preflight: ' + $missingDiagnostic)
        }
        foreach ($path in $forbiddenPaths) {
            if (Test-Path -LiteralPath $path) {
                throw ('Missing-SQL preflight created an artifact that should not exist: ' + $path)
            }
        }
        if ($null -ne (Get-Service -Name $postgresServiceName -ErrorAction SilentlyContinue)) {
            throw 'Missing-SQL preflight registered a PostgreSQL service before validating the SQL bundle.'
        }
        Write-Host 'PASS: missing SQL is rejected before creating PostgreSQL, state, credentials or application services.'

        # A non-empty but invalid final SQL file passes static bundle checks,
        # exercises the real DB/LOGIN provisioning path, then must roll back
        # every product-owned artifact created during this first attempt.
        [System.IO.File]::WriteAllText(
            (Join-Path $invalidSqlDirectory '0003-grant-connect.sql'),
            'THIS IS NOT VALID SQL;\n',
            [System.Text.UTF8Encoding]::new($false))
        $invalidArguments = @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$provisionerPath,
            '-InstallDirectory',$installDirectory,'-PostgreSqlArchivePath',$archivePath,'-ProvisioningSqlDirectory',$invalidSqlDirectory,
            '-OperationsSqlDirectory',$sourceOperationsDirectory,'-DatabaseMigratorPath',$migratorPath,
            '-ApplicationMigrationScriptPath',$migrationSetupScript)
        $invalidOutput = & $powerShell51 @invalidArguments 2>&1
        $invalidExitCode = $LASTEXITCODE
        $invalidDiagnostic = @($invalidOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
        if ($invalidExitCode -eq 0 -or $invalidDiagnostic -notmatch '(?i)PROVISIONING FAILURE') {
            throw ('Invalid SQL unexpectedly completed or failed outside the provisioner failure path: ' + $invalidDiagnostic)
        }
        foreach ($path in $forbiddenPaths) {
            if (Test-Path -LiteralPath $path) {
                throw ('Failed first provisioning left an owned artifact that should have been rolled back: ' + $path)
            }
        }
        foreach ($serviceName in @($postgresServiceName, $apiServiceName)) {
            if ($null -ne (Get-Service -Name $serviceName -ErrorAction SilentlyContinue)) {
                throw ('Failed first provisioning left a service registered: ' + $serviceName)
            }
        }
        Write-Host 'PASS: late SQL execution failure removed the first-install PostgreSQL service, binaries, data, State, maintenance secret and API credential.'

        # A clean retry with the approved SQL bundle must now succeed. Then
        # remove fields absent in historical State and prove Repair/resume keeps
        # the same initialized cluster and creates missing compatibility fields.
        $provisionArguments = @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$provisionerPath,
            '-InstallDirectory',$installDirectory,'-PostgreSqlArchivePath',$archivePath,'-ProvisioningSqlDirectory',$sourceSqlDirectory,
            '-OperationsSqlDirectory',$sourceOperationsDirectory,'-DatabaseMigratorPath',$migratorPath,
            '-ApplicationMigrationScriptPath',$migrationSetupScript)
        $provisionOutput = & $powerShell51 @provisionArguments 2>&1
        $provisionExitCode = $LASTEXITCODE
        if ($provisionExitCode -ne 0) {
            throw ('Clean retry could not provision PostgreSQL after the rollback: ' +
                (@($provisionOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine))
        }
        if (-not (Test-Path -LiteralPath $statePath -PathType Leaf) -or
            -not (Test-Path -LiteralPath (Join-Path $dataDirectory 'PG_VERSION') -PathType Leaf)) {
            throw 'The clean retry did not produce the expected ready State and PostgreSQL data directory.'
        }

        $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        if ($state.Status -ne 'ready' -or [string]::IsNullOrWhiteSpace([string]$state.PostgreSqlSystemIdentifier)) {
            throw 'The successful retry did not leave a ready State with a verified PostgreSQL system identifier.'
        }
        $systemIdentifierBefore = Get-TestPostgreSqlSystemIdentifier $dataDirectory
        $installationIdBefore = [string]$state.InstallationId
        $setupStateDirectory = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup'
        $setupStatePath = Join-Path $setupStateDirectory 'setup-state.json'
        $publishedApiExe = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\artifacts\windows-publish\api\MDGsm.Api.exe'))
        $setupSid = [string]$state.ProvisioningAdminSid
        $scExe = Join-Path $env:windir 'System32\sc.exe'
        if (-not (Test-Path -LiteralPath $publishedApiExe -PathType Leaf)) {
            throw 'The published API CLI is missing; the legacy lifecycle fixture cannot use the product O-46 initializer.'
        }
        if ([string]::IsNullOrWhiteSpace($setupSid)) {
            throw 'The fresh PostgreSQL State has no original elevated Setup SID for the lifecycle fixture.'
        }
        $null = [System.Security.Principal.SecurityIdentifier]::new($setupSid)
        if ($null -ne (Get-CimInstance Win32_Service -Filter "Name='MDGsmApi'" -ErrorAction SilentlyContinue)) {
            throw 'The legacy-state recovery fixture requires the MDGsmApi service name to be unused.'
        }

        # This regression models a previously completed O-46 setup whose
        # PostgreSQL State later lost its legacy InstallationId field. The
        # PostgreSQL provisioner no longer manufactures the Owner lifecycle
        # receipt; create that prerequisite through the real API CLI, with a
        # temporary stopped service registration so the exact Service SID is
        # resolvable. The temporary service and lifecycle directory are removed
        # after this isolated recovery fixture finishes.
        $createFixtureService = & $scExe create 'MDGsmApi' 'binPath=' ('"' + $publishedApiExe + '"') 'start=' 'demand' 'obj=' 'NT AUTHORITY\LocalService' 2>&1
        $createFixtureExit = $LASTEXITCODE
        if ($createFixtureExit -ne 0) {
            throw ('Could not create the temporary stopped MDGsmApi lifecycle fixture service: ' + (@($createFixtureService) -join ' '))
        }
        $legacyFixtureServiceCreated = $true
        $sidTypeOutput = & $scExe sidtype 'MDGsmApi' unrestricted 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw ('Could not configure the temporary API Service SID for lifecycle verification: ' + (@($sidTypeOutput) -join ' '))
        }
        $serviceSidOutput = & $scExe showsid 'MDGsmApi' 2>&1
        if ($LASTEXITCODE -ne 0 -or
            -not (($serviceSidOutput -join [Environment]::NewLine) -match 'S-1-5-80-(?:[0-9]+-){4}[0-9]+')) {
            throw 'The temporary lifecycle fixture service did not expose a valid service SID.'
        }

        $initializeOutput = @(Invoke-TestO46SystemCli -ApiPath $publishedApiExe -Command '--initialize-central-setup-state' -Arguments @($installationIdBefore, $setupSid))
        $initializeText = $initializeOutput -join [Environment]::NewLine
        if (
            @($initializeOutput | Where-Object { $_ -ceq 'O46_SETUP_STATE=CREATED' -or $_ -ceq 'O46_SETUP_STATE=ALREADY_EXACT' }).Count -ne 1 -or
            @($initializeOutput | Where-Object { $_ -ceq ('O46_INSTALLATION_ID=' + $installationIdBefore) }).Count -ne 1) {
            throw ('The real O-46 API CLI could not initialize the lifecycle fixture for legacy-state recovery: ' + $initializeText)
        }
        $legacyFixtureStateCreated = $true
        $setupStateBefore = Get-Content -LiteralPath $setupStatePath -Raw | ConvertFrom-Json
        if ([string]$setupStateBefore.InstallationId -cne $installationIdBefore -or
            [string]$setupStateBefore.Status -cne 'NotStarted' -or
            [string]$setupStateBefore.SetupOperationId -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$') {
            throw 'The real O-46 API CLI did not create an exact new InstallationId-bound lifecycle document.'
        }
        $setupStateAcl = Get-Acl -LiteralPath $setupStatePath -ErrorAction Stop
        $setupStateOwnerSid = ([System.Security.Principal.NTAccount]::new([string]$setupStateAcl.Owner)).Translate(
            [System.Security.Principal.SecurityIdentifier])
        if (-not $setupStateAcl.AreAccessRulesProtected -or $setupStateOwnerSid.Value -cne 'S-1-5-18' -or @($setupStateAcl.Access).Count -ne 3) {
            throw 'The O-46 lifecycle fixture did not retain the exact protected SYSTEM-owned three-principal ACL.'
        }
        if ([string]$setupStateBefore.InstallationId -cne $installationIdBefore) {
            throw 'The fresh PostgreSQL and Central Setup lifecycle InstallationIds differ before legacy-state recovery.'
        }
        if ([string]$state.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore) {
            throw 'The saved State identifier does not match pg_controldata before legacy-state recovery.'
        }
        $legacyState = [ordered]@{}
        foreach ($property in $state.PSObject.Properties) {
            if ($property.Name -cne 'PostgreSqlSystemIdentifier' -and
                $property.Name -cne 'RuntimeIdentityVerifiedAtUtc' -and
                $property.Name -cne 'InstallationId') {
                $legacyState[$property.Name] = $property.Value
            }
        }
        # The supported recovery case is an interrupted first installation,
        # not a completed Ready installation with its integrity anchor missing.
        # Mark this historical fixture as provisioning so the existing on-disk
        # cluster identifier can be re-attested without running initdb again.
        $legacyState['Status'] = 'provisioning'
        [System.IO.File]::WriteAllText($statePath, ($legacyState | ConvertTo-Json -Depth 6), [System.Text.UTF8Encoding]::new($false))
        $legacyRoundTrip = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        if ($null -ne $legacyRoundTrip.PSObject.Properties['PostgreSqlSystemIdentifier'] -or
            $null -ne $legacyRoundTrip.PSObject.Properties['RuntimeIdentityVerifiedAtUtc'] -or
            $null -ne $legacyRoundTrip.PSObject.Properties['InstallationId']) {
            throw 'The historical State fixture still contains a field that should be absent.'
        }

        $resumeOutput = & $powerShell51 @provisionArguments 2>&1
        $resumeExitCode = $LASTEXITCODE
        if ($resumeExitCode -ne 0) {
            throw ('Provisioner could not resume a valid ready State after the historical-field transformation: ' +
                (@($resumeOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine))
        }
        $resumedState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        $systemIdentifierAfter = Get-TestPostgreSqlSystemIdentifier $dataDirectory
        $resumedInstallationId = [string]$resumedState.InstallationId
        if ($resumedState.Status -ne 'ready' -or
            [string]$resumedState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore -or
            [string]::IsNullOrWhiteSpace([string]$resumedState.RuntimeIdentityVerifiedAtUtc) -or
            $systemIdentifierAfter -cne $systemIdentifierBefore -or
            $resumedInstallationId -cne $installationIdBefore -or
            $resumedInstallationId -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$') {
            throw 'Interrupted provisioning-State recovery did not preserve the existing cluster identity or restore one valid UUIDv7 InstallationId.'
        }
        if (-not (Test-Path -LiteralPath $connectionFile -PathType Leaf)) {
            throw 'The successful first install did not complete the protected API database connection credential.'
        }
        Write-Host ('PASS: after rollback, retry provisioned cleanly; interrupted provisioning-State recovery preserved cluster ID ' + $systemIdentifierBefore + ' and restored UUIDv7 InstallationId.')
    }
    finally {
        if ($legacyFixtureServiceCreated) {
            $fixtureService = Get-Service -Name 'MDGsmApi' -ErrorAction SilentlyContinue
            if ($null -ne $fixtureService -and $fixtureService.Status -ne 'Stopped') {
                & $scExe stop 'MDGsmApi' 2>&1 | Out-Null
            }
            & $scExe delete 'MDGsmApi' 2>&1 | Out-Null
            $deleteDeadline = [DateTime]::UtcNow.AddSeconds(20)
            while ($null -ne (Get-CimInstance Win32_Service -Filter "Name='MDGsmApi'" -ErrorAction SilentlyContinue) -and
                [DateTime]::UtcNow -lt $deleteDeadline) {
                Start-Sleep -Milliseconds 250
            }
            if ($null -ne (Get-CimInstance Win32_Service -Filter "Name='MDGsmApi'" -ErrorAction SilentlyContinue)) {
                throw 'The temporary MDGsmApi lifecycle fixture service could not be removed after legacy-state recovery.'
            }
        }
        if ($legacyFixtureStateCreated) {
            $remainingSetupState = Get-Content -LiteralPath $setupStatePath -Raw | ConvertFrom-Json
            if ([string]$remainingSetupState.InstallationId -cne $installationIdBefore -or
                [string]$remainingSetupState.Status -cne 'NotStarted' -or
                @($remainingSetupState.Receipts.PSObject.Properties).Count -ne 0) {
                throw 'The test lifecycle fixture changed beyond its original empty NotStarted state; refusing to remove it.'
            }
            Remove-Item -LiteralPath $setupStateDirectory -Recurse -Force -ErrorAction Stop
        }
        Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Invoke-DatabasePhaseFailureRegression {
    Write-Host '== Regression: Database phase failure aborts Setup before any application files are installed =='
    $resolvedFailureInstaller = (Resolve-Path -LiteralPath $DatabaseFailureInstallerPath -ErrorAction Stop).Path
    $log = Join-Path $env:TEMP 'MD-Gsm-Database-Phase-Failure.log'
    if (Test-Path -LiteralPath $installDirectory) { throw 'Database-phase failure regression requires the application install directory to be absent.' }
    $statePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
    $connectionFile = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
    $dataDirectory = Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18\data'
    $beforeState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    $systemIdentifierBefore = Get-TestPostgreSqlSystemIdentifier $dataDirectory
    $connectionHashBefore = (Get-FileHash -LiteralPath $connectionFile -Algorithm SHA256).Hash
    $installationIdBefore = [string]$beforeState.InstallationId
    if ($beforeState.Status -ne 'ready' -or [string]$beforeState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore -or
        $installationIdBefore -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$') {
        throw 'Database-phase failure precondition is not a complete PostgreSQL cluster with a persistent UUIDv7 InstallationId.'
    }
    $arguments = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /DIR="' + $installDirectory + '" /LOG="' + $log + '"'
    $process = Start-Process -FilePath $resolvedFailureInstaller -ArgumentList $arguments -Wait -PassThru
    if ($null -eq $process -or $process.ExitCode -eq 0) {
        $tail = if (Test-Path -LiteralPath $log) { (Get-Content -LiteralPath $log -Tail 100) -join [Environment]::NewLine } else { 'The failure-test installer did not create an Inno Setup log.' }
        throw ('The deliberately broken Database phase was not rejected by Setup.' + [Environment]::NewLine + $tail)
    }
    if (-not (Test-Path -LiteralPath $log -PathType Leaf)) { throw 'The failed Setup did not produce its diagnostic log.' }
    $setupLog = Get-Content -LiteralPath $log -Raw
    if ($setupLog -notmatch '(?i)Database' -or $setupLog -notmatch '(?i)0003-grant-connect\.sql|bundled SQL provisioning file is missing') {
        throw ('Setup did not fail specifically in the injected Database phase. Log tail:' +
            [Environment]::NewLine + ((Get-Content -LiteralPath $log -Tail 100) -join [Environment]::NewLine))
    }
    foreach ($forbiddenPath in @((Join-Path $installDirectory 'MDGsm.Desktop.exe'),
        (Join-Path (Join-Path $installDirectory 'Api') 'MDGsm.Api.exe'), (Join-Path $installDirectory 'unins000.exe'))) {
        if (Test-Path -LiteralPath $forbiddenPath -PathType Leaf) {
            throw ('Database phase failed but Setup copied an application file before aborting: ' + $forbiddenPath)
        }
    }
    if ($null -ne (Get-Service -Name $serviceName -ErrorAction SilentlyContinue)) {
        throw 'The failed first Setup left an API Windows service registered.'
    }
    $postgresService = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
    $afterState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    $systemIdentifierAfter = Get-TestPostgreSqlSystemIdentifier $dataDirectory
    $connectionHashAfter = (Get-FileHash -LiteralPath $connectionFile -Algorithm SHA256).Hash
    if ($null -eq $postgresService -or $postgresService.Status -ne 'Running' -or $afterState.Status -ne 'ready' -or
        [string]$afterState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore -or
        [string]$afterState.InstallationId -cne $installationIdBefore -or
        $systemIdentifierAfter -cne $systemIdentifierBefore -or $connectionHashAfter -cne $connectionHashBefore) {
        throw 'Database-phase rollback did not preserve the PostgreSQL service, cluster identity, InstallationId, ready State and protected API credential for retry.'
    }
    Write-Host 'PASS: injected Database phase failure returned nonzero, copied no Desktop/API/uninstaller files, left no API service, and preserved the ready PostgreSQL cluster and secret for retry.'
}


function Invoke-DatabaseRepairFailureRegression {
    Write-Host '== Regression: failed Database phase during Repair restores the existing API service =='
    $resolvedFailureInstaller = (Resolve-Path -LiteralPath $DatabaseFailureInstallerPath -ErrorAction Stop).Path
    $log = Join-Path $env:TEMP 'MD-Gsm-Database-Repair-Failure.log'
    $desktopExe = Join-Path $installDirectory 'MDGsm.Desktop.exe'
    $apiExe = Join-Path (Join-Path $installDirectory 'Api') 'MDGsm.Api.exe'
    $statePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
    $connectionFile = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
    $dataDirectory = Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18\data'

    foreach ($path in @($desktopExe, $apiExe, $statePath, $connectionFile)) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            throw ('Repair-failure regression requires the completed initial installation; missing: ' + $path)
        }
    }

    $beforeService = Get-CimInstance Win32_Service -Filter ("Name='" + $serviceName + "'") -ErrorAction Stop
    if ($beforeService.State -ne 'Running' -or
        -not [string]::Equals(([string]$beforeService.StartName).Trim(), 'NT AUTHORITY\LocalService', [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Repair-failure regression requires the API service to be running as LocalService before Repair.'
    }
    $beforeState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    $systemIdentifierBefore = Get-TestPostgreSqlSystemIdentifier $dataDirectory
    $desktopHashBefore = (Get-FileHash -LiteralPath $desktopExe -Algorithm SHA256).Hash
    $apiHashBefore = (Get-FileHash -LiteralPath $apiExe -Algorithm SHA256).Hash
    $connectionHashBefore = (Get-FileHash -LiteralPath $connectionFile -Algorithm SHA256).Hash
    $installationIdBefore = [string]$beforeState.InstallationId
    if ($beforeState.Status -ne 'ready' -or
        [string]$beforeState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore) {
        throw 'Repair-failure regression did not start from a ready, identity-verified PostgreSQL cluster.'
    }

    $arguments = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /DIR="' + $installDirectory + '" /LOG="' + $log + '"'
    $process = Start-Process -FilePath $resolvedFailureInstaller -ArgumentList $arguments -Wait -PassThru
    if ($null -eq $process -or $process.ExitCode -eq 0) {
        $tail = if (Test-Path -LiteralPath $log) { (Get-Content -LiteralPath $log -Tail 100) -join [Environment]::NewLine } else { 'The failure-test installer did not create an Inno Setup log.' }
        throw ('The deliberately broken Database phase was not rejected during Repair.' + [Environment]::NewLine + $tail)
    }
    if (-not (Test-Path -LiteralPath $log -PathType Leaf)) { throw 'The failed Repair did not produce its diagnostic log.' }
    $setupLog = Get-Content -LiteralPath $log -Raw
    if ($setupLog -notmatch '(?i)Database' -or
        $setupLog -notmatch '(?i)0003-grant-connect\.sql|bundled SQL provisioning file is missing') {
        throw ('Repair did not fail specifically in the injected Database phase. Log tail:' +
            [Environment]::NewLine + ((Get-Content -LiteralPath $log -Tail 100) -join [Environment]::NewLine))
    }

    $afterService = Get-CimInstance Win32_Service -Filter ("Name='" + $serviceName + "'") -ErrorAction SilentlyContinue
    if ($null -eq $afterService -or $afterService.State -ne 'Running' -or
        -not [string]::Equals(([string]$afterService.StartName).Trim(), [string]$beforeService.StartName, [StringComparison]::OrdinalIgnoreCase) -or
        -not [string]::Equals([string]$afterService.PathName, [string]$beforeService.PathName, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'A failed Repair did not restore the pre-existing API service registration and Running state.'
    }

    $afterState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    $systemIdentifierAfter = Get-TestPostgreSqlSystemIdentifier $dataDirectory
    $postgresService = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
    if ($null -eq $postgresService -or $postgresService.Status -ne 'Running' -or
        $afterState.Status -ne 'ready' -or
        [string]$afterState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore -or
        [string]$afterState.InstallationId -cne $installationIdBefore -or
        $systemIdentifierAfter -cne $systemIdentifierBefore -or
        (Get-FileHash -LiteralPath $desktopExe -Algorithm SHA256).Hash -cne $desktopHashBefore -or
        (Get-FileHash -LiteralPath $apiExe -Algorithm SHA256).Hash -cne $apiHashBefore -or
        (Get-FileHash -LiteralPath $connectionFile -Algorithm SHA256).Hash -cne $connectionHashBefore) {
        throw 'Failed Repair changed installed binaries, the ready PostgreSQL cluster, InstallationId or protected API credential.'
    }
    Write-Host 'PASS: failed Repair stopped Setup, restored the pre-existing API service, and preserved application binaries, PostgreSQL cluster, InstallationId and protected API credential.'
}

Invoke-LegacyStateResumeRegression
Invoke-DatabasePhaseFailureRegression
Write-Host '== Initial system-wide installation / retry after controlled Database failure =='
Invoke-SystemInstaller -Phase 'initial-install' -WizardLaunchSmoke

$wizardLaunchProofPath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup\wizard-launch.ready'
if (-not (Test-Path -LiteralPath $wizardLaunchProofPath -PathType Leaf)) {
    throw 'Central Setup launched the Wizard without its post-provisioning readiness receipt.'
}
$wizardLaunchProof = Get-Content -LiteralPath $wizardLaunchProofPath
$wizardLaunchDatabaseStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
$wizardLaunchDatabaseState = Get-Content -LiteralPath $wizardLaunchDatabaseStatePath -Raw | ConvertFrom-Json
$expectedWizardProofLines = @(
    'O46_WIZARD_READY_V1',
    ('InstallationId=' + [string]$wizardLaunchDatabaseState.InstallationId),
    ('AuthorizedOperatorSid=' + [string]$wizardLaunchDatabaseState.ProvisioningAdminSid),
    'SecurityProfile=O46_SECURITY_PROFILE=SOFTWARE_KSP_ROLLBACKABLE',
    'EnablePipe=true',
    'ShowWizard=true',
    'DesktopWizard=true'
)
foreach ($expectedLine in $expectedWizardProofLines) {
    if ($wizardLaunchProof -cnotcontains $expectedLine) {
        throw ('The Wizard launch readiness receipt is missing exact evidence: ' + $expectedLine)
    }
}
$operationLine = @($wizardLaunchProof | Where-Object { $_ -cmatch '^SetupOperationId=' })
if ($operationLine.Count -ne 1 -or
    [string]$operationLine[0].Substring('SetupOperationId='.Length) -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$') {
    throw 'The Wizard launch readiness receipt has no exact UUIDv7 SetupOperationId.'
}
if (-not (Test-Path -LiteralPath (Join-Path $installDirectory 'MDGsm.Desktop.exe') -PathType Leaf)) {
    throw 'Desktop executable is not under Program Files\MD-Gsm.'
}
if (-not (Test-Path -LiteralPath (Join-Path $installDirectory 'Api\MDGsm.Api.exe') -PathType Leaf)) {
    throw 'API executable is not under Program Files\MD-Gsm\Api.'
}

Write-Host '== Launch installed Persons Desktop and validate installed API endpoint =='
& (Join-Path $PSScriptRoot 'Test-InstalledPersonsDesktop.ps1') -InstallDirectory $installDirectory
Assert-KeyProvisionedMarker 'initial-install'

# The setup identity must not read the file. The installer itself verifies the
# exact file and directory DACLs before starting the service; service startup
# validates successful DPAPI unprotection under NT SERVICE\MDGsmApi.
Assert-ServiceReady 'initial-install'

$initialNetworkConfig = Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15
$initialBootstrap = $initialNetworkConfig.IdentityAccess.O46Bootstrap
$initialDatabaseStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
$initialDatabaseState = Get-Content -LiteralPath $initialDatabaseStatePath -Raw | ConvertFrom-Json
$initialDesktopSettings = Get-Content -LiteralPath (Join-Path $installDirectory 'appsettings.json') -Raw | ConvertFrom-Json
$initialDesktopBootstrap = $initialDesktopSettings.IdentityAccess.O46Bootstrap
if ($initialBootstrap.EnablePipe -isnot [bool] -or -not [bool]$initialBootstrap.EnablePipe -or
    $initialBootstrap.ShowWizard -isnot [bool] -or -not [bool]$initialBootstrap.ShowWizard -or
    [string]$initialBootstrap.InstallationId -cne [string]$initialDatabaseState.InstallationId -or
    [string]$initialBootstrap.AuthorizedOperatorSid -cne [string]$initialDatabaseState.ProvisioningAdminSid -or
    [string]$initialBootstrap.SecurityProfile -cne 'O46_SECURITY_PROFILE=SOFTWARE_KSP_ROLLBACKABLE') {
    throw 'Central Setup did not enable the local O-46 Pipe with the exact operator/InstallationId and validated Software KSP profile.'
}
if ($initialDesktopBootstrap.ShowWizard -isnot [bool] -or -not [bool]$initialDesktopBootstrap.ShowWizard -or
    [string]$initialDesktopBootstrap.InstallationId -cne [string]$initialDatabaseState.InstallationId -or
    [string]$initialDesktopBootstrap.SecurityProfile -cne [string]$initialBootstrap.SecurityProfile) {
    throw 'Central Setup did not enable the Desktop Wizard against the exact InstallationId and security profile.'
}
$pipeRights = [System.IO.Pipes.PipeAccessRights]::ReadData -bor
    [System.IO.Pipes.PipeAccessRights]::WriteData -bor
    [System.IO.Pipes.PipeAccessRights]::ReadAttributes -bor
    [System.IO.Pipes.PipeAccessRights]::Synchronize
$pipeProbe = [System.IO.Pipes.NamedPipeClientStream]::new(
    '.',
    'MDGsm.O46.OwnerBootstrap.v1',
    $pipeRights,
    [System.IO.Pipes.PipeOptions]::Asynchronous,
    [System.Security.Principal.TokenImpersonationLevel]::Impersonation,
    [System.IO.HandleInheritability]::None)
try {
    $pipeProbe.Connect(10000)
    $probePayload = [System.Text.Encoding]::UTF8.GetBytes('{"protocolVersion":1,"operation":"invalid"}')
    $probeHeader = [BitConverter]::GetBytes([uint32]$probePayload.Length)
    $pipeProbe.Write($probeHeader, 0, $probeHeader.Length)
    $pipeProbe.Write($probePayload, 0, $probePayload.Length)
    $pipeProbe.Flush()
    $responseHeader = [byte[]]::new(4)
    $pipeProbe.ReadExactly($responseHeader, 0, $responseHeader.Length)
    $responseLength = [BitConverter]::ToUInt32($responseHeader, 0)
    if ($responseLength -eq 0 -or $responseLength -gt 65536) {
        throw 'The local O-46 Pipe did not return a bounded response to the non-secret qualification request.'
    }
    $responsePayload = [byte[]]::new([int]$responseLength)
    try {
        $pipeProbe.ReadExactly($responsePayload, 0, $responsePayload.Length)
        $pipeProbeReply = [System.Text.Encoding]::UTF8.GetString($responsePayload) | ConvertFrom-Json -ErrorAction Stop
        if ([int]$pipeProbeReply.protocolVersion -ne 1 -or
            [string]$pipeProbeReply.status -cne 'unsupported-operation') {
            throw 'The O-46 Pipe qualification response was not the expected sanitized unsupported-operation result.'
        }
    }
    finally {
        [System.Array]::Clear($responsePayload, 0, $responsePayload.Length)
    }
    Write-Host 'PASS: Central Setup enabled the actual local O-46 Named Pipe for the exact Setup operator and returned a bounded, sanitized response.'
}
finally {
    $pipeProbe.Dispose()
}
Write-Host 'PASS: The Desktop Wizard is configured for this exact InstallationId and validated Software KSP assurance profile.'
Assert-DatabaseProvisioning 'initial-install'

# Capture the successful first-install evidence before the intentional failed-Repair
# regression reuses and resets the same temporary orchestration log.
$initialSetupLog = Join-Path $env:TEMP 'MD-Gsm-ApiServiceSetup.log'
if (-not (Test-Path -LiteralPath $initialSetupLog -PathType Leaf)) {
    throw 'Central Server Setup did not leave its initial service orchestration evidence log.'
}
$initialSetupEvidence = Get-Content -LiteralPath $initialSetupLog -Raw
Invoke-DatabaseRepairFailureRegression

Write-Host '== Verify the privileged O-46 DBA initializer is not shipped with the product =='
$packagedO46DbaTool = Join-Path $installDirectory 'Initialize-MDGsmO46DatabaseAuthorization.ps1'
if (Test-Path -LiteralPath $packagedO46DbaTool) {
    throw 'The product installer must not ship the privileged O-46 DBA initializer; its role/membership mutation is CI-only.'
}
Write-Host 'PASS: no privileged O-46 DBA helper was installed under Program Files.'

Write-Host '== Exercise the O-46 DBA initializer source only against the disposable installer cluster =='
if (-not (Test-Path -LiteralPath $o46DbaTool -PathType Leaf)) {
    throw 'The CI-only O-46 local DBA initializer source is missing; the privileged helper must not be packaged with the product installer.'
}
$initialClusterState = Get-Content -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json') -Raw | ConvertFrom-Json
$o46Confirmation = 'APPLY O46 AUTHORIZATION ON ' + $env:COMPUTERNAME
$windowsPowerShell = Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\powershell.exe'

function Invoke-WindowsPowerShell51Script {
    param([Parameter(Mandatory = $true)][string] $ScriptPath,[Parameter(Mandatory = $true)][hashtable] $ScriptParameters)
    $resolvedScriptPath = (Resolve-Path -LiteralPath $ScriptPath -ErrorAction Stop).Path
    $launcherPath = Join-Path $env:TEMP ('MDGsm-Ps51-' + [Guid]::NewGuid().ToString('N') + '.ps1')
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add('$ErrorActionPreference = ''Stop''')
    $lines.Add('trap { [Console]::Out.WriteLine(''O46_LAUNCHER_ERROR_TYPE='' + $_.Exception.GetType().Name); [Console]::Out.WriteLine(''O46_LAUNCHER_HRESULT=0x'' + ([int]$_.Exception.HResult).ToString(''X8'')); exit 1 }')
    $lines.Add('$targetParameters = @{}')
    $lines.Add('$targetScript = ' + ("'" + $resolvedScriptPath.Replace("'", "''") + "'"))
    foreach ($entry in $ScriptParameters.GetEnumerator()) {
        $key = "'" + ([string]$entry.Key).Replace("'", "''") + "'"
        if ($entry.Value -is [bool]) { $value = if ($entry.Value) { '$true' } else { '$false' } }
        else { $value = "'" + ([string]$entry.Value).Replace("'", "''") + "'" }
        $lines.Add('$targetParameters[' + $key + '] = ' + $value)
    }
    $lines.Add('$global:LASTEXITCODE = 0')
    $lines.Add('$script:targetFailed = $false')
    $lines.Add('$script:targetExitCode = 0')
    $lines.Add('try {')
    $lines.Add('    & $targetScript @targetParameters 2>&1 | ForEach-Object {')
    $lines.Add('        $item = $_')
    $lines.Add('        $line = [string]$item')
    $lines.Add('        if ($line -match ''^(O46_STAGE=|O46_ERROR_TYPE=|O46_JOURNAL_ERROR_TYPE=|O46_JOURNAL_STAGE=)'' -or $item -is [System.Management.Automation.ErrorRecord]) { $script:targetFailed = $true }')
    $lines.Add('        if ($line -match ''^(O46_SCRIPT_ENTRY=BOUND_PARAMETERS|O46_STATE=(EXACT|UNINITIALIZED)|POSTGRESQL_SYSTEM_IDENTIFIER=\d{10,20}|O46_CHANGE=(APPLIED_BY_EXPLICIT_LOCAL_DBA_OPERATION|NO_OP_ALREADY_EXACT|NOT_APPLIED)|MIGRATIONS_0010_0017=(NOT_APPLIED|APPLIED)|ROUTINES=(NOT_CREATED|CREATED)|PRODUCT_RUNTIME=(NOT_ACTIVATED|ACTIVATED)|O46_STAGE=[A-Z0-9_]+|O46_ERROR_TYPE=[A-Za-z0-9_.]+|O46_SQLSTATE=[A-Z0-9_]+|O46_ERROR_CATEGORY=[A-Z_]+|O46_STDERR_LINES=\d{1,6}|O46_STDERR_SHA256=[0-9a-f]{64}|O46_JOURNAL_DIRECTORY=(CREATED_AND_VERIFIED|ALREADY_EXACT|NOT_CREATED)|O46_JOURNAL_(ROOT|COMMITTED|PREPARED)_SECURITY_SHA256=[0-9a-f]{64}|O46_JOURNAL_WIN32_ERROR_CODE=\d{1,10}|O46_JOURNAL_ERROR_TYPE=[A-Za-z0-9_.]+|O46_JOURNAL_STAGE=[A-Z0-9_]+|O46_JOURNAL_ROOT_CAUSE_TYPE=[A-Za-z0-9_.]+|O46_JOURNAL_ROOT_CAUSE_HRESULT=|O46_JOURNAL_ERROR_ID=|O46_JOURNAL_ERROR_CATEGORY=|O46_JOURNAL_ERROR_REASON=|O46_JOURNAL_COMMAND=0x[0-9A-Fa-f]{8}|O46_JOURNAL_ERROR_ID=[A-Za-z0-9_.-]{1,128}|O46_JOURNAL_ERROR_CATEGORY=[A-Za-z0-9_.-]{1,64}|O46_JOURNAL_ERROR_REASON=[A-Za-z0-9_.-]{1,128}|O46_JOURNAL_COMMAND=[A-Za-z0-9_.-]{1,128}|TARGET_SCRIPT_ERROR=[A-Za-z0-9_.]+|O46_LAUNCHER_ERROR_TYPE=[A-Za-z0-9_.]+|O46_LAUNCHER_HRESULT=0x[0-9A-Fa-f]{8}|O46_INSTALLATION_ID=[0-9a-fA-F-]{36}|O46_SERVICE_SID=S-1-[0-9-]+|O46_CNG_KEYS=[A-Z_]+|O46_TPM_NV=[A-Z_]+|O46_RUNTIME=[A-Z_]+|NOTE=)'' ) { [Console]::Out.WriteLine($line) }')
    $lines.Add('        elseif ($item -is [System.Management.Automation.ErrorRecord]) { [Console]::Out.WriteLine(''TARGET_SCRIPT_ERROR='' + $item.Exception.GetType().Name) }')
    $lines.Add('    }')
    $lines.Add('    $script:targetExitCode = [int]$LASTEXITCODE')
    $lines.Add('}')
    $lines.Add('catch {')
    $lines.Add('    [Console]::Out.WriteLine(''O46_LAUNCHER_ERROR_TYPE='' + $_.Exception.GetType().Name)')
    $lines.Add('    [Console]::Out.WriteLine(''O46_LAUNCHER_HRESULT=0x'' + ([int]$_.Exception.HResult).ToString(''X8''))')
    $lines.Add('    $script:targetFailed = $true')
    $lines.Add('}')
    $lines.Add('if ($script:targetFailed -or $script:targetExitCode -ne 0) { exit 1 }')
    $lines.Add('exit 0')
    [System.IO.File]::WriteAllText($launcherPath, ($lines -join [Environment]::NewLine), [System.Text.UTF8Encoding]::new($true))
    $process = $null
    try {
        $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
        $startInfo.FileName = $windowsPowerShell
        $startInfo.UseShellExecute = $false
        $startInfo.CreateNoWindow = $true
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true
        foreach ($arg in @('-NoLogo','-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$launcherPath)) { $startInfo.ArgumentList.Add([string]$arg) }
        $process = [System.Diagnostics.Process]::new()
        $process.StartInfo = $startInfo
        if (-not $process.Start()) { throw 'Windows PowerShell 5.1 launcher could not be started.' }
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(120000)) { $process.Kill(); throw 'Windows PowerShell 5.1 launcher timed out.' }
        $process.WaitForExit()
        [pscustomobject]@{ ExitCode=$process.ExitCode; StdOut=$stdoutTask.GetAwaiter().GetResult(); StdErr=$stderrTask.GetAwaiter().GetResult() }
    }
    finally { if ($null -ne $process) { $process.Dispose() }; Remove-Item -LiteralPath $launcherPath -Force -ErrorAction SilentlyContinue }
}

function Test-O46JournalRootEntryExists {
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [switch] $AllowRecordedServiceSid
    )

    # The Journal root intentionally grants access only to SYSTEM and the API
    # service SID. Directory.Exists maps access denied to false for the
    # interactive administrator. Use the product helper's bounded
    # SeBackupPrivilege read path instead.
    $fullPath = [System.IO.Path]::GetFullPath($Path)
    $installationLeaf = Split-Path -Path $fullPath -Leaf
    if ($installationLeaf -in @('committed', 'prepared')) {
        # Resolve either child to its common InstallationId root. The helper
        # validates the root plus both inherited child ACLs in one safe probe.
        $fullPath = Split-Path -Path $fullPath -Parent
        $installationLeaf = Split-Path -Path $fullPath -Leaf
    }
    if ($installationLeaf -notmatch '^[0-9a-fA-F]{32}$') {
        throw 'The Journal verification path does not resolve to a canonical UUIDv7 InstallationId root.'
    }

    $installationId = [Guid]::ParseExact($installationLeaf, 'N')
    $confirmation = 'CREATE O46 JOURNAL DIRECTORY ON ' + $env:COMPUTERNAME +
        ' FOR ' + $installationId.ToString('D')

    # Inno Uninstall removes the installed helper together with Program Files.
    # After uninstall, use the same verified repository source as a read-only
    # probe; never copy it back into the customer's application directory.
    $journalProbeScript = $o46JournalDirectoryTool
    if (-not (Test-Path -LiteralPath $journalProbeScript -PathType Leaf)) {
        $journalProbeScript = Join-Path $PSScriptRoot '..\installer\Initialize-MDGsmO46JournalDirectory.ps1'
    }
    if (-not (Test-Path -LiteralPath $journalProbeScript -PathType Leaf)) {
        return $false
    }

    # Prefer the live Service SID whenever MDGsmApi is registered: the helper
    # itself verifies LocalService + UNRESTRICTED and resolves the service SID
    # from SCM. A log-derived SID is only a fallback after the API uninstall
    # has deliberately removed that registration.
    $probeParameters = @{
        InstallationId = $installationId.ToString('D')
        OperatorConfirmsDesignatedHost = $true
        TypedHostConfirmation = $confirmation
        Confirm = $false
        WhatIf = $true
    }
    $liveService = Get-CimInstance -ClassName Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
    if ($null -eq $liveService) {
        if (-not $AllowRecordedServiceSid) {
            return $false
        }

        $setupEvidencePath = Join-Path $env:TEMP 'MD-Gsm-ApiServiceSetup.log'
        if (-not (Test-Path -LiteralPath $setupEvidencePath -PathType Leaf)) {
            throw 'The post-uninstall Journal probe has no successful Central Setup evidence log.'
        }
        $setupEvidenceText = Get-Content -LiteralPath $setupEvidencePath -Raw
        $serviceSidMatches = [regex]::Matches(
            $setupEvidenceText,
            '(?m)^.*Central Setup Journal evidence: O46_SERVICE_SID=(S-1-5-80-(?:[0-9]+-){4}[0-9]+).*$')
        if ($serviceSidMatches.Count -ne 1) {
            throw 'The post-uninstall Journal probe could not identify exactly one previously attested MDGsmApi Service SID.'
        }
        $expectedServiceSid = [System.Security.Principal.SecurityIdentifier]::new(
            $serviceSidMatches[0].Groups[1].Value)
        $probeParameters.ExpectedServiceSid = $expectedServiceSid.Value
    }

    # WhatIf prevents creation or repair if the requested Journal is absent.
    # Existing state is fully read back and checked without changing any ACL.
    $probe = Invoke-WindowsPowerShell51Script -ScriptPath $journalProbeScript -ScriptParameters $probeParameters
    $output = @($probe.StdOut -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $outputText = $output -join [Environment]::NewLine

    $safeProbeDiagnostics = @($output | Where-Object {
        $_ -match '^(O46_JOURNAL_DIRECTORY=|O46_JOURNAL_STAGE=|O46_JOURNAL_ERROR_TYPE=|O46_JOURNAL_ROOT_CAUSE_TYPE=|O46_JOURNAL_ROOT_CAUSE_HRESULT=|O46_JOURNAL_WIN32_ERROR_CODE=|O46_JOURNAL_ERROR_ID=|O46_JOURNAL_ERROR_CATEGORY=|O46_JOURNAL_ERROR_REASON=|O46_JOURNAL_COMMAND=|O46_INSTALLATION_ID=|O46_SERVICE_SID=|O46_CNG_KEYS=|O46_TPM_NV=|O46_RUNTIME=|TARGET_SCRIPT_ERROR=|O46_LAUNCHER_ERROR_TYPE=|O46_LAUNCHER_HRESULT=)'
    })
    $stderrLineCount = @(([string]$probe.StdErr -split '\r?\n') | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }).Count
    if ([int]$probe.ExitCode -ne 0) {
        throw ('The read-only O-46 Journal probe failed. ExitCode=' + [string]$probe.ExitCode +
            '; SafeDiagnostics=' + ($safeProbeDiagnostics -join ' | ') +
            '; StderrLines=' + [string]$stderrLineCount)
    }
    # Validate stdout as individual exact marker records. Do not regex-match the
    # concatenated host output: PowerShell 5.1/.NET stdout normalization can
    # vary between Windows runners even when the marker record is present.
    $exactDirectoryMarkers = @($output | Where-Object {
        [string]::Equals([string]$_, 'O46_JOURNAL_DIRECTORY=ALREADY_EXACT', [System.StringComparison]::Ordinal)
    })
    if ($exactDirectoryMarkers.Count -ne 1) {
        throw ('The read-only O-46 Journal probe did not emit exactly one ALREADY_EXACT marker. ' +
            'SafeDiagnostics=' + ($safeProbeDiagnostics -join ' | '))
    }

    $requiredExactMarkers = @(
        ('O46_INSTALLATION_ID=' + $installationId.ToString('D'))
        'O46_CNG_KEYS=NOT_CREATED'
        'O46_TPM_NV=NOT_CREATED'
        'O46_RUNTIME=NOT_ACTIVATED'
    )
    foreach ($requiredMarker in $requiredExactMarkers) {
        $markerMatches = @($output | Where-Object {
            [string]::Equals([string]$_, $requiredMarker, [System.StringComparison]::Ordinal)
        })
        if ($markerMatches.Count -ne 1) {
            throw ('The read-only O-46 Journal probe did not emit exactly one required marker: ' +
                $requiredMarker + '; SafeDiagnostics=' + ($safeProbeDiagnostics -join ' | '))
        }
    }

    foreach ($descriptorName in @('ROOT', 'COMMITTED', 'PREPARED')) {
        $descriptorMarkers = @($output | Where-Object {
            $_ -match ('^O46_JOURNAL_' + $descriptorName + '_SECURITY_SHA256=[0-9a-f]{64}$')
        })
        if ($descriptorMarkers.Count -ne 1) {
            throw ('The read-only O-46 Journal probe did not return exactly one ' + $descriptorName + ' Owner+DACL fingerprint. ' +
                'SafeDiagnostics=' + ($safeProbeDiagnostics -join ' | '))
        }
    }
    return $true
}

$wrongHostResult = Invoke-WindowsPowerShell51Script -ScriptPath $o46DbaTool -ScriptParameters @{
    OperatorConfirmsDesignatedCentralHost = $true
    ExpectedSystemIdentifier = '0000000000'
    TypedHostConfirmation = $o46Confirmation
    Confirm = $false
}
$wrongHostOutput = @($wrongHostResult.StdOut -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
if ($wrongHostResult.ExitCode -eq 0 -or
    -not (($wrongHostOutput -join [Environment]::NewLine) -match 'O46_STAGE=READ_INSTALLER_STATE')) {
    throw ('The O-46 DBA initializer did not reject the mismatched PostgreSQL system identifier at the installer-state identity gate. ExitCode=' +
        [string]$wrongHostResult.ExitCode + '; SafeDiagnostics=' + ($wrongHostOutput -join ' | '))
}
$wrongConfirmationResult = Invoke-WindowsPowerShell51Script -ScriptPath $o46DbaTool -ScriptParameters @{
    OperatorConfirmsDesignatedCentralHost = $true
    ExpectedSystemIdentifier = [string]$initialClusterState.PostgreSqlSystemIdentifier
    TypedHostConfirmation = 'WRONG HOST CONFIRMATION PHRASE'
    Confirm = $false
}
$wrongConfirmationOutput = @($wrongConfirmationResult.StdOut -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
if ($wrongConfirmationResult.ExitCode -eq 0 -or
    -not (($wrongConfirmationOutput -join [Environment]::NewLine) -match 'O46_STAGE=READ_EXISTING_O46_AUTHORIZATION_STATE')) {
    throw ('The O-46 DBA initializer did not reject the incorrect typed target-host confirmation at the authorization-state gate. ExitCode=' +
        [string]$wrongConfirmationResult.ExitCode + '; SafeDiagnostics=' + ($wrongConfirmationOutput -join ' | '))
}
$o46DbaResult = Invoke-WindowsPowerShell51Script -ScriptPath $o46DbaTool -ScriptParameters @{
    OperatorConfirmsDesignatedCentralHost = $true
    ExpectedSystemIdentifier = [string]$initialClusterState.PostgreSqlSystemIdentifier
    TypedHostConfirmation = $o46Confirmation
    Confirm = $false
}
$o46DbaOutput = @($o46DbaResult.StdOut -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
$o46DbaExitCode = [int]$o46DbaResult.ExitCode
if ($o46DbaExitCode -ne 0 -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'O46_STATE=EXACT') -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'O46_CHANGE=APPLIED_BY_EXPLICIT_LOCAL_DBA_OPERATION') -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'MIGRATIONS_0010_0017=NOT_APPLIED')) {
    $safeO46Diagnostics = @($o46DbaOutput | ForEach-Object {
        $line = [string]$_
        if ($line -match '^(O46_SCRIPT_ENTRY=|O46_STATE=|O46_STAGE=|POSTGRESQL_SYSTEM_IDENTIFIER=|O46_CHANGE=|MIGRATIONS_0010_0017=|ROUTINES=|PRODUCT_RUNTIME=|O46_ERROR_TYPE=|O46_SQLSTATE=|O46_ERROR_CATEGORY=|O46_STDERR_LINES=|O46_STDERR_SHA256=|NOTE=)') { $line }
    })
    $stderrBytes = [System.Text.Encoding]::UTF8.GetBytes([string]$o46DbaResult.StdErr)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $stderrDigest = [System.BitConverter]::ToString($sha.ComputeHash($stderrBytes)).Replace('-', '').ToLowerInvariant() }
    finally { [System.Array]::Clear($stderrBytes, 0, $stderrBytes.Length); $sha.Dispose() }
    $stderrLineCount = @(([string]$o46DbaResult.StdErr -split '\r?\n') | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }).Count
    throw ('The explicit O-46 local DBA operation failed or returned an unexpected result in the disposable PostgreSQL cluster. ExitCode=' +
        [string]$o46DbaExitCode + '; SafeStdoutMarkers=' + ($safeO46Diagnostics -join ' | ') +
        '; StderrLines=' + [string]$stderrLineCount + '; StderrSha256=' + $stderrDigest)
}
Write-Host 'PASS: explicit O-46 DBA operation created only the two NOLOGIN roles, schema, USAGE and SET-only API membership in disposable PostgreSQL.'
Assert-DatabaseProvisioning 'after-o46-local-dba-operation'
$o46RepeatResult = Invoke-WindowsPowerShell51Script -ScriptPath $o46DbaTool -ScriptParameters @{
    OperatorConfirmsDesignatedCentralHost = $true
    ExpectedSystemIdentifier = [string]$initialClusterState.PostgreSqlSystemIdentifier
    TypedHostConfirmation = $o46Confirmation
    Confirm = $false
}
$o46RepeatOutput = @($o46RepeatResult.StdOut -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
$o46RepeatExitCode = [int]$o46RepeatResult.ExitCode
if ($o46RepeatExitCode -ne 0 -or -not (($o46RepeatOutput -join [Environment]::NewLine) -match 'O46_CHANGE=NO_OP_ALREADY_EXACT')) {
    $repeatSafeDiagnostics = @($o46RepeatOutput | ForEach-Object {
        $line = [string]$_
        if ($line -match '^O46_(STATE|CHANGE|STAGE|ERROR_TYPE|SQLSTATE|ERROR_CATEGORY)=[A-Za-z0-9_.:/+-]{1,128}$' -or
            $line -match '^MIGRATIONS_0010_0017=(NOT_APPLIED|APPLIED)$' -or
            $line -match '^ROUTINES=(NOT_CREATED|CREATED)$' -or
            $line -match '^PRODUCT_RUNTIME=(NOT_ACTIVATED|ACTIVATED)$') { $line }
    })
    throw ('The O-46 DBA initializer is not idempotent for an already-exact state. ExitCode=' +
        [string]$o46RepeatExitCode + '; SafeDiagnostics=' + ($repeatSafeDiagnostics -join ' | '))
}
Write-Host 'PASS: repeated O-46 DBA invocation performed no role, schema or ACL mutation.'

Write-Host '== Exercise the actual WPF Owner form through the live Pipe and PostgreSQL routines =='
if ($null -eq $script:initialWizardProcess) {
    throw 'The initial Central Setup did not retain the actual WPF Owner Wizard for the end-to-end claim test.'
}
$ownerWizardE2eScript = Join-Path $PSScriptRoot 'ci\Invoke-O46OwnerWizardE2E.ps1'
if (-not (Test-Path -LiteralPath $ownerWizardE2eScript -PathType Leaf)) {
    throw 'The CI-only O-46 WPF Owner end-to-end test script is missing.'
}
$e2eDatabaseStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
$e2eDatabaseAdminSecretPath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-admin.dpapi'
$e2ePsqlPath = Join-Path (Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18') 'bin\psql.exe'
$e2eSetupStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup\setup-state.json'
& $ownerWizardE2eScript -WizardProcessId $script:initialWizardProcess.Id -WizardExpectedUser $script:initialWizardUser -WizardExpectedSessionId $script:initialWizardSessionId -SetupStatePath $e2eSetupStatePath -DatabaseStatePath $e2eDatabaseStatePath -DatabaseAdminSecretPath $e2eDatabaseAdminSecretPath -PsqlPath $e2ePsqlPath -ApiServiceName $serviceName -OwnerCredentialProofPath $ownerCredentialProofPath
Assert-ServiceReady 'after-o46-owner-wizard-e2e'
$script:initialWizardProcess = $null
Write-Host 'PASS: Actual WPF form → authenticated Pipe → fixed PostgreSQL routines → immutable Owner binding → Central Setup OwnerBound receipt.'

Write-Host '== Exercise the explicit O-46 protected Journal directory preparer on a disposable InstallationId =='
if (-not (Test-Path -LiteralPath $o46JournalDirectoryTool -PathType Leaf)) {
    throw 'The packaged O-46 Journal directory preparer is missing from the installed application directory.'
}
$journalStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
$journalState = Get-Content -LiteralPath $journalStatePath -Raw | ConvertFrom-Json
$journalTestInstallationId = [Guid]::ParseExact([string]$journalState.InstallationId, 'D')
if ($journalTestInstallationId -ne [Guid]::ParseExact([string]$script:initialInstallationId, 'D')) {
    throw 'The integrated Journal regression did not receive the exact persisted InstallationId from the first Central Setup.'
}
$journalTestRoot = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\IdentityAccess\O46\Journal') $journalTestInstallationId.ToString('N')
if ([string]::IsNullOrWhiteSpace($initialSetupEvidence)) {
    throw 'The captured first-install Central Setup evidence log is empty.'
}
$requiredInitialJournalEvidence = @(
    'Central Setup Journal evidence: O46_JOURNAL_DIRECTORY=CREATED_AND_VERIFIED',
    ('Central Setup Journal evidence: O46_INSTALLATION_ID=' + $journalTestInstallationId.ToString('D')),
    'Central Setup Journal evidence: O46_CNG_KEYS=NOT_CREATED',
    'Central Setup Journal evidence: O46_TPM_NV=NOT_CREATED',
    'Central Setup Journal evidence: O46_RUNTIME=NOT_ACTIVATED'
)
foreach ($requiredEvidence in $requiredInitialJournalEvidence) {
    if (-not $initialSetupEvidence.Contains($requiredEvidence)) {
        throw ('The single Central Server Setup did not emit required Journal evidence: ' + $requiredEvidence)
    }
}
foreach ($descriptorName in @('ROOT', 'COMMITTED', 'PREPARED')) {
    if ($initialSetupEvidence -notmatch ('(?m)^.*Central Setup Journal evidence: O46_JOURNAL_' +
        $descriptorName + '_SECURITY_SHA256=[0-9a-f]{64}.*$')) {
        throw ('Central Server Setup did not record the exact protected Journal descriptor fingerprint: ' + $descriptorName)
    }
}
if (-not (Test-O46JournalRootEntryExists -Path $journalTestRoot)) {
    throw 'Central Server Setup completed without creating the protected Journal directory for its persisted InstallationId.'
}
foreach ($childName in @('committed', 'prepared')) {
    if (-not (Test-O46JournalRootEntryExists -Path (Join-Path $journalTestRoot $childName))) {
        throw ('Central Server Setup did not create the required protected Journal child directory: ' + $childName)
    }
}
$journalConfirmation = 'CREATE O46 JOURNAL DIRECTORY ON ' + $env:COMPUTERNAME +
    ' FOR ' + $journalTestInstallationId.ToString('D')
try {
    $wrongJournalResult = Invoke-WindowsPowerShell51Script -ScriptPath $o46JournalDirectoryTool -ScriptParameters @{
        InstallationId = $journalTestInstallationId.ToString('D')
        OperatorConfirmsDesignatedHost = $true
        TypedHostConfirmation = 'WRONG JOURNAL HOST CONFIRMATION'
        Confirm = $false
    }
    if ($wrongJournalResult.ExitCode -eq 0 -or -not (Test-O46JournalRootEntryExists -Path $journalTestRoot)) {
        throw 'The O-46 Journal directory preparer accepted an incorrect host confirmation or removed the already-created persistent Journal.'
    }

    $journalParameters = @{
        InstallationId = $journalTestInstallationId.ToString('D')
        OperatorConfirmsDesignatedHost = $true
        TypedHostConfirmation = $journalConfirmation
        Confirm = $false
    }
    $journalDirectoryResult = Invoke-WindowsPowerShell51Script -ScriptPath $o46JournalDirectoryTool -ScriptParameters $journalParameters
    $journalDirectoryOutput = @($journalDirectoryResult.StdOut -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $journalDirectoryExit = [int]$journalDirectoryResult.ExitCode
    if ($journalDirectoryExit -ne 0 -or
        -not (($journalDirectoryOutput -join [Environment]::NewLine) -match 'O46_JOURNAL_DIRECTORY=ALREADY_EXACT')) {
        $safeJournalOutput = @($journalDirectoryOutput | ForEach-Object {
            $line = [string]$_
            if ($line -match '^(O46_JOURNAL_DIRECTORY=|O46_INSTALLATION_ID=|O46_SERVICE_SID=|O46_CNG_KEYS=|O46_TPM_NV=|O46_RUNTIME=|O46_JOURNAL_ERROR_TYPE=|O46_JOURNAL_ERROR_MESSAGE=|O46_JOURNAL_STAGE=|O46_JOURNAL_ROOT_CAUSE_TYPE=|O46_JOURNAL_ROOT_CAUSE_HRESULT=|O46_JOURNAL_WIN32_ERROR_CODE=|O46_JOURNAL_ERROR_ID=|O46_JOURNAL_ERROR_CATEGORY=|O46_JOURNAL_ERROR_REASON=|O46_JOURNAL_COMMAND=|TARGET_SCRIPT_ERROR=|O46_LAUNCHER_ERROR_TYPE=|O46_LAUNCHER_HRESULT=)') { $line }
        })
        $journalStderrLines = @(([string]$journalDirectoryResult.StdErr -split '\r?\n') | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }).Count
        throw ('The O-46 Journal directory preparer failed in disposable Windows CI. ExitCode=' +
            [string]$journalDirectoryExit + '; SafeDiagnostics=' + ($safeJournalOutput -join ' | ') +
            '; StderrLines=' + [string]$journalStderrLines)
    }

    $journalSuccessText = $journalDirectoryOutput -join [Environment]::NewLine
    if ($journalSuccessText -notmatch ('O46_INSTALLATION_ID=' + [regex]::Escape($journalTestInstallationId.ToString('D'))) -or
        $journalSuccessText -notmatch 'O46_CNG_KEYS=NOT_CREATED' -or
        $journalSuccessText -notmatch 'O46_TPM_NV=NOT_CREATED' -or
        $journalSuccessText -notmatch 'O46_RUNTIME=NOT_ACTIVATED') {
        throw 'Integrated Journal verification did not bind the persistent InstallationId or preserve the CNG/TPM/Runtime fail-closed boundary.'
    }

    # Each successful run returns SHA-256 fingerprints of the complete
    # self-relative Owner+DACL descriptor read from the same native directory
    # handle. The second invocation must be byte-for-byte identical for root
    # and both children; success alone is not an idempotency proof.
    $journalDescriptorHashes = @{}
    foreach ($descriptorName in @('ROOT', 'COMMITTED', 'PREPARED')) {
        $descriptorLines = @($journalDirectoryOutput | Where-Object {
            $_ -match ('^O46_JOURNAL_' + $descriptorName + '_SECURITY_SHA256=[0-9a-f]{64}$')
        })
        if ($descriptorLines.Count -ne 1) {
            throw ('The initial O-46 Journal verification did not emit exactly one valid ' +
                $descriptorName + ' security descriptor fingerprint.')
        }
        $journalDescriptorHashes[$descriptorName] = ($descriptorLines[0] -split '=', 2)[1]
    }

    $repeatJournalResult = Invoke-WindowsPowerShell51Script -ScriptPath $o46JournalDirectoryTool -ScriptParameters $journalParameters
    $repeatJournalOutput = @($repeatJournalResult.StdOut -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($repeatJournalResult.ExitCode -ne 0 -or
        -not (($repeatJournalOutput -join [Environment]::NewLine) -match 'O46_JOURNAL_DIRECTORY=ALREADY_EXACT')) {
        $safeRepeatJournalOutput = @($repeatJournalOutput | ForEach-Object {
            $line = [string]$_
            if ($line -match '^(O46_JOURNAL_DIRECTORY=|O46_INSTALLATION_ID=|O46_SERVICE_SID=|O46_JOURNAL_ERROR_TYPE=|O46_JOURNAL_STAGE=|O46_JOURNAL_ROOT_CAUSE_TYPE=|O46_JOURNAL_ROOT_CAUSE_HRESULT=|O46_JOURNAL_WIN32_ERROR_CODE=|O46_JOURNAL_ERROR_ID=|O46_JOURNAL_ERROR_CATEGORY=|O46_JOURNAL_ERROR_REASON=|TARGET_SCRIPT_ERROR=|O46_LAUNCHER_ERROR_TYPE=|O46_LAUNCHER_HRESULT=)') { $line }
        })
        $repeatJournalStderrLines = @(([string]$repeatJournalResult.StdErr -split '\\r?\\n') | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }).Count
        throw ('The O-46 Journal directory preparer did not verify an already-exact directory without repair. ExitCode=' +
            [string]$repeatJournalResult.ExitCode + '; SafeDiagnostics=' + ($safeRepeatJournalOutput -join ' | ') +
            '; StderrLines=' + [string]$repeatJournalStderrLines)
    }

    $repeatDescriptorHashes = @{}
    foreach ($descriptorName in @('ROOT', 'COMMITTED', 'PREPARED')) {
        $descriptorLines = @($repeatJournalOutput | Where-Object {
            $_ -match ('^O46_JOURNAL_' + $descriptorName + '_SECURITY_SHA256=[0-9a-f]{64}$')
        })
        if ($descriptorLines.Count -ne 1) {
            throw ('The repeat O-46 Journal verification did not emit exactly one valid ' +
                $descriptorName + ' security descriptor fingerprint.')
        }
        $repeatDescriptorHashes[$descriptorName] = ($descriptorLines[0] -split '=', 2)[1]
        if ($repeatDescriptorHashes[$descriptorName] -cne $journalDescriptorHashes[$descriptorName]) {
            throw ('The supposedly read-only O-46 Journal repeat invocation changed the byte-for-byte ' +
                $descriptorName + ' Owner+DACL security descriptor.')
        }
    }

    Write-Host 'PASS: explicit O-46 Journal directory preparer enforced typed confirmation, exact Service/SYSTEM DACL, inherited committed/prepared ACLs and idempotent read-only revalidation.'
}
finally {
    # This Journal belongs to the persistent InstallationId and must survive
    # test completion, Repair, uninstall and reinstall. Never take ownership,
    # broaden its ACL or delete it as part of CI cleanup.
    if (-not (Test-O46JournalRootEntryExists -Path $journalTestRoot)) {
        throw 'The persistent O-46 Journal directory disappeared during read-only verification.'
    }
}

Write-Host '== Verify Production refuses to start without HTTPS network configuration ==' 
Assert-ProductionRequiresHttpsConfiguration

$centralDesktopSettings = Get-Content -LiteralPath (Join-Path $installDirectory 'appsettings.json') -Raw | ConvertFrom-Json
$initialNetwork = (Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15).Network
if ($centralDesktopSettings.Api.BaseUrl -ne [string]$initialNetwork.ApiBaseUrl -or
    $centralDesktopSettings.Api.BaseUrl -notlike 'https://*:5081/*') {
    throw 'The central Desktop shell did not receive the exact verified HTTPS API endpoint.'
}
Write-Host 'PASS: central Desktop shell and API service use the same verified HTTPS endpoint.'

Write-Host '== Verify setup-completion LAN gate and immediate LocalSystem re-evaluation =='
Invoke-SetupCompletionNetworkActivationTest

Write-Host '== Verify automatic client discovery, CA trust and client-only installation =='
Invoke-ClientOnlyInstallerTest
Assert-ServiceReady 'after-client-install'
Write-Host '== Prove Public-profile fail-closed behavior and Private-profile recovery =='
Invoke-PublicNetworkFallbackTest
Restore-TestSetupLifecycleState
# Restoring the genuine OwnerBound-only state triggers asynchronous SYSTEM network
# reconciliation and an API restart. Do not snapshot installer service state while
# that restart is still in flight: prove stable loopback HTTPS/readiness first.
Assert-ServiceReady 'owner-bound-only-network-restored'
$unexpectedKeyRead = $false
$keyBytes = $null
try {
    $keyBytes = [System.IO.File]::ReadAllBytes($keyFile)
    $unexpectedKeyRead = $true
}
catch [System.UnauthorizedAccessException] {
    # Expected: the test identity is not NT SERVICE\MDGsmApi or LocalSystem.
}
finally {
    if ($null -ne $keyBytes) {
        [System.Array]::Clear($keyBytes, 0, $keyBytes.Length)
    }
}
if ($unexpectedKeyRead) {
    throw 'The non-service installer/test identity can read the protected Persons key file.'
}

Write-Host '== Verify explicit Prepare/Restore preserves the prior Running state =='
Invoke-ServiceSetupPhase 'Prepare'
$preparedService = Get-CimInstance Win32_Service -Filter "Name='$serviceName'"
if ($null -eq $preparedService -or $preparedService.State -ne 'Stopped') {
    throw 'Prepare did not stop the running service before file replacement.'
}
Invoke-ServiceSetupPhase 'Restore'
Assert-ServiceReady 'rollback-restored-running'

Write-Host '== Verify explicit Prepare/Restore preserves a deliberately Stopped service =='
$scExe = Join-Path $env:windir 'System32\sc.exe'
& $scExe stop $serviceName | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Could not stop MDGsmApi for the stopped-state rollback test.' }
$stopDeadline = (Get-Date).AddSeconds(30)
do {
    Start-Sleep -Milliseconds 500
    $stoppedService = Get-CimInstance Win32_Service -Filter "Name='$serviceName'"
} while ($stoppedService.State -ne 'Stopped' -and (Get-Date) -lt $stopDeadline)
if ($stoppedService.State -ne 'Stopped') { throw 'MDGsmApi did not stop for the stopped-state rollback test.' }
Invoke-ServiceSetupPhase 'Prepare'
Invoke-ServiceSetupPhase 'Restore'
$restoredService = Get-CimInstance Win32_Service -Filter "Name='$serviceName'"
if ($null -eq $restoredService -or $restoredService.State -ne 'Stopped') {
    throw 'Rollback did not preserve the pre-install Stopped service state.'
}
& $scExe start $serviceName | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Could not restart MDGsmApi after the stopped-state rollback test.' }
Assert-ServiceReady 'rollback-restored-stopped'

Write-Host '== Repair by rerunning the actual system-wide installer =='
$durableSetupStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup\setup-state.json'
if (-not (Test-Path -LiteralPath $durableSetupStatePath -PathType Leaf)) {
    throw 'The installer-owned durable Setup lifecycle file is missing before Repair.'
}
$setupStateBeforeRepairHash = (Get-FileHash -LiteralPath $durableSetupStatePath -Algorithm SHA256).Hash
$setupStateBeforeRepair = Get-Content -LiteralPath $durableSetupStatePath -Raw | ConvertFrom-Json
if ([string]$setupStateBeforeRepair.InstallationId -cne [string]$script:initialInstallationId) {
    throw 'The durable Setup lifecycle is not bound to the persistent InstallationId before Repair.'
}
Invoke-SystemInstaller 'repair'
Assert-ServiceReady 'repair'
Assert-KeyProvisionedMarker 'repair'
Assert-DatabaseProvisioning 'repair'
if (-not (Test-Path -LiteralPath $durableSetupStatePath -PathType Leaf) -or
    (Get-FileHash -LiteralPath $durableSetupStatePath -Algorithm SHA256).Hash -cne $setupStateBeforeRepairHash) {
    throw 'Installer Repair removed, reset or rewrote the durable Setup lifecycle state.'
}

Write-Host '== Uninstall and verify all persistent server state is preserved =='
Invoke-SystemUninstaller 'first-uninstall'
Assert-KeyProvisionedMarker 'first-uninstall'
if (-not (Test-Path -LiteralPath $durableSetupStatePath -PathType Leaf) -or
    (Get-FileHash -LiteralPath $durableSetupStatePath -Algorithm SHA256).Hash -cne $setupStateBeforeRepairHash) {
    throw 'API uninstall removed or changed the durable Setup lifecycle state.'
}
$journalRootAfterUninstall = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\IdentityAccess\O46\Journal') ([Guid]::ParseExact([string]$script:initialInstallationId, 'D').ToString('N'))
if (-not (Test-O46JournalRootEntryExists -Path $journalRootAfterUninstall -AllowRecordedServiceSid)) {
    throw 'API uninstall removed the protected O-46 Journal bound to the persistent InstallationId.'
}
$stateAfterUninstall = Get-Content -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json') -Raw | ConvertFrom-Json
if ([string]$stateAfterUninstall.InstallationId -cne [string]$script:initialInstallationId) {
    throw 'API uninstall changed the persistent InstallationId.'
}
$pgServiceAfterUninstall = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
$connectionFileAfterUninstall = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
$migrationCredentialAfterUninstall = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Migration\migration-login.dpapi'
if ($null -eq $pgServiceAfterUninstall -or $pgServiceAfterUninstall.Status -ne 'Running' -or
    -not (Test-Path -LiteralPath $connectionFileAfterUninstall -PathType Leaf) -or
    (Get-FileHash -LiteralPath $connectionFileAfterUninstall -Algorithm SHA256).Hash -ne $script:initialRuntimeConnectionHash -or
    -not (Test-Path -LiteralPath $migrationCredentialAfterUninstall -PathType Leaf) -or
    (Get-FileHash -LiteralPath $migrationCredentialAfterUninstall -Algorithm SHA256).Hash -ne $script:initialMigrationCredentialHash) {
    throw 'API uninstall removed or changed the central PostgreSQL cluster or protected runtime credential.'
}

Write-Host '== Reinstall after uninstall to prove the existing DPAPI key was preserved =='
# If the key file was deleted, Install-MDGsmApiService.ps1 sees the existing
# directory and fails closed instead of silently provisioning a replacement.
Invoke-SystemInstaller 'post-uninstall-reinstall'
Assert-ServiceReady 'post-uninstall-reinstall'
Assert-KeyProvisionedMarker 'post-uninstall-reinstall'
Assert-DatabaseProvisioning 'post-uninstall-reinstall'
if (-not (Test-Path -LiteralPath $durableSetupStatePath -PathType Leaf) -or
    (Get-FileHash -LiteralPath $durableSetupStatePath -Algorithm SHA256).Hash -cne $setupStateBeforeRepairHash) {
    throw 'Post-uninstall reinstall removed or reset the durable Setup lifecycle state.'
}
if (-not (Test-O46JournalRootEntryExists -Path $journalRootAfterUninstall)) {
    throw 'Post-uninstall Central Setup did not preserve and re-verify the existing O-46 Journal.'
}
$setupLogAfterReinstall = Join-Path $env:TEMP 'MD-Gsm-ApiServiceSetup.log'
if (-not (Test-Path -LiteralPath $setupLogAfterReinstall -PathType Leaf) -or
    -not (Get-Content -LiteralPath $setupLogAfterReinstall -Raw).Contains('Existing DPAPI key-provisioned marker found; one-time provisioning skipped.') -or
    -not (Get-Content -LiteralPath $setupLogAfterReinstall -Raw).Contains('O46_JOURNAL_DIRECTORY=ALREADY_EXACT')) {
    throw 'Reinstall did not prove preservation of the existing protected Persons key and exact O-46 Journal without reprovisioning.'
}

$setupCompletionE2eScript = Join-Path $PSScriptRoot 'ci\Invoke-O46SetupCompletionE2E.ps1'
if (-not (Test-Path -LiteralPath $setupCompletionE2eScript -PathType Leaf)) {
    throw 'The real Setup completion-to-Login E2E script is missing.'
}
$completionDesktopPath = Join-Path $installDirectory 'MDGsm.Desktop.exe'
$completionSetupStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup\setup-state.json'
$completionDatabaseStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
$completionAdminSecretPath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-admin.dpapi'
$completionPsqlPath = Join-Path (Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18') 'bin\psql.exe'
$completionExpectedUser = [string]$script:initialWizardUser
$completionExpectedSessionId = [int]$script:initialWizardSessionId
if ([string]::IsNullOrWhiteSpace($completionExpectedUser) -or $completionExpectedSessionId -lt 1) {
    throw 'The original interactive WPF Setup identity/session was not retained for continuation E2E.'
}

Write-Host '== Complete the genuine OwnerBound setup through the real WPF Wizard and verify PostgreSQL receipts =='
& $setupCompletionE2eScript -Mode Complete -DesktopPath $completionDesktopPath -SetupStatePath $completionSetupStatePath -DatabaseStatePath $completionDatabaseStatePath -DatabaseAdminSecretPath $completionAdminSecretPath -PsqlPath $completionPsqlPath -ExpectedUser $completionExpectedUser -ExpectedSessionId $completionExpectedSessionId -OwnerCredentialProofPath $ownerCredentialProofPath
$setupCompletedStateHash = (Get-FileHash -LiteralPath $completionSetupStatePath -Algorithm SHA256).Hash

Write-Host '== Verify Completed remains terminal after actual installer Repair =='
Invoke-SystemInstaller 'repair-after-completed'
Assert-ServiceReady 'repair-after-completed'
Assert-KeyProvisionedMarker 'repair-after-completed'
Assert-DatabaseProvisioning 'repair-after-completed'
if ((Get-FileHash -LiteralPath $completionSetupStatePath -Algorithm SHA256).Hash -cne $setupCompletedStateHash) {
    throw 'Installer Repair rewrote the terminal Completed Setup lifecycle.'
}
& $setupCompletionE2eScript -Mode LoginOnly -DesktopPath $completionDesktopPath -SetupStatePath $completionSetupStatePath -DatabaseStatePath $completionDatabaseStatePath -DatabaseAdminSecretPath $completionAdminSecretPath -PsqlPath $completionPsqlPath -ExpectedUser $completionExpectedUser -ExpectedSessionId $completionExpectedSessionId -OwnerCredentialProofPath $ownerCredentialProofPath

Write-Host '== Verify Completed lifecycle survives uninstall and reinstall without Wizard re-entry =='
Invoke-SystemUninstaller 'completed-state-uninstall'
if (-not (Test-Path -LiteralPath $completionSetupStatePath -PathType Leaf) -or
    (Get-FileHash -LiteralPath $completionSetupStatePath -Algorithm SHA256).Hash -cne $setupCompletedStateHash) {
    throw 'Uninstall removed or modified the terminal Completed Setup lifecycle.'
}
Invoke-SystemInstaller 'completed-state-reinstall'
Assert-ServiceReady 'completed-state-reinstall'
Assert-KeyProvisionedMarker 'completed-state-reinstall'
Assert-DatabaseProvisioning 'completed-state-reinstall'
if ((Get-FileHash -LiteralPath $completionSetupStatePath -Algorithm SHA256).Hash -cne $setupCompletedStateHash) {
    throw 'Reinstall removed, reset or rewrote the terminal Completed Setup lifecycle.'
}
& $setupCompletionE2eScript -Mode LoginOnly -DesktopPath $completionDesktopPath -SetupStatePath $completionSetupStatePath -DatabaseStatePath $completionDatabaseStatePath -DatabaseAdminSecretPath $completionAdminSecretPath -PsqlPath $completionPsqlPath -ExpectedUser $completionExpectedUser -ExpectedSessionId $completionExpectedSessionId -OwnerCredentialProofPath $ownerCredentialProofPath
Write-Host 'PASS: Completed Setup stayed terminal through Desktop restart, installer Repair, uninstall and reinstall; all subsequent launches opened Login directly.'
if (Test-Path -LiteralPath $ownerCredentialProofPath) {
    Remove-Item -LiteralPath $ownerCredentialProofPath -Force -ErrorAction Stop
}
Write-Host 'PASS: CurrentUser-DPAPI Owner Login proof removed after initial, restart, repair and reinstall authentication checks.'

Write-Host '== Final cleanup of the disposable Windows runner =='
Invoke-SystemUninstaller 'final-cleanup'
foreach ($originalProfile in $script:originalNetworkCategories) {
    Set-NetConnectionProfile -InterfaceIndex $originalProfile.InterfaceIndex -NetworkCategory $originalProfile.NetworkCategory -ErrorAction SilentlyContinue
}
Write-Host 'PASS: Program Files install, service-token owner/DACL/DPAPI validation, scoped HTTPS and certificate trust, concurrent clients, HTTP downgrade rejection, no PostgreSQL network exposure, Running and Stopped rollback restoration, repair, uninstall marker preservation, and post-uninstall reinstall without reprovisioning.'
 -or
            [string]::IsNullOrWhiteSpace([string]$network.ApiBaseUrl)) {
            throw 'The installed API network configuration does not prove a selected HTTPS listener, leaf certificate and pinned root CA.'
        }

        $rootSigningCertificate = Get-Item -LiteralPath ("Cert:\LocalMachine\My\" + [string]$network.RootCaThumbprint) -ErrorAction Stop
        if (-not $rootSigningCertificate.HasPrivateKey) {
            throw 'The pinned MD-Gsm root signing certificate is not retained in LocalMachine My.'
        }
        $rootTrustMatches = @(Get-ChildItem -Path Cert:\LocalMachine\Root |
            Where-Object { $_.Thumbprint -eq [string]$network.RootCaThumbprint })
        if ($rootTrustMatches.Count -ne 1 -or $rootTrustMatches[0].HasPrivateKey) {
            throw 'LocalMachine Root must contain exactly one public-only copy of the pinned MD-Gsm root CA.'
        }
        $leafCertificate = Get-Item -LiteralPath ("Cert:\LocalMachine\My\" + [string]$network.CertificateThumbprint) -ErrorAction Stop
        if (-not $leafCertificate.HasPrivateKey -or $leafCertificate.Issuer -ne $rootSigningCertificate.Subject) {
            throw 'The configured API TLS leaf certificate is not held in LocalMachine My or is not issued by the pinned MD-Gsm CA.'
        }

        $apiUri = [Uri]$network.ApiBaseUrl
        if ($apiUri.Scheme -ne 'https' -or $apiUri.Port -ne 5081) {
            throw 'The central API base URL is not HTTPS on the approved port 5081.'
        }
        $healthUri = [Uri]::new($apiUri, 'health/live').AbsoluteUri
        $response = Invoke-WebRequest -UseBasicParsing -Uri $healthUri -TimeoutSec 8
        if ($response.StatusCode -ne 200) {
            throw "MDGsmApi liveness returned HTTP $($response.StatusCode)."
        }
        $payload = $response.Content | ConvertFrom-Json
        if ($payload.product -ne 'MD-Gsm' -or $payload.status -ne 'alive' -or
            $payload.scope -ne 'process-liveness-only') {
            throw 'The liveness endpoint did not return the expected MD-Gsm process identity payload.'
        }

        $systemUri = [Uri]::new($apiUri, '/api/v1/system/info').AbsoluteUri
        $systemResponse = Invoke-WebRequest -UseBasicParsing -Uri $systemUri -TimeoutSec 8
        if ($systemResponse.StatusCode -ne 200) {
            throw "The independent system-info route returned HTTP $($systemResponse.StatusCode)."
        }
        $systemPayload = $systemResponse.Content | ConvertFrom-Json
        if ($systemPayload.data.product -ne 'MD-Gsm') {
            throw 'The independent system-info route did not identify MD-Gsm.'
        }

        $readyUri = [Uri]::new($apiUri, 'health/ready').AbsoluteUri
        $readyResponse = Invoke-WebRequest -UseBasicParsing -Uri $readyUri -TimeoutSec 10
        if ($readyResponse.StatusCode -ne 200) {
            throw "The API readiness endpoint returned HTTP $($readyResponse.StatusCode); the installer must not report success without PostgreSQL."
        }
        $readyPayload = $readyResponse.Content | ConvertFrom-Json
        if ($readyPayload.status -ne 'ready' -or $readyPayload.dependency -ne 'postgresql' -or
            $readyPayload.identity -ne 'verified' -or $readyPayload.serverMajor -ne 18) {
            throw 'The API readiness response did not prove PostgreSQL 18 runtime identity.'
        }

        # Two independent PowerShell client processes issue requests at the same
        # time. This proves the central HTTPS listener accepts concurrent clients.
        $parallelJobs = @(
            Start-Job -ScriptBlock {
                param($Target)
                (Invoke-WebRequest -UseBasicParsing -Uri $Target -TimeoutSec 12).StatusCode
            } -ArgumentList $healthUri
            Start-Job -ScriptBlock {
                param($Target)
                (Invoke-WebRequest -UseBasicParsing -Uri $Target -TimeoutSec 12).StatusCode
            } -ArgumentList $healthUri
        )
        try {
            $null = Wait-Job -Job $parallelJobs -Timeout 20
            if (@($parallelJobs | Where-Object { $_.State -ne 'Completed' }).Count -gt 0) {
                throw 'Two concurrent HTTPS clients did not both complete within 20 seconds.'
            }
            $parallelStatuses = @($parallelJobs | Receive-Job -ErrorAction Stop)
            if ($parallelStatuses.Count -ne 2 -or @($parallelStatuses | Where-Object { [int]$_ -ne 200 }).Count -gt 0) {
                throw 'The two concurrent HTTPS clients did not both receive HTTP 200.'
            }
        } finally {
            $parallelJobs | Remove-Job -Force -ErrorAction SilentlyContinue
        }

        $listeners = @(Get-NetTCPConnection -LocalPort ([int]$network.Port) -State Listen -ErrorAction Stop)
        if (-not ($listeners.OwningProcess -contains [uint32]$service.ProcessId)) {
            throw "HTTPS port $($network.Port) is not owned by the registered MDGsmApi service process (service PID $($service.ProcessId))."
        }
        if (-not ($listeners.LocalAddress -contains [string]$network.BindAddress)) {
            throw 'The HTTPS listener is not bound to the exact address selected from Windows network configuration.'
        }

        $legacyHttpListeners = @(Get-NetTCPConnection -LocalPort 5080 -State Listen -ErrorAction SilentlyContinue)
        if ($legacyHttpListeners.Count -gt 0) {
            throw 'The legacy HTTP API listener on port 5080 is still active; an HTTP downgrade path remains.'
        }

        $firewallRules = @(Get-NetFirewallRule -PolicyStore ActiveStore -Name 'MDGsmApiHttps5081' -ErrorAction SilentlyContinue)
        $firewallRule = if ($firewallRules.Count -eq 1) { $firewallRules[0] } else { $null }
        if ([bool]$network.RemoteAccessEnabled) {
            if ($null -eq $firewallRule) {
                $relatedRules = @(Get-NetFirewallRule -ErrorAction SilentlyContinue |
                    Where-Object { $_.Name -match 'MDGsm|MD-Gsm' -or $_.DisplayName -match 'MD-Gsm|MDGsm' } |
                    Select-Object -First 12 Name, DisplayName, Enabled, Direction, Action, Profile)
                $relatedSummary = ($relatedRules | ConvertTo-Json -Depth 4 -Compress)
                throw ('Remote HTTPS is configured but the exact MDGsmApiHttps5081 firewall rule is missing. ' +
                    'BindAddress=' + [string]$network.BindAddress +
                    '; NetworkCidr=' + [string]$network.NetworkCidr +
                    '; InterfaceAlias=' + [string]$network.InterfaceAlias +
                    '; WindowsProfile=' + [string]$network.WindowsProfile +
                    '; RelatedRules=' + $relatedSummary)
            }
            if ($firewallRule.Enabled -ne 'True' -or
                $firewallRule.Direction -ne 'Inbound' -or
                $firewallRule.Action -ne 'Allow' -or
                [string]$firewallRule.Profile -ne [string]$network.WindowsProfile) {
                throw ('The effective MDGsmApiHttps5081 firewall rule does not match the enabled inbound Allow profile. ' +
                    'Enabled=' + [string]$firewallRule.Enabled +
                    '; Direction=' + [string]$firewallRule.Direction +
                    '; Action=' + [string]$firewallRule.Action +
                    '; Profile=' + [string]$firewallRule.Profile +
                    '; ExpectedProfile=' + [string]$network.WindowsProfile)
            }
            if ($network.BindAddress -in @('127.0.0.1', '::1') -or
                [string]::IsNullOrWhiteSpace([string]$network.NetworkCidr)) {
                throw ('Remote HTTPS is enabled without a usable private bind address and CIDR. ' +
                    'BindAddress=' + [string]$network.BindAddress +
                    '; NetworkCidr=' + [string]$network.NetworkCidr)
            }
            $addressFilter = @()
            $addressFilterError = $null
            $addressFilterDeadline = [DateTime]::UtcNow.AddSeconds(8)
            do {
                try {
                    $addressFilter = @($firewallRule | Get-NetFirewallAddressFilter -PolicyStore ActiveStore -ErrorAction Stop)
                    $addressFilterError = $null
                } catch {
                    $addressFilter = @()
                    $addressFilterError = $_.Exception.Message
                }

                if ($addressFilter.Count -eq 1) { break }
                if ([DateTime]::UtcNow -lt $addressFilterDeadline) {
                    Start-Sleep -Milliseconds 200
                }
            } while ([DateTime]::UtcNow -lt $addressFilterDeadline)

            if ($addressFilter.Count -ne 1) {
                throw ('The effective ActiveStore firewall rule did not expose exactly one associated address filter after bounded readback retry. ' +
                    'LastError=' + [string]$addressFilterError)
            }
            $actualLocalRaw = @($addressFilter | ForEach-Object { $_.LocalAddress } | ForEach-Object { [string]$_ })
            $actualRemoteRaw = @($addressFilter | ForEach-Object { $_.RemoteAddress } | ForEach-Object { [string]$_ })
            $expectedLocalCanonical = ConvertTo-CanonicalIpv4Network -AddressSpecification ([string]$network.BindAddress)
            $expectedRemoteCanonical = ConvertTo-CanonicalIpv4Network -AddressSpecification ([string]$network.NetworkCidr)
            try {
                $actualLocalCanonical = @($actualLocalRaw | ForEach-Object {
                    ConvertTo-CanonicalIpv4Network -AddressSpecification $_
                } | Sort-Object -Unique)
                $actualRemoteCanonical = @($actualRemoteRaw | ForEach-Object {
                    ConvertTo-CanonicalIpv4Network -AddressSpecification $_
                } | Sort-Object -Unique)
            } catch {
                throw ("The HTTPS firewall address filter could not be normalized safely. " +
                    "ExpectedLocal=$expectedLocalCanonical; ActualLocalRaw=$($actualLocalRaw -join ', '); " +
                    "ExpectedRemote=$expectedRemoteCanonical; ActualRemoteRaw=$($actualRemoteRaw -join ', '); " +
                    "Reason=$($_.Exception.Message)")
            }

            # Require exactly one local host and one remote subnet. A correct
            # entry accompanied by Any or another broader range must still fail.
            if ($actualLocalCanonical.Count -ne 1 -or
                $actualLocalCanonical[0] -ne $expectedLocalCanonical -or
                $actualRemoteCanonical.Count -ne 1 -or
                $actualRemoteCanonical[0] -ne $expectedRemoteCanonical) {
                throw ("The HTTPS firewall scope is not exact. " +
                    "ExpectedLocal=$expectedLocalCanonical; ActualLocalRaw=$($actualLocalRaw -join ', '); " +
                    "ActualLocalCanonical=$($actualLocalCanonical -join ', '); " +
                    "ExpectedRemote=$expectedRemoteCanonical; ActualRemoteRaw=$($actualRemoteRaw -join ', '); " +
                    "ActualRemoteCanonical=$($actualRemoteCanonical -join ', ').")
            }
            $interfaceFilter = @($firewallRule | Get-NetFirewallInterfaceFilter -PolicyStore ActiveStore -ErrorAction Stop)
            if (-not (@($interfaceFilter.InterfaceAlias) -contains [string]$network.InterfaceAlias)) {
                throw 'The HTTPS firewall rule is not restricted to the detected Windows network interface.'
            }
            $portFilter = @($firewallRule | Get-NetFirewallPortFilter -PolicyStore ActiveStore -ErrorAction Stop)
            if ($portFilter.Count -ne 1 -or [string]$portFilter[0].LocalPort -ne '5081' -or
                [string]$portFilter[0].Protocol -ne 'TCP') {
                throw 'The HTTPS firewall rule is not limited to exactly TCP 5081.'
            }
            $applicationFilter = @($firewallRule | Get-NetFirewallApplicationFilter -PolicyStore ActiveStore -ErrorAction Stop)
            $expectedApiPath = [System.IO.Path]::GetFullPath((Join-Path $installDirectory 'Api\MDGsm.Api.exe'))
            if ($applicationFilter.Count -ne 1 -or
                [string]::Compare([System.IO.Path]::GetFullPath([string]$applicationFilter[0].Program),
                    $expectedApiPath, [System.StringComparison]::OrdinalIgnoreCase) -ne 0) {
                throw 'The HTTPS firewall rule is not restricted to exactly the installed MD-Gsm API executable.'
            }
        } else {
            if ($null -ne $firewallRule -or $network.BindAddress -ne '127.0.0.1' -or
                -not [string]::IsNullOrWhiteSpace([string]$network.NetworkCidr)) {
                throw 'Loopback fallback unexpectedly exposed a network firewall rule or non-loopback binding.'
            }
        }
    } catch {
        $diagnostics = Get-ServiceFailureDiagnostics $Phase
        Write-Host ("SERVICE HTTPS DIAGNOSTICS after phase '$Phase':" + [Environment]::NewLine + $diagnostics)
        throw "MDGsmApi HTTPS/readiness failed after phase '$Phase': $($_.Exception.Message)"
    }
    Write-Host ("PASS: MDGsmApi is running as LocalService after phase '$Phase' with verified HTTPS, PostgreSQL readiness and two concurrent clients.")
}
function Assert-DatabaseProvisioning([string] $Phase) {
    $pgService = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
    if ($null -eq $pgService -or $pgService.Status -ne 'Running') {
        throw "Managed PostgreSQL 18 is not running after '$Phase'."
    }

    $pgRoot = Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18'
    $psql = Join-Path $pgRoot 'bin\psql.exe'
    $postgresServiceRecord = Get-CimInstance Win32_Service -Filter "Name='MDGsmPostgreSQL18'" -ErrorAction Stop
    $expectedPgCtl = [System.IO.Path]::GetFullPath((Join-Path $pgRoot 'bin\pg_ctl.exe'))
    $expectedPgData = [System.IO.Path]::GetFullPath((Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18\data'))
    if ($postgresServiceRecord.State -ne 'Running' -or
        -not [string]::Equals(([string]$postgresServiceRecord.StartName).Trim(), 'NT AUTHORITY\LocalService', [StringComparison]::OrdinalIgnoreCase) -or
        [string]$postgresServiceRecord.PathName -notmatch [regex]::Escape($expectedPgCtl) -or
        [string]$postgresServiceRecord.PathName -notmatch [regex]::Escape($expectedPgData)) {
        throw 'PostgreSQL service must run as LocalService from the exact product pg_ctl executable and data directory.'
    }
    $pgServiceSidOutput = & (Join-Path $env:windir 'System32\sc.exe') showsid 'MDGsmPostgreSQL18' 2>&1
    if ($LASTEXITCODE -ne 0) { throw 'Windows did not return the PostgreSQL service SID.' }
    $pgServiceSidMatch = [regex]::Match(($pgServiceSidOutput -join [Environment]::NewLine), 'S-1-5-80-(?:[0-9]+-){4}[0-9]+')
    $pgServiceSidType = & (Join-Path $env:windir 'System32\sc.exe') qsidtype 'MDGsmPostgreSQL18' 2>&1
    if (-not $pgServiceSidMatch.Success -or $LASTEXITCODE -ne 0 -or -not (($pgServiceSidType -join ' ') -match '(?i)UNRESTRICTED')) {
        throw 'PostgreSQL service must have its dedicated unrestricted service SID enabled.'
    }
    $statePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
    $adminSecretPath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-admin.dpapi'
    $connectionFile = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
    $migrationCredentialFile = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Migration\migration-login.dpapi'
    foreach ($required in @($psql, $statePath, $adminSecretPath, $connectionFile, $migrationCredentialFile, $o46DbaTool)) {
        if (-not (Test-Path -LiteralPath $required -PathType Leaf)) {
            throw "A required central database provisioning file is missing after '$Phase'."
        }
    }

    $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    if ($state.Status -ne 'ready' -or $state.PostgreSqlMajor -ne 18 -or
        [string]$state.PostgreSqlFullVersion -ne '18.7' -or
        [string]$state.ServiceStartName -ne 'NT AUTHORITY\LocalService' -or
        $state.DatabaseName -ne 'mdgsm' -or $state.RuntimeLogin -ne 'mdgsm_api_runtime' -or
        [string]::IsNullOrWhiteSpace([string]$state.PostgreSqlSystemIdentifier) -or
        [string]$state.PostgreSqlSystemIdentifier -notmatch '^\d{10,20}$' -or
        [string]::IsNullOrWhiteSpace([string]$state.InstallationId) -or
        [string]$state.InstallationId -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$' -or
        [int]$state.ApplicationMigrationCount -ne 41 -or
        [int]$state.ApplicationMigrationMaxVersion -ne 51 -or
        [string]::IsNullOrWhiteSpace([string]$state.ApplicationMigrationsVerifiedAtUtc)) {
        throw "The central PostgreSQL state does not record the approved ready identity, immutable cluster ID and UUIDv7 InstallationId after '$Phase'."
    }
    if ($null -eq $script:initialInstallationId) {
        $script:initialInstallationId = [string]$state.InstallationId
    }
    elseif ([string]$state.InstallationId -cne [string]$script:initialInstallationId) {
        throw "The stable InstallationId changed during '$Phase'; Repair/reinstall must preserve it."
    }
    # Hash the protected connection blob itself; never hash the uninitialized local variable.
    $connectionHash = (Get-FileHash -LiteralPath $connectionFile -Algorithm SHA256).Hash
    if ($null -eq $script:initialRuntimeConnectionHash) {
        $script:initialRuntimeConnectionHash = $connectionHash
    } elseif ($connectionHash -ne $script:initialRuntimeConnectionHash) {
        throw "The protected API database credential changed during '$Phase'; Repair/Reinstall must preserve it."
    }
    $migrationCredentialPath = $migrationCredentialFile
    if (-not (Test-Path -LiteralPath $migrationCredentialPath -PathType Leaf)) {
        throw "The protected migration LOGIN credential is missing after '$Phase'."
    }
    $migrationCredentialHash = (Get-FileHash -LiteralPath $migrationCredentialPath -Algorithm SHA256).Hash
    if ($null -eq $script:initialMigrationCredentialHash) {
        $script:initialMigrationCredentialHash = $migrationCredentialHash
    } elseif ($migrationCredentialHash -ne $script:initialMigrationCredentialHash) {
        throw "The protected migration LOGIN credential changed during '$Phase'; Repair/Reinstall must preserve it."
    }

    $adminBundle = (Unprotect-TestSecret $adminSecretPath) | ConvertFrom-Json
    $connectionString = Unprotect-TestSecret $connectionFile
    $migrationPassword = Unprotect-TestSecret $migrationCredentialFile
    if ($migrationPassword -notmatch '^[A-Za-z0-9_-]{40,80}$') { throw 'The protected Setup migration credential is malformed.' }
    $migrationCredentialHash = (Get-FileHash -LiteralPath $migrationCredentialFile -Algorithm SHA256).Hash
    if ($null -eq $script:initialMigrationCredentialHash) {
        $script:initialMigrationCredentialHash = $migrationCredentialHash
    } elseif ($migrationCredentialHash -ne $script:initialMigrationCredentialHash) {
        throw 'The protected migration LOGIN credential changed during Repair/reinstall.'
    }
    $pattern = '^Host=127\.0\.0\.1;Port=(\d{4,5});Database=mdgsm;Username=mdgsm_api_runtime;Password=([A-Za-z0-9_-]{40,80});Timeout=15;Command Timeout=30;Pooling=true$'
    if ($connectionString -notmatch $pattern -or [int]$Matches[1] -ne [int]$state.Port) {
        throw "The protected API connection secret does not match the expected local product identity after '$Phase'."
    }
    $runtimePassword = $Matches[2]
    $adminPassword = [string]$adminBundle.SuperuserPassword
    if ([string]::IsNullOrWhiteSpace($adminPassword)) { throw 'The protected PostgreSQL maintenance credential is invalid.' }

    $oldPassword = $env:PGPASSWORD
    try {
        $env:PGPASSWORD = $adminPassword
        $listen = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c 'SHOW listen_addresses;'
        if ($LASTEXITCODE -ne 0 -or "$listen".Trim() -ne '127.0.0.1') {
            throw 'PostgreSQL is not restricted to IPv4 loopback.'
        }
        $actualDataDirectory = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c 'SHOW data_directory;'
        if ($LASTEXITCODE -ne 0 -or [System.IO.Path]::GetFullPath(([string]$actualDataDirectory).Trim().Replace('/', '\')).TrimEnd('\') -ne [System.IO.Path]::GetFullPath((Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18\data')).TrimEnd('\')) {
            throw 'PostgreSQL is not using the exact product-owned data directory.'
        }
        $actualSystemIdentifier = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c 'SELECT system_identifier::text FROM pg_control_system();'
        if ($LASTEXITCODE -ne 0 -or "$actualSystemIdentifier".Trim() -cne [string]$state.PostgreSqlSystemIdentifier) {
            throw 'The live PostgreSQL system identifier does not match the immutable installer state marker.'
        }
        $role = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c "SELECT (rolcanlogin AND NOT rolsuper AND NOT rolcreatedb AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls AND rolinherit)::text FROM pg_roles WHERE rolname='mdgsm_api_runtime';"
        if ($LASTEXITCODE -ne 0 -or "$role".Trim() -ne 'true') {
            throw 'The API LOGIN does not have the required least-privilege role attributes.'
        }
        $membershipState = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c "SELECT CASE WHEN count(*)=1 AND count(*) FILTER (WHERE p.rolname='mdgsm_runtime' AND m.inherit_option AND NOT m.set_option AND NOT m.admin_option)=1 THEN 'base-only' WHEN count(*)=2 AND count(*) FILTER (WHERE p.rolname='mdgsm_runtime' AND m.inherit_option AND NOT m.set_option AND NOT m.admin_option)=1 AND count(*) FILTER (WHERE p.rolname='mdgsm_bootstrap_executor' AND NOT m.inherit_option AND m.set_option AND NOT m.admin_option)=1 THEN 'base-plus-o46' ELSE 'invalid' END FROM pg_catalog.pg_auth_members m JOIN pg_catalog.pg_roles p ON p.oid=m.roleid JOIN pg_catalog.pg_roles u ON u.oid=m.member WHERE u.rolname='mdgsm_api_runtime';"
        if ($LASTEXITCODE -ne 0 -or "$membershipState".Trim() -notin @('base-only','base-plus-o46')) {
            throw 'The API LOGIN role-membership graph must be either the base runtime edge only or the exact additional O-46 SET-only edge.'
        }
        $o46ExecutorExists = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c "SELECT EXISTS(SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')::text;"
        $o46FunctionOwnerExists = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c "SELECT EXISTS(SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner')::text;"
        $o46SchemaExists = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT EXISTS(SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap')::text;"
        if ($LASTEXITCODE -ne 0) { throw 'The O-46 read-only identity preflight query failed.' }
        $o46PresentCount = 0
        foreach ($o46PresenceValue in @([string]$o46ExecutorExists, [string]$o46FunctionOwnerExists, [string]$o46SchemaExists)) {
            if ($o46PresenceValue.Trim() -eq 'true') { $o46PresentCount++ }
        }
        if (($o46PresentCount -eq 0 -and $membershipState.Trim() -ne 'base-only') -or
            ($o46PresentCount -eq 3 -and $membershipState.Trim() -ne 'base-plus-o46') -or
            ($o46PresentCount -notin @(0,3))) {
            throw 'O-46 role/schema/membership state is partial or inconsistent; installer verification fails closed.'
        }
        $runtimeGroupMembershipCount = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c "SELECT count(*)::text FROM pg_auth_members m JOIN pg_roles u ON u.oid=m.member WHERE u.rolname='mdgsm_runtime';"
        if ($LASTEXITCODE -ne 0 -or "$runtimeGroupMembershipCount".Trim() -ne '0') {
            throw 'The mdgsm_runtime group role has unexpected parent-role memberships.'
        }
        $apiLoginInboundMembershipCount = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c "SELECT count(*)::text FROM pg_auth_members m JOIN pg_roles granted ON granted.oid=m.roleid WHERE granted.rolname='mdgsm_api_runtime';"
        if ($LASTEXITCODE -ne 0 -or "$apiLoginInboundMembershipCount".Trim() -ne '0') {
            throw 'Another PostgreSQL role has been granted mdgsm_api_runtime.'
        }
        $runtimeGroupUnexpectedMemberCount = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c "SELECT count(*)::text FROM pg_auth_members m JOIN pg_roles granted ON granted.oid=m.roleid JOIN pg_roles member ON member.oid=m.member WHERE granted.rolname='mdgsm_runtime' AND member.rolname <> 'mdgsm_api_runtime';"
        if ($LASTEXITCODE -ne 0 -or "$runtimeGroupUnexpectedMemberCount".Trim() -ne '0') {
            throw 'The mdgsm_runtime role has members other than mdgsm_api_runtime.'
        }
        $migrationHistory = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;"
        if ($LASTEXITCODE -ne 0 -or "$migrationHistory".Trim() -ne '41|51') {
            throw 'The installer did not apply all registered migrations through 0051.'
        }

        $coaStatusMatrix = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT count(*)::text || '|' || count(*) FILTER (WHERE account_status='INACTIVE')::text || '|' || count(*) FILTER (WHERE account_status='DRAFT')::text || '|' || count(*) FILTER (WHERE account_status='UNRESOLVED')::text || '|' || count(*) FILTER (WHERE account_status='ACTIVE')::text || '|' || count(*) FILTER (WHERE account_status='BLOCKED')::text || '|' || count(*) FILTER (WHERE account_status='RETIRED')::text || '|' || count(*) FILTER (WHERE posting_eligibility='BLOCKED' AND postable IS NOT TRUE AND direct_posting_allowed IS NOT TRUE)::text FROM accounting.coa_current_account_definitions;"
        if ($LASTEXITCODE -ne 0 -or "$coaStatusMatrix".Trim() -ne '81|0|0|0|81|0|0|81') {
            throw 'The installer must persist all 81 COA lifecycle statuses as ACTIVE while keeping every Posting state blocked.'
        }

        $schemaOwnerCount = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT count(*)::text FROM pg_catalog.pg_namespace n WHERE n.nspname IN ('identity','organization','accounting') AND pg_catalog.pg_get_userbyid(n.nspowner)='mdgsm_schema_owner';"
        if ($LASTEXITCODE -ne 0 -or "$schemaOwnerCount".Trim() -ne '3') { throw 'IdentityAccess, Organization and Accounting schemas are not owned by mdgsm_schema_owner.' }
        $migrationObjects = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT (to_regclass('organization.audit_outbox_events') IS NOT NULL AND to_regclass('organization.audit_outbox_delivery') IS NOT NULL AND to_regclass('accounting.initial_fiscal_period_receipts') IS NOT NULL AND to_regclass('identity.product_owner_bindings') IS NOT NULL)::text;"
        if ($LASTEXITCODE -ne 0 -or "$migrationObjects".Trim() -ne 'true') {
            throw 'The installed database is missing Organization Outbox, Accounting receipt or IdentityAccess owner-binding schema.'
        }
        $runtimeApplicationGrants = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT (has_schema_privilege('mdgsm_runtime','organization','USAGE') AND NOT has_schema_privilege('mdgsm_runtime','organization','CREATE') AND has_table_privilege('mdgsm_runtime','organization.audit_outbox_events','SELECT') AND has_table_privilege('mdgsm_runtime','organization.audit_outbox_events','INSERT') AND NOT has_table_privilege('mdgsm_runtime','organization.audit_outbox_events','UPDATE') AND has_schema_privilege('mdgsm_runtime','accounting','USAGE') AND NOT has_schema_privilege('mdgsm_runtime','accounting','CREATE') AND has_schema_privilege('mdgsm_runtime','identity','USAGE') AND NOT has_schema_privilege('mdgsm_runtime','identity','CREATE') AND NOT has_database_privilege('mdgsm_runtime','mdgsm','CREATE') AND has_table_privilege('mdgsm_runtime','accounting.fiscal_periods','INSERT') AND NOT has_table_privilege('mdgsm_runtime','accounting.fiscal_periods','UPDATE') AND has_table_privilege('mdgsm_runtime','identity.accounts','SELECT') AND NOT has_table_privilege('mdgsm_runtime','identity.accounts','INSERT'))::text;"
        if ($LASTEXITCODE -ne 0 -or "$runtimeApplicationGrants".Trim() -ne 'true') {
            throw 'Least-privilege IdentityAccess/Organization/Accounting Runtime ACL verification failed.'
        }
        $env:PGPASSWORD = $migrationPassword
        $migrationIdentity = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U migration_runner -d mdgsm -t -A -c "SELECT session_user || '|' || current_user || '|' || current_database() || '|' || (current_setting('server_version_num')::integer / 10000)::text;"
        if ($LASTEXITCODE -ne 0 -or (@($migrationIdentity) -join '').Trim() -ne 'migration_runner|migration_runner|mdgsm|18') {
            throw 'The protected migration LOGIN failed its live PostgreSQL identity proof.'
        }

        $env:PGPASSWORD = $runtimePassword
        # inet_server_addr() is inet and its text form can include a /32 mask.
        # host() returns only the address, matching the API readiness query.
        $identity = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U mdgsm_api_runtime -d mdgsm -t -A -c "SELECT session_user || '|' || current_user || '|' || current_database() || '|' || (current_setting('server_version_num')::integer / 10000)::text || '|' || host(inet_server_addr());"
        $identityExitCode = $LASTEXITCODE
        $identityText = (@($identity) -join '').Trim()
        $expectedIdentity = 'mdgsm_api_runtime|mdgsm_api_runtime|mdgsm|18|127.0.0.1'
        if ($identityExitCode -ne 0 -or $identityText -ne $expectedIdentity) {
            $observedIdentity = if ([string]::IsNullOrWhiteSpace($identityText)) { '(empty)' } else { $identityText }
            throw "The API PostgreSQL LOGIN failed the exact identity, version and loopback proof. ExitCode=$identityExitCode; observed='$observedIdentity'."
        }
    }
    finally {
        if ($null -eq $oldPassword) { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue }
        else { $env:PGPASSWORD = $oldPassword }
        $runtimePassword = $null
        $migrationPassword = $null
        $adminPassword = $null
        $connectionString = $null
        $adminBundle = $null
    }

    $migrationSecretAcl = Get-Acl -LiteralPath $migrationCredentialFile
    $expectedMigrationSids = @([string]$state.ProvisioningAdminSid, 'S-1-5-18')
    $seenMigrationSids = @{}
    if (-not $migrationSecretAcl.AreAccessRulesProtected -or @($migrationSecretAcl.Access).Count -ne 2) {
        throw 'The migration DPAPI credential ACL must be protected and contain exactly two explicit principals.'
    }
    foreach ($rule in $migrationSecretAcl.Access) {
        $sid = $rule.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value
        if ($sid -notin $expectedMigrationSids -or
            $rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow -or
            $rule.IsInherited -or
            [int]$rule.FileSystemRights -ne [int][System.Security.AccessControl.FileSystemRights]::FullControl) {
            throw 'The migration DPAPI credential ACL contains an unexpected principal or right.'
        }
        $seenMigrationSids[$sid] = $true
    }
    if (-not $seenMigrationSids.ContainsKey([string]$state.ProvisioningAdminSid) -or
        -not $seenMigrationSids.ContainsKey('S-1-5-18')) {
        throw 'The migration DPAPI credential ACL must be restricted to the original Setup administrator and SYSTEM.'
    }
    $secretAcl = Get-Acl -LiteralPath $connectionFile
    $identities = @($secretAcl.Access | ForEach-Object { $_.IdentityReference.Value })
    if (-not ($identities -contains 'NT SERVICE\MDGsmApi') -or
        ($identities -match 'BUILTIN\\Users|Everyone|Authenticated Users').Count -gt 0) {
        throw 'The protected API connection file ACL does not restrict access to the exact service SID.'
    }

    $collectorPath = Join-Path $installDirectory 'Export-MDGsmCentralPostgreSqlReadOnlyAttestation.ps1'
    if (-not (Test-Path -LiteralPath $collectorPath -PathType Leaf)) {
        throw 'The API-login read-only PostgreSQL catalog attestation tool was not included in the central installer.'
    }
    $attestationDirectory = Join-Path $env:ProgramData 'MD-Gsm\Attestations'
    $attestationPath = Join-Path $attestationDirectory ('ci-readonly-' + $Phase + '-' + [Guid]::NewGuid().ToString('N') + '.json')
    try {
        $collectorOutput = & $powerShell51 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $collectorPath -OutputPath $attestationPath 2>&1
        $collectorExitCode = $LASTEXITCODE
        if ($collectorExitCode -ne 0 -or -not (Test-Path -LiteralPath $attestationPath -PathType Leaf)) {
            throw ('The API-login read-only catalog attestation failed (exit ' + $collectorExitCode + '). ' + (@($collectorOutput) -join ' '))
        }
        $attestation = Get-Content -LiteralPath $attestationPath -Raw | ConvertFrom-Json
        if ($attestation.evidenceScope -ne 'HOST_LOCAL_INSTALLATION_READ_ONLY_ATTESTATION' -or
            $attestation.database.evidenceScope -ne 'API_LOGIN_READ_ONLY_CATALOG' -or
            $attestation.database.transactionReadOnly -ne 'on' -or
            $attestation.database.identity.session_user -ne 'mdgsm_api_runtime' -or
            $attestation.database.identity.current_user -ne 'mdgsm_api_runtime' -or
            $attestation.database.identity.database -ne 'mdgsm' -or
            ([int]$attestation.database.identity.server_version_num -lt 180000 -or [int]$attestation.database.identity.server_version_num -ge 190000) -or
            $attestation.database.identity.server_address -ne '127.0.0.1' -or
            [int]$attestation.database.identity.server_port -ne [int]$state.Port) {
            throw 'The read-only attestation did not capture the exact approved API LOGIN identity and transaction-read-only state.'
        }
        if ([string]$attestation.installerState.postgreSqlSystemIdentifier -cne [string]$state.PostgreSqlSystemIdentifier -or
            [string]$attestation.onDiskClusterIdentity.systemIdentifier -cne [string]$state.PostgreSqlSystemIdentifier -or
            [string]$attestation.onDiskClusterIdentity.method -cne 'pg_controldata' -or
            [string]$attestation.onDiskClusterIdentity.dataDirectory -cne (Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18\data')) {
            throw 'The read-only attestation does not independently verify the immutable on-disk PostgreSQL cluster identity.'
        }
        $o46Capabilities = $attestation.database.effective_bootstrap_capabilities
        if ([string]$o46Capabilities.o46_authorization_state -notin @('UNINITIALIZED','PROVISIONED_NO_ROUTINES','ROUTINES_PRESENT')) {
            throw 'The read-only attestation reports O-46 authorization drift or an invalid partial state.'
        }
        if ([string]$o46Capabilities.o46_authorization_state -eq 'UNINITIALIZED' -and
            ($membershipState.Trim() -ne 'base-only' -or
             [bool]$o46Capabilities.executor_role_exists -or
             [bool]$o46Capabilities.function_owner_role_exists -or
             [bool]$o46Capabilities.identity_bootstrap_schema_exists)) {
            throw 'An uninitialized O-46 state must not contain O-46 roles, schema, or API role edge.'
        }
        if ([string]$o46Capabilities.o46_authorization_state -in @('PROVISIONED_NO_ROUTINES','ROUTINES_PRESENT') -and
            ($membershipState.Trim() -ne 'base-plus-o46' -or
             -not [bool]$o46Capabilities.executor_role_attributes_exact -or
             -not [bool]$o46Capabilities.function_owner_role_attributes_exact -or
             -not [bool]$o46Capabilities.api_runtime_role_attributes_exact -or
             -not [bool]$o46Capabilities.runtime_group_role_attributes_exact -or
             -not [bool]$o46Capabilities.api_runtime_base_membership_exact -or
             -not [bool]$o46Capabilities.api_executor_membership_exact -or
             -not [bool]$o46Capabilities.api_executor_set_capability -or
             [bool]$o46Capabilities.api_executor_inherited_usage -or
             -not [bool]$o46Capabilities.schema_owner_is_function_owner -or
             -not [bool]$o46Capabilities.executor_schema_usage -or
             [bool]$o46Capabilities.executor_schema_create -or
             [bool]$o46Capabilities.runtime_schema_usage -or
             [bool]$o46Capabilities.migration_runner_schema_usage -or
             -not [bool]$o46Capabilities.schema_acl_exact -or
             -not [bool]$o46Capabilities.executor_has_no_direct_relation_privileges -or
             -not [bool]$o46Capabilities.executor_has_no_sequence_privileges -or
             -not [bool]$o46Capabilities.function_owner_default_acl_clean -or
             -not [bool]$o46Capabilities.o46_membership_graph_exact)) {
            throw 'The read-only O-46 catalog evidence does not satisfy the exact v0.6 role, membership, schema and executor capability boundary.'
        }
        if ([string]$o46Capabilities.o46_authorization_state -eq 'ROUTINES_PRESENT' -and
            -not [bool]$o46Capabilities.routine_set_contract_exact) {
            throw 'The O-46 routine set is present but its function-owner/SECURITY DEFINER/EXECUTE contract is invalid.'
        }
        if ([string]$o46Capabilities.o46_authorization_state -eq 'PROVISIONED_NO_ROUTINES' -and
            ([bool]$o46Capabilities.issue_routine_exists -or [bool]$o46Capabilities.claim_routine_exists)) {
            throw 'The provisioned-no-routines state unexpectedly contains one of the O-46 routines.'
        }
        $postgresDataRootAcl = $attestation.postgresqlDataRootAcl
        $expectedPgCtlPath = [System.IO.Path]::GetFullPath((Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18\bin\pg_ctl.exe'))
        $expectedPgDataDirectory = [System.IO.Path]::GetFullPath((Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18\data'))
        if ($attestation.postgresqlService.state -ne 'Running' -or
            -not [string]::Equals(([string]$attestation.postgresqlService.startName).Trim(), 'NT AUTHORITY\LocalService', [StringComparison]::OrdinalIgnoreCase) -or
            [string]$attestation.postgresqlService.serviceSid -ne [string]$postgresDataRootAcl.serviceAccountSid -or
            [string]$attestation.postgresqlService.serviceSidType -notmatch '(?i)UNRESTRICTED' -or
            [string]$attestation.postgresqlService.serviceBinaryPath -notmatch [regex]::Escape($expectedPgCtlPath) -or
            [string]$attestation.postgresqlService.serviceBinaryPath -notmatch [regex]::Escape($expectedPgDataDirectory)) {
            throw 'The read-only attestation did not prove the live PostgreSQL LocalService identity, dedicated SID, binary and data-directory binding.'
        }

        if ([string]$attestation.protectedConnectionFileOwnerSid -cne [string]$state.ProvisioningAdminSid) {
            throw 'The read-only attestation does not match the original provisioning administrator that owns the protected API credential file.'
        }

        $connectionFileAces = @($attestation.protectedConnectionFileAcl)
        $connectionServiceSid = [string]$attestation.windowsService.serviceSid
        $connectionServiceAces = @($connectionFileAces | Where-Object { [string]$_.sid -eq $connectionServiceSid })
        $connectionSystemAces = @($connectionFileAces | Where-Object { [string]$_.sid -eq 'S-1-5-18' })
        $connectionInstallerAces = @($connectionFileAces | Where-Object { [string]$_.sid -eq [string]$state.ProvisioningAdminSid })
        $expectedConnectionReadMask = [int][System.Security.AccessControl.FileSystemRights]::Read -bor
            [int][System.Security.AccessControl.FileSystemRights]::Synchronize
        $expectedConnectionFullControlMask = [int][System.Security.AccessControl.FileSystemRights]::FullControl
        if ($connectionFileAces.Count -ne 3 -or
            $connectionServiceAces.Count -ne 1 -or $connectionSystemAces.Count -ne 1 -or $connectionInstallerAces.Count -ne 1 -or
            [string]$connectionServiceAces[0].rights -ne 'Read' -or
            [int]$connectionServiceAces[0].rightsMask -ne $expectedConnectionReadMask -or
            [string]$connectionSystemAces[0].rights -ne 'FullControl' -or
            [int]$connectionSystemAces[0].rightsMask -ne $expectedConnectionFullControlMask -or
            [string]$connectionInstallerAces[0].rights -ne 'FullControl' -or
            [int]$connectionInstallerAces[0].rightsMask -ne $expectedConnectionFullControlMask -or
            @($connectionFileAces | Where-Object { [bool]$_.inherited }).Count -ne 0) {
            throw 'The protected API connection file ACL must be exactly three explicit entries: service Read, SYSTEM and original installer FullControl.'
        }

        $privacyHmacKeyPath = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api') 'identityaccess-privacy-hmac.dpapi'
        $privacyHmacKeyAces = @($attestation.identityAccessPrivacyHmacKeyFileAcl)
        $privacyHmacKeyServiceAces = @($privacyHmacKeyAces | Where-Object { [string]$_.sid -eq $connectionServiceSid })
        $privacyHmacKeySystemAces = @($privacyHmacKeyAces | Where-Object { [string]$_.sid -eq 'S-1-5-18' })
        $privacyHmacKeyInstallerAces = @($privacyHmacKeyAces | Where-Object { [string]$_.sid -eq [string]$state.ProvisioningAdminSid })
        if (-not (Test-Path -LiteralPath $privacyHmacKeyPath -PathType Leaf) -or
            [string]$attestation.identityAccessPrivacyHmacKeyStatus -cne 'VALID_256_BIT' -or
            [string]$attestation.identityAccessPrivacyHmacKeyOwnerSid -cne [string]$state.ProvisioningAdminSid -or
            $privacyHmacKeyAces.Count -ne 3 -or
            $privacyHmacKeyServiceAces.Count -ne 1 -or $privacyHmacKeySystemAces.Count -ne 1 -or $privacyHmacKeyInstallerAces.Count -ne 1 -or
            [string]$privacyHmacKeyServiceAces[0].rights -ne 'Read' -or
            [int]$privacyHmacKeyServiceAces[0].rightsMask -ne $expectedConnectionReadMask -or
            [string]$privacyHmacKeySystemAces[0].rights -ne 'FullControl' -or
            [int]$privacyHmacKeySystemAces[0].rightsMask -ne $expectedConnectionFullControlMask -or
            [string]$privacyHmacKeyInstallerAces[0].rights -ne 'FullControl' -or
            [int]$privacyHmacKeyInstallerAces[0].rightsMask -ne $expectedConnectionFullControlMask -or
            @($privacyHmacKeyAces | Where-Object { [bool]$_.inherited }).Count -ne 0) {
            throw 'The protected IdentityAccess privacy HMAC key must be a validated 256-bit DPAPI secret with the exact service Read / SYSTEM and original installer FullControl ACL.'
        }

        $dataRootAces = @($postgresDataRootAcl.accessControlEntries)
        $installerAces = @($dataRootAces | Where-Object { [string]$_.sid -eq [string]$state.ProvisioningAdminSid })
        $systemAces = @($dataRootAces | Where-Object { [string]$_.sid -eq 'S-1-5-18' })
        $serviceAces = @($dataRootAces | Where-Object { [string]$_.sid -eq [string]$postgresDataRootAcl.serviceAccountSid })
        $expectedServiceRightsMask = [int][System.Security.AccessControl.FileSystemRights]::Modify -bor
            [int][System.Security.AccessControl.FileSystemRights]::Synchronize
        if ([string]$postgresDataRootAcl.path -cne (Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18') -or
            [string]$postgresDataRootAcl.ownerSid -cne [string]$state.ProvisioningAdminSid -or
            [bool]$postgresDataRootAcl.serviceAccountIsLocalAdministrator -or
            $dataRootAces.Count -ne 3 -or
            $installerAces.Count -ne 1 -or $systemAces.Count -ne 1 -or $serviceAces.Count -ne 1 -or
            [string]$installerAces[0].rights -ne 'FullControl' -or
            [string]$systemAces[0].rights -ne 'FullControl' -or
            [string]$serviceAces[0].rights -ne 'Modify' -or
            [int]$serviceAces[0].rightsMask -ne $expectedServiceRightsMask -or
            @($dataRootAces | Where-Object { [bool]$_.inherited }).Count -ne 0) {
            throw 'The read-only attestation did not prove the exact PostgreSQL data-root owner and three-entry protected ACL.'
        }

        $dataDirectoryAcl = $attestation.postgresqlDataDirectoryAcl
        $dataDirectoryAces = @($dataDirectoryAcl.accessControlEntries)
        $dataDirectoryInstallerAces = @($dataDirectoryAces | Where-Object { [string]$_.sid -eq [string]$state.ProvisioningAdminSid })
        $dataDirectorySystemAces = @($dataDirectoryAces | Where-Object { [string]$_.sid -eq 'S-1-5-18' })
        $dataDirectoryServiceAces = @($dataDirectoryAces | Where-Object { [string]$_.sid -eq [string]$postgresDataRootAcl.serviceAccountSid })
        if ([string]$dataDirectoryAcl.path -cne (Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18\data') -or
            [string]$dataDirectoryAcl.ownerSid -cne [string]$state.ProvisioningAdminSid -or
            $dataDirectoryAces.Count -ne 3 -or
            $dataDirectoryInstallerAces.Count -ne 1 -or $dataDirectorySystemAces.Count -ne 1 -or $dataDirectoryServiceAces.Count -ne 1 -or
            [string]$dataDirectoryInstallerAces[0].rights -ne 'FullControl' -or
            [string]$dataDirectorySystemAces[0].rights -ne 'FullControl' -or
            [string]$dataDirectoryServiceAces[0].rights -ne 'Modify' -or
            [int]$dataDirectoryServiceAces[0].rightsMask -ne $expectedServiceRightsMask -or
            @($dataDirectoryAces | Where-Object { [bool]$_.inherited }).Count -ne 0) {
            throw 'The PostgreSQL cluster data-directory DACL must match the exact installer/SYSTEM/service SID permission contract.'
        }

        $attestationText = Get-Content -LiteralPath $attestationPath -Raw
        if ($attestationText -match '(?i)Password=|PGPASSWORD=|cluster-admin\.dpapi|database-connection\.dpapi') {
            throw 'The read-only attestation unexpectedly contains credential or secret-file material.'
        }
        Write-Host 'PASS: API LOGIN read-only catalog attestation verified session_user/current_user, PostgreSQL version/database, schema/relation/function ACL inventory and transaction_read_only=on.'
    }
    finally {
        if (Test-Path -LiteralPath $attestationPath) {
            Remove-Item -LiteralPath $attestationPath -Force -ErrorAction SilentlyContinue
        }
    }

    $apiSettings = Get-Content -LiteralPath (Join-Path $installDirectory 'Api\appsettings.Production.json') -Raw
    if ($apiSettings -match 'Password=|mdgsm_api_runtime.{0,30}Password') {
        throw 'The API checked-in production configuration contains a database credential.'
    }
    $migrationProvisioningProof = Join-Path $PSScriptRoot 'Test-MDGsmApplicationMigrationProvisioning.ps1'
    if (-not (Test-Path -LiteralPath $migrationProvisioningProof -PathType Leaf)) {
        throw 'The Windows real-migration provisioning proof script is missing.'
    }
    & $migrationProvisioningProof -Phase $Phase
    Write-Host ("PASS: PostgreSQL 18.7 identity, application migrations, migration_runner → mdgsm_schema_owner, API LOGIN/membership, protected secret preservation, read-only catalog export and exact service/DACL checks verified after '$Phase'.")
}

function Unprotect-TestSecret([string] $Path) {
    $cipher = [System.IO.File]::ReadAllBytes($Path)
    $plain = $null
    try {
        $plain = [System.Security.Cryptography.ProtectedData]::Unprotect(
            $cipher, $null, [System.Security.Cryptography.DataProtectionScope]::LocalMachine)
        return [System.Text.Encoding]::UTF8.GetString($plain)
    }
    finally {
        [System.Array]::Clear($cipher, 0, $cipher.Length)
        if ($null -ne $plain) { [System.Array]::Clear($plain, 0, $plain.Length) }
    }
}

function Invoke-SystemUninstaller([string] $Phase) {
    if (-not (Test-Path -LiteralPath $uninstaller -PathType Leaf)) {
        throw "Inno Setup uninstaller was not found during phase '$Phase'."
    }
    $process = Start-Process -FilePath $uninstaller -ArgumentList '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' -Wait -PassThru
    if ($null -eq $process -or $process.ExitCode -ne 0) {
        $code = if ($null -eq $process) { 'no-process-result' } else { [string]$process.ExitCode }
        throw "Uninstaller phase '$Phase' failed with exit code $code."
    }

    $deadline = (Get-Date).AddSeconds(30)
    do {
        Start-Sleep -Milliseconds 500
        $service = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
    } while ($null -ne $service -and (Get-Date) -lt $deadline)
    if ($null -ne $service) { throw "Windows service registration remains after uninstall phase '$Phase'." }
    if (Test-Path -LiteralPath $installDirectory) { throw "Program Files directory remains after uninstall phase '$Phase'." }
    Write-Host ("PASS: service and Program Files removed during phase '" + $Phase + "'.")
}

function Invoke-ExpectedImporterFailure([string] $ImporterPath, [string] $BundlePath, [string] $InstallDirectory, [string] $Label) {
    $null = & $powerShell51 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $ImporterPath -ConnectionFile $BundlePath -InstallDirectory $InstallDirectory 2>&1
    $exitCode = $LASTEXITCODE
    if ($exitCode -eq 0) {
        throw "The client trust importer accepted a negative certificate case: $Label."
    }
    Write-Host ("PASS: client trust importer rejected " + $Label + ".")
}

function Assert-DefaultTlsRejected([string] $Uri, [string] $Label) {
    $client = [System.Net.Http.HttpClient]::new()
    $client.Timeout = [TimeSpan]::FromSeconds(6)
    $response = $null
    $failure = $null
    try {
        $response = $client.GetAsync($Uri).GetAwaiter().GetResult()
    } catch {
        $failure = $_.Exception
    } finally {
        if ($null -ne $response) { $response.Dispose() }
        $client.Dispose()
    }

    if ($null -eq $failure) {
        throw "The platform TLS client accepted $Label; certificate validation may have been bypassed."
    }
    Write-Host ("PASS: platform TLS validation rejected " + $Label + ".")
}

function Assert-ApiTlsLoaderFailsClosed([string] $Thumbprint, [string] $ExpectedText, [string] $Label) {
    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $originalConfig = [System.IO.File]::ReadAllText($networkConfigPath, [System.Text.Encoding]::UTF8)
    $log = Join-Path $env:TEMP ('MD-Gsm-TlsLoader-' + [Guid]::NewGuid().ToString('N') + '.log')
    $temporaryConfig = $networkConfigPath + '.test-tmp'
    $process = $null
    try {
        $config = $originalConfig | ConvertFrom-Json
        $config.Network.CertificateThumbprint = $Thumbprint
        [System.IO.File]::WriteAllText($temporaryConfig, ($config | ConvertTo-Json -Depth 8), [System.Text.UTF8Encoding]::new($false))
        Move-Item -LiteralPath $temporaryConfig -Destination $networkConfigPath -Force

        $apiExe = Join-Path $env:ProgramFiles 'MD-Gsm\Api\MDGsm.Api.exe'
        $process = Start-Process -FilePath $apiExe -PassThru -RedirectStandardOutput $log -RedirectStandardError ($log + '.err')
        # A cold Windows runner can take longer than the old 12-second bound to
        # initialize the certificate provider. A timeout is inconclusive; it is
        # not evidence that the API accepted the invalid certificate.
        $startupTimeoutMilliseconds = 45000
        if (-not $process.WaitForExit($startupTimeoutMilliseconds)) {
            $processId = $process.Id
            Stop-Process -Id $processId -Force -ErrorAction SilentlyContinue
            $null = $process.WaitForExit(5000)

            $timeoutOutput = ''
            if (Test-Path -LiteralPath $log) { $timeoutOutput += Get-Content -LiteralPath $log -Raw }
            if (Test-Path -LiteralPath ($log + '.err')) { $timeoutOutput += Get-Content -LiteralPath ($log + '.err') -Raw }
            if ($timeoutOutput.Length -gt 4096) {
                $timeoutOutput = $timeoutOutput.Substring($timeoutOutput.Length - 4096)
            }
            throw ("API TLS rejection probe timed out after 45 seconds for " + $Label +
                "; fail-closed startup was not confirmed. ProcessId=" + $processId +
                "; output=" + $timeoutOutput)
        }

        $combinedOutput = ''
        if (Test-Path -LiteralPath $log) { $combinedOutput += Get-Content -LiteralPath $log -Raw }
        if (Test-Path -LiteralPath ($log + '.err')) { $combinedOutput += Get-Content -LiteralPath ($log + '.err') -Raw }
        if ($process.ExitCode -eq 0 -or $combinedOutput -notlike ('*' + $ExpectedText + '*')) {
            throw ("API TLS certificate loader did not fail closed for " + $Label + ". ExitCode=" + $process.ExitCode + "; output=" + $combinedOutput)
        }
        Write-Host ("PASS: API startup rejected " + $Label + " before opening its HTTPS listener.")
    } finally {
        if ($null -ne $process) {
            try {
                $process.Refresh()
                if (-not $process.HasExited) {
                    Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
                    $null = $process.WaitForExit(5000)
                }
            } catch {
                # The child may have exited between Refresh() and HasExited.
            }
            $process.Dispose()
        }
        if (Test-Path -LiteralPath $temporaryConfig) { Remove-Item -LiteralPath $temporaryConfig -Force -ErrorAction SilentlyContinue }
        [System.IO.File]::WriteAllText($networkConfigPath, $originalConfig, [System.Text.UTF8Encoding]::new($false))
        Remove-Item -LiteralPath $log -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath ($log + '.err') -Force -ErrorAction SilentlyContinue
    }
}

function Invoke-TlsNegativeProbes([string] $RootThumbprint) {
    $rootCertificate = Get-Item -LiteralPath ("Cert:\LocalMachine\My\" + $RootThumbprint) -ErrorAction Stop
    if (-not $rootCertificate.HasPrivateKey) {
        throw 'The server root CA signing key is not available for disposable TLS negative probes.'
    }

    $temporaryMachineThumbprints = [System.Collections.Generic.List[string]]::new()
    $temporaryUserThumbprints = [System.Collections.Generic.List[string]]::new()
    try {
        $wrongNameCertificate = New-SelfSignedCertificate -Type SSLServerAuthentication -Subject 'CN=wrong-host.invalid' -DnsName 'wrong-host.invalid' -Signer $rootCertificate -CertStoreLocation Cert:\LocalMachine\My -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA256 -KeyExportPolicy Exportable -NotAfter (Get-Date).AddDays(30)
        $temporaryMachineThumbprints.Add($wrongNameCertificate.Thumbprint)
        Assert-ApiTlsLoaderFailsClosed $wrongNameCertificate.Thumbprint 'subject alternative name does not match' 'a trusted TLS certificate with the wrong server identity'
        $wrongNameServer = [MDGsmIntegration.TemporaryTlsServer]::new([System.Net.IPAddress]::Loopback, $wrongNameCertificate)
        try {
            Assert-DefaultTlsRejected ('https://127.0.0.1:{0}/health/live' -f $wrongNameServer.Port) 'a trusted certificate with a mismatched host name'
        } finally {
            $wrongNameServer.Dispose()
        }

        $sha1LeafCertificate = New-SelfSignedCertificate -Type SSLServerAuthentication -Subject 'CN=127.0.0.1' -Signer $rootCertificate -CertStoreLocation Cert:\LocalMachine\My -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA1 -KeyExportPolicy Exportable -NotAfter (Get-Date).AddDays(30) -TextExtension @('2.5.29.17={text}IPAddress=127.0.0.1')
        $temporaryMachineThumbprints.Add($sha1LeafCertificate.Thumbprint)
        Assert-ApiTlsLoaderFailsClosed $sha1LeafCertificate.Thumbprint 'signature algorithm is not SHA-256 with RSA' 'a SHA-1-signed TLS server certificate'

        $expiredLeafCertificate = New-SelfSignedCertificate -Type SSLServerAuthentication -Subject 'CN=127.0.0.1' -Signer $rootCertificate -CertStoreLocation Cert:\LocalMachine\My -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 -KeyExportPolicy Exportable -NotBefore (Get-Date).AddDays(-30) -NotAfter (Get-Date).AddDays(-1) -TextExtension @('2.5.29.17={text}IPAddress=127.0.0.1')
        $temporaryMachineThumbprints.Add($expiredLeafCertificate.Thumbprint)
        Assert-ApiTlsLoaderFailsClosed $expiredLeafCertificate.Thumbprint 'configured API TLS certificate is not currently valid' 'an expired machine-store server certificate'
        Assert-ApiTlsLoaderFailsClosed ('0000000000000000000000000000000000000000') 'configured API TLS certificate is missing or ambiguous' 'a missing machine-store certificate thumbprint'
        $expiredServer = [MDGsmIntegration.TemporaryTlsServer]::new([System.Net.IPAddress]::Loopback, $expiredLeafCertificate)
        try {
            Assert-DefaultTlsRejected ('https://127.0.0.1:{0}/health/live' -f $expiredServer.Port) 'an expired TLS server certificate'
        } finally {
            $expiredServer.Dispose()
        }

        $untrustedCertificate = New-SelfSignedCertificate -Type SSLServerAuthentication -Subject 'CN=127.0.0.1' -CertStoreLocation Cert:\CurrentUser\My -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 -KeyExportPolicy Exportable -NotAfter (Get-Date).AddDays(30) -TextExtension @('2.5.29.17={text}IPAddress=127.0.0.1')
        $temporaryUserThumbprints.Add($untrustedCertificate.Thumbprint)
        $untrustedServer = [MDGsmIntegration.TemporaryTlsServer]::new([System.Net.IPAddress]::Loopback, $untrustedCertificate)
        try {
            Assert-DefaultTlsRejected ('https://127.0.0.1:{0}/health/live' -f $untrustedServer.Port) 'a self-signed certificate that is not trusted'
        } finally {
            $untrustedServer.Dispose()
        }

        $probeListener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
        $probeListener.Start()
        $closedPort = ([System.Net.IPEndPoint]$probeListener.LocalEndpoint).Port
        $probeListener.Stop()
        Assert-DefaultTlsRejected ('https://127.0.0.1:{0}/health/live' -f $closedPort) 'a disconnected API endpoint'
    } finally {
        foreach ($thumbprint in $temporaryMachineThumbprints) {
            Remove-Item -LiteralPath ("Cert:\LocalMachine\My\" + $thumbprint) -Force -ErrorAction SilentlyContinue
        }
        foreach ($thumbprint in $temporaryUserThumbprints) {
            Remove-Item -LiteralPath ("Cert:\CurrentUser\My\" + $thumbprint) -Force -ErrorAction SilentlyContinue
        }
    }
}

function Assert-ProductionRequiresHttpsConfiguration {
    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $hiddenConfigPath = $networkConfigPath + '.production-negative-test'
    $apiExe = Join-Path $installDirectory 'Api\MDGsm.Api.exe'
    $stdoutPath = Join-Path $env:TEMP 'MD-Gsm-NoNetworkConfig.stdout.log'
    $stderrPath = Join-Path $env:TEMP 'MD-Gsm-NoNetworkConfig.stderr.log'
    $oldEnvironment = $env:ASPNETCORE_ENVIRONMENT
    $oldDotnetEnvironment = $env:DOTNET_ENVIRONMENT
    $networkEnvironmentNames = @(
        'Network__Mode',
        'Network__BindAddress',
        'Network__Port',
        'Network__ServerName',
        'Network__CertificateThumbprint',
        'Network__RootCaThumbprint',
        'Network__ApiBaseUrl',
        'Network__RemoteAccessEnabled',
        'Network__InterfaceAlias',
        'Network__NetworkCidr',
        'Network__WindowsProfile'
    )
    $oldNetworkEnvironment = @{}
    foreach ($name in $networkEnvironmentNames) {
        $existingValue = Get-Item -Path ('Env:' + $name) -ErrorAction SilentlyContinue
        $oldNetworkEnvironment[$name] = [pscustomobject]@{
            Present = ($null -ne $existingValue)
            Value = if ($null -eq $existingValue) { $null } else { [string]$existingValue.Value }
        }
    }

    $networkTaskNames = @(
        'MD-Gsm Setup Network Reconcile',
        'MD-Gsm API TLS Certificate Renewal'
    )
    $networkTaskStates = @()
    foreach ($taskName in $networkTaskNames) {
        $task = Get-ScheduledTask -TaskName $taskName -ErrorAction Stop
        $networkTaskStates += [pscustomobject]@{
            Name = $taskName
            WasEnabled = [bool]$task.Settings.Enabled
        }
    }

    try {
        Stop-Service -Name $serviceName -Force
        $deadline = (Get-Date).AddSeconds(30)
        do {
            Start-Sleep -Milliseconds 500
            $service = Get-Service -Name $serviceName
        } while ($service.Status -ne 'Stopped' -and (Get-Date) -lt $deadline)
        if ($service.Status -ne 'Stopped') {
            throw 'Could not stop the API before the production no-network-config test.'
        }

        # Both SYSTEM tasks can rewrite api-network.json. Wait for any active
        # invocation to finish and pause both writers for this isolated test.
        $taskDeadline = (Get-Date).AddSeconds(60)
        $allNetworkTasksIdle = $false
        do {
            $allNetworkTasksIdle = $true
            foreach ($taskState in $networkTaskStates) {
                $task = Get-ScheduledTask -TaskName $taskState.Name -ErrorAction Stop
                if ($task.State -ne 'Ready' -and
                    -not ($task.State -eq 'Disabled' -and -not $taskState.WasEnabled)) {
                    $allNetworkTasksIdle = $false
                    break
                }
            }
            if (-not $allNetworkTasksIdle) { Start-Sleep -Milliseconds 500 }
        } while (-not $allNetworkTasksIdle -and (Get-Date) -lt $taskDeadline)
        if (-not $allNetworkTasksIdle) {
            throw 'A SYSTEM network configuration task did not become idle before the negative configuration test.'
        }

        foreach ($taskState in $networkTaskStates) {
            if ($taskState.WasEnabled) {
                Disable-ScheduledTask -TaskName $taskState.Name -ErrorAction Stop | Out-Null
            }
            $task = Get-ScheduledTask -TaskName $taskState.Name -ErrorAction Stop
            if ([bool]$task.Settings.Enabled) {
                throw ('The SYSTEM network configuration task remained enabled during the negative test: ' + $taskState.Name)
            }
        }

        # Retain the real, valid HTTPS values as an adversarial generic
        # configuration source. With the machine file hidden, these values
        # must not be accepted as a substitute for the installer-owned file.
        $machineNetworkConfig = Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15
        $machineNetwork = $machineNetworkConfig.Network
        if ($machineNetwork.Mode -ne 'Https' -or
            [string]::IsNullOrWhiteSpace([string]$machineNetwork.BindAddress) -or
            [int]$machineNetwork.Port -lt 1024 -or [int]$machineNetwork.Port -gt 65535 -or
            [string]::IsNullOrWhiteSpace([string]$machineNetwork.ServerName) -or
            [string]::IsNullOrWhiteSpace([string]$machineNetwork.CertificateThumbprint) -or
            [string]::IsNullOrWhiteSpace([string]$machineNetwork.RootCaThumbprint)) {
            throw 'The negative test requires a complete valid HTTPS fixture before hiding the machine-local file.'
        }

        # Clear inherited overrides, then deliberately repopulate the exact
        # valid machine HTTPS values as process environment variables.
        foreach ($name in $networkEnvironmentNames) {
            Remove-Item -Path ('Env:' + $name) -ErrorAction SilentlyContinue
        }
        $env:Network__Mode = [string]$machineNetwork.Mode
        $env:Network__BindAddress = [string]$machineNetwork.BindAddress
        $env:Network__Port = [string]$machineNetwork.Port
        $env:Network__ServerName = [string]$machineNetwork.ServerName
        $env:Network__CertificateThumbprint = [string]$machineNetwork.CertificateThumbprint
        $env:Network__RootCaThumbprint = [string]$machineNetwork.RootCaThumbprint
        $env:Network__ApiBaseUrl = [string]$machineNetwork.ApiBaseUrl
        $env:ASPNETCORE_ENVIRONMENT = 'Production'
        $env:DOTNET_ENVIRONMENT = 'Production'

        if (Test-Path -LiteralPath $hiddenConfigPath) {
            throw 'A stale hidden network configuration fixture exists; refusing to overwrite it.'
        }
        Move-Item -LiteralPath $networkConfigPath -Destination $hiddenConfigPath -Force
        if (-not (Test-Path -LiteralPath $hiddenConfigPath -PathType Leaf) -or
            (Test-Path -LiteralPath $networkConfigPath)) {
            throw 'The negative test could not establish an absent machine-local HTTPS configuration file.'
        }

        $process = Start-Process -FilePath $apiExe -PassThru -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
        if (-not $process.WaitForExit(12000)) {
            $startupOutput = ''
            if (Test-Path -LiteralPath $stdoutPath) { $startupOutput += Get-Content -LiteralPath $stdoutPath -Raw }
            if (Test-Path -LiteralPath $stderrPath) { $startupOutput += Get-Content -LiteralPath $stderrPath -Raw }
            $networkConfigReappeared = Test-Path -LiteralPath $networkConfigPath -PathType Leaf
            Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
            $process.WaitForExit(5000)
            throw ('The Production API continued running when its HTTPS network configuration was absent. ' +
                'MachineConfigReappeared=' + [string]$networkConfigReappeared +
                '; StartupOutput=' + $startupOutput)
        }

        $output = ''
        if (Test-Path -LiteralPath $stdoutPath) { $output += Get-Content -LiteralPath $stdoutPath -Raw }
        if (Test-Path -LiteralPath $stderrPath) { $output += Get-Content -LiteralPath $stderrPath -Raw }
        if ($process.ExitCode -eq 0 -or
            $output -notlike '*Production API startup requires the machine-local HTTPS network configuration*') {
            throw ('Production API did not fail closed with the expected startup error. ExitCode=' + $process.ExitCode + '; output=' + $output)
        }

        if (@(Get-NetTCPConnection -LocalPort 5080 -State Listen -ErrorAction SilentlyContinue).Count -gt 0 -or
            @(Get-NetTCPConnection -LocalPort 5081 -State Listen -ErrorAction SilentlyContinue).Count -gt 0) {
            throw 'An API TCP listener remained active after the Production HTTPS configuration was removed.'
        }
        Write-Host 'PASS: Production API requires a complete machine-local HTTPS configuration; generic environment overrides cannot replace the file.'
    } finally {
        if (Test-Path -LiteralPath $hiddenConfigPath) {
            Move-Item -LiteralPath $hiddenConfigPath -Destination $networkConfigPath -Force
        }
        foreach ($entry in $oldNetworkEnvironment.GetEnumerator()) {
            if ($entry.Value.Present) {
                Set-Item -Path ('Env:' + $entry.Key) -Value $entry.Value.Value
            } else {
                Remove-Item -Path ('Env:' + $entry.Key) -ErrorAction SilentlyContinue
            }
        }
        if ($null -eq $oldEnvironment) { Remove-Item Env:ASPNETCORE_ENVIRONMENT -ErrorAction SilentlyContinue }
        else { $env:ASPNETCORE_ENVIRONMENT = $oldEnvironment }
        if ($null -eq $oldDotnetEnvironment) { Remove-Item Env:DOTNET_ENVIRONMENT -ErrorAction SilentlyContinue }
        else { $env:DOTNET_ENVIRONMENT = $oldDotnetEnvironment }

        foreach ($taskState in $networkTaskStates) {
            if ($taskState.WasEnabled) {
                Enable-ScheduledTask -TaskName $taskState.Name -ErrorAction Stop | Out-Null
            } else {
                Disable-ScheduledTask -TaskName $taskState.Name -ErrorAction Stop | Out-Null
            }
        }

        Remove-Item -LiteralPath $stdoutPath -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $stderrPath -Force -ErrorAction SilentlyContinue
        Start-Service -Name $serviceName
        $restartDeadline = (Get-Date).AddSeconds(40)
        do {
            Start-Sleep -Milliseconds 500
            $service = Get-Service -Name $serviceName
        } while ($service.Status -ne 'Running' -and (Get-Date) -lt $restartDeadline)
        if ($service.Status -ne 'Running') {
            throw 'The API did not return to Running after the Production no-network-config test.'
        }
    }

    Assert-ServiceReady 'production-requires-https-config-restored'
}
function Invoke-NetworkProvisioner([string] $Label) {
    $networkScript = Join-Path $installDirectory 'Configure-MDGsmNetwork.ps1'
    $output = & $powerShell51 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $networkScript -InstallDirectory $installDirectory -RenewOnly 2>&1
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
        $serviceDiagnostics = ''
        try {
            $serviceDiagnostics = Get-ServiceFailureDiagnostics $Label
        } catch {
            $serviceDiagnostics = 'Service diagnostic collection failed: ' + $_.Exception.GetType().FullName
        }
        $serviceDiagnostics = [regex]::Replace(
            [string]$serviceDiagnostics,
            '(?im)(password|passwd|secret|token|connectionstring)\s*[:=]\s*[^;\r\n]+',
            '$1=<redacted>')
        throw ("Network provisioner failed during " + $Label + " (exit " + $exitCode + ")." +
            [Environment]::NewLine + ($output -join [Environment]::NewLine) +
            [Environment]::NewLine + '=== SERVICE START FAILURE DIAGNOSTICS ===' +
            [Environment]::NewLine + $serviceDiagnostics)
    }
    Write-Host ("PASS: automatic network provisioner completed during " + $Label + ".")
}


function Write-ExistingSetupStateBytes([string] $Path, [byte[]] $Bytes) {
    if (-not [System.IO.File]::Exists($Path) -or $null -eq $Bytes -or $Bytes.Length -eq 0) {
        throw 'The existing installer-owned Setup state file and non-empty replacement bytes are required.'
    }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw 'The Setup state fixture path is a reparse point; refusing to write through it.'
    }

    $beforeAcl = Get-Acl -LiteralPath $Path -ErrorAction Stop
    $beforeOwner = $beforeAcl.GetOwner([System.Security.Principal.SecurityIdentifier]).Value
    if ($beforeOwner -cne 'S-1-5-18' -or -not $beforeAcl.AreAccessRulesProtected) {
        throw 'The pre-existing Setup state fixture does not have the exact protected SYSTEM ownership boundary.'
    }
    $securitySections = [System.Security.AccessControl.AccessControlSections]::Access -bor
        [System.Security.AccessControl.AccessControlSections]::Owner
    $beforeSecurity = $beforeAcl.GetSecurityDescriptorSddlForm($securitySections)

    # This is a disposable CI fixture only. Open the already SYSTEM-owned file
    # and replace its bytes in place; do not File.Replace it with a temp file
    # created by the Administrator test process, because ReplaceFile preserves
    # DACLs but does not promise to preserve the original file owner.
    $stream = $null
    $openDeadline = [DateTime]::UtcNow.AddSeconds(10)
    do {
        try {
            $stream = [System.IO.File]::Open(
                $Path,
                [System.IO.FileMode]::Open,
                [System.IO.FileAccess]::Write,
                [System.IO.FileShare]::None)
        } catch [System.IO.IOException] {
            if ([DateTime]::UtcNow -ge $openDeadline) { throw }
            Start-Sleep -Milliseconds 100
        }
    } while ($null -eq $stream)
    try {
        $stream.SetLength(0)
        $stream.Write($Bytes, 0, $Bytes.Length)
        $stream.Flush($true)
    } finally {
        $stream.Dispose()
    }

    $afterAcl = Get-Acl -LiteralPath $Path -ErrorAction Stop
    $afterOwner = $afterAcl.GetOwner([System.Security.Principal.SecurityIdentifier]).Value
    $afterSecurity = $afterAcl.GetSecurityDescriptorSddlForm($securitySections)
    if ($afterOwner -cne $beforeOwner -or
        -not $afterAcl.AreAccessRulesProtected -or
        $afterSecurity -cne $beforeSecurity) {
        throw 'The Setup state fixture write changed its pre-existing SYSTEM owner or protected DACL.'
    }
}

function Restore-TestSetupLifecycleState {
    if ($null -eq $script:setupLifecycleOriginalBytes) { return }
    $statePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup\setup-state.json'
    try {
        Write-ExistingSetupStateBytes -Path $statePath -Bytes $script:setupLifecycleOriginalBytes
        $deadline = [DateTime]::UtcNow.AddMinutes(2)
        do {
            Start-Sleep -Seconds 1
            $networkPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
            $networkState = (Read-MachineLocalNetworkConfiguration -TimeoutSeconds 2).Network
            $rule = Get-NetFirewallRule -Name 'MDGsmApiHttps5081' -ErrorAction SilentlyContinue
            $bundle = Join-Path $env:PUBLIC 'Documents\MD-Gsm-Client-Connection.mdgsm.json'
        } while (([bool]$networkState.RemoteAccessEnabled -or $null -ne $rule -or (Test-Path -LiteralPath $bundle)) -and [DateTime]::UtcNow -lt $deadline)
        if ([bool]$networkState.RemoteAccessEnabled -or $null -ne $rule -or (Test-Path -LiteralPath $bundle)) {
            throw 'The LocalSystem network re-evaluation task did not close remote exposure after restoring the incomplete real Setup state.'
        }
        Write-Host 'PASS: restoring the genuine OwnerBound-only Central Setup state automatically returned the server to HTTPS loopback-only mode.'
    } finally {
        [System.Array]::Clear($script:setupLifecycleOriginalBytes, 0, $script:setupLifecycleOriginalBytes.Length)
        $script:setupLifecycleOriginalBytes = $null
    }
}

function Invoke-SetupCompletionNetworkActivationTest {
    $statePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup\setup-state.json'
    $networkPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $bundlePath = Join-Path $env:PUBLIC 'Documents\MD-Gsm-Client-Connection.mdgsm.json'
    $script:setupLifecycleOriginalBytes = [System.IO.File]::ReadAllBytes($statePath)
    try {
        $initialState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        $initialNetwork = (Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15).Network
        $initialRule = Get-NetFirewallRule -Name 'MDGsmApiHttps5081' -ErrorAction SilentlyContinue
        $installationId = [string]$initialState.InstallationId
        $setupOperationId = [string]$initialState.SetupOperationId
        $ownerReceipt = $initialState.Receipts.OwnerBound
        if ([string]$initialState.Status -cne 'OwnerBound' -or
            $null -eq $ownerReceipt -or
            [string]$ownerReceipt.Status -cne 'Committed' -or
            [string]$ownerReceipt.InstallationId -cne $installationId -or
            [string]$ownerReceipt.SetupOperationId -cne $setupOperationId -or
            [string]$ownerReceipt.ReceiptId -cne $setupOperationId -or
            [Guid]::Empty -eq [Guid]::Parse([string]$ownerReceipt.AccountId) -or
            $null -ne $initialState.Receipts.OrganizationCreated -or
            $null -ne $initialState.Receipts.InitialFiscalPeriodCreated) {
            throw 'The network-gate test requires the genuine OwnerBound receipt and no Organization/FiscalPeriod receipts.'
        }
        if ([bool]$initialNetwork.RemoteAccessEnabled -or
            [string]$initialNetwork.BindAddress -cne '127.0.0.1' -or
            $null -ne $initialRule -or
            (Test-Path -LiteralPath $bundlePath)) {
            throw 'The genuine OwnerBound receipt alone opened LAN access before Organization and FiscalPeriod receipts existed.'
        }

        $createdAt = [DateTimeOffset]::UtcNow.ToString('O')
        $ownerAccountId = [string]$ownerReceipt.AccountId
        $organizationReceiptId = '018f0000-0000-7000-8000-000000000091'
        $fiscalPeriodReceiptId = '018f0000-0000-7000-8000-000000000092'
        $completedReceiptId = '018f0000-0000-7000-8000-000000000093'
        $organizationId = '018f0000-0000-7000-8000-000000000094'
        $organizationUnitId = '018f0000-0000-7000-8000-000000000095'
        $branchId = '018f0000-0000-7000-8000-000000000096'
        $warehouseId = '018f0000-0000-7000-8000-000000000097'
        $branchAssignmentId = '018f0000-0000-7000-8000-000000000098'
        $warehouseAssignmentId = '018f0000-0000-7000-8000-000000000099'
        $fiscalPeriodId = '018f0000-0000-7000-8000-00000000009a'
        $organizationFingerprint = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
        $fiscalPeriodFingerprint = 'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc'
        $completedFingerprint = 'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd'

        # Build a complete disposable v2 lifecycle fixture. The privileged network
        # task independently validates the owner-issued receipt, every module
        # receipt, resource continuity and the Platform Completed projection.
        $initialState.SchemaVersion = 2
        $initialState.Version = 8
        $initialState.PendingAttempt = $null
        $initialState.RecoveryCode = $null
        $initialState.RecoveryReason = $null
        $initialState.Status = 'Completed'
        $initialState.UpdatedAtUtc = $createdAt
        $initialState.CompletedAtUtc = $createdAt
        $initialState.Receipts = [pscustomobject][ordered]@{
            OwnerBound = $ownerReceipt
            OrganizationCreated = [pscustomobject][ordered]@{
                Status = 'Committed'; InstallationId = $installationId; SetupOperationId = $setupOperationId
                Owner = 'Organization'; ReceiptId = $organizationReceiptId; ModuleReceiptId = $organizationReceiptId
                PayloadFingerprint = $organizationFingerprint; CommittedAtUtc = $createdAt; CreatedAtUtc = $createdAt
                OrganizationId = $organizationId; OrganizationUnitId = $organizationUnitId
                BranchId = $branchId; WarehouseId = $warehouseId; OwnerAccountId = $ownerAccountId
                AccountBranchAssignmentId = $branchAssignmentId; AccountWarehouseAssignmentId = $warehouseAssignmentId
                ResourceReferences = [pscustomobject][ordered]@{
                    AccountId = $ownerAccountId; OrganizationId = $organizationId
                    OrganizationUnitId = $organizationUnitId; BranchId = $branchId; WarehouseId = $warehouseId
                    OwnerAccountId = $ownerAccountId; AccountBranchAssignmentId = $branchAssignmentId
                    AccountWarehouseAssignmentId = $warehouseAssignmentId
                }
            }
            InitialFiscalPeriodCreated = [pscustomobject][ordered]@{
                Status = 'Committed'; InstallationId = $installationId; SetupOperationId = $setupOperationId
                Owner = 'Accounting'; ReceiptId = $fiscalPeriodReceiptId; ModuleReceiptId = $fiscalPeriodReceiptId
                PayloadFingerprint = $fiscalPeriodFingerprint; CommittedAtUtc = $createdAt; CreatedAtUtc = $createdAt
                OrganizationId = $organizationId; FiscalPeriodId = $fiscalPeriodId
                ResourceReferences = [pscustomobject][ordered]@{
                    OrganizationId = $organizationId; FiscalPeriodId = $fiscalPeriodId
                }
            }
            Completed = [pscustomobject][ordered]@{
                Status = 'Committed'; InstallationId = $installationId; SetupOperationId = $setupOperationId
                Owner = 'Platform'; ReceiptId = $completedReceiptId; ModuleReceiptId = $completedReceiptId
                PayloadFingerprint = $completedFingerprint; CommittedAtUtc = $createdAt; CreatedAtUtc = $createdAt
                AccountId = $ownerAccountId; OwnerAccountId = $ownerAccountId
                OrganizationId = $organizationId; OrganizationUnitId = $organizationUnitId
                BranchId = $branchId; WarehouseId = $warehouseId
                AccountBranchAssignmentId = $branchAssignmentId
                AccountWarehouseAssignmentId = $warehouseAssignmentId
                FiscalPeriodId = $fiscalPeriodId
                ResourceReferences = [pscustomobject][ordered]@{
                    AccountId = $ownerAccountId; OwnerAccountId = $ownerAccountId
                    OrganizationId = $organizationId; OrganizationUnitId = $organizationUnitId
                    BranchId = $branchId; WarehouseId = $warehouseId
                    AccountBranchAssignmentId = $branchAssignmentId
                    AccountWarehouseAssignmentId = $warehouseAssignmentId
                    FiscalPeriodId = $fiscalPeriodId
                }
            }
        }

        # These are disposable CI receipts only. Update the existing SYSTEM-owned
        # state file in place so the synthetic fixture cannot change its owner/DACL.
        # No business rows or production SQL are created by this network-gate test.
        $completedStateBytes = [System.Text.UTF8Encoding]::new($false).GetBytes(
            ($initialState | ConvertTo-Json -Depth 12))
        try {
            Write-ExistingSetupStateBytes -Path $statePath -Bytes $completedStateBytes
        } finally {
            [System.Array]::Clear($completedStateBytes, 0, $completedStateBytes.Length)
        }

        # RemoteAccessEnabled is written before the public bundle, firewall rule,
        # service restart and HTTPS health probe. It is not a completion signal.
        # Wait for the complete fixed SYSTEM task and every externally visible
        # activation artifact before evaluating the disposable receipt fixture.
        $activationDeadline = [DateTime]::UtcNow.AddMinutes(5)
        $networkState = $null
        $firewallRule = $null
        $bundleReady = $false
        $taskState = 'Unknown'
        $taskResult = [uint32]::MaxValue
        $taskLastRun = 'unknown'
        $networkReady = $false
        $taskCompletedSuccessfully = $false
        do {
            Start-Sleep -Seconds 1

            try {
                $networkState = (Read-MachineLocalNetworkConfiguration -TimeoutSeconds 2).Network
            } catch {
                $networkState = $null
            }
            $networkReady = ($null -ne $networkState -and
                [bool]$networkState.RemoteAccessEnabled -and
                [string]$networkState.BindAddress -ne '127.0.0.1')
            $firewallRule = Get-NetFirewallRule -Name 'MDGsmApiHttps5081' -ErrorAction SilentlyContinue
            $bundleReady = Test-Path -LiteralPath $bundlePath -PathType Leaf

            try {
                $task = Get-ScheduledTask -TaskName 'MD-Gsm Setup Network Reconcile' -ErrorAction Stop
                $taskInfo = Get-ScheduledTaskInfo -TaskName 'MD-Gsm Setup Network Reconcile' -ErrorAction Stop
                $taskState = [string]$task.State
                $taskResult = [uint32]$taskInfo.LastTaskResult
                $taskLastRun = $taskInfo.LastRunTime.ToUniversalTime().ToString('o')
                $taskCompletedSuccessfully = ($taskState -eq 'Ready' -and $taskResult -eq 0)
            } catch {
                $taskState = 'QueryFailed:' + $_.Exception.GetType().Name
                $taskResult = [uint32]::MaxValue
                $taskCompletedSuccessfully = $false
            }
        } while ((-not $networkReady -or
            $null -eq $firewallRule -or
            -not $bundleReady -or
            -not $taskCompletedSuccessfully) -and
            [DateTime]::UtcNow -lt $activationDeadline)

        if (-not $networkReady -or
            $null -eq $firewallRule -or
            -not $bundleReady -or
            -not $taskCompletedSuccessfully) {
            $taskDiagnostic = 'State=' + $taskState +
                '; LastTaskResult=0x' + $taskResult.ToString('X8') +
                '; LastRunTime=' + $taskLastRun
            $networkDiagnostic = if ($null -eq $networkState) {
                'NetworkState=Unavailable'
            } else {
                'RemoteAccessEnabled=' + [string][bool]$networkState.RemoteAccessEnabled +
                    '; BindAddress=' + [string]$networkState.BindAddress
            }
            $networkLog = Join-Path $env:ProgramData 'MD-Gsm\Network\network-setup.log'
            $networkLogTail = if (Test-Path -LiteralPath $networkLog -PathType Leaf) {
                (Get-Content -LiteralPath $networkLog -Tail 16 -ErrorAction SilentlyContinue) -join ' | '
            } else {
                '<missing>'
            }
            throw ('The fixed LocalSystem task did not complete the LAN activation contract for the disposable matching receipts fixture. ' +
                $taskDiagnostic +
                '; FirewallPresent=' + [string]($null -ne $firewallRule) +
                '; BundlePresent=' + [string]$bundleReady +
                '; ' + $networkDiagnostic +
                '; NetworkLogTail=' + $networkLogTail)
        }
        Assert-ServiceReady 'synthetic-setup-completion-network-activation'
        Write-Host 'PASS: a changed Central Setup lifecycle file triggered the fixed LocalSystem task; the genuine OwnerBound receipt was preserved and only disposable Organization/FiscalPeriod receipts completed the three-receipt network fixture. No business records or production SQL were created.'
    } catch {
        try { Restore-TestSetupLifecycleState } catch { }
        throw
    }
}

function Invoke-PublicNetworkFallbackTest {
    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $before = Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15
    $interfaceAlias = [string]$before.Network.InterfaceAlias
    if ([string]::IsNullOrWhiteSpace($interfaceAlias) -or -not [bool]$before.Network.RemoteAccessEnabled) {
        throw 'Cannot run Public-profile fallback proof because the initial setup did not select a private interface.'
    }
    $selectedAddress = Get-NetIPAddress -IPAddress ([string]$before.Network.BindAddress) -AddressFamily IPv4 -ErrorAction Stop |
        Where-Object { $_.InterfaceAlias -eq $interfaceAlias } | Select-Object -First 1
    if ($null -eq $selectedAddress) { throw 'The selected network interface no longer owns the API bind address.' }
    $interfaceIndex = [int]$selectedAddress.InterfaceIndex
    $profile = Get-NetConnectionProfile -InterfaceIndex $interfaceIndex -ErrorAction Stop | Select-Object -First 1
    if ($null -eq $profile -or $profile.NetworkCategory -ne 'Private') {
        throw 'CI fallback test expected the selected runner interface to be Private.'
    }

    try {
        Set-NetConnectionProfile -InterfaceIndex $interfaceIndex -NetworkCategory Public -ErrorAction Stop
        Invoke-NetworkProvisioner 'Public-profile fallback'

        $fallback = (Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15).Network
        if ([bool]$fallback.RemoteAccessEnabled -or $fallback.BindAddress -ne '127.0.0.1' -or
            $fallback.ServerName -ne '127.0.0.1' -or
            -not [string]::IsNullOrWhiteSpace([string]$fallback.NetworkCidr)) {
            throw 'The installer did not fail closed to HTTPS loopback on a Public network profile.'
        }
        if (Get-NetFirewallRule -Name 'MDGsmApiHttps5081' -ErrorAction SilentlyContinue) {
            throw 'The installer retained an inbound HTTPS firewall rule on a Public network.'
        }
        if (Test-Path -LiteralPath (Join-Path $env:PUBLIC 'Documents\MD-Gsm-Client-Connection.mdgsm.json')) {
            throw 'The installer exported a client connection bundle while the selected network was Public.'
        }

        $listener = @(Get-NetTCPConnection -LocalPort 5081 -State Listen -ErrorAction Stop)
        if ($listener.Count -ne 1 -or $listener[0].LocalAddress -ne '127.0.0.1') {
            throw 'The Public-profile fallback left a non-loopback HTTPS listener active.'
        }
        $fallbackUri = [Uri]$fallback.ApiBaseUrl
        $live = Invoke-WebRequest -UseBasicParsing -Uri ([Uri]::new($fallbackUri, 'health/live').AbsoluteUri) -TimeoutSec 8
        if ($live.StatusCode -ne 200) { throw 'The loopback-only HTTPS service did not remain healthy after Public-profile fallback.' }
        Write-Host 'PASS: Public Windows network profile automatically removed remote firewall/bundle exposure and retained loopback-only HTTPS.'
    } finally {
        Set-NetConnectionProfile -InterfaceIndex $interfaceIndex -NetworkCategory Private -ErrorAction Stop
        Invoke-NetworkProvisioner 'Private-profile recovery'
    }

    $restored = (Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15).Network
    if (-not [bool]$restored.RemoteAccessEnabled -or
        $restored.BindAddress -ne [string]$before.Network.BindAddress -or
        $restored.NetworkCidr -ne [string]$before.Network.NetworkCidr -or
        -not (Test-Path -LiteralPath (Join-Path $env:PUBLIC 'Documents\MD-Gsm-Client-Connection.mdgsm.json'))) {
        throw 'The installer did not restore the original scoped HTTPS configuration after returning to a Private network.'
    }
    Assert-ServiceReady 'private-profile-recovery'
    $ruleBeforeRepeat = @(Get-NetFirewallRule -PolicyStore ActiveStore -Name 'MDGsmApiHttps5081' -ErrorAction Stop)
    if ($ruleBeforeRepeat.Count -ne 1 -or
        [string]::IsNullOrWhiteSpace([string]$ruleBeforeRepeat[0].InstanceID)) {
        throw 'Private-profile recovery did not leave exactly one identifiable ActiveStore HTTPS rule.'
    }
    $ruleInstanceBeforeRepeat = [string]$ruleBeforeRepeat[0].InstanceID

    # A Completed Setup service restart can queue another fixed SYSTEM
    # reconciliation. A repeat with identical receipts/profile/scope must be
    # idempotent and preserve the same Windows Firewall rule instance.
    Invoke-NetworkProvisioner 'Idempotent private-profile revalidation'
    $ruleAfterRepeat = @(Get-NetFirewallRule -PolicyStore ActiveStore -Name 'MDGsmApiHttps5081' -ErrorAction Stop)
    if ($ruleAfterRepeat.Count -ne 1 -or
        [string]$ruleAfterRepeat[0].InstanceID -cne $ruleInstanceBeforeRepeat) {
        throw 'An idempotent private-network reconciliation recreated or replaced the already-exact HTTPS firewall rule.'
    }
    Assert-ServiceReady 'idempotent-private-profile-revalidation'
    Write-Host 'PASS: repeated exact network reconciliation preserved the same ActiveStore firewall rule instance.'
}
function Invoke-ClientOnlyInstallerTest {
    $apiServiceBefore = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
    $postgresServiceBefore = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
    if ($null -eq $apiServiceBefore -or $apiServiceBefore.State -ne 'Running' -or
        $null -eq $postgresServiceBefore -or $postgresServiceBefore.Status -ne 'Running') {
        throw 'The central API and PostgreSQL must be running before the client-only installation test.'
    }

    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $network = (Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15).Network
    if (-not [bool]$network.RemoteAccessEnabled) {
        throw 'CI did not provide one unambiguous Private/Domain network; remote HTTPS client acceptance cannot be proven.'
    }

    $bundlePath = Join-Path $env:PUBLIC 'Documents\MD-Gsm-Client-Connection.mdgsm.json'
    if (-not (Test-Path -LiteralPath $bundlePath -PathType Leaf)) {
        throw 'The central server did not export its public client connection bundle.'
    }
    $bundle = Get-Content -LiteralPath $bundlePath -Raw | ConvertFrom-Json
    if ($bundle.apiBaseUrl -ne $network.ApiBaseUrl -or
        [string]::IsNullOrWhiteSpace([string]$bundle.rootCaCertificateBase64)) {
        throw 'The client bundle does not match the detected central HTTPS endpoint or its public root CA.'
    }

    # Exercise first-time client trust establishment: remove only the public CA
    # trust entry (the non-exportable signing private key remains in LocalMachine\\My).
    $rootBytes = [Convert]::FromBase64String([string]$bundle.rootCaCertificateBase64)
    $rootCertificate = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new([byte[]]$rootBytes)
    $rootStore = [System.Security.Cryptography.X509Certificates.X509Store]::new(
        [System.Security.Cryptography.X509Certificates.StoreName]::Root,
        [System.Security.Cryptography.X509Certificates.StoreLocation]::LocalMachine)
    try {
        $rootStore.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadWrite)
        $trusted = $rootStore.Certificates.Find(
            [System.Security.Cryptography.X509Certificates.X509FindType]::FindByThumbprint,
            [string]$bundle.rootCaThumbprint, $false)
        if ($trusted.Count -ne 1) { throw 'The central server root CA was not installed exactly once before client bootstrap testing.' }
        $rootStore.Remove($trusted[0])
    } finally {
        $rootStore.Close()
        $rootCertificate.Dispose()
        [Array]::Clear($rootBytes, 0, $rootBytes.Length)
    }

    $clientDirectory = Join-Path $env:ProgramFiles 'MD-Gsm-ClientTest'
    $clientUninstaller = Join-Path $clientDirectory 'unins000.exe'
    $resolvedClientInstaller = (Resolve-Path -LiteralPath $ClientInstallerPath).Path
    $log = Join-Path $env:TEMP 'MD-Gsm-Client-Install.log'
    $oldConnectionFile = $env:MDGSM_CLIENT_CONNECTION_FILE
    $oldApiServicePid = [uint32]$apiServiceBefore.ProcessId
    $oldDatabaseConnectionHash = (Get-FileHash -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi') -Algorithm SHA256).Hash
    try {
        $env:MDGSM_CLIENT_CONNECTION_FILE = $bundlePath
        $arguments = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /DIR="' +
            $clientDirectory + '" /LOG="' + $log + '"'
        $process = Start-Process -FilePath $resolvedClientInstaller -ArgumentList $arguments -Wait -PassThru
        if ($null -eq $process -or $process.ExitCode -ne 0) {
            $tail = if (Test-Path -LiteralPath $log) { (Get-Content -LiteralPath $log -Tail 80) -join [Environment]::NewLine } else { 'No Inno Setup log was created.' }
            throw ("The client-only installer failed in unattended CI mode." + [Environment]::NewLine + $tail)
        }
        if (-not (Test-Path -LiteralPath (Join-Path $clientDirectory 'MDGsm.Desktop.exe') -PathType Leaf)) {
            throw 'Client-only setup did not install the Desktop executable.'
        }
        if (Test-Path -LiteralPath (Join-Path $clientDirectory 'Api')) {
            throw 'Client-only setup incorrectly installed central API files.'
        }

        $clientConfig = Get-Content -LiteralPath (Join-Path $clientDirectory 'appsettings.json') -Raw | ConvertFrom-Json
        if ($clientConfig.Api.BaseUrl -ne [string]$network.ApiBaseUrl) {
            throw 'Client-only setup did not persist the verified central HTTPS API endpoint.'
        }
        $rootStore.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadOnly)
        $trustedAfterImport = $rootStore.Certificates.Find(
            [System.Security.Cryptography.X509Certificates.X509FindType]::FindByThumbprint,
            [string]$bundle.rootCaThumbprint, $false)
        if ($trustedAfterImport.Count -ne 1) {
            throw 'Client setup did not install the exact public root CA into LocalMachine Root.'
        }
        $rootStore.Close()

        $apiServiceAfter = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
        $postgresServiceAfter = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
        if ($null -eq $apiServiceAfter -or $apiServiceAfter.State -ne 'Running' -or
            [uint32]$apiServiceAfter.ProcessId -ne $oldApiServicePid -or
            $null -eq $postgresServiceAfter -or $postgresServiceAfter.Status -ne 'Running') {
            throw 'Client-only installation changed or stopped the central API or PostgreSQL service.'
        }
        if ((Get-FileHash -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi') -Algorithm SHA256).Hash -ne $oldDatabaseConnectionHash) {
            throw 'Client-only installation changed the central database credential.'
        }

        # HTTP downgrade must be rejected before trust/configuration changes.
        $downgradeBundle = [ordered]@{
            schemaVersion = $bundle.schemaVersion
            apiBaseUrl = ([string]$bundle.apiBaseUrl -replace '^https:', 'http:')
            rootCaThumbprint = $bundle.rootCaThumbprint
            rootCaSubject = $bundle.rootCaSubject
            rootCaNotAfterUtc = $bundle.rootCaNotAfterUtc
            rootCaCertificateBase64 = $bundle.rootCaCertificateBase64
        }
        $downgradePath = Join-Path $env:TEMP 'MD-Gsm-Client-Downgrade-Test.json'
        [System.IO.File]::WriteAllText($downgradePath, ($downgradeBundle | ConvertTo-Json -Depth 4), [System.Text.UTF8Encoding]::new($false))
        $importer = Join-Path $clientDirectory 'Import-MDGsmClientConnection.ps1'
        $negativeOutput = & $powerShell51 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $importer -ConnectionFile $downgradePath -InstallDirectory $clientDirectory 2>&1
        $negativeExitCode = $LASTEXITCODE
        Remove-Item -LiteralPath $downgradePath -Force -ErrorAction SilentlyContinue
        if ($negativeExitCode -eq 0) {
            throw 'The client trust importer accepted an HTTP downgrade endpoint.'
        }
        Write-Host 'PASS: client trust importer rejected an HTTP downgrade endpoint.'

        # The importer must also reject malformed and expired trust anchors before
        # changing the client endpoint or machine certificate store.
        $importer = Join-Path $clientDirectory 'Import-MDGsmClientConnection.ps1'
        $invalidBundle = [ordered]@{
            schemaVersion = $bundle.schemaVersion
            apiBaseUrl = $bundle.apiBaseUrl
            rootCaThumbprint = $bundle.rootCaThumbprint
            rootCaSubject = $bundle.rootCaSubject
            rootCaCertificateBase64 = [Convert]::ToBase64String([byte[]]@(1, 2, 3, 4))
        }
        $invalidBundlePath = Join-Path $env:TEMP 'MD-Gsm-Invalid-Certificate-Test.json'
        [System.IO.File]::WriteAllText($invalidBundlePath, ($invalidBundle | ConvertTo-Json -Depth 4), [System.Text.UTF8Encoding]::new($false))
        Invoke-ExpectedImporterFailure $importer $invalidBundlePath $clientDirectory 'a malformed X.509 root certificate'
        Remove-Item -LiteralPath $invalidBundlePath -Force -ErrorAction SilentlyContinue

        $expiredRoot = New-SelfSignedCertificate -Type Custom -Subject 'CN=MD-Gsm Internal API Root CA' -CertStoreLocation Cert:\CurrentUser\My -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 -KeyUsage CertSign, CRLSign -KeyExportPolicy Exportable -NotBefore (Get-Date).AddDays(-30) -NotAfter (Get-Date).AddDays(-1) -TextExtension @('2.5.29.19={critical}{text}ca=1&pathlength=0')
        $expiredBundle = [ordered]@{
            schemaVersion = $bundle.schemaVersion
            apiBaseUrl = $bundle.apiBaseUrl
            rootCaThumbprint = $expiredRoot.Thumbprint
            rootCaSubject = $expiredRoot.Subject
            rootCaNotAfterUtc = $expiredRoot.NotAfter.ToUniversalTime().ToString('o')
            rootCaCertificateBase64 = [Convert]::ToBase64String($expiredRoot.RawData)
        }
        $expiredBundlePath = Join-Path $env:TEMP 'MD-Gsm-Expired-Certificate-Test.json'
        [System.IO.File]::WriteAllText($expiredBundlePath, ($expiredBundle | ConvertTo-Json -Depth 4), [System.Text.UTF8Encoding]::new($false))
        Invoke-ExpectedImporterFailure $importer $expiredBundlePath $clientDirectory 'an expired root certificate'
        Remove-Item -LiteralPath $expiredBundlePath -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath ("Cert:\CurrentUser\My\" + $expiredRoot.Thumbprint) -Force -ErrorAction SilentlyContinue

        $sha1Root = New-SelfSignedCertificate -Type Custom -Subject 'CN=MD-Gsm Internal API Root CA' -CertStoreLocation Cert:\CurrentUser\My -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA1 -KeyUsage CertSign, CRLSign -KeyExportPolicy Exportable -NotAfter (Get-Date).AddYears(5) -TextExtension @('2.5.29.19={critical}{text}ca=1&pathlength=0')
        $sha1RootBundle = [ordered]@{
            schemaVersion = $bundle.schemaVersion
            apiBaseUrl = $bundle.apiBaseUrl
            rootCaThumbprint = $sha1Root.Thumbprint
            rootCaSubject = $sha1Root.Subject
            rootCaNotAfterUtc = $sha1Root.NotAfter.ToUniversalTime().ToString('o')
            rootCaCertificateBase64 = [Convert]::ToBase64String($sha1Root.RawData)
        }
        $sha1RootBundlePath = Join-Path $env:TEMP 'MD-Gsm-SHA1-Root-Test.json'
        [System.IO.File]::WriteAllText($sha1RootBundlePath, ($sha1RootBundle | ConvertTo-Json -Depth 4), [System.Text.UTF8Encoding]::new($false))
        Invoke-ExpectedImporterFailure $importer $sha1RootBundlePath $clientDirectory 'a SHA-1-signed Root CA'
        Remove-Item -LiteralPath $sha1RootBundlePath -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath ("Cert:\CurrentUser\My\" + $sha1Root.Thumbprint) -Force -ErrorAction SilentlyContinue

        # The default platform TLS stack must reject all certificate and network failures.
        Invoke-TlsNegativeProbes ([string]$bundle.rootCaThumbprint)

        if (-not (Test-Path -LiteralPath $clientUninstaller -PathType Leaf)) {
            throw 'Client-only setup did not create its uninstaller.'
        }
        $uninstall = Start-Process -FilePath $clientUninstaller -ArgumentList '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' -Wait -PassThru
        if ($null -eq $uninstall -or $uninstall.ExitCode -ne 0 -or (Test-Path -LiteralPath $clientDirectory)) {
            throw 'Client-only uninstall did not remove its Program Files client directory.'
        }
        Write-Host 'PASS: client-only install imported public CA trust, verified HTTPS hostname and API identity, rejected HTTP downgrade, and left central services/database untouched.'
    }
    finally {
        if ($null -eq $oldConnectionFile) { Remove-Item Env:MDGSM_CLIENT_CONNECTION_FILE -ErrorAction SilentlyContinue }
        else { $env:MDGSM_CLIENT_CONNECTION_FILE = $oldConnectionFile }
        if (Test-Path -LiteralPath $clientUninstaller) {
            Start-Process -FilePath $clientUninstaller -ArgumentList '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' -Wait -PassThru | Out-Null
        }
        try { $rootStore.Close() } catch { }
        $rootStore.Dispose()
    }
}


function Get-TestPostgreSqlSystemIdentifier([string] $DataDirectory) {
    $controlDataPath = Join-Path (Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18') 'bin\pg_controldata.exe'
    if (-not (Test-Path -LiteralPath $controlDataPath -PathType Leaf)) {
        throw 'pg_controldata is missing while verifying the interrupted PostgreSQL cluster.'
    }
    $controlData = & $controlDataPath $DataDirectory 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw ('pg_controldata could not read the interrupted PostgreSQL cluster: ' + ($controlData -join ' '))
    }
    $match = [regex]::Match(
        ($controlData -join [Environment]::NewLine),
        '(?m)^\s*Database system identifier:\s*(\d{10,20})\s*$')
    if (-not $match.Success) {
        throw 'The interrupted PostgreSQL cluster has no valid on-disk system identifier.'
    }
    return $match.Groups[1].Value
}

function Invoke-TestO46SystemCli {
    param(
        [Parameter(Mandatory = $true)][string] $ApiPath,
        [Parameter(Mandatory = $true)][string] $Command,
        [Parameter(Mandatory = $true)][string[]] $Arguments
    )

    $root = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\O46\SystemTasks'
    New-Item -ItemType Directory -Path $root -Force | Out-Null
    $icacls = Join-Path $env:windir 'System32\icacls.exe'
    & $icacls $root '/inheritance:r' '/grant:r' '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw 'The test could not restrict the O-46 SYSTEM task directory.'
    }

    $id = [Guid]::NewGuid().ToString('N')
    $taskName = 'MDGsmO46-CI-' + $id
    $payloadPath = Join-Path $root ($id + '.payload.json')
    $resultPath = Join-Path $root ($id + '.result.json')
    $runnerPath = Join-Path $root ($id + '.runner.ps1')
    $powershell = Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $payload = [ordered]@{
        Api = [System.IO.Path]::GetFullPath($ApiPath)
        Command = $Command
        Arguments = @($Arguments)
        Result = $resultPath
    }
    [System.IO.File]::WriteAllText(
        $payloadPath,
        ($payload | ConvertTo-Json -Depth 4 -Compress),
        [System.Text.UTF8Encoding]::new($false))

    $runner = @'
param([string]$PayloadPath)
$ErrorActionPreference = 'Stop'
$p = Get-Content -LiteralPath $PayloadPath -Raw | ConvertFrom-Json
$argsList = @([string]$p.Command) + @($p.Arguments | ForEach-Object { [string]$_ })
try {
    $out = & ([string]$p.Api) @argsList 2>&1
    $result = [ordered]@{
        ExitCode = [int]$LASTEXITCODE
        Output = @($out | ForEach-Object { [string]$_ })
        ErrorType = $null
    }
} catch {
    $result = [ordered]@{
        ExitCode = 9009
        Output = @()
        ErrorType = $_.Exception.GetType().Name
    }
}
$tmp = [string]$p.Result + '.tmp'
[System.IO.File]::WriteAllText(
    $tmp,
    ($result | ConvertTo-Json -Depth 4 -Compress),
    [System.Text.UTF8Encoding]::new($false))
Move-Item -LiteralPath $tmp -Destination ([string]$p.Result) -Force
exit [int]$result.ExitCode
'@
    [System.IO.File]::WriteAllText($runnerPath, $runner, [System.Text.UTF8Encoding]::new($false))

    $action = New-ScheduledTaskAction -Execute $powershell -Argument (
        '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $runnerPath +
        '" -PayloadPath "' + $payloadPath + '"')
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 5)
    $registered = $false
    try {
        Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal -Settings $settings -Description 'One-time MD-Gsm O-46 Windows integration-test operation.' -Force | Out-Null
        $registered = $true
        Start-ScheduledTask -TaskName $taskName -ErrorAction Stop
        $deadline = [DateTime]::UtcNow.AddMinutes(2)
        while (-not (Test-Path -LiteralPath $resultPath -PathType Leaf) -and [DateTime]::UtcNow -lt $deadline) {
            Start-Sleep -Milliseconds 500
        }
        if (-not (Test-Path -LiteralPath $resultPath -PathType Leaf)) {
            $info = Get-ScheduledTaskInfo -TaskName $taskName -ErrorAction SilentlyContinue
            $code = if ($null -eq $info) { 'unknown' } else { ('0x{0:X8}' -f [uint32]$info.LastTaskResult) }
            throw ('The O-46 SYSTEM test task timed out; Scheduler result=' + $code + '.')
        }

        $result = Get-Content -LiteralPath $resultPath -Raw | ConvertFrom-Json
        if ([int]$result.ExitCode -ne 0) {
            $kind = [string]$result.ErrorType
            if ([string]::IsNullOrWhiteSpace($kind)) { $kind = 'NativeProcessFailure' }
            throw ('The O-46 SYSTEM test command failed (' + $kind + ', exit ' + [int]$result.ExitCode + ').')
        }
        return [string[]]@($result.Output | ForEach-Object { [string]$_ })
    }
    finally {
        if ($registered) {
            $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
            if ($null -ne $task -and $task.State -eq 'Running') {
                Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
            }
            Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
        }
        foreach ($file in @($payloadPath, $resultPath, $runnerPath)) {
            if (Test-Path -LiteralPath $file -PathType Leaf) {
                Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

function Invoke-LegacyStateResumeRegression {
    Write-Host '== Regression: fresh PostgreSQL provisioning rolls back on SQL failure; legacy ready State resumes without cluster reinitialization =='
    $provisioningRoot = Join-Path $env:ProgramData 'MD-Gsm\Provisioning'
    $postgresDataRoot = Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18'
    $dataDirectory = Join-Path $postgresDataRoot 'data'
    $pgInstallRoot = Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18'
    $statePath = Join-Path (Join-Path $provisioningRoot 'PostgreSQL') 'cluster-state.json'
    $connectionFile = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
    $postgresServiceName = 'MDGsmPostgreSQL18'
    $apiServiceName = 'MDGsmApi'
    $archivePath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\artifacts\dependencies\postgresql-18.7-2-windows-x64-binaries.zip'))
    $provisionerPath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\installer\Provision-MDGsmCentralDatabase.ps1'))
    $sourceProvisioningDirectory = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\database\provisioning'))
    $sourceOperationsDirectory = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\database\operations'))
    $testRoot = Join-Path $env:TEMP ('MDGsm-FreshProvisioning-Rollback-' + [Guid]::NewGuid().ToString('N'))
    $sourceSqlDirectory = Join-Path $testRoot 'complete-sql-bundle'
    $migratorPath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\artifacts\windows-publish\migrator\MDGsm.DbMigrator.exe'))
    $migrationSetupScript = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\installer\Apply-MDGsmApplicationMigrations.ps1'))
    $migrationCredentialFile = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Migration\migration-login.dpapi'
    $missingSqlDirectory = Join-Path $testRoot 'missing-sql'
    $invalidSqlDirectory = Join-Path $testRoot 'invalid-sql'
    $forbiddenPaths = @($provisioningRoot, $postgresDataRoot, $pgInstallRoot, $connectionFile)
    $legacyFixtureServiceCreated = $false
    $legacyFixtureStateCreated = $false

    foreach ($path in @($provisioningRoot, $postgresDataRoot, $pgInstallRoot, $connectionFile, $migrationCredentialFile)) {
        if (Test-Path -LiteralPath $path) {
            throw ('Fresh-provisioning rollback regression requires an untouched runner; refusing to alter pre-existing path: ' + $path)
        }
    }
    foreach ($serviceName in @($postgresServiceName, $apiServiceName)) {
        if ($null -ne (Get-Service -Name $serviceName -ErrorAction SilentlyContinue)) {
            throw ('Fresh-provisioning rollback regression requires no pre-existing product service: ' + $serviceName)
        }
    }
    foreach ($requiredPath in @($archivePath, $provisionerPath, $migratorPath, $migrationSetupScript,
            (Join-Path $sourceProvisioningDirectory '0000-create-database.sql'),
            (Join-Path $sourceProvisioningDirectory '0001-create-runtime-group.sql'),
            (Join-Path $sourceProvisioningDirectory '0002-create-api-login.sql'),
            (Join-Path $sourceProvisioningDirectory '0003-grant-connect.sql'),
            (Join-Path $sourceOperationsDirectory 'identityaccess-runtime-role-grants.sql'),
            (Join-Path $sourceOperationsDirectory 'organization-first-run-runtime-role-grants.sql'),
            (Join-Path $sourceOperationsDirectory 'accounting-first-run-runtime-role-grants.sql'),
            (Join-Path $sourceOperationsDirectory 'auditsecurity-runtime-role-grants.sql'))) {
        if (-not (Test-Path -LiteralPath $requiredPath -PathType Leaf)) {
            throw ('A required regression input is missing: ' + $requiredPath)
        }
    }

    New-Item -ItemType Directory -Path $sourceSqlDirectory -Force | Out-Null
    Copy-Item -Path (Join-Path $sourceProvisioningDirectory '*') -Destination $sourceSqlDirectory -Force
    New-Item -ItemType Directory -Path $missingSqlDirectory -Force | Out-Null
    New-Item -ItemType Directory -Path $invalidSqlDirectory -Force | Out-Null
    Copy-Item -Path (Join-Path $sourceSqlDirectory '*') -Destination $missingSqlDirectory -Force
    Copy-Item -Path (Join-Path $sourceSqlDirectory '*') -Destination $invalidSqlDirectory -Force

    try {
        # Missing SQL must fail before PostgreSQL binaries, service, state or
        # credentials are created.
        Remove-Item -LiteralPath (Join-Path $missingSqlDirectory '0003-grant-connect.sql') -Force
        $missingArguments = @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$provisionerPath,
            '-InstallDirectory',$installDirectory,'-PostgreSqlArchivePath',$archivePath,'-ProvisioningSqlDirectory',$missingSqlDirectory,
            '-OperationsSqlDirectory',$sourceOperationsDirectory,'-DatabaseMigratorPath',$migratorPath,
            '-ApplicationMigrationScriptPath',$migrationSetupScript)
        $missingOutput = & $powerShell51 @missingArguments 2>&1
        $missingExitCode = $LASTEXITCODE
        $missingDiagnostic = @($missingOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
        if ($missingExitCode -eq 0 -or $missingDiagnostic -notmatch '(?i)0003-grant-connect\.sql') {
            throw ('Missing SQL was not rejected by the provisioning preflight: ' + $missingDiagnostic)
        }
        foreach ($path in $forbiddenPaths) {
            if (Test-Path -LiteralPath $path) {
                throw ('Missing-SQL preflight created an artifact that should not exist: ' + $path)
            }
        }
        if ($null -ne (Get-Service -Name $postgresServiceName -ErrorAction SilentlyContinue)) {
            throw 'Missing-SQL preflight registered a PostgreSQL service before validating the SQL bundle.'
        }
        Write-Host 'PASS: missing SQL is rejected before creating PostgreSQL, state, credentials or application services.'

        # A non-empty but invalid final SQL file passes static bundle checks,
        # exercises the real DB/LOGIN provisioning path, then must roll back
        # every product-owned artifact created during this first attempt.
        [System.IO.File]::WriteAllText(
            (Join-Path $invalidSqlDirectory '0003-grant-connect.sql'),
            'THIS IS NOT VALID SQL;\n',
            [System.Text.UTF8Encoding]::new($false))
        $invalidArguments = @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$provisionerPath,
            '-InstallDirectory',$installDirectory,'-PostgreSqlArchivePath',$archivePath,'-ProvisioningSqlDirectory',$invalidSqlDirectory,
            '-OperationsSqlDirectory',$sourceOperationsDirectory,'-DatabaseMigratorPath',$migratorPath,
            '-ApplicationMigrationScriptPath',$migrationSetupScript)
        $invalidOutput = & $powerShell51 @invalidArguments 2>&1
        $invalidExitCode = $LASTEXITCODE
        $invalidDiagnostic = @($invalidOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
        if ($invalidExitCode -eq 0 -or $invalidDiagnostic -notmatch '(?i)PROVISIONING FAILURE') {
            throw ('Invalid SQL unexpectedly completed or failed outside the provisioner failure path: ' + $invalidDiagnostic)
        }
        foreach ($path in $forbiddenPaths) {
            if (Test-Path -LiteralPath $path) {
                throw ('Failed first provisioning left an owned artifact that should have been rolled back: ' + $path)
            }
        }
        foreach ($serviceName in @($postgresServiceName, $apiServiceName)) {
            if ($null -ne (Get-Service -Name $serviceName -ErrorAction SilentlyContinue)) {
                throw ('Failed first provisioning left a service registered: ' + $serviceName)
            }
        }
        Write-Host 'PASS: late SQL execution failure removed the first-install PostgreSQL service, binaries, data, State, maintenance secret and API credential.'

        # A clean retry with the approved SQL bundle must now succeed. Then
        # remove fields absent in historical State and prove Repair/resume keeps
        # the same initialized cluster and creates missing compatibility fields.
        $provisionArguments = @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$provisionerPath,
            '-InstallDirectory',$installDirectory,'-PostgreSqlArchivePath',$archivePath,'-ProvisioningSqlDirectory',$sourceSqlDirectory,
            '-OperationsSqlDirectory',$sourceOperationsDirectory,'-DatabaseMigratorPath',$migratorPath,
            '-ApplicationMigrationScriptPath',$migrationSetupScript)
        $provisionOutput = & $powerShell51 @provisionArguments 2>&1
        $provisionExitCode = $LASTEXITCODE
        if ($provisionExitCode -ne 0) {
            throw ('Clean retry could not provision PostgreSQL after the rollback: ' +
                (@($provisionOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine))
        }
        if (-not (Test-Path -LiteralPath $statePath -PathType Leaf) -or
            -not (Test-Path -LiteralPath (Join-Path $dataDirectory 'PG_VERSION') -PathType Leaf)) {
            throw 'The clean retry did not produce the expected ready State and PostgreSQL data directory.'
        }

        $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        if ($state.Status -ne 'ready' -or [string]::IsNullOrWhiteSpace([string]$state.PostgreSqlSystemIdentifier)) {
            throw 'The successful retry did not leave a ready State with a verified PostgreSQL system identifier.'
        }
        $systemIdentifierBefore = Get-TestPostgreSqlSystemIdentifier $dataDirectory
        $installationIdBefore = [string]$state.InstallationId
        $setupStateDirectory = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup'
        $setupStatePath = Join-Path $setupStateDirectory 'setup-state.json'
        $publishedApiExe = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\artifacts\windows-publish\api\MDGsm.Api.exe'))
        $setupSid = [string]$state.ProvisioningAdminSid
        $scExe = Join-Path $env:windir 'System32\sc.exe'
        if (-not (Test-Path -LiteralPath $publishedApiExe -PathType Leaf)) {
            throw 'The published API CLI is missing; the legacy lifecycle fixture cannot use the product O-46 initializer.'
        }
        if ([string]::IsNullOrWhiteSpace($setupSid)) {
            throw 'The fresh PostgreSQL State has no original elevated Setup SID for the lifecycle fixture.'
        }
        $null = [System.Security.Principal.SecurityIdentifier]::new($setupSid)
        if ($null -ne (Get-CimInstance Win32_Service -Filter "Name='MDGsmApi'" -ErrorAction SilentlyContinue)) {
            throw 'The legacy-state recovery fixture requires the MDGsmApi service name to be unused.'
        }

        # This regression models a previously completed O-46 setup whose
        # PostgreSQL State later lost its legacy InstallationId field. The
        # PostgreSQL provisioner no longer manufactures the Owner lifecycle
        # receipt; create that prerequisite through the real API CLI, with a
        # temporary stopped service registration so the exact Service SID is
        # resolvable. The temporary service and lifecycle directory are removed
        # after this isolated recovery fixture finishes.
        $createFixtureService = & $scExe create 'MDGsmApi' 'binPath=' ('"' + $publishedApiExe + '"') 'start=' 'demand' 'obj=' 'NT AUTHORITY\LocalService' 2>&1
        $createFixtureExit = $LASTEXITCODE
        if ($createFixtureExit -ne 0) {
            throw ('Could not create the temporary stopped MDGsmApi lifecycle fixture service: ' + (@($createFixtureService) -join ' '))
        }
        $legacyFixtureServiceCreated = $true
        $sidTypeOutput = & $scExe sidtype 'MDGsmApi' unrestricted 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw ('Could not configure the temporary API Service SID for lifecycle verification: ' + (@($sidTypeOutput) -join ' '))
        }
        $serviceSidOutput = & $scExe showsid 'MDGsmApi' 2>&1
        if ($LASTEXITCODE -ne 0 -or
            -not (($serviceSidOutput -join [Environment]::NewLine) -match 'S-1-5-80-(?:[0-9]+-){4}[0-9]+')) {
            throw 'The temporary lifecycle fixture service did not expose a valid service SID.'
        }

        $initializeOutput = @(Invoke-TestO46SystemCli -ApiPath $publishedApiExe -Command '--initialize-central-setup-state' -Arguments @($installationIdBefore, $setupSid))
        $initializeText = $initializeOutput -join [Environment]::NewLine
        if (
            @($initializeOutput | Where-Object { $_ -ceq 'O46_SETUP_STATE=CREATED' -or $_ -ceq 'O46_SETUP_STATE=ALREADY_EXACT' }).Count -ne 1 -or
            @($initializeOutput | Where-Object { $_ -ceq ('O46_INSTALLATION_ID=' + $installationIdBefore) }).Count -ne 1) {
            throw ('The real O-46 API CLI could not initialize the lifecycle fixture for legacy-state recovery: ' + $initializeText)
        }
        $legacyFixtureStateCreated = $true
        $setupStateBefore = Get-Content -LiteralPath $setupStatePath -Raw | ConvertFrom-Json
        if ([string]$setupStateBefore.InstallationId -cne $installationIdBefore -or
            [string]$setupStateBefore.Status -cne 'NotStarted' -or
            [string]$setupStateBefore.SetupOperationId -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$') {
            throw 'The real O-46 API CLI did not create an exact new InstallationId-bound lifecycle document.'
        }
        $setupStateAcl = Get-Acl -LiteralPath $setupStatePath -ErrorAction Stop
        $setupStateOwnerSid = ([System.Security.Principal.NTAccount]::new([string]$setupStateAcl.Owner)).Translate(
            [System.Security.Principal.SecurityIdentifier])
        if (-not $setupStateAcl.AreAccessRulesProtected -or $setupStateOwnerSid.Value -cne 'S-1-5-18' -or @($setupStateAcl.Access).Count -ne 3) {
            throw 'The O-46 lifecycle fixture did not retain the exact protected SYSTEM-owned three-principal ACL.'
        }
        if ([string]$setupStateBefore.InstallationId -cne $installationIdBefore) {
            throw 'The fresh PostgreSQL and Central Setup lifecycle InstallationIds differ before legacy-state recovery.'
        }
        if ([string]$state.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore) {
            throw 'The saved State identifier does not match pg_controldata before legacy-state recovery.'
        }
        $legacyState = [ordered]@{}
        foreach ($property in $state.PSObject.Properties) {
            if ($property.Name -cne 'PostgreSqlSystemIdentifier' -and
                $property.Name -cne 'RuntimeIdentityVerifiedAtUtc' -and
                $property.Name -cne 'InstallationId') {
                $legacyState[$property.Name] = $property.Value
            }
        }
        # The supported recovery case is an interrupted first installation,
        # not a completed Ready installation with its integrity anchor missing.
        # Mark this historical fixture as provisioning so the existing on-disk
        # cluster identifier can be re-attested without running initdb again.
        $legacyState['Status'] = 'provisioning'
        [System.IO.File]::WriteAllText($statePath, ($legacyState | ConvertTo-Json -Depth 6), [System.Text.UTF8Encoding]::new($false))
        $legacyRoundTrip = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        if ($null -ne $legacyRoundTrip.PSObject.Properties['PostgreSqlSystemIdentifier'] -or
            $null -ne $legacyRoundTrip.PSObject.Properties['RuntimeIdentityVerifiedAtUtc'] -or
            $null -ne $legacyRoundTrip.PSObject.Properties['InstallationId']) {
            throw 'The historical State fixture still contains a field that should be absent.'
        }

        $resumeOutput = & $powerShell51 @provisionArguments 2>&1
        $resumeExitCode = $LASTEXITCODE
        if ($resumeExitCode -ne 0) {
            throw ('Provisioner could not resume a valid ready State after the historical-field transformation: ' +
                (@($resumeOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine))
        }
        $resumedState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        $systemIdentifierAfter = Get-TestPostgreSqlSystemIdentifier $dataDirectory
        $resumedInstallationId = [string]$resumedState.InstallationId
        if ($resumedState.Status -ne 'ready' -or
            [string]$resumedState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore -or
            [string]::IsNullOrWhiteSpace([string]$resumedState.RuntimeIdentityVerifiedAtUtc) -or
            $systemIdentifierAfter -cne $systemIdentifierBefore -or
            $resumedInstallationId -cne $installationIdBefore -or
            $resumedInstallationId -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$') {
            throw 'Interrupted provisioning-State recovery did not preserve the existing cluster identity or restore one valid UUIDv7 InstallationId.'
        }
        if (-not (Test-Path -LiteralPath $connectionFile -PathType Leaf)) {
            throw 'The successful first install did not complete the protected API database connection credential.'
        }
        Write-Host ('PASS: after rollback, retry provisioned cleanly; interrupted provisioning-State recovery preserved cluster ID ' + $systemIdentifierBefore + ' and restored UUIDv7 InstallationId.')
    }
    finally {
        if ($legacyFixtureServiceCreated) {
            $fixtureService = Get-Service -Name 'MDGsmApi' -ErrorAction SilentlyContinue
            if ($null -ne $fixtureService -and $fixtureService.Status -ne 'Stopped') {
                & $scExe stop 'MDGsmApi' 2>&1 | Out-Null
            }
            & $scExe delete 'MDGsmApi' 2>&1 | Out-Null
            $deleteDeadline = [DateTime]::UtcNow.AddSeconds(20)
            while ($null -ne (Get-CimInstance Win32_Service -Filter "Name='MDGsmApi'" -ErrorAction SilentlyContinue) -and
                [DateTime]::UtcNow -lt $deleteDeadline) {
                Start-Sleep -Milliseconds 250
            }
            if ($null -ne (Get-CimInstance Win32_Service -Filter "Name='MDGsmApi'" -ErrorAction SilentlyContinue)) {
                throw 'The temporary MDGsmApi lifecycle fixture service could not be removed after legacy-state recovery.'
            }
        }
        if ($legacyFixtureStateCreated) {
            $remainingSetupState = Get-Content -LiteralPath $setupStatePath -Raw | ConvertFrom-Json
            if ([string]$remainingSetupState.InstallationId -cne $installationIdBefore -or
                [string]$remainingSetupState.Status -cne 'NotStarted' -or
                @($remainingSetupState.Receipts.PSObject.Properties).Count -ne 0) {
                throw 'The test lifecycle fixture changed beyond its original empty NotStarted state; refusing to remove it.'
            }
            Remove-Item -LiteralPath $setupStateDirectory -Recurse -Force -ErrorAction Stop
        }
        Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Invoke-DatabasePhaseFailureRegression {
    Write-Host '== Regression: Database phase failure aborts Setup before any application files are installed =='
    $resolvedFailureInstaller = (Resolve-Path -LiteralPath $DatabaseFailureInstallerPath -ErrorAction Stop).Path
    $log = Join-Path $env:TEMP 'MD-Gsm-Database-Phase-Failure.log'
    if (Test-Path -LiteralPath $installDirectory) { throw 'Database-phase failure regression requires the application install directory to be absent.' }
    $statePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
    $connectionFile = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
    $dataDirectory = Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18\data'
    $beforeState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    $systemIdentifierBefore = Get-TestPostgreSqlSystemIdentifier $dataDirectory
    $connectionHashBefore = (Get-FileHash -LiteralPath $connectionFile -Algorithm SHA256).Hash
    $installationIdBefore = [string]$beforeState.InstallationId
    if ($beforeState.Status -ne 'ready' -or [string]$beforeState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore -or
        $installationIdBefore -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$') {
        throw 'Database-phase failure precondition is not a complete PostgreSQL cluster with a persistent UUIDv7 InstallationId.'
    }
    $arguments = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /DIR="' + $installDirectory + '" /LOG="' + $log + '"'
    $process = Start-Process -FilePath $resolvedFailureInstaller -ArgumentList $arguments -Wait -PassThru
    if ($null -eq $process -or $process.ExitCode -eq 0) {
        $tail = if (Test-Path -LiteralPath $log) { (Get-Content -LiteralPath $log -Tail 100) -join [Environment]::NewLine } else { 'The failure-test installer did not create an Inno Setup log.' }
        throw ('The deliberately broken Database phase was not rejected by Setup.' + [Environment]::NewLine + $tail)
    }
    if (-not (Test-Path -LiteralPath $log -PathType Leaf)) { throw 'The failed Setup did not produce its diagnostic log.' }
    $setupLog = Get-Content -LiteralPath $log -Raw
    if ($setupLog -notmatch '(?i)Database' -or $setupLog -notmatch '(?i)0003-grant-connect\.sql|bundled SQL provisioning file is missing') {
        throw ('Setup did not fail specifically in the injected Database phase. Log tail:' +
            [Environment]::NewLine + ((Get-Content -LiteralPath $log -Tail 100) -join [Environment]::NewLine))
    }
    foreach ($forbiddenPath in @((Join-Path $installDirectory 'MDGsm.Desktop.exe'),
        (Join-Path (Join-Path $installDirectory 'Api') 'MDGsm.Api.exe'), (Join-Path $installDirectory 'unins000.exe'))) {
        if (Test-Path -LiteralPath $forbiddenPath -PathType Leaf) {
            throw ('Database phase failed but Setup copied an application file before aborting: ' + $forbiddenPath)
        }
    }
    if ($null -ne (Get-Service -Name $serviceName -ErrorAction SilentlyContinue)) {
        throw 'The failed first Setup left an API Windows service registered.'
    }
    $postgresService = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
    $afterState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    $systemIdentifierAfter = Get-TestPostgreSqlSystemIdentifier $dataDirectory
    $connectionHashAfter = (Get-FileHash -LiteralPath $connectionFile -Algorithm SHA256).Hash
    if ($null -eq $postgresService -or $postgresService.Status -ne 'Running' -or $afterState.Status -ne 'ready' -or
        [string]$afterState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore -or
        [string]$afterState.InstallationId -cne $installationIdBefore -or
        $systemIdentifierAfter -cne $systemIdentifierBefore -or $connectionHashAfter -cne $connectionHashBefore) {
        throw 'Database-phase rollback did not preserve the PostgreSQL service, cluster identity, InstallationId, ready State and protected API credential for retry.'
    }
    Write-Host 'PASS: injected Database phase failure returned nonzero, copied no Desktop/API/uninstaller files, left no API service, and preserved the ready PostgreSQL cluster and secret for retry.'
}


function Invoke-DatabaseRepairFailureRegression {
    Write-Host '== Regression: failed Database phase during Repair restores the existing API service =='
    $resolvedFailureInstaller = (Resolve-Path -LiteralPath $DatabaseFailureInstallerPath -ErrorAction Stop).Path
    $log = Join-Path $env:TEMP 'MD-Gsm-Database-Repair-Failure.log'
    $desktopExe = Join-Path $installDirectory 'MDGsm.Desktop.exe'
    $apiExe = Join-Path (Join-Path $installDirectory 'Api') 'MDGsm.Api.exe'
    $statePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
    $connectionFile = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
    $dataDirectory = Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18\data'

    foreach ($path in @($desktopExe, $apiExe, $statePath, $connectionFile)) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            throw ('Repair-failure regression requires the completed initial installation; missing: ' + $path)
        }
    }

    $beforeService = Get-CimInstance Win32_Service -Filter ("Name='" + $serviceName + "'") -ErrorAction Stop
    if ($beforeService.State -ne 'Running' -or
        -not [string]::Equals(([string]$beforeService.StartName).Trim(), 'NT AUTHORITY\LocalService', [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Repair-failure regression requires the API service to be running as LocalService before Repair.'
    }
    $beforeState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    $systemIdentifierBefore = Get-TestPostgreSqlSystemIdentifier $dataDirectory
    $desktopHashBefore = (Get-FileHash -LiteralPath $desktopExe -Algorithm SHA256).Hash
    $apiHashBefore = (Get-FileHash -LiteralPath $apiExe -Algorithm SHA256).Hash
    $connectionHashBefore = (Get-FileHash -LiteralPath $connectionFile -Algorithm SHA256).Hash
    $installationIdBefore = [string]$beforeState.InstallationId
    if ($beforeState.Status -ne 'ready' -or
        [string]$beforeState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore) {
        throw 'Repair-failure regression did not start from a ready, identity-verified PostgreSQL cluster.'
    }

    $arguments = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /DIR="' + $installDirectory + '" /LOG="' + $log + '"'
    $process = Start-Process -FilePath $resolvedFailureInstaller -ArgumentList $arguments -Wait -PassThru
    if ($null -eq $process -or $process.ExitCode -eq 0) {
        $tail = if (Test-Path -LiteralPath $log) { (Get-Content -LiteralPath $log -Tail 100) -join [Environment]::NewLine } else { 'The failure-test installer did not create an Inno Setup log.' }
        throw ('The deliberately broken Database phase was not rejected during Repair.' + [Environment]::NewLine + $tail)
    }
    if (-not (Test-Path -LiteralPath $log -PathType Leaf)) { throw 'The failed Repair did not produce its diagnostic log.' }
    $setupLog = Get-Content -LiteralPath $log -Raw
    if ($setupLog -notmatch '(?i)Database' -or
        $setupLog -notmatch '(?i)0003-grant-connect\.sql|bundled SQL provisioning file is missing') {
        throw ('Repair did not fail specifically in the injected Database phase. Log tail:' +
            [Environment]::NewLine + ((Get-Content -LiteralPath $log -Tail 100) -join [Environment]::NewLine))
    }

    $afterService = Get-CimInstance Win32_Service -Filter ("Name='" + $serviceName + "'") -ErrorAction SilentlyContinue
    if ($null -eq $afterService -or $afterService.State -ne 'Running' -or
        -not [string]::Equals(([string]$afterService.StartName).Trim(), [string]$beforeService.StartName, [StringComparison]::OrdinalIgnoreCase) -or
        -not [string]::Equals([string]$afterService.PathName, [string]$beforeService.PathName, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'A failed Repair did not restore the pre-existing API service registration and Running state.'
    }

    $afterState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    $systemIdentifierAfter = Get-TestPostgreSqlSystemIdentifier $dataDirectory
    $postgresService = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
    if ($null -eq $postgresService -or $postgresService.Status -ne 'Running' -or
        $afterState.Status -ne 'ready' -or
        [string]$afterState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore -or
        [string]$afterState.InstallationId -cne $installationIdBefore -or
        $systemIdentifierAfter -cne $systemIdentifierBefore -or
        (Get-FileHash -LiteralPath $desktopExe -Algorithm SHA256).Hash -cne $desktopHashBefore -or
        (Get-FileHash -LiteralPath $apiExe -Algorithm SHA256).Hash -cne $apiHashBefore -or
        (Get-FileHash -LiteralPath $connectionFile -Algorithm SHA256).Hash -cne $connectionHashBefore) {
        throw 'Failed Repair changed installed binaries, the ready PostgreSQL cluster, InstallationId or protected API credential.'
    }
    Write-Host 'PASS: failed Repair stopped Setup, restored the pre-existing API service, and preserved application binaries, PostgreSQL cluster, InstallationId and protected API credential.'
}

Invoke-LegacyStateResumeRegression
Invoke-DatabasePhaseFailureRegression
Write-Host '== Initial system-wide installation / retry after controlled Database failure =='
Invoke-SystemInstaller -Phase 'initial-install' -WizardLaunchSmoke

$wizardLaunchProofPath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup\wizard-launch.ready'
if (-not (Test-Path -LiteralPath $wizardLaunchProofPath -PathType Leaf)) {
    throw 'Central Setup launched the Wizard without its post-provisioning readiness receipt.'
}
$wizardLaunchProof = Get-Content -LiteralPath $wizardLaunchProofPath
$wizardLaunchDatabaseStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
$wizardLaunchDatabaseState = Get-Content -LiteralPath $wizardLaunchDatabaseStatePath -Raw | ConvertFrom-Json
$expectedWizardProofLines = @(
    'O46_WIZARD_READY_V1',
    ('InstallationId=' + [string]$wizardLaunchDatabaseState.InstallationId),
    ('AuthorizedOperatorSid=' + [string]$wizardLaunchDatabaseState.ProvisioningAdminSid),
    'SecurityProfile=O46_SECURITY_PROFILE=SOFTWARE_KSP_ROLLBACKABLE',
    'EnablePipe=true',
    'ShowWizard=true',
    'DesktopWizard=true'
)
foreach ($expectedLine in $expectedWizardProofLines) {
    if ($wizardLaunchProof -cnotcontains $expectedLine) {
        throw ('The Wizard launch readiness receipt is missing exact evidence: ' + $expectedLine)
    }
}
$operationLine = @($wizardLaunchProof | Where-Object { $_ -cmatch '^SetupOperationId=' })
if ($operationLine.Count -ne 1 -or
    [string]$operationLine[0].Substring('SetupOperationId='.Length) -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$') {
    throw 'The Wizard launch readiness receipt has no exact UUIDv7 SetupOperationId.'
}
if (-not (Test-Path -LiteralPath (Join-Path $installDirectory 'MDGsm.Desktop.exe') -PathType Leaf)) {
    throw 'Desktop executable is not under Program Files\MD-Gsm.'
}
if (-not (Test-Path -LiteralPath (Join-Path $installDirectory 'Api\MDGsm.Api.exe') -PathType Leaf)) {
    throw 'API executable is not under Program Files\MD-Gsm\Api.'
}

Write-Host '== Launch installed Persons Desktop and validate installed API endpoint =='
& (Join-Path $PSScriptRoot 'Test-InstalledPersonsDesktop.ps1') -InstallDirectory $installDirectory
Assert-KeyProvisionedMarker 'initial-install'

# The setup identity must not read the file. The installer itself verifies the
# exact file and directory DACLs before starting the service; service startup
# validates successful DPAPI unprotection under NT SERVICE\MDGsmApi.
Assert-ServiceReady 'initial-install'

$initialNetworkConfig = Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15
$initialBootstrap = $initialNetworkConfig.IdentityAccess.O46Bootstrap
$initialDatabaseStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
$initialDatabaseState = Get-Content -LiteralPath $initialDatabaseStatePath -Raw | ConvertFrom-Json
$initialDesktopSettings = Get-Content -LiteralPath (Join-Path $installDirectory 'appsettings.json') -Raw | ConvertFrom-Json
$initialDesktopBootstrap = $initialDesktopSettings.IdentityAccess.O46Bootstrap
if ($initialBootstrap.EnablePipe -isnot [bool] -or -not [bool]$initialBootstrap.EnablePipe -or
    $initialBootstrap.ShowWizard -isnot [bool] -or -not [bool]$initialBootstrap.ShowWizard -or
    [string]$initialBootstrap.InstallationId -cne [string]$initialDatabaseState.InstallationId -or
    [string]$initialBootstrap.AuthorizedOperatorSid -cne [string]$initialDatabaseState.ProvisioningAdminSid -or
    [string]$initialBootstrap.SecurityProfile -cne 'O46_SECURITY_PROFILE=SOFTWARE_KSP_ROLLBACKABLE') {
    throw 'Central Setup did not enable the local O-46 Pipe with the exact operator/InstallationId and validated Software KSP profile.'
}
if ($initialDesktopBootstrap.ShowWizard -isnot [bool] -or -not [bool]$initialDesktopBootstrap.ShowWizard -or
    [string]$initialDesktopBootstrap.InstallationId -cne [string]$initialDatabaseState.InstallationId -or
    [string]$initialDesktopBootstrap.SecurityProfile -cne [string]$initialBootstrap.SecurityProfile) {
    throw 'Central Setup did not enable the Desktop Wizard against the exact InstallationId and security profile.'
}
$pipeRights = [System.IO.Pipes.PipeAccessRights]::ReadData -bor
    [System.IO.Pipes.PipeAccessRights]::WriteData -bor
    [System.IO.Pipes.PipeAccessRights]::ReadAttributes -bor
    [System.IO.Pipes.PipeAccessRights]::Synchronize
$pipeProbe = [System.IO.Pipes.NamedPipeClientStream]::new(
    '.',
    'MDGsm.O46.OwnerBootstrap.v1',
    $pipeRights,
    [System.IO.Pipes.PipeOptions]::Asynchronous,
    [System.Security.Principal.TokenImpersonationLevel]::Impersonation,
    [System.IO.HandleInheritability]::None)
try {
    $pipeProbe.Connect(10000)
    $probePayload = [System.Text.Encoding]::UTF8.GetBytes('{"protocolVersion":1,"operation":"invalid"}')
    $probeHeader = [BitConverter]::GetBytes([uint32]$probePayload.Length)
    $pipeProbe.Write($probeHeader, 0, $probeHeader.Length)
    $pipeProbe.Write($probePayload, 0, $probePayload.Length)
    $pipeProbe.Flush()
    $responseHeader = [byte[]]::new(4)
    $pipeProbe.ReadExactly($responseHeader, 0, $responseHeader.Length)
    $responseLength = [BitConverter]::ToUInt32($responseHeader, 0)
    if ($responseLength -eq 0 -or $responseLength -gt 65536) {
        throw 'The local O-46 Pipe did not return a bounded response to the non-secret qualification request.'
    }
    $responsePayload = [byte[]]::new([int]$responseLength)
    try {
        $pipeProbe.ReadExactly($responsePayload, 0, $responsePayload.Length)
        $pipeProbeReply = [System.Text.Encoding]::UTF8.GetString($responsePayload) | ConvertFrom-Json -ErrorAction Stop
        if ([int]$pipeProbeReply.protocolVersion -ne 1 -or
            [string]$pipeProbeReply.status -cne 'unsupported-operation') {
            throw 'The O-46 Pipe qualification response was not the expected sanitized unsupported-operation result.'
        }
    }
    finally {
        [System.Array]::Clear($responsePayload, 0, $responsePayload.Length)
    }
    Write-Host 'PASS: Central Setup enabled the actual local O-46 Named Pipe for the exact Setup operator and returned a bounded, sanitized response.'
}
finally {
    $pipeProbe.Dispose()
}
Write-Host 'PASS: The Desktop Wizard is configured for this exact InstallationId and validated Software KSP assurance profile.'
Assert-DatabaseProvisioning 'initial-install'

# Capture the successful first-install evidence before the intentional failed-Repair
# regression reuses and resets the same temporary orchestration log.
$initialSetupLog = Join-Path $env:TEMP 'MD-Gsm-ApiServiceSetup.log'
if (-not (Test-Path -LiteralPath $initialSetupLog -PathType Leaf)) {
    throw 'Central Server Setup did not leave its initial service orchestration evidence log.'
}
$initialSetupEvidence = Get-Content -LiteralPath $initialSetupLog -Raw
Invoke-DatabaseRepairFailureRegression

Write-Host '== Verify the privileged O-46 DBA initializer is not shipped with the product =='
$packagedO46DbaTool = Join-Path $installDirectory 'Initialize-MDGsmO46DatabaseAuthorization.ps1'
if (Test-Path -LiteralPath $packagedO46DbaTool) {
    throw 'The product installer must not ship the privileged O-46 DBA initializer; its role/membership mutation is CI-only.'
}
Write-Host 'PASS: no privileged O-46 DBA helper was installed under Program Files.'

Write-Host '== Exercise the O-46 DBA initializer source only against the disposable installer cluster =='
if (-not (Test-Path -LiteralPath $o46DbaTool -PathType Leaf)) {
    throw 'The CI-only O-46 local DBA initializer source is missing; the privileged helper must not be packaged with the product installer.'
}
$initialClusterState = Get-Content -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json') -Raw | ConvertFrom-Json
$o46Confirmation = 'APPLY O46 AUTHORIZATION ON ' + $env:COMPUTERNAME
$windowsPowerShell = Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\powershell.exe'

function Invoke-WindowsPowerShell51Script {
    param([Parameter(Mandatory = $true)][string] $ScriptPath,[Parameter(Mandatory = $true)][hashtable] $ScriptParameters)
    $resolvedScriptPath = (Resolve-Path -LiteralPath $ScriptPath -ErrorAction Stop).Path
    $launcherPath = Join-Path $env:TEMP ('MDGsm-Ps51-' + [Guid]::NewGuid().ToString('N') + '.ps1')
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add('$ErrorActionPreference = ''Stop''')
    $lines.Add('trap { [Console]::Out.WriteLine(''O46_LAUNCHER_ERROR_TYPE='' + $_.Exception.GetType().Name); [Console]::Out.WriteLine(''O46_LAUNCHER_HRESULT=0x'' + ([int]$_.Exception.HResult).ToString(''X8'')); exit 1 }')
    $lines.Add('$targetParameters = @{}')
    $lines.Add('$targetScript = ' + ("'" + $resolvedScriptPath.Replace("'", "''") + "'"))
    foreach ($entry in $ScriptParameters.GetEnumerator()) {
        $key = "'" + ([string]$entry.Key).Replace("'", "''") + "'"
        if ($entry.Value -is [bool]) { $value = if ($entry.Value) { '$true' } else { '$false' } }
        else { $value = "'" + ([string]$entry.Value).Replace("'", "''") + "'" }
        $lines.Add('$targetParameters[' + $key + '] = ' + $value)
    }
    $lines.Add('$global:LASTEXITCODE = 0')
    $lines.Add('$script:targetFailed = $false')
    $lines.Add('$script:targetExitCode = 0')
    $lines.Add('try {')
    $lines.Add('    & $targetScript @targetParameters 2>&1 | ForEach-Object {')
    $lines.Add('        $item = $_')
    $lines.Add('        $line = [string]$item')
    $lines.Add('        if ($line -match ''^(O46_STAGE=|O46_ERROR_TYPE=|O46_JOURNAL_ERROR_TYPE=|O46_JOURNAL_STAGE=)'' -or $item -is [System.Management.Automation.ErrorRecord]) { $script:targetFailed = $true }')
    $lines.Add('        if ($line -match ''^(O46_SCRIPT_ENTRY=BOUND_PARAMETERS|O46_STATE=(EXACT|UNINITIALIZED)|POSTGRESQL_SYSTEM_IDENTIFIER=\d{10,20}|O46_CHANGE=(APPLIED_BY_EXPLICIT_LOCAL_DBA_OPERATION|NO_OP_ALREADY_EXACT|NOT_APPLIED)|MIGRATIONS_0010_0017=(NOT_APPLIED|APPLIED)|ROUTINES=(NOT_CREATED|CREATED)|PRODUCT_RUNTIME=(NOT_ACTIVATED|ACTIVATED)|O46_STAGE=[A-Z0-9_]+|O46_ERROR_TYPE=[A-Za-z0-9_.]+|O46_SQLSTATE=[A-Z0-9_]+|O46_ERROR_CATEGORY=[A-Z_]+|O46_STDERR_LINES=\d{1,6}|O46_STDERR_SHA256=[0-9a-f]{64}|O46_JOURNAL_DIRECTORY=(CREATED_AND_VERIFIED|ALREADY_EXACT|NOT_CREATED)|O46_JOURNAL_(ROOT|COMMITTED|PREPARED)_SECURITY_SHA256=[0-9a-f]{64}|O46_JOURNAL_WIN32_ERROR_CODE=\d{1,10}|O46_JOURNAL_ERROR_TYPE=[A-Za-z0-9_.]+|O46_JOURNAL_STAGE=[A-Z0-9_]+|O46_JOURNAL_ROOT_CAUSE_TYPE=[A-Za-z0-9_.]+|O46_JOURNAL_ROOT_CAUSE_HRESULT=|O46_JOURNAL_ERROR_ID=|O46_JOURNAL_ERROR_CATEGORY=|O46_JOURNAL_ERROR_REASON=|O46_JOURNAL_COMMAND=0x[0-9A-Fa-f]{8}|O46_JOURNAL_ERROR_ID=[A-Za-z0-9_.-]{1,128}|O46_JOURNAL_ERROR_CATEGORY=[A-Za-z0-9_.-]{1,64}|O46_JOURNAL_ERROR_REASON=[A-Za-z0-9_.-]{1,128}|O46_JOURNAL_COMMAND=[A-Za-z0-9_.-]{1,128}|TARGET_SCRIPT_ERROR=[A-Za-z0-9_.]+|O46_LAUNCHER_ERROR_TYPE=[A-Za-z0-9_.]+|O46_LAUNCHER_HRESULT=0x[0-9A-Fa-f]{8}|O46_INSTALLATION_ID=[0-9a-fA-F-]{36}|O46_SERVICE_SID=S-1-[0-9-]+|O46_CNG_KEYS=[A-Z_]+|O46_TPM_NV=[A-Z_]+|O46_RUNTIME=[A-Z_]+|NOTE=)'' ) { [Console]::Out.WriteLine($line) }')
    $lines.Add('        elseif ($item -is [System.Management.Automation.ErrorRecord]) { [Console]::Out.WriteLine(''TARGET_SCRIPT_ERROR='' + $item.Exception.GetType().Name) }')
    $lines.Add('    }')
    $lines.Add('    $script:targetExitCode = [int]$LASTEXITCODE')
    $lines.Add('}')
    $lines.Add('catch {')
    $lines.Add('    [Console]::Out.WriteLine(''O46_LAUNCHER_ERROR_TYPE='' + $_.Exception.GetType().Name)')
    $lines.Add('    [Console]::Out.WriteLine(''O46_LAUNCHER_HRESULT=0x'' + ([int]$_.Exception.HResult).ToString(''X8''))')
    $lines.Add('    $script:targetFailed = $true')
    $lines.Add('}')
    $lines.Add('if ($script:targetFailed -or $script:targetExitCode -ne 0) { exit 1 }')
    $lines.Add('exit 0')
    [System.IO.File]::WriteAllText($launcherPath, ($lines -join [Environment]::NewLine), [System.Text.UTF8Encoding]::new($true))
    $process = $null
    try {
        $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
        $startInfo.FileName = $windowsPowerShell
        $startInfo.UseShellExecute = $false
        $startInfo.CreateNoWindow = $true
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true
        foreach ($arg in @('-NoLogo','-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$launcherPath)) { $startInfo.ArgumentList.Add([string]$arg) }
        $process = [System.Diagnostics.Process]::new()
        $process.StartInfo = $startInfo
        if (-not $process.Start()) { throw 'Windows PowerShell 5.1 launcher could not be started.' }
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(120000)) { $process.Kill(); throw 'Windows PowerShell 5.1 launcher timed out.' }
        $process.WaitForExit()
        [pscustomobject]@{ ExitCode=$process.ExitCode; StdOut=$stdoutTask.GetAwaiter().GetResult(); StdErr=$stderrTask.GetAwaiter().GetResult() }
    }
    finally { if ($null -ne $process) { $process.Dispose() }; Remove-Item -LiteralPath $launcherPath -Force -ErrorAction SilentlyContinue }
}

function Test-O46JournalRootEntryExists {
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [switch] $AllowRecordedServiceSid
    )

    # The Journal root intentionally grants access only to SYSTEM and the API
    # service SID. Directory.Exists maps access denied to false for the
    # interactive administrator. Use the product helper's bounded
    # SeBackupPrivilege read path instead.
    $fullPath = [System.IO.Path]::GetFullPath($Path)
    $installationLeaf = Split-Path -Path $fullPath -Leaf
    if ($installationLeaf -in @('committed', 'prepared')) {
        # Resolve either child to its common InstallationId root. The helper
        # validates the root plus both inherited child ACLs in one safe probe.
        $fullPath = Split-Path -Path $fullPath -Parent
        $installationLeaf = Split-Path -Path $fullPath -Leaf
    }
    if ($installationLeaf -notmatch '^[0-9a-fA-F]{32}$') {
        throw 'The Journal verification path does not resolve to a canonical UUIDv7 InstallationId root.'
    }

    $installationId = [Guid]::ParseExact($installationLeaf, 'N')
    $confirmation = 'CREATE O46 JOURNAL DIRECTORY ON ' + $env:COMPUTERNAME +
        ' FOR ' + $installationId.ToString('D')

    # Inno Uninstall removes the installed helper together with Program Files.
    # After uninstall, use the same verified repository source as a read-only
    # probe; never copy it back into the customer's application directory.
    $journalProbeScript = $o46JournalDirectoryTool
    if (-not (Test-Path -LiteralPath $journalProbeScript -PathType Leaf)) {
        $journalProbeScript = Join-Path $PSScriptRoot '..\installer\Initialize-MDGsmO46JournalDirectory.ps1'
    }
    if (-not (Test-Path -LiteralPath $journalProbeScript -PathType Leaf)) {
        return $false
    }

    # Prefer the live Service SID whenever MDGsmApi is registered: the helper
    # itself verifies LocalService + UNRESTRICTED and resolves the service SID
    # from SCM. A log-derived SID is only a fallback after the API uninstall
    # has deliberately removed that registration.
    $probeParameters = @{
        InstallationId = $installationId.ToString('D')
        OperatorConfirmsDesignatedHost = $true
        TypedHostConfirmation = $confirmation
        Confirm = $false
        WhatIf = $true
    }
    $liveService = Get-CimInstance -ClassName Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
    if ($null -eq $liveService) {
        if (-not $AllowRecordedServiceSid) {
            return $false
        }

        $setupEvidencePath = Join-Path $env:TEMP 'MD-Gsm-ApiServiceSetup.log'
        if (-not (Test-Path -LiteralPath $setupEvidencePath -PathType Leaf)) {
            throw 'The post-uninstall Journal probe has no successful Central Setup evidence log.'
        }
        $setupEvidenceText = Get-Content -LiteralPath $setupEvidencePath -Raw
        $serviceSidMatches = [regex]::Matches(
            $setupEvidenceText,
            '(?m)^.*Central Setup Journal evidence: O46_SERVICE_SID=(S-1-5-80-(?:[0-9]+-){4}[0-9]+).*$')
        if ($serviceSidMatches.Count -ne 1) {
            throw 'The post-uninstall Journal probe could not identify exactly one previously attested MDGsmApi Service SID.'
        }
        $expectedServiceSid = [System.Security.Principal.SecurityIdentifier]::new(
            $serviceSidMatches[0].Groups[1].Value)
        $probeParameters.ExpectedServiceSid = $expectedServiceSid.Value
    }

    # WhatIf prevents creation or repair if the requested Journal is absent.
    # Existing state is fully read back and checked without changing any ACL.
    $probe = Invoke-WindowsPowerShell51Script -ScriptPath $journalProbeScript -ScriptParameters $probeParameters
    $output = @($probe.StdOut -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $outputText = $output -join [Environment]::NewLine

    $safeProbeDiagnostics = @($output | Where-Object {
        $_ -match '^(O46_JOURNAL_DIRECTORY=|O46_JOURNAL_STAGE=|O46_JOURNAL_ERROR_TYPE=|O46_JOURNAL_ROOT_CAUSE_TYPE=|O46_JOURNAL_ROOT_CAUSE_HRESULT=|O46_JOURNAL_WIN32_ERROR_CODE=|O46_JOURNAL_ERROR_ID=|O46_JOURNAL_ERROR_CATEGORY=|O46_JOURNAL_ERROR_REASON=|O46_JOURNAL_COMMAND=|O46_INSTALLATION_ID=|O46_SERVICE_SID=|O46_CNG_KEYS=|O46_TPM_NV=|O46_RUNTIME=|TARGET_SCRIPT_ERROR=|O46_LAUNCHER_ERROR_TYPE=|O46_LAUNCHER_HRESULT=)'
    })
    $stderrLineCount = @(([string]$probe.StdErr -split '\r?\n') | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }).Count
    if ([int]$probe.ExitCode -ne 0) {
        throw ('The read-only O-46 Journal probe failed. ExitCode=' + [string]$probe.ExitCode +
            '; SafeDiagnostics=' + ($safeProbeDiagnostics -join ' | ') +
            '; StderrLines=' + [string]$stderrLineCount)
    }
    # Validate stdout as individual exact marker records. Do not regex-match the
    # concatenated host output: PowerShell 5.1/.NET stdout normalization can
    # vary between Windows runners even when the marker record is present.
    $exactDirectoryMarkers = @($output | Where-Object {
        [string]::Equals([string]$_, 'O46_JOURNAL_DIRECTORY=ALREADY_EXACT', [System.StringComparison]::Ordinal)
    })
    if ($exactDirectoryMarkers.Count -ne 1) {
        throw ('The read-only O-46 Journal probe did not emit exactly one ALREADY_EXACT marker. ' +
            'SafeDiagnostics=' + ($safeProbeDiagnostics -join ' | '))
    }

    $requiredExactMarkers = @(
        ('O46_INSTALLATION_ID=' + $installationId.ToString('D'))
        'O46_CNG_KEYS=NOT_CREATED'
        'O46_TPM_NV=NOT_CREATED'
        'O46_RUNTIME=NOT_ACTIVATED'
    )
    foreach ($requiredMarker in $requiredExactMarkers) {
        $markerMatches = @($output | Where-Object {
            [string]::Equals([string]$_, $requiredMarker, [System.StringComparison]::Ordinal)
        })
        if ($markerMatches.Count -ne 1) {
            throw ('The read-only O-46 Journal probe did not emit exactly one required marker: ' +
                $requiredMarker + '; SafeDiagnostics=' + ($safeProbeDiagnostics -join ' | '))
        }
    }

    foreach ($descriptorName in @('ROOT', 'COMMITTED', 'PREPARED')) {
        $descriptorMarkers = @($output | Where-Object {
            $_ -match ('^O46_JOURNAL_' + $descriptorName + '_SECURITY_SHA256=[0-9a-f]{64}$')
        })
        if ($descriptorMarkers.Count -ne 1) {
            throw ('The read-only O-46 Journal probe did not return exactly one ' + $descriptorName + ' Owner+DACL fingerprint. ' +
                'SafeDiagnostics=' + ($safeProbeDiagnostics -join ' | '))
        }
    }
    return $true
}

$wrongHostResult = Invoke-WindowsPowerShell51Script -ScriptPath $o46DbaTool -ScriptParameters @{
    OperatorConfirmsDesignatedCentralHost = $true
    ExpectedSystemIdentifier = '0000000000'
    TypedHostConfirmation = $o46Confirmation
    Confirm = $false
}
$wrongHostOutput = @($wrongHostResult.StdOut -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
if ($wrongHostResult.ExitCode -eq 0 -or
    -not (($wrongHostOutput -join [Environment]::NewLine) -match 'O46_STAGE=READ_INSTALLER_STATE')) {
    throw ('The O-46 DBA initializer did not reject the mismatched PostgreSQL system identifier at the installer-state identity gate. ExitCode=' +
        [string]$wrongHostResult.ExitCode + '; SafeDiagnostics=' + ($wrongHostOutput -join ' | '))
}
$wrongConfirmationResult = Invoke-WindowsPowerShell51Script -ScriptPath $o46DbaTool -ScriptParameters @{
    OperatorConfirmsDesignatedCentralHost = $true
    ExpectedSystemIdentifier = [string]$initialClusterState.PostgreSqlSystemIdentifier
    TypedHostConfirmation = 'WRONG HOST CONFIRMATION PHRASE'
    Confirm = $false
}
$wrongConfirmationOutput = @($wrongConfirmationResult.StdOut -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
if ($wrongConfirmationResult.ExitCode -eq 0 -or
    -not (($wrongConfirmationOutput -join [Environment]::NewLine) -match 'O46_STAGE=READ_EXISTING_O46_AUTHORIZATION_STATE')) {
    throw ('The O-46 DBA initializer did not reject the incorrect typed target-host confirmation at the authorization-state gate. ExitCode=' +
        [string]$wrongConfirmationResult.ExitCode + '; SafeDiagnostics=' + ($wrongConfirmationOutput -join ' | '))
}
$o46DbaResult = Invoke-WindowsPowerShell51Script -ScriptPath $o46DbaTool -ScriptParameters @{
    OperatorConfirmsDesignatedCentralHost = $true
    ExpectedSystemIdentifier = [string]$initialClusterState.PostgreSqlSystemIdentifier
    TypedHostConfirmation = $o46Confirmation
    Confirm = $false
}
$o46DbaOutput = @($o46DbaResult.StdOut -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
$o46DbaExitCode = [int]$o46DbaResult.ExitCode
if ($o46DbaExitCode -ne 0 -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'O46_STATE=EXACT') -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'O46_CHANGE=APPLIED_BY_EXPLICIT_LOCAL_DBA_OPERATION') -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'MIGRATIONS_0010_0017=NOT_APPLIED')) {
    $safeO46Diagnostics = @($o46DbaOutput | ForEach-Object {
        $line = [string]$_
        if ($line -match '^(O46_SCRIPT_ENTRY=|O46_STATE=|O46_STAGE=|POSTGRESQL_SYSTEM_IDENTIFIER=|O46_CHANGE=|MIGRATIONS_0010_0017=|ROUTINES=|PRODUCT_RUNTIME=|O46_ERROR_TYPE=|O46_SQLSTATE=|O46_ERROR_CATEGORY=|O46_STDERR_LINES=|O46_STDERR_SHA256=|NOTE=)') { $line }
    })
    $stderrBytes = [System.Text.Encoding]::UTF8.GetBytes([string]$o46DbaResult.StdErr)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $stderrDigest = [System.BitConverter]::ToString($sha.ComputeHash($stderrBytes)).Replace('-', '').ToLowerInvariant() }
    finally { [System.Array]::Clear($stderrBytes, 0, $stderrBytes.Length); $sha.Dispose() }
    $stderrLineCount = @(([string]$o46DbaResult.StdErr -split '\r?\n') | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }).Count
    throw ('The explicit O-46 local DBA operation failed or returned an unexpected result in the disposable PostgreSQL cluster. ExitCode=' +
        [string]$o46DbaExitCode + '; SafeStdoutMarkers=' + ($safeO46Diagnostics -join ' | ') +
        '; StderrLines=' + [string]$stderrLineCount + '; StderrSha256=' + $stderrDigest)
}
Write-Host 'PASS: explicit O-46 DBA operation created only the two NOLOGIN roles, schema, USAGE and SET-only API membership in disposable PostgreSQL.'
Assert-DatabaseProvisioning 'after-o46-local-dba-operation'
$o46RepeatResult = Invoke-WindowsPowerShell51Script -ScriptPath $o46DbaTool -ScriptParameters @{
    OperatorConfirmsDesignatedCentralHost = $true
    ExpectedSystemIdentifier = [string]$initialClusterState.PostgreSqlSystemIdentifier
    TypedHostConfirmation = $o46Confirmation
    Confirm = $false
}
$o46RepeatOutput = @($o46RepeatResult.StdOut -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
$o46RepeatExitCode = [int]$o46RepeatResult.ExitCode
if ($o46RepeatExitCode -ne 0 -or -not (($o46RepeatOutput -join [Environment]::NewLine) -match 'O46_CHANGE=NO_OP_ALREADY_EXACT')) {
    $repeatSafeDiagnostics = @($o46RepeatOutput | ForEach-Object {
        $line = [string]$_
        if ($line -match '^O46_(STATE|CHANGE|STAGE|ERROR_TYPE|SQLSTATE|ERROR_CATEGORY)=[A-Za-z0-9_.:/+-]{1,128}$' -or
            $line -match '^MIGRATIONS_0010_0017=(NOT_APPLIED|APPLIED)$' -or
            $line -match '^ROUTINES=(NOT_CREATED|CREATED)$' -or
            $line -match '^PRODUCT_RUNTIME=(NOT_ACTIVATED|ACTIVATED)$') { $line }
    })
    throw ('The O-46 DBA initializer is not idempotent for an already-exact state. ExitCode=' +
        [string]$o46RepeatExitCode + '; SafeDiagnostics=' + ($repeatSafeDiagnostics -join ' | '))
}
Write-Host 'PASS: repeated O-46 DBA invocation performed no role, schema or ACL mutation.'

Write-Host '== Exercise the actual WPF Owner form through the live Pipe and PostgreSQL routines =='
if ($null -eq $script:initialWizardProcess) {
    throw 'The initial Central Setup did not retain the actual WPF Owner Wizard for the end-to-end claim test.'
}
$ownerWizardE2eScript = Join-Path $PSScriptRoot 'ci\Invoke-O46OwnerWizardE2E.ps1'
if (-not (Test-Path -LiteralPath $ownerWizardE2eScript -PathType Leaf)) {
    throw 'The CI-only O-46 WPF Owner end-to-end test script is missing.'
}
$e2eDatabaseStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
$e2eDatabaseAdminSecretPath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-admin.dpapi'
$e2ePsqlPath = Join-Path (Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18') 'bin\psql.exe'
$e2eSetupStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup\setup-state.json'
& $ownerWizardE2eScript -WizardProcessId $script:initialWizardProcess.Id -WizardExpectedUser $script:initialWizardUser -WizardExpectedSessionId $script:initialWizardSessionId -SetupStatePath $e2eSetupStatePath -DatabaseStatePath $e2eDatabaseStatePath -DatabaseAdminSecretPath $e2eDatabaseAdminSecretPath -PsqlPath $e2ePsqlPath -ApiServiceName $serviceName -OwnerCredentialProofPath $ownerCredentialProofPath
Assert-ServiceReady 'after-o46-owner-wizard-e2e'
$script:initialWizardProcess = $null
Write-Host 'PASS: Actual WPF form → authenticated Pipe → fixed PostgreSQL routines → immutable Owner binding → Central Setup OwnerBound receipt.'

Write-Host '== Exercise the explicit O-46 protected Journal directory preparer on a disposable InstallationId =='
if (-not (Test-Path -LiteralPath $o46JournalDirectoryTool -PathType Leaf)) {
    throw 'The packaged O-46 Journal directory preparer is missing from the installed application directory.'
}
$journalStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
$journalState = Get-Content -LiteralPath $journalStatePath -Raw | ConvertFrom-Json
$journalTestInstallationId = [Guid]::ParseExact([string]$journalState.InstallationId, 'D')
if ($journalTestInstallationId -ne [Guid]::ParseExact([string]$script:initialInstallationId, 'D')) {
    throw 'The integrated Journal regression did not receive the exact persisted InstallationId from the first Central Setup.'
}
$journalTestRoot = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\IdentityAccess\O46\Journal') $journalTestInstallationId.ToString('N')
if ([string]::IsNullOrWhiteSpace($initialSetupEvidence)) {
    throw 'The captured first-install Central Setup evidence log is empty.'
}
$requiredInitialJournalEvidence = @(
    'Central Setup Journal evidence: O46_JOURNAL_DIRECTORY=CREATED_AND_VERIFIED',
    ('Central Setup Journal evidence: O46_INSTALLATION_ID=' + $journalTestInstallationId.ToString('D')),
    'Central Setup Journal evidence: O46_CNG_KEYS=NOT_CREATED',
    'Central Setup Journal evidence: O46_TPM_NV=NOT_CREATED',
    'Central Setup Journal evidence: O46_RUNTIME=NOT_ACTIVATED'
)
foreach ($requiredEvidence in $requiredInitialJournalEvidence) {
    if (-not $initialSetupEvidence.Contains($requiredEvidence)) {
        throw ('The single Central Server Setup did not emit required Journal evidence: ' + $requiredEvidence)
    }
}
foreach ($descriptorName in @('ROOT', 'COMMITTED', 'PREPARED')) {
    if ($initialSetupEvidence -notmatch ('(?m)^.*Central Setup Journal evidence: O46_JOURNAL_' +
        $descriptorName + '_SECURITY_SHA256=[0-9a-f]{64}.*$')) {
        throw ('Central Server Setup did not record the exact protected Journal descriptor fingerprint: ' + $descriptorName)
    }
}
if (-not (Test-O46JournalRootEntryExists -Path $journalTestRoot)) {
    throw 'Central Server Setup completed without creating the protected Journal directory for its persisted InstallationId.'
}
foreach ($childName in @('committed', 'prepared')) {
    if (-not (Test-O46JournalRootEntryExists -Path (Join-Path $journalTestRoot $childName))) {
        throw ('Central Server Setup did not create the required protected Journal child directory: ' + $childName)
    }
}
$journalConfirmation = 'CREATE O46 JOURNAL DIRECTORY ON ' + $env:COMPUTERNAME +
    ' FOR ' + $journalTestInstallationId.ToString('D')
try {
    $wrongJournalResult = Invoke-WindowsPowerShell51Script -ScriptPath $o46JournalDirectoryTool -ScriptParameters @{
        InstallationId = $journalTestInstallationId.ToString('D')
        OperatorConfirmsDesignatedHost = $true
        TypedHostConfirmation = 'WRONG JOURNAL HOST CONFIRMATION'
        Confirm = $false
    }
    if ($wrongJournalResult.ExitCode -eq 0 -or -not (Test-O46JournalRootEntryExists -Path $journalTestRoot)) {
        throw 'The O-46 Journal directory preparer accepted an incorrect host confirmation or removed the already-created persistent Journal.'
    }

    $journalParameters = @{
        InstallationId = $journalTestInstallationId.ToString('D')
        OperatorConfirmsDesignatedHost = $true
        TypedHostConfirmation = $journalConfirmation
        Confirm = $false
    }
    $journalDirectoryResult = Invoke-WindowsPowerShell51Script -ScriptPath $o46JournalDirectoryTool -ScriptParameters $journalParameters
    $journalDirectoryOutput = @($journalDirectoryResult.StdOut -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $journalDirectoryExit = [int]$journalDirectoryResult.ExitCode
    if ($journalDirectoryExit -ne 0 -or
        -not (($journalDirectoryOutput -join [Environment]::NewLine) -match 'O46_JOURNAL_DIRECTORY=ALREADY_EXACT')) {
        $safeJournalOutput = @($journalDirectoryOutput | ForEach-Object {
            $line = [string]$_
            if ($line -match '^(O46_JOURNAL_DIRECTORY=|O46_INSTALLATION_ID=|O46_SERVICE_SID=|O46_CNG_KEYS=|O46_TPM_NV=|O46_RUNTIME=|O46_JOURNAL_ERROR_TYPE=|O46_JOURNAL_ERROR_MESSAGE=|O46_JOURNAL_STAGE=|O46_JOURNAL_ROOT_CAUSE_TYPE=|O46_JOURNAL_ROOT_CAUSE_HRESULT=|O46_JOURNAL_WIN32_ERROR_CODE=|O46_JOURNAL_ERROR_ID=|O46_JOURNAL_ERROR_CATEGORY=|O46_JOURNAL_ERROR_REASON=|O46_JOURNAL_COMMAND=|TARGET_SCRIPT_ERROR=|O46_LAUNCHER_ERROR_TYPE=|O46_LAUNCHER_HRESULT=)') { $line }
        })
        $journalStderrLines = @(([string]$journalDirectoryResult.StdErr -split '\r?\n') | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }).Count
        throw ('The O-46 Journal directory preparer failed in disposable Windows CI. ExitCode=' +
            [string]$journalDirectoryExit + '; SafeDiagnostics=' + ($safeJournalOutput -join ' | ') +
            '; StderrLines=' + [string]$journalStderrLines)
    }

    $journalSuccessText = $journalDirectoryOutput -join [Environment]::NewLine
    if ($journalSuccessText -notmatch ('O46_INSTALLATION_ID=' + [regex]::Escape($journalTestInstallationId.ToString('D'))) -or
        $journalSuccessText -notmatch 'O46_CNG_KEYS=NOT_CREATED' -or
        $journalSuccessText -notmatch 'O46_TPM_NV=NOT_CREATED' -or
        $journalSuccessText -notmatch 'O46_RUNTIME=NOT_ACTIVATED') {
        throw 'Integrated Journal verification did not bind the persistent InstallationId or preserve the CNG/TPM/Runtime fail-closed boundary.'
    }

    # Each successful run returns SHA-256 fingerprints of the complete
    # self-relative Owner+DACL descriptor read from the same native directory
    # handle. The second invocation must be byte-for-byte identical for root
    # and both children; success alone is not an idempotency proof.
    $journalDescriptorHashes = @{}
    foreach ($descriptorName in @('ROOT', 'COMMITTED', 'PREPARED')) {
        $descriptorLines = @($journalDirectoryOutput | Where-Object {
            $_ -match ('^O46_JOURNAL_' + $descriptorName + '_SECURITY_SHA256=[0-9a-f]{64}$')
        })
        if ($descriptorLines.Count -ne 1) {
            throw ('The initial O-46 Journal verification did not emit exactly one valid ' +
                $descriptorName + ' security descriptor fingerprint.')
        }
        $journalDescriptorHashes[$descriptorName] = ($descriptorLines[0] -split '=', 2)[1]
    }

    $repeatJournalResult = Invoke-WindowsPowerShell51Script -ScriptPath $o46JournalDirectoryTool -ScriptParameters $journalParameters
    $repeatJournalOutput = @($repeatJournalResult.StdOut -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($repeatJournalResult.ExitCode -ne 0 -or
        -not (($repeatJournalOutput -join [Environment]::NewLine) -match 'O46_JOURNAL_DIRECTORY=ALREADY_EXACT')) {
        $safeRepeatJournalOutput = @($repeatJournalOutput | ForEach-Object {
            $line = [string]$_
            if ($line -match '^(O46_JOURNAL_DIRECTORY=|O46_INSTALLATION_ID=|O46_SERVICE_SID=|O46_JOURNAL_ERROR_TYPE=|O46_JOURNAL_STAGE=|O46_JOURNAL_ROOT_CAUSE_TYPE=|O46_JOURNAL_ROOT_CAUSE_HRESULT=|O46_JOURNAL_WIN32_ERROR_CODE=|O46_JOURNAL_ERROR_ID=|O46_JOURNAL_ERROR_CATEGORY=|O46_JOURNAL_ERROR_REASON=|TARGET_SCRIPT_ERROR=|O46_LAUNCHER_ERROR_TYPE=|O46_LAUNCHER_HRESULT=)') { $line }
        })
        $repeatJournalStderrLines = @(([string]$repeatJournalResult.StdErr -split '\\r?\\n') | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }).Count
        throw ('The O-46 Journal directory preparer did not verify an already-exact directory without repair. ExitCode=' +
            [string]$repeatJournalResult.ExitCode + '; SafeDiagnostics=' + ($safeRepeatJournalOutput -join ' | ') +
            '; StderrLines=' + [string]$repeatJournalStderrLines)
    }

    $repeatDescriptorHashes = @{}
    foreach ($descriptorName in @('ROOT', 'COMMITTED', 'PREPARED')) {
        $descriptorLines = @($repeatJournalOutput | Where-Object {
            $_ -match ('^O46_JOURNAL_' + $descriptorName + '_SECURITY_SHA256=[0-9a-f]{64}$')
        })
        if ($descriptorLines.Count -ne 1) {
            throw ('The repeat O-46 Journal verification did not emit exactly one valid ' +
                $descriptorName + ' security descriptor fingerprint.')
        }
        $repeatDescriptorHashes[$descriptorName] = ($descriptorLines[0] -split '=', 2)[1]
        if ($repeatDescriptorHashes[$descriptorName] -cne $journalDescriptorHashes[$descriptorName]) {
            throw ('The supposedly read-only O-46 Journal repeat invocation changed the byte-for-byte ' +
                $descriptorName + ' Owner+DACL security descriptor.')
        }
    }

    Write-Host 'PASS: explicit O-46 Journal directory preparer enforced typed confirmation, exact Service/SYSTEM DACL, inherited committed/prepared ACLs and idempotent read-only revalidation.'
}
finally {
    # This Journal belongs to the persistent InstallationId and must survive
    # test completion, Repair, uninstall and reinstall. Never take ownership,
    # broaden its ACL or delete it as part of CI cleanup.
    if (-not (Test-O46JournalRootEntryExists -Path $journalTestRoot)) {
        throw 'The persistent O-46 Journal directory disappeared during read-only verification.'
    }
}

Write-Host '== Verify Production refuses to start without HTTPS network configuration ==' 
Assert-ProductionRequiresHttpsConfiguration

$centralDesktopSettings = Get-Content -LiteralPath (Join-Path $installDirectory 'appsettings.json') -Raw | ConvertFrom-Json
$initialNetwork = (Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15).Network
if ($centralDesktopSettings.Api.BaseUrl -ne [string]$initialNetwork.ApiBaseUrl -or
    $centralDesktopSettings.Api.BaseUrl -notlike 'https://*:5081/*') {
    throw 'The central Desktop shell did not receive the exact verified HTTPS API endpoint.'
}
Write-Host 'PASS: central Desktop shell and API service use the same verified HTTPS endpoint.'

Write-Host '== Verify setup-completion LAN gate and immediate LocalSystem re-evaluation =='
Invoke-SetupCompletionNetworkActivationTest

Write-Host '== Verify automatic client discovery, CA trust and client-only installation =='
Invoke-ClientOnlyInstallerTest
Assert-ServiceReady 'after-client-install'
Write-Host '== Prove Public-profile fail-closed behavior and Private-profile recovery =='
Invoke-PublicNetworkFallbackTest
Restore-TestSetupLifecycleState
# Restoring the genuine OwnerBound-only state triggers asynchronous SYSTEM network
# reconciliation and an API restart. Do not snapshot installer service state while
# that restart is still in flight: prove stable loopback HTTPS/readiness first.
Assert-ServiceReady 'owner-bound-only-network-restored'
$unexpectedKeyRead = $false
$keyBytes = $null
try {
    $keyBytes = [System.IO.File]::ReadAllBytes($keyFile)
    $unexpectedKeyRead = $true
}
catch [System.UnauthorizedAccessException] {
    # Expected: the test identity is not NT SERVICE\MDGsmApi or LocalSystem.
}
finally {
    if ($null -ne $keyBytes) {
        [System.Array]::Clear($keyBytes, 0, $keyBytes.Length)
    }
}
if ($unexpectedKeyRead) {
    throw 'The non-service installer/test identity can read the protected Persons key file.'
}

Write-Host '== Verify explicit Prepare/Restore preserves the prior Running state =='
Invoke-ServiceSetupPhase 'Prepare'
$preparedService = Get-CimInstance Win32_Service -Filter "Name='$serviceName'"
if ($null -eq $preparedService -or $preparedService.State -ne 'Stopped') {
    throw 'Prepare did not stop the running service before file replacement.'
}
Invoke-ServiceSetupPhase 'Restore'
Assert-ServiceReady 'rollback-restored-running'

Write-Host '== Verify explicit Prepare/Restore preserves a deliberately Stopped service =='
$scExe = Join-Path $env:windir 'System32\sc.exe'
& $scExe stop $serviceName | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Could not stop MDGsmApi for the stopped-state rollback test.' }
$stopDeadline = (Get-Date).AddSeconds(30)
do {
    Start-Sleep -Milliseconds 500
    $stoppedService = Get-CimInstance Win32_Service -Filter "Name='$serviceName'"
} while ($stoppedService.State -ne 'Stopped' -and (Get-Date) -lt $stopDeadline)
if ($stoppedService.State -ne 'Stopped') { throw 'MDGsmApi did not stop for the stopped-state rollback test.' }
Invoke-ServiceSetupPhase 'Prepare'
Invoke-ServiceSetupPhase 'Restore'
$restoredService = Get-CimInstance Win32_Service -Filter "Name='$serviceName'"
if ($null -eq $restoredService -or $restoredService.State -ne 'Stopped') {
    throw 'Rollback did not preserve the pre-install Stopped service state.'
}
& $scExe start $serviceName | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Could not restart MDGsmApi after the stopped-state rollback test.' }
Assert-ServiceReady 'rollback-restored-stopped'

Write-Host '== Repair by rerunning the actual system-wide installer =='
$durableSetupStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup\setup-state.json'
if (-not (Test-Path -LiteralPath $durableSetupStatePath -PathType Leaf)) {
    throw 'The installer-owned durable Setup lifecycle file is missing before Repair.'
}
$setupStateBeforeRepairHash = (Get-FileHash -LiteralPath $durableSetupStatePath -Algorithm SHA256).Hash
$setupStateBeforeRepair = Get-Content -LiteralPath $durableSetupStatePath -Raw | ConvertFrom-Json
if ([string]$setupStateBeforeRepair.InstallationId -cne [string]$script:initialInstallationId) {
    throw 'The durable Setup lifecycle is not bound to the persistent InstallationId before Repair.'
}
Invoke-SystemInstaller 'repair'
Assert-ServiceReady 'repair'
Assert-KeyProvisionedMarker 'repair'
Assert-DatabaseProvisioning 'repair'
if (-not (Test-Path -LiteralPath $durableSetupStatePath -PathType Leaf) -or
    (Get-FileHash -LiteralPath $durableSetupStatePath -Algorithm SHA256).Hash -cne $setupStateBeforeRepairHash) {
    throw 'Installer Repair removed, reset or rewrote the durable Setup lifecycle state.'
}

Write-Host '== Uninstall and verify all persistent server state is preserved =='
Invoke-SystemUninstaller 'first-uninstall'
Assert-KeyProvisionedMarker 'first-uninstall'
if (-not (Test-Path -LiteralPath $durableSetupStatePath -PathType Leaf) -or
    (Get-FileHash -LiteralPath $durableSetupStatePath -Algorithm SHA256).Hash -cne $setupStateBeforeRepairHash) {
    throw 'API uninstall removed or changed the durable Setup lifecycle state.'
}
$journalRootAfterUninstall = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\IdentityAccess\O46\Journal') ([Guid]::ParseExact([string]$script:initialInstallationId, 'D').ToString('N'))
if (-not (Test-O46JournalRootEntryExists -Path $journalRootAfterUninstall -AllowRecordedServiceSid)) {
    throw 'API uninstall removed the protected O-46 Journal bound to the persistent InstallationId.'
}
$stateAfterUninstall = Get-Content -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json') -Raw | ConvertFrom-Json
if ([string]$stateAfterUninstall.InstallationId -cne [string]$script:initialInstallationId) {
    throw 'API uninstall changed the persistent InstallationId.'
}
$pgServiceAfterUninstall = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
$connectionFileAfterUninstall = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
$migrationCredentialAfterUninstall = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Migration\migration-login.dpapi'
if ($null -eq $pgServiceAfterUninstall -or $pgServiceAfterUninstall.Status -ne 'Running' -or
    -not (Test-Path -LiteralPath $connectionFileAfterUninstall -PathType Leaf) -or
    (Get-FileHash -LiteralPath $connectionFileAfterUninstall -Algorithm SHA256).Hash -ne $script:initialRuntimeConnectionHash -or
    -not (Test-Path -LiteralPath $migrationCredentialAfterUninstall -PathType Leaf) -or
    (Get-FileHash -LiteralPath $migrationCredentialAfterUninstall -Algorithm SHA256).Hash -ne $script:initialMigrationCredentialHash) {
    throw 'API uninstall removed or changed the central PostgreSQL cluster or protected runtime credential.'
}

Write-Host '== Reinstall after uninstall to prove the existing DPAPI key was preserved =='
# If the key file was deleted, Install-MDGsmApiService.ps1 sees the existing
# directory and fails closed instead of silently provisioning a replacement.
Invoke-SystemInstaller 'post-uninstall-reinstall'
Assert-ServiceReady 'post-uninstall-reinstall'
Assert-KeyProvisionedMarker 'post-uninstall-reinstall'
Assert-DatabaseProvisioning 'post-uninstall-reinstall'
if (-not (Test-Path -LiteralPath $durableSetupStatePath -PathType Leaf) -or
    (Get-FileHash -LiteralPath $durableSetupStatePath -Algorithm SHA256).Hash -cne $setupStateBeforeRepairHash) {
    throw 'Post-uninstall reinstall removed or reset the durable Setup lifecycle state.'
}
if (-not (Test-O46JournalRootEntryExists -Path $journalRootAfterUninstall)) {
    throw 'Post-uninstall Central Setup did not preserve and re-verify the existing O-46 Journal.'
}
$setupLogAfterReinstall = Join-Path $env:TEMP 'MD-Gsm-ApiServiceSetup.log'
if (-not (Test-Path -LiteralPath $setupLogAfterReinstall -PathType Leaf) -or
    -not (Get-Content -LiteralPath $setupLogAfterReinstall -Raw).Contains('Existing DPAPI key-provisioned marker found; one-time provisioning skipped.') -or
    -not (Get-Content -LiteralPath $setupLogAfterReinstall -Raw).Contains('O46_JOURNAL_DIRECTORY=ALREADY_EXACT')) {
    throw 'Reinstall did not prove preservation of the existing protected Persons key and exact O-46 Journal without reprovisioning.'
}

$setupCompletionE2eScript = Join-Path $PSScriptRoot 'ci\Invoke-O46SetupCompletionE2E.ps1'
if (-not (Test-Path -LiteralPath $setupCompletionE2eScript -PathType Leaf)) {
    throw 'The real Setup completion-to-Login E2E script is missing.'
}
$completionDesktopPath = Join-Path $installDirectory 'MDGsm.Desktop.exe'
$completionSetupStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup\setup-state.json'
$completionDatabaseStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
$completionAdminSecretPath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-admin.dpapi'
$completionPsqlPath = Join-Path (Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18') 'bin\psql.exe'
$completionExpectedUser = [string]$script:initialWizardUser
$completionExpectedSessionId = [int]$script:initialWizardSessionId
if ([string]::IsNullOrWhiteSpace($completionExpectedUser) -or $completionExpectedSessionId -lt 1) {
    throw 'The original interactive WPF Setup identity/session was not retained for continuation E2E.'
}

Write-Host '== Complete the genuine OwnerBound setup through the real WPF Wizard and verify PostgreSQL receipts =='
& $setupCompletionE2eScript -Mode Complete -DesktopPath $completionDesktopPath -SetupStatePath $completionSetupStatePath -DatabaseStatePath $completionDatabaseStatePath -DatabaseAdminSecretPath $completionAdminSecretPath -PsqlPath $completionPsqlPath -ExpectedUser $completionExpectedUser -ExpectedSessionId $completionExpectedSessionId -OwnerCredentialProofPath $ownerCredentialProofPath
$setupCompletedStateHash = (Get-FileHash -LiteralPath $completionSetupStatePath -Algorithm SHA256).Hash

Write-Host '== Verify Completed remains terminal after actual installer Repair =='
Invoke-SystemInstaller 'repair-after-completed'
Assert-ServiceReady 'repair-after-completed'
Assert-KeyProvisionedMarker 'repair-after-completed'
Assert-DatabaseProvisioning 'repair-after-completed'
if ((Get-FileHash -LiteralPath $completionSetupStatePath -Algorithm SHA256).Hash -cne $setupCompletedStateHash) {
    throw 'Installer Repair rewrote the terminal Completed Setup lifecycle.'
}
& $setupCompletionE2eScript -Mode LoginOnly -DesktopPath $completionDesktopPath -SetupStatePath $completionSetupStatePath -DatabaseStatePath $completionDatabaseStatePath -DatabaseAdminSecretPath $completionAdminSecretPath -PsqlPath $completionPsqlPath -ExpectedUser $completionExpectedUser -ExpectedSessionId $completionExpectedSessionId -OwnerCredentialProofPath $ownerCredentialProofPath

Write-Host '== Verify Completed lifecycle survives uninstall and reinstall without Wizard re-entry =='
Invoke-SystemUninstaller 'completed-state-uninstall'
if (-not (Test-Path -LiteralPath $completionSetupStatePath -PathType Leaf) -or
    (Get-FileHash -LiteralPath $completionSetupStatePath -Algorithm SHA256).Hash -cne $setupCompletedStateHash) {
    throw 'Uninstall removed or modified the terminal Completed Setup lifecycle.'
}
Invoke-SystemInstaller 'completed-state-reinstall'
Assert-ServiceReady 'completed-state-reinstall'
Assert-KeyProvisionedMarker 'completed-state-reinstall'
Assert-DatabaseProvisioning 'completed-state-reinstall'
if ((Get-FileHash -LiteralPath $completionSetupStatePath -Algorithm SHA256).Hash -cne $setupCompletedStateHash) {
    throw 'Reinstall removed, reset or rewrote the terminal Completed Setup lifecycle.'
}
& $setupCompletionE2eScript -Mode LoginOnly -DesktopPath $completionDesktopPath -SetupStatePath $completionSetupStatePath -DatabaseStatePath $completionDatabaseStatePath -DatabaseAdminSecretPath $completionAdminSecretPath -PsqlPath $completionPsqlPath -ExpectedUser $completionExpectedUser -ExpectedSessionId $completionExpectedSessionId -OwnerCredentialProofPath $ownerCredentialProofPath
Write-Host 'PASS: Completed Setup stayed terminal through Desktop restart, installer Repair, uninstall and reinstall; all subsequent launches opened Login directly.'
if (Test-Path -LiteralPath $ownerCredentialProofPath) {
    Remove-Item -LiteralPath $ownerCredentialProofPath -Force -ErrorAction Stop
}
Write-Host 'PASS: CurrentUser-DPAPI Owner Login proof removed after initial, restart, repair and reinstall authentication checks.'

Write-Host '== Final cleanup of the disposable Windows runner =='
Invoke-SystemUninstaller 'final-cleanup'
foreach ($originalProfile in $script:originalNetworkCategories) {
    Set-NetConnectionProfile -InterfaceIndex $originalProfile.InterfaceIndex -NetworkCategory $originalProfile.NetworkCategory -ErrorAction SilentlyContinue
}
Write-Host 'PASS: Program Files install, service-token owner/DACL/DPAPI validation, scoped HTTPS and certificate trust, concurrent clients, HTTP downgrade rejection, no PostgreSQL network exposure, Running and Stopped rollback restoration, repair, uninstall marker preservation, and post-uninstall reinstall without reprovisioning.'
 -or
            [string]::IsNullOrWhiteSpace([string]$network.ApiBaseUrl)) {
            throw 'The installed API network configuration does not prove a selected HTTPS listener, leaf certificate and pinned root CA.'
        }

        $rootSigningCertificate = Get-Item -LiteralPath ("Cert:\LocalMachine\My\" + [string]$network.RootCaThumbprint) -ErrorAction Stop
        if (-not $rootSigningCertificate.HasPrivateKey) {
            throw 'The pinned MD-Gsm root signing certificate is not retained in LocalMachine My.'
        }
        $rootTrustMatches = @(Get-ChildItem -Path Cert:\LocalMachine\Root |
            Where-Object { $_.Thumbprint -eq [string]$network.RootCaThumbprint })
        if ($rootTrustMatches.Count -ne 1 -or $rootTrustMatches[0].HasPrivateKey) {
            throw 'LocalMachine Root must contain exactly one public-only copy of the pinned MD-Gsm root CA.'
        }
        $leafCertificate = Get-Item -LiteralPath ("Cert:\LocalMachine\My\" + [string]$network.CertificateThumbprint) -ErrorAction Stop
        if (-not $leafCertificate.HasPrivateKey -or $leafCertificate.Issuer -ne $rootSigningCertificate.Subject) {
            throw 'The configured API TLS leaf certificate is not held in LocalMachine My or is not issued by the pinned MD-Gsm CA.'
        }

        $apiUri = [Uri]$network.ApiBaseUrl
        if ($apiUri.Scheme -ne 'https' -or $apiUri.Port -ne 5081) {
            throw 'The central API base URL is not HTTPS on the approved port 5081.'
        }
        $healthUri = [Uri]::new($apiUri, 'health/live').AbsoluteUri
        $response = Invoke-WebRequest -UseBasicParsing -Uri $healthUri -TimeoutSec 8
        if ($response.StatusCode -ne 200) {
            throw "MDGsmApi liveness returned HTTP $($response.StatusCode)."
        }
        $payload = $response.Content | ConvertFrom-Json
        if ($payload.product -ne 'MD-Gsm' -or $payload.status -ne 'alive' -or
            $payload.scope -ne 'process-liveness-only') {
            throw 'The liveness endpoint did not return the expected MD-Gsm process identity payload.'
        }

        $systemUri = [Uri]::new($apiUri, '/api/v1/system/info').AbsoluteUri
        $systemResponse = Invoke-WebRequest -UseBasicParsing -Uri $systemUri -TimeoutSec 8
        if ($systemResponse.StatusCode -ne 200) {
            throw "The independent system-info route returned HTTP $($systemResponse.StatusCode)."
        }
        $systemPayload = $systemResponse.Content | ConvertFrom-Json
        if ($systemPayload.data.product -ne 'MD-Gsm') {
            throw 'The independent system-info route did not identify MD-Gsm.'
        }

        $readyUri = [Uri]::new($apiUri, 'health/ready').AbsoluteUri
        $readyResponse = Invoke-WebRequest -UseBasicParsing -Uri $readyUri -TimeoutSec 10
        if ($readyResponse.StatusCode -ne 200) {
            throw "The API readiness endpoint returned HTTP $($readyResponse.StatusCode); the installer must not report success without PostgreSQL."
        }
        $readyPayload = $readyResponse.Content | ConvertFrom-Json
        if ($readyPayload.status -ne 'ready' -or $readyPayload.dependency -ne 'postgresql' -or
            $readyPayload.identity -ne 'verified' -or $readyPayload.serverMajor -ne 18) {
            throw 'The API readiness response did not prove PostgreSQL 18 runtime identity.'
        }

        # Two independent PowerShell client processes issue requests at the same
        # time. This proves the central HTTPS listener accepts concurrent clients.
        $parallelJobs = @(
            Start-Job -ScriptBlock {
                param($Target)
                (Invoke-WebRequest -UseBasicParsing -Uri $Target -TimeoutSec 12).StatusCode
            } -ArgumentList $healthUri
            Start-Job -ScriptBlock {
                param($Target)
                (Invoke-WebRequest -UseBasicParsing -Uri $Target -TimeoutSec 12).StatusCode
            } -ArgumentList $healthUri
        )
        try {
            $null = Wait-Job -Job $parallelJobs -Timeout 20
            if (@($parallelJobs | Where-Object { $_.State -ne 'Completed' }).Count -gt 0) {
                throw 'Two concurrent HTTPS clients did not both complete within 20 seconds.'
            }
            $parallelStatuses = @($parallelJobs | Receive-Job -ErrorAction Stop)
            if ($parallelStatuses.Count -ne 2 -or @($parallelStatuses | Where-Object { [int]$_ -ne 200 }).Count -gt 0) {
                throw 'The two concurrent HTTPS clients did not both receive HTTP 200.'
            }
        } finally {
            $parallelJobs | Remove-Job -Force -ErrorAction SilentlyContinue
        }

        $listeners = @(Get-NetTCPConnection -LocalPort ([int]$network.Port) -State Listen -ErrorAction Stop)
        if (-not ($listeners.OwningProcess -contains [uint32]$service.ProcessId)) {
            throw "HTTPS port $($network.Port) is not owned by the registered MDGsmApi service process (service PID $($service.ProcessId))."
        }
        if (-not ($listeners.LocalAddress -contains [string]$network.BindAddress)) {
            throw 'The HTTPS listener is not bound to the exact address selected from Windows network configuration.'
        }

        $legacyHttpListeners = @(Get-NetTCPConnection -LocalPort 5080 -State Listen -ErrorAction SilentlyContinue)
        if ($legacyHttpListeners.Count -gt 0) {
            throw 'The legacy HTTP API listener on port 5080 is still active; an HTTP downgrade path remains.'
        }

        $firewallRules = @(Get-NetFirewallRule -PolicyStore ActiveStore -Name 'MDGsmApiHttps5081' -ErrorAction SilentlyContinue)
        $firewallRule = if ($firewallRules.Count -eq 1) { $firewallRules[0] } else { $null }
        if ([bool]$network.RemoteAccessEnabled) {
            if ($null -eq $firewallRule) {
                $relatedRules = @(Get-NetFirewallRule -ErrorAction SilentlyContinue |
                    Where-Object { $_.Name -match 'MDGsm|MD-Gsm' -or $_.DisplayName -match 'MD-Gsm|MDGsm' } |
                    Select-Object -First 12 Name, DisplayName, Enabled, Direction, Action, Profile)
                $relatedSummary = ($relatedRules | ConvertTo-Json -Depth 4 -Compress)
                throw ('Remote HTTPS is configured but the exact MDGsmApiHttps5081 firewall rule is missing. ' +
                    'BindAddress=' + [string]$network.BindAddress +
                    '; NetworkCidr=' + [string]$network.NetworkCidr +
                    '; InterfaceAlias=' + [string]$network.InterfaceAlias +
                    '; WindowsProfile=' + [string]$network.WindowsProfile +
                    '; RelatedRules=' + $relatedSummary)
            }
            if ($firewallRule.Enabled -ne 'True' -or
                $firewallRule.Direction -ne 'Inbound' -or
                $firewallRule.Action -ne 'Allow' -or
                [string]$firewallRule.Profile -ne [string]$network.WindowsProfile) {
                throw ('The effective MDGsmApiHttps5081 firewall rule does not match the enabled inbound Allow profile. ' +
                    'Enabled=' + [string]$firewallRule.Enabled +
                    '; Direction=' + [string]$firewallRule.Direction +
                    '; Action=' + [string]$firewallRule.Action +
                    '; Profile=' + [string]$firewallRule.Profile +
                    '; ExpectedProfile=' + [string]$network.WindowsProfile)
            }
            if ($network.BindAddress -in @('127.0.0.1', '::1') -or
                [string]::IsNullOrWhiteSpace([string]$network.NetworkCidr)) {
                throw ('Remote HTTPS is enabled without a usable private bind address and CIDR. ' +
                    'BindAddress=' + [string]$network.BindAddress +
                    '; NetworkCidr=' + [string]$network.NetworkCidr)
            }
            $addressFilter = @()
            $addressFilterError = $null
            $addressFilterDeadline = [DateTime]::UtcNow.AddSeconds(8)
            do {
                try {
                    $addressFilter = @($firewallRule | Get-NetFirewallAddressFilter -PolicyStore ActiveStore -ErrorAction Stop)
                    $addressFilterError = $null
                } catch {
                    $addressFilter = @()
                    $addressFilterError = $_.Exception.Message
                }

                if ($addressFilter.Count -eq 1) { break }
                if ([DateTime]::UtcNow -lt $addressFilterDeadline) {
                    Start-Sleep -Milliseconds 200
                }
            } while ([DateTime]::UtcNow -lt $addressFilterDeadline)

            if ($addressFilter.Count -ne 1) {
                throw ('The effective ActiveStore firewall rule did not expose exactly one associated address filter after bounded readback retry. ' +
                    'LastError=' + [string]$addressFilterError)
            }
            $actualLocalRaw = @($addressFilter | ForEach-Object { $_.LocalAddress } | ForEach-Object { [string]$_ })
            $actualRemoteRaw = @($addressFilter | ForEach-Object { $_.RemoteAddress } | ForEach-Object { [string]$_ })
            $expectedLocalCanonical = ConvertTo-CanonicalIpv4Network -AddressSpecification ([string]$network.BindAddress)
            $expectedRemoteCanonical = ConvertTo-CanonicalIpv4Network -AddressSpecification ([string]$network.NetworkCidr)
            try {
                $actualLocalCanonical = @($actualLocalRaw | ForEach-Object {
                    ConvertTo-CanonicalIpv4Network -AddressSpecification $_
                } | Sort-Object -Unique)
                $actualRemoteCanonical = @($actualRemoteRaw | ForEach-Object {
                    ConvertTo-CanonicalIpv4Network -AddressSpecification $_
                } | Sort-Object -Unique)
            } catch {
                throw ("The HTTPS firewall address filter could not be normalized safely. " +
                    "ExpectedLocal=$expectedLocalCanonical; ActualLocalRaw=$($actualLocalRaw -join ', '); " +
                    "ExpectedRemote=$expectedRemoteCanonical; ActualRemoteRaw=$($actualRemoteRaw -join ', '); " +
                    "Reason=$($_.Exception.Message)")
            }

            # Require exactly one local host and one remote subnet. A correct
            # entry accompanied by Any or another broader range must still fail.
            if ($actualLocalCanonical.Count -ne 1 -or
                $actualLocalCanonical[0] -ne $expectedLocalCanonical -or
                $actualRemoteCanonical.Count -ne 1 -or
                $actualRemoteCanonical[0] -ne $expectedRemoteCanonical) {
                throw ("The HTTPS firewall scope is not exact. " +
                    "ExpectedLocal=$expectedLocalCanonical; ActualLocalRaw=$($actualLocalRaw -join ', '); " +
                    "ActualLocalCanonical=$($actualLocalCanonical -join ', '); " +
                    "ExpectedRemote=$expectedRemoteCanonical; ActualRemoteRaw=$($actualRemoteRaw -join ', '); " +
                    "ActualRemoteCanonical=$($actualRemoteCanonical -join ', ').")
            }
            $interfaceFilter = @($firewallRule | Get-NetFirewallInterfaceFilter -PolicyStore ActiveStore -ErrorAction Stop)
            if (-not (@($interfaceFilter.InterfaceAlias) -contains [string]$network.InterfaceAlias)) {
                throw 'The HTTPS firewall rule is not restricted to the detected Windows network interface.'
            }
            $portFilter = @($firewallRule | Get-NetFirewallPortFilter -PolicyStore ActiveStore -ErrorAction Stop)
            if ($portFilter.Count -ne 1 -or [string]$portFilter[0].LocalPort -ne '5081' -or
                [string]$portFilter[0].Protocol -ne 'TCP') {
                throw 'The HTTPS firewall rule is not limited to exactly TCP 5081.'
            }
            $applicationFilter = @($firewallRule | Get-NetFirewallApplicationFilter -PolicyStore ActiveStore -ErrorAction Stop)
            $expectedApiPath = [System.IO.Path]::GetFullPath((Join-Path $installDirectory 'Api\MDGsm.Api.exe'))
            if ($applicationFilter.Count -ne 1 -or
                [string]::Compare([System.IO.Path]::GetFullPath([string]$applicationFilter[0].Program),
                    $expectedApiPath, [System.StringComparison]::OrdinalIgnoreCase) -ne 0) {
                throw 'The HTTPS firewall rule is not restricted to exactly the installed MD-Gsm API executable.'
            }
        } else {
            if ($null -ne $firewallRule -or $network.BindAddress -ne '127.0.0.1' -or
                -not [string]::IsNullOrWhiteSpace([string]$network.NetworkCidr)) {
                throw 'Loopback fallback unexpectedly exposed a network firewall rule or non-loopback binding.'
            }
        }
    } catch {
        $diagnostics = Get-ServiceFailureDiagnostics $Phase
        Write-Host ("SERVICE HTTPS DIAGNOSTICS after phase '$Phase':" + [Environment]::NewLine + $diagnostics)
        throw "MDGsmApi HTTPS/readiness failed after phase '$Phase': $($_.Exception.Message)"
    }
    Write-Host ("PASS: MDGsmApi is running as LocalService after phase '$Phase' with verified HTTPS, PostgreSQL readiness and two concurrent clients.")
}
function Assert-DatabaseProvisioning([string] $Phase) {
    $pgService = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
    if ($null -eq $pgService -or $pgService.Status -ne 'Running') {
        throw "Managed PostgreSQL 18 is not running after '$Phase'."
    }

    $pgRoot = Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18'
    $psql = Join-Path $pgRoot 'bin\psql.exe'
    $postgresServiceRecord = Get-CimInstance Win32_Service -Filter "Name='MDGsmPostgreSQL18'" -ErrorAction Stop
    $expectedPgCtl = [System.IO.Path]::GetFullPath((Join-Path $pgRoot 'bin\pg_ctl.exe'))
    $expectedPgData = [System.IO.Path]::GetFullPath((Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18\data'))
    if ($postgresServiceRecord.State -ne 'Running' -or
        -not [string]::Equals(([string]$postgresServiceRecord.StartName).Trim(), 'NT AUTHORITY\LocalService', [StringComparison]::OrdinalIgnoreCase) -or
        [string]$postgresServiceRecord.PathName -notmatch [regex]::Escape($expectedPgCtl) -or
        [string]$postgresServiceRecord.PathName -notmatch [regex]::Escape($expectedPgData)) {
        throw 'PostgreSQL service must run as LocalService from the exact product pg_ctl executable and data directory.'
    }
    $pgServiceSidOutput = & (Join-Path $env:windir 'System32\sc.exe') showsid 'MDGsmPostgreSQL18' 2>&1
    if ($LASTEXITCODE -ne 0) { throw 'Windows did not return the PostgreSQL service SID.' }
    $pgServiceSidMatch = [regex]::Match(($pgServiceSidOutput -join [Environment]::NewLine), 'S-1-5-80-(?:[0-9]+-){4}[0-9]+')
    $pgServiceSidType = & (Join-Path $env:windir 'System32\sc.exe') qsidtype 'MDGsmPostgreSQL18' 2>&1
    if (-not $pgServiceSidMatch.Success -or $LASTEXITCODE -ne 0 -or -not (($pgServiceSidType -join ' ') -match '(?i)UNRESTRICTED')) {
        throw 'PostgreSQL service must have its dedicated unrestricted service SID enabled.'
    }
    $statePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
    $adminSecretPath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-admin.dpapi'
    $connectionFile = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
    $migrationCredentialFile = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Migration\migration-login.dpapi'
    foreach ($required in @($psql, $statePath, $adminSecretPath, $connectionFile, $migrationCredentialFile, $o46DbaTool)) {
        if (-not (Test-Path -LiteralPath $required -PathType Leaf)) {
            throw "A required central database provisioning file is missing after '$Phase'."
        }
    }

    $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    if ($state.Status -ne 'ready' -or $state.PostgreSqlMajor -ne 18 -or
        [string]$state.PostgreSqlFullVersion -ne '18.7' -or
        [string]$state.ServiceStartName -ne 'NT AUTHORITY\LocalService' -or
        $state.DatabaseName -ne 'mdgsm' -or $state.RuntimeLogin -ne 'mdgsm_api_runtime' -or
        [string]::IsNullOrWhiteSpace([string]$state.PostgreSqlSystemIdentifier) -or
        [string]$state.PostgreSqlSystemIdentifier -notmatch '^\d{10,20}$' -or
        [string]::IsNullOrWhiteSpace([string]$state.InstallationId) -or
        [string]$state.InstallationId -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$' -or
        [int]$state.ApplicationMigrationCount -ne 41 -or
        [int]$state.ApplicationMigrationMaxVersion -ne 51 -or
        [string]::IsNullOrWhiteSpace([string]$state.ApplicationMigrationsVerifiedAtUtc)) {
        throw "The central PostgreSQL state does not record the approved ready identity, immutable cluster ID and UUIDv7 InstallationId after '$Phase'."
    }
    if ($null -eq $script:initialInstallationId) {
        $script:initialInstallationId = [string]$state.InstallationId
    }
    elseif ([string]$state.InstallationId -cne [string]$script:initialInstallationId) {
        throw "The stable InstallationId changed during '$Phase'; Repair/reinstall must preserve it."
    }
    # Hash the protected connection blob itself; never hash the uninitialized local variable.
    $connectionHash = (Get-FileHash -LiteralPath $connectionFile -Algorithm SHA256).Hash
    if ($null -eq $script:initialRuntimeConnectionHash) {
        $script:initialRuntimeConnectionHash = $connectionHash
    } elseif ($connectionHash -ne $script:initialRuntimeConnectionHash) {
        throw "The protected API database credential changed during '$Phase'; Repair/Reinstall must preserve it."
    }
    $migrationCredentialPath = $migrationCredentialFile
    if (-not (Test-Path -LiteralPath $migrationCredentialPath -PathType Leaf)) {
        throw "The protected migration LOGIN credential is missing after '$Phase'."
    }
    $migrationCredentialHash = (Get-FileHash -LiteralPath $migrationCredentialPath -Algorithm SHA256).Hash
    if ($null -eq $script:initialMigrationCredentialHash) {
        $script:initialMigrationCredentialHash = $migrationCredentialHash
    } elseif ($migrationCredentialHash -ne $script:initialMigrationCredentialHash) {
        throw "The protected migration LOGIN credential changed during '$Phase'; Repair/Reinstall must preserve it."
    }

    $adminBundle = (Unprotect-TestSecret $adminSecretPath) | ConvertFrom-Json
    $connectionString = Unprotect-TestSecret $connectionFile
    $migrationPassword = Unprotect-TestSecret $migrationCredentialFile
    if ($migrationPassword -notmatch '^[A-Za-z0-9_-]{40,80}$') { throw 'The protected Setup migration credential is malformed.' }
    $migrationCredentialHash = (Get-FileHash -LiteralPath $migrationCredentialFile -Algorithm SHA256).Hash
    if ($null -eq $script:initialMigrationCredentialHash) {
        $script:initialMigrationCredentialHash = $migrationCredentialHash
    } elseif ($migrationCredentialHash -ne $script:initialMigrationCredentialHash) {
        throw 'The protected migration LOGIN credential changed during Repair/reinstall.'
    }
    $pattern = '^Host=127\.0\.0\.1;Port=(\d{4,5});Database=mdgsm;Username=mdgsm_api_runtime;Password=([A-Za-z0-9_-]{40,80});Timeout=15;Command Timeout=30;Pooling=true$'
    if ($connectionString -notmatch $pattern -or [int]$Matches[1] -ne [int]$state.Port) {
        throw "The protected API connection secret does not match the expected local product identity after '$Phase'."
    }
    $runtimePassword = $Matches[2]
    $adminPassword = [string]$adminBundle.SuperuserPassword
    if ([string]::IsNullOrWhiteSpace($adminPassword)) { throw 'The protected PostgreSQL maintenance credential is invalid.' }

    $oldPassword = $env:PGPASSWORD
    try {
        $env:PGPASSWORD = $adminPassword
        $listen = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c 'SHOW listen_addresses;'
        if ($LASTEXITCODE -ne 0 -or "$listen".Trim() -ne '127.0.0.1') {
            throw 'PostgreSQL is not restricted to IPv4 loopback.'
        }
        $actualDataDirectory = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c 'SHOW data_directory;'
        if ($LASTEXITCODE -ne 0 -or [System.IO.Path]::GetFullPath(([string]$actualDataDirectory).Trim().Replace('/', '\')).TrimEnd('\') -ne [System.IO.Path]::GetFullPath((Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18\data')).TrimEnd('\')) {
            throw 'PostgreSQL is not using the exact product-owned data directory.'
        }
        $actualSystemIdentifier = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c 'SELECT system_identifier::text FROM pg_control_system();'
        if ($LASTEXITCODE -ne 0 -or "$actualSystemIdentifier".Trim() -cne [string]$state.PostgreSqlSystemIdentifier) {
            throw 'The live PostgreSQL system identifier does not match the immutable installer state marker.'
        }
        $role = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c "SELECT (rolcanlogin AND NOT rolsuper AND NOT rolcreatedb AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls AND rolinherit)::text FROM pg_roles WHERE rolname='mdgsm_api_runtime';"
        if ($LASTEXITCODE -ne 0 -or "$role".Trim() -ne 'true') {
            throw 'The API LOGIN does not have the required least-privilege role attributes.'
        }
        $membershipState = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c "SELECT CASE WHEN count(*)=1 AND count(*) FILTER (WHERE p.rolname='mdgsm_runtime' AND m.inherit_option AND NOT m.set_option AND NOT m.admin_option)=1 THEN 'base-only' WHEN count(*)=2 AND count(*) FILTER (WHERE p.rolname='mdgsm_runtime' AND m.inherit_option AND NOT m.set_option AND NOT m.admin_option)=1 AND count(*) FILTER (WHERE p.rolname='mdgsm_bootstrap_executor' AND NOT m.inherit_option AND m.set_option AND NOT m.admin_option)=1 THEN 'base-plus-o46' ELSE 'invalid' END FROM pg_catalog.pg_auth_members m JOIN pg_catalog.pg_roles p ON p.oid=m.roleid JOIN pg_catalog.pg_roles u ON u.oid=m.member WHERE u.rolname='mdgsm_api_runtime';"
        if ($LASTEXITCODE -ne 0 -or "$membershipState".Trim() -notin @('base-only','base-plus-o46')) {
            throw 'The API LOGIN role-membership graph must be either the base runtime edge only or the exact additional O-46 SET-only edge.'
        }
        $o46ExecutorExists = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c "SELECT EXISTS(SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')::text;"
        $o46FunctionOwnerExists = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c "SELECT EXISTS(SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner')::text;"
        $o46SchemaExists = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT EXISTS(SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap')::text;"
        if ($LASTEXITCODE -ne 0) { throw 'The O-46 read-only identity preflight query failed.' }
        $o46PresentCount = 0
        foreach ($o46PresenceValue in @([string]$o46ExecutorExists, [string]$o46FunctionOwnerExists, [string]$o46SchemaExists)) {
            if ($o46PresenceValue.Trim() -eq 'true') { $o46PresentCount++ }
        }
        if (($o46PresentCount -eq 0 -and $membershipState.Trim() -ne 'base-only') -or
            ($o46PresentCount -eq 3 -and $membershipState.Trim() -ne 'base-plus-o46') -or
            ($o46PresentCount -notin @(0,3))) {
            throw 'O-46 role/schema/membership state is partial or inconsistent; installer verification fails closed.'
        }
        $runtimeGroupMembershipCount = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c "SELECT count(*)::text FROM pg_auth_members m JOIN pg_roles u ON u.oid=m.member WHERE u.rolname='mdgsm_runtime';"
        if ($LASTEXITCODE -ne 0 -or "$runtimeGroupMembershipCount".Trim() -ne '0') {
            throw 'The mdgsm_runtime group role has unexpected parent-role memberships.'
        }
        $apiLoginInboundMembershipCount = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c "SELECT count(*)::text FROM pg_auth_members m JOIN pg_roles granted ON granted.oid=m.roleid WHERE granted.rolname='mdgsm_api_runtime';"
        if ($LASTEXITCODE -ne 0 -or "$apiLoginInboundMembershipCount".Trim() -ne '0') {
            throw 'Another PostgreSQL role has been granted mdgsm_api_runtime.'
        }
        $runtimeGroupUnexpectedMemberCount = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c "SELECT count(*)::text FROM pg_auth_members m JOIN pg_roles granted ON granted.oid=m.roleid JOIN pg_roles member ON member.oid=m.member WHERE granted.rolname='mdgsm_runtime' AND member.rolname <> 'mdgsm_api_runtime';"
        if ($LASTEXITCODE -ne 0 -or "$runtimeGroupUnexpectedMemberCount".Trim() -ne '0') {
            throw 'The mdgsm_runtime role has members other than mdgsm_api_runtime.'
        }
        $migrationHistory = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;"
        if ($LASTEXITCODE -ne 0 -or "$migrationHistory".Trim() -ne '41|51') {
            throw 'The installer did not apply all registered migrations through 0051.'
        }

        $coaStatusMatrix = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT count(*)::text || '|' || count(*) FILTER (WHERE account_status='INACTIVE')::text || '|' || count(*) FILTER (WHERE account_status='DRAFT')::text || '|' || count(*) FILTER (WHERE account_status='UNRESOLVED')::text || '|' || count(*) FILTER (WHERE account_status='ACTIVE')::text || '|' || count(*) FILTER (WHERE account_status='BLOCKED')::text || '|' || count(*) FILTER (WHERE account_status='RETIRED')::text || '|' || count(*) FILTER (WHERE posting_eligibility='BLOCKED' AND postable IS NOT TRUE AND direct_posting_allowed IS NOT TRUE)::text FROM accounting.coa_current_account_definitions;"
        if ($LASTEXITCODE -ne 0 -or "$coaStatusMatrix".Trim() -ne '81|0|0|0|81|0|0|81') {
            throw 'The installer must persist all 81 COA lifecycle statuses as ACTIVE while keeping every Posting state blocked.'
        }

        $schemaOwnerCount = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT count(*)::text FROM pg_catalog.pg_namespace n WHERE n.nspname IN ('identity','organization','accounting') AND pg_catalog.pg_get_userbyid(n.nspowner)='mdgsm_schema_owner';"
        if ($LASTEXITCODE -ne 0 -or "$schemaOwnerCount".Trim() -ne '3') { throw 'IdentityAccess, Organization and Accounting schemas are not owned by mdgsm_schema_owner.' }
        $migrationObjects = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT (to_regclass('organization.audit_outbox_events') IS NOT NULL AND to_regclass('organization.audit_outbox_delivery') IS NOT NULL AND to_regclass('accounting.initial_fiscal_period_receipts') IS NOT NULL AND to_regclass('identity.product_owner_bindings') IS NOT NULL)::text;"
        if ($LASTEXITCODE -ne 0 -or "$migrationObjects".Trim() -ne 'true') {
            throw 'The installed database is missing Organization Outbox, Accounting receipt or IdentityAccess owner-binding schema.'
        }
        $runtimeApplicationGrants = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT (has_schema_privilege('mdgsm_runtime','organization','USAGE') AND NOT has_schema_privilege('mdgsm_runtime','organization','CREATE') AND has_table_privilege('mdgsm_runtime','organization.audit_outbox_events','SELECT') AND has_table_privilege('mdgsm_runtime','organization.audit_outbox_events','INSERT') AND NOT has_table_privilege('mdgsm_runtime','organization.audit_outbox_events','UPDATE') AND has_schema_privilege('mdgsm_runtime','accounting','USAGE') AND NOT has_schema_privilege('mdgsm_runtime','accounting','CREATE') AND has_schema_privilege('mdgsm_runtime','identity','USAGE') AND NOT has_schema_privilege('mdgsm_runtime','identity','CREATE') AND NOT has_database_privilege('mdgsm_runtime','mdgsm','CREATE') AND has_table_privilege('mdgsm_runtime','accounting.fiscal_periods','INSERT') AND NOT has_table_privilege('mdgsm_runtime','accounting.fiscal_periods','UPDATE') AND has_table_privilege('mdgsm_runtime','identity.accounts','SELECT') AND NOT has_table_privilege('mdgsm_runtime','identity.accounts','INSERT'))::text;"
        if ($LASTEXITCODE -ne 0 -or "$runtimeApplicationGrants".Trim() -ne 'true') {
            throw 'Least-privilege IdentityAccess/Organization/Accounting Runtime ACL verification failed.'
        }
        $env:PGPASSWORD = $migrationPassword
        $migrationIdentity = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U migration_runner -d mdgsm -t -A -c "SELECT session_user || '|' || current_user || '|' || current_database() || '|' || (current_setting('server_version_num')::integer / 10000)::text;"
        if ($LASTEXITCODE -ne 0 -or (@($migrationIdentity) -join '').Trim() -ne 'migration_runner|migration_runner|mdgsm|18') {
            throw 'The protected migration LOGIN failed its live PostgreSQL identity proof.'
        }

        $env:PGPASSWORD = $runtimePassword
        # inet_server_addr() is inet and its text form can include a /32 mask.
        # host() returns only the address, matching the API readiness query.
        $identity = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U mdgsm_api_runtime -d mdgsm -t -A -c "SELECT session_user || '|' || current_user || '|' || current_database() || '|' || (current_setting('server_version_num')::integer / 10000)::text || '|' || host(inet_server_addr());"
        $identityExitCode = $LASTEXITCODE
        $identityText = (@($identity) -join '').Trim()
        $expectedIdentity = 'mdgsm_api_runtime|mdgsm_api_runtime|mdgsm|18|127.0.0.1'
        if ($identityExitCode -ne 0 -or $identityText -ne $expectedIdentity) {
            $observedIdentity = if ([string]::IsNullOrWhiteSpace($identityText)) { '(empty)' } else { $identityText }
            throw "The API PostgreSQL LOGIN failed the exact identity, version and loopback proof. ExitCode=$identityExitCode; observed='$observedIdentity'."
        }
    }
    finally {
        if ($null -eq $oldPassword) { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue }
        else { $env:PGPASSWORD = $oldPassword }
        $runtimePassword = $null
        $migrationPassword = $null
        $adminPassword = $null
        $connectionString = $null
        $adminBundle = $null
    }

    $migrationSecretAcl = Get-Acl -LiteralPath $migrationCredentialFile
    $expectedMigrationSids = @([string]$state.ProvisioningAdminSid, 'S-1-5-18')
    $seenMigrationSids = @{}
    if (-not $migrationSecretAcl.AreAccessRulesProtected -or @($migrationSecretAcl.Access).Count -ne 2) {
        throw 'The migration DPAPI credential ACL must be protected and contain exactly two explicit principals.'
    }
    foreach ($rule in $migrationSecretAcl.Access) {
        $sid = $rule.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value
        if ($sid -notin $expectedMigrationSids -or
            $rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow -or
            $rule.IsInherited -or
            [int]$rule.FileSystemRights -ne [int][System.Security.AccessControl.FileSystemRights]::FullControl) {
            throw 'The migration DPAPI credential ACL contains an unexpected principal or right.'
        }
        $seenMigrationSids[$sid] = $true
    }
    if (-not $seenMigrationSids.ContainsKey([string]$state.ProvisioningAdminSid) -or
        -not $seenMigrationSids.ContainsKey('S-1-5-18')) {
        throw 'The migration DPAPI credential ACL must be restricted to the original Setup administrator and SYSTEM.'
    }
    $secretAcl = Get-Acl -LiteralPath $connectionFile
    $identities = @($secretAcl.Access | ForEach-Object { $_.IdentityReference.Value })
    if (-not ($identities -contains 'NT SERVICE\MDGsmApi') -or
        ($identities -match 'BUILTIN\\Users|Everyone|Authenticated Users').Count -gt 0) {
        throw 'The protected API connection file ACL does not restrict access to the exact service SID.'
    }

    $collectorPath = Join-Path $installDirectory 'Export-MDGsmCentralPostgreSqlReadOnlyAttestation.ps1'
    if (-not (Test-Path -LiteralPath $collectorPath -PathType Leaf)) {
        throw 'The API-login read-only PostgreSQL catalog attestation tool was not included in the central installer.'
    }
    $attestationDirectory = Join-Path $env:ProgramData 'MD-Gsm\Attestations'
    $attestationPath = Join-Path $attestationDirectory ('ci-readonly-' + $Phase + '-' + [Guid]::NewGuid().ToString('N') + '.json')
    try {
        $collectorOutput = & $powerShell51 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $collectorPath -OutputPath $attestationPath 2>&1
        $collectorExitCode = $LASTEXITCODE
        if ($collectorExitCode -ne 0 -or -not (Test-Path -LiteralPath $attestationPath -PathType Leaf)) {
            throw ('The API-login read-only catalog attestation failed (exit ' + $collectorExitCode + '). ' + (@($collectorOutput) -join ' '))
        }
        $attestation = Get-Content -LiteralPath $attestationPath -Raw | ConvertFrom-Json
        if ($attestation.evidenceScope -ne 'HOST_LOCAL_INSTALLATION_READ_ONLY_ATTESTATION' -or
            $attestation.database.evidenceScope -ne 'API_LOGIN_READ_ONLY_CATALOG' -or
            $attestation.database.transactionReadOnly -ne 'on' -or
            $attestation.database.identity.session_user -ne 'mdgsm_api_runtime' -or
            $attestation.database.identity.current_user -ne 'mdgsm_api_runtime' -or
            $attestation.database.identity.database -ne 'mdgsm' -or
            ([int]$attestation.database.identity.server_version_num -lt 180000 -or [int]$attestation.database.identity.server_version_num -ge 190000) -or
            $attestation.database.identity.server_address -ne '127.0.0.1' -or
            [int]$attestation.database.identity.server_port -ne [int]$state.Port) {
            throw 'The read-only attestation did not capture the exact approved API LOGIN identity and transaction-read-only state.'
        }
        if ([string]$attestation.installerState.postgreSqlSystemIdentifier -cne [string]$state.PostgreSqlSystemIdentifier -or
            [string]$attestation.onDiskClusterIdentity.systemIdentifier -cne [string]$state.PostgreSqlSystemIdentifier -or
            [string]$attestation.onDiskClusterIdentity.method -cne 'pg_controldata' -or
            [string]$attestation.onDiskClusterIdentity.dataDirectory -cne (Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18\data')) {
            throw 'The read-only attestation does not independently verify the immutable on-disk PostgreSQL cluster identity.'
        }
        $o46Capabilities = $attestation.database.effective_bootstrap_capabilities
        if ([string]$o46Capabilities.o46_authorization_state -notin @('UNINITIALIZED','PROVISIONED_NO_ROUTINES','ROUTINES_PRESENT')) {
            throw 'The read-only attestation reports O-46 authorization drift or an invalid partial state.'
        }
        if ([string]$o46Capabilities.o46_authorization_state -eq 'UNINITIALIZED' -and
            ($membershipState.Trim() -ne 'base-only' -or
             [bool]$o46Capabilities.executor_role_exists -or
             [bool]$o46Capabilities.function_owner_role_exists -or
             [bool]$o46Capabilities.identity_bootstrap_schema_exists)) {
            throw 'An uninitialized O-46 state must not contain O-46 roles, schema, or API role edge.'
        }
        if ([string]$o46Capabilities.o46_authorization_state -in @('PROVISIONED_NO_ROUTINES','ROUTINES_PRESENT') -and
            ($membershipState.Trim() -ne 'base-plus-o46' -or
             -not [bool]$o46Capabilities.executor_role_attributes_exact -or
             -not [bool]$o46Capabilities.function_owner_role_attributes_exact -or
             -not [bool]$o46Capabilities.api_runtime_role_attributes_exact -or
             -not [bool]$o46Capabilities.runtime_group_role_attributes_exact -or
             -not [bool]$o46Capabilities.api_runtime_base_membership_exact -or
             -not [bool]$o46Capabilities.api_executor_membership_exact -or
             -not [bool]$o46Capabilities.api_executor_set_capability -or
             [bool]$o46Capabilities.api_executor_inherited_usage -or
             -not [bool]$o46Capabilities.schema_owner_is_function_owner -or
             -not [bool]$o46Capabilities.executor_schema_usage -or
             [bool]$o46Capabilities.executor_schema_create -or
             [bool]$o46Capabilities.runtime_schema_usage -or
             [bool]$o46Capabilities.migration_runner_schema_usage -or
             -not [bool]$o46Capabilities.schema_acl_exact -or
             -not [bool]$o46Capabilities.executor_has_no_direct_relation_privileges -or
             -not [bool]$o46Capabilities.executor_has_no_sequence_privileges -or
             -not [bool]$o46Capabilities.function_owner_default_acl_clean -or
             -not [bool]$o46Capabilities.o46_membership_graph_exact)) {
            throw 'The read-only O-46 catalog evidence does not satisfy the exact v0.6 role, membership, schema and executor capability boundary.'
        }
        if ([string]$o46Capabilities.o46_authorization_state -eq 'ROUTINES_PRESENT' -and
            -not [bool]$o46Capabilities.routine_set_contract_exact) {
            throw 'The O-46 routine set is present but its function-owner/SECURITY DEFINER/EXECUTE contract is invalid.'
        }
        if ([string]$o46Capabilities.o46_authorization_state -eq 'PROVISIONED_NO_ROUTINES' -and
            ([bool]$o46Capabilities.issue_routine_exists -or [bool]$o46Capabilities.claim_routine_exists)) {
            throw 'The provisioned-no-routines state unexpectedly contains one of the O-46 routines.'
        }
        $postgresDataRootAcl = $attestation.postgresqlDataRootAcl
        $expectedPgCtlPath = [System.IO.Path]::GetFullPath((Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18\bin\pg_ctl.exe'))
        $expectedPgDataDirectory = [System.IO.Path]::GetFullPath((Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18\data'))
        if ($attestation.postgresqlService.state -ne 'Running' -or
            -not [string]::Equals(([string]$attestation.postgresqlService.startName).Trim(), 'NT AUTHORITY\LocalService', [StringComparison]::OrdinalIgnoreCase) -or
            [string]$attestation.postgresqlService.serviceSid -ne [string]$postgresDataRootAcl.serviceAccountSid -or
            [string]$attestation.postgresqlService.serviceSidType -notmatch '(?i)UNRESTRICTED' -or
            [string]$attestation.postgresqlService.serviceBinaryPath -notmatch [regex]::Escape($expectedPgCtlPath) -or
            [string]$attestation.postgresqlService.serviceBinaryPath -notmatch [regex]::Escape($expectedPgDataDirectory)) {
            throw 'The read-only attestation did not prove the live PostgreSQL LocalService identity, dedicated SID, binary and data-directory binding.'
        }

        if ([string]$attestation.protectedConnectionFileOwnerSid -cne [string]$state.ProvisioningAdminSid) {
            throw 'The read-only attestation does not match the original provisioning administrator that owns the protected API credential file.'
        }

        $connectionFileAces = @($attestation.protectedConnectionFileAcl)
        $connectionServiceSid = [string]$attestation.windowsService.serviceSid
        $connectionServiceAces = @($connectionFileAces | Where-Object { [string]$_.sid -eq $connectionServiceSid })
        $connectionSystemAces = @($connectionFileAces | Where-Object { [string]$_.sid -eq 'S-1-5-18' })
        $connectionInstallerAces = @($connectionFileAces | Where-Object { [string]$_.sid -eq [string]$state.ProvisioningAdminSid })
        $expectedConnectionReadMask = [int][System.Security.AccessControl.FileSystemRights]::Read -bor
            [int][System.Security.AccessControl.FileSystemRights]::Synchronize
        $expectedConnectionFullControlMask = [int][System.Security.AccessControl.FileSystemRights]::FullControl
        if ($connectionFileAces.Count -ne 3 -or
            $connectionServiceAces.Count -ne 1 -or $connectionSystemAces.Count -ne 1 -or $connectionInstallerAces.Count -ne 1 -or
            [string]$connectionServiceAces[0].rights -ne 'Read' -or
            [int]$connectionServiceAces[0].rightsMask -ne $expectedConnectionReadMask -or
            [string]$connectionSystemAces[0].rights -ne 'FullControl' -or
            [int]$connectionSystemAces[0].rightsMask -ne $expectedConnectionFullControlMask -or
            [string]$connectionInstallerAces[0].rights -ne 'FullControl' -or
            [int]$connectionInstallerAces[0].rightsMask -ne $expectedConnectionFullControlMask -or
            @($connectionFileAces | Where-Object { [bool]$_.inherited }).Count -ne 0) {
            throw 'The protected API connection file ACL must be exactly three explicit entries: service Read, SYSTEM and original installer FullControl.'
        }

        $privacyHmacKeyPath = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api') 'identityaccess-privacy-hmac.dpapi'
        $privacyHmacKeyAces = @($attestation.identityAccessPrivacyHmacKeyFileAcl)
        $privacyHmacKeyServiceAces = @($privacyHmacKeyAces | Where-Object { [string]$_.sid -eq $connectionServiceSid })
        $privacyHmacKeySystemAces = @($privacyHmacKeyAces | Where-Object { [string]$_.sid -eq 'S-1-5-18' })
        $privacyHmacKeyInstallerAces = @($privacyHmacKeyAces | Where-Object { [string]$_.sid -eq [string]$state.ProvisioningAdminSid })
        if (-not (Test-Path -LiteralPath $privacyHmacKeyPath -PathType Leaf) -or
            [string]$attestation.identityAccessPrivacyHmacKeyStatus -cne 'VALID_256_BIT' -or
            [string]$attestation.identityAccessPrivacyHmacKeyOwnerSid -cne [string]$state.ProvisioningAdminSid -or
            $privacyHmacKeyAces.Count -ne 3 -or
            $privacyHmacKeyServiceAces.Count -ne 1 -or $privacyHmacKeySystemAces.Count -ne 1 -or $privacyHmacKeyInstallerAces.Count -ne 1 -or
            [string]$privacyHmacKeyServiceAces[0].rights -ne 'Read' -or
            [int]$privacyHmacKeyServiceAces[0].rightsMask -ne $expectedConnectionReadMask -or
            [string]$privacyHmacKeySystemAces[0].rights -ne 'FullControl' -or
            [int]$privacyHmacKeySystemAces[0].rightsMask -ne $expectedConnectionFullControlMask -or
            [string]$privacyHmacKeyInstallerAces[0].rights -ne 'FullControl' -or
            [int]$privacyHmacKeyInstallerAces[0].rightsMask -ne $expectedConnectionFullControlMask -or
            @($privacyHmacKeyAces | Where-Object { [bool]$_.inherited }).Count -ne 0) {
            throw 'The protected IdentityAccess privacy HMAC key must be a validated 256-bit DPAPI secret with the exact service Read / SYSTEM and original installer FullControl ACL.'
        }

        $dataRootAces = @($postgresDataRootAcl.accessControlEntries)
        $installerAces = @($dataRootAces | Where-Object { [string]$_.sid -eq [string]$state.ProvisioningAdminSid })
        $systemAces = @($dataRootAces | Where-Object { [string]$_.sid -eq 'S-1-5-18' })
        $serviceAces = @($dataRootAces | Where-Object { [string]$_.sid -eq [string]$postgresDataRootAcl.serviceAccountSid })
        $expectedServiceRightsMask = [int][System.Security.AccessControl.FileSystemRights]::Modify -bor
            [int][System.Security.AccessControl.FileSystemRights]::Synchronize
        if ([string]$postgresDataRootAcl.path -cne (Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18') -or
            [string]$postgresDataRootAcl.ownerSid -cne [string]$state.ProvisioningAdminSid -or
            [bool]$postgresDataRootAcl.serviceAccountIsLocalAdministrator -or
            $dataRootAces.Count -ne 3 -or
            $installerAces.Count -ne 1 -or $systemAces.Count -ne 1 -or $serviceAces.Count -ne 1 -or
            [string]$installerAces[0].rights -ne 'FullControl' -or
            [string]$systemAces[0].rights -ne 'FullControl' -or
            [string]$serviceAces[0].rights -ne 'Modify' -or
            [int]$serviceAces[0].rightsMask -ne $expectedServiceRightsMask -or
            @($dataRootAces | Where-Object { [bool]$_.inherited }).Count -ne 0) {
            throw 'The read-only attestation did not prove the exact PostgreSQL data-root owner and three-entry protected ACL.'
        }

        $dataDirectoryAcl = $attestation.postgresqlDataDirectoryAcl
        $dataDirectoryAces = @($dataDirectoryAcl.accessControlEntries)
        $dataDirectoryInstallerAces = @($dataDirectoryAces | Where-Object { [string]$_.sid -eq [string]$state.ProvisioningAdminSid })
        $dataDirectorySystemAces = @($dataDirectoryAces | Where-Object { [string]$_.sid -eq 'S-1-5-18' })
        $dataDirectoryServiceAces = @($dataDirectoryAces | Where-Object { [string]$_.sid -eq [string]$postgresDataRootAcl.serviceAccountSid })
        if ([string]$dataDirectoryAcl.path -cne (Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18\data') -or
            [string]$dataDirectoryAcl.ownerSid -cne [string]$state.ProvisioningAdminSid -or
            $dataDirectoryAces.Count -ne 3 -or
            $dataDirectoryInstallerAces.Count -ne 1 -or $dataDirectorySystemAces.Count -ne 1 -or $dataDirectoryServiceAces.Count -ne 1 -or
            [string]$dataDirectoryInstallerAces[0].rights -ne 'FullControl' -or
            [string]$dataDirectorySystemAces[0].rights -ne 'FullControl' -or
            [string]$dataDirectoryServiceAces[0].rights -ne 'Modify' -or
            [int]$dataDirectoryServiceAces[0].rightsMask -ne $expectedServiceRightsMask -or
            @($dataDirectoryAces | Where-Object { [bool]$_.inherited }).Count -ne 0) {
            throw 'The PostgreSQL cluster data-directory DACL must match the exact installer/SYSTEM/service SID permission contract.'
        }

        $attestationText = Get-Content -LiteralPath $attestationPath -Raw
        if ($attestationText -match '(?i)Password=|PGPASSWORD=|cluster-admin\.dpapi|database-connection\.dpapi') {
            throw 'The read-only attestation unexpectedly contains credential or secret-file material.'
        }
        Write-Host 'PASS: API LOGIN read-only catalog attestation verified session_user/current_user, PostgreSQL version/database, schema/relation/function ACL inventory and transaction_read_only=on.'
    }
    finally {
        if (Test-Path -LiteralPath $attestationPath) {
            Remove-Item -LiteralPath $attestationPath -Force -ErrorAction SilentlyContinue
        }
    }

    $apiSettings = Get-Content -LiteralPath (Join-Path $installDirectory 'Api\appsettings.Production.json') -Raw
    if ($apiSettings -match 'Password=|mdgsm_api_runtime.{0,30}Password') {
        throw 'The API checked-in production configuration contains a database credential.'
    }
    $migrationProvisioningProof = Join-Path $PSScriptRoot 'Test-MDGsmApplicationMigrationProvisioning.ps1'
    if (-not (Test-Path -LiteralPath $migrationProvisioningProof -PathType Leaf)) {
        throw 'The Windows real-migration provisioning proof script is missing.'
    }
    & $migrationProvisioningProof -Phase $Phase
    Write-Host ("PASS: PostgreSQL 18.7 identity, application migrations, migration_runner → mdgsm_schema_owner, API LOGIN/membership, protected secret preservation, read-only catalog export and exact service/DACL checks verified after '$Phase'.")
}

function Unprotect-TestSecret([string] $Path) {
    $cipher = [System.IO.File]::ReadAllBytes($Path)
    $plain = $null
    try {
        $plain = [System.Security.Cryptography.ProtectedData]::Unprotect(
            $cipher, $null, [System.Security.Cryptography.DataProtectionScope]::LocalMachine)
        return [System.Text.Encoding]::UTF8.GetString($plain)
    }
    finally {
        [System.Array]::Clear($cipher, 0, $cipher.Length)
        if ($null -ne $plain) { [System.Array]::Clear($plain, 0, $plain.Length) }
    }
}

function Invoke-SystemUninstaller([string] $Phase) {
    if (-not (Test-Path -LiteralPath $uninstaller -PathType Leaf)) {
        throw "Inno Setup uninstaller was not found during phase '$Phase'."
    }
    $process = Start-Process -FilePath $uninstaller -ArgumentList '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' -Wait -PassThru
    if ($null -eq $process -or $process.ExitCode -ne 0) {
        $code = if ($null -eq $process) { 'no-process-result' } else { [string]$process.ExitCode }
        throw "Uninstaller phase '$Phase' failed with exit code $code."
    }

    $deadline = (Get-Date).AddSeconds(30)
    do {
        Start-Sleep -Milliseconds 500
        $service = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
    } while ($null -ne $service -and (Get-Date) -lt $deadline)
    if ($null -ne $service) { throw "Windows service registration remains after uninstall phase '$Phase'." }
    if (Test-Path -LiteralPath $installDirectory) { throw "Program Files directory remains after uninstall phase '$Phase'." }
    Write-Host ("PASS: service and Program Files removed during phase '" + $Phase + "'.")
}

function Invoke-ExpectedImporterFailure([string] $ImporterPath, [string] $BundlePath, [string] $InstallDirectory, [string] $Label) {
    $null = & $powerShell51 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $ImporterPath -ConnectionFile $BundlePath -InstallDirectory $InstallDirectory 2>&1
    $exitCode = $LASTEXITCODE
    if ($exitCode -eq 0) {
        throw "The client trust importer accepted a negative certificate case: $Label."
    }
    Write-Host ("PASS: client trust importer rejected " + $Label + ".")
}

function Assert-DefaultTlsRejected([string] $Uri, [string] $Label) {
    $client = [System.Net.Http.HttpClient]::new()
    $client.Timeout = [TimeSpan]::FromSeconds(6)
    $response = $null
    $failure = $null
    try {
        $response = $client.GetAsync($Uri).GetAwaiter().GetResult()
    } catch {
        $failure = $_.Exception
    } finally {
        if ($null -ne $response) { $response.Dispose() }
        $client.Dispose()
    }

    if ($null -eq $failure) {
        throw "The platform TLS client accepted $Label; certificate validation may have been bypassed."
    }
    Write-Host ("PASS: platform TLS validation rejected " + $Label + ".")
}

function Assert-ApiTlsLoaderFailsClosed([string] $Thumbprint, [string] $ExpectedText, [string] $Label) {
    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $originalConfig = [System.IO.File]::ReadAllText($networkConfigPath, [System.Text.Encoding]::UTF8)
    $log = Join-Path $env:TEMP ('MD-Gsm-TlsLoader-' + [Guid]::NewGuid().ToString('N') + '.log')
    $temporaryConfig = $networkConfigPath + '.test-tmp'
    $process = $null
    try {
        $config = $originalConfig | ConvertFrom-Json
        $config.Network.CertificateThumbprint = $Thumbprint
        [System.IO.File]::WriteAllText($temporaryConfig, ($config | ConvertTo-Json -Depth 8), [System.Text.UTF8Encoding]::new($false))
        Move-Item -LiteralPath $temporaryConfig -Destination $networkConfigPath -Force

        $apiExe = Join-Path $env:ProgramFiles 'MD-Gsm\Api\MDGsm.Api.exe'
        $process = Start-Process -FilePath $apiExe -PassThru -RedirectStandardOutput $log -RedirectStandardError ($log + '.err')
        # A cold Windows runner can take longer than the old 12-second bound to
        # initialize the certificate provider. A timeout is inconclusive; it is
        # not evidence that the API accepted the invalid certificate.
        $startupTimeoutMilliseconds = 45000
        if (-not $process.WaitForExit($startupTimeoutMilliseconds)) {
            $processId = $process.Id
            Stop-Process -Id $processId -Force -ErrorAction SilentlyContinue
            $null = $process.WaitForExit(5000)

            $timeoutOutput = ''
            if (Test-Path -LiteralPath $log) { $timeoutOutput += Get-Content -LiteralPath $log -Raw }
            if (Test-Path -LiteralPath ($log + '.err')) { $timeoutOutput += Get-Content -LiteralPath ($log + '.err') -Raw }
            if ($timeoutOutput.Length -gt 4096) {
                $timeoutOutput = $timeoutOutput.Substring($timeoutOutput.Length - 4096)
            }
            throw ("API TLS rejection probe timed out after 45 seconds for " + $Label +
                "; fail-closed startup was not confirmed. ProcessId=" + $processId +
                "; output=" + $timeoutOutput)
        }

        $combinedOutput = ''
        if (Test-Path -LiteralPath $log) { $combinedOutput += Get-Content -LiteralPath $log -Raw }
        if (Test-Path -LiteralPath ($log + '.err')) { $combinedOutput += Get-Content -LiteralPath ($log + '.err') -Raw }
        if ($process.ExitCode -eq 0 -or $combinedOutput -notlike ('*' + $ExpectedText + '*')) {
            throw ("API TLS certificate loader did not fail closed for " + $Label + ". ExitCode=" + $process.ExitCode + "; output=" + $combinedOutput)
        }
        Write-Host ("PASS: API startup rejected " + $Label + " before opening its HTTPS listener.")
    } finally {
        if ($null -ne $process) {
            try {
                $process.Refresh()
                if (-not $process.HasExited) {
                    Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
                    $null = $process.WaitForExit(5000)
                }
            } catch {
                # The child may have exited between Refresh() and HasExited.
            }
            $process.Dispose()
        }
        if (Test-Path -LiteralPath $temporaryConfig) { Remove-Item -LiteralPath $temporaryConfig -Force -ErrorAction SilentlyContinue }
        [System.IO.File]::WriteAllText($networkConfigPath, $originalConfig, [System.Text.UTF8Encoding]::new($false))
        Remove-Item -LiteralPath $log -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath ($log + '.err') -Force -ErrorAction SilentlyContinue
    }
}

function Invoke-TlsNegativeProbes([string] $RootThumbprint) {
    $rootCertificate = Get-Item -LiteralPath ("Cert:\LocalMachine\My\" + $RootThumbprint) -ErrorAction Stop
    if (-not $rootCertificate.HasPrivateKey) {
        throw 'The server root CA signing key is not available for disposable TLS negative probes.'
    }

    $temporaryMachineThumbprints = [System.Collections.Generic.List[string]]::new()
    $temporaryUserThumbprints = [System.Collections.Generic.List[string]]::new()
    try {
        $wrongNameCertificate = New-SelfSignedCertificate -Type SSLServerAuthentication -Subject 'CN=wrong-host.invalid' -DnsName 'wrong-host.invalid' -Signer $rootCertificate -CertStoreLocation Cert:\LocalMachine\My -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA256 -KeyExportPolicy Exportable -NotAfter (Get-Date).AddDays(30)
        $temporaryMachineThumbprints.Add($wrongNameCertificate.Thumbprint)
        Assert-ApiTlsLoaderFailsClosed $wrongNameCertificate.Thumbprint 'subject alternative name does not match' 'a trusted TLS certificate with the wrong server identity'
        $wrongNameServer = [MDGsmIntegration.TemporaryTlsServer]::new([System.Net.IPAddress]::Loopback, $wrongNameCertificate)
        try {
            Assert-DefaultTlsRejected ('https://127.0.0.1:{0}/health/live' -f $wrongNameServer.Port) 'a trusted certificate with a mismatched host name'
        } finally {
            $wrongNameServer.Dispose()
        }

        $sha1LeafCertificate = New-SelfSignedCertificate -Type SSLServerAuthentication -Subject 'CN=127.0.0.1' -Signer $rootCertificate -CertStoreLocation Cert:\LocalMachine\My -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA1 -KeyExportPolicy Exportable -NotAfter (Get-Date).AddDays(30) -TextExtension @('2.5.29.17={text}IPAddress=127.0.0.1')
        $temporaryMachineThumbprints.Add($sha1LeafCertificate.Thumbprint)
        Assert-ApiTlsLoaderFailsClosed $sha1LeafCertificate.Thumbprint 'signature algorithm is not SHA-256 with RSA' 'a SHA-1-signed TLS server certificate'

        $expiredLeafCertificate = New-SelfSignedCertificate -Type SSLServerAuthentication -Subject 'CN=127.0.0.1' -Signer $rootCertificate -CertStoreLocation Cert:\LocalMachine\My -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 -KeyExportPolicy Exportable -NotBefore (Get-Date).AddDays(-30) -NotAfter (Get-Date).AddDays(-1) -TextExtension @('2.5.29.17={text}IPAddress=127.0.0.1')
        $temporaryMachineThumbprints.Add($expiredLeafCertificate.Thumbprint)
        Assert-ApiTlsLoaderFailsClosed $expiredLeafCertificate.Thumbprint 'configured API TLS certificate is not currently valid' 'an expired machine-store server certificate'
        Assert-ApiTlsLoaderFailsClosed ('0000000000000000000000000000000000000000') 'configured API TLS certificate is missing or ambiguous' 'a missing machine-store certificate thumbprint'
        $expiredServer = [MDGsmIntegration.TemporaryTlsServer]::new([System.Net.IPAddress]::Loopback, $expiredLeafCertificate)
        try {
            Assert-DefaultTlsRejected ('https://127.0.0.1:{0}/health/live' -f $expiredServer.Port) 'an expired TLS server certificate'
        } finally {
            $expiredServer.Dispose()
        }

        $untrustedCertificate = New-SelfSignedCertificate -Type SSLServerAuthentication -Subject 'CN=127.0.0.1' -CertStoreLocation Cert:\CurrentUser\My -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 -KeyExportPolicy Exportable -NotAfter (Get-Date).AddDays(30) -TextExtension @('2.5.29.17={text}IPAddress=127.0.0.1')
        $temporaryUserThumbprints.Add($untrustedCertificate.Thumbprint)
        $untrustedServer = [MDGsmIntegration.TemporaryTlsServer]::new([System.Net.IPAddress]::Loopback, $untrustedCertificate)
        try {
            Assert-DefaultTlsRejected ('https://127.0.0.1:{0}/health/live' -f $untrustedServer.Port) 'a self-signed certificate that is not trusted'
        } finally {
            $untrustedServer.Dispose()
        }

        $probeListener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
        $probeListener.Start()
        $closedPort = ([System.Net.IPEndPoint]$probeListener.LocalEndpoint).Port
        $probeListener.Stop()
        Assert-DefaultTlsRejected ('https://127.0.0.1:{0}/health/live' -f $closedPort) 'a disconnected API endpoint'
    } finally {
        foreach ($thumbprint in $temporaryMachineThumbprints) {
            Remove-Item -LiteralPath ("Cert:\LocalMachine\My\" + $thumbprint) -Force -ErrorAction SilentlyContinue
        }
        foreach ($thumbprint in $temporaryUserThumbprints) {
            Remove-Item -LiteralPath ("Cert:\CurrentUser\My\" + $thumbprint) -Force -ErrorAction SilentlyContinue
        }
    }
}

function Assert-ProductionRequiresHttpsConfiguration {
    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $hiddenConfigPath = $networkConfigPath + '.production-negative-test'
    $apiExe = Join-Path $installDirectory 'Api\MDGsm.Api.exe'
    $stdoutPath = Join-Path $env:TEMP 'MD-Gsm-NoNetworkConfig.stdout.log'
    $stderrPath = Join-Path $env:TEMP 'MD-Gsm-NoNetworkConfig.stderr.log'
    $oldEnvironment = $env:ASPNETCORE_ENVIRONMENT
    $oldDotnetEnvironment = $env:DOTNET_ENVIRONMENT
    $networkEnvironmentNames = @(
        'Network__Mode',
        'Network__BindAddress',
        'Network__Port',
        'Network__ServerName',
        'Network__CertificateThumbprint',
        'Network__RootCaThumbprint',
        'Network__ApiBaseUrl',
        'Network__RemoteAccessEnabled',
        'Network__InterfaceAlias',
        'Network__NetworkCidr',
        'Network__WindowsProfile'
    )
    $oldNetworkEnvironment = @{}
    foreach ($name in $networkEnvironmentNames) {
        $existingValue = Get-Item -Path ('Env:' + $name) -ErrorAction SilentlyContinue
        $oldNetworkEnvironment[$name] = [pscustomobject]@{
            Present = ($null -ne $existingValue)
            Value = if ($null -eq $existingValue) { $null } else { [string]$existingValue.Value }
        }
    }

    $networkTaskNames = @(
        'MD-Gsm Setup Network Reconcile',
        'MD-Gsm API TLS Certificate Renewal'
    )
    $networkTaskStates = @()
    foreach ($taskName in $networkTaskNames) {
        $task = Get-ScheduledTask -TaskName $taskName -ErrorAction Stop
        $networkTaskStates += [pscustomobject]@{
            Name = $taskName
            WasEnabled = [bool]$task.Settings.Enabled
        }
    }

    try {
        Stop-Service -Name $serviceName -Force
        $deadline = (Get-Date).AddSeconds(30)
        do {
            Start-Sleep -Milliseconds 500
            $service = Get-Service -Name $serviceName
        } while ($service.Status -ne 'Stopped' -and (Get-Date) -lt $deadline)
        if ($service.Status -ne 'Stopped') {
            throw 'Could not stop the API before the production no-network-config test.'
        }

        # Both SYSTEM tasks can rewrite api-network.json. Wait for any active
        # invocation to finish and pause both writers for this isolated test.
        $taskDeadline = (Get-Date).AddSeconds(60)
        $allNetworkTasksIdle = $false
        do {
            $allNetworkTasksIdle = $true
            foreach ($taskState in $networkTaskStates) {
                $task = Get-ScheduledTask -TaskName $taskState.Name -ErrorAction Stop
                if ($task.State -ne 'Ready' -and
                    -not ($task.State -eq 'Disabled' -and -not $taskState.WasEnabled)) {
                    $allNetworkTasksIdle = $false
                    break
                }
            }
            if (-not $allNetworkTasksIdle) { Start-Sleep -Milliseconds 500 }
        } while (-not $allNetworkTasksIdle -and (Get-Date) -lt $taskDeadline)
        if (-not $allNetworkTasksIdle) {
            throw 'A SYSTEM network configuration task did not become idle before the negative configuration test.'
        }

        foreach ($taskState in $networkTaskStates) {
            if ($taskState.WasEnabled) {
                Disable-ScheduledTask -TaskName $taskState.Name -ErrorAction Stop | Out-Null
            }
            $task = Get-ScheduledTask -TaskName $taskState.Name -ErrorAction Stop
            if ([bool]$task.Settings.Enabled) {
                throw ('The SYSTEM network configuration task remained enabled during the negative test: ' + $taskState.Name)
            }
        }

        # Retain the real, valid HTTPS values as an adversarial generic
        # configuration source. With the machine file hidden, these values
        # must not be accepted as a substitute for the installer-owned file.
        $machineNetworkConfig = Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15
        $machineNetwork = $machineNetworkConfig.Network
        if ($machineNetwork.Mode -ne 'Https' -or
            [string]::IsNullOrWhiteSpace([string]$machineNetwork.BindAddress) -or
            [int]$machineNetwork.Port -lt 1024 -or [int]$machineNetwork.Port -gt 65535 -or
            [string]::IsNullOrWhiteSpace([string]$machineNetwork.ServerName) -or
            [string]::IsNullOrWhiteSpace([string]$machineNetwork.CertificateThumbprint) -or
            [string]::IsNullOrWhiteSpace([string]$machineNetwork.RootCaThumbprint)) {
            throw 'The negative test requires a complete valid HTTPS fixture before hiding the machine-local file.'
        }

        # Clear inherited overrides, then deliberately repopulate the exact
        # valid machine HTTPS values as process environment variables.
        foreach ($name in $networkEnvironmentNames) {
            Remove-Item -Path ('Env:' + $name) -ErrorAction SilentlyContinue
        }
        $env:Network__Mode = [string]$machineNetwork.Mode
        $env:Network__BindAddress = [string]$machineNetwork.BindAddress
        $env:Network__Port = [string]$machineNetwork.Port
        $env:Network__ServerName = [string]$machineNetwork.ServerName
        $env:Network__CertificateThumbprint = [string]$machineNetwork.CertificateThumbprint
        $env:Network__RootCaThumbprint = [string]$machineNetwork.RootCaThumbprint
        $env:Network__ApiBaseUrl = [string]$machineNetwork.ApiBaseUrl
        $env:ASPNETCORE_ENVIRONMENT = 'Production'
        $env:DOTNET_ENVIRONMENT = 'Production'

        if (Test-Path -LiteralPath $hiddenConfigPath) {
            throw 'A stale hidden network configuration fixture exists; refusing to overwrite it.'
        }
        Move-Item -LiteralPath $networkConfigPath -Destination $hiddenConfigPath -Force
        if (-not (Test-Path -LiteralPath $hiddenConfigPath -PathType Leaf) -or
            (Test-Path -LiteralPath $networkConfigPath)) {
            throw 'The negative test could not establish an absent machine-local HTTPS configuration file.'
        }

        $process = Start-Process -FilePath $apiExe -PassThru -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
        if (-not $process.WaitForExit(12000)) {
            $startupOutput = ''
            if (Test-Path -LiteralPath $stdoutPath) { $startupOutput += Get-Content -LiteralPath $stdoutPath -Raw }
            if (Test-Path -LiteralPath $stderrPath) { $startupOutput += Get-Content -LiteralPath $stderrPath -Raw }
            $networkConfigReappeared = Test-Path -LiteralPath $networkConfigPath -PathType Leaf
            Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
            $process.WaitForExit(5000)
            throw ('The Production API continued running when its HTTPS network configuration was absent. ' +
                'MachineConfigReappeared=' + [string]$networkConfigReappeared +
                '; StartupOutput=' + $startupOutput)
        }

        $output = ''
        if (Test-Path -LiteralPath $stdoutPath) { $output += Get-Content -LiteralPath $stdoutPath -Raw }
        if (Test-Path -LiteralPath $stderrPath) { $output += Get-Content -LiteralPath $stderrPath -Raw }
        if ($process.ExitCode -eq 0 -or
            $output -notlike '*Production API startup requires the machine-local HTTPS network configuration*') {
            throw ('Production API did not fail closed with the expected startup error. ExitCode=' + $process.ExitCode + '; output=' + $output)
        }

        if (@(Get-NetTCPConnection -LocalPort 5080 -State Listen -ErrorAction SilentlyContinue).Count -gt 0 -or
            @(Get-NetTCPConnection -LocalPort 5081 -State Listen -ErrorAction SilentlyContinue).Count -gt 0) {
            throw 'An API TCP listener remained active after the Production HTTPS configuration was removed.'
        }
        Write-Host 'PASS: Production API requires a complete machine-local HTTPS configuration; generic environment overrides cannot replace the file.'
    } finally {
        if (Test-Path -LiteralPath $hiddenConfigPath) {
            Move-Item -LiteralPath $hiddenConfigPath -Destination $networkConfigPath -Force
        }
        foreach ($entry in $oldNetworkEnvironment.GetEnumerator()) {
            if ($entry.Value.Present) {
                Set-Item -Path ('Env:' + $entry.Key) -Value $entry.Value.Value
            } else {
                Remove-Item -Path ('Env:' + $entry.Key) -ErrorAction SilentlyContinue
            }
        }
        if ($null -eq $oldEnvironment) { Remove-Item Env:ASPNETCORE_ENVIRONMENT -ErrorAction SilentlyContinue }
        else { $env:ASPNETCORE_ENVIRONMENT = $oldEnvironment }
        if ($null -eq $oldDotnetEnvironment) { Remove-Item Env:DOTNET_ENVIRONMENT -ErrorAction SilentlyContinue }
        else { $env:DOTNET_ENVIRONMENT = $oldDotnetEnvironment }

        foreach ($taskState in $networkTaskStates) {
            if ($taskState.WasEnabled) {
                Enable-ScheduledTask -TaskName $taskState.Name -ErrorAction Stop | Out-Null
            } else {
                Disable-ScheduledTask -TaskName $taskState.Name -ErrorAction Stop | Out-Null
            }
        }

        Remove-Item -LiteralPath $stdoutPath -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $stderrPath -Force -ErrorAction SilentlyContinue
        Start-Service -Name $serviceName
        $restartDeadline = (Get-Date).AddSeconds(40)
        do {
            Start-Sleep -Milliseconds 500
            $service = Get-Service -Name $serviceName
        } while ($service.Status -ne 'Running' -and (Get-Date) -lt $restartDeadline)
        if ($service.Status -ne 'Running') {
            throw 'The API did not return to Running after the Production no-network-config test.'
        }
    }

    Assert-ServiceReady 'production-requires-https-config-restored'
}
function Invoke-NetworkProvisioner([string] $Label) {
    $networkScript = Join-Path $installDirectory 'Configure-MDGsmNetwork.ps1'
    $output = & $powerShell51 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $networkScript -InstallDirectory $installDirectory -RenewOnly 2>&1
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
        $serviceDiagnostics = ''
        try {
            $serviceDiagnostics = Get-ServiceFailureDiagnostics $Label
        } catch {
            $serviceDiagnostics = 'Service diagnostic collection failed: ' + $_.Exception.GetType().FullName
        }
        $serviceDiagnostics = [regex]::Replace(
            [string]$serviceDiagnostics,
            '(?im)(password|passwd|secret|token|connectionstring)\s*[:=]\s*[^;\r\n]+',
            '$1=<redacted>')
        throw ("Network provisioner failed during " + $Label + " (exit " + $exitCode + ")." +
            [Environment]::NewLine + ($output -join [Environment]::NewLine) +
            [Environment]::NewLine + '=== SERVICE START FAILURE DIAGNOSTICS ===' +
            [Environment]::NewLine + $serviceDiagnostics)
    }
    Write-Host ("PASS: automatic network provisioner completed during " + $Label + ".")
}


function Write-ExistingSetupStateBytes([string] $Path, [byte[]] $Bytes) {
    if (-not [System.IO.File]::Exists($Path) -or $null -eq $Bytes -or $Bytes.Length -eq 0) {
        throw 'The existing installer-owned Setup state file and non-empty replacement bytes are required.'
    }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw 'The Setup state fixture path is a reparse point; refusing to write through it.'
    }

    $beforeAcl = Get-Acl -LiteralPath $Path -ErrorAction Stop
    $beforeOwner = $beforeAcl.GetOwner([System.Security.Principal.SecurityIdentifier]).Value
    if ($beforeOwner -cne 'S-1-5-18' -or -not $beforeAcl.AreAccessRulesProtected) {
        throw 'The pre-existing Setup state fixture does not have the exact protected SYSTEM ownership boundary.'
    }
    $securitySections = [System.Security.AccessControl.AccessControlSections]::Access -bor
        [System.Security.AccessControl.AccessControlSections]::Owner
    $beforeSecurity = $beforeAcl.GetSecurityDescriptorSddlForm($securitySections)

    # This is a disposable CI fixture only. Open the already SYSTEM-owned file
    # and replace its bytes in place; do not File.Replace it with a temp file
    # created by the Administrator test process, because ReplaceFile preserves
    # DACLs but does not promise to preserve the original file owner.
    $stream = $null
    $openDeadline = [DateTime]::UtcNow.AddSeconds(10)
    do {
        try {
            $stream = [System.IO.File]::Open(
                $Path,
                [System.IO.FileMode]::Open,
                [System.IO.FileAccess]::Write,
                [System.IO.FileShare]::None)
        } catch [System.IO.IOException] {
            if ([DateTime]::UtcNow -ge $openDeadline) { throw }
            Start-Sleep -Milliseconds 100
        }
    } while ($null -eq $stream)
    try {
        $stream.SetLength(0)
        $stream.Write($Bytes, 0, $Bytes.Length)
        $stream.Flush($true)
    } finally {
        $stream.Dispose()
    }

    $afterAcl = Get-Acl -LiteralPath $Path -ErrorAction Stop
    $afterOwner = $afterAcl.GetOwner([System.Security.Principal.SecurityIdentifier]).Value
    $afterSecurity = $afterAcl.GetSecurityDescriptorSddlForm($securitySections)
    if ($afterOwner -cne $beforeOwner -or
        -not $afterAcl.AreAccessRulesProtected -or
        $afterSecurity -cne $beforeSecurity) {
        throw 'The Setup state fixture write changed its pre-existing SYSTEM owner or protected DACL.'
    }
}

function Restore-TestSetupLifecycleState {
    if ($null -eq $script:setupLifecycleOriginalBytes) { return }
    $statePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup\setup-state.json'
    try {
        Write-ExistingSetupStateBytes -Path $statePath -Bytes $script:setupLifecycleOriginalBytes
        $deadline = [DateTime]::UtcNow.AddMinutes(2)
        do {
            Start-Sleep -Seconds 1
            $networkPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
            $networkState = (Read-MachineLocalNetworkConfiguration -TimeoutSeconds 2).Network
            $rule = Get-NetFirewallRule -Name 'MDGsmApiHttps5081' -ErrorAction SilentlyContinue
            $bundle = Join-Path $env:PUBLIC 'Documents\MD-Gsm-Client-Connection.mdgsm.json'
        } while (([bool]$networkState.RemoteAccessEnabled -or $null -ne $rule -or (Test-Path -LiteralPath $bundle)) -and [DateTime]::UtcNow -lt $deadline)
        if ([bool]$networkState.RemoteAccessEnabled -or $null -ne $rule -or (Test-Path -LiteralPath $bundle)) {
            throw 'The LocalSystem network re-evaluation task did not close remote exposure after restoring the incomplete real Setup state.'
        }
        Write-Host 'PASS: restoring the genuine OwnerBound-only Central Setup state automatically returned the server to HTTPS loopback-only mode.'
    } finally {
        [System.Array]::Clear($script:setupLifecycleOriginalBytes, 0, $script:setupLifecycleOriginalBytes.Length)
        $script:setupLifecycleOriginalBytes = $null
    }
}

function Invoke-SetupCompletionNetworkActivationTest {
    $statePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup\setup-state.json'
    $networkPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $bundlePath = Join-Path $env:PUBLIC 'Documents\MD-Gsm-Client-Connection.mdgsm.json'
    $script:setupLifecycleOriginalBytes = [System.IO.File]::ReadAllBytes($statePath)
    try {
        $initialState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        $initialNetwork = (Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15).Network
        $initialRule = Get-NetFirewallRule -Name 'MDGsmApiHttps5081' -ErrorAction SilentlyContinue
        $installationId = [string]$initialState.InstallationId
        $setupOperationId = [string]$initialState.SetupOperationId
        $ownerReceipt = $initialState.Receipts.OwnerBound
        if ([string]$initialState.Status -cne 'OwnerBound' -or
            $null -eq $ownerReceipt -or
            [string]$ownerReceipt.Status -cne 'Committed' -or
            [string]$ownerReceipt.InstallationId -cne $installationId -or
            [string]$ownerReceipt.SetupOperationId -cne $setupOperationId -or
            [string]$ownerReceipt.ReceiptId -cne $setupOperationId -or
            [Guid]::Empty -eq [Guid]::Parse([string]$ownerReceipt.AccountId) -or
            $null -ne $initialState.Receipts.OrganizationCreated -or
            $null -ne $initialState.Receipts.InitialFiscalPeriodCreated) {
            throw 'The network-gate test requires the genuine OwnerBound receipt and no Organization/FiscalPeriod receipts.'
        }
        if ([bool]$initialNetwork.RemoteAccessEnabled -or
            [string]$initialNetwork.BindAddress -cne '127.0.0.1' -or
            $null -ne $initialRule -or
            (Test-Path -LiteralPath $bundlePath)) {
            throw 'The genuine OwnerBound receipt alone opened LAN access before Organization and FiscalPeriod receipts existed.'
        }

        $createdAt = [DateTimeOffset]::UtcNow.ToString('O')
        $ownerAccountId = [string]$ownerReceipt.AccountId
        $organizationReceiptId = '018f0000-0000-7000-8000-000000000091'
        $fiscalPeriodReceiptId = '018f0000-0000-7000-8000-000000000092'
        $completedReceiptId = '018f0000-0000-7000-8000-000000000093'
        $organizationId = '018f0000-0000-7000-8000-000000000094'
        $organizationUnitId = '018f0000-0000-7000-8000-000000000095'
        $branchId = '018f0000-0000-7000-8000-000000000096'
        $warehouseId = '018f0000-0000-7000-8000-000000000097'
        $branchAssignmentId = '018f0000-0000-7000-8000-000000000098'
        $warehouseAssignmentId = '018f0000-0000-7000-8000-000000000099'
        $fiscalPeriodId = '018f0000-0000-7000-8000-00000000009a'
        $organizationFingerprint = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
        $fiscalPeriodFingerprint = 'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc'
        $completedFingerprint = 'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd'

        # Build a complete disposable v2 lifecycle fixture. The privileged network
        # task independently validates the owner-issued receipt, every module
        # receipt, resource continuity and the Platform Completed projection.
        $initialState.SchemaVersion = 2
        $initialState.Version = 8
        $initialState.PendingAttempt = $null
        $initialState.RecoveryCode = $null
        $initialState.RecoveryReason = $null
        $initialState.Status = 'Completed'
        $initialState.UpdatedAtUtc = $createdAt
        $initialState.CompletedAtUtc = $createdAt
        $initialState.Receipts = [pscustomobject][ordered]@{
            OwnerBound = $ownerReceipt
            OrganizationCreated = [pscustomobject][ordered]@{
                Status = 'Committed'; InstallationId = $installationId; SetupOperationId = $setupOperationId
                Owner = 'Organization'; ReceiptId = $organizationReceiptId; ModuleReceiptId = $organizationReceiptId
                PayloadFingerprint = $organizationFingerprint; CommittedAtUtc = $createdAt; CreatedAtUtc = $createdAt
                OrganizationId = $organizationId; OrganizationUnitId = $organizationUnitId
                BranchId = $branchId; WarehouseId = $warehouseId; OwnerAccountId = $ownerAccountId
                AccountBranchAssignmentId = $branchAssignmentId; AccountWarehouseAssignmentId = $warehouseAssignmentId
                ResourceReferences = [pscustomobject][ordered]@{
                    AccountId = $ownerAccountId; OrganizationId = $organizationId
                    OrganizationUnitId = $organizationUnitId; BranchId = $branchId; WarehouseId = $warehouseId
                    OwnerAccountId = $ownerAccountId; AccountBranchAssignmentId = $branchAssignmentId
                    AccountWarehouseAssignmentId = $warehouseAssignmentId
                }
            }
            InitialFiscalPeriodCreated = [pscustomobject][ordered]@{
                Status = 'Committed'; InstallationId = $installationId; SetupOperationId = $setupOperationId
                Owner = 'Accounting'; ReceiptId = $fiscalPeriodReceiptId; ModuleReceiptId = $fiscalPeriodReceiptId
                PayloadFingerprint = $fiscalPeriodFingerprint; CommittedAtUtc = $createdAt; CreatedAtUtc = $createdAt
                OrganizationId = $organizationId; FiscalPeriodId = $fiscalPeriodId
                ResourceReferences = [pscustomobject][ordered]@{
                    OrganizationId = $organizationId; FiscalPeriodId = $fiscalPeriodId
                }
            }
            Completed = [pscustomobject][ordered]@{
                Status = 'Committed'; InstallationId = $installationId; SetupOperationId = $setupOperationId
                Owner = 'Platform'; ReceiptId = $completedReceiptId; ModuleReceiptId = $completedReceiptId
                PayloadFingerprint = $completedFingerprint; CommittedAtUtc = $createdAt; CreatedAtUtc = $createdAt
                AccountId = $ownerAccountId; OwnerAccountId = $ownerAccountId
                OrganizationId = $organizationId; OrganizationUnitId = $organizationUnitId
                BranchId = $branchId; WarehouseId = $warehouseId
                AccountBranchAssignmentId = $branchAssignmentId
                AccountWarehouseAssignmentId = $warehouseAssignmentId
                FiscalPeriodId = $fiscalPeriodId
                ResourceReferences = [pscustomobject][ordered]@{
                    AccountId = $ownerAccountId; OwnerAccountId = $ownerAccountId
                    OrganizationId = $organizationId; OrganizationUnitId = $organizationUnitId
                    BranchId = $branchId; WarehouseId = $warehouseId
                    AccountBranchAssignmentId = $branchAssignmentId
                    AccountWarehouseAssignmentId = $warehouseAssignmentId
                    FiscalPeriodId = $fiscalPeriodId
                }
            }
        }

        # These are disposable CI receipts only. Update the existing SYSTEM-owned
        # state file in place so the synthetic fixture cannot change its owner/DACL.
        # No business rows or production SQL are created by this network-gate test.
        $completedStateBytes = [System.Text.UTF8Encoding]::new($false).GetBytes(
            ($initialState | ConvertTo-Json -Depth 12))
        try {
            Write-ExistingSetupStateBytes -Path $statePath -Bytes $completedStateBytes
        } finally {
            [System.Array]::Clear($completedStateBytes, 0, $completedStateBytes.Length)
        }

        # RemoteAccessEnabled is written before the public bundle, firewall rule,
        # service restart and HTTPS health probe. It is not a completion signal.
        # Wait for the complete fixed SYSTEM task and every externally visible
        # activation artifact before evaluating the disposable receipt fixture.
        $activationDeadline = [DateTime]::UtcNow.AddMinutes(5)
        $networkState = $null
        $firewallRule = $null
        $bundleReady = $false
        $taskState = 'Unknown'
        $taskResult = [uint32]::MaxValue
        $taskLastRun = 'unknown'
        $networkReady = $false
        $taskCompletedSuccessfully = $false
        do {
            Start-Sleep -Seconds 1

            try {
                $networkState = (Read-MachineLocalNetworkConfiguration -TimeoutSeconds 2).Network
            } catch {
                $networkState = $null
            }
            $networkReady = ($null -ne $networkState -and
                [bool]$networkState.RemoteAccessEnabled -and
                [string]$networkState.BindAddress -ne '127.0.0.1')
            $firewallRule = Get-NetFirewallRule -Name 'MDGsmApiHttps5081' -ErrorAction SilentlyContinue
            $bundleReady = Test-Path -LiteralPath $bundlePath -PathType Leaf

            try {
                $task = Get-ScheduledTask -TaskName 'MD-Gsm Setup Network Reconcile' -ErrorAction Stop
                $taskInfo = Get-ScheduledTaskInfo -TaskName 'MD-Gsm Setup Network Reconcile' -ErrorAction Stop
                $taskState = [string]$task.State
                $taskResult = [uint32]$taskInfo.LastTaskResult
                $taskLastRun = $taskInfo.LastRunTime.ToUniversalTime().ToString('o')
                $taskCompletedSuccessfully = ($taskState -eq 'Ready' -and $taskResult -eq 0)
            } catch {
                $taskState = 'QueryFailed:' + $_.Exception.GetType().Name
                $taskResult = [uint32]::MaxValue
                $taskCompletedSuccessfully = $false
            }
        } while ((-not $networkReady -or
            $null -eq $firewallRule -or
            -not $bundleReady -or
            -not $taskCompletedSuccessfully) -and
            [DateTime]::UtcNow -lt $activationDeadline)

        if (-not $networkReady -or
            $null -eq $firewallRule -or
            -not $bundleReady -or
            -not $taskCompletedSuccessfully) {
            $taskDiagnostic = 'State=' + $taskState +
                '; LastTaskResult=0x' + $taskResult.ToString('X8') +
                '; LastRunTime=' + $taskLastRun
            $networkDiagnostic = if ($null -eq $networkState) {
                'NetworkState=Unavailable'
            } else {
                'RemoteAccessEnabled=' + [string][bool]$networkState.RemoteAccessEnabled +
                    '; BindAddress=' + [string]$networkState.BindAddress
            }
            $networkLog = Join-Path $env:ProgramData 'MD-Gsm\Network\network-setup.log'
            $networkLogTail = if (Test-Path -LiteralPath $networkLog -PathType Leaf) {
                (Get-Content -LiteralPath $networkLog -Tail 16 -ErrorAction SilentlyContinue) -join ' | '
            } else {
                '<missing>'
            }
            throw ('The fixed LocalSystem task did not complete the LAN activation contract for the disposable matching receipts fixture. ' +
                $taskDiagnostic +
                '; FirewallPresent=' + [string]($null -ne $firewallRule) +
                '; BundlePresent=' + [string]$bundleReady +
                '; ' + $networkDiagnostic +
                '; NetworkLogTail=' + $networkLogTail)
        }
        Assert-ServiceReady 'synthetic-setup-completion-network-activation'
        Write-Host 'PASS: a changed Central Setup lifecycle file triggered the fixed LocalSystem task; the genuine OwnerBound receipt was preserved and only disposable Organization/FiscalPeriod receipts completed the three-receipt network fixture. No business records or production SQL were created.'
    } catch {
        try { Restore-TestSetupLifecycleState } catch { }
        throw
    }
}

function Invoke-PublicNetworkFallbackTest {
    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $before = Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15
    $interfaceAlias = [string]$before.Network.InterfaceAlias
    if ([string]::IsNullOrWhiteSpace($interfaceAlias) -or -not [bool]$before.Network.RemoteAccessEnabled) {
        throw 'Cannot run Public-profile fallback proof because the initial setup did not select a private interface.'
    }
    $selectedAddress = Get-NetIPAddress -IPAddress ([string]$before.Network.BindAddress) -AddressFamily IPv4 -ErrorAction Stop |
        Where-Object { $_.InterfaceAlias -eq $interfaceAlias } | Select-Object -First 1
    if ($null -eq $selectedAddress) { throw 'The selected network interface no longer owns the API bind address.' }
    $interfaceIndex = [int]$selectedAddress.InterfaceIndex
    $profile = Get-NetConnectionProfile -InterfaceIndex $interfaceIndex -ErrorAction Stop | Select-Object -First 1
    if ($null -eq $profile -or $profile.NetworkCategory -ne 'Private') {
        throw 'CI fallback test expected the selected runner interface to be Private.'
    }

    try {
        Set-NetConnectionProfile -InterfaceIndex $interfaceIndex -NetworkCategory Public -ErrorAction Stop
        Invoke-NetworkProvisioner 'Public-profile fallback'

        $fallback = (Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15).Network
        if ([bool]$fallback.RemoteAccessEnabled -or $fallback.BindAddress -ne '127.0.0.1' -or
            $fallback.ServerName -ne '127.0.0.1' -or
            -not [string]::IsNullOrWhiteSpace([string]$fallback.NetworkCidr)) {
            throw 'The installer did not fail closed to HTTPS loopback on a Public network profile.'
        }
        if (Get-NetFirewallRule -Name 'MDGsmApiHttps5081' -ErrorAction SilentlyContinue) {
            throw 'The installer retained an inbound HTTPS firewall rule on a Public network.'
        }
        if (Test-Path -LiteralPath (Join-Path $env:PUBLIC 'Documents\MD-Gsm-Client-Connection.mdgsm.json')) {
            throw 'The installer exported a client connection bundle while the selected network was Public.'
        }

        $listener = @(Get-NetTCPConnection -LocalPort 5081 -State Listen -ErrorAction Stop)
        if ($listener.Count -ne 1 -or $listener[0].LocalAddress -ne '127.0.0.1') {
            throw 'The Public-profile fallback left a non-loopback HTTPS listener active.'
        }
        $fallbackUri = [Uri]$fallback.ApiBaseUrl
        $live = Invoke-WebRequest -UseBasicParsing -Uri ([Uri]::new($fallbackUri, 'health/live').AbsoluteUri) -TimeoutSec 8
        if ($live.StatusCode -ne 200) { throw 'The loopback-only HTTPS service did not remain healthy after Public-profile fallback.' }
        Write-Host 'PASS: Public Windows network profile automatically removed remote firewall/bundle exposure and retained loopback-only HTTPS.'
    } finally {
        Set-NetConnectionProfile -InterfaceIndex $interfaceIndex -NetworkCategory Private -ErrorAction Stop
        Invoke-NetworkProvisioner 'Private-profile recovery'
    }

    $restored = (Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15).Network
    if (-not [bool]$restored.RemoteAccessEnabled -or
        $restored.BindAddress -ne [string]$before.Network.BindAddress -or
        $restored.NetworkCidr -ne [string]$before.Network.NetworkCidr -or
        -not (Test-Path -LiteralPath (Join-Path $env:PUBLIC 'Documents\MD-Gsm-Client-Connection.mdgsm.json'))) {
        throw 'The installer did not restore the original scoped HTTPS configuration after returning to a Private network.'
    }
    Assert-ServiceReady 'private-profile-recovery'
    $ruleBeforeRepeat = @(Get-NetFirewallRule -PolicyStore ActiveStore -Name 'MDGsmApiHttps5081' -ErrorAction Stop)
    if ($ruleBeforeRepeat.Count -ne 1 -or
        [string]::IsNullOrWhiteSpace([string]$ruleBeforeRepeat[0].InstanceID)) {
        throw 'Private-profile recovery did not leave exactly one identifiable ActiveStore HTTPS rule.'
    }
    $ruleInstanceBeforeRepeat = [string]$ruleBeforeRepeat[0].InstanceID

    # A Completed Setup service restart can queue another fixed SYSTEM
    # reconciliation. A repeat with identical receipts/profile/scope must be
    # idempotent and preserve the same Windows Firewall rule instance.
    Invoke-NetworkProvisioner 'Idempotent private-profile revalidation'
    $ruleAfterRepeat = @(Get-NetFirewallRule -PolicyStore ActiveStore -Name 'MDGsmApiHttps5081' -ErrorAction Stop)
    if ($ruleAfterRepeat.Count -ne 1 -or
        [string]$ruleAfterRepeat[0].InstanceID -cne $ruleInstanceBeforeRepeat) {
        throw 'An idempotent private-network reconciliation recreated or replaced the already-exact HTTPS firewall rule.'
    }
    Assert-ServiceReady 'idempotent-private-profile-revalidation'
    Write-Host 'PASS: repeated exact network reconciliation preserved the same ActiveStore firewall rule instance.'
}
function Invoke-ClientOnlyInstallerTest {
    $apiServiceBefore = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
    $postgresServiceBefore = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
    if ($null -eq $apiServiceBefore -or $apiServiceBefore.State -ne 'Running' -or
        $null -eq $postgresServiceBefore -or $postgresServiceBefore.Status -ne 'Running') {
        throw 'The central API and PostgreSQL must be running before the client-only installation test.'
    }

    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $network = (Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15).Network
    if (-not [bool]$network.RemoteAccessEnabled) {
        throw 'CI did not provide one unambiguous Private/Domain network; remote HTTPS client acceptance cannot be proven.'
    }

    $bundlePath = Join-Path $env:PUBLIC 'Documents\MD-Gsm-Client-Connection.mdgsm.json'
    if (-not (Test-Path -LiteralPath $bundlePath -PathType Leaf)) {
        throw 'The central server did not export its public client connection bundle.'
    }
    $bundle = Get-Content -LiteralPath $bundlePath -Raw | ConvertFrom-Json
    if ($bundle.apiBaseUrl -ne $network.ApiBaseUrl -or
        [string]::IsNullOrWhiteSpace([string]$bundle.rootCaCertificateBase64)) {
        throw 'The client bundle does not match the detected central HTTPS endpoint or its public root CA.'
    }

    # Exercise first-time client trust establishment: remove only the public CA
    # trust entry (the non-exportable signing private key remains in LocalMachine\\My).
    $rootBytes = [Convert]::FromBase64String([string]$bundle.rootCaCertificateBase64)
    $rootCertificate = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new([byte[]]$rootBytes)
    $rootStore = [System.Security.Cryptography.X509Certificates.X509Store]::new(
        [System.Security.Cryptography.X509Certificates.StoreName]::Root,
        [System.Security.Cryptography.X509Certificates.StoreLocation]::LocalMachine)
    try {
        $rootStore.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadWrite)
        $trusted = $rootStore.Certificates.Find(
            [System.Security.Cryptography.X509Certificates.X509FindType]::FindByThumbprint,
            [string]$bundle.rootCaThumbprint, $false)
        if ($trusted.Count -ne 1) { throw 'The central server root CA was not installed exactly once before client bootstrap testing.' }
        $rootStore.Remove($trusted[0])
    } finally {
        $rootStore.Close()
        $rootCertificate.Dispose()
        [Array]::Clear($rootBytes, 0, $rootBytes.Length)
    }

    $clientDirectory = Join-Path $env:ProgramFiles 'MD-Gsm-ClientTest'
    $clientUninstaller = Join-Path $clientDirectory 'unins000.exe'
    $resolvedClientInstaller = (Resolve-Path -LiteralPath $ClientInstallerPath).Path
    $log = Join-Path $env:TEMP 'MD-Gsm-Client-Install.log'
    $oldConnectionFile = $env:MDGSM_CLIENT_CONNECTION_FILE
    $oldApiServicePid = [uint32]$apiServiceBefore.ProcessId
    $oldDatabaseConnectionHash = (Get-FileHash -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi') -Algorithm SHA256).Hash
    try {
        $env:MDGSM_CLIENT_CONNECTION_FILE = $bundlePath
        $arguments = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /DIR="' +
            $clientDirectory + '" /LOG="' + $log + '"'
        $process = Start-Process -FilePath $resolvedClientInstaller -ArgumentList $arguments -Wait -PassThru
        if ($null -eq $process -or $process.ExitCode -ne 0) {
            $tail = if (Test-Path -LiteralPath $log) { (Get-Content -LiteralPath $log -Tail 80) -join [Environment]::NewLine } else { 'No Inno Setup log was created.' }
            throw ("The client-only installer failed in unattended CI mode." + [Environment]::NewLine + $tail)
        }
        if (-not (Test-Path -LiteralPath (Join-Path $clientDirectory 'MDGsm.Desktop.exe') -PathType Leaf)) {
            throw 'Client-only setup did not install the Desktop executable.'
        }
        if (Test-Path -LiteralPath (Join-Path $clientDirectory 'Api')) {
            throw 'Client-only setup incorrectly installed central API files.'
        }

        $clientConfig = Get-Content -LiteralPath (Join-Path $clientDirectory 'appsettings.json') -Raw | ConvertFrom-Json
        if ($clientConfig.Api.BaseUrl -ne [string]$network.ApiBaseUrl) {
            throw 'Client-only setup did not persist the verified central HTTPS API endpoint.'
        }
        $rootStore.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadOnly)
        $trustedAfterImport = $rootStore.Certificates.Find(
            [System.Security.Cryptography.X509Certificates.X509FindType]::FindByThumbprint,
            [string]$bundle.rootCaThumbprint, $false)
        if ($trustedAfterImport.Count -ne 1) {
            throw 'Client setup did not install the exact public root CA into LocalMachine Root.'
        }
        $rootStore.Close()

        $apiServiceAfter = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
        $postgresServiceAfter = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
        if ($null -eq $apiServiceAfter -or $apiServiceAfter.State -ne 'Running' -or
            [uint32]$apiServiceAfter.ProcessId -ne $oldApiServicePid -or
            $null -eq $postgresServiceAfter -or $postgresServiceAfter.Status -ne 'Running') {
            throw 'Client-only installation changed or stopped the central API or PostgreSQL service.'
        }
        if ((Get-FileHash -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi') -Algorithm SHA256).Hash -ne $oldDatabaseConnectionHash) {
            throw 'Client-only installation changed the central database credential.'
        }

        # HTTP downgrade must be rejected before trust/configuration changes.
        $downgradeBundle = [ordered]@{
            schemaVersion = $bundle.schemaVersion
            apiBaseUrl = ([string]$bundle.apiBaseUrl -replace '^https:', 'http:')
            rootCaThumbprint = $bundle.rootCaThumbprint
            rootCaSubject = $bundle.rootCaSubject
            rootCaNotAfterUtc = $bundle.rootCaNotAfterUtc
            rootCaCertificateBase64 = $bundle.rootCaCertificateBase64
        }
        $downgradePath = Join-Path $env:TEMP 'MD-Gsm-Client-Downgrade-Test.json'
        [System.IO.File]::WriteAllText($downgradePath, ($downgradeBundle | ConvertTo-Json -Depth 4), [System.Text.UTF8Encoding]::new($false))
        $importer = Join-Path $clientDirectory 'Import-MDGsmClientConnection.ps1'
        $negativeOutput = & $powerShell51 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $importer -ConnectionFile $downgradePath -InstallDirectory $clientDirectory 2>&1
        $negativeExitCode = $LASTEXITCODE
        Remove-Item -LiteralPath $downgradePath -Force -ErrorAction SilentlyContinue
        if ($negativeExitCode -eq 0) {
            throw 'The client trust importer accepted an HTTP downgrade endpoint.'
        }
        Write-Host 'PASS: client trust importer rejected an HTTP downgrade endpoint.'

        # The importer must also reject malformed and expired trust anchors before
        # changing the client endpoint or machine certificate store.
        $importer = Join-Path $clientDirectory 'Import-MDGsmClientConnection.ps1'
        $invalidBundle = [ordered]@{
            schemaVersion = $bundle.schemaVersion
            apiBaseUrl = $bundle.apiBaseUrl
            rootCaThumbprint = $bundle.rootCaThumbprint
            rootCaSubject = $bundle.rootCaSubject
            rootCaCertificateBase64 = [Convert]::ToBase64String([byte[]]@(1, 2, 3, 4))
        }
        $invalidBundlePath = Join-Path $env:TEMP 'MD-Gsm-Invalid-Certificate-Test.json'
        [System.IO.File]::WriteAllText($invalidBundlePath, ($invalidBundle | ConvertTo-Json -Depth 4), [System.Text.UTF8Encoding]::new($false))
        Invoke-ExpectedImporterFailure $importer $invalidBundlePath $clientDirectory 'a malformed X.509 root certificate'
        Remove-Item -LiteralPath $invalidBundlePath -Force -ErrorAction SilentlyContinue

        $expiredRoot = New-SelfSignedCertificate -Type Custom -Subject 'CN=MD-Gsm Internal API Root CA' -CertStoreLocation Cert:\CurrentUser\My -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 -KeyUsage CertSign, CRLSign -KeyExportPolicy Exportable -NotBefore (Get-Date).AddDays(-30) -NotAfter (Get-Date).AddDays(-1) -TextExtension @('2.5.29.19={critical}{text}ca=1&pathlength=0')
        $expiredBundle = [ordered]@{
            schemaVersion = $bundle.schemaVersion
            apiBaseUrl = $bundle.apiBaseUrl
            rootCaThumbprint = $expiredRoot.Thumbprint
            rootCaSubject = $expiredRoot.Subject
            rootCaNotAfterUtc = $expiredRoot.NotAfter.ToUniversalTime().ToString('o')
            rootCaCertificateBase64 = [Convert]::ToBase64String($expiredRoot.RawData)
        }
        $expiredBundlePath = Join-Path $env:TEMP 'MD-Gsm-Expired-Certificate-Test.json'
        [System.IO.File]::WriteAllText($expiredBundlePath, ($expiredBundle | ConvertTo-Json -Depth 4), [System.Text.UTF8Encoding]::new($false))
        Invoke-ExpectedImporterFailure $importer $expiredBundlePath $clientDirectory 'an expired root certificate'
        Remove-Item -LiteralPath $expiredBundlePath -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath ("Cert:\CurrentUser\My\" + $expiredRoot.Thumbprint) -Force -ErrorAction SilentlyContinue

        $sha1Root = New-SelfSignedCertificate -Type Custom -Subject 'CN=MD-Gsm Internal API Root CA' -CertStoreLocation Cert:\CurrentUser\My -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA1 -KeyUsage CertSign, CRLSign -KeyExportPolicy Exportable -NotAfter (Get-Date).AddYears(5) -TextExtension @('2.5.29.19={critical}{text}ca=1&pathlength=0')
        $sha1RootBundle = [ordered]@{
            schemaVersion = $bundle.schemaVersion
            apiBaseUrl = $bundle.apiBaseUrl
            rootCaThumbprint = $sha1Root.Thumbprint
            rootCaSubject = $sha1Root.Subject
            rootCaNotAfterUtc = $sha1Root.NotAfter.ToUniversalTime().ToString('o')
            rootCaCertificateBase64 = [Convert]::ToBase64String($sha1Root.RawData)
        }
        $sha1RootBundlePath = Join-Path $env:TEMP 'MD-Gsm-SHA1-Root-Test.json'
        [System.IO.File]::WriteAllText($sha1RootBundlePath, ($sha1RootBundle | ConvertTo-Json -Depth 4), [System.Text.UTF8Encoding]::new($false))
        Invoke-ExpectedImporterFailure $importer $sha1RootBundlePath $clientDirectory 'a SHA-1-signed Root CA'
        Remove-Item -LiteralPath $sha1RootBundlePath -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath ("Cert:\CurrentUser\My\" + $sha1Root.Thumbprint) -Force -ErrorAction SilentlyContinue

        # The default platform TLS stack must reject all certificate and network failures.
        Invoke-TlsNegativeProbes ([string]$bundle.rootCaThumbprint)

        if (-not (Test-Path -LiteralPath $clientUninstaller -PathType Leaf)) {
            throw 'Client-only setup did not create its uninstaller.'
        }
        $uninstall = Start-Process -FilePath $clientUninstaller -ArgumentList '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' -Wait -PassThru
        if ($null -eq $uninstall -or $uninstall.ExitCode -ne 0 -or (Test-Path -LiteralPath $clientDirectory)) {
            throw 'Client-only uninstall did not remove its Program Files client directory.'
        }
        Write-Host 'PASS: client-only install imported public CA trust, verified HTTPS hostname and API identity, rejected HTTP downgrade, and left central services/database untouched.'
    }
    finally {
        if ($null -eq $oldConnectionFile) { Remove-Item Env:MDGSM_CLIENT_CONNECTION_FILE -ErrorAction SilentlyContinue }
        else { $env:MDGSM_CLIENT_CONNECTION_FILE = $oldConnectionFile }
        if (Test-Path -LiteralPath $clientUninstaller) {
            Start-Process -FilePath $clientUninstaller -ArgumentList '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' -Wait -PassThru | Out-Null
        }
        try { $rootStore.Close() } catch { }
        $rootStore.Dispose()
    }
}


function Get-TestPostgreSqlSystemIdentifier([string] $DataDirectory) {
    $controlDataPath = Join-Path (Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18') 'bin\pg_controldata.exe'
    if (-not (Test-Path -LiteralPath $controlDataPath -PathType Leaf)) {
        throw 'pg_controldata is missing while verifying the interrupted PostgreSQL cluster.'
    }
    $controlData = & $controlDataPath $DataDirectory 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw ('pg_controldata could not read the interrupted PostgreSQL cluster: ' + ($controlData -join ' '))
    }
    $match = [regex]::Match(
        ($controlData -join [Environment]::NewLine),
        '(?m)^\s*Database system identifier:\s*(\d{10,20})\s*$')
    if (-not $match.Success) {
        throw 'The interrupted PostgreSQL cluster has no valid on-disk system identifier.'
    }
    return $match.Groups[1].Value
}

function Invoke-TestO46SystemCli {
    param(
        [Parameter(Mandatory = $true)][string] $ApiPath,
        [Parameter(Mandatory = $true)][string] $Command,
        [Parameter(Mandatory = $true)][string[]] $Arguments
    )

    $root = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\O46\SystemTasks'
    New-Item -ItemType Directory -Path $root -Force | Out-Null
    $icacls = Join-Path $env:windir 'System32\icacls.exe'
    & $icacls $root '/inheritance:r' '/grant:r' '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw 'The test could not restrict the O-46 SYSTEM task directory.'
    }

    $id = [Guid]::NewGuid().ToString('N')
    $taskName = 'MDGsmO46-CI-' + $id
    $payloadPath = Join-Path $root ($id + '.payload.json')
    $resultPath = Join-Path $root ($id + '.result.json')
    $runnerPath = Join-Path $root ($id + '.runner.ps1')
    $powershell = Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $payload = [ordered]@{
        Api = [System.IO.Path]::GetFullPath($ApiPath)
        Command = $Command
        Arguments = @($Arguments)
        Result = $resultPath
    }
    [System.IO.File]::WriteAllText(
        $payloadPath,
        ($payload | ConvertTo-Json -Depth 4 -Compress),
        [System.Text.UTF8Encoding]::new($false))

    $runner = @'
param([string]$PayloadPath)
$ErrorActionPreference = 'Stop'
$p = Get-Content -LiteralPath $PayloadPath -Raw | ConvertFrom-Json
$argsList = @([string]$p.Command) + @($p.Arguments | ForEach-Object { [string]$_ })
try {
    $out = & ([string]$p.Api) @argsList 2>&1
    $result = [ordered]@{
        ExitCode = [int]$LASTEXITCODE
        Output = @($out | ForEach-Object { [string]$_ })
        ErrorType = $null
    }
} catch {
    $result = [ordered]@{
        ExitCode = 9009
        Output = @()
        ErrorType = $_.Exception.GetType().Name
    }
}
$tmp = [string]$p.Result + '.tmp'
[System.IO.File]::WriteAllText(
    $tmp,
    ($result | ConvertTo-Json -Depth 4 -Compress),
    [System.Text.UTF8Encoding]::new($false))
Move-Item -LiteralPath $tmp -Destination ([string]$p.Result) -Force
exit [int]$result.ExitCode
'@
    [System.IO.File]::WriteAllText($runnerPath, $runner, [System.Text.UTF8Encoding]::new($false))

    $action = New-ScheduledTaskAction -Execute $powershell -Argument (
        '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $runnerPath +
        '" -PayloadPath "' + $payloadPath + '"')
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 5)
    $registered = $false
    try {
        Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal -Settings $settings -Description 'One-time MD-Gsm O-46 Windows integration-test operation.' -Force | Out-Null
        $registered = $true
        Start-ScheduledTask -TaskName $taskName -ErrorAction Stop
        $deadline = [DateTime]::UtcNow.AddMinutes(2)
        while (-not (Test-Path -LiteralPath $resultPath -PathType Leaf) -and [DateTime]::UtcNow -lt $deadline) {
            Start-Sleep -Milliseconds 500
        }
        if (-not (Test-Path -LiteralPath $resultPath -PathType Leaf)) {
            $info = Get-ScheduledTaskInfo -TaskName $taskName -ErrorAction SilentlyContinue
            $code = if ($null -eq $info) { 'unknown' } else { ('0x{0:X8}' -f [uint32]$info.LastTaskResult) }
            throw ('The O-46 SYSTEM test task timed out; Scheduler result=' + $code + '.')
        }

        $result = Get-Content -LiteralPath $resultPath -Raw | ConvertFrom-Json
        if ([int]$result.ExitCode -ne 0) {
            $kind = [string]$result.ErrorType
            if ([string]::IsNullOrWhiteSpace($kind)) { $kind = 'NativeProcessFailure' }
            throw ('The O-46 SYSTEM test command failed (' + $kind + ', exit ' + [int]$result.ExitCode + ').')
        }
        return [string[]]@($result.Output | ForEach-Object { [string]$_ })
    }
    finally {
        if ($registered) {
            $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
            if ($null -ne $task -and $task.State -eq 'Running') {
                Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
            }
            Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
        }
        foreach ($file in @($payloadPath, $resultPath, $runnerPath)) {
            if (Test-Path -LiteralPath $file -PathType Leaf) {
                Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

function Invoke-LegacyStateResumeRegression {
    Write-Host '== Regression: fresh PostgreSQL provisioning rolls back on SQL failure; legacy ready State resumes without cluster reinitialization =='
    $provisioningRoot = Join-Path $env:ProgramData 'MD-Gsm\Provisioning'
    $postgresDataRoot = Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18'
    $dataDirectory = Join-Path $postgresDataRoot 'data'
    $pgInstallRoot = Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18'
    $statePath = Join-Path (Join-Path $provisioningRoot 'PostgreSQL') 'cluster-state.json'
    $connectionFile = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
    $postgresServiceName = 'MDGsmPostgreSQL18'
    $apiServiceName = 'MDGsmApi'
    $archivePath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\artifacts\dependencies\postgresql-18.7-2-windows-x64-binaries.zip'))
    $provisionerPath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\installer\Provision-MDGsmCentralDatabase.ps1'))
    $sourceProvisioningDirectory = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\database\provisioning'))
    $sourceOperationsDirectory = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\database\operations'))
    $testRoot = Join-Path $env:TEMP ('MDGsm-FreshProvisioning-Rollback-' + [Guid]::NewGuid().ToString('N'))
    $sourceSqlDirectory = Join-Path $testRoot 'complete-sql-bundle'
    $migratorPath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\artifacts\windows-publish\migrator\MDGsm.DbMigrator.exe'))
    $migrationSetupScript = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\installer\Apply-MDGsmApplicationMigrations.ps1'))
    $migrationCredentialFile = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Migration\migration-login.dpapi'
    $missingSqlDirectory = Join-Path $testRoot 'missing-sql'
    $invalidSqlDirectory = Join-Path $testRoot 'invalid-sql'
    $forbiddenPaths = @($provisioningRoot, $postgresDataRoot, $pgInstallRoot, $connectionFile)
    $legacyFixtureServiceCreated = $false
    $legacyFixtureStateCreated = $false

    foreach ($path in @($provisioningRoot, $postgresDataRoot, $pgInstallRoot, $connectionFile, $migrationCredentialFile)) {
        if (Test-Path -LiteralPath $path) {
            throw ('Fresh-provisioning rollback regression requires an untouched runner; refusing to alter pre-existing path: ' + $path)
        }
    }
    foreach ($serviceName in @($postgresServiceName, $apiServiceName)) {
        if ($null -ne (Get-Service -Name $serviceName -ErrorAction SilentlyContinue)) {
            throw ('Fresh-provisioning rollback regression requires no pre-existing product service: ' + $serviceName)
        }
    }
    foreach ($requiredPath in @($archivePath, $provisionerPath, $migratorPath, $migrationSetupScript,
            (Join-Path $sourceProvisioningDirectory '0000-create-database.sql'),
            (Join-Path $sourceProvisioningDirectory '0001-create-runtime-group.sql'),
            (Join-Path $sourceProvisioningDirectory '0002-create-api-login.sql'),
            (Join-Path $sourceProvisioningDirectory '0003-grant-connect.sql'),
            (Join-Path $sourceOperationsDirectory 'identityaccess-runtime-role-grants.sql'),
            (Join-Path $sourceOperationsDirectory 'organization-first-run-runtime-role-grants.sql'),
            (Join-Path $sourceOperationsDirectory 'accounting-first-run-runtime-role-grants.sql'),
            (Join-Path $sourceOperationsDirectory 'auditsecurity-runtime-role-grants.sql'))) {
        if (-not (Test-Path -LiteralPath $requiredPath -PathType Leaf)) {
            throw ('A required regression input is missing: ' + $requiredPath)
        }
    }

    New-Item -ItemType Directory -Path $sourceSqlDirectory -Force | Out-Null
    Copy-Item -Path (Join-Path $sourceProvisioningDirectory '*') -Destination $sourceSqlDirectory -Force
    New-Item -ItemType Directory -Path $missingSqlDirectory -Force | Out-Null
    New-Item -ItemType Directory -Path $invalidSqlDirectory -Force | Out-Null
    Copy-Item -Path (Join-Path $sourceSqlDirectory '*') -Destination $missingSqlDirectory -Force
    Copy-Item -Path (Join-Path $sourceSqlDirectory '*') -Destination $invalidSqlDirectory -Force

    try {
        # Missing SQL must fail before PostgreSQL binaries, service, state or
        # credentials are created.
        Remove-Item -LiteralPath (Join-Path $missingSqlDirectory '0003-grant-connect.sql') -Force
        $missingArguments = @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$provisionerPath,
            '-InstallDirectory',$installDirectory,'-PostgreSqlArchivePath',$archivePath,'-ProvisioningSqlDirectory',$missingSqlDirectory,
            '-OperationsSqlDirectory',$sourceOperationsDirectory,'-DatabaseMigratorPath',$migratorPath,
            '-ApplicationMigrationScriptPath',$migrationSetupScript)
        $missingOutput = & $powerShell51 @missingArguments 2>&1
        $missingExitCode = $LASTEXITCODE
        $missingDiagnostic = @($missingOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
        if ($missingExitCode -eq 0 -or $missingDiagnostic -notmatch '(?i)0003-grant-connect\.sql') {
            throw ('Missing SQL was not rejected by the provisioning preflight: ' + $missingDiagnostic)
        }
        foreach ($path in $forbiddenPaths) {
            if (Test-Path -LiteralPath $path) {
                throw ('Missing-SQL preflight created an artifact that should not exist: ' + $path)
            }
        }
        if ($null -ne (Get-Service -Name $postgresServiceName -ErrorAction SilentlyContinue)) {
            throw 'Missing-SQL preflight registered a PostgreSQL service before validating the SQL bundle.'
        }
        Write-Host 'PASS: missing SQL is rejected before creating PostgreSQL, state, credentials or application services.'

        # A non-empty but invalid final SQL file passes static bundle checks,
        # exercises the real DB/LOGIN provisioning path, then must roll back
        # every product-owned artifact created during this first attempt.
        [System.IO.File]::WriteAllText(
            (Join-Path $invalidSqlDirectory '0003-grant-connect.sql'),
            'THIS IS NOT VALID SQL;\n',
            [System.Text.UTF8Encoding]::new($false))
        $invalidArguments = @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$provisionerPath,
            '-InstallDirectory',$installDirectory,'-PostgreSqlArchivePath',$archivePath,'-ProvisioningSqlDirectory',$invalidSqlDirectory,
            '-OperationsSqlDirectory',$sourceOperationsDirectory,'-DatabaseMigratorPath',$migratorPath,
            '-ApplicationMigrationScriptPath',$migrationSetupScript)
        $invalidOutput = & $powerShell51 @invalidArguments 2>&1
        $invalidExitCode = $LASTEXITCODE
        $invalidDiagnostic = @($invalidOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
        if ($invalidExitCode -eq 0 -or $invalidDiagnostic -notmatch '(?i)PROVISIONING FAILURE') {
            throw ('Invalid SQL unexpectedly completed or failed outside the provisioner failure path: ' + $invalidDiagnostic)
        }
        foreach ($path in $forbiddenPaths) {
            if (Test-Path -LiteralPath $path) {
                throw ('Failed first provisioning left an owned artifact that should have been rolled back: ' + $path)
            }
        }
        foreach ($serviceName in @($postgresServiceName, $apiServiceName)) {
            if ($null -ne (Get-Service -Name $serviceName -ErrorAction SilentlyContinue)) {
                throw ('Failed first provisioning left a service registered: ' + $serviceName)
            }
        }
        Write-Host 'PASS: late SQL execution failure removed the first-install PostgreSQL service, binaries, data, State, maintenance secret and API credential.'

        # A clean retry with the approved SQL bundle must now succeed. Then
        # remove fields absent in historical State and prove Repair/resume keeps
        # the same initialized cluster and creates missing compatibility fields.
        $provisionArguments = @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$provisionerPath,
            '-InstallDirectory',$installDirectory,'-PostgreSqlArchivePath',$archivePath,'-ProvisioningSqlDirectory',$sourceSqlDirectory,
            '-OperationsSqlDirectory',$sourceOperationsDirectory,'-DatabaseMigratorPath',$migratorPath,
            '-ApplicationMigrationScriptPath',$migrationSetupScript)
        $provisionOutput = & $powerShell51 @provisionArguments 2>&1
        $provisionExitCode = $LASTEXITCODE
        if ($provisionExitCode -ne 0) {
            throw ('Clean retry could not provision PostgreSQL after the rollback: ' +
                (@($provisionOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine))
        }
        if (-not (Test-Path -LiteralPath $statePath -PathType Leaf) -or
            -not (Test-Path -LiteralPath (Join-Path $dataDirectory 'PG_VERSION') -PathType Leaf)) {
            throw 'The clean retry did not produce the expected ready State and PostgreSQL data directory.'
        }

        $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        if ($state.Status -ne 'ready' -or [string]::IsNullOrWhiteSpace([string]$state.PostgreSqlSystemIdentifier)) {
            throw 'The successful retry did not leave a ready State with a verified PostgreSQL system identifier.'
        }
        $systemIdentifierBefore = Get-TestPostgreSqlSystemIdentifier $dataDirectory
        $installationIdBefore = [string]$state.InstallationId
        $setupStateDirectory = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup'
        $setupStatePath = Join-Path $setupStateDirectory 'setup-state.json'
        $publishedApiExe = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\artifacts\windows-publish\api\MDGsm.Api.exe'))
        $setupSid = [string]$state.ProvisioningAdminSid
        $scExe = Join-Path $env:windir 'System32\sc.exe'
        if (-not (Test-Path -LiteralPath $publishedApiExe -PathType Leaf)) {
            throw 'The published API CLI is missing; the legacy lifecycle fixture cannot use the product O-46 initializer.'
        }
        if ([string]::IsNullOrWhiteSpace($setupSid)) {
            throw 'The fresh PostgreSQL State has no original elevated Setup SID for the lifecycle fixture.'
        }
        $null = [System.Security.Principal.SecurityIdentifier]::new($setupSid)
        if ($null -ne (Get-CimInstance Win32_Service -Filter "Name='MDGsmApi'" -ErrorAction SilentlyContinue)) {
            throw 'The legacy-state recovery fixture requires the MDGsmApi service name to be unused.'
        }

        # This regression models a previously completed O-46 setup whose
        # PostgreSQL State later lost its legacy InstallationId field. The
        # PostgreSQL provisioner no longer manufactures the Owner lifecycle
        # receipt; create that prerequisite through the real API CLI, with a
        # temporary stopped service registration so the exact Service SID is
        # resolvable. The temporary service and lifecycle directory are removed
        # after this isolated recovery fixture finishes.
        $createFixtureService = & $scExe create 'MDGsmApi' 'binPath=' ('"' + $publishedApiExe + '"') 'start=' 'demand' 'obj=' 'NT AUTHORITY\LocalService' 2>&1
        $createFixtureExit = $LASTEXITCODE
        if ($createFixtureExit -ne 0) {
            throw ('Could not create the temporary stopped MDGsmApi lifecycle fixture service: ' + (@($createFixtureService) -join ' '))
        }
        $legacyFixtureServiceCreated = $true
        $sidTypeOutput = & $scExe sidtype 'MDGsmApi' unrestricted 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw ('Could not configure the temporary API Service SID for lifecycle verification: ' + (@($sidTypeOutput) -join ' '))
        }
        $serviceSidOutput = & $scExe showsid 'MDGsmApi' 2>&1
        if ($LASTEXITCODE -ne 0 -or
            -not (($serviceSidOutput -join [Environment]::NewLine) -match 'S-1-5-80-(?:[0-9]+-){4}[0-9]+')) {
            throw 'The temporary lifecycle fixture service did not expose a valid service SID.'
        }

        $initializeOutput = @(Invoke-TestO46SystemCli -ApiPath $publishedApiExe -Command '--initialize-central-setup-state' -Arguments @($installationIdBefore, $setupSid))
        $initializeText = $initializeOutput -join [Environment]::NewLine
        if (
            @($initializeOutput | Where-Object { $_ -ceq 'O46_SETUP_STATE=CREATED' -or $_ -ceq 'O46_SETUP_STATE=ALREADY_EXACT' }).Count -ne 1 -or
            @($initializeOutput | Where-Object { $_ -ceq ('O46_INSTALLATION_ID=' + $installationIdBefore) }).Count -ne 1) {
            throw ('The real O-46 API CLI could not initialize the lifecycle fixture for legacy-state recovery: ' + $initializeText)
        }
        $legacyFixtureStateCreated = $true
        $setupStateBefore = Get-Content -LiteralPath $setupStatePath -Raw | ConvertFrom-Json
        if ([string]$setupStateBefore.InstallationId -cne $installationIdBefore -or
            [string]$setupStateBefore.Status -cne 'NotStarted' -or
            [string]$setupStateBefore.SetupOperationId -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$') {
            throw 'The real O-46 API CLI did not create an exact new InstallationId-bound lifecycle document.'
        }
        $setupStateAcl = Get-Acl -LiteralPath $setupStatePath -ErrorAction Stop
        $setupStateOwnerSid = ([System.Security.Principal.NTAccount]::new([string]$setupStateAcl.Owner)).Translate(
            [System.Security.Principal.SecurityIdentifier])
        if (-not $setupStateAcl.AreAccessRulesProtected -or $setupStateOwnerSid.Value -cne 'S-1-5-18' -or @($setupStateAcl.Access).Count -ne 3) {
            throw 'The O-46 lifecycle fixture did not retain the exact protected SYSTEM-owned three-principal ACL.'
        }
        if ([string]$setupStateBefore.InstallationId -cne $installationIdBefore) {
            throw 'The fresh PostgreSQL and Central Setup lifecycle InstallationIds differ before legacy-state recovery.'
        }
        if ([string]$state.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore) {
            throw 'The saved State identifier does not match pg_controldata before legacy-state recovery.'
        }
        $legacyState = [ordered]@{}
        foreach ($property in $state.PSObject.Properties) {
            if ($property.Name -cne 'PostgreSqlSystemIdentifier' -and
                $property.Name -cne 'RuntimeIdentityVerifiedAtUtc' -and
                $property.Name -cne 'InstallationId') {
                $legacyState[$property.Name] = $property.Value
            }
        }
        # The supported recovery case is an interrupted first installation,
        # not a completed Ready installation with its integrity anchor missing.
        # Mark this historical fixture as provisioning so the existing on-disk
        # cluster identifier can be re-attested without running initdb again.
        $legacyState['Status'] = 'provisioning'
        [System.IO.File]::WriteAllText($statePath, ($legacyState | ConvertTo-Json -Depth 6), [System.Text.UTF8Encoding]::new($false))
        $legacyRoundTrip = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        if ($null -ne $legacyRoundTrip.PSObject.Properties['PostgreSqlSystemIdentifier'] -or
            $null -ne $legacyRoundTrip.PSObject.Properties['RuntimeIdentityVerifiedAtUtc'] -or
            $null -ne $legacyRoundTrip.PSObject.Properties['InstallationId']) {
            throw 'The historical State fixture still contains a field that should be absent.'
        }

        $resumeOutput = & $powerShell51 @provisionArguments 2>&1
        $resumeExitCode = $LASTEXITCODE
        if ($resumeExitCode -ne 0) {
            throw ('Provisioner could not resume a valid ready State after the historical-field transformation: ' +
                (@($resumeOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine))
        }
        $resumedState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        $systemIdentifierAfter = Get-TestPostgreSqlSystemIdentifier $dataDirectory
        $resumedInstallationId = [string]$resumedState.InstallationId
        if ($resumedState.Status -ne 'ready' -or
            [string]$resumedState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore -or
            [string]::IsNullOrWhiteSpace([string]$resumedState.RuntimeIdentityVerifiedAtUtc) -or
            $systemIdentifierAfter -cne $systemIdentifierBefore -or
            $resumedInstallationId -cne $installationIdBefore -or
            $resumedInstallationId -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$') {
            throw 'Interrupted provisioning-State recovery did not preserve the existing cluster identity or restore one valid UUIDv7 InstallationId.'
        }
        if (-not (Test-Path -LiteralPath $connectionFile -PathType Leaf)) {
            throw 'The successful first install did not complete the protected API database connection credential.'
        }
        Write-Host ('PASS: after rollback, retry provisioned cleanly; interrupted provisioning-State recovery preserved cluster ID ' + $systemIdentifierBefore + ' and restored UUIDv7 InstallationId.')
    }
    finally {
        if ($legacyFixtureServiceCreated) {
            $fixtureService = Get-Service -Name 'MDGsmApi' -ErrorAction SilentlyContinue
            if ($null -ne $fixtureService -and $fixtureService.Status -ne 'Stopped') {
                & $scExe stop 'MDGsmApi' 2>&1 | Out-Null
            }
            & $scExe delete 'MDGsmApi' 2>&1 | Out-Null
            $deleteDeadline = [DateTime]::UtcNow.AddSeconds(20)
            while ($null -ne (Get-CimInstance Win32_Service -Filter "Name='MDGsmApi'" -ErrorAction SilentlyContinue) -and
                [DateTime]::UtcNow -lt $deleteDeadline) {
                Start-Sleep -Milliseconds 250
            }
            if ($null -ne (Get-CimInstance Win32_Service -Filter "Name='MDGsmApi'" -ErrorAction SilentlyContinue)) {
                throw 'The temporary MDGsmApi lifecycle fixture service could not be removed after legacy-state recovery.'
            }
        }
        if ($legacyFixtureStateCreated) {
            $remainingSetupState = Get-Content -LiteralPath $setupStatePath -Raw | ConvertFrom-Json
            if ([string]$remainingSetupState.InstallationId -cne $installationIdBefore -or
                [string]$remainingSetupState.Status -cne 'NotStarted' -or
                @($remainingSetupState.Receipts.PSObject.Properties).Count -ne 0) {
                throw 'The test lifecycle fixture changed beyond its original empty NotStarted state; refusing to remove it.'
            }
            Remove-Item -LiteralPath $setupStateDirectory -Recurse -Force -ErrorAction Stop
        }
        Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Invoke-DatabasePhaseFailureRegression {
    Write-Host '== Regression: Database phase failure aborts Setup before any application files are installed =='
    $resolvedFailureInstaller = (Resolve-Path -LiteralPath $DatabaseFailureInstallerPath -ErrorAction Stop).Path
    $log = Join-Path $env:TEMP 'MD-Gsm-Database-Phase-Failure.log'
    if (Test-Path -LiteralPath $installDirectory) { throw 'Database-phase failure regression requires the application install directory to be absent.' }
    $statePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
    $connectionFile = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
    $dataDirectory = Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18\data'
    $beforeState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    $systemIdentifierBefore = Get-TestPostgreSqlSystemIdentifier $dataDirectory
    $connectionHashBefore = (Get-FileHash -LiteralPath $connectionFile -Algorithm SHA256).Hash
    $installationIdBefore = [string]$beforeState.InstallationId
    if ($beforeState.Status -ne 'ready' -or [string]$beforeState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore -or
        $installationIdBefore -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$') {
        throw 'Database-phase failure precondition is not a complete PostgreSQL cluster with a persistent UUIDv7 InstallationId.'
    }
    $arguments = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /DIR="' + $installDirectory + '" /LOG="' + $log + '"'
    $process = Start-Process -FilePath $resolvedFailureInstaller -ArgumentList $arguments -Wait -PassThru
    if ($null -eq $process -or $process.ExitCode -eq 0) {
        $tail = if (Test-Path -LiteralPath $log) { (Get-Content -LiteralPath $log -Tail 100) -join [Environment]::NewLine } else { 'The failure-test installer did not create an Inno Setup log.' }
        throw ('The deliberately broken Database phase was not rejected by Setup.' + [Environment]::NewLine + $tail)
    }
    if (-not (Test-Path -LiteralPath $log -PathType Leaf)) { throw 'The failed Setup did not produce its diagnostic log.' }
    $setupLog = Get-Content -LiteralPath $log -Raw
    if ($setupLog -notmatch '(?i)Database' -or $setupLog -notmatch '(?i)0003-grant-connect\.sql|bundled SQL provisioning file is missing') {
        throw ('Setup did not fail specifically in the injected Database phase. Log tail:' +
            [Environment]::NewLine + ((Get-Content -LiteralPath $log -Tail 100) -join [Environment]::NewLine))
    }
    foreach ($forbiddenPath in @((Join-Path $installDirectory 'MDGsm.Desktop.exe'),
        (Join-Path (Join-Path $installDirectory 'Api') 'MDGsm.Api.exe'), (Join-Path $installDirectory 'unins000.exe'))) {
        if (Test-Path -LiteralPath $forbiddenPath -PathType Leaf) {
            throw ('Database phase failed but Setup copied an application file before aborting: ' + $forbiddenPath)
        }
    }
    if ($null -ne (Get-Service -Name $serviceName -ErrorAction SilentlyContinue)) {
        throw 'The failed first Setup left an API Windows service registered.'
    }
    $postgresService = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
    $afterState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    $systemIdentifierAfter = Get-TestPostgreSqlSystemIdentifier $dataDirectory
    $connectionHashAfter = (Get-FileHash -LiteralPath $connectionFile -Algorithm SHA256).Hash
    if ($null -eq $postgresService -or $postgresService.Status -ne 'Running' -or $afterState.Status -ne 'ready' -or
        [string]$afterState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore -or
        [string]$afterState.InstallationId -cne $installationIdBefore -or
        $systemIdentifierAfter -cne $systemIdentifierBefore -or $connectionHashAfter -cne $connectionHashBefore) {
        throw 'Database-phase rollback did not preserve the PostgreSQL service, cluster identity, InstallationId, ready State and protected API credential for retry.'
    }
    Write-Host 'PASS: injected Database phase failure returned nonzero, copied no Desktop/API/uninstaller files, left no API service, and preserved the ready PostgreSQL cluster and secret for retry.'
}


function Invoke-DatabaseRepairFailureRegression {
    Write-Host '== Regression: failed Database phase during Repair restores the existing API service =='
    $resolvedFailureInstaller = (Resolve-Path -LiteralPath $DatabaseFailureInstallerPath -ErrorAction Stop).Path
    $log = Join-Path $env:TEMP 'MD-Gsm-Database-Repair-Failure.log'
    $desktopExe = Join-Path $installDirectory 'MDGsm.Desktop.exe'
    $apiExe = Join-Path (Join-Path $installDirectory 'Api') 'MDGsm.Api.exe'
    $statePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
    $connectionFile = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
    $dataDirectory = Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18\data'

    foreach ($path in @($desktopExe, $apiExe, $statePath, $connectionFile)) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            throw ('Repair-failure regression requires the completed initial installation; missing: ' + $path)
        }
    }

    $beforeService = Get-CimInstance Win32_Service -Filter ("Name='" + $serviceName + "'") -ErrorAction Stop
    if ($beforeService.State -ne 'Running' -or
        -not [string]::Equals(([string]$beforeService.StartName).Trim(), 'NT AUTHORITY\LocalService', [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Repair-failure regression requires the API service to be running as LocalService before Repair.'
    }
    $beforeState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    $systemIdentifierBefore = Get-TestPostgreSqlSystemIdentifier $dataDirectory
    $desktopHashBefore = (Get-FileHash -LiteralPath $desktopExe -Algorithm SHA256).Hash
    $apiHashBefore = (Get-FileHash -LiteralPath $apiExe -Algorithm SHA256).Hash
    $connectionHashBefore = (Get-FileHash -LiteralPath $connectionFile -Algorithm SHA256).Hash
    $installationIdBefore = [string]$beforeState.InstallationId
    if ($beforeState.Status -ne 'ready' -or
        [string]$beforeState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore) {
        throw 'Repair-failure regression did not start from a ready, identity-verified PostgreSQL cluster.'
    }

    $arguments = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /DIR="' + $installDirectory + '" /LOG="' + $log + '"'
    $process = Start-Process -FilePath $resolvedFailureInstaller -ArgumentList $arguments -Wait -PassThru
    if ($null -eq $process -or $process.ExitCode -eq 0) {
        $tail = if (Test-Path -LiteralPath $log) { (Get-Content -LiteralPath $log -Tail 100) -join [Environment]::NewLine } else { 'The failure-test installer did not create an Inno Setup log.' }
        throw ('The deliberately broken Database phase was not rejected during Repair.' + [Environment]::NewLine + $tail)
    }
    if (-not (Test-Path -LiteralPath $log -PathType Leaf)) { throw 'The failed Repair did not produce its diagnostic log.' }
    $setupLog = Get-Content -LiteralPath $log -Raw
    if ($setupLog -notmatch '(?i)Database' -or
        $setupLog -notmatch '(?i)0003-grant-connect\.sql|bundled SQL provisioning file is missing') {
        throw ('Repair did not fail specifically in the injected Database phase. Log tail:' +
            [Environment]::NewLine + ((Get-Content -LiteralPath $log -Tail 100) -join [Environment]::NewLine))
    }

    $afterService = Get-CimInstance Win32_Service -Filter ("Name='" + $serviceName + "'") -ErrorAction SilentlyContinue
    if ($null -eq $afterService -or $afterService.State -ne 'Running' -or
        -not [string]::Equals(([string]$afterService.StartName).Trim(), [string]$beforeService.StartName, [StringComparison]::OrdinalIgnoreCase) -or
        -not [string]::Equals([string]$afterService.PathName, [string]$beforeService.PathName, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'A failed Repair did not restore the pre-existing API service registration and Running state.'
    }

    $afterState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    $systemIdentifierAfter = Get-TestPostgreSqlSystemIdentifier $dataDirectory
    $postgresService = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
    if ($null -eq $postgresService -or $postgresService.Status -ne 'Running' -or
        $afterState.Status -ne 'ready' -or
        [string]$afterState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore -or
        [string]$afterState.InstallationId -cne $installationIdBefore -or
        $systemIdentifierAfter -cne $systemIdentifierBefore -or
        (Get-FileHash -LiteralPath $desktopExe -Algorithm SHA256).Hash -cne $desktopHashBefore -or
        (Get-FileHash -LiteralPath $apiExe -Algorithm SHA256).Hash -cne $apiHashBefore -or
        (Get-FileHash -LiteralPath $connectionFile -Algorithm SHA256).Hash -cne $connectionHashBefore) {
        throw 'Failed Repair changed installed binaries, the ready PostgreSQL cluster, InstallationId or protected API credential.'
    }
    Write-Host 'PASS: failed Repair stopped Setup, restored the pre-existing API service, and preserved application binaries, PostgreSQL cluster, InstallationId and protected API credential.'
}

Invoke-LegacyStateResumeRegression
Invoke-DatabasePhaseFailureRegression
Write-Host '== Initial system-wide installation / retry after controlled Database failure =='
Invoke-SystemInstaller -Phase 'initial-install' -WizardLaunchSmoke

$wizardLaunchProofPath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup\wizard-launch.ready'
if (-not (Test-Path -LiteralPath $wizardLaunchProofPath -PathType Leaf)) {
    throw 'Central Setup launched the Wizard without its post-provisioning readiness receipt.'
}
$wizardLaunchProof = Get-Content -LiteralPath $wizardLaunchProofPath
$wizardLaunchDatabaseStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
$wizardLaunchDatabaseState = Get-Content -LiteralPath $wizardLaunchDatabaseStatePath -Raw | ConvertFrom-Json
$expectedWizardProofLines = @(
    'O46_WIZARD_READY_V1',
    ('InstallationId=' + [string]$wizardLaunchDatabaseState.InstallationId),
    ('AuthorizedOperatorSid=' + [string]$wizardLaunchDatabaseState.ProvisioningAdminSid),
    'SecurityProfile=O46_SECURITY_PROFILE=SOFTWARE_KSP_ROLLBACKABLE',
    'EnablePipe=true',
    'ShowWizard=true',
    'DesktopWizard=true'
)
foreach ($expectedLine in $expectedWizardProofLines) {
    if ($wizardLaunchProof -cnotcontains $expectedLine) {
        throw ('The Wizard launch readiness receipt is missing exact evidence: ' + $expectedLine)
    }
}
$operationLine = @($wizardLaunchProof | Where-Object { $_ -cmatch '^SetupOperationId=' })
if ($operationLine.Count -ne 1 -or
    [string]$operationLine[0].Substring('SetupOperationId='.Length) -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$') {
    throw 'The Wizard launch readiness receipt has no exact UUIDv7 SetupOperationId.'
}
if (-not (Test-Path -LiteralPath (Join-Path $installDirectory 'MDGsm.Desktop.exe') -PathType Leaf)) {
    throw 'Desktop executable is not under Program Files\MD-Gsm.'
}
if (-not (Test-Path -LiteralPath (Join-Path $installDirectory 'Api\MDGsm.Api.exe') -PathType Leaf)) {
    throw 'API executable is not under Program Files\MD-Gsm\Api.'
}

Write-Host '== Launch installed Persons Desktop and validate installed API endpoint =='
& (Join-Path $PSScriptRoot 'Test-InstalledPersonsDesktop.ps1') -InstallDirectory $installDirectory
Assert-KeyProvisionedMarker 'initial-install'

# The setup identity must not read the file. The installer itself verifies the
# exact file and directory DACLs before starting the service; service startup
# validates successful DPAPI unprotection under NT SERVICE\MDGsmApi.
Assert-ServiceReady 'initial-install'

$initialNetworkConfig = Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15
$initialBootstrap = $initialNetworkConfig.IdentityAccess.O46Bootstrap
$initialDatabaseStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
$initialDatabaseState = Get-Content -LiteralPath $initialDatabaseStatePath -Raw | ConvertFrom-Json
$initialDesktopSettings = Get-Content -LiteralPath (Join-Path $installDirectory 'appsettings.json') -Raw | ConvertFrom-Json
$initialDesktopBootstrap = $initialDesktopSettings.IdentityAccess.O46Bootstrap
if ($initialBootstrap.EnablePipe -isnot [bool] -or -not [bool]$initialBootstrap.EnablePipe -or
    $initialBootstrap.ShowWizard -isnot [bool] -or -not [bool]$initialBootstrap.ShowWizard -or
    [string]$initialBootstrap.InstallationId -cne [string]$initialDatabaseState.InstallationId -or
    [string]$initialBootstrap.AuthorizedOperatorSid -cne [string]$initialDatabaseState.ProvisioningAdminSid -or
    [string]$initialBootstrap.SecurityProfile -cne 'O46_SECURITY_PROFILE=SOFTWARE_KSP_ROLLBACKABLE') {
    throw 'Central Setup did not enable the local O-46 Pipe with the exact operator/InstallationId and validated Software KSP profile.'
}
if ($initialDesktopBootstrap.ShowWizard -isnot [bool] -or -not [bool]$initialDesktopBootstrap.ShowWizard -or
    [string]$initialDesktopBootstrap.InstallationId -cne [string]$initialDatabaseState.InstallationId -or
    [string]$initialDesktopBootstrap.SecurityProfile -cne [string]$initialBootstrap.SecurityProfile) {
    throw 'Central Setup did not enable the Desktop Wizard against the exact InstallationId and security profile.'
}
$pipeRights = [System.IO.Pipes.PipeAccessRights]::ReadData -bor
    [System.IO.Pipes.PipeAccessRights]::WriteData -bor
    [System.IO.Pipes.PipeAccessRights]::ReadAttributes -bor
    [System.IO.Pipes.PipeAccessRights]::Synchronize
$pipeProbe = [System.IO.Pipes.NamedPipeClientStream]::new(
    '.',
    'MDGsm.O46.OwnerBootstrap.v1',
    $pipeRights,
    [System.IO.Pipes.PipeOptions]::Asynchronous,
    [System.Security.Principal.TokenImpersonationLevel]::Impersonation,
    [System.IO.HandleInheritability]::None)
try {
    $pipeProbe.Connect(10000)
    $probePayload = [System.Text.Encoding]::UTF8.GetBytes('{"protocolVersion":1,"operation":"invalid"}')
    $probeHeader = [BitConverter]::GetBytes([uint32]$probePayload.Length)
    $pipeProbe.Write($probeHeader, 0, $probeHeader.Length)
    $pipeProbe.Write($probePayload, 0, $probePayload.Length)
    $pipeProbe.Flush()
    $responseHeader = [byte[]]::new(4)
    $pipeProbe.ReadExactly($responseHeader, 0, $responseHeader.Length)
    $responseLength = [BitConverter]::ToUInt32($responseHeader, 0)
    if ($responseLength -eq 0 -or $responseLength -gt 65536) {
        throw 'The local O-46 Pipe did not return a bounded response to the non-secret qualification request.'
    }
    $responsePayload = [byte[]]::new([int]$responseLength)
    try {
        $pipeProbe.ReadExactly($responsePayload, 0, $responsePayload.Length)
        $pipeProbeReply = [System.Text.Encoding]::UTF8.GetString($responsePayload) | ConvertFrom-Json -ErrorAction Stop
        if ([int]$pipeProbeReply.protocolVersion -ne 1 -or
            [string]$pipeProbeReply.status -cne 'unsupported-operation') {
            throw 'The O-46 Pipe qualification response was not the expected sanitized unsupported-operation result.'
        }
    }
    finally {
        [System.Array]::Clear($responsePayload, 0, $responsePayload.Length)
    }
    Write-Host 'PASS: Central Setup enabled the actual local O-46 Named Pipe for the exact Setup operator and returned a bounded, sanitized response.'
}
finally {
    $pipeProbe.Dispose()
}
Write-Host 'PASS: The Desktop Wizard is configured for this exact InstallationId and validated Software KSP assurance profile.'
Assert-DatabaseProvisioning 'initial-install'

# Capture the successful first-install evidence before the intentional failed-Repair
# regression reuses and resets the same temporary orchestration log.
$initialSetupLog = Join-Path $env:TEMP 'MD-Gsm-ApiServiceSetup.log'
if (-not (Test-Path -LiteralPath $initialSetupLog -PathType Leaf)) {
    throw 'Central Server Setup did not leave its initial service orchestration evidence log.'
}
$initialSetupEvidence = Get-Content -LiteralPath $initialSetupLog -Raw
Invoke-DatabaseRepairFailureRegression

Write-Host '== Verify the privileged O-46 DBA initializer is not shipped with the product =='
$packagedO46DbaTool = Join-Path $installDirectory 'Initialize-MDGsmO46DatabaseAuthorization.ps1'
if (Test-Path -LiteralPath $packagedO46DbaTool) {
    throw 'The product installer must not ship the privileged O-46 DBA initializer; its role/membership mutation is CI-only.'
}
Write-Host 'PASS: no privileged O-46 DBA helper was installed under Program Files.'

Write-Host '== Exercise the O-46 DBA initializer source only against the disposable installer cluster =='
if (-not (Test-Path -LiteralPath $o46DbaTool -PathType Leaf)) {
    throw 'The CI-only O-46 local DBA initializer source is missing; the privileged helper must not be packaged with the product installer.'
}
$initialClusterState = Get-Content -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json') -Raw | ConvertFrom-Json
$o46Confirmation = 'APPLY O46 AUTHORIZATION ON ' + $env:COMPUTERNAME
$windowsPowerShell = Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\powershell.exe'

function Invoke-WindowsPowerShell51Script {
    param([Parameter(Mandatory = $true)][string] $ScriptPath,[Parameter(Mandatory = $true)][hashtable] $ScriptParameters)
    $resolvedScriptPath = (Resolve-Path -LiteralPath $ScriptPath -ErrorAction Stop).Path
    $launcherPath = Join-Path $env:TEMP ('MDGsm-Ps51-' + [Guid]::NewGuid().ToString('N') + '.ps1')
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add('$ErrorActionPreference = ''Stop''')
    $lines.Add('trap { [Console]::Out.WriteLine(''O46_LAUNCHER_ERROR_TYPE='' + $_.Exception.GetType().Name); [Console]::Out.WriteLine(''O46_LAUNCHER_HRESULT=0x'' + ([int]$_.Exception.HResult).ToString(''X8'')); exit 1 }')
    $lines.Add('$targetParameters = @{}')
    $lines.Add('$targetScript = ' + ("'" + $resolvedScriptPath.Replace("'", "''") + "'"))
    foreach ($entry in $ScriptParameters.GetEnumerator()) {
        $key = "'" + ([string]$entry.Key).Replace("'", "''") + "'"
        if ($entry.Value -is [bool]) { $value = if ($entry.Value) { '$true' } else { '$false' } }
        else { $value = "'" + ([string]$entry.Value).Replace("'", "''") + "'" }
        $lines.Add('$targetParameters[' + $key + '] = ' + $value)
    }
    $lines.Add('$global:LASTEXITCODE = 0')
    $lines.Add('$script:targetFailed = $false')
    $lines.Add('$script:targetExitCode = 0')
    $lines.Add('try {')
    $lines.Add('    & $targetScript @targetParameters 2>&1 | ForEach-Object {')
    $lines.Add('        $item = $_')
    $lines.Add('        $line = [string]$item')
    $lines.Add('        if ($line -match ''^(O46_STAGE=|O46_ERROR_TYPE=|O46_JOURNAL_ERROR_TYPE=|O46_JOURNAL_STAGE=)'' -or $item -is [System.Management.Automation.ErrorRecord]) { $script:targetFailed = $true }')
    $lines.Add('        if ($line -match ''^(O46_SCRIPT_ENTRY=BOUND_PARAMETERS|O46_STATE=(EXACT|UNINITIALIZED)|POSTGRESQL_SYSTEM_IDENTIFIER=\d{10,20}|O46_CHANGE=(APPLIED_BY_EXPLICIT_LOCAL_DBA_OPERATION|NO_OP_ALREADY_EXACT|NOT_APPLIED)|MIGRATIONS_0010_0017=(NOT_APPLIED|APPLIED)|ROUTINES=(NOT_CREATED|CREATED)|PRODUCT_RUNTIME=(NOT_ACTIVATED|ACTIVATED)|O46_STAGE=[A-Z0-9_]+|O46_ERROR_TYPE=[A-Za-z0-9_.]+|O46_SQLSTATE=[A-Z0-9_]+|O46_ERROR_CATEGORY=[A-Z_]+|O46_STDERR_LINES=\d{1,6}|O46_STDERR_SHA256=[0-9a-f]{64}|O46_JOURNAL_DIRECTORY=(CREATED_AND_VERIFIED|ALREADY_EXACT|NOT_CREATED)|O46_JOURNAL_(ROOT|COMMITTED|PREPARED)_SECURITY_SHA256=[0-9a-f]{64}|O46_JOURNAL_WIN32_ERROR_CODE=\d{1,10}|O46_JOURNAL_ERROR_TYPE=[A-Za-z0-9_.]+|O46_JOURNAL_STAGE=[A-Z0-9_]+|O46_JOURNAL_ROOT_CAUSE_TYPE=[A-Za-z0-9_.]+|O46_JOURNAL_ROOT_CAUSE_HRESULT=|O46_JOURNAL_ERROR_ID=|O46_JOURNAL_ERROR_CATEGORY=|O46_JOURNAL_ERROR_REASON=|O46_JOURNAL_COMMAND=0x[0-9A-Fa-f]{8}|O46_JOURNAL_ERROR_ID=[A-Za-z0-9_.-]{1,128}|O46_JOURNAL_ERROR_CATEGORY=[A-Za-z0-9_.-]{1,64}|O46_JOURNAL_ERROR_REASON=[A-Za-z0-9_.-]{1,128}|O46_JOURNAL_COMMAND=[A-Za-z0-9_.-]{1,128}|TARGET_SCRIPT_ERROR=[A-Za-z0-9_.]+|O46_LAUNCHER_ERROR_TYPE=[A-Za-z0-9_.]+|O46_LAUNCHER_HRESULT=0x[0-9A-Fa-f]{8}|O46_INSTALLATION_ID=[0-9a-fA-F-]{36}|O46_SERVICE_SID=S-1-[0-9-]+|O46_CNG_KEYS=[A-Z_]+|O46_TPM_NV=[A-Z_]+|O46_RUNTIME=[A-Z_]+|NOTE=)'' ) { [Console]::Out.WriteLine($line) }')
    $lines.Add('        elseif ($item -is [System.Management.Automation.ErrorRecord]) { [Console]::Out.WriteLine(''TARGET_SCRIPT_ERROR='' + $item.Exception.GetType().Name) }')
    $lines.Add('    }')
    $lines.Add('    $script:targetExitCode = [int]$LASTEXITCODE')
    $lines.Add('}')
    $lines.Add('catch {')
    $lines.Add('    [Console]::Out.WriteLine(''O46_LAUNCHER_ERROR_TYPE='' + $_.Exception.GetType().Name)')
    $lines.Add('    [Console]::Out.WriteLine(''O46_LAUNCHER_HRESULT=0x'' + ([int]$_.Exception.HResult).ToString(''X8''))')
    $lines.Add('    $script:targetFailed = $true')
    $lines.Add('}')
    $lines.Add('if ($script:targetFailed -or $script:targetExitCode -ne 0) { exit 1 }')
    $lines.Add('exit 0')
    [System.IO.File]::WriteAllText($launcherPath, ($lines -join [Environment]::NewLine), [System.Text.UTF8Encoding]::new($true))
    $process = $null
    try {
        $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
        $startInfo.FileName = $windowsPowerShell
        $startInfo.UseShellExecute = $false
        $startInfo.CreateNoWindow = $true
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true
        foreach ($arg in @('-NoLogo','-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$launcherPath)) { $startInfo.ArgumentList.Add([string]$arg) }
        $process = [System.Diagnostics.Process]::new()
        $process.StartInfo = $startInfo
        if (-not $process.Start()) { throw 'Windows PowerShell 5.1 launcher could not be started.' }
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(120000)) { $process.Kill(); throw 'Windows PowerShell 5.1 launcher timed out.' }
        $process.WaitForExit()
        [pscustomobject]@{ ExitCode=$process.ExitCode; StdOut=$stdoutTask.GetAwaiter().GetResult(); StdErr=$stderrTask.GetAwaiter().GetResult() }
    }
    finally { if ($null -ne $process) { $process.Dispose() }; Remove-Item -LiteralPath $launcherPath -Force -ErrorAction SilentlyContinue }
}

function Test-O46JournalRootEntryExists {
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [switch] $AllowRecordedServiceSid
    )

    # The Journal root intentionally grants access only to SYSTEM and the API
    # service SID. Directory.Exists maps access denied to false for the
    # interactive administrator. Use the product helper's bounded
    # SeBackupPrivilege read path instead.
    $fullPath = [System.IO.Path]::GetFullPath($Path)
    $installationLeaf = Split-Path -Path $fullPath -Leaf
    if ($installationLeaf -in @('committed', 'prepared')) {
        # Resolve either child to its common InstallationId root. The helper
        # validates the root plus both inherited child ACLs in one safe probe.
        $fullPath = Split-Path -Path $fullPath -Parent
        $installationLeaf = Split-Path -Path $fullPath -Leaf
    }
    if ($installationLeaf -notmatch '^[0-9a-fA-F]{32}$') {
        throw 'The Journal verification path does not resolve to a canonical UUIDv7 InstallationId root.'
    }

    $installationId = [Guid]::ParseExact($installationLeaf, 'N')
    $confirmation = 'CREATE O46 JOURNAL DIRECTORY ON ' + $env:COMPUTERNAME +
        ' FOR ' + $installationId.ToString('D')

    # Inno Uninstall removes the installed helper together with Program Files.
    # After uninstall, use the same verified repository source as a read-only
    # probe; never copy it back into the customer's application directory.
    $journalProbeScript = $o46JournalDirectoryTool
    if (-not (Test-Path -LiteralPath $journalProbeScript -PathType Leaf)) {
        $journalProbeScript = Join-Path $PSScriptRoot '..\installer\Initialize-MDGsmO46JournalDirectory.ps1'
    }
    if (-not (Test-Path -LiteralPath $journalProbeScript -PathType Leaf)) {
        return $false
    }

    # Prefer the live Service SID whenever MDGsmApi is registered: the helper
    # itself verifies LocalService + UNRESTRICTED and resolves the service SID
    # from SCM. A log-derived SID is only a fallback after the API uninstall
    # has deliberately removed that registration.
    $probeParameters = @{
        InstallationId = $installationId.ToString('D')
        OperatorConfirmsDesignatedHost = $true
        TypedHostConfirmation = $confirmation
        Confirm = $false
        WhatIf = $true
    }
    $liveService = Get-CimInstance -ClassName Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
    if ($null -eq $liveService) {
        if (-not $AllowRecordedServiceSid) {
            return $false
        }

        $setupEvidencePath = Join-Path $env:TEMP 'MD-Gsm-ApiServiceSetup.log'
        if (-not (Test-Path -LiteralPath $setupEvidencePath -PathType Leaf)) {
            throw 'The post-uninstall Journal probe has no successful Central Setup evidence log.'
        }
        $setupEvidenceText = Get-Content -LiteralPath $setupEvidencePath -Raw
        $serviceSidMatches = [regex]::Matches(
            $setupEvidenceText,
            '(?m)^.*Central Setup Journal evidence: O46_SERVICE_SID=(S-1-5-80-(?:[0-9]+-){4}[0-9]+).*$')
        if ($serviceSidMatches.Count -ne 1) {
            throw 'The post-uninstall Journal probe could not identify exactly one previously attested MDGsmApi Service SID.'
        }
        $expectedServiceSid = [System.Security.Principal.SecurityIdentifier]::new(
            $serviceSidMatches[0].Groups[1].Value)
        $probeParameters.ExpectedServiceSid = $expectedServiceSid.Value
    }

    # WhatIf prevents creation or repair if the requested Journal is absent.
    # Existing state is fully read back and checked without changing any ACL.
    $probe = Invoke-WindowsPowerShell51Script -ScriptPath $journalProbeScript -ScriptParameters $probeParameters
    $output = @($probe.StdOut -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $outputText = $output -join [Environment]::NewLine

    $safeProbeDiagnostics = @($output | Where-Object {
        $_ -match '^(O46_JOURNAL_DIRECTORY=|O46_JOURNAL_STAGE=|O46_JOURNAL_ERROR_TYPE=|O46_JOURNAL_ROOT_CAUSE_TYPE=|O46_JOURNAL_ROOT_CAUSE_HRESULT=|O46_JOURNAL_WIN32_ERROR_CODE=|O46_JOURNAL_ERROR_ID=|O46_JOURNAL_ERROR_CATEGORY=|O46_JOURNAL_ERROR_REASON=|O46_JOURNAL_COMMAND=|O46_INSTALLATION_ID=|O46_SERVICE_SID=|O46_CNG_KEYS=|O46_TPM_NV=|O46_RUNTIME=|TARGET_SCRIPT_ERROR=|O46_LAUNCHER_ERROR_TYPE=|O46_LAUNCHER_HRESULT=)'
    })
    $stderrLineCount = @(([string]$probe.StdErr -split '\r?\n') | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }).Count
    if ([int]$probe.ExitCode -ne 0) {
        throw ('The read-only O-46 Journal probe failed. ExitCode=' + [string]$probe.ExitCode +
            '; SafeDiagnostics=' + ($safeProbeDiagnostics -join ' | ') +
            '; StderrLines=' + [string]$stderrLineCount)
    }
    # Validate stdout as individual exact marker records. Do not regex-match the
    # concatenated host output: PowerShell 5.1/.NET stdout normalization can
    # vary between Windows runners even when the marker record is present.
    $exactDirectoryMarkers = @($output | Where-Object {
        [string]::Equals([string]$_, 'O46_JOURNAL_DIRECTORY=ALREADY_EXACT', [System.StringComparison]::Ordinal)
    })
    if ($exactDirectoryMarkers.Count -ne 1) {
        throw ('The read-only O-46 Journal probe did not emit exactly one ALREADY_EXACT marker. ' +
            'SafeDiagnostics=' + ($safeProbeDiagnostics -join ' | '))
    }

    $requiredExactMarkers = @(
        ('O46_INSTALLATION_ID=' + $installationId.ToString('D'))
        'O46_CNG_KEYS=NOT_CREATED'
        'O46_TPM_NV=NOT_CREATED'
        'O46_RUNTIME=NOT_ACTIVATED'
    )
    foreach ($requiredMarker in $requiredExactMarkers) {
        $markerMatches = @($output | Where-Object {
            [string]::Equals([string]$_, $requiredMarker, [System.StringComparison]::Ordinal)
        })
        if ($markerMatches.Count -ne 1) {
            throw ('The read-only O-46 Journal probe did not emit exactly one required marker: ' +
                $requiredMarker + '; SafeDiagnostics=' + ($safeProbeDiagnostics -join ' | '))
        }
    }

    foreach ($descriptorName in @('ROOT', 'COMMITTED', 'PREPARED')) {
        $descriptorMarkers = @($output | Where-Object {
            $_ -match ('^O46_JOURNAL_' + $descriptorName + '_SECURITY_SHA256=[0-9a-f]{64}$')
        })
        if ($descriptorMarkers.Count -ne 1) {
            throw ('The read-only O-46 Journal probe did not return exactly one ' + $descriptorName + ' Owner+DACL fingerprint. ' +
                'SafeDiagnostics=' + ($safeProbeDiagnostics -join ' | '))
        }
    }
    return $true
}

$wrongHostResult = Invoke-WindowsPowerShell51Script -ScriptPath $o46DbaTool -ScriptParameters @{
    OperatorConfirmsDesignatedCentralHost = $true
    ExpectedSystemIdentifier = '0000000000'
    TypedHostConfirmation = $o46Confirmation
    Confirm = $false
}
$wrongHostOutput = @($wrongHostResult.StdOut -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
if ($wrongHostResult.ExitCode -eq 0 -or
    -not (($wrongHostOutput -join [Environment]::NewLine) -match 'O46_STAGE=READ_INSTALLER_STATE')) {
    throw ('The O-46 DBA initializer did not reject the mismatched PostgreSQL system identifier at the installer-state identity gate. ExitCode=' +
        [string]$wrongHostResult.ExitCode + '; SafeDiagnostics=' + ($wrongHostOutput -join ' | '))
}
$wrongConfirmationResult = Invoke-WindowsPowerShell51Script -ScriptPath $o46DbaTool -ScriptParameters @{
    OperatorConfirmsDesignatedCentralHost = $true
    ExpectedSystemIdentifier = [string]$initialClusterState.PostgreSqlSystemIdentifier
    TypedHostConfirmation = 'WRONG HOST CONFIRMATION PHRASE'
    Confirm = $false
}
$wrongConfirmationOutput = @($wrongConfirmationResult.StdOut -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
if ($wrongConfirmationResult.ExitCode -eq 0 -or
    -not (($wrongConfirmationOutput -join [Environment]::NewLine) -match 'O46_STAGE=READ_EXISTING_O46_AUTHORIZATION_STATE')) {
    throw ('The O-46 DBA initializer did not reject the incorrect typed target-host confirmation at the authorization-state gate. ExitCode=' +
        [string]$wrongConfirmationResult.ExitCode + '; SafeDiagnostics=' + ($wrongConfirmationOutput -join ' | '))
}
$o46DbaResult = Invoke-WindowsPowerShell51Script -ScriptPath $o46DbaTool -ScriptParameters @{
    OperatorConfirmsDesignatedCentralHost = $true
    ExpectedSystemIdentifier = [string]$initialClusterState.PostgreSqlSystemIdentifier
    TypedHostConfirmation = $o46Confirmation
    Confirm = $false
}
$o46DbaOutput = @($o46DbaResult.StdOut -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
$o46DbaExitCode = [int]$o46DbaResult.ExitCode
if ($o46DbaExitCode -ne 0 -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'O46_STATE=EXACT') -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'O46_CHANGE=APPLIED_BY_EXPLICIT_LOCAL_DBA_OPERATION') -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'MIGRATIONS_0010_0017=NOT_APPLIED')) {
    $safeO46Diagnostics = @($o46DbaOutput | ForEach-Object {
        $line = [string]$_
        if ($line -match '^(O46_SCRIPT_ENTRY=|O46_STATE=|O46_STAGE=|POSTGRESQL_SYSTEM_IDENTIFIER=|O46_CHANGE=|MIGRATIONS_0010_0017=|ROUTINES=|PRODUCT_RUNTIME=|O46_ERROR_TYPE=|O46_SQLSTATE=|O46_ERROR_CATEGORY=|O46_STDERR_LINES=|O46_STDERR_SHA256=|NOTE=)') { $line }
    })
    $stderrBytes = [System.Text.Encoding]::UTF8.GetBytes([string]$o46DbaResult.StdErr)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $stderrDigest = [System.BitConverter]::ToString($sha.ComputeHash($stderrBytes)).Replace('-', '').ToLowerInvariant() }
    finally { [System.Array]::Clear($stderrBytes, 0, $stderrBytes.Length); $sha.Dispose() }
    $stderrLineCount = @(([string]$o46DbaResult.StdErr -split '\r?\n') | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }).Count
    throw ('The explicit O-46 local DBA operation failed or returned an unexpected result in the disposable PostgreSQL cluster. ExitCode=' +
        [string]$o46DbaExitCode + '; SafeStdoutMarkers=' + ($safeO46Diagnostics -join ' | ') +
        '; StderrLines=' + [string]$stderrLineCount + '; StderrSha256=' + $stderrDigest)
}
Write-Host 'PASS: explicit O-46 DBA operation created only the two NOLOGIN roles, schema, USAGE and SET-only API membership in disposable PostgreSQL.'
Assert-DatabaseProvisioning 'after-o46-local-dba-operation'
$o46RepeatResult = Invoke-WindowsPowerShell51Script -ScriptPath $o46DbaTool -ScriptParameters @{
    OperatorConfirmsDesignatedCentralHost = $true
    ExpectedSystemIdentifier = [string]$initialClusterState.PostgreSqlSystemIdentifier
    TypedHostConfirmation = $o46Confirmation
    Confirm = $false
}
$o46RepeatOutput = @($o46RepeatResult.StdOut -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
$o46RepeatExitCode = [int]$o46RepeatResult.ExitCode
if ($o46RepeatExitCode -ne 0 -or -not (($o46RepeatOutput -join [Environment]::NewLine) -match 'O46_CHANGE=NO_OP_ALREADY_EXACT')) {
    $repeatSafeDiagnostics = @($o46RepeatOutput | ForEach-Object {
        $line = [string]$_
        if ($line -match '^O46_(STATE|CHANGE|STAGE|ERROR_TYPE|SQLSTATE|ERROR_CATEGORY)=[A-Za-z0-9_.:/+-]{1,128}$' -or
            $line -match '^MIGRATIONS_0010_0017=(NOT_APPLIED|APPLIED)$' -or
            $line -match '^ROUTINES=(NOT_CREATED|CREATED)$' -or
            $line -match '^PRODUCT_RUNTIME=(NOT_ACTIVATED|ACTIVATED)$') { $line }
    })
    throw ('The O-46 DBA initializer is not idempotent for an already-exact state. ExitCode=' +
        [string]$o46RepeatExitCode + '; SafeDiagnostics=' + ($repeatSafeDiagnostics -join ' | '))
}
Write-Host 'PASS: repeated O-46 DBA invocation performed no role, schema or ACL mutation.'

Write-Host '== Exercise the actual WPF Owner form through the live Pipe and PostgreSQL routines =='
if ($null -eq $script:initialWizardProcess) {
    throw 'The initial Central Setup did not retain the actual WPF Owner Wizard for the end-to-end claim test.'
}
$ownerWizardE2eScript = Join-Path $PSScriptRoot 'ci\Invoke-O46OwnerWizardE2E.ps1'
if (-not (Test-Path -LiteralPath $ownerWizardE2eScript -PathType Leaf)) {
    throw 'The CI-only O-46 WPF Owner end-to-end test script is missing.'
}
$e2eDatabaseStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
$e2eDatabaseAdminSecretPath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-admin.dpapi'
$e2ePsqlPath = Join-Path (Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18') 'bin\psql.exe'
$e2eSetupStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup\setup-state.json'
& $ownerWizardE2eScript -WizardProcessId $script:initialWizardProcess.Id -WizardExpectedUser $script:initialWizardUser -WizardExpectedSessionId $script:initialWizardSessionId -SetupStatePath $e2eSetupStatePath -DatabaseStatePath $e2eDatabaseStatePath -DatabaseAdminSecretPath $e2eDatabaseAdminSecretPath -PsqlPath $e2ePsqlPath -ApiServiceName $serviceName -OwnerCredentialProofPath $ownerCredentialProofPath
Assert-ServiceReady 'after-o46-owner-wizard-e2e'
$script:initialWizardProcess = $null
Write-Host 'PASS: Actual WPF form → authenticated Pipe → fixed PostgreSQL routines → immutable Owner binding → Central Setup OwnerBound receipt.'

Write-Host '== Exercise the explicit O-46 protected Journal directory preparer on a disposable InstallationId =='
if (-not (Test-Path -LiteralPath $o46JournalDirectoryTool -PathType Leaf)) {
    throw 'The packaged O-46 Journal directory preparer is missing from the installed application directory.'
}
$journalStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
$journalState = Get-Content -LiteralPath $journalStatePath -Raw | ConvertFrom-Json
$journalTestInstallationId = [Guid]::ParseExact([string]$journalState.InstallationId, 'D')
if ($journalTestInstallationId -ne [Guid]::ParseExact([string]$script:initialInstallationId, 'D')) {
    throw 'The integrated Journal regression did not receive the exact persisted InstallationId from the first Central Setup.'
}
$journalTestRoot = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\IdentityAccess\O46\Journal') $journalTestInstallationId.ToString('N')
if ([string]::IsNullOrWhiteSpace($initialSetupEvidence)) {
    throw 'The captured first-install Central Setup evidence log is empty.'
}
$requiredInitialJournalEvidence = @(
    'Central Setup Journal evidence: O46_JOURNAL_DIRECTORY=CREATED_AND_VERIFIED',
    ('Central Setup Journal evidence: O46_INSTALLATION_ID=' + $journalTestInstallationId.ToString('D')),
    'Central Setup Journal evidence: O46_CNG_KEYS=NOT_CREATED',
    'Central Setup Journal evidence: O46_TPM_NV=NOT_CREATED',
    'Central Setup Journal evidence: O46_RUNTIME=NOT_ACTIVATED'
)
foreach ($requiredEvidence in $requiredInitialJournalEvidence) {
    if (-not $initialSetupEvidence.Contains($requiredEvidence)) {
        throw ('The single Central Server Setup did not emit required Journal evidence: ' + $requiredEvidence)
    }
}
foreach ($descriptorName in @('ROOT', 'COMMITTED', 'PREPARED')) {
    if ($initialSetupEvidence -notmatch ('(?m)^.*Central Setup Journal evidence: O46_JOURNAL_' +
        $descriptorName + '_SECURITY_SHA256=[0-9a-f]{64}.*$')) {
        throw ('Central Server Setup did not record the exact protected Journal descriptor fingerprint: ' + $descriptorName)
    }
}
if (-not (Test-O46JournalRootEntryExists -Path $journalTestRoot)) {
    throw 'Central Server Setup completed without creating the protected Journal directory for its persisted InstallationId.'
}
foreach ($childName in @('committed', 'prepared')) {
    if (-not (Test-O46JournalRootEntryExists -Path (Join-Path $journalTestRoot $childName))) {
        throw ('Central Server Setup did not create the required protected Journal child directory: ' + $childName)
    }
}
$journalConfirmation = 'CREATE O46 JOURNAL DIRECTORY ON ' + $env:COMPUTERNAME +
    ' FOR ' + $journalTestInstallationId.ToString('D')
try {
    $wrongJournalResult = Invoke-WindowsPowerShell51Script -ScriptPath $o46JournalDirectoryTool -ScriptParameters @{
        InstallationId = $journalTestInstallationId.ToString('D')
        OperatorConfirmsDesignatedHost = $true
        TypedHostConfirmation = 'WRONG JOURNAL HOST CONFIRMATION'
        Confirm = $false
    }
    if ($wrongJournalResult.ExitCode -eq 0 -or -not (Test-O46JournalRootEntryExists -Path $journalTestRoot)) {
        throw 'The O-46 Journal directory preparer accepted an incorrect host confirmation or removed the already-created persistent Journal.'
    }

    $journalParameters = @{
        InstallationId = $journalTestInstallationId.ToString('D')
        OperatorConfirmsDesignatedHost = $true
        TypedHostConfirmation = $journalConfirmation
        Confirm = $false
    }
    $journalDirectoryResult = Invoke-WindowsPowerShell51Script -ScriptPath $o46JournalDirectoryTool -ScriptParameters $journalParameters
    $journalDirectoryOutput = @($journalDirectoryResult.StdOut -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $journalDirectoryExit = [int]$journalDirectoryResult.ExitCode
    if ($journalDirectoryExit -ne 0 -or
        -not (($journalDirectoryOutput -join [Environment]::NewLine) -match 'O46_JOURNAL_DIRECTORY=ALREADY_EXACT')) {
        $safeJournalOutput = @($journalDirectoryOutput | ForEach-Object {
            $line = [string]$_
            if ($line -match '^(O46_JOURNAL_DIRECTORY=|O46_INSTALLATION_ID=|O46_SERVICE_SID=|O46_CNG_KEYS=|O46_TPM_NV=|O46_RUNTIME=|O46_JOURNAL_ERROR_TYPE=|O46_JOURNAL_ERROR_MESSAGE=|O46_JOURNAL_STAGE=|O46_JOURNAL_ROOT_CAUSE_TYPE=|O46_JOURNAL_ROOT_CAUSE_HRESULT=|O46_JOURNAL_WIN32_ERROR_CODE=|O46_JOURNAL_ERROR_ID=|O46_JOURNAL_ERROR_CATEGORY=|O46_JOURNAL_ERROR_REASON=|O46_JOURNAL_COMMAND=|TARGET_SCRIPT_ERROR=|O46_LAUNCHER_ERROR_TYPE=|O46_LAUNCHER_HRESULT=)') { $line }
        })
        $journalStderrLines = @(([string]$journalDirectoryResult.StdErr -split '\r?\n') | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }).Count
        throw ('The O-46 Journal directory preparer failed in disposable Windows CI. ExitCode=' +
            [string]$journalDirectoryExit + '; SafeDiagnostics=' + ($safeJournalOutput -join ' | ') +
            '; StderrLines=' + [string]$journalStderrLines)
    }

    $journalSuccessText = $journalDirectoryOutput -join [Environment]::NewLine
    if ($journalSuccessText -notmatch ('O46_INSTALLATION_ID=' + [regex]::Escape($journalTestInstallationId.ToString('D'))) -or
        $journalSuccessText -notmatch 'O46_CNG_KEYS=NOT_CREATED' -or
        $journalSuccessText -notmatch 'O46_TPM_NV=NOT_CREATED' -or
        $journalSuccessText -notmatch 'O46_RUNTIME=NOT_ACTIVATED') {
        throw 'Integrated Journal verification did not bind the persistent InstallationId or preserve the CNG/TPM/Runtime fail-closed boundary.'
    }

    # Each successful run returns SHA-256 fingerprints of the complete
    # self-relative Owner+DACL descriptor read from the same native directory
    # handle. The second invocation must be byte-for-byte identical for root
    # and both children; success alone is not an idempotency proof.
    $journalDescriptorHashes = @{}
    foreach ($descriptorName in @('ROOT', 'COMMITTED', 'PREPARED')) {
        $descriptorLines = @($journalDirectoryOutput | Where-Object {
            $_ -match ('^O46_JOURNAL_' + $descriptorName + '_SECURITY_SHA256=[0-9a-f]{64}$')
        })
        if ($descriptorLines.Count -ne 1) {
            throw ('The initial O-46 Journal verification did not emit exactly one valid ' +
                $descriptorName + ' security descriptor fingerprint.')
        }
        $journalDescriptorHashes[$descriptorName] = ($descriptorLines[0] -split '=', 2)[1]
    }

    $repeatJournalResult = Invoke-WindowsPowerShell51Script -ScriptPath $o46JournalDirectoryTool -ScriptParameters $journalParameters
    $repeatJournalOutput = @($repeatJournalResult.StdOut -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($repeatJournalResult.ExitCode -ne 0 -or
        -not (($repeatJournalOutput -join [Environment]::NewLine) -match 'O46_JOURNAL_DIRECTORY=ALREADY_EXACT')) {
        $safeRepeatJournalOutput = @($repeatJournalOutput | ForEach-Object {
            $line = [string]$_
            if ($line -match '^(O46_JOURNAL_DIRECTORY=|O46_INSTALLATION_ID=|O46_SERVICE_SID=|O46_JOURNAL_ERROR_TYPE=|O46_JOURNAL_STAGE=|O46_JOURNAL_ROOT_CAUSE_TYPE=|O46_JOURNAL_ROOT_CAUSE_HRESULT=|O46_JOURNAL_WIN32_ERROR_CODE=|O46_JOURNAL_ERROR_ID=|O46_JOURNAL_ERROR_CATEGORY=|O46_JOURNAL_ERROR_REASON=|TARGET_SCRIPT_ERROR=|O46_LAUNCHER_ERROR_TYPE=|O46_LAUNCHER_HRESULT=)') { $line }
        })
        $repeatJournalStderrLines = @(([string]$repeatJournalResult.StdErr -split '\\r?\\n') | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }).Count
        throw ('The O-46 Journal directory preparer did not verify an already-exact directory without repair. ExitCode=' +
            [string]$repeatJournalResult.ExitCode + '; SafeDiagnostics=' + ($safeRepeatJournalOutput -join ' | ') +
            '; StderrLines=' + [string]$repeatJournalStderrLines)
    }

    $repeatDescriptorHashes = @{}
    foreach ($descriptorName in @('ROOT', 'COMMITTED', 'PREPARED')) {
        $descriptorLines = @($repeatJournalOutput | Where-Object {
            $_ -match ('^O46_JOURNAL_' + $descriptorName + '_SECURITY_SHA256=[0-9a-f]{64}$')
        })
        if ($descriptorLines.Count -ne 1) {
            throw ('The repeat O-46 Journal verification did not emit exactly one valid ' +
                $descriptorName + ' security descriptor fingerprint.')
        }
        $repeatDescriptorHashes[$descriptorName] = ($descriptorLines[0] -split '=', 2)[1]
        if ($repeatDescriptorHashes[$descriptorName] -cne $journalDescriptorHashes[$descriptorName]) {
            throw ('The supposedly read-only O-46 Journal repeat invocation changed the byte-for-byte ' +
                $descriptorName + ' Owner+DACL security descriptor.')
        }
    }

    Write-Host 'PASS: explicit O-46 Journal directory preparer enforced typed confirmation, exact Service/SYSTEM DACL, inherited committed/prepared ACLs and idempotent read-only revalidation.'
}
finally {
    # This Journal belongs to the persistent InstallationId and must survive
    # test completion, Repair, uninstall and reinstall. Never take ownership,
    # broaden its ACL or delete it as part of CI cleanup.
    if (-not (Test-O46JournalRootEntryExists -Path $journalTestRoot)) {
        throw 'The persistent O-46 Journal directory disappeared during read-only verification.'
    }
}

Write-Host '== Verify Production refuses to start without HTTPS network configuration ==' 
Assert-ProductionRequiresHttpsConfiguration

$centralDesktopSettings = Get-Content -LiteralPath (Join-Path $installDirectory 'appsettings.json') -Raw | ConvertFrom-Json
$initialNetwork = (Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15).Network
if ($centralDesktopSettings.Api.BaseUrl -ne [string]$initialNetwork.ApiBaseUrl -or
    $centralDesktopSettings.Api.BaseUrl -notlike 'https://*:5081/*') {
    throw 'The central Desktop shell did not receive the exact verified HTTPS API endpoint.'
}
Write-Host 'PASS: central Desktop shell and API service use the same verified HTTPS endpoint.'

Write-Host '== Verify setup-completion LAN gate and immediate LocalSystem re-evaluation =='
Invoke-SetupCompletionNetworkActivationTest

Write-Host '== Verify automatic client discovery, CA trust and client-only installation =='
Invoke-ClientOnlyInstallerTest
Assert-ServiceReady 'after-client-install'
Write-Host '== Prove Public-profile fail-closed behavior and Private-profile recovery =='
Invoke-PublicNetworkFallbackTest
Restore-TestSetupLifecycleState
# Restoring the genuine OwnerBound-only state triggers asynchronous SYSTEM network
# reconciliation and an API restart. Do not snapshot installer service state while
# that restart is still in flight: prove stable loopback HTTPS/readiness first.
Assert-ServiceReady 'owner-bound-only-network-restored'
$unexpectedKeyRead = $false
$keyBytes = $null
try {
    $keyBytes = [System.IO.File]::ReadAllBytes($keyFile)
    $unexpectedKeyRead = $true
}
catch [System.UnauthorizedAccessException] {
    # Expected: the test identity is not NT SERVICE\MDGsmApi or LocalSystem.
}
finally {
    if ($null -ne $keyBytes) {
        [System.Array]::Clear($keyBytes, 0, $keyBytes.Length)
    }
}
if ($unexpectedKeyRead) {
    throw 'The non-service installer/test identity can read the protected Persons key file.'
}

Write-Host '== Verify explicit Prepare/Restore preserves the prior Running state =='
Invoke-ServiceSetupPhase 'Prepare'
$preparedService = Get-CimInstance Win32_Service -Filter "Name='$serviceName'"
if ($null -eq $preparedService -or $preparedService.State -ne 'Stopped') {
    throw 'Prepare did not stop the running service before file replacement.'
}
Invoke-ServiceSetupPhase 'Restore'
Assert-ServiceReady 'rollback-restored-running'

Write-Host '== Verify explicit Prepare/Restore preserves a deliberately Stopped service =='
$scExe = Join-Path $env:windir 'System32\sc.exe'
& $scExe stop $serviceName | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Could not stop MDGsmApi for the stopped-state rollback test.' }
$stopDeadline = (Get-Date).AddSeconds(30)
do {
    Start-Sleep -Milliseconds 500
    $stoppedService = Get-CimInstance Win32_Service -Filter "Name='$serviceName'"
} while ($stoppedService.State -ne 'Stopped' -and (Get-Date) -lt $stopDeadline)
if ($stoppedService.State -ne 'Stopped') { throw 'MDGsmApi did not stop for the stopped-state rollback test.' }
Invoke-ServiceSetupPhase 'Prepare'
Invoke-ServiceSetupPhase 'Restore'
$restoredService = Get-CimInstance Win32_Service -Filter "Name='$serviceName'"
if ($null -eq $restoredService -or $restoredService.State -ne 'Stopped') {
    throw 'Rollback did not preserve the pre-install Stopped service state.'
}
& $scExe start $serviceName | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Could not restart MDGsmApi after the stopped-state rollback test.' }
Assert-ServiceReady 'rollback-restored-stopped'

Write-Host '== Repair by rerunning the actual system-wide installer =='
$durableSetupStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup\setup-state.json'
if (-not (Test-Path -LiteralPath $durableSetupStatePath -PathType Leaf)) {
    throw 'The installer-owned durable Setup lifecycle file is missing before Repair.'
}
$setupStateBeforeRepairHash = (Get-FileHash -LiteralPath $durableSetupStatePath -Algorithm SHA256).Hash
$setupStateBeforeRepair = Get-Content -LiteralPath $durableSetupStatePath -Raw | ConvertFrom-Json
if ([string]$setupStateBeforeRepair.InstallationId -cne [string]$script:initialInstallationId) {
    throw 'The durable Setup lifecycle is not bound to the persistent InstallationId before Repair.'
}
Invoke-SystemInstaller 'repair'
Assert-ServiceReady 'repair'
Assert-KeyProvisionedMarker 'repair'
Assert-DatabaseProvisioning 'repair'
if (-not (Test-Path -LiteralPath $durableSetupStatePath -PathType Leaf) -or
    (Get-FileHash -LiteralPath $durableSetupStatePath -Algorithm SHA256).Hash -cne $setupStateBeforeRepairHash) {
    throw 'Installer Repair removed, reset or rewrote the durable Setup lifecycle state.'
}

Write-Host '== Uninstall and verify all persistent server state is preserved =='
Invoke-SystemUninstaller 'first-uninstall'
Assert-KeyProvisionedMarker 'first-uninstall'
if (-not (Test-Path -LiteralPath $durableSetupStatePath -PathType Leaf) -or
    (Get-FileHash -LiteralPath $durableSetupStatePath -Algorithm SHA256).Hash -cne $setupStateBeforeRepairHash) {
    throw 'API uninstall removed or changed the durable Setup lifecycle state.'
}
$journalRootAfterUninstall = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\IdentityAccess\O46\Journal') ([Guid]::ParseExact([string]$script:initialInstallationId, 'D').ToString('N'))
if (-not (Test-O46JournalRootEntryExists -Path $journalRootAfterUninstall -AllowRecordedServiceSid)) {
    throw 'API uninstall removed the protected O-46 Journal bound to the persistent InstallationId.'
}
$stateAfterUninstall = Get-Content -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json') -Raw | ConvertFrom-Json
if ([string]$stateAfterUninstall.InstallationId -cne [string]$script:initialInstallationId) {
    throw 'API uninstall changed the persistent InstallationId.'
}
$pgServiceAfterUninstall = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
$connectionFileAfterUninstall = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
$migrationCredentialAfterUninstall = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Migration\migration-login.dpapi'
if ($null -eq $pgServiceAfterUninstall -or $pgServiceAfterUninstall.Status -ne 'Running' -or
    -not (Test-Path -LiteralPath $connectionFileAfterUninstall -PathType Leaf) -or
    (Get-FileHash -LiteralPath $connectionFileAfterUninstall -Algorithm SHA256).Hash -ne $script:initialRuntimeConnectionHash -or
    -not (Test-Path -LiteralPath $migrationCredentialAfterUninstall -PathType Leaf) -or
    (Get-FileHash -LiteralPath $migrationCredentialAfterUninstall -Algorithm SHA256).Hash -ne $script:initialMigrationCredentialHash) {
    throw 'API uninstall removed or changed the central PostgreSQL cluster or protected runtime credential.'
}

Write-Host '== Reinstall after uninstall to prove the existing DPAPI key was preserved =='
# If the key file was deleted, Install-MDGsmApiService.ps1 sees the existing
# directory and fails closed instead of silently provisioning a replacement.
Invoke-SystemInstaller 'post-uninstall-reinstall'
Assert-ServiceReady 'post-uninstall-reinstall'
Assert-KeyProvisionedMarker 'post-uninstall-reinstall'
Assert-DatabaseProvisioning 'post-uninstall-reinstall'
if (-not (Test-Path -LiteralPath $durableSetupStatePath -PathType Leaf) -or
    (Get-FileHash -LiteralPath $durableSetupStatePath -Algorithm SHA256).Hash -cne $setupStateBeforeRepairHash) {
    throw 'Post-uninstall reinstall removed or reset the durable Setup lifecycle state.'
}
if (-not (Test-O46JournalRootEntryExists -Path $journalRootAfterUninstall)) {
    throw 'Post-uninstall Central Setup did not preserve and re-verify the existing O-46 Journal.'
}
$setupLogAfterReinstall = Join-Path $env:TEMP 'MD-Gsm-ApiServiceSetup.log'
if (-not (Test-Path -LiteralPath $setupLogAfterReinstall -PathType Leaf) -or
    -not (Get-Content -LiteralPath $setupLogAfterReinstall -Raw).Contains('Existing DPAPI key-provisioned marker found; one-time provisioning skipped.') -or
    -not (Get-Content -LiteralPath $setupLogAfterReinstall -Raw).Contains('O46_JOURNAL_DIRECTORY=ALREADY_EXACT')) {
    throw 'Reinstall did not prove preservation of the existing protected Persons key and exact O-46 Journal without reprovisioning.'
}

$setupCompletionE2eScript = Join-Path $PSScriptRoot 'ci\Invoke-O46SetupCompletionE2E.ps1'
if (-not (Test-Path -LiteralPath $setupCompletionE2eScript -PathType Leaf)) {
    throw 'The real Setup completion-to-Login E2E script is missing.'
}
$completionDesktopPath = Join-Path $installDirectory 'MDGsm.Desktop.exe'
$completionSetupStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup\setup-state.json'
$completionDatabaseStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
$completionAdminSecretPath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-admin.dpapi'
$completionPsqlPath = Join-Path (Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18') 'bin\psql.exe'
$completionExpectedUser = [string]$script:initialWizardUser
$completionExpectedSessionId = [int]$script:initialWizardSessionId
if ([string]::IsNullOrWhiteSpace($completionExpectedUser) -or $completionExpectedSessionId -lt 1) {
    throw 'The original interactive WPF Setup identity/session was not retained for continuation E2E.'
}

Write-Host '== Complete the genuine OwnerBound setup through the real WPF Wizard and verify PostgreSQL receipts =='
& $setupCompletionE2eScript -Mode Complete -DesktopPath $completionDesktopPath -SetupStatePath $completionSetupStatePath -DatabaseStatePath $completionDatabaseStatePath -DatabaseAdminSecretPath $completionAdminSecretPath -PsqlPath $completionPsqlPath -ExpectedUser $completionExpectedUser -ExpectedSessionId $completionExpectedSessionId -OwnerCredentialProofPath $ownerCredentialProofPath
$setupCompletedStateHash = (Get-FileHash -LiteralPath $completionSetupStatePath -Algorithm SHA256).Hash

Write-Host '== Verify Completed remains terminal after actual installer Repair =='
Invoke-SystemInstaller 'repair-after-completed'
Assert-ServiceReady 'repair-after-completed'
Assert-KeyProvisionedMarker 'repair-after-completed'
Assert-DatabaseProvisioning 'repair-after-completed'
if ((Get-FileHash -LiteralPath $completionSetupStatePath -Algorithm SHA256).Hash -cne $setupCompletedStateHash) {
    throw 'Installer Repair rewrote the terminal Completed Setup lifecycle.'
}
& $setupCompletionE2eScript -Mode LoginOnly -DesktopPath $completionDesktopPath -SetupStatePath $completionSetupStatePath -DatabaseStatePath $completionDatabaseStatePath -DatabaseAdminSecretPath $completionAdminSecretPath -PsqlPath $completionPsqlPath -ExpectedUser $completionExpectedUser -ExpectedSessionId $completionExpectedSessionId -OwnerCredentialProofPath $ownerCredentialProofPath

Write-Host '== Verify Completed lifecycle survives uninstall and reinstall without Wizard re-entry =='
Invoke-SystemUninstaller 'completed-state-uninstall'
if (-not (Test-Path -LiteralPath $completionSetupStatePath -PathType Leaf) -or
    (Get-FileHash -LiteralPath $completionSetupStatePath -Algorithm SHA256).Hash -cne $setupCompletedStateHash) {
    throw 'Uninstall removed or modified the terminal Completed Setup lifecycle.'
}
Invoke-SystemInstaller 'completed-state-reinstall'
Assert-ServiceReady 'completed-state-reinstall'
Assert-KeyProvisionedMarker 'completed-state-reinstall'
Assert-DatabaseProvisioning 'completed-state-reinstall'
if ((Get-FileHash -LiteralPath $completionSetupStatePath -Algorithm SHA256).Hash -cne $setupCompletedStateHash) {
    throw 'Reinstall removed, reset or rewrote the terminal Completed Setup lifecycle.'
}
& $setupCompletionE2eScript -Mode LoginOnly -DesktopPath $completionDesktopPath -SetupStatePath $completionSetupStatePath -DatabaseStatePath $completionDatabaseStatePath -DatabaseAdminSecretPath $completionAdminSecretPath -PsqlPath $completionPsqlPath -ExpectedUser $completionExpectedUser -ExpectedSessionId $completionExpectedSessionId -OwnerCredentialProofPath $ownerCredentialProofPath
Write-Host 'PASS: Completed Setup stayed terminal through Desktop restart, installer Repair, uninstall and reinstall; all subsequent launches opened Login directly.'
if (Test-Path -LiteralPath $ownerCredentialProofPath) {
    Remove-Item -LiteralPath $ownerCredentialProofPath -Force -ErrorAction Stop
}
Write-Host 'PASS: CurrentUser-DPAPI Owner Login proof removed after initial, restart, repair and reinstall authentication checks.'

Write-Host '== Final cleanup of the disposable Windows runner =='
Invoke-SystemUninstaller 'final-cleanup'
foreach ($originalProfile in $script:originalNetworkCategories) {
    Set-NetConnectionProfile -InterfaceIndex $originalProfile.InterfaceIndex -NetworkCategory $originalProfile.NetworkCategory -ErrorAction SilentlyContinue
}
Write-Host 'PASS: Program Files install, service-token owner/DACL/DPAPI validation, scoped HTTPS and certificate trust, concurrent clients, HTTP downgrade rejection, no PostgreSQL network exposure, Running and Stopped rollback restoration, repair, uninstall marker preservation, and post-uninstall reinstall without reprovisioning.'
 -or
            [string]::IsNullOrWhiteSpace([string]$network.ApiBaseUrl)) {
            throw 'The installed API network configuration does not prove a selected HTTPS listener, leaf certificate and pinned root CA.'
        }

        $rootSigningCertificate = Get-Item -LiteralPath ("Cert:\LocalMachine\My\" + [string]$network.RootCaThumbprint) -ErrorAction Stop
        if (-not $rootSigningCertificate.HasPrivateKey) {
            throw 'The pinned MD-Gsm root signing certificate is not retained in LocalMachine My.'
        }
        $rootTrustMatches = @(Get-ChildItem -Path Cert:\LocalMachine\Root |
            Where-Object { $_.Thumbprint -eq [string]$network.RootCaThumbprint })
        if ($rootTrustMatches.Count -ne 1 -or $rootTrustMatches[0].HasPrivateKey) {
            throw 'LocalMachine Root must contain exactly one public-only copy of the pinned MD-Gsm root CA.'
        }
        $leafCertificate = Get-Item -LiteralPath ("Cert:\LocalMachine\My\" + [string]$network.CertificateThumbprint) -ErrorAction Stop
        if (-not $leafCertificate.HasPrivateKey -or $leafCertificate.Issuer -ne $rootSigningCertificate.Subject) {
            throw 'The configured API TLS leaf certificate is not held in LocalMachine My or is not issued by the pinned MD-Gsm CA.'
        }

        $apiUri = [Uri]$network.ApiBaseUrl
        if ($apiUri.Scheme -ne 'https' -or $apiUri.Port -ne 5081) {
            throw 'The central API base URL is not HTTPS on the approved port 5081.'
        }
        $healthUri = [Uri]::new($apiUri, 'health/live').AbsoluteUri
        $response = Invoke-WebRequest -UseBasicParsing -Uri $healthUri -TimeoutSec 8
        if ($response.StatusCode -ne 200) {
            throw "MDGsmApi liveness returned HTTP $($response.StatusCode)."
        }
        $payload = $response.Content | ConvertFrom-Json
        if ($payload.product -ne 'MD-Gsm' -or $payload.status -ne 'alive' -or
            $payload.scope -ne 'process-liveness-only') {
            throw 'The liveness endpoint did not return the expected MD-Gsm process identity payload.'
        }

        $systemUri = [Uri]::new($apiUri, '/api/v1/system/info').AbsoluteUri
        $systemResponse = Invoke-WebRequest -UseBasicParsing -Uri $systemUri -TimeoutSec 8
        if ($systemResponse.StatusCode -ne 200) {
            throw "The independent system-info route returned HTTP $($systemResponse.StatusCode)."
        }
        $systemPayload = $systemResponse.Content | ConvertFrom-Json
        if ($systemPayload.data.product -ne 'MD-Gsm') {
            throw 'The independent system-info route did not identify MD-Gsm.'
        }

        $readyUri = [Uri]::new($apiUri, 'health/ready').AbsoluteUri
        $readyResponse = Invoke-WebRequest -UseBasicParsing -Uri $readyUri -TimeoutSec 10
        if ($readyResponse.StatusCode -ne 200) {
            throw "The API readiness endpoint returned HTTP $($readyResponse.StatusCode); the installer must not report success without PostgreSQL."
        }
        $readyPayload = $readyResponse.Content | ConvertFrom-Json
        if ($readyPayload.status -ne 'ready' -or $readyPayload.dependency -ne 'postgresql' -or
            $readyPayload.identity -ne 'verified' -or $readyPayload.serverMajor -ne 18) {
            throw 'The API readiness response did not prove PostgreSQL 18 runtime identity.'
        }

        # Two independent PowerShell client processes issue requests at the same
        # time. This proves the central HTTPS listener accepts concurrent clients.
        $parallelJobs = @(
            Start-Job -ScriptBlock {
                param($Target)
                (Invoke-WebRequest -UseBasicParsing -Uri $Target -TimeoutSec 12).StatusCode
            } -ArgumentList $healthUri
            Start-Job -ScriptBlock {
                param($Target)
                (Invoke-WebRequest -UseBasicParsing -Uri $Target -TimeoutSec 12).StatusCode
            } -ArgumentList $healthUri
        )
        try {
            $null = Wait-Job -Job $parallelJobs -Timeout 20
            if (@($parallelJobs | Where-Object { $_.State -ne 'Completed' }).Count -gt 0) {
                throw 'Two concurrent HTTPS clients did not both complete within 20 seconds.'
            }
            $parallelStatuses = @($parallelJobs | Receive-Job -ErrorAction Stop)
            if ($parallelStatuses.Count -ne 2 -or @($parallelStatuses | Where-Object { [int]$_ -ne 200 }).Count -gt 0) {
                throw 'The two concurrent HTTPS clients did not both receive HTTP 200.'
            }
        } finally {
            $parallelJobs | Remove-Job -Force -ErrorAction SilentlyContinue
        }

        $listeners = @(Get-NetTCPConnection -LocalPort ([int]$network.Port) -State Listen -ErrorAction Stop)
        if (-not ($listeners.OwningProcess -contains [uint32]$service.ProcessId)) {
            throw "HTTPS port $($network.Port) is not owned by the registered MDGsmApi service process (service PID $($service.ProcessId))."
        }
        if (-not ($listeners.LocalAddress -contains [string]$network.BindAddress)) {
            throw 'The HTTPS listener is not bound to the exact address selected from Windows network configuration.'
        }

        $legacyHttpListeners = @(Get-NetTCPConnection -LocalPort 5080 -State Listen -ErrorAction SilentlyContinue)
        if ($legacyHttpListeners.Count -gt 0) {
            throw 'The legacy HTTP API listener on port 5080 is still active; an HTTP downgrade path remains.'
        }

        $firewallRules = @(Get-NetFirewallRule -PolicyStore ActiveStore -Name 'MDGsmApiHttps5081' -ErrorAction SilentlyContinue)
        $firewallRule = if ($firewallRules.Count -eq 1) { $firewallRules[0] } else { $null }
        if ([bool]$network.RemoteAccessEnabled) {
            if ($null -eq $firewallRule) {
                $relatedRules = @(Get-NetFirewallRule -ErrorAction SilentlyContinue |
                    Where-Object { $_.Name -match 'MDGsm|MD-Gsm' -or $_.DisplayName -match 'MD-Gsm|MDGsm' } |
                    Select-Object -First 12 Name, DisplayName, Enabled, Direction, Action, Profile)
                $relatedSummary = ($relatedRules | ConvertTo-Json -Depth 4 -Compress)
                throw ('Remote HTTPS is configured but the exact MDGsmApiHttps5081 firewall rule is missing. ' +
                    'BindAddress=' + [string]$network.BindAddress +
                    '; NetworkCidr=' + [string]$network.NetworkCidr +
                    '; InterfaceAlias=' + [string]$network.InterfaceAlias +
                    '; WindowsProfile=' + [string]$network.WindowsProfile +
                    '; RelatedRules=' + $relatedSummary)
            }
            if ($firewallRule.Enabled -ne 'True' -or
                $firewallRule.Direction -ne 'Inbound' -or
                $firewallRule.Action -ne 'Allow' -or
                [string]$firewallRule.Profile -ne [string]$network.WindowsProfile) {
                throw ('The effective MDGsmApiHttps5081 firewall rule does not match the enabled inbound Allow profile. ' +
                    'Enabled=' + [string]$firewallRule.Enabled +
                    '; Direction=' + [string]$firewallRule.Direction +
                    '; Action=' + [string]$firewallRule.Action +
                    '; Profile=' + [string]$firewallRule.Profile +
                    '; ExpectedProfile=' + [string]$network.WindowsProfile)
            }
            if ($network.BindAddress -in @('127.0.0.1', '::1') -or
                [string]::IsNullOrWhiteSpace([string]$network.NetworkCidr)) {
                throw ('Remote HTTPS is enabled without a usable private bind address and CIDR. ' +
                    'BindAddress=' + [string]$network.BindAddress +
                    '; NetworkCidr=' + [string]$network.NetworkCidr)
            }
            $addressFilter = @()
            $addressFilterError = $null
            $addressFilterDeadline = [DateTime]::UtcNow.AddSeconds(8)
            do {
                try {
                    $addressFilter = @($firewallRule | Get-NetFirewallAddressFilter -PolicyStore ActiveStore -ErrorAction Stop)
                    $addressFilterError = $null
                } catch {
                    $addressFilter = @()
                    $addressFilterError = $_.Exception.Message
                }

                if ($addressFilter.Count -eq 1) { break }
                if ([DateTime]::UtcNow -lt $addressFilterDeadline) {
                    Start-Sleep -Milliseconds 200
                }
            } while ([DateTime]::UtcNow -lt $addressFilterDeadline)

            if ($addressFilter.Count -ne 1) {
                throw ('The effective ActiveStore firewall rule did not expose exactly one associated address filter after bounded readback retry. ' +
                    'LastError=' + [string]$addressFilterError)
            }
            $actualLocalRaw = @($addressFilter | ForEach-Object { $_.LocalAddress } | ForEach-Object { [string]$_ })
            $actualRemoteRaw = @($addressFilter | ForEach-Object { $_.RemoteAddress } | ForEach-Object { [string]$_ })
            $expectedLocalCanonical = ConvertTo-CanonicalIpv4Network -AddressSpecification ([string]$network.BindAddress)
            $expectedRemoteCanonical = ConvertTo-CanonicalIpv4Network -AddressSpecification ([string]$network.NetworkCidr)
            try {
                $actualLocalCanonical = @($actualLocalRaw | ForEach-Object {
                    ConvertTo-CanonicalIpv4Network -AddressSpecification $_
                } | Sort-Object -Unique)
                $actualRemoteCanonical = @($actualRemoteRaw | ForEach-Object {
                    ConvertTo-CanonicalIpv4Network -AddressSpecification $_
                } | Sort-Object -Unique)
            } catch {
                throw ("The HTTPS firewall address filter could not be normalized safely. " +
                    "ExpectedLocal=$expectedLocalCanonical; ActualLocalRaw=$($actualLocalRaw -join ', '); " +
                    "ExpectedRemote=$expectedRemoteCanonical; ActualRemoteRaw=$($actualRemoteRaw -join ', '); " +
                    "Reason=$($_.Exception.Message)")
            }

            # Require exactly one local host and one remote subnet. A correct
            # entry accompanied by Any or another broader range must still fail.
            if ($actualLocalCanonical.Count -ne 1 -or
                $actualLocalCanonical[0] -ne $expectedLocalCanonical -or
                $actualRemoteCanonical.Count -ne 1 -or
                $actualRemoteCanonical[0] -ne $expectedRemoteCanonical) {
                throw ("The HTTPS firewall scope is not exact. " +
                    "ExpectedLocal=$expectedLocalCanonical; ActualLocalRaw=$($actualLocalRaw -join ', '); " +
                    "ActualLocalCanonical=$($actualLocalCanonical -join ', '); " +
                    "ExpectedRemote=$expectedRemoteCanonical; ActualRemoteRaw=$($actualRemoteRaw -join ', '); " +
                    "ActualRemoteCanonical=$($actualRemoteCanonical -join ', ').")
            }
            $interfaceFilter = @($firewallRule | Get-NetFirewallInterfaceFilter -PolicyStore ActiveStore -ErrorAction Stop)
            if (-not (@($interfaceFilter.InterfaceAlias) -contains [string]$network.InterfaceAlias)) {
                throw 'The HTTPS firewall rule is not restricted to the detected Windows network interface.'
            }
            $portFilter = @($firewallRule | Get-NetFirewallPortFilter -PolicyStore ActiveStore -ErrorAction Stop)
            if ($portFilter.Count -ne 1 -or [string]$portFilter[0].LocalPort -ne '5081' -or
                [string]$portFilter[0].Protocol -ne 'TCP') {
                throw 'The HTTPS firewall rule is not limited to exactly TCP 5081.'
            }
            $applicationFilter = @($firewallRule | Get-NetFirewallApplicationFilter -PolicyStore ActiveStore -ErrorAction Stop)
            $expectedApiPath = [System.IO.Path]::GetFullPath((Join-Path $installDirectory 'Api\MDGsm.Api.exe'))
            if ($applicationFilter.Count -ne 1 -or
                [string]::Compare([System.IO.Path]::GetFullPath([string]$applicationFilter[0].Program),
                    $expectedApiPath, [System.StringComparison]::OrdinalIgnoreCase) -ne 0) {
                throw 'The HTTPS firewall rule is not restricted to exactly the installed MD-Gsm API executable.'
            }
        } else {
            if ($null -ne $firewallRule -or $network.BindAddress -ne '127.0.0.1' -or
                -not [string]::IsNullOrWhiteSpace([string]$network.NetworkCidr)) {
                throw 'Loopback fallback unexpectedly exposed a network firewall rule or non-loopback binding.'
            }
        }
    } catch {
        $diagnostics = Get-ServiceFailureDiagnostics $Phase
        Write-Host ("SERVICE HTTPS DIAGNOSTICS after phase '$Phase':" + [Environment]::NewLine + $diagnostics)
        throw "MDGsmApi HTTPS/readiness failed after phase '$Phase': $($_.Exception.Message)"
    }
    Write-Host ("PASS: MDGsmApi is running as LocalService after phase '$Phase' with verified HTTPS, PostgreSQL readiness and two concurrent clients.")
}
function Assert-DatabaseProvisioning([string] $Phase) {
    $pgService = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
    if ($null -eq $pgService -or $pgService.Status -ne 'Running') {
        throw "Managed PostgreSQL 18 is not running after '$Phase'."
    }

    $pgRoot = Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18'
    $psql = Join-Path $pgRoot 'bin\psql.exe'
    $postgresServiceRecord = Get-CimInstance Win32_Service -Filter "Name='MDGsmPostgreSQL18'" -ErrorAction Stop
    $expectedPgCtl = [System.IO.Path]::GetFullPath((Join-Path $pgRoot 'bin\pg_ctl.exe'))
    $expectedPgData = [System.IO.Path]::GetFullPath((Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18\data'))
    if ($postgresServiceRecord.State -ne 'Running' -or
        -not [string]::Equals(([string]$postgresServiceRecord.StartName).Trim(), 'NT AUTHORITY\LocalService', [StringComparison]::OrdinalIgnoreCase) -or
        [string]$postgresServiceRecord.PathName -notmatch [regex]::Escape($expectedPgCtl) -or
        [string]$postgresServiceRecord.PathName -notmatch [regex]::Escape($expectedPgData)) {
        throw 'PostgreSQL service must run as LocalService from the exact product pg_ctl executable and data directory.'
    }
    $pgServiceSidOutput = & (Join-Path $env:windir 'System32\sc.exe') showsid 'MDGsmPostgreSQL18' 2>&1
    if ($LASTEXITCODE -ne 0) { throw 'Windows did not return the PostgreSQL service SID.' }
    $pgServiceSidMatch = [regex]::Match(($pgServiceSidOutput -join [Environment]::NewLine), 'S-1-5-80-(?:[0-9]+-){4}[0-9]+')
    $pgServiceSidType = & (Join-Path $env:windir 'System32\sc.exe') qsidtype 'MDGsmPostgreSQL18' 2>&1
    if (-not $pgServiceSidMatch.Success -or $LASTEXITCODE -ne 0 -or -not (($pgServiceSidType -join ' ') -match '(?i)UNRESTRICTED')) {
        throw 'PostgreSQL service must have its dedicated unrestricted service SID enabled.'
    }
    $statePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
    $adminSecretPath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-admin.dpapi'
    $connectionFile = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
    $migrationCredentialFile = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Migration\migration-login.dpapi'
    foreach ($required in @($psql, $statePath, $adminSecretPath, $connectionFile, $migrationCredentialFile, $o46DbaTool)) {
        if (-not (Test-Path -LiteralPath $required -PathType Leaf)) {
            throw "A required central database provisioning file is missing after '$Phase'."
        }
    }

    $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    if ($state.Status -ne 'ready' -or $state.PostgreSqlMajor -ne 18 -or
        [string]$state.PostgreSqlFullVersion -ne '18.7' -or
        [string]$state.ServiceStartName -ne 'NT AUTHORITY\LocalService' -or
        $state.DatabaseName -ne 'mdgsm' -or $state.RuntimeLogin -ne 'mdgsm_api_runtime' -or
        [string]::IsNullOrWhiteSpace([string]$state.PostgreSqlSystemIdentifier) -or
        [string]$state.PostgreSqlSystemIdentifier -notmatch '^\d{10,20}$' -or
        [string]::IsNullOrWhiteSpace([string]$state.InstallationId) -or
        [string]$state.InstallationId -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$' -or
        [int]$state.ApplicationMigrationCount -ne 41 -or
        [int]$state.ApplicationMigrationMaxVersion -ne 51 -or
        [string]::IsNullOrWhiteSpace([string]$state.ApplicationMigrationsVerifiedAtUtc)) {
        throw "The central PostgreSQL state does not record the approved ready identity, immutable cluster ID and UUIDv7 InstallationId after '$Phase'."
    }
    if ($null -eq $script:initialInstallationId) {
        $script:initialInstallationId = [string]$state.InstallationId
    }
    elseif ([string]$state.InstallationId -cne [string]$script:initialInstallationId) {
        throw "The stable InstallationId changed during '$Phase'; Repair/reinstall must preserve it."
    }
    # Hash the protected connection blob itself; never hash the uninitialized local variable.
    $connectionHash = (Get-FileHash -LiteralPath $connectionFile -Algorithm SHA256).Hash
    if ($null -eq $script:initialRuntimeConnectionHash) {
        $script:initialRuntimeConnectionHash = $connectionHash
    } elseif ($connectionHash -ne $script:initialRuntimeConnectionHash) {
        throw "The protected API database credential changed during '$Phase'; Repair/Reinstall must preserve it."
    }
    $migrationCredentialPath = $migrationCredentialFile
    if (-not (Test-Path -LiteralPath $migrationCredentialPath -PathType Leaf)) {
        throw "The protected migration LOGIN credential is missing after '$Phase'."
    }
    $migrationCredentialHash = (Get-FileHash -LiteralPath $migrationCredentialPath -Algorithm SHA256).Hash
    if ($null -eq $script:initialMigrationCredentialHash) {
        $script:initialMigrationCredentialHash = $migrationCredentialHash
    } elseif ($migrationCredentialHash -ne $script:initialMigrationCredentialHash) {
        throw "The protected migration LOGIN credential changed during '$Phase'; Repair/Reinstall must preserve it."
    }

    $adminBundle = (Unprotect-TestSecret $adminSecretPath) | ConvertFrom-Json
    $connectionString = Unprotect-TestSecret $connectionFile
    $migrationPassword = Unprotect-TestSecret $migrationCredentialFile
    if ($migrationPassword -notmatch '^[A-Za-z0-9_-]{40,80}$') { throw 'The protected Setup migration credential is malformed.' }
    $migrationCredentialHash = (Get-FileHash -LiteralPath $migrationCredentialFile -Algorithm SHA256).Hash
    if ($null -eq $script:initialMigrationCredentialHash) {
        $script:initialMigrationCredentialHash = $migrationCredentialHash
    } elseif ($migrationCredentialHash -ne $script:initialMigrationCredentialHash) {
        throw 'The protected migration LOGIN credential changed during Repair/reinstall.'
    }
    $pattern = '^Host=127\.0\.0\.1;Port=(\d{4,5});Database=mdgsm;Username=mdgsm_api_runtime;Password=([A-Za-z0-9_-]{40,80});Timeout=15;Command Timeout=30;Pooling=true$'
    if ($connectionString -notmatch $pattern -or [int]$Matches[1] -ne [int]$state.Port) {
        throw "The protected API connection secret does not match the expected local product identity after '$Phase'."
    }
    $runtimePassword = $Matches[2]
    $adminPassword = [string]$adminBundle.SuperuserPassword
    if ([string]::IsNullOrWhiteSpace($adminPassword)) { throw 'The protected PostgreSQL maintenance credential is invalid.' }

    $oldPassword = $env:PGPASSWORD
    try {
        $env:PGPASSWORD = $adminPassword
        $listen = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c 'SHOW listen_addresses;'
        if ($LASTEXITCODE -ne 0 -or "$listen".Trim() -ne '127.0.0.1') {
            throw 'PostgreSQL is not restricted to IPv4 loopback.'
        }
        $actualDataDirectory = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c 'SHOW data_directory;'
        if ($LASTEXITCODE -ne 0 -or [System.IO.Path]::GetFullPath(([string]$actualDataDirectory).Trim().Replace('/', '\')).TrimEnd('\') -ne [System.IO.Path]::GetFullPath((Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18\data')).TrimEnd('\')) {
            throw 'PostgreSQL is not using the exact product-owned data directory.'
        }
        $actualSystemIdentifier = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c 'SELECT system_identifier::text FROM pg_control_system();'
        if ($LASTEXITCODE -ne 0 -or "$actualSystemIdentifier".Trim() -cne [string]$state.PostgreSqlSystemIdentifier) {
            throw 'The live PostgreSQL system identifier does not match the immutable installer state marker.'
        }
        $role = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c "SELECT (rolcanlogin AND NOT rolsuper AND NOT rolcreatedb AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls AND rolinherit)::text FROM pg_roles WHERE rolname='mdgsm_api_runtime';"
        if ($LASTEXITCODE -ne 0 -or "$role".Trim() -ne 'true') {
            throw 'The API LOGIN does not have the required least-privilege role attributes.'
        }
        $membershipState = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c "SELECT CASE WHEN count(*)=1 AND count(*) FILTER (WHERE p.rolname='mdgsm_runtime' AND m.inherit_option AND NOT m.set_option AND NOT m.admin_option)=1 THEN 'base-only' WHEN count(*)=2 AND count(*) FILTER (WHERE p.rolname='mdgsm_runtime' AND m.inherit_option AND NOT m.set_option AND NOT m.admin_option)=1 AND count(*) FILTER (WHERE p.rolname='mdgsm_bootstrap_executor' AND NOT m.inherit_option AND m.set_option AND NOT m.admin_option)=1 THEN 'base-plus-o46' ELSE 'invalid' END FROM pg_catalog.pg_auth_members m JOIN pg_catalog.pg_roles p ON p.oid=m.roleid JOIN pg_catalog.pg_roles u ON u.oid=m.member WHERE u.rolname='mdgsm_api_runtime';"
        if ($LASTEXITCODE -ne 0 -or "$membershipState".Trim() -notin @('base-only','base-plus-o46')) {
            throw 'The API LOGIN role-membership graph must be either the base runtime edge only or the exact additional O-46 SET-only edge.'
        }
        $o46ExecutorExists = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c "SELECT EXISTS(SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')::text;"
        $o46FunctionOwnerExists = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c "SELECT EXISTS(SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner')::text;"
        $o46SchemaExists = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT EXISTS(SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap')::text;"
        if ($LASTEXITCODE -ne 0) { throw 'The O-46 read-only identity preflight query failed.' }
        $o46PresentCount = 0
        foreach ($o46PresenceValue in @([string]$o46ExecutorExists, [string]$o46FunctionOwnerExists, [string]$o46SchemaExists)) {
            if ($o46PresenceValue.Trim() -eq 'true') { $o46PresentCount++ }
        }
        if (($o46PresentCount -eq 0 -and $membershipState.Trim() -ne 'base-only') -or
            ($o46PresentCount -eq 3 -and $membershipState.Trim() -ne 'base-plus-o46') -or
            ($o46PresentCount -notin @(0,3))) {
            throw 'O-46 role/schema/membership state is partial or inconsistent; installer verification fails closed.'
        }
        $runtimeGroupMembershipCount = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c "SELECT count(*)::text FROM pg_auth_members m JOIN pg_roles u ON u.oid=m.member WHERE u.rolname='mdgsm_runtime';"
        if ($LASTEXITCODE -ne 0 -or "$runtimeGroupMembershipCount".Trim() -ne '0') {
            throw 'The mdgsm_runtime group role has unexpected parent-role memberships.'
        }
        $apiLoginInboundMembershipCount = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c "SELECT count(*)::text FROM pg_auth_members m JOIN pg_roles granted ON granted.oid=m.roleid WHERE granted.rolname='mdgsm_api_runtime';"
        if ($LASTEXITCODE -ne 0 -or "$apiLoginInboundMembershipCount".Trim() -ne '0') {
            throw 'Another PostgreSQL role has been granted mdgsm_api_runtime.'
        }
        $runtimeGroupUnexpectedMemberCount = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d postgres -t -A -c "SELECT count(*)::text FROM pg_auth_members m JOIN pg_roles granted ON granted.oid=m.roleid JOIN pg_roles member ON member.oid=m.member WHERE granted.rolname='mdgsm_runtime' AND member.rolname <> 'mdgsm_api_runtime';"
        if ($LASTEXITCODE -ne 0 -or "$runtimeGroupUnexpectedMemberCount".Trim() -ne '0') {
            throw 'The mdgsm_runtime role has members other than mdgsm_api_runtime.'
        }
        $migrationHistory = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;"
        if ($LASTEXITCODE -ne 0 -or "$migrationHistory".Trim() -ne '41|51') {
            throw 'The installer did not apply all registered migrations through 0051.'
        }

        $coaStatusMatrix = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT count(*)::text || '|' || count(*) FILTER (WHERE account_status='INACTIVE')::text || '|' || count(*) FILTER (WHERE account_status='DRAFT')::text || '|' || count(*) FILTER (WHERE account_status='UNRESOLVED')::text || '|' || count(*) FILTER (WHERE account_status='ACTIVE')::text || '|' || count(*) FILTER (WHERE account_status='BLOCKED')::text || '|' || count(*) FILTER (WHERE account_status='RETIRED')::text || '|' || count(*) FILTER (WHERE posting_eligibility='BLOCKED' AND postable IS NOT TRUE AND direct_posting_allowed IS NOT TRUE)::text FROM accounting.coa_current_account_definitions;"
        if ($LASTEXITCODE -ne 0 -or "$coaStatusMatrix".Trim() -ne '81|0|0|0|81|0|0|81') {
            throw 'The installer must persist all 81 COA lifecycle statuses as ACTIVE while keeping every Posting state blocked.'
        }

        $schemaOwnerCount = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT count(*)::text FROM pg_catalog.pg_namespace n WHERE n.nspname IN ('identity','organization','accounting') AND pg_catalog.pg_get_userbyid(n.nspowner)='mdgsm_schema_owner';"
        if ($LASTEXITCODE -ne 0 -or "$schemaOwnerCount".Trim() -ne '3') { throw 'IdentityAccess, Organization and Accounting schemas are not owned by mdgsm_schema_owner.' }
        $migrationObjects = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT (to_regclass('organization.audit_outbox_events') IS NOT NULL AND to_regclass('organization.audit_outbox_delivery') IS NOT NULL AND to_regclass('accounting.initial_fiscal_period_receipts') IS NOT NULL AND to_regclass('identity.product_owner_bindings') IS NOT NULL)::text;"
        if ($LASTEXITCODE -ne 0 -or "$migrationObjects".Trim() -ne 'true') {
            throw 'The installed database is missing Organization Outbox, Accounting receipt or IdentityAccess owner-binding schema.'
        }
        $runtimeApplicationGrants = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT (has_schema_privilege('mdgsm_runtime','organization','USAGE') AND NOT has_schema_privilege('mdgsm_runtime','organization','CREATE') AND has_table_privilege('mdgsm_runtime','organization.audit_outbox_events','SELECT') AND has_table_privilege('mdgsm_runtime','organization.audit_outbox_events','INSERT') AND NOT has_table_privilege('mdgsm_runtime','organization.audit_outbox_events','UPDATE') AND has_schema_privilege('mdgsm_runtime','accounting','USAGE') AND NOT has_schema_privilege('mdgsm_runtime','accounting','CREATE') AND has_schema_privilege('mdgsm_runtime','identity','USAGE') AND NOT has_schema_privilege('mdgsm_runtime','identity','CREATE') AND NOT has_database_privilege('mdgsm_runtime','mdgsm','CREATE') AND has_table_privilege('mdgsm_runtime','accounting.fiscal_periods','INSERT') AND NOT has_table_privilege('mdgsm_runtime','accounting.fiscal_periods','UPDATE') AND has_table_privilege('mdgsm_runtime','identity.accounts','SELECT') AND NOT has_table_privilege('mdgsm_runtime','identity.accounts','INSERT'))::text;"
        if ($LASTEXITCODE -ne 0 -or "$runtimeApplicationGrants".Trim() -ne 'true') {
            throw 'Least-privilege IdentityAccess/Organization/Accounting Runtime ACL verification failed.'
        }
        $env:PGPASSWORD = $migrationPassword
        $migrationIdentity = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U migration_runner -d mdgsm -t -A -c "SELECT session_user || '|' || current_user || '|' || current_database() || '|' || (current_setting('server_version_num')::integer / 10000)::text;"
        if ($LASTEXITCODE -ne 0 -or (@($migrationIdentity) -join '').Trim() -ne 'migration_runner|migration_runner|mdgsm|18') {
            throw 'The protected migration LOGIN failed its live PostgreSQL identity proof.'
        }

        $env:PGPASSWORD = $runtimePassword
        # inet_server_addr() is inet and its text form can include a /32 mask.
        # host() returns only the address, matching the API readiness query.
        $identity = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U mdgsm_api_runtime -d mdgsm -t -A -c "SELECT session_user || '|' || current_user || '|' || current_database() || '|' || (current_setting('server_version_num')::integer / 10000)::text || '|' || host(inet_server_addr());"
        $identityExitCode = $LASTEXITCODE
        $identityText = (@($identity) -join '').Trim()
        $expectedIdentity = 'mdgsm_api_runtime|mdgsm_api_runtime|mdgsm|18|127.0.0.1'
        if ($identityExitCode -ne 0 -or $identityText -ne $expectedIdentity) {
            $observedIdentity = if ([string]::IsNullOrWhiteSpace($identityText)) { '(empty)' } else { $identityText }
            throw "The API PostgreSQL LOGIN failed the exact identity, version and loopback proof. ExitCode=$identityExitCode; observed='$observedIdentity'."
        }
    }
    finally {
        if ($null -eq $oldPassword) { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue }
        else { $env:PGPASSWORD = $oldPassword }
        $runtimePassword = $null
        $migrationPassword = $null
        $adminPassword = $null
        $connectionString = $null
        $adminBundle = $null
    }

    $migrationSecretAcl = Get-Acl -LiteralPath $migrationCredentialFile
    $expectedMigrationSids = @([string]$state.ProvisioningAdminSid, 'S-1-5-18')
    $seenMigrationSids = @{}
    if (-not $migrationSecretAcl.AreAccessRulesProtected -or @($migrationSecretAcl.Access).Count -ne 2) {
        throw 'The migration DPAPI credential ACL must be protected and contain exactly two explicit principals.'
    }
    foreach ($rule in $migrationSecretAcl.Access) {
        $sid = $rule.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value
        if ($sid -notin $expectedMigrationSids -or
            $rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow -or
            $rule.IsInherited -or
            [int]$rule.FileSystemRights -ne [int][System.Security.AccessControl.FileSystemRights]::FullControl) {
            throw 'The migration DPAPI credential ACL contains an unexpected principal or right.'
        }
        $seenMigrationSids[$sid] = $true
    }
    if (-not $seenMigrationSids.ContainsKey([string]$state.ProvisioningAdminSid) -or
        -not $seenMigrationSids.ContainsKey('S-1-5-18')) {
        throw 'The migration DPAPI credential ACL must be restricted to the original Setup administrator and SYSTEM.'
    }
    $secretAcl = Get-Acl -LiteralPath $connectionFile
    $identities = @($secretAcl.Access | ForEach-Object { $_.IdentityReference.Value })
    if (-not ($identities -contains 'NT SERVICE\MDGsmApi') -or
        ($identities -match 'BUILTIN\\Users|Everyone|Authenticated Users').Count -gt 0) {
        throw 'The protected API connection file ACL does not restrict access to the exact service SID.'
    }

    $collectorPath = Join-Path $installDirectory 'Export-MDGsmCentralPostgreSqlReadOnlyAttestation.ps1'
    if (-not (Test-Path -LiteralPath $collectorPath -PathType Leaf)) {
        throw 'The API-login read-only PostgreSQL catalog attestation tool was not included in the central installer.'
    }
    $attestationDirectory = Join-Path $env:ProgramData 'MD-Gsm\Attestations'
    $attestationPath = Join-Path $attestationDirectory ('ci-readonly-' + $Phase + '-' + [Guid]::NewGuid().ToString('N') + '.json')
    try {
        $collectorOutput = & $powerShell51 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $collectorPath -OutputPath $attestationPath 2>&1
        $collectorExitCode = $LASTEXITCODE
        if ($collectorExitCode -ne 0 -or -not (Test-Path -LiteralPath $attestationPath -PathType Leaf)) {
            throw ('The API-login read-only catalog attestation failed (exit ' + $collectorExitCode + '). ' + (@($collectorOutput) -join ' '))
        }
        $attestation = Get-Content -LiteralPath $attestationPath -Raw | ConvertFrom-Json
        if ($attestation.evidenceScope -ne 'HOST_LOCAL_INSTALLATION_READ_ONLY_ATTESTATION' -or
            $attestation.database.evidenceScope -ne 'API_LOGIN_READ_ONLY_CATALOG' -or
            $attestation.database.transactionReadOnly -ne 'on' -or
            $attestation.database.identity.session_user -ne 'mdgsm_api_runtime' -or
            $attestation.database.identity.current_user -ne 'mdgsm_api_runtime' -or
            $attestation.database.identity.database -ne 'mdgsm' -or
            ([int]$attestation.database.identity.server_version_num -lt 180000 -or [int]$attestation.database.identity.server_version_num -ge 190000) -or
            $attestation.database.identity.server_address -ne '127.0.0.1' -or
            [int]$attestation.database.identity.server_port -ne [int]$state.Port) {
            throw 'The read-only attestation did not capture the exact approved API LOGIN identity and transaction-read-only state.'
        }
        if ([string]$attestation.installerState.postgreSqlSystemIdentifier -cne [string]$state.PostgreSqlSystemIdentifier -or
            [string]$attestation.onDiskClusterIdentity.systemIdentifier -cne [string]$state.PostgreSqlSystemIdentifier -or
            [string]$attestation.onDiskClusterIdentity.method -cne 'pg_controldata' -or
            [string]$attestation.onDiskClusterIdentity.dataDirectory -cne (Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18\data')) {
            throw 'The read-only attestation does not independently verify the immutable on-disk PostgreSQL cluster identity.'
        }
        $o46Capabilities = $attestation.database.effective_bootstrap_capabilities
        if ([string]$o46Capabilities.o46_authorization_state -notin @('UNINITIALIZED','PROVISIONED_NO_ROUTINES','ROUTINES_PRESENT')) {
            throw 'The read-only attestation reports O-46 authorization drift or an invalid partial state.'
        }
        if ([string]$o46Capabilities.o46_authorization_state -eq 'UNINITIALIZED' -and
            ($membershipState.Trim() -ne 'base-only' -or
             [bool]$o46Capabilities.executor_role_exists -or
             [bool]$o46Capabilities.function_owner_role_exists -or
             [bool]$o46Capabilities.identity_bootstrap_schema_exists)) {
            throw 'An uninitialized O-46 state must not contain O-46 roles, schema, or API role edge.'
        }
        if ([string]$o46Capabilities.o46_authorization_state -in @('PROVISIONED_NO_ROUTINES','ROUTINES_PRESENT') -and
            ($membershipState.Trim() -ne 'base-plus-o46' -or
             -not [bool]$o46Capabilities.executor_role_attributes_exact -or
             -not [bool]$o46Capabilities.function_owner_role_attributes_exact -or
             -not [bool]$o46Capabilities.api_runtime_role_attributes_exact -or
             -not [bool]$o46Capabilities.runtime_group_role_attributes_exact -or
             -not [bool]$o46Capabilities.api_runtime_base_membership_exact -or
             -not [bool]$o46Capabilities.api_executor_membership_exact -or
             -not [bool]$o46Capabilities.api_executor_set_capability -or
             [bool]$o46Capabilities.api_executor_inherited_usage -or
             -not [bool]$o46Capabilities.schema_owner_is_function_owner -or
             -not [bool]$o46Capabilities.executor_schema_usage -or
             [bool]$o46Capabilities.executor_schema_create -or
             [bool]$o46Capabilities.runtime_schema_usage -or
             [bool]$o46Capabilities.migration_runner_schema_usage -or
             -not [bool]$o46Capabilities.schema_acl_exact -or
             -not [bool]$o46Capabilities.executor_has_no_direct_relation_privileges -or
             -not [bool]$o46Capabilities.executor_has_no_sequence_privileges -or
             -not [bool]$o46Capabilities.function_owner_default_acl_clean -or
             -not [bool]$o46Capabilities.o46_membership_graph_exact)) {
            throw 'The read-only O-46 catalog evidence does not satisfy the exact v0.6 role, membership, schema and executor capability boundary.'
        }
        if ([string]$o46Capabilities.o46_authorization_state -eq 'ROUTINES_PRESENT' -and
            -not [bool]$o46Capabilities.routine_set_contract_exact) {
            throw 'The O-46 routine set is present but its function-owner/SECURITY DEFINER/EXECUTE contract is invalid.'
        }
        if ([string]$o46Capabilities.o46_authorization_state -eq 'PROVISIONED_NO_ROUTINES' -and
            ([bool]$o46Capabilities.issue_routine_exists -or [bool]$o46Capabilities.claim_routine_exists)) {
            throw 'The provisioned-no-routines state unexpectedly contains one of the O-46 routines.'
        }
        $postgresDataRootAcl = $attestation.postgresqlDataRootAcl
        $expectedPgCtlPath = [System.IO.Path]::GetFullPath((Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18\bin\pg_ctl.exe'))
        $expectedPgDataDirectory = [System.IO.Path]::GetFullPath((Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18\data'))
        if ($attestation.postgresqlService.state -ne 'Running' -or
            -not [string]::Equals(([string]$attestation.postgresqlService.startName).Trim(), 'NT AUTHORITY\LocalService', [StringComparison]::OrdinalIgnoreCase) -or
            [string]$attestation.postgresqlService.serviceSid -ne [string]$postgresDataRootAcl.serviceAccountSid -or
            [string]$attestation.postgresqlService.serviceSidType -notmatch '(?i)UNRESTRICTED' -or
            [string]$attestation.postgresqlService.serviceBinaryPath -notmatch [regex]::Escape($expectedPgCtlPath) -or
            [string]$attestation.postgresqlService.serviceBinaryPath -notmatch [regex]::Escape($expectedPgDataDirectory)) {
            throw 'The read-only attestation did not prove the live PostgreSQL LocalService identity, dedicated SID, binary and data-directory binding.'
        }

        if ([string]$attestation.protectedConnectionFileOwnerSid -cne [string]$state.ProvisioningAdminSid) {
            throw 'The read-only attestation does not match the original provisioning administrator that owns the protected API credential file.'
        }

        $connectionFileAces = @($attestation.protectedConnectionFileAcl)
        $connectionServiceSid = [string]$attestation.windowsService.serviceSid
        $connectionServiceAces = @($connectionFileAces | Where-Object { [string]$_.sid -eq $connectionServiceSid })
        $connectionSystemAces = @($connectionFileAces | Where-Object { [string]$_.sid -eq 'S-1-5-18' })
        $connectionInstallerAces = @($connectionFileAces | Where-Object { [string]$_.sid -eq [string]$state.ProvisioningAdminSid })
        $expectedConnectionReadMask = [int][System.Security.AccessControl.FileSystemRights]::Read -bor
            [int][System.Security.AccessControl.FileSystemRights]::Synchronize
        $expectedConnectionFullControlMask = [int][System.Security.AccessControl.FileSystemRights]::FullControl
        if ($connectionFileAces.Count -ne 3 -or
            $connectionServiceAces.Count -ne 1 -or $connectionSystemAces.Count -ne 1 -or $connectionInstallerAces.Count -ne 1 -or
            [string]$connectionServiceAces[0].rights -ne 'Read' -or
            [int]$connectionServiceAces[0].rightsMask -ne $expectedConnectionReadMask -or
            [string]$connectionSystemAces[0].rights -ne 'FullControl' -or
            [int]$connectionSystemAces[0].rightsMask -ne $expectedConnectionFullControlMask -or
            [string]$connectionInstallerAces[0].rights -ne 'FullControl' -or
            [int]$connectionInstallerAces[0].rightsMask -ne $expectedConnectionFullControlMask -or
            @($connectionFileAces | Where-Object { [bool]$_.inherited }).Count -ne 0) {
            throw 'The protected API connection file ACL must be exactly three explicit entries: service Read, SYSTEM and original installer FullControl.'
        }

        $privacyHmacKeyPath = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api') 'identityaccess-privacy-hmac.dpapi'
        $privacyHmacKeyAces = @($attestation.identityAccessPrivacyHmacKeyFileAcl)
        $privacyHmacKeyServiceAces = @($privacyHmacKeyAces | Where-Object { [string]$_.sid -eq $connectionServiceSid })
        $privacyHmacKeySystemAces = @($privacyHmacKeyAces | Where-Object { [string]$_.sid -eq 'S-1-5-18' })
        $privacyHmacKeyInstallerAces = @($privacyHmacKeyAces | Where-Object { [string]$_.sid -eq [string]$state.ProvisioningAdminSid })
        if (-not (Test-Path -LiteralPath $privacyHmacKeyPath -PathType Leaf) -or
            [string]$attestation.identityAccessPrivacyHmacKeyStatus -cne 'VALID_256_BIT' -or
            [string]$attestation.identityAccessPrivacyHmacKeyOwnerSid -cne [string]$state.ProvisioningAdminSid -or
            $privacyHmacKeyAces.Count -ne 3 -or
            $privacyHmacKeyServiceAces.Count -ne 1 -or $privacyHmacKeySystemAces.Count -ne 1 -or $privacyHmacKeyInstallerAces.Count -ne 1 -or
            [string]$privacyHmacKeyServiceAces[0].rights -ne 'Read' -or
            [int]$privacyHmacKeyServiceAces[0].rightsMask -ne $expectedConnectionReadMask -or
            [string]$privacyHmacKeySystemAces[0].rights -ne 'FullControl' -or
            [int]$privacyHmacKeySystemAces[0].rightsMask -ne $expectedConnectionFullControlMask -or
            [string]$privacyHmacKeyInstallerAces[0].rights -ne 'FullControl' -or
            [int]$privacyHmacKeyInstallerAces[0].rightsMask -ne $expectedConnectionFullControlMask -or
            @($privacyHmacKeyAces | Where-Object { [bool]$_.inherited }).Count -ne 0) {
            throw 'The protected IdentityAccess privacy HMAC key must be a validated 256-bit DPAPI secret with the exact service Read / SYSTEM and original installer FullControl ACL.'
        }

        $dataRootAces = @($postgresDataRootAcl.accessControlEntries)
        $installerAces = @($dataRootAces | Where-Object { [string]$_.sid -eq [string]$state.ProvisioningAdminSid })
        $systemAces = @($dataRootAces | Where-Object { [string]$_.sid -eq 'S-1-5-18' })
        $serviceAces = @($dataRootAces | Where-Object { [string]$_.sid -eq [string]$postgresDataRootAcl.serviceAccountSid })
        $expectedServiceRightsMask = [int][System.Security.AccessControl.FileSystemRights]::Modify -bor
            [int][System.Security.AccessControl.FileSystemRights]::Synchronize
        if ([string]$postgresDataRootAcl.path -cne (Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18') -or
            [string]$postgresDataRootAcl.ownerSid -cne [string]$state.ProvisioningAdminSid -or
            [bool]$postgresDataRootAcl.serviceAccountIsLocalAdministrator -or
            $dataRootAces.Count -ne 3 -or
            $installerAces.Count -ne 1 -or $systemAces.Count -ne 1 -or $serviceAces.Count -ne 1 -or
            [string]$installerAces[0].rights -ne 'FullControl' -or
            [string]$systemAces[0].rights -ne 'FullControl' -or
            [string]$serviceAces[0].rights -ne 'Modify' -or
            [int]$serviceAces[0].rightsMask -ne $expectedServiceRightsMask -or
            @($dataRootAces | Where-Object { [bool]$_.inherited }).Count -ne 0) {
            throw 'The read-only attestation did not prove the exact PostgreSQL data-root owner and three-entry protected ACL.'
        }

        $dataDirectoryAcl = $attestation.postgresqlDataDirectoryAcl
        $dataDirectoryAces = @($dataDirectoryAcl.accessControlEntries)
        $dataDirectoryInstallerAces = @($dataDirectoryAces | Where-Object { [string]$_.sid -eq [string]$state.ProvisioningAdminSid })
        $dataDirectorySystemAces = @($dataDirectoryAces | Where-Object { [string]$_.sid -eq 'S-1-5-18' })
        $dataDirectoryServiceAces = @($dataDirectoryAces | Where-Object { [string]$_.sid -eq [string]$postgresDataRootAcl.serviceAccountSid })
        if ([string]$dataDirectoryAcl.path -cne (Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18\data') -or
            [string]$dataDirectoryAcl.ownerSid -cne [string]$state.ProvisioningAdminSid -or
            $dataDirectoryAces.Count -ne 3 -or
            $dataDirectoryInstallerAces.Count -ne 1 -or $dataDirectorySystemAces.Count -ne 1 -or $dataDirectoryServiceAces.Count -ne 1 -or
            [string]$dataDirectoryInstallerAces[0].rights -ne 'FullControl' -or
            [string]$dataDirectorySystemAces[0].rights -ne 'FullControl' -or
            [string]$dataDirectoryServiceAces[0].rights -ne 'Modify' -or
            [int]$dataDirectoryServiceAces[0].rightsMask -ne $expectedServiceRightsMask -or
            @($dataDirectoryAces | Where-Object { [bool]$_.inherited }).Count -ne 0) {
            throw 'The PostgreSQL cluster data-directory DACL must match the exact installer/SYSTEM/service SID permission contract.'
        }

        $attestationText = Get-Content -LiteralPath $attestationPath -Raw
        if ($attestationText -match '(?i)Password=|PGPASSWORD=|cluster-admin\.dpapi|database-connection\.dpapi') {
            throw 'The read-only attestation unexpectedly contains credential or secret-file material.'
        }
        Write-Host 'PASS: API LOGIN read-only catalog attestation verified session_user/current_user, PostgreSQL version/database, schema/relation/function ACL inventory and transaction_read_only=on.'
    }
    finally {
        if (Test-Path -LiteralPath $attestationPath) {
            Remove-Item -LiteralPath $attestationPath -Force -ErrorAction SilentlyContinue
        }
    }

    $apiSettings = Get-Content -LiteralPath (Join-Path $installDirectory 'Api\appsettings.Production.json') -Raw
    if ($apiSettings -match 'Password=|mdgsm_api_runtime.{0,30}Password') {
        throw 'The API checked-in production configuration contains a database credential.'
    }
    $migrationProvisioningProof = Join-Path $PSScriptRoot 'Test-MDGsmApplicationMigrationProvisioning.ps1'
    if (-not (Test-Path -LiteralPath $migrationProvisioningProof -PathType Leaf)) {
        throw 'The Windows real-migration provisioning proof script is missing.'
    }
    & $migrationProvisioningProof -Phase $Phase
    Write-Host ("PASS: PostgreSQL 18.7 identity, application migrations, migration_runner → mdgsm_schema_owner, API LOGIN/membership, protected secret preservation, read-only catalog export and exact service/DACL checks verified after '$Phase'.")
}

function Unprotect-TestSecret([string] $Path) {
    $cipher = [System.IO.File]::ReadAllBytes($Path)
    $plain = $null
    try {
        $plain = [System.Security.Cryptography.ProtectedData]::Unprotect(
            $cipher, $null, [System.Security.Cryptography.DataProtectionScope]::LocalMachine)
        return [System.Text.Encoding]::UTF8.GetString($plain)
    }
    finally {
        [System.Array]::Clear($cipher, 0, $cipher.Length)
        if ($null -ne $plain) { [System.Array]::Clear($plain, 0, $plain.Length) }
    }
}

function Invoke-SystemUninstaller([string] $Phase) {
    if (-not (Test-Path -LiteralPath $uninstaller -PathType Leaf)) {
        throw "Inno Setup uninstaller was not found during phase '$Phase'."
    }
    $process = Start-Process -FilePath $uninstaller -ArgumentList '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' -Wait -PassThru
    if ($null -eq $process -or $process.ExitCode -ne 0) {
        $code = if ($null -eq $process) { 'no-process-result' } else { [string]$process.ExitCode }
        throw "Uninstaller phase '$Phase' failed with exit code $code."
    }

    $deadline = (Get-Date).AddSeconds(30)
    do {
        Start-Sleep -Milliseconds 500
        $service = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
    } while ($null -ne $service -and (Get-Date) -lt $deadline)
    if ($null -ne $service) { throw "Windows service registration remains after uninstall phase '$Phase'." }
    if (Test-Path -LiteralPath $installDirectory) { throw "Program Files directory remains after uninstall phase '$Phase'." }
    Write-Host ("PASS: service and Program Files removed during phase '" + $Phase + "'.")
}

function Invoke-ExpectedImporterFailure([string] $ImporterPath, [string] $BundlePath, [string] $InstallDirectory, [string] $Label) {
    $null = & $powerShell51 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $ImporterPath -ConnectionFile $BundlePath -InstallDirectory $InstallDirectory 2>&1
    $exitCode = $LASTEXITCODE
    if ($exitCode -eq 0) {
        throw "The client trust importer accepted a negative certificate case: $Label."
    }
    Write-Host ("PASS: client trust importer rejected " + $Label + ".")
}

function Assert-DefaultTlsRejected([string] $Uri, [string] $Label) {
    $client = [System.Net.Http.HttpClient]::new()
    $client.Timeout = [TimeSpan]::FromSeconds(6)
    $response = $null
    $failure = $null
    try {
        $response = $client.GetAsync($Uri).GetAwaiter().GetResult()
    } catch {
        $failure = $_.Exception
    } finally {
        if ($null -ne $response) { $response.Dispose() }
        $client.Dispose()
    }

    if ($null -eq $failure) {
        throw "The platform TLS client accepted $Label; certificate validation may have been bypassed."
    }
    Write-Host ("PASS: platform TLS validation rejected " + $Label + ".")
}

function Assert-ApiTlsLoaderFailsClosed([string] $Thumbprint, [string] $ExpectedText, [string] $Label) {
    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $originalConfig = [System.IO.File]::ReadAllText($networkConfigPath, [System.Text.Encoding]::UTF8)
    $log = Join-Path $env:TEMP ('MD-Gsm-TlsLoader-' + [Guid]::NewGuid().ToString('N') + '.log')
    $temporaryConfig = $networkConfigPath + '.test-tmp'
    $process = $null
    try {
        $config = $originalConfig | ConvertFrom-Json
        $config.Network.CertificateThumbprint = $Thumbprint
        [System.IO.File]::WriteAllText($temporaryConfig, ($config | ConvertTo-Json -Depth 8), [System.Text.UTF8Encoding]::new($false))
        Move-Item -LiteralPath $temporaryConfig -Destination $networkConfigPath -Force

        $apiExe = Join-Path $env:ProgramFiles 'MD-Gsm\Api\MDGsm.Api.exe'
        $process = Start-Process -FilePath $apiExe -PassThru -RedirectStandardOutput $log -RedirectStandardError ($log + '.err')
        # A cold Windows runner can take longer than the old 12-second bound to
        # initialize the certificate provider. A timeout is inconclusive; it is
        # not evidence that the API accepted the invalid certificate.
        $startupTimeoutMilliseconds = 45000
        if (-not $process.WaitForExit($startupTimeoutMilliseconds)) {
            $processId = $process.Id
            Stop-Process -Id $processId -Force -ErrorAction SilentlyContinue
            $null = $process.WaitForExit(5000)

            $timeoutOutput = ''
            if (Test-Path -LiteralPath $log) { $timeoutOutput += Get-Content -LiteralPath $log -Raw }
            if (Test-Path -LiteralPath ($log + '.err')) { $timeoutOutput += Get-Content -LiteralPath ($log + '.err') -Raw }
            if ($timeoutOutput.Length -gt 4096) {
                $timeoutOutput = $timeoutOutput.Substring($timeoutOutput.Length - 4096)
            }
            throw ("API TLS rejection probe timed out after 45 seconds for " + $Label +
                "; fail-closed startup was not confirmed. ProcessId=" + $processId +
                "; output=" + $timeoutOutput)
        }

        $combinedOutput = ''
        if (Test-Path -LiteralPath $log) { $combinedOutput += Get-Content -LiteralPath $log -Raw }
        if (Test-Path -LiteralPath ($log + '.err')) { $combinedOutput += Get-Content -LiteralPath ($log + '.err') -Raw }
        if ($process.ExitCode -eq 0 -or $combinedOutput -notlike ('*' + $ExpectedText + '*')) {
            throw ("API TLS certificate loader did not fail closed for " + $Label + ". ExitCode=" + $process.ExitCode + "; output=" + $combinedOutput)
        }
        Write-Host ("PASS: API startup rejected " + $Label + " before opening its HTTPS listener.")
    } finally {
        if ($null -ne $process) {
            try {
                $process.Refresh()
                if (-not $process.HasExited) {
                    Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
                    $null = $process.WaitForExit(5000)
                }
            } catch {
                # The child may have exited between Refresh() and HasExited.
            }
            $process.Dispose()
        }
        if (Test-Path -LiteralPath $temporaryConfig) { Remove-Item -LiteralPath $temporaryConfig -Force -ErrorAction SilentlyContinue }
        [System.IO.File]::WriteAllText($networkConfigPath, $originalConfig, [System.Text.UTF8Encoding]::new($false))
        Remove-Item -LiteralPath $log -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath ($log + '.err') -Force -ErrorAction SilentlyContinue
    }
}

function Invoke-TlsNegativeProbes([string] $RootThumbprint) {
    $rootCertificate = Get-Item -LiteralPath ("Cert:\LocalMachine\My\" + $RootThumbprint) -ErrorAction Stop
    if (-not $rootCertificate.HasPrivateKey) {
        throw 'The server root CA signing key is not available for disposable TLS negative probes.'
    }

    $temporaryMachineThumbprints = [System.Collections.Generic.List[string]]::new()
    $temporaryUserThumbprints = [System.Collections.Generic.List[string]]::new()
    try {
        $wrongNameCertificate = New-SelfSignedCertificate -Type SSLServerAuthentication -Subject 'CN=wrong-host.invalid' -DnsName 'wrong-host.invalid' -Signer $rootCertificate -CertStoreLocation Cert:\LocalMachine\My -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA256 -KeyExportPolicy Exportable -NotAfter (Get-Date).AddDays(30)
        $temporaryMachineThumbprints.Add($wrongNameCertificate.Thumbprint)
        Assert-ApiTlsLoaderFailsClosed $wrongNameCertificate.Thumbprint 'subject alternative name does not match' 'a trusted TLS certificate with the wrong server identity'
        $wrongNameServer = [MDGsmIntegration.TemporaryTlsServer]::new([System.Net.IPAddress]::Loopback, $wrongNameCertificate)
        try {
            Assert-DefaultTlsRejected ('https://127.0.0.1:{0}/health/live' -f $wrongNameServer.Port) 'a trusted certificate with a mismatched host name'
        } finally {
            $wrongNameServer.Dispose()
        }

        $sha1LeafCertificate = New-SelfSignedCertificate -Type SSLServerAuthentication -Subject 'CN=127.0.0.1' -Signer $rootCertificate -CertStoreLocation Cert:\LocalMachine\My -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA1 -KeyExportPolicy Exportable -NotAfter (Get-Date).AddDays(30) -TextExtension @('2.5.29.17={text}IPAddress=127.0.0.1')
        $temporaryMachineThumbprints.Add($sha1LeafCertificate.Thumbprint)
        Assert-ApiTlsLoaderFailsClosed $sha1LeafCertificate.Thumbprint 'signature algorithm is not SHA-256 with RSA' 'a SHA-1-signed TLS server certificate'

        $expiredLeafCertificate = New-SelfSignedCertificate -Type SSLServerAuthentication -Subject 'CN=127.0.0.1' -Signer $rootCertificate -CertStoreLocation Cert:\LocalMachine\My -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 -KeyExportPolicy Exportable -NotBefore (Get-Date).AddDays(-30) -NotAfter (Get-Date).AddDays(-1) -TextExtension @('2.5.29.17={text}IPAddress=127.0.0.1')
        $temporaryMachineThumbprints.Add($expiredLeafCertificate.Thumbprint)
        Assert-ApiTlsLoaderFailsClosed $expiredLeafCertificate.Thumbprint 'configured API TLS certificate is not currently valid' 'an expired machine-store server certificate'
        Assert-ApiTlsLoaderFailsClosed ('0000000000000000000000000000000000000000') 'configured API TLS certificate is missing or ambiguous' 'a missing machine-store certificate thumbprint'
        $expiredServer = [MDGsmIntegration.TemporaryTlsServer]::new([System.Net.IPAddress]::Loopback, $expiredLeafCertificate)
        try {
            Assert-DefaultTlsRejected ('https://127.0.0.1:{0}/health/live' -f $expiredServer.Port) 'an expired TLS server certificate'
        } finally {
            $expiredServer.Dispose()
        }

        $untrustedCertificate = New-SelfSignedCertificate -Type SSLServerAuthentication -Subject 'CN=127.0.0.1' -CertStoreLocation Cert:\CurrentUser\My -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 -KeyExportPolicy Exportable -NotAfter (Get-Date).AddDays(30) -TextExtension @('2.5.29.17={text}IPAddress=127.0.0.1')
        $temporaryUserThumbprints.Add($untrustedCertificate.Thumbprint)
        $untrustedServer = [MDGsmIntegration.TemporaryTlsServer]::new([System.Net.IPAddress]::Loopback, $untrustedCertificate)
        try {
            Assert-DefaultTlsRejected ('https://127.0.0.1:{0}/health/live' -f $untrustedServer.Port) 'a self-signed certificate that is not trusted'
        } finally {
            $untrustedServer.Dispose()
        }

        $probeListener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
        $probeListener.Start()
        $closedPort = ([System.Net.IPEndPoint]$probeListener.LocalEndpoint).Port
        $probeListener.Stop()
        Assert-DefaultTlsRejected ('https://127.0.0.1:{0}/health/live' -f $closedPort) 'a disconnected API endpoint'
    } finally {
        foreach ($thumbprint in $temporaryMachineThumbprints) {
            Remove-Item -LiteralPath ("Cert:\LocalMachine\My\" + $thumbprint) -Force -ErrorAction SilentlyContinue
        }
        foreach ($thumbprint in $temporaryUserThumbprints) {
            Remove-Item -LiteralPath ("Cert:\CurrentUser\My\" + $thumbprint) -Force -ErrorAction SilentlyContinue
        }
    }
}

function Assert-ProductionRequiresHttpsConfiguration {
    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $hiddenConfigPath = $networkConfigPath + '.production-negative-test'
    $apiExe = Join-Path $installDirectory 'Api\MDGsm.Api.exe'
    $stdoutPath = Join-Path $env:TEMP 'MD-Gsm-NoNetworkConfig.stdout.log'
    $stderrPath = Join-Path $env:TEMP 'MD-Gsm-NoNetworkConfig.stderr.log'
    $oldEnvironment = $env:ASPNETCORE_ENVIRONMENT
    $oldDotnetEnvironment = $env:DOTNET_ENVIRONMENT
    $networkEnvironmentNames = @(
        'Network__Mode',
        'Network__BindAddress',
        'Network__Port',
        'Network__ServerName',
        'Network__CertificateThumbprint',
        'Network__RootCaThumbprint',
        'Network__ApiBaseUrl',
        'Network__RemoteAccessEnabled',
        'Network__InterfaceAlias',
        'Network__NetworkCidr',
        'Network__WindowsProfile'
    )
    $oldNetworkEnvironment = @{}
    foreach ($name in $networkEnvironmentNames) {
        $existingValue = Get-Item -Path ('Env:' + $name) -ErrorAction SilentlyContinue
        $oldNetworkEnvironment[$name] = [pscustomobject]@{
            Present = ($null -ne $existingValue)
            Value = if ($null -eq $existingValue) { $null } else { [string]$existingValue.Value }
        }
    }

    $networkTaskNames = @(
        'MD-Gsm Setup Network Reconcile',
        'MD-Gsm API TLS Certificate Renewal'
    )
    $networkTaskStates = @()
    foreach ($taskName in $networkTaskNames) {
        $task = Get-ScheduledTask -TaskName $taskName -ErrorAction Stop
        $networkTaskStates += [pscustomobject]@{
            Name = $taskName
            WasEnabled = [bool]$task.Settings.Enabled
        }
    }

    try {
        Stop-Service -Name $serviceName -Force
        $deadline = (Get-Date).AddSeconds(30)
        do {
            Start-Sleep -Milliseconds 500
            $service = Get-Service -Name $serviceName
        } while ($service.Status -ne 'Stopped' -and (Get-Date) -lt $deadline)
        if ($service.Status -ne 'Stopped') {
            throw 'Could not stop the API before the production no-network-config test.'
        }

        # Both SYSTEM tasks can rewrite api-network.json. Wait for any active
        # invocation to finish and pause both writers for this isolated test.
        $taskDeadline = (Get-Date).AddSeconds(60)
        $allNetworkTasksIdle = $false
        do {
            $allNetworkTasksIdle = $true
            foreach ($taskState in $networkTaskStates) {
                $task = Get-ScheduledTask -TaskName $taskState.Name -ErrorAction Stop
                if ($task.State -ne 'Ready' -and
                    -not ($task.State -eq 'Disabled' -and -not $taskState.WasEnabled)) {
                    $allNetworkTasksIdle = $false
                    break
                }
            }
            if (-not $allNetworkTasksIdle) { Start-Sleep -Milliseconds 500 }
        } while (-not $allNetworkTasksIdle -and (Get-Date) -lt $taskDeadline)
        if (-not $allNetworkTasksIdle) {
            throw 'A SYSTEM network configuration task did not become idle before the negative configuration test.'
        }

        foreach ($taskState in $networkTaskStates) {
            if ($taskState.WasEnabled) {
                Disable-ScheduledTask -TaskName $taskState.Name -ErrorAction Stop | Out-Null
            }
            $task = Get-ScheduledTask -TaskName $taskState.Name -ErrorAction Stop
            if ([bool]$task.Settings.Enabled) {
                throw ('The SYSTEM network configuration task remained enabled during the negative test: ' + $taskState.Name)
            }
        }

        # Retain the real, valid HTTPS values as an adversarial generic
        # configuration source. With the machine file hidden, these values
        # must not be accepted as a substitute for the installer-owned file.
        $machineNetworkConfig = Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15
        $machineNetwork = $machineNetworkConfig.Network
        if ($machineNetwork.Mode -ne 'Https' -or
            [string]::IsNullOrWhiteSpace([string]$machineNetwork.BindAddress) -or
            [int]$machineNetwork.Port -lt 1024 -or [int]$machineNetwork.Port -gt 65535 -or
            [string]::IsNullOrWhiteSpace([string]$machineNetwork.ServerName) -or
            [string]::IsNullOrWhiteSpace([string]$machineNetwork.CertificateThumbprint) -or
            [string]::IsNullOrWhiteSpace([string]$machineNetwork.RootCaThumbprint)) {
            throw 'The negative test requires a complete valid HTTPS fixture before hiding the machine-local file.'
        }

        # Clear inherited overrides, then deliberately repopulate the exact
        # valid machine HTTPS values as process environment variables.
        foreach ($name in $networkEnvironmentNames) {
            Remove-Item -Path ('Env:' + $name) -ErrorAction SilentlyContinue
        }
        $env:Network__Mode = [string]$machineNetwork.Mode
        $env:Network__BindAddress = [string]$machineNetwork.BindAddress
        $env:Network__Port = [string]$machineNetwork.Port
        $env:Network__ServerName = [string]$machineNetwork.ServerName
        $env:Network__CertificateThumbprint = [string]$machineNetwork.CertificateThumbprint
        $env:Network__RootCaThumbprint = [string]$machineNetwork.RootCaThumbprint
        $env:Network__ApiBaseUrl = [string]$machineNetwork.ApiBaseUrl
        $env:ASPNETCORE_ENVIRONMENT = 'Production'
        $env:DOTNET_ENVIRONMENT = 'Production'

        if (Test-Path -LiteralPath $hiddenConfigPath) {
            throw 'A stale hidden network configuration fixture exists; refusing to overwrite it.'
        }
        Move-Item -LiteralPath $networkConfigPath -Destination $hiddenConfigPath -Force
        if (-not (Test-Path -LiteralPath $hiddenConfigPath -PathType Leaf) -or
            (Test-Path -LiteralPath $networkConfigPath)) {
            throw 'The negative test could not establish an absent machine-local HTTPS configuration file.'
        }

        $process = Start-Process -FilePath $apiExe -PassThru -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
        if (-not $process.WaitForExit(12000)) {
            $startupOutput = ''
            if (Test-Path -LiteralPath $stdoutPath) { $startupOutput += Get-Content -LiteralPath $stdoutPath -Raw }
            if (Test-Path -LiteralPath $stderrPath) { $startupOutput += Get-Content -LiteralPath $stderrPath -Raw }
            $networkConfigReappeared = Test-Path -LiteralPath $networkConfigPath -PathType Leaf
            Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
            $process.WaitForExit(5000)
            throw ('The Production API continued running when its HTTPS network configuration was absent. ' +
                'MachineConfigReappeared=' + [string]$networkConfigReappeared +
                '; StartupOutput=' + $startupOutput)
        }

        $output = ''
        if (Test-Path -LiteralPath $stdoutPath) { $output += Get-Content -LiteralPath $stdoutPath -Raw }
        if (Test-Path -LiteralPath $stderrPath) { $output += Get-Content -LiteralPath $stderrPath -Raw }
        if ($process.ExitCode -eq 0 -or
            $output -notlike '*Production API startup requires the machine-local HTTPS network configuration*') {
            throw ('Production API did not fail closed with the expected startup error. ExitCode=' + $process.ExitCode + '; output=' + $output)
        }

        if (@(Get-NetTCPConnection -LocalPort 5080 -State Listen -ErrorAction SilentlyContinue).Count -gt 0 -or
            @(Get-NetTCPConnection -LocalPort 5081 -State Listen -ErrorAction SilentlyContinue).Count -gt 0) {
            throw 'An API TCP listener remained active after the Production HTTPS configuration was removed.'
        }
        Write-Host 'PASS: Production API requires a complete machine-local HTTPS configuration; generic environment overrides cannot replace the file.'
    } finally {
        if (Test-Path -LiteralPath $hiddenConfigPath) {
            Move-Item -LiteralPath $hiddenConfigPath -Destination $networkConfigPath -Force
        }
        foreach ($entry in $oldNetworkEnvironment.GetEnumerator()) {
            if ($entry.Value.Present) {
                Set-Item -Path ('Env:' + $entry.Key) -Value $entry.Value.Value
            } else {
                Remove-Item -Path ('Env:' + $entry.Key) -ErrorAction SilentlyContinue
            }
        }
        if ($null -eq $oldEnvironment) { Remove-Item Env:ASPNETCORE_ENVIRONMENT -ErrorAction SilentlyContinue }
        else { $env:ASPNETCORE_ENVIRONMENT = $oldEnvironment }
        if ($null -eq $oldDotnetEnvironment) { Remove-Item Env:DOTNET_ENVIRONMENT -ErrorAction SilentlyContinue }
        else { $env:DOTNET_ENVIRONMENT = $oldDotnetEnvironment }

        foreach ($taskState in $networkTaskStates) {
            if ($taskState.WasEnabled) {
                Enable-ScheduledTask -TaskName $taskState.Name -ErrorAction Stop | Out-Null
            } else {
                Disable-ScheduledTask -TaskName $taskState.Name -ErrorAction Stop | Out-Null
            }
        }

        Remove-Item -LiteralPath $stdoutPath -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $stderrPath -Force -ErrorAction SilentlyContinue
        Start-Service -Name $serviceName
        $restartDeadline = (Get-Date).AddSeconds(40)
        do {
            Start-Sleep -Milliseconds 500
            $service = Get-Service -Name $serviceName
        } while ($service.Status -ne 'Running' -and (Get-Date) -lt $restartDeadline)
        if ($service.Status -ne 'Running') {
            throw 'The API did not return to Running after the Production no-network-config test.'
        }
    }

    Assert-ServiceReady 'production-requires-https-config-restored'
}
function Invoke-NetworkProvisioner([string] $Label) {
    $networkScript = Join-Path $installDirectory 'Configure-MDGsmNetwork.ps1'
    $output = & $powerShell51 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $networkScript -InstallDirectory $installDirectory -RenewOnly 2>&1
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
        $serviceDiagnostics = ''
        try {
            $serviceDiagnostics = Get-ServiceFailureDiagnostics $Label
        } catch {
            $serviceDiagnostics = 'Service diagnostic collection failed: ' + $_.Exception.GetType().FullName
        }
        $serviceDiagnostics = [regex]::Replace(
            [string]$serviceDiagnostics,
            '(?im)(password|passwd|secret|token|connectionstring)\s*[:=]\s*[^;\r\n]+',
            '$1=<redacted>')
        throw ("Network provisioner failed during " + $Label + " (exit " + $exitCode + ")." +
            [Environment]::NewLine + ($output -join [Environment]::NewLine) +
            [Environment]::NewLine + '=== SERVICE START FAILURE DIAGNOSTICS ===' +
            [Environment]::NewLine + $serviceDiagnostics)
    }
    Write-Host ("PASS: automatic network provisioner completed during " + $Label + ".")
}


function Write-ExistingSetupStateBytes([string] $Path, [byte[]] $Bytes) {
    if (-not [System.IO.File]::Exists($Path) -or $null -eq $Bytes -or $Bytes.Length -eq 0) {
        throw 'The existing installer-owned Setup state file and non-empty replacement bytes are required.'
    }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw 'The Setup state fixture path is a reparse point; refusing to write through it.'
    }

    $beforeAcl = Get-Acl -LiteralPath $Path -ErrorAction Stop
    $beforeOwner = $beforeAcl.GetOwner([System.Security.Principal.SecurityIdentifier]).Value
    if ($beforeOwner -cne 'S-1-5-18' -or -not $beforeAcl.AreAccessRulesProtected) {
        throw 'The pre-existing Setup state fixture does not have the exact protected SYSTEM ownership boundary.'
    }
    $securitySections = [System.Security.AccessControl.AccessControlSections]::Access -bor
        [System.Security.AccessControl.AccessControlSections]::Owner
    $beforeSecurity = $beforeAcl.GetSecurityDescriptorSddlForm($securitySections)

    # This is a disposable CI fixture only. Open the already SYSTEM-owned file
    # and replace its bytes in place; do not File.Replace it with a temp file
    # created by the Administrator test process, because ReplaceFile preserves
    # DACLs but does not promise to preserve the original file owner.
    $stream = $null
    $openDeadline = [DateTime]::UtcNow.AddSeconds(10)
    do {
        try {
            $stream = [System.IO.File]::Open(
                $Path,
                [System.IO.FileMode]::Open,
                [System.IO.FileAccess]::Write,
                [System.IO.FileShare]::None)
        } catch [System.IO.IOException] {
            if ([DateTime]::UtcNow -ge $openDeadline) { throw }
            Start-Sleep -Milliseconds 100
        }
    } while ($null -eq $stream)
    try {
        $stream.SetLength(0)
        $stream.Write($Bytes, 0, $Bytes.Length)
        $stream.Flush($true)
    } finally {
        $stream.Dispose()
    }

    $afterAcl = Get-Acl -LiteralPath $Path -ErrorAction Stop
    $afterOwner = $afterAcl.GetOwner([System.Security.Principal.SecurityIdentifier]).Value
    $afterSecurity = $afterAcl.GetSecurityDescriptorSddlForm($securitySections)
    if ($afterOwner -cne $beforeOwner -or
        -not $afterAcl.AreAccessRulesProtected -or
        $afterSecurity -cne $beforeSecurity) {
        throw 'The Setup state fixture write changed its pre-existing SYSTEM owner or protected DACL.'
    }
}

function Restore-TestSetupLifecycleState {
    if ($null -eq $script:setupLifecycleOriginalBytes) { return }
    $statePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup\setup-state.json'
    try {
        Write-ExistingSetupStateBytes -Path $statePath -Bytes $script:setupLifecycleOriginalBytes
        $deadline = [DateTime]::UtcNow.AddMinutes(2)
        do {
            Start-Sleep -Seconds 1
            $networkPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
            $networkState = (Read-MachineLocalNetworkConfiguration -TimeoutSeconds 2).Network
            $rule = Get-NetFirewallRule -Name 'MDGsmApiHttps5081' -ErrorAction SilentlyContinue
            $bundle = Join-Path $env:PUBLIC 'Documents\MD-Gsm-Client-Connection.mdgsm.json'
        } while (([bool]$networkState.RemoteAccessEnabled -or $null -ne $rule -or (Test-Path -LiteralPath $bundle)) -and [DateTime]::UtcNow -lt $deadline)
        if ([bool]$networkState.RemoteAccessEnabled -or $null -ne $rule -or (Test-Path -LiteralPath $bundle)) {
            throw 'The LocalSystem network re-evaluation task did not close remote exposure after restoring the incomplete real Setup state.'
        }
        Write-Host 'PASS: restoring the genuine OwnerBound-only Central Setup state automatically returned the server to HTTPS loopback-only mode.'
    } finally {
        [System.Array]::Clear($script:setupLifecycleOriginalBytes, 0, $script:setupLifecycleOriginalBytes.Length)
        $script:setupLifecycleOriginalBytes = $null
    }
}

function Invoke-SetupCompletionNetworkActivationTest {
    $statePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup\setup-state.json'
    $networkPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $bundlePath = Join-Path $env:PUBLIC 'Documents\MD-Gsm-Client-Connection.mdgsm.json'
    $script:setupLifecycleOriginalBytes = [System.IO.File]::ReadAllBytes($statePath)
    try {
        $initialState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        $initialNetwork = (Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15).Network
        $initialRule = Get-NetFirewallRule -Name 'MDGsmApiHttps5081' -ErrorAction SilentlyContinue
        $installationId = [string]$initialState.InstallationId
        $setupOperationId = [string]$initialState.SetupOperationId
        $ownerReceipt = $initialState.Receipts.OwnerBound
        if ([string]$initialState.Status -cne 'OwnerBound' -or
            $null -eq $ownerReceipt -or
            [string]$ownerReceipt.Status -cne 'Committed' -or
            [string]$ownerReceipt.InstallationId -cne $installationId -or
            [string]$ownerReceipt.SetupOperationId -cne $setupOperationId -or
            [string]$ownerReceipt.ReceiptId -cne $setupOperationId -or
            [Guid]::Empty -eq [Guid]::Parse([string]$ownerReceipt.AccountId) -or
            $null -ne $initialState.Receipts.OrganizationCreated -or
            $null -ne $initialState.Receipts.InitialFiscalPeriodCreated) {
            throw 'The network-gate test requires the genuine OwnerBound receipt and no Organization/FiscalPeriod receipts.'
        }
        if ([bool]$initialNetwork.RemoteAccessEnabled -or
            [string]$initialNetwork.BindAddress -cne '127.0.0.1' -or
            $null -ne $initialRule -or
            (Test-Path -LiteralPath $bundlePath)) {
            throw 'The genuine OwnerBound receipt alone opened LAN access before Organization and FiscalPeriod receipts existed.'
        }

        $createdAt = [DateTimeOffset]::UtcNow.ToString('O')
        $ownerAccountId = [string]$ownerReceipt.AccountId
        $organizationReceiptId = '018f0000-0000-7000-8000-000000000091'
        $fiscalPeriodReceiptId = '018f0000-0000-7000-8000-000000000092'
        $completedReceiptId = '018f0000-0000-7000-8000-000000000093'
        $organizationId = '018f0000-0000-7000-8000-000000000094'
        $organizationUnitId = '018f0000-0000-7000-8000-000000000095'
        $branchId = '018f0000-0000-7000-8000-000000000096'
        $warehouseId = '018f0000-0000-7000-8000-000000000097'
        $branchAssignmentId = '018f0000-0000-7000-8000-000000000098'
        $warehouseAssignmentId = '018f0000-0000-7000-8000-000000000099'
        $fiscalPeriodId = '018f0000-0000-7000-8000-00000000009a'
        $organizationFingerprint = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
        $fiscalPeriodFingerprint = 'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc'
        $completedFingerprint = 'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd'

        # Build a complete disposable v2 lifecycle fixture. The privileged network
        # task independently validates the owner-issued receipt, every module
        # receipt, resource continuity and the Platform Completed projection.
        $initialState.SchemaVersion = 2
        $initialState.Version = 8
        $initialState.PendingAttempt = $null
        $initialState.RecoveryCode = $null
        $initialState.RecoveryReason = $null
        $initialState.Status = 'Completed'
        $initialState.UpdatedAtUtc = $createdAt
        $initialState.CompletedAtUtc = $createdAt
        $initialState.Receipts = [pscustomobject][ordered]@{
            OwnerBound = $ownerReceipt
            OrganizationCreated = [pscustomobject][ordered]@{
                Status = 'Committed'; InstallationId = $installationId; SetupOperationId = $setupOperationId
                Owner = 'Organization'; ReceiptId = $organizationReceiptId; ModuleReceiptId = $organizationReceiptId
                PayloadFingerprint = $organizationFingerprint; CommittedAtUtc = $createdAt; CreatedAtUtc = $createdAt
                OrganizationId = $organizationId; OrganizationUnitId = $organizationUnitId
                BranchId = $branchId; WarehouseId = $warehouseId; OwnerAccountId = $ownerAccountId
                AccountBranchAssignmentId = $branchAssignmentId; AccountWarehouseAssignmentId = $warehouseAssignmentId
                ResourceReferences = [pscustomobject][ordered]@{
                    AccountId = $ownerAccountId; OrganizationId = $organizationId
                    OrganizationUnitId = $organizationUnitId; BranchId = $branchId; WarehouseId = $warehouseId
                    OwnerAccountId = $ownerAccountId; AccountBranchAssignmentId = $branchAssignmentId
                    AccountWarehouseAssignmentId = $warehouseAssignmentId
                }
            }
            InitialFiscalPeriodCreated = [pscustomobject][ordered]@{
                Status = 'Committed'; InstallationId = $installationId; SetupOperationId = $setupOperationId
                Owner = 'Accounting'; ReceiptId = $fiscalPeriodReceiptId; ModuleReceiptId = $fiscalPeriodReceiptId
                PayloadFingerprint = $fiscalPeriodFingerprint; CommittedAtUtc = $createdAt; CreatedAtUtc = $createdAt
                OrganizationId = $organizationId; FiscalPeriodId = $fiscalPeriodId
                ResourceReferences = [pscustomobject][ordered]@{
                    OrganizationId = $organizationId; FiscalPeriodId = $fiscalPeriodId
                }
            }
            Completed = [pscustomobject][ordered]@{
                Status = 'Committed'; InstallationId = $installationId; SetupOperationId = $setupOperationId
                Owner = 'Platform'; ReceiptId = $completedReceiptId; ModuleReceiptId = $completedReceiptId
                PayloadFingerprint = $completedFingerprint; CommittedAtUtc = $createdAt; CreatedAtUtc = $createdAt
                AccountId = $ownerAccountId; OwnerAccountId = $ownerAccountId
                OrganizationId = $organizationId; OrganizationUnitId = $organizationUnitId
                BranchId = $branchId; WarehouseId = $warehouseId
                AccountBranchAssignmentId = $branchAssignmentId
                AccountWarehouseAssignmentId = $warehouseAssignmentId
                FiscalPeriodId = $fiscalPeriodId
                ResourceReferences = [pscustomobject][ordered]@{
                    AccountId = $ownerAccountId; OwnerAccountId = $ownerAccountId
                    OrganizationId = $organizationId; OrganizationUnitId = $organizationUnitId
                    BranchId = $branchId; WarehouseId = $warehouseId
                    AccountBranchAssignmentId = $branchAssignmentId
                    AccountWarehouseAssignmentId = $warehouseAssignmentId
                    FiscalPeriodId = $fiscalPeriodId
                }
            }
        }

        # These are disposable CI receipts only. Update the existing SYSTEM-owned
        # state file in place so the synthetic fixture cannot change its owner/DACL.
        # No business rows or production SQL are created by this network-gate test.
        $completedStateBytes = [System.Text.UTF8Encoding]::new($false).GetBytes(
            ($initialState | ConvertTo-Json -Depth 12))
        try {
            Write-ExistingSetupStateBytes -Path $statePath -Bytes $completedStateBytes
        } finally {
            [System.Array]::Clear($completedStateBytes, 0, $completedStateBytes.Length)
        }

        # RemoteAccessEnabled is written before the public bundle, firewall rule,
        # service restart and HTTPS health probe. It is not a completion signal.
        # Wait for the complete fixed SYSTEM task and every externally visible
        # activation artifact before evaluating the disposable receipt fixture.
        $activationDeadline = [DateTime]::UtcNow.AddMinutes(5)
        $networkState = $null
        $firewallRule = $null
        $bundleReady = $false
        $taskState = 'Unknown'
        $taskResult = [uint32]::MaxValue
        $taskLastRun = 'unknown'
        $networkReady = $false
        $taskCompletedSuccessfully = $false
        do {
            Start-Sleep -Seconds 1

            try {
                $networkState = (Read-MachineLocalNetworkConfiguration -TimeoutSeconds 2).Network
            } catch {
                $networkState = $null
            }
            $networkReady = ($null -ne $networkState -and
                [bool]$networkState.RemoteAccessEnabled -and
                [string]$networkState.BindAddress -ne '127.0.0.1')
            $firewallRule = Get-NetFirewallRule -Name 'MDGsmApiHttps5081' -ErrorAction SilentlyContinue
            $bundleReady = Test-Path -LiteralPath $bundlePath -PathType Leaf

            try {
                $task = Get-ScheduledTask -TaskName 'MD-Gsm Setup Network Reconcile' -ErrorAction Stop
                $taskInfo = Get-ScheduledTaskInfo -TaskName 'MD-Gsm Setup Network Reconcile' -ErrorAction Stop
                $taskState = [string]$task.State
                $taskResult = [uint32]$taskInfo.LastTaskResult
                $taskLastRun = $taskInfo.LastRunTime.ToUniversalTime().ToString('o')
                $taskCompletedSuccessfully = ($taskState -eq 'Ready' -and $taskResult -eq 0)
            } catch {
                $taskState = 'QueryFailed:' + $_.Exception.GetType().Name
                $taskResult = [uint32]::MaxValue
                $taskCompletedSuccessfully = $false
            }
        } while ((-not $networkReady -or
            $null -eq $firewallRule -or
            -not $bundleReady -or
            -not $taskCompletedSuccessfully) -and
            [DateTime]::UtcNow -lt $activationDeadline)

        if (-not $networkReady -or
            $null -eq $firewallRule -or
            -not $bundleReady -or
            -not $taskCompletedSuccessfully) {
            $taskDiagnostic = 'State=' + $taskState +
                '; LastTaskResult=0x' + $taskResult.ToString('X8') +
                '; LastRunTime=' + $taskLastRun
            $networkDiagnostic = if ($null -eq $networkState) {
                'NetworkState=Unavailable'
            } else {
                'RemoteAccessEnabled=' + [string][bool]$networkState.RemoteAccessEnabled +
                    '; BindAddress=' + [string]$networkState.BindAddress
            }
            $networkLog = Join-Path $env:ProgramData 'MD-Gsm\Network\network-setup.log'
            $networkLogTail = if (Test-Path -LiteralPath $networkLog -PathType Leaf) {
                (Get-Content -LiteralPath $networkLog -Tail 16 -ErrorAction SilentlyContinue) -join ' | '
            } else {
                '<missing>'
            }
            throw ('The fixed LocalSystem task did not complete the LAN activation contract for the disposable matching receipts fixture. ' +
                $taskDiagnostic +
                '; FirewallPresent=' + [string]($null -ne $firewallRule) +
                '; BundlePresent=' + [string]$bundleReady +
                '; ' + $networkDiagnostic +
                '; NetworkLogTail=' + $networkLogTail)
        }
        Assert-ServiceReady 'synthetic-setup-completion-network-activation'
        Write-Host 'PASS: a changed Central Setup lifecycle file triggered the fixed LocalSystem task; the genuine OwnerBound receipt was preserved and only disposable Organization/FiscalPeriod receipts completed the three-receipt network fixture. No business records or production SQL were created.'
    } catch {
        try { Restore-TestSetupLifecycleState } catch { }
        throw
    }
}

function Invoke-PublicNetworkFallbackTest {
    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $before = Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15
    $interfaceAlias = [string]$before.Network.InterfaceAlias
    if ([string]::IsNullOrWhiteSpace($interfaceAlias) -or -not [bool]$before.Network.RemoteAccessEnabled) {
        throw 'Cannot run Public-profile fallback proof because the initial setup did not select a private interface.'
    }
    $selectedAddress = Get-NetIPAddress -IPAddress ([string]$before.Network.BindAddress) -AddressFamily IPv4 -ErrorAction Stop |
        Where-Object { $_.InterfaceAlias -eq $interfaceAlias } | Select-Object -First 1
    if ($null -eq $selectedAddress) { throw 'The selected network interface no longer owns the API bind address.' }
    $interfaceIndex = [int]$selectedAddress.InterfaceIndex
    $profile = Get-NetConnectionProfile -InterfaceIndex $interfaceIndex -ErrorAction Stop | Select-Object -First 1
    if ($null -eq $profile -or $profile.NetworkCategory -ne 'Private') {
        throw 'CI fallback test expected the selected runner interface to be Private.'
    }

    try {
        Set-NetConnectionProfile -InterfaceIndex $interfaceIndex -NetworkCategory Public -ErrorAction Stop
        Invoke-NetworkProvisioner 'Public-profile fallback'

        $fallback = (Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15).Network
        if ([bool]$fallback.RemoteAccessEnabled -or $fallback.BindAddress -ne '127.0.0.1' -or
            $fallback.ServerName -ne '127.0.0.1' -or
            -not [string]::IsNullOrWhiteSpace([string]$fallback.NetworkCidr)) {
            throw 'The installer did not fail closed to HTTPS loopback on a Public network profile.'
        }
        if (Get-NetFirewallRule -Name 'MDGsmApiHttps5081' -ErrorAction SilentlyContinue) {
            throw 'The installer retained an inbound HTTPS firewall rule on a Public network.'
        }
        if (Test-Path -LiteralPath (Join-Path $env:PUBLIC 'Documents\MD-Gsm-Client-Connection.mdgsm.json')) {
            throw 'The installer exported a client connection bundle while the selected network was Public.'
        }

        $listener = @(Get-NetTCPConnection -LocalPort 5081 -State Listen -ErrorAction Stop)
        if ($listener.Count -ne 1 -or $listener[0].LocalAddress -ne '127.0.0.1') {
            throw 'The Public-profile fallback left a non-loopback HTTPS listener active.'
        }
        $fallbackUri = [Uri]$fallback.ApiBaseUrl
        $live = Invoke-WebRequest -UseBasicParsing -Uri ([Uri]::new($fallbackUri, 'health/live').AbsoluteUri) -TimeoutSec 8
        if ($live.StatusCode -ne 200) { throw 'The loopback-only HTTPS service did not remain healthy after Public-profile fallback.' }
        Write-Host 'PASS: Public Windows network profile automatically removed remote firewall/bundle exposure and retained loopback-only HTTPS.'
    } finally {
        Set-NetConnectionProfile -InterfaceIndex $interfaceIndex -NetworkCategory Private -ErrorAction Stop
        Invoke-NetworkProvisioner 'Private-profile recovery'
    }

    $restored = (Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15).Network
    if (-not [bool]$restored.RemoteAccessEnabled -or
        $restored.BindAddress -ne [string]$before.Network.BindAddress -or
        $restored.NetworkCidr -ne [string]$before.Network.NetworkCidr -or
        -not (Test-Path -LiteralPath (Join-Path $env:PUBLIC 'Documents\MD-Gsm-Client-Connection.mdgsm.json'))) {
        throw 'The installer did not restore the original scoped HTTPS configuration after returning to a Private network.'
    }
    Assert-ServiceReady 'private-profile-recovery'
    $ruleBeforeRepeat = @(Get-NetFirewallRule -PolicyStore ActiveStore -Name 'MDGsmApiHttps5081' -ErrorAction Stop)
    if ($ruleBeforeRepeat.Count -ne 1 -or
        [string]::IsNullOrWhiteSpace([string]$ruleBeforeRepeat[0].InstanceID)) {
        throw 'Private-profile recovery did not leave exactly one identifiable ActiveStore HTTPS rule.'
    }
    $ruleInstanceBeforeRepeat = [string]$ruleBeforeRepeat[0].InstanceID

    # A Completed Setup service restart can queue another fixed SYSTEM
    # reconciliation. A repeat with identical receipts/profile/scope must be
    # idempotent and preserve the same Windows Firewall rule instance.
    Invoke-NetworkProvisioner 'Idempotent private-profile revalidation'
    $ruleAfterRepeat = @(Get-NetFirewallRule -PolicyStore ActiveStore -Name 'MDGsmApiHttps5081' -ErrorAction Stop)
    if ($ruleAfterRepeat.Count -ne 1 -or
        [string]$ruleAfterRepeat[0].InstanceID -cne $ruleInstanceBeforeRepeat) {
        throw 'An idempotent private-network reconciliation recreated or replaced the already-exact HTTPS firewall rule.'
    }
    Assert-ServiceReady 'idempotent-private-profile-revalidation'
    Write-Host 'PASS: repeated exact network reconciliation preserved the same ActiveStore firewall rule instance.'
}
function Invoke-ClientOnlyInstallerTest {
    $apiServiceBefore = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
    $postgresServiceBefore = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
    if ($null -eq $apiServiceBefore -or $apiServiceBefore.State -ne 'Running' -or
        $null -eq $postgresServiceBefore -or $postgresServiceBefore.Status -ne 'Running') {
        throw 'The central API and PostgreSQL must be running before the client-only installation test.'
    }

    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $network = (Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15).Network
    if (-not [bool]$network.RemoteAccessEnabled) {
        throw 'CI did not provide one unambiguous Private/Domain network; remote HTTPS client acceptance cannot be proven.'
    }

    $bundlePath = Join-Path $env:PUBLIC 'Documents\MD-Gsm-Client-Connection.mdgsm.json'
    if (-not (Test-Path -LiteralPath $bundlePath -PathType Leaf)) {
        throw 'The central server did not export its public client connection bundle.'
    }
    $bundle = Get-Content -LiteralPath $bundlePath -Raw | ConvertFrom-Json
    if ($bundle.apiBaseUrl -ne $network.ApiBaseUrl -or
        [string]::IsNullOrWhiteSpace([string]$bundle.rootCaCertificateBase64)) {
        throw 'The client bundle does not match the detected central HTTPS endpoint or its public root CA.'
    }

    # Exercise first-time client trust establishment: remove only the public CA
    # trust entry (the non-exportable signing private key remains in LocalMachine\\My).
    $rootBytes = [Convert]::FromBase64String([string]$bundle.rootCaCertificateBase64)
    $rootCertificate = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new([byte[]]$rootBytes)
    $rootStore = [System.Security.Cryptography.X509Certificates.X509Store]::new(
        [System.Security.Cryptography.X509Certificates.StoreName]::Root,
        [System.Security.Cryptography.X509Certificates.StoreLocation]::LocalMachine)
    try {
        $rootStore.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadWrite)
        $trusted = $rootStore.Certificates.Find(
            [System.Security.Cryptography.X509Certificates.X509FindType]::FindByThumbprint,
            [string]$bundle.rootCaThumbprint, $false)
        if ($trusted.Count -ne 1) { throw 'The central server root CA was not installed exactly once before client bootstrap testing.' }
        $rootStore.Remove($trusted[0])
    } finally {
        $rootStore.Close()
        $rootCertificate.Dispose()
        [Array]::Clear($rootBytes, 0, $rootBytes.Length)
    }

    $clientDirectory = Join-Path $env:ProgramFiles 'MD-Gsm-ClientTest'
    $clientUninstaller = Join-Path $clientDirectory 'unins000.exe'
    $resolvedClientInstaller = (Resolve-Path -LiteralPath $ClientInstallerPath).Path
    $log = Join-Path $env:TEMP 'MD-Gsm-Client-Install.log'
    $oldConnectionFile = $env:MDGSM_CLIENT_CONNECTION_FILE
    $oldApiServicePid = [uint32]$apiServiceBefore.ProcessId
    $oldDatabaseConnectionHash = (Get-FileHash -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi') -Algorithm SHA256).Hash
    try {
        $env:MDGSM_CLIENT_CONNECTION_FILE = $bundlePath
        $arguments = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /DIR="' +
            $clientDirectory + '" /LOG="' + $log + '"'
        $process = Start-Process -FilePath $resolvedClientInstaller -ArgumentList $arguments -Wait -PassThru
        if ($null -eq $process -or $process.ExitCode -ne 0) {
            $tail = if (Test-Path -LiteralPath $log) { (Get-Content -LiteralPath $log -Tail 80) -join [Environment]::NewLine } else { 'No Inno Setup log was created.' }
            throw ("The client-only installer failed in unattended CI mode." + [Environment]::NewLine + $tail)
        }
        if (-not (Test-Path -LiteralPath (Join-Path $clientDirectory 'MDGsm.Desktop.exe') -PathType Leaf)) {
            throw 'Client-only setup did not install the Desktop executable.'
        }
        if (Test-Path -LiteralPath (Join-Path $clientDirectory 'Api')) {
            throw 'Client-only setup incorrectly installed central API files.'
        }

        $clientConfig = Get-Content -LiteralPath (Join-Path $clientDirectory 'appsettings.json') -Raw | ConvertFrom-Json
        if ($clientConfig.Api.BaseUrl -ne [string]$network.ApiBaseUrl) {
            throw 'Client-only setup did not persist the verified central HTTPS API endpoint.'
        }
        $rootStore.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadOnly)
        $trustedAfterImport = $rootStore.Certificates.Find(
            [System.Security.Cryptography.X509Certificates.X509FindType]::FindByThumbprint,
            [string]$bundle.rootCaThumbprint, $false)
        if ($trustedAfterImport.Count -ne 1) {
            throw 'Client setup did not install the exact public root CA into LocalMachine Root.'
        }
        $rootStore.Close()

        $apiServiceAfter = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
        $postgresServiceAfter = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
        if ($null -eq $apiServiceAfter -or $apiServiceAfter.State -ne 'Running' -or
            [uint32]$apiServiceAfter.ProcessId -ne $oldApiServicePid -or
            $null -eq $postgresServiceAfter -or $postgresServiceAfter.Status -ne 'Running') {
            throw 'Client-only installation changed or stopped the central API or PostgreSQL service.'
        }
        if ((Get-FileHash -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi') -Algorithm SHA256).Hash -ne $oldDatabaseConnectionHash) {
            throw 'Client-only installation changed the central database credential.'
        }

        # HTTP downgrade must be rejected before trust/configuration changes.
        $downgradeBundle = [ordered]@{
            schemaVersion = $bundle.schemaVersion
            apiBaseUrl = ([string]$bundle.apiBaseUrl -replace '^https:', 'http:')
            rootCaThumbprint = $bundle.rootCaThumbprint
            rootCaSubject = $bundle.rootCaSubject
            rootCaNotAfterUtc = $bundle.rootCaNotAfterUtc
            rootCaCertificateBase64 = $bundle.rootCaCertificateBase64
        }
        $downgradePath = Join-Path $env:TEMP 'MD-Gsm-Client-Downgrade-Test.json'
        [System.IO.File]::WriteAllText($downgradePath, ($downgradeBundle | ConvertTo-Json -Depth 4), [System.Text.UTF8Encoding]::new($false))
        $importer = Join-Path $clientDirectory 'Import-MDGsmClientConnection.ps1'
        $negativeOutput = & $powerShell51 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $importer -ConnectionFile $downgradePath -InstallDirectory $clientDirectory 2>&1
        $negativeExitCode = $LASTEXITCODE
        Remove-Item -LiteralPath $downgradePath -Force -ErrorAction SilentlyContinue
        if ($negativeExitCode -eq 0) {
            throw 'The client trust importer accepted an HTTP downgrade endpoint.'
        }
        Write-Host 'PASS: client trust importer rejected an HTTP downgrade endpoint.'

        # The importer must also reject malformed and expired trust anchors before
        # changing the client endpoint or machine certificate store.
        $importer = Join-Path $clientDirectory 'Import-MDGsmClientConnection.ps1'
        $invalidBundle = [ordered]@{
            schemaVersion = $bundle.schemaVersion
            apiBaseUrl = $bundle.apiBaseUrl
            rootCaThumbprint = $bundle.rootCaThumbprint
            rootCaSubject = $bundle.rootCaSubject
            rootCaCertificateBase64 = [Convert]::ToBase64String([byte[]]@(1, 2, 3, 4))
        }
        $invalidBundlePath = Join-Path $env:TEMP 'MD-Gsm-Invalid-Certificate-Test.json'
        [System.IO.File]::WriteAllText($invalidBundlePath, ($invalidBundle | ConvertTo-Json -Depth 4), [System.Text.UTF8Encoding]::new($false))
        Invoke-ExpectedImporterFailure $importer $invalidBundlePath $clientDirectory 'a malformed X.509 root certificate'
        Remove-Item -LiteralPath $invalidBundlePath -Force -ErrorAction SilentlyContinue

        $expiredRoot = New-SelfSignedCertificate -Type Custom -Subject 'CN=MD-Gsm Internal API Root CA' -CertStoreLocation Cert:\CurrentUser\My -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 -KeyUsage CertSign, CRLSign -KeyExportPolicy Exportable -NotBefore (Get-Date).AddDays(-30) -NotAfter (Get-Date).AddDays(-1) -TextExtension @('2.5.29.19={critical}{text}ca=1&pathlength=0')
        $expiredBundle = [ordered]@{
            schemaVersion = $bundle.schemaVersion
            apiBaseUrl = $bundle.apiBaseUrl
            rootCaThumbprint = $expiredRoot.Thumbprint
            rootCaSubject = $expiredRoot.Subject
            rootCaNotAfterUtc = $expiredRoot.NotAfter.ToUniversalTime().ToString('o')
            rootCaCertificateBase64 = [Convert]::ToBase64String($expiredRoot.RawData)
        }
        $expiredBundlePath = Join-Path $env:TEMP 'MD-Gsm-Expired-Certificate-Test.json'
        [System.IO.File]::WriteAllText($expiredBundlePath, ($expiredBundle | ConvertTo-Json -Depth 4), [System.Text.UTF8Encoding]::new($false))
        Invoke-ExpectedImporterFailure $importer $expiredBundlePath $clientDirectory 'an expired root certificate'
        Remove-Item -LiteralPath $expiredBundlePath -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath ("Cert:\CurrentUser\My\" + $expiredRoot.Thumbprint) -Force -ErrorAction SilentlyContinue

        $sha1Root = New-SelfSignedCertificate -Type Custom -Subject 'CN=MD-Gsm Internal API Root CA' -CertStoreLocation Cert:\CurrentUser\My -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA1 -KeyUsage CertSign, CRLSign -KeyExportPolicy Exportable -NotAfter (Get-Date).AddYears(5) -TextExtension @('2.5.29.19={critical}{text}ca=1&pathlength=0')
        $sha1RootBundle = [ordered]@{
            schemaVersion = $bundle.schemaVersion
            apiBaseUrl = $bundle.apiBaseUrl
            rootCaThumbprint = $sha1Root.Thumbprint
            rootCaSubject = $sha1Root.Subject
            rootCaNotAfterUtc = $sha1Root.NotAfter.ToUniversalTime().ToString('o')
            rootCaCertificateBase64 = [Convert]::ToBase64String($sha1Root.RawData)
        }
        $sha1RootBundlePath = Join-Path $env:TEMP 'MD-Gsm-SHA1-Root-Test.json'
        [System.IO.File]::WriteAllText($sha1RootBundlePath, ($sha1RootBundle | ConvertTo-Json -Depth 4), [System.Text.UTF8Encoding]::new($false))
        Invoke-ExpectedImporterFailure $importer $sha1RootBundlePath $clientDirectory 'a SHA-1-signed Root CA'
        Remove-Item -LiteralPath $sha1RootBundlePath -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath ("Cert:\CurrentUser\My\" + $sha1Root.Thumbprint) -Force -ErrorAction SilentlyContinue

        # The default platform TLS stack must reject all certificate and network failures.
        Invoke-TlsNegativeProbes ([string]$bundle.rootCaThumbprint)

        if (-not (Test-Path -LiteralPath $clientUninstaller -PathType Leaf)) {
            throw 'Client-only setup did not create its uninstaller.'
        }
        $uninstall = Start-Process -FilePath $clientUninstaller -ArgumentList '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' -Wait -PassThru
        if ($null -eq $uninstall -or $uninstall.ExitCode -ne 0 -or (Test-Path -LiteralPath $clientDirectory)) {
            throw 'Client-only uninstall did not remove its Program Files client directory.'
        }
        Write-Host 'PASS: client-only install imported public CA trust, verified HTTPS hostname and API identity, rejected HTTP downgrade, and left central services/database untouched.'
    }
    finally {
        if ($null -eq $oldConnectionFile) { Remove-Item Env:MDGSM_CLIENT_CONNECTION_FILE -ErrorAction SilentlyContinue }
        else { $env:MDGSM_CLIENT_CONNECTION_FILE = $oldConnectionFile }
        if (Test-Path -LiteralPath $clientUninstaller) {
            Start-Process -FilePath $clientUninstaller -ArgumentList '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' -Wait -PassThru | Out-Null
        }
        try { $rootStore.Close() } catch { }
        $rootStore.Dispose()
    }
}


function Get-TestPostgreSqlSystemIdentifier([string] $DataDirectory) {
    $controlDataPath = Join-Path (Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18') 'bin\pg_controldata.exe'
    if (-not (Test-Path -LiteralPath $controlDataPath -PathType Leaf)) {
        throw 'pg_controldata is missing while verifying the interrupted PostgreSQL cluster.'
    }
    $controlData = & $controlDataPath $DataDirectory 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw ('pg_controldata could not read the interrupted PostgreSQL cluster: ' + ($controlData -join ' '))
    }
    $match = [regex]::Match(
        ($controlData -join [Environment]::NewLine),
        '(?m)^\s*Database system identifier:\s*(\d{10,20})\s*$')
    if (-not $match.Success) {
        throw 'The interrupted PostgreSQL cluster has no valid on-disk system identifier.'
    }
    return $match.Groups[1].Value
}

function Invoke-TestO46SystemCli {
    param(
        [Parameter(Mandatory = $true)][string] $ApiPath,
        [Parameter(Mandatory = $true)][string] $Command,
        [Parameter(Mandatory = $true)][string[]] $Arguments
    )

    $root = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\O46\SystemTasks'
    New-Item -ItemType Directory -Path $root -Force | Out-Null
    $icacls = Join-Path $env:windir 'System32\icacls.exe'
    & $icacls $root '/inheritance:r' '/grant:r' '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw 'The test could not restrict the O-46 SYSTEM task directory.'
    }

    $id = [Guid]::NewGuid().ToString('N')
    $taskName = 'MDGsmO46-CI-' + $id
    $payloadPath = Join-Path $root ($id + '.payload.json')
    $resultPath = Join-Path $root ($id + '.result.json')
    $runnerPath = Join-Path $root ($id + '.runner.ps1')
    $powershell = Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $payload = [ordered]@{
        Api = [System.IO.Path]::GetFullPath($ApiPath)
        Command = $Command
        Arguments = @($Arguments)
        Result = $resultPath
    }
    [System.IO.File]::WriteAllText(
        $payloadPath,
        ($payload | ConvertTo-Json -Depth 4 -Compress),
        [System.Text.UTF8Encoding]::new($false))

    $runner = @'
param([string]$PayloadPath)
$ErrorActionPreference = 'Stop'
$p = Get-Content -LiteralPath $PayloadPath -Raw | ConvertFrom-Json
$argsList = @([string]$p.Command) + @($p.Arguments | ForEach-Object { [string]$_ })
try {
    $out = & ([string]$p.Api) @argsList 2>&1
    $result = [ordered]@{
        ExitCode = [int]$LASTEXITCODE
        Output = @($out | ForEach-Object { [string]$_ })
        ErrorType = $null
    }
} catch {
    $result = [ordered]@{
        ExitCode = 9009
        Output = @()
        ErrorType = $_.Exception.GetType().Name
    }
}
$tmp = [string]$p.Result + '.tmp'
[System.IO.File]::WriteAllText(
    $tmp,
    ($result | ConvertTo-Json -Depth 4 -Compress),
    [System.Text.UTF8Encoding]::new($false))
Move-Item -LiteralPath $tmp -Destination ([string]$p.Result) -Force
exit [int]$result.ExitCode
'@
    [System.IO.File]::WriteAllText($runnerPath, $runner, [System.Text.UTF8Encoding]::new($false))

    $action = New-ScheduledTaskAction -Execute $powershell -Argument (
        '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $runnerPath +
        '" -PayloadPath "' + $payloadPath + '"')
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 5)
    $registered = $false
    try {
        Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal -Settings $settings -Description 'One-time MD-Gsm O-46 Windows integration-test operation.' -Force | Out-Null
        $registered = $true
        Start-ScheduledTask -TaskName $taskName -ErrorAction Stop
        $deadline = [DateTime]::UtcNow.AddMinutes(2)
        while (-not (Test-Path -LiteralPath $resultPath -PathType Leaf) -and [DateTime]::UtcNow -lt $deadline) {
            Start-Sleep -Milliseconds 500
        }
        if (-not (Test-Path -LiteralPath $resultPath -PathType Leaf)) {
            $info = Get-ScheduledTaskInfo -TaskName $taskName -ErrorAction SilentlyContinue
            $code = if ($null -eq $info) { 'unknown' } else { ('0x{0:X8}' -f [uint32]$info.LastTaskResult) }
            throw ('The O-46 SYSTEM test task timed out; Scheduler result=' + $code + '.')
        }

        $result = Get-Content -LiteralPath $resultPath -Raw | ConvertFrom-Json
        if ([int]$result.ExitCode -ne 0) {
            $kind = [string]$result.ErrorType
            if ([string]::IsNullOrWhiteSpace($kind)) { $kind = 'NativeProcessFailure' }
            throw ('The O-46 SYSTEM test command failed (' + $kind + ', exit ' + [int]$result.ExitCode + ').')
        }
        return [string[]]@($result.Output | ForEach-Object { [string]$_ })
    }
    finally {
        if ($registered) {
            $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
            if ($null -ne $task -and $task.State -eq 'Running') {
                Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
            }
            Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
        }
        foreach ($file in @($payloadPath, $resultPath, $runnerPath)) {
            if (Test-Path -LiteralPath $file -PathType Leaf) {
                Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

function Invoke-LegacyStateResumeRegression {
    Write-Host '== Regression: fresh PostgreSQL provisioning rolls back on SQL failure; legacy ready State resumes without cluster reinitialization =='
    $provisioningRoot = Join-Path $env:ProgramData 'MD-Gsm\Provisioning'
    $postgresDataRoot = Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18'
    $dataDirectory = Join-Path $postgresDataRoot 'data'
    $pgInstallRoot = Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18'
    $statePath = Join-Path (Join-Path $provisioningRoot 'PostgreSQL') 'cluster-state.json'
    $connectionFile = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
    $postgresServiceName = 'MDGsmPostgreSQL18'
    $apiServiceName = 'MDGsmApi'
    $archivePath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\artifacts\dependencies\postgresql-18.7-2-windows-x64-binaries.zip'))
    $provisionerPath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\installer\Provision-MDGsmCentralDatabase.ps1'))
    $sourceProvisioningDirectory = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\database\provisioning'))
    $sourceOperationsDirectory = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\database\operations'))
    $testRoot = Join-Path $env:TEMP ('MDGsm-FreshProvisioning-Rollback-' + [Guid]::NewGuid().ToString('N'))
    $sourceSqlDirectory = Join-Path $testRoot 'complete-sql-bundle'
    $migratorPath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\artifacts\windows-publish\migrator\MDGsm.DbMigrator.exe'))
    $migrationSetupScript = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\installer\Apply-MDGsmApplicationMigrations.ps1'))
    $migrationCredentialFile = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Migration\migration-login.dpapi'
    $missingSqlDirectory = Join-Path $testRoot 'missing-sql'
    $invalidSqlDirectory = Join-Path $testRoot 'invalid-sql'
    $forbiddenPaths = @($provisioningRoot, $postgresDataRoot, $pgInstallRoot, $connectionFile)
    $legacyFixtureServiceCreated = $false
    $legacyFixtureStateCreated = $false

    foreach ($path in @($provisioningRoot, $postgresDataRoot, $pgInstallRoot, $connectionFile, $migrationCredentialFile)) {
        if (Test-Path -LiteralPath $path) {
            throw ('Fresh-provisioning rollback regression requires an untouched runner; refusing to alter pre-existing path: ' + $path)
        }
    }
    foreach ($serviceName in @($postgresServiceName, $apiServiceName)) {
        if ($null -ne (Get-Service -Name $serviceName -ErrorAction SilentlyContinue)) {
            throw ('Fresh-provisioning rollback regression requires no pre-existing product service: ' + $serviceName)
        }
    }
    foreach ($requiredPath in @($archivePath, $provisionerPath, $migratorPath, $migrationSetupScript,
            (Join-Path $sourceProvisioningDirectory '0000-create-database.sql'),
            (Join-Path $sourceProvisioningDirectory '0001-create-runtime-group.sql'),
            (Join-Path $sourceProvisioningDirectory '0002-create-api-login.sql'),
            (Join-Path $sourceProvisioningDirectory '0003-grant-connect.sql'),
            (Join-Path $sourceOperationsDirectory 'identityaccess-runtime-role-grants.sql'),
            (Join-Path $sourceOperationsDirectory 'organization-first-run-runtime-role-grants.sql'),
            (Join-Path $sourceOperationsDirectory 'accounting-first-run-runtime-role-grants.sql'),
            (Join-Path $sourceOperationsDirectory 'auditsecurity-runtime-role-grants.sql'))) {
        if (-not (Test-Path -LiteralPath $requiredPath -PathType Leaf)) {
            throw ('A required regression input is missing: ' + $requiredPath)
        }
    }

    New-Item -ItemType Directory -Path $sourceSqlDirectory -Force | Out-Null
    Copy-Item -Path (Join-Path $sourceProvisioningDirectory '*') -Destination $sourceSqlDirectory -Force
    New-Item -ItemType Directory -Path $missingSqlDirectory -Force | Out-Null
    New-Item -ItemType Directory -Path $invalidSqlDirectory -Force | Out-Null
    Copy-Item -Path (Join-Path $sourceSqlDirectory '*') -Destination $missingSqlDirectory -Force
    Copy-Item -Path (Join-Path $sourceSqlDirectory '*') -Destination $invalidSqlDirectory -Force

    try {
        # Missing SQL must fail before PostgreSQL binaries, service, state or
        # credentials are created.
        Remove-Item -LiteralPath (Join-Path $missingSqlDirectory '0003-grant-connect.sql') -Force
        $missingArguments = @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$provisionerPath,
            '-InstallDirectory',$installDirectory,'-PostgreSqlArchivePath',$archivePath,'-ProvisioningSqlDirectory',$missingSqlDirectory,
            '-OperationsSqlDirectory',$sourceOperationsDirectory,'-DatabaseMigratorPath',$migratorPath,
            '-ApplicationMigrationScriptPath',$migrationSetupScript)
        $missingOutput = & $powerShell51 @missingArguments 2>&1
        $missingExitCode = $LASTEXITCODE
        $missingDiagnostic = @($missingOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
        if ($missingExitCode -eq 0 -or $missingDiagnostic -notmatch '(?i)0003-grant-connect\.sql') {
            throw ('Missing SQL was not rejected by the provisioning preflight: ' + $missingDiagnostic)
        }
        foreach ($path in $forbiddenPaths) {
            if (Test-Path -LiteralPath $path) {
                throw ('Missing-SQL preflight created an artifact that should not exist: ' + $path)
            }
        }
        if ($null -ne (Get-Service -Name $postgresServiceName -ErrorAction SilentlyContinue)) {
            throw 'Missing-SQL preflight registered a PostgreSQL service before validating the SQL bundle.'
        }
        Write-Host 'PASS: missing SQL is rejected before creating PostgreSQL, state, credentials or application services.'

        # A non-empty but invalid final SQL file passes static bundle checks,
        # exercises the real DB/LOGIN provisioning path, then must roll back
        # every product-owned artifact created during this first attempt.
        [System.IO.File]::WriteAllText(
            (Join-Path $invalidSqlDirectory '0003-grant-connect.sql'),
            'THIS IS NOT VALID SQL;\n',
            [System.Text.UTF8Encoding]::new($false))
        $invalidArguments = @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$provisionerPath,
            '-InstallDirectory',$installDirectory,'-PostgreSqlArchivePath',$archivePath,'-ProvisioningSqlDirectory',$invalidSqlDirectory,
            '-OperationsSqlDirectory',$sourceOperationsDirectory,'-DatabaseMigratorPath',$migratorPath,
            '-ApplicationMigrationScriptPath',$migrationSetupScript)
        $invalidOutput = & $powerShell51 @invalidArguments 2>&1
        $invalidExitCode = $LASTEXITCODE
        $invalidDiagnostic = @($invalidOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
        if ($invalidExitCode -eq 0 -or $invalidDiagnostic -notmatch '(?i)PROVISIONING FAILURE') {
            throw ('Invalid SQL unexpectedly completed or failed outside the provisioner failure path: ' + $invalidDiagnostic)
        }
        foreach ($path in $forbiddenPaths) {
            if (Test-Path -LiteralPath $path) {
                throw ('Failed first provisioning left an owned artifact that should have been rolled back: ' + $path)
            }
        }
        foreach ($serviceName in @($postgresServiceName, $apiServiceName)) {
            if ($null -ne (Get-Service -Name $serviceName -ErrorAction SilentlyContinue)) {
                throw ('Failed first provisioning left a service registered: ' + $serviceName)
            }
        }
        Write-Host 'PASS: late SQL execution failure removed the first-install PostgreSQL service, binaries, data, State, maintenance secret and API credential.'

        # A clean retry with the approved SQL bundle must now succeed. Then
        # remove fields absent in historical State and prove Repair/resume keeps
        # the same initialized cluster and creates missing compatibility fields.
        $provisionArguments = @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$provisionerPath,
            '-InstallDirectory',$installDirectory,'-PostgreSqlArchivePath',$archivePath,'-ProvisioningSqlDirectory',$sourceSqlDirectory,
            '-OperationsSqlDirectory',$sourceOperationsDirectory,'-DatabaseMigratorPath',$migratorPath,
            '-ApplicationMigrationScriptPath',$migrationSetupScript)
        $provisionOutput = & $powerShell51 @provisionArguments 2>&1
        $provisionExitCode = $LASTEXITCODE
        if ($provisionExitCode -ne 0) {
            throw ('Clean retry could not provision PostgreSQL after the rollback: ' +
                (@($provisionOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine))
        }
        if (-not (Test-Path -LiteralPath $statePath -PathType Leaf) -or
            -not (Test-Path -LiteralPath (Join-Path $dataDirectory 'PG_VERSION') -PathType Leaf)) {
            throw 'The clean retry did not produce the expected ready State and PostgreSQL data directory.'
        }

        $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        if ($state.Status -ne 'ready' -or [string]::IsNullOrWhiteSpace([string]$state.PostgreSqlSystemIdentifier)) {
            throw 'The successful retry did not leave a ready State with a verified PostgreSQL system identifier.'
        }
        $systemIdentifierBefore = Get-TestPostgreSqlSystemIdentifier $dataDirectory
        $installationIdBefore = [string]$state.InstallationId
        $setupStateDirectory = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup'
        $setupStatePath = Join-Path $setupStateDirectory 'setup-state.json'
        $publishedApiExe = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\artifacts\windows-publish\api\MDGsm.Api.exe'))
        $setupSid = [string]$state.ProvisioningAdminSid
        $scExe = Join-Path $env:windir 'System32\sc.exe'
        if (-not (Test-Path -LiteralPath $publishedApiExe -PathType Leaf)) {
            throw 'The published API CLI is missing; the legacy lifecycle fixture cannot use the product O-46 initializer.'
        }
        if ([string]::IsNullOrWhiteSpace($setupSid)) {
            throw 'The fresh PostgreSQL State has no original elevated Setup SID for the lifecycle fixture.'
        }
        $null = [System.Security.Principal.SecurityIdentifier]::new($setupSid)
        if ($null -ne (Get-CimInstance Win32_Service -Filter "Name='MDGsmApi'" -ErrorAction SilentlyContinue)) {
            throw 'The legacy-state recovery fixture requires the MDGsmApi service name to be unused.'
        }

        # This regression models a previously completed O-46 setup whose
        # PostgreSQL State later lost its legacy InstallationId field. The
        # PostgreSQL provisioner no longer manufactures the Owner lifecycle
        # receipt; create that prerequisite through the real API CLI, with a
        # temporary stopped service registration so the exact Service SID is
        # resolvable. The temporary service and lifecycle directory are removed
        # after this isolated recovery fixture finishes.
        $createFixtureService = & $scExe create 'MDGsmApi' 'binPath=' ('"' + $publishedApiExe + '"') 'start=' 'demand' 'obj=' 'NT AUTHORITY\LocalService' 2>&1
        $createFixtureExit = $LASTEXITCODE
        if ($createFixtureExit -ne 0) {
            throw ('Could not create the temporary stopped MDGsmApi lifecycle fixture service: ' + (@($createFixtureService) -join ' '))
        }
        $legacyFixtureServiceCreated = $true
        $sidTypeOutput = & $scExe sidtype 'MDGsmApi' unrestricted 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw ('Could not configure the temporary API Service SID for lifecycle verification: ' + (@($sidTypeOutput) -join ' '))
        }
        $serviceSidOutput = & $scExe showsid 'MDGsmApi' 2>&1
        if ($LASTEXITCODE -ne 0 -or
            -not (($serviceSidOutput -join [Environment]::NewLine) -match 'S-1-5-80-(?:[0-9]+-){4}[0-9]+')) {
            throw 'The temporary lifecycle fixture service did not expose a valid service SID.'
        }

        $initializeOutput = @(Invoke-TestO46SystemCli -ApiPath $publishedApiExe -Command '--initialize-central-setup-state' -Arguments @($installationIdBefore, $setupSid))
        $initializeText = $initializeOutput -join [Environment]::NewLine
        if (
            @($initializeOutput | Where-Object { $_ -ceq 'O46_SETUP_STATE=CREATED' -or $_ -ceq 'O46_SETUP_STATE=ALREADY_EXACT' }).Count -ne 1 -or
            @($initializeOutput | Where-Object { $_ -ceq ('O46_INSTALLATION_ID=' + $installationIdBefore) }).Count -ne 1) {
            throw ('The real O-46 API CLI could not initialize the lifecycle fixture for legacy-state recovery: ' + $initializeText)
        }
        $legacyFixtureStateCreated = $true
        $setupStateBefore = Get-Content -LiteralPath $setupStatePath -Raw | ConvertFrom-Json
        if ([string]$setupStateBefore.InstallationId -cne $installationIdBefore -or
            [string]$setupStateBefore.Status -cne 'NotStarted' -or
            [string]$setupStateBefore.SetupOperationId -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$') {
            throw 'The real O-46 API CLI did not create an exact new InstallationId-bound lifecycle document.'
        }
        $setupStateAcl = Get-Acl -LiteralPath $setupStatePath -ErrorAction Stop
        $setupStateOwnerSid = ([System.Security.Principal.NTAccount]::new([string]$setupStateAcl.Owner)).Translate(
            [System.Security.Principal.SecurityIdentifier])
        if (-not $setupStateAcl.AreAccessRulesProtected -or $setupStateOwnerSid.Value -cne 'S-1-5-18' -or @($setupStateAcl.Access).Count -ne 3) {
            throw 'The O-46 lifecycle fixture did not retain the exact protected SYSTEM-owned three-principal ACL.'
        }
        if ([string]$setupStateBefore.InstallationId -cne $installationIdBefore) {
            throw 'The fresh PostgreSQL and Central Setup lifecycle InstallationIds differ before legacy-state recovery.'
        }
        if ([string]$state.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore) {
            throw 'The saved State identifier does not match pg_controldata before legacy-state recovery.'
        }
        $legacyState = [ordered]@{}
        foreach ($property in $state.PSObject.Properties) {
            if ($property.Name -cne 'PostgreSqlSystemIdentifier' -and
                $property.Name -cne 'RuntimeIdentityVerifiedAtUtc' -and
                $property.Name -cne 'InstallationId') {
                $legacyState[$property.Name] = $property.Value
            }
        }
        # The supported recovery case is an interrupted first installation,
        # not a completed Ready installation with its integrity anchor missing.
        # Mark this historical fixture as provisioning so the existing on-disk
        # cluster identifier can be re-attested without running initdb again.
        $legacyState['Status'] = 'provisioning'
        [System.IO.File]::WriteAllText($statePath, ($legacyState | ConvertTo-Json -Depth 6), [System.Text.UTF8Encoding]::new($false))
        $legacyRoundTrip = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        if ($null -ne $legacyRoundTrip.PSObject.Properties['PostgreSqlSystemIdentifier'] -or
            $null -ne $legacyRoundTrip.PSObject.Properties['RuntimeIdentityVerifiedAtUtc'] -or
            $null -ne $legacyRoundTrip.PSObject.Properties['InstallationId']) {
            throw 'The historical State fixture still contains a field that should be absent.'
        }

        $resumeOutput = & $powerShell51 @provisionArguments 2>&1
        $resumeExitCode = $LASTEXITCODE
        if ($resumeExitCode -ne 0) {
            throw ('Provisioner could not resume a valid ready State after the historical-field transformation: ' +
                (@($resumeOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine))
        }
        $resumedState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        $systemIdentifierAfter = Get-TestPostgreSqlSystemIdentifier $dataDirectory
        $resumedInstallationId = [string]$resumedState.InstallationId
        if ($resumedState.Status -ne 'ready' -or
            [string]$resumedState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore -or
            [string]::IsNullOrWhiteSpace([string]$resumedState.RuntimeIdentityVerifiedAtUtc) -or
            $systemIdentifierAfter -cne $systemIdentifierBefore -or
            $resumedInstallationId -cne $installationIdBefore -or
            $resumedInstallationId -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$') {
            throw 'Interrupted provisioning-State recovery did not preserve the existing cluster identity or restore one valid UUIDv7 InstallationId.'
        }
        if (-not (Test-Path -LiteralPath $connectionFile -PathType Leaf)) {
            throw 'The successful first install did not complete the protected API database connection credential.'
        }
        Write-Host ('PASS: after rollback, retry provisioned cleanly; interrupted provisioning-State recovery preserved cluster ID ' + $systemIdentifierBefore + ' and restored UUIDv7 InstallationId.')
    }
    finally {
        if ($legacyFixtureServiceCreated) {
            $fixtureService = Get-Service -Name 'MDGsmApi' -ErrorAction SilentlyContinue
            if ($null -ne $fixtureService -and $fixtureService.Status -ne 'Stopped') {
                & $scExe stop 'MDGsmApi' 2>&1 | Out-Null
            }
            & $scExe delete 'MDGsmApi' 2>&1 | Out-Null
            $deleteDeadline = [DateTime]::UtcNow.AddSeconds(20)
            while ($null -ne (Get-CimInstance Win32_Service -Filter "Name='MDGsmApi'" -ErrorAction SilentlyContinue) -and
                [DateTime]::UtcNow -lt $deleteDeadline) {
                Start-Sleep -Milliseconds 250
            }
            if ($null -ne (Get-CimInstance Win32_Service -Filter "Name='MDGsmApi'" -ErrorAction SilentlyContinue)) {
                throw 'The temporary MDGsmApi lifecycle fixture service could not be removed after legacy-state recovery.'
            }
        }
        if ($legacyFixtureStateCreated) {
            $remainingSetupState = Get-Content -LiteralPath $setupStatePath -Raw | ConvertFrom-Json
            if ([string]$remainingSetupState.InstallationId -cne $installationIdBefore -or
                [string]$remainingSetupState.Status -cne 'NotStarted' -or
                @($remainingSetupState.Receipts.PSObject.Properties).Count -ne 0) {
                throw 'The test lifecycle fixture changed beyond its original empty NotStarted state; refusing to remove it.'
            }
            Remove-Item -LiteralPath $setupStateDirectory -Recurse -Force -ErrorAction Stop
        }
        Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Invoke-DatabasePhaseFailureRegression {
    Write-Host '== Regression: Database phase failure aborts Setup before any application files are installed =='
    $resolvedFailureInstaller = (Resolve-Path -LiteralPath $DatabaseFailureInstallerPath -ErrorAction Stop).Path
    $log = Join-Path $env:TEMP 'MD-Gsm-Database-Phase-Failure.log'
    if (Test-Path -LiteralPath $installDirectory) { throw 'Database-phase failure regression requires the application install directory to be absent.' }
    $statePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
    $connectionFile = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
    $dataDirectory = Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18\data'
    $beforeState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    $systemIdentifierBefore = Get-TestPostgreSqlSystemIdentifier $dataDirectory
    $connectionHashBefore = (Get-FileHash -LiteralPath $connectionFile -Algorithm SHA256).Hash
    $installationIdBefore = [string]$beforeState.InstallationId
    if ($beforeState.Status -ne 'ready' -or [string]$beforeState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore -or
        $installationIdBefore -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$') {
        throw 'Database-phase failure precondition is not a complete PostgreSQL cluster with a persistent UUIDv7 InstallationId.'
    }
    $arguments = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /DIR="' + $installDirectory + '" /LOG="' + $log + '"'
    $process = Start-Process -FilePath $resolvedFailureInstaller -ArgumentList $arguments -Wait -PassThru
    if ($null -eq $process -or $process.ExitCode -eq 0) {
        $tail = if (Test-Path -LiteralPath $log) { (Get-Content -LiteralPath $log -Tail 100) -join [Environment]::NewLine } else { 'The failure-test installer did not create an Inno Setup log.' }
        throw ('The deliberately broken Database phase was not rejected by Setup.' + [Environment]::NewLine + $tail)
    }
    if (-not (Test-Path -LiteralPath $log -PathType Leaf)) { throw 'The failed Setup did not produce its diagnostic log.' }
    $setupLog = Get-Content -LiteralPath $log -Raw
    if ($setupLog -notmatch '(?i)Database' -or $setupLog -notmatch '(?i)0003-grant-connect\.sql|bundled SQL provisioning file is missing') {
        throw ('Setup did not fail specifically in the injected Database phase. Log tail:' +
            [Environment]::NewLine + ((Get-Content -LiteralPath $log -Tail 100) -join [Environment]::NewLine))
    }
    foreach ($forbiddenPath in @((Join-Path $installDirectory 'MDGsm.Desktop.exe'),
        (Join-Path (Join-Path $installDirectory 'Api') 'MDGsm.Api.exe'), (Join-Path $installDirectory 'unins000.exe'))) {
        if (Test-Path -LiteralPath $forbiddenPath -PathType Leaf) {
            throw ('Database phase failed but Setup copied an application file before aborting: ' + $forbiddenPath)
        }
    }
    if ($null -ne (Get-Service -Name $serviceName -ErrorAction SilentlyContinue)) {
        throw 'The failed first Setup left an API Windows service registered.'
    }
    $postgresService = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
    $afterState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    $systemIdentifierAfter = Get-TestPostgreSqlSystemIdentifier $dataDirectory
    $connectionHashAfter = (Get-FileHash -LiteralPath $connectionFile -Algorithm SHA256).Hash
    if ($null -eq $postgresService -or $postgresService.Status -ne 'Running' -or $afterState.Status -ne 'ready' -or
        [string]$afterState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore -or
        [string]$afterState.InstallationId -cne $installationIdBefore -or
        $systemIdentifierAfter -cne $systemIdentifierBefore -or $connectionHashAfter -cne $connectionHashBefore) {
        throw 'Database-phase rollback did not preserve the PostgreSQL service, cluster identity, InstallationId, ready State and protected API credential for retry.'
    }
    Write-Host 'PASS: injected Database phase failure returned nonzero, copied no Desktop/API/uninstaller files, left no API service, and preserved the ready PostgreSQL cluster and secret for retry.'
}


function Invoke-DatabaseRepairFailureRegression {
    Write-Host '== Regression: failed Database phase during Repair restores the existing API service =='
    $resolvedFailureInstaller = (Resolve-Path -LiteralPath $DatabaseFailureInstallerPath -ErrorAction Stop).Path
    $log = Join-Path $env:TEMP 'MD-Gsm-Database-Repair-Failure.log'
    $desktopExe = Join-Path $installDirectory 'MDGsm.Desktop.exe'
    $apiExe = Join-Path (Join-Path $installDirectory 'Api') 'MDGsm.Api.exe'
    $statePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
    $connectionFile = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
    $dataDirectory = Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18\data'

    foreach ($path in @($desktopExe, $apiExe, $statePath, $connectionFile)) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            throw ('Repair-failure regression requires the completed initial installation; missing: ' + $path)
        }
    }

    $beforeService = Get-CimInstance Win32_Service -Filter ("Name='" + $serviceName + "'") -ErrorAction Stop
    if ($beforeService.State -ne 'Running' -or
        -not [string]::Equals(([string]$beforeService.StartName).Trim(), 'NT AUTHORITY\LocalService', [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Repair-failure regression requires the API service to be running as LocalService before Repair.'
    }
    $beforeState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    $systemIdentifierBefore = Get-TestPostgreSqlSystemIdentifier $dataDirectory
    $desktopHashBefore = (Get-FileHash -LiteralPath $desktopExe -Algorithm SHA256).Hash
    $apiHashBefore = (Get-FileHash -LiteralPath $apiExe -Algorithm SHA256).Hash
    $connectionHashBefore = (Get-FileHash -LiteralPath $connectionFile -Algorithm SHA256).Hash
    $installationIdBefore = [string]$beforeState.InstallationId
    if ($beforeState.Status -ne 'ready' -or
        [string]$beforeState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore) {
        throw 'Repair-failure regression did not start from a ready, identity-verified PostgreSQL cluster.'
    }

    $arguments = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /DIR="' + $installDirectory + '" /LOG="' + $log + '"'
    $process = Start-Process -FilePath $resolvedFailureInstaller -ArgumentList $arguments -Wait -PassThru
    if ($null -eq $process -or $process.ExitCode -eq 0) {
        $tail = if (Test-Path -LiteralPath $log) { (Get-Content -LiteralPath $log -Tail 100) -join [Environment]::NewLine } else { 'The failure-test installer did not create an Inno Setup log.' }
        throw ('The deliberately broken Database phase was not rejected during Repair.' + [Environment]::NewLine + $tail)
    }
    if (-not (Test-Path -LiteralPath $log -PathType Leaf)) { throw 'The failed Repair did not produce its diagnostic log.' }
    $setupLog = Get-Content -LiteralPath $log -Raw
    if ($setupLog -notmatch '(?i)Database' -or
        $setupLog -notmatch '(?i)0003-grant-connect\.sql|bundled SQL provisioning file is missing') {
        throw ('Repair did not fail specifically in the injected Database phase. Log tail:' +
            [Environment]::NewLine + ((Get-Content -LiteralPath $log -Tail 100) -join [Environment]::NewLine))
    }

    $afterService = Get-CimInstance Win32_Service -Filter ("Name='" + $serviceName + "'") -ErrorAction SilentlyContinue
    if ($null -eq $afterService -or $afterService.State -ne 'Running' -or
        -not [string]::Equals(([string]$afterService.StartName).Trim(), [string]$beforeService.StartName, [StringComparison]::OrdinalIgnoreCase) -or
        -not [string]::Equals([string]$afterService.PathName, [string]$beforeService.PathName, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'A failed Repair did not restore the pre-existing API service registration and Running state.'
    }

    $afterState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    $systemIdentifierAfter = Get-TestPostgreSqlSystemIdentifier $dataDirectory
    $postgresService = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
    if ($null -eq $postgresService -or $postgresService.Status -ne 'Running' -or
        $afterState.Status -ne 'ready' -or
        [string]$afterState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore -or
        [string]$afterState.InstallationId -cne $installationIdBefore -or
        $systemIdentifierAfter -cne $systemIdentifierBefore -or
        (Get-FileHash -LiteralPath $desktopExe -Algorithm SHA256).Hash -cne $desktopHashBefore -or
        (Get-FileHash -LiteralPath $apiExe -Algorithm SHA256).Hash -cne $apiHashBefore -or
        (Get-FileHash -LiteralPath $connectionFile -Algorithm SHA256).Hash -cne $connectionHashBefore) {
        throw 'Failed Repair changed installed binaries, the ready PostgreSQL cluster, InstallationId or protected API credential.'
    }
    Write-Host 'PASS: failed Repair stopped Setup, restored the pre-existing API service, and preserved application binaries, PostgreSQL cluster, InstallationId and protected API credential.'
}

Invoke-LegacyStateResumeRegression
Invoke-DatabasePhaseFailureRegression
Write-Host '== Initial system-wide installation / retry after controlled Database failure =='
Invoke-SystemInstaller -Phase 'initial-install' -WizardLaunchSmoke

$wizardLaunchProofPath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup\wizard-launch.ready'
if (-not (Test-Path -LiteralPath $wizardLaunchProofPath -PathType Leaf)) {
    throw 'Central Setup launched the Wizard without its post-provisioning readiness receipt.'
}
$wizardLaunchProof = Get-Content -LiteralPath $wizardLaunchProofPath
$wizardLaunchDatabaseStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
$wizardLaunchDatabaseState = Get-Content -LiteralPath $wizardLaunchDatabaseStatePath -Raw | ConvertFrom-Json
$expectedWizardProofLines = @(
    'O46_WIZARD_READY_V1',
    ('InstallationId=' + [string]$wizardLaunchDatabaseState.InstallationId),
    ('AuthorizedOperatorSid=' + [string]$wizardLaunchDatabaseState.ProvisioningAdminSid),
    'SecurityProfile=O46_SECURITY_PROFILE=SOFTWARE_KSP_ROLLBACKABLE',
    'EnablePipe=true',
    'ShowWizard=true',
    'DesktopWizard=true'
)
foreach ($expectedLine in $expectedWizardProofLines) {
    if ($wizardLaunchProof -cnotcontains $expectedLine) {
        throw ('The Wizard launch readiness receipt is missing exact evidence: ' + $expectedLine)
    }
}
$operationLine = @($wizardLaunchProof | Where-Object { $_ -cmatch '^SetupOperationId=' })
if ($operationLine.Count -ne 1 -or
    [string]$operationLine[0].Substring('SetupOperationId='.Length) -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$') {
    throw 'The Wizard launch readiness receipt has no exact UUIDv7 SetupOperationId.'
}
if (-not (Test-Path -LiteralPath (Join-Path $installDirectory 'MDGsm.Desktop.exe') -PathType Leaf)) {
    throw 'Desktop executable is not under Program Files\MD-Gsm.'
}
if (-not (Test-Path -LiteralPath (Join-Path $installDirectory 'Api\MDGsm.Api.exe') -PathType Leaf)) {
    throw 'API executable is not under Program Files\MD-Gsm\Api.'
}

Write-Host '== Launch installed Persons Desktop and validate installed API endpoint =='
& (Join-Path $PSScriptRoot 'Test-InstalledPersonsDesktop.ps1') -InstallDirectory $installDirectory
Assert-KeyProvisionedMarker 'initial-install'

# The setup identity must not read the file. The installer itself verifies the
# exact file and directory DACLs before starting the service; service startup
# validates successful DPAPI unprotection under NT SERVICE\MDGsmApi.
Assert-ServiceReady 'initial-install'

$initialNetworkConfig = Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15
$initialBootstrap = $initialNetworkConfig.IdentityAccess.O46Bootstrap
$initialDatabaseStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
$initialDatabaseState = Get-Content -LiteralPath $initialDatabaseStatePath -Raw | ConvertFrom-Json
$initialDesktopSettings = Get-Content -LiteralPath (Join-Path $installDirectory 'appsettings.json') -Raw | ConvertFrom-Json
$initialDesktopBootstrap = $initialDesktopSettings.IdentityAccess.O46Bootstrap
if ($initialBootstrap.EnablePipe -isnot [bool] -or -not [bool]$initialBootstrap.EnablePipe -or
    $initialBootstrap.ShowWizard -isnot [bool] -or -not [bool]$initialBootstrap.ShowWizard -or
    [string]$initialBootstrap.InstallationId -cne [string]$initialDatabaseState.InstallationId -or
    [string]$initialBootstrap.AuthorizedOperatorSid -cne [string]$initialDatabaseState.ProvisioningAdminSid -or
    [string]$initialBootstrap.SecurityProfile -cne 'O46_SECURITY_PROFILE=SOFTWARE_KSP_ROLLBACKABLE') {
    throw 'Central Setup did not enable the local O-46 Pipe with the exact operator/InstallationId and validated Software KSP profile.'
}
if ($initialDesktopBootstrap.ShowWizard -isnot [bool] -or -not [bool]$initialDesktopBootstrap.ShowWizard -or
    [string]$initialDesktopBootstrap.InstallationId -cne [string]$initialDatabaseState.InstallationId -or
    [string]$initialDesktopBootstrap.SecurityProfile -cne [string]$initialBootstrap.SecurityProfile) {
    throw 'Central Setup did not enable the Desktop Wizard against the exact InstallationId and security profile.'
}
$pipeRights = [System.IO.Pipes.PipeAccessRights]::ReadData -bor
    [System.IO.Pipes.PipeAccessRights]::WriteData -bor
    [System.IO.Pipes.PipeAccessRights]::ReadAttributes -bor
    [System.IO.Pipes.PipeAccessRights]::Synchronize
$pipeProbe = [System.IO.Pipes.NamedPipeClientStream]::new(
    '.',
    'MDGsm.O46.OwnerBootstrap.v1',
    $pipeRights,
    [System.IO.Pipes.PipeOptions]::Asynchronous,
    [System.Security.Principal.TokenImpersonationLevel]::Impersonation,
    [System.IO.HandleInheritability]::None)
try {
    $pipeProbe.Connect(10000)
    $probePayload = [System.Text.Encoding]::UTF8.GetBytes('{"protocolVersion":1,"operation":"invalid"}')
    $probeHeader = [BitConverter]::GetBytes([uint32]$probePayload.Length)
    $pipeProbe.Write($probeHeader, 0, $probeHeader.Length)
    $pipeProbe.Write($probePayload, 0, $probePayload.Length)
    $pipeProbe.Flush()
    $responseHeader = [byte[]]::new(4)
    $pipeProbe.ReadExactly($responseHeader, 0, $responseHeader.Length)
    $responseLength = [BitConverter]::ToUInt32($responseHeader, 0)
    if ($responseLength -eq 0 -or $responseLength -gt 65536) {
        throw 'The local O-46 Pipe did not return a bounded response to the non-secret qualification request.'
    }
    $responsePayload = [byte[]]::new([int]$responseLength)
    try {
        $pipeProbe.ReadExactly($responsePayload, 0, $responsePayload.Length)
        $pipeProbeReply = [System.Text.Encoding]::UTF8.GetString($responsePayload) | ConvertFrom-Json -ErrorAction Stop
        if ([int]$pipeProbeReply.protocolVersion -ne 1 -or
            [string]$pipeProbeReply.status -cne 'unsupported-operation') {
            throw 'The O-46 Pipe qualification response was not the expected sanitized unsupported-operation result.'
        }
    }
    finally {
        [System.Array]::Clear($responsePayload, 0, $responsePayload.Length)
    }
    Write-Host 'PASS: Central Setup enabled the actual local O-46 Named Pipe for the exact Setup operator and returned a bounded, sanitized response.'
}
finally {
    $pipeProbe.Dispose()
}
Write-Host 'PASS: The Desktop Wizard is configured for this exact InstallationId and validated Software KSP assurance profile.'
Assert-DatabaseProvisioning 'initial-install'

# Capture the successful first-install evidence before the intentional failed-Repair
# regression reuses and resets the same temporary orchestration log.
$initialSetupLog = Join-Path $env:TEMP 'MD-Gsm-ApiServiceSetup.log'
if (-not (Test-Path -LiteralPath $initialSetupLog -PathType Leaf)) {
    throw 'Central Server Setup did not leave its initial service orchestration evidence log.'
}
$initialSetupEvidence = Get-Content -LiteralPath $initialSetupLog -Raw
Invoke-DatabaseRepairFailureRegression

Write-Host '== Verify the privileged O-46 DBA initializer is not shipped with the product =='
$packagedO46DbaTool = Join-Path $installDirectory 'Initialize-MDGsmO46DatabaseAuthorization.ps1'
if (Test-Path -LiteralPath $packagedO46DbaTool) {
    throw 'The product installer must not ship the privileged O-46 DBA initializer; its role/membership mutation is CI-only.'
}
Write-Host 'PASS: no privileged O-46 DBA helper was installed under Program Files.'

Write-Host '== Exercise the O-46 DBA initializer source only against the disposable installer cluster =='
if (-not (Test-Path -LiteralPath $o46DbaTool -PathType Leaf)) {
    throw 'The CI-only O-46 local DBA initializer source is missing; the privileged helper must not be packaged with the product installer.'
}
$initialClusterState = Get-Content -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json') -Raw | ConvertFrom-Json
$o46Confirmation = 'APPLY O46 AUTHORIZATION ON ' + $env:COMPUTERNAME
$windowsPowerShell = Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\powershell.exe'

function Invoke-WindowsPowerShell51Script {
    param([Parameter(Mandatory = $true)][string] $ScriptPath,[Parameter(Mandatory = $true)][hashtable] $ScriptParameters)
    $resolvedScriptPath = (Resolve-Path -LiteralPath $ScriptPath -ErrorAction Stop).Path
    $launcherPath = Join-Path $env:TEMP ('MDGsm-Ps51-' + [Guid]::NewGuid().ToString('N') + '.ps1')
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add('$ErrorActionPreference = ''Stop''')
    $lines.Add('trap { [Console]::Out.WriteLine(''O46_LAUNCHER_ERROR_TYPE='' + $_.Exception.GetType().Name); [Console]::Out.WriteLine(''O46_LAUNCHER_HRESULT=0x'' + ([int]$_.Exception.HResult).ToString(''X8'')); exit 1 }')
    $lines.Add('$targetParameters = @{}')
    $lines.Add('$targetScript = ' + ("'" + $resolvedScriptPath.Replace("'", "''") + "'"))
    foreach ($entry in $ScriptParameters.GetEnumerator()) {
        $key = "'" + ([string]$entry.Key).Replace("'", "''") + "'"
        if ($entry.Value -is [bool]) { $value = if ($entry.Value) { '$true' } else { '$false' } }
        else { $value = "'" + ([string]$entry.Value).Replace("'", "''") + "'" }
        $lines.Add('$targetParameters[' + $key + '] = ' + $value)
    }
    $lines.Add('$global:LASTEXITCODE = 0')
    $lines.Add('$script:targetFailed = $false')
    $lines.Add('$script:targetExitCode = 0')
    $lines.Add('try {')
    $lines.Add('    & $targetScript @targetParameters 2>&1 | ForEach-Object {')
    $lines.Add('        $item = $_')
    $lines.Add('        $line = [string]$item')
    $lines.Add('        if ($line -match ''^(O46_STAGE=|O46_ERROR_TYPE=|O46_JOURNAL_ERROR_TYPE=|O46_JOURNAL_STAGE=)'' -or $item -is [System.Management.Automation.ErrorRecord]) { $script:targetFailed = $true }')
    $lines.Add('        if ($line -match ''^(O46_SCRIPT_ENTRY=BOUND_PARAMETERS|O46_STATE=(EXACT|UNINITIALIZED)|POSTGRESQL_SYSTEM_IDENTIFIER=\d{10,20}|O46_CHANGE=(APPLIED_BY_EXPLICIT_LOCAL_DBA_OPERATION|NO_OP_ALREADY_EXACT|NOT_APPLIED)|MIGRATIONS_0010_0017=(NOT_APPLIED|APPLIED)|ROUTINES=(NOT_CREATED|CREATED)|PRODUCT_RUNTIME=(NOT_ACTIVATED|ACTIVATED)|O46_STAGE=[A-Z0-9_]+|O46_ERROR_TYPE=[A-Za-z0-9_.]+|O46_SQLSTATE=[A-Z0-9_]+|O46_ERROR_CATEGORY=[A-Z_]+|O46_STDERR_LINES=\d{1,6}|O46_STDERR_SHA256=[0-9a-f]{64}|O46_JOURNAL_DIRECTORY=(CREATED_AND_VERIFIED|ALREADY_EXACT|NOT_CREATED)|O46_JOURNAL_(ROOT|COMMITTED|PREPARED)_SECURITY_SHA256=[0-9a-f]{64}|O46_JOURNAL_WIN32_ERROR_CODE=\d{1,10}|O46_JOURNAL_ERROR_TYPE=[A-Za-z0-9_.]+|O46_JOURNAL_STAGE=[A-Z0-9_]+|O46_JOURNAL_ROOT_CAUSE_TYPE=[A-Za-z0-9_.]+|O46_JOURNAL_ROOT_CAUSE_HRESULT=|O46_JOURNAL_ERROR_ID=|O46_JOURNAL_ERROR_CATEGORY=|O46_JOURNAL_ERROR_REASON=|O46_JOURNAL_COMMAND=0x[0-9A-Fa-f]{8}|O46_JOURNAL_ERROR_ID=[A-Za-z0-9_.-]{1,128}|O46_JOURNAL_ERROR_CATEGORY=[A-Za-z0-9_.-]{1,64}|O46_JOURNAL_ERROR_REASON=[A-Za-z0-9_.-]{1,128}|O46_JOURNAL_COMMAND=[A-Za-z0-9_.-]{1,128}|TARGET_SCRIPT_ERROR=[A-Za-z0-9_.]+|O46_LAUNCHER_ERROR_TYPE=[A-Za-z0-9_.]+|O46_LAUNCHER_HRESULT=0x[0-9A-Fa-f]{8}|O46_INSTALLATION_ID=[0-9a-fA-F-]{36}|O46_SERVICE_SID=S-1-[0-9-]+|O46_CNG_KEYS=[A-Z_]+|O46_TPM_NV=[A-Z_]+|O46_RUNTIME=[A-Z_]+|NOTE=)'' ) { [Console]::Out.WriteLine($line) }')
    $lines.Add('        elseif ($item -is [System.Management.Automation.ErrorRecord]) { [Console]::Out.WriteLine(''TARGET_SCRIPT_ERROR='' + $item.Exception.GetType().Name) }')
    $lines.Add('    }')
    $lines.Add('    $script:targetExitCode = [int]$LASTEXITCODE')
    $lines.Add('}')
    $lines.Add('catch {')
    $lines.Add('    [Console]::Out.WriteLine(''O46_LAUNCHER_ERROR_TYPE='' + $_.Exception.GetType().Name)')
    $lines.Add('    [Console]::Out.WriteLine(''O46_LAUNCHER_HRESULT=0x'' + ([int]$_.Exception.HResult).ToString(''X8''))')
    $lines.Add('    $script:targetFailed = $true')
    $lines.Add('}')
    $lines.Add('if ($script:targetFailed -or $script:targetExitCode -ne 0) { exit 1 }')
    $lines.Add('exit 0')
    [System.IO.File]::WriteAllText($launcherPath, ($lines -join [Environment]::NewLine), [System.Text.UTF8Encoding]::new($true))
    $process = $null
    try {
        $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
        $startInfo.FileName = $windowsPowerShell
        $startInfo.UseShellExecute = $false
        $startInfo.CreateNoWindow = $true
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true
        foreach ($arg in @('-NoLogo','-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$launcherPath)) { $startInfo.ArgumentList.Add([string]$arg) }
        $process = [System.Diagnostics.Process]::new()
        $process.StartInfo = $startInfo
        if (-not $process.Start()) { throw 'Windows PowerShell 5.1 launcher could not be started.' }
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(120000)) { $process.Kill(); throw 'Windows PowerShell 5.1 launcher timed out.' }
        $process.WaitForExit()
        [pscustomobject]@{ ExitCode=$process.ExitCode; StdOut=$stdoutTask.GetAwaiter().GetResult(); StdErr=$stderrTask.GetAwaiter().GetResult() }
    }
    finally { if ($null -ne $process) { $process.Dispose() }; Remove-Item -LiteralPath $launcherPath -Force -ErrorAction SilentlyContinue }
}

function Test-O46JournalRootEntryExists {
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [switch] $AllowRecordedServiceSid
    )

    # The Journal root intentionally grants access only to SYSTEM and the API
    # service SID. Directory.Exists maps access denied to false for the
    # interactive administrator. Use the product helper's bounded
    # SeBackupPrivilege read path instead.
    $fullPath = [System.IO.Path]::GetFullPath($Path)
    $installationLeaf = Split-Path -Path $fullPath -Leaf
    if ($installationLeaf -in @('committed', 'prepared')) {
        # Resolve either child to its common InstallationId root. The helper
        # validates the root plus both inherited child ACLs in one safe probe.
        $fullPath = Split-Path -Path $fullPath -Parent
        $installationLeaf = Split-Path -Path $fullPath -Leaf
    }
    if ($installationLeaf -notmatch '^[0-9a-fA-F]{32}$') {
        throw 'The Journal verification path does not resolve to a canonical UUIDv7 InstallationId root.'
    }

    $installationId = [Guid]::ParseExact($installationLeaf, 'N')
    $confirmation = 'CREATE O46 JOURNAL DIRECTORY ON ' + $env:COMPUTERNAME +
        ' FOR ' + $installationId.ToString('D')

    # Inno Uninstall removes the installed helper together with Program Files.
    # After uninstall, use the same verified repository source as a read-only
    # probe; never copy it back into the customer's application directory.
    $journalProbeScript = $o46JournalDirectoryTool
    if (-not (Test-Path -LiteralPath $journalProbeScript -PathType Leaf)) {
        $journalProbeScript = Join-Path $PSScriptRoot '..\installer\Initialize-MDGsmO46JournalDirectory.ps1'
    }
    if (-not (Test-Path -LiteralPath $journalProbeScript -PathType Leaf)) {
        return $false
    }

    # Prefer the live Service SID whenever MDGsmApi is registered: the helper
    # itself verifies LocalService + UNRESTRICTED and resolves the service SID
    # from SCM. A log-derived SID is only a fallback after the API uninstall
    # has deliberately removed that registration.
    $probeParameters = @{
        InstallationId = $installationId.ToString('D')
        OperatorConfirmsDesignatedHost = $true
        TypedHostConfirmation = $confirmation
        Confirm = $false
        WhatIf = $true
    }
    $liveService = Get-CimInstance -ClassName Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
    if ($null -eq $liveService) {
        if (-not $AllowRecordedServiceSid) {
            return $false
        }

        $setupEvidencePath = Join-Path $env:TEMP 'MD-Gsm-ApiServiceSetup.log'
        if (-not (Test-Path -LiteralPath $setupEvidencePath -PathType Leaf)) {
            throw 'The post-uninstall Journal probe has no successful Central Setup evidence log.'
        }
        $setupEvidenceText = Get-Content -LiteralPath $setupEvidencePath -Raw
        $serviceSidMatches = [regex]::Matches(
            $setupEvidenceText,
            '(?m)^.*Central Setup Journal evidence: O46_SERVICE_SID=(S-1-5-80-(?:[0-9]+-){4}[0-9]+).*$')
        if ($serviceSidMatches.Count -ne 1) {
            throw 'The post-uninstall Journal probe could not identify exactly one previously attested MDGsmApi Service SID.'
        }
        $expectedServiceSid = [System.Security.Principal.SecurityIdentifier]::new(
            $serviceSidMatches[0].Groups[1].Value)
        $probeParameters.ExpectedServiceSid = $expectedServiceSid.Value
    }

    # WhatIf prevents creation or repair if the requested Journal is absent.
    # Existing state is fully read back and checked without changing any ACL.
    $probe = Invoke-WindowsPowerShell51Script -ScriptPath $journalProbeScript -ScriptParameters $probeParameters
    $output = @($probe.StdOut -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $outputText = $output -join [Environment]::NewLine

    $safeProbeDiagnostics = @($output | Where-Object {
        $_ -match '^(O46_JOURNAL_DIRECTORY=|O46_JOURNAL_STAGE=|O46_JOURNAL_ERROR_TYPE=|O46_JOURNAL_ROOT_CAUSE_TYPE=|O46_JOURNAL_ROOT_CAUSE_HRESULT=|O46_JOURNAL_WIN32_ERROR_CODE=|O46_JOURNAL_ERROR_ID=|O46_JOURNAL_ERROR_CATEGORY=|O46_JOURNAL_ERROR_REASON=|O46_JOURNAL_COMMAND=|O46_INSTALLATION_ID=|O46_SERVICE_SID=|O46_CNG_KEYS=|O46_TPM_NV=|O46_RUNTIME=|TARGET_SCRIPT_ERROR=|O46_LAUNCHER_ERROR_TYPE=|O46_LAUNCHER_HRESULT=)'
    })
    $stderrLineCount = @(([string]$probe.StdErr -split '\r?\n') | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }).Count
    if ([int]$probe.ExitCode -ne 0) {
        throw ('The read-only O-46 Journal probe failed. ExitCode=' + [string]$probe.ExitCode +
            '; SafeDiagnostics=' + ($safeProbeDiagnostics -join ' | ') +
            '; StderrLines=' + [string]$stderrLineCount)
    }
    # Validate stdout as individual exact marker records. Do not regex-match the
    # concatenated host output: PowerShell 5.1/.NET stdout normalization can
    # vary between Windows runners even when the marker record is present.
    $exactDirectoryMarkers = @($output | Where-Object {
        [string]::Equals([string]$_, 'O46_JOURNAL_DIRECTORY=ALREADY_EXACT', [System.StringComparison]::Ordinal)
    })
    if ($exactDirectoryMarkers.Count -ne 1) {
        throw ('The read-only O-46 Journal probe did not emit exactly one ALREADY_EXACT marker. ' +
            'SafeDiagnostics=' + ($safeProbeDiagnostics -join ' | '))
    }

    $requiredExactMarkers = @(
        ('O46_INSTALLATION_ID=' + $installationId.ToString('D'))
        'O46_CNG_KEYS=NOT_CREATED'
        'O46_TPM_NV=NOT_CREATED'
        'O46_RUNTIME=NOT_ACTIVATED'
    )
    foreach ($requiredMarker in $requiredExactMarkers) {
        $markerMatches = @($output | Where-Object {
            [string]::Equals([string]$_, $requiredMarker, [System.StringComparison]::Ordinal)
        })
        if ($markerMatches.Count -ne 1) {
            throw ('The read-only O-46 Journal probe did not emit exactly one required marker: ' +
                $requiredMarker + '; SafeDiagnostics=' + ($safeProbeDiagnostics -join ' | '))
        }
    }

    foreach ($descriptorName in @('ROOT', 'COMMITTED', 'PREPARED')) {
        $descriptorMarkers = @($output | Where-Object {
            $_ -match ('^O46_JOURNAL_' + $descriptorName + '_SECURITY_SHA256=[0-9a-f]{64}$')
        })
        if ($descriptorMarkers.Count -ne 1) {
            throw ('The read-only O-46 Journal probe did not return exactly one ' + $descriptorName + ' Owner+DACL fingerprint. ' +
                'SafeDiagnostics=' + ($safeProbeDiagnostics -join ' | '))
        }
    }
    return $true
}

$wrongHostResult = Invoke-WindowsPowerShell51Script -ScriptPath $o46DbaTool -ScriptParameters @{
    OperatorConfirmsDesignatedCentralHost = $true
    ExpectedSystemIdentifier = '0000000000'
    TypedHostConfirmation = $o46Confirmation
    Confirm = $false
}
$wrongHostOutput = @($wrongHostResult.StdOut -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
if ($wrongHostResult.ExitCode -eq 0 -or
    -not (($wrongHostOutput -join [Environment]::NewLine) -match 'O46_STAGE=READ_INSTALLER_STATE')) {
    throw ('The O-46 DBA initializer did not reject the mismatched PostgreSQL system identifier at the installer-state identity gate. ExitCode=' +
        [string]$wrongHostResult.ExitCode + '; SafeDiagnostics=' + ($wrongHostOutput -join ' | '))
}
$wrongConfirmationResult = Invoke-WindowsPowerShell51Script -ScriptPath $o46DbaTool -ScriptParameters @{
    OperatorConfirmsDesignatedCentralHost = $true
    ExpectedSystemIdentifier = [string]$initialClusterState.PostgreSqlSystemIdentifier
    TypedHostConfirmation = 'WRONG HOST CONFIRMATION PHRASE'
    Confirm = $false
}
$wrongConfirmationOutput = @($wrongConfirmationResult.StdOut -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
if ($wrongConfirmationResult.ExitCode -eq 0 -or
    -not (($wrongConfirmationOutput -join [Environment]::NewLine) -match 'O46_STAGE=READ_EXISTING_O46_AUTHORIZATION_STATE')) {
    throw ('The O-46 DBA initializer did not reject the incorrect typed target-host confirmation at the authorization-state gate. ExitCode=' +
        [string]$wrongConfirmationResult.ExitCode + '; SafeDiagnostics=' + ($wrongConfirmationOutput -join ' | '))
}
$o46DbaResult = Invoke-WindowsPowerShell51Script -ScriptPath $o46DbaTool -ScriptParameters @{
    OperatorConfirmsDesignatedCentralHost = $true
    ExpectedSystemIdentifier = [string]$initialClusterState.PostgreSqlSystemIdentifier
    TypedHostConfirmation = $o46Confirmation
    Confirm = $false
}
$o46DbaOutput = @($o46DbaResult.StdOut -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
$o46DbaExitCode = [int]$o46DbaResult.ExitCode
if ($o46DbaExitCode -ne 0 -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'O46_STATE=EXACT') -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'O46_CHANGE=APPLIED_BY_EXPLICIT_LOCAL_DBA_OPERATION') -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'MIGRATIONS_0010_0017=NOT_APPLIED')) {
    $safeO46Diagnostics = @($o46DbaOutput | ForEach-Object {
        $line = [string]$_
        if ($line -match '^(O46_SCRIPT_ENTRY=|O46_STATE=|O46_STAGE=|POSTGRESQL_SYSTEM_IDENTIFIER=|O46_CHANGE=|MIGRATIONS_0010_0017=|ROUTINES=|PRODUCT_RUNTIME=|O46_ERROR_TYPE=|O46_SQLSTATE=|O46_ERROR_CATEGORY=|O46_STDERR_LINES=|O46_STDERR_SHA256=|NOTE=)') { $line }
    })
    $stderrBytes = [System.Text.Encoding]::UTF8.GetBytes([string]$o46DbaResult.StdErr)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $stderrDigest = [System.BitConverter]::ToString($sha.ComputeHash($stderrBytes)).Replace('-', '').ToLowerInvariant() }
    finally { [System.Array]::Clear($stderrBytes, 0, $stderrBytes.Length); $sha.Dispose() }
    $stderrLineCount = @(([string]$o46DbaResult.StdErr -split '\r?\n') | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }).Count
    throw ('The explicit O-46 local DBA operation failed or returned an unexpected result in the disposable PostgreSQL cluster. ExitCode=' +
        [string]$o46DbaExitCode + '; SafeStdoutMarkers=' + ($safeO46Diagnostics -join ' | ') +
        '; StderrLines=' + [string]$stderrLineCount + '; StderrSha256=' + $stderrDigest)
}
Write-Host 'PASS: explicit O-46 DBA operation created only the two NOLOGIN roles, schema, USAGE and SET-only API membership in disposable PostgreSQL.'
Assert-DatabaseProvisioning 'after-o46-local-dba-operation'
$o46RepeatResult = Invoke-WindowsPowerShell51Script -ScriptPath $o46DbaTool -ScriptParameters @{
    OperatorConfirmsDesignatedCentralHost = $true
    ExpectedSystemIdentifier = [string]$initialClusterState.PostgreSqlSystemIdentifier
    TypedHostConfirmation = $o46Confirmation
    Confirm = $false
}
$o46RepeatOutput = @($o46RepeatResult.StdOut -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
$o46RepeatExitCode = [int]$o46RepeatResult.ExitCode
if ($o46RepeatExitCode -ne 0 -or -not (($o46RepeatOutput -join [Environment]::NewLine) -match 'O46_CHANGE=NO_OP_ALREADY_EXACT')) {
    $repeatSafeDiagnostics = @($o46RepeatOutput | ForEach-Object {
        $line = [string]$_
        if ($line -match '^O46_(STATE|CHANGE|STAGE|ERROR_TYPE|SQLSTATE|ERROR_CATEGORY)=[A-Za-z0-9_.:/+-]{1,128}$' -or
            $line -match '^MIGRATIONS_0010_0017=(NOT_APPLIED|APPLIED)$' -or
            $line -match '^ROUTINES=(NOT_CREATED|CREATED)$' -or
            $line -match '^PRODUCT_RUNTIME=(NOT_ACTIVATED|ACTIVATED)$') { $line }
    })
    throw ('The O-46 DBA initializer is not idempotent for an already-exact state. ExitCode=' +
        [string]$o46RepeatExitCode + '; SafeDiagnostics=' + ($repeatSafeDiagnostics -join ' | '))
}
Write-Host 'PASS: repeated O-46 DBA invocation performed no role, schema or ACL mutation.'

Write-Host '== Exercise the actual WPF Owner form through the live Pipe and PostgreSQL routines =='
if ($null -eq $script:initialWizardProcess) {
    throw 'The initial Central Setup did not retain the actual WPF Owner Wizard for the end-to-end claim test.'
}
$ownerWizardE2eScript = Join-Path $PSScriptRoot 'ci\Invoke-O46OwnerWizardE2E.ps1'
if (-not (Test-Path -LiteralPath $ownerWizardE2eScript -PathType Leaf)) {
    throw 'The CI-only O-46 WPF Owner end-to-end test script is missing.'
}
$e2eDatabaseStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
$e2eDatabaseAdminSecretPath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-admin.dpapi'
$e2ePsqlPath = Join-Path (Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18') 'bin\psql.exe'
$e2eSetupStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup\setup-state.json'
& $ownerWizardE2eScript -WizardProcessId $script:initialWizardProcess.Id -WizardExpectedUser $script:initialWizardUser -WizardExpectedSessionId $script:initialWizardSessionId -SetupStatePath $e2eSetupStatePath -DatabaseStatePath $e2eDatabaseStatePath -DatabaseAdminSecretPath $e2eDatabaseAdminSecretPath -PsqlPath $e2ePsqlPath -ApiServiceName $serviceName -OwnerCredentialProofPath $ownerCredentialProofPath
Assert-ServiceReady 'after-o46-owner-wizard-e2e'
$script:initialWizardProcess = $null
Write-Host 'PASS: Actual WPF form → authenticated Pipe → fixed PostgreSQL routines → immutable Owner binding → Central Setup OwnerBound receipt.'

Write-Host '== Exercise the explicit O-46 protected Journal directory preparer on a disposable InstallationId =='
if (-not (Test-Path -LiteralPath $o46JournalDirectoryTool -PathType Leaf)) {
    throw 'The packaged O-46 Journal directory preparer is missing from the installed application directory.'
}
$journalStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
$journalState = Get-Content -LiteralPath $journalStatePath -Raw | ConvertFrom-Json
$journalTestInstallationId = [Guid]::ParseExact([string]$journalState.InstallationId, 'D')
if ($journalTestInstallationId -ne [Guid]::ParseExact([string]$script:initialInstallationId, 'D')) {
    throw 'The integrated Journal regression did not receive the exact persisted InstallationId from the first Central Setup.'
}
$journalTestRoot = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\IdentityAccess\O46\Journal') $journalTestInstallationId.ToString('N')
if ([string]::IsNullOrWhiteSpace($initialSetupEvidence)) {
    throw 'The captured first-install Central Setup evidence log is empty.'
}
$requiredInitialJournalEvidence = @(
    'Central Setup Journal evidence: O46_JOURNAL_DIRECTORY=CREATED_AND_VERIFIED',
    ('Central Setup Journal evidence: O46_INSTALLATION_ID=' + $journalTestInstallationId.ToString('D')),
    'Central Setup Journal evidence: O46_CNG_KEYS=NOT_CREATED',
    'Central Setup Journal evidence: O46_TPM_NV=NOT_CREATED',
    'Central Setup Journal evidence: O46_RUNTIME=NOT_ACTIVATED'
)
foreach ($requiredEvidence in $requiredInitialJournalEvidence) {
    if (-not $initialSetupEvidence.Contains($requiredEvidence)) {
        throw ('The single Central Server Setup did not emit required Journal evidence: ' + $requiredEvidence)
    }
}
foreach ($descriptorName in @('ROOT', 'COMMITTED', 'PREPARED')) {
    if ($initialSetupEvidence -notmatch ('(?m)^.*Central Setup Journal evidence: O46_JOURNAL_' +
        $descriptorName + '_SECURITY_SHA256=[0-9a-f]{64}.*$')) {
        throw ('Central Server Setup did not record the exact protected Journal descriptor fingerprint: ' + $descriptorName)
    }
}
if (-not (Test-O46JournalRootEntryExists -Path $journalTestRoot)) {
    throw 'Central Server Setup completed without creating the protected Journal directory for its persisted InstallationId.'
}
foreach ($childName in @('committed', 'prepared')) {
    if (-not (Test-O46JournalRootEntryExists -Path (Join-Path $journalTestRoot $childName))) {
        throw ('Central Server Setup did not create the required protected Journal child directory: ' + $childName)
    }
}
$journalConfirmation = 'CREATE O46 JOURNAL DIRECTORY ON ' + $env:COMPUTERNAME +
    ' FOR ' + $journalTestInstallationId.ToString('D')
try {
    $wrongJournalResult = Invoke-WindowsPowerShell51Script -ScriptPath $o46JournalDirectoryTool -ScriptParameters @{
        InstallationId = $journalTestInstallationId.ToString('D')
        OperatorConfirmsDesignatedHost = $true
        TypedHostConfirmation = 'WRONG JOURNAL HOST CONFIRMATION'
        Confirm = $false
    }
    if ($wrongJournalResult.ExitCode -eq 0 -or -not (Test-O46JournalRootEntryExists -Path $journalTestRoot)) {
        throw 'The O-46 Journal directory preparer accepted an incorrect host confirmation or removed the already-created persistent Journal.'
    }

    $journalParameters = @{
        InstallationId = $journalTestInstallationId.ToString('D')
        OperatorConfirmsDesignatedHost = $true
        TypedHostConfirmation = $journalConfirmation
        Confirm = $false
    }
    $journalDirectoryResult = Invoke-WindowsPowerShell51Script -ScriptPath $o46JournalDirectoryTool -ScriptParameters $journalParameters
    $journalDirectoryOutput = @($journalDirectoryResult.StdOut -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $journalDirectoryExit = [int]$journalDirectoryResult.ExitCode
    if ($journalDirectoryExit -ne 0 -or
        -not (($journalDirectoryOutput -join [Environment]::NewLine) -match 'O46_JOURNAL_DIRECTORY=ALREADY_EXACT')) {
        $safeJournalOutput = @($journalDirectoryOutput | ForEach-Object {
            $line = [string]$_
            if ($line -match '^(O46_JOURNAL_DIRECTORY=|O46_INSTALLATION_ID=|O46_SERVICE_SID=|O46_CNG_KEYS=|O46_TPM_NV=|O46_RUNTIME=|O46_JOURNAL_ERROR_TYPE=|O46_JOURNAL_ERROR_MESSAGE=|O46_JOURNAL_STAGE=|O46_JOURNAL_ROOT_CAUSE_TYPE=|O46_JOURNAL_ROOT_CAUSE_HRESULT=|O46_JOURNAL_WIN32_ERROR_CODE=|O46_JOURNAL_ERROR_ID=|O46_JOURNAL_ERROR_CATEGORY=|O46_JOURNAL_ERROR_REASON=|O46_JOURNAL_COMMAND=|TARGET_SCRIPT_ERROR=|O46_LAUNCHER_ERROR_TYPE=|O46_LAUNCHER_HRESULT=)') { $line }
        })
        $journalStderrLines = @(([string]$journalDirectoryResult.StdErr -split '\r?\n') | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }).Count
        throw ('The O-46 Journal directory preparer failed in disposable Windows CI. ExitCode=' +
            [string]$journalDirectoryExit + '; SafeDiagnostics=' + ($safeJournalOutput -join ' | ') +
            '; StderrLines=' + [string]$journalStderrLines)
    }

    $journalSuccessText = $journalDirectoryOutput -join [Environment]::NewLine
    if ($journalSuccessText -notmatch ('O46_INSTALLATION_ID=' + [regex]::Escape($journalTestInstallationId.ToString('D'))) -or
        $journalSuccessText -notmatch 'O46_CNG_KEYS=NOT_CREATED' -or
        $journalSuccessText -notmatch 'O46_TPM_NV=NOT_CREATED' -or
        $journalSuccessText -notmatch 'O46_RUNTIME=NOT_ACTIVATED') {
        throw 'Integrated Journal verification did not bind the persistent InstallationId or preserve the CNG/TPM/Runtime fail-closed boundary.'
    }

    # Each successful run returns SHA-256 fingerprints of the complete
    # self-relative Owner+DACL descriptor read from the same native directory
    # handle. The second invocation must be byte-for-byte identical for root
    # and both children; success alone is not an idempotency proof.
    $journalDescriptorHashes = @{}
    foreach ($descriptorName in @('ROOT', 'COMMITTED', 'PREPARED')) {
        $descriptorLines = @($journalDirectoryOutput | Where-Object {
            $_ -match ('^O46_JOURNAL_' + $descriptorName + '_SECURITY_SHA256=[0-9a-f]{64}$')
        })
        if ($descriptorLines.Count -ne 1) {
            throw ('The initial O-46 Journal verification did not emit exactly one valid ' +
                $descriptorName + ' security descriptor fingerprint.')
        }
        $journalDescriptorHashes[$descriptorName] = ($descriptorLines[0] -split '=', 2)[1]
    }

    $repeatJournalResult = Invoke-WindowsPowerShell51Script -ScriptPath $o46JournalDirectoryTool -ScriptParameters $journalParameters
    $repeatJournalOutput = @($repeatJournalResult.StdOut -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($repeatJournalResult.ExitCode -ne 0 -or
        -not (($repeatJournalOutput -join [Environment]::NewLine) -match 'O46_JOURNAL_DIRECTORY=ALREADY_EXACT')) {
        $safeRepeatJournalOutput = @($repeatJournalOutput | ForEach-Object {
            $line = [string]$_
            if ($line -match '^(O46_JOURNAL_DIRECTORY=|O46_INSTALLATION_ID=|O46_SERVICE_SID=|O46_JOURNAL_ERROR_TYPE=|O46_JOURNAL_STAGE=|O46_JOURNAL_ROOT_CAUSE_TYPE=|O46_JOURNAL_ROOT_CAUSE_HRESULT=|O46_JOURNAL_WIN32_ERROR_CODE=|O46_JOURNAL_ERROR_ID=|O46_JOURNAL_ERROR_CATEGORY=|O46_JOURNAL_ERROR_REASON=|TARGET_SCRIPT_ERROR=|O46_LAUNCHER_ERROR_TYPE=|O46_LAUNCHER_HRESULT=)') { $line }
        })
        $repeatJournalStderrLines = @(([string]$repeatJournalResult.StdErr -split '\\r?\\n') | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }).Count
        throw ('The O-46 Journal directory preparer did not verify an already-exact directory without repair. ExitCode=' +
            [string]$repeatJournalResult.ExitCode + '; SafeDiagnostics=' + ($safeRepeatJournalOutput -join ' | ') +
            '; StderrLines=' + [string]$repeatJournalStderrLines)
    }

    $repeatDescriptorHashes = @{}
    foreach ($descriptorName in @('ROOT', 'COMMITTED', 'PREPARED')) {
        $descriptorLines = @($repeatJournalOutput | Where-Object {
            $_ -match ('^O46_JOURNAL_' + $descriptorName + '_SECURITY_SHA256=[0-9a-f]{64}$')
        })
        if ($descriptorLines.Count -ne 1) {
            throw ('The repeat O-46 Journal verification did not emit exactly one valid ' +
                $descriptorName + ' security descriptor fingerprint.')
        }
        $repeatDescriptorHashes[$descriptorName] = ($descriptorLines[0] -split '=', 2)[1]
        if ($repeatDescriptorHashes[$descriptorName] -cne $journalDescriptorHashes[$descriptorName]) {
            throw ('The supposedly read-only O-46 Journal repeat invocation changed the byte-for-byte ' +
                $descriptorName + ' Owner+DACL security descriptor.')
        }
    }

    Write-Host 'PASS: explicit O-46 Journal directory preparer enforced typed confirmation, exact Service/SYSTEM DACL, inherited committed/prepared ACLs and idempotent read-only revalidation.'
}
finally {
    # This Journal belongs to the persistent InstallationId and must survive
    # test completion, Repair, uninstall and reinstall. Never take ownership,
    # broaden its ACL or delete it as part of CI cleanup.
    if (-not (Test-O46JournalRootEntryExists -Path $journalTestRoot)) {
        throw 'The persistent O-46 Journal directory disappeared during read-only verification.'
    }
}

Write-Host '== Verify Production refuses to start without HTTPS network configuration ==' 
Assert-ProductionRequiresHttpsConfiguration

$centralDesktopSettings = Get-Content -LiteralPath (Join-Path $installDirectory 'appsettings.json') -Raw | ConvertFrom-Json
$initialNetwork = (Read-MachineLocalNetworkConfiguration -TimeoutSeconds 15).Network
if ($centralDesktopSettings.Api.BaseUrl -ne [string]$initialNetwork.ApiBaseUrl -or
    $centralDesktopSettings.Api.BaseUrl -notlike 'https://*:5081/*') {
    throw 'The central Desktop shell did not receive the exact verified HTTPS API endpoint.'
}
Write-Host 'PASS: central Desktop shell and API service use the same verified HTTPS endpoint.'

Write-Host '== Verify setup-completion LAN gate and immediate LocalSystem re-evaluation =='
Invoke-SetupCompletionNetworkActivationTest

Write-Host '== Verify automatic client discovery, CA trust and client-only installation =='
Invoke-ClientOnlyInstallerTest
Assert-ServiceReady 'after-client-install'
Write-Host '== Prove Public-profile fail-closed behavior and Private-profile recovery =='
Invoke-PublicNetworkFallbackTest
Restore-TestSetupLifecycleState
# Restoring the genuine OwnerBound-only state triggers asynchronous SYSTEM network
# reconciliation and an API restart. Do not snapshot installer service state while
# that restart is still in flight: prove stable loopback HTTPS/readiness first.
Assert-ServiceReady 'owner-bound-only-network-restored'
$unexpectedKeyRead = $false
$keyBytes = $null
try {
    $keyBytes = [System.IO.File]::ReadAllBytes($keyFile)
    $unexpectedKeyRead = $true
}
catch [System.UnauthorizedAccessException] {
    # Expected: the test identity is not NT SERVICE\MDGsmApi or LocalSystem.
}
finally {
    if ($null -ne $keyBytes) {
        [System.Array]::Clear($keyBytes, 0, $keyBytes.Length)
    }
}
if ($unexpectedKeyRead) {
    throw 'The non-service installer/test identity can read the protected Persons key file.'
}

Write-Host '== Verify explicit Prepare/Restore preserves the prior Running state =='
Invoke-ServiceSetupPhase 'Prepare'
$preparedService = Get-CimInstance Win32_Service -Filter "Name='$serviceName'"
if ($null -eq $preparedService -or $preparedService.State -ne 'Stopped') {
    throw 'Prepare did not stop the running service before file replacement.'
}
Invoke-ServiceSetupPhase 'Restore'
Assert-ServiceReady 'rollback-restored-running'

Write-Host '== Verify explicit Prepare/Restore preserves a deliberately Stopped service =='
$scExe = Join-Path $env:windir 'System32\sc.exe'
& $scExe stop $serviceName | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Could not stop MDGsmApi for the stopped-state rollback test.' }
$stopDeadline = (Get-Date).AddSeconds(30)
do {
    Start-Sleep -Milliseconds 500
    $stoppedService = Get-CimInstance Win32_Service -Filter "Name='$serviceName'"
} while ($stoppedService.State -ne 'Stopped' -and (Get-Date) -lt $stopDeadline)
if ($stoppedService.State -ne 'Stopped') { throw 'MDGsmApi did not stop for the stopped-state rollback test.' }
Invoke-ServiceSetupPhase 'Prepare'
Invoke-ServiceSetupPhase 'Restore'
$restoredService = Get-CimInstance Win32_Service -Filter "Name='$serviceName'"
if ($null -eq $restoredService -or $restoredService.State -ne 'Stopped') {
    throw 'Rollback did not preserve the pre-install Stopped service state.'
}
& $scExe start $serviceName | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Could not restart MDGsmApi after the stopped-state rollback test.' }
Assert-ServiceReady 'rollback-restored-stopped'

Write-Host '== Repair by rerunning the actual system-wide installer =='
$durableSetupStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup\setup-state.json'
if (-not (Test-Path -LiteralPath $durableSetupStatePath -PathType Leaf)) {
    throw 'The installer-owned durable Setup lifecycle file is missing before Repair.'
}
$setupStateBeforeRepairHash = (Get-FileHash -LiteralPath $durableSetupStatePath -Algorithm SHA256).Hash
$setupStateBeforeRepair = Get-Content -LiteralPath $durableSetupStatePath -Raw | ConvertFrom-Json
if ([string]$setupStateBeforeRepair.InstallationId -cne [string]$script:initialInstallationId) {
    throw 'The durable Setup lifecycle is not bound to the persistent InstallationId before Repair.'
}
Invoke-SystemInstaller 'repair'
Assert-ServiceReady 'repair'
Assert-KeyProvisionedMarker 'repair'
Assert-DatabaseProvisioning 'repair'
if (-not (Test-Path -LiteralPath $durableSetupStatePath -PathType Leaf) -or
    (Get-FileHash -LiteralPath $durableSetupStatePath -Algorithm SHA256).Hash -cne $setupStateBeforeRepairHash) {
    throw 'Installer Repair removed, reset or rewrote the durable Setup lifecycle state.'
}

Write-Host '== Uninstall and verify all persistent server state is preserved =='
Invoke-SystemUninstaller 'first-uninstall'
Assert-KeyProvisionedMarker 'first-uninstall'
if (-not (Test-Path -LiteralPath $durableSetupStatePath -PathType Leaf) -or
    (Get-FileHash -LiteralPath $durableSetupStatePath -Algorithm SHA256).Hash -cne $setupStateBeforeRepairHash) {
    throw 'API uninstall removed or changed the durable Setup lifecycle state.'
}
$journalRootAfterUninstall = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\IdentityAccess\O46\Journal') ([Guid]::ParseExact([string]$script:initialInstallationId, 'D').ToString('N'))
if (-not (Test-O46JournalRootEntryExists -Path $journalRootAfterUninstall -AllowRecordedServiceSid)) {
    throw 'API uninstall removed the protected O-46 Journal bound to the persistent InstallationId.'
}
$stateAfterUninstall = Get-Content -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json') -Raw | ConvertFrom-Json
if ([string]$stateAfterUninstall.InstallationId -cne [string]$script:initialInstallationId) {
    throw 'API uninstall changed the persistent InstallationId.'
}
$pgServiceAfterUninstall = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
$connectionFileAfterUninstall = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
$migrationCredentialAfterUninstall = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Migration\migration-login.dpapi'
if ($null -eq $pgServiceAfterUninstall -or $pgServiceAfterUninstall.Status -ne 'Running' -or
    -not (Test-Path -LiteralPath $connectionFileAfterUninstall -PathType Leaf) -or
    (Get-FileHash -LiteralPath $connectionFileAfterUninstall -Algorithm SHA256).Hash -ne $script:initialRuntimeConnectionHash -or
    -not (Test-Path -LiteralPath $migrationCredentialAfterUninstall -PathType Leaf) -or
    (Get-FileHash -LiteralPath $migrationCredentialAfterUninstall -Algorithm SHA256).Hash -ne $script:initialMigrationCredentialHash) {
    throw 'API uninstall removed or changed the central PostgreSQL cluster or protected runtime credential.'
}

Write-Host '== Reinstall after uninstall to prove the existing DPAPI key was preserved =='
# If the key file was deleted, Install-MDGsmApiService.ps1 sees the existing
# directory and fails closed instead of silently provisioning a replacement.
Invoke-SystemInstaller 'post-uninstall-reinstall'
Assert-ServiceReady 'post-uninstall-reinstall'
Assert-KeyProvisionedMarker 'post-uninstall-reinstall'
Assert-DatabaseProvisioning 'post-uninstall-reinstall'
if (-not (Test-Path -LiteralPath $durableSetupStatePath -PathType Leaf) -or
    (Get-FileHash -LiteralPath $durableSetupStatePath -Algorithm SHA256).Hash -cne $setupStateBeforeRepairHash) {
    throw 'Post-uninstall reinstall removed or reset the durable Setup lifecycle state.'
}
if (-not (Test-O46JournalRootEntryExists -Path $journalRootAfterUninstall)) {
    throw 'Post-uninstall Central Setup did not preserve and re-verify the existing O-46 Journal.'
}
$setupLogAfterReinstall = Join-Path $env:TEMP 'MD-Gsm-ApiServiceSetup.log'
if (-not (Test-Path -LiteralPath $setupLogAfterReinstall -PathType Leaf) -or
    -not (Get-Content -LiteralPath $setupLogAfterReinstall -Raw).Contains('Existing DPAPI key-provisioned marker found; one-time provisioning skipped.') -or
    -not (Get-Content -LiteralPath $setupLogAfterReinstall -Raw).Contains('O46_JOURNAL_DIRECTORY=ALREADY_EXACT')) {
    throw 'Reinstall did not prove preservation of the existing protected Persons key and exact O-46 Journal without reprovisioning.'
}

$setupCompletionE2eScript = Join-Path $PSScriptRoot 'ci\Invoke-O46SetupCompletionE2E.ps1'
if (-not (Test-Path -LiteralPath $setupCompletionE2eScript -PathType Leaf)) {
    throw 'The real Setup completion-to-Login E2E script is missing.'
}
$completionDesktopPath = Join-Path $installDirectory 'MDGsm.Desktop.exe'
$completionSetupStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup\setup-state.json'
$completionDatabaseStatePath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-state.json'
$completionAdminSecretPath = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL\cluster-admin.dpapi'
$completionPsqlPath = Join-Path (Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18') 'bin\psql.exe'
$completionExpectedUser = [string]$script:initialWizardUser
$completionExpectedSessionId = [int]$script:initialWizardSessionId
if ([string]::IsNullOrWhiteSpace($completionExpectedUser) -or $completionExpectedSessionId -lt 1) {
    throw 'The original interactive WPF Setup identity/session was not retained for continuation E2E.'
}

Write-Host '== Complete the genuine OwnerBound setup through the real WPF Wizard and verify PostgreSQL receipts =='
& $setupCompletionE2eScript -Mode Complete -DesktopPath $completionDesktopPath -SetupStatePath $completionSetupStatePath -DatabaseStatePath $completionDatabaseStatePath -DatabaseAdminSecretPath $completionAdminSecretPath -PsqlPath $completionPsqlPath -ExpectedUser $completionExpectedUser -ExpectedSessionId $completionExpectedSessionId -OwnerCredentialProofPath $ownerCredentialProofPath
$setupCompletedStateHash = (Get-FileHash -LiteralPath $completionSetupStatePath -Algorithm SHA256).Hash

Write-Host '== Verify Completed remains terminal after actual installer Repair =='
Invoke-SystemInstaller 'repair-after-completed'
Assert-ServiceReady 'repair-after-completed'
Assert-KeyProvisionedMarker 'repair-after-completed'
Assert-DatabaseProvisioning 'repair-after-completed'
if ((Get-FileHash -LiteralPath $completionSetupStatePath -Algorithm SHA256).Hash -cne $setupCompletedStateHash) {
    throw 'Installer Repair rewrote the terminal Completed Setup lifecycle.'
}
& $setupCompletionE2eScript -Mode LoginOnly -DesktopPath $completionDesktopPath -SetupStatePath $completionSetupStatePath -DatabaseStatePath $completionDatabaseStatePath -DatabaseAdminSecretPath $completionAdminSecretPath -PsqlPath $completionPsqlPath -ExpectedUser $completionExpectedUser -ExpectedSessionId $completionExpectedSessionId -OwnerCredentialProofPath $ownerCredentialProofPath

Write-Host '== Verify Completed lifecycle survives uninstall and reinstall without Wizard re-entry =='
Invoke-SystemUninstaller 'completed-state-uninstall'
if (-not (Test-Path -LiteralPath $completionSetupStatePath -PathType Leaf) -or
    (Get-FileHash -LiteralPath $completionSetupStatePath -Algorithm SHA256).Hash -cne $setupCompletedStateHash) {
    throw 'Uninstall removed or modified the terminal Completed Setup lifecycle.'
}
Invoke-SystemInstaller 'completed-state-reinstall'
Assert-ServiceReady 'completed-state-reinstall'
Assert-KeyProvisionedMarker 'completed-state-reinstall'
Assert-DatabaseProvisioning 'completed-state-reinstall'
if ((Get-FileHash -LiteralPath $completionSetupStatePath -Algorithm SHA256).Hash -cne $setupCompletedStateHash) {
    throw 'Reinstall removed, reset or rewrote the terminal Completed Setup lifecycle.'
}
& $setupCompletionE2eScript -Mode LoginOnly -DesktopPath $completionDesktopPath -SetupStatePath $completionSetupStatePath -DatabaseStatePath $completionDatabaseStatePath -DatabaseAdminSecretPath $completionAdminSecretPath -PsqlPath $completionPsqlPath -ExpectedUser $completionExpectedUser -ExpectedSessionId $completionExpectedSessionId -OwnerCredentialProofPath $ownerCredentialProofPath
Write-Host 'PASS: Completed Setup stayed terminal through Desktop restart, installer Repair, uninstall and reinstall; all subsequent launches opened Login directly.'
if (Test-Path -LiteralPath $ownerCredentialProofPath) {
    Remove-Item -LiteralPath $ownerCredentialProofPath -Force -ErrorAction Stop
}
Write-Host 'PASS: CurrentUser-DPAPI Owner Login proof removed after initial, restart, repair and reinstall authentication checks.'

Write-Host '== Final cleanup of the disposable Windows runner =='
Invoke-SystemUninstaller 'final-cleanup'
foreach ($originalProfile in $script:originalNetworkCategories) {
    Set-NetConnectionProfile -InterfaceIndex $originalProfile.InterfaceIndex -NetworkCategory $originalProfile.NetworkCategory -ErrorAction SilentlyContinue
}
Write-Host 'PASS: Program Files install, service-token owner/DACL/DPAPI validation, scoped HTTPS and certificate trust, concurrent clients, HTTP downgrade rejection, no PostgreSQL network exposure, Running and Stopped rollback restoration, repair, uninstall marker preservation, and post-uninstall reinstall without reprovisioning.'
