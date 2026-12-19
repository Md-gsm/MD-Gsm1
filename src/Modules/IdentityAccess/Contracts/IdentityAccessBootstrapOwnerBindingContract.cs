using System.Data.Common;

namespace MDGsm.IdentityAccess.Contracts;

/// <summary>
/// Version of the read-only, pre-login Product Owner binding evidence contract.
/// This is independent of the normal IdentityAccess authorization contract.
/// </summary>
public static class BootstrapOwnerBindingContractVersion
{
    public const string Current = "1.1";
}

public enum BootstrapOwnerBindingStatus
{
    BoundOwner = 1,
    NotBound = 2,
    Denied = 3,
    Unavailable = 4
}

/// <summary>
/// Proves only that one installation and setup operation are bound to the returned
/// AccountId by IdentityAccess' durable owner binding and matching O-46 claim receipt.
/// Version 1.1 also returns the exact immutable claim fingerprint and commit timestamp
/// from the same locked transaction, so consumers never query IdentityAccess private tables.
/// It is not a session, local-operator authentication result, permission decision,
/// or authorization to mutate Organization data.
/// </summary>
public sealed record BootstrapOwnerBindingDecision(
    BootstrapOwnerBindingStatus Status,
    Guid? InstallationId,
    Guid? SetupOperationId,
    Guid? AccountId,
    string BindingContractVersion,
    string ReasonCode,
    int? ClaimPayloadFingerprintVersion = null,
    string? ClaimPayloadFingerprint = null,
    DateTimeOffset? ClaimCommittedAtUtc = null)
{
    public bool IsBoundOwner =>
        Status == BootstrapOwnerBindingStatus.BoundOwner
        && InstallationId is { } installationId && installationId != Guid.Empty
        && SetupOperationId is { } setupOperationId && setupOperationId != Guid.Empty
        && AccountId is { } accountId && accountId != Guid.Empty
        && BindingContractVersion == BootstrapOwnerBindingContractVersion.Current;
}

/// <summary>
/// IdentityAccess-owned, read-only binding proof for the attended first-run bootstrap.
/// InstallationId and SetupOperationId must come only from trusted server-side Platform
/// setup context, never from Wizard fields, HTTP route/body/query values or client claims.
/// The caller supplies its already-open local PostgreSQL connection and transaction.
/// </summary>
public interface IIdentityAccessBootstrapOwnerBindingContract
{
    /// <summary>
    /// Locks and verifies the immutable installation binding, enabled Account row,
    /// append-only bootstrap claim receipt and consumed O-46 challenge on the exact
    /// caller-owned transaction. This proves binding evidence only; a separate accepted
    /// local-continuation authentication proof and exact active command permission are
    /// still required. Consumers must not use it for production cross-module writes
    /// until Platform and all affected owners accept the global lock order and recovery
    /// contract.
    /// </summary>
    Task<BootstrapOwnerBindingDecision> ResolveInitialOwnerBindingInTransactionAsync(
        Guid installationId,
        Guid setupOperationId,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken);
}
