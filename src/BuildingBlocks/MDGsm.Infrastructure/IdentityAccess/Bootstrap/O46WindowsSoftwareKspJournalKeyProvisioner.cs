using System.Runtime.Versioning;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;

namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

public sealed record O46SoftwareKspJournalKeyNames(
    Guid InstallationId, string SigningKeyName, string WrappingKeyName);

/// <summary>
/// Fresh-install-only, installation-scoped Windows Software KSP Journal key
/// provisioning. Keys are machine-scoped, non-exportable and access-controlled
/// to SYSTEM plus the exact product Service SID. This profile is not hardware
/// backed and makes no TPM anti-rollback claim. Repair/Runtime only validate
/// existing keys; missing or partial state is never recreated.
/// </summary>
[SupportedOSPlatform("windows")]
public static class O46WindowsSoftwareKspJournalKeyProvisioner
{
    public const string ProviderName = "Microsoft Software Key Storage Provider";
    internal static SecurityIdentifier ExpectedOwnerSid => SystemSid;
    private const int MinimumRsaKeyBits = 2048;
    private const int EcdsaKeyBits = 256;
    private const int DescriptorReadFlags = 0x45;
    private const int DescriptorWriteFlags = 0x07;
    private const int GenericAll = unchecked((int)0x10000000);
    private static readonly SecurityIdentifier SystemSid =
        new(WellKnownSidType.LocalSystemSid, null);

    public static O46SoftwareKspJournalKeyNames ProvisionNewForService(
        Guid installationId, string serviceName = "MDGsmApi")
    {
        EnsureWindows();
        if (!string.Equals(serviceName, "MDGsmApi", StringComparison.Ordinal))
            throw new InvalidOperationException("O-46 Software KSP provisioning is restricted to the approved MDGsmApi service.");

        var sid = new NTAccount("NT SERVICE", serviceName)
            .Translate(typeof(SecurityIdentifier)) as SecurityIdentifier
            ?? throw new InvalidOperationException("The MDGsmApi Service SID could not be resolved.");
        return ProvisionNew(installationId, sid);
    }

    /// <summary>Creates keys only for a new independent installation.</summary>
    public static O46SoftwareKspJournalKeyNames ProvisionNew(
        Guid installationId, SecurityIdentifier serviceSid)
    {
        EnsureWindows();
        using var provisioningIdentity = WindowsIdentity.GetCurrent(TokenAccessLevels.Query);
        if (!provisioningIdentity.IsSystem)
            throw new UnauthorizedAccessException(
                "O-46 Software KSP machine keys may be provisioned only by the LocalSystem Setup context.");

        var names = GetNames(installationId);
        ValidateServiceSid(serviceSid);
        var expectedOwnerSid = SystemSid;

        var signExists = CngKey.Exists(names.SigningKeyName,
            CngProvider.MicrosoftSoftwareKeyStorageProvider, CngKeyOpenOptions.MachineKey);
        var wrapExists = CngKey.Exists(names.WrappingKeyName,
            CngProvider.MicrosoftSoftwareKeyStorageProvider, CngKeyOpenOptions.MachineKey);
        // Reconcile any previously-created key before creating its missing pair.
        // This permits an exact Setup retry after interruption without replacing
        // either private key or accepting a key outside the fixed contract.
        if (signExists && wrapExists)
            return ValidateExisting(installationId, serviceSid);

        using var existingSigning = signExists
            ? CngKey.Open(names.SigningKeyName,
                CngProvider.MicrosoftSoftwareKeyStorageProvider,
                CngKeyOpenOptions.MachineKey | CngKeyOpenOptions.Silent)
            : null;
        using var existingWrapping = wrapExists
            ? CngKey.Open(names.WrappingKeyName,
                CngProvider.MicrosoftSoftwareKeyStorageProvider,
                CngKeyOpenOptions.MachineKey | CngKeyOpenOptions.Silent)
            : null;

        if (existingSigning is not null)
        {
            ValidateKey(existingSigning, names.SigningKeyName, CngAlgorithmGroup.ECDsa,
                EcdsaKeyBits, CngKeyUsages.Signing, serviceSid, expectedOwnerSid);
        }
        if (existingWrapping is not null)
        {
            ValidateKey(existingWrapping, names.WrappingKeyName, CngAlgorithmGroup.Rsa,
                MinimumRsaKeyBits, CngKeyUsages.Decryption, serviceSid, expectedOwnerSid);
        }

        // The key owner remains SYSTEM even though the API service runs as LocalService.
        var descriptor = CreateSecurityDescriptor(serviceSid, expectedOwnerSid);
        try
        {
            if (!signExists)
            {
                using (CngKey.Create(CngAlgorithm.ECDsaP256, names.SigningKeyName,
                    CreateParameters(descriptor, CngKeyUsages.Signing))) { }
            }

            if (!wrapExists)
            {
                using (CngKey.Create(CngAlgorithm.Rsa, names.WrappingKeyName,
                    CreateParameters(descriptor, CngKeyUsages.Decryption, MinimumRsaKeyBits))) { }
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(descriptor);
        }

        return ValidateExisting(installationId, serviceSid);
    }

    /// <summary>Repair/Runtime validation; never creates or rotates keys.</summary>
    public static O46SoftwareKspJournalKeyNames ValidateExisting(
        Guid installationId, SecurityIdentifier serviceSid)
    {
        EnsureWindows();
        var names = GetNames(installationId);
        ValidateServiceSid(serviceSid);

        var signExists = CngKey.Exists(names.SigningKeyName,
            CngProvider.MicrosoftSoftwareKeyStorageProvider, CngKeyOpenOptions.MachineKey);
        var wrapExists = CngKey.Exists(names.WrappingKeyName,
            CngProvider.MicrosoftSoftwareKeyStorageProvider, CngKeyOpenOptions.MachineKey);
        if (!signExists || !wrapExists)
            throw new InvalidDataException("The O-46 Software KSP key pair is missing or partial; automatic recreation is forbidden.");

        using var signing = CngKey.Open(names.SigningKeyName,
            CngProvider.MicrosoftSoftwareKeyStorageProvider,
            CngKeyOpenOptions.MachineKey | CngKeyOpenOptions.Silent);
        using var wrapping = CngKey.Open(names.WrappingKeyName,
            CngProvider.MicrosoftSoftwareKeyStorageProvider,
            CngKeyOpenOptions.MachineKey | CngKeyOpenOptions.Silent);

        // Validate the immutable SYSTEM owner, not the caller's token owner.
        // This allows the approved LocalService API process to validate keys provisioned by SYSTEM.
        var expectedOwnerSid = SystemSid;

        ValidateKey(signing, names.SigningKeyName, CngAlgorithmGroup.ECDsa,
            EcdsaKeyBits, CngKeyUsages.Signing, serviceSid, expectedOwnerSid);
        ValidateKey(wrapping, names.WrappingKeyName, CngAlgorithmGroup.Rsa,
            MinimumRsaKeyBits, CngKeyUsages.Decryption, serviceSid, expectedOwnerSid);
        return names;
    }

    public static O46SoftwareKspJournalKeyNames GetNames(Guid installationId)
    {
        EnsureWindows();
        if (installationId == Guid.Empty)
            throw new ArgumentException("The O-46 InstallationId is required.", nameof(installationId));
        var token = installationId.ToString("N");
        return new O46SoftwareKspJournalKeyNames(installationId,
            "MDGsm.O46." + token + ".SoftwareKsp.Journal.Sign.v1",
            "MDGsm.O46." + token + ".SoftwareKsp.Journal.Wrap.v1");
    }

    private static CngKeyCreationParameters CreateParameters(
        byte[] descriptor, CngKeyUsages usage, int? keySizeBits = null)
    {
        var parameters = new CngKeyCreationParameters
        {
            Provider = CngProvider.MicrosoftSoftwareKeyStorageProvider,
            KeyCreationOptions = CngKeyCreationOptions.MachineKey,
            ExportPolicy = CngExportPolicies.None,
            KeyUsage = usage
        };
        if (keySizeBits is int keySize)
        {
            if (keySize < MinimumRsaKeyBits || keySize > 16384)
                throw new ArgumentOutOfRangeException(nameof(keySizeBits));

            // NCRYPT_LENGTH_PROPERTY is a DWORD in bits. Supplying it as a
            // creation parameter makes the KSP use the requested RSA size
            // before the persisted key is finalized.
            parameters.Parameters.Add(new CngProperty(
                "Length", BitConverter.GetBytes(keySize), CngPropertyOptions.None));
        }

        parameters.Parameters.Add(new CngProperty(
            "Security Descr", descriptor, (CngPropertyOptions)DescriptorWriteFlags));
        return parameters;
    }

    private static byte[] CreateSecurityDescriptor(
        SecurityIdentifier serviceSid, SecurityIdentifier expectedOwnerSid)
    {
        var acl = new RawAcl(RawAcl.AclRevision, 2);
        acl.InsertAce(0, new CommonAce(AceFlags.None, AceQualifier.AccessAllowed,
            GenericAll, SystemSid, false, null));
        acl.InsertAce(1, new CommonAce(AceFlags.None, AceQualifier.AccessAllowed,
            GenericAll, serviceSid, false, null));
        var descriptor = new RawSecurityDescriptor(
            ControlFlags.DiscretionaryAclPresent | ControlFlags.DiscretionaryAclProtected,
            expectedOwnerSid, expectedOwnerSid, null, acl);
        var bytes = new byte[descriptor.BinaryLength];
        descriptor.GetBinaryForm(bytes, 0);
        return bytes;
    }

    private static void ValidateKey(CngKey key, string name, CngAlgorithmGroup group,
        int minimumBits, CngKeyUsages usage,
        SecurityIdentifier serviceSid, SecurityIdentifier expectedOwnerSid)
    {
        if (!string.Equals(key.KeyName, name, StringComparison.Ordinal) ||
            !string.Equals(key.Provider?.Provider, ProviderName, StringComparison.Ordinal) ||
            key.AlgorithmGroup != group || key.KeySize < minimumBits ||
            key.ExportPolicy != CngExportPolicies.None || key.KeyUsage != usage)
            throw new CryptographicException(
                "An O-46 Software KSP key differs from its fixed contract. " +
                $"NameMatch={string.Equals(key.KeyName, name, StringComparison.Ordinal)}; " +
                $"Provider='{key.Provider?.Provider ?? "<null>"}'; " +
                $"AlgorithmGroup='{key.AlgorithmGroup}'; KeySize={key.KeySize}; " +
                $"ExportPolicy='{key.ExportPolicy}'; KeyUsage='{key.KeyUsage}'.");

        var descriptor = key.GetProperty("Security Descr",
            (CngPropertyOptions)DescriptorReadFlags).GetValue()
            ?? throw new CryptographicException("The O-46 Software KSP key returned no security descriptor.");
        try
        {
            O46WindowsCngJournalProtector.ValidateServiceOnlyKeySecurityDescriptor(
                descriptor, serviceSid, expectedOwnerSid);
        }
        finally { CryptographicOperations.ZeroMemory(descriptor); }
    }

    private static void ValidateServiceSid(SecurityIdentifier serviceSid)
    {
        ArgumentNullException.ThrowIfNull(serviceSid);
        if (!serviceSid.Value.StartsWith("S-1-5-80-", StringComparison.Ordinal))
            throw new ArgumentException("O-46 key access must be bound to the product Windows Service SID.", nameof(serviceSid));
    }

    private static void EnsureWindows()
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("O-46 Software KSP provisioning requires Windows CNG.");
    }
}
