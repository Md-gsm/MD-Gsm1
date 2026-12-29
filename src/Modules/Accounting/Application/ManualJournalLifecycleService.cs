using System.Data.Common;
using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using MDGsm.Accounting.Contracts;

namespace MDGsm.Accounting.Application;

public sealed record ManualJournalActor(Guid AccountId, Guid SessionId, long CredentialVersion);

public sealed record ManualJournalCreateCommand(
    Guid CommandId,
    Guid JournalId,
    Guid OrganizationId,
    Guid FiscalPeriodId,
    DateOnly JournalDate,
    string JournalKind,
    Guid? ParentJournalId,
    string DocumentReference,
    string? Memo,
    string Reason);

public sealed record ManualJournalLineCommand(
    string AccountCode,
    long DebitIrr,
    long CreditIrr,
    string? DimensionsJson);

public sealed record ManualJournalDraftUpdateCommand(
    Guid CommandId,
    Guid JournalId,
    long ExpectedVersion,
    DateOnly JournalDate,
    string DocumentReference,
    string? Memo,
    string Reason,
    IReadOnlyList<ManualJournalLineInput> Lines);

public sealed record ManualJournalFinalizeCommand(
    Guid CommandId,
    Guid JournalId,
    long ExpectedVersion,
    string Reason);

public sealed record ManualAccountAuthorizationCommand(
    Guid CommandId,
    string AccountCode,
    int AccountDefinitionVersion,
    string Disposition,
    DateOnly EffectiveFrom,
    DateOnly? EffectiveTo,
    string DecisionRef,
    short DecisionVersion,
    string Rationale);

public sealed record ManualJournalCreatePersistenceRequest(
    Guid CommandId,
    Guid JournalId,
    string IdempotencyKey,
    string RequestSha256,
    Guid OrganizationId,
    Guid FiscalPeriodId,
    DateOnly JournalDate,
    string JournalKind,
    Guid? ParentJournalId,
    string DocumentReference,
    string? Memo,
    string Reason);

public sealed record ManualJournalDraftUpdatePersistenceRequest(
    Guid CommandId,
    string IdempotencyKey,
    string RequestSha256,
    Guid JournalId,
    long ExpectedVersion,
    DateOnly JournalDate,
    string DocumentReference,
    string? Memo,
    string Reason,
    IReadOnlyList<ManualJournalLineCommand> Lines);

public sealed record ManualJournalFinalizePersistenceRequest(
    Guid CommandId,
    string IdempotencyKey,
    string RequestSha256,
    Guid JournalId,
    long ExpectedVersion,
    string Reason);

public sealed record ManualAccountAuthorizationPersistenceRequest(
    Guid CommandId,
    string IdempotencyKey,
    string RequestSha256,
    string AccountCode,
    int AccountDefinitionVersion,
    string Disposition,
    DateOnly EffectiveFrom,
    DateOnly? EffectiveTo,
    string DecisionRef,
    short DecisionVersion,
    string Rationale);

public interface IManualJournalPersistenceStore
{
    Task<ManualJournalCommandResponse> CreateAsync(
        DbConnection connection, DbTransaction transaction, ManualJournalActor actor,
        ManualJournalCreatePersistenceRequest request, CancellationToken cancellationToken);

    Task<ManualJournalCommandResponse> UpdateDraftAsync(
        DbConnection connection, DbTransaction transaction, ManualJournalActor actor,
        ManualJournalDraftUpdatePersistenceRequest request, CancellationToken cancellationToken);

    Task<ManualJournalCommandResponse> FinalizeAsync(
        DbConnection connection, DbTransaction transaction, ManualJournalActor actor,
        ManualJournalFinalizePersistenceRequest request, CancellationToken cancellationToken);

    Task<ManualJournalReadResponse?> ReadAsync(
        DbConnection connection, DbTransaction transaction, ManualJournalActor actor,
        Guid journalId, CancellationToken cancellationToken);

    Task<IReadOnlyList<ManualJournalListItem>> ListAsync(
        DbConnection connection, DbTransaction transaction, ManualJournalActor actor,
        Guid? fiscalPeriodId, string? status, int limit, DateTimeOffset? beforeCreatedAtUtc,
        CancellationToken cancellationToken);

    Task<ManualAccountAuthorizationResponse> RecordAccountAuthorizationAsync(
        DbConnection connection, DbTransaction transaction, ManualJournalActor actor,
        ManualAccountAuthorizationPersistenceRequest request, CancellationToken cancellationToken);

    Task<IReadOnlyList<ManualJournalAccountOption>> ListAuthorizedAccountsAsync(
        DbConnection connection, DbTransaction transaction, ManualJournalActor actor,
        DateOnly effectiveDate, CancellationToken cancellationToken);
}

public interface IManualJournalLifecycleService
{
    Task<ManualJournalCommandResponse> CreateAsync(
        DbConnection connection, DbTransaction transaction, ManualJournalActor actor,
        ManualJournalCreateCommand command, CancellationToken cancellationToken);

    Task<ManualJournalCommandResponse> UpdateDraftAsync(
        DbConnection connection, DbTransaction transaction, ManualJournalActor actor,
        ManualJournalDraftUpdateCommand command, CancellationToken cancellationToken);

    Task<ManualJournalCommandResponse> FinalizeAsync(
        DbConnection connection, DbTransaction transaction, ManualJournalActor actor,
        ManualJournalFinalizeCommand command, CancellationToken cancellationToken);

    Task<ManualJournalReadResponse?> ReadAsync(
        DbConnection connection, DbTransaction transaction, ManualJournalActor actor,
        Guid journalId, CancellationToken cancellationToken);

    Task<IReadOnlyList<ManualJournalListItem>> ListAsync(
        DbConnection connection, DbTransaction transaction, ManualJournalActor actor,
        Guid? fiscalPeriodId, string? status, int limit, DateTimeOffset? beforeCreatedAtUtc,
        CancellationToken cancellationToken);

    Task<ManualAccountAuthorizationResponse> RecordAccountAuthorizationAsync(
        DbConnection connection, DbTransaction transaction, ManualJournalActor actor,
        ManualAccountAuthorizationCommand command, CancellationToken cancellationToken);

    Task<IReadOnlyList<ManualJournalAccountOption>> ListAuthorizedAccountsAsync(
        DbConnection connection, DbTransaction transaction, ManualJournalActor actor,
        DateOnly effectiveDate, CancellationToken cancellationToken);
}

/// <summary>
/// Validates command shape and computes stable, versioned payload/idempotency digests.
/// Database constraints and SECURITY DEFINER routines remain authoritative.
/// </summary>
public sealed class ManualJournalLifecycleService(IManualJournalPersistenceStore store)
    : IManualJournalLifecycleService
{
    private static readonly JsonSerializerOptions HashJsonOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase
    };

    public Task<ManualJournalCommandResponse> CreateAsync(
        DbConnection connection, DbTransaction transaction, ManualJournalActor actor,
        ManualJournalCreateCommand command, CancellationToken cancellationToken)
    {
        ValidateActor(actor);
        ArgumentNullException.ThrowIfNull(command);
        RequireGuid(command.CommandId, nameof(command.CommandId));
        RequireGuid(command.JournalId, nameof(command.JournalId));
        RequireGuid(command.OrganizationId, nameof(command.OrganizationId));
        RequireGuid(command.FiscalPeriodId, nameof(command.FiscalPeriodId));
        if (command.JournalKind is not ("MANUAL_JOURNAL" or "CORRECTION" or "REVERSAL"))
            throw new ArgumentException("Manual Journal kind is invalid.", nameof(command.JournalKind));
        if (command.JournalKind == "MANUAL_JOURNAL" && command.ParentJournalId is not null)
            throw new ArgumentException("A base Manual Journal cannot have a parent.", nameof(command.ParentJournalId));
        if (command.JournalKind is "CORRECTION" or "REVERSAL")
        {
            if (command.ParentJournalId is null || command.ParentJournalId == Guid.Empty ||
                command.ParentJournalId == command.JournalId)
                throw new ArgumentException("A correction/reversal requires a distinct parent Journal.", nameof(command.ParentJournalId));
        }
        ValidateReference(command.DocumentReference, 1, 120, nameof(command.DocumentReference));
        ValidateOptionalText(command.Memo, 4000, nameof(command.Memo));
        ValidateReason(command.Reason);
        var persistence = new ManualJournalCreatePersistenceRequest(
            command.CommandId, command.JournalId,
            IdempotencyKey(command.CommandId, "CREATE:" + command.JournalKind),
            Hash(command), command.OrganizationId, command.FiscalPeriodId,
            command.JournalDate, command.JournalKind, command.ParentJournalId,
            command.DocumentReference.Trim(), command.Memo, command.Reason.Trim());
        return store.CreateAsync(connection, transaction, actor, persistence, cancellationToken);
    }

    public Task<ManualJournalCommandResponse> UpdateDraftAsync(
        DbConnection connection, DbTransaction transaction, ManualJournalActor actor,
        ManualJournalDraftUpdateCommand command, CancellationToken cancellationToken)
    {
        ValidateActor(actor);
        ArgumentNullException.ThrowIfNull(command);
        RequireGuid(command.CommandId, nameof(command.CommandId));
        RequireGuid(command.JournalId, nameof(command.JournalId));
        RequireVersion(command.ExpectedVersion);
        ValidateReference(command.DocumentReference, 1, 120, nameof(command.DocumentReference));
        ValidateOptionalText(command.Memo, 4000, nameof(command.Memo));
        ValidateReason(command.Reason);
        if (command.Lines is null || command.Lines.Count > 500)
            throw new ArgumentException("Manual Journal draft line set must contain between zero and 500 lines.", nameof(command.Lines));

        var lines = command.Lines.Select(ValidateLine).ToArray();
        var canonical = new
        {
            command.CommandId,
            command.JournalId,
            command.ExpectedVersion,
            command.JournalDate,
            DocumentReference = command.DocumentReference.Trim(),
            command.Memo,
            Reason = command.Reason.Trim(),
            Lines = lines
        };
        var persistence = new ManualJournalDraftUpdatePersistenceRequest(
            command.CommandId, IdempotencyKey(command.CommandId, "DRAFT_UPDATE"),
            Hash(canonical), command.JournalId, command.ExpectedVersion,
            command.JournalDate, command.DocumentReference.Trim(), command.Memo,
            command.Reason.Trim(), Array.AsReadOnly(lines));
        return store.UpdateDraftAsync(connection, transaction, actor, persistence, cancellationToken);
    }

    public Task<ManualJournalCommandResponse> FinalizeAsync(
        DbConnection connection, DbTransaction transaction, ManualJournalActor actor,
        ManualJournalFinalizeCommand command, CancellationToken cancellationToken)
    {
        ValidateActor(actor);
        ArgumentNullException.ThrowIfNull(command);
        RequireGuid(command.CommandId, nameof(command.CommandId));
        RequireGuid(command.JournalId, nameof(command.JournalId));
        RequireVersion(command.ExpectedVersion);
        ValidateReason(command.Reason);
        var persistence = new ManualJournalFinalizePersistenceRequest(
            command.CommandId, IdempotencyKey(command.CommandId, "FINALIZE"),
            Hash(command), command.JournalId, command.ExpectedVersion, command.Reason.Trim());
        return store.FinalizeAsync(connection, transaction, actor, persistence, cancellationToken);
    }

    public Task<ManualJournalReadResponse?> ReadAsync(
        DbConnection connection, DbTransaction transaction, ManualJournalActor actor,
        Guid journalId, CancellationToken cancellationToken)
    {
        ValidateActor(actor);
        RequireGuid(journalId, nameof(journalId));
        return store.ReadAsync(connection, transaction, actor, journalId, cancellationToken);
    }

    public Task<IReadOnlyList<ManualJournalListItem>> ListAsync(
        DbConnection connection, DbTransaction transaction, ManualJournalActor actor,
        Guid? fiscalPeriodId, string? status, int limit, DateTimeOffset? beforeCreatedAtUtc,
        CancellationToken cancellationToken)
    {
        ValidateActor(actor);
        if (fiscalPeriodId is Guid period)
            RequireGuid(period, nameof(fiscalPeriodId));
        if (status is not null && status is not ("DRAFT" or "FINALIZED"))
            throw new ArgumentException("Manual Journal status filter is invalid.", nameof(status));
        if (limit is < 1 or > 200)
            throw new ArgumentOutOfRangeException(nameof(limit), "Manual Journal page size must be from 1 to 200.");
        if (beforeCreatedAtUtc is { Offset: var offset } && offset != TimeSpan.Zero)
            throw new ArgumentException("Manual Journal cursor timestamps must be UTC.", nameof(beforeCreatedAtUtc));
        return store.ListAsync(connection, transaction, actor, fiscalPeriodId, status, limit,
            beforeCreatedAtUtc, cancellationToken);
    }

    public Task<IReadOnlyList<ManualJournalAccountOption>> ListAuthorizedAccountsAsync(
        DbConnection connection, DbTransaction transaction, ManualJournalActor actor,
        DateOnly effectiveDate, CancellationToken cancellationToken)
    {
        ValidateActor(actor);
        if (effectiveDate == DateOnly.MinValue || effectiveDate == DateOnly.MaxValue)
            throw new ArgumentOutOfRangeException(nameof(effectiveDate));
        return store.ListAuthorizedAccountsAsync(connection,transaction,actor,effectiveDate,cancellationToken);
    }

    public Task<ManualAccountAuthorizationResponse> RecordAccountAuthorizationAsync(
        DbConnection connection, DbTransaction transaction, ManualJournalActor actor,
        ManualAccountAuthorizationCommand command, CancellationToken cancellationToken)
    {
        ValidateActor(actor);
        ArgumentNullException.ThrowIfNull(command);
        RequireGuid(command.CommandId, nameof(command.CommandId));
        ValidateAccountCode(command.AccountCode);
        if (command.AccountDefinitionVersion <= 0)
            throw new ArgumentOutOfRangeException(nameof(command.AccountDefinitionVersion));
        if (command.Disposition is not ("ALLOW" or "BLOCK"))
            throw new ArgumentException("Manual account disposition must be ALLOW or BLOCK.", nameof(command.Disposition));
        if (command.EffectiveTo is DateOnly end && end < command.EffectiveFrom)
            throw new ArgumentException("Manual account effective date range is invalid.", nameof(command.EffectiveTo));
        ValidateReference(command.DecisionRef, 1, 160, nameof(command.DecisionRef));
        if (command.DecisionVersion <= 0)
            throw new ArgumentOutOfRangeException(nameof(command.DecisionVersion));
        ValidateReason(command.Rationale);
        var persistence = new ManualAccountAuthorizationPersistenceRequest(
            command.CommandId, IdempotencyKey(command.CommandId, "ACCOUNT_AUTHORIZATION"),
            Hash(command), command.AccountCode, command.AccountDefinitionVersion,
            command.Disposition, command.EffectiveFrom, command.EffectiveTo,
            command.DecisionRef.Trim(), command.DecisionVersion, command.Rationale.Trim());
        return store.RecordAccountAuthorizationAsync(connection, transaction, actor, persistence, cancellationToken);
    }

    private static ManualJournalLineCommand ValidateLine(ManualJournalLineInput? line)
    {
        if (line is null)
            throw new ArgumentException("Manual Journal lines cannot be null.");
        ValidateAccountCode(line.AccountCode);
        if (line.DebitIrr < 0 || line.CreditIrr < 0 ||
            (line.DebitIrr > 0) == (line.CreditIrr > 0))
            throw new ArgumentException("Each Manual Journal line must contain one positive integer-IRR side and one zero side.");
        string? dimensions = null;
        if (line.Dimensions is JsonElement element && element.ValueKind != JsonValueKind.Null)
        {
            if (element.ValueKind != JsonValueKind.Object)
                throw new ArgumentException("Manual Journal dimensions must be a JSON object or null.");
            dimensions = element.GetRawText();
        }
        return new ManualJournalLineCommand(line.AccountCode, line.DebitIrr, line.CreditIrr, dimensions);
    }

    private static void ValidateActor(ManualJournalActor actor)
    {
        if (actor.AccountId == Guid.Empty || actor.SessionId == Guid.Empty || actor.CredentialVersion <= 0)
            throw new ArgumentException("A validated live IdentityAccess principal is required.", nameof(actor));
    }

    private static void ValidateAccountCode(string? accountCode)
    {
        if (accountCode is not { Length: >= 4 and <= 6 } ||
            accountCode[0] == '0' ||
            accountCode.Any(character => !char.IsAsciiDigit(character)) ||
            string.Equals(accountCode, "110809", StringComparison.Ordinal))
            throw new ArgumentException("Manual Journal account code is invalid or prohibited.", nameof(accountCode));
    }

    private static void RequireGuid(Guid value, string name)
    {
        if (value == Guid.Empty)
            throw new ArgumentException("A stable non-empty identifier is required.", name);
    }

    private static void RequireVersion(long value)
    {
        if (value <= 0)
            throw new ArgumentOutOfRangeException(nameof(value), "Expected Journal version must be positive.");
    }

    private static void ValidateReference(string? value, int minimum, int maximum, string name)
    {
        if (value is null || value.Trim().Length < minimum || value.Trim().Length > maximum ||
            value.Any(char.IsControl))
            throw new ArgumentException($"Text must contain {minimum} to {maximum} characters.", name);
    }

    private static void ValidateOptionalText(string? value, int maximum, string name)
    {
        if (value is not null && (value.Length > maximum || value.Any(character => character == '\0')))
            throw new ArgumentException($"Text cannot exceed {maximum} characters or contain NUL.", name);
    }

    private static void ValidateReason(string? reason)
    {
        if (reason is null || reason.Trim().Length is < 3 or > 500 || reason.Any(char.IsControl))
            throw new ArgumentException("A reason between 3 and 500 characters is required.", nameof(reason));
    }

    private static string Hash<T>(T value) =>
        Convert.ToHexString(SHA256.HashData(JsonSerializer.SerializeToUtf8Bytes(value, HashJsonOptions)))
            .ToLowerInvariant();

    private static string IdempotencyKey(Guid commandId, string operation)
    {
        var canonical = $"MDGSM-ACCOUNTING-MANUAL-JOURNAL-IDEMPOTENCY|v1|{operation}|{commandId:D}";
        return Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(canonical))).ToLowerInvariant();
    }
}
