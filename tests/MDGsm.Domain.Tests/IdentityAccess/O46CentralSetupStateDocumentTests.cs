using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

public sealed class O46CentralSetupStateDocumentTests
{
    private static readonly Guid InstallationId =
        Guid.Parse("018f0000-0000-7000-8000-000000000046");

    [Fact]
    public void Initial_state_uses_stable_installation_and_new_uuidv7_setup_operation()
    {
        var bytes = O46CentralSetupStateDocument.CreateInitialState(InstallationId);
        try
        {
            O46CentralSetupStateDocument.Validate(bytes, InstallationId);
            using var document = JsonDocument.Parse(bytes);
            var root = document.RootElement;
            Assert.Equal(1, root.GetProperty("SchemaVersion").GetInt32());
            Assert.Equal(InstallationId, root.GetProperty("InstallationId").GetGuid());
            Assert.Equal("NotStarted", root.GetProperty("Status").GetString());
            Assert.Empty(root.GetProperty("Receipts").EnumerateObject());
            var setupOperationId = root.GetProperty("SetupOperationId").GetGuid();
            Assert.NotEqual(Guid.Empty, setupOperationId);
            Assert.Equal('7', setupOperationId.ToString("D")[14]);
        }
        finally
        {
            System.Security.Cryptography.CryptographicOperations.ZeroMemory(bytes);
        }
    }

    [Fact]
    public void Existing_lifecycle_state_is_verified_without_resetting_later_status()
    {
        var bytes = O46CentralSetupStateDocument.CreateInitialState(InstallationId);
        try
        {
            var json = JsonNode.Parse(bytes)!.AsObject();
            json["Status"] = "Completed";
            json["Receipts"] = new JsonObject
            {
                ["OwnerBound"] = new JsonObject { ["Status"] = "Committed" },
                ["OrganizationCreated"] = new JsonObject { ["Status"] = "Committed" },
                ["InitialFiscalPeriodCreated"] = new JsonObject { ["Status"] = "Committed" }
            };
            var later = Encoding.UTF8.GetBytes(json.ToJsonString());
            try
            {
                O46CentralSetupStateDocument.Validate(later, InstallationId);
                using var document = JsonDocument.Parse(later);
                Assert.Equal("Completed", document.RootElement.GetProperty("Status").GetString());
            }
            finally
            {
                System.Security.Cryptography.CryptographicOperations.ZeroMemory(later);
            }
        }
        finally
        {
            System.Security.Cryptography.CryptographicOperations.ZeroMemory(bytes);
        }
    }

    [Fact]
    public void Wrong_installation_or_invalid_setup_operation_uuid_is_rejected()
    {
        var bytes = O46CentralSetupStateDocument.CreateInitialState(InstallationId);
        try
        {
            Assert.Throws<InvalidDataException>(() =>
                O46CentralSetupStateDocument.Validate(bytes,
                    Guid.Parse("018f0000-0000-7000-8000-000000000047")));

            var json = JsonNode.Parse(bytes)!.AsObject();
            json["SetupOperationId"] = Guid.NewGuid().ToString("D");
            var invalid = Encoding.UTF8.GetBytes(json.ToJsonString());
            try
            {
                Assert.Throws<InvalidDataException>(() =>
                    O46CentralSetupStateDocument.Validate(invalid, InstallationId));
            }
            finally
            {
                System.Security.Cryptography.CryptographicOperations.ZeroMemory(invalid);
            }
        }
        finally
        {
            System.Security.Cryptography.CryptographicOperations.ZeroMemory(bytes);
        }
    }

    [Fact]
    public void Duplicate_json_properties_and_unsupported_status_are_rejected()
    {
        var duplicate = Encoding.UTF8.GetBytes(
            "{\"SchemaVersion\":1,\"SchemaVersion\":1}");
        Assert.Throws<InvalidDataException>(() =>
            O46CentralSetupStateDocument.Validate(duplicate, InstallationId));

        var bytes = O46CentralSetupStateDocument.CreateInitialState(InstallationId);
        try
        {
            var json = JsonNode.Parse(bytes)!.AsObject();
            json["Status"] = "Unknown";
            var invalid = Encoding.UTF8.GetBytes(json.ToJsonString());
            try
            {
                Assert.Throws<InvalidDataException>(() =>
                    O46CentralSetupStateDocument.Validate(invalid, InstallationId));
            }
            finally
            {
                System.Security.Cryptography.CryptographicOperations.ZeroMemory(invalid);
            }
        }
        finally
        {
            System.Security.Cryptography.CryptographicOperations.ZeroMemory(bytes);
        }
    }

    [Fact]
    public void Not_started_state_cannot_contain_a_receipt()
    {
        var bytes = O46CentralSetupStateDocument.CreateInitialState(InstallationId);
        try
        {
            var json = JsonNode.Parse(bytes)!.AsObject();
            json["Receipts"] = new JsonObject
            {
                ["OwnerBound"] = new JsonObject { ["Status"] = "Committed" }
            };
            var invalid = Encoding.UTF8.GetBytes(json.ToJsonString());
            try
            {
                Assert.Throws<InvalidDataException>(() =>
                    O46CentralSetupStateDocument.Validate(invalid, InstallationId));
            }
            finally
            {
                System.Security.Cryptography.CryptographicOperations.ZeroMemory(invalid);
            }
        }
        finally
        {
            System.Security.Cryptography.CryptographicOperations.ZeroMemory(bytes);
        }
    }
}