using System.Security.Cryptography;
using MDGsm.Api.Security;
using MDGsm.IdentityAccess.Application;
using MDGsm.IdentityAccess.Contracts;
using Npgsql;

namespace MDGsm.Api;

/// <summary>
/// Thin HTTP adapter for IdentityAccess offline Owner recovery. Business rules live
/// in Application handlers and PostgreSQL access is isolated behind an Infrastructure port.
/// </summary>
public static class OwnerOfflineRecoveryEndpoints
{
    private const string SupportPublicKeysConfigurationPath = "IdentityAccess:SupportRecovery:PublicKeys";

    public static IEndpointRouteBuilder MapOwnerOfflineRecoveryEndpoints(
        this IEndpointRouteBuilder endpoints)
    {
        ArgumentNullException.ThrowIfNull(endpoints);

        endpoints.MapGet(
            "/api/v1/identity/owner/recovery-key/status",
            ReadOwnerRecoveryKeyStatusAsync);
        endpoints.MapPost(
            "/api/v1/identity/owner/recovery-key/enroll",
            EnrollOwnerRecoveryKeyAsync);
        endpoints.MapPost(
            "/api/v1/identity/recovery/support/request",
            IssueSupportRecoveryRequestAsync);
        endpoints.MapPost(
            "/api/v1/identity/recovery/offline/complete",
            CompleteOfflineOwnerRecoveryAsync);

        return endpoints;
    }

    private static async Task<IResult> ReadOwnerRecoveryKeyStatusAsync(
        IAuthenticatedActorContext actor,
        GetOwnerOfflineRecoveryKeyStatusHandler handler,
        CancellationToken cancellationToken)
    {
        try
        {
            var registered = await handler.HandleAsync(
                actor.AccountId, actor.SessionId, actor.CredentialVersion, cancellationToken);
            return Results.Ok(new OwnerOfflineRecoveryKeyStatusResponse(registered));
        }
        catch (NpgsqlException)
        {
            return Results.Json(new { error = "owner_recovery_status_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
    }

    private static async Task<IResult> EnrollOwnerRecoveryKeyAsync(
        OwnerOfflineRecoveryKeyEnrollmentRequest request,
        IAuthenticatedActorContext actor,
        EnrollOwnerOfflineRecoveryKeyHandler handler,
        CancellationToken cancellationToken)
    {
        try
        {
            var enrolled = await handler.HandleAsync(
                actor.AccountId,
                actor.SessionId,
                actor.CredentialVersion,
                request.RecoveryKey,
                cancellationToken);
            return enrolled
                ? Results.NoContent()
                : Results.Conflict(new { error = "owner_recovery_key_already_registered_or_not_authorized" });
        }
        catch (NpgsqlException)
        {
            return Results.Json(new { error = "owner_recovery_enrollment_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
    }

    private static async Task<IResult> IssueSupportRecoveryRequestAsync(
        OwnerSupportRecoveryRequestInput request,
        IssueOwnerSupportRecoveryRequestHandler handler,
        HttpContext context,
        CancellationToken cancellationToken)
    {
        try
        {
            var result = await handler.HandleAsync(
                request.Username,
                context.Connection.RemoteIpAddress?.ToString(),
                context.TraceIdentifier,
                cancellationToken);
            return Results.Accepted(value: result);
        }
        catch (OwnerRecoveryRateLimitException)
        {
            return Results.Json(new { error = "owner_support_recovery_rate_limited" },
                statusCode: StatusCodes.Status429TooManyRequests);
        }
        catch (NpgsqlException)
        {
            return Results.Json(new { error = "owner_support_recovery_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
        catch (InvalidOperationException)
        {
            return Results.Json(new { error = "owner_support_recovery_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
    }

    private static async Task<IResult> CompleteOfflineOwnerRecoveryAsync(
        CompleteOfflineOwnerRecoveryRequest request,
        IConfiguration configuration,
        CompleteOwnerOfflineRecoveryHandler handler,
        HttpContext context,
        CancellationToken cancellationToken)
    {
        var trustedKeys = configuration
            .GetSection(SupportPublicKeysConfigurationPath)
            .Get<Dictionary<string, string>>()
            ?? new Dictionary<string, string>(StringComparer.Ordinal);

        try
        {
            var completed = await handler.HandleAsync(
                request.Username,
                request.Proof,
                request.NewPassword,
                context.Connection.RemoteIpAddress?.ToString(),
                context.TraceIdentifier,
                trustedKeys,
                cancellationToken);

            return completed
                ? Results.NoContent()
                : Results.BadRequest(new { error = "recovery_invalid_or_expired" });
        }
        catch (OwnerRecoveryRateLimitException)
        {
            return Results.Json(new { error = "owner_offline_recovery_rate_limited" },
                statusCode: StatusCodes.Status429TooManyRequests);
        }
        catch (NpgsqlException)
        {
            return Results.Json(new { error = "owner_offline_recovery_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
        catch (CryptographicException)
        {
            return Results.Json(new { error = "owner_offline_recovery_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
        catch (InvalidOperationException)
        {
            return Results.Json(new { error = "owner_offline_recovery_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
    }
}
