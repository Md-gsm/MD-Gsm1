using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Runtime.Versioning;
using Microsoft.Win32.SafeHandles;

namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

public sealed record O46AuthenticatedPipeRequest(
    byte[] Payload,
    WindowsLogonSessionBinding ClientBinding);

/// <summary>
/// One-instance, local-only O-46 bootstrap pipe. The pipe accepts one bounded
/// length-prefixed request per connection and captures the client token only
/// after the complete request frame has been consumed.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class O46LocalNamedPipeServer : IDisposable
{
    public const string PipeName = "MDGsm.O46.OwnerBootstrap.v1";
    public const int DefaultMaximumPayloadBytes = 64 * 1024;

    private const string PipePath = @"\\.\pipe\" + PipeName;
    internal const string SetupContinuationPipePath = @"\\.\pipe\MDGsm.Setup.Continuation.v1";
    // Dormant Service-lifetime reservation: deny every client SID until a separately approved activation path replaces it.
    private const string PipeLifecycleReservationSddl = "D:P";
    private const uint PipeAccessDuplex = 0x00000003;
    private const uint FileFlagFirstPipeInstance = 0x00080000;
    private const uint PipeRejectRemoteClients = 0x00000008;
    private const uint ErrorPipeConnected = 535;

    // FILE_READ_DATA | FILE_WRITE_DATA | FILE_READ_ATTRIBUTES | SYNCHRONIZE.
    // FILE_APPEND_DATA / FILE_CREATE_PIPE_INSTANCE (0x4), WRITE_DAC and
    // WRITE_OWNER are deliberately absent.
    internal const uint MinimumClientAccessMask = 0x00100083;
    private const uint PipeBufferBytes = 4096;

    private readonly SafePipeHandle _pipeHandle;
    private readonly O46ServiceProcessIdentity _serviceProcessIdentity;
    private readonly SecurityIdentifier? _authorizedOperatorSid;
    private readonly WindowsPipeWorkerState _workerState = new();
    private readonly object _connectSync = new();
    private IntPtr _connectThreadHandle;
    private bool _connectCancellationRequested;

    internal bool HasRegisteredConnectThread
    {
        get
        {
            lock (_connectSync)
                return _connectThreadHandle != IntPtr.Zero;
        }
    }
    private int _connected;
    private int _frameConsumed;
    private int _requestAuthenticated;
    private int _responseWritten;
    private int _responseDrainSettled;
    private readonly object _responseDrainSync = new();
    private IntPtr _responseDrainThreadHandle;
    private int _disposed;

    private O46LocalNamedPipeServer(
        SafePipeHandle pipeHandle,
        O46ServiceProcessIdentity serviceProcessIdentity,
        SecurityIdentifier? authorizedOperatorSid)
    {
        _pipeHandle = pipeHandle;
        _serviceProcessIdentity = serviceProcessIdentity;
        _authorizedOperatorSid = authorizedOperatorSid;
    }

    /// <summary>
    /// Creates an active-capable local endpoint for exactly one pre-authorized
    /// interactive operator SID. Broad aliases (Administrators, Users, Everyone,
    /// SYSTEM, service identities, and remote/interactive groups) are rejected.
    /// The SID must come from protected server-side setup configuration, never
    /// from a Named Pipe request payload.
    /// </summary>
    public static O46LocalNamedPipeServer Create(
        O46ServiceProcessIdentity serviceProcessIdentity,
        string authorizedOperatorSid)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(authorizedOperatorSid);
        var sid = new SecurityIdentifier(authorizedOperatorSid);
        return CreateWithSecurityDescriptor(
            serviceProcessIdentity,
            CreateOperatorSecurityDescriptor(sid),
            sid,
            PipePath);
    }

    private static bool IsBroadOrServiceSid(SecurityIdentifier sid) =>
        sid.IsWellKnown(WellKnownSidType.WorldSid) ||
        sid.IsWellKnown(WellKnownSidType.AuthenticatedUserSid) ||
        sid.IsWellKnown(WellKnownSidType.BuiltinAdministratorsSid) ||
        sid.IsWellKnown(WellKnownSidType.BuiltinUsersSid) ||
        sid.IsWellKnown(WellKnownSidType.LocalSystemSid) ||
        sid.IsWellKnown(WellKnownSidType.LocalServiceSid) ||
        sid.IsWellKnown(WellKnownSidType.NetworkServiceSid) ||
        sid.IsWellKnown(WellKnownSidType.InteractiveSid) ||
        string.Equals(sid.Value, "S-1-5-14", StringComparison.Ordinal) ||
        sid.IsWellKnown(WellKnownSidType.AnonymousSid);

    /// <summary>
    /// Creates a dormant lifecycle reservation for the Windows Service. Its
    /// protected DACL has no client ACEs, so CreateFile is denied to every
    /// client (including local Administrators) until an independently approved
    /// activation path creates the client-accessible endpoint.
    /// </summary>
    internal static string CreateOperatorSecurityDescriptor(SecurityIdentifier sid)
    {
        ArgumentNullException.ThrowIfNull(sid);
        if (IsBroadOrServiceSid(sid))
            throw new ArgumentException(
                "The O-46 Pipe ACL requires one exact operator user SID, not a group or service SID.",
                nameof(sid));

        return $"D:P(A;;0x{MinimumClientAccessMask:X8};;;{sid.Value})";
    }

    public static O46LocalNamedPipeServer CreateLifecycleReservation(
        O46ServiceProcessIdentity serviceProcessIdentity) =>
        CreateWithSecurityDescriptor(serviceProcessIdentity, PipeLifecycleReservationSddl, null, PipePath);

    /// <summary>
    /// Creates a separate one-request local endpoint for re-attesting the Setup
    /// operator after the one-time O-46 Owner-creation pipe has closed. This
    /// endpoint carries only a fixed continuation handshake; it cannot issue or
    /// claim an Owner and is not activated by Host registration.
    /// </summary>
    internal static O46LocalNamedPipeServer CreateSetupContinuation(
        O46ServiceProcessIdentity serviceProcessIdentity,
        string authorizedOperatorSid)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(authorizedOperatorSid);
        var sid = new SecurityIdentifier(authorizedOperatorSid);
        return CreateWithSecurityDescriptor(
            serviceProcessIdentity,
            CreateOperatorSecurityDescriptor(sid),
            sid,
            SetupContinuationPipePath);
    }

    private static O46LocalNamedPipeServer CreateWithSecurityDescriptor(
        O46ServiceProcessIdentity serviceProcessIdentity,
        string securityDescriptorSddl,
        SecurityIdentifier? authorizedOperatorSid,
        string pipePath)
    {
        if (!OperatingSystem.IsWindows())
        {
            throw new PlatformNotSupportedException("O-46 local bootstrap IPC is Windows-only.");
        }

        ArgumentNullException.ThrowIfNull(serviceProcessIdentity);
        if (serviceProcessIdentity.ServiceInstanceId == Guid.Empty)
        {
            throw new InvalidOperationException("The current service process has no valid ServiceInstanceId.");
        }

        if (!ConvertStringSecurityDescriptorToSecurityDescriptor(
                securityDescriptorSddl, 1, out var securityDescriptor, out _))
        {
            throw new Win32Exception(Marshal.GetLastWin32Error(),
                "The O-46 Named Pipe security descriptor could not be created.");
        }

        try
        {
            var attributes = new SecurityAttributes
            {
                Length = (uint)Marshal.SizeOf<SecurityAttributes>(),
                SecurityDescriptor = securityDescriptor,
                InheritHandle = false
            };

            var handle = CreateNamedPipe(
                pipePath,
                PipeAccessDuplex | FileFlagFirstPipeInstance,
                PipeRejectRemoteClients,
                1,
                PipeBufferBytes,
                PipeBufferBytes,
                0,
                ref attributes);

            if (handle.IsInvalid)
            {
                var error = Marshal.GetLastWin32Error();
                handle.Dispose();
                throw new Win32Exception(error,
                    "The first-instance O-46 local Named Pipe could not be created. The request was not exposed.");
            }

            return new O46LocalNamedPipeServer(handle, serviceProcessIdentity, authorizedOperatorSid);
        }
        finally
        {
            _ = LocalFree(securityDescriptor);
        }
    }

    /// <summary>
    /// Blocks until one local client connects. The handle is created with
    /// FILE_FLAG_FIRST_PIPE_INSTANCE and only one pipe instance is permitted.
    /// </summary>
    public void WaitForClient()
    {
        ThrowIfDisposed();
        _workerState.ThrowIfQuarantined();

        if (Interlocked.CompareExchange(ref _connected, 1, 0) != 0)
            throw new InvalidOperationException("The O-46 pipe already has a connected client.");

        Interlocked.Exchange(ref _frameConsumed, 0);
        Interlocked.Exchange(ref _requestAuthenticated, 0);
        Interlocked.Exchange(ref _responseWritten, 0);
        Interlocked.Exchange(ref _responseDrainSettled, 0);

        var connected = false;
        try
        {
            // This handle uses synchronous I/O. Track its worker thread so
            // service shutdown can cancel ConnectNamedPipe before disposing
            // the first-instance handle and restarting the Windows Service.
            using var registration = RegisterConnectThread();
            if (ConnectNamedPipe(_pipeHandle, IntPtr.Zero))
            {
                connected = true;
                return;
            }

            var error = Marshal.GetLastWin32Error();
            if (error == ErrorPipeConnected)
            {
                // The client connected between CreateNamedPipe and ConnectNamedPipe.
                connected = true;
                return;
            }

            if (error == ErrorOperationAborted && IsConnectCancellationRequested())
                throw new OperationCanceledException("The pending O-46 Named Pipe connection was cancelled during service shutdown.");

            throw new Win32Exception(error, "A client could not be connected to the O-46 local Named Pipe.");
        }
        finally
        {
            if (!connected)
                Interlocked.Exchange(ref _connected, 0);
        }
    }

    /// <summary>
    /// Cancels an in-flight synchronous ConnectNamedPipe operation and waits
    /// until its worker releases the tracked thread handle. Repeated cancellation
    /// covers the race where shutdown arrives just before the native call starts.
    /// No new connect can start after this method is called.
    /// </summary>
    public void CancelPendingConnection()
    {
        lock (_connectSync)
            _connectCancellationRequested = true;

        var deadline = Environment.TickCount64 + 10_000;
        while (true)
        {
            lock (_connectSync)
            {
                if (_connectThreadHandle == IntPtr.Zero)
                    return;

                if (!CancelSynchronousIo(_connectThreadHandle))
                {
                    var error = Marshal.GetLastWin32Error();
                    if (error != ErrorNotFound && error != ErrorOperationAborted)
                    {
                        throw new Win32Exception(error,
                            "The pending O-46 synchronous Named Pipe connection could not be cancelled.");
                    }
                }
            }

            if (Environment.TickCount64 >= deadline)
            {
                throw new TimeoutException(
                    "The O-46 Named Pipe worker did not leave its pending synchronous connection during service shutdown.");
            }

            System.Threading.Thread.Sleep(10);
        }
    }

    private bool IsConnectCancellationRequested()
    {
        lock (_connectSync)
            return _connectCancellationRequested;
    }

    private IDisposable RegisterConnectThread()
    {
        // CancelSynchronousIo requires THREAD_TERMINATE access to the target
        // worker thread. Keep this handle alive until ConnectNamedPipe returns.
        var threadHandle = OpenThread(ThreadTerminate, inheritHandle: false, GetCurrentThreadId());
        if (threadHandle == IntPtr.Zero)
            throw new Win32Exception(Marshal.GetLastWin32Error(),
                "The O-46 Named Pipe worker thread could not be opened for cancellable shutdown.");

        try
        {
            lock (_connectSync)
            {
                if (_connectCancellationRequested || Volatile.Read(ref _disposed) != 0)
                    throw new OperationCanceledException("The O-46 Pipe endpoint is stopping.");

                if (_connectThreadHandle != IntPtr.Zero)
                    throw new InvalidOperationException("Only one synchronous O-46 Pipe connection may be active.");

                _connectThreadHandle = threadHandle;
            }

            return new ConnectThreadRegistration(this, threadHandle);
        }
        catch
        {
            _ = CloseHandle(threadHandle);
            throw;
        }
    }

    private void ReleaseConnectThread(IntPtr threadHandle)
    {
        lock (_connectSync)
        {
            if (_connectThreadHandle == threadHandle)
                _connectThreadHandle = IntPtr.Zero;

            _ = CloseHandle(threadHandle);
        }
    }

    private sealed class ConnectThreadRegistration(
        O46LocalNamedPipeServer owner,
        IntPtr threadHandle) : IDisposable
    {
        private O46LocalNamedPipeServer? _owner = owner;

        public void Dispose() =>
            Interlocked.Exchange(ref _owner, null)?.ReleaseConnectThread(threadHandle);
    }

    /// <summary>
    /// Reads exactly one frame: a 4-byte unsigned little-endian byte count
    /// followed by that many payload bytes. Zero-length, oversized, truncated
    /// and repeated frames on one connection are rejected. Identity capture
    /// occurs after the complete frame is read and before the payload is returned.
    /// </summary>
    public O46AuthenticatedPipeRequest ReadAuthenticatedRequest(
        int maximumPayloadBytes = DefaultMaximumPayloadBytes)
    {
        ThrowIfDisposed();
        _workerState.ThrowIfQuarantined();

        if (Volatile.Read(ref _connected) == 0)
        {
            throw new InvalidOperationException("No O-46 Named Pipe client is connected.");
        }

        if (maximumPayloadBytes is < 1 or > DefaultMaximumPayloadBytes)
        {
            throw new ArgumentOutOfRangeException(nameof(maximumPayloadBytes),
                $"The maximum O-46 request size must be between 1 and {DefaultMaximumPayloadBytes} bytes.");
        }

        if (Interlocked.Exchange(ref _frameConsumed, 1) != 0)
        {
            throw new InvalidOperationException("Only one O-46 request frame is accepted per pipe connection.");
        }

        Span<byte> header = stackalloc byte[sizeof(uint)];
        ReadExactly(header);
        var payloadLength = System.Buffers.Binary.BinaryPrimitives.ReadUInt32LittleEndian(header);

        if (payloadLength == 0 || payloadLength > (uint)maximumPayloadBytes)
        {
            throw new InvalidDataException("The O-46 request frame length is invalid or exceeds the configured limit.");
        }

        var payload = new byte[checked((int)payloadLength)];
        try
        {
            ReadExactly(payload);

            // This method must run on a clean worker thread after the complete client
            // frame has been read. RevertToSelf is mandatory inside the capture path.
            var authorizedOperatorSid = _authorizedOperatorSid
                ?? throw new UnauthorizedAccessException("The dormant O-46 lifecycle reservation has no authorized client identity.");
            var binding = WindowsPipeClientIdentityCapture.Capture(
                _pipeHandle, _serviceProcessIdentity, authorizedOperatorSid, _workerState);

            // A consumed frame is not an authenticated request. Only publish the
            // response capability after token capture and all validation succeeded.
            Interlocked.Exchange(ref _requestAuthenticated, 1);
            return new O46AuthenticatedPipeRequest(payload, binding);
        }
        catch
        {
            System.Security.Cryptography.CryptographicOperations.ZeroMemory(payload);
            throw;
        }
    }

    /// <summary>
    /// Writes exactly one bounded length-prefixed response after the client's
    /// request frame and Windows token identity have been accepted. A failed
    /// or partial write quarantines this connection: a second response is
    /// never attempted on the same pipe instance.
    /// </summary>
    public void WriteResponse(
        ReadOnlySpan<byte> payload,
        int maximumPayloadBytes = DefaultMaximumPayloadBytes)
    {
        ThrowIfDisposed();
        _workerState.ThrowIfQuarantined();

        if (Volatile.Read(ref _connected) == 0 ||
            Volatile.Read(ref _frameConsumed) == 0 ||
            Volatile.Read(ref _requestAuthenticated) == 0)
        {
            throw new InvalidOperationException(
                "An O-46 response may be written only after one authenticated request has been consumed.");
        }

        if (maximumPayloadBytes is < 1 or > DefaultMaximumPayloadBytes ||
            payload.Length is < 1 ||
            payload.Length > maximumPayloadBytes)
        {
            throw new ArgumentOutOfRangeException(nameof(payload),
                $"The O-46 response size must be between 1 and {DefaultMaximumPayloadBytes} bytes.");
        }

        if (Interlocked.CompareExchange(ref _responseWritten, -1, 0) != 0)
            throw new InvalidOperationException("Only one O-46 response is accepted per pipe connection.");

        var frame = new byte[sizeof(uint) + payload.Length];
        try
        {
            System.Buffers.Binary.BinaryPrimitives.WriteUInt32LittleEndian(
                frame.AsSpan(0, sizeof(uint)), checked((uint)payload.Length));
            payload.CopyTo(frame.AsSpan(sizeof(uint)));
            WriteExactly(frame);
            Interlocked.Exchange(ref _responseWritten, 1);
        }
        finally
        {
            System.Security.Cryptography.CryptographicOperations.ZeroMemory(frame);
        }
    }

    private void WriteExactly(ReadOnlySpan<byte> source)
    {
        var offset = 0;
        var buffer = source.ToArray();
        try
        {
            while (offset < buffer.Length)
            {
                var requested = (uint)(buffer.Length - offset);
                if (!WriteFile(_pipeHandle, buffer, requested, out var written, IntPtr.Zero))
                {
                    throw new Win32Exception(Marshal.GetLastWin32Error(),
                        "The O-46 response frame could not be written completely.");
                }

                if (written == 0)
                    throw new EndOfStreamException("The O-46 client disconnected before the response frame was written.");

                offset += checked((int)written);
            }
        }
        finally
        {
            System.Security.Cryptography.CryptographicOperations.ZeroMemory(buffer);
        }
    }

    /// <summary>
    /// Drains the response from the server-side pipe buffer before disconnecting.
    /// FlushFileBuffers returns only after the client has read every buffered byte.
    /// A dedicated native-I/O thread lets the service cancel a slow or non-reading
    /// authorized client after the supplied deadline without blocking shutdown.
    /// </summary>
    public void FlushResponseToClient(TimeSpan timeout)
    {
        ThrowIfDisposed();
        _workerState.ThrowIfQuarantined();

        if (Volatile.Read(ref _connected) == 0 ||
            Volatile.Read(ref _responseWritten) != 1)
        {
            throw new InvalidOperationException(
                "An O-46 response can be drained only after one complete response has been written to a connected client.");
        }

        if (timeout <= TimeSpan.Zero || timeout > TimeSpan.FromMinutes(1))
            throw new ArgumentOutOfRangeException(nameof(timeout),
                "The O-46 response drain timeout must be greater than zero and no more than one minute.");

        Exception? flushFailure = null;
        using var registered = new ManualResetEventSlim(false);
        var flushThread = new Thread(() =>
        {
            try
            {
                FlushResponseOnCurrentThread(registered);
            }
            catch (Exception exception)
            {
                flushFailure = exception;
                if (!registered.IsSet)
                    registered.Set();
            }
        })
        {
            IsBackground = true,
            Name = "MDGsm O-46 Pipe response drain"
        };

        try
        {
            flushThread.Start();
            registered.Wait();

            if (!flushThread.Join(timeout))
            {
                CancelPendingResponseDrain();
                if (!flushThread.Join(TimeSpan.FromSeconds(10)))
                {
                    throw new TimeoutException(
                        "The O-46 response-drain thread did not exit after synchronous I/O cancellation.");
                }

                Interlocked.Exchange(ref _responseDrainSettled, 1);
                throw new O46PipeResponseDrainTimeoutException();
            }

            Interlocked.Exchange(ref _responseDrainSettled, 1);
            if (flushFailure is not null)
                System.Runtime.ExceptionServices.ExceptionDispatchInfo.Capture(flushFailure).Throw();
        }
        catch
        {
            if (!flushThread.IsAlive)
                Interlocked.Exchange(ref _responseDrainSettled, 1);
            throw;
        }
    }

    /// <summary>
    /// Cancels an in-flight response drain without cancelling or changing
    /// the named-pipe endpoint's next-client lifecycle.
    /// </summary>
    public void CancelPendingResponseDrain()
    {
        var deadline = Environment.TickCount64 + 10_000;
        while (true)
        {
            lock (_responseDrainSync)
            {
                if (_responseDrainThreadHandle == IntPtr.Zero)
                    return;

                if (!CancelSynchronousIo(_responseDrainThreadHandle))
                {
                    var error = Marshal.GetLastWin32Error();
                    if (error != ErrorNotFound && error != ErrorOperationAborted)
                    {
                        throw new Win32Exception(error,
                            "The pending O-46 response drain could not be cancelled.");
                    }
                }
            }

            if (Environment.TickCount64 >= deadline)
            {
                throw new TimeoutException(
                    "The O-46 response-drain worker did not leave its pending synchronous flush.");
            }

            Thread.Sleep(10);
        }
    }

    private void FlushResponseOnCurrentThread(ManualResetEventSlim registered)
    {
        // FlushFileBuffers is synchronous and must be cancellable by a distinct
        // thread. Register the native thread handle before publishing readiness.
        var threadHandle = OpenThread(ThreadTerminate, inheritHandle: false, GetCurrentThreadId());
        if (threadHandle == IntPtr.Zero)
        {
            registered.Set();
            throw new Win32Exception(Marshal.GetLastWin32Error(),
                "The O-46 response-drain thread could not be opened for bounded cancellation.");
        }

        try
        {
            lock (_responseDrainSync)
            {
                if (_responseDrainThreadHandle != IntPtr.Zero)
                    throw new InvalidOperationException("An O-46 response drain is already active.");

                _responseDrainThreadHandle = threadHandle;
            }

            registered.Set();
            if (!FlushFileBuffers(_pipeHandle))
            {
                var error = Marshal.GetLastWin32Error();
                if (error == ErrorOperationAborted)
                    throw new OperationCanceledException("The O-46 response drain was cancelled.");

                throw new Win32Exception(error,
                    "The O-46 response was not fully consumed by the local client.");
            }
        }
        finally
        {
            lock (_responseDrainSync)
            {
                if (_responseDrainThreadHandle == threadHandle)
                    _responseDrainThreadHandle = IntPtr.Zero;

                _ = CloseHandle(threadHandle);
            }
        }
    }

    /// <summary>
    /// Ends the current connection. The pipe handle remains owned by this
    /// instance so the service may accept a later reconnect in the same process.
    /// </summary>
    public void DisconnectClient()
    {
        ThrowIfDisposed();
        _workerState.ThrowIfQuarantined();

        if (Volatile.Read(ref _responseWritten) == 1 &&
            Volatile.Read(ref _responseDrainSettled) == 0)
        {
            throw new InvalidOperationException(
                "An O-46 response must have a completed or bounded drain attempt before disconnecting the client.");
        }

        if (Interlocked.Exchange(ref _connected, 0) == 0)
        {
            return;
        }

        if (!DisconnectNamedPipe(_pipeHandle))
        {
            var error = Marshal.GetLastWin32Error();
            if (error != 233) // ERROR_PIPE_NOT_CONNECTED: client already disconnected.
            {
                throw new Win32Exception(error, "The O-46 Named Pipe client could not be disconnected.");
            }
        }
    }

    private void ReadExactly(Span<byte> destination)
    {
        var offset = 0;
        var buffer = new byte[destination.Length];
        try
        {
            while (offset < destination.Length)
            {
                var requested = (uint)(destination.Length - offset);
                if (!ReadFile(_pipeHandle, buffer, requested, out var read, IntPtr.Zero))
                {
                    throw new Win32Exception(Marshal.GetLastWin32Error(),
                        "The O-46 Named Pipe request frame could not be read completely.");
                }

                if (read == 0)
                {
                    throw new EndOfStreamException("The O-46 client disconnected before the complete request frame arrived.");
                }

                buffer.AsSpan(0, checked((int)read)).CopyTo(destination[offset..]);
                offset += checked((int)read);
            }
        }
        finally
        {
            System.Security.Cryptography.CryptographicOperations.ZeroMemory(buffer);
        }
    }

    private void ThrowIfDisposed()
    {
        ObjectDisposedException.ThrowIf(Volatile.Read(ref _disposed) != 0, this);
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref _disposed, 1) != 0)
            return;

        try
        {
            CancelPendingResponseDrain();
        }
        finally
        {
            try
            {
                CancelPendingConnection();
            }
            finally
            {
                _pipeHandle.Dispose();
            }
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct SecurityAttributes
    {
        public uint Length;
        public IntPtr SecurityDescriptor;
        [MarshalAs(UnmanagedType.Bool)]
        public bool InheritHandle;
    }

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true,
        EntryPoint = "ConvertStringSecurityDescriptorToSecurityDescriptorW")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool ConvertStringSecurityDescriptorToSecurityDescriptor(
        string stringSecurityDescriptor,
        uint stringSDRevision,
        out IntPtr securityDescriptor,
        out uint securityDescriptorSize);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true,
        EntryPoint = "CreateNamedPipeW")]
    private static extern SafePipeHandle CreateNamedPipe(
        string name,
        uint openMode,
        uint pipeMode,
        uint maximumInstances,
        uint outputBufferSize,
        uint inputBufferSize,
        uint defaultTimeout,
        ref SecurityAttributes securityAttributes);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool ConnectNamedPipe(SafePipeHandle pipeHandle, IntPtr overlapped);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool DisconnectNamedPipe(SafePipeHandle pipeHandle);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool FlushFileBuffers(SafePipeHandle pipeHandle);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool ReadFile(
        SafePipeHandle file,
        [Out] byte[] buffer,
        uint bytesToRead,
        out uint bytesRead,
        IntPtr overlapped);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool WriteFile(
        SafePipeHandle file,
        [In] byte[] buffer,
        uint bytesToWrite,
        out uint bytesWritten,
        IntPtr overlapped);

    private const uint ThreadTerminate = 0x0001;
    private const int ErrorNotFound = 1168;
    private const int ErrorOperationAborted = 995;

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr OpenThread(
        uint desiredAccess,
        [MarshalAs(UnmanagedType.Bool)] bool inheritHandle,
        uint threadId);

    [DllImport("kernel32.dll")]
    private static extern uint GetCurrentThreadId();

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CancelSynchronousIo(IntPtr threadHandle);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CloseHandle(IntPtr handle);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr LocalFree(IntPtr memory);
}
 

public sealed class O46PipeResponseDrainTimeoutException()
    : TimeoutException("The O-46 local client did not consume the response before the bounded drain deadline.")
{
}
