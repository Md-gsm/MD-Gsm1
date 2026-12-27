using System.Collections.ObjectModel;
using System.Numerics;
using MDGsm.Accounting.Domain;

namespace MDGsm.Accounting.Application;

/// <summary>Untrusted source-module event envelope; trust is established by its module-owned validator.</summary>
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
    /// <summary>The exact source-module key owned by this validator, for example "Sales".</summary>
    string SourceModule { get; }

    ValueTask<ValidatedPostingSourceEvent?> ValidateAsync(
        PostingSourceEventEnvelope envelope,
        CancellationToken cancellationToken);
}

/// <summary>Exact, fail-closed routing from an untrusted source module key to one module-owned validator.</summary>
public interface IPostingSourceEventValidatorRegistry
{
    IPostingSourceEventValidator? Resolve(string sourceModule);
}

public sealed class PostingSourceEventValidatorRegistry : IPostingSourceEventValidatorRegistry
{
    private readonly IReadOnlyDictionary<string, IPostingSourceEventValidator> _validators;

    public PostingSourceEventValidatorRegistry(IEnumerable<IPostingSourceEventValidator> validators)
    {
        ArgumentNullException.ThrowIfNull(validators);

        var indexed = new Dictionary<string, IPostingSourceEventValidator>(StringComparer.Ordinal);
        foreach (var validator in validators)
        {
            if (validator is null || !HasCanonicalText(validator.SourceModule))
                throw new ArgumentException("Every source-event validator must declare one canonical module key.", nameof(validators));

            if (!indexed.TryAdd(validator.SourceModule, validator))
                throw new InvalidOperationException(
                    $"More than one Posting source-event validator is registered for module '{validator.SourceModule}'.");
        }

        _validators = new ReadOnlyDictionary<string, IPostingSourceEventValidator>(indexed);
    }

    public IPostingSourceEventValidator? Resolve(string sourceModule) =>
        HasCanonicalText(sourceModule) && _validators.TryGetValue(sourceModule, out var validator)
            ? validator
            : null;

    private static bool HasCanonicalText(string? value) =>
        !string.IsNullOrWhiteSpace(value) && value == value.Trim() && !value.Any(char.IsControl);
}

/// <summary>
/// Trusted, server-side, organization-scoped Tax Policy lookup. Callers must never supply
/// a TaxPolicySnapshot to the Posting API.
/// </summary>
public interface IPostingTaxPolicyCatalog
{
    ValueTask<TaxPolicySnapshot?> FindForOrganizationAsync(
        Guid organizationId,
        DateOnly effectiveDate,
        CancellationToken cancellationToken);
}

public sealed record PostingCalculatedLine(int Sequence, string AccountCode, PostingRuleLineSide Side, long AmountIrr);

public interface IPostingAmountCalculator
{
    /// <summary>Uses registered deterministic amount-basis handlers; never executes rule text as code.</summary>
    ValueTask<IReadOnlyList<PostingCalculatedLine>> CalculateAsync(
        PostingRuleDefinition acceptedRule,
        ValidatedPostingSourceEvent sourceEvent,
        CancellationToken cancellationToken);
}

public sealed record GenericPostingPersistenceRequest(
    PostingIdentity Identity,
    ValidatedPostingSourceEvent SourceEvent,
    PostingRuleDefinition AcceptedRule,
    IReadOnlyList<PostingCalculatedLine> Lines,
    string PayloadSha256);

public enum GenericPostingOutcome
{
    Created, Replayed, IdempotencyConflict, SourceEventRejected, PostingBlocked,
    InvalidCalculatedLines, RecoveryRequired, Unavailable
}

public sealed record GenericPostingResult(GenericPostingOutcome Outcome, Guid? JournalId, Guid? ReceiptId, string? ReasonCode)
{
    public bool Succeeded => Outcome is GenericPostingOutcome.Created or GenericPostingOutcome.Replayed;

    public static GenericPostingResult Success(GenericPostingOutcome outcome, Guid journalId, Guid receiptId)
    {
        if (outcome is not GenericPostingOutcome.Created and not GenericPostingOutcome.Replayed)
            throw new ArgumentOutOfRangeException(nameof(outcome));
        if (journalId == Guid.Empty || receiptId == Guid.Empty)
            throw new ArgumentException("Committed Journal and receipt identifiers are required.");
        return new(outcome, journalId, receiptId, null);
    }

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
    /// Re-reads and locks the current Accepted rule, accounts and exact organization/fiscal period
    /// before writing Journal, lines, AuditIntent/Outbox, history and receipt atomically.
    /// Caller snapshots are never authoritative.
    /// </summary>
    ValueTask<GenericPostingResult> PersistAsync(
        GenericPostingPersistenceRequest request,
        CancellationToken cancellationToken);
}

public interface IGenericPostingWriter
{
    ValueTask<GenericPostingResult> PostAsync(
        PostingSourceEventEnvelope sourceEvent,
        CancellationToken cancellationToken = default);
}

/// <summary>
/// Shared application orchestration. This is not host-registered until generic PostgreSQL
/// persistence and source-owned validators have passed their PostgreSQL and security gates.
/// </summary>
public sealed class GenericPostingWriter(
    IPostingSourceEventValidatorRegistry sourceValidators,
    IPostingTaxPolicyCatalog taxPolicies,
    PostingPreflightService preflight,
    IPostingAmountCalculator amountCalculator,
    IGenericPostingPersistenceStore persistenceStore) : IGenericPostingWriter
{
    public async ValueTask<GenericPostingResult> PostAsync(
        PostingSourceEventEnvelope sourceEvent,
        CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(sourceEvent);
        cancellationToken.ThrowIfCancellationRequested();

        // Snapshot caller-owned collection state before the first await. A module validator
        // must never observe a payload that changes while its asynchronous read is in flight.
        var envelopeValues = FreezeValues(sourceEvent.Values);
        if (!IsEnvelopeWellFormed(sourceEvent) || envelopeValues is null)
            return GenericPostingResult.Failure(
                GenericPostingOutcome.SourceEventRejected,
                "accounting_posting_source_event_invalid");

        var envelope = sourceEvent with { Values = envelopeValues };
        var validator = sourceValidators.Resolve(envelope.SourceModule);
        if (validator is null)
            return GenericPostingResult.Failure(
                GenericPostingOutcome.SourceEventRejected,
                "accounting_posting_source_module_not_registered");

        ValidatedPostingSourceEvent? validated;
        try
        {
            validated = await validator.ValidateAsync(envelope, cancellationToken).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            throw;
        }
        catch
        {
            return GenericPostingResult.Failure(
                GenericPostingOutcome.Unavailable,
                "accounting_posting_source_validation_unavailable");
        }

        if (validated is null)
            return GenericPostingResult.Failure(
                GenericPostingOutcome.SourceEventRejected,
                "accounting_posting_source_event_not_verified");

        var validatedValues = FreezeValues(validated.Values);
        if (validatedValues is null)
            return GenericPostingResult.Failure(
                GenericPostingOutcome.SourceEventRejected,
                "accounting_posting_validated_payload_invalid");

        validated = validated with { Values = validatedValues };
        if (!MatchesEnvelope(envelope, validated))
            return GenericPostingResult.Failure(
                GenericPostingOutcome.SourceEventRejected,
                "accounting_posting_source_event_not_verified");

        TaxPolicySnapshot? taxPolicy;
        try
        {
            taxPolicy = await taxPolicies.FindForOrganizationAsync(
                validated.OrganizationId, validated.EffectiveDate, cancellationToken).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            throw;
        }
        catch
        {
            return GenericPostingResult.Failure(
                GenericPostingOutcome.Unavailable,
                "accounting_posting_tax_policy_lookup_unavailable");
        }

        var preflightResult = await preflight.EvaluateAsync(
            new PostingPreflightRequest(
                validated.FinancialEventId,
                validated.EffectiveDate,
                validated.RecognitionEvidencePresent,
                taxPolicy),
            cancellationToken).ConfigureAwait(false);

        if (!preflightResult.IsEligible)
            return GenericPostingResult.Failure(
                GenericPostingOutcome.PostingBlocked,
                "accounting_posting_preflight_blocked");

        var rule = preflightResult.AcceptedRule;
        if (rule is null ||
            rule.Version != preflightResult.PostingRuleVersion ||
            !string.Equals(rule.FinancialEventId, validated.FinancialEventId, StringComparison.Ordinal) ||
            !string.Equals(rule.SourceEvent, validated.SourceEventType, StringComparison.Ordinal) ||
            !rule.IsExecutableOn(validated.EffectiveDate))
        {
            return GenericPostingResult.Failure(
                GenericPostingOutcome.PostingBlocked,
                "accounting_posting_rule_changed_or_unavailable");
        }

        IReadOnlyList<PostingCalculatedLine> calculated;
        try
        {
            calculated = await amountCalculator.CalculateAsync(rule, validated, cancellationToken)
                .ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            throw;
        }
        catch
        {
            return GenericPostingResult.Failure(
                GenericPostingOutcome.InvalidCalculatedLines,
                "accounting_posting_amount_calculation_failed");
        }

        if (!AreCalculatedLinesValid(rule, calculated))
            return GenericPostingResult.Failure(
                GenericPostingOutcome.InvalidCalculatedLines,
                "accounting_posting_calculated_lines_invalid");

        var identity = PostingIdentity.Create(
            validated.SourceModule,
            validated.SourceDocumentId,
            validated.SourceEventId,
            "FINANCIAL_EVENT_POSTING",
            validated.SourceVersion,
            validated.PayloadSha256);

        var frozenRule = rule with
        {
            Lines = Array.AsReadOnly(rule.Lines.OrderBy(line => line.Sequence).ToArray()),
            AcceptanceEvidence = rule.AcceptanceEvidence is null
                ? null
                : Array.AsReadOnly(rule.AcceptanceEvidence.ToArray()),
            OpenIssueIds = Array.AsReadOnly(rule.OpenIssueIds.ToArray())
        };
        var request = new GenericPostingPersistenceRequest(
            identity,
            validated,
            frozenRule,
            Array.AsReadOnly(calculated.OrderBy(line => line.Sequence).ToArray()),
            validated.PayloadSha256);

        // A failure after a COMMIT attempt may have an unknown outcome. The concrete
        // store must reconcile its immutable receipt and return RecoveryRequired if it
        // cannot prove either commit or rollback; this boundary never invents success.
        try
        {
            return await persistenceStore.PersistAsync(request, cancellationToken).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            return GenericPostingResult.Failure(
                GenericPostingOutcome.RecoveryRequired,
                "accounting_posting_commit_outcome_requires_receipt_reconciliation");
        }
        catch
        {
            return GenericPostingResult.Failure(
                GenericPostingOutcome.RecoveryRequired,
                "accounting_posting_persistence_outcome_requires_receipt_reconciliation");
        }
    }

    private static bool IsEnvelopeWellFormed(PostingSourceEventEnvelope value) =>
        HasCanonicalText(value.SourceModule) &&
        HasCanonicalText(value.SourceDocumentId) &&
        HasCanonicalText(value.SourceEventId) &&
        HasCanonicalText(value.SourceEventType) &&
        HasCanonicalText(value.FinancialEventId) &&
        HasCanonicalText(value.SourceVersion) &&
        value.OrganizationId != Guid.Empty &&
        value.FiscalPeriodId != Guid.Empty &&
        IsLowercaseSha256(value.PayloadSha256) &&
        HasCanonicalText(value.EvidenceReference) &&
        HasCanonicalText(value.ActorReference) &&
        HasCanonicalText(value.AuditCorrelationReference);

    private static bool MatchesEnvelope(
        PostingSourceEventEnvelope envelope,
        ValidatedPostingSourceEvent value) =>
        envelope.SourceModule == value.SourceModule &&
        envelope.SourceDocumentId == value.SourceDocumentId &&
        envelope.SourceEventId == value.SourceEventId &&
        envelope.SourceEventType == value.SourceEventType &&
        envelope.FinancialEventId == value.FinancialEventId &&
        envelope.SourceVersion == value.SourceVersion &&
        envelope.OrganizationId == value.OrganizationId &&
        envelope.FiscalPeriodId == value.FiscalPeriodId &&
        envelope.EffectiveDate == value.EffectiveDate &&
        envelope.RecognitionEvidencePresent == value.RecognitionEvidencePresent &&
        envelope.PayloadSha256 == value.PayloadSha256 &&
        envelope.EvidenceReference == value.EvidenceReference &&
        envelope.ActorReference == value.ActorReference &&
        envelope.AuditCorrelationReference == value.AuditCorrelationReference &&
        value.Values.Count == envelope.Values.Count &&
        envelope.Values.All(pair =>
            value.Values.TryGetValue(pair.Key, out var item) &&
            string.Equals(pair.Value, item, StringComparison.Ordinal));

    private static bool AreCalculatedLinesValid(
        PostingRuleDefinition rule,
        IReadOnlyList<PostingCalculatedLine>? lines)
    {
        if (lines is null ||
            lines.Count < 2 ||
            lines.Any(line => line is null ||
                line.Sequence <= 0 ||
                !HasCanonicalText(line.AccountCode) ||
                string.Equals(line.AccountCode, "110809", StringComparison.Ordinal) ||
                line.AmountIrr <= 0 ||
                !Enum.IsDefined(line.Side)) ||
            lines.Select(line => line.Sequence).Distinct().Count() != lines.Count)
            return false;

        // IsExecutableOn rejects duplicate or incomplete rule-line sequences before this
        // point. Each calculated line must still be a member of that exact accepted set.
        var definitions = rule.Lines.ToDictionary(line => line.Sequence);
        if (lines.Any(line => !definitions.TryGetValue(line.Sequence, out var definition) ||
            !string.Equals(definition.AccountCode, line.AccountCode, StringComparison.Ordinal) ||
            definition.Side != line.Side))
            return false;

        var debits = lines.Where(line => line.Side == PostingRuleLineSide.Debit)
            .Aggregate(BigInteger.Zero, (sum, line) => sum + line.AmountIrr);
        var credits = lines.Where(line => line.Side == PostingRuleLineSide.Credit)
            .Aggregate(BigInteger.Zero, (sum, line) => sum + line.AmountIrr);

        return debits > BigInteger.Zero &&
               credits > BigInteger.Zero &&
               debits == credits &&
               debits <= long.MaxValue &&
               credits <= long.MaxValue;
    }

    private static IReadOnlyDictionary<string, string>? FreezeValues(
        IReadOnlyDictionary<string, string>? values)
    {
        if (values is null)
            return null;

        var copy = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var pair in values)
        {
            if (!HasCanonicalText(pair.Key) ||
                !HasCanonicalText(pair.Value) ||
                !copy.TryAdd(pair.Key, pair.Value))
                return null;
        }

        return new ReadOnlyDictionary<string, string>(copy);
    }

    private static bool IsLowercaseSha256(string? value) =>
        value is { Length: 64 } &&
        value.All(character =>
            character is >= '0' and <= '9' or >= 'a' and <= 'f');

    private static bool HasCanonicalText(string? value) =>
        !string.IsNullOrWhiteSpace(value) &&
        value == value.Trim() &&
        !value.Any(char.IsControl);
}
