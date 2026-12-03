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
}
