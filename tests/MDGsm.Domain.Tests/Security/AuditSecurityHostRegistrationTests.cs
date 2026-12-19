using System.Net.Security;
using MDGsm.AuditSecurity.Contracts;
using MDGsm.Api.AuditSecurity;
using MDGsm.Infrastructure.Persistence;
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
    public void Ingestion_requires_the_exact_dedicated_database_login()
    {
        var services = new ServiceCollection();
        var configuration = BuildConfiguration(new Dictionary<string, string?>
        {
            ["AuditSecurity:Ingestion:Enabled"] = "true",
            ["Network:Mode"] = "Https",
            ["AuditSecurity:MutualTls:ClientCertificateSha256Fingerprint"] = new string('A', 64),
            ["AuditSecurity:MutualTls:RootCaSha256Fingerprint"] = new string('B', 64),
            ["AuditSecurity:Ingestion:ConnectionString"] =
                "Host=127.0.0.1;Port=5432;Database=mdgsm;Username=unexpected_login;Password=secret"
        });

        Assert.Throws<InvalidOperationException>(
            () => services.AddAuditSecurityIngestion(configuration));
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
    public void Ingestion_registers_startup_privilege_verification_only_for_the_exact_protected_identity()
    {
        var services = new ServiceCollection();
        var configuration = BuildConfiguration(new Dictionary<string, string?>
        {
            ["AuditSecurity:Ingestion:Enabled"] = "true",
            ["Network:Mode"] = "Https",
            ["AuditSecurity:MutualTls:ClientCertificateSha256Fingerprint"] = new string('A', 64),
            ["AuditSecurity:MutualTls:RootCaSha256Fingerprint"] = new string('B', 64),
            [ProtectedAuditLedgerIngestionConnectionStringConfiguration.ConnectionStringKey] =
                "Host=127.0.0.1;Port=5432;Database=mdgsm;Username=audit_security_ingest;Password=not-a-real-secret;Maximum Pool Size=10"
        });

        services.AddAuditSecurityIngestion(configuration);

        Assert.Contains(
            services,
            descriptor => descriptor.ServiceType == typeof(AuditSecurityIngestionDatabasePrivilegeVerifier));
        Assert.Contains(
            services,
            descriptor => descriptor.ServiceType == typeof(IHostedService));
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
            [ProtectedAuditLedgerIngestionConnectionStringConfiguration.ConnectionStringKey] =
                "Host=127.0.0.1;Port=5432;Database=mdgsm;Username=mdgsm_api_runtime;Password=not-a-real-secret;Maximum Pool Size=10"
        });

        var exception = Assert.Throws<InvalidOperationException>(
            () => services.AddAuditSecurityIngestion(configuration));
        Assert.Contains("dedicated local database identity", exception.Message, StringComparison.Ordinal);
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
    public void Machine_certificate_pins_use_sha256_while_existing_server_ca_pin_remains_sha1()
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
    public void Valid_client_certificate_requires_trusted_chain_and_exact_sha256_leaf_root_pins()
    {
        var now = DateTimeOffset.UtcNow;
        using var rootKey = System.Security.Cryptography.RSA.Create(2048);
        var rootRequest = new System.Security.Cryptography.X509Certificates.CertificateRequest(
            "CN=MD-Gsm AuditSecurity Test Root",
            rootKey,
            System.Security.Cryptography.HashAlgorithmName.SHA256,
            System.Security.Cryptography.RSASignaturePadding.Pkcs1);
        rootRequest.CertificateExtensions.Add(
            new System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension(
                certificateAuthority: true, hasPathLengthConstraint: false, pathLengthConstraint: 0, critical: true));
        rootRequest.CertificateExtensions.Add(
            new System.Security.Cryptography.X509Certificates.X509KeyUsageExtension(
                System.Security.Cryptography.X509Certificates.X509KeyUsageFlags.KeyCertSign
                | System.Security.Cryptography.X509Certificates.X509KeyUsageFlags.CrlSign,
                critical: true));
        rootRequest.CertificateExtensions.Add(
            new System.Security.Cryptography.X509Certificates.X509SubjectKeyIdentifierExtension(
                rootRequest.PublicKey, critical: false));
        using var root = rootRequest.CreateSelfSigned(now.AddMinutes(-2), now.AddMinutes(10));

        using var clientKey = System.Security.Cryptography.RSA.Create(2048);
        var clientRequest = new System.Security.Cryptography.X509Certificates.CertificateRequest(
            "CN=MD-Gsm AuditSecurity Test Worker",
            clientKey,
            System.Security.Cryptography.HashAlgorithmName.SHA256,
            System.Security.Cryptography.RSASignaturePadding.Pkcs1);
        clientRequest.CertificateExtensions.Add(
            new System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension(
                certificateAuthority: false, hasPathLengthConstraint: false, pathLengthConstraint: 0, critical: true));
        clientRequest.CertificateExtensions.Add(
            new System.Security.Cryptography.X509Certificates.X509KeyUsageExtension(
                System.Security.Cryptography.X509Certificates.X509KeyUsageFlags.DigitalSignature,
                critical: true));
        var eku = new System.Security.Cryptography.OidCollection
        {
            new("1.3.6.1.5.5.7.3.2")
        };
        clientRequest.CertificateExtensions.Add(
            new System.Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension(
                eku, critical: true));
        clientRequest.CertificateExtensions.Add(
            new System.Security.Cryptography.X509Certificates.X509SubjectKeyIdentifierExtension(
                clientRequest.PublicKey, critical: false));

        var issuerSignatureGenerator =
            System.Security.Cryptography.X509Certificates.X509SignatureGenerator.CreateForRSA(
                rootKey, System.Security.Cryptography.RSASignaturePadding.Pkcs1);
        using var client = clientRequest.Create(
            root.SubjectName, issuerSignatureGenerator,
            now.AddMinutes(-1), now.AddMinutes(5),
            System.Security.Cryptography.RandomNumberGenerator.GetBytes(16));
        using var chain = new System.Security.Cryptography.X509Certificates.X509Chain();
        chain.ChainPolicy.TrustMode =
            System.Security.Cryptography.X509Certificates.X509ChainTrustMode.CustomRootTrust;
        chain.ChainPolicy.CustomTrustStore.Add(root);
        chain.ChainPolicy.RevocationMode =
            System.Security.Cryptography.X509Certificates.X509RevocationMode.NoCheck;
        chain.ChainPolicy.ApplicationPolicy.Add(new System.Security.Cryptography.Oid("1.3.6.1.5.5.7.3.2"));
        Assert.True(chain.Build(client));

        var leafFingerprint = Convert.ToHexString(
            System.Security.Cryptography.SHA256.HashData(client.RawData));
        var rootFingerprint = Convert.ToHexString(
            System.Security.Cryptography.SHA256.HashData(root.RawData));

        Assert.True(AuditSecurityClientCertificateValidator.ValidateClientCertificate(
            client, chain, SslPolicyErrors.None, leafFingerprint, rootFingerprint));
        Assert.False(AuditSecurityClientCertificateValidator.ValidateClientCertificate(
            client, chain, SslPolicyErrors.None, new string('A', 64), rootFingerprint));
        Assert.False(AuditSecurityClientCertificateValidator.ValidateClientCertificate(
            client, chain, SslPolicyErrors.None, leafFingerprint, new string('B', 64)));
        Assert.False(AuditSecurityClientCertificateValidator.ValidateClientCertificate(
            client, chain, SslPolicyErrors.RemoteCertificateChainErrors, leafFingerprint, rootFingerprint));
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

    [Fact]
    public async Task Enabled_machine_ingestion_rejects_https_without_the_pinned_client_certificate()
    {
        var configuration = BuildConfiguration(new Dictionary<string, string?>
        {
            ["AuditSecurity:Ingestion:Enabled"] = "true",
            ["AuditSecurity:MutualTls:ClientCertificateSha256Fingerprint"] = new string('A', 64),
            ["AuditSecurity:MutualTls:RootCaSha256Fingerprint"] = new string('B', 64)
        });
        var context = new DefaultHttpContext();
        context.Request.Path = AuditSecurityMachineAuthenticationMiddleware.IngestionPath;
        context.Request.Scheme = "https";
        context.Request.ContentLength = 1;
        var bodyRead = false;
        context.Request.Body = new CallbackReadStream(() => bodyRead = true);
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
        Assert.False(bodyRead);
        Assert.Equal(StatusCodes.Status401Unauthorized, context.Response.StatusCode);
        Assert.Equal("TLS-Client-Certificate", context.Response.Headers.WWWAuthenticate.ToString());
    }

    private sealed class CallbackReadStream(Action onRead) : Stream
    {
        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => 1;
        public override long Position { get => 0; set => throw new NotSupportedException(); }
        public override void Flush() => throw new NotSupportedException();
        public override int Read(byte[] buffer, int offset, int count)
        {
            onRead();
            return 0;
        }
        public override ValueTask<int> ReadAsync(
            Memory<byte> buffer,
            CancellationToken cancellationToken = default)
        {
            onRead();
            return ValueTask.FromResult(0);
        }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }

    private static IConfiguration BuildConfiguration(
        IDictionary<string, string?>? values = null) =>
        new ConfigurationBuilder()
            .AddInMemoryCollection(values ?? new Dictionary<string, string?>())
            .Build();
}
