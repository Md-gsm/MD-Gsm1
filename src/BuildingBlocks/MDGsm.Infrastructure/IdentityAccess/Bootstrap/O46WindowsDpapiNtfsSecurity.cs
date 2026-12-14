using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;

namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

/// <summary>
/// Applies exact SYSTEM-owned, protected NTFS DACLs for the O-46 DPAPI stores.
/// SetNamedSecurityInfo is used explicitly so the documented SeRestorePrivilege
/// owner-assignment path is honored; effective ACLs are always reopened/read back
/// by the owning store before any protected data is accepted.
/// </summary>
[SupportedOSPlatform("windows")]
internal static class O46WindowsDpapiNtfsSecurity
{
    private const uint SeFileObject = 1;
    private const uint OwnerSecurityInformation = 0x00000001;
    private const uint DaclSecurityInformation = 0x00000004;
    private const uint ProtectedDaclSecurityInformation = 0x80000000;

    internal static void SetSystemOwnedDirectoryAcl(
        string directory,
        params (SecurityIdentifier Sid, FileSystemRights Rights)[] entries) =>
        SetSystemOwnedAcl(directory, isDirectory: true, entries);

    internal static void SetSystemOwnedFileAcl(
        string file,
        params (SecurityIdentifier Sid, FileSystemRights Rights)[] entries) =>
        SetSystemOwnedAcl(file, isDirectory: false, entries);

    private static void SetSystemOwnedAcl(
        string path,
        bool isDirectory,
        (SecurityIdentifier Sid, FileSystemRights Rights)[] entries)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(path);
        ArgumentNullException.ThrowIfNull(entries);
        if (entries.Length is < 1 or > 2)
            throw new ArgumentOutOfRangeException(nameof(entries), "An O-46 DPAPI ACL must contain one or two exact Allow entries.");

        var normalizedPath = Path.GetFullPath(path);
        var seenSids = new HashSet<string>(StringComparer.Ordinal);
        var inheritance = isDirectory
            ? AceFlags.ContainerInherit | AceFlags.ObjectInherit
            : AceFlags.None;
        var acl = new RawAcl(GenericAcl.AclRevision, entries.Length);

        foreach (var (sid, rights) in entries)
        {
            ArgumentNullException.ThrowIfNull(sid);
            if (rights == 0 || !seenSids.Add(sid.Value))
                throw new ArgumentException("An O-46 DPAPI ACL contains a duplicate SID or empty access mask.", nameof(entries));

            acl.InsertAce(
                acl.Count,
                new CommonAce(
                    inheritance,
                    AceQualifier.AccessAllowed,
                    (int)rights,
                    sid,
                    isCallback: false,
                    opaque: null));
        }

        var owner = new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null);
        var ownerBytes = new byte[owner.BinaryLength];
        var aclBytes = new byte[acl.BinaryLength];
        IntPtr ownerBuffer = IntPtr.Zero;
        IntPtr aclBuffer = IntPtr.Zero;

        try
        {
            owner.GetBinaryForm(ownerBytes, 0);
            acl.GetBinaryForm(aclBytes, 0);
            ownerBuffer = Marshal.AllocHGlobal(ownerBytes.Length);
            aclBuffer = Marshal.AllocHGlobal(aclBytes.Length);
            Marshal.Copy(ownerBytes, 0, ownerBuffer, ownerBytes.Length);
            Marshal.Copy(aclBytes, 0, aclBuffer, aclBytes.Length);

            // The protected-DACL flag is intentionally supplied together with
            // DACL_SECURITY_INFORMATION. No inherited or extra ACE is accepted.
            var result = Native.SetNamedSecurityInfoW(
                normalizedPath,
                SeFileObject,
                OwnerSecurityInformation |
                    DaclSecurityInformation |
                    ProtectedDaclSecurityInformation,
                ownerBuffer,
                IntPtr.Zero,
                aclBuffer,
                IntPtr.Zero);

            if (result != 0)
                throw new Win32Exception(
                    unchecked((int)result),
                    "The exact O-46 SYSTEM-owned protected NTFS security descriptor could not be applied. " +
                    "SetNamedSecurityInfoW Win32ErrorCode=" + result.ToString(System.Globalization.CultureInfo.InvariantCulture) +
                    "; Win32ErrorHex=0x" + result.ToString("X8", System.Globalization.CultureInfo.InvariantCulture) + ".");
        }
        finally
        {
            CryptographicOperations.ZeroMemory(ownerBytes);
            CryptographicOperations.ZeroMemory(aclBytes);
            if (ownerBuffer != IntPtr.Zero) Marshal.FreeHGlobal(ownerBuffer);
            if (aclBuffer != IntPtr.Zero) Marshal.FreeHGlobal(aclBuffer);
        }
    }

    private static class Native
    {
        [DllImport("advapi32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
        internal static extern uint SetNamedSecurityInfoW(
            string objectName,
            uint objectType,
            uint securityInfo,
            IntPtr owner,
            IntPtr group,
            IntPtr dacl,
            IntPtr sacl);
    }
}
