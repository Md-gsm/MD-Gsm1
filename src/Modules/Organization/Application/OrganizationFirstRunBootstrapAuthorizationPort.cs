using System;
using System.Data.Common;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.Setup.Contracts;

namespace MDGsm.Organization.Application;

/// <summary>
/// A narrow Organization-owned request for the one-time first-run Owner
/// assignment authorization. The implementation is provided by the shared
/// Infrastructure composition, which bridges to IdentityAccess without
/// introducing an Infrastructure-to-Infrastructure module reference.
/// </summary>
public sealed record OrganizationFirstRunBootstrapAuthorizationRequest(
    Guid InstallationId,
    Guid SetupOperationId,
    string StepCode,
    int ContractVersion,
    string PermissionKey,
    string AuthorizationMode,
    string PayloadFingerprint);

/// <summary>
/// Performs the positive BOOTSTRAP_ONLY decision and consumes it for exactly
/// one Organization command on the caller-owned transaction. Ordinary session,
/// role and grant authorization paths are never used by this port.
/// </summary>
public interface IOrganizationFirstRunBootstrapAuthorization
{
    Task<bool> AuthorizeAndConsumeAsync(
        OrganizationFirstRunBootstrapAuthorizationRequest request,
        InitialSetupLocalContinuationProof localContinuationProof,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken);
}
