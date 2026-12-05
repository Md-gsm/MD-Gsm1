using MDGsm.Api;
using System.Net.Http.Headers;
using System.Security.Principal;
using System.Security.Cryptography;
using System.Text.Json;
using Microsoft.Win32;
using Microsoft.Extensions.Hosting;
using Npgsql;
using MDGsm.Api.Security;
using MDGsm.Application.Contracts;
using MDGsm.Persons.Application;
using MDGsm.IdentityAccess.Application;
using MDGsm.IdentityAccess.Contracts;
using MDGsm.IdentityAccess.Domain;
using MDGsm.Infrastructure.IdentityAccess;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Microsoft.Extensions.Hosting.WindowsServices;
using MDGsm.Finance.Contracts;
using MDGsm.Finance.Infrastructure.Accounts;
using MDGsm.Persons.Contracts;
using MDGsm.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;
using Microsoft.AspNetCore.Diagnostics;
using Microsoft.AspNetCore.Mvc;

// O-46 binding discovery is read-only and lets Setup persist the exact
// NV public contract into the protected API configuration before the service
// starts. It does not open a TPM context or read owner authorization.
if (args.Length > 0 &&
    string.Equals(args[0], "--describe-o46-tpm-binding", StringComparison.Ordinal))
{
    if (args.Length != 1)
        throw new ArgumentException("--describe-o46-tpm-binding takes no additional arguments.");
    if (!OperatingSystem.IsWindows())
        throw new PlatformNotSupportedException("O-46 TPM binding discovery is Windows-installer-only.");

    var binding = O46TpmNvProvisioningContract.CreateDefaultBinding();
    Console.WriteLine(JsonSerializer.Serialize(new
    {
        TpmNvIndex = binding.NvIndex,
        TpmNvExpectedNameHex = binding.ExpectedNvNameHex,
        TpmNvExpectedAttributes = binding.ExpectedAttributes
    }));
    return;
}

// This one-shot path is invoked only by elevated Setup after the MDGsmApi
// service and its Service SID have been registered. OwnerAuth is retrieved
// locally through TBS and is never registered in the API Runtime container.
if (args.Length > 0 &&
    string.Equals(args[0], "--provision-o46-tpm", StringComparison.Ordinal))
{
    if (args.Length != 3)
        throw new ArgumentException("Expected InstallationId and the exact pre-authorized Setup SID.");
    if (!OperatingSystem.IsWindows())
        throw new PlatformNotSupportedException("O-46 TPM provisioning is Windows-only.");
    if (!Guid.TryParseExact(args[1], "D", out var installationId) || installationId == Guid.Empty)
        throw new ArgumentException("O-46 Setup requires a canonical non-empty InstallationId.");

    using var setupIdentity = WindowsIdentity.GetCurrent(TokenAccessLevels.Query);
    var setupSid = setupIdentity.User
        ?? throw new UnauthorizedAccessException("The O-46 Setup process has no Windows SID.");
    var expectedSetupSid = new SecurityIdentifier(args[2]);
    if (!setupSid.Equals(expectedSetupSid))
        throw new UnauthorizedAccessException("O-46 TPM provisioning must run under the exact Setup identity recorded for this installation.");
    var principal = new WindowsPrincipal(setupIdentity);
    if (!principal.IsInRole(WindowsBuiltInRole.Administrator))
        throw new UnauthorizedAccessException("O-46 TPM provisioning requires an elevated local Administrator Setup process.");

    const string o46RegistryPath = @"SOFTWARE\MD-Gsm\IdentityAccess\O46";
    using var registry = RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, RegistryView.Registry64);
    using var state = registry.OpenSubKey(o46RegistryPath, writable: true)
        ?? throw new InvalidOperationException("The installer-owned O-46 registry state was not prepared.");

    var storedInstallationId = state.GetValue("InstallationId") as string;
    var storedOperatorSid = state.GetValue("AuthorizedOperatorSid") as string;
    if (!string.Equals(storedInstallationId, installationId.ToString("D"), StringComparison.OrdinalIgnoreCase) ||
        !string.Equals(storedOperatorSid, setupSid.Value, StringComparison.Ordinal))
    {
        throw new CryptographicException("The installer-owned O-46 InstallationId or authorized Setup SID changed.");
    }

    var markerValue = state.GetValue("Provisioned");
    var provisioned = markerValue is null
        ? 0
        : Convert.ToInt32(markerValue, System.Globalization.CultureInfo.InvariantCulture);
    if (provisioned is not 0 and not 1)
        throw new InvalidDataException("The O-46 provisioning completion marker is invalid.");

    var binding = O46TpmNvProvisioningContract.CreateDefaultBinding();
    var intentStore = new O46WindowsDpapiProvisioningIntentStore(installationId, setupSid);
    using var pendingIntent = intentStore.TryLoad(binding);

    if (provisioned == 1 && pendingIntent is null)
    {
        var existingMetadataPath = Path.GetFullPath(Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
            "MD-Gsm", "IdentityAccess", "O46", "Secrets", installationId.ToString("N"),
            "tpm-auth.o46"));
        if (!File.Exists(existingMetadataPath) ||
            (File.GetAttributes(existingMetadataPath) & FileAttributes.ReparsePoint) != 0)
        {
            throw new CryptographicException("The O-46 completion marker exists but its immutable runtime metadata file is missing or unsafe.");
        }

        Console.WriteLine("O46_TPM_ALREADY_PROVISIONED");
        return;
    }

    var coordinator = new O46TpmProvisioningCoordinator(
        installationId,
        binding,
        intentStore,
        new O46WindowsTssTpmProvisioningSessionFactory(
            new O46WindowsTbsOwnerHierarchyAuthorizationSource()),
        new O46WindowsDpapiRuntimeMetadataProvisioner());

    coordinator.RunToCompletion(() =>
    {
        // This marker is committed only after final DPAPI metadata readback
        // succeeded, but before the recoverable Intent is retired. A crash
        // between this write and retirement leaves an Intent that Setup can
        // resume; a later repair never creates a second random TPM identity.
        using var marker = registry.OpenSubKey(o46RegistryPath, writable: true)
            ?? throw new InvalidOperationException("The O-46 registry state disappeared before completion.");
        if (!string.Equals(marker.GetValue("InstallationId") as string,
                installationId.ToString("D"), StringComparison.OrdinalIgnoreCase) ||
            !string.Equals(marker.GetValue("AuthorizedOperatorSid") as string,
                setupSid.Value, StringComparison.Ordinal))
        {
            throw new CryptographicException("The O-46 installer identity changed before the completion marker could be committed.");
        }
        marker.SetValue("Provisioned", 1, RegistryValueKind.DWord);
        marker.Flush();
    });

    Console.WriteLine("O46_TPM_PROVISIONING_COMPLETE");
    return;
}

var builder = WebApplication.CreateBuilder(args);
builder.Services.AddMdGsmPersistence(builder.Configuration);

// Register the O-46 endpoint lifecycle only inside the actual Windows Service process.
// This creates a protected, client-denied lifecycle reservation; it does not enable
// client connections, bootstrap dispatch, database routines, Owner binding or Runtime.
if (OperatingSystem.IsWindows() && WindowsServiceHelpers.IsWindowsService())
{
    builder.Services.AddSingleton(new O46ServiceProcessIdentity());
    if (builder.Configuration.GetValue<bool>("IdentityAccess:O46Bootstrap:EnablePipe"))
    {
        // Explicit activation is a separate deployment gate. Compose the
        // durable Journal, CNG/TPM counter and fixed PostgreSQL routine executor
        // first; the Pipe registration then verifies the exact operator SID.
        builder.Services.AddO46OwnerBootstrapApplication(builder.Configuration);
        builder.Services.AddO46OwnerBootstrapPipe(builder.Configuration);
    }
    else
    {
        builder.Services.AddHostedService<MDGsm.Api.O46PipeEndpointLifecycleService>();
    }
}

if (args.Length > 0 && string.Equals(args[0], "--provision-persons-workflow-key", StringComparison.Ordinal))
{
    if (args.Length != 3)
        throw new ArgumentException("Expected the protected key path and service name for one-time provisioning.");
    if (!OperatingSystem.IsWindows())
        throw new PlatformNotSupportedException("Persons workflow key provisioning is Windows-only.");

#pragma warning disable ASP0000 // The one-shot command exits before host startup and no provider escapes this scope.
    using (var provisioningServices = builder.Services.BuildServiceProvider())
    {
        provisioningServices.GetRequiredService<ITemporaryWorkflowKeyProvisioner>()
            .ProvisionNewKeyForService(args[1], args[2]);
    }
#pragma warning restore ASP0000
    return;
}
builder.Host.UseWindowsService(options =>
    options.ServiceName = PersonsApiServiceIdentity.ApiServiceName);
builder.Logging.ClearProviders();
builder.Logging.AddConsole();
// Windows Service console output is not a reliable diagnostic sink. Mirror
// application errors to the standard Windows Application event log.
if (OperatingSystem.IsWindows())
{
    builder.Logging.AddEventLog(settings =>
    {
        // The EventLog settings delegate is analyzed independently of the
        // outer platform guard, so guard its Windows-only properties here too.
        if (OperatingSystem.IsWindows())
        {
            settings.LogName = "Application";
            settings.SourceName = "MDGsm.Api";
        }
    });
}
builder.Services.AddProblemDetails();
builder.Services.AddExceptionHandler<ApiExceptionHandler>();
builder.Services.AddSingleton<IAccessTokenFactory, OpaqueAccessTokenFactory>();
builder.Services.AddSingleton<IPasswordHasher, PlatformPasswordHasher>();
// Construct the HMAC key lazily. The login endpoint explicitly returns 503 when
// secure server configuration is absent; the API can still expose liveness safely.
builder.Services.AddSingleton<IPrivacyDigest>(sp =>
    new HmacPrivacyDigest(sp.GetRequiredService<IConfiguration>()));
builder.Services.AddSingleton(TimeProvider.System);
builder.Services.AddScoped<LoginHandler>();
builder.Services.AddScoped<ChangeOwnPasswordHandler>();
builder.Services.AddScoped<AdminResetPasswordHandler>();
builder.Services.AddScoped<AdminSetAccountEnabledHandler>();
builder.Services.AddScoped<RequestPasswordRecoveryHandler>();
builder.Services.AddScoped<CompletePasswordRecoveryHandler>();
builder.Services.AddScoped<LogoutHandler>();
builder.Services.AddHttpContextAccessor();
builder.Services.AddScoped<IAuthenticatedActorContext, HttpAuthenticatedActorContext>();
builder.Services.AddScoped<IValidatedRequestPrincipalAccessor>(sp => sp.GetRequiredService<IAuthenticatedActorContext>());
builder.Services.AddScoped<IFinanceActorContext, AuthenticatedFinanceActorContext>();
builder.Services.AddScoped<PostgresPartyAccountProvisioner>();
builder.Services.AddScoped<IPartyMergeParticipant, PostgresPartyAccountMergeParticipant>();

// The database-backed Persons endpoints must not be added to the endpoint data
// source unless their complete persistence/authorization dependency set exists.
// The server installer intentionally starts without a database connection string;
// registering these handlers anyway makes Minimal API infer missing services as
// request parameters and can break endpoint initialization (including /health/live).
var personsPersistenceAvailable =
    builder.Services.Any(descriptor => descriptor.ServiceType == typeof(NpgsqlDataSource)) &&
    builder.Services.Any(descriptor => descriptor.ServiceType == typeof(IRolePermissionStore)) &&
    builder.Services.Any(descriptor => descriptor.ServiceType == typeof(IPartyRepository)) &&
    builder.Services.Any(descriptor => descriptor.ServiceType == typeof(IPartyResourceResolver));

var app = builder.Build();
app.UseExceptionHandler();
app.UseStatusCodePages();
app.UseMiddleware<SessionAuthenticationMiddleware>();
var logger = app.Logger;
logger.LogInformation("MD-Gsm API starting. Protected Persons requests require a validated PostgreSQL-backed session.");

app.MapGet("/health/live", () => Results.Ok(new
{
    product = "MD-Gsm",
    status = "alive",
    scope = "process-liveness-only"
}));

app.MapGet("/health/ready", async (IServiceProvider services, IConfiguration configuration, CancellationToken cancellationToken) =>
{
    if (string.IsNullOrWhiteSpace(configuration.GetConnectionString(PersistenceRegistration.ConnectionStringName)))
        return (IResult)Results.Json(new { status = "not-ready", reason = "database-not-configured" }, statusCode: StatusCodes.Status503ServiceUnavailable);

    var db = services.GetService<MdGsmDbContext>();
    if (db is null)
        return (IResult)Results.Json(new { status = "not-ready", reason = "database-service-not-registered" }, statusCode: StatusCodes.Status503ServiceUnavailable);

    try
    {
        var canConnect = await db.Database.CanConnectAsync(cancellationToken);
        return canConnect
            ? (IResult)Results.Ok(new { status = "ready", dependency = "postgresql" })
            : Results.Json(new { status = "not-ready", reason = "database-unreachable" }, statusCode: StatusCodes.Status503ServiceUnavailable);
    }
    catch (Exception ex) when (ex is not OperationCanceledException)
    {
        app.Logger.LogWarning("Database readiness check failed. ExceptionType={ExceptionType}", ex.GetType().Name);
        return (IResult)Results.Json(new { status = "not-ready", reason = "database-unreachable" }, statusCode: StatusCodes.Status503ServiceUnavailable);
    }
});

app.MapGet("/api/v1/system/info", (HttpContext context) =>
    Results.Ok(new ApiResponse<SystemInfo>(new SystemInfo("MD-Gsm", "v1", "foundation"), context.TraceIdentifier)));

app.MapPost("/api/v1/identity/login", async (
    LoginRequest request,
    HttpContext context,
    IConfiguration configuration,
    IServiceProvider services,
    CancellationToken cancellationToken) =>
{
    if (!configuration.GetValue<bool>("IdentityAccess:HttpLoginEnabled")
        || string.IsNullOrWhiteSpace(configuration.GetConnectionString(PersistenceRegistration.ConnectionStringName))
        || string.IsNullOrWhiteSpace(configuration[HmacPrivacyDigest.ConfigurationKey]))
        return Results.Json(new { error = "identity_access_not_configured" },
            statusCode: StatusCodes.Status503ServiceUnavailable);

    var digest = services.GetRequiredService<IPrivacyDigest>();
    // Never trust X-Forwarded-For or a client-provided source key here. The direct
    // peer address is transformed with the server-held HMAC key before persistence.
    var source = context.Connection.RemoteIpAddress?.ToString() ?? "unknown";
    var sourceDigest = Convert.ToHexString(digest.ComputeSha256(source));
    var outcome = await services.GetRequiredService<LoginHandler>().HandleAsync(
        new LoginCommand(request.Username, request.Password, request.ClientInstanceId,
            sourceDigest, context.TraceIdentifier), cancellationToken);

    if (!outcome.Succeeded)
    {
        if (outcome.Failure == LoginFailure.SourceRateLimited)
            return Results.Json(new { error = "login_rate_limited" },
                statusCode: StatusCodes.Status429TooManyRequests);
        if (outcome.Failure == LoginFailure.SessionCapacityReached)
            return Results.Json(new { error = "session_capacity_reached" },
                statusCode: StatusCodes.Status409Conflict);
        return Results.Json(new { error = "invalid_credentials" },
            statusCode: StatusCodes.Status401Unauthorized);
    }

    return Results.Ok(new LoginResponse(outcome.AccessToken!, outcome.LeaseExpiresAtUtc!.Value,
        outcome.MustChangePassword));
});

app.MapPost("/api/v1/identity/password/change", async (
    ChangePasswordRequest request,
    IAuthenticatedActorContext actor,
    ChangeOwnPasswordHandler handler,
    HttpContext context,
    CancellationToken cancellationToken) =>
{
    if (!PasswordPolicy.IsValidChange(request.CurrentPassword, request.NewPassword))
        return Results.BadRequest(new { error = "password_policy_failed" });

    var changed = await handler.HandleAsync(AccountId.From(actor.AccountId),
        request.CurrentPassword, request.NewPassword, context.TraceIdentifier, cancellationToken);
    return changed
        ? Results.NoContent()
        : Results.Json(new { error = "invalid_credentials" }, statusCode: StatusCodes.Status401Unauthorized);
});

// Administrative password reset is a separate, explicitly disabled-by-default
// capability. It never resets the Product Owner/SuperAdmin account; that identity
// requires the separately gated email Recovery design.
app.MapPost("/api/v1/identity/accounts/password/reset", async (
    AdminResetPasswordRequest request,
    IAuthenticatedActorContext actor,
    HttpContext context,
    IConfiguration configuration,
    IProductOwnerBindingLookup ownerBindingLookup,
    AdminResetPasswordHandler handler,
    CancellationToken cancellationToken) =>
{
    if (!configuration.GetValue<bool>("IdentityAccess:HttpAdminResetEnabled")
        || string.IsNullOrWhiteSpace(configuration.GetConnectionString(PersistenceRegistration.ConnectionStringName)))
    {
        return Results.Json(new { error = "identity_admin_reset_disabled" },
            statusCode: StatusCodes.Status503ServiceUnavailable);
    }

    if (request.AccountId == Guid.Empty)
        return Results.BadRequest(new { error = "account_id_required" });
    if (!PasswordPolicy.IsValid(request.TemporaryPassword))
        return Results.BadRequest(new { error = "password_policy_failed" });

    // The immutable Product Owner installation binding is not a role. Until
    // an authoritative binding reader is registered, administrative reset is
    // unavailable even when the feature flag is set. Never infer owner status
    // from username, email, AccountId shape or SuperAdmin role membership.
    ProductOwnerBindingLookupStatus ownerBindingStatus;
    try
    {
        ownerBindingStatus = await ownerBindingLookup.GetStatusAsync(
            AccountId.From(request.AccountId), cancellationToken);
    }
    catch (Exception exception) when (exception is not OperationCanceledException)
    {
        return Results.Json(new { error = "identity_owner_binding_unavailable" },
            statusCode: StatusCodes.Status503ServiceUnavailable);
    }

    if (ownerBindingStatus == ProductOwnerBindingLookupStatus.BoundOwner)
        return Results.StatusCode(StatusCodes.Status403Forbidden);
    if (ownerBindingStatus != ProductOwnerBindingLookupStatus.NotBound)
        return Results.Json(new { error = "identity_owner_binding_unavailable" },
            statusCode: StatusCodes.Status503ServiceUnavailable);

    var reset = await handler.HandleAsync(
        AccountId.From(actor.AccountId),
        AccountId.From(request.AccountId),
        request.TemporaryPassword,
        context.TraceIdentifier,
        cancellationToken);

    // Keep missing targets, missing permission and protected SuperAdmin targets
    // indistinguishable to the caller.
    return reset
        ? Results.NoContent()
        : Results.StatusCode(StatusCodes.Status403Forbidden);
});

app.MapPost("/api/v1/identity/accounts/status", async (
    SetAccountEnabledRequest request,
    IAuthenticatedActorContext actor,
    HttpContext context,
    IConfiguration configuration,
    IProductOwnerBindingLookup ownerBindingLookup,
    AdminSetAccountEnabledHandler handler,
    CancellationToken cancellationToken) =>
{
    if (!configuration.GetValue<bool>("IdentityAccess:HttpAccountManagementEnabled")
        || string.IsNullOrWhiteSpace(configuration.GetConnectionString(PersistenceRegistration.ConnectionStringName)))
    {
        return Results.Json(new { error = "identity_account_management_disabled" },
            statusCode: StatusCodes.Status503ServiceUnavailable);
    }

    if (request.AccountId == Guid.Empty)
        return Results.BadRequest(new { error = "account_id_required" });

    ProductOwnerBindingLookupStatus ownerBindingStatus;
    try
    {
        ownerBindingStatus = await ownerBindingLookup.GetStatusAsync(
            AccountId.From(request.AccountId), cancellationToken);
    }
    catch (Exception exception) when (exception is not OperationCanceledException)
    {
        return Results.Json(new { error = "identity_owner_binding_unavailable" },
            statusCode: StatusCodes.Status503ServiceUnavailable);
    }

    if (ownerBindingStatus == ProductOwnerBindingLookupStatus.BoundOwner)
        return Results.StatusCode(StatusCodes.Status403Forbidden);
    if (ownerBindingStatus != ProductOwnerBindingLookupStatus.NotBound)
        return Results.Json(new { error = "identity_owner_binding_unavailable" },
            statusCode: StatusCodes.Status503ServiceUnavailable);

    var changed = await handler.HandleAsync(
        AccountId.From(actor.AccountId),
        AccountId.From(request.AccountId),
        request.IsEnabled,
        context.TraceIdentifier,
        cancellationToken);

    return changed
        ? Results.NoContent()
        : Results.StatusCode(StatusCodes.Status403Forbidden);
});

// Email Recovery is disabled by default. It is limited to the immutable
// Product Owner binding; ordinary employee resets remain an authenticated
// administrative operation. The sender is the centrally-owned Google account.
app.MapPost("/api/v1/identity/recovery/request", async (
    PasswordRecoveryRequest request,
    IConfiguration configuration,
    IServiceProvider services,
    HttpContext context,
    CancellationToken cancellationToken) =>
{
    if (!configuration.GetValue<bool>("IdentityAccess:EmailRecoveryEnabled")
        || string.IsNullOrWhiteSpace(configuration.GetConnectionString(PersistenceRegistration.ConnectionStringName)))
    {
        return Results.Json(new { error = "identity_recovery_unavailable" },
            statusCode: StatusCodes.Status503ServiceUnavailable);
    }

    var sender = services.GetRequiredService<IRecoveryEmailSender>();
    if (!sender.IsAvailable)
    {
        return Results.Json(new { error = "identity_recovery_unavailable" },
            statusCode: StatusCodes.Status503ServiceUnavailable);
    }

    await services.GetRequiredService<RequestPasswordRecoveryHandler>().HandleAsync(
        request.Username, context.TraceIdentifier, cancellationToken);

    // Always return the same accepted response for unknown, unbound, disabled,
    // rate-limited and successfully emailed usernames.
    return Results.Accepted();
});

app.MapPost("/api/v1/identity/recovery/complete", async (
    CompletePasswordRecoveryRequest request,
    IConfiguration configuration,
    IServiceProvider services,
    HttpContext context,
    CancellationToken cancellationToken) =>
{
    if (!configuration.GetValue<bool>("IdentityAccess:EmailRecoveryEnabled")
        || string.IsNullOrWhiteSpace(configuration.GetConnectionString(PersistenceRegistration.ConnectionStringName)))
    {
        return Results.Json(new { error = "identity_recovery_unavailable" },
            statusCode: StatusCodes.Status503ServiceUnavailable);
    }

    var completed = await services.GetRequiredService<CompletePasswordRecoveryHandler>()
        .HandleAsync(request.Username, request.RecoveryCode, request.NewPassword,
            context.TraceIdentifier, cancellationToken);

    return completed
        ? Results.NoContent()
        : Results.BadRequest(new { error = "recovery_invalid_or_expired" });
});

app.MapPost("/api/v1/identity/heartbeat", () => Results.NoContent());

app.MapPost("/api/v1/identity/logout", async (
    HttpContext context,
    LogoutHandler handler,
    CancellationToken cancellationToken) =>
{
    var header = context.Request.Headers.Authorization.ToString();
    if (AuthenticationHeaderValue.TryParse(header, out var authorization)
        && string.Equals(authorization.Scheme, "Bearer", StringComparison.OrdinalIgnoreCase)
        && authorization.Parameter is not null)
    {
        await handler.HandleAsync(authorization.Parameter, context.TraceIdentifier, cancellationToken);
    }

    // Deliberately return the same response for unknown, expired or already-revoked tokens.
    return Results.NoContent();
});


if (personsPersistenceAvailable)
{
// Every public create path performs duplicate resolution. There is intentionally no
// lower-level HTTP route that can bypass the quick-registration decision or ForceNew validation.
app.MapPost("/api/v2/persons", async (
    QuickRegisterNaturalPartyRequest request, HttpContext context, IConfiguration configuration,
    [FromServices] NpgsqlDataSource dataSource, IAuthenticatedActorContext actor, [FromServices] IRolePermissionStore permissions,
    [FromServices] IPartyRepository parties, CancellationToken cancellationToken) =>
{
    if (!configuration.GetValue<bool>("Persons:WriteApiEnabled"))
        return (IResult)Results.Json(new { error = "persons_write_api_disabled" },
            statusCode: StatusCodes.Status503ServiceUnavailable);

    var accountId = AccountId.From(actor.AccountId);
    if (!await permissions.HasPermissionAsync(accountId, "persons.create", cancellationToken) ||
        !await permissions.HasPermissionAsync(accountId, "persons.read", cancellationToken))
        return (IResult)Results.StatusCode(StatusCodes.Status403Forbidden);
    if (!Guid.TryParse(context.Request.Headers["Idempotency-Key"].ToString(), out var operationId) ||
        operationId == Guid.Empty)
        return (IResult)Results.BadRequest(new { error = "idempotency_key_required" });

    try
    {
        var registration = PersonsRegistrationMapper.Map(request.Party);
        await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
        await using var transaction = await connection.BeginTransactionAsync(cancellationToken);
        var result = await parties.QuickRegisterNaturalAsync(
            registration, actor.AccountId.ToString("D"), operationId, request.ForceNew, request.SelectedPartyId,
            transaction, cancellationToken, request.ConfirmDistinctParty);
        await transaction.CommitAsync(cancellationToken);
        var response = PersonsRegistrationMapper.Map(result);
        return result.Created
            ? (IResult)Results.Created($"/api/v2/persons/{result.PartyId}", response)
            : (IResult)Results.Ok(response);
    }
    catch (IdempotencyKeyConflictException)
    {
        return (IResult)Results.Conflict(new { error = "idempotency_key_conflict" });
    }
    catch (DuplicatePartyIdentifierException)
    {
        return (IResult)Results.Conflict(new { error = "duplicate_party_identifier" });
    }
    catch (InvalidOperationException)
    {
        return (IResult)Results.Conflict(new { error = "quick_registration_selection_invalid" });
    }
    catch (ArgumentException)
    {
        return (IResult)Results.UnprocessableEntity(new { error = "validation_failed" });
    }
});

app.MapPost("/api/v2/persons/legal", async (
    QuickRegisterLegalPartyRequest request, HttpContext context, IConfiguration configuration,
    [FromServices] NpgsqlDataSource dataSource, IAuthenticatedActorContext actor, [FromServices] IRolePermissionStore permissions,
    [FromServices] IPartyRepository parties, CancellationToken cancellationToken) =>
{
    if (!configuration.GetValue<bool>("Persons:WriteApiEnabled"))
        return (IResult)Results.Json(new { error = "persons_write_api_disabled" },
            statusCode: StatusCodes.Status503ServiceUnavailable);

    var accountId = AccountId.From(actor.AccountId);
    if (!await permissions.HasPermissionAsync(accountId, "persons.create", cancellationToken) ||
        !await permissions.HasPermissionAsync(accountId, "persons.read", cancellationToken))
        return (IResult)Results.StatusCode(StatusCodes.Status403Forbidden);
    if (!Guid.TryParse(context.Request.Headers["Idempotency-Key"].ToString(), out var operationId) ||
        operationId == Guid.Empty)
        return (IResult)Results.BadRequest(new { error = "idempotency_key_required" });

    try
    {
        var registration = PersonsRegistrationMapper.Map(request.Party);
        await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
        await using var transaction = await connection.BeginTransactionAsync(cancellationToken);
        var result = await parties.QuickRegisterLegalAsync(
            registration, actor.AccountId.ToString("D"), operationId, request.ForceNew, request.SelectedPartyId,
            transaction, cancellationToken, request.ConfirmDistinctParty);
        await transaction.CommitAsync(cancellationToken);
        var response = PersonsRegistrationMapper.Map(result);
        return result.Created
            ? (IResult)Results.Created($"/api/v2/persons/{result.PartyId}", response)
            : (IResult)Results.Ok(response);
    }
    catch (IdempotencyKeyConflictException)
    {
        return (IResult)Results.Conflict(new { error = "idempotency_key_conflict" });
    }
    catch (DuplicatePartyIdentifierException)
    {
        return (IResult)Results.Conflict(new { error = "duplicate_party_identifier" });
    }
    catch (InvalidOperationException)
    {
        return (IResult)Results.Conflict(new { error = "quick_registration_selection_invalid" });
    }
    catch (ArgumentException)
    {
        return (IResult)Results.UnprocessableEntity(new { error = "validation_failed" });
    }
});

app.MapGet("/api/v2/persons/{partyId}", async (
    string partyId,
    bool? includeSensitive,
    [FromServices] IPartyRepository parties,
    IAuthenticatedActorContext actor,
    [FromServices] IRolePermissionStore permissions,
    [FromServices] IIdentityAccessAuthorizationContract authorization,
    [FromServices] IPartyResourceResolver resourceResolver,
    [FromServices] NpgsqlDataSource dataSource,
    CancellationToken cancellationToken) =>
{
    var accountId = AccountId.From(actor.AccountId);

    // Repair-assignment scope is not available yet. Keep Technician denied until
    // RepairOperations publishes an accepted source contract and authoritative resolver.
    if (await permissions.HasRoleAsync(accountId, RoleCatalog.Technician, cancellationToken))
        return Results.StatusCode(StatusCodes.Status403Forbidden);

    if (!Guid.TryParseExact(partyId, "D", out var partyGuid) || partyGuid == Guid.Empty)
        return Results.NotFound();

    try
    {
        await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
        await using var transaction = await connection.BeginTransactionAsync(cancellationToken);

        // Permission, active resource resolution, and materialization share one transaction.
        // IdentityAccess locks the current session/grant facts; Persons locks the exact Party row.
        var permission = await authorization.EvaluateCurrentPermissionInTransactionAsync(
            "persons.read", connection, transaction, cancellationToken);
        if (permission.Status == PermissionDecisionStatus.Unavailable)
            return Results.StatusCode(StatusCodes.Status503ServiceUnavailable);
        if (!permission.IsAllowed
            || permission.PermissionKey != "persons.read"
            || permission.ContractVersion != MDGsm.IdentityAccess.Contracts.ModuleContractVersion.Current
            || permission.PrincipalAccountId != actor.AccountId
            || permission.PrincipalSessionId != actor.SessionId
            || permission.PrincipalVersion != actor.CredentialVersion)
            return Results.StatusCode(StatusCodes.Status403Forbidden);

        var resource = await resourceResolver.ResolveAsync(
            partyGuid, connection, transaction, cancellationToken);
        if (resource.Status == PartyResourceResolutionStatus.Unavailable)
            return Results.StatusCode(StatusCodes.Status503ServiceUnavailable);
        if (resource.Status == PartyResourceResolutionStatus.Denied)
            return Results.NotFound();
        if (!resource.IsResolved || resource.ResourceId != partyGuid)
            return Results.StatusCode(StatusCodes.Status503ServiceUnavailable);

        var details = await parties.GetAsync(
            partyGuid.ToString("D"), actor.AccountId.ToString("D"),
            includeSensitive ?? false, transaction, cancellationToken);
        if (details is null)
            return Results.NotFound();

        await transaction.CommitAsync(cancellationToken);
        return Results.Ok(PersonsRegistrationMapper.Map(details));
    }
    catch (UnauthorizedAccessException)
    {
        return Results.StatusCode(StatusCodes.Status403Forbidden);
    }
    catch (NpgsqlException)
    {
        return Results.StatusCode(StatusCodes.Status503ServiceUnavailable);
    }
});

 
// Search is absent from the endpoint table unless the explicit feature flag is enabled.
// Every request still requires the current permission and durable server-side controls.
if (builder.Configuration.GetValue<bool>("Persons:SearchApiEnabled") &&
    builder.Services.Any(descriptor => descriptor.ServiceType == typeof(IPersonsSearchControl)))
{
    app.MapGet("/api/v2/persons/search", async (
        string term, int? limit, HttpContext context, IAuthenticatedActorContext actor,
        [FromServices] IRolePermissionStore permissions, [FromServices] IPartyRepository parties,
        [FromServices] IPersonsSearchControl searchControl, CancellationToken cancellationToken) =>
    {
        var accountId = AccountId.From(actor.AccountId);
        // Search is global and rowless; use the same fail-closed role scope as Party details.
        if (!await PersonsGlobalReadAuthorization.CanReadAsync(permissions, accountId, cancellationToken))
        {
            await searchControl.RecordSecurityViolationAsync(actor.AccountId.ToString("D"),
                PersonsSearchSecurityViolation.PermissionDenied, context.TraceIdentifier, cancellationToken);
            return (IResult)Results.StatusCode(StatusCodes.Status403Forbidden);
        }

        var control = await searchControl.TryConsumeAsync(actor.AccountId.ToString("D"), "persons.search", cancellationToken);
        if (!control.Allowed)
        {
            context.Response.Headers["Retry-After"] = control.RetryAfterSeconds.ToString(System.Globalization.CultureInfo.InvariantCulture);
            var error = control.Rejection == PersonsSearchControlRejection.ActorLocked
                ? "persons_search_actor_locked" : "persons_search_rate_limited";
            return (IResult)Results.Json(new { error, retryAfterSeconds = control.RetryAfterSeconds },
                statusCode: StatusCodes.Status429TooManyRequests);
        }

        try
        {
            var results = await parties.SearchAsync(term, limit ?? PartySearchLimits.MaxResults,
                actor.AccountId.ToString("D"), cancellationToken);
            // Search returns only the fields needed to identify a candidate.
            // Do not serialize the internal list DTO (roles, city, or creation timestamp).
            var items = results.Select(item => new
            {
                partyId = item.PartyId,
                partyType = item.Type.ToString(),
                displayName = item.DisplayName,
                maskedMobile = item.MaskedPrimaryMobile
            });
            return (IResult)Results.Ok(new { items, requestId = context.TraceIdentifier });
        }
        catch (ArgumentException)
        {
            return (IResult)Results.UnprocessableEntity(new { error = "persons_search_validation_failed" });
        }
    });

    app.MapPost("/api/v2/persons/search/actors/{actorId}/unlock", async (
        string actorId, AdminSearchUnlockRequest request, HttpContext context,
        IAuthenticatedActorContext admin, [FromServices] IRolePermissionStore permissions,
        [FromServices] IPersonsSearchControl searchControl, CancellationToken cancellationToken) =>
    {
        if (!Guid.TryParse(actorId, out var targetActor) || targetActor == Guid.Empty)
            return (IResult)Results.BadRequest(new { error = "actor_id_invalid" });
        var adminAccount = AccountId.From(admin.AccountId);
        if (!await permissions.HasRoleAsync(adminAccount, RoleCatalog.SuperAdmin, cancellationToken))
            return (IResult)Results.StatusCode(StatusCodes.Status403Forbidden);
        try
        {
            await searchControl.AdminUnlockAsync(targetActor.ToString("D"), admin.AccountId.ToString("D"),
                request.Reason, context.TraceIdentifier, cancellationToken);
            return (IResult)Results.NoContent();
        }
        catch (ArgumentException)
        {
            return (IResult)Results.BadRequest(new { error = "unlock_reason_invalid" });
        }
    });
}

 
if (builder.Configuration.GetValue<bool>("Persons:LifecycleApiEnabled") &&
    builder.Services.Any(descriptor => descriptor.ServiceType == typeof(IPartyLifecycleService)))
{
    static IResult MapLifecycleResult(PartyLifecycleChangeResult result) => result.Status switch
    {
        PartyLifecycleChangeStatus.Applied => Results.NoContent(),
        PartyLifecycleChangeStatus.NotFound => Results.NotFound(),
        PartyLifecycleChangeStatus.VersionConflict => Results.Conflict(new { error = "persons_lifecycle_version_conflict", currentRowVersion = result.CurrentRowVersion }),
        PartyLifecycleChangeStatus.PartyInactiveOrMerged => Results.Conflict(new { error = "persons_party_inactive_or_merged", currentRowVersion = result.CurrentRowVersion }),
        _ => Results.Conflict(new { error = "persons_lifecycle_conflict" })
    };

    app.MapPatch("/api/v2/persons/{partyId:guid}/lifecycle", async (
        Guid partyId, SetPartyActiveRequest request, HttpContext context,
        IAuthenticatedActorContext actor, [FromServices] IRolePermissionStore permissions,
        [FromServices] IPartyLifecycleService lifecycleService, CancellationToken cancellationToken) =>
    {
        if (!await permissions.HasPermissionAsync(AccountId.From(actor.AccountId), "persons.update", cancellationToken))
            return (IResult)Results.StatusCode(StatusCodes.Status403Forbidden);
        try
        {
            var result = await lifecycleService.SetPartyActiveAsync(partyId, request.IsActive,
                request.ExpectedRowVersion, actor.AccountId.ToString("D"), request.Reason, cancellationToken);
            return MapLifecycleResult(result);
        }
        catch (ArgumentException) { return Results.BadRequest(new { error = "persons_lifecycle_request_invalid" }); }
    });

    app.MapPatch("/api/v2/persons/contact-points/{contactPointId:guid}/lifecycle", async (
        Guid contactPointId, SetContactPointActiveRequest request,
        IAuthenticatedActorContext actor, [FromServices] IRolePermissionStore permissions,
        [FromServices] IPartyLifecycleService lifecycleService, CancellationToken cancellationToken) =>
    {
        if (!await permissions.HasPermissionAsync(AccountId.From(actor.AccountId), "persons.update", cancellationToken))
            return (IResult)Results.StatusCode(StatusCodes.Status403Forbidden);
        try
        {
            return MapLifecycleResult(await lifecycleService.SetContactPointActiveAsync(contactPointId, request.IsActive,
                request.ExpectedRowVersion, actor.AccountId.ToString("D"), request.Reason, cancellationToken));
        }
        catch (ArgumentException) { return Results.BadRequest(new { error = "persons_lifecycle_request_invalid" }); }
        catch (PostgresException ex) when (ex.SqlState == PostgresErrorCodes.UniqueViolation)
        { return Results.Conflict(new { error = "persons_contact_duplicate" }); }
    });

    app.MapPatch("/api/v2/persons/contact-points/{contactPointId:guid}", async (
        Guid contactPointId, UpdateContactPointRequest request,
        IAuthenticatedActorContext actor, [FromServices] IRolePermissionStore permissions,
        [FromServices] IPartyLifecycleService lifecycleService, CancellationToken cancellationToken) =>
    {
        if (!await permissions.HasPermissionAsync(AccountId.From(actor.AccountId), "persons.update", cancellationToken))
            return (IResult)Results.StatusCode(StatusCodes.Status403Forbidden);
        try
        {
            return MapLifecycleResult(await lifecycleService.UpdateContactPointValueAsync(contactPointId, request.Value,
                request.ExpectedRowVersion, actor.AccountId.ToString("D"), request.Reason, cancellationToken));
        }
        catch (ArgumentException) { return Results.BadRequest(new { error = "persons_lifecycle_request_invalid" }); }
        catch (PostgresException ex) when (ex.SqlState == PostgresErrorCodes.UniqueViolation)
        { return Results.Conflict(new { error = "persons_contact_duplicate" }); }
    });

    app.MapPatch("/api/v2/persons/addresses/{addressId:guid}/lifecycle", async (
        Guid addressId, SetAddressActiveRequest request,
        IAuthenticatedActorContext actor, [FromServices] IRolePermissionStore permissions,
        [FromServices] IPartyLifecycleService lifecycleService, CancellationToken cancellationToken) =>
    {
        if (!await permissions.HasPermissionAsync(AccountId.From(actor.AccountId), "persons.update", cancellationToken))
            return (IResult)Results.StatusCode(StatusCodes.Status403Forbidden);
        try
        {
            return MapLifecycleResult(await lifecycleService.SetAddressActiveAsync(addressId, request.IsActive,
                request.ExpectedRowVersion, actor.AccountId.ToString("D"), request.Reason, cancellationToken));
        }
        catch (ArgumentException) { return Results.BadRequest(new { error = "persons_lifecycle_request_invalid" }); }
    });

    app.MapPatch("/api/v2/persons/addresses/{addressId:guid}", async (
        Guid addressId, UpdateAddressRequest request,
        IAuthenticatedActorContext actor, [FromServices] IRolePermissionStore permissions,
        [FromServices] IPartyLifecycleService lifecycleService, CancellationToken cancellationToken) =>
    {
        if (!await permissions.HasPermissionAsync(AccountId.From(actor.AccountId), "persons.update", cancellationToken))
            return (IResult)Results.StatusCode(StatusCodes.Status403Forbidden);
        try
        {
            return MapLifecycleResult(await lifecycleService.UpdateAddressAsync(addressId, request.CountryCode,
                request.Province, request.City, request.PostalCode, request.AddressLine, request.ExpectedRowVersion,
                actor.AccountId.ToString("D"), request.Reason, cancellationToken));
        }
        catch (ArgumentException) { return Results.BadRequest(new { error = "persons_lifecycle_request_invalid" }); }
    });
}

 
if (builder.Configuration.GetValue<bool>("Persons:HistoryApiEnabled") &&
    builder.Services.Any(descriptor => descriptor.ServiceType == typeof(IPartyLifecycleHistoryReader)))
{
    app.MapGet("/api/v2/persons/{partyId:guid}/history", async (
        Guid partyId, int? limit, DateTimeOffset? beforeOccurredAtUtc, Guid? beforeHistoryId,
        IAuthenticatedActorContext actor, [FromServices] IRolePermissionStore permissions,
        [FromServices] IPartyLifecycleHistoryReader historyReader, CancellationToken cancellationToken) =>
    {
        var accountId = AccountId.From(actor.AccountId);
        if (!await permissions.HasPermissionAsync(accountId, "persons.read", cancellationToken) ||
            !await permissions.HasPermissionAsync(accountId, "persons.sensitive.read", cancellationToken))
            return (IResult)Results.StatusCode(StatusCodes.Status403Forbidden);

        if ((beforeOccurredAtUtc is null) != (beforeHistoryId is null))
            return (IResult)Results.BadRequest(new { error = "persons_history_cursor_invalid" });
        var cursor = beforeOccurredAtUtc is null
            ? null
            : new PartyLifecycleHistoryCursor(beforeOccurredAtUtc.Value, beforeHistoryId!.Value);
        try
        {
            var page = await historyReader.GetAsync(partyId, limit ?? 50, cursor,
                actor.AccountId.ToString("D"), cancellationToken);
            return (IResult)Results.Ok(page);
        }
        catch (ArgumentException)
        {
            return (IResult)Results.BadRequest(new { error = "persons_history_request_invalid" });
        }
    });
}

}

if (!personsPersistenceAvailable)
{
    app.Logger.LogInformation(
        "Database-backed Persons API routes are not registered because required persistence services are unavailable.");
}

// Promotion routes are absent unless both an explicit API flag and an approved
// encryption-key provider are supplied by the host. The repository does not invent
// or configure key custody, and the default flag is false.
var workflowPromotionApiEnabled =
    builder.Configuration.GetValue<bool>("Persons:WorkflowPromotionApiEnabled") &&
    builder.Services.Any(descriptor => descriptor.ServiceType == typeof(ITemporaryWorkflowPromotionService));

if (workflowPromotionApiEnabled)
{
    app.MapGet("/api/v2/persons/workflows/{workflowRecordId:guid}/promotion-preview", async (
        Guid workflowRecordId,
        IAuthenticatedActorContext actor,
        ITemporaryWorkflowPromotionService promotion,
        CancellationToken cancellationToken) =>
    {
        try
        {
            var preview = await promotion.PreviewAsync(
                workflowRecordId, actor.AccountId, Guid.CreateVersion7(), cancellationToken);
            return Results.Ok(preview);
        }
        catch (UnauthorizedAccessException)
        {
            return Results.StatusCode(StatusCodes.Status403Forbidden);
        }
        catch (TemporaryWorkflowOwnershipException)
        {
            return Results.NotFound();
        }
        catch (TemporaryWorkflowUnavailableException)
        {
            return Results.NotFound();
        }
        catch (TemporaryWorkflowPayloadException)
        {
            return Results.UnprocessableEntity(new { error = "temporary_workflow_payload_invalid" });
        }
    });

    app.MapPost("/api/v2/persons/workflows/{workflowRecordId:guid}/promote", async (
        Guid workflowRecordId,
        TemporaryWorkflowPromotionRequest request,
        HttpContext context,
        IAuthenticatedActorContext actor,
        ITemporaryWorkflowPromotionService promotion,
        CancellationToken cancellationToken) =>
    {
        if (!Guid.TryParse(context.Request.Headers["Idempotency-Key"].ToString(), out var operationId) ||
            operationId == Guid.Empty)
            return Results.BadRequest(new { error = "idempotency_key_required" });

        try
        {
            var result = await promotion.PromoteAsync(new TemporaryWorkflowPromotionCommand(
                workflowRecordId, operationId, actor.AccountId, request.SelectedPartyId,
                request.CreateNewParty, request.ConfirmDistinctParty, Guid.CreateVersion7()), cancellationToken);
            return Results.Ok(PersonsRegistrationMapper.Map(result));
        }
        catch (UnauthorizedAccessException)
        {
            return Results.StatusCode(StatusCodes.Status403Forbidden);
        }
        catch (TemporaryWorkflowOwnershipException)
        {
            return Results.NotFound();
        }
        catch (TemporaryWorkflowUnavailableException)
        {
            return Results.Conflict(new { error = "temporary_workflow_unavailable" });
        }
        catch (TemporaryWorkflowAlreadyPromotedException)
        {
            return Results.Conflict(new { error = "temporary_workflow_already_promoted" });
        }
        catch (TemporaryWorkflowPayloadException)
        {
            return Results.UnprocessableEntity(new { error = "temporary_workflow_payload_invalid" });
        }
        catch (IdempotencyKeyConflictException)
        {
            return Results.Conflict(new { error = "idempotency_key_conflict" });
        }
        catch (DuplicatePartyIdentifierException)
        {
            return Results.Conflict(new { error = "duplicate_party_identifier" });
        }
        catch (ArgumentException)
        {
            return Results.UnprocessableEntity(new { error = "validation_failed" });
        }
    });
}

app.Lifetime.ApplicationStopped.Register(() => logger.LogInformation("MD-Gsm API stopped."));
app.Run();

public sealed record SystemInfo(string Product, string ApiVersion, string ReleaseStage);

public sealed class ApiExceptionHandler(ILogger<ApiExceptionHandler> logger) : IExceptionHandler
{
    public async ValueTask<bool> TryHandleAsync(HttpContext httpContext, Exception exception, CancellationToken cancellationToken)
    {
        var requestId = httpContext.TraceIdentifier;
        logger.LogError("Unhandled API exception. RequestId={RequestId}; ExceptionType={ExceptionType}; HResult={HResult}; StackTrace={StackTrace}", requestId, exception.GetType().FullName, exception.HResult, exception.StackTrace);
        httpContext.Response.StatusCode = StatusCodes.Status500InternalServerError;
        httpContext.Response.ContentType = "application/problem+json";
        var problem = new ProblemDetails
        {
            Type = "about:blank",
            Title = "An unexpected error occurred.",
            Status = StatusCodes.Status500InternalServerError,
            Instance = httpContext.Request.Path
        };
        problem.Extensions["requestId"] = requestId;
        await httpContext.Response.WriteAsJsonAsync(problem, cancellationToken);
        return true;
    }
}

public partial class Program;

public sealed record AdminSearchUnlockRequest(string Reason);

public sealed record SetPartyActiveRequest(bool IsActive, long ExpectedRowVersion, string Reason);
public sealed record SetContactPointActiveRequest(bool IsActive, long ExpectedRowVersion, string Reason);
public sealed record UpdateContactPointRequest(string Value, long ExpectedRowVersion, string Reason);
public sealed record SetAddressActiveRequest(bool IsActive, long ExpectedRowVersion, string Reason);
public sealed record UpdateAddressRequest(string CountryCode, string Province, string City, string PostalCode, string AddressLine, long ExpectedRowVersion, string Reason);

/// <summary>
/// Central authorization rule for global/rowless Party reads. Technician access is
/// denied until the API can enforce authoritative repair-assignment row scope.
/// </summary>
internal static class PersonsGlobalReadAuthorization
{
    public static async Task<bool> CanReadAsync(
        IRolePermissionStore permissions,
        AccountId accountId,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(permissions);

        if (await permissions.HasRoleAsync(accountId, RoleCatalog.Technician, cancellationToken))
            return false;

        return await permissions.HasPermissionAsync(accountId, "persons.read", cancellationToken);
    }
}

