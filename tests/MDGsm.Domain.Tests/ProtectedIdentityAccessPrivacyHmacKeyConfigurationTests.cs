using System.Security.Cryptography;
using System.Text;
using MDGsm.Infrastructure.IdentityAccess;
using Microsoft.Extensions.Configuration;
using Xunit;

namespace MDGsm.Domain.Tests;

public sealed class ProtectedIdentityAccessPrivacyHmacKeyConfigurationTests
{
    [Fact]
    public void Protected_privacy_hmac_key_is_loaded_from_machine_dpapi_file()
    {
        if (!OperatingSystem.IsWindows()) return;

        var path = Path.Combine(
            Path.GetTempPath(), "mdgsm-identityaccess-hmac-" + Guid.NewGuid().ToString("N") + ".dpapi");
        var key = Enumerable.Range(1, 32).Select(value => (byte)value).ToArray();
        var encoded = Convert.ToBase64String(key);
        var plaintext = Encoding.UTF8.GetBytes(encoded);
        var protectedBytes = ProtectedData.Protect(
            plaintext, optionalEntropy: null, DataProtectionScope.LocalMachine);
        try
        {
            File.WriteAllBytes(path, protectedBytes);
            var configuration = new ConfigurationBuilder()
                .AddInMemoryCollection(new Dictionary<string, string?>
                {
                    [HmacPrivacyDigest.ConfigurationKey] = Convert.ToBase64String(new byte[32])
                })
                .AddProtectedIdentityAccessPrivacyHmacKey(path)
                .Build();

            Assert.Equal(encoded,
                configuration[HmacPrivacyDigest.ConfigurationKey]);
            Assert.Equal(32,
                new HmacPrivacyDigest(configuration).ComputeSha256("login-source-proof").Length);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(key);
            CryptographicOperations.ZeroMemory(plaintext);
            CryptographicOperations.ZeroMemory(protectedBytes);
            File.Delete(path);
        }
    }

    [Fact]
    public void Protected_privacy_hmac_provider_rejects_a_key_shorter_than_256_bits()
    {
        if (!OperatingSystem.IsWindows()) return;

        var path = Path.Combine(
            Path.GetTempPath(), "mdgsm-identityaccess-hmac-" + Guid.NewGuid().ToString("N") + ".dpapi");
        var plaintext = Encoding.UTF8.GetBytes(Convert.ToBase64String(new byte[31]));
        var protectedBytes = ProtectedData.Protect(
            plaintext, optionalEntropy: null, DataProtectionScope.LocalMachine);
        try
        {
            File.WriteAllBytes(path, protectedBytes);
            Assert.Throws<InvalidOperationException>(() =>
                new ConfigurationBuilder()
                    .AddProtectedIdentityAccessPrivacyHmacKey(path)
                    .Build());
        }
        finally
        {
            CryptographicOperations.ZeroMemory(plaintext);
            CryptographicOperations.ZeroMemory(protectedBytes);
            File.Delete(path);
        }
    }

    [Fact]
    public void Protected_privacy_hmac_provider_rejects_noncanonical_base64()
    {
        if (!OperatingSystem.IsWindows()) return;

        var path = Path.Combine(
            Path.GetTempPath(), "mdgsm-identityaccess-hmac-" + Guid.NewGuid().ToString("N") + ".dpapi");
        var plaintext = Encoding.UTF8.GetBytes("not-a-base64-key");
        var protectedBytes = ProtectedData.Protect(
            plaintext, optionalEntropy: null, DataProtectionScope.LocalMachine);
        try
        {
            File.WriteAllBytes(path, protectedBytes);
            Assert.Throws<InvalidOperationException>(() =>
                new ConfigurationBuilder()
                    .AddProtectedIdentityAccessPrivacyHmacKey(path)
                    .Build());
        }
        finally
        {
            CryptographicOperations.ZeroMemory(plaintext);
            CryptographicOperations.ZeroMemory(protectedBytes);
            File.Delete(path);
        }
    }

    [Fact]
    public void Protected_privacy_hmac_provider_fails_when_the_secret_file_is_missing()
    {
        if (!OperatingSystem.IsWindows()) return;

        var path = Path.Combine(
            Path.GetTempPath(), "mdgsm-identityaccess-hmac-missing-" + Guid.NewGuid().ToString("N") + ".dpapi");
        Assert.Throws<InvalidOperationException>(() =>
            new ConfigurationBuilder()
                .AddProtectedIdentityAccessPrivacyHmacKey(path)
                .Build());
    }
}
