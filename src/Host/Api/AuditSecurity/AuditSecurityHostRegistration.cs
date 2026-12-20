using MDGsm.AuditSecurity.Application;
using MDGsm.AuditSecurity.Contracts;
using MDGsm.Infrastructure.AuditSecurity;
using MDGsm.Infrastructure.Persistence;
using Npgsql;
using Microsoft.Extensions.Hosting;

namespace MDGsm.Api.AuditSecurity;

/// <summary>
/// Host-only composition for the central ingestion adapter and the source-local Outbox worker.
/// Both features are opt-in and fail closed when independent credentials or TLS pins are absent.
/// The central ingestion connection is intentionally separate from mdgsm_api_runtime.
/// </summary>
public static class AuditSecurityHostRegistration
{
    private const string IngestionDataSourceKey = "MDGsm.AuditSecurity.Ingestion";
    private const string OutboxDataSourceKey = "MDGsm.AuditSecurity.OutboxWorker";
    private const string WorkerHttpClientKey = "MDGsm.AuditSecurity.OutboxHttpClient";

    public static IServiceCollection AddAuditSecurityIngestion(
        this IServiceCollection services,
        IConfiguration configuration)
    {
        ArgumentNullException.ThrowIfNull(services);
        ArgumentNullException.ThrowIfNull(configuration);
        if (!configuration.GetValue<bool>("AuditSecurity:Ingestion:Enabled"))
            return services;

        if (!string.Equals(configuration["Network:Mode"], "Https", StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException(
                "AuditSecurity ingestion requires the installer-owned HTTPS API listener.");

        var leafPin = configuration["AuditSecurity:MutualTls:ClientCertificateSha256Fingerprint"];
        var rootPin = configuration["AuditSecurity:MutualTls:RootCaSha256Fingerprint"];
        if (!AuditSecurityClientCertificateValidator.HasValidSha256Fingerprint(leafPin)
            || !AuditSecurityClientCertificateValidator.HasValidSha256Fingerprint(rootPin))
            throw new InvalidOperationException(
                "AuditSecurity ingestion requires pinned machine client and root certificate thumbprints.");

        var connectionString = configuration[
            ProtectedAuditLedgerIngestionConnectionStringConfiguration.ConnectionStringKey];
        if (string.IsNullOrWhiteSpace(connectionString))
            throw new InvalidOperationException(
                "AuditSecurity ingestion requires its separately provisioned DPAPI-protected database credential.");

        var parsed = new NpgsqlConnectionStringBuilder(connectionString);
        // Keep the validated database name in a non-nullable local for the startup verifier.
        var expectedDatabaseName = parsed.Database ?? string.Empty;
        var prohibitedLogins = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "mdgsm_api_runtime",
            "mdgsm_runtime",
            "migration_runner",
            "mdgsm_schema_owner",
            "postgres",
            AuditEventOutboxWorkerIdentity.PostgreSqlLogin
        };
        if (parsed.Host is not ("127.0.0.1" or "::1" or "localhost")
            || parsed.Port is < 1 or > 65535
            || !string.Equals(expectedDatabaseName, "mdgsm", StringComparison.Ordinal)
            || string.IsNullOrWhiteSpace(parsed.Username)
            || !string.Equals(
                parsed.Username,
                AuditEventIngestionIdentity.PostgreSqlLogin,
                StringComparison.Ordinal)
            || prohibitedLogins.Contains(parsed.Username!)
            || string.IsNullOrWhiteSpace(parsed.Password))
            throw new InvalidOperationException(
                "AuditSecurity ingestion must use the dedicated local database identity audit_security_ingest; API/runtime/bootstrap identities are prohibited.");

        parsed.ApplicationName = "MDGsm.AuditSecurity.Ingestion";
        services.AddKeyedSingleton<NpgsqlDataSource>(
            IngestionDataSourceKey, (_, _) => NpgsqlDataSource.Create(parsed.ConnectionString));
        services.AddSingleton<IAuditEventStore>(provider =>
            new PostgresAuditEventStore(
                provider.GetRequiredKeyedService<NpgsqlDataSource>(IngestionDataSourceKey)));
        services.AddSingleton<AuditSecurityIngestionDatabasePrivilegeVerifier>(provider =>
            new AuditSecurityIngestionDatabasePrivilegeVerifier(
                provider.GetRequiredKeyedService<NpgsqlDataSource>(IngestionDataSourceKey),
                "audit_security",
                expectedDatabaseName,
                provider.GetRequiredService<ILogger<AuditSecurityIngestionDatabasePrivilegeVerifier>>()));
        services.AddSingleton<IHostedService>(provider =>
            provider.GetRequiredService<AuditSecurityIngestionDatabasePrivilegeVerifier>());
        services.AddSingleton<IAuditEventMetadataPolicy, EmptyOnlyAuditEventMetadataPolicy>();
        services.AddSingleton<AuditEventAppender>();
        services.AddSingleton<IAuditEventIngestionContract, AuditEventIngestionContractAdapter>();
        return services;
    }

    public static IServiceCollection AddAuditSecurityOutboxWorker(
        this IServiceCollection services,
        IConfiguration configuration)
    {
        ArgumentNullException.ThrowIfNull(services);
        ArgumentNullException.ThrowIfNull(configuration);
        if (!configuration.GetValue<bool>("AuditSecurity:OutboxWorker:Enabled"))
            return services;

        if (!configuration.GetValue<bool>("AuditSecurity:Ingestion:Enabled"))
            throw new InvalidOperationException(
                "The Outbox worker cannot be enabled while the central AuditSecurity ingestion endpoint is disabled.");

        var connectionString = configuration[ProtectedAuditOutboxWorkerConnectionStringConfiguration.ConnectionStringKey];
        if (string.IsNullOrWhiteSpace(connectionString))
            throw new InvalidOperationException(
                "The Outbox worker requires a DPAPI-protected, separately provisioned source delivery connection.");

        var parsed = new NpgsqlConnectionStringBuilder(connectionString);
        var workerDatabaseName = parsed.Database ?? string.Empty;
        if (parsed.Host is not ("127.0.0.1" or "::1" or "localhost")
            || parsed.Port is < 1 or > 65535
            || !string.Equals(workerDatabaseName, "mdgsm", StringComparison.Ordinal)
            || !string.Equals(
                parsed.Username,
                AuditEventOutboxWorkerIdentity.PostgreSqlLogin,
                StringComparison.Ordinal)
            || string.IsNullOrWhiteSpace(parsed.Password))
            throw new InvalidOperationException(
                "The Outbox worker connection must use the dedicated audit_delivery_worker LOGIN.");

        var apiBaseAddressText = configuration["Network:ApiBaseUrl"];
        if (!Uri.TryCreate(apiBaseAddressText, UriKind.Absolute, out var apiBaseAddress)
            || !string.Equals(apiBaseAddress.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase)
            || !string.IsNullOrEmpty(apiBaseAddress.UserInfo)
            || !string.IsNullOrEmpty(apiBaseAddress.Query)
            || !string.IsNullOrEmpty(apiBaseAddress.Fragment))
            throw new InvalidOperationException(
                "The AuditSecurity Outbox worker requires an HTTPS API base address from machine-local network configuration.");

        var clientCertificate = AuditSecurityClientCertificateValidator.LoadPinnedClientCertificate(
            configuration["AuditSecurity:MutualTls:ClientCertificateSha256Fingerprint"] ?? string.Empty,
            configuration["AuditSecurity:MutualTls:RootCaSha256Fingerprint"] ?? string.Empty);
        var rootThumbprint = configuration["Network:RootCaThumbprint"];
        if (!AuditSecurityClientCertificateValidator.HasValidThumbprint(rootThumbprint))
        {
            clientCertificate.Dispose();
            throw new InvalidOperationException(
                "The AuditSecurity Outbox worker requires the pinned API server root CA thumbprint.");
        }

        var normalizedApiBaseAddress = new Uri(apiBaseAddress.ToString().TrimEnd('/') + "/", UriKind.Absolute);
        var handler = new HttpClientHandler
        {
            // Audit payloads and the client certificate must never follow a redirect
            // or traverse an ambient user/system proxy outside the pinned API endpoint.
            AllowAutoRedirect = false,
            UseProxy = false,
            ClientCertificateOptions = ClientCertificateOption.Manual,
            ServerCertificateCustomValidationCallback = (_, certificate, chain, errors) =>
                AuditSecurityClientCertificateValidator.ValidateServerCertificate(
                    certificate, chain, errors, rootThumbprint)
        };
        handler.ClientCertificates.Add(clientCertificate);
        var httpClient = new HttpClient(handler, disposeHandler: true)
        {
            BaseAddress = normalizedApiBaseAddress,
            Timeout = TimeSpan.FromSeconds(30)
        };

        var workerOptions = new AuditOutboxWorkerOptions(
            configuration.GetValue("AuditSecurity:OutboxWorker:BatchSize", 50),
            TimeSpan.FromSeconds(configuration.GetValue("AuditSecurity:OutboxWorker:LeaseSeconds", 60)),
            configuration.GetValue("AuditSecurity:OutboxWorker:MaximumAttempts", 12),
            TimeSpan.FromDays(configuration.GetValue("AuditSecurity:OutboxWorker:MaximumEventAgeDays", 30)),
            TimeSpan.FromSeconds(configuration.GetValue("AuditSecurity:OutboxWorker:InitialRetrySeconds", 30)),
            TimeSpan.FromHours(configuration.GetValue("AuditSecurity:OutboxWorker:MaximumRetryHours", 6)));
        workerOptions.Validate();

        var pollSeconds = configuration.GetValue("AuditSecurity:OutboxWorker:PollIntervalSeconds", 5);
        if (pollSeconds is < 1 or > 300)
        {
            httpClient.Dispose();
            throw new InvalidOperationException("AuditSecurity Outbox worker PollIntervalSeconds must be in range 1..300.");
        }

        parsed.ApplicationName = "MDGsm.AuditSecurity.OutboxWorker";
        services.AddKeyedSingleton<NpgsqlDataSource>(
            OutboxDataSourceKey, (_, _) => NpgsqlDataSource.Create(parsed.ConnectionString));
        services.AddSingleton<IAuditEventOutboxDeliveryStore>(provider =>
            new PostgresAuditEventOutboxStore(
                provider.GetRequiredKeyedService<NpgsqlDataSource>(OutboxDataSourceKey),
                "organization"));
        services.AddKeyedSingleton<HttpClient>(WorkerHttpClientKey, (_, _) => httpClient);
        services.AddSingleton(workerOptions);
        services.AddSingleton<AuditEventOutboxDispatcher>(provider =>
            new AuditEventOutboxDispatcher(
                provider.GetRequiredService<IAuditEventOutboxDeliveryStore>(),
                new HttpAuditEventIngestionClient(
                    provider.GetRequiredKeyedService<HttpClient>(WorkerHttpClientKey)),
                provider.GetRequiredService<TimeProvider>(),
                provider.GetRequiredService<AuditOutboxWorkerOptions>()));
        services.AddSingleton(new AuditOutboxWorkerRuntimeSettings(TimeSpan.FromSeconds(pollSeconds)));
        services.AddHostedService<AuditEventOutboxWorkerService>();
        return services;
    }
}
