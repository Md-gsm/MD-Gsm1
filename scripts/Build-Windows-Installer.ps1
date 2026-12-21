[CmdletBinding()]
param(
    [switch] $SkipTests,
    [string] $InnoSetupPath
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$solution = Join-Path $repoRoot 'MDGsm.sln'
$desktopProject = Join-Path $repoRoot 'src\Host\Desktop\MDGsm.Desktop.csproj'
$apiProject = Join-Path $repoRoot 'src\Host\Api\MDGsm.Api.csproj'
$migratorProject = Join-Path $repoRoot 'tools\MDGsm.DbMigrator\MDGsm.DbMigrator.csproj'
$publishRoot = Join-Path $repoRoot 'artifacts\windows-publish'
$desktopPublishDir = Join-Path $publishRoot 'desktop'
$apiPublishDir = Join-Path $publishRoot 'api'
$migratorPublishDir = Join-Path $publishRoot 'migrator'
$migratorExe = Join-Path $migratorPublishDir 'MDGsm.DbMigrator.exe'
$outputDir = Join-Path $repoRoot 'artifacts\installer'
$dependenciesDir = Join-Path $repoRoot 'artifacts\dependencies'
$postgreSqlArchiveName = 'postgresql-18.7-2-windows-x64-binaries.zip'
$postgreSqlArchiveUrl = 'https://get.enterprisedb.com/postgresql/' + $postgreSqlArchiveName
$expectedPostgreSqlArchiveSha256 = '74f3740a2e7844118857f297c2067d226f8f2b0652de96022ce54bb27cd60a79'
$postgreSqlArchivePath = Join-Path $dependenciesDir $postgreSqlArchiveName
$vcRedistName = 'vc_redist.x64.exe'
$vcRedistUrl = 'https://aka.ms/vc14/vc_redist.x64.exe'
$minimumVcRuntimeVersion = [version]'14.50.35710.0'
$vcRedistPath = Join-Path $dependenciesDir $vcRedistName
$issFile = Join-Path $repoRoot 'installer\MDGsm-Setup.iss'
$clientIssFile = Join-Path $repoRoot 'installer\MDGsm-Client.iss'
$centralProvisioner = Join-Path $repoRoot 'installer\Provision-MDGsmCentralDatabase.ps1'
$applicationMigrationScript = Join-Path $repoRoot 'installer\Apply-MDGsmApplicationMigrations.ps1'
$o46DbaProvisioner = Join-Path $repoRoot 'installer\Initialize-MDGsmO46DatabaseAuthorization.ps1'
$o46JournalDirectoryProvisioner = Join-Path $repoRoot 'installer\Initialize-MDGsmO46JournalDirectory.ps1'
$networkProvisioner = Join-Path $repoRoot 'installer\Configure-MDGsmNetwork.ps1'
$clientConnectionImporter = Join-Path $repoRoot 'installer\Import-MDGsmClientConnection.ps1'
$clientTrustUninstaller = Join-Path $repoRoot 'installer\Uninstall-MDGsmClientTrust.ps1'
$desktopSettingsFile = Join-Path $repoRoot 'src\Host\Desktop\appsettings.json'
$apiProductionSettingsFile = Join-Path $repoRoot 'src\Host\Api\appsettings.Production.json'

if (-not $IsWindows -and $env:OS -ne 'Windows_NT') {
    throw 'The Windows installer must be built on Windows. No application or database was changed.'
}
$sqlProvisioningFiles = @(
    (Join-Path $repoRoot 'database\provisioning\0000-create-database.sql'),
    (Join-Path $repoRoot 'database\provisioning\0001-create-runtime-group.sql'),
    (Join-Path $repoRoot 'database\provisioning\0002-create-api-login.sql'),
    (Join-Path $repoRoot 'database\provisioning\0003-grant-connect.sql')
)
$runtimeGrantFiles = @(
    (Join-Path $repoRoot 'database\operations\identityaccess-runtime-role-grants.sql'),
    (Join-Path $repoRoot 'database\operations\organization-first-run-runtime-role-grants.sql'),
    (Join-Path $repoRoot 'database\operations\accounting-first-run-runtime-role-grants.sql')
)
foreach ($requiredPath in @($solution, $desktopProject, $apiProject, $migratorProject, $issFile, $clientIssFile, $centralProvisioner, $applicationMigrationScript, $o46DbaProvisioner, $o46JournalDirectoryProvisioner, $networkProvisioner, $clientConnectionImporter, $clientTrustUninstaller, $desktopSettingsFile, $apiProductionSettingsFile) + $sqlProvisioningFiles + $runtimeGrantFiles) {
    if (-not (Test-Path -LiteralPath $requiredPath)) { throw "Required build input was not found: $requiredPath" }
}

$desktopSettings = Get-Content -LiteralPath $desktopSettingsFile -Raw | ConvertFrom-Json
$desktopBaseUrl = [string]$desktopSettings.Api.BaseUrl
if (-not [string]::IsNullOrWhiteSpace($desktopBaseUrl)) {
    throw 'The packaged Desktop default must not contain a server endpoint. Client and central installers must inject the verified endpoint from the public trust bundle/network provisioner.'
}
$productionApiSettings = Get-Content -LiteralPath $apiProductionSettingsFile -Raw | ConvertFrom-Json
if ($null -ne $productionApiSettings.PSObject.Properties['Urls']) {
    throw 'Production API settings must not declare a static HTTP URL. The HTTPS network provisioner exclusively owns Kestrel endpoint binding.'
}

$sdks = & dotnet --list-sdks 2>&1
if ($LASTEXITCODE -ne 0 -or -not ($sdks | Where-Object { $_ -match '^10\.' })) {
    throw '.NET 10 SDK is required to build the Windows installer.'
}

if ([string]::IsNullOrWhiteSpace($InnoSetupPath)) {
    $candidates = @(
        (Get-Command ISCC.exe -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source),
        (Join-Path $env:ProgramFiles 'Inno Setup 6\ISCC.exe'),
        (Join-Path $env:LOCALAPPDATA 'Programs\Inno Setup 6\ISCC.exe')
    ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    $InnoSetupPath = $candidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
}
if ([string]::IsNullOrWhiteSpace($InnoSetupPath) -or -not (Test-Path -LiteralPath $InnoSetupPath)) {
    throw 'Inno Setup 6 (ISCC.exe) is required. Install it once or pass -InnoSetupPath. Python is not required.'
}

if (-not (Test-Path -LiteralPath $dependenciesDir -PathType Container)) {
    New-Item -ItemType Directory -Path $dependenciesDir -Force | Out-Null
}

# PostgreSQL's EDB binaries ZIP does not run its installer prerequisite stage.
# Ship Microsoft's supported x64 v14 runtime inside the offline server Setup.
# Trust Microsoft's Authenticode signature and require the approved minimum
# version; the target host never downloads this dependency.
#
# Download to a same-volume temporary file. Invoke-WebRequest can leave a
# truncated OutFile behind when the remote stream ends prematurely; treating
# mere file existence as a cache hit would make every later build fail on that
# damaged file. A candidate is promoted only after signature and version checks.
function Test-MicrosoftVcRedistPackage {
    param([Parameter(Mandatory)][string] $Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return [pscustomobject]@{ IsValid = $false; Version = $null; Reason = 'file is missing' }
    }

    try {
        $signature = Get-AuthenticodeSignature -LiteralPath $Path
        if ($signature.Status -ne 'Valid' -or $null -eq $signature.SignerCertificate -or
            $signature.SignerCertificate.Subject -notmatch '^CN=Microsoft Corporation,' -or
            $signature.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
            return [pscustomobject]@{ IsValid = $false; Version = $null; Reason = 'Microsoft Authenticode publisher validation failed' }
        }

        $productVersion = [string](Get-Item -LiteralPath $Path).VersionInfo.ProductVersion
        $versionMatch = [regex]::Match($productVersion, '(?<version>\d+\.\d+\.\d+(?:\.\d+)?)')
        if (-not $versionMatch.Success) {
            return [pscustomobject]@{ IsValid = $false; Version = $null; Reason = 'product version is not parseable' }
        }

        $version = [version]$versionMatch.Groups['version'].Value
        if ($version -lt $minimumVcRuntimeVersion) {
            return [pscustomobject]@{ IsValid = $false; Version = $version; Reason = "version is below approved minimum $minimumVcRuntimeVersion" }
        }

        return [pscustomobject]@{ IsValid = $true; Version = $version; Reason = 'validated' }
    }
    catch {
        return [pscustomobject]@{ IsValid = $false; Version = $null; Reason = $_.Exception.GetType().FullName }
    }
}

$existingVcPackage = Test-MicrosoftVcRedistPackage -Path $vcRedistPath
if ($existingVcPackage.IsValid) {
    $vcRedistVersion = $existingVcPackage.Version
}
else {
    if (Test-Path -LiteralPath $vcRedistPath -PathType Leaf) {
        Write-Warning ("Discarding cached Visual C++ Redistributable because validation failed: " + $existingVcPackage.Reason)
        Remove-Item -LiteralPath $vcRedistPath -Force
    }

    $maximumDownloadAttempts = 5
    $lastDownloadFailure = $null
    for ($attempt = 1; $attempt -le $maximumDownloadAttempts; $attempt++) {
        $temporaryVcRedistPath = Join-Path $dependenciesDir ($vcRedistName + '.' + [Guid]::NewGuid().ToString('N') + '.download')
        try {
            Write-Host ("Downloading Microsoft Visual C++ x64 Redistributable (attempt {0}/{1})." -f $attempt, $maximumDownloadAttempts)
            Invoke-WebRequest -Uri $vcRedistUrl -OutFile $temporaryVcRedistPath -UseBasicParsing -TimeoutSec 300 -MaximumRedirection 10

            $downloadValidation = Test-MicrosoftVcRedistPackage -Path $temporaryVcRedistPath
            if (-not $downloadValidation.IsValid) {
                throw ("Downloaded Visual C++ Redistributable did not pass validation: " + $downloadValidation.Reason)
            }

            # The temp file lives beside the destination, so promotion is a
            # same-volume rename and the installer never observes a partial file.
            Move-Item -LiteralPath $temporaryVcRedistPath -Destination $vcRedistPath -Force
            $vcRedistVersion = $downloadValidation.Version
            $lastDownloadFailure = $null
            break
        }
        catch {
            $lastDownloadFailure = $_.Exception.Message
            Remove-Item -LiteralPath $temporaryVcRedistPath -Force -ErrorAction SilentlyContinue
            if ($attempt -lt $maximumDownloadAttempts) {
                $retryDelaySeconds = [Math]::Min(30, [Math]::Pow(2, $attempt))
                Write-Warning ("Microsoft Visual C++ Redistributable download/validation failed on attempt {0}: {1}. Retrying in {2}s." -f $attempt, $lastDownloadFailure, $retryDelaySeconds)
                Start-Sleep -Seconds $retryDelaySeconds
            }
        }
        finally {
            Remove-Item -LiteralPath $temporaryVcRedistPath -Force -ErrorAction SilentlyContinue
        }
    }

    if ($null -ne $lastDownloadFailure) {
        throw ("Microsoft Visual C++ x64 Redistributable could not be downloaded and validated after {0} attempts. Last failure: {1}" -f $maximumDownloadAttempts, $lastDownloadFailure)
    }
}

# Revalidate the promoted file rather than trusting only the temp-file result.
$finalVcValidation = Test-MicrosoftVcRedistPackage -Path $vcRedistPath
if (-not $finalVcValidation.IsValid) {
    throw ("The bundled Visual C++ x64 Redistributable failed final validation: " + $finalVcValidation.Reason)
}
$vcRedistVersion = $finalVcValidation.Version
$vcRedistHash = (Get-FileHash -LiteralPath $vcRedistPath -Algorithm SHA256).Hash.ToLowerInvariant()
Write-Host ("PASS: Microsoft-signed Visual C++ x64 Redistributable {0}; SHA-256={1}" -f $vcRedistVersion, $vcRedistHash)

# PostgreSQL is downloaded only by the controlled build pipeline, never by the
# end-user installer. The exact EDB archive is pinned by SHA-256 and then its
# executable/DLL Authenticode signatures are verified before it is embedded.
$checksumSidecarPath = $postgreSqlArchivePath + '.sha256'
$existingArchiveHash = if (Test-Path -LiteralPath $postgreSqlArchivePath -PathType Leaf) {
    (Get-FileHash -LiteralPath $postgreSqlArchivePath -Algorithm SHA256).Hash.ToLowerInvariant()
} else { '' }
if ($existingArchiveHash -cne $expectedPostgreSqlArchiveSha256) {
    Remove-Item -LiteralPath $postgreSqlArchivePath -Force -ErrorAction SilentlyContinue
    Write-Host "== Download pinned PostgreSQL 18.7 binary archive and EDB checksum sidecar ==" -ForegroundColor Cyan
    Invoke-WebRequest -Uri $postgreSqlArchiveUrl -OutFile $postgreSqlArchivePath -UseBasicParsing
}

Invoke-WebRequest -Uri ($postgreSqlArchiveUrl + '.sha256') -OutFile $checksumSidecarPath -UseBasicParsing
$publishedChecksumText = (Get-Content -LiteralPath $checksumSidecarPath -Raw).Trim()
if ($publishedChecksumText -notmatch '^(?<hash>[0-9a-fA-F]{64})\s+postgresql-18\.7-2-windows-x64-binaries\.zip$') {
    throw 'The official EDB .sha256 sidecar has an unexpected format or filename.'
}
if ($Matches['hash'].ToLowerInvariant() -cne $expectedPostgreSqlArchiveSha256) {
    throw 'The official EDB .sha256 sidecar does not match the reviewed PostgreSQL archive checksum pin.'
}
$actualArchiveHash = (Get-FileHash -LiteralPath $postgreSqlArchivePath -Algorithm SHA256).Hash.ToLowerInvariant()
if ($actualArchiveHash -cne $expectedPostgreSqlArchiveSha256) {
    throw 'The downloaded PostgreSQL 18.7 archive SHA-256 does not match the pinned official EDB checksum.'
}
Remove-Item -LiteralPath $checksumSidecarPath -Force -ErrorAction SilentlyContinue
Write-Host ("PASS: PostgreSQL archive SHA-256 " + $actualArchiveHash)

$signatureRoot = Join-Path $env:TEMP ('MDGsm-PostgreSQL-Signature-Check-' + [Guid]::NewGuid().ToString('N'))
try {
    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
    [System.IO.Compression.ZipFile]::ExtractToDirectory($postgreSqlArchivePath, $signatureRoot)
    $pgsqlRoot = Join-Path $signatureRoot 'pgsql'
    $requiredBinaries = @('postgres.exe','pg_ctl.exe','initdb.exe','psql.exe','pg_isready.exe','pg_controldata.exe')
    foreach ($binary in $requiredBinaries) {
        $binaryPath = Join-Path $pgsqlRoot ('bin\' + $binary)
        if (-not (Test-Path -LiteralPath $binaryPath -PathType Leaf)) {
            throw ("Official PostgreSQL archive is missing " + $binary + " at the expected pgsql/bin path.")
        }
        $signature = Get-AuthenticodeSignature -LiteralPath $binaryPath
        if ($signature.Status -ne 'Valid' -or $null -eq $signature.SignerCertificate -or
            $signature.SignerCertificate.Subject -notmatch '^CN=EnterpriseDB Corporation,' -or
            $signature.SignerCertificate.Subject -notmatch 'O=EnterpriseDB Corporation') {
            throw ("PostgreSQL executable failed EnterpriseDB Authenticode publisher validation: " + $binary + " (" + $signature.Status + "; " + [string]$signature.SignerCertificate.Subject + ").")
        }
        Write-Host ("PASS: EnterpriseDB Authenticode " + $binary + " — " + $signature.SignerCertificate.Subject)
    }

    $signedBinFiles = @(Get-ChildItem -LiteralPath (Join-Path $pgsqlRoot 'bin') -File -Recurse |
        Where-Object { $_.Extension -in @('.exe','.dll') })
    $signedLibFiles = @(Get-ChildItem -LiteralPath (Join-Path $pgsqlRoot 'lib') -File -Recurse |
        Where-Object { $_.Extension -eq '.dll' })
    $signedFiles = @($signedBinFiles + $signedLibFiles)
    if ($signedFiles.Count -eq 0) { throw 'No signed PostgreSQL binary/DLL files were found in the EDB archive.' }
    foreach ($file in $signedFiles) {
        $signature = Get-AuthenticodeSignature -LiteralPath $file.FullName
        if ($signature.Status -ne 'Valid' -or $null -eq $signature.SignerCertificate -or
            $signature.SignerCertificate.Subject -notmatch '^CN=EnterpriseDB Corporation,' -or
            $signature.SignerCertificate.Subject -notmatch 'O=EnterpriseDB Corporation') {
            throw ("EDB PostgreSQL binary/DLL failed EnterpriseDB Authenticode publisher validation: " + $file.FullName + " (" + $signature.Status + "; " + [string]$signature.SignerCertificate.Subject + ").")
        }
    }
    Write-Host ("PASS: Authenticode validation for " + $signedFiles.Count + " PostgreSQL executable/DLL files.")
}
finally {
    if (Test-Path -LiteralPath $signatureRoot) {
        Remove-Item -LiteralPath $signatureRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}


Write-Host '== Restore ==' -ForegroundColor Cyan
& dotnet restore $solution
if ($LASTEXITCODE -ne 0) { throw 'Restore failed.' }
& dotnet restore $migratorProject --runtime win-x64
if ($LASTEXITCODE -ne 0) { throw 'The application database migrator restore failed.' }

Write-Host '== Release build ==' -ForegroundColor Cyan
& dotnet build $solution --configuration Release --no-restore
if ($LASTEXITCODE -ne 0) { throw 'Release build failed.' }

if (-not $SkipTests) {
    Write-Host '== .NET tests ==' -ForegroundColor Cyan
    & dotnet test $solution --configuration Release --no-build --filter 'Category!=Integration&Category!=O46PcpHardware' --logger 'trx;LogFileName=mdgsm-installer-tests.trx'
    if ($LASTEXITCODE -ne 0) { throw 'The .NET test suite failed; installer packaging is blocked.' }
}

if (Test-Path -LiteralPath $publishRoot) { Remove-Item -LiteralPath $publishRoot -Recurse -Force }
New-Item -ItemType Directory -Path $desktopPublishDir -Force | Out-Null
New-Item -ItemType Directory -Path $apiPublishDir -Force | Out-Null
New-Item -ItemType Directory -Path $migratorPublishDir -Force | Out-Null
New-Item -ItemType Directory -Path $outputDir -Force | Out-Null

Write-Host '== Publish self-contained Windows x64 Desktop ==' -ForegroundColor Cyan
& dotnet publish $desktopProject --configuration Release --runtime win-x64 --self-contained true -p:PublishSingleFile=false -p:PublishReadyToRun=false -p:IncludeNativeLibrariesForSelfExtract=true -o $desktopPublishDir
if ($LASTEXITCODE -ne 0) { throw 'Self-contained Desktop publish failed.' }

Write-Host '== Publish self-contained Windows x64 API service ==' -ForegroundColor Cyan
& dotnet publish $apiProject --configuration Release --runtime win-x64 --self-contained true -p:PublishSingleFile=false -p:PublishReadyToRun=false -p:IncludeNativeLibrariesForSelfExtract=true -o $apiPublishDir
if ($LASTEXITCODE -ne 0) { throw 'Self-contained API publish failed.' }

Write-Host '== Publish self-contained Windows x64 application database migrator ==' -ForegroundColor Cyan
& dotnet publish $migratorProject --configuration Release --runtime win-x64 --self-contained true -p:PublishSingleFile=true -p:IncludeAllContentForSelfExtract=true -p:IncludeNativeLibrariesForSelfExtract=true -p:PublishTrimmed=false -o $migratorPublishDir --no-restore
if ($LASTEXITCODE -ne 0) { throw 'Self-contained application database migrator publish failed.' }
if (-not (Test-Path -LiteralPath $migratorExe -PathType Leaf)) { throw 'Self-contained application database migrator executable is missing.' }

$desktopExe = Join-Path $desktopPublishDir 'MDGsm.Desktop.exe'
$apiExe = Join-Path $apiPublishDir 'MDGsm.Api.exe'
if (-not (Test-Path -LiteralPath $desktopExe)) { throw 'Published Desktop executable is missing.' }
if (-not (Test-Path -LiteralPath $apiExe)) { throw 'Published API executable is missing.' }
foreach ($requiredFile in @(
    (Join-Path $desktopPublishDir 'Assets\menu-catalog-fa.json'),
    (Join-Path $desktopPublishDir 'appsettings.json'),
    (Join-Path $apiPublishDir 'appsettings.json'),
    (Join-Path $apiPublishDir 'appsettings.Production.json')
)) {
    if (-not (Test-Path -LiteralPath $requiredFile)) { throw "Published file is missing: $requiredFile" }
}

Write-Host '== Compile system-wide Windows installer =='
& $InnoSetupPath "/DPublishDir=$desktopPublishDir" "/DApiPublishDir=$apiPublishDir" "/DMigratorExePath=$migratorExe" "/DOutputDir=$outputDir" "/DPostgreSqlArchivePath=$postgreSqlArchivePath" "/DVCRedistPath=$vcRedistPath" $issFile
if ($LASTEXITCODE -ne 0) { throw 'Central-server Inno Setup compilation failed.' }

$centralInstaller = Join-Path $outputDir 'MD-Gsm-Setup-v0.3.1.exe'
if (-not (Test-Path -LiteralPath $centralInstaller)) { throw 'Central-server installer EXE was not produced.' }

& $InnoSetupPath "/DPublishDir=$desktopPublishDir" "/DOutputDir=$outputDir" $clientIssFile
if ($LASTEXITCODE -ne 0) { throw 'Client-only Inno Setup compilation failed.' }

$clientInstaller = Join-Path $outputDir 'MD-Gsm-Client-Setup-v0.3.1.exe'
if (-not (Test-Path -LiteralPath $clientInstaller)) { throw 'Client-only installer EXE was not produced.' }

# A test-only copy of central Setup deletes one embedded final SQL template.
# This forces the actual Database phase to fail before Program Files copy.
$failureTestOutputDir = Join-Path $outputDir 'failure-test'
New-Item -ItemType Directory -Path $failureTestOutputDir -Force | Out-Null
Write-Host '== Compile controlled Database-phase failure test installer =='
& $InnoSetupPath "/DTestDatabaseFailure=1" "/DPublishDir=$desktopPublishDir" "/DApiPublishDir=$apiPublishDir" "/DMigratorExePath=$migratorExe" "/DOutputDir=$outputDir" "/DPostgreSqlArchivePath=$postgreSqlArchivePath" "/DVCRedistPath=$vcRedistPath" "/O$failureTestOutputDir" "/FMD-Gsm-DatabaseFailure-Test" $issFile
if ($LASTEXITCODE -ne 0) { throw 'Controlled Database-phase failure test installer compilation failed.' }
$databaseFailureTestInstaller = Join-Path $failureTestOutputDir 'MD-Gsm-DatabaseFailure-Test.exe'
if (-not (Test-Path -LiteralPath $databaseFailureTestInstaller)) { throw 'Controlled Database-phase failure test installer was not produced.' }

foreach ($installer in @($centralInstaller, $clientInstaller)) {
    $hash = Get-FileHash -LiteralPath $installer -Algorithm SHA256
    $hashLine = '{0}  {1}' -f $hash.Hash.ToLowerInvariant(), (Split-Path -Leaf $installer)
    Set-Content -LiteralPath ($installer + '.sha256') -Value $hashLine -Encoding ASCII
    Write-Host "PASS: Windows installer created: $installer" -ForegroundColor Green
}
Write-Host 'Central Setup embeds PostgreSQL 18.7, self-contained .NET 10 Desktop/API/database migrator payloads, and the isolated migration-stage script. Setup applies all application migrations and exact IdentityAccess/Organization/Accounting Runtime grants before API startup using a protected, restricted migration identity. Client Setup installs only Desktop and imports the trusted HTTPS bundle.' -ForegroundColor Yellow
