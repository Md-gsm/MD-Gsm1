using System.Runtime.Versioning;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

[SupportedOSPlatform("windows")]
public sealed class O46CngJournalSecurityDescriptorTests
{
    private const string ServiceSidText = "S-1-5-80-1-2-3-4-5";
    private const string OtherUserSidText = "S-1-5-21-1-2-3-1001";

    [Fact]
    public void Accepts_only_the_exact_single_purpose_for_each_cng_key()
    {
        Assert.True(O46WindowsCngJournalProtector.HasExactKeyUsage(
            CngKeyUsages.Signing, CngKeyUsages.Signing));
        Assert.True(O46WindowsCngJournalProtector.HasExactKeyUsage(
            CngKeyUsages.Decryption, CngKeyUsages.Decryption));

        Assert.False(O46WindowsCngJournalProtector.HasExactKeyUsage(
            CngKeyUsages.Signing | CngKeyUsages.Decryption, CngKeyUsages.Signing));
        Assert.False(O46WindowsCngJournalProtector.HasExactKeyUsage(
            CngKeyUsages.AllUsages, CngKeyUsages.Decryption));
        Assert.False(O46WindowsCngJournalProtector.HasExactKeyUsage(
            CngKeyUsages.Decryption, CngKeyUsages.Signing));
    }

    [Fact]
    public void Accepts_exactly_two_plain_allow_aces_for_service_and_system()
    {
        if (!OperatingSystem.IsWindows()) return;

        var serviceSid = new SecurityIdentifier(ServiceSidText);
        var systemSid = new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null);
        var descriptor = CreateDescriptor(systemSid,
            Allow(serviceSid, 0x00000001),
            Allow(systemSid, 0x00000002));

        O46WindowsCngJournalProtector.ValidateServiceOnlyKeySecurityDescriptor(
            descriptor, serviceSid);
    }

    [Fact]
    public void Accepts_system_or_product_service_sid_as_security_descriptor_owner()
    {
        if (!OperatingSystem.IsWindows()) return;

        var serviceSid = new SecurityIdentifier(ServiceSidText);
        var systemSid = new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null);
        var descriptor = CreateDescriptor(serviceSid,
            Allow(serviceSid, 0x00000001),
            Allow(systemSid, 0x00000002));

        O46WindowsCngJournalProtector.ValidateServiceOnlyKeySecurityDescriptor(
            descriptor, serviceSid);
    }

    [Fact]
    public void Rejects_unprotected_dacl()
    {
        if (!OperatingSystem.IsWindows()) return;

        var serviceSid = new SecurityIdentifier(ServiceSidText);
        var systemSid = new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null);
        var descriptor = CreateDescriptor(systemSid, protectedDacl: false,
            Allow(serviceSid, 0x00000001),
            Allow(systemSid, 0x00000002));

        Assert.Throws<CryptographicException>(() =>
            O46WindowsCngJournalProtector.ValidateServiceOnlyKeySecurityDescriptor(
                descriptor, serviceSid));
    }

    [Fact]
    public void Rejects_an_additional_or_unrecognized_principal()
    {
        if (!OperatingSystem.IsWindows()) return;

        var serviceSid = new SecurityIdentifier(ServiceSidText);
        var systemSid = new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null);
        var otherSid = new SecurityIdentifier(OtherUserSidText);
        var descriptor = CreateDescriptor(systemSid,
            Allow(serviceSid, 0x00000001),
            Allow(otherSid, 0x00000002));

        Assert.Throws<CryptographicException>(() =>
            O46WindowsCngJournalProtector.ValidateServiceOnlyKeySecurityDescriptor(
                descriptor, serviceSid));
    }

    [Fact]
    public void Rejects_deny_aces()
    {
        if (!OperatingSystem.IsWindows()) return;

        var serviceSid = new SecurityIdentifier(ServiceSidText);
        var systemSid = new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null);
        var descriptor = CreateDescriptor(systemSid,
            new CommonAce(AceFlags.None, AceQualifier.AccessDenied,
                0x00000001, serviceSid, isCallback: false, opaque: null),
            Allow(systemSid, 0x00000002));

        Assert.Throws<CryptographicException>(() =>
            O46WindowsCngJournalProtector.ValidateServiceOnlyKeySecurityDescriptor(
                descriptor, serviceSid));
    }

    [Fact]
    public void Rejects_inherited_or_inheritable_aces()
    {
        if (!OperatingSystem.IsWindows()) return;

        var serviceSid = new SecurityIdentifier(ServiceSidText);
        var systemSid = new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null);
        var descriptor = CreateDescriptor(systemSid,
            new CommonAce(AceFlags.Inherited, AceQualifier.AccessAllowed,
                0x00000001, serviceSid, isCallback: false, opaque: null),
            Allow(systemSid, 0x00000002));

        Assert.Throws<CryptographicException>(() =>
            O46WindowsCngJournalProtector.ValidateServiceOnlyKeySecurityDescriptor(
                descriptor, serviceSid));
    }

    [Fact]
    public void Rejects_callback_aces_even_when_the_callback_sid_is_trusted()
    {
        if (!OperatingSystem.IsWindows()) return;

        var serviceSid = new SecurityIdentifier(ServiceSidText);
        var systemSid = new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null);
        var descriptor = CreateDescriptor(systemSid,
            new CommonAce(AceFlags.None, AceQualifier.AccessAllowed,
                0x00000001, serviceSid, isCallback: true, opaque: new byte[] { 0x41, 0x42, 0x43, 0x44 }),
            Allow(systemSid, 0x00000002));

        Assert.Throws<CryptographicException>(() =>
            O46WindowsCngJournalProtector.ValidateServiceOnlyKeySecurityDescriptor(
                descriptor, serviceSid));
    }

    [Fact]
    public void Rejects_empty_access_masks_and_wrong_descriptor_owner()
    {
        if (!OperatingSystem.IsWindows()) return;

        var serviceSid = new SecurityIdentifier(ServiceSidText);
        var systemSid = new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null);
        var otherSid = new SecurityIdentifier(OtherUserSidText);

        var emptyMask = CreateDescriptor(systemSid,
            Allow(serviceSid, 0),
            Allow(systemSid, 0x00000002));
        Assert.Throws<CryptographicException>(() =>
            O46WindowsCngJournalProtector.ValidateServiceOnlyKeySecurityDescriptor(
                emptyMask, serviceSid));

        var wrongOwner = CreateDescriptor(otherSid,
            Allow(serviceSid, 0x00000001),
            Allow(systemSid, 0x00000002));
        Assert.Throws<CryptographicException>(() =>
            O46WindowsCngJournalProtector.ValidateServiceOnlyKeySecurityDescriptor(
                wrongOwner, serviceSid));
    }

    [Fact]
    public void Rejects_extra_acl_entries_and_missing_dacl()
    {
        if (!OperatingSystem.IsWindows()) return;

        var serviceSid = new SecurityIdentifier(ServiceSidText);
        var systemSid = new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null);
        var otherSid = new SecurityIdentifier(OtherUserSidText);

        var extraAce = CreateDescriptor(systemSid,
            Allow(serviceSid, 0x00000001),
            Allow(systemSid, 0x00000002),
            Allow(otherSid, 0x00000004));
        Assert.Throws<CryptographicException>(() =>
            O46WindowsCngJournalProtector.ValidateServiceOnlyKeySecurityDescriptor(
                extraAce, serviceSid));

        var missingDacl = CreateDescriptorWithoutDacl(systemSid);
        Assert.Throws<CryptographicException>(() =>
            O46WindowsCngJournalProtector.ValidateServiceOnlyKeySecurityDescriptor(
                missingDacl, serviceSid));
    }

    private static CommonAce Allow(SecurityIdentifier sid, int accessMask) =>
        new(AceFlags.None, AceQualifier.AccessAllowed,
            accessMask, sid, isCallback: false, opaque: null);

    private static byte[] CreateDescriptor(
        SecurityIdentifier owner,
        params GenericAce[] aces) =>
        CreateDescriptor(owner, protectedDacl: true, aces);

    private static byte[] CreateDescriptor(
        SecurityIdentifier owner,
        bool protectedDacl,
        params GenericAce[] aces)
    {
        var systemSid = new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null);
        var acl = new RawAcl(RawAcl.AclRevision, aces.Length);
        foreach (var ace in aces)
            acl.InsertAce(acl.Count, ace);

        var flags = ControlFlags.DiscretionaryAclPresent;
        if (protectedDacl)
            flags |= ControlFlags.DiscretionaryAclProtected;

        return Serialize(new RawSecurityDescriptor(
            flags, owner, systemSid, null, acl));
    }

    private static byte[] CreateDescriptorWithoutDacl(SecurityIdentifier owner)
    {
        var systemSid = new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null);
        return Serialize(new RawSecurityDescriptor(
            ControlFlags.None, owner, systemSid, null, null));
    }

    private static byte[] Serialize(RawSecurityDescriptor descriptor)
    {
        var bytes = new byte[descriptor.BinaryLength];
        descriptor.GetBinaryForm(bytes, 0);
        return bytes;
    }
}
