using MDGsm.Accounting.Application;
using MDGsm.Accounting.Domain;
using MDGsm.Accounting.Infrastructure;
using Npgsql;
using Xunit;

namespace MDGsm.Domain.Tests.Accounting;

public sealed class GenericPostingPostgresIntegrationTests
{
    [Fact]
    [Trait("Category", "Integration")]
    public async Task PostgreSql18_migration_0053_preserves_opening_ledger_and_seeds_no_posting_authority()
    {
        var connectionString = Environment.GetEnvironmentVariable("MDGSM_ACCOUNTING_TEST_CONNECTION_STRING");
        Assert.False(string.IsNullOrWhiteSpace(connectionString),
            "The isolated PostgreSQL 18 integration connection string is required.");

        await using var dataSource = NpgsqlDataSource.Create(connectionString!);
        await using var connection = await dataSource.OpenConnectionAsync();
        await AssertDisposablePostgreSql18Async(connection);

        // The Finance/Persons integration pipeline shares this disposable database.
        // Keep both snapshots on one read-only MVCC view so another test's committed
        // Opening Balance fixture cannot look like a mutation by Migration 0053.
        await using var snapshotTransaction = await connection.BeginTransactionAsync(
            System.Data.IsolationLevel.RepeatableRead);
        await using (var readOnly = new NpgsqlCommand(
            "SET TRANSACTION READ ONLY;", connection, snapshotTransaction))
        {
            await readOnly.ExecuteNonQueryAsync();
        }

        var counts = await ReadCoreCountsAsync(connection, snapshotTransaction);
        Assert.Equal(0L, counts.ActiveSourceValidators);
        Assert.Equal(0L, counts.PostingRules);
        Assert.Equal(0L, counts.ApprovedTaxPolicies);
        Assert.Equal(0L, counts.PostingReceipts);
        Assert.Equal(0L, counts.PostingHistory);
        Assert.Equal(0L, counts.GeneralPostingJournals);
        Assert.Equal(0L, counts.JournalsWithoutOpeningDocument);
        Assert.Equal(0L, counts.OpeningDocumentsWithoutJournal);
        Assert.Equal(counts.OpeningDocuments, counts.OpeningBalanceJournals);
        Assert.Equal(81L, counts.UsableAccounts);
        Assert.Equal(0L, counts.AccountsNotBlocked);

        var eventCode = await ScalarStringAsync(connection, snapshotTransaction, """
            SELECT event_code
              FROM accounting.coa_financial_events
             ORDER BY event_code
             LIMIT 1;
            """);
        var accountCode = await ScalarStringAsync(connection, snapshotTransaction, """
            SELECT account_code
              FROM accounting.coa_current_chart_of_accounts
             WHERE account_code<>'110809'
             ORDER BY account_code
             LIMIT 1;
            """);

        var sourceModules = new PostgresPostingSourceModuleCatalog(dataSource);
        var activeValidatorVersion = await sourceModules.FindActiveValidatorVersionAsync(
            "Sales", "SALE_FINALIZED", CancellationToken.None);
        Assert.Null(activeValidatorVersion);

        var rules = new PostgresPostingRuleCatalog(dataSource);
        var acceptedRule = await rules.FindAsync(eventCode, new DateOnly(2026, 1, 1), CancellationToken.None);
        Assert.Null(acceptedRule);

        var taxMatrices = new PostgresPostingTaxMatrixCatalog(dataSource);
        var validatedSourceEvent = new ValidatedPostingSourceEvent(
            "Sales", "sale-document-001", "sale-event-001", "SALE_FINALIZED",
            eventCode, "1", Guid.CreateVersion7(), Guid.CreateVersion7(),
            new DateOnly(2026, 1, 1), true, new string('a', 64),
            "test-source-evidence", "test-actor", "test-audit-correlation",
            new Dictionary<string, string>(StringComparer.Ordinal)
            {
                ["amount_irr"] = "100",
                ["net_amount_irr"] = "100",
                ["tax_item_service_classification"] = "GENERAL_GOODS",
                ["tax_taxpayer_status"] = "REGISTERED",
                ["tax_jurisdiction_code"] = "IR"
            });
        var taxMatrix = await taxMatrices.FindForOrganizationAsync(
            validatedSourceEvent, CancellationToken.None);
        Assert.Null(taxMatrix);

        var accounts = new PostgresAccountCatalog(dataSource);
        var account = await accounts.FindByCodeAsync(accountCode, CancellationToken.None);
        Assert.NotNull(account);
        Assert.Equal(AccountStatus.Active, account!.Status);
        Assert.False(account.Postable ?? true);
        Assert.False(account.DirectPostingAllowed ?? true);
        Assert.False(account.CanAutomatedPost(eventCode, new DateOnly(2026, 1, 1), recognitionEvidencePresent: true));
        Assert.False(account.CanManualPost(eventCode, new DateOnly(2026, 1, 1), recognitionEvidencePresent: true));

        var period = await ReadFirstFiscalPeriodAsync(connection, snapshotTransaction);
        if (period is not null)
        {
            var periods = new PostgresFiscalPeriodCatalog(dataSource);
            var resolved = await periods.FindByIdentityAsync(
                period.OrganizationId,
                period.PeriodId,
                period.StartsOn,
                CancellationToken.None);
            Assert.NotNull(resolved);
            Assert.Equal(period.PeriodId, resolved!.PeriodId);
            Assert.Equal(period.OrganizationId, resolved.OrganizationId);
        }

        // Migration 0053 is infrastructure custody only. This acceptance suite proves
        // the gates are still closed; it does not manufacture an Accepted Rule or
        // a postable account merely to force a successful business posting.
        var after = await ReadCoreCountsAsync(connection, snapshotTransaction);
        Assert.Equal(counts, after);
        await snapshotTransaction.CommitAsync();
    }

    private static async Task AssertDisposablePostgreSql18Async(NpgsqlConnection connection)
    {
        await using var command = new NpgsqlCommand(
            "SELECT current_setting('server_version_num')::integer, " +
            "COALESCE(shobj_description((SELECT oid FROM pg_database WHERE datname=current_database()),'pg_database'),'');",
            connection);
        await using var reader = await command.ExecuteReaderAsync();
        Assert.True(await reader.ReadAsync());
        Assert.Equal(18, reader.GetInt32(0) / 10000);
        Assert.Contains("MDGSM_DISPOSABLE_TEST_DB", reader.GetString(1), StringComparison.Ordinal);
    }

    private static async Task<CoreCounts> ReadCoreCountsAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction)
    {
        await using var command = new NpgsqlCommand("""
            SELECT
                (SELECT count(*) FROM accounting.posting_source_module_registry),
                (SELECT count(*) FROM accounting.posting_rule_versions WHERE status='ACCEPTED'),
                (SELECT count(*) FROM accounting.tax_matrix_versions WHERE status='APPROVED') + (SELECT count(*) FROM accounting.tax_matrix_entries WHERE entry_status='APPROVED'),
                (SELECT count(*) FROM accounting.posting_command_receipts),
                (SELECT count(*) FROM accounting.posting_history),
                (SELECT count(*) FROM accounting.journals WHERE posting_origin='GENERAL_POSTING'),
                (SELECT count(*) FROM accounting.journals j
                  LEFT JOIN accounting.opening_balance_documents d ON d.document_id=j.source_document_id
                 WHERE j.posting_origin<>'OPENING_BALANCE' OR j.source_document_id IS NULL OR d.document_id IS NULL),
                (SELECT count(*) FROM accounting.opening_balance_documents d
                  LEFT JOIN accounting.journals j ON j.source_document_id=d.document_id
                 WHERE d.status='FINALIZED' AND j.journal_id IS NULL),
                (SELECT count(*) FROM accounting.opening_balance_documents WHERE status='FINALIZED'),
                (SELECT count(*) FROM accounting.journals WHERE posting_origin='OPENING_BALANCE'),
                (SELECT count(*) FROM accounting.coa_current_chart_of_accounts WHERE account_code<>'110809'),
                (SELECT count(*) FROM accounting.coa_current_chart_of_accounts
                  WHERE account_code<>'110809'
                    AND (posting_eligibility<>'BLOCKED' OR postable IS TRUE OR direct_posting_allowed IS TRUE));
            """, connection, transaction);
        await using var reader = await command.ExecuteReaderAsync();
        Assert.True(await reader.ReadAsync());
        return new CoreCounts(
            reader.GetInt64(0),reader.GetInt64(1),reader.GetInt64(2),reader.GetInt64(3),
            reader.GetInt64(4),reader.GetInt64(5),reader.GetInt64(6),reader.GetInt64(7),
            reader.GetInt64(8),reader.GetInt64(9),reader.GetInt64(10),reader.GetInt64(11));
    }

    private static async Task<string> ScalarStringAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        string sql)
    {
        await using var command = new NpgsqlCommand(sql, connection, transaction);
        return (string)(await command.ExecuteScalarAsync() ??
            throw new InvalidOperationException("The expected canonical Accounting scalar was absent."));
    }

    private static async Task<PeriodFixture?> ReadFirstFiscalPeriodAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction)
    {
        await using var command = new NpgsqlCommand("""
            SELECT organization_id,period_id,starts_on
              FROM accounting.fiscal_periods
             ORDER BY starts_on,period_id
             LIMIT 1;
            """, connection, transaction);
        await using var reader = await command.ExecuteReaderAsync();
        if (!await reader.ReadAsync())
            return null;
        return new PeriodFixture(
            reader.GetGuid(0),reader.GetGuid(1),reader.GetFieldValue<DateOnly>(2));
    }

    private sealed record CoreCounts(
        long ActiveSourceValidators,
        long PostingRules,
        long ApprovedTaxPolicies,
        long PostingReceipts,
        long PostingHistory,
        long GeneralPostingJournals,
        long JournalsWithoutOpeningDocument,
        long OpeningDocumentsWithoutJournal,
        long OpeningDocuments,
        long OpeningBalanceJournals,
        long UsableAccounts,
        long AccountsNotBlocked);

    private sealed record PeriodFixture(Guid OrganizationId,Guid PeriodId,DateOnly StartsOn);
}
