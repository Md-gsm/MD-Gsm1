using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;
using Microsoft.Win32.SafeHandles;

namespace MDGsm.O46Maintenance;

/// <summary>
/// Verifies the persisted CNG key security descriptor. The key must grant
/// GenericAll only to LOCAL SYSTEM and the exact release-signing identity.
/// Providers that cannot expose this descriptor are rejected.
/// </summary>
[SupportedOSPlatform("windows")]
internal static class CngKeySecurity
{
    private const int DaclSecurityInformation = 0x00000004;
    private const int OwnerSecurityInformation = 0x00000001;
    private const int RequiredSecurityInformation = DaclSecurityInformation | OwnerSecurityInformation;
    private const int NteBufferTooSmall = unchecked((int)0x80090028);
    private const int MaximumSecurityDescriptorBytes = 64 * 1024;
    private const int GenericAll = unchecked((int)0x10000000);
    private const string SecurityDescriptorProperty = "Security Descr";

    [DllImport("ncrypt.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern int NCryptGetProperty(
        SafeNCryptKeyHandle hObject,
        string pszProperty,
        byte[]? pbOutput,
        int cbOutput,
        out int pcbResult,
        int dwFlags);

    internal static void ValidateKeyAccess(RSACng signerKey, string expectedSignerSid)
    {
        ArgumentNullException.ThrowIfNull(signerKey);
        expectedSignerSid = NormalizeSignerSid(expectedSignerSid);

        if (signerKey.Key.KeySize < 3072 ||
            signerKey.Key.ExportPolicy != CngExportPolicies.None ||
            !signerKey.Key.IsMachineKey ||
            signerKey.Key.IsEphemeral)
        {
            throw new PackageVerificationException(
                "The release signing key must be a persistent machine CNG RSA key of at least 3072 bits with ExportPolicy=None.");
        }

        using var keyHandle = signerKey.Key.Handle;
        var status = NCryptGetProperty(
            keyHandle,
            SecurityDescriptorProperty,
            null,
            0,
            out var requiredBytes,
            RequiredSecurityInformation);

        if (status != 0 && status != NteBufferTooSmall)
        {
            throw new PackageVerificationException(
                $"The CNG provider does not expose a readable persisted key DACL (0x{unchecked((uint)status):X8}).",
                new CryptographicException(status));
        }

        if (requiredBytes is <= 0 or > MaximumSecurityDescriptorBytes)
        {
            throw new PackageVerificationException("The CNG key security descriptor has an invalid or unbounded size.");
        }

        var descriptorBytes = new byte[requiredBytes];
        status = NCryptGetProperty(
            keyHandle,
            SecurityDescriptorProperty,
            descriptorBytes,
            descriptorBytes.Length,
            out var bytesWritten,
            RequiredSecurityInformation);

        if (status != 0 || bytesWritten is <= 0 || bytesWritten > descriptorBytes.Length)
        {
            throw new PackageVerificationException(
                $"The CNG key security descriptor could not be read completely (0x{unchecked((uint)status):X8}).",
                new CryptographicException(status));
        }

        try
        {
            var descriptor = new RawSecurityDescriptor(descriptorBytes, 0);
            ValidateSecurityDescriptor(descriptor, expectedSignerSid);
        }
        catch (PackageVerificationException)
        {
            throw;
        }
        catch (Exception ex) when (ex is ArgumentException or System.Security.SecurityException)
        {
            throw new PackageVerificationException("The CNG key security descriptor is invalid.", ex);
        }
    }

    internal static void ValidateSecurityDescriptor(
        RawSecurityDescriptor descriptor,
        string expectedSignerSid)
    {
        ArgumentNullException.ThrowIfNull(descriptor);
        expectedSignerSid = NormalizeSignerSid(expectedSignerSid);

        if (descriptor.Owner is null ||
            !string.Equals(descriptor.Owner.Value, expectedSignerSid, StringComparison.Ordinal))
        {
            throw new PackageVerificationException("The CNG signing key owner must be the exact approved release-signing identity.");
        }

        if (!descriptor.ControlFlags.HasFlag(ControlFlags.DiscretionaryAclProtected) ||
            descriptor.DiscretionaryAcl is null ||
            descriptor.DiscretionaryAcl.Count != 2)
        {
            throw new PackageVerificationException("The CNG signing key must have a protected DACL with exactly two access entries.");
        }

        var expectedSids = new HashSet<string>(StringComparer.Ordinal)
        {
            "S-1-5-18", // LOCAL SYSTEM
            expectedSignerSid
        };
        var observedSids = new HashSet<string>(StringComparer.Ordinal);

        foreach (GenericAce ace in descriptor.DiscretionaryAcl)
        {
            if (ace is not CommonAce commonAce ||
                commonAce.AceQualifier != AceQualifier.AccessAllowed ||
                commonAce.AceFlags != AceFlags.None ||
                commonAce.IsCallback ||
                commonAce.AccessMask != GenericAll ||
                !expectedSids.Contains(commonAce.SecurityIdentifier.Value) ||
                !observedSids.Add(commonAce.SecurityIdentifier.Value))
            {
                throw new PackageVerificationException(
                    "The CNG signing key DACL contains a deny, inherited, callback, extra or non-FullControl ACE.");
            }
        }

        if (!observedSids.SetEquals(expectedSids))
        {
            throw new PackageVerificationException(
                "The CNG signing key DACL must grant GenericAll only to LOCAL SYSTEM and the approved release-signing identity.");
        }
    }

    private static string NormalizeSignerSid(string expectedSignerSid)
    {
        SecurityIdentifier signerSid;
        try
        {
            signerSid = new SecurityIdentifier(expectedSignerSid);
        }
        catch (ArgumentException ex)
        {
            throw new PackageVerificationException("The release signer SID is malformed.", ex);
        }

        if (signerSid.IsWellKnown(WellKnownSidType.LocalSystemSid) ||
            signerSid.IsWellKnown(WellKnownSidType.BuiltinAdministratorsSid) ||
            signerSid.IsWellKnown(WellKnownSidType.BuiltinUsersSid) ||
            signerSid.IsWellKnown(WellKnownSidType.WorldSid) ||
            signerSid.IsWellKnown(WellKnownSidType.AuthenticatedUserSid) ||
            signerSid.IsWellKnown(WellKnownSidType.InteractiveSid) ||
            signerSid.IsWellKnown(WellKnownSidType.NetworkSid) ||
            signerSid.IsWellKnown(WellKnownSidType.AnonymousSid) ||
            signerSid.IsWellKnown(WellKnownSidType.BuiltinGuestsSid) ||
            signerSid.Value is "S-1-5-6" or "S-1-5-19" or "S-1-5-20")
        {
            throw new PackageVerificationException("The release signer SID must not be a broad built-in principal.");
        }

        return signerSid.Value;
    }
}
