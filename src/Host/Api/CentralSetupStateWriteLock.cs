namespace MDGsm.Api;

/// <summary>
/// One shared process and cross-process writer gate for the installer-owned
/// Central Setup state file. The named mutex is scoped to the immutable
/// InstallationId; no second state file or rename-based replacement is used.
/// </summary>
internal static class CentralSetupStateWriteLock
{
    private static readonly SemaphoreSlim ProcessGate = new(1, 1);

    public static async ValueTask<IAsyncDisposable> AcquireAsync(
        string setupStatePath,
        Guid installationId,
        CancellationToken cancellationToken)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(setupStatePath);
        if (installationId == Guid.Empty)
            throw new ArgumentException("InstallationId is required for the Central Setup writer lock.", nameof(installationId));

        await ProcessGate.WaitAsync(cancellationToken).ConfigureAwait(false);
        Mutex? mutex = null;
        var mutexAcquired = false;
        try
        {
            if (OperatingSystem.IsWindows())
            {
                var mutexName = @"Local\MDGsm.CentralSetupState.Write." + installationId.ToString("N");
                mutex = new Mutex(initiallyOwned: false, name: mutexName);
                var deadline = DateTimeOffset.UtcNow.AddSeconds(15);
                while (!mutexAcquired)
                {
                    cancellationToken.ThrowIfCancellationRequested();
                    try
                    {
                        mutexAcquired = mutex.WaitOne(TimeSpan.FromMilliseconds(100));
                    }
                    catch (AbandonedMutexException)
                    {
                        // The previous writer terminated while holding the mutex.
                        // The caller must reconcile the write-through backup before
                        // reading or writing the current state.
                        mutexAcquired = true;
                    }

                    if (!mutexAcquired && DateTimeOffset.UtcNow >= deadline)
                        throw new TimeoutException("Timed out acquiring the installation-scoped Central Setup writer mutex.");
                }
            }

            return new Lease(mutex, mutexAcquired);
        }
        catch
        {
            if (mutexAcquired)
            {
                try { mutex?.ReleaseMutex(); } catch { }
            }
            mutex?.Dispose();
            ProcessGate.Release();
            throw;
        }
    }

    private sealed class Lease(Mutex? mutex, bool mutexAcquired) : IAsyncDisposable
    {
        private int _disposed;

        public ValueTask DisposeAsync()
        {
            if (Interlocked.Exchange(ref _disposed, 1) != 0)
                return ValueTask.CompletedTask;

            try
            {
                if (mutexAcquired)
                    mutex?.ReleaseMutex();
            }
            finally
            {
                mutex?.Dispose();
                ProcessGate.Release();
            }
            return ValueTask.CompletedTask;
        }
    }
}
