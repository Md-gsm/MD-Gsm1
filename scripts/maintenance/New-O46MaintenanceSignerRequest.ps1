[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory = $true)]
    [string] $OutputDirectory,

    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string] $SignerIdentitySid,

    [ValidatePattern('^[A-Za-z0-9 ._-]{3,80}$')]
    [string] $SubjectCommonName = 'MD-Gsm O46 Maintenance Package Signer',

    [ValidatePattern('^[A-Za-z0-9 .()_-]{3,128}$')]
    [string] $ProviderName = 'Microsoft Software Key Storage Provider',

    [ValidateRange(3072, 8192)]
    [int] $KeyLength = 3072
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not $IsWindows -or -not [Environment]::Is64BitProcess) {
    throw 'O-46 signer CSR generation requires 64-bit Windows PowerShell 7.'
}

try {
    $signerSid = [System.Security.Principal.SecurityIdentifier]::new($SignerIdentitySid)
    $signerAccount = $signerSid.Translate([System.Security.Principal.NTAccount]).Value
}
catch {
    throw 'SignerIdentitySid must resolve to one existing Windows user or service identity.'
}

$forbiddenSignerSids = @(
    'S-1-1-0',       # Everyone
    'S-1-5-7',       # Anonymous
    'S-1-5-2',       # Network
    'S-1-5-4',       # Interactive
    'S-1-5-6',       # Service
    'S-1-5-11',      # Authenticated Users
    'S-1-5-18',      # LOCAL SYSTEM
    'S-1-5-19',      # LOCAL SERVICE
    'S-1-5-20',      # NETWORK SERVICE
    'S-1-5-32-544',  # BUILTIN Administrators
    'S-1-5-32-545'   # BUILTIN Users
)
if ($signerSid.Value -in $forbiddenSignerSids) {
    throw 'The signing identity must be a dedicated user or service SID, not a broad built-in principal.'
}

$identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
$currentSid = $identity.User?.Value
if ($currentSid -cne $signerSid.Value) {
    throw 'Generate the CSR as the exact dedicated release-signing identity whose SID owns the CNG key. Administrator membership by another account is not sufficient.'
}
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
else {
    New-Item -ItemType Directory -Path $output -Force | Out-Null
}

$signature = '$' + 'Windows NT' + '$'
$subject = "CN=$SubjectCommonName"
$securityDescriptor = 'O:' + $signerSid.Value + 'D:P(A;;GA;;;SY)(A;;GA;;;' + $signerSid.Value + ')'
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
    ('SecurityDescriptor = "' + $securityDescriptor + '"'),
    'RequestType = PKCS10',
    '',
    '[Extensions]',
    '2.5.29.37 = "{text}"',
    '_continue_ = "1.3.6.1.5.5.7.3.3"'
)
$inf = $lines -join [Environment]::NewLine

$description = "Create an RSA $KeyLength non-exportable machine CNG key. Its DACL grants GenericAll only to LOCAL SYSTEM and $signerAccount ($($signerSid.Value))."
if (-not $PSCmdlet.ShouldProcess("LocalMachine CNG provider '$ProviderName'", $description)) {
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
    Write-Host "Key DACL: LOCAL SYSTEM and $signerAccount ($($signerSid.Value)) only."
    Write-Host 'Submit the CSR to the approved CA. Do not copy, export or archive the private key.'
    Write-Host 'Accept the issued public certificate on this same host using the approved release identity.'
}
finally {
    if (Test-Path -LiteralPath $infPath) {
        Remove-Item -LiteralPath $infPath -Force
    }
}
