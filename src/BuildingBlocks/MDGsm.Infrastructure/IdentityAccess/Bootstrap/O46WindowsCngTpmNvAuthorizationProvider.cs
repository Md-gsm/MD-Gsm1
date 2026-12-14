using System.Buffers.Binary;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Runtime.Versioning;

namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

/// <summary>
/// Reads the pre-provisioned NV-index authorization envelope from the protected
/// O-46 Journal directory and unwraps it with the existing non-exportable TPM
/// CNG wrapping key. Runtime deliberately never exposes Owner authorization;
/// the separate Windows TBS source is restricted to local provisioning only.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class O46WindowsCngTpmNvAuthorizationProvider(
    O46WindowsCngJournalProtector protector,
    O46TpmNvCounterBinding binding,
    string journalDirectory,
    Guid installationId) : IO46TpmNvAuthorizationProvider
{
    private static readonly byte[] Magic = Encoding.ASCII.GetBytes("MDGO46NV");
    private const byte EnvelopeVersion = 1;
    private const int HeaderLength = 15;
    private const int MaximumEnvelopeBytes = 2048;

    private readonly O46WindowsCngJournalProtector _protector =
        protector ?? throw new ArgumentNullException(nameof(protector));
    private readonly O46TpmNvCounterBinding _binding =
        (binding ?? throw new ArgumentNullException(nameof(binding))).Validate();
    private readonly string _journalDirectory =
        Path.GetFullPath(journalDirectory ?? throw new ArgumentNullException(nameof(journalDirectory)));
    private readonly Guid _installationId = installationId != Guid.Empty
        ? installationId
        : throw new ArgumentException("The O-46 installation identifier is required.", nameof(installationId));

    public byte[] GetOwnerHierarchyAuthorization() =>
        throw new NotSupportedException("O-46 never uses TPM Owner-hierarchy authorization.");

    public byte[] GetNvIndexAuthorization(uint nvIndex)
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("O-46 TPM authorization is Windows-only.");
        if (_binding.AuthorizationMode != O46TpmNvAuthorizationMode.NvIndexAuthValue ||
            nvIndex != _binding.NvIndex)
        {
            throw new UnauthorizedAccessException("The requested TPM NV index is outside the pinned O-46 authorization binding.");
        }

        var expectedDirectory = Path.GetFullPath(Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
            "MD-Gsm", "IdentityAccess", "O46", "Journal", _installationId.ToString("N")));
        if (!string.Equals(_journalDirectory, expectedDirectory, StringComparison.OrdinalIgnoreCase))
            throw new UnauthorizedAccessException("The O-46 TPM authorization file is outside the fixed protected Journal directory.");

        var path = Path.Combine(_journalDirectory, "tpm-nv-auth.o46");
        var info = new FileInfo(path);
        if (!info.Exists || (info.Attributes & FileAttributes.ReparsePoint) != 0 ||
            info.Length is < HeaderLength or > MaximumEnvelopeBytes)
        {
            throw new CryptographicException("The pre-provisioned O-46 TPM authorization envelope is missing or invalid.");
        }

        var envelope = File.ReadAllBytes(path);
        byte[]? ciphertext = null;
        try
        {
            if (envelope.Length < HeaderLength ||
                !CryptographicOperations.FixedTimeEquals(envelope.AsSpan(0, Magic.Length), Magic) ||
                envelope[8] != EnvelopeVersion)
            {
                throw new CryptographicException("The O-46 TPM authorization envelope header is invalid.");
            }

            var storedIndex = BinaryPrimitives.ReadUInt32LittleEndian(envelope.AsSpan(9, sizeof(uint)));
            var ciphertextLength = BinaryPrimitives.ReadUInt16LittleEndian(envelope.AsSpan(13, sizeof(ushort)));
            if (storedIndex != _binding.NvIndex ||
                ciphertextLength != _protector.WrappingKeySizeBytes ||
                envelope.Length != HeaderLength + ciphertextLength)
            {
                throw new CryptographicException("The O-46 TPM authorization envelope does not match the pinned NV index or CNG key.");
            }

            ciphertext = envelope.AsSpan(HeaderLength, ciphertextLength).ToArray();
            return _protector.UnwrapProvisionedSecret(ciphertext);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(envelope);
            if (ciphertext is not null)
                CryptographicOperations.ZeroMemory(ciphertext);
        }
    }

    /// <summary>
    /// Creates the fixed binary envelope for a separate, explicitly authorized
    /// local maintenance provisioner. The plaintext is never written to disk.
    /// </summary>
    internal byte[] CreateEnvelopeForProvisioning(ReadOnlySpan<byte> authorization)
    {
        if (authorization.Length is < 16 or > 64)
            throw new ArgumentOutOfRangeException(nameof(authorization));

        var ciphertext = _protector.WrapProvisionedSecret(authorization);
        try
        {
            var envelope = new byte[HeaderLength + ciphertext.Length];
            Magic.CopyTo(envelope, 0);
            envelope[8] = EnvelopeVersion;
            BinaryPrimitives.WriteUInt32LittleEndian(envelope.AsSpan(9, sizeof(uint)), _binding.NvIndex);
            BinaryPrimitives.WriteUInt16LittleEndian(envelope.AsSpan(13, sizeof(ushort)), checked((ushort)ciphertext.Length));
            ciphertext.CopyTo(envelope, HeaderLength);
            return envelope;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(ciphertext);
        }
    }
}
