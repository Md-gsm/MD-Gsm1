using System;
using System.Data;
using System.Data.Common;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.IdentityAccess.Contracts;
using MDGsm.Setup.Contracts;

namespace MDGsm.IdentityAccess.Application;

/// <summary>
/// Sole issuer for the bounded Organization BOOTSTRAP_ONLY capability. It invokes
/// the trusted #185 contract internally and never accepts a caller-created decision
/// or caller-supplied Owner AccountId.
/// </summary>
public sealed class BootstrapOnlyTransactionAuthorizationEvaluator(
    IIdentityAccessBootstrapOwnerBindingContract ownerBinding)
    : IIdentityAccessBootstrapOnlyAuthorizationEvaluator
{
    private readonly IIdentityAccessBootstrapOwnerBindingContract _ownerBinding =
        ownerBinding ?? throw new ArgumentNullException(nameof(ownerBinding));

    public async Task<BootstrapOnlyTransactionAuthorization?> EvaluateAsync(
        BootstrapOnlyTransactionAuthorizationRequest request,
        InitialSetupLocalContinuationProof localContinuationProof,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken)
    {
        cancellationToken.ThrowIfCancellationRequested();

        if (!IsValidRequest(request) ||
            localContinuationProof is null ||
            connection is null ||
            transaction is null ||
            connection.State != ConnectionState.Open ||
            !ReferenceEquals(transaction.Connection, connection))
        {
            return null;
        }

        if (localContinuationProof.InstallationId != request.InstallationId ||
            localContinuationProof.SetupOperationId != request.SetupOperationId ||
            localContinuationProof.AccountId == Guid.Empty ||
            localContinuationProof.OwnerReceiptId == Guid.Empty ||
            localContinuationProof.CurrentServiceInstanceId == Guid.Empty ||
            !StringComparer.Ordinal.Equals(
                localContinuationProof.BindingContractVersion,
                InitialSetupLocalContinuationContractVersion.Current))
        {
            return null;
        }

        // Failed DB evidence consumes and discards this local proof. A retry must
        // establish a fresh authenticated local Pipe context for the same operation.
        if (!localContinuationProof.TryConsume())
            return null;

        try
        {
            var binding = await _ownerBinding.ResolveInitialOwnerBindingInTransactionAsync(
                request.InstallationId,
                request.SetupOperationId,
                connection,
                transaction,
                cancellationToken);

            if (binding is null ||
                !binding.IsBoundOwner ||
                binding.InstallationId != request.InstallationId ||
                binding.SetupOperationId != request.SetupOperationId ||
                binding.AccountId is not { } verifiedAccountId ||
                verifiedAccountId == Guid.Empty ||
                verifiedAccountId != localContinuationProof.AccountId)
            {
                return null;
            }

            return new BootstrapOnlyTransactionAuthorization(
                connection,
                transaction,
                request.InstallationId,
                request.SetupOperationId,
                verifiedAccountId,
                request.StepCode,
                request.ContractVersion,
                request.PermissionKey,
                request.AuthorizationMode,
                request.PayloadFingerprint);
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (Exception)
        {
            return null;
        }
    }

    private static bool IsValidRequest(BootstrapOnlyTransactionAuthorizationRequest? request)
    {
        if (request is null ||
            request.InstallationId == Guid.Empty ||
            request.SetupOperationId == Guid.Empty ||
            !StringComparer.Ordinal.Equals(
                request.StepCode,
                BootstrapOnlyAuthorizationContract.OrganizationCreatedStepCode) ||
            request.ContractVersion != BootstrapOnlyAuthorizationContract.OrganizationContractVersion ||
            !StringComparer.Ordinal.Equals(
                request.PermissionKey,
                BootstrapOnlyAuthorizationContract.OrganizationPermissionKey) ||
            !StringComparer.Ordinal.Equals(
                request.AuthorizationMode,
                BootstrapOnlyAuthorizationContract.AuthorizationMode) ||
            request.PayloadFingerprint is null ||
            request.PayloadFingerprint.Length != 64)
        {
            return false;
        }

        foreach (var character in request.PayloadFingerprint)
        {
            if (!Uri.IsHexDigit(character) || character is >= 'A' and <= 'F')
                return false;
        }

        return true;
    }
}
