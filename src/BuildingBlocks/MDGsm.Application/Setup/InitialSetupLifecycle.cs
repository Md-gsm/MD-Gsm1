using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;

namespace MDGsm.Application.Setup;

public enum InitialSetupStage
{
    NotStarted = 0,
    OwnerBound = 1,
    OrganizationCreated = 2,
    InitialFiscalPeriodCreated = 3,
    Completed = 4,
    RecoveryRequired = 5
}

public enum SetupReceiptOwner
{
    IdentityAccess = 1,
    Organization = 2,
    Accounting = 3,
    Platform = 4
}


public enum SetupAttemptStatus
{
    InProgress = 1,
    OutcomeUnknown = 2
}

/// <summary>
/// Non-secret write-ahead intent for one module-owned first-run operation.
/// It contains only stable IDs, an approved request fingerprint and timestamps.
/// </summary>
public sealed record InitialSetupPendingAttempt
{
    public InitialSetupPendingAttempt(
        Guid installationId,
        Guid setupOperationId,
        InitialSetupStage expectedStage,
        SetupReceiptOwner expectedOwner,
        Guid attemptId,
        Guid processInstanceId,
        string payloadFingerprint,
        DateTimeOffset startedAtUtc,
        SetupAttemptStatus status)
    {
        if (installationId == Guid.Empty) throw new ArgumentException("InstallationId is required.", nameof(installationId));
        if (setupOperationId == Guid.Empty) throw new ArgumentException("SetupOperationId is required.", nameof(setupOperationId));
        if (attemptId == Guid.Empty) throw new ArgumentException("AttemptId is required.", nameof(attemptId));
        if (processInstanceId == Guid.Empty ||
            processInstanceId.ToString("D")[14] != '7' ||
            processInstanceId.ToString("D")[19] is not ('8' or '9' or 'a' or 'b'))
            throw new ArgumentException("ProcessInstanceId must be a non-empty UUIDv7.", nameof(processInstanceId));
        if (startedAtUtc.Offset != TimeSpan.Zero) throw new ArgumentException("Attempt timestamp must be UTC.", nameof(startedAtUtc));
        if (payloadFingerprint is null || payloadFingerprint.Length != 64 || payloadFingerprint.Any(c => !Uri.IsHexDigit(c)))
            throw new ArgumentException("Payload fingerprint must be a SHA-256 hexadecimal digest.", nameof(payloadFingerprint));

        var owner = expectedStage switch
        {
            InitialSetupStage.OwnerBound => SetupReceiptOwner.IdentityAccess,
            InitialSetupStage.OrganizationCreated => SetupReceiptOwner.Organization,
            InitialSetupStage.InitialFiscalPeriodCreated => SetupReceiptOwner.Accounting,
            InitialSetupStage.Completed => SetupReceiptOwner.Platform,
            _ => throw new ArgumentOutOfRangeException(nameof(expectedStage), "This stage cannot have a pending attempt.")
        };
        if (expectedOwner != owner) throw new ArgumentException("Attempt owner does not own the expected stage.", nameof(expectedOwner));
        if (status is not (SetupAttemptStatus.InProgress or SetupAttemptStatus.OutcomeUnknown))
            throw new ArgumentOutOfRangeException(nameof(status));

        InstallationId = installationId;
        SetupOperationId = setupOperationId;
        ExpectedStage = expectedStage;
        ExpectedOwner = expectedOwner;
        AttemptId = attemptId;
        ProcessInstanceId = processInstanceId;
        PayloadFingerprint = payloadFingerprint.ToLowerInvariant();
        StartedAtUtc = startedAtUtc;
        Status = status;
    }

    public Guid InstallationId { get; }
    public Guid SetupOperationId { get; }
    public InitialSetupStage ExpectedStage { get; }
    public SetupReceiptOwner ExpectedOwner { get; }
    public Guid AttemptId { get; }
    public Guid ProcessInstanceId { get; }
    public string PayloadFingerprint { get; }
    public DateTimeOffset StartedAtUtc { get; }
    public SetupAttemptStatus Status { get; }

    public InitialSetupPendingAttempt MarkOutcomeUnknown() =>
        Status == SetupAttemptStatus.OutcomeUnknown
            ? this
            : new InitialSetupPendingAttempt(
                InstallationId, SetupOperationId, ExpectedStage, ExpectedOwner,
                AttemptId, ProcessInstanceId, PayloadFingerprint, StartedAtUtc, SetupAttemptStatus.OutcomeUnknown);

    public bool Matches(SetupStepReceipt receipt) =>
        receipt.InstallationId == InstallationId &&
        receipt.SetupOperationId == SetupOperationId &&
        receipt.Stage == ExpectedStage &&
        receipt.Owner == ExpectedOwner &&
        string.Equals(receipt.PayloadFingerprint, PayloadFingerprint, StringComparison.Ordinal);
}

/// <summary>
/// Opaque, non-secret resource identities returned by the owning modules.
/// Fields are optional at the type level; each receipt stage validates its
/// required subset before the lifecycle accepts it.
/// </summary>
public sealed record SetupResourceReferences(
    Guid? AccountId = null,
    Guid? OrganizationId = null,
    Guid? OrganizationUnitId = null,
    Guid? BranchId = null,
    Guid? WarehouseId = null,
    Guid? OwnerAccountId = null,
    Guid? AccountBranchAssignmentId = null,
    Guid? AccountWarehouseAssignmentId = null,
    Guid? FiscalPeriodId = null)
{
    public void ValidateFor(InitialSetupStage stage)
    {
        foreach (var value in new[]
        {
            AccountId, OrganizationId, OrganizationUnitId, BranchId, WarehouseId,
            OwnerAccountId, AccountBranchAssignmentId, AccountWarehouseAssignmentId, FiscalPeriodId
        })
        {
            if (value == Guid.Empty)
                throw new ArgumentException("Opaque resource references cannot contain an empty identifier.");
        }

        static void Required(Guid? value, string name)
        {
            if (value is null || value == Guid.Empty)
                throw new ArgumentException($"The {name} resource reference is required for this setup receipt.");
        }

        switch (stage)
        {
            case InitialSetupStage.OwnerBound:
                Required(AccountId, nameof(AccountId));
                break;
            case InitialSetupStage.OrganizationCreated:
                Required(AccountId, nameof(AccountId));
                Required(OrganizationId, nameof(OrganizationId));
                Required(OrganizationUnitId, nameof(OrganizationUnitId));
                Required(BranchId, nameof(BranchId));
                Required(WarehouseId, nameof(WarehouseId));
                Required(OwnerAccountId, nameof(OwnerAccountId));
                Required(AccountBranchAssignmentId, nameof(AccountBranchAssignmentId));
                Required(AccountWarehouseAssignmentId, nameof(AccountWarehouseAssignmentId));
                if (AccountId != OwnerAccountId)
                    throw new ArgumentException("Organization OwnerAccountId must equal the verified IdentityAccess AccountId.");
                break;
            case InitialSetupStage.InitialFiscalPeriodCreated:
                Required(OrganizationId, nameof(OrganizationId));
                Required(FiscalPeriodId, nameof(FiscalPeriodId));
                break;
            case InitialSetupStage.Completed:
                Required(AccountId, nameof(AccountId));
                Required(OrganizationId, nameof(OrganizationId));
                Required(OrganizationUnitId, nameof(OrganizationUnitId));
                Required(BranchId, nameof(BranchId));
                Required(WarehouseId, nameof(WarehouseId));
                Required(OwnerAccountId, nameof(OwnerAccountId));
                Required(AccountBranchAssignmentId, nameof(AccountBranchAssignmentId));
                Required(AccountWarehouseAssignmentId, nameof(AccountWarehouseAssignmentId));
                Required(FiscalPeriodId, nameof(FiscalPeriodId));
                if (AccountId != OwnerAccountId)
                    throw new ArgumentException("Completed OwnerAccountId must equal the verified IdentityAccess AccountId.");
                break;
            default:
                throw new ArgumentOutOfRangeException(nameof(stage));
        }
    }
}

/// <summary>
/// A module-owned, non-secret acknowledgement of one committed first-run step.
/// The payload fingerprint is a lower-case SHA-256 hex digest; it is not a
/// password hash, challenge, credential or serialized business payload.
/// </summary>
public sealed record SetupStepReceipt
{
    public SetupStepReceipt(
        Guid installationId,
        Guid setupOperationId,
        InitialSetupStage stage,
        SetupReceiptOwner owner,
        Guid moduleReceiptId,
        string payloadFingerprint,
        DateTimeOffset committedAtUtc,
        SetupResourceReferences resourceReferences)
    {
        if (installationId == Guid.Empty)
            throw new ArgumentException("InstallationId is required.", nameof(installationId));
        if (setupOperationId == Guid.Empty)
            throw new ArgumentException("SetupOperationId is required.", nameof(setupOperationId));
        if (moduleReceiptId == Guid.Empty)
            throw new ArgumentException("Module receipt identifier is required.", nameof(moduleReceiptId));
        if (committedAtUtc.Offset != TimeSpan.Zero)
            throw new ArgumentException("Receipt timestamp must be UTC.", nameof(committedAtUtc));
        if (payloadFingerprint is null ||
            payloadFingerprint.Length != 64 ||
            payloadFingerprint.Any(c => !Uri.IsHexDigit(c)))
            throw new ArgumentException("Payload fingerprint must be a SHA-256 hexadecimal digest.", nameof(payloadFingerprint));

        var expectedOwner = stage switch
        {
            InitialSetupStage.OwnerBound => SetupReceiptOwner.IdentityAccess,
            InitialSetupStage.OrganizationCreated => SetupReceiptOwner.Organization,
            InitialSetupStage.InitialFiscalPeriodCreated => SetupReceiptOwner.Accounting,
            InitialSetupStage.Completed => SetupReceiptOwner.Platform,
            _ => throw new ArgumentOutOfRangeException(nameof(stage), "This stage cannot be acknowledged by a module receipt.")
        };
        if (owner != expectedOwner)
            throw new ArgumentException("The receipt owner does not own the requested setup stage.", nameof(owner));

        InstallationId = installationId;
        SetupOperationId = setupOperationId;
        Stage = stage;
        Owner = owner;
        ModuleReceiptId = moduleReceiptId;
        PayloadFingerprint = payloadFingerprint.ToLowerInvariant();
        ArgumentNullException.ThrowIfNull(resourceReferences);
        resourceReferences.ValidateFor(stage);
        ResourceReferences = resourceReferences;
        CommittedAtUtc = committedAtUtc;
    }

    public Guid InstallationId { get; }
    public Guid SetupOperationId { get; }
    public InitialSetupStage Stage { get; }
    public SetupReceiptOwner Owner { get; }
    public Guid ModuleReceiptId { get; }
    public string PayloadFingerprint { get; }
    public DateTimeOffset CommittedAtUtc { get; }
    public SetupResourceReferences ResourceReferences { get; }
}

/// <summary>
/// Pure first-run lifecycle transition model. Persistence is deliberately a
/// separate Platform adapter: callers must append receipts durably and use
/// optimistic concurrency before exposing the next Wizard step.
/// </summary>
public sealed class InitialSetupLifecycle
{
    /// <summary>
    /// Non-secret process incarnation used to classify a persisted InProgress
    /// attempt after a service/process restart. A new process gets a new UUIDv7.
    /// </summary>
    public static Guid RunningProcessInstanceId { get; } = Guid.CreateVersion7();

    private readonly IReadOnlyDictionary<InitialSetupStage, SetupStepReceipt> _receipts;

    private InitialSetupLifecycle(
        Guid installationId,
        Guid setupOperationId,
        InitialSetupStage stage,
        long version,
        IReadOnlyDictionary<InitialSetupStage, SetupStepReceipt> receipts,
        string? recoveryCode,
        InitialSetupPendingAttempt? pendingAttempt = null)
    {
        InstallationId = installationId;
        SetupOperationId = setupOperationId;
        Stage = stage;
        Version = version;
        _receipts = receipts;
        RecoveryCode = recoveryCode;
        PendingAttempt = pendingAttempt;
    }

    public Guid InstallationId { get; }
    public Guid SetupOperationId { get; }
    public InitialSetupStage Stage { get; }
    public long Version { get; }
    public string? RecoveryCode { get; }
    public InitialSetupPendingAttempt? PendingAttempt { get; }
    public IReadOnlyCollection<SetupStepReceipt> Receipts => _receipts.Values.ToArray();
    /// <summary>
    /// True only when the setup receipts have reached the terminal Completed stage.
    /// This does not represent an authenticated user session or authorize Dashboard access.
    /// </summary>
    public bool IsSetupComplete => Stage == InitialSetupStage.Completed;

    /// <summary>
    /// The caller must route setup completion to the normal Owner Login flow.
    /// This property describes the required hand-off, not current authentication/session state; those belong to IdentityAccess.
    /// </summary>
    public bool MustHandOffToLogin => IsSetupComplete;

    public static InitialSetupLifecycle Start(Guid installationId, Guid setupOperationId)
    {
        if (installationId == Guid.Empty) throw new ArgumentException("InstallationId is required.", nameof(installationId));
        if (setupOperationId == Guid.Empty) throw new ArgumentException("SetupOperationId is required.", nameof(setupOperationId));
        return new InitialSetupLifecycle(
            installationId, setupOperationId, InitialSetupStage.NotStarted, 0,
            new Dictionary<InitialSetupStage, SetupStepReceipt>(), null);
    }



    /// <summary>
    /// Rehydrates a persisted lifecycle snapshot only after validating its complete
    /// contiguous receipt prefix, pending attempt identity and terminal/recovery state.
    /// </summary>
    public static InitialSetupLifecycle RestoreFromDurableSnapshot(
        Guid installationId,
        Guid setupOperationId,
        InitialSetupStage stage,
        long version,
        IEnumerable<SetupStepReceipt> receipts,
        string? recoveryCode,
        InitialSetupPendingAttempt? pendingAttempt)
    {
        if (version < 0)
            throw new ArgumentOutOfRangeException(nameof(version));
        ArgumentNullException.ThrowIfNull(receipts);
        var ordered = receipts.ToArray();
        if (ordered.Any(x => x is null))
            throw new ArgumentException("Persisted receipts cannot contain null entries.", nameof(receipts));
        if (ordered.Select(x => x.Stage).Distinct().Count() != ordered.Length)
            throw new ArgumentException("Persisted lifecycle receipts must be unique by stage.", nameof(receipts));

        var rebuilt = Start(installationId, setupOperationId);
        foreach (var receipt in ordered.OrderBy(x => x.Stage))
        {
            rebuilt = rebuilt.BeginAttempt(
                rebuilt.Version, Guid.CreateVersion7(), receipt.Stage, receipt.Owner,
                receipt.PayloadFingerprint, receipt.CommittedAtUtc);
            rebuilt = rebuilt.Apply(receipt);
        }

        // Preserve the last committed business stage separately from the
        // RecoveryRequired marker. The pending attempt is still bound to the
        // next stage after that committed receipt prefix.
        var committedStage = rebuilt.Stage;
        if (stage == InitialSetupStage.RecoveryRequired)
        {
            if (string.IsNullOrWhiteSpace(recoveryCode))
                throw new ArgumentException("RecoveryRequired snapshots need a recovery code.", nameof(recoveryCode));
            rebuilt = rebuilt.RequireRecovery(recoveryCode);
        }
        else
        {
            if (recoveryCode is not null)
                throw new ArgumentException("A non-recovery snapshot cannot contain a recovery code.", nameof(recoveryCode));
            if (committedStage != stage)
                throw new InvalidDataException("Persisted lifecycle status does not match its contiguous module receipt prefix.");
        }

        if (stage == InitialSetupStage.Completed && pendingAttempt is not null)
            throw new InvalidDataException("A Completed lifecycle cannot retain a pending attempt.");
        if (pendingAttempt is not null)
        {
            if (pendingAttempt.InstallationId != installationId ||
                pendingAttempt.SetupOperationId != setupOperationId)
                throw new InvalidDataException("Persisted pending attempt belongs to another installation or operation.");

            var sameStageReceipt = ordered.SingleOrDefault(x => x.Stage == pendingAttempt.ExpectedStage);
            if (pendingAttempt.ExpectedStage != committedStage &&
                pendingAttempt.ExpectedStage != GetNextStage(committedStage))
                throw new InvalidDataException("Persisted pending attempt is not the current or next lifecycle stage.");
            if (sameStageReceipt is not null && !pendingAttempt.Matches(sameStageReceipt))
                throw new InvalidDataException("Persisted pending attempt conflicts with the committed receipt for its stage.");
            if (stage == InitialSetupStage.RecoveryRequired &&
                pendingAttempt.Status != SetupAttemptStatus.OutcomeUnknown)
                throw new InvalidDataException("A RecoveryRequired pending attempt must be OutcomeUnknown.");
        }

        // Version is an optimistic-concurrency revision, not a count of receipt
        // events: recovery may reconcile several authoritative module receipts
        // in one atomic Platform snapshot transition.
        if (version == 0 &&
            (stage != InitialSetupStage.NotStarted || ordered.Length != 0 || pendingAttempt is not null))
            throw new InvalidDataException("A non-empty lifecycle snapshot must have a positive version.");

        return new InitialSetupLifecycle(
            installationId, setupOperationId, stage, version,
            new Dictionary<InitialSetupStage, SetupStepReceipt>(rebuilt._receipts),
            recoveryCode, pendingAttempt);
    }

    private static InitialSetupStage GetNextStage(InitialSetupStage stage) => stage switch
    {
        InitialSetupStage.NotStarted => InitialSetupStage.OwnerBound,
        InitialSetupStage.OwnerBound => InitialSetupStage.OrganizationCreated,
        InitialSetupStage.OrganizationCreated => InitialSetupStage.InitialFiscalPeriodCreated,
        InitialSetupStage.InitialFiscalPeriodCreated => InitialSetupStage.Completed,
        _ => throw new InvalidOperationException("There is no next stage after the current lifecycle state.")
    };

    public bool MatchesSnapshot(InitialSetupLifecycle? other)
    {
        if (other is null ||
            InstallationId != other.InstallationId ||
            SetupOperationId != other.SetupOperationId ||
            Stage != other.Stage ||
            Version != other.Version ||
            !string.Equals(RecoveryCode, other.RecoveryCode, StringComparison.Ordinal) ||
            PendingAttempt != other.PendingAttempt ||
            _receipts.Count != other._receipts.Count)
            return false;

        return _receipts.All(pair =>
            other._receipts.TryGetValue(pair.Key, out var value) && pair.Value == value);
    }

    /// <summary>
    /// Persists the write-ahead intent before dispatching a module command.
    /// The expected version prevents a stale Wizard/coordinator from replacing
    /// another process's current attempt.
    /// </summary>
    public InitialSetupLifecycle BeginAttempt(
        long expectedVersion,
        Guid attemptId,
        InitialSetupStage expectedStage,
        SetupReceiptOwner expectedOwner,
        string payloadFingerprint,
        DateTimeOffset startedAtUtc)
    {
        if (expectedVersion != Version)
            throw new InvalidOperationException("The setup lifecycle version is stale.");
        if (Stage is InitialSetupStage.RecoveryRequired or InitialSetupStage.Completed)
            throw new InvalidOperationException("Setup cannot begin a new attempt from its current state.");

        var nextStage = Stage switch
        {
            InitialSetupStage.NotStarted => InitialSetupStage.OwnerBound,
            InitialSetupStage.OwnerBound => InitialSetupStage.OrganizationCreated,
            InitialSetupStage.OrganizationCreated => InitialSetupStage.InitialFiscalPeriodCreated,
            InitialSetupStage.InitialFiscalPeriodCreated => InitialSetupStage.Completed,
            _ => throw new InvalidOperationException("No setup attempt is available from the current state.")
        };
        if (expectedStage != nextStage)
            throw new InvalidOperationException($"Invalid setup attempt: expected {nextStage}, received {expectedStage}.");

        var candidate = new InitialSetupPendingAttempt(
            InstallationId, SetupOperationId, expectedStage, expectedOwner,
            attemptId, RunningProcessInstanceId, payloadFingerprint, startedAtUtc, SetupAttemptStatus.InProgress);
        if (PendingAttempt is not null)
        {
            if (PendingAttempt == candidate) return this;
            if (PendingAttempt.AttemptId == candidate.AttemptId &&
                PendingAttempt.ExpectedStage == candidate.ExpectedStage &&
                PendingAttempt.ExpectedOwner == candidate.ExpectedOwner &&
                PendingAttempt.PayloadFingerprint == candidate.PayloadFingerprint &&
                PendingAttempt.StartedAtUtc == candidate.StartedAtUtc)
                return this; // Preserve the original process identity on exact retries. // Exact retry preserves OutcomeUnknown; it never resets it to InProgress.
            throw new InvalidOperationException("A different setup attempt is already pending; parallel attempts are prohibited.");
        }

        return new InitialSetupLifecycle(
            InstallationId, SetupOperationId, Stage, checked(Version + 1),
            new Dictionary<InitialSetupStage, SetupStepReceipt>(_receipts), RecoveryCode, candidate);
    }

    public InitialSetupLifecycle MarkAttemptOutcomeUnknown(long expectedVersion, Guid attemptId)
    {
        if (expectedVersion != Version)
            throw new InvalidOperationException("The setup lifecycle version is stale.");
        if (PendingAttempt is null || PendingAttempt.AttemptId != attemptId)
            throw new InvalidOperationException("The pending setup attempt identity does not match.");
        if (Stage is InitialSetupStage.RecoveryRequired or InitialSetupStage.Completed)
            throw new InvalidOperationException("The current lifecycle state cannot change attempt outcome.");

        var unknown = PendingAttempt.MarkOutcomeUnknown();
        if (ReferenceEquals(unknown, PendingAttempt)) return this;
        return new InitialSetupLifecycle(
            InstallationId, SetupOperationId, Stage, checked(Version + 1),
            new Dictionary<InitialSetupStage, SetupStepReceipt>(_receipts), RecoveryCode, unknown);
    }

    /// <summary>
    /// Atomically classify a pending attempt from another process incarnation
    /// as unknown and put the whole lifecycle into fail-closed recovery.
    /// This is one durable snapshot transition and therefore advances Version once.
    /// </summary>
    public InitialSetupLifecycle MarkProcessRestartRecovery(long expectedVersion, Guid attemptId)
    {
        if (expectedVersion != Version)
            throw new InvalidOperationException("The setup lifecycle version is stale.");
        if (PendingAttempt is null || PendingAttempt.AttemptId != attemptId)
            throw new InvalidOperationException("The pending setup attempt identity does not match.");
        if (Stage is InitialSetupStage.RecoveryRequired or InitialSetupStage.Completed)
            throw new InvalidOperationException("The current lifecycle state cannot enter process-restart recovery.");

        return new InitialSetupLifecycle(
            InstallationId,
            SetupOperationId,
            InitialSetupStage.RecoveryRequired,
            checked(Version + 1),
            new Dictionary<InitialSetupStage, SetupStepReceipt>(_receipts),
            "process-incarnation-changed",
            PendingAttempt.MarkOutcomeUnknown());
    }

    private void ValidateReceiptResourceContinuity(SetupStepReceipt receipt)
    {
        var current = receipt.ResourceReferences;
        if (receipt.Stage == InitialSetupStage.OrganizationCreated)
        {
            var owner = _receipts[InitialSetupStage.OwnerBound].ResourceReferences;
            if (current.AccountId != owner.AccountId || current.OwnerAccountId != owner.AccountId)
                throw new InvalidOperationException("Organization receipt OwnerAccountId does not match the IdentityAccess AccountId.");
        }
        else if (receipt.Stage == InitialSetupStage.InitialFiscalPeriodCreated)
        {
            var organization = _receipts[InitialSetupStage.OrganizationCreated].ResourceReferences;
            if (current.OrganizationId != organization.OrganizationId)
                throw new InvalidOperationException("FiscalPeriod receipt is not bound to the committed OrganizationId.");
        }
        else if (receipt.Stage == InitialSetupStage.Completed)
        {
            var owner = _receipts[InitialSetupStage.OwnerBound].ResourceReferences;
            var organization = _receipts[InitialSetupStage.OrganizationCreated].ResourceReferences;
            var period = _receipts[InitialSetupStage.InitialFiscalPeriodCreated].ResourceReferences;
            if (current.AccountId != owner.AccountId ||
                current.OwnerAccountId != owner.AccountId ||
                current.OrganizationId != organization.OrganizationId ||
                current.OrganizationUnitId != organization.OrganizationUnitId ||
                current.BranchId != organization.BranchId ||
                current.WarehouseId != organization.WarehouseId ||
                current.AccountBranchAssignmentId != organization.AccountBranchAssignmentId ||
                current.AccountWarehouseAssignmentId != organization.AccountWarehouseAssignmentId ||
                current.FiscalPeriodId != period.FiscalPeriodId)
                throw new InvalidOperationException("Platform Completed references do not match all authoritative module receipts.");
        }
    }

    public InitialSetupLifecycle Apply(SetupStepReceipt receipt)
    {
        ArgumentNullException.ThrowIfNull(receipt);
        if (receipt.InstallationId != InstallationId || receipt.SetupOperationId != SetupOperationId)
            throw new InvalidOperationException("Receipt belongs to a different installation or setup operation.");
        if (Stage == InitialSetupStage.RecoveryRequired)
            throw new InvalidOperationException("Setup is in RecoveryRequired; reconcile the same operation before continuing.");

        if (_receipts.TryGetValue(receipt.Stage, out var existing))
        {
            if (existing != receipt)
                throw new InvalidOperationException("A setup step already has a different committed receipt; reconciliation is required.");
            if (PendingAttempt is not null && PendingAttempt.Matches(receipt))
            {
                return new InitialSetupLifecycle(
                    InstallationId, SetupOperationId, Stage, checked(Version + 1),
                    new Dictionary<InitialSetupStage, SetupStepReceipt>(_receipts), RecoveryCode, null);
            }
            return this;
        }

        if (Stage == InitialSetupStage.Completed)
            throw new InvalidOperationException("Completed setup is immutable.");
        if (PendingAttempt is null ||
            !PendingAttempt.Matches(receipt))
            throw new InvalidOperationException("A receipt can be applied only for the exact pending attempt and fingerprint.");

        var expected = Stage switch
        {
            InitialSetupStage.NotStarted => InitialSetupStage.OwnerBound,
            InitialSetupStage.OwnerBound => InitialSetupStage.OrganizationCreated,
            InitialSetupStage.OrganizationCreated => InitialSetupStage.InitialFiscalPeriodCreated,
            InitialSetupStage.InitialFiscalPeriodCreated => InitialSetupStage.Completed,
            _ => throw new InvalidOperationException("No setup transition is available from the current state.")
        };
        if (receipt.Stage != expected)
            throw new InvalidOperationException($"Invalid setup transition: expected {expected}, received {receipt.Stage}.");

        if (receipt.Stage == InitialSetupStage.Completed &&
            (!_receipts.ContainsKey(InitialSetupStage.OwnerBound) ||
             !_receipts.ContainsKey(InitialSetupStage.OrganizationCreated) ||
             !_receipts.ContainsKey(InitialSetupStage.InitialFiscalPeriodCreated)))
            throw new InvalidOperationException("Setup cannot complete without durable Owner, Organization and FiscalPeriod receipts.");

        ValidateReceiptResourceContinuity(receipt);
        var next = new Dictionary<InitialSetupStage, SetupStepReceipt>(_receipts)
        {
            [receipt.Stage] = receipt
        };
        return new InitialSetupLifecycle(
            InstallationId, SetupOperationId, receipt.Stage, checked(Version + 1), next, null, null);
    }

    /// <summary>
    /// Rebuilds the lifecycle from module-owned receipt evidence returned by
    /// authoritative module readers after an interrupted or unknown commit.
    /// The old Platform snapshot is not trusted to resolve RecoveryRequired.
    /// </summary>
    public InitialSetupLifecycle ResolveRecovery(
        IReadOnlyCollection<SetupStepReceipt> verifiedModuleReceipts)
    {
        ArgumentNullException.ThrowIfNull(verifiedModuleReceipts);
        if (Stage != InitialSetupStage.RecoveryRequired)
            throw new InvalidOperationException("Only a RecoveryRequired lifecycle can be reconciled.");

        var ordered = verifiedModuleReceipts.OrderBy(x => x.Stage).ToArray();
        if (ordered.Length > 3 ||
            ordered.Any(x => x is null ||
                             x.Owner == SetupReceiptOwner.Platform ||
                             x.Stage == InitialSetupStage.Completed) ||
            ordered.GroupBy(x => x.Stage).Any(group => group.Count() != 1))
        {
            throw new InvalidOperationException(
                "Recovery reconciliation accepts at most one verified receipt from each business-owning module and no Platform completion receipt.");
        }

        // Recovery evidence may advance the committed prefix, but it may
        // never erase or replace a receipt the lifecycle had already accepted.
        // Missing or conflicting authoritative evidence remains fail-closed.
        foreach (var previousReceipt in _receipts.Values)
        {
            var verifiedPrevious = ordered.SingleOrDefault(x => x.Stage == previousReceipt.Stage);
            if (verifiedPrevious is null || !MatchesVerifiedReceipt(previousReceipt, verifiedPrevious))
                throw new InvalidOperationException(
                    "Recovery evidence omitted or changed a previously committed module receipt; the lifecycle must remain RecoveryRequired.");
        }

        var rebuilt = Start(InstallationId, SetupOperationId);
        foreach (var receipt in ordered)
        {
            rebuilt = rebuilt.BeginAttempt(
                rebuilt.Version, Guid.CreateVersion7(), receipt.Stage, receipt.Owner,
                receipt.PayloadFingerprint, receipt.CommittedAtUtc);
            rebuilt = rebuilt.Apply(receipt);
        }

        var pending = PendingAttempt;
        if (pending is not null)
        {
            var attemptReceipt = ordered.SingleOrDefault(x => x.Stage == pending.ExpectedStage);
            if (attemptReceipt is not null)
            {
                if (!pending.Matches(attemptReceipt))
                    throw new InvalidOperationException("Authoritative receipt conflicts with the pending attempt fingerprint or owner.");
                pending = null;
            }
            else
            {
                pending = pending.MarkOutcomeUnknown();
            }
        }

        return new InitialSetupLifecycle(
            InstallationId,
            SetupOperationId,
            rebuilt.Stage,
            checked(Version + 1),
            new Dictionary<InitialSetupStage, SetupStepReceipt>(rebuilt._receipts),
            null,
            pending);
    }

    /// <summary>
    /// Compares a Platform receipt projection with the authoritative receipt from its owning module.
    /// The OwnerBound projection timestamp is local projection time; all other immutable receipt fields must match.
    /// </summary>
    public static bool MatchesVerifiedReceipt(
        SetupStepReceipt projectedReceipt,
        SetupStepReceipt authoritativeReceipt)
    {
        // O-46 writes the OwnerBound projection only after the IdentityAccess
        // Claim and Journal commit. Its CommittedAtUtc is therefore the
        // Platform projection-write time, while the authoritative reader
        // returns IdentityAccess claim_committed_at_utc. Those timestamps are
        // expected to differ; all immutable receipt identity and payload fields
        // must still match exactly. For Organization and Accounting, Platform
        // persists the authoritative module timestamp unchanged.
        var ownerProjectionTimestampIsLocal =
            projectedReceipt.Stage == InitialSetupStage.OwnerBound &&
            projectedReceipt.Owner == SetupReceiptOwner.IdentityAccess;
        var timestampMatches =
            ownerProjectionTimestampIsLocal ||
            projectedReceipt.CommittedAtUtc == authoritativeReceipt.CommittedAtUtc;

        return timestampMatches &&
            projectedReceipt.InstallationId == authoritativeReceipt.InstallationId &&
            projectedReceipt.SetupOperationId == authoritativeReceipt.SetupOperationId &&
            projectedReceipt.Stage == authoritativeReceipt.Stage &&
            projectedReceipt.Owner == authoritativeReceipt.Owner &&
            projectedReceipt.ModuleReceiptId == authoritativeReceipt.ModuleReceiptId &&
            StringComparer.Ordinal.Equals(
                projectedReceipt.PayloadFingerprint, authoritativeReceipt.PayloadFingerprint) &&
            projectedReceipt.ResourceReferences == authoritativeReceipt.ResourceReferences;
    }

    public InitialSetupLifecycle RequireRecovery(string recoveryCode)
    {
        if (Stage == InitialSetupStage.Completed)
            throw new InvalidOperationException("Completed setup cannot be moved back to recovery.");
        if (string.IsNullOrWhiteSpace(recoveryCode))
            throw new ArgumentException("A stable non-secret recovery code is required.", nameof(recoveryCode));
        var normalizedRecoveryCode = recoveryCode.Trim();
        if (normalizedRecoveryCode.Length > 64 || normalizedRecoveryCode.Any(char.IsControl))
            throw new ArgumentException("The non-secret recovery code must be at most 64 characters and contain no control characters.", nameof(recoveryCode));
        if (Stage == InitialSetupStage.RecoveryRequired)
        {
            if (string.Equals(RecoveryCode, normalizedRecoveryCode, StringComparison.Ordinal)) return this;
            throw new InvalidOperationException("RecoveryRequired is already recorded with a different recovery code.");
        }

        return new InitialSetupLifecycle(
            InstallationId, SetupOperationId, InitialSetupStage.RecoveryRequired,
            checked(Version + 1), new Dictionary<InitialSetupStage, SetupStepReceipt>(_receipts),
            normalizedRecoveryCode, PendingAttempt?.MarkOutcomeUnknown());
    }
}

/// <summary>
/// Durable store contract. Implementations must append receipts atomically,
/// reject conflicting receipt content and enforce expected-version concurrency.
/// No database schema or production migration is implied by this port.
/// </summary>
public interface IInitialSetupLifecycleStore
{
    ValueTask<InitialSetupLifecycle?> LoadAsync(
        Guid installationId,
        Guid setupOperationId,
        CancellationToken cancellationToken);

    ValueTask<bool> TryBeginAttemptAsync(
        InitialSetupLifecycle expected,
        Guid attemptId,
        InitialSetupStage expectedStage,
        SetupReceiptOwner expectedOwner,
        string payloadFingerprint,
        DateTimeOffset startedAtUtc,
        CancellationToken cancellationToken);

    ValueTask<bool> TryMarkAttemptOutcomeUnknownAsync(
        InitialSetupLifecycle expected,
        Guid attemptId,
        CancellationToken cancellationToken);

    ValueTask<bool> TryAppendAsync(
        InitialSetupLifecycle expected,
        SetupStepReceipt receipt,
        CancellationToken cancellationToken);

    ValueTask<bool> TryRequireRecoveryAsync(
        InitialSetupLifecycle expected,
        string recoveryCode,
        CancellationToken cancellationToken);

    /// <summary>
    /// Reconciles a RecoveryRequired snapshot from receipts queried directly
    /// from the owning modules. Callers must never source these receipts from
    /// UI state or from the Platform ledger being reconciled.
    /// </summary>
    ValueTask<bool> TryResolveRecoveryAsync(
        InitialSetupLifecycle expected,
        IReadOnlyCollection<SetupStepReceipt> verifiedModuleReceipts,
        CancellationToken cancellationToken);
}
