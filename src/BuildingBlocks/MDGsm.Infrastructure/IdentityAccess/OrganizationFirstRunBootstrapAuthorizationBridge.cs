using System;
using System.Data.Common;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.IdentityAccess.Contracts;
using MDGsm.Organization.Application;
using MDGsm.Setup.Contracts;

namespace MDGsm.Infrastructure.IdentityAccess;

/// <summary>
/// Cross-module composition bridge. Organization Infrastructure sees only
/// its own Application authorization port; this central Infrastructure adapter
/// delegates the positive BOOTSTRAP_ONLY decision to IdentityAccess and consumes
/// the returned transaction-bound capability for the exact command.
/// </summary>
public sealed class OrganizationFirstRunBootstrapAuthorizationBridge(
    IIdentityAccessBootstrapOnlyAuthorizationEvaluator evaluator)
    : IOrganizationFirstRunBootstrapAuthorization
{
    private readonly IIdentityAccessBootstrapOnlyAuthorizationEvaluator _evaluator =
        evaluator ?? throw new ArgumentNullException(nameof(evaluator));

    public async Task<bool> AuthorizeAndConsumeAsync(
        OrganizationFirstRunBootstrapAuthorizationRequest request,
        InitialSetupLocalContinuationProof localContinuationProof,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(request);
        ArgumentNullException.ThrowIfNull(localContinuationProof);
        ArgumentNullException.ThrowIfNull(connection);
        ArgumentNullException.ThrowIfNull(transaction);
        cancellationToken.ThrowIfCancellationRequested();

        if (request.InstallationId == Guid.Empty
            || request.SetupOperationId == Guid.Empty
            || request.InstallationId != localContinuationProof.InstallationId
            || request.SetupOperationId != localContinuationProof.SetupOperationId
            || localContinuationProof.AccountId == Guid.Empty
            || string.IsNullOrWhiteSpace(request.PayloadFingerprint))
        {
            return false;
        }

        var identityAccessRequest = new BootstrapOnlyTransactionAuthorizationRequest(
            request.InstallationId,
            request.SetupOperationId,
            request.StepCode,
            request.ContractVersion,
            request.PermissionKey,
            request.AuthorizationMode,
            request.PayloadFingerprint);

        var capability = await _evaluator.EvaluateAsync(
            identityAccessRequest,
            localContinuationProof,
            connection,
            transaction,
            cancellationToken);

        return capability is not null
            && capability.TryConsumeFor(
                connection,
                transaction,
                request.InstallationId,
                request.SetupOperationId,
                localContinuationProof.AccountId,
                request.StepCode,
                request.ContractVersion,
                request.PermissionKey,
                request.AuthorizationMode,
                request.PayloadFingerprint);
    }
}
