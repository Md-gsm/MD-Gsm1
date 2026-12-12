using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

public sealed class O46SecurityProfileStateTests
{
    [Fact]
    public void Software_profile_explicitly_disclaims_hardware_and_anti_rollback_assurance()
    {
        var installationId = Guid.CreateVersion7();
        var profile = O46SecurityProfileState.CreateSoftwareKsp(installationId);

        profile.Validate(installationId);

        Assert.Equal(O46SecurityProfileKind.SoftwareKsp, profile.Kind);
        Assert.Equal(
            O46CounterAssuranceProfile.SoftwareProtectedRollbackable,
            profile.CounterAssurance);
        Assert.False(profile.HardwareBacked);
        Assert.False(profile.HardwareAntiRollback);
        Assert.Null(profile.TpmNvIndex);
        Assert.Null(profile.TpmNvExpectedNameHex);
        Assert.Null(profile.TpmNvExpectedAttributes);
    }

    [Fact]
    public void Software_profile_rejects_hardware_or_TPM_fields()
    {
        var installationId = Guid.CreateVersion7();
        var profile = O46SecurityProfileState.CreateSoftwareKsp(installationId);

        Assert.Throws<InvalidDataException>(() =>
            (profile with { HardwareBacked = true }).Validate(installationId));
        Assert.Throws<InvalidDataException>(() =>
            (profile with { HardwareAntiRollback = true }).Validate(installationId));
        Assert.Throws<InvalidDataException>(() =>
            (profile with { TpmNvIndex = 0x01500020 }).Validate(installationId));
        Assert.Throws<InvalidDataException>(() =>
            (profile with { CounterAssurance = O46CounterAssuranceProfile.HardwareTpmAntiRollback }).Validate(installationId));
    }

    [Fact]
    public void Profile_is_bound_to_exact_installation_id_and_schema_version()
    {
        var installationId = Guid.CreateVersion7();
        var profile = O46SecurityProfileState.CreateSoftwareKsp(installationId);

        Assert.Throws<InvalidDataException>(() =>
            profile.Validate(Guid.CreateVersion7()));
        Assert.Throws<InvalidDataException>(() =>
            (profile with { SchemaVersion = 2 }).Validate(installationId));
    }
}
