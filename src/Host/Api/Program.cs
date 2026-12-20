using MDGsm.Api;
using System.Net;
using System.Net.Http.Headers;
using System.Security.Cryptography.X509Certificates;
using Microsoft.AspNetCore.Server.Kestrel.Https;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging;
using Npgsql;
using MDGsm.Api.Security;
using MDGsm.Api.AuditSecurity;
using MDGsm.Application.Contracts;
using MDGsm.Persons.Application;
using MDGsm.IdentityAccess.Application;
using MDGsm.IdentityAccess.Contracts;
using MDGsm.IdentityAccess.Domain;
using MDGsm.Infrastructure.IdentityAccess;
using System.Text.Json;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Microsoft.Extensions.Hosting.WindowsServices;
using MDGsm.Finance.Contracts;
using MDGsm.Finance.Infrastructure.Accounts;
using MDGsm.Persons.Contracts;
using MDGsm.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;
using Microsoft.AspNetCore.Diagnostics;
using Microsoft.AspNetCore.Mvc;

// One-time provisioning command executed by the installer under LocalSystem.
// It creates or validates the exact installation-scoped Software KSP key pair,
// a DPAPI-protected rollbackable software counter baseline, and the final
// DPAPI-protected profile marker. Repair validates rather than rotates/resets.
if (args.Length > 0 &&
    string.Equals(args[0], "--provision-o46-software-security-profile", StringComparison.Ordinal))
{
    if (!OperatingSystem.IsWindows())
        throw new PlatformNotSupportedException("O-46 Software KSP security-profile provisioning is Windows-only.");
    if (args.Length != 3 ||
        !Guid.TryParseExact(args[1], "D", out var softwareInstallationId) ||
        softwareInstallationId == Guid.Empty)
        throw new ArgumentException("Expected InstallationId and the exact MDGsmApi Service SID.");

    var softwareServiceSid = new System.Security.Principal.SecurityIdentifier(args[2]);
    var softwareJournalDirectory = Path.GetFullPath(Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
        "MD-Gsm", "IdentityAccess", "O46", "Journal", softwareInstallationId.ToString("N")));
    var softwareDirectoryPolicy = new O46WindowsJournalDirectoryPolicy(softwareServiceSid);
    var softwareProfile = O46WindowsSecurityProfileStore.ProvisionNewSoftwareKspProfile(
        softwareJournalDirectory, softwareInstallationId, softwareServiceSid, softwareDirectoryPolicy);
    Console.WriteLine("O46_SECURITY_PROFILE=SOFTWARE_KSP_ROLLBACKABLE");
    Console.WriteLine("O46_INSTALLATION_ID=" + softwareProfile.InstallationId.ToString("D"));
    Console.WriteLine("O46_PROFILE_FILE=" + Path.Combine(softwareJournalDirectory, O46WindowsSecurityProfileStore.FileName));
    return;
}

// Read-only validation of the persisted O-46 security profile. Repair never
// chooses a new profile and never provisions/replaces existing key or counter state.
if (args.Length > 0 &&
    string.Equals(args[0], "--validate-o46-security-profile", StringComparison.Ordinal))
{
    if (!OperatingSystem.IsWindows())
        throw new PlatformNotSupportedException("O-46 security-profile validation is Windows-only.");
    if (args.Length != 3)
        throw new ArgumentException("Expected InstallationId and the exact MDGsmApi Service SID.");

    var profile = O46TpmProvisioningCli.ValidateExisting(args[1], args[2]);
    Console.WriteLine("O46_SECURITY_PROFILE=" + profile.Kind);
    Console.WriteLine("O46_INSTALLATION_ID=" + profile.InstallationId.ToString("D"));
    return;
}

// Creates or verifies the protected, installer-owned Central Setup lifecycle
// state. This command never resets an existing receipt or advances its stage.
if (args.Length > 0 &&
    string.Equals(args[0], "--initialize-central-setup-state", StringComparison.Ordinal))
{
    if (!OperatingSystem.IsWindows())
        throw new PlatformNotSupportedException("Central Setup lifecycle state provisioning is Windows-only.");
    if (args.Length != 3)
        throw new ArgumentException("Expected the persisted UUIDv7 InstallationId and original Setup SID.");
    var outcome = O46CentralSetupStateProvisioner.Initialize(args[1], args[2]);
    Console.WriteLine("O46_SETUP_STATE=" + outcome);
    Console.WriteLine("O46_INSTALLATION_ID=" + args[1]);
    return;
}

// O-46 binding discovery is read-only and lets Setup persist the exact
// TPM NV public contract before the Windows API service is started. No TPM
// private authorization material is opened or emitted by this command.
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

// Setup chooses the provider once and stores an immutable DPAPI selection
// record before it creates any machine key, TPM object or counter baseline.
if (args.Length > 0 &&
    string.Equals(args[0], "--select-o46-security-profile", StringComparison.Ordinal))
{
    if (!OperatingSystem.IsWindows())
        throw new PlatformNotSupportedException("O-46 profile selection is Windows-only.");
    if (args.Length != 4)
        throw new ArgumentException("Expected InstallationId, exact MDGsmApi Service SID and proposed profile kind.");

    var selectedProfile = O46TpmProvisioningCli.SelectProfile(args[1], args[2], args[3]);
    var selectedMarker = selectedProfile.Kind == O46SecurityProfileKind.SoftwareKsp
        ? "O46_SECURITY_PROFILE=SOFTWARE_KSP_ROLLBACKABLE"
        : "O46_SECURITY_PROFILE=HARDWARE_PCP_TPM";
    Console.WriteLine(selectedMarker);
    Console.WriteLine("O46_INSTALLATION_ID=" + selectedProfile.InstallationId.ToString("D"));
    return;
}

if (args.Length > 0 &&
    string.Equals(args[0], "--provision-o46-tpm", StringComparison.Ordinal))
{
    if (args.Length != 3)
        throw new ArgumentException("Expected InstallationId and the exact pre-authorized Setup SID.");
    if (!OperatingSystem.IsWindows())
        throw new PlatformNotSupportedException("O-46 TPM provisioning is Windows-only.");

    var hardwareProfile = O46TpmProvisioningCli.Provision(args[1], args[2]);
    Console.WriteLine("O46_SECURITY_PROFILE=HARDWARE_PCP_TPM");
    Console.WriteLine("O46_INSTALLATION_ID=" + hardwareProfile.InstallationId.ToString("D"));
    return;
}

var builder = WebApplication.CreateBuilder(args);

// The central installer writes this machine-local, non-secret endpoint configuration.
// It is not shipped in the application package and contains no private key material.
var networkSettingsPath = Path.Combine(
    Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
    "MD-Gsm", "Network", "api-network.json");
builder.Configuration.AddJsonFile(networkSettingsPath, optional: true, reloadOnChange: false);

// The support verification key ring is public material. It is installed machine-locally
// from the separately provisioned Support Recovery tool; no private signing key is
// shipped with MD-Gsm or written to this file.
var supportRecoveryPublicKeysPath = Path.Combine(
    Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
    "MD-Gsm", "IdentityAccess", "SupportRecovery", "public-keys.json");
builder.Configuration.AddJsonFile(supportRecoveryPublicKeysPath, optional: true, reloadOnChange: false);

X509Certificate2? apiTlsCertificate = null;
var networkMode = builder.Configuration["Network:Mode"];
var auditSecurityIngestionEnabled =
    builder.Configuration.GetValue<bool>("AuditSecurity:Ingestion:Enabled");
var auditSecurityOutboxWorkerEnabled =
    builder.Configuration.GetValue<bool>("AuditSecurity:OutboxWorker:Enabled");
var isLocalWorkflowKeyProvisioningCommand =
    args.Length > 0 &&
    string.Equals(args[0], "--provision-persons-workflow-key", StringComparison.Ordinal);

// Production must prove that HTTPS settings came from the installer-owned
// machine-local file itself. A Network__Mode environment variable or another
// generic configuration provider must never substitute for this trust anchor.
var hasMachineLocalHttpsNetworkConfiguration = false;
if (File.Exists(networkSettingsPath))
{
    using var machineNetworkDocument = JsonDocument.Parse(File.ReadAllText(networkSettingsPath));
    var machineNetworkRoot = machineNetworkDocument.RootElement;
    if (machineNetworkRoot.ValueKind == JsonValueKind.Object &&
        machineNetworkRoot.TryGetProperty("Network", out var machineNetwork) &&
        machineNetwork.ValueKind == JsonValueKind.Object &&
        machineNetwork.TryGetProperty("Mode", out var machineMode) &&
        machineMode.ValueKind == JsonValueKind.String &&
        string.Equals(machineMode.GetString(), "Https", StringComparison.OrdinalIgnoreCase) &&
        machineNetwork.TryGetProperty("BindAddress", out var machineBindAddress) &&
        machineBindAddress.ValueKind == JsonValueKind.String &&
        !string.IsNullOrWhiteSpace(machineBindAddress.GetString()) &&
        machineNetwork.TryGetProperty("Port", out var machinePort) &&
        machinePort.TryGetInt32(out var machineHttpsPort) &&
        machineHttpsPort is >= 1024 and <= 65535 &&
        machineNetwork.TryGetProperty("ServerName", out var machineServerName) &&
        machineServerName.ValueKind == JsonValueKind.String &&
        !string.IsNullOrWhiteSpace(machineServerName.GetString()) &&
        machineNetwork.TryGetProperty("CertificateThumbprint", out var machineCertificateThumbprint) &&
        machineCertificateThumbprint.ValueKind == JsonValueKind.String &&
        !string.IsNullOrWhiteSpace(machineCertificateThumbprint.GetString()) &&
        machineNetwork.TryGetProperty("RootCaThumbprint", out var machineRootCaThumbprint) &&
        machineRootCaThumbprint.ValueKind == JsonValueKind.String &&
        !string.IsNullOrWhiteSpace(machineRootCaThumbprint.GetString()) &&
        machineNetwork.TryGetProperty("ApiBaseUrl", out var machineApiBaseUrl) &&
        machineApiBaseUrl.ValueKind == JsonValueKind.String &&
        !string.IsNullOrWhiteSpace(machineApiBaseUrl.GetString()))
    {
        hasMachineLocalHttpsNetworkConfiguration = true;
    }
}

if (builder.Environment.IsProduction() &&
    !isLocalWorkflowKeyProvisioningCommand &&
    (!hasMachineLocalHttpsNetworkConfiguration ||
     !string.Equals(networkMode, "Https", StringComparison.OrdinalIgnoreCase)))
{
    throw new InvalidOperationException(
        "Production API startup requires the machine-local HTTPS network configuration; refusing an HTTP fallback.");
}
if (!isLocalWorkflowKeyProvisioningCommand &&
    string.Equals(networkMode, "Https", StringComparison.OrdinalIgnoreCase))
{
    if (!OperatingSystem.IsWindows())
        throw new PlatformNotSupportedException("The machine certificate-store API listener is Windows-only.");

    var bindAddressText = builder.Configuration["Network:BindAddress"];
    if (!IPAddress.TryParse(bindAddressText, out var bindAddress) ||
        bindAddress.AddressFamily != System.Net.Sockets.AddressFamily.InterNetwork)
        throw new InvalidOperationException("The configured API HTTPS bind address is invalid.");

    if (!int.TryParse(builder.Configuration["Network:Port"], out var httpsPort) ||
        httpsPort is < 1024 or > 65535)
        throw new InvalidOperationException("The configured API HTTPS port is invalid.");

    var thumbprint = builder.Configuration["Network:CertificateThumbprint"];
    var rootThumbprint = builder.Configuration["Network:RootCaThumbprint"];
    var serverName = builder.Configuration["Network:ServerName"];
    var selectedCertificate = ApiTlsCertificateLoader.LoadFromLocalMachine(
        thumbprint ?? string.Empty,
        rootThumbprint ?? string.Empty,
        serverName ?? string.Empty,
        bindAddress.ToString());
    apiTlsCertificate = selectedCertificate;

    // Listen() defines the only endpoint in central-server mode. The production
    // loopback HTTP Urls setting is therefore not also exposed as a downgrade path.
    builder.WebHost.ConfigureKestrel(options =>
        options.Listen(bindAddress, httpsPort, listenOptions =>
            listenOptions.UseHttps(httpsOptions =>
            {
                httpsOptions.ServerCertificate = selectedCertificate;
                if (auditSecurityIngestionEnabled)
                {
                    httpsOptions.ClientCertificateMode = ClientCertificateMode.AllowCertificate;
                    httpsOptions.ClientCertificateValidation = (certificate, chain, errors) =>
                        AuditSecurityClientCertificateValidator.ValidateClientCertificate(
                            certificate,
                            chain,
                            errors,
                            builder.Configuration["AuditSecurity:MutualTls:ClientCertificateSha256Fingerprint"],
                            builder.Configuration["AuditSecurity:MutualTls:RootCaSha256Fingerprint"]);
                }
            })));
}
else if (!isLocalWorkflowKeyProvisioningCommand && !string.IsNullOrWhiteSpace(networkMode))
{
    throw new InvalidOperationException("The configured API network mode is unsupported; refusing to start an unverified listener.");
}

// The one-shot DPAPI key command only needs the Persons key provisioner. On a
// fresh install the database connection file is not created until PostgreSQL
// provisioning runs later, so do not load or register database services here.
if (isLocalWorkflowKeyProvisioningCommand)
{
    builder.Services.AddMdGsmPersistence(builder.Configuration);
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

// For the real API process, the protected provider must be added before
// AddMdGsmPersistence because that registration reads the connection string
// immediately to decide whether to register the DbContext and adapters.
var protectedDatabaseConnectionFile = builder.Configuration["Database:ProtectedConnectionFile"];
if (!string.IsNullOrWhiteSpace(protectedDatabaseConnectionFile))
{
    builder.Configuration.AddProtectedDatabaseConnectionString(protectedDatabaseConnectionFile);
}

if (auditSecurityIngestionEnabled)
{
    if (!OperatingSystem.IsWindows())
        throw new PlatformNotSupportedException("AuditSecurity central ingestion is Windows-service-only.");
    var protectedAuditIngestionConnectionFile =
        builder.Configuration[ProtectedAuditLedgerIngestionConnectionStringConfiguration.ProtectedFileConfigurationKey];
    if (string.IsNullOrWhiteSpace(protectedAuditIngestionConnectionFile))
        throw new InvalidOperationException(
            "AuditSecurity ingestion is enabled but its protected central connection file is not configured.");
    builder.Configuration.AddProtectedAuditLedgerIngestionConnectionString(
        protectedAuditIngestionConnectionFile);
}

if (auditSecurityOutboxWorkerEnabled)
{
    if (!OperatingSystem.IsWindows())
        throw new PlatformNotSupportedException("The protected AuditSecurity Outbox worker is Windows-service-only.");
    var protectedAuditWorkerConnectionFile =
        builder.Configuration[ProtectedAuditOutboxWorkerConnectionStringConfiguration.ProtectedFileConfigurationKey];
    if (string.IsNullOrWhiteSpace(protectedAuditWorkerConnectionFile))
        throw new InvalidOperationException(
            "AuditSecurity Outbox worker is enabled but its protected worker connection file is not configured.");
    builder.Configuration.AddProtectedAuditOutboxWorkerConnectionString(
        protectedAuditWorkerConnectionFile);
}

var protectedIdentityAccessPrivacyHmacKeyFile =
    builder.Configuration[ProtectedIdentityAccessPrivacyHmacKeyConfiguration.ProtectedFileConfigurationKey];
if (OperatingSystem.IsWindows() &&
    !string.IsNullOrWhiteSpace(protectedIdentityAccessPrivacyHmacKeyFile))
{
    // Windows central installs use the machine-protected file, added after
    // appsettings/environment providers so the DPAPI value is authoritative.
    // Other deployment platforms use their external secret store/environment
    // provider; Production readiness still requires a valid 256-bit HMAC key.
    builder.Configuration.AddProtectedIdentityAccessPrivacyHmacKey(
        protectedIdentityAccessPrivacyHmacKeyFile);
}

builder.Services.AddMdGsmPersistence(builder.Configuration);
builder.Services.AddAuditSecurityIngestion(builder.Configuration);
builder.Services.AddAuditSecurityOutboxWorker(builder.Configuration);
builder.Host.UseWindowsService(options =>
    options.ServiceName = PersonsApiServiceIdentity.ApiServiceName);

// Register O-46 only inside the real Windows Service process. The default
// path creates a client-denied lifecycle reservation; the active one-time
// bootstrap Pipe additionally requires an explicit deployment flag and the
// complete protected TPM/Journal/DB composition.
if (OperatingSystem.IsWindows() && WindowsServiceHelpers.IsWindowsService())
{
    builder.Services.AddSingleton(new O46ServiceProcessIdentity());
    builder.Services.AddHostedService<O46SetupCompletionNetworkReevaluationHostedService>();
    if (builder.Configuration.GetValue<bool>("IdentityAccess:O46Bootstrap:EnablePipe"))
    {
        builder.Services.AddO46OwnerBootstrapApplication(builder.Configuration);
        builder.Services.AddO46OwnerBootstrapPipe(builder.Configuration);
    }
    else
    {
        builder.Services.AddHostedService<MDGsm.Api.O46PipeEndpointLifecycleService>();
    }
}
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
builder.Services.AddScoped<GetOwnerOfflineRecoveryKeyStatusHandler>();
builder.Services.AddScoped<EnrollOwnerOfflineRecoveryKeyHandler>();
builder.Services.AddScoped<IssueOwnerSupportRecoveryRequestHandler>();
builder.Services.AddScoped<CompleteOwnerOfflineRecoveryHandler>();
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
if (apiTlsCertificate is not null)
    app.Lifetime.ApplicationStopped.Register(apiTlsCertificate.Dispose);
app.UseExceptionHandler();
app.UseStatusCodePages();
if (auditSecurityIngestionEnabled)
    app.UseMiddleware<AuditSecurityMachineAuthenticationMiddleware>();
app.UseMiddleware<SessionAuthenticationMiddleware>();
if (builder.Services.Any(descriptor => descriptor.ServiceType == typeof(NpgsqlDataSource)))
{
    app.MapIdentityAccessOwnerAdministration();
    app.MapOwnerOfflineRecoveryEndpoints();
}
var logger = app.Logger;
logger.LogInformation("MD-Gsm API starting. Protected Persons requests require a validated PostgreSQL-backed session.");

app.MapGet("/health/live", () => Results.Ok(new
{
    product = "MD-Gsm",
    status = "alive",
    scope = "process-liveness-only"
}));

app.MapAuditSecurityIngestion();

app.MapGet("/health/ready", async (IServiceProvider services, IConfiguration configuration, CancellationToken cancellationToken) =>
{
    if (string.IsNullOrWhiteSpace(configuration.GetConnectionString(PersistenceRegistration.ConnectionStringName)))
        return (IResult)Results.Json(new { status = "not-ready", reason = "database-not-configured" }, statusCode: StatusCodes.Status503ServiceUnavailable);

    var dataSource = services.GetService<NpgsqlDataSource>();
    if (dataSource is null)
        return (IResult)Results.Json(new { status = "not-ready", reason = "database-service-not-registered" }, statusCode: StatusCodes.Status503ServiceUnavailable);

    try
    {
        await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
        await using var command = new NpgsqlCommand(
            "SELECT session_user, current_user, current_database(), current_setting('server_version_num')::integer, host(inet_server_addr())",
            connection);
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            return (IResult)Results.Json(new { status = "not-ready", reason = "database-identity-unverified" }, statusCode: StatusCodes.Status503ServiceUnavailable);

        var sessionLogin = reader.GetString(0);
        var effectiveRole = reader.GetString(1);
        var databaseName = reader.GetString(2);
        var serverVersion = reader.GetInt32(3);
        var serverAddress = reader.IsDBNull(4) ? string.Empty : reader.GetString(4);
        var expectedLogin = configuration["Database:ExpectedRuntimeLogin"] ?? "mdgsm_api_runtime";
        var expectedDatabase = configuration["Database:ExpectedDatabaseName"] ?? "mdgsm";
        var expectedMajor = configuration.GetValue<int?>("Database:ExpectedPostgreSqlMajor") ?? 18;
        var serverMajor = serverVersion / 10000;
        // PostgreSQL may report an IPv4 loopback peer as an IPv4-mapped IPv6 address
        // depending on the listener/socket family. Normalize mapped addresses before
        // enforcing the loopback-only runtime database boundary.
        var isLoopback = System.Net.IPAddress.TryParse(serverAddress, out var parsedServerAddress)
            && System.Net.IPAddress.IsLoopback(parsedServerAddress.IsIPv4MappedToIPv6
                ? parsedServerAddress.MapToIPv4()
                : parsedServerAddress);

        if (!string.Equals(sessionLogin, expectedLogin, StringComparison.Ordinal)
            || !string.Equals(effectiveRole, expectedLogin, StringComparison.Ordinal)
            || !string.Equals(databaseName, expectedDatabase, StringComparison.Ordinal)
            || serverMajor != expectedMajor
            || !isLoopback)
        {
            app.Logger.LogWarning(
                "Database readiness identity check failed. LoginMatches={LoginMatches}; RoleMatches={RoleMatches}; DatabaseMatches={DatabaseMatches}; MajorMatches={MajorMatches}; Loopback={Loopback}",
                string.Equals(sessionLogin, expectedLogin, StringComparison.Ordinal),
                string.Equals(effectiveRole, expectedLogin, StringComparison.Ordinal),
                string.Equals(databaseName, expectedDatabase, StringComparison.Ordinal),
                serverMajor == expectedMajor,
                isLoopback);
            app.Logger.LogWarning("Database readiness server address reported by PostgreSQL: {ServerAddress}",
                string.IsNullOrWhiteSpace(serverAddress) ? "(null)" : serverAddress);
            return (IResult)Results.Json(new { status = "not-ready", reason = "database-identity-mismatch" }, statusCode: StatusCodes.Status503ServiceUnavailable);
        }

        var identityAccessLoginEnabled =
            configuration.GetValue<bool>("IdentityAccess:HttpLoginEnabled");
        if (app.Environment.IsProduction() && !identityAccessLoginEnabled)
        {
            app.Logger.LogError(
                "IdentityAccess HTTP Login is disabled in Production; refusing to report API readiness.");
            return (IResult)Results.Json(
                new { status = "not-ready", reason = "identityaccess-login-disabled" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }

        if (identityAccessLoginEnabled)
        {
            try
            {
                _ = services.GetRequiredService<IPrivacyDigest>();
            }
            catch (Exception exception)
            {
                app.Logger.LogError(
                    "IdentityAccess privacy HMAC key is unavailable. ExceptionType={ExceptionType}",
                    exception.GetType().Name);
                return (IResult)Results.Json(
                    new { status = "not-ready", reason = "identityaccess-privacy-key-unavailable" },
                    statusCode: StatusCodes.Status503ServiceUnavailable);
            }
        }

        return Results.Ok(new
        {
            status = "ready",
            dependency = "postgresql",
            serverMajor,
            identity = "verified",
            identityAccess = identityAccessLoginEnabled ? "ready" : "not-required"
        });
    }
    catch (Exception ex) when (ex is not OperationCanceledException)
    {
        app.Logger.LogWarning("Database readiness check failed. ExceptionType={ExceptionType}", ex.GetType().Name);
        return (IResult)Results.Json(new { status = "not-ready", reason = "database-unreachable" }, statusCode: StatusCodes.Status503ServiceUnavailable);
    }
});

app.MapGet("/api/v1/system/info", (HttpContext context) =>
    Results.Ok(new ApiResponse<SystemInfo>(new SystemInfo("MD-Gsm", "v1", "foundation"), context.TraceIdentifier)));

app.MapGet("/api/v1/identity/access-context", async (
    IIdentityAccessAuthorizationContract authorization,
    ILogger<Program> logger,
    CancellationToken cancellationToken) =>
{
    var principal = await authorization.ResolveCurrentPrincipalAsync(cancellationToken);
    if (principal.Status == PrincipalDecisionStatus.Unauthenticated)
        return Results.Unauthorized();
    if (!principal.IsAuthenticated)
    {
        logger.LogWarning(
            "IdentityAccess access-context unavailable; PrincipalStatus={PrincipalStatus}; ReasonCode={ReasonCode}.",
            principal.Status, principal.ReasonCode);
        return Results.Json(
            new { error = "identity_access_principal_unavailable" },
            statusCode: StatusCodes.Status503ServiceUnavailable);
    }

    var owner = await authorization.ResolveCurrentProductOwnerAuthorityAsync(cancellationToken);
    if (owner.Status == ProductOwnerAuthorityStatus.Unavailable)
    {
        logger.LogWarning(
            "IdentityAccess access-context unavailable; OwnerStatus={OwnerStatus}; ReasonCode={ReasonCode}; PrincipalStatus={PrincipalStatus}.",
            owner.Status, owner.ReasonCode, principal.Status);
        return Results.Json(
            new { error = "identity_owner_binding_unavailable" },
            statusCode: StatusCodes.Status503ServiceUnavailable);
    }

    if (owner.PrincipalAccountId != principal.AccountId
        || owner.PrincipalSessionId != principal.SessionId
        || owner.ContractVersion != MDGsm.IdentityAccess.Contracts.ModuleContractVersion.Current)
    {
        logger.LogWarning(
            "IdentityAccess access-context unavailable; PrincipalMatch={PrincipalMatch}; SessionMatch={SessionMatch}; ContractMatch={ContractMatch}.",
            owner.PrincipalAccountId == principal.AccountId,
            owner.PrincipalSessionId == principal.SessionId,
            owner.ContractVersion == MDGsm.IdentityAccess.Contracts.ModuleContractVersion.Current);
        return Results.Json(
            new { error = "identity_access_context_mismatch" },
            statusCode: StatusCodes.Status503ServiceUnavailable);
    }

    return Results.Ok(owner);
});

app.MapGet("/api/v1/identity/access-context/permissions", async (
    IIdentityAccessAuthorizationContract authorization,
    IAuthenticatedActorContext actor,
    NpgsqlDataSource dataSource,
    CancellationToken cancellationToken) =>
{
    var principal = await authorization.ResolveCurrentPrincipalAsync(cancellationToken);
    if (!principal.IsAuthenticated
        || principal.AccountId != actor.AccountId
        || principal.SessionId != actor.SessionId
        || principal.PrincipalVersion != actor.CredentialVersion)
        return Results.Unauthorized();

    var owner = await authorization.ResolveCurrentProductOwnerAuthorityAsync(cancellationToken);
    if (owner.Status == ProductOwnerAuthorityStatus.Unavailable
        || owner.PrincipalAccountId != actor.AccountId
        || owner.PrincipalSessionId != actor.SessionId
        || owner.ContractVersion != MDGsm.IdentityAccess.Contracts.ModuleContractVersion.Current)
        return Results.Json(new { error = "identity_access_permission_context_unavailable" },
            statusCode: StatusCodes.Status503ServiceUnavailable);

    try
    {
        await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
        await using var command = new NpgsqlCommand(
            "SELECT permission_key FROM identity.list_live_account_permissions(@account, @session, @credential_version);",
            connection);
        command.Parameters.AddWithValue("account", actor.AccountId);
        command.Parameters.AddWithValue("session", actor.SessionId);
        command.Parameters.AddWithValue("credential_version", actor.CredentialVersion);
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        var permissionKeys = new List<string>();
        while (await reader.ReadAsync(cancellationToken))
            permissionKeys.Add(reader.GetString(0));

        return Results.Ok(new IdentityAccessPermissionContext(
            actor.AccountId,
            actor.SessionId,
            actor.CredentialVersion,
            owner.IsBoundOwner,
            MDGsm.IdentityAccess.Contracts.ModuleContractVersion.Current,
            permissionKeys));
    }
    catch (NpgsqlException)
    {
        return Results.Json(new { error = "identity_access_permission_context_unavailable" },
            statusCode: StatusCodes.Status503ServiceUnavailable);
    }
});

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
        || string.IsNullOrWhiteSpace(configuration.GetConnectionString(PersistenceRegistration.ConnectionStringName))
        || string.IsNullOrWhiteSpace(configuration[HmacPrivacyDigest.ConfigurationKey]))
    {
        return Results.Json(new { error = "identity_recovery_unavailable" },
            statusCode: StatusCodes.Status503ServiceUnavailable);
    }

    var sender = services.GetRequiredService<IRecoveryEmailSender>();
    var recoveryDigest = services.GetRequiredService<IRecoveryCodeDigest>();
    if (!sender.IsAvailable || !recoveryDigest.IsAvailable)
    {
        return Results.Json(new { error = "identity_recovery_unavailable" },
            statusCode: StatusCodes.Status503ServiceUnavailable);
    }

    var source = context.Connection.RemoteIpAddress?.ToString() ?? "unknown";
    byte[] sourceDigest;
    try
    {
        sourceDigest = services.GetRequiredService<IPrivacyDigest>().ComputeSha256(source);
    }
    catch (InvalidOperationException)
    {
        return Results.Json(new { error = "identity_recovery_unavailable" },
            statusCode: StatusCodes.Status503ServiceUnavailable);
    }

    try
    {
        await services.GetRequiredService<RequestPasswordRecoveryHandler>().HandleAsync(
            request.Username, sourceDigest, context.TraceIdentifier, cancellationToken);
    }
    finally
    {
        System.Security.Cryptography.CryptographicOperations.ZeroMemory(sourceDigest);
    }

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
        || string.IsNullOrWhiteSpace(configuration.GetConnectionString(PersistenceRegistration.ConnectionStringName))
        || string.IsNullOrWhiteSpace(configuration[HmacPrivacyDigest.ConfigurationKey]))
    {
        return Results.Json(new { error = "identity_recovery_unavailable" },
            statusCode: StatusCodes.Status503ServiceUnavailable);
    }

    var recoveryDigest = services.GetRequiredService<IRecoveryCodeDigest>();
    if (!recoveryDigest.IsAvailable)
    {
        return Results.Json(new { error = "identity_recovery_unavailable" },
            statusCode: StatusCodes.Status503ServiceUnavailable);
    }

    var source = context.Connection.RemoteIpAddress?.ToString() ?? "unknown";
    byte[] sourceDigest;
    try
    {
        sourceDigest = services.GetRequiredService<IPrivacyDigest>().ComputeSha256(source);
    }
    catch (InvalidOperationException)
    {
        return Results.Json(new { error = "identity_recovery_unavailable" },
            statusCode: StatusCodes.Status503ServiceUnavailable);
    }

    try
    {
        var completed = await services.GetRequiredService<CompletePasswordRecoveryHandler>()
            .HandleAsync(request.Username, request.RecoveryCode, request.NewPassword,
                sourceDigest, context.TraceIdentifier, cancellationToken);

        return completed
            ? Results.NoContent()
            : Results.BadRequest(new { error = "recovery_invalid_or_expired" });
    }
    finally
    {
        System.Security.Cryptography.CryptographicOperations.ZeroMemory(sourceDigest);
    }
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
    bool? includeInactive,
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

        if (includeInactive == true)
        {
            var lifecyclePermission = await authorization.EvaluateCurrentPermissionInTransactionAsync(
                "persons.update", connection, transaction, cancellationToken);
            if (lifecyclePermission.Status == PermissionDecisionStatus.Unavailable)
                return Results.StatusCode(StatusCodes.Status503ServiceUnavailable);
            if (!lifecyclePermission.IsAllowed
                || lifecyclePermission.PermissionKey != "persons.update"
                || lifecyclePermission.ContractVersion != MDGsm.IdentityAccess.Contracts.ModuleContractVersion.Current
                || lifecyclePermission.PrincipalAccountId != actor.AccountId
                || lifecyclePermission.PrincipalSessionId != actor.SessionId
                || lifecyclePermission.PrincipalVersion != actor.CredentialVersion)
                return Results.StatusCode(StatusCodes.Status403Forbidden);
        }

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
            includeSensitive ?? false, transaction, cancellationToken, includeInactive ?? false);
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
        string term, int? limit, bool? includeInactive, HttpContext context, IAuthenticatedActorContext actor,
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

        if (includeInactive == true &&
            !await permissions.HasPermissionAsync(accountId, "persons.update", cancellationToken))
            return (IResult)Results.StatusCode(StatusCodes.Status403Forbidden);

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
                actor.AccountId.ToString("D"), cancellationToken, includeInactive ?? false);
            // Search returns only the fields needed to identify a candidate.
            // Do not serialize the internal list DTO (roles, city, or creation timestamp).
            var items = results.Select(item => new
            {
                partyId = item.PartyId,
                partyType = item.Type.ToString(),
                displayName = item.DisplayName,
                maskedMobile = item.MaskedPrimaryMobile,
                isActive = item.IsActive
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
        IAuthenticatedActorContext admin, IIdentityAccessAuthorizationContract authorization,
        [FromServices] IPersonsSearchControl searchControl, CancellationToken cancellationToken) =>
    {
        if (!Guid.TryParse(actorId, out var targetActor) || targetActor == Guid.Empty)
            return (IResult)Results.BadRequest(new { error = "actor_id_invalid" });

        var owner = await authorization.ResolveCurrentProductOwnerAuthorityAsync(cancellationToken);
        if (owner.Status == ProductOwnerAuthorityStatus.Unavailable
            || owner.PrincipalAccountId != admin.AccountId
            || owner.PrincipalSessionId != admin.SessionId
            || owner.ContractVersion != MDGsm.IdentityAccess.Contracts.ModuleContractVersion.Current)
            return (IResult)Results.StatusCode(StatusCodes.Status503ServiceUnavailable);
        if (!owner.IsBoundOwner)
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

