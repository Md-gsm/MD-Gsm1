using System.Diagnostics;
using System.Security.Cryptography;
using System.Runtime.Versioning;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging;

namespace MDGsm.Api;

/// <summary>
/// Watches the installer-owned Central Setup state and asks one fixed,
/// LocalSystem-scheduled task to re-evaluate network exposure whenever that
/// state changes. This service is only a wake-up signal: the privileged task
/// independently validates the exact SYSTEM-owned state-file DACL and all
/// committed module receipts before it can enable remote HTTPS.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class O46SetupCompletionNetworkReevaluationHostedService(
    ILogger<O46SetupCompletionNetworkReevaluationHostedService> logger) : BackgroundService
{
    private const string TaskName = @"\MD-Gsm Setup Network Reconcile";
    private static readonly TimeSpan PollInterval = TimeSpan.FromSeconds(2);
    private static readonly TimeSpan RetryInterval = TimeSpan.FromSeconds(15);

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        if (!OperatingSystem.IsWindows())
            return;

        var setupStatePath = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
            "MD-Gsm", "Provisioning", "Setup", "setup-state.json");

        string? lastSuccessfullyRequestedFingerprint = null;
        string? lastObservedFingerprint = null;
        var retryAfterUtc = DateTimeOffset.MinValue;

        using var timer = new PeriodicTimer(PollInterval);
        while (!stoppingToken.IsCancellationRequested)
        {
            try
            {
                var fingerprint = ReadStateFingerprint(setupStatePath);
                if (!string.Equals(fingerprint, lastObservedFingerprint, StringComparison.Ordinal))
                {
                    lastObservedFingerprint = fingerprint;
                    retryAfterUtc = DateTimeOffset.MinValue;
                }

                if (!string.Equals(fingerprint, lastSuccessfullyRequestedFingerprint, StringComparison.Ordinal) &&
                    DateTimeOffset.UtcNow >= retryAfterUtc)
                {
                    if (await TryStartFixedSystemTaskAsync(stoppingToken).ConfigureAwait(false))
                    {
                        lastSuccessfullyRequestedFingerprint = fingerprint;
                        logger.LogInformation(
                            "Central Setup lifecycle changed; the fixed LocalSystem network re-evaluation task was queued.");
                    }
                    else
                    {
                        retryAfterUtc = DateTimeOffset.UtcNow.Add(RetryInterval);
                    }
                }
            }
            catch (OperationCanceledException) when (stoppingToken.IsCancellationRequested)
            {
                break;
            }
            catch (Exception exception)
            {
                // Do not write lifecycle contents, receipt IDs, operator SIDs,
                // or command output to the service log.
                logger.LogWarning(
                    "Central Setup network re-evaluation signal failed closed. FailureType={FailureType}",
                    exception.GetType().Name);
                retryAfterUtc = DateTimeOffset.UtcNow.Add(RetryInterval);
            }

            try
            {
                await timer.WaitForNextTickAsync(stoppingToken).ConfigureAwait(false);
            }
            catch (OperationCanceledException) when (stoppingToken.IsCancellationRequested)
            {
                break;
            }
        }
    }

    private static string ReadStateFingerprint(string setupStatePath)
    {
        if (!File.Exists(setupStatePath))
            return "<missing>";

        var bytes = File.ReadAllBytes(setupStatePath);
        try
        {
            if (bytes.Length is <= 0 or > 64 * 1024)
                return "<invalid-size>";
            var hash = SHA256.HashData(bytes);
            try
            {
                return Convert.ToHexString(hash);
            }
            finally
            {
                CryptographicOperations.ZeroMemory(hash);
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(bytes);
        }
    }

    private static async Task<bool> TryStartFixedSystemTaskAsync(CancellationToken stoppingToken)
    {
        var schtasksPath = Path.Combine(Environment.SystemDirectory, "schtasks.exe");
        var startInfo = new ProcessStartInfo
        {
            FileName = schtasksPath,
            UseShellExecute = false,
            CreateNoWindow = true,
            WorkingDirectory = Environment.SystemDirectory
        };
        startInfo.ArgumentList.Add("/Run");
        startInfo.ArgumentList.Add("/TN");
        startInfo.ArgumentList.Add(TaskName);

        using var process = Process.Start(startInfo);
        if (process is null)
            return false;

        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(stoppingToken);
        timeout.CancelAfter(TimeSpan.FromSeconds(12));
        try
        {
            await process.WaitForExitAsync(timeout.Token).ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            try { process.Kill(entireProcessTree: true); } catch { }
            if (stoppingToken.IsCancellationRequested)
                throw;
            return false;
        }

        return process.ExitCode == 0;
    }
}
