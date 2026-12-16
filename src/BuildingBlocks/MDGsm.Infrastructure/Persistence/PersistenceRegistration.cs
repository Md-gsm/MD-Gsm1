using MDGsm.Persons.Application;
using MDGsm.Persons.Infrastructure;
using MDGsm.IdentityAccess.Application;
using MDGsm.IdentityAccess.Contracts;
using MDGsm.Infrastructure.IdentityAccess;
using MDGsm.Accounting.Infrastructure;
using MDGsm.Organization.Application;
using MDGsm.Organization.Infrastructure;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Npgsql;

namespace MDGsm.Infrastructure.Persistence;

public static class PersistenceRegistration
{
    public const string ConnectionStringName = "MDGsmDatabase";

    public static IServiceCollection AddMdGsmPersistence(
        this IServiceCollection services,
        IConfiguration configuration)
    {
        ArgumentNullException.ThrowIfNull(services);
        ArgumentNullException.ThrowIfNull(configuration);
        services.AddPersonsKeyProvider(configuration);

        // The API maps disabled-by-default IdentityAccess endpoints even before a
        // database is configured. Register fail-closed ports so Minimal API can
        // build its route table and the host can expose process liveness.
        services.AddScoped<UnavailableProductOwnerBindingLookup>();
        services.AddScoped<IProductOwnerBindingLookup>(provider =>
            provider.GetRequiredService<UnavailableProductOwnerBindingLookup>());
        services.AddScoped<IProductOwnerBindingReader>(provider =>
            provider.GetRequiredService<UnavailableProductOwnerBindingLookup>());
        services.AddScoped<IRequestAuthorizationStore, UnavailableRequestAuthorizationStore>();
        services.AddScoped<IRecoveryContactStore, UnavailableRecoveryContactStore>();
        services.AddScoped<IIdentityAccessAuthorizationContract, IdentityAccessAuthorizationContractAdapter>();
        services.AddScoped<IIdentityAccessBootstrapOwnerBindingContract, IdentityAccessAuthorizationContractAdapter>();
        services.AddHttpClient<IRecoveryEmailSender, GoogleGmailRecoveryEmailSender>();
        services.AddSingleton<IRecoveryCodeDigest, HmacRecoveryCodeDigest>();

        var connectionString = configuration.GetConnectionString(ConnectionStringName);
        if (string.IsNullOrWhiteSpace(connectionString))
            return services;

        services.AddDbContext<MdGsmDbContext>(options =>
            options.UseNpgsql(connectionString, npgsql => npgsql.EnableRetryOnFailure(maxRetryCount: 3)));
        services.AddSingleton(_ => NpgsqlDataSource.Create(connectionString));
        services.AddAccountingPostgresPersistence();
        services.AddPersonsInfrastructure();

        // The installer provisions an empty database by design and does not apply
        // application migrations. Do not start a table-dependent retention worker
        // until an operator explicitly enables it after the Persons schema is ready.
        if (configuration.GetValue<bool>("Persons:TemporaryWorkflowRetentionEnabled"))
            services.AddPersonsRetentionWorker();

        // IdentityAccess-owned adapters implement Persons-owned application ports.
        // Persons.Infrastructure has no dependency on IdentityAccess.
        services.AddScoped<IPartySensitiveDataAuthorizer, IdentityAccessPartySensitiveDataAuthorizer>();
        services.AddScoped<IPersonsWorkflowPromotionAuthorizer, IdentityAccessPersonsWorkflowPromotionAuthorizer>();

        services.AddScoped<PostgresIdentityAccessStores>();
        services.AddScoped<IAccountStore>(provider => provider.GetRequiredService<PostgresIdentityAccessStores>());
        services.AddScoped<ISessionStore>(provider => provider.GetRequiredService<PostgresIdentityAccessStores>());
        services.AddScoped<ISessionIdentityResolver, PostgresSessionIdentityResolver>();
        services.AddScoped<ILoginAttemptStore>(provider => provider.GetRequiredService<PostgresIdentityAccessStores>());
        services.AddScoped<IRolePermissionStore>(provider => provider.GetRequiredService<PostgresIdentityAccessStores>());
        services.AddScoped<IAuditWriter>(provider => provider.GetRequiredService<PostgresIdentityAccessStores>());
        services.AddScoped<ISystemPolicyStore>(provider => provider.GetRequiredService<PostgresIdentityAccessStores>());
        services.AddScoped<IDatabaseClock>(provider => provider.GetRequiredService<PostgresIdentityAccessStores>());
        services.AddScoped<IRecoveryStore>(provider => provider.GetRequiredService<PostgresIdentityAccessStores>());
        services.AddScoped<IRecoveryContactStore>(provider => provider.GetRequiredService<PostgresIdentityAccessStores>());
        services.AddScoped<IRequestAuthorizationStore>(provider => provider.GetRequiredService<PostgresIdentityAccessStores>());

        services.AddScoped<PostgresProductOwnerBindingLookup>();
        services.AddScoped<IProductOwnerBindingLookup>(provider =>
            provider.GetRequiredService<PostgresProductOwnerBindingLookup>());
        services.AddScoped<IProductOwnerBindingReader>(provider =>
            provider.GetRequiredService<PostgresProductOwnerBindingLookup>());
        services.AddScoped<IIdentityAccessUnitOfWork, IdentityAccessUnitOfWork>();

        // The dedicated pre-login evaluator is available only when the central
        // database is configured. No HTTP route or Host activation is introduced here.
        services.AddScoped<IIdentityAccessBootstrapOnlyAuthorizationEvaluator, BootstrapOnlyTransactionAuthorizationEvaluator>();
        services.AddScoped<IOrganizationFirstRunBootstrapAuthorization, OrganizationFirstRunBootstrapAuthorizationBridge>();
        return services;
    }

    /// <summary>
    /// Explicitly composes only the Organization first-run bootstrap writer.
    /// This does not enable ordinary Organization runtime endpoints or
    /// resolvers; the caller must be the installer-gated pre-login Setup host.
    /// </summary>
    public static IServiceCollection AddOrganizationFirstRunBootstrapPersistence(
        this IServiceCollection services)
    {
        ArgumentNullException.ThrowIfNull(services);
        return OrganizationPostgresPersistenceRegistration.AddOrganizationFirstRunBootstrapPersistence(services);
    }

    public static IServiceCollection AddIdentityAccessSecurity(
        this IServiceCollection services,
        IConfiguration configuration)
    {
        ArgumentNullException.ThrowIfNull(configuration);
        var privacyDigest = new HmacPrivacyDigest(configuration);
        services.AddSingleton<IPasswordHasher, PlatformPasswordHasher>();
        services.AddSingleton<IAccessTokenFactory, OpaqueAccessTokenFactory>();
        services.AddSingleton<IPrivacyDigest>(privacyDigest);
        services.AddSingleton(TimeProvider.System);
        return services;
    }
}
