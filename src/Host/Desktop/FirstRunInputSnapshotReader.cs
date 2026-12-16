using System;
using System.Globalization;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace MDGsm.Desktop;

internal sealed record FirstRunInputSnapshotReadResult(
    bool IsPresent,
    bool IsValid,
    string? ShopDisplayName,
    int? JalaliFiscalYear)
{
    public static FirstRunInputSnapshotReadResult Missing { get; } =
        new(false, true, null, null);

    public static FirstRunInputSnapshotReadResult Invalid { get; } =
        new(true, false, null, null);
}

/// <summary>
/// Desktop read-only projection of the non-secret Platform input snapshot.
/// The API remains the writer and validates the same canonical fingerprint.
/// </summary>
internal static class FirstRunInputSnapshotReader
{
    public static FirstRunInputSnapshotReadResult Read()
    {
        var path = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
            "MD-Gsm", "Provisioning", "Setup", "setup-state.json");
        if (!File.Exists(path))
            return FirstRunInputSnapshotReadResult.Missing;

        byte[]? bytes = null;
        try
        {
            var attributes = File.GetAttributes(path);
            if ((attributes & (FileAttributes.Directory | FileAttributes.ReparsePoint)) != 0)
                return FirstRunInputSnapshotReadResult.Invalid;

            bytes = File.ReadAllBytes(path);
            if (bytes.Length is <= 0 or > 64 * 1024)
                return FirstRunInputSnapshotReadResult.Invalid;

            using var document = JsonDocument.Parse(bytes, new JsonDocumentOptions
            {
                MaxDepth = 12,
                AllowTrailingCommas = false,
                CommentHandling = JsonCommentHandling.Disallow
            });
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object ||
                !root.TryGetProperty("SchemaVersion", out var schema) ||
                schema.ValueKind != JsonValueKind.Number ||
                !schema.TryGetInt32(out var schemaVersion) ||
                schemaVersion is not (1 or 2))
                return FirstRunInputSnapshotReadResult.Invalid;

            // The installer may create the initial v1 document before the API
            // performs its normal durable-store migration to v2. That state has
            // no staged input snapshot yet and must not block the first Wizard.
            if (schemaVersion == 1)
                return root.TryGetProperty("FirstRunInputs", out _)
                    ? FirstRunInputSnapshotReadResult.Invalid
                    : FirstRunInputSnapshotReadResult.Missing;

            if (!TryReadGuid(root, "InstallationId", out var installationId) ||
                !TryReadGuid(root, "SetupOperationId", out var operationId))
                return FirstRunInputSnapshotReadResult.Invalid;
            if (!root.TryGetProperty("FirstRunInputs", out var inputs))
                return FirstRunInputSnapshotReadResult.Missing;
            if (inputs.ValueKind != JsonValueKind.Object ||
                !inputs.TryGetProperty("ContractVersion", out var contractVersion) ||
                contractVersion.ValueKind != JsonValueKind.Number ||
                !contractVersion.TryGetInt32(out var version) ||
                version != 1 ||
                !TryReadGuid(inputs, "InstallationId", out var inputInstallationId) ||
                inputInstallationId != installationId ||
                !TryReadGuid(inputs, "SetupOperationId", out var inputOperationId) ||
                inputOperationId != operationId ||
                !inputs.TryGetProperty("ShopDisplayName", out var shopElement) ||
                shopElement.ValueKind != JsonValueKind.String ||
                !inputs.TryGetProperty("JalaliFiscalYear", out var yearElement) ||
                yearElement.ValueKind != JsonValueKind.Number ||
                !yearElement.TryGetInt32(out var jalaliYear) ||
                !inputs.TryGetProperty("CapturedAtUtc", out var capturedAt) ||
                capturedAt.ValueKind != JsonValueKind.String ||
                !DateTimeOffset.TryParse(
                    capturedAt.GetString(), CultureInfo.InvariantCulture,
                    DateTimeStyles.RoundtripKind, out var capturedAtUtc) ||
                capturedAtUtc.Offset != TimeSpan.Zero ||
                !inputs.TryGetProperty("PayloadFingerprint", out var fingerprintElement) ||
                fingerprintElement.ValueKind != JsonValueKind.String)
                return FirstRunInputSnapshotReadResult.Invalid;

            var shopName = shopElement.GetString();
            var fingerprint = fingerprintElement.GetString();
            if (shopName is null || shopName.Length is 0 or > 200 ||
                !string.Equals(shopName, shopName.Trim(), StringComparison.Ordinal) ||
                ContainsControlCharacter(shopName) ||
                string.IsNullOrEmpty(fingerprint) || fingerprint.Length != 64 ||
                !IsHex(fingerprint))
                return FirstRunInputSnapshotReadResult.Invalid;

            _ = new PersianCalendar().GetDaysInMonth(jalaliYear, 12);
            var canonical = string.Join(
                "\n",
                "MDGSM.PLATFORM.FIRST_RUN_INPUTS",
                "v1",
                installationId.ToString("D"),
                operationId.ToString("D"),
                shopName.Length.ToString(CultureInfo.InvariantCulture),
                shopName,
                jalaliYear.ToString(CultureInfo.InvariantCulture));
            var digest = SHA256.HashData(Encoding.UTF8.GetBytes(canonical));
            try
            {
                var expected = Convert.ToHexString(digest).ToLowerInvariant();
                if (!string.Equals(expected, fingerprint, StringComparison.Ordinal))
                    return FirstRunInputSnapshotReadResult.Invalid;
            }
            finally
            {
                CryptographicOperations.ZeroMemory(digest);
            }

            return new FirstRunInputSnapshotReadResult(true, true, shopName, jalaliYear);
        }
        catch (Exception exception) when (
            exception is IOException or UnauthorizedAccessException or JsonException or
                InvalidOperationException or ArgumentException or FormatException)
        {
            return FirstRunInputSnapshotReadResult.Invalid;
        }
        finally
        {
            if (bytes is not null)
                CryptographicOperations.ZeroMemory(bytes);
        }
    }

    private static bool TryReadGuid(JsonElement element, string propertyName, out Guid value)
    {
        value = Guid.Empty;
        return element.TryGetProperty(propertyName, out var property) &&
            property.ValueKind == JsonValueKind.String &&
            Guid.TryParseExact(property.GetString(), "D", out value) &&
            value != Guid.Empty;
    }

    private static bool ContainsControlCharacter(string value)
    {
        foreach (var character in value)
        {
            if (char.IsControl(character))
                return true;
        }
        return false;
    }

    private static bool IsHex(string value)
    {
        foreach (var character in value)
        {
            if (!Uri.IsHexDigit(character))
                return false;
        }
        return true;
    }
}
