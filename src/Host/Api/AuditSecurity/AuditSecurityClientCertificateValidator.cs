using System.Net.Security;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;

namespace MDGsm.Api.AuditSecurity;

/// <summary>
/// Enforces an exact leaf-certificate pin, Client Authentication EKU, DigitalSignature usage
/// and a locally trusted chain terminating at the configured pinned root. It never accepts a
/// certificate merely because it was supplied by the TLS peer.
/// </summary>
public static class AuditSecurityClientCertificateValidator
{
    private const string ClientAuthenticationOid = "1.3.6.1.5.5.7.3.2";

    public static bool ValidateClientCertificate(
        X509Certificate2? certificate,
        X509Chain? suppliedChain,
        SslPolicyErrors sslPolicyErrors,
        string? expectedLeafThumbprint,
        string? expectedRootThumbprint)
    {
        if (sslPolicyErrors != SslPolicyErrors.None || certificate is null)
            return false;

        if (!HasThumbprint(certificate, expectedLeafThumbprint)
            || !HasClientAuthenticationUsage(certificate)
            || !IsWithinValidity(certificate))
            return false;

        using var chain = new X509Chain();
        chain.ChainPolicy.RevocationMode = X509RevocationMode.NoCheck;
        chain.ChainPolicy.VerificationFlags = X509VerificationFlags.NoFlag;
        chain.ChainPolicy.ApplicationPolicy.Add(new Oid(ClientAuthenticationOid));
        if (!chain.Build(certificate))
            return false;

        return HasPinnedRoot(chain, expectedRootThumbprint);
    }

    public static bool ValidateServerCertificate(
        X509Certificate? certificate,
        X509Chain? chain,
        SslPolicyErrors sslPolicyErrors,
        string? expectedRootThumbprint)
    {
        if (sslPolicyErrors != SslPolicyErrors.None
            || certificate is null
            || chain is null
            || chain.ChainElements.Count < 2)
            return false;

        return HasThumbprint(
            chain.ChainElements[chain.ChainElements.Count - 1].Certificate,
            expectedRootThumbprint);
    }

    public static X509Certificate2 LoadPinnedClientCertificate(
        string thumbprint,
        string rootThumbprint)
    {
        var normalized = NormalizeThumbprint(thumbprint);
        if (string.IsNullOrWhiteSpace(normalized)
            || string.IsNullOrWhiteSpace(NormalizeThumbprint(rootThumbprint)))
            throw new InvalidOperationException(
                "AuditSecurity machine-to-machine certificate pins are not configured.");

        using var store = new X509Store(StoreName.My, StoreLocation.LocalMachine);
        store.Open(OpenFlags.ReadOnly | OpenFlags.OpenExistingOnly);
        var matches = store.Certificates.Find(
            X509FindType.FindByThumbprint, normalized, validOnly: false);
        if (matches.Count != 1)
            throw new InvalidOperationException(
                "The pinned AuditSecurity client certificate is missing or ambiguous.");

        var certificate = matches[0];
        if (!certificate.HasPrivateKey
            || !HasClientAuthenticationUsage(certificate)
            || !IsWithinValidity(certificate)
            || !ValidateClientCertificate(
                certificate, null, SslPolicyErrors.None, normalized, rootThumbprint))
            throw new InvalidOperationException(
                "The pinned AuditSecurity client certificate failed private-key, EKU, validity or chain validation.");

        return certificate;
    }

    public static bool HasValidThumbprint(string? thumbprint) =>
        NormalizeThumbprint(thumbprint) is not null;

    public static bool HasThumbprint(X509Certificate2 certificate, string? expectedThumbprint)
    {
        ArgumentNullException.ThrowIfNull(certificate);
        var expected = NormalizeThumbprint(expectedThumbprint);
        var actual = NormalizeThumbprint(certificate.Thumbprint);
        if (expected is null || actual is null)
            return false;

        try
        {
            var expectedBytes = Convert.FromHexString(expected);
            var actualBytes = Convert.FromHexString(actual);
            return expectedBytes.Length == actualBytes.Length
                && CryptographicOperations.FixedTimeEquals(expectedBytes, actualBytes);
        }
        catch (FormatException)
        {
            return false;
        }
    }

    private static bool HasPinnedRoot(X509Chain chain, string? expectedRootThumbprint)
    {
        if (chain.ChainElements.Count < 2)
            return false;
        return HasThumbprint(
            chain.ChainElements[chain.ChainElements.Count - 1].Certificate,
            expectedRootThumbprint);
    }

    private static bool HasClientAuthenticationUsage(X509Certificate2 certificate)
    {
        var enhancedKeyUsage = certificate.Extensions
            .OfType<X509EnhancedKeyUsageExtension>()
            .SingleOrDefault();
        if (enhancedKeyUsage is null
            || !enhancedKeyUsage.EnhancedKeyUsages
                .Cast<Oid>()
                .Any(oid => string.Equals(oid.Value, ClientAuthenticationOid, StringComparison.Ordinal)))
            return false;

        var keyUsage = certificate.Extensions
            .OfType<X509KeyUsageExtension>()
            .SingleOrDefault();
        return keyUsage is not null
            && (keyUsage.KeyUsages & X509KeyUsageFlags.DigitalSignature) != 0;
    }

    private static bool IsWithinValidity(X509Certificate2 certificate)
    {
        var now = DateTime.UtcNow;
        return certificate.NotBefore.ToUniversalTime() <= now
            && certificate.NotAfter.ToUniversalTime() > now;
    }

    private static string? NormalizeThumbprint(string? thumbprint)
    {
        if (string.IsNullOrWhiteSpace(thumbprint))
            return null;
        var normalized = thumbprint.Replace(" ", string.Empty, StringComparison.Ordinal)
            .ToUpperInvariant();
        if (normalized.Length != 40 || normalized.Any(character =>
            !(character is >= '0' and <= '9' or >= 'A' and <= 'F')))
            return null;
        return normalized;
    }
}
