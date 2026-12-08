using System.Buffers.Binary;
using System.Runtime.Versioning;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

[SupportedOSPlatform("windows")]
[Trait("Category", "O46PcpHardware")]
public sealed class O46WindowsPcpHardwareProbeTests
{
    [Fact]
    public void Pcp_persists_non_exportable_journal_keys_and_round_trips_protected_dacl()
    {
        Assert.True(OperatingSystem.IsWindows());
        using var identity = WindowsIdentity.GetCurrent();
        Assert.Equal("S-1-5-18", identity.User?.Value);

        var sidText = Environment.GetEnvironmentVariable("O46_PCP_PROBE_SERVICE_SID");
        Assert.False(string.IsNullOrWhiteSpace(sidText));
        var serviceSid = new SecurityIdentifier(sidText!);
        Assert.StartsWith("S-1-5-80-", serviceSid.Value);

        var id = Environment.GetEnvironmentVariable("O46_PCP_PROBE_ID");
        Assert.Matches("^[A-Za-z0-9-]{1,32}$", id ?? string.Empty);
        var signingName = "MDGsm.O46.PcpProbe." + id + ".Sign";
        var wrappingName = "MDGsm.O46.PcpProbe." + id + ".Wrap";
        var signingCreated = false;
        var wrappingCreated = false;

        try
        {
            using (Create(signingName, CngAlgorithm.ECDsaP256, CngKeyUsages.Signing, serviceSid)) { }
            signingCreated = true;
            using (Create(wrappingName, CngAlgorithm.Rsa, CngKeyUsages.Decryption, serviceSid)) { }
            wrappingCreated = true;

            using var signing = CngKey.Open(signingName, CngProvider.MicrosoftPlatformCryptoProvider,
                CngKeyOpenOptions.MachineKey | CngKeyOpenOptions.Silent);
            using var wrapping = CngKey.Open(wrappingName, CngProvider.MicrosoftPlatformCryptoProvider,
                CngKeyOpenOptions.MachineKey | CngKeyOpenOptions.Silent);

            VerifyKey(signing, signingName, CngAlgorithmGroup.ECDsa, 256, CngKeyUsages.Signing, serviceSid);
            VerifyKey(wrapping, wrappingName, CngAlgorithmGroup.Rsa, 2048, CngKeyUsages.Decryption, serviceSid);
            AssertExportDenied(signing, CngKeyBlobFormat.EccPrivateBlob);
            AssertExportDenied(wrapping, CngKeyBlobFormat.GenericPrivateBlob);

            using (var signer = new ECDsaCng(signing))
            {
                var data = "O-46 PCP disposable probe"u8.ToArray();
                var signature = signer.SignData(data, HashAlgorithmName.SHA256);
                try { Assert.True(signer.VerifyData(data, signature, HashAlgorithmName.SHA256)); }
                finally { CryptographicOperations.ZeroMemory(signature); }
            }

            using (var rsa = new RSACng(wrapping))
            {
                var secret = RandomNumberGenerator.GetBytes(32);
                var encrypted = rsa.Encrypt(secret, RSAEncryptionPadding.OaepSHA256);
                try
                {
                    var decrypted = rsa.Decrypt(encrypted, RSAEncryptionPadding.OaepSHA256);
                    try { Assert.True(CryptographicOperations.FixedTimeEquals(secret, decrypted)); }
                    finally { CryptographicOperations.ZeroMemory(decrypted); }
                }
                finally
                {
                    CryptographicOperations.ZeroMemory(secret);
                    CryptographicOperations.ZeroMemory(encrypted);
                }
            }

            Console.WriteLine("PCP probe passed for disposable machine keys under LocalSystem.");
        }
        finally
        {
            try { if (signingCreated) Delete(signingName); }
            finally { if (wrappingCreated) Delete(wrappingName); }
        }
    }

    private static CngKey Create(string name, CngAlgorithm algorithm, CngKeyUsages usage,
        SecurityIdentifier serviceSid)
    {
        var descriptor = CreateDescriptor(serviceSid);
        try
        {
            var parameters = new CngKeyCreationParameters
            {
                Provider = CngProvider.MicrosoftPlatformCryptoProvider,
                KeyCreationOptions = CngKeyCreationOptions.MachineKey,
                ExportPolicy = CngExportPolicies.None,
                KeyUsage = usage
            };
            parameters.Parameters.Add(new CngProperty("Security Descr", descriptor, (CngPropertyOptions)0x07));
            return CngKey.Create(algorithm, name, parameters);
        }
        finally { CryptographicOperations.ZeroMemory(descriptor); }
    }

    private static void VerifyKey(CngKey key, string name, CngAlgorithmGroup group, int bits,
        CngKeyUsages usage, SecurityIdentifier serviceSid)
    {
        Assert.Equal(name, key.KeyName);
        Assert.Equal("Microsoft Platform Crypto Provider", key.Provider?.Provider);
        Assert.Equal(group, key.AlgorithmGroup);
        Assert.True(key.KeySize >= bits);
        Assert.Equal(CngExportPolicies.None, key.ExportPolicy);
        Assert.Equal(usage, key.KeyUsage);

        var support = key.GetProperty("Security Descr Support", CngPropertyOptions.None).GetValue();
        Assert.NotNull(support);
        try
        {
            Assert.Equal(sizeof(uint), support!.Length);
            Assert.NotEqual(0u, BinaryPrimitives.ReadUInt32LittleEndian(support));
        }
        finally { CryptographicOperations.ZeroMemory(support!); }

        var descriptor = key.GetProperty("Security Descr", (CngPropertyOptions)0x45).GetValue();
        Assert.NotNull(descriptor);
        try { O46WindowsCngJournalProtector.ValidateServiceOnlyKeySecurityDescriptor(descriptor!, serviceSid); }
        finally { CryptographicOperations.ZeroMemory(descriptor!); }
    }

    private static void AssertExportDenied(CngKey key, CngKeyBlobFormat format)
    {
        byte[]? material = null;
        try { material = key.Export(format); }
        catch (CryptographicException) { return; }
        finally { if (material is not null) CryptographicOperations.ZeroMemory(material); }
        throw new CryptographicException("PCP unexpectedly exported private key material.");
    }

    private static byte[] CreateDescriptor(SecurityIdentifier serviceSid)
    {
        var system = new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null);
        var acl = new RawAcl(RawAcl.AclRevision, 2);
        acl.InsertAce(0, new CommonAce(AceFlags.None, AceQualifier.AccessAllowed,
            unchecked((int)0x10000000), system, false, null));
        acl.InsertAce(1, new CommonAce(AceFlags.None, AceQualifier.AccessAllowed,
            unchecked((int)0x10000000), serviceSid, false, null));
        var descriptor = new RawSecurityDescriptor(
            ControlFlags.DiscretionaryAclPresent | ControlFlags.DiscretionaryAclProtected,
            system, system, null, acl);
        var bytes = new byte[descriptor.BinaryLength];
        descriptor.GetBinaryForm(bytes, 0);
        return bytes;
    }

    private static void Delete(string name)
    {
        using var key = CngKey.Open(name, CngProvider.MicrosoftPlatformCryptoProvider,
            CngKeyOpenOptions.MachineKey | CngKeyOpenOptions.Silent);
        key.Delete();
    }
}
