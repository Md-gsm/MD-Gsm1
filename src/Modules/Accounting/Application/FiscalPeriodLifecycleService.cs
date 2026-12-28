using System.Data.Common;
using System.Security.Cryptography;
using System.Text.Json;
using MDGsm.Accounting.Contracts;
using MDGsm.Accounting.Domain;

namespace MDGsm.Accounting.Application;

public sealed record FiscalPeriodActor(Guid AccountId, Guid SessionId, long CredentialVersion);

public sealed record CreateFiscalPeriodCommand(
    Guid CommandId,
    Guid PeriodId,
    int JalaliYear,
    string Reason);

public sealed record CloseFiscalPeriodCommand(
    Guid CommandId,
    Guid PeriodId,
    long ExpectedVersion,
    string Reason,
    PeriodCloseEvidence Evidence);

public sealed record RequestFiscalPeriodReopenCommand(
    Guid CommandId,
    Guid RequestId,
    Guid PeriodId,
    long ExpectedVersion,
    string Reason);

public sealed record DecideFiscalPeriodReopenCommand(
    Guid CommandId,
    Guid RequestId,
    string Reason);

public interface IFiscalPeriodLifecycleStore
{
    Task<FiscalPeriodCommandResult> CreateAsync(
        DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor,
        CreateFiscalPeriodCommand command, InitialFiscalPeriodInput input, string requestSha256,
        CancellationToken cancellationToken);

    Task<FiscalPeriodCommandResult> CloseAsync(
        DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor,
        CloseFiscalPeriodCommand command, string requestSha256, CancellationToken cancellationToken);

    Task<FiscalPeriodCommandResult> RequestReopenAsync(
        DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor,
        RequestFiscalPeriodReopenCommand command, string requestSha256, CancellationToken cancellationToken);

    Task<FiscalPeriodCommandResult> ApproveReopenAsync(
        DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor,
        DecideFiscalPeriodReopenCommand command, string requestSha256, CancellationToken cancellationToken);

    Task<FiscalPeriodCommandResult> RejectReopenAsync(
        DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor,
        DecideFiscalPeriodReopenCommand command, string requestSha256, CancellationToken cancellationToken);

    Task<IReadOnlyList<FiscalPeriodDto>> ReadPeriodsAsync(
        DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor, CancellationToken cancellationToken);

    Task<IReadOnlyList<FiscalPeriodTransitionDto>> ReadHistoryAsync(
        DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor, Guid periodId, CancellationToken cancellationToken);

    Task<IReadOnlyList<FiscalPeriodReopenRequestDto>> ReadPendingReopenRequestsAsync(
        DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor, CancellationToken cancellationToken);
}

public interface IFiscalPeriodLifecycleService
{
    Task<FiscalPeriodCommandResult> CreateAsync(
        DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor,
        CreateFiscalPeriodCommand command, CancellationToken cancellationToken);

    Task<FiscalPeriodCommandResult> CloseAsync(
        DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor,
        CloseFiscalPeriodCommand command, CancellationToken cancellationToken);

    Task<FiscalPeriodCommandResult> RequestReopenAsync(
        DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor,
        RequestFiscalPeriodReopenCommand command, CancellationToken cancellationToken);

    Task<FiscalPeriodCommandResult> ApproveReopenAsync(
        DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor,
        DecideFiscalPeriodReopenCommand command, CancellationToken cancellationToken);

    Task<FiscalPeriodCommandResult> RejectReopenAsync(
        DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor,
        DecideFiscalPeriodReopenCommand command, CancellationToken cancellationToken);
}

/// <summary>
/// Validates command shape and derives the authoritative Jalali date range and payload
/// digest. PostgreSQL rechecks live permissions, current status/version, all eight
/// attestations, pending documents, overlap and actor separation in the same transaction.
/// </summary>
public sealed class FiscalPeriodLifecycleService(IFiscalPeriodLifecycleStore store)
    : IFiscalPeriodLifecycleService
{
    private static readonly JsonSerializerOptions HashJsonOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase
    };

    public Task<FiscalPeriodCommandResult> CreateAsync(
        DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor,
        CreateFiscalPeriodCommand command, CancellationToken cancellationToken)
    {
        ValidateActor(actor);
        ArgumentNullException.ThrowIfNull(command);
        RequireCommand(command.CommandId);
        RequireCommand(command.PeriodId);
        RequireReason(command.Reason);
        var input = InitialFiscalPeriodInput.CreateFromPersianYear(command.JalaliYear);
        return store.CreateAsync(connection, transaction, actor, command, input, Hash(command), cancellationToken);
    }

    public Task<FiscalPeriodCommandResult> CloseAsync(
        DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor,
        CloseFiscalPeriodCommand command, CancellationToken cancellationToken)
    {
        ValidateActor(actor);
        ArgumentNullException.ThrowIfNull(command);
        ArgumentNullException.ThrowIfNull(command.Evidence);
        RequireCommand(command.CommandId);
        RequireCommand(command.PeriodId);
        RequireVersion(command.ExpectedVersion);
        RequireReason(command.Reason);
        if (!command.Evidence.IsComplete)
            throw new InvalidOperationException("All eight close attestations must be positive.");
        return store.CloseAsync(connection, transaction, actor, command, Hash(command), cancellationToken);
    }

    public Task<FiscalPeriodCommandResult> RequestReopenAsync(
        DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor,
        RequestFiscalPeriodReopenCommand command, CancellationToken cancellationToken)
    {
        ValidateActor(actor);
        ArgumentNullException.ThrowIfNull(command);
        RequireCommand(command.CommandId);
        RequireCommand(command.RequestId);
        RequireCommand(command.PeriodId);
        RequireVersion(command.ExpectedVersion);
        RequireReason(command.Reason);
        return store.RequestReopenAsync(connection, transaction, actor, command, Hash(command), cancellationToken);
    }

    public Task<FiscalPeriodCommandResult> ApproveReopenAsync(
        DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor,
        DecideFiscalPeriodReopenCommand command, CancellationToken cancellationToken)
    {
        ValidateActor(actor);
        ValidateDecision(command);
        return store.ApproveReopenAsync(connection, transaction, actor, command, Hash(command), cancellationToken);
    }

    public Task<FiscalPeriodCommandResult> RejectReopenAsync(
        DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor,
        DecideFiscalPeriodReopenCommand command, CancellationToken cancellationToken)
    {
        ValidateActor(actor);
        ValidateDecision(command);
        return store.RejectReopenAsync(connection, transaction, actor, command, Hash(command), cancellationToken);
    }

    private static void ValidateDecision(DecideFiscalPeriodReopenCommand command)
    {
        ArgumentNullException.ThrowIfNull(command);
        RequireCommand(command.CommandId);
        RequireCommand(command.RequestId);
        RequireReason(command.Reason);
    }

    private static void ValidateActor(FiscalPeriodActor actor)
    {
        if (actor.AccountId == Guid.Empty || actor.SessionId == Guid.Empty || actor.CredentialVersion <= 0)
            throw new ArgumentException("A validated live IdentityAccess principal is required.", nameof(actor));
    }

    private static void RequireCommand(Guid value)
    {
        if (value == Guid.Empty)
            throw new ArgumentException("A stable idempotency command identifier is required.");
    }

    private static void RequireVersion(long value)
    {
        if (value <= 0)
            throw new ArgumentOutOfRangeException(nameof(value), "Expected FiscalPeriod version must be positive.");
    }

    private static void RequireReason(string? value)
    {
        if (value is null || value.Trim().Length is < 3 or > 500)
            throw new ArgumentException("A reason between 3 and 500 characters is required.", nameof(value));
    }

    private static string Hash<T>(T command) =>
        Convert.ToHexString(SHA256.HashData(JsonSerializer.SerializeToUtf8Bytes(command, HashJsonOptions)))
            .ToLowerInvariant();
}
