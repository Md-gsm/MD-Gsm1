using System.IO.Pipes;
using System.Security.Principal;
using System.Security.Cryptography;
using System.ComponentModel;
using System.Diagnostics;
using System.Text;
using System.Runtime.Versioning;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

[SupportedOSPlatform("windows")]
public sealed class O46LocalNamedPipeServerIntegrationTests
{
    [Fact]
    public void Active_pipe_acl_grants_only_minimum_client_data_rights_to_the_exact_operator_sid()
    {
        var operatorSid = new SecurityIdentifier("S-1-5-21-1-2-3-1001");
        var expected = $"D:P(A;;0x{O46LocalNamedPipeServer.MinimumClientAccessMask:X8};;;{operatorSid.Value})";

        Assert.Equal(expected, O46LocalNamedPipeServer.CreateOperatorSecurityDescriptor(operatorSid));
        Assert.False(expected.Contains("GA", StringComparison.Ordinal));
        Assert.False(expected.Contains("WD", StringComparison.Ordinal));
        Assert.False(expected.Contains("WO", StringComparison.Ordinal));
        Assert.Equal(0u, O46LocalNamedPipeServer.MinimumClientAccessMask & 0x00000004);
    }

    [Fact]
    public void Active_pipe_acl_builder_rejects_broad_and_service_sid_principals()
    {
        var administrators = new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null);
        var localService = new SecurityIdentifier(WellKnownSidType.LocalServiceSid, null);

        Assert.Throws<ArgumentException>(() =>
            O46LocalNamedPipeServer.CreateOperatorSecurityDescriptor(administrators));
        Assert.Throws<ArgumentException>(() =>
            O46LocalNamedPipeServer.CreateOperatorSecurityDescriptor(localService));
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Service_stop_cancels_pending_synchronous_connect_and_releases_first_pipe_instance()
    {
        if (!OperatingSystem.IsWindows())
            return;

        var operatorSid = WindowsIdentity.GetCurrent().User?.Value
            ?? throw new InvalidOperationException("The integration test has no Windows user SID.");
        var firstServer = O46LocalNamedPipeServer.Create(
            new O46ServiceProcessIdentity(), operatorSid);

        try
        {
            var wait = Task.Run(() => Record.Exception(firstServer.WaitForClient));
            Assert.True(
                SpinWait.SpinUntil(() => firstServer.HasRegisteredConnectThread, TimeSpan.FromSeconds(5)),
                "The synchronous Pipe worker did not register its thread handle.");

            firstServer.CancelPendingConnection();
            var failure = await wait.WaitAsync(TimeSpan.FromSeconds(10));
            Assert.NotNull(failure);
            Assert.True(
                failure is OperationCanceledException ||
                failure is Win32Exception native && native.NativeErrorCode == 995,
                "The pending synchronous ConnectNamedPipe call must end with cancellation. Actual: " +
                failure.GetType().FullName + ": " + failure.Message);
        }
        finally
        {
            firstServer.Dispose();
        }

        // FILE_FLAG_FIRST_PIPE_INSTANCE must be reusable immediately after
        // a clean service stop; an old synchronous connect must not squat.
        using var restartedServer = O46LocalNamedPipeServer.Create(
            new O46ServiceProcessIdentity(), operatorSid);
    }

    [Fact]
    [Trait("Category", "Integration")]
    public void Dormant_lifecycle_reservation_denies_client_opens_for_every_sid()
    {
        if (!OperatingSystem.IsWindows())
        {
            return;
        }

        using var reservation = O46LocalNamedPipeServer.CreateLifecycleReservation(
            new O46ServiceProcessIdentity());

        using var client = CreateFile(
            @"\\.\pipe\" + O46LocalNamedPipeServer.PipeName,
            O46LocalNamedPipeServer.MinimumClientAccessMask,
            0,
            IntPtr.Zero,
            OpenExisting,
            0,
            IntPtr.Zero);

        Assert.True(client.IsInvalid,
            "The dormant lifecycle reservation must not grant client access before separately authorized activation.");
        Assert.Equal(5, Marshal.GetLastWin32Error()); // ERROR_ACCESS_DENIED
    }

    [Fact]
    [Trait("Category", "Integration")]
    public void Exact_operator_sid_acl_denies_another_local_user()
    {
        if (!OperatingSystem.IsWindows())
            return;

        using var server = O46LocalNamedPipeServer.Create(
            new O46ServiceProcessIdentity(), "S-1-5-21-1-2-3-9999");

        using var client = CreateFile(
            @"\\.\pipe\" + O46LocalNamedPipeServer.PipeName,
            O46LocalNamedPipeServer.MinimumClientAccessMask,
            0,
            IntPtr.Zero,
            OpenExisting,
            0,
            IntPtr.Zero);

        Assert.True(client.IsInvalid);
        Assert.Equal(5, Marshal.GetLastWin32Error()); // ERROR_ACCESS_DENIED
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task First_instance_blocks_pipe_squatting_and_captures_same_session_reconnect()
    {
        if (!OperatingSystem.IsWindows())
        {
            return;
        }

        // Simulate an untrusted process pre-creating the well-known pipe name.
        // FILE_FLAG_FIRST_PIPE_INSTANCE must make the production server fail closed.
        using (var squattedPipe = new NamedPipeServerStream(
            O46LocalNamedPipeServer.PipeName, PipeDirection.InOut, 1, PipeTransmissionMode.Byte))
        {
            var exception = Assert.Throws<Win32Exception>(() =>
                O46LocalNamedPipeServer.Create(new O46ServiceProcessIdentity(), WindowsIdentity.GetCurrent().User?.Value
                ?? throw new InvalidOperationException("The test process has no Windows user SID.")));
            Assert.True(exception.NativeErrorCode is 5 or 231,
                $"Expected pipe-name collision to reject the first instance; Win32 error was {exception.NativeErrorCode}."); // ACCESS_DENIED / PIPE_BUSY
        }

        var serviceProcessIdentity = new O46ServiceProcessIdentity();
        using var server = O46LocalNamedPipeServer.Create(serviceProcessIdentity, WindowsIdentity.GetCurrent().User?.Value
                ?? throw new InvalidOperationException("The test process has no Windows user SID."));
        var expectedSid = WindowsIdentity.GetCurrent().User?.Value;
        Assert.False(string.IsNullOrWhiteSpace(expectedSid));

        WindowsLogonSessionBinding firstBinding;
        var acceptFirst = Task.Run(server.WaitForClient);
        using (var firstClient = new NamedPipeClientStream(
            ".", O46LocalNamedPipeServer.PipeName,
            PipeAccessRights.ReadData | PipeAccessRights.WriteData |
            PipeAccessRights.ReadAttributes | PipeAccessRights.Synchronize,
            PipeOptions.Asynchronous, TokenImpersonationLevel.Impersonation, HandleInheritability.None))
        {
            firstClient.Connect(10_000);
            await acceptFirst.WaitAsync(TimeSpan.FromSeconds(10));
            await WriteFrameAsync(firstClient, [0x4f, 0x34, 0x36, 0x01]);

            var request = server.ReadAuthenticatedRequest();
            Assert.Equal(new byte[] { 0x4f, 0x34, 0x36, 0x01 }, request.Payload);
            firstBinding = request.ClientBinding;
            Assert.Throws<InvalidOperationException>(() => server.ReadAuthenticatedRequest());
        }

        Assert.Equal(expectedSid, firstBinding.UserSid);
        Assert.NotEqual(0UL, firstBinding.AuthenticationId);
        Assert.Equal((uint)Process.GetCurrentProcess().SessionId, firstBinding.TerminalServicesSessionId);
        Assert.Equal(serviceProcessIdentity.ServiceInstanceId, firstBinding.ServiceInstanceId);

        server.DisconnectClient();

        var acceptReconnect = Task.Run(server.WaitForClient);
        using (var reconnectClient = new NamedPipeClientStream(
            ".", O46LocalNamedPipeServer.PipeName,
            PipeAccessRights.ReadData | PipeAccessRights.WriteData |
            PipeAccessRights.ReadAttributes | PipeAccessRights.Synchronize,
            PipeOptions.Asynchronous, TokenImpersonationLevel.Impersonation, HandleInheritability.None))
        {
            reconnectClient.Connect(10_000);
            await acceptReconnect.WaitAsync(TimeSpan.FromSeconds(10));
            await WriteFrameAsync(reconnectClient, [0x4f, 0x34, 0x36, 0x02]);

            var reconnect = server.ReadAuthenticatedRequest();
            Assert.Equal(new byte[] { 0x4f, 0x34, 0x36, 0x02 }, reconnect.Payload);
            Assert.True(reconnect.ClientBinding.IsExactContinuationOf(firstBinding));
        }

        server.DisconnectClient();
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task One_authenticated_request_receives_one_bounded_response_frame()
    {
        if (!OperatingSystem.IsWindows())
            return;

        var serviceProcessIdentity = new O46ServiceProcessIdentity();
        using var server = O46LocalNamedPipeServer.Create(serviceProcessIdentity, WindowsIdentity.GetCurrent().User?.Value
                ?? throw new InvalidOperationException("The test process has no Windows user SID."));
        var accept = Task.Run(server.WaitForClient);

        using var client = new NamedPipeClientStream(
            ".", O46LocalNamedPipeServer.PipeName,
            PipeAccessRights.ReadData | PipeAccessRights.WriteData |
            PipeAccessRights.ReadAttributes | PipeAccessRights.Synchronize,
            PipeOptions.Asynchronous, TokenImpersonationLevel.Impersonation, HandleInheritability.None);
        client.Connect(10_000);
        await accept.WaitAsync(TimeSpan.FromSeconds(10));
        await WriteFrameAsync(client, [0x4f, 0x34, 0x36, 0x52]);

        var request = server.ReadAuthenticatedRequest();
        Assert.Equal(new byte[] { 0x4f, 0x34, 0x36, 0x52 }, request.Payload);
        Assert.Equal(serviceProcessIdentity.ServiceInstanceId, request.ClientBinding.ServiceInstanceId);

        byte[] response = [0x4f, 0x34, 0x36, 0x53, 0x01, 0x02];
        server.WriteResponse(response);
        var drain = Task.Run(() => server.FlushResponseToClient(TimeSpan.FromSeconds(5)));

        var header = new byte[sizeof(uint)];
        await client.ReadExactlyAsync(header);
        var length = System.Buffers.Binary.BinaryPrimitives.ReadUInt32LittleEndian(header);
        Assert.Equal((uint)response.Length, length);

        var received = new byte[checked((int)length)];
        await client.ReadExactlyAsync(received);
        Assert.Equal(response, received);
        await drain.WaitAsync(TimeSpan.FromSeconds(5));

        Assert.Throws<InvalidOperationException>(() => server.WriteResponse(response));
        server.DisconnectClient();
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Response_drain_timeout_cancels_the_native_flush_before_disconnect()
    {
        if (!OperatingSystem.IsWindows())
            return;

        var serviceProcessIdentity = new O46ServiceProcessIdentity();
        using var server = O46LocalNamedPipeServer.Create(
            serviceProcessIdentity,
            WindowsIdentity.GetCurrent().User?.Value
                ?? throw new InvalidOperationException("The test process has no Windows user SID."));
        var accept = Task.Run(server.WaitForClient);

        using var client = new NamedPipeClientStream(
            ".", O46LocalNamedPipeServer.PipeName,
            PipeAccessRights.ReadData | PipeAccessRights.WriteData |
            PipeAccessRights.ReadAttributes | PipeAccessRights.Synchronize,
            PipeOptions.Asynchronous, TokenImpersonationLevel.Impersonation, HandleInheritability.None);
        client.Connect(10_000);
        await accept.WaitAsync(TimeSpan.FromSeconds(10));
        await WriteFrameAsync(client, [0x4f, 0x34, 0x36, 0x54]);

        var request = server.ReadAuthenticatedRequest();
        Assert.Equal(new byte[] { 0x4f, 0x34, 0x36, 0x54 }, request.Payload);
        server.WriteResponse([0x4f, 0x34, 0x36, 0x55]);

        Assert.Throws<O46PipeResponseDrainTimeoutException>(
            () => server.FlushResponseToClient(TimeSpan.FromMilliseconds(250)));

        // The cancelled flush is settled before DisconnectNamedPipe is called;
        // the connection may now be safely discarded without a stuck native thread.
        server.DisconnectClient();
    }

    [Theory]
    [InlineData(0u)]
    [InlineData((uint)(O46LocalNamedPipeServer.DefaultMaximumPayloadBytes + 1))]
    [Trait("Category", "Integration")]
    public async Task Invalid_frame_lengths_are_rejected_before_client_identity_is_accepted(uint payloadLength)
    {
        if (!OperatingSystem.IsWindows())
        {
            return;
        }

        var serviceProcessIdentity = new O46ServiceProcessIdentity();
        using var server = O46LocalNamedPipeServer.Create(serviceProcessIdentity, WindowsIdentity.GetCurrent().User?.Value
                ?? throw new InvalidOperationException("The test process has no Windows user SID."));
        var accept = Task.Run(server.WaitForClient);

        using var client = new NamedPipeClientStream(
            ".", O46LocalNamedPipeServer.PipeName,
            PipeAccessRights.ReadData | PipeAccessRights.WriteData |
            PipeAccessRights.ReadAttributes | PipeAccessRights.Synchronize,
            PipeOptions.Asynchronous, TokenImpersonationLevel.Impersonation, HandleInheritability.None);
        client.Connect(10_000);
        await accept.WaitAsync(TimeSpan.FromSeconds(10));

        var header = new byte[sizeof(uint)];
        System.Buffers.Binary.BinaryPrimitives.WriteUInt32LittleEndian(header, payloadLength);
        await client.WriteAsync(header);
        await client.FlushAsync();

        Assert.Throws<InvalidDataException>(() => server.ReadAuthenticatedRequest());
        Assert.Throws<InvalidOperationException>(() => server.WriteResponse([0x4f, 0x34, 0x36]));
        server.DisconnectClient();
    }



    [Fact]
    [Trait("Category", "Integration")]
    public async Task Separate_setup_continuation_pipe_captures_fresh_identity_and_returns_one_use_context()
    {
        if (!OperatingSystem.IsWindows())
            return;

        var serviceProcessIdentity = new O46ServiceProcessIdentity();
        var operatorSid = WindowsIdentity.GetCurrent().User?.Value
            ?? throw new InvalidOperationException("The integration test has no Windows user SID.");
        using var endpoint = InitialSetupLocalContinuationPipeEndpoint.Create(
            serviceProcessIdentity, operatorSid);

        Assert.NotEqual(O46LocalNamedPipeServer.PipeName, InitialSetupLocalContinuationPipeEndpoint.PipeName);
        var accept = Task.Run(() => endpoint.WaitForClient());

        using var client = new NamedPipeClientStream(
            ".", InitialSetupLocalContinuationPipeEndpoint.PipeName,
            PipeAccessRights.ReadData | PipeAccessRights.WriteData |
            PipeAccessRights.ReadAttributes | PipeAccessRights.Synchronize,
            PipeOptions.Asynchronous, TokenImpersonationLevel.Impersonation, HandleInheritability.None);
        client.Connect(10_000);
        await accept.WaitAsync(TimeSpan.FromSeconds(10));

        var handshake = Encoding.ASCII.GetBytes("MDGSM-SETUP-CONTINUATION-V1");
        await WriteFrameAsync(client, handshake);
        CryptographicOperations.ZeroMemory(handshake);

        var authenticate = Task.Run(endpoint.AuthenticateOneClientAndDisconnect);
        var responseHeader = new byte[sizeof(uint)];
        await client.ReadExactlyAsync(responseHeader);
        var responseLength = System.Buffers.Binary.BinaryPrimitives.ReadUInt32LittleEndian(responseHeader);
        var response = new byte[checked((int)responseLength)];
        await client.ReadExactlyAsync(response);
        Assert.Equal(Encoding.ASCII.GetBytes("SETUP-CONTINUATION-ATTESTED-V1"), response);
        CryptographicOperations.ZeroMemory(response);

        var context = await authenticate.WaitAsync(TimeSpan.FromSeconds(10));
        Assert.Equal(operatorSid, context.Binding.UserSid);
        Assert.NotEqual(0UL, context.Binding.AuthenticationId);
        Assert.Equal((uint)Process.GetCurrentProcess().SessionId, context.Binding.TerminalServicesSessionId);
        Assert.Equal(serviceProcessIdentity.ServiceInstanceId, context.Binding.ServiceInstanceId);
        Assert.True(context.TryConsume());
        Assert.False(context.TryConsume());
    }

    private const uint OpenExisting = 3;

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true, EntryPoint = "CreateFileW")]
    private static extern SafeFileHandle CreateFile(
        string fileName,
        uint desiredAccess,
        uint shareMode,
        IntPtr securityAttributes,
        uint creationDisposition,
        uint flagsAndAttributes,
        IntPtr templateFile);

    private static async Task WriteFrameAsync(Stream client, byte[] payload)
    {
        var header = new byte[sizeof(uint)];
        System.Buffers.Binary.BinaryPrimitives.WriteUInt32LittleEndian(header, (uint)payload.Length);
        await client.WriteAsync(header);
        await client.WriteAsync(payload);
        await client.FlushAsync();
    }
}
