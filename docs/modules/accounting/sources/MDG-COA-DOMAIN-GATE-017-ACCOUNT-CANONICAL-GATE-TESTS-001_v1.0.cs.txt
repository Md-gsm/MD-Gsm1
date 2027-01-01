using MDGsm.Accounting.Application;
using MDGsm.Accounting.Domain;
using Xunit;

namespace MDGsm.Domain.Tests.Accounting;

[Trait("TestType", "UnitFailClosed")]
public sealed class AccountCanonicalGateTests
{
    private static readonly DateOnly TestDate = new(2026, 11, 18);

    [Fact]
    [Trait("TestId", "MDG-COA-GATE-001")]
    public void Account_without_canonical_attribute_evidence_remains_unverified()
    {
        var account = CreateAccount("1101", Guid.CreateVersion7()) with { CanonicalAttributes = null };

        Assert.False(account.CanAutomatedPost("FE-03", TestDate, true));
        Assert.Contains(AccountRegistryValidator.Validate([account]), issue =>
            issue.Code == AccountRegistryIssueCode.IncompleteCanonicalAttributes);
    }

    [Fact]
    [Trait("TestId", "MDG-COA-GATE-002")]
    public void Duplicate_or_empty_account_ids_are_rejected_in_registry_snapshot()
    {
        var duplicateId = Guid.CreateVersion7();
        var issues = AccountRegistryValidator.Validate([
            CreateAccount("1101", duplicateId),
            CreateAccount("1102", duplicateId),
            CreateAccount("1103", Guid.Empty)
        ]);

        Assert.Contains(issues, issue => issue.Code == AccountRegistryIssueCode.DuplicateAccountId);
        Assert.Contains(issues, issue => issue.Code == AccountRegistryIssueCode.MissingAccountId);
    }

    [Fact]
    [Trait("TestId", "MDG-COA-GATE-003")]
    public void Parent_cycles_and_unapproved_parent_inference_are_rejected()
    {
        var firstId = Guid.CreateVersion7();
        var secondId = Guid.CreateVersion7();
        var cycle = AccountRegistryValidator.Validate([
            CreateAccount("7001", firstId, secondId),
            CreateAccount("7002", secondId, firstId)
        ]);
        Assert.Contains(cycle, issue => issue.Code == AccountRegistryIssueCode.ParentCycle);

        var parentId = Guid.CreateVersion7();
        var parent = CreateAccount("1103", parentId, postable: false, directPostingAllowed: false, level: 2);
        var childWithExplicitParent = CreateAccount("110302", Guid.CreateVersion7(), parentId, level: 3);
        Assert.DoesNotContain(AccountRegistryValidator.Validate([parent, childWithExplicitParent]),
            issue => issue.Code == AccountRegistryIssueCode.ExplicitParentRelationMismatch);

        var childWithoutParentEvidence = CreateAccount("110302", Guid.CreateVersion7(), level: 3);
        Assert.Contains(AccountRegistryValidator.Validate([parent, childWithoutParentEvidence]),
            issue => issue.Code == AccountRegistryIssueCode.ExplicitParentRelationMismatch);
    }

    [Fact]
    [Trait("TestId", "MDG-COA-GATE-004")]
    public void Unknown_nature_or_normal_balance_blocks_account_eligibility()
    {
        var account = CreateAccount("1101", Guid.CreateVersion7()) with
        {
            Nature = null,
            NormalBalance = null
        };

        Assert.False(account.CanAutomatedPost("FE-03", TestDate, true));
    }

    [Fact]
    [Trait("TestId", "MDG-COA-GATE-005")]
    public void Inactive_nonpostable_and_prohibited_accounts_are_blocked()
    {
        var inactive = CreateAccount("1101", Guid.CreateVersion7()) with { Status = AccountStatus.Inactive };
        var nonPostable = CreateAccount("1102", Guid.CreateVersion7()) with { Postable = false };
        var prohibited = CreateAccount("110809", Guid.CreateVersion7());

        Assert.False(inactive.CanAutomatedPost("FE-03", TestDate, true));
        Assert.False(nonPostable.CanAutomatedPost("FE-03", TestDate, true));
        Assert.False(prohibited.CanAutomatedPost("FE-03", TestDate, true));
        Assert.Contains(AccountRegistryValidator.Validate([prohibited]),
            issue => issue.Code == AccountRegistryIssueCode.ProhibitedAccountCode);
    }

    [Fact]
    [Trait("TestId", "MDG-COA-GATE-006")]
    public void Missing_subledger_type_is_not_treated_as_an_implicit_none()
    {
        var account = WithUnverifiedSubledgerType(
            CreateAccount("110802", Guid.CreateVersion7(), subledgerType: null,
                allowedEvents: new HashSet<string>(StringComparer.Ordinal) { "FE-07" }));

        Assert.False(account.CanAutomatedPost("FE-07", TestDate, true));
        Assert.Contains(AccountRegistryValidator.Validate([account]),
            issue => issue.Code == AccountRegistryIssueCode.IncompleteCanonicalAttributes);
    }

    [Fact]
    [Trait("TestId", "MDG-COA-GATE-007")]
    public void Missing_or_invalid_effective_start_date_blocks_account()
    {
        var missing = CreateAccount("1101", Guid.CreateVersion7(), missingEffectiveFrom: true);
        var expired = CreateAccount("1102", Guid.CreateVersion7(), effectiveFrom: new DateOnly(2026, 1, 1), effectiveTo: new DateOnly(2026, 1, 31));

        Assert.False(missing.CanAutomatedPost("FE-03", TestDate, true));
        Assert.False(expired.CanAutomatedPost("FE-03", TestDate, true));
    }

    [Fact]
    [Trait("TestId", "MDG-COA-GATE-008")]
    public void Account_2114_remains_blocked_until_canonical_attributes_and_FE20_are_complete()
    {
        var serviceAccount = CreateAccount("2114", Guid.CreateVersion7()) with { CanonicalAttributes = null };

        Assert.False(serviceAccount.CanAutomatedPost("FE-20", TestDate, true));
    }

    [Fact]
    [Trait("TestId", "MDG-COA-GATE-009")]
    [Trait("TestId", "MDG-FIN-COA-002")]
    [Trait("TestScope", "UnitSnapshotOnly")]
    public void Duplicate_account_codes_are_rejected_even_when_account_ids_differ()
    {
        var issues = AccountRegistryValidator.Validate([
            CreateAccount("4107", Guid.CreateVersion7()),
            CreateAccount("4107", Guid.CreateVersion7()),
            CreateAccount("5106", Guid.CreateVersion7())
        ]);

        Assert.Contains(issues, issue => issue.Code == AccountRegistryIssueCode.DuplicateAccountCode);
    }

    [Fact]
    [Trait("TestId", "MDG-COA-GATE-010")]
    public void Evidence_conflicting_with_owner_decision_reference_blocks_account()
    {
        var account = CreateAccount("2101", Guid.CreateVersion7());
        var conflicting = account with
        {
            CanonicalAttributes = account.CanonicalAttributes! with { DecisionReference = "UNAPPROVED-DECISION" }
        };

        Assert.False(conflicting.CanAutomatedPost("FE-06", TestDate, true));
    }

    [Fact]
    [Trait("TestId", "MDG-COA-GATE-011")]
    public void Unresolved_equity_accounts_3101_through_3105_remain_blocked()
    {
        foreach (var code in new[] { "3101", "3102", "3103", "3104", "3105" })
        {
            var account = CreateAccount(code, Guid.CreateVersion7()) with { NormalBalance = null };
            Assert.False(account.CanAutomatedPost("FE-34", TestDate, true));
        }
    }

    [Fact]
    [Trait("TestId", "MDG-COA-GATE-012")]
    public void Posting_rule_without_full_source_and_test_crosswalk_is_not_executable()
    {
        var rule = new PostingRuleDefinition(
            "FE-03", 1, PostingRuleStatus.Accepted, "1101", "4101",
            "SOURCE_AMOUNT", "SOURCE_DOCUMENT_FINALIZED", "test-source", "test-decision",
            new DateOnly(2026, 1, 1), null, true, true, false);

        Assert.False(rule.IsExecutableOn(TestDate));
    }

    [Fact]
    [Trait("TestId", "MDG-COA-GATE-013")]
    public void Discount_accounts_without_explicit_FE_eligibility_are_blocked()
    {
        foreach (var code in new[] { "4201", "4202", "4203" })
        {
            var account = CreateAccount(code, Guid.CreateVersion7(), allowedEvents: new HashSet<string>(StringComparer.Ordinal));
            Assert.False(account.CanAutomatedPost("FE-13", TestDate, true));
        }
    }

    [Fact]
    [Trait("TestId", "MDG-COA-GATE-014")]
    public void Trade_in_inventory_account_requires_ownership_and_recognition_evidence()
    {
        var account = CreateAccount("110803", Guid.CreateVersion7(), parentId: Guid.CreateVersion7(),
            allowedEvents: new HashSet<string>(StringComparer.Ordinal) { "FE-21" }, recognitionEvidenceRequired: true);

        Assert.False(account.CanAutomatedPost("FE-21", TestDate, false));
        Assert.True(account.CanAutomatedPost("FE-21", TestDate, true));
    }

    [Fact]
    [Trait("TestId", "MDG-COA-GATE-015")]
    public void Subledger_account_requires_explicit_subledger_contract_value()
    {
        var account = WithUnverifiedSubledgerType(
            CreateAccount("110802", Guid.CreateVersion7(), subledgerType: null,
                allowedEvents: new HashSet<string>(StringComparer.Ordinal) { "FE-07" }));

        Assert.False(account.CanAutomatedPost("FE-07", TestDate, true));
    }

    [Fact]
    [Trait("TestId", "MDG-COA-GATE-016")]
    public async Task PSP_or_cash_transfer_without_accepted_FE18_rule_is_blocked()
    {
        var service = new PostingPreflightService(
            new RuleCatalog(null),
            new AccountCatalog([]),
            new PeriodCatalog(new(Guid.CreateVersion7(), Guid.CreateVersion7(), new DateOnly(2026, 1, 1), new DateOnly(2026, 12, 31), FiscalPeriodStatus.Open)));

        var result = await service.EvaluateAsync(new("FE-18", TestDate, true, null));

        Assert.False(result.IsEligible);
        Assert.Contains(PostingBlockReason.PostingRuleNotFound, result.BlockReasons);
    }

    [Fact]
    [Trait("TestId", "MDG-COA-GATE-017")]
    public void Active_nonpostable_header_can_mark_nature_and_normal_balance_not_applicable()
    {
        var header = CreateAccount("1103", Guid.CreateVersion7(), nature: null, normalBalance: null,
            postable: false, directPostingAllowed: false) with { Status = AccountStatus.Active };
        var attributes = header.CanonicalAttributes!;
        var evidence = attributes.Evidence!.Select(item => item.Field == "AccountClass"
            ? item with { Value = "HEADER" }
            : item).ToArray();
        header = header with { CanonicalAttributes = attributes with { AccountClass = "HEADER", Evidence = evidence } };

        Assert.True(header.CanonicalAttributes!.IsCompleteFor(header));
        Assert.False(header.CanAutomatedPost("FE-03", TestDate, true));
        Assert.False(header.CanManualPost("FE-03", TestDate, true));
        Assert.DoesNotContain(AccountRegistryValidator.Validate([header]),
            issue => issue.Code == AccountRegistryIssueCode.IncompleteCanonicalAttributes);
    }

    [Fact]
    [Trait("TestId", "MDG-COA-GATE-018")]
    public void Postable_account_still_requires_verified_nature_and_normal_balance()
    {
        var missingNature = CreateAccount("1101", Guid.CreateVersion7(), nature: null, normalBalance: AccountNormalBalance.Debit);
        var missingNormalBalance = CreateAccount("1102", Guid.CreateVersion7(), nature: AccountNature.Asset, normalBalance: null);

        Assert.False(missingNature.CanonicalAttributes!.IsCompleteFor(missingNature));
        Assert.False(missingNormalBalance.CanonicalAttributes!.IsCompleteFor(missingNormalBalance));
        Assert.False(missingNature.CanAutomatedPost("FE-03", TestDate, true));
        Assert.False(missingNormalBalance.CanAutomatedPost("FE-03", TestDate, true));
    }

    [Fact]
    [Trait("TestId", "MDG-COA-GATE-019")]
    public void Control_account_can_be_system_posted_but_not_manually_posted()
    {
        var control = CreateAccount("110808", Guid.CreateVersion7(), parentId: Guid.CreateVersion7(),
            nature: AccountNature.Control, normalBalance: AccountNormalBalance.Either,
            postable: true, directPostingAllowed: false,
            allowedEvents: new HashSet<string>(StringComparer.Ordinal) { "FE-16" });

        Assert.True(control.CanAutomatedPost("FE-16", TestDate, true));
        Assert.False(control.CanManualPost("FE-16", TestDate, true));
    }


    [Fact]
    [Trait("TestId", "MDG-COA-GATE-020")]
    public void Unresolved_lifecycle_status_is_distinct_and_never_eligible_for_posting()
    {
        var account = CreateAccount("1101", Guid.CreateVersion7()) with
        {
            Status = AccountStatus.Unresolved
        };

        Assert.Equal(5, (int)AccountStatus.Unresolved);
        Assert.NotEqual(AccountStatus.Active, AccountStatus.Unresolved);
        Assert.False(account.CanAutomatedPost("FE-03", TestDate, true));
        Assert.False(account.CanManualPost("FE-03", TestDate, true));
    }


    [Fact]
    [Trait("TestId", "MDG-COA-GATE-021")]
    public void All_owner_confirmed_stage2_parent_relations_are_explicit_and_structural()
    {
        var relations = new (string Child, string Parent)[]
        {
            ("110302", "1103"),
            ("110401", "1104"), ("110402", "1104"), ("110403", "1104"), ("110404", "1104"),
            ("110601", "1106"), ("110602", "1106"),
            ("110701", "1107"), ("110702", "1107"), ("110703", "1107"),
            ("110801", "1108"), ("110802", "1108"), ("110803", "1108"), ("110804", "1108"),
            ("110805", "1108"), ("110806", "1108"), ("110807", "1108"), ("110808", "1108"),
            ("610801", "6108"), ("620201", "6202")
        };

        var parentIds = relations.Select(relation => relation.Parent).Distinct()
            .ToDictionary(code => code, _ => Guid.CreateVersion7(), StringComparer.Ordinal);
        var parents = parentIds.Select(pair =>
            CreateAccount(pair.Key, pair.Value, postable: false, directPostingAllowed: false, level: 2));
        var children = relations.Select(relation =>
            CreateAccount(relation.Child, Guid.CreateVersion7(), parentIds[relation.Parent], level: 3));

        var issues = AccountRegistryValidator.Validate(parents.Concat(children));

        Assert.DoesNotContain(issues, issue => issue.Code is
            AccountRegistryIssueCode.ExplicitParentRelationMismatch or
            AccountRegistryIssueCode.ParentLevelOrderMismatch or
            AccountRegistryIssueCode.ParentAccountGroupMismatch or
            AccountRegistryIssueCode.ParentMustBeNonPostable or
            AccountRegistryIssueCode.MissingParentAccount);
    }

    [Fact]
    [Trait("TestId", "MDG-COA-GATE-022")]
    public void Cross_group_parent_and_postable_parent_are_rejected()
    {
        var crossGroupParentId = Guid.CreateVersion7();
        var crossGroup = AccountRegistryValidator.Validate([
            CreateAccount("2101", crossGroupParentId, postable: false, directPostingAllowed: false, level: 2),
            CreateAccount("110401", Guid.CreateVersion7(), crossGroupParentId, level: 3)
        ]);
        Assert.Contains(crossGroup, issue => issue.Code == AccountRegistryIssueCode.ParentAccountGroupMismatch);
        Assert.Contains(crossGroup, issue => issue.Code == AccountRegistryIssueCode.ExplicitParentRelationMismatch);

        var structuralParentId = Guid.CreateVersion7();
        var postableParent = AccountRegistryValidator.Validate([
            CreateAccount("1104", structuralParentId, postable: true, directPostingAllowed: true, level: 2),
            CreateAccount("110401", Guid.CreateVersion7(), structuralParentId, level: 3)
        ]);
        Assert.Contains(postableParent, issue => issue.Code == AccountRegistryIssueCode.ParentMustBeNonPostable);
    }

    [Fact]
    [Trait("TestId", "MDG-COA-GATE-023")]
    public void Account_code_group_and_level_must_match_the_canonical_four_level_model()
    {
        var invalidGroup = AccountRegistryValidator.Validate([
            CreateAccount("7101", Guid.CreateVersion7(), level: 2)
        ]);
        Assert.Contains(invalidGroup, issue => issue.Code == AccountRegistryIssueCode.UnsupportedAccountGroup);

        var invalidLevel = AccountRegistryValidator.Validate([
            CreateAccount("1101", Guid.CreateVersion7(), level: 3)
        ]);
        Assert.Contains(invalidLevel, issue => issue.Code == AccountRegistryIssueCode.AccountLevelCodeMismatch);
    }


    [Fact]
    [Trait("TestId", "MDG-COA-GATE-024")]
    public void Automated_posting_requires_a_source_shaped_code_and_explicit_subsidiary_parent()
    {
        var orphanSubsidiary = CreateAccount("110803", Guid.CreateVersion7(),
            allowedEvents: new HashSet<string>(StringComparer.Ordinal) { "FE-21" },
            recognitionEvidenceRequired: true);
        var validSubsidiary = CreateAccount("110803", Guid.CreateVersion7(), parentId: Guid.CreateVersion7(),
            allowedEvents: new HashSet<string>(StringComparer.Ordinal) { "FE-21" },
            recognitionEvidenceRequired: true);
        var invalidGroup = CreateAccount("7101", Guid.CreateVersion7());

        Assert.False(orphanSubsidiary.CanAutomatedPost("FE-21", TestDate, true));
        Assert.True(validSubsidiary.CanAutomatedPost("FE-21", TestDate, true));
        Assert.False(invalidGroup.CanAutomatedPost("FE-03", TestDate, true));
    }

    [Fact]
    [Trait("TestId", "MDG-COA-GATE-025")]
    public void Unverified_stage_three_canonical_features_block_account_eligibility()
    {
        var account = CreateAccount("1101", Guid.CreateVersion7());
        var attributes = account.CanonicalAttributes!;
        var unverifiedEvidence = attributes.Evidence!
            .Select(item => item.Field is "TaxModeConstraint" or "RecognitionRule" or "Dimensions"
                ? item with { Disposition = EvidenceDisposition.Unverified, Value = null, Rationale = null }
                : item)
            .ToArray();

        var unverified = account with
        {
            CanonicalAttributes = attributes with { Evidence = unverifiedEvidence }
        };

        Assert.False(unverified.CanAutomatedPost("FE-03", TestDate, true));
        Assert.Contains(AccountRegistryValidator.Validate([unverified]),
            issue => issue.Code == AccountRegistryIssueCode.IncompleteCanonicalAttributes);
    }

    [Fact]
    [Trait("TestId", "MDG-COA-GATE-026")]
    public void Canonical_dimensions_must_be_named_unique_and_nonempty()
    {
        var account = CreateAccount("1101", Guid.CreateVersion7());
        var attributes = account.CanonicalAttributes!;
        var duplicateDimensions = attributes with { Dimensions = new[] { "PARTY", "PARTY" } };

        Assert.False(duplicateDimensions.IsCompleteFor(account));
    }

    private static AccountDefinition CreateAccount(
        string code,
        Guid id,
        Guid? parentId = null,
        AccountNature? nature = AccountNature.Asset,
        AccountNormalBalance? normalBalance = AccountNormalBalance.Debit,
        bool? postable = true,
        bool? directPostingAllowed = true,
        AccountStatus status = AccountStatus.Active,
        DateOnly? effectiveFrom = null,
        DateOnly? effectiveTo = null,
        string? subledgerType = "NONE",
        IReadOnlySet<string>? allowedEvents = null,
        bool recognitionEvidenceRequired = false,
        int level = 0,
        bool missingEffectiveFrom = false)
    {
        var allowed = allowedEvents ?? new HashSet<string>(StringComparer.Ordinal) { "FE-03" };
        var account = new AccountDefinition(
            id, code, "حساب آزمون", nature, normalBalance, postable, directPostingAllowed, status,
            missingEffectiveFrom ? null : effectiveFrom ?? new DateOnly(2026, 1, 1), effectiveTo,
            allowed,
            new HashSet<string>(StringComparer.Ordinal) { "FE-36" },
            recognitionEvidenceRequired);

        if (level == 0)
            level = code.Length == 4 ? 2 : 3;

        var attributes = new CanonicalAccountAttributes(
            "Test account", parentId, level, "ASSET", subledgerType, 0, "NONE",
            "SOURCE_DOCUMENT_FINALIZED", "NOT_REQUIRED", "NOT_REQUIRED", "TEST_MAPPING",
            "test-source", "test-decision", "test-cr", 1, "test-audit", null,
            "NONE", "SOURCE_DOCUMENT_FINALIZED", null);

        var evidence = CanonicalAccountAttributes.RequiredFields.Select(field =>
        {
            var value = attributes.GetExpectedValue(account, field);
            return value is null
                ? new FieldEvidence(field, EvidenceDisposition.NotApplicable, null, "test-source", "Explicitly not applicable in this controlled test fixture.")
                : new FieldEvidence(field, EvidenceDisposition.Verified, value, "test-source", null);
        }).ToArray();

        return account with { CanonicalAttributes = attributes with { Evidence = evidence } };
    }

    private static AccountDefinition WithUnverifiedSubledgerType(AccountDefinition account)
    {
        var attributes = account.CanonicalAttributes!;
        var evidence = attributes.Evidence!.Select(item =>
            item.Field == "SubledgerType"
                ? item with { Disposition = EvidenceDisposition.Unverified, Value = null, Rationale = null }
                : item).ToArray();
        return account with { CanonicalAttributes = attributes with { Evidence = evidence } };
    }

    private sealed class RuleCatalog(PostingRuleDefinition? rule) : IPostingRuleCatalog
    {
        public ValueTask<PostingRuleDefinition?> FindAsync(string financialEventId, DateOnly effectiveDate, CancellationToken cancellationToken) =>
            ValueTask.FromResult(rule);
    }

    private sealed class AccountCatalog(IReadOnlyList<AccountDefinition> items) : IAccountCatalog
    {
        public ValueTask<AccountDefinition?> FindByCodeAsync(string accountCode, CancellationToken cancellationToken) =>
            ValueTask.FromResult(items.SingleOrDefault(item => item.AccountCode == accountCode));
    }

    private sealed class PeriodCatalog(FiscalPeriod period) : IFiscalPeriodCatalog
    {
        public ValueTask<FiscalPeriod?> FindForDateAsync(DateOnly effectiveDate, CancellationToken cancellationToken) =>
            ValueTask.FromResult<FiscalPeriod?>(period);
    }
}
