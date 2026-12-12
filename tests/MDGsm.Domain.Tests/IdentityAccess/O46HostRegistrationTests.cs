using MDGsm.Api;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

public sealed class O46HostRegistrationTests
{
    [Fact]
    public void Pipe_registration_is_inert_when_activation_flag_is_absent()
    {
        var services = new ServiceCollection();
        var configuration = new ConfigurationBuilder().Build();

        services.AddO46OwnerBootstrapPipe(configuration);

        Assert.DoesNotContain(services, descriptor =>
            descriptor.ServiceType == typeof(O46OwnerBootstrapPipeHostedService));
        Assert.DoesNotContain(services, descriptor =>
            descriptor.ServiceType == typeof(O46OwnerBootstrapPipeWorker));
    }

    [Fact]
    public void Pipe_registration_fails_closed_when_application_composition_is_missing()
    {
        var services = new ServiceCollection();
        var configuration = new ConfigurationBuilder()
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["IdentityAccess:O46Bootstrap:EnablePipe"] = "true",
                ["IdentityAccess:O46Bootstrap:AuthorizedOperatorSid"] = "S-1-5-21-1-2-3-1001"
            })
            .Build();

        Assert.Throws<InvalidOperationException>(
            () => services.AddO46OwnerBootstrapPipe(configuration));

        Assert.DoesNotContain(services, descriptor =>
            descriptor.ServiceType == typeof(O46OwnerBootstrapPipeHostedService));
    }
    [Fact]
    public void Public_runtime_Journal_protector_surface_uses_the_owner_selected_CNG_implementation()
    {
        var infrastructureAssembly = typeof(O46WindowsCngJournalProtector).Assembly;
        var publicImplementations = infrastructureAssembly
            .GetExportedTypes()
            .Where(type => type.IsClass && !type.IsAbstract &&
                typeof(IO46JournalProtector).IsAssignableFrom(type))
            .Select(type => type.Name)
            .ToArray();

        Assert.Equal(
            new[] { nameof(O46WindowsCngJournalProtector) },
            publicImplementations);

        var legacyTssAlternative = infrastructureAssembly.GetType(
            "MDGsm.Infrastructure.IdentityAccess.Bootstrap.O46WindowsTssJournalProtector",
            throwOnError: false);
        Assert.NotNull(legacyTssAlternative);
        Assert.True(typeof(IO46JournalProtector).IsAssignableFrom(legacyTssAlternative));
        Assert.False(legacyTssAlternative.IsPublic);
    }


    [Fact]
    public void Cng_security_descriptor_query_uses_silent_owner_and_dacl_selectors_only()
    {
        if (!OperatingSystem.IsWindows())
            return;

        const int flags = O46WindowsCngJournalProtector.SecurityDescriptorReadFlags;

        Assert.Equal(0x00000045, flags);
        Assert.NotEqual(0, flags & 0x00000040);
        Assert.NotEqual(0, flags & 0x00000001);
        Assert.NotEqual(0, flags & 0x00000004);
        Assert.Equal(0, flags & unchecked((int)0x80000000));
    }

    [Fact]
    public void Tpm_provisioning_cli_requires_the_authorized_setup_identity_before_hardware_access()
    {
        if (!OperatingSystem.IsWindows())
            return;

        var cliType = typeof(O46OwnerBootstrapApplicationRegistration).Assembly.GetType(
            "MDGsm.Api.O46TpmProvisioningCli",
            throwOnError: true)!;
        var provision = cliType.GetMethod(
            "Provision",
            System.Reflection.BindingFlags.Public |
            System.Reflection.BindingFlags.NonPublic |
            System.Reflection.BindingFlags.Static);

        Assert.NotNull(provision);
        var invocation = Assert.Throws<System.Reflection.TargetInvocationException>(
            () => provision!.Invoke(null, new object[] { "00000000-0000-7000-8000-000000000001", "S-1-5-21-1-2-3-1001" }));

        Assert.IsType<UnauthorizedAccessException>(invocation.InnerException);
        Assert.Contains("exact original Setup identity or LocalSystem", invocation.InnerException!.Message);
    }

}
