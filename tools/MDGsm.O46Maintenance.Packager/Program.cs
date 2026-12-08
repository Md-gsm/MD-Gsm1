using System.IO.Compression;
using System.Security.Cryptography;
using System.Security.Cryptography.Pkcs;
using System.Security.Cryptography.X509Certificates;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using MDGsm.O46Maintenance;

namespace MDGsm.O46Maintenance.Packager;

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

        if (args.Length != 8 || args[0] != "--build")
        {
            Console.Error.WriteLine(
                "Usage: MDGsm.O46Maintenance.Packager --build <published-host-dir> <output-dir> <version> <source-commit-sha> <build-provenance-https-uri> <signer-thumbprint> <release-notes>");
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
                args[7]);
            return 0;
        }
        catch (Exception ex) when (ex is PackageVerificationException or
                                   IOException or UnauthorizedAccessException or
                                   CryptographicException or ArgumentException or
                                   InvalidOperationException or OverflowException)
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
        string signerThumbprint,
        string releaseNotes)
    {
        var sourceRoot = ValidateDirectory(publishedHostDirectory, "published host");
        var outputRoot = Path.GetFullPath(outputDirectory);
        if (Directory.Exists(outputRoot) && Directory.EnumerateFileSystemEntries(outputRoot).Any())
        {
            throw new PackageVerificationException("The O-46 package output directory must be empty.");
        }

        Directory.CreateDirectory(outputRoot);
        VerifyExactPublishedFileSet(sourceRoot);

        using var signerCertificate = LoadNonExportableSigner(signerThumbprint);
        VerifySignerCertificate(signerCertificate);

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
            if (!info.Exists || (info.Attributes & FileAttributes.ReparsePoint) != 0 ||
                info.Length is <= 0 or > 64L * 1024 * 1024)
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
            MinimumWindowsServerBuild = 20348,
            SupportedWindowsServerBuilds = [20348, 26100],
            PostgresMajorVersion = 18,
            PostgresClientMajorVersion = 18,
            ContractVersion = PackageManifestCodec.ContractVersion,
            Operations = PackageManifestCodec.RequiredOperations.ToArray(),
            ExpectedCatalogPostconditions = PackageManifestCodec.RequiredPostconditions.ToArray(),
            CompatibilityMatrix =
            [
                "Windows Server x64; build allow-list in supportedWindowsServerBuilds",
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
        Console.WriteLine($"PASS: O-46 Maintenance package {manifest.PackageVersion} created.");
        Console.WriteLine($"Archive: {archivePath}");
        Console.WriteLine($"Signer certificate SHA-256: {CertificateFingerprint.Sha256(signerCertificate)}");
        Console.WriteLine("The private signing key remained in the Windows CNG key provider and was not exported.");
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

        var certificate = X509CertificateLoader.LoadCertificate(matches[0].RawData);
        if (!certificate.HasPrivateKey)
        {
            certificate.Dispose();
            throw new PackageVerificationException("The package-signing certificate has no private key.");
        }

        using var privateKey = certificate.GetRSAPrivateKey();
        if (privateKey is not RSACng cngKey ||
            cngKey.Key.ExportPolicy != CngExportPolicies.None ||
            cngKey.Key.KeySize < 3072)
        {
            certificate.Dispose();
            throw new PackageVerificationException("The package signer must use a non-exportable CNG RSA key of at least 3072 bits.");
        }

        return certificate;
    }

    private static void VerifySignerCertificate(X509Certificate2 certificate)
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
        chain.ChainPolicy.RevocationMode = X509RevocationMode.Online;
        chain.ChainPolicy.RevocationFlag = X509RevocationFlag.ExcludeRoot;
        chain.ChainPolicy.VerificationFlags = X509VerificationFlags.NoFlag;
        chain.ChainPolicy.VerificationTime = now;
        chain.ChainPolicy.UrlRetrievalTimeout = TimeSpan.FromSeconds(15);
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
            ["manifest.json", "manifest.p7s", .. files.Select(file => file.Path)],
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
            throw new PackageVerificationException("The release signer thumbprint must be a 40-character SHA-1 certificate thumbprint.");
        }

        return normalized;
    }
}
