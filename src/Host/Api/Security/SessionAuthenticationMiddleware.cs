using System.Net.Http.Headers;
using System.Security.Claims;
using MDGsm.IdentityAccess.Application;
using MDGsm.IdentityAccess.Contracts;
using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Configuration;

namespace MDGsm.Api.Security;

/// <summary>
/// Authenticates protected API requests using only an opaque Bearer token.
/// The token is digested and resolved against PostgreSQL; client-supplied actor IDs are ignored.
/// Sessions requiring a password change are restricted to the password-change endpoint.
/// </summary>
public sealed class SessionAuthenticationMiddleware(
    RequestDelegate next,
    ILogger<SessionAuthenticationMiddleware>? logger = null)
{
    private readonly ILogger<SessionAuthenticationMiddleware>? _logger = logger;
    private const string SessionAuthenticationType = "MDGsm.Session";
    private const string PersonsPrefix = "/api/v2/persons";
    private const string AccountsPrefix = "/api/v1/identity/accounts";
    private const string OwnerAdministrationPrefix = "/api/v1/identity/owner";
    private const string PasswordChangePath = "/api/v1/identity/password/change";
    private const string HeartbeatPath = "/api/v1/identity/heartbeat";
    private const string AccessContextPath = "/api/v1/identity/access-context";
    private const string AccountingPrefix = "/api/v1/accounting";

    public async Task InvokeAsync(HttpContext context)
    {
        var isPersonsRequest = context.Request.Path.StartsWithSegments(PersonsPrefix, StringComparison.OrdinalIgnoreCase);
        var isAccountManagementRequest = context.Request.Path.StartsWithSegments(AccountsPrefix, StringComparison.OrdinalIgnoreCase);
        var isOwnerAdministrationRequest = context.Request.Path.StartsWithSegments(OwnerAdministrationPrefix, StringComparison.OrdinalIgnoreCase);
        var isPasswordChangeRequest = string.Equals(context.Request.Path.Value, PasswordChangePath, StringComparison.OrdinalIgnoreCase);
        var isHeartbeatRequest = string.Equals(context.Request.Path.Value, HeartbeatPath, StringComparison.OrdinalIgnoreCase);
        var isAccessContextRequest = context.Request.Path.StartsWithSegments(AccessContextPath, StringComparison.OrdinalIgnoreCase);
        var isAccountingRequest = context.Request.Path.StartsWithSegments(AccountingPrefix, StringComparison.OrdinalIgnoreCase);
        if (!isPersonsRequest && !isAccountManagementRequest && !isOwnerAdministrationRequest && !isPasswordChangeRequest && !isHeartbeatRequest && !isAccessContextRequest && !isAccountingRequest)
        {
            await next(context);
            return;
        }

        // Preserve the endpoint's explicit disabled-by-default contract. A route
        // whose feature flag is off (or whose persistence connection is absent)
        // performs no operation and returns 503 itself; it need not authenticate
        // a session first. Once enabled, the route is protected by this middleware
        // exactly like every other account-management action.
        if (isAccountManagementRequest && IsAccountManagementFeatureDisabled(context))
        {
            await next(context);
            return;
        }

        var header = context.Request.Headers.Authorization.ToString();
        if (!AuthenticationHeaderValue.TryParse(header, out var authorization)
            || !string.Equals(authorization.Scheme, "Bearer", StringComparison.OrdinalIgnoreCase)
            || !IsOpaqueTokenShape(authorization.Parameter))
        {
            await Unauthorized(context);
            return;
        }

        var tokenFactory = context.RequestServices.GetService<IAccessTokenFactory>();
        var resolver = context.RequestServices.GetService<ISessionIdentityResolver>();
        var sessions = context.RequestServices.GetService<ISessionStore>();
        var policies = context.RequestServices.GetService<ISystemPolicyStore>();
        var databaseClock = context.RequestServices.GetService<IDatabaseClock>();
        if (tokenFactory is null || resolver is null || sessions is null || policies is null || databaseClock is null)
        {
            _logger?.LogError(
                "IdentityAccess session middleware dependencies unavailable; TokenFactoryRegistered={TokenFactoryRegistered}; SessionResolverRegistered={SessionResolverRegistered}; SessionStoreRegistered={SessionStoreRegistered}; PolicyStoreRegistered={PolicyStoreRegistered}; DatabaseClockRegistered={DatabaseClockRegistered}.",
                tokenFactory is not null,
                resolver is not null,
                sessions is not null,
                policies is not null,
                databaseClock is not null);
            context.Response.StatusCode = StatusCodes.Status503ServiceUnavailable;
            await context.Response.WriteAsJsonAsync(
                new { error = "identity_session_dependencies_unavailable" },
                context.RequestAborted);
            return;
        }

        var now = await databaseClock.GetUtcNowAsync(context.RequestAborted);
        var digest = tokenFactory.ComputeDigest(authorization.Parameter!);
        if (digest is not { Length: 32 })
        {
            await Unauthorized(context);
            return;
        }

        var identity = await resolver.ResolveAsync(digest, now, context.RequestAborted);
        if (identity is null)
        {
            await Unauthorized(context);
            return;
        }

        if (identity.MustChangePassword && !isPasswordChangeRequest)
        {
            context.Response.StatusCode = StatusCodes.Status403Forbidden;
            await context.Response.WriteAsJsonAsync(
                new { error = "password_change_required" }, context.RequestAborted);
            return;
        }

        if (identity.SessionId == Guid.Empty || identity.CredentialVersion <= 0)
        {
            await Unauthorized(context);
            return;
        }

        var policy = (await policies.GetSessionPolicyAsync(context.RequestAborted)).Validate();
        // Background heartbeat refreshes only the transport lease. A user-initiated
        // protected request records activity separately, so idle heartbeats cannot keep a
        // session alive indefinitely.
        var newLeaseExpiresAtUtc = now.Add(policy.LeaseDuration);
        var renewed = isHeartbeatRequest
            ? await sessions.TryHeartbeatAsync(
                digest, identity.CredentialVersion, now, newLeaseExpiresAtUtc, context.RequestAborted)
            : await sessions.TryRecordActivityAsync(
                digest, identity.CredentialVersion, now, newLeaseExpiresAtUtc, context.RequestAborted);
        if (!renewed)
        {
            await Unauthorized(context);
            return;
        }

        // Send the database-generated expiry so Desktop never guesses or hard-codes
        // the technical lease duration. Heartbeat does not update LastSeen/user activity.
        if (isHeartbeatRequest)
        {
            context.Response.Headers[IdentityAccessHttpHeaders.SessionLeaseExpiresAtUtc] =
                newLeaseExpiresAtUtc.ToString("O", System.Globalization.CultureInfo.InvariantCulture);
        }

        var accountId = identity.AccountId.Value.ToString("D");
        var claims = new[]
        {
            new Claim(ClaimTypes.NameIdentifier, accountId),
            new Claim("sub", accountId),
            new Claim("mdgsm:session_id", identity.SessionId.ToString("D")),
            new Claim("mdgsm:credential_version", identity.CredentialVersion.ToString(System.Globalization.CultureInfo.InvariantCulture)),
            new Claim("mdgsm:authenticated_at_utc", now.ToUniversalTime().ToString("O", System.Globalization.CultureInfo.InvariantCulture))
        };
        context.User = new ClaimsPrincipal(new ClaimsIdentity(claims, SessionAuthenticationType));
        await next(context);
    }

    private static bool IsAccountManagementFeatureDisabled(HttpContext context)
    {
        var path = context.Request.Path.Value;
        var featureKey = string.Equals(
            path, "/api/v1/identity/accounts/password/reset", StringComparison.OrdinalIgnoreCase)
            ? "IdentityAccess:HttpAdminResetEnabled"
            : string.Equals(
                path, "/api/v1/identity/accounts/status", StringComparison.OrdinalIgnoreCase)
                ? "IdentityAccess:HttpAccountManagementEnabled"
                : null;

        if (featureKey is null)
            return false; // Unknown account paths remain protected.

        var configuration = context.RequestServices.GetService<IConfiguration>();
        if (configuration is null)
            return false; // Missing configuration never weakens authentication.

        return !configuration.GetValue<bool>(featureKey) ||
               string.IsNullOrWhiteSpace(configuration.GetConnectionString("MDGsmDatabase"));
    }

    private static bool IsOpaqueTokenShape(string? token)
    {
        if (token is null || token.Length != 43) return false;
        foreach (var c in token)
            if (!(c is >= 'A' and <= 'Z' or >= 'a' and <= 'z' or >= '0' and <= '9' or '-' or '_'))
                return false;
        return true;
    }

    private static Task Unauthorized(HttpContext context)
    {
        context.Response.StatusCode = StatusCodes.Status401Unauthorized;
        context.Response.Headers.WWWAuthenticate = "Bearer";
        return context.Response.WriteAsJsonAsync(new { error = "unauthorized" }, context.RequestAborted);
    }
}
