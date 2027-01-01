using System.Numerics;
using MDGsm.Accounting.Application;
using MDGsm.Accounting.Domain;
using Xunit;

namespace MDGsm.Domain.Tests.Accounting;

[Trait("TestType", "UnitSubset")]
public sealed class GenericPostingWriterTests
{
    private static readonly DateOnly EffectiveDate = new(2026, 6, 15);
    [Fact]
    public async Task Active_source_module_without_installed_validator_is_rejected_before_rule_catalog_or_persistence()
    {
        var fixture = new Fixture();
        var writer = fixture.CreateWriter([]);

        var result = await writer.PostAsync(fixture.Envelope());

        Assert.Equal(GenericPostingOutcome.SourceEventRejected, result.Outcome);
        Assert.Equal("accounting_posting_source_validator_not_registered", result.ReasonCode);
        Assert.Equal(1, fixture.SourceModules.Calls);
        Assert.Equal(0, fixture.RuleCatalog.Calls);
        Assert.Equal(0, fixture.Persistence.Calls);
    }

    [Fact]
    public async Task Source_event_without_an_active_database_validator_is_rejected_before_domain_validation()
    {
        var fixture = new Fixture();
        fixture.SourceModules.ValidatorVersion = null;
        var writer = fixture.CreateWriter([new CopyingValidator("Sales")]);
        var result = await writer.PostAsync(fixture.Envelope());
        Assert.Equal(GenericPostingOutcome.SourceEventRejected, result.Outcome);
        Assert.Equal("accounting_posting_source_module_not_registered", result.ReasonCode);
        Assert.Equal(1, fixture.SourceModules.Calls);
        Assert.Equal(0, fixture.RuleCatalog.Calls);
        Assert.Equal(0, fixture.Persistence.Calls);
    }

    [Fact]
    public async Task Database_validator_version_must_match_an_exact_installed_validator()
    {
        var fixture = new Fixture();
        fixture.SourceModules.ValidatorVersion = 2;
        var writer = fixture.CreateWriter([new CopyingValidator("Sales", "TEST_SOURCE_EVENT", 1)]);
        var result = await writer.PostAsync(fixture.Envelope());
        Assert.Equal(GenericPostingOutcome.SourceEventRejected, result.Outcome);
        Assert.Equal("accounting_posting_source_validator_not_registered", result.ReasonCode);
        Assert.Equal(0, fixture.RuleCatalog.Calls);
        Assert.Equal(0, fixture.Persistence.Calls);
    }

    [Fact]
    public async Task Source_module_registry_outage_is_unavailable_and_never_falls_back_to_any_validator()
    {
        var fixture = new Fixture();
        fixture.SourceModules.ThrowOnFind = true;
        var writer = fixture.CreateWriter([new CopyingValidator("Sales")]);
        var result = await writer.PostAsync(fixture.Envelope());
        Assert.Equal(GenericPostingOutcome.Unavailable, result.Outcome);
        Assert.Equal("accounting_posting_source_module_registry_unavailable", result.ReasonCode);
        Assert.Equal(0, fixture.RuleCatalog.Calls);
        Assert.Equal(0, fixture.Persistence.Calls);
    }

    [Fact]
    public async Task Accepted_rule_snapshot_is_evaluated_once_and_passed_to_transactional_store()
    {
        var fixture = new Fixture();
        var validator = new CopyingValidator("Sales");
        var writer = fixture.CreateWriter([validator]);

        var result = await writer.PostAsync(fixture.Envelope());

        Assert.Equal(GenericPostingOutcome.Created, result.Outcome);
        Assert.True(result.Succeeded);
        Assert.Equal(1, fixture.RuleCatalog.Calls);
        Assert.Equal(1, fixture.TaxMatrices.Calls);
        Assert.Equal(1, fixture.Persistence.Calls);
        Assert.NotNull(fixture.Persistence.LastRequest);
        Assert.Equal(fixture.Rule.Version, fixture.Persistence.LastRequest!.AcceptedRule.Version);
        Assert.Equal(fixture.Rule.FinancialEventId, fixture.Persistence.LastRequest.AcceptedRule.FinancialEventId);
        Assert.Equal("100", fixture.Persistence.LastRequest.SourceEvent.Values["amount_irr"]);
        Assert.Equal(fixture.Rule.Lines.Count, fixture.Persistence.LastRequest.AcceptedRule.Lines.Count);
        Assert.All(fixture.Persistence.LastRequest.AcceptedRule.Lines,
            line => Assert.IsNotType<FieldEvidence[]>(line.Evidence));
        Assert.All(fixture.Persistence.LastRequest.Lines, line => Assert.True(line.AmountIrr > 0));
    }

    [Fact]
    public async Task Caller_owned_values_are_snapshotted_before_asynchronous_source_validation()
    {
        var fixture = new Fixture();
        var gate = new TaskCompletionSource<ValidatedPostingSourceEvent?>(
            TaskCreationOptions.RunContinuationsAsynchronously);
        var validator = new BlockingValidator("Sales", gate);
        var values = new Dictionary<string, string>(StringComparer.Ordinal)
        {
            ["amount_irr"] = "100"
        };
        var writer = fixture.CreateWriter([validator]);

        var posting = writer.PostAsync(fixture.Envelope(values));
        values["amount_irr"] = "999";
        gate.SetResult(validator.ToValidated());

        var result = await posting;

        Assert.Equal(GenericPostingOutcome.Created, result.Outcome);
        Assert.Equal("100", validator.ObservedEnvelope!.Values["amount_irr"]);
        Assert.Equal("100", fixture.Persistence.LastRequest!.SourceEvent.Values["amount_irr"]);
    }

    [Fact]
    public async Task Validator_cannot_replace_the_source_event_identity()
    {
        var fixture = new Fixture();
        var validator = new DelegateValidator("Sales", envelope =>
            Copy(envelope) with { SourceEventId = "different-event" });
        var writer = fixture.CreateWriter([validator]);

        var result = await writer.PostAsync(fixture.Envelope());

        Assert.Equal(GenericPostingOutcome.SourceEventRejected, result.Outcome);
        Assert.Equal(0, fixture.AmountCalculator.Calls);
        Assert.Equal(0, fixture.Persistence.Calls);
    }

    [Fact]
    public async Task Tax_matrix_is_loaded_from_the_server_catalog_and_event_tax_mode_zero_blocks_posting()
    {
        var fixture = new Fixture(rule: AcceptedRule("FE-03") with { CreatesTaxLine = true });
        fixture.TaxMatrices.Result = ValidTaxMatrix();
        var writer = fixture.CreateWriter([new CopyingValidator("Sales")]);

        var result = await writer.PostAsync(fixture.Envelope());

        Assert.Equal(GenericPostingOutcome.PostingBlocked, result.Outcome);
        Assert.Equal(1, fixture.TaxMatrices.Calls);
        Assert.Equal(1, fixture.RuleCatalog.Calls);
        Assert.Equal(0, fixture.AmountCalculator.Calls);
        Assert.Equal(0, fixture.Persistence.Calls);
    }

    [Fact]
    public async Task Unbalanced_calculated_lines_never_reach_the_persistence_boundary()
    {
        var fixture = new Fixture();
        fixture.AmountCalculator.Result =
        [
            new(1, "1101", PostingRuleLineSide.Debit, 100),
            new(2, "4101", PostingRuleLineSide.Credit, 99)
        ];
        var writer = fixture.CreateWriter([new CopyingValidator("Sales")]);

        var result = await writer.PostAsync(fixture.Envelope());

        Assert.Equal(GenericPostingOutcome.InvalidCalculatedLines, result.Outcome);
        Assert.Equal(0, fixture.Persistence.Calls);
    }

    [Fact]
    public async Task Persistence_exception_is_never_reported_as_a_success_or_a_proven_rollback()
    {
        var fixture = new Fixture();
        fixture.Persistence.ThrowOnPersist = true;
        var writer = fixture.CreateWriter([new CopyingValidator("Sales")]);

        var result = await writer.PostAsync(fixture.Envelope());

        Assert.Equal(GenericPostingOutcome.RecoveryRequired, result.Outcome);
        Assert.False(result.Succeeded);
        Assert.Equal("accounting_posting_persistence_outcome_requires_receipt_reconciliation", result.ReasonCode);
    }


    [Fact]
    public async Task Posting_is_blocked_when_validated_source_organization_does_not_own_the_open_period()
    {
        var fixture = new Fixture();
        var writer = fixture.CreateWriter([new CopyingValidator("Sales")]);
        var mismatchedOrganization = fixture.Envelope() with { OrganizationId = Guid.CreateVersion7() };

        var result = await writer.PostAsync(mismatchedOrganization);

        Assert.Equal(GenericPostingOutcome.PostingBlocked, result.Outcome);
        Assert.Equal("accounting_posting_preflight_blocked", result.ReasonCode);
        Assert.Equal(0, fixture.AmountCalculator.Calls);
        Assert.Equal(0, fixture.Persistence.Calls);
    }

    [Fact]
    public async Task Deterministic_calculator_uses_only_registered_integer_IRR_bases_and_conditions()
    {
        var fixture = new Fixture();
        var calculator = new DeterministicPostingAmountCalculator();
        var rule = fixture.Rule with
        {
            FinancialEventTaxMode = 1,
            Lines = Array.AsReadOnly(new[]
            {
                CreatePostingLine(1, "1101", PostingRuleLineSide.Debit, "ALWAYS", "SOURCE_AMOUNT"),
                CreatePostingLine(2, "4101", PostingRuleLineSide.Credit, "ALWAYS", "SOURCE_AMOUNT"),
                CreatePostingLine(3, "5301", PostingRuleLineSide.Debit, "IF_DISCOUNT_GRANTED", "DISCOUNT_AMOUNT"),
                CreatePostingLine(4, "5302", PostingRuleLineSide.Credit, "IF_DISCOUNT_GRANTED", "DISCOUNT_AMOUNT")
            })
        };
        var source = Copy(fixture.Envelope(new Dictionary<string, string>(StringComparer.Ordinal)
        {
            ["amount_irr"] = "100",
            ["discount_amount_irr"] = "20",
            ["discount_granted"] = "false"
        }));

        var lines = await calculator.CalculateAsync(rule, source, null, CancellationToken.None);

        Assert.Equal(2, lines.Count);
        Assert.Equal(new long[] { 100, 100 }, lines.Select(line => line.AmountIrr));
        Assert.DoesNotContain(lines, line => line.Sequence is 3 or 4);

        var grantedValues = source.Values.ToDictionary(
            pair => pair.Key, pair => pair.Value, StringComparer.Ordinal);
        grantedValues["discount_granted"] = "true";
        var grantedSource = source with { Values = grantedValues };
        var grantedLines = await calculator.CalculateAsync(rule, grantedSource, null, CancellationToken.None);
        Assert.Equal(4, grantedLines.Count);
        Assert.Equal(20, grantedLines.Single(line => line.Sequence == 3).AmountIrr);
        Assert.Equal(20, grantedLines.Single(line => line.Sequence == 4).AmountIrr);
    }

    [Fact]
    public async Task Deterministic_calculator_rejects_unknown_conditions_and_non_integer_or_negative_amounts()
    {
        var fixture = new Fixture();
        var calculator = new DeterministicPostingAmountCalculator();
        var unknownCondition = fixture.Rule with
        {
            Lines = Array.AsReadOnly(new[]
            {
                CreatePostingLine(1, "1101", PostingRuleLineSide.Debit, "EXECUTE_SQL", "SOURCE_AMOUNT"),
                CreatePostingLine(2, "4101", PostingRuleLineSide.Credit, "ALWAYS", "SOURCE_AMOUNT")
            })
        };
        var source = Copy(fixture.Envelope());

        await Assert.ThrowsAsync<InvalidOperationException>(async () =>
            await calculator.CalculateAsync(unknownCondition, source, null, CancellationToken.None));

        foreach (var invalidAmount in new[] { "-100", "+100", "100.00", "1,000", " 100 ", "0" })
        {
            var invalidSource = source with
            {
                Values = new Dictionary<string, string>(StringComparer.Ordinal)
                {
                    ["amount_irr"] = invalidAmount
                }
            };
            await Assert.ThrowsAsync<InvalidOperationException>(async () =>
                await calculator.CalculateAsync(fixture.Rule, invalidSource, null, CancellationToken.None));
        }

        var unknownBasis = fixture.Rule with
        {
            Lines = Array.AsReadOnly(new[]
            {
                CreatePostingLine(1, "1101", PostingRuleLineSide.Debit, "ALWAYS", "EXECUTE_SCRIPT"),
                CreatePostingLine(2, "4101", PostingRuleLineSide.Credit, "ALWAYS", "SOURCE_AMOUNT")
            })
        };
        await Assert.ThrowsAsync<InvalidOperationException>(async () =>
            await calculator.CalculateAsync(unknownBasis, source, null, CancellationToken.None));
    }

    [Fact]
    public async Task Deterministic_tax_amount_uses_the_exact_Tax_Matrix_rate_and_rounding_instead_of_source_tax_amount()
    {
        var fixture = new Fixture();
        var calculator = new DeterministicPostingAmountCalculator();
        var rule = fixture.Rule with
        {
            FinancialEventTaxMode = 1,
            Lines = Array.AsReadOnly(new[]
            {
                CreatePostingLine(1, "1101", PostingRuleLineSide.Debit, "ALWAYS", "SOURCE_AMOUNT"),
                CreatePostingLine(2, "4101", PostingRuleLineSide.Credit, "ALWAYS", "SOURCE_AMOUNT"),
                CreatePostingLine(3, "2201", PostingRuleLineSide.Credit, "IF_TAX_APPLICABLE", "TAX_AMOUNT")
            })
        };
        var values = new Dictionary<string, string>(StringComparer.Ordinal)
        {
            ["amount_irr"] = "100",
            ["net_amount_irr"] = "100",
            ["tax_amount_irr"] = "999",
            ["tax_item_service_classification"] = "GENERAL_GOODS",
            ["tax_taxpayer_status"] = "REGISTERED",
            ["tax_jurisdiction_code"] = "IR"
        };
        var source = Copy(fixture.Envelope(values));
        var policy = ValidTaxMatrix();

        var withoutPolicy = await Assert.ThrowsAsync<InvalidOperationException>(async () =>
            await calculator.CalculateAsync(rule, source, null, CancellationToken.None));
        Assert.Contains("Tax Matrix", withoutPolicy.Message, StringComparison.Ordinal);

        var lines = await calculator.CalculateAsync(rule, source, policy, CancellationToken.None);
        Assert.Equal(3, lines.Count);
        Assert.Equal(9, lines.Single(line => line.Sequence == 3).AmountIrr);
        Assert.NotEqual(999, lines.Single(line => line.Sequence == 3).AmountIrr);
    }

    [Fact]
    public async Task Preflight_catalog_failure_is_fail_closed_and_never_reaches_calculation_or_persistence()
    {
        var fixture = new Fixture();
        fixture.RuleCatalog.ThrowOnFind = true;
        var writer = fixture.CreateWriter([new CopyingValidator("Sales")]);

        var result = await writer.PostAsync(fixture.Envelope());

        Assert.Equal(GenericPostingOutcome.Unavailable, result.Outcome);
        Assert.Equal("accounting_posting_preflight_lookup_unavailable", result.ReasonCode);
        Assert.Equal(0, fixture.AmountCalculator.Calls);
        Assert.Equal(0, fixture.Persistence.Calls);
    }

    [Fact]
    public async Task Posting_is_blocked_when_validated_source_period_or_organization_does_not_match_the_open_period()
    {
        var fixture = new Fixture();
        var writer = fixture.CreateWriter([new CopyingValidator("Sales")]);
        var mismatchedPeriod = fixture.Envelope() with { FiscalPeriodId = Guid.CreateVersion7() };

        var result = await writer.PostAsync(mismatchedPeriod);

        Assert.Equal(GenericPostingOutcome.PostingBlocked, result.Outcome);
        Assert.Equal("accounting_posting_preflight_blocked", result.ReasonCode);
        Assert.Equal(0, fixture.AmountCalculator.Calls);
        Assert.Equal(0, fixture.Persistence.Calls);
    }

    [Fact]
    public void Validator_registry_routes_multiple_event_types_and_versions_without_ambiguity()
    {
        var saleV1 = new CopyingValidator("Sales", "SALE_FINALIZED", 1);
        var paymentV1 = new CopyingValidator("Sales", "PAYMENT_RECEIVED", 1);
        var saleV2 = new CopyingValidator("Sales", "SALE_FINALIZED", 2);
        var registry = new PostingSourceEventValidatorRegistry([saleV1, paymentV1, saleV2]);
        Assert.Same(saleV1, registry.Resolve("Sales", "SALE_FINALIZED", 1));
        Assert.Same(paymentV1, registry.Resolve("Sales", "PAYMENT_RECEIVED", 1));
        Assert.Same(saleV2, registry.Resolve("Sales", "SALE_FINALIZED", 2));
        Assert.Null(registry.Resolve("Sales", "SALE_FINALIZED", 3));
        Assert.Null(registry.Resolve("Inventory", "SALE_FINALIZED", 1));
        Assert.Null(registry.Resolve("Sales", "SALE_FINALIZED", 0));
    }

    [Fact]
    public void Validator_registry_rejects_duplicate_exact_module_event_version_ownership()
    {
        var first = new CopyingValidator("Sales", "SALE_FINALIZED", 1);
        var second = new CopyingValidator("Sales", "SALE_FINALIZED", 1);
        Assert.Throws<InvalidOperationException>(() =>
            new PostingSourceEventValidatorRegistry([first, second]));
    }

    private sealed class Fixture
    {
        public Fixture(PostingRuleDefinition? rule = null)
        {
            Rule = rule ?? AcceptedRule("FE-03");
            var period = new FiscalPeriod(
                FiscalPeriodId,
                OrganizationId,
                new DateOnly(2026, 1, 1),
                new DateOnly(2026, 12, 31),
                FiscalPeriodStatus.Open);
            var accounts = new AccountDefinition[]
            {
                EligibleAccount("1101", Guid.CreateVersion7(), "FE-03"),
                EligibleAccount("4101", Guid.CreateVersion7(), "FE-03", AccountNature.Revenue, AccountNormalBalance.Credit)
            };
            RuleCatalog = new RuleCatalog(Rule);
            var accountCatalog = new AccountCatalog(accounts);
            var periodCatalog = new PeriodCatalog(period);
            Preflight = new PostingPreflightService(RuleCatalog, accountCatalog, periodCatalog);
            AmountCalculator = new AmountCalculator();
            Persistence = new PersistenceStore();
            TaxMatrices = new TaxMatrixCatalog();
        }

        public Guid OrganizationId { get; } = Guid.CreateVersion7();
        public Guid FiscalPeriodId { get; } = Guid.CreateVersion7();
        public PostingRuleDefinition Rule { get; }
        public RuleCatalog RuleCatalog { get; }
        public PostingPreflightService Preflight { get; }
        public AmountCalculator AmountCalculator { get; }
        public PersistenceStore Persistence { get; }
        public TaxMatrixCatalog TaxMatrices { get; }
        public SourceModuleCatalog SourceModules { get; } = new();

        public GenericPostingWriter CreateWriter(IEnumerable<IPostingSourceEventValidator> validators) =>
            new(
                SourceModules,
                new PostingSourceEventValidatorRegistry(validators),
                TaxMatrices,
                Preflight,
                AmountCalculator,
                Persistence);

        public PostingSourceEventEnvelope Envelope(IReadOnlyDictionary<string, string>? values = null) =>
            new(
                "Sales",
                "sale-2026-001",
                "sale-finalized-001",
                "TEST_SOURCE_EVENT",
                Rule.FinancialEventId,
                "1",
                OrganizationId,
                FiscalPeriodId,
                EffectiveDate,
                true,
                new string('a', 64),
                "sales-document:1",
                "owner-user",
                "corr-001",
                values ?? new Dictionary<string, string>(StringComparer.Ordinal)
            {
                ["amount_irr"] = "100",
                ["net_amount_irr"] = "100",
                ["tax_item_service_classification"] = "GENERAL_GOODS",
                ["tax_taxpayer_status"] = "REGISTERED",
                ["tax_jurisdiction_code"] = "IR"
            });
    }

    private sealed class SourceModuleCatalog : IPostingSourceModuleCatalog
    {
        public int? ValidatorVersion { get; set; } = 1;
        public bool ThrowOnFind { get; set; }
        public int Calls { get; private set; }
        public ValueTask<int?> FindActiveValidatorVersionAsync(
            string sourceModule, string sourceEventType, CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            Calls++;
            if (ThrowOnFind) throw new InvalidOperationException("Simulated source registry outage.");
            if (!string.Equals(sourceModule, "Sales", StringComparison.Ordinal) ||
                !string.Equals(sourceEventType, "TEST_SOURCE_EVENT", StringComparison.Ordinal))
                return ValueTask.FromResult<int?>(null);
            return ValueTask.FromResult(ValidatorVersion);
        }
    }

    private sealed class RuleCatalog(PostingRuleDefinition rule) : IPostingRuleCatalog
    {
        public int Calls { get; private set; }
        public bool ThrowOnFind { get; set; }

        public ValueTask<PostingRuleDefinition?> FindAsync(
            string financialEventId,
            DateOnly effectiveDate,
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            Calls++;
            if (ThrowOnFind)
                throw new InvalidOperationException("Simulated catalog outage.");
            return ValueTask.FromResult<PostingRuleDefinition?>(rule);
        }
    }

    private sealed class AccountCatalog(IReadOnlyList<AccountDefinition> accounts) : IAccountCatalog
    {
        public ValueTask<AccountDefinition?> FindByCodeAsync(string accountCode, CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            return ValueTask.FromResult(accounts.SingleOrDefault(account => account.AccountCode == accountCode));
        }
    }

    private sealed class PeriodCatalog(FiscalPeriod period) : IFiscalPeriodCatalog
    {
        public ValueTask<FiscalPeriod?> FindForDateAsync(DateOnly effectiveDate, CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            return ValueTask.FromResult<FiscalPeriod?>(period);
        }
    }

    private sealed class TaxMatrixCatalog : IPostingTaxMatrixCatalog
    {
        public int Calls { get; private set; }
        public TaxMatrixSnapshot? Result { get; set; }

        public ValueTask<TaxMatrixSnapshot?> FindForOrganizationAsync(
            ValidatedPostingSourceEvent sourceEvent,
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            Calls++;
            return ValueTask.FromResult(Result);
        }
    }

    private sealed class AmountCalculator : IPostingAmountCalculator
    {
        public int Calls { get; private set; }
        public IReadOnlyList<PostingCalculatedLine> Result { get; set; } =
        [
            new(1, "1101", PostingRuleLineSide.Debit, 100),
            new(2, "4101", PostingRuleLineSide.Credit, 100)
        ];

        public ValueTask<IReadOnlyList<PostingCalculatedLine>> CalculateAsync(
            PostingRuleDefinition acceptedRule,
            ValidatedPostingSourceEvent sourceEvent,
            TaxMatrixSnapshot? taxMatrix,
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            Calls++;
            return ValueTask.FromResult(Result);
        }
    }

    private sealed class PersistenceStore : IGenericPostingPersistenceStore
    {
        public int Calls { get; private set; }
        public GenericPostingPersistenceRequest? LastRequest { get; private set; }
        public bool ThrowOnPersist { get; set; }

        public ValueTask<GenericPostingResult> PersistAsync(
            GenericPostingPersistenceRequest request,
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            Calls++;
            LastRequest = request;
            if (ThrowOnPersist)
                throw new InvalidOperationException("Simulated unknown transaction outcome.");

            return ValueTask.FromResult(GenericPostingResult.Success(
                GenericPostingOutcome.Created,
                Guid.CreateVersion7(),
                Guid.CreateVersion7()));
        }
    }

    private class CopyingValidator(
        string sourceModule, string sourceEventType = "TEST_SOURCE_EVENT", int validatorVersion = 1)
        : IPostingSourceEventValidator
    {
        public string SourceModule { get; } = sourceModule;
        public string SourceEventType { get; } = sourceEventType;
        public int ValidatorVersion { get; } = validatorVersion;

        public virtual ValueTask<ValidatedPostingSourceEvent?> ValidateAsync(
            PostingSourceEventEnvelope envelope,
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            return ValueTask.FromResult<ValidatedPostingSourceEvent?>(Copy(envelope));
        }
    }

    private sealed class BlockingValidator(
        string sourceModule,
        TaskCompletionSource<ValidatedPostingSourceEvent?> gate) : CopyingValidator(sourceModule)
    {
        public PostingSourceEventEnvelope? ObservedEnvelope { get; private set; }

        public override async ValueTask<ValidatedPostingSourceEvent?> ValidateAsync(
            PostingSourceEventEnvelope envelope,
            CancellationToken cancellationToken)
        {
            ObservedEnvelope = envelope;
            return await gate.Task.WaitAsync(cancellationToken);
        }

        public ValidatedPostingSourceEvent ToValidated() => Copy(ObservedEnvelope!);
    }

    private sealed class DelegateValidator(
        string sourceModule,
        Func<PostingSourceEventEnvelope, ValidatedPostingSourceEvent> validate,
        string sourceEventType = "TEST_SOURCE_EVENT", int validatorVersion = 1) : IPostingSourceEventValidator
    {
        public string SourceModule { get; } = sourceModule;
        public string SourceEventType { get; } = sourceEventType;
        public int ValidatorVersion { get; } = validatorVersion;

        public ValueTask<ValidatedPostingSourceEvent?> ValidateAsync(
            PostingSourceEventEnvelope envelope,
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            return ValueTask.FromResult<ValidatedPostingSourceEvent?>(validate(envelope));
        }
    }

    private static ValidatedPostingSourceEvent Copy(PostingSourceEventEnvelope envelope) =>
        new(
            envelope.SourceModule,
            envelope.SourceDocumentId,
            envelope.SourceEventId,
            envelope.SourceEventType,
            envelope.FinancialEventId,
            envelope.SourceVersion,
            envelope.OrganizationId,
            envelope.FiscalPeriodId,
            envelope.EffectiveDate,
            envelope.RecognitionEvidencePresent,
            envelope.PayloadSha256,
            envelope.EvidenceReference,
            envelope.ActorReference,
            envelope.AuditCorrelationReference,
            envelope.Values);

    private static TaxMatrixSnapshot ValidTaxMatrix() => new(
        1, "VAT-2026-v1", "tax-matrix-source",
        new DateOnly(2026, 1, 1), null, true,
        1, "GENERAL_GOODS", "REGISTERED", "IR", "TAXABLE",
        "9", "100", null, true, "NET_AMOUNT", "HALF_UP", true);

    private static PostingRuleLine CreatePostingLine(
        int sequence,
        string accountCode,
        PostingRuleLineSide side,
        string conditionId,
        string amountBasis)
    {
        var line = new PostingRuleLine(
            sequence, accountCode, side, conditionId, amountBasis,
            "NONE", "NOT_APPLICABLE", "NOT_APPLICABLE");
        var evidence = PostingRuleLine.RequiredEvidenceFields.Select(field =>
        {
            var value = field switch
            {
                "Sequence" => line.Sequence.ToString(System.Globalization.CultureInfo.InvariantCulture),
                "AccountCode" => line.AccountCode,
                "Side" => line.Side.ToString(),
                "ConditionId" => line.ConditionId,
                "AmountBasis" => line.AmountBasis,
                "SubledgerUpdates" => line.SubledgerUpdates,
                "PartyEffect" => line.PartyEffect,
                "InventoryEffect" => line.InventoryEffect,
                _ => throw new InvalidOperationException($"Unknown line evidence field {field}.")
            };
            return new FieldEvidence(field, EvidenceDisposition.Verified, value, "test-source", null);
        }).ToArray();
        return line with { Evidence = evidence };
    }

    private static AccountDefinition EligibleAccount(
        string code,
        Guid id,
        string eventId,
        AccountNature nature = AccountNature.Asset,
        AccountNormalBalance normalBalance = AccountNormalBalance.Debit)
    {
        var account = new AccountDefinition(
            id,
            code,
            "حساب آزمون",
            nature,
            normalBalance,
            true,
            true,
            AccountStatus.Active,
            new DateOnly(2026, 1, 1),
            null,
            new HashSet<string>(StringComparer.Ordinal) { eventId },
            new HashSet<string>(StringComparer.Ordinal),
            false);

        var attributes = new CanonicalAccountAttributes(
            "Test account", null, 2, nature.ToString(), "NONE",
            "SOURCE_DOCUMENT_FINALIZED", "NOT_REQUIRED", "NOT_REQUIRED", "TEST_MAPPING",
            "test-source", "test-decision", "test-cr", 1, "test-audit", null,
            "NONE", "SOURCE_DOCUMENT_FINALIZED", null);
        var evidence = CanonicalAccountAttributes.RequiredFields.Select(field =>
        {
            var value = attributes.GetExpectedValue(account, field);
            return value is null
                ? new FieldEvidence(field, EvidenceDisposition.NotApplicable, null, "test-source",
                    "Explicitly not applicable in this controlled test fixture.")
                : new FieldEvidence(field, EvidenceDisposition.Verified, value, "test-source", null);
        }).ToArray();
        return account with { CanonicalAttributes = attributes with { Evidence = evidence } };
    }

    private static PostingRuleDefinition AcceptedRule(string eventId) 
    {
        var rule = new PostingRuleDefinition(
            eventId, 1, PostingRuleStatus.Accepted, "1101", "4101",
            "SOURCE_AMOUNT", "SOURCE_DOCUMENT_FINALIZED", "test-source", "test-decision",
            new DateOnly(2026, 1, 1), null, true, true, false)
        {
            Lines =
            [
                CreatePostingLine(1, "1101", PostingRuleLineSide.Debit, "ALWAYS", "SOURCE_AMOUNT"),
                CreatePostingLine(2, "4101", PostingRuleLineSide.Credit, "ALWAYS", "SOURCE_AMOUNT")
            ],
            EventName = "Test financial event",
            SourceEvent = "TEST_SOURCE_EVENT",
            Trigger = "SOURCE_DOCUMENT_FINALIZED",
            Preconditions = "SOURCE_DOCUMENT_VALIDATED",
            SourceDocument = "TEST_SOURCE_DOCUMENT",
            DebitCondition = "DEBIT_ACCOUNT_ELIGIBLE",
            CreditCondition = "CREDIT_ACCOUNT_ELIGIBLE",
            CostBasis = "NOT_APPLICABLE",
            DesignStatus = "ACCEPTED",
            FinancialEventTaxModeBinding = "TaxMode=0 blocks Tax Lines; positive TaxMode requires approved Tax Matrix",
            SubledgerUpdates = "NONE",
            Dimensions = "SOURCE_DIMENSIONS",
            InventoryEffect = "NOT_APPLICABLE",
            PartyEffect = "NOT_APPLICABLE",
            PostingIdentityDefinition = "SourceModule|SourceDocumentId|SourceEventId|PostingPurpose|SourceVersion|AllocationId",
            IdempotencyKeyDefinition = "SHA256_CANONICAL_POSTING_IDENTITY",
            ReversalRule = "REVERSAL_DOCUMENT",
            PeriodRule = "OPEN_FISCAL_PERIOD",
            AtomicityBoundaryDefinition = "Journal, GL, Subledger, source state and audit writes in one database transaction",
            RetryBehavior = "IDEMPOTENT_RETRY",
            Authorization = "SERVER_SIDE_AUTHORIZATION",
            AuditEvents = "POSTING_CREATED|POSTING_FINALIZED",
            TestCaseIds = "TEST_GENERIC_POSTING_WRITER",
            EvidenceRequirements = "SOURCE_AND_DECISION_EVIDENCE",
            OpenIssueIds = Array.Empty<string>()
        };
        var evidence = PostingRuleDefinition.RequiredAcceptanceFields.Select(field =>
        {
            var value = rule.GetExpectedEvidenceValueForTesting(field) ?? $"TEST:{field}";
            return new FieldEvidence(field, EvidenceDisposition.Verified, value, "test-source", null);
        }).ToArray();
        return rule with { AcceptanceEvidence = evidence };
    }
}
