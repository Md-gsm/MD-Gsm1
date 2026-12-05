using System.Runtime.Versioning;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

[SupportedOSPlatform("windows")]
public sealed class O46WindowsDpapiMachineSecretStoreTests
{
    private static readonly SecurityIdentifier SystemSid =
        new(WellKnownSidType.LocalSystemSid, null);

    private static readonly SecurityIdentifier ServiceSid =
        new("S-1-5-80-123456789-123456789-123456789-123456789-123456789");

    [Fact]
    public void Protect_and_unprotect_roundtrip_is_bound_to_the_installation_and_purpose()
    {
        if (!OperatingSystem.IsWindows()) return;

        var installationId = Guid.CreateVersion7();
        var plaintext = RandomNumberGenerator.GetBytes(128);
        byte[]? protectedBlob = null;
        byte[]? recovered = null;
        try
        {
            protectedBlob = O46WindowsDpapiMachineSecretStore.ProtectMetadata(
                plaintext, installationId);
            recovered = O46WindowsDpapiMachineSecretStore.UnprotectMetadata(
                protectedBlob, installationId);

            Assert.Equal(plaintext, recovered);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(plaintext);
            if (protectedBlob is not null) CryptographicOperations.ZeroMemory(protectedBlob);
            if (recovered is not null) CryptographicOperations.ZeroMemory(recovered);
        }
    }

    [Fact]
    public void Wrong_installation_id_cannot_unprotect_an_existing_metadata_blob()
    {
        if (!OperatingSystem.IsWindows()) return;

        var plaintext = RandomNumberGenerator.GetBytes(32);
        var installationId = Guid.CreateVersion7();
        var protectedBlob = O46WindowsDpapiMachineSecretStore.ProtectMetadata(
            plaintext, installationId);
        CryptographicOperations.ZeroMemory(plaintext);
        try
        {
            Assert.Throws<CryptographicException>(() =>
                O46WindowsDpapiMachineSecretStore.UnprotectMetadata(
                    protectedBlob, Guid.CreateVersion7()));
        }
        finally
        {
            CryptographicOperations.ZeroMemory(protectedBlob);
        }
    }

    [Fact]
    public void Tampered_metadata_blob_fails_authentication()
    {
        if (!OperatingSystem.IsWindows()) return;

        var installationId = Guid.CreateVersion7();
        var plaintext = RandomNumberGenerator.GetBytes(64);
        var protectedBlob = O46WindowsDpapiMachineSecretStore.ProtectMetadata(
            plaintext, installationId);
        CryptographicOperations.ZeroMemory(plaintext);
        try
        {
            protectedBlob[^1] ^= 0x01;
            Assert.Throws<CryptographicException>(() =>
                O46WindowsDpapiMachineSecretStore.UnprotectMetadata(
                    protectedBlob, installationId));
        }
        finally
        {
            CryptographicOperations.ZeroMemory(protectedBlob);
        }
    }

    [Fact]
    public void Empty_or_oversized_metadata_is_rejected_before_protection()
    {
        if (!OperatingSystem.IsWindows()) return;

        Assert.Throws<ArgumentOutOfRangeException>(() =>
            O46WindowsDpapiMachineSecretStore.ProtectMetadata([], Guid.CreateVersion7()));
        Assert.Throws<ArgumentOutOfRangeException>(() =>
            O46WindowsDpapiMachineSecretStore.ProtectMetadata(
                new byte[8193], Guid.CreateVersion7()));
        Assert.Throws<ArgumentOutOfRangeException>(() =>
            O46WindowsDpapiMachineSecretStore.UnprotectMetadata([], Guid.CreateVersion7()));
    }

    [Fact]
    public void Exact_directory_dacl_allows_only_service_read_execute_and_system_full_control()
    {
        if (!OperatingSystem.IsWindows()) return;

        var security = new DirectorySecurity();
        security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
        security.SetOwner(SystemSid);
        security.AddAccessRule(new FileSystemAccessRule(
            ServiceSid, FileSystemRights.ReadAndExecute,
            InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit,
            PropagationFlags.None, AccessControlType.Allow));
        security.AddAccessRule(new FileSystemAccessRule(
            SystemSid, FileSystemRights.FullControl,
            InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit,
            PropagationFlags.None, AccessControlType.Allow));

        O46WindowsDpapiMachineSecretStore.ValidateExactSecurity(
            security, ServiceSid, isDirectory: true);
    }

    [Fact]
    public void Exact_file_dacl_allows_only_service_read_and_system_full_control()
    {
        if (!OperatingSystem.IsWindows()) return;

        var security = new FileSecurity();
        security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
        security.SetOwner(SystemSid);
        security.AddAccessRule(new FileSystemAccessRule(
            ServiceSid, FileSystemRights.Read, AccessControlType.Allow));
        security.AddAccessRule(new FileSystemAccessRule(
            SystemSid, FileSystemRights.FullControl, AccessControlType.Allow));

        O46WindowsDpapiMachineSecretStore.ValidateExactSecurity(
            security, ServiceSid, isDirectory: false);
    }

    [Fact]
    public void Additional_principal_is_rejected()
    {
        if (!OperatingSystem.IsWindows()) return;

        var security = new FileSecurity();
        security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
        security.SetOwner(SystemSid);
        security.AddAccessRule(new FileSystemAccessRule(
            ServiceSid, FileSystemRights.Read, AccessControlType.Allow));
        security.AddAccessRule(new FileSystemAccessRule(
            SystemSid, FileSystemRights.FullControl, AccessControlType.Allow));
        security.AddAccessRule(new FileSystemAccessRule(
            new SecurityIdentifier(WellKnownSidType.WorldSid, null),
            FileSystemRights.Read, AccessControlType.Allow));

        Assert.Throws<UnauthorizedAccessException>(() =>
            O46WindowsDpapiMachineSecretStore.ValidateExactSecurity(
                security, ServiceSid, isDirectory: false));
    }

    [Fact]
    public void Unprotected_dacl_is_rejected()
    {
        if (!OperatingSystem.IsWindows()) return;

        var security = new FileSecurity();
        security.SetAccessRuleProtection(isProtected: false, preserveInheritance: false);
        security.SetOwner(SystemSid);
        security.AddAccessRule(new FileSystemAccessRule(
            ServiceSid, FileSystemRights.Read, AccessControlType.Allow));
        security.AddAccessRule(new FileSystemAccessRule(
            SystemSid, FileSystemRights.FullControl, AccessControlType.Allow));

        Assert.Throws<UnauthorizedAccessException>(() =>
            O46WindowsDpapiMachineSecretStore.ValidateExactSecurity(
                security, ServiceSid, isDirectory: false));
    }
}
