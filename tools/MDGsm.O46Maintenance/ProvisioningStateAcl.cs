using System.Runtime.Versioning;
using System.Security.AccessControl;
using System.Security.Principal;

namespace MDGsm.O46Maintenance;

[SupportedOSPlatform("windows")]
internal static class ProvisioningStateAcl
{
    private const string LocalSystemSid = "S-1-5-18";

    internal static void Verify(string path, bool isDirectory, string expectedAdminSid)
    {
        if (string.IsNullOrWhiteSpace(path) || string.IsNullOrWhiteSpace(expectedAdminSid))
        {
            throw new InvalidOperationException("The protected provisioning resource or original administrator SID is missing.");
        }

        var fullPath = Path.GetFullPath(path);
        if (isDirectory ? !Directory.Exists(fullPath) : !File.Exists(fullPath))
        {
            throw new InvalidOperationException("A protected Central Setup provisioning resource is missing.");
        }

        var sections = AccessControlSections.Access | AccessControlSections.Owner;
        FileSystemSecurity security = isDirectory
            ? new DirectoryInfo(fullPath).GetAccessControl(sections)
            : new FileInfo(fullPath).GetAccessControl(sections);

        if (!security.AreAccessRulesProtected)
        {
            throw new InvalidOperationException("A protected Central Setup provisioning ACL permits inherited access.");
        }

        if (security.GetOwner(typeof(SecurityIdentifier)) is not SecurityIdentifier owner ||
            !string.Equals(owner.Value, expectedAdminSid, StringComparison.Ordinal))
        {
            throw new InvalidOperationException("A protected Central Setup provisioning resource has an unexpected owner.");
        }

        var expectedSids = new HashSet<string>(StringComparer.Ordinal)
        {
            expectedAdminSid,
            LocalSystemSid
        };

        var expectedInheritance = isDirectory
            ? InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit
            : InheritanceFlags.None;

        var rules = security.GetAccessRules(
            includeExplicit: true,
            includeInherited: true,
            targetType: typeof(SecurityIdentifier));

        if (rules.Count != expectedSids.Count)
        {
            throw new InvalidOperationException("A protected Central Setup provisioning ACL contains an unexpected principal or ACE.");
        }

        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (FileSystemAccessRule rule in rules)
        {
            if (rule.IdentityReference is not SecurityIdentifier sid ||
                !expectedSids.Contains(sid.Value) ||
                !seen.Add(sid.Value) ||
                rule.AccessControlType != AccessControlType.Allow ||
                rule.IsInherited ||
                rule.InheritanceFlags != expectedInheritance ||
                rule.PropagationFlags != PropagationFlags.None ||
                rule.FileSystemRights != FileSystemRights.FullControl)
            {
                throw new InvalidOperationException("A protected Central Setup provisioning ACL differs from the exact Setup-owned ACL.");
            }
        }

        if (!seen.SetEquals(expectedSids))
        {
            throw new InvalidOperationException("A protected Central Setup provisioning ACL is missing the original administrator or SYSTEM.");
        }
    }
}
