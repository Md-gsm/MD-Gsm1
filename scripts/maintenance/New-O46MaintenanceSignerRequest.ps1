[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory = $true)][string] $OutputDirectory,
    [ValidatePattern('^[A-Za-z0-9 ._-]{3,80}$')][string] $SubjectCommonName = 'MD-Gsm O46 Maintenance Package Signer',
    [ValidatePattern('^[A-Za-z0-9 .()_-]{3,128}
    [ValidateRange(3072, 8192)][int] $KeyLength = 3072
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $IsWindows -or -not [Environment]::Is64BitProcess) {
    throw 'O-46 signer CSR generation requires 64-bit Windows PowerShell 7.'
}
$identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
$principal = [System.Security.Principal.WindowsPrincipal]::new($identity)
if (-not $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'O-46 signer CSR generation requires an elevated local Administrator token.'
}

$output = [System.IO.Path]::GetFullPath($OutputDirectory)
if (Test-Path -LiteralPath $output) {
    if (-not (Test-Path -LiteralPath $output -PathType Container) -or
        (Get-ChildItem -LiteralPath $output -Force | Measure-Object).Count -gt 0) {
        throw 'The CSR output directory must be absent or empty.'
    }
}
else { New-Item -ItemType Directory -Path $output -Force | Out-Null }

$signature = '$' + 'Windows NT' + '$'
$subject = "CN=$SubjectCommonName"
$infPath = Join-Path $output 'O46-Maintenance-Signer.inf'
$requestPath = Join-Path $output 'O46-Maintenance-Signer.req'
$lines = @(
    '[Version]',
    ('Signature="' + $signature + '"'),
    '',
    '[NewRequest]',
    ('Subject = "' + $subject + '"'),
    'MachineKeySet = TRUE',
    'Exportable = FALSE',
    'PrivateKeyArchive = FALSE',
    'UserProtected = FALSE',
    ('ProviderName = "' + $ProviderName + '"'),
    'KeyAlgorithm = RSA',
    ('KeyLength = ' + $KeyLength),
    'HashAlgorithm = sha256',
    'KeyUsage = 0x80',
    'RequestType = PKCS10',
    '',
    '[Extensions]',
    '2.5.29.37 = "{text}"',
    '_continue_ = "1.3.6.1.5.5.7.3.3"'
)
$inf = $lines -join [Environment]::NewLine

if (-not $PSCmdlet.ShouldProcess("LocalMachine CNG provider '$ProviderName'", "Create a non-exportable RSA $KeyLength code-signing key and CSR")) {
    return
}

try {
    [System.IO.File]::WriteAllText($infPath, $inf, [System.Text.UTF8Encoding]::new($false))
    $certreq = Join-Path $env:SystemRoot 'System32\certreq.exe'
    & $certreq -new -machine $infPath $requestPath
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $requestPath -PathType Leaf)) {
        throw "certreq -new failed with exit code $LASTEXITCODE."
    }

    Write-Host 'PASS: non-exportable machine CNG private key and PKCS#10 request created.'
    Write-Host "Request file: $requestPath"
    Write-Host "Provider: $ProviderName"
    Write-Host "Key length: $KeyLength"
    Write-Host 'Submit the CSR to the approved CA. Do not copy, export or archive the private key.'
    Write-Host 'After issuance, accept the public certificate on this same host with:'
    Write-Host '  certreq.exe -accept -machine <issued-signer.cer>'
}
finally {
    if (Test-Path -LiteralPath $infPath) { Remove-Item -LiteralPath $infPath -Force }
}
)][string] $ProviderName = 'Microsoft Software Key Storage Provider',
    [ValidateRange(3072, 8192)][int] $KeyLength = 3072
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $IsWindows -or -not [Environment]::Is64BitProcess) {
    throw 'O-46 signer CSR generation requires 64-bit Windows PowerShell 7.'
}
$identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
$principal = [System.Security.Principal.WindowsPrincipal]::new($identity)
if (-not $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'O-46 signer CSR generation requires an elevated local Administrator token.'
}

$output = [System.IO.Path]::GetFullPath($OutputDirectory)
if (Test-Path -LiteralPath $output) {
    if (-not (Test-Path -LiteralPath $output -PathType Container) -or
        (Get-ChildItem -LiteralPath $output -Force | Measure-Object).Count -gt 0) {
        throw 'The CSR output directory must be absent or empty.'
    }
}
else { New-Item -ItemType Directory -Path $output -Force | Out-Null }

$signature = '$' + 'Windows NT' + '$'
$subject = "CN=$SubjectCommonName"
$infPath = Join-Path $output 'O46-Maintenance-Signer.inf'
$requestPath = Join-Path $output 'O46-Maintenance-Signer.req'
$lines = @(
    '[Version]',
    ('Signature="' + $signature + '"'),
    '',
    '[NewRequest]',
    ('Subject = "' + $subject + '"'),
    'MachineKeySet = TRUE',
    'Exportable = FALSE',
    'PrivateKeyArchive = FALSE',
    'UserProtected = FALSE',
    ('ProviderName = "' + $ProviderName + '"'),
    'KeyAlgorithm = RSA',
    ('KeyLength = ' + $KeyLength),
    'HashAlgorithm = sha256',
    'KeyUsage = 0x80',
    'RequestType = PKCS10',
    '',
    '[Extensions]',
    '2.5.29.37 = "{text}"',
    '_continue_ = "1.3.6.1.5.5.7.3.3'
)
$inf = $lines -join [Environment]::NewLine

if (-not $PSCmdlet.ShouldProcess("LocalMachine CNG provider '$ProviderName'", "Create a non-exportable RSA $KeyLength code-signing key and CSR")) {
    return
}

try {
    [System.IO.File]::WriteAllText($infPath, $inf, [System.Text.UTF8Encoding]::new($false))
    $certreq = Join-Path $env:SystemRoot 'System32\certreq.exe'
    & $certreq -new -machine $infPath $requestPath
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $requestPath -PathType Leaf)) {
        throw "certreq -new failed with exit code $LASTEXITCODE."
    }

    Write-Host 'PASS: non-exportable machine CNG private key and PKCS#10 request created.'
    Write-Host "Request file: $requestPath"
    Write-Host "Provider: $ProviderName"
    Write-Host "Key length: $KeyLength"
    Write-Host 'Submit the CSR to the approved CA. Do not copy, export or archive the private key.'
    Write-Host 'After issuance, accept the public certificate on this same host with:'
    Write-Host '  certreq.exe -accept -machine <issued-signer.cer>'
}
finally {
    if (Test-Path -LiteralPath $infPath) { Remove-Item -LiteralPath $infPath -Force }
}
