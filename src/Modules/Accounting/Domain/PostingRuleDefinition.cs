namespace MDGsm.Accounting.Domain;

public enum PostingRuleLineSide { Debit, Credit }

/// <summary>One potential accounting line. ConditionId is a stable domain key, never executable code.</summary>
public sealed record PostingRuleLine(
    int Sequence, string AccountCode, PostingRuleLineSide Side, string ConditionId,
    string AmountBasis, string SubledgerUpdates,
    string PartyEffect, string InventoryEffect,
    IReadOnlyCollection<FieldEvidence>? Evidence = null)
{
    public static IReadOnlyList<string> RequiredEvidenceFields { get; } =
    ["Sequence", "AccountCode", "Side", "ConditionId", "AmountBasis", "SubledgerUpdates", "PartyEffect", "InventoryEffect"];

    public bool HasCompleteEvidence =>
        Sequence > 0 && IsAccountCode(AccountCode) &&
        Side is PostingRuleLineSide.Debit or PostingRuleLineSide.Credit &&
        HasSafeToken(ConditionId) && HasSafeToken(AmountBasis) &&
        HasSafeToken(SubledgerUpdates) && HasSafeToken(PartyEffect) && HasSafeToken(InventoryEffect) &&
        FieldEvidenceValidator.IsComplete(Evidence, RequiredEvidenceFields, RequiredEvidenceFields) &&
        RequiredEvidenceFields.All(fieldName => FieldEvidenceValidator.Matches(Evidence, fieldName, ExpectedValue(fieldName)));

    public string CanonicalValue => string.Join("\u001f", RequiredEvidenceFields.Select(ExpectedValue));
    private string? ExpectedValue(string field) => field switch
    {
        "Sequence" => Sequence.ToString(System.Globalization.CultureInfo.InvariantCulture),
        "AccountCode" => AccountCode, "Side" => Side.ToString(), "ConditionId" => ConditionId,
        "AmountBasis" => AmountBasis, "SubledgerUpdates" => SubledgerUpdates,
        "PartyEffect" => PartyEffect, "InventoryEffect" => InventoryEffect, _ => null
    };
    private static bool IsAccountCode(string? value) => !string.IsNullOrWhiteSpace(value) &&
        value.All(char.IsAsciiDigit) && !string.Equals(value, "110809", StringComparison.Ordinal);
    private static bool HasSafeToken(string? value) => !string.IsNullOrWhiteSpace(value) && !value.Any(char.IsControl);
}

public enum PostingRuleStatus { Draft, Accepted, Blocked, Inactive }

/// <summary>Runtime projection of every 7B field. Evidence must match the represented value.</summary>
public sealed record PostingRuleDefinition(
    string FinancialEventId, int Version, PostingRuleStatus Status,
    string DebitAccountCode, string CreditAccountCode, string AmountBasis,
    string RecognitionTime, string SourceReference, string DecisionReference,
    DateOnly EffectiveFrom, DateOnly? EffectiveTo, bool IdempotencyRequired,
    bool AtomicityRequired, bool CreatesTaxLine,
    IReadOnlyCollection<FieldEvidence>? AcceptanceEvidence = null)
{
    /// <summary>All potential lines. Empty or incomplete line sets are never executable.</summary>
    public IReadOnlyList<PostingRuleLine> Lines { get; init; } = Array.Empty<PostingRuleLine>();
    public bool HasCompleteLineDefinitions =>
        Lines is { Count: >= 2 } && Lines.All(line => line is not null && line.HasCompleteEvidence) &&
        Lines.Select(line => line.Sequence).Distinct().Count() == Lines.Count &&
        Lines.Any(line => line.Side == PostingRuleLineSide.Debit) &&
        Lines.Any(line => line.Side == PostingRuleLineSide.Credit) &&
        Lines.Any(line => line.Side == PostingRuleLineSide.Debit && line.AccountCode == DebitAccountCode) &&
        Lines.Any(line => line.Side == PostingRuleLineSide.Credit && line.AccountCode == CreditAccountCode);
    public string CanonicalLineManifest => string.Join("\n", Lines.OrderBy(line => line.Sequence).Select(line => line.CanonicalValue));
    public string? EventName { get; init; }
    public string? SourceEvent { get; init; }
    public string? Trigger { get; init; }
    public string? Preconditions { get; init; }
    public string? SourceDocument { get; init; }
    public string? DebitCondition { get; init; }
    public string? CreditCondition { get; init; }
    public string? CostBasis { get; init; }
    public string? FinancialEventTaxModeBinding { get; init; }
    public int FinancialEventTaxMode { get; init; }
    public string? SubledgerUpdates { get; init; }
    public string? Dimensions { get; init; }
    public string? InventoryEffect { get; init; }
    public string? PartyEffect { get; init; }
    public string? PostingIdentityDefinition { get; init; }
    public string? IdempotencyKeyDefinition { get; init; }
    public string? ReversalRule { get; init; }
    public string? PeriodRule { get; init; }
    public string? AtomicityBoundaryDefinition { get; init; }
    public string? RetryBehavior { get; init; }
    public string? Authorization { get; init; }
    public string? AuditEvents { get; init; }
    public string? TestCaseIds { get; init; }
    public string? EvidenceRequirements { get; init; }
    public string? DesignStatus { get; init; }
    public IReadOnlyCollection<string> OpenIssueIds { get; init; } = Array.Empty<string>();

    public static IReadOnlyList<string> RequiredAcceptanceFields { get; } =
    [
        "FEId", "EventName", "SourceEvent", "Trigger", "Preconditions", "RecognitionTime",
        "SourceDocument", "DebitAccountCode", "DebitCondition", "CreditAccountCode",
        "CreditCondition", "AmountBasis", "CostBasis", "TaxMode", "SubledgerUpdates",
        "Dimensions", "InventoryEffect", "PartyEffect", "PostingIdentity", "IdempotencyKey",
        "ReversalRule", "PeriodRule", "AtomicityBoundary", "RetryBehavior", "Authorization",
        "AuditEvents", "TestCaseIDs", "EvidenceRequirements", "SourceRefs", "DesignStatus",
        "OpenIssueIDs", "DecisionReferences", "PostingLines"
    ];

    public static IReadOnlyList<string> RequiredVerifiedAcceptanceFields { get; } = RequiredAcceptanceFields;

    public bool HasCompleteAcceptanceEvidence =>
        FieldEvidenceValidator.IsComplete(AcceptanceEvidence, RequiredAcceptanceFields, RequiredVerifiedAcceptanceFields) &&
        RequiredAcceptanceFields.All(fieldName => FieldEvidenceValidator.Matches(AcceptanceEvidence, fieldName, ExpectedEvidenceValue(fieldName)));

    public bool IsExecutableOn(DateOnly date) =>
        Status == PostingRuleStatus.Accepted && Version > 0 &&
        IsAccountCode(DebitAccountCode) && IsAccountCode(CreditAccountCode) &&
        !string.IsNullOrWhiteSpace(FinancialEventId) &&
        !string.IsNullOrWhiteSpace(EventName) &&
        string.Equals(DesignStatus, "ACCEPTED", StringComparison.Ordinal) &&
        OpenIssueIds is { Count: 0 } &&
        !string.IsNullOrWhiteSpace(AmountBasis) &&
        !string.IsNullOrWhiteSpace(RecognitionTime) &&
        !string.IsNullOrWhiteSpace(SourceReference) &&
        !string.IsNullOrWhiteSpace(DecisionReference) &&
        !string.IsNullOrWhiteSpace(FinancialEventTaxModeBinding) && FinancialEventTaxMode >= 0 &&
        !string.IsNullOrWhiteSpace(PostingIdentityDefinition) &&
        !string.IsNullOrWhiteSpace(IdempotencyKeyDefinition) &&
        !string.IsNullOrWhiteSpace(AtomicityBoundaryDefinition) &&
        IdempotencyRequired && AtomicityRequired &&
        HasCompleteAcceptanceEvidence && HasCompleteLineDefinitions &&
        date >= EffectiveFrom && (!EffectiveTo.HasValue || date <= EffectiveTo.Value);

    public string? GetExpectedEvidenceValueForTesting(string fieldName) => ExpectedEvidenceValue(fieldName);

    private string? ExpectedEvidenceValue(string fieldName) => fieldName switch
    {
        "FEId" => FinancialEventId,
        "EventName" => EventName,
        "SourceEvent" => SourceEvent,
        "Trigger" => Trigger,
        "Preconditions" => Preconditions,
        "RecognitionTime" => RecognitionTime,
        "SourceDocument" => SourceDocument,
        "DebitAccountCode" => DebitAccountCode,
        "DebitCondition" => DebitCondition,
        "CreditAccountCode" => CreditAccountCode,
        "CreditCondition" => CreditCondition,
        "AmountBasis" => AmountBasis,
        "CostBasis" => CostBasis,
        "TaxMode" => FinancialEventTaxModeBinding,
        "SubledgerUpdates" => SubledgerUpdates,
        "Dimensions" => Dimensions,
        "InventoryEffect" => InventoryEffect,
        "PartyEffect" => PartyEffect,
        "PostingIdentity" => PostingIdentityDefinition,
        "IdempotencyKey" => IdempotencyKeyDefinition,
        "ReversalRule" => ReversalRule,
        "PeriodRule" => PeriodRule,
        "AtomicityBoundary" => AtomicityBoundaryDefinition,
        "RetryBehavior" => RetryBehavior,
        "Authorization" => Authorization,
        "AuditEvents" => AuditEvents,
        "TestCaseIDs" => TestCaseIds,
        "EvidenceRequirements" => EvidenceRequirements,
        "SourceRefs" => SourceReference,
        "DesignStatus" => DesignStatus,
        "OpenIssueIDs" => OpenIssueIds is { Count: 0 } ? "NONE" : string.Join("\u001f", OpenIssueIds),
        "DecisionReferences" => DecisionReference,
        "PostingLines" => CanonicalLineManifest,
        _ => null
    };

    private static bool IsAccountCode(string value) =>
        !string.IsNullOrWhiteSpace(value) && value.All(char.IsAsciiDigit) &&
        !string.Equals(value, "110809", StringComparison.Ordinal);
}

/// <summary>
/// Exact, organization- and source-scope-matched Tax Matrix entry resolved from its immutable
/// legal header. TaxTreatment and calculation inputs never come from AccountDefinition or caller overrides.
/// </summary>
public sealed record TaxMatrixSnapshot(
    int Version,
    string? MatrixVersion,
    string? SourceReference,
    DateOnly? EffectiveFrom,
    DateOnly? EffectiveTo,
    bool SpecialistApproved,
    int EntryVersion,
    string? ItemServiceClassification,
    string? TaxpayerStatus,
    string? JurisdictionCode,
    string? TaxTreatment,
    string? RateNumerator,
    string? RateDenominator,
    string? ExemptionCode,
    bool TaxLineRequired,
    string? CalculationBase,
    string? RoundingMode,
    bool HasVerifiedMatchingEntry)
{
    public bool IsVerifiedForDate(DateOnly date) =>
        Version > 0 && EntryVersion > 0 &&
        !string.IsNullOrWhiteSpace(MatrixVersion) &&
        !string.IsNullOrWhiteSpace(SourceReference) &&
        !string.IsNullOrWhiteSpace(ItemServiceClassification) &&
        !string.IsNullOrWhiteSpace(TaxpayerStatus) &&
        !string.IsNullOrWhiteSpace(JurisdictionCode) &&
        !string.IsNullOrWhiteSpace(TaxTreatment) &&
        EffectiveFrom.HasValue &&
        date >= EffectiveFrom.Value && (!EffectiveTo.HasValue || date <= EffectiveTo.Value) &&
        SpecialistApproved && HasVerifiedMatchingEntry &&
        (TaxLineRequired
            ? RateNumerator is not null && RateDenominator is not null &&
              System.Numerics.BigInteger.TryParse(RateNumerator, out var numerator) && numerator > 0 &&
              System.Numerics.BigInteger.TryParse(RateDenominator, out var denominator) && denominator > 0 &&
              CalculationBase is "SOURCE_AMOUNT" or "NET_AMOUNT" or "GROSS_AMOUNT" &&
              RoundingMode is "FLOOR" or "CEILING" or "HALF_UP"
            : !string.IsNullOrWhiteSpace(ExemptionCode));

    public bool AllowsTaxLine(DateOnly date) => IsVerifiedForDate(date) && TaxLineRequired;

    public bool MatchesScope(IReadOnlyDictionary<string,string> values) =>
        values.TryGetValue("tax_item_service_classification",out var item) &&
        values.TryGetValue("tax_taxpayer_status",out var taxpayer) &&
        values.TryGetValue("tax_jurisdiction_code",out var jurisdiction) &&
        string.Equals(item,ItemServiceClassification,StringComparison.Ordinal) &&
        string.Equals(taxpayer,TaxpayerStatus,StringComparison.Ordinal) &&
        string.Equals(jurisdiction,JurisdictionCode,StringComparison.Ordinal);
}
