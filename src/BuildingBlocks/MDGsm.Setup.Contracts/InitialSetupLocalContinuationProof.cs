using System;
using System.Threading;

namespace MDGsm.Setup.Contracts;

public static class InitialSetupLocalContinuationContractVersion
{
    public const string Current = "1.0";
}

/// <summary>
/// Opaque, process-local proof minted only by MDGsm.Infrastructure after the
/// authenticated local Pipe, Windows logon, O-46 Journal and OwnerBound checks.
/// This is not a database Owner binding or permission decision.
/// </summary>
public sealed class InitialSetupLocalContinuationProof
{
    private int _consumed;

    internal InitialSetupLocalContinuationProof(
        Guid installationId,
        Guid setupOperationId,
        Guid accountId,
        Guid ownerReceiptId,
        Guid currentServiceInstanceId,
        string bindingContractVersion)
    {
        InstallationId = RequireId(installationId, nameof(installationId));
        SetupOperationId = RequireId(setupOperationId, nameof(setupOperationId));
        AccountId = RequireId(accountId, nameof(accountId));
        OwnerReceiptId = RequireId(ownerReceiptId, nameof(ownerReceiptId));
        CurrentServiceInstanceId = RequireId(currentServiceInstanceId, nameof(currentServiceInstanceId));
        if (!StringComparer.Ordinal.Equals(
                bindingContractVersion,
                InitialSetupLocalContinuationContractVersion.Current))
        {
            throw new ArgumentException("Unsupported local-continuation contract version.", nameof(bindingContractVersion));
        }

        BindingContractVersion = bindingContractVersion;
    }

    public Guid InstallationId { get; }
    public Guid SetupOperationId { get; }
    public Guid AccountId { get; }
    public Guid OwnerReceiptId { get; }
    public Guid CurrentServiceInstanceId { get; }
    public string BindingContractVersion { get; }

    /// <summary>Atomically consumes this genuine local proof exactly once.</summary>
    public bool TryConsume() => Interlocked.CompareExchange(ref _consumed, 1, 0) == 0;

    private static Guid RequireId(Guid value, string name) =>
        value != Guid.Empty
            ? value
            : throw new ArgumentException(name + " is required.", name);
}
