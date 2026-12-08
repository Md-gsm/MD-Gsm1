[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^[0-9]+\.[0-9]+\.[0-9]+$')]
    [string] $PackageVersion,

    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string] $BuildProvenanceUri,

    [Parameter(Mandatory = $true)]
    [string] $SignerStoreThumbprintSha1,

    [Parameter(Mandatory = $true)]
    [ValidateLength(1, 16384)]
    [string] $ReleaseNotes,

    [Parameter(Mandatory = $true)]
    [string] $OutputDirectory,

    [string] $SourceCommitSha
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$normalizedSignerStoreThumbprintSha1 = ($SignerStoreThumbprintSha1 -replace '[: ]', '').ToUpperInvariant()
if ($normalizedSignerStoreThumbprintSha1 -notmatch '^[0-9A-F]{40}\z') {
    throw 'SignerStoreThumbprintSha1 must be a 40-character Windows certificate-store SHA-1 thumbprint.'
}
if ($PSVersionTable.PSVersion.Major -lt 7) {
    throw 'O-46 package release requires PowerShell 7 or later.'
}
$provenance = $null
if (-not [Uri]::TryCreate($BuildProvenanceUri, [UriKind]::Absolute, [ref]$provenance) -or
    $provenance.Scheme -cne 'https' -or
    $provenance.Host -cne 'github.com' -or
    $provenance.AbsolutePath -notmatch '^/Md-Gsm/MD-Gsm1/actions/runs/([0-9]+)/?$') {
    throw 'Build provenance must be the exact HTTPS GitHub Actions run URL for Md-gsm/MD-Gsm1.'
}
$provenanceRunId = $Matches[1]
if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
    throw 'GitHub CLI (gh) is required to verify release build provenance.'
}
$provenanceJson = & gh run view $provenanceRunId --repo Md-gsm/MD-Gsm1 --json conclusion,headSha,workflowName
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace(($provenanceJson -join ''))) {
    throw 'GitHub Actions build provenance could not be retrieved.'
}
try {
    $provenanceRun = ($provenanceJson -join [Environment]::NewLine) | ConvertFrom-Json -ErrorAction Stop
}
catch {
    throw 'GitHub Actions build provenance response was not valid JSON.'
}
if ($provenanceRun.conclusion -cne 'success' -or
    $provenanceRun.workflowName -cne 'O-46 Signed Maintenance Package Proof') {
    throw 'The referenced GitHub Actions run is not a successful O-46 Maintenance package proof run.'
}
$repositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$resolvedSourceSha = (& git -C $repositoryRoot rev-parse HEAD).Trim()
if ($LASTEXITCODE -ne 0 -or $resolvedSourceSha -notmatch '^(?:[0-9a-f]{40}|[0-9a-f]{64})$') {
    throw 'Unable to resolve the exact Git source commit.'
}
if ([string]::IsNullOrWhiteSpace($SourceCommitSha)) {
    $SourceCommitSha = $resolvedSourceSha
}
elseif ($SourceCommitSha -cne $resolvedSourceSha) {
    throw "Source commit mismatch. Requested $SourceCommitSha but the checked-out tree is $resolvedSourceSha."
}
if ($provenanceRun.headSha -cne $SourceCommitSha) {
    throw "Build provenance SHA '$($provenanceRun.headSha)' does not match release source SHA '$SourceCommitSha'."
}
$gitStatus = & git -C $repositoryRoot status --porcelain --untracked-files=all --ignore-submodules=none
if ($LASTEXITCODE -ne 0 -or -not [string]::IsNullOrWhiteSpace(($gitStatus -join ''))) {
    throw 'The source checkout must be completely clean (including untracked files and submodules) before release signing.'
}

$project = Join-Path $repositoryRoot 'tools\MDGsm.O46Maintenance\MDGsm.O46Maintenance.csproj'
$packager = Join-Path $repositoryRoot 'tools\MDGsm.O46Maintenance.Packager\MDGsm.O46Maintenance.Packager.csproj'
$publishDirectory = Join-Path ([System.IO.Path]::GetTempPath()) ('o46-maintenance-publish-' + [Guid]::NewGuid().ToString('N'))
$resolvedOutput = [System.IO.Path]::GetFullPath($OutputDirectory)
$repositoryPrefix = $repositoryRoot.TrimEnd([System.IO.Path]::DirectorySeparatorChar) + [System.IO.Path]::DirectorySeparatorChar
if ($resolvedOutput.Equals($repositoryRoot, [StringComparison]::OrdinalIgnoreCase) -or
    $resolvedOutput.StartsWith($repositoryPrefix, [StringComparison]::OrdinalIgnoreCase)) {
    throw 'The package output directory must be outside the source repository.'
}

if (Test-Path -LiteralPath $resolvedOutput) {
    if (-not (Test-Path -LiteralPath $resolvedOutput -PathType Container) -or
        (Get-ChildItem -LiteralPath $resolvedOutput -Force | Measure-Object).Count -ne 0) {
        throw 'Package output directory must be absent or an empty directory.'
    }
}
else {
    New-Item -ItemType Directory -Path $resolvedOutput -Force | Out-Null
}

try {
    & dotnet publish $project --configuration Release --runtime win-x64 --self-contained true --output $publishDirectory -p:PublishSingleFile=true -p:DebugType=none -p:DebugSymbols=false -p:IncludeNativeLibrariesForSelfExtract=true -p:EnableCompressionInSingleFile=true
    if ($LASTEXITCODE -ne 0) {
        throw "The fixed O-46 host publish failed with exit code $LASTEXITCODE."
    }

    & dotnet run --project $packager --configuration Release -- --build $publishDirectory $resolvedOutput $PackageVersion $SourceCommitSha $BuildProvenanceUri $normalizedSignerStoreThumbprintSha1 $ReleaseNotes $repositoryRoot
    if ($LASTEXITCODE -ne 0) {
        throw "The O-46 signed package builder failed with exit code $LASTEXITCODE."
    }

    $archive = Join-Path $resolvedOutput 'O46-Maintenance.package.zip'
    if (-not (Test-Path -LiteralPath $archive -PathType Leaf)) {
        throw 'The signed O-46 package archive was not produced.'
    }

    Write-Host "PASS: O-46 signed Maintenance package built from $SourceCommitSha."
    Write-Host "Output directory: $resolvedOutput"
}
finally {
    if (Test-Path -LiteralPath $publishDirectory) {
        Remove-Item -LiteralPath $publishDirectory -Recurse -Force
    }
}
)]
    [string] $SignerStoreThumbprintSha1,

    [Parameter(Mandatory = $true)]
    [ValidateLength(1, 16384)]
    [string] $ReleaseNotes,

    [Parameter(Mandatory = $true)]
    [string] $OutputDirectory,

    [string] $SourceCommitSha
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($PSVersionTable.PSVersion.Major -lt 7) {
    throw 'O-46 package release requires PowerShell 7 or later.'
}
$provenance = $null
if (-not [Uri]::TryCreate($BuildProvenanceUri, [UriKind]::Absolute, [ref]$provenance) -or
    $provenance.Scheme -cne 'https' -or
    $provenance.Host -cne 'github.com' -or
    $provenance.AbsolutePath -notmatch '^/Md-Gsm/MD-Gsm1/actions/runs/([0-9]+)/?$') {
    throw 'Build provenance must be the exact HTTPS GitHub Actions run URL for Md-gsm/MD-Gsm1.'
}
$provenanceRunId = $Matches[1]
if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
    throw 'GitHub CLI (gh) is required to verify release build provenance.'
}
$provenanceJson = & gh run view $provenanceRunId --repo Md-gsm/MD-Gsm1 --json conclusion,headSha,workflowName
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace(($provenanceJson -join ''))) {
    throw 'GitHub Actions build provenance could not be retrieved.'
}
try {
    $provenanceRun = ($provenanceJson -join [Environment]::NewLine) | ConvertFrom-Json -ErrorAction Stop
}
catch {
    throw 'GitHub Actions build provenance response was not valid JSON.'
}
if ($provenanceRun.conclusion -cne 'success' -or
    $provenanceRun.workflowName -cne 'O-46 Signed Maintenance Package Proof') {
    throw 'The referenced GitHub Actions run is not a successful O-46 Maintenance package proof run.'
}
$repositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$resolvedSourceSha = (& git -C $repositoryRoot rev-parse HEAD).Trim()
if ($LASTEXITCODE -ne 0 -or $resolvedSourceSha -notmatch '^(?:[0-9a-f]{40}|[0-9a-f]{64})$') {
    throw 'Unable to resolve the exact Git source commit.'
}
if ([string]::IsNullOrWhiteSpace($SourceCommitSha)) {
    $SourceCommitSha = $resolvedSourceSha
}
elseif ($SourceCommitSha -cne $resolvedSourceSha) {
    throw "Source commit mismatch. Requested $SourceCommitSha but the checked-out tree is $resolvedSourceSha."
}
if ($provenanceRun.headSha -cne $SourceCommitSha) {
    throw "Build provenance SHA '$($provenanceRun.headSha)' does not match release source SHA '$SourceCommitSha'."
}
$gitStatus = & git -C $repositoryRoot status --porcelain --untracked-files=all --ignore-submodules=none
if ($LASTEXITCODE -ne 0 -or -not [string]::IsNullOrWhiteSpace(($gitStatus -join ''))) {
    throw 'The source checkout must be completely clean (including untracked files and submodules) before release signing.'
}

$project = Join-Path $repositoryRoot 'tools\MDGsm.O46Maintenance\MDGsm.O46Maintenance.csproj'
$packager = Join-Path $repositoryRoot 'tools\MDGsm.O46Maintenance.Packager\MDGsm.O46Maintenance.Packager.csproj'
$publishDirectory = Join-Path ([System.IO.Path]::GetTempPath()) ('o46-maintenance-publish-' + [Guid]::NewGuid().ToString('N'))
$resolvedOutput = [System.IO.Path]::GetFullPath($OutputDirectory)
$repositoryPrefix = $repositoryRoot.TrimEnd([System.IO.Path]::DirectorySeparatorChar) + [System.IO.Path]::DirectorySeparatorChar
if ($resolvedOutput.Equals($repositoryRoot, [StringComparison]::OrdinalIgnoreCase) -or
    $resolvedOutput.StartsWith($repositoryPrefix, [StringComparison]::OrdinalIgnoreCase)) {
    throw 'The package output directory must be outside the source repository.'
}

if (Test-Path -LiteralPath $resolvedOutput) {
    if (-not (Test-Path -LiteralPath $resolvedOutput -PathType Container) -or
        (Get-ChildItem -LiteralPath $resolvedOutput -Force | Measure-Object).Count -ne 0) {
        throw 'Package output directory must be absent or an empty directory.'
    }
}
else {
    New-Item -ItemType Directory -Path $resolvedOutput -Force | Out-Null
}

try {
    & dotnet publish $project --configuration Release --runtime win-x64 --self-contained true --output $publishDirectory -p:PublishSingleFile=true -p:DebugType=none -p:DebugSymbols=false -p:IncludeNativeLibrariesForSelfExtract=true -p:EnableCompressionInSingleFile=true
    if ($LASTEXITCODE -ne 0) {
        throw "The fixed O-46 host publish failed with exit code $LASTEXITCODE."
    }

    & dotnet run --project $packager --configuration Release -- --build $publishDirectory $resolvedOutput $PackageVersion $SourceCommitSha $BuildProvenanceUri $SignerStoreThumbprintSha1 $ReleaseNotes $repositoryRoot
    if ($LASTEXITCODE -ne 0) {
        throw "The O-46 signed package builder failed with exit code $LASTEXITCODE."
    }

    $archive = Join-Path $resolvedOutput 'O46-Maintenance.package.zip'
    if (-not (Test-Path -LiteralPath $archive -PathType Leaf)) {
        throw 'The signed O-46 package archive was not produced.'
    }

    Write-Host "PASS: O-46 signed Maintenance package built from $SourceCommitSha."
    Write-Host "Output directory: $resolvedOutput"
}
finally {
    if (Test-Path -LiteralPath $publishDirectory) {
        Remove-Item -LiteralPath $publishDirectory -Recurse -Force
    }
}
) {
    throw 'SignerStoreThumbprintSha1 must be a 40-character Windows certificate-store SHA-1 thumbprint.'
}

if ($PSVersionTable.PSVersion.Major -lt 7) {
    throw 'O-46 package release requires PowerShell 7 or later.'
}
$provenance = $null
if (-not [Uri]::TryCreate($BuildProvenanceUri, [UriKind]::Absolute, [ref]$provenance) -or
    $provenance.Scheme -cne 'https' -or
    $provenance.Host -cne 'github.com' -or
    $provenance.AbsolutePath -notmatch '^/Md-Gsm/MD-Gsm1/actions/runs/([0-9]+)/?$') {
    throw 'Build provenance must be the exact HTTPS GitHub Actions run URL for Md-gsm/MD-Gsm1.'
}
$provenanceRunId = $Matches[1]
if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
    throw 'GitHub CLI (gh) is required to verify release build provenance.'
}
$provenanceJson = & gh run view $provenanceRunId --repo Md-gsm/MD-Gsm1 --json conclusion,headSha,workflowName
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace(($provenanceJson -join ''))) {
    throw 'GitHub Actions build provenance could not be retrieved.'
}
try {
    $provenanceRun = ($provenanceJson -join [Environment]::NewLine) | ConvertFrom-Json -ErrorAction Stop
}
catch {
    throw 'GitHub Actions build provenance response was not valid JSON.'
}
if ($provenanceRun.conclusion -cne 'success' -or
    $provenanceRun.workflowName -cne 'O-46 Signed Maintenance Package Proof') {
    throw 'The referenced GitHub Actions run is not a successful O-46 Maintenance package proof run.'
}
$repositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$resolvedSourceSha = (& git -C $repositoryRoot rev-parse HEAD).Trim()
if ($LASTEXITCODE -ne 0 -or $resolvedSourceSha -notmatch '^(?:[0-9a-f]{40}|[0-9a-f]{64})$') {
    throw 'Unable to resolve the exact Git source commit.'
}
if ([string]::IsNullOrWhiteSpace($SourceCommitSha)) {
    $SourceCommitSha = $resolvedSourceSha
}
elseif ($SourceCommitSha -cne $resolvedSourceSha) {
    throw "Source commit mismatch. Requested $SourceCommitSha but the checked-out tree is $resolvedSourceSha."
}
if ($provenanceRun.headSha -cne $SourceCommitSha) {
    throw "Build provenance SHA '$($provenanceRun.headSha)' does not match release source SHA '$SourceCommitSha'."
}
$gitStatus = & git -C $repositoryRoot status --porcelain --untracked-files=all --ignore-submodules=none
if ($LASTEXITCODE -ne 0 -or -not [string]::IsNullOrWhiteSpace(($gitStatus -join ''))) {
    throw 'The source checkout must be completely clean (including untracked files and submodules) before release signing.'
}

$project = Join-Path $repositoryRoot 'tools\MDGsm.O46Maintenance\MDGsm.O46Maintenance.csproj'
$packager = Join-Path $repositoryRoot 'tools\MDGsm.O46Maintenance.Packager\MDGsm.O46Maintenance.Packager.csproj'
$publishDirectory = Join-Path ([System.IO.Path]::GetTempPath()) ('o46-maintenance-publish-' + [Guid]::NewGuid().ToString('N'))
$resolvedOutput = [System.IO.Path]::GetFullPath($OutputDirectory)
$repositoryPrefix = $repositoryRoot.TrimEnd([System.IO.Path]::DirectorySeparatorChar) + [System.IO.Path]::DirectorySeparatorChar
if ($resolvedOutput.Equals($repositoryRoot, [StringComparison]::OrdinalIgnoreCase) -or
    $resolvedOutput.StartsWith($repositoryPrefix, [StringComparison]::OrdinalIgnoreCase)) {
    throw 'The package output directory must be outside the source repository.'
}

if (Test-Path -LiteralPath $resolvedOutput) {
    if (-not (Test-Path -LiteralPath $resolvedOutput -PathType Container) -or
        (Get-ChildItem -LiteralPath $resolvedOutput -Force | Measure-Object).Count -ne 0) {
        throw 'Package output directory must be absent or an empty directory.'
    }
}
else {
    New-Item -ItemType Directory -Path $resolvedOutput -Force | Out-Null
}

try {
    & dotnet publish $project --configuration Release --runtime win-x64 --self-contained true --output $publishDirectory -p:PublishSingleFile=true -p:DebugType=none -p:DebugSymbols=false -p:IncludeNativeLibrariesForSelfExtract=true -p:EnableCompressionInSingleFile=true
    if ($LASTEXITCODE -ne 0) {
        throw "The fixed O-46 host publish failed with exit code $LASTEXITCODE."
    }

    & dotnet run --project $packager --configuration Release -- --build $publishDirectory $resolvedOutput $PackageVersion $SourceCommitSha $BuildProvenanceUri $SignerStoreThumbprintSha1 $ReleaseNotes $repositoryRoot
    if ($LASTEXITCODE -ne 0) {
        throw "The O-46 signed package builder failed with exit code $LASTEXITCODE."
    }

    $archive = Join-Path $resolvedOutput 'O46-Maintenance.package.zip'
    if (-not (Test-Path -LiteralPath $archive -PathType Leaf)) {
        throw 'The signed O-46 package archive was not produced.'
    }

    Write-Host "PASS: O-46 signed Maintenance package built from $SourceCommitSha."
    Write-Host "Output directory: $resolvedOutput"
}
finally {
    if (Test-Path -LiteralPath $publishDirectory) {
        Remove-Item -LiteralPath $publishDirectory -Recurse -Force
    }
}
)]
    [string] $SignerStoreThumbprintSha1,

    [Parameter(Mandatory = $true)]
    [ValidateLength(1, 16384)]
    [string] $ReleaseNotes,

    [Parameter(Mandatory = $true)]
    [string] $OutputDirectory,

    [string] $SourceCommitSha
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($PSVersionTable.PSVersion.Major -lt 7) {
    throw 'O-46 package release requires PowerShell 7 or later.'
}
$provenance = $null
if (-not [Uri]::TryCreate($BuildProvenanceUri, [UriKind]::Absolute, [ref]$provenance) -or
    $provenance.Scheme -cne 'https' -or
    $provenance.Host -cne 'github.com' -or
    $provenance.AbsolutePath -notmatch '^/Md-Gsm/MD-Gsm1/actions/runs/([0-9]+)/?$') {
    throw 'Build provenance must be the exact HTTPS GitHub Actions run URL for Md-gsm/MD-Gsm1.'
}
$provenanceRunId = $Matches[1]
if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
    throw 'GitHub CLI (gh) is required to verify release build provenance.'
}
$provenanceJson = & gh run view $provenanceRunId --repo Md-gsm/MD-Gsm1 --json conclusion,headSha,workflowName
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace(($provenanceJson -join ''))) {
    throw 'GitHub Actions build provenance could not be retrieved.'
}
try {
    $provenanceRun = ($provenanceJson -join [Environment]::NewLine) | ConvertFrom-Json -ErrorAction Stop
}
catch {
    throw 'GitHub Actions build provenance response was not valid JSON.'
}
if ($provenanceRun.conclusion -cne 'success' -or
    $provenanceRun.workflowName -cne 'O-46 Signed Maintenance Package Proof') {
    throw 'The referenced GitHub Actions run is not a successful O-46 Maintenance package proof run.'
}
$repositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$resolvedSourceSha = (& git -C $repositoryRoot rev-parse HEAD).Trim()
if ($LASTEXITCODE -ne 0 -or $resolvedSourceSha -notmatch '^(?:[0-9a-f]{40}|[0-9a-f]{64})$') {
    throw 'Unable to resolve the exact Git source commit.'
}
if ([string]::IsNullOrWhiteSpace($SourceCommitSha)) {
    $SourceCommitSha = $resolvedSourceSha
}
elseif ($SourceCommitSha -cne $resolvedSourceSha) {
    throw "Source commit mismatch. Requested $SourceCommitSha but the checked-out tree is $resolvedSourceSha."
}
if ($provenanceRun.headSha -cne $SourceCommitSha) {
    throw "Build provenance SHA '$($provenanceRun.headSha)' does not match release source SHA '$SourceCommitSha'."
}
$gitStatus = & git -C $repositoryRoot status --porcelain --untracked-files=all --ignore-submodules=none
if ($LASTEXITCODE -ne 0 -or -not [string]::IsNullOrWhiteSpace(($gitStatus -join ''))) {
    throw 'The source checkout must be completely clean (including untracked files and submodules) before release signing.'
}

$project = Join-Path $repositoryRoot 'tools\MDGsm.O46Maintenance\MDGsm.O46Maintenance.csproj'
$packager = Join-Path $repositoryRoot 'tools\MDGsm.O46Maintenance.Packager\MDGsm.O46Maintenance.Packager.csproj'
$publishDirectory = Join-Path ([System.IO.Path]::GetTempPath()) ('o46-maintenance-publish-' + [Guid]::NewGuid().ToString('N'))
$resolvedOutput = [System.IO.Path]::GetFullPath($OutputDirectory)
$repositoryPrefix = $repositoryRoot.TrimEnd([System.IO.Path]::DirectorySeparatorChar) + [System.IO.Path]::DirectorySeparatorChar
if ($resolvedOutput.Equals($repositoryRoot, [StringComparison]::OrdinalIgnoreCase) -or
    $resolvedOutput.StartsWith($repositoryPrefix, [StringComparison]::OrdinalIgnoreCase)) {
    throw 'The package output directory must be outside the source repository.'
}

if (Test-Path -LiteralPath $resolvedOutput) {
    if (-not (Test-Path -LiteralPath $resolvedOutput -PathType Container) -or
        (Get-ChildItem -LiteralPath $resolvedOutput -Force | Measure-Object).Count -ne 0) {
        throw 'Package output directory must be absent or an empty directory.'
    }
}
else {
    New-Item -ItemType Directory -Path $resolvedOutput -Force | Out-Null
}

try {
    & dotnet publish $project --configuration Release --runtime win-x64 --self-contained true --output $publishDirectory -p:PublishSingleFile=true -p:DebugType=none -p:DebugSymbols=false -p:IncludeNativeLibrariesForSelfExtract=true -p:EnableCompressionInSingleFile=true
    if ($LASTEXITCODE -ne 0) {
        throw "The fixed O-46 host publish failed with exit code $LASTEXITCODE."
    }

    & dotnet run --project $packager --configuration Release -- --build $publishDirectory $resolvedOutput $PackageVersion $SourceCommitSha $BuildProvenanceUri $SignerStoreThumbprintSha1 $ReleaseNotes $repositoryRoot
    if ($LASTEXITCODE -ne 0) {
        throw "The O-46 signed package builder failed with exit code $LASTEXITCODE."
    }

    $archive = Join-Path $resolvedOutput 'O46-Maintenance.package.zip'
    if (-not (Test-Path -LiteralPath $archive -PathType Leaf)) {
        throw 'The signed O-46 package archive was not produced.'
    }

    Write-Host "PASS: O-46 signed Maintenance package built from $SourceCommitSha."
    Write-Host "Output directory: $resolvedOutput"
}
finally {
    if (Test-Path -LiteralPath $publishDirectory) {
        Remove-Item -LiteralPath $publishDirectory -Recurse -Force
    }
}
