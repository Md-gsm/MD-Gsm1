using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text.Json;
using System.Globalization;
using MDGsm.Client;

namespace MDGsm.Host.Client;

/// <summary>Bearer-authenticated, read-only client for the Accounting chart of accounts.</summary>
public sealed class ChartOfAccountsApiClient(HttpClient httpClient)
{
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web)
    {
        PropertyNameCaseInsensitive = true
    };

    private static readonly HashSet<string> ExpectedCanonicalFields = new(StringComparer.Ordinal)
    {
        "AccountId","AccountCode","TitleFa","TitleEn","ParentAccountId","Level",
        "AccountClass","Nature","NormalBalance","Postable","DirectPostingAllowed",
        "Status","EffectiveFrom","EffectiveTo","SubledgerType","FinancialEventEligibility",
        "TaxMode","TaxTreatment","RecognitionGate","ReconciliationPolicy","AgingPolicy",
        "StatementMapping","SourceReference","DecisionReference","ChangeRequestReference",
        "DefinitionVersion","AuditReference","TaxModeConstraint","RecognitionRule","Dimensions"
    };

    private static readonly HashSet<string> ExpectedGroups = new(StringComparer.Ordinal)
    {
        "1", "2", "3", "4", "5", "6"
    };

    public async Task<ChartOfAccountsCatalogResponse> GetCatalogAsync(
        string accessToken,
        string? search = null,
        string? groupCode = null,
        string? lifecycleStatus = null,
        CancellationToken cancellationToken = default,
        DateOnly? effectiveDate = null)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(accessToken);

        var query = new List<string>();
        AddQuery(query, "search", search);
        AddQuery(query, "group", groupCode);
        AddQuery(query, "status", lifecycleStatus);
        AddQuery(query, "effectiveDate", effectiveDate?.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture));
        var route = "api/v1/accounting/chart-of-accounts" +
            (query.Count == 0 ? string.Empty : "?" + string.Join("&", query));

        using var request = new HttpRequestMessage(HttpMethod.Get, route);
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", accessToken);

        using var response = await httpClient.SendAsync(request, cancellationToken).ConfigureAwait(false);
        if (!response.IsSuccessStatusCode)
            throw await IdentityAccessApiClient.CreateExceptionAsync(response, cancellationToken).ConfigureAwait(false);

        try
        {
            var catalog = await response.Content.ReadFromJsonAsync<ChartOfAccountsCatalogResponse>(
                JsonOptions, cancellationToken).ConfigureAwait(false);

            if (catalog is null)
                throw new InvalidDataException("Accounting returned an empty chart-of-accounts response.");

            ValidateCatalog(catalog);
            return catalog;
        }
        catch (JsonException)
        {
            throw new InvalidDataException("Accounting returned an invalid chart-of-accounts response.");
        }
    }

    private static void AddQuery(ICollection<string> query, string key, string? value)
    {
        if (!string.IsNullOrWhiteSpace(value))
            query.Add(Uri.EscapeDataString(key) + "=" + Uri.EscapeDataString(value.Trim()));
    }

    private static void ValidateCatalog(ChartOfAccountsCatalogResponse catalog)
    {
        if (!string.Equals(catalog.ContractVersion, "ChartOfAccounts/2.1", StringComparison.Ordinal) ||
            catalog.EffectiveDate == default ||
            catalog.HierarchyVersion <= 0 ||
            catalog.TotalAccountCount < 1 ||
            catalog.MatchedAccountCount < 0 ||
            catalog.VisibleAccountCount < catalog.MatchedAccountCount ||
            catalog.VisibleAccountCount > catalog.TotalAccountCount ||
            catalog.Groups is null ||
            catalog.Groups.Count != 6 ||
            catalog.Groups.Select(group => group.GroupCode).Distinct(StringComparer.Ordinal).Count() != 6 ||
            catalog.Groups.Any(group => !ExpectedGroups.Contains(group.GroupCode) ||
                string.IsNullOrWhiteSpace(group.TitleFa) ||
                group.Accounts is null))
            throw new InvalidDataException("Accounting returned an inconsistent chart-of-accounts catalog header.");

        var all = new List<ChartOfAccountsAccountDto>();
        foreach (var group in catalog.Groups)
        {
            foreach (var account in group.Accounts)
                Collect(account, all);
        }

        if (all.Count != catalog.VisibleAccountCount ||
            all.Select(account => account.AccountCode).Distinct(StringComparer.Ordinal).Count() != all.Count ||
            all.Select(account => account.AccountId).Distinct().Count() != all.Count ||
            all.Any(account => account.AccountCode == "110809"))
            throw new InvalidDataException("Accounting returned inconsistent or prohibited chart-of-accounts entries.");

        foreach (var group in catalog.Groups)
        {
            foreach (var account in group.Accounts)
            {
                if (account.Level != 2 ||
                    account.AccountGroupCode != group.GroupCode ||
                    account.ParentNodeKind != "GROUP" ||
                    account.ParentNodeCode != group.GroupCode ||
                    account.ParentAccountCode is not null)
                    throw new InvalidDataException("Accounting returned an invalid group/account hierarchy.");

                ValidateNode(account, catalog.HierarchyVersion, catalog.EffectiveDate);
            }
        }

        if (catalog.MatchedAccountCount > 0 &&
            !all.Any(account => !account.IsContextNode))
            throw new InvalidDataException("Accounting did not return the matched chart-of-accounts entries.");
        if (all.Any(account => account.IsContextNode) &&
            all.All(account => account.IsContextNode))
            throw new InvalidDataException("Accounting returned only hierarchy context nodes.");
    }


    private static void ValidateEffectiveAccess(ChartOfAccountsAccountDto account, DateOnly effectiveDate)
    {
        var access = account.EffectiveAccess;
        if (access is null || access.AccountCode != account.AccountCode ||
            access.DefinitionVersion != account.DefinitionVersion || access.EvaluatedOn != effectiveDate ||
            access.Manual is null || access.Opening is null || access.Automatic is null)
            throw new InvalidDataException($"Accounting returned an unbound effective-access row for {account.AccountCode}.");

        if (access.Manual.Status is not ("ALLOW" or "BLOCKED") ||
            (access.Manual.Status == "BLOCKED" && string.IsNullOrWhiteSpace(access.Manual.BlockerCode)) ||
            (access.Manual.Status == "ALLOW" &&
                (access.Manual.AccountDefinitionVersion != account.DefinitionVersion ||
                 access.Manual.AuthorizationVersion is null or <= 0 || access.Manual.Disposition != "ALLOW" ||
                 string.IsNullOrWhiteSpace(access.Manual.DecisionRef) || access.Manual.DecisionVersion is null or <= 0 ||
                 string.IsNullOrWhiteSpace(access.Manual.SourceRef) || access.Manual.SourceSha256?.Length != 64 ||
                 string.IsNullOrWhiteSpace(access.Manual.SourceLocator))))
            throw new InvalidDataException($"Accounting returned invalid Manual access for {account.AccountCode}.");

        if (access.Opening.Status is not ("ALLOW" or "BLOCKED") ||
            (access.Opening.Status == "BLOCKED" && string.IsNullOrWhiteSpace(access.Opening.BlockerCode)) ||
            (access.Opening.Status == "ALLOW" &&
                (access.Opening.AccountDefinitionVersion != account.DefinitionVersion ||
                 access.Opening.EligibilityVersion is null or <= 0 || access.Opening.Disposition != "ALLOW" ||
                 access.Opening.NormalSide is not ("DEBIT" or "CREDIT") ||
                 string.IsNullOrWhiteSpace(access.Opening.DecisionRef) || access.Opening.DecisionVersion is null or <= 0 ||
                 string.IsNullOrWhiteSpace(access.Opening.SourceRef) || access.Opening.SourceSha256?.Length != 64 ||
                 string.IsNullOrWhiteSpace(access.Opening.SourceLocator))))
            throw new InvalidDataException($"Accounting returned invalid Opening Balance access for {account.AccountCode}.");

        if (access.Automatic.Status is not ("BLOCKED" or "EVENT_SCOPED") ||
            (access.Automatic.Status == "BLOCKED" && string.IsNullOrWhiteSpace(access.Automatic.BlockerCode)) ||
            (access.Automatic.Status == "EVENT_SCOPED" &&
                (access.Automatic.CandidateEventCount <= 0 || access.Automatic.ActiveValidatorCount <= 0 ||
                 access.Automatic.AcceptedRuleCount <= 0 || access.Automatic.BlockerCode is not null)))
            throw new InvalidDataException($"Accounting returned invalid or account-wide Automatic access for {account.AccountCode}.");
    }

    private static void Collect(ChartOfAccountsAccountDto account, ICollection<ChartOfAccountsAccountDto> all)
    {
        if (account is null || account.Children is null)
            throw new InvalidDataException("Accounting returned an incomplete chart-of-accounts node.");

        all.Add(account);
        foreach (var child in account.Children)
            Collect(child, all);
    }

    private static void ValidateNode(ChartOfAccountsAccountDto account, int hierarchyVersion, DateOnly effectiveDate)
    {
        if (account.AccountId == Guid.Empty ||
            account.DefinitionVersion <= 0 ||
            account.HierarchyVersion != hierarchyVersion ||
            account.TitleVersion <= 0 ||
            string.IsNullOrWhiteSpace(account.AccountCode) ||
            string.IsNullOrWhiteSpace(account.TitleFa) ||
            string.IsNullOrWhiteSpace(account.TitleEn) ||
            string.IsNullOrWhiteSpace(account.CanonicalStatus) ||
            account.LifecycleStatus != "ACTIVE" ||
            account.PostingEligibility != "BLOCKED" ||
            account.Postable is true ||
            account.DirectPostingAllowed is true ||
            string.IsNullOrWhiteSpace(account.RegistrySourceRef) ||
            string.IsNullOrWhiteSpace(account.RegistrySourceLocator) ||
            string.IsNullOrWhiteSpace(account.HierarchySourceRef) ||
            string.IsNullOrWhiteSpace(account.HierarchyDecisionRef) ||
            account.Features is null ||
            account.Features.Count != 12 ||
            account.Features.Any(feature => feature is null) ||
            account.Features.Select(feature => feature.FeatureName).Distinct(StringComparer.Ordinal).Count() != 12 ||
            account.Features.Any(feature =>
                string.IsNullOrWhiteSpace(feature.FeatureName) ||
                string.IsNullOrWhiteSpace(feature.FeatureStatus) ||
                string.IsNullOrWhiteSpace(feature.SourceEvidenceStatus) ||
                string.IsNullOrWhiteSpace(feature.SourceRef) ||
                string.IsNullOrWhiteSpace(feature.SourceLocator)) ||

            account.CanonicalFields is null ||
            account.CanonicalFields.Count != ExpectedCanonicalFields.Count ||
            account.CanonicalFields.Any(field => field is null) ||
            !ExpectedCanonicalFields.SetEquals(account.CanonicalFields.Select(field => field.FieldName)) ||
            account.CanonicalFields.Any(field =>
                string.IsNullOrWhiteSpace(field.FieldName) ||
                field.FieldStatus is not ("VERIFIED" or "NOT_APPLICABLE" or "UNRESOLVED" or "BLOCKED") ||
                string.IsNullOrWhiteSpace(field.SourceKind) ||
                string.IsNullOrWhiteSpace(field.SourceEvidenceStatus) ||
                string.IsNullOrWhiteSpace(field.SourceRef) ||
                field.SourceVersion <= 0 ||
                string.IsNullOrWhiteSpace(field.SourceLocator) ||
                field.CanonicalValue.ValueKind == JsonValueKind.Undefined ||
                (field.DecisionRef is null) != (field.DecisionVersion is null) ||
                (field.DecisionVersion is not null and <= 0) ||
                ((field.FieldStatus is "UNRESOLVED" or "BLOCKED") && string.IsNullOrWhiteSpace(field.Rationale)) ||
                (field.FieldStatus == "VERIFIED" &&
                    (field.CanonicalValue.ValueKind == JsonValueKind.Null ||
                     field.SourceEvidenceStatus is not ("VERIFIED_SOURCE_FACT" or "OWNER_DECISION_REFERENCE") ||
                     !string.IsNullOrWhiteSpace(field.Rationale))) ||
                (field.FieldStatus == "NOT_APPLICABLE" &&
                    (field.CanonicalValue.ValueKind != JsonValueKind.Null ||
                     (field.CandidateValue.HasValue && field.CandidateValue.Value.ValueKind != JsonValueKind.Null) ||
                     string.IsNullOrWhiteSpace(field.Rationale)))) ||
            account.DefinitionSources is null ||
            account.DefinitionSources.Count == 0 ||
            account.DefinitionSources.Any(evidence => evidence is null) ||
            account.DefinitionSources.Select(evidence => (evidence.AttributeName, evidence.SourceRef))
                .Distinct().Count() != account.DefinitionSources.Count ||
            account.DefinitionSources.Any(evidence =>
                string.IsNullOrWhiteSpace(evidence.AttributeName) ||
                string.IsNullOrWhiteSpace(evidence.SourceKind) ||
                string.IsNullOrWhiteSpace(evidence.EvidenceStatus) ||
                string.IsNullOrWhiteSpace(evidence.SourceRef) ||
                evidence.SourceVersion <= 0 ||
                string.IsNullOrWhiteSpace(evidence.SourceLocator) ||
                evidence.SourceValue.ValueKind == JsonValueKind.Undefined ||
                (evidence.DecisionRef is null) != (evidence.DecisionVersion is null) ||
                (evidence.DecisionVersion is not null and <= 0)) ||
            account.HierarchyEvidence is null ||
            account.HierarchyEvidence.Count != 3 ||
            account.HierarchyEvidence.Any(evidence => evidence is null) ||
            !new HashSet<string>(account.HierarchyEvidence.Select(evidence => evidence.AttributeName), StringComparer.Ordinal)
                .SetEquals(["account_group_code", "canonical_level", "parent_node_code"]) ||
            account.HierarchyEvidence.Any(evidence =>
                string.IsNullOrWhiteSpace(evidence.SourceKind) ||
                string.IsNullOrWhiteSpace(evidence.EvidenceStatus) ||
                string.IsNullOrWhiteSpace(evidence.SourceRef) ||
                evidence.SourceVersion <= 0 ||
                string.IsNullOrWhiteSpace(evidence.SourceLocator) ||
                evidence.SourceValue.ValueKind == JsonValueKind.Undefined ||
                (evidence.DecisionRef is null) != (evidence.DecisionVersion is null) ||
                (evidence.DecisionVersion is not null and <= 0)) ||
            account.Subledger is null ||
            account.Subledger.ContractVersion <= 0 ||
            string.IsNullOrWhiteSpace(account.Subledger.GlOwnerModule) ||
            string.IsNullOrWhiteSpace(account.Subledger.DataOwnerModule) ||
            string.IsNullOrWhiteSpace(account.Subledger.SourceOwnerModule) ||
            string.IsNullOrWhiteSpace(account.Subledger.ContractStatus) ||
            string.IsNullOrWhiteSpace(account.Subledger.SubledgerType) ||
            string.IsNullOrWhiteSpace(account.Subledger.ReconciliationMethod) ||
            account.Subledger.PostingEligibility != "BLOCKED" ||
            account.Subledger.RuntimeReconciliationEnabled ||
            account.EffectiveAccess is null ||
            account.Children is null)
            throw new InvalidDataException($"Accounting returned an incomplete, unverified or Posting-enabled account definition for {account.AccountCode}.");

        ValidateEffectiveAccess(account, effectiveDate);

        if (account.Level == 3)
        {
            if (account.ParentNodeKind != "ACCOUNT" ||
                account.ParentAccountCode is null ||
                account.ParentNodeCode != account.ParentAccountCode ||
                account.Children.Count != 0)
                throw new InvalidDataException($"Accounting returned an invalid subsidiary account {account.AccountCode}.");
        }
        else if (account.Level != 2)
        {
            throw new InvalidDataException($"Accounting returned an unsupported account level for {account.AccountCode}.");
        }

        if (account.Subledger is { } subledger &&
            (subledger.ContractVersion <= 0 ||
             subledger.RequiredDimensions is null ||
             subledger.RequiredSourceEvidence is null ||
             string.IsNullOrWhiteSpace(subledger.ContractPayloadJson)))
            throw new InvalidDataException($"Accounting returned an invalid subledger contract for {account.AccountCode}.");

        foreach (var child in account.Children)
        {
            if (child.ParentAccountCode != account.AccountCode ||
                child.ParentNodeCode != account.AccountCode ||
                child.AccountGroupCode != account.AccountGroupCode)
                throw new InvalidDataException($"Accounting returned a detached account node for {child.AccountCode}.");
            ValidateNode(child, hierarchyVersion, effectiveDate);
        }
    }
}
