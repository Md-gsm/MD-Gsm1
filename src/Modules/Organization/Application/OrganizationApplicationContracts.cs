using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.Organization.Domain;

namespace MDGsm.Organization.Application;

/// <summary>
/// Stable request metadata for Organization commands. This is a contract only;
/// policy normalization, history, approvals, concurrency and idempotency behavior
/// are implemented in their separately sequenced Stage 2 steps.
/// </summary>
public sealed record OrganizationRequestContext
{
    private OrganizationRequestContext(
        AccountReference actor,
        Guid correlationId,
        DateTimeOffset requestedAtUtc,
        long? expectedVersion,
        string? idempotencyKey)
    {
        if (actor == default) throw new ArgumentException("A valid actor Account reference is required.", nameof(actor));
        if (correlationId == Guid.Empty) throw new ArgumentException("CorrelationId cannot be empty.", nameof(correlationId));
        if (requestedAtUtc.Offset != TimeSpan.Zero) throw new ArgumentException("Request time must be UTC.", nameof(requestedAtUtc));
        if (expectedVersion is < 0) throw new ArgumentOutOfRangeException(nameof(expectedVersion));
        if (idempotencyKey is not null && string.IsNullOrWhiteSpace(idempotencyKey))
            throw new ArgumentException("Idempotency key must be null or non-empty.", nameof(idempotencyKey));
        Actor = actor;
        CorrelationId = correlationId;
        RequestedAtUtc = requestedAtUtc;
        ExpectedVersion = expectedVersion;
        IdempotencyKey = idempotencyKey;
    }

    public AccountReference Actor { get; }
    public Guid CorrelationId { get; }
    public DateTimeOffset RequestedAtUtc { get; }
    public long? ExpectedVersion { get; }
    public string? IdempotencyKey { get; }

    public static OrganizationRequestContext Create(
        AccountReference actor,
        Guid correlationId,
        DateTimeOffset requestedAtUtc,
        long? expectedVersion = null,
        string? idempotencyKey = null) =>
        new(actor, correlationId, requestedAtUtc, expectedVersion, idempotencyKey);
}

public sealed record OrganizationCommand<TCommand>
{
    public OrganizationCommand(OrganizationRequestContext context, TCommand payload)
    {
        Context = context ?? throw new ArgumentNullException(nameof(context));
        ArgumentNullException.ThrowIfNull(payload);
        Payload = payload;
    }
    public OrganizationRequestContext Context { get; }
    public TCommand Payload { get; }
}

public enum OrganizationOperationStatus
{
    Succeeded = 1,
    NotFound = 2,
    Forbidden = 3,
    Conflict = 4,
    ValidationFailed = 5,
    ApprovalRequired = 6,
    LegalHoldBlocked = 7,
    RetentionBlocked = 8,
    IdempotencyConflict = 9
}

public sealed record OrganizationOperationResult<T>(
    OrganizationOperationStatus Status,
    T? Value,
    string? ErrorCode = null)
{
    public bool IsSuccess => Status == OrganizationOperationStatus.Succeeded;
    public static OrganizationOperationResult<T> Success(T value) =>
        new(OrganizationOperationStatus.Succeeded, value);
    public static OrganizationOperationResult<T> Failure(OrganizationOperationStatus status, string errorCode) =>
        status == OrganizationOperationStatus.Succeeded
            ? throw new ArgumentException("Failure status cannot be Succeeded.", nameof(status))
            : new(status, default, string.IsNullOrWhiteSpace(errorCode) ? throw new ArgumentException("Error code is required.", nameof(errorCode)) : errorCode);
}

public sealed record OrganizationAuthorizationDecision(bool IsAllowed, string? DenialCode)
{
    public static OrganizationAuthorizationDecision Allow() => new(true, null);
    public static OrganizationAuthorizationDecision Deny(string code) =>
        new(false, string.IsNullOrWhiteSpace(code) ? throw new ArgumentException("Denial code is required.", nameof(code)) : code);
}

/// <summary>Authorization must fail closed; callers must supply an already-canonical exact permission key.</summary>
public interface IOrganizationAuthorizationService
{
    ValueTask<OrganizationAuthorizationDecision> AuthorizeAsync(
        OrganizationRequestContext context,
        OrganizationPermissionCode permissionCode,
        OrganizationResourceReference? resource,
        CancellationToken cancellationToken);
}

/// <summary>Transaction boundary. Implementations must not expose a production transaction before its gate.</summary>
public interface IOrganizationUnitOfWork
{
    ValueTask<IOrganizationTransaction> BeginAsync(CancellationToken cancellationToken);
}

public interface IOrganizationTransaction : IAsyncDisposable
{
    ValueTask CommitAsync(CancellationToken cancellationToken);
    ValueTask RollbackAsync(CancellationToken cancellationToken);
}

/// <summary>Repository ports own Organization aggregates only; foreign records are opaque references.</summary>
public interface IOrganizationRepository
{
    ValueTask<MDGsm.Organization.Domain.Organization?> GetAsync(OrganizationId id, CancellationToken cancellationToken);
    ValueTask AddAsync(MDGsm.Organization.Domain.Organization aggregate, CancellationToken cancellationToken);
    ValueTask UpdateAsync(MDGsm.Organization.Domain.Organization aggregate, CancellationToken cancellationToken);
}

public interface IOrganizationUnitRepository
{
    ValueTask<OrganizationUnit?> GetAsync(OrganizationUnitId id, CancellationToken cancellationToken);
    ValueTask<IReadOnlyList<OrganizationUnitId>> GetAncestorChainAsync(OrganizationUnitId? parentId, CancellationToken cancellationToken);
    ValueTask AddAsync(OrganizationUnit aggregate, CancellationToken cancellationToken);
    ValueTask UpdateAsync(OrganizationUnit aggregate, CancellationToken cancellationToken);
}

public interface IEmployeeRepository
{
    ValueTask<Employee?> GetAsync(EmployeeId id, CancellationToken cancellationToken);
    ValueTask AddAsync(Employee aggregate, CancellationToken cancellationToken);
    ValueTask UpdateAsync(Employee aggregate, CancellationToken cancellationToken);
}

public interface IEmploymentRepository
{
    ValueTask<Employment?> GetAsync(EmploymentId id, CancellationToken cancellationToken);
    ValueTask<IReadOnlyList<Employment>> GetByEmployeeAsync(EmployeeId employeeId, CancellationToken cancellationToken);
    ValueTask AddAsync(Employment aggregate, CancellationToken cancellationToken);
    ValueTask UpdateAsync(Employment aggregate, CancellationToken cancellationToken);
}

public interface IBranchRepository
{
    ValueTask<Branch?> GetAsync(BranchId id, CancellationToken cancellationToken);
    ValueTask<IReadOnlyList<Branch>> GetByIdsAsync(IReadOnlyCollection<BranchId> ids, CancellationToken cancellationToken);
    ValueTask AddAsync(Branch aggregate, CancellationToken cancellationToken);
    ValueTask UpdateAsync(Branch aggregate, CancellationToken cancellationToken);
}

public interface IWarehouseRepository
{
    ValueTask<Warehouse?> GetAsync(WarehouseId id, CancellationToken cancellationToken);
    ValueTask<IReadOnlyList<Warehouse>> GetByBranchAsync(BranchId branchId, CancellationToken cancellationToken);
    ValueTask AddAsync(Warehouse aggregate, CancellationToken cancellationToken);
    ValueTask UpdateAsync(Warehouse aggregate, CancellationToken cancellationToken);
}

public interface IStorageLocationRepository
{
    ValueTask<StorageLocation?> GetAsync(StorageLocationId id, CancellationToken cancellationToken);
    ValueTask AddAsync(StorageLocation aggregate, CancellationToken cancellationToken);
    ValueTask UpdateAsync(StorageLocation aggregate, CancellationToken cancellationToken);
}

public interface IAccountBranchAssignmentRepository
{
    ValueTask<AccountBranchAssignment?> GetAsync(AccountBranchAssignmentId id, CancellationToken cancellationToken);
    ValueTask<IReadOnlyList<AccountBranchAssignment>> GetActiveByAccountAsync(AccountReference account, CancellationToken cancellationToken);
    ValueTask AddAsync(AccountBranchAssignment assignment, CancellationToken cancellationToken);
    ValueTask UpdateAsync(AccountBranchAssignment assignment, CancellationToken cancellationToken);
}

public interface IAccountWarehouseAssignmentRepository
{
    ValueTask<AccountWarehouseAssignment?> GetAsync(AccountWarehouseAssignmentId id, CancellationToken cancellationToken);
    ValueTask<IReadOnlyList<AccountWarehouseAssignment>> GetActiveByAccountAsync(AccountReference account, CancellationToken cancellationToken);
    ValueTask AddAsync(AccountWarehouseAssignment assignment, CancellationToken cancellationToken);
    ValueTask UpdateAsync(AccountWarehouseAssignment assignment, CancellationToken cancellationToken);
}

/// <summary>Commands are deliberately data-only. Handlers enforce policy and coordinate transactionally.</summary>
public interface IOrganizationCommandHandler<TCommand>
{
    ValueTask<OrganizationOperationResult<Guid>> HandleAsync(
        OrganizationCommand<TCommand> command,
        CancellationToken cancellationToken);
}

public interface IOrganizationQueryService
{
    ValueTask<MDGsm.Organization.Domain.Organization?> GetOrganizationAsync(OrganizationId id, CancellationToken cancellationToken);
    ValueTask<OrganizationUnit?> GetOrganizationUnitAsync(OrganizationUnitId id, CancellationToken cancellationToken);
    ValueTask<Employee?> GetEmployeeAsync(EmployeeId id, CancellationToken cancellationToken);
    ValueTask<IReadOnlyList<Employment>> GetEmploymentHistoryAsync(EmployeeId employeeId, CancellationToken cancellationToken);
    ValueTask<Branch?> GetBranchAsync(BranchId id, CancellationToken cancellationToken);
    ValueTask<Warehouse?> GetWarehouseAsync(WarehouseId id, CancellationToken cancellationToken);
    ValueTask<StorageLocation?> GetStorageLocationAsync(StorageLocationId id, CancellationToken cancellationToken);
}

/// <summary>
/// Append-only Organization domain history. The supplied transaction must be the same
/// local transaction as the aggregate state change and audit-intent/outbox insert.
/// Implementations expose no update or delete operation.
/// </summary>
public interface IOrganizationHistoryWriter
{
    ValueTask AppendAsync(
        OrganizationHistoryRecord record,
        IOrganizationTransaction transaction,
        CancellationToken cancellationToken);
}

/// <summary>Read-only history query; results are ordered by aggregate version and event ID.</summary>
public interface IOrganizationHistoryReader
{
    ValueTask<IReadOnlyList<OrganizationHistoryRecord>> ReadByResourceAsync(
        OrganizationResourceReference resource,
        long? beforeAggregateVersion,
        int pageSize,
        CancellationToken cancellationToken);
}

/// <summary>Typed Legal Hold decisions are evaluated fail-closed; implementation follows the approved Hold scope and authority.</summary>
public interface IOrganizationLegalHoldPolicy
{
    /// <summary>Reads the resource's Hold state inside the same transaction used by the protected operation.</summary>
    ValueTask<OrganizationLegalHoldEvaluation> EvaluateAsync(
        OrganizationResourceReference resource,
        IOrganizationTransaction transaction,
        CancellationToken cancellationToken);
}

/// <summary>
/// Reads Organization-owned classification and trigger evidence for an exact resource
/// inside the caller's transaction. Null means no approved evidence is stored; it never
/// means that a record is disposable.
/// </summary>
public interface IOrganizationRetentionEvidenceReader
{
    ValueTask<OrganizationRetentionEvidence?> ReadAsync(
        OrganizationResourceReference resource,
        IOrganizationTransaction transaction,
        CancellationToken cancellationToken);
}

public interface IOrganizationRetentionPolicy
{
    /// <summary>
    /// Loads owner-controlled retention evidence and Legal Hold state from their owning
    /// sources in the same caller transaction, then evaluates the Domain policy.
    /// </summary>
    ValueTask<OrganizationRetentionEvaluation> EvaluateAsync(
        OrganizationResourceReference resource,
        DateTimeOffset evaluatedAtUtc,
        IOrganizationTransaction transaction,
        CancellationToken cancellationToken);
}



/// <summary>
/// Resource-scoped idempotency receipts shared by atomic Organization operations.
/// Implementations must read and write through the exact caller-owned transaction.
/// </summary>
public interface IOrganizationResourceIdempotencyStore
{
    ValueTask<OrganizationLegalHoldIdempotencyRecord?> FindAsync(
        OrganizationResourceReference resource,
        string idempotencyKey,
        IOrganizationTransaction transaction,
        CancellationToken cancellationToken);

    ValueTask RecordAsync(
        OrganizationResourceReference resource,
        string idempotencyKey,
        string fingerprint,
        Guid resultId,
        IOrganizationTransaction transaction,
        CancellationToken cancellationToken);
}

public interface IOrganizationApprovalPolicy
{
    ValueTask<bool> IsApprovalRequiredAsync(
        OrganizationRequestContext context,
        string operationCode,
        OrganizationResourceReference resource,
        CancellationToken cancellationToken);
}

public sealed record CreateOrganizationUnitCommand(Guid Id, Guid? ParentId, string Code, string Name, string StatusCode);
public sealed record RenameOrganizationUnitCommand(Guid Id, string Name);
public sealed record SetOrganizationUnitParentCommand(Guid Id, Guid? ParentId);
/// <summary>PartyId is carried only as an opaque Organization Domain PartyReference; Organization never owns Party data.</summary>
public sealed record CreateEmployeeCommand(Guid Id, Guid PublicId, PartyReference? PartyReference, string EmployeeNumber, string StatusCode, DateOnly HireDate);
public sealed record UpdateEmployeeStatusCommand(Guid Id, string StatusCode);
public sealed record StartEmploymentCommand(Guid Id, Guid EmployeeId, string TypeCode, DateOnly StartDate, Guid? DepartmentId, Guid? PositionId, string StatusCode);
public sealed record EndEmploymentCommand(Guid Id, DateOnly EndDate);
public sealed record CreateBranchCommand(Guid Id, string Code, string Name);
public sealed record RenameBranchCommand(Guid Id, string Name);
public sealed record DeactivateBranchCommand(Guid Id);
public sealed record ReactivateBranchCommand(Guid Id);
public sealed record ArchiveBranchCommand(Guid Id);
public sealed record CreateWarehouseCommand(Guid Id, string Code, string Name, Guid BranchId);
public sealed record RenameWarehouseCommand(Guid Id, string Name);
public sealed record ReassignWarehouseBranchCommand(Guid Id, Guid DestinationBranchId);
public sealed record DeactivateWarehouseCommand(Guid Id);
public sealed record ReactivateWarehouseCommand(Guid Id);
public sealed record ArchiveWarehouseCommand(Guid Id);
public sealed record CreateStorageLocationCommand(Guid Id, Guid WarehouseId, string Code, string Name, StorageLocationKind Kind, Guid? ParentId);
public sealed record GrantAccountBranchAssignmentCommand(Guid Id, Guid AccountId, Guid BranchId);
public sealed record RevokeAccountBranchAssignmentCommand(Guid Id);
public sealed record GrantAccountWarehouseAssignmentCommand(Guid Id, Guid AccountId, Guid WarehouseId);
public sealed record RevokeAccountWarehouseAssignmentCommand(Guid Id);
