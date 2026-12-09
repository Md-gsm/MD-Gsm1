[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory = $true)][string] $IssuedCertificatePath,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string] $SignerIdentitySid,
    [Parameter(Mandatory = $true)][ValidatePattern('^[0-9A-Fa-f: ]{64,96}$')][string] $ExpectedSignerSha256,
    [Parameter(Mandatory = $true)][ValidatePattern('^[0-9A-Fa-f: ]{64,96}$')][string] $ExpectedRootSha256,
    [string[]] $IntermediateCertificatePath = @()
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $IsWindows -or -not [Environment]::Is64BitOperatingSystem -or -not [Environment]::Is64BitProcess) {
    throw 'Signer certificate acceptance requires 64-bit Windows PowerShell 7.'
}
$signerSid = $null
try {
    $signerSid = [System.Security.Principal.SecurityIdentifier]::new($SignerIdentitySid)
    [void] $signerSid.Translate([System.Security.Principal.NTAccount])
}
catch {
    throw 'SignerIdentitySid must resolve to one existing Windows release-signing identity.'
}
$identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
if ($identity.User?.Value -cne $signerSid.Value) {
    throw 'Accept the issued certificate as the exact dedicated release-signing identity whose SID owns the CNG key. Administrator membership by another account is not sufficient.'
}
$principal = [System.Security.Principal.WindowsPrincipal]::new($identity)
if (-not $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Signer certificate acceptance requires an elevated local Administrator token.'
}

function Get-Sha256 {
    param([System.Security.Cryptography.X509Certificates.X509Certificate2] $Certificate)
    [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($Certificate.RawData)).ToLowerInvariant()
}
function Normalize-Sha256 {
    param([string] $Value)
    $normalized = ($Value -replace '[: ]', '').ToLowerInvariant()
    if ($normalized -notmatch '^[0-9a-f]{64}$') { throw 'A certificate SHA-256 fingerprint is malformed.' }
    return $normalized
}

$issuedPath = (Resolve-Path -LiteralPath $IssuedCertificatePath -ErrorAction Stop).Path
$issued = [System.Security.Cryptography.X509Certificates.X509CertificateLoader]::LoadCertificate(
    [System.IO.File]::ReadAllBytes($issuedPath))
$intermediates = [System.Security.Cryptography.X509Certificates.X509Certificate2Collection]::new()
$rootStore = [System.Security.Cryptography.X509Certificates.X509Store]::new(
    [System.Security.Cryptography.X509Certificates.StoreName]::Root,
    [System.Security.Cryptography.X509Certificates.StoreLocation]::LocalMachine)
try {
    if ($issued.HasPrivateKey) { throw 'The issued certificate input must be public CER data; private keys are never imported from files.' }
    $signerHash = Get-Sha256 -Certificate $issued
    if ($signerHash -cne (Normalize-Sha256 $ExpectedSignerSha256)) {
        throw "Issued signer SHA-256 mismatch. Actual fingerprint: $signerHash"
    }
    $rootHashExpected = Normalize-Sha256 $ExpectedRootSha256

    $now = [DateTime]::UtcNow
    if ($now -lt $issued.NotBefore.ToUniversalTime() -or $now -ge $issued.NotAfter.ToUniversalTime()) {
        throw 'The issued signer certificate is outside its validity interval.'
    }

    $basic = @($issued.Extensions | Where-Object { $_ -is [System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension] } | Select-Object -First 1)
    $keyUsage = @($issued.Extensions | Where-Object { $_ -is [System.Security.Cryptography.X509Certificates.X509KeyUsageExtension] } | Select-Object -First 1)
    $eku = @($issued.Extensions | Where-Object { $_ -is [System.Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension] } | Select-Object -First 1)
    if ($basic.Count -gt 0 -and $basic[0].CertificateAuthority) { throw 'The issued package signer certificate must not be a CA.' }
    if ($keyUsage.Count -eq 0 -or -not $keyUsage[0].KeyUsages.HasFlag([System.Security.Cryptography.X509Certificates.X509KeyUsageFlags]::DigitalSignature)) {
        throw 'The issued signer certificate lacks DigitalSignature KeyUsage.'
    }
    if ($eku.Count -eq 0 -or @($eku[0].EnhancedKeyUsages | Where-Object { $_.Value -ceq '1.3.6.1.5.5.7.3.3' }).Count -eq 0) {
        throw 'The issued signer certificate lacks Code Signing EKU.'
    }
    $publicKey = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPublicKey($issued)
    try {
        if ($null -eq $publicKey -or $publicKey.KeySize -lt 3072) {
            throw 'The issued package signer must use an RSA public key of at least 3072 bits.'
        }
    }
    finally {
        if ($null -ne $publicKey) { $publicKey.Dispose() }
    }

    foreach ($path in $IntermediateCertificatePath) {
        $intermediatePath = (Resolve-Path -LiteralPath $path -ErrorAction Stop).Path
        $intermediate = [System.Security.Cryptography.X509Certificates.X509CertificateLoader]::LoadCertificate(
            [System.IO.File]::ReadAllBytes($intermediatePath))
        if ($intermediate.HasPrivateKey) { throw 'Intermediate certificate inputs must be public certificates only.' }
        [void] $intermediates.Add($intermediate)
    }

    $rootStore.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadOnly)
    try {
        $roots = @($rootStore.Certificates | Where-Object { (Get-Sha256 $_) -ceq $rootHashExpected })
        if ($roots.Count -ne 1) { throw 'The expected independently provisioned trust root is absent or ambiguous in LocalMachine Trusted Root.' }
        $root = $roots[0]
        $chain = [System.Security.Cryptography.X509Certificates.X509Chain]::new()
        try {
            $chain.ChainPolicy.TrustMode = [System.Security.Cryptography.X509Certificates.X509ChainTrustMode]::CustomRootTrust
            [void] $chain.ChainPolicy.CustomTrustStore.Add($root)
            foreach ($intermediate in $intermediates) { [void] $chain.ChainPolicy.ExtraStore.Add($intermediate) }
            $chain.ChainPolicy.RevocationMode = [System.Security.Cryptography.X509Certificates.X509RevocationMode]::Online
            $chain.ChainPolicy.RevocationFlag = [System.Security.Cryptography.X509Certificates.X509RevocationFlag]::ExcludeRoot
            $chain.ChainPolicy.VerificationFlags = [System.Security.Cryptography.X509Certificates.X509VerificationFlags]::NoFlag
            $chain.ChainPolicy.VerificationTime = $now
            $chain.ChainPolicy.UrlRetrievalTimeout = [TimeSpan]::FromSeconds(15)
            $chain.ChainPolicy.DisableCertificateDownloads = $true
            [void] $chain.ChainPolicy.ApplicationPolicy.Add([System.Security.Cryptography.Oid]::new('1.3.6.1.5.5.7.3.3'))
            if (-not $chain.Build($issued)) {
                $statuses = @($chain.ChainStatus | ForEach-Object { $_.Status.ToString() } | Sort-Object -Unique)
                throw "Issued signer chain is not trusted and non-revoked. Status: $($statuses -join ', ')"
            }
        }
        finally { $chain.Dispose() }
    }
    finally { $rootStore.Close() }

    $description = "Accept issued signer certificate $signerHash and bind it to the existing non-exportable machine CNG key."
    if ($PSCmdlet.ShouldProcess('LocalMachine\My', $description)) {
        $certreq = Join-Path $env:SystemRoot 'System32\certreq.exe'
        & $certreq -accept -machine $issuedPath
        if ($LASTEXITCODE -ne 0) {
            throw "certreq -accept failed with exit code $LASTEXITCODE. The issued certificate was not accepted."
        }

        $myStore = [System.Security.Cryptography.X509Certificates.X509Store]::new(
            [System.Security.Cryptography.X509Certificates.StoreName]::My,
            [System.Security.Cryptography.X509Certificates.StoreLocation]::LocalMachine)
        try {
            $myStore.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadOnly)
            $matches = @($myStore.Certificates | Where-Object { (Get-Sha256 $_) -ceq $signerHash })
            if ($matches.Count -ne 1 -or -not $matches[0].HasPrivateKey) {
                throw 'The issued public certificate did not bind to exactly one existing LocalMachine machine key.'
            }
            $privateKey = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($matches[0])
            try {
                if ($privateKey -isnot [System.Security.Cryptography.RSACng] -or
                    $privateKey.Key.ExportPolicy -ne [System.Security.Cryptography.CngExportPolicies]::None -or
                    $privateKey.Key.KeySize -lt 3072) {
                    throw 'The accepted signer key is not CNG RSA 3072+ with ExportPolicy=None. Do not use this certificate for package signing.'
                }
            }
            finally { if ($null -ne $privateKey) { $privateKey.Dispose() } }
        }
        finally { $myStore.Close() }

        Write-Host 'PASS: CA-issued signer certificate is bound to the local non-exportable CNG key.'
        Write-Host "Signer certificate SHA-256: $signerHash"
        Write-Host "Release identity SID: $($signerSid.Value)"
        Write-Host 'The private key remained in the LocalMachine CNG provider and was not exported.'
        Write-Host "Next, run Test-O46MaintenanceTrust.ps1 -RequireSigningKey -SignerCertificateSha256 $signerHash. This parameter is the SHA-256 pin, not the Windows SHA-1 store thumbprint."
    Write-Host 'The release builder separately accepts the SHA-1 thumbprint shown by certutil for LocalMachine\My.'
    }
}
finally {
    $rootStore.Dispose()
    foreach ($intermediate in $intermediates) { $intermediate.Dispose() }
    $issued.Dispose()
}
