using System.Net.Security;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;

namespace MDGsm.Api.AuditSecurity;

/// <summary>
/// Validates the AuditSecurity machine certificate using SHA-256 fingerprints of the complete
/// DER certificate bytes, Client Authentication EKU, DigitalSignature usage, validity and a
/// locally trusted chain. The existing API server-root thumbprint remains a separate legacy
/// Network configuration value and is validated separately.
/// </summary>
public static class AuditSecurityClientCertificateValidator
{
    private const string ClientAuthenticationOid = "1.3.6.1.5.5.7.3.2";

    public static bool ValidateClientCertificate(
        X509Certificate2? certificate,
        X509Chain? suppliedChain,
        SslPolicyErrors sslPolicyErrors,
        string? expectedLeafSha256Fingerprint,
        string? expectedRootSha256Fingerprint)
    {
        if (sslPolicyErrors != SslPolicyErrors.None || certificate is null)
            return false;

        if (!HasSha256Fingerprint(certificate, expectedLeafSha256Fingerprint)
            || !HasClientAuthenticationUsage(certificate)
            || !IsWithinValidity(certificate))
            return false;

        X509Chain? ownedChain = null;
        try
        {
            var chain = suppliedChain;
            if (chain is null)
            {
                ownedChain = new X509Chain();
                ownedChain.ChainPolicy.RevocationMode = X509RevocationMode.NoCheck;
                ownedChain.ChainPolicy.VerificationFlags = X509VerificationFlags.NoFlag;
                ownedChain.ChainPolicy.ApplicationPolicy.Add(new Oid(ClientAuthenticationOid));
                if (!ownedChain.Build(certificate))
                    return false;
                chain = ownedChain;
            }

            if (chain.ChainElements.Count < 2
                || chain.ChainStatus.Any(status => status.Status != X509ChainStatusFlags.NoError)
                || !HasSha256Fingerprint(chain.ChainElements[0].Certificate, expectedLeafSha256Fingerprint))
                return false;

            return HasPinnedRootSha256(chain, expectedRootSha256Fingerprint);
        }
        finally
        {
            ownedChain?.Dispose();
        }
    }

    /// <summary>
    /// Validates the existing API server-root pin. The Network configuration contract currently
    /// stores X509Certificate2.Thumbprint (SHA-1); this is intentionally separate from the new
    /// SHA-256 mTLS certificate fingerprints above.
    /// </summary>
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
        string leafSha256Fingerprint,
        string rootSha256Fingerprint)
    {
        var normalizedLeaf = NormalizeSha256Fingerprint(leafSha256Fingerprint);
        var normalizedRoot = NormalizeSha256Fingerprint(rootSha256Fingerprint);
        if (normalizedLeaf is null || normalizedRoot is null)
            throw new InvalidOperationException(
                "AuditSecurity machine-to-machine SHA-256 certificate fingerprints are not configured.");

        using var store = new X509Store(StoreName.My, StoreLocation.LocalMachine);
        store.Open(OpenFlags.ReadOnly | OpenFlags.OpenExistingOnly);
        var certificates = store.Certificates;
        var matches = certificates
            .Cast<X509Certificate2>()
            .Where(certificate => HasSha256Fingerprint(certificate, normalizedLeaf))
            .ToArray();

        if (matches.Length != 1)
        {
            foreach (var certificate in certificates)
                certificate.Dispose();
            throw new InvalidOperationException(
                "The SHA-256-pinned AuditSecurity client certificate is missing or ambiguous.");
        }

        var selected = matches[0];
        foreach (var certificate in certificates)
        {
            if (!ReferenceEquals(certificate, selected))
                certificate.Dispose();
        }

        if (!selected.HasPrivateKey
            || !HasClientAuthenticationUsage(selected)
            || !IsWithinValidity(selected)
            || !ValidateClientCertificate(
                selected, null, SslPolicyErrors.None, normalizedLeaf, normalizedRoot))
        {
            selected.Dispose();
            throw new InvalidOperationException(
                "The pinned AuditSecurity client certificate failed private-key, EKU, validity or chain validation.");
        }

        return selected;
    }

    public static bool HasValidThumbprint(string? thumbprint) =>
        NormalizeThumbprint(thumbprint) is not null;

    public static bool HasValidSha256Fingerprint(string? fingerprint) =>
        NormalizeSha256Fingerprint(fingerprint) is not null;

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

    public static bool HasSha256Fingerprint(
        X509Certificate2 certificate,
        string? expectedFingerprint)
    {
        ArgumentNullException.ThrowIfNull(certificate);
        var expected = NormalizeSha256Fingerprint(expectedFingerprint);
        if (expected is null)
            return false;

        try
        {
            var expectedBytes = Convert.FromHexString(expected);
            var actualBytes = SHA256.HashData(certificate.RawData);
            return expectedBytes.Length == actualBytes.Length
                && CryptographicOperations.FixedTimeEquals(expectedBytes, actualBytes);
        }
        catch (FormatException)
        {
            return false;
        }
    }

    private static bool HasPinnedRootSha256(X509Chain chain, string? expectedRootSha256Fingerprint)
    {
        if (chain.ChainElements.Count < 2)
            return false;
        return HasSha256Fingerprint(
            chain.ChainElements[chain.ChainElements.Count - 1].Certificate,
            expectedRootSha256Fingerprint);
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

    private static string? NormalizeSha256Fingerprint(string? fingerprint)
    {
        if (string.IsNullOrWhiteSpace(fingerprint))
            return null;
        var normalized = fingerprint.Replace(" ", string.Empty, StringComparison.Ordinal)
            .ToUpperInvariant();
        if (normalized.Length != 64 || normalized.Any(character =>
            !(character is >= '0' and <= '9' or >= 'A' and <= 'F')))
            return null;
        return normalized;
    }
}
