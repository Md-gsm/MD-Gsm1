using MDGsm.AuditSecurity.Application;
using MDGsm.AuditSecurity.Contracts;
using MDGsm.AuditSecurity.Domain;
using Microsoft.AspNetCore.Http;
using Npgsql;

namespace MDGsm.Api.AuditSecurity;

public static class AuditSecurityIngestionEndpoints
{
    public static WebApplication MapAuditSecurityIngestion(this WebApplication app)
    {
        ArgumentNullException.ThrowIfNull(app);
        var configuration = app.Services.GetRequiredService<IConfiguration>();
        if (!configuration.GetValue<bool>("AuditSecurity:Ingestion:Enabled"))
            return app;

        app.MapPost(
            AuditSecurityMachineAuthenticationMiddleware.IngestionPath,
            HandleAsync);
        return app;
    }

    private static async Task<IResult> HandleAsync(
        AuditEventSubmission submission,
        HttpContext context,
        IAuditEventIngestionContract ingestion,
        ILoggerFactory loggerFactory,
        CancellationToken cancellationToken)
    {
        if (!context.Items.TryGetValue(
                AuditSecurityMachineAuthenticationMiddleware.AuthenticatedItemKey, out var authenticated)
            || authenticated is not true)
            return Results.Unauthorized();

        if (context.Request.ContentLength is > 64 * 1024)
            return Results.StatusCode(StatusCodes.Status413PayloadTooLarge);

        try
        {
            var receipt = await ingestion.AppendAsync(submission, cancellationToken);
            return Results.Ok(receipt);
        }
        catch (AuditEventConflictException)
        {
            return Results.Conflict(new { error = "audit_event_id_conflict" });
        }
        catch (AuditEventMetadataRejectedException)
        {
            return Results.UnprocessableEntity(new { error = "audit_event_metadata_rejected" });
        }
        catch (NotSupportedException)
        {
            return Results.StatusCode(StatusCodes.Status415UnsupportedMediaType);
        }
        catch (ArgumentException)
        {
            return Results.UnprocessableEntity(new { error = "audit_event_invalid" });
        }
        catch (NpgsqlException)
        {
            return Results.StatusCode(StatusCodes.Status503ServiceUnavailable);
        }
        catch (InvalidOperationException)
        {
            return Results.StatusCode(StatusCodes.Status503ServiceUnavailable);
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            throw;
        }
        catch (Exception exception)
        {
            loggerFactory.CreateLogger("MDGsm.AuditSecurity.Ingestion")
                .LogError(
                    "AuditSecurity ingestion failed with unhandled exception type {ExceptionType}.",
                    exception.GetType().Name);
            return Results.StatusCode(StatusCodes.Status503ServiceUnavailable);
        }
    }
}
