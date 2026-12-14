using System;
using System.Data;
using System.Data.Common;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.Setup.Contracts;

namespace MDGsm.IdentityAccess.Contracts;

public static class BootstrapOnlyAuthorizationContract
{
    public const string OrganizationCreatedStepCode = "OrganizationCreated";
    public const int OrganizationContractVersion = 2;
    public const string OrganizationPermissionKey = "organization.bootstrap.assign_initial_owner_resources";
    public const string AuthorizationMode = "BOOTSTRAP_ONLY";
}

public sealed record BootstrapOnlyTransactionAuthorizationRequest(
    Guid InstallationId,
    Guid SetupOperationId,
    string StepCode,
    int ContractVersion,
    string PermissionKey,
    string AuthorizationMode,
    string PayloadFingerprint);

/// <summary>
/// Ephemeral capability minted only by IdentityAccess.Application. It is bound to
/// the exact DbConnection/DbTransaction instances and the immutable command context.
/// </summary>
public sealed class BootstrapOnlyTransactionAuthorization
{
    private readonly DbConnection _connection;
    private readonly DbTransaction _transaction;
    private readonly Guid _installationId;
    private readonly Guid _setupOperationId;
    private readonly Guid _accountId;
    private readonly string _stepCode;
    private readonly int _contractVersion;
    private readonly string _permissionKey;
    private readonly string _authorizationMode;
    private readonly string _payloadFingerprint;
    private int _consumed;

    internal BootstrapOnlyTransactionAuthorization(
        DbConnection connection,
        DbTransaction transaction,
        Guid installationId,
        Guid setupOperationId,
        Guid accountId,
        string stepCode,
        int contractVersion,
        string permissionKey,
        string authorizationMode,
        string payloadFingerprint)
    {
        _connection = connection ?? throw new ArgumentNullException(nameof(connection));
        _transaction = transaction ?? throw new ArgumentNullException(nameof(transaction));
        _installationId = installationId;
        _setupOperationId = setupOperationId;
        _accountId = accountId;
        _stepCode = stepCode;
        _contractVersion = contractVersion;
        _permissionKey = permissionKey;
        _authorizationMode = authorizationMode;
        _payloadFingerprint = payloadFingerprint;
    }

    /// <summary>
    /// Consumes the capability for exactly one Organization command. A mismatch
    /// leaves it unconsumed; a successful matching call is atomic and one-use.
    /// </summary>
    public bool TryConsumeFor(
        DbConnection connection,
        DbTransaction transaction,
        Guid installationId,
        Guid setupOperationId,
        Guid accountId,
        string stepCode,
        int contractVersion,
        string permissionKey,
        string authorizationMode,
        string payloadFingerprint)
    {
        if (connection is null || transaction is null ||
            !ReferenceEquals(connection, _connection) ||
            !ReferenceEquals(transaction, _transaction))
        {
            return false;
        }

        if (connection.State != ConnectionState.Open ||
            !ReferenceEquals(transaction.Connection, connection))
        {
            return false;
        }

        if (installationId != _installationId ||
            setupOperationId != _setupOperationId ||
            accountId != _accountId ||
            contractVersion != _contractVersion ||
            !StringComparer.Ordinal.Equals(stepCode, _stepCode) ||
            !StringComparer.Ordinal.Equals(permissionKey, _permissionKey) ||
            !StringComparer.Ordinal.Equals(authorizationMode, _authorizationMode) ||
            !StringComparer.Ordinal.Equals(payloadFingerprint, _payloadFingerprint))
        {
            return false;
        }

        return Interlocked.CompareExchange(ref _consumed, 1, 0) == 0;
    }
}

/// <summary>
/// Dedicated purpose-specific evaluator. Implementations consume the local proof
/// and resolve #185 themselves on the exact caller-owned transaction.
/// </summary>
public interface IIdentityAccessBootstrapOnlyAuthorizationEvaluator
{
    Task<BootstrapOnlyTransactionAuthorization?> EvaluateAsync(
        BootstrapOnlyTransactionAuthorizationRequest request,
        InitialSetupLocalContinuationProof localContinuationProof,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken);
}
