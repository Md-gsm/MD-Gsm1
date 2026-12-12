using System.Security.Principal;
using System.Runtime.Versioning;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using MDGsm.Api;

namespace MDGsm.Api;

/// <summary>
/// One-time, fail-closed O-46 hardware profile provisioning. The Setup process
/// runs under LocalSystem: PCP keys are created first, the recoverable TPM
/// Intent drives persistent objects and NV counter, then the DPAPI-protected
/// HardwarePcpTpm profile is published before the Intent is retired.
/// </summary>
[SupportedOSPlatform("windows")]
internal static class O46TpmProvisioningCli
{
    public static O46SecurityProfileState Provision(
        string installationText,
        string expectedSetupSidText)
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("O-46 TPM provisioning is Windows-only.");

        if (!Guid.TryParseExact(installationText, "D", out var installationId) ||
            !IsUuidV7(installationId))
            throw new ArgumentException("O-46 TPM provisioning requires the persisted RFC 9562 UUIDv7 InstallationId.");

        SecurityIdentifier setupSid;
        try
        {
            setupSid = new SecurityIdentifier(expectedSetupSidText);
        }
        catch (ArgumentException exception)
        {
            throw new ArgumentException("The exact authorized Setup SID is malformed.", nameof(expectedSetupSidText), exception);
        }

        using var identity = WindowsIdentity.GetCurrent(TokenAccessLevels.Query);
        if (identity.User is null ||
            (!identity.User.Equals(setupSid) && !identity.IsSystem))
            throw new UnauthorizedAccessException(
                "O-46 TPM provisioning requires the exact original Setup identity or LocalSystem.");

        if (!identity.IsSystem)
            throw new UnauthorizedAccessException(
                "PCP machine-key provisioning must run in the LocalSystem Setup context.");

        const string serviceName = "MDGsmApi";
        var serviceSid = new NTAccount("NT SERVICE", serviceName)
            .Translate(typeof(SecurityIdentifier)) as SecurityIdentifier
            ?? throw new InvalidOperationException("The MDGsmApi Service SID could not be resolved.");

        var journalDirectory = Path.GetFullPath(Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
            "MD-Gsm", "IdentityAccess", "O46", "Journal", installationId.ToString("N")));
        var directoryPolicy = new O46WindowsJournalDirectoryPolicy(serviceSid);
        directoryPolicy.ValidateRoot(journalDirectory, installationId);
        var binding = O46TpmNvProvisioningContract.CreateDefaultBinding();
        var selectedProfile = O46WindowsSecurityProfileStore.SelectOrReadProfile(
            journalDirectory, installationId, serviceSid, directoryPolicy,
            O46SecurityProfileKind.HardwarePcpTpm);
        if (selectedProfile.Kind != O46SecurityProfileKind.HardwarePcpTpm)
            throw new InvalidOperationException(
                "The immutable O-46 profile choice is Software KSP; hardware upgrade is forbidden.");

        var profilePath = O46WindowsSecurityProfileStore.GetPath(journalDirectory);
        if (File.Exists(profilePath))
        {
            var existing = O46WindowsSecurityProfileStore.ReadExisting(
                journalDirectory, installationId, serviceSid, directoryPolicy);
            if (existing.Kind != O46SecurityProfileKind.HardwarePcpTpm)
                throw new InvalidOperationException(
                    "The existing O-46 profile is Software KSP. Repair cannot silently upgrade or replace the selected profile.");
            _ = O46WindowsPcpJournalKeyProvisioner.ValidateExisting(installationId, serviceSid);
            return existing;
        }

        // CNG PCP keys are durable and installation-scoped. If the process
        // stops after creating one key, an exact retry validates it and creates
        // only its missing partner; it never replaces private material.
        _ = O46WindowsPcpJournalKeyProvisioner.ProvisionNew(installationId, serviceSid);

        var intentStore = new O46WindowsDpapiProvisioningIntentStore(
            installationId, setupSid);
        var sessionFactory = new O46WindowsTssTpmProvisioningSessionFactory(
            new O46WindowsTbsOwnerHierarchyAuthorizationSource());
        var metadataProvisioner = new O46WindowsDpapiRuntimeMetadataProvisioner(serviceName);
        var coordinator = new O46TpmProvisioningCoordinator(
            installationId, binding, intentStore, sessionFactory, metadataProvisioner);

        O46SecurityProfileState? committedProfile = null;
        coordinator.RunToCompletion(() =>
        {
            // The profile marker is published only after exact TPM Names,
            // NV-counter and final metadata readback have committed. If this
            // callback fails, the terminal Intent remains for an exact retry.
            committedProfile = O46WindowsSecurityProfileStore.CommitHardwarePcpTpmProfile(
                journalDirectory, installationId, serviceSid, binding, directoryPolicy);
        });

        return committedProfile ??
            O46WindowsSecurityProfileStore.ReadExisting(
                journalDirectory, installationId, serviceSid, directoryPolicy);
    }

    public static O46SecurityProfileState SelectProfile(
        string installationText,
        string serviceSidText,
        string proposedProfileText)
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("O-46 profile selection is Windows-only.");
        if (!Guid.TryParseExact(installationText, "D", out var installationId) ||
            !IsUuidV7(installationId))
            throw new ArgumentException("O-46 profile selection requires the persisted UUIDv7 InstallationId.");

        SecurityIdentifier serviceSid;
        try
        {
            serviceSid = new SecurityIdentifier(serviceSidText);
        }
        catch (ArgumentException exception)
        {
            throw new ArgumentException("The exact MDGsmApi Service SID is malformed.", nameof(serviceSidText), exception);
        }

        var expectedServiceSid = new NTAccount("NT SERVICE", "MDGsmApi")
            .Translate(typeof(SecurityIdentifier)) as SecurityIdentifier
            ?? throw new InvalidOperationException("The MDGsmApi Service SID could not be resolved.");
        if (!serviceSid.Equals(expectedServiceSid))
            throw new UnauthorizedAccessException("O-46 profile selection accepts only the exact MDGsmApi Service SID.");

        using var identity = WindowsIdentity.GetCurrent(TokenAccessLevels.Query);
        if (!identity.IsSystem)
            throw new UnauthorizedAccessException("O-46 provider selection must run in the LocalSystem Setup context.");

        var proposedKind = proposedProfileText switch
        {
            "SOFTWARE_KSP_ROLLBACKABLE" => O46SecurityProfileKind.SoftwareKsp,
            "HARDWARE_PCP_TPM" => O46SecurityProfileKind.HardwarePcpTpm,
            _ => throw new ArgumentException("The proposed O-46 profile kind is not recognized.", nameof(proposedProfileText))
        };
        var journalDirectory = Path.GetFullPath(Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
            "MD-Gsm", "IdentityAccess", "O46", "Journal", installationId.ToString("N")));
        var directoryPolicy = new O46WindowsJournalDirectoryPolicy(serviceSid);
        return O46WindowsSecurityProfileStore.SelectOrReadProfile(
            journalDirectory, installationId, serviceSid, directoryPolicy, proposedKind);
    }

    public static O46SecurityProfileState ValidateExisting(
        string installationText,
        string serviceSidText)
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("O-46 security-profile validation is Windows-only.");
        if (!Guid.TryParseExact(installationText, "D", out var installationId) ||
            !IsUuidV7(installationId))
            throw new ArgumentException("O-46 profile validation requires the persisted UUIDv7 InstallationId.");

        SecurityIdentifier serviceSid;
        try
        {
            serviceSid = new SecurityIdentifier(serviceSidText);
        }
        catch (ArgumentException exception)
        {
            throw new ArgumentException("The exact MDGsmApi Service SID is malformed.", nameof(serviceSidText), exception);
        }
        var journalDirectory = Path.GetFullPath(Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
            "MD-Gsm", "IdentityAccess", "O46", "Journal", installationId.ToString("N")));
        var directoryPolicy = new O46WindowsJournalDirectoryPolicy(serviceSid);
        var profile = O46WindowsSecurityProfileStore.ReadExisting(
            journalDirectory, installationId, serviceSid, directoryPolicy);

        if (profile.Kind == O46SecurityProfileKind.SoftwareKsp)
        {
            O46WindowsSecurityProfileStore.ValidateSoftwareResources(
                journalDirectory, installationId, serviceSid, directoryPolicy);
        }
        else if (profile.Kind == O46SecurityProfileKind.HardwarePcpTpm)
        {
            _ = O46WindowsPcpJournalKeyProvisioner.ValidateExisting(installationId, serviceSid);
            var metadataDirectory = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
                "MD-Gsm", "IdentityAccess", "O46", "Secrets", installationId.ToString("N"));
            var metadataPath = Path.Combine(metadataDirectory, "tpm-auth.o46");
            if (!File.Exists(metadataPath) ||
                (File.GetAttributes(metadataPath) & FileAttributes.ReparsePoint) != 0)
                throw new InvalidDataException("The O-46 hardware profile has no protected TPM runtime metadata file.");
        }
        else
        {
            throw new InvalidDataException("The O-46 profile kind is not supported by this Setup version.");
        }

        return profile;
    }

    private static bool IsUuidV7(Guid value)
    {
        if (value == Guid.Empty) return false;
        var text = value.ToString("D");
        return text[14] == '7' && text[19] is '8' or '9' or 'a' or 'b';
    }
}
