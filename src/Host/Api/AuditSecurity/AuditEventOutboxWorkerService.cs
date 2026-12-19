using MDGsm.AuditSecurity.Application;
using Microsoft.Extensions.Hosting;

namespace MDGsm.Api.AuditSecurity;

/// <summary>
/// Executes bounded at-least-once Outbox batches. Network I/O is delegated to the authenticated
/// ingestion client; local ACK state is written only after a matching durable central receipt.
/// </summary>
public sealed record AuditOutboxWorkerRuntimeSettings(TimeSpan PollInterval);

public sealed class AuditEventOutboxWorkerService(
    AuditEventOutboxDispatcher dispatcher,
    TimeProvider timeProvider,
    ILogger<AuditEventOutboxWorkerService> logger,
    AuditOutboxWorkerRuntimeSettings runtimeSettings) : BackgroundService
{
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        var pollInterval = runtimeSettings.PollInterval;
        if (pollInterval <= TimeSpan.Zero || pollInterval > TimeSpan.FromMinutes(5))
            throw new InvalidOperationException("AuditSecurity Outbox worker poll interval is invalid.");

        while (!stoppingToken.IsCancellationRequested)
        {
            try
            {
                var result = await dispatcher.DispatchBatchAsync(stoppingToken);
                if (result.Claimed > 0)
                {
                    logger.LogInformation(
                        "AuditSecurity Outbox batch completed. Claimed={Claimed}; Acknowledged={Acknowledged}; Retried={Retried}; Quarantined={Quarantined}.",
                        result.Claimed, result.Acknowledged, result.Retried, result.Quarantined);
                }
                else
                {
                    await Task.Delay(pollInterval, timeProvider, stoppingToken);
                }
            }
            catch (OperationCanceledException) when (stoppingToken.IsCancellationRequested)
            {
                break;
            }
            catch (Exception exception)
            {
                // Do not write connection strings, SQL, event payloads, or certificate material
                // to service logs. A failed batch is retried by the next bounded poll.
                logger.LogError(
                    "AuditSecurity Outbox worker iteration failed. ExceptionType={ExceptionType}.",
                    exception.GetType().Name);
                await Task.Delay(pollInterval, timeProvider, stoppingToken);
            }
        }
    }
}
