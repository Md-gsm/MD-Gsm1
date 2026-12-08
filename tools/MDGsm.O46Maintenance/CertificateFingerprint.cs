using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;

namespace MDGsm.O46Maintenance;

internal static class CertificateFingerprint
{
    internal static string Sha256(X509Certificate2 certificate) =>
        Convert.ToHexString(SHA256.HashData(certificate.RawData)).ToLowerInvariant();
}
