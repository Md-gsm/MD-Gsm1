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

        services.AddScoped<PostgresFiscalPeriodLifecycleStore>();
        services.AddScoped<IFiscalPeriodLifecycleStore>(provider =>
            provider.GetRequiredService<PostgresFiscalPeriodLifecycleStore>());
        services.AddScoped<IFiscalPeriodLifecycleService, FiscalPeriodLifecycleService>();

        services.AddScoped<PostgresChartOfAccountsQueryStore>();
        services.AddScoped<IChartOfAccountsQueryStore>(provider =>
            provider.GetRequiredService<PostgresChartOfAccountsQueryStore>());
        services.AddScoped<IChartOfAccountsQueryService, ChartOfAccountsQueryService>();

        services.AddScoped<PostgresAccountClassVocabularyQueryStore>();
        services.AddScoped<IAccountClassVocabularyQueryStore>(provider =>
            provider.GetRequiredService<PostgresAccountClassVocabularyQueryStore>());
        services.AddScoped<IAccountClassVocabularyService, AccountClassVocabularyService>();

        services.AddScoped<PostgresOpeningBalancePersistenceStore>();
        services.AddScoped<IOpeningBalancePersistenceStore>(provider =>
            provider.GetRequiredService<PostgresOpeningBalancePersistenceStore>());
        services.AddScoped<IOpeningBalancePostingService, OpeningBalancePostingService>();

        services.AddScoped<PostgresManualJournalPersistenceStore>();
        services.AddScoped<IManualJournalPersistenceStore>(provider =>
            provider.GetRequiredService<PostgresManualJournalPersistenceStore>());
        services.AddScoped<IManualJournalLifecycleService, ManualJournalLifecycleService>();

        // Generic Posting infrastructure is composed without registering source-module
        // validators or a callable writer. All product events and COA accounts remain
        // BLOCKED until their separate acceptance/release gates are satisfied.
        // Source validation stays tied to the exact active module/event/validator-version tuple.
        // Missing or mismatched registry entries fail closed; this does not enable the writer.
        services.AddScoped<IPostingSourceModuleCatalog, PostgresPostingSourceModuleCatalog>();

        services.AddScoped<IPostingRuleCatalog, PostgresPostingRuleCatalog>();
        services.AddScoped<IAccountCatalog, PostgresAccountCatalog>();
        services.AddScoped<IFiscalPeriodCatalog, PostgresFiscalPeriodCatalog>();
        services.AddScoped<IPostingTaxMatrixCatalog, PostgresPostingTaxMatrixCatalog>();
        services.AddScoped<IPostingAmountCalculator, DeterministicPostingAmountCalculator>();
        services.AddScoped<IGenericPostingPersistenceStore, PostgresGenericPostingPersistenceStore>();

        return services;
    }
}
