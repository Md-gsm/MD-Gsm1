namespace MDGsm.Api;

/// <summary>
/// Fail-closed reservation for the not-yet-approved O-46 hardware provisioning command.
/// The former TSS persistent-object provisioner belongs to a DPAPI/NTFS alternative
/// proposal and does not create the Microsoft Platform Crypto Provider CNG key names
/// consumed by the selected Journal runtime. No TPM or NV command may run through
/// this entry point until a PCP-compatible provisioner and protected-DACL proof
/// have been accepted and verified.
/// </summary>
internal static class O46TpmProvisioningCli
{
    public static void Provision(string installationText, string expectedSetupSidText)
    {
        _ = installationText;
        _ = expectedSetupSidText;
        throw new InvalidOperationException(
            "O-46 TPM provisioning is disabled: the selected Journal runtime requires pre-provisioned Microsoft Platform Crypto Provider keys with a verified protected Service-SID DACL. The available TSS persistent-object path is an unapproved alternative and cannot provision those CNG keys. No TPM or NV command was issued.");
    }
}
