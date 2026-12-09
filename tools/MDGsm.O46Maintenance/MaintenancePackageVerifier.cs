using System.IO.Compression;
using System.Security.Cryptography;
using System.Security.Cryptography.Pkcs;
using System.Security.Cryptography.X509Certificates;
using System.Text;

namespace MDGsm.O46Maintenance;

internal sealed record VerifiedMaintenancePackage(
    string PackageId,
    string PackageVersion,
    string SourceCommitSha,
    string SignerCertificateSha256,
    string PackageSha256,
    MaintenancePackageManifest Manifest,
    string InstallDirectory);

internal sealed class MaintenancePackageVerifier(IPackageTrustPolicyProvider trustPolicyProvider)
{
    private const string ManifestEntryName = "manifest.json";
    private const string SignatureEntryName = "manifest.p7s";
    private const int MaximumArchiveBytes = 256 * 1024 * 1024;
    private const int MaximumEntries = 32;
    private const long MaximumEntryBytes = 64L * 1024 * 1024;
    private const long MaximumUncompressedBytes = 128L * 1024 * 1024;
    private const string Sha256Oid = "2.16.840.1.101.3.4.2.1";
    private const string CodeSigningEkuOid = "1.3.6.1.5.5.7.3.3";

    internal VerifiedMaintenancePackage Verify(string archivePath, string? runningExecutablePath = null)
    {
        try
        {
            return VerifyCore(archivePath, runningExecutablePath);
        }
        catch (PackageVerificationException)
        {
            throw;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or
                                   InvalidDataException or CryptographicException or
                                   ArgumentException or OverflowException)
        {
            throw new PackageVerificationException("O-46 Maintenance package verification failed closed.", ex);
        }
    }

    private VerifiedMaintenancePackage VerifyCore(string archivePath, string? runningExecutablePath)
    {
        if (!OperatingSystem.IsWindows())
        {
            throw new PackageVerificationException("O-46 Maintenance runs only on the designated Windows Server host.");
        }

        var archiveInfo = new FileInfo(archivePath);
        if (!archiveInfo.Exists ||
            (archiveInfo.Attributes & FileAttributes.ReparsePoint) != 0 ||
            archiveInfo.Length is <= 0 or > MaximumArchiveBytes)
        {
            throw new PackageVerificationException("The fixed O-46 package archive is missing, linked or exceeds the size limit.");
        }

        using var trustPolicy = trustPolicyProvider.Load();
        using var archiveStream = new FileStream(
            archiveInfo.FullName, FileMode.Open, FileAccess.Read, FileShare.Read,
            bufferSize: 64 * 1024, FileOptions.SequentialScan);
        using var archive = new ZipArchive(archiveStream, ZipArchiveMode.Read, leaveOpen: true, Encoding.UTF8);

        if (archive.Entries.Count is < 3 or > MaximumEntries)
        {
            throw new PackageVerificationException("The O-46 package archive has an invalid number of entries.");
        }

        var entries = new Dictionary<string, ZipArchiveEntry>(StringComparer.OrdinalIgnoreCase);
        foreach (var entry in archive.Entries)
        {
            ValidateArchiveEntry(entry);
            if (!entries.TryAdd(entry.FullName, entry))
            {
                throw new PackageVerificationException("The O-46 package contains duplicate or case-colliding archive entries.");
            }
        }

        if (!entries.TryGetValue(ManifestEntryName, out var manifestEntry) ||
            !entries.TryGetValue(SignatureEntryName, out var signatureEntry) ||
            !string.Equals(manifestEntry.FullName, ManifestEntryName, StringComparison.Ordinal) ||
            !string.Equals(signatureEntry.FullName, SignatureEntryName, StringComparison.Ordinal))
        {
            throw new PackageVerificationException("The canonical manifest or detached signature is missing or aliased.");
        }

        var manifestBytes = ReadEntryBounded(manifestEntry, 1024 * 1024);
        var signatureBytes = ReadEntryBounded(signatureEntry, 1024 * 1024);
        var manifest = PackageManifestCodec.ParseCanonical(manifestBytes);

        if (!string.Equals(manifest.PackageId, trustPolicy.PackageId, StringComparison.Ordinal))
        {
            throw new PackageVerificationException("The package identifier is not trusted by the independent machine policy.");
        }

        var packageVersion = Version.Parse(manifest.PackageVersion);
        if (packageVersion < trustPolicy.MinimumPackageVersion)
        {
            throw new PackageVerificationException("The O-46 package is older than the independently provisioned anti-downgrade floor.");
        }

        VerifyDetachedSignature(manifestBytes, signatureBytes, trustPolicy, out var signerSha256);
        VerifyExactArchiveFileSet(entries, manifest.Files);

        long aggregateBytes = 0;
        foreach (var expected in manifest.Files)
        {
            var entry = entries[expected.Path];
            if (entry.Length != expected.SizeBytes || entry.Length > MaximumEntryBytes)
            {
                throw new PackageVerificationException($"The signed size for package resource '{expected.Path}' does not match.");
            }

            aggregateBytes = checked(aggregateBytes + entry.Length);
            if (aggregateBytes > MaximumUncompressedBytes)
            {
                throw new PackageVerificationException("The O-46 package expands beyond the aggregate size limit.");
            }

            var actualHash = HashEntry(entry);
            if (!CryptographicOperations.FixedTimeEquals(
                    Convert.FromHexString(actualHash),
                    Convert.FromHexString(expected.Sha256)))
            {
                throw new PackageVerificationException($"The SHA-256 of package resource '{expected.Path}' does not match the signed manifest.");
            }
        }

        if (runningExecutablePath is not null)
        {
            var executable = Path.GetFullPath(runningExecutablePath);
            if (!string.Equals(Path.GetFileName(executable), "O46Maintenance.exe", StringComparison.OrdinalIgnoreCase))
            {
                throw new PackageVerificationException("The running executable is not the fixed O46Maintenance.exe entry point.");
            }

            var executableRecord = manifest.Files.Single(file => file.Path == "O46Maintenance.exe");
            var executableHash = HashFile(executable);
            if (!string.Equals(executableHash, executableRecord.Sha256, StringComparison.Ordinal))
            {
                throw new PackageVerificationException("The running executable differs from the executable covered by the detached package signature.");
            }
        }

        var installDirectory = Path.GetFullPath(Path.GetDirectoryName(runningExecutablePath ?? archiveInfo.FullName)!);
        if (runningExecutablePath is not null)
        {
            VerifyInstalledFileMirror(installDirectory, manifest.Files);
        }

        archiveStream.Position = 0;
        var packageHash = Convert.ToHexString(SHA256.HashData(archiveStream)).ToLowerInvariant();
        return new VerifiedMaintenancePackage(
            manifest.PackageId,
            manifest.PackageVersion,
            manifest.SourceCommitSha,
            signerSha256,
            packageHash,
            manifest,
            installDirectory);
    }

    private static void VerifyDetachedSignature(
        byte[] manifestBytes,
        byte[] signatureBytes,
        PackageTrustPolicy trustPolicy,
        out string signerSha256)
    {
        var cms = new SignedCms(new ContentInfo(manifestBytes), detached: true);
        cms.Decode(signatureBytes);

        if (!cms.Detached || cms.SignerInfos.Count != 1)
        {
            throw new PackageVerificationException("The package signature must be one detached CMS signer over the exact manifest bytes.");
        }

        var signerInfo = cms.SignerInfos[0];
        if (!string.Equals(signerInfo.DigestAlgorithm.Value, Sha256Oid, StringComparison.Ordinal))
        {
            throw new PackageVerificationException("The detached manifest signature must use SHA-256.");
        }

        if (signerInfo.SignatureAlgorithm.Value is not (
            "1.2.840.113549.1.1.1" or
            "1.2.840.113549.1.1.11" or
            "1.2.840.113549.1.1.10"))
        {
            throw new PackageVerificationException("The detached manifest signature algorithm is not in the approved SHA-256 allow-list.");
        }

        cms.CheckSignature(verifySignatureOnly: true);
        var signer = signerInfo.Certificate
            ?? throw new PackageVerificationException("The detached signature does not contain its signer certificate.");

        signerSha256 = CertificateFingerprint.Sha256(signer);
        if (!trustPolicy.AllowedSignerSha256.Contains(signerSha256))
        {
            throw new PackageVerificationException("The signer certificate is not in the independently provisioned signer allow-list.");
        }

        var basicConstraints = signer.Extensions.OfType<X509BasicConstraintsExtension>().SingleOrDefault();
        if (basicConstraints?.CertificateAuthority == true)
        {
            throw new PackageVerificationException("A CA certificate cannot be used directly as the O-46 package signer.");
        }

        var signerKeyUsage = signer.Extensions.OfType<X509KeyUsageExtension>().SingleOrDefault();
        if (signerKeyUsage is null ||
            !signerKeyUsage.KeyUsages.HasFlag(X509KeyUsageFlags.DigitalSignature))
        {
            throw new PackageVerificationException("The package signer certificate lacks DigitalSignature KeyUsage.");
        }

        using var signerPublicKey = signer.GetRSAPublicKey();
        if (signerPublicKey is null || signerPublicKey.KeySize < 3072)
        {
            throw new PackageVerificationException("The package signer must use an RSA public key of at least 3072 bits.");
        }

        var eku = signer.Extensions.OfType<X509EnhancedKeyUsageExtension>().SingleOrDefault();
        if (eku is null || !eku.EnhancedKeyUsages.Cast<System.Security.Cryptography.Oid>()
                .Any(oid => string.Equals(oid.Value, CodeSigningEkuOid, StringComparison.Ordinal)))
        {
            throw new PackageVerificationException("The package signer certificate lacks the Code Signing EKU.");
        }

        var now = DateTime.UtcNow;
        if (now < signer.NotBefore.ToUniversalTime() || now >= signer.NotAfter.ToUniversalTime())
        {
            throw new PackageVerificationException("The package signer certificate is not currently valid.");
        }

        using var chain = new X509Chain();
        chain.ChainPolicy.TrustMode = X509ChainTrustMode.CustomRootTrust;
        chain.ChainPolicy.CustomTrustStore.Add(trustPolicy.RootCertificate);
        chain.ChainPolicy.RevocationMode = trustPolicy.RevocationMode;
        chain.ChainPolicy.RevocationFlag = X509RevocationFlag.ExcludeRoot;
        chain.ChainPolicy.VerificationFlags = X509VerificationFlags.NoFlag;
        chain.ChainPolicy.VerificationTime = now;
        chain.ChainPolicy.UrlRetrievalTimeout = TimeSpan.FromSeconds(10);
        chain.ChainPolicy.DisableCertificateDownloads = true;
        chain.ChainPolicy.ApplicationPolicy.Add(new System.Security.Cryptography.Oid(CodeSigningEkuOid));

        foreach (var certificate in cms.Certificates.Cast<X509Certificate2>())
        {
            if (!string.Equals(
                    CertificateFingerprint.Sha256(certificate),
                    signerSha256, StringComparison.Ordinal))
            {
                chain.ChainPolicy.ExtraStore.Add(certificate);
            }
        }

        if (!chain.Build(signer))
        {
            var statuses = string.Join(",", chain.ChainStatus.Select(status => status.Status.ToString()).Distinct());
            throw new PackageVerificationException(
                $"The signer certificate chain is not trusted, valid and non-revoked under the independent machine policy ({statuses}).");
        }
    }

    private static void VerifyExactArchiveFileSet(
        IReadOnlyDictionary<string, ZipArchiveEntry> entries,
        IReadOnlyList<MaintenancePackageFile> files)
    {
        var expectedNames = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            ManifestEntryName,
            SignatureEntryName
        };
        foreach (var file in files)
        {
            expectedNames.Add(file.Path);
        }

        if (entries.Count != expectedNames.Count || entries.Keys.Any(name => !expectedNames.Contains(name)))
        {
            throw new PackageVerificationException("The O-46 package contains missing, unexpected or unlisted files.");
        }

        foreach (var expected in expectedNames)
        {
            if (!entries.ContainsKey(expected))
            {
                throw new PackageVerificationException("The O-46 package is missing a signed file.");
            }
        }
    }


    private static void VerifyInstalledFileMirror(
        string installDirectory,
        IReadOnlyList<MaintenancePackageFile> files)
    {
        var root = new DirectoryInfo(installDirectory);
        if (!root.Exists || (root.Attributes & FileAttributes.ReparsePoint) != 0)
        {
            throw new PackageVerificationException("The O-46 installation directory is missing or is a reparse point.");
        }

        var expectedDirectories = new HashSet<string>(new[] { "sql" }, StringComparer.OrdinalIgnoreCase);
        var actualDirectories = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var directory in EnumerateInstalledDirectories(root))
        {
            var relativeDirectory = Path.GetRelativePath(root.FullName, directory.FullName)
                .Replace(Path.DirectorySeparatorChar, '/');
            PackageManifestCodec.ValidateRelativePath(relativeDirectory);
            if (!actualDirectories.Add(relativeDirectory) || !expectedDirectories.Contains(relativeDirectory))
            {
                throw new PackageVerificationException("The installed O-46 directory contains an unexpected or duplicate directory.");
            }
        }

        if (!actualDirectories.SetEquals(expectedDirectories))
        {
            throw new PackageVerificationException("The installed O-46 directory structure differs from the signed package layout.");
        }

        var expected = new HashSet<string>(files.Select(file => file.Path), StringComparer.OrdinalIgnoreCase);
        var actual = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var file in EnumerateInstalledFiles(root))
        {
            var relative = Path.GetRelativePath(root.FullName, file.FullName)
                .Replace(Path.DirectorySeparatorChar, '/');
            if (string.Equals(relative, "O46-Maintenance.package.zip", StringComparison.OrdinalIgnoreCase))
            {
                continue;
            }

            PackageManifestCodec.ValidateRelativePath(relative);
            if (!actual.Add(relative) || !expected.Contains(relative))
            {
                throw new PackageVerificationException("The installed O-46 directory contains a duplicate or unexpected file.");
            }
        }

        if (!actual.SetEquals(expected))
        {
            throw new PackageVerificationException("The installed O-46 files do not exactly match the signed package allow-list.");
        }

        foreach (var expectedFile in files)
        {
            var fullPath = Path.GetFullPath(Path.Combine(root.FullName,
                expectedFile.Path.Replace('/', Path.DirectorySeparatorChar)));
            if (!fullPath.StartsWith(root.FullName + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase))
            {
                throw new PackageVerificationException("An installed package path escapes the fixed installation directory.");
            }

            var info = new FileInfo(fullPath);
            if (!info.Exists || (info.Attributes & FileAttributes.ReparsePoint) != 0 ||
                info.Length != expectedFile.SizeBytes || info.Length > MaximumEntryBytes)
            {
                throw new PackageVerificationException($"Installed package resource '{expectedFile.Path}' is missing or has an invalid type/size.");
            }

            if (!string.Equals(HashFile(fullPath), expectedFile.Sha256, StringComparison.Ordinal))
            {
                throw new PackageVerificationException($"Installed package resource '{expectedFile.Path}' differs from its signed hash.");
            }
        }
    }

    private static IEnumerable<DirectoryInfo> EnumerateInstalledDirectories(DirectoryInfo directory)
    {
        foreach (var childDirectory in directory.EnumerateDirectories())
        {
            if ((childDirectory.Attributes & FileAttributes.ReparsePoint) != 0)
            {
                throw new PackageVerificationException("Reparse-point directories are not permitted in the O-46 installation.");
            }

            yield return childDirectory;
            foreach (var nested in EnumerateInstalledDirectories(childDirectory))
            {
                yield return nested;
            }
        }
    }

    private static IEnumerable<FileInfo> EnumerateInstalledFiles(DirectoryInfo directory)
    {
        foreach (var childDirectory in directory.EnumerateDirectories())
        {
            if ((childDirectory.Attributes & FileAttributes.ReparsePoint) != 0)
            {
                throw new PackageVerificationException("Reparse-point directories are not permitted in the O-46 installation.");
            }

            foreach (var nested in EnumerateInstalledFiles(childDirectory))
            {
                yield return nested;
            }
        }

        foreach (var file in directory.EnumerateFiles())
        {
            if ((file.Attributes & FileAttributes.ReparsePoint) != 0)
            {
                throw new PackageVerificationException("Reparse-point files are not permitted in the O-46 installation.");
            }

            yield return file;
        }
    }

    private static void ValidateArchiveEntry(ZipArchiveEntry entry)
    {
        if (entry.FullName.EndsWith('/') ||
            entry.FullName.Contains('\\'))
        {
            throw new PackageVerificationException("Directory records and backslash paths are not permitted in the O-46 package.");
        }

        PackageManifestCodec.ValidateRelativePath(entry.FullName);

        var unixMode = (entry.ExternalAttributes >> 16) & 0xF000;
        if (unixMode == 0xA000 || (entry.ExternalAttributes & (int)FileAttributes.ReparsePoint) != 0)
        {
            throw new PackageVerificationException("Symbolic links and reparse-point entries are not permitted in the O-46 package.");
        }

        if (entry.Length < 0 || entry.Length > MaximumEntryBytes ||
            (entry.Length > 0 && entry.CompressedLength == 0) ||
            (entry.CompressedLength > 0 && entry.Length > entry.CompressedLength * 500L))
        {
            throw new PackageVerificationException("A package entry exceeds a bounded size or compression-ratio limit.");
        }
    }

    private static byte[] ReadEntryBounded(ZipArchiveEntry entry, int maximumBytes)
    {
        if (entry.Length > maximumBytes)
        {
            throw new PackageVerificationException("A package metadata entry exceeds its permitted size.");
        }

        using var input = entry.Open();
        using var output = new MemoryStream((int)entry.Length);
        CopyBounded(input, output, maximumBytes);
        if (output.Length != entry.Length)
        {
            throw new PackageVerificationException("A package metadata entry expanded to an unexpected length.");
        }

        return output.ToArray();
    }

    private static string HashEntry(ZipArchiveEntry entry)
    {
        using var input = entry.Open();
        using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        var buffer = new byte[64 * 1024];
        long readTotal = 0;
        int read;
        while ((read = input.Read(buffer, 0, buffer.Length)) > 0)
        {
            readTotal += read;
            if (readTotal > MaximumEntryBytes || readTotal > entry.Length)
            {
                throw new PackageVerificationException("A package entry expanded beyond its declared length.");
            }

            hash.AppendData(buffer, 0, read);
        }

        if (readTotal != entry.Length)
        {
            throw new PackageVerificationException("A package entry was truncated during hash verification.");
        }

        return Convert.ToHexString(hash.GetHashAndReset()).ToLowerInvariant();
    }

    private static void CopyBounded(Stream input, Stream output, int maximumBytes)
    {
        var buffer = new byte[16 * 1024];
        int read;
        while ((read = input.Read(buffer, 0, buffer.Length)) > 0)
        {
            if (output.Length + read > maximumBytes)
            {
                throw new PackageVerificationException("A package metadata entry expanded beyond its permitted limit.");
            }

            output.Write(buffer, 0, read);
        }
    }

    private static string HashFile(string path)
    {
        var info = new FileInfo(path);
        if (!info.Exists || (info.Attributes & FileAttributes.ReparsePoint) != 0 || info.Length > MaximumEntryBytes)
        {
            throw new PackageVerificationException("The running executable is missing, linked or exceeds the permitted size.");
        }

        using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read,
            bufferSize: 64 * 1024, FileOptions.SequentialScan);
        return Convert.ToHexString(SHA256.HashData(stream)).ToLowerInvariant();
    }
}
