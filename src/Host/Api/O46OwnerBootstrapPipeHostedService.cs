using System.Runtime.Versioning;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;

namespace MDGsm.Api;

/// <summary>
/// Runs the active O-46 local Pipe worker only after the explicit deployment
/// activation gate and full application composition have been supplied.
/// Before creating the endpoint it performs read-only Journal and Setup-receipt
/// classification. A completed Owner receipt keeps the Pipe closed; a missing
/// receipt requires an explicit local Owner recovery action. Worker failures stop the service.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class O46OwnerBootstrapPipeHostedService(
    IServiceProvider services,
    IO46OwnerBootstrapJournal journal,
    IO46OwnerBootstrapSetupReceiptWriter setupReceiptWriter,
    ILogger<O46OwnerBootstrapPipeHostedService> logger) : BackgroundService
{
    private readonly IServiceProvider _services =
        services ?? throw new ArgumentNullException(nameof(services));
    private readonly IO46OwnerBootstrapJournal _journal =
        journal ?? throw new ArgumentNullException(nameof(journal));
    private readonly IO46OwnerBootstrapSetupReceiptWriter _setupReceiptWriter =
        setupReceiptWriter ?? throw new ArgumentNullException(nameof(setupReceiptWriter));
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
            if (latest.Payload.AccountId == Guid.Empty ||
                latest.Payload.ReceiptId is null ||
                latest.Payload.ReceiptId == Guid.Empty)
            {
                throw new InvalidDataException(
                    "The terminal O-46 Owner Journal record has no exact AccountId/ReceiptId for explicit Central Setup recovery.");
            }

            // Startup is classification only. A matching existing Setup
            // receipt allows the one-time endpoint to remain closed. If it is
            // absent, do not write it here: the same local Owner must explicitly
            // invoke the recover Pipe operation from the Desktop Wizard.
            var setupReceiptCommitted = await _setupReceiptWriter.IsOwnerBoundReceiptCommittedAsync(
                latest.Payload.AccountId,
                latest.Payload.ReceiptId.Value,
                stoppingToken);
            if (setupReceiptCommitted)
            {
                logger.LogInformation(
                    "O-46 Owner and Central Setup receipts are already committed; the one-time Pipe endpoint remains closed.");
                return;
            }

            logger.LogInformation(
                "O-46 Owner Journal is terminal but the Central Setup receipt is not committed; explicit local Owner recovery is required.");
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
            catch (O46PipeResponseDrainTimeoutException)
            {
                logger.LogWarning(
                    "O-46 local client did not consume the bounded response before the drain deadline; the connection was closed.");
            }
            catch (Exception exception)
            {
                // Record only exception type names and HRESULTs. Exception messages,
                // request payloads, Windows SIDs, credentials and challenge material
                // are deliberately excluded from the service event log.
                var failureKinds = new List<string>();
                for (Exception? current = exception; current is not null && failureKinds.Count < 4; current = current.InnerException)
                {
                    failureKinds.Add(
                        current.GetType().Name + ":0x" +
                        unchecked((uint)current.HResult).ToString("X8", System.Globalization.CultureInfo.InvariantCulture));
                }

                logger.LogCritical(
                    "O-46 Pipe worker stopped fail-closed. FailureChain={FailureChain}",
                    string.Join(">", failureKinds));
                throw;
            }
        }
    }

    private void DisposePipeServer() =>
        Interlocked.Exchange(ref _server, null)?.Dispose();

    public override Task StopAsync(CancellationToken cancellationToken)
    {
        // BackgroundService.StopAsync requests cancellation synchronously,
        // then returns the task that represents ExecuteAsync completion.
        // Cancel the native synchronous ConnectNamedPipe before waiting for
        // completion; only then may the first-instance handle be released.
        var stopTask = base.StopAsync(cancellationToken);
        Exception? cancellationFailure = null;
        try
        {
            _server?.CancelPendingConnection();
            _server?.CancelPendingResponseDrain();
        }
        catch (Exception exception)
        {
            cancellationFailure = exception;
        }

        return AwaitStopAndReleasePipeAsync(stopTask, cancellationFailure);
    }

    private async Task AwaitStopAndReleasePipeAsync(Task stopTask, Exception? cancellationFailure)
    {
        try
        {
            await stopTask.ConfigureAwait(false);
            if (cancellationFailure is not null)
            {
                throw new InvalidOperationException(
                    "The O-46 Pipe shutdown could not cancel its pending synchronous connect operation.",
                    cancellationFailure);
            }
        }
        finally
        {
            DisposePipeServer();
        }
    }

    public override void Dispose()
    {
        try
        {
            _server?.CancelPendingConnection();
        }
        finally
        {
            try
            {
                DisposePipeServer();
            }
            finally
            {
                base.Dispose();
            }
        }
    }
}
