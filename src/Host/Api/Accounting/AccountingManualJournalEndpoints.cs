using System.Data;
using MDGsm.Accounting.Application;
using MDGsm.Accounting.Contracts;
using MDGsm.IdentityAccess.Contracts;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Routing;
using Npgsql;

namespace MDGsm.Api.Accounting;

public static class AccountingManualJournalEndpoints
{
    private const string ReadPermission="finance.read";
    private const string CreatePermission="finance.voucher.create";
    private const string PostPermission="finance.voucher.post";
    private const string ReversePermission="finance.voucher.reverse";

    public static IEndpointRouteBuilder MapAccountingManualJournals(this IEndpointRouteBuilder endpoints)
    {
        ArgumentNullException.ThrowIfNull(endpoints);
        endpoints.MapGet("/api/v1/accounting/manual-journals",ListAsync);
        endpoints.MapGet("/api/v1/accounting/manual-journals/{journalId:guid}",ReadAsync);
        endpoints.MapPost("/api/v1/accounting/manual-journals",CreateAsync);
        endpoints.MapPut("/api/v1/accounting/manual-journals/{journalId:guid}/draft",UpdateDraftAsync);
        endpoints.MapPost("/api/v1/accounting/manual-journals/{journalId:guid}/finalize",FinalizeAsync);
        endpoints.MapPost("/api/v1/accounting/manual-account-authorizations",RecordAccountAuthorizationAsync);
        endpoints.MapGet("/api/v1/accounting/manual-journal-accounts",ListAuthorizedAccountsAsync);
        return endpoints;
    }

    private static async Task<IResult> ListAuthorizedAccountsAsync(
        DateOnly effectiveDate,NpgsqlDataSource dataSource,
        IIdentityAccessAuthorizationContract authorization,IManualJournalLifecycleService service,
        CancellationToken cancellationToken)
    {
        try
        {
            await using var connection=await dataSource.OpenConnectionAsync(cancellationToken);
            await using var transaction=await connection.BeginTransactionAsync(IsolationLevel.RepeatableRead,cancellationToken);
            var permission=await authorization.EvaluateCurrentPermissionInTransactionAsync(
                ReadPermission,connection,transaction,cancellationToken);
            var denied=PermissionFailure(permission);
            if(denied is not null){await transaction.RollbackAsync(cancellationToken);return denied;}
            var rows=await service.ListAuthorizedAccountsAsync(
                connection,transaction,Actor(permission),effectiveDate,cancellationToken);
            await transaction.CommitAsync(cancellationToken);
            return Results.Ok(rows);
        }
        catch(Exception exception) when(exception is not OperationCanceledException){return MapFailure(exception);}
    }

    private static async Task<IResult> ListAsync(
        Guid? fiscalPeriodId,string? status,int? limit,DateTimeOffset? beforeCreatedAtUtc,
        NpgsqlDataSource dataSource,IIdentityAccessAuthorizationContract authorization,
        IManualJournalLifecycleService service,CancellationToken cancellationToken)
    {
        try
        {
            await using var connection=await dataSource.OpenConnectionAsync(cancellationToken);
            await using var transaction=await connection.BeginTransactionAsync(IsolationLevel.RepeatableRead,cancellationToken);
            var permission=await authorization.EvaluateCurrentPermissionInTransactionAsync(
                ReadPermission,connection,transaction,cancellationToken);
            var denied=PermissionFailure(permission);
            if(denied is not null){await transaction.RollbackAsync(cancellationToken);return denied;}
            var rows=await service.ListAsync(connection,transaction,Actor(permission),
                fiscalPeriodId,status,limit??100,beforeCreatedAtUtc,cancellationToken);
            await transaction.CommitAsync(cancellationToken);
            return Results.Ok(rows);
        }
        catch(Exception exception) when(exception is not OperationCanceledException){return MapFailure(exception);}
    }

    private static async Task<IResult> ReadAsync(
        Guid journalId,NpgsqlDataSource dataSource,IIdentityAccessAuthorizationContract authorization,
        IManualJournalLifecycleService service,CancellationToken cancellationToken)
    {
        if(journalId==Guid.Empty)
            return Results.BadRequest(new {error="accounting_manual_journal_id_invalid"});
        try
        {
            await using var connection=await dataSource.OpenConnectionAsync(cancellationToken);
            await using var transaction=await connection.BeginTransactionAsync(IsolationLevel.RepeatableRead,cancellationToken);
            var permission=await authorization.EvaluateCurrentPermissionInTransactionAsync(
                ReadPermission,connection,transaction,cancellationToken);
            var denied=PermissionFailure(permission);
            if(denied is not null){await transaction.RollbackAsync(cancellationToken);return denied;}
            var result=await service.ReadAsync(connection,transaction,Actor(permission),journalId,cancellationToken);
            await transaction.CommitAsync(cancellationToken);
            return result is null?Results.NotFound(new {error="accounting_manual_journal_not_found"}):Results.Ok(result);
        }
        catch(Exception exception) when(exception is not OperationCanceledException){return MapFailure(exception);}
    }

    private static async Task<IResult> CreateAsync(
        ManualJournalCreateRequest? body,NpgsqlDataSource dataSource,
        IIdentityAccessAuthorizationContract authorization,IManualJournalLifecycleService service,
        CancellationToken cancellationToken)
    {
        if(body is null)
            return Results.BadRequest(new {error="accounting_manual_journal_create_invalid"});
        var requiredPermission=string.Equals(body.JournalKind,"REVERSAL",StringComparison.Ordinal)
            ?ReversePermission:CreatePermission;
        try
        {
            await using var connection=await dataSource.OpenConnectionAsync(cancellationToken);
            await using var transaction=await connection.BeginTransactionAsync(IsolationLevel.ReadCommitted,cancellationToken);
            var permission=await authorization.EvaluateCurrentPermissionInTransactionAsync(
                requiredPermission,connection,transaction,cancellationToken);
            var denied=PermissionFailure(permission);
            if(denied is not null){await transaction.RollbackAsync(cancellationToken);return denied;}
            var result=await service.CreateAsync(connection,transaction,Actor(permission),
                new ManualJournalCreateCommand(body.CommandId,body.JournalId,body.OrganizationId,
                    body.FiscalPeriodId,body.JournalDate,body.JournalKind,body.ParentJournalId,
                    body.DocumentReference,body.Memo,body.Reason),cancellationToken);
            await transaction.CommitAsync(cancellationToken);
            return Results.Ok(result);
        }
        catch(Exception exception) when(exception is not OperationCanceledException){return MapFailure(exception);}
    }

    private static async Task<IResult> UpdateDraftAsync(
        Guid journalId,ManualJournalDraftUpdateRequest? body,NpgsqlDataSource dataSource,
        IIdentityAccessAuthorizationContract authorization,IManualJournalLifecycleService service,
        CancellationToken cancellationToken)
    {
        if(journalId==Guid.Empty||body is null)
            return Results.BadRequest(new {error="accounting_manual_journal_draft_update_invalid"});
        try
        {
            await using var connection=await dataSource.OpenConnectionAsync(cancellationToken);
            await using var transaction=await connection.BeginTransactionAsync(IsolationLevel.ReadCommitted,cancellationToken);
            var permission=await authorization.EvaluateCurrentPermissionInTransactionAsync(
                CreatePermission,connection,transaction,cancellationToken);
            var denied=PermissionFailure(permission);
            if(denied is not null){await transaction.RollbackAsync(cancellationToken);return denied;}
            var lines=body.Lines?.ToArray()??Array.Empty<ManualJournalLineInput>();
            var command=new ManualJournalDraftUpdateCommand(body.CommandId,journalId,body.ExpectedVersion,
                body.JournalDate,body.DocumentReference,body.Memo,body.Reason,
                Array.AsReadOnly(lines));
            var result=await service.UpdateDraftAsync(connection,transaction,Actor(permission),command,cancellationToken);
            await transaction.CommitAsync(cancellationToken);
            return Results.Ok(result);
        }
        catch(Exception exception) when(exception is not OperationCanceledException){return MapFailure(exception);}
    }

    private static async Task<IResult> FinalizeAsync(
        Guid journalId,ManualJournalFinalizeRequest? body,NpgsqlDataSource dataSource,
        IIdentityAccessAuthorizationContract authorization,IManualJournalLifecycleService service,
        CancellationToken cancellationToken)
    {
        if(journalId==Guid.Empty||body is null)
            return Results.BadRequest(new {error="accounting_manual_journal_finalize_invalid"});
        try
        {
            await using var connection=await dataSource.OpenConnectionAsync(cancellationToken);
            await using var transaction=await connection.BeginTransactionAsync(IsolationLevel.ReadCommitted,cancellationToken);
            var permission=await authorization.EvaluateCurrentPermissionInTransactionAsync(
                PostPermission,connection,transaction,cancellationToken);
            if(permission.Status==PermissionDecisionStatus.Unavailable)
            {
                await transaction.RollbackAsync(cancellationToken);
                return PermissionFailure(permission)!;
            }
            if(!permission.IsAllowed)
            {
                // A reversal is authorized by finance.voucher.reverse even when the
                // actor does not hold ordinary finance.voucher.post. PostgreSQL then
                // rechecks the exact stored Journal kind and the corresponding permission.
                permission=await authorization.EvaluateCurrentPermissionInTransactionAsync(
                    ReversePermission,connection,transaction,cancellationToken);
            }
            var denied=PermissionFailure(permission);
            if(denied is not null){await transaction.RollbackAsync(cancellationToken);return denied;}
            var result=await service.FinalizeAsync(connection,transaction,Actor(permission),
                new ManualJournalFinalizeCommand(body.CommandId,journalId,body.ExpectedVersion,body.Reason),
                cancellationToken);
            await transaction.CommitAsync(cancellationToken);
            return Results.Ok(result);
        }
        catch(Exception exception) when(exception is not OperationCanceledException){return MapFailure(exception);}
    }

    private static async Task<IResult> RecordAccountAuthorizationAsync(
        ManualAccountAuthorizationRequest? body,NpgsqlDataSource dataSource,
        IIdentityAccessAuthorizationContract authorization,IManualJournalLifecycleService service,
        CancellationToken cancellationToken)
    {
        if(body is null)
            return Results.BadRequest(new {error="accounting_manual_account_authorization_invalid"});
        try
        {
            await using var connection=await dataSource.OpenConnectionAsync(cancellationToken);
            await using var transaction=await connection.BeginTransactionAsync(IsolationLevel.ReadCommitted,cancellationToken);
            var permission=await authorization.EvaluateCurrentPermissionInTransactionAsync(
                CreatePermission,connection,transaction,cancellationToken);
            var denied=PermissionFailure(permission);
            if(denied is not null){await transaction.RollbackAsync(cancellationToken);return denied;}
            var result=await service.RecordAccountAuthorizationAsync(connection,transaction,Actor(permission),
                new ManualAccountAuthorizationCommand(body.CommandId,body.AccountCode,
                    body.AccountDefinitionVersion,body.Disposition,body.EffectiveFrom,body.EffectiveTo,
                    body.DecisionRef,body.DecisionVersion,body.Rationale),cancellationToken);
            await transaction.CommitAsync(cancellationToken);
            return Results.Ok(result);
        }
        catch(Exception exception) when(exception is not OperationCanceledException){return MapFailure(exception);}
    }

    private static ManualJournalActor Actor(PermissionDecision decision) =>
        new(decision.PrincipalAccountId!.Value,decision.PrincipalSessionId!.Value,decision.PrincipalVersion!.Value);

    private static IResult? PermissionFailure(PermissionDecision decision) => decision.Status switch
    {
        PermissionDecisionStatus.Allowed=>null,
        PermissionDecisionStatus.Unavailable=>Results.Problem(
            statusCode:StatusCodes.Status503ServiceUnavailable,
            title:"Accounting authorization is temporarily unavailable.",
            extensions:new Dictionary<string,object?>{{"code","accounting_manual_journal_authorization_unavailable"}}),
        _=>Results.Problem(
            statusCode:StatusCodes.Status403Forbidden,
            title:"The current session is not permitted to perform this Manual Journal operation.",
            extensions:new Dictionary<string,object?>{{"code","accounting_manual_journal_forbidden"}})
    };

    private static IResult MapFailure(Exception exception) => exception switch
    {
        UnauthorizedAccessException=>Results.Problem(statusCode:403,title:"Manual Journal permission denied."),
        PostgresException {SqlState:"42501"}=>Results.Problem(statusCode:403,title:"Manual Journal permission denied."),
        PostgresException {SqlState:"P0002"}=>Results.Problem(statusCode:404,title:"Manual Journal resource was not found."),
        PostgresException {SqlState:"40001" or "23505" or "23P01"}=>
            Results.Problem(statusCode:409,title:"Manual Journal state, command identity or aggregate version conflicts; reload and retry."),
        PostgresException {SqlState:"23514" or "22023"}=>
            Results.Problem(statusCode:400,title:"Manual Journal command, account authorization or financial lines are invalid."),
        ArgumentException or InvalidOperationException or System.Text.Json.JsonException=>
            Results.Problem(statusCode:400,title:"Manual Journal command or evidence is invalid."),
        InvalidDataException or NpgsqlException=>
            Results.Problem(statusCode:503,title:"The Accounting database or immutable evidence is temporarily unavailable."),
        _=>Results.Problem(statusCode:503,title:"Manual Journal service is temporarily unavailable.")
    };
}
