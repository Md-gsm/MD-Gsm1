using System;
using System.IO;
using Xunit;

namespace MDGsm.Domain.Tests.Setup;

public sealed class FirstRunStartupNoReentryTests
{
    [Fact]
    public void Startup_routes_only_a_valid_incomplete_installer_state_to_wizard()
    {
        var root = FindRepositoryRoot();
        var startup = File.ReadAllText(Path.Combine(root, "src", "Host", "Desktop", "O46OwnerBootstrapStartup.cs"));
        var app = File.ReadAllText(Path.Combine(root, "src", "Host", "Desktop", "App.xaml.cs"));
        var wizard = File.ReadAllText(Path.Combine(root, "src", "Host", "Desktop", "O46OwnerBootstrapWizardWindow.cs"));

        Assert.Contains("var progress = ReadSetupProgress();", startup);
        Assert.Contains("InitialSetupStartupRouter.Classify(", startup);
        Assert.Contains("InitialSetupStartupRoute.Login => O46StartupRoute.Login", startup);
        Assert.Contains("InitialSetupStartupRoute.Wizard => O46StartupRoute.Wizard", startup);
        Assert.Contains("_ => O46StartupRoute.Blocked", startup);
        Assert.Contains("ClassifyStartup() == O46StartupRoute.Wizard", startup);
        Assert.Contains("O46OwnerBootstrapStartup.ClassifyStartup()", app);
        Assert.Contains("startupRoute == O46StartupRoute.Blocked", app);
        Assert.Contains("SetupCompleted += async", app);
        Assert.Contains("await ContinueSetupAsync();", wizard);
        Assert.Contains("ShowLoginFlowAsync(wizard)", app);
        Assert.Contains("O46OwnerBootstrapStartup.ClassifyStartup() != O46StartupRoute.Wizard", wizard);
    }

    [Fact]
    public void Legacy_v1_and_incomplete_or_corrupt_states_cannot_claim_terminal_completion()
    {
        var root = FindRepositoryRoot();
        var startup = File.ReadAllText(Path.Combine(root, "src", "Host", "Desktop", "O46OwnerBootstrapStartup.cs"));

        Assert.Contains("schemaVersionNumber == 2 && completedReceipt && CompletedReferencesMatch(receipts)", startup);
        Assert.Contains("statusText != \"Completed\" && hasCompletedReceipt", startup);
        Assert.Contains("pendingAttempt.ValueKind != JsonValueKind.Null", startup);
        Assert.Contains("parsedInstallationId == Guid.Empty", startup);
        Assert.Contains("parsedOperationId == Guid.Empty", startup);
    }

    private static string FindRepositoryRoot()
    {
        for (var directory = new DirectoryInfo(AppContext.BaseDirectory);
             directory is not null;
             directory = directory.Parent)
        {
            if (File.Exists(Path.Combine(directory.FullName, "src", "Host", "Desktop", "App.xaml.cs")))
                return directory.FullName;
        }

        throw new DirectoryNotFoundException("Could not locate the MD-Gsm1 repository root for startup regression tests.");
    }
}
