using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;

namespace MDGsm.O46PcpProbeServiceHost;

[SupportedOSPlatform("windows")]
internal static class Program
{
    private const uint ServiceWin32OwnProcess = 0x00000010;
    private const uint ServiceStartPending = 0x00000002;
    private const uint ServiceRunning = 0x00000004;
    private const uint ServiceStopped = 0x00000001;

    private static readonly ServiceMainCallback ServiceMainDelegate = OnServiceMain;
    private static readonly ServiceControlHandlerEx ServiceControlHandler = OnServiceControl;
    private static ProbeConfiguration? _configuration;
    private static IntPtr _serviceStatusHandle;

    private sealed record ProbeConfiguration(
        string ServiceName,
        string ProbeId,
        string ResultFile,
        string ServiceSid,
        string SigningKeyName,
        string WrappingKeyName,
        bool ExpectDenied,
        string ProviderMode,
        Guid InstallationId,
        string JournalDirectory);

    [UnmanagedFunctionPointer(CallingConvention.Winapi)]
    private delegate void ServiceMainCallback(uint argumentCount, IntPtr arguments);

    [UnmanagedFunctionPointer(CallingConvention.Winapi)]
    private delegate uint ServiceControlHandlerEx(
        uint control,
        uint eventType,
        IntPtr eventData,
        IntPtr context);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct ServiceTableEntry
    {
        [MarshalAs(UnmanagedType.LPWStr)]
        public string? ServiceName;

        [MarshalAs(UnmanagedType.FunctionPtr)]
        public ServiceMainCallback? ServiceProcedure;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ServiceStatus
    {
        public uint ServiceType;
        public uint CurrentState;
        public uint ControlsAccepted;
        public uint Win32ExitCode;
        public uint ServiceSpecificExitCode;
        public uint CheckPoint;
        public uint WaitHint;
    }

    public static int Main(string[] args)
    {
        try
        {
            _configuration = ParseConfiguration(args);
            var serviceTable = new[]
            {
                new ServiceTableEntry
                {
                    ServiceName = _configuration.ServiceName,
                    ServiceProcedure = ServiceMainDelegate
                },
                new ServiceTableEntry
                {
                    ServiceName = null,
                    ServiceProcedure = null
                }
            };

            if (StartServiceCtrlDispatcher(serviceTable))
                return 0;

            return Marshal.GetLastWin32Error();
        }
        catch
        {
            return 2;
        }
    }

    private static ProbeConfiguration ParseConfiguration(string[] args)
    {
        var values = new Dictionary<string, string>(StringComparer.Ordinal);
        for (var index = 0; index < args.Length; index++)
        {
            var key = args[index];
            if (!key.StartsWith("--", StringComparison.Ordinal) ||
                index + 1 >= args.Length ||
                !values.TryAdd(key, args[++index]))
            {
                throw new ArgumentException("The O-46 service probe arguments are malformed.");
            }
        }

        string Required(string key) =>
            values.TryGetValue(key, out var value) && !string.IsNullOrWhiteSpace(value)
                ? value
                : throw new ArgumentException($"Missing O-46 service probe argument: {key}");

        var serviceName = Required("--service-name");
        var probeId = Required("--probe-id");
        var resultFile = Path.GetFullPath(Required("--result-file"));
        var serviceSid = Required("--service-sid");
        var signingKeyName = Required("--signing-key");
        var wrappingKeyName = Required("--wrapping-key");
        var expectDenied = false;
        if (values.TryGetValue("--expect-denied", out var expectDeniedText) &&
            !bool.TryParse(expectDeniedText, out expectDenied))
            throw new ArgumentException("The O-46 service probe denial expectation is malformed.");

        var providerMode = values.TryGetValue("--provider", out var providerText) ? providerText : "PCP";
        var installationId = Guid.Empty;
        var journalDirectory = string.Empty;
        var expectedServiceName = expectDenied ? "MDGsmO46DeniedProbe" : "MDGsmApi";
        if (!string.Equals(serviceName, expectedServiceName, StringComparison.Ordinal) ||
            !System.Text.RegularExpressions.Regex.IsMatch(probeId, "^[A-Za-z0-9-]{1,32}$") ||
            !serviceSid.StartsWith("S-1-5-80-", StringComparison.Ordinal))
            throw new ArgumentException("The O-46 service probe configuration is outside its disposable identity boundary.");

        if (string.Equals(providerMode, "PCP", StringComparison.Ordinal))
        {
            if (!string.Equals(signingKeyName, $"MDGsm.O46.PcpProbe.{probeId}.Sign", StringComparison.Ordinal) ||
                !string.Equals(wrappingKeyName, $"MDGsm.O46.PcpProbe.{probeId}.Wrap", StringComparison.Ordinal) ||
                values.Count != 7)
                throw new ArgumentException("The O-46 PCP service probe configuration is malformed.");
        }
        else if (string.Equals(providerMode, "SoftwareKsp", StringComparison.Ordinal))
        {
            if (!Guid.TryParseExact(Required("--installation-id"), "D", out installationId) || installationId == Guid.Empty)
                throw new ArgumentException("The O-46 Software KSP probe InstallationId is invalid.");
            journalDirectory = Path.GetFullPath(Required("--journal-directory"));
            var expectedNames = O46WindowsSoftwareKspJournalKeyProvisioner.GetNames(installationId);
            if (!string.Equals(signingKeyName, expectedNames.SigningKeyName, StringComparison.Ordinal) ||
                !string.Equals(wrappingKeyName, expectedNames.WrappingKeyName, StringComparison.Ordinal) ||
                values.Count != 10)
                throw new ArgumentException("The O-46 Software KSP service probe configuration is malformed.");
        }
        else
            throw new ArgumentException("The O-46 service probe provider mode is unsupported.");

        if (!values.ContainsKey("--expect-denied"))
            throw new ArgumentException("The O-46 service probe must explicitly state its denial expectation.");

        return new ProbeConfiguration(serviceName, probeId, resultFile, serviceSid,
            signingKeyName, wrappingKeyName, expectDenied, providerMode, installationId, journalDirectory);
    }

    private static void OnServiceMain(uint argumentCount, IntPtr arguments)
    {
        var configuration = _configuration;
        if (configuration is null)
            return;

        _serviceStatusHandle = RegisterServiceCtrlHandlerEx(
            configuration.ServiceName,
            ServiceControlHandler,
            IntPtr.Zero);

        if (_serviceStatusHandle == IntPtr.Zero)
            return;

        ReportStatus(ServiceStartPending, 0, 10_000);
        ReportStatus(ServiceRunning, 0, 0);

        uint exitCode = 0;
        var result = "PASS";

        try
        {
            result = ExecuteServiceIdentityProbe(configuration);
        }
        catch (Exception exception)
        {
            result = "FAIL|" + exception.GetType().FullName;
            exitCode = 1;
        }

        try
        {
            File.WriteAllText(
                configuration.ResultFile,
                result,
                new UTF8Encoding(encoderShouldEmitUTF8Identifier: false));
        }
        catch
        {
            exitCode = 2;
        }

        ReportStatus(ServiceStopped, exitCode, 0);
    }

    private static string ExecuteServiceIdentityProbe(ProbeConfiguration configuration)
    {
        using var identity = WindowsIdentity.GetCurrent();
        var userSid = identity.User?.Value
            ?? throw new UnauthorizedAccessException("The O-46 service process token has no user SID.");
        if (!string.Equals(userSid, "S-1-5-19", StringComparison.Ordinal))
            throw new UnauthorizedAccessException("The probe service is not running as NT AUTHORITY\\LocalService.");

        var serviceSid = new SecurityIdentifier(configuration.ServiceSid);
        if (!IsSidEnabledInCurrentToken(serviceSid))
            throw new UnauthorizedAccessException("The MDGsmApi Service SID is not enabled in the service process token.");

        if (string.Equals(configuration.ProviderMode, "SoftwareKsp", StringComparison.Ordinal))
            return ExecuteSoftwareKspServiceIdentityProbe(configuration, userSid, serviceSid);

        if (configuration.ExpectDenied)
        {
            var signingDenied = IsPcpKeyAccessDenied(configuration.SigningKeyName);
            var wrappingDenied = IsPcpKeyAccessDenied(configuration.WrappingKeyName);
            if (!signingDenied || !wrappingDenied)
                throw new CryptographicException("The unrelated Service SID could open at least one O-46 PCP key.");
            return $"DENIED|{userSid}|{serviceSid.Value}";
        }

        using var signingKey = CngKey.Open(
            configuration.SigningKeyName,
            CngProvider.MicrosoftPlatformCryptoProvider,
            CngKeyOpenOptions.MachineKey | CngKeyOpenOptions.Silent);

        using var wrappingKey = CngKey.Open(
            configuration.WrappingKeyName,
            CngProvider.MicrosoftPlatformCryptoProvider,
            CngKeyOpenOptions.MachineKey | CngKeyOpenOptions.Silent);

        if (!string.Equals(signingKey.Provider?.Provider, "Microsoft Platform Crypto Provider", StringComparison.Ordinal) ||
            !string.Equals(wrappingKey.Provider?.Provider, "Microsoft Platform Crypto Provider", StringComparison.Ordinal) ||
            signingKey.KeyUsage != CngKeyUsages.Signing ||
            wrappingKey.KeyUsage != CngKeyUsages.Decryption ||
            signingKey.ExportPolicy != CngExportPolicies.None ||
            wrappingKey.ExportPolicy != CngExportPolicies.None)
        {
            throw new CryptographicException("The service opened keys that do not match the O-46 PCP purpose/non-exportability contract.");
        }

        using (var signer = new ECDsaCng(signingKey))
        {
            var payload = Encoding.UTF8.GetBytes("O-46 MDGsmApi Service SID proof:" + configuration.ProbeId);
            var signature = signer.SignData(payload, HashAlgorithmName.SHA256);
            try
            {
                if (!signer.VerifyData(payload, signature, HashAlgorithmName.SHA256))
                    throw new CryptographicException("The Service SID signing operation did not verify.");
            }
            finally
            {
                CryptographicOperations.ZeroMemory(payload);
                CryptographicOperations.ZeroMemory(signature);
            }
        }

        using (var wrapper = new RSACng(wrappingKey))
        {
            var plaintext = RandomNumberGenerator.GetBytes(32);
            var ciphertext = wrapper.Encrypt(plaintext, RSAEncryptionPadding.OaepSHA256);
            try
            {
                var recovered = wrapper.Decrypt(ciphertext, RSAEncryptionPadding.OaepSHA256);
                try
                {
                    if (!CryptographicOperations.FixedTimeEquals(plaintext, recovered))
                        throw new CryptographicException("The Service SID RSA wrap/unwrap operation did not round-trip.");
                }
                finally
                {
                    CryptographicOperations.ZeroMemory(recovered);
                }
            }
            finally
            {
                CryptographicOperations.ZeroMemory(plaintext);
                CryptographicOperations.ZeroMemory(ciphertext);
            }
        }

        return $"PASS|{userSid}|{serviceSid.Value}";
    }

    private static string ExecuteSoftwareKspServiceIdentityProbe(
        ProbeConfiguration configuration, string userSid, SecurityIdentifier serviceSid)
    {
        if (configuration.ExpectDenied)
        {
            try
            {
                using var deniedProtector =
                    O46WindowsCngJournalProtector.OpenExistingSoftwareKspMachineKeys(
                        serviceSid, configuration.InstallationId);
            }
            catch (Exception exception) when (
                exception is UnauthorizedAccessException or CryptographicException or InvalidDataException)
            {
                return $"DENIED|{userSid}|{serviceSid.Value}";
            }
            throw new UnauthorizedAccessException(
                "An unrelated LocalService Service SID unexpectedly opened the O-46 Software KSP Journal keys.");
        }

        var directoryPolicy = new O46WindowsJournalDirectoryPolicy(serviceSid);
        var profile = O46WindowsSecurityProfileStore.ReadExisting(
            configuration.JournalDirectory, configuration.InstallationId,
            serviceSid, directoryPolicy);
        if (profile.Kind != O46SecurityProfileKind.SoftwareKsp ||
            profile.CounterAssurance != O46CounterAssuranceProfile.SoftwareProtectedRollbackable ||
            profile.HardwareBacked || profile.HardwareAntiRollback)
            throw new InvalidDataException("The O-46 software profile does not match the rollbackable Software KSP contract.");

        using var protector =
            O46WindowsCngJournalProtector.OpenExistingSoftwareKspMachineKeys(
                serviceSid, configuration.InstallationId);
        var plaintext = RandomNumberGenerator.GetBytes(64);
        var associatedData = Encoding.UTF8.GetBytes(
            "MDGsm/O46/SoftwareKsp/ServiceIdentity/" + configuration.InstallationId.ToString("D"));
        byte[]? protectedEnvelope = null;
        byte[]? recovered = null;
        try
        {
            protectedEnvelope = protector.Protect(plaintext, associatedData);
            recovered = protector.Unprotect(protectedEnvelope, associatedData);
            if (!CryptographicOperations.FixedTimeEquals(plaintext, recovered))
                throw new CryptographicException("The LocalService Software KSP Journal round-trip failed.");
        }
        finally
        {
            CryptographicOperations.ZeroMemory(plaintext);
            CryptographicOperations.ZeroMemory(associatedData);
            if (protectedEnvelope is not null) CryptographicOperations.ZeroMemory(protectedEnvelope);
            if (recovered is not null) CryptographicOperations.ZeroMemory(recovered);
        }

        var counter = new O46WindowsSoftwareMonotonicCounter(
            configuration.JournalDirectory, configuration.InstallationId, directoryPolicy);
        var before = counter.ReadAsync(CancellationToken.None).GetAwaiter().GetResult();
        counter.IncrementOnceAsync(CancellationToken.None).GetAwaiter().GetResult();
        var after = counter.ReadAsync(CancellationToken.None).GetAwaiter().GetResult();
        if (before == ulong.MaxValue || after != before + 1)
            throw new CryptographicException("The LocalService Software KSP counter did not advance exactly once.");
        return $"PASS|{userSid}|{serviceSid.Value}|{before}|{after}";
    }

    private static bool IsPcpKeyAccessDenied(string keyName)
    {
        try
        {
            using var key = CngKey.Open(
                keyName,
                CngProvider.MicrosoftPlatformCryptoProvider,
                CngKeyOpenOptions.MachineKey | CngKeyOpenOptions.Silent);
            return false;
        }
        catch (UnauthorizedAccessException)
        {
            return true;
        }
        catch (CryptographicException exception) when (
            unchecked((uint)exception.HResult) is 0x80070005u or 0x80090010u)
        {
            return true;
        }
    }

    private static bool IsSidEnabledInCurrentToken(SecurityIdentifier sid)
    {
        var sidBytes = new byte[sid.BinaryLength];
        sid.GetBinaryForm(sidBytes, 0);
        var sidPointer = Marshal.AllocHGlobal(sidBytes.Length);
        try
        {
            Marshal.Copy(sidBytes, 0, sidPointer, sidBytes.Length);
            if (!CheckTokenMembership(IntPtr.Zero, sidPointer, out var isMember))
                throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());

            return isMember;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(sidBytes);
            Marshal.FreeHGlobal(sidPointer);
        }
    }

    private static uint OnServiceControl(uint control, uint eventType, IntPtr eventData, IntPtr context) =>
        0;

    private static void ReportStatus(uint state, uint win32ExitCode, uint waitHint)
    {
        var status = new ServiceStatus
        {
            ServiceType = ServiceWin32OwnProcess,
            CurrentState = state,
            ControlsAccepted = 0,
            Win32ExitCode = win32ExitCode,
            ServiceSpecificExitCode = 0,
            CheckPoint = 0,
            WaitHint = waitHint
        };

        if (!SetServiceStatus(_serviceStatusHandle, ref status))
            throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
    }

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool StartServiceCtrlDispatcher(
        [In] ServiceTableEntry[] serviceStartTable);

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr RegisterServiceCtrlHandlerEx(
        string serviceName,
        ServiceControlHandlerEx handler,
        IntPtr context);

    [DllImport("advapi32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SetServiceStatus(IntPtr serviceStatusHandle, ref ServiceStatus serviceStatus);

    [DllImport("advapi32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CheckTokenMembership(
        IntPtr tokenHandle,
        IntPtr sidToCheck,
        [MarshalAs(UnmanagedType.Bool)] out bool isMember);
}
