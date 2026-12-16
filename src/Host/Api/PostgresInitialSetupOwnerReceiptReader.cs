using System;
using System.Data;
using System.IO;
using System.Security.Cryptography;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.Application.Setup;
using MDGsm.IdentityAccess.Contracts;
using Npgsql;
using NpgsqlTypes;

namespace MDGsm.Api;

/// <summary>
/// Reads the immutable Owner binding and O-46 Claim receipt from IdentityAccess.
/// The Platform JSON lifecycle projection is never used as the source of Owner
/// identity or receipt fingerprint.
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
            accountId == Guid.Empty)
        {
            throw new InvalidDataException(
                "IdentityAccess could not prove the exact enabled Product Owner binding for this Setup operation.");
        }

        await using var command = new NpgsqlCommand(
            """
            SELECT setup_operation_id, account_id, payload_fingerprint_version,
                   payload_fingerprint, completed_at_utc
              FROM identity.bootstrap_operations
             WHERE installation_id = @installation_id
               AND setup_operation_id = @setup_operation_id;
            """,
            connection,
            transaction);
        command.Parameters.Add("installation_id", NpgsqlDbType.Uuid).Value = installationId;
        command.Parameters.Add("setup_operation_id", NpgsqlDbType.Uuid).Value = setupOperationId;

        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            throw new InvalidDataException("The IdentityAccess Owner binding has no matching append-only O-46 Claim receipt.");

        var storedOperationId = reader.GetGuid(0);
        var storedAccountId = reader.GetGuid(1);
        var fingerprintVersion = reader.GetInt16(2);
        var fingerprintBytes = reader.GetFieldValue<byte[]>(3);
        var committedAtUtc = reader.GetFieldValue<DateTimeOffset>(4);

        if (await reader.ReadAsync(cancellationToken))
            throw new InvalidDataException("IdentityAccess returned more than one O-46 Claim receipt for one Setup operation.");

        if (storedOperationId != setupOperationId ||
            storedAccountId != accountId ||
            fingerprintVersion != 1 ||
            fingerprintBytes.Length != 32 ||
            committedAtUtc.Offset != TimeSpan.Zero)
        {
            throw new InvalidDataException("The O-46 Claim receipt does not match the verified Owner binding.");
        }

        var fingerprint = Convert.ToHexString(fingerprintBytes).ToLowerInvariant();
        CryptographicOperations.ZeroMemory(fingerprintBytes);

        return new SetupStepReceipt(
            installationId,
            setupOperationId,
            InitialSetupStage.OwnerBound,
            SetupReceiptOwner.IdentityAccess,
            setupOperationId,
            fingerprint,
            committedAtUtc,
            new SetupResourceReferences(AccountId: accountId));
    }
}
