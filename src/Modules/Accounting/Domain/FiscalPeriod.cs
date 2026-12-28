namespace MDGsm.Accounting.Domain;

public enum FiscalPeriodStatus
{
    Open, Closed
}

public sealed record PeriodCloseEvidence(
    bool BankReconciled,
    bool CashReconciled,
    bool PartySubledgersReconciled,
    bool InventoryReconciled,
    bool TaxReconciled,
    bool SuspenseAccountsResolved,
    bool NoPendingJournals,
    bool NoPendingApprovalManualJournals)
{
    public bool IsComplete =>
        BankReconciled && CashReconciled && PartySubledgersReconciled &&
        InventoryReconciled && TaxReconciled && SuspenseAccountsResolved &&
        NoPendingJournals && NoPendingApprovalManualJournals;
}

public sealed record PeriodReopenAuthorization(
    string RequestedBy,
    string ApprovedBy,
    string Reason,
    string AuditIntentId);

public sealed record FiscalPeriod(
    Guid PeriodId,
    Guid OrganizationId,
    DateOnly StartsOn,
    DateOnly EndsOn,
    FiscalPeriodStatus Status,
    string? LastChangedBy = null,
    DateTimeOffset? LastChangedAtUtc = null,
    string? LastAuditEventId = null,
    long Version = 1,
    string? LastAuditIntentId = null)
{
    public bool AllowsPosting(DateOnly date) =>
        PeriodId != Guid.Empty && OrganizationId != Guid.Empty && StartsOn <= EndsOn &&
        Version > 0 && Status == FiscalPeriodStatus.Open && date >= StartsOn && date <= EndsOn;

    public FiscalPeriod Close(PeriodCloseEvidence evidence, string actorId, DateTimeOffset changedAtUtc, string auditIntentId)
    {
        ArgumentNullException.ThrowIfNull(evidence);
        ValidateAudit(actorId, changedAtUtc, auditIntentId);
        if (Version <= 0)
            throw new InvalidOperationException("Fiscal period version must be positive before closing.");
        if (Status != FiscalPeriodStatus.Open)
            throw new InvalidOperationException("Only an open fiscal period can be closed.");
        if (!evidence.IsComplete)
            throw new InvalidOperationException("Fiscal period close is blocked until every reconciliation and pending-document check is complete.");

        return this with
        {
            Status = FiscalPeriodStatus.Closed,
            LastChangedBy = actorId,
            LastChangedAtUtc = changedAtUtc,
            LastAuditEventId = null,
            Version = checked(Version + 1),
            LastAuditIntentId = auditIntentId
        };
    }

    public FiscalPeriod Reopen(PeriodReopenAuthorization authorization, DateTimeOffset changedAtUtc)
    {
        ArgumentNullException.ThrowIfNull(authorization);
        if (Status != FiscalPeriodStatus.Closed)
            throw new InvalidOperationException("Only a closed fiscal period can be reopened.");
        if (string.IsNullOrWhiteSpace(authorization.RequestedBy) ||
            string.IsNullOrWhiteSpace(authorization.ApprovedBy) ||
            string.Equals(authorization.RequestedBy, authorization.ApprovedBy, StringComparison.Ordinal) ||
            string.IsNullOrWhiteSpace(authorization.Reason) ||
            string.IsNullOrWhiteSpace(authorization.AuditIntentId))
            throw new InvalidOperationException("Reopening requires an AuditIntent, reason, requester and a distinct independent approver.");

        ValidateUtc(changedAtUtc);
        if (Version <= 0)
            throw new InvalidOperationException("Fiscal period version must be positive before reopening.");
        return this with
        {
            Status = FiscalPeriodStatus.Open,
            LastChangedBy = authorization.ApprovedBy,
            LastChangedAtUtc = changedAtUtc,
            LastAuditEventId = null,
            Version = checked(Version + 1),
            LastAuditIntentId = authorization.AuditIntentId
        };
    }

    private static void ValidateAudit(string actorId, DateTimeOffset changedAtUtc, string auditIntentId)
    {
        if (string.IsNullOrWhiteSpace(actorId) || string.IsNullOrWhiteSpace(auditIntentId))
            throw new ArgumentException("Actor and AuditIntent identifiers are required.");
        ValidateUtc(changedAtUtc);
    }

    private static void ValidateUtc(DateTimeOffset value)
    {
        if (value.Offset != TimeSpan.Zero)
            throw new ArgumentException("Accounting audit timestamps must be UTC.", nameof(value));
    }
}
