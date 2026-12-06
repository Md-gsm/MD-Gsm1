using System.Security.Cryptography;
using System.Runtime.Versioning;

namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

/// <summary>
/// Supplies only the pinned NV-index AuthValue to the existing Read/Increment
/// adapter and loads the bound signing/wrapping metadata for the TPM Journal
/// protector. Owner-hierarchy authorization is never persisted or exposed.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class O46WindowsDpapiTpmAuthProvider(
    IO46TpmMetadataSecretStore secretStore,
    O46TpmNvCounterBinding nvBinding,
    Guid installationId) : IO46TpmNvAuthorizationProvider, IO46TpmNvCounterBaselineProvider
{
    private readonly IO46TpmMetadataSecretStore _secretStore =
        secretStore ?? throw new ArgumentNullException(nameof(secretStore));
    private readonly O46TpmNvCounterBinding _nvBinding =
        (nvBinding ?? throw new ArgumentNullException(nameof(nvBinding))).Validate();
    private readonly Guid _installationId = installationId != Guid.Empty
        ? installationId
        : throw new ArgumentException("The O-46 InstallationId is required.", nameof(installationId));

    public byte[] GetOwnerHierarchyAuthorization() =>
        throw new NotSupportedException(
            "O-46 Storage Owner authorization is provisioning-only and must never be exposed to the Runtime NV adapter.");

    public byte[] GetNvIndexAuthorization(uint nvIndex)
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("O-46 TPM AuthValue retrieval requires Windows DPAPI and NTFS.");

        if (nvIndex != _nvBinding.NvIndex)
            throw new UnauthorizedAccessException("The requested TPM NV index does not match the fixed O-46 binding.");

        using var metadata = LoadMetadata();
        return metadata.CopyNvAuthValue();
    }

    public ulong GetInitialCounterBaseline(uint nvIndex)
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("O-46 TPM counter baseline retrieval requires Windows DPAPI and NTFS.");

        if (nvIndex != _nvBinding.NvIndex)
            throw new UnauthorizedAccessException("The requested TPM NV index does not match the fixed O-46 binding.");

        using var metadata = LoadMetadata();
        if (metadata.NvCounterBaseline == 0)
            throw new CryptographicException("The O-46 runtime TPM NV counter baseline is absent.");
        return metadata.NvCounterBaseline;
    }

    /// <summary>
    /// Loads and validates the full metadata under the actual Windows API
    /// Service token. The caller must dispose the returned object after the
    /// single TPM operation so every AuthValue is zeroed.
    /// </summary>
    public O46TpmPersistentObjectMetadata LoadMetadata()
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("O-46 TPM metadata access requires Windows.");

        var plaintext = _secretStore.ReadMetadataForCurrentService();
        try
        {
            return O46TpmPersistentObjectMetadata.Decode(
                plaintext, _installationId, _nvBinding);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(plaintext);
        }
    }
}
