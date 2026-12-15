using System;
using MDGsm.Organization.Application;
using MDGsm.Organization.Contracts;
using MDGsm.Organization.Domain;
using Xunit;

namespace MDGsm.Domain.Tests.Organization;

public sealed class CreateFirstRunOrganizationCommandTests
{
    private static FirstRunOrganizationReceipt CreateReceipt(
        CreateFirstRunOrganizationCommand command,
        Guid ownerAccountId,
        string? fingerprint = null,
        Guid? branchAssignmentId = null,
        Guid? warehouseAssignmentId = null,
        Guid? setupOperationId = null,
        Guid? installationId = null,
        string? stepCode = null,
        int? contractVersion = null) =>
        FirstRunOrganizationReceipt.Create(
            Guid.NewGuid(),
            installationId ?? command.InstallationId,
            setupOperationId ?? command.SetupOperationId,
            Guid.NewGuid(),
            Guid.NewGuid(),
            Guid.NewGuid(),
            Guid.NewGuid(),
            ownerAccountId,
            branchAssignmentId ?? Guid.NewGuid(),
            warehouseAssignmentId ?? Guid.NewGuid(),
            fingerprint ?? command.ComputePayloadFingerprint(ownerAccountId),
            DateTimeOffset.UtcNow,
            stepCode ?? CreateFirstRunOrganizationCommand.CurrentStepCode,
            contractVersion ?? CreateFirstRunOrganizationCommand.CurrentContractVersion);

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
        var command = CreateFirstRunOrganizationCommand.Create(
            Guid.NewGuid(), Guid.NewGuid(), FirstRunOrganizationInput.Create("فروشگاه مرکزی"));
        var actor = AccountReference.From(Guid.NewGuid());
        var validContext = OrganizationRequestContext.Create(
            actor, Guid.NewGuid(), DateTimeOffset.UtcNow, idempotencyKey: command.IdempotencyKey);
        command.ValidateRequestContext(validContext);

        var wrongContext = OrganizationRequestContext.Create(
            actor, Guid.NewGuid(), DateTimeOffset.UtcNow, idempotencyKey: "client-selected-key");
        Assert.Throws<InvalidOperationException>(() => command.ValidateRequestContext(wrongContext));
    }

    [Fact]
    public void Canonical_fingerprint_binds_shop_name_fixed_system_values_and_verified_owner()
    {
        var installationId = Guid.NewGuid();
        var operationId = Guid.NewGuid();
        var ownerAccountId = Guid.NewGuid();
        var first = CreateFirstRunOrganizationCommand.Create(
            installationId, operationId, FirstRunOrganizationInput.Create("فروشگاه مرکزی"));
        var exactReplay = CreateFirstRunOrganizationCommand.Create(
            installationId, operationId, FirstRunOrganizationInput.Create(" فروشگاه مرکزی "));
        var changedShop = CreateFirstRunOrganizationCommand.Create(
            installationId, operationId, FirstRunOrganizationInput.Create("فروشگاه شعبه دوم"));

        var fingerprint = first.ComputePayloadFingerprint(ownerAccountId);
        Assert.Equal(fingerprint, exactReplay.ComputePayloadFingerprint(ownerAccountId));
        Assert.NotEqual(fingerprint, changedShop.ComputePayloadFingerprint(ownerAccountId));
        Assert.NotEqual(fingerprint, first.ComputePayloadFingerprint(Guid.NewGuid()));
        Assert.Matches("^[0-9a-f]{64}$", fingerprint);

        Assert.Equal("SHOP", FirstRunOrganizationBootstrapValues.ShopOrganizationUnitCode);
        Assert.Equal("MAIN", FirstRunOrganizationBootstrapValues.MainBranchCode);
        Assert.Equal("DEFAULT", FirstRunOrganizationBootstrapValues.DefaultWarehouseCode);
        Assert.Equal("organization.bootstrap.assign_initial_owner_resources",
            FirstRunOrganizationBootstrapValues.BootstrapPermissionKey);
        Assert.Equal("BOOTSTRAP_ONLY", FirstRunOrganizationBootstrapValues.AuthorizationMode);
        Assert.Equal("PRODUCT_OWNER_DIRECT", FirstRunOrganizationBootstrapValues.AssignmentApprovalMode);
    }

    [Fact]
    public void Fingerprint_rejects_an_empty_owner_and_never_uses_a_client_owner_field()
    {
        var command = CreateFirstRunOrganizationCommand.Create(
            Guid.NewGuid(), Guid.NewGuid(), FirstRunOrganizationInput.Create("فروشگاه مرکزی"));
        Assert.Throws<ArgumentException>(() => command.ComputePayloadFingerprint(Guid.Empty));
    }

    [Fact]
    public void Receipt_requires_every_identity_and_utc_commit_time()
    {
        var command = CreateFirstRunOrganizationCommand.Create(
            Guid.NewGuid(), Guid.NewGuid(), FirstRunOrganizationInput.Create("فروشگاه مرکزی"));
        var owner = Guid.NewGuid();
        var fingerprint = command.ComputePayloadFingerprint(owner);
        var now = DateTimeOffset.UtcNow;

        Assert.Throws<ArgumentException>(() => FirstRunOrganizationReceipt.Create(
            Guid.Empty, command.InstallationId, command.SetupOperationId, Guid.NewGuid(), Guid.NewGuid(),
            Guid.NewGuid(), Guid.NewGuid(), owner, Guid.NewGuid(), Guid.NewGuid(), fingerprint, now));
        Assert.Throws<ArgumentException>(() => FirstRunOrganizationReceipt.Create(
            Guid.NewGuid(), command.InstallationId, command.SetupOperationId, Guid.NewGuid(), Guid.NewGuid(),
            Guid.NewGuid(), Guid.NewGuid(), Guid.Empty, Guid.NewGuid(), Guid.NewGuid(), fingerprint, now));
        Assert.Throws<ArgumentException>(() => FirstRunOrganizationReceipt.Create(
            Guid.NewGuid(), command.InstallationId, command.SetupOperationId, Guid.NewGuid(), Guid.NewGuid(),
            Guid.NewGuid(), Guid.NewGuid(), owner, Guid.Empty, Guid.NewGuid(), fingerprint, now));
        Assert.Throws<ArgumentException>(() => FirstRunOrganizationReceipt.Create(
            Guid.NewGuid(), command.InstallationId, command.SetupOperationId, Guid.NewGuid(), Guid.NewGuid(),
            Guid.NewGuid(), Guid.NewGuid(), owner, Guid.NewGuid(), Guid.Empty, fingerprint, now));
        Assert.Throws<ArgumentException>(() => FirstRunOrganizationReceipt.Create(
            Guid.NewGuid(), command.InstallationId, command.SetupOperationId, Guid.NewGuid(), Guid.NewGuid(),
            Guid.NewGuid(), Guid.NewGuid(), owner, Guid.NewGuid(), Guid.NewGuid(), fingerprint,
            now.ToOffset(TimeSpan.FromHours(1))));
        Assert.Throws<ArgumentException>(() => FirstRunOrganizationReceipt.Create(
            Guid.NewGuid(), command.InstallationId, command.SetupOperationId, Guid.NewGuid(), Guid.NewGuid(),
            Guid.NewGuid(), Guid.NewGuid(), owner, Guid.NewGuid(), Guid.NewGuid(), "not-a-digest", now));
    }

    [Fact]
    public void Receipt_carries_both_initial_assignment_ids_and_verified_owner()
    {
        var command = CreateFirstRunOrganizationCommand.Create(
            Guid.NewGuid(), Guid.NewGuid(), FirstRunOrganizationInput.Create("فروشگاه مرکزی"));
        var owner = Guid.NewGuid();
        var branchAssignmentId = Guid.NewGuid();
        var warehouseAssignmentId = Guid.NewGuid();
        var receipt = FirstRunOrganizationReceipt.Create(
            Guid.NewGuid(), command.InstallationId, command.SetupOperationId,
            Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid(),
            owner, branchAssignmentId, warehouseAssignmentId,
            command.ComputePayloadFingerprint(owner), DateTimeOffset.UtcNow);

        Assert.Equal(owner, receipt.OwnerAccountId);
        Assert.Equal(branchAssignmentId, receipt.AccountBranchAssignmentId);
        Assert.Equal(warehouseAssignmentId, receipt.AccountWarehouseAssignmentId);
        Assert.Equal("OrganizationCreated", receipt.StepCode);
        Assert.Equal(2, receipt.ContractVersion);
    }

    [Fact]
    public void Receipt_preserves_positive_historical_contract_versions_for_exact_conflict_detection()
    {
        var command = CreateFirstRunOrganizationCommand.Create(
            Guid.NewGuid(), Guid.NewGuid(), FirstRunOrganizationInput.Create("فروشگاه مرکزی"));
        var owner = Guid.NewGuid();
        var priorReceipt = FirstRunOrganizationReceipt.Create(
            Guid.NewGuid(), command.InstallationId, command.SetupOperationId,
            Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid(),
            owner, Guid.NewGuid(), Guid.NewGuid(),
            command.ComputePayloadFingerprint(owner), DateTimeOffset.UtcNow,
            contractVersion: command.ContractVersion - 1);

        Assert.Equal(command.ContractVersion - 1, priorReceipt.ContractVersion);
        Assert.False(priorReceipt.Matches(command, owner));
        Assert.Throws<ArgumentOutOfRangeException>(() => FirstRunOrganizationReceipt.Create(
            Guid.NewGuid(), command.InstallationId, command.SetupOperationId,
            Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid(),
            owner, Guid.NewGuid(), Guid.NewGuid(),
            command.ComputePayloadFingerprint(owner), DateTimeOffset.UtcNow,
            contractVersion: 0));
    }

    [Fact]
    public void Successful_outcome_requires_receipt_matching_exact_operation_and_owner_binding()
    {
        var command = CreateFirstRunOrganizationCommand.Create(
            Guid.NewGuid(), Guid.NewGuid(), FirstRunOrganizationInput.Create("فروشگاه مرکزی"));
        var owner = Guid.NewGuid();
        var receipt = CreateReceipt(command, owner);

        Assert.Throws<ArgumentNullException>(() =>
            FirstRunOrganizationResult.Success(command, owner, FirstRunOrganizationOutcome.Created, null!));
        Assert.Throws<ArgumentOutOfRangeException>(() =>
            FirstRunOrganizationResult.Failure(FirstRunOrganizationOutcome.AlreadyInitialized, ""));
        Assert.Throws<ArgumentOutOfRangeException>(() =>
            FirstRunOrganizationResult.Failure(FirstRunOrganizationOutcome.Replayed, "unexpected"));

        var created = FirstRunOrganizationResult.Success(command, owner, FirstRunOrganizationOutcome.Created, receipt);
        var replayed = FirstRunOrganizationResult.Success(command, owner, FirstRunOrganizationOutcome.Replayed, receipt);
        Assert.True(created.IsSuccess);
        Assert.True(replayed.IsSuccess);
        Assert.Same(receipt, replayed.Receipt);
        Assert.Throws<InvalidOperationException>(() =>
            FirstRunOrganizationResult.Success(command, Guid.NewGuid(), FirstRunOrganizationOutcome.Created, receipt));
    }

    [Fact]
    public void Receipt_for_another_operation_installation_owner_or_payload_cannot_be_accepted()
    {
        var command = CreateFirstRunOrganizationCommand.Create(
            Guid.NewGuid(), Guid.NewGuid(), FirstRunOrganizationInput.Create("فروشگاه مرکزی"));
        var owner = Guid.NewGuid();
        var wrongOperation = CreateReceipt(command, owner, setupOperationId: Guid.NewGuid());
        var wrongInstallation = CreateReceipt(command, owner, installationId: Guid.NewGuid());
        var wrongOwner = CreateReceipt(command, Guid.NewGuid());
        var wrongPayload = CreateReceipt(command, owner, fingerprint: new string('c', 64));

        Assert.False(wrongOperation.Matches(command, owner));
        Assert.False(wrongInstallation.Matches(command, owner));
        Assert.False(wrongOwner.Matches(command, owner));
        Assert.False(wrongPayload.Matches(command, owner));
        Assert.Throws<InvalidOperationException>(() =>
            FirstRunOrganizationResult.Success(command, owner, FirstRunOrganizationOutcome.Created, wrongPayload));
    }

    [Fact]
    public void Installation_wide_receipt_reconciliation_returns_replay_only_for_the_exact_v2_receipt()
    {
        var command = CreateFirstRunOrganizationCommand.Create(
            Guid.NewGuid(), Guid.NewGuid(), FirstRunOrganizationInput.Create("فروشگاه مرکزی"));
        var owner = Guid.NewGuid();
        var receipt = CreateReceipt(command, owner);

        var result = FirstRunOrganizationResult.ReconcileCommittedReceipt(command, owner, receipt);

        Assert.Equal(FirstRunOrganizationOutcome.Replayed, result.Outcome);
        Assert.True(result.IsSuccess);
        Assert.True(result.CanAdvanceWizard);
        Assert.Same(receipt, result.Receipt);
        Assert.Null(result.ExistingReceipt);
    }

    [Fact]
    public void Same_operation_with_changed_payload_owner_version_or_step_is_an_idempotency_conflict()
    {
        var command = CreateFirstRunOrganizationCommand.Create(
            Guid.NewGuid(), Guid.NewGuid(), FirstRunOrganizationInput.Create("فروشگاه مرکزی"));
        var owner = Guid.NewGuid();
        var changedPayload = CreateReceipt(command, owner, fingerprint: new string('b', 64));
        var changedOwner = CreateReceipt(command, Guid.NewGuid());
        var changedVersion = CreateReceipt(command, owner, contractVersion: 1);
        var changedStep = CreateReceipt(command, owner, stepCode: "UnexpectedStep");

        foreach (var existing in new[] { changedPayload, changedOwner, changedVersion, changedStep })
        {
            var result = FirstRunOrganizationResult.ReconcileCommittedReceipt(command, owner, existing);

            Assert.Equal(FirstRunOrganizationOutcome.IdempotencyConflict, result.Outcome);
            Assert.False(result.IsSuccess);
            Assert.False(result.CanAdvanceWizard);
            Assert.Null(result.Receipt);
            Assert.Same(existing, result.ExistingReceipt);
            Assert.Equal("organization_idempotency_conflict", result.ReasonCode);
        }
    }

    [Fact]
    public void Installation_with_another_setup_operation_is_already_initialized_not_a_replay()
    {
        var command = CreateFirstRunOrganizationCommand.Create(
            Guid.NewGuid(), Guid.NewGuid(), FirstRunOrganizationInput.Create("فروشگاه مرکزی"));
        var owner = Guid.NewGuid();
        var existing = CreateReceipt(command, owner, setupOperationId: Guid.NewGuid());

        var result = FirstRunOrganizationResult.ReconcileCommittedReceipt(command, owner, existing);

        Assert.Equal(FirstRunOrganizationOutcome.AlreadyInitialized, result.Outcome);
        Assert.False(result.IsSuccess);
        Assert.False(result.CanAdvanceWizard);
        Assert.Null(result.Receipt);
        Assert.Same(existing, result.ExistingReceipt);
        Assert.Equal("organization_already_initialized", result.ReasonCode);
    }

    [Fact]
    public void Installation_wide_reconciliation_rejects_a_foreign_installation_and_missing_owner()
    {
        var command = CreateFirstRunOrganizationCommand.Create(
            Guid.NewGuid(), Guid.NewGuid(), FirstRunOrganizationInput.Create("فروشگاه مرکزی"));
        var owner = Guid.NewGuid();
        var foreign = CreateReceipt(command, owner, installationId: Guid.NewGuid());

        Assert.Throws<InvalidOperationException>(() =>
            FirstRunOrganizationResult.ReconcileCommittedReceipt(command, owner, foreign));
        Assert.Throws<ArgumentException>(() =>
            FirstRunOrganizationResult.ReconcileCommittedReceipt(command, Guid.Empty, foreign));
    }

    [Fact]
    public void Existing_receipt_outcomes_cannot_be_fabricated_by_the_failure_factory()
    {
        Assert.Throws<ArgumentOutOfRangeException>(() =>
            FirstRunOrganizationResult.Failure(FirstRunOrganizationOutcome.AlreadyInitialized, "fabricated"));
        Assert.Throws<ArgumentOutOfRangeException>(() =>
            FirstRunOrganizationResult.Failure(FirstRunOrganizationOutcome.IdempotencyConflict, "fabricated"));
    }

}
