using System.Data;
using MDGsm.Organization.Application;
using MDGsm.Organization.Contracts;
using MDGsm.Organization.Infrastructure;
using Microsoft.Extensions.Configuration;
using Npgsql;

namespace MDGsm.Api;

/// <summary>
/// Ordinary-user maker-checker endpoints. They remain unavailable until the separate
/// Organization runtime/G1 activation gate is explicitly accepted.
/// </summary>
public static class OrganizationAccountAssignmentWorkflowEndpoints
{
    public static IEndpointRouteBuilder MapOrganizationAccountAssignmentWorkflowEndpoints(
        this IEndpointRouteBuilder endpoints)
    {
        ArgumentNullException.ThrowIfNull(endpoints);

        endpoints.MapPost(
            "/api/v1/organization/account-assignments/requests",
            RequestAssignmentAsync);
        endpoints.MapGet(
            "/api/v1/organization/account-assignments/requests",
            ReadPendingAssignmentsAsync);
        endpoints.MapPost(
            "/api/v1/organization/account-assignments/requests/{requestId:guid}/approve",
            ApproveAssignmentAsync);
        endpoints.MapPost(
            "/api/v1/organization/account-assignments/requests/{requestId:guid}/reject",
            RejectAssignmentAsync);
        return endpoints;
    }

    private static async Task<IResult> RequestAssignmentAsync(
        OrganizationAccountAssignmentRequestBody? request,
        NpgsqlDataSource dataSource,
        IOrganizationAccountAssignmentWorkflow workflow,
        IConfiguration configuration,
        CancellationToken cancellationToken)
    {
        if (!IsEnabled(configuration))
            return Unavailable("organization_account_access_runtime_disabled");
        if (request is null
            || request.TargetAccountId == Guid.Empty
            || request.ResourceId == Guid.Empty
            || request.CorrelationId == Guid.Empty
            || !TryKind(request.AssignmentKind, out var kind)
            || !TryAction(request.Action, out var action))
            return Results.BadRequest(new { error = "organization_assignment_request_invalid" });

        try
        {
            await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
            await using var transaction = await connection.BeginTransactionAsync(
                IsolationLevel.ReadCommitted, cancellationToken);
            var receipt = await workflow.RequestAsync(
                new OrganizationAccountAssignmentRequestCommand(
                    request.TargetAccountId,
                    kind,
                    action,
                    request.ResourceId,
                    request.CurrentAssignmentId,
                    request.ExpectedResourceId,
                    request.CorrelationId,
                    request.Reason ?? string.Empty),
                connection,
                transaction,
                cancellationToken);
            await transaction.CommitAsync(cancellationToken);
            return Results.Accepted(
                $"/api/v1/organization/account-assignments/requests/{receipt.RequestId:D}",
                receipt);
        }
        catch (Exception exception) when (exception is not OperationCanceledException)
        {
            return MapFailure(exception);
        }
    }

    private static async Task<IResult> ReadPendingAssignmentsAsync(
        NpgsqlDataSource dataSource,
        IOrganizationAccountAssignmentWorkflow workflow,
        IConfiguration configuration,
        CancellationToken cancellationToken)
    {
        if (!IsEnabled(configuration))
            return Unavailable("organization_account_access_runtime_disabled");

        try
        {
            await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
            await using var transaction = await connection.BeginTransactionAsync(
                IsolationLevel.ReadCommitted, cancellationToken);
            var requests = await workflow.ReadPendingAsync(connection, transaction, cancellationToken);
            await transaction.CommitAsync(cancellationToken);
            return Results.Ok(requests);
        }
        catch (Exception exception) when (exception is not OperationCanceledException)
        {
            return MapFailure(exception);
        }
    }

    private static Task<IResult> ApproveAssignmentAsync(
        Guid requestId,
        OrganizationAccountAssignmentDecisionBody? request,
        NpgsqlDataSource dataSource,
        IOrganizationAccountAssignmentWorkflow workflow,
        IConfiguration configuration,
        CancellationToken cancellationToken) =>
        DecideAssignmentAsync(
            requestId, request, approve: true, dataSource, workflow, configuration, cancellationToken);

    private static Task<IResult> RejectAssignmentAsync(
        Guid requestId,
        OrganizationAccountAssignmentDecisionBody? request,
        NpgsqlDataSource dataSource,
        IOrganizationAccountAssignmentWorkflow workflow,
        IConfiguration configuration,
        CancellationToken cancellationToken) =>
        DecideAssignmentAsync(
            requestId, request, approve: false, dataSource, workflow, configuration, cancellationToken);

    private static async Task<IResult> DecideAssignmentAsync(
        Guid requestId,
        OrganizationAccountAssignmentDecisionBody? request,
        bool approve,
        NpgsqlDataSource dataSource,
        IOrganizationAccountAssignmentWorkflow workflow,
        IConfiguration configuration,
        CancellationToken cancellationToken)
    {
        if (!IsEnabled(configuration))
            return Unavailable("organization_account_access_runtime_disabled");
        if (requestId == Guid.Empty || request is null || request.CorrelationId == Guid.Empty
            || string.IsNullOrWhiteSpace(request.Reason))
            return Results.BadRequest(new { error = "organization_assignment_decision_invalid" });

        try
        {
            await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
            await using var transaction = await connection.BeginTransactionAsync(
                IsolationLevel.ReadCommitted, cancellationToken);
            var command = new OrganizationAccountAssignmentDecisionCommand(
                requestId, request.CorrelationId, request.Reason);
            var receipt = approve
                ? await workflow.ApproveAsync(command, connection, transaction, cancellationToken)
                : await workflow.RejectAsync(command, connection, transaction, cancellationToken);
            await transaction.CommitAsync(cancellationToken);
            return Results.Ok(receipt);
        }
        catch (Exception exception) when (exception is not OperationCanceledException)
        {
            return MapFailure(exception);
        }
    }

    private static bool IsEnabled(IConfiguration configuration) =>
        configuration.GetValue<bool>("Organization:AccountAccessRuntimeEnabled");

    private static bool TryKind(string? value, out OrganizationAccountAssignmentKind kind)
    {
        kind = value?.Trim().ToUpperInvariant() switch
        {
            "BRANCH" => OrganizationAccountAssignmentKind.Branch,
            "WAREHOUSE" => OrganizationAccountAssignmentKind.Warehouse,
            _ => 0
        };
        return Enum.IsDefined(kind);
    }

    private static bool TryAction(string? value, out OrganizationAssignmentAction action)
    {
        action = value?.Trim().ToUpperInvariant() switch
        {
            "GRANT" => OrganizationAssignmentAction.Grant,
            "CHANGE" => OrganizationAssignmentAction.Change,
            "REVOKE" => OrganizationAssignmentAction.Revoke,
            _ => 0
        };
        return Enum.IsDefined(action);
    }

    private static IResult MapFailure(Exception exception) => exception switch
    {
        UnauthorizedAccessException =>
            Results.Json(new { error = "organization_assignment_forbidden" }, statusCode: StatusCodes.Status403Forbidden),
        KeyNotFoundException =>
            Results.Json(new { error = "organization_assignment_request_not_found" }, statusCode: StatusCodes.Status404NotFound),
        OrganizationAssignmentAuthorizationUnavailableException =>
            Unavailable("organization_assignment_authorization_unavailable"),
        PostgresException { SqlState: "42501" } =>
            Results.Json(new { error = "organization_assignment_forbidden" }, statusCode: StatusCodes.Status403Forbidden),
        PostgresException { SqlState: "23505" or "23503" } =>
            Results.Json(new { error = "organization_assignment_conflict" }, statusCode: StatusCodes.Status409Conflict),
        PostgresException { SqlState: "23514" or "22023" } =>
            Results.Json(new { error = "organization_assignment_payload_invalid" }, statusCode: StatusCodes.Status400BadRequest),
        PostgresException { SqlState: "P0002" } =>
            Results.Json(new { error = "organization_assignment_request_not_found" }, statusCode: StatusCodes.Status404NotFound),
        InvalidOperationException =>
            Results.Json(new { error = "organization_assignment_conflict" }, statusCode: StatusCodes.Status409Conflict),
        ArgumentException =>
            Results.Json(new { error = "organization_assignment_payload_invalid" }, statusCode: StatusCodes.Status400BadRequest),
        NpgsqlException =>
            Unavailable("organization_assignment_database_unavailable"),
        _ =>
            Unavailable("organization_assignment_unavailable")
    };

    private static IResult Unavailable(string reason) =>
        Results.Json(new { error = reason }, statusCode: StatusCodes.Status503ServiceUnavailable);
}

public sealed record OrganizationAccountAssignmentRequestBody(
    Guid TargetAccountId,
    string AssignmentKind,
    string Action,
    Guid ResourceId,
    Guid? CurrentAssignmentId,
    Guid? ExpectedResourceId,
    Guid CorrelationId,
    string Reason);

public sealed record OrganizationAccountAssignmentDecisionBody(
    Guid CorrelationId,
    string Reason);
