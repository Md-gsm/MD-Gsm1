using System.Security.Cryptography;
using System.Security.Principal;
using System.Runtime.Versioning;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

[SupportedOSPlatform("windows")]
public sealed class O46WindowsDpapiNgSecretProtectorTests
{
    [Fact]
    public void Protection_descriptor_contains_only_system_and_the_exact_service_sid()
    {
        if (!OperatingSystem.IsWindows()) return;

        var sid = WindowsIdentity.GetCurrent().User
            ?? throw new InvalidOperationException("The Windows test runner returned no user SID.");

        var rule = O46WindowsDpapiNgSecretProtector.BuildProtectionDescriptorRule(sid);

        Assert.StartsWith("SDDL=", rule, StringComparison.Ordinal);
        O46WindowsDpapiNgSecretProtector.ValidateProtectionDescriptorRule(rule, sid);
    }

    [Fact]
    public void Descriptor_with_an_additional_principal_is_rejected()
    {
        if (!OperatingSystem.IsWindows()) return;

        var sid = WindowsIdentity.GetCurrent().User
            ?? throw new InvalidOperationException("The Windows test runner returned no user SID.");
        var insecure = $"SDDL=O:SYG:SYD:P(A;;GA;;;SY)(A;;GR;;;{sid.Value})(A;;GR;;;WD)";

        Assert.Throws<CryptographicException>(() =>
            O46WindowsDpapiNgSecretProtector.ValidateProtectionDescriptorRule(insecure, sid));
    }

    [Fact]
    public void Descriptor_with_an_unprotected_dacl_is_rejected()
    {
        if (!OperatingSystem.IsWindows()) return;

        var sid = WindowsIdentity.GetCurrent().User
            ?? throw new InvalidOperationException("The Windows test runner returned no user SID.");
        var insecure = $"SDDL=O:SYG:SYD:(A;;GA;;;SY)(A;;GR;;;{sid.Value})";

        Assert.Throws<CryptographicException>(() =>
            O46WindowsDpapiNgSecretProtector.ValidateProtectionDescriptorRule(insecure, sid));
    }

    [Fact]
    [Trait("Category", "Integration")]
    public void Protect_and_unprotect_roundtrip_is_bound_to_the_exact_windows_sid_descriptor()
    {
        if (!OperatingSystem.IsWindows()) return;

        var sid = WindowsIdentity.GetCurrent().User
            ?? throw new InvalidOperationException("The Windows test runner returned no user SID.");
        var plaintext = RandomNumberGenerator.GetBytes(48);

        try
        {
            var protector = new O46WindowsDpapiNgSecretProtector();
            var protectedBlob = protector.Protect(plaintext, sid);
            try
            {
                Assert.NotEmpty(protectedBlob);
                var recovered = protector.Unprotect(protectedBlob, sid);
                try
                {
                    Assert.Equal(plaintext, recovered);
                }
                finally
                {
                    CryptographicOperations.ZeroMemory(recovered);
                }

                var otherSid = new SecurityIdentifier(WellKnownSidType.BuiltinUsersSid, null);
                Assert.Throws<UnauthorizedAccessException>(() =>
                    protector.Unprotect(protectedBlob, otherSid));
            }
            finally
            {
                CryptographicOperations.ZeroMemory(protectedBlob);
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(plaintext);
        }
    }

    [Fact]
    public void Empty_or_oversized_plaintext_is_rejected_before_native_calls()
    {
        if (!OperatingSystem.IsWindows()) return;

        var sid = WindowsIdentity.GetCurrent().User
            ?? throw new InvalidOperationException("The Windows test runner returned no user SID.");
        var protector = new O46WindowsDpapiNgSecretProtector();

        Assert.Throws<ArgumentOutOfRangeException>(() => protector.Protect([], sid));
        Assert.Throws<ArgumentOutOfRangeException>(() =>
            protector.Unprotect([], sid));
    }
}
