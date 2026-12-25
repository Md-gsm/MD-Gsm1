using MDGsm.Accounting.Domain;
using Xunit;

namespace MDGsm.Domain.Tests.Accounting;

public sealed class SubledgerReconciliationTests
{
    private static readonly DateOnly AsOf = new(2026, 12, 25);
    private const string Digest = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";

    [Fact]
    [Trait("TestId", "MDG-COA-GATE-006")]
    public void Reconciliation_matches_debit_and_credit_separately()
    {
        var request = Request(1000, 250, 1000, 250);
        var result = SubledgerReconciliationEngine.Reconcile(request);

        Assert.Equal(SubledgerReconciliationStatus.Matched, result.Status);
        Assert.True(result.IsMatched);
        Assert.Equal(0, result.DebitDifferenceIrr);
        Assert.Equal(0, result.CreditDifferenceIrr);
        Assert.Empty(result.BlockReasons);
    }

    [Fact]
    [Trait("TestId", "MDG-FIN-SUBLEDGER-001")]
    public void Equal_net_balances_with_opposite_debit_credit_placement_do_not_match()
    {
        var request = Request(1000, 250, 250, 1000);
        var result = SubledgerReconciliationEngine.Reconcile(request);

        Assert.Equal(SubledgerReconciliationStatus.Mismatch, result.Status);
        Assert.Equal(-750, result.DebitDifferenceIrr);
        Assert.Equal(750, result.CreditDifferenceIrr);
    }

    [Fact]
    public void Unresolved_reconciling_items_block_a_numerically_equal_snapshot()
    {
        var request = Request(1000, 250, 1000, 250) with { HasUnresolvedReconcilingItems = true };
        var result = SubledgerReconciliationEngine.Reconcile(request);

        Assert.Equal(SubledgerReconciliationStatus.Blocked, result.Status);
        Assert.Contains("UNRESOLVED_RECONCILING_ITEMS", result.BlockReasons);
    }

    [Theory]
    [InlineData(SubledgerContractStatus.DefinedBlocked)]
    [InlineData(SubledgerContractStatus.Unresolved)]
    [InlineData(SubledgerContractStatus.Inactive)]
    [InlineData(SubledgerContractStatus.DesignOnly)]
    [InlineData(SubledgerContractStatus.Draft)]
    [InlineData(SubledgerContractStatus.ScopeDeferred)]
    [InlineData(SubledgerContractStatus.ClassificationOnly)]
    [InlineData(SubledgerContractStatus.ControlOnly)]
    [InlineData(SubledgerContractStatus.Prohibited)]
    public void Non_ready_contracts_never_report_a_reconciliation_match(SubledgerContractStatus status)
    {
        var request = Request(1000, 250, 1000, 250) with
        {
            Contract = ReadyContract() with { Status = status }
        };
        var result = SubledgerReconciliationEngine.Reconcile(request);

        Assert.Equal(SubledgerReconciliationStatus.Blocked, result.Status);
        Assert.Contains("CONTRACT_NOT_READY", result.BlockReasons);
    }

    [Fact]
    public void Runtime_reconciliation_disabled_blocks_even_when_snapshots_match()
    {
        var request = Request(1000, 250, 1000, 250) with
        {
            Contract = ReadyContract() with { RuntimeReconciliationEnabled = false }
        };
        var result = SubledgerReconciliationEngine.Reconcile(request);

        Assert.Equal(SubledgerReconciliationStatus.Blocked, result.Status);
        Assert.Contains("RUNTIME_RECONCILIATION_DISABLED", result.BlockReasons);
    }

    [Fact]
    public void Posting_eligibility_cannot_be_enabled_by_reconciliation()
    {
        var request = Request(1000, 250, 1000, 250) with
        {
            Contract = ReadyContract() with { PostingEligible = true }
        };
        var result = SubledgerReconciliationEngine.Reconcile(request);

        Assert.Equal(SubledgerReconciliationStatus.Blocked, result.Status);
        Assert.Contains("RECONCILIATION_CANNOT_GRANT_POSTING", result.BlockReasons);
    }

    [Theory]
    [InlineData("TREASURY", "ACCOUNTING", "SUBLEDGER_OWNER_MISMATCH")]
    [InlineData("FINANCE_ARAP", "FINANCE_ARAP", "GL_OWNER_MISMATCH")]
    public void Owner_boundary_is_enforced(string sourceOwner, string glOwner, string expectedBlocker)
    {
        var request = Request(1000, 250, 1000, 250) with
        {
            SubledgerSnapshot = SourceSnapshot(1000, 250, sourceOwner),
            GlSnapshot = GlSnapshot(1000, 250, glOwner)
        };
        var result = SubledgerReconciliationEngine.Reconcile(request);

        Assert.Equal(SubledgerReconciliationStatus.Blocked, result.Status);
        Assert.Contains(expectedBlocker, result.BlockReasons);
    }

    [Fact]
    public void Required_dimensions_must_exist_and_match_on_both_sides()
    {
        var missing = Request(1000, 250, 1000, 250) with
        {
            SubledgerSnapshot = SourceSnapshot(1000, 250, "FINANCE_ARAP", new Dictionary<string, string>())
        };
        var missingResult = SubledgerReconciliationEngine.Reconcile(missing);
        Assert.Equal(SubledgerReconciliationStatus.Blocked, missingResult.Status);
        Assert.Contains("MISSING_DIMENSION:PartyId", missingResult.BlockReasons);

        var mismatch = Request(1000, 250, 1000, 250) with
        {
            GlSnapshot = GlSnapshot(1000, 250, "ACCOUNTING",
                new Dictionary<string, string> { ["PartyId"] = "party-b", ["InvoiceId"] = "invoice-1" })
        };
        var mismatchResult = SubledgerReconciliationEngine.Reconcile(mismatch);
        Assert.Equal(SubledgerReconciliationStatus.Blocked, mismatchResult.Status);
        Assert.Contains("DIMENSION_MISMATCH:PartyId", mismatchResult.BlockReasons);
    }

    [Fact]
    public void Null_dimension_maps_are_blocked_without_throwing()
    {
        var request = Request(1000, 250, 1000, 250) with
        {
            SubledgerSnapshot = SourceSnapshot(1000, 250) with { Dimensions = null! }
        };

        var result = SubledgerReconciliationEngine.Reconcile(request);

        Assert.Equal(SubledgerReconciliationStatus.Blocked, result.Status);
        Assert.Contains("SUBLEDGER_SNAPSHOT_INVALID", result.BlockReasons);
        Assert.Contains("DIMENSION_MAP_MISSING", result.BlockReasons);
    }

    [Fact]
    public void Snapshot_date_scope_and_digest_must_be_valid()
    {
        var wrongDate = Request(1000, 250, 1000, 250) with
        {
            GlSnapshot = GlSnapshot(1000, 250) with { AsOfDate = AsOf.AddDays(1) }
        };
        Assert.Contains("AS_OF_DATE_MISMATCH",
            SubledgerReconciliationEngine.Reconcile(wrongDate).BlockReasons);

        var invalidDigest = Request(1000, 250, 1000, 250) with
        {
            SubledgerSnapshot = SourceSnapshot(1000, 250) with { PayloadSha256 = "not-a-digest" }
        };
        Assert.Contains("SUBLEDGER_SNAPSHOT_INVALID",
            SubledgerReconciliationEngine.Reconcile(invalidDigest).BlockReasons);

        var wrongControl = Request(1000, 250, 1000, 250) with
        {
            GlSnapshot = GlSnapshot(1000, 250) with { AccountCode = "1102" }
        };
        Assert.Contains("GL_CONTROL_ACCOUNT_MISMATCH",
            SubledgerReconciliationEngine.Reconcile(wrongControl).BlockReasons);
    }

    [Fact]
    public void Inventory_classification_account_cannot_reconcile_independently_to_the_full_GL_control()
    {
        var contract = ReadyContract() with
        {
            AccountCode = "110802",
            GlControlAccountCode = "110801",
            DataOwnerModule = "INVENTORY",
            Status = SubledgerContractStatus.ClassificationOnly,
            RequiredDimensions = ["VariantId", "WarehouseId"]
        };
        var source = new SubledgerBalanceSnapshot("110802", "INVENTORY", "inventory.classification", 1,
            AsOf, Digest, 1000, 0,
            new Dictionary<string, string> { ["VariantId"] = "variant-1", ["WarehouseId"] = "warehouse-1" });
        var gl = new SubledgerBalanceSnapshot("110801", "ACCOUNTING", "accounting.gl", 1,
            AsOf, Digest, 1000, 0,
            new Dictionary<string, string> { ["VariantId"] = "variant-1", ["WarehouseId"] = "warehouse-1" });

        var result = SubledgerReconciliationEngine.Reconcile(
            new SubledgerReconciliationRequest(contract, source, gl, false));

        Assert.Equal(SubledgerReconciliationStatus.Blocked, result.Status);
        Assert.Contains("CONTRACT_NOT_READY", result.BlockReasons);
    }

    [Fact]
    public void Inventory_control_reconciles_only_the_aggregate_inventory_subledger_to_110801()
    {
        var contract = ReadyContract() with
        {
            AccountCode = "110801",
            GlControlAccountCode = "110801",
            DataOwnerModule = "INVENTORY",
            RequiredDimensions = ["BusinessEntityId", "AsOfWatermark"]
        };
        var dimensions = new Dictionary<string, string>
        {
            ["BusinessEntityId"] = "business-1",
            ["AsOfWatermark"] = "scope-42"
        };
        var source = new SubledgerBalanceSnapshot("110801", "INVENTORY", "inventory.aggregate", 1,
            AsOf, Digest, 1000, 0, dimensions);
        var gl = new SubledgerBalanceSnapshot("110801", "ACCOUNTING", "accounting.gl", 1,
            AsOf, Digest, 1000, 0, dimensions);

        var result = SubledgerReconciliationEngine.Reconcile(
            new SubledgerReconciliationRequest(contract, source, gl, false));

        Assert.Equal(SubledgerReconciliationStatus.Matched, result.Status);
    }

    [Fact]
    public void Psp_three_way_contract_cannot_be_reported_matched_by_two_way_engine()
    {
        var contract = ReadyContract() with
        {
            AccountCode = "110302",
            DataOwnerModule = "TREASURY",
            Status = SubledgerContractStatus.DefinedBlocked,
            RuntimeReconciliationEnabled = false,
            RequiredDimensions = ["PSPProviderId", "SettlementId", "TransferId"]
        };
        var request = Request(1000, 0, 1000, 0) with { Contract = contract };
        var result = SubledgerReconciliationEngine.Reconcile(request);

        Assert.Equal(SubledgerReconciliationStatus.Blocked, result.Status);
        Assert.Contains("CONTRACT_NOT_READY", result.BlockReasons);
        Assert.Contains("RUNTIME_RECONCILIATION_DISABLED", result.BlockReasons);
    }

    [Fact]
    public void Negative_balances_and_invalid_contract_scope_are_blocked()
    {
        var negative = Request(-1, 0, -1, 0);
        Assert.Contains("SUBLEDGER_SNAPSHOT_INVALID",
            SubledgerReconciliationEngine.Reconcile(negative).BlockReasons);

        var invalidAccount = Request(0, 0, 0, 0) with
        {
            Contract = ReadyContract() with
            {
                AccountCode = "110",
                GlControlAccountCode = "110"
            },
            SubledgerSnapshot = SourceSnapshot(0, 0) with { AccountCode = "110" },
            GlSnapshot = GlSnapshot(0, 0) with { AccountCode = "110" }
        };
        Assert.Contains("INVALID_ACCOUNT_CODE",
            SubledgerReconciliationEngine.Reconcile(invalidAccount).BlockReasons);
    }

    private static SubledgerReconciliationRequest Request(
        long sourceDebit, long sourceCredit, long glDebit, long glCredit) =>
        new(ReadyContract(),
            SourceSnapshot(sourceDebit, sourceCredit),
            GlSnapshot(glDebit, glCredit),
            false);

    private static SubledgerAccountContract ReadyContract() =>
        new("1105", 1, "FINANCE_ARAP", SubledgerContractStatus.ReadyForReconciliation,
            true, "1105", ["PartyId", "InvoiceId"], false);

    private static SubledgerBalanceSnapshot SourceSnapshot(
        long debit, long credit, string owner = "FINANCE_ARAP",
        IReadOnlyDictionary<string, string>? dimensions = null) =>
        new("1105", owner, "finance.ar.subledger.snapshot", 1, AsOf, Digest, debit, credit,
            dimensions ?? new Dictionary<string, string> { ["PartyId"] = "party-a", ["InvoiceId"] = "invoice-1" });

    private static SubledgerBalanceSnapshot GlSnapshot(
        long debit, long credit, string owner = "ACCOUNTING",
        IReadOnlyDictionary<string, string>? dimensions = null) =>
        new("1105", owner, "accounting.gl.snapshot", 1, AsOf, Digest, debit, credit,
            dimensions ?? new Dictionary<string, string> { ["PartyId"] = "party-a", ["InvoiceId"] = "invoice-1" });
}
