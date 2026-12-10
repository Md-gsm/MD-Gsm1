using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;
using Microsoft.Win32.SafeHandles;

namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

public sealed record O46PcpJournalKeyNames(
    Guid InstallationId,
    string SigningKeyName,
    string WrappingKeyName);

/// <summary>
/// Fresh-install-only, installation-scoped PCP/CNG key provisioner. Keys are
/// machine-scoped, non-exportable and access-controlled to SYSTEM plus the
/// exact MDGsmApi Service SID. It never exports or replaces private material.
/// </summary>
[SupportedOSPlatform("windows")]
public static class O46WindowsPcpJournalKeyProvisioner
{
    public const string ProviderName = "Microsoft Platform Crypto Provider";
    internal static SecurityIdentifier ExpectedOwnerSid => SystemSid;
    private const int MinimumRsaKeyBits = 2048;
    private const int EcdsaKeyBits = 256;
    private const int DescriptorReadFlags = 0x45;
    private const int DescriptorWriteFlags = 0x07;
    private const int GenericAll = unchecked((int)0x10000000);
    private static readonly SecurityIdentifier SystemSid =
        new(WellKnownSidType.LocalSystemSid, null);

    public static O46PcpJournalKeyNames GetNames(Guid installationId)
    {
        EnsureWindows();
        if (installationId == Guid.Empty)
            throw new ArgumentException("The O-46 InstallationId is required.", nameof(installationId));
        var token = installationId.ToString("N");
        return new O46PcpJournalKeyNames(
            installationId,
            "MDGsm.O46." + token + ".Pcp.Journal.Sign.v1",
            "MDGsm.O46." + token + ".Pcp.Journal.Wrap.v1");
    }

    public static O46PcpJournalKeyNames ProvisionNewForService(
        Guid installationId, string serviceName = "MDGsmApi")
    {
        EnsureWindows();
        if (!string.Equals(serviceName, "MDGsmApi", StringComparison.Ordinal))
            throw new InvalidOperationException("O-46 PCP provisioning is restricted to the approved MDGsmApi service.");

        var sid = new NTAccount("NT SERVICE", serviceName)
            .Translate(typeof(SecurityIdentifier)) as SecurityIdentifier
            ?? throw new InvalidOperationException("The MDGsmApi Service SID could not be resolved.");
        return ProvisionNew(installationId, sid);
    }

    public static O46PcpJournalKeyNames ProvisionNew(
        Guid installationId, SecurityIdentifier serviceSid)
    {
        EnsureWindows();
        using var identity = WindowsIdentity.GetCurrent(TokenAccessLevels.Query);
        if (!identity.IsSystem)
            throw new UnauthorizedAccessException("O-46 PCP machine keys may be provisioned only by the LocalSystem Setup context.");

        var names = GetNames(installationId);
        ValidateServiceSid(serviceSid);
        EnsureProviderDescriptorSupport();

        var signExists = CngKey.Exists(names.SigningKeyName,
            CngProvider.MicrosoftPlatformCryptoProvider, CngKeyOpenOptions.MachineKey);
        var wrapExists = CngKey.Exists(names.WrappingKeyName,
            CngProvider.MicrosoftPlatformCryptoProvider, CngKeyOpenOptions.MachineKey);

        if (signExists && wrapExists)
            return ValidateExisting(installationId, serviceSid);

        using var existingSigning = signExists
            ? CngKey.Open(names.SigningKeyName, CngProvider.MicrosoftPlatformCryptoProvider,
                CngKeyOpenOptions.MachineKey | CngKeyOpenOptions.Silent)
            : null;
        using var existingWrapping = wrapExists
            ? CngKey.Open(names.WrappingKeyName, CngProvider.MicrosoftPlatformCryptoProvider,
                CngKeyOpenOptions.MachineKey | CngKeyOpenOptions.Silent)
            : null;

        if (existingSigning is not null)
            ValidateKey(existingSigning, names.SigningKeyName, CngAlgorithmGroup.ECDsa,
                EcdsaKeyBits, CngKeyUsages.Signing, serviceSid);
        if (existingWrapping is not null)
            ValidateKey(existingWrapping, names.WrappingKeyName, CngAlgorithmGroup.Rsa,
                MinimumRsaKeyBits, CngKeyUsages.Decryption, serviceSid);

        var descriptor = CreateSecurityDescriptor(serviceSid);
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

    public static O46PcpJournalKeyNames ValidateExisting(
        Guid installationId, SecurityIdentifier serviceSid)
    {
        EnsureWindows();
        var names = GetNames(installationId);
        ValidateServiceSid(serviceSid);

        var signExists = CngKey.Exists(names.SigningKeyName,
            CngProvider.MicrosoftPlatformCryptoProvider, CngKeyOpenOptions.MachineKey);
        var wrapExists = CngKey.Exists(names.WrappingKeyName,
            CngProvider.MicrosoftPlatformCryptoProvider, CngKeyOpenOptions.MachineKey);
        if (!signExists || !wrapExists)
            throw new InvalidDataException("The O-46 PCP key pair is missing or partial; automatic recreation is forbidden.");

        using var signing = CngKey.Open(names.SigningKeyName,
            CngProvider.MicrosoftPlatformCryptoProvider,
            CngKeyOpenOptions.MachineKey | CngKeyOpenOptions.Silent);
        using var wrapping = CngKey.Open(names.WrappingKeyName,
            CngProvider.MicrosoftPlatformCryptoProvider,
            CngKeyOpenOptions.MachineKey | CngKeyOpenOptions.Silent);

        ValidateKey(signing, names.SigningKeyName, CngAlgorithmGroup.ECDsa,
            EcdsaKeyBits, CngKeyUsages.Signing, serviceSid);
        ValidateKey(wrapping, names.WrappingKeyName, CngAlgorithmGroup.Rsa,
            MinimumRsaKeyBits, CngKeyUsages.Decryption, serviceSid);
        return names;
    }

    private static CngKeyCreationParameters CreateParameters(
        byte[] descriptor, CngKeyUsages usage, int? keySizeBits = null)
    {
        var parameters = new CngKeyCreationParameters
        {
            Provider = CngProvider.MicrosoftPlatformCryptoProvider,
            KeyCreationOptions = CngKeyCreationOptions.MachineKey,
            ExportPolicy = CngExportPolicies.None,
            KeyUsage = usage
        };
        if (keySizeBits is int keySize)
        {
            if (keySize < MinimumRsaKeyBits || keySize > 16384)
                throw new ArgumentOutOfRangeException(nameof(keySizeBits));
            parameters.Parameters.Add(new CngProperty(
                "Length", BitConverter.GetBytes(keySize), CngPropertyOptions.None));
        }
        parameters.Parameters.Add(new CngProperty(
            "Security Descr", descriptor, (CngPropertyOptions)DescriptorWriteFlags));
        return parameters;
    }

    private static byte[] CreateSecurityDescriptor(SecurityIdentifier serviceSid)
    {
        var acl = new RawAcl(RawAcl.AclRevision, 2);
        acl.InsertAce(0, new CommonAce(AceFlags.None, AceQualifier.AccessAllowed,
            GenericAll, SystemSid, false, null));
        acl.InsertAce(1, new CommonAce(AceFlags.None, AceQualifier.AccessAllowed,
            GenericAll, serviceSid, false, null));
        var descriptor = new RawSecurityDescriptor(
            ControlFlags.DiscretionaryAclPresent | ControlFlags.DiscretionaryAclProtected,
            SystemSid, SystemSid, null, acl);
        var bytes = new byte[descriptor.BinaryLength];
        descriptor.GetBinaryForm(bytes, 0);
        return bytes;
    }

    private static void ValidateKey(
        CngKey key, string name, CngAlgorithmGroup group, int minimumBits,
        CngKeyUsages usage, SecurityIdentifier serviceSid)
    {
        if (!string.Equals(key.KeyName, name, StringComparison.Ordinal) ||
            !string.Equals(key.Provider?.Provider, ProviderName, StringComparison.Ordinal) ||
            key.AlgorithmGroup != group || key.KeySize < minimumBits ||
            key.ExportPolicy != CngExportPolicies.None || key.KeyUsage != usage)
            throw new CryptographicException(
                "An O-46 PCP key differs from the fixed name/provider/algorithm/size/usage/non-exportability contract.");

        var descriptor = key.GetProperty(
            "Security Descr", (CngPropertyOptions)DescriptorReadFlags).GetValue()
            ?? throw new CryptographicException("The O-46 PCP key returned no security descriptor.");
        try
        {
            O46WindowsCngJournalProtector.ValidateServiceOnlyKeySecurityDescriptor(
                descriptor, serviceSid, SystemSid);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(descriptor);
        }
    }

    private static void EnsureProviderDescriptorSupport()
    {
        var status = NCryptOpenStorageProvider(
            out var provider, ProviderName, 0);
        if (status != 0)
            throw new CryptographicException(status);

        using (provider)
        {
            var support = new byte[sizeof(uint)];
            try
            {
                status = NCryptGetProperty(
                    provider, "Security Descr Support", support,
                    support.Length, out var bytesWritten, 0);
                if (status != 0)
                    throw new CryptographicException(status);
                if (bytesWritten != sizeof(uint) ||
                    BitConverter.ToUInt32(support, 0) != 1)
                    throw new CryptographicException(
                        "The Microsoft Platform Crypto Provider does not attest support for key security descriptors.");
            }
            finally
            {
                CryptographicOperations.ZeroMemory(support);
            }
        }
    }

    private static void ValidateServiceSid(SecurityIdentifier serviceSid)
    {
        ArgumentNullException.ThrowIfNull(serviceSid);
        if (!serviceSid.Value.StartsWith("S-1-5-80-", StringComparison.Ordinal))
            throw new ArgumentException("O-46 PCP keys must be bound to the product Windows Service SID.", nameof(serviceSid));
    }

    private static void EnsureWindows()
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("O-46 PCP provisioning requires Windows CNG and TPM 2.0.");
    }

    [DllImport("ncrypt.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern int NCryptOpenStorageProvider(
        out SafeNCryptProviderHandle phProvider, string pszProviderName, uint dwFlags);

    [DllImport("ncrypt.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern int NCryptGetProperty(
        SafeNCryptProviderHandle hObject, string pszProperty, [Out] byte[] pbOutput,
        int cbOutput, out int pcbResult, int dwFlags);

    [DllImport("ncrypt.dll", ExactSpelling = true)]
    private static extern int NCryptFreeObject(IntPtr hObject);

    private sealed class SafeNCryptProviderHandle : SafeHandleZeroOrMinusOneIsInvalid
    {
        public SafeNCryptProviderHandle() : base(true) { }
        protected override bool ReleaseHandle() => NCryptFreeObject(handle) == 0;
    }
}
