using System.Buffers.Binary;
using System.IO;
using System.IO.Pipes;
using System.Security.Principal;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace MDGsm.Desktop;

/// <summary>
/// Desktop client for the separate local Setup continuation pipe. It sends
/// only a fixed handshake; the API service captures Windows identity and
/// performs the actual Organization/Accounting work before replying.
/// </summary>
internal sealed class InitialSetupLocalContinuationPipeClient
{
    private const string PipeName = "MDGsm.Setup.Continuation.v1";
    private const int ProtocolVersion = 1;
    private const int MaximumResponseBytes = 8 * 1024;
    private static readonly byte[] Handshake =
        Encoding.ASCII.GetBytes("MDGSM-SETUP-CONTINUATION-V1");
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        PropertyNameCaseInsensitive = false,
        MaxDepth = 4,
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow
    };

    public async Task<InitialSetupContinuationReply> ContinueAsync(CancellationToken cancellationToken)
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("ادامه راه‌اندازی فقط روی میزبان Windows مجاز است.");

        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeout.CancelAfter(TimeSpan.FromMinutes(10));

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
        O46NamedPipeServerIdentityVerifier.Verify(pipe.SafePipeHandle);

        var header = new byte[sizeof(uint)];
        BinaryPrimitives.WriteUInt32LittleEndian(header, checked((uint)Handshake.Length));
        await pipe.WriteAsync(header, timeout.Token).ConfigureAwait(false);
        await pipe.WriteAsync(Handshake, timeout.Token).ConfigureAwait(false);
        await pipe.FlushAsync(timeout.Token).ConfigureAwait(false);

        await pipe.ReadExactlyAsync(header, timeout.Token).ConfigureAwait(false);
        var responseLength = BinaryPrimitives.ReadUInt32LittleEndian(header);
        if (responseLength is 0 or > MaximumResponseBytes)
            throw new InvalidDataException("پاسخ ادامه راه‌اندازی معتبر نیست.");

        var response = new byte[checked((int)responseLength)];
        try
        {
            await pipe.ReadExactlyAsync(response, timeout.Token).ConfigureAwait(false);
            var reply = JsonSerializer.Deserialize<InitialSetupContinuationReply>(response, JsonOptions)
                ?? throw new InvalidDataException("پاسخ ادامه راه‌اندازی خالی است.");
            if (reply.ProtocolVersion != ProtocolVersion ||
                string.IsNullOrWhiteSpace(reply.Status) ||
                string.IsNullOrWhiteSpace(reply.Stage) ||
                reply.Version < 0)
            {
                throw new InvalidDataException("نسخه یا وضعیت پاسخ ادامه راه‌اندازی معتبر نیست.");
            }

            return reply;
        }
        finally
        {
            System.Security.Cryptography.CryptographicOperations.ZeroMemory(response);
            System.Security.Cryptography.CryptographicOperations.ZeroMemory(header);
        }
    }
}

internal sealed record InitialSetupContinuationReply(
    int ProtocolVersion,
    string Status,
    string Stage,
    long Version,
    string? ReasonCode);
