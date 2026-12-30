using MDGsm.Accounting.Domain;
using Xunit;

namespace MDGsm.Domain.Tests.Accounting;

public sealed class PostingMatrixDesignTests
{
    [Fact]
    public void Matrix_contains_exact_39_events_and_all_31_explicit_field_dispositions()
    {
        var matrix = PostingMatrixDesignCatalog.Load();

        Assert.Equal(39, matrix.Events.Count);
        Assert.Equal(31, matrix.RequiredFields.Count);
        Assert.All(matrix.Events, item => Assert.Equal(31, item.Fields.Count));
        Assert.All(matrix.Events, item =>
            Assert.Equal(matrix.RequiredFields.OrderBy(x => x), item.Fields.Keys.OrderBy(x => x)));
    }

    [Fact]
    public void No_event_has_an_accepted_positive_posting_rule_or_executable_line()
    {
        var matrix = PostingMatrixDesignCatalog.Load();

        Assert.Equal(0, matrix.AcceptedPositivePostingRules);
        Assert.False(matrix.RuntimePostingEnabled);
        Assert.Equal("NOT_GRANTED", matrix.PostingRelease);
        Assert.All(matrix.Events, item =>
        {
            Assert.Equal("BLOCKED", item.PostingEligibility);
            Assert.Null(item.PostingRuleId);
            Assert.False(item.AcceptedPositivePostingRule);
            Assert.Equal(2, item.Lines.Count);
            Assert.Contains(item.Lines, line => line.Side == "DEBIT");
            Assert.Contains(item.Lines, line => line.Side == "CREDIT");
            Assert.All(item.Lines, line =>
            {
                Assert.Equal("BLOCKED", line.Status);
                Assert.Null(line.AccountCode);
                Assert.Empty(line.CandidateAccountCodes);
                Assert.NotEmpty(line.Blockers);
            });
        });
    }

    [Fact]
    public void Candidate_account_codes_are_not_assigned_to_debit_or_credit_sides()
    {
        var matrix = PostingMatrixDesignCatalog.Load();

        Assert.All(matrix.Events.SelectMany(x => x.AccountCandidates), item =>
        {
            Assert.Equal("UNASSIGNED", item.MappingSide);
            Assert.False(item.PostingEligible);
            Assert.DoesNotContain(item.AccountCode, new[] { "110809", "2115" });
        });
    }

    [Fact]
    public void R2_scope_is_exact_and_every_R2_event_has_no_R1_side_effect()
    {
        var matrix = PostingMatrixDesignCatalog.Load();
        var r2 = matrix.Events.Where(x => x.ScopeClassification == "R2").Select(x => x.EventCode)
            .OrderBy(x => x, StringComparer.Ordinal).ToArray();

        Assert.Equal(new[] { "FE-24", "FE-25", "FE-26", "FE-31", "FE-32", "FE-37" }, r2);
        Assert.All(matrix.Events.Where(x => x.ScopeClassification == "R2"), item =>
        {
            Assert.Equal("SCOPE_BLOCKED_R1", item.EventDisposition);
            Assert.Equal("DESIGN_COMPLETE_R2_DEFERRED", item.DesignStatus);
            Assert.Equal("R2_SCOPE_BLOCKED_NO_INVENTORY_EFFECT", item.Fields["InventoryEffect"].Value);
        });
    }

    [Fact]
    public void Sales_and_standard_repair_recognition_require_their_owner_accepted_business_preconditions()
    {
        var matrix = PostingMatrixDesignCatalog.Load();
        var sale = matrix.Events.Single(x => x.EventCode == "FE-01");
        var repair = matrix.Events.Single(x => x.EventCode == "FE-02");

        Assert.True(sale.Fields["RecognitionTime"].Value.Contains("transfer of control", StringComparison.OrdinalIgnoreCase));
        Assert.True(repair.Fields["RecognitionTime"].Value.Contains("handover", StringComparison.OrdinalIgnoreCase));
        Assert.Equal("BLOCKED", sale.Fields["RecognitionTime"].Status);
        Assert.Equal("BLOCKED", repair.Fields["RecognitionTime"].Status);
        Assert.Contains("OWN-FE-01-02-001", sale.DecisionRefs);
        Assert.Contains("OWN-FE-01-02-001", repair.DecisionRefs);
        Assert.Contains("SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2", sale.ProposalRefs);
        Assert.Contains("REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2", repair.ProposalRefs);
    }

    [Fact]
    public void TaxMode_zero_is_fail_closed_and_positive_tax_is_not_inferred()
    {
        var matrix = PostingMatrixDesignCatalog.Load();
        var taxEvent = matrix.Events.Single(x => x.EventCode == "FE-27");
        var taxMode = taxEvent.Fields["TaxMode"];

        Assert.True(taxMode.Value.Contains("TaxMode=0 forbids all tax lines", StringComparison.OrdinalIgnoreCase));
        Assert.True(taxMode.Value.Contains("approved versioned effective Tax Matrix", StringComparison.OrdinalIgnoreCase));
        Assert.Equal("PARTIAL", taxMode.Status);
        Assert.NotEmpty(taxMode.Blockers);
    }

    [Fact]
    public void Reversal_idempotency_and_atomicity_are_explicit_but_not_runtime_activated()
    {
        var matrix = PostingMatrixDesignCatalog.Load();

        Assert.All(matrix.Events, item =>
        {
            Assert.True(item.Fields["ReversalRule"].Value.Contains("new linked immutable event", StringComparison.OrdinalIgnoreCase));
            Assert.True(item.Fields["IdempotencyKey"].Value.Contains("idempotency key distinct from EventId", StringComparison.OrdinalIgnoreCase));
            Assert.True(item.Fields["RetryBehavior"].Value.Contains("At-least-once delivery", StringComparison.OrdinalIgnoreCase));
            Assert.True(item.Fields["AtomicityBoundary"].Value.Contains("one Accounting transaction", StringComparison.OrdinalIgnoreCase));
            Assert.Equal("PARTIAL", item.Fields["AtomicityBoundary"].Status);
        });
    }

    [Fact]
    public void Inventory_classification_and_sole_GL_control_remain_distinct()
    {
        var matrix = PostingMatrixDesignCatalog.Load();
        var inventory = matrix.Events.Single(x => x.EventCode == "FE-07");

        Assert.Contains(inventory.AccountCandidates, x => x.AccountCode == "110801" && x.Disposition == "CONTROL_ONLY");
        for (var code = 110802; code <= 110806; code++)
            Assert.Contains(inventory.AccountCandidates, x => x.AccountCode == code.ToString() && x.Disposition == "CLASSIFICATION_ONLY");
        Assert.All(inventory.AccountCandidates.Where(x => x.Disposition == "CLASSIFICATION_ONLY"),
            x => Assert.Equal("UNASSIGNED", x.MappingSide));
    }

    [Fact]
    public void Refund_and_unallocated_receipt_payment_separation_is_preserved()
    {
        var matrix = PostingMatrixDesignCatalog.Load();
        var refund = matrix.Events.Single(x => x.EventCode == "FE-12");
        var unallocated = matrix.Events.Single(x => x.EventCode == "FE-33");

        Assert.Contains(refund.AccountCandidates, x => x.AccountCode == "2107" && x.Disposition == "FORBIDDEN_FOR_ROLE");
        Assert.Contains(unallocated.AccountCandidates, x => x.AccountCode == "2107");
        Assert.Contains(unallocated.AccountCandidates, x => x.AccountCode == "110703");
    }

    [Fact]
    public void Opening_suspense_is_not_equity_and_unknown_events_fail_closed()
    {
        var matrix = PostingMatrixDesignCatalog.Load();
        foreach (var code in new[] { "FE-34", "FE-38" })
        {
            var item = matrix.Events.Single(x => x.EventCode == code);
            Assert.Contains(item.AccountCandidates, x => x.AccountCode == "3199" && x.Disposition == "TEMPORARY_CONTROL_ONLY");
        }

        var unknown = PostingMatrixDesignCatalog.Evaluate("FE-UNKNOWN");
        Assert.Equal("BLOCKED", unknown.Status);
        Assert.Null(unknown.Event);
        Assert.False(unknown.PostingAllowed);
        Assert.Contains("UNKNOWN_FINANCIAL_EVENT", unknown.BlockReasons);
    }

    [Fact]
    public void Technical_source_event_proposals_remain_proposal_only_evidence()
    {
        var matrix = PostingMatrixDesignCatalog.Load();
        var proposalRefs = matrix.SourceEvidence.Where(x => x.Kind == "SOURCE_PROPOSAL").ToArray();

        Assert.Equal(3, proposalRefs.Length);
        Assert.All(proposalRefs, item => Assert.Equal("PROPOSAL_ONLY", item.Status));
    }
    [Fact]
    public void Active_matrix_v2_reconciles_owner_decisions_without_mutating_the_migration_0047_source()
    {
        var matrix = PostingMatrixDesignCatalog.Load();

        Assert.Equal(2, matrix.Version);
        Assert.Contains(matrix.SourceEvidence,
            evidence => evidence.Reference == "COA-STAGE1-CONFLICT-RESOLUTION-OWNER-001" &&
                        evidence.Status == "OWNER_APPROVED_POLICY_ONLY");
        Assert.Contains(matrix.SourceEvidence,
            evidence => evidence.Reference == "COA-STAGE1-REMAINING-ACTIVATION-OWNER-001" &&
                        evidence.Status == "OWNER_APPROVED_POLICY_ONLY");
        Assert.Equal("NOT_GRANTED", matrix.PostingRelease);
        Assert.Equal(0, matrix.AcceptedPositivePostingRules);
        Assert.False(matrix.RuntimePostingEnabled);
    }

    [Fact]
    public void Contra_revenue_design_roles_are_accepted_but_draft_and_unmapped_for_posting()
    {
        var matrix = PostingMatrixDesignCatalog.Load();
        var fe13 = matrix.Events.Single(x => x.EventCode == "FE-13");

        Assert.Contains("4201=Sales Return", fe13.TriggerPolicy);
        Assert.Contains("4202=سایر کاهنده‌های درآمد", fe13.TriggerPolicy);
        Assert.Contains("4203=Sales Discount", fe13.TriggerPolicy);
        foreach (var code in new[] { "4201", "4202", "4203" })
        {
            var candidate = fe13.AccountCandidates.Single(x => x.AccountCode == code);
            Assert.Equal("DRAFT", candidate.Disposition);
            Assert.Equal("UNASSIGNED", candidate.MappingSide);
            Assert.False(candidate.PostingEligible);
        }
        Assert.Contains("COA-STAGE1-REMAINING-ACTIVATION-OWNER-001", fe13.DecisionRefs);
        Assert.Equal("BLOCKED", fe13.PostingEligibility);
    }

    [Fact]
    public void Migration_0051_active_lifecycle_is_never_described_as_inactive_in_posting_candidates()
    {
        var matrix = PostingMatrixDesignCatalog.Load();
        var candidates = matrix.Events.SelectMany(x => x.AccountCandidates).ToArray();

        Assert.DoesNotContain(candidates, x => x.Disposition is "INACTIVE" or "INACTIVE_R1");

        foreach (var (eventCode, accountCode) in new[]
        {
            ("FE-09", "110807"),
            ("FE-16", "620201"),
            ("FE-20", "2102"),
            ("FE-32", "110807")
        })
        {
            var candidate = matrix.Events.Single(x => x.EventCode == eventCode)
                .AccountCandidates.Single(x => x.AccountCode == accountCode);
            Assert.Equal("CANONICAL_BLOCKED", candidate.Disposition);
            Assert.Equal("UNASSIGNED", candidate.MappingSide);
            Assert.False(candidate.PostingEligible);
            Assert.Contains("account_status=ACTIVE", candidate.Rationale);
            Assert.Contains("No Posting", candidate.Rationale);
        }
    }

    [Fact]
    public void Equity_roles_are_design_accepted_but_fe38_mapping_remains_unassigned()
    {
        var matrix = PostingMatrixDesignCatalog.Load();
        var fe38 = matrix.Events.Single(x => x.EventCode == "FE-38");

        Assert.Contains("نقش طراحی و سمت عادی 3101 تا 3105 طبق تصمیم مالک پذیرفته شده", fe38.TriggerPolicy);
        Assert.Contains("3199 کنترل موقت افتتاحیه", fe38.TriggerPolicy);
        foreach (var code in new[] { "3101", "3102", "3103", "3104", "3105" })
        {
            var candidate = fe38.AccountCandidates.Single(x => x.AccountCode == code);
            Assert.Equal("UNRESOLVED", candidate.Disposition);
            Assert.Equal("UNASSIGNED", candidate.MappingSide);
            Assert.False(candidate.PostingEligible);
            Assert.Contains("Owner-approved role", candidate.Rationale);
        }
        Assert.Contains("COA-STAGE1-REMAINING-ACTIVATION-OWNER-001", fe38.DecisionRefs);
        Assert.Equal("BLOCKED", fe38.PostingEligibility);
    }

    [Fact]
    public void Input_tax_roles_are_distinct_and_tax_mode_zero_remains_fail_closed()
    {
        var matrix = PostingMatrixDesignCatalog.Load();
        var purchase = matrix.Events.Single(x => x.EventCode == "FE-27");
        var control = purchase.AccountCandidates.Single(x => x.AccountCode == "1109");
        var recoverable = purchase.AccountCandidates.Single(x => x.AccountCode == "110701");
        var output = purchase.AccountCandidates.Single(x => x.AccountCode == "2109");

        Assert.Equal("CONTROL_ONLY", control.Disposition);
        Assert.Equal("CONDITIONAL_ONLY", recoverable.Disposition);
        Assert.Equal("CONTROL_ONLY", output.Disposition);
        Assert.Contains("recoverable", recoverable.Rationale, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("output tax", output.Rationale, StringComparison.OrdinalIgnoreCase);
        Assert.All(new[] { control, recoverable, output }, candidate =>
        {
            Assert.Equal("UNASSIGNED", candidate.MappingSide);
            Assert.False(candidate.PostingEligible);
        });
        Assert.Equal("BLOCKED", purchase.PostingEligibility);
        Assert.Contains("COA-STAGE1-REMAINING-ACTIVATION-OWNER-001", purchase.DecisionRefs);
    }

}
