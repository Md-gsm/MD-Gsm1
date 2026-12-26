using MDGsm.Organization.Application;
using MDGsm.Organization.Contracts;
using Microsoft.Extensions.DependencyInjection;
using Npgsql;

namespace MDGsm.Organization.Infrastructure;

/// <summary>
/// Registers Organization PostgreSQL adapters in a composition root. This is not
/// called by the API or another host until its separate runtime gate is accepted.
/// </summary>
public static class OrganizationPostgresPersistenceRegistration
{
    public static IServiceCollection AddOrganizationPostgresPersistence(
        this IServiceCollection services,
        NpgsqlDataSource dataSource)
    {
        ArgumentNullException.ThrowIfNull(services);
        ArgumentNullException.ThrowIfNull(dataSource);
        services.AddSingleton(dataSource);
        return services.AddOrganizationPostgresPersistence();
    }

    /// <summary>
    /// Registers only the Organization-owned first-run bootstrap writer and
    /// its transaction/history dependencies. This narrow composition is safe
    /// for the pre-login Setup flow and does not activate ordinary Organization
    /// runtime handlers, resolvers, retention or API capabilities.
    /// </summary>
    public static IServiceCollection AddOrganizationFirstRunBootstrapPersistence(
        this IServiceCollection services)
    {
        ArgumentNullException.ThrowIfNull(services);

        services.AddScoped<PostgresOrganizationUnitOfWork>();
        services.AddScoped<IOrganizationUnitOfWork>(
            provider => provider.GetRequiredService<PostgresOrganizationUnitOfWork>());
        services.AddScoped<PostgresOrganizationHistoryStore>();
        services.AddScoped<IOrganizationHistoryWriter>(
            provider => provider.GetRequiredService<PostgresOrganizationHistoryStore>());
        services.AddScoped<IFirstRunOrganizationBootstrapService, PostgresFirstRunOrganizationBootstrapService>();
        return services;
    }

    /// <summary>
    /// Registers the bounded account-to-Branch/Warehouse assignment persistence used
    /// by the owner account-creation and access-management host endpoints. It does not
    /// activate ordinary Organization CRUD, retention workers or G1 scope resolvers.
    /// </summary>
    public static IServiceCollection AddOrganizationAccountAccessAdministration(
        this IServiceCollection services)
    {
        ArgumentNullException.ThrowIfNull(services);

        services.AddScoped<PostgresOrganizationHistoryStore>();
        services.AddScoped<IOrganizationHistoryWriter>(
            provider => provider.GetRequiredService<PostgresOrganizationHistoryStore>());
        services.AddScoped<IOrganizationAccountAccessAdministration, PostgresOrganizationAccountAccessAdministration>();
        services.AddScoped<IOrganizationAccountAssignmentWorkflow, PostgresOrganizationAccountAssignmentWorkflow>();
        return services;
    }

    /// <summary>
    /// Registers Organization adapters against the NpgsqlDataSource already
    /// owned by the host. This avoids creating a second pool when Platform
    /// composes first-run Organization with the central API persistence.
    /// </summary>
    public static IServiceCollection AddOrganizationPostgresPersistence(
        this IServiceCollection services)
    {
        ArgumentNullException.ThrowIfNull(services);

        services.AddScoped<PostgresOrganizationUnitOfWork>();
        services.AddScoped<IOrganizationUnitOfWork>(
            provider => provider.GetRequiredService<PostgresOrganizationUnitOfWork>());

        services.AddScoped<PostgresOrganizationHistoryStore>();
        services.AddScoped<IOrganizationHistoryWriter>(
            provider => provider.GetRequiredService<PostgresOrganizationHistoryStore>());
        services.AddScoped<IOrganizationHistoryReader>(
            provider => provider.GetRequiredService<PostgresOrganizationHistoryStore>());

        services.AddScoped<PostgresOrganizationLegalHoldStore>();
        services.AddScoped<IOrganizationLegalHoldCaseRepository>(
            provider => provider.GetRequiredService<PostgresOrganizationLegalHoldStore>());
        services.AddScoped<IOrganizationLegalHoldCaseQueryRepository>(
            provider => provider.GetRequiredService<PostgresOrganizationLegalHoldStore>());
        services.AddScoped<IOrganizationLegalHoldIdempotencyStore>(
            provider => provider.GetRequiredService<PostgresOrganizationLegalHoldStore>());
        services.AddScoped<IOrganizationResourceIdempotencyStore>(
            provider => provider.GetRequiredService<PostgresOrganizationLegalHoldStore>());
        services.AddScoped<IOrganizationLegalHoldCoverageReader>(
            provider => provider.GetRequiredService<PostgresOrganizationLegalHoldStore>());
        services.AddScoped<IOrganizationLegalHoldPolicy>(
            provider => provider.GetRequiredService<PostgresOrganizationLegalHoldStore>());

        services.AddScoped<IOrganizationRetentionEvidenceReader, PostgresOrganizationRetentionEvidenceReader>();
        services.AddScoped<IOrganizationRetentionPolicy, OrganizationRetentionPolicyService>();
        services.AddScoped<OrganizationAtomicOperationService>();
        services.AddScoped<IFirstRunOrganizationBootstrapService, PostgresFirstRunOrganizationBootstrapService>();
        return services;
    }
}
