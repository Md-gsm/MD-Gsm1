using System.Data;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using MDGsm.Accounting.Application;
using Npgsql;
using NpgsqlTypes;

namespace MDGsm.Accounting.Infrastructure;

/// <summary>
/// Writes finalized financial opening-balance documents and their Journal in one
/// Accounting-owned PostgreSQL transaction. It intentionally has no general FE
/// Posting capability and never reads or mutates another module's tables.
/// </summary>
public sealed class PostgresOpeningBalancePersistenceStore : IOpeningBalancePersistenceStore
{
    private const string LockNamespace = "MDGSM.ACCOUNTING.OPENING-BALANCE.LOCK|v1|";
    private readonly NpgsqlDataSource _dataSource;

    public PostgresOpeningBalancePersistenceStore(NpgsqlDataSource dataSource) =>
        _dataSource = dataSource ?? throw new ArgumentNullException(nameof(dataSource));

    public async ValueTask<OpeningBalancePostingResult> CreateAndFinalizeAsync(
        OpeningBalancePersistenceRequest request,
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

            await AcquireLockAsync(connection, transaction, request.IdempotencyKey, cancellationToken);
            await AcquireLockAsync(
                connection,
                transaction,
                "SCOPE|" + request.OrganizationId.ToString("D") + "|" + request.FiscalPeriodId.ToString("D") + "|" + request.DocumentKind,
                cancellationToken);

            var existing = await ReadReceiptAsync(
                connection, transaction, request.IdempotencyKey, request.CommandId, cancellationToken);
            if (existing is not null)
                return ClassifyExistingReceipt(existing, request);

            var period = await ReadAndLockPeriodAsync(connection, transaction, request, cancellationToken);
            if (period is null || !period.IsOpen || request.DocumentDate < period.StartsOn ||
                request.DocumentDate > period.EndsOn)
            {
                return OpeningBalancePostingResult.Failure(
                    OpeningBalancePostingOutcome.PeriodUnavailable,
                    "accounting_opening_balance_period_unavailable");
            }

            if (request.DocumentKind == OpeningBalanceDocumentKind.Opening &&
                await OpeningDocumentExistsAsync(connection, transaction, request, cancellationToken))
            {
                return OpeningBalancePostingResult.Failure(
                    OpeningBalancePostingOutcome.OpeningAlreadyExists,
                    "accounting_opening_balance_already_exists_for_organization_period");
            }

            if (request.DocumentKind == OpeningBalanceDocumentKind.Correction &&
                (request.CorrectionOfDocumentId is null ||
                 !await IsFinalizedDocumentForOrganizationAsync(
                     connection, transaction, request.CorrectionOfDocumentId.Value,
                     request.OrganizationId, cancellationToken)))
            {
                return OpeningBalancePostingResult.Failure(
                    OpeningBalancePostingOutcome.InvalidInput,
                    "accounting_opening_balance_correction_target_not_finalized");
            }

            var accountSnapshots = new Dictionary<string, EligibleAccount>(StringComparer.Ordinal);
            foreach (var line in request.Lines)
            {
                if (!accountSnapshots.TryGetValue(line.AccountCode, out var account))
                {
                    account = await ReadEligibleAccountAsync(
                        connection, transaction, line.AccountCode, cancellationToken);
                    if (account is null)
                    {
                        return OpeningBalancePostingResult.Failure(
                            OpeningBalancePostingOutcome.AccountNotEligible,
                            "accounting_opening_balance_account_not_explicitly_eligible");
                    }
                    accountSnapshots.Add(line.AccountCode, account);
                }

                var side = line.Side == OpeningBalanceLineSide.Debit ? "DEBIT" : "CREDIT";
                if (account.NormalSide is not "EITHER" && !string.Equals(account.NormalSide, side, StringComparison.Ordinal))
                {
                    return OpeningBalancePostingResult.Failure(
                        OpeningBalancePostingOutcome.AccountNotEligible,
                        "accounting_opening_balance_account_side_not_eligible");
                }
            }

            var documentId = Guid.CreateVersion7();
            var journalId = Guid.CreateVersion7();
            var createdAuditIntentId = Guid.CreateVersion7();
            var finalizedAuditIntentId = Guid.CreateVersion7();

            await InsertOutboxEventAsync(
                connection, transaction, createdAuditIntentId, documentId,
                "OpeningBalanceDocumentCreated", 1, request, cancellationToken);
            await InsertOutboxEventAsync(
                connection, transaction, finalizedAuditIntentId, documentId,
                request.DocumentKind == OpeningBalanceDocumentKind.Correction
                    ? "OpeningBalanceDocumentCorrected"
                    : "OpeningBalanceDocumentFinalized",
                2, request, cancellationToken);

            await InsertDocumentAsync(
                connection, transaction, request, documentId, createdAuditIntentId, cancellationToken);

            var documentLineIds = new Guid[request.Lines.Count];
            for (var index = 0; index < request.Lines.Count; index++)
            {
                var line = request.Lines[index];
                var account = accountSnapshots[line.AccountCode];
                var lineId = Guid.CreateVersion7();
                documentLineIds[index] = lineId;
                await InsertDocumentLineAsync(
                    connection, transaction, documentId, lineId, line, index + 1, account, cancellationToken);
            }

            await InsertJournalAsync(
                connection, transaction, request, documentId, journalId,
                createdAuditIntentId, cancellationToken);

            for (var index = 0; index < request.Lines.Count; index++)
            {
                var line = request.Lines[index];
                var account = accountSnapshots[line.AccountCode];
                await InsertJournalLineAsync(
                    connection, transaction, journalId, documentLineIds[index],
                    line, index + 1, account, cancellationToken);
            }

            await FinalizeJournalAsync(
                connection, transaction, journalId, request.ActorReference,
                finalizedAuditIntentId, cancellationToken);
            await FinalizeDocumentAsync(
                connection, transaction, documentId, request.ActorReference,
                finalizedAuditIntentId, cancellationToken);
            await InsertReceiptAsync(
                connection, transaction, request, documentId, cancellationToken);

            // Once COMMIT is sent, an exception is an unknown outcome, not proof of rollback.
            commitAttempted = true;
            await transaction.CommitAsync(cancellationToken);

            return OpeningBalancePostingResult.Success(
                OpeningBalancePostingOutcome.Created,
                documentId,
                journalId,
                request.CommandId);
        }
        catch (PostgresException exception) when (exception.SqlState == "23505")
        {
            return await ReconcileAsync(request, CancellationToken.None);
        }
        catch (OperationCanceledException) when (!commitAttempted)
        {
            throw;
        }
        catch (Exception) when (commitAttempted)
        {
            return await ReconcileAsync(request, CancellationToken.None);
        }
        catch (Exception)
        {
            return OpeningBalancePostingResult.Failure(
                OpeningBalancePostingOutcome.Unavailable,
                "accounting_opening_balance_postgres_write_unavailable");
        }
    }

    private async ValueTask<OpeningBalancePostingResult> ReconcileAsync(
        OpeningBalancePersistenceRequest request,
        CancellationToken cancellationToken)
    {
        try
        {
            await using var connection = await _dataSource.OpenConnectionAsync(cancellationToken);
            var receipt = await ReadReceiptAsync(
                connection, transaction: null, request.IdempotencyKey, request.CommandId, cancellationToken);
            if (receipt is not null)
                return ClassifyExistingReceipt(receipt, request);

            if (request.DocumentKind == OpeningBalanceDocumentKind.Opening &&
                await OpeningDocumentExistsAsync(connection, transaction: null, request, cancellationToken))
            {
                return OpeningBalancePostingResult.Failure(
                    OpeningBalancePostingOutcome.OpeningAlreadyExists,
                    "accounting_opening_balance_already_exists_for_organization_period");
            }

            return OpeningBalancePostingResult.Failure(
                OpeningBalancePostingOutcome.RecoveryRequired,
                "accounting_opening_balance_commit_outcome_unproven");
        }
        catch (Exception)
        {
            return OpeningBalancePostingResult.Failure(
                OpeningBalancePostingOutcome.RecoveryRequired,
                "accounting_opening_balance_receipt_reconciliation_unavailable");
        }
    }

    private static OpeningBalancePostingResult ClassifyExistingReceipt(
        CommittedReceipt existing,
        OpeningBalancePersistenceRequest request)
    {
        if (existing.CommandId == request.CommandId &&
            string.Equals(existing.IdempotencyKey, request.IdempotencyKey, StringComparison.Ordinal) &&
            string.Equals(existing.PayloadSha256, request.PayloadSha256, StringComparison.Ordinal))
        {
            return OpeningBalancePostingResult.Success(
                OpeningBalancePostingOutcome.Replayed,
                existing.DocumentId,
                existing.JournalId,
                existing.CommandId);
        }

        return OpeningBalancePostingResult.Failure(
            OpeningBalancePostingOutcome.IdempotencyConflict,
            "accounting_opening_balance_idempotency_payload_conflict");
    }

    private static async ValueTask AcquireLockAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        string lockSubject,
        CancellationToken cancellationToken)
    {
        var canonical = LockNamespace + lockSubject;
        var digest = SHA256.HashData(Encoding.UTF8.GetBytes(canonical));
        var lockKey = System.Buffers.Binary.BinaryPrimitives.ReadInt64BigEndian(digest);
        CryptographicOperations.ZeroMemory(digest);

        await using var command = new NpgsqlCommand("SELECT pg_advisory_xact_lock(@lock_key);", connection, transaction);
        command.Parameters.Add("lock_key", NpgsqlDbType.Bigint).Value = lockKey;
        await command.ExecuteScalarAsync(cancellationToken);
    }

    private static async ValueTask<LockedPeriod?> ReadAndLockPeriodAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        OpeningBalancePersistenceRequest request,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            SELECT organization_id, starts_on, ends_on, status
              FROM accounting.fiscal_periods
             WHERE period_id=@period_id
             FOR UPDATE;
            """, connection, transaction);
        command.Parameters.Add("period_id", NpgsqlDbType.Uuid).Value = request.FiscalPeriodId;
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            return null;
        var organizationId = reader.GetGuid(0);
        var startsOn = reader.GetFieldValue<DateOnly>(1);
        var endsOn = reader.GetFieldValue<DateOnly>(2);
        var status = reader.GetString(3);
        if (organizationId != request.OrganizationId)
            return null;
        return new LockedPeriod(startsOn, endsOn, string.Equals(status, "Open", StringComparison.Ordinal));
    }

    private static async ValueTask<bool> OpeningDocumentExistsAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction? transaction,
        OpeningBalancePersistenceRequest request,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            SELECT EXISTS (
                SELECT 1 FROM accounting.opening_balance_documents
                 WHERE organization_id=@organization_id
                   AND fiscal_period_id=@period_id
                   AND document_kind='OPENING'
            );
            """, connection, transaction);
        command.Parameters.Add("organization_id", NpgsqlDbType.Uuid).Value = request.OrganizationId;
        command.Parameters.Add("period_id", NpgsqlDbType.Uuid).Value = request.FiscalPeriodId;
        return (bool)(await command.ExecuteScalarAsync(cancellationToken) ?? false);
    }

    private static async ValueTask<bool> IsFinalizedDocumentForOrganizationAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        Guid documentId,
        Guid organizationId,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            SELECT EXISTS (
                SELECT 1 FROM accounting.opening_balance_documents
                 WHERE document_id=@document_id
                   AND organization_id=@organization_id
                   AND status='FINALIZED'
            );
            """, connection, transaction);
        command.Parameters.Add("document_id", NpgsqlDbType.Uuid).Value = documentId;
        command.Parameters.Add("organization_id", NpgsqlDbType.Uuid).Value = organizationId;
        return (bool)(await command.ExecuteScalarAsync(cancellationToken) ?? false);
    }

    private static async ValueTask<EligibleAccount?> ReadEligibleAccountAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        string accountCode,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            SELECT r.account_id,
                   d.definition_version,
                   e.opening_normal_side,
                   to_jsonb(d)::text
              FROM accounting.opening_balance_account_eligibility e
              JOIN accounting.coa_account_registry r
                ON r.account_code=e.account_code AND r.record_kind='ACCOUNT'
              JOIN accounting.coa_account_definitions d
                ON d.account_code=e.account_code
               AND d.definition_version=e.account_definition_version
             WHERE e.account_code=@account_code
               AND e.disposition='ALLOW'
               AND d.account_status='ACTIVE'
               AND d.definition_version=(
                   SELECT max(current_definition.definition_version)
                     FROM accounting.coa_account_definitions current_definition
                    WHERE current_definition.account_code=e.account_code
               )
               AND e.eligibility_version=(
                   SELECT max(current_eligibility.eligibility_version)
                     FROM accounting.opening_balance_account_eligibility current_eligibility
                    WHERE current_eligibility.account_code=e.account_code
                      AND current_eligibility.account_definition_version=e.account_definition_version
               )
               AND EXISTS (
                   SELECT 1 FROM accounting.coa_current_account_tree node
                    WHERE node.node_kind='ACCOUNT'
                      AND node.account_code=e.account_code
                      AND node.has_children IS FALSE
               )
             FOR KEY SHARE OF e, r, d;
            """, connection, transaction);
        command.Parameters.Add("account_code", NpgsqlDbType.Varchar).Value = accountCode;

        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            return null;
        return new EligibleAccount(
            reader.GetGuid(0),
            reader.GetInt32(1),
            reader.GetString(2),
            reader.GetString(3));
    }

    private static async ValueTask InsertOutboxEventAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        Guid eventId,
        Guid documentId,
        string eventType,
        long aggregateVersion,
        OpeningBalancePersistenceRequest request,
        CancellationToken cancellationToken)
    {
        var payload = JsonSerializer.Serialize(new
        {
            eventId,
            eventType,
            aggregateId = documentId,
            aggregateVersion,
            organizationId = request.OrganizationId,
            fiscalPeriodId = request.FiscalPeriodId,
            documentKind = request.DocumentKind.ToString().ToUpperInvariant(),
            commandId = request.CommandId
        });

        await using (var command = new NpgsqlCommand("""
            INSERT INTO accounting.audit_outbox_events
                (event_id,event_type,aggregate_id,aggregate_version,actor_reference,correlation_reference,payload)
            VALUES
                (@event_id,@event_type,@aggregate_id,@aggregate_version,@actor,@correlation,@payload);
            """, connection, transaction))
        {
            command.Parameters.Add("event_id", NpgsqlDbType.Uuid).Value = eventId;
            command.Parameters.Add("event_type", NpgsqlDbType.Text).Value = eventType;
            command.Parameters.Add("aggregate_id", NpgsqlDbType.Uuid).Value = documentId;
            command.Parameters.Add("aggregate_version", NpgsqlDbType.Bigint).Value = aggregateVersion;
            command.Parameters.Add("actor", NpgsqlDbType.Text).Value = request.ActorReference;
            command.Parameters.Add("correlation", NpgsqlDbType.Text).Value = request.AuditCorrelationReference;
            command.Parameters.Add("payload", NpgsqlDbType.Jsonb).Value = payload;
            await command.ExecuteNonQueryAsync(cancellationToken);
        }

        await using (var delivery = new NpgsqlCommand("""
            INSERT INTO accounting.audit_outbox_delivery(event_id,delivery_status,attempt_count)
            VALUES (@event_id,'PENDING',0);
            """, connection, transaction))
        {
            delivery.Parameters.Add("event_id", NpgsqlDbType.Uuid).Value = eventId;
            await delivery.ExecuteNonQueryAsync(cancellationToken);
        }
    }

    private static async ValueTask InsertDocumentAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        OpeningBalancePersistenceRequest request,
        Guid documentId,
        Guid createdAuditIntentId,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            INSERT INTO accounting.opening_balance_documents
                (document_id,organization_id,fiscal_period_id,document_kind,document_date,
                 source_document_reference,status,correction_of_document_id,created_by,created_audit_intent_id)
            VALUES
                (@document_id,@organization_id,@period_id,@kind,@document_date,
                 @source_reference,'DRAFT',@correction_of_document_id,@actor,@created_audit_intent_id);
            """, connection, transaction);
        command.Parameters.Add("document_id", NpgsqlDbType.Uuid).Value = documentId;
        command.Parameters.Add("organization_id", NpgsqlDbType.Uuid).Value = request.OrganizationId;
        command.Parameters.Add("period_id", NpgsqlDbType.Uuid).Value = request.FiscalPeriodId;
        command.Parameters.Add("kind", NpgsqlDbType.Text).Value = request.DocumentKind == OpeningBalanceDocumentKind.Opening ? "OPENING" : "CORRECTION";
        command.Parameters.Add("document_date", NpgsqlDbType.Date).Value = request.DocumentDate;
        command.Parameters.Add("source_reference", NpgsqlDbType.Text).Value = request.SourceDocumentReference;
        command.Parameters.Add("correction_of_document_id", NpgsqlDbType.Uuid).Value = request.CorrectionOfDocumentId is null
            ? DBNull.Value
            : request.CorrectionOfDocumentId.Value;
        command.Parameters.Add("actor", NpgsqlDbType.Text).Value = request.ActorReference;
        command.Parameters.Add("created_audit_intent_id", NpgsqlDbType.Uuid).Value = createdAuditIntentId;
        await command.ExecuteNonQueryAsync(cancellationToken);
    }

    private static async ValueTask InsertDocumentLineAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        Guid documentId,
        Guid lineId,
        OpeningBalancePersistenceLine line,
        int lineNumber,
        EligibleAccount account,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            INSERT INTO accounting.opening_balance_document_lines
                (document_line_id,document_id,line_number,account_code,account_id,
                 account_definition_version,account_definition_snapshot,balance_side,amount_irr,
                 source_balance_reference,dimensions)
            VALUES
                (@line_id,@document_id,@line_number,@account_code,@account_id,
                 @definition_version,@snapshot::jsonb,@side,@amount,
                 @source_reference,@dimensions::jsonb);
            """, connection, transaction);
        command.Parameters.Add("line_id", NpgsqlDbType.Uuid).Value = lineId;
        command.Parameters.Add("document_id", NpgsqlDbType.Uuid).Value = documentId;
        command.Parameters.Add("line_number", NpgsqlDbType.Integer).Value = lineNumber;
        command.Parameters.Add("account_code", NpgsqlDbType.Varchar).Value = line.AccountCode;
        command.Parameters.Add("account_id", NpgsqlDbType.Uuid).Value = account.AccountId;
        command.Parameters.Add("definition_version", NpgsqlDbType.Integer).Value = account.DefinitionVersion;
        command.Parameters.Add("snapshot", NpgsqlDbType.Text).Value = account.DefinitionSnapshotJson;
        command.Parameters.Add("side", NpgsqlDbType.Text).Value = line.Side == OpeningBalanceLineSide.Debit ? "DEBIT" : "CREDIT";
        command.Parameters.Add("amount", NpgsqlDbType.Bigint).Value = line.AmountIrr;
        command.Parameters.Add("source_reference", NpgsqlDbType.Text).Value = line.SourceBalanceReference;
        command.Parameters.Add("dimensions", NpgsqlDbType.Text).Value = line.DimensionsJson is null
            ? DBNull.Value
            : line.DimensionsJson;
        await command.ExecuteNonQueryAsync(cancellationToken);
    }

    private static async ValueTask InsertJournalAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        OpeningBalancePersistenceRequest request,
        Guid documentId,
        Guid journalId,
        Guid createdAuditIntentId,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            INSERT INTO accounting.journals
                (journal_id,source_document_id,organization_id,fiscal_period_id,journal_date,journal_kind,
                 idempotency_key,payload_sha256,status,created_by,created_audit_intent_id)
            VALUES
                (@journal_id,@document_id,@organization_id,@period_id,@journal_date,@kind,
                 @idempotency_key,@payload_sha256,'DRAFT',@actor,@created_audit_intent_id);
            """, connection, transaction);
        command.Parameters.Add("journal_id", NpgsqlDbType.Uuid).Value = journalId;
        command.Parameters.Add("document_id", NpgsqlDbType.Uuid).Value = documentId;
        command.Parameters.Add("organization_id", NpgsqlDbType.Uuid).Value = request.OrganizationId;
        command.Parameters.Add("period_id", NpgsqlDbType.Uuid).Value = request.FiscalPeriodId;
        command.Parameters.Add("journal_date", NpgsqlDbType.Date).Value = request.DocumentDate;
        command.Parameters.Add("kind", NpgsqlDbType.Text).Value = request.DocumentKind == OpeningBalanceDocumentKind.Opening ? "OPENING" : "CORRECTION";
        command.Parameters.Add("idempotency_key", NpgsqlDbType.Text).Value = request.IdempotencyKey;
        command.Parameters.Add("payload_sha256", NpgsqlDbType.Text).Value = request.PayloadSha256;
        command.Parameters.Add("actor", NpgsqlDbType.Text).Value = request.ActorReference;
        command.Parameters.Add("created_audit_intent_id", NpgsqlDbType.Uuid).Value = createdAuditIntentId;
        await command.ExecuteNonQueryAsync(cancellationToken);
    }

    private static async ValueTask InsertJournalLineAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        Guid journalId,
        Guid documentLineId,
        OpeningBalancePersistenceLine line,
        int lineNumber,
        EligibleAccount account,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            INSERT INTO accounting.journal_lines
                (journal_line_id,journal_id,source_document_line_id,line_number,account_code,account_id,
                 account_definition_version,account_definition_snapshot,debit_irr,credit_irr,dimensions)
            VALUES
                (@line_id,@journal_id,@source_line_id,@line_number,@account_code,@account_id,
                 @definition_version,@snapshot::jsonb,@debit,@credit,@dimensions::jsonb);
            """, connection, transaction);
        command.Parameters.Add("line_id", NpgsqlDbType.Uuid).Value = Guid.CreateVersion7();
        command.Parameters.Add("journal_id", NpgsqlDbType.Uuid).Value = journalId;
        command.Parameters.Add("source_line_id", NpgsqlDbType.Uuid).Value = documentLineId;
        command.Parameters.Add("line_number", NpgsqlDbType.Integer).Value = lineNumber;
        command.Parameters.Add("account_code", NpgsqlDbType.Varchar).Value = line.AccountCode;
        command.Parameters.Add("account_id", NpgsqlDbType.Uuid).Value = account.AccountId;
        command.Parameters.Add("definition_version", NpgsqlDbType.Integer).Value = account.DefinitionVersion;
        command.Parameters.Add("snapshot", NpgsqlDbType.Text).Value = account.DefinitionSnapshotJson;
        command.Parameters.Add("debit", NpgsqlDbType.Bigint).Value =
            line.Side == OpeningBalanceLineSide.Debit ? line.AmountIrr : 0L;
        command.Parameters.Add("credit", NpgsqlDbType.Bigint).Value =
            line.Side == OpeningBalanceLineSide.Credit ? line.AmountIrr : 0L;
        command.Parameters.Add("dimensions", NpgsqlDbType.Text).Value = line.DimensionsJson is null
            ? DBNull.Value
            : line.DimensionsJson;
        await command.ExecuteNonQueryAsync(cancellationToken);
    }

    private static async ValueTask FinalizeJournalAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        Guid journalId,
        string actor,
        Guid auditIntentId,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            UPDATE accounting.journals
               SET status='FINALIZED', finalized_by=@actor,
                   finalized_at_utc=clock_timestamp(),
                   finalized_audit_intent_id=@audit_intent_id,
                   version=version+1
             WHERE journal_id=@journal_id AND status='DRAFT';
            """, connection, transaction);
        command.Parameters.Add("journal_id", NpgsqlDbType.Uuid).Value = journalId;
        command.Parameters.Add("actor", NpgsqlDbType.Text).Value = actor;
        command.Parameters.Add("audit_intent_id", NpgsqlDbType.Uuid).Value = auditIntentId;
        if (await command.ExecuteNonQueryAsync(cancellationToken) != 1)
            throw new InvalidOperationException("The opening-balance Journal could not be finalized exactly once.");
    }

    private static async ValueTask FinalizeDocumentAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        Guid documentId,
        string actor,
        Guid auditIntentId,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            UPDATE accounting.opening_balance_documents
               SET status='FINALIZED', finalized_by=@actor,
                   finalized_at_utc=clock_timestamp(),
                   finalized_audit_intent_id=@audit_intent_id,
                   version=version+1
             WHERE document_id=@document_id AND status='DRAFT';
            """, connection, transaction);
        command.Parameters.Add("document_id", NpgsqlDbType.Uuid).Value = documentId;
        command.Parameters.Add("actor", NpgsqlDbType.Text).Value = actor;
        command.Parameters.Add("audit_intent_id", NpgsqlDbType.Uuid).Value = auditIntentId;
        if (await command.ExecuteNonQueryAsync(cancellationToken) != 1)
            throw new InvalidOperationException("The opening-balance document could not be finalized exactly once.");
    }

    private static async ValueTask InsertReceiptAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        OpeningBalancePersistenceRequest request,
        Guid documentId,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            INSERT INTO accounting.opening_balance_command_receipts
                (idempotency_key,command_id,document_id,payload_sha256)
            VALUES (@idempotency_key,@command_id,@document_id,@payload_sha256);
            """, connection, transaction);
        command.Parameters.Add("idempotency_key", NpgsqlDbType.Text).Value = request.IdempotencyKey;
        command.Parameters.Add("command_id", NpgsqlDbType.Uuid).Value = request.CommandId;
        command.Parameters.Add("document_id", NpgsqlDbType.Uuid).Value = documentId;
        command.Parameters.Add("payload_sha256", NpgsqlDbType.Text).Value = request.PayloadSha256;
        await command.ExecuteNonQueryAsync(cancellationToken);
    }

    private static async ValueTask<CommittedReceipt?> ReadReceiptAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction? transaction,
        string idempotencyKey,
        Guid commandId,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            SELECT receipt.command_id,receipt.document_id,journal.journal_id,
                   receipt.idempotency_key,receipt.payload_sha256
              FROM accounting.opening_balance_command_receipts receipt
              JOIN accounting.journals journal
                ON journal.source_document_id=receipt.document_id
             WHERE receipt.idempotency_key=@idempotency_key
                OR receipt.command_id=@command_id
             LIMIT 1;
            """, connection, transaction);
        command.Parameters.Add("idempotency_key", NpgsqlDbType.Text).Value = idempotencyKey;
        command.Parameters.Add("command_id", NpgsqlDbType.Uuid).Value = commandId;

        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            return null;
        return new CommittedReceipt(
            reader.GetGuid(0),
            reader.GetGuid(1),
            reader.GetGuid(2),
            reader.GetString(3).Trim(),
            reader.GetString(4).Trim());
    }

    private sealed record LockedPeriod(DateOnly StartsOn, DateOnly EndsOn, bool IsOpen);
    private sealed record EligibleAccount(Guid AccountId, int DefinitionVersion, string NormalSide, string DefinitionSnapshotJson);
    private sealed record CommittedReceipt(Guid CommandId, Guid DocumentId, Guid JournalId, string IdempotencyKey, string PayloadSha256);
}
