using System.Runtime.Versioning;
using System.Security.Cryptography;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Microsoft.Extensions.Hosting;

namespace MDGsm.Api;

/// <summary>
/// Runs the active O-46 local Pipe worker only after the explicit deployment
/// activation gate and full application composition have been supplied.
/// Any worker failure stops the service; there is no fallback or retry path.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class O46OwnerBootstrapPipeHostedService(
    O46LocalNamedPipeServer server,
    O46OwnerBootstrapPipeWorker worker,
    ILogger<O46OwnerBootstrapPipeHostedService> logger) : BackgroundService
{
    private readonly O46LocalNamedPipeServer _server =
        server ?? throw new ArgumentNullException(nameof(server));
    private readonly O46OwnerBootstrapPipeWorker _worker =
        worker ?? throw new ArgumentNullException(nameof(worker));

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        while (!stoppingToken.IsCancellationRequested)
        {
            try
            {
                await Task.Run(
                    () => _worker.ProcessOneClientAsync(stoppingToken),
                    stoppingToken);
            }
            catch (Exception) when (stoppingToken.IsCancellationRequested)
            {
                break;
            }
            catch (Exception exception)
            {
                logger.LogCritical(
                    "O-46 Pipe worker stopped fail-closed. ExceptionType={ExceptionType}",
                    exception.GetType().Name);
                throw;
            }
        }
    }

    public override async Task StopAsync(CancellationToken cancellationToken)
    {
        _server.Dispose();
        await base.StopAsync(cancellationToken);
    }

    public override void Dispose()
    {
        _server.Dispose();
        base.Dispose();
    }
}
