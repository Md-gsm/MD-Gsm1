using System.Net.Security;
using MDGsm.AuditSecurity.Contracts;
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
            ["AuditSecurity:MutualTls:ClientCertificateThumbprint"] = new string('A', 40),
            ["AuditSecurity:MutualTls:RootCaThumbprint"] = new string('B', 40),
            ["AuditSecurity:Ingestion:ConnectionString"] =
                "Host=127.0.0.1;Port=5432;Database=mdgsm;Username=mdgsm_api_runtime;Password=not-a-real-secret;Maximum Pool Size=10"
        });

        Assert.Throws<InvalidOperationException>(
            () => services.AddAuditSecurityIngestion(configuration));
    }

    [Fact]
    public void Ingestion_requires_its_separate_protected_connection_provider()
    {
        var services = new ServiceCollection();
        var configuration = BuildConfiguration(new Dictionary<string, string?>
        {
            ["AuditSecurity:Ingestion:Enabled"] = "true",
            ["Network:Mode"] = "Https",
            ["AuditSecurity:MutualTls:ClientCertificateThumbprint"] = new string('A', 40),
            ["AuditSecurity:MutualTls:RootCaThumbprint"] = new string('B', 40)
        });

        Assert.Throws<InvalidOperationException>(
            () => services.AddAuditSecurityIngestion(configuration));
    }

    [Fact]
    public void Certificate_pins_must_be_exact_sha1_thumbprints()
    {
        Assert.True(AuditSecurityClientCertificateValidator.HasValidThumbprint(new string('A', 40)));
        Assert.True(AuditSecurityClientCertificateValidator.HasValidThumbprint(new string('b', 40)));
        Assert.False(AuditSecurityClientCertificateValidator.HasValidThumbprint(null));
        Assert.False(AuditSecurityClientCertificateValidator.HasValidThumbprint("A1"));
        Assert.False(AuditSecurityClientCertificateValidator.HasValidThumbprint(new string('G', 40)));
        Assert.False(AuditSecurityClientCertificateValidator.ValidateClientCertificate(
            null, null, SslPolicyErrors.None, new string('A', 40), new string('B', 40)));
        Assert.False(AuditSecurityClientCertificateValidator.ValidateServerCertificate(
            null, null, SslPolicyErrors.None, new string('A', 40)));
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
            ["AuditSecurity:MutualTls:ClientCertificateThumbprint"] = new string('A', 40),
            ["AuditSecurity:MutualTls:RootCaThumbprint"] = new string('B', 40)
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
