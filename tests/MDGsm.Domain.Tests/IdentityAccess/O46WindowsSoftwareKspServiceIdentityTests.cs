using System.Diagnostics;
using System.IO;
using System.Runtime.Versioning;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text.RegularExpressions;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

[AttributeUsage(AttributeTargets.Method)]
public sealed class O46SoftwareKspServiceFactAttribute : FactAttribute
{
    public O46SoftwareKspServiceFactAttribute()
    {
        if (!OperatingSystem.IsWindows()) { Skip = "Requires Windows SCM."; return; }
        if (string.IsNullOrWhiteSpace(Environment.GetEnvironmentVariable("O46_SOFTWARE_KSP_SERVICE_PROBE")))
        { Skip = "Requires the isolated Software KSP service-SID harness."; return; }
        using var identity = WindowsIdentity.GetCurrent();
        if (!identity.IsSystem) Skip = "Requires the LocalSystem CI task.";
    }
}

[SupportedOSPlatform("windows")]
[Trait("Category", "O46SoftwareKspServiceIdentity")]
public sealed class O46WindowsSoftwareKspServiceIdentityTests
{
    [O46SoftwareKspServiceFact]
    public void Software_KSP_keys_and_counter_work_for_the_real_LocalService_MDGsmApi_service_sid_only()
    {
        Assert.True(OperatingSystem.IsWindows());
        using var identity = WindowsIdentity.GetCurrent();
        Assert.True(identity.IsSystem);

        var id = Guid.CreateVersion7();
        var probeId = id.ToString("N");
        const string serviceName = "MDGsmApi";
        const string deniedServiceName = "MDGsmO46DeniedProbe";
        const string placeholderSid = "S-1-5-80-0-0-0-0-0";
        Assert.False(IsServiceRegistered(serviceName), "Refusing to modify an existing MDGsmApi service.");
        Assert.False(IsServiceRegistered(deniedServiceName), "Refusing to modify an existing denial-probe service.");

        var common = Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData);
        var journal = Path.Combine(common, "MD-Gsm", "IdentityAccess", "O46", "Journal", id.ToString("N"));
        var resultRoot = Path.Combine(common, "MD-Gsm-O46-SoftwareProbe-" + probeId);
        var hostDir = Path.Combine(resultRoot, "service-host");
        var resultDir = Path.Combine(resultRoot, "service-result");
        var resultFile = Path.Combine(resultDir, "service-probe.txt");
        var helperDir = Path.Combine(AppContext.BaseDirectory, "O46PcpProbeServiceHost");
        var helperDll = Path.Combine(hostDir, "MDGsm.O46PcpProbeServiceHost.dll");
        var dotnet = ResolveDotNetHost();
        bool serviceCreated = false, deniedCreated = false, journalCreated = false;
        O46SoftwareKspJournalKeyNames? keys = null;

        try
        {
            Assert.True(Directory.Exists(helperDir), "The LocalService helper host was not copied beside the tests.");
            Directory.CreateDirectory(resultRoot);
            SetAcl(resultRoot, new SecurityIdentifier(WellKnownSidType.LocalServiceSid, null), FileSystemRights.ReadAndExecute);
            Directory.CreateDirectory(hostDir);
            SetAcl(hostDir, new SecurityIdentifier(WellKnownSidType.LocalServiceSid, null), FileSystemRights.ReadAndExecute);
            Directory.CreateDirectory(resultDir);
            SetAcl(resultDir, new SecurityIdentifier(WellKnownSidType.LocalServiceSid, null), FileSystemRights.Modify);
            foreach (var file in Directory.GetFiles(helperDir))
                File.Copy(file, Path.Combine(hostDir, Path.GetFileName(file)), overwrite: true);
            Assert.True(File.Exists(helperDll), "The O-46 LocalService helper host assembly is missing.");

            var names = O46WindowsSoftwareKspJournalKeyProvisioner.GetNames(id);
            RunSc("create", serviceName, "binPath=", BuildCommand(dotnet, helperDll, serviceName,
                probeId, resultFile, placeholderSid, id, journal, names), "start=", "demand",
                "obj=", "NT AUTHORITY\\LocalService", "DisplayName=", "MDGsm O-46 Software KSP Proof");
            serviceCreated = true;
            RunSc("sidtype", serviceName, "unrestricted");
            var serviceSid = ResolveServiceSid(serviceName);
            RunSc("config", serviceName, "binPath=", BuildCommand(dotnet, helperDll, serviceName,
                probeId, resultFile, serviceSid.Value, id, journal, names));

            Directory.CreateDirectory(journal);
            journalCreated = true;
            SetAcl(journal, serviceSid, FileSystemRights.FullControl);
            var policy = new O46WindowsJournalDirectoryPolicy(serviceSid);
            policy.ValidateRoot(journal, id);
            keys = O46WindowsSoftwareKspJournalKeyProvisioner.GetNames(id);
            var profile = O46WindowsSecurityProfileStore.ProvisionNewSoftwareKspProfile(
                journal, id, serviceSid, policy);
            Assert.Equal(O46SecurityProfileKind.SoftwareKsp, profile.Kind);
            Assert.Equal(O46CounterAssuranceProfile.SoftwareProtectedRollbackable,
                profile.CounterAssurance);

            // Simulate Repair of an installation created before the immutable
            // choice file existed. The persisted final profile is authoritative
            // even if the current TPM probe proposes the other provider.
            var choicePath = O46WindowsSecurityProfileStore.GetChoicePath(journal);
            Assert.True(File.Exists(choicePath));
            File.Delete(choicePath);
            var recoveredChoice = O46WindowsSecurityProfileStore.SelectOrReadProfile(
                journal, id, serviceSid, policy, O46SecurityProfileKind.HardwarePcpTpm);
            Assert.Equal(O46SecurityProfileKind.SoftwareKsp, recoveredChoice.Kind);
            Assert.True(File.Exists(choicePath));
            var migratedProfile = O46WindowsSecurityProfileStore.ReadExisting(
                journal, id, serviceSid, policy);
            Assert.Equal(O46SecurityProfileKind.SoftwareKsp, migratedProfile.Kind);

            for (var attempt=0; attempt<2; attempt++)
            {
                if (File.Exists(resultFile)) File.Delete(resultFile);
                RunSc("start", serviceName);
                WaitForProbe(serviceName, resultFile);
                Assert.Equal($"PASS|S-1-5-19|{serviceSid.Value}|{attempt}|{attempt+1}",
                    File.ReadAllText(resultFile).Trim());
            }

            RunSc("create", deniedServiceName, "binPath=", BuildCommand(dotnet, helperDll, deniedServiceName,
                probeId, resultFile, placeholderSid, id, journal, names, true), "start=", "demand",
                "obj=", "NT AUTHORITY\\LocalService", "DisplayName=", "MDGsm O-46 Software KSP Denial Proof");
            deniedCreated = true;
            RunSc("sidtype", deniedServiceName, "unrestricted");
            var deniedSid = ResolveServiceSid(deniedServiceName);
            RunSc("config", deniedServiceName, "binPath=", BuildCommand(dotnet, helperDll, deniedServiceName,
                probeId, resultFile, deniedSid.Value, id, journal, names, true));
            if (File.Exists(resultFile)) File.Delete(resultFile);
            RunSc("start", deniedServiceName);
            WaitForProbe(deniedServiceName, resultFile);
            Assert.Equal($"DENIED|S-1-5-19|{deniedSid.Value}", File.ReadAllText(resultFile).Trim());

            // Corrupt authenticated profile evidence must block Runtime selection.
            // Restore the exact bytes afterwards so cleanup remains deterministic.
            var profilePath = O46WindowsSecurityProfileStore.GetPath(journal);
            var originalProfileBytes = File.ReadAllBytes(profilePath);
            var corruptedProfileBytes = originalProfileBytes.ToArray();
            try
            {
                corruptedProfileBytes[^1] ^= 0x01;
                File.WriteAllBytes(profilePath, corruptedProfileBytes);
                Assert.Throws<CryptographicException>(() =>
                    O46WindowsSecurityProfileStore.ReadExisting(
                        journal, id, serviceSid, policy));
            }
            finally
            {
                File.WriteAllBytes(profilePath, originalProfileBytes);
                CryptographicOperations.ZeroMemory(originalProfileBytes);
                CryptographicOperations.ZeroMemory(corruptedProfileBytes);
            }

            Assert.Equal(O46SecurityProfileKind.SoftwareKsp,
                O46WindowsSecurityProfileStore.ReadExisting(
                    journal, id, serviceSid, policy).Kind);

            Console.WriteLine($"Software KSP LocalService proof passed; MDGsmApi={serviceSid.Value}; denied={deniedSid.Value}; counter=0->1->2; corrupt-profile=fail-closed.");
        }
        finally
        {
            if (deniedCreated) RemoveService(deniedServiceName);
            if (serviceCreated) RemoveService(serviceName);
            var cleanupNames = keys ?? O46WindowsSoftwareKspJournalKeyProvisioner.GetNames(id);
            if (CngKey.Exists(cleanupNames.WrappingKeyName, CngProvider.MicrosoftSoftwareKeyStorageProvider, CngKeyOpenOptions.MachineKey))
                DeleteSoftwareKey(cleanupNames.WrappingKeyName);
            if (CngKey.Exists(cleanupNames.SigningKeyName, CngProvider.MicrosoftSoftwareKeyStorageProvider, CngKeyOpenOptions.MachineKey))
                DeleteSoftwareKey(cleanupNames.SigningKeyName);
            if (journalCreated && Directory.Exists(journal)) Directory.Delete(journal, recursive: true);
            if (Directory.Exists(resultRoot)) Directory.Delete(resultRoot, recursive: true);
        }
    }

    private static void SetAcl(string path, SecurityIdentifier sid, FileSystemRights rights)
    {
        var system = new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null);
        var d = new DirectorySecurity();
        d.SetAccessRuleProtection(true, false);
        d.SetOwner(system);
        var inheritance = InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit;
        d.AddAccessRule(new FileSystemAccessRule(system, FileSystemRights.FullControl, inheritance, PropagationFlags.None, AccessControlType.Allow));
        d.AddAccessRule(new FileSystemAccessRule(sid, rights, inheritance, PropagationFlags.None, AccessControlType.Allow));
        new DirectoryInfo(path).SetAccessControl(d);
    }

    private static SecurityIdentifier ResolveServiceSid(string name) =>
        new NTAccount("NT SERVICE", name).Translate(typeof(SecurityIdentifier)) as SecurityIdentifier
        ?? throw new InvalidOperationException("The Service SID could not be resolved.");

    private static string ResolveDotNetHost()
    {
        var root = Environment.GetEnvironmentVariable("DOTNET_ROOT");
        if (string.IsNullOrWhiteSpace(root)) root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "dotnet");
        var path = Path.Combine(root, "dotnet.exe");
        if (!File.Exists(path)) throw new FileNotFoundException("dotnet.exe was not found.", path);
        return path;
    }

    private static string BuildCommand(string dotnet, string dll, string service, string probe,
        string result, string sid, Guid id, string journal, O46SoftwareKspJournalKeyNames names,
        bool denied=false) =>
        $"\"{dotnet}\" \"{dll}\" --service-name {service} --probe-id {probe} " +
        $"--result-file \"{result}\" --service-sid {sid} --signing-key {names.SigningKeyName} " +
        $"--wrapping-key {names.WrappingKeyName} --expect-denied {denied.ToString().ToLowerInvariant()} " +
        $"--provider SoftwareKsp --installation-id {id:D} --journal-directory \"{journal}\"";

    private static void DeleteSoftwareKey(string name)
    {
        using var key = CngKey.Open(name, CngProvider.MicrosoftSoftwareKeyStorageProvider,
            CngKeyOpenOptions.MachineKey | CngKeyOpenOptions.Silent);
        key.Delete();
    }

    private static void RunSc(params string[] args)
    {
        var (code, output) = InvokeSc(args);
        Assert.True(code == 0, $"sc.exe {string.Join(' ', args)} failed ({code}): {output}");
    }

    private static (int Code, string Output) InvokeSc(params string[] args)
    {
        var psi = new ProcessStartInfo { FileName=Path.Combine(Environment.SystemDirectory,"sc.exe"),
            UseShellExecute=false, RedirectStandardOutput=true, RedirectStandardError=true, CreateNoWindow=true };
        foreach (var arg in args) psi.ArgumentList.Add(arg);
        using var p = Process.Start(psi) ?? throw new InvalidOperationException("Could not start sc.exe.");
        var stdout=p.StandardOutput.ReadToEndAsync(); var stderr=p.StandardError.ReadToEndAsync();
        if (!p.WaitForExit(30000)) { p.Kill(true); throw new TimeoutException("sc.exe timeout."); }
        Task.WaitAll(stdout,stderr);
        return (p.ExitCode,stdout.Result+stderr.Result);
    }

    private static bool IsServiceRegistered(string name) => InvokeSc("query",name).Code==0;

    private static void WaitForProbe(string name,string result)
    {
        var deadline=DateTime.UtcNow.AddSeconds(45);
        while(DateTime.UtcNow<deadline)
        {
            var state=InvokeSc("query",name).Output;
            if(File.Exists(result)&&Regex.IsMatch(state,@"STATE\s*:\s*1\s+STOPPED",RegexOptions.IgnoreCase)) return;
            Thread.Sleep(250);
        }
        throw new TimeoutException("The Software KSP LocalService probe did not stop with a result.");
    }

    private static void RemoveService(string name)
    {
        _=InvokeSc("stop",name);
        var deadline=DateTime.UtcNow.AddSeconds(10);
        while(DateTime.UtcNow<deadline)
        {
            if(Regex.IsMatch(InvokeSc("query",name).Output,@"STATE\s*:\s*1\s+STOPPED",RegexOptions.IgnoreCase)) break;
            Thread.Sleep(250);
        }
        var (code,output)=InvokeSc("delete",name);
        if(code!=0&&!output.Contains("marked for deletion",StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("Could not delete the disposable Service: "+output);
    }
}
