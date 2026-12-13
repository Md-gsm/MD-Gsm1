using System;
using MDGsm.Organization.Application;
using MDGsm.Organization.Domain;
using Xunit;

namespace MDGsm.Domain.Tests.Organization;

public sealed class CreateFirstRunOrganizationCommandTests
{
    [Fact]
    public void Requires_installation_operation_and_shop_input()
    {
        var input = FirstRunOrganizationInput.Create("فروشگاه مرکزی");

        Assert.Throws<ArgumentException>(() =>
            CreateFirstRunOrganizationCommand.Create(Guid.Empty, Guid.NewGuid(), input));
        Assert.Throws<ArgumentException>(() =>
            CreateFirstRunOrganizationCommand.Create(Guid.NewGuid(), Guid.Empty, input));
        Assert.Throws<ArgumentNullException>(() =>
            CreateFirstRunOrganizationCommand.Create(Guid.NewGuid(), Guid.NewGuid(), null!));
    }

    [Fact]
    public void Idempotency_key_is_stable_for_the_same_installation_and_operation()
    {
        var installationId = Guid.NewGuid();
        var operationId = Guid.NewGuid();
        var first = CreateFirstRunOrganizationCommand.Create(
            installationId, operationId, FirstRunOrganizationInput.Create("فروشگاه مرکزی"));
        var replay = CreateFirstRunOrganizationCommand.Create(
            installationId, operationId, FirstRunOrganizationInput.Create("فروشگاه مرکزی"));

        Assert.Equal(first.IdempotencyKey, replay.IdempotencyKey);
        Assert.Contains(installationId.ToString("D"), first.IdempotencyKey);
        Assert.Contains(operationId.ToString("D"), first.IdempotencyKey);
    }

    [Fact]
    public void Command_requires_the_exact_setup_derived_idempotency_key()
    {
        var installationId = Guid.NewGuid();
        var operationId = Guid.NewGuid();
        var command = CreateFirstRunOrganizationCommand.Create(
            installationId, operationId, FirstRunOrganizationInput.Create("فروشگاه مرکزی"));

        var actor = AccountReference.From(Guid.NewGuid());
        var validContext = OrganizationRequestContext.Create(
            actor, Guid.NewGuid(), DateTimeOffset.UtcNow, idempotencyKey: command.IdempotencyKey);
        command.ValidateRequestContext(validContext);

        var wrongContext = OrganizationRequestContext.Create(
            actor, Guid.NewGuid(), DateTimeOffset.UtcNow, idempotencyKey: "client-selected-key");
        Assert.Throws<InvalidOperationException>(() => command.ValidateRequestContext(wrongContext));
    }

    [Fact]
    public void Payload_fingerprint_is_deterministic_and_changes_with_the_shop_name()
    {
        var installationId = Guid.NewGuid();
        var operationId = Guid.NewGuid();
        var first = CreateFirstRunOrganizationCommand.Create(
            installationId, operationId, FirstRunOrganizationInput.Create("فروشگاه مرکزی"));
        var exactReplay = CreateFirstRunOrganizationCommand.Create(
            installationId, operationId, FirstRunOrganizationInput.Create(" فروشگاه مرکزی "));
        var changed = CreateFirstRunOrganizationCommand.Create(
            installationId, operationId, FirstRunOrganizationInput.Create("فروشگاه شعبه دوم"));

        Assert.Equal(first.PayloadFingerprint, exactReplay.PayloadFingerprint);
        Assert.NotEqual(first.PayloadFingerprint, changed.PayloadFingerprint);
        Assert.Matches("^[0-9a-f]{64}$", first.PayloadFingerprint);
    }

    [Fact]
    public void Receipt_requires_every_identity_and_utc_commit_time()
    {
        var now = DateTimeOffset.UtcNow;
        var fingerprint = new string('a', 64);

        Assert.Throws<ArgumentException>(() => FirstRunOrganizationReceipt.Create(
            Guid.Empty, Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid(),
            Guid.NewGuid(), Guid.NewGuid(), fingerprint, now));

        Assert.Throws<ArgumentException>(() => FirstRunOrganizationReceipt.Create(
            Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid(),
            Guid.NewGuid(), Guid.NewGuid(), fingerprint, now.ToOffset(TimeSpan.FromHours(1))));

        Assert.Throws<ArgumentException>(() => FirstRunOrganizationReceipt.Create(
            Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid(),
            Guid.NewGuid(), Guid.NewGuid(), "not-a-digest", now));
    }

    [Fact]
    public void Receipt_normalizes_fingerprint_and_carries_exact_resource_ids()
    {
        var receiptId = Guid.NewGuid();
        var installationId = Guid.NewGuid();
        var operationId = Guid.NewGuid();
        var organizationId = Guid.NewGuid();
        var unitId = Guid.NewGuid();
        var branchId = Guid.NewGuid();
        var warehouseId = Guid.NewGuid();

        var receipt = FirstRunOrganizationReceipt.Create(
            receiptId, installationId, operationId, organizationId, unitId,
            branchId, warehouseId, new string('A', 64), DateTimeOffset.UtcNow);

        Assert.Equal(receiptId, receipt.ReceiptId);
        Assert.Equal(installationId, receipt.InstallationId);
        Assert.Equal(operationId, receipt.SetupOperationId);
        Assert.Equal(organizationId, receipt.OrganizationId);
        Assert.Equal(unitId, receipt.OrganizationUnitId);
        Assert.Equal(branchId, receipt.BranchId);
        Assert.Equal(warehouseId, receipt.WarehouseId);
        Assert.Equal(new string('a', 64), receipt.PayloadFingerprint);
    }


    [Fact]
    public void Receipt_persists_explicit_step_and_contract_version_and_rejects_mismatches()
    {
        var installationId = Guid.NewGuid();
        var operationId = Guid.NewGuid();
        var command = CreateFirstRunOrganizationCommand.Create(
            installationId, operationId, FirstRunOrganizationInput.Create("فروشگاه مرکزی"));

        var receipt = FirstRunOrganizationReceipt.Create(
            Guid.NewGuid(), installationId, operationId, Guid.NewGuid(), Guid.NewGuid(),
            Guid.NewGuid(), Guid.NewGuid(), command.PayloadFingerprint, DateTimeOffset.UtcNow);

        Assert.Equal("OrganizationCreated", command.StepCode);
        Assert.Equal("OrganizationCreated", receipt.StepCode);
        Assert.Equal(command.ContractVersion, receipt.ContractVersion);
        Assert.True(receipt.Matches(command));

        var wrongContractVersion = FirstRunOrganizationReceipt.Create(
            Guid.NewGuid(), installationId, operationId, Guid.NewGuid(), Guid.NewGuid(),
            Guid.NewGuid(), Guid.NewGuid(), command.PayloadFingerprint, DateTimeOffset.UtcNow,
            contractVersion: command.ContractVersion + 1);

        Assert.False(wrongContractVersion.Matches(command));
        Assert.Throws<InvalidOperationException>(() =>
            FirstRunOrganizationResult.Success(command, FirstRunOrganizationOutcome.Created, wrongContractVersion));

        var reconciledConflict = FirstRunOrganizationResult.ReconcileCommittedReceipt(command, wrongContractVersion);
        Assert.Equal(FirstRunOrganizationOutcome.IdempotencyConflict, reconciledConflict.Outcome);
        Assert.False(reconciledConflict.CanAdvanceWizard);
        Assert.Same(wrongContractVersion, reconciledConflict.ExistingReceipt);

        Assert.Throws<ArgumentException>(() => FirstRunOrganizationReceipt.Create(
            Guid.NewGuid(), installationId, operationId, Guid.NewGuid(), Guid.NewGuid(),
            Guid.NewGuid(), Guid.NewGuid(), command.PayloadFingerprint, DateTimeOffset.UtcNow,
            stepCode: "InitialFiscalPeriodCreated"));
        Assert.Throws<ArgumentOutOfRangeException>(() => FirstRunOrganizationReceipt.Create(
            Guid.NewGuid(), installationId, operationId, Guid.NewGuid(), Guid.NewGuid(),
            Guid.NewGuid(), Guid.NewGuid(), command.PayloadFingerprint, DateTimeOffset.UtcNow,
            contractVersion: 0));
    }

    [Fact]
    public void Successful_outcome_requires_a_receipt_matching_the_exact_command()
    {
        var installationId = Guid.NewGuid();
        var operationId = Guid.NewGuid();
        var command = CreateFirstRunOrganizationCommand.Create(
            installationId, operationId, FirstRunOrganizationInput.Create("فروشگاه مرکزی"));

        Assert.Throws<ArgumentNullException>(() =>
            FirstRunOrganizationResult.Success(command, FirstRunOrganizationOutcome.Created, null!));
        Assert.Throws<ArgumentOutOfRangeException>(() =>
            FirstRunOrganizationResult.Failure(FirstRunOrganizationOutcome.AlreadyInitialized, "organization_already_initialized"));
        Assert.Throws<ArgumentOutOfRangeException>(() =>
            FirstRunOrganizationResult.Failure(FirstRunOrganizationOutcome.IdempotencyConflict, "organization_idempotency_conflict"));
        Assert.Throws<ArgumentOutOfRangeException>(() =>
            FirstRunOrganizationResult.Failure(FirstRunOrganizationOutcome.Replayed, "unexpected"));

        var receipt = FirstRunOrganizationReceipt.Create(
            Guid.NewGuid(), installationId, operationId, Guid.NewGuid(), Guid.NewGuid(),
            Guid.NewGuid(), Guid.NewGuid(), command.PayloadFingerprint, DateTimeOffset.UtcNow);
        var replayed = FirstRunOrganizationResult.Success(
            command, FirstRunOrganizationOutcome.Replayed, receipt);

        Assert.True(replayed.IsSuccess);
        Assert.Same(receipt, replayed.Receipt);
    }

    [Fact]
    public void Installation_wide_receipt_reconciliation_distinguishes_replay_conflict_and_already_initialized()
    {
        var installationId = Guid.NewGuid();
        var operationId = Guid.NewGuid();
        var originalInput = FirstRunOrganizationInput.Create("فروشگاه مرکزی");
        var originalCommand = CreateFirstRunOrganizationCommand.Create(
            installationId, operationId, originalInput);
        var receipt = FirstRunOrganizationReceipt.Create(
            Guid.NewGuid(), installationId, operationId, Guid.NewGuid(), Guid.NewGuid(),
            Guid.NewGuid(), Guid.NewGuid(), originalCommand.PayloadFingerprint, DateTimeOffset.UtcNow);

        var exactReplay = FirstRunOrganizationResult.ReconcileCommittedReceipt(originalCommand, receipt);

        Assert.Equal(FirstRunOrganizationOutcome.Replayed, exactReplay.Outcome);
        Assert.True(exactReplay.IsSuccess);
        Assert.True(exactReplay.CanAdvanceWizard);
        Assert.Same(receipt, exactReplay.Receipt);
        Assert.Null(exactReplay.ExistingReceipt);

        var changedPayloadCommand = CreateFirstRunOrganizationCommand.Create(
            installationId, operationId, FirstRunOrganizationInput.Create("فروشگاه نام جدید"));
        var changedPayload = FirstRunOrganizationResult.ReconcileCommittedReceipt(
            changedPayloadCommand, receipt);

        Assert.Equal(FirstRunOrganizationOutcome.IdempotencyConflict, changedPayload.Outcome);
        Assert.False(changedPayload.IsSuccess);
        Assert.False(changedPayload.CanAdvanceWizard);
        Assert.Null(changedPayload.Receipt);
        Assert.Same(receipt, changedPayload.ExistingReceipt);
        Assert.Equal("organization_idempotency_conflict", changedPayload.ReasonCode);

        var newOperationCommand = CreateFirstRunOrganizationCommand.Create(
            installationId, Guid.NewGuid(), FirstRunOrganizationInput.Create("فروشگاه دیگر"));
        var alreadyInitialized = FirstRunOrganizationResult.ReconcileCommittedReceipt(
            newOperationCommand, receipt);

        Assert.Equal(FirstRunOrganizationOutcome.AlreadyInitialized, alreadyInitialized.Outcome);
        Assert.False(alreadyInitialized.IsSuccess);
        Assert.False(alreadyInitialized.CanAdvanceWizard);
        Assert.Null(alreadyInitialized.Receipt);
        Assert.Same(receipt, alreadyInitialized.ExistingReceipt);
        Assert.Equal("organization_already_initialized", alreadyInitialized.ReasonCode);
    }

    [Fact]
    public void Installation_wide_receipt_reconciliation_rejects_a_foreign_installation_receipt()
    {
        var command = CreateFirstRunOrganizationCommand.Create(
            Guid.NewGuid(), Guid.NewGuid(), FirstRunOrganizationInput.Create("فروشگاه مرکزی"));
        var foreignReceipt = FirstRunOrganizationReceipt.Create(
            Guid.NewGuid(), Guid.NewGuid(), command.SetupOperationId, Guid.NewGuid(), Guid.NewGuid(),
            Guid.NewGuid(), Guid.NewGuid(), command.PayloadFingerprint, DateTimeOffset.UtcNow);

        Assert.Throws<InvalidOperationException>(() =>
            FirstRunOrganizationResult.ReconcileCommittedReceipt(command, foreignReceipt));
    }

    [Fact]
    public void Receipt_for_another_operation_installation_or_payload_cannot_be_accepted()
    {
        var installationId = Guid.NewGuid();
        var operationId = Guid.NewGuid();
        var command = CreateFirstRunOrganizationCommand.Create(
            installationId, operationId, FirstRunOrganizationInput.Create("فروشگاه مرکزی"));

        var wrongOperation = FirstRunOrganizationReceipt.Create(
            Guid.NewGuid(), installationId, Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid(),
            Guid.NewGuid(), Guid.NewGuid(), command.PayloadFingerprint, DateTimeOffset.UtcNow);
        var wrongInstallation = FirstRunOrganizationReceipt.Create(
            Guid.NewGuid(), Guid.NewGuid(), operationId, Guid.NewGuid(), Guid.NewGuid(),
            Guid.NewGuid(), Guid.NewGuid(), command.PayloadFingerprint, DateTimeOffset.UtcNow);
        var wrongPayload = FirstRunOrganizationReceipt.Create(
            Guid.NewGuid(), installationId, operationId, Guid.NewGuid(), Guid.NewGuid(),
            Guid.NewGuid(), Guid.NewGuid(), new string('c', 64), DateTimeOffset.UtcNow);

        Assert.False(wrongOperation.Matches(command));
        Assert.False(wrongInstallation.Matches(command));
        Assert.False(wrongPayload.Matches(command));
        Assert.Throws<InvalidOperationException>(() =>
            FirstRunOrganizationResult.Success(command, FirstRunOrganizationOutcome.Created, wrongPayload));
    }
}
