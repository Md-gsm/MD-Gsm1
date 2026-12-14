using MDGsm.IdentityAccess.Domain;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

public sealed class SensitivePersonsPermissionCatalogTests
{
    [Fact]
    public void Unapproved_sensitive_permission_keys_are_not_catalogued_or_granted()
    {
        foreach (var permission in new[]
        {
            "persons.sensitive.read",
            "persons.workflow.promote",
            "inventory.shortage.limit.configure"
        })
        {
            Assert.False(PermissionCatalog.IsKnown(permission));
            Assert.All(RoleCatalog.All, role => Assert.False(PermissionCatalog.RoleHasPermission(role, permission)));
        }
    }
}
