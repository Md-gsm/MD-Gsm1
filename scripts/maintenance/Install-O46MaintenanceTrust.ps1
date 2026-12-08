[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory = $true)][string] $RootCertificatePath,
    [Parameter(Mandatory = $true)][ValidatePattern('^[0-9A-Fa-f: ]{64,96}$')][string] $ExpectedRootSha256,
    [Parameter(Mandatory = $true)][string[]] $SignerCertificatePath,
    [Parameter(Mandatory = $true)][ValidatePattern('^[0-9A-Fa-f: ]{64,96}$')][string[]] $ExpectedSignerSha256,
    [Parameter(Mandatory = $true)][ValidatePattern('^[0-9]+\.[0-9]+\.[0-9]+$')][string] $MinimumPackageVersion,
    [string[]] $IntermediateCertificatePath = @(),
    [string] $ReleaseSignerIdentitySid,
    [switch] $ClearReleaseSignerIdentity,
    [switch] $ReplaceRootPin,
    [switch] $ReplaceSignerAllowList
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$trustPath = 'SOFTWARE\MD-Gsm\O46Maintenance\Trust'
$providerPath = 'Registry::HKEY_LOCAL_MACHINE\SOFTWARE\MD-Gsm\O46Maintenance\Trust'
$packageId = 'MDGSM.O46.MAINTENANCE'
$policyVersion = '1'
$codeSigningEkuOid = '1.3.6.1.5.5.7.3.3'

function Get-CertificateSha256 {
    param([System.Security.Cryptography.X509Certificates.X509Certificate2] $Certificate)
    [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($Certificate.RawData)).ToLowerInvariant()
}
function Normalize-Sha256 {
    param([string] $Value)
    $valueNormalized = ($Value -replace '[: ]', '').ToLowerInvariant()
    if ($valueNormalized -notmatch '^[0-9a-f]{64}$') { throw 'A certificate SHA-256 fingerprint is malformed.' }
    return $valueNormalized
}
function Import-PublicCertificate {
    param([string] $Path)
    $resolved = (Resolve-Path -LiteralPath $Path -ErrorAction Stop).Path
    $certificate = [System.Security.Cryptography.X509Certificates.X509CertificateLoader]::LoadCertificate(
        [System.IO.File]::ReadAllBytes($resolved))
    return $certificate
}
function Assert-CurrentCertificate {
    param([System.Security.Cryptography.X509Certificates.X509Certificate2] $Certificate)
    $now = [DateTime]::UtcNow
    if ($now -lt $Certificate.NotBefore.ToUniversalTime() -or $now -ge $Certificate.NotAfter.ToUniversalTime()) {
        throw "Certificate '$($Certificate.Subject)' is outside its validity interval."
    }
    if ($Certificate.HasPrivateKey) { throw 'Public trust input must not contain a private key.' }
}
function Assert-CodeSigningLeaf {
    param([System.Security.Cryptography.X509Certificates.X509Certificate2] $Certificate)
    $basic = @($Certificate.Extensions | Where-Object { $_ -is [System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension] } | Select-Object -First 1)
    $usage = @($Certificate.Extensions | Where-Object { $_ -is [System.Security.Cryptography.X509Certificates.X509KeyUsageExtension] } | Select-Object -First 1)
    $eku = @($Certificate.Extensions | Where-Object { $_ -is [System.Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension] } | Select-Object -First 1)
    if ($basic.Count -gt 0 -and $basic[0].CertificateAuthority) { throw 'A CA certificate cannot be used directly as the O-46 package signer.' }
    if ($usage.Count -eq 0 -or -not $usage[0].KeyUsages.HasFlag([System.Security.Cryptography.X509Certificates.X509KeyUsageFlags]::DigitalSignature)) {
        throw 'The package signer lacks DigitalSignature KeyUsage.'
    }
    if ($eku.Count -eq 0 -or @($eku[0].EnhancedKeyUsages | Where-Object { $_.Value -ceq $codeSigningEkuOid }).Count -eq 0) {
        throw 'The package signer lacks the Code Signing EKU.'
    }
    $publicKey = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPublicKey($Certificate)
    try {
        if ($null -eq $publicKey -or $publicKey.KeySize -lt 3072) {
            throw 'The package signer must use an RSA public key of at least 3072 bits.'
        }
    }
    finally {
        if ($null -ne $publicKey) { $publicKey.Dispose() }
    }
    Assert-CurrentCertificate -Certificate $Certificate
}
function Assert-SignerChain {
    param(
        [System.Security.Cryptography.X509Certificates.X509Certificate2] $Signer,
        [System.Security.Cryptography.X509Certificates.X509Certificate2] $Root,
        [System.Security.Cryptography.X509Certificates.X509Certificate2Collection] $Intermediates
    )
    $chain = [System.Security.Cryptography.X509Certificates.X509Chain]::new()
    try {
        $chain.ChainPolicy.TrustMode = [System.Security.Cryptography.X509Certificates.X509ChainTrustMode]::CustomRootTrust
        [void] $chain.ChainPolicy.CustomTrustStore.Add($Root)
        foreach ($intermediate in $Intermediates) { [void] $chain.ChainPolicy.ExtraStore.Add($intermediate) }
        $chain.ChainPolicy.RevocationMode = [System.Security.Cryptography.X509Certificates.X509RevocationMode]::Online
        $chain.ChainPolicy.RevocationFlag = [System.Security.Cryptography.X509Certificates.X509RevocationFlag]::ExcludeRoot
        $chain.ChainPolicy.VerificationFlags = [System.Security.Cryptography.X509Certificates.X509VerificationFlags]::NoFlag
        $chain.ChainPolicy.VerificationTime = [DateTime]::UtcNow
        $chain.ChainPolicy.UrlRetrievalTimeout = [TimeSpan]::FromSeconds(15)
        $chain.ChainPolicy.DisableCertificateDownloads = $true
        [void] $chain.ChainPolicy.ApplicationPolicy.Add([System.Security.Cryptography.Oid]::new($codeSigningEkuOid))
        if (-not $chain.Build($Signer)) {
            $statuses = @($chain.ChainStatus | ForEach-Object { $_.Status.ToString() } | Sort-Object -Unique)
            throw "Signer chain is not trusted and non-revoked. Status: $($statuses -join ', ')"
        }
    }
    finally { $chain.Dispose() }
}

if (-not $IsWindows -or -not [Environment]::Is64BitOperatingSystem -or -not [Environment]::Is64BitProcess) {
    throw 'Trust provisioning must run in 64-bit PowerShell on x64 Windows.'
}
$identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
$principal = [System.Security.Principal.WindowsPrincipal]::new($identity)
if (-not $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Trust provisioning requires an elevated local Administrator token.'
}
if ($SignerCertificatePath.Count -lt 1 -or $SignerCertificatePath.Count -gt 16 -or
    $ExpectedSignerSha256.Count -ne $SignerCertificatePath.Count) {
    throw 'Supply one to sixteen signer certificates and the same number of independently verified SHA-256 fingerprints.'
}
$minimumVersion = [Version]::new(0, 0, 0)
if (-not [Version]::TryParse($MinimumPackageVersion, [ref]$minimumVersion) -or
    $minimumVersion.Revision -ge 0 -or
    $minimumVersion.ToString(3) -cne $MinimumPackageVersion) {
    throw 'The minimum package version must be canonical three-part numeric text.'
}

$root = Import-PublicCertificate -Path $RootCertificatePath
$signers = [System.Collections.Generic.List[System.Security.Cryptography.X509Certificates.X509Certificate2]]::new()
$intermediates = [System.Security.Cryptography.X509Certificates.X509Certificate2Collection]::new()
try {
    Assert-CurrentCertificate -Certificate $root
    $rootBasic = @($root.Extensions | Where-Object { $_ -is [System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension] } | Select-Object -First 1)
    $rootUsage = @($root.Extensions | Where-Object { $_ -is [System.Security.Cryptography.X509Certificates.X509KeyUsageExtension] } | Select-Object -First 1)
    if ($rootBasic.Count -eq 0 -or -not $rootBasic[0].CertificateAuthority -or
        $rootUsage.Count -eq 0 -or -not $rootUsage[0].KeyUsages.HasFlag([System.Security.Cryptography.X509Certificates.X509KeyUsageFlags]::KeyCertSign)) {
        throw 'The selected root must be a currently valid CA certificate with KeyCertSign usage.'
    }
    $rootHash = Get-CertificateSha256 -Certificate $root
    if ($rootHash -cne (Normalize-Sha256 $ExpectedRootSha256)) { throw "Root SHA-256 mismatch. Actual fingerprint: $rootHash" }

    foreach ($path in $IntermediateCertificatePath) {
        $intermediate = Import-PublicCertificate -Path $path
        Assert-CurrentCertificate -Certificate $intermediate
        [void] $intermediates.Add($intermediate)
    }

    $newSignerHashes = [System.Collections.Generic.List[string]]::new()
    for ($index = 0; $index -lt $SignerCertificatePath.Count; $index++) {
        $signer = Import-PublicCertificate -Path $SignerCertificatePath[$index]
        Assert-CodeSigningLeaf -Certificate $signer
        $signerHash = Get-CertificateSha256 -Certificate $signer
        if ($signerHash -cne (Normalize-Sha256 $ExpectedSignerSha256[$index])) {
            $signer.Dispose()
            throw "Signer SHA-256 mismatch at index $index. Actual fingerprint: $signerHash"
        }
        Assert-SignerChain -Signer $signer -Root $root -Intermediates $intermediates
        if ($newSignerHashes.Contains($signerHash)) {
            $signer.Dispose()
            throw 'The signer certificate list contains a duplicate SHA-256 fingerprint.'
        }
        $newSignerHashes.Add($signerHash)
        $signers.Add($signer)
    }

    $store = [System.Security.Cryptography.X509Certificates.X509Store]::new(
        [System.Security.Cryptography.X509Certificates.StoreName]::Root,
        [System.Security.Cryptography.X509Certificates.StoreLocation]::LocalMachine)
    try {
        $store.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadWrite)
        $matchingRoots = @($store.Certificates | Where-Object { (Get-CertificateSha256 $_) -ceq $rootHash })
        if ($matchingRoots.Count -gt 1) { throw 'The exact O-46 root appears more than once in LocalMachine Trusted Root.' }

        $registryBase = [Microsoft.Win32.RegistryKey]::OpenBaseKey(
            [Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64)
        try {
            $existingTrust = $registryBase.OpenSubKey($trustPath, $false)
            $existingRootHash = $null
            $existingMinimum = $null
            $existingSigners = @()
            $existingReleaseSignerSid = $null
            if ($null -ne $existingTrust) {
                try {
                    $existingRootHash = [string]$existingTrust.GetValue('RootCertificateSha256', $null)
                    $existingMinimum = [string]$existingTrust.GetValue('MinimumPackageVersion', $null)
                    $existingSigners = @($existingTrust.GetValue('AllowedSignerSha256', @()))
                    $existingReleaseSignerSid = [string]$existingTrust.GetValue('ReleaseSignerSid', $null)
                }
                finally { $existingTrust.Dispose() }
            }
            if (-not [string]::IsNullOrWhiteSpace($existingRootHash) -and
                (Normalize-Sha256 $existingRootHash) -cne $rootHash -and -not $ReplaceRootPin) {
                throw 'An existing different root pin is configured. Root rotation requires -ReplaceRootPin.'
            }
            if (-not [string]::IsNullOrWhiteSpace($existingMinimum)) {
                $currentMinimum = [Version]::Parse($existingMinimum)
                if ($minimumVersion -lt $currentMinimum) {
                    throw "The minimum package version cannot be lowered from $currentMinimum to $minimumVersion."
                }
            }

            if ($ClearReleaseSignerIdentity -and -not [string]::IsNullOrWhiteSpace($ReleaseSignerIdentitySid)) {
                throw 'Specify either -ReleaseSignerIdentitySid or -ClearReleaseSignerIdentity, not both.'
            }

            $finalReleaseSignerSid = $null
            if (-not $ClearReleaseSignerIdentity) {
                $sidInput = if (-not [string]::IsNullOrWhiteSpace($ReleaseSignerIdentitySid)) {
                    $ReleaseSignerIdentitySid
                }
                else {
                    $existingReleaseSignerSid
                }

                if (-not [string]::IsNullOrWhiteSpace($sidInput)) {
                    try {
                        $releaseSid = [System.Security.Principal.SecurityIdentifier]::new($sidInput)
                        $releaseAccount = $releaseSid.Translate([System.Security.Principal.NTAccount]).Value
                    }
                    catch {
                        throw 'ReleaseSignerIdentitySid must resolve to one existing dedicated Windows user or service identity.'
                    }

                    $forbiddenReleaseSids = @(
                        'S-1-1-0', 'S-1-5-7', 'S-1-5-2', 'S-1-5-4', 'S-1-5-6',
                        'S-1-5-11', 'S-1-5-18', 'S-1-5-19', 'S-1-5-20',
                        'S-1-5-32-544', 'S-1-5-32-545'
                    )
                    if ($releaseSid.Value -in $forbiddenReleaseSids) {
                        throw 'ReleaseSignerIdentitySid must be a dedicated identity, not a broad built-in principal.'
                    }
                    $finalReleaseSignerSid = $releaseSid.Value
                }
            }

            $finalSignerHashes = [System.Collections.Generic.List[string]]::new()
            if (-not $ReplaceSignerAllowList) {
                foreach ($oldSigner in $existingSigners) {
                    $normalizedOld = Normalize-Sha256 ([string]$oldSigner)
                    if (-not $finalSignerHashes.Contains($normalizedOld)) { $finalSignerHashes.Add($normalizedOld) }
                }
            }
            foreach ($newSigner in $newSignerHashes) {
                if (-not $finalSignerHashes.Contains($newSigner)) { $finalSignerHashes.Add($newSigner) }
            }
            if ($finalSignerHashes.Count -gt 16) { throw 'The resulting signer allow-list exceeds sixteen entries.' }

            $description = "Provision root $rootHash, $($newSignerHashes.Count) verified signer(s), and minimum package version $MinimumPackageVersion."
            if ($PSCmdlet.ShouldProcess('LocalMachine Trusted Root, Intermediate CA store and HKLM O-46 Maintenance trust policy', $description)) {
                if ($matchingRoots.Count -eq 0) { [void] $store.Add($root) }

                $intermediateStore = [System.Security.Cryptography.X509Certificates.X509Store]::new(
                    [System.Security.Cryptography.X509Certificates.StoreName]::CertificateAuthority,
                    [System.Security.Cryptography.X509Certificates.StoreLocation]::LocalMachine)
                try {
                    $intermediateStore.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadWrite)
                    foreach ($intermediate in $intermediates) {
                        $intermediateBasic = @($intermediate.Extensions | Where-Object { $_ -is [System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension] } | Select-Object -First 1)
                        $intermediateUsage = @($intermediate.Extensions | Where-Object { $_ -is [System.Security.Cryptography.X509Certificates.X509KeyUsageExtension] } | Select-Object -First 1)
                        if ($intermediateBasic.Count -eq 0 -or -not $intermediateBasic[0].CertificateAuthority -or
                            $intermediateUsage.Count -eq 0 -or
                            -not $intermediateUsage[0].KeyUsages.HasFlag([System.Security.Cryptography.X509Certificates.X509KeyUsageFlags]::KeyCertSign)) {
                            throw 'An intermediate certificate must be a valid CA with KeyCertSign before it can be installed.'
                        }
                        $intermediateHash = Get-CertificateSha256 -Certificate $intermediate
                        $existingIntermediates = @($intermediateStore.Certificates | Where-Object { (Get-CertificateSha256 $_) -ceq $intermediateHash })
                        if ($existingIntermediates.Count -gt 1) {
                            throw "Intermediate certificate $intermediateHash appears more than once in LocalMachine CA store."
                        }
                        if ($existingIntermediates.Count -eq 0) { [void] $intermediateStore.Add($intermediate) }
                    }
                }
                finally {
                    $intermediateStore.Close()
                    $intermediateStore.Dispose()
                }

                [void] (New-Item -Path $providerPath -Force)
                $policyKey = [Microsoft.Win32.RegistryKey]::OpenBaseKey(
                    [Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64)
                try {
                    $writable = $policyKey.CreateSubKey($trustPath, $true)
                    try {
                        $writable.SetValue('TrustPolicyVersion', $policyVersion, [Microsoft.Win32.RegistryValueKind]::String)
                        $writable.SetValue('PackageId', $packageId, [Microsoft.Win32.RegistryValueKind]::String)
                        $writable.SetValue('MinimumPackageVersion', $MinimumPackageVersion, [Microsoft.Win32.RegistryValueKind]::String)
                        $writable.SetValue('RootCertificateSha256', $rootHash, [Microsoft.Win32.RegistryValueKind]::String)
                        $writable.SetValue('AllowedSignerSha256', [string[]]$finalSignerHashes.ToArray(), [Microsoft.Win32.RegistryValueKind]::MultiString)
                        if ($null -ne $finalReleaseSignerSid) {
                            $writable.SetValue('ReleaseSignerSid', $finalReleaseSignerSid, [Microsoft.Win32.RegistryValueKind]::String)
                        }
                        else {
                            $writable.DeleteValue('ReleaseSignerSid', $false)
                        }
                    }
                    finally { $writable.Dispose() }
                }
                finally { $policyKey.Dispose() }

                $acl = Get-Acl -LiteralPath $providerPath
                $acl.SetAccessRuleProtection($true, $false)
                foreach ($rule in @($acl.Access)) { $acl.RemoveAccessRuleSpecific($rule) }
                $rights = [System.Security.AccessControl.RegistryRights]::FullControl
                $inheritance = [System.Security.AccessControl.InheritanceFlags]::ContainerInherit
                $propagation = [System.Security.AccessControl.PropagationFlags]::None
                $allow = [System.Security.AccessControl.AccessControlType]::Allow
                $systemSid = [System.Security.Principal.SecurityIdentifier]::new('S-1-5-18')
                $adminsSid = [System.Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
                $acl.AddAccessRule([System.Security.AccessControl.RegistryAccessRule]::new($systemSid, $rights, $inheritance, $propagation, $allow))
                $acl.AddAccessRule([System.Security.AccessControl.RegistryAccessRule]::new($adminsSid, $rights, $inheritance, $propagation, $allow))
                if ($null -ne $finalReleaseSignerSid) {
                    $releaseSidForAcl = [System.Security.Principal.SecurityIdentifier]::new($finalReleaseSignerSid)
                    $acl.AddAccessRule([System.Security.AccessControl.RegistryAccessRule]::new(
                        $releaseSidForAcl,
                        [System.Security.AccessControl.RegistryRights]::ReadKey,
                        $inheritance,
                        $propagation,
                        $allow))
                }
                Set-Acl -LiteralPath $providerPath -AclObject $acl
                $verifiedAcl = Get-Acl -LiteralPath $providerPath
                $expectedAclRuleCount = if ($null -ne $finalReleaseSignerSid) { 3 } else { 2 }
                if (-not $verifiedAcl.AreAccessRulesProtected -or $verifiedAcl.Access.Count -ne $expectedAclRuleCount) {
                    throw 'The persisted O-46 trust policy ACL did not match the exact approved writer/read-only principal set.'
                }
                $observedAclSids = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
                foreach ($rule in $verifiedAcl.Access) {
                    $sid = $rule.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value
                    if (-not $observedAclSids.Add($sid)) {
                        throw "The persisted O-46 trust policy ACL contains a duplicate SID: $sid."
                    }

                    $expectedRights = if ($sid -ceq 'S-1-5-18' -or $sid -ceq 'S-1-5-32-544') {
                        [System.Security.AccessControl.RegistryRights]::FullControl
                    }
                    elseif ($null -ne $finalReleaseSignerSid -and $sid -ceq $finalReleaseSignerSid) {
                        [System.Security.AccessControl.RegistryRights]::ReadKey
                    }
                    else {
                        throw 'The persisted O-46 trust policy ACL contains an unexpected principal.'
                    }

                    if ($rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow -or
                        $rule.RegistryRights -ne $expectedRights -or
                        $rule.InheritanceFlags -ne [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -or
                        $rule.PropagationFlags -ne [System.Security.AccessControl.PropagationFlags]::None -or
                        $rule.IsInherited) {
                        throw 'The persisted O-46 trust policy ACL contains an unexpected permission.'
                    }
                }

                $expectedAclSids = @('S-1-5-18', 'S-1-5-32-544')
                if ($null -ne $finalReleaseSignerSid) { $expectedAclSids += $finalReleaseSignerSid }
                if ($observedAclSids.Count -ne $expectedAclSids.Count -or
                    @($expectedAclSids | Where-Object { -not $observedAclSids.Contains($_) }).Count -ne 0) {
                    throw 'The persisted O-46 trust policy ACL does not contain the exact SYSTEM/Administrators writer and optional release-signer reader SID set.'
                }

                Write-Host 'PASS: independent O-46 trust policy provisioned.'
                Write-Host "Root certificate SHA-256: $rootHash"
                Write-Host 'Allowed signer certificate SHA-256:'
                $finalSignerHashes | Sort-Object | ForEach-Object { Write-Host "  $_" }
                Write-Host "Minimum package version: $MinimumPackageVersion"
                Write-Host 'Registry ACL writers: LOCAL SYSTEM and BUILTIN Administrators receive FullControl.'
                if ($null -ne $finalReleaseSignerSid) {
                    Write-Host "Registry ACL reader: $releaseAccount ($finalReleaseSignerSid) receives ReadKey only."
                }
                Write-Host 'No private key was imported or exported.'
            }
        }
        finally { $registryBase.Dispose() }
    }
    finally { $store.Close(); $store.Dispose() }
}
finally {
    foreach ($signer in $signers) { $signer.Dispose() }
    foreach ($intermediate in $intermediates) { $intermediate.Dispose() }
    $root.Dispose()
}
