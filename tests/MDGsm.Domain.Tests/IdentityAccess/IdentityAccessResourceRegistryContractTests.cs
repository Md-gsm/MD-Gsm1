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
        Assert.Equal("IMPLEMENTATION_PENDING",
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
        Assert.Equal(63, permissionRows.Length);
        Assert.All(permissionRows, row => Assert.False(row.GetProperty("runtimeEligible").GetBoolean()));

        // The current branch has no accepted Organization or RepairOperations scope resolver.
        Assert.DoesNotContain(resources, item =>
            item.GetProperty("resourceKey").GetString() is "organization.branch"
                or "organization.warehouse"
                or "repairs.assignment");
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
