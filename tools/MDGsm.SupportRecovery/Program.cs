using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text.Json;
using System.Text.RegularExpressions;
using MDGsm.IdentityAccess.Contracts;

if (!OperatingSystem.IsWindows())
{
    Console.Error.WriteLine("MD-Gsm Support Recovery is Windows-only.");
    return 2;
}

if (args.Length == 0)
{
    PrintUsage();
    return 2;
}

try
{
    return args[0].ToLowerInvariant() switch
    {
        "provision" when args.Length == 2 => Provision(args[1]),
        "issue" when args.Length == 3 => Issue(args[1], args[2]),
        "public-key" when args.Length == 2 => PrintPublicKeys(new[] { args[1] }),
        "public-keys" when args.Length is >= 2 and <= 17 => PrintPublicKeys(args[1..]),
        _ => UsageError()
    };
}
catch (Exception exception) when (exception is CryptographicException or CngException or
    ArgumentException or IOException or UnauthorizedAccessException or InvalidOperationException)
{
    Console.Error.WriteLine("Support Recovery operation failed: " + exception.GetType().Name);
    return 1;
}

static int Provision(string keyId)
{
    ValidateKeyId(keyId);
    var keyName = GetCngKeyName(keyId);
    if (CngKey.Exists(keyName, CngProvider.MicrosoftSoftwareKeyStorageProvider))
        throw new InvalidOperationException("The selected Support Recovery key already exists; keys are never overwritten.");

    var parameters = new CngKeyCreationParameters
    {
        Provider = CngProvider.MicrosoftSoftwareKeyStorageProvider,
        ExportPolicy = CngExportPolicies.None,
        KeyUsage = CngKeyUsages.Signing,
        KeyCreationOptions = CngKeyCreationOptions.None
    };

    using var cngKey = CngKey.Create(CngAlgorithm.ECDsaP256, keyName, parameters);
    using var signer = new ECDsaCng(cngKey);
    var spki = Convert.ToBase64String(signer.ExportSubjectPublicKeyInfo());

    // Only the public SubjectPublicKeyInfo is emitted. The non-exportable CNG
    // private key remains in the current Windows user's key store.
    var customerPublicKeyRing = new
    {
        IdentityAccess = new
        {
            SupportRecovery = new
            {
                PublicKeys = new Dictionary<string, string>(StringComparer.Ordinal)
                {
                    [keyId] = spki
                }
            }
        }
    };

    // Standard output is a complete JSON file accepted directly by MD-Gsm API.
    // Redirect it to public-keys.json; operational guidance stays on standard error.
    Console.Out.WriteLine(JsonSerializer.Serialize(customerPublicKeyRing, new JsonSerializerOptions
    {
        WriteIndented = true
    }));
    Console.Error.WriteLine("PRIVATE KEY: non-exportable; retained only by this Windows user's CNG key store.");
    Console.Error.WriteLine("Copy this JSON output as-is to ProgramData\\MD-Gsm\\IdentityAccess\\SupportRecovery\\public-keys.json.");
    return 0;
}

static int Issue(string keyId, string caseId)
{
    ValidateKeyId(keyId);
    ValidateCaseId(caseId);

    Console.Error.WriteLine("Confirm that the requester has been independently verified and this support case is authorized.");
    Console.Error.Write("Type ISSUE to sign this single recovery request: ");
    if (!string.Equals(Console.ReadLine(), "ISSUE", StringComparison.Ordinal))
    {
        Console.Error.WriteLine("Cancelled.");
        return 3;
    }

    Console.Error.Write("Paste the one-line MD-Gsm Support Recovery request: ");
    var requestText = Console.ReadLine()?.Trim();
    if (string.IsNullOrWhiteSpace(requestText))
        throw new ArgumentException("A single MD-Gsm Support Recovery request is required.");

    var keyName = GetCngKeyName(keyId);
    using var cngKey = CngKey.Open(
        keyName,
        CngProvider.MicrosoftSoftwareKeyStorageProvider,
        CngKeyOpenOptions.None);
    using var signer = new ECDsaCng(cngKey);

    var response = OwnerOfflineRecoveryProtocol.CreateSupportResponse(
        requestText,
        keyId,
        caseId,
        signer,
        DateTimeOffset.UtcNow);

    // This is the only customer-facing output. It is the same response text
    // accepted by MD-Gsm's pre-login recovery screen.
    Console.Out.WriteLine(response);
    return 0;
}

static int PrintPublicKeys(IReadOnlyList<string> keyIds)
{
    var keys = new Dictionary<string, string>(StringComparer.Ordinal);
    foreach (var keyId in keyIds)
    {
        ValidateKeyId(keyId);
        if (keys.ContainsKey(keyId))
            throw new ArgumentException("Duplicate Support key IDs are not allowed.");

        var keyName = GetCngKeyName(keyId);
        using var cngKey = CngKey.Open(
            keyName,
            CngProvider.MicrosoftSoftwareKeyStorageProvider,
            CngKeyOpenOptions.None);
        using var signer = new ECDsaCng(cngKey);
        keys.Add(keyId, Convert.ToBase64String(signer.ExportSubjectPublicKeyInfo()));
    }

    var customerPublicKeyRing = new
    {
        IdentityAccess = new
        {
            SupportRecovery = new
            {
                PublicKeys = keys
            }
        }
    };

    Console.Out.WriteLine(JsonSerializer.Serialize(customerPublicKeyRing, new JsonSerializerOptions
    {
        WriteIndented = true
    }));
    return 0;
}

static string GetCngKeyName(string keyId) => "MDGsm.SupportRecovery." + keyId;

static void ValidateKeyId(string value)
{
    if (!Regex.IsMatch(value, "^[A-Z0-9_-]{1,32}$", RegexOptions.CultureInvariant))
        throw new ArgumentException("Key ID must contain 1..32 uppercase ASCII letters, digits, '-' or '_'.");
}

static void ValidateCaseId(string value)
{
    if (!Regex.IsMatch(value, "^[A-Za-z0-9/_-]{3,64}$", RegexOptions.CultureInvariant))
        throw new ArgumentException("Case ID must contain 3..64 ASCII letters, digits, '/', '-' or '_'.");
}

static int UsageError()
{
    PrintUsage();
    return 2;
}

static void PrintUsage()
{
    Console.WriteLine("MD-Gsm Support Recovery (Windows only)");
    Console.WriteLine("  MDGsm.SupportRecovery provision <KEY_ID>");
    Console.WriteLine("  MDGsm.SupportRecovery public-key <KEY_ID>");
    Console.WriteLine("  MDGsm.SupportRecovery public-keys <KEY_ID> [<KEY_ID> ...]");
    Console.WriteLine("  MDGsm.SupportRecovery issue <KEY_ID> <CASE_ID>");
}
