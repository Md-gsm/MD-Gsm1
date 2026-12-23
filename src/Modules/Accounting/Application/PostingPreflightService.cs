using MDGsm.Accounting.Domain;

namespace MDGsm.Accounting.Application;

public interface IPostingRuleCatalog
{
    ValueTask<PostingRuleDefinition?> FindAsync(string financialEventId, DateOnly effectiveDate, CancellationToken cancellationToken);
}

public interface IAccountCatalog
{
    ValueTask<AccountDefinition?> FindByCodeAsync(string accountCode, CancellationToken cancellationToken);
}

public interface IFiscalPeriodCatalog
{
    ValueTask<FiscalPeriod?> FindForDateAsync(DateOnly effectiveDate, CancellationToken cancellationToken);
}

public enum PostingBlockReason
{
    InvalidFinancialEvent,
    PostingRuleNotFound,
    PostingRuleNotAcceptedOrIncomplete,
    FiscalPeriodNotFound,
    FiscalPeriodClosedOrDateOutside,
    DebitAccountNotFound,
    CreditAccountNotFound,
    DebitAccountIneligible,
    CreditAccountIneligible,
    TaxModeDisabled,
    TaxMatrixNotVerified,
    ConditionalLineEvaluationUnavailable,
    MultiLineBalanceEvaluationUnavailable
}

public sealed record PostingPreflightRequest(
    string FinancialEventId,
    DateOnly EffectiveDate,
    bool RecognitionEvidencePresent,
    TaxPolicySnapshot? TaxPolicy);

public sealed record PostingPreflightResult(
    bool IsEligible,
    IReadOnlyList<PostingBlockReason> BlockReasons,
    int? PostingRuleVersion)
{
    public static PostingPreflightResult Blocked(IEnumerable<PostingBlockReason> reasons, int? ruleVersion = null) =>
        new(false, Array.AsReadOnly(reasons.Distinct().ToArray()), ruleVersion);

    public static PostingPreflightResult Eligible(int ruleVersion) =>
        new(true, Array.Empty<PostingBlockReason>(), ruleVersion);
}

/// <summary>
/// Read-only fail-closed evaluation. This service never creates a Journal or mutates a
/// subledger; posting requires a separately implemented transactional writer.
/// </summary>
public sealed class PostingPreflightService(
    IPostingRuleCatalog rules,
    IAccountCatalog accounts,
    IFiscalPeriodCatalog periods)
{
    public async ValueTask<PostingPreflightResult> EvaluateAsync(
        PostingPreflightRequest request,
        CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(request);
        cancellationToken.ThrowIfCancellationRequested();
        if (string.IsNullOrWhiteSpace(request.FinancialEventId))
            return PostingPreflightResult.Blocked([PostingBlockReason.InvalidFinancialEvent]);

        var rule = await rules.FindAsync(request.FinancialEventId, request.EffectiveDate, cancellationToken);
        if (rule is null)
            return PostingPreflightResult.Blocked([PostingBlockReason.PostingRuleNotFound]);

        if (!string.Equals(rule.FinancialEventId, request.FinancialEventId, StringComparison.Ordinal) ||
            !rule.IsExecutableOn(request.EffectiveDate))
            return PostingPreflightResult.Blocked([PostingBlockReason.PostingRuleNotAcceptedOrIncomplete], rule.Version);

        var period = await periods.FindForDateAsync(request.EffectiveDate, cancellationToken);
        if (period is null)
            return PostingPreflightResult.Blocked([PostingBlockReason.FiscalPeriodNotFound], rule.Version);
        if (!period.AllowsPosting(request.EffectiveDate))
            return PostingPreflightResult.Blocked([PostingBlockReason.FiscalPeriodClosedOrDateOutside], rule.Version);

        if (rule.Lines.Any(line => !string.Equals(line.Condition, "ALWAYS", StringComparison.Ordinal)))
            return PostingPreflightResult.Blocked([PostingBlockReason.ConditionalLineEvaluationUnavailable], rule.Version);
        foreach (var line in rule.Lines.OrderBy(line => line.Sequence))
        {
            var account = await accounts.FindByCodeAsync(line.AccountCode, cancellationToken);
            var missing = line.Side == PostingSide.Debit ? PostingBlockReason.DebitAccountNotFound : PostingBlockReason.CreditAccountNotFound;
            var ineligible = line.Side == PostingSide.Debit ? PostingBlockReason.DebitAccountIneligible : PostingBlockReason.CreditAccountIneligible;
            if (account is null) return PostingPreflightResult.Blocked([missing], rule.Version);
            if (!account.CanAutomatedPost(request.FinancialEventId, request.EffectiveDate, request.RecognitionEvidencePresent))
                return PostingPreflightResult.Blocked([ineligible], rule.Version);
        }
        foreach (var taxLine in rule.Lines.Where(line => line.IsTaxLine))
        {
            if (request.TaxPolicy?.TaxMode == 0) return PostingPreflightResult.Blocked([PostingBlockReason.TaxModeDisabled], rule.Version);
            if (request.TaxPolicy is null || !request.TaxPolicy.AllowsTaxLine(request.EffectiveDate, taxLine.TaxMatrixVersion,
                taxLine.TaxMatrixSourceReference, taxLine.TaxEffectiveFrom, taxLine.TaxEffectiveTo))
                return PostingPreflightResult.Blocked([PostingBlockReason.TaxMatrixNotVerified], rule.Version);
        }

        // Multi-line rules are represented and all lines are checked, but this
        // preflight has no conditional amount evaluator/balance engine yet.
        if (rule.Lines.Count > 2)
            return PostingPreflightResult.Blocked([PostingBlockReason.MultiLineBalanceEvaluationUnavailable], rule.Version);

        return PostingPreflightResult.Eligible(rule.Version);
    }
}
