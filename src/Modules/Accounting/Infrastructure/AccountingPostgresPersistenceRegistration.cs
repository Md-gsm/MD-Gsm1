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

        return services;
    }
}
