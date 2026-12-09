using System.Security.Principal;
using System.Runtime.Versioning;
using MDGsm.IdentityAccess.Application;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using MDGsm.Infrastructure.Persistence;
using MDGsm.Persons.Application;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;

namespace MDGsm.Api;

/// <summary>
/// Composes the complete O-46 application only inside the Windows API service.
/// Every durable/TPM resource is opened in fail-closed mode; this registration
/// does not provision keys, NV indexes, database roles, routines or credentials.
/// </summary>
public static class O46OwnerBootstrapApplicationRegistration
{
    [SupportedOSPlatform("windows")]
    public static IServiceCollection AddO46OwnerBootstrapApplication(
        this IServiceCollection services,
        IConfiguration configuration)
    {
        ArgumentNullException.ThrowIfNull(services);
        ArgumentNullException.ThrowIfNull(configuration);

        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("O-46 bootstrap composition requires Windows.");

        var section = configuration.GetSection("IdentityAccess:O46Bootstrap");
        var installationText = section["InstallationId"];
        if (!Guid.TryParseExact(installationText, "D", out var installationId) ||
            installationId == Guid.Empty)
        {
            throw new InvalidOperationException("O-46 requires the stable, installer-provisioned InstallationId.");
        }

        var expectedName = section["TpmNvExpectedNameHex"];
        var nvIndex = section.GetValue<uint>("TpmNvIndex");
        var expectedAttributes = section.GetValue<uint>("TpmNvExpectedAttributes");
        if (string.IsNullOrWhiteSpace(expectedName) || nvIndex == 0 || expectedAttributes == 0)
            throw new InvalidOperationException("O-46 requires the pinned pre-provisioned TPM NV counter contract.");

        var binding = new O46TpmNvCounterBinding(
            nvIndex,
            expectedName,
            expectedAttributes,
            O46TpmNvAuthorizationMode.NvIndexAuthValue).Validate();
        if (binding.AuthorizationMode != O46TpmNvAuthorizationMode.NvIndexAuthValue)
            throw new InvalidOperationException(
                "O-46 Runtime requires the pinned NV-index AuthValue; Owner-Hierarchy Authorization is provisioning-only.");

        var serviceSid = new NTAccount("NT SERVICE", PersonsApiServiceIdentity.ApiServiceName)
            .Translate(typeof(SecurityIdentifier)) as SecurityIdentifier
            ?? throw new InvalidOperationException("The MD-Gsm API Windows Service SID could not be resolved.");

        var journalDirectory = Path.GetFullPath(Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
            "MD-Gsm", "IdentityAccess", "O46", "Journal", installationId.ToString("N")));

        var connectionString = configuration.GetConnectionString(PersistenceRegistration.ConnectionStringName);
        if (string.IsNullOrWhiteSpace(connectionString))
            throw new InvalidOperationException("O-46 requires the server-owned API PostgreSQL connection string.");

        var tpmSecretDirectory = Path.GetFullPath(Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
            "MD-Gsm", "IdentityAccess", "O46", "Secrets", installationId.ToString("N")));

        services.AddSingleton(binding);
        services.AddSingleton(serviceSid);
        var setupStatePath = Path.GetFullPath(Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
            "MD-Gsm", "Provisioning", "Setup", "setup-state.json"));
        services.AddSingleton<IO46OwnerBootstrapSetupReceiptWriter>(_ =>
            new O46FileOwnerBootstrapSetupReceiptWriter(setupStatePath, installationId));
        services.AddSingleton<IO46TpmMetadataSecretStore>(_ =>
            new O46WindowsDpapiMachineSecretStore(
                tpmSecretDirectory, installationId, serviceSid));
        services.AddSingleton<O46WindowsDpapiTpmAuthProvider>(provider =>
            new O46WindowsDpapiTpmAuthProvider(
                provider.GetRequiredService<IO46TpmMetadataSecretStore>(),
                binding,
                installationId));
        services.AddSingleton<IO46TpmNvAuthorizationProvider>(provider =>
            provider.GetRequiredService<O46WindowsDpapiTpmAuthProvider>());
        services.AddSingleton<IO46TpmNvCounterBaselineProvider>(provider =>
            provider.GetRequiredService<O46WindowsDpapiTpmAuthProvider>());
        // Owner-approved JRN-SEC-01: the local Bootstrap Journal is protected by
        // TPM-backed CNG keys from Microsoft Platform Crypto Provider. OpenExisting
        // validates both persisted keys and their exact Service-SID DACLs. Missing
        // keys or an unprovable DACL fail closed; there is no TSS/DPAPI/software fallback.
        services.AddSingleton<IO46JournalProtector>(_ =>
            O46WindowsCngJournalProtector.OpenExistingMachineKeys(serviceSid));
        services.AddSingleton<IO46TpmNvCounterSessionFactory, O46TssTpmNvCounterSessionFactory>();
        services.AddSingleton<IO46MonotonicCounter>(provider =>
            new O46Tpm2NvMonotonicCounter(
                binding,
                provider.GetRequiredService<IO46TpmNvCounterBaselineProvider>()
                    .GetInitialCounterBaseline(binding.NvIndex),
                provider.GetRequiredService<IO46TpmNvCounterSessionFactory>()));
        services.AddSingleton<IO46JournalDirectoryPolicy>(_ =>
            new O46WindowsJournalDirectoryPolicy(serviceSid));
        services.AddSingleton<O46JournalRecordCodec>();
        services.AddSingleton<O46DurableJournalFileStore>(provider =>
            new O46DurableJournalFileStore(
                journalDirectory,
                installationId,
                provider.GetRequiredService<O46JournalRecordCodec>(),
                provider.GetRequiredService<IO46MonotonicCounter>(),
                provider.GetRequiredService<IO46JournalDirectoryPolicy>()));
        services.AddSingleton<IO46OwnerBootstrapJournal>(provider =>
            new O46DurableOwnerBootstrapJournal(
                provider.GetRequiredService<O46DurableJournalFileStore>(),
                provider.GetRequiredService<O46JournalRecordCodec>(),
                provider.GetRequiredService<O46ServiceProcessIdentity>(),
                installationId));
        services.AddSingleton<O46PostgresRoutineExecutor>(_ =>
            O46PostgresRoutineExecutor.CreateDedicated(connectionString));
        services.AddSingleton<IO46OwnerBootstrapRoutinePort>(provider =>
            provider.GetRequiredService<O46PostgresRoutineExecutor>());
        services.AddSingleton<IO46OwnerBootstrapApplication>(provider =>
            new O46InitialProductOwnerBootstrapCoordinator(
                provider.GetRequiredService<IO46OwnerBootstrapJournal>(),
                provider.GetRequiredService<IO46OwnerBootstrapRoutinePort>(),
                provider.GetRequiredService<IPasswordHasher>(),
                provider.GetRequiredService<O46ServiceProcessIdentity>(),
                installationId));

        return services;
    }
}
