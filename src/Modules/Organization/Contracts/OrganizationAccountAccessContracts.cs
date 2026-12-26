using System;
using System.Collections.Generic;
using System.Linq;
using System.Data.Common;
using System.Threading;
using System.Threading.Tasks;

namespace MDGsm.Organization.Contracts;

public enum OrganizationAccountAssignmentKind
{
    Branch = 1,
    Warehouse = 2
}

public sealed record OrganizationAccountAccessAssignment(
    OrganizationAccountAssignmentKind Kind,
    Guid AssignmentId,
    Guid ResourceId,
    string ResourceCode,
    string ResourceName,
    string AssignmentState,
    long RowVersion,
    DateTimeOffset AssignedAtUtc,
    Guid AssignedByAccountId,
    string AssignmentReason,
    DateTimeOffset? RevokedAtUtc,
    Guid? RevokedByAccountId,
    string? RevocationReason,
    bool ResourceIsActive,
    Guid? BranchId,
    bool BranchIsActive)
{
    public bool IsUsable =>
        StringComparer.Ordinal.Equals(AssignmentState, "ACTIVE")
        && ResourceIsActive
        && (Kind != OrganizationAccountAssignmentKind.Warehouse || BranchIsActive);
}

public sealed record OrganizationAccountAccessSnapshot(
    Guid AccountId,
    Guid OrganizationId,
    Guid? DefaultBranchId,
    string? DefaultBranchCode,
    string? DefaultBranchName,
    bool DefaultBranchIsActive,
    Guid? DefaultWarehouseId,
    string? DefaultWarehouseCode,
    string? DefaultWarehouseName,
    Guid? DefaultWarehouseBranchId,
    bool DefaultWarehouseIsActive,
    IReadOnlyList<OrganizationAccountAccessAssignment> BranchAssignments,
    IReadOnlyList<OrganizationAccountAccessAssignment> WarehouseAssignments)
{
    public bool HasBranchAccess => BranchAssignments.Any(x => x.IsUsable);
    public bool HasWarehouseAccess => WarehouseAssignments.Any(x => x.IsUsable);
}

/// <summary>
/// Host-facing Organization account-scope administration contract. Every write and its
/// immutable History and Audit Outbox intents must use the exact caller-owned PostgreSQL
/// connection and transaction. Account identifiers are opaque IdentityAccess references;
/// no IdentityAccess table is exposed through this contract.
/// </summary>
public interface IOrganizationAccountAccessAdministration
{
    Task<OrganizationAccountAccessSnapshot> ReadAsync(
        Guid accountId,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken);

    /// <summary>
    /// Atomically grants the single active Branch and the single active Warehouse to a
    /// newly-created account. This is invoked by the Host in the same transaction that
    /// creates the IdentityAccess account; users never select or manually enable a Warehouse.
    /// </summary>
    Task<OrganizationAccountAccessSnapshot> EnsureDefaultAccessForNewAccountAsync(
        Guid accountId,
        string reason,
        Guid correlationId,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken);

    /// <summary>
    /// Reinstates missing default assignments for an existing account. Each Warehouse
    /// grant is persisted explicitly; a Branch assignment never implies Warehouse access.
    /// </summary>
    Task<OrganizationAccountAccessSnapshot> RestoreDefaultAccessAsync(
        Guid accountId,
        string reason,
        Guid correlationId,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken);

    /// <summary>
    /// Grants exactly the selected active Branch. This operation never creates,
    /// changes or implies a Warehouse assignment.
    /// </summary>
    Task<OrganizationAccountAccessSnapshot> GrantBranchAccessAsync(
        Guid accountId,
        Guid branchId,
        string reason,
        Guid correlationId,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken);

    /// <summary>
    /// Grants exactly the selected active Warehouse after validating that it and
    /// its current Branch are active and belong to the active Organization.
    /// A Branch assignment is not required and is never inferred.
    /// </summary>
    Task<OrganizationAccountAccessSnapshot> GrantWarehouseAccessAsync(
        Guid accountId,
        Guid warehouseId,
        string reason,
        Guid correlationId,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken);

    Task<OrganizationAccountAccessSnapshot> RevokeBranchAccessAsync(
        Guid accountId,
        string reason,
        Guid correlationId,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken);

    Task<OrganizationAccountAccessSnapshot> RevokeWarehouseAccessAsync(
        Guid accountId,
        string reason,
        Guid correlationId,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken);
}
