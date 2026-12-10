using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;

namespace MDGsm.Api;

/// <summary>
/// Records the immutable first-owner database receipt into the installer-owned
/// Central Setup lifecycle file. It never creates or resets Setup state and
/// never advances the lifecycle beyond OwnerBound.
/// </summary>
public sealed class O46FileOwnerBootstrapSetupReceiptWriter : IO46OwnerBootstrapSetupReceiptWriter
{
    private static readonly SemaphoreSlim WriteGate = new(1, 1);
    private static readonly Regex UuidV7Pattern = new(
        "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$",
        RegexOptions.CultureInvariant | RegexOptions.Compiled);

    private readonly string _setupStatePath;
    private readonly Guid _installationId;

    public O46FileOwnerBootstrapSetupReceiptWriter(string setupStatePath, Guid installationId)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(setupStatePath);
        if (installationId == Guid.Empty)
            throw new ArgumentException("A valid installer-bound InstallationId is required.", nameof(installationId));

        _setupStatePath = Path.GetFullPath(setupStatePath);
        _installationId = installationId;
    }

    public async Task<bool> IsOwnerBoundReceiptCommittedAsync(
        Guid accountId,
        Guid receiptId,
        CancellationToken cancellationToken = default)
    {
        if (accountId == Guid.Empty || receiptId == Guid.Empty)
            throw new ArgumentException("The exact Owner AccountId and ReceiptId are required.");

        if (!File.Exists(_setupStatePath))
            return false;

        var bytes = await File.ReadAllBytesAsync(_setupStatePath, cancellationToken).ConfigureAwait(false);
        try
        {
            using var document = JsonDocument.Parse(
                bytes,
                new JsonDocumentOptions { MaxDepth = 8, AllowTrailingCommas = false, CommentHandling = JsonCommentHandling.Disallow });
            EnsureUniqueProperties(document.RootElement);
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object ||
                ReadInt32(root, "SchemaVersion") != 1 ||
                ParseUuidV7(ReadString(root, "InstallationId"), "InstallationId") != _installationId ||
                ParseUuidV7(ReadString(root, "SetupOperationId"), "SetupOperationId") != receiptId ||
                ReadString(root, "Status") is not ("NotStarted" or "OwnerBound" or "OrganizationCreated" or "InitialFiscalPeriodCreated" or "Completed"))
                throw new InvalidDataException("The Central Setup state is not bound to the exact O-46 installation receipt.");

            if (!root.TryGetProperty("Receipts", out var receipts) ||
                receipts.ValueKind != JsonValueKind.Object)
                throw new InvalidDataException("The Central Setup receipt collection is missing or malformed.");

            if (!receipts.TryGetProperty("OwnerBound", out var owner))
            {
                if (ReadString(root, "Status") == "NotStarted" && !receipts.EnumerateObject().Any())
                    return false;
                throw new InvalidDataException("The Central Setup lifecycle status requires an OwnerBound receipt that is missing.");
            }

            if (owner.ValueKind != JsonValueKind.Object)
                throw new InvalidDataException("The Central Setup OwnerBound receipt is malformed.");
            if (ReadString(root, "Status") == "NotStarted")
                throw new InvalidDataException("The Central Setup state cannot remain NotStarted after an OwnerBound receipt exists.");

            return ReadString(owner, "Status") == "Committed" &&
                ParseUuidV7(ReadString(owner, "InstallationId"), "OwnerBound.InstallationId") == _installationId &&
                ParseUuidV7(ReadString(owner, "SetupOperationId"), "OwnerBound.SetupOperationId") == receiptId &&
                ParseUuidV7(ReadString(owner, "ReceiptId"), "OwnerBound.ReceiptId") == receiptId &&
                Guid.TryParseExact(ReadString(owner, "AccountId"), "D", out var storedAccountId) &&
                storedAccountId == accountId;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(bytes);
        }
    }

    public async Task RecordOwnerBoundAsync(
        Guid accountId,
        Guid receiptId,
        CancellationToken cancellationToken = default)
    {
        if (accountId == Guid.Empty)
            throw new ArgumentException("The committed Owner AccountId is required.", nameof(accountId));
        if (receiptId == Guid.Empty)
            throw new ArgumentException("The committed Owner ReceiptId is required.", nameof(receiptId));

        await WriteGate.WaitAsync(cancellationToken).ConfigureAwait(false);
        string? temporaryPath = null;
        try
        {
            cancellationToken.ThrowIfCancellationRequested();
            if (!File.Exists(_setupStatePath))
                throw new FileNotFoundException(
                    "The installer-owned Central Setup lifecycle state is missing; the Owner claim cannot be reported as completed.",
                    _setupStatePath);

            var originalBytes = await File.ReadAllBytesAsync(_setupStatePath, cancellationToken).ConfigureAwait(false);
            try
            {
                using var document = JsonDocument.Parse(
                    originalBytes,
                    new JsonDocumentOptions { MaxDepth = 8, AllowTrailingCommas = false, CommentHandling = JsonCommentHandling.Disallow });
                EnsureUniqueProperties(document.RootElement);
                var state = JsonNode.Parse(originalBytes) as JsonObject
                    ?? throw new InvalidDataException("The Central Setup lifecycle state is not a JSON object.");

                var schemaVersion = ReadInt32(state, "SchemaVersion");
                var setupInstallationId = ParseUuidV7(ReadString(state, "InstallationId"), "InstallationId");
                var setupOperationId = ParseUuidV7(ReadString(state, "SetupOperationId"), "SetupOperationId");
                var status = ReadString(state, "Status");

                if (schemaVersion != 1 || setupInstallationId != _installationId)
                    throw new InvalidDataException("The Central Setup lifecycle state is not bound to this installation or supported schema.");
                if (receiptId != setupOperationId)
                    throw new InvalidDataException("The PostgreSQL Owner receipt must equal the installer-owned SetupOperationId.");

                if (state["Receipts"] is not JsonObject receipts)
                    throw new InvalidDataException("The Central Setup receipt collection is missing or malformed.");

                if (receipts["OwnerBound"] is JsonObject existingOwner)
                {
                    ValidateOwnerReceipt(existingOwner, setupInstallationId, setupOperationId, accountId, receiptId);
                    if (status is not ("OwnerBound" or "OrganizationCreated" or "InitialFiscalPeriodCreated" or "Completed"))
                        throw new InvalidDataException("The Central Setup lifecycle state conflicts with its existing OwnerBound receipt.");
                    return;
                }

                if (status != "NotStarted" || receipts.Count != 0)
                    throw new InvalidDataException("The Central Setup lifecycle cannot advance to OwnerBound from its current or partially populated state.");

                var now = DateTimeOffset.UtcNow.ToString("O", CultureInfo.InvariantCulture);
                receipts["OwnerBound"] = new JsonObject
                {
                    ["Status"] = "Committed",
                    ["InstallationId"] = setupInstallationId.ToString("D"),
                    ["SetupOperationId"] = setupOperationId.ToString("D"),
                    ["ReceiptId"] = receiptId.ToString("D"),
                    ["AccountId"] = accountId.ToString("D"),
                    ["CreatedAtUtc"] = now
                };
                state["Status"] = "OwnerBound";
                state["UpdatedAtUtc"] = now;

                var serialized = Encoding.UTF8.GetBytes(state.ToJsonString(new JsonSerializerOptions
                {
                    WriteIndented = true
                }));
                try
                {
                    temporaryPath = _setupStatePath + "." + Guid.NewGuid().ToString("N") + ".tmp";
                    await using (var stream = new FileStream(
                        temporaryPath,
                        FileMode.CreateNew,
                        FileAccess.Write,
                        FileShare.None,
                        4096,
                        FileOptions.WriteThrough | FileOptions.Asynchronous))
                    {
                        await stream.WriteAsync(serialized, cancellationToken).ConfigureAwait(false);
                        await stream.FlushAsync(cancellationToken).ConfigureAwait(false);
                        stream.Flush(flushToDisk: true);
                    }

                    // ReplaceFile preserves the target's existing security descriptor
                    // and owner while replacing only its JSON contents. The temp file
                    // is created beside the target so the operation remains same-volume.
                    File.Replace(temporaryPath, _setupStatePath, null, ignoreMetadataErrors: true);
                    temporaryPath = null;
                }
                finally
                {
                    CryptographicOperations.ZeroMemory(serialized);
                }
            }
            finally
            {
                CryptographicOperations.ZeroMemory(originalBytes);
            }
        }
        finally
        {
            if (temporaryPath is not null)
            {
                try { File.Delete(temporaryPath); } catch { }
            }
            WriteGate.Release();
        }
    }

    private static void ValidateOwnerReceipt(
        JsonObject receipt,
        Guid installationId,
        Guid setupOperationId,
        Guid accountId,
        Guid receiptId)
    {
        if (ReadString(receipt, "Status") != "Committed" ||
            ReadString(receipt, "InstallationId") != installationId.ToString("D") ||
            ReadString(receipt, "SetupOperationId") != setupOperationId.ToString("D") ||
            ReadString(receipt, "AccountId") != accountId.ToString("D") ||
            ReadString(receipt, "ReceiptId") != receiptId.ToString("D") ||
            receiptId != setupOperationId)
        {
            throw new InvalidDataException("The Central Setup OwnerBound receipt conflicts with the committed O-46 Claim result.");
        }
    }

    private static Guid ParseUuidV7(string value, string name)
    {
        if (!UuidV7Pattern.IsMatch(value) ||
            !Guid.TryParseExact(value, "D", out var parsed) ||
            parsed == Guid.Empty)
            throw new InvalidDataException("The Central Setup " + name + " is not a valid RFC 9562 UUIDv7.");
        return parsed;
    }

    private static string ReadString(JsonElement value, string name)
    {
        if (value.ValueKind != JsonValueKind.Object ||
            !value.TryGetProperty(name, out var property) ||
            property.ValueKind != JsonValueKind.String ||
            string.IsNullOrWhiteSpace(property.GetString()))
            throw new InvalidDataException("The Central Setup lifecycle property '" + name + "' is missing or invalid.");
        return property.GetString()!;
    }

    private static int ReadInt32(JsonElement value, string name)
    {
        if (value.ValueKind != JsonValueKind.Object ||
            !value.TryGetProperty(name, out var property) ||
            property.ValueKind != JsonValueKind.Number ||
            !property.TryGetInt32(out var number))
            throw new InvalidDataException("The Central Setup lifecycle property '" + name + "' is missing or invalid.");
        return number;
    }

    private static string ReadString(JsonObject value, string name)
    {
        if (value[name] is not JsonValue jsonValue ||
            !jsonValue.TryGetValue<string>(out var text) ||
            string.IsNullOrWhiteSpace(text))
            throw new InvalidDataException("The Central Setup lifecycle property '" + name + "' is missing or invalid.");
        return text;
    }

    private static int ReadInt32(JsonObject value, string name)
    {
        if (value[name] is not JsonValue jsonValue ||
            !jsonValue.TryGetValue<int>(out var number))
            throw new InvalidDataException("The Central Setup lifecycle property '" + name + "' is missing or invalid.");
        return number;
    }

    private static void EnsureUniqueProperties(JsonElement element)
    {
        if (element.ValueKind == JsonValueKind.Object)
        {
            var names = new HashSet<string>(StringComparer.Ordinal);
            foreach (var property in element.EnumerateObject())
            {
                if (!names.Add(property.Name))
                    throw new InvalidDataException("The Central Setup lifecycle state contains a duplicate JSON property.");
                EnsureUniqueProperties(property.Value);
            }
        }
        else if (element.ValueKind == JsonValueKind.Array)
        {
            foreach (var item in element.EnumerateArray())
                EnsureUniqueProperties(item);
        }
    }
}
