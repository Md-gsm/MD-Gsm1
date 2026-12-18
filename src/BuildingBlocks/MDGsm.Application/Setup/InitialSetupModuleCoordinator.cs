using System;
using System.Collections.Generic;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace MDGsm.Application.Setup;

/// <summary>
/// Authoritative IdentityAccess receipt reader. Implementations must read the
/// durable O-46/IdentityAccess owner evidence, never the Platform JSON projection.
/// </summary>
public interface IInitialSetupOwnerReceiptReader
{
    ValueTask<SetupStepReceipt?> ReadCommittedOwnerReceiptAsync(
        Guid installationId,
        Guid setupOperationId,
        CancellationToken cancellationToken);
}

/// <summary>
/// Organization-owned first-run command/read-back port. The fingerprint must
/// be the exact versioned fingerprint accepted and stored by Organization.
/// </summary>
public interface IInitialSetupOrganizationBootstrapPort
{
    string CreatePayloadFingerprint(
        Guid installationId,
        Guid setupOperationId,
        string shopDisplayName,
        Guid verifiedOwnerAccountId);

    ValueTask ExecuteAsync(
        Guid installationId,
        Guid setupOperationId,
        string shopDisplayName,
        Guid verifiedOwnerAccountId,
        CancellationToken cancellationToken);

    ValueTask<SetupStepReceipt?> ReadCommittedReceiptAsync(
        Guid installationId,
        Guid setupOperationId,
        CancellationToken cancellationToken);
}

/// <summary>
/// Accounting-owned first FiscalPeriod command/read-back port. The fingerprint
/// must be the exact versioned fingerprint accepted and stored by Accounting.
/// </summary>
public interface IInitialSetupFiscalPeriodBootstrapPort
{
    string CreatePayloadFingerprint(
        Guid installationId,
        Guid setupOperationId,
        int jalaliFiscalYear,
        Guid verifiedOrganizationId);

    ValueTask ExecuteAsync(
        Guid installationId,
        Guid setupOperationId,
        int jalaliFiscalYear,
        Guid verifiedOrganizationId,
        CancellationToken cancellationToken);

    ValueTask<SetupStepReceipt?> ReadCommittedReceiptAsync(
        Guid installationId,
        Guid setupOperationId,
        CancellationToken cancellationToken);
}

public enum InitialSetupCoordinatorStatus
{
    WaitingForOwner = 1,
    OrganizationCreated = 2,
    FiscalPeriodCreated = 3,
    Completed = 4,
    RecoveryRequired = 5,
    Conflict = 6
}

public sealed record InitialSetupCoordinatorResult(
    InitialSetupCoordinatorStatus Status,
    InitialSetupStage Stage,
    long Version,
    string? RecoveryCode = null);

/// <summary>
/// Platform-owned first-run orchestration. It never writes module tables:
/// each module port executes its own transaction and returns a receipt read
/// back from that module's authoritative persistence.
/// </summary>
public sealed class InitialSetupModuleCoordinator
{
    private readonly IInitialSetupLifecycleStore _lifecycleStore;
    private readonly IInitialSetupInputSnapshotStore _inputStore;
    private readonly IInitialSetupOwnerReceiptReader _ownerReader;
    private readonly IInitialSetupOrganizationBootstrapPort _organization;
    private readonly IInitialSetupFiscalPeriodBootstrapPort _accounting;

    public InitialSetupModuleCoordinator(
        IInitialSetupLifecycleStore lifecycleStore,
        IInitialSetupInputSnapshotStore inputStore,
        IInitialSetupOwnerReceiptReader ownerReader,
        IInitialSetupOrganizationBootstrapPort organization,
        IInitialSetupFiscalPeriodBootstrapPort accounting)
    {
        _lifecycleStore = lifecycleStore ?? throw new ArgumentNullException(nameof(lifecycleStore));
        _inputStore = inputStore ?? throw new ArgumentNullException(nameof(inputStore));
        _ownerReader = ownerReader ?? throw new ArgumentNullException(nameof(ownerReader));
        _organization = organization ?? throw new ArgumentNullException(nameof(organization));
        _accounting = accounting ?? throw new ArgumentNullException(nameof(accounting));
    }

    public async ValueTask<InitialSetupCoordinatorResult> ContinueAsync(
        Guid installationId,
        Guid setupOperationId,
        CancellationToken cancellationToken)
    {
        if (installationId == Guid.Empty) throw new ArgumentException("InstallationId is required.", nameof(installationId));
        if (setupOperationId == Guid.Empty) throw new ArgumentException("SetupOperationId is required.", nameof(setupOperationId));

        var state = await _lifecycleStore.LoadAsync(installationId, setupOperationId, cancellationToken)
            .ConfigureAwait(false);
        if (state is null)
            return new InitialSetupCoordinatorResult(
                InitialSetupCoordinatorStatus.Conflict, InitialSetupStage.NotStarted, 0, "lifecycle-state-missing");

        if (state.Stage == InitialSetupStage.Completed)
            return Result(state, InitialSetupCoordinatorStatus.Completed);

        if (state.Stage == InitialSetupStage.RecoveryRequired)
        {
            state = await ReconcileRecoveryAsync(state, cancellationToken).ConfigureAwait(false);
            if (state is null || state.Stage == InitialSetupStage.RecoveryRequired)
                return state is null
                    ? new InitialSetupCoordinatorResult(InitialSetupCoordinatorStatus.Conflict,
                        InitialSetupStage.RecoveryRequired, 0, "recovery-snapshot-conflict")
                    : Result(state, InitialSetupCoordinatorStatus.RecoveryRequired);
            if (state.Stage == InitialSetupStage.Completed)
                return Result(state, InitialSetupCoordinatorStatus.Completed);
        }

        // A process-scoped InProgress marker cannot survive a process restart as
        // proof that its module call is still executing. Move it to recovery.
        if (state.PendingAttempt is { } pending &&
            pending.ProcessInstanceId != InitialSetupLifecycle.RunningProcessInstanceId)
        {
            if (!await _lifecycleStore.TryRequireRecoveryAsync(
                    state, "process-incarnation-changed", cancellationToken).ConfigureAwait(false))
                return await ReloadConflictAsync(installationId, setupOperationId, cancellationToken).ConfigureAwait(false);
            state = await _lifecycleStore.LoadAsync(installationId, setupOperationId, cancellationToken)
                .ConfigureAwait(false);
            if (state is null || state.Stage != InitialSetupStage.RecoveryRequired)
                return new InitialSetupCoordinatorResult(
                    InitialSetupCoordinatorStatus.Conflict, state?.Stage ?? InitialSetupStage.NotStarted,
                    state?.Version ?? 0, "restart-recovery-transition-not-durable");
            state = await ReconcileRecoveryAsync(state, cancellationToken).ConfigureAwait(false);
            if (state is null || state.Stage == InitialSetupStage.RecoveryRequired)
                return state is null
                    ? new InitialSetupCoordinatorResult(InitialSetupCoordinatorStatus.Conflict,
                        InitialSetupStage.RecoveryRequired, 0, "restart-reconciliation-conflict")
                    : Result(state, InitialSetupCoordinatorStatus.RecoveryRequired);
        }

        var inputs = await _inputStore.ReadAsync(cancellationToken).ConfigureAwait(false);
        if (inputs is null ||
            inputs.InstallationId != installationId ||
            inputs.SetupOperationId != setupOperationId)
            return Result(state, InitialSetupCoordinatorStatus.Conflict, "first-run-input-snapshot-missing-or-mismatched");

        var ownerReceipt = await _ownerReader.ReadCommittedOwnerReceiptAsync(
            installationId, setupOperationId, cancellationToken).ConfigureAwait(false);
        if (ownerReceipt is null)
            return Result(state, InitialSetupCoordinatorStatus.WaitingForOwner);
        if (!IsReceiptIdentityValid(ownerReceipt, installationId, setupOperationId,
                InitialSetupStage.OwnerBound, SetupReceiptOwner.IdentityAccess))
            return await RequireRecoveryAndReturnAsync(state, "identityaccess-owner-receipt-invalid", cancellationToken)
                .ConfigureAwait(false);

        // O-46 is the writer of the OwnerBound projection. If the owner-side
        // receipt exists but the projection is missing, reconcile only from the
        // authoritative module reader; never fabricate a PendingAttempt.
        if (!state.Receipts.Any(x => x.Stage == InitialSetupStage.OwnerBound))
        {
            if (!await _lifecycleStore.TryRequireRecoveryAsync(
                    state, "owner-receipt-projection-missing", cancellationToken).ConfigureAwait(false))
                return await ReloadConflictAsync(installationId, setupOperationId, cancellationToken).ConfigureAwait(false);
            state = await _lifecycleStore.LoadAsync(installationId, setupOperationId, cancellationToken)
                .ConfigureAwait(false);
            if (state is null)
                return new InitialSetupCoordinatorResult(InitialSetupCoordinatorStatus.Conflict,
                    InitialSetupStage.RecoveryRequired, 0, "owner-projection-recovery-load-failed");
            state = await ReconcileRecoveryAsync(state, cancellationToken).ConfigureAwait(false);
            if (state is null || state.Stage == InitialSetupStage.RecoveryRequired)
                return state is null
                    ? new InitialSetupCoordinatorResult(InitialSetupCoordinatorStatus.Conflict,
                        InitialSetupStage.RecoveryRequired, 0, "owner-projection-reconciliation-conflict")
                    : Result(state, InitialSetupCoordinatorStatus.RecoveryRequired);
        }
        else if (!InitialSetupLifecycle.MatchesVerifiedReceipt(
                     state.Receipts.Single(x => x.Stage == InitialSetupStage.OwnerBound), ownerReceipt))
        {
            return await RequireRecoveryAndReturnAsync(state, "owner-receipt-projection-mismatch", cancellationToken)
                .ConfigureAwait(false);
        }

        if (state.Stage == InitialSetupStage.OwnerBound)
        {
            var ownerAccountId = ownerReceipt.ResourceReferences.AccountId!.Value;
            var fingerprint = _organization.CreatePayloadFingerprint(
                installationId, setupOperationId, inputs.ShopDisplayName, ownerAccountId);
            state = await ExecuteModuleStepAsync(
                state,
                InitialSetupStage.OrganizationCreated,
                SetupReceiptOwner.Organization,
                fingerprint,
                async ct => await _organization.ExecuteAsync(
                    installationId, setupOperationId, inputs.ShopDisplayName, ownerAccountId, ct).ConfigureAwait(false),
                async ct => await _organization.ReadCommittedReceiptAsync(
                    installationId, setupOperationId, ct).ConfigureAwait(false),
                cancellationToken).ConfigureAwait(false);

            if (state.Stage == InitialSetupStage.RecoveryRequired)
                return Result(state, InitialSetupCoordinatorStatus.RecoveryRequired);
            if (state.Stage == InitialSetupStage.OwnerBound)
                return Result(state, InitialSetupCoordinatorStatus.Conflict, "organization-step-not-committed");
        }

        if (state.Stage == InitialSetupStage.OrganizationCreated)
        {
            var organizationReceipt = state.Receipts.Single(x => x.Stage == InitialSetupStage.OrganizationCreated);
            var organizationId = organizationReceipt.ResourceReferences.OrganizationId!.Value;
            var fingerprint = _accounting.CreatePayloadFingerprint(
                installationId, setupOperationId, inputs.JalaliFiscalYear, organizationId);
            state = await ExecuteModuleStepAsync(
                state,
                InitialSetupStage.InitialFiscalPeriodCreated,
                SetupReceiptOwner.Accounting,
                fingerprint,
                async ct => await _accounting.ExecuteAsync(
                    installationId, setupOperationId, inputs.JalaliFiscalYear, organizationId, ct).ConfigureAwait(false),
                async ct => await _accounting.ReadCommittedReceiptAsync(
                    installationId, setupOperationId, ct).ConfigureAwait(false),
                cancellationToken).ConfigureAwait(false);

            if (state.Stage == InitialSetupStage.RecoveryRequired)
                return Result(state, InitialSetupCoordinatorStatus.RecoveryRequired);
            if (state.Stage == InitialSetupStage.OrganizationCreated)
                return Result(state, InitialSetupCoordinatorStatus.Conflict, "accounting-step-not-committed");
        }

        if (state.Stage == InitialSetupStage.InitialFiscalPeriodCreated)
        {
            var references = BuildCompletedReferences(state);
            var fingerprint = CreateCompletedFingerprint(installationId, setupOperationId, references);
            if (state.PendingAttempt is null)
            {
                var attemptId = Guid.CreateVersion7();
                if (!await _lifecycleStore.TryBeginAttemptAsync(
                        state, attemptId, InitialSetupStage.Completed, SetupReceiptOwner.Platform,
                        fingerprint, DateTimeOffset.UtcNow, cancellationToken).ConfigureAwait(false))
                    return await ReloadConflictAsync(installationId, setupOperationId, cancellationToken).ConfigureAwait(false);

                state = await _lifecycleStore.LoadAsync(installationId, setupOperationId, cancellationToken)
                    .ConfigureAwait(false);
            }

            if (state?.PendingAttempt is null ||
                state.PendingAttempt.ExpectedStage != InitialSetupStage.Completed ||
                state.PendingAttempt.ExpectedOwner != SetupReceiptOwner.Platform ||
                !string.Equals(state.PendingAttempt.PayloadFingerprint, fingerprint, StringComparison.Ordinal))
                return new InitialSetupCoordinatorResult(InitialSetupCoordinatorStatus.Conflict,
                    state?.Stage ?? InitialSetupStage.NotStarted, state?.Version ?? 0, "completion-intent-not-durable");

            // SetupOperationId is stable for the installation and is the
            // deterministic Platform completion receipt identity. A restart
            // after write-ahead intent therefore cannot mint a competing ID.
            var completed = new SetupStepReceipt(
                installationId, setupOperationId, InitialSetupStage.Completed, SetupReceiptOwner.Platform,
                setupOperationId, fingerprint, DateTimeOffset.UtcNow, references);
            if (!await _lifecycleStore.TryAppendAsync(state, completed, cancellationToken).ConfigureAwait(false))
                return await ReloadConflictAsync(installationId, setupOperationId, cancellationToken).ConfigureAwait(false);

            state = await _lifecycleStore.LoadAsync(installationId, setupOperationId, cancellationToken)
                .ConfigureAwait(false);
            if (state is null || state.Stage != InitialSetupStage.Completed || state.PendingAttempt is not null)
                return new InitialSetupCoordinatorResult(InitialSetupCoordinatorStatus.Conflict,
                    state?.Stage ?? InitialSetupStage.NotStarted, state?.Version ?? 0, "completed-state-readback-failed");
        }

        return Result(state, state.Stage == InitialSetupStage.Completed
            ? InitialSetupCoordinatorStatus.Completed
            : state.Stage == InitialSetupStage.InitialFiscalPeriodCreated
                ? InitialSetupCoordinatorStatus.FiscalPeriodCreated
                : InitialSetupCoordinatorStatus.OrganizationCreated);
    }

    private async ValueTask<InitialSetupLifecycle> ExecuteModuleStepAsync(
        InitialSetupLifecycle state,
        InitialSetupStage stage,
        SetupReceiptOwner owner,
        string fingerprint,
        Func<CancellationToken, ValueTask> execute,
        Func<CancellationToken, ValueTask<SetupStepReceipt?>> readReceipt,
        CancellationToken cancellationToken)
    {
        if (fingerprint is null || fingerprint.Length != 64 || fingerprint.Any(c => !Uri.IsHexDigit(c)))
            return await RequireRecoveryAndLoadAsync(state, "module-payload-fingerprint-invalid", cancellationToken)
                .ConfigureAwait(false);

        var attemptId = Guid.CreateVersion7();
        if (state.PendingAttempt is null)
        {
            if (!await _lifecycleStore.TryBeginAttemptAsync(
                    state, attemptId, stage, owner, fingerprint, DateTimeOffset.UtcNow, cancellationToken)
                .ConfigureAwait(false))
                return (await _lifecycleStore.LoadAsync(state.InstallationId, state.SetupOperationId, cancellationToken)
                    .ConfigureAwait(false)) ?? state;
            state = (await _lifecycleStore.LoadAsync(state.InstallationId, state.SetupOperationId, cancellationToken)
                .ConfigureAwait(false)) ?? state;
        }
        else if (state.PendingAttempt.ExpectedStage != stage ||
                 state.PendingAttempt.ExpectedOwner != owner ||
                 !string.Equals(state.PendingAttempt.PayloadFingerprint, fingerprint, StringComparison.Ordinal))
        {
            return await RequireRecoveryAndLoadAsync(state, "pending-attempt-does-not-match-module-command", cancellationToken)
                .ConfigureAwait(false);
        }

        if (state.PendingAttempt is null)
            return state;

        try
        {
            // An OutcomeUnknown attempt is replayed with the exact same
            // operation and payload. The module adapter must provide exact
            // idempotency; it must never generate a new setup operation.
            await execute(cancellationToken).ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            return await RequireRecoveryAndLoadAsync(state, "module-call-cancelled-outcome-unknown", CancellationToken.None)
                .ConfigureAwait(false);
        }
        catch (Exception)
        {
            // An exception may be raised after COMMIT. Preserve the pending
            // attempt and reconcile by authoritative receipt read-back.
            return await RequireRecoveryAndLoadAsync(state, "module-call-outcome-unknown", CancellationToken.None)
                .ConfigureAwait(false);
        }

        SetupStepReceipt? receipt;
        try
        {
            receipt = await readReceipt(cancellationToken).ConfigureAwait(false);
        }
        catch (Exception)
        {
            return await RequireRecoveryAndLoadAsync(state, "module-receipt-read-outcome-unknown", CancellationToken.None)
                .ConfigureAwait(false);
        }

        if (receipt is null)
            return await RequireRecoveryAndLoadAsync(state, "module-commit-receipt-not-visible", CancellationToken.None)
                .ConfigureAwait(false);

        if (!IsReceiptIdentityValid(receipt, state.InstallationId, state.SetupOperationId, stage, owner) ||
            !string.Equals(receipt.PayloadFingerprint, state.PendingAttempt.PayloadFingerprint, StringComparison.Ordinal))
            return await RequireRecoveryAndLoadAsync(state, "module-receipt-does-not-match-pending-attempt", CancellationToken.None)
                .ConfigureAwait(false);

        if (!await _lifecycleStore.TryAppendAsync(state, receipt, cancellationToken).ConfigureAwait(false))
            return (await _lifecycleStore.LoadAsync(state.InstallationId, state.SetupOperationId, cancellationToken)
                .ConfigureAwait(false)) ?? state;

        return (await _lifecycleStore.LoadAsync(state.InstallationId, state.SetupOperationId, cancellationToken)
            .ConfigureAwait(false)) ?? state;
    }

    private async ValueTask<InitialSetupLifecycle?> ReconcileRecoveryAsync(
        InitialSetupLifecycle recovery,
        CancellationToken cancellationToken)
    {
        var receipts = new List<SetupStepReceipt>(3);
        var owner = await _ownerReader.ReadCommittedOwnerReceiptAsync(
            recovery.InstallationId, recovery.SetupOperationId, cancellationToken).ConfigureAwait(false);
        if (owner is not null) receipts.Add(owner);

        var organization = await _organization.ReadCommittedReceiptAsync(
            recovery.InstallationId, recovery.SetupOperationId, cancellationToken).ConfigureAwait(false);
        if (organization is not null) receipts.Add(organization);

        var fiscalPeriod = await _accounting.ReadCommittedReceiptAsync(
            recovery.InstallationId, recovery.SetupOperationId, cancellationToken).ConfigureAwait(false);
        if (fiscalPeriod is not null) receipts.Add(fiscalPeriod);

        if (receipts.Any(receipt => !IsReceiptIdentityValid(
                receipt, recovery.InstallationId, recovery.SetupOperationId, receipt.Stage, receipt.Owner)))
            return recovery;

        if (!await _lifecycleStore.TryResolveRecoveryAsync(recovery, receipts, cancellationToken).ConfigureAwait(false))
            return (await _lifecycleStore.LoadAsync(recovery.InstallationId, recovery.SetupOperationId, cancellationToken)
                .ConfigureAwait(false));

        return await _lifecycleStore.LoadAsync(recovery.InstallationId, recovery.SetupOperationId, cancellationToken)
            .ConfigureAwait(false);
    }

    private async ValueTask<InitialSetupLifecycle> RequireRecoveryAndLoadAsync(
        InitialSetupLifecycle state,
        string code,
        CancellationToken cancellationToken)
    {
        if (state.Stage != InitialSetupStage.RecoveryRequired)
        {
            _ = await _lifecycleStore.TryRequireRecoveryAsync(state, code, cancellationToken).ConfigureAwait(false);
        }
        return (await _lifecycleStore.LoadAsync(state.InstallationId, state.SetupOperationId, cancellationToken)
            .ConfigureAwait(false)) ?? state;
    }

    private async ValueTask<InitialSetupCoordinatorResult> RequireRecoveryAndReturnAsync(
        InitialSetupLifecycle state,
        string code,
        CancellationToken cancellationToken)
    {
        var recovery = await RequireRecoveryAndLoadAsync(state, code, cancellationToken).ConfigureAwait(false);
        return Result(recovery, InitialSetupCoordinatorStatus.RecoveryRequired);
    }

    private async ValueTask<InitialSetupCoordinatorResult> ReloadConflictAsync(
        Guid installationId,
        Guid setupOperationId,
        CancellationToken cancellationToken)
    {
        var state = await _lifecycleStore.LoadAsync(installationId, setupOperationId, cancellationToken)
            .ConfigureAwait(false);
        return state is null
            ? new InitialSetupCoordinatorResult(InitialSetupCoordinatorStatus.Conflict,
                InitialSetupStage.NotStarted, 0, "lifecycle-state-missing")
            : Result(state, state.Stage == InitialSetupStage.RecoveryRequired
                ? InitialSetupCoordinatorStatus.RecoveryRequired
                : InitialSetupCoordinatorStatus.Conflict, "lifecycle-version-conflict");
    }

    private static InitialSetupCoordinatorResult Result(
        InitialSetupLifecycle state,
        InitialSetupCoordinatorStatus status,
        string? code = null) =>
        new(status, state.Stage, state.Version, code ?? state.RecoveryCode);

    private static bool IsReceiptIdentityValid(
        SetupStepReceipt receipt,
        Guid installationId,
        Guid setupOperationId,
        InitialSetupStage stage,
        SetupReceiptOwner owner) =>
        receipt.InstallationId == installationId &&
        receipt.SetupOperationId == setupOperationId &&
        receipt.Stage == stage &&
        receipt.Owner == owner;

    private static SetupResourceReferences BuildCompletedReferences(InitialSetupLifecycle state)
    {
        var owner = state.Receipts.Single(x => x.Stage == InitialSetupStage.OwnerBound).ResourceReferences;
        var organization = state.Receipts.Single(x => x.Stage == InitialSetupStage.OrganizationCreated).ResourceReferences;
        var period = state.Receipts.Single(x => x.Stage == InitialSetupStage.InitialFiscalPeriodCreated).ResourceReferences;
        return new SetupResourceReferences(
            owner.AccountId,
            organization.OrganizationId,
            organization.OrganizationUnitId,
            organization.BranchId,
            organization.WarehouseId,
            organization.OwnerAccountId,
            organization.AccountBranchAssignmentId,
            organization.AccountWarehouseAssignmentId,
            period.FiscalPeriodId);
    }

    private static string CreateCompletedFingerprint(
        Guid installationId,
        Guid setupOperationId,
        SetupResourceReferences references)
    {
        var canonical = string.Join("\n",
            "MDGSM.PLATFORM.FIRST_RUN_COMPLETED",
            "v1",
            installationId.ToString("D"),
            setupOperationId.ToString("D"),
            references.AccountId?.ToString("D"),
            references.OrganizationId?.ToString("D"),
            references.OrganizationUnitId?.ToString("D"),
            references.BranchId?.ToString("D"),
            references.WarehouseId?.ToString("D"),
            references.OwnerAccountId?.ToString("D"),
            references.AccountBranchAssignmentId?.ToString("D"),
            references.AccountWarehouseAssignmentId?.ToString("D"),
            references.FiscalPeriodId?.ToString("D"));
        var digest = SHA256.HashData(Encoding.UTF8.GetBytes(canonical));
        try { return Convert.ToHexString(digest).ToLowerInvariant(); }
        finally { CryptographicOperations.ZeroMemory(digest); }
    }
}
