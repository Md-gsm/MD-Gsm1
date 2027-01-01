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

    /// <summary>
    /// Resolves an exact organization-owned period. Implementations should override this
    /// method so a date shared by multiple organizations can never select an arbitrary period.
    /// </summary>
    ValueTask<FiscalPeriod?> FindByIdentityAsync(
        Guid organizationId,
        Guid fiscalPeriodId,
        DateOnly effectiveDate,
        CancellationToken cancellationToken) =>
        FindForDateAsync(effectiveDate, cancellationToken);
}

public enum PostingBlockReason
{
    InvalidFinancialEvent,
    PostingRuleNotFound,
    PostingRuleNotAcceptedOrIncomplete,
    FiscalPeriodNotFound,
    FiscalPeriodIdentityMismatch,
    FiscalPeriodClosedOrDateOutside,
    DebitAccountNotFound,
    CreditAccountNotFound,
    DebitAccountIneligible,
    CreditAccountIneligible,
    TaxModeDisabled,
    TaxMatrixNotVerified,
    PostingLineAccountNotFound,
    PostingLineAccountIneligible
}

public sealed record PostingPreflightRequest(
    string FinancialEventId,
    DateOnly EffectiveDate,
    bool RecognitionEvidencePresent,
    TaxMatrixSnapshot? TaxMatrix,
    Guid? OrganizationId = null,
    Guid? FiscalPeriodId = null);

public sealed record PostingPreflightResult(
    bool IsEligible,
    IReadOnlyList<PostingBlockReason> BlockReasons,
    int? PostingRuleVersion)
{
    /// <summary>
    /// The exact Accepted rule snapshot used by this preflight evaluation.
    /// Persistence must re-read and lock this version before committing.
    /// </summary>
    public PostingRuleDefinition? AcceptedRule { get; init; }

    public static PostingPreflightResult Blocked(IEnumerable<PostingBlockReason> reasons, int? ruleVersion = null) =>
        new(false, Array.AsReadOnly(reasons.Distinct().ToArray()), ruleVersion);

    public static PostingPreflightResult Eligible(PostingRuleDefinition rule)
    {
        ArgumentNullException.ThrowIfNull(rule);
        return new(true, Array.Empty<PostingBlockReason>(), rule.Version) { AcceptedRule = rule };
    }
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

        if (request.OrganizationId.HasValue != request.FiscalPeriodId.HasValue ||
            (request.OrganizationId == Guid.Empty && request.FiscalPeriodId.HasValue) ||
            (request.FiscalPeriodId == Guid.Empty && request.OrganizationId.HasValue))
        {
            return PostingPreflightResult.Blocked([PostingBlockReason.FiscalPeriodIdentityMismatch], rule.Version);
        }

        var period = request.OrganizationId.HasValue
            ? await periods.FindByIdentityAsync(
                request.OrganizationId.Value,
                request.FiscalPeriodId!.Value,
                request.EffectiveDate,
                cancellationToken)
            : await periods.FindForDateAsync(request.EffectiveDate, cancellationToken);
        if (period is null)
            return PostingPreflightResult.Blocked([PostingBlockReason.FiscalPeriodNotFound], rule.Version);
        if (request.OrganizationId.HasValue &&
            (period.OrganizationId != request.OrganizationId.Value ||
             period.PeriodId != request.FiscalPeriodId!.Value))
        {
            return PostingPreflightResult.Blocked([PostingBlockReason.FiscalPeriodIdentityMismatch], rule.Version);
        }
        if (!period.AllowsPosting(request.EffectiveDate))
            return PostingPreflightResult.Blocked([PostingBlockReason.FiscalPeriodClosedOrDateOutside], rule.Version);

        // Validate every potential line. Source-event adapters evaluate conditions; this
        // read-only preflight never executes expressions, calculates amounts or writes journals.
        foreach (var line in rule.Lines.OrderBy(item => item.Sequence))
        {
            var account = await accounts.FindByCodeAsync(line.AccountCode, cancellationToken);
            if (account is null)
                return PostingPreflightResult.Blocked([PostingBlockReason.PostingLineAccountNotFound], rule.Version);
            if (!account.CanAutomatedPost(request.FinancialEventId, request.EffectiveDate, request.RecognitionEvidencePresent))
                return PostingPreflightResult.Blocked([PostingBlockReason.PostingLineAccountIneligible], rule.Version);
        }

        if (rule.CreatesTaxLine || rule.Lines.Any(line =>
                string.Equals(line.AmountBasis, "TAX_AMOUNT", StringComparison.Ordinal) ||
                string.Equals(line.ConditionId, "IF_TAX_APPLICABLE", StringComparison.Ordinal)))
        {
            if (rule.FinancialEventTaxMode == 0)
                return PostingPreflightResult.Blocked([PostingBlockReason.TaxModeDisabled], rule.Version);
            if (request.TaxMatrix is null || !request.TaxMatrix.IsVerifiedForDate(request.EffectiveDate))
                return PostingPreflightResult.Blocked([PostingBlockReason.TaxMatrixNotVerified], rule.Version);
        }

        return PostingPreflightResult.Eligible(rule);
    }
}
