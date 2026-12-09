using System.Buffers.Binary;
using System.Runtime.Versioning;
using System.Diagnostics;
using System.IO;
using System.Text.RegularExpressions;
using System.Threading;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

[AttributeUsage(AttributeTargets.Method)]
public sealed class O46PcpHardwareFactAttribute : FactAttribute
{
    public O46PcpHardwareFactAttribute()
    {
        if (!OperatingSystem.IsWindows())
        {
            Skip = "Requires the isolated Windows TPM 2.0 hardware runner.";
            return;
        }

        if (string.IsNullOrWhiteSpace(Environment.GetEnvironmentVariable("O46_PCP_PROBE_ID")))
        {
            Skip = "Requires the isolated O-46 PCP TPM hardware harness.";
            return;
        }

        using var identity = WindowsIdentity.GetCurrent();
        var principal = new WindowsPrincipal(identity);
        if (!principal.IsInRole(WindowsBuiltInRole.Administrator))
            Skip = "The O-46 PCP/CNG hosted-runner probe requires an elevated Windows administrator token.";
    }
}

[SupportedOSPlatform("windows")]
[Trait("Category", "O46PcpHardware")]
public sealed class O46WindowsPcpHardwareProbeTests
{
    [O46PcpHardwareFact]
    public void Pcp_keys_are_usable_by_the_real_LocalService_MDGsmApi_service_sid_after_restart()
    {
        Assert.True(OperatingSystem.IsWindows());
        using var identity = WindowsIdentity.GetCurrent();
        Assert.True(new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator),
            "The hosted Windows PCP probe must run elevated to create/remove its disposable SCM services and machine keys.");

        var id = Environment.GetEnvironmentVariable("O46_PCP_PROBE_ID")
            ?? throw new InvalidOperationException("The O-46 hardware probe ID was not provided by the isolated harness.");
        Assert.Matches("^[A-Za-z0-9-]{1,32}$", id);

        const string serviceName = "MDGsmApi";
        const string deniedServiceName = "MDGsmO46DeniedProbe";
        Assert.False(IsServiceRegistered(serviceName),
            "The isolated TPM proof runner already has an MDGsmApi service. Refusing to modify or replace it.");

        var root = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
            "MDGsm-O46-PcpProbe-" + id);
        Assert.False(Directory.Exists(root), "The disposable O-46 probe directory already exists.");
        var hostDirectory = Path.Combine(root, "service-host");
        var resultDirectory = Path.Combine(root, "service-result");
        var helperDll = Path.Combine(hostDirectory, "MDGsm.O46PcpProbeServiceHost.dll");
        var resultFile = Path.Combine(resultDirectory, "service-probe.txt");
        var signingName = "MDGsm.O46.PcpProbe." + id + ".Sign";
        var wrappingName = "MDGsm.O46.PcpProbe." + id + ".Wrap";
        var placeholderSid = "S-1-5-80-0-0-0-0-0";
        var signingCreated = false;
        var wrappingCreated = false;
        var serviceCreated = false;
        var deniedServiceCreated = false;

        try
        {
            Directory.CreateDirectory(root);
            SetDirectoryAcl(root, FileSystemRights.ReadAndExecute);
            Directory.CreateDirectory(hostDirectory);
            Directory.CreateDirectory(resultDirectory);
            SetDirectoryAcl(hostDirectory, FileSystemRights.ReadAndExecute);
            SetDirectoryAcl(resultDirectory, FileSystemRights.Modify);

            var helperSourceDirectory = Path.Combine(AppContext.BaseDirectory, "O46PcpProbeServiceHost");
            Assert.True(Directory.Exists(helperSourceDirectory),
                "The disposable LocalService probe host was not copied beside the test assembly.");
            foreach (var file in Directory.GetFiles(helperSourceDirectory, "MDGsm.O46PcpProbeServiceHost.*"))
                File.Copy(file, Path.Combine(hostDirectory, Path.GetFileName(file)), overwrite: true);

            Assert.True(File.Exists(helperDll), "The O-46 LocalService probe host assembly is missing.");
            var dotnetHost = ResolveDotNetHost();

            RunSc("create", serviceName,
                "binPath=", BuildServiceCommand(dotnetHost, helperDll, serviceName, id,
                    resultFile, placeholderSid, signingName, wrappingName),
                "start=", "demand",
                "obj=", "NT AUTHORITY\\LocalService",
                "DisplayName=", "MDGsm O-46 Disposable PCP Service-SID Proof");
            serviceCreated = true;

            RunSc("sidtype", serviceName, "unrestricted");
            var serviceSid = new NTAccount("NT SERVICE", serviceName)
                .Translate(typeof(SecurityIdentifier)) as SecurityIdentifier
                ?? throw new InvalidOperationException("The disposable MDGsmApi Service SID could not be resolved.");
            Assert.StartsWith("S-1-5-80-", serviceSid.Value);

            // Replace the placeholder SID only after SCM has registered the
            // exact service name and Windows has made its Service SID resolvable.
            RunSc("config", serviceName,
                "binPath=", BuildServiceCommand(dotnetHost, helperDll, serviceName, id,
                    resultFile, serviceSid.Value, signingName, wrappingName));

            using (Create(signingName, CngAlgorithm.ECDsaP256, CngKeyUsages.Signing, serviceSid)) { }
            signingCreated = true;
            using (Create(wrappingName, CngAlgorithm.Rsa, CngKeyUsages.Decryption, serviceSid)) { }
            wrappingCreated = true;

            VerifyProviderSupportsSecurityDescriptors();

            using var signing = CngKey.Open(signingName, CngProvider.MicrosoftPlatformCryptoProvider,
                CngKeyOpenOptions.MachineKey | CngKeyOpenOptions.Silent);
            using var wrapping = CngKey.Open(wrappingName, CngProvider.MicrosoftPlatformCryptoProvider,
                CngKeyOpenOptions.MachineKey | CngKeyOpenOptions.Silent);

            VerifyKey(signing, signingName, CngAlgorithmGroup.ECDsa, 256, CngKeyUsages.Signing, serviceSid);
            VerifyKey(wrapping, wrappingName, CngAlgorithmGroup.Rsa, 2048, CngKeyUsages.Decryption, serviceSid);
            AssertExportDenied(signing, CngKeyBlobFormat.EccPrivateBlob);
            AssertExportDenied(wrapping, CngKeyBlobFormat.GenericPrivateBlob);

            using (var signer = new ECDsaCng(signing))
            {
                var data = "O-46 PCP disposable LocalSystem preflight"u8.ToArray();
                var signature = signer.SignData(data, HashAlgorithmName.SHA256);
                try { Assert.True(signer.VerifyData(data, signature, HashAlgorithmName.SHA256)); }
                finally
                {
                    CryptographicOperations.ZeroMemory(data);
                    CryptographicOperations.ZeroMemory(signature);
                }
            }

            using (var rsa = new RSACng(wrapping))
            {
                var secret = RandomNumberGenerator.GetBytes(32);
                var encrypted = rsa.Encrypt(secret, RSAEncryptionPadding.OaepSHA256);
                try
                {
                    var decrypted = rsa.Decrypt(encrypted, RSAEncryptionPadding.OaepSHA256);
                    try { Assert.True(CryptographicOperations.FixedTimeEquals(secret, decrypted)); }
                    finally { CryptographicOperations.ZeroMemory(decrypted); }
                }
                finally
                {
                    CryptographicOperations.ZeroMemory(secret);
                    CryptographicOperations.ZeroMemory(encrypted);
                }
            }

            // Two separate SCM launches prove that the real Service SID token
            // can reopen and use the exact same persisted PCP keys after restart.
            for (var attempt = 1; attempt <= 2; attempt++)
            {
                if (File.Exists(resultFile))
                    File.Delete(resultFile);

                RunSc("start", serviceName);
                WaitForServiceProbe(serviceName, resultFile);

                var result = File.ReadAllText(resultFile).Trim();
                Assert.Equal("PASS|S-1-5-19|" + serviceSid.Value, result);
            }

            // A second disposable LocalService process receives a different
            // service SID. It must not be able to open either persisted PCP key.
            RunSc("create", deniedServiceName,
                "binPath=", BuildServiceCommand(dotnetHost, helperDll, deniedServiceName, id,
                    resultFile, "S-1-5-80-0-0-0-0-0", signingName, wrappingName, expectDenied: true),
                "start=", "demand",
                "obj=", "NT AUTHORITY\\LocalService",
                "DisplayName=", "MDGsm O-46 Disposable PCP Deny Proof");
            deniedServiceCreated = true;
            RunSc("sidtype", deniedServiceName, "unrestricted");
            var deniedServiceSid = new NTAccount("NT SERVICE", deniedServiceName)
                .Translate(typeof(SecurityIdentifier)) as SecurityIdentifier
                ?? throw new InvalidOperationException("The disposable denial-probe Service SID could not be resolved.");
            Assert.StartsWith("S-1-5-80-", deniedServiceSid.Value);
            RunSc("config", deniedServiceName,
                "binPath=", BuildServiceCommand(dotnetHost, helperDll, deniedServiceName, id,
                    resultFile, deniedServiceSid.Value, signingName, wrappingName, expectDenied: true));
            if (File.Exists(resultFile))
                File.Delete(resultFile);
            RunSc("start", deniedServiceName);
            WaitForServiceProbe(deniedServiceName, resultFile);
            var deniedResult = File.ReadAllText(resultFile).Trim();
            Assert.Equal("DENIED|S-1-5-19|" + deniedServiceSid.Value, deniedResult);

            Console.WriteLine(
                $"PCP S2-02 service-use and S2-03 other-Service-SID denial probes passed: service={serviceName}; deniedService={deniedServiceName}; account=NT AUTHORITY\\LocalService; serviceSid={serviceSid.Value}; deniedServiceSid={deniedServiceSid.Value}; persistedKeys={signingName}/{wrappingName}; no NV commands issued.");
        }
        finally
        {
            // Remove only the SCM service this test successfully created.
            // Never delete an unrelated service that appeared after the initial absence check.
            if (deniedServiceCreated)
                RemoveDisposableService(deniedServiceName);

            if (serviceCreated)
                RemoveDisposableService(serviceName);

            if (signingCreated)
                Delete(signingName);
            if (wrappingCreated)
                Delete(wrappingName);

            if (Directory.Exists(root))
                Directory.Delete(root, recursive: true);
        }
    }

    private static void SetDirectoryAcl(string path, FileSystemRights localServiceRights)
    {
        var systemSid = new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null);
        var localServiceSid = new SecurityIdentifier(WellKnownSidType.LocalServiceSid, null);
        var security = new DirectorySecurity();
        security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
        var inheritance = InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit;
        security.AddAccessRule(new FileSystemAccessRule(
            systemSid, FileSystemRights.FullControl, inheritance, PropagationFlags.None, AccessControlType.Allow));
        security.AddAccessRule(new FileSystemAccessRule(
            localServiceSid, localServiceRights, inheritance, PropagationFlags.None, AccessControlType.Allow));
        new DirectoryInfo(path).SetAccessControl(security);
    }

    private static string ResolveDotNetHost()
    {
        var root = Environment.GetEnvironmentVariable("DOTNET_ROOT");
        if (string.IsNullOrWhiteSpace(root))
            root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "dotnet");

        var host = Path.Combine(root, "dotnet.exe");
        if (!File.Exists(host))
            throw new FileNotFoundException("The .NET host required by the disposable LocalService probe was not found.", host);

        return host;
    }

    private static string BuildServiceCommand(
        string dotnetHost,
        string helperDll,
        string serviceName,
        string probeId,
        string resultFile,
        string serviceSid,
        string signingKeyName,
        string wrappingKeyName,
        bool expectDenied = false) =>
        $"\\\"{dotnetHost}\\\" \\\"{helperDll}\\\" " +
        $"--service-name {serviceName} --probe-id {probeId} " +
        $"--result-file \\\"{resultFile}\\\" --service-sid {serviceSid} " +
        $"--signing-key {signingKeyName} --wrapping-key {wrappingKeyName} " +
        $"--expect-denied {expectDenied.ToString().ToLowerInvariant()}";

    private static void RunSc(params string[] arguments)
    {
        var (exitCode, output) = InvokeSc(arguments);
        Assert.True(exitCode == 0,
            $"sc.exe {string.Join(' ', arguments)} failed with exit code {exitCode}: {output}");
    }

    private static (int ExitCode, string Output) InvokeSc(params string[] arguments)
    {
        var startInfo = new ProcessStartInfo
        {
            FileName = Path.Combine(Environment.SystemDirectory, "sc.exe"),
            UseShellExecute = false,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            CreateNoWindow = true
        };
        foreach (var argument in arguments)
            startInfo.ArgumentList.Add(argument);

        using var process = Process.Start(startInfo)
            ?? throw new InvalidOperationException("Could not start sc.exe.");
        var outputTask = process.StandardOutput.ReadToEndAsync();
        var errorTask = process.StandardError.ReadToEndAsync();
        if (!process.WaitForExit(30_000))
        {
            process.Kill(entireProcessTree: true);
            throw new TimeoutException("sc.exe did not complete within 30 seconds.");
        }

        Task.WaitAll(outputTask, errorTask);
        return (process.ExitCode, outputTask.Result + errorTask.Result);
    }

    private static bool IsServiceRegistered(string serviceName)
    {
        var (exitCode, _) = InvokeSc("query", serviceName);
        return exitCode == 0;
    }

    private static void WaitForServiceProbe(string serviceName, string resultFile)
    {
        var deadline = DateTime.UtcNow.AddSeconds(45);
        while (DateTime.UtcNow < deadline)
        {
            var (_, status) = InvokeSc("query", serviceName);
            if (File.Exists(resultFile) &&
                Regex.IsMatch(status, @"STATE\s*:\s*1\s+STOPPED", RegexOptions.IgnoreCase))
            {
                return;
            }

            Thread.Sleep(250);
        }

        var (_, finalState) = InvokeSc("query", serviceName);
        throw new TimeoutException(
            $"The disposable MDGsmApi LocalService probe did not reach STOPPED with a result file. SCM: {finalState}");
    }

    private static void RemoveDisposableService(string serviceName)
    {
        _ = InvokeSc("stop", serviceName);
        var deadline = DateTime.UtcNow.AddSeconds(10);
        while (DateTime.UtcNow < deadline)
        {
            var (_, status) = InvokeSc("query", serviceName);
            if (Regex.IsMatch(status, @"STATE\s*:\s*1\s+STOPPED", RegexOptions.IgnoreCase))
                break;
            Thread.Sleep(250);
        }

        var (exitCode, output) = InvokeSc("delete", serviceName);
        if (exitCode != 0 && !output.Contains("marked for deletion", StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("Could not remove the disposable MDGsmApi service: " + output);
    }

    private static CngKey Create(string name, CngAlgorithm algorithm, CngKeyUsages usage,
        SecurityIdentifier serviceSid)
    {
        var descriptor = CreateDescriptor(serviceSid);
        try
        {
            var parameters = new CngKeyCreationParameters
            {
                Provider = CngProvider.MicrosoftPlatformCryptoProvider,
                KeyCreationOptions = CngKeyCreationOptions.MachineKey,
                ExportPolicy = CngExportPolicies.None,
                KeyUsage = usage
            };
            parameters.Parameters.Add(new CngProperty("Security Descr", descriptor, (CngPropertyOptions)0x07));
            return CngKey.Create(algorithm, name, parameters);
        }
        finally { CryptographicOperations.ZeroMemory(descriptor); }
    }

    private static void VerifyKey(CngKey key, string name, CngAlgorithmGroup group, int bits,
        CngKeyUsages usage, SecurityIdentifier serviceSid)
    {
        Assert.Equal(name, key.KeyName);
        Assert.Equal("Microsoft Platform Crypto Provider", key.Provider?.Provider);
        Assert.Equal(group, key.AlgorithmGroup);
        Assert.True(key.KeySize >= bits);
        Assert.Equal(CngExportPolicies.None, key.ExportPolicy);
        Assert.Equal(usage, key.KeyUsage);

        var descriptor = key.GetProperty("Security Descr", (CngPropertyOptions)0x45).GetValue();
        Assert.NotNull(descriptor);
        try { O46WindowsCngJournalProtector.ValidateServiceOnlyKeySecurityDescriptor(descriptor!, serviceSid); }
        finally { CryptographicOperations.ZeroMemory(descriptor!); }
    }

    private static void VerifyProviderSupportsSecurityDescriptors()
    {
        var status = NCryptOpenStorageProvider(
            out var provider,
            "Microsoft Platform Crypto Provider",
            0);
        if (status != 0)
            throw new CryptographicException(status);

        using (provider)
        {
            var support = new byte[sizeof(uint)];
            try
            {
                status = NCryptGetProperty(
                    provider,
                    "Security Descr Support",
                    support,
                    support.Length,
                    out var bytesWritten,
                    0);
                if (status != 0)
                    throw new CryptographicException(status);

                Assert.Equal(sizeof(uint), bytesWritten);
                Assert.Equal(1u, BinaryPrimitives.ReadUInt32LittleEndian(support));
            }
            finally
            {
                CryptographicOperations.ZeroMemory(support);
            }
        }
    }

    [DllImport("ncrypt.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern int NCryptOpenStorageProvider(
        out SafeNCryptProviderHandle phProvider,
        string pszProviderName,
        uint dwFlags);

    [DllImport("ncrypt.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern int NCryptGetProperty(
        SafeNCryptProviderHandle hObject,
        string pszProperty,
        [Out] byte[] pbOutput,
        int cbOutput,
        out int pcbResult,
        int dwFlags);

    [DllImport("ncrypt.dll", ExactSpelling = true)]
    private static extern int NCryptFreeObject(IntPtr hObject);

    private sealed class SafeNCryptProviderHandle : SafeHandleZeroOrMinusOneIsInvalid
    {
        public SafeNCryptProviderHandle() : base(true) { }

        protected override bool ReleaseHandle() =>
            NCryptFreeObject(handle) == 0;
    }

    private static void AssertExportDenied(CngKey key, CngKeyBlobFormat format)
    {
        byte[]? material = null;
        try { material = key.Export(format); }
        catch (CryptographicException) { return; }
        finally { if (material is not null) CryptographicOperations.ZeroMemory(material); }
        throw new CryptographicException("PCP unexpectedly exported private key material.");
    }

    private static byte[] CreateDescriptor(SecurityIdentifier serviceSid)
    {
        var system = new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null);
        var acl = new RawAcl(RawAcl.AclRevision, 2);
        acl.InsertAce(0, new CommonAce(AceFlags.None, AceQualifier.AccessAllowed,
            unchecked((int)0x10000000), system, false, null));
        acl.InsertAce(1, new CommonAce(AceFlags.None, AceQualifier.AccessAllowed,
            unchecked((int)0x10000000), serviceSid, false, null));
        var descriptor = new RawSecurityDescriptor(
            ControlFlags.DiscretionaryAclPresent | ControlFlags.DiscretionaryAclProtected,
            system, system, null, acl);
        var bytes = new byte[descriptor.BinaryLength];
        descriptor.GetBinaryForm(bytes, 0);
        return bytes;
    }

    private static void Delete(string name)
    {
        using var key = CngKey.Open(name, CngProvider.MicrosoftPlatformCryptoProvider,
            CngKeyOpenOptions.MachineKey | CngKeyOpenOptions.Silent);
        key.Delete();
    }
}
