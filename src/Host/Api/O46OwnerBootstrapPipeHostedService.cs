using System.Runtime.Versioning;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;

namespace MDGsm.Api;

/// <summary>
/// Runs the active O-46 local Pipe worker only after the explicit deployment
/// activation gate and full application composition have been supplied.
/// Before creating the endpoint it checks the authenticated durable Journal:
/// a completed Owner claim is terminal and never re-opens the one-time Pipe.
/// Any worker failure stops the service; there is no fallback or retry path.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class O46OwnerBootstrapPipeHostedService(
    IServiceProvider services,
    IO46OwnerBootstrapJournal journal,
    ILogger<O46OwnerBootstrapPipeHostedService> logger) : BackgroundService
{
    private readonly IServiceProvider _services =
        services ?? throw new ArgumentNullException(nameof(services));
    private readonly IO46OwnerBootstrapJournal _journal =
        journal ?? throw new ArgumentNullException(nameof(journal));
    private O46LocalNamedPipeServer? _server;

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        // Inspect the TPM-backed CNG and protected-NTFS Journal before constructing the
        // Named Pipe server. This startup read is non-mutating: a valid PREPARED transition
        // stays pending until the first Pipe request proves the original SID/LUID/TS session.
        // Missing hardware, corrupt Journal state, or an unclassifiable transition fails closed.
        // DPAPI protects only ancillary TPM authorization metadata.
        var latest = await _journal.ReadLatestCommittedAsync(stoppingToken);
        if (latest is not null &&
            O46OwnerBootstrapPipeDispatcher.IsTerminalOwnerJournalPhase(latest.Payload.Phase))
        {
            logger.LogInformation(
                "O-46 initial Product Owner is already committed; the one-time local Pipe endpoint remains closed.");
            return;
        }

        // Resolve these only after the durable Journal gate. Resolving the
        // singleton server creates the native Named Pipe instance.
        var worker = _services.GetRequiredService<O46OwnerBootstrapPipeWorker>();
        var server = _services.GetRequiredService<O46LocalNamedPipeServer>();
        Interlocked.Exchange(ref _server, server);

        while (!stoppingToken.IsCancellationRequested)
        {
            try
            {
                var ownerClaimCompleted = await Task.Run(
                    () => worker.ProcessOneClientAsync(stoppingToken),
                    stoppingToken);
                if (ownerClaimCompleted)
                {
                    DisposePipeServer();
                    logger.LogInformation(
                        "O-46 initial Product Owner claim completed; the one-time local Pipe endpoint is closed.");
                    break;
                }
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

    private void DisposePipeServer() =>
        Interlocked.Exchange(ref _server, null)?.Dispose();

    public override async Task StopAsync(CancellationToken cancellationToken)
    {
        DisposePipeServer();
        await base.StopAsync(cancellationToken);
    }

    public override void Dispose()
    {
        DisposePipeServer();
        base.Dispose();
    }
}
