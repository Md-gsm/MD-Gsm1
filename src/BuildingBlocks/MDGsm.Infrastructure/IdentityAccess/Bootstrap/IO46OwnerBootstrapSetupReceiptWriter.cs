namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

/// <summary>
/// Commits the immutable O-46 Owner receipt into the current Central Setup
/// lifecycle state after the PostgreSQL Claim and durable Owner Journal commit.
/// The exact receipt probe is read-only and is used only to classify startup state.
/// </summary>
public interface IO46OwnerBootstrapSetupReceiptWriter
{
    Task<bool> IsOwnerBoundReceiptCommittedAsync(
        Guid accountId,
        Guid receiptId,
        CancellationToken cancellationToken = default) => Task.FromResult(false);

    Task RecordOwnerBoundAsync(
        Guid accountId,
        Guid receiptId,
        CancellationToken cancellationToken = default);
}
