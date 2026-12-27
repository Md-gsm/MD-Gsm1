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
            definition_sources::text,
            hierarchy_sources::text,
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
            var accountCode = reader.GetString(4);
            var features = DeserializeRequiredArray<ChartOfAccountsFeatureEvidenceDto>(
                reader.GetString(36), accountCode, "feature");
            var definitionSources = DeserializeRequiredArray<ChartOfAccountsDefinitionEvidenceDto>(
                reader.GetString(37), accountCode, "definition source");
            ValidateDefinitionEvidence(accountCode, definitionSources);

            var hierarchyEvidence = DeserializeRequiredArray<ChartOfAccountsHierarchyEvidenceDto>(
                reader.GetString(38), accountCode, "hierarchy provenance");
            if (hierarchyEvidence.Length != 3)
                throw new InvalidDataException(
                    $"COA hierarchy provenance for {accountCode} must contain exactly three attribute records.");

            ChartOfAccountsSubledgerContractDto? subledger = null;
            if (!reader.IsDBNull(39))
            {
                subledger = new ChartOfAccountsSubledgerContractDto(
                    reader.GetInt32(39),
                    reader.GetString(43),
                    reader.GetString(40),
                    reader.GetString(41),
                    reader.GetString(42),
                    reader.GetString(44),
                    reader.GetString(45),
                    NullableString(reader, 46),
                    reader.IsDBNull(47) ? Array.Empty<string>() : reader.GetFieldValue<string[]>(47),
                    reader.IsDBNull(48) ? Array.Empty<string>() : reader.GetFieldValue<string[]>(48),
                    reader.GetString(49),
                    reader.GetString(50),
                    reader.GetBoolean(51));
            }

            accounts.Add(new ChartOfAccountsAccountRow(
                reader.GetGuid(3),
                accountCode,
                reader.GetString(5),
                reader.GetString(6),
                reader.GetInt32(14),
                reader.GetInt32(9),
                reader.GetInt16(10),
                reader.GetString(0).Trim(),
                reader.GetString(11),
                reader.GetString(12),
                NullableString(reader, 13),
                NullableString(reader, 16),
                reader.GetString(15),
                reader.GetString(17),
                reader.GetString(18),
                NullableString(reader, 21),
                NullableString(reader, 22),
                NullableString(reader, 23),
                NullableBoolean(reader, 19),
                NullableBoolean(reader, 20),
                NullableDate(reader, 24),
                NullableDate(reader, 25),
                NullableString(reader, 26),
                NullableString(reader, 27),
                reader.GetString(28),
                reader.GetInt32(7),
                reader.GetString(8),
                reader.GetString(29),
                reader.GetInt32(30),
                reader.GetString(31),
                reader.GetString(32),
                reader.GetInt32(33),
                reader.GetString(34),
                reader.GetInt32(35),
                features,
                definitionSources,
                hierarchyEvidence,
                subledger,
                reader.GetString(2),
                reader.GetInt32(1)));
        }

        return accounts;
    }

    private static void ValidateDefinitionEvidence(
        string accountCode,
        IReadOnlyList<ChartOfAccountsDefinitionEvidenceDto> evidence)
    {
        if (evidence.Count == 0 ||
            evidence.Any(item => string.IsNullOrWhiteSpace(item.AttributeName) ||
                string.IsNullOrWhiteSpace(item.SourceKind) ||
                string.IsNullOrWhiteSpace(item.EvidenceStatus) ||
                string.IsNullOrWhiteSpace(item.SourceRef) ||
                item.SourceVersion <= 0 ||
                string.IsNullOrWhiteSpace(item.SourceLocator) ||
                item.SourceValue.ValueKind == System.Text.Json.JsonValueKind.Undefined ||
                (item.DecisionRef is null) != (item.DecisionVersion is null) ||
                (item.DecisionVersion is not null and <= 0)) ||
            evidence.Select(item => (item.AttributeName, item.SourceRef)).Distinct().Count() != evidence.Count)
        {
            throw new InvalidDataException(
                $"COA definition provenance for {accountCode} is incomplete or contains duplicate sources.");
        }
    }

    private static T[] DeserializeRequiredArray<T>(string json, string accountCode, string evidenceName)
    {
        try
        {
            return JsonSerializer.Deserialize<T[]>(json, JsonOptions) ??
                throw new InvalidDataException(
                    $"COA {evidenceName} for {accountCode} could not be decoded.");
        }
        catch (JsonException exception)
        {
            throw new InvalidDataException(
                $"COA {evidenceName} for {accountCode} contains invalid JSON.", exception);
        }
    }

    private static string? NullableString(NpgsqlDataReader reader, int ordinal) =>
        reader.IsDBNull(ordinal) ? null : reader.GetString(ordinal);

    private static bool? NullableBoolean(NpgsqlDataReader reader, int ordinal) =>
        reader.IsDBNull(ordinal) ? null : reader.GetBoolean(ordinal);

    private static DateOnly? NullableDate(NpgsqlDataReader reader, int ordinal) =>
        reader.IsDBNull(ordinal) ? null : reader.GetFieldValue<DateOnly>(ordinal);
}
