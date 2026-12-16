using System.Security.Principal;
using System.Security.Cryptography;
using System.Runtime.Versioning;
using MDGsm.IdentityAccess.Application;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using MDGsm.Application.Setup;
using MDGsm.Infrastructure.Persistence;
using MDGsm.Organization.Infrastructure;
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

        var serviceSid = new NTAccount("NT SERVICE", PersonsApiServiceIdentity.ApiServiceName)
            .Translate(typeof(SecurityIdentifier)) as SecurityIdentifier
            ?? throw new InvalidOperationException("The MD-Gsm API Windows Service SID could not be resolved.");

        var journalDirectory = Path.GetFullPath(Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
            "MD-Gsm", "IdentityAccess", "O46", "Journal", installationId.ToString("N")));
        var connectionString = configuration.GetConnectionString(PersistenceRegistration.ConnectionStringName);
        if (string.IsNullOrWhiteSpace(connectionString))
            throw new InvalidOperationException("O-46 requires the server-owned API PostgreSQL connection string.");

        var directoryPolicy = new O46WindowsJournalDirectoryPolicy(serviceSid);
        var securityProfile = O46WindowsSecurityProfileStore.ReadExisting(
            journalDirectory, installationId, serviceSid, directoryPolicy);
        services.AddSingleton(serviceSid);
        services.AddSingleton(securityProfile);
        services.AddSingleton<IO46JournalDirectoryPolicy>(directoryPolicy);

        var setupStatePath = Path.GetFullPath(Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
            "MD-Gsm", "Provisioning", "Setup", "setup-state.json"));

        // The Owner and Platform writers update this one file in place and keep
        // a protected prior snapshot. Reconcile that shared snapshot before the
        // API tries to parse SetupOperationId; otherwise a process death between
        // SetLength/Write and read-back could prevent the recovery service itself
        // from starting.
        RecoverInterruptedCentralSetupStateBeforeO46Startup(setupStatePath, installationId);

        if (!File.Exists(setupStatePath))
            throw new FileNotFoundException("The installer-owned Central Setup lifecycle state is missing; O-46 cannot start.", setupStatePath);
        var setupStateAttributes = File.GetAttributes(setupStatePath);
        if ((setupStateAttributes & (FileAttributes.Directory | FileAttributes.ReparsePoint)) != 0)
            throw new UnauthorizedAccessException("The Central Setup lifecycle state must be a regular, non-reparse file.");
        var setupStateInfo = new FileInfo(setupStatePath);
        if (setupStateInfo.Length is <= 0 or > 64 * 1024)
            throw new InvalidDataException("The Central Setup lifecycle state is outside its fixed size limit.");
        var setupStateBytes = File.ReadAllBytes(setupStatePath);
        Guid setupOperationId;
        try
        {
            if (setupStateBytes.Length is <= 0 or > 64 * 1024)
                throw new InvalidDataException("The Central Setup lifecycle state changed size while being read.");
            setupOperationId = O46CentralSetupStateDocument.ReadSetupOperationIdForServiceStartup(setupStateBytes, installationId);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(setupStateBytes);
        }

        var authorizedOperatorSid = section["AuthorizedOperatorSid"];
        if (!string.IsNullOrWhiteSpace(authorizedOperatorSid))
        {
            services.AddSingleton(new InitialSetupInstallationContext(
                installationId, setupOperationId, authorizedOperatorSid));
        }

        services.AddSingleton<IO46OwnerBootstrapSetupReceiptWriter>(_ =>
            new O46FileOwnerBootstrapSetupReceiptWriter(setupStatePath, installationId, setupOperationId));

        // Platform and O-46 share this exact installer-owned file and writer gate.
        // No second state file or independent Owner-only write path is introduced.
        services.AddSingleton<O46FileInitialSetupLifecycleStore>(_ =>
            new O46FileInitialSetupLifecycleStore(setupStatePath, installationId));
        services.AddSingleton<IInitialSetupLifecycleStore>(provider =>
            provider.GetRequiredService<O46FileInitialSetupLifecycleStore>());
        services.AddSingleton<IInitialSetupInputSnapshotStore>(provider =>
            provider.GetRequiredService<O46FileInitialSetupLifecycleStore>());

        // Platform now composes the actual owner-owned first-run persistence
        // adapters. The central NpgsqlDataSource was created once by
        // AddMdGsmPersistence; Organization reuses it and Accounting is already
        // registered by that same persistence composition.
        services.AddOrganizationFirstRunBootstrapPersistence();
        services.AddScoped<InitialSetupLocalContinuationProofContext>();
        services.AddScoped<IInitialSetupOwnerReceiptReader, PostgresInitialSetupOwnerReceiptReader>();
        services.AddScoped<IInitialSetupOrganizationBootstrapPort, PostgresInitialSetupOrganizationBootstrapPort>();
        services.AddScoped<IInitialSetupFiscalPeriodBootstrapPort, PostgresInitialSetupFiscalPeriodBootstrapPort>();
        services.AddScoped<InitialSetupModuleCoordinator>();

        if (securityProfile.Kind == O46SecurityProfileKind.SoftwareKsp)
        {
            if (securityProfile.CounterAssurance != O46CounterAssuranceProfile.SoftwareProtectedRollbackable ||
                securityProfile.HardwareBacked || securityProfile.HardwareAntiRollback)
                throw new InvalidOperationException("The O-46 software profile does not declare the required rollbackable assurance.");

            O46WindowsSecurityProfileStore.ValidateSoftwareResources(
                journalDirectory, installationId, serviceSid, directoryPolicy);

            services.AddSingleton<IO46JournalProtector>(_ =>
                O46WindowsCngJournalProtector.OpenExistingSoftwareKspMachineKeys(serviceSid, installationId));
            services.AddSingleton<IO46MonotonicCounter>(_ =>
                new O46WindowsSoftwareMonotonicCounter(journalDirectory, installationId, directoryPolicy));
        }
        else if (securityProfile.Kind == O46SecurityProfileKind.HardwarePcpTpm)
        {
            var binding = new O46TpmNvCounterBinding(
                securityProfile.TpmNvIndex!.Value,
                securityProfile.TpmNvExpectedNameHex!,
                securityProfile.TpmNvExpectedAttributes!.Value,
                O46TpmNvAuthorizationMode.NvIndexAuthValue).Validate();
            if (binding.AuthorizationMode != O46TpmNvAuthorizationMode.NvIndexAuthValue)
                throw new InvalidOperationException("O-46 Runtime requires the pinned NV-index AuthValue; Owner-Hierarchy Authorization is provisioning-only.");

            var tpmSecretDirectory = Path.GetFullPath(Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
                "MD-Gsm", "IdentityAccess", "O46", "Secrets", installationId.ToString("N")));

            services.AddSingleton(binding);
            services.AddSingleton<IO46TpmMetadataSecretStore>(_ =>
                new O46WindowsDpapiMachineSecretStore(tpmSecretDirectory, installationId, serviceSid));
            services.AddSingleton<O46WindowsDpapiTpmAuthProvider>(provider =>
                new O46WindowsDpapiTpmAuthProvider(
                    provider.GetRequiredService<IO46TpmMetadataSecretStore>(),
                    binding,
                    installationId));
            services.AddSingleton<IO46TpmNvAuthorizationProvider>(provider =>
                provider.GetRequiredService<O46WindowsDpapiTpmAuthProvider>());
            services.AddSingleton<IO46TpmNvCounterBaselineProvider>(provider =>
                provider.GetRequiredService<O46WindowsDpapiTpmAuthProvider>());
            services.AddSingleton<IO46JournalProtector>(_ =>
                O46WindowsCngJournalProtector.OpenExistingPcpMachineKeys(serviceSid, installationId));
            services.AddSingleton<IO46TpmNvCounterSessionFactory, O46TssTpmNvCounterSessionFactory>();
            services.AddSingleton<IO46MonotonicCounter>(provider =>
                new O46Tpm2NvMonotonicCounter(
                    binding,
                    provider.GetRequiredService<IO46TpmNvCounterBaselineProvider>()
                        .GetInitialCounterBaseline(binding.NvIndex),
                    provider.GetRequiredService<IO46TpmNvCounterSessionFactory>()));
        }
        else
        {
            throw new InvalidOperationException("The O-46 security profile kind is not supported by this Runtime.");
        }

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
                installationId,
                setupOperationId));
        services.AddSingleton<InitialSetupLocalContinuationVerifier>(provider =>
            new InitialSetupLocalContinuationVerifier(
                provider.GetRequiredService<IO46OwnerBootstrapJournal>(),
                provider.GetRequiredService<IO46OwnerBootstrapSetupReceiptWriter>(),
                provider.GetRequiredService<O46ServiceProcessIdentity>(),
                installationId,
                setupOperationId));

        return services;
    }

    private static void RecoverInterruptedCentralSetupStateBeforeO46Startup(
        string setupStatePath,
        Guid installationId)
    {
        var backupPath = setupStatePath + ".owner-write-backup";
        if (!File.Exists(backupPath))
            return;

        var attributes = File.GetAttributes(backupPath);
        if ((attributes & (FileAttributes.Directory | FileAttributes.ReparsePoint)) != 0)
            throw new InvalidDataException("The shared Central Setup recovery snapshot is not a regular file.");
        var backupInfo = new FileInfo(backupPath);
        if (!backupInfo.Exists || backupInfo.Length is <= 0 or > 64 * 1024)
            throw new InvalidDataException("The shared Central Setup recovery snapshot is outside its fixed size limit.");

        var backupBytes = File.ReadAllBytes(backupPath);
        Guid setupOperationId;
        try
        {
            if (backupBytes.Length is <= 0 or > 64 * 1024)
                throw new InvalidDataException("The shared Central Setup recovery snapshot changed size while being read.");
            // The protected backup is the prior committed snapshot. Its immutable
            // operation ID selects the lifecycle projection to reconcile; it does
            // not authorize an Owner claim or a new operation.
            setupOperationId = O46CentralSetupStateDocument.ReadSetupOperationIdForServiceStartup(
                backupBytes, installationId);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(backupBytes);
        }

        var lifecycleStore = new O46FileInitialSetupLifecycleStore(setupStatePath, installationId);
        var lease = CentralSetupStateWriteLock.AcquireAsync(
            setupStatePath, installationId, CancellationToken.None)
            .AsTask().GetAwaiter().GetResult();
        try
        {
            lifecycleStore.RecoverSharedBackupUnderLockAsync(
                setupOperationId, lease.Stream, CancellationToken.None)
                .AsTask().GetAwaiter().GetResult();
        }
        finally
        {
            lease.DisposeAsync().AsTask().GetAwaiter().GetResult();
        }
    }
}
