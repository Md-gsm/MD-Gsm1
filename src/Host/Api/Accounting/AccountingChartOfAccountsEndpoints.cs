using System.Data;
using System.Globalization;
using MDGsm.Accounting.Application;
using MDGsm.Accounting.Contracts;
using MDGsm.IdentityAccess.Contracts;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Routing;
using Npgsql;

namespace MDGsm.Api.Accounting;

public static class AccountingChartOfAccountsEndpoints
{
    private const string ReadPermission = "finance.read";

    public static IEndpointRouteBuilder MapAccountingChartOfAccounts(this IEndpointRouteBuilder endpoints)
    {
        ArgumentNullException.ThrowIfNull(endpoints);

        endpoints.MapGet(
            "/api/v1/accounting/chart-of-accounts",
            ReadChartOfAccountsAsync);

        return endpoints;
    }

    private static async Task<IResult> ReadChartOfAccountsAsync(
        HttpRequest request,
        NpgsqlDataSource dataSource,
        IIdentityAccessAuthorizationContract authorization,
        IChartOfAccountsQueryService queryService,
        CancellationToken cancellationToken)
    {
        DateOnly? effectiveDate = null;
        var effectiveDateText = request.Query["effectiveDate"].ToString();
        if (!string.IsNullOrWhiteSpace(effectiveDateText))
        {
            if (!DateOnly.TryParseExact(effectiveDateText, "yyyy-MM-dd", CultureInfo.InvariantCulture,
                    DateTimeStyles.None, out var parsedEffectiveDate))
                return Results.Problem(
                    statusCode: StatusCodes.Status400BadRequest,
                    title: "The chart of accounts effective date must use yyyy-MM-dd.",
                    extensions: new Dictionary<string, object?> { ["code"] = "accounting_chart_effective_date_invalid" });
            effectiveDate = parsedEffectiveDate;
        }

        var query = new ChartOfAccountsQueryRequest(
            request.Query["search"].ToString(),
            request.Query["group"].ToString(),
            request.Query["status"].ToString(),
            effectiveDate);

        try
        {
            await using var connection = await dataSource.OpenConnectionAsync(cancellationToken)
                .ConfigureAwait(false);
            await using var transaction = await connection.BeginTransactionAsync(
                IsolationLevel.RepeatableRead,
                cancellationToken).ConfigureAwait(false);

            // Permission and COA read share one repeatable snapshot. IdentityAccess
            // retains locks over the current session/grant facts until this read commits.
            var permission = await authorization.EvaluateCurrentPermissionInTransactionAsync(
                ReadPermission, connection, transaction, cancellationToken).ConfigureAwait(false);

            if (permission.Status == PermissionDecisionStatus.Unavailable)
            {
                await transaction.RollbackAsync(cancellationToken).ConfigureAwait(false);
                return Results.Problem(
                    statusCode: StatusCodes.Status503ServiceUnavailable,
                    title: "Accounting authorization is temporarily unavailable.",
                    extensions: new Dictionary<string, object?>
                    {
                        ["code"] = "accounting_authorization_unavailable"
                    });
            }

            if (!permission.IsAllowed)
            {
                await transaction.RollbackAsync(cancellationToken).ConfigureAwait(false);
                return Results.Problem(
                    statusCode: StatusCodes.Status403Forbidden,
                    title: "The current session is not permitted to read the chart of accounts.",
                    extensions: new Dictionary<string, object?>
                    {
                        ["code"] = "accounting_chart_read_forbidden"
                    });
            }

            var catalog = await queryService.GetCatalogAsync(
                connection, transaction, query, cancellationToken).ConfigureAwait(false);

            await transaction.CommitAsync(cancellationToken).ConfigureAwait(false);
            return Results.Ok(catalog);
        }
        catch (ArgumentException)
        {
            return Results.Problem(
                statusCode: StatusCodes.Status400BadRequest,
                title: "The chart of accounts query is invalid.",
                extensions: new Dictionary<string, object?>
                {
                    ["code"] = "accounting_chart_query_invalid"
                });
        }
        catch (InvalidDataException)
        {
            // Inconsistent immutable Accounting evidence is a service failure,
            // not an empty or partially rendered chart.
            return Results.Problem(
                statusCode: StatusCodes.Status503ServiceUnavailable,
                title: "The chart of accounts is temporarily unavailable.",
                extensions: new Dictionary<string, object?>
                {
                    ["code"] = "accounting_chart_integrity_unavailable"
                });
        }
        catch (NpgsqlException)
        {
            return Results.Problem(
                statusCode: StatusCodes.Status503ServiceUnavailable,
                title: "The Accounting database is temporarily unavailable.",
                extensions: new Dictionary<string, object?>
                {
                    ["code"] = "accounting_database_unavailable"
                });
        }
    }
}
