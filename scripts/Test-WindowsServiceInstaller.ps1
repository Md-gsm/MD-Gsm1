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
$keyFile = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\Keys\Persons\MDGsmApi') 'workflow-key.dpapi'
$keyMarkerPath = 'HKLM:\SOFTWARE\MD-Gsm\Persons\WorkflowEncryption'
$keyMarkerName = 'Provisioned'
$serviceSetupScript = Join-Path $installDirectory 'Install-MDGsmApiService.ps1'
$serviceStatePath = Join-Path $env:TEMP 'MD-Gsm-Service-Rollback-Test.json'


$powerShell51 = Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\powershell.exe'

# Parse every setup/runtime PowerShell entry point before any installer side effect.
# This catches malformed scripts in the build phase instead of reaching a partial
# provisioning attempt on the disposable runner.
$syntaxTargets = @(
    (Join-Path $PSScriptRoot '..\installer\Provision-MDGsmCentralDatabase.ps1'),
    (Join-Path $PSScriptRoot '..\installer\Export-MDGsmCentralPostgreSqlReadOnlyAttestation.ps1'),
    (Join-Path $PSScriptRoot '..\installer\Install-MDGsmApiService.ps1'),
    (Join-Path $PSScriptRoot '..\installer\Uninstall-MDGsmApiService.ps1'),
    (Join-Path $PSScriptRoot '..\installer\Configure-MDGsmNetwork.ps1'),
    (Join-Path $PSScriptRoot '..\installer\Initialize-MDGsmCertificateProvider.ps1'),
    (Join-Path $PSScriptRoot '..\installer\Initialize-MDGsmO46DatabaseAuthorization.ps1'),
    (Join-Path $PSScriptRoot '..\installer\Initialize-MDGsmO46JournalDirectory.ps1')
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
    $provisionerPath = Join-Path $repositoryRoot 'installer\Provision-MDGsmCentralDatabase.ps1'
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

    $source = Get-Content -LiteralPath $provisionerPath -Raw
    if ($source -match '(?i)Invoke-WebRequest|get\.enterprisedb\.com|MDGsmPgSvc|ServicePassword') {
        throw 'The end-user PostgreSQL provisioner still contains an online download or product-owned Windows password account path.'
    }
    if ($source -notmatch 'PostgreSqlArchivePath' -or
        $source -notmatch 'ProvisioningSqlDirectory' -or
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
    Write-Host 'PASS: offline PostgreSQL archive SHA-256, EDB binary set, bundled SQL templates and no target-host downloader.'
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

function Invoke-SystemInstaller([string] $Phase) {
    $log = Join-Path $env:TEMP ("MD-Gsm-Setup-" + $Phase + ".log")
    if (Test-Path -LiteralPath $log) { Remove-Item -LiteralPath $log -Force }
    $arguments = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /DIR="' +
        $installDirectory + '" /LOG="' + $log + '"'
    $process = Start-Process -FilePath $resolvedInstaller -ArgumentList $arguments -Wait -PassThru
    if ($null -eq $process -or $process.ExitCode -ne 0) {
        $tail = if (Test-Path -LiteralPath $log) {
            (Get-Content -LiteralPath $log -Tail 80) -join [Environment]::NewLine
        } else {
            'Inno Setup did not create an installation log.'
        }
        $code = if ($null -eq $process) { 'no-process-result' } else { [string]$process.ExitCode }
        $diagnostics = ''
        try {
            $diagnostics = Get-ServiceFailureDiagnostics $Phase
        } catch {
            $diagnostics = "Could not collect service setup diagnostics: " + $_.Exception.ToString()
        }
        throw ("Installer phase '" + $Phase + "' failed with exit code " + $code + "." +
            [Environment]::NewLine + $tail +
            [Environment]::NewLine + "=== PREPARE / SERVICE SETUP DIAGNOSTICS ===" +
            [Environment]::NewLine + $diagnostics)
    }
    if (-not (Test-Path -LiteralPath $log -PathType Leaf)) {
        throw "Installer phase '$Phase' returned success without an Inno Setup log."
    }
    Write-Host ("PASS: installer phase '" + $Phase + "' completed with exit code " + $process.ExitCode)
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

function Assert-ServiceReady([string] $Phase) {
    $service = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
    if ($null -eq $service -or $service.State -ne 'Running') {
        $diagnostics = Get-ServiceFailureDiagnostics $Phase
        Write-Host ("SERVICE FAILURE DIAGNOSTICS after phase '$Phase':" + [Environment]::NewLine + $diagnostics)
        throw "MDGsmApi is not running after phase '$Phase'. See service state, exit codes, SCM/.NET events, and installer log above."
    }
    if ($service.StartName -ne 'NT AUTHORITY\LocalService') {
        $diagnostics = Get-ServiceFailureDiagnostics $Phase
        Write-Host ("SERVICE IDENTITY DIAGNOSTICS after phase '$Phase':" + [Environment]::NewLine + $diagnostics)
        throw "MDGsmApi is not running as LocalService after phase '$Phase'."
    }

    try {
        $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
        if (-not (Test-Path -LiteralPath $networkConfigPath -PathType Leaf)) {
            throw 'The machine-local HTTPS network configuration is missing.'
        }
        $networkConfig = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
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
            ([string]$network.RootCaThumbprint -replace '[^0-9A-Fa-f]', '').Length -ne 40 -or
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

        $firewallRule = Get-NetFirewallRule -Name 'MDGsmApiHttps5081' -ErrorAction SilentlyContinue
        if ([bool]$network.RemoteAccessEnabled) {
            if ($null -eq $firewallRule -or $firewallRule.Enabled -ne 'True' -or
                $network.BindAddress -in @('127.0.0.1', '::1') -or
                [string]::IsNullOrWhiteSpace([string]$network.NetworkCidr)) {
                throw 'Remote HTTPS is enabled without an exact private-interface and CIDR-scoped firewall rule.'
            }
            $addressFilter = @(Get-NetFirewallAddressFilter -AssociatedNetFirewallRule $firewallRule)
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
            $interfaceFilter = Get-NetFirewallInterfaceFilter -AssociatedNetFirewallRule $firewallRule
            if (-not (@($interfaceFilter.InterfaceAlias) -contains [string]$network.InterfaceAlias)) {
                throw 'The HTTPS firewall rule is not restricted to the detected Windows network interface.'
            }
            $portFilter = Get-NetFirewallPortFilter -AssociatedNetFirewallRule $firewallRule
            if ([int]$portFilter.LocalPort -ne 5081 -or $portFilter.Protocol -ne 'TCP') {
                throw 'The HTTPS firewall rule is not limited to TCP 5081.'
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
    foreach ($required in @($psql, $statePath, $adminSecretPath, $connectionFile, $o46DbaTool)) {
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
        [string]$state.PostgreSqlSystemIdentifier -notmatch '^\d{10,20}$') {
        throw "The central PostgreSQL state does not record the approved ready identity and immutable cluster system identifier after '$Phase'."
    }
    # Hash the protected connection blob itself; never hash the uninitialized local variable.
    $connectionHash = (Get-FileHash -LiteralPath $connectionFile -Algorithm SHA256).Hash
    if ($null -eq $script:initialRuntimeConnectionHash) {
        $script:initialRuntimeConnectionHash = $connectionHash
    } elseif ($connectionHash -ne $script:initialRuntimeConnectionHash) {
        throw "The protected API database credential changed during '$Phase'; Repair/Reinstall must preserve it."
    }

    $adminBundle = (Unprotect-TestSecret $adminSecretPath) | ConvertFrom-Json
    $connectionString = Unprotect-TestSecret $connectionFile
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
        $migrationHistory = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT count(*) FROM pg_tables WHERE schemaname='public' AND tablename='mdgsm_migration_history';"
        if ($LASTEXITCODE -ne 0 -or "$migrationHistory".Trim() -ne '0') {
            throw 'Installer unexpectedly applied application schema migrations.'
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
        $adminPassword = $null
        $connectionString = $null
        $adminBundle = $null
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
    Write-Host ("PASS: PostgreSQL 18.7 identity, dedicated service SID, exact data-root/data-directory DACLs, loopback-only listener, API LOGIN/membership, protected secret preservation, read-only catalog export and no schema migrations verified after '$Phase'.")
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
    try {
        $config = $originalConfig | ConvertFrom-Json
        $config.Network.CertificateThumbprint = $Thumbprint
        [System.IO.File]::WriteAllText($temporaryConfig, ($config | ConvertTo-Json -Depth 8), [System.Text.UTF8Encoding]::new($false))
        Move-Item -LiteralPath $temporaryConfig -Destination $networkConfigPath -Force

        $apiExe = Join-Path $env:ProgramFiles 'MD-Gsm\Api\MDGsm.Api.exe'
        $process = Start-Process -FilePath $apiExe -PassThru -RedirectStandardOutput $log -RedirectStandardError ($log + '.err')
        if (-not $process.WaitForExit(12000)) {
            Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
            throw "The API accepted $Label and continued starting instead of rejecting its TLS certificate configuration."
        }

        $combinedOutput = ''
        if (Test-Path -LiteralPath $log) { $combinedOutput += Get-Content -LiteralPath $log -Raw }
        if (Test-Path -LiteralPath ($log + '.err')) { $combinedOutput += Get-Content -LiteralPath ($log + '.err') -Raw }
        if ($process.ExitCode -eq 0 -or $combinedOutput -notlike ('*' + $ExpectedText + '*')) {
            throw ("API TLS certificate loader did not fail closed for " + $Label + ". ExitCode=" + $process.ExitCode + "; output=" + $combinedOutput)
        }
        Write-Host ("PASS: API startup rejected " + $Label + " before opening its HTTPS listener.")
    } finally {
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

    Stop-Service -Name $serviceName -Force
    $deadline = (Get-Date).AddSeconds(30)
    do {
        Start-Sleep -Milliseconds 500
        $service = Get-Service -Name $serviceName
    } while ($service.Status -ne 'Stopped' -and (Get-Date) -lt $deadline)
    if ($service.Status -ne 'Stopped') {
        throw 'Could not stop the API before the production no-network-config test.'
    }

    try {
        Move-Item -LiteralPath $networkConfigPath -Destination $hiddenConfigPath -Force
        $env:ASPNETCORE_ENVIRONMENT = 'Production'
        $env:DOTNET_ENVIRONMENT = 'Production'
        $process = Start-Process -FilePath $apiExe -PassThru -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
        if (-not $process.WaitForExit(12000)) {
            Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
            throw 'The Production API continued running when its HTTPS network configuration was absent.'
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
        Write-Host 'PASS: Production API refuses to start without machine-local HTTPS configuration; no HTTP or HTTPS listener remains.'
    } finally {
        if (Test-Path -LiteralPath $hiddenConfigPath) {
            Move-Item -LiteralPath $hiddenConfigPath -Destination $networkConfigPath -Force
        }
        if ($null -eq $oldEnvironment) { Remove-Item Env:ASPNETCORE_ENVIRONMENT -ErrorAction SilentlyContinue }
        else { $env:ASPNETCORE_ENVIRONMENT = $oldEnvironment }
        if ($null -eq $oldDotnetEnvironment) { Remove-Item Env:DOTNET_ENVIRONMENT -ErrorAction SilentlyContinue }
        else { $env:DOTNET_ENVIRONMENT = $oldDotnetEnvironment }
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
        throw ("Network provisioner failed during " + $Label + " (exit " + $exitCode + ")." +
            [Environment]::NewLine + ($output -join [Environment]::NewLine))
    }
    Write-Host ("PASS: automatic network provisioner completed during " + $Label + ".")
}

function Invoke-PublicNetworkFallbackTest {
    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $before = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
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

        $fallback = (Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json).Network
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

    $restored = (Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json).Network
    if (-not [bool]$restored.RemoteAccessEnabled -or
        $restored.BindAddress -ne [string]$before.Network.BindAddress -or
        $restored.NetworkCidr -ne [string]$before.Network.NetworkCidr -or
        -not (Test-Path -LiteralPath (Join-Path $env:PUBLIC 'Documents\MD-Gsm-Client-Connection.mdgsm.json'))) {
        throw 'The installer did not restore the original scoped HTTPS configuration after returning to a Private network.'
    }
    Assert-ServiceReady 'private-profile-recovery'
}
function Invoke-ClientOnlyInstallerTest {
    $apiServiceBefore = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
    $postgresServiceBefore = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
    if ($null -eq $apiServiceBefore -or $apiServiceBefore.State -ne 'Running' -or
        $null -eq $postgresServiceBefore -or $postgresServiceBefore.Status -ne 'Running') {
        throw 'The central API and PostgreSQL must be running before the client-only installation test.'
    }

    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $network = (Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json).Network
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

function Invoke-LegacyStateResumeRegression {
    Write-Host '== Regression: recover initdb-complete PostgreSQL from legacy State without the identifier property =='
    $provisioningRoot = Join-Path $env:ProgramData 'MD-Gsm\Provisioning'
    $dataDirectory = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18') 'data'
    $statePath = Join-Path (Join-Path $provisioningRoot 'PostgreSQL') 'cluster-state.json'
    $archivePath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\artifacts\dependencies\postgresql-18.7-2-windows-x64-binaries.zip'))
    $provisionerPath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\installer\Provision-MDGsmCentralDatabase.ps1'))
    $sourceSqlDirectory = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\database\provisioning'))
    $interruptedSqlDirectory = Join-Path $env:TEMP ('MDGsm-Interrupted-SQL-' + [Guid]::NewGuid().ToString('N'))
    if ((Test-Path -LiteralPath $provisioningRoot) -or (Test-Path -LiteralPath $dataDirectory) -or
        (Test-Path -LiteralPath (Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18'))) {
        throw 'Legacy-state resume regression requires a clean disposable Windows runner.'
    }
    foreach ($requiredPath in @($archivePath, $provisionerPath, (Join-Path $sourceSqlDirectory '0000-create-database.sql'))) {
        if (-not (Test-Path -LiteralPath $requiredPath -PathType Leaf)) { throw ('A required regression input is missing: ' + $requiredPath) }
    }
    New-Item -ItemType Directory -Path $interruptedSqlDirectory -Force | Out-Null
    Copy-Item -Path (Join-Path $sourceSqlDirectory '*') -Destination $interruptedSqlDirectory -Force
    Remove-Item -LiteralPath (Join-Path $interruptedSqlDirectory '0000-create-database.sql') -Force
    try {
        # The missing CREATE DATABASE template interrupts provisioning only after
        # EDB extraction, service creation and successful initdb.
        $interruptedArguments = @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$provisionerPath,
            '-InstallDirectory',$installDirectory,'-PostgreSqlArchivePath',$archivePath,'-ProvisioningSqlDirectory',$interruptedSqlDirectory)
        $interruptedOutput = & $powerShell51 @interruptedArguments 2>&1
        $interruptedExitCode = $LASTEXITCODE
        if ($interruptedExitCode -eq 0) { throw 'The interrupted provisioning fixture unexpectedly completed without its required SQL template.' }
        $interruptedDiagnostic = @($interruptedOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
        if ($interruptedDiagnostic -notmatch '(?i)0000-create-database\.sql') {
            throw ('Provisioning stopped for an unexpected reason before the intended post-initdb interruption: ' + $interruptedDiagnostic)
        }
        if (-not (Test-Path -LiteralPath $statePath -PathType Leaf) -or
            -not (Test-Path -LiteralPath (Join-Path $dataDirectory 'PG_VERSION') -PathType Leaf)) {
            throw 'The interruption did not leave the expected state file and initialized PostgreSQL data directory.'
        }
        $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        if ($state.Status -ne 'provisioning' -or [string]::IsNullOrWhiteSpace([string]$state.PostgreSqlSystemIdentifier)) {
            throw 'The interruption fixture must leave a provisioning State with the first-run system identifier recorded.'
        }
        $systemIdentifierBefore = Get-TestPostgreSqlSystemIdentifier $dataDirectory
        if ([string]$state.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore) {
            throw 'The saved State identifier does not match pg_controldata before legacy-state recovery.'
        }
        # Recreate the historical JSON shape: property absent, not merely null.
        $legacyState = [ordered]@{}
        foreach ($property in $state.PSObject.Properties) {
            if ($property.Name -cne 'PostgreSqlSystemIdentifier' -and
                $property.Name -cne 'RuntimeIdentityVerifiedAtUtc') {
                $legacyState[$property.Name] = $property.Value
            }
        }
        [System.IO.File]::WriteAllText($statePath, ($legacyState | ConvertTo-Json -Depth 6), [System.Text.UTF8Encoding]::new($false))
        $legacyRoundTrip = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        if ($null -ne $legacyRoundTrip.PSObject.Properties['PostgreSqlSystemIdentifier'] -or
            $null -ne $legacyRoundTrip.PSObject.Properties['RuntimeIdentityVerifiedAtUtc']) {
            throw 'The regression fixture still contains a field added after the legacy State shape was created.'
        }
        $resumeArguments = @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$provisionerPath,
            '-InstallDirectory',$installDirectory,'-PostgreSqlArchivePath',$archivePath,'-ProvisioningSqlDirectory',$sourceSqlDirectory)
        $resumeOutput = & $powerShell51 @resumeArguments 2>&1
        $resumeExitCode = $LASTEXITCODE
        if ($resumeExitCode -ne 0) {
            throw ('Provisioner could not resume a valid initdb-complete legacy State: ' +
                (@($resumeOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine))
        }
        $resumedState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        $systemIdentifierAfter = Get-TestPostgreSqlSystemIdentifier $dataDirectory
        if ($resumedState.Status -ne 'ready' -or [string]$resumedState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore -or
            [string]::IsNullOrWhiteSpace([string]$resumedState.RuntimeIdentityVerifiedAtUtc) -or
            $systemIdentifierAfter -cne $systemIdentifierBefore) {
            throw 'Legacy State resume did not preserve and persist the exact original on-disk PostgreSQL cluster identity.'
        }
        if (-not (Test-Path -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi') -PathType Leaf)) {
            throw 'Legacy State resume did not complete the protected API database connection credential.'
        }
        Write-Host ('PASS: legacy State missing PostgreSqlSystemIdentifier resumed the existing cluster; pg_controldata ID remained ' + $systemIdentifierBefore + '; initdb was not rerun.')
    }
    finally { Remove-Item -LiteralPath $interruptedSqlDirectory -Recurse -Force -ErrorAction SilentlyContinue }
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
    if ($beforeState.Status -ne 'ready' -or [string]$beforeState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore) {
        throw 'Database-phase failure precondition is not a complete, identity-bound PostgreSQL cluster.'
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
        $systemIdentifierAfter -cne $systemIdentifierBefore -or $connectionHashAfter -cne $connectionHashBefore) {
        throw 'Database-phase rollback did not preserve the PostgreSQL service, cluster identity, ready State and protected API credential for retry.'
    }
    Write-Host 'PASS: injected Database phase failure returned nonzero, copied no Desktop/API/uninstaller files, left no API service, and preserved the ready PostgreSQL cluster and secret for retry.'
}

Invoke-LegacyStateResumeRegression
Invoke-DatabasePhaseFailureRegression
Write-Host '== Initial system-wide installation / retry after controlled Database failure =='
Invoke-SystemInstaller 'initial-install'

if (-not (Test-Path -LiteralPath (Join-Path $installDirectory 'MDGsm.Desktop.exe') -PathType Leaf)) {
    throw 'Desktop executable is not under Program Files\MD-Gsm.'
}
if (-not (Test-Path -LiteralPath (Join-Path $installDirectory 'Api\MDGsm.Api.exe') -PathType Leaf)) {
    throw 'API executable is not under Program Files\MD-Gsm\Api.'
}
Assert-KeyProvisionedMarker 'initial-install'

# The setup identity must not read the file. The installer itself verifies the
# exact file and directory DACLs before starting the service; service startup
# validates successful DPAPI unprotection under NT SERVICE\MDGsmApi.
Assert-ServiceReady 'initial-install'
Assert-DatabaseProvisioning 'initial-install'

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

$wrongHostOutput = & $windowsPowerShell -NoProfile -ExecutionPolicy Bypass -File $o46DbaTool -OperatorConfirmsDesignatedCentralHost -ExpectedSystemIdentifier '0000000000' -TypedHostConfirmation $o46Confirmation -Confirm:$false 2>&1
if ($LASTEXITCODE -eq 0) {
    throw 'The O-46 DBA initializer accepted an unexpected PostgreSQL system identifier.'
}
$wrongConfirmationOutput = & $windowsPowerShell -NoProfile -ExecutionPolicy Bypass -File $o46DbaTool -OperatorConfirmsDesignatedCentralHost -ExpectedSystemIdentifier ([string]$initialClusterState.PostgreSqlSystemIdentifier) -TypedHostConfirmation 'WRONG HOST CONFIRMATION PHRASE' -Confirm:$false 2>&1
if ($LASTEXITCODE -eq 0) {
    throw 'The O-46 DBA initializer accepted an incorrect typed target-host confirmation.'
}

$o46DbaOutput = & $windowsPowerShell -NoProfile -ExecutionPolicy Bypass -File $o46DbaTool -OperatorConfirmsDesignatedCentralHost -ExpectedSystemIdentifier ([string]$initialClusterState.PostgreSqlSystemIdentifier) -TypedHostConfirmation $o46Confirmation -Confirm:$false 2>&1
$o46DbaExitCode = $LASTEXITCODE
if ($o46DbaExitCode -ne 0 -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'O46_STATE=EXACT') -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'O46_CHANGE=APPLIED_BY_EXPLICIT_LOCAL_DBA_OPERATION') -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'MIGRATIONS_0010_0017=NOT_APPLIED')) {
    $safeO46Diagnostics = @($o46DbaOutput | ForEach-Object {
        if ($_ -is [System.Management.Automation.ErrorRecord]) {
            $safeMessage = [string]$_.Exception.Message
            $sqlStateMatch = [regex]::Match(
                $safeMessage,
                '(?im)(?:SQL\s*STATE|SQLSTATE)\s*[:=]?\s*([0-9A-Z]{5})|^\s*(?:ERROR|FATAL|PANIC):\s*([0-9A-Z]{5})\b')
            $sqlState = if ($sqlStateMatch.Success) {
                if ($sqlStateMatch.Groups[1].Success) { $sqlStateMatch.Groups[1].Value.ToUpperInvariant() }
                else { $sqlStateMatch.Groups[2].Value.ToUpperInvariant() }
            } else { 'UNAVAILABLE' }
            $categoryMatch = [regex]::Match($safeMessage, '(?i)category=([A-Z_]+)')
            $category = if ($categoryMatch.Success) { $categoryMatch.Groups[1].Value } else { 'UNCLASSIFIED' }
            $stageMatch = [regex]::Match($safeMessage, '(?i)O46_STAGE=([A-Z0-9_]{1,64})')
            $stage = if ($stageMatch.Success) { $stageMatch.Groups[1].Value.ToUpperInvariant() } else { 'UNAVAILABLE' }
            'CHILD_ERROR_RECORD=' + $_.Exception.GetType().Name +
                ';FQID=' + [string]$_.FullyQualifiedErrorId +
                ';STAGE=' + $stage + ';SQLSTATE=' + $sqlState + ';CATEGORY=' + $category
        }
        elseif ($_ -is [string] -and $_ -match '^(O46_STATE=|O46_STAGE=|POSTGRESQL_SYSTEM_IDENTIFIER=|O46_CHANGE=|MIGRATIONS_0010_0017=|ROUTINES=|PRODUCT_RUNTIME=|O46_ERROR_TYPE=|O46_SQLSTATE=|O46_ERROR_CATEGORY=|O46_STDERR_LINES=|O46_STDERR_SHA256=|NOTE=)') {
            [string]$_
        }
        elseif ($null -ne $_) {
            'CHILD_OUTPUT_TYPE=' + $_.GetType().FullName
        }
    })
    throw ('The explicit O-46 local DBA operation failed or returned an unexpected result in the disposable PostgreSQL cluster. ExitCode=' +
        [string]$o46DbaExitCode + '; OutputCount=' + [string]@($o46DbaOutput).Count +
        '; SafeDiagnostics=' + ($safeO46Diagnostics -join ' | '))
}
Write-Host 'PASS: explicit O-46 DBA operation created only the two NOLOGIN roles, schema, USAGE and SET-only API membership in disposable PostgreSQL.'
Assert-DatabaseProvisioning 'after-o46-local-dba-operation'

$o46RepeatOutput = & $windowsPowerShell -NoProfile -ExecutionPolicy Bypass -File $o46DbaTool -OperatorConfirmsDesignatedCentralHost -ExpectedSystemIdentifier ([string]$initialClusterState.PostgreSqlSystemIdentifier) -TypedHostConfirmation $o46Confirmation -Confirm:$false 2>&1
$o46RepeatExitCode = $LASTEXITCODE
if ($o46RepeatExitCode -ne 0 -or -not (($o46RepeatOutput -join [Environment]::NewLine) -match 'O46_CHANGE=NO_OP_ALREADY_EXACT')) {
    $repeatSafeDiagnostics = @($o46RepeatOutput | ForEach-Object {
        $line = [string]$_
        if ($line -match '^O46_(STATE|CHANGE|STAGE|ERROR_TYPE|SQLSTATE|ERROR_CATEGORY)=[A-Za-z0-9_.:/+-]{1,128}
Write-Host 'PASS: repeated O-46 DBA invocation performed no role, schema or ACL mutation.'

Write-Host '== Exercise the explicit O-46 protected Journal directory preparer on a disposable InstallationId =='
if (-not (Test-Path -LiteralPath $o46JournalDirectoryTool -PathType Leaf)) {
    throw 'The packaged O-46 Journal directory preparer is missing from the installed application directory.'
}
$journalTestInstallationId = [Guid]::NewGuid()
$journalTestRoot = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\IdentityAccess\O46\Journal') $journalTestInstallationId.ToString('N')
$journalConfirmation = 'CREATE O46 JOURNAL DIRECTORY ON ' + $env:COMPUTERNAME +
    ' FOR ' + $journalTestInstallationId.ToString('D')
try {
    $wrongJournalArgs = @(
        '-NoProfile','-ExecutionPolicy','Bypass','-File',$o46JournalDirectoryTool,
        '-InstallationId',$journalTestInstallationId.ToString('D'),
        '-OperatorConfirmsDesignatedHost',
        '-TypedHostConfirmation','WRONG JOURNAL HOST CONFIRMATION','-Confirm:$false'
    )
    $wrongJournalOutput = & $windowsPowerShell @wrongJournalArgs 2>&1
    if ($LASTEXITCODE -eq 0 -or (Test-Path -LiteralPath $journalTestRoot)) {
        throw 'The O-46 Journal directory preparer accepted an incorrect host confirmation or created a directory before confirmation.'
    }

    $journalArgs = @(
        '-NoProfile','-ExecutionPolicy','Bypass','-File',$o46JournalDirectoryTool,
        '-InstallationId',$journalTestInstallationId.ToString('D'),
        '-OperatorConfirmsDesignatedHost',
        '-TypedHostConfirmation',$journalConfirmation,'-Confirm:$false'
    )
    $journalDirectoryOutput = & $windowsPowerShell @journalArgs 2>&1
    $journalDirectoryExit = $LASTEXITCODE
    if ($journalDirectoryExit -ne 0 -or
        -not (($journalDirectoryOutput -join [Environment]::NewLine) -match 'O46_JOURNAL_DIRECTORY=CREATED_AND_VERIFIED') -or
        -not (Test-Path -LiteralPath (Join-Path $journalTestRoot 'committed') -PathType Container) -or
        -not (Test-Path -LiteralPath (Join-Path $journalTestRoot 'prepared') -PathType Container)) {
        $safeJournalOutput = @($journalDirectoryOutput | ForEach-Object {
            if ($_ -is [System.Management.Automation.ErrorRecord]) {
                'CHILD_ERROR_TYPE=' + $_.Exception.GetType().Name
            }
            elseif ($_ -is [string] -and $_ -match '^(O46_JOURNAL_DIRECTORY=|O46_INSTALLATION_ID=|O46_SERVICE_SID=|O46_CNG_KEYS=|O46_TPM_NV=|O46_RUNTIME=|O46_JOURNAL_ERROR_TYPE=|O46_JOURNAL_ERROR_MESSAGE=)') {
                [string]$_
            }
        })
        throw ('The O-46 Journal directory preparer failed in disposable Windows CI. ExitCode=' +
            [string]$journalDirectoryExit + '; SafeDiagnostics=' + ($safeJournalOutput -join ' | '))
    }

    $repeatJournalOutput = & $windowsPowerShell @journalArgs 2>&1
    if ($LASTEXITCODE -ne 0 -or
        -not (($repeatJournalOutput -join [Environment]::NewLine) -match 'O46_JOURNAL_DIRECTORY=ALREADY_EXACT')) {
        throw 'The O-46 Journal directory preparer did not verify an already-exact directory without repair.'
    }

    Write-Host 'PASS: explicit O-46 Journal directory preparer enforced typed confirmation, exact Service/SYSTEM DACL, inherited committed/prepared ACLs and idempotent read-only revalidation.'
}
finally {
    if (Test-Path -LiteralPath $journalTestRoot -PathType Container) {
        $adminSidForCleanup = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        & takeown.exe /F $journalTestRoot /R /D Y | Out-Null
        & icacls.exe $journalTestRoot /grant ("*{0}:(OI)(CI)F" -f $adminSidForCleanup) /T /C | Out-Null
        Remove-Item -LiteralPath $journalTestRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host '== Verify Production refuses to start without HTTPS network configuration ==' 
Assert-ProductionRequiresHttpsConfiguration

$centralDesktopSettings = Get-Content -LiteralPath (Join-Path $installDirectory 'appsettings.json') -Raw | ConvertFrom-Json
$initialNetwork = (Get-Content -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json') -Raw | ConvertFrom-Json).Network
if ($centralDesktopSettings.Api.BaseUrl -ne [string]$initialNetwork.ApiBaseUrl -or
    $centralDesktopSettings.Api.BaseUrl -notlike 'https://*:5081/*') {
    throw 'The central Desktop shell did not receive the exact verified HTTPS API endpoint.'
}
Write-Host 'PASS: central Desktop shell and API service use the same verified HTTPS endpoint.'

Write-Host '== Verify automatic client discovery, CA trust and client-only installation =='
Invoke-ClientOnlyInstallerTest
Assert-ServiceReady 'after-client-install'
Write-Host '== Prove Public-profile fail-closed behavior and Private-profile recovery =='
Invoke-PublicNetworkFallbackTest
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
Invoke-SystemInstaller 'repair'
Assert-ServiceReady 'repair'
Assert-KeyProvisionedMarker 'repair'
Assert-DatabaseProvisioning 'repair'

Write-Host '== Uninstall and verify key-directory preservation =='
Invoke-SystemUninstaller 'first-uninstall'
Assert-KeyProvisionedMarker 'first-uninstall'
$pgServiceAfterUninstall = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
$connectionFileAfterUninstall = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
if ($null -eq $pgServiceAfterUninstall -or $pgServiceAfterUninstall.Status -ne 'Running' -or
    -not (Test-Path -LiteralPath $connectionFileAfterUninstall -PathType Leaf) -or
    (Get-FileHash -LiteralPath $connectionFileAfterUninstall -Algorithm SHA256).Hash -ne $script:initialRuntimeConnectionHash) {
    throw 'API uninstall removed or changed the central PostgreSQL cluster or protected runtime credential.'
}

Write-Host '== Reinstall after uninstall to prove the existing DPAPI key was preserved =='
# If the key file was deleted, Install-MDGsmApiService.ps1 sees the existing
# directory and fails closed instead of silently provisioning a replacement.
Invoke-SystemInstaller 'post-uninstall-reinstall'
Assert-ServiceReady 'post-uninstall-reinstall'
Assert-KeyProvisionedMarker 'post-uninstall-reinstall'
Assert-DatabaseProvisioning 'post-uninstall-reinstall'
$setupLogAfterReinstall = Join-Path $env:TEMP 'MD-Gsm-ApiServiceSetup.log'
if (-not (Test-Path -LiteralPath $setupLogAfterReinstall -PathType Leaf) -or
    -not (Get-Content -LiteralPath $setupLogAfterReinstall -Raw).Contains('Existing DPAPI key-provisioned marker found; one-time provisioning skipped.')) {
    throw 'Reinstall did not prove that the existing ProgramData key was reused without provisioning.'
}

Write-Host '== Final cleanup of the disposable Windows runner =='
Invoke-SystemUninstaller 'final-cleanup'
foreach ($originalProfile in $script:originalNetworkCategories) {
    Set-NetConnectionProfile -InterfaceIndex $originalProfile.InterfaceIndex -NetworkCategory $originalProfile.NetworkCategory -ErrorAction SilentlyContinue
}
Write-Host 'PASS: Program Files install, service-token owner/DACL/DPAPI validation, scoped HTTPS and certificate trust, concurrent clients, HTTP downgrade rejection, no PostgreSQL network exposure, Running and Stopped rollback restoration, repair, uninstall marker preservation, and post-uninstall reinstall without reprovisioning.'
) { $_ }
            elseif ($_ -is [System.Management.Automation.ErrorRecord]) { 'PS51_HOST_ERROR=' + $_.Exception.GetType().Name }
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
    $provisionerPath = Join-Path $repositoryRoot 'installer\Provision-MDGsmCentralDatabase.ps1'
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

    $source = Get-Content -LiteralPath $provisionerPath -Raw
    if ($source -match '(?i)Invoke-WebRequest|get\.enterprisedb\.com|MDGsmPgSvc|ServicePassword') {
        throw 'The end-user PostgreSQL provisioner still contains an online download or product-owned Windows password account path.'
    }
    if ($source -notmatch 'PostgreSqlArchivePath' -or
        $source -notmatch 'ProvisioningSqlDirectory' -or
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
    Write-Host 'PASS: offline PostgreSQL archive SHA-256, EDB binary set, bundled SQL templates and no target-host downloader.'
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

function Invoke-SystemInstaller([string] $Phase) {
    $log = Join-Path $env:TEMP ("MD-Gsm-Setup-" + $Phase + ".log")
    if (Test-Path -LiteralPath $log) { Remove-Item -LiteralPath $log -Force }
    $arguments = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /DIR="' +
        $installDirectory + '" /LOG="' + $log + '"'
    $process = Start-Process -FilePath $resolvedInstaller -ArgumentList $arguments -Wait -PassThru
    if ($null -eq $process -or $process.ExitCode -ne 0) {
        $tail = if (Test-Path -LiteralPath $log) {
            (Get-Content -LiteralPath $log -Tail 80) -join [Environment]::NewLine
        } else {
            'Inno Setup did not create an installation log.'
        }
        $code = if ($null -eq $process) { 'no-process-result' } else { [string]$process.ExitCode }
        $diagnostics = ''
        try {
            $diagnostics = Get-ServiceFailureDiagnostics $Phase
        } catch {
            $diagnostics = "Could not collect service setup diagnostics: " + $_.Exception.ToString()
        }
        throw ("Installer phase '" + $Phase + "' failed with exit code " + $code + "." +
            [Environment]::NewLine + $tail +
            [Environment]::NewLine + "=== PREPARE / SERVICE SETUP DIAGNOSTICS ===" +
            [Environment]::NewLine + $diagnostics)
    }
    if (-not (Test-Path -LiteralPath $log -PathType Leaf)) {
        throw "Installer phase '$Phase' returned success without an Inno Setup log."
    }
    Write-Host ("PASS: installer phase '" + $Phase + "' completed with exit code " + $process.ExitCode)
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

function Assert-ServiceReady([string] $Phase) {
    $service = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
    if ($null -eq $service -or $service.State -ne 'Running') {
        $diagnostics = Get-ServiceFailureDiagnostics $Phase
        Write-Host ("SERVICE FAILURE DIAGNOSTICS after phase '$Phase':" + [Environment]::NewLine + $diagnostics)
        throw "MDGsmApi is not running after phase '$Phase'. See service state, exit codes, SCM/.NET events, and installer log above."
    }
    if ($service.StartName -ne 'NT AUTHORITY\LocalService') {
        $diagnostics = Get-ServiceFailureDiagnostics $Phase
        Write-Host ("SERVICE IDENTITY DIAGNOSTICS after phase '$Phase':" + [Environment]::NewLine + $diagnostics)
        throw "MDGsmApi is not running as LocalService after phase '$Phase'."
    }

    try {
        $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
        if (-not (Test-Path -LiteralPath $networkConfigPath -PathType Leaf)) {
            throw 'The machine-local HTTPS network configuration is missing.'
        }
        $networkConfig = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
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
            ([string]$network.RootCaThumbprint -replace '[^0-9A-Fa-f]', '').Length -ne 40 -or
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

        $firewallRule = Get-NetFirewallRule -Name 'MDGsmApiHttps5081' -ErrorAction SilentlyContinue
        if ([bool]$network.RemoteAccessEnabled) {
            if ($null -eq $firewallRule -or $firewallRule.Enabled -ne 'True' -or
                $network.BindAddress -in @('127.0.0.1', '::1') -or
                [string]::IsNullOrWhiteSpace([string]$network.NetworkCidr)) {
                throw 'Remote HTTPS is enabled without an exact private-interface and CIDR-scoped firewall rule.'
            }
            $addressFilter = @(Get-NetFirewallAddressFilter -AssociatedNetFirewallRule $firewallRule)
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
            $interfaceFilter = Get-NetFirewallInterfaceFilter -AssociatedNetFirewallRule $firewallRule
            if (-not (@($interfaceFilter.InterfaceAlias) -contains [string]$network.InterfaceAlias)) {
                throw 'The HTTPS firewall rule is not restricted to the detected Windows network interface.'
            }
            $portFilter = Get-NetFirewallPortFilter -AssociatedNetFirewallRule $firewallRule
            if ([int]$portFilter.LocalPort -ne 5081 -or $portFilter.Protocol -ne 'TCP') {
                throw 'The HTTPS firewall rule is not limited to TCP 5081.'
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
    foreach ($required in @($psql, $statePath, $adminSecretPath, $connectionFile, $o46DbaTool)) {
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
        [string]$state.PostgreSqlSystemIdentifier -notmatch '^\d{10,20}$') {
        throw "The central PostgreSQL state does not record the approved ready identity and immutable cluster system identifier after '$Phase'."
    }
    # Hash the protected connection blob itself; never hash the uninitialized local variable.
    $connectionHash = (Get-FileHash -LiteralPath $connectionFile -Algorithm SHA256).Hash
    if ($null -eq $script:initialRuntimeConnectionHash) {
        $script:initialRuntimeConnectionHash = $connectionHash
    } elseif ($connectionHash -ne $script:initialRuntimeConnectionHash) {
        throw "The protected API database credential changed during '$Phase'; Repair/Reinstall must preserve it."
    }

    $adminBundle = (Unprotect-TestSecret $adminSecretPath) | ConvertFrom-Json
    $connectionString = Unprotect-TestSecret $connectionFile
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
        $migrationHistory = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT count(*) FROM pg_tables WHERE schemaname='public' AND tablename='mdgsm_migration_history';"
        if ($LASTEXITCODE -ne 0 -or "$migrationHistory".Trim() -ne '0') {
            throw 'Installer unexpectedly applied application schema migrations.'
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
        $adminPassword = $null
        $connectionString = $null
        $adminBundle = $null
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
    Write-Host ("PASS: PostgreSQL 18.7 identity, dedicated service SID, exact data-root/data-directory DACLs, loopback-only listener, API LOGIN/membership, protected secret preservation, read-only catalog export and no schema migrations verified after '$Phase'.")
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
    try {
        $config = $originalConfig | ConvertFrom-Json
        $config.Network.CertificateThumbprint = $Thumbprint
        [System.IO.File]::WriteAllText($temporaryConfig, ($config | ConvertTo-Json -Depth 8), [System.Text.UTF8Encoding]::new($false))
        Move-Item -LiteralPath $temporaryConfig -Destination $networkConfigPath -Force

        $apiExe = Join-Path $env:ProgramFiles 'MD-Gsm\Api\MDGsm.Api.exe'
        $process = Start-Process -FilePath $apiExe -PassThru -RedirectStandardOutput $log -RedirectStandardError ($log + '.err')
        if (-not $process.WaitForExit(12000)) {
            Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
            throw "The API accepted $Label and continued starting instead of rejecting its TLS certificate configuration."
        }

        $combinedOutput = ''
        if (Test-Path -LiteralPath $log) { $combinedOutput += Get-Content -LiteralPath $log -Raw }
        if (Test-Path -LiteralPath ($log + '.err')) { $combinedOutput += Get-Content -LiteralPath ($log + '.err') -Raw }
        if ($process.ExitCode -eq 0 -or $combinedOutput -notlike ('*' + $ExpectedText + '*')) {
            throw ("API TLS certificate loader did not fail closed for " + $Label + ". ExitCode=" + $process.ExitCode + "; output=" + $combinedOutput)
        }
        Write-Host ("PASS: API startup rejected " + $Label + " before opening its HTTPS listener.")
    } finally {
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

    Stop-Service -Name $serviceName -Force
    $deadline = (Get-Date).AddSeconds(30)
    do {
        Start-Sleep -Milliseconds 500
        $service = Get-Service -Name $serviceName
    } while ($service.Status -ne 'Stopped' -and (Get-Date) -lt $deadline)
    if ($service.Status -ne 'Stopped') {
        throw 'Could not stop the API before the production no-network-config test.'
    }

    try {
        Move-Item -LiteralPath $networkConfigPath -Destination $hiddenConfigPath -Force
        $env:ASPNETCORE_ENVIRONMENT = 'Production'
        $env:DOTNET_ENVIRONMENT = 'Production'
        $process = Start-Process -FilePath $apiExe -PassThru -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
        if (-not $process.WaitForExit(12000)) {
            Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
            throw 'The Production API continued running when its HTTPS network configuration was absent.'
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
        Write-Host 'PASS: Production API refuses to start without machine-local HTTPS configuration; no HTTP or HTTPS listener remains.'
    } finally {
        if (Test-Path -LiteralPath $hiddenConfigPath) {
            Move-Item -LiteralPath $hiddenConfigPath -Destination $networkConfigPath -Force
        }
        if ($null -eq $oldEnvironment) { Remove-Item Env:ASPNETCORE_ENVIRONMENT -ErrorAction SilentlyContinue }
        else { $env:ASPNETCORE_ENVIRONMENT = $oldEnvironment }
        if ($null -eq $oldDotnetEnvironment) { Remove-Item Env:DOTNET_ENVIRONMENT -ErrorAction SilentlyContinue }
        else { $env:DOTNET_ENVIRONMENT = $oldDotnetEnvironment }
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
        throw ("Network provisioner failed during " + $Label + " (exit " + $exitCode + ")." +
            [Environment]::NewLine + ($output -join [Environment]::NewLine))
    }
    Write-Host ("PASS: automatic network provisioner completed during " + $Label + ".")
}

function Invoke-PublicNetworkFallbackTest {
    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $before = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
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

        $fallback = (Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json).Network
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

    $restored = (Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json).Network
    if (-not [bool]$restored.RemoteAccessEnabled -or
        $restored.BindAddress -ne [string]$before.Network.BindAddress -or
        $restored.NetworkCidr -ne [string]$before.Network.NetworkCidr -or
        -not (Test-Path -LiteralPath (Join-Path $env:PUBLIC 'Documents\MD-Gsm-Client-Connection.mdgsm.json'))) {
        throw 'The installer did not restore the original scoped HTTPS configuration after returning to a Private network.'
    }
    Assert-ServiceReady 'private-profile-recovery'
}
function Invoke-ClientOnlyInstallerTest {
    $apiServiceBefore = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
    $postgresServiceBefore = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
    if ($null -eq $apiServiceBefore -or $apiServiceBefore.State -ne 'Running' -or
        $null -eq $postgresServiceBefore -or $postgresServiceBefore.Status -ne 'Running') {
        throw 'The central API and PostgreSQL must be running before the client-only installation test.'
    }

    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $network = (Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json).Network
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

function Invoke-LegacyStateResumeRegression {
    Write-Host '== Regression: recover initdb-complete PostgreSQL from legacy State without the identifier property =='
    $provisioningRoot = Join-Path $env:ProgramData 'MD-Gsm\Provisioning'
    $dataDirectory = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18') 'data'
    $statePath = Join-Path (Join-Path $provisioningRoot 'PostgreSQL') 'cluster-state.json'
    $archivePath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\artifacts\dependencies\postgresql-18.7-2-windows-x64-binaries.zip'))
    $provisionerPath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\installer\Provision-MDGsmCentralDatabase.ps1'))
    $sourceSqlDirectory = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\database\provisioning'))
    $interruptedSqlDirectory = Join-Path $env:TEMP ('MDGsm-Interrupted-SQL-' + [Guid]::NewGuid().ToString('N'))
    if ((Test-Path -LiteralPath $provisioningRoot) -or (Test-Path -LiteralPath $dataDirectory) -or
        (Test-Path -LiteralPath (Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18'))) {
        throw 'Legacy-state resume regression requires a clean disposable Windows runner.'
    }
    foreach ($requiredPath in @($archivePath, $provisionerPath, (Join-Path $sourceSqlDirectory '0000-create-database.sql'))) {
        if (-not (Test-Path -LiteralPath $requiredPath -PathType Leaf)) { throw ('A required regression input is missing: ' + $requiredPath) }
    }
    New-Item -ItemType Directory -Path $interruptedSqlDirectory -Force | Out-Null
    Copy-Item -Path (Join-Path $sourceSqlDirectory '*') -Destination $interruptedSqlDirectory -Force
    Remove-Item -LiteralPath (Join-Path $interruptedSqlDirectory '0000-create-database.sql') -Force
    try {
        # The missing CREATE DATABASE template interrupts provisioning only after
        # EDB extraction, service creation and successful initdb.
        $interruptedArguments = @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$provisionerPath,
            '-InstallDirectory',$installDirectory,'-PostgreSqlArchivePath',$archivePath,'-ProvisioningSqlDirectory',$interruptedSqlDirectory)
        $interruptedOutput = & $powerShell51 @interruptedArguments 2>&1
        $interruptedExitCode = $LASTEXITCODE
        if ($interruptedExitCode -eq 0) { throw 'The interrupted provisioning fixture unexpectedly completed without its required SQL template.' }
        $interruptedDiagnostic = @($interruptedOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
        if ($interruptedDiagnostic -notmatch '(?i)0000-create-database\.sql') {
            throw ('Provisioning stopped for an unexpected reason before the intended post-initdb interruption: ' + $interruptedDiagnostic)
        }
        if (-not (Test-Path -LiteralPath $statePath -PathType Leaf) -or
            -not (Test-Path -LiteralPath (Join-Path $dataDirectory 'PG_VERSION') -PathType Leaf)) {
            throw 'The interruption did not leave the expected state file and initialized PostgreSQL data directory.'
        }
        $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        if ($state.Status -ne 'provisioning' -or [string]::IsNullOrWhiteSpace([string]$state.PostgreSqlSystemIdentifier)) {
            throw 'The interruption fixture must leave a provisioning State with the first-run system identifier recorded.'
        }
        $systemIdentifierBefore = Get-TestPostgreSqlSystemIdentifier $dataDirectory
        if ([string]$state.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore) {
            throw 'The saved State identifier does not match pg_controldata before legacy-state recovery.'
        }
        # Recreate the historical JSON shape: property absent, not merely null.
        $legacyState = [ordered]@{}
        foreach ($property in $state.PSObject.Properties) {
            if ($property.Name -cne 'PostgreSqlSystemIdentifier' -and
                $property.Name -cne 'RuntimeIdentityVerifiedAtUtc') {
                $legacyState[$property.Name] = $property.Value
            }
        }
        [System.IO.File]::WriteAllText($statePath, ($legacyState | ConvertTo-Json -Depth 6), [System.Text.UTF8Encoding]::new($false))
        $legacyRoundTrip = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        if ($null -ne $legacyRoundTrip.PSObject.Properties['PostgreSqlSystemIdentifier'] -or
            $null -ne $legacyRoundTrip.PSObject.Properties['RuntimeIdentityVerifiedAtUtc']) {
            throw 'The regression fixture still contains a field added after the legacy State shape was created.'
        }
        $resumeArguments = @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$provisionerPath,
            '-InstallDirectory',$installDirectory,'-PostgreSqlArchivePath',$archivePath,'-ProvisioningSqlDirectory',$sourceSqlDirectory)
        $resumeOutput = & $powerShell51 @resumeArguments 2>&1
        $resumeExitCode = $LASTEXITCODE
        if ($resumeExitCode -ne 0) {
            throw ('Provisioner could not resume a valid initdb-complete legacy State: ' +
                (@($resumeOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine))
        }
        $resumedState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        $systemIdentifierAfter = Get-TestPostgreSqlSystemIdentifier $dataDirectory
        if ($resumedState.Status -ne 'ready' -or [string]$resumedState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore -or
            [string]::IsNullOrWhiteSpace([string]$resumedState.RuntimeIdentityVerifiedAtUtc) -or
            $systemIdentifierAfter -cne $systemIdentifierBefore) {
            throw 'Legacy State resume did not preserve and persist the exact original on-disk PostgreSQL cluster identity.'
        }
        if (-not (Test-Path -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi') -PathType Leaf)) {
            throw 'Legacy State resume did not complete the protected API database connection credential.'
        }
        Write-Host ('PASS: legacy State missing PostgreSqlSystemIdentifier resumed the existing cluster; pg_controldata ID remained ' + $systemIdentifierBefore + '; initdb was not rerun.')
    }
    finally { Remove-Item -LiteralPath $interruptedSqlDirectory -Recurse -Force -ErrorAction SilentlyContinue }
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
    if ($beforeState.Status -ne 'ready' -or [string]$beforeState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore) {
        throw 'Database-phase failure precondition is not a complete, identity-bound PostgreSQL cluster.'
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
        $systemIdentifierAfter -cne $systemIdentifierBefore -or $connectionHashAfter -cne $connectionHashBefore) {
        throw 'Database-phase rollback did not preserve the PostgreSQL service, cluster identity, ready State and protected API credential for retry.'
    }
    Write-Host 'PASS: injected Database phase failure returned nonzero, copied no Desktop/API/uninstaller files, left no API service, and preserved the ready PostgreSQL cluster and secret for retry.'
}

Invoke-LegacyStateResumeRegression
Invoke-DatabasePhaseFailureRegression
Write-Host '== Initial system-wide installation / retry after controlled Database failure =='
Invoke-SystemInstaller 'initial-install'

if (-not (Test-Path -LiteralPath (Join-Path $installDirectory 'MDGsm.Desktop.exe') -PathType Leaf)) {
    throw 'Desktop executable is not under Program Files\MD-Gsm.'
}
if (-not (Test-Path -LiteralPath (Join-Path $installDirectory 'Api\MDGsm.Api.exe') -PathType Leaf)) {
    throw 'API executable is not under Program Files\MD-Gsm\Api.'
}
Assert-KeyProvisionedMarker 'initial-install'

# The setup identity must not read the file. The installer itself verifies the
# exact file and directory DACLs before starting the service; service startup
# validates successful DPAPI unprotection under NT SERVICE\MDGsmApi.
Assert-ServiceReady 'initial-install'
Assert-DatabaseProvisioning 'initial-install'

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

$wrongHostOutput = & $windowsPowerShell -NoProfile -ExecutionPolicy Bypass -File $o46DbaTool -OperatorConfirmsDesignatedCentralHost -ExpectedSystemIdentifier '0000000000' -TypedHostConfirmation $o46Confirmation -Confirm:$false 2>&1
if ($LASTEXITCODE -eq 0) {
    throw 'The O-46 DBA initializer accepted an unexpected PostgreSQL system identifier.'
}
$wrongConfirmationOutput = & $windowsPowerShell -NoProfile -ExecutionPolicy Bypass -File $o46DbaTool -OperatorConfirmsDesignatedCentralHost -ExpectedSystemIdentifier ([string]$initialClusterState.PostgreSqlSystemIdentifier) -TypedHostConfirmation 'WRONG HOST CONFIRMATION PHRASE' -Confirm:$false 2>&1
if ($LASTEXITCODE -eq 0) {
    throw 'The O-46 DBA initializer accepted an incorrect typed target-host confirmation.'
}

$o46DbaOutput = & $windowsPowerShell -NoProfile -ExecutionPolicy Bypass -File $o46DbaTool -OperatorConfirmsDesignatedCentralHost -ExpectedSystemIdentifier ([string]$initialClusterState.PostgreSqlSystemIdentifier) -TypedHostConfirmation $o46Confirmation -Confirm:$false 2>&1
$o46DbaExitCode = $LASTEXITCODE
if ($o46DbaExitCode -ne 0 -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'O46_STATE=EXACT') -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'O46_CHANGE=APPLIED_BY_EXPLICIT_LOCAL_DBA_OPERATION') -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'MIGRATIONS_0010_0017=NOT_APPLIED')) {
    $safeO46Diagnostics = @($o46DbaOutput | ForEach-Object {
        if ($_ -is [System.Management.Automation.ErrorRecord]) {
            $safeMessage = [string]$_.Exception.Message
            $sqlStateMatch = [regex]::Match(
                $safeMessage,
                '(?im)(?:SQL\s*STATE|SQLSTATE)\s*[:=]?\s*([0-9A-Z]{5})|^\s*(?:ERROR|FATAL|PANIC):\s*([0-9A-Z]{5})\b')
            $sqlState = if ($sqlStateMatch.Success) {
                if ($sqlStateMatch.Groups[1].Success) { $sqlStateMatch.Groups[1].Value.ToUpperInvariant() }
                else { $sqlStateMatch.Groups[2].Value.ToUpperInvariant() }
            } else { 'UNAVAILABLE' }
            $categoryMatch = [regex]::Match($safeMessage, '(?i)category=([A-Z_]+)')
            $category = if ($categoryMatch.Success) { $categoryMatch.Groups[1].Value } else { 'UNCLASSIFIED' }
            $stageMatch = [regex]::Match($safeMessage, '(?i)O46_STAGE=([A-Z0-9_]{1,64})')
            $stage = if ($stageMatch.Success) { $stageMatch.Groups[1].Value.ToUpperInvariant() } else { 'UNAVAILABLE' }
            'CHILD_ERROR_RECORD=' + $_.Exception.GetType().Name +
                ';FQID=' + [string]$_.FullyQualifiedErrorId +
                ';STAGE=' + $stage + ';SQLSTATE=' + $sqlState + ';CATEGORY=' + $category
        }
        elseif ($_ -is [string] -and $_ -match '^(O46_STATE=|O46_STAGE=|POSTGRESQL_SYSTEM_IDENTIFIER=|O46_CHANGE=|MIGRATIONS_0010_0017=|ROUTINES=|PRODUCT_RUNTIME=|O46_ERROR_TYPE=|O46_SQLSTATE=|O46_ERROR_CATEGORY=|O46_STDERR_LINES=|O46_STDERR_SHA256=|NOTE=)') {
            [string]$_
        }
        elseif ($null -ne $_) {
            'CHILD_OUTPUT_TYPE=' + $_.GetType().FullName
        }
    })
    throw ('The explicit O-46 local DBA operation failed or returned an unexpected result in the disposable PostgreSQL cluster. ExitCode=' +
        [string]$o46DbaExitCode + '; OutputCount=' + [string]@($o46DbaOutput).Count +
        '; SafeDiagnostics=' + ($safeO46Diagnostics -join ' | '))
}
Write-Host 'PASS: explicit O-46 DBA operation created only the two NOLOGIN roles, schema, USAGE and SET-only API membership in disposable PostgreSQL.'
Assert-DatabaseProvisioning 'after-o46-local-dba-operation'

$o46RepeatOutput = & $windowsPowerShell -NoProfile -ExecutionPolicy Bypass -File $o46DbaTool -OperatorConfirmsDesignatedCentralHost -ExpectedSystemIdentifier ([string]$initialClusterState.PostgreSqlSystemIdentifier) -TypedHostConfirmation $o46Confirmation -Confirm:$false 2>&1
if ($LASTEXITCODE -ne 0 -or -not (($o46RepeatOutput -join [Environment]::NewLine) -match 'O46_CHANGE=NO_OP_ALREADY_EXACT')) {
    throw 'The O-46 DBA initializer is not idempotent for an already-exact state.'
}
Write-Host 'PASS: repeated O-46 DBA invocation performed no role, schema or ACL mutation.'

Write-Host '== Exercise the explicit O-46 protected Journal directory preparer on a disposable InstallationId =='
if (-not (Test-Path -LiteralPath $o46JournalDirectoryTool -PathType Leaf)) {
    throw 'The packaged O-46 Journal directory preparer is missing from the installed application directory.'
}
$journalTestInstallationId = [Guid]::NewGuid()
$journalTestRoot = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\IdentityAccess\O46\Journal') $journalTestInstallationId.ToString('N')
$journalConfirmation = 'CREATE O46 JOURNAL DIRECTORY ON ' + $env:COMPUTERNAME +
    ' FOR ' + $journalTestInstallationId.ToString('D')
try {
    $wrongJournalArgs = @(
        '-NoProfile','-ExecutionPolicy','Bypass','-File',$o46JournalDirectoryTool,
        '-InstallationId',$journalTestInstallationId.ToString('D'),
        '-OperatorConfirmsDesignatedHost',
        '-TypedHostConfirmation','WRONG JOURNAL HOST CONFIRMATION','-Confirm:$false'
    )
    $wrongJournalOutput = & $windowsPowerShell @wrongJournalArgs 2>&1
    if ($LASTEXITCODE -eq 0 -or (Test-Path -LiteralPath $journalTestRoot)) {
        throw 'The O-46 Journal directory preparer accepted an incorrect host confirmation or created a directory before confirmation.'
    }

    $journalArgs = @(
        '-NoProfile','-ExecutionPolicy','Bypass','-File',$o46JournalDirectoryTool,
        '-InstallationId',$journalTestInstallationId.ToString('D'),
        '-OperatorConfirmsDesignatedHost',
        '-TypedHostConfirmation',$journalConfirmation,'-Confirm:$false'
    )
    $journalDirectoryOutput = & $windowsPowerShell @journalArgs 2>&1
    $journalDirectoryExit = $LASTEXITCODE
    if ($journalDirectoryExit -ne 0 -or
        -not (($journalDirectoryOutput -join [Environment]::NewLine) -match 'O46_JOURNAL_DIRECTORY=CREATED_AND_VERIFIED') -or
        -not (Test-Path -LiteralPath (Join-Path $journalTestRoot 'committed') -PathType Container) -or
        -not (Test-Path -LiteralPath (Join-Path $journalTestRoot 'prepared') -PathType Container)) {
        $safeJournalOutput = @($journalDirectoryOutput | ForEach-Object {
            if ($_ -is [System.Management.Automation.ErrorRecord]) {
                'CHILD_ERROR_TYPE=' + $_.Exception.GetType().Name
            }
            elseif ($_ -is [string] -and $_ -match '^(O46_JOURNAL_DIRECTORY=|O46_INSTALLATION_ID=|O46_SERVICE_SID=|O46_CNG_KEYS=|O46_TPM_NV=|O46_RUNTIME=|O46_JOURNAL_ERROR_TYPE=|O46_JOURNAL_ERROR_MESSAGE=)') {
                [string]$_
            }
        })
        throw ('The O-46 Journal directory preparer failed in disposable Windows CI. ExitCode=' +
            [string]$journalDirectoryExit + '; SafeDiagnostics=' + ($safeJournalOutput -join ' | '))
    }

    $repeatJournalOutput = & $windowsPowerShell @journalArgs 2>&1
    if ($LASTEXITCODE -ne 0 -or
        -not (($repeatJournalOutput -join [Environment]::NewLine) -match 'O46_JOURNAL_DIRECTORY=ALREADY_EXACT')) {
        throw 'The O-46 Journal directory preparer did not verify an already-exact directory without repair.'
    }

    Write-Host 'PASS: explicit O-46 Journal directory preparer enforced typed confirmation, exact Service/SYSTEM DACL, inherited committed/prepared ACLs and idempotent read-only revalidation.'
}
finally {
    if (Test-Path -LiteralPath $journalTestRoot -PathType Container) {
        $adminSidForCleanup = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        & takeown.exe /F $journalTestRoot /R /D Y | Out-Null
        & icacls.exe $journalTestRoot /grant ("*{0}:(OI)(CI)F" -f $adminSidForCleanup) /T /C | Out-Null
        Remove-Item -LiteralPath $journalTestRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host '== Verify Production refuses to start without HTTPS network configuration ==' 
Assert-ProductionRequiresHttpsConfiguration

$centralDesktopSettings = Get-Content -LiteralPath (Join-Path $installDirectory 'appsettings.json') -Raw | ConvertFrom-Json
$initialNetwork = (Get-Content -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json') -Raw | ConvertFrom-Json).Network
if ($centralDesktopSettings.Api.BaseUrl -ne [string]$initialNetwork.ApiBaseUrl -or
    $centralDesktopSettings.Api.BaseUrl -notlike 'https://*:5081/*') {
    throw 'The central Desktop shell did not receive the exact verified HTTPS API endpoint.'
}
Write-Host 'PASS: central Desktop shell and API service use the same verified HTTPS endpoint.'

Write-Host '== Verify automatic client discovery, CA trust and client-only installation =='
Invoke-ClientOnlyInstallerTest
Assert-ServiceReady 'after-client-install'
Write-Host '== Prove Public-profile fail-closed behavior and Private-profile recovery =='
Invoke-PublicNetworkFallbackTest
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
Invoke-SystemInstaller 'repair'
Assert-ServiceReady 'repair'
Assert-KeyProvisionedMarker 'repair'
Assert-DatabaseProvisioning 'repair'

Write-Host '== Uninstall and verify key-directory preservation =='
Invoke-SystemUninstaller 'first-uninstall'
Assert-KeyProvisionedMarker 'first-uninstall'
$pgServiceAfterUninstall = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
$connectionFileAfterUninstall = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
if ($null -eq $pgServiceAfterUninstall -or $pgServiceAfterUninstall.Status -ne 'Running' -or
    -not (Test-Path -LiteralPath $connectionFileAfterUninstall -PathType Leaf) -or
    (Get-FileHash -LiteralPath $connectionFileAfterUninstall -Algorithm SHA256).Hash -ne $script:initialRuntimeConnectionHash) {
    throw 'API uninstall removed or changed the central PostgreSQL cluster or protected runtime credential.'
}

Write-Host '== Reinstall after uninstall to prove the existing DPAPI key was preserved =='
# If the key file was deleted, Install-MDGsmApiService.ps1 sees the existing
# directory and fails closed instead of silently provisioning a replacement.
Invoke-SystemInstaller 'post-uninstall-reinstall'
Assert-ServiceReady 'post-uninstall-reinstall'
Assert-KeyProvisionedMarker 'post-uninstall-reinstall'
Assert-DatabaseProvisioning 'post-uninstall-reinstall'
$setupLogAfterReinstall = Join-Path $env:TEMP 'MD-Gsm-ApiServiceSetup.log'
if (-not (Test-Path -LiteralPath $setupLogAfterReinstall -PathType Leaf) -or
    -not (Get-Content -LiteralPath $setupLogAfterReinstall -Raw).Contains('Existing DPAPI key-provisioned marker found; one-time provisioning skipped.')) {
    throw 'Reinstall did not prove that the existing ProgramData key was reused without provisioning.'
}

Write-Host '== Final cleanup of the disposable Windows runner =='
Invoke-SystemUninstaller 'final-cleanup'
foreach ($originalProfile in $script:originalNetworkCategories) {
    Set-NetConnectionProfile -InterfaceIndex $originalProfile.InterfaceIndex -NetworkCategory $originalProfile.NetworkCategory -ErrorAction SilentlyContinue
}
Write-Host 'PASS: Program Files install, service-token owner/DACL/DPAPI validation, scoped HTTPS and certificate trust, concurrent clients, HTTP downgrade rejection, no PostgreSQL network exposure, Running and Stopped rollback restoration, repair, uninstall marker preservation, and post-uninstall reinstall without reprovisioning.'
 -or
            $line -match '^MIGRATIONS_0010_0017=(NOT_APPLIED|APPLIED)
Write-Host 'PASS: repeated O-46 DBA invocation performed no role, schema or ACL mutation.'

Write-Host '== Exercise the explicit O-46 protected Journal directory preparer on a disposable InstallationId =='
if (-not (Test-Path -LiteralPath $o46JournalDirectoryTool -PathType Leaf)) {
    throw 'The packaged O-46 Journal directory preparer is missing from the installed application directory.'
}
$journalTestInstallationId = [Guid]::NewGuid()
$journalTestRoot = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\IdentityAccess\O46\Journal') $journalTestInstallationId.ToString('N')
$journalConfirmation = 'CREATE O46 JOURNAL DIRECTORY ON ' + $env:COMPUTERNAME +
    ' FOR ' + $journalTestInstallationId.ToString('D')
try {
    $wrongJournalArgs = @(
        '-NoProfile','-ExecutionPolicy','Bypass','-File',$o46JournalDirectoryTool,
        '-InstallationId',$journalTestInstallationId.ToString('D'),
        '-OperatorConfirmsDesignatedHost',
        '-TypedHostConfirmation','WRONG JOURNAL HOST CONFIRMATION','-Confirm:$false'
    )
    $wrongJournalOutput = & $windowsPowerShell @wrongJournalArgs 2>&1
    if ($LASTEXITCODE -eq 0 -or (Test-Path -LiteralPath $journalTestRoot)) {
        throw 'The O-46 Journal directory preparer accepted an incorrect host confirmation or created a directory before confirmation.'
    }

    $journalArgs = @(
        '-NoProfile','-ExecutionPolicy','Bypass','-File',$o46JournalDirectoryTool,
        '-InstallationId',$journalTestInstallationId.ToString('D'),
        '-OperatorConfirmsDesignatedHost',
        '-TypedHostConfirmation',$journalConfirmation,'-Confirm:$false'
    )
    $journalDirectoryOutput = & $windowsPowerShell @journalArgs 2>&1
    $journalDirectoryExit = $LASTEXITCODE
    if ($journalDirectoryExit -ne 0 -or
        -not (($journalDirectoryOutput -join [Environment]::NewLine) -match 'O46_JOURNAL_DIRECTORY=CREATED_AND_VERIFIED') -or
        -not (Test-Path -LiteralPath (Join-Path $journalTestRoot 'committed') -PathType Container) -or
        -not (Test-Path -LiteralPath (Join-Path $journalTestRoot 'prepared') -PathType Container)) {
        $safeJournalOutput = @($journalDirectoryOutput | ForEach-Object {
            if ($_ -is [System.Management.Automation.ErrorRecord]) {
                'CHILD_ERROR_TYPE=' + $_.Exception.GetType().Name
            }
            elseif ($_ -is [string] -and $_ -match '^(O46_JOURNAL_DIRECTORY=|O46_INSTALLATION_ID=|O46_SERVICE_SID=|O46_CNG_KEYS=|O46_TPM_NV=|O46_RUNTIME=|O46_JOURNAL_ERROR_TYPE=|O46_JOURNAL_ERROR_MESSAGE=)') {
                [string]$_
            }
        })
        throw ('The O-46 Journal directory preparer failed in disposable Windows CI. ExitCode=' +
            [string]$journalDirectoryExit + '; SafeDiagnostics=' + ($safeJournalOutput -join ' | '))
    }

    $repeatJournalOutput = & $windowsPowerShell @journalArgs 2>&1
    if ($LASTEXITCODE -ne 0 -or
        -not (($repeatJournalOutput -join [Environment]::NewLine) -match 'O46_JOURNAL_DIRECTORY=ALREADY_EXACT')) {
        throw 'The O-46 Journal directory preparer did not verify an already-exact directory without repair.'
    }

    Write-Host 'PASS: explicit O-46 Journal directory preparer enforced typed confirmation, exact Service/SYSTEM DACL, inherited committed/prepared ACLs and idempotent read-only revalidation.'
}
finally {
    if (Test-Path -LiteralPath $journalTestRoot -PathType Container) {
        $adminSidForCleanup = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        & takeown.exe /F $journalTestRoot /R /D Y | Out-Null
        & icacls.exe $journalTestRoot /grant ("*{0}:(OI)(CI)F" -f $adminSidForCleanup) /T /C | Out-Null
        Remove-Item -LiteralPath $journalTestRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host '== Verify Production refuses to start without HTTPS network configuration ==' 
Assert-ProductionRequiresHttpsConfiguration

$centralDesktopSettings = Get-Content -LiteralPath (Join-Path $installDirectory 'appsettings.json') -Raw | ConvertFrom-Json
$initialNetwork = (Get-Content -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json') -Raw | ConvertFrom-Json).Network
if ($centralDesktopSettings.Api.BaseUrl -ne [string]$initialNetwork.ApiBaseUrl -or
    $centralDesktopSettings.Api.BaseUrl -notlike 'https://*:5081/*') {
    throw 'The central Desktop shell did not receive the exact verified HTTPS API endpoint.'
}
Write-Host 'PASS: central Desktop shell and API service use the same verified HTTPS endpoint.'

Write-Host '== Verify automatic client discovery, CA trust and client-only installation =='
Invoke-ClientOnlyInstallerTest
Assert-ServiceReady 'after-client-install'
Write-Host '== Prove Public-profile fail-closed behavior and Private-profile recovery =='
Invoke-PublicNetworkFallbackTest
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
Invoke-SystemInstaller 'repair'
Assert-ServiceReady 'repair'
Assert-KeyProvisionedMarker 'repair'
Assert-DatabaseProvisioning 'repair'

Write-Host '== Uninstall and verify key-directory preservation =='
Invoke-SystemUninstaller 'first-uninstall'
Assert-KeyProvisionedMarker 'first-uninstall'
$pgServiceAfterUninstall = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
$connectionFileAfterUninstall = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
if ($null -eq $pgServiceAfterUninstall -or $pgServiceAfterUninstall.Status -ne 'Running' -or
    -not (Test-Path -LiteralPath $connectionFileAfterUninstall -PathType Leaf) -or
    (Get-FileHash -LiteralPath $connectionFileAfterUninstall -Algorithm SHA256).Hash -ne $script:initialRuntimeConnectionHash) {
    throw 'API uninstall removed or changed the central PostgreSQL cluster or protected runtime credential.'
}

Write-Host '== Reinstall after uninstall to prove the existing DPAPI key was preserved =='
# If the key file was deleted, Install-MDGsmApiService.ps1 sees the existing
# directory and fails closed instead of silently provisioning a replacement.
Invoke-SystemInstaller 'post-uninstall-reinstall'
Assert-ServiceReady 'post-uninstall-reinstall'
Assert-KeyProvisionedMarker 'post-uninstall-reinstall'
Assert-DatabaseProvisioning 'post-uninstall-reinstall'
$setupLogAfterReinstall = Join-Path $env:TEMP 'MD-Gsm-ApiServiceSetup.log'
if (-not (Test-Path -LiteralPath $setupLogAfterReinstall -PathType Leaf) -or
    -not (Get-Content -LiteralPath $setupLogAfterReinstall -Raw).Contains('Existing DPAPI key-provisioned marker found; one-time provisioning skipped.')) {
    throw 'Reinstall did not prove that the existing ProgramData key was reused without provisioning.'
}

Write-Host '== Final cleanup of the disposable Windows runner =='
Invoke-SystemUninstaller 'final-cleanup'
foreach ($originalProfile in $script:originalNetworkCategories) {
    Set-NetConnectionProfile -InterfaceIndex $originalProfile.InterfaceIndex -NetworkCategory $originalProfile.NetworkCategory -ErrorAction SilentlyContinue
}
Write-Host 'PASS: Program Files install, service-token owner/DACL/DPAPI validation, scoped HTTPS and certificate trust, concurrent clients, HTTP downgrade rejection, no PostgreSQL network exposure, Running and Stopped rollback restoration, repair, uninstall marker preservation, and post-uninstall reinstall without reprovisioning.'
) { $_ }
            elseif ($_ -is [System.Management.Automation.ErrorRecord]) { 'PS51_HOST_ERROR=' + $_.Exception.GetType().Name }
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
    $provisionerPath = Join-Path $repositoryRoot 'installer\Provision-MDGsmCentralDatabase.ps1'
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

    $source = Get-Content -LiteralPath $provisionerPath -Raw
    if ($source -match '(?i)Invoke-WebRequest|get\.enterprisedb\.com|MDGsmPgSvc|ServicePassword') {
        throw 'The end-user PostgreSQL provisioner still contains an online download or product-owned Windows password account path.'
    }
    if ($source -notmatch 'PostgreSqlArchivePath' -or
        $source -notmatch 'ProvisioningSqlDirectory' -or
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
    Write-Host 'PASS: offline PostgreSQL archive SHA-256, EDB binary set, bundled SQL templates and no target-host downloader.'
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

function Invoke-SystemInstaller([string] $Phase) {
    $log = Join-Path $env:TEMP ("MD-Gsm-Setup-" + $Phase + ".log")
    if (Test-Path -LiteralPath $log) { Remove-Item -LiteralPath $log -Force }
    $arguments = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /DIR="' +
        $installDirectory + '" /LOG="' + $log + '"'
    $process = Start-Process -FilePath $resolvedInstaller -ArgumentList $arguments -Wait -PassThru
    if ($null -eq $process -or $process.ExitCode -ne 0) {
        $tail = if (Test-Path -LiteralPath $log) {
            (Get-Content -LiteralPath $log -Tail 80) -join [Environment]::NewLine
        } else {
            'Inno Setup did not create an installation log.'
        }
        $code = if ($null -eq $process) { 'no-process-result' } else { [string]$process.ExitCode }
        $diagnostics = ''
        try {
            $diagnostics = Get-ServiceFailureDiagnostics $Phase
        } catch {
            $diagnostics = "Could not collect service setup diagnostics: " + $_.Exception.ToString()
        }
        throw ("Installer phase '" + $Phase + "' failed with exit code " + $code + "." +
            [Environment]::NewLine + $tail +
            [Environment]::NewLine + "=== PREPARE / SERVICE SETUP DIAGNOSTICS ===" +
            [Environment]::NewLine + $diagnostics)
    }
    if (-not (Test-Path -LiteralPath $log -PathType Leaf)) {
        throw "Installer phase '$Phase' returned success without an Inno Setup log."
    }
    Write-Host ("PASS: installer phase '" + $Phase + "' completed with exit code " + $process.ExitCode)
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

function Assert-ServiceReady([string] $Phase) {
    $service = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
    if ($null -eq $service -or $service.State -ne 'Running') {
        $diagnostics = Get-ServiceFailureDiagnostics $Phase
        Write-Host ("SERVICE FAILURE DIAGNOSTICS after phase '$Phase':" + [Environment]::NewLine + $diagnostics)
        throw "MDGsmApi is not running after phase '$Phase'. See service state, exit codes, SCM/.NET events, and installer log above."
    }
    if ($service.StartName -ne 'NT AUTHORITY\LocalService') {
        $diagnostics = Get-ServiceFailureDiagnostics $Phase
        Write-Host ("SERVICE IDENTITY DIAGNOSTICS after phase '$Phase':" + [Environment]::NewLine + $diagnostics)
        throw "MDGsmApi is not running as LocalService after phase '$Phase'."
    }

    try {
        $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
        if (-not (Test-Path -LiteralPath $networkConfigPath -PathType Leaf)) {
            throw 'The machine-local HTTPS network configuration is missing.'
        }
        $networkConfig = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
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
            ([string]$network.RootCaThumbprint -replace '[^0-9A-Fa-f]', '').Length -ne 40 -or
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

        $firewallRule = Get-NetFirewallRule -Name 'MDGsmApiHttps5081' -ErrorAction SilentlyContinue
        if ([bool]$network.RemoteAccessEnabled) {
            if ($null -eq $firewallRule -or $firewallRule.Enabled -ne 'True' -or
                $network.BindAddress -in @('127.0.0.1', '::1') -or
                [string]::IsNullOrWhiteSpace([string]$network.NetworkCidr)) {
                throw 'Remote HTTPS is enabled without an exact private-interface and CIDR-scoped firewall rule.'
            }
            $addressFilter = @(Get-NetFirewallAddressFilter -AssociatedNetFirewallRule $firewallRule)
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
            $interfaceFilter = Get-NetFirewallInterfaceFilter -AssociatedNetFirewallRule $firewallRule
            if (-not (@($interfaceFilter.InterfaceAlias) -contains [string]$network.InterfaceAlias)) {
                throw 'The HTTPS firewall rule is not restricted to the detected Windows network interface.'
            }
            $portFilter = Get-NetFirewallPortFilter -AssociatedNetFirewallRule $firewallRule
            if ([int]$portFilter.LocalPort -ne 5081 -or $portFilter.Protocol -ne 'TCP') {
                throw 'The HTTPS firewall rule is not limited to TCP 5081.'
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
    foreach ($required in @($psql, $statePath, $adminSecretPath, $connectionFile, $o46DbaTool)) {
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
        [string]$state.PostgreSqlSystemIdentifier -notmatch '^\d{10,20}$') {
        throw "The central PostgreSQL state does not record the approved ready identity and immutable cluster system identifier after '$Phase'."
    }
    # Hash the protected connection blob itself; never hash the uninitialized local variable.
    $connectionHash = (Get-FileHash -LiteralPath $connectionFile -Algorithm SHA256).Hash
    if ($null -eq $script:initialRuntimeConnectionHash) {
        $script:initialRuntimeConnectionHash = $connectionHash
    } elseif ($connectionHash -ne $script:initialRuntimeConnectionHash) {
        throw "The protected API database credential changed during '$Phase'; Repair/Reinstall must preserve it."
    }

    $adminBundle = (Unprotect-TestSecret $adminSecretPath) | ConvertFrom-Json
    $connectionString = Unprotect-TestSecret $connectionFile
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
        $migrationHistory = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT count(*) FROM pg_tables WHERE schemaname='public' AND tablename='mdgsm_migration_history';"
        if ($LASTEXITCODE -ne 0 -or "$migrationHistory".Trim() -ne '0') {
            throw 'Installer unexpectedly applied application schema migrations.'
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
        $adminPassword = $null
        $connectionString = $null
        $adminBundle = $null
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
    Write-Host ("PASS: PostgreSQL 18.7 identity, dedicated service SID, exact data-root/data-directory DACLs, loopback-only listener, API LOGIN/membership, protected secret preservation, read-only catalog export and no schema migrations verified after '$Phase'.")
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
    try {
        $config = $originalConfig | ConvertFrom-Json
        $config.Network.CertificateThumbprint = $Thumbprint
        [System.IO.File]::WriteAllText($temporaryConfig, ($config | ConvertTo-Json -Depth 8), [System.Text.UTF8Encoding]::new($false))
        Move-Item -LiteralPath $temporaryConfig -Destination $networkConfigPath -Force

        $apiExe = Join-Path $env:ProgramFiles 'MD-Gsm\Api\MDGsm.Api.exe'
        $process = Start-Process -FilePath $apiExe -PassThru -RedirectStandardOutput $log -RedirectStandardError ($log + '.err')
        if (-not $process.WaitForExit(12000)) {
            Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
            throw "The API accepted $Label and continued starting instead of rejecting its TLS certificate configuration."
        }

        $combinedOutput = ''
        if (Test-Path -LiteralPath $log) { $combinedOutput += Get-Content -LiteralPath $log -Raw }
        if (Test-Path -LiteralPath ($log + '.err')) { $combinedOutput += Get-Content -LiteralPath ($log + '.err') -Raw }
        if ($process.ExitCode -eq 0 -or $combinedOutput -notlike ('*' + $ExpectedText + '*')) {
            throw ("API TLS certificate loader did not fail closed for " + $Label + ". ExitCode=" + $process.ExitCode + "; output=" + $combinedOutput)
        }
        Write-Host ("PASS: API startup rejected " + $Label + " before opening its HTTPS listener.")
    } finally {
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

    Stop-Service -Name $serviceName -Force
    $deadline = (Get-Date).AddSeconds(30)
    do {
        Start-Sleep -Milliseconds 500
        $service = Get-Service -Name $serviceName
    } while ($service.Status -ne 'Stopped' -and (Get-Date) -lt $deadline)
    if ($service.Status -ne 'Stopped') {
        throw 'Could not stop the API before the production no-network-config test.'
    }

    try {
        Move-Item -LiteralPath $networkConfigPath -Destination $hiddenConfigPath -Force
        $env:ASPNETCORE_ENVIRONMENT = 'Production'
        $env:DOTNET_ENVIRONMENT = 'Production'
        $process = Start-Process -FilePath $apiExe -PassThru -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
        if (-not $process.WaitForExit(12000)) {
            Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
            throw 'The Production API continued running when its HTTPS network configuration was absent.'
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
        Write-Host 'PASS: Production API refuses to start without machine-local HTTPS configuration; no HTTP or HTTPS listener remains.'
    } finally {
        if (Test-Path -LiteralPath $hiddenConfigPath) {
            Move-Item -LiteralPath $hiddenConfigPath -Destination $networkConfigPath -Force
        }
        if ($null -eq $oldEnvironment) { Remove-Item Env:ASPNETCORE_ENVIRONMENT -ErrorAction SilentlyContinue }
        else { $env:ASPNETCORE_ENVIRONMENT = $oldEnvironment }
        if ($null -eq $oldDotnetEnvironment) { Remove-Item Env:DOTNET_ENVIRONMENT -ErrorAction SilentlyContinue }
        else { $env:DOTNET_ENVIRONMENT = $oldDotnetEnvironment }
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
        throw ("Network provisioner failed during " + $Label + " (exit " + $exitCode + ")." +
            [Environment]::NewLine + ($output -join [Environment]::NewLine))
    }
    Write-Host ("PASS: automatic network provisioner completed during " + $Label + ".")
}

function Invoke-PublicNetworkFallbackTest {
    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $before = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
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

        $fallback = (Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json).Network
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

    $restored = (Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json).Network
    if (-not [bool]$restored.RemoteAccessEnabled -or
        $restored.BindAddress -ne [string]$before.Network.BindAddress -or
        $restored.NetworkCidr -ne [string]$before.Network.NetworkCidr -or
        -not (Test-Path -LiteralPath (Join-Path $env:PUBLIC 'Documents\MD-Gsm-Client-Connection.mdgsm.json'))) {
        throw 'The installer did not restore the original scoped HTTPS configuration after returning to a Private network.'
    }
    Assert-ServiceReady 'private-profile-recovery'
}
function Invoke-ClientOnlyInstallerTest {
    $apiServiceBefore = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
    $postgresServiceBefore = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
    if ($null -eq $apiServiceBefore -or $apiServiceBefore.State -ne 'Running' -or
        $null -eq $postgresServiceBefore -or $postgresServiceBefore.Status -ne 'Running') {
        throw 'The central API and PostgreSQL must be running before the client-only installation test.'
    }

    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $network = (Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json).Network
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

function Invoke-LegacyStateResumeRegression {
    Write-Host '== Regression: recover initdb-complete PostgreSQL from legacy State without the identifier property =='
    $provisioningRoot = Join-Path $env:ProgramData 'MD-Gsm\Provisioning'
    $dataDirectory = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18') 'data'
    $statePath = Join-Path (Join-Path $provisioningRoot 'PostgreSQL') 'cluster-state.json'
    $archivePath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\artifacts\dependencies\postgresql-18.7-2-windows-x64-binaries.zip'))
    $provisionerPath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\installer\Provision-MDGsmCentralDatabase.ps1'))
    $sourceSqlDirectory = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\database\provisioning'))
    $interruptedSqlDirectory = Join-Path $env:TEMP ('MDGsm-Interrupted-SQL-' + [Guid]::NewGuid().ToString('N'))
    if ((Test-Path -LiteralPath $provisioningRoot) -or (Test-Path -LiteralPath $dataDirectory) -or
        (Test-Path -LiteralPath (Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18'))) {
        throw 'Legacy-state resume regression requires a clean disposable Windows runner.'
    }
    foreach ($requiredPath in @($archivePath, $provisionerPath, (Join-Path $sourceSqlDirectory '0000-create-database.sql'))) {
        if (-not (Test-Path -LiteralPath $requiredPath -PathType Leaf)) { throw ('A required regression input is missing: ' + $requiredPath) }
    }
    New-Item -ItemType Directory -Path $interruptedSqlDirectory -Force | Out-Null
    Copy-Item -Path (Join-Path $sourceSqlDirectory '*') -Destination $interruptedSqlDirectory -Force
    Remove-Item -LiteralPath (Join-Path $interruptedSqlDirectory '0000-create-database.sql') -Force
    try {
        # The missing CREATE DATABASE template interrupts provisioning only after
        # EDB extraction, service creation and successful initdb.
        $interruptedArguments = @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$provisionerPath,
            '-InstallDirectory',$installDirectory,'-PostgreSqlArchivePath',$archivePath,'-ProvisioningSqlDirectory',$interruptedSqlDirectory)
        $interruptedOutput = & $powerShell51 @interruptedArguments 2>&1
        $interruptedExitCode = $LASTEXITCODE
        if ($interruptedExitCode -eq 0) { throw 'The interrupted provisioning fixture unexpectedly completed without its required SQL template.' }
        $interruptedDiagnostic = @($interruptedOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
        if ($interruptedDiagnostic -notmatch '(?i)0000-create-database\.sql') {
            throw ('Provisioning stopped for an unexpected reason before the intended post-initdb interruption: ' + $interruptedDiagnostic)
        }
        if (-not (Test-Path -LiteralPath $statePath -PathType Leaf) -or
            -not (Test-Path -LiteralPath (Join-Path $dataDirectory 'PG_VERSION') -PathType Leaf)) {
            throw 'The interruption did not leave the expected state file and initialized PostgreSQL data directory.'
        }
        $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        if ($state.Status -ne 'provisioning' -or [string]::IsNullOrWhiteSpace([string]$state.PostgreSqlSystemIdentifier)) {
            throw 'The interruption fixture must leave a provisioning State with the first-run system identifier recorded.'
        }
        $systemIdentifierBefore = Get-TestPostgreSqlSystemIdentifier $dataDirectory
        if ([string]$state.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore) {
            throw 'The saved State identifier does not match pg_controldata before legacy-state recovery.'
        }
        # Recreate the historical JSON shape: property absent, not merely null.
        $legacyState = [ordered]@{}
        foreach ($property in $state.PSObject.Properties) {
            if ($property.Name -cne 'PostgreSqlSystemIdentifier' -and
                $property.Name -cne 'RuntimeIdentityVerifiedAtUtc') {
                $legacyState[$property.Name] = $property.Value
            }
        }
        [System.IO.File]::WriteAllText($statePath, ($legacyState | ConvertTo-Json -Depth 6), [System.Text.UTF8Encoding]::new($false))
        $legacyRoundTrip = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        if ($null -ne $legacyRoundTrip.PSObject.Properties['PostgreSqlSystemIdentifier'] -or
            $null -ne $legacyRoundTrip.PSObject.Properties['RuntimeIdentityVerifiedAtUtc']) {
            throw 'The regression fixture still contains a field added after the legacy State shape was created.'
        }
        $resumeArguments = @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$provisionerPath,
            '-InstallDirectory',$installDirectory,'-PostgreSqlArchivePath',$archivePath,'-ProvisioningSqlDirectory',$sourceSqlDirectory)
        $resumeOutput = & $powerShell51 @resumeArguments 2>&1
        $resumeExitCode = $LASTEXITCODE
        if ($resumeExitCode -ne 0) {
            throw ('Provisioner could not resume a valid initdb-complete legacy State: ' +
                (@($resumeOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine))
        }
        $resumedState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        $systemIdentifierAfter = Get-TestPostgreSqlSystemIdentifier $dataDirectory
        if ($resumedState.Status -ne 'ready' -or [string]$resumedState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore -or
            [string]::IsNullOrWhiteSpace([string]$resumedState.RuntimeIdentityVerifiedAtUtc) -or
            $systemIdentifierAfter -cne $systemIdentifierBefore) {
            throw 'Legacy State resume did not preserve and persist the exact original on-disk PostgreSQL cluster identity.'
        }
        if (-not (Test-Path -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi') -PathType Leaf)) {
            throw 'Legacy State resume did not complete the protected API database connection credential.'
        }
        Write-Host ('PASS: legacy State missing PostgreSqlSystemIdentifier resumed the existing cluster; pg_controldata ID remained ' + $systemIdentifierBefore + '; initdb was not rerun.')
    }
    finally { Remove-Item -LiteralPath $interruptedSqlDirectory -Recurse -Force -ErrorAction SilentlyContinue }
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
    if ($beforeState.Status -ne 'ready' -or [string]$beforeState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore) {
        throw 'Database-phase failure precondition is not a complete, identity-bound PostgreSQL cluster.'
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
        $systemIdentifierAfter -cne $systemIdentifierBefore -or $connectionHashAfter -cne $connectionHashBefore) {
        throw 'Database-phase rollback did not preserve the PostgreSQL service, cluster identity, ready State and protected API credential for retry.'
    }
    Write-Host 'PASS: injected Database phase failure returned nonzero, copied no Desktop/API/uninstaller files, left no API service, and preserved the ready PostgreSQL cluster and secret for retry.'
}

Invoke-LegacyStateResumeRegression
Invoke-DatabasePhaseFailureRegression
Write-Host '== Initial system-wide installation / retry after controlled Database failure =='
Invoke-SystemInstaller 'initial-install'

if (-not (Test-Path -LiteralPath (Join-Path $installDirectory 'MDGsm.Desktop.exe') -PathType Leaf)) {
    throw 'Desktop executable is not under Program Files\MD-Gsm.'
}
if (-not (Test-Path -LiteralPath (Join-Path $installDirectory 'Api\MDGsm.Api.exe') -PathType Leaf)) {
    throw 'API executable is not under Program Files\MD-Gsm\Api.'
}
Assert-KeyProvisionedMarker 'initial-install'

# The setup identity must not read the file. The installer itself verifies the
# exact file and directory DACLs before starting the service; service startup
# validates successful DPAPI unprotection under NT SERVICE\MDGsmApi.
Assert-ServiceReady 'initial-install'
Assert-DatabaseProvisioning 'initial-install'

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

$wrongHostOutput = & $windowsPowerShell -NoProfile -ExecutionPolicy Bypass -File $o46DbaTool -OperatorConfirmsDesignatedCentralHost -ExpectedSystemIdentifier '0000000000' -TypedHostConfirmation $o46Confirmation -Confirm:$false 2>&1
if ($LASTEXITCODE -eq 0) {
    throw 'The O-46 DBA initializer accepted an unexpected PostgreSQL system identifier.'
}
$wrongConfirmationOutput = & $windowsPowerShell -NoProfile -ExecutionPolicy Bypass -File $o46DbaTool -OperatorConfirmsDesignatedCentralHost -ExpectedSystemIdentifier ([string]$initialClusterState.PostgreSqlSystemIdentifier) -TypedHostConfirmation 'WRONG HOST CONFIRMATION PHRASE' -Confirm:$false 2>&1
if ($LASTEXITCODE -eq 0) {
    throw 'The O-46 DBA initializer accepted an incorrect typed target-host confirmation.'
}

$o46DbaOutput = & $windowsPowerShell -NoProfile -ExecutionPolicy Bypass -File $o46DbaTool -OperatorConfirmsDesignatedCentralHost -ExpectedSystemIdentifier ([string]$initialClusterState.PostgreSqlSystemIdentifier) -TypedHostConfirmation $o46Confirmation -Confirm:$false 2>&1
$o46DbaExitCode = $LASTEXITCODE
if ($o46DbaExitCode -ne 0 -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'O46_STATE=EXACT') -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'O46_CHANGE=APPLIED_BY_EXPLICIT_LOCAL_DBA_OPERATION') -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'MIGRATIONS_0010_0017=NOT_APPLIED')) {
    $safeO46Diagnostics = @($o46DbaOutput | ForEach-Object {
        if ($_ -is [System.Management.Automation.ErrorRecord]) {
            $safeMessage = [string]$_.Exception.Message
            $sqlStateMatch = [regex]::Match(
                $safeMessage,
                '(?im)(?:SQL\s*STATE|SQLSTATE)\s*[:=]?\s*([0-9A-Z]{5})|^\s*(?:ERROR|FATAL|PANIC):\s*([0-9A-Z]{5})\b')
            $sqlState = if ($sqlStateMatch.Success) {
                if ($sqlStateMatch.Groups[1].Success) { $sqlStateMatch.Groups[1].Value.ToUpperInvariant() }
                else { $sqlStateMatch.Groups[2].Value.ToUpperInvariant() }
            } else { 'UNAVAILABLE' }
            $categoryMatch = [regex]::Match($safeMessage, '(?i)category=([A-Z_]+)')
            $category = if ($categoryMatch.Success) { $categoryMatch.Groups[1].Value } else { 'UNCLASSIFIED' }
            $stageMatch = [regex]::Match($safeMessage, '(?i)O46_STAGE=([A-Z0-9_]{1,64})')
            $stage = if ($stageMatch.Success) { $stageMatch.Groups[1].Value.ToUpperInvariant() } else { 'UNAVAILABLE' }
            'CHILD_ERROR_RECORD=' + $_.Exception.GetType().Name +
                ';FQID=' + [string]$_.FullyQualifiedErrorId +
                ';STAGE=' + $stage + ';SQLSTATE=' + $sqlState + ';CATEGORY=' + $category
        }
        elseif ($_ -is [string] -and $_ -match '^(O46_STATE=|O46_STAGE=|POSTGRESQL_SYSTEM_IDENTIFIER=|O46_CHANGE=|MIGRATIONS_0010_0017=|ROUTINES=|PRODUCT_RUNTIME=|O46_ERROR_TYPE=|O46_SQLSTATE=|O46_ERROR_CATEGORY=|O46_STDERR_LINES=|O46_STDERR_SHA256=|NOTE=)') {
            [string]$_
        }
        elseif ($null -ne $_) {
            'CHILD_OUTPUT_TYPE=' + $_.GetType().FullName
        }
    })
    throw ('The explicit O-46 local DBA operation failed or returned an unexpected result in the disposable PostgreSQL cluster. ExitCode=' +
        [string]$o46DbaExitCode + '; OutputCount=' + [string]@($o46DbaOutput).Count +
        '; SafeDiagnostics=' + ($safeO46Diagnostics -join ' | '))
}
Write-Host 'PASS: explicit O-46 DBA operation created only the two NOLOGIN roles, schema, USAGE and SET-only API membership in disposable PostgreSQL.'
Assert-DatabaseProvisioning 'after-o46-local-dba-operation'

$o46RepeatOutput = & $windowsPowerShell -NoProfile -ExecutionPolicy Bypass -File $o46DbaTool -OperatorConfirmsDesignatedCentralHost -ExpectedSystemIdentifier ([string]$initialClusterState.PostgreSqlSystemIdentifier) -TypedHostConfirmation $o46Confirmation -Confirm:$false 2>&1
if ($LASTEXITCODE -ne 0 -or -not (($o46RepeatOutput -join [Environment]::NewLine) -match 'O46_CHANGE=NO_OP_ALREADY_EXACT')) {
    throw 'The O-46 DBA initializer is not idempotent for an already-exact state.'
}
Write-Host 'PASS: repeated O-46 DBA invocation performed no role, schema or ACL mutation.'

Write-Host '== Exercise the explicit O-46 protected Journal directory preparer on a disposable InstallationId =='
if (-not (Test-Path -LiteralPath $o46JournalDirectoryTool -PathType Leaf)) {
    throw 'The packaged O-46 Journal directory preparer is missing from the installed application directory.'
}
$journalTestInstallationId = [Guid]::NewGuid()
$journalTestRoot = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\IdentityAccess\O46\Journal') $journalTestInstallationId.ToString('N')
$journalConfirmation = 'CREATE O46 JOURNAL DIRECTORY ON ' + $env:COMPUTERNAME +
    ' FOR ' + $journalTestInstallationId.ToString('D')
try {
    $wrongJournalArgs = @(
        '-NoProfile','-ExecutionPolicy','Bypass','-File',$o46JournalDirectoryTool,
        '-InstallationId',$journalTestInstallationId.ToString('D'),
        '-OperatorConfirmsDesignatedHost',
        '-TypedHostConfirmation','WRONG JOURNAL HOST CONFIRMATION','-Confirm:$false'
    )
    $wrongJournalOutput = & $windowsPowerShell @wrongJournalArgs 2>&1
    if ($LASTEXITCODE -eq 0 -or (Test-Path -LiteralPath $journalTestRoot)) {
        throw 'The O-46 Journal directory preparer accepted an incorrect host confirmation or created a directory before confirmation.'
    }

    $journalArgs = @(
        '-NoProfile','-ExecutionPolicy','Bypass','-File',$o46JournalDirectoryTool,
        '-InstallationId',$journalTestInstallationId.ToString('D'),
        '-OperatorConfirmsDesignatedHost',
        '-TypedHostConfirmation',$journalConfirmation,'-Confirm:$false'
    )
    $journalDirectoryOutput = & $windowsPowerShell @journalArgs 2>&1
    $journalDirectoryExit = $LASTEXITCODE
    if ($journalDirectoryExit -ne 0 -or
        -not (($journalDirectoryOutput -join [Environment]::NewLine) -match 'O46_JOURNAL_DIRECTORY=CREATED_AND_VERIFIED') -or
        -not (Test-Path -LiteralPath (Join-Path $journalTestRoot 'committed') -PathType Container) -or
        -not (Test-Path -LiteralPath (Join-Path $journalTestRoot 'prepared') -PathType Container)) {
        $safeJournalOutput = @($journalDirectoryOutput | ForEach-Object {
            if ($_ -is [System.Management.Automation.ErrorRecord]) {
                'CHILD_ERROR_TYPE=' + $_.Exception.GetType().Name
            }
            elseif ($_ -is [string] -and $_ -match '^(O46_JOURNAL_DIRECTORY=|O46_INSTALLATION_ID=|O46_SERVICE_SID=|O46_CNG_KEYS=|O46_TPM_NV=|O46_RUNTIME=|O46_JOURNAL_ERROR_TYPE=|O46_JOURNAL_ERROR_MESSAGE=)') {
                [string]$_
            }
        })
        throw ('The O-46 Journal directory preparer failed in disposable Windows CI. ExitCode=' +
            [string]$journalDirectoryExit + '; SafeDiagnostics=' + ($safeJournalOutput -join ' | '))
    }

    $repeatJournalOutput = & $windowsPowerShell @journalArgs 2>&1
    if ($LASTEXITCODE -ne 0 -or
        -not (($repeatJournalOutput -join [Environment]::NewLine) -match 'O46_JOURNAL_DIRECTORY=ALREADY_EXACT')) {
        throw 'The O-46 Journal directory preparer did not verify an already-exact directory without repair.'
    }

    Write-Host 'PASS: explicit O-46 Journal directory preparer enforced typed confirmation, exact Service/SYSTEM DACL, inherited committed/prepared ACLs and idempotent read-only revalidation.'
}
finally {
    if (Test-Path -LiteralPath $journalTestRoot -PathType Container) {
        $adminSidForCleanup = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        & takeown.exe /F $journalTestRoot /R /D Y | Out-Null
        & icacls.exe $journalTestRoot /grant ("*{0}:(OI)(CI)F" -f $adminSidForCleanup) /T /C | Out-Null
        Remove-Item -LiteralPath $journalTestRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host '== Verify Production refuses to start without HTTPS network configuration ==' 
Assert-ProductionRequiresHttpsConfiguration

$centralDesktopSettings = Get-Content -LiteralPath (Join-Path $installDirectory 'appsettings.json') -Raw | ConvertFrom-Json
$initialNetwork = (Get-Content -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json') -Raw | ConvertFrom-Json).Network
if ($centralDesktopSettings.Api.BaseUrl -ne [string]$initialNetwork.ApiBaseUrl -or
    $centralDesktopSettings.Api.BaseUrl -notlike 'https://*:5081/*') {
    throw 'The central Desktop shell did not receive the exact verified HTTPS API endpoint.'
}
Write-Host 'PASS: central Desktop shell and API service use the same verified HTTPS endpoint.'

Write-Host '== Verify automatic client discovery, CA trust and client-only installation =='
Invoke-ClientOnlyInstallerTest
Assert-ServiceReady 'after-client-install'
Write-Host '== Prove Public-profile fail-closed behavior and Private-profile recovery =='
Invoke-PublicNetworkFallbackTest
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
Invoke-SystemInstaller 'repair'
Assert-ServiceReady 'repair'
Assert-KeyProvisionedMarker 'repair'
Assert-DatabaseProvisioning 'repair'

Write-Host '== Uninstall and verify key-directory preservation =='
Invoke-SystemUninstaller 'first-uninstall'
Assert-KeyProvisionedMarker 'first-uninstall'
$pgServiceAfterUninstall = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
$connectionFileAfterUninstall = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
if ($null -eq $pgServiceAfterUninstall -or $pgServiceAfterUninstall.Status -ne 'Running' -or
    -not (Test-Path -LiteralPath $connectionFileAfterUninstall -PathType Leaf) -or
    (Get-FileHash -LiteralPath $connectionFileAfterUninstall -Algorithm SHA256).Hash -ne $script:initialRuntimeConnectionHash) {
    throw 'API uninstall removed or changed the central PostgreSQL cluster or protected runtime credential.'
}

Write-Host '== Reinstall after uninstall to prove the existing DPAPI key was preserved =='
# If the key file was deleted, Install-MDGsmApiService.ps1 sees the existing
# directory and fails closed instead of silently provisioning a replacement.
Invoke-SystemInstaller 'post-uninstall-reinstall'
Assert-ServiceReady 'post-uninstall-reinstall'
Assert-KeyProvisionedMarker 'post-uninstall-reinstall'
Assert-DatabaseProvisioning 'post-uninstall-reinstall'
$setupLogAfterReinstall = Join-Path $env:TEMP 'MD-Gsm-ApiServiceSetup.log'
if (-not (Test-Path -LiteralPath $setupLogAfterReinstall -PathType Leaf) -or
    -not (Get-Content -LiteralPath $setupLogAfterReinstall -Raw).Contains('Existing DPAPI key-provisioned marker found; one-time provisioning skipped.')) {
    throw 'Reinstall did not prove that the existing ProgramData key was reused without provisioning.'
}

Write-Host '== Final cleanup of the disposable Windows runner =='
Invoke-SystemUninstaller 'final-cleanup'
foreach ($originalProfile in $script:originalNetworkCategories) {
    Set-NetConnectionProfile -InterfaceIndex $originalProfile.InterfaceIndex -NetworkCategory $originalProfile.NetworkCategory -ErrorAction SilentlyContinue
}
Write-Host 'PASS: Program Files install, service-token owner/DACL/DPAPI validation, scoped HTTPS and certificate trust, concurrent clients, HTTP downgrade rejection, no PostgreSQL network exposure, Running and Stopped rollback restoration, repair, uninstall marker preservation, and post-uninstall reinstall without reprovisioning.'
 -or
            $line -match '^ROUTINES=(NOT_CREATED|CREATED)
Write-Host 'PASS: repeated O-46 DBA invocation performed no role, schema or ACL mutation.'

Write-Host '== Exercise the explicit O-46 protected Journal directory preparer on a disposable InstallationId =='
if (-not (Test-Path -LiteralPath $o46JournalDirectoryTool -PathType Leaf)) {
    throw 'The packaged O-46 Journal directory preparer is missing from the installed application directory.'
}
$journalTestInstallationId = [Guid]::NewGuid()
$journalTestRoot = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\IdentityAccess\O46\Journal') $journalTestInstallationId.ToString('N')
$journalConfirmation = 'CREATE O46 JOURNAL DIRECTORY ON ' + $env:COMPUTERNAME +
    ' FOR ' + $journalTestInstallationId.ToString('D')
try {
    $wrongJournalArgs = @(
        '-NoProfile','-ExecutionPolicy','Bypass','-File',$o46JournalDirectoryTool,
        '-InstallationId',$journalTestInstallationId.ToString('D'),
        '-OperatorConfirmsDesignatedHost',
        '-TypedHostConfirmation','WRONG JOURNAL HOST CONFIRMATION','-Confirm:$false'
    )
    $wrongJournalOutput = & $windowsPowerShell @wrongJournalArgs 2>&1
    if ($LASTEXITCODE -eq 0 -or (Test-Path -LiteralPath $journalTestRoot)) {
        throw 'The O-46 Journal directory preparer accepted an incorrect host confirmation or created a directory before confirmation.'
    }

    $journalArgs = @(
        '-NoProfile','-ExecutionPolicy','Bypass','-File',$o46JournalDirectoryTool,
        '-InstallationId',$journalTestInstallationId.ToString('D'),
        '-OperatorConfirmsDesignatedHost',
        '-TypedHostConfirmation',$journalConfirmation,'-Confirm:$false'
    )
    $journalDirectoryOutput = & $windowsPowerShell @journalArgs 2>&1
    $journalDirectoryExit = $LASTEXITCODE
    if ($journalDirectoryExit -ne 0 -or
        -not (($journalDirectoryOutput -join [Environment]::NewLine) -match 'O46_JOURNAL_DIRECTORY=CREATED_AND_VERIFIED') -or
        -not (Test-Path -LiteralPath (Join-Path $journalTestRoot 'committed') -PathType Container) -or
        -not (Test-Path -LiteralPath (Join-Path $journalTestRoot 'prepared') -PathType Container)) {
        $safeJournalOutput = @($journalDirectoryOutput | ForEach-Object {
            if ($_ -is [System.Management.Automation.ErrorRecord]) {
                'CHILD_ERROR_TYPE=' + $_.Exception.GetType().Name
            }
            elseif ($_ -is [string] -and $_ -match '^(O46_JOURNAL_DIRECTORY=|O46_INSTALLATION_ID=|O46_SERVICE_SID=|O46_CNG_KEYS=|O46_TPM_NV=|O46_RUNTIME=|O46_JOURNAL_ERROR_TYPE=|O46_JOURNAL_ERROR_MESSAGE=)') {
                [string]$_
            }
        })
        throw ('The O-46 Journal directory preparer failed in disposable Windows CI. ExitCode=' +
            [string]$journalDirectoryExit + '; SafeDiagnostics=' + ($safeJournalOutput -join ' | '))
    }

    $repeatJournalOutput = & $windowsPowerShell @journalArgs 2>&1
    if ($LASTEXITCODE -ne 0 -or
        -not (($repeatJournalOutput -join [Environment]::NewLine) -match 'O46_JOURNAL_DIRECTORY=ALREADY_EXACT')) {
        throw 'The O-46 Journal directory preparer did not verify an already-exact directory without repair.'
    }

    Write-Host 'PASS: explicit O-46 Journal directory preparer enforced typed confirmation, exact Service/SYSTEM DACL, inherited committed/prepared ACLs and idempotent read-only revalidation.'
}
finally {
    if (Test-Path -LiteralPath $journalTestRoot -PathType Container) {
        $adminSidForCleanup = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        & takeown.exe /F $journalTestRoot /R /D Y | Out-Null
        & icacls.exe $journalTestRoot /grant ("*{0}:(OI)(CI)F" -f $adminSidForCleanup) /T /C | Out-Null
        Remove-Item -LiteralPath $journalTestRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host '== Verify Production refuses to start without HTTPS network configuration ==' 
Assert-ProductionRequiresHttpsConfiguration

$centralDesktopSettings = Get-Content -LiteralPath (Join-Path $installDirectory 'appsettings.json') -Raw | ConvertFrom-Json
$initialNetwork = (Get-Content -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json') -Raw | ConvertFrom-Json).Network
if ($centralDesktopSettings.Api.BaseUrl -ne [string]$initialNetwork.ApiBaseUrl -or
    $centralDesktopSettings.Api.BaseUrl -notlike 'https://*:5081/*') {
    throw 'The central Desktop shell did not receive the exact verified HTTPS API endpoint.'
}
Write-Host 'PASS: central Desktop shell and API service use the same verified HTTPS endpoint.'

Write-Host '== Verify automatic client discovery, CA trust and client-only installation =='
Invoke-ClientOnlyInstallerTest
Assert-ServiceReady 'after-client-install'
Write-Host '== Prove Public-profile fail-closed behavior and Private-profile recovery =='
Invoke-PublicNetworkFallbackTest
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
Invoke-SystemInstaller 'repair'
Assert-ServiceReady 'repair'
Assert-KeyProvisionedMarker 'repair'
Assert-DatabaseProvisioning 'repair'

Write-Host '== Uninstall and verify key-directory preservation =='
Invoke-SystemUninstaller 'first-uninstall'
Assert-KeyProvisionedMarker 'first-uninstall'
$pgServiceAfterUninstall = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
$connectionFileAfterUninstall = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
if ($null -eq $pgServiceAfterUninstall -or $pgServiceAfterUninstall.Status -ne 'Running' -or
    -not (Test-Path -LiteralPath $connectionFileAfterUninstall -PathType Leaf) -or
    (Get-FileHash -LiteralPath $connectionFileAfterUninstall -Algorithm SHA256).Hash -ne $script:initialRuntimeConnectionHash) {
    throw 'API uninstall removed or changed the central PostgreSQL cluster or protected runtime credential.'
}

Write-Host '== Reinstall after uninstall to prove the existing DPAPI key was preserved =='
# If the key file was deleted, Install-MDGsmApiService.ps1 sees the existing
# directory and fails closed instead of silently provisioning a replacement.
Invoke-SystemInstaller 'post-uninstall-reinstall'
Assert-ServiceReady 'post-uninstall-reinstall'
Assert-KeyProvisionedMarker 'post-uninstall-reinstall'
Assert-DatabaseProvisioning 'post-uninstall-reinstall'
$setupLogAfterReinstall = Join-Path $env:TEMP 'MD-Gsm-ApiServiceSetup.log'
if (-not (Test-Path -LiteralPath $setupLogAfterReinstall -PathType Leaf) -or
    -not (Get-Content -LiteralPath $setupLogAfterReinstall -Raw).Contains('Existing DPAPI key-provisioned marker found; one-time provisioning skipped.')) {
    throw 'Reinstall did not prove that the existing ProgramData key was reused without provisioning.'
}

Write-Host '== Final cleanup of the disposable Windows runner =='
Invoke-SystemUninstaller 'final-cleanup'
foreach ($originalProfile in $script:originalNetworkCategories) {
    Set-NetConnectionProfile -InterfaceIndex $originalProfile.InterfaceIndex -NetworkCategory $originalProfile.NetworkCategory -ErrorAction SilentlyContinue
}
Write-Host 'PASS: Program Files install, service-token owner/DACL/DPAPI validation, scoped HTTPS and certificate trust, concurrent clients, HTTP downgrade rejection, no PostgreSQL network exposure, Running and Stopped rollback restoration, repair, uninstall marker preservation, and post-uninstall reinstall without reprovisioning.'
) { $_ }
            elseif ($_ -is [System.Management.Automation.ErrorRecord]) { 'PS51_HOST_ERROR=' + $_.Exception.GetType().Name }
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
    $provisionerPath = Join-Path $repositoryRoot 'installer\Provision-MDGsmCentralDatabase.ps1'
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

    $source = Get-Content -LiteralPath $provisionerPath -Raw
    if ($source -match '(?i)Invoke-WebRequest|get\.enterprisedb\.com|MDGsmPgSvc|ServicePassword') {
        throw 'The end-user PostgreSQL provisioner still contains an online download or product-owned Windows password account path.'
    }
    if ($source -notmatch 'PostgreSqlArchivePath' -or
        $source -notmatch 'ProvisioningSqlDirectory' -or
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
    Write-Host 'PASS: offline PostgreSQL archive SHA-256, EDB binary set, bundled SQL templates and no target-host downloader.'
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

function Invoke-SystemInstaller([string] $Phase) {
    $log = Join-Path $env:TEMP ("MD-Gsm-Setup-" + $Phase + ".log")
    if (Test-Path -LiteralPath $log) { Remove-Item -LiteralPath $log -Force }
    $arguments = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /DIR="' +
        $installDirectory + '" /LOG="' + $log + '"'
    $process = Start-Process -FilePath $resolvedInstaller -ArgumentList $arguments -Wait -PassThru
    if ($null -eq $process -or $process.ExitCode -ne 0) {
        $tail = if (Test-Path -LiteralPath $log) {
            (Get-Content -LiteralPath $log -Tail 80) -join [Environment]::NewLine
        } else {
            'Inno Setup did not create an installation log.'
        }
        $code = if ($null -eq $process) { 'no-process-result' } else { [string]$process.ExitCode }
        $diagnostics = ''
        try {
            $diagnostics = Get-ServiceFailureDiagnostics $Phase
        } catch {
            $diagnostics = "Could not collect service setup diagnostics: " + $_.Exception.ToString()
        }
        throw ("Installer phase '" + $Phase + "' failed with exit code " + $code + "." +
            [Environment]::NewLine + $tail +
            [Environment]::NewLine + "=== PREPARE / SERVICE SETUP DIAGNOSTICS ===" +
            [Environment]::NewLine + $diagnostics)
    }
    if (-not (Test-Path -LiteralPath $log -PathType Leaf)) {
        throw "Installer phase '$Phase' returned success without an Inno Setup log."
    }
    Write-Host ("PASS: installer phase '" + $Phase + "' completed with exit code " + $process.ExitCode)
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

function Assert-ServiceReady([string] $Phase) {
    $service = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
    if ($null -eq $service -or $service.State -ne 'Running') {
        $diagnostics = Get-ServiceFailureDiagnostics $Phase
        Write-Host ("SERVICE FAILURE DIAGNOSTICS after phase '$Phase':" + [Environment]::NewLine + $diagnostics)
        throw "MDGsmApi is not running after phase '$Phase'. See service state, exit codes, SCM/.NET events, and installer log above."
    }
    if ($service.StartName -ne 'NT AUTHORITY\LocalService') {
        $diagnostics = Get-ServiceFailureDiagnostics $Phase
        Write-Host ("SERVICE IDENTITY DIAGNOSTICS after phase '$Phase':" + [Environment]::NewLine + $diagnostics)
        throw "MDGsmApi is not running as LocalService after phase '$Phase'."
    }

    try {
        $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
        if (-not (Test-Path -LiteralPath $networkConfigPath -PathType Leaf)) {
            throw 'The machine-local HTTPS network configuration is missing.'
        }
        $networkConfig = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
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
            ([string]$network.RootCaThumbprint -replace '[^0-9A-Fa-f]', '').Length -ne 40 -or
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

        $firewallRule = Get-NetFirewallRule -Name 'MDGsmApiHttps5081' -ErrorAction SilentlyContinue
        if ([bool]$network.RemoteAccessEnabled) {
            if ($null -eq $firewallRule -or $firewallRule.Enabled -ne 'True' -or
                $network.BindAddress -in @('127.0.0.1', '::1') -or
                [string]::IsNullOrWhiteSpace([string]$network.NetworkCidr)) {
                throw 'Remote HTTPS is enabled without an exact private-interface and CIDR-scoped firewall rule.'
            }
            $addressFilter = @(Get-NetFirewallAddressFilter -AssociatedNetFirewallRule $firewallRule)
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
            $interfaceFilter = Get-NetFirewallInterfaceFilter -AssociatedNetFirewallRule $firewallRule
            if (-not (@($interfaceFilter.InterfaceAlias) -contains [string]$network.InterfaceAlias)) {
                throw 'The HTTPS firewall rule is not restricted to the detected Windows network interface.'
            }
            $portFilter = Get-NetFirewallPortFilter -AssociatedNetFirewallRule $firewallRule
            if ([int]$portFilter.LocalPort -ne 5081 -or $portFilter.Protocol -ne 'TCP') {
                throw 'The HTTPS firewall rule is not limited to TCP 5081.'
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
    foreach ($required in @($psql, $statePath, $adminSecretPath, $connectionFile, $o46DbaTool)) {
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
        [string]$state.PostgreSqlSystemIdentifier -notmatch '^\d{10,20}$') {
        throw "The central PostgreSQL state does not record the approved ready identity and immutable cluster system identifier after '$Phase'."
    }
    # Hash the protected connection blob itself; never hash the uninitialized local variable.
    $connectionHash = (Get-FileHash -LiteralPath $connectionFile -Algorithm SHA256).Hash
    if ($null -eq $script:initialRuntimeConnectionHash) {
        $script:initialRuntimeConnectionHash = $connectionHash
    } elseif ($connectionHash -ne $script:initialRuntimeConnectionHash) {
        throw "The protected API database credential changed during '$Phase'; Repair/Reinstall must preserve it."
    }

    $adminBundle = (Unprotect-TestSecret $adminSecretPath) | ConvertFrom-Json
    $connectionString = Unprotect-TestSecret $connectionFile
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
        $migrationHistory = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT count(*) FROM pg_tables WHERE schemaname='public' AND tablename='mdgsm_migration_history';"
        if ($LASTEXITCODE -ne 0 -or "$migrationHistory".Trim() -ne '0') {
            throw 'Installer unexpectedly applied application schema migrations.'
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
        $adminPassword = $null
        $connectionString = $null
        $adminBundle = $null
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
    Write-Host ("PASS: PostgreSQL 18.7 identity, dedicated service SID, exact data-root/data-directory DACLs, loopback-only listener, API LOGIN/membership, protected secret preservation, read-only catalog export and no schema migrations verified after '$Phase'.")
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
    try {
        $config = $originalConfig | ConvertFrom-Json
        $config.Network.CertificateThumbprint = $Thumbprint
        [System.IO.File]::WriteAllText($temporaryConfig, ($config | ConvertTo-Json -Depth 8), [System.Text.UTF8Encoding]::new($false))
        Move-Item -LiteralPath $temporaryConfig -Destination $networkConfigPath -Force

        $apiExe = Join-Path $env:ProgramFiles 'MD-Gsm\Api\MDGsm.Api.exe'
        $process = Start-Process -FilePath $apiExe -PassThru -RedirectStandardOutput $log -RedirectStandardError ($log + '.err')
        if (-not $process.WaitForExit(12000)) {
            Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
            throw "The API accepted $Label and continued starting instead of rejecting its TLS certificate configuration."
        }

        $combinedOutput = ''
        if (Test-Path -LiteralPath $log) { $combinedOutput += Get-Content -LiteralPath $log -Raw }
        if (Test-Path -LiteralPath ($log + '.err')) { $combinedOutput += Get-Content -LiteralPath ($log + '.err') -Raw }
        if ($process.ExitCode -eq 0 -or $combinedOutput -notlike ('*' + $ExpectedText + '*')) {
            throw ("API TLS certificate loader did not fail closed for " + $Label + ". ExitCode=" + $process.ExitCode + "; output=" + $combinedOutput)
        }
        Write-Host ("PASS: API startup rejected " + $Label + " before opening its HTTPS listener.")
    } finally {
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

    Stop-Service -Name $serviceName -Force
    $deadline = (Get-Date).AddSeconds(30)
    do {
        Start-Sleep -Milliseconds 500
        $service = Get-Service -Name $serviceName
    } while ($service.Status -ne 'Stopped' -and (Get-Date) -lt $deadline)
    if ($service.Status -ne 'Stopped') {
        throw 'Could not stop the API before the production no-network-config test.'
    }

    try {
        Move-Item -LiteralPath $networkConfigPath -Destination $hiddenConfigPath -Force
        $env:ASPNETCORE_ENVIRONMENT = 'Production'
        $env:DOTNET_ENVIRONMENT = 'Production'
        $process = Start-Process -FilePath $apiExe -PassThru -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
        if (-not $process.WaitForExit(12000)) {
            Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
            throw 'The Production API continued running when its HTTPS network configuration was absent.'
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
        Write-Host 'PASS: Production API refuses to start without machine-local HTTPS configuration; no HTTP or HTTPS listener remains.'
    } finally {
        if (Test-Path -LiteralPath $hiddenConfigPath) {
            Move-Item -LiteralPath $hiddenConfigPath -Destination $networkConfigPath -Force
        }
        if ($null -eq $oldEnvironment) { Remove-Item Env:ASPNETCORE_ENVIRONMENT -ErrorAction SilentlyContinue }
        else { $env:ASPNETCORE_ENVIRONMENT = $oldEnvironment }
        if ($null -eq $oldDotnetEnvironment) { Remove-Item Env:DOTNET_ENVIRONMENT -ErrorAction SilentlyContinue }
        else { $env:DOTNET_ENVIRONMENT = $oldDotnetEnvironment }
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
        throw ("Network provisioner failed during " + $Label + " (exit " + $exitCode + ")." +
            [Environment]::NewLine + ($output -join [Environment]::NewLine))
    }
    Write-Host ("PASS: automatic network provisioner completed during " + $Label + ".")
}

function Invoke-PublicNetworkFallbackTest {
    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $before = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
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

        $fallback = (Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json).Network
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

    $restored = (Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json).Network
    if (-not [bool]$restored.RemoteAccessEnabled -or
        $restored.BindAddress -ne [string]$before.Network.BindAddress -or
        $restored.NetworkCidr -ne [string]$before.Network.NetworkCidr -or
        -not (Test-Path -LiteralPath (Join-Path $env:PUBLIC 'Documents\MD-Gsm-Client-Connection.mdgsm.json'))) {
        throw 'The installer did not restore the original scoped HTTPS configuration after returning to a Private network.'
    }
    Assert-ServiceReady 'private-profile-recovery'
}
function Invoke-ClientOnlyInstallerTest {
    $apiServiceBefore = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
    $postgresServiceBefore = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
    if ($null -eq $apiServiceBefore -or $apiServiceBefore.State -ne 'Running' -or
        $null -eq $postgresServiceBefore -or $postgresServiceBefore.Status -ne 'Running') {
        throw 'The central API and PostgreSQL must be running before the client-only installation test.'
    }

    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $network = (Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json).Network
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

function Invoke-LegacyStateResumeRegression {
    Write-Host '== Regression: recover initdb-complete PostgreSQL from legacy State without the identifier property =='
    $provisioningRoot = Join-Path $env:ProgramData 'MD-Gsm\Provisioning'
    $dataDirectory = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18') 'data'
    $statePath = Join-Path (Join-Path $provisioningRoot 'PostgreSQL') 'cluster-state.json'
    $archivePath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\artifacts\dependencies\postgresql-18.7-2-windows-x64-binaries.zip'))
    $provisionerPath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\installer\Provision-MDGsmCentralDatabase.ps1'))
    $sourceSqlDirectory = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\database\provisioning'))
    $interruptedSqlDirectory = Join-Path $env:TEMP ('MDGsm-Interrupted-SQL-' + [Guid]::NewGuid().ToString('N'))
    if ((Test-Path -LiteralPath $provisioningRoot) -or (Test-Path -LiteralPath $dataDirectory) -or
        (Test-Path -LiteralPath (Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18'))) {
        throw 'Legacy-state resume regression requires a clean disposable Windows runner.'
    }
    foreach ($requiredPath in @($archivePath, $provisionerPath, (Join-Path $sourceSqlDirectory '0000-create-database.sql'))) {
        if (-not (Test-Path -LiteralPath $requiredPath -PathType Leaf)) { throw ('A required regression input is missing: ' + $requiredPath) }
    }
    New-Item -ItemType Directory -Path $interruptedSqlDirectory -Force | Out-Null
    Copy-Item -Path (Join-Path $sourceSqlDirectory '*') -Destination $interruptedSqlDirectory -Force
    Remove-Item -LiteralPath (Join-Path $interruptedSqlDirectory '0000-create-database.sql') -Force
    try {
        # The missing CREATE DATABASE template interrupts provisioning only after
        # EDB extraction, service creation and successful initdb.
        $interruptedArguments = @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$provisionerPath,
            '-InstallDirectory',$installDirectory,'-PostgreSqlArchivePath',$archivePath,'-ProvisioningSqlDirectory',$interruptedSqlDirectory)
        $interruptedOutput = & $powerShell51 @interruptedArguments 2>&1
        $interruptedExitCode = $LASTEXITCODE
        if ($interruptedExitCode -eq 0) { throw 'The interrupted provisioning fixture unexpectedly completed without its required SQL template.' }
        $interruptedDiagnostic = @($interruptedOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
        if ($interruptedDiagnostic -notmatch '(?i)0000-create-database\.sql') {
            throw ('Provisioning stopped for an unexpected reason before the intended post-initdb interruption: ' + $interruptedDiagnostic)
        }
        if (-not (Test-Path -LiteralPath $statePath -PathType Leaf) -or
            -not (Test-Path -LiteralPath (Join-Path $dataDirectory 'PG_VERSION') -PathType Leaf)) {
            throw 'The interruption did not leave the expected state file and initialized PostgreSQL data directory.'
        }
        $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        if ($state.Status -ne 'provisioning' -or [string]::IsNullOrWhiteSpace([string]$state.PostgreSqlSystemIdentifier)) {
            throw 'The interruption fixture must leave a provisioning State with the first-run system identifier recorded.'
        }
        $systemIdentifierBefore = Get-TestPostgreSqlSystemIdentifier $dataDirectory
        if ([string]$state.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore) {
            throw 'The saved State identifier does not match pg_controldata before legacy-state recovery.'
        }
        # Recreate the historical JSON shape: property absent, not merely null.
        $legacyState = [ordered]@{}
        foreach ($property in $state.PSObject.Properties) {
            if ($property.Name -cne 'PostgreSqlSystemIdentifier' -and
                $property.Name -cne 'RuntimeIdentityVerifiedAtUtc') {
                $legacyState[$property.Name] = $property.Value
            }
        }
        [System.IO.File]::WriteAllText($statePath, ($legacyState | ConvertTo-Json -Depth 6), [System.Text.UTF8Encoding]::new($false))
        $legacyRoundTrip = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        if ($null -ne $legacyRoundTrip.PSObject.Properties['PostgreSqlSystemIdentifier'] -or
            $null -ne $legacyRoundTrip.PSObject.Properties['RuntimeIdentityVerifiedAtUtc']) {
            throw 'The regression fixture still contains a field added after the legacy State shape was created.'
        }
        $resumeArguments = @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$provisionerPath,
            '-InstallDirectory',$installDirectory,'-PostgreSqlArchivePath',$archivePath,'-ProvisioningSqlDirectory',$sourceSqlDirectory)
        $resumeOutput = & $powerShell51 @resumeArguments 2>&1
        $resumeExitCode = $LASTEXITCODE
        if ($resumeExitCode -ne 0) {
            throw ('Provisioner could not resume a valid initdb-complete legacy State: ' +
                (@($resumeOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine))
        }
        $resumedState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        $systemIdentifierAfter = Get-TestPostgreSqlSystemIdentifier $dataDirectory
        if ($resumedState.Status -ne 'ready' -or [string]$resumedState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore -or
            [string]::IsNullOrWhiteSpace([string]$resumedState.RuntimeIdentityVerifiedAtUtc) -or
            $systemIdentifierAfter -cne $systemIdentifierBefore) {
            throw 'Legacy State resume did not preserve and persist the exact original on-disk PostgreSQL cluster identity.'
        }
        if (-not (Test-Path -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi') -PathType Leaf)) {
            throw 'Legacy State resume did not complete the protected API database connection credential.'
        }
        Write-Host ('PASS: legacy State missing PostgreSqlSystemIdentifier resumed the existing cluster; pg_controldata ID remained ' + $systemIdentifierBefore + '; initdb was not rerun.')
    }
    finally { Remove-Item -LiteralPath $interruptedSqlDirectory -Recurse -Force -ErrorAction SilentlyContinue }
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
    if ($beforeState.Status -ne 'ready' -or [string]$beforeState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore) {
        throw 'Database-phase failure precondition is not a complete, identity-bound PostgreSQL cluster.'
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
        $systemIdentifierAfter -cne $systemIdentifierBefore -or $connectionHashAfter -cne $connectionHashBefore) {
        throw 'Database-phase rollback did not preserve the PostgreSQL service, cluster identity, ready State and protected API credential for retry.'
    }
    Write-Host 'PASS: injected Database phase failure returned nonzero, copied no Desktop/API/uninstaller files, left no API service, and preserved the ready PostgreSQL cluster and secret for retry.'
}

Invoke-LegacyStateResumeRegression
Invoke-DatabasePhaseFailureRegression
Write-Host '== Initial system-wide installation / retry after controlled Database failure =='
Invoke-SystemInstaller 'initial-install'

if (-not (Test-Path -LiteralPath (Join-Path $installDirectory 'MDGsm.Desktop.exe') -PathType Leaf)) {
    throw 'Desktop executable is not under Program Files\MD-Gsm.'
}
if (-not (Test-Path -LiteralPath (Join-Path $installDirectory 'Api\MDGsm.Api.exe') -PathType Leaf)) {
    throw 'API executable is not under Program Files\MD-Gsm\Api.'
}
Assert-KeyProvisionedMarker 'initial-install'

# The setup identity must not read the file. The installer itself verifies the
# exact file and directory DACLs before starting the service; service startup
# validates successful DPAPI unprotection under NT SERVICE\MDGsmApi.
Assert-ServiceReady 'initial-install'
Assert-DatabaseProvisioning 'initial-install'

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

$wrongHostOutput = & $windowsPowerShell -NoProfile -ExecutionPolicy Bypass -File $o46DbaTool -OperatorConfirmsDesignatedCentralHost -ExpectedSystemIdentifier '0000000000' -TypedHostConfirmation $o46Confirmation -Confirm:$false 2>&1
if ($LASTEXITCODE -eq 0) {
    throw 'The O-46 DBA initializer accepted an unexpected PostgreSQL system identifier.'
}
$wrongConfirmationOutput = & $windowsPowerShell -NoProfile -ExecutionPolicy Bypass -File $o46DbaTool -OperatorConfirmsDesignatedCentralHost -ExpectedSystemIdentifier ([string]$initialClusterState.PostgreSqlSystemIdentifier) -TypedHostConfirmation 'WRONG HOST CONFIRMATION PHRASE' -Confirm:$false 2>&1
if ($LASTEXITCODE -eq 0) {
    throw 'The O-46 DBA initializer accepted an incorrect typed target-host confirmation.'
}

$o46DbaOutput = & $windowsPowerShell -NoProfile -ExecutionPolicy Bypass -File $o46DbaTool -OperatorConfirmsDesignatedCentralHost -ExpectedSystemIdentifier ([string]$initialClusterState.PostgreSqlSystemIdentifier) -TypedHostConfirmation $o46Confirmation -Confirm:$false 2>&1
$o46DbaExitCode = $LASTEXITCODE
if ($o46DbaExitCode -ne 0 -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'O46_STATE=EXACT') -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'O46_CHANGE=APPLIED_BY_EXPLICIT_LOCAL_DBA_OPERATION') -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'MIGRATIONS_0010_0017=NOT_APPLIED')) {
    $safeO46Diagnostics = @($o46DbaOutput | ForEach-Object {
        if ($_ -is [System.Management.Automation.ErrorRecord]) {
            $safeMessage = [string]$_.Exception.Message
            $sqlStateMatch = [regex]::Match(
                $safeMessage,
                '(?im)(?:SQL\s*STATE|SQLSTATE)\s*[:=]?\s*([0-9A-Z]{5})|^\s*(?:ERROR|FATAL|PANIC):\s*([0-9A-Z]{5})\b')
            $sqlState = if ($sqlStateMatch.Success) {
                if ($sqlStateMatch.Groups[1].Success) { $sqlStateMatch.Groups[1].Value.ToUpperInvariant() }
                else { $sqlStateMatch.Groups[2].Value.ToUpperInvariant() }
            } else { 'UNAVAILABLE' }
            $categoryMatch = [regex]::Match($safeMessage, '(?i)category=([A-Z_]+)')
            $category = if ($categoryMatch.Success) { $categoryMatch.Groups[1].Value } else { 'UNCLASSIFIED' }
            $stageMatch = [regex]::Match($safeMessage, '(?i)O46_STAGE=([A-Z0-9_]{1,64})')
            $stage = if ($stageMatch.Success) { $stageMatch.Groups[1].Value.ToUpperInvariant() } else { 'UNAVAILABLE' }
            'CHILD_ERROR_RECORD=' + $_.Exception.GetType().Name +
                ';FQID=' + [string]$_.FullyQualifiedErrorId +
                ';STAGE=' + $stage + ';SQLSTATE=' + $sqlState + ';CATEGORY=' + $category
        }
        elseif ($_ -is [string] -and $_ -match '^(O46_STATE=|O46_STAGE=|POSTGRESQL_SYSTEM_IDENTIFIER=|O46_CHANGE=|MIGRATIONS_0010_0017=|ROUTINES=|PRODUCT_RUNTIME=|O46_ERROR_TYPE=|O46_SQLSTATE=|O46_ERROR_CATEGORY=|O46_STDERR_LINES=|O46_STDERR_SHA256=|NOTE=)') {
            [string]$_
        }
        elseif ($null -ne $_) {
            'CHILD_OUTPUT_TYPE=' + $_.GetType().FullName
        }
    })
    throw ('The explicit O-46 local DBA operation failed or returned an unexpected result in the disposable PostgreSQL cluster. ExitCode=' +
        [string]$o46DbaExitCode + '; OutputCount=' + [string]@($o46DbaOutput).Count +
        '; SafeDiagnostics=' + ($safeO46Diagnostics -join ' | '))
}
Write-Host 'PASS: explicit O-46 DBA operation created only the two NOLOGIN roles, schema, USAGE and SET-only API membership in disposable PostgreSQL.'
Assert-DatabaseProvisioning 'after-o46-local-dba-operation'

$o46RepeatOutput = & $windowsPowerShell -NoProfile -ExecutionPolicy Bypass -File $o46DbaTool -OperatorConfirmsDesignatedCentralHost -ExpectedSystemIdentifier ([string]$initialClusterState.PostgreSqlSystemIdentifier) -TypedHostConfirmation $o46Confirmation -Confirm:$false 2>&1
if ($LASTEXITCODE -ne 0 -or -not (($o46RepeatOutput -join [Environment]::NewLine) -match 'O46_CHANGE=NO_OP_ALREADY_EXACT')) {
    throw 'The O-46 DBA initializer is not idempotent for an already-exact state.'
}
Write-Host 'PASS: repeated O-46 DBA invocation performed no role, schema or ACL mutation.'

Write-Host '== Exercise the explicit O-46 protected Journal directory preparer on a disposable InstallationId =='
if (-not (Test-Path -LiteralPath $o46JournalDirectoryTool -PathType Leaf)) {
    throw 'The packaged O-46 Journal directory preparer is missing from the installed application directory.'
}
$journalTestInstallationId = [Guid]::NewGuid()
$journalTestRoot = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\IdentityAccess\O46\Journal') $journalTestInstallationId.ToString('N')
$journalConfirmation = 'CREATE O46 JOURNAL DIRECTORY ON ' + $env:COMPUTERNAME +
    ' FOR ' + $journalTestInstallationId.ToString('D')
try {
    $wrongJournalArgs = @(
        '-NoProfile','-ExecutionPolicy','Bypass','-File',$o46JournalDirectoryTool,
        '-InstallationId',$journalTestInstallationId.ToString('D'),
        '-OperatorConfirmsDesignatedHost',
        '-TypedHostConfirmation','WRONG JOURNAL HOST CONFIRMATION','-Confirm:$false'
    )
    $wrongJournalOutput = & $windowsPowerShell @wrongJournalArgs 2>&1
    if ($LASTEXITCODE -eq 0 -or (Test-Path -LiteralPath $journalTestRoot)) {
        throw 'The O-46 Journal directory preparer accepted an incorrect host confirmation or created a directory before confirmation.'
    }

    $journalArgs = @(
        '-NoProfile','-ExecutionPolicy','Bypass','-File',$o46JournalDirectoryTool,
        '-InstallationId',$journalTestInstallationId.ToString('D'),
        '-OperatorConfirmsDesignatedHost',
        '-TypedHostConfirmation',$journalConfirmation,'-Confirm:$false'
    )
    $journalDirectoryOutput = & $windowsPowerShell @journalArgs 2>&1
    $journalDirectoryExit = $LASTEXITCODE
    if ($journalDirectoryExit -ne 0 -or
        -not (($journalDirectoryOutput -join [Environment]::NewLine) -match 'O46_JOURNAL_DIRECTORY=CREATED_AND_VERIFIED') -or
        -not (Test-Path -LiteralPath (Join-Path $journalTestRoot 'committed') -PathType Container) -or
        -not (Test-Path -LiteralPath (Join-Path $journalTestRoot 'prepared') -PathType Container)) {
        $safeJournalOutput = @($journalDirectoryOutput | ForEach-Object {
            if ($_ -is [System.Management.Automation.ErrorRecord]) {
                'CHILD_ERROR_TYPE=' + $_.Exception.GetType().Name
            }
            elseif ($_ -is [string] -and $_ -match '^(O46_JOURNAL_DIRECTORY=|O46_INSTALLATION_ID=|O46_SERVICE_SID=|O46_CNG_KEYS=|O46_TPM_NV=|O46_RUNTIME=|O46_JOURNAL_ERROR_TYPE=|O46_JOURNAL_ERROR_MESSAGE=)') {
                [string]$_
            }
        })
        throw ('The O-46 Journal directory preparer failed in disposable Windows CI. ExitCode=' +
            [string]$journalDirectoryExit + '; SafeDiagnostics=' + ($safeJournalOutput -join ' | '))
    }

    $repeatJournalOutput = & $windowsPowerShell @journalArgs 2>&1
    if ($LASTEXITCODE -ne 0 -or
        -not (($repeatJournalOutput -join [Environment]::NewLine) -match 'O46_JOURNAL_DIRECTORY=ALREADY_EXACT')) {
        throw 'The O-46 Journal directory preparer did not verify an already-exact directory without repair.'
    }

    Write-Host 'PASS: explicit O-46 Journal directory preparer enforced typed confirmation, exact Service/SYSTEM DACL, inherited committed/prepared ACLs and idempotent read-only revalidation.'
}
finally {
    if (Test-Path -LiteralPath $journalTestRoot -PathType Container) {
        $adminSidForCleanup = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        & takeown.exe /F $journalTestRoot /R /D Y | Out-Null
        & icacls.exe $journalTestRoot /grant ("*{0}:(OI)(CI)F" -f $adminSidForCleanup) /T /C | Out-Null
        Remove-Item -LiteralPath $journalTestRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host '== Verify Production refuses to start without HTTPS network configuration ==' 
Assert-ProductionRequiresHttpsConfiguration

$centralDesktopSettings = Get-Content -LiteralPath (Join-Path $installDirectory 'appsettings.json') -Raw | ConvertFrom-Json
$initialNetwork = (Get-Content -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json') -Raw | ConvertFrom-Json).Network
if ($centralDesktopSettings.Api.BaseUrl -ne [string]$initialNetwork.ApiBaseUrl -or
    $centralDesktopSettings.Api.BaseUrl -notlike 'https://*:5081/*') {
    throw 'The central Desktop shell did not receive the exact verified HTTPS API endpoint.'
}
Write-Host 'PASS: central Desktop shell and API service use the same verified HTTPS endpoint.'

Write-Host '== Verify automatic client discovery, CA trust and client-only installation =='
Invoke-ClientOnlyInstallerTest
Assert-ServiceReady 'after-client-install'
Write-Host '== Prove Public-profile fail-closed behavior and Private-profile recovery =='
Invoke-PublicNetworkFallbackTest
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
Invoke-SystemInstaller 'repair'
Assert-ServiceReady 'repair'
Assert-KeyProvisionedMarker 'repair'
Assert-DatabaseProvisioning 'repair'

Write-Host '== Uninstall and verify key-directory preservation =='
Invoke-SystemUninstaller 'first-uninstall'
Assert-KeyProvisionedMarker 'first-uninstall'
$pgServiceAfterUninstall = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
$connectionFileAfterUninstall = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
if ($null -eq $pgServiceAfterUninstall -or $pgServiceAfterUninstall.Status -ne 'Running' -or
    -not (Test-Path -LiteralPath $connectionFileAfterUninstall -PathType Leaf) -or
    (Get-FileHash -LiteralPath $connectionFileAfterUninstall -Algorithm SHA256).Hash -ne $script:initialRuntimeConnectionHash) {
    throw 'API uninstall removed or changed the central PostgreSQL cluster or protected runtime credential.'
}

Write-Host '== Reinstall after uninstall to prove the existing DPAPI key was preserved =='
# If the key file was deleted, Install-MDGsmApiService.ps1 sees the existing
# directory and fails closed instead of silently provisioning a replacement.
Invoke-SystemInstaller 'post-uninstall-reinstall'
Assert-ServiceReady 'post-uninstall-reinstall'
Assert-KeyProvisionedMarker 'post-uninstall-reinstall'
Assert-DatabaseProvisioning 'post-uninstall-reinstall'
$setupLogAfterReinstall = Join-Path $env:TEMP 'MD-Gsm-ApiServiceSetup.log'
if (-not (Test-Path -LiteralPath $setupLogAfterReinstall -PathType Leaf) -or
    -not (Get-Content -LiteralPath $setupLogAfterReinstall -Raw).Contains('Existing DPAPI key-provisioned marker found; one-time provisioning skipped.')) {
    throw 'Reinstall did not prove that the existing ProgramData key was reused without provisioning.'
}

Write-Host '== Final cleanup of the disposable Windows runner =='
Invoke-SystemUninstaller 'final-cleanup'
foreach ($originalProfile in $script:originalNetworkCategories) {
    Set-NetConnectionProfile -InterfaceIndex $originalProfile.InterfaceIndex -NetworkCategory $originalProfile.NetworkCategory -ErrorAction SilentlyContinue
}
Write-Host 'PASS: Program Files install, service-token owner/DACL/DPAPI validation, scoped HTTPS and certificate trust, concurrent clients, HTTP downgrade rejection, no PostgreSQL network exposure, Running and Stopped rollback restoration, repair, uninstall marker preservation, and post-uninstall reinstall without reprovisioning.'
 -or
            $line -match '^PRODUCT_RUNTIME=(NOT_ACTIVATED|ACTIVATED)
Write-Host 'PASS: repeated O-46 DBA invocation performed no role, schema or ACL mutation.'

Write-Host '== Exercise the explicit O-46 protected Journal directory preparer on a disposable InstallationId =='
if (-not (Test-Path -LiteralPath $o46JournalDirectoryTool -PathType Leaf)) {
    throw 'The packaged O-46 Journal directory preparer is missing from the installed application directory.'
}
$journalTestInstallationId = [Guid]::NewGuid()
$journalTestRoot = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\IdentityAccess\O46\Journal') $journalTestInstallationId.ToString('N')
$journalConfirmation = 'CREATE O46 JOURNAL DIRECTORY ON ' + $env:COMPUTERNAME +
    ' FOR ' + $journalTestInstallationId.ToString('D')
try {
    $wrongJournalArgs = @(
        '-NoProfile','-ExecutionPolicy','Bypass','-File',$o46JournalDirectoryTool,
        '-InstallationId',$journalTestInstallationId.ToString('D'),
        '-OperatorConfirmsDesignatedHost',
        '-TypedHostConfirmation','WRONG JOURNAL HOST CONFIRMATION','-Confirm:$false'
    )
    $wrongJournalOutput = & $windowsPowerShell @wrongJournalArgs 2>&1
    if ($LASTEXITCODE -eq 0 -or (Test-Path -LiteralPath $journalTestRoot)) {
        throw 'The O-46 Journal directory preparer accepted an incorrect host confirmation or created a directory before confirmation.'
    }

    $journalArgs = @(
        '-NoProfile','-ExecutionPolicy','Bypass','-File',$o46JournalDirectoryTool,
        '-InstallationId',$journalTestInstallationId.ToString('D'),
        '-OperatorConfirmsDesignatedHost',
        '-TypedHostConfirmation',$journalConfirmation,'-Confirm:$false'
    )
    $journalDirectoryOutput = & $windowsPowerShell @journalArgs 2>&1
    $journalDirectoryExit = $LASTEXITCODE
    if ($journalDirectoryExit -ne 0 -or
        -not (($journalDirectoryOutput -join [Environment]::NewLine) -match 'O46_JOURNAL_DIRECTORY=CREATED_AND_VERIFIED') -or
        -not (Test-Path -LiteralPath (Join-Path $journalTestRoot 'committed') -PathType Container) -or
        -not (Test-Path -LiteralPath (Join-Path $journalTestRoot 'prepared') -PathType Container)) {
        $safeJournalOutput = @($journalDirectoryOutput | ForEach-Object {
            if ($_ -is [System.Management.Automation.ErrorRecord]) {
                'CHILD_ERROR_TYPE=' + $_.Exception.GetType().Name
            }
            elseif ($_ -is [string] -and $_ -match '^(O46_JOURNAL_DIRECTORY=|O46_INSTALLATION_ID=|O46_SERVICE_SID=|O46_CNG_KEYS=|O46_TPM_NV=|O46_RUNTIME=|O46_JOURNAL_ERROR_TYPE=|O46_JOURNAL_ERROR_MESSAGE=)') {
                [string]$_
            }
        })
        throw ('The O-46 Journal directory preparer failed in disposable Windows CI. ExitCode=' +
            [string]$journalDirectoryExit + '; SafeDiagnostics=' + ($safeJournalOutput -join ' | '))
    }

    $repeatJournalOutput = & $windowsPowerShell @journalArgs 2>&1
    if ($LASTEXITCODE -ne 0 -or
        -not (($repeatJournalOutput -join [Environment]::NewLine) -match 'O46_JOURNAL_DIRECTORY=ALREADY_EXACT')) {
        throw 'The O-46 Journal directory preparer did not verify an already-exact directory without repair.'
    }

    Write-Host 'PASS: explicit O-46 Journal directory preparer enforced typed confirmation, exact Service/SYSTEM DACL, inherited committed/prepared ACLs and idempotent read-only revalidation.'
}
finally {
    if (Test-Path -LiteralPath $journalTestRoot -PathType Container) {
        $adminSidForCleanup = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        & takeown.exe /F $journalTestRoot /R /D Y | Out-Null
        & icacls.exe $journalTestRoot /grant ("*{0}:(OI)(CI)F" -f $adminSidForCleanup) /T /C | Out-Null
        Remove-Item -LiteralPath $journalTestRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host '== Verify Production refuses to start without HTTPS network configuration ==' 
Assert-ProductionRequiresHttpsConfiguration

$centralDesktopSettings = Get-Content -LiteralPath (Join-Path $installDirectory 'appsettings.json') -Raw | ConvertFrom-Json
$initialNetwork = (Get-Content -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json') -Raw | ConvertFrom-Json).Network
if ($centralDesktopSettings.Api.BaseUrl -ne [string]$initialNetwork.ApiBaseUrl -or
    $centralDesktopSettings.Api.BaseUrl -notlike 'https://*:5081/*') {
    throw 'The central Desktop shell did not receive the exact verified HTTPS API endpoint.'
}
Write-Host 'PASS: central Desktop shell and API service use the same verified HTTPS endpoint.'

Write-Host '== Verify automatic client discovery, CA trust and client-only installation =='
Invoke-ClientOnlyInstallerTest
Assert-ServiceReady 'after-client-install'
Write-Host '== Prove Public-profile fail-closed behavior and Private-profile recovery =='
Invoke-PublicNetworkFallbackTest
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
Invoke-SystemInstaller 'repair'
Assert-ServiceReady 'repair'
Assert-KeyProvisionedMarker 'repair'
Assert-DatabaseProvisioning 'repair'

Write-Host '== Uninstall and verify key-directory preservation =='
Invoke-SystemUninstaller 'first-uninstall'
Assert-KeyProvisionedMarker 'first-uninstall'
$pgServiceAfterUninstall = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
$connectionFileAfterUninstall = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
if ($null -eq $pgServiceAfterUninstall -or $pgServiceAfterUninstall.Status -ne 'Running' -or
    -not (Test-Path -LiteralPath $connectionFileAfterUninstall -PathType Leaf) -or
    (Get-FileHash -LiteralPath $connectionFileAfterUninstall -Algorithm SHA256).Hash -ne $script:initialRuntimeConnectionHash) {
    throw 'API uninstall removed or changed the central PostgreSQL cluster or protected runtime credential.'
}

Write-Host '== Reinstall after uninstall to prove the existing DPAPI key was preserved =='
# If the key file was deleted, Install-MDGsmApiService.ps1 sees the existing
# directory and fails closed instead of silently provisioning a replacement.
Invoke-SystemInstaller 'post-uninstall-reinstall'
Assert-ServiceReady 'post-uninstall-reinstall'
Assert-KeyProvisionedMarker 'post-uninstall-reinstall'
Assert-DatabaseProvisioning 'post-uninstall-reinstall'
$setupLogAfterReinstall = Join-Path $env:TEMP 'MD-Gsm-ApiServiceSetup.log'
if (-not (Test-Path -LiteralPath $setupLogAfterReinstall -PathType Leaf) -or
    -not (Get-Content -LiteralPath $setupLogAfterReinstall -Raw).Contains('Existing DPAPI key-provisioned marker found; one-time provisioning skipped.')) {
    throw 'Reinstall did not prove that the existing ProgramData key was reused without provisioning.'
}

Write-Host '== Final cleanup of the disposable Windows runner =='
Invoke-SystemUninstaller 'final-cleanup'
foreach ($originalProfile in $script:originalNetworkCategories) {
    Set-NetConnectionProfile -InterfaceIndex $originalProfile.InterfaceIndex -NetworkCategory $originalProfile.NetworkCategory -ErrorAction SilentlyContinue
}
Write-Host 'PASS: Program Files install, service-token owner/DACL/DPAPI validation, scoped HTTPS and certificate trust, concurrent clients, HTTP downgrade rejection, no PostgreSQL network exposure, Running and Stopped rollback restoration, repair, uninstall marker preservation, and post-uninstall reinstall without reprovisioning.'
) { $_ }
            elseif ($_ -is [System.Management.Automation.ErrorRecord]) { 'PS51_HOST_ERROR=' + $_.Exception.GetType().Name }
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
    $provisionerPath = Join-Path $repositoryRoot 'installer\Provision-MDGsmCentralDatabase.ps1'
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

    $source = Get-Content -LiteralPath $provisionerPath -Raw
    if ($source -match '(?i)Invoke-WebRequest|get\.enterprisedb\.com|MDGsmPgSvc|ServicePassword') {
        throw 'The end-user PostgreSQL provisioner still contains an online download or product-owned Windows password account path.'
    }
    if ($source -notmatch 'PostgreSqlArchivePath' -or
        $source -notmatch 'ProvisioningSqlDirectory' -or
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
    Write-Host 'PASS: offline PostgreSQL archive SHA-256, EDB binary set, bundled SQL templates and no target-host downloader.'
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

function Invoke-SystemInstaller([string] $Phase) {
    $log = Join-Path $env:TEMP ("MD-Gsm-Setup-" + $Phase + ".log")
    if (Test-Path -LiteralPath $log) { Remove-Item -LiteralPath $log -Force }
    $arguments = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /DIR="' +
        $installDirectory + '" /LOG="' + $log + '"'
    $process = Start-Process -FilePath $resolvedInstaller -ArgumentList $arguments -Wait -PassThru
    if ($null -eq $process -or $process.ExitCode -ne 0) {
        $tail = if (Test-Path -LiteralPath $log) {
            (Get-Content -LiteralPath $log -Tail 80) -join [Environment]::NewLine
        } else {
            'Inno Setup did not create an installation log.'
        }
        $code = if ($null -eq $process) { 'no-process-result' } else { [string]$process.ExitCode }
        $diagnostics = ''
        try {
            $diagnostics = Get-ServiceFailureDiagnostics $Phase
        } catch {
            $diagnostics = "Could not collect service setup diagnostics: " + $_.Exception.ToString()
        }
        throw ("Installer phase '" + $Phase + "' failed with exit code " + $code + "." +
            [Environment]::NewLine + $tail +
            [Environment]::NewLine + "=== PREPARE / SERVICE SETUP DIAGNOSTICS ===" +
            [Environment]::NewLine + $diagnostics)
    }
    if (-not (Test-Path -LiteralPath $log -PathType Leaf)) {
        throw "Installer phase '$Phase' returned success without an Inno Setup log."
    }
    Write-Host ("PASS: installer phase '" + $Phase + "' completed with exit code " + $process.ExitCode)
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

function Assert-ServiceReady([string] $Phase) {
    $service = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
    if ($null -eq $service -or $service.State -ne 'Running') {
        $diagnostics = Get-ServiceFailureDiagnostics $Phase
        Write-Host ("SERVICE FAILURE DIAGNOSTICS after phase '$Phase':" + [Environment]::NewLine + $diagnostics)
        throw "MDGsmApi is not running after phase '$Phase'. See service state, exit codes, SCM/.NET events, and installer log above."
    }
    if ($service.StartName -ne 'NT AUTHORITY\LocalService') {
        $diagnostics = Get-ServiceFailureDiagnostics $Phase
        Write-Host ("SERVICE IDENTITY DIAGNOSTICS after phase '$Phase':" + [Environment]::NewLine + $diagnostics)
        throw "MDGsmApi is not running as LocalService after phase '$Phase'."
    }

    try {
        $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
        if (-not (Test-Path -LiteralPath $networkConfigPath -PathType Leaf)) {
            throw 'The machine-local HTTPS network configuration is missing.'
        }
        $networkConfig = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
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
            ([string]$network.RootCaThumbprint -replace '[^0-9A-Fa-f]', '').Length -ne 40 -or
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

        $firewallRule = Get-NetFirewallRule -Name 'MDGsmApiHttps5081' -ErrorAction SilentlyContinue
        if ([bool]$network.RemoteAccessEnabled) {
            if ($null -eq $firewallRule -or $firewallRule.Enabled -ne 'True' -or
                $network.BindAddress -in @('127.0.0.1', '::1') -or
                [string]::IsNullOrWhiteSpace([string]$network.NetworkCidr)) {
                throw 'Remote HTTPS is enabled without an exact private-interface and CIDR-scoped firewall rule.'
            }
            $addressFilter = @(Get-NetFirewallAddressFilter -AssociatedNetFirewallRule $firewallRule)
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
            $interfaceFilter = Get-NetFirewallInterfaceFilter -AssociatedNetFirewallRule $firewallRule
            if (-not (@($interfaceFilter.InterfaceAlias) -contains [string]$network.InterfaceAlias)) {
                throw 'The HTTPS firewall rule is not restricted to the detected Windows network interface.'
            }
            $portFilter = Get-NetFirewallPortFilter -AssociatedNetFirewallRule $firewallRule
            if ([int]$portFilter.LocalPort -ne 5081 -or $portFilter.Protocol -ne 'TCP') {
                throw 'The HTTPS firewall rule is not limited to TCP 5081.'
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
    foreach ($required in @($psql, $statePath, $adminSecretPath, $connectionFile, $o46DbaTool)) {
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
        [string]$state.PostgreSqlSystemIdentifier -notmatch '^\d{10,20}$') {
        throw "The central PostgreSQL state does not record the approved ready identity and immutable cluster system identifier after '$Phase'."
    }
    # Hash the protected connection blob itself; never hash the uninitialized local variable.
    $connectionHash = (Get-FileHash -LiteralPath $connectionFile -Algorithm SHA256).Hash
    if ($null -eq $script:initialRuntimeConnectionHash) {
        $script:initialRuntimeConnectionHash = $connectionHash
    } elseif ($connectionHash -ne $script:initialRuntimeConnectionHash) {
        throw "The protected API database credential changed during '$Phase'; Repair/Reinstall must preserve it."
    }

    $adminBundle = (Unprotect-TestSecret $adminSecretPath) | ConvertFrom-Json
    $connectionString = Unprotect-TestSecret $connectionFile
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
        $migrationHistory = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT count(*) FROM pg_tables WHERE schemaname='public' AND tablename='mdgsm_migration_history';"
        if ($LASTEXITCODE -ne 0 -or "$migrationHistory".Trim() -ne '0') {
            throw 'Installer unexpectedly applied application schema migrations.'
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
        $adminPassword = $null
        $connectionString = $null
        $adminBundle = $null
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
    Write-Host ("PASS: PostgreSQL 18.7 identity, dedicated service SID, exact data-root/data-directory DACLs, loopback-only listener, API LOGIN/membership, protected secret preservation, read-only catalog export and no schema migrations verified after '$Phase'.")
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
    try {
        $config = $originalConfig | ConvertFrom-Json
        $config.Network.CertificateThumbprint = $Thumbprint
        [System.IO.File]::WriteAllText($temporaryConfig, ($config | ConvertTo-Json -Depth 8), [System.Text.UTF8Encoding]::new($false))
        Move-Item -LiteralPath $temporaryConfig -Destination $networkConfigPath -Force

        $apiExe = Join-Path $env:ProgramFiles 'MD-Gsm\Api\MDGsm.Api.exe'
        $process = Start-Process -FilePath $apiExe -PassThru -RedirectStandardOutput $log -RedirectStandardError ($log + '.err')
        if (-not $process.WaitForExit(12000)) {
            Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
            throw "The API accepted $Label and continued starting instead of rejecting its TLS certificate configuration."
        }

        $combinedOutput = ''
        if (Test-Path -LiteralPath $log) { $combinedOutput += Get-Content -LiteralPath $log -Raw }
        if (Test-Path -LiteralPath ($log + '.err')) { $combinedOutput += Get-Content -LiteralPath ($log + '.err') -Raw }
        if ($process.ExitCode -eq 0 -or $combinedOutput -notlike ('*' + $ExpectedText + '*')) {
            throw ("API TLS certificate loader did not fail closed for " + $Label + ". ExitCode=" + $process.ExitCode + "; output=" + $combinedOutput)
        }
        Write-Host ("PASS: API startup rejected " + $Label + " before opening its HTTPS listener.")
    } finally {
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

    Stop-Service -Name $serviceName -Force
    $deadline = (Get-Date).AddSeconds(30)
    do {
        Start-Sleep -Milliseconds 500
        $service = Get-Service -Name $serviceName
    } while ($service.Status -ne 'Stopped' -and (Get-Date) -lt $deadline)
    if ($service.Status -ne 'Stopped') {
        throw 'Could not stop the API before the production no-network-config test.'
    }

    try {
        Move-Item -LiteralPath $networkConfigPath -Destination $hiddenConfigPath -Force
        $env:ASPNETCORE_ENVIRONMENT = 'Production'
        $env:DOTNET_ENVIRONMENT = 'Production'
        $process = Start-Process -FilePath $apiExe -PassThru -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
        if (-not $process.WaitForExit(12000)) {
            Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
            throw 'The Production API continued running when its HTTPS network configuration was absent.'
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
        Write-Host 'PASS: Production API refuses to start without machine-local HTTPS configuration; no HTTP or HTTPS listener remains.'
    } finally {
        if (Test-Path -LiteralPath $hiddenConfigPath) {
            Move-Item -LiteralPath $hiddenConfigPath -Destination $networkConfigPath -Force
        }
        if ($null -eq $oldEnvironment) { Remove-Item Env:ASPNETCORE_ENVIRONMENT -ErrorAction SilentlyContinue }
        else { $env:ASPNETCORE_ENVIRONMENT = $oldEnvironment }
        if ($null -eq $oldDotnetEnvironment) { Remove-Item Env:DOTNET_ENVIRONMENT -ErrorAction SilentlyContinue }
        else { $env:DOTNET_ENVIRONMENT = $oldDotnetEnvironment }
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
        throw ("Network provisioner failed during " + $Label + " (exit " + $exitCode + ")." +
            [Environment]::NewLine + ($output -join [Environment]::NewLine))
    }
    Write-Host ("PASS: automatic network provisioner completed during " + $Label + ".")
}

function Invoke-PublicNetworkFallbackTest {
    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $before = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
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

        $fallback = (Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json).Network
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

    $restored = (Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json).Network
    if (-not [bool]$restored.RemoteAccessEnabled -or
        $restored.BindAddress -ne [string]$before.Network.BindAddress -or
        $restored.NetworkCidr -ne [string]$before.Network.NetworkCidr -or
        -not (Test-Path -LiteralPath (Join-Path $env:PUBLIC 'Documents\MD-Gsm-Client-Connection.mdgsm.json'))) {
        throw 'The installer did not restore the original scoped HTTPS configuration after returning to a Private network.'
    }
    Assert-ServiceReady 'private-profile-recovery'
}
function Invoke-ClientOnlyInstallerTest {
    $apiServiceBefore = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
    $postgresServiceBefore = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
    if ($null -eq $apiServiceBefore -or $apiServiceBefore.State -ne 'Running' -or
        $null -eq $postgresServiceBefore -or $postgresServiceBefore.Status -ne 'Running') {
        throw 'The central API and PostgreSQL must be running before the client-only installation test.'
    }

    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $network = (Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json).Network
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

function Invoke-LegacyStateResumeRegression {
    Write-Host '== Regression: recover initdb-complete PostgreSQL from legacy State without the identifier property =='
    $provisioningRoot = Join-Path $env:ProgramData 'MD-Gsm\Provisioning'
    $dataDirectory = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18') 'data'
    $statePath = Join-Path (Join-Path $provisioningRoot 'PostgreSQL') 'cluster-state.json'
    $archivePath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\artifacts\dependencies\postgresql-18.7-2-windows-x64-binaries.zip'))
    $provisionerPath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\installer\Provision-MDGsmCentralDatabase.ps1'))
    $sourceSqlDirectory = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\database\provisioning'))
    $interruptedSqlDirectory = Join-Path $env:TEMP ('MDGsm-Interrupted-SQL-' + [Guid]::NewGuid().ToString('N'))
    if ((Test-Path -LiteralPath $provisioningRoot) -or (Test-Path -LiteralPath $dataDirectory) -or
        (Test-Path -LiteralPath (Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18'))) {
        throw 'Legacy-state resume regression requires a clean disposable Windows runner.'
    }
    foreach ($requiredPath in @($archivePath, $provisionerPath, (Join-Path $sourceSqlDirectory '0000-create-database.sql'))) {
        if (-not (Test-Path -LiteralPath $requiredPath -PathType Leaf)) { throw ('A required regression input is missing: ' + $requiredPath) }
    }
    New-Item -ItemType Directory -Path $interruptedSqlDirectory -Force | Out-Null
    Copy-Item -Path (Join-Path $sourceSqlDirectory '*') -Destination $interruptedSqlDirectory -Force
    Remove-Item -LiteralPath (Join-Path $interruptedSqlDirectory '0000-create-database.sql') -Force
    try {
        # The missing CREATE DATABASE template interrupts provisioning only after
        # EDB extraction, service creation and successful initdb.
        $interruptedArguments = @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$provisionerPath,
            '-InstallDirectory',$installDirectory,'-PostgreSqlArchivePath',$archivePath,'-ProvisioningSqlDirectory',$interruptedSqlDirectory)
        $interruptedOutput = & $powerShell51 @interruptedArguments 2>&1
        $interruptedExitCode = $LASTEXITCODE
        if ($interruptedExitCode -eq 0) { throw 'The interrupted provisioning fixture unexpectedly completed without its required SQL template.' }
        $interruptedDiagnostic = @($interruptedOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
        if ($interruptedDiagnostic -notmatch '(?i)0000-create-database\.sql') {
            throw ('Provisioning stopped for an unexpected reason before the intended post-initdb interruption: ' + $interruptedDiagnostic)
        }
        if (-not (Test-Path -LiteralPath $statePath -PathType Leaf) -or
            -not (Test-Path -LiteralPath (Join-Path $dataDirectory 'PG_VERSION') -PathType Leaf)) {
            throw 'The interruption did not leave the expected state file and initialized PostgreSQL data directory.'
        }
        $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        if ($state.Status -ne 'provisioning' -or [string]::IsNullOrWhiteSpace([string]$state.PostgreSqlSystemIdentifier)) {
            throw 'The interruption fixture must leave a provisioning State with the first-run system identifier recorded.'
        }
        $systemIdentifierBefore = Get-TestPostgreSqlSystemIdentifier $dataDirectory
        if ([string]$state.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore) {
            throw 'The saved State identifier does not match pg_controldata before legacy-state recovery.'
        }
        # Recreate the historical JSON shape: property absent, not merely null.
        $legacyState = [ordered]@{}
        foreach ($property in $state.PSObject.Properties) {
            if ($property.Name -cne 'PostgreSqlSystemIdentifier' -and
                $property.Name -cne 'RuntimeIdentityVerifiedAtUtc') {
                $legacyState[$property.Name] = $property.Value
            }
        }
        [System.IO.File]::WriteAllText($statePath, ($legacyState | ConvertTo-Json -Depth 6), [System.Text.UTF8Encoding]::new($false))
        $legacyRoundTrip = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        if ($null -ne $legacyRoundTrip.PSObject.Properties['PostgreSqlSystemIdentifier'] -or
            $null -ne $legacyRoundTrip.PSObject.Properties['RuntimeIdentityVerifiedAtUtc']) {
            throw 'The regression fixture still contains a field added after the legacy State shape was created.'
        }
        $resumeArguments = @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$provisionerPath,
            '-InstallDirectory',$installDirectory,'-PostgreSqlArchivePath',$archivePath,'-ProvisioningSqlDirectory',$sourceSqlDirectory)
        $resumeOutput = & $powerShell51 @resumeArguments 2>&1
        $resumeExitCode = $LASTEXITCODE
        if ($resumeExitCode -ne 0) {
            throw ('Provisioner could not resume a valid initdb-complete legacy State: ' +
                (@($resumeOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine))
        }
        $resumedState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        $systemIdentifierAfter = Get-TestPostgreSqlSystemIdentifier $dataDirectory
        if ($resumedState.Status -ne 'ready' -or [string]$resumedState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore -or
            [string]::IsNullOrWhiteSpace([string]$resumedState.RuntimeIdentityVerifiedAtUtc) -or
            $systemIdentifierAfter -cne $systemIdentifierBefore) {
            throw 'Legacy State resume did not preserve and persist the exact original on-disk PostgreSQL cluster identity.'
        }
        if (-not (Test-Path -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi') -PathType Leaf)) {
            throw 'Legacy State resume did not complete the protected API database connection credential.'
        }
        Write-Host ('PASS: legacy State missing PostgreSqlSystemIdentifier resumed the existing cluster; pg_controldata ID remained ' + $systemIdentifierBefore + '; initdb was not rerun.')
    }
    finally { Remove-Item -LiteralPath $interruptedSqlDirectory -Recurse -Force -ErrorAction SilentlyContinue }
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
    if ($beforeState.Status -ne 'ready' -or [string]$beforeState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore) {
        throw 'Database-phase failure precondition is not a complete, identity-bound PostgreSQL cluster.'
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
        $systemIdentifierAfter -cne $systemIdentifierBefore -or $connectionHashAfter -cne $connectionHashBefore) {
        throw 'Database-phase rollback did not preserve the PostgreSQL service, cluster identity, ready State and protected API credential for retry.'
    }
    Write-Host 'PASS: injected Database phase failure returned nonzero, copied no Desktop/API/uninstaller files, left no API service, and preserved the ready PostgreSQL cluster and secret for retry.'
}

Invoke-LegacyStateResumeRegression
Invoke-DatabasePhaseFailureRegression
Write-Host '== Initial system-wide installation / retry after controlled Database failure =='
Invoke-SystemInstaller 'initial-install'

if (-not (Test-Path -LiteralPath (Join-Path $installDirectory 'MDGsm.Desktop.exe') -PathType Leaf)) {
    throw 'Desktop executable is not under Program Files\MD-Gsm.'
}
if (-not (Test-Path -LiteralPath (Join-Path $installDirectory 'Api\MDGsm.Api.exe') -PathType Leaf)) {
    throw 'API executable is not under Program Files\MD-Gsm\Api.'
}
Assert-KeyProvisionedMarker 'initial-install'

# The setup identity must not read the file. The installer itself verifies the
# exact file and directory DACLs before starting the service; service startup
# validates successful DPAPI unprotection under NT SERVICE\MDGsmApi.
Assert-ServiceReady 'initial-install'
Assert-DatabaseProvisioning 'initial-install'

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

$wrongHostOutput = & $windowsPowerShell -NoProfile -ExecutionPolicy Bypass -File $o46DbaTool -OperatorConfirmsDesignatedCentralHost -ExpectedSystemIdentifier '0000000000' -TypedHostConfirmation $o46Confirmation -Confirm:$false 2>&1
if ($LASTEXITCODE -eq 0) {
    throw 'The O-46 DBA initializer accepted an unexpected PostgreSQL system identifier.'
}
$wrongConfirmationOutput = & $windowsPowerShell -NoProfile -ExecutionPolicy Bypass -File $o46DbaTool -OperatorConfirmsDesignatedCentralHost -ExpectedSystemIdentifier ([string]$initialClusterState.PostgreSqlSystemIdentifier) -TypedHostConfirmation 'WRONG HOST CONFIRMATION PHRASE' -Confirm:$false 2>&1
if ($LASTEXITCODE -eq 0) {
    throw 'The O-46 DBA initializer accepted an incorrect typed target-host confirmation.'
}

$o46DbaOutput = & $windowsPowerShell -NoProfile -ExecutionPolicy Bypass -File $o46DbaTool -OperatorConfirmsDesignatedCentralHost -ExpectedSystemIdentifier ([string]$initialClusterState.PostgreSqlSystemIdentifier) -TypedHostConfirmation $o46Confirmation -Confirm:$false 2>&1
$o46DbaExitCode = $LASTEXITCODE
if ($o46DbaExitCode -ne 0 -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'O46_STATE=EXACT') -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'O46_CHANGE=APPLIED_BY_EXPLICIT_LOCAL_DBA_OPERATION') -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'MIGRATIONS_0010_0017=NOT_APPLIED')) {
    $safeO46Diagnostics = @($o46DbaOutput | ForEach-Object {
        if ($_ -is [System.Management.Automation.ErrorRecord]) {
            $safeMessage = [string]$_.Exception.Message
            $sqlStateMatch = [regex]::Match(
                $safeMessage,
                '(?im)(?:SQL\s*STATE|SQLSTATE)\s*[:=]?\s*([0-9A-Z]{5})|^\s*(?:ERROR|FATAL|PANIC):\s*([0-9A-Z]{5})\b')
            $sqlState = if ($sqlStateMatch.Success) {
                if ($sqlStateMatch.Groups[1].Success) { $sqlStateMatch.Groups[1].Value.ToUpperInvariant() }
                else { $sqlStateMatch.Groups[2].Value.ToUpperInvariant() }
            } else { 'UNAVAILABLE' }
            $categoryMatch = [regex]::Match($safeMessage, '(?i)category=([A-Z_]+)')
            $category = if ($categoryMatch.Success) { $categoryMatch.Groups[1].Value } else { 'UNCLASSIFIED' }
            $stageMatch = [regex]::Match($safeMessage, '(?i)O46_STAGE=([A-Z0-9_]{1,64})')
            $stage = if ($stageMatch.Success) { $stageMatch.Groups[1].Value.ToUpperInvariant() } else { 'UNAVAILABLE' }
            'CHILD_ERROR_RECORD=' + $_.Exception.GetType().Name +
                ';FQID=' + [string]$_.FullyQualifiedErrorId +
                ';STAGE=' + $stage + ';SQLSTATE=' + $sqlState + ';CATEGORY=' + $category
        }
        elseif ($_ -is [string] -and $_ -match '^(O46_STATE=|O46_STAGE=|POSTGRESQL_SYSTEM_IDENTIFIER=|O46_CHANGE=|MIGRATIONS_0010_0017=|ROUTINES=|PRODUCT_RUNTIME=|O46_ERROR_TYPE=|O46_SQLSTATE=|O46_ERROR_CATEGORY=|O46_STDERR_LINES=|O46_STDERR_SHA256=|NOTE=)') {
            [string]$_
        }
        elseif ($null -ne $_) {
            'CHILD_OUTPUT_TYPE=' + $_.GetType().FullName
        }
    })
    throw ('The explicit O-46 local DBA operation failed or returned an unexpected result in the disposable PostgreSQL cluster. ExitCode=' +
        [string]$o46DbaExitCode + '; OutputCount=' + [string]@($o46DbaOutput).Count +
        '; SafeDiagnostics=' + ($safeO46Diagnostics -join ' | '))
}
Write-Host 'PASS: explicit O-46 DBA operation created only the two NOLOGIN roles, schema, USAGE and SET-only API membership in disposable PostgreSQL.'
Assert-DatabaseProvisioning 'after-o46-local-dba-operation'

$o46RepeatOutput = & $windowsPowerShell -NoProfile -ExecutionPolicy Bypass -File $o46DbaTool -OperatorConfirmsDesignatedCentralHost -ExpectedSystemIdentifier ([string]$initialClusterState.PostgreSqlSystemIdentifier) -TypedHostConfirmation $o46Confirmation -Confirm:$false 2>&1
if ($LASTEXITCODE -ne 0 -or -not (($o46RepeatOutput -join [Environment]::NewLine) -match 'O46_CHANGE=NO_OP_ALREADY_EXACT')) {
    throw 'The O-46 DBA initializer is not idempotent for an already-exact state.'
}
Write-Host 'PASS: repeated O-46 DBA invocation performed no role, schema or ACL mutation.'

Write-Host '== Exercise the explicit O-46 protected Journal directory preparer on a disposable InstallationId =='
if (-not (Test-Path -LiteralPath $o46JournalDirectoryTool -PathType Leaf)) {
    throw 'The packaged O-46 Journal directory preparer is missing from the installed application directory.'
}
$journalTestInstallationId = [Guid]::NewGuid()
$journalTestRoot = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\IdentityAccess\O46\Journal') $journalTestInstallationId.ToString('N')
$journalConfirmation = 'CREATE O46 JOURNAL DIRECTORY ON ' + $env:COMPUTERNAME +
    ' FOR ' + $journalTestInstallationId.ToString('D')
try {
    $wrongJournalArgs = @(
        '-NoProfile','-ExecutionPolicy','Bypass','-File',$o46JournalDirectoryTool,
        '-InstallationId',$journalTestInstallationId.ToString('D'),
        '-OperatorConfirmsDesignatedHost',
        '-TypedHostConfirmation','WRONG JOURNAL HOST CONFIRMATION','-Confirm:$false'
    )
    $wrongJournalOutput = & $windowsPowerShell @wrongJournalArgs 2>&1
    if ($LASTEXITCODE -eq 0 -or (Test-Path -LiteralPath $journalTestRoot)) {
        throw 'The O-46 Journal directory preparer accepted an incorrect host confirmation or created a directory before confirmation.'
    }

    $journalArgs = @(
        '-NoProfile','-ExecutionPolicy','Bypass','-File',$o46JournalDirectoryTool,
        '-InstallationId',$journalTestInstallationId.ToString('D'),
        '-OperatorConfirmsDesignatedHost',
        '-TypedHostConfirmation',$journalConfirmation,'-Confirm:$false'
    )
    $journalDirectoryOutput = & $windowsPowerShell @journalArgs 2>&1
    $journalDirectoryExit = $LASTEXITCODE
    if ($journalDirectoryExit -ne 0 -or
        -not (($journalDirectoryOutput -join [Environment]::NewLine) -match 'O46_JOURNAL_DIRECTORY=CREATED_AND_VERIFIED') -or
        -not (Test-Path -LiteralPath (Join-Path $journalTestRoot 'committed') -PathType Container) -or
        -not (Test-Path -LiteralPath (Join-Path $journalTestRoot 'prepared') -PathType Container)) {
        $safeJournalOutput = @($journalDirectoryOutput | ForEach-Object {
            if ($_ -is [System.Management.Automation.ErrorRecord]) {
                'CHILD_ERROR_TYPE=' + $_.Exception.GetType().Name
            }
            elseif ($_ -is [string] -and $_ -match '^(O46_JOURNAL_DIRECTORY=|O46_INSTALLATION_ID=|O46_SERVICE_SID=|O46_CNG_KEYS=|O46_TPM_NV=|O46_RUNTIME=|O46_JOURNAL_ERROR_TYPE=|O46_JOURNAL_ERROR_MESSAGE=)') {
                [string]$_
            }
        })
        throw ('The O-46 Journal directory preparer failed in disposable Windows CI. ExitCode=' +
            [string]$journalDirectoryExit + '; SafeDiagnostics=' + ($safeJournalOutput -join ' | '))
    }

    $repeatJournalOutput = & $windowsPowerShell @journalArgs 2>&1
    if ($LASTEXITCODE -ne 0 -or
        -not (($repeatJournalOutput -join [Environment]::NewLine) -match 'O46_JOURNAL_DIRECTORY=ALREADY_EXACT')) {
        throw 'The O-46 Journal directory preparer did not verify an already-exact directory without repair.'
    }

    Write-Host 'PASS: explicit O-46 Journal directory preparer enforced typed confirmation, exact Service/SYSTEM DACL, inherited committed/prepared ACLs and idempotent read-only revalidation.'
}
finally {
    if (Test-Path -LiteralPath $journalTestRoot -PathType Container) {
        $adminSidForCleanup = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        & takeown.exe /F $journalTestRoot /R /D Y | Out-Null
        & icacls.exe $journalTestRoot /grant ("*{0}:(OI)(CI)F" -f $adminSidForCleanup) /T /C | Out-Null
        Remove-Item -LiteralPath $journalTestRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host '== Verify Production refuses to start without HTTPS network configuration ==' 
Assert-ProductionRequiresHttpsConfiguration

$centralDesktopSettings = Get-Content -LiteralPath (Join-Path $installDirectory 'appsettings.json') -Raw | ConvertFrom-Json
$initialNetwork = (Get-Content -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json') -Raw | ConvertFrom-Json).Network
if ($centralDesktopSettings.Api.BaseUrl -ne [string]$initialNetwork.ApiBaseUrl -or
    $centralDesktopSettings.Api.BaseUrl -notlike 'https://*:5081/*') {
    throw 'The central Desktop shell did not receive the exact verified HTTPS API endpoint.'
}
Write-Host 'PASS: central Desktop shell and API service use the same verified HTTPS endpoint.'

Write-Host '== Verify automatic client discovery, CA trust and client-only installation =='
Invoke-ClientOnlyInstallerTest
Assert-ServiceReady 'after-client-install'
Write-Host '== Prove Public-profile fail-closed behavior and Private-profile recovery =='
Invoke-PublicNetworkFallbackTest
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
Invoke-SystemInstaller 'repair'
Assert-ServiceReady 'repair'
Assert-KeyProvisionedMarker 'repair'
Assert-DatabaseProvisioning 'repair'

Write-Host '== Uninstall and verify key-directory preservation =='
Invoke-SystemUninstaller 'first-uninstall'
Assert-KeyProvisionedMarker 'first-uninstall'
$pgServiceAfterUninstall = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
$connectionFileAfterUninstall = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
if ($null -eq $pgServiceAfterUninstall -or $pgServiceAfterUninstall.Status -ne 'Running' -or
    -not (Test-Path -LiteralPath $connectionFileAfterUninstall -PathType Leaf) -or
    (Get-FileHash -LiteralPath $connectionFileAfterUninstall -Algorithm SHA256).Hash -ne $script:initialRuntimeConnectionHash) {
    throw 'API uninstall removed or changed the central PostgreSQL cluster or protected runtime credential.'
}

Write-Host '== Reinstall after uninstall to prove the existing DPAPI key was preserved =='
# If the key file was deleted, Install-MDGsmApiService.ps1 sees the existing
# directory and fails closed instead of silently provisioning a replacement.
Invoke-SystemInstaller 'post-uninstall-reinstall'
Assert-ServiceReady 'post-uninstall-reinstall'
Assert-KeyProvisionedMarker 'post-uninstall-reinstall'
Assert-DatabaseProvisioning 'post-uninstall-reinstall'
$setupLogAfterReinstall = Join-Path $env:TEMP 'MD-Gsm-ApiServiceSetup.log'
if (-not (Test-Path -LiteralPath $setupLogAfterReinstall -PathType Leaf) -or
    -not (Get-Content -LiteralPath $setupLogAfterReinstall -Raw).Contains('Existing DPAPI key-provisioned marker found; one-time provisioning skipped.')) {
    throw 'Reinstall did not prove that the existing ProgramData key was reused without provisioning.'
}

Write-Host '== Final cleanup of the disposable Windows runner =='
Invoke-SystemUninstaller 'final-cleanup'
foreach ($originalProfile in $script:originalNetworkCategories) {
    Set-NetConnectionProfile -InterfaceIndex $originalProfile.InterfaceIndex -NetworkCategory $originalProfile.NetworkCategory -ErrorAction SilentlyContinue
}
Write-Host 'PASS: Program Files install, service-token owner/DACL/DPAPI validation, scoped HTTPS and certificate trust, concurrent clients, HTTP downgrade rejection, no PostgreSQL network exposure, Running and Stopped rollback restoration, repair, uninstall marker preservation, and post-uninstall reinstall without reprovisioning.'
) {
            $line
        }
    })
    throw ('The O-46 DBA initializer is not idempotent for an already-exact state. ExitCode=' +
        [string]$o46RepeatExitCode + '; SafeDiagnostics=' + ($repeatSafeDiagnostics -join ' | '))
}
Write-Host 'PASS: repeated O-46 DBA invocation performed no role, schema or ACL mutation.'

Write-Host '== Exercise the explicit O-46 protected Journal directory preparer on a disposable InstallationId =='
if (-not (Test-Path -LiteralPath $o46JournalDirectoryTool -PathType Leaf)) {
    throw 'The packaged O-46 Journal directory preparer is missing from the installed application directory.'
}
$journalTestInstallationId = [Guid]::NewGuid()
$journalTestRoot = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\IdentityAccess\O46\Journal') $journalTestInstallationId.ToString('N')
$journalConfirmation = 'CREATE O46 JOURNAL DIRECTORY ON ' + $env:COMPUTERNAME +
    ' FOR ' + $journalTestInstallationId.ToString('D')
try {
    $wrongJournalArgs = @(
        '-NoProfile','-ExecutionPolicy','Bypass','-File',$o46JournalDirectoryTool,
        '-InstallationId',$journalTestInstallationId.ToString('D'),
        '-OperatorConfirmsDesignatedHost',
        '-TypedHostConfirmation','WRONG JOURNAL HOST CONFIRMATION','-Confirm:$false'
    )
    $wrongJournalOutput = & $windowsPowerShell @wrongJournalArgs 2>&1
    if ($LASTEXITCODE -eq 0 -or (Test-Path -LiteralPath $journalTestRoot)) {
        throw 'The O-46 Journal directory preparer accepted an incorrect host confirmation or created a directory before confirmation.'
    }

    $journalArgs = @(
        '-NoProfile','-ExecutionPolicy','Bypass','-File',$o46JournalDirectoryTool,
        '-InstallationId',$journalTestInstallationId.ToString('D'),
        '-OperatorConfirmsDesignatedHost',
        '-TypedHostConfirmation',$journalConfirmation,'-Confirm:$false'
    )
    $journalDirectoryOutput = & $windowsPowerShell @journalArgs 2>&1
    $journalDirectoryExit = $LASTEXITCODE
    if ($journalDirectoryExit -ne 0 -or
        -not (($journalDirectoryOutput -join [Environment]::NewLine) -match 'O46_JOURNAL_DIRECTORY=CREATED_AND_VERIFIED') -or
        -not (Test-Path -LiteralPath (Join-Path $journalTestRoot 'committed') -PathType Container) -or
        -not (Test-Path -LiteralPath (Join-Path $journalTestRoot 'prepared') -PathType Container)) {
        $safeJournalOutput = @($journalDirectoryOutput | ForEach-Object {
            if ($_ -is [System.Management.Automation.ErrorRecord]) {
                'CHILD_ERROR_TYPE=' + $_.Exception.GetType().Name
            }
            elseif ($_ -is [string] -and $_ -match '^(O46_JOURNAL_DIRECTORY=|O46_INSTALLATION_ID=|O46_SERVICE_SID=|O46_CNG_KEYS=|O46_TPM_NV=|O46_RUNTIME=|O46_JOURNAL_ERROR_TYPE=|O46_JOURNAL_ERROR_MESSAGE=)') {
                [string]$_
            }
        })
        throw ('The O-46 Journal directory preparer failed in disposable Windows CI. ExitCode=' +
            [string]$journalDirectoryExit + '; SafeDiagnostics=' + ($safeJournalOutput -join ' | '))
    }

    $repeatJournalOutput = & $windowsPowerShell @journalArgs 2>&1
    if ($LASTEXITCODE -ne 0 -or
        -not (($repeatJournalOutput -join [Environment]::NewLine) -match 'O46_JOURNAL_DIRECTORY=ALREADY_EXACT')) {
        throw 'The O-46 Journal directory preparer did not verify an already-exact directory without repair.'
    }

    Write-Host 'PASS: explicit O-46 Journal directory preparer enforced typed confirmation, exact Service/SYSTEM DACL, inherited committed/prepared ACLs and idempotent read-only revalidation.'
}
finally {
    if (Test-Path -LiteralPath $journalTestRoot -PathType Container) {
        $adminSidForCleanup = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        & takeown.exe /F $journalTestRoot /R /D Y | Out-Null
        & icacls.exe $journalTestRoot /grant ("*{0}:(OI)(CI)F" -f $adminSidForCleanup) /T /C | Out-Null
        Remove-Item -LiteralPath $journalTestRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host '== Verify Production refuses to start without HTTPS network configuration ==' 
Assert-ProductionRequiresHttpsConfiguration

$centralDesktopSettings = Get-Content -LiteralPath (Join-Path $installDirectory 'appsettings.json') -Raw | ConvertFrom-Json
$initialNetwork = (Get-Content -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json') -Raw | ConvertFrom-Json).Network
if ($centralDesktopSettings.Api.BaseUrl -ne [string]$initialNetwork.ApiBaseUrl -or
    $centralDesktopSettings.Api.BaseUrl -notlike 'https://*:5081/*') {
    throw 'The central Desktop shell did not receive the exact verified HTTPS API endpoint.'
}
Write-Host 'PASS: central Desktop shell and API service use the same verified HTTPS endpoint.'

Write-Host '== Verify automatic client discovery, CA trust and client-only installation =='
Invoke-ClientOnlyInstallerTest
Assert-ServiceReady 'after-client-install'
Write-Host '== Prove Public-profile fail-closed behavior and Private-profile recovery =='
Invoke-PublicNetworkFallbackTest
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
Invoke-SystemInstaller 'repair'
Assert-ServiceReady 'repair'
Assert-KeyProvisionedMarker 'repair'
Assert-DatabaseProvisioning 'repair'

Write-Host '== Uninstall and verify key-directory preservation =='
Invoke-SystemUninstaller 'first-uninstall'
Assert-KeyProvisionedMarker 'first-uninstall'
$pgServiceAfterUninstall = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
$connectionFileAfterUninstall = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
if ($null -eq $pgServiceAfterUninstall -or $pgServiceAfterUninstall.Status -ne 'Running' -or
    -not (Test-Path -LiteralPath $connectionFileAfterUninstall -PathType Leaf) -or
    (Get-FileHash -LiteralPath $connectionFileAfterUninstall -Algorithm SHA256).Hash -ne $script:initialRuntimeConnectionHash) {
    throw 'API uninstall removed or changed the central PostgreSQL cluster or protected runtime credential.'
}

Write-Host '== Reinstall after uninstall to prove the existing DPAPI key was preserved =='
# If the key file was deleted, Install-MDGsmApiService.ps1 sees the existing
# directory and fails closed instead of silently provisioning a replacement.
Invoke-SystemInstaller 'post-uninstall-reinstall'
Assert-ServiceReady 'post-uninstall-reinstall'
Assert-KeyProvisionedMarker 'post-uninstall-reinstall'
Assert-DatabaseProvisioning 'post-uninstall-reinstall'
$setupLogAfterReinstall = Join-Path $env:TEMP 'MD-Gsm-ApiServiceSetup.log'
if (-not (Test-Path -LiteralPath $setupLogAfterReinstall -PathType Leaf) -or
    -not (Get-Content -LiteralPath $setupLogAfterReinstall -Raw).Contains('Existing DPAPI key-provisioned marker found; one-time provisioning skipped.')) {
    throw 'Reinstall did not prove that the existing ProgramData key was reused without provisioning.'
}

Write-Host '== Final cleanup of the disposable Windows runner =='
Invoke-SystemUninstaller 'final-cleanup'
foreach ($originalProfile in $script:originalNetworkCategories) {
    Set-NetConnectionProfile -InterfaceIndex $originalProfile.InterfaceIndex -NetworkCategory $originalProfile.NetworkCategory -ErrorAction SilentlyContinue
}
Write-Host 'PASS: Program Files install, service-token owner/DACL/DPAPI validation, scoped HTTPS and certificate trust, concurrent clients, HTTP downgrade rejection, no PostgreSQL network exposure, Running and Stopped rollback restoration, repair, uninstall marker preservation, and post-uninstall reinstall without reprovisioning.'
) { $_ }
            elseif ($_ -is [System.Management.Automation.ErrorRecord]) { 'PS51_HOST_ERROR=' + $_.Exception.GetType().Name }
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
    $provisionerPath = Join-Path $repositoryRoot 'installer\Provision-MDGsmCentralDatabase.ps1'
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

    $source = Get-Content -LiteralPath $provisionerPath -Raw
    if ($source -match '(?i)Invoke-WebRequest|get\.enterprisedb\.com|MDGsmPgSvc|ServicePassword') {
        throw 'The end-user PostgreSQL provisioner still contains an online download or product-owned Windows password account path.'
    }
    if ($source -notmatch 'PostgreSqlArchivePath' -or
        $source -notmatch 'ProvisioningSqlDirectory' -or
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
    Write-Host 'PASS: offline PostgreSQL archive SHA-256, EDB binary set, bundled SQL templates and no target-host downloader.'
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

function Invoke-SystemInstaller([string] $Phase) {
    $log = Join-Path $env:TEMP ("MD-Gsm-Setup-" + $Phase + ".log")
    if (Test-Path -LiteralPath $log) { Remove-Item -LiteralPath $log -Force }
    $arguments = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /DIR="' +
        $installDirectory + '" /LOG="' + $log + '"'
    $process = Start-Process -FilePath $resolvedInstaller -ArgumentList $arguments -Wait -PassThru
    if ($null -eq $process -or $process.ExitCode -ne 0) {
        $tail = if (Test-Path -LiteralPath $log) {
            (Get-Content -LiteralPath $log -Tail 80) -join [Environment]::NewLine
        } else {
            'Inno Setup did not create an installation log.'
        }
        $code = if ($null -eq $process) { 'no-process-result' } else { [string]$process.ExitCode }
        $diagnostics = ''
        try {
            $diagnostics = Get-ServiceFailureDiagnostics $Phase
        } catch {
            $diagnostics = "Could not collect service setup diagnostics: " + $_.Exception.ToString()
        }
        throw ("Installer phase '" + $Phase + "' failed with exit code " + $code + "." +
            [Environment]::NewLine + $tail +
            [Environment]::NewLine + "=== PREPARE / SERVICE SETUP DIAGNOSTICS ===" +
            [Environment]::NewLine + $diagnostics)
    }
    if (-not (Test-Path -LiteralPath $log -PathType Leaf)) {
        throw "Installer phase '$Phase' returned success without an Inno Setup log."
    }
    Write-Host ("PASS: installer phase '" + $Phase + "' completed with exit code " + $process.ExitCode)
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

function Assert-ServiceReady([string] $Phase) {
    $service = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
    if ($null -eq $service -or $service.State -ne 'Running') {
        $diagnostics = Get-ServiceFailureDiagnostics $Phase
        Write-Host ("SERVICE FAILURE DIAGNOSTICS after phase '$Phase':" + [Environment]::NewLine + $diagnostics)
        throw "MDGsmApi is not running after phase '$Phase'. See service state, exit codes, SCM/.NET events, and installer log above."
    }
    if ($service.StartName -ne 'NT AUTHORITY\LocalService') {
        $diagnostics = Get-ServiceFailureDiagnostics $Phase
        Write-Host ("SERVICE IDENTITY DIAGNOSTICS after phase '$Phase':" + [Environment]::NewLine + $diagnostics)
        throw "MDGsmApi is not running as LocalService after phase '$Phase'."
    }

    try {
        $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
        if (-not (Test-Path -LiteralPath $networkConfigPath -PathType Leaf)) {
            throw 'The machine-local HTTPS network configuration is missing.'
        }
        $networkConfig = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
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
            ([string]$network.RootCaThumbprint -replace '[^0-9A-Fa-f]', '').Length -ne 40 -or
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

        $firewallRule = Get-NetFirewallRule -Name 'MDGsmApiHttps5081' -ErrorAction SilentlyContinue
        if ([bool]$network.RemoteAccessEnabled) {
            if ($null -eq $firewallRule -or $firewallRule.Enabled -ne 'True' -or
                $network.BindAddress -in @('127.0.0.1', '::1') -or
                [string]::IsNullOrWhiteSpace([string]$network.NetworkCidr)) {
                throw 'Remote HTTPS is enabled without an exact private-interface and CIDR-scoped firewall rule.'
            }
            $addressFilter = @(Get-NetFirewallAddressFilter -AssociatedNetFirewallRule $firewallRule)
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
            $interfaceFilter = Get-NetFirewallInterfaceFilter -AssociatedNetFirewallRule $firewallRule
            if (-not (@($interfaceFilter.InterfaceAlias) -contains [string]$network.InterfaceAlias)) {
                throw 'The HTTPS firewall rule is not restricted to the detected Windows network interface.'
            }
            $portFilter = Get-NetFirewallPortFilter -AssociatedNetFirewallRule $firewallRule
            if ([int]$portFilter.LocalPort -ne 5081 -or $portFilter.Protocol -ne 'TCP') {
                throw 'The HTTPS firewall rule is not limited to TCP 5081.'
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
    foreach ($required in @($psql, $statePath, $adminSecretPath, $connectionFile, $o46DbaTool)) {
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
        [string]$state.PostgreSqlSystemIdentifier -notmatch '^\d{10,20}$') {
        throw "The central PostgreSQL state does not record the approved ready identity and immutable cluster system identifier after '$Phase'."
    }
    # Hash the protected connection blob itself; never hash the uninitialized local variable.
    $connectionHash = (Get-FileHash -LiteralPath $connectionFile -Algorithm SHA256).Hash
    if ($null -eq $script:initialRuntimeConnectionHash) {
        $script:initialRuntimeConnectionHash = $connectionHash
    } elseif ($connectionHash -ne $script:initialRuntimeConnectionHash) {
        throw "The protected API database credential changed during '$Phase'; Repair/Reinstall must preserve it."
    }

    $adminBundle = (Unprotect-TestSecret $adminSecretPath) | ConvertFrom-Json
    $connectionString = Unprotect-TestSecret $connectionFile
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
        $migrationHistory = & $psql -X -w -h 127.0.0.1 -p ([string]$state.Port) -U postgres -d mdgsm -t -A -c "SELECT count(*) FROM pg_tables WHERE schemaname='public' AND tablename='mdgsm_migration_history';"
        if ($LASTEXITCODE -ne 0 -or "$migrationHistory".Trim() -ne '0') {
            throw 'Installer unexpectedly applied application schema migrations.'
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
        $adminPassword = $null
        $connectionString = $null
        $adminBundle = $null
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
    Write-Host ("PASS: PostgreSQL 18.7 identity, dedicated service SID, exact data-root/data-directory DACLs, loopback-only listener, API LOGIN/membership, protected secret preservation, read-only catalog export and no schema migrations verified after '$Phase'.")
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
    try {
        $config = $originalConfig | ConvertFrom-Json
        $config.Network.CertificateThumbprint = $Thumbprint
        [System.IO.File]::WriteAllText($temporaryConfig, ($config | ConvertTo-Json -Depth 8), [System.Text.UTF8Encoding]::new($false))
        Move-Item -LiteralPath $temporaryConfig -Destination $networkConfigPath -Force

        $apiExe = Join-Path $env:ProgramFiles 'MD-Gsm\Api\MDGsm.Api.exe'
        $process = Start-Process -FilePath $apiExe -PassThru -RedirectStandardOutput $log -RedirectStandardError ($log + '.err')
        if (-not $process.WaitForExit(12000)) {
            Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
            throw "The API accepted $Label and continued starting instead of rejecting its TLS certificate configuration."
        }

        $combinedOutput = ''
        if (Test-Path -LiteralPath $log) { $combinedOutput += Get-Content -LiteralPath $log -Raw }
        if (Test-Path -LiteralPath ($log + '.err')) { $combinedOutput += Get-Content -LiteralPath ($log + '.err') -Raw }
        if ($process.ExitCode -eq 0 -or $combinedOutput -notlike ('*' + $ExpectedText + '*')) {
            throw ("API TLS certificate loader did not fail closed for " + $Label + ". ExitCode=" + $process.ExitCode + "; output=" + $combinedOutput)
        }
        Write-Host ("PASS: API startup rejected " + $Label + " before opening its HTTPS listener.")
    } finally {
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

    Stop-Service -Name $serviceName -Force
    $deadline = (Get-Date).AddSeconds(30)
    do {
        Start-Sleep -Milliseconds 500
        $service = Get-Service -Name $serviceName
    } while ($service.Status -ne 'Stopped' -and (Get-Date) -lt $deadline)
    if ($service.Status -ne 'Stopped') {
        throw 'Could not stop the API before the production no-network-config test.'
    }

    try {
        Move-Item -LiteralPath $networkConfigPath -Destination $hiddenConfigPath -Force
        $env:ASPNETCORE_ENVIRONMENT = 'Production'
        $env:DOTNET_ENVIRONMENT = 'Production'
        $process = Start-Process -FilePath $apiExe -PassThru -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
        if (-not $process.WaitForExit(12000)) {
            Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
            throw 'The Production API continued running when its HTTPS network configuration was absent.'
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
        Write-Host 'PASS: Production API refuses to start without machine-local HTTPS configuration; no HTTP or HTTPS listener remains.'
    } finally {
        if (Test-Path -LiteralPath $hiddenConfigPath) {
            Move-Item -LiteralPath $hiddenConfigPath -Destination $networkConfigPath -Force
        }
        if ($null -eq $oldEnvironment) { Remove-Item Env:ASPNETCORE_ENVIRONMENT -ErrorAction SilentlyContinue }
        else { $env:ASPNETCORE_ENVIRONMENT = $oldEnvironment }
        if ($null -eq $oldDotnetEnvironment) { Remove-Item Env:DOTNET_ENVIRONMENT -ErrorAction SilentlyContinue }
        else { $env:DOTNET_ENVIRONMENT = $oldDotnetEnvironment }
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
        throw ("Network provisioner failed during " + $Label + " (exit " + $exitCode + ")." +
            [Environment]::NewLine + ($output -join [Environment]::NewLine))
    }
    Write-Host ("PASS: automatic network provisioner completed during " + $Label + ".")
}

function Invoke-PublicNetworkFallbackTest {
    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $before = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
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

        $fallback = (Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json).Network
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

    $restored = (Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json).Network
    if (-not [bool]$restored.RemoteAccessEnabled -or
        $restored.BindAddress -ne [string]$before.Network.BindAddress -or
        $restored.NetworkCidr -ne [string]$before.Network.NetworkCidr -or
        -not (Test-Path -LiteralPath (Join-Path $env:PUBLIC 'Documents\MD-Gsm-Client-Connection.mdgsm.json'))) {
        throw 'The installer did not restore the original scoped HTTPS configuration after returning to a Private network.'
    }
    Assert-ServiceReady 'private-profile-recovery'
}
function Invoke-ClientOnlyInstallerTest {
    $apiServiceBefore = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction SilentlyContinue
    $postgresServiceBefore = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
    if ($null -eq $apiServiceBefore -or $apiServiceBefore.State -ne 'Running' -or
        $null -eq $postgresServiceBefore -or $postgresServiceBefore.Status -ne 'Running') {
        throw 'The central API and PostgreSQL must be running before the client-only installation test.'
    }

    $networkConfigPath = Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json'
    $network = (Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json).Network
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

function Invoke-LegacyStateResumeRegression {
    Write-Host '== Regression: recover initdb-complete PostgreSQL from legacy State without the identifier property =='
    $provisioningRoot = Join-Path $env:ProgramData 'MD-Gsm\Provisioning'
    $dataDirectory = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18') 'data'
    $statePath = Join-Path (Join-Path $provisioningRoot 'PostgreSQL') 'cluster-state.json'
    $archivePath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\artifacts\dependencies\postgresql-18.7-2-windows-x64-binaries.zip'))
    $provisionerPath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\installer\Provision-MDGsmCentralDatabase.ps1'))
    $sourceSqlDirectory = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\database\provisioning'))
    $interruptedSqlDirectory = Join-Path $env:TEMP ('MDGsm-Interrupted-SQL-' + [Guid]::NewGuid().ToString('N'))
    if ((Test-Path -LiteralPath $provisioningRoot) -or (Test-Path -LiteralPath $dataDirectory) -or
        (Test-Path -LiteralPath (Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18'))) {
        throw 'Legacy-state resume regression requires a clean disposable Windows runner.'
    }
    foreach ($requiredPath in @($archivePath, $provisionerPath, (Join-Path $sourceSqlDirectory '0000-create-database.sql'))) {
        if (-not (Test-Path -LiteralPath $requiredPath -PathType Leaf)) { throw ('A required regression input is missing: ' + $requiredPath) }
    }
    New-Item -ItemType Directory -Path $interruptedSqlDirectory -Force | Out-Null
    Copy-Item -Path (Join-Path $sourceSqlDirectory '*') -Destination $interruptedSqlDirectory -Force
    Remove-Item -LiteralPath (Join-Path $interruptedSqlDirectory '0000-create-database.sql') -Force
    try {
        # The missing CREATE DATABASE template interrupts provisioning only after
        # EDB extraction, service creation and successful initdb.
        $interruptedArguments = @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$provisionerPath,
            '-InstallDirectory',$installDirectory,'-PostgreSqlArchivePath',$archivePath,'-ProvisioningSqlDirectory',$interruptedSqlDirectory)
        $interruptedOutput = & $powerShell51 @interruptedArguments 2>&1
        $interruptedExitCode = $LASTEXITCODE
        if ($interruptedExitCode -eq 0) { throw 'The interrupted provisioning fixture unexpectedly completed without its required SQL template.' }
        $interruptedDiagnostic = @($interruptedOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
        if ($interruptedDiagnostic -notmatch '(?i)0000-create-database\.sql') {
            throw ('Provisioning stopped for an unexpected reason before the intended post-initdb interruption: ' + $interruptedDiagnostic)
        }
        if (-not (Test-Path -LiteralPath $statePath -PathType Leaf) -or
            -not (Test-Path -LiteralPath (Join-Path $dataDirectory 'PG_VERSION') -PathType Leaf)) {
            throw 'The interruption did not leave the expected state file and initialized PostgreSQL data directory.'
        }
        $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        if ($state.Status -ne 'provisioning' -or [string]::IsNullOrWhiteSpace([string]$state.PostgreSqlSystemIdentifier)) {
            throw 'The interruption fixture must leave a provisioning State with the first-run system identifier recorded.'
        }
        $systemIdentifierBefore = Get-TestPostgreSqlSystemIdentifier $dataDirectory
        if ([string]$state.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore) {
            throw 'The saved State identifier does not match pg_controldata before legacy-state recovery.'
        }
        # Recreate the historical JSON shape: property absent, not merely null.
        $legacyState = [ordered]@{}
        foreach ($property in $state.PSObject.Properties) {
            if ($property.Name -cne 'PostgreSqlSystemIdentifier' -and
                $property.Name -cne 'RuntimeIdentityVerifiedAtUtc') {
                $legacyState[$property.Name] = $property.Value
            }
        }
        [System.IO.File]::WriteAllText($statePath, ($legacyState | ConvertTo-Json -Depth 6), [System.Text.UTF8Encoding]::new($false))
        $legacyRoundTrip = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        if ($null -ne $legacyRoundTrip.PSObject.Properties['PostgreSqlSystemIdentifier'] -or
            $null -ne $legacyRoundTrip.PSObject.Properties['RuntimeIdentityVerifiedAtUtc']) {
            throw 'The regression fixture still contains a field added after the legacy State shape was created.'
        }
        $resumeArguments = @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$provisionerPath,
            '-InstallDirectory',$installDirectory,'-PostgreSqlArchivePath',$archivePath,'-ProvisioningSqlDirectory',$sourceSqlDirectory)
        $resumeOutput = & $powerShell51 @resumeArguments 2>&1
        $resumeExitCode = $LASTEXITCODE
        if ($resumeExitCode -ne 0) {
            throw ('Provisioner could not resume a valid initdb-complete legacy State: ' +
                (@($resumeOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine))
        }
        $resumedState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        $systemIdentifierAfter = Get-TestPostgreSqlSystemIdentifier $dataDirectory
        if ($resumedState.Status -ne 'ready' -or [string]$resumedState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore -or
            [string]::IsNullOrWhiteSpace([string]$resumedState.RuntimeIdentityVerifiedAtUtc) -or
            $systemIdentifierAfter -cne $systemIdentifierBefore) {
            throw 'Legacy State resume did not preserve and persist the exact original on-disk PostgreSQL cluster identity.'
        }
        if (-not (Test-Path -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi') -PathType Leaf)) {
            throw 'Legacy State resume did not complete the protected API database connection credential.'
        }
        Write-Host ('PASS: legacy State missing PostgreSqlSystemIdentifier resumed the existing cluster; pg_controldata ID remained ' + $systemIdentifierBefore + '; initdb was not rerun.')
    }
    finally { Remove-Item -LiteralPath $interruptedSqlDirectory -Recurse -Force -ErrorAction SilentlyContinue }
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
    if ($beforeState.Status -ne 'ready' -or [string]$beforeState.PostgreSqlSystemIdentifier -cne $systemIdentifierBefore) {
        throw 'Database-phase failure precondition is not a complete, identity-bound PostgreSQL cluster.'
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
        $systemIdentifierAfter -cne $systemIdentifierBefore -or $connectionHashAfter -cne $connectionHashBefore) {
        throw 'Database-phase rollback did not preserve the PostgreSQL service, cluster identity, ready State and protected API credential for retry.'
    }
    Write-Host 'PASS: injected Database phase failure returned nonzero, copied no Desktop/API/uninstaller files, left no API service, and preserved the ready PostgreSQL cluster and secret for retry.'
}

Invoke-LegacyStateResumeRegression
Invoke-DatabasePhaseFailureRegression
Write-Host '== Initial system-wide installation / retry after controlled Database failure =='
Invoke-SystemInstaller 'initial-install'

if (-not (Test-Path -LiteralPath (Join-Path $installDirectory 'MDGsm.Desktop.exe') -PathType Leaf)) {
    throw 'Desktop executable is not under Program Files\MD-Gsm.'
}
if (-not (Test-Path -LiteralPath (Join-Path $installDirectory 'Api\MDGsm.Api.exe') -PathType Leaf)) {
    throw 'API executable is not under Program Files\MD-Gsm\Api.'
}
Assert-KeyProvisionedMarker 'initial-install'

# The setup identity must not read the file. The installer itself verifies the
# exact file and directory DACLs before starting the service; service startup
# validates successful DPAPI unprotection under NT SERVICE\MDGsmApi.
Assert-ServiceReady 'initial-install'
Assert-DatabaseProvisioning 'initial-install'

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

$wrongHostOutput = & $windowsPowerShell -NoProfile -ExecutionPolicy Bypass -File $o46DbaTool -OperatorConfirmsDesignatedCentralHost -ExpectedSystemIdentifier '0000000000' -TypedHostConfirmation $o46Confirmation -Confirm:$false 2>&1
if ($LASTEXITCODE -eq 0) {
    throw 'The O-46 DBA initializer accepted an unexpected PostgreSQL system identifier.'
}
$wrongConfirmationOutput = & $windowsPowerShell -NoProfile -ExecutionPolicy Bypass -File $o46DbaTool -OperatorConfirmsDesignatedCentralHost -ExpectedSystemIdentifier ([string]$initialClusterState.PostgreSqlSystemIdentifier) -TypedHostConfirmation 'WRONG HOST CONFIRMATION PHRASE' -Confirm:$false 2>&1
if ($LASTEXITCODE -eq 0) {
    throw 'The O-46 DBA initializer accepted an incorrect typed target-host confirmation.'
}

$o46DbaOutput = & $windowsPowerShell -NoProfile -ExecutionPolicy Bypass -File $o46DbaTool -OperatorConfirmsDesignatedCentralHost -ExpectedSystemIdentifier ([string]$initialClusterState.PostgreSqlSystemIdentifier) -TypedHostConfirmation $o46Confirmation -Confirm:$false 2>&1
$o46DbaExitCode = $LASTEXITCODE
if ($o46DbaExitCode -ne 0 -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'O46_STATE=EXACT') -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'O46_CHANGE=APPLIED_BY_EXPLICIT_LOCAL_DBA_OPERATION') -or
    -not (($o46DbaOutput -join [Environment]::NewLine) -match 'MIGRATIONS_0010_0017=NOT_APPLIED')) {
    $safeO46Diagnostics = @($o46DbaOutput | ForEach-Object {
        if ($_ -is [System.Management.Automation.ErrorRecord]) {
            $safeMessage = [string]$_.Exception.Message
            $sqlStateMatch = [regex]::Match(
                $safeMessage,
                '(?im)(?:SQL\s*STATE|SQLSTATE)\s*[:=]?\s*([0-9A-Z]{5})|^\s*(?:ERROR|FATAL|PANIC):\s*([0-9A-Z]{5})\b')
            $sqlState = if ($sqlStateMatch.Success) {
                if ($sqlStateMatch.Groups[1].Success) { $sqlStateMatch.Groups[1].Value.ToUpperInvariant() }
                else { $sqlStateMatch.Groups[2].Value.ToUpperInvariant() }
            } else { 'UNAVAILABLE' }
            $categoryMatch = [regex]::Match($safeMessage, '(?i)category=([A-Z_]+)')
            $category = if ($categoryMatch.Success) { $categoryMatch.Groups[1].Value } else { 'UNCLASSIFIED' }
            $stageMatch = [regex]::Match($safeMessage, '(?i)O46_STAGE=([A-Z0-9_]{1,64})')
            $stage = if ($stageMatch.Success) { $stageMatch.Groups[1].Value.ToUpperInvariant() } else { 'UNAVAILABLE' }
            'CHILD_ERROR_RECORD=' + $_.Exception.GetType().Name +
                ';FQID=' + [string]$_.FullyQualifiedErrorId +
                ';STAGE=' + $stage + ';SQLSTATE=' + $sqlState + ';CATEGORY=' + $category
        }
        elseif ($_ -is [string] -and $_ -match '^(O46_STATE=|O46_STAGE=|POSTGRESQL_SYSTEM_IDENTIFIER=|O46_CHANGE=|MIGRATIONS_0010_0017=|ROUTINES=|PRODUCT_RUNTIME=|O46_ERROR_TYPE=|O46_SQLSTATE=|O46_ERROR_CATEGORY=|O46_STDERR_LINES=|O46_STDERR_SHA256=|NOTE=)') {
            [string]$_
        }
        elseif ($null -ne $_) {
            'CHILD_OUTPUT_TYPE=' + $_.GetType().FullName
        }
    })
    throw ('The explicit O-46 local DBA operation failed or returned an unexpected result in the disposable PostgreSQL cluster. ExitCode=' +
        [string]$o46DbaExitCode + '; OutputCount=' + [string]@($o46DbaOutput).Count +
        '; SafeDiagnostics=' + ($safeO46Diagnostics -join ' | '))
}
Write-Host 'PASS: explicit O-46 DBA operation created only the two NOLOGIN roles, schema, USAGE and SET-only API membership in disposable PostgreSQL.'
Assert-DatabaseProvisioning 'after-o46-local-dba-operation'

$o46RepeatOutput = & $windowsPowerShell -NoProfile -ExecutionPolicy Bypass -File $o46DbaTool -OperatorConfirmsDesignatedCentralHost -ExpectedSystemIdentifier ([string]$initialClusterState.PostgreSqlSystemIdentifier) -TypedHostConfirmation $o46Confirmation -Confirm:$false 2>&1
if ($LASTEXITCODE -ne 0 -or -not (($o46RepeatOutput -join [Environment]::NewLine) -match 'O46_CHANGE=NO_OP_ALREADY_EXACT')) {
    throw 'The O-46 DBA initializer is not idempotent for an already-exact state.'
}
Write-Host 'PASS: repeated O-46 DBA invocation performed no role, schema or ACL mutation.'

Write-Host '== Exercise the explicit O-46 protected Journal directory preparer on a disposable InstallationId =='
if (-not (Test-Path -LiteralPath $o46JournalDirectoryTool -PathType Leaf)) {
    throw 'The packaged O-46 Journal directory preparer is missing from the installed application directory.'
}
$journalTestInstallationId = [Guid]::NewGuid()
$journalTestRoot = Join-Path (Join-Path $env:ProgramData 'MD-Gsm\IdentityAccess\O46\Journal') $journalTestInstallationId.ToString('N')
$journalConfirmation = 'CREATE O46 JOURNAL DIRECTORY ON ' + $env:COMPUTERNAME +
    ' FOR ' + $journalTestInstallationId.ToString('D')
try {
    $wrongJournalArgs = @(
        '-NoProfile','-ExecutionPolicy','Bypass','-File',$o46JournalDirectoryTool,
        '-InstallationId',$journalTestInstallationId.ToString('D'),
        '-OperatorConfirmsDesignatedHost',
        '-TypedHostConfirmation','WRONG JOURNAL HOST CONFIRMATION','-Confirm:$false'
    )
    $wrongJournalOutput = & $windowsPowerShell @wrongJournalArgs 2>&1
    if ($LASTEXITCODE -eq 0 -or (Test-Path -LiteralPath $journalTestRoot)) {
        throw 'The O-46 Journal directory preparer accepted an incorrect host confirmation or created a directory before confirmation.'
    }

    $journalArgs = @(
        '-NoProfile','-ExecutionPolicy','Bypass','-File',$o46JournalDirectoryTool,
        '-InstallationId',$journalTestInstallationId.ToString('D'),
        '-OperatorConfirmsDesignatedHost',
        '-TypedHostConfirmation',$journalConfirmation,'-Confirm:$false'
    )
    $journalDirectoryOutput = & $windowsPowerShell @journalArgs 2>&1
    $journalDirectoryExit = $LASTEXITCODE
    if ($journalDirectoryExit -ne 0 -or
        -not (($journalDirectoryOutput -join [Environment]::NewLine) -match 'O46_JOURNAL_DIRECTORY=CREATED_AND_VERIFIED') -or
        -not (Test-Path -LiteralPath (Join-Path $journalTestRoot 'committed') -PathType Container) -or
        -not (Test-Path -LiteralPath (Join-Path $journalTestRoot 'prepared') -PathType Container)) {
        $safeJournalOutput = @($journalDirectoryOutput | ForEach-Object {
            if ($_ -is [System.Management.Automation.ErrorRecord]) {
                'CHILD_ERROR_TYPE=' + $_.Exception.GetType().Name
            }
            elseif ($_ -is [string] -and $_ -match '^(O46_JOURNAL_DIRECTORY=|O46_INSTALLATION_ID=|O46_SERVICE_SID=|O46_CNG_KEYS=|O46_TPM_NV=|O46_RUNTIME=|O46_JOURNAL_ERROR_TYPE=|O46_JOURNAL_ERROR_MESSAGE=)') {
                [string]$_
            }
        })
        throw ('The O-46 Journal directory preparer failed in disposable Windows CI. ExitCode=' +
            [string]$journalDirectoryExit + '; SafeDiagnostics=' + ($safeJournalOutput -join ' | '))
    }

    $repeatJournalOutput = & $windowsPowerShell @journalArgs 2>&1
    if ($LASTEXITCODE -ne 0 -or
        -not (($repeatJournalOutput -join [Environment]::NewLine) -match 'O46_JOURNAL_DIRECTORY=ALREADY_EXACT')) {
        throw 'The O-46 Journal directory preparer did not verify an already-exact directory without repair.'
    }

    Write-Host 'PASS: explicit O-46 Journal directory preparer enforced typed confirmation, exact Service/SYSTEM DACL, inherited committed/prepared ACLs and idempotent read-only revalidation.'
}
finally {
    if (Test-Path -LiteralPath $journalTestRoot -PathType Container) {
        $adminSidForCleanup = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        & takeown.exe /F $journalTestRoot /R /D Y | Out-Null
        & icacls.exe $journalTestRoot /grant ("*{0}:(OI)(CI)F" -f $adminSidForCleanup) /T /C | Out-Null
        Remove-Item -LiteralPath $journalTestRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host '== Verify Production refuses to start without HTTPS network configuration ==' 
Assert-ProductionRequiresHttpsConfiguration

$centralDesktopSettings = Get-Content -LiteralPath (Join-Path $installDirectory 'appsettings.json') -Raw | ConvertFrom-Json
$initialNetwork = (Get-Content -LiteralPath (Join-Path $env:ProgramData 'MD-Gsm\Network\api-network.json') -Raw | ConvertFrom-Json).Network
if ($centralDesktopSettings.Api.BaseUrl -ne [string]$initialNetwork.ApiBaseUrl -or
    $centralDesktopSettings.Api.BaseUrl -notlike 'https://*:5081/*') {
    throw 'The central Desktop shell did not receive the exact verified HTTPS API endpoint.'
}
Write-Host 'PASS: central Desktop shell and API service use the same verified HTTPS endpoint.'

Write-Host '== Verify automatic client discovery, CA trust and client-only installation =='
Invoke-ClientOnlyInstallerTest
Assert-ServiceReady 'after-client-install'
Write-Host '== Prove Public-profile fail-closed behavior and Private-profile recovery =='
Invoke-PublicNetworkFallbackTest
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
Invoke-SystemInstaller 'repair'
Assert-ServiceReady 'repair'
Assert-KeyProvisionedMarker 'repair'
Assert-DatabaseProvisioning 'repair'

Write-Host '== Uninstall and verify key-directory preservation =='
Invoke-SystemUninstaller 'first-uninstall'
Assert-KeyProvisionedMarker 'first-uninstall'
$pgServiceAfterUninstall = Get-Service -Name 'MDGsmPostgreSQL18' -ErrorAction SilentlyContinue
$connectionFileAfterUninstall = Join-Path $env:ProgramData 'MD-Gsm\Secrets\Api\database-connection.dpapi'
if ($null -eq $pgServiceAfterUninstall -or $pgServiceAfterUninstall.Status -ne 'Running' -or
    -not (Test-Path -LiteralPath $connectionFileAfterUninstall -PathType Leaf) -or
    (Get-FileHash -LiteralPath $connectionFileAfterUninstall -Algorithm SHA256).Hash -ne $script:initialRuntimeConnectionHash) {
    throw 'API uninstall removed or changed the central PostgreSQL cluster or protected runtime credential.'
}

Write-Host '== Reinstall after uninstall to prove the existing DPAPI key was preserved =='
# If the key file was deleted, Install-MDGsmApiService.ps1 sees the existing
# directory and fails closed instead of silently provisioning a replacement.
Invoke-SystemInstaller 'post-uninstall-reinstall'
Assert-ServiceReady 'post-uninstall-reinstall'
Assert-KeyProvisionedMarker 'post-uninstall-reinstall'
Assert-DatabaseProvisioning 'post-uninstall-reinstall'
$setupLogAfterReinstall = Join-Path $env:TEMP 'MD-Gsm-ApiServiceSetup.log'
if (-not (Test-Path -LiteralPath $setupLogAfterReinstall -PathType Leaf) -or
    -not (Get-Content -LiteralPath $setupLogAfterReinstall -Raw).Contains('Existing DPAPI key-provisioned marker found; one-time provisioning skipped.')) {
    throw 'Reinstall did not prove that the existing ProgramData key was reused without provisioning.'
}

Write-Host '== Final cleanup of the disposable Windows runner =='
Invoke-SystemUninstaller 'final-cleanup'
foreach ($originalProfile in $script:originalNetworkCategories) {
    Set-NetConnectionProfile -InterfaceIndex $originalProfile.InterfaceIndex -NetworkCategory $originalProfile.NetworkCategory -ErrorAction SilentlyContinue
}
Write-Host 'PASS: Program Files install, service-token owner/DACL/DPAPI validation, scoped HTTPS and certificate trust, concurrent clients, HTTP downgrade rejection, no PostgreSQL network exposure, Running and Stopped rollback restoration, repair, uninstall marker preservation, and post-uninstall reinstall without reprovisioning.'
