using System.Security.Cryptography;
using System.Security.Principal;
using System.Runtime.Versioning;
using Microsoft.Win32;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;

namespace MDGsm.Api;

/// <summary>
/// Elevated, one-shot installer entry point for O-46 TPM provisioning.
/// This type is never registered in the API Runtime dependency container.
/// </summary>
[SupportedOSPlatform("windows")]
internal static class O46TpmProvisioningCli
{
    private const string RegistryPath = @"SOFTWARE\MD-Gsm\IdentityAccess\O46";

    public static void Provision(string installationText, string expectedSetupSidText)
    {
        if (!Guid.TryParseExact(installationText, "D", out var installationId) ||
            installationId == Guid.Empty)
        {
            throw new ArgumentException("O-46 Setup requires a canonical non-empty InstallationId.", nameof(installationText));
        }

        using var setupIdentity = WindowsIdentity.GetCurrent(TokenAccessLevels.Query);
        var setupSid = setupIdentity.User
            ?? throw new UnauthorizedAccessException("The O-46 Setup process has no Windows SID.");
        var expectedSetupSid = new SecurityIdentifier(expectedSetupSidText);
        if (!setupSid.Equals(expectedSetupSid))
            throw new UnauthorizedAccessException("O-46 TPM provisioning must run under the exact Setup identity recorded for this installation.");

        var principal = new WindowsPrincipal(setupIdentity);
        if (!principal.IsInRole(WindowsBuiltInRole.Administrator))
            throw new UnauthorizedAccessException("O-46 TPM provisioning requires an elevated local Administrator Setup process.");

        using var registry = RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, RegistryView.Registry64);
        using var state = registry.OpenSubKey(RegistryPath, writable: true)
            ?? throw new InvalidOperationException("The installer-owned O-46 registry state was not prepared.");

        var storedInstallationId = state.GetValue("InstallationId") as string;
        var storedOperatorSid = state.GetValue("AuthorizedOperatorSid") as string;
        if (!string.Equals(storedInstallationId, installationId.ToString("D"), StringComparison.OrdinalIgnoreCase) ||
            !string.Equals(storedOperatorSid, setupSid.Value, StringComparison.Ordinal))
        {
            throw new CryptographicException("The installer-owned O-46 InstallationId or authorized Setup SID changed.");
        }

        var markerValue = state.GetValue("Provisioned");
        var provisioned = markerValue is null
            ? 0
            : Convert.ToInt32(markerValue, System.Globalization.CultureInfo.InvariantCulture);
        if (provisioned is not 0 and not 1)
            throw new InvalidDataException("The O-46 provisioning completion marker is invalid.");

        var binding = O46TpmNvProvisioningContract.CreateDefaultBinding();
        var intentStore = new O46WindowsDpapiProvisioningIntentStore(installationId, setupSid);
        using var pendingIntent = intentStore.TryLoad(binding);

        if (provisioned == 1 && pendingIntent is null)
        {
            var existingMetadataPath = Path.GetFullPath(Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
                "MD-Gsm", "IdentityAccess", "O46", "Secrets", installationId.ToString("N"),
                "tpm-auth.o46"));
            if (!File.Exists(existingMetadataPath) ||
                (File.GetAttributes(existingMetadataPath) & FileAttributes.ReparsePoint) != 0)
            {
                throw new CryptographicException("The O-46 completion marker exists but its immutable runtime metadata file is missing or unsafe.");
            }

            Console.WriteLine("O46_TPM_ALREADY_PROVISIONED");
            return;
        }

        var coordinator = new O46TpmProvisioningCoordinator(
            installationId,
            binding,
            intentStore,
            new O46WindowsTssTpmProvisioningSessionFactory(
                new O46WindowsTbsOwnerHierarchyAuthorizationSource()),
            new O46WindowsDpapiRuntimeMetadataProvisioner());

        coordinator.RunToCompletion(() =>
        {
            // The marker is durable before Intent retirement. If the process
            // dies between these operations, Setup reloads the terminal Intent
            // and completes the same operation without creating new TPM keys.
            using var marker = registry.OpenSubKey(RegistryPath, writable: true)
                ?? throw new InvalidOperationException("The O-46 registry state disappeared before completion.");
            if (!string.Equals(marker.GetValue("InstallationId") as string,
                    installationId.ToString("D"), StringComparison.OrdinalIgnoreCase) ||
                !string.Equals(marker.GetValue("AuthorizedOperatorSid") as string,
                    setupSid.Value, StringComparison.Ordinal))
            {
                throw new CryptographicException("The O-46 installer identity changed before the completion marker could be committed.");
            }
            marker.SetValue("Provisioned", 1, RegistryValueKind.DWord);
            marker.Flush();
        });

        Console.WriteLine("O46_TPM_PROVISIONING_COMPLETE");
    }
}
