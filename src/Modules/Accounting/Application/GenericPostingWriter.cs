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

/// <summary>Reads the active validator version for an exact module/event pair from Accounting's registry.</summary>
public interface IPostingSourceModuleCatalog
{
    ValueTask<int?> FindActiveValidatorVersionAsync(
        string sourceModule, string sourceEventType, CancellationToken cancellationToken);
}

/// <summary>A validator owns exactly one module, event type and validator version.</summary>
public interface IPostingSourceEventValidator
{
    string SourceModule { get; }
    string SourceEventType { get; }
    int ValidatorVersion { get; }

    ValueTask<ValidatedPostingSourceEvent?> ValidateAsync(
        PostingSourceEventEnvelope envelope, CancellationToken cancellationToken);
}

/// <summary>Exact, fail-closed routing by the same composite key used in the PostgreSQL registry.</summary>
public interface IPostingSourceEventValidatorRegistry
{
    IPostingSourceEventValidator? Resolve(string sourceModule, string sourceEventType, int validatorVersion);
}

public sealed class PostingSourceEventValidatorRegistry : IPostingSourceEventValidatorRegistry
{
    private const char KeySeparator = '\u001f';
    private readonly IReadOnlyDictionary<string, IPostingSourceEventValidator> _validators;

    public PostingSourceEventValidatorRegistry(IEnumerable<IPostingSourceEventValidator> validators)
    {
        ArgumentNullException.ThrowIfNull(validators);
        var indexed = new Dictionary<string, IPostingSourceEventValidator>(StringComparer.Ordinal);
        foreach (var validator in validators)
        {
            if (validator is null || !HasCanonicalText(validator.SourceModule) ||
                !HasCanonicalText(validator.SourceEventType) || validator.ValidatorVersion <= 0)
                throw new ArgumentException(
                    "Every source-event validator must declare a canonical module, event type and positive validator version.",
                    nameof(validators));

            var key = BuildKey(validator.SourceModule, validator.SourceEventType, validator.ValidatorVersion);
            if (!indexed.TryAdd(key, validator))
                throw new InvalidOperationException(
                    $"Duplicate Posting validator for '{validator.SourceModule}/{validator.SourceEventType}/v{validator.ValidatorVersion}'.");
        }
        _validators = new ReadOnlyDictionary<string, IPostingSourceEventValidator>(indexed);
    }

    public IPostingSourceEventValidator? Resolve(string sourceModule, string sourceEventType, int validatorVersion)
    {
        if (!HasCanonicalText(sourceModule) || !HasCanonicalText(sourceEventType) || validatorVersion <= 0)
            return null;
        return _validators.TryGetValue(BuildKey(sourceModule, sourceEventType, validatorVersion), out var validator)
            ? validator : null;
    }

    private static string BuildKey(string module, string eventType, int version) =>
        string.Concat(module, KeySeparator, eventType, KeySeparator,
            version.ToString(System.Globalization.CultureInfo.InvariantCulture));

    private static bool HasCanonicalText(string? value) =>
        !string.IsNullOrWhiteSpace(value) && value == value.Trim() && !value.Any(char.IsControl);
}

/// <summary>
/// Trusted, server-side, organization-scoped Tax Matrix lookup. Callers must never supply
/// a TaxMatrixSnapshot to the Posting API.
/// </summary>
public interface IPostingTaxMatrixCatalog
{
    ValueTask<TaxMatrixSnapshot?> FindForOrganizationAsync(
        ValidatedPostingSourceEvent sourceEvent,
        CancellationToken cancellationToken);
}

public sealed record PostingCalculatedLine(int Sequence, string AccountCode, PostingRuleLineSide Side, long AmountIrr);

public interface IPostingAmountCalculator
{
    /// <summary>Uses registered deterministic amount-basis handlers; never executes rule text as code.</summary>
    ValueTask<IReadOnlyList<PostingCalculatedLine>> CalculateAsync(
        PostingRuleDefinition acceptedRule,
        ValidatedPostingSourceEvent sourceEvent,
        TaxMatrixSnapshot? taxMatrix,
        CancellationToken cancellationToken);
}


/// <summary>
/// Closed-vocabulary, deterministic calculator for the generic posting rule language.
/// It interprets only registered condition and amount-basis identifiers; it never
/// evaluates SQL, expressions, scripts or caller-provided code.
/// </summary>
public sealed class DeterministicPostingAmountCalculator : IPostingAmountCalculator
{
    private static readonly IReadOnlyDictionary<string, string> AmountBasisValueKeys =
        new ReadOnlyDictionary<string, string>(new Dictionary<string, string>(StringComparer.Ordinal)
        {
            ["SOURCE_AMOUNT"] = "amount_irr",
            ["SOURCE_NET_AMOUNT"] = "net_amount_irr",
            ["DISCOUNT_AMOUNT"] = "discount_amount_irr",
            ["EXTRA_CHARGE_AMOUNT"] = "extra_charge_amount_irr"
        });

    public ValueTask<IReadOnlyList<PostingCalculatedLine>> CalculateAsync(
        PostingRuleDefinition acceptedRule,
        ValidatedPostingSourceEvent sourceEvent,
        TaxMatrixSnapshot? taxMatrix,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(acceptedRule);
        ArgumentNullException.ThrowIfNull(sourceEvent);
        cancellationToken.ThrowIfCancellationRequested();

        if (acceptedRule.Status != PostingRuleStatus.Accepted ||
            acceptedRule.Version <= 0 ||
            acceptedRule.Lines is not { Count: >= 2 })
        {
            throw new InvalidOperationException("Only a complete Accepted Posting Rule can be calculated.");
        }

        var hasTaxLines = acceptedRule.CreatesTaxLine ||
            acceptedRule.Lines.Any(line =>
                string.Equals(line.ConditionId, "IF_TAX_APPLICABLE", StringComparison.Ordinal) ||
                string.Equals(line.AmountBasis, "TAX_AMOUNT", StringComparison.Ordinal));
        if (hasTaxLines && acceptedRule.FinancialEventTaxMode == 0)
            throw new InvalidOperationException("FinancialEvent.TaxMode=0 forbids every TaxLine and TaxPosting path.");
        if (hasTaxLines && (taxMatrix is null ||
            !taxMatrix.IsVerifiedForDate(sourceEvent.EffectiveDate) ||
            !taxMatrix.MatchesScope(sourceEvent.Values)))
            throw new InvalidOperationException("A tax-sensitive Posting rule requires one verified effective Tax Matrix entry matching item/service, taxpayer and jurisdiction.");

        var calculated = new List<PostingCalculatedLine>(acceptedRule.Lines.Count);
        foreach (var line in acceptedRule.Lines.OrderBy(item => item.Sequence))
        {
            cancellationToken.ThrowIfCancellationRequested();

            if (line is null || !line.HasCompleteEvidence)
                throw new InvalidOperationException("The Accepted Posting Rule contains an incomplete line definition.");

            var condition = EvaluateCondition(line.ConditionId, sourceEvent, acceptedRule.FinancialEventTaxMode, taxMatrix);
            if (!condition)
                continue;

            long amount;
            if (string.Equals(line.AmountBasis, "TAX_AMOUNT", StringComparison.Ordinal))
            {
                amount = CalculateTaxAmount(sourceEvent, taxMatrix!);
                if (amount == 0)
                    continue; // Rounding can legitimately produce no integer-Rial tax line.
            }
            else if (!AmountBasisValueKeys.TryGetValue(line.AmountBasis, out var valueKey) ||
                !sourceEvent.Values.TryGetValue(valueKey, out var rawAmount) ||
                !long.TryParse(rawAmount, System.Globalization.NumberStyles.None,
                    System.Globalization.CultureInfo.InvariantCulture, out amount) ||
                amount <= 0)
            {
                throw new InvalidOperationException(
                    $"Posting amount basis '{line.AmountBasis}' is missing or is not a positive integer IRR amount.");
            }

            calculated.Add(new PostingCalculatedLine(line.Sequence, line.AccountCode, line.Side, amount));
        }

        return ValueTask.FromResult<IReadOnlyList<PostingCalculatedLine>>(
            Array.AsReadOnly(calculated.ToArray()));
    }

    private static bool EvaluateCondition(
        string conditionId,
        ValidatedPostingSourceEvent sourceEvent,
        int financialEventTaxMode,
        TaxMatrixSnapshot? taxMatrix)
    {
        if (string.Equals(conditionId, "ALWAYS", StringComparison.Ordinal))
            return true;

        var valueKey = conditionId switch
        {
            "IF_DISCOUNT_GRANTED" => "discount_granted",
            "IF_TAX_APPLICABLE" => "tax_applicable",
            "IF_EXTRA_CHARGE" => "extra_charge_applicable",
            _ => throw new InvalidOperationException(
                $"Posting condition identifier '{conditionId}' is not registered.")
        };

        if (!sourceEvent.Values.TryGetValue(valueKey, out var rawFlag) ||
            (rawFlag != "true" && rawFlag != "false"))
        {
            throw new InvalidOperationException(
                $"Posting condition '{conditionId}' requires an explicit canonical boolean '{valueKey}'.");
        }

        if (rawFlag == "false")
            return false;

        if (conditionId == "IF_TAX_APPLICABLE")
        {
            if (financialEventTaxMode == 0)
                throw new InvalidOperationException("FinancialEvent.TaxMode=0 forbids tax lines.");
            if (taxMatrix is null || !taxMatrix.IsVerifiedForDate(sourceEvent.EffectiveDate) ||
                !taxMatrix.MatchesScope(sourceEvent.Values))
                throw new InvalidOperationException("Tax applicability requires one verified, effective, scope-matched Tax Matrix entry.");
            return taxMatrix.TaxLineRequired;
        }

        return true;
    }

    private static long CalculateTaxAmount(
        ValidatedPostingSourceEvent sourceEvent,
        TaxMatrixSnapshot taxMatrix)
    {
        if (!taxMatrix.AllowsTaxLine(sourceEvent.EffectiveDate) ||
            !taxMatrix.MatchesScope(sourceEvent.Values) ||
            !System.Numerics.BigInteger.TryParse(taxMatrix.RateNumerator, out var rateNumerator) ||
            !System.Numerics.BigInteger.TryParse(taxMatrix.RateDenominator, out var rateDenominator))
            throw new InvalidOperationException("Tax amount calculation requires an approved, exact, taxable Tax Matrix entry.");

        var baseKey = taxMatrix.CalculationBase switch
        {
            "SOURCE_AMOUNT" => "amount_irr",
            "NET_AMOUNT" => "net_amount_irr",
            "GROSS_AMOUNT" => "gross_amount_irr",
            _ => throw new InvalidOperationException("The Tax Matrix calculation base is not registered.")
        };
        if (!sourceEvent.Values.TryGetValue(baseKey,out var rawBase) ||
            !System.Numerics.BigInteger.TryParse(rawBase,
                System.Globalization.NumberStyles.None,
                System.Globalization.CultureInfo.InvariantCulture,out var baseAmount) ||
            baseAmount <= 0)
            throw new InvalidOperationException("The source event is missing the exact positive integer-Rial Tax Matrix base.");

        var product = baseAmount * rateNumerator;
        var quotient = System.Numerics.BigInteger.DivRem(product,rateDenominator,out var remainder);
        var amount = taxMatrix.RoundingMode switch
        {
            "FLOOR" => quotient,
            "CEILING" => remainder.IsZero ? quotient : quotient + System.Numerics.BigInteger.One,
            "HALF_UP" => remainder * 2 >= rateDenominator ? quotient + System.Numerics.BigInteger.One : quotient,
            _ => throw new InvalidOperationException("The Tax Matrix rounding mode is not registered.")
        };
        if (amount < System.Numerics.BigInteger.Zero || amount > long.MaxValue)
            throw new InvalidOperationException("The calculated tax amount exceeds the supported integer-Rial range.");
        return (long)amount;
    }
}

public sealed record GenericPostingPersistenceRequest(
    PostingIdentity Identity,
    ValidatedPostingSourceEvent SourceEvent,
    PostingRuleDefinition AcceptedRule,
    IReadOnlyList<PostingCalculatedLine> Lines,
    TaxMatrixSnapshot? TaxMatrix,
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
    IPostingSourceModuleCatalog sourceModules,
    IPostingSourceEventValidatorRegistry sourceValidators,
    IPostingTaxMatrixCatalog taxMatrices,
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
        int? validatorVersion;
        try
        {
            validatorVersion = await sourceModules.FindActiveValidatorVersionAsync(
                envelope.SourceModule, envelope.SourceEventType, cancellationToken).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            throw;
        }
        catch
        {
            return GenericPostingResult.Failure(GenericPostingOutcome.Unavailable,
                "accounting_posting_source_module_registry_unavailable");
        }

        if (validatorVersion is null || validatorVersion.Value <= 0)
            return GenericPostingResult.Failure(GenericPostingOutcome.SourceEventRejected,
                "accounting_posting_source_module_not_registered");

        var validator = sourceValidators.Resolve(
            envelope.SourceModule, envelope.SourceEventType, validatorVersion.Value);
        if (validator is null)
            return GenericPostingResult.Failure(GenericPostingOutcome.SourceEventRejected,
                "accounting_posting_source_validator_not_registered");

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

        TaxMatrixSnapshot? taxMatrix;
        try
        {
            taxMatrix = await taxMatrices.FindForOrganizationAsync(
                validated, cancellationToken).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            throw;
        }
        catch
        {
            return GenericPostingResult.Failure(
                GenericPostingOutcome.Unavailable,
                "accounting_posting_tax_matrix_lookup_unavailable");
        }

        PostingPreflightResult preflightResult;
        try
        {
            preflightResult = await preflight.EvaluateAsync(
                new PostingPreflightRequest(
                    validated.FinancialEventId,
                    validated.EffectiveDate,
                    validated.RecognitionEvidencePresent,
                    taxMatrix,
                    validated.OrganizationId,
                    validated.FiscalPeriodId),
                cancellationToken).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            throw;
        }
        catch
        {
            return GenericPostingResult.Failure(
                GenericPostingOutcome.Unavailable,
                "accounting_posting_preflight_lookup_unavailable");
        }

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

        // Freeze the exact rule snapshot before crossing the next asynchronous boundary.
        // Deep-copy nested line evidence so neither the catalog nor a caller can mutate
        // rule semantics between preflight, amount calculation and persistence.
        var frozenRule = rule with
        {
            Lines = Array.AsReadOnly(rule.Lines.OrderBy(line => line.Sequence)
                .Select(line => line with
                {
                    Evidence = Array.AsReadOnly(
                        (line.Evidence ?? throw new InvalidOperationException(
                            "Accepted Posting Rule line evidence cannot be null.")).ToArray())
                }).ToArray()),
            AcceptanceEvidence = rule.AcceptanceEvidence is null
                ? null
                : Array.AsReadOnly(rule.AcceptanceEvidence.ToArray()),
            OpenIssueIds = Array.AsReadOnly(rule.OpenIssueIds.ToArray())
        };

        IReadOnlyList<PostingCalculatedLine> calculated;
        try
        {
            calculated = await amountCalculator.CalculateAsync(
                frozenRule, validated, taxMatrix, cancellationToken).ConfigureAwait(false);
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

        if (!AreCalculatedLinesValid(frozenRule, calculated))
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

        var request = new GenericPostingPersistenceRequest(
            identity,
            validated,
            frozenRule,
            Array.AsReadOnly(calculated.OrderBy(line => line.Sequence).ToArray()),
            taxMatrix,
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
