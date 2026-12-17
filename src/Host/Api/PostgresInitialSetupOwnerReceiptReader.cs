using System;
using System.Data;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.Application.Setup;
using MDGsm.IdentityAccess.Contracts;
using Npgsql;

namespace MDGsm.Api;

/// <summary>
/// Converts the IdentityAccess-owned, same-transaction binding/Claim contract
/// into Platform's lifecycle receipt. Host never queries IdentityAccess private tables.
/// </summary>
public sealed class PostgresInitialSetupOwnerReceiptReader(
    NpgsqlDataSource dataSource,
    IIdentityAccessBootstrapOwnerBindingContract ownerBinding)
    : IInitialSetupOwnerReceiptReader
{
    private readonly NpgsqlDataSource _dataSource =
        dataSource ?? throw new ArgumentNullException(nameof(dataSource));
    private readonly IIdentityAccessBootstrapOwnerBindingContract _ownerBinding =
        ownerBinding ?? throw new ArgumentNullException(nameof(ownerBinding));

    public async ValueTask<SetupStepReceipt?> ReadCommittedOwnerReceiptAsync(
        Guid installationId,
        Guid setupOperationId,
        CancellationToken cancellationToken)
    {
        if (installationId == Guid.Empty)
            throw new ArgumentException("InstallationId is required.", nameof(installationId));
        if (setupOperationId == Guid.Empty)
            throw new ArgumentException("SetupOperationId is required.", nameof(setupOperationId));

        await using var connection = await _dataSource.OpenConnectionAsync(cancellationToken);
        await using var transaction = await connection.BeginTransactionAsync(
            IsolationLevel.ReadCommitted, cancellationToken);

        var binding = await _ownerBinding.ResolveInitialOwnerBindingInTransactionAsync(
            installationId, setupOperationId, connection, transaction, cancellationToken);

        if (binding.Status == BootstrapOwnerBindingStatus.NotBound)
            return null;

        if (!binding.IsBoundOwner ||
            binding.InstallationId != installationId ||
            binding.SetupOperationId != setupOperationId ||
            binding.AccountId is not { } accountId ||
            accountId == Guid.Empty ||
            binding.ClaimPayloadFingerprintVersion != 1 ||
            !IsSha256Fingerprint(binding.ClaimPayloadFingerprint) ||
            binding.ClaimCommittedAtUtc is not { } committedAtUtc ||
            committedAtUtc.Offset != TimeSpan.Zero)
        {
            throw new InvalidDataException(
                "IdentityAccess could not return the exact enabled Product Owner binding and immutable O-46 Claim receipt through its public contract.");
        }

        return new SetupStepReceipt(
            installationId,
            setupOperationId,
            InitialSetupStage.OwnerBound,
            SetupReceiptOwner.IdentityAccess,
            setupOperationId,
            binding.ClaimPayloadFingerprint!,
            committedAtUtc,
            new SetupResourceReferences(AccountId: accountId));
    }

    private static bool IsSha256Fingerprint(string? fingerprint)
    {
        if (fingerprint is not { Length: 64 })
            return false;

        foreach (var character in fingerprint)
        {
            if (!Uri.IsHexDigit(character))
                return false;
        }

        return true;
    }
}
