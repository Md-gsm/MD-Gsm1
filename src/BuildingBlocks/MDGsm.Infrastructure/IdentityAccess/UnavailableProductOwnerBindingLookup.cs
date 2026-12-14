using MDGsm.IdentityAccess.Application;
using MDGsm.IdentityAccess.Domain;

namespace MDGsm.Infrastructure.IdentityAccess;

/// <summary>
/// Fail-closed placeholder used until the immutable O-46 installation/owner
/// binding schema and a separately reviewed authoritative reader are available.
/// It deliberately never returns NotBound.
/// </summary>
public sealed class UnavailableProductOwnerBindingLookup : IProductOwnerBindingLookup, IProductOwnerBindingReader
{
    public Task<ProductOwnerBindingLookupStatus> GetStatusAsync(
        AccountId accountId,
        CancellationToken cancellationToken)
    {
        cancellationToken.ThrowIfCancellationRequested();
        return Task.FromResult(ProductOwnerBindingLookupStatus.Unavailable);
    }

    public Task<ProductOwnerBindingReadResult> FindByInstallationIdAsync(
        Guid installationId,
        CancellationToken cancellationToken)
    {
        cancellationToken.ThrowIfCancellationRequested();
        return Task.FromResult(new ProductOwnerBindingReadResult(
            ProductOwnerBindingReadStatus.Unavailable, null));
    }
}

/// <summary>
/// Fail-closed recovery-contact adapter for hosts that have not configured PostgreSQL.
/// It never invents or accepts a recovery destination.
/// </summary>
public sealed class UnavailableRecoveryContactStore : IRecoveryContactStore
{
    public Task<string?> FindEmailAddressAsync(
        AccountId accountId,
        CancellationToken cancellationToken)
    {
        cancellationToken.ThrowIfCancellationRequested();
        return Task.FromResult<string?>(null);
    }
}
