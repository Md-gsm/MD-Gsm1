namespace MDGsm.Application.Setup;

/// <summary>
/// Pure startup routing policy over the installer-bound durable lifecycle.
/// The Desktop host must not infer a fresh installation from missing or
/// corrupt state; Completed always routes to Login regardless of stale
/// installer flags.
/// </summary>
public enum InitialSetupStartupRoute
{
    Wizard = 1,
    Login = 2,
    Blocked = 3
}

public static class InitialSetupStartupRouter
{
    public static InitialSetupStartupRoute Classify(
        bool lifecycleStateValid,
        bool setupCompleted,
        bool showWizardHint,
        bool securityProfileValid,
        bool installationIdentityValid)
    {
        if (!lifecycleStateValid)
            return InitialSetupStartupRoute.Blocked;

        if (setupCompleted)
            return InitialSetupStartupRoute.Login;

        return showWizardHint && securityProfileValid && installationIdentityValid
            ? InitialSetupStartupRoute.Wizard
            : InitialSetupStartupRoute.Blocked;
    }
}
