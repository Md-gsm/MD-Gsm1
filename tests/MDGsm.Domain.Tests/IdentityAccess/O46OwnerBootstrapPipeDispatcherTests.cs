using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using MDGsm.IdentityAccess.Application;
using MDGsm.Application.Setup;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

public sealed class O46OwnerBootstrapPipeDispatcherTests
{
    private static readonly WindowsLogonSessionBinding Binding =
        new("S-1-5-21-100-200-300-1001", 0x0000000100000042, 3,
            Guid.Parse("7d0f96c6-1b1d-4c8f-a5ab-1db5d2f15a90"));

    private static readonly Guid ChallengeId =
        Guid.Parse("018f0000-0000-7000-8000-000000000046");

    private static readonly Guid AccountGuid =
        Guid.Parse("018f0000-0000-7000-8000-000000000047");

    private static readonly Guid ReceiptId =
        Guid.Parse("018f0000-0000-7000-8000-000000000048");

    private const string ClaimFingerprint =
        "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";

    [Fact]
    public async Task Prepare_operation_persists_shop_and_jalali_year_before_owner_issue()
    {
        var application = new FakeApplication();
        var inputStore = new FakeInputSnapshotStore();
        var dispatcher = new O46OwnerBootstrapPipeDispatcher(
            application, new FakeSetupReceiptWriter(), inputStore);
        var request = Encoding.UTF8.GetBytes(JsonSerializer.Serialize(new
        {
            protocolVersion = O46OwnerBootstrapPipeDispatcher.ProtocolVersion,
            operation = "prepare",
            shopDisplayName = "فروشگاه نمونه",
            jalaliFiscalYear = 1405
        }));

        var response = await dispatcher.DispatchAsync(request, Binding);

        Assert.Equal(1, inputStore.SaveCalls);
        Assert.Equal("فروشگاه نمونه", inputStore.ShopDisplayName);
        Assert.Equal(1405, inputStore.JalaliFiscalYear);
        Assert.Equal(0, application.IssueCalls);
        Assert.Equal(0, application.ClaimCalls);
        Assert.All(request, value => Assert.Equal(0, value));
        using var document = JsonDocument.Parse(response);
        Assert.Equal("prepared", document.RootElement.GetProperty("status").GetString());
        Assert.Equal(inputStore.SetupOperationId, document.RootElement.GetProperty("setupOperationId").GetGuid());
        CryptographicOperations.ZeroMemory(response);
    }

    [Fact]
    public async Task Owner_issue_is_blocked_until_shop_and_fiscal_year_snapshot_is_durable()
    {
        var application = new FakeApplication();
        var inputStore = new FakeInputSnapshotStore { HasSnapshot = false };
        var dispatcher = new O46OwnerBootstrapPipeDispatcher(
            application, new FakeSetupReceiptWriter(), inputStore);
        var request = Encoding.UTF8.GetBytes(JsonSerializer.Serialize(new
        {
            protocolVersion = O46OwnerBootstrapPipeDispatcher.ProtocolVersion,
            operation = "issue",
            username = "owner",
            password = "test-only-secret",
            displayName = "Owner",
            email = "owner@example.invalid",
        }));

        var response = await dispatcher.DispatchAsync(request, Binding);

        Assert.Equal(0, application.IssueCalls);
        Assert.All(request, value => Assert.Equal(0, value));
        using var document = JsonDocument.Parse(response);
        Assert.Equal("unavailable", document.RootElement.GetProperty("status").GetString());
        CryptographicOperations.ZeroMemory(response);
    }

    [Fact]
    public async Task Prepare_operation_fails_closed_when_platform_snapshot_store_is_missing()
    {
        var dispatcher = new O46OwnerBootstrapPipeDispatcher(new FakeApplication());
        var request = Encoding.UTF8.GetBytes(JsonSerializer.Serialize(new
        {
            protocolVersion = O46OwnerBootstrapPipeDispatcher.ProtocolVersion,
            operation = "prepare",
            shopDisplayName = "فروشگاه نمونه",
            jalaliFiscalYear = 1405
        }));

        var response = await dispatcher.DispatchAsync(request, Binding);

        using var document = JsonDocument.Parse(response);
        Assert.Equal("unavailable", document.RootElement.GetProperty("status").GetString());
        Assert.All(request, value => Assert.Equal(0, value));
        CryptographicOperations.ZeroMemory(response);
    }

    [Fact]
    public async Task Prepare_allows_exact_replay_after_owner_is_bound_without_writing_again()
    {
        var application = new FakeApplication();
        var inputStore = new FakeInputSnapshotStore();
        var receiptWriter = new FakeSetupReceiptWriter
        {
            SetupGateStatus = O46OwnerBootstrapSetupGateStatus.OwnerAlreadyBound
        };
        var dispatcher = new O46OwnerBootstrapPipeDispatcher(
            application, receiptWriter, inputStore);
        var request = Encoding.UTF8.GetBytes(JsonSerializer.Serialize(new
        {
            protocolVersion = O46OwnerBootstrapPipeDispatcher.ProtocolVersion,
            operation = "prepare",
            shopDisplayName = "فروشگاه آزمون",
            jalaliFiscalYear = 1405
        }));

        var response = await dispatcher.DispatchAsync(request, Binding);

        using var document = JsonDocument.Parse(response);
        Assert.Equal("prepared", document.RootElement.GetProperty("status").GetString());
        Assert.Equal(inputStore.SetupOperationId,
            document.RootElement.GetProperty("setupOperationId").GetGuid());
        Assert.Equal(0, inputStore.SaveCalls);
        Assert.Equal(1, receiptWriter.GateReads);
        Assert.All(request, value => Assert.Equal(0, value));
        CryptographicOperations.ZeroMemory(response);
    }

    [Fact]
    public async Task Prepare_rejects_changed_inputs_after_owner_is_bound()
    {
        var application = new FakeApplication();
        var inputStore = new FakeInputSnapshotStore();
        var receiptWriter = new FakeSetupReceiptWriter
        {
            SetupGateStatus = O46OwnerBootstrapSetupGateStatus.OwnerAlreadyBound
        };
        var dispatcher = new O46OwnerBootstrapPipeDispatcher(
            application, receiptWriter, inputStore);
        var request = Encoding.UTF8.GetBytes(JsonSerializer.Serialize(new
        {
            protocolVersion = O46OwnerBootstrapPipeDispatcher.ProtocolVersion,
            operation = "prepare",
            shopDisplayName = "فروشگاه تغییر یافته",
            jalaliFiscalYear = 1406
        }));

        var response = await dispatcher.DispatchAsync(request, Binding);

        using var document = JsonDocument.Parse(response);
        Assert.Equal("unavailable", document.RootElement.GetProperty("status").GetString());
        Assert.Equal(0, inputStore.SaveCalls);
        Assert.Equal(1, receiptWriter.GateReads);
        Assert.All(request, value => Assert.Equal(0, value));
        CryptographicOperations.ZeroMemory(response);
    }

    [Fact]
    public async Task Valid_claim_dispatches_only_the_bounded_challenge_and_zeroes_all_request_buffers()
    {
        var application = new FakeApplication();
        var receiptWriter = new FakeSetupReceiptWriter();
        var dispatcher = new O46OwnerBootstrapPipeDispatcher(application, receiptWriter, new FakeInputSnapshotStore());
        var challenge = RandomNumberGenerator.GetBytes(32);
        var request = Encoding.UTF8.GetBytes(JsonSerializer.Serialize(new
        {
            protocolVersion = O46OwnerBootstrapPipeDispatcher.ProtocolVersion,
            operation = "claim",
            challengeId = ChallengeId.ToString("D"),
            challenge = Convert.ToBase64String(challenge)
        }));

        var response = await dispatcher.DispatchAsync(request, Binding);

        Assert.Equal(challenge, application.CapturedChallenge);
        Assert.NotNull(application.ReceivedChallengeBuffer);
        Assert.All(application.ReceivedChallengeBuffer!, value => Assert.Equal(0, value));
        Assert.All(request, value => Assert.Equal(0, value));
        Assert.Equal(1, application.ClaimCalls);
        Assert.Equal(0, application.IssueCalls);
        Assert.Equal(1, receiptWriter.WriteCalls);
        Assert.Equal(AccountGuid, receiptWriter.AccountId);
        Assert.Equal(ReceiptId, receiptWriter.ReceiptId);
        Assert.Equal(ClaimFingerprint, receiptWriter.PayloadFingerprint);

        using var document = JsonDocument.Parse(response);
        Assert.Equal("claimed", document.RootElement.GetProperty("status").GetString());
        Assert.Equal(AccountGuid, document.RootElement.GetProperty("accountId").GetGuid());
        Assert.Equal(ReceiptId, document.RootElement.GetProperty("receiptId").GetGuid());
        Assert.False(document.RootElement.TryGetProperty("challenge", out _));

        CryptographicOperations.ZeroMemory(challenge);
        CryptographicOperations.ZeroMemory(application.CapturedChallenge!);
        CryptographicOperations.ZeroMemory(response);
    }

    [Theory]
    [InlineData(true, "claimed", true, true)]
    [InlineData(false, "claimed", true, true)]
    [InlineData(true, "challenge-issued", false, false)]
    [InlineData(true, "outcome-unknown", false, false)]
    [InlineData(true, "unavailable", false, false)]
    public void One_time_endpoint_closes_only_for_a_complete_claim_receipt(
        bool validVersion,
        string status,
        bool includeAccount,
        bool includeReceipt)
    {
        var reply = new Dictionary<string, object?>
        {
            ["protocolVersion"] = validVersion ? 1 : 2,
            ["status"] = status
        };
        if (includeAccount)
            reply["accountId"] = AccountGuid;
        if (includeReceipt)
            reply["receiptId"] = ReceiptId;

        var payload = JsonSerializer.SerializeToUtf8Bytes(reply);
        Assert.Equal(
            validVersion && status == "claimed" && includeAccount && includeReceipt,
            O46OwnerBootstrapPipeDispatcher.IsSuccessfulOwnerClaimReply(payload));
        CryptographicOperations.ZeroMemory(payload);
    }

    [Theory]
    [InlineData(O46BootstrapJournalPhase.Claimed, true)]
    [InlineData(O46BootstrapJournalPhase.PreparedForClaim, false)]
    [InlineData(O46BootstrapJournalPhase.Issued, false)]
    [InlineData(O46BootstrapJournalPhase.PreparedForIssue, false)]
    public void Only_a_committed_owner_journal_phase_is_terminal_for_the_one_time_endpoint(
        O46BootstrapJournalPhase phase,
        bool expected)
    {
        Assert.Equal(expected, O46OwnerBootstrapPipeDispatcher.IsTerminalOwnerJournalPhase(phase));
    }

    [Fact]
    public void One_time_endpoint_does_not_close_for_malformed_or_empty_receipt_reply()
    {
        Assert.False(O46OwnerBootstrapPipeDispatcher.IsSuccessfulOwnerClaimReply(
            Encoding.UTF8.GetBytes("{")));
        Assert.False(O46OwnerBootstrapPipeDispatcher.IsSuccessfulOwnerClaimReply(
            Encoding.UTF8.GetBytes("""{"protocolVersion":1,"status":"claimed","accountId":"00000000-0000-0000-0000-000000000000","receiptId":"00000000-0000-0000-0000-000000000000"}""")));
    }

    [Theory]
    [InlineData("{")]
    [InlineData("[]")]
    [InlineData("{\"protocolVersion\":1,\"operation\":\"claim\",\"operation\":\"claim\"}")]
    [InlineData("{\"protocolVersion\":1,\"operation\":\"claim\",\"challengeId\":\"018f0000-0000-7000-8000-000000000046\",\"challenge\":\"@@@\"}")]
    [InlineData("{\"protocolVersion\":1,\"operation\":\"claim\",\"challengeId\":\"018f0000-0000-7000-8000-000000000046\",\"challenge\":\"AA==\",\"extra\":true}")]
    public async Task Malformed_duplicate_or_unexpected_fields_are_rejected_without_application_calls(string json)
    {
        var application = new FakeApplication();
        var dispatcher = new O46OwnerBootstrapPipeDispatcher(application);
        var request = Encoding.UTF8.GetBytes(json);

        var response = await dispatcher.DispatchAsync(request, Binding);

        Assert.Equal(0, application.ClaimCalls);
        Assert.Equal(0, application.IssueCalls);
        Assert.All(request, value => Assert.Equal(0, value));
        using var document = JsonDocument.Parse(response);
        Assert.Equal("invalid-request", document.RootElement.GetProperty("status").GetString());
        CryptographicOperations.ZeroMemory(response);
    }

    [Fact]
    public async Task Unsupported_protocol_version_is_rejected_without_dispatch()
    {
        var application = new FakeApplication();
        var dispatcher = new O46OwnerBootstrapPipeDispatcher(application);
        var request = Encoding.UTF8.GetBytes(
            "{\"protocolVersion\":2,\"operation\":\"claim\"}");

        var response = await dispatcher.DispatchAsync(request, Binding);

        Assert.Equal(0, application.ClaimCalls);
        Assert.Equal(0, application.IssueCalls);
        Assert.All(request, value => Assert.Equal(0, value));
        using var document = JsonDocument.Parse(response);
        Assert.Equal("invalid-protocol", document.RootElement.GetProperty("status").GetString());
        CryptographicOperations.ZeroMemory(response);
    }

    [Theory]
    [InlineData("issue", O46OwnerBootstrapSetupGateStatus.RecoveryRequired, "recovery-required")]
    [InlineData("claim", O46OwnerBootstrapSetupGateStatus.RecoveryRequired, "recovery-required")]
    [InlineData("issue", O46OwnerBootstrapSetupGateStatus.OwnerAlreadyBound, "denied")]
    [InlineData("claim", O46OwnerBootstrapSetupGateStatus.OwnerAlreadyBound, "denied")]
    public async Task Normal_owner_issue_and_claim_are_blocked_by_the_durable_central_setup_gate(
        string operation,
        O46OwnerBootstrapSetupGateStatus gateStatus,
        string expectedWireStatus)
    {
        var application = new FakeApplication();
        var receiptWriter = new FakeSetupReceiptWriter { SetupGateStatus = gateStatus };
        var dispatcher = new O46OwnerBootstrapPipeDispatcher(application, receiptWriter, new FakeInputSnapshotStore());
        var challenge = RandomNumberGenerator.GetBytes(32);
        var request = operation == "issue"
            ? Encoding.UTF8.GetBytes(JsonSerializer.Serialize(new
            {
                protocolVersion = O46OwnerBootstrapPipeDispatcher.ProtocolVersion,
                operation = "issue",
                username = "owner",
                password = "test-only-secret",
                displayName = "Owner",
                email = "owner@example.invalid",
            }))
            : CreateClaimRequest(challenge);

        var response = await dispatcher.DispatchAsync(request, Binding);

        Assert.All(request, value => Assert.Equal(0, value));
        Assert.Equal(1, receiptWriter.GateReads);
        Assert.Equal(0, application.IssueCalls);
        Assert.Equal(0, application.ClaimCalls);
        Assert.Equal(0, receiptWriter.WriteCalls);
        using var document = JsonDocument.Parse(response);
        Assert.Equal(expectedWireStatus, document.RootElement.GetProperty("status").GetString());
        CryptographicOperations.ZeroMemory(challenge);
        CryptographicOperations.ZeroMemory(response);
    }

    [Fact]
    public async Task Status_reports_platform_recovery_even_when_o46_journal_has_no_recovery()
    {
        var application = new FakeApplication();
        var receiptWriter = new FakeSetupReceiptWriter
        {
            SetupGateStatus = O46OwnerBootstrapSetupGateStatus.RecoveryRequired
        };
        var dispatcher = new O46OwnerBootstrapPipeDispatcher(application, receiptWriter, new FakeInputSnapshotStore());
        var request = Encoding.UTF8.GetBytes(JsonSerializer.Serialize(new
        {
            protocolVersion = O46OwnerBootstrapPipeDispatcher.ProtocolVersion,
            operation = "status"
        }));

        var response = await dispatcher.DispatchAsync(request, Binding);

        Assert.All(request, value => Assert.Equal(0, value));
        Assert.Equal(1, receiptWriter.GateReads);
        Assert.Equal(0, application.IssueCalls);
        Assert.Equal(0, application.ClaimCalls);
        Assert.Equal(0, receiptWriter.WriteCalls);
        using var document = JsonDocument.Parse(response);
        Assert.Equal("recovery-required", document.RootElement.GetProperty("status").GetString());
        CryptographicOperations.ZeroMemory(response);
    }

    [Fact]
    public async Task Status_operation_is_read_only_and_returns_only_recovery_classification()
    {
        var application = new FakeApplication();
        var receiptWriter = new FakeSetupReceiptWriter();
        var dispatcher = new O46OwnerBootstrapPipeDispatcher(application, receiptWriter, new FakeInputSnapshotStore());
        var request = Encoding.UTF8.GetBytes(JsonSerializer.Serialize(new
        {
            protocolVersion = O46OwnerBootstrapPipeDispatcher.ProtocolVersion,
            operation = "status"
        }));

        var response = await dispatcher.DispatchAsync(request, Binding);

        Assert.All(request, value => Assert.Equal(0, value));
        Assert.Equal(0, application.IssueCalls);
        Assert.Equal(0, application.ClaimCalls);
        Assert.Equal(0, receiptWriter.WriteCalls);
        using var document = JsonDocument.Parse(response);
        Assert.Equal("no-recovery-required", document.RootElement.GetProperty("status").GetString());
        CryptographicOperations.ZeroMemory(response);
    }

    [Fact]
    public async Task Explicit_recover_operation_is_distinct_from_issue_and_claim()
    {
        var application = new FakeApplication();
        var receiptWriter = new FakeSetupReceiptWriter();
        var dispatcher = new O46OwnerBootstrapPipeDispatcher(application, receiptWriter, new FakeInputSnapshotStore());
        var request = Encoding.UTF8.GetBytes(JsonSerializer.Serialize(new
        {
            protocolVersion = O46OwnerBootstrapPipeDispatcher.ProtocolVersion,
            operation = "recover"
        }));

        var response = await dispatcher.DispatchAsync(request, Binding);

        Assert.All(request, value => Assert.Equal(0, value));
        Assert.Equal(0, application.IssueCalls);
        Assert.Equal(0, application.ClaimCalls);
        Assert.Equal(0, receiptWriter.WriteCalls);
        using var document = JsonDocument.Parse(response);
        Assert.Equal("no-recovery-required", document.RootElement.GetProperty("status").GetString());
        CryptographicOperations.ZeroMemory(response);
    }

    [Fact]
    public async Task Explicit_recover_is_blocked_before_journal_reconciliation_when_durable_inputs_are_missing()
    {
        var application = new FakeApplication
        {
            RecoveryResult = new O46OwnerBootstrapStartResult(
                null,
                new O46ClaimOwnerResult("COMMITTED_MATCH", AccountGuid, ReceiptId)
                { PayloadFingerprint = ClaimFingerprint })
        };
        var receiptWriter = new FakeSetupReceiptWriter
        {
            SetupGateStatus = O46OwnerBootstrapSetupGateStatus.RecoveryRequired
        };
        var inputStore = new FakeInputSnapshotStore { HasSnapshot = false };
        var dispatcher = new O46OwnerBootstrapPipeDispatcher(application, receiptWriter, inputStore);
        var request = Encoding.UTF8.GetBytes(JsonSerializer.Serialize(new
        {
            protocolVersion = O46OwnerBootstrapPipeDispatcher.ProtocolVersion,
            operation = "recover"
        }));

        var response = await dispatcher.DispatchAsync(request, Binding);

        Assert.All(request, value => Assert.Equal(0, value));
        Assert.Equal(0, application.RecoverCalls);
        Assert.Equal(0, receiptWriter.GateReads);
        Assert.Equal(0, receiptWriter.WriteCalls);
        using var document = JsonDocument.Parse(response);
        Assert.Equal("unavailable", document.RootElement.GetProperty("status").GetString());
        CryptographicOperations.ZeroMemory(response);
    }

    [Fact]
    public async Task Recover_reports_platform_recovery_not_available_when_o46_has_no_recovery_record()
    {
        var application = new FakeApplication();
        var receiptWriter = new FakeSetupReceiptWriter
        {
            SetupGateStatus = O46OwnerBootstrapSetupGateStatus.RecoveryRequired
        };
        var dispatcher = new O46OwnerBootstrapPipeDispatcher(application, receiptWriter, new FakeInputSnapshotStore());
        var request = Encoding.UTF8.GetBytes(JsonSerializer.Serialize(new
        {
            protocolVersion = O46OwnerBootstrapPipeDispatcher.ProtocolVersion,
            operation = "recover"
        }));

        var response = await dispatcher.DispatchAsync(request, Binding);

        Assert.All(request, value => Assert.Equal(0, value));
        Assert.Equal(1, receiptWriter.GateReads);
        Assert.Equal(1, application.RecoverCalls);
        Assert.Equal(0, application.IssueCalls);
        Assert.Equal(0, application.ClaimCalls);
        Assert.Equal(0, receiptWriter.WriteCalls);
        using var document = JsonDocument.Parse(response);
        Assert.Equal("recovery-not-available", document.RootElement.GetProperty("status").GetString());
        CryptographicOperations.ZeroMemory(response);
    }

    [Fact]
    public async Task Explicit_recover_records_owner_bound_receipt_only_after_exact_committed_match()
    {
        var application = new FakeApplication
        {
            RecoveryResult = new O46OwnerBootstrapStartResult(
                null,
                new O46ClaimOwnerResult("COMMITTED_MATCH", AccountGuid, ReceiptId)
                { PayloadFingerprint = ClaimFingerprint })
        };
        var receiptWriter = new FakeSetupReceiptWriter
        {
            SetupGateStatus = O46OwnerBootstrapSetupGateStatus.RecoveryRequired
        };
        var dispatcher = new O46OwnerBootstrapPipeDispatcher(application, receiptWriter, new FakeInputSnapshotStore());
        var request = Encoding.UTF8.GetBytes(JsonSerializer.Serialize(new
        {
            protocolVersion = O46OwnerBootstrapPipeDispatcher.ProtocolVersion,
            operation = "recover"
        }));

        var response = await dispatcher.DispatchAsync(request, Binding);

        Assert.All(request, value => Assert.Equal(0, value));
        Assert.Equal(1, receiptWriter.GateReads);
        Assert.Equal(1, application.RecoverCalls);
        Assert.Equal(0, application.IssueCalls);
        Assert.Equal(0, application.ClaimCalls);
        Assert.Equal(1, receiptWriter.WriteCalls);
        Assert.Equal(AccountGuid, receiptWriter.AccountId);
        Assert.Equal(ReceiptId, receiptWriter.ReceiptId);
        Assert.Equal(ClaimFingerprint, receiptWriter.PayloadFingerprint);
        using var document = JsonDocument.Parse(response);
        Assert.Equal("claimed", document.RootElement.GetProperty("status").GetString());
        Assert.Equal(AccountGuid, document.RootElement.GetProperty("accountId").GetGuid());
        Assert.Equal(ReceiptId, document.RootElement.GetProperty("receiptId").GetGuid());
        Assert.False(document.RootElement.TryGetProperty("challenge", out _));
        CryptographicOperations.ZeroMemory(response);
    }

    [Fact]
    public async Task Explicit_recover_is_not_reported_successful_when_owner_bound_receipt_write_fails()
    {
        var application = new FakeApplication
        {
            RecoveryResult = new O46OwnerBootstrapStartResult(
                null,
                new O46ClaimOwnerResult("COMMITTED_MATCH", AccountGuid, ReceiptId)
                { PayloadFingerprint = ClaimFingerprint })
        };
        var receiptWriter = new FakeSetupReceiptWriter
        {
            Failure = new IOException("test-only owner-bound receipt write failure")
        };
        var dispatcher = new O46OwnerBootstrapPipeDispatcher(application, receiptWriter, new FakeInputSnapshotStore());
        var request = Encoding.UTF8.GetBytes(JsonSerializer.Serialize(new
        {
            protocolVersion = O46OwnerBootstrapPipeDispatcher.ProtocolVersion,
            operation = "recover"
        }));

        var response = await dispatcher.DispatchAsync(request, Binding);

        Assert.All(request, value => Assert.Equal(0, value));
        Assert.Equal(1, application.RecoverCalls);
        Assert.Equal(0, application.IssueCalls);
        Assert.Equal(0, application.ClaimCalls);
        Assert.Equal(1, receiptWriter.WriteCalls);
        Assert.Equal(AccountGuid, receiptWriter.AccountId);
        Assert.Equal(ReceiptId, receiptWriter.ReceiptId);
        Assert.Equal(ClaimFingerprint, receiptWriter.PayloadFingerprint);
        using var document = JsonDocument.Parse(response);
        Assert.Equal("unavailable", document.RootElement.GetProperty("status").GetString());
        Assert.False(document.RootElement.TryGetProperty("accountId", out _));
        Assert.False(document.RootElement.TryGetProperty("receiptId", out _));
        CryptographicOperations.ZeroMemory(response);
    }

    [Fact]
    public async Task Explicit_recover_rejects_non_idempotent_claim_outcome_without_writing_owner_receipt()
    {
        var application = new FakeApplication
        {
            RecoveryResult = new O46OwnerBootstrapStartResult(
                null,
                new O46ClaimOwnerResult("CLAIMED_NOW", AccountGuid, ReceiptId))
        };
        var receiptWriter = new FakeSetupReceiptWriter();
        var dispatcher = new O46OwnerBootstrapPipeDispatcher(application, receiptWriter, new FakeInputSnapshotStore());
        var request = Encoding.UTF8.GetBytes(JsonSerializer.Serialize(new
        {
            protocolVersion = O46OwnerBootstrapPipeDispatcher.ProtocolVersion,
            operation = "recover"
        }));

        var response = await dispatcher.DispatchAsync(request, Binding);

        Assert.All(request, value => Assert.Equal(0, value));
        Assert.Equal(1, application.RecoverCalls);
        Assert.Equal(0, application.IssueCalls);
        Assert.Equal(0, application.ClaimCalls);
        Assert.Equal(0, receiptWriter.WriteCalls);
        using var document = JsonDocument.Parse(response);
        Assert.Equal("unavailable", document.RootElement.GetProperty("status").GetString());
        CryptographicOperations.ZeroMemory(response);
    }

    [Fact]
    public async Task Unauthorized_application_result_is_normalized_to_denied()
    {
        var application = new FakeApplication
        {
            Failure = new UnauthorizedAccessException("test-only")
        };
        var dispatcher = new O46OwnerBootstrapPipeDispatcher(application, new FakeSetupReceiptWriter(), new FakeInputSnapshotStore());
        var challenge = RandomNumberGenerator.GetBytes(32);
        var request = CreateClaimRequest(challenge);

        var response = await dispatcher.DispatchAsync(request, Binding);

        Assert.All(request, value => Assert.Equal(0, value));
        Assert.NotNull(application.ReceivedChallengeBuffer);
        Assert.All(application.ReceivedChallengeBuffer!, value => Assert.Equal(0, value));
        using var document = JsonDocument.Parse(response);
        Assert.Equal("denied", document.RootElement.GetProperty("status").GetString());
        CryptographicOperations.ZeroMemory(challenge);
        CryptographicOperations.ZeroMemory(response);
    }

    [Fact]
    public async Task Cancellation_propagates_and_still_zeroes_the_request_and_challenge_buffers()
    {
        var application = new FakeApplication
        {
            Failure = new OperationCanceledException("test-only")
        };
        var dispatcher = new O46OwnerBootstrapPipeDispatcher(application, new FakeSetupReceiptWriter(), new FakeInputSnapshotStore());
        var challenge = RandomNumberGenerator.GetBytes(32);
        var request = CreateClaimRequest(challenge);

        await Assert.ThrowsAsync<OperationCanceledException>(
            () => dispatcher.DispatchAsync(request, Binding));

        Assert.All(request, value => Assert.Equal(0, value));
        Assert.NotNull(application.ReceivedChallengeBuffer);
        Assert.All(application.ReceivedChallengeBuffer!, value => Assert.Equal(0, value));
        CryptographicOperations.ZeroMemory(challenge);
    }

    [Fact]
    public async Task Claim_is_not_reported_successful_when_setup_receipt_commit_fails()
    {
        var application = new FakeApplication();
        var receiptWriter = new FakeSetupReceiptWriter
        {
            Failure = new IOException("test-only setup state write failure")
        };
        var dispatcher = new O46OwnerBootstrapPipeDispatcher(application, receiptWriter, new FakeInputSnapshotStore());
        var challenge = RandomNumberGenerator.GetBytes(32);
        var request = CreateClaimRequest(challenge);

        var response = await dispatcher.DispatchAsync(request, Binding);

        using var document = JsonDocument.Parse(response);
        Assert.Equal("unavailable", document.RootElement.GetProperty("status").GetString());
        Assert.Equal(1, application.ClaimCalls);
        Assert.Equal(1, receiptWriter.WriteCalls);
        Assert.Equal(ReceiptId, receiptWriter.ReceiptId);
        Assert.All(request, value => Assert.Equal(0, value));
        CryptographicOperations.ZeroMemory(challenge);
        CryptographicOperations.ZeroMemory(response);
    }

    [Fact]
    public async Task Unknown_application_failure_is_fail_closed_as_unavailable()
    {
        var application = new FakeApplication
        {
            Failure = new InvalidOperationException("test-only")
        };
        var dispatcher = new O46OwnerBootstrapPipeDispatcher(application, new FakeSetupReceiptWriter(), new FakeInputSnapshotStore());
        var challenge = RandomNumberGenerator.GetBytes(32);
        var request = CreateClaimRequest(challenge);

        var response = await dispatcher.DispatchAsync(request, Binding);

        Assert.All(request, value => Assert.Equal(0, value));
        using var document = JsonDocument.Parse(response);
        Assert.Equal("unavailable", document.RootElement.GetProperty("status").GetString());
        CryptographicOperations.ZeroMemory(challenge);
        CryptographicOperations.ZeroMemory(response);
    }

    private static byte[] CreateClaimRequest(byte[] challenge) =>
        Encoding.UTF8.GetBytes(JsonSerializer.Serialize(new
        {
            protocolVersion = O46OwnerBootstrapPipeDispatcher.ProtocolVersion,
            operation = "claim",
            challengeId = ChallengeId.ToString("D"),
            challenge = Convert.ToBase64String(challenge)
        }));

    private sealed class FakeInputSnapshotStore : IInitialSetupInputSnapshotStore
    {
        private InitialSetupInputSnapshot? _snapshot =
            InitialSetupInputSnapshot.Create(
                Guid.Parse("018f0000-0000-7000-8000-000000000046"),
                O46OwnerBootstrapPipeDispatcherTests.ReceiptId,
                "فروشگاه آزمون",
                1405,
                DateTimeOffset.UtcNow);

        public int SaveCalls { get; private set; }
        public string? ShopDisplayName { get; private set; }
        public int? JalaliFiscalYear { get; private set; }
        public bool HasSnapshot { get; set; } = true;
        public Guid SetupOperationId =>
            O46OwnerBootstrapPipeDispatcherTests.ReceiptId;

        public ValueTask<InitialSetupInputSnapshot> SaveAsync(
            string shopDisplayName,
            int jalaliFiscalYear,
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            SaveCalls++;
            ShopDisplayName = shopDisplayName;
            JalaliFiscalYear = jalaliFiscalYear;
            var snapshot = InitialSetupInputSnapshot.Create(
                Guid.Parse("018f0000-0000-7000-8000-000000000046"),
                SetupOperationId,
                shopDisplayName,
                jalaliFiscalYear,
                DateTimeOffset.UtcNow);
            _snapshot = snapshot;
            return ValueTask.FromResult(snapshot);
        }

        public ValueTask<InitialSetupInputSnapshot?> ReadAsync(CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            return ValueTask.FromResult(HasSnapshot ? _snapshot : null);
        }
    }

    private sealed class FakeSetupReceiptWriter : IO46OwnerBootstrapSetupReceiptWriter
    {
        public int WriteCalls { get; private set; }
        public Guid AccountId { get; private set; }
        public Guid ReceiptId { get; private set; }
        public string? PayloadFingerprint { get; private set; }
        public Exception? Failure { get; init; }
        public O46OwnerBootstrapSetupGateStatus SetupGateStatus { get; init; } =
            O46OwnerBootstrapSetupGateStatus.OwnerBootstrapAllowed;
        public int GateReads { get; private set; }

        public Task<O46OwnerBootstrapSetupGateStatus> GetSetupGateStatusAsync(
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();
            GateReads++;
            return Task.FromResult(SetupGateStatus);
        }

        public Task RecordOwnerBoundAsync(
            Guid accountId,
            Guid receiptId,
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();
            WriteCalls++;
            AccountId = accountId;
            ReceiptId = receiptId;
            return Failure is null ? Task.CompletedTask : Task.FromException(Failure);
        }

        public Task RecordOwnerBoundAsync(
            Guid accountId,
            Guid receiptId,
            string payloadFingerprint,
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();
            WriteCalls++;
            AccountId = accountId;
            ReceiptId = receiptId;
            PayloadFingerprint = payloadFingerprint;
            return Failure is null ? Task.CompletedTask : Task.FromException(Failure);
        }
    }

    private sealed class FakeApplication : IO46OwnerBootstrapApplication
    {
        public int IssueCalls { get; private set; }
        public int ClaimCalls { get; private set; }
        public int RecoverCalls { get; private set; }
        public O46OwnerBootstrapStartResult? RecoveryResult { get; init; }
        public byte[]? CapturedChallenge { get; private set; }
        public byte[]? ReceivedChallengeBuffer { get; private set; }
        public Exception? Failure { get; init; }

        public Task<O46IssuedChallenge> IssueInitialOwnerAsync(
            O46InitialProductOwnerInput input,
            WindowsLogonSessionBinding clientBinding,
            CancellationToken cancellationToken = default)
        {
            IssueCalls++;
            return Task.FromException<O46IssuedChallenge>(
                new NotSupportedException("The pipe dispatcher test fake does not issue bootstrap challenges."));
        }

        public Task<O46ClaimOwnerResult> ClaimInitialOwnerAsync(
            Guid challengeId,
            byte[] rawChallenge,
            WindowsLogonSessionBinding clientBinding,
            CancellationToken cancellationToken = default)
        {
            ClaimCalls++;
            ReceivedChallengeBuffer = rawChallenge;
            CapturedChallenge = rawChallenge.ToArray();

            if (Failure is not null)
                return Task.FromException<O46ClaimOwnerResult>(Failure);

            return Task.FromResult(new O46ClaimOwnerResult(
                "CLAIMED_NOW",
                MDGsm.IdentityAccess.Domain.AccountId.From(AccountGuid).Value,
                ReceiptId)
            {
                PayloadFingerprint = ClaimFingerprint
            });
        }

        public Task<O46OwnerBootstrapStartResult> RecoverInitialOwnerAsync(
            WindowsLogonSessionBinding clientBinding,
            CancellationToken cancellationToken = default)
        {
            RecoverCalls++;
            cancellationToken.ThrowIfCancellationRequested();
            if (Failure is not null)
                return Task.FromException<O46OwnerBootstrapStartResult>(Failure);
            return Task.FromResult(
                RecoveryResult ?? new O46OwnerBootstrapStartResult(null, null));
        }
    }
}
