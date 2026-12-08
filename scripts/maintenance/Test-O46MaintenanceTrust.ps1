[CmdletBinding()]
param([switch] $RequireSigningKey, [string] $SignerCertificateSha256)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $IsWindows -or -not [Environment]::Is64BitProcess) {
    throw 'O-46 trust verification requires 64-bit Windows PowerShell 7.'
}

$trustPath = 'SOFTWARE\MD-Gsm\O46Maintenance\Trust'
$providerPath = 'Registry::HKEY_LOCAL_MACHINE\SOFTWARE\MD-Gsm\O46Maintenance\Trust'
$rootStore = [System.Security.Cryptography.X509Certificates.X509Store]::new(
    [System.Security.Cryptography.X509Certificates.StoreName]::Root,
    [System.Security.Cryptography.X509Certificates.StoreLocation]::LocalMachine)

function Get-Sha256 {
    param([System.Security.Cryptography.X509Certificates.X509Certificate2] $Certificate)
    [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($Certificate.RawData)).ToLowerInvariant()
}

try {
    $key = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64)
    try {
        $trust = $key.OpenSubKey($trustPath, $false)
        if ($null -eq $trust) { throw 'Independent O-46 trust policy is absent.' }
        try {
            if ($trust.GetValueKind('TrustPolicyVersion') -ne [Microsoft.Win32.RegistryValueKind]::String -or
                [string]$trust.GetValue('TrustPolicyVersion') -cne '1') { throw 'TrustPolicyVersion is missing, malformed or unsupported.' }
            if ($trust.GetValueKind('PackageId') -ne [Microsoft.Win32.RegistryValueKind]::String -or
                [string]$trust.GetValue('PackageId') -cne 'MDGSM.O46.MAINTENANCE') { throw 'The independent trust policy PackageId is invalid.' }
            if ($trust.GetValueKind('MinimumPackageVersion') -ne [Microsoft.Win32.RegistryValueKind]::String) { throw 'MinimumPackageVersion has the wrong registry type.' }
            $minimumText = [string]$trust.GetValue('MinimumPackageVersion')
            if ($minimumText -notmatch '^[0-9]+\.[0-9]+\.[0-9]+$') { throw 'MinimumPackageVersion is not canonical.' }
            if ($trust.GetValueKind('RootCertificateSha256') -ne [Microsoft.Win32.RegistryValueKind]::String) { throw 'RootCertificateSha256 has the wrong registry type.' }
            $rootHash = ([string]$trust.GetValue('RootCertificateSha256') -replace '[: ]', '').ToLowerInvariant()
            if ($rootHash -notmatch '^[0-9a-f]{64}$') { throw 'Root certificate SHA-256 is malformed.' }
            if ($trust.GetValueKind('AllowedSignerSha256') -ne [Microsoft.Win32.RegistryValueKind]::MultiString) { throw 'AllowedSignerSha256 has the wrong registry type.' }
            $signerHashes = @($trust.GetValue('AllowedSignerSha256'))
            if ($signerHashes.Count -lt 1 -or $signerHashes.Count -gt 16) { throw 'The signer allow-list is empty or outside its bound.' }
            foreach ($hash in $signerHashes) {
                if ([string]$hash -notmatch '^[0-9a-f]{64}$') { throw 'A signer SHA-256 is malformed.' }
            }
            if (@($signerHashes | Sort-Object -Unique).Count -ne $signerHashes.Count) { throw 'The signer allow-list contains duplicates.' }
            $releaseSignerSid = $null
            try {
                $releaseSignerKind = $trust.GetValueKind('ReleaseSignerSid')
            }
            catch [ArgumentException] {
                $releaseSignerKind = $null
            }

            if ($null -ne $releaseSignerKind) {
                if ($releaseSignerKind -ne [Microsoft.Win32.RegistryValueKind]::String) {
                    throw 'ReleaseSignerSid has the wrong registry type.'
                }
                $releaseSignerSid = [string]$trust.GetValue('ReleaseSignerSid')
                if ([string]::IsNullOrWhiteSpace($releaseSignerSid)) {
                    throw 'ReleaseSignerSid is empty.'
                }
                $releaseSid = [System.Security.Principal.SecurityIdentifier]::new($releaseSignerSid)
                if ($releaseSid.IsWellKnown([System.Security.Principal.WellKnownSidType]::LocalSystemSid) -or
                    $releaseSid.IsWellKnown([System.Security.Principal.WellKnownSidType]::BuiltinAdministratorsSid) -or
                    $releaseSid.IsWellKnown([System.Security.Principal.WellKnownSidType]::BuiltinUsersSid) -or
                    $releaseSid.IsWellKnown([System.Security.Principal.WellKnownSidType]::WorldSid) -or
                    $releaseSid.IsWellKnown([System.Security.Principal.WellKnownSidType]::AuthenticatedUserSid) -or
                    $releaseSid.IsWellKnown([System.Security.Principal.WellKnownSidType]::InteractiveSid) -or
                    $releaseSid.IsWellKnown([System.Security.Principal.WellKnownSidType]::NetworkSid) -or
                    $releaseSid.IsWellKnown([System.Security.Principal.WellKnownSidType]::AnonymousSid)) {
                    throw 'ReleaseSignerSid must be a dedicated identity, not a broad built-in principal.'
                }
                $releaseSignerSid = $releaseSid.Value
            }
            $releaseSignerSid = $null
            try {
                if ($trust.GetValueKind('ReleaseSignerSid') -ne [Microsoft.Win32.RegistryValueKind]::String) {
                    throw 'ReleaseSignerSid has the wrong registry type.'
                }
                $releaseSignerSid = [string]$trust.GetValue('ReleaseSignerSid')
            }
            catch [ArgumentException] {
                $releaseSignerSid = $null
            }
            if ($null -ne $releaseSignerSid) {
                if ([string]::IsNullOrWhiteSpace($releaseSignerSid)) {
                    throw 'ReleaseSignerSid is empty.'
                }
                $sid = [System.Security.Principal.SecurityIdentifier]::new($releaseSignerSid)
                if ($sid.IsWellKnown([System.Security.Principal.WellKnownSidType]::LocalSystemSid) -or
                    $sid.IsWellKnown([System.Security.Principal.WellKnownSidType]::BuiltinAdministratorsSid) -or
                    $sid.IsWellKnown([System.Security.Principal.WellKnownSidType]::BuiltinUsersSid) -or
                    $sid.IsWellKnown([System.Security.Principal.WellKnownSidType]::WorldSid) -or
                    $sid.IsWellKnown([System.Security.Principal.WellKnownSidType]::AuthenticatedUserSid) -or
                    $sid.IsWellKnown([System.Security.Principal.WellKnownSidType]::InteractiveSid) -or
                    $sid.IsWellKnown([System.Security.Principal.WellKnownSidType]::NetworkSid) -or
                    $sid.IsWellKnown([System.Security.Principal.WellKnownSidType]::AnonymousSid)) {
                    throw 'ReleaseSignerSid must be a dedicated identity, not a broad built-in principal.'
                }
                $releaseSignerSid = $sid.Value
            }
        }
        finally { $trust.Dispose() }
    }
    finally { $key.Dispose() }

    $acl = Get-Acl -LiteralPath $providerPath
    if (-not $acl.AreAccessRulesProtected) { throw 'The O-46 trust policy ACL is inheriting permissions.' }
    $writerSids = @('S-1-5-18', 'S-1-5-32-544')
    $expectedRuleCount = if ($null -ne $releaseSignerSid) { 3 } else { 2 }
    if ($acl.Access.Count -ne $expectedRuleCount) {
        throw 'The O-46 trust policy ACL has an unexpected number of principals.'
    }
    $observedSids = @()
    foreach ($rule in $acl.Access) {
        $sid = $rule.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value
        if ($rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow -or
            $rule.InheritanceFlags -ne [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -or
            $rule.PropagationFlags -ne [System.Security.AccessControl.PropagationFlags]::None -or
            $rule.IsInherited) {
            throw 'The trust policy ACL contains a deny, inherited or non-canonical permission rule.'
        }
        if ($sid -in $writerSids) {
            $expectedRights = [System.Security.AccessControl.RegistryRights]::FullControl
        }
        elseif ($null -ne $releaseSignerSid -and $sid -ceq $releaseSignerSid) {
            $expectedRights = [System.Security.AccessControl.RegistryRights]::ReadKey
        }
        else {
            throw "The trust policy ACL includes an unapproved principal $sid."
        }
        if ($rule.RegistryRights -ne $expectedRights) {
            throw "The trust policy ACL grants incorrect rights to $sid."
        }
        $observedSids += $sid
    }
    $expectedSids = @($writerSids)
    if ($null -ne $releaseSignerSid) { $expectedSids += $releaseSignerSid }
    if (@($observedSids | Sort-Object -Unique).Count -ne $expectedSids.Count -or
        @($expectedSids | Where-Object { $_ -notin $observedSids }).Count -ne 0) {
        throw 'The trust policy ACL does not match the exact SYSTEM/Administrators writer and optional release-signer reader set.'
    }

    $rootStore.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadOnly)
    try {
        $roots = @($rootStore.Certificates | Where-Object { (Get-Sha256 $_) -ceq $rootHash })
        if ($roots.Count -ne 1) { throw 'Pinned root is absent or ambiguous in LocalMachine Trusted Root.' }
        $root = $roots[0]
        $now = [DateTime]::UtcNow
        if ($now -lt $root.NotBefore.ToUniversalTime() -or $now -ge $root.NotAfter.ToUniversalTime()) { throw 'Pinned root is outside its validity interval.' }
        $basic = @($root.Extensions | Where-Object { $_ -is [System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension] } | Select-Object -First 1)
        $usage = @($root.Extensions | Where-Object { $_ -is [System.Security.Cryptography.X509Certificates.X509KeyUsageExtension] } | Select-Object -First 1)
        if ($basic.Count -eq 0 -or -not $basic[0].CertificateAuthority -or $usage.Count -eq 0 -or
            -not $usage[0].KeyUsages.HasFlag([System.Security.Cryptography.X509Certificates.X509KeyUsageFlags]::KeyCertSign)) {
            throw 'Pinned root lacks required CA and KeyCertSign properties.'
        }
    }
    finally { $rootStore.Close() }

    if ($RequireSigningKey) {
        if ([string]::IsNullOrWhiteSpace($SignerCertificateSha256)) { throw '-SignerCertificateSha256 is required with -RequireSigningKey.' }
        $normalized = ($SignerCertificateSha256 -replace '[: ]', '').ToLowerInvariant()
        if (@($signerHashes | Where-Object { $_ -ceq $normalized }).Count -ne 1) { throw 'The requested local signing certificate is not independently pinned.' }
        $myStore = [System.Security.Cryptography.X509Certificates.X509Store]::new(
            [System.Security.Cryptography.X509Certificates.StoreName]::My,
            [System.Security.Cryptography.X509Certificates.StoreLocation]::LocalMachine)
        try {
            $myStore.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadOnly)
            $certs = @($myStore.Certificates | Where-Object { (Get-Sha256 $_) -ceq $normalized })
            if ($certs.Count -ne 1 -or -not $certs[0].HasPrivateKey) { throw 'The pinned signer/private key is not available in LocalMachine\My.' }
            $privateKey = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($certs[0])
            try {
                if ($privateKey -isnot [System.Security.Cryptography.RSACng] -or
                    $privateKey.Key.ExportPolicy -ne [System.Security.Cryptography.CngExportPolicies]::None -or
                    $privateKey.Key.KeySize -lt 3072) { throw 'The release signer key is not CNG RSA 3072+ with ExportPolicy=None.' }
            }
            finally { if ($null -ne $privateKey) { $privateKey.Dispose() } }
        }
        finally { $myStore.Close() }
    }

    Write-Host 'PASS: independent O-46 trust policy, root pin and ACL verified.'
    Write-Host "Minimum package version: $minimumText"
    Write-Host "Allowed signer count: $($signerHashes.Count)"
    Write-Host "Root certificate SHA-256: $rootHash"
    if ($RequireSigningKey) { Write-Host 'PASS: pinned non-exportable CNG signing key is present locally.' }
    else { Write-Host 'Target/verifier mode: no signer private key is required on this host.' }
}
finally { $rootStore.Dispose() }
