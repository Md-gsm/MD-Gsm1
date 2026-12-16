using System;
using System.Buffers.Binary;
using System.Data;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.Accounting.Application;
using MDGsm.Accounting.Contracts;
using MDGsm.Accounting.Domain;
using Npgsql;
using NpgsqlTypes;

namespace MDGsm.Accounting.Infrastructure;

/// <summary>
/// Accounting-owned PostgreSQL persistence for the one initial FiscalPeriod.
/// The period and InitialFiscalPeriodCreated receipt are inserted in one local
/// READ COMMITTED transaction. Organization tables are never read or written.
/// </summary>
public sealed class PostgresInitialFiscalPeriodPersistenceStore : IInitialFiscalPeriodPersistenceStore
{
    private const string LockNamespace = "MDGSM.ACCOUNTING.INITIAL_FISCAL_PERIOD.LOCK|v1|";
    private readonly NpgsqlDataSource _dataSource;

    public PostgresInitialFiscalPeriodPersistenceStore(NpgsqlDataSource dataSource) =>
        _dataSource = dataSource ?? throw new ArgumentNullException(nameof(dataSource));

    public async ValueTask<InitialFiscalPeriodResult> CreateAtomicallyAsync(
        InitialFiscalPeriodPersistenceRequest request,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(request);
        var commitAttempted = false;

        try
        {
            await using var connection = await _dataSource.OpenConnectionAsync(cancellationToken);
            await using var transaction = await connection.BeginTransactionAsync(
                IsolationLevel.ReadCommitted,
                cancellationToken);

            await AcquireInstallationLockAsync(
                connection,
                transaction,
                request.InstallationId,
                cancellationToken);

            var existing = await ReadReceiptAsync(
                connection,
                transaction,
                request.InstallationId,
                cancellationToken);
            if (existing is not null)
                return ClassifyExistingReceipt(existing, request);

            if (await HasFiscalPeriodForOrganizationAsync(
                    connection,
                    transaction,
                    request.OrganizationId,
                    cancellationToken))
            {
                return InitialFiscalPeriodResult.Failure(
                    InitialFiscalPeriodOutcome.RecoveryRequired,
                    "accounting_period_exists_without_initial_receipt");
            }

            await InsertFiscalPeriodAsync(connection, transaction, request, cancellationToken);
            var receipt = await InsertReceiptAsync(connection, transaction, request, cancellationToken);

            // Once COMMIT is sent, an exception cannot be interpreted as rollback.
            // Reconciliation on a new connection takes the same installation lock.
            commitAttempted = true;
            await transaction.CommitAsync(cancellationToken);

            return InitialFiscalPeriodResult.Success(
                InitialFiscalPeriodOutcome.Created,
                receipt);
        }
        catch (PostgresException exception) when (exception.SqlState == "23505")
        {
            // A concurrent/global uniqueness conflict is classified only from the
            // authoritative receipt after acquiring the same installation lock.
            return await ReconcileAfterUncertainWriteAsync(request, CancellationToken.None);
        }
        catch (PostgresException exception) when (exception.SqlState == "23P01")
        {
            // The database-wide inclusive-range exclusion is authoritative. A
            // conflicting period is not silently retried or converted to a new year.
            return InitialFiscalPeriodResult.Failure(
                InitialFiscalPeriodOutcome.RecoveryRequired,
                "accounting_fiscal_period_overlap_conflict");
        }
        catch (OperationCanceledException) when (!commitAttempted)
        {
            throw;
        }
        catch (Exception) when (commitAttempted)
        {
            return await ReconcileAfterUncertainWriteAsync(request, CancellationToken.None);
        }
        catch (Exception)
        {
            return InitialFiscalPeriodResult.Failure(
                InitialFiscalPeriodOutcome.Unavailable,
                "accounting_postgres_write_unavailable");
        }
    }

    public async ValueTask<InitialFiscalPeriodCreatedReceipt?> ReadCommittedReceiptAsync(
        Guid installationId,
        CancellationToken cancellationToken)
    {
        if (installationId == Guid.Empty)
            throw new ArgumentException("InstallationId is required.", nameof(installationId));

        await using var connection = await _dataSource.OpenConnectionAsync(cancellationToken);
        return await ReadReceiptAsync(
            connection,
            transaction: null,
            installationId,
            cancellationToken);
    }

    private async ValueTask<InitialFiscalPeriodResult> ReconcileAfterUncertainWriteAsync(
        InitialFiscalPeriodPersistenceRequest request,
        CancellationToken cancellationToken)
    {
        try
        {
            await using var connection = await _dataSource.OpenConnectionAsync(cancellationToken);
            await using var transaction = await connection.BeginTransactionAsync(
                IsolationLevel.ReadCommitted,
                cancellationToken);

            // The previous transaction's advisory lock must be released before this
            // statement completes. The following READ COMMITTED snapshot is therefore
            // authoritative for the write that had an uncertain outcome.
            await AcquireInstallationLockAsync(
                connection,
                transaction,
                request.InstallationId,
                cancellationToken);

            var existing = await ReadReceiptAsync(
                connection,
                transaction,
                request.InstallationId,
                cancellationToken);
            if (existing is not null)
                return ClassifyExistingReceipt(existing, request);

            if (await HasFiscalPeriodForOrganizationAsync(
                    connection,
                    transaction,
                    request.OrganizationId,
                    cancellationToken))
            {
                return InitialFiscalPeriodResult.Failure(
                    InitialFiscalPeriodOutcome.RecoveryRequired,
                    "accounting_period_exists_without_authoritative_receipt");
            }

            // A unique conflict may have belonged to another InstallationId (for
            // example SetupOperationId reuse); an absent same-installation receipt
            // must never be treated as success or as permission to invent a retry.
            return InitialFiscalPeriodResult.Failure(
                InitialFiscalPeriodOutcome.RecoveryRequired,
                "accounting_commit_outcome_unproven");
        }
        catch (Exception)
        {
            return InitialFiscalPeriodResult.Failure(
                InitialFiscalPeriodOutcome.RecoveryRequired,
                "accounting_receipt_reconciliation_unavailable");
        }
    }

    private static InitialFiscalPeriodResult ClassifyExistingReceipt(
        InitialFiscalPeriodCreatedReceipt existing,
        InitialFiscalPeriodPersistenceRequest request)
    {
        if (existing.SetupOperationId == request.SetupOperationId)
        {
            if (existing.InstallationId == request.InstallationId &&
                existing.OrganizationId == request.OrganizationId &&
                existing.PayloadFingerprintVersion == request.PayloadFingerprintVersion &&
                StringComparer.Ordinal.Equals(existing.PayloadFingerprint, request.PayloadFingerprint))
            {
                // Never return the candidate PeriodId from the retry request. The
                // authoritative committed receipt carries the original PeriodId.
                return InitialFiscalPeriodResult.Success(
                    InitialFiscalPeriodOutcome.Replayed,
                    existing);
            }

            return InitialFiscalPeriodResult.Existing(
                InitialFiscalPeriodOutcome.IdempotencyConflict,
                existing);
        }

        return InitialFiscalPeriodResult.Existing(
            InitialFiscalPeriodOutcome.AlreadyInitialized,
            existing);
    }

    private static async ValueTask AcquireInstallationLockAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        Guid installationId,
        CancellationToken cancellationToken)
    {
        var canonical = LockNamespace + installationId.ToString("D").ToLowerInvariant();
        var digest = SHA256.HashData(Encoding.UTF8.GetBytes(canonical));
        var lockKey = BinaryPrimitives.ReadInt64BigEndian(digest);
        CryptographicOperations.ZeroMemory(digest);

        await using var command = new NpgsqlCommand(
            "SELECT pg_advisory_xact_lock(@lock_key);",
            connection,
            transaction);
        command.Parameters.Add("lock_key", NpgsqlDbType.Bigint).Value = lockKey;
        await command.ExecuteScalarAsync(cancellationToken);
    }

    private static async ValueTask<bool> HasFiscalPeriodForOrganizationAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        Guid organizationId,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            SELECT EXISTS (
                SELECT 1
                  FROM accounting.fiscal_periods
                 WHERE organization_id = @organization_id
            );
            """, connection, transaction);
        command.Parameters.Add("organization_id", NpgsqlDbType.Uuid).Value = organizationId;
        return (bool)(await command.ExecuteScalarAsync(cancellationToken) ?? false);
    }

    private static async ValueTask InsertFiscalPeriodAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        InitialFiscalPeriodPersistenceRequest request,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            INSERT INTO accounting.fiscal_periods
                (period_id, organization_id, starts_on, ends_on, status, version)
            VALUES
                (@period_id, @organization_id, @starts_on, @ends_on, @status, @version);
            """, connection, transaction);
        command.Parameters.Add("period_id", NpgsqlDbType.Uuid).Value = request.Period.PeriodId;
        command.Parameters.Add("organization_id", NpgsqlDbType.Uuid).Value = request.OrganizationId;
        command.Parameters.Add("starts_on", NpgsqlDbType.Date).Value = request.Period.StartsOn;
        command.Parameters.Add("ends_on", NpgsqlDbType.Date).Value = request.Period.EndsOn;
        command.Parameters.Add("status", NpgsqlDbType.Text).Value = request.Period.Status.ToString();
        command.Parameters.Add("version", NpgsqlDbType.Bigint).Value = 1L;
        await command.ExecuteNonQueryAsync(cancellationToken);
    }

    private static async ValueTask<InitialFiscalPeriodCreatedReceipt> InsertReceiptAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        InitialFiscalPeriodPersistenceRequest request,
        CancellationToken cancellationToken)
    {
        var fingerprint = Convert.FromHexString(request.PayloadFingerprint);
        try
        {
            await using var command = new NpgsqlCommand("""
                INSERT INTO accounting.initial_fiscal_period_receipts
                    (setup_operation_id, installation_id, organization_id, period_id,
                     payload_fingerprint_version, payload_fingerprint)
                VALUES
                    (@setup_operation_id, @installation_id, @organization_id, @period_id,
                     @fingerprint_version, @fingerprint)
                RETURNING created_at_utc;
                """, connection, transaction);
            command.Parameters.Add("setup_operation_id", NpgsqlDbType.Uuid).Value = request.SetupOperationId;
            command.Parameters.Add("installation_id", NpgsqlDbType.Uuid).Value = request.InstallationId;
            command.Parameters.Add("organization_id", NpgsqlDbType.Uuid).Value = request.OrganizationId;
            command.Parameters.Add("period_id", NpgsqlDbType.Uuid).Value = request.Period.PeriodId;
            command.Parameters.Add("fingerprint_version", NpgsqlDbType.Smallint).Value = request.PayloadFingerprintVersion;
            command.Parameters.Add("fingerprint", NpgsqlDbType.Bytea).Value = fingerprint;

            var createdAt = (DateTime)(await command.ExecuteScalarAsync(cancellationToken)
                ?? throw new InvalidOperationException("The Accounting receipt INSERT returned no database timestamp."));
            if (createdAt.Kind != DateTimeKind.Utc)
                throw new InvalidOperationException("The PostgreSQL Accounting receipt timestamp was not returned as UTC.");

            return InitialFiscalPeriodCreatedReceipt.Create(
                request.InstallationId,
                request.SetupOperationId,
                request.OrganizationId,
                request.Period.PeriodId,
                request.PayloadFingerprintVersion,
                request.PayloadFingerprint,
                new DateTimeOffset(createdAt));
        }
        finally
        {
            CryptographicOperations.ZeroMemory(fingerprint);
        }
    }

    private static async ValueTask<InitialFiscalPeriodCreatedReceipt?> ReadReceiptAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction? transaction,
        Guid installationId,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            SELECT setup_operation_id,
                   installation_id,
                   organization_id,
                   period_id,
                   payload_fingerprint_version,
                   payload_fingerprint,
                   created_at_utc
              FROM accounting.initial_fiscal_period_receipts
             WHERE installation_id = @installation_id;
            """, connection, transaction);
        command.Parameters.Add("installation_id", NpgsqlDbType.Uuid).Value = installationId;

        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            return null;

        var setupOperationId = reader.GetGuid(0);
        var storedInstallationId = reader.GetGuid(1);
        var organizationId = reader.GetGuid(2);
        var periodId = reader.GetGuid(3);
        var fingerprintVersion = reader.GetInt16(4);
        var fingerprint = Convert.ToHexString(reader.GetFieldValue<byte[]>(5)).ToLowerInvariant();
        var createdAt = reader.GetDateTime(6);
        if (createdAt.Kind != DateTimeKind.Utc)
            throw new InvalidOperationException("The authoritative Accounting receipt timestamp is not UTC.");

        return InitialFiscalPeriodCreatedReceipt.Create(
            storedInstallationId,
            setupOperationId,
            organizationId,
            periodId,
            fingerprintVersion,
            fingerprint,
            new DateTimeOffset(createdAt));
    }
}
