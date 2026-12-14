using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Security.Cryptography;

namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

/// <summary>
/// Provisioning-only source for the TPM 2.0 Storage Owner authorization exposed
/// by Windows TPM Base Services. This source is not registered in the API host.
/// The caller must zero the returned authorization immediately after the
/// single TPM provisioning command that requires it.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class O46WindowsTbsOwnerHierarchyAuthorizationSource
    : IO46TpmNvProvisioningAuthorizationSource
{
    private const uint TbsSuccess = 0x00000000;
    private const uint TbsInsufficientBuffer = 0x80284005;
    private const uint TbsOwnerAuthNotFound = 0x80284015;
    private const uint TpmVersion20 = 2;
    private const uint IncludeTpm20 = 0x00000004;
    private const uint StorageOwner20 = 13;
    private const int MaximumTpm2AuthBytes = 64;

    private readonly IO46TbsOwnerAuthNativeApi _native;
    private readonly bool _requiresWindows;

    public O46WindowsTbsOwnerHierarchyAuthorizationSource()
    {
        _native = new TbsOwnerAuthNativeApi();
        _requiresWindows = true;
    }

    internal O46WindowsTbsOwnerHierarchyAuthorizationSource(
        IO46TbsOwnerAuthNativeApi native)
    {
        _native = native ?? throw new ArgumentNullException(nameof(native));
        _requiresWindows = false;
    }

    public byte[] GetOwnerHierarchyAuthorization()
    {
        if (_requiresWindows && !OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("TPM Owner authorization retrieval requires Windows TPM Base Services.");

        var createStatus = _native.CreateTpm20Context(out var context);
        if (createStatus != TbsSuccess || context == IntPtr.Zero)
        {
            if (context != IntPtr.Zero)
                _native.CloseContext(context);

            throw new CryptographicException(
                $"Windows TBS could not create a TPM 2.0 context (0x{createStatus:X8}).");
        }

        var output = new byte[MaximumTpm2AuthBytes];
        byte[]? authorization = null;
        try
        {
            uint outputLength = MaximumTpm2AuthBytes;
            var status = _native.GetStorageOwnerAuthorization(
                context, output, ref outputLength);

            if (status == TbsOwnerAuthNotFound)
            {
                throw new CryptographicException(
                    "Windows TBS reports TBS_E_OWNERAUTH_NOT_FOUND. O-46 provisioning stops; empty or guessed Owner authorization is forbidden.");
            }

            if (status == TbsInsufficientBuffer || outputLength > MaximumTpm2AuthBytes)
            {
                throw new CryptographicException(
                    "Windows TBS returned an Owner authorization larger than the TPM 2.0 authorization limit.");
            }

            if (status != TbsSuccess)
            {
                throw new CryptographicException(
                    $"Windows TBS could not retrieve TPM_OWNERAUTH_TYPE_STORAGE_20 (0x{status:X8}). O-46 provisioning stops without fallback.");
            }

            if (outputLength is 0 or > MaximumTpm2AuthBytes)
            {
                throw new CryptographicException(
                    "Windows TBS returned an empty or invalid TPM 2.0 Storage Owner authorization. O-46 never assumes an empty authorization.");
            }

            authorization = output.AsSpan(0, checked((int)outputLength)).ToArray();
        }
        finally
        {
            CryptographicOperations.ZeroMemory(output);
            var closeStatus = _native.CloseContext(context);
            if (closeStatus != TbsSuccess)
            {
                if (authorization is not null)
                    CryptographicOperations.ZeroMemory(authorization);

                throw new CryptographicException(
                    $"Windows TBS could not close the TPM context (0x{closeStatus:X8}); the retrieved authorization was discarded.");
            }
        }

        return authorization
            ?? throw new CryptographicException("Windows TBS returned no TPM 2.0 Storage Owner authorization.");
    }

    /// <summary>
    /// Narrow native-call seam used by the local provisioning source and its
    /// deterministic platform tests. The production constructor always binds
    /// the Windows TBS implementation; callers cannot replace it through the
    /// public API because the injectable constructor remains internal.
    /// </summary>
    public interface IO46TbsOwnerAuthNativeApi
    {
        uint CreateTpm20Context(out IntPtr context);
        uint GetStorageOwnerAuthorization(IntPtr context, byte[] outputBuffer, ref uint outputBufferLength);
        uint CloseContext(IntPtr context);
    }

    private sealed class TbsOwnerAuthNativeApi : IO46TbsOwnerAuthNativeApi
    {
        public uint CreateTpm20Context(out IntPtr context)
        {
            var parameters = new TbsContextParams2
            {
                Version = TpmVersion20,
                Flags = IncludeTpm20
            };
            return TbsiContextCreate(ref parameters, out context);
        }

        public uint GetStorageOwnerAuthorization(
            IntPtr context,
            byte[] outputBuffer,
            ref uint outputBufferLength) =>
            TbsiGetOwnerAuth(context, StorageOwner20, outputBuffer, ref outputBufferLength);

        public uint CloseContext(IntPtr context) => TbsipContextClose(context);

        [StructLayout(LayoutKind.Sequential)]
        private struct TbsContextParams2
        {
            public uint Version;
            public uint Flags;
        }

        [DllImport("tbs.dll", EntryPoint = "Tbsi_Context_Create", ExactSpelling = true)]
        private static extern uint TbsiContextCreate(
            ref TbsContextParams2 contextParameters,
            out IntPtr context);

        [DllImport("tbs.dll", EntryPoint = "Tbsi_Get_OwnerAuth", ExactSpelling = true)]
        private static extern uint TbsiGetOwnerAuth(
            IntPtr context,
            uint ownerAuthType,
            [Out, MarshalAs(UnmanagedType.LPArray, SizeParamIndex = 3)] byte[] outputBuffer,
            ref uint outputBufferLength);

        [DllImport("tbs.dll", EntryPoint = "Tbsip_Context_Close", ExactSpelling = true)]
        private static extern uint TbsipContextClose(IntPtr context);
    }
}

/// <summary>
/// Provisioning-only capability. It is intentionally separate from
/// IO46TpmNvAuthorizationProvider, which is the runtime NV-index-auth source.
/// </summary>
public interface IO46TpmNvProvisioningAuthorizationSource
{
    byte[] GetOwnerHierarchyAuthorization();
}
