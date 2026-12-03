using MDGsm.IdentityAccess.Application;
using MDGsm.IdentityAccess.Domain;

namespace MDGsm.Infrastructure.IdentityAccess;

/// <summary>
/// Fail-closed placeholder used until the immutable O-46 installation/owner
/// binding schema and a separately reviewed authoritative reader are available.
/// It deliberately never returns NotBound.
/// </summary>
public sealed class UnavailableProductOwnerBindingLookup : IProductOwnerBindingLookup
{
    public Task<ProductOwnerBindingLookupStatus> GetStatusAsync(
        AccountId accountId,
        CancellationToken cancellationToken)
    {
        cancellationToken.ThrowIfCancellationRequested();
        return Task.FromResult(ProductOwnerBindingLookupStatus.Unavailable);
    }
}
