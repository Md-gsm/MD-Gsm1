using System.Buffers.Binary;
using System.Security.Cryptography;

namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

public enum O46TpmProvisioningStage : byte
{
    Prepared = 1,
    ObjectsPrepared = 2,
    SigningObjectPersisted = 3,
    WrappingObjectPersisted = 4,
    NvCounterBound = 5,
    MetadataCommitted = 6
}

/// <summary>
/// Durable, versioned intent for the one-time O-46 TPM provisioning state
/// machine. Both transient object Names are committed before the first
/// EvictControl, so a lost acknowledgement can be reconciled without guessing
/// whether an occupied persistent handle belongs to this installation.
/// Owner-hierarchy authorization is never represented by this type.
/// </summary>
public sealed class O46TpmProvisioningIntent : IDisposable
{
    private static readonly byte[] Magic = "MDGO46PI"u8.ToArray();
    public const byte CurrentVersion = 2;
    public const int NameLength = O46TpmPersistentObjectMetadata.TpmSha256NameLength;
    public const int AuthValueLength = O46TpmPersistentObjectMetadata.AuthValueLength;
    public const int EncodedLength =
        8 + 1 + 16 + 16 + 1 + sizeof(uint) + sizeof(uint) +
        sizeof(ulong) + NameLength + NameLength + NameLength +
        AuthValueLength + AuthValueLength + AuthValueLength;

    private readonly byte[] _signingAuth;
    private readonly byte[] _wrappingAuth;
    private readonly byte[] _nvAuth;
    private readonly byte[] _signingName;
    private readonly byte[] _wrappingName;
    private readonly byte[] _nvName;
    private int _disposed;

    private O46TpmProvisioningIntent(
        Guid installationId,
        Guid provisioningId,
        O46TpmProvisioningStage stage,
        uint nvIndex,
        uint nvAttributes,
        ulong nvCounterBaseline,
        byte[] signingName,
        byte[] wrappingName,
        byte[] nvName,
        byte[] signingAuth,
        byte[] wrappingAuth,
        byte[] nvAuth)
    {
        InstallationId = installationId;
        ProvisioningId = provisioningId;
        Stage = stage;
        NvIndex = nvIndex;
        NvAttributes = nvAttributes;
        NvCounterBaseline = nvCounterBaseline;
        _signingName = signingName;
        _wrappingName = wrappingName;
        _nvName = nvName;
        _signingAuth = signingAuth;
        _wrappingAuth = wrappingAuth;
        _nvAuth = nvAuth;
    }

    public Guid InstallationId { get; }
    public Guid ProvisioningId { get; }
    public O46TpmProvisioningStage Stage { get; }
    public uint NvIndex { get; }
    public uint NvAttributes { get; }
    public ulong NvCounterBaseline { get; }

    public static O46TpmProvisioningIntent Create(
        Guid installationId,
        O46TpmNvCounterBinding nvBinding)
    {
        ArgumentNullException.ThrowIfNull(nvBinding);
        nvBinding.Validate();
        if (installationId == Guid.Empty)
            throw new ArgumentException("The O-46 InstallationId is required.", nameof(installationId));
        if (nvBinding.AuthorizationMode != O46TpmNvAuthorizationMode.NvIndexAuthValue)
            throw new ArgumentException(
                "O-46 provisioning intent must bind a dedicated NV-index AuthValue; Owner authorization is provisioner-only.",
                nameof(nvBinding));

        var signingAuth = RandomNumberGenerator.GetBytes(AuthValueLength);
        var wrappingAuth = RandomNumberGenerator.GetBytes(AuthValueLength);
        var nvAuth = RandomNumberGenerator.GetBytes(AuthValueLength);
        var signingName = new byte[NameLength];
        var wrappingName = new byte[NameLength];
        var nvName = new byte[NameLength];
        try
        {
            var intent = new O46TpmProvisioningIntent(
                installationId,
                Guid.CreateVersion7(),
                O46TpmProvisioningStage.Prepared,
                nvBinding.NvIndex,
                nvBinding.ExpectedAttributes,
                0,
                signingName,
                wrappingName,
                nvName,
                signingAuth,
                wrappingAuth,
                nvAuth);
            intent.Validate(nvBinding, installationId);
            return intent;
        }
        catch
        {
            CryptographicOperations.ZeroMemory(signingName);
            CryptographicOperations.ZeroMemory(wrappingName);
            CryptographicOperations.ZeroMemory(nvName);
            CryptographicOperations.ZeroMemory(signingAuth);
            CryptographicOperations.ZeroMemory(wrappingAuth);
            CryptographicOperations.ZeroMemory(nvAuth);
            throw;
        }
    }

    public byte[] CopySigningAuthValue()
    {
        ThrowIfDisposed();
        return _signingAuth.ToArray();
    }

    public byte[] CopyWrappingAuthValue()
    {
        ThrowIfDisposed();
        return _wrappingAuth.ToArray();
    }

    public byte[] CopyNvAuthValue()
    {
        ThrowIfDisposed();
        return _nvAuth.ToArray();
    }

    public byte[] CopySigningName()
    {
        ThrowIfDisposed();
        return _signingName.ToArray();
    }

    public byte[] CopyWrappingName()
    {
        ThrowIfDisposed();
        return _wrappingName.ToArray();
    }

    public byte[] CopyNvName()
    {
        ThrowIfDisposed();
        return _nvName.ToArray();
    }

    /// <summary>
    /// Commits both names returned for the transient CreatePrimary objects
    /// before either persistent handle is mutated. This closes the crash window
    /// between TPM2_EvictControl and persistence of its acknowledgement.
    /// </summary>
    public O46TpmProvisioningIntent BindTransientObjectNames(
        O46TpmNvCounterBinding binding,
        ReadOnlySpan<byte> signingName,
        ReadOnlySpan<byte> wrappingName)
    {
        ThrowIfDisposed();
        ValidateBinding(binding);
        if (Stage != O46TpmProvisioningStage.Prepared)
            throw new InvalidOperationException("TPM object Names may only be bound to a fresh O-46 Prepared intent.");

        ValidateTpmName(signingName, "signing");
        ValidateTpmName(wrappingName, "wrapping");
        if (CryptographicOperations.FixedTimeEquals(signingName, wrappingName))
            throw new CryptographicException("O-46 signing and wrapping TPM objects must have distinct Names.");

        var signingNameCopy = signingName.ToArray();
        var wrappingNameCopy = wrappingName.ToArray();
        var nvNameCopy = _nvName.ToArray();
        byte[]? signingAuthCopy = null;
        byte[]? wrappingAuthCopy = null;
        byte[]? nvAuthCopy = null;
        var ownershipTransferred = false;

        try
        {
            signingAuthCopy = _signingAuth.ToArray();
            wrappingAuthCopy = _wrappingAuth.ToArray();
            nvAuthCopy = _nvAuth.ToArray();
            var result = new O46TpmProvisioningIntent(
                InstallationId,
                ProvisioningId,
                O46TpmProvisioningStage.ObjectsPrepared,
                NvIndex,
                NvAttributes,
                0,
                signingNameCopy,
                wrappingNameCopy,
                nvNameCopy,
                signingAuthCopy,
                wrappingAuthCopy,
                nvAuthCopy);

            try
            {
                result.Validate(binding, InstallationId);
                ownershipTransferred = true;
                return result;
            }
            catch
            {
                result.Dispose();
                throw;
            }
        }
        finally
        {
            if (!ownershipTransferred)
            {
                CryptographicOperations.ZeroMemory(signingNameCopy);
                CryptographicOperations.ZeroMemory(wrappingNameCopy);
                CryptographicOperations.ZeroMemory(nvNameCopy);
                if (signingAuthCopy is not null) CryptographicOperations.ZeroMemory(signingAuthCopy);
                if (wrappingAuthCopy is not null) CryptographicOperations.ZeroMemory(wrappingAuthCopy);
                if (nvAuthCopy is not null) CryptographicOperations.ZeroMemory(nvAuthCopy);
            }
        }
    }

    /// <summary>
    /// Advances exactly one state after the corresponding physical TPM state
    /// has been read back. Signing/wrapping acknowledgements carry no new Name:
    /// their Names were durably committed in ObjectsPrepared before EvictControl.
    /// </summary>
    public O46TpmProvisioningIntent Advance(
        O46TpmProvisioningStage nextStage,
        O46TpmNvCounterBinding binding,
        ReadOnlySpan<byte> actualTpmName = default,
        ulong nvCounterBaseline = 0)
    {
        ThrowIfDisposed();
        ValidateBinding(binding);
        if ((byte)nextStage != (byte)Stage + 1)
            throw new InvalidOperationException("O-46 provisioning intent stages must advance exactly one step.");
        if (nextStage != O46TpmProvisioningStage.NvCounterBound && nvCounterBaseline != 0)
            throw new ArgumentException("Only the NvCounterBound transition can commit a raw TPM counter baseline.", nameof(nvCounterBaseline));

        var signingName = _signingName.ToArray();
        var wrappingName = _wrappingName.ToArray();
        var nvName = _nvName.ToArray();
        byte[]? signingAuth = null;
        byte[]? wrappingAuth = null;
        byte[]? nvAuth = null;
        var ownershipTransferred = false;

        try
        {
            switch (nextStage)
            {
                case O46TpmProvisioningStage.SigningObjectPersisted:
                    RequireNoName(actualTpmName);
                    ValidateTpmName(signingName, "signing");
                    break;
                case O46TpmProvisioningStage.WrappingObjectPersisted:
                    RequireNoName(actualTpmName);
                    ValidateTpmName(wrappingName, "wrapping");
                    break;
                case O46TpmProvisioningStage.NvCounterBound:
                    ValidateTpmName(actualTpmName, "NV counter");
                    if (nvCounterBaseline == 0)
                        throw new CryptographicException("The O-46 NV counter baseline must be the actual non-zero raw TPM value after initialization.");
                    var expectedName = binding.DecodeExpectedName();
                    try
                    {
                        if (!CryptographicOperations.FixedTimeEquals(actualTpmName, expectedName))
                            throw new CryptographicException("The defined O-46 NV counter Name differs from the pre-pinned NV binding.");
                    }
                    finally
                    {
                        CryptographicOperations.ZeroMemory(expectedName);
                    }
                    actualTpmName.CopyTo(nvName);
                    break;
                case O46TpmProvisioningStage.MetadataCommitted:
                    RequireNoName(actualTpmName);
                    if (nvCounterBaseline != 0)
                        throw new ArgumentException("MetadataCommitted preserves the previous NV baseline and does not accept a replacement.", nameof(nvCounterBaseline));
                    break;
                default:
                    throw new ArgumentOutOfRangeException(nameof(nextStage));
            }

            signingAuth = _signingAuth.ToArray();
            wrappingAuth = _wrappingAuth.ToArray();
            nvAuth = _nvAuth.ToArray();
            var result = new O46TpmProvisioningIntent(
                InstallationId,
                ProvisioningId,
                nextStage,
                NvIndex,
                NvAttributes,
                nextStage == O46TpmProvisioningStage.NvCounterBound
                    ? nvCounterBaseline
                    : NvCounterBaseline,
                signingName,
                wrappingName,
                nvName,
                signingAuth,
                wrappingAuth,
                nvAuth);

            try
            {
                result.Validate(binding, InstallationId);
                ownershipTransferred = true;
                return result;
            }
            catch
            {
                result.Dispose();
                throw;
            }
        }
        finally
        {
            if (!ownershipTransferred)
            {
                CryptographicOperations.ZeroMemory(signingName);
                CryptographicOperations.ZeroMemory(wrappingName);
                CryptographicOperations.ZeroMemory(nvName);
                if (signingAuth is not null) CryptographicOperations.ZeroMemory(signingAuth);
                if (wrappingAuth is not null) CryptographicOperations.ZeroMemory(wrappingAuth);
                if (nvAuth is not null) CryptographicOperations.ZeroMemory(nvAuth);
            }
        }
    }

    public void Validate(O46TpmNvCounterBinding binding, Guid expectedInstallationId)
    {
        ThrowIfDisposed();
        ValidateBinding(binding);

        if (InstallationId != expectedInstallationId)
            throw new CryptographicException("O-46 provisioning intent is not bound to the exact InstallationId.");

        ValidateShape();

        if (Stage >= O46TpmProvisioningStage.NvCounterBound)
        {
            var expectedNvName = binding.DecodeExpectedName();
            try
            {
                if (!CryptographicOperations.FixedTimeEquals(_nvName, expectedNvName))
                    throw new CryptographicException("O-46 provisioning intent NV Name differs from the pinned NV binding.");
            }
            finally
            {
                CryptographicOperations.ZeroMemory(expectedNvName);
            }
        }
    }

    public byte[] Encode()
    {
        ThrowIfDisposed();
        ValidateShape();

        var encoded = new byte[EncodedLength];
        var offset = 0;
        Magic.CopyTo(encoded, offset);
        offset += Magic.Length;
        encoded[offset++] = CurrentVersion;
        InstallationId.TryWriteBytes(encoded.AsSpan(offset, 16));
        offset += 16;
        ProvisioningId.TryWriteBytes(encoded.AsSpan(offset, 16));
        offset += 16;
        encoded[offset++] = (byte)Stage;
        BinaryPrimitives.WriteUInt32BigEndian(encoded.AsSpan(offset, sizeof(uint)), NvIndex);
        offset += sizeof(uint);
        BinaryPrimitives.WriteUInt32BigEndian(encoded.AsSpan(offset, sizeof(uint)), NvAttributes);
        offset += sizeof(uint);
        BinaryPrimitives.WriteUInt64BigEndian(encoded.AsSpan(offset, sizeof(ulong)), NvCounterBaseline);
        offset += sizeof(ulong);
        _signingName.CopyTo(encoded, offset);
        offset += NameLength;
        _wrappingName.CopyTo(encoded, offset);
        offset += NameLength;
        _nvName.CopyTo(encoded, offset);
        offset += NameLength;
        _signingAuth.CopyTo(encoded, offset);
        offset += AuthValueLength;
        _wrappingAuth.CopyTo(encoded, offset);
        offset += AuthValueLength;
        _nvAuth.CopyTo(encoded, offset);
        offset += AuthValueLength;

        if (offset != encoded.Length)
        {
            CryptographicOperations.ZeroMemory(encoded);
            throw new InvalidOperationException("O-46 provisioning intent encoder produced an invalid length.");
        }
        return encoded;
    }

    public static O46TpmProvisioningIntent Decode(
        ReadOnlySpan<byte> encoded,
        Guid expectedInstallationId,
        O46TpmNvCounterBinding binding)
    {
        ArgumentNullException.ThrowIfNull(binding);
        ValidateBinding(binding);
        if (expectedInstallationId == Guid.Empty)
            throw new ArgumentException("The O-46 InstallationId is required.", nameof(expectedInstallationId));
        if (encoded.Length != EncodedLength ||
            !CryptographicOperations.FixedTimeEquals(encoded[..Magic.Length], Magic) ||
            encoded[8] != CurrentVersion)
            throw new InvalidDataException("O-46 provisioning intent header/version/length is invalid.");

        byte[]? signingName = null;
        byte[]? wrappingName = null;
        byte[]? nvName = null;
        byte[]? signingAuth = null;
        byte[]? wrappingAuth = null;
        byte[]? nvAuth = null;
        var ownershipTransferred = false;

        try
        {
            var offset = 9;
            var installationId = new Guid(encoded.Slice(offset, 16));
            offset += 16;
            var provisioningId = new Guid(encoded.Slice(offset, 16));
            offset += 16;
            var stage = (O46TpmProvisioningStage)encoded[offset++];
            var nvIndex = BinaryPrimitives.ReadUInt32BigEndian(encoded.Slice(offset, sizeof(uint)));
            offset += sizeof(uint);
            var nvAttributes = BinaryPrimitives.ReadUInt32BigEndian(encoded.Slice(offset, sizeof(uint)));
            offset += sizeof(uint);
            var nvCounterBaseline = BinaryPrimitives.ReadUInt64BigEndian(encoded.Slice(offset, sizeof(ulong)));
            offset += sizeof(ulong);
            signingName = encoded.Slice(offset, NameLength).ToArray();
            offset += NameLength;
            wrappingName = encoded.Slice(offset, NameLength).ToArray();
            offset += NameLength;
            nvName = encoded.Slice(offset, NameLength).ToArray();
            offset += NameLength;
            signingAuth = encoded.Slice(offset, AuthValueLength).ToArray();
            offset += AuthValueLength;
            wrappingAuth = encoded.Slice(offset, AuthValueLength).ToArray();
            offset += AuthValueLength;
            nvAuth = encoded.Slice(offset, AuthValueLength).ToArray();
            offset += AuthValueLength;

            if (offset != encoded.Length)
                throw new InvalidDataException("O-46 provisioning intent has trailing bytes.");

            var result = new O46TpmProvisioningIntent(
                installationId, provisioningId, stage, nvIndex, nvAttributes,
                nvCounterBaseline,
                signingName, wrappingName, nvName, signingAuth, wrappingAuth, nvAuth);
            ownershipTransferred = true;
            try
            {
                result.Validate(binding, expectedInstallationId);
                return result;
            }
            catch
            {
                result.Dispose();
                throw;
            }
        }
        finally
        {
            if (!ownershipTransferred)
            {
                if (signingName is not null) CryptographicOperations.ZeroMemory(signingName);
                if (wrappingName is not null) CryptographicOperations.ZeroMemory(wrappingName);
                if (nvName is not null) CryptographicOperations.ZeroMemory(nvName);
                if (signingAuth is not null) CryptographicOperations.ZeroMemory(signingAuth);
                if (wrappingAuth is not null) CryptographicOperations.ZeroMemory(wrappingAuth);
                if (nvAuth is not null) CryptographicOperations.ZeroMemory(nvAuth);
            }
        }
    }

    private void ValidateShape()
    {
        if (InstallationId == Guid.Empty ||
            ProvisioningId == Guid.Empty ||
            !Enum.IsDefined(Stage) ||
            Stage is < O46TpmProvisioningStage.Prepared or > O46TpmProvisioningStage.MetadataCommitted ||
            NvIndex is 0 or > 0x00FFFFFF ||
            NvAttributes == 0 ||
            (Stage < O46TpmProvisioningStage.NvCounterBound && NvCounterBaseline != 0) ||
            (Stage >= O46TpmProvisioningStage.NvCounterBound && NvCounterBaseline == 0) ||
            _signingAuth.Length != AuthValueLength ||
            _wrappingAuth.Length != AuthValueLength ||
            _nvAuth.Length != AuthValueLength)
            throw new InvalidDataException("O-46 provisioning intent identity, stage or NV contract is invalid.");

        var objectsPrepared = Stage >= O46TpmProvisioningStage.ObjectsPrepared;
        ValidateOptionalName(_signingName, objectsPrepared, "signing");
        ValidateOptionalName(_wrappingName, objectsPrepared, "wrapping");
        ValidateOptionalName(_nvName, Stage >= O46TpmProvisioningStage.NvCounterBound, "NV");

        if (objectsPrepared && CryptographicOperations.FixedTimeEquals(_signingName, _wrappingName))
            throw new CryptographicException("O-46 signing and wrapping TPM object Names must be distinct.");

        if (CryptographicOperations.FixedTimeEquals(_signingAuth, _wrappingAuth) ||
            CryptographicOperations.FixedTimeEquals(_signingAuth, _nvAuth) ||
            CryptographicOperations.FixedTimeEquals(_wrappingAuth, _nvAuth))
            throw new CryptographicException("O-46 provisioned TPM AuthValues must be independent.");
    }

    private static void ValidateBinding(O46TpmNvCounterBinding binding)
    {
        ArgumentNullException.ThrowIfNull(binding);
        binding.Validate();
        if (binding.AuthorizationMode != O46TpmNvAuthorizationMode.NvIndexAuthValue)
            throw new ArgumentException(
                "O-46 TPM provisioning must bind a dedicated NV-index AuthValue.",
                nameof(binding));
    }

    private static void RequireNoName(ReadOnlySpan<byte> actualTpmName)
    {
        if (!actualTpmName.IsEmpty)
            throw new ArgumentException("This O-46 provisioning transition does not accept a TPM Name.", nameof(actualTpmName));
    }

    private static void ValidateOptionalName(ReadOnlySpan<byte> name, bool required, string label)
    {
        if (!required)
        {
            if (name.Length != NameLength || name.IndexOfAnyExcept((byte)0) >= 0)
                throw new InvalidDataException($"O-46 {label} Name must remain absent before its TPM persistence phase.");
            return;
        }
        ValidateTpmName(name, label);
    }

    private static void ValidateTpmName(ReadOnlySpan<byte> name, string label)
    {
        if (name.Length != NameLength || name[0] != 0x00 || name[1] != 0x0B)
            throw new InvalidDataException($"O-46 {label} TPM Name must be the exact SHA-256 Name form.");
    }

    private void ThrowIfDisposed() =>
        ObjectDisposedException.ThrowIf(Volatile.Read(ref _disposed) != 0, this);

    public void Dispose()
    {
        if (Interlocked.Exchange(ref _disposed, 1) != 0)
            return;
        CryptographicOperations.ZeroMemory(_signingName);
        CryptographicOperations.ZeroMemory(_wrappingName);
        CryptographicOperations.ZeroMemory(_nvName);
        CryptographicOperations.ZeroMemory(_signingAuth);
        CryptographicOperations.ZeroMemory(_wrappingAuth);
        CryptographicOperations.ZeroMemory(_nvAuth);
    }
}
