using System.Buffers.Binary;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Threading;

namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

/// <summary>
/// Describes the replay assurance of the O-46 counter source. The software
/// profile protects integrity and ordinary process-crash ordering, but it does
/// not prevent an administrator from restoring an older disk snapshot.
/// </summary>
public enum O46CounterAssuranceProfile
{
    HardwareTpmAntiRollback = 1,
    SoftwareProtectedRollbackable = 2
}

/// <summary>
/// Durable software counter for installations where TPM NV provisioning is
/// unavailable. The value is DPAPI LocalMachine protected and stored beneath
/// the already protected per-installation Journal directory.
///
/// This is deliberately not represented as hardware anti-rollback: restoring
/// an older complete disk snapshot can restore the counter too. A selected
/// hardware installation must never downgrade to this adapter during Repair.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class O46WindowsSoftwareMonotonicCounter : IO46MonotonicCounter
{
    private static readonly byte[] Magic = "MDGO46SC"u8.ToArray();
    private const byte FormatVersion = 1;
    private const int HeaderLength = 8 + 1 + 16 + sizeof(int);
    private const int MaximumProtectedBytes = 4096;
    private const uint MoveFileReplaceExisting = 0x00000001;
    private const uint MoveFileWriteThrough = 0x00000008;
    private static readonly TimeSpan LockTimeout = TimeSpan.FromSeconds(15);
    private static readonly TimeSpan LockRetryDelay = TimeSpan.FromMilliseconds(25);

    private readonly string _rootDirectory;
    private readonly string _counterPath;
    private readonly string _nextPath;
    private readonly string _lockPath;
    private readonly Guid _installationId;
    private readonly IO46JournalDirectoryPolicy _directoryPolicy;

    public O46WindowsSoftwareMonotonicCounter(
        string journalDirectory,
        Guid installationId,
        IO46JournalDirectoryPolicy directoryPolicy)
    {
        EnsureWindows();
        if (installationId == Guid.Empty)
            throw new ArgumentException("The O-46 InstallationId is required.", nameof(installationId));
        ArgumentNullException.ThrowIfNull(directoryPolicy);

        _installationId = installationId;
        _directoryPolicy = directoryPolicy;
        _rootDirectory = Path.GetFullPath(journalDirectory
            ?? throw new ArgumentNullException(nameof(journalDirectory)));
        directoryPolicy.ValidateRoot(_rootDirectory, installationId);

        _counterPath = Path.Combine(_rootDirectory, "software-counter.o46");
        _nextPath = _counterPath + ".next";
        _lockPath = Path.Combine(_rootDirectory, "software-counter.lock");

        if (!File.Exists(_counterPath))
            throw new FileNotFoundException(
                "The provisioned O-46 software counter is missing; Runtime must not recreate its baseline.",
                _counterPath);
        EnsureRegularFile(_counterPath);
        _directoryPolicy.ValidateInheritedFile(_counterPath);
    }

    public O46CounterAssuranceProfile AssuranceProfile =>
        O46CounterAssuranceProfile.SoftwareProtectedRollbackable;

    /// <summary>
    /// Creates the sequence-zero baseline exactly once during a fresh install.
    /// Repair and Runtime must use the constructor and may not call this method.
    /// An existing counter or incomplete candidate is never overwritten.
    /// </summary>
    public static void ProvisionNew(
        string journalDirectory,
        Guid installationId,
        IO46JournalDirectoryPolicy directoryPolicy)
    {
        EnsureWindows();
        if (installationId == Guid.Empty)
            throw new ArgumentException("The O-46 InstallationId is required.", nameof(installationId));
        ArgumentNullException.ThrowIfNull(directoryPolicy);

        var root = Path.GetFullPath(journalDirectory
            ?? throw new ArgumentNullException(nameof(journalDirectory)));
        directoryPolicy.ValidateRoot(root, installationId);

        var counterPath = Path.Combine(root, "software-counter.o46");
        var nextPath = counterPath + ".next";
        var lockPath = Path.Combine(root, "software-counter.lock");

        using var heldLock = AcquireLock(lockPath, directoryPolicy, CancellationToken.None);
        if (File.Exists(nextPath))
        {
            EnsureRegularFile(nextPath);
            directoryPolicy.ValidateInheritedFile(nextPath);
            throw new IOException(
                "O-46 software counter has an uncommitted candidate; automatic reset or replacement is forbidden.");
        }

        if (File.Exists(counterPath))
        {
            // Setup may be retried after the sequence-zero file was durably
            // published but before its completion marker was committed. Accept
            // only the exact authenticated zero baseline; never reset an
            // advanced value or repair a malformed file.
            var existingValue = ReadCounterFile(counterPath, installationId, directoryPolicy);
            if (existingValue != 0)
                throw new IOException(
                    "An O-46 software counter already advanced beyond its genesis baseline; it will never be reset.");
            return;
        }

        var encoded = EncodeCounter(installationId, 0);
        try
        {
            WriteNewFile(counterPath, encoded);
            var verified = ReadCounterFile(counterPath, installationId, directoryPolicy);
            if (verified != 0)
                throw new CryptographicException("O-46 software counter genesis readback was not zero.");
        }
        catch
        {
            // A partial CreateNew file is intentionally retained as evidence.
            // A later Repair must not silently replace it with a new baseline.
            throw;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(encoded);
        }
    }

    public Task<ulong> ReadAsync(CancellationToken cancellationToken)
    {
        return Task.Run(() =>
        {
            cancellationToken.ThrowIfCancellationRequested();
            using var heldLock = AcquireLock(_lockPath, _directoryPolicy, cancellationToken);
            RecoverUncommittedCandidate(_directoryPolicy);
            return ReadCounterFile(_counterPath, _installationId, _directoryPolicy);
        }, CancellationToken.None);
    }

    public Task IncrementOnceAsync(CancellationToken cancellationToken)
    {
        return Task.Run(() =>
        {
            cancellationToken.ThrowIfCancellationRequested();
            using var heldLock = AcquireLock(_lockPath, _directoryPolicy, cancellationToken);
            RecoverUncommittedCandidate(_directoryPolicy);

            var current = ReadCounterFile(_counterPath, _installationId, _directoryPolicy);
            if (current == ulong.MaxValue)
                throw new InvalidOperationException("The O-46 software counter sequence is exhausted.");

            var next = current + 1;
            var encoded = EncodeCounter(_installationId, next);
            try
            {
                WriteNewFile(_nextPath, encoded);
                _directoryPolicy.ValidateInheritedFile(_nextPath);
                if (!MoveFileEx(
                    _nextPath,
                    _counterPath,
                    MoveFileReplaceExisting | MoveFileWriteThrough))
                {
                    throw new Win32Exception(
                        Marshal.GetLastWin32Error(),
                        "The O-46 software counter could not atomically publish its next value.");
                }

                // Reopen the authoritative path. If an acknowledgement is lost
                // after publication, the Journal's subsequent ReadAsync sees
                // the advanced value and finalizes the exact PREPARED record.
                var readBack = ReadCounterFile(_counterPath, _installationId, _directoryPolicy);
                if (readBack != next)
                    throw new CryptographicException(
                        "The O-46 software counter publication failed exact readback verification.");
            }
            finally
            {
                CryptographicOperations.ZeroMemory(encoded);
            }
        }, CancellationToken.None);
    }

    private void RecoverUncommittedCandidate(IO46JournalDirectoryPolicy directoryPolicy)
    {
        if (!File.Exists(_nextPath))
            return;

        EnsureRegularFile(_nextPath);
        directoryPolicy.ValidateInheritedFile(_nextPath);
        var committed = ReadCounterFile(_counterPath, _installationId, _directoryPolicy);
        var candidate = ReadCounterFile(_nextPath, _installationId, _directoryPolicy);
        if (committed == ulong.MaxValue || candidate != committed + 1)
        {
            throw new InvalidDataException(
                "The O-46 software counter has an unexpected pending candidate; automatic repair is blocked.");
        }

        // A candidate file that was not atomically renamed was never committed.
        // Discard only the exact authenticated next value; all other states fail closed.
        File.Delete(_nextPath);
    }

    private static byte[] EncodeCounter(Guid installationId, ulong value)
    {
        var plaintext = new byte[sizeof(ulong)];
        var entropy = CreateEntropy(installationId);
        byte[]? protectedValue = null;
        try
        {
            BinaryPrimitives.WriteUInt64BigEndian(plaintext, value);
            protectedValue = ProtectedData.Protect(
                plaintext, entropy, DataProtectionScope.LocalMachine);
            if (protectedValue.Length is 0 or > MaximumProtectedBytes)
                throw new CryptographicException("DPAPI returned an invalid O-46 software counter envelope.");

            var encoded = new byte[checked(HeaderLength + protectedValue.Length)];
            Magic.CopyTo(encoded, 0);
            encoded[8] = FormatVersion;
            installationId.TryWriteBytes(encoded.AsSpan(9, 16));
            BinaryPrimitives.WriteInt32LittleEndian(
                encoded.AsSpan(25, sizeof(int)), protectedValue.Length);
            protectedValue.CopyTo(encoded, HeaderLength);
            return encoded;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(plaintext);
            CryptographicOperations.ZeroMemory(entropy);
            if (protectedValue is not null)
                CryptographicOperations.ZeroMemory(protectedValue);
        }
    }

    private static ulong ReadCounterFile(
        string path,
        Guid expectedInstallationId,
        IO46JournalDirectoryPolicy directoryPolicy)
    {
        ArgumentNullException.ThrowIfNull(directoryPolicy);
        EnsureRegularFile(path);

        byte[] encoded;
        using (var stream = new FileStream(
                   path, FileMode.Open, FileAccess.Read, FileShare.Read,
                   4096, FileOptions.SequentialScan))
        {
            // Validate while the read handle is open with write/delete sharing denied.
            directoryPolicy.ValidateInheritedFile(path);
            if (stream.Length < HeaderLength + 1 ||
                stream.Length > HeaderLength + MaximumProtectedBytes)
            {
                throw new InvalidDataException("The O-46 software counter file size is outside its fixed bounds.");
            }

            encoded = new byte[checked((int)stream.Length)];
            stream.ReadExactly(encoded);
        }
        byte[]? protectedValue = null;
        byte[]? entropy = null;
        byte[]? plaintext = null;
        try
        {
            if (encoded.Length < HeaderLength + 1 ||
                encoded.Length > HeaderLength + MaximumProtectedBytes ||
                !CryptographicOperations.FixedTimeEquals(encoded.AsSpan(0, Magic.Length), Magic) ||
                encoded[8] != FormatVersion ||
                new Guid(encoded.AsSpan(9, 16)) != expectedInstallationId)
            {
                throw new InvalidDataException(
                    "The O-46 software counter header, version, length or InstallationId is invalid.");
            }

            var protectedLength = BinaryPrimitives.ReadInt32LittleEndian(
                encoded.AsSpan(25, sizeof(int)));
            if (protectedLength <= 0 ||
                protectedLength > MaximumProtectedBytes ||
                protectedLength != encoded.Length - HeaderLength)
            {
                throw new InvalidDataException("The O-46 software counter payload length is invalid.");
            }

            protectedValue = encoded.AsSpan(HeaderLength, protectedLength).ToArray();
            entropy = CreateEntropy(expectedInstallationId);
            plaintext = ProtectedData.Unprotect(
                protectedValue, entropy, DataProtectionScope.LocalMachine);
            if (plaintext.Length != sizeof(ulong))
                throw new CryptographicException("The O-46 software counter plaintext length is invalid.");

            return BinaryPrimitives.ReadUInt64BigEndian(plaintext);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(encoded);
            if (protectedValue is not null)
                CryptographicOperations.ZeroMemory(protectedValue);
            if (entropy is not null)
                CryptographicOperations.ZeroMemory(entropy);
            if (plaintext is not null)
                CryptographicOperations.ZeroMemory(plaintext);
        }
    }

    private static byte[] CreateEntropy(Guid installationId)
    {
        var label = "MDGsm/O46/SoftwareCounter/v1/"u8;
        var material = new byte[label.Length + 16];
        label.CopyTo(material);
        installationId.TryWriteBytes(material.AsSpan(label.Length, 16));
        try
        {
            return SHA256.HashData(material);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(material);
        }
    }

    private static void WriteNewFile(string path, byte[] content)
    {
        using var stream = new FileStream(
            path,
            FileMode.CreateNew,
            FileAccess.Write,
            FileShare.None,
            4096,
            FileOptions.WriteThrough);
        stream.Write(content);
        stream.Flush(flushToDisk: true);
    }

    private static FileStream AcquireLock(
        string path,
        IO46JournalDirectoryPolicy directoryPolicy,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(directoryPolicy);
        var timer = Stopwatch.StartNew();
        while (true)
        {
            cancellationToken.ThrowIfCancellationRequested();
            try
            {
                if (!File.Exists(path))
                {
                    try
                    {
                        using var created = new FileStream(
                            path, FileMode.CreateNew, FileAccess.ReadWrite,
                            FileShare.None, 1, FileOptions.WriteThrough);
                    }
                    catch (IOException) when (File.Exists(path))
                    {
                        // Another process created the single lock file first.
                    }
                }

                EnsureRegularFile(path);
                directoryPolicy.ValidateInheritedFile(path);
                var stream = new FileStream(
                    path, FileMode.Open, FileAccess.ReadWrite,
                    FileShare.None, 1, FileOptions.WriteThrough);
                if (stream.Length != 0)
                {
                    stream.Dispose();
                    throw new UnauthorizedAccessException("The O-46 software counter lock file must remain empty.");
                }
                return stream;
            }
            catch (IOException) when (timer.Elapsed < LockTimeout)
            {
                Thread.Sleep(LockRetryDelay);
            }
        }
    }

    private static void EnsureRegularFile(string path)
    {
        if (!File.Exists(path))
            throw new FileNotFoundException("An O-46 software counter file is missing.", path);
        if ((File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0)
            throw new UnauthorizedAccessException("An O-46 software counter path must not be a reparse point.");
    }

    private static void EnsureWindows()
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("The O-46 software counter requires Windows DPAPI and NTFS.");
    }

    [DllImport("kernel32.dll", EntryPoint = "MoveFileExW",
        CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool MoveFileEx(
        string existingFileName,
        string newFileName,
        uint flags);
}
