using MDGsm.IdentityAccess.Application;
using MDGsm.IdentityAccess.Contracts;
using MDGsm.Infrastructure.IdentityAccess;
using MDGsm.Persons.Application;
using MDGsm.Persons.Infrastructure;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.DependencyInjection.Extensions;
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
        services.AddHttpClient<IRecoveryEmailSender, GoogleGmailRecoveryEmailSender>();

        var connectionString = configuration.GetConnectionString(ConnectionStringName);
        if (string.IsNullOrWhiteSpace(connectionString))
        {
            services.TryAddSingleton<UnavailableProductOwnerBindingLookup>();
            services.TryAddSingleton<IProductOwnerBindingLookup>(
                provider => provider.GetRequiredService<UnavailableProductOwnerBindingLookup>());
            services.TryAddSingleton<IProductOwnerBindingReader>(
                provider => provider.GetRequiredService<UnavailableProductOwnerBindingLookup>());
            services.AddScoped<IRequestAuthorizationStore, UnavailableRequestAuthorizationStore>();
            services.AddScoped<IIdentityAccessAuthorizationContract, IdentityAccessAuthorizationContractAdapter>();
            return services;
        }

        services.AddDbContext<MdGsmDbContext>(options =>
            options.UseNpgsql(connectionString, npgsql => npgsql.EnableRetryOnFailure(maxRetryCount: 3)));
        services.AddSingleton(_ => NpgsqlDataSource.Create(connectionString));
        // The authoritative binding reader is source-connected. It returns Unavailable
        // until reserved Migration 0010 is installed and the target catalog/ACL
        // contract is proven; it never infers NotBound from a missing schema.
        services.AddScoped<PostgresProductOwnerBindingLookup>();
        services.Replace(ServiceDescriptor.Scoped<IProductOwnerBindingLookup>(
            provider => provider.GetRequiredService<PostgresProductOwnerBindingLookup>()));
        services.AddScoped<IProductOwnerBindingReader>(
            provider => provider.GetRequiredService<PostgresProductOwnerBindingLookup>());
        services.AddPersonsInfrastructure();

        // IdentityAccess owns the authorization contract and adapter; Persons owns its
        // application ports and infrastructure. The boundary is joined only in this host.
        services.AddScoped<IRequestAuthorizationStore>(
            provider => provider.GetRequiredService<PostgresIdentityAccessStores>());
        services.AddScoped<IIdentityAccessAuthorizationContract, IdentityAccessAuthorizationContractAdapter>();

        services.AddScoped<IPartySensitiveDataAuthorizer, IdentityAccessPartySensitiveDataAuthorizer>();
        services.AddScoped<IPersonsWorkflowPromotionAuthorizer, IdentityAccessPersonsWorkflowPromotionAuthorizer>();

        services.AddSingleton<PostgresIdentityAccessResourceResolver>();
        services.AddScoped<IIdentityAccessRecordAccess, IdentityAccessRecordAccessResolver>();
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
        services.AddScoped<IIdentityAccessUnitOfWork, IdentityAccessUnitOfWork>();
        return services;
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