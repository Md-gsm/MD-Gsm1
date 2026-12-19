using System.Security.Cryptography;
using System.Text;
using Microsoft.Extensions.Configuration;

namespace MDGsm.Infrastructure.IdentityAccess;

/// <summary>
/// Loads the independent IdentityAccess privacy HMAC key from a machine-protected
/// file. The file ACL must grant read access only to SYSTEM, Administrators and
/// the exact MDGsmApi service SID. DPAPI LocalMachine is not an ACL substitute.
/// </summary>
public static class ProtectedIdentityAccessPrivacyHmacKeyConfiguration
{
    public const string ProtectedFileConfigurationKey =
        "IdentityAccess:ProtectedPrivacyHmacKeyFile";

    public static IConfigurationBuilder AddProtectedIdentityAccessPrivacyHmacKey(
        this IConfigurationBuilder builder,
        string protectedFilePath)
    {
        ArgumentNullException.ThrowIfNull(builder);
        ArgumentException.ThrowIfNullOrWhiteSpace(protectedFilePath);

        builder.Add(new ProtectedIdentityAccessPrivacyHmacKeySource(
            Path.GetFullPath(protectedFilePath)));
        return builder;
    }

    private sealed class ProtectedIdentityAccessPrivacyHmacKeySource(string path)
        : IConfigurationSource
    {
        public IConfigurationProvider Build(IConfigurationBuilder builder) =>
            new ProtectedIdentityAccessPrivacyHmacKeyProvider(path);
    }

    private sealed class ProtectedIdentityAccessPrivacyHmacKeyProvider(string path)
        : ConfigurationProvider
    {
        public override void Load()
        {
            if (!OperatingSystem.IsWindows())
                throw new PlatformNotSupportedException(
                    "The protected IdentityAccess privacy HMAC key file is Windows-only.");

            if (!File.Exists(path))
                throw new InvalidOperationException(
                    "The protected IdentityAccess privacy HMAC key file is missing. Run the central-server provisioning repair.");

            byte[]? ciphertext = null;
            byte[]? plaintext = null;
            byte[]? key = null;
            try
            {
                ciphertext = File.ReadAllBytes(path);
                if (ciphertext.Length is < 32 or > 4096)
                    throw new InvalidOperationException(
                        "The protected IdentityAccess privacy HMAC key file has an invalid size.");

                plaintext = ProtectedData.Unprotect(
                    ciphertext, optionalEntropy: null, DataProtectionScope.LocalMachine);

                var encoded = new UTF8Encoding(false, true).GetString(plaintext);
                key = Convert.FromBase64String(encoded);
                if (key.Length != 32 || !string.Equals(
                        Convert.ToBase64String(key), encoded, StringComparison.Ordinal))
                {
                    throw new InvalidOperationException(
                        "The protected IdentityAccess privacy HMAC key must be canonical Base64 for exactly 32 random bytes.");
                }

                // HmacPrivacyDigest validates the same 32-byte minimum. The
                // configuration value is needed by the lazy singleton, so only
                // the Base64 representation remains in managed configuration.
                Data[HmacPrivacyDigest.ConfigurationKey] = encoded;
            }
            catch (CryptographicException)
            {
                throw new InvalidOperationException(
                    "The protected IdentityAccess privacy HMAC key cannot be decrypted by this service machine.");
            }
            catch (FormatException)
            {
                throw new InvalidOperationException(
                    "The protected IdentityAccess privacy HMAC key has an invalid encoding.");
            }
            finally
            {
                if (ciphertext is not null)
                    CryptographicOperations.ZeroMemory(ciphertext);
                if (plaintext is not null)
                    CryptographicOperations.ZeroMemory(plaintext);
                if (key is not null)
                    CryptographicOperations.ZeroMemory(key);
            }
        }
    }
}
