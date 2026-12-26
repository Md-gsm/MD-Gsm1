using System.Text.Json;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

public sealed class IdentityAccessResourceRegistryContractTests
{
    [Fact]
    public void Resource_registry_contains_only_the_source_backed_party_mapping_and_never_authorizes_runtime()
    {
        var root = FindRepositoryRoot();
        using var schema = JsonDocument.Parse(File.ReadAllText(Path.Combine(
            root, "docs", "security", "identityaccess-resource-registry.schema.json")));
        using var registry = JsonDocument.Parse(File.ReadAllText(Path.Combine(
            root, "docs", "security", "identityaccess-resource-registry.json")));
        using var permissions = JsonDocument.Parse(File.ReadAllText(Path.Combine(
            root, "identityaccess-permissions.json")));

        var schemaStatuses = schema.RootElement.GetProperty("properties")
            .GetProperty("status").GetProperty("enum").EnumerateArray()
            .Select(item => item.GetString()).ToHashSet(StringComparer.Ordinal);
        Assert.Contains("IMPLEMENTATION_PENDING", schemaStatuses);

        Assert.Equal("MDG-IDENTITYACCESS-RESOURCE-REGISTRY-001",
            registry.RootElement.GetProperty("registryId").GetString());
        Assert.Equal("OWNER_DIRECTED_IMPLEMENTATION_PENDING",
            registry.RootElement.GetProperty("status").GetString());

        var resources = registry.RootElement.GetProperty("resources").EnumerateArray().ToArray();
        var party = Assert.Single(resources);
        Assert.Equal("persons.party", party.GetProperty("resourceKey").GetString());
        Assert.Equal("Persons", party.GetProperty("ownerModule").GetString());
        Assert.Equal("Persons", party.GetProperty("accessRelationshipOwner").GetString());
        Assert.Equal("MDGsm.Persons.Infrastructure.PostgresPartyResourceResolver",
            party.GetProperty("scopeResolver").GetString());
        Assert.Equal("DEFAULT_DENY", party.GetProperty("failurePolicy").GetString());
        Assert.Equal("MAPPED", party.GetProperty("decisionStatus").GetString());
        Assert.False(party.GetProperty("runtimeEligible").GetBoolean());
        Assert.Equal("persons.read",
            Assert.Single(party.GetProperty("permissionKeys").EnumerateArray()).GetString());
        Assert.Equal("BUSINESS",
            Assert.Single(party.GetProperty("allowedScopeTypes").EnumerateArray()).GetString());

        var references = party.GetProperty("testReferences").EnumerateArray()
            .Select(item => item.GetString()!).ToArray();
        Assert.NotEmpty(references);
        foreach (var reference in references)
            Assert.True(File.Exists(Path.Combine(root, reference.Replace('/', Path.DirectorySeparatorChar))), reference);
        Assert.True(File.Exists(Path.Combine(root,
            party.GetProperty("sourceContract").GetString()!.Replace('/', Path.DirectorySeparatorChar))));

        var permissionRows = permissions.RootElement.GetProperty("permissions").EnumerateArray().ToArray();
        Assert.Equal(69, permissionRows.Length);
        Assert.All(permissionRows, row => Assert.False(row.GetProperty("runtimeEligible").GetBoolean()));

        const string bootstrapKey = "organization.bootstrap.assign_initial_owner_resources";
        var bootstrapPermission = Assert.Single(permissionRows,
            row => row.GetProperty("permissionKey").GetString() == bootstrapKey);
        Assert.Equal("BOOTSTRAP_ONLY", bootstrapPermission.GetProperty("authorizationMode").GetString());
        Assert.Empty(bootstrapPermission.GetProperty("baseRoleGrants").EnumerateArray());
        Assert.False(bootstrapPermission.GetProperty("ownerDefaultGrant").GetBoolean());
        Assert.Equal("INSTALLATION_SETUP",
            Assert.Single(bootstrapPermission.GetProperty("scopeTypesAllowed").EnumerateArray()).GetString());
        Assert.DoesNotContain(resources, item =>
            item.GetProperty("permissionKeys").EnumerateArray()
                .Any(permission => permission.GetString() == bootstrapKey));
        var bootstrapPolicy = Assert.Single(
            registry.RootElement.GetProperty("crossCuttingPermissionPolicies").EnumerateArray(),
            policy => policy.GetProperty("permissionKeys").EnumerateArray()
                .Any(permission => permission.GetString() == bootstrapKey));
        Assert.Contains("BOOTSTRAP_ONLY", bootstrapPolicy.GetProperty("policy").GetString());
        Assert.Contains("INSTALLATION_SETUP", bootstrapPolicy.GetProperty("policy").GetString());

        // Organization Branch/Warehouse adapters are disposable-test-only; no Organization Permission mapping is published.
        Assert.DoesNotContain(resources, item =>
            item.GetProperty("resourceKey").GetString() is "organization.branch"
                or "organization.warehouse"
                or "repairs.assignment");
    }


    [Fact]
    public void R1_inventory_covers_every_approved_permission_and_keeps_unimplemented_resources_fail_closed()
    {
        var root = FindRepositoryRoot();
        using var registry = JsonDocument.Parse(File.ReadAllText(Path.Combine(
            root, "docs", "security", "identityaccess-resource-registry.json")));
        using var permissions = JsonDocument.Parse(File.ReadAllText(Path.Combine(
            root, "identityaccess-permissions.json")));

        var inventory = registry.RootElement.GetProperty("r1Inventory").EnumerateArray().ToArray();
        Assert.Equal(42, inventory.Length);
        var keys = inventory.Select(x => x.GetProperty("resourceKey").GetString()!).ToArray();
        Assert.Equal(keys.Length, keys.Distinct(StringComparer.Ordinal).Count());

        var known = permissions.RootElement.GetProperty("permissions").EnumerateArray()
            .Select(x => x.GetProperty("permissionKey").GetString()!)
            .ToHashSet(StringComparer.Ordinal);
        var covered = new HashSet<string>(StringComparer.Ordinal);
        var scopes = new HashSet<string>(StringComparer.Ordinal) { "SELF", "ASSIGNED", "SITE", "WAREHOUSE", "BUSINESS" };

        foreach (var resource in inventory)
        {
            Assert.False(resource.GetProperty("runtimeEligible").GetBoolean());
            Assert.False(string.IsNullOrWhiteSpace(resource.GetProperty("ownerModule").GetString()));
            Assert.False(string.IsNullOrWhiteSpace(resource.GetProperty("accessRelationshipOwner").GetString()));
            Assert.False(string.IsNullOrWhiteSpace(resource.GetProperty("recordAccessPolicy").GetString()));

            foreach (var permission in resource.GetProperty("permissionKeys").EnumerateArray())
            {
                var key = permission.GetString()!;
                Assert.Contains(key, known);
                covered.Add(key);
            }
            foreach (var scope in resource.GetProperty("allowedScopeTypes").EnumerateArray())
                Assert.Contains(scope.GetString()!, scopes);
            foreach (var reference in resource.GetProperty("sourceReferences").EnumerateArray())
            {
                var path = reference.GetString()!.Replace('/', Path.DirectorySeparatorChar);
                Assert.True(File.Exists(Path.Combine(root, path)), path);
            }
            if (resource.GetProperty("resolverStatus").GetString() != "IMPLEMENTED_TESTED")
                Assert.NotEmpty(resource.GetProperty("blockingReasons").EnumerateArray());
        }

        foreach (var policy in registry.RootElement.GetProperty("crossCuttingPermissionPolicies").EnumerateArray())
        {
            foreach (var permission in policy.GetProperty("permissionKeys").EnumerateArray())
            {
                var key = permission.GetString()!;
                Assert.Contains(key, known);
                covered.Add(key);
            }
        }
        Assert.True(known.SetEquals(covered));

        var warehouse = inventory.Single(x => x.GetProperty("resourceKey").GetString() == "organization.warehouse");
        Assert.Equal("TESTED_DISPOSABLE_ONLY", warehouse.GetProperty("resolverStatus").GetString());
        Assert.Equal("MDGsm.Organization.Infrastructure.PostgresOrganizationScopeResolver.ResolveWarehouseAsync",
            warehouse.GetProperty("scopeResolver").GetString());
        var branch = inventory.Single(x => x.GetProperty("resourceKey").GetString() == "organization.branch");
        Assert.Equal("TESTED_DISPOSABLE_ONLY", branch.GetProperty("resolverStatus").GetString());
        Assert.Equal("MDGsm.Organization.Infrastructure.PostgresOrganizationScopeResolver.ResolveBranchAsync",
            branch.GetProperty("scopeResolver").GetString());
        foreach (var key in new[] { "organization.account_branch_assignment", "organization.account_warehouse_assignment" })
            Assert.Equal("TESTED_DISPOSABLE_ONLY",
                inventory.Single(x => x.GetProperty("resourceKey").GetString() == key).GetProperty("resolverStatus").GetString());
        var financeSubaccount = inventory.Single(x => x.GetProperty("resourceKey").GetString() == "finance.party_subaccount");
        Assert.Equal("SOURCE_PRESENT_NO_RESOLVER", financeSubaccount.GetProperty("resolverStatus").GetString());
        Assert.False(financeSubaccount.TryGetProperty("scopeResolver", out _));
        Assert.False(financeSubaccount.GetProperty("runtimeEligible").GetBoolean());
        Assert.NotEmpty(financeSubaccount.GetProperty("blockingReasons").EnumerateArray());
        var financeReferences = financeSubaccount.GetProperty("sourceReferences").EnumerateArray().Select(x => x.GetString()).ToArray();
        Assert.Contains("database/migrations/0006_finance_party_accounts.sql", financeReferences);
        Assert.Contains("src/Modules/Finance/Infrastructure/Accounts/PostgresPartyAccountProvisioner.cs", financeReferences);
        Assert.Contains("src/Modules/Persons/Infrastructure/PostgresPartyReferenceValidator.cs", financeReferences);
        Assert.Contains("tests/MDGsm.Domain.Tests/FinancePartyAccountIntegrationTests.cs", financeReferences);
        Assert.Contains("docs/persons/consumer-registry.json", financeReferences);

        var identityResolvers = new Dictionary<string, string>(StringComparer.Ordinal)
        {
            ["identity.account"] = "ResolveAccountAsync",
            ["identity.credential_recovery"] = "ResolveRecoveryChallengeAsync",
            ["identity.role_assignment"] = "ResolveRoleAssignmentAsync",
            ["identity.permission_policy"] = "ResolvePermissionPolicyAsync",
            ["identity.session"] = "ResolveSessionAsync",
            ["identity.session_policy"] = "ResolveSessionPolicyAsync",
        };
        foreach (var (resourceKey, method) in identityResolvers)
        {
            var row = inventory.Single(x => x.GetProperty("resourceKey").GetString() == resourceKey);
            Assert.Equal("TESTED_DISPOSABLE_ONLY", row.GetProperty("resolverStatus").GetString());
            Assert.Equal($"MDGsm.Infrastructure.IdentityAccess.PostgresIdentityAccessResourceResolver.{method}", row.GetProperty("scopeResolver").GetString());
            Assert.False(row.GetProperty("runtimeEligible").GetBoolean());
            var refs = row.GetProperty("sourceReferences").EnumerateArray().Select(x => x.GetString()).ToArray();
            Assert.Contains("database/migrations/0003_identityaccess_core.sql", refs);
            Assert.Contains("tests/MDGsm.Domain.Tests/IdentityAccess/IdentityAccessResourceResolverPostgresTests.cs", refs);
        }

        var repair = inventory.Single(x => x.GetProperty("resourceKey").GetString() == "repairs.technician_assignment");
        Assert.Equal("DISABLED_R1", repair.GetProperty("resolverStatus").GetString());
        Assert.Equal("OWNER_DIRECTED_PREPARED_PENDING_OWNER_SIGNOFF",
            registry.RootElement.GetProperty("ownerDirection").GetProperty("decisionStatus").GetString());
        Assert.Contains("PRODUCT_OWNER_APPROVED_TO_COMPLETE_IA_G3_STAGES_1_TO_4",
            registry.RootElement.GetProperty("ownerDirection").GetProperty("continuationAuthorization").GetString());
    }

    [Fact]
    public void Party_detail_route_orders_permission_resource_resolution_and_read_in_one_transaction()
    {
        var root = FindRepositoryRoot();
        var program = File.ReadAllText(Path.Combine(root, "src", "Host", "Api", "Program.cs"));
        var resolver = File.ReadAllText(Path.Combine(root,
            "src", "Modules", "Persons", "Infrastructure", "PostgresPartyResourceResolver.cs"));

        var permissionIndex = program.IndexOf(
            "EvaluateCurrentPermissionInTransactionAsync", StringComparison.Ordinal);
        var resourceIndex = program.IndexOf("resourceResolver.ResolveAsync", StringComparison.Ordinal);
        var materializeIndex = program.IndexOf("parties.GetAsync(\n            partyGuid", StringComparison.Ordinal);

        Assert.True(permissionIndex >= 0);
        Assert.True(resourceIndex > permissionIndex);
        Assert.True(materializeIndex > resourceIndex);
        Assert.Contains("BeginTransactionAsync(cancellationToken)", program, StringComparison.Ordinal);
        Assert.Contains("transaction, cancellationToken", program, StringComparison.Ordinal);
        Assert.Contains("PartyResourceResolutionStatus.Unavailable", program, StringComparison.Ordinal);
        Assert.Contains("RoleCatalog.Technician", program, StringComparison.Ordinal);
        Assert.Contains("FOR SHARE", resolver, StringComparison.Ordinal);
        Assert.Contains("ReferenceEquals(postgresTransaction.Connection, postgresConnection)", resolver, StringComparison.Ordinal);
    }

    private static string FindRepositoryRoot()
    {
        for (var directory = new DirectoryInfo(AppContext.BaseDirectory);
             directory is not null;
             directory = directory.Parent)
        {
            if (File.Exists(Path.Combine(directory.FullName, "identityaccess-permissions.json"))
                && File.Exists(Path.Combine(directory.FullName, "docs", "security", "identityaccess-resource-registry.schema.json")))
                return directory.FullName;
        }

        throw new DirectoryNotFoundException("Could not locate the MD-Gsm repository root for the IdentityAccess Resource Registry tests.");
    }
}
