using System;
using System.Runtime.Versioning;
using System.Text.Json;
using MDGsm.Application.Setup;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;

namespace MDGsm.Api;

public sealed record InitialSetupContinuationPipeReply(
    int ProtocolVersion,
    string Status,
    string Stage,
    long Version,
    string? ReasonCode);

/// <summary>
/// Separate local-only continuation worker. It accepts no owner-creation
/// operation: it re-attests the original Windows logon, verifies the committed
/// O-46 Claim and OwnerBound evidence, then runs the Platform coordinator.
/// The endpoint is closed permanently after the Completed receipt is durable.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class InitialSetupLocalContinuationPipeHostedService(
    IServiceProvider services,
    InitialSetupInstallationContext installation,
    InitialSetupLocalContinuationVerifier verifier,
    O46ServiceProcessIdentity serviceProcessIdentity,
    IInitialSetupLifecycleStore lifecycleStore,
    ILogger<InitialSetupLocalContinuationPipeHostedService> logger) : BackgroundService
{
    private readonly IServiceProvider _services =
        services ?? throw new ArgumentNullException(nameof(services));
    private readonly InitialSetupInstallationContext _installation =
        installation ?? throw new ArgumentNullException(nameof(installation));
    private readonly InitialSetupLocalContinuationVerifier _verifier =
        verifier ?? throw new ArgumentNullException(nameof(verifier));
    private readonly O46ServiceProcessIdentity _serviceProcessIdentity =
        serviceProcessIdentity ?? throw new ArgumentNullException(nameof(serviceProcessIdentity));
    private readonly IInitialSetupLifecycleStore _lifecycleStore =
        lifecycleStore ?? throw new ArgumentNullException(nameof(lifecycleStore));
    private readonly ILogger<InitialSetupLocalContinuationPipeHostedService> _logger =
        logger ?? throw new ArgumentNullException(nameof(logger));
    private InitialSetupLocalContinuationPipeEndpoint? _endpoint;

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("The first-run continuation pipe is Windows-only.");

        var state = await _lifecycleStore.LoadAsync(
            _installation.InstallationId,
            _installation.SetupOperationId,
            stoppingToken).ConfigureAwait(false);
        if (state is null)
            throw new InvalidDataException("The installer-bound first-run lifecycle state is missing.");
        if (state.InstallationId != _installation.InstallationId ||
            state.SetupOperationId != _installation.SetupOperationId)
        {
            throw new InvalidDataException("The loaded first-run lifecycle belongs to a different installer-bound Setup operation.");
        }
        if (state.Stage == InitialSetupStage.Completed)
        {
            _logger.LogInformation("First-run Setup is already Completed; the continuation pipe remains closed.");
            return;
        }

        var endpoint = InitialSetupLocalContinuationPipeEndpoint.Create(
            _serviceProcessIdentity,
            _installation.AuthorizedOperatorSid);
        Interlocked.Exchange(ref _endpoint, endpoint);

        while (!stoppingToken.IsCancellationRequested)
        {
            try
            {
                await Task.Run(endpoint.WaitForClient, stoppingToken).ConfigureAwait(false);
                InitialSetupContinuationPipeReply reply;
                try
                {
                    reply = await Task.Run(
                        async () => await endpoint.AuthenticateOneClientAndRespondAsync(
                            ProcessClientAsync,
                            SerializeReply,
                            stoppingToken).ConfigureAwait(false),
                        stoppingToken).ConfigureAwait(false);
                }
                catch (IOException exception)
                {
                    // A client may close while a durable operation is running.
                    // The coordinator's receipts make the operation replayable;
                    // keep the local endpoint alive so the next Wizard launch
                    // can read back the result instead of losing the service.
                    _logger.LogWarning(
                        "The continuation client disconnected before receiving its response. The durable Setup state will be reconciled on retry. HResult=0x{HResult:X8}",
                        unchecked((uint)exception.HResult));
                    var afterDisconnect = await _lifecycleStore.LoadAsync(
                        _installation.InstallationId,
                        _installation.SetupOperationId,
                        stoppingToken).ConfigureAwait(false);
                    if (afterDisconnect is not null &&
                        afterDisconnect.Stage == InitialSetupStage.Completed &&
                        afterDisconnect.MustHandOffToLogin)
                    {
                        break;
                    }
                    continue;
                }

                _logger.LogInformation(
                    "First-run continuation completed one request. Status={Status}; Stage={Stage}; Version={Version}",
                    reply.Status,
                    reply.Stage,
                    reply.Version);

                if (StringComparer.Ordinal.Equals(reply.Status, InitialSetupCoordinatorStatus.Completed.ToString()) &&
                    StringComparer.Ordinal.Equals(reply.Stage, InitialSetupStage.Completed.ToString()))
                    break;
            }
            catch (Exception) when (stoppingToken.IsCancellationRequested)
            {
                break;
            }
            catch (UnauthorizedAccessException)
            {
                _logger.LogWarning("A local Setup continuation handshake was rejected; no Setup state was changed.");
            }
            catch (Exception exception)
            {
                _logger.LogCritical(
                    "First-run continuation worker failed closed. FailureType={FailureType}; HResult=0x{HResult:X8}",
                    exception.GetType().Name,
                    unchecked((uint)exception.HResult));
                throw;
            }
        }

        DisposeEndpoint();
    }

    private async Task<InitialSetupContinuationPipeReply> ProcessClientAsync(
        AuthenticatedLocalSetupPipeClient authenticatedClient,
        CancellationToken cancellationToken)
    {
        var decision = await _verifier.VerifyAsync(authenticatedClient, cancellationToken).ConfigureAwait(false);
        if (!decision.HasAuthenticatedLocalOperator || decision.Proof is null)
        {
            return new InitialSetupContinuationPipeReply(
                1,
                decision.Status.ToString(),
                "RecoveryRequired",
                0,
                decision.ReasonCode);
        }

        var proof = decision.Proof;
        if (proof.InstallationId != _installation.InstallationId ||
            proof.SetupOperationId != _installation.SetupOperationId)
        {
            return new InitialSetupContinuationPipeReply(
                1, "Denied", "RecoveryRequired", 0, "local_continuation_setup_identity_mismatch");
        }

        try
        {
            using var scope = _services.CreateScope();
            scope.ServiceProvider
                .GetRequiredService<InitialSetupLocalContinuationProofContext>()
                .Set(proof);

            var coordinator = scope.ServiceProvider.GetRequiredService<InitialSetupModuleCoordinator>();
            var result = await coordinator.ContinueAsync(
                _installation.InstallationId,
                _installation.SetupOperationId,
                cancellationToken).ConfigureAwait(false);

            if (result.Status == InitialSetupCoordinatorStatus.Completed)
            {
                var durableCompletion = await _lifecycleStore.LoadAsync(
                    _installation.InstallationId,
                    _installation.SetupOperationId,
                    cancellationToken).ConfigureAwait(false);
                if (durableCompletion is null ||
                    durableCompletion.Stage != InitialSetupStage.Completed ||
                    !durableCompletion.MustHandOffToLogin)
                {
                    return new InitialSetupContinuationPipeReply(
                        1,
                        InitialSetupCoordinatorStatus.RecoveryRequired.ToString(),
                        InitialSetupStage.RecoveryRequired.ToString(),
                        durableCompletion?.Version ?? result.Version,
                        "completed_lifecycle_readback_failed");
                }

                return new InitialSetupContinuationPipeReply(
                    1,
                    InitialSetupCoordinatorStatus.Completed.ToString(),
                    InitialSetupStage.Completed.ToString(),
                    durableCompletion.Version,
                    null);
            }

            return new InitialSetupContinuationPipeReply(
                1,
                result.Status.ToString(),
                result.Stage.ToString(),
                result.Version,
                result.RecoveryCode);
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (Exception exception)
        {
            // The public Pipe response intentionally remains generic and does not
            // disclose module/database details to the interactive Desktop client.
            // Write a safe diagnostic chain and stack to the protected Windows
            // Application event log so disposable E2E failures can be traced
            // without logging exception messages, SQL text, credentials or payloads.
            var failureChain = new System.Collections.Generic.List<string>(capacity: 4);
            for (Exception? current = exception; current is not null && failureChain.Count < 8; current = current.InnerException)
            {
                failureChain.Add(
                    current.GetType().FullName + ":0x" +
                    unchecked((uint)current.HResult).ToString("X8", System.Globalization.CultureInfo.InvariantCulture));
            }

            var failureStackTrace = exception.StackTrace ?? "(stack trace unavailable)";
            const int maximumDiagnosticStackTraceLength = 8192;
            if (failureStackTrace.Length > maximumDiagnosticStackTraceLength)
                failureStackTrace = failureStackTrace[..maximumDiagnosticStackTraceLength];

            _logger.LogError(
                "First-run module continuation failed closed. FailureChain={FailureChain}; StackTrace={StackTrace}",
                string.Join(" -> ", failureChain),
                failureStackTrace);
            return new InitialSetupContinuationPipeReply(
                1,
                InitialSetupCoordinatorStatus.RecoveryRequired.ToString(),
                InitialSetupStage.RecoveryRequired.ToString(),
                0,
                "module_continuation_unavailable");
        }
    }

    private static byte[] SerializeReply(InitialSetupContinuationPipeReply reply) =>
        JsonSerializer.SerializeToUtf8Bytes(reply, new JsonSerializerOptions
        {
            PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
            MaxDepth = 4
        });

    private void DisposeEndpoint() =>
        Interlocked.Exchange(ref _endpoint, null)?.Dispose();

    public override Task StopAsync(CancellationToken cancellationToken)
    {
        var stopTask = base.StopAsync(cancellationToken);
        Exception? cancellationFailure = null;
        try
        {
            _endpoint?.CancelPendingConnection();
            _endpoint?.CancelPendingResponseDrain();
        }
        catch (Exception exception)
        {
            cancellationFailure = exception;
        }

        return AwaitStopAsync(stopTask, cancellationFailure);
    }

    private async Task AwaitStopAsync(Task stopTask, Exception? cancellationFailure)
    {
        try
        {
            await stopTask.ConfigureAwait(false);
            if (cancellationFailure is not null)
                throw new InvalidOperationException("The continuation pipe could not cancel its pending native I/O.", cancellationFailure);
        }
        finally
        {
            DisposeEndpoint();
        }
    }

    public override void Dispose()
    {
        try
        {
            _endpoint?.CancelPendingConnection();
        }
        finally
        {
            try
            {
                DisposeEndpoint();
            }
            finally
            {
                base.Dispose();
            }
        }
    }
}
