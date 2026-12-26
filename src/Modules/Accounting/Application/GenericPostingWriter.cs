using System.Numerics;
using System.Text.RegularExpressions;
using MDGsm.Accounting.Domain;

namespace MDGsm.Accounting.Application;

/// <summary>Untrusted source-module event envelope; trust is established by its registered validator.</summary>
public sealed record PostingSourceEventEnvelope(
    string SourceModule, string SourceDocumentId, string SourceEventId, string SourceEventType,
    string FinancialEventId, string SourceVersion, Guid OrganizationId, Guid FiscalPeriodId,
    DateOnly EffectiveDate, bool RecognitionEvidencePresent, string PayloadSha256, string EvidenceReference, string ActorReference,
    string AuditCorrelationReference, IReadOnlyDictionary<string, string> Values);

/// <summary>Canonical source facts returned by a trusted module-owned validator.</summary>
public sealed record ValidatedPostingSourceEvent(
    string SourceModule, string SourceDocumentId, string SourceEventId, string SourceEventType,
    string FinancialEventId, string SourceVersion, Guid OrganizationId, Guid FiscalPeriodId,
    DateOnly EffectiveDate, bool RecognitionEvidencePresent, string PayloadSha256, string EvidenceReference, string ActorReference,
    string AuditCorrelationReference, IReadOnlyDictionary<string, string> Values);

public interface IPostingSourceEventValidator
{
    ValueTask<ValidatedPostingSourceEvent?> ValidateAsync(PostingSourceEventEnvelope envelope, CancellationToken cancellationToken);
}

public sealed record PostingCalculatedLine(int Sequence, string AccountCode, PostingRuleLineSide Side, long AmountIrr);

public interface IPostingAmountCalculator
{
    /// <summary>Uses registered deterministic amount-basis handlers; never executes rule text as code.</summary>
    ValueTask<IReadOnlyList<PostingCalculatedLine>> CalculateAsync(
        PostingRuleDefinition acceptedRule, ValidatedPostingSourceEvent sourceEvent, CancellationToken cancellationToken);
}

public sealed record GenericPostingPersistenceRequest(
    PostingIdentity Identity, ValidatedPostingSourceEvent SourceEvent, PostingRuleDefinition AcceptedRule,
    IReadOnlyList<PostingCalculatedLine> Lines, string PayloadSha256);

public enum GenericPostingOutcome
{
    Created, Replayed, IdempotencyConflict, SourceEventRejected, PostingBlocked,
    InvalidCalculatedLines, RecoveryRequired, Unavailable
}

public sealed record GenericPostingResult(GenericPostingOutcome Outcome, Guid? JournalId, Guid? ReceiptId, string? ReasonCode)
{
    public bool Succeeded => Outcome is GenericPostingOutcome.Created or GenericPostingOutcome.Replayed;

    public static GenericPostingResult Failure(GenericPostingOutcome outcome, string reasonCode)
    {
        if (outcome is GenericPostingOutcome.Created or GenericPostingOutcome.Replayed)
            throw new ArgumentOutOfRangeException(nameof(outcome));
        ArgumentException.ThrowIfNullOrWhiteSpace(reasonCode);
        return new(outcome, null, null, reasonCode);
    }
}

public interface IGenericPostingPersistenceStore
{
    /// <summary>
    /// Re-reads and locks the current Accepted rule, accounts and fiscal period before
    /// writing Journal, lines, audit/outbox and receipt atomically. Caller snapshots are not authoritative.
    /// </summary>
    ValueTask<GenericPostingResult> PersistAsync(GenericPostingPersistenceRequest request, CancellationToken cancellationToken);
}

public interface IGenericPostingWriter
{
    ValueTask<GenericPostingResult> PostAsync(
        PostingSourceEventEnvelope sourceEvent, TaxPolicySnapshot? taxPolicy, CancellationToken cancellationToken = default);
}

/// <summary>
/// Shared application orchestration. It is not host-registered until generic persistence
/// and every source-owned validator have passed their PostgreSQL and security gates.
/// </summary>
public sealed class GenericPostingWriter(
    IPostingSourceEventValidator sourceValidator,
    IPostingRuleCatalog rules,
    PostingPreflightService preflight,
    IPostingAmountCalculator amountCalculator,
    IGenericPostingPersistenceStore persistenceStore) : IGenericPostingWriter
{
    private static readonly Regex Sha256Pattern = new("^[0-9a-f]{64}$", RegexOptions.CultureInvariant);

    public async ValueTask<GenericPostingResult> PostAsync(
        PostingSourceEventEnvelope sourceEvent, TaxPolicySnapshot? taxPolicy, CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(sourceEvent);
        cancellationToken.ThrowIfCancellationRequested();

        if (!IsEnvelopeWellFormed(sourceEvent))
            return GenericPostingResult.Failure(GenericPostingOutcome.SourceEventRejected, "accounting_posting_source_event_invalid");

        var validated = await sourceValidator.ValidateAsync(sourceEvent, cancellationToken).ConfigureAwait(false);
        if (validated is null || !MatchesEnvelope(sourceEvent, validated))
            return GenericPostingResult.Failure(GenericPostingOutcome.SourceEventRejected, "accounting_posting_source_event_not_verified");

        var preflightResult = await preflight.EvaluateAsync(
            new PostingPreflightRequest(validated.FinancialEventId, validated.EffectiveDate,
                validated.RecognitionEvidencePresent, taxPolicy), cancellationToken).ConfigureAwait(false);
        if (!preflightResult.IsEligible)
            return GenericPostingResult.Failure(GenericPostingOutcome.PostingBlocked, "accounting_posting_preflight_blocked");

        var rule = await rules.FindAsync(validated.FinancialEventId, validated.EffectiveDate, cancellationToken).ConfigureAwait(false);
        if (rule is null || rule.Version != preflightResult.PostingRuleVersion ||
            !string.Equals(rule.SourceEvent, validated.SourceEventType, StringComparison.Ordinal) ||
            !rule.IsExecutableOn(validated.EffectiveDate))
            return GenericPostingResult.Failure(GenericPostingOutcome.PostingBlocked, "accounting_posting_rule_changed_or_unavailable");

        IReadOnlyList<PostingCalculatedLine> calculated;
        try
        {
            calculated = await amountCalculator.CalculateAsync(rule, validated, cancellationToken).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested) { throw; }
        catch
        {
            return GenericPostingResult.Failure(GenericPostingOutcome.InvalidCalculatedLines, "accounting_posting_amount_calculation_failed");
        }

        if (!AreCalculatedLinesValid(rule, calculated))
            return GenericPostingResult.Failure(GenericPostingOutcome.InvalidCalculatedLines, "accounting_posting_calculated_lines_invalid");

        var identity = PostingIdentity.Create(validated.SourceModule, validated.SourceDocumentId, validated.SourceEventId,
            "FINANCIAL_EVENT_POSTING", validated.SourceVersion, validated.PayloadSha256);
        var request = new GenericPostingPersistenceRequest(identity, validated, rule,
            Array.AsReadOnly(calculated.OrderBy(line => line.Sequence).ToArray()), validated.PayloadSha256);

        return await persistenceStore.PersistAsync(request, cancellationToken).ConfigureAwait(false);
    }

    private static bool IsEnvelopeWellFormed(PostingSourceEventEnvelope value) =>
        HasCanonicalText(value.SourceModule) && HasCanonicalText(value.SourceDocumentId) &&
        HasCanonicalText(value.SourceEventId) && HasCanonicalText(value.SourceEventType) &&
        HasCanonicalText(value.FinancialEventId) && HasCanonicalText(value.SourceVersion) &&
        value.OrganizationId != Guid.Empty && value.FiscalPeriodId != Guid.Empty &&
        value.PayloadSha256 is { Length: 64 } && Sha256Pattern.IsMatch(value.PayloadSha256) && HasCanonicalText(value.EvidenceReference) &&
        HasCanonicalText(value.ActorReference) && HasCanonicalText(value.AuditCorrelationReference) &&
        value.Values is not null;

    private static bool MatchesEnvelope(PostingSourceEventEnvelope envelope, ValidatedPostingSourceEvent value) =>
        envelope.SourceModule == value.SourceModule && envelope.SourceDocumentId == value.SourceDocumentId &&
        envelope.SourceEventId == value.SourceEventId && envelope.SourceEventType == value.SourceEventType &&
        envelope.FinancialEventId == value.FinancialEventId && envelope.SourceVersion == value.SourceVersion &&
        envelope.OrganizationId == value.OrganizationId && envelope.FiscalPeriodId == value.FiscalPeriodId &&
        envelope.EffectiveDate == value.EffectiveDate && envelope.RecognitionEvidencePresent == value.RecognitionEvidencePresent && envelope.PayloadSha256 == value.PayloadSha256 &&
        envelope.EvidenceReference == value.EvidenceReference && envelope.ActorReference == value.ActorReference &&
        envelope.AuditCorrelationReference == value.AuditCorrelationReference && value.Values is not null &&
        value.Values.Count == envelope.Values.Count &&
        envelope.Values.All(pair => value.Values.TryGetValue(pair.Key, out var item) && pair.Value == item);

    private static bool AreCalculatedLinesValid(PostingRuleDefinition rule, IReadOnlyList<PostingCalculatedLine>? lines)
    {
        if (lines is null || lines.Count < 2 || lines.Any(line => line is null || line.Sequence <= 0 ||
            string.IsNullOrWhiteSpace(line.AccountCode) || line.AmountIrr <= 0 || !Enum.IsDefined(line.Side)) ||
            lines.Select(line => line.Sequence).Distinct().Count() != lines.Count)
            return false;

        var definitions = rule.Lines.ToDictionary(line => line.Sequence);
        if (lines.Any(line => !definitions.TryGetValue(line.Sequence, out var definition) ||
            definition.AccountCode != line.AccountCode || definition.Side != line.Side))
            return false;

        var debits = lines.Where(line => line.Side == PostingRuleLineSide.Debit)
            .Aggregate(BigInteger.Zero, (sum, line) => sum + line.AmountIrr);
        var credits = lines.Where(line => line.Side == PostingRuleLineSide.Credit)
            .Aggregate(BigInteger.Zero, (sum, line) => sum + line.AmountIrr);
        return debits > BigInteger.Zero && debits == credits && debits <= long.MaxValue;
    }

    private static bool HasCanonicalText(string? value) =>
        !string.IsNullOrWhiteSpace(value) && value == value.Trim() && !value.Any(char.IsControl);
}
