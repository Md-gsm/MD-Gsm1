[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][ValidatePattern('^[0-9A-Fa-f]{40}$')][string] $RootCaThumbprint,
    [Parameter(Mandatory = $true)][string] $ProtectedApiSecretsDirectory,
    [Parameter(Mandatory = $true)][string] $ProvisioningAdminSid,
    [string] $ExpectedLeafSha256Fingerprint,
    [string] $ExpectedRootSha256Fingerprint,
    [switch] $AllowInitialProvisioning,
    [switch] $AllowRotation
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Security -ErrorAction Stop

$clientAuthenticationOid = '1.3.6.1.5.5.7.3.2'
$certificateSubject = 'CN=MD-Gsm AuditSecurity Outbox Worker'
$ingestionConnectionFile = Join-Path $ProtectedApiSecretsDirectory 'audit-ingestion-connection.dpapi'
$workerConnectionFile = Join-Path $ProtectedApiSecretsDirectory 'audit-outbox-worker-connection.dpapi'

function Assert-PrivilegedProvisioningCaller {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $sid = $identity.User.Value
    if ($sid -cne 'S-1-5-18') {
        $principal = [Security.Principal.WindowsPrincipal]::new($identity)
        if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
            throw 'AuditSecurity machine certificate provisioning requires LocalSystem or an elevated local administrator.'
        }
    }
}

function Get-ServiceSid {
    $output = & (Join-Path $env:windir 'System32\sc.exe') showsid 'MDGsmApi' 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw 'Service Control Manager could not resolve the MDGsmApi service SID.'
    }
    $match = [regex]::Match(($output -join [Environment]::NewLine), 'S-1-5-80-(?:[0-9]+-){4}[0-9]+')
    if (-not $match.Success) {
        throw 'Service Control Manager returned no valid MDGsmApi service SID.'
    }
    return $match.Value
}

function Get-Sha256Fingerprint([System.Security.Cryptography.X509Certificates.X509Certificate2] $Certificate) {
    $algorithm = [Security.Cryptography.SHA256]::Create()
    try {
        $digest = $algorithm.ComputeHash($Certificate.RawData)
        try { return [BitConverter]::ToString($digest).Replace('-', '') }
        finally { [Array]::Clear($digest, 0, $digest.Length) }
    } finally {
        $algorithm.Dispose()
    }
}

function Test-ClientAuthenticationUsage($Certificate) {
    $extensions = @($Certificate.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.37' })
    if ($extensions.Count -ne 1) { return $false }
    $eku = [System.Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension]$extensions[0]
    return ($eku.EnhancedKeyUsages.Count -eq 1 -and
        @($eku.EnhancedKeyUsages | Where-Object { $_.Value -eq $clientAuthenticationOid }).Count -eq 1)
}

function Test-LeafCertificate(
    [System.Security.Cryptography.X509Certificates.X509Certificate2] $Certificate,
    [System.Security.Cryptography.X509Certificates.X509Certificate2] $Root,
    [string] $ExpectedFingerprint,
    [bool] $AllowExpired = $false
) {
    if ($null -eq $Certificate -or -not $Certificate.HasPrivateKey) { return $false }
    if ($Certificate.Subject -cne $certificateSubject -or $Certificate.Issuer -cne $Root.Subject) { return $false }
    $now = [DateTime]::UtcNow
    if ($Certificate.NotBefore.ToUniversalTime() -gt $now -or
        (-not $AllowExpired -and $Certificate.NotAfter.ToUniversalTime() -le $now)) { return $false }
    if (-not [string]::Equals($Certificate.SignatureAlgorithm.Value, '1.2.840.113549.1.1.11', [StringComparison]::Ordinal)) { return $false }
    if (-not (Test-ClientAuthenticationUsage $Certificate)) { return $false }

    $basicConstraints = @($Certificate.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.19' })
    if ($basicConstraints.Count -ne 1 -or
        ([System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]$basicConstraints[0]).CertificateAuthority) {
        return $false
    }

    $keyUsageExtensions = @($Certificate.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.15' })
    if ($keyUsageExtensions.Count -ne 1) { return $false }
    $keyUsage = [System.Security.Cryptography.X509Certificates.X509KeyUsageExtension]$keyUsageExtensions[0]
    if ($keyUsage.KeyUsages -ne [Security.Cryptography.X509Certificates.X509KeyUsageFlags]::DigitalSignature) { return $false }

    $rsa = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($Certificate)
    if ($null -eq $rsa) { return $false }
    try {
        if ($rsa.KeySize -lt 3072 -or $rsa -isnot [System.Security.Cryptography.RSACng]) { return $false }
        if ($rsa.Key.Provider.Provider -cne 'Microsoft Software Key Storage Provider' -or
            $rsa.Key.ExportPolicy -ne [Security.Cryptography.CngExportPolicies]::None) { return $false }
    } finally {
        $rsa.Dispose()
    }

    if (-not [string]::IsNullOrWhiteSpace($ExpectedFingerprint) -and
        -not [string]::Equals(
            (Get-Sha256Fingerprint $Certificate),
            $ExpectedFingerprint.Replace(' ', '').ToUpperInvariant(),
            [StringComparison]::Ordinal)) {
        return $false
    }

    $chain = [System.Security.Cryptography.X509Certificates.X509Chain]::new()
    try {
        $chain.ChainPolicy.RevocationMode = [Security.Cryptography.X509Certificates.X509RevocationMode]::NoCheck
        $chain.ChainPolicy.VerificationFlags = if ($AllowExpired) {
            [Security.Cryptography.X509Certificates.X509VerificationFlags]::IgnoreNotTimeValid
        } else {
            [Security.Cryptography.X509Certificates.X509VerificationFlags]::NoFlag
        }
        $chain.ChainPolicy.ApplicationPolicy.Add([Security.Cryptography.Oid]::new($clientAuthenticationOid))
        if (-not $chain.Build($Certificate) -or $chain.ChainElements.Count -lt 2) { return $false }
        $chainRoot = $chain.ChainElements[$chain.ChainElements.Count - 1].Certificate
        return [string]::Equals(
            (Get-Sha256Fingerprint $chainRoot),
            (Get-Sha256Fingerprint $Root),
            [StringComparison]::Ordinal)
    } finally {
        $chain.Dispose()
    }
}

function New-AuditSecurityClientCertificate(
    [System.Security.Cryptography.X509Certificates.X509Certificate2] $Root,
    [DateTime] $Now
) {
    $notAfter = $Now.AddDays(397)
    if ($notAfter -ge $Root.NotAfter.ToUniversalTime()) {
        $notAfter = $Root.NotAfter.ToUniversalTime().AddDays(-1)
    }
    if ($notAfter -le $Now.AddDays(45)) {
        throw 'The existing MD-Gsm Root CA does not have enough remaining validity to issue an AuditSecurity client certificate.'
    }
    return New-SelfSignedCertificate -Type Custom -Subject $certificateSubject -Signer $Root -CertStoreLocation 'Cert:\LocalMachine\My' -Provider 'Microsoft Software Key Storage Provider' -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA256 -KeyUsage DigitalSignature -KeyExportPolicy NonExportable -NotAfter $notAfter -TextExtension @('2.5.29.19={critical}{text}ca=0','2.5.29.37={text}1.3.6.1.5.5.7.3.2')
}

function Assert-ExactPrivateKeyAcl([string] $KeyFile, [string] $AdminSid, [string] $ServiceSid) {
    if (-not (Test-Path -LiteralPath $KeyFile -PathType Leaf)) {
        throw 'The AuditSecurity client private-key file is missing.'
    }
    $acl = Get-Acl -LiteralPath $KeyFile
    if (-not $acl.AreAccessRulesProtected) {
        throw 'The AuditSecurity client private key inherits permissions; refusing to use it.'
    }
    $ownerSid = $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value
    if ($ownerSid -cne $AdminSid) {
        throw 'The AuditSecurity client private-key owner does not match the original Setup administrator.'
    }
    $rules = @($acl.Access)
    if ($rules.Count -ne 3) {
        throw 'The AuditSecurity client private key must have exactly three explicit ACL entries.'
    }
    $expected = @{}
    $expected[$AdminSid] = [int][Security.AccessControl.FileSystemRights]::FullControl
    $expected['S-1-5-18'] = [int][Security.AccessControl.FileSystemRights]::FullControl
    $expected[$ServiceSid] = [int]([Security.AccessControl.FileSystemRights]::Read -bor [Security.AccessControl.FileSystemRights]::Synchronize)
    $seen = @{}
    foreach ($rule in $rules) {
        $sid = $rule.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value
        if (-not $expected.ContainsKey($sid) -or $seen.ContainsKey($sid) -or
            $rule.IsInherited -or
            $rule.AccessControlType -ne [Security.AccessControl.AccessControlType]::Allow -or
            $rule.InheritanceFlags -ne [Security.AccessControl.InheritanceFlags]::None -or
            $rule.PropagationFlags -ne [Security.AccessControl.PropagationFlags]::None -or
            [int]$rule.FileSystemRights -ne $expected[$sid]) {
            throw 'The AuditSecurity client private key has an unexpected, inherited, deny or duplicate ACL entry.'
        }
        $seen[$sid] = $true
    }
    foreach ($sid in @($AdminSid, 'S-1-5-18', $ServiceSid)) {
        if (-not $seen.ContainsKey($sid)) {
            throw 'The AuditSecurity client private key is missing an authorized principal.'
        }
    }
}

function Set-ExactPrivateKeyAcl(
    [System.Security.Cryptography.X509Certificates.X509Certificate2] $Certificate,
    [string] $AdminSid,
    [string] $ServiceSid
) {
    $rsa = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($Certificate)
    if ($null -eq $rsa -or $rsa -isnot [System.Security.Cryptography.RSACng]) {
        if ($null -ne $rsa) { $rsa.Dispose() }
        throw 'The AuditSecurity client certificate must use a machine CNG private key.'
    }
    try {
        $keyFile = Join-Path $env:ProgramData ('Microsoft\Crypto\Keys\' + $rsa.Key.UniqueName)
    } finally {
        $rsa.Dispose()
    }
    if (-not (Test-Path -LiteralPath $keyFile -PathType Leaf)) {
        throw 'The AuditSecurity client CNG private-key file could not be resolved.'
    }

    $acl = [Security.AccessControl.FileSecurity]::new()
    $acl.SetAccessRuleProtection($true, $false)
    $admin = [Security.Principal.SecurityIdentifier]::new($AdminSid)
    $system = [Security.Principal.SecurityIdentifier]::new('S-1-5-18')
    $service = [Security.Principal.SecurityIdentifier]::new($ServiceSid)
    $acl.SetOwner($admin)
    $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
        $admin, [Security.AccessControl.FileSystemRights]::FullControl,
        [Security.AccessControl.AccessControlType]::Allow))
    $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
        $system, [Security.AccessControl.FileSystemRights]::FullControl,
        [Security.AccessControl.AccessControlType]::Allow))
    $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
        $service, ([Security.AccessControl.FileSystemRights]::Read -bor [Security.AccessControl.FileSystemRights]::Synchronize),
        [Security.AccessControl.AccessControlType]::Allow))
    Set-Acl -LiteralPath $keyFile -AclObject $acl
    Assert-ExactPrivateKeyAcl $keyFile $AdminSid $ServiceSid
}

function Assert-ProtectedPathAcl([string] $Path, [bool] $Directory, [string] $AdminSid, [string] $ServiceSid) {
    $acl = Get-Acl -LiteralPath $Path
    if (-not $acl.AreAccessRulesProtected) {
        throw 'An AuditSecurity protected path inherits access; refusing to use or widen it.'
    }
    $ownerSid = $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value
    if ($ownerSid -cne $AdminSid) {
        throw 'An AuditSecurity protected path is not owned by the original Setup administrator.'
    }
    $rules = @($acl.Access)
    if ($rules.Count -ne 3) {
        throw 'An AuditSecurity protected path must contain exactly three explicit ACL entries.'
    }
    $systemSid = 'S-1-5-18'
    $full = [int][Security.AccessControl.FileSystemRights]::FullControl
    $serviceRights = if ($Directory) {
        [int]([Security.AccessControl.FileSystemRights]::ReadAndExecute -bor [Security.AccessControl.FileSystemRights]::Synchronize)
    } else {
        [int]([Security.AccessControl.FileSystemRights]::Read -bor [Security.AccessControl.FileSystemRights]::Synchronize)
    }
    $directoryInheritance = [Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [Security.AccessControl.InheritanceFlags]::ObjectInherit
    $seen = @{}
    foreach ($rule in $rules) {
        $sid = $rule.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value
        if ($sid -notin @($AdminSid, $systemSid, $ServiceSid) -or
            $rule.AccessControlType -ne [Security.AccessControl.AccessControlType]::Allow -or
            $rule.IsInherited -or
            $rule.PropagationFlags -ne [Security.AccessControl.PropagationFlags]::None -or
            $seen.ContainsKey($sid)) {
            throw 'An AuditSecurity protected path has an unexpected, inherited, deny or duplicate ACL entry.'
        }
        if ($Directory) {
            if ($rule.InheritanceFlags -ne $directoryInheritance) {
                throw 'The AuditSecurity protected directory has unexpected inheritance flags.'
            }
        } elseif ($rule.InheritanceFlags -ne [Security.AccessControl.InheritanceFlags]::None) {
            throw 'An AuditSecurity protected file unexpectedly inherits ACL permissions.'
        }
        $expectedRights = if ($sid -eq $ServiceSid) { $serviceRights } else { $full }
        if ([int]$rule.FileSystemRights -ne $expectedRights) {
            throw ('An AuditSecurity protected path grants unexpected filesystem permissions. Path=' + $Path +
                '; SID=' + $sid + '; Actual=' + [int]$rule.FileSystemRights + '; Expected=' + $expectedRights)
        }
        $seen[$sid] = $true
    }
    foreach ($sid in @($AdminSid, $systemSid, $ServiceSid)) {
        if (-not $seen.ContainsKey($sid)) {
            throw 'An AuditSecurity protected path is missing an authorized principal.'
        }
    }
}

function Assert-ProtectedConnectionFile([string] $Path, [string] $ExpectedLogin) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw ('The protected AuditSecurity connection file is missing: ' + $ExpectedLogin)
    }
    $cipher = [IO.File]::ReadAllBytes($Path)
    $plain = $null
    try {
        if ($cipher.Length -lt 32 -or $cipher.Length -gt 16384) {
            throw 'A protected AuditSecurity connection file has an invalid size.'
        }
        $plain = [Security.Cryptography.ProtectedData]::Unprotect(
            $cipher, $null, [Security.Cryptography.DataProtectionScope]::LocalMachine)
        $connectionString = [Text.UTF8Encoding]::new($false, $true).GetString($plain)
        $pattern = '^Host=127\.0\.0\.1;Port=(\d+);Database=mdgsm;Username=' +
            [regex]::Escape($ExpectedLogin) +
            ';Password=([A-Za-z0-9_-]{64});Timeout=15;Command Timeout=120;Pooling=true;Maximum Pool Size=20$'
        $match = [regex]::Match($connectionString, $pattern)
        $port = 0
        if (-not $match.Success -or
            -not [int]::TryParse($match.Groups[1].Value, [ref]$port) -or
            $port -lt 5432 -or $port -gt 5500) {
            throw ('The protected AuditSecurity connection file does not match the dedicated local ' + $ExpectedLogin + ' identity contract.')
        }
    } catch [Security.Cryptography.CryptographicException] {
        throw ('The protected AuditSecurity connection file cannot be decrypted by this machine: ' + $ExpectedLogin)
    } finally {
        [Array]::Clear($cipher, 0, $cipher.Length)
        if ($null -ne $plain) { [Array]::Clear($plain, 0, $plain.Length) }
    }
}

if (-not (Test-Path -LiteralPath $ProtectedApiSecretsDirectory -PathType Container)) {
    throw 'The protected API secrets directory is missing before AuditSecurity machine certificate provisioning.'
}
Assert-PrivilegedProvisioningCaller
$adminSid = [Security.Principal.SecurityIdentifier]::new($ProvisioningAdminSid).Value
if ($adminSid -in @('S-1-5-18', 'S-1-5-19', 'S-1-5-20', 'S-1-5-32-544')) {
    throw 'The original Setup administrator SID is not a valid user principal for private-key ownership.'
}
$serviceSid = Get-ServiceSid
Assert-ProtectedPathAcl $ProtectedApiSecretsDirectory $true $adminSid $serviceSid
Assert-ProtectedPathAcl $ingestionConnectionFile $false $adminSid $serviceSid
Assert-ProtectedPathAcl $workerConnectionFile $false $adminSid $serviceSid
Assert-ProtectedConnectionFile $ingestionConnectionFile 'audit_ingestion'
Assert-ProtectedConnectionFile $workerConnectionFile 'audit_delivery_worker'

$normalizedRootThumbprint = $RootCaThumbprint.Replace(' ', '').ToUpperInvariant()
$rootMatches = @(
    Get-ChildItem -LiteralPath 'Cert:\LocalMachine\My' |
        Where-Object { $_.Thumbprint -eq $normalizedRootThumbprint -and $_.HasPrivateKey }
)
if ($rootMatches.Count -ne 1) {
    throw 'The existing MD-Gsm API Root CA is missing or ambiguous in LocalMachine My; no alternate root will be created.'
}
$root = $rootMatches[0]
$now = [DateTime]::UtcNow
if ($root.NotBefore.ToUniversalTime() -gt $now -or $root.NotAfter.ToUniversalTime() -le $now.AddDays(180)) {
    throw 'The existing MD-Gsm API Root CA is invalid or expires within 180 days; explicit certificate rotation is required.'
}
$rootConstraints = @($root.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.19' })
$rootUsage = @($root.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.15' })
if (-not [string]::Equals($root.SignatureAlgorithm.Value, '1.2.840.113549.1.1.11', [StringComparison]::Ordinal) -or
    $rootConstraints.Count -ne 1 -or
    -not ([System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]$rootConstraints[0]).CertificateAuthority -or
    $rootUsage.Count -ne 1 -or
    (([System.Security.Cryptography.X509Certificates.X509KeyUsageExtension]$rootUsage[0]).KeyUsages -band [Security.Cryptography.X509Certificates.X509KeyUsageFlags]::KeyCertSign) -eq 0) {
    throw 'The existing MD-Gsm API Root CA does not meet the required CA constraints.'
}
$rootRsa = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($root)
if ($null -eq $rootRsa) { throw 'The existing MD-Gsm API Root CA private key is unavailable.' }
try {
    if ($rootRsa.KeySize -lt 3072 -or $rootRsa -isnot [System.Security.Cryptography.RSACng] -or
        $rootRsa.Key.ExportPolicy -ne [Security.Cryptography.CngExportPolicies]::None) {
        throw 'The existing MD-Gsm API Root CA must use a non-exportable machine CNG key of at least RSA-3072.'
    }
} finally {
    $rootRsa.Dispose()
}

$rootStore = [System.Security.Cryptography.X509Certificates.X509Store]::new(
    [System.Security.Cryptography.X509Certificates.StoreName]::Root,
    [System.Security.Cryptography.X509Certificates.StoreLocation]::LocalMachine)
try {
    $rootStore.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadOnly)
    $trustedRoots = $rootStore.Certificates.Find(
        [System.Security.Cryptography.X509Certificates.X509FindType]::FindByThumbprint,
        $normalizedRootThumbprint, $false)
    if ($trustedRoots.Count -ne 1 -or
        -not [string]::Equals(
            (Get-Sha256Fingerprint $trustedRoots[0]),
            (Get-Sha256Fingerprint $root),
            [StringComparison]::Ordinal)) {
        throw 'The existing MD-Gsm API Root CA is not installed exactly once in LocalMachine Root.'
    }
} finally {
    $rootStore.Close()
    $rootStore.Dispose()
}

$rootFingerprint = Get-Sha256Fingerprint $root
if (-not [string]::IsNullOrWhiteSpace($ExpectedRootSha256Fingerprint) -and
    -not [string]::Equals(
        $rootFingerprint,
        $ExpectedRootSha256Fingerprint.Replace(' ', '').ToUpperInvariant(),
        [StringComparison]::Ordinal)) {
    throw 'The existing MD-Gsm Root CA SHA-256 fingerprint changed; silent trust replacement is blocked.'
}

$namedCertificates = @(
    Get-ChildItem -LiteralPath 'Cert:\LocalMachine\My' |
        Where-Object { $_.Subject -ceq $certificateSubject -or $_.Issuer -ceq $certificateSubject }
)
$expectedLeaf = if ([string]::IsNullOrWhiteSpace($ExpectedLeafSha256Fingerprint)) { '' } else { $ExpectedLeafSha256Fingerprint.Replace(' ', '').ToUpperInvariant() }
$matchingCertificates = if ([string]::IsNullOrWhiteSpace($expectedLeaf)) {
    @()
} else {
    @($namedCertificates | Where-Object {
        [string]::Equals((Get-Sha256Fingerprint $_), $expectedLeaf, [StringComparison]::Ordinal)
    })
}
if (-not [string]::IsNullOrWhiteSpace($expectedLeaf) -and $matchingCertificates.Count -ne 1) {
    throw 'The previously pinned AuditSecurity machine client certificate is missing or ambiguous; silent replacement is blocked.'
}
if ([string]::IsNullOrWhiteSpace($expectedLeaf) -and $namedCertificates.Count -gt 1) {
    throw 'Multiple unpinned AuditSecurity machine client certificates exist; explicit reconciliation is required.'
}

$createdCertificate = $false
$certificateRotated = $false
$previousCertificateThumbprint = $null
$clientCertificate = $null
try {
    if (-not [string]::IsNullOrWhiteSpace($expectedLeaf)) {
        $clientCertificate = $matchingCertificates[0]
        $rotationDue = $clientCertificate.NotAfter.ToUniversalTime() -le $now.AddDays(45)
        if ($rotationDue) {
            if (-not $AllowRotation -or
                -not (Test-LeafCertificate $clientCertificate $root $expectedLeaf $true)) {
                throw 'The pinned AuditSecurity machine client certificate is near expiry or expired but did not pass safe rotation validation.'
            }
            $previousCertificateThumbprint = $clientCertificate.Thumbprint
            $clientCertificate = New-AuditSecurityClientCertificate $root $now
            $createdCertificate = $true
            $certificateRotated = $true
            if (-not (Test-LeafCertificate $clientCertificate $root '')) {
                throw 'The newly rotated AuditSecurity client certificate failed its own key, EKU, validity or chain verification.'
            }
        } elseif (-not (Test-LeafCertificate $clientCertificate $root $expectedLeaf)) {
            throw 'The existing AuditSecurity machine client certificate failed fingerprint, key, EKU, validity, ACL-chain or trust validation.'
        }
    } elseif ($namedCertificates.Count -eq 1) {
        $clientCertificate = $namedCertificates[0]
        $rotationDue = $clientCertificate.NotAfter.ToUniversalTime() -le $now.AddDays(45)
        if ($rotationDue) {
            if (-not $AllowInitialProvisioning -or -not $AllowRotation -or
                -not (Test-LeafCertificate $clientCertificate $root '' $true)) {
                throw 'The existing unpinned AuditSecurity machine client certificate is near expiry or expired; automatic replacement is blocked.'
            }
            $previousCertificateThumbprint = $clientCertificate.Thumbprint
            $clientCertificate = New-AuditSecurityClientCertificate $root $now
            $createdCertificate = $true
            $certificateRotated = $true
            if (-not (Test-LeafCertificate $clientCertificate $root '')) {
                throw 'The newly rotated AuditSecurity client certificate failed its own key, EKU, validity or chain verification.'
            }
        } elseif (-not (Test-LeafCertificate $clientCertificate $root '')) {
            throw 'The existing unpinned AuditSecurity machine client certificate failed validation; automatic replacement is blocked.'
        }
    } else {
        if (-not $AllowInitialProvisioning) {
            throw 'The previously provisioned AuditSecurity machine client certificate is missing; silent replacement is blocked.'
        }
        $clientCertificate = New-AuditSecurityClientCertificate $root $now
        $createdCertificate = $true
        if (-not (Test-LeafCertificate $clientCertificate $root '')) {
            throw 'The newly issued AuditSecurity client certificate failed its own key, EKU, validity or chain verification.'
        }
    }

    Set-ExactPrivateKeyAcl $clientCertificate $adminSid $serviceSid
    $finalFingerprint = Get-Sha256Fingerprint $clientCertificate
    if (-not (Test-LeafCertificate $clientCertificate $root $finalFingerprint)) {
        throw 'The AuditSecurity machine client certificate failed final validation after applying its exact service private-key ACL.'
    }

    [pscustomobject]@{
        ClientCertificateSha256Fingerprint = $finalFingerprint
        RootCaSha256Fingerprint = $rootFingerprint
        ClientCertificateNotAfterUtc = $clientCertificate.NotAfter.ToUniversalTime().ToString('o')
        ClientCertificateSubject = $clientCertificate.Subject
        PreviousClientCertificateThumbprint = $previousCertificateThumbprint
        CertificateRotated = $certificateRotated
        KeyProvider = 'Microsoft Software Key Storage Provider'
        KeyExportable = $false
    }
} catch {
    if ($createdCertificate -and $null -ne $clientCertificate) {
        $thumbprint = $clientCertificate.Thumbprint
        try {
            Remove-Item -LiteralPath ('Cert:\LocalMachine\My\' + $thumbprint) -Force -ErrorAction Stop
        } catch {
            throw ('AuditSecurity certificate provisioning failed and its newly created certificate could not be rolled back. PrimaryFailure=' +
                $_.Exception.GetType().Name)
        }
    }
    throw
}
