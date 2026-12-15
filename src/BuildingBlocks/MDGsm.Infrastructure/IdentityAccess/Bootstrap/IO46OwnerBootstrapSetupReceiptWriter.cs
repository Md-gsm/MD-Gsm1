namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

/// <summary>
/// Commits the immutable O-46 Owner receipt into the current Central Setup
/// lifecycle state after the PostgreSQL Claim and durable Owner Journal commit.
/// The exact receipt probe is read-only and is used only to classify startup state.
/// </summary>
public enum O46OwnerBootstrapSetupGateStatus
{
    OwnerBootstrapAllowed = 1,
    RecoveryRequired = 2,
    OwnerAlreadyBound = 3
}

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
}
