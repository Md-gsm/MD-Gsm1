using System;
using System.Data;
using System.Threading;
using System.Threading.Tasks;
using System.Data.Common;
using MDGsm.IdentityAccess.Contracts;
using MDGsm.Organization.Application;

namespace MDGsm.Infrastructure.IdentityAccess;

/// <summary>
/// Host-layer adapter joining IdentityAccess's request-bound Owner/permission contract
/// to the Organization-owned authorization port. Organization remains independent of
/// IdentityAccess persistence and implementation.
/// </summary>
public sealed class IdentityAccessOrganizationAccountAccessAuthorizationAdapter(
    IIdentityAccessAuthorizationContract identityAccess)
    : IOrganizationAccountAccessAuthorization
{
    private readonly IIdentityAccessAuthorizationContract _identityAccess =
        identityAccess ?? throw new ArgumentNullException(nameof(identityAccess));

    public async ValueTask<OrganizationAccountAccessAuthorizationDecision>
        AuthorizeProductOwnerInTransactionAsync(
            string permissionKey,
            DbConnection connection,
            DbTransaction transaction,
            CancellationToken cancellationToken)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(permissionKey);
        ArgumentNullException.ThrowIfNull(connection);
        ArgumentNullException.ThrowIfNull(transaction);
        cancellationToken.ThrowIfCancellationRequested();

        if (connection.State != ConnectionState.Open
            || !ReferenceEquals(transaction.Connection, connection))
        {
            return Unavailable("transaction_connection_mismatch");
        }

        try
        {
            var permission = await _identityAccess.EvaluateCurrentPermissionInTransactionAsync(
                permissionKey, connection, transaction, cancellationToken);

            if (permission.Status == PermissionDecisionStatus.Unavailable)
                return Unavailable("identityaccess_authorization_unavailable");

            // The IdentityAccess transaction-scoped reader checks the immutable
            // Product Owner binding, live session, credential version and exact
            // permission under locks retained until this transaction ends.
            // A second owner lookup on another connection would create a TOCTOU gap.
            if (!permission.IsAllowed
                || !StringComparer.Ordinal.Equals(
                    permission.ReasonCode, "immutable_installation_owner_binding")
                || permission.PrincipalAccountId is not { } accountId
                || permission.PrincipalSessionId is not { } sessionId
                || accountId == Guid.Empty
                || sessionId == Guid.Empty)
            {
                return Denied("product_owner_permission_required");
            }

            return new OrganizationAccountAccessAuthorizationDecision(
                OrganizationAccountAccessAuthorizationStatus.Allowed,
                accountId,
                "transaction_scoped_immutable_owner_binding_and_live_permission");
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            throw;
        }
        catch (Exception) when (!cancellationToken.IsCancellationRequested)
        {
            return Unavailable("identityaccess_authorization_unavailable");
        }
    }

    private static OrganizationAccountAccessAuthorizationDecision Denied(string reason) =>
        new(OrganizationAccountAccessAuthorizationStatus.Denied, null, reason);

    private static OrganizationAccountAccessAuthorizationDecision Unavailable(string reason) =>
        new(OrganizationAccountAccessAuthorizationStatus.Unavailable, null, reason);
}
