using System.Buffers.Binary;
using System.IO;
using System.IO.Pipes;
using System.Security.Principal;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;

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
        string email,
        CancellationToken cancellationToken)
    {
        var request = JsonSerializer.SerializeToUtf8Bytes(new
        {
            protocolVersion = ProtocolVersion,
            operation = "issue",
            username,
            password,
            displayName,
            email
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

        await using var pipe = new NamedPipeClientStream(
            ".",
            PipeName,
            PipeDirection.InOut,
            PipeOptions.Asynchronous,
            TokenImpersonationLevel.Impersonation);

        await pipe.ConnectAsync(timeout.Token).ConfigureAwait(false);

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
