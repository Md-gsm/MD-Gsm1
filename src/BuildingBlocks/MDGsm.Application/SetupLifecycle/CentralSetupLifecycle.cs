using MDGsm.Application.SetupLifecycle;

namespace MDGsm.Application.SetupLifecycle;

public static class SetupLifecycleStatus
{
    public const string NotStarted = "NotStarted";
    public const string OwnerBound = "OwnerBound";
    public const string OrganizationCreated = "OrganizationCreated";
    public const string InitialFiscalPeriodCreated = "InitialFiscalPeriodCreated";
    public const string Completed = "Completed";
    public const string RecoveryRequired = "RecoveryRequired";

    public static bool IsKnown(string value) =>
        value is NotStarted or OwnerBound or OrganizationCreated or
            InitialFiscalPeriodCreated or Completed or RecoveryRequired;
}

public static class SetupLifecycleStage
{
    public const string OwnerBound = "OwnerBound";
    public const string OrganizationCreated = "OrganizationCreated";
    public const string InitialFiscalPeriodCreated = "InitialFiscalPeriodCreated";

    public static bool IsKnown(string value) =>
        value is OwnerBound or OrganizationCreated or InitialFiscalPeriodCreated;
}

/// <summary>
/// A durable receipt emitted after the owning module commits its own database
/// transaction. Platform records the receipt; it does not create business data.
/// </summary>
public sealed record SetupLifecycleReceipt(
    string Stage,
    string Status,
    Guid InstallationId,
    Guid SetupOperationId,
    Guid ReceiptId,
    Guid SubjectId,
    DateTimeOffset CreatedAtUtc);

/// <summary>
/// JSON shape shared with the Windows installer-owned setup-state.json file.
/// Keep PascalCase property names and the documented status strings stable.
/// </summary>
public sealed record SetupLifecycleSnapshot(
    int SchemaVersion,
    Guid InstallationId,
    Guid? SetupOperationId,
    string Status,
    Dictionary<string, SetupLifecycleReceipt> Receipts,
    string? RecoveryReason,
    DateTimeOffset CreatedAtUtc,
    DateTimeOffset UpdatedAtUtc,
    DateTimeOffset? CompletedAtUtc);

public sealed record RecordSetupLifecycleReceipt(
    string Stage,
    Guid InstallationId,
    Guid SetupOperationId,
    Guid ReceiptId,
    Guid SubjectId);

public enum SetupLifecycleCommandCode
{
    Applied = 1,
    AlreadyApplied = 2,
    InvalidRequest = 3,
    InvalidTransition = 4,
    IdentityMismatch = 5,
    ConflictingReplay = 6,
    RecoveryRequired = 7,
    InvalidState = 8,
    ConcurrencyConflict = 9
}

public sealed record SetupLifecycleCommandResult(
    SetupLifecycleCommandCode Code,
    SetupLifecycleSnapshot? Snapshot)
{
    public bool Succeeded =>
        Code is SetupLifecycleCommandCode.Applied or SetupLifecycleCommandCode.AlreadyApplied;
}

public sealed record SetupLifecycleReadResult(
    string Revision,
    SetupLifecycleSnapshot Snapshot);

public interface ICentralSetupLifecycleStore
{
    Task<SetupLifecycleReadResult> ReadAsync(CancellationToken cancellationToken);

    /// <summary>
    /// Atomically writes a new snapshot only when the persisted file still has
    /// the revision returned from ReadAsync.
    /// </summary>
    Task<bool> TryWriteAsync(
        string expectedRevision,
        SetupLifecycleSnapshot next,
        CancellationToken cancellationToken);
}

public interface ICentralSetupLifecycleCoordinator
{
    Task<SetupLifecycleSnapshot> GetStatusAsync(CancellationToken cancellationToken);

    Task<SetupLifecycleCommandResult> RecordReceiptAsync(
        RecordSetupLifecycleReceipt request,
        CancellationToken cancellationToken);

    Task<SetupLifecycleCommandResult> MarkCompletedAsync(
        Guid installationId,
        Guid setupOperationId,
        CancellationToken cancellationToken);
}

/// <summary>
/// Serializes first-run module completions without owning Account, Organization
/// or FiscalPeriod. Each module calls RecordReceiptAsync after its own commit.
/// </summary>
public sealed class CentralSetupLifecycleCoordinator : ICentralSetupLifecycleCoordinator
{
    private const int MaximumConcurrencyRetries = 5;
    private readonly ICentralSetupLifecycleStore _store;
    private readonly TimeProvider _timeProvider;

    public CentralSetupLifecycleCoordinator(
        ICentralSetupLifecycleStore store,
        TimeProvider timeProvider)
    {
        _store = store ?? throw new ArgumentNullException(nameof(store));
        _timeProvider = timeProvider ?? throw new ArgumentNullException(nameof(timeProvider));
    }

    public async Task<SetupLifecycleSnapshot> GetStatusAsync(CancellationToken cancellationToken)
    {
        var current = await _store.ReadAsync(cancellationToken);
        if (!IsStructurallyValid(current.Snapshot))
            throw new InvalidDataException("The persisted Central Setup lifecycle state is invalid.");
        return current.Snapshot;
    }

    public async Task<SetupLifecycleCommandResult> RecordReceiptAsync(
        RecordSetupLifecycleReceipt request,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(request);
        if (!SetupLifecycleStage.IsKnown(request.Stage) ||
            !IsUuidV7(request.InstallationId) ||
            !IsUuidV7(request.SetupOperationId) ||
            request.ReceiptId == Guid.Empty ||
            request.SubjectId == Guid.Empty)
        {
            return Result(SetupLifecycleCommandCode.InvalidRequest);
        }

        for (var attempt = 0; attempt < MaximumConcurrencyRetries; attempt++)
        {
            cancellationToken.ThrowIfCancellationRequested();
            var read = await _store.ReadAsync(cancellationToken);
            var current = read.Snapshot;

            if (!IsStructurallyValid(current))
                return Result(SetupLifecycleCommandCode.InvalidState, current);
            if (current.Status == SetupLifecycleStatus.RecoveryRequired)
                return Result(SetupLifecycleCommandCode.RecoveryRequired, current);
            if (current.InstallationId != request.InstallationId ||
                current.SetupOperationId != request.SetupOperationId)
                return Result(SetupLifecycleCommandCode.IdentityMismatch, current);

            if (current.Receipts.TryGetValue(request.Stage, out var previous))
            {
                var sameReceipt = previous.Status == "Committed" &&
                    previous.InstallationId == request.InstallationId &&
                    previous.SetupOperationId == request.SetupOperationId &&
                    previous.ReceiptId == request.ReceiptId &&
                    previous.SubjectId == request.SubjectId;
                return sameReceipt
                    ? Result(SetupLifecycleCommandCode.AlreadyApplied, current)
                    : Result(SetupLifecycleCommandCode.ConflictingReplay, current);
            }

            var nextStatus = GetNextStatus(current.Status, request.Stage);
            if (nextStatus is null)
                return Result(SetupLifecycleCommandCode.InvalidTransition, current);

            var committedAt = _timeProvider.GetUtcNow().ToUniversalTime();
            var receipt = new SetupLifecycleReceipt(
                request.Stage,
                "Committed",
                request.InstallationId,
                request.SetupOperationId,
                request.ReceiptId,
                request.SubjectId,
                committedAt);
            var receipts = new Dictionary<string, SetupLifecycleReceipt>(
                current.Receipts, StringComparer.Ordinal)
            {
                [request.Stage] = receipt
            };
            var next = current with
            {
                Status = nextStatus,
                Receipts = receipts,
                UpdatedAtUtc = committedAt,
                CompletedAtUtc = null
            };

            if (await _store.TryWriteAsync(read.Revision, next, cancellationToken))
                return Result(SetupLifecycleCommandCode.Applied, next);
        }

        return Result(SetupLifecycleCommandCode.ConcurrencyConflict);
    }

    public async Task<SetupLifecycleCommandResult> MarkCompletedAsync(
        Guid installationId,
        Guid setupOperationId,
        CancellationToken cancellationToken)
    {
        if (!IsUuidV7(installationId) || !IsUuidV7(setupOperationId))
            return Result(SetupLifecycleCommandCode.InvalidRequest);

        for (var attempt = 0; attempt < MaximumConcurrencyRetries; attempt++)
        {
            cancellationToken.ThrowIfCancellationRequested();
            var read = await _store.ReadAsync(cancellationToken);
            var current = read.Snapshot;

            if (!IsStructurallyValid(current))
                return Result(SetupLifecycleCommandCode.InvalidState, current);
            if (current.Status == SetupLifecycleStatus.RecoveryRequired)
                return Result(SetupLifecycleCommandCode.RecoveryRequired, current);
            if (current.InstallationId != installationId ||
                current.SetupOperationId != setupOperationId)
                return Result(SetupLifecycleCommandCode.IdentityMismatch, current);
            if (current.Status == SetupLifecycleStatus.Completed)
                return Result(SetupLifecycleCommandCode.AlreadyApplied, current);
            if (current.Status != SetupLifecycleStatus.InitialFiscalPeriodCreated ||
                !HasAllCommittedReceipts(current))
                return Result(SetupLifecycleCommandCode.InvalidTransition, current);

            var completedAt = _timeProvider.GetUtcNow().ToUniversalTime();
            var next = current with
            {
                Status = SetupLifecycleStatus.Completed,
                UpdatedAtUtc = completedAt,
                CompletedAtUtc = completedAt
            };
            if (await _store.TryWriteAsync(read.Revision, next, cancellationToken))
                return Result(SetupLifecycleCommandCode.Applied, next);
        }

        return Result(SetupLifecycleCommandCode.ConcurrencyConflict);
    }

    private static string? GetNextStatus(string currentStatus, string stage) =>
        (currentStatus, stage) switch
        {
            (SetupLifecycleStatus.NotStarted, SetupLifecycleStage.OwnerBound) =>
                SetupLifecycleStatus.OwnerBound,
            (SetupLifecycleStatus.OwnerBound, SetupLifecycleStage.OrganizationCreated) =>
                SetupLifecycleStatus.OrganizationCreated,
            (SetupLifecycleStatus.OrganizationCreated, SetupLifecycleStage.InitialFiscalPeriodCreated) =>
                SetupLifecycleStatus.InitialFiscalPeriodCreated,
            _ => null
        };

    private static bool HasAllCommittedReceipts(SetupLifecycleSnapshot snapshot) =>
        snapshot.Receipts.Count == 3 &&
        snapshot.Receipts.ContainsKey(SetupLifecycleStage.OwnerBound) &&
        snapshot.Receipts.ContainsKey(SetupLifecycleStage.OrganizationCreated) &&
        snapshot.Receipts.ContainsKey(SetupLifecycleStage.InitialFiscalPeriodCreated);

    private static bool IsStructurallyValid(SetupLifecycleSnapshot snapshot)
    {
        if (snapshot.SchemaVersion != 1 ||
            !IsUuidV7(snapshot.InstallationId) ||
            !SetupLifecycleStatus.IsKnown(snapshot.Status) ||
            snapshot.Receipts is null)
            return false;

        if (snapshot.Status == SetupLifecycleStatus.RecoveryRequired)
            return snapshot.SetupOperationId is null;

        if (snapshot.SetupOperationId is not Guid operationId || !IsUuidV7(operationId))
            return false;

        var requiredStages = snapshot.Status switch
        {
            SetupLifecycleStatus.NotStarted => Array.Empty<string>(),
            SetupLifecycleStatus.OwnerBound => [SetupLifecycleStage.OwnerBound],
            SetupLifecycleStatus.OrganizationCreated =>
                [SetupLifecycleStage.OwnerBound, SetupLifecycleStage.OrganizationCreated],
            SetupLifecycleStatus.InitialFiscalPeriodCreated or SetupLifecycleStatus.Completed =>
                [SetupLifecycleStage.OwnerBound, SetupLifecycleStage.OrganizationCreated,
                    SetupLifecycleStage.InitialFiscalPeriodCreated],
            _ => null
        };
        if (requiredStages is null || snapshot.Receipts.Count != requiredStages.Length)
            return false;

        var receiptIds = new HashSet<Guid>();
        foreach (var stage in requiredStages)
        {
            if (!snapshot.Receipts.TryGetValue(stage, out var receipt) ||
                receipt.Stage != stage ||
                receipt.Status != "Committed" ||
                receipt.InstallationId != snapshot.InstallationId ||
                receipt.SetupOperationId != operationId ||
                receipt.ReceiptId == Guid.Empty ||
                receipt.SubjectId == Guid.Empty ||
                !receiptIds.Add(receipt.ReceiptId))
                return false;
        }

        return snapshot.Status == SetupLifecycleStatus.Completed
            ? snapshot.CompletedAtUtc is not null
            : snapshot.CompletedAtUtc is null;
    }

    private static bool IsUuidV7(Guid value)
    {
        if (value == Guid.Empty)
            return false;
        var compact = value.ToString("N");
        return compact[12] == '7' && compact[16] is '8' or '9' or 'a' or 'b';
    }

    private static SetupLifecycleCommandResult Result(
        SetupLifecycleCommandCode code,
        SetupLifecycleSnapshot? snapshot = null) => new(code, snapshot);
}
