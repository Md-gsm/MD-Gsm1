namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

/// <summary>
/// Result of the durable Central Setup gate for normal Owner Issue/Claim.
/// </summary>
public enum O46OwnerBootstrapSetupGateStatus
{
    OwnerBootstrapAllowed = 1,
    RecoveryRequired = 2,
    OwnerAlreadyBound = 3
}

/// <summary>
/// Commits the immutable O-46 Owner receipt into the current Central Setup
/// lifecycle state after the PostgreSQL Claim and durable Owner Journal commit.
/// It also exposes a fail-closed read gate so API startup for recovery cannot
/// accidentally authorize a new ordinary Owner Issue or Claim.
/// </summary>
public interface IO46OwnerBootstrapSetupReceiptWriter
{

    /// <summary>
    /// Reads the authoritative Platform setup gate before ordinary Issue/Claim.
    /// Startup permission to read SetupOperationId during RecoveryRequired is
    /// deliberately not an Owner-mutation authorization.
    /// </summary>
    Task<O46OwnerBootstrapSetupGateStatus> GetSetupGateStatusAsync(
        CancellationToken cancellationToken = default) =>
        Task.FromException<O46OwnerBootstrapSetupGateStatus>(
            new NotSupportedException("The Central Setup Owner mutation gate is not implemented."));

    Task<bool> IsOwnerBoundReceiptCommittedAsync(
        Guid accountId,
        Guid receiptId,
        CancellationToken cancellationToken = default) => Task.FromResult(false);

    Task RecordOwnerBoundAsync(
        Guid accountId,
        Guid receiptId,
        CancellationToken cancellationToken = default);

    /// <summary>
    /// Persists the exact SHA-256 fingerprint returned by the IdentityAccess
    /// Claim routine. Implementations must compare it with a pending Platform
    /// OwnerBound attempt before projecting the receipt.
    /// </summary>
    Task RecordOwnerBoundAsync(
        Guid accountId,
        Guid receiptId,
        string payloadFingerprint,
        CancellationToken cancellationToken = default) =>
        RecordOwnerBoundAsync(accountId, receiptId, cancellationToken);
}
