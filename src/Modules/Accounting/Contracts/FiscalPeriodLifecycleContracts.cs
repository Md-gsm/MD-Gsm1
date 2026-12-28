namespace MDGsm.Accounting.Contracts;

public sealed record FiscalPeriodDto(
    Guid PeriodId,
    Guid OrganizationId,
    DateOnly StartsOn,
    DateOnly EndsOn,
    string Status,
    long Version,
    string? LastChangedBy,
    DateTimeOffset? LastChangedAtUtc,
    string? LastAuditEventId,
    string? LastAuditIntentId);

public sealed record FiscalPeriodTransitionDto(
    Guid TransitionId,
    Guid PeriodId,
    string EventType,
    string? FromStatus,
    string ToStatus,
    long AggregateVersion,
    string RequestedBy,
    string? ApprovedBy,
    string Reason,
    DateTimeOffset OccurredAtUtc,
    bool? BankReconciled,
    bool? CashReconciled,
    bool? PartySubledgersReconciled,
    bool? InventoryReconciled,
    bool? TaxReconciled,
    bool? SuspenseAccountsResolved,
    bool? NoPendingJournals,
    bool? NoPendingApprovalManualJournals,
    Guid AuditIntentId);

public sealed record FiscalPeriodReopenRequestDto(
    Guid RequestId,
    Guid PeriodId,
    long ExpectedPeriodVersion,
    Guid RequestedByAccountId,
    string Reason,
    DateTimeOffset CreatedAtUtc,
    string? Decision,
    Guid? DecidedByAccountId,
    DateTimeOffset? DecidedAtUtc);

public sealed record FiscalPeriodCommandResult(
    string Outcome,
    Guid PeriodId,
    Guid? OrganizationId,
    Guid? RequestId,
    string? Status,
    long Version);
