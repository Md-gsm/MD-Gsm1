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
        DateTimeOffset committedAtUtc)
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
        CommittedAtUtc = committedAtUtc;
    }

    public Guid InstallationId { get; }
    public Guid SetupOperationId { get; }
    public InitialSetupStage Stage { get; }
    public SetupReceiptOwner Owner { get; }
    public Guid ModuleReceiptId { get; }
    public string PayloadFingerprint { get; }
    public DateTimeOffset CommittedAtUtc { get; }
}

/// <summary>
/// Pure first-run lifecycle transition model. Persistence is deliberately a
/// separate Platform adapter: callers must append receipts durably and use
/// optimistic concurrency before exposing the next Wizard step.
/// </summary>
public sealed class InitialSetupLifecycle
{
    private readonly IReadOnlyDictionary<InitialSetupStage, SetupStepReceipt> _receipts;

    private InitialSetupLifecycle(
        Guid installationId,
        Guid setupOperationId,
        InitialSetupStage stage,
        long version,
        IReadOnlyDictionary<InitialSetupStage, SetupStepReceipt> receipts,
        string? recoveryCode)
    {
        InstallationId = installationId;
        SetupOperationId = setupOperationId;
        Stage = stage;
        Version = version;
        _receipts = receipts;
        RecoveryCode = recoveryCode;
    }

    public Guid InstallationId { get; }
    public Guid SetupOperationId { get; }
    public InitialSetupStage Stage { get; }
    public long Version { get; }
    public string? RecoveryCode { get; }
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

    public InitialSetupLifecycle Apply(SetupStepReceipt receipt)
    {
        ArgumentNullException.ThrowIfNull(receipt);
        if (receipt.InstallationId != InstallationId || receipt.SetupOperationId != SetupOperationId)
            throw new InvalidOperationException("Receipt belongs to a different installation or setup operation.");

        if (_receipts.TryGetValue(receipt.Stage, out var existing))
        {
            if (existing == receipt) return this;
            throw new InvalidOperationException("A setup step already has a different committed receipt; reconciliation is required.");
        }

        if (Stage == InitialSetupStage.RecoveryRequired)
            throw new InvalidOperationException("Setup is in RecoveryRequired; reconcile the same operation before continuing.");
        if (Stage == InitialSetupStage.Completed)
            throw new InvalidOperationException("Completed setup is immutable.");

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

        var next = new Dictionary<InitialSetupStage, SetupStepReceipt>(_receipts)
        {
            [receipt.Stage] = receipt
        };
        return new InitialSetupLifecycle(
            InstallationId, SetupOperationId, receipt.Stage, checked(Version + 1), next, null);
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

        var rebuilt = Start(InstallationId, SetupOperationId);
        foreach (var receipt in ordered)
            rebuilt = rebuilt.Apply(receipt);

        return new InitialSetupLifecycle(
            InstallationId,
            SetupOperationId,
            rebuilt.Stage,
            checked(Version + 1),
            new Dictionary<InitialSetupStage, SetupStepReceipt>(rebuilt._receipts),
            null);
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
            normalizedRecoveryCode);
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
