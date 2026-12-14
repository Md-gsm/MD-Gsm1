using System.IO.Compression;
using System.Diagnostics;
using System.Text.Json;
using System.Security.Cryptography;
using System.Security.Cryptography.Pkcs;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Runtime.Versioning;
using System.Security.Principal;
using MDGsm.O46Maintenance;

namespace MDGsm.O46Maintenance.Packager;

[SupportedOSPlatform("windows")]
internal static class Program
{
    private const string ArchiveName = "O46-Maintenance.package.zip";
    private const string CodeSigningEkuOid = "1.3.6.1.5.5.7.3.3";
    private const string Sha256Oid = "2.16.840.1.101.3.4.2.1";

    public static int Main(string[] args)
    {
        if (!OperatingSystem.IsWindows())
        {
            Console.Error.WriteLine("REFUSED: the O-46 release packager requires Windows.");
            return 64;
        }

        if (args.Length != 9 || args[0] != "--build")
        {
            Console.Error.WriteLine(
                "Usage: MDGsm.O46Maintenance.Packager --build <published-host-dir> <output-dir> <version> <source-commit-sha> <build-provenance-https-uri> <signer-store-thumbprint-sha1> <release-notes> <source-repository-dir>");
            return 64;
        }

        try
        {
            Build(
                args[1],
                args[2],
                args[3],
                args[4],
                args[5],
                args[6],
                args[7],
                args[8]);
            return 0;
        }
        catch (Exception ex) when (ex is PackageVerificationException or
                                   IOException or UnauthorizedAccessException or
                                   CryptographicException or ArgumentException or
                                   InvalidOperationException or OverflowException or
                                   System.ComponentModel.Win32Exception)
        {
            Console.Error.WriteLine($"FAILED CLOSED: {ex.Message}");
            return 1;
        }
    }

    private static void Build(
        string publishedHostDirectory,
        string outputDirectory,
        string packageVersion,
        string sourceCommitSha,
        string buildProvenance,
        string signerStoreThumbprintSha1,
        string releaseNotes,
        string sourceRepositoryDirectory)
    {
        var sourceRoot = ValidateDirectory(publishedHostDirectory, "published host");
        var repositoryRoot = ValidateDirectory(sourceRepositoryDirectory, "source repository");
        VerifyExactGitSource(repositoryRoot, sourceCommitSha);
        VerifyReleaseProvenance(buildProvenance, sourceCommitSha);
        var outputRoot = Path.GetFullPath(outputDirectory);
        var repositoryPrefix = repositoryRoot.TrimEnd(Path.DirectorySeparatorChar) + Path.DirectorySeparatorChar;
        if (string.Equals(outputRoot, repositoryRoot, StringComparison.OrdinalIgnoreCase) ||
            outputRoot.StartsWith(repositoryPrefix, StringComparison.OrdinalIgnoreCase))
        {
            throw new PackageVerificationException("The release package output directory must be outside the source repository.");
        }
        ValidateOutputDirectoryPath(outputRoot);
        if (Directory.Exists(outputRoot) && Directory.EnumerateFileSystemEntries(outputRoot).Any())
        {
            throw new PackageVerificationException("The O-46 package output directory must be empty.");
        }

        Directory.CreateDirectory(outputRoot);
        VerifyExactPublishedFileSet(sourceRoot);

        using var trustPolicy = new WindowsRegistryTrustPolicyProvider().Load();
        if (!Version.TryParse(packageVersion, out var parsedPackageVersion) ||
            parsedPackageVersion < trustPolicy.MinimumPackageVersion)
        {
            throw new PackageVerificationException("The requested release is below the independently provisioned minimum package version.");
        }

        using var signerCertificate = LoadNonExportableSigner(signerStoreThumbprintSha1);
        var signerCertificateSha256 = CertificateFingerprint.Sha256(signerCertificate);
        if (!trustPolicy.AllowedSignerSha256.Contains(signerCertificateSha256))
        {
            throw new PackageVerificationException("The selected release signer is not in the independent machine signer allow-list.");
        }
        VerifySignerCertificate(signerCertificate, trustPolicy.RootCertificate);

        foreach (var relativePath in PackageManifestCodec.RequiredFiles)
        {
            var sourcePath = ResolveContainedPath(sourceRoot, relativePath);
            var targetPath = ResolveContainedPath(outputRoot, relativePath);
            Directory.CreateDirectory(Path.GetDirectoryName(targetPath)!);
            File.Copy(sourcePath, targetPath, overwrite: false);
        }

        var fileRecords = PackageManifestCodec.RequiredFiles.Select(relativePath =>
        {
            var path = ResolveContainedPath(outputRoot, relativePath);
            var info = new FileInfo(path);
            var maximumFileBytes = string.Equals(relativePath, "O46Maintenance.exe", StringComparison.Ordinal)
                ? 128L * 1024 * 1024
                : 64L * 1024 * 1024;
            if (!info.Exists || (info.Attributes & FileAttributes.ReparsePoint) != 0 ||
                info.Length <= 0 || info.Length > maximumFileBytes)
            {
                throw new PackageVerificationException($"Published package resource '{relativePath}' is missing, linked or has an invalid size.");
            }

            return new MaintenancePackageFile
            {
                Path = relativePath,
                SizeBytes = info.Length,
                Sha256 = HashFile(path)
            };
        }).ToArray();

        var manifest = new MaintenancePackageManifest
        {
            ManifestVersion = PackageManifestCodec.ManifestVersion,
            PackageId = PackageManifestCodec.PackageId,
            PackageVersion = packageVersion,
            CreatedUtc = DateTimeOffset.UtcNow.ToString(
                "yyyy-MM-dd'T'HH:mm:ss.fff'Z'",
                System.Globalization.CultureInfo.InvariantCulture),
            SourceCommitSha = sourceCommitSha,
            BuildProvenance = buildProvenance,
            TargetArchitecture = "win-x64",
            MinimumWindowsBuild = 19045,
            SupportedWindowsBuilds = [19045, 20348, 22000, 22621, 22631, 26100, 26200],
            PostgresMajorVersion = 18,
            PostgresClientMajorVersion = 18,
            ContractVersion = PackageManifestCodec.ContractVersion,
            Operations = PackageManifestCodec.RequiredOperations.ToArray(),
            ExpectedCatalogPostconditions = PackageManifestCodec.RequiredPostconditions.ToArray(),
            CompatibilityMatrix =
            [
                "Windows 10/11 and Windows Server x64; build allow-list in supportedWindowsBuilds",
                "PostgreSQL server and psql client 18.x; local loopback only"
            ],
            Files = fileRecords,
            ReleaseNotes = releaseNotes
        };

        var manifestBytes = PackageManifestCodec.SerializeCanonical(manifest);
        var signatureBytes = CreateDetachedSignature(manifestBytes, signerCertificate);

        var archivePath = Path.Combine(outputRoot, ArchiveName);
        using (var stream = new FileStream(archivePath, FileMode.CreateNew, FileAccess.ReadWrite, FileShare.None))
        using (var archive = new ZipArchive(stream, ZipArchiveMode.Create, leaveOpen: false, Encoding.UTF8))
        {
            AddArchiveEntry(archive, "manifest.json", manifestBytes);
            AddArchiveEntry(archive, "manifest.p7s", signatureBytes);
            foreach (var relativePath in PackageManifestCodec.RequiredFiles)
            {
                var fullPath = ResolveContainedPath(outputRoot, relativePath);
                using var input = new FileStream(fullPath, FileMode.Open, FileAccess.Read, FileShare.Read);
                var entry = archive.CreateEntry(relativePath, CompressionLevel.Optimal);
                entry.LastWriteTime = new DateTimeOffset(1980, 1, 1, 0, 0, 0, TimeSpan.Zero);
                using var target = entry.Open();
                input.CopyTo(target);
            }
        }

        // Re-open the finished archive and validate its exact top-level entries
        // and manifest/signature content before the caller can install it.
        VerifyBuiltArchiveHasExactEntrySet(archivePath, manifest.Files);
        var verified = new MaintenancePackageVerifier(new WindowsRegistryTrustPolicyProvider())
            .Verify(archivePath, Path.Combine(outputRoot, "O46Maintenance.exe"));
        if (!string.Equals(verified.SignerCertificateSha256, signerCertificateSha256, StringComparison.Ordinal))
        {
            throw new PackageVerificationException("The finished package signer differs from the selected independent machine signer pin.");
        }
        Console.WriteLine($"PASS: O-46 Maintenance package {manifest.PackageVersion} created.");
        Console.WriteLine($"Archive: {archivePath}");
        Console.WriteLine($"Signer certificate SHA-256: {CertificateFingerprint.Sha256(signerCertificate)}");
        Console.WriteLine("The private signing key remained in the Windows CNG key provider and was not exported.");
    }

    private static void VerifyExactGitSource(string repositoryRoot, string expectedCommit)
    {
        if (!System.Text.RegularExpressions.Regex.IsMatch(
                expectedCommit, "^(?:[0-9a-f]{40}|[0-9a-f]{64})$", System.Text.RegularExpressions.RegexOptions.CultureInvariant))
        {
            throw new PackageVerificationException("The source commit SHA is malformed.");
        }

        var startInfo = new ProcessStartInfo
        {
            FileName = "git",
            UseShellExecute = false,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            CreateNoWindow = true
        };
        startInfo.ArgumentList.Add("-C");
        startInfo.ArgumentList.Add(repositoryRoot);
        startInfo.ArgumentList.Add("rev-parse");
        startInfo.ArgumentList.Add("HEAD");

        using var process = Process.Start(startInfo)
            ?? throw new PackageVerificationException("Git could not be started to verify the source checkout.");
        if (!process.WaitForExit(10_000))
        {
            process.Kill(entireProcessTree: true);
            throw new PackageVerificationException("Git source SHA verification timed out.");
        }

        var actualCommit = process.StandardOutput.ReadToEnd().Trim();
        if (process.ExitCode != 0 || !string.Equals(actualCommit, expectedCommit, StringComparison.Ordinal))
        {
            throw new PackageVerificationException("The Packager source commit does not match the requested release source SHA.");
        }

        var statusInfo = new ProcessStartInfo
        {
            FileName = "git",
            UseShellExecute = false,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            CreateNoWindow = true
        };
        statusInfo.ArgumentList.Add("-C");
        statusInfo.ArgumentList.Add(repositoryRoot);
        statusInfo.ArgumentList.Add("status");
        statusInfo.ArgumentList.Add("--porcelain");
        statusInfo.ArgumentList.Add("--untracked-files=all");
        statusInfo.ArgumentList.Add("--ignore-submodules=none");

        using var statusProcess = Process.Start(statusInfo)
            ?? throw new PackageVerificationException("Git could not be started to verify a clean release tree.");
        if (!statusProcess.WaitForExit(10_000))
        {
            statusProcess.Kill(entireProcessTree: true);
            throw new PackageVerificationException("Git clean-tree verification timed out.");
        }

        var status = statusProcess.StandardOutput.ReadToEnd();
        if (statusProcess.ExitCode != 0 || !string.IsNullOrWhiteSpace(status))
        {
            throw new PackageVerificationException("The source repository must be completely clean before release signing.");
        }
    }

    private static void VerifyReleaseProvenance(string provenanceUri, string sourceCommitSha)
    {
        if (!Uri.TryCreate(provenanceUri, UriKind.Absolute, out var uri) ||
            uri.Scheme != Uri.UriSchemeHttps ||
            !string.Equals(uri.Host, "github.com", StringComparison.Ordinal) ||
            !System.Text.RegularExpressions.Regex.IsMatch(
                uri.AbsolutePath,
                "^/Md-Gsm/MD-Gsm1/actions/runs/([0-9]+)/?$",
                System.Text.RegularExpressions.RegexOptions.CultureInvariant))
        {
            throw new PackageVerificationException("Build provenance must be the exact HTTPS GitHub Actions run URL for Md-gsm/MD-Gsm1.");
        }

        var match = System.Text.RegularExpressions.Regex.Match(
            uri.AbsolutePath,
            "^/Md-Gsm/MD-Gsm1/actions/runs/([0-9]+)/?$",
            System.Text.RegularExpressions.RegexOptions.CultureInvariant);
        var runId = match.Groups[1].Value;

        var startInfo = new ProcessStartInfo
        {
            FileName = "gh",
            UseShellExecute = false,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            CreateNoWindow = true
        };
        startInfo.ArgumentList.Add("run");
        startInfo.ArgumentList.Add("view");
        startInfo.ArgumentList.Add(runId);
        startInfo.ArgumentList.Add("--repo");
        startInfo.ArgumentList.Add("Md-gsm/MD-Gsm1");
        startInfo.ArgumentList.Add("--json");
        startInfo.ArgumentList.Add("conclusion,headSha,workflowName");

        using var process = Process.Start(startInfo)
            ?? throw new PackageVerificationException("GitHub CLI could not be started to verify build provenance.");
        if (!process.WaitForExit(20_000))
        {
            process.Kill(entireProcessTree: true);
            throw new PackageVerificationException("GitHub Actions build provenance lookup timed out.");
        }

        var output = process.StandardOutput.ReadToEnd();
        if (process.ExitCode != 0 || string.IsNullOrWhiteSpace(output))
        {
            throw new PackageVerificationException("The referenced GitHub Actions build provenance could not be retrieved.");
        }

        JsonDocument document;
        try
        {
            document = JsonDocument.Parse(output);
        }
        catch (JsonException ex)
        {
            throw new PackageVerificationException("The GitHub Actions build provenance response is invalid JSON.", ex);
        }

        using (document)
        {
            var root = document.RootElement;
            var conclusion = root.GetProperty("conclusion").GetString();
            var headSha = root.GetProperty("headSha").GetString();
            var workflowName = root.GetProperty("workflowName").GetString();

            if (!string.Equals(conclusion, "success", StringComparison.Ordinal) ||
                !string.Equals(workflowName, "O-46 Signed Maintenance Package Proof", StringComparison.Ordinal) ||
                !string.Equals(headSha, sourceCommitSha, StringComparison.Ordinal))
            {
                throw new PackageVerificationException("The referenced O-46 proof run is not successful for this exact source commit.");
            }
        }
    }

    private static void ValidateOutputDirectoryPath(string outputRoot)
    {
        var current = new DirectoryInfo(outputRoot);
        while (current is not null)
        {
            if (current.Exists && (current.Attributes & FileAttributes.ReparsePoint) != 0)
            {
                throw new PackageVerificationException("The O-46 release output path cannot contain reparse-point directories.");
            }

            current = current.Parent;
        }
    }

    private static string ValidateDirectory(string path, string description)
    {
        var full = Path.GetFullPath(path);
        if (!Directory.Exists(full))
        {
            throw new PackageVerificationException($"The {description} directory does not exist.");
        }

        var root = new DirectoryInfo(full);
        if ((root.Attributes & FileAttributes.ReparsePoint) != 0)
        {
            throw new PackageVerificationException($"The {description} directory cannot be a reparse point.");
        }

        return full;
    }

    private static void VerifyExactPublishedFileSet(string root)
    {
        var expected = new HashSet<string>(PackageManifestCodec.RequiredFiles, StringComparer.OrdinalIgnoreCase);
        var actual = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var fullPath in Directory.EnumerateFiles(root, "*", SearchOption.AllDirectories))
        {
            var info = new FileInfo(fullPath);
            if ((info.Attributes & FileAttributes.ReparsePoint) != 0)
            {
                throw new PackageVerificationException("The published host contains a reparse-point file.");
            }

            var relative = Path.GetRelativePath(root, fullPath).Replace(Path.DirectorySeparatorChar, '/');
            PackageManifestCodec.ValidateRelativePath(relative);
            if (!actual.Add(relative) || !expected.Contains(relative))
            {
                throw new PackageVerificationException($"Unexpected or duplicate published file '{relative}'.");
            }
        }

        if (!actual.SetEquals(expected))
        {
            var missing = expected.Except(actual, StringComparer.OrdinalIgnoreCase);
            throw new PackageVerificationException(
                $"The published host is not the exact O-46 allow-list. Missing: {string.Join(", ", missing)}");
        }
    }

    private static string ResolveContainedPath(string root, string relativePath)
    {
        PackageManifestCodec.ValidateRelativePath(relativePath);
        var full = Path.GetFullPath(Path.Combine(root, relativePath.Replace('/', Path.DirectorySeparatorChar)));
        if (!full.StartsWith(root.TrimEnd(Path.DirectorySeparatorChar) + Path.DirectorySeparatorChar,
                StringComparison.OrdinalIgnoreCase))
        {
            throw new PackageVerificationException("A package file path escapes the fixed output directory.");
        }

        return full;
    }

    private static X509Certificate2 LoadNonExportableSigner(string thumbprint)
    {
        var normalized = NormalizeThumbprint(thumbprint);
        using var store = new X509Store(StoreName.My, StoreLocation.LocalMachine);
        store.Open(OpenFlags.ReadOnly | OpenFlags.OpenExistingOnly);

        var matches = store.Certificates
            .Cast<X509Certificate2>()
            .Where(certificate => string.Equals(
                NormalizeThumbprint(certificate.Thumbprint ?? string.Empty),
                normalized,
                StringComparison.Ordinal))
            .ToArray();

        if (matches.Length != 1)
        {
            throw new PackageVerificationException("The requested package-signing certificate is missing or ambiguous in LocalMachine\\My.");
        }

        using var privateKey = matches[0].GetRSAPrivateKey();
        if (privateKey is not RSACng cngKey ||
            cngKey.Key.ExportPolicy != CngExportPolicies.None ||
            cngKey.Key.KeySize < 3072 ||
            !cngKey.Key.IsMachineKey ||
            cngKey.Key.IsEphemeral)
        {
            throw new PackageVerificationException("The package signer must use a persistent non-exportable machine CNG RSA key of at least 3072 bits.");
        }

        var signerIdentitySid = WindowsIdentity.GetCurrent().User?.Value
            ?? throw new PackageVerificationException("The current release-signing identity has no Windows SID.");
        CngKeySecurity.ValidateKeyAccess(cngKey, signerIdentitySid);

        var publicCertificate = X509CertificateLoader.LoadCertificate(matches[0].RawData);
        try
        {
            return publicCertificate.CopyWithPrivateKey(privateKey);
        }
        catch
        {
            publicCertificate.Dispose();
            throw;
        }
    }

    private static void VerifySignerCertificate(
        X509Certificate2 certificate,
        X509Certificate2 independentRoot)
    {
        var now = DateTime.UtcNow;
        if (now < certificate.NotBefore.ToUniversalTime() ||
            now >= certificate.NotAfter.ToUniversalTime())
        {
            throw new PackageVerificationException("The package-signing certificate is outside its validity interval.");
        }

        var basicConstraints = certificate.Extensions.OfType<X509BasicConstraintsExtension>().SingleOrDefault();
        var keyUsage = certificate.Extensions.OfType<X509KeyUsageExtension>().SingleOrDefault();
        var eku = certificate.Extensions.OfType<X509EnhancedKeyUsageExtension>().SingleOrDefault();
        if (basicConstraints?.CertificateAuthority == true ||
            keyUsage is null ||
            !keyUsage.KeyUsages.HasFlag(X509KeyUsageFlags.DigitalSignature) ||
            eku is null ||
            !eku.EnhancedKeyUsages.Cast<Oid>().Any(oid => oid.Value == CodeSigningEkuOid))
        {
            throw new PackageVerificationException("The package signer must be a non-CA certificate with DigitalSignature and Code Signing EKU.");
        }

        using var chain = new X509Chain();
        chain.ChainPolicy.TrustMode = X509ChainTrustMode.CustomRootTrust;
        chain.ChainPolicy.CustomTrustStore.Add(independentRoot);
        chain.ChainPolicy.RevocationMode = X509RevocationMode.Online;
        chain.ChainPolicy.RevocationFlag = X509RevocationFlag.ExcludeRoot;
        chain.ChainPolicy.VerificationFlags = X509VerificationFlags.NoFlag;
        chain.ChainPolicy.VerificationTime = now;
        chain.ChainPolicy.UrlRetrievalTimeout = TimeSpan.FromSeconds(15);
        chain.ChainPolicy.DisableCertificateDownloads = true;
        chain.ChainPolicy.ApplicationPolicy.Add(new Oid(CodeSigningEkuOid));
        if (!chain.Build(certificate))
        {
            var statuses = string.Join(",", chain.ChainStatus.Select(status => status.Status.ToString()).Distinct());
            throw new PackageVerificationException($"The release signer chain is not trusted and non-revoked ({statuses}).");
        }
    }

    private static byte[] CreateDetachedSignature(byte[] manifestBytes, X509Certificate2 signerCertificate)
    {
        var cms = new SignedCms(new ContentInfo(manifestBytes), detached: true);
        var signer = new CmsSigner(SubjectIdentifierType.IssuerAndSerialNumber, signerCertificate)
        {
            DigestAlgorithm = new Oid(Sha256Oid),
            IncludeOption = X509IncludeOption.ExcludeRoot
        };
        cms.ComputeSignature(signer);
        return cms.Encode();
    }

    private static void AddArchiveEntry(ZipArchive archive, string path, byte[] bytes)
    {
        var entry = archive.CreateEntry(path, CompressionLevel.Optimal);
        entry.LastWriteTime = new DateTimeOffset(1980, 1, 1, 0, 0, 0, TimeSpan.Zero);
        using var target = entry.Open();
        target.Write(bytes);
    }

    private static void VerifyBuiltArchiveHasExactEntrySet(
        string archivePath,
        IReadOnlyList<MaintenancePackageFile> files)
    {
        using var stream = new FileStream(archivePath, FileMode.Open, FileAccess.Read, FileShare.Read);
        using var archive = new ZipArchive(stream, ZipArchiveMode.Read);
        var expected = new HashSet<string>(
            new[] { "manifest.json", "manifest.p7s" }.Concat(files.Select(file => file.Path)),
            StringComparer.OrdinalIgnoreCase);
        var actual = new HashSet<string>(archive.Entries.Select(entry => entry.FullName), StringComparer.OrdinalIgnoreCase);
        if (archive.Entries.Count != expected.Count || !actual.SetEquals(expected))
        {
            throw new PackageVerificationException("The generated package archive does not have the exact signed entry set.");
        }
    }

    private static string HashFile(string path)
    {
        using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read,
            bufferSize: 64 * 1024, FileOptions.SequentialScan);
        return Convert.ToHexString(SHA256.HashData(stream)).ToLowerInvariant();
    }

    private static string NormalizeThumbprint(string thumbprint)
    {
        var normalized = thumbprint.Replace(" ", string.Empty, StringComparison.Ordinal)
            .Replace(":", string.Empty, StringComparison.Ordinal)
            .ToUpperInvariant();
        if (normalized.Length != 40 || normalized.Any(character => !Uri.IsHexDigit(character)))
        {
            throw new PackageVerificationException("The release signer store thumbprint must be a 40-character SHA-1 certificate thumbprint.");
        }

        return normalized;
    }
}
