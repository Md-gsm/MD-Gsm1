using System.Data.Common;
using System.Text.Json;
using MDGsm.Accounting.Application;
using MDGsm.Accounting.Contracts;
using Npgsql;

namespace MDGsm.Accounting.Infrastructure;

/// <summary>
/// Read-only projection over the immutable COA definitions, approved titles,
/// canonical hierarchy, feature evidence and subledger contracts.
/// It never writes to the Accounting schema.
/// </summary>
public sealed class PostgresChartOfAccountsQueryStore : IChartOfAccountsQueryStore
{
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web)
    {
        PropertyNameCaseInsensitive = true
    };

    private const string AccountSql = """
        WITH current_hierarchy AS (
            SELECT max(hierarchy_version) AS hierarchy_version
              FROM accounting.coa_account_hierarchy_versions
        )
        SELECT
            h.hierarchy_version,
            r.account_code,
            r.account_id,
            d.definition_version,
            d.account_status,
            d.canonical_status,
            d.release_scope,
            d.posting_eligibility,
            d.account_class,
            d.nature,
            d.normal_balance,
            d.postable,
            d.direct_posting_allowed,
            d.effective_from,
            d.effective_to,
            d.subledger_contract,
            d.tax_mode_constraint,
            d.definition_reason,
            d.title_version,
            d.approved_title_fa,
            d.approved_title_en,
            d.title_decision_ref,
            h.canonical_level,
            h.account_group_code,
            h.parent_node_code,
            h.parent_node_kind,
            h.parent_account_code,
            hv.source_ref,
            hv.source_version::integer,
            hv.decision_ref,
            hv.decision_version::integer,
            r.source_ref,
            r.source_version::integer,
            r.source_locator,
            sc.contract_version::integer,
            sc.contract_status,
            sc.data_owner_module,
            sc.source_owner_module,
            sc.subledger_type,
            sc.reconciliation_method,
            sc.gl_control_account_code,
            sc.required_dimensions,
            sc.required_source_evidence,
            sc.contract_payload::text,
            COALESCE(feature_rows.items, '[]'::jsonb)::text
        FROM accounting.coa_account_registry r
        JOIN accounting.coa_current_account_catalog d
          ON d.account_code = r.account_code
        JOIN current_hierarchy ch ON TRUE
        JOIN accounting.coa_account_hierarchy_nodes h
          ON h.account_code = r.account_code
         AND h.hierarchy_version = ch.hierarchy_version
         AND h.account_id = r.account_id
        JOIN accounting.coa_account_hierarchy_versions hv
          ON hv.hierarchy_version = h.hierarchy_version
        LEFT JOIN accounting.coa_current_subledger_contracts sc
          ON sc.account_code = r.account_code
        LEFT JOIN LATERAL (
            SELECT jsonb_agg(
                jsonb_build_object(
                    'featureName', f.feature_name,
                    'featureStatus', f.feature_status,
                    'canonicalValue', f.canonical_value,
                    'candidateValue', f.candidate_value,
                    'sourceKind', f.source_kind,
                    'sourceEvidenceStatus', f.source_evidence_status,
                    'sourceRef', f.source_ref,
                    'sourceVersion', f.source_version,
                    'sourceLocator', f.source_locator,
                    'decisionRef', f.decision_ref,
                    'decisionVersion', f.decision_version,
                    'rationale', f.rationale
                ) ORDER BY f.feature_name
            ) AS items
              FROM accounting.coa_current_account_canonical_features f
             WHERE f.account_code = r.account_code
        ) feature_rows ON TRUE
        WHERE r.record_kind = 'ACCOUNT'
        ORDER BY h.account_group_code, h.canonical_level, r.account_code;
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
            throw new InvalidOperationException("The COA PostgreSQL reader requires its active Npgsql connection and transaction.");

        var hierarchyVersion = await ReadHierarchyVersionAsync(
            npgsqlConnection, npgsqlTransaction, cancellationToken).ConfigureAwait(false);
        var groups = await ReadGroupsAsync(
            npgsqlConnection, npgsqlTransaction, cancellationToken).ConfigureAwait(false);
        var accounts = await ReadAccountsAsync(
            npgsqlConnection, npgsqlTransaction, cancellationToken).ConfigureAwait(false);
        var registeredAccountCount = await ReadRegisteredAccountCountAsync(
            npgsqlConnection, npgsqlTransaction, cancellationToken).ConfigureAwait(false);

        if (accounts.Count != registeredAccountCount)
            throw new InvalidDataException(
                $"The COA read model returned {accounts.Count} accounts but the immutable registry contains {registeredAccountCount}.");

        return new ChartOfAccountsQuerySnapshot(hierarchyVersion, groups, accounts);
    }

    private static async Task<int> ReadHierarchyVersionAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand(
            "SELECT max(hierarchy_version) FROM accounting.coa_account_hierarchy_versions;",
            connection,
            transaction);
        var value = await command.ExecuteScalarAsync(cancellationToken).ConfigureAwait(false);
        if (value is not int version || version <= 0)
            throw new InvalidDataException("No accepted COA hierarchy version is present in Accounting.");
        return version;
    }

    private static async Task<int> ReadRegisteredAccountCountAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand(
            "SELECT count(*)::integer FROM accounting.coa_account_registry WHERE record_kind='ACCOUNT';",
            connection,
            transaction);
        return (int)(await command.ExecuteScalarAsync(cancellationToken).ConfigureAwait(false)
            ?? throw new InvalidDataException("The COA registry account count is unavailable."));
    }

    private static async Task<IReadOnlyList<ChartOfAccountsGroupRow>> ReadGroupsAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        const string sql = """
            SELECT group_code, title_fa, group_ordinal::integer
              FROM accounting.coa_account_groups
             ORDER BY group_ordinal, group_code;
            """;
        await using var command = new NpgsqlCommand(sql, connection, transaction);
        await using var reader = await command.ExecuteReaderAsync(cancellationToken).ConfigureAwait(false);
        var groups = new List<ChartOfAccountsGroupRow>();
        while (await reader.ReadAsync(cancellationToken).ConfigureAwait(false))
        {
            groups.Add(new ChartOfAccountsGroupRow(
                reader.GetString(0).Trim(),
                reader.GetString(1),
                reader.GetInt32(2)));
        }
        return groups;
    }

    private static async Task<IReadOnlyList<ChartOfAccountsAccountRow>> ReadAccountsAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand(AccountSql, connection, transaction);
        await using var reader = await command.ExecuteReaderAsync(cancellationToken).ConfigureAwait(false);
        var accounts = new List<ChartOfAccountsAccountRow>();

        while (await reader.ReadAsync(cancellationToken).ConfigureAwait(false))
        {
            var featuresJson = reader.GetString(44);
            var features = JsonSerializer.Deserialize<ChartOfAccountsFeatureEvidenceDto[]>(
                featuresJson, JsonOptions) ?? throw new InvalidDataException(
                    $"COA feature evidence for {reader.GetString(1)} could not be decoded.");

            ChartOfAccountsSubledgerContractDto? subledger = null;
            if (!reader.IsDBNull(34))
            {
                subledger = new ChartOfAccountsSubledgerContractDto(
                    reader.GetInt32(34),
                    reader.GetString(35),
                    reader.GetString(36),
                    reader.GetString(37),
                    reader.GetString(38),
                    reader.GetString(39),
                    NullableString(reader, 40),
                    reader.IsDBNull(41) ? Array.Empty<string>() : reader.GetFieldValue<string[]>(41),
                    reader.IsDBNull(42) ? Array.Empty<string>() : reader.GetFieldValue<string[]>(42),
                    reader.GetString(43));
            }

            accounts.Add(new ChartOfAccountsAccountRow(
                reader.GetGuid(2),
                reader.GetString(1),
                reader.GetString(19),
                reader.GetString(20),
                reader.GetInt32(3),
                reader.GetInt32(0),
                reader.GetInt16(22),
                reader.GetString(23).Trim(),
                reader.GetString(24),
                reader.GetString(25),
                NullableString(reader, 26),
                NullableString(reader, 4),
                reader.GetString(5),
                reader.GetString(6),
                reader.GetString(7),
                NullableString(reader, 8),
                NullableString(reader, 9),
                NullableString(reader, 10),
                NullableBoolean(reader, 11),
                NullableBoolean(reader, 12),
                NullableDate(reader, 13),
                NullableDate(reader, 14),
                NullableString(reader, 15),
                NullableString(reader, 16),
                reader.GetString(17),
                reader.GetInt32(18),
                reader.GetString(21),
                reader.GetString(31),
                reader.GetInt32(32),
                reader.GetString(33),
                reader.GetString(27),
                reader.GetInt32(28),
                reader.GetString(29),
                reader.GetInt32(30),
                features,
                subledger));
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
