using System.Data.Common;
using System.Text.Json;
using MDGsm.Accounting.Application;
using MDGsm.Accounting.Contracts;
using Npgsql;
using NpgsqlTypes;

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
            c.group_code,c.group_ordinal::integer,c.group_title_fa,c.account_id,c.account_code,
            c.title_fa,c.title_en,c.title_version,c.title_decision_ref,c.hierarchy_version,
            c.canonical_level,c.parent_node_code,c.parent_node_kind,c.parent_account_code,
            c.definition_version,c.canonical_status,c.account_status,c.release_scope,c.posting_eligibility,
            c.postable,c.direct_posting_allowed,c.account_class,c.nature,c.normal_balance,
            c.effective_from,c.effective_to,c.subledger_contract,c.tax_mode_constraint,c.definition_reason,
            c.registry_source_ref,c.registry_source_version::integer,c.registry_source_locator,
            c.hierarchy_source_ref,c.hierarchy_source_version::integer,c.hierarchy_decision_ref,
            c.hierarchy_decision_version::integer,c.feature_evidence::text,c.definition_sources::text,
            c.hierarchy_sources::text,c.subledger_contract_version::integer,c.gl_owner_module,
            c.data_owner_module,c.source_owner_module,c.subledger_contract_status,c.subledger_type,
            c.reconciliation_method,c.gl_control_account_code,c.required_dimensions,c.required_source_evidence,
            c.subledger_contract_payload::text,c.subledger_posting_eligibility,c.runtime_reconciliation_enabled,
            access.evaluated_on,
            access.manual_status,access.manual_authorization_definition_version,access.manual_authorization_version,
            access.manual_disposition,access.manual_effective_from,access.manual_effective_to,
            access.manual_decision_ref,access.manual_decision_version,access.manual_source_ref,
            access.manual_source_sha256,access.manual_source_locator,access.manual_blocker_code,
            access.opening_status,access.opening_account_definition_version,access.opening_eligibility_version,
            access.opening_disposition,access.opening_normal_side,access.opening_decision_ref,
            access.opening_decision_version,access.opening_source_ref,access.opening_source_sha256,
            access.opening_source_locator,access.opening_blocker_code,
            access.automatic_status,access.automatic_candidate_event_count,
            access.automatic_active_validator_count,access.automatic_accepted_rule_count,
            access.automatic_blocker_code,
            c.canonical_field_evidence::text
        FROM accounting.coa_current_chart_of_accounts c
        JOIN accounting.read_effective_coa_account_access(@effective_date) access
          ON access.account_id=c.account_id
         AND access.account_code=c.account_code
         AND access.definition_version=c.definition_version
        ORDER BY c.group_ordinal,c.canonical_level,c.account_code;
        """;

    public async Task<ChartOfAccountsQuerySnapshot> LoadAsync(
        DbConnection connection,
        DbTransaction transaction,
        DateOnly effectiveDate,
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
            npgsqlConnection, npgsqlTransaction, effectiveDate, cancellationToken).ConfigureAwait(false);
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

        return new ChartOfAccountsQuerySnapshot(effectiveDate, hierarchyVersions[0], groups, accounts);
    }

    private static async Task<IReadOnlyList<ChartOfAccountsAccountRow>> ReadAccountsAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        DateOnly effectiveDate,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand(AccountSql, connection, transaction);
        command.Parameters.Add("effective_date", NpgsqlDbType.Date).Value = effectiveDate;
        await using var reader = await command.ExecuteReaderAsync(cancellationToken).ConfigureAwait(false);
        var accounts = new List<ChartOfAccountsAccountRow>(81);

        while (await reader.ReadAsync(cancellationToken).ConfigureAwait(false))
        {
            var accountCode = reader.GetString(4);
            var features = DeserializeRequiredArray<ChartOfAccountsFeatureEvidenceDto>(
                reader.GetString(36), accountCode, "feature");
            var canonicalFields = DeserializeRequiredArray<ChartOfAccountsCanonicalFieldEvidenceDto>(
                reader.GetString(81), accountCode, "Domain Canonical field");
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

            var effectiveAccess = new ChartOfAccountsEffectiveAccessDto(
                accountCode, reader.GetInt32(14), reader.GetFieldValue<DateOnly>(52),
                new ChartOfAccountsManualAccessDto(
                    reader.GetString(53), NullableInt32(reader, 54), NullableInt32(reader, 55),
                    NullableString(reader, 56), NullableDate(reader, 57), NullableDate(reader, 58),
                    NullableString(reader, 59), NullableInt16AsInt32(reader, 60), NullableString(reader, 61),
                    NullableString(reader, 62)?.Trim(), NullableString(reader, 63), NullableString(reader, 64)),
                new ChartOfAccountsOpeningAccessDto(
                    reader.GetString(65), NullableInt32(reader, 66), NullableInt32(reader, 67),
                    NullableString(reader, 68), NullableString(reader, 69), NullableString(reader, 70),
                    NullableInt16AsInt32(reader, 71), NullableString(reader, 72), NullableString(reader, 73)?.Trim(),
                    NullableString(reader, 74), NullableString(reader, 75)),
                new ChartOfAccountsAutomaticAccessDto(
                    reader.GetString(76), reader.GetInt32(77), reader.GetInt32(78),
                    reader.GetInt32(79), NullableString(reader, 80)));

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
                canonicalFields,
                definitionSources,
                hierarchyEvidence,
                subledger,
                reader.GetString(2),
                reader.GetInt32(1),
                effectiveAccess));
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

    private static int? NullableInt32(NpgsqlDataReader reader, int ordinal) =>
        reader.IsDBNull(ordinal) ? null : reader.GetInt32(ordinal);

    private static int? NullableInt16AsInt32(NpgsqlDataReader reader, int ordinal) =>
        reader.IsDBNull(ordinal) ? null : reader.GetInt16(ordinal);

    private static string? NullableString(NpgsqlDataReader reader, int ordinal) =>
        reader.IsDBNull(ordinal) ? null : reader.GetString(ordinal);

    private static bool? NullableBoolean(NpgsqlDataReader reader, int ordinal) =>
        reader.IsDBNull(ordinal) ? null : reader.GetBoolean(ordinal);

    private static DateOnly? NullableDate(NpgsqlDataReader reader, int ordinal) =>
        reader.IsDBNull(ordinal) ? null : reader.GetFieldValue<DateOnly>(ordinal);
}
