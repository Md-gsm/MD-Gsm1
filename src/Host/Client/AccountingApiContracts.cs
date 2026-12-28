using System.Text.Json;

namespace MDGsm.Host.Client;

/// <summary>
/// Versioned HTTP wire models for the Accounting API. These transport DTOs
/// intentionally do not reference the Accounting module assembly. CI compares
/// their serialized shape with server-owned contracts to prevent silent drift.
/// </summary>
public sealed record FiscalPeriodDto(Guid PeriodId, Guid OrganizationId, DateOnly StartsOn, DateOnly EndsOn,
    string Status, long Version, string? LastChangedBy, DateTimeOffset? LastChangedAtUtc,
    string? LastAuditEventId, string? LastAuditIntentId);

public sealed record ManualJournalLineInput(string AccountCode, long DebitIrr, long CreditIrr, JsonElement? Dimensions = null);

public sealed record ManualJournalCreateRequest(Guid CommandId, Guid JournalId, Guid OrganizationId,
    Guid FiscalPeriodId, DateOnly JournalDate, string JournalKind, Guid? ParentJournalId,
    string DocumentReference, string? Memo, string Reason);

public sealed record ManualJournalDraftUpdateRequest(Guid CommandId, long ExpectedVersion, DateOnly JournalDate,
    string DocumentReference, string? Memo, string Reason, IReadOnlyList<ManualJournalLineInput> Lines);

public sealed record ManualJournalFinalizeRequest(Guid CommandId, long ExpectedVersion, string Reason);
public sealed record ManualJournalCommandResponse(string Outcome, Guid JournalId, long Version, Guid ReceiptId);
public sealed record ManualJournalListItem(Guid JournalId, Guid FiscalPeriodId, DateOnly JournalDate,
    string JournalKind, string DocumentReference, string Status, long Version, DateTimeOffset CreatedAtUtc);
public sealed record ManualJournalReadResponse(JsonElement Document);
public sealed record ManualJournalAccountOption(Guid AccountId, string AccountCode, string TitleFa, string Nature,
    string NormalBalance, int AccountDefinitionVersion, int AuthorizationVersion);
public sealed record ManualAccountAuthorizationRequest(Guid CommandId, string AccountCode, int AccountDefinitionVersion,
    string Disposition, DateOnly EffectiveFrom, DateOnly? EffectiveTo, string DecisionRef, short DecisionVersion, string Rationale);
public sealed record ManualAccountAuthorizationResponse(string Outcome, string AccountCode,
    int AccountDefinitionVersion, int AuthorizationVersion, Guid AuditIntentId);
