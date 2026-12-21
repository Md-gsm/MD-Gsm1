using System.Data.Common;
using System.Runtime.Versioning;
using System.Security.Cryptography;
using MDGsm.IdentityAccess.Domain;
using System.Text.Json;
using System.Text.Json.Serialization;
using MDGsm.Application.Setup;

namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

/// <summary>
/// Strict version-1 JSON message dispatcher for the local O-46 Pipe.
/// It accepts only the fixed issue, claim and explicit-recover operations, using the Windows token-derived binding,
/// and never writes request fields or secrets to logs.
/// </summary>
public sealed class O46OwnerBootstrapPipeDispatcher(
    IO46OwnerBootstrapApplication application,
    IO46OwnerBootstrapSetupReceiptWriter? setupReceiptWriter = null,
    IInitialSetupInputSnapshotStore? inputSnapshotStore = null)
{
    public const int ProtocolVersion = 1;

    private static readonly JsonSerializerOptions ResponseOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
        MaxDepth = 4
    };

    private readonly IO46OwnerBootstrapApplication _application =
        application ?? throw new ArgumentNullException(nameof(application));
    private readonly IO46OwnerBootstrapSetupReceiptWriter? _setupReceiptWriter =
        setupReceiptWriter;
    private readonly IInitialSetupInputSnapshotStore? _inputSnapshotStore =
        inputSnapshotStore;

    public async Task<byte[]> DispatchAsync(
        byte[] requestPayload,
        WindowsLogonSessionBinding clientBinding,
        CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(requestPayload);
        try
        {
            clientBinding.Validate();
            using var document = JsonDocument.Parse(
                requestPayload,
                new JsonDocumentOptions
                {
                    MaxDepth = 4,
                    AllowTrailingCommas = false,
                    CommentHandling = JsonCommentHandling.Disallow
                });

            var properties = ReadUniqueObjectProperties(document.RootElement);
            var operation = ReadRequiredString(properties, "operation", 16);
            var version = ReadRequiredInt32(properties, "protocolVersion");
            if (version != ProtocolVersion)
                return SerializeReply(new O46OwnerBootstrapPipeReply(
                    ProtocolVersion, "invalid-protocol"));

            return operation switch
            {
                "prepare" => await DispatchPrepareAsync(properties, clientBinding, cancellationToken),
                "issue" => await DispatchIssueAsync(properties, clientBinding, cancellationToken),
                "claim" => await DispatchClaimAsync(properties, clientBinding, cancellationToken),
                "recover" => await DispatchRecoverAsync(properties, clientBinding, cancellationToken),
                "status" => await DispatchStatusAsync(properties, clientBinding, cancellationToken),
                _ => SerializeReply(new O46OwnerBootstrapPipeReply(
                    ProtocolVersion, "unsupported-operation"))
            };
        }
        catch (O46BootstrapRecoveryNotAvailableException)
        {
            return SerializeReply(new O46OwnerBootstrapPipeReply(
                ProtocolVersion, "recovery-not-available"));
        }
        catch (O46BootstrapRecoveryActionRequiredException)
        {
            return SerializeReply(new O46OwnerBootstrapPipeReply(
                ProtocolVersion, "recovery-required"));
        }
        catch (O46BootstrapSuspendedAfterServiceRestartException)
        {
            return SerializeReply(new O46OwnerBootstrapPipeReply(
                ProtocolVersion, "suspended-after-service-restart"));
        }
        catch (O46CommitOutcomeUnknownException)
        {
            return SerializeReply(new O46OwnerBootstrapPipeReply(
                ProtocolVersion, "outcome-unknown"));
        }
        catch (UnauthorizedAccessException)
        {
            return SerializeReply(new O46OwnerBootstrapPipeReply(
                ProtocolVersion, "denied"));
        }
        catch (Exception exception) when (exception is JsonException or FormatException or ArgumentException)
        {
            return SerializeReply(new O46OwnerBootstrapPipeReply(
                ProtocolVersion, "invalid-request"));
        }
        catch (Exception exception) when (
            exception is DbException or TimeoutException)
        {
            return SerializeReply(new O46OwnerBootstrapPipeReply(
                ProtocolVersion, "unavailable"));
        }
        catch (Exception exception) when (
            exception is InvalidDataException or IOException or InvalidOperationException or CryptographicException)
        {
            return SerializeReply(new O46OwnerBootstrapPipeReply(
                ProtocolVersion, "unavailable"));
        }
        finally
        {
            CryptographicOperations.ZeroMemory(requestPayload);
        }
    }

    private async Task<byte[]> DispatchPrepareAsync(
        IReadOnlyDictionary<string, JsonElement> properties,
        WindowsLogonSessionBinding binding,
        CancellationToken cancellationToken)
    {
        RequireExactProperties(properties,
            "protocolVersion", "operation", "shopDisplayName", "jalaliFiscalYear");
        var store = _inputSnapshotStore
            ?? throw new InvalidOperationException("The Platform first-run input snapshot store is not registered.");
        var shopDisplayName = ReadRequiredString(properties, "shopDisplayName", 200).Trim();
        var jalaliFiscalYear = ReadRequiredInt32(properties, "jalaliFiscalYear");
        var existing = await store.ReadAsync(cancellationToken).ConfigureAwait(false);
        // The lifecycle gate is authoritative once an Owner receipt exists. The
        // O-46 Journal alone may report NoRecoveryRequired after a successful
        // claim; that must not reopen the Platform-owned Shop/FiscalYear inputs.
        var setupGate = await ReadSetupGateStatusAsync(cancellationToken).ConfigureAwait(false);
        var recoveryStatus = await _application.InspectRecoveryStatusAsync(
            binding, cancellationToken).ConfigureAwait(false);

        if (setupGate != O46OwnerBootstrapSetupGateStatus.OwnerBootstrapAllowed ||
            recoveryStatus != O46OwnerBootstrapRecoveryStatus.NoRecoveryRequired)
        {
            if (existing is null ||
                !StringComparer.Ordinal.Equals(existing.ShopDisplayName, shopDisplayName) ||
                existing.JalaliFiscalYear != jalaliFiscalYear)
                throw new InvalidOperationException(
                    "First-run inputs are immutable once Owner binding, recovery or a later setup transition has started.");
            return SerializeReply(new O46OwnerBootstrapPipeReply(
                ProtocolVersion,
                "prepared",
                SetupOperationId: existing.SetupOperationId));
        }

        var snapshot = await store.SaveAsync(
            shopDisplayName,
            jalaliFiscalYear,
            cancellationToken).ConfigureAwait(false);

        return SerializeReply(new O46OwnerBootstrapPipeReply(
            ProtocolVersion,
            "prepared",
            SetupOperationId: snapshot.SetupOperationId));
    }

    private async Task<byte[]> DispatchIssueAsync(
        IReadOnlyDictionary<string, JsonElement> properties,
        WindowsLogonSessionBinding binding,
        CancellationToken cancellationToken)
    {
        RequireExactProperties(properties,
            "protocolVersion", "operation", "username", "password", "displayName", "phoneNumber");
        await EnsureOwnerBootstrapAllowedAsync(cancellationToken);
        var inputSnapshot = await EnsureFirstRunInputsPreparedAsync(cancellationToken);

        var input = new O46InitialProductOwnerInput(
            ReadRequiredString(properties, "username", 256),
            ReadRequiredString(properties, "password", 128),
            ReadRequiredString(properties, "displayName", 200),
            ReadRequiredString(properties, "phoneNumber", IranianMobileNumberPolicy.MaximumInputLength));

        var start = await _application.ResumeInitialOwnerAsync(
            input, binding, cancellationToken);

        if (start.Claim is not null)
            throw new InvalidDataException("The ordinary O-46 Issue operation cannot perform cold recovery or finalize an Owner receipt.");

        using var issued = start.Challenge
            ?? throw new InvalidDataException("The O-46 start operation returned neither a challenge nor a committed claim.");
        if (issued.SetupOperationId != inputSnapshot.SetupOperationId)
            throw new InvalidDataException("The O-46 challenge and durable first-run inputs belong to different SetupOperationIds.");

        var rawChallenge = issued.RawChallenge.ToArray();
        try
        {
            return SerializeReply(new O46OwnerBootstrapPipeReply(
                ProtocolVersion,
                "challenge-issued",
                issued.SetupOperationId,
                issued.ChallengeId,
                issued.ExpiresAtUtc,
                rawChallenge));
        }
        finally
        {
            CryptographicOperations.ZeroMemory(rawChallenge);
        }
    }

    private async Task<byte[]> DispatchStatusAsync(
        IReadOnlyDictionary<string, JsonElement> properties,
        WindowsLogonSessionBinding binding,
        CancellationToken cancellationToken)
    {
        RequireExactProperties(properties, "protocolVersion", "operation");
        if (_setupReceiptWriter is not null)
        {
            var setupGate = await ReadSetupGateStatusAsync(cancellationToken);
            if (setupGate == O46OwnerBootstrapSetupGateStatus.RecoveryRequired)
                return SerializeReply(new O46OwnerBootstrapPipeReply(
                    ProtocolVersion, "recovery-required"));
        }
        var status = await _application.InspectRecoveryStatusAsync(binding, cancellationToken);
        var wireStatus = status switch
        {
            O46OwnerBootstrapRecoveryStatus.NoRecoveryRequired => "no-recovery-required",
            O46OwnerBootstrapRecoveryStatus.RecoveryRequired => "recovery-required",
            O46OwnerBootstrapRecoveryStatus.RecoveryNotAvailable => "recovery-not-available",
            _ => throw new InvalidDataException("The O-46 recovery status is unsupported.")
        };
        return SerializeReply(new O46OwnerBootstrapPipeReply(ProtocolVersion, wireStatus));
    }

    private async Task<byte[]> DispatchRecoverAsync(
        IReadOnlyDictionary<string, JsonElement> properties,
        WindowsLogonSessionBinding binding,
        CancellationToken cancellationToken)
    {
        RequireExactProperties(properties, "protocolVersion", "operation");
        // Recovery can finalize an already-committed Owner claim. The exact
        // non-secret Shop/FiscalYear snapshot must therefore be present and
        // bound before invoking the O-46 recovery command, not checked after
        // the database/Journal transition has already been reconciled.
        var inputSnapshot = await EnsureFirstRunInputsPreparedAsync(cancellationToken);

        var setupGate = _setupReceiptWriter is null
            ? (O46OwnerBootstrapSetupGateStatus?)null
            : await ReadSetupGateStatusAsync(cancellationToken);
        var recovery = await _application.RecoverInitialOwnerAsync(binding, cancellationToken);
        if (recovery.Claim is not null)
        {
            if (recovery.Challenge is not null ||
                recovery.Claim.Outcome != "COMMITTED_MATCH" ||
                recovery.Claim.AccountId == Guid.Empty ||
                recovery.Claim.ReceiptId is null ||
                recovery.Claim.ReceiptId == Guid.Empty ||
                recovery.Claim.ReceiptId != inputSnapshot.SetupOperationId ||
                !IsSha256Fingerprint(recovery.Claim.PayloadFingerprint))
                throw new InvalidDataException("The O-46 explicit recovery result is inconsistent or belongs to another staged SetupOperationId.");

            await RecordOwnerBoundAsync(
                recovery.Claim.AccountId,
                recovery.Claim.ReceiptId.Value,
                recovery.Claim.PayloadFingerprint!,
                cancellationToken);
            return SerializeReply(new O46OwnerBootstrapPipeReply(
                ProtocolVersion,
                "claimed",
                AccountId: recovery.Claim.AccountId,
                ReceiptId: recovery.Claim.ReceiptId));
        }

        if (recovery.Challenge is not null)
        {
            using var issued = recovery.Challenge;
            if (issued.SetupOperationId != inputSnapshot.SetupOperationId)
                throw new InvalidDataException("The recovered O-46 challenge belongs to another staged SetupOperationId.");
            var rawChallenge = issued.RawChallenge.ToArray();
            try
            {
                return SerializeReply(new O46OwnerBootstrapPipeReply(
                    ProtocolVersion,
                    "challenge-issued",
                    issued.SetupOperationId,
                    issued.ChallengeId,
                    issued.ExpiresAtUtc,
                    rawChallenge));
            }
            finally
            {
                CryptographicOperations.ZeroMemory(rawChallenge);
            }
        }

        return SerializeReply(new O46OwnerBootstrapPipeReply(
            ProtocolVersion,
            setupGate == O46OwnerBootstrapSetupGateStatus.RecoveryRequired
                ? "recovery-not-available"
                : "no-recovery-required"));
    }

    private async Task<byte[]> DispatchClaimAsync(
        IReadOnlyDictionary<string, JsonElement> properties,
        WindowsLogonSessionBinding binding,
        CancellationToken cancellationToken)
    {
        RequireExactProperties(properties,
            "protocolVersion", "operation", "challengeId", "challenge");

        var challengeIdText = ReadRequiredString(properties, "challengeId", 36);
        if (!Guid.TryParseExact(challengeIdText, "D", out var challengeId) ||
            challengeId == Guid.Empty)
        {
            throw new FormatException("The O-46 ChallengeId is not a canonical GUID.");
        }

        if (!properties.TryGetValue("challenge", out var challengeElement) ||
            challengeElement.ValueKind != JsonValueKind.String)
        {
            throw new JsonException("The O-46 Pipe challenge property must be a Base64 string.");
        }

        var rawChallenge = challengeElement.GetBytesFromBase64();
        try
        {
            if (rawChallenge.Length != 32)
                throw new FormatException("The O-46 challenge must decode to exactly 32 bytes.");

            // Validate request shape before reading the durable gate so malformed
            // input remains invalid-request; no application command is dispatched
            // until the exact Central Setup state permits ordinary Owner mutation.
            await EnsureOwnerBootstrapAllowedAsync(cancellationToken);
            var inputSnapshot = await EnsureFirstRunInputsPreparedAsync(cancellationToken);

            var result = await _application.ClaimInitialOwnerAsync(
                challengeId, rawChallenge, binding, cancellationToken);
            var status = result.Outcome switch
            {
                "CLAIMED_NOW" or "COMMITTED_MATCH" => "claimed",
                _ => throw new InvalidDataException("The O-46 Claim routine returned an unsupported success outcome.")
            };
            if (result.AccountId == Guid.Empty || result.ReceiptId is null || result.ReceiptId == Guid.Empty ||
                result.ReceiptId != inputSnapshot.SetupOperationId ||
                !IsSha256Fingerprint(result.PayloadFingerprint))
                throw new InvalidDataException("The O-46 Claim success result has no durable AccountId/ReceiptId/fingerprint for the staged SetupOperationId.");
            await RecordOwnerBoundAsync(
                result.AccountId,
                result.ReceiptId.Value,
                result.PayloadFingerprint!,
                cancellationToken);
            return SerializeReply(new O46OwnerBootstrapPipeReply(
                ProtocolVersion,
                status,
                AccountId: result.AccountId,
                ReceiptId: result.ReceiptId));
        }
        finally
        {
            CryptographicOperations.ZeroMemory(rawChallenge);
        }
    }

    private async Task<InitialSetupInputSnapshot> EnsureFirstRunInputsPreparedAsync(
        CancellationToken cancellationToken)
    {
        var store = _inputSnapshotStore
            ?? throw new InvalidOperationException("The Platform first-run input snapshot store is not registered.");
        return await store.ReadAsync(cancellationToken).ConfigureAwait(false)
            ?? throw new InvalidOperationException(
                "Shop display name and Jalali fiscal year must be durably staged before Owner issue or claim.");
    }

    private async Task EnsureOwnerBootstrapAllowedAsync(CancellationToken cancellationToken)
    {
        var gate = await ReadSetupGateStatusAsync(cancellationToken);
        switch (gate)
        {
            case O46OwnerBootstrapSetupGateStatus.OwnerBootstrapAllowed:
                return;
            case O46OwnerBootstrapSetupGateStatus.RecoveryRequired:
                throw new O46BootstrapRecoveryActionRequiredException();
            case O46OwnerBootstrapSetupGateStatus.OwnerAlreadyBound:
                throw new UnauthorizedAccessException(
                    "The Central Setup lifecycle already contains an Owner receipt; a second Owner bootstrap is prohibited.");
            default:
                throw new InvalidDataException("The Central Setup Owner mutation gate returned an unsupported status.");
        }
    }

    private async Task<O46OwnerBootstrapSetupGateStatus> ReadSetupGateStatusAsync(
        CancellationToken cancellationToken)
    {
        var writer = _setupReceiptWriter
            ?? throw new InvalidOperationException(
                "O-46 Issue/Claim requires the installer-bound Central Setup mutation gate.");
        try
        {
            return await writer.GetSetupGateStatusAsync(cancellationToken).ConfigureAwait(false);
        }
        catch (NotSupportedException exception)
        {
            throw new InvalidOperationException(
                "O-46 Owner mutation was denied because the Central Setup gate is unavailable.", exception);
        }
    }

    private async Task RecordOwnerBoundAsync(
        Guid accountId,
        Guid receiptId,
        string payloadFingerprint,
        CancellationToken cancellationToken)
    {
        var writer = _setupReceiptWriter
            ?? throw new InvalidOperationException(
                "O-46 cannot report a committed Owner claim without the Central Setup receipt writer.");
        if (!IsSha256Fingerprint(payloadFingerprint))
            throw new InvalidDataException("The O-46 committed Claim fingerprint is invalid.");
        await writer.RecordOwnerBoundAsync(
            accountId, receiptId, payloadFingerprint, cancellationToken).ConfigureAwait(false);
    }

    private static bool IsSha256Fingerprint(string? value) =>
        value is { Length: 64 } && value.All(Uri.IsHexDigit);

    private static IReadOnlyDictionary<string, JsonElement> ReadUniqueObjectProperties(
        JsonElement root)
    {
        if (root.ValueKind != JsonValueKind.Object)
            throw new JsonException("The O-46 Pipe request must be a JSON object.");

        var properties = new Dictionary<string, JsonElement>(StringComparer.Ordinal);
        foreach (var property in root.EnumerateObject())
        {
            if (!properties.TryAdd(property.Name, property.Value))
                throw new JsonException("Duplicate O-46 Pipe request property.");
        }

        return properties;
    }

    private static void RequireExactProperties(
        IReadOnlyDictionary<string, JsonElement> properties,
        params string[] expected)
    {
        if (properties.Count != expected.Length ||
            expected.Any(name => !properties.ContainsKey(name)))
        {
            throw new JsonException("The O-46 Pipe request contains missing or unexpected properties.");
        }
    }

    private static string ReadRequiredString(
        IReadOnlyDictionary<string, JsonElement> properties,
        string name,
        int maximumLength)
    {
        if (!properties.TryGetValue(name, out var element) ||
            element.ValueKind != JsonValueKind.String)
        {
            throw new JsonException($"The O-46 Pipe property '{name}' must be a string.");
        }

        var value = element.GetString();
        if (string.IsNullOrWhiteSpace(value) || value.Length > maximumLength)
            throw new JsonException($"The O-46 Pipe property '{name}' is empty or outside its fixed size limit.");

        return value;
    }

    private static int ReadRequiredInt32(
        IReadOnlyDictionary<string, JsonElement> properties,
        string name)
    {
        if (!properties.TryGetValue(name, out var element) ||
            element.ValueKind != JsonValueKind.Number ||
            !element.TryGetInt32(out var value))
        {
            throw new JsonException($"The O-46 Pipe property '{name}' must be a 32-bit integer.");
        }

        return value;
    }

    /// <summary>
    /// Identifies only a complete successful initial-owner Claim response.
    /// The Host uses this to close the one-time local endpoint after the reply
    /// has been delivered; Issue and every failure/unknown response keep it open.
    /// </summary>
    public static bool IsTerminalOwnerJournalPhase(O46BootstrapJournalPhase phase) =>
        phase == O46BootstrapJournalPhase.Claimed;

    public static bool IsSuccessfulOwnerClaimReply(byte[] responsePayload)
    {
        try
        {
            using var document = JsonDocument.Parse(responsePayload);
            var root = document.RootElement;
            return root.ValueKind == JsonValueKind.Object &&
                root.TryGetProperty("protocolVersion", out var version) &&
                version.TryGetInt32(out var protocolVersion) &&
                protocolVersion == ProtocolVersion &&
                root.TryGetProperty("status", out var status) &&
                status.ValueKind == JsonValueKind.String &&
                string.Equals(status.GetString(), "claimed", StringComparison.Ordinal) &&
                root.TryGetProperty("accountId", out var account) &&
                account.TryGetGuid(out var accountId) &&
                accountId != Guid.Empty &&
                root.TryGetProperty("receiptId", out var receipt) &&
                receipt.TryGetGuid(out var receiptId) &&
                receiptId != Guid.Empty;
        }
        catch (JsonException)
        {
            return false;
        }
    }

    private static byte[] SerializeReply(O46OwnerBootstrapPipeReply reply) =>
        JsonSerializer.SerializeToUtf8Bytes(reply, ResponseOptions);
}

/// <summary>
/// Bounded one-request/one-response worker for a connected local Pipe.
/// It is not registered with the Host until O-46 database and hardware gates pass.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class O46OwnerBootstrapPipeWorker(
    O46LocalNamedPipeServer server,
    O46OwnerBootstrapPipeDispatcher dispatcher)
{
    private readonly O46LocalNamedPipeServer _server =
        server ?? throw new ArgumentNullException(nameof(server));
    private readonly O46OwnerBootstrapPipeDispatcher _dispatcher =
        dispatcher ?? throw new ArgumentNullException(nameof(dispatcher));

    /// <returns>True only after a successful immutable Owner claim response was delivered.</returns>
    public async Task<bool> ProcessOneClientAsync(CancellationToken cancellationToken = default)
    {
        cancellationToken.ThrowIfCancellationRequested();
        _server.WaitForClient();
        try
        {
            cancellationToken.ThrowIfCancellationRequested();
            var request = _server.ReadAuthenticatedRequest();
            var response = await _dispatcher.DispatchAsync(
                request.Payload, request.ClientBinding, cancellationToken);
            try
            {
                var ownerClaimCompleted =
                    O46OwnerBootstrapPipeDispatcher.IsSuccessfulOwnerClaimReply(response);
                _server.WriteResponse(response);
                _server.FlushResponseToClient(TimeSpan.FromSeconds(10));
                return ownerClaimCompleted;
            }
            finally
            {
                CryptographicOperations.ZeroMemory(response);
            }
        }
        finally
        {
            _server.DisconnectClient();
        }
    }
}

public sealed record O46OwnerBootstrapPipeReply(
    int ProtocolVersion,
    string Status,
    Guid? SetupOperationId = null,
    Guid? ChallengeId = null,
    DateTime? ExpiresAtUtc = null,
    byte[]? Challenge = null,
    Guid? AccountId = null,
    Guid? ReceiptId = null);
