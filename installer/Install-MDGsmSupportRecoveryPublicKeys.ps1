[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string] $PublicKeysPath,

    [switch] $ReplaceExisting
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$sourcePath = (Resolve-Path -LiteralPath $PublicKeysPath).Path
$document = Get-Content -LiteralPath $sourcePath -Raw | ConvertFrom-Json -AsHashtable
if ($document.Keys.Count -ne 1 -or -not $document.ContainsKey('IdentityAccess')) {
    throw 'Support public-key file must contain only the IdentityAccess configuration root.'
}
$identityAccess = $document.IdentityAccess
if ($identityAccess.Keys.Count -ne 1 -or -not $identityAccess.ContainsKey('SupportRecovery')) {
    throw 'Support public-key file must contain only IdentityAccess:SupportRecovery.'
}
$supportRecovery = $identityAccess.SupportRecovery
if ($supportRecovery.Keys.Count -ne 1 -or -not $supportRecovery.ContainsKey('PublicKeys')) {
    throw 'Support public-key file must contain only IdentityAccess:SupportRecovery:PublicKeys.'
}
$publicKeys = $supportRecovery.PublicKeys
if ($null -eq $publicKeys -or $publicKeys.Count -lt 1 -or $publicKeys.Count -gt 16) {
    throw 'At least one and no more than sixteen Support public keys must be configured.'
}

foreach ($entry in $publicKeys.GetEnumerator()) {
    $keyId = [string]$entry.Key
    $encoded = [string]$entry.Value
    if ($keyId -notmatch '^[A-Z0-9_-]{1,32}$') {
        throw 'Support key ID is malformed.'
    }
    if ([string]::IsNullOrWhiteSpace($encoded)) {
        throw "Support public key '$keyId' is empty."
    }

    $spki = [Convert]::FromBase64String($encoded)
    $ecdsa = [System.Security.Cryptography.ECDsa]::Create([System.Security.Cryptography.ECCurve]::NamedCurves::nistP256)
    try {
        $bytesRead = 0
        $ecdsa.ImportSubjectPublicKeyInfo($spki, [ref]$bytesRead)
        if ($bytesRead -ne $spki.Length -or $ecdsa.KeySize -ne 256) {
            throw "Support public key '$keyId' is not a canonical ECDSA P-256 SubjectPublicKeyInfo (bytesRead=$bytesRead, spkiLength=$($spki.Length), keySize=$($ecdsa.KeySize))."
        }
    }
    finally {
        $ecdsa.Dispose()
        [System.Security.Cryptography.CryptographicOperations]::ZeroMemory($spki)
    }
}

$targetDirectory = Join-Path $env:ProgramData 'MD-Gsm\IdentityAccess\SupportRecovery'
$targetPath = Join-Path $targetDirectory 'public-keys.json'
if ((Test-Path -LiteralPath $targetPath) -and -not $ReplaceExisting) {
    throw 'A Support public-key ring already exists. Review the existing key set and pass -ReplaceExisting to rotate it explicitly.'
}

if (-not $PSCmdlet.ShouldProcess($targetPath, 'Install validated public Support Recovery key ring')) {
    return
}

$serviceName = 'MDGsmApi'
$serviceAccount = [System.Security.Principal.NTAccount]::new('NT SERVICE', $serviceName)
$serviceSid = $serviceAccount.Translate([System.Security.Principal.SecurityIdentifier])
if ($null -eq $serviceSid) {
    throw 'The MDGsmApi Windows Service SID could not be resolved; install the API service before installing Support public keys.'
}

[System.IO.Directory]::CreateDirectory($targetDirectory) | Out-Null
$tempPath = Join-Path $targetDirectory ('.public-keys.' + [guid]::NewGuid().ToString('N') + '.tmp')
try {
    $json = ConvertTo-Json -InputObject $document -Depth 8
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    [System.IO.File]::WriteAllText($tempPath, $json, $utf8)

    $directoryAcl = [System.Security.AccessControl.DirectorySecurity]::new()
    $directoryAcl.SetAccessRuleProtection($true, $false)
    $directoryAcl.SetOwner([System.Security.Principal.NTAccount]::new('BUILTIN', 'Administrators'))
    $inheritance = [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor
        [System.Security.AccessControl.InheritanceFlags]::ObjectInherit
    $propagation = [System.Security.AccessControl.PropagationFlags]::None
    $allow = [System.Security.AccessControl.AccessControlType]::Allow
    $directoryAcl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new(
        [System.Security.Principal.SecurityIdentifier]::new('S-1-5-18'),
        [System.Security.AccessControl.FileSystemRights]::FullControl,
        $inheritance, $propagation, $allow))
    $directoryAcl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new(
        [System.Security.Principal.NTAccount]::new('BUILTIN', 'Administrators'),
        [System.Security.AccessControl.FileSystemRights]::FullControl,
        $inheritance, $propagation, $allow))
    $directoryAcl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new(
        $serviceSid,
        [System.Security.AccessControl.FileSystemRights]::ReadAndExecute,
        $inheritance, $propagation, $allow))
    Set-Acl -LiteralPath $targetDirectory -AclObject $directoryAcl

    if (Test-Path -LiteralPath $targetPath) {
        [System.IO.File]::Replace($tempPath, $targetPath, $null, $true)
    }
    else {
        [System.IO.File]::Move($tempPath, $targetPath)
    }

    $fileAcl = Get-Acl -LiteralPath $targetPath
    $fileAcl.SetAccessRuleProtection($true, $false)
    $fileAcl.SetOwner([System.Security.Principal.NTAccount]::new('BUILTIN', 'Administrators'))
    $fileAcl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new(
        [System.Security.Principal.SecurityIdentifier]::new('S-1-5-18'),
        [System.Security.AccessControl.FileSystemRights]::FullControl,
        [System.Security.AccessControl.AccessControlType]::Allow))
    $fileAcl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new(
        [System.Security.Principal.NTAccount]::new('BUILTIN', 'Administrators'),
        [System.Security.AccessControl.FileSystemRights]::FullControl,
        [System.Security.AccessControl.AccessControlType]::Allow))
    $fileAcl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new(
        $serviceSid,
        [System.Security.AccessControl.FileSystemRights]::Read,
        [System.Security.AccessControl.AccessControlType]::Allow))
    Set-Acl -LiteralPath $targetPath -AclObject $fileAcl

    Write-Output "Installed Support Recovery public key IDs: $($publicKeys.Keys -join ', ')"
    Write-Output "Private Support signing keys were not read or installed."
}
finally {
    if (Test-Path -LiteralPath $tempPath) {
        Remove-Item -LiteralPath $tempPath -Force
    }
}
