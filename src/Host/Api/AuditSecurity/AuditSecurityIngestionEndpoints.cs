using MDGsm.AuditSecurity.Application;
using MDGsm.AuditSecurity.Contracts;
using MDGsm.AuditSecurity.Domain;
using Microsoft.AspNetCore.Http;
using Npgsql;
using System.Text.Json;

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
        HttpContext context,
        IAuditEventIngestionContract ingestion,
        ILoggerFactory loggerFactory,
        CancellationToken cancellationToken)
    {
        // Authenticate before reading or deserializing the payload. Minimal API's automatic
        // [FromBody] binding runs before the handler and would parse an unauthenticated body.
        if (!context.Items.TryGetValue(
                AuditSecurityMachineAuthenticationMiddleware.AuthenticatedItemKey, out var authenticated)
            || authenticated is not true)
            return Results.Unauthorized();

        if (context.Request.ContentLength is > 64 * 1024)
            return Results.StatusCode(StatusCodes.Status413PayloadTooLarge);
        if (!context.Request.HasJsonContentType())
            return Results.StatusCode(StatusCodes.Status415UnsupportedMediaType);

        AuditEventSubmission? submission;
        try
        {
            submission = await context.Request.ReadFromJsonAsync<AuditEventSubmission>(
                cancellationToken: cancellationToken);
        }
        catch (JsonException)
        {
            return Results.BadRequest(new { error = "audit_event_invalid_json" });
        }
        catch (NotSupportedException)
        {
            return Results.StatusCode(StatusCodes.Status415UnsupportedMediaType);
        }

        if (submission is null)
            return Results.BadRequest(new { error = "audit_event_body_required" });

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
