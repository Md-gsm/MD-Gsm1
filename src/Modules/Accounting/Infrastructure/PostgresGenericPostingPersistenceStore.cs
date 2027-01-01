using System.Data;
using System.Numerics;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using MDGsm.Accounting.Application;
using MDGsm.Accounting.Domain;
using Npgsql;
using NpgsqlTypes;

namespace MDGsm.Accounting.Infrastructure;

/// <summary>
/// Persists the generic Posting flow onto the same accounting.journals and
/// accounting.journal_lines used by Opening Balance. All writes, audit intents,
/// Outbox delivery state, immutable history and receipt commit in one transaction.
/// </summary>
public sealed class PostgresGenericPostingPersistenceStore : IGenericPostingPersistenceStore
{
    private const string LockNamespace = "MDGSM.ACCOUNTING.GENERAL-POSTING.LOCK|v1|";
    private readonly NpgsqlDataSource _dataSource;

    public PostgresGenericPostingPersistenceStore(NpgsqlDataSource dataSource) =>
        _dataSource = dataSource ?? throw new ArgumentNullException(nameof(dataSource));

    public async ValueTask<GenericPostingResult> PersistAsync(
        GenericPostingPersistenceRequest request,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(request);
        cancellationToken.ThrowIfCancellationRequested();

        if (!IsRequestWellFormed(request))
            return GenericPostingResult.Failure(
                GenericPostingOutcome.SourceEventRejected,
                "accounting_posting_persistence_request_invalid");

        var commitAttempted = false;
        try
        {
            await using var connection = await _dataSource.OpenConnectionAsync(cancellationToken);
            await using var transaction = await connection.BeginTransactionAsync(
                IsolationLevel.ReadCommitted, cancellationToken);

            await AcquireLockAsync(connection, transaction, request.Identity.IdempotencyKey, cancellationToken);

            var replay = await ReadExistingReceiptAsync(
                connection, transaction, request.Identity.IdempotencyKey, request.PayloadSha256, request.Identity,
                cancellationToken);
            if (replay is not null)
                return replay;

            var period = await ReadAndLockPeriodAsync(
                connection, transaction, request.SourceEvent.OrganizationId,
                request.SourceEvent.FiscalPeriodId, request.SourceEvent.EffectiveDate, cancellationToken);
            if (!period)
                return GenericPostingResult.Failure(
                    GenericPostingOutcome.PostingBlocked,
                    "accounting_posting_persistence_fiscal_period_unavailable");

            var rule = await ReadAndLockAcceptedRuleAsync(connection, transaction, request, cancellationToken);
            if (!rule)
                return GenericPostingResult.Failure(
                    GenericPostingOutcome.PostingBlocked,
                    "accounting_posting_persistence_accepted_rule_changed");

            if (!await IsSourceModuleActiveAsync(connection, transaction, request, cancellationToken))
                return GenericPostingResult.Failure(
                    GenericPostingOutcome.SourceEventRejected,
                    "accounting_posting_persistence_source_module_not_active");

            var taxMatrix = await ValidateAndLockTaxMatrixAsync(connection, transaction, request, cancellationToken);
            if (!taxMatrix)
                return GenericPostingResult.Failure(
                    GenericPostingOutcome.PostingBlocked,
                    "accounting_posting_persistence_tax_matrix_changed");

            var accountSnapshots = new Dictionary<string, LockedAccount>(StringComparer.Ordinal);
            foreach (var line in request.Lines)
            {
                if (!accountSnapshots.TryGetValue(line.AccountCode, out var account))
                {
                    account = await ReadAndLockAccountAsync(
                        connection, transaction, line.AccountCode, request.SourceEvent.FinancialEventId,
                        request.SourceEvent.EffectiveDate, cancellationToken);

                    if (account is null)
                        return GenericPostingResult.Failure(
                            GenericPostingOutcome.PostingBlocked,
                            "accounting_posting_persistence_account_not_explicitly_postable");

                    accountSnapshots.Add(line.AccountCode, account);
                }

                var lineSide = line.Side == PostingRuleLineSide.Debit ? "DEBIT" : "CREDIT";
                if (account.NormalBalance is not "EITHER" &&
                    !string.Equals(account.NormalBalance, lineSide, StringComparison.Ordinal))
                {
                    return GenericPostingResult.Failure(
                        GenericPostingOutcome.PostingBlocked,
                        "accounting_posting_persistence_account_normal_balance_mismatch");
                }
            }

            var journalId = Guid.CreateVersion7();
            var receiptId = Guid.CreateVersion7();
            var createdAuditId = Guid.CreateVersion7();
            var finalizedAuditId = Guid.CreateVersion7();
            var now = DateTimeOffset.UtcNow;

            var identityJson = SerializeIdentity(request.Identity);
            var ruleJson = PostgresPostingRuleCatalog.SerializeCanonical(request.AcceptedRule);
            var sourceEventJson = PostgresPostingRuleCatalog.SerializeCanonical(request.SourceEvent);
            var taxMatrixJson = request.TaxMatrix is null
                ? null
                : PostgresPostingRuleCatalog.SerializeCanonical(request.TaxMatrix);
            var coaSnapshotJson = SerializeCoaSnapshot(accountSnapshots);
            var eventHash = request.SourceEvent.PayloadSha256;

            await InsertOutboxEventAsync(
                connection, transaction, createdAuditId, journalId,
                "GeneralPostingJournalCreated", 1, request, cancellationToken);
            await InsertOutboxEventAsync(
                connection, transaction, finalizedAuditId, journalId,
                "GeneralPostingJournalFinalized", 2, request, cancellationToken);

            await InsertJournalDraftAsync(
                connection, transaction, request, journalId, receiptId, createdAuditId,
                identityJson, ruleJson, sourceEventJson, taxMatrixJson, coaSnapshotJson, eventHash,
                cancellationToken);

            var orderedLines = request.Lines.OrderBy(line => line.Sequence).ToArray();
            for (var index = 0; index < orderedLines.Length; index++)
            {
                var line = orderedLines[index];
                var account = accountSnapshots[line.AccountCode];
                var ruleLine = request.AcceptedRule.Lines.Single(item => item.Sequence == line.Sequence);
                var ruleLineJson = PostgresPostingRuleCatalog.SerializeCanonical(ruleLine);
                var amountBasisJson = CreateAmountBasisSnapshot(ruleLine, request.SourceEvent, request.TaxMatrix, line.AmountIrr);

                await InsertJournalLineAsync(
                    connection, transaction, journalId, line, index + 1,
                    account, ruleLineJson, amountBasisJson, request.SourceEvent, cancellationToken);
            }

            await InsertReceiptAsync(
                connection, transaction, request, journalId, receiptId, identityJson, cancellationToken);

            await FinalizeJournalAsync(
                connection, transaction, journalId, receiptId, request.SourceEvent.ActorReference,
                finalizedAuditId, cancellationToken);

            await InsertHistoryAsync(
                connection, transaction, Guid.CreateVersion7(), journalId, "CREATED",
                null, "DRAFT", 1, request.SourceEvent.ActorReference,
                "Generic source event validated and accepted by the Accounting Posting boundary.",
                createdAuditId, now, cancellationToken);
            await InsertHistoryAsync(
                connection, transaction, Guid.CreateVersion7(), journalId, "FINALIZED",
                "DRAFT", "FINALIZED", 2, request.SourceEvent.ActorReference,
                "Balanced Journal finalized atomically with source receipt and AuditIntent/Outbox.",
                finalizedAuditId, now, cancellationToken);

            // Once COMMIT is sent, an exception or cancellation is an unknown outcome.
            commitAttempted = true;
            await transaction.CommitAsync(cancellationToken);

            return GenericPostingResult.Success(GenericPostingOutcome.Created, journalId, receiptId);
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
            return GenericPostingResult.Failure(
                GenericPostingOutcome.Unavailable,
                "accounting_posting_postgres_write_unavailable");
        }
    }

    private async ValueTask<GenericPostingResult?> ReadExistingReceiptAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction? transaction,
        string idempotencyKey,
        string payloadSha256,
        PostingIdentity identity,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            SELECT receipt.receipt_id,receipt.journal_id,receipt.idempotency_key,
                   receipt.payload_sha256,receipt.posting_identity
              FROM accounting.posting_command_receipts receipt
             WHERE receipt.idempotency_key=@idempotency_key
                OR receipt.posting_identity=@posting_identity::jsonb
             LIMIT 2;
            """, connection, transaction);
        command.Parameters.Add("idempotency_key", NpgsqlDbType.Char).Value = idempotencyKey;
        command.Parameters.Add("posting_identity", NpgsqlDbType.Jsonb).Value = SerializeIdentity(identity);

        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            return null;

        var receiptId = reader.GetGuid(0);
        var journalId = reader.GetGuid(1);
        var existingKey = reader.GetString(2).Trim();
        var existingHash = reader.GetString(3).Trim();
        var existingIdentity = reader.GetFieldValue<JsonDocument>(4).RootElement.Clone();

        if (await reader.ReadAsync(cancellationToken))
            return GenericPostingResult.Failure(
                GenericPostingOutcome.IdempotencyConflict,
                "accounting_posting_existing_source_identity_is_ambiguous");

        using var requestedDocument = JsonDocument.Parse(SerializeIdentity(identity));
        if (string.Equals(existingKey, idempotencyKey, StringComparison.Ordinal) &&
            string.Equals(existingHash, payloadSha256, StringComparison.Ordinal) &&
            JsonEquals(existingIdentity, requestedDocument.RootElement))
        {
            return GenericPostingResult.Success(GenericPostingOutcome.Replayed, journalId, receiptId);
        }

        return GenericPostingResult.Failure(
            GenericPostingOutcome.IdempotencyConflict,
            "accounting_posting_idempotency_payload_conflict");
    }

    private async ValueTask<GenericPostingResult> ReconcileAsync(
        GenericPostingPersistenceRequest request,
        CancellationToken cancellationToken)
    {
        try
        {
            await using var connection = await _dataSource.OpenConnectionAsync(cancellationToken);
            var result = await ReadExistingReceiptAsync(
                connection, transaction: null, request.Identity.IdempotencyKey,
                request.PayloadSha256, request.Identity, cancellationToken);

            return result ?? GenericPostingResult.Failure(
                GenericPostingOutcome.RecoveryRequired,
                "accounting_posting_commit_outcome_unproven");
        }
        catch (Exception)
        {
            return GenericPostingResult.Failure(
                GenericPostingOutcome.RecoveryRequired,
                "accounting_posting_receipt_reconciliation_unavailable");
        }
    }

    private static async ValueTask AcquireLockAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        string idempotencyKey,
        CancellationToken cancellationToken)
    {
        var digest = SHA256.HashData(Encoding.UTF8.GetBytes(LockNamespace + idempotencyKey));
        var lockKey = System.Buffers.Binary.BinaryPrimitives.ReadInt64BigEndian(digest);
        CryptographicOperations.ZeroMemory(digest);
        await using var command = new NpgsqlCommand("SELECT pg_advisory_xact_lock(@lock_key);", connection, transaction);
        command.Parameters.Add("lock_key", NpgsqlDbType.Bigint).Value = lockKey;
        await command.ExecuteScalarAsync(cancellationToken);
    }

    private static async ValueTask<bool> ReadAndLockPeriodAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        Guid organizationId,
        Guid periodId,
        DateOnly effectiveDate,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            SELECT status
              FROM accounting.fiscal_periods
             WHERE organization_id=@organization_id
               AND period_id=@period_id
               AND starts_on<=@effective_date
               AND ends_on>=@effective_date
             FOR UPDATE;
            """, connection, transaction);
        command.Parameters.Add("organization_id", NpgsqlDbType.Uuid).Value = organizationId;
        command.Parameters.Add("period_id", NpgsqlDbType.Uuid).Value = periodId;
        command.Parameters.Add("effective_date", NpgsqlDbType.Date).Value = effectiveDate;
        var status = await command.ExecuteScalarAsync(cancellationToken);
        return string.Equals(status as string, "Open", StringComparison.Ordinal);
    }

    private static async ValueTask<bool> ReadAndLockAcceptedRuleAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        GenericPostingPersistenceRequest request,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            SELECT r.rule_definition::text,r.rule_sha256,r.status,
                   r.source_module,r.source_event_type,r.rule_version
              FROM accounting.posting_rule_versions r
              JOIN accounting.posting_source_module_registry m
                ON m.source_module=r.source_module
               AND m.source_event_type=r.source_event_type
               AND m.validator_version=r.validator_version
               AND m.status='ACTIVE'
             WHERE r.financial_event_id=@financial_event_id
               AND r.rule_version=@rule_version
             FOR SHARE OF r,m;
            """, connection, transaction);
        command.Parameters.Add("financial_event_id", NpgsqlDbType.Varchar).Value = request.SourceEvent.FinancialEventId;
        command.Parameters.Add("rule_version", NpgsqlDbType.Integer).Value = request.AcceptedRule.Version;
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            return false;

        var definition = reader.GetString(0);
        var hash = reader.GetString(1).Trim();
        var status = reader.GetString(2);
        var sourceModule = reader.GetString(3);
        var sourceEventType = reader.GetString(4);
        var version = reader.GetInt32(5);
        if (await reader.ReadAsync(cancellationToken))
            return false;

        var canonicalHash = PostgresPostingRuleCatalog.CanonicalJsonSha256(definition);
        return status == "ACCEPTED" &&
               version == request.AcceptedRule.Version &&
               string.Equals(hash, RuleHash(request.AcceptedRule), StringComparison.Ordinal) &&
               string.Equals(canonicalHash, hash, StringComparison.Ordinal) &&
               string.Equals(sourceModule, request.SourceEvent.SourceModule, StringComparison.Ordinal) &&
               string.Equals(sourceEventType, request.SourceEvent.SourceEventType, StringComparison.Ordinal) &&
               request.AcceptedRule.IsExecutableOn(request.SourceEvent.EffectiveDate);
    }

    private static async ValueTask<bool> IsSourceModuleActiveAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        GenericPostingPersistenceRequest request,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            SELECT EXISTS (
                SELECT 1 FROM accounting.posting_source_module_registry
                 WHERE source_module=@source_module
                   AND source_event_type=@source_event_type
                   AND status='ACTIVE'
            );
            """, connection, transaction);
        command.Parameters.Add("source_module", NpgsqlDbType.Text).Value = request.SourceEvent.SourceModule;
        command.Parameters.Add("source_event_type", NpgsqlDbType.Text).Value = request.SourceEvent.SourceEventType;
        return (bool)(await command.ExecuteScalarAsync(cancellationToken) ?? false);
    }

    private static async ValueTask<bool> ValidateAndLockTaxMatrixAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        GenericPostingPersistenceRequest request,
        CancellationToken cancellationToken)
    {
        var needsTax = request.AcceptedRule.CreatesTaxLine ||
            request.AcceptedRule.Lines.Any(line =>
                string.Equals(line.ConditionId, "IF_TAX_APPLICABLE", StringComparison.Ordinal) ||
                string.Equals(line.AmountBasis, "TAX_AMOUNT", StringComparison.Ordinal));

        await using var eventCommand = new NpgsqlCommand("""
            SELECT tax_mode
              FROM accounting.coa_financial_events
             WHERE event_code=@event_code
             FOR SHARE;
            """, connection, transaction);
        eventCommand.Parameters.Add("event_code", NpgsqlDbType.Varchar).Value = request.AcceptedRule.FinancialEventId;
        var rawMode = await eventCommand.ExecuteScalarAsync(cancellationToken);
        if (rawMode is null || rawMode is DBNull)
            return false;
        var financialEventTaxMode = Convert.ToInt16(rawMode, System.Globalization.CultureInfo.InvariantCulture);
        if (financialEventTaxMode != request.AcceptedRule.FinancialEventTaxMode)
            return false;

        // TaxMode=0 is an absolute deny. It cannot be bypassed by a caller-supplied,
        // legacy, unrelated, stale or otherwise valid-looking Tax Matrix snapshot.
        if (needsTax && financialEventTaxMode == 0)
            return false;
        if (!needsTax)
            return true;

        var matrix = request.TaxMatrix;
        if (matrix is null || !matrix.IsVerifiedForDate(request.SourceEvent.EffectiveDate) ||
            !request.SourceEvent.Values.TryGetValue("tax_item_service_classification", out var itemClassification) ||
            !request.SourceEvent.Values.TryGetValue("tax_taxpayer_status", out var taxpayerStatus) ||
            !request.SourceEvent.Values.TryGetValue("tax_jurisdiction_code", out var jurisdiction))
            return false;

        await using var matrixCommand = new NpgsqlCommand("""
            SELECT v.version,v.matrix_version,v.legal_source_reference,
                   GREATEST(v.effective_from,e.effective_from),
                   CASE
                       WHEN v.effective_to IS NULL THEN e.effective_to
                       WHEN e.effective_to IS NULL THEN v.effective_to
                       ELSE LEAST(v.effective_to,e.effective_to)
                   END,
                   v.approved_by,v.approved_at_utc,
                   e.entry_version,e.item_service_classification,e.taxpayer_status,e.jurisdiction_code,
                   e.tax_treatment,e.rate_numerator::text,e.rate_denominator::text,e.exemption_code,
                   e.tax_line_required,e.calculation_base,e.rounding_mode,
                   e.entry_status,e.source_locator,e.legal_source_reference,
                   e.legal_source_sha256,e.legal_source_blob_sha
              FROM accounting.tax_matrix_versions v
              JOIN accounting.tax_matrix_entries e
                ON e.organization_id=v.organization_id
               AND e.matrix_version=v.matrix_version
               AND e.matrix_version_number=v.version
               AND e.legal_source_reference=v.legal_source_reference
               AND e.legal_source_sha256=v.legal_source_sha256
               AND e.legal_source_blob_sha=v.legal_source_blob_sha
             WHERE v.organization_id=@organization_id
               AND v.version=@version
               AND v.matrix_version=@matrix_version
               AND v.status='APPROVED'
               AND v.effective_from<=@effective_date
               AND (v.effective_to IS NULL OR v.effective_to>=@effective_date)
               AND e.entry_status='APPROVED'
               AND e.entry_version=@entry_version
               AND e.effective_from<=@effective_date
               AND (e.effective_to IS NULL OR e.effective_to>=@effective_date)
               AND e.item_service_classification=@item_classification
               AND e.taxpayer_status=@taxpayer_status
               AND e.jurisdiction_code=@jurisdiction
             ORDER BY v.version DESC,e.entry_version DESC
             LIMIT 2
             FOR SHARE OF v,e;
            """, connection, transaction);
        matrixCommand.Parameters.Add("organization_id", NpgsqlDbType.Uuid).Value = request.SourceEvent.OrganizationId;
        matrixCommand.Parameters.Add("version", NpgsqlDbType.Integer).Value = matrix.Version;
        matrixCommand.Parameters.Add("matrix_version", NpgsqlDbType.Text).Value = matrix.MatrixVersion ?? string.Empty;
        matrixCommand.Parameters.Add("entry_version", NpgsqlDbType.Integer).Value = matrix.EntryVersion;
        matrixCommand.Parameters.Add("effective_date", NpgsqlDbType.Date).Value = request.SourceEvent.EffectiveDate;
        matrixCommand.Parameters.Add("item_classification", NpgsqlDbType.Text).Value = itemClassification;
        matrixCommand.Parameters.Add("taxpayer_status", NpgsqlDbType.Text).Value = taxpayerStatus;
        matrixCommand.Parameters.Add("jurisdiction", NpgsqlDbType.Text).Value = jurisdiction;

        await using var reader = await matrixCommand.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            return false;

        var entryStatus = reader.GetString(18);
        var sourceLocator = reader.GetString(19);
        var snapshot = new TaxMatrixSnapshot(
            reader.GetInt32(0),
            reader.GetString(1),
            reader.GetString(2),
            reader.GetFieldValue<DateOnly>(3),
            reader.IsDBNull(4) ? null : reader.GetFieldValue<DateOnly>(4),
            !reader.IsDBNull(5) && !reader.IsDBNull(6),
            reader.GetInt32(7),
            reader.GetString(8),
            reader.GetString(9),
            reader.GetString(10),
            reader.GetString(11),
            reader.IsDBNull(12) ? null : reader.GetString(12),
            reader.IsDBNull(13) ? null : reader.GetString(13),
            reader.IsDBNull(14) ? null : reader.GetString(14),
            reader.GetBoolean(15),
            reader.IsDBNull(16) ? null : reader.GetString(16),
            reader.IsDBNull(17) ? null : reader.GetString(17),
            entryStatus == "APPROVED" && !string.IsNullOrWhiteSpace(sourceLocator) &&
                !reader.IsDBNull(21) && !reader.IsDBNull(22));

        if (await reader.ReadAsync(cancellationToken))
            return false; // Multiple exact/effective rows are ambiguous, never pick an arbitrary one.

        return snapshot == matrix && snapshot.IsVerifiedForDate(request.SourceEvent.EffectiveDate) &&
               snapshot.MatchesScope(request.SourceEvent.Values);
    }

    private static async ValueTask<LockedAccount?> ReadAndLockAccountAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        string accountCode,
        string financialEventId,
        DateOnly effectiveDate,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            SELECT r.account_id,d.definition_version,d.account_status,d.posting_eligibility,
                   d.postable,d.direct_posting_allowed,d.nature,d.normal_balance,
                   jsonb_build_object('accountId',r.account_id,'accountCode',r.account_code,
                                      'definition',to_jsonb(d))::text
              FROM accounting.coa_account_registry r
              JOIN accounting.coa_account_definitions d
                ON d.account_code=r.account_code
               AND d.definition_version=(
                    SELECT max(current_d.definition_version)
                      FROM accounting.coa_account_definitions current_d
                     WHERE current_d.account_code=r.account_code)
             WHERE r.account_code=@account_code
               AND r.record_kind='ACCOUNT'
               AND r.account_id IS NOT NULL
               AND r.account_code<>'110809'
               AND d.account_status='ACTIVE'
               AND d.posting_eligibility='ALLOWED'
               AND d.postable IS TRUE
               AND d.effective_from IS NOT NULL
               AND d.effective_from<=@effective_date
               AND (d.effective_to IS NULL OR d.effective_to>=@effective_date)
               AND d.normal_balance IS NOT NULL
               AND EXISTS (
                    SELECT 1 FROM accounting.coa_event_account_dispositions e
                     WHERE e.account_code=r.account_code
                       AND e.event_code=@financial_event_id
                       AND e.disposition='ALLOWED')
             FOR KEY SHARE OF r,d;
            """, connection, transaction);
        command.Parameters.Add("account_code", NpgsqlDbType.Varchar).Value = accountCode;
        command.Parameters.Add("financial_event_id", NpgsqlDbType.Varchar).Value = financialEventId;
        command.Parameters.Add("effective_date", NpgsqlDbType.Date).Value = effectiveDate;
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            return null;

        var accountId = reader.GetGuid(0);
        var definitionVersion = reader.GetInt32(1);
        var normalBalance = reader.IsDBNull(7) ? null : reader.GetString(7);
        var snapshot = reader.GetString(8);
        if (accountId == Guid.Empty || definitionVersion<=0 ||
            reader.GetString(2)!="ACTIVE" || reader.GetString(3)!="ALLOWED" ||
            !reader.GetBoolean(4) || string.IsNullOrWhiteSpace(normalBalance))
            return null;
        return new LockedAccount(accountId,definitionVersion,normalBalance,snapshot);
    }

    private static async ValueTask InsertOutboxEventAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        Guid eventId,
        Guid journalId,
        string eventType,
        long aggregateVersion,
        GenericPostingPersistenceRequest request,
        CancellationToken cancellationToken)
    {
        var payload = JsonSerializer.Serialize(new
        {
            eventId,
            eventType,
            aggregateId = journalId,
            aggregateVersion,
            organizationId = request.SourceEvent.OrganizationId,
            fiscalPeriodId = request.SourceEvent.FiscalPeriodId,
            sourceModule = request.SourceEvent.SourceModule,
            sourceDocumentId = request.SourceEvent.SourceDocumentId,
            sourceEventId = request.SourceEvent.SourceEventId,
            financialEventId = request.SourceEvent.FinancialEventId,
            journalId,
            idempotencyKey = request.Identity.IdempotencyKey
        });

        await using (var command = new NpgsqlCommand("""
            INSERT INTO accounting.audit_outbox_events
                (event_id,event_type,aggregate_id,aggregate_version,actor_reference,correlation_reference,payload)
            VALUES (@event_id,@event_type,@aggregate_id,@aggregate_version,@actor,@correlation,@payload);
            """,connection,transaction))
        {
            command.Parameters.Add("event_id",NpgsqlDbType.Uuid).Value=eventId;
            command.Parameters.Add("event_type",NpgsqlDbType.Text).Value=eventType;
            command.Parameters.Add("aggregate_id",NpgsqlDbType.Uuid).Value=journalId;
            command.Parameters.Add("aggregate_version",NpgsqlDbType.Bigint).Value=aggregateVersion;
            command.Parameters.Add("actor",NpgsqlDbType.Text).Value=request.SourceEvent.ActorReference;
            command.Parameters.Add("correlation",NpgsqlDbType.Text).Value=request.SourceEvent.AuditCorrelationReference;
            command.Parameters.Add("payload",NpgsqlDbType.Jsonb).Value=payload;
            await command.ExecuteNonQueryAsync(cancellationToken);
        }

        await using var delivery = new NpgsqlCommand("""
            INSERT INTO accounting.audit_outbox_delivery(event_id,delivery_status,attempt_count)
            VALUES (@event_id,'PENDING',0);
            """,connection,transaction);
        delivery.Parameters.Add("event_id",NpgsqlDbType.Uuid).Value=eventId;
        await delivery.ExecuteNonQueryAsync(cancellationToken);
    }

    private static async ValueTask InsertJournalDraftAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        GenericPostingPersistenceRequest request,
        Guid journalId,
        Guid receiptId,
        Guid createdAuditId,
        string identityJson,
        string ruleJson,
        string sourceEventJson,
        string? taxMatrixJson,
        string coaSnapshotJson,
        string eventHash,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            INSERT INTO accounting.journals
                (journal_id,source_document_id,organization_id,fiscal_period_id,journal_date,journal_kind,
                 idempotency_key,payload_sha256,status,created_by,created_audit_intent_id,
                 posting_origin,financial_event_id,source_module,source_document_reference,source_event_id,source_event_type,
                 source_version,posting_purpose,source_snapshot_id,allocation_id,
                 posting_rule_version,posting_rule_sha256,posting_rule_snapshot,source_event_snapshot,
                 source_event_sha256,tax_matrix_snapshot,coa_snapshot,posting_identity,posting_line_count,receipt_id)
            VALUES
                (@journal_id,NULL,@organization_id,@fiscal_period_id,@journal_date,'GENERAL_POSTING',
                 @idempotency_key,@payload_sha256,'DRAFT',@actor,@created_audit_id,
                 'GENERAL_POSTING',@financial_event_id,@source_module,@source_document_reference,@source_event_id,@source_event_type,
                 @source_version,@posting_purpose,@source_snapshot_id,@allocation_id,
                 @posting_rule_version,@posting_rule_sha256,@posting_rule_snapshot::jsonb,@source_event_snapshot::jsonb,
                 @source_event_sha256,@tax_matrix_snapshot::jsonb,@coa_snapshot::jsonb,@posting_identity::jsonb,
                 @posting_line_count,@receipt_id);
            """,connection,transaction);
        command.Parameters.Add("journal_id",NpgsqlDbType.Uuid).Value=journalId;
        command.Parameters.Add("organization_id",NpgsqlDbType.Uuid).Value=request.SourceEvent.OrganizationId;
        command.Parameters.Add("fiscal_period_id",NpgsqlDbType.Uuid).Value=request.SourceEvent.FiscalPeriodId;
        command.Parameters.Add("journal_date",NpgsqlDbType.Date).Value=request.SourceEvent.EffectiveDate;
        command.Parameters.Add("idempotency_key",NpgsqlDbType.Char).Value=request.Identity.IdempotencyKey;
        command.Parameters.Add("payload_sha256",NpgsqlDbType.Char).Value=request.PayloadSha256;
        command.Parameters.Add("actor",NpgsqlDbType.Text).Value=request.SourceEvent.ActorReference;
        command.Parameters.Add("created_audit_id",NpgsqlDbType.Uuid).Value=createdAuditId;
        command.Parameters.Add("financial_event_id",NpgsqlDbType.Varchar).Value=request.SourceEvent.FinancialEventId;
        command.Parameters.Add("source_module",NpgsqlDbType.Text).Value=request.SourceEvent.SourceModule;
        command.Parameters.Add("source_document_reference",NpgsqlDbType.Text).Value=request.SourceEvent.SourceDocumentId;
        command.Parameters.Add("source_event_id",NpgsqlDbType.Text).Value=request.SourceEvent.SourceEventId;
        command.Parameters.Add("source_event_type",NpgsqlDbType.Text).Value=request.SourceEvent.SourceEventType;
        command.Parameters.Add("source_version",NpgsqlDbType.Text).Value=request.SourceEvent.SourceVersion;
        command.Parameters.Add("posting_purpose",NpgsqlDbType.Text).Value=request.Identity.PostingPurpose;
        command.Parameters.Add("source_snapshot_id",NpgsqlDbType.Text).Value=(object?)request.Identity.SourceSnapshotId??DBNull.Value;
        command.Parameters.Add("allocation_id",NpgsqlDbType.Text).Value=(object?)request.Identity.AllocationId??DBNull.Value;
        command.Parameters.Add("posting_rule_version",NpgsqlDbType.Integer).Value=request.AcceptedRule.Version;
        command.Parameters.Add("posting_rule_sha256",NpgsqlDbType.Char).Value=RuleHash(request.AcceptedRule);
        command.Parameters.Add("posting_rule_snapshot",NpgsqlDbType.Jsonb).Value=ruleJson;
        command.Parameters.Add("source_event_snapshot",NpgsqlDbType.Jsonb).Value=sourceEventJson;
        command.Parameters.Add("source_event_sha256",NpgsqlDbType.Char).Value=eventHash;
        command.Parameters.Add("tax_matrix_snapshot",NpgsqlDbType.Jsonb).Value=(object?)taxMatrixJson??DBNull.Value;
        command.Parameters.Add("coa_snapshot",NpgsqlDbType.Jsonb).Value=coaSnapshotJson;
        command.Parameters.Add("posting_identity",NpgsqlDbType.Jsonb).Value=identityJson;
        command.Parameters.Add("posting_line_count",NpgsqlDbType.Integer).Value=request.Lines.Count;
        command.Parameters.Add("receipt_id",NpgsqlDbType.Uuid).Value=receiptId;
        await command.ExecuteNonQueryAsync(cancellationToken);
    }

    private static async ValueTask InsertJournalLineAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        Guid journalId,
        PostingCalculatedLine line,
        int lineNumber,
        LockedAccount account,
        string ruleLineJson,
        string amountBasisJson,
        ValidatedPostingSourceEvent sourceEvent,
        CancellationToken cancellationToken)
    {
        var dimensions = sourceEvent.Values.TryGetValue("dimensions_json",out var dimensionsJson)
            ? ValidateDimensions(dimensionsJson) ?? "{}"
            : "{}";
        await using var command = new NpgsqlCommand("""
            INSERT INTO accounting.journal_lines
                (journal_line_id,journal_id,source_document_line_id,line_number,account_code,account_id,
                 account_definition_version,account_definition_snapshot,debit_irr,credit_irr,dimensions,
                 posting_rule_line_sequence,posting_rule_line_snapshot,amount_basis_snapshot)
            VALUES
                (@line_id,@journal_id,NULL,@line_number,@account_code,@account_id,
                 @definition_version,@definition_snapshot::jsonb,@debit_irr,@credit_irr,@dimensions::jsonb,
                 @rule_sequence,@rule_line_snapshot::jsonb,@amount_basis_snapshot::jsonb);
            """,connection,transaction);
        command.Parameters.Add("line_id",NpgsqlDbType.Uuid).Value=Guid.CreateVersion7();
        command.Parameters.Add("journal_id",NpgsqlDbType.Uuid).Value=journalId;
        command.Parameters.Add("line_number",NpgsqlDbType.Integer).Value=lineNumber;
        command.Parameters.Add("account_code",NpgsqlDbType.Varchar).Value=line.AccountCode;
        command.Parameters.Add("account_id",NpgsqlDbType.Uuid).Value=account.AccountId;
        command.Parameters.Add("definition_version",NpgsqlDbType.Integer).Value=account.DefinitionVersion;
        command.Parameters.Add("definition_snapshot",NpgsqlDbType.Jsonb).Value=account.DefinitionSnapshot;
        command.Parameters.Add("debit_irr",NpgsqlDbType.Bigint).Value=line.Side==PostingRuleLineSide.Debit?line.AmountIrr:0L;
        command.Parameters.Add("credit_irr",NpgsqlDbType.Bigint).Value=line.Side==PostingRuleLineSide.Credit?line.AmountIrr:0L;
        command.Parameters.Add("dimensions",NpgsqlDbType.Jsonb).Value=dimensions;
        command.Parameters.Add("rule_sequence",NpgsqlDbType.Integer).Value=line.Sequence;
        command.Parameters.Add("rule_line_snapshot",NpgsqlDbType.Jsonb).Value=ruleLineJson;
        command.Parameters.Add("amount_basis_snapshot",NpgsqlDbType.Jsonb).Value=amountBasisJson;
        await command.ExecuteNonQueryAsync(cancellationToken);
    }

    private static async ValueTask InsertReceiptAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        GenericPostingPersistenceRequest request,
        Guid journalId,
        Guid receiptId,
        string identityJson,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            INSERT INTO accounting.posting_command_receipts
                (receipt_id,idempotency_key,journal_id,source_module,source_document_reference,
                 source_event_id,source_version,posting_identity,payload_sha256)
            VALUES
                (@receipt_id,@idempotency_key,@journal_id,@source_module,@source_document_reference,
                 @source_event_id,@source_version,@posting_identity::jsonb,@payload_sha256);
            """,connection,transaction);
        command.Parameters.Add("receipt_id",NpgsqlDbType.Uuid).Value=receiptId;
        command.Parameters.Add("idempotency_key",NpgsqlDbType.Char).Value=request.Identity.IdempotencyKey;
        command.Parameters.Add("journal_id",NpgsqlDbType.Uuid).Value=journalId;
        command.Parameters.Add("source_module",NpgsqlDbType.Text).Value=request.SourceEvent.SourceModule;
        command.Parameters.Add("source_document_reference",NpgsqlDbType.Text).Value=request.SourceEvent.SourceDocumentId;
        command.Parameters.Add("source_event_id",NpgsqlDbType.Text).Value=request.SourceEvent.SourceEventId;
        command.Parameters.Add("source_version",NpgsqlDbType.Text).Value=request.SourceEvent.SourceVersion;
        command.Parameters.Add("posting_identity",NpgsqlDbType.Jsonb).Value=identityJson;
        command.Parameters.Add("payload_sha256",NpgsqlDbType.Char).Value=request.PayloadSha256;
        await command.ExecuteNonQueryAsync(cancellationToken);
    }

    private static async ValueTask FinalizeJournalAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        Guid journalId,
        Guid receiptId,
        string actor,
        Guid finalizedAuditId,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            UPDATE accounting.journals
               SET status='FINALIZED',
                   finalized_by=@actor,
                   finalized_at_utc=clock_timestamp(),
                   finalized_audit_intent_id=@audit_intent_id,
                   version=version+1
             WHERE journal_id=@journal_id
               AND posting_origin='GENERAL_POSTING'
               AND receipt_id=@receipt_id
               AND status='DRAFT';
            """,connection,transaction);
        command.Parameters.Add("actor",NpgsqlDbType.Text).Value=actor;
        command.Parameters.Add("audit_intent_id",NpgsqlDbType.Uuid).Value=finalizedAuditId;
        command.Parameters.Add("journal_id",NpgsqlDbType.Uuid).Value=journalId;
        command.Parameters.Add("receipt_id",NpgsqlDbType.Uuid).Value=receiptId;
        if(await command.ExecuteNonQueryAsync(cancellationToken)!=1)
            throw new InvalidOperationException("The generic Posting Journal could not be finalized exactly once.");
    }

    private static async ValueTask InsertHistoryAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        Guid historyId,
        Guid journalId,
        string eventType,
        string? fromStatus,
        string toStatus,
        long aggregateVersion,
        string actor,
        string reason,
        Guid auditIntentId,
        DateTimeOffset occurredAtUtc,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            INSERT INTO accounting.posting_history
                (history_id,journal_id,event_type,from_status,to_status,aggregate_version,
                 actor_reference,reason,audit_intent_id,occurred_at_utc)
            VALUES
                (@history_id,@journal_id,@event_type,@from_status,@to_status,@aggregate_version,
                 @actor,@reason,@audit_intent_id,@occurred_at_utc);
            """,connection,transaction);
        command.Parameters.Add("history_id",NpgsqlDbType.Uuid).Value=historyId;
        command.Parameters.Add("journal_id",NpgsqlDbType.Uuid).Value=journalId;
        command.Parameters.Add("event_type",NpgsqlDbType.Text).Value=eventType;
        command.Parameters.Add("from_status",NpgsqlDbType.Text).Value=(object?)fromStatus??DBNull.Value;
        command.Parameters.Add("to_status",NpgsqlDbType.Text).Value=toStatus;
        command.Parameters.Add("aggregate_version",NpgsqlDbType.Bigint).Value=aggregateVersion;
        command.Parameters.Add("actor",NpgsqlDbType.Text).Value=actor;
        command.Parameters.Add("reason",NpgsqlDbType.Text).Value=reason;
        command.Parameters.Add("audit_intent_id",NpgsqlDbType.Uuid).Value=auditIntentId;
        command.Parameters.Add("occurred_at_utc",NpgsqlDbType.TimestampTz).Value=occurredAtUtc;
        await command.ExecuteNonQueryAsync(cancellationToken);
    }

    private static string SerializeIdentity(PostingIdentity identity) =>
        PostgresPostingRuleCatalog.SerializeCanonical(new
        {
            identity.SourceModule,
            identity.SourceDocumentId,
            identity.SourceEventId,
            identity.PostingPurpose,
            identity.SourceVersion,
            identity.SourceSnapshotId,
            identity.AllocationId,
            identity.IdempotencyKey
        });

    private static string SerializeCoaSnapshot(IReadOnlyDictionary<string,LockedAccount> accounts) =>
        PostgresPostingRuleCatalog.SerializeCanonical(accounts.OrderBy(item=>item.Key,StringComparer.Ordinal)
            .Select(item=>new
            {
                accountCode=item.Key,
                accountId=item.Value.AccountId,
                definitionVersion=item.Value.DefinitionVersion,
                definitionSnapshot=item.Value.DefinitionSnapshot
            }).ToArray());

    private static string CreateAmountBasisSnapshot(
        PostingRuleLine ruleLine,
        ValidatedPostingSourceEvent sourceEvent,
        TaxMatrixSnapshot? taxMatrix,
        long amountIrr)
    {
        if (string.Equals(ruleLine.AmountBasis,"TAX_AMOUNT",StringComparison.Ordinal))
        {
            if (taxMatrix is null ||
                !taxMatrix.AllowsTaxLine(sourceEvent.EffectiveDate) ||
                !taxMatrix.MatchesScope(sourceEvent.Values))
                throw new InvalidDataException("Tax amount line has no exact, verified Tax Matrix entry.");
            var baseKey = taxMatrix.CalculationBase switch
            {
                "SOURCE_AMOUNT" => "amount_irr",
                "NET_AMOUNT" => "net_amount_irr",
                "GROSS_AMOUNT" => "gross_amount_irr",
                _ => throw new InvalidDataException("Tax Matrix calculation base is not registered.")
            };
            if (!sourceEvent.Values.TryGetValue(baseKey,out var rawTaxBase))
                throw new InvalidDataException("Source event snapshot is missing the Tax Matrix calculation base.");
            return PostgresPostingRuleCatalog.SerializeCanonical(new
            {
                basis=ruleLine.AmountBasis,
                amountIrr,
                sourceBase=rawTaxBase,
                taxMatrixVersion=taxMatrix.MatrixVersion,
                taxMatrixVersionNumber=taxMatrix.Version,
                taxMatrixEntryVersion=taxMatrix.EntryVersion,
                taxTreatment=taxMatrix.TaxTreatment,
                taxRateNumerator=taxMatrix.RateNumerator,
                taxRateDenominator=taxMatrix.RateDenominator,
                calculationBase=taxMatrix.CalculationBase,
                roundingMode=taxMatrix.RoundingMode,
                legalSourceReference=taxMatrix.SourceReference
            });
        }

        var key = ruleLine.AmountBasis switch
        {
            "SOURCE_AMOUNT" => "amount_irr",
            "SOURCE_NET_AMOUNT" => "net_amount_irr",
            "DISCOUNT_AMOUNT" => "discount_amount_irr",
            "EXTRA_CHARGE_AMOUNT" => "extra_charge_amount_irr",
            _ => throw new InvalidDataException("Accepted Rule amount basis is not registered.")
        };
        if (!sourceEvent.Values.TryGetValue(key,out var raw))
            throw new InvalidDataException("Source event snapshot is missing its calculated amount basis.");
        return PostgresPostingRuleCatalog.SerializeCanonical(new
        {
            basis=ruleLine.AmountBasis,
            amountIrr,
            sourceValue=raw
        });
    }

    private static string? ValidateDimensions(string json)
    {
        using var document=JsonDocument.Parse(json);
        if(document.RootElement.ValueKind!=JsonValueKind.Object)
            throw new InvalidDataException("Posting dimensions must be a JSON object.");
        return PostgresPostingRuleCatalog.SerializeCanonical(document.RootElement);
    }

    private static bool JsonEquals(JsonElement left,JsonElement right) =>
        PostgresPostingRuleCatalog.SerializeCanonical(left)==PostgresPostingRuleCatalog.SerializeCanonical(right);

    private static string RuleHash(PostingRuleDefinition rule) =>
        PostgresPostingRuleCatalog.CanonicalJsonSha256(PostgresPostingRuleCatalog.SerializeCanonical(rule));

    private static bool IsRequestWellFormed(GenericPostingPersistenceRequest request)
    {
        var identity = request.Identity;
        var source = request.SourceEvent;
        var rule = request.AcceptedRule;
        if (identity is null || source is null || rule is null)
            return false;

        var expectedIdentity = PostingIdentity.Create(
            source.SourceModule,
            source.SourceDocumentId,
            source.SourceEventId,
            "FINANCIAL_EVENT_POSTING",
            source.SourceVersion,
            source.PayloadSha256,
            identity.AllocationId);
        if (!expectedIdentity.Equals(identity))
            return false;

        if (
            identity.IdempotencyKey.Length != 64 ||
            !identity.IdempotencyKey.All(character => character is >= '0' and <= '9' or >= 'a' and <= 'f') ||
            !string.Equals(identity.SourceModule, source.SourceModule, StringComparison.Ordinal) ||
            !string.Equals(identity.SourceDocumentId, source.SourceDocumentId, StringComparison.Ordinal) ||
            !string.Equals(identity.SourceEventId, source.SourceEventId, StringComparison.Ordinal) ||
            !string.Equals(identity.SourceVersion, source.SourceVersion, StringComparison.Ordinal) ||
            !string.Equals(identity.PostingPurpose, "FINANCIAL_EVENT_POSTING", StringComparison.Ordinal) ||
            !string.Equals(request.PayloadSha256, source.PayloadSha256, StringComparison.Ordinal) ||
            request.PayloadSha256.Length != 64 ||
            !request.PayloadSha256.All(character => character is >= '0' and <= '9' or >= 'a' and <= 'f') ||
            rule.Version <= 0 ||
            rule.Status != PostingRuleStatus.Accepted ||
            rule.Lines is null ||
            rule.Lines.Count < 2 ||
            rule.Lines.Any(ruleLine => ruleLine is null || !ruleLine.HasCompleteEvidence) ||
            rule.Lines.Select(ruleLine => ruleLine.Sequence).Distinct().Count() != rule.Lines.Count ||
            !string.Equals(rule.FinancialEventId, source.FinancialEventId, StringComparison.Ordinal) ||
            !string.Equals(rule.SourceEvent, source.SourceEventType, StringComparison.Ordinal) ||
            !rule.IsExecutableOn(source.EffectiveDate) ||
            request.Lines is null ||
            request.Lines.Count < 2)
            return false;

        var definitions = rule.Lines.ToDictionary(line => line.Sequence);
        if (request.Lines.Any(line =>
                line is null ||
                line.Sequence <= 0 ||
                line.AmountIrr <= 0 ||
                string.IsNullOrWhiteSpace(line.AccountCode) ||
                string.Equals(line.AccountCode, "110809", StringComparison.Ordinal) ||
                !Enum.IsDefined(line.Side) ||
                !definitions.TryGetValue(line.Sequence, out var definition) ||
                !string.Equals(definition.AccountCode, line.AccountCode, StringComparison.Ordinal) ||
                definition.Side != line.Side) ||
            request.Lines.Select(line => line.Sequence).Distinct().Count() != request.Lines.Count)
            return false;

        var debits = request.Lines
            .Where(line => line.Side == PostingRuleLineSide.Debit)
            .Aggregate(BigInteger.Zero, (sum, line) => sum + line.AmountIrr);
        var credits = request.Lines
            .Where(line => line.Side == PostingRuleLineSide.Credit)
            .Aggregate(BigInteger.Zero, (sum, line) => sum + line.AmountIrr);

        return debits > BigInteger.Zero &&
               credits > BigInteger.Zero &&
               debits == credits &&
               debits <= long.MaxValue &&
               credits <= long.MaxValue;
    }

    private sealed record LockedAccount(Guid AccountId,int DefinitionVersion,string? NormalBalance,string DefinitionSnapshot);

}
