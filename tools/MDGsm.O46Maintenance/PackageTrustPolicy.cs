using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Runtime.Versioning;
using System.Security.AccessControl;
using System.Security.Principal;
using Microsoft.Win32;

namespace MDGsm.O46Maintenance;

internal sealed class PackageTrustPolicy : IDisposable
{
    internal PackageTrustPolicy(
        string packageId,
        Version minimumPackageVersion,
        X509Certificate2 rootCertificate,
        IReadOnlySet<string> allowedSignerSha256,
        X509RevocationMode revocationMode)
    {
        PackageId = packageId;
        MinimumPackageVersion = minimumPackageVersion;
        RootCertificate = rootCertificate;
        AllowedSignerSha256 = allowedSignerSha256;
        RevocationMode = revocationMode;
    }

    internal string PackageId { get; }
    internal Version MinimumPackageVersion { get; }
    internal X509Certificate2 RootCertificate { get; }
    internal IReadOnlySet<string> AllowedSignerSha256 { get; }
    internal X509RevocationMode RevocationMode { get; }

    public void Dispose() => RootCertificate.Dispose();
}

internal interface IPackageTrustPolicyProvider
{
    PackageTrustPolicy Load();
}

/// <summary>
/// Production trust is provisioned outside the package. The package itself
/// never supplies a root certificate, signer pin or revocation policy.
/// </summary>
[SupportedOSPlatform("windows")]
internal sealed class WindowsRegistryTrustPolicyProvider : IPackageTrustPolicyProvider
{
    private const string TrustRegistryPath = @"SOFTWARE\MD-Gsm\O46Maintenance\Trust";

    public PackageTrustPolicy Load()
    {
        if (!OperatingSystem.IsWindows())
        {
            throw new PackageVerificationException("The production O-46 trust policy is available only on Windows.");
        }

        using var key = Registry.LocalMachine.OpenSubKey(TrustRegistryPath, writable: false)
            ?? throw new PackageVerificationException("The independent O-46 Maintenance trust policy has not been provisioned.");

        var releaseSignerSid = ReadOptionalSignerSid(key, "ReleaseSignerSid");
        ValidateRegistryAcl(key, releaseSignerSid);
        var policyVersion = ReadString(key, "TrustPolicyVersion");
        if (!string.Equals(policyVersion, "1", StringComparison.Ordinal))
        {
            throw new PackageVerificationException("The independent O-46 trust policy version is missing or unsupported.");
        }

        var packageId = ReadString(key, "PackageId");
        var minimumVersionText = ReadString(key, "MinimumPackageVersion");
        var rootSha256 = NormalizeSha256(ReadString(key, "RootCertificateSha256"));
        var signerValues = key.GetValue("AllowedSignerSha256", null, RegistryValueOptions.DoNotExpandEnvironmentNames) as string[]
            ?? throw new PackageVerificationException("The independent signer allow-list is missing or has the wrong registry type.");

        if (!string.Equals(packageId, PackageManifestCodec.PackageId, StringComparison.Ordinal))
        {
            throw new PackageVerificationException("The machine trust policy is not scoped to the O-46 Maintenance package.");
        }

        if (!Version.TryParse(minimumVersionText, out var minimumVersion) ||
            minimumVersion.Revision >= 0 ||
            !System.Text.RegularExpressions.Regex.IsMatch(minimumVersionText, "^[0-9]+\\.[0-9]+\\.[0-9]+$"))
        {
            throw new PackageVerificationException("The minimum trusted O-46 package version is invalid.");
        }

        if (signerValues.Length is 0 or > 16)
        {
            throw new PackageVerificationException("The independent signer allow-list is empty or exceeds its bounded size.");
        }

        var allowedSigners = new HashSet<string>(StringComparer.Ordinal);
        foreach (var value in signerValues)
        {
            if (!allowedSigners.Add(NormalizeSha256(value)))
            {
                throw new PackageVerificationException("The independent signer allow-list contains a duplicate certificate pin.");
            }
        }

        using var rootStore = new X509Store(StoreName.Root, StoreLocation.LocalMachine);
        rootStore.Open(OpenFlags.ReadOnly | OpenFlags.OpenExistingOnly);
        var roots = rootStore.Certificates
            .Cast<X509Certificate2>()
            .Where(certificate => string.Equals(CertificateFingerprint.Sha256(certificate), rootSha256, StringComparison.Ordinal))
            .ToArray();

        if (roots.Length != 1)
        {
            throw new PackageVerificationException("The independently provisioned O-46 root certificate is missing or ambiguous in LocalMachine Trusted Root.");
        }

        var root = X509CertificateLoader.LoadCertificate(roots[0].RawData);
        var now = DateTime.UtcNow;
        if (now < root.NotBefore.ToUniversalTime() || now >= root.NotAfter.ToUniversalTime())
        {
            root.Dispose();
            throw new PackageVerificationException("The pinned O-46 trust anchor is outside its validity interval.");
        }

        var basicConstraints = root.Extensions.OfType<X509BasicConstraintsExtension>().SingleOrDefault();
        var keyUsage = root.Extensions.OfType<X509KeyUsageExtension>().SingleOrDefault();
        if (basicConstraints?.CertificateAuthority != true ||
            keyUsage is null ||
            !keyUsage.KeyUsages.HasFlag(X509KeyUsageFlags.KeyCertSign))
        {
            root.Dispose();
            throw new PackageVerificationException("The pinned O-46 trust anchor is not a CA certificate suitable for certificate-chain validation.");
        }

        // Revocation is intentionally online and fail-closed in the production
        // provider. There is no registry switch or command-line bypass.
        return new PackageTrustPolicy(
            packageId,
            minimumVersion,
            root,
            allowedSigners,
            X509RevocationMode.Online);
    }

    private static void ValidateRegistryAcl(RegistryKey key, string? releaseSignerSid)
    {
        RegistrySecurity security;
        try
        {
            security = key.GetAccessControl(AccessControlSections.Access);
        }
        catch (Exception ex) when (ex is UnauthorizedAccessException or System.Security.SecurityException or PlatformNotSupportedException)
        {
            throw new PackageVerificationException("The independent O-46 trust policy ACL could not be read.", ex);
        }

        ValidateRegistrySecurity(security, releaseSignerSid);
    }

    internal static void ValidateRegistrySecurity(RegistrySecurity security, string? releaseSignerSid = null)
    {
        ArgumentNullException.ThrowIfNull(security);
        if (!security.AreAccessRulesProtected)
        {
            throw new PackageVerificationException("The independent O-46 trust policy inherits registry permissions.");
        }

        string? normalizedReleaseSignerSid = null;
        if (releaseSignerSid is not null)
        {
            SecurityIdentifier sid;
            try
            {
                sid = new SecurityIdentifier(releaseSignerSid);
            }
            catch (ArgumentException ex)
            {
                throw new PackageVerificationException("The independent O-46 release signer SID is malformed.", ex);
            }

            if (sid.IsWellKnown(WellKnownSidType.LocalSystemSid) ||
                sid.IsWellKnown(WellKnownSidType.BuiltinAdministratorsSid) ||
                sid.IsWellKnown(WellKnownSidType.BuiltinUsersSid) ||
                sid.IsWellKnown(WellKnownSidType.WorldSid) ||
                sid.IsWellKnown(WellKnownSidType.AuthenticatedUserSid) ||
                sid.IsWellKnown(WellKnownSidType.InteractiveSid) ||
                sid.IsWellKnown(WellKnownSidType.NetworkSid) ||
                sid.IsWellKnown(WellKnownSidType.AnonymousSid) ||
                sid.IsWellKnown(WellKnownSidType.BuiltinGuestsSid) ||
                sid.Value is "S-1-5-6" or "S-1-5-19" or "S-1-5-20")
            {
                throw new PackageVerificationException("The independent O-46 release signer SID must be a dedicated identity, not a broad built-in principal.");
            }

            normalizedReleaseSignerSid = sid.Value;
        }

        var systemSid = "S-1-5-18";
        var administratorsSid = "S-1-5-32-544";
        var rules = security.GetAccessRules(
                includeExplicit: true,
                includeInherited: true,
                targetType: typeof(SecurityIdentifier))
            .Cast<RegistryAccessRule>()
            .ToArray();

        var expectedRuleCount = normalizedReleaseSignerSid is null ? 2 : 3;
        if (rules.Length != expectedRuleCount)
        {
            throw new PackageVerificationException("The independent O-46 trust policy ACL has an unexpected number of principals.");
        }

        var observed = new HashSet<string>(StringComparer.Ordinal);
        foreach (var rule in rules)
        {
            if (rule.IsInherited ||
                rule.AccessControlType != AccessControlType.Allow ||
                rule.InheritanceFlags != InheritanceFlags.ContainerInherit ||
                rule.PropagationFlags != PropagationFlags.None ||
                rule.IdentityReference is not SecurityIdentifier sid ||
                !observed.Add(sid.Value))
            {
                throw new PackageVerificationException("The independent O-46 trust policy ACL contains an inherited, deny, duplicate or malformed rule.");
            }

            if (string.Equals(sid.Value, systemSid, StringComparison.Ordinal) ||
                string.Equals(sid.Value, administratorsSid, StringComparison.Ordinal))
            {
                if (rule.RegistryRights != RegistryRights.FullControl)
                {
                    throw new PackageVerificationException("LOCAL SYSTEM and BUILTIN Administrators must be the only trust-policy writers.");
                }
            }
            else if (normalizedReleaseSignerSid is not null &&
                     string.Equals(sid.Value, normalizedReleaseSignerSid, StringComparison.Ordinal))
            {
                if (rule.RegistryRights != RegistryRights.ReadKey)
                {
                    throw new PackageVerificationException("The dedicated release signer may read, but must never write, the machine trust policy.");
                }
            }
            else
            {
                throw new PackageVerificationException("The independent O-46 trust policy ACL contains an unapproved principal.");
            }
        }

        var expectedSids = new HashSet<string>(StringComparer.Ordinal)
        {
            systemSid,
            administratorsSid
        };
        if (normalizedReleaseSignerSid is not null)
        {
            expectedSids.Add(normalizedReleaseSignerSid);
        }

        if (!observed.SetEquals(expectedSids))
        {
            throw new PackageVerificationException("The independent O-46 trust policy ACL must grant FullControl only to SYSTEM/Administrators and optional ReadKey only to the exact release signer SID.");
        }
    }

    private static string? ReadOptionalSignerSid(RegistryKey key, string name)
    {
        try
        {
            if (key.GetValueKind(name) != RegistryValueKind.String)
            {
                throw new PackageVerificationException("The independent O-46 release signer SID has the wrong registry type.");
            }
        }
        catch (ArgumentException)
        {
            return null;
        }

        if (key.GetValue(name, null, RegistryValueOptions.DoNotExpandEnvironmentNames) is not string value ||
            string.IsNullOrWhiteSpace(value))
        {
            throw new PackageVerificationException("The independent O-46 release signer SID is empty or invalid.");
        }

        return value.Trim();
    }

    private static string ReadString(RegistryKey key, string name)
    {
        if (key.GetValueKind(name) != RegistryValueKind.String ||
            key.GetValue(name, null, RegistryValueOptions.DoNotExpandEnvironmentNames) is not string value ||
            string.IsNullOrWhiteSpace(value))
        {
            throw new PackageVerificationException($"The independent O-46 trust setting '{name}' is missing or invalid.");
        }

        return value.Trim();
    }

    private static string NormalizeSha256(string value)
    {
        var normalized = value.Replace(":", string.Empty, StringComparison.Ordinal)
            .Replace(" ", string.Empty, StringComparison.Ordinal)
            .ToLowerInvariant();
        if (!System.Text.RegularExpressions.Regex.IsMatch(normalized, "^[0-9a-f]{64}$"))
        {
            throw new PackageVerificationException("A trust-policy SHA-256 certificate pin is malformed.");
        }

        return normalized;
    }
}
