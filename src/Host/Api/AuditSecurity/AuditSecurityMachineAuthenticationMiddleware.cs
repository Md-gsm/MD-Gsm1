using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Http.Features;

namespace MDGsm.Api.AuditSecurity;

/// <summary>
/// The audit machine endpoint is not a user-session endpoint. It requires direct HTTPS
/// encryption and the exact pinned Audit delivery client certificate before request-body
/// processing. All other API paths pass through unchanged.
/// </summary>
public sealed class AuditSecurityMachineAuthenticationMiddleware(
    RequestDelegate next,
    IConfiguration configuration,
    ILogger<AuditSecurityMachineAuthenticationMiddleware> logger)
{
    public const string AuthenticatedItemKey = "MDGsm.AuditSecurity.MachineAuthenticated";
    public const string IngestionPath = "/api/v1/audit/events";
    private const long MaximumRequestBodyBytes = 64 * 1024;

    public async Task InvokeAsync(HttpContext context)
    {
        if (!string.Equals(
            context.Request.Path.Value, IngestionPath, StringComparison.OrdinalIgnoreCase))
        {
            await next(context);
            return;
        }

        if (!configuration.GetValue<bool>("AuditSecurity:Ingestion:Enabled"))
        {
            await next(context);
            return;
        }

        var bodySize = context.Features.Get<IHttpMaxRequestBodySizeFeature>();
        if (bodySize is { IsReadOnly: false })
            bodySize.MaxRequestBodySize = MaximumRequestBodyBytes;

        if (context.Request.ContentLength is > MaximumRequestBodyBytes
            || !context.Request.IsHttps
            || !context.Connection.IsEncrypted)
        {
            await RejectAsync(context, "machine_authentication_required");
            return;
        }

        var certificate = await context.Connection.GetClientCertificateAsync(
            context.RequestAborted);
        var valid = AuditSecurityClientCertificateValidator.ValidateClientCertificate(
            certificate,
            null,
            System.Net.Security.SslPolicyErrors.None,
            configuration["AuditSecurity:MutualTls:ClientCertificateThumbprint"],
            configuration["AuditSecurity:MutualTls:RootCaThumbprint"]);
        if (!valid)
        {
            logger.LogWarning(
                "Rejected AuditSecurity ingestion request without the pinned machine client certificate.");
            await RejectAsync(context, "machine_authentication_required");
            return;
        }

        context.Items[AuthenticatedItemKey] = true;
        await next(context);
    }

    private static async Task RejectAsync(HttpContext context, string code)
    {
        context.Response.StatusCode = StatusCodes.Status401Unauthorized;
        context.Response.Headers.WWWAuthenticate = "TLS-Client-Certificate";
        await context.Response.WriteAsJsonAsync(
            new { error = code }, context.RequestAborted);
    }
}
