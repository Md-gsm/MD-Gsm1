using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.Encodings.Web;
using System.Text.RegularExpressions;

namespace MDGsm.O46Maintenance;

internal sealed record MaintenancePackageManifest
{
    [JsonPropertyOrder(0), JsonPropertyName("manifestVersion")]
    public int ManifestVersion { get; init; }

    [JsonPropertyOrder(1), JsonPropertyName("packageId")]
    public string PackageId { get; init; } = string.Empty;

    [JsonPropertyOrder(2), JsonPropertyName("packageVersion")]
    public string PackageVersion { get; init; } = string.Empty;

    [JsonPropertyOrder(3), JsonPropertyName("createdUtc")]
    public string CreatedUtc { get; init; } = string.Empty;

    [JsonPropertyOrder(4), JsonPropertyName("sourceCommitSha")]
    public string SourceCommitSha { get; init; } = string.Empty;

    [JsonPropertyOrder(5), JsonPropertyName("buildProvenance")]
    public string BuildProvenance { get; init; } = string.Empty;

    [JsonPropertyOrder(6), JsonPropertyName("targetArchitecture")]
    public string TargetArchitecture { get; init; } = string.Empty;

    [JsonPropertyOrder(7), JsonPropertyName("minimumWindowsBuild")]
    public int MinimumWindowsBuild { get; init; }

    [JsonPropertyOrder(8), JsonPropertyName("supportedWindowsBuilds")]
    public int[] SupportedWindowsBuilds { get; init; } = [];

    [JsonPropertyOrder(9), JsonPropertyName("postgresMajorVersion")]
    public int PostgresMajorVersion { get; init; }

    [JsonPropertyOrder(10), JsonPropertyName("postgresClientMajorVersion")]
    public int PostgresClientMajorVersion { get; init; }

    [JsonPropertyOrder(11), JsonPropertyName("contractVersion")]
    public string ContractVersion { get; init; } = string.Empty;

    [JsonPropertyOrder(12), JsonPropertyName("operations")]
    public string[] Operations { get; init; } = [];

    [JsonPropertyOrder(13), JsonPropertyName("expectedCatalogPostconditions")]
    public string[] ExpectedCatalogPostconditions { get; init; } = [];

    [JsonPropertyOrder(14), JsonPropertyName("compatibilityMatrix")]
    public string[] CompatibilityMatrix { get; init; } = [];

    [JsonPropertyOrder(15), JsonPropertyName("files")]
    public MaintenancePackageFile[] Files { get; init; } = [];

    [JsonPropertyOrder(16), JsonPropertyName("releaseNotes")]
    public string ReleaseNotes { get; init; } = string.Empty;
}

internal sealed record MaintenancePackageFile
{
    [JsonPropertyOrder(0), JsonPropertyName("path")]
    public string Path { get; init; } = string.Empty;

    [JsonPropertyOrder(1), JsonPropertyName("sizeBytes")]
    public long SizeBytes { get; init; }

    [JsonPropertyOrder(2), JsonPropertyName("sha256")]
    public string Sha256 { get; init; } = string.Empty;
}

internal static class PackageManifestCodec
{
    internal const string PackageId = "MDGSM.O46.MAINTENANCE";
    internal const int ManifestVersion = 1;
    internal const int PostgresMajorVersion = 18;
    internal const string ContractVersion = "0.6";

    internal static readonly string[] RequiredOperations =
    [
        "Preflight", "Provision", "Install", "Activate",
        "Verify", "Reconcile", "Revoke", "VerifyRevocation"
    ];

    internal static readonly string[] RequiredFiles =
    [
        "O46Maintenance.exe",
        "sql/o46-maintenance-preflight.sql",
        "sql/o46-provision.sql",
        "sql/o46-install-routines.sql",
        "sql/o46-fixed-routines.sql",
        "sql/o46-activate-executor.sql",
        "sql/o46-verify-deployment.sql",
        "sql/o46-reconcile-operation.sql",
        "sql/o46-revoke-executor.sql",
        "sql/o46-verify-revocation.sql"
    ];

    internal static readonly string[] RequiredPostconditions =
    [
        "exactly-two-o46-principals",
        "function-owner-and-executor-no-login-until-separate-activation",
        "exactly-two-fixed-security-definer-routines",
        "no-public-execute-or-default-execute",
        "executor-has-no-direct-table-or-sequence-privileges",
        "no-third-role-or-membership-edge",
        "n6-identities-and-migration-membership-unchanged",
        "exact-routine-definition-fingerprints",
        "independent-post-claim-executor-revocation"
    ];

    private static readonly int[] SupportedWindowsBuildNumbers = [19045, 20348, 22000, 22621, 22631, 26100, 26200];

    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        Encoder = JavaScriptEncoder.Default,
        PropertyNameCaseInsensitive = false,
        ReadCommentHandling = JsonCommentHandling.Disallow,
        AllowTrailingCommas = false,
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow,
        WriteIndented = false
    };

    internal static byte[] SerializeCanonical(MaintenancePackageManifest manifest)
    {
        Validate(manifest);
        return JsonSerializer.SerializeToUtf8Bytes(manifest, JsonOptions);
    }

    internal static MaintenancePackageManifest ParseCanonical(ReadOnlySpan<byte> bytes)
    {
        if (bytes.Length is 0 or > 1024 * 1024)
        {
            throw new PackageVerificationException("The signed manifest is empty or exceeds the 1 MiB limit.");
        }

        if (bytes.Length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF)
        {
            throw new PackageVerificationException("A UTF-8 BOM is not permitted in the canonical manifest.");
        }

        MaintenancePackageManifest manifest;
        try
        {
            manifest = JsonSerializer.Deserialize<MaintenancePackageManifest>(bytes, JsonOptions)
                ?? throw new PackageVerificationException("The manifest JSON has no root object.");
        }
        catch (JsonException ex)
        {
            throw new PackageVerificationException("The manifest JSON is invalid or contains unknown fields.", ex);
        }

        Validate(manifest);
        var canonical = SerializeCanonical(manifest);
        if (!bytes.SequenceEqual(canonical))
        {
            throw new PackageVerificationException("The manifest is not byte-for-byte canonical JSON.");
        }

        return manifest;
    }

    internal static void Validate(MaintenancePackageManifest manifest)
    {
        ArgumentNullException.ThrowIfNull(manifest);

        if (manifest.PackageVersion is null ||
            manifest.CreatedUtc is null ||
            manifest.SourceCommitSha is null ||
            manifest.BuildProvenance is null ||
            manifest.TargetArchitecture is null ||
            manifest.ContractVersion is null ||
            manifest.Operations is null ||
            manifest.ExpectedCatalogPostconditions is null ||
            manifest.CompatibilityMatrix is null ||
            manifest.SupportedWindowsBuilds is null ||
            manifest.Files is null ||
            manifest.ReleaseNotes is null)
        {
            throw new PackageVerificationException("The manifest contains a missing or explicit-null required field.");
        }

        if (manifest.ManifestVersion != ManifestVersion ||
            !string.Equals(manifest.PackageId, PackageId, StringComparison.Ordinal))
        {
            throw new PackageVerificationException("The package identifier or manifest version is unsupported.");
        }

        if (!Version.TryParse(manifest.PackageVersion, out var version) ||
            version.Revision >= 0 ||
            !Regex.IsMatch(manifest.PackageVersion, "^[0-9]+\\.[0-9]+\\.[0-9]+$", RegexOptions.CultureInvariant))
        {
            throw new PackageVerificationException("The package version must be a canonical three-part numeric version.");
        }

        if (!Regex.IsMatch(manifest.CreatedUtc, "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\\.[0-9]{3}Z$", RegexOptions.CultureInvariant) ||
            !DateTimeOffset.TryParse(manifest.CreatedUtc, System.Globalization.CultureInfo.InvariantCulture,
                System.Globalization.DateTimeStyles.RoundtripKind, out var created) ||
            created.Offset != TimeSpan.Zero)
        {
            throw new PackageVerificationException("The manifest creation timestamp must be a millisecond-precision UTC timestamp.");
        }

        if (!Regex.IsMatch(manifest.SourceCommitSha, "^(?:[0-9a-f]{40}|[0-9a-f]{64})$", RegexOptions.CultureInvariant))
        {
            throw new PackageVerificationException("The source commit must be a lowercase 40- or 64-character Git SHA.");
        }

        if (!Uri.TryCreate(manifest.BuildProvenance, UriKind.Absolute, out var provenance) ||
            provenance.Scheme != Uri.UriSchemeHttps ||
            manifest.BuildProvenance.Length > 2048 ||
            manifest.TargetArchitecture != "win-x64" ||
            manifest.PostgresMajorVersion != PostgresMajorVersion ||
            manifest.PostgresClientMajorVersion != PostgresMajorVersion ||
            manifest.ContractVersion != ContractVersion)
        {
            throw new PackageVerificationException("The manifest build provenance or compatibility declaration is unsupported.");
        }

        if (manifest.MinimumWindowsBuild < 19045 ||
            manifest.SupportedWindowsBuilds.Length is 0 or > 8 ||
            manifest.SupportedWindowsBuilds.Any(build => build < manifest.MinimumWindowsBuild ||
                !SupportedWindowsBuildNumbers.Contains(build)) ||
            !manifest.SupportedWindowsBuilds.SequenceEqual(manifest.SupportedWindowsBuilds.Distinct().Order()))
        {
            throw new PackageVerificationException("The supported Windows build declaration is invalid.");
        }

        if (!manifest.Operations.SequenceEqual(RequiredOperations, StringComparer.Ordinal))
        {
            throw new PackageVerificationException("The manifest operation allow-list differs from the fixed O-46 contract.");
        }

        if (!manifest.ExpectedCatalogPostconditions.SequenceEqual(RequiredPostconditions, StringComparer.Ordinal))
        {
            throw new PackageVerificationException("The manifest catalog postconditions differ from the fixed O-46 contract.");
        }

        if (manifest.CompatibilityMatrix.Length != 2 ||
            !manifest.CompatibilityMatrix.SequenceEqual(
                ["Windows 10/11 and Windows Server x64; build allow-list in supportedWindowsBuilds",
                 "PostgreSQL server and psql client 18.x; local loopback only"],
                StringComparer.Ordinal))
        {
            throw new PackageVerificationException("The compatibility matrix is not the fixed O-46 Windows/PostgreSQL compatibility declaration.");
        }

        if (string.IsNullOrWhiteSpace(manifest.ReleaseNotes) || manifest.ReleaseNotes.Length > 16_384)
        {
            throw new PackageVerificationException("Release notes are missing or exceed the permitted size.");
        }

        if (manifest.Files.Length != RequiredFiles.Length ||
            manifest.Files.Any(file => file is null) ||
            !manifest.Files.Select(file => file.Path).SequenceEqual(RequiredFiles, StringComparer.Ordinal))
        {
            throw new PackageVerificationException("The package file allow-list differs from the fixed O-46 package layout.");
        }

        var windowsPaths = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        long totalSize = 0;
        foreach (var file in manifest.Files)
        {
            if (file.Path is null || file.Sha256 is null)
            {
                throw new PackageVerificationException("A package file record has a missing path or SHA-256 value.");
            }

            ValidateRelativePath(file.Path);
            if (!windowsPaths.Add(file.Path))
            {
                throw new PackageVerificationException("The package contains duplicate Windows file paths.");
            }

            var maximumFileBytes = string.Equals(file.Path, "O46Maintenance.exe", StringComparison.Ordinal)
                ? 128L * 1024 * 1024
                : 64L * 1024 * 1024;
            if (file.SizeBytes <= 0 || file.SizeBytes > maximumFileBytes ||
                !Regex.IsMatch(file.Sha256, "^[0-9a-f]{64}$", RegexOptions.CultureInvariant))
            {
                throw new PackageVerificationException("A package file has an invalid size or SHA-256 declaration.");
            }

            totalSize = checked(totalSize + file.SizeBytes);
        }

        if (totalSize > 192L * 1024 * 1024)
        {
            throw new PackageVerificationException("The uncompressed package exceeds the 128 MiB aggregate limit.");
        }
    }

    internal static void ValidateRelativePath(string path)
    {
        if (string.IsNullOrWhiteSpace(path) || path.Length > 240 ||
            path.StartsWith('/') ||
            path.Contains('\\') ||
            path.Contains(':') ||
            path.Contains('%') ||
            !Regex.IsMatch(path, "^[A-Za-z0-9][A-Za-z0-9._/-]*$", RegexOptions.CultureInvariant))
        {
            throw new PackageVerificationException("The package contains an invalid relative path.");
        }

        var segments = path.Split('/');
        if (segments.Any(segment => segment.Length == 0 || segment is "." or "..") ||
            segments.Any(segment => segment.EndsWith('.') ||
                                    segment.EndsWith(' ')) ||
            segments.Any(segment => IsReservedWindowsName(segment)))
        {
            throw new PackageVerificationException("The package contains a path traversal or reserved Windows path.");
        }
    }

    private static bool IsReservedWindowsName(string segment)
    {
        var stem = segment.Split('.')[0];
        return stem.Equals("CON", StringComparison.OrdinalIgnoreCase) ||
               stem.Equals("PRN", StringComparison.OrdinalIgnoreCase) ||
               stem.Equals("AUX", StringComparison.OrdinalIgnoreCase) ||
               stem.Equals("NUL", StringComparison.OrdinalIgnoreCase) ||
               Regex.IsMatch(stem, "^(?:COM|LPT)[1-9]$", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
    }
}

internal sealed class PackageVerificationException(string message, Exception? inner = null)
    : Exception(message, inner);
