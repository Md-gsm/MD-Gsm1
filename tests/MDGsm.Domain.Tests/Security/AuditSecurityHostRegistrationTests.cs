using System.Net.Security;
using MDGsm.AuditSecurity.Contracts;
using MDGsm.AuditSecurity.Application;
using MDGsm.Api.AuditSecurity;
using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace MDGsm.Domain.Tests.Security;

public sealed class AuditSecurityHostRegistrationTests
{
    [Fact]
    public void Audit_delivery_host_is_disabled_by_default()
    {
        var services = new ServiceCollection();
        var configuration = BuildConfiguration();

        services.AddAuditSecurityIngestion(configuration);
        services.AddAuditSecurityOutboxWorker(configuration);

        Assert.DoesNotContain(
            services,
            descriptor => descriptor.ServiceType == typeof(IAuditEventIngestionContract));
        Assert.DoesNotContain(
            services,
            descriptor => descriptor.ServiceType == typeof(IHostedService));
    }

    [Fact]
    public void Outbox_worker_cannot_be_enabled_without_central_ingestion()
    {
        var services = new ServiceCollection();
        var configuration = BuildConfiguration(new Dictionary<string, string?>
        {
            ["AuditSecurity:OutboxWorker:Enabled"] = "true"
        });

        Assert.Throws<InvalidOperationException>(
            () => services.AddAuditSecurityOutboxWorker(configuration));
    }

    [Fact]
    public void Ingestion_rejects_missing_machine_tls_configuration()
    {
        var services = new ServiceCollection();
        var configuration = BuildConfiguration(new Dictionary<string, string?>
        {
            ["AuditSecurity:Ingestion:Enabled"] = "true"
        });

        Assert.Throws<InvalidOperationException>(
            () => services.AddAuditSecurityIngestion(configuration));
    }

    [Fact]
    public void Ingestion_rejects_the_api_runtime_database_identity()
    {
        var services = new ServiceCollection();
        var configuration = BuildConfiguration(new Dictionary<string, string?>
        {
            ["AuditSecurity:Ingestion:Enabled"] = "true",
            ["Network:Mode"] = "Https",
            ["AuditSecurity:MutualTls:ClientCertificateSha256Fingerprint"] = new string('A', 64),
            ["AuditSecurity:MutualTls:RootCaSha256Fingerprint"] = new string('B', 64),
            ["AuditSecurity:Ingestion:ConnectionString"] =
                "Host=127.0.0.1;Port=5432;Database=mdgsm;Username=mdgsm_api_runtime;Password=not-a-real-secret;Maximum Pool Size=10"
        });

        Assert.Throws<InvalidOperationException>(
            () => services.AddAuditSecurityIngestion(configuration));
    }

    [Fact]
    public void Ingestion_accepts_only_the_dedicated_audit_ingestion_login()
    {
        var services = new ServiceCollection();
        var configuration = BuildConfiguration(new Dictionary<string, string?>
        {
            ["AuditSecurity:Ingestion:Enabled"] = "true",
            ["Network:Mode"] = "Https",
            ["AuditSecurity:MutualTls:ClientCertificateSha256Fingerprint"] = new string('A', 64),
            ["AuditSecurity:MutualTls:RootCaSha256Fingerprint"] = new string('B', 64),
            ["AuditSecurity:Ingestion:ConnectionString"] =
                "Host=127.0.0.1;Port=5432;Database=mdgsm;Username=audit_ingestion;Password=disposable-test-only;Pooling=true;Maximum Pool Size=20"
        });

        services.AddAuditSecurityIngestion(configuration);

        Assert.Contains(
            services,
            descriptor => descriptor.ServiceType == typeof(IAuditEventIngestionContract));
        Assert.Contains(
            services,
            descriptor => descriptor.ServiceType == typeof(IAuditEventStore));
    }

    [Fact]
    public void Ingestion_requires_its_separate_protected_connection_provider()
    {
        var services = new ServiceCollection();
        var configuration = BuildConfiguration(new Dictionary<string, string?>
        {
            ["AuditSecurity:Ingestion:Enabled"] = "true",
            ["Network:Mode"] = "Https",
            ["AuditSecurity:MutualTls:ClientCertificateSha256Fingerprint"] = new string('A', 64),
            ["AuditSecurity:MutualTls:RootCaSha256Fingerprint"] = new string('B', 64)
        });

        Assert.Throws<InvalidOperationException>(
            () => services.AddAuditSecurityIngestion(configuration));
    }

    [Fact]
    public void Outbox_worker_requires_the_same_sha256_root_pin_for_client_and_server_tls()
    {
        var services = new ServiceCollection();
        var configuration = BuildConfiguration(new Dictionary<string, string?>
        {
            ["AuditSecurity:Ingestion:Enabled"] = "true",
            ["AuditSecurity:OutboxWorker:Enabled"] = "true",
            ["AuditSecurity:MutualTls:ClientCertificateSha256Fingerprint"] = new string('A', 64),
            ["AuditSecurity:MutualTls:RootCaSha256Fingerprint"] = new string('B', 64),
            ["AuditSecurity:OutboxWorker:ConnectionString"] =
                "Host=127.0.0.1;Port=5432;Database=mdgsm;Username=audit_delivery_worker;Password=disposable-test-only",
            ["Network:ApiBaseUrl"] = "https://127.0.0.1:5081/"
        });

        Assert.Throws<InvalidOperationException>(
            () => services.AddAuditSecurityOutboxWorker(configuration));
    }

    [Fact]
    public void Machine_client_and_worker_server_root_pins_use_sha256_while_legacy_desktop_pin_remains_sha1()
    {
        Assert.True(AuditSecurityClientCertificateValidator.HasValidSha256Fingerprint(new string('A', 64)));
        Assert.True(AuditSecurityClientCertificateValidator.HasValidSha256Fingerprint(new string('b', 64)));
        Assert.False(AuditSecurityClientCertificateValidator.HasValidSha256Fingerprint(null));
        Assert.False(AuditSecurityClientCertificateValidator.HasValidSha256Fingerprint(new string('A', 40)));
        Assert.False(AuditSecurityClientCertificateValidator.HasValidSha256Fingerprint(new string('G', 64)));

        Assert.True(AuditSecurityClientCertificateValidator.HasValidThumbprint(new string('A', 40)));
        Assert.False(AuditSecurityClientCertificateValidator.HasValidThumbprint(new string('A', 64)));

        Assert.False(AuditSecurityClientCertificateValidator.ValidateClientCertificate(
            null, null, SslPolicyErrors.None, new string('A', 64), new string('B', 64)));
        Assert.False(AuditSecurityClientCertificateValidator.ValidateServerCertificate(
            null, null, SslPolicyErrors.None, new string('A', 40)));
        Assert.False(AuditSecurityClientCertificateValidator.ValidateServerCertificateSha256(
            null, null, SslPolicyErrors.None, new string('A', 64)));
        Assert.False(AuditSecurityClientCertificateValidator.ValidateServerCertificateSha256(
            null, null, SslPolicyErrors.None, new string('A', 40)));
    }

    [Fact]
    public void Machine_certificate_sha256_fingerprint_is_calculated_from_der_bytes()
    {
        using var key = System.Security.Cryptography.RSA.Create(2048);
        var request = new System.Security.Cryptography.X509Certificates.CertificateRequest(
            "CN=MD-Gsm AuditSecurity test",
            key,
            System.Security.Cryptography.HashAlgorithmName.SHA256,
            System.Security.Cryptography.RSASignaturePadding.Pkcs1);
        using var certificate = request.CreateSelfSigned(
            DateTimeOffset.UtcNow.AddMinutes(-1),
            DateTimeOffset.UtcNow.AddMinutes(5));

        var fingerprint = Convert.ToHexString(
            System.Security.Cryptography.SHA256.HashData(certificate.RawData));

        Assert.True(AuditSecurityClientCertificateValidator.HasSha256Fingerprint(certificate, fingerprint));
        Assert.False(AuditSecurityClientCertificateValidator.HasSha256Fingerprint(
            certificate, new string('A', 64)));
    }

    [Fact]
    public async Task Disabled_machine_ingestion_middleware_passes_through_without_client_certificate()
    {
        var configuration = BuildConfiguration(new Dictionary<string, string?>
        {
            ["AuditSecurity:Ingestion:Enabled"] = "false"
        });
        var context = new DefaultHttpContext();
        context.Request.Path = AuditSecurityMachineAuthenticationMiddleware.IngestionPath;
        var called = false;
        var middleware = new AuditSecurityMachineAuthenticationMiddleware(
            _ =>
            {
                called = true;
                return Task.CompletedTask;
            },
            configuration,
            NullLogger<AuditSecurityMachineAuthenticationMiddleware>.Instance);

        await middleware.InvokeAsync(context);

        Assert.True(called);
        Assert.Equal(StatusCodes.Status200OK, context.Response.StatusCode);
    }

    [Fact]
    public async Task Enabled_machine_ingestion_rejects_plain_http_before_reading_the_body()
    {
        var configuration = BuildConfiguration(new Dictionary<string, string?>
        {
            ["AuditSecurity:Ingestion:Enabled"] = "true",
            ["AuditSecurity:MutualTls:ClientCertificateSha256Fingerprint"] = new string('A', 64),
            ["AuditSecurity:MutualTls:RootCaSha256Fingerprint"] = new string('B', 64)
        });
        var context = new DefaultHttpContext();
        context.Request.Path = AuditSecurityMachineAuthenticationMiddleware.IngestionPath;
        context.Request.Scheme = "http";
        context.Request.ContentLength = 1024;
        var called = false;
        var middleware = new AuditSecurityMachineAuthenticationMiddleware(
            _ =>
            {
                called = true;
                return Task.CompletedTask;
            },
            configuration,
            NullLogger<AuditSecurityMachineAuthenticationMiddleware>.Instance);

        await middleware.InvokeAsync(context);

        Assert.False(called);
        Assert.Equal(StatusCodes.Status401Unauthorized, context.Response.StatusCode);
        Assert.Equal("TLS-Client-Certificate", context.Response.Headers.WWWAuthenticate.ToString());
    }

    private static IConfiguration BuildConfiguration(
        IDictionary<string, string?>? values = null) =>
        new ConfigurationBuilder()
            .AddInMemoryCollection(values ?? new Dictionary<string, string?>())
            .Build();
}
