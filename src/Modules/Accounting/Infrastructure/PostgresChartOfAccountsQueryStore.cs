using System.Data.Common;
using System.Text.Json;
using MDGsm.Accounting.Application;
using MDGsm.Accounting.Contracts;
using Npgsql;

namespace MDGsm.Accounting.Infrastructure;

/// <summary>
/// Reads the single Accounting-owned, immutable COA projection. The application
/// Runtime role is intentionally granted SELECT on this view only, not its sources.
/// </summary>
public sealed class PostgresChartOfAccountsQueryStore : IChartOfAccountsQueryStore
{
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web)
    {
        PropertyNameCaseInsensitive = true
    };

    private const string AccountSql = """
        SELECT
            group_code,
            group_ordinal::integer,
            group_title_fa,
            account_id,
            account_code,
            title_fa,
            title_en,
            title_version,
            title_decision_ref,
            hierarchy_version,
            canonical_level,
            parent_node_code,
            parent_node_kind,
            parent_account_code,
            definition_version,
            canonical_status,
            account_status,
            release_scope,
            posting_eligibility,
            postable,
            direct_posting_allowed,
            account_class,
            nature,
            normal_balance,
            effective_from,
            effective_to,
            subledger_contract,
            tax_mode_constraint,
            definition_reason,
            registry_source_ref,
            registry_source_version::integer,
            registry_source_locator,
            hierarchy_source_ref,
            hierarchy_source_version::integer,
            hierarchy_decision_ref,
            hierarchy_decision_version::integer,
            feature_evidence::text,
            subledger_contract_version::integer,
            gl_owner_module,
            data_owner_module,
            source_owner_module,
            subledger_contract_status,
            subledger_type,
            reconciliation_method,
            gl_control_account_code,
            required_dimensions,
            required_source_evidence,
            subledger_contract_payload::text,
            subledger_posting_eligibility,
            runtime_reconciliation_enabled
        FROM accounting.coa_current_chart_of_accounts
        ORDER BY group_ordinal, canonical_level, account_code;
        """;

    public async Task<ChartOfAccountsQuerySnapshot> LoadAsync(
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(connection);
        ArgumentNullException.ThrowIfNull(transaction);

        if (connection is not NpgsqlConnection npgsqlConnection ||
            transaction is not NpgsqlTransaction npgsqlTransaction ||
            !ReferenceEquals(npgsqlTransaction.Connection, npgsqlConnection) ||
            npgsqlConnection.State != System.Data.ConnectionState.Open)
        {
            throw new InvalidOperationException(
                "The COA PostgreSQL reader requires its active Npgsql connection and transaction.");
        }

        var accounts = await ReadAccountsAsync(
            npgsqlConnection, npgsqlTransaction, cancellationToken).ConfigureAwait(false);
        if (accounts.Count != 81)
            throw new InvalidDataException(
                $"The immutable COA read projection must contain exactly 81 usable accounts; received {accounts.Count}.");

        var hierarchyVersions = accounts.Select(account => account.HierarchyVersion)
            .Distinct()
            .ToArray();
        if (hierarchyVersions.Length != 1 || hierarchyVersions[0] <= 0)
            throw new InvalidDataException("The COA projection must contain exactly one accepted hierarchy version.");

        var groups = accounts
            .GroupBy(account => account.AccountGroupCode, StringComparer.Ordinal)
            .Select(group => group.First())
            .OrderBy(account => account.AccountGroupCode, StringComparer.Ordinal)
            .Select(account => new ChartOfAccountsGroupRow(
                account.AccountGroupCode,
                account.GroupTitleFa,
                account.GroupOrdinal))
            .ToArray();

        return new ChartOfAccountsQuerySnapshot(hierarchyVersions[0], groups, accounts);
    }

    private static async Task<IReadOnlyList<ChartOfAccountsAccountRow>> ReadAccountsAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand(AccountSql, connection, transaction);
        await using var reader = await command.ExecuteReaderAsync(cancellationToken).ConfigureAwait(false);
        var accounts = new List<ChartOfAccountsAccountRow>(81);

        while (await reader.ReadAsync(cancellationToken).ConfigureAwait(false))
        {
            var accountCode = reader.GetString(5);
            var featuresJson = reader.GetString(40);
            var features = JsonSerializer.Deserialize<ChartOfAccountsFeatureEvidenceDto[]>(
                featuresJson, JsonOptions) ?? throw new InvalidDataException(
                    $"COA feature evidence for {accountCode} could not be decoded.");

            ChartOfAccountsSubledgerContractDto? subledger = null;
            if (!reader.IsDBNull(43))
            {
                subledger = new ChartOfAccountsSubledgerContractDto(
                    reader.GetInt32(43),
                    reader.GetString(47),
                    reader.GetString(44),
                    reader.GetString(45),
                    reader.GetString(46),
                    reader.GetString(48),
                    reader.GetString(49),
                    NullableString(reader, 50),
                    reader.IsDBNull(51) ? Array.Empty<string>() : reader.GetFieldValue<string[]>(51),
                    reader.IsDBNull(52) ? Array.Empty<string>() : reader.GetFieldValue<string[]>(52),
                    reader.GetString(53),
                    reader.GetString(54),
                    reader.GetBoolean(55));
            }

            accounts.Add(new ChartOfAccountsAccountRow(
                reader.GetGuid(4),
                accountCode,
                reader.GetString(6),
                reader.GetString(7),
                reader.GetInt32(16),
                reader.GetInt32(10),
                reader.GetInt16(11),
                reader.GetString(0).Trim(),
                reader.GetString(12),
                reader.GetString(13),
                NullableString(reader, 15),
                NullableString(reader, 18),
                reader.GetString(17),
                reader.GetString(19),
                reader.GetString(20),
                NullableString(reader, 23),
                NullableString(reader, 24),
                NullableString(reader, 25),
                NullableBoolean(reader, 21),
                NullableBoolean(reader, 22),
                NullableDate(reader, 26),
                NullableDate(reader, 27),
                NullableString(reader, 28),
                NullableString(reader, 29),
                reader.GetString(32),
                reader.GetInt32(8),
                reader.GetString(9),
                reader.GetString(33),
                reader.GetInt32(34),
                reader.GetString(35),
                reader.GetString(36),
                reader.GetInt32(37),
                reader.GetString(38),
                reader.GetInt32(39),
                features,
                subledger,
                reader.GetString(2),
                reader.GetInt32(1)));
        }

        return accounts;
    }

    private static string? NullableString(NpgsqlDataReader reader, int ordinal) =>
        reader.IsDBNull(ordinal) ? null : reader.GetString(ordinal);

    private static bool? NullableBoolean(NpgsqlDataReader reader, int ordinal) =>
        reader.IsDBNull(ordinal) ? null : reader.GetBoolean(ordinal);

    private static DateOnly? NullableDate(NpgsqlDataReader reader, int ordinal) =>
        reader.IsDBNull(ordinal) ? null : reader.GetFieldValue<DateOnly>(ordinal);
}
