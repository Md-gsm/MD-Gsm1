using System.Text.Json;

namespace MDGsm.Accounting.Contracts;

public sealed record ChartOfAccountsQueryRequest(
    string? Search = null,
    string? GroupCode = null,
    string? LifecycleStatus = null,
    DateOnly? EffectiveDate = null);

public sealed record ChartOfAccountsCatalogResponse(
    string ContractVersion,
    int HierarchyVersion,
    DateOnly EffectiveDate,
    int TotalAccountCount,
    int MatchedAccountCount,
    int VisibleAccountCount,
    IReadOnlyList<ChartOfAccountsGroupDto> Groups);

public sealed record ChartOfAccountsGroupDto(
    string GroupCode,
    string TitleFa,
    int Ordinal,
    IReadOnlyList<ChartOfAccountsAccountDto> Accounts)
{
    public string DisplayTitle => $"{GroupCode} · {TitleFa}";
}

public sealed record ChartOfAccountsAccountDto(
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
    ChartOfAccountsEffectiveAccessDto EffectiveAccess,
    IReadOnlyList<ChartOfAccountsAccountDto> Children,
    bool IsContextNode);

public sealed record ChartOfAccountsFeatureEvidenceDto(
    string FeatureName,
    string FeatureStatus,
    JsonElement CanonicalValue,
    JsonElement? CandidateValue,
    string SourceKind,
    string SourceEvidenceStatus,
    string SourceRef,
    int SourceVersion,
    string SourceLocator,
    string? DecisionRef,
    int? DecisionVersion,
    string? Rationale);

public sealed record ChartOfAccountsCanonicalFieldEvidenceDto(
    string FieldName,
    string FieldStatus,
    JsonElement CanonicalValue,
    JsonElement? CandidateValue,
    string SourceKind,
    string SourceEvidenceStatus,
    string SourceRef,
    int SourceVersion,
    string SourceLocator,
    string? DecisionRef,
    int? DecisionVersion,
    string? Rationale);

public sealed record ChartOfAccountsDefinitionEvidenceDto(
    string AttributeName,
    string SourceKind,
    string EvidenceStatus,
    string SourceRef,
    int SourceVersion,
    string SourceLocator,
    JsonElement SourceValue,
    string? DecisionRef,
    int? DecisionVersion);

public sealed record ChartOfAccountsHierarchyEvidenceDto(
    string AttributeName,
    string SourceKind,
    string EvidenceStatus,
    string SourceRef,
    int SourceVersion,
    string SourceLocator,
    JsonElement SourceValue,
    string? DecisionRef,
    int? DecisionVersion);

public sealed record ChartOfAccountsSubledgerContractDto(
    int ContractVersion,
    string ContractStatus,
    string GlOwnerModule,
    string DataOwnerModule,
    string SourceOwnerModule,
    string SubledgerType,
    string ReconciliationMethod,
    string? GlControlAccountCode,
    IReadOnlyList<string> RequiredDimensions,
    IReadOnlyList<string> RequiredSourceEvidence,
    string ContractPayloadJson,
    string PostingEligibility,
    bool RuntimeReconciliationEnabled);


public sealed record ChartOfAccountsEffectiveAccessDto(
    string AccountCode, int DefinitionVersion, DateOnly EvaluatedOn,
    ChartOfAccountsManualAccessDto Manual, ChartOfAccountsOpeningAccessDto Opening,
    ChartOfAccountsAutomaticAccessDto Automatic);

public sealed record ChartOfAccountsManualAccessDto(
    string Status, int? AccountDefinitionVersion, int? AuthorizationVersion,
    string? Disposition, DateOnly? EffectiveFrom, DateOnly? EffectiveTo,
    string? DecisionRef, int? DecisionVersion, string? SourceRef,
    string? SourceSha256, string? SourceLocator, string? BlockerCode);

public sealed record ChartOfAccountsOpeningAccessDto(
    string Status, int? AccountDefinitionVersion, int? EligibilityVersion,
    string? Disposition, string? NormalSide, string? DecisionRef,
    int? DecisionVersion, string? SourceRef, string? SourceSha256,
    string? SourceLocator, string? BlockerCode);

public sealed record ChartOfAccountsAutomaticAccessDto(
    string Status, int CandidateEventCount, int ActiveValidatorCount,
    int AcceptedRuleCount, string? BlockerCode);
