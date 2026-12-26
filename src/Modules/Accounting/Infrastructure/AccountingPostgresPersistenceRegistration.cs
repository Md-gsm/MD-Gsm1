using MDGsm.Accounting.Application;
using MDGsm.Accounting.Contracts;
using Microsoft.Extensions.DependencyInjection;

namespace MDGsm.Accounting.Infrastructure;

/// <summary>
/// Registers Accounting-owned PostgreSQL adapters in the host composition root.
/// No endpoint, role, grant, migration runner or activation gate is enabled here.
/// </summary>
public static class AccountingPostgresPersistenceRegistration
{
    public static IServiceCollection AddAccountingPostgresPersistence(this IServiceCollection services)
    {
        ArgumentNullException.ThrowIfNull(services);

        services.AddScoped<PostgresInitialFiscalPeriodPersistenceStore>();
        services.AddScoped<IInitialFiscalPeriodPersistenceStore>(provider =>
            provider.GetRequiredService<PostgresInitialFiscalPeriodPersistenceStore>());
        services.AddScoped<IInitialFiscalPeriodBootstrapService, InitialFiscalPeriodBootstrapService>();

        services.AddScoped<PostgresChartOfAccountsQueryStore>();
        services.AddScoped<IChartOfAccountsQueryStore>(provider =>
            provider.GetRequiredService<PostgresChartOfAccountsQueryStore>());
        services.AddScoped<IChartOfAccountsQueryService, ChartOfAccountsQueryService>();

        services.AddScoped<PostgresOpeningBalancePersistenceStore>();
        services.AddScoped<IOpeningBalancePersistenceStore>(provider =>
            provider.GetRequiredService<PostgresOpeningBalancePersistenceStore>());
        services.AddScoped<IOpeningBalancePostingService, OpeningBalancePostingService>();

        return services;
    }
}
