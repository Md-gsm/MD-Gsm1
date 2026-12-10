using System.Runtime.Versioning;
using System.Security.Cryptography;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

/// <summary>
/// Protects one O-46 Journal payload with an ephemeral AES-256-GCM DEK,
/// wraps that DEK with an existing non-exportable CNG RSA key, and signs the
/// complete encrypted envelope with a separate CNG ECDSA P-256 key. The selected
/// provider and key names are installation-profile-specific (PCP or Software KSP).
///
/// This class deliberately opens existing Microsoft Platform Crypto Provider
/// machine keys only. It never creates, repairs, rotates, exports, or replaces
/// either key. Key provisioning and service-SID ACL setup remain separate
/// Product Owner-authorized operations. Missing, inaccessible, exportable,
/// wrong-provider, or wrong-algorithm keys fail closed; there is no DPAPI or
/// software-key fallback.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class O46WindowsCngJournalProtector : IO46JournalProtector, IDisposable
{
    public const string SigningKeyName = "MDGsm.O46.Journal.Sign.v1";
    public const string WrappingKeyName = "MDGsm.O46.Journal.Wrap.v1";
    public const string ProviderName = "Microsoft Platform Crypto Provider";
    public const int MaximumPlaintextBytes = 2 * 1024 * 1024;
    public const int MaximumAssociatedDataBytes = 4096;
    internal const int SecurityDescriptorReadFlags = 0x00000045;

    private const int EnvelopeVersion = 1;
    private const int AesKeyBytes = 32;
    private const int GcmNonceBytes = 12;
    private const int GcmTagBytes = 16;
    private const int MinimumRsaKeyBits = 2048;
    private const int RequiredEcdsaKeyBits = 256;

    private static readonly JsonSerializerOptions SerializerOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow,
        MaxDepth = 8
    };

    private readonly CngKey _signingKey;
    private readonly CngKey _wrappingKey;
    private readonly string _signingKeyName;
    private readonly string _wrappingKeyName;
    private readonly string _providerName;
    private readonly ECDsaCng _signer;
    private readonly RSACng _wrapper;
    private int _disposed;

    private O46WindowsCngJournalProtector(
        CngKey signingKey,
        CngKey wrappingKey,
        string signingKeyName,
        string wrappingKeyName,
        string providerName)
    {
        _signingKey = signingKey;
        _wrappingKey = wrappingKey;
        _signingKeyName = signingKeyName;
        _wrappingKeyName = wrappingKeyName;
        _providerName = providerName;
        _signer = new ECDsaCng(signingKey);
        _wrapper = new RSACng(wrappingKey);
    }

    /// <summary>
    /// Opens the two already-provisioned machine keys. It does not create them.
    /// The caller must run as the product API service identity so Windows
    /// enforces the previously provisioned private-key ACL.
    /// </summary>
    public static O46WindowsCngJournalProtector OpenExistingMachineKeys(SecurityIdentifier serviceSid)
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("O-46 Journal cryptography requires Windows CNG and TPM 2.0.");

        ArgumentNullException.ThrowIfNull(serviceSid);
        if (!serviceSid.Value.StartsWith("S-1-5-80-", StringComparison.Ordinal))
            throw new ArgumentException("O-46 key access must be bound to the product Windows Service SID.", nameof(serviceSid));

        CngKey? signing = null;
        CngKey? wrapping = null;
        try
        {
            var options = CngKeyOpenOptions.MachineKey | CngKeyOpenOptions.Silent;
            signing = CngKey.Open(SigningKeyName, CngProvider.MicrosoftPlatformCryptoProvider, options);
            wrapping = CngKey.Open(WrappingKeyName, CngProvider.MicrosoftPlatformCryptoProvider, options);

            ValidateKey(
                signing,
                SigningKeyName,
                ProviderName,
                CngAlgorithmGroup.ECDsa,
                RequiredEcdsaKeyBits,
                CngKeyUsages.Signing,
                serviceSid);

            ValidateKey(
                wrapping,
                WrappingKeyName,
                ProviderName,
                CngAlgorithmGroup.Rsa,
                MinimumRsaKeyBits,
                CngKeyUsages.Decryption,
                serviceSid);

            var protector = new O46WindowsCngJournalProtector(
                signing, wrapping, SigningKeyName, WrappingKeyName, ProviderName);
            signing = null;
            wrapping = null;
            return protector;
        }
        catch
        {
            signing?.Dispose();
            wrapping?.Dispose();
            throw;
        }
    } 

    /// <summary>
    /// Opens the installation-scoped, pre-provisioned Microsoft Platform Crypto
    /// Provider key pair. The key names are bound to the durable InstallationId.
    /// </summary>
    public static O46WindowsCngJournalProtector OpenExistingPcpMachineKeys(
        SecurityIdentifier serviceSid,
        Guid installationId)
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("O-46 PCP Journal cryptography requires Windows CNG and TPM 2.0.");

        ArgumentNullException.ThrowIfNull(serviceSid);
        if (!serviceSid.Value.StartsWith("S-1-5-80-", StringComparison.Ordinal))
            throw new ArgumentException("O-46 key access must be bound to the product Windows Service SID.", nameof(serviceSid));

        var names = O46WindowsPcpJournalKeyProvisioner.ValidateExisting(installationId, serviceSid);
        CngKey? signing = null;
        CngKey? wrapping = null;
        try
        {
            var options = CngKeyOpenOptions.MachineKey | CngKeyOpenOptions.Silent;
            signing = CngKey.Open(
                names.SigningKeyName, CngProvider.MicrosoftPlatformCryptoProvider, options);
            wrapping = CngKey.Open(
                names.WrappingKeyName, CngProvider.MicrosoftPlatformCryptoProvider, options);

            ValidateKey(
                signing, names.SigningKeyName, ProviderName,
                CngAlgorithmGroup.ECDsa, RequiredEcdsaKeyBits,
                CngKeyUsages.Signing, serviceSid,
                O46WindowsPcpJournalKeyProvisioner.ExpectedOwnerSid);
            ValidateKey(
                wrapping, names.WrappingKeyName, ProviderName,
                CngAlgorithmGroup.Rsa, MinimumRsaKeyBits,
                CngKeyUsages.Decryption, serviceSid,
                O46WindowsPcpJournalKeyProvisioner.ExpectedOwnerSid);

            var protector = new O46WindowsCngJournalProtector(
                signing, wrapping, names.SigningKeyName, names.WrappingKeyName, ProviderName);
            signing = null;
            wrapping = null;
            return protector;
        }
        catch
        {
            signing?.Dispose();
            wrapping?.Dispose();
            throw;
        }
    }

    /// <summary>
    /// Opens the installation-scoped, pre-provisioned Software KSP key pair.
    /// This selects software cryptography only; it does not provision keys,
    /// choose a security profile, or provide TPM anti-rollback.
    /// </summary>
    public static O46WindowsCngJournalProtector OpenExistingSoftwareKspMachineKeys(
        SecurityIdentifier serviceSid,
        Guid installationId)
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("O-46 Software KSP Journal cryptography requires Windows CNG.");

        ArgumentNullException.ThrowIfNull(serviceSid);
        if (!serviceSid.Value.StartsWith("S-1-5-80-", StringComparison.Ordinal))
            throw new ArgumentException("O-46 key access must be bound to the product Windows Service SID.", nameof(serviceSid));

        // The key owner is fixed to SYSTEM by the one-time privileged provisioner.
        // Runtime runs as LocalService and is authorized through the exact MDGsmApi Service SID ACE.
        var expectedOwnerSid = O46WindowsSoftwareKspJournalKeyProvisioner.ExpectedOwnerSid;

        var names = O46WindowsSoftwareKspJournalKeyProvisioner.ValidateExisting(
            installationId, serviceSid);
        CngKey? signing = null;
        CngKey? wrapping = null;
        try
        {
            var options = CngKeyOpenOptions.MachineKey | CngKeyOpenOptions.Silent;
            signing = CngKey.Open(
                names.SigningKeyName, CngProvider.MicrosoftSoftwareKeyStorageProvider, options);
            wrapping = CngKey.Open(
                names.WrappingKeyName, CngProvider.MicrosoftSoftwareKeyStorageProvider, options);

            ValidateKey(
                signing,
                names.SigningKeyName,
                O46WindowsSoftwareKspJournalKeyProvisioner.ProviderName,
                CngAlgorithmGroup.ECDsa,
                RequiredEcdsaKeyBits,
                CngKeyUsages.Signing,
                serviceSid,
                expectedOwnerSid);
            ValidateKey(
                wrapping,
                names.WrappingKeyName,
                O46WindowsSoftwareKspJournalKeyProvisioner.ProviderName,
                CngAlgorithmGroup.Rsa,
                MinimumRsaKeyBits,
                CngKeyUsages.Decryption,
                serviceSid,
                expectedOwnerSid);

            var protector = new O46WindowsCngJournalProtector(
                signing,
                wrapping,
                names.SigningKeyName,
                names.WrappingKeyName,
                O46WindowsSoftwareKspJournalKeyProvisioner.ProviderName);
            signing = null;
            wrapping = null;
            return protector;
        }
        catch
        {
            signing?.Dispose();
            wrapping?.Dispose();
            throw;
        }
    }

    internal int WrappingKeySizeBytes => _wrapper.KeySize / 8;

    /// <summary>
    /// Wraps or unwraps the TPM NV index authorization value for the separately
    /// provisioned O-46 counter. The private key remains non-exportable in the
    /// existing Microsoft Platform Crypto Provider machine key.
    /// </summary>
    internal byte[] WrapProvisionedSecret(ReadOnlySpan<byte> plaintext)
    {
        ThrowIfDisposed();
        if (plaintext.Length is < 16 or > 64)
            throw new ArgumentOutOfRangeException(nameof(plaintext),
                "An O-46 TPM NV authorization value must contain 16 to 64 bytes.");
        var copy = plaintext.ToArray();
        try
        {
            return _wrapper.Encrypt(copy, RSAEncryptionPadding.OaepSHA256);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(copy);
        }
    }

    internal byte[] UnwrapProvisionedSecret(ReadOnlySpan<byte> ciphertext)
    {
        ThrowIfDisposed();
        if (ciphertext.Length != WrappingKeySizeBytes)
            throw new CryptographicException("The O-46 TPM authorization envelope has an unexpected RSA ciphertext length.");
        var copy = ciphertext.ToArray();
        try
        {
            var plaintext = _wrapper.Decrypt(copy, RSAEncryptionPadding.OaepSHA256);
            if (plaintext.Length is < 16 or > 64)
            {
                CryptographicOperations.ZeroMemory(plaintext);
                throw new CryptographicException("The unwrapped O-46 TPM authorization value has an invalid length.");
            }
            return plaintext;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(copy);
        }
    }

    public byte[] Protect(ReadOnlySpan<byte> plaintext, ReadOnlySpan<byte> associatedData)
    {
        ThrowIfDisposed();
        ValidateLengths(plaintext.Length, associatedData.Length);

        var dek = RandomNumberGenerator.GetBytes(AesKeyBytes);
        var nonce = RandomNumberGenerator.GetBytes(GcmNonceBytes);
        var tag = new byte[GcmTagBytes];
        var ciphertext = new byte[plaintext.Length];
        byte[]? wrappedDek = null;
        byte[]? signedHeader = null;
        byte[]? signature = null;

        try
        {
            using (var aes = new AesGcm(dek, GcmTagBytes))
            {
                aes.Encrypt(nonce, plaintext, ciphertext, tag, associatedData);
            }

            wrappedDek = _wrapper.Encrypt(dek, RSAEncryptionPadding.OaepSHA256);

            var header = new O46CngJournalHeader(
                EnvelopeVersion,
                _signingKeyName,
                _wrappingKeyName,
                "AES-256-GCM",
                "RSA-OAEP-SHA256",
                nonce,
                tag,
                wrappedDek,
                associatedData.ToArray(),
                ciphertext);

            signedHeader = JsonSerializer.SerializeToUtf8Bytes(header, SerializerOptions);
            signature = _signer.SignData(signedHeader, HashAlgorithmName.SHA256);
            return JsonSerializer.SerializeToUtf8Bytes(
                new O46CngJournalEnvelope(header, signature),
                SerializerOptions);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(dek);
            CryptographicOperations.ZeroMemory(nonce);
            CryptographicOperations.ZeroMemory(tag);
            CryptographicOperations.ZeroMemory(ciphertext);
            if (wrappedDek is not null) CryptographicOperations.ZeroMemory(wrappedDek);
            if (signedHeader is not null) CryptographicOperations.ZeroMemory(signedHeader);
            if (signature is not null) CryptographicOperations.ZeroMemory(signature);
        }
    }

    public byte[] Unprotect(ReadOnlySpan<byte> protectedEnvelope, ReadOnlySpan<byte> expectedAssociatedData)
    {
        ThrowIfDisposed();
        ValidateLengths(1, expectedAssociatedData.Length);
        if (protectedEnvelope.Length is < 128 or > 4 * 1024 * 1024)
            throw new InvalidDataException("The O-46 protected Journal envelope length is invalid.");

        O46CngJournalEnvelope envelope;
        try
        {
            envelope = JsonSerializer.Deserialize<O46CngJournalEnvelope>(
                protectedEnvelope, SerializerOptions)
                ?? throw new InvalidDataException("The O-46 protected Journal envelope is empty.");
        }
        catch (JsonException exception)
        {
            throw new InvalidDataException("The O-46 protected Journal envelope is malformed.", exception);
        }

        var header = envelope.Header
            ?? throw new InvalidDataException("The O-46 protected Journal header is missing.");
        var signature = envelope.Signature
            ?? throw new InvalidDataException("The O-46 protected Journal signature is missing.");

        ValidateHeader(header, expectedAssociatedData.Length);

        if (!CryptographicOperations.FixedTimeEquals(
            header.AssociatedData, expectedAssociatedData))
        {
            throw new CryptographicException("The O-46 Journal associated-data binding does not match.");
        }

        var signedHeader = JsonSerializer.SerializeToUtf8Bytes(header, SerializerOptions);
        byte[]? dek = null;
        byte[]? plaintext = null;
        try
        {
            if (!_signer.VerifyData(signedHeader, signature, HashAlgorithmName.SHA256))
                throw new CryptographicException("The O-46 Journal signature is invalid.");

            dek = _wrapper.Decrypt(header.WrappedDek, RSAEncryptionPadding.OaepSHA256);
            if (dek.Length != AesKeyBytes)
                throw new CryptographicException("The O-46 Journal wrapped key has an invalid size.");

            plaintext = new byte[header.Ciphertext.Length];
            using (var aes = new AesGcm(dek, GcmTagBytes))
            {
                aes.Decrypt(
                    header.Nonce,
                    header.Ciphertext,
                    header.Tag,
                    plaintext,
                    expectedAssociatedData);
            }

            var result = plaintext;
            plaintext = null;
            return result;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(signedHeader);
            if (dek is not null) CryptographicOperations.ZeroMemory(dek);
            if (plaintext is not null) CryptographicOperations.ZeroMemory(plaintext);
            CryptographicOperations.ZeroMemory(signature);
        }
    }

    private static void ValidateKey(
        CngKey key,
        string expectedName,
        string expectedProviderName,
        CngAlgorithmGroup expectedGroup,
        int minimumKeyBits,
        CngKeyUsages requiredUsage,
        SecurityIdentifier serviceSid,
        SecurityIdentifier? expectedOwnerSid = null)
    {
        if (!string.Equals(key.KeyName, expectedName, StringComparison.Ordinal) ||
            !string.Equals(key.Provider?.Provider, expectedProviderName, StringComparison.Ordinal) ||
            key.AlgorithmGroup != expectedGroup ||
            key.KeySize < minimumKeyBits ||
            key.ExportPolicy != CngExportPolicies.None ||
            !HasExactKeyUsage(key.KeyUsage, requiredUsage))
        {
            throw new CryptographicException(
                "An O-46 CNG key does not match the expected provider, installation name, algorithm, size, usage, or non-exportability contract.");
        }

        ValidateServiceOnlyKeyDacl(key, serviceSid, expectedOwnerSid);
    }

    // Signing and DEK-wrapping keys have separate, exclusive purposes.
    // Merely containing the requested flag would also accept a dual-use key.
    internal static bool HasExactKeyUsage(CngKeyUsages actual, CngKeyUsages required) =>
        actual == required;

    private static void ValidateServiceOnlyKeyDacl(
        CngKey key,
        SecurityIdentifier serviceSid,
        SecurityIdentifier? expectedOwnerSid = null)
    {
        // NCryptGetProperty requires an explicit SECURITY_INFORMATION selector
        // for NCRYPT_SECURITY_DESCR_PROPERTY. Request Owner and DACL, plus
        // NCRYPT_SILENT_FLAG so the provider cannot display a UI prompt.
        // PROTECTED_DACL_SECURITY_INFORMATION is not a documented query flag;
        // the strict SE_DACL_PROTECTED check below therefore remains fail-closed.
        byte[] descriptorBytes;
        try
        {
            descriptorBytes = key.GetProperty(
                "Security Descr",
                (CngPropertyOptions)SecurityDescriptorReadFlags).GetValue()
                ?? throw new CryptographicException("The O-46 TPM key returned no security descriptor.");
        }
        catch (Exception exception) when (exception is CryptographicException or NotSupportedException)
        {
            throw new CryptographicException(
                "The O-46 TPM key security descriptor cannot be read; service-SID ACL cannot be proven.",
                exception);
        }

        try
        {
            ValidateServiceOnlyKeySecurityDescriptor(
                descriptorBytes, serviceSid, expectedOwnerSid);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(descriptorBytes);
        }
    }

    /// <summary>
    /// Validates only a plain, protected two-entry Windows DACL. This parser is
    /// deliberately stricter than accepting any QualifiedAce: callback,
    /// object-specific, inherited, flagged, opaque and non-Allow ACE variants
    /// are rejected. The PCP-specific access-mask contract still requires
    /// hardware/provider proof; a non-zero mask is not claimed to be minimal.
    /// </summary>
    internal static void ValidateServiceOnlyKeySecurityDescriptor(
        byte[] descriptorBytes,
        SecurityIdentifier serviceSid,
        SecurityIdentifier? expectedOwnerSid = null)
    {
        ArgumentNullException.ThrowIfNull(descriptorBytes);
        ArgumentNullException.ThrowIfNull(serviceSid);
        if (descriptorBytes.Length == 0)
            throw new CryptographicException("The O-46 TPM key security descriptor is empty.");

        RawSecurityDescriptor descriptor;
        try
        {
            descriptor = new RawSecurityDescriptor(descriptorBytes, 0);
        }
        catch (ArgumentException exception)
        {
            throw new CryptographicException(
                "The O-46 TPM key security descriptor is malformed.",
                exception);
        }

        if (!descriptor.ControlFlags.HasFlag(ControlFlags.DiscretionaryAclPresent) ||
            !descriptor.ControlFlags.HasFlag(ControlFlags.DiscretionaryAclProtected) ||
            descriptor.DiscretionaryAcl is null ||
            descriptor.DiscretionaryAcl.Count != 2)
        {
            throw new CryptographicException(
                "The O-46 TPM key DACL must be present, protected from inheritance, and contain exactly two explicit ACEs.");
        }

        var systemIdentity = new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null);
        var descriptorOwner = descriptor.Owner;
        if (descriptorOwner is null ||
            (!descriptorOwner.Equals(systemIdentity) &&
             !descriptorOwner.Equals(serviceSid) &&
             (expectedOwnerSid is null || !descriptorOwner.Equals(expectedOwnerSid))))
        {
            throw new CryptographicException(
                "The O-46 TPM key owner must be SYSTEM or the product Service SID.");
        }

        var systemSid = systemIdentity.Value;
        var serviceAceCount = 0;
        var systemAceCount = 0;

        foreach (GenericAce ace in descriptor.DiscretionaryAcl)
        {
            // The PCP proof boundary accepts only ordinary ACCESS_ALLOWED
            // CommonAce entries with no callback payload or inheritance flags.
            // QualifiedAce alone is too broad: callback and object ACEs also
            // derive from it and could encode additional access conditions.
            if (ace is not CommonAce commonAce ||
                commonAce.IsCallback ||
                commonAce.OpaqueLength != 0 ||
                commonAce.AceFlags != AceFlags.None ||
                commonAce.AceQualifier != AceQualifier.AccessAllowed ||
                commonAce.AccessMask == 0)
            {
                throw new CryptographicException(
                    "The O-46 TPM key DACL contains an unsupported, conditional, inherited, non-Allow, or empty ACE.");
            }

            var aceSid = commonAce.SecurityIdentifier.Value;
            if (string.Equals(aceSid, serviceSid.Value, StringComparison.Ordinal))
                serviceAceCount++;
            else if (string.Equals(aceSid, systemSid, StringComparison.Ordinal))
                systemAceCount++;
            else
                throw new CryptographicException(
                    "The O-46 TPM key DACL grants access to a SID outside the exact Service/SYSTEM boundary.");
        }

        if (serviceAceCount != 1 || systemAceCount != 1)
            throw new CryptographicException(
                "The O-46 TPM key DACL must grant exactly one explicit access ACE to the product Service SID and SYSTEM.");
    }

    private void ValidateHeader(O46CngJournalHeader header, int expectedAssociatedDataLength)
    {
        if (header.Version != EnvelopeVersion ||
            !string.Equals(header.SigningKeyName, _signingKeyName, StringComparison.Ordinal) ||
            !string.Equals(header.WrappingKeyName, _wrappingKeyName, StringComparison.Ordinal) ||
            !string.Equals(header.EncryptionAlgorithm, "AES-256-GCM", StringComparison.Ordinal) ||
            !string.Equals(header.KeyWrapAlgorithm, "RSA-OAEP-SHA256", StringComparison.Ordinal) ||
            header.Nonce is null || header.Nonce.Length != GcmNonceBytes ||
            header.Tag is null || header.Tag.Length != GcmTagBytes ||
            header.WrappedDek is null || header.WrappedDek.Length < 256 ||
            header.AssociatedData is null ||
            header.AssociatedData.Length != expectedAssociatedDataLength ||
            header.Ciphertext is null ||
            header.Ciphertext.Length > MaximumPlaintextBytes)
        {
            throw new InvalidDataException("The O-46 Journal cryptographic header does not match the fixed v1 envelope.");
        }
    }

    private static void ValidateLengths(int plaintextLength, int associatedDataLength)
    {
        if (plaintextLength is < 1 or > MaximumPlaintextBytes ||
            associatedDataLength is < 1 or > MaximumAssociatedDataBytes)
        {
            throw new ArgumentOutOfRangeException(
                nameof(plaintextLength), "The O-46 Journal payload or associated-data length is outside the fixed v1 limits.");
        }
    }

    private void ThrowIfDisposed() =>
        ObjectDisposedException.ThrowIf(Volatile.Read(ref _disposed) != 0, this);

    public void Dispose()
    {
        if (Interlocked.Exchange(ref _disposed, 1) != 0)
            return;

        _signer.Dispose();
        _wrapper.Dispose();
        _signingKey.Dispose();
        _wrappingKey.Dispose();
    }

    private sealed record O46CngJournalHeader(
        int Version,
        string SigningKeyName,
        string WrappingKeyName,
        string EncryptionAlgorithm,
        string KeyWrapAlgorithm,
        byte[] Nonce,
        byte[] Tag,
        byte[] WrappedDek,
        byte[] AssociatedData,
        byte[] Ciphertext);

    private sealed record O46CngJournalEnvelope(
        O46CngJournalHeader Header,
        byte[] Signature);
}
