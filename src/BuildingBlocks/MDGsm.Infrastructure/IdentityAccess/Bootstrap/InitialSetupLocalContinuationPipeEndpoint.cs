using System.Security.Cryptography;
using System.Text;
using System.Runtime.Versioning;

namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

/// <summary>
/// Server-created, one-use evidence that a fresh local Setup continuation
/// handshake was accepted on the dedicated continuation Pipe. The constructor
/// is internal so Wizard/client code cannot manufacture this capability.
/// </summary>
public sealed class AuthenticatedLocalSetupPipeClient
{
    public static readonly TimeSpan DefaultLifetime = TimeSpan.FromSeconds(60);

    private readonly TimeProvider _timeProvider;
    private readonly long _createdTimestamp;
    private readonly TimeSpan _lifetime;
    private int _consumed;

    internal AuthenticatedLocalSetupPipeClient(WindowsLogonSessionBinding binding)
        : this(binding, TimeProvider.System, DefaultLifetime)
    {
    }

    internal AuthenticatedLocalSetupPipeClient(
        WindowsLogonSessionBinding binding,
        TimeProvider timeProvider,
        TimeSpan lifetime)
    {
        Binding = binding.Validate();
        _timeProvider = timeProvider ?? throw new ArgumentNullException(nameof(timeProvider));
        if (lifetime <= TimeSpan.Zero || lifetime > TimeSpan.FromMinutes(2))
            throw new ArgumentOutOfRangeException(nameof(lifetime), "A local continuation context lifetime must be positive and no longer than two minutes.");
        _lifetime = lifetime;
        _createdTimestamp = _timeProvider.GetTimestamp();
        HandshakeId = Guid.CreateVersion7();
    }

    public WindowsLogonSessionBinding Binding { get; }
    public Guid HandshakeId { get; }
    public bool IsExpired => _timeProvider.GetElapsedTime(_createdTimestamp) >= _lifetime;

    internal bool TryConsume() =>
        Interlocked.CompareExchange(ref _consumed, 1, 0) == 0;
}

/// <summary>
/// Separate local-only continuation Pipe. It does not expose O-46 Issue/Claim
/// operations and uses a distinct pipe path, exact operator SID DACL and the
/// existing server-side Windows token capture routine. The endpoint remains
/// dormant unless an explicitly approved Platform host creates it; no Host
/// registration or automatic activation is added here.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class InitialSetupLocalContinuationPipeEndpoint : IDisposable
{
    public const string PipeName = "MDGsm.Setup.Continuation.v1";

    private static readonly byte[] HandshakeRequest =
        Encoding.ASCII.GetBytes("MDGSM-SETUP-CONTINUATION-V1");
    private static readonly byte[] HandshakeAcknowledgement =
        Encoding.ASCII.GetBytes("SETUP-CONTINUATION-ATTESTED-V1");

    private readonly O46LocalNamedPipeServer _server;

    private InitialSetupLocalContinuationPipeEndpoint(O46LocalNamedPipeServer server) =>
        _server = server ?? throw new ArgumentNullException(nameof(server));

    public static InitialSetupLocalContinuationPipeEndpoint Create(
        O46ServiceProcessIdentity serviceProcessIdentity,
        string authorizedOperatorSid)
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("The Setup continuation Pipe is Windows-only.");

        return new InitialSetupLocalContinuationPipeEndpoint(
            O46LocalNamedPipeServer.CreateSetupContinuation(serviceProcessIdentity, authorizedOperatorSid));
    }

    public void WaitForClient() => _server.WaitForClient();

    /// <summary>
    /// Reads the exact fixed handshake, lets the shared Windows Pipe capture
    /// code attest SID/LUID/Terminal-Services SessionId and current ServiceInstanceId,
    /// writes a fixed acknowledgement, then disconnects before returning the
    /// one-use in-process context. No caller-supplied identity field is accepted.
    /// </summary>
    public AuthenticatedLocalSetupPipeClient AuthenticateOneClientAndDisconnect()
    {
        var request = _server.ReadAuthenticatedRequest(HandshakeRequest.Length);
        try
        {
            if (request.Payload.Length != HandshakeRequest.Length ||
                !CryptographicOperations.FixedTimeEquals(request.Payload, HandshakeRequest))
                throw new UnauthorizedAccessException("The Setup continuation handshake payload is invalid.");

            var authenticated = new AuthenticatedLocalSetupPipeClient(request.ClientBinding);
            _server.WriteResponse(HandshakeAcknowledgement);
            _server.FlushResponseToClient(TimeSpan.FromSeconds(10));
            return authenticated;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(request.Payload);
            _server.DisconnectClient();
        }
    }

    /// <summary>
    /// Authenticates one local continuation client, keeps the pipe connection
    /// open while the server completes the requested Platform orchestration,
    /// then returns the bounded result on the same authenticated connection.
    /// The callback receives only server-captured Windows identity evidence.
    /// </summary>
    public async Task<TResponse> AuthenticateOneClientAndRespondAsync<TResponse>(
        Func<AuthenticatedLocalSetupPipeClient, CancellationToken, Task<TResponse>> handler,
        Func<TResponse, byte[]> serializeResponse,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(handler);
        ArgumentNullException.ThrowIfNull(serializeResponse);
        cancellationToken.ThrowIfCancellationRequested();

        O46AuthenticatedPipeRequest request;
        try
        {
            request = _server.ReadAuthenticatedRequest(HandshakeRequest.Length);
        }
        catch
        {
            _server.DisconnectClient();
            throw;
        }

        byte[]? responseBytes = null;
        try
        {
            if (request.Payload.Length != HandshakeRequest.Length ||
                !CryptographicOperations.FixedTimeEquals(request.Payload, HandshakeRequest))
                throw new UnauthorizedAccessException("The Setup continuation handshake payload is invalid.");

            var authenticated = new AuthenticatedLocalSetupPipeClient(request.ClientBinding);
            var response = await handler(authenticated, cancellationToken).ConfigureAwait(false);
            cancellationToken.ThrowIfCancellationRequested();
            responseBytes = serializeResponse(response);
            if (responseBytes is null || responseBytes.Length is 0 or > O46LocalNamedPipeServer.DefaultMaximumPayloadBytes)
                throw new InvalidDataException("The Setup continuation response is outside its fixed size limit.");

            _server.WriteResponse(responseBytes);
            _server.FlushResponseToClient(TimeSpan.FromSeconds(45));
            return response;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(request.Payload);
            if (responseBytes is not null)
                CryptographicOperations.ZeroMemory(responseBytes);
            _server.DisconnectClient();
        }
    }

    public void CancelPendingConnection() => _server.CancelPendingConnection();

    public void CancelPendingResponseDrain() => _server.CancelPendingResponseDrain();

    public void Dispose() => _server.Dispose();
}
