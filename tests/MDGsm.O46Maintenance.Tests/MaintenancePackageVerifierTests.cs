using System.IO.Compression;
using System.Security.Cryptography;
using System.Security.Cryptography.Pkcs;
using System.Security.Cryptography.X509Certificates;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using MDGsm.O46Maintenance;
using Xunit;

namespace MDGsm.O46Maintenance.Tests;

public sealed class MaintenancePackageVerifierTests
{
    [Fact]
    public void ValidDetachedCmsPackage_IsAcceptedUnderIndependentCustomTrustAnchor()
    {
        using var fixture = new PackageFixture();
        var verifier = fixture.CreateVerifier();

        var verified = verifier.Verify(fixture.ArchivePath, fixture.ExecutablePath);

        Assert.Equal(PackageManifestCodec.PackageId, verified.PackageId);
        Assert.Equal("1.0.0", verified.PackageVersion);
        Assert.Equal(fixture.SourceCommit, verified.SourceCommitSha);
        Assert.Equal(CertificateFingerprint.Sha256(fixture.SignerCertificate), verified.SignerCertificateSha256);
        Assert.Matches("^[0-9a-f]{64}$", verified.PackageSha256);
    }

    [Fact]
    public void Rsa2048Signer_IsRejectedEvenWhenSignatureAndTrustChainAreValid()
    {
        using var fixture = new PackageFixture(signerKeySize: 2048);

        Assert.Throws<PackageVerificationException>(() =>
            fixture.CreateVerifier().Verify(fixture.ArchivePath, fixture.ExecutablePath));
    }

    [Fact]
    public void AlteredSqlResource_IsRejectedBeforeOperationExecution()
    {
        using var fixture = new PackageFixture();
        fixture.RebuildArchive((entries, files) =>
        {
            var path = "sql/o46-provision.sql";
            files[path] = Encoding.UTF8.GetBytes("-- attacker modified the signed SQL resource\n");
        });

        Assert.Throws<PackageVerificationException>(() =>
            fixture.CreateVerifier().Verify(fixture.ArchivePath, fixture.ExecutablePath));
    }

    [Fact]
    public void UnexpectedArchiveEntry_IsRejected()
    {
        using var fixture = new PackageFixture();
        fixture.RebuildArchive((entries, files) => entries.Add(("extra/payload.txt", Encoding.UTF8.GetBytes("unexpected"))));

        Assert.Throws<PackageVerificationException>(() =>
            fixture.CreateVerifier().Verify(fixture.ArchivePath, fixture.ExecutablePath));
    }

    [Fact]
    public void CaseCollidingDuplicateArchiveEntry_IsRejected()
    {
        using var fixture = new PackageFixture();
        fixture.RebuildArchive((entries, files) =>
            entries.Add(("SQL/o46-provision.sql", files["sql/o46-provision.sql"])));

        Assert.Throws<PackageVerificationException>(() =>
            fixture.CreateVerifier().Verify(fixture.ArchivePath, fixture.ExecutablePath));
    }

    [Fact]
    public void TamperedDetachedSignature_IsRejected()
    {
        using var fixture = new PackageFixture();
        fixture.RebuildArchive((entries, files) =>
        {
            var signature = entries.Single(entry => entry.Path == "manifest.p7s").Bytes.ToArray();
            signature[^1] ^= 0x80;
            entries.RemoveAll(entry => entry.Path == "manifest.p7s");
            entries.Add(("manifest.p7s", signature));
        }, reSign: false);

        Assert.Throws<PackageVerificationException>(() =>
            fixture.CreateVerifier().Verify(fixture.ArchivePath, fixture.ExecutablePath));
    }

    [Fact]
    public void UnknownSigner_IsRejectedEvenWhenCmsSignatureIsCryptographicallyValid()
    {
        using var fixture = new PackageFixture();
        var wrongPin = new string('0', 64);
        var verifier = fixture.CreateVerifier(allowedSignerSha256: new HashSet<string>(StringComparer.Ordinal) { wrongPin });

        Assert.Throws<PackageVerificationException>(() =>
            verifier.Verify(fixture.ArchivePath, fixture.ExecutablePath));
    }

    [Fact]
    public void DowngradeBelowIndependentMachineFloor_IsRejected()
    {
        using var fixture = new PackageFixture();
        var verifier = fixture.CreateVerifier(minimumVersion: new Version(1, 0, 1));

        Assert.Throws<PackageVerificationException>(() =>
            verifier.Verify(fixture.ArchivePath, fixture.ExecutablePath));
    }

    [Fact]
    public void NonCanonicalManifest_IsRejectedEvenWhenItHasAValidSignature()
    {
        using var fixture = new PackageFixture();
        fixture.RebuildArchive((entries, files) => { }, useIndentedManifest: true);

        Assert.Throws<PackageVerificationException>(() =>
            fixture.CreateVerifier().Verify(fixture.ArchivePath, fixture.ExecutablePath));
    }

    [Fact]
    public void UnexpectedInstalledFile_IsRejected()
    {
        using var fixture = new PackageFixture();
        File.WriteAllText(Path.Combine(fixture.RootDirectory, "unexpected.txt"), "not in package");

        Assert.Throws<PackageVerificationException>(() =>
            fixture.CreateVerifier().Verify(fixture.ArchivePath, fixture.ExecutablePath));
    }

    [Fact]
    public void UnexpectedEmptyInstalledDirectory_IsRejected()
    {
        using var fixture = new PackageFixture();
        Directory.CreateDirectory(Path.Combine(fixture.RootDirectory, "unexpected-empty"));

        Assert.Throws<PackageVerificationException>(() =>
            fixture.CreateVerifier().Verify(fixture.ArchivePath, fixture.ExecutablePath));
    }

    [Fact]
    public void ModifiedInstalledExecutable_IsRejectedAgainstSignedArchiveHash()
    {
        using var fixture = new PackageFixture();
        File.WriteAllBytes(fixture.ExecutablePath, [9, 8, 7, 6, 5, 4]);

        Assert.Throws<PackageVerificationException>(() =>
            fixture.CreateVerifier().Verify(fixture.ArchivePath, fixture.ExecutablePath));
    }

    [Fact]
    public void ExpiredSignerCertificate_IsRejected()
    {
        using var fixture = new PackageFixture(expiredSigner: true);
        Assert.Throws<PackageVerificationException>(() =>
            fixture.CreateVerifier().Verify(fixture.ArchivePath, fixture.ExecutablePath));
    }

    [Fact]
    public void MissingOnlineRevocationEvidence_IsRejectedFailClosed()
    {
        using var fixture = new PackageFixture();
        var verifier = new MaintenancePackageVerifier(new StaticTrustProvider(
            fixture.RootCertificate,
            new HashSet<string>(StringComparer.Ordinal)
            {
                CertificateFingerprint.Sha256(fixture.SignerCertificate)
            },
            new Version(1, 0, 0),
            X509RevocationMode.Online));

        Assert.Throws<PackageVerificationException>(() =>
            verifier.Verify(fixture.ArchivePath, fixture.ExecutablePath));
    }

    [Fact]
    public void WrongIndependentRoot_IsRejected()
    {
        using var fixture = new PackageFixture();
        using var unrelatedRoot = PackageFixture.CreateRootCertificate();

        var verifier = fixture.CreateVerifier(rootCertificate: unrelatedRoot);
        Assert.Throws<PackageVerificationException>(() =>
            verifier.Verify(fixture.ArchivePath, fixture.ExecutablePath));
    }

    [Fact]
    public void TrustPolicyAcl_AcceptsOnlySystemAndAdministratorsFullControl()
    {
        var security = CreateApprovedTrustAcl();

        WindowsRegistryTrustPolicyProvider.ValidateRegistrySecurity(security);
    }

    [Fact]
    public void TrustPolicyAcl_RejectsInheritedPermissions()
    {
        var security = new RegistrySecurity();
        security.SetAccessRuleProtection(false, true);

        Assert.Throws<PackageVerificationException>(() => WindowsRegistryTrustPolicyProvider.ValidateRegistrySecurity(security));
    }

    [Fact]
    public void TrustPolicyAcl_RejectsAdditionalPrincipal()
    {
        var security = CreateApprovedTrustAcl();
        security.AddAccessRule(new RegistryAccessRule(
            new SecurityIdentifier("S-1-5-21-111-222-333-1001"),
            RegistryRights.FullControl,
            InheritanceFlags.ContainerInherit,
            PropagationFlags.None,
            AccessControlType.Allow));

        Assert.Throws<PackageVerificationException>(() => WindowsRegistryTrustPolicyProvider.ValidateRegistrySecurity(security));
    }

    [Fact]
    public void TrustPolicyAcl_RejectsReadOnlyOrDenyRules()
    {
        var readOnly = new RegistrySecurity();
        readOnly.SetAccessRuleProtection(true, false);
        readOnly.AddAccessRule(new RegistryAccessRule(
            new SecurityIdentifier("S-1-5-18"),
            RegistryRights.ReadKey,
            InheritanceFlags.ContainerInherit,
            PropagationFlags.None,
            AccessControlType.Allow));
        readOnly.AddAccessRule(new RegistryAccessRule(
            new SecurityIdentifier("S-1-5-32-544"),
            RegistryRights.FullControl,
            InheritanceFlags.ContainerInherit,
            PropagationFlags.None,
            AccessControlType.Allow));

        Assert.Throws<PackageVerificationException>(() => WindowsRegistryTrustPolicyProvider.ValidateRegistrySecurity(readOnly));

        var denied = CreateApprovedTrustAcl();
        denied.AddAccessRule(new RegistryAccessRule(
            new SecurityIdentifier("S-1-5-18"),
            RegistryRights.ReadKey,
            InheritanceFlags.ContainerInherit,
            PropagationFlags.None,
            AccessControlType.Deny));

        Assert.Throws<PackageVerificationException>(() => WindowsRegistryTrustPolicyProvider.ValidateRegistrySecurity(denied));
    }

    private static RegistrySecurity CreateApprovedTrustAcl()
    {
        var security = new RegistrySecurity();
        security.SetAccessRuleProtection(true, false);
        security.AddAccessRule(new RegistryAccessRule(
            new SecurityIdentifier("S-1-5-18"),
            RegistryRights.FullControl,
            InheritanceFlags.ContainerInherit,
            PropagationFlags.None,
            AccessControlType.Allow));
        security.AddAccessRule(new RegistryAccessRule(
            new SecurityIdentifier("S-1-5-32-544"),
            RegistryRights.FullControl,
            InheritanceFlags.ContainerInherit,
            PropagationFlags.None,
            AccessControlType.Allow));
        return security;
    }

    [Fact]
    public void TrustPolicyAcl_AllowsReadOnlyForExactReleaseSigner()
    {
        const string releaseSignerSid = "S-1-5-21-111-222-333-1001";
        var security = CreateApprovedTrustAcl();
        security.AddAccessRule(new RegistryAccessRule(
            new SecurityIdentifier(releaseSignerSid),
            RegistryRights.ReadKey,
            InheritanceFlags.ContainerInherit,
            PropagationFlags.None,
            AccessControlType.Allow));

        WindowsRegistryTrustPolicyProvider.ValidateRegistrySecurity(security, releaseSignerSid);
    }

    [Fact]
    public void TrustPolicyAcl_RejectsReleaseSignerWriteAccess()
    {
        const string releaseSignerSid = "S-1-5-21-111-222-333-1001";
        var security = CreateApprovedTrustAcl();
        security.AddAccessRule(new RegistryAccessRule(
            new SecurityIdentifier(releaseSignerSid),
            RegistryRights.FullControl,
            InheritanceFlags.ContainerInherit,
            PropagationFlags.None,
            AccessControlType.Allow));

        Assert.Throws<PackageVerificationException>(() =>
            WindowsRegistryTrustPolicyProvider.ValidateRegistrySecurity(security, releaseSignerSid));
    }

    [Fact]
    public void TrustPolicyAcl_RejectsReadOnlyAccessForUnboundOrDifferentSigner()
    {
        const string configuredSignerSid = "S-1-5-21-111-222-333-1001";
        const string otherSignerSid = "S-1-5-21-111-222-333-1002";
        var security = CreateApprovedTrustAcl();
        security.AddAccessRule(new RegistryAccessRule(
            new SecurityIdentifier(configuredSignerSid),
            RegistryRights.ReadKey,
            InheritanceFlags.ContainerInherit,
            PropagationFlags.None,
            AccessControlType.Allow));

        Assert.Throws<PackageVerificationException>(() =>
            WindowsRegistryTrustPolicyProvider.ValidateRegistrySecurity(security));
        Assert.Throws<PackageVerificationException>(() =>
            WindowsRegistryTrustPolicyProvider.ValidateRegistrySecurity(security, otherSignerSid));
    }

    [Theory]
    [InlineData("S-1-1-0")]
    [InlineData("S-1-5-7")]
    [InlineData("S-1-5-2")]
    [InlineData("S-1-5-4")]
    [InlineData("S-1-5-6")]
    [InlineData("S-1-5-11")]
    [InlineData("S-1-5-18")]
    [InlineData("S-1-5-19")]
    [InlineData("S-1-5-20")]
    [InlineData("S-1-5-32-544")]
    [InlineData("S-1-5-32-545")]
    [InlineData("S-1-5-32-546")]
    public void TrustPolicyAcl_RejectsBroadOrServiceReleaseSignerSid(string releaseSignerSid)
    {
        var security = CreateApprovedTrustAcl();
        security.AddAccessRule(new RegistryAccessRule(
            new SecurityIdentifier(releaseSignerSid),
            RegistryRights.ReadKey,
            InheritanceFlags.ContainerInherit,
            PropagationFlags.None,
            AccessControlType.Allow));

        Assert.Throws<PackageVerificationException>(() =>
            WindowsRegistryTrustPolicyProvider.ValidateRegistrySecurity(security, releaseSignerSid));
    }

    [Theory]
    [InlineData("S-1-5-6")]
    [InlineData("S-1-5-19")]
    [InlineData("S-1-5-20")]
    public void CngSignerKeyAcl_RejectsServiceClassSids(string signerSid)
    {
        var descriptor = new RawSecurityDescriptor(
            $"O:{signerSid}D:P(A;;GA;;;SY)(A;;GA;;;{signerSid})");

        Assert.Throws<PackageVerificationException>(() =>
            CngKeySecurity.ValidateSecurityDescriptor(descriptor, signerSid));
    }

    [Fact]
    public void CngSignerKeyAcl_AcceptsOnlySystemAndExactSigningIdentity()
    {
        const string signerSid = "S-1-5-21-111-222-333-1001";
        var descriptor = new RawSecurityDescriptor(
            $"O:{signerSid}D:P(A;;GA;;;SY)(A;;GA;;;{signerSid})");

        CngKeySecurity.ValidateSecurityDescriptor(descriptor, signerSid);
    }

    [Fact]
    public void CngSignerKeyAcl_RejectsAdministratorsAndAdditionalPrincipals()
    {
        const string signerSid = "S-1-5-21-111-222-333-1001";
        var descriptor = new RawSecurityDescriptor(
            $"O:{signerSid}D:P(A;;GA;;;SY)(A;;GA;;;{signerSid})(A;;GA;;;BA)");

        Assert.Throws<PackageVerificationException>(() =>
            CngKeySecurity.ValidateSecurityDescriptor(descriptor, signerSid));
    }

    [Fact]
    public void CngSignerKeyAcl_RejectsUnprotectedDacl()
    {
        const string signerSid = "S-1-5-21-111-222-333-1001";
        var descriptor = new RawSecurityDescriptor(
            $"O:{signerSid}D:(A;;GA;;;SY)(A;;GA;;;{signerSid})");

        Assert.Throws<PackageVerificationException>(() =>
            CngKeySecurity.ValidateSecurityDescriptor(descriptor, signerSid));
    }

    [Fact]
    public void CngSignerKeyAcl_RejectsNonFullControlAndDenyEntries()
    {
        const string signerSid = "S-1-5-21-111-222-333-1001";
        var readOnly = new RawSecurityDescriptor(
            $"O:{signerSid}D:P(A;;GA;;;SY)(A;;GR;;;{signerSid})");
        Assert.Throws<PackageVerificationException>(() =>
            CngKeySecurity.ValidateSecurityDescriptor(readOnly, signerSid));

        var denied = new RawSecurityDescriptor(
            $"O:{signerSid}D:P(A;;GA;;;SY)(A;;GA;;;{signerSid})(D;;GA;;;{signerSid})");
        Assert.Throws<PackageVerificationException>(() =>
            CngKeySecurity.ValidateSecurityDescriptor(denied, signerSid));
    }

    [Fact]
    public void CngSignerKeyAcl_RejectsWrongOwnerAndBroadSignerSid()
    {
        const string signerSid = "S-1-5-21-111-222-333-1001";
        const string differentOwnerSid = "S-1-5-21-111-222-333-1002";
        var wrongOwner = new RawSecurityDescriptor(
            $"O:{differentOwnerSid}D:P(A;;GA;;;SY)(A;;GA;;;{signerSid})");
        Assert.Throws<PackageVerificationException>(() =>
            CngKeySecurity.ValidateSecurityDescriptor(wrongOwner, signerSid));

        var validDescriptor = new RawSecurityDescriptor(
            $"O:{signerSid}D:P(A;;GA;;;SY)(A;;GA;;;{signerSid})");
        Assert.Throws<PackageVerificationException>(() =>
            CngKeySecurity.ValidateSecurityDescriptor(validDescriptor, "S-1-5-32-544"));
    }

    [Fact]
    public void SignedManifest_DeclaresSupportedWindows10Windows11AndServerBuilds()
    {
        using var fixture = new PackageFixture();
        var verified = fixture.CreateVerifier().Verify(fixture.ArchivePath, fixture.ExecutablePath);

        Assert.Equal(19045, verified.Manifest.MinimumWindowsBuild);
        Assert.Equal(new[] { 19045, 20348, 22000, 22621, 22631, 26100, 26200 },
            verified.Manifest.SupportedWindowsBuilds);
    }

    [Fact]
    public void NullFilesCollection_IsRejectedAsInvalidManifest()
    {
        var manifest = new MaintenancePackageManifest
        {
            ManifestVersion = PackageManifestCodec.ManifestVersion,
            PackageId = PackageManifestCodec.PackageId,
            Files = null!
        };

        Assert.Throws<PackageVerificationException>(() => PackageManifestCodec.Validate(manifest));
    }

    [Fact]
    public void NullOperationAllowList_IsRejectedAsInvalidManifest()
    {
        var manifest = new MaintenancePackageManifest
        {
            ManifestVersion = PackageManifestCodec.ManifestVersion,
            PackageId = PackageManifestCodec.PackageId,
            Operations = null!
        };

        Assert.Throws<PackageVerificationException>(() => PackageManifestCodec.Validate(manifest));
    }

    [Theory]
    [InlineData("../outside.sql")]
    [InlineData("sql/../../outside.sql")]
    [InlineData("/absolute.sql")]
    [InlineData("C:/absolute.sql")]
    [InlineData("sql\\outside.sql")]
    [InlineData("sql//double-separator.sql")]
    [InlineData("sql/CON.txt")]
    public void UnsafeRelativePaths_AreRejected(string path)
    {
        Assert.Throws<PackageVerificationException>(() => PackageManifestCodec.ValidateRelativePath(path));
    }

    private sealed class PackageFixture : IDisposable
    {
        private readonly RSA _rootKey;
        private readonly RSA _signerKey;
        private readonly X509Certificate2 _rootCertificate;
        private readonly X509Certificate2 _signerCertificate;
        private Dictionary<string, byte[]> _files;

        internal PackageFixture(bool expiredSigner = false, int signerKeySize = 3072)
        {
            RootDirectory = Path.Combine(Path.GetTempPath(), "o46-package-tests", Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(RootDirectory);
            ArchivePath = Path.Combine(RootDirectory, "O46-Maintenance.package.zip");
            ExecutablePath = Path.Combine(RootDirectory, "O46Maintenance.exe");

            _rootKey = RSA.Create(2048);
            _rootCertificate = CreateRootCertificate(_rootKey);

            _signerKey = RSA.Create(signerKeySize);
            _signerCertificate = CreateSignerCertificate(_rootCertificate, _signerKey, expiredSigner);
            SourceCommit = new string('a', 40);

            _files = CreateFixedFiles();
            foreach (var file in _files)
            {
                var fullPath = Path.Combine(RootDirectory, file.Key.Replace('/', Path.DirectorySeparatorChar));
                Directory.CreateDirectory(Path.GetDirectoryName(fullPath)!);
                File.WriteAllBytes(fullPath, file.Value);
            }

            RebuildArchive((entries, files) => { });
        }

        internal string RootDirectory { get; }
        internal string ArchivePath { get; }
        internal string ExecutablePath { get; }
        internal string SourceCommit { get; }
        internal X509Certificate2 RootCertificate => _rootCertificate;
        internal X509Certificate2 SignerCertificate => _signerCertificate;

        internal MaintenancePackageVerifier CreateVerifier(
            IReadOnlySet<string>? allowedSignerSha256 = null,
            Version? minimumVersion = null,
            X509Certificate2? rootCertificate = null)
        {
            var root = rootCertificate ?? _rootCertificate;
            var signerPin = CertificateFingerprint.Sha256(_signerCertificate);
            var allowed = allowedSignerSha256 ?? new HashSet<string>(StringComparer.Ordinal) { signerPin };
            var provider = new StaticTrustProvider(root, allowed,
                minimumVersion ?? new Version(1, 0, 0), X509RevocationMode.NoCheck);
            return new MaintenancePackageVerifier(provider);
        }

        internal void RebuildArchive(
            Action<List<(string Path, byte[] Bytes)>, Dictionary<string, byte[]>> mutate,
            bool reSign = true,
            bool useIndentedManifest = false)
        {
            var files = _files.ToDictionary(pair => pair.Key, pair => pair.Value.ToArray(), StringComparer.Ordinal);
            var manifest = CreateManifest(files);
            byte[] manifestBytes;
            if (useIndentedManifest)
            {
                manifestBytes = System.Text.Json.JsonSerializer.SerializeToUtf8Bytes(
                    manifest, new System.Text.Json.JsonSerializerOptions { WriteIndented = true });
            }
            else
            {
                manifestBytes = PackageManifestCodec.SerializeCanonical(manifest);
            }

            var signatureBytes = Sign(manifestBytes);
            var entries = new List<(string Path, byte[] Bytes)>
            {
                ("manifest.json", manifestBytes),
                ("manifest.p7s", signatureBytes)
            };
            entries.AddRange(files.Select(pair => (pair.Key, pair.Value)));
            mutate(entries, files);

            if (reSign && !useIndentedManifest)
            {
                var currentManifest = CreateManifest(files);
                manifestBytes = PackageManifestCodec.SerializeCanonical(currentManifest);
                signatureBytes = Sign(manifestBytes);
                entries.RemoveAll(entry => entry.Path is "manifest.json" or "manifest.p7s");
                entries.Insert(0, ("manifest.p7s", signatureBytes));
                entries.Insert(0, ("manifest.json", manifestBytes));
            }

            using var stream = new FileStream(ArchivePath, FileMode.Create, FileAccess.Write, FileShare.None);
            using var archive = new ZipArchive(stream, ZipArchiveMode.Create);
            foreach (var entry in entries)
            {
                var zipEntry = archive.CreateEntry(entry.Path, CompressionLevel.Optimal);
                using var output = zipEntry.Open();
                output.Write(entry.Bytes);
            }
        }

        private Dictionary<string, byte[]> CreateFixedFiles()
        {
            var files = new Dictionary<string, byte[]>(StringComparer.Ordinal);
            foreach (var path in PackageManifestCodec.RequiredFiles)
            {
                files[path] = path == "O46Maintenance.exe"
                    ? [1, 2, 3, 4, 5, 6, 7, 8]
                    : Encoding.UTF8.GetBytes($"-- signed test resource: {path}\nSELECT 1;\n");
            }

            return files;
        }

        private MaintenancePackageManifest CreateManifest(IReadOnlyDictionary<string, byte[]> files) =>
            new()
            {
                ManifestVersion = PackageManifestCodec.ManifestVersion,
                PackageId = PackageManifestCodec.PackageId,
                PackageVersion = "1.0.0",
                CreatedUtc = DateTimeOffset.UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", System.Globalization.CultureInfo.InvariantCulture),
                SourceCommitSha = SourceCommit,
                BuildProvenance = "https://github.com/Md-gsm/MD-Gsm1/actions/runs/48000000000",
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
                Files = PackageManifestCodec.RequiredFiles.Select(path => new MaintenancePackageFile
                {
                    Path = path,
                    SizeBytes = files[path].LongLength,
                    Sha256 = Convert.ToHexString(SHA256.HashData(files[path])).ToLowerInvariant()
                }).ToArray(),
                ReleaseNotes = "Disposable CI package fixture. Not a production release."
            };

        private byte[] Sign(byte[] manifestBytes)
        {
            var cms = new SignedCms(new ContentInfo(manifestBytes), detached: true);
            var signer = new CmsSigner(SubjectIdentifierType.IssuerAndSerialNumber, _signerCertificate)
            {
                DigestAlgorithm = new System.Security.Cryptography.Oid("2.16.840.1.101.3.4.2.1"),
                IncludeOption = X509IncludeOption.EndCertOnly
            };
            cms.ComputeSignature(signer);
            return cms.Encode();
        }

        internal static X509Certificate2 CreateRootCertificate()
        {
            using var key = RSA.Create(2048);
            return CreateRootCertificate(key);
        }

        internal static X509Certificate2 CreateRootCertificate(RSA key)
        {
            var now = DateTimeOffset.UtcNow;
            var request = new CertificateRequest(
                "CN=O46 Isolated Test Root",
                key,
                HashAlgorithmName.SHA256,
                RSASignaturePadding.Pkcs1);
            request.CertificateExtensions.Add(new X509BasicConstraintsExtension(true, false, 0, true));
            request.CertificateExtensions.Add(new X509KeyUsageExtension(
                X509KeyUsageFlags.KeyCertSign | X509KeyUsageFlags.CrlSign, critical: true));
            request.CertificateExtensions.Add(new X509SubjectKeyIdentifierExtension(request.PublicKey, false));
            return request.CreateSelfSigned(now.AddDays(-30), now.AddDays(30));
        }

        private static X509Certificate2 CreateSignerCertificate(
            X509Certificate2 root,
            RSA signerKey,
            bool expired)
        {
            var now = DateTimeOffset.UtcNow;
            var request = new CertificateRequest(
                "CN=O46 Isolated Test Package Signer",
                signerKey,
                HashAlgorithmName.SHA256,
                RSASignaturePadding.Pkcs1);
            request.CertificateExtensions.Add(new X509BasicConstraintsExtension(false, false, 0, true));
            request.CertificateExtensions.Add(new X509KeyUsageExtension(X509KeyUsageFlags.DigitalSignature, critical: true));
            var usages = new OidCollection { new("1.3.6.1.5.5.7.3.3") };
            request.CertificateExtensions.Add(new X509EnhancedKeyUsageExtension(usages, critical: true));
            request.CertificateExtensions.Add(new X509SubjectKeyIdentifierExtension(request.PublicKey, false));

            var notBefore = expired ? now.AddDays(-10) : now.AddDays(-1);
            var notAfter = expired ? now.AddDays(-2) : now.AddDays(10);
            using var publicCertificate = request.Create(root, notBefore, notAfter, RandomNumberGenerator.GetBytes(16));
            return publicCertificate.CopyWithPrivateKey(signerKey);
        }

        public void Dispose()
        {
            _signerCertificate.Dispose();
            _rootCertificate.Dispose();
            _signerKey.Dispose();
            _rootKey.Dispose();
            try { Directory.Delete(RootDirectory, recursive: true); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }

    private sealed class StaticTrustProvider(
        X509Certificate2 root,
        IReadOnlySet<string> allowedSignerSha256,
        Version minimumVersion,
        X509RevocationMode revocationMode) : IPackageTrustPolicyProvider
    {
        public PackageTrustPolicy Load() =>
            new(
                PackageManifestCodec.PackageId,
                minimumVersion,
                X509CertificateLoader.LoadCertificate(root.RawData),
                allowedSignerSha256,
                revocationMode);
    }
}
