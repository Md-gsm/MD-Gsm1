using MDGsm.Application.Setup;
using Xunit;

namespace MDGsm.Domain.Tests.Setup;

public sealed class InitialSetupStartupRouterTests
{
    [Theory]
    [InlineData("application-close", true)]
    [InlineData("application-restart", true)]
    [InlineData("windows-restart", true)]
    [InlineData("installer-repair", true)]
    [InlineData("retry-after-unknown-commit", true)]
    [InlineData("stale-installer-wizard-flag", true)]
    [InlineData("installer-cleared-wizard-flag", false)]
    public void Completed_lifecycle_always_routes_to_login(string scenario, bool showWizardHint)
    {
        var route = InitialSetupStartupRouter.Classify(
            lifecycleStateValid: true,
            setupCompleted: true,
            showWizardHint: showWizardHint,
            securityProfileValid: true,
            installationIdentityValid: true);

        Assert.True(route == InitialSetupStartupRoute.Login, $"Scenario '{scenario}' must route to Login.");
    }

    [Fact]
    public void Valid_incomplete_installer_bound_lifecycle_routes_to_wizard()
    {
        Assert.Equal(
            InitialSetupStartupRoute.Wizard,
            InitialSetupStartupRouter.Classify(
                lifecycleStateValid: true,
                setupCompleted: false,
                showWizardHint: true,
                securityProfileValid: true,
                installationIdentityValid: true));
    }

    [Theory]
    [InlineData(false, true, true, true, true)]
    [InlineData(true, false, false, true, true)]
    [InlineData(true, false, true, false, true)]
    [InlineData(true, false, true, true, false)]
    public void Missing_corrupt_or_unbound_state_never_reopens_wizard(
        bool lifecycleStateValid,
        bool setupCompleted,
        bool showWizardHint,
        bool securityProfileValid,
        bool installationIdentityValid)
    {
        Assert.Equal(
            InitialSetupStartupRoute.Blocked,
            InitialSetupStartupRouter.Classify(
                lifecycleStateValid,
                setupCompleted,
                showWizardHint,
                securityProfileValid,
                installationIdentityValid));
    }
}
