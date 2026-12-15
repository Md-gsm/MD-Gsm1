namespace MDGsm.Api;

/// <summary>
/// One shared process and cross-process writer gate for the installer-owned
/// Central Setup state file. The OS byte-range lock is held on the existing
/// state file itself; no second lock/state file or thread-affine Mutex is used.
/// </summary>
internal static class CentralSetupStateWriteLock
{
    private static readonly SemaphoreSlim ProcessGate = new(1, 1);

    public static async ValueTask<Lease> AcquireAsync(
        string setupStatePath,
        Guid installationId,
        CancellationToken cancellationToken)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(setupStatePath);
        if (installationId == Guid.Empty)
            throw new ArgumentException("InstallationId is required for the Central Setup writer lock.", nameof(installationId));
        if (OperatingSystem.IsMacOS())
            throw new PlatformNotSupportedException(
                "Central Setup byte-range locking is supported on Windows and Linux; macOS is not a supported API host.");

        await ProcessGate.WaitAsync(cancellationToken).ConfigureAwait(false);
        FileStream? lockStream = null;
        try
        {
            var attributes = File.GetAttributes(setupStatePath);
            if ((attributes & (FileAttributes.Directory | FileAttributes.ReparsePoint)) != 0)
                throw new InvalidDataException("Central Setup writer lock path is not a regular non-reparse file.");

            var deadline = DateTimeOffset.UtcNow.AddSeconds(15);
            while (lockStream is null)
            {
                cancellationToken.ThrowIfCancellationRequested();
                FileStream? candidate = null;
                try
                {
                    candidate = new FileStream(
                        setupStatePath, FileMode.Open, FileAccess.ReadWrite, FileShare.ReadWrite,
                        4096, FileOptions.Asynchronous);
                    candidate.Lock(0, 1);
                    lockStream = candidate;
                }
                catch (IOException exception) when (IsTransientLockContention(exception) && DateTimeOffset.UtcNow < deadline)
                {
                    candidate?.Dispose();
                    await Task.Delay(TimeSpan.FromMilliseconds(50), cancellationToken).ConfigureAwait(false);
                }
                catch
                {
                    candidate?.Dispose();
                    throw;
                }

                if (lockStream is null && DateTimeOffset.UtcNow >= deadline)
                    throw new TimeoutException("Timed out acquiring the installation-scoped Central Setup file lock.");
            }

            return new Lease(lockStream);
        }
        catch
        {
            lockStream?.Dispose();
            ProcessGate.Release();
            throw;
        }
    }

    private static bool IsTransientLockContention(IOException exception)
    {
        var nativeError = exception.HResult & 0xFFFF;
        return OperatingSystem.IsWindows()
            ? nativeError is 32 or 33
            : nativeError is 11 or 13;
    }

    internal sealed class Lease : IAsyncDisposable
    {
        private readonly FileStream _lockStream;
        private int _disposed;

        public Lease(FileStream lockStream)
        {
            _lockStream = lockStream ?? throw new ArgumentNullException(nameof(lockStream));
            Stream = lockStream;
        }

        public FileStream Stream { get; }

        public ValueTask DisposeAsync()
        {
            if (Interlocked.Exchange(ref _disposed, 1) != 0)
                return ValueTask.CompletedTask;

            try
            {
                try
                {
                    if (!OperatingSystem.IsMacOS())
                        _lockStream.Unlock(0, 1);
                }
                finally
                {
                    _lockStream.Dispose();
                }
            }
            finally
            {
                ProcessGate.Release();
            }
            return ValueTask.CompletedTask;
        }
    }
}
