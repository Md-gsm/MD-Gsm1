using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;

namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

/// <summary>
/// Protects short TPM authorization metadata to the exact product Service SID
/// and LocalSystem using the Windows CNG DPAPI SDDL descriptor. This is
/// independent of Microsoft Platform Crypto Provider key ACL behavior.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class O46WindowsDpapiNgSecretProtector
{
    private const int ErrorSuccess = 0;
    private const uint NcryptSilentFlag = 0x00000040;
    private const uint ProtectionInfoDescriptorString = 1;
    private const int MaximumPlaintextBytes = 64 * 1024;
    private const int MaximumProtectedBytes = 256 * 1024;
    private const uint GenericAll = 0x10000000;
    private const uint GenericRead = 0x80000000;

    private static readonly SecurityIdentifier LocalSystemSid =
        new(WellKnownSidType.LocalSystemSid, null);

    /// <summary>
    /// Protects an opaque short secret to SYSTEM and one exact service SID.
    /// The caller must persist the resulting blob only inside the protected
    /// O-46 metadata directory and must clear its plaintext copy.
    /// </summary>
    public byte[] Protect(ReadOnlySpan<byte> plaintext, SecurityIdentifier authorizedServiceSid)
    {
        EnsureWindows();
        ArgumentNullException.ThrowIfNull(authorizedServiceSid);
        if (plaintext.IsEmpty || plaintext.Length > MaximumPlaintextBytes)
            throw new ArgumentOutOfRangeException(nameof(plaintext));

        EnsureCurrentTokenIsAuthorized(authorizedServiceSid);

        var descriptorRule = BuildProtectionDescriptorRule(authorizedServiceSid);
        var input = plaintext.ToArray();
        IntPtr descriptor = IntPtr.Zero;
        IntPtr protectedBuffer = IntPtr.Zero;
        try
        {
            CheckStatus(
                Native.NCryptCreateProtectionDescriptor(descriptorRule, 0, out descriptor),
                "NCryptCreateProtectionDescriptor");

            CheckStatus(
                Native.NCryptProtectSecret(
                    descriptor,
                    NcryptSilentFlag,
                    input,
                    checked((uint)input.Length),
                    IntPtr.Zero,
                    IntPtr.Zero,
                    out protectedBuffer,
                    out var protectedLength),
                "NCryptProtectSecret");

            if (protectedBuffer == IntPtr.Zero ||
                protectedLength is 0 or > MaximumProtectedBytes)
            {
                throw new CryptographicException(
                    "DPAPI-NG returned an empty or oversized O-46 protected metadata blob.");
            }

            var result = new byte[checked((int)protectedLength)];
            Marshal.Copy(protectedBuffer, result, 0, result.Length);
            return result;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(input);
            if (protectedBuffer != IntPtr.Zero)
                _ = Native.LocalFree(protectedBuffer);
            if (descriptor != IntPtr.Zero)
                _ = Native.NCryptCloseProtectionDescriptor(descriptor);
        }
    }

    /// <summary>
    /// Decrypts only a blob whose embedded descriptor exactly expresses the
    /// expected SYSTEM + service-SID boundary. The native API also evaluates
    /// that descriptor against the current Windows access token.
    /// </summary>
    public byte[] Unprotect(
        ReadOnlySpan<byte> protectedBlob,
        SecurityIdentifier expectedServiceSid)
    {
        EnsureWindows();
        ArgumentNullException.ThrowIfNull(expectedServiceSid);
        if (protectedBlob.IsEmpty || protectedBlob.Length > MaximumProtectedBytes)
            throw new ArgumentOutOfRangeException(nameof(protectedBlob));

        EnsureCurrentTokenIsAuthorized(expectedServiceSid);

        var input = protectedBlob.ToArray();
        IntPtr descriptor = IntPtr.Zero;
        IntPtr plaintextBuffer = IntPtr.Zero;
        IntPtr descriptorInfo = IntPtr.Zero;
        uint plaintextLength = 0;
        try
        {
            CheckStatus(
                Native.NCryptUnprotectSecret(
                    out descriptor,
                    NcryptSilentFlag,
                    input,
                    checked((uint)input.Length),
                    IntPtr.Zero,
                    IntPtr.Zero,
                    out plaintextBuffer,
                    out plaintextLength),
                "NCryptUnprotectSecret");

            if (descriptor == IntPtr.Zero ||
                plaintextBuffer == IntPtr.Zero ||
                plaintextLength is 0 or > MaximumPlaintextBytes)
            {
                throw new CryptographicException(
                    "DPAPI-NG returned an invalid O-46 metadata payload or protection descriptor.");
            }

            CheckStatus(
                Native.NCryptGetProtectionDescriptorInfo(
                    descriptor,
                    IntPtr.Zero,
                    ProtectionInfoDescriptorString,
                    out descriptorInfo),
                "NCryptGetProtectionDescriptorInfo");

            var descriptorRule = Marshal.PtrToStringUni(descriptorInfo)
                ?? throw new CryptographicException(
                    "DPAPI-NG returned no O-46 protection descriptor rule.");

            ValidateProtectionDescriptorRule(descriptorRule, expectedServiceSid);

            var result = new byte[checked((int)plaintextLength)];
            Marshal.Copy(plaintextBuffer, result, 0, result.Length);
            return result;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(input);
            if (descriptorInfo != IntPtr.Zero)
                _ = Native.LocalFree(descriptorInfo);
            if (plaintextBuffer != IntPtr.Zero)
            {
                if (plaintextLength is > 0 and <= MaximumPlaintextBytes)
                    ZeroNativeBuffer(plaintextBuffer, checked((int)plaintextLength));
                _ = Native.LocalFree(plaintextBuffer);
            }
            if (descriptor != IntPtr.Zero)
                _ = Native.NCryptCloseProtectionDescriptor(descriptor);
        }
    }

    internal static string BuildProtectionDescriptorRule(SecurityIdentifier serviceSid)
    {
        ArgumentNullException.ThrowIfNull(serviceSid);
        var sddl = $"O:SYG:SYD:P(A;;GA;;;{LocalSystemSid.Value})(A;;GR;;;{serviceSid.Value})";
        return "SDDL=" + sddl;
    }

    internal static void ValidateProtectionDescriptorRule(
        string actualRule,
        SecurityIdentifier expectedServiceSid)
    {
        ArgumentNullException.ThrowIfNull(actualRule);
        ArgumentNullException.ThrowIfNull(expectedServiceSid);

        const string prefix = "SDDL=";
        if (!actualRule.StartsWith(prefix, StringComparison.OrdinalIgnoreCase))
            throw new CryptographicException("The O-46 DPAPI-NG blob is not protected by an SDDL descriptor.");

        RawSecurityDescriptor actual;
        RawSecurityDescriptor expected;
        try
        {
            actual = new RawSecurityDescriptor(actualRule[prefix.Length..]);
            expected = new RawSecurityDescriptor(
                BuildProtectionDescriptorRule(expectedServiceSid)[prefix.Length..]);
        }
        catch (ArgumentException exception)
        {
            throw new CryptographicException("The O-46 DPAPI-NG SDDL descriptor is malformed.", exception);
        }

        if (!actual.ControlFlags.HasFlag(ControlFlags.DiscretionaryAclPresent) ||
            !actual.ControlFlags.HasFlag(ControlFlags.DiscretionaryAclProtected) ||
            actual.DiscretionaryAcl is null ||
            actual.DiscretionaryAcl.Count != 2 ||
            actual.Owner is null ||
            !actual.Owner.Equals(LocalSystemSid) ||
            actual.Group is null ||
            !actual.Group.Equals(LocalSystemSid))
        {
            throw new CryptographicException(
                "The O-46 DPAPI-NG descriptor must have a protected two-ACE DACL and SYSTEM owner/group.");
        }

        if (expected.DiscretionaryAcl is null || expected.Owner is null || expected.Group is null)
            throw new InvalidOperationException("The fixed O-46 expected SDDL descriptor is invalid.");

        var observed = new Dictionary<string, uint>(StringComparer.Ordinal);
        foreach (GenericAce ace in actual.DiscretionaryAcl)
        {
            if (ace is not KnownAce known ||
                ace is not QualifiedAce qualified ||
                qualified.AceQualifier != AceQualifier.AccessAllowed ||
                qualified.IsInherited ||
                qualified.IsCallback ||
                ace.AceFlags != AceFlags.None)
            {
                throw new CryptographicException(
                    "The O-46 DPAPI-NG descriptor contains an inherited, deny, callback or inheritable ACE.");
            }

            var sid = known.SecurityIdentifier.Value;
            if (!observed.TryAdd(sid, checked((uint)known.AccessMask)))
                throw new CryptographicException("The O-46 DPAPI-NG descriptor contains a duplicate SID ACE.");
        }

        if (observed.Count != 2 ||
            !observed.TryGetValue(LocalSystemSid.Value, out var systemMask) ||
            systemMask != GenericAll ||
            !observed.TryGetValue(expectedServiceSid.Value, out var serviceMask) ||
            serviceMask != GenericRead)
        {
            throw new CryptographicException(
                "The O-46 DPAPI-NG descriptor does not grant exactly SYSTEM full access and the exact Service SID read access.");
        }
    }

    private static void EnsureCurrentTokenIsAuthorized(SecurityIdentifier serviceSid)
    {
        using var identity = WindowsIdentity.GetCurrent(TokenAccessLevels.Query);
        if (identity.User?.Equals(LocalSystemSid) == true)
            return;

        if (identity.Groups?.Contains(serviceSid) == true ||
            identity.User?.Equals(serviceSid) == true)
        {
            return;
        }

        throw new UnauthorizedAccessException(
            "The current Windows token is neither LocalSystem nor a member of the exact O-46 Service SID.");
    }

    private static void ZeroNativeBuffer(IntPtr buffer, int length)
    {
        // NCryptUnprotectSecret allocates the plaintext with LocalAlloc.
        // Wipe only the returned payload length before LocalFree.
        for (var index = 0; index < length; index++)
            Marshal.WriteByte(buffer, index, 0);
    }

    private static void EnsureWindows()
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("O-46 DPAPI-NG protection requires Windows.");
    }

    private static void CheckStatus(int status, string operation)
    {
        if (status != ErrorSuccess)
            throw new CryptographicException(
                $"{operation} failed with Windows CNG status 0x{status:X8}.");
    }

    private static class Native
    {
        [DllImport("ncrypt.dll", EntryPoint = "NCryptCreateProtectionDescriptor",
            CharSet = CharSet.Unicode, ExactSpelling = true)]
        internal static extern int NCryptCreateProtectionDescriptor(
            string descriptorRule,
            uint flags,
            out IntPtr descriptor);

        [DllImport("ncrypt.dll", EntryPoint = "NCryptCloseProtectionDescriptor",
            ExactSpelling = true)]
        internal static extern int NCryptCloseProtectionDescriptor(IntPtr descriptor);

        [DllImport("ncrypt.dll", EntryPoint = "NCryptProtectSecret",
            ExactSpelling = true)]
        internal static extern int NCryptProtectSecret(
            IntPtr descriptor,
            uint flags,
            byte[] plaintext,
            uint plaintextLength,
            IntPtr memoryParameters,
            IntPtr windowHandle,
            out IntPtr protectedBlob,
            out uint protectedBlobLength);

        [DllImport("ncrypt.dll", EntryPoint = "NCryptUnprotectSecret",
            ExactSpelling = true)]
        internal static extern int NCryptUnprotectSecret(
            out IntPtr descriptor,
            uint flags,
            byte[] protectedBlob,
            uint protectedBlobLength,
            IntPtr memoryParameters,
            IntPtr windowHandle,
            out IntPtr plaintext,
            out uint plaintextLength);

        [DllImport("ncrypt.dll", EntryPoint = "NCryptGetProtectionDescriptorInfo",
            ExactSpelling = true)]
        internal static extern int NCryptGetProtectionDescriptorInfo(
            IntPtr descriptor,
            IntPtr memoryParameters,
            uint infoType,
            out IntPtr descriptorInfo);

        [DllImport("kernel32.dll", EntryPoint = "LocalFree", ExactSpelling = true)]
        internal static extern IntPtr LocalFree(IntPtr memory);
    }
}
