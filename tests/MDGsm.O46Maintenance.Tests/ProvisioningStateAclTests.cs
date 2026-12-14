using System.IO;
using System.Security.AccessControl;
using System.Security.Principal;
using Xunit;

namespace MDGsm.O46Maintenance.Tests;

public sealed class ProvisioningStateAclTests
{
    [Fact]
    public void Directory_AcceptsOnlyOriginalAdministratorAndSystemFullControl()
    {
        var path = CreateTemporaryDirectory();
        try
        {
            var adminSid = CurrentSid();
            SetDirectoryAcl(path, adminSid);

            ProvisioningStateAcl.Verify(path, isDirectory: true, expectedAdminSid: adminSid);
        }
        finally
        {
            Directory.Delete(path, recursive: true);
        }
    }

    [Fact]
    public void CredentialFile_AcceptsOnlyOriginalAdministratorAndSystemFullControl()
    {
        var path = CreateTemporaryFile();
        try
        {
            var adminSid = CurrentSid();
            SetFileAcl(path, adminSid);

            ProvisioningStateAcl.Verify(path, isDirectory: false, expectedAdminSid: adminSid);
        }
        finally
        {
            File.Delete(path);
        }
    }

    [Fact]
    public void CredentialFile_RejectsAdditionalEveryoneReadAce()
    {
        var path = CreateTemporaryFile();
        try
        {
            var adminSid = CurrentSid();
            SetFileAcl(path, adminSid);

            var security = new FileInfo(path).GetAccessControl();
            var everyone = new SecurityIdentifier(WellKnownSidType.WorldSid, null);
            security.AddAccessRule(new FileSystemAccessRule(
                everyone,
                FileSystemRights.Read,
                AccessControlType.Allow));
            new FileInfo(path).SetAccessControl(security);

            Assert.Throws<InvalidOperationException>(() =>
                ProvisioningStateAcl.Verify(path, isDirectory: false, expectedAdminSid: adminSid));
        }
        finally
        {
            File.Delete(path);
        }
    }

    [Fact]
    public void CredentialFile_RejectsUnexpectedOwnerSid()
    {
        var path = CreateTemporaryFile();
        try
        {
            var adminSid = CurrentSid();
            SetFileAcl(path, adminSid);

            Assert.Throws<InvalidOperationException>(() =>
                ProvisioningStateAcl.Verify(path, isDirectory: false, expectedAdminSid: "S-1-5-19"));
        }
        finally
        {
            File.Delete(path);
        }
    }

    private static string CurrentSid() =>
        WindowsIdentity.GetCurrent().User?.Value
        ?? throw new InvalidOperationException("The Windows test identity has no SID.");

    private static string CreateTemporaryDirectory()
    {
        var path = Path.Combine(Path.GetTempPath(), $"mdgsm-o46-acl-{Guid.NewGuid():N}");
        Directory.CreateDirectory(path);
        return path;
    }

    private static string CreateTemporaryFile()
    {
        var path = Path.Combine(Path.GetTempPath(), $"mdgsm-o46-acl-{Guid.NewGuid():N}.dpapi");
        using (File.Create(path))
        {
        }

        return path;
    }

    private static void SetDirectoryAcl(string path, string adminSid)
    {
        var admin = new SecurityIdentifier(adminSid);
        var system = new SecurityIdentifier("S-1-5-18");
        var inheritance = InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit;
        var security = new DirectorySecurity();
        security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
        security.SetOwner(admin);
        security.AddAccessRule(new FileSystemAccessRule(
            admin, FileSystemRights.FullControl, inheritance, PropagationFlags.None, AccessControlType.Allow));
        security.AddAccessRule(new FileSystemAccessRule(
            system, FileSystemRights.FullControl, inheritance, PropagationFlags.None, AccessControlType.Allow));
        new DirectoryInfo(path).SetAccessControl(security);
    }

    private static void SetFileAcl(string path, string adminSid)
    {
        var admin = new SecurityIdentifier(adminSid);
        var system = new SecurityIdentifier("S-1-5-18");
        var security = new FileSecurity();
        security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
        security.SetOwner(admin);
        security.AddAccessRule(new FileSystemAccessRule(
            admin, FileSystemRights.FullControl, AccessControlType.Allow));
        security.AddAccessRule(new FileSystemAccessRule(
            system, FileSystemRights.FullControl, AccessControlType.Allow));
        new FileInfo(path).SetAccessControl(security);
    }
}
