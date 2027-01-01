using System.Data;
using MDGsm.Accounting.Application;
using MDGsm.Accounting.Infrastructure;
using Npgsql;
using Xunit;

namespace MDGsm.Domain.Tests.Accounting;

public sealed class AccountClassVocabularyPostgresIntegrationTests
{
    [Fact]
    [Trait("Category", "Integration")]
    public async Task PostgreSql18_reads_only_the_approved_view_as_runtime_and_keeps_evidence_tables_private()
    {
        var connectionString = Environment.GetEnvironmentVariable("MDGSM_ACCOUNTING_TEST_CONNECTION_STRING");
        Assert.False(string.IsNullOrWhiteSpace(connectionString),
            "The isolated PostgreSQL 18 integration connection string is required.");

        await using var dataSource = NpgsqlDataSource.Create(connectionString!);
        await using var connection = await dataSource.OpenConnectionAsync();

        var serverVersion = await connection.QueryServerVersionAsync();
        Assert.StartsWith("18.", serverVersion, StringComparison.Ordinal);

        await using (var markerCommand = new NpgsqlCommand(
            "SELECT COALESCE(shobj_description(d.oid,'pg_database'),'') FROM pg_database d WHERE d.datname=current_database();",
            connection))
        {
            var marker = (string?)await markerCommand.ExecuteScalarAsync();
            Assert.StartsWith("MDGSM_DISPOSABLE_TEST_DB;", marker, StringComparison.Ordinal);
        }

        await using (var roleCommand = new NpgsqlCommand("SET ROLE mdgsm_runtime;", connection))
            await roleCommand.ExecuteNonQueryAsync();

        await using var transaction = await connection.BeginTransactionAsync(IsolationLevel.RepeatableRead);
        var service = new AccountClassVocabularyService(new PostgresAccountClassVocabularyQueryStore());

        var catalog = await service.GetApprovedCatalogAsync(
            connection, transaction, CancellationToken.None);

        Assert.Equal("AccountClassVocabulary/1.0", catalog.ContractVersion);
        Assert.Equal(0, catalog.ItemCount);
        Assert.Empty(catalog.Items);

        await using (var aclCommand = new NpgsqlCommand(
            """
            SELECT
                has_table_privilege(current_user,'accounting.coa_account_class_vocabulary','SELECT'),
                has_table_privilege(current_user,'accounting.coa_owner_decision_field_bindings','SELECT'),
                has_table_privilege(current_user,'accounting.coa_current_account_class_vocabulary','SELECT');
            """,
            connection,
            transaction))
        await using (var reader = await aclCommand.ExecuteReaderAsync())
        {
            Assert.True(await reader.ReadAsync());
            Assert.False(reader.GetBoolean(0));
            Assert.False(reader.GetBoolean(1));
            Assert.True(reader.GetBoolean(2));
        }

        await Assert.ThrowsAsync<AccountClassNotApprovedException>(() =>
            service.RequireApprovedAsync(
                connection, transaction, "ASSET", CancellationToken.None));

        await transaction.RollbackAsync();
    }
}

internal static class AccountClassVocabularyPostgresTestExtensions
{
    public static async Task<string> QueryServerVersionAsync(this NpgsqlConnection connection)
    {
        await using var command = new NpgsqlCommand("SHOW server_version;", connection);
        return (string)(await command.ExecuteScalarAsync()
            ?? throw new InvalidOperationException("PostgreSQL server_version was not returned."));
    }
}
