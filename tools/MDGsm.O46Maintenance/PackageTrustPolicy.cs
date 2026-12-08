using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;\nusing System.Runtime.Versioning;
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
[SupportedOSPlatform("windows")]\ninternal sealed class WindowsRegistryTrustPolicyProvider : IPackageTrustPolicyProvider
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
            .Where(certificate => string.Equals(CertificateSha256(certificate), rootSha256, StringComparison.Ordinal))
            .ToArray();

        if (roots.Length != 1)
        {
            throw new PackageVerificationException("The independently provisioned O-46 root certificate is missing or ambiguous in LocalMachine Trusted Root.");
        }

        var root = X509CertificateLoader.LoadCertificate(roots[0].RawData);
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

    internal static string CertificateSha256(X509Certificate2 certificate) =>
        Convert.ToHexString(SHA256.HashData(certificate.RawData)).ToLowerInvariant();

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
