using System.Data;
using System.Text.Json;
using System.Data.Common;
using MDGsm.Accounting.Contracts;

namespace MDGsm.Accounting.Application;

public interface IChartOfAccountsQueryStore
{
    Task<ChartOfAccountsQuerySnapshot> LoadAsync(
        DbConnection connection,
        DbTransaction transaction,
        DateOnly effectiveDate,
        CancellationToken cancellationToken);
}

public interface IChartOfAccountsQueryService
{
    Task<ChartOfAccountsCatalogResponse> GetCatalogAsync(
        DbConnection connection,
        DbTransaction transaction,
        ChartOfAccountsQueryRequest? request,
        CancellationToken cancellationToken);
}

public sealed record ChartOfAccountsQuerySnapshot(
    DateOnly EffectiveDate,
    int HierarchyVersion,
    IReadOnlyList<ChartOfAccountsGroupRow> Groups,
    IReadOnlyList<ChartOfAccountsAccountRow> Accounts);

public sealed record ChartOfAccountsGroupRow(
    string GroupCode,
    string TitleFa,
    int Ordinal);

public sealed record ChartOfAccountsAccountRow(
    Guid AccountId,
    string AccountCode,
    string TitleFa,
    string TitleEn,
    int DefinitionVersion,
    int HierarchyVersion,
    int Level,
    string AccountGroupCode,
    string ParentNodeCode,
    string ParentNodeKind,
    string? ParentAccountCode,
    string? LifecycleStatus,
    string CanonicalStatus,
    string ReleaseScope,
    string PostingEligibility,
    string? AccountClass,
    string? Nature,
    string? NormalBalance,
    bool? Postable,
    bool? DirectPostingAllowed,
    DateOnly? EffectiveFrom,
    DateOnly? EffectiveTo,
    string? SubledgerContract,
    string? TaxModeConstraint,
    string DefinitionReason,
    int TitleVersion,
    string TitleDecisionRef,
    string RegistrySourceRef,
    int RegistrySourceVersion,
    string RegistrySourceLocator,
    string HierarchySourceRef,
    int HierarchySourceVersion,
    string HierarchyDecisionRef,
    int HierarchyDecisionVersion,
    IReadOnlyList<ChartOfAccountsFeatureEvidenceDto> Features,
    IReadOnlyList<ChartOfAccountsCanonicalFieldEvidenceDto> CanonicalFields,
    IReadOnlyList<ChartOfAccountsDefinitionEvidenceDto> DefinitionSources,
    IReadOnlyList<ChartOfAccountsHierarchyEvidenceDto> HierarchyEvidence,
    ChartOfAccountsSubledgerContractDto? Subledger,
    string GroupTitleFa,
    int GroupOrdinal,
    ChartOfAccountsEffectiveAccessDto EffectiveAccess);

public sealed class ChartOfAccountsQueryService(IChartOfAccountsQueryStore store)
    : IChartOfAccountsQueryService
{
    private static readonly HashSet<string> LifecycleStatuses = new(StringComparer.Ordinal)
    {
        "ACTIVE", "INACTIVE", "DRAFT", "BLOCKED", "RETIRED", "UNRESOLVED"
    };

    private static readonly HashSet<string> GroupCodes = new(StringComparer.Ordinal)
    {
        "1", "2", "3", "4", "5", "6"
    };

    private static readonly HashSet<string> RequiredFeatures = new(StringComparer.Ordinal)
    {
        "AccountClass", "Nature", "NormalBalance", "EffectiveFrom", "EffectiveTo",
        "LifecycleStatus", "Postable", "DirectPostingAllowed", "SubledgerContract",
        "Dimensions", "TaxModeConstraint", "RecognitionRule"
    };

    private static readonly HashSet<string> RequiredCanonicalFields = new(StringComparer.Ordinal)
    {
        "AccountId",
        "AccountCode",
        "TitleFa",
        "TitleEn",
        "ParentAccountId",
        "Level",
        "AccountClass",
        "Nature",
        "NormalBalance",
        "Postable",
        "DirectPostingAllowed",
        "Status",
        "EffectiveFrom",
        "EffectiveTo",
        "SubledgerType",
        "FinancialEventEligibility",
        "TaxMode",
        "TaxTreatment",
        "RecognitionGate",
        "ReconciliationPolicy",
        "AgingPolicy",
        "StatementMapping",
        "SourceReference",
        "DecisionReference",
        "ChangeRequestReference",
        "DefinitionVersion",
        "AuditReference",
        "TaxModeConstraint",
        "RecognitionRule",
        "Dimensions"
    };

    private static readonly HashSet<string> RequiredHierarchyAttributes = new(StringComparer.Ordinal)
    {
        "account_group_code", "canonical_level", "parent_node_code"
    };

    public async Task<ChartOfAccountsCatalogResponse> GetCatalogAsync(
        DbConnection connection,
        DbTransaction transaction,
        ChartOfAccountsQueryRequest? request,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(connection);
        ArgumentNullException.ThrowIfNull(transaction);
        cancellationToken.ThrowIfCancellationRequested();

        if (connection.State != ConnectionState.Open || !ReferenceEquals(transaction.Connection, connection))
            throw new InvalidOperationException("The COA read requires an open connection and its active transaction.");

        request ??= new ChartOfAccountsQueryRequest();
        var search = NormalizeSearch(request.Search);
        var groupCode = NormalizeGroupCode(request.GroupCode);
        var lifecycleStatus = NormalizeLifecycleStatus(request.LifecycleStatus);
        var effectiveDate = request.EffectiveDate ?? DateOnly.FromDateTime(DateTime.UtcNow);

        var snapshot = await store.LoadAsync(connection, transaction, effectiveDate, cancellationToken).ConfigureAwait(false);
        ValidateSnapshot(snapshot, effectiveDate);

        var accountByCode = snapshot.Accounts.ToDictionary(account => account.AccountCode, StringComparer.Ordinal);
        var matches = snapshot.Accounts
            .Where(account => groupCode is null || account.AccountGroupCode == groupCode)
            .Where(account => lifecycleStatus is null || account.LifecycleStatus == lifecycleStatus)
            .Where(account => search is null ||
                account.AccountCode.Contains(search, StringComparison.OrdinalIgnoreCase) ||
                account.TitleFa.Contains(search, StringComparison.OrdinalIgnoreCase) ||
                account.TitleEn.Contains(search, StringComparison.OrdinalIgnoreCase))
            .Select(account => account.AccountCode)
            .ToHashSet(StringComparer.Ordinal);

        // A filtered result retains all canonical ancestors, marked as context-only,
        // so a child account is never presented as if it had no parent.
        var included = new HashSet<string>(matches, StringComparer.Ordinal);
        foreach (var code in matches)
        {
            var parentCode = accountByCode[code].ParentAccountCode;
            while (parentCode is not null)
            {
                if (!included.Add(parentCode))
                    break;
                parentCode = accountByCode[parentCode].ParentAccountCode;
            }
        }

        var childrenByParent = snapshot.Accounts
            .Where(account => account.ParentAccountCode is not null)
            .GroupBy(account => account.ParentAccountCode!, StringComparer.Ordinal)
            .ToDictionary(group => group.Key, group => group.OrderBy(item => item.AccountCode, StringComparer.Ordinal).ToArray(),
                StringComparer.Ordinal);

        ChartOfAccountsAccountDto BuildNode(ChartOfAccountsAccountRow row)
        {
            var children = childrenByParent.TryGetValue(row.AccountCode, out var rows)
                ? rows.Where(child => included.Contains(child.AccountCode)).Select(BuildNode).ToArray()
                : Array.Empty<ChartOfAccountsAccountDto>();

            return new ChartOfAccountsAccountDto(
                row.AccountId, row.AccountCode, row.TitleFa, row.TitleEn,
                row.DefinitionVersion, row.HierarchyVersion, row.Level,
                row.AccountGroupCode, row.ParentNodeCode, row.ParentNodeKind, row.ParentAccountCode,
                row.LifecycleStatus, row.CanonicalStatus, row.ReleaseScope, row.PostingEligibility,
                row.AccountClass, row.Nature, row.NormalBalance, row.Postable, row.DirectPostingAllowed,
                row.EffectiveFrom, row.EffectiveTo, row.SubledgerContract, row.TaxModeConstraint,
                row.DefinitionReason, row.TitleVersion, row.TitleDecisionRef,
                row.RegistrySourceRef, row.RegistrySourceVersion, row.RegistrySourceLocator,
                row.HierarchySourceRef, row.HierarchySourceVersion, row.HierarchyDecisionRef,
                row.HierarchyDecisionVersion, row.Features, row.CanonicalFields, row.DefinitionSources, row.HierarchyEvidence, row.Subledger, row.EffectiveAccess, children,
                IsContextNode: !matches.Contains(row.AccountCode));
        }

        var groupDtos = snapshot.Groups
            .OrderBy(group => group.Ordinal)
            .Select(group => new ChartOfAccountsGroupDto(
                group.GroupCode,
                group.TitleFa,
                group.Ordinal,
                snapshot.Accounts
                    .Where(account => account.AccountGroupCode == group.GroupCode
                        && account.ParentNodeKind == "GROUP"
                        && included.Contains(account.AccountCode))
                    .OrderBy(account => account.AccountCode, StringComparer.Ordinal)
                    .Select(BuildNode)
                    .ToArray()))
            .ToArray();

        return new ChartOfAccountsCatalogResponse(
            "ChartOfAccounts/2.1",
            snapshot.HierarchyVersion,
            snapshot.EffectiveDate,
            snapshot.Accounts.Count,
            matches.Count,
            included.Count,
            groupDtos);
    }

    private static string? NormalizeSearch(string? value)
    {
        if (string.IsNullOrWhiteSpace(value))
            return null;

        var normalized = value.Trim();
        if (normalized.Length > 100 || normalized.Any(char.IsControl))
            throw new ArgumentOutOfRangeException(nameof(value), "COA search text must be at most 100 printable characters.");
        return normalized;
    }

    private static string? NormalizeGroupCode(string? value)
    {
        if (string.IsNullOrWhiteSpace(value))
            return null;

        var normalized = value.Trim();
        if (!GroupCodes.Contains(normalized))
            throw new ArgumentException("COA group code must be one of 1 through 6.", nameof(value));
        return normalized;
    }

    private static string? NormalizeLifecycleStatus(string? value)
    {
        if (string.IsNullOrWhiteSpace(value))
            return null;

        var normalized = value.Trim().ToUpperInvariant();
        if (!LifecycleStatuses.Contains(normalized))
            throw new ArgumentException("Unknown COA lifecycle status.", nameof(value));
        return normalized;
    }

    private static void ValidateEffectiveAccess(ChartOfAccountsAccountRow account, DateOnly effectiveDate)
    {
        var access = account.EffectiveAccess;
        if (access is null || access.AccountCode != account.AccountCode ||
            access.DefinitionVersion != account.DefinitionVersion || access.EvaluatedOn != effectiveDate ||
            access.Manual is null || access.Opening is null || access.Automatic is null)
            throw new InvalidDataException($"COA effective access is not bound to the exact account definition/date for {account.AccountCode}.");
        if (access.Manual.Status is not ("ALLOW" or "BLOCKED") ||
            (access.Manual.Status == "BLOCKED" && string.IsNullOrWhiteSpace(access.Manual.BlockerCode)) ||
            (access.Manual.Status == "ALLOW" &&
                (access.Manual.AccountDefinitionVersion != account.DefinitionVersion ||
                 access.Manual.AuthorizationVersion is null or <= 0 || access.Manual.Disposition != "ALLOW" ||
                 string.IsNullOrWhiteSpace(access.Manual.DecisionRef) || access.Manual.DecisionVersion is null or <= 0 ||
                 string.IsNullOrWhiteSpace(access.Manual.SourceRef) || access.Manual.SourceSha256?.Length != 64 ||
                 string.IsNullOrWhiteSpace(access.Manual.SourceLocator))))
            throw new InvalidDataException($"COA Manual access is malformed or not fail-closed for {account.AccountCode}.");
        if (access.Opening.Status is not ("ALLOW" or "BLOCKED") ||
            (access.Opening.Status == "BLOCKED" && string.IsNullOrWhiteSpace(access.Opening.BlockerCode)) ||
            (access.Opening.Status == "ALLOW" &&
                (access.Opening.AccountDefinitionVersion != account.DefinitionVersion ||
                 access.Opening.EligibilityVersion is null or <= 0 || access.Opening.Disposition != "ALLOW" ||
                 access.Opening.NormalSide is not ("DEBIT" or "CREDIT") ||
                 string.IsNullOrWhiteSpace(access.Opening.DecisionRef) || access.Opening.DecisionVersion is null or <= 0 ||
                 string.IsNullOrWhiteSpace(access.Opening.SourceRef) || access.Opening.SourceSha256?.Length != 64 ||
                 string.IsNullOrWhiteSpace(access.Opening.SourceLocator))))
            throw new InvalidDataException($"COA Opening access is malformed or not bound to the sole 0050 authority for {account.AccountCode}.");
        if (access.Automatic.Status is not ("BLOCKED" or "EVENT_SCOPED") ||
            (access.Automatic.Status == "BLOCKED" && string.IsNullOrWhiteSpace(access.Automatic.BlockerCode)) ||
            (access.Automatic.Status == "EVENT_SCOPED" &&
                (access.Automatic.CandidateEventCount <= 0 || access.Automatic.ActiveValidatorCount <= 0 ||
                 access.Automatic.AcceptedRuleCount <= 0 || access.Automatic.BlockerCode is not null)))
            throw new InvalidDataException($"COA Automatic access must remain blocked or event-scoped for {account.AccountCode}.");
    }

    private static void ValidateSnapshot(ChartOfAccountsQuerySnapshot snapshot, DateOnly effectiveDate)
    {
        ArgumentNullException.ThrowIfNull(snapshot);
        if (snapshot.EffectiveDate != effectiveDate || snapshot.HierarchyVersion <= 0 || snapshot.Groups is null || snapshot.Accounts is null)
            throw new InvalidDataException("Accounting returned an incomplete COA snapshot.");

        if (snapshot.Groups.Count != 6 ||
            snapshot.Groups.Select(group => group.GroupCode).Distinct(StringComparer.Ordinal).Count() != 6 ||
            snapshot.Groups.Any(group => !GroupCodes.Contains(group.GroupCode) ||
                string.IsNullOrWhiteSpace(group.TitleFa) || group.Ordinal is < 1 or > 6))
            throw new InvalidDataException("The canonical COA group registry is incomplete or inconsistent.");

        if (snapshot.Accounts.Any(account => account.AccountCode == "110809"))
            throw new InvalidDataException("The prohibited COA identifier 110809 must never be exposed as an Account.");

        if (snapshot.Accounts.Count != 81 ||
            snapshot.Accounts.Select(account => account.AccountCode).Distinct(StringComparer.Ordinal).Count() != 81 ||
            snapshot.Accounts.Select(account => account.AccountId).Distinct().Count() != 81 ||
            snapshot.Accounts.Any(account => account.AccountId == Guid.Empty ||
                string.IsNullOrWhiteSpace(account.AccountCode) ||
                account.AccountCode.Length is not (4 or 6) ||
                !GroupCodes.Contains(account.AccountGroupCode) ||
                account.AccountGroupCode != account.AccountCode[..1] ||
                account.HierarchyVersion != snapshot.HierarchyVersion ||
                account.DefinitionVersion <= 0 ||
                account.TitleVersion <= 0 ||
                string.IsNullOrWhiteSpace(account.TitleFa) ||
                string.IsNullOrWhiteSpace(account.TitleEn) ||
                string.IsNullOrWhiteSpace(account.RegistrySourceRef) ||
                string.IsNullOrWhiteSpace(account.RegistrySourceLocator) ||
                string.IsNullOrWhiteSpace(account.HierarchySourceRef) ||
                string.IsNullOrWhiteSpace(account.HierarchyDecisionRef) ||
                account.LifecycleStatus != "ACTIVE" ||
                account.PostingEligibility != "BLOCKED" ||
                account.Postable is true ||
                account.DirectPostingAllowed is true ||
                string.IsNullOrWhiteSpace(account.DefinitionReason) ||
                account.Features is null ||
                account.Features.Count != RequiredFeatures.Count ||
                account.Features.Any(feature => feature is null) ||
                !RequiredFeatures.SetEquals(account.Features.Select(feature => feature.FeatureName)) ||
                account.CanonicalFields is null ||
                account.CanonicalFields.Count != RequiredCanonicalFields.Count ||
                account.CanonicalFields.Any(field => field is null) ||
                !RequiredCanonicalFields.SetEquals(account.CanonicalFields.Select(field => field.FieldName)) ||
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
                account.Features.Any(feature =>
                    string.IsNullOrWhiteSpace(feature.SourceRef) ||
                    string.IsNullOrWhiteSpace(feature.SourceLocator) ||
                    string.IsNullOrWhiteSpace(feature.FeatureStatus)) ||
                account.DefinitionSources is null ||
                account.DefinitionSources.Count == 0 ||
                account.DefinitionSources.Any(evidence => evidence is null ||
                    string.IsNullOrWhiteSpace(evidence.AttributeName) ||
                    string.IsNullOrWhiteSpace(evidence.SourceKind) ||
                    string.IsNullOrWhiteSpace(evidence.EvidenceStatus) ||
                    string.IsNullOrWhiteSpace(evidence.SourceRef) ||
                    evidence.SourceVersion <= 0 ||
                    string.IsNullOrWhiteSpace(evidence.SourceLocator) ||
                    evidence.SourceValue.ValueKind == JsonValueKind.Undefined ||
                    (evidence.DecisionRef is null) != (evidence.DecisionVersion is null) ||
                    (evidence.DecisionVersion is not null and <= 0)) ||
                account.DefinitionSources.Select(evidence => (evidence.AttributeName, evidence.SourceRef))
                    .Distinct().Count() != account.DefinitionSources.Count ||
                account.HierarchyEvidence is null ||
                account.HierarchyEvidence.Count != RequiredHierarchyAttributes.Count ||
                account.HierarchyEvidence.Any(evidence => evidence is null) ||
                !RequiredHierarchyAttributes.SetEquals(
                    account.HierarchyEvidence.Select(evidence => evidence.AttributeName)) ||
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
                account.EffectiveAccess is null ||
                account.Subledger.PostingEligibility != "BLOCKED" ||
                account.Subledger.RuntimeReconciliationEnabled))
            throw new InvalidDataException("The current COA snapshot must contain exactly 81 fully evidenced ACTIVE accounts with all Posting and subledger runtime gates closed.");

        var byCode = snapshot.Accounts.ToDictionary(account => account.AccountCode, StringComparer.Ordinal);
        foreach (var account in snapshot.Accounts)
        {
            ValidateEffectiveAccess(account, effectiveDate);
            if (string.IsNullOrWhiteSpace(account.GroupTitleFa) ||
                !snapshot.Groups.Any(group =>
                    group.GroupCode == account.AccountGroupCode &&
                    group.TitleFa == account.GroupTitleFa &&
                    group.Ordinal == account.GroupOrdinal))
                throw new InvalidDataException($"COA account {account.AccountCode} has inconsistent group metadata.");

            if (account.Level == 2)
            {
                if (account.ParentNodeKind != "GROUP" ||
                    account.ParentNodeCode != account.AccountGroupCode ||
                    account.ParentAccountCode is not null)
                    throw new InvalidDataException($"COA level-2 account {account.AccountCode} has an invalid group parent.");
            }
            else if (account.Level == 3)
            {
                if (account.ParentNodeKind != "ACCOUNT" ||
                    account.ParentAccountCode is null ||
                    account.ParentNodeCode != account.ParentAccountCode ||
                    !byCode.TryGetValue(account.ParentAccountCode, out var parent) ||
                    parent.Level != 2 || parent.AccountGroupCode != account.AccountGroupCode)
                    throw new InvalidDataException($"COA level-3 account {account.AccountCode} has an invalid account parent.");
            }
            else
            {
                throw new InvalidDataException($"COA account {account.AccountCode} has an unsupported hierarchy level.");
            }
        }
    }
}
