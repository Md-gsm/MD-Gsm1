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
/// Reads the single active validator version for an exact source-module/event-type pair.
/// Missing or ambiguous rows fail closed.
/// </summary>
public sealed class PostgresPostingSourceModuleCatalog : IPostingSourceModuleCatalog
{
    private readonly NpgsqlDataSource _dataSource;
    public PostgresPostingSourceModuleCatalog(NpgsqlDataSource dataSource) =>
        _dataSource = dataSource ?? throw new ArgumentNullException(nameof(dataSource));

    public async ValueTask<int?> FindActiveValidatorVersionAsync(
        string sourceModule, string sourceEventType, CancellationToken cancellationToken)
    {
        if (!HasCanonicalKey(sourceModule) || !HasCanonicalKey(sourceEventType))
            return null;

        await using var connection = await _dataSource.OpenConnectionAsync(cancellationToken);
        await using var command = new NpgsqlCommand("""
            SELECT validator_version
              FROM accounting.posting_source_module_registry
             WHERE source_module=@source_module
               AND source_event_type=@source_event_type
               AND status='ACTIVE'
             ORDER BY validator_version DESC
             LIMIT 2;
            """, connection);
        command.Parameters.Add("source_module", NpgsqlDbType.Text).Value = sourceModule;
        command.Parameters.Add("source_event_type", NpgsqlDbType.Text).Value = sourceEventType;
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            return null;
        var version = reader.GetInt32(0);
        if (version <= 0 || await reader.ReadAsync(cancellationToken))
            return null;
        return version;
    }

    private static bool HasCanonicalKey(string? value) =>
        !string.IsNullOrWhiteSpace(value) && value == value.Trim() && !value.Any(char.IsControl);
}

/// <summary>
/// Reads only immutable Accepted rule snapshots. The 0053 schema starts with no Accepted
/// rules; the catalog therefore returns null until a separately approved rule version exists.
/// </summary>
public sealed class PostgresPostingRuleCatalog : IPostingRuleCatalog
{
    private readonly NpgsqlDataSource _dataSource;

    public PostgresPostingRuleCatalog(NpgsqlDataSource dataSource) =>
        _dataSource = dataSource ?? throw new ArgumentNullException(nameof(dataSource));

    public async ValueTask<PostingRuleDefinition?> FindAsync(
        string financialEventId,
        DateOnly effectiveDate,
        CancellationToken cancellationToken)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(financialEventId);
        await using var connection = await _dataSource.OpenConnectionAsync(cancellationToken);
        await using var command = new NpgsqlCommand("""
            SELECT r.rule_definition::text, r.rule_sha256, r.source_event_type, r.rule_version, e.tax_mode
              FROM accounting.posting_rule_versions r
              JOIN accounting.coa_financial_events e ON e.event_code=r.financial_event_id
              JOIN accounting.posting_source_module_registry m
                ON m.source_module=r.source_module
               AND m.source_event_type=r.source_event_type
               AND m.validator_version=r.validator_version
               AND m.status='ACTIVE'
             WHERE r.financial_event_id=@financial_event_id
               AND r.status='ACCEPTED'
               AND effective_from<=@effective_date
               AND (effective_to IS NULL OR effective_to>=@effective_date)
             ORDER BY rule_version DESC
             LIMIT 2;
            """, connection);
        command.Parameters.Add("financial_event_id", NpgsqlDbType.Varchar).Value = financialEventId;
        command.Parameters.Add("effective_date", NpgsqlDbType.Date).Value = effectiveDate;

        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            return null;

        var definitionJson = reader.GetString(0);
        var expectedHash = reader.GetString(1);
        var sourceEventType = reader.GetString(2);
        var ruleVersion = reader.GetInt32(3);
        var financialEventTaxMode = reader.GetInt16(4);
        if (await reader.ReadAsync(cancellationToken))
            return null; // More than one simultaneously effective Accepted version is ambiguous.

        if (!string.Equals(CanonicalJsonSha256(definitionJson), expectedHash, StringComparison.Ordinal))
            return null;

        PostingRuleDefinition? rule;
        try
        {
            rule = JsonSerializer.Deserialize<PostingRuleDefinition>(definitionJson, JsonOptions);
        }
        catch (JsonException)
        {
            return null;
        }

        if (rule is null ||
            rule.Version != ruleVersion ||
            !string.Equals(rule.FinancialEventId, financialEventId, StringComparison.Ordinal) ||
            !string.Equals(rule.SourceEvent, sourceEventType, StringComparison.Ordinal))
            return null;

        rule = rule with { FinancialEventTaxMode = financialEventTaxMode };
        if (!rule.IsExecutableOn(effectiveDate))
            return null;

        return FreezeRule(rule);
    }

    internal static PostingRuleDefinition FreezeRule(PostingRuleDefinition rule) =>
        rule with
        {
            Lines = Array.AsReadOnly(rule.Lines.OrderBy(line => line.Sequence)
                .Select(line => line with
                {
                    Evidence = Array.AsReadOnly(
                        (line.Evidence ?? throw new InvalidDataException(
                            "Accepted Posting Rule line evidence cannot be null.")).ToArray())
                }).ToArray()),
            AcceptanceEvidence = rule.AcceptanceEvidence is null
                ? null
                : Array.AsReadOnly(rule.AcceptanceEvidence.ToArray()),
            OpenIssueIds = Array.AsReadOnly(rule.OpenIssueIds.ToArray())
        };

    internal static readonly JsonSerializerOptions JsonOptions = CreateJsonOptions();

    internal static string CanonicalJsonSha256(string json)
    {
        using var document = JsonDocument.Parse(json);
        using var stream = new MemoryStream();
        using (var writer = new Utf8JsonWriter(stream, new JsonWriterOptions { Indented = false }))
            WriteCanonical(document.RootElement, writer);
        return Convert.ToHexString(SHA256.HashData(stream.ToArray())).ToLowerInvariant();
    }

    internal static string SerializeCanonical<T>(T value)
    {
        var json = JsonSerializer.Serialize(value, JsonOptions);
        using var document = JsonDocument.Parse(json);
        using var stream = new MemoryStream();
        using (var writer = new Utf8JsonWriter(stream, new JsonWriterOptions { Indented = false }))
            WriteCanonical(document.RootElement, writer);
        return Encoding.UTF8.GetString(stream.ToArray());
    }

    private static JsonSerializerOptions CreateJsonOptions()
    {
        var options = new JsonSerializerOptions(JsonSerializerDefaults.Web)
        {
            PropertyNameCaseInsensitive = true,
            DefaultIgnoreCondition = JsonIgnoreCondition.Never
        };
        options.Converters.Add(new JsonStringEnumConverter(JsonNamingPolicy.CamelCase));
        return options;
    }

    private static void WriteCanonical(JsonElement element, Utf8JsonWriter writer)
    {
        switch (element.ValueKind)
        {
            case JsonValueKind.Object:
                writer.WriteStartObject();
                foreach (var property in element.EnumerateObject().OrderBy(item => item.Name, StringComparer.Ordinal))
                {
                    writer.WritePropertyName(property.Name);
                    WriteCanonical(property.Value, writer);
                }
                writer.WriteEndObject();
                break;
            case JsonValueKind.Array:
                writer.WriteStartArray();
                foreach (var item in element.EnumerateArray())
                    WriteCanonical(item, writer);
                writer.WriteEndArray();
                break;
            case JsonValueKind.String:
                writer.WriteStringValue(element.GetString());
                break;
            case JsonValueKind.Number:
                writer.WriteRawValue(element.GetRawText(), skipInputValidation: false);
                break;
            case JsonValueKind.True:
                writer.WriteBooleanValue(true);
                break;
            case JsonValueKind.False:
                writer.WriteBooleanValue(false);
                break;
            case JsonValueKind.Null:
                writer.WriteNullValue();
                break;
            default:
                throw new JsonException($"Unsupported canonical JSON value: {element.ValueKind}.");
        }
    }
}

/// <summary>
/// Current COA projection adapter. It deliberately does not infer posting eligibility from
/// ACTIVE lifecycle status; the current Read Model keeps all 81 accounts BLOCKED / non-postable.
/// </summary>
public sealed class PostgresAccountCatalog : IAccountCatalog
{
    private readonly NpgsqlDataSource _dataSource;

    public PostgresAccountCatalog(NpgsqlDataSource dataSource) =>
        _dataSource = dataSource ?? throw new ArgumentNullException(nameof(dataSource));

    public async ValueTask<AccountDefinition?> FindByCodeAsync(
        string accountCode,
        CancellationToken cancellationToken)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(accountCode);
        await using var connection = await _dataSource.OpenConnectionAsync(cancellationToken);
        await using var command = new NpgsqlCommand("""
            SELECT account_id, account_code, title_fa, nature, normal_balance,
                   postable, direct_posting_allowed, account_status,
                   effective_from, effective_to, posting_eligibility
              FROM accounting.coa_current_chart_of_accounts
             WHERE account_code=@account_code;
            """, connection);
        command.Parameters.Add("account_code", NpgsqlDbType.Varchar).Value = accountCode;
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            return null;

        var accountId = reader.GetGuid(0);
        var titleFa = reader.GetString(2);
        var natureText = reader.IsDBNull(3) ? null : reader.GetString(3);
        var normalBalanceText = reader.IsDBNull(4) ? null : reader.GetString(4);
        var postable = reader.IsDBNull(5) ? (bool?)null : reader.GetBoolean(5);
        var directPostingAllowed = reader.IsDBNull(6) ? (bool?)null : reader.GetBoolean(6);
        var statusText = reader.GetString(7);
        var effectiveFrom = reader.IsDBNull(8) ? (DateOnly?)null : reader.GetFieldValue<DateOnly>(8);
        var effectiveTo = reader.IsDBNull(9) ? (DateOnly?)null : reader.GetFieldValue<DateOnly>(9);
        var postingEligibility = reader.GetString(10);

        if (accountId == Guid.Empty)
            return null;

        // "ACTIVE" is lifecycle only. Posting eligibility remains an independent gate.
        var postingReady = string.Equals(postingEligibility, "ALLOWED", StringComparison.Ordinal);
        var effectivePostable = postable is true && postingReady;
        var effectiveDirectPostingAllowed = directPostingAllowed is true && postingReady;

        var nature = ParseOptionalEnum<AccountNature>(natureText);
        var normalBalance = ParseOptionalEnum<AccountNormalBalance>(normalBalanceText);
        var status = ParseAccountStatus(statusText);
        return new AccountDefinition(
            accountId,
            accountCode,
            titleFa,
            nature,
            normalBalance,
            effectivePostable,
            effectiveDirectPostingAllowed,
            status,
            effectiveFrom,
            effectiveTo,
            new HashSet<string>(StringComparer.Ordinal),
            new HashSet<string>(StringComparer.Ordinal),
            RecognitionEvidenceRequired: true,
            CanonicalAttributes: null);
    }

    private static T? ParseOptionalEnum<T>(string? value) where T : struct, Enum =>
        Enum.TryParse<T>(value, ignoreCase: true, out var parsed) ? parsed : null;

    private static AccountStatus ParseAccountStatus(string value) =>
        value.ToUpperInvariant() switch
        {
            "ACTIVE" => AccountStatus.Active,
            "INACTIVE" => AccountStatus.Inactive,
            "BLOCKED" => AccountStatus.Blocked,
            "RETIRED" => AccountStatus.Retired,
            "UNRESOLVED" => AccountStatus.Unresolved,
            _ => AccountStatus.Unresolved
        };
}

/// <summary>Organization/fiscal-period scoped lookup; multiple overlapping periods fail closed.</summary>
public sealed class PostgresFiscalPeriodCatalog : IFiscalPeriodCatalog
{
    private readonly NpgsqlDataSource _dataSource;

    public PostgresFiscalPeriodCatalog(NpgsqlDataSource dataSource) =>
        _dataSource = dataSource ?? throw new ArgumentNullException(nameof(dataSource));

    public async ValueTask<FiscalPeriod?> FindForDateAsync(
        DateOnly effectiveDate,
        CancellationToken cancellationToken)
    {
        await using var connection = await _dataSource.OpenConnectionAsync(cancellationToken);
        await using var command = new NpgsqlCommand("""
            SELECT period_id, organization_id, starts_on, ends_on, status
              FROM accounting.fiscal_periods
             WHERE starts_on<=@effective_date
               AND ends_on>=@effective_date
             ORDER BY organization_id, period_id
             LIMIT 2;
            """, connection);
        command.Parameters.Add("effective_date", NpgsqlDbType.Date).Value = effectiveDate;
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            return null;
        var period = ReadPeriod(reader);
        return await reader.ReadAsync(cancellationToken) ? null : period;
    }

    public async ValueTask<FiscalPeriod?> FindByIdentityAsync(
        Guid organizationId,
        Guid fiscalPeriodId,
        DateOnly effectiveDate,
        CancellationToken cancellationToken)
    {
        if (organizationId == Guid.Empty || fiscalPeriodId == Guid.Empty)
            return null;

        await using var connection = await _dataSource.OpenConnectionAsync(cancellationToken);
        await using var command = new NpgsqlCommand("""
            SELECT period_id, organization_id, starts_on, ends_on, status
              FROM accounting.fiscal_periods
             WHERE organization_id=@organization_id
               AND period_id=@period_id
               AND starts_on<=@effective_date
               AND ends_on>=@effective_date;
            """, connection);
        command.Parameters.Add("organization_id", NpgsqlDbType.Uuid).Value = organizationId;
        command.Parameters.Add("period_id", NpgsqlDbType.Uuid).Value = fiscalPeriodId;
        command.Parameters.Add("effective_date", NpgsqlDbType.Date).Value = effectiveDate;
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        return await reader.ReadAsync(cancellationToken) ? ReadPeriod(reader) : null;
    }

    private static FiscalPeriod ReadPeriod(NpgsqlDataReader reader)
    {
        var status = reader.GetString(4) switch
        {
            "Open" => FiscalPeriodStatus.Open,
            "Closed" => FiscalPeriodStatus.Closed,
            _ => FiscalPeriodStatus.Closed
        };
        return new FiscalPeriod(
            reader.GetGuid(0),
            reader.GetGuid(1),
            reader.GetFieldValue<DateOnly>(2),
            reader.GetFieldValue<DateOnly>(3),
            status);
    }
}

/// <summary>
/// Reads only current, specialist-approved Tax Matrix snapshots. Migration 0065 creates
/// empty Tax Matrix tables and seeds no legal rates or treatments.
/// </summary>
public sealed class PostgresPostingTaxMatrixCatalog : IPostingTaxMatrixCatalog
{
    private const string ItemClassificationKey = "tax_item_service_classification";
    private const string TaxpayerStatusKey = "tax_taxpayer_status";
    private const string JurisdictionKey = "tax_jurisdiction_code";

    private readonly NpgsqlDataSource _dataSource;

    public PostgresPostingTaxMatrixCatalog(NpgsqlDataSource dataSource) =>
        _dataSource = dataSource ?? throw new ArgumentNullException(nameof(dataSource));

    public async ValueTask<TaxMatrixSnapshot?> FindForOrganizationAsync(
        ValidatedPostingSourceEvent sourceEvent,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(sourceEvent);
        if (sourceEvent.OrganizationId == Guid.Empty ||
            !TryGetScope(sourceEvent.Values, ItemClassificationKey, out var itemClassification) ||
            !TryGetScope(sourceEvent.Values, TaxpayerStatusKey, out var taxpayerStatus) ||
            !TryGetScope(sourceEvent.Values, JurisdictionKey, out var jurisdiction))
            return null;

        await using var connection = await _dataSource.OpenConnectionAsync(cancellationToken);
        await using var command = new NpgsqlCommand("""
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
                   e.legal_source_reference,e.legal_source_sha256,e.legal_source_blob_sha,
                   e.entry_status,e.source_locator
              FROM accounting.tax_matrix_versions v
              JOIN accounting.tax_matrix_entries e
                ON e.organization_id=v.organization_id
               AND e.matrix_version=v.matrix_version
               AND e.matrix_version_number=v.version
               AND e.legal_source_reference=v.legal_source_reference
               AND e.legal_source_sha256=v.legal_source_sha256
               AND e.legal_source_blob_sha=v.legal_source_blob_sha
             WHERE v.organization_id=@organization_id
               AND v.status='APPROVED'
               AND v.effective_from<=@effective_date
               AND (v.effective_to IS NULL OR v.effective_to>=@effective_date)
               AND e.entry_status='APPROVED'
               AND e.effective_from<=@effective_date
               AND (e.effective_to IS NULL OR e.effective_to>=@effective_date)
               AND e.item_service_classification=@item_classification
               AND e.taxpayer_status=@taxpayer_status
               AND e.jurisdiction_code=@jurisdiction
             ORDER BY v.version DESC,e.entry_version DESC
             LIMIT 2;
            """, connection);
        command.Parameters.Add("organization_id", NpgsqlTypes.NpgsqlDbType.Uuid).Value = sourceEvent.OrganizationId;
        command.Parameters.Add("effective_date", NpgsqlTypes.NpgsqlDbType.Date).Value = sourceEvent.EffectiveDate;
        command.Parameters.Add("item_classification", NpgsqlTypes.NpgsqlDbType.Text).Value = itemClassification;
        command.Parameters.Add("taxpayer_status", NpgsqlTypes.NpgsqlDbType.Text).Value = taxpayerStatus;
        command.Parameters.Add("jurisdiction", NpgsqlTypes.NpgsqlDbType.Text).Value = jurisdiction;

        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            return null;

        var entryStatus = reader.GetString(21);
        var sourceLocator = reader.GetString(22);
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
                !reader.IsDBNull(19) && !reader.IsDBNull(20));

        if (!snapshot.IsVerifiedForDate(sourceEvent.EffectiveDate) ||
            !snapshot.MatchesScope(sourceEvent.Values) || await reader.ReadAsync(cancellationToken))
            return null; // Missing, stale, unverified or ambiguous scope always fails closed.
        return snapshot;
    }

    private static bool TryGetScope(
        IReadOnlyDictionary<string,string> values,
        string key,
        out string value)
    {
        value = string.Empty;
        if (!values.TryGetValue(key,out var candidate) ||
            string.IsNullOrWhiteSpace(candidate) ||
            candidate!=candidate.Trim() ||
            candidate.Any(char.IsControl))
            return false;
        value=candidate;
        return true;
    }
}
