using System.Buffers.Binary;
using System.Runtime.Versioning;
using System.Security.Cryptography;
using Tpm2Lib;

namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

/// <summary>
/// A single-use TSS session used only by the elevated O-46 provisioning path.
/// There is deliberately no NV_UndefineSpace, FlushContext for persistent
/// objects, TPM_Clear, hierarchy-change, or persistent-handle replacement API.
/// </summary>
public interface IO46TpmProvisioningSession : IDisposable
{
    byte[] CreateSigningObjectName(ReadOnlySpan<byte> signingAuthValue);
    byte[] CreateWrappingObjectName(ReadOnlySpan<byte> wrappingAuthValue);
    byte[]? ReadPersistentObjectName(uint persistentHandle);
    void EnsurePersistentSigningObject(ReadOnlySpan<byte> signingAuthValue, ReadOnlySpan<byte> expectedName);
    void EnsurePersistentWrappingObject(ReadOnlySpan<byte> wrappingAuthValue, ReadOnlySpan<byte> expectedName);
    void VerifySigningAuthorization(ReadOnlySpan<byte> signingAuthValue);
    void VerifyWrappingAuthorization(ReadOnlySpan<byte> wrappingAuthValue);
    byte[]? ReadNvCounterName(O46TpmNvCounterBinding binding);
    void EnsureNvCounterExists(O46TpmNvCounterBinding binding, ReadOnlySpan<byte> nvAuthValue);
    ulong IncrementAndReadNvCounter(O46TpmNvCounterBinding binding, ReadOnlySpan<byte> nvAuthValue);
    ulong ReadNvCounter(O46TpmNvCounterBinding binding, ReadOnlySpan<byte> nvAuthValue);
}

public interface IO46TpmProvisioningSessionFactory
{
    IO46TpmProvisioningSession Open();
}

/// <summary>
/// Creates the deterministic pinned NV Name for the O-46 eight-byte counter.
/// The Name is computed from TPMS_NV_PUBLIC before any persistent TPM change.
/// </summary>
public static class O46TpmNvProvisioningContract
{
    public const uint DefaultNvIndex = 0x00004620;
    public const uint RequiredAttributes =
        0x00000010u | // TPMA_NV_COUNTER
        0x00000004u | // TPMA_NV_AUTHWRITE
        0x00040000u | // TPMA_NV_AUTHREAD
        0x02000000u;  // TPMA_NV_NO_DA

    public static O46TpmNvCounterBinding CreateDefaultBinding(uint nvIndex = DefaultNvIndex)
    {
        if (nvIndex is 0 or > 0x00FFFFFF)
            throw new ArgumentOutOfRangeException(nameof(nvIndex));

        var publicArea = new NvPublic(
            TpmHandle.NV(nvIndex),
            TpmAlgId.Sha256,
            (NvAttr)RequiredAttributes,
            Array.Empty<byte>(),
            sizeof(ulong));

        var name = publicArea.GetName();
        try
        {
            return new O46TpmNvCounterBinding(
                nvIndex,
                Convert.ToHexString(name),
                RequiredAttributes,
                O46TpmNvAuthorizationMode.NvIndexAuthValue).Validate();
        }
        finally
        {
            CryptographicOperations.ZeroMemory(name);
        }
    }
}

/// <summary>
/// Microsoft TSS.MSR / Windows TBS implementation. Every persistent or NV
/// state mutation is preceded by an empty-slot check and followed by a Name
/// readback. A command acknowledgement loss is reconciled by reading the
/// exact fixed Name; the adapter never removes an object or retries a failed
/// destructive operation.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class O46WindowsTssTpmProvisioningSessionFactory(
    IO46TpmNvProvisioningAuthorizationSource ownerAuthorizationSource)
    : IO46TpmProvisioningSessionFactory
{
    private readonly IO46TpmNvProvisioningAuthorizationSource _ownerAuthorizationSource =
        ownerAuthorizationSource ?? throw new ArgumentNullException(nameof(ownerAuthorizationSource));

    public IO46TpmProvisioningSession Open()
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("O-46 TPM provisioning requires Windows TPM Base Services.");

        TbsDevice? device = new();
        Tpm2? tpm = null;

        try
        {
            device.Connect();
            tpm = new Tpm2(device);
            device = null; // Tpm2 owns its TBS transport.

            // Do not retrieve Storage Owner authorization merely to perform
            // read-only Name/Counter verification or terminal Intent recovery.
            // The session retrieves it lazily only at the first owner-authorized
            // CreatePrimary, EvictControl or NV_DefineSpace command.
            return new O46WindowsTssTpmProvisioningSession(tpm, _ownerAuthorizationSource);
        }
        catch
        {
            tpm?.Dispose();
            device?.Dispose();
            throw;
        }
    }
}

[SupportedOSPlatform("windows")]
internal sealed class O46WindowsTssTpmProvisioningSession : IO46TpmProvisioningSession
{
    private const ObjectAttr SigningAttributes =
        ObjectAttr.FixedTPM |
        ObjectAttr.FixedParent |
        ObjectAttr.SensitiveDataOrigin |
        ObjectAttr.UserWithAuth |
        ObjectAttr.NoDA |
        ObjectAttr.Sign;

    private const ObjectAttr WrappingAttributes =
        ObjectAttr.FixedTPM |
        ObjectAttr.FixedParent |
        ObjectAttr.SensitiveDataOrigin |
        ObjectAttr.UserWithAuth |
        ObjectAttr.NoDA |
        ObjectAttr.Decrypt;

    private readonly Dictionary<uint, (TpmHandle Handle, byte[] Name)> _transientObjects = [];
    private readonly IO46TpmNvProvisioningAuthorizationSource _ownerAuthorizationSource;
    private Tpm2? _tpm;
    private bool _ownerAuthorizationBound;

    public O46WindowsTssTpmProvisioningSession(
        Tpm2 tpm,
        IO46TpmNvProvisioningAuthorizationSource ownerAuthorizationSource)
    {
        _tpm = tpm ?? throw new ArgumentNullException(nameof(tpm));
        _ownerAuthorizationSource = ownerAuthorizationSource
            ?? throw new ArgumentNullException(nameof(ownerAuthorizationSource));
    }

    private void EnsureOwnerAuthorization()
    {
        if (_ownerAuthorizationBound)
            return;

        byte[]? ownerAuth = null;
        try
        {
            ownerAuth = _ownerAuthorizationSource.GetOwnerHierarchyAuthorization()
                ?? throw new CryptographicException("The O-46 provisioning Owner authorization source returned null.");
            if (ownerAuth.Length is 0 or > O46TpmPersistentObjectMetadata.AuthValueLength * 2)
                throw new CryptographicException("The O-46 provisioning Owner authorization length is invalid.");

            GetTpm().OwnerAuth = new AuthValue(ownerAuth);
            _ownerAuthorizationBound = true;
        }
        finally
        {
            if (ownerAuth is not null)
                CryptographicOperations.ZeroMemory(ownerAuth);
        }
    }

    public byte[] CreateSigningObjectName(ReadOnlySpan<byte> signingAuthValue)
    {
        ThrowIfDisposed();
        return CreateTransientObject(
            O46TpmPersistentObjectMetadata.SigningPersistentHandle,
            signingAuthValue,
            CreateSigningTemplate(),
            ValidateSigningPublicArea);
    }

    public byte[] CreateWrappingObjectName(ReadOnlySpan<byte> wrappingAuthValue)
    {
        ThrowIfDisposed();
        return CreateTransientObject(
            O46TpmPersistentObjectMetadata.WrappingPersistentHandle,
            wrappingAuthValue,
            CreateWrappingTemplate(),
            ValidateWrappingPublicArea);
    }

    public byte[]? ReadPersistentObjectName(uint persistentHandle)
    {
        var tpm = GetTpm();
        var handle = CreatePersistentHandle(persistentHandle);
        try
        {
            var publicArea = tpm.ReadPublic(handle, out var actualName, out var qualifiedName);
            try
            {
                if (persistentHandle == O46TpmPersistentObjectMetadata.SigningPersistentHandle)
                    ValidateSigningPublicArea(publicArea);
                else if (persistentHandle == O46TpmPersistentObjectMetadata.WrappingPersistentHandle)
                    ValidateWrappingPublicArea(publicArea);
                else
                    throw new UnauthorizedAccessException("O-46 attempted to inspect a persistent TPM handle outside its fixed reserved pair.");

                handle.SetName(actualName);
                return actualName.ToArray();
            }
            finally
            {
                CryptographicOperations.ZeroMemory(actualName);
                CryptographicOperations.ZeroMemory(qualifiedName);
            }
        }
        catch (TpmException exception) when (exception.RawResponse == TpmRc.Handle)
        {
            return null;
        }
    }

    public void EnsurePersistentSigningObject(
        ReadOnlySpan<byte> signingAuthValue,
        ReadOnlySpan<byte> expectedName) =>
        EnsurePersistentObject(
            O46TpmPersistentObjectMetadata.SigningPersistentHandle,
            signingAuthValue,
            expectedName,
            CreateSigningTemplate(),
            ValidateSigningPublicArea);

    public void EnsurePersistentWrappingObject(
        ReadOnlySpan<byte> wrappingAuthValue,
        ReadOnlySpan<byte> expectedName) =>
        EnsurePersistentObject(
            O46TpmPersistentObjectMetadata.WrappingPersistentHandle,
            wrappingAuthValue,
            expectedName,
            CreateWrappingTemplate(),
            ValidateWrappingPublicArea);

    public void VerifySigningAuthorization(ReadOnlySpan<byte> signingAuthValue)
    {
        if (signingAuthValue.Length != O46TpmPersistentObjectMetadata.AuthValueLength)
            throw new ArgumentOutOfRangeException(nameof(signingAuthValue));

        var tpm = GetTpm();
        var handle = CreatePersistentHandle(O46TpmPersistentObjectMetadata.SigningPersistentHandle);
        var authCopy = signingAuthValue.ToArray();
        byte[]? actualName = null;
        byte[]? qualifiedName = null;
        var probeMessage = RandomNumberGenerator.GetBytes(32);

        try
        {
            var publicArea = tpm.ReadPublic(handle, out actualName, out qualifiedName);
            ValidateSigningPublicArea(publicArea);
            handle.SetName(actualName);
            handle.SetAuth(authCopy);

            var digest = TpmHash.FromData(TpmAlgId.Sha256, probeMessage);
            var signature = tpm.Sign(
                handle,
                digest,
                null,
                TpmHashCheck.Null());

            if (!publicArea.VerifySignatureOverHash(digest, signature))
                throw new CryptographicException("The O-46 persistent signing object did not verify its own ECDSA proof.");
        }
        finally
        {
            CryptographicOperations.ZeroMemory(authCopy);
            CryptographicOperations.ZeroMemory(probeMessage);
            if (actualName is not null) CryptographicOperations.ZeroMemory(actualName);
            if (qualifiedName is not null) CryptographicOperations.ZeroMemory(qualifiedName);
            ClearHandleAuth(handle);
        }
    }

    public void VerifyWrappingAuthorization(ReadOnlySpan<byte> wrappingAuthValue)
    {
        if (wrappingAuthValue.Length != O46TpmPersistentObjectMetadata.AuthValueLength)
            throw new ArgumentOutOfRangeException(nameof(wrappingAuthValue));

        var tpm = GetTpm();
        var handle = CreatePersistentHandle(O46TpmPersistentObjectMetadata.WrappingPersistentHandle);
        var authCopy = wrappingAuthValue.ToArray();
        byte[]? actualName = null;
        byte[]? qualifiedName = null;
        byte[]? plaintext = null;
        byte[]? ciphertext = null;
        byte[]? decrypted = null;
        byte[]? modulus = null;
        byte[]? exponent = null;

        try
        {
            var publicArea = tpm.ReadPublic(handle, out actualName, out qualifiedName);
            ValidateWrappingPublicArea(publicArea);
            handle.SetName(actualName);
            handle.SetAuth(authCopy);

            var rsaParameters = (RsaParms)publicArea.parameters;
            var rsaPublicKey = (Tpm2bPublicKeyRsa)publicArea.unique;
            modulus = rsaPublicKey.buffer.ToArray();
            exponent = rsaParameters.exponent == 0
                ? new byte[] { 0x01, 0x00, 0x01 }
                : new byte[]
                {
                    (byte)(rsaParameters.exponent >> 16),
                    (byte)(rsaParameters.exponent >> 8),
                    (byte)rsaParameters.exponent
                };

            using var softwareRsa = RSA.Create();
            softwareRsa.ImportParameters(new RSAParameters
            {
                Modulus = modulus,
                Exponent = exponent
            });

            plaintext = RandomNumberGenerator.GetBytes(32);
            ciphertext = softwareRsa.Encrypt(plaintext, RSAEncryptionPadding.OaepSHA256);
            decrypted = tpm.RsaDecrypt(
                handle,
                ciphertext,
                new SchemeOaep(TpmAlgId.Sha256),
                null);

            if (decrypted.Length != plaintext.Length ||
                !CryptographicOperations.FixedTimeEquals(decrypted, plaintext))
            {
                throw new CryptographicException("The O-46 persistent wrapping object did not decrypt its OAEP-SHA256 authorization proof.");
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(authCopy);
            if (actualName is not null) CryptographicOperations.ZeroMemory(actualName);
            if (qualifiedName is not null) CryptographicOperations.ZeroMemory(qualifiedName);
            if (plaintext is not null) CryptographicOperations.ZeroMemory(plaintext);
            if (ciphertext is not null) CryptographicOperations.ZeroMemory(ciphertext);
            if (decrypted is not null) CryptographicOperations.ZeroMemory(decrypted);
            if (modulus is not null) CryptographicOperations.ZeroMemory(modulus);
            if (exponent is not null) CryptographicOperations.ZeroMemory(exponent);
            ClearHandleAuth(handle);
        }
    }

    public byte[]? ReadNvCounterName(O46TpmNvCounterBinding binding)
    {
        ArgumentNullException.ThrowIfNull(binding);
        binding.Validate();

        try
        {
            var handle = TpmHandle.NV(binding.NvIndex);
            var publicArea = GetTpm().NvReadPublic(handle, out var actualName);
            try
            {
                if (!binding.MatchesPublicArea(publicArea, actualName))
                    throw new CryptographicException("The existing O-46 NV index does not match the pinned Name, attributes or eight-byte counter contract.");
                handle.SetName(actualName);
                return actualName.ToArray();
            }
            finally
            {
                CryptographicOperations.ZeroMemory(actualName);
            }
        }
        catch (TpmException exception) when (exception.RawResponse == TpmRc.Handle)
        {
            return null;
        }
    }

    public void EnsureNvCounterExists(
        O46TpmNvCounterBinding binding,
        ReadOnlySpan<byte> nvAuthValue)
    {
        ArgumentNullException.ThrowIfNull(binding);
        binding.Validate();
        if (binding.AuthorizationMode != O46TpmNvAuthorizationMode.NvIndexAuthValue)
            throw new ArgumentException("O-46 NV counter provisioning requires a dedicated NV-index AuthValue.", nameof(binding));
        if (nvAuthValue.Length != O46TpmPersistentObjectMetadata.AuthValueLength)
            throw new ArgumentOutOfRangeException(nameof(nvAuthValue));

        var expectedName = binding.DecodeExpectedName();
        try
        {
            var publicArea = CreateNvPublic(binding);
            var computedName = publicArea.GetName();
            try
            {
                if (!CryptographicOperations.FixedTimeEquals(computedName, expectedName))
                    throw new CryptographicException("The O-46 NV Name is not the canonical Name calculated from the pinned public contract.");
            }
            finally
            {
                CryptographicOperations.ZeroMemory(computedName);
            }

            var existing = ReadNvCounterName(binding);
            if (existing is not null)
            {
                try
                {
                    if (!CryptographicOperations.FixedTimeEquals(existing, expectedName))
                        throw new CryptographicException("An occupied O-46 NV index has a different TPM Name; no undefine or replacement is permitted.");
                }
                finally
                {
                    CryptographicOperations.ZeroMemory(existing);
                }
                return;
            }

            var authCopy = nvAuthValue.ToArray();
            try
            {
                try
                {
                    EnsureOwnerAuthorization();
                    GetTpm().NvDefineSpace(
                        TpmHandle.RhOwner,
                        authCopy,
                        publicArea);
                }
                catch (Exception defineError)
                {
                    // NV_DefineSpace may have committed while its response was
                    // lost. Read back the fixed index; accept only the exact Name.
                    var reconciled = ReadNvCounterName(binding);
                    if (reconciled is null)
                        System.Runtime.ExceptionServices.ExceptionDispatchInfo.Capture(defineError).Throw();

                    try
                    {
                        if (!CryptographicOperations.FixedTimeEquals(reconciled, expectedName))
                            throw new CryptographicException("The O-46 NV index became occupied by a different Name during definition.", defineError);
                    }
                    finally
                    {
                        CryptographicOperations.ZeroMemory(reconciled);
                    }
                }

                var verified = ReadNvCounterName(binding)
                    ?? throw new CryptographicException("The O-46 NV index was not present after its definition command.");
                CryptographicOperations.ZeroMemory(verified);
            }
            finally
            {
                CryptographicOperations.ZeroMemory(authCopy);
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(expectedName);
        }
    }

    public ulong IncrementAndReadNvCounter(
        O46TpmNvCounterBinding binding,
        ReadOnlySpan<byte> nvAuthValue)
    {
        EnsureNvCounterExists(binding, nvAuthValue);
        var index = TpmHandle.NV(binding.NvIndex);
        var authCopy = nvAuthValue.ToArray();
        try
        {
            index.SetAuth(authCopy);

            // Provisioning has not exposed the Journal yet. If this command's
            // acknowledgement is lost, the next recovery attempt increments
            // again and captures a later raw baseline; no raw value is guessed.
            GetTpm().NvIncrement(index, index);
            return ReadNvCounter(binding, nvAuthValue);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(authCopy);
            ClearHandleAuth(index);
        }
    }

    public ulong ReadNvCounter(
        O46TpmNvCounterBinding binding,
        ReadOnlySpan<byte> nvAuthValue)
    {
        ArgumentNullException.ThrowIfNull(binding);
        binding.Validate();
        if (nvAuthValue.Length != O46TpmPersistentObjectMetadata.AuthValueLength)
            throw new ArgumentOutOfRangeException(nameof(nvAuthValue));

        var index = TpmHandle.NV(binding.NvIndex);
        var authCopy = nvAuthValue.ToArray();
        try
        {
            index.SetAuth(authCopy);
            var name = ReadNvCounterName(binding)
                ?? throw new CryptographicException("The O-46 NV counter is not defined.");
            CryptographicOperations.ZeroMemory(name);

            var bytes = GetTpm().NvRead(index, index, (ushort)sizeof(ulong), 0);
            try
            {
                if (bytes is not { Length: sizeof(ulong) })
                    throw new InvalidDataException("The O-46 TPM NV counter did not return exactly eight bytes.");
                return BinaryPrimitives.ReadUInt64BigEndian(bytes);
            }
            finally
            {
                if (bytes is not null)
                    CryptographicOperations.ZeroMemory(bytes);
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(authCopy);
            ClearHandleAuth(index);
        }
    }

    private byte[] CreateTransientObject(
        uint logicalPersistentHandle,
        ReadOnlySpan<byte> authorization,
        TpmPublic template,
        Action<TpmPublic> validatePublicArea)
    {
        if (_transientObjects.ContainsKey(logicalPersistentHandle))
            throw new InvalidOperationException("The O-46 transient TPM object has already been created in this provisioning session.");

        if (authorization.Length != O46TpmPersistentObjectMetadata.AuthValueLength)
            throw new ArgumentOutOfRangeException(nameof(authorization));

        var authCopy = authorization.ToArray();
        TpmHandle? transient = null;
        byte[]? name = null;
        try
        {
            EnsureOwnerAuthorization();
            transient = GetTpm().CreatePrimary(
                TpmHandle.RhOwner,
                new SensitiveCreate(authCopy, null),
                template,
                null,
                new PcrSelection[0],
                out _,
                out _,
                out _,
                out _);
            transient.SetAuth(authCopy);

            var publicArea = GetTpm().ReadPublic(transient, out var actualName, out var qualifiedName);
            try
            {
                validatePublicArea(publicArea);
                if (actualName.Length != O46TpmPersistentObjectMetadata.TpmSha256NameLength ||
                    actualName[0] != 0x00 || actualName[1] != 0x0B)
                    throw new CryptographicException("A created O-46 TPM primary object returned an invalid SHA-256 Name.");
                transient.SetName(actualName);
                name = actualName.ToArray();
            }
            finally
            {
                CryptographicOperations.ZeroMemory(actualName);
                CryptographicOperations.ZeroMemory(qualifiedName);
            }

            _transientObjects.Add(logicalPersistentHandle, (transient, name));
            transient = null;
            name = null;
            return _transientObjects[logicalPersistentHandle].Name.ToArray();
        }
        finally
        {
            CryptographicOperations.ZeroMemory(authCopy);
            if (name is not null) CryptographicOperations.ZeroMemory(name);
            if (transient is not null)
            {
                try { GetTpm().FlushContext(transient); }
                catch { }
                ClearHandleAuth(transient);
            }
        }
    }

    private void EnsurePersistentObject(
        uint logicalPersistentHandle,
        ReadOnlySpan<byte> authorization,
        ReadOnlySpan<byte> expectedName,
        TpmPublic template,
        Action<TpmPublic> validatePublicArea)
    {
        ValidateExpectedObjectName(expectedName);
        var persistentHandle = CreatePersistentHandle(logicalPersistentHandle);
        var existing = ReadPersistentObjectName(logicalPersistentHandle);
        if (existing is not null)
        {
            try
            {
                if (!CryptographicOperations.FixedTimeEquals(existing, expectedName))
                    throw new CryptographicException("An O-46 persistent handle is occupied by a different TPM Name; no replacement is permitted.");
            }
            finally
            {
                CryptographicOperations.ZeroMemory(existing);
            }
            return;
        }

        if (!_transientObjects.TryGetValue(logicalPersistentHandle, out var transient))
        {
            var recreatedName = CreateTransientObject(
                logicalPersistentHandle, authorization, template, validatePublicArea);
            try
            {
                if (!CryptographicOperations.FixedTimeEquals(recreatedName, expectedName))
                    throw new CryptographicException("Recreated deterministic TPM primary Name differs from the durable O-46 Intent. The TPM seed/template may have changed.");
            }
            finally
            {
                CryptographicOperations.ZeroMemory(recreatedName);
            }
            transient = _transientObjects[logicalPersistentHandle];
        }
        else if (!CryptographicOperations.FixedTimeEquals(transient.Name, expectedName))
        {
            throw new CryptographicException("Transient TPM primary Name differs from the durable O-46 Intent.");
        }

        try
        {
            try
            {
                EnsureOwnerAuthorization();
                GetTpm().EvictControl(TpmHandle.RhOwner, transient.Handle, persistentHandle);
            }
            catch (Exception persistError)
            {
                // Reconcile an unknown command acknowledgement. Never evict
                // an existing persistent object to make this operation pass.
                var committedName = ReadPersistentObjectName(logicalPersistentHandle);
                if (committedName is null)
                    System.Runtime.ExceptionServices.ExceptionDispatchInfo.Capture(persistError).Throw();

                try
                {
                    if (!CryptographicOperations.FixedTimeEquals(committedName, expectedName))
                        throw new CryptographicException("O-46 EvictControl left the reserved handle occupied by an unexpected Name.", persistError);
                }
                finally
                {
                    CryptographicOperations.ZeroMemory(committedName);
                }
            }

            var verifiedName = ReadPersistentObjectName(logicalPersistentHandle)
                ?? throw new CryptographicException("O-46 EvictControl did not create the expected persistent TPM object.");
            try
            {
                if (!CryptographicOperations.FixedTimeEquals(verifiedName, expectedName))
                    throw new CryptographicException("O-46 persistent TPM object failed exact Name readback.");
            }
            finally
            {
                CryptographicOperations.ZeroMemory(verifiedName);
            }
        }
        finally
        {
            // A persistent object is not destroyed by flushing its transient
            // alias. Only the transient handle is released.
            if (_transientObjects.Remove(logicalPersistentHandle, out var created))
            {
                try { GetTpm().FlushContext(created.Handle); }
                finally
                {
                    ClearHandleAuth(created.Handle);
                    CryptographicOperations.ZeroMemory(created.Name);
                }
            }
        }
    }

    private static NvPublic CreateNvPublic(O46TpmNvCounterBinding binding) =>
        new(
            TpmHandle.NV(binding.NvIndex),
            TpmAlgId.Sha256,
            (NvAttr)binding.ExpectedAttributes,
            Array.Empty<byte>(),
            (ushort)sizeof(ulong));

    private static TpmPublic CreateSigningTemplate() =>
        new(
            TpmAlgId.Sha256,
            SigningAttributes,
            null,
            new EccParms(
                new SymDefObject(),
                new SchemeEcdsa(TpmAlgId.Sha256),
                (EccCurve)0x0003,
                new NullKdfScheme()),
            new EccPoint());

    private static TpmPublic CreateWrappingTemplate() =>
        new(
            TpmAlgId.Sha256,
            WrappingAttributes,
            null,
            new RsaParms(
                new SymDefObject(),
                new SchemeOaep(TpmAlgId.Sha256),
                3072,
                0),
            new Tpm2bPublicKeyRsa());

    private static void ValidateSigningPublicArea(TpmPublic publicArea)
    {
        ArgumentNullException.ThrowIfNull(publicArea);
        if (publicArea.type != TpmAlgId.Ecc ||
            publicArea.nameAlg != TpmAlgId.Sha256 ||
            publicArea.objectAttributes != SigningAttributes ||
            publicArea.parameters is not EccParms ecc ||
            ecc.curveID != (EccCurve)0x0003 ||
            ecc.scheme is not SchemeEcdsa scheme ||
            scheme.hashAlg != TpmAlgId.Sha256 ||
            publicArea.unique is not EccPoint point ||
            point.x is not { Length: 32 } ||
            point.y is not { Length: 32 })
        {
            throw new CryptographicException("The created O-46 signing object is not the exact ECDSA P-256/SHA-256 object contract.");
        }
    }

    private static void ValidateWrappingPublicArea(TpmPublic publicArea)
    {
        ArgumentNullException.ThrowIfNull(publicArea);
        if (publicArea.type != TpmAlgId.Rsa ||
            publicArea.nameAlg != TpmAlgId.Sha256 ||
            publicArea.objectAttributes != WrappingAttributes ||
            publicArea.parameters is not RsaParms rsa ||
            rsa.keyBits != 3072 ||
            (rsa.exponent != 0 && rsa.exponent != 65537) ||
            rsa.scheme is not SchemeOaep scheme ||
            scheme.hashAlg != TpmAlgId.Sha256 ||
            publicArea.unique is not Tpm2bPublicKeyRsa modulus ||
            modulus.buffer is null ||
            modulus.buffer.Length != rsa.keyBits / 8)
        {
            throw new CryptographicException("The created O-46 wrapping object is not the exact RSA-3072/OAEP-SHA256 object contract.");
        }
    }

    private static TpmHandle CreatePersistentHandle(uint fullHandle)
    {
        if (fullHandle is not O46TpmPersistentObjectMetadata.SigningPersistentHandle and
            not O46TpmPersistentObjectMetadata.WrappingPersistentHandle)
            throw new UnauthorizedAccessException("O-46 may open only its two fixed persistent TPM handles.");
        return TpmHandle.Persistent(fullHandle & 0x00FFFFFFu);
    }

    private static void ValidateExpectedObjectName(ReadOnlySpan<byte> name)
    {
        if (name.Length != O46TpmPersistentObjectMetadata.TpmSha256NameLength ||
            name[0] != 0x00 || name[1] != 0x0B)
            throw new CryptographicException("The O-46 persistent TPM object Name must be the full SHA-256 Name.");
    }

    private static void ClearHandleAuth(TpmHandle handle)
    {
        var auth = handle.Auth;
        if (auth is not null)
            CryptographicOperations.ZeroMemory(auth);
        handle.SetAuth(new AuthValue());
    }

    private Tpm2 GetTpm() =>
        _tpm ?? throw new ObjectDisposedException(nameof(O46WindowsTssTpmProvisioningSession));

    private void ThrowIfDisposed() => _ = GetTpm();

    public void Dispose()
    {
        var tpm = Interlocked.Exchange(ref _tpm, null);
        if (tpm is null)
            return;

        foreach (var transient in _transientObjects.Values)
        {
            try { tpm.FlushContext(transient.Handle); }
            catch { }
            finally
            {
                ClearHandleAuth(transient.Handle);
                CryptographicOperations.ZeroMemory(transient.Name);
            }
        }
        _transientObjects.Clear();

        if (tpm.OwnerAuth?.AuthVal is { Length: > 0 } ownerAuth)
            CryptographicOperations.ZeroMemory(ownerAuth);
        tpm.OwnerAuth = new AuthValue();
        tpm.Dispose();
    }
}
