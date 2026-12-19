[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string] $InstallDirectory,
    [switch] $RenewOnly,
    [switch] $ReevaluateOnly
)

$ErrorActionPreference = 'Stop'
$script:networkReconfigurationLockStream = $null
if ($RenewOnly -and $ReevaluateOnly) { throw 'RenewOnly and ReevaluateOnly are mutually exclusive.' }

# Preserve the complete terminating PowerShell error before the parent installer
# captures this child process. ErrorRecord.ToString() alone can truncate the
# parameter name and conversion detail in Windows PowerShell 5.1.
trap {
    $failure = $_
    if ($null -ne $script:networkReconfigurationLockStream) {
        try {
            Get-NetFirewallRule -Name $firewallRuleName -ErrorAction SilentlyContinue |
                Remove-NetFirewallRule -ErrorAction SilentlyContinue
        } catch { }
        try {
            $script:networkReconfigurationLockStream.Dispose()
            $script:networkReconfigurationLockStream = $null
        } catch { }
    }
    $failureDetails = @(
        'NETWORK_SCRIPT_FATAL_BEGIN'
        ('Message: ' + [string]$failure.Exception.Message)
        ('ExceptionType: ' + [string]$failure.Exception.GetType().FullName)
        ('FullyQualifiedErrorId: ' + [string]$failure.FullyQualifiedErrorId)
        ('Category: ' + [string]$failure.CategoryInfo)
        ('TargetObjectType: ' + $(if ($null -eq $failure.TargetObject) { '<null>' } else { $failure.TargetObject.GetType().FullName }))
        ('TargetObject: ' + [string]$failure.TargetObject)
        ('Position: ' + [string]$failure.InvocationInfo.PositionMessage)
        ('ScriptStack: ' + [string]$failure.ScriptStackTrace)
        ('ErrorRecord: ' + ($failure | Format-List * -Force | Out-String -Width 4096))
        'NETWORK_SCRIPT_FATAL_END'
    ) -join [Environment]::NewLine
    try { Add-Content -LiteralPath (Join-Path $networkRoot 'network-setup.log') -Value $failureDetails -Encoding UTF8 -ErrorAction SilentlyContinue } catch { }
    [Console]::Error.WriteLine($failureDetails)
    throw
}
$serviceName = 'MDGsmApi'
$httpsPort = 5081
$firewallRuleName = 'MDGsmApiHttps5081'
$renewalTaskName = 'MD-Gsm API TLS Certificate Renewal'
$setupNetworkReevaluationTaskName = 'MD-Gsm Setup Network Reconcile'
$networkRoot = Join-Path $env:ProgramData 'MD-Gsm\Network'
$networkConfigPath = Join-Path $networkRoot 'api-network.json'
$bundlePath = Join-Path $networkRoot 'MD-Gsm-Client-Connection.mdgsm.json'
$publicBundlePath = Join-Path $env:PUBLIC 'Documents\MD-Gsm-Client-Connection.mdgsm.json'
$apiExe = Join-Path $InstallDirectory 'Api\MDGsm.Api.exe'
$powerShellExe = Join-Path $PSHOME 'powershell.exe'

function Write-NetworkLog([string] $Message) {
    $line = '{0:o} [MDGsmNetwork] {1}' -f (Get-Date), $Message
    # Write directly to the child process stream: pipeline output from this logger
    # must never contaminate certificate/configuration function return values.
    [Console]::Out.WriteLine($line)
    try {
        if (Test-Path -LiteralPath $networkRoot -PathType Container) {
            Add-Content -LiteralPath (Join-Path $networkRoot 'network-setup.log') -Value $line -Encoding UTF8
        }
    } catch { }
}

function Get-Ipv4Cidr([string] $Address, [int] $PrefixLength) {
    $ip = [System.Net.IPAddress]::Parse($Address)
    if ($ip.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork -or $PrefixLength -lt 1 -or $PrefixLength -gt 30) {
        throw 'Only usable IPv4 LAN prefixes from /1 through /30 are supported.'
    }
    $addressBytes = $ip.GetAddressBytes()
    $networkBytes = [byte[]]::new(4)
    $wholeBytes = [Math]::Floor($PrefixLength / 8)
    $remainingBits = $PrefixLength % 8
    for ($index = 0; $index -lt 4; $index++) {
        if ($index -lt $wholeBytes) {
            $networkBytes[$index] = $addressBytes[$index]
        } elseif ($index -eq $wholeBytes -and $remainingBits -gt 0) {
            $mask = (0xff -shl (8 - $remainingBits)) -band 0xff
            $networkBytes[$index] = [byte]($addressBytes[$index] -band $mask)
        } else {
            $networkBytes[$index] = 0
        }
    }
    return ('{0}/{1}' -f ([System.Net.IPAddress]::new($networkBytes).ToString()), $PrefixLength)
}

function Test-IsPrivateIpv4([string] $Address) {
    $parsed = [System.Net.IPAddress]::Parse($Address)
    if ($parsed.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) { return $false }
    $bytes = $parsed.GetAddressBytes()
    return (
        $bytes[0] -eq 10 -or
        ($bytes[0] -eq 172 -and $bytes[1] -ge 16 -and $bytes[1] -le 31) -or
        ($bytes[0] -eq 192 -and $bytes[1] -eq 168)
    )
}


function Test-SetupUuidV7([string] $Value) {
    return ($Value -match '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$')
}

function Test-ExactSetupStateAcl([string] $Path, [bool] $IsDirectory, [string] $SetupSid, [string] $ApiServiceSid, [string] $ObjectName) {
    $script:lastSetupAclFailure = $ObjectName + ':Unknown'
    try {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            $script:lastSetupAclFailure = $ObjectName + ':ReparsePoint'
            return $false
        }
        $acl = Get-Acl -LiteralPath $Path -ErrorAction Stop
        if (-not $acl.AreAccessRulesProtected) {
            $script:lastSetupAclFailure = $ObjectName + ':DaclInheritanceEnabled'
            return $false
        }

        $owner = $acl.GetOwner([System.Security.Principal.SecurityIdentifier]).Value
        if ($owner -cne 'S-1-5-18') {
            $script:lastSetupAclFailure = $ObjectName + ':OwnerNotSystem'
            return $false
        }

        $rules = @($acl.Access)
        if ($rules.Count -ne 3) {
            $script:lastSetupAclFailure = $ObjectName + ':AceCount=' + [string]$rules.Count
            return $false
        }
        $expectedPrincipals = @(
            [pscustomobject]@{ Role = 'SYSTEM'; Sid = 'S-1-5-18' },
            [pscustomobject]@{ Role = 'ApiService'; Sid = $ApiServiceSid },
            [pscustomobject]@{ Role = 'SetupOperator'; Sid = $SetupSid }
        )
        $expectedInheritance = if ($IsDirectory) {
            [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor
                [System.Security.AccessControl.InheritanceFlags]::ObjectInherit
        } else {
            [System.Security.AccessControl.InheritanceFlags]::None
        }

        foreach ($principal in $expectedPrincipals) {
            $matching = @($rules | Where-Object {
                $_.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value -ceq $principal.Sid
            })
            if ($matching.Count -ne 1) {
                $script:lastSetupAclFailure = $ObjectName + ':' + $principal.Role + 'AceCount=' + [string]$matching.Count
                return $false
            }

            $rule = $matching[0]
            if ($rule.IsInherited) {
                $script:lastSetupAclFailure = $ObjectName + ':' + $principal.Role + 'AceInherited'
                return $false
            }
            if ($rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow) {
                $script:lastSetupAclFailure = $ObjectName + ':' + $principal.Role + 'AceNotAllow'
                return $false
            }
            if ([int]$rule.FileSystemRights -ne [int][System.Security.AccessControl.FileSystemRights]::FullControl) {
                $script:lastSetupAclFailure = $ObjectName + ':' + $principal.Role + 'RightsMismatch'
                return $false
            }
            if ($rule.InheritanceFlags -ne $expectedInheritance) {
                $script:lastSetupAclFailure = $ObjectName + ':' + $principal.Role + 'InheritanceMismatch'
                return $false
            }
            if ($rule.PropagationFlags -ne [System.Security.AccessControl.PropagationFlags]::None) {
                $script:lastSetupAclFailure = $ObjectName + ':' + $principal.Role + 'PropagationMismatch'
                return $false
            }
        }

        $script:lastSetupAclFailure = $ObjectName + ':Valid'
        return $true
    } catch {
        $script:lastSetupAclFailure = $ObjectName + ':ReadFailure=' + $_.Exception.GetType().Name
        return $false
    }
}

function Test-CentralSetupCompletion($OldConfig) {
    $setupDirectory = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\Setup'
    $setupStatePath = Join-Path $setupDirectory 'setup-state.json'
    if ($null -eq $OldConfig -or
        -not (Test-Path -LiteralPath $setupDirectory -PathType Container) -or
        -not (Test-Path -LiteralPath $setupStatePath -PathType Leaf)) {
        return $false
    }

    try {
        $bootstrap = $OldConfig.IdentityAccess.O46Bootstrap
        $expectedInstallationId = [string]$bootstrap.InstallationId
        $setupSid = [System.Security.Principal.SecurityIdentifier]::new(
            [string]$bootstrap.AuthorizedOperatorSid).Value

        if (-not (Test-SetupUuidV7 $expectedInstallationId) -or
            [string]::IsNullOrWhiteSpace($setupSid)) {
            return $false
        }

        $serviceSidOutput = & (Join-Path $env:windir 'System32\sc.exe') showsid $serviceName 2>&1
        if ($LASTEXITCODE -ne 0) { return $false }
        $serviceSidMatch = [regex]::Match(
            ($serviceSidOutput -join [Environment]::NewLine),
            'S-1-5-80-(?:[0-9]+-){4}[0-9]+')
        if (-not $serviceSidMatch.Success) { return $false }
        $apiServiceSid = [System.Security.Principal.SecurityIdentifier]::new($serviceSidMatch.Value).Value

        $directoryAclValid = Test-ExactSetupStateAcl -Path $setupDirectory -IsDirectory $true -SetupSid $setupSid -ApiServiceSid $apiServiceSid -ObjectName 'SetupDirectory'
        $directoryAclDiagnostic = [string]$script:lastSetupAclFailure
        $stateFileAclValid = Test-ExactSetupStateAcl -Path $setupStatePath -IsDirectory $false -SetupSid $setupSid -ApiServiceSid $apiServiceSid -ObjectName 'SetupStateFile'
        $stateFileAclDiagnostic = [string]$script:lastSetupAclFailure
        if (-not $directoryAclValid -or -not $stateFileAclValid) {
            # Diagnostics describe only contract categories and counts. They never
            # include raw SIDs, account names, receipt IDs or JSON state values.
            Write-NetworkLog ('Central Setup remains loopback-only because lifecycle ACL validation failed. ' +
                'Directory=' + $directoryAclDiagnostic + '; StateFile=' + $stateFileAclDiagnostic + '.')
            return $false
        }

        $state = Get-Content -LiteralPath $setupStatePath -Raw | ConvertFrom-Json -ErrorAction Stop
        $installationId = [string]$state.InstallationId
        $setupOperationId = [string]$state.SetupOperationId
        $schemaVersion = 0
        if (-not [int]::TryParse([string]$state.SchemaVersion, [ref]$schemaVersion) -or
            $schemaVersion -notin @(1, 2) -or
            [string]$state.Status -cne 'Completed' -or
            $installationId -cne $expectedInstallationId -or
            -not (Test-SetupUuidV7 $installationId) -or
            -not (Test-SetupUuidV7 $setupOperationId) -or
            $null -eq $state.Receipts) {
            return $false
        }

        if ($schemaVersion -eq 2) {
            $version = 0L
            if (-not [long]::TryParse([string]$state.Version, [ref]$version) -or
                $version -le 0 -or
                $null -ne $state.PendingAttempt -or
                $null -ne $state.RecoveryCode) {
                return $false
            }
        }

        $expectedOwners = @{
            OwnerBound = 'IdentityAccess'
            OrganizationCreated = 'Organization'
            InitialFiscalPeriodCreated = 'Accounting'
            Completed = 'Platform'
        }
        $receiptNames = if ($schemaVersion -eq 2) {
            @('OwnerBound', 'OrganizationCreated', 'InitialFiscalPeriodCreated', 'Completed')
        } else {
            @('OwnerBound', 'OrganizationCreated', 'InitialFiscalPeriodCreated')
        }

        foreach ($receiptName in $receiptNames) {
            $receiptProperty = $state.Receipts.PSObject.Properties[$receiptName]
            if ($null -eq $receiptProperty -or $null -eq $receiptProperty.Value) { return $false }

            $receipt = $receiptProperty.Value
            if ([string]$receipt.Status -cne 'Committed' -or
                [string]$receipt.InstallationId -cne $installationId -or
                [string]$receipt.SetupOperationId -cne $setupOperationId) {
                return $false
            }

            if ($schemaVersion -eq 2) {
                if ([string]$receipt.Owner -cne $expectedOwners[$receiptName] -or
                    -not (Test-SetupUuidV7 ([string]$receipt.ModuleReceiptId)) -or
                    ([string]$receipt.PayloadFingerprint -notmatch '^[0-9a-fA-F]{64}$')) {
                    return $false
                }
                $committedAt = [DateTimeOffset]::MinValue
                if (-not [DateTimeOffset]::TryParse(
                    [string]$receipt.CommittedAtUtc,
                    [Globalization.CultureInfo]::InvariantCulture,
                    [Globalization.DateTimeStyles]::None,
                    [ref]$committedAt) -or $committedAt.Offset -ne [TimeSpan]::Zero) {
                    return $false
                }
            } else {
                if (-not (Test-SetupUuidV7 ([string]$receipt.ReceiptId))) {
                    return $false
                }
                $committedAt = [DateTimeOffset]::MinValue
                if (-not [DateTimeOffset]::TryParse([string]$receipt.CreatedAtUtc, [ref]$committedAt)) {
                    return $false
                }
            }
        }

        $ownerReceipt = $state.Receipts.OwnerBound
        $ownerAccountId = [Guid]::Empty
        if ([string]$ownerReceipt.ReceiptId -cne $setupOperationId -or
            -not [Guid]::TryParse([string]$ownerReceipt.AccountId, [ref]$ownerAccountId) -or
            $ownerAccountId -eq [Guid]::Empty) {
            return $false
        }

        if ($schemaVersion -eq 2) {
            $knownReceiptNames = @('OwnerBound', 'OrganizationCreated', 'InitialFiscalPeriodCreated', 'Completed')
            foreach ($receiptProperty in $state.Receipts.PSObject.Properties) {
                if ($receiptProperty.Name -cnotin $knownReceiptNames) { return $false }
            }

            $organizationReceipt = $state.Receipts.OrganizationCreated
            $fiscalPeriodReceipt = $state.Receipts.InitialFiscalPeriodCreated
            $completedReceipt = $state.Receipts.Completed

            $organizationId = [Guid]::Empty
            $organizationUnitId = [Guid]::Empty
            $branchId = [Guid]::Empty
            $warehouseId = [Guid]::Empty
            $branchAssignmentId = [Guid]::Empty
            $warehouseAssignmentId = [Guid]::Empty
            if (-not [Guid]::TryParse([string]$organizationReceipt.OrganizationId, [ref]$organizationId) -or
                $organizationId -eq [Guid]::Empty -or
                -not (Test-SetupUuidV7 ([string]$organizationReceipt.OrganizationId)) -or
                -not [Guid]::TryParse([string]$organizationReceipt.OrganizationUnitId, [ref]$organizationUnitId) -or
                $organizationUnitId -eq [Guid]::Empty -or
                -not [Guid]::TryParse([string]$organizationReceipt.BranchId, [ref]$branchId) -or
                $branchId -eq [Guid]::Empty -or
                -not [Guid]::TryParse([string]$organizationReceipt.WarehouseId, [ref]$warehouseId) -or
                $warehouseId -eq [Guid]::Empty -or
                -not [Guid]::TryParse([string]$organizationReceipt.AccountBranchAssignmentId, [ref]$branchAssignmentId) -or
                $branchAssignmentId -eq [Guid]::Empty -or
                -not [Guid]::TryParse([string]$organizationReceipt.AccountWarehouseAssignmentId, [ref]$warehouseAssignmentId) -or
                $warehouseAssignmentId -eq [Guid]::Empty -or
                [string]$organizationReceipt.OwnerAccountId -cne $ownerAccountId.ToString('D')) {
                return $false
            }

            $fiscalOrganizationId = [Guid]::Empty
            $fiscalPeriodId = [Guid]::Empty
            if (-not [Guid]::TryParse([string]$fiscalPeriodReceipt.OrganizationId, [ref]$fiscalOrganizationId) -or
                $fiscalOrganizationId -ne $organizationId -or
                -not [Guid]::TryParse([string]$fiscalPeriodReceipt.FiscalPeriodId, [ref]$fiscalPeriodId) -or
                $fiscalPeriodId -eq [Guid]::Empty -or
                -not (Test-SetupUuidV7 ([string]$fiscalPeriodReceipt.FiscalPeriodId))) {
                return $false
            }

            $completedAccountId = [Guid]::Empty
            $completedOrganizationId = [Guid]::Empty
            $completedPeriodId = [Guid]::Empty
            if (-not [Guid]::TryParse([string]$completedReceipt.AccountId, [ref]$completedAccountId) -or
                $completedAccountId -ne $ownerAccountId -or
                [string]$completedReceipt.OwnerAccountId -cne $ownerAccountId.ToString('D') -or
                -not [Guid]::TryParse([string]$completedReceipt.OrganizationId, [ref]$completedOrganizationId) -or
                $completedOrganizationId -ne $organizationId -or
                [string]$completedReceipt.OrganizationUnitId -cne $organizationUnitId.ToString('D') -or
                [string]$completedReceipt.BranchId -cne $branchId.ToString('D') -or
                [string]$completedReceipt.WarehouseId -cne $warehouseId.ToString('D') -or
                [string]$completedReceipt.AccountBranchAssignmentId -cne $branchAssignmentId.ToString('D') -or
                [string]$completedReceipt.AccountWarehouseAssignmentId -cne $warehouseAssignmentId.ToString('D') -or
                -not [Guid]::TryParse([string]$completedReceipt.FiscalPeriodId, [ref]$completedPeriodId) -or
                $completedPeriodId -ne $fiscalPeriodId) {
                return $false
            }
        }

        $completedAt = [DateTimeOffset]::MinValue
        if (-not [DateTimeOffset]::TryParse([string]$state.CompletedAtUtc, [ref]$completedAt)) {
            return $false
        }

        return $true
    } catch {
        Write-NetworkLog ('Central Setup remains loopback-only because lifecycle validation failed closed (' + $_.Exception.GetType().Name + ').')
        return $false
    }
}

function Get-PrimaryPrivateNetwork {
    $routes = @(Get-NetRoute -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_.NextHop) -and $_.NextHop -ne '0.0.0.0' })
    $candidates = [System.Collections.Generic.List[object]]::new()
    foreach ($route in $routes) {
        $profile = Get-NetConnectionProfile -InterfaceIndex $route.InterfaceIndex -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -eq $profile -or $profile.NetworkCategory -notin @('Private', 'DomainAuthenticated')) { continue }
        $interface = Get-NetIPInterface -InterfaceIndex $route.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -eq $interface) { continue }
        $addresses = @(Get-NetIPAddress -InterfaceIndex $route.InterfaceIndex -AddressFamily IPv4 -AddressState Preferred -ErrorAction SilentlyContinue |
            Where-Object {
                $_.PrefixLength -ge 1 -and $_.PrefixLength -le 30 -and
                (Test-IsPrivateIpv4 -Address ([string]$_.IPAddress)) -and -not $_.SkipAsSource
            } | Sort-Object -Property SkipAsSource, IPAddress)
        if ($addresses.Count -eq 0) { continue }
        $address = $addresses[0]
        $candidates.Add([pscustomobject]@{
            InterfaceIndex = [int]$route.InterfaceIndex
            InterfaceAlias = [string]$interface.InterfaceAlias
            InterfaceMetric = [int]$interface.InterfaceMetric
            RouteMetric = [int]$route.RouteMetric
            Score = [int]$interface.InterfaceMetric + [int]$route.RouteMetric
            NetworkCategory = [string]$profile.NetworkCategory
            Address = [string]$address.IPAddress
            PrefixLength = [int]$address.PrefixLength
            Cidr = Get-Ipv4Cidr -Address ([string]$address.IPAddress) -PrefixLength ([int]$address.PrefixLength)
        })
    }

    if ($candidates.Count -eq 0) {
        return [pscustomobject]@{
            Mode = 'Loopback'; HostName = '127.0.0.1'; BindAddress = '127.0.0.1'
            Cidr = $null; InterfaceAlias = $null; Profile = $null; CertificateNameType = 'IPAddress'
            Reason = 'No active Domain or Private IPv4 network with a default route was detected. Remote access remains disabled.'
        }
    }

    $ordered = @($candidates | Sort-Object -Property Score, InterfaceIndex, Address)
    $bestScore = [int]$ordered[0].Score
    $best = @($ordered | Where-Object { $_.Score -eq $bestScore } | Sort-Object -Property InterfaceIndex, Address)
    $bestInterfaces = @($best | Select-Object -ExpandProperty InterfaceIndex -Unique)
    if ($bestInterfaces.Count -ne 1) {
        return [pscustomobject]@{
            Mode = 'Loopback'; HostName = '127.0.0.1'; BindAddress = '127.0.0.1'
            Cidr = $null; InterfaceAlias = $null; Profile = $null; CertificateNameType = 'IPAddress'
            Reason = 'Several private network interfaces have the same route priority. Remote access remains disabled rather than selecting an ambiguous network.'
        }
    }

    $selected = $best[0]
    $hostName = [string]$selected.Address
    $certificateNameType = 'IPAddress'
    $computer = Get-CimInstance Win32_ComputerSystem
    if ($computer.PartOfDomain -and -not [string]::IsNullOrWhiteSpace([string]$computer.Domain) -and
        -not [string]::IsNullOrWhiteSpace([string]$computer.DNSHostName)) {
        $candidateDnsName = ('{0}.{1}' -f $computer.DNSHostName, $computer.Domain).TrimEnd('.').ToLowerInvariant()
        if ($candidateDnsName.Length -le 253 -and $candidateDnsName -match '^[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?$') {
            try {
                $resolvedAddresses = @([System.Net.Dns]::GetHostAddresses($candidateDnsName) | ForEach-Object { $_.ToString() })
                if ($resolvedAddresses.Count -eq 1 -and $resolvedAddresses[0] -eq [string]$selected.Address) {
                    $hostName = $candidateDnsName
                    $certificateNameType = 'DNS'
                } else {
                    Write-NetworkLog ('Domain DNS name did not resolve to the selected interface address. Using IP endpoint ' + $selected.Address + '.')
                }
            } catch {
                Write-NetworkLog ('Domain DNS resolution failed. Using IP endpoint ' + $selected.Address + '.')
            }
        }
    }

    return [pscustomobject]@{
        Mode = 'Https'; HostName = $hostName; BindAddress = $selected.Address
        Cidr = $selected.Cidr; InterfaceAlias = $selected.InterfaceAlias
        CertificateNameType = $certificateNameType
        Profile = if ($selected.NetworkCategory -eq 'DomainAuthenticated') { 'Domain' } else { 'Private' }
        Reason = 'Selected the active private network with the lowest combined route and interface metric.'
    }
}

function Test-IsCertificateAuthority([System.Security.Cryptography.X509Certificates.X509Certificate2] $Certificate) {
    $extension = $Certificate.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.19' } | Select-Object -First 1
    $usageExtension = $Certificate.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.15' } | Select-Object -First 1
    if ($null -eq $extension -or $null -eq $usageExtension) { return $false }
    $isCa = ([System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]$extension).CertificateAuthority
    $usage = [System.Security.Cryptography.X509Certificates.X509KeyUsageExtension]$usageExtension
    return ($isCa -and (($usage.KeyUsages -band [System.Security.Cryptography.X509Certificates.X509KeyUsageFlags]::KeyCertSign) -ne 0))
}

function Test-Rsa3072OrStronger([System.Security.Cryptography.X509Certificates.X509Certificate2] $Certificate) {
    $rsa = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPublicKey($Certificate)
    if ($null -eq $rsa) { return $false }
    try { return ($rsa.KeySize -ge 3072) }
    finally { $rsa.Dispose() }
}

function Get-OrCreateRootAuthority([bool] $HadPriorNetworkConfiguration, [string] $ExpectedPriorRootThumbprint) {
    $subject = 'CN=MD-Gsm Internal API Root CA'
    $namedRootCertificates = @(Get-ChildItem -Path Cert:\LocalMachine\My |
        Where-Object { $_.Subject -eq $subject -and (Test-IsCertificateAuthority $_) })
    $existingRoots = @($namedRootCertificates | Where-Object { $_.HasPrivateKey })
    $now = Get-Date
    $validRoots = @($existingRoots | Where-Object { $_.NotBefore -le $now -and $_.NotAfter -gt $now } | Sort-Object -Property NotAfter -Descending)
    if ($namedRootCertificates.Count -gt 0 -and $validRoots.Count -eq 0) {
        throw 'The previously provisioned MD-Gsm root CA is missing its private key or is no longer valid. Automatic root replacement is blocked.'
    }
    if ($validRoots.Count -eq 0 -and $HadPriorNetworkConfiguration) {
        throw 'An existing API network configuration references a root CA that is no longer present. Restore the original root certificate or perform an approved explicit client re-pair/rotation; refusing silent trust replacement.'
    }
    if ($validRoots.Count -gt 1) {
        throw 'More than one valid MD-Gsm root CA exists in LocalMachine\My. Explicit certificate rotation/reconciliation is required.'
    }
    if ($HadPriorNetworkConfiguration) {
        $expectedPriorRoot = ([string]$ExpectedPriorRootThumbprint -replace '[^0-9A-Fa-f]', '').ToUpperInvariant()
        if ($expectedPriorRoot.Length -ne 40 -or $validRoots.Count -ne 1 -or
            -not [string]::Equals($validRoots[0].Thumbprint, $expectedPriorRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw 'The previously configured MD-Gsm root CA is missing or does not match the stored thumbprint. Silent Root CA replacement is blocked; use the approved explicit rotation and client re-pair procedure.'
        }
    }
    if ($validRoots.Count -eq 0 -and $existingRoots.Count -gt 0) {
        throw 'The previously provisioned MD-Gsm root CA is expired or not yet valid. Automatic root replacement is blocked; use the approved certificate rotation and client re-pair procedure.'
    }

    if ($validRoots.Count -eq 0) {
        $root = New-SelfSignedCertificate -Type Custom -Subject $subject -CertStoreLocation Cert:\LocalMachine\My -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA256 -KeyUsage CertSign, CRLSign -KeyExportPolicy NonExportable -NotAfter (Get-Date).AddYears(10) -TextExtension @('2.5.29.19={critical}{text}ca=1&pathlength=0')
        Write-NetworkLog 'Created the initial non-exportable machine-local API root CA. Its private key is never included in the client connection bundle.'
    } else {
        $root = $validRoots[0]
    }
    if (-not (Test-IsCertificateAuthority $root)) { throw 'The stored MD-Gsm root certificate is not a CA certificate.' }
    if ($root.NotAfter -le (Get-Date).AddDays(180)) {
        throw 'The MD-Gsm root CA expires within 180 days. Automatic replacement is blocked because every client must explicitly trust the replacement root.'
    }

    $rootStore = [System.Security.Cryptography.X509Certificates.X509Store]::new(
        [System.Security.Cryptography.X509Certificates.StoreName]::Root,
        [System.Security.Cryptography.X509Certificates.StoreLocation]::LocalMachine)
    try {
        $rootStore.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadWrite)
        $trusted = $rootStore.Certificates.Find([System.Security.Cryptography.X509Certificates.X509FindType]::FindByThumbprint, $root.Thumbprint, $false)
        if ($trusted.Count -gt 1) { throw 'The MD-Gsm root CA thumbprint is duplicated in LocalMachine Root.' }
        if ($trusted.Count -eq 0) {
            $publicRoot = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new([byte[]]$root.RawData)
            try { $rootStore.Add($publicRoot) } finally { $publicRoot.Dispose() }
            Write-NetworkLog 'Installed only the public root certificate into LocalMachine Root; the non-exportable signing key remains in LocalMachine My.'
        }
    } finally {
        $rootStore.Close()
        $rootStore.Dispose()
    }
    return $root
}

function Add-ServiceReadAccessToPrivateKey([System.Security.Cryptography.X509Certificates.X509Certificate2] $Certificate) {
    $rsa = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($Certificate)
    if ($null -eq $rsa) { throw 'The API TLS certificate has no RSA private key.' }
    try {
        if ($rsa -is [System.Security.Cryptography.RSACng]) {
            $keyFile = Join-Path $env:ProgramData ('Microsoft\Crypto\Keys\' + $rsa.Key.UniqueName)
        } elseif ($rsa -is [System.Security.Cryptography.RSACryptoServiceProvider]) {
            $keyFile = Join-Path $env:ProgramData ('Microsoft\Crypto\RSA\MachineKeys\' + $rsa.CspKeyContainerInfo.UniqueKeyContainerName)
        } else {
            throw ('Unsupported machine key provider: ' + $rsa.GetType().FullName)
        }
        if (-not (Test-Path -LiteralPath $keyFile -PathType Leaf)) { throw 'The API TLS private-key file could not be resolved in the machine key store.' }
        $serviceSid = [System.Security.Principal.NTAccount]::new('NT SERVICE', $serviceName).Translate([System.Security.Principal.SecurityIdentifier])
        $acl = Get-Acl -LiteralPath $keyFile
        $rule = [System.Security.AccessControl.FileSystemAccessRule]::new($serviceSid, [System.Security.AccessControl.FileSystemRights]::Read, [System.Security.AccessControl.AccessControlType]::Allow)
        $acl.SetAccessRule($rule)
        Set-Acl -LiteralPath $keyFile -AclObject $acl
    } finally {
        $rsa.Dispose()
    }
}

function Test-ServerAuthenticationUsage($Certificate) {
    $extension = $Certificate.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.37' } | Select-Object -First 1
    if ($null -eq $extension) { return $false }
    $parsed = [System.Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension]$extension
    return (@($parsed.EnhancedKeyUsages | Where-Object { $_.Value -eq '1.3.6.1.5.5.7.3.1' }).Count -gt 0)
}

function Get-ExpectedSubjectAlternativeNameBytes([string] $HostName, [string] $NameType) {
    if ($NameType -eq 'IPAddress') {
        $address = [System.Net.IPAddress]::Parse($HostName)
        if ($address.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
            throw 'Only IPv4 subject alternative names are supported by this installer.'
        }
        $bytes = $address.GetAddressBytes()
        $header = [byte[]]@(0x30, 0x06, 0x87, 0x04)
        return ($header + $bytes)
    }

    $dnsBytes = [System.Text.Encoding]::ASCII.GetBytes($HostName)
    if ($dnsBytes.Length -lt 1 -or $dnsBytes.Length -gt 253) {
        throw 'The TLS server DNS name is outside the supported length.'
    }
    $contentLength = $dnsBytes.Length + 2
    if ($contentLength -lt 128) {
        $header = [byte[]]@(0x30, [byte]$contentLength, 0x82, [byte]$dnsBytes.Length)
    } else {
        $header = [byte[]]@(0x30, 0x81, [byte]$contentLength, 0x82, [byte]$dnsBytes.Length)
    }
    return ($header + $dnsBytes)
}

function Test-ServerCertificateName([System.Security.Cryptography.X509Certificates.X509Certificate2] $Certificate, [string] $HostName, [string] $NameType) {
    $sanExtensions = @($Certificate.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.17' })
    if ($sanExtensions.Count -ne 1) { return $false }
    $expected = Get-ExpectedSubjectAlternativeNameBytes -HostName $HostName -NameType $NameType
    return ([BitConverter]::ToString([byte[]]$sanExtensions[0].RawData) -ceq
        [BitConverter]::ToString([byte[]]$expected))
}

function Get-OrCreateServerCertificate([System.Security.Cryptography.X509Certificates.X509Certificate2] $Root, [string] $HostName, [ValidateSet('DNS', 'IPAddress')][string] $NameType) {
    $expectedSubject = 'CN={0}' -f $HostName
    $certificate = Get-ChildItem -Path Cert:\LocalMachine\My |
        Where-Object {
            $_.Subject -eq $expectedSubject -and $_.Issuer -eq $Root.Subject -and $_.HasPrivateKey -and
            $_.NotAfter -gt (Get-Date).AddDays(45) -and (Test-ServerAuthenticationUsage $_) -and
            (Test-Rsa3072OrStronger $_) -and
            (Test-ServerCertificateName -Certificate $_ -HostName $HostName -NameType $NameType)
        } | Sort-Object -Property NotAfter -Descending | Select-Object -First 1

    if ($null -eq $certificate) {
        $notAfter = (Get-Date).AddDays(397)
        if ($notAfter -ge $Root.NotAfter) { $notAfter = $Root.NotAfter.AddDays(-1) }
        if ($NameType -eq 'DNS') {
            $certificate = New-SelfSignedCertificate -Type SSLServerAuthentication -Subject $expectedSubject -DnsName $HostName -Signer $Root -CertStoreLocation Cert:\LocalMachine\My -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA256 -KeyExportPolicy NonExportable -NotAfter $notAfter
        } else {
            $sanExtension = '2.5.29.17={text}IPAddress=' + $HostName
            $certificate = New-SelfSignedCertificate -Type SSLServerAuthentication -Subject $expectedSubject -Signer $Root -CertStoreLocation Cert:\LocalMachine\My -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA256 -KeyExportPolicy NonExportable -NotAfter $notAfter -TextExtension @($sanExtension)
        }
        Write-NetworkLog ('Created or renewed the API server certificate for ' + $HostName + ' (' + $NameType + ').')
    }
    Add-ServiceReadAccessToPrivateKey -Certificate $certificate
    return $certificate
}

function Test-ClientAuthenticationUsage($Certificate) {
    $ekuExtension = $Certificate.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.37' } | Select-Object -First 1
    $keyUsageExtension = $Certificate.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.15' } | Select-Object -First 1
    if ($null -eq $ekuExtension -or $null -eq $keyUsageExtension) { return $false }
    $eku = [System.Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension]$ekuExtension
    $keyUsage = [System.Security.Cryptography.X509Certificates.X509KeyUsageExtension]$keyUsageExtension
    $hasClientAuth = @($eku.EnhancedKeyUsages | Where-Object { $_.Value -eq '1.3.6.1.5.5.7.3.2' }).Count -eq 1
    $hasDigitalSignature = (($keyUsage.KeyUsages -band [System.Security.Cryptography.X509Certificates.X509KeyUsageFlags]::DigitalSignature) -ne 0)
    return ($hasClientAuth -and $hasDigitalSignature)
}

function Get-CertificateSha256Fingerprint([System.Security.Cryptography.X509Certificates.X509Certificate2] $Certificate) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash([byte[]]$Certificate.RawData)).Replace('-', '') }
    finally { $sha.Dispose() }
}

function Get-OrCreateAuditSecurityClientCertificate(
    [System.Security.Cryptography.X509Certificates.X509Certificate2] $Root,
    [string] $ExpectedPriorSha256Fingerprint
) {
    $subject = 'CN=MD-Gsm AuditSecurity Outbox Worker'
    $now = Get-Date
    $named = @(Get-ChildItem -Path Cert:\LocalMachine\My | Where-Object { $_.Subject -eq $subject })
    $valid = @($named | Where-Object {
        $_.Issuer -eq $Root.Subject -and $_.HasPrivateKey -and
        $_.NotBefore -le $now -and $_.NotAfter -gt $now.AddDays(45) -and
        (Test-ClientAuthenticationUsage $_) -and (Test-Rsa3072OrStronger $_)
    })
    if ($valid.Count -gt 1) {
        throw 'More than one valid AuditSecurity client certificate exists; explicit certificate reconciliation is required.'
    }

    $expectedPrior = ([string]$ExpectedPriorSha256Fingerprint -replace '[^0-9A-Fa-f]', '').ToUpperInvariant()
    $priorCertificate = $null
    if (-not [string]::IsNullOrWhiteSpace($ExpectedPriorSha256Fingerprint)) {
        if ($expectedPrior.Length -ne 64) {
            throw 'The previously configured AuditSecurity client certificate fingerprint is invalid; refusing silent replacement.'
        }
        $priorMatches = @($named | Where-Object {
            $_.Issuer -eq $Root.Subject -and $_.HasPrivateKey -and
            $_.NotBefore -le $now -and
            (Test-ClientAuthenticationUsage $_) -and (Test-Rsa3072OrStronger $_) -and
            (Get-CertificateSha256Fingerprint $_) -ceq $expectedPrior
        })
        if ($priorMatches.Count -ne 1) {
            throw 'The previously configured AuditSecurity client certificate is missing, expired or changed; explicit certificate recovery is required.'
        }
        $priorCertificate = $priorMatches[0]
        if ($valid.Count -eq 1 -and
            (Get-CertificateSha256Fingerprint $valid[0]) -ceq $expectedPrior) {
            $certificate = $valid[0]
        } elseif ($priorCertificate.NotAfter -le $now.AddDays(45)) {
            # Reuse an already-created replacement after an interrupted config
            # write; otherwise create one new leaf under the unchanged root.
            if ($valid.Count -eq 1) { $certificate = $valid[0] }
            else { $certificate = $null }
        } else {
            throw 'The AuditSecurity client certificate pin changed before its explicit renewal window.'
        }
    } elseif ($named.Count -gt 0 -and $valid.Count -eq 0) {
        $managedPriorCertificates = @($named | Where-Object {
            $_.Issuer -eq $Root.Subject -and $_.HasPrivateKey -and
            $_.NotBefore -le $now -and
            (Test-ClientAuthenticationUsage $_) -and (Test-Rsa3072OrStronger $_)
        })
        if ($managedPriorCertificates.Count -eq 0) {
            throw 'An unpinned AuditSecurity client certificate exists but cannot be proven as a product certificate under the exact installed root.'
        }
        # Reinstall removes the machine-local pin file but deliberately preserves
        # product certificates and the root key. A proven old leaf may be renewed.
    }

    if ($null -eq $certificate -and $valid.Count -eq 1 -and $null -eq $priorCertificate) {
        $certificate = $valid[0]
    }
    if ($null -eq $certificate) {
        $notAfter = (Get-Date).AddDays(397)
        if ($notAfter -ge $Root.NotAfter) { $notAfter = $Root.NotAfter.AddDays(-1) }
        $certificate = New-SelfSignedCertificate -Type Custom -Subject $subject -Signer $Root -CertStoreLocation Cert:\LocalMachine\My -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA256 -KeyExportPolicy NonExportable -NotAfter $notAfter -KeyUsage DigitalSignature -TextExtension @('2.5.29.37={text}1.3.6.1.5.5.7.3.2')
        Write-NetworkLog 'Created a non-exportable machine-local AuditSecurity Client Authentication certificate signed by the existing MD-Gsm root CA.'
    }

    Add-ServiceReadAccessToPrivateKey -Certificate $certificate
    $chain = [System.Security.Cryptography.X509Certificates.X509Chain]::new()
    try {
        $chain.ChainPolicy.RevocationMode = [System.Security.Cryptography.X509Certificates.X509RevocationMode]::NoCheck
        $chain.ChainPolicy.ApplicationPolicy.Add([System.Security.Cryptography.Oid]::new('1.3.6.1.5.5.7.3.2'))
        if (-not $chain.Build($certificate) -or $chain.ChainElements.Count -lt 2) {
            throw 'The AuditSecurity client certificate does not build a trusted Client Authentication chain.'
        }
        $actualRoot = Get-CertificateSha256Fingerprint $chain.ChainElements[$chain.ChainElements.Count - 1].Certificate
        $expectedRoot = Get-CertificateSha256Fingerprint $Root
        if (-not [string]::Equals($actualRoot, $expectedRoot, [StringComparison]::Ordinal)) {
            throw 'The AuditSecurity client certificate chain does not terminate at the exact installed MD-Gsm root CA.'
        }
    } finally {
        $chain.Dispose()
    }
    return $certificate
}

function Set-NetworkDirectoryAcl {
    $serviceSid = [System.Security.Principal.NTAccount]::new('NT SERVICE', $serviceName).Translate([System.Security.Principal.SecurityIdentifier]).Value
    $icacls = Join-Path $env:windir 'System32\icacls.exe'
    & $icacls $networkRoot '/inheritance:r' '/grant:r' '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' ("*{0}:(OI)(CI)RX" -f $serviceSid) | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw 'Could not restrict the API network configuration directory to SYSTEM, Administrators and the API service SID.'
    }
}

function Enter-NetworkReconfigurationLock {
    $lockPath = Join-Path $networkRoot '.network-reconfiguration.lock'
    $deadline = [DateTime]::UtcNow.AddSeconds(180)
    $lastLockFailure = $null

    while ([DateTime]::UtcNow -lt $deadline) {
        try {
            # File.Open has no six-argument overload. Use the FileStream constructor
            # to retain the exclusive-share and write-through lock semantics.
            $script:networkReconfigurationLockStream = [System.IO.FileStream]::new(
                $lockPath,
                [System.IO.FileMode]::OpenOrCreate,
                [System.IO.FileAccess]::ReadWrite,
                [System.IO.FileShare]::None,
                1,
                [System.IO.FileOptions]::WriteThrough)
            Write-NetworkLog 'Acquired the exclusive machine-local network reconfiguration lock.'
            return
        } catch [System.IO.IOException] {
            $win32Code = $_.Exception.HResult -band 0xFFFF
            if ($win32Code -notin @(32, 33)) { throw }
            $lastLockFailure = $_.Exception.GetType().Name
            Start-Sleep -Milliseconds 150
        }
    }

    throw ('Another MD-Gsm network reconfiguration remained active beyond the bounded lock wait. LastFailureType=' + [string]$lastLockFailure)
}

function Exit-NetworkReconfigurationLock {
    if ($null -ne $script:networkReconfigurationLockStream) {
        $stream = $script:networkReconfigurationLockStream
        $script:networkReconfigurationLockStream = $null
        $stream.Dispose()
    }
}

function Write-JsonAtomically([string] $Path, $Value) {
    $directory = Split-Path -Parent $Path
    if ([string]::IsNullOrWhiteSpace($directory) -or -not [System.IO.Directory]::Exists($directory)) {
        throw 'The target directory for an atomic network configuration write does not exist.'
    }

    # Stage beside the destination so commit is a same-volume filesystem
    # operation. Unique names prevent stale files from interrupted tasks from
    # being reused.
    $fileName = [System.IO.Path]::GetFileName($Path)
    $uniqueSuffix = [Guid]::NewGuid().ToString('N')
    $temporaryPath = Join-Path $directory ('.' + $fileName + '.' + $uniqueSuffix + '.tmp')
    # Preserve the previous destination under a unique same-directory backup
    # until File.Replace returns successfully. This gives recovery a last-known-
    # good copy without moving the replacement across filesystem volumes.
    $backupPath = Join-Path $directory ('.' + $fileName + '.' + $uniqueSuffix + '.bak')
    $json = ConvertTo-Json -InputObject $Value -Depth 12
    $bytes = [System.Text.UTF8Encoding]::new($false).GetBytes($json)
    $stream = $null
    $replacementCommitted = $false

    try {
        try {
            $stream = [System.IO.FileStream]::new(
                $temporaryPath,
                [System.IO.FileMode]::CreateNew,
                [System.IO.FileAccess]::Write,
                [System.IO.FileShare]::None,
                4096,
                [System.IO.FileOptions]::WriteThrough)
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Flush($true)
        } finally {
            if ($null -ne $stream) {
                $stream.Dispose()
                $stream = $null
            }
            [System.Array]::Clear($bytes, 0, $bytes.Length)
        }

        if ([System.IO.File]::Exists($Path)) {
            # Replace is atomic. Keep the old file in a uniquely named backup
            # until the replacement returns successfully, then remove that
            # backup. A failure never deletes the last known-good destination.
            [System.IO.File]::Replace($temporaryPath, $Path, $backupPath)
            $replacementCommitted = $true
        } else {
            try {
                [System.IO.File]::Move($temporaryPath, $Path)
                $replacementCommitted = $true
            } catch [System.IO.IOException] {
                # Another writer may have created the destination after the
                # existence check. Retry with atomic replacement and a real
                # backup path; never use delete-then-move.
                if ([System.IO.File]::Exists($Path)) {
                    [System.IO.File]::Replace($temporaryPath, $Path, $backupPath)
                    $replacementCommitted = $true
                } else {
                    throw
                }
            }
        }
    } finally {
        if ([System.IO.File]::Exists($temporaryPath)) {
            try {
                [System.IO.File]::Delete($temporaryPath)
            } catch {
                Write-NetworkLog ('Could not remove a staged network configuration file. ExceptionType=' +
                    $_.Exception.GetType().FullName)
            }
        }
        if ($replacementCommitted -and [System.IO.File]::Exists($backupPath)) {
            try {
                [System.IO.File]::Delete($backupPath)
            } catch {
                Write-NetworkLog ('Could not remove the retired network configuration backup. ExceptionType=' +
                    $_.Exception.GetType().FullName)
            }
        }
    }
}

function ConvertTo-CanonicalIpv4Network([string] $AddressSpecification) {
    if ([string]::IsNullOrWhiteSpace($AddressSpecification)) {
        throw 'A firewall address filter contains an empty address specification.'
    }

    $parts = $AddressSpecification.Trim() -split '/', 2
    $address = [System.Net.IPAddress]::Parse($parts[0].Trim())
    if ($address.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
        throw 'A firewall address filter contains a non-IPv4 address.'
    }

    if ($parts.Count -eq 1) {
        $prefixLength = 32
    } else {
        $prefixText = $parts[1].Trim()
        if ($prefixText -match '^\d{1,2}$'
) {
            $prefixLength = [int]$prefixText
            if ($prefixLength -lt 0 -or $prefixLength -gt 32) {
                throw 'A firewall IPv4 prefix is outside 0..32.'
            }
        } else {
            $maskAddress = [System.Net.IPAddress]::Parse($prefixText)
            if ($maskAddress.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
                throw 'A firewall subnet mask is not IPv4.'
            }
            $prefixLength = 0
            $zeroBitSeen = $false
            foreach ($octet in $maskAddress.GetAddressBytes()) {
                for ($bit = 7; $bit -ge 0; $bit--) {
                    $isSet = (($octet -band (1 -shl $bit)) -ne 0)
                    if ($isSet) {
                        if ($zeroBitSeen) {
                            throw 'A firewall subnet mask is not contiguous.'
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
function Assert-ActiveApiFirewallRuleMatches($Network) {
    $activeRules = @(Get-NetFirewallRule -PolicyStore ActiveStore -Name $firewallRuleName -ErrorAction Stop)
    if ($activeRules.Count -ne 1) {
        throw 'The effective MD-Gsm HTTPS firewall rule is missing or ambiguous in ActiveStore.'
    }

    $activeRule = $activeRules[0]
    if ($activeRule.Enabled -ne 'True' -or $activeRule.Direction -ne 'Inbound' -or
        $activeRule.Action -ne 'Allow' -or [string]$activeRule.Profile -ne [string]$Network.Profile) {
        throw 'The effective MD-Gsm HTTPS firewall rule does not match the exact enabled inbound Allow profile.'
    }

    # The ActiveStore rule can become visible shortly before its associated
    # address-filter CIM instance. Retry only the read-only association query;
    # every exact scope check remains mandatory.
    $addressFilters = @()
    $addressFilterError = $null
    $addressFilterDeadline = [DateTime]::UtcNow.AddSeconds(4)
    do {
        try {
            $addressFilters = @($activeRule | Get-NetFirewallAddressFilter -PolicyStore ActiveStore -ErrorAction Stop)
            $addressFilterError = $null
        } catch {
            $addressFilters = @()
            $addressFilterError = $_.Exception.Message
        }
        if ($addressFilters.Count -eq 1) { break }
        if ([DateTime]::UtcNow -lt $addressFilterDeadline) {
            Start-Sleep -Milliseconds 200
        }
    } while ([DateTime]::UtcNow -lt $addressFilterDeadline)

    if ($addressFilters.Count -ne 1) {
        $detail = if ([string]::IsNullOrWhiteSpace($addressFilterError)) {
            'No unique address-filter association was returned.'
        } else {
            'Address-filter query: ' + $addressFilterError
        }
        throw ('The effective MD-Gsm HTTPS firewall rule does not have exactly one readable address filter. ' + $detail)
    }

    $actualLocalRaw = @($addressFilters | ForEach-Object { $_.LocalAddress } | ForEach-Object { [string]$_ })
    $actualRemoteRaw = @($addressFilters | ForEach-Object { $_.RemoteAddress } | ForEach-Object { [string]$_ })
    $expectedLocalCanonical = ConvertTo-CanonicalIpv4Network -AddressSpecification ([string]$Network.BindAddress)
    $expectedRemoteCanonical = ConvertTo-CanonicalIpv4Network -AddressSpecification ([string]$Network.Cidr)
    try {
        $actualLocalCanonical = @($actualLocalRaw | ForEach-Object {
            ConvertTo-CanonicalIpv4Network -AddressSpecification $_
        } | Sort-Object -Unique)
        $actualRemoteCanonical = @($actualRemoteRaw | ForEach-Object {
            ConvertTo-CanonicalIpv4Network -AddressSpecification $_
        } | Sort-Object -Unique)
    } catch {
        throw ('The effective MD-Gsm HTTPS firewall address filter is not a valid exact IPv4 scope. ' +
            'ExpectedLocal=' + $expectedLocalCanonical +
            '; ActualLocal=' + ($actualLocalRaw -join ', ') +
            '; ExpectedRemote=' + $expectedRemoteCanonical +
            '; ActualRemote=' + ($actualRemoteRaw -join ', '))
    }

    if ($actualLocalCanonical.Count -ne 1 -or
        $actualLocalCanonical[0] -ne $expectedLocalCanonical -or
        $actualRemoteCanonical.Count -ne 1 -or
        $actualRemoteCanonical[0] -ne $expectedRemoteCanonical) {
        throw ('The effective MD-Gsm HTTPS firewall address scope differs from the exact selected host and private CIDR. ' +
            'ExpectedLocal=' + $expectedLocalCanonical +
            '; ActualLocal=' + ($actualLocalCanonical -join ', ') +
            '; ExpectedRemote=' + $expectedRemoteCanonical +
            '; ActualRemote=' + ($actualRemoteCanonical -join ', '))
    }

    $interfaceFilters = @($activeRule | Get-NetFirewallInterfaceFilter -PolicyStore ActiveStore -ErrorAction Stop)
    $interfaceAliases = @($interfaceFilters | ForEach-Object { $_.InterfaceAlias } | ForEach-Object { [string]$_ } | Sort-Object -Unique)
    if ($interfaceFilters.Count -ne 1 -or $interfaceAliases.Count -ne 1 -or
        $interfaceAliases[0] -ne [string]$Network.InterfaceAlias) {
        throw 'The effective MD-Gsm HTTPS firewall rule is not restricted to the exact selected interface.'
    }

    $portFilters = @($activeRule | Get-NetFirewallPortFilter -PolicyStore ActiveStore -ErrorAction Stop)
    if ($portFilters.Count -ne 1 -or [string]$portFilters[0].Protocol -ne 'TCP' -or
        [string]$portFilters[0].LocalPort -ne [string]$httpsPort) {
        throw 'The effective MD-Gsm HTTPS firewall rule is not restricted to the exact TCP HTTPS port.'
    }

    $applicationFilters = @($activeRule | Get-NetFirewallApplicationFilter -PolicyStore ActiveStore -ErrorAction Stop)
    if ($applicationFilters.Count -ne 1 -or
        [string]::Compare([string]$applicationFilters[0].Program, $apiExe, [System.StringComparison]::OrdinalIgnoreCase) -ne 0) {
        throw 'The effective MD-Gsm HTTPS firewall rule is not restricted to the exact API executable.'
    }
}

function Set-ApiFirewallRule($Network) {
    if ($Network.Mode -ne 'Https') {
        Get-NetFirewallRule -Name $firewallRuleName -ErrorAction SilentlyContinue |
            Remove-NetFirewallRule -ErrorAction Stop
        return
    }

    # A Completed Setup service restart may queue an idempotent second task.
    # Preserve a rule whose full ActiveStore scope already matches this run.
    $hasExistingRule = @(Get-NetFirewallRule -Name $firewallRuleName -ErrorAction SilentlyContinue).Count -gt 0
    if ($hasExistingRule) {
        try {
            Assert-ActiveApiFirewallRuleMatches -Network $Network
            Write-NetworkLog 'The existing ActiveStore HTTPS firewall rule already matches the exact host, CIDR, interface, port, profile and API executable; it was preserved.'
            return
        } catch {
            Write-NetworkLog ('The existing HTTPS firewall rule did not pass exact readback and will be replaced. FailureType=' + $_.Exception.GetType().Name)
        }
    }

    Get-NetFirewallRule -Name $firewallRuleName -ErrorAction SilentlyContinue |
        Remove-NetFirewallRule -ErrorAction Stop
    $null = New-NetFirewallRule -Name $firewallRuleName -DisplayName 'MD-Gsm Central API HTTPS (private network only)' -Direction Inbound -Action Allow -Enabled True -Protocol TCP -LocalPort $httpsPort -LocalAddress $Network.BindAddress -RemoteAddress $Network.Cidr -InterfaceAlias $Network.InterfaceAlias -Profile $Network.Profile -Program $apiExe -EdgeTraversalPolicy Block

    Assert-ActiveApiFirewallRuleMatches -Network $Network
    Write-NetworkLog 'The effective ActiveStore HTTPS firewall rule and its host, CIDR, interface, TCP port and API executable filters were read back and verified exactly.'
}

function Set-DesktopApiBaseUrl([string] $BaseUrl) {
    $desktopSettingsPath = Join-Path $InstallDirectory 'appsettings.json'
    if (-not (Test-Path -LiteralPath $desktopSettingsPath -PathType Leaf)) {
        throw 'The central Desktop appsettings.json file is missing; the central UI cannot be safely bound to the API endpoint.'
    }
    $settings = Get-Content -LiteralPath $desktopSettingsPath -Raw | ConvertFrom-Json
    $apiSettings = [pscustomobject]@{ BaseUrl = $BaseUrl; TimeoutSeconds = 8 }
    if ($null -ne $settings.PSObject.Properties['Api']) {
        $settings.Api = $apiSettings
    } else {
        $settings | Add-Member -MemberType NoteProperty -Name Api -Value $apiSettings
    }
    Write-JsonAtomically -Path $desktopSettingsPath -Value $settings
    Write-NetworkLog ('Central Desktop client configured to use HTTPS endpoint ' + $BaseUrl + '.')
}

function Set-PublicBundleAcl([string] $Path) {
    $icacls = Join-Path $env:windir 'System32\icacls.exe'
    & $icacls $Path '/inheritance:r' '/grant:r' '*S-1-5-18:F' '*S-1-5-32-544:F' '*S-1-5-32-545:R' | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw 'Could not restrict the public client bundle to SYSTEM/Administrators write access and Users read access.'
    }
}

function Register-CertificateRenewalTask {
    $scriptPath = Join-Path $InstallDirectory 'Configure-MDGsmNetwork.ps1'
    if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) { throw 'The network certificate renewal script is missing from Program Files.' }
    $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $scriptPath + '" -InstallDirectory "' + $InstallDirectory + '" -RenewOnly'
    $action = New-ScheduledTaskAction -Execute $powerShellExe -Argument $arguments
    $trigger = New-ScheduledTaskTrigger -Daily -At 3:20am
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 10)
    Register-ScheduledTask -TaskName $renewalTaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description 'Renews the MD-Gsm API TLS leaf certificate before expiry; keeps the same trusted root CA.' -Force | Out-Null
}


function Register-SetupNetworkReevaluationTask {
    $scriptPath = Join-Path $InstallDirectory 'Configure-MDGsmNetwork.ps1'
    if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) {
        throw 'The fixed Central Setup network re-evaluation script is missing from Program Files.'
    }

    $serviceSid = [System.Security.Principal.NTAccount]::new('NT SERVICE', $serviceName).Translate(
        [System.Security.Principal.SecurityIdentifier]).Value
    if (-not $serviceSid.StartsWith('S-1-5-80-', [StringComparison]::Ordinal)) {
        throw 'The MDGsmApi Service SID is not a valid virtual-service identity.'
    }

    $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' +
        $scriptPath + '" -InstallDirectory "' + $InstallDirectory + '" -ReevaluateOnly'
    $action = New-ScheduledTaskAction -Execute $powerShellExe -Argument $arguments
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    # Queue a follow-up when multiple module-owned receipts are committed
    # while an earlier network reconciliation is still running.
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 10) -MultipleInstances Queue

    Register-ScheduledTask -TaskName $setupNetworkReevaluationTaskName -Action $action -Principal $principal -Settings $settings -Description 'Re-evaluates MD-Gsm Central Setup completion using the SYSTEM-owned lifecycle receipts.' -Force | Out-Null

    # The API process receives only read/execute rights on this one immutable
    # task. Its fixed action runs as SYSTEM; it cannot change the task definition,
    # choose arguments, or execute a caller-supplied script.
    $taskService = New-Object -ComObject 'Schedule.Service'
    $taskService.Connect()
    $registeredTask = $taskService.GetFolder('\').GetTask($setupNetworkReevaluationTaskName)
    $taskSddl = 'D:P(A;;FA;;;SY)(A;;FA;;;BA)(A;;GRGX;;;' + $serviceSid + ')'
    # TASK_DONT_ADD_PRINCIPAL_ACE prevents Task Scheduler from appending a principal ACE outside the fixed ACL.
    $registeredTask.SetSecurityDescriptor($taskSddl, 0x10)
    $readbackSddl = [string]$registeredTask.GetSecurityDescriptor(7)
    $readbackAces = @([regex]::Matches($readbackSddl, '\([^)]+\)') | ForEach-Object { $_.Value })
    $readbackAllowsOnly = ($readbackAces.Count -eq 3) -and
        (@($readbackAces | Where-Object { -not $_.StartsWith('(A;', [StringComparison]::Ordinal) }).Count -eq 0)
    $systemAceCount = @($readbackAces | Where-Object {
        $_ -eq '(A;;FA;;;SY)' -or $_ -eq '(A;;FA;;;S-1-5-18)'
    }).Count
    $administratorsAceCount = @($readbackAces | Where-Object {
        $_ -eq '(A;;FA;;;BA)' -or $_ -eq '(A;;FA;;;S-1-5-32-544)'
    }).Count
    $serviceAceCount = @($readbackAces | Where-Object {
        $_ -eq ('(A;;GRGX;;;' + $serviceSid + ')') -or
        $_ -eq ('(A;;0x1200a9;;;' + $serviceSid + ')')
    }).Count
    $hasExactPrincipalsAndRights = (
        $readbackAces.Count -eq 3 -and
        $systemAceCount -eq 1 -and
        $administratorsAceCount -eq 1 -and
        $serviceAceCount -eq 1
    )
    $hasProtectedDacl = $readbackSddl -match 'D:P'
    if (-not $readbackAllowsOnly -or -not $hasExactPrincipalsAndRights -or -not $hasProtectedDacl) {
        $aceSummary = $readbackAces -join '|'
        throw ('The fixed network re-evaluation task DACL readback did not match. ' +
            'Protected=' + [string]$hasProtectedDacl +
            '; AllowOnly=' + [string]$readbackAllowsOnly +
            '; ACECount=' + [string]$readbackAces.Count +
            '; SYSTEM=' + [string]$systemAceCount +
            '; Administrators=' + [string]$administratorsAceCount +
            '; APIService=' + [string]$serviceAceCount +
            '; ExactPrincipalsAndRights=' + [string]$hasExactPrincipalsAndRights +
            '; SDDL=' + $readbackSddl +
            '; ACEs=' + $aceSummary)
    }
}

if (-not (Test-Path -LiteralPath $apiExe -PathType Leaf)) {
    throw 'The central API executable is missing; network configuration was not changed.'
}

New-Item -ItemType Directory -Path $networkRoot -Force | Out-Null
Set-NetworkDirectoryAcl
Enter-NetworkReconfigurationLock

# Setup and the daily renewal task run with -NoProfile. Remove stale exposure first,
# then explicitly initialize the Certificate provider before any certificate access.
$certificateProviderBootstrapPath = Join-Path $PSScriptRoot 'Initialize-MDGsmCertificateProvider.ps1'
if (-not (Test-Path -LiteralPath $certificateProviderBootstrapPath -PathType Leaf)) {
    throw 'The Windows certificate-provider bootstrap script is missing from the installation.'
}
. $certificateProviderBootstrapPath
Initialize-MDGsmCertificateProvider

$oldConfig = $null
if (Test-Path -LiteralPath $networkConfigPath -PathType Leaf) {
    try { $oldConfig = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json }
    catch { throw 'The existing API network configuration is invalid; refusing to overwrite it.' }
}

$network = Get-PrimaryPrivateNetwork
$setupCompleted = Test-CentralSetupCompletion -OldConfig $oldConfig
if (-not $setupCompleted -and $network.Mode -ne 'Loopback') {
    $network = [pscustomobject]@{
        Mode = 'Loopback'; HostName = '127.0.0.1'; BindAddress = '127.0.0.1'
        Cidr = $null; InterfaceAlias = $null; Profile = $null; CertificateNameType = 'IPAddress'
        Reason = 'Central Setup Owner, Organization and initial FiscalPeriod receipts are not all committed and verified; remote access remains disabled.'
    }
    Write-NetworkLog $network.Reason
}
if ($network.Mode -eq 'Loopback') { Write-NetworkLog $network.Reason }
else { Write-NetworkLog ('Verified Central Setup completion; detected private network ' + $network.Cidr + ' on ' + $network.InterfaceAlias + ' using Windows profile ' + $network.Profile + '.') }

$preserveExistingFirewall = $false
if ($network.Mode -eq 'Https') {
    try {
        Assert-ActiveApiFirewallRuleMatches -Network $network
        $preserveExistingFirewall = $true
        Write-NetworkLog 'The existing inbound HTTPS rule matches the validated Setup receipts and selected private network; it will be preserved during idempotent reconciliation.'
    } catch {
        $preserveExistingFirewall = $false
    }
}
if (-not $preserveExistingFirewall) {
    try {
        Get-NetFirewallRule -Name $firewallRuleName -ErrorAction SilentlyContinue |
            Remove-NetFirewallRule -ErrorAction Stop
    } catch {
        throw 'The existing MD-Gsm HTTPS firewall rule could not be removed before reconfiguration; refusing to continue.'
    }
}

$hadPriorNetworkConfiguration = [bool](
    ($null -ne $oldConfig) -and
    -not [string]::IsNullOrWhiteSpace([string]$oldConfig.Network.CertificateThumbprint)
)
$expectedPriorRootThumbprint = if ($null -eq $oldConfig) { '' } else { [string]$oldConfig.Network.RootCaThumbprint }
$root = Get-OrCreateRootAuthority -HadPriorNetworkConfiguration $hadPriorNetworkConfiguration -ExpectedPriorRootThumbprint $expectedPriorRootThumbprint
$serverCertificate = Get-OrCreateServerCertificate -Root $root -HostName $network.HostName -NameType $network.CertificateNameType
$priorAuditClientFingerprint = if ($null -eq $oldConfig -or $null -eq $oldConfig.AuditSecurity -or $null -eq $oldConfig.AuditSecurity.MutualTls) { '' } else { [string]$oldConfig.AuditSecurity.MutualTls.ClientCertificateSha256Fingerprint }
$auditSecurityClientCertificateOutput = @(Get-OrCreateAuditSecurityClientCertificate -Root $root -ExpectedPriorSha256Fingerprint $priorAuditClientFingerprint)
$auditSecurityClientCertificates = @($auditSecurityClientCertificateOutput | Where-Object {
    $_ -is [System.Security.Cryptography.X509Certificates.X509Certificate2]
})
if ($auditSecurityClientCertificates.Count -ne 1) {
    $auditCertificateOutputTypes = @($auditSecurityClientCertificateOutput | ForEach-Object {
        if ($null -eq $_) { 'null' } else { $_.GetType().FullName }
    }) -join ','
    throw ('AuditSecurity client certificate provisioning did not return exactly one certificate object; refusing to write machine trust pins. CertificateCount=' +
        $auditSecurityClientCertificates.Count + '; OutputCount=' + $auditSecurityClientCertificateOutput.Count +
        '; OutputTypes=' + $auditCertificateOutputTypes)
}
$auditSecurityClientCertificate = [System.Security.Cryptography.X509Certificates.X509Certificate2]$auditSecurityClientCertificates[0]
$auditSecurityClientFingerprint = Get-CertificateSha256Fingerprint -Certificate $auditSecurityClientCertificate
$auditSecurityRootFingerprint = Get-CertificateSha256Fingerprint $root
$serverName = $network.HostName
$apiBaseUrl = 'https://{0}:{1}/' -f $serverName, $httpsPort
$allowedHosts = if ($network.Mode -eq 'Https') { $serverName + ';localhost;127.0.0.1' } else { 'localhost;127.0.0.1' }

$config = [ordered]@{
    AllowedHosts = $allowedHosts
    Network = [ordered]@{
        Mode = 'Https'
        BindAddress = $network.BindAddress
        Port = $httpsPort
        ServerName = $serverName
        CertificateThumbprint = $serverCertificate.Thumbprint
        RootCaThumbprint = $root.Thumbprint
        InterfaceAlias = $network.InterfaceAlias
        NetworkCidr = $network.Cidr
        WindowsProfile = $network.Profile
        ApiBaseUrl = $apiBaseUrl
        RemoteAccessEnabled = ($network.Mode -eq 'Https')
    }
    AuditSecurity = [ordered]@{
        Ingestion = [ordered]@{ Enabled = $true }
        OutboxWorker = [ordered]@{ Enabled = $true }
        MutualTls = [ordered]@{
            ClientCertificateSha256Fingerprint = $auditSecurityClientFingerprint
            RootCaSha256Fingerprint = $auditSecurityRootFingerprint
        }
    }
}

# Preserve the non-secret O-46 bootstrap binding across TLS certificate renewal
# and network reconfiguration. Setup owns the initial value and the API service
# reads this machine-local file through its read-only Service-SID ACL.
if ($null -ne $oldConfig -and $null -ne $oldConfig.IdentityAccess) {
    $config['IdentityAccess'] = $oldConfig.IdentityAccess
}

$configJson = $config | ConvertTo-Json -Depth 12
$oldJson = if ($null -eq $oldConfig) { '' } else { $oldConfig | ConvertTo-Json -Depth 12 }
$changed = $oldJson -cne $configJson
Write-JsonAtomically -Path $networkConfigPath -Value $config
Set-NetworkDirectoryAcl
Set-DesktopApiBaseUrl -BaseUrl $apiBaseUrl

if ($config.Network.RemoteAccessEnabled) {
    $bundle = [ordered]@{
        schemaVersion = 1
        apiBaseUrl = $apiBaseUrl
        rootCaThumbprint = $root.Thumbprint
        rootCaSubject = $root.Subject
        rootCaNotAfterUtc = $root.NotAfter.ToUniversalTime().ToString('o')
        rootCaCertificateBase64 = [Convert]::ToBase64String($root.RawData)
        transferInstruction = 'Transfer this public connection file to each client using trusted physical media or an already authenticated channel. Do not trust a replacement file received from an unknown source.'
    }
    Write-JsonAtomically -Path $bundlePath -Value $bundle
    $publicDirectory = Split-Path -Parent $publicBundlePath
    New-Item -ItemType Directory -Path $publicDirectory -Force | Out-Null
    Copy-Item -LiteralPath $bundlePath -Destination $publicBundlePath -Force
    Set-PublicBundleAcl -Path $publicBundlePath
    Write-NetworkLog ('Client connection bundle written to ' + $publicBundlePath + '. It contains only the public root certificate and API URL; ordinary users have read-only access.')
} else {
    Remove-Item -LiteralPath $bundlePath -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $publicBundlePath -Force -ErrorAction SilentlyContinue
    Write-NetworkLog 'No private/domain network is available. The API remains HTTPS loopback-only and no remote client bundle is exported.'
}

if (-not $RenewOnly -and -not $ReevaluateOnly) {
    Register-CertificateRenewalTask
    Register-SetupNetworkReevaluationTask
}

# Open inbound HTTPS only after every preceding local setting and client bundle
# has been written successfully. If the Firewall rule cannot be made exact,
# degrade to loopback-only rather than leave a partially exposed installation.
try {
    Set-ApiFirewallRule -Network $network
} catch {
    $firewallFailure = $_.Exception.Message
    $network = [pscustomobject]@{
        Mode = 'Loopback'; HostName = '127.0.0.1'; BindAddress = '127.0.0.1'
        Cidr = $null; InterfaceAlias = $null; Profile = $null; CertificateNameType = 'IPAddress'
    }
    $apiBaseUrl = 'https://127.0.0.1:5081/'
    $serverCertificate = Get-OrCreateServerCertificate -Root $root -HostName '127.0.0.1' -NameType 'IPAddress'
    $config = [ordered]@{
        AllowedHosts = 'localhost;127.0.0.1'
        Network = [ordered]@{
            Mode = 'Https'; BindAddress = '127.0.0.1'; Port = $httpsPort
            ServerName = '127.0.0.1'; CertificateThumbprint = $serverCertificate.Thumbprint
            RootCaThumbprint = $root.Thumbprint
            InterfaceAlias = $null; NetworkCidr = $null; WindowsProfile = $null
            ApiBaseUrl = $apiBaseUrl; RemoteAccessEnabled = $false
        }
        AuditSecurity = [ordered]@{
            Ingestion = [ordered]@{ Enabled = $true }
            OutboxWorker = [ordered]@{ Enabled = $true }
            MutualTls = [ordered]@{
                ClientCertificateSha256Fingerprint = $auditSecurityClientFingerprint
                RootCaSha256Fingerprint = $auditSecurityRootFingerprint
            }
        }
    }
    Write-JsonAtomically -Path $networkConfigPath -Value $config
    Set-NetworkDirectoryAcl
    Set-DesktopApiBaseUrl -BaseUrl $apiBaseUrl
    Remove-Item -LiteralPath $bundlePath -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $publicBundlePath -Force -ErrorAction SilentlyContinue
    Set-ApiFirewallRule -Network $network
    Write-NetworkLog ('Firewall configuration failed; remote exposure was removed and the API remains HTTPS loopback-only. Reason: ' + $firewallFailure)
}

if (($RenewOnly -or $ReevaluateOnly) -and $changed) {
    $service = Get-Service -Name $serviceName -ErrorAction SilentlyContinue
    if ($null -ne $service -and $service.Status -eq 'Running') {
        try {
            Restart-Service -Name $serviceName -Force
            $deadline = (Get-Date).AddSeconds(40)
            do {
                Start-Sleep -Milliseconds 500
                $service.Refresh()
            } while ($service.Status -ne 'Running' -and (Get-Date) -lt $deadline)
            if ($service.Status -ne 'Running') {
                throw 'MDGsmApi did not return to Running after the TLS/network configuration changed.'
            }
            $healthUri = [Uri]::new([Uri]$apiBaseUrl, 'health/live').AbsoluteUri
            $healthy = $false
            $healthDeadline = (Get-Date).AddSeconds(30)
            while (-not $healthy -and (Get-Date) -lt $healthDeadline) {
                try {
                    $response = Invoke-WebRequest -UseBasicParsing -Uri $healthUri -TimeoutSec 4
                    $healthy = ($response.StatusCode -eq 200)
                } catch {
                    Start-Sleep -Milliseconds 500
                }
            }
            if (-not $healthy) {
                throw 'MDGsmApi failed the HTTPS liveness check after its network/certificate update.'
            }
            Write-NetworkLog 'The updated HTTPS listener returned to Running and passed its liveness probe.'
        } catch {
            Get-NetFirewallRule -Name $firewallRuleName -ErrorAction SilentlyContinue |
                Remove-NetFirewallRule -ErrorAction SilentlyContinue
            throw
        }
    }
}

if ($config.Network.RemoteAccessEnabled) {
    Write-NetworkLog ('Remote HTTPS is configured at ' + $apiBaseUrl + ' for network ' + $config.Network.NetworkCidr + '; PostgreSQL remains local and is not opened in Windows Firewall.')
    Write-Output ('MDGSM_REMOTE_API_URL=' + $apiBaseUrl)
    Write-Output ('MDGSM_CLIENT_CONNECTION_BUNDLE=' + $publicBundlePath)
} else {
    Write-NetworkLog 'Remote access is not enabled. HTTPS is bound only to 127.0.0.1:5081.'
    Write-Output 'MDGSM_REMOTE_API_URL=disabled'
}

Exit-NetworkReconfigurationLock
