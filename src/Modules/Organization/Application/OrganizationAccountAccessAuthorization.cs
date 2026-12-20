using System;
using System.Data.Common;
using System.Threading;
using System.Threading.Tasks;

namespace MDGsm.Organization.Application;

public enum OrganizationAccountAccessAuthorizationStatus
{
    Allowed = 1,
    Denied = 2,
    Unavailable = 3
}

public sealed record OrganizationAccountAccessAuthorizationDecision(
    OrganizationAccountAccessAuthorizationStatus Status,
    Guid? ActorAccountId,
    string ReasonCode)
{
    public bool IsAllowed =>
        Status == OrganizationAccountAccessAuthorizationStatus.Allowed
        && ActorAccountId is { } accountId
        && accountId != Guid.Empty;
}

/// <summary>
/// Organization-owned authorization port. The Host composition adapts the published
/// IdentityAccess contract; Organization never references IdentityAccess implementation
/// or persistence assemblies.
/// </summary>
public interface IOrganizationAccountAccessAuthorization
{
    ValueTask<OrganizationAccountAccessAuthorizationDecision> AuthorizeProductOwnerInTransactionAsync(
        string permissionKey,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken);
}
