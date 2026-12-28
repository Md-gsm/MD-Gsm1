using System.Data;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Routing;
using MDGsm.Accounting.Application;
using MDGsm.IdentityAccess.Contracts;
using Npgsql;

namespace MDGsm.Api.Accounting;

public static class AccountingFiscalPeriodEndpoints
{
    private const string ReadPermission = "finance.read";
    private const string CreatePermission = "finance.period.create";
    private const string ClosePermission = "finance.period.close";
    private const string ReopenPermission = "finance.period.reopen";

    public static IEndpointRouteBuilder MapAccountingFiscalPeriods(this IEndpointRouteBuilder endpoints)
    {
        ArgumentNullException.ThrowIfNull(endpoints);
        endpoints.MapGet("/api/v1/accounting/fiscal-periods", ReadPeriodsAsync);
        endpoints.MapGet("/api/v1/accounting/fiscal-periods/{periodId:guid}/history", ReadHistoryAsync);
        endpoints.MapGet("/api/v1/accounting/fiscal-period-reopen-requests", ReadPendingReopenRequestsAsync);
        endpoints.MapPost("/api/v1/accounting/fiscal-periods", CreateAsync);
        endpoints.MapPost("/api/v1/accounting/fiscal-periods/{periodId:guid}/close", CloseAsync);
        endpoints.MapPost("/api/v1/accounting/fiscal-periods/{periodId:guid}/reopen-requests", RequestReopenAsync);
        endpoints.MapPost("/api/v1/accounting/fiscal-period-reopen-requests/{requestId:guid}/approve", ApproveReopenAsync);
        endpoints.MapPost("/api/v1/accounting/fiscal-period-reopen-requests/{requestId:guid}/reject", RejectReopenAsync);
        return endpoints;
    }

    private static Task<IResult> ReadPeriodsAsync(
        NpgsqlDataSource dataSource,IIdentityAccessAuthorizationContract authorization,
        IFiscalPeriodLifecycleStore store,CancellationToken cancellationToken) =>
        ReadAsync(ReadPermission,dataSource,authorization,async (connection,transaction,actor) =>
            Results.Ok(await store.ReadPeriodsAsync(connection,transaction,actor,cancellationToken)),cancellationToken);

    private static Task<IResult> ReadHistoryAsync(
        Guid periodId,NpgsqlDataSource dataSource,IIdentityAccessAuthorizationContract authorization,
        IFiscalPeriodLifecycleStore store,CancellationToken cancellationToken)
    {
        if (periodId==Guid.Empty)
            return Task.FromResult<IResult>(Results.BadRequest(new {error="accounting_fiscal_period_id_invalid"}));
        return ReadAsync(ReadPermission,dataSource,authorization,async (connection,transaction,actor) =>
            Results.Ok(await store.ReadHistoryAsync(connection,transaction,actor,periodId,cancellationToken)),cancellationToken);
    }

    private static Task<IResult> ReadPendingReopenRequestsAsync(
        NpgsqlDataSource dataSource,IIdentityAccessAuthorizationContract authorization,
        IFiscalPeriodLifecycleStore store,CancellationToken cancellationToken) =>
        ReadAsync(ClosePermission,dataSource,authorization,async (connection,transaction,actor) =>
            Results.Ok(await store.ReadPendingReopenRequestsAsync(connection,transaction,actor,cancellationToken)),cancellationToken);

    private static async Task<IResult> CreateAsync(
        FiscalPeriodCreateBody? body,NpgsqlDataSource dataSource,
        IIdentityAccessAuthorizationContract authorization,IFiscalPeriodLifecycleService service,
        CancellationToken cancellationToken)
    {
        if (body is null)
            return Results.BadRequest(new {error="accounting_fiscal_period_create_invalid"});
        try
        {
            await using var connection=await dataSource.OpenConnectionAsync(cancellationToken);
            await using var transaction=await connection.BeginTransactionAsync(IsolationLevel.ReadCommitted,cancellationToken);
            var permission=await authorization.EvaluateCurrentPermissionInTransactionAsync(
                CreatePermission,connection,transaction,cancellationToken);
            var denied=PermissionFailure(permission);
            if (denied is not null) { await transaction.RollbackAsync(cancellationToken); return denied; }
            var result=await service.CreateAsync(connection,transaction,Actor(permission),
                new CreateFiscalPeriodCommand(body.CommandId,body.PeriodId,body.JalaliYear,body.Reason??string.Empty),
                cancellationToken);
            await transaction.CommitAsync(cancellationToken);
            return Results.Ok(result);
        }
        catch (Exception exception) when (exception is not OperationCanceledException) { return MapFailure(exception); }
    }

    private static async Task<IResult> CloseAsync(
        Guid periodId,FiscalPeriodCloseBody? body,NpgsqlDataSource dataSource,
        IIdentityAccessAuthorizationContract authorization,IFiscalPeriodLifecycleService service,
        CancellationToken cancellationToken)
    {
        if (periodId==Guid.Empty || body?.Evidence is null)
            return Results.BadRequest(new {error="accounting_fiscal_period_close_invalid"});
        try
        {
            await using var connection=await dataSource.OpenConnectionAsync(cancellationToken);
            await using var transaction=await connection.BeginTransactionAsync(IsolationLevel.ReadCommitted,cancellationToken);
            var permission=await authorization.EvaluateCurrentPermissionInTransactionAsync(
                ClosePermission,connection,transaction,cancellationToken);
            var denied=PermissionFailure(permission);
            if (denied is not null) { await transaction.RollbackAsync(cancellationToken); return denied; }
            var result=await service.CloseAsync(connection,transaction,Actor(permission),
                new CloseFiscalPeriodCommand(body.CommandId,periodId,body.ExpectedVersion,
                    body.Reason??string.Empty,body.Evidence),cancellationToken);
            await transaction.CommitAsync(cancellationToken);
            return Results.Ok(result);
        }
        catch (Exception exception) when (exception is not OperationCanceledException) { return MapFailure(exception); }
    }

    private static async Task<IResult> RequestReopenAsync(
        Guid periodId,FiscalPeriodReopenRequestBody? body,NpgsqlDataSource dataSource,
        IIdentityAccessAuthorizationContract authorization,IFiscalPeriodLifecycleService service,
        CancellationToken cancellationToken)
    {
        if (periodId==Guid.Empty || body is null)
            return Results.BadRequest(new {error="accounting_fiscal_period_reopen_request_invalid"});
        try
        {
            await using var connection=await dataSource.OpenConnectionAsync(cancellationToken);
            await using var transaction=await connection.BeginTransactionAsync(IsolationLevel.ReadCommitted,cancellationToken);
            // Maker-checker: an Accountant requests; the immutable Product Owner independently decides.
            var permission=await authorization.EvaluateCurrentPermissionInTransactionAsync(
                ClosePermission,connection,transaction,cancellationToken);
            var denied=PermissionFailure(permission);
            if (denied is not null) { await transaction.RollbackAsync(cancellationToken); return denied; }
            var result=await service.RequestReopenAsync(connection,transaction,Actor(permission),
                new RequestFiscalPeriodReopenCommand(body.CommandId,body.RequestId,periodId,
                    body.ExpectedVersion,body.Reason??string.Empty),cancellationToken);
            await transaction.CommitAsync(cancellationToken);
            return Results.Ok(result);
        }
        catch (Exception exception) when (exception is not OperationCanceledException) { return MapFailure(exception); }
    }

    private static Task<IResult> ApproveReopenAsync(
        Guid requestId,FiscalPeriodReopenDecisionBody? body,NpgsqlDataSource dataSource,
        IIdentityAccessAuthorizationContract authorization,IFiscalPeriodLifecycleService service,
        CancellationToken cancellationToken) =>
        DecideReopenAsync(requestId,body,dataSource,authorization,service,approve:true,cancellationToken);

    private static Task<IResult> RejectReopenAsync(
        Guid requestId,FiscalPeriodReopenDecisionBody? body,NpgsqlDataSource dataSource,
        IIdentityAccessAuthorizationContract authorization,IFiscalPeriodLifecycleService service,
        CancellationToken cancellationToken) =>
        DecideReopenAsync(requestId,body,dataSource,authorization,service,approve:false,cancellationToken);

    private static async Task<IResult> DecideReopenAsync(
        Guid requestId,FiscalPeriodReopenDecisionBody? body,NpgsqlDataSource dataSource,
        IIdentityAccessAuthorizationContract authorization,IFiscalPeriodLifecycleService service,
        bool approve,CancellationToken cancellationToken)
    {
        if (requestId==Guid.Empty || body is null)
            return Results.BadRequest(new {error="accounting_fiscal_period_reopen_decision_invalid"});
        try
        {
            await using var connection=await dataSource.OpenConnectionAsync(cancellationToken);
            await using var transaction=await connection.BeginTransactionAsync(IsolationLevel.ReadCommitted,cancellationToken);
            var permission=await authorization.EvaluateCurrentPermissionInTransactionAsync(
                ReopenPermission,connection,transaction,cancellationToken);
            var denied=PermissionFailure(permission);
            if (denied is not null) { await transaction.RollbackAsync(cancellationToken); return denied; }
            var command=new DecideFiscalPeriodReopenCommand(body.CommandId,requestId,body.Reason??string.Empty);
            var result=approve
                ? await service.ApproveReopenAsync(connection,transaction,Actor(permission),command,cancellationToken)
                : await service.RejectReopenAsync(connection,transaction,Actor(permission),command,cancellationToken);
            await transaction.CommitAsync(cancellationToken);
            return Results.Ok(result);
        }
        catch (Exception exception) when (exception is not OperationCanceledException) { return MapFailure(exception); }
    }

    private static async Task<IResult> ReadAsync(
        string permissionKey,NpgsqlDataSource dataSource,IIdentityAccessAuthorizationContract authorization,
        Func<NpgsqlConnection,NpgsqlTransaction,FiscalPeriodActor,Task<IResult>> read,CancellationToken cancellationToken)
    {
        try
        {
            await using var connection=await dataSource.OpenConnectionAsync(cancellationToken);
            await using var transaction=await connection.BeginTransactionAsync(IsolationLevel.RepeatableRead,cancellationToken);
            var permission=await authorization.EvaluateCurrentPermissionInTransactionAsync(
                permissionKey,connection,transaction,cancellationToken);
            var denied=PermissionFailure(permission);
            if (denied is not null) { await transaction.RollbackAsync(cancellationToken); return denied; }
            var result=await read(connection,transaction,Actor(permission));
            await transaction.CommitAsync(cancellationToken);
            return result;
        }
        catch (Exception exception) when (exception is not OperationCanceledException) { return MapFailure(exception); }
    }

    private static FiscalPeriodActor Actor(PermissionDecision decision) =>
        new(decision.PrincipalAccountId!.Value,decision.PrincipalSessionId!.Value,decision.PrincipalVersion!.Value);

    private static IResult? PermissionFailure(PermissionDecision decision) => decision.Status switch
    {
        PermissionDecisionStatus.Allowed => null,
        PermissionDecisionStatus.Unavailable => Results.Problem(
            statusCode:StatusCodes.Status503ServiceUnavailable,title:"Accounting authorization is temporarily unavailable.",
            extensions:new Dictionary<string,object?>{{"code","accounting_fiscal_period_authorization_unavailable"}}),
        _ => Results.Problem(
            statusCode:StatusCodes.Status403Forbidden,title:"The current session is not permitted to perform this FiscalPeriod operation.",
            extensions:new Dictionary<string,object?>{{"code","accounting_fiscal_period_forbidden"}})
    };

    private static IResult MapFailure(Exception exception) => exception switch
    {
        UnauthorizedAccessException => Results.Problem(statusCode:403,title:"FiscalPeriod permission denied."),
        PostgresException {SqlState:"42501"} => Results.Problem(statusCode:403,title:"FiscalPeriod permission denied."),
        PostgresException {SqlState:"P0002"} => Results.Problem(statusCode:404,title:"FiscalPeriod resource was not found."),
        PostgresException {SqlState:"40001" or "23505" or "23P01"} =>
            Results.Problem(statusCode:409,title:"FiscalPeriod state/version conflict; reload and retry."),
        PostgresException {SqlState:"23514" or "22023"} =>
            Results.Problem(statusCode:400,title:"FiscalPeriod command or evidence is invalid."),
        ArgumentException or InvalidOperationException =>
            Results.Problem(statusCode:400,title:"FiscalPeriod command or evidence is invalid."),
        NpgsqlException => Results.Problem(statusCode:503,title:"The Accounting database is temporarily unavailable."),
        _ => Results.Problem(statusCode:503,title:"FiscalPeriod service is temporarily unavailable.")
    };
}

public sealed record FiscalPeriodCreateBody(Guid CommandId,Guid PeriodId,int JalaliYear,string? Reason);
public sealed record FiscalPeriodCloseBody(Guid CommandId,long ExpectedVersion,string? Reason,MDGsm.Accounting.Domain.PeriodCloseEvidence? Evidence);
public sealed record FiscalPeriodReopenRequestBody(Guid CommandId,Guid RequestId,long ExpectedVersion,string? Reason);
public sealed record FiscalPeriodReopenDecisionBody(Guid CommandId,string? Reason);
