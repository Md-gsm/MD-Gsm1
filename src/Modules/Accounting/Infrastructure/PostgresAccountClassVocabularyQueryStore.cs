using System.Data;
using System.Data.Common;
using MDGsm.Accounting.Application;
using Npgsql;

namespace MDGsm.Accounting.Infrastructure;

/// <summary>
/// Reads only the database's latest approved AccountClass projection.
/// The vocabulary source tables remain inaccessible to application roles.
/// </summary>
public sealed class PostgresAccountClassVocabularyQueryStore : IAccountClassVocabularyQueryStore
{
    private const string Query = """
        SELECT
            class_code,
            definition_version::integer,
            label_fa,
            label_en,
            semantic_definition,
            statement_placement,
            compatibility_contract::text,
            decision_ref,
            decision_version::integer,
            architecture_decision_ref,
            architecture_decision_version::integer,
            source_ref,
            source_version::integer,
            source_locator
        FROM accounting.coa_current_account_class_vocabulary
        ORDER BY class_code;
        """;

    public async Task<IReadOnlyList<AccountClassVocabularyRow>> LoadApprovedAsync(
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(connection);
        ArgumentNullException.ThrowIfNull(transaction);
        cancellationToken.ThrowIfCancellationRequested();

        if (connection is not NpgsqlConnection npgsqlConnection ||
            transaction is not NpgsqlTransaction npgsqlTransaction ||
            !ReferenceEquals(npgsqlTransaction.Connection, npgsqlConnection) ||
            npgsqlConnection.State != ConnectionState.Open)
        {
            throw new InvalidOperationException(
                "AccountClass vocabulary reads require the active Npgsql connection and transaction.");
        }

        await using var command = new NpgsqlCommand(Query, npgsqlConnection, npgsqlTransaction);
        await using var reader = await command.ExecuteReaderAsync(cancellationToken).ConfigureAwait(false);
        var rows = new List<AccountClassVocabularyRow>();

        while (await reader.ReadAsync(cancellationToken).ConfigureAwait(false))
        {
            rows.Add(new AccountClassVocabularyRow(
                reader.GetString(0),
                reader.GetInt32(1),
                reader.GetString(2),
                reader.GetString(3),
                reader.GetString(4),
                reader.GetString(5),
                reader.GetString(6),
                reader.GetString(7),
                reader.GetInt32(8),
                reader.GetString(9),
                reader.GetInt32(10),
                reader.GetString(11),
                reader.GetInt32(12),
                reader.GetString(13)));
        }

        return rows;
    }
}
