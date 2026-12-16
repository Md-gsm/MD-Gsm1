using System;

namespace MDGsm.Api;

/// <summary>
/// Installer-bound identity for the active first-run continuation endpoint.
/// All three values are resolved from protected server configuration/state;
/// no client or Wizard field can choose them.
/// </summary>
public sealed class InitialSetupInstallationContext
{
    public InitialSetupInstallationContext(Guid installationId, Guid setupOperationId, string authorizedOperatorSid)
    {
        if (installationId == Guid.Empty)
            throw new ArgumentException("InstallationId is required.", nameof(installationId));
        if (setupOperationId == Guid.Empty)
            throw new ArgumentException("SetupOperationId is required.", nameof(setupOperationId));
        ArgumentException.ThrowIfNullOrWhiteSpace(authorizedOperatorSid);

        InstallationId = installationId;
        SetupOperationId = setupOperationId;
        AuthorizedOperatorSid = authorizedOperatorSid;
    }

    public Guid InstallationId { get; }
    public Guid SetupOperationId { get; }
    public string AuthorizedOperatorSid { get; }
}
