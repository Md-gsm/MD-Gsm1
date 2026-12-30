using System;
using System.Linq;
using MDGsm.Accounting.Domain;
using Xunit;

namespace MDGsm.Domain.Tests.Accounting;

public sealed class CoaStage1ConflictResolutionTests
{
    [Fact]
    public void Catalog_has_unique_ids_complete_evidence_and_no_execution_authority()
    {
        var entries = CoaStage1ConflictResolutionCatalog.All;

        Assert.NotEmpty(entries);
        Assert.Equal(entries.Count, entries.Select(item => item.ConflictId).Distinct(StringComparer.Ordinal).Count());

        foreach (var entry in entries)
        {
            Assert.False(string.IsNullOrWhiteSpace(entry.ConflictId));
            Assert.False(string.IsNullOrWhiteSpace(entry.Subject));
            Assert.NotEmpty(entry.AccountCodes);
            Assert.NotEmpty(entry.AcceptedResolution);
            Assert.NotEmpty(entry.RemainingBlockers);
            Assert.NotEmpty(entry.SourceReferences);
            Assert.All(entry.AccountCodes, code => Assert.Matches("^[0-9]{4,6}$", code));
            Assert.False(entry.PostingReleaseGranted);
            Assert.False(entry.AccountCreationGranted);
            Assert.False(entry.RuntimeActivationGranted);
        }
    }

    [Fact]
    public void Decision_reference_and_version_are_stable_and_date_is_explicit()
    {
        Assert.Equal("COA-STAGE1-CONFLICT-RESOLUTION-OWNER-001", CoaStage1ConflictResolutionCatalog.DecisionReference);
        Assert.Equal(1, CoaStage1ConflictResolutionCatalog.DecisionVersion);
        Assert.Equal(new DateOnly(2026, 12, 30), CoaStage1ConflictResolutionCatalog.DecisionDate);
    }

    [Fact]
    public void Supplier_advance_title_conflict_is_resolved_as_recoverable_purchase_tax_but_stays_blocked()
    {
        var entry = Assert.Single(
            CoaStage1ConflictResolutionCatalog.ForAccountCode("110701"),
            item => item.ConflictId == "COA-110701-TAX-ROLE");

        Assert.Equal(CoaConflictResolutionStatus.PolicyResolvedCanonicalBlocked, entry.Status);
        Assert.True(entry.AcceptedResolution.Contains("Recoverable Purchase Tax", StringComparison.Ordinal));
        Assert.Contains(entry.RemainingBlockers, blocker => blocker.Contains("TaxMode", StringComparison.Ordinal));
        Assert.False(entry.PostingReleaseGranted);
    }

    [Fact]
    public void Landed_cost_is_not_posted_to_6104_as_a_generic_expense_bucket()
    {
        var entry = CoaStage1ConflictResolutionCatalog.Find("COA-6104-LANDED-COST")!;
        Assert.NotNull(entry);

        Assert.Equal(CoaConflictResolutionStatus.DesignAcceptedBlocked, entry.Status);
        Assert.True(entry.AcceptedResolution.Contains("نیست", StringComparison.Ordinal));
        Assert.Contains(entry.RemainingBlockers, blocker => blocker.Contains("FE-15", StringComparison.Ordinal));
    }

    [Fact]
    public void Cheque_roles_follow_the_accepted_four_state_account_mapping()
    {
        var entry = CoaStage1ConflictResolutionCatalog.Find("COA-CHEQUE-LIFECYCLE")!;
        Assert.NotNull(entry);

        Assert.Equal(new[] { "110401", "110402", "110403", "110404" }, entry.AccountCodes);
        Assert.True(entry.AcceptedResolution.Contains("110401 چک دریافتی نزد صندوق", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("110402 چک واگذارشده به بانک", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("110403 چک در جریان وصول", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("110404 چک برگشتی در انتظار تعیین تکلیف", StringComparison.Ordinal));
        Assert.Contains(entry.RemainingBlockers, blocker => blocker.Contains("FE-14", StringComparison.Ordinal));
    }

    [Fact]
    public void Tax_control_roles_are_owner_resolved_while_tax_execution_remains_blocked()
    {
        var entry = CoaStage1ConflictResolutionCatalog.Find("COA-TAX-CONTROL-110701-1109-2109")!;
        Assert.NotNull(entry);

        Assert.Equal(CoaConflictResolutionStatus.PartiallyResolvedBlocked, entry.Status);
        Assert.True(entry.AcceptedResolution.Contains("1109 حساب کنترل/تجمیع مالیات خرید", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("110701 دارایی مالیات خرید قابل‌بازیافت", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("2109 کنترل مالیات فروش/پرداختنی خروجی", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("هر TaxLine با شناسه یکتا فقط یک‌بار", StringComparison.Ordinal));
        Assert.Contains("2109", entry.AccountCodes);

        Assert.DoesNotContain(entry.RemainingBlockers,
            blocker => blocker.Contains("حل مستند نقش 110701", StringComparison.Ordinal) ||
                       blocker.Contains("انتخاب دقیق GL کنترل ورودی", StringComparison.Ordinal));
        Assert.Contains(entry.RemainingBlockers,
            blocker => blocker.Contains("Tax Matrix نسخه‌دار/تاریخ‌دار", StringComparison.Ordinal));
        Assert.Contains(entry.RemainingBlockers,
            blocker => blocker.Contains("TaxLine identity", StringComparison.Ordinal));
        Assert.False(entry.PostingReleaseGranted);
        Assert.False(entry.RuntimeActivationGranted);
    }

    [Fact]
    public void Inventory_gl_subledger_tradein_asset_and_payable_are_separate()
    {
        var entry = CoaStage1ConflictResolutionCatalog.Find("COA-INVENTORY-TRADEIN-BOUNDARY")!;
        Assert.NotNull(entry);

        Assert.True(entry.AcceptedResolution.Contains("110801 تنها کنترل GL", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("2111 بدهی مستقل", StringComparison.Ordinal));
        Assert.Contains(entry.RemainingBlockers, blocker => blocker.Contains("TradeInId", StringComparison.Ordinal));
    }

    [Fact]
    public void Incoming_and_outgoing_unallocated_flows_cannot_be_netted()
    {
        var entry = CoaStage1ConflictResolutionCatalog.Find("COA-UNALLOCATED-IN-OUT-SEPARATION")!;
        Assert.NotNull(entry);

        Assert.Equal(new[] { "110703", "2107" }, entry.AccountCodes);
        Assert.True(entry.AcceptedResolution.Contains("تهاتر", StringComparison.Ordinal));
    }

    [Fact]
    public void Physical_cash_in_transit_is_not_a_psp_clearing_account()
    {
        var entry = CoaStage1ConflictResolutionCatalog.Find("COA-CASH-IN-TRANSIT-VS-PSP")!;
        Assert.NotNull(entry);

        Assert.Equal(new[] { "1110", "110302" }, entry.AccountCodes);
        Assert.True(entry.AcceptedResolution.Contains("سه‌طرفه", StringComparison.Ordinal));
    }

    [Fact]
    public void Service_grni_is_design_only_and_2110_is_not_its_replacement()
    {
        var entry = CoaStage1ConflictResolutionCatalog.Find("COA-SUPPLIER-PAYABLE-GRNI")!;
        Assert.NotNull(entry);

        Assert.Equal(CoaConflictResolutionStatus.PartiallyResolvedBlocked, entry.Status);
        Assert.True(entry.AcceptedResolution.Contains("2114", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("2110 جایگزین 2114", StringComparison.Ordinal));
    }

    [Fact]
    public void Refund_payable_and_unallocated_receipts_remain_distinct_and_2115_is_not_created()
    {
        var entry = CoaStage1ConflictResolutionCatalog.Find("COA-CUSTOMER-REFUND-2115")!;
        Assert.NotNull(entry);

        Assert.Equal(CoaConflictResolutionStatus.CandidateNotCreated, entry.Status);
        Assert.True(entry.AcceptedResolution.Contains("ایجاد نمی‌شود", StringComparison.Ordinal));
        Assert.False(entry.AccountCreationGranted);
    }

    [Fact]
    public void Equity_roles_and_opening_control_are_design_only_until_mapping_and_opening_proof()
    {
        var entry = CoaStage1ConflictResolutionCatalog.Find("COA-EQUITY-3101-3105-OPENING-3199")!;
        Assert.NotNull(entry);

        Assert.Equal(CoaConflictResolutionStatus.DesignAcceptedBlocked, entry.Status);
        Assert.Equal(new[] { "3101", "3102", "3103", "3104", "3105", "3199" }, entry.AccountCodes);
        Assert.True(entry.AcceptedResolution.Contains("3101 سرمایه مالک با Nature=Equity و NormalBalance=Credit", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("3102 حساب جاری مالک با تفکیک Party و NormalBalance=Either", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("3103 برداشت مالک/ContraEquity با NormalBalance=Debit", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("3104 نتیجه سال جاری با NormalBalance=Either", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("3105 تعدیلات سنواتی با NormalBalance=Either", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("DESIGN_ONLY", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("3199 فقط کنترل موقت افتتاحیه", StringComparison.Ordinal));
        Assert.Contains(entry.RemainingBlockers, blocker => blocker.Contains("FE-34", StringComparison.Ordinal));
    }

    [Fact]
    public void Contra_revenue_roles_do_not_promote_draft_accounts_or_create_reason_codes()
    {
        var entry = CoaStage1ConflictResolutionCatalog.Find("COA-CONTRA-REVENUE-4201-4203")!;
        Assert.NotNull(entry);

        Assert.Equal(CoaConflictResolutionStatus.DesignAcceptedBlocked, entry.Status);
        Assert.True(entry.AcceptedResolution.Contains("4201 برگشت فروش", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("4202 سایر کاهنده‌های درآمد", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("4203 تخفیف", StringComparison.Ordinal));
        Assert.Contains(entry.RemainingBlockers, blocker => blocker.Contains("ReasonCode", StringComparison.Ordinal));
    }

    [Fact]
    public void R1_restricted_codes_keep_no_posting_policy_under_active_lifecycle()
    {
        var wip = CoaStage1ConflictResolutionCatalog.Find("COA-110807-R1-NO-WIP")!;
        var historical = CoaStage1ConflictResolutionCatalog.Find("COA-6204-HISTORICAL")!;
        Assert.Equal(CoaConflictResolutionStatus.PolicyResolvedCanonicalBlocked, wip.Status);
        Assert.Equal(CoaConflictResolutionStatus.PolicyResolvedCanonicalBlocked, historical.Status);
        Assert.True(wip.AcceptedResolution.Contains("account_status=ACTIVE", StringComparison.Ordinal));
        Assert.True(wip.AcceptedResolution.Contains("محدودیت Canonical/No Posting", StringComparison.Ordinal));
        Assert.True(historical.AcceptedResolution.Contains("account_status=ACTIVE", StringComparison.Ordinal));
        Assert.True(historical.AcceptedResolution.Contains("عدم بازاستفاده", StringComparison.Ordinal));

        var rounding = CoaStage1ConflictResolutionCatalog.Find("COA-ROUNDING-4107-5106-6205")!;
        Assert.True(rounding.AcceptedResolution.Contains("6205", StringComparison.Ordinal));
        Assert.True(rounding.AcceptedResolution.Contains("account_status=ACTIVE", StringComparison.Ordinal));
        Assert.True(rounding.AcceptedResolution.Contains("حداکثر اختلاف مطلق 1 ریال", StringComparison.Ordinal));
    }

    [Fact]
    public void Unapproved_subaccounts_are_not_created_and_prohibited_identifier_stays_prohibited()
    {
        Assert.Equal(CoaConflictResolutionStatus.CandidateNotCreated,
            CoaStage1ConflictResolutionCatalog.Find("COA-CANDIDATE-110301-620202")!.Status);
        Assert.Equal(CoaConflictResolutionStatus.ProhibitedIdentifier,
            CoaStage1ConflictResolutionCatalog.Find("COA-110809-PROHIBITED")!.Status);
        Assert.False(CoaStage1ConflictResolutionCatalog.Find("COA-110809-PROHIBITED")!.AccountCreationGranted);
    }

    [Fact]
    public void Owner_restrictions_for_2102_and_2106_survive_active_lifecycle()
    {
        var entry = CoaStage1ConflictResolutionCatalog.Find("COA-CANONICAL-RESTRICTIONS-2102-2106")!;

        Assert.Equal(CoaConflictResolutionStatus.PolicyResolvedCanonicalBlocked, entry.Status);
        Assert.Equal(new[] { "2102", "2106", "2107" }, entry.AccountCodes);
        Assert.True(entry.AcceptedResolution.Contains("account_status=ACTIVE", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("محدودیت Canonical/No Posting", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("2106 «سایر بدهی‌های جاری»", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("دریافت ورودی تخصیص‌نیافته فقط 2107 است", StringComparison.Ordinal));
        Assert.DoesNotContain("2106", CoaStage1ConflictResolutionCatalog.AccountCreationBlockedCandidates);
    }

    [Fact]
    public void Header_legacy_title_findings_are_superseded_without_mutating_the_immutable_audit()
    {
        var entry = CoaStage1ConflictResolutionCatalog.Find("COA-LEGACY-HEADER-TITLE-FINDINGS")!;
        Assert.NotNull(entry);

        Assert.Equal(CoaConflictResolutionStatus.Superseded, entry.Status);
        Assert.True(entry.AcceptedResolution.Contains("Migration 0060", StringComparison.Ordinal));
        Assert.Contains(entry.RemainingBlockers, blocker => blocker.Contains("append-only", StringComparison.Ordinal));
    }

    [Fact]
    public void The_rejected_hundred_thousand_rial_rounding_threshold_is_not_reintroduced()
    {
        var entry = CoaStage1ConflictResolutionCatalog.Find("COA-ROUNDING-THRESHOLD-O09")!;
        Assert.NotNull(entry);

        Assert.Equal(CoaConflictResolutionStatus.ExplicitlyRejected, entry.Status);
        Assert.True(entry.AcceptedResolution.Contains("100,000", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("±1 ریال", StringComparison.Ordinal));
    }

    [Theory]
    [InlineData("2115")]
    [InlineData("110301")]
    [InlineData("620202")]
    public void Registry_validator_rejects_creation_of_unapproved_candidate_accounts(string accountCode)
    {
        var account = new AccountDefinition(
            Guid.NewGuid(),
            accountCode,
            "حساب نامزد آزمون",
            AccountNature.Asset,
            AccountNormalBalance.Debit,
            true,
            true,
            AccountStatus.Active,
            new DateOnly(2026, 1, 1),
            null,
            new System.Collections.Generic.HashSet<string>(StringComparer.Ordinal),
            new System.Collections.Generic.HashSet<string>(StringComparer.Ordinal),
            false);

        var issues = AccountRegistryValidator.Validate([account]);

        Assert.Contains(issues, issue =>
            issue.Code == AccountRegistryIssueCode.UnapprovedCandidateAccountCode &&
            issue.AccountCode == accountCode);
        Assert.True(CoaStage1ConflictResolutionCatalog.IsUnapprovedAccountCreationCandidate(accountCode));
    }

    [Theory]
    [InlineData("2107")]
    [InlineData("110701")]
    [InlineData("2111")]
    public void Existing_account_codes_in_related_conflicts_are_not_mistaken_for_unapproved_candidates(string accountCode)
    {
        Assert.False(CoaStage1ConflictResolutionCatalog.IsUnapprovedAccountCreationCandidate(accountCode));
    }

    [Fact]
    public void Account_lookup_returns_every_related_conflict_without_duplicating_catalog_entries()
    {
        var items = CoaStage1ConflictResolutionCatalog.ForAccountCode("110701");

        Assert.Contains(items, item => item.ConflictId == "COA-110701-TAX-ROLE");
        Assert.Contains(items, item => item.ConflictId == "COA-TAX-CONTROL-110701-1109-2109");
        Assert.Empty(CoaStage1ConflictResolutionCatalog.ForAccountCode("999999"));
        Assert.Empty(CoaStage1ConflictResolutionCatalog.ForAccountCode(" "));
    }
}
