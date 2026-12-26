using System.Data;
using System.Data.Common;
using MDGsm.IdentityAccess.Contracts;
using MDGsm.Organization.Application;

namespace MDGsm.Infrastructure.IdentityAccess;

/// <summary>
/// Evaluates the active non-Owner Account's exact User Grant and session proof in the
/// caller's PostgreSQL transaction. Product Owner authority is deliberately a separate path.
/// </summary>
public sealed class IdentityAccessOrganizationAssignmentWorkflowAuthorizationAdapter(
    IIdentityAccessAuthorizationContract identityAccess)
    : IOrganizationAccountAccessUserAuthorization
{
    private readonly IIdentityAccessAuthorizationContract _identityAccess =
        identityAccess ?? throw new ArgumentNullException(nameof(identityAccess));

    public async ValueTask<OrganizationAccountAccessUserAuthorizationDecision>
        AuthorizePermissionInTransactionAsync(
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
            return Unavailable("transaction_connection_mismatch");

        try
        {
            var decision = await _identityAccess.EvaluateCurrentPermissionInTransactionAsync(
                permissionKey, connection, transaction, cancellationToken);

            if (decision.Status == PermissionDecisionStatus.Unavailable)
                return Unavailable("identityaccess_authorization_unavailable");

            // Owner-only grants/revokes continue through the immutable Product Owner
            // binding adapter. They are never represented as ordinary maker-checker User Grants.
            if (!decision.IsAllowed
                || StringComparer.Ordinal.Equals(
                    decision.ReasonCode, "immutable_installation_owner_binding")
                || decision.PrincipalAccountId is not { } accountId
                || decision.PrincipalSessionId is not { } sessionId
                || decision.PrincipalVersion is not { } credentialVersion
                || accountId == Guid.Empty || sessionId == Guid.Empty || credentialVersion <= 0)
                return Denied("explicit_active_user_permission_required");

            return new OrganizationAccountAccessUserAuthorizationDecision(
                OrganizationAccountAccessUserAuthorizationStatus.Allowed,
                accountId,
                sessionId,
                credentialVersion,
                "live_exact_user_grant");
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

    private static OrganizationAccountAccessUserAuthorizationDecision Denied(string reason) =>
        new(OrganizationAccountAccessUserAuthorizationStatus.Denied, null, null, null, reason);

    private static OrganizationAccountAccessUserAuthorizationDecision Unavailable(string reason) =>
        new(OrganizationAccountAccessUserAuthorizationStatus.Unavailable, null, null, null, reason);
}
