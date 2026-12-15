using MDGsm.Persons.Application;
using MDGsm.Persons.Infrastructure;
using MDGsm.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using Xunit;

namespace MDGsm.Domain.Tests;

public sealed class PersistenceRegistrationTests
{
    [Fact]
    public void Does_not_register_database_context_when_connection_is_not_configured()
    {
        var configuration = new ConfigurationBuilder().Build();
        var services = new ServiceCollection();

        services.AddMdGsmPersistence(configuration);

        Assert.DoesNotContain(services, descriptor => descriptor.ServiceType == typeof(MdGsmDbContext));
        Assert.DoesNotContain(services, descriptor => descriptor.ServiceType == typeof(DbContextOptions<MdGsmDbContext>));
        Assert.Contains(services, descriptor => descriptor.ServiceType == typeof(MDGsm.IdentityAccess.Application.IProductOwnerBindingLookup));
        Assert.Contains(services, descriptor => descriptor.ServiceType == typeof(MDGsm.IdentityAccess.Contracts.IIdentityAccessAuthorizationContract));
        Assert.Contains(services, descriptor => descriptor.ServiceType == typeof(MDGsm.IdentityAccess.Application.IRequestAuthorizationStore));
        Assert.Contains(services, descriptor => descriptor.ServiceType == typeof(MDGsm.IdentityAccess.Application.IRecoveryContactStore));
        Assert.DoesNotContain(services, descriptor =>
            descriptor.ServiceType == typeof(MDGsm.IdentityAccess.Contracts.IIdentityAccessBootstrapOnlyAuthorizationEvaluator));
    }


    [Fact]
    public void Identityaccess_record_access_is_not_registered_as_a_production_consumer_before_release_gates()
    {
        var configuration = new ConfigurationBuilder().Build();
        var services = new ServiceCollection();

        services.AddMdGsmPersistence(configuration);

        Assert.DoesNotContain(services, descriptor =>
            descriptor.ServiceType == typeof(MDGsm.Infrastructure.IdentityAccess.IIdentityAccessRecordAccess));
        Assert.DoesNotContain(services, descriptor =>
            descriptor.ServiceType == typeof(MDGsm.Infrastructure.IdentityAccess.PostgresIdentityAccessResourceResolver));
    }

    [Fact]
    public void Windows_key_configuration_registers_provider_and_startup_validation_without_database()
    {
        if (!OperatingSystem.IsWindows()) return;

        var keyPath = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
            "MD-Gsm-Data", "Keys", "Persons", "MDGsmApi", "workflow-key.dpapi");
        var values = new Dictionary<string, string?>
        {
            [WindowsDpapiTemporaryWorkflowEncryptionKeyProvider.ConfigurationKey] = keyPath
        };
        var configuration = new ConfigurationBuilder().AddInMemoryCollection(values).Build();
        var services = new ServiceCollection();

        services.AddMdGsmPersistence(configuration);

        Assert.Contains(services, descriptor => descriptor.ServiceType == typeof(ITemporaryWorkflowEncryptionKeyProvider));
        Assert.Contains(services, descriptor =>
            descriptor.ServiceType == typeof(IHostedService) &&
            descriptor.ImplementationType == typeof(TemporaryWorkflowKeyStartupValidator));
        Assert.DoesNotContain(services, descriptor => descriptor.ServiceType == typeof(MdGsmDbContext));
    }

    [Fact]
    public void Registers_database_context_when_connection_is_explicitly_configured()
    {
        var values = new Dictionary<string, string?>
        {
            ["ConnectionStrings:MDGsmDatabase"] = "Host=127.0.0.1;Port=5432;Database=mdgsm_stage6_test;Username=mdgsm_test"
        };
        var configuration = new ConfigurationBuilder().AddInMemoryCollection(values).Build();
        var services = new ServiceCollection();

        services.AddMdGsmPersistence(configuration);

        Assert.Contains(services, descriptor => descriptor.ServiceType == typeof(MdGsmDbContext));
        Assert.Contains(services, descriptor => descriptor.ServiceType == typeof(MDGsm.Persons.Application.IPartySensitiveDataAuthorizer));
        Assert.Contains(services, descriptor => descriptor.ServiceType == typeof(MDGsm.IdentityAccess.Application.ISessionIdentityResolver));
        Assert.Contains(services, descriptor => descriptor.ServiceType == typeof(MDGsm.IdentityAccess.Application.IProductOwnerBindingLookup));
        Assert.Contains(services, descriptor => descriptor.ServiceType == typeof(MDGsm.IdentityAccess.Application.IRequestAuthorizationStore));
        Assert.Contains(services, descriptor => descriptor.ServiceType == typeof(MDGsm.IdentityAccess.Application.IRecoveryContactStore));
        Assert.Contains(services, descriptor => descriptor.ServiceType == typeof(MDGsm.IdentityAccess.Contracts.IIdentityAccessAuthorizationContract));
        Assert.Contains(services, descriptor =>
            descriptor.ServiceType == typeof(MDGsm.IdentityAccess.Contracts.IIdentityAccessBootstrapOnlyAuthorizationEvaluator) &&
            descriptor.ImplementationType == typeof(MDGsm.IdentityAccess.Application.BootstrapOnlyTransactionAuthorizationEvaluator) &&
            descriptor.Lifetime == ServiceLifetime.Scoped);
        Assert.Contains(services, descriptor =>
            descriptor.ServiceType == typeof(MDGsm.IdentityAccess.Contracts.IIdentityAccessBootstrapOwnerBindingContract) &&
            descriptor.ImplementationType == typeof(MDGsm.Infrastructure.IdentityAccess.IdentityAccessAuthorizationContractAdapter) &&
            descriptor.Lifetime == ServiceLifetime.Scoped);
        Assert.Contains(services, descriptor =>
            descriptor.ServiceType == typeof(PostgresTemporaryWorkflowStore) &&
            descriptor.Lifetime == ServiceLifetime.Singleton);
        Assert.Contains(services, descriptor =>
            descriptor.ServiceType == typeof(ITemporaryWorkflowRetentionStore) &&
            descriptor.Lifetime == ServiceLifetime.Singleton);
        // A newly provisioned database intentionally has no application schema yet.
        // The retention worker must remain dormant until an explicit post-migration opt-in.
        Assert.DoesNotContain(services, descriptor =>
            descriptor.ServiceType == typeof(IHostedService) &&
            descriptor.ImplementationType == typeof(TemporaryWorkflowRetentionWorker));
    }

    [Fact]
    public void Registers_retention_worker_only_after_explicit_schema_ready_opt_in()
    {
        var values = new Dictionary<string, string?>
        {
            ["ConnectionStrings:MDGsmDatabase"] = "Host=127.0.0.1;Port=5432;Database=mdgsm_stage6_test;Username=mdgsm_test",
            ["Persons:TemporaryWorkflowRetentionEnabled"] = "true"
        };
        var configuration = new ConfigurationBuilder().AddInMemoryCollection(values).Build();
        var services = new ServiceCollection();

        services.AddMdGsmPersistence(configuration);

        Assert.Contains(services, descriptor =>
            descriptor.ServiceType == typeof(IHostedService) &&
            descriptor.ImplementationType == typeof(TemporaryWorkflowRetentionWorker));
    }
}
