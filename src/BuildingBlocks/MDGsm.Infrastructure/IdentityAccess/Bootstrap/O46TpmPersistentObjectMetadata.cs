using System.Buffers.Binary;
using System.Security.Cryptography;

namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

/// <summary>
/// Validated in-memory view of the single O-46 TPM authorization metadata
/// payload. The instance owns every authorization byte array and must be
/// disposed immediately after provisioning or one Runtime TPM operation.
/// </summary>
public sealed class O46TpmPersistentObjectMetadata : IDisposable
{
    private static readonly byte[] Magic = "MDGO46TM"u8.ToArray();
    public const byte CurrentVersion = 2;
    public const uint SigningPersistentHandle = 0x81004610;
    public const uint WrappingPersistentHandle = 0x81004611;
    public const int TpmSha256NameLength = 34;
    public const int AuthValueLength = 32;

    private readonly byte[] _signingName;
    private readonly byte[] _wrappingName;
    private readonly byte[] _nvName;
    private byte[]? _signingAuthValue;
    private byte[]? _wrappingAuthValue;
    private byte[]? _nvAuthValue;
    private int _disposed;

    private O46TpmPersistentObjectMetadata(
        Guid installationId,
        byte[] signingName,
        byte[] signingAuthValue,
        byte[] wrappingName,
        byte[] wrappingAuthValue,
        uint nvIndex,
        byte[] nvName,
        uint nvAttributes,
        ulong nvCounterBaseline,
        byte[] nvAuthValue)
    {
        InstallationId = installationId;
        _signingName = signingName;
        _signingAuthValue = signingAuthValue;
        _wrappingName = wrappingName;
        _wrappingAuthValue = wrappingAuthValue;
        NvIndex = nvIndex;
        _nvName = nvName;
        NvAttributes = nvAttributes;
        NvCounterBaseline = nvCounterBaseline;
        _nvAuthValue = nvAuthValue;
    }

    public Guid InstallationId { get; }
    public uint SigningHandle => SigningPersistentHandle;
    internal ReadOnlySpan<byte> SigningName => _signingName;
    public uint WrappingHandle => WrappingPersistentHandle;
    internal ReadOnlySpan<byte> WrappingName => _wrappingName;
    public uint NvIndex { get; }
    internal ReadOnlySpan<byte> NvName => _nvName;
    public uint NvAttributes { get; }
    public ulong NvCounterBaseline { get; }

    /// <summary>
    /// Creates a validated in-memory metadata object from Provisioner output.
    /// Input spans are copied; caller-owned input buffers remain caller-owned.
    /// </summary>
    public static O46TpmPersistentObjectMetadata Create(
        Guid installationId,
        ReadOnlySpan<byte> signingName,
        ReadOnlySpan<byte> signingAuthValue,
        ReadOnlySpan<byte> wrappingName,
        ReadOnlySpan<byte> wrappingAuthValue,
        O46TpmNvCounterBinding nvBinding,
        ulong nvCounterBaseline,
        ReadOnlySpan<byte> nvAuthValue)
    {
        ArgumentNullException.ThrowIfNull(nvBinding);
        nvBinding.Validate();

        // Resolve and validate the binding before copying any AuthValue. Every
        // allocated copy below is either transferred to the disposable metadata
        // owner or zeroed in this method's finally block.
        var nvName = nvBinding.DecodeExpectedName();
        byte[]? signingNameCopy = null;
        byte[]? signingAuthCopy = null;
        byte[]? wrappingNameCopy = null;
        byte[]? wrappingAuthCopy = null;
        byte[]? nvAuthCopy = null;
        var ownershipTransferred = false;

        try
        {
            signingNameCopy = signingName.ToArray();
            signingAuthCopy = signingAuthValue.ToArray();
            wrappingNameCopy = wrappingName.ToArray();
            wrappingAuthCopy = wrappingAuthValue.ToArray();
            nvAuthCopy = nvAuthValue.ToArray();

            var value = new O46TpmPersistentObjectMetadata(
                installationId,
                signingNameCopy,
                signingAuthCopy,
                wrappingNameCopy,
                wrappingAuthCopy,
                nvBinding.NvIndex,
                nvName,
                nvBinding.ExpectedAttributes,
                nvCounterBaseline,
                nvAuthCopy);

            ownershipTransferred = true;
            try
            {
                value.Validate(nvBinding, installationId);
                return value;
            }
            catch
            {
                value.Dispose();
                throw;
            }
        }
        finally
        {
            if (!ownershipTransferred)
            {
                if (signingNameCopy is not null) CryptographicOperations.ZeroMemory(signingNameCopy);
                if (signingAuthCopy is not null) CryptographicOperations.ZeroMemory(signingAuthCopy);
                if (wrappingNameCopy is not null) CryptographicOperations.ZeroMemory(wrappingNameCopy);
                if (wrappingAuthCopy is not null) CryptographicOperations.ZeroMemory(wrappingAuthCopy);
                if (nvAuthCopy is not null) CryptographicOperations.ZeroMemory(nvAuthCopy);
                CryptographicOperations.ZeroMemory(nvName);
            }
        }
    }

    /// <summary>
    /// Encodes the fixed binary metadata format for the DPAPI LocalMachine
    /// envelope. The returned array contains plaintext secrets and must be
    /// zeroed by the caller after ProtectedData.Protect completes.
    /// </summary>
    public byte[] EncodeForProvisioning()
    {
        ThrowIfDisposed();
        ValidateShape();

        var length = 9 + 16 +
            sizeof(uint) + TpmSha256NameLength + 1 + AuthValueLength +
            sizeof(uint) + TpmSha256NameLength + 1 + AuthValueLength +
            sizeof(uint) + TpmSha256NameLength + sizeof(uint) + sizeof(ulong) + 1 + AuthValueLength;
        var encoded = new byte[length];
        var offset = 0;

        Magic.CopyTo(encoded, offset);
        offset += Magic.Length;
        encoded[offset++] = CurrentVersion;
        InstallationId.TryWriteBytes(encoded.AsSpan(offset, 16));
        offset += 16;

        BinaryPrimitives.WriteUInt32BigEndian(encoded.AsSpan(offset, sizeof(uint)), SigningHandle);
        offset += sizeof(uint);
        SigningName.CopyTo(encoded.AsSpan(offset, TpmSha256NameLength));
        offset += TpmSha256NameLength;
        encoded[offset++] = AuthValueLength;
        (_signingAuthValue ?? throw new ObjectDisposedException(nameof(O46TpmPersistentObjectMetadata)))
            .AsSpan().CopyTo(encoded.AsSpan(offset, AuthValueLength));
        offset += AuthValueLength;

        BinaryPrimitives.WriteUInt32BigEndian(encoded.AsSpan(offset, sizeof(uint)), WrappingHandle);
        offset += sizeof(uint);
        WrappingName.CopyTo(encoded.AsSpan(offset, TpmSha256NameLength));
        offset += TpmSha256NameLength;
        encoded[offset++] = AuthValueLength;
        (_wrappingAuthValue ?? throw new ObjectDisposedException(nameof(O46TpmPersistentObjectMetadata)))
            .AsSpan().CopyTo(encoded.AsSpan(offset, AuthValueLength));
        offset += AuthValueLength;

        BinaryPrimitives.WriteUInt32BigEndian(encoded.AsSpan(offset, sizeof(uint)), NvIndex);
        offset += sizeof(uint);
        NvName.CopyTo(encoded.AsSpan(offset, TpmSha256NameLength));
        offset += TpmSha256NameLength;
        BinaryPrimitives.WriteUInt32BigEndian(encoded.AsSpan(offset, sizeof(uint)), NvAttributes);
        offset += sizeof(uint);
        BinaryPrimitives.WriteUInt64BigEndian(encoded.AsSpan(offset, sizeof(ulong)), NvCounterBaseline);
        offset += sizeof(ulong);
        encoded[offset++] = AuthValueLength;
        (_nvAuthValue ?? throw new ObjectDisposedException(nameof(O46TpmPersistentObjectMetadata)))
            .AsSpan().CopyTo(encoded.AsSpan(offset, AuthValueLength));

        return encoded;
    }

    /// <summary>
    /// Decodes and validates the exact O-46 metadata contract. Any partial,
    /// extra, mismatched, or non-canonical field is rejected.
    /// </summary>
    public static O46TpmPersistentObjectMetadata Decode(
        ReadOnlySpan<byte> encoded,
        Guid expectedInstallationId,
        O46TpmNvCounterBinding nvBinding)
    {
        ArgumentNullException.ThrowIfNull(nvBinding);
        if (expectedInstallationId == Guid.Empty)
            throw new ArgumentException("The O-46 InstallationId is required.", nameof(expectedInstallationId));
        nvBinding.Validate();

        if (encoded.Length != ExpectedEncodedLength ||
            !CryptographicOperations.FixedTimeEquals(encoded[..Magic.Length], Magic) ||
            encoded[8] != CurrentVersion)
        {
            throw new InvalidDataException("The O-46 TPM metadata magic, version or exact payload length is invalid.");
        }

        byte[]? signingName = null;
        byte[]? signingAuth = null;
        byte[]? wrappingName = null;
        byte[]? wrappingAuth = null;
        byte[]? nvName = null;
        byte[]? nvAuth = null;
        var ownershipTransferred = false;

        try
        {
            var offset = 9;
            var installationId = new Guid(encoded.Slice(offset, 16));
            offset += 16;
            var signingHandle = BinaryPrimitives.ReadUInt32BigEndian(encoded.Slice(offset, sizeof(uint)));
            offset += sizeof(uint);
            signingName = encoded.Slice(offset, TpmSha256NameLength).ToArray();
            offset += TpmSha256NameLength;
            var signingAuthLength = encoded[offset++];
            if (signingAuthLength != AuthValueLength)
                throw new InvalidDataException("The O-46 signing key AuthValue has an invalid length.");
            signingAuth = encoded.Slice(offset, signingAuthLength).ToArray();
            offset += signingAuthLength;

            var wrappingHandle = BinaryPrimitives.ReadUInt32BigEndian(encoded.Slice(offset, sizeof(uint)));
            offset += sizeof(uint);
            wrappingName = encoded.Slice(offset, TpmSha256NameLength).ToArray();
            offset += TpmSha256NameLength;
            var wrappingAuthLength = encoded[offset++];
            if (wrappingAuthLength != AuthValueLength)
                throw new InvalidDataException("The O-46 wrapping key AuthValue has an invalid length.");
            wrappingAuth = encoded.Slice(offset, wrappingAuthLength).ToArray();
            offset += wrappingAuthLength;

            var nvIndex = BinaryPrimitives.ReadUInt32BigEndian(encoded.Slice(offset, sizeof(uint)));
            offset += sizeof(uint);
            nvName = encoded.Slice(offset, TpmSha256NameLength).ToArray();
            offset += TpmSha256NameLength;
            var nvAttributes = BinaryPrimitives.ReadUInt32BigEndian(encoded.Slice(offset, sizeof(uint)));
            offset += sizeof(uint);
            var nvCounterBaseline = BinaryPrimitives.ReadUInt64BigEndian(encoded.Slice(offset, sizeof(ulong)));
            offset += sizeof(ulong);
            var nvAuthLength = encoded[offset++];
            if (nvAuthLength != AuthValueLength)
                throw new InvalidDataException("The O-46 NV-index AuthValue has an invalid length.");
            nvAuth = encoded.Slice(offset, nvAuthLength).ToArray();
            offset += nvAuthLength;

            if (offset != encoded.Length)
                throw new InvalidDataException("The O-46 TPM metadata decoder did not consume the exact payload.");

            var result = new O46TpmPersistentObjectMetadata(
                installationId, signingName, signingAuth, wrappingName, wrappingAuth,
                nvIndex, nvName, nvAttributes, nvCounterBaseline, nvAuth);
            ownershipTransferred = true;

            try
            {
                if (signingHandle != SigningPersistentHandle ||
                    wrappingHandle != WrappingPersistentHandle)
                {
                    throw new InvalidDataException("The O-46 TPM metadata uses persistent handles outside the fixed reserved pair.");
                }

                result.Validate(nvBinding, expectedInstallationId);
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
            // Before ownership transfer, malformed payloads can still contain
            // copied AuthValues. Clear every allocated copy on every failure.
            if (!ownershipTransferred)
            {
                if (signingName is not null) CryptographicOperations.ZeroMemory(signingName);
                if (signingAuth is not null) CryptographicOperations.ZeroMemory(signingAuth);
                if (wrappingName is not null) CryptographicOperations.ZeroMemory(wrappingName);
                if (wrappingAuth is not null) CryptographicOperations.ZeroMemory(wrappingAuth);
                if (nvName is not null) CryptographicOperations.ZeroMemory(nvName);
                if (nvAuth is not null) CryptographicOperations.ZeroMemory(nvAuth);
            }
        }
    }

    public byte[] CopySigningAuthValue() => CopySecret(_signingAuthValue);
    public byte[] CopyWrappingAuthValue() => CopySecret(_wrappingAuthValue);
    public byte[] CopyNvAuthValue() => CopySecret(_nvAuthValue);

    public void Validate(O46TpmNvCounterBinding nvBinding, Guid expectedInstallationId)
    {
        ThrowIfDisposed();
        ArgumentNullException.ThrowIfNull(nvBinding);
        nvBinding.Validate();

        var expectedNvName = nvBinding.DecodeExpectedName();
        try
        {
            if (InstallationId == Guid.Empty || InstallationId != expectedInstallationId ||
                NvIndex != nvBinding.NvIndex ||
                NvAttributes != nvBinding.ExpectedAttributes ||
                NvCounterBaseline == 0 ||
                !CryptographicOperations.FixedTimeEquals(_nvName, expectedNvName))
            {
                throw new CryptographicException(
                    "The O-46 TPM metadata InstallationId or NV Name/Attributes do not match the pinned installation binding.");
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(expectedNvName);
        }

        ValidateName(_signingName, nameof(SigningName));
        ValidateName(_wrappingName, nameof(WrappingName));
        ValidateName(_nvName, nameof(NvName));

        var signingAuth = CopySecret(_signingAuthValue);
        var wrappingAuth = CopySecret(_wrappingAuthValue);
        var nvAuth = CopySecret(_nvAuthValue);
        try
        {
            if (CryptographicOperations.FixedTimeEquals(signingAuth, wrappingAuth) ||
                CryptographicOperations.FixedTimeEquals(signingAuth, nvAuth) ||
                CryptographicOperations.FixedTimeEquals(wrappingAuth, nvAuth))
            {
                throw new CryptographicException("O-46 TPM object and NV AuthValues must be independent random values.");
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(signingAuth);
            CryptographicOperations.ZeroMemory(wrappingAuth);
            CryptographicOperations.ZeroMemory(nvAuth);
        }
    }

    private void ValidateShape()
    {
        if (InstallationId == Guid.Empty || NvCounterBaseline == 0)
            throw new CryptographicException("The O-46 TPM metadata InstallationId or monotonic-counter baseline is invalid.");
        ValidateName(_signingName, nameof(SigningName));
        ValidateName(_wrappingName, nameof(WrappingName));
        ValidateName(_nvName, nameof(NvName));
        EnsureAuthLength(_signingAuthValue, nameof(_signingAuthValue));
        EnsureAuthLength(_wrappingAuthValue, nameof(_wrappingAuthValue));
        EnsureAuthLength(_nvAuthValue, nameof(_nvAuthValue));
    }

    private static void ValidateName(ReadOnlySpan<byte> name, string parameter)
    {
        if (name.Length != TpmSha256NameLength ||
            name[0] != 0x00 || name[1] != 0x0B)
        {
            throw new CryptographicException(
                $"The O-46 {parameter} must be a complete SHA-256 TPM Name (000B || 32-byte digest).");
        }
    }

    private static void EnsureAuthLength(byte[]? value, string parameter)
    {
        if (value is null || value.Length != AuthValueLength)
            throw new CryptographicException($"The O-46 {parameter} must be exactly {AuthValueLength} bytes.");
    }

    private static byte[] CopySecret(byte[]? value)
    {
        if (value is null)
            throw new ObjectDisposedException(nameof(O46TpmPersistentObjectMetadata));
        return value.ToArray();
    }

    private void ThrowIfDisposed() =>
        ObjectDisposedException.ThrowIf(Volatile.Read(ref _disposed) != 0, this);

    public const int ExpectedEncodedLength =
        9 + 16 +
        sizeof(uint) + TpmSha256NameLength + 1 + AuthValueLength +
        sizeof(uint) + TpmSha256NameLength + 1 + AuthValueLength +
        sizeof(uint) + TpmSha256NameLength + sizeof(uint) + sizeof(ulong) + 1 + AuthValueLength;

    public void Dispose()
    {
        if (Interlocked.Exchange(ref _disposed, 1) != 0)
            return;
        CryptographicOperations.ZeroMemory(_signingName);
        CryptographicOperations.ZeroMemory(_wrappingName);
        CryptographicOperations.ZeroMemory(_nvName);
        if (_signingAuthValue is not null) CryptographicOperations.ZeroMemory(_signingAuthValue);
        if (_wrappingAuthValue is not null) CryptographicOperations.ZeroMemory(_wrappingAuthValue);
        if (_nvAuthValue is not null) CryptographicOperations.ZeroMemory(_nvAuthValue);
        _signingAuthValue = null;
        _wrappingAuthValue = null;
        _nvAuthValue = null;
    }
}
