using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using MDGsm.Application.Setup;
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
    public void Read_setup_operation_id_returns_the_installer_owned_id_and_validates_an_existing_owner_receipt()
    {
        var initial = O46CentralSetupStateDocument.CreateInitialState(InstallationId);
        Guid setupOperationId;
        try
        {
            using var document = JsonDocument.Parse(initial);
            setupOperationId = document.RootElement.GetProperty("SetupOperationId").GetGuid();
            Assert.Equal(setupOperationId, O46CentralSetupStateDocument.ReadSetupOperationId(initial, InstallationId));
        }
        finally
        {
            System.Security.Cryptography.CryptographicOperations.ZeroMemory(initial);
        }

        var validBound = O46CentralSetupStateDocument.CreateInitialState(InstallationId);
        byte[]? boundBytes = null;
        try
        {
            var json = JsonNode.Parse(validBound)!.AsObject();
            setupOperationId = json["SetupOperationId"]!.GetValue<Guid>();
            json["Status"] = "OwnerBound";
            json["Receipts"] = new JsonObject
            {
                ["OwnerBound"] = new JsonObject
                {
                    ["Status"] = "Committed",
                    ["InstallationId"] = InstallationId.ToString("D"),
                    ["SetupOperationId"] = setupOperationId.ToString("D"),
                    ["ReceiptId"] = setupOperationId.ToString("D"),
                    ["AccountId"] = "018f0000-0000-7000-8000-000000000048",
                    ["CreatedAtUtc"] = DateTimeOffset.UtcNow.ToString("O")
                }
            };
            boundBytes = Encoding.UTF8.GetBytes(json.ToJsonString());
            Assert.Equal(setupOperationId, O46CentralSetupStateDocument.ReadSetupOperationId(boundBytes, InstallationId));
        }
        finally
        {
            System.Security.Cryptography.CryptographicOperations.ZeroMemory(validBound);
            if (boundBytes is not null)
                System.Security.Cryptography.CryptographicOperations.ZeroMemory(boundBytes);
        }
    }

    [Fact]
    public void Read_setup_operation_id_rejects_recovery_required_and_a_mismatched_owner_receipt()
    {
        var initial = O46CentralSetupStateDocument.CreateInitialState(InstallationId);
        try
        {
            var recovery = JsonNode.Parse(initial)!.AsObject();
            var setupOperationId = recovery["SetupOperationId"]!.GetValue<Guid>();
            recovery["SchemaVersion"] = 2;
            recovery["Version"] = 1;
            recovery["Status"] = "RecoveryRequired";
            recovery["RecoveryCode"] = "owner-claim-outcome-unknown";
            recovery["RecoveryReason"] = "owner-claim-outcome-unknown";
            recovery["PendingAttempt"] = null;
            var recoveryBytes = Encoding.UTF8.GetBytes(recovery.ToJsonString());
            try
            {
                // Normal Owner mutation must remain blocked while the API can
                // still start its read-only recovery/reconciliation path.
                Assert.Throws<InvalidDataException>(() =>
                    O46CentralSetupStateDocument.ReadSetupOperationId(recoveryBytes, InstallationId));
                Assert.Equal(setupOperationId,
                    O46CentralSetupStateDocument.ReadSetupOperationIdForServiceStartup(recoveryBytes, InstallationId));
            }
            finally
            {
                System.Security.Cryptography.CryptographicOperations.ZeroMemory(recoveryBytes);
            }

            var mismatch = JsonNode.Parse(initial)!.AsObject();
            var operationId = mismatch["SetupOperationId"]!.GetValue<Guid>();
            mismatch["Status"] = "OwnerBound";
            mismatch["Receipts"] = new JsonObject
            {
                ["OwnerBound"] = new JsonObject
                {
                    ["Status"] = "Committed",
                    ["InstallationId"] = InstallationId.ToString("D"),
                    ["SetupOperationId"] = operationId.ToString("D"),
                    ["ReceiptId"] = "018f0000-0000-7000-8000-000000000049",
                    ["AccountId"] = "018f0000-0000-7000-8000-000000000048",
                    ["CreatedAtUtc"] = DateTimeOffset.UtcNow.ToString("O")
                }
            };
            var mismatchBytes = Encoding.UTF8.GetBytes(mismatch.ToJsonString());
            try
            {
                Assert.Throws<InvalidDataException>(() =>
                    O46CentralSetupStateDocument.ReadSetupOperationId(mismatchBytes, InstallationId));
            }
            finally
            {
                System.Security.Cryptography.CryptographicOperations.ZeroMemory(mismatchBytes);
            }
        }
        finally
        {
            System.Security.Cryptography.CryptographicOperations.ZeroMemory(initial);
        }
    }

    [Fact]
    public void V2_recovery_validates_receipt_prefix_and_requires_matching_unknown_pending_attempt()
    {
        var initial = O46CentralSetupStateDocument.CreateInitialState(InstallationId);
        try
        {
            var root = JsonNode.Parse(initial)!.AsObject();
            var operationId = root["SetupOperationId"]!.GetValue<Guid>();
            var accountId = Guid.CreateVersion7();
            var attemptId = Guid.CreateVersion7();
            const string fingerprint = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
            root["SchemaVersion"] = 2;
            root["Version"] = 2;
            root["Status"] = "RecoveryRequired";
            root["RecoveryCode"] = "owner-claim-outcome-unknown";
            root["RecoveryReason"] = "owner-claim-outcome-unknown";
            root["PendingAttempt"] = new JsonObject
            {
                ["InstallationId"] = InstallationId.ToString("D"),
                ["SetupOperationId"] = operationId.ToString("D"),
                ["ExpectedStage"] = "OwnerBound",
                ["ExpectedOwner"] = "IdentityAccess",
                ["AttemptId"] = attemptId.ToString("D"),
                ["ProcessInstanceId"] = Guid.CreateVersion7().ToString("D"),
                ["PayloadFingerprint"] = fingerprint,
                ["StartedAtUtc"] = DateTimeOffset.UtcNow.ToString("O"),
                ["Status"] = "OutcomeUnknown"
            };
            root["Receipts"] = new JsonObject
            {
                ["OwnerBound"] = new JsonObject
                {
                    ["Status"] = "Committed",
                    ["InstallationId"] = InstallationId.ToString("D"),
                    ["SetupOperationId"] = operationId.ToString("D"),
                    ["Owner"] = "IdentityAccess",
                    ["ReceiptId"] = operationId.ToString("D"),
                    ["ModuleReceiptId"] = operationId.ToString("D"),
                    ["AccountId"] = accountId.ToString("D"),
                    ["PayloadFingerprint"] = fingerprint,
                    ["CommittedAtUtc"] = DateTimeOffset.UtcNow.ToString("O"),
                    ["CreatedAtUtc"] = DateTimeOffset.UtcNow.ToString("O")
                }
            };
            var valid = Encoding.UTF8.GetBytes(root.ToJsonString());
            try
            {
                O46CentralSetupStateDocument.Validate(valid, InstallationId);

                var inProgress = JsonNode.Parse(valid)!.AsObject();
                inProgress["PendingAttempt"]!["Status"] = "InProgress";
                var invalidStatus = Encoding.UTF8.GetBytes(inProgress.ToJsonString());
                try
                {
                    Assert.Throws<InvalidDataException>(() =>
                        O46CentralSetupStateDocument.Validate(invalidStatus, InstallationId));
                }
                finally
                {
                    System.Security.Cryptography.CryptographicOperations.ZeroMemory(invalidStatus);
                }

                var mismatched = JsonNode.Parse(valid)!.AsObject();
                mismatched["PendingAttempt"]!["PayloadFingerprint"] =
                    "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
                var invalidFingerprint = Encoding.UTF8.GetBytes(mismatched.ToJsonString());
                try
                {
                    Assert.Throws<InvalidDataException>(() =>
                        O46CentralSetupStateDocument.Validate(invalidFingerprint, InstallationId));
                }
                finally
                {
                    System.Security.Cryptography.CryptographicOperations.ZeroMemory(invalidFingerprint);
                }

                var missingOwner = JsonNode.Parse(valid)!.AsObject();
                missingOwner["Receipts"] = new JsonObject
                {
                    ["OrganizationCreated"] = new JsonObject()
                };
                var invalidPrefix = Encoding.UTF8.GetBytes(missingOwner.ToJsonString());
                try
                {
                    Assert.Throws<InvalidDataException>(() =>
                        O46CentralSetupStateDocument.Validate(invalidPrefix, InstallationId));
                }
                finally
                {
                    System.Security.Cryptography.CryptographicOperations.ZeroMemory(invalidPrefix);
                }
            }
            finally
            {
                System.Security.Cryptography.CryptographicOperations.ZeroMemory(valid);
            }
        }
        finally
        {
            System.Security.Cryptography.CryptographicOperations.ZeroMemory(initial);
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
    public void First_run_input_snapshot_is_bound_to_installation_operation_and_canonical_fingerprint()
    {
        var initial = O46CentralSetupStateDocument.CreateInitialState(InstallationId);
        try
        {
            var root = JsonNode.Parse(initial)!.AsObject();
            root["SchemaVersion"] = 2;
            root["Version"] = 0;
            root["RecoveryCode"] = null;
            root["PendingAttempt"] = null;
            root["CompletedAtUtc"] = null;
            var operationId = root["SetupOperationId"]!.GetValue<Guid>();
            var snapshot = InitialSetupInputSnapshot.Create(
                InstallationId, operationId, "فروشگاه نمونه", 1405, DateTimeOffset.UtcNow);
            root["FirstRunInputs"] = new JsonObject
            {
                ["ContractVersion"] = 1,
                ["InstallationId"] = InstallationId.ToString("D"),
                ["SetupOperationId"] = operationId.ToString("D"),
                ["ShopDisplayName"] = snapshot.ShopDisplayName,
                ["JalaliFiscalYear"] = snapshot.JalaliFiscalYear,
                ["PayloadFingerprint"] = snapshot.PayloadFingerprint,
                ["CapturedAtUtc"] = snapshot.CapturedAtUtc.ToString("O")
            };
            var valid = Encoding.UTF8.GetBytes(root.ToJsonString());
            try
            {
                O46CentralSetupStateDocument.Validate(valid, InstallationId);
            }
            finally
            {
                System.Security.Cryptography.CryptographicOperations.ZeroMemory(valid);
            }

            root["FirstRunInputs"]!["PayloadFingerprint"] =
                "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
            var invalid = Encoding.UTF8.GetBytes(root.ToJsonString());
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
            System.Security.Cryptography.CryptographicOperations.ZeroMemory(initial);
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