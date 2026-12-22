using System.Buffers.Binary;
using System.IO;
using System.IO.Pipes;
using System.Security.Principal;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace MDGsm.Desktop;

/// <summary>
/// Desktop-side O-46 client. It opens one local, authenticated Windows Pipe
/// connection per protocol operation and never accepts a caller-supplied SID.
/// The API service derives the caller identity from the impersonated pipe token.
/// </summary>
internal sealed class O46OwnerBootstrapPipeClient
{
    private const string PipeName = "MDGsm.O46.OwnerBootstrap.v1";
    private const int ProtocolVersion = 1;
    private const int MaximumPayloadBytes = 64 * 1024;
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        PropertyNameCaseInsensitive = false,
        MaxDepth = 4,
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow
    };

    public async Task<O46PipeReply> IssueAsync(
        string username,
        string password,
        string displayName,
        string phoneNumber,
        CancellationToken cancellationToken)
    {
        var request = JsonSerializer.SerializeToUtf8Bytes(new
        {
            protocolVersion = ProtocolVersion,
            operation = "issue",
            username,
            password,
            displayName,
            phoneNumber
        }, JsonOptions);
        try
        {
            return await SendAsync(request, cancellationToken);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(request);
        }
    }

    public async Task<O46PipeReply> PrepareInitialSetupInputsAsync(
        string shopDisplayName,
        int jalaliFiscalYear,
        CancellationToken cancellationToken)
    {
        var request = JsonSerializer.SerializeToUtf8Bytes(new
        {
            protocolVersion = ProtocolVersion,
            operation = "prepare",
            shopDisplayName,
            jalaliFiscalYear
        }, JsonOptions);
        try
        {
            return await SendAsync(request, cancellationToken);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(request);
        }
    }

    public async Task<O46PipeReply> GetRecoveryStatusAsync(CancellationToken cancellationToken)
    {
        var request = JsonSerializer.SerializeToUtf8Bytes(new
        {
            protocolVersion = ProtocolVersion,
            operation = "status"
        }, JsonOptions);
        try
        {
            return await SendAsync(request, cancellationToken);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(request);
        }
    }

    public async Task<O46PipeReply> RecoverAsync(CancellationToken cancellationToken)
    {
        var request = JsonSerializer.SerializeToUtf8Bytes(new
        {
            protocolVersion = ProtocolVersion,
            operation = "recover"
        }, JsonOptions);
        try
        {
            return await SendAsync(request, cancellationToken);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(request);
        }
    }

    public async Task<O46PipeReply> ClaimAsync(
        Guid challengeId,
        byte[] rawChallenge,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(rawChallenge);
        if (challengeId == Guid.Empty || rawChallenge.Length != 32)
            throw new ArgumentException("The O-46 challenge response is invalid.");

        var request = JsonSerializer.SerializeToUtf8Bytes(new
        {
            protocolVersion = ProtocolVersion,
            operation = "claim",
            challengeId = challengeId.ToString("D"),
            challenge = Convert.ToBase64String(rawChallenge)
        }, JsonOptions);
        try
        {
            return await SendAsync(request, cancellationToken);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(request);
        }
    }

    private static async Task<O46PipeReply> SendAsync(
        byte[] request,
        CancellationToken cancellationToken)
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("راه‌اندازی مالک اولیه فقط روی میزبان Windows مجاز است.");

        if (request.Length is 0 or > MaximumPayloadBytes)
            throw new InvalidDataException("اندازه درخواست O-46 خارج از محدوده مجاز است.");

        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeout.CancelAfter(TimeSpan.FromSeconds(15));

        const PipeAccessRights clientRights =
            PipeAccessRights.ReadData |
            PipeAccessRights.WriteData |
            PipeAccessRights.ReadAttributes |
            PipeAccessRights.Synchronize;
        await using var pipe = new NamedPipeClientStream(
            ".",
            PipeName,
            clientRights,
            PipeOptions.Asynchronous,
            TokenImpersonationLevel.Impersonation,
            HandleInheritability.None);

        await pipe.ConnectAsync(timeout.Token).ConfigureAwait(false);
        // Do not disclose owner credentials or the one-time Challenge until the
        // connected endpoint is proven to be the running MDGsmApi Windows Service.
        O46NamedPipeServerIdentityVerifier.Verify(pipe.SafePipeHandle);

        var header = new byte[sizeof(uint)];
        BinaryPrimitives.WriteUInt32LittleEndian(header, checked((uint)request.Length));
        await pipe.WriteAsync(header, timeout.Token).ConfigureAwait(false);
        await pipe.WriteAsync(request, timeout.Token).ConfigureAwait(false);
        await pipe.FlushAsync(timeout.Token).ConfigureAwait(false);

        await pipe.ReadExactlyAsync(header, timeout.Token).ConfigureAwait(false);
        var responseLength = BinaryPrimitives.ReadUInt32LittleEndian(header);
        if (responseLength is 0 or > MaximumPayloadBytes)
            throw new InvalidDataException("پاسخ سرویس راه‌اندازی معتبر نیست.");

        var response = new byte[checked((int)responseLength)];
        try
        {
            await pipe.ReadExactlyAsync(response, timeout.Token).ConfigureAwait(false);
            var reply = JsonSerializer.Deserialize<O46PipeReply>(response, JsonOptions)
                ?? throw new InvalidDataException("پاسخ سرویس راه‌اندازی خالی است.");
            if (reply.ProtocolVersion != ProtocolVersion || string.IsNullOrWhiteSpace(reply.Status))
                throw new InvalidDataException("نسخه یا وضعیت پاسخ سرویس راه‌اندازی معتبر نیست.");
            return reply;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(response);
            CryptographicOperations.ZeroMemory(header);
        }
    }
}

internal sealed record O46PipeReply(
    int ProtocolVersion,
    string Status,
    Guid? SetupOperationId = null,
    Guid? ChallengeId = null,
    DateTime? ExpiresAtUtc = null,
    byte[]? Challenge = null,
    Guid? AccountId = null,
    Guid? ReceiptId = null);


/// <summary>
/// Authenticates the connected Named Pipe server against the Windows Service
/// Control Manager before the client sends any credential or Challenge bytes.
/// A pipe-name match alone is insufficient because a local process could
/// pre-create the pipe name and wait for a Wizard connection.
/// </summary>
internal static class O46NamedPipeServerIdentityVerifier
{
    private const string ApiServiceName = "MDGsmApi";
    private const uint ScManagerConnect = 0x0001;
    private const uint ServiceQueryStatus = 0x0004;
    private const uint ServiceRunning = 0x00000004;
    private const int ScStatusProcessInfo = 0;

    public static void Verify(SafePipeHandle connectedPipe)
    {
        ArgumentNullException.ThrowIfNull(connectedPipe);
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("O-46 server authentication requires Windows.");

        if (connectedPipe.IsInvalid || connectedPipe.IsClosed ||
            !GetNamedPipeServerProcessId(connectedPipe, out var pipeServerProcessId) ||
            pipeServerProcessId == 0)
        {
            throw Denied("The connected O-46 Pipe server process could not be established.");
        }

        using var scm = OpenSCManager(null, null, ScManagerConnect);
        if (scm.IsInvalid)
            throw Denied("The Windows Service Control Manager could not authenticate the O-46 Pipe server.");

        using var service = OpenService(scm, ApiServiceName, ServiceQueryStatus);
        if (service.IsInvalid)
            throw Denied("The expected MDGsmApi Windows Service could not be queried.");

        if (!QueryServiceStatusEx(
                service,
                ScStatusProcessInfo,
                out var status,
                checked((uint)Marshal.SizeOf<ServiceStatusProcess>()),
                out _))
        {
            throw Denied("The MDGsmApi Windows Service process identity could not be queried.");
        }

        if (status.CurrentState != ServiceRunning ||
            status.ProcessId == 0 ||
            status.ProcessId != pipeServerProcessId)
        {
            throw new UnauthorizedAccessException(
                "The connected Named Pipe is not owned by the currently running MDGsmApi Windows Service process.");
        }
    }

    private static UnauthorizedAccessException Denied(string message) =>
        new(message, new Win32Exception(Marshal.GetLastWin32Error()));

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetNamedPipeServerProcessId(
        SafePipeHandle pipe,
        out uint serverProcessId);

    [DllImport("advapi32.dll", EntryPoint = "OpenSCManagerW", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern SafeServiceHandle OpenSCManager(
        string? machineName,
        string? databaseName,
        uint desiredAccess);

    [DllImport("advapi32.dll", EntryPoint = "OpenServiceW", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern SafeServiceHandle OpenService(
        SafeServiceHandle serviceManager,
        string serviceName,
        uint desiredAccess);

    [DllImport("advapi32.dll", EntryPoint = "QueryServiceStatusEx", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool QueryServiceStatusEx(
        SafeServiceHandle service,
        int infoLevel,
        out ServiceStatusProcess serviceStatus,
        uint bufferSize,
        out uint bytesNeeded);

    [DllImport("advapi32.dll", EntryPoint = "CloseServiceHandle", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CloseServiceHandle(IntPtr handle);

    [StructLayout(LayoutKind.Sequential)]
    private struct ServiceStatusProcess
    {
        public uint ServiceType;
        public uint CurrentState;
        public uint ControlsAccepted;
        public uint Win32ExitCode;
        public uint ServiceSpecificExitCode;
        public uint CheckPoint;
        public uint WaitHint;
        public uint ProcessId;
        public uint ServiceFlags;
    }

    private sealed class SafeServiceHandle : SafeHandleZeroOrMinusOneIsInvalid
    {
        public SafeServiceHandle() : base(ownsHandle: true) { }

        protected override bool ReleaseHandle() => CloseServiceHandle(handle);
    }
}
