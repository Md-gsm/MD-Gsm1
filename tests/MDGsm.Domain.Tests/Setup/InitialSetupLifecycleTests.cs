using Xunit;
using MDGsm.Application.Setup;

namespace MDGsm.Domain.Tests.Setup;

public sealed class InitialSetupLifecycleTests
{
    private static readonly Guid InstallationId = Guid.Parse("0193a6f0-7b2c-7a11-8c31-111111111111");
    private static readonly Guid OperationId = Guid.Parse("0193a6f0-7b2c-7a11-8c31-222222222222");
    private static readonly DateTimeOffset Now = new(2026, 12, 9, 20, 0, 0, TimeSpan.Zero);
    private const string Fingerprint = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";

    private static SetupStepReceipt Receipt(InitialSetupStage stage, SetupReceiptOwner owner, int id) =>
        new(InstallationId, OperationId, stage, owner,
            Guid.Parse($"0193a6f0-7b2c-7a11-8c31-{id:000000000000}"),
            Fingerprint, Now.AddMinutes(id));

    [Fact]
    public void Start_requires_non_empty_stable_identifiers()
    {
        Assert.Throws<ArgumentException>(() => InitialSetupLifecycle.Start(Guid.Empty, OperationId));
        Assert.Throws<ArgumentException>(() => InitialSetupLifecycle.Start(InstallationId, Guid.Empty));
    }

    [Fact]
    public void Lifecycle_accepts_only_owner_organization_period_then_platform_completion()
    {
        var state = InitialSetupLifecycle.Start(InstallationId, OperationId);
        Assert.Equal(InitialSetupStage.NotStarted, state.Stage);
        Assert.False(state.IsSetupComplete);
        Assert.False(state.MustHandOffToLogin);

        state = state.Apply(Receipt(InitialSetupStage.OwnerBound, SetupReceiptOwner.IdentityAccess, 1));
        state = state.Apply(Receipt(InitialSetupStage.OrganizationCreated, SetupReceiptOwner.Organization, 2));
        state = state.Apply(Receipt(InitialSetupStage.InitialFiscalPeriodCreated, SetupReceiptOwner.Accounting, 3));
        state = state.Apply(Receipt(InitialSetupStage.Completed, SetupReceiptOwner.Platform, 4));

        Assert.Equal(InitialSetupStage.Completed, state.Stage);
        Assert.True(state.IsSetupComplete);
        Assert.True(state.MustHandOffToLogin);
        Assert.Equal(4, state.Receipts.Count);
        Assert.Equal(4, state.Version);
    }

    [Fact]
    public void Out_of_order_receipt_is_rejected_without_mutating_snapshot()
    {
        var state = InitialSetupLifecycle.Start(InstallationId, OperationId);
        Assert.Throws<InvalidOperationException>(() =>
            state.Apply(Receipt(InitialSetupStage.OrganizationCreated, SetupReceiptOwner.Organization, 2)));
        Assert.Equal(InitialSetupStage.NotStarted, state.Stage);
        Assert.Equal(0, state.Version);
    }

    [Fact]
    public void Receipt_from_another_installation_or_operation_is_rejected()
    {
        var state = InitialSetupLifecycle.Start(InstallationId, OperationId);
        var receipt = new SetupStepReceipt(
            Guid.NewGuid(), OperationId, InitialSetupStage.OwnerBound,
            SetupReceiptOwner.IdentityAccess, Guid.NewGuid(), Fingerprint, Now);
        Assert.Throws<InvalidOperationException>(() => state.Apply(receipt));
    }

    [Fact]
    public void Exact_receipt_replay_is_idempotent_but_changed_receipt_conflicts()
    {
        var state = InitialSetupLifecycle.Start(InstallationId, OperationId);
        var receipt = Receipt(InitialSetupStage.OwnerBound, SetupReceiptOwner.IdentityAccess, 1);
        var applied = state.Apply(receipt);
        Assert.Same(applied, applied.Apply(receipt));

        var changed = new SetupStepReceipt(
            InstallationId, OperationId, InitialSetupStage.OwnerBound,
            SetupReceiptOwner.IdentityAccess, Guid.NewGuid(),
            "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", Now);
        Assert.Throws<InvalidOperationException>(() => applied.Apply(changed));
    }

    [Fact]
    public void Completion_requires_all_three_module_owned_receipts()
    {
        var state = InitialSetupLifecycle.Start(InstallationId, OperationId)
            .Apply(Receipt(InitialSetupStage.OwnerBound, SetupReceiptOwner.IdentityAccess, 1))
            .Apply(Receipt(InitialSetupStage.OrganizationCreated, SetupReceiptOwner.Organization, 2));

        Assert.Throws<InvalidOperationException>(() =>
            state.Apply(Receipt(InitialSetupStage.Completed, SetupReceiptOwner.Platform, 4)));
        Assert.Equal(InitialSetupStage.OrganizationCreated, state.Stage);
    }

    [Fact]
    public void Recovery_required_is_fail_closed_and_cannot_be_bypassed()
    {
        var state = InitialSetupLifecycle.Start(InstallationId, OperationId)
            .RequireRecovery("unknown-commit");
        Assert.Equal(InitialSetupStage.RecoveryRequired, state.Stage);
        Assert.False(state.IsSetupComplete);
        Assert.False(state.MustHandOffToLogin);
        Assert.Same(state, state.RequireRecovery("unknown-commit"));
        Assert.Throws<InvalidOperationException>(() =>
            state.Apply(Receipt(InitialSetupStage.OwnerBound, SetupReceiptOwner.IdentityAccess, 1)));
        Assert.Throws<InvalidOperationException>(() => state.RequireRecovery("different-code"));
    }

    [Fact]
    public void Recovery_resolution_rebuilds_only_from_verified_contiguous_module_receipts()
    {
        var recovery = InitialSetupLifecycle.Start(InstallationId, OperationId)
            .RequireRecovery("owner-claim-unknown");
        var owner = Receipt(InitialSetupStage.OwnerBound, SetupReceiptOwner.IdentityAccess, 1);
        var organization = Receipt(InitialSetupStage.OrganizationCreated, SetupReceiptOwner.Organization, 2);

        var resolved = recovery.ResolveRecovery(new[] { owner, organization });

        Assert.Equal(InitialSetupStage.OrganizationCreated, resolved.Stage);
        Assert.Equal(2, resolved.Version);
        Assert.Null(resolved.RecoveryCode);
        Assert.Equal(new[] { owner, organization }, resolved.Receipts);
        Assert.Throws<InvalidOperationException>(() => recovery.ResolveRecovery(new[] { organization }));
        Assert.Throws<InvalidOperationException>(() => recovery.ResolveRecovery(new[]
        {
            owner, Receipt(InitialSetupStage.Completed, SetupReceiptOwner.Platform, 4)
        }));
    }

    [Fact]
    public void Recovery_code_is_bounded_and_rejects_control_characters()
    {
        var start = InitialSetupLifecycle.Start(InstallationId, OperationId);
        Assert.Throws<ArgumentException>(() => start.RequireRecovery(new string('x', 65)));
        Assert.Throws<ArgumentException>(() => start.RequireRecovery("unknown\ncommit"));
    }

    [Fact]
    public void Receipt_rejects_non_utc_timestamp_and_non_sha256_fingerprint()
    {
        Assert.Throws<ArgumentException>(() => new SetupStepReceipt(
            InstallationId, OperationId, InitialSetupStage.OwnerBound,
            SetupReceiptOwner.IdentityAccess, Guid.NewGuid(), "not-a-digest", Now));
        Assert.Throws<ArgumentException>(() => new SetupStepReceipt(
            InstallationId, OperationId, InitialSetupStage.OwnerBound,
            SetupReceiptOwner.IdentityAccess, Guid.NewGuid(), Fingerprint,
            Now.ToOffset(TimeSpan.FromHours(3))));
    }

    [Fact]
    public void Completed_state_is_immutable()
    {
        var state = InitialSetupLifecycle.Start(InstallationId, OperationId)
            .Apply(Receipt(InitialSetupStage.OwnerBound, SetupReceiptOwner.IdentityAccess, 1))
            .Apply(Receipt(InitialSetupStage.OrganizationCreated, SetupReceiptOwner.Organization, 2))
            .Apply(Receipt(InitialSetupStage.InitialFiscalPeriodCreated, SetupReceiptOwner.Accounting, 3))
            .Apply(Receipt(InitialSetupStage.Completed, SetupReceiptOwner.Platform, 4));

        Assert.Throws<InvalidOperationException>(() => state.RequireRecovery("late-failure"));
        Assert.Same(state, state.Apply(Receipt(InitialSetupStage.Completed, SetupReceiptOwner.Platform, 4)));
        Assert.Throws<InvalidOperationException>(() =>
            state.Apply(Receipt(InitialSetupStage.Completed, SetupReceiptOwner.Platform, 5)));
    }
}
