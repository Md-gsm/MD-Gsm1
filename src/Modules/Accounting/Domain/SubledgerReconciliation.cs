namespace MDGsm.Accounting.Domain;

public enum SubledgerContractStatus
{
    ReadyForReconciliation,
    DefinedBlocked,
    Unresolved,
    ControlOnly,
    ClassificationOnly,
    Inactive,
    DesignOnly,
    Draft,
    ScopeDeferred,
    Prohibited
}

public enum SubledgerReconciliationStatus
{
    Matched,
    Mismatch,
    Blocked
}

public sealed record SubledgerAccountContract(
    string AccountCode,
    int ContractVersion,
    string DataOwnerModule,
    SubledgerContractStatus Status,
    bool RuntimeReconciliationEnabled,
    string? GlControlAccountCode,
    IReadOnlyCollection<string> RequiredDimensions,
    bool PostingEligible = false);

public sealed record SubledgerBalanceSnapshot(
    string AccountCode,
    string OwnerModule,
    string SourceReference,
    int SourceVersion,
    DateOnly AsOfDate,
    string PayloadSha256,
    long DebitBalanceIrr,
    long CreditBalanceIrr,
    IReadOnlyDictionary<string, string> Dimensions);

public sealed record SubledgerReconciliationRequest(
    SubledgerAccountContract Contract,
    SubledgerBalanceSnapshot SubledgerSnapshot,
    SubledgerBalanceSnapshot GlSnapshot,
    bool HasUnresolvedReconcilingItems);

public sealed record SubledgerReconciliationResult(
    SubledgerReconciliationStatus Status,
    long DebitDifferenceIrr,
    long CreditDifferenceIrr,
    IReadOnlyCollection<string> BlockReasons)
{
    public bool IsMatched => Status == SubledgerReconciliationStatus.Matched;
}

public static class SubledgerReconciliationEngine
{
    public static SubledgerReconciliationResult Reconcile(SubledgerReconciliationRequest request)
    {
        ArgumentNullException.ThrowIfNull(request);

        var contract = request.Contract;
        var source = request.SubledgerSnapshot;
        var gl = request.GlSnapshot;
        var blockers = new List<string>();

        if (contract is null || source is null || gl is null)
            return Block("MISSING_RECONCILIATION_INPUT");

        if (string.IsNullOrWhiteSpace(contract.AccountCode) ||
            contract.AccountCode.Length is < 4 or > 6 ||
            contract.AccountCode.Any(c => !char.IsAsciiDigit(c)))
            blockers.Add("INVALID_ACCOUNT_CODE");

        if (contract.ContractVersion <= 0)
            blockers.Add("INVALID_CONTRACT_VERSION");

        if (contract.Status != SubledgerContractStatus.ReadyForReconciliation)
            blockers.Add("CONTRACT_NOT_READY");

        if (!contract.RuntimeReconciliationEnabled)
            blockers.Add("RUNTIME_RECONCILIATION_DISABLED");

        if (contract.PostingEligible)
            blockers.Add("RECONCILIATION_CANNOT_GRANT_POSTING");

        if (string.IsNullOrWhiteSpace(contract.DataOwnerModule) ||
            string.Equals(contract.DataOwnerModule, "UNRESOLVED", StringComparison.Ordinal))
            blockers.Add("DATA_OWNER_UNRESOLVED");

        if (string.IsNullOrWhiteSpace(contract.GlControlAccountCode))
            blockers.Add("GL_CONTROL_ACCOUNT_UNRESOLVED");

        if (!string.Equals(source.AccountCode, contract.AccountCode, StringComparison.Ordinal))
            blockers.Add("SUBLEDGER_ACCOUNT_SCOPE_MISMATCH");

        if (!string.Equals(source.OwnerModule, contract.DataOwnerModule, StringComparison.Ordinal))
            blockers.Add("SUBLEDGER_OWNER_MISMATCH");

        if (!string.Equals(gl.OwnerModule, "ACCOUNTING", StringComparison.Ordinal))
            blockers.Add("GL_OWNER_MISMATCH");

        if (!string.Equals(gl.AccountCode, contract.GlControlAccountCode, StringComparison.Ordinal))
            blockers.Add("GL_CONTROL_ACCOUNT_MISMATCH");

        if (!IsValidSnapshot(source))
            blockers.Add("SUBLEDGER_SNAPSHOT_INVALID");

        if (!IsValidSnapshot(gl))
            blockers.Add("GL_SNAPSHOT_INVALID");

        if (source.AsOfDate != gl.AsOfDate)
            blockers.Add("AS_OF_DATE_MISMATCH");

        if (request.HasUnresolvedReconcilingItems)
            blockers.Add("UNRESOLVED_RECONCILING_ITEMS");

        if (source.Dimensions is null || gl.Dimensions is null)
        {
            blockers.Add("DIMENSION_MAP_MISSING");
        }
        else
        {
            foreach (var dimension in contract.RequiredDimensions ?? Array.Empty<string>())
            {
                if (string.IsNullOrWhiteSpace(dimension) ||
                    !source.Dimensions.TryGetValue(dimension, out var sourceValue) ||
                    string.IsNullOrWhiteSpace(sourceValue) ||
                    !gl.Dimensions.TryGetValue(dimension, out var glValue) ||
                    string.IsNullOrWhiteSpace(glValue))
                {
                    blockers.Add($"MISSING_DIMENSION:{dimension}");
                    continue;
                }

                if (!string.Equals(sourceValue, glValue, StringComparison.Ordinal))
                    blockers.Add($"DIMENSION_MISMATCH:{dimension}");
            }
        }

        if (blockers.Count > 0)
            return new(SubledgerReconciliationStatus.Blocked, 0, 0, blockers);

        var debitDifference = checked(gl.DebitBalanceIrr - source.DebitBalanceIrr);
        var creditDifference = checked(gl.CreditBalanceIrr - source.CreditBalanceIrr);
        var status = debitDifference == 0 && creditDifference == 0
            ? SubledgerReconciliationStatus.Matched
            : SubledgerReconciliationStatus.Mismatch;

        return new(status, debitDifference, creditDifference, Array.Empty<string>());
    }

    private static bool IsValidSnapshot(SubledgerBalanceSnapshot snapshot) =>
        snapshot.SourceVersion > 0 &&
        !string.IsNullOrWhiteSpace(snapshot.SourceReference) &&
        IsSha256(snapshot.PayloadSha256) &&
        snapshot.DebitBalanceIrr >= 0 &&
        snapshot.CreditBalanceIrr >= 0 &&
        snapshot.Dimensions is not null;

    private static bool IsSha256(string? value) =>
        value is { Length: 64 } &&
        value.All(c => c is >= '0' and <= '9' or >= 'a' and <= 'f');

    private static SubledgerReconciliationResult Block(string reason) =>
        new(SubledgerReconciliationStatus.Blocked, 0, 0, [reason]);
}
