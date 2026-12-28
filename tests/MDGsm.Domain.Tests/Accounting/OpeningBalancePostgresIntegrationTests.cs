using System.Data;
using MDGsm.Accounting.Application;
using MDGsm.Accounting.Infrastructure;
using Npgsql;
using NpgsqlTypes;
using Xunit;

namespace MDGsm.Domain.Tests.Accounting;

public sealed class OpeningBalancePostgresIntegrationTests
{
    [Fact]
    [Trait("Category", "Integration")]
    public async Task PostgreSql18_opening_writer_is_balanced_idempotent_atomic_and_audited()
    {
        var connectionString = Environment.GetEnvironmentVariable("MDGSM_ACCOUNTING_TEST_CONNECTION_STRING");
        Assert.False(string.IsNullOrWhiteSpace(connectionString),
            "The isolated PostgreSQL 18 integration connection string is required.");

        await using var dataSource = NpgsqlDataSource.Create(connectionString!);
        await using var connection = await dataSource.OpenConnectionAsync();

        await AssertDisposablePostgreSql18Async(connection);
        await PrepareTestOnlyCanonicalControlAccountsAsync(connection);

        var decisionRef = "MDGSM-TEST-OPENING-DECISION-" + Guid.CreateVersion7().ToString("N");
        await InsertTestDecisionEvidenceAsync(connection, decisionRef);
        await InsertTestEligibilityAsync(connection, "1101", "DEBIT", decisionRef);
        await InsertTestEligibilityAsync(connection, "2101", "CREDIT", decisionRef);

        var service = new OpeningBalancePostingService(
            new PostgresOpeningBalancePersistenceStore(dataSource));

        var firstPeriod = await InsertOpenPeriodAsync(connection, 2200);
        var firstRequest = CreateOpeningRequest(firstPeriod, Guid.CreateVersion7());

        var created = await service.CreateAndFinalizeAsync(firstRequest);
        Assert.Equal(OpeningBalancePostingOutcome.Created, created.Outcome);
        Assert.True(created.Succeeded);
        Assert.NotNull(created.DocumentId);
        Assert.NotNull(created.JournalId);
        Assert.NotNull(created.ReceiptId);

        await AssertFinalizedDocumentAsync(connection, firstPeriod.OrganizationId, created.DocumentId!.Value,
            created.JournalId!.Value, created.ReceiptId!.Value);

        var replay = await service.CreateAndFinalizeAsync(firstRequest);
        Assert.Equal(OpeningBalancePostingOutcome.Replayed, replay.Outcome);
        Assert.Equal(created.DocumentId, replay.DocumentId);
        Assert.Equal(created.JournalId, replay.JournalId);
        Assert.Equal(created.ReceiptId, replay.ReceiptId);
        await AssertOrganizationCountsAsync(connection, firstPeriod.OrganizationId,
            documents: 1, journals: 1, outboxEvents: 2, historyEvents: 2, receipts: 1);

        var changedPayload = firstRequest with
        {
            Lines =
            [
                new OpeningBalanceLineInput("1101", OpeningBalanceLineSide.Debit, 125_000, "test-source/cash"),
                new OpeningBalanceLineInput("2101", OpeningBalanceLineSide.Credit, 125_000, "test-source/payables")
            ]
        };
        var conflict = await service.CreateAndFinalizeAsync(changedPayload);
        Assert.Equal(OpeningBalancePostingOutcome.IdempotencyConflict, conflict.Outcome);
        await AssertOrganizationCountsAsync(connection, firstPeriod.OrganizationId,
            documents: 1, journals: 1, outboxEvents: 2, historyEvents: 2, receipts: 1);

        var secondOpening = firstRequest with { CommandId = Guid.CreateVersion7() };
        var duplicateOpening = await service.CreateAndFinalizeAsync(secondOpening);
        Assert.Equal(OpeningBalancePostingOutcome.OpeningAlreadyExists, duplicateOpening.Outcome);

        var outsidePeriod = firstRequest with
        {
            CommandId = Guid.CreateVersion7(),
            DocumentDate = new DateOnly(2201, 1, 1)
        };
        var periodRejected = await service.CreateAndFinalizeAsync(outsidePeriod);
        Assert.Equal(OpeningBalancePostingOutcome.PeriodUnavailable, periodRejected.Outcome);

        var ineligiblePeriod = await InsertOpenPeriodAsync(connection, 2201);
        var ineligibleRequest = CreateOpeningRequest(ineligiblePeriod, Guid.CreateVersion7()) with
        {
            Lines =
            [
                new OpeningBalanceLineInput("1101", OpeningBalanceLineSide.Debit, 50_000, "test-source/cash"),
                new OpeningBalanceLineInput("2107", OpeningBalanceLineSide.Credit, 50_000, "test-source/unallocated")
            ]
        };
        var ineligible = await service.CreateAndFinalizeAsync(ineligibleRequest);
        Assert.Equal(OpeningBalancePostingOutcome.AccountNotEligible, ineligible.Outcome);
        await AssertOrganizationCountsAsync(connection, ineligiblePeriod.OrganizationId,
            documents: 0, journals: 0, outboxEvents: 0, historyEvents: 0, receipts: 0);

        var rollbackPeriod = await InsertOpenPeriodAsync(connection, 2202);
        var rollbackRequest = CreateOpeningRequest(rollbackPeriod, Guid.CreateVersion7());
        await ExecuteAsync(connection, """
            CREATE OR REPLACE FUNCTION public.mdgsm_test_fail_opening_journal_line()
            RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
                RAISE EXCEPTION 'TEST_INJECTED_OPENING_WRITE_FAILURE' USING ERRCODE='P0001';
            END;
            $$;
            CREATE TRIGGER zzz_mdgsm_test_fail_opening_journal_line
            BEFORE INSERT ON accounting.journal_lines
            FOR EACH ROW EXECUTE FUNCTION public.mdgsm_test_fail_opening_journal_line();
            """);
        try
        {
            var failed = await service.CreateAndFinalizeAsync(rollbackRequest);
            Assert.Equal(OpeningBalancePostingOutcome.Unavailable, failed.Outcome);
        }
        finally
        {
            await ExecuteAsync(connection, """
                DROP TRIGGER IF EXISTS zzz_mdgsm_test_fail_opening_journal_line ON accounting.journal_lines;
                DROP FUNCTION IF EXISTS public.mdgsm_test_fail_opening_journal_line();
                """);
        }
        await AssertOrganizationCountsAsync(connection, rollbackPeriod.OrganizationId,
            documents: 0, journals: 0, outboxEvents: 0, historyEvents: 0, receipts: 0);

        var concurrentPeriod = await InsertOpenPeriodAsync(connection, 2203);
        var concurrentRequest = CreateOpeningRequest(concurrentPeriod, Guid.CreateVersion7());
        var concurrentResults = await Task.WhenAll(
            service.CreateAndFinalizeAsync(concurrentRequest).AsTask(),
            service.CreateAndFinalizeAsync(concurrentRequest).AsTask());

        Assert.Single(concurrentResults, result => result.Outcome == OpeningBalancePostingOutcome.Created);
        Assert.Single(concurrentResults, result => result.Outcome == OpeningBalancePostingOutcome.Replayed);
        Assert.Equal(concurrentResults[0].DocumentId, concurrentResults[1].DocumentId);
        Assert.Equal(concurrentResults[0].JournalId, concurrentResults[1].JournalId);
        await AssertOrganizationCountsAsync(connection, concurrentPeriod.OrganizationId,
            documents: 1, journals: 1, outboxEvents: 2, historyEvents: 2, receipts: 1);
    }

    private static async Task AssertDisposablePostgreSql18Async(NpgsqlConnection connection)
    {
        await using var versionCommand = new NpgsqlCommand(
            "SELECT current_setting('server_version_num')::integer, " +
            "COALESCE(shobj_description((SELECT oid FROM pg_database WHERE datname=current_database()),'pg_database'),'');",
            connection);
        await using var reader = await versionCommand.ExecuteReaderAsync();
        Assert.True(await reader.ReadAsync());
        Assert.Equal(18, reader.GetInt32(0) / 10000);
        Assert.Contains("MDGSM_DISPOSABLE_TEST_DB", reader.GetString(1), StringComparison.Ordinal);
    }

    private static async Task PrepareTestOnlyCanonicalControlAccountsAsync(NpgsqlConnection connection)
    {
        await ExecuteAsync(connection, "ALTER TABLE accounting.coa_account_definitions DISABLE TRIGGER USER;");
        try
        {
            await ExecuteAsync(connection, """
                UPDATE accounting.coa_account_definitions
                   SET nature='Asset',
                       normal_balance='DEBIT',
                       canonical_status='CONTROL_ONLY',
                       account_status='ACTIVE'
                 WHERE account_code='1101'
                   AND definition_version=(SELECT max(definition_version)
                                             FROM accounting.coa_account_definitions
                                            WHERE account_code='1101');

                UPDATE accounting.coa_account_definitions
                   SET nature='Liability',
                       normal_balance='CREDIT',
                       canonical_status='CONTROL_ONLY',
                       account_status='ACTIVE'
                 WHERE account_code='2101'
                   AND definition_version=(SELECT max(definition_version)
                                             FROM accounting.coa_account_definitions
                                            WHERE account_code='2101');
                """);
        }
        finally
        {
            await ExecuteAsync(connection, "ALTER TABLE accounting.coa_account_definitions ENABLE TRIGGER USER;");
        }

        var count = await ScalarIntAsync(connection, """
            SELECT count(*)::integer
              FROM accounting.coa_current_account_definitions
             WHERE account_code IN ('1101','2101')
               AND account_status='ACTIVE'
               AND canonical_status='CONTROL_ONLY'
               AND nature IS NOT NULL
               AND normal_balance IS NOT NULL;
            """);
        Assert.Equal(2, count);
    }

    private static async Task InsertTestDecisionEvidenceAsync(NpgsqlConnection connection, string decisionRef)
    {
        await using var command = new NpgsqlCommand("""
            INSERT INTO accounting.coa_decision_evidence
                (decision_ref,decision_version,evidence_status,source_ref,source_sha256,source_blob_sha,evidence_locator)
            VALUES
                (@decision_ref,1,'OWNER_DECISION_RECORDED','MDGSM-TEST-ONLY-OPENING',@source_sha,NULL,
                 'tests/MDGsm.Domain.Tests/Accounting/OpeningBalancePostgresIntegrationTests.cs');
            """, connection);
        command.Parameters.Add("decision_ref", NpgsqlDbType.Text).Value = decisionRef;
        command.Parameters.Add("source_sha", NpgsqlDbType.Text).Value = new string('a', 64);
        await command.ExecuteNonQueryAsync();
    }

    private static async Task InsertTestEligibilityAsync(
        NpgsqlConnection connection,
        string accountCode,
        string normalSide,
        string decisionRef)
    {
        await using var command = new NpgsqlCommand("""
            INSERT INTO accounting.opening_balance_account_eligibility
                (account_code,account_definition_version,eligibility_version,disposition,opening_normal_side,
                 decision_ref,decision_version,source_ref,source_sha256,source_locator,rationale,recorded_by,approved_by)
            SELECT d.account_code,d.definition_version,1,'ALLOW',@normal_side,
                   @decision_ref,1,'MDGSM-TEST-ONLY-OPENING',@source_sha,
                   'disposable PostgreSQL 18 integration fixture',
                   'Synthetic canonical control-account fixture; never product or production evidence.',
                   'test-maker','test-approver'
              FROM accounting.coa_current_account_definitions d
             WHERE d.account_code=@account_code
               AND d.account_status='ACTIVE';
            """, connection);
        command.Parameters.Add("normal_side", NpgsqlDbType.Text).Value = normalSide;
        command.Parameters.Add("decision_ref", NpgsqlDbType.Text).Value = decisionRef;
        command.Parameters.Add("source_sha", NpgsqlDbType.Text).Value = new string('a', 64);
        command.Parameters.Add("account_code", NpgsqlDbType.Text).Value = accountCode;
        Assert.Equal(1, await command.ExecuteNonQueryAsync());
    }

    private static async Task<PeriodFixture> InsertOpenPeriodAsync(NpgsqlConnection connection, int jalaliLikeTestYear)
    {
        // Distinct disposable Gregorian years avoid the database-wide inclusive
        // overlap exclusion across Organizations.
        var periodId = Guid.CreateVersion7();
        var organizationId = Guid.CreateVersion7();
        var startsOn = new DateOnly(jalaliLikeTestYear, 1, 1);
        var endsOn = new DateOnly(jalaliLikeTestYear, 12, 31);

        // This integration suite tests Opening Balance posting, not the
        // live-permission-controlled creation API. Seed isolated period fixtures
        // with the schema owner so the Runtime-only direct INSERT guard remains active.
        await using var transaction = await connection.BeginTransactionAsync();
        await using (var setOwner = new NpgsqlCommand("SET LOCAL ROLE mdgsm_schema_owner;", connection, transaction))
            await setOwner.ExecuteNonQueryAsync();

        await using var command = new NpgsqlCommand("""
            INSERT INTO accounting.fiscal_periods
                (period_id,organization_id,starts_on,ends_on,status,version)
            VALUES
                (@period_id,@organization_id,@starts_on,@ends_on,'Open',1);
            """, connection, transaction);
        command.Parameters.Add("period_id", NpgsqlDbType.Uuid).Value = periodId;
        command.Parameters.Add("organization_id", NpgsqlDbType.Uuid).Value = organizationId;
        command.Parameters.Add("starts_on", NpgsqlDbType.Date).Value = startsOn;
        command.Parameters.Add("ends_on", NpgsqlDbType.Date).Value = endsOn;
        await command.ExecuteNonQueryAsync();
        await transaction.CommitAsync();

        return new PeriodFixture(periodId, organizationId, startsOn, endsOn);
    }

    private static OpeningBalancePostingRequest CreateOpeningRequest(PeriodFixture period, Guid commandId) =>
        new(
            commandId,
            period.OrganizationId,
            period.PeriodId,
            period.StartsOn.AddMonths(6),
            OpeningBalanceDocumentKind.Opening,
            null,
            "test-opening-source-pack/" + commandId.ToString("N"),
            "test-owner",
            "test-correlation/" + commandId.ToString("N"),
            [
                new OpeningBalanceLineInput("1101", OpeningBalanceLineSide.Debit, 100_000, "test-source/cash"),
                new OpeningBalanceLineInput("2101", OpeningBalanceLineSide.Credit, 100_000, "test-source/payables")
            ]);

    private static async Task AssertFinalizedDocumentAsync(
        NpgsqlConnection connection,
        Guid organizationId,
        Guid documentId,
        Guid journalId,
        Guid receiptId)
    {
        await using var command = new NpgsqlCommand("""
            SELECT document.status,journal.status,
                   (SELECT count(*) FROM accounting.opening_balance_document_lines WHERE document_id=document.document_id),
                   (SELECT count(*) FROM accounting.journal_lines WHERE journal_id=journal.journal_id),
                   (SELECT coalesce(sum(debit_irr),0)::bigint FROM accounting.journal_lines WHERE journal_id=journal.journal_id),
                   (SELECT coalesce(sum(credit_irr),0)::bigint FROM accounting.journal_lines WHERE journal_id=journal.journal_id),
                   (SELECT count(*) FROM accounting.audit_outbox_events WHERE aggregate_id=document.document_id),
                   (SELECT count(*) FROM accounting.audit_outbox_delivery delivery
                     JOIN accounting.audit_outbox_events event USING(event_id)
                    WHERE event.aggregate_id=document.document_id AND delivery.delivery_status='PENDING'),
                   (SELECT count(*) FROM accounting.opening_balance_document_history WHERE document_id=document.document_id),
                   (SELECT count(*) FROM accounting.opening_balance_command_receipts
                     WHERE command_id=@receipt_id AND document_id=document.document_id)
              FROM accounting.opening_balance_documents document
              JOIN accounting.journals journal ON journal.source_document_id=document.document_id
             WHERE document.document_id=@document_id
               AND journal.journal_id=@journal_id
               AND document.organization_id=@organization_id;
            """, connection);
        command.Parameters.Add("document_id", NpgsqlDbType.Uuid).Value = documentId;
        command.Parameters.Add("journal_id", NpgsqlDbType.Uuid).Value = journalId;
        command.Parameters.Add("organization_id", NpgsqlDbType.Uuid).Value = organizationId;
        command.Parameters.Add("receipt_id", NpgsqlDbType.Uuid).Value = receiptId;

        await using var reader = await command.ExecuteReaderAsync();
        Assert.True(await reader.ReadAsync());
        Assert.Equal("FINALIZED", reader.GetString(0));
        Assert.Equal("FINALIZED", reader.GetString(1));
        Assert.Equal(2, reader.GetInt64(2));
        Assert.Equal(2, reader.GetInt64(3));
        Assert.Equal(100_000L, reader.GetInt64(4));
        Assert.Equal(100_000L, reader.GetInt64(5));
        Assert.Equal(2, reader.GetInt64(6));
        Assert.Equal(2, reader.GetInt64(7));
        Assert.Equal(2, reader.GetInt64(8));
        Assert.Equal(1, reader.GetInt64(9));
    }

    private static async Task AssertOrganizationCountsAsync(
        NpgsqlConnection connection,
        Guid organizationId,
        int documents,
        int journals,
        int outboxEvents,
        int historyEvents,
        int receipts)
    {
        await using var command = new NpgsqlCommand("""
            SELECT
                (SELECT count(*) FROM accounting.opening_balance_documents WHERE organization_id=@organization_id),
                (SELECT count(*) FROM accounting.journals WHERE organization_id=@organization_id),
                (SELECT count(*) FROM accounting.audit_outbox_events
                  WHERE payload->>'organizationId'=@organization_id_text),
                (SELECT count(*) FROM accounting.opening_balance_document_history history
                  JOIN accounting.opening_balance_documents document USING(document_id)
                 WHERE document.organization_id=@organization_id),
                (SELECT count(*) FROM accounting.opening_balance_command_receipts receipt
                  JOIN accounting.opening_balance_documents document USING(document_id)
                 WHERE document.organization_id=@organization_id);
            """, connection);
        command.Parameters.Add("organization_id", NpgsqlDbType.Uuid).Value = organizationId;
        command.Parameters.Add("organization_id_text", NpgsqlDbType.Text).Value = organizationId.ToString("D");
        await using var reader = await command.ExecuteReaderAsync();
        Assert.True(await reader.ReadAsync());
        Assert.Equal((long)documents, reader.GetInt64(0));
        Assert.Equal((long)journals, reader.GetInt64(1));
        Assert.Equal((long)outboxEvents, reader.GetInt64(2));
        Assert.Equal((long)historyEvents, reader.GetInt64(3));
        Assert.Equal((long)receipts, reader.GetInt64(4));
    }

    private static async Task<int> ScalarIntAsync(NpgsqlConnection connection, string sql)
    {
        await using var command = new NpgsqlCommand(sql, connection);
        return (int)(await command.ExecuteScalarAsync() ?? throw new InvalidOperationException("The scalar query returned NULL."));
    }

    private static async Task ExecuteAsync(NpgsqlConnection connection, string sql)
    {
        await using var command = new NpgsqlCommand(sql, connection);
        await command.ExecuteNonQueryAsync();
    }

    private sealed record PeriodFixture(
        Guid PeriodId,
        Guid OrganizationId,
        DateOnly StartsOn,
        DateOnly EndsOn);
}
