using System.Runtime.Versioning;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using MDGsm.Application.Setup;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;

namespace MDGsm.Api;

/// <summary>
/// Registers the active O-46 Pipe path only when explicitly enabled by protected
/// central-host configuration. It never creates credentials, keys, TPM state,
/// PostgreSQL objects or the initial Owner itself.
/// </summary>
public static class O46OwnerBootstrapPipeRegistration
{
    public static IServiceCollection AddO46OwnerBootstrapPipe(
        this IServiceCollection services,
        IConfiguration configuration)
    {
        ArgumentNullException.ThrowIfNull(services);
        ArgumentNullException.ThrowIfNull(configuration);

        if (!configuration.GetValue<bool>("IdentityAccess:O46Bootstrap:EnablePipe"))
            return services;

        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("The O-46 active Named Pipe requires Windows.");

        if (!services.Any(descriptor =>
            descriptor.ServiceType == typeof(IO46OwnerBootstrapApplication)))
        {
            throw new InvalidOperationException(
                "O-46 Pipe activation requires a complete, separately approved IO46OwnerBootstrapApplication composition.");
        }
        if (!services.Any(descriptor =>
            descriptor.ServiceType == typeof(IO46OwnerBootstrapSetupReceiptWriter)))
        {
            throw new InvalidOperationException(
                "O-46 Pipe activation requires the protected Central Setup OwnerBound receipt writer.");
        }

        if (!services.Any(descriptor =>
            descriptor.ServiceType == typeof(IInitialSetupInputSnapshotStore)))
        {
            throw new InvalidOperationException(
                "O-46 Pipe activation requires the shared Platform first-run input snapshot store.");
        }
        if (!services.Any(descriptor =>
            descriptor.ServiceType == typeof(InitialSetupModuleCoordinator)) ||
            !services.Any(descriptor =>
                descriptor.ServiceType == typeof(InitialSetupLocalContinuationVerifier)) ||
            !services.Any(descriptor =>
                descriptor.ServiceType == typeof(InitialSetupInstallationContext)))
        {
            throw new InvalidOperationException(
                "O-46 Pipe activation requires the complete Platform module coordinator and installer-bound local continuation composition.");
        }

        var operatorSid = configuration["IdentityAccess:O46Bootstrap:AuthorizedOperatorSid"];
        if (string.IsNullOrWhiteSpace(operatorSid))
        {
            throw new InvalidOperationException(
                "O-46 Pipe activation requires the protected, pre-authorized local operator SID.");
        }

        return AddWindowsPipeComposition(services, operatorSid);
    }

    [SupportedOSPlatform("windows")]
    private static IServiceCollection AddWindowsPipeComposition(
        IServiceCollection services,
        string operatorSid)
    {
        services.AddSingleton<O46LocalNamedPipeServer>(provider =>
            CreateWindowsPipe(provider, operatorSid));
        services.AddSingleton<O46OwnerBootstrapPipeDispatcher>();
        services.AddSingleton<O46OwnerBootstrapPipeWorker>();
        services.AddHostedService<O46OwnerBootstrapPipeHostedService>();
        services.AddHostedService<InitialSetupLocalContinuationPipeHostedService>();
        return services;
    }
 
    private static O46LocalNamedPipeServer CreateWindowsPipe(
        IServiceProvider provider,
        string operatorSid)
    {
        // The singleton factory is evaluated later, so the platform check must
        // live inside this factory target rather than only at registration time.
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("The O-46 active Named Pipe requires Windows.");

        return O46LocalNamedPipeServer.Create(
            provider.GetRequiredService<O46ServiceProcessIdentity>(),
            operatorSid);
    }
}
