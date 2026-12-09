using System.Runtime.Versioning;
using System.Security.Cryptography;
using System.Security.Principal;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

[SupportedOSPlatform("windows")]
public sealed class O46WindowsSoftwareKspJournalKeyProvisionerTests
{
    private static readonly SecurityIdentifier ServiceSid = new("S-1-5-80-11-22-33-44-55");

    [Fact]
    public void Fresh_install_creates_installation_scoped_non_exportable_machine_keys()
    {
        if (!OperatingSystem.IsWindows() || !WindowsIdentity.GetCurrent().IsSystem) return;
        var installationId = Guid.CreateVersion7();
        var names = O46WindowsSoftwareKspJournalKeyProvisioner.GetNames(installationId);
        try
        {
            Assert.Equal(names, O46WindowsSoftwareKspJournalKeyProvisioner.ProvisionNew(installationId, ServiceSid));
            Assert.Equal(names, O46WindowsSoftwareKspJournalKeyProvisioner.ValidateExisting(installationId, ServiceSid));

            using var signing = CngKey.Open(names.SigningKeyName, CngProvider.MicrosoftSoftwareKeyStorageProvider,
                CngKeyOpenOptions.MachineKey | CngKeyOpenOptions.Silent);
            using var wrapping = CngKey.Open(names.WrappingKeyName, CngProvider.MicrosoftSoftwareKeyStorageProvider,
                CngKeyOpenOptions.MachineKey | CngKeyOpenOptions.Silent);
            Assert.Equal("Microsoft Software Key Storage Provider", signing.Provider?.Provider);
            Assert.Equal("Microsoft Software Key Storage Provider", wrapping.Provider?.Provider);
            Assert.Equal(CngExportPolicies.None, signing.ExportPolicy);
            Assert.Equal(CngExportPolicies.None, wrapping.ExportPolicy);
            Assert.Equal(CngKeyUsages.Signing, signing.KeyUsage);
            Assert.Equal(CngKeyUsages.Decryption, wrapping.KeyUsage);
            AssertExportDenied(signing, CngKeyBlobFormat.EccPrivateBlob);
            AssertExportDenied(wrapping, CngKeyBlobFormat.GenericPrivateBlob);

            using (var journalProtector =
                O46WindowsCngJournalProtector.OpenExistingSoftwareKspMachineKeys(
                    ServiceSid, installationId))
            {
                var journalPlaintext = "installation-scoped O-46 Journal payload"u8.ToArray();
                var associatedData = "O46:test:installation-binding"u8.ToArray();
                var envelope = journalProtector.Protect(journalPlaintext, associatedData);
                try
                {
                    var recovered = journalProtector.Unprotect(envelope, associatedData);
                    try
                    {
                        Assert.True(CryptographicOperations.FixedTimeEquals(
                            journalPlaintext, recovered));
                    }
                    finally
                    {
                        CryptographicOperations.ZeroMemory(recovered);
                    }
                }
                finally
                {
                    CryptographicOperations.ZeroMemory(journalPlaintext);
                    CryptographicOperations.ZeroMemory(associatedData);
                    CryptographicOperations.ZeroMemory(envelope);
                }
            }

            using var signer = new ECDsaCng(signing);
            var payload = "O-46 Software KSP sign/verify test"u8.ToArray();
            var signature = signer.SignData(payload, HashAlgorithmName.SHA256);
            try { Assert.True(signer.VerifyData(payload, signature, HashAlgorithmName.SHA256)); }
            finally
            {
                CryptographicOperations.ZeroMemory(payload);
                CryptographicOperations.ZeroMemory(signature);
            }

            using var rsa = new RSACng(wrapping);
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
        finally
        {
            DeleteIfPresent(names.SigningKeyName);
            DeleteIfPresent(names.WrappingKeyName);
        }
    }

    [Fact]
    public void Repair_validation_preserves_existing_keys_and_reprovisioning_is_rejected()
    {
        if (!OperatingSystem.IsWindows() || !WindowsIdentity.GetCurrent().IsSystem) return;
        var installationId = Guid.CreateVersion7();
        var names = O46WindowsSoftwareKspJournalKeyProvisioner.ProvisionNew(installationId, ServiceSid);
        try
        {
            Assert.Throws<IOException>(() =>
                O46WindowsSoftwareKspJournalKeyProvisioner.ProvisionNew(installationId, ServiceSid));
            Assert.Equal(names, O46WindowsSoftwareKspJournalKeyProvisioner.ValidateExisting(installationId, ServiceSid));
        }
        finally
        {
            DeleteIfPresent(names.SigningKeyName);
            DeleteIfPresent(names.WrappingKeyName);
        }
    }

    [Fact]
    public void Different_installations_receive_different_key_names()
    {
        if (!OperatingSystem.IsWindows() || !WindowsIdentity.GetCurrent().IsSystem) return;
        var first = O46WindowsSoftwareKspJournalKeyProvisioner.GetNames(Guid.CreateVersion7());
        var second = O46WindowsSoftwareKspJournalKeyProvisioner.GetNames(Guid.CreateVersion7());
        Assert.NotEqual(first.SigningKeyName, second.SigningKeyName);
        Assert.NotEqual(first.WrappingKeyName, second.WrappingKeyName);
    }

    private static void AssertExportDenied(CngKey key, CngKeyBlobFormat format)
    {
        byte[]? material = null;
        try { material = key.Export(format); }
        catch (CryptographicException) { return; }
        finally { if (material is not null) CryptographicOperations.ZeroMemory(material); }
        throw new CryptographicException("The Software KSP unexpectedly exported private key material.");
    }

    private static void DeleteIfPresent(string name)
    {
        if (!CngKey.Exists(name, CngProvider.MicrosoftSoftwareKeyStorageProvider, CngKeyOpenOptions.MachineKey))
            return;
        using var key = CngKey.Open(name, CngProvider.MicrosoftSoftwareKeyStorageProvider,
            CngKeyOpenOptions.MachineKey | CngKeyOpenOptions.Silent);
        key.Delete();
    }
}
