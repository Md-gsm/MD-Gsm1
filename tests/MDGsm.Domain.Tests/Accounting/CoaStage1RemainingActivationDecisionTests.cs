using System;
using System.Linq;
using MDGsm.Accounting.Domain;
using Xunit;

namespace MDGsm.Domain.Tests.Accounting;

public sealed class CoaStage1RemainingActivationDecisionTests
{
    [Fact]
    public void Supplemental_catalog_has_unique_ids_complete_evidence_and_no_execution_authority()
    {
        var entries = CoaStage1RemainingActivationDecisionCatalog.All;
        Assert.NotEmpty(entries);
        Assert.Equal(entries.Count,
            entries.Select(item => item.ConflictId).Distinct(StringComparer.Ordinal).Count());

        foreach (var entry in entries)
        {
            Assert.False(string.IsNullOrWhiteSpace(entry.ConflictId));
            Assert.False(string.IsNullOrWhiteSpace(entry.Subject));
            Assert.NotEmpty(entry.AccountCodes);
            Assert.NotEmpty(entry.AcceptedResolution);
            Assert.NotEmpty(entry.RemainingBlockers);
            Assert.NotEmpty(entry.SourceReferences);
            Assert.Contains(CoaStage1RemainingActivationDecisionCatalog.DecisionReference, entry.SourceReferences);
            Assert.All(entry.AccountCodes, code => Assert.Matches("^[0-9]{4,6}$", code));
            Assert.False(entry.PostingReleaseGranted);
            Assert.False(entry.AccountCreationGranted);
            Assert.False(entry.RuntimeActivationGranted);
        }
    }

    [Fact]
    public void Supplemental_decision_reference_and_version_are_stable()
    {
        Assert.Equal("COA-STAGE1-REMAINING-ACTIVATION-OWNER-001",
            CoaStage1RemainingActivationDecisionCatalog.DecisionReference);
        Assert.Equal(1, CoaStage1RemainingActivationDecisionCatalog.DecisionVersion);
        Assert.Equal(new DateOnly(2026, 12, 30),
            CoaStage1RemainingActivationDecisionCatalog.DecisionDate);
    }

    [Fact]
    public void Tax_mode_zero_remains_a_software_block_and_not_a_legal_tax_exemption()
    {
        var entry = CoaStage1RemainingActivationDecisionCatalog.Find("COA-REMAINING-TAXMODE-ZERO-LEGAL-GATE")!;
        Assert.Equal(CoaConflictResolutionStatus.PolicyResolvedCanonicalBlocked, entry.Status);
        Assert.True(entry.AcceptedResolution.Contains("نرخ قانونی صفر، معافیت یا اعلام عدم شمول نیست", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("هیچ TaxLine/TaxPosting", StringComparison.Ordinal));
    }

    [Fact]
    public void Effective_dates_are_account_specific_and_never_derived_from_migration_or_approval_time()
    {
        var entry = CoaStage1RemainingActivationDecisionCatalog.Find("COA-REMAINING-EFFECTIVE-DATE-POLICY")!;
        Assert.Equal(CoaConflictResolutionStatus.PartiallyResolvedBlocked, entry.Status);
        Assert.True(entry.AcceptedResolution.Contains("زمان migration", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("تاریخ واحد یا پیش‌فرض سراسری ساخته نمی‌شود", StringComparison.Ordinal));
        Assert.Contains(entry.RemainingBlockers, blocker => blocker.Contains("EffectiveFrom", StringComparison.Ordinal));
    }

    [Fact]
    public void Supplemental_equity_design_covers_3101_through_3105_without_releasing_posting()
    {
        var entry = CoaStage1RemainingActivationDecisionCatalog.Find("COA-REMAINING-EQUITY-3101-3105")!;
        Assert.Equal(CoaConflictResolutionStatus.DesignAcceptedBlocked, entry.Status);
        Assert.True(entry.AcceptedResolution.Contains("3101 سرمایه مالک", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("3102 جاری مالک", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("3103 برداشت مالک", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("3104 نتیجه سال جاری", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("3105 تعدیلات سنواتی", StringComparison.Ordinal));
        Assert.False(entry.PostingReleaseGranted);
    }

    [Fact]
    public void Contra_revenue_design_is_accepted_but_sales_pricing_owns_the_reason_code_registry()
    {
        var entry = CoaStage1RemainingActivationDecisionCatalog.Find("COA-REMAINING-REASONCODE-4201-4203")!;
        Assert.Equal(CoaConflictResolutionStatus.PartiallyResolvedBlocked, entry.Status);
        Assert.True(entry.AcceptedResolution.Contains("Nature=ContraRevenue و NormalBalance=Debit", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("مالک Sales/Pricing", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("OTHER", StringComparison.Ordinal));
        Assert.False(entry.PostingReleaseGranted);
    }

    [Fact]
    public void Service_grni_cannot_create_a_one_sided_journal_without_a_r1_counterpart()
    {
        var entry = CoaStage1RemainingActivationDecisionCatalog.Find("COA-REMAINING-SERVICE-GRNI-2114")!;
        Assert.Equal(CoaConflictResolutionStatus.DesignAcceptedBlocked, entry.Status);
        Assert.True(entry.AcceptedResolution.Contains("P-22", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("هیچ Journal یک‌طرفه‌ای مجاز نیست", StringComparison.Ordinal));
        Assert.Contains("110807", entry.AccountCodes);
        Assert.Contains("5103", entry.AccountCodes);
    }

    [Fact]
    public void Customer_refund_is_a_separate_liability_proposal_but_2115_is_not_created_or_reserved()
    {
        var entry = CoaStage1RemainingActivationDecisionCatalog.Find("COA-REMAINING-REFUND-2115")!;
        Assert.Equal(CoaConflictResolutionStatus.CandidateNotCreated, entry.Status);
        Assert.True(entry.AcceptedResolution.Contains("Nature=Liability و NormalBalance=Credit", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("این تصمیم اجازه ایجاد، رزرو یا استفاده از 2115 نیست", StringComparison.Ordinal));
        Assert.False(entry.AccountCreationGranted);
    }

    [Fact]
    public void Landed_cost_has_no_invented_materiality_threshold()
    {
        var entry = CoaStage1RemainingActivationDecisionCatalog.Find("COA-REMAINING-LANDED-COST-O39")!;
        Assert.Equal(CoaConflictResolutionStatus.PartiallyResolvedBlocked, entry.Status);
        Assert.True(entry.AcceptedResolution.Contains("هیچ حد اهمیت ریالی پذیرفته‌شده‌ای ندارد", StringComparison.Ordinal));
        Assert.Contains(entry.RemainingBlockers, blocker => blocker.Contains("O-39", StringComparison.Ordinal));
    }

    [Fact]
    public void Psp_debit_and_credit_balances_are_reported_separately_and_never_netted()
    {
        var entry = CoaStage1RemainingActivationDecisionCatalog.Find("COA-REMAINING-PSP-110302")!;
        Assert.Equal(CoaConflictResolutionStatus.PolicyResolvedCanonicalBlocked, entry.Status);
        Assert.True(entry.AcceptedResolution.Contains("دو سطر مستقل", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("خالص‌کردن آن‌ها", StringComparison.Ordinal));
        Assert.Contains("110302", entry.AccountCodes);
    }

    [Fact]
    public void Guarantee_cheque_code_7101_has_no_financial_effect_without_authoritative_contract()
    {
        var entry = CoaStage1RemainingActivationDecisionCatalog.Find("COA-REMAINING-P18-7101")!;
        Assert.Equal(CoaConflictResolutionStatus.CandidateNotCreated, entry.Status);
        Assert.True(entry.AcceptedResolution.Contains("هیچ اثر بر وجه نقد، دریافتنی، بدهی یا Credit Exposure", StringComparison.Ordinal));
        Assert.False(entry.AccountCreationGranted);
    }

    [Fact]
    public void Account_2110_is_not_a_substitute_for_goods_or_service_grni()
    {
        var entry = CoaStage1RemainingActivationDecisionCatalog.Find("COA-REMAINING-2110")!;
        Assert.Equal(CoaConflictResolutionStatus.PartiallyResolvedBlocked, entry.Status);
        Assert.True(entry.AcceptedResolution.Contains("جایگزین بدهی کالای GRNI در 2103", StringComparison.Ordinal));
        Assert.True(entry.AcceptedResolution.Contains("2114", StringComparison.Ordinal));
    }

    [Fact]
    public void Account_posting_release_requires_independent_canonical_source_and_event_gates()
    {
        var entry = CoaStage1RemainingActivationDecisionCatalog.Find("COA-REMAINING-POSTING-RELEASE-BOUNDARY")!;
        Assert.Equal(CoaConflictResolutionStatus.PolicyResolvedCanonicalBlocked, entry.Status);
        Assert.True(entry.AcceptedResolution.Contains("هر دو کانال BLOCKED", StringComparison.Ordinal));
        Assert.False(entry.PostingReleaseGranted);
        Assert.False(entry.RuntimeActivationGranted);
    }

    [Fact]
    public void Base_and_supplemental_decisions_are_visible_through_one_accounting_catalog()
    {
        var all = CoaStage1ConflictResolutionCatalog.All;
        Assert.Contains(all, item => item.ConflictId == "COA-REMAINING-REASONCODE-4201-4203");
        Assert.Contains(all, item => item.ConflictId == "COA-REMAINING-REFUND-2115");
        Assert.Contains(CoaStage1ConflictResolutionCatalog.ForAccountCode("2115"),
            item => item.ConflictId == "COA-REMAINING-REFUND-2115");
    }
}
