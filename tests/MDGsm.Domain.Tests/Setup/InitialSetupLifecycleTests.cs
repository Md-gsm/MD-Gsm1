using Xunit;
using MDGsm.Application.Setup;

namespace MDGsm.Domain.Tests.Setup;

public sealed class InitialSetupLifecycleTests
{
    private static readonly Guid InstallationId = Guid.Parse("0193a6f0-7b2c-7a11-8c31-111111111111");
    private static readonly Guid OperationId = Guid.Parse("0193a6f0-7b2c-7a11-8c31-222222222222");
    private static readonly Guid AccountId = Guid.Parse("0193a6f0-7b2c-7a11-8c31-333333333333");
    private static readonly Guid OrganizationId = Guid.Parse("0193a6f0-7b2c-7a11-8c31-444444444444");
    private static readonly Guid OrganizationUnitId = Guid.Parse("0193a6f0-7b2c-7a11-8c31-555555555555");
    private static readonly Guid BranchId = Guid.Parse("0193a6f0-7b2c-7a11-8c31-666666666666");
    private static readonly Guid WarehouseId = Guid.Parse("0193a6f0-7b2c-7a11-8c31-777777777777");
    private static readonly Guid BranchAssignmentId = Guid.Parse("0193a6f0-7b2c-7a11-8c31-888888888888");
    private static readonly Guid WarehouseAssignmentId = Guid.Parse("0193a6f0-7b2c-7a11-8c31-999999999999");
    private static readonly Guid FiscalPeriodId = Guid.Parse("0193a6f0-7b2c-7a11-8c31-aaaaaaaaaaaa");
    private static readonly DateTimeOffset Now = new(2026, 12, 9, 20, 0, 0, TimeSpan.Zero);
    private const string Fingerprint = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";

    private static SetupResourceReferences References(InitialSetupStage stage) => stage switch
    {
        InitialSetupStage.OwnerBound => new(AccountId: AccountId),
        InitialSetupStage.OrganizationCreated => new(
            AccountId, OrganizationId, OrganizationUnitId, BranchId, WarehouseId,
            AccountId, BranchAssignmentId, WarehouseAssignmentId),
        InitialSetupStage.InitialFiscalPeriodCreated => new(
            OrganizationId: OrganizationId, FiscalPeriodId: FiscalPeriodId),
        InitialSetupStage.Completed => new(
            AccountId, OrganizationId, OrganizationUnitId, BranchId, WarehouseId,
            AccountId, BranchAssignmentId, WarehouseAssignmentId, FiscalPeriodId),
        _ => throw new ArgumentOutOfRangeException(nameof(stage))
    };

    private static SetupStepReceipt Receipt(InitialSetupStage stage, SetupReceiptOwner owner, int id) =>
        new(InstallationId, OperationId, stage, owner,
            Guid.Parse($"0193a6f0-7b2c-7a11-8c31-{id:000000000000}"),
            Fingerprint, Now.AddMinutes(id), References(stage));

    private static InitialSetupLifecycle Append(InitialSetupLifecycle state, SetupStepReceipt receipt) =>
        state.BeginAttempt(
                state.Version, Guid.CreateVersion7(), receipt.Stage, receipt.Owner,
                receipt.PayloadFingerprint, Now)
            .Apply(receipt);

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
        Assert.Null(state.PendingAttempt);

        state = Append(state, Receipt(InitialSetupStage.OwnerBound, SetupReceiptOwner.IdentityAccess, 1));
        state = Append(state, Receipt(InitialSetupStage.OrganizationCreated, SetupReceiptOwner.Organization, 2));
        state = Append(state, Receipt(InitialSetupStage.InitialFiscalPeriodCreated, SetupReceiptOwner.Accounting, 3));
        state = Append(state, Receipt(InitialSetupStage.Completed, SetupReceiptOwner.Platform, 4));

        Assert.Equal(InitialSetupStage.Completed, state.Stage);
        Assert.True(state.IsSetupComplete);
        Assert.True(state.MustHandOffToLogin);
        Assert.Equal(4, state.Receipts.Count);
        Assert.Equal(8, state.Version); // each step is write-ahead PendingStep then committed receipt
        Assert.Null(state.PendingAttempt);
    }

    [Fact]
    public void Begin_attempt_is_write_ahead_single_pending_and_exact_replay_is_idempotent()
    {
        var state = InitialSetupLifecycle.Start(InstallationId, OperationId);
        var attemptId = Guid.CreateVersion7();

        var pending = state.BeginAttempt(
            state.Version, attemptId, InitialSetupStage.OwnerBound,
            SetupReceiptOwner.IdentityAccess, Fingerprint, Now);

        Assert.Equal(InitialSetupStage.NotStarted, pending.Stage);
        Assert.Equal(1, pending.Version);
        Assert.Equal(SetupAttemptStatus.InProgress, pending.PendingAttempt!.Status);
        Assert.Equal(InitialSetupLifecycle.RunningProcessInstanceId, pending.PendingAttempt.ProcessInstanceId);
        Assert.Same(pending, pending.BeginAttempt(
            pending.Version, attemptId, InitialSetupStage.OwnerBound,
            SetupReceiptOwner.IdentityAccess, Fingerprint, Now));

        Assert.Throws<InvalidOperationException>(() => pending.BeginAttempt(
            pending.Version, Guid.CreateVersion7(), InitialSetupStage.OwnerBound,
            SetupReceiptOwner.IdentityAccess, Fingerprint, Now));
        Assert.Throws<InvalidOperationException>(() => pending.BeginAttempt(
            pending.Version, attemptId, InitialSetupStage.OwnerBound,
            SetupReceiptOwner.IdentityAccess, new string('b', 64), Now));
        Assert.Throws<InvalidOperationException>(() => pending.BeginAttempt(
            state.Version, attemptId, InitialSetupStage.OwnerBound,
            SetupReceiptOwner.IdentityAccess, Fingerprint, Now));
    }

    [Fact]
    public void Attempt_outcome_unknown_preserves_same_attempt_and_only_matching_receipt_advances()
    {
        var state = InitialSetupLifecycle.Start(InstallationId, OperationId);
        var attemptId = Guid.CreateVersion7();
        state = state.BeginAttempt(
            state.Version, attemptId, InitialSetupStage.OwnerBound,
            SetupReceiptOwner.IdentityAccess, Fingerprint, Now);
        state = state.MarkAttemptOutcomeUnknown(state.Version, attemptId);

        Assert.Equal(SetupAttemptStatus.OutcomeUnknown, state.PendingAttempt!.Status);
        Assert.Equal(InitialSetupLifecycle.RunningProcessInstanceId, state.PendingAttempt.ProcessInstanceId);
        Assert.Same(state, state.MarkAttemptOutcomeUnknown(state.Version, attemptId));

        var receipt = Receipt(InitialSetupStage.OwnerBound, SetupReceiptOwner.IdentityAccess, 1);
        Assert.Throws<InvalidOperationException>(() => state.Apply(
            new SetupStepReceipt(InstallationId, OperationId, InitialSetupStage.OwnerBound,
                SetupReceiptOwner.IdentityAccess, Guid.NewGuid(), new string('b', 64), Now, References(InitialSetupStage.OwnerBound))));

        state = state.Apply(receipt);
        Assert.Equal(InitialSetupStage.OwnerBound, state.Stage);
        Assert.Null(state.PendingAttempt);
        Assert.Equal(3, state.Version);
    }

    [Fact]
    public void Receipt_cannot_be_applied_without_a_durable_pending_attempt()
    {
        var state = InitialSetupLifecycle.Start(InstallationId, OperationId);
        Assert.Throws<InvalidOperationException>(() =>
            state.Apply(Receipt(InitialSetupStage.OwnerBound, SetupReceiptOwner.IdentityAccess, 1)));
        Assert.Equal(InitialSetupStage.NotStarted, state.Stage);
        Assert.Equal(0, state.Version);
    }

    [Fact]
    public void Out_of_order_attempt_is_rejected_without_mutating_snapshot()
    {
        var state = InitialSetupLifecycle.Start(InstallationId, OperationId);
        Assert.Throws<InvalidOperationException>(() => state.BeginAttempt(
            state.Version, Guid.CreateVersion7(), InitialSetupStage.OrganizationCreated,
            SetupReceiptOwner.Organization, Fingerprint, Now));
        Assert.Equal(InitialSetupStage.NotStarted, state.Stage);
        Assert.Equal(0, state.Version);
    }

    [Fact]
    public void Receipt_from_another_installation_or_operation_is_rejected()
    {
        var state = InitialSetupLifecycle.Start(InstallationId, OperationId)
            .BeginAttempt(0, Guid.CreateVersion7(), InitialSetupStage.OwnerBound,
                SetupReceiptOwner.IdentityAccess, Fingerprint, Now);
        var receipt = new SetupStepReceipt(
            Guid.NewGuid(), OperationId, InitialSetupStage.OwnerBound,
            SetupReceiptOwner.IdentityAccess, Guid.NewGuid(), Fingerprint, Now,
            References(InitialSetupStage.OwnerBound));
        Assert.Throws<InvalidOperationException>(() => state.Apply(receipt));
    }

    [Fact]
    public void Exact_receipt_replay_is_idempotent_but_changed_receipt_conflicts()
    {
        var state = InitialSetupLifecycle.Start(InstallationId, OperationId);
        var receipt = Receipt(InitialSetupStage.OwnerBound, SetupReceiptOwner.IdentityAccess, 1);
        var applied = Append(state, receipt);
        Assert.Same(applied, applied.Apply(receipt));

        var changed = new SetupStepReceipt(
            InstallationId, OperationId, InitialSetupStage.OwnerBound,
            SetupReceiptOwner.IdentityAccess, Guid.NewGuid(),
            "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
            Now, References(InitialSetupStage.OwnerBound));
        Assert.Throws<InvalidOperationException>(() => applied.Apply(changed));
    }

    [Fact]
    public void Organization_owner_account_must_equal_identityaccess_account()
    {
        var mismatched = new SetupResourceReferences(
            AccountId: Guid.NewGuid(), OrganizationId: OrganizationId,
            OrganizationUnitId: OrganizationUnitId, BranchId: BranchId,
            WarehouseId: WarehouseId, OwnerAccountId: AccountId,
            AccountBranchAssignmentId: BranchAssignmentId,
            AccountWarehouseAssignmentId: WarehouseAssignmentId);

        Assert.Throws<ArgumentException>(() => new SetupStepReceipt(
            InstallationId, OperationId, InitialSetupStage.OrganizationCreated,
            SetupReceiptOwner.Organization, Guid.NewGuid(), Fingerprint, Now, mismatched));
    }

    [Fact]
    public void Organization_and_fiscal_period_receipts_must_reference_the_same_organization()
    {
        var state = Append(
            Append(InitialSetupLifecycle.Start(InstallationId, OperationId),
                Receipt(InitialSetupStage.OwnerBound, SetupReceiptOwner.IdentityAccess, 1)),
            Receipt(InitialSetupStage.OrganizationCreated, SetupReceiptOwner.Organization, 2));
        var mismatchedPeriod = new SetupStepReceipt(
            InstallationId, OperationId, InitialSetupStage.InitialFiscalPeriodCreated,
            SetupReceiptOwner.Accounting, Guid.NewGuid(), Fingerprint, Now,
            new SetupResourceReferences(OrganizationId: Guid.NewGuid(), FiscalPeriodId: FiscalPeriodId));

        Assert.Throws<InvalidOperationException>(() => Append(state, mismatchedPeriod));
        Assert.Equal(InitialSetupStage.OrganizationCreated, state.Stage);
    }

    [Fact]
    public void Completion_requires_all_three_module_owned_receipts_and_matching_resource_ids()
    {
        var state = Append(
            Append(InitialSetupLifecycle.Start(InstallationId, OperationId),
                Receipt(InitialSetupStage.OwnerBound, SetupReceiptOwner.IdentityAccess, 1)),
            Receipt(InitialSetupStage.OrganizationCreated, SetupReceiptOwner.Organization, 2));

        Assert.Throws<InvalidOperationException>(() =>
            Append(state, Receipt(InitialSetupStage.Completed, SetupReceiptOwner.Platform, 4)));
        Assert.Equal(InitialSetupStage.OrganizationCreated, state.Stage);
    }

    [Fact]
    public void Recovery_required_is_fail_closed_and_marks_pending_attempt_unknown()
    {
        var state = InitialSetupLifecycle.Start(InstallationId, OperationId)
            .BeginAttempt(0, Guid.CreateVersion7(), InitialSetupStage.OwnerBound,
                SetupReceiptOwner.IdentityAccess, Fingerprint, Now)
            .RequireRecovery("unknown-commit");
        Assert.Equal(InitialSetupStage.RecoveryRequired, state.Stage);
        Assert.False(state.IsSetupComplete);
        Assert.False(state.MustHandOffToLogin);
        Assert.Equal(SetupAttemptStatus.OutcomeUnknown, state.PendingAttempt!.Status);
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
    public void Recovery_cannot_drop_or_replace_previously_committed_module_receipts()
    {
        var owner = Receipt(InitialSetupStage.OwnerBound, SetupReceiptOwner.IdentityAccess, 1);
        var organization = Receipt(InitialSetupStage.OrganizationCreated, SetupReceiptOwner.Organization, 2);
        var established = Append(Append(
            InitialSetupLifecycle.Start(InstallationId, OperationId), owner), organization);
        var attemptId = Guid.CreateVersion7();
        var recovery = established
            .BeginAttempt(established.Version, attemptId,
                InitialSetupStage.InitialFiscalPeriodCreated, SetupReceiptOwner.Accounting,
                Fingerprint, Now)
            .MarkAttemptOutcomeUnknown(established.Version + 1, attemptId)
            .RequireRecovery("fiscal-period-commit-unknown");

        Assert.Throws<InvalidOperationException>(() =>
            recovery.ResolveRecovery(new[] { owner }));

        var substitutedOrganization = Receipt(
            InitialSetupStage.OrganizationCreated, SetupReceiptOwner.Organization, 3);
        Assert.Throws<InvalidOperationException>(() =>
            recovery.ResolveRecovery(new[] { owner, substitutedOrganization }));

        var fiscalPeriod = Receipt(
            InitialSetupStage.InitialFiscalPeriodCreated, SetupReceiptOwner.Accounting, 4);
        var resolved = recovery.ResolveRecovery(new[] { owner, organization, fiscalPeriod });

        Assert.Equal(InitialSetupStage.InitialFiscalPeriodCreated, resolved.Stage);
        Assert.Equal(new[] { owner, organization, fiscalPeriod }, resolved.Receipts);
        Assert.Null(resolved.PendingAttempt);
    }

    [Fact]
    public void Recovery_accepts_authoritative_owner_commit_timestamp_instead_of_projection_timestamp()
    {
        var projectedOwner = new SetupStepReceipt(
            InstallationId, OperationId, InitialSetupStage.OwnerBound,
            SetupReceiptOwner.IdentityAccess, OperationId, Fingerprint,
            Now, References(InitialSetupStage.OwnerBound));
        var afterOwner = Append(
            InitialSetupLifecycle.Start(InstallationId, OperationId), projectedOwner);
        var attemptId = Guid.CreateVersion7();
        var unknownOrganizationAttempt = afterOwner
            .BeginAttempt(afterOwner.Version, attemptId,
                InitialSetupStage.OrganizationCreated, SetupReceiptOwner.Organization,
                Fingerprint, Now.AddMinutes(1))
            .MarkAttemptOutcomeUnknown(afterOwner.Version + 1, attemptId);
        var recovery = unknownOrganizationAttempt.RequireRecovery("organization-commit-unknown");

        // The module timestamp is the real IdentityAccess DB commit time; the
        // original projection timestamp is when O-46 wrote OwnerBound locally.
        var authoritativeOwner = new SetupStepReceipt(
            projectedOwner.InstallationId,
            projectedOwner.SetupOperationId,
            projectedOwner.Stage,
            projectedOwner.Owner,
            projectedOwner.ModuleReceiptId,
            projectedOwner.PayloadFingerprint,
            Now.AddMilliseconds(-25),
            projectedOwner.ResourceReferences);

        var resolved = recovery.ResolveRecovery(new[] { authoritativeOwner });

        Assert.Equal(InitialSetupStage.OwnerBound, resolved.Stage);
        Assert.Equal(authoritativeOwner, Assert.Single(resolved.Receipts));
        Assert.Equal(SetupAttemptStatus.OutcomeUnknown, resolved.PendingAttempt!.Status);

        var conflictingOwner = new SetupStepReceipt(
            authoritativeOwner.InstallationId,
            authoritativeOwner.SetupOperationId,
            authoritativeOwner.Stage,
            authoritativeOwner.Owner,
            authoritativeOwner.ModuleReceiptId,
            new string('b', 64),
            authoritativeOwner.CommittedAtUtc,
            authoritativeOwner.ResourceReferences);
        Assert.Throws<InvalidOperationException>(() =>
            recovery.ResolveRecovery(new[] { conflictingOwner }));

        var conflictingAccount = new SetupStepReceipt(
            authoritativeOwner.InstallationId,
            authoritativeOwner.SetupOperationId,
            authoritativeOwner.Stage,
            authoritativeOwner.Owner,
            authoritativeOwner.ModuleReceiptId,
            authoritativeOwner.PayloadFingerprint,
            authoritativeOwner.CommittedAtUtc,
            new SetupResourceReferences(AccountId: Guid.NewGuid()));
        Assert.Throws<InvalidOperationException>(() =>
            recovery.ResolveRecovery(new[] { conflictingAccount }));
    }

    [Fact]
    public void Recovery_without_matching_receipt_preserves_unknown_attempt_for_exact_retry()
    {
        var attemptId = Guid.CreateVersion7();
        var recovery = InitialSetupLifecycle.Start(InstallationId, OperationId)
            .BeginAttempt(0, attemptId, InitialSetupStage.OwnerBound,
                SetupReceiptOwner.IdentityAccess, Fingerprint, Now)
            .MarkAttemptOutcomeUnknown(1, attemptId)
            .RequireRecovery("owner-claim-unknown");

        var resolved = recovery.ResolveRecovery(Array.Empty<SetupStepReceipt>());
        Assert.Equal(InitialSetupStage.NotStarted, resolved.Stage);
        Assert.Equal(SetupAttemptStatus.OutcomeUnknown, resolved.PendingAttempt!.Status);
        var retry = resolved.BeginAttempt(
            resolved.Version, attemptId, InitialSetupStage.OwnerBound,
            SetupReceiptOwner.IdentityAccess, Fingerprint, Now);
        Assert.Same(resolved, retry);

        var completed = retry.Apply(Receipt(InitialSetupStage.OwnerBound, SetupReceiptOwner.IdentityAccess, 1));
        Assert.Equal(InitialSetupStage.OwnerBound, completed.Stage);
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
            SetupReceiptOwner.IdentityAccess, Guid.NewGuid(), "not-a-digest", Now,
            References(InitialSetupStage.OwnerBound)));
        Assert.Throws<ArgumentException>(() => new SetupStepReceipt(
            InstallationId, OperationId, InitialSetupStage.OwnerBound,
            SetupReceiptOwner.IdentityAccess, Guid.NewGuid(), Fingerprint,
            Now.ToOffset(TimeSpan.FromHours(3)), References(InitialSetupStage.OwnerBound)));
    }

    [Fact]
    public void Completed_state_is_immutable()
    {
        var state = Append(
            Append(
                Append(
                    Append(InitialSetupLifecycle.Start(InstallationId, OperationId),
                        Receipt(InitialSetupStage.OwnerBound, SetupReceiptOwner.IdentityAccess, 1)),
                    Receipt(InitialSetupStage.OrganizationCreated, SetupReceiptOwner.Organization, 2)),
                Receipt(InitialSetupStage.InitialFiscalPeriodCreated, SetupReceiptOwner.Accounting, 3)),
            Receipt(InitialSetupStage.Completed, SetupReceiptOwner.Platform, 4));

        Assert.Throws<InvalidOperationException>(() => state.RequireRecovery("late-failure"));
        Assert.Same(state, state.Apply(Receipt(InitialSetupStage.Completed, SetupReceiptOwner.Platform, 4)));
        Assert.Throws<InvalidOperationException>(() =>
            state.Apply(Receipt(InitialSetupStage.Completed, SetupReceiptOwner.Platform, 5)));
    }
}
