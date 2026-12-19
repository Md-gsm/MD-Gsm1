using System.Security.Claims;
using System.Text.Json;
using MDGsm.Api.Security;
using MDGsm.IdentityAccess.Application;
using MDGsm.IdentityAccess.Contracts;
using MDGsm.IdentityAccess.Domain;
using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

public sealed class SessionAuthenticationMiddlewareTests
{
    private static readonly Guid TrustedAccount = Guid.Parse("01936f3e-7b2a-7abc-8def-0123456789ab");
    private static readonly Guid TrustedSession = Guid.Parse("01936f3e-7b2a-7abc-8def-0123456789ac");

    [Fact]
    public async Task Access_context_reports_a_stable_error_when_session_middleware_dependencies_are_missing()
    {
        var services = new ServiceCollection().BuildServiceProvider();
        var context = CreateContext(services, "/api/v1/identity/access-context");
        context.Request.Headers.Authorization = "Bearer " + new string('A', 43);

        var called = false;
        await new SessionAuthenticationMiddleware(_ =>
        {
            called = true;
            return Task.CompletedTask;
        }).InvokeAsync(context);

        Assert.False(called);
        Assert.Equal(StatusCodes.Status503ServiceUnavailable, context.Response.StatusCode);
        context.Response.Body.Position = 0;
        using var payload = await JsonDocument.ParseAsync(context.Response.Body);
        Assert.Equal(
            "identity_session_dependencies_unavailable",
            payload.RootElement.GetProperty("error").GetString());
    }

    [Fact]
    public async Task Installs_only_database_resolved_actor_and_renews_valid_session()
    {
        var resolver = new StubResolver(new ValidatedSessionIdentity(AccountId.From(TrustedAccount), 7, false, TrustedSession));
        var sessions = new StubSessions(true);
        var services = CreateServices(resolver, sessions);
        var context = CreateContext(services, "/api/v2/persons/" + Guid.NewGuid().ToString("D"));
        context.Request.Headers.Authorization = "Bearer " + new string('A', 43);
        context.Request.Headers["X-Actor-Id"] = Guid.NewGuid().ToString("D");
        var called = false;
        var middleware = new SessionAuthenticationMiddleware(_ => { called = true; return Task.CompletedTask; });

        await middleware.InvokeAsync(context);

        Assert.True(called);
        Assert.Equal(TrustedAccount.ToString("D"), context.User.FindFirstValue(ClaimTypes.NameIdentifier));
        Assert.Equal("MDGsm.Session", context.User.Identity?.AuthenticationType);
        Assert.Equal(TrustedSession.ToString("D"), context.User.FindFirstValue("mdgsm:session_id"));
        Assert.Equal("7", context.User.FindFirstValue("mdgsm:credential_version"));
        Assert.NotNull(context.User.FindFirstValue("mdgsm:authenticated_at_utc"));
        Assert.Equal(7L, sessions.LastCredentialVersion);
        Assert.Equal(32, resolver.LastDigestLength);
        Assert.Equal(0, sessions.HeartbeatCalls);
        Assert.Equal(1, sessions.ActivityCalls);
    }

    [Fact]
    public async Task Background_heartbeat_renews_transport_lease_without_touching_user_activity()
    {
        var resolver = new StubResolver(new ValidatedSessionIdentity(AccountId.From(TrustedAccount), 7, false, TrustedSession));
        var sessions = new StubSessions(true);
        var context = CreateContext(CreateServices(resolver, sessions), "/api/v1/identity/heartbeat");
        context.Request.Headers.Authorization = "Bearer " + new string('A', 43);
        var called = false;

        await new SessionAuthenticationMiddleware(_ => { called = true; return Task.CompletedTask; }).InvokeAsync(context);

        Assert.True(called);
        Assert.Equal(1, sessions.HeartbeatCalls);
        Assert.Equal(0, sessions.ActivityCalls);
        Assert.True(context.Response.Headers.TryGetValue(
            IdentityAccessHttpHeaders.SessionLeaseExpiresAtUtc, out var leaseHeader));
        Assert.True(DateTimeOffset.TryParse(
            leaseHeader.ToString(),
            System.Globalization.CultureInfo.InvariantCulture,
            System.Globalization.DateTimeStyles.RoundtripKind,
            out var leaseExpiry));
        Assert.True(leaseExpiry > DateTimeOffset.UtcNow);
    }

    [Theory]
    [InlineData("/api/v1/identity/accounts/password/reset")]
    [InlineData("/api/v1/identity/accounts/status")]
    public async Task Account_management_routes_reject_missing_bearer_tokens(string path)
    {
        var context = CreateContext(new ServiceCollection().BuildServiceProvider(), path);
        var called = false;

        await new SessionAuthenticationMiddleware(_ =>
        {
            called = true;
            return Task.CompletedTask;
        }).InvokeAsync(context);

        Assert.False(called);
        Assert.Equal(StatusCodes.Status401Unauthorized, context.Response.StatusCode);
    }

    [Theory]
    [InlineData("/api/v1/identity/accounts/password/reset", "IdentityAccess:HttpAdminResetEnabled")]
    [InlineData("/api/v1/identity/accounts/status", "IdentityAccess:HttpAccountManagementEnabled")]
    public async Task Disabled_account_management_feature_reaches_endpoint_gate_without_session(
        string path, string featureKey)
    {
        var configuration = new ConfigurationBuilder()
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                [featureKey] = "false",
                ["ConnectionStrings:MDGsmDatabase"] = "Host=127.0.0.1;Database=disposable"
            })
            .Build();
        var services = new ServiceCollection();
        services.AddSingleton<IConfiguration>(configuration);
        var context = CreateContext(services.BuildServiceProvider(), path);
        var called = false;

        await new SessionAuthenticationMiddleware(_ =>
        {
            called = true;
            return Task.CompletedTask;
        }).InvokeAsync(context);

        Assert.True(called);
        Assert.Equal(StatusCodes.Status200OK, context.Response.StatusCode);
        Assert.False(context.User.Identity?.IsAuthenticated ?? false);
    }

    [Theory]
    [InlineData("/api/v1/identity/accounts/password/reset", "IdentityAccess:HttpAdminResetEnabled")]
    [InlineData("/api/v1/identity/accounts/status", "IdentityAccess:HttpAccountManagementEnabled")]
    public async Task Enabled_account_management_feature_still_requires_a_live_session(
        string path, string featureKey)
    {
        var configuration = new ConfigurationBuilder()
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                [featureKey] = "true",
                ["ConnectionStrings:MDGsmDatabase"] = "Host=127.0.0.1;Database=disposable"
            })
            .Build();
        var services = new ServiceCollection();
        services.AddSingleton<IConfiguration>(configuration);
        var context = CreateContext(services.BuildServiceProvider(), path);
        var called = false;

        await new SessionAuthenticationMiddleware(_ =>
        {
            called = true;
            return Task.CompletedTask;
        }).InvokeAsync(context);

        Assert.False(called);
        Assert.Equal(StatusCodes.Status401Unauthorized, context.Response.StatusCode);
    }

    [Fact]
    public async Task Unknown_account_management_path_remains_protected_when_features_are_disabled()
    {
        var configuration = new ConfigurationBuilder()
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["IdentityAccess:HttpAdminResetEnabled"] = "false",
                ["IdentityAccess:HttpAccountManagementEnabled"] = "false",
                ["ConnectionStrings:MDGsmDatabase"] = "Host=127.0.0.1;Database=disposable"
            })
            .Build();
        var services = new ServiceCollection();
        services.AddSingleton<IConfiguration>(configuration);
        var context = CreateContext(services.BuildServiceProvider(), "/api/v1/identity/accounts/unknown");
        var called = false;

        await new SessionAuthenticationMiddleware(_ =>
        {
            called = true;
            return Task.CompletedTask;
        }).InvokeAsync(context);

        Assert.False(called);
        Assert.Equal(StatusCodes.Status401Unauthorized, context.Response.StatusCode);
    }

    [Fact]
    public async Task Account_management_route_installs_only_the_database_resolved_actor()
    {
        var resolver = new StubResolver(
            new ValidatedSessionIdentity(AccountId.From(TrustedAccount), 7, false, TrustedSession));
        var sessions = new StubSessions(true);
        var context = CreateContext(
            CreateServices(resolver, sessions),
            "/api/v1/identity/accounts/status");
        context.Request.Headers.Authorization = "Bearer " + new string('A', 43);
        context.Request.Headers["X-Actor-Id"] = Guid.NewGuid().ToString("D");
        var called = false;

        await new SessionAuthenticationMiddleware(_ =>
        {
            called = true;
            return Task.CompletedTask;
        }).InvokeAsync(context);

        Assert.True(called);
        Assert.Equal(TrustedAccount.ToString("D"),
            context.User.FindFirstValue(ClaimTypes.NameIdentifier));
        Assert.Equal("MDGsm.Session", context.User.Identity?.AuthenticationType);
        Assert.Equal(1, sessions.ActivityCalls);
    }

    [Fact]
    public async Task Password_change_only_session_cannot_manage_other_accounts()
    {
        var resolver = new StubResolver(
            new ValidatedSessionIdentity(AccountId.From(TrustedAccount), 7, true, TrustedSession));
        var sessions = new StubSessions(true);
        var context = CreateContext(
            CreateServices(resolver, sessions),
            "/api/v1/identity/accounts/status");
        context.Request.Headers.Authorization = "Bearer " + new string('A', 43);
        var called = false;

        await new SessionAuthenticationMiddleware(_ =>
        {
            called = true;
            return Task.CompletedTask;
        }).InvokeAsync(context);

        Assert.False(called);
        Assert.Equal(StatusCodes.Status403Forbidden, context.Response.StatusCode);
        Assert.Equal(0, sessions.ActivityCalls);
    }

    [Fact]
    public async Task Rejects_token_when_database_has_no_matching_live_session()
    {
        var context = CreateContext(CreateServices(new StubResolver(null), new StubSessions(false)), "/api/v2/persons/123");
        context.Request.Headers.Authorization = "Bearer " + new string('A', 43);
        var called = false;
        await new SessionAuthenticationMiddleware(_ => { called = true; return Task.CompletedTask; }).InvokeAsync(context);
        Assert.False(called);
        Assert.Equal(StatusCodes.Status401Unauthorized, context.Response.StatusCode);
    }

    [Fact]
    public async Task Rejects_session_when_lease_renewal_fails()
    {
        var resolver = new StubResolver(new ValidatedSessionIdentity(AccountId.From(TrustedAccount), 7, false, TrustedSession));
        var context = CreateContext(CreateServices(resolver, new StubSessions(false)), "/api/v2/persons/123");
        context.Request.Headers.Authorization = "Bearer " + new string('A', 43);
        var called = false;
        await new SessionAuthenticationMiddleware(_ => { called = true; return Task.CompletedTask; }).InvokeAsync(context);
        Assert.False(called);
        Assert.Equal(StatusCodes.Status401Unauthorized, context.Response.StatusCode);
    }

    [Fact]
    public async Task Rejects_missing_bearer_token()
    {
        var context = CreateContext(CreateServices(new StubResolver(null), new StubSessions(false)), "/api/v2/persons/123");
        await new SessionAuthenticationMiddleware(_ => Task.CompletedTask).InvokeAsync(context);
        Assert.Equal(StatusCodes.Status401Unauthorized, context.Response.StatusCode);
    }

    [Fact]
    public async Task Fails_closed_with_service_unavailable_when_session_services_are_not_registered()
    {
        var context = CreateContext(new ServiceCollection().BuildServiceProvider(), "/api/v2/persons/123");
        context.Request.Headers.Authorization = "Bearer " + new string('A', 43);
        await new SessionAuthenticationMiddleware(_ => Task.CompletedTask).InvokeAsync(context);
        Assert.Equal(StatusCodes.Status503ServiceUnavailable, context.Response.StatusCode);
    }

    [Fact]
    public async Task Does_not_authenticate_public_health_routes()
    {
        var context = CreateContext(new ServiceCollection().BuildServiceProvider(), "/health/live");
        var called = false;
        await new SessionAuthenticationMiddleware(_ => { called = true; return Task.CompletedTask; }).InvokeAsync(context);
        Assert.True(called);
        Assert.False(context.User.Identity?.IsAuthenticated ?? false);
    }

    private static ServiceProvider CreateServices(StubResolver resolver, StubSessions sessions)
    {
        var services = new ServiceCollection();
        services.AddSingleton<IAccessTokenFactory, StubTokenFactory>();
        services.AddSingleton<ISessionIdentityResolver>(resolver);
        services.AddSingleton<ISessionStore>(sessions);
        services.AddSingleton<ISystemPolicyStore, StubPolicyStore>();
        services.AddSingleton<IDatabaseClock, StubDatabaseClock>();
        return services.BuildServiceProvider();
    }

    private static DefaultHttpContext CreateContext(IServiceProvider services, string path)
    {
        var context = new DefaultHttpContext { RequestServices = services };
        context.Request.Path = path;
        context.Response.Body = new MemoryStream();
        return context;
    }

    private sealed class StubTokenFactory : IAccessTokenFactory
    {
        public string CreateOpaqueToken() => new('A', 43);
        public byte[] ComputeDigest(string token) => new byte[32];
    }

    private sealed class StubResolver(ValidatedSessionIdentity? result) : ISessionIdentityResolver
    {
        public int LastDigestLength { get; private set; }
        public Task<ValidatedSessionIdentity?> ResolveAsync(byte[] tokenDigest, DateTimeOffset now, CancellationToken ct)
        {
            LastDigestLength = tokenDigest.Length;
            return Task.FromResult(result);
        }
    }

    private sealed class StubSessions(bool heartbeatResult) : ISessionStore
    {
        public int HeartbeatCalls { get; private set; }
        public int ActivityCalls { get; private set; }
        public long LastCredentialVersion { get; private set; }
        public Task<bool> HasActiveSessionAsync(AccountId id, DateTimeOffset now, CancellationToken ct) => Task.FromResult(false);
        public Task<int> CountDistinctActiveAccountsAsync(DateTimeOffset now, CancellationToken ct) => Task.FromResult(0);
        public Task CreateAsync(AccountId id, byte[] tokenDigest, long credentialVersion, Guid clientInstanceId, DateTimeOffset createdAt, DateTimeOffset leaseExpiresAt, CancellationToken ct) => Task.CompletedTask;
        public Task RevokeAllForAccountAsync(AccountId id, DateTimeOffset now, string reason, CancellationToken ct) => Task.CompletedTask;
        public Task<bool> TryHeartbeatAsync(byte[] tokenDigest, long credentialVersion, DateTimeOffset now, DateTimeOffset newLeaseExpiry, CancellationToken ct)
        {
            HeartbeatCalls++;
            LastCredentialVersion = credentialVersion;
            return Task.FromResult(heartbeatResult);
        }
        public Task<bool> TryRecordActivityAsync(byte[] tokenDigest, long credentialVersion, DateTimeOffset now, DateTimeOffset newLeaseExpiry, CancellationToken ct)
        {
            ActivityCalls++;
            LastCredentialVersion = credentialVersion;
            return Task.FromResult(heartbeatResult);
        }
        public Task<bool> RevokeByDigestAsync(byte[] tokenDigest, DateTimeOffset now, string reason, CancellationToken ct) => Task.FromResult(false);
    }

    private sealed class StubDatabaseClock : IDatabaseClock
    {
        public Task<DateTimeOffset> GetUtcNowAsync(CancellationToken ct) => Task.FromResult(DateTimeOffset.UtcNow);
    }

    private sealed class StubPolicyStore : ISystemPolicyStore
    {
        public Task<SessionPolicy> GetSessionPolicyAsync(CancellationToken ct) => Task.FromResult(SessionPolicy.Initial);
    }
}
