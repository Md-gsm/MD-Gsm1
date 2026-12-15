using System.Diagnostics;
using System.Security.Cryptography;
using System.Text.Json;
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
        var hasObservedInitialState = false;
        var retryAfterUtc = DateTimeOffset.MinValue;

        using var timer = new PeriodicTimer(PollInterval);
        while (!stoppingToken.IsCancellationRequested)
        {
            try
            {
                var fingerprint = ReadStateFingerprint(setupStatePath);
                if (!hasObservedInitialState)
                {
                    // Installer Setup has already performed the initial network
                    // configuration before starting the API. Establish a baseline
                    // without queueing a redundant SYSTEM task for the initial
                    // NotStarted/OwnerBound state. If the file is already Completed
                    // (for example after a service restart), still reconcile it.
                    hasObservedInitialState = true;
                    lastObservedFingerprint = fingerprint;
                    if (!IsCompletedStateHint(setupStatePath))
                    {
                        lastSuccessfullyRequestedFingerprint = fingerprint;
                    }
                }
                else if (!string.Equals(fingerprint, lastObservedFingerprint, StringComparison.Ordinal))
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
                        logger.LogWarning(
                            "The fixed LocalSystem network re-evaluation task could not be queued; the service will retry.");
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

    // Status is only a wake-up hint. The privileged task independently validates
    // the complete schema, InstallationId, SetupOperationId, receipts and exact
    // SYSTEM/original-Setup-SID/MDGsmApi-Service-SID ACL before changing exposure.
    private static bool IsCompletedStateHint(string setupStatePath)
    {
        if (!File.Exists(setupStatePath))
            return false;

        try
        {
            using var stream = new FileStream(
                setupStatePath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            if (stream.Length is <= 0 or > 64 * 1024)
                return false;

            using var document = JsonDocument.Parse(
                stream,
                new JsonDocumentOptions { MaxDepth = 8, AllowTrailingCommas = false, CommentHandling = JsonCommentHandling.Disallow });
            var root = document.RootElement;
            return root.ValueKind == JsonValueKind.Object &&
                root.TryGetProperty("Status", out var status) &&
                status.ValueKind == JsonValueKind.String &&
                string.Equals(status.GetString(), "Completed", StringComparison.Ordinal);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or JsonException)
        {
            return false;
        }
    }

    private static string ReadStateFingerprint(string setupStatePath)
    {
        if (!File.Exists(setupStatePath))
            return "<missing>";

        var bytes = ReadSharedFileBytes(setupStatePath);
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

    private static byte[] ReadSharedFileBytes(string path)
    {
        using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
        if (stream.Length is <= 0 or > 64 * 1024)
            throw new InvalidDataException("Central Setup lifecycle file is outside its fixed size limit.");
        using var buffer = new MemoryStream(checked((int)stream.Length));
        stream.CopyTo(buffer);
        var bytes = buffer.ToArray();
        if (bytes.Length is <= 0 or > 64 * 1024)
            throw new InvalidDataException("Central Setup lifecycle file changed size while being read.");
        return bytes;
    }

    private static async Task<byte[]> ReadSharedFileBytesAsync(
        string path,
        CancellationToken cancellationToken = default)
    {
        await using var stream = new FileStream(
            path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite,
            4096, FileOptions.Asynchronous | FileOptions.SequentialScan);
        if (stream.Length is <= 0 or > 64 * 1024)
            throw new InvalidDataException("Central Setup lifecycle file is outside its fixed size limit.");
        using var buffer = new MemoryStream(checked((int)stream.Length));
        await stream.CopyToAsync(buffer, cancellationToken).ConfigureAwait(false);
        var bytes = buffer.ToArray();
        if (bytes.Length is <= 0 or > 64 * 1024)
            throw new InvalidDataException("Central Setup lifecycle file changed size while being read.");
        return bytes;
    }
}
