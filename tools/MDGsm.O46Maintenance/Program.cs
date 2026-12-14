using System.Diagnostics;
using System.Runtime.Versioning;
using System.Security.Cryptography;
using System.Security.Principal;
using System.ServiceProcess;
using System.Text.Json;
using Microsoft.Win32;

namespace MDGsm.O46Maintenance;

[SupportedOSPlatform("windows")]
internal static class Program
{
    private const string ArchiveFileName = "O46-Maintenance.package.zip";
    private const string ApiServiceName = "MDGsmApi";
    private const string PostgreSqlServiceName = "MDGsmPostgreSQL18";
    private const string PostgreSqlDatabase = "mdgsm";
    private const string PostgreSqlMaintenanceUser = "postgres";
    private const string PostgreSqlFullVersion = "18.7";
    private const int MinimumManagedPort = 5432;
    private const int MaximumManagedPort = 5500;

    private static readonly IReadOnlyDictionary<string, string> OperationSqlFiles =
        new Dictionary<string, string>(StringComparer.Ordinal)
        {
            ["Preflight"] = "o46-maintenance-preflight.sql",
            ["Provision"] = "o46-provision.sql",
            ["Install"] = "o46-install-routines.sql",
            ["Activate"] = "o46-activate-executor.sql",
            ["Verify"] = "o46-verify-deployment.sql",
            ["Reconcile"] = "o46-reconcile-operation.sql",
            ["Revoke"] = "o46-revoke-executor.sql",
            ["VerifyRevocation"] = "o46-verify-revocation.sql"
        };

    private static readonly HashSet<string> MutatingOperations =
        new(StringComparer.Ordinal)
        {
            "Provision", "Install", "Activate", "Revoke"
        };

    public static Task<int> Main(string[] args) =>
        RunCoreAsync(args, verifierOverride: null, executablePathOverride: null);

    // Tests may inject an isolated trust policy and an exact published Host
    // path while exercising this same production control flow against a
    // disposable product-managed PostgreSQL installation. There is no
    // production CLI switch, environment variable or configuration bypass.
    internal static Task<int> RunForIntegrationAsync(
        string[] args,
        MaintenancePackageVerifier verifier,
        string publishedExecutablePath)
    {
        ArgumentNullException.ThrowIfNull(verifier);
        ArgumentException.ThrowIfNullOrWhiteSpace(publishedExecutablePath);
        return RunCoreAsync(args, verifier, publishedExecutablePath, allowNonInteractiveForIntegration: true);
    }

    private static async Task<int> RunCoreAsync(
        string[] args,
        MaintenancePackageVerifier? verifierOverride,
        string? executablePathOverride,
        bool allowNonInteractiveForIntegration = false)
    {
        if (args.Length != 1 || !OperationSqlFiles.ContainsKey(args[0]))
        {
            Console.Error.WriteLine("REFUSED: exactly one fixed O-46 operation is required. No other arguments are accepted.");
            return 64;
        }

        try
        {
            var installDirectory = GetAndValidateInstallDirectory(
                executablePathOverride,
                requireInteractive: !allowNonInteractiveForIntegration);
            var packageArchive = Path.Combine(installDirectory, ArchiveFileName);
            var executablePath = executablePathOverride ?? Environment.ProcessPath
                ?? throw new PackageVerificationException("The running executable path is unavailable.");

            // Trust verification is always first. No installed DB credential is
            // unprotected and no service, client or database is touched before it.
            var verifier = verifierOverride ??
                new MaintenancePackageVerifier(new WindowsRegistryTrustPolicyProvider());
            var verifiedPackage = verifier.Verify(packageArchive, executablePath);

            EnsureSupportedWindowsHost(verifiedPackage);
            var database = LoadAndValidateInstalledDatabaseState();
            var runner = new FixedOperationRunner();
            await runner.RunAsync(args[0], verifiedPackage, database).ConfigureAwait(false);
            return 0;
        }
        catch (PackageVerificationException ex)
        {
            Console.Error.WriteLine($"REFUSED: {ex.Message}");
            return 20;
        }
        catch (Exception ex) when (ex is InvalidOperationException or IOException or
                                   UnauthorizedAccessException or System.ComponentModel.Win32Exception or
                                   System.Security.SecurityException or JsonException or CryptographicException)
        {
            Console.Error.WriteLine($"FAILED CLOSED: {ex.Message}");
            return 21;
        }
    }

    private static string GetAndValidateInstallDirectory(
        string? executablePathOverride,
        bool requireInteractive)
    {
        if (!OperatingSystem.IsWindows() || !Environment.Is64BitOperatingSystem ||
            (requireInteractive && !Environment.UserInteractive))
        {
            throw new PackageVerificationException("O-46 Maintenance requires an interactive x64 Windows session.");
        }

        var programFiles = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
        if (string.IsNullOrWhiteSpace(programFiles))
        {
            throw new PackageVerificationException("The Windows Program Files directory is unavailable.");
        }

        var expected = Path.GetFullPath(Path.Combine(programFiles, "MD-Gsm", "Maintenance"));
        var actual = executablePathOverride is null
            ? Path.GetFullPath(AppContext.BaseDirectory.TrimEnd(Path.DirectorySeparatorChar))
            : Path.GetFullPath(Path.GetDirectoryName(Path.GetFullPath(executablePathOverride))
                ?? throw new PackageVerificationException("The running executable directory is unavailable."));
        if (!string.Equals(actual, expected, StringComparison.OrdinalIgnoreCase))
        {
            throw new PackageVerificationException("O-46 Maintenance must run from its fixed Program Files installation directory.");
        }

        EnsureNoReparsePointInPath(actual, includeLeaf: true);
        return actual;
    }

    private static void EnsureSupportedWindowsHost(VerifiedMaintenancePackage package)
    {
        using var key = Registry.LocalMachine.OpenSubKey(
            @"SOFTWARE\Microsoft\Windows NT\CurrentVersion", writable: false)
            ?? throw new PackageVerificationException("The Windows version registry metadata is unavailable.");

        var productName = key.GetValue("ProductName") as string;
        var buildText = key.GetValue("CurrentBuildNumber") as string;
        var isSupportedWindowsProduct =
            productName?.Contains("Windows 10", StringComparison.OrdinalIgnoreCase) == true ||
            productName?.Contains("Windows 11", StringComparison.OrdinalIgnoreCase) == true ||
            productName?.Contains("Windows Server", StringComparison.OrdinalIgnoreCase) == true;

        if (!isSupportedWindowsProduct ||
            !int.TryParse(buildText, out var build) ||
            build < package.Manifest.MinimumWindowsBuild ||
            !package.Manifest.SupportedWindowsBuilds.Contains(build))
        {
            throw new PackageVerificationException("This Windows x64 edition/build is not in the signed O-46 compatibility allow-list.");
        }
    }

    private static InstalledPostgreSqlState LoadAndValidateInstalledDatabaseState()
    {
        var programData = Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData);
        if (string.IsNullOrWhiteSpace(programData))
        {
            throw new PackageVerificationException("The Windows ProgramData directory is unavailable.");
        }

        var stateDirectory = Path.GetFullPath(Path.Combine(
            programData, "MD-Gsm", "Provisioning", "PostgreSQL"));
        var statePath = Path.Combine(stateDirectory, "cluster-state.json");
        var credentialPath = Path.Combine(stateDirectory, "cluster-admin.dpapi");
        var postgresRoot = Path.GetFullPath(Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
            "MD-Gsm-PostgreSQL", "18"));
        var postgresDataDirectory = Path.GetFullPath(Path.Combine(
            programData, "MD-Gsm", "PostgreSQL", "18", "data"));
        var psqlPath = Path.Combine(postgresRoot, "bin", "psql.exe");
        var pgControlDataPath = Path.Combine(postgresRoot, "bin", "pg_controldata.exe");

        EnsureNoReparsePointInPath(stateDirectory, includeLeaf: true);
        EnsureNoReparsePointInPath(statePath, includeLeaf: true);
        EnsureNoReparsePointInPath(credentialPath, includeLeaf: true);
        EnsureNoReparsePointInPath(postgresRoot, includeLeaf: true);
        EnsureNoReparsePointInPath(postgresDataDirectory, includeLeaf: true);
        EnsureNoReparsePointInPath(psqlPath, includeLeaf: true);
        EnsureNoReparsePointInPath(pgControlDataPath, includeLeaf: true);

        if (!File.Exists(statePath) || !File.Exists(credentialPath) ||
            !File.Exists(psqlPath) || !File.Exists(pgControlDataPath))
        {
            throw new PackageVerificationException("The protected managed PostgreSQL installation state or fixed product binaries are missing.");
        }

        var json = File.ReadAllText(statePath);
        var state = JsonSerializer.Deserialize<InstalledPostgreSqlState>(
            json,
            new JsonSerializerOptions { PropertyNameCaseInsensitive = true })
            ?? throw new PackageVerificationException("The managed PostgreSQL installation state is empty or invalid.");

        if (!string.Equals(state.Status, "ready", StringComparison.Ordinal) ||
            !string.Equals(state.DatabaseName, PostgreSqlDatabase, StringComparison.Ordinal) ||
            !string.Equals(state.RuntimeLogin, "mdgsm_api_runtime", StringComparison.Ordinal) ||
            state.PostgreSqlMajor != 18 ||
            !string.Equals(state.PostgreSqlFullVersion, PostgreSqlFullVersion, StringComparison.Ordinal) ||
            !string.Equals(state.ServiceStartName, @"NT AUTHORITY\LocalService", StringComparison.OrdinalIgnoreCase) ||
            state.Port is < MinimumManagedPort or > MaximumManagedPort ||
            !System.Text.RegularExpressions.Regex.IsMatch(state.PostgreSqlSystemIdentifier ?? string.Empty, @"^\d{10,20}$") ||
            !Guid.TryParseExact(state.InstallationId, "D", out _) ||
            !System.Text.RegularExpressions.Regex.IsMatch(state.InstallationId ?? string.Empty,
                @"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$") ||
            string.IsNullOrWhiteSpace(state.ProvisioningAdminSid))
        {
            throw new PackageVerificationException("The managed PostgreSQL state does not match the fixed MD-Gsm installation contract.");
        }

        using var identity = WindowsIdentity.GetCurrent();
        var currentSid = identity.User?.Value
            ?? throw new PackageVerificationException("The current Windows identity has no SID.");
        if (!new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator) ||
            !string.Equals(currentSid, state.ProvisioningAdminSid, StringComparison.Ordinal))
        {
            throw new PackageVerificationException("Only the original local administrator recorded by Central Setup may run local O-46 DBA Maintenance.");
        }

        // LocalMachine DPAPI is machine-scoped, so the file ACL is part of the
        // credential boundary. Verify it independently before the secret is read.
        ProvisioningStateAcl.Verify(stateDirectory, isDirectory: true, expectedAdminSid: currentSid);
        ProvisioningStateAcl.Verify(statePath, isDirectory: false, expectedAdminSid: currentSid);
        ProvisioningStateAcl.Verify(credentialPath, isDirectory: false, expectedAdminSid: currentSid);

        using (var postgresService = new ServiceController(PostgreSqlServiceName))
        {
            postgresService.Refresh();
            if (postgresService.Status != ServiceControllerStatus.Running)
            {
                throw new PackageVerificationException("The product-managed PostgreSQL 18.7 Windows service is not running.");
            }
        }

        using (var serviceKey = Registry.LocalMachine.OpenSubKey(
                   $@"SYSTEM\CurrentControlSet\Services\{PostgreSqlServiceName}", writable: false)
               ?? throw new PackageVerificationException("The product-managed PostgreSQL service registration is missing."))
        {
            var imagePath = serviceKey.GetValue("ImagePath") as string;
            var serviceAccount = serviceKey.GetValue("ObjectName") as string;
            var expectedPgCtl = Path.GetFullPath(Path.Combine(postgresRoot, "bin", "pg_ctl.exe"));
            if (string.IsNullOrWhiteSpace(imagePath) ||
                !imagePath.Contains(expectedPgCtl, StringComparison.OrdinalIgnoreCase) ||
                !imagePath.Contains(postgresDataDirectory, StringComparison.OrdinalIgnoreCase) ||
                !string.Equals(serviceAccount, state.ServiceStartName, StringComparison.OrdinalIgnoreCase))
            {
                throw new PackageVerificationException("The PostgreSQL service does not point to this installation's fixed product binaries/data directory and service identity.");
            }
        }

        return state with
        {
            StatePath = statePath,
            CredentialPath = credentialPath,
            PostgreSqlRoot = postgresRoot,
            PostgreSqlDataDirectory = postgresDataDirectory,
            PsqlPath = psqlPath,
            PgControlDataPath = pgControlDataPath
        };
    }

    private static void EnsureNoReparsePointInPath(string path, bool includeLeaf)
    {
        var fullPath = Path.GetFullPath(path);
        var cursor = new DirectoryInfo(fullPath);
        if (File.Exists(fullPath))
        {
            if (includeLeaf && (File.GetAttributes(fullPath) & FileAttributes.ReparsePoint) != 0)
            {
                throw new PackageVerificationException("A fixed O-46 installation resource is a reparse point.");
            }

            cursor = cursor.Parent;
        }

        while (cursor is not null)
        {
            if (cursor.Exists && (cursor.Attributes & FileAttributes.ReparsePoint) != 0)
            {
                throw new PackageVerificationException("A fixed O-46 installation path contains a reparse point.");
            }

            cursor = cursor.Parent;
        }
    }

    private static string UnprotectClusterAdminPassword(InstalledPostgreSqlState state)
    {
        var cipher = File.ReadAllBytes(state.CredentialPath);
        byte[]? plain = null;
        try
        {
            plain = ProtectedData.Unprotect(
                cipher, optionalEntropy: null, DataProtectionScope.LocalMachine);
            using var document = JsonDocument.Parse(plain);
            if (!document.RootElement.TryGetProperty("SuperuserPassword", out var passwordElement) ||
                passwordElement.ValueKind != JsonValueKind.String ||
                string.IsNullOrWhiteSpace(passwordElement.GetString()))
            {
                throw new PackageVerificationException("The protected Central Setup cluster credential is invalid.");
            }

            return passwordElement.GetString()!;
        }
        catch (CryptographicException ex)
        {
            throw new PackageVerificationException("The protected Central Setup PostgreSQL credential could not be unprotected under this Windows installation.", ex);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(cipher);
            if (plain is not null)
            {
                CryptographicOperations.ZeroMemory(plain);
            }
        }
    }

    private sealed class FixedOperationRunner
    {
        public async Task RunAsync(
            string operation,
            VerifiedMaintenancePackage package,
            InstalledPostgreSqlState database)
        {
            await VerifyPsqlClientVersionAsync(database.PsqlPath).ConfigureAwait(false);

            if (MutatingOperations.Contains(operation))
            {
                EnsureApiServiceStopped();
                RequireExplicitConfirmation(operation);
            }

            var sqlFileName = OperationSqlFiles[operation];
            var sqlPath = Path.GetFullPath(Path.Combine(package.InstallDirectory, "sql", sqlFileName));
            var sqlRoot = Path.GetFullPath(Path.Combine(package.InstallDirectory, "sql")) + Path.DirectorySeparatorChar;
            if (!sqlPath.StartsWith(sqlRoot, StringComparison.OrdinalIgnoreCase) ||
                !File.Exists(sqlPath) ||
                (File.GetAttributes(sqlPath) & FileAttributes.ReparsePoint) != 0)
            {
                throw new PackageVerificationException("The fixed signed SQL resource is missing or has an invalid path.");
            }

            var password = UnprotectClusterAdminPassword(database);
            try
            {
                await VerifyDatabaseIdentityAsync(database, password).ConfigureAwait(false);

                Console.WriteLine($"O-46 package {package.PackageVersion} verified.");
                Console.WriteLine($"Source commit: {package.SourceCommitSha}");
                Console.WriteLine($"Package SHA-256: {package.PackageSha256}");
                Console.WriteLine($"Signer certificate SHA-256: {package.SignerCertificateSha256}");
                Console.WriteLine($"Starting fixed operation {operation} against the verified local MD-Gsm PostgreSQL 18.7 cluster.");
                Console.WriteLine("The cluster credential was read from Central Setup's protected local store; it is not requested, logged or passed as a process argument.");

                await RunPsqlAsync(
                    database,
                    password,
                    [
                        "-X", "-w",
                        "-h", "127.0.0.1",
                        "-p", database.Port.ToString(System.Globalization.CultureInfo.InvariantCulture),
                        "-U", PostgreSqlMaintenanceUser,
                        "-d", PostgreSqlDatabase,
                        "-v", "ON_ERROR_STOP=1",
                        "-f", sqlPath
                    ],
                    "The fixed O-46 PostgreSQL operation").ConfigureAwait(false);

                Console.WriteLine($"PASS: fixed O-46 operation {operation} completed.");
            }
            finally
            {
                // Strings cannot be zeroed in managed memory. The plaintext byte
                // buffers are zeroed by DPAPI unprotection and PGPASSWORD is scoped
                // only to the child process environment, then removed immediately.
                password = string.Empty;
            }
        }

        private static async Task VerifyPsqlClientVersionAsync(string psqlPath)
        {
            var startInfo = new ProcessStartInfo
            {
                FileName = psqlPath,
                UseShellExecute = false,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                CreateNoWindow = true
            };

            ClearPostgresEnvironment(startInfo);
            startInfo.ArgumentList.Add("--version");

            using var process = Process.Start(startInfo)
                ?? throw new PackageVerificationException("The product-managed PostgreSQL client version could not be queried.");
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(10));
            try
            {
                await process.WaitForExitAsync(timeout.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                process.Kill(entireProcessTree: true);
                throw new PackageVerificationException("The product-managed PostgreSQL client version check timed out.");
            }

            var output = await process.StandardOutput.ReadToEndAsync().ConfigureAwait(false);
            _ = await process.StandardError.ReadToEndAsync().ConfigureAwait(false);
            if (process.ExitCode != 0 ||
                !string.Equals(output.Trim(), $"psql (PostgreSQL) {PostgreSqlFullVersion}", StringComparison.Ordinal))
            {
                throw new PackageVerificationException("Only the exact product-managed PostgreSQL 18.7 client is supported.");
            }
        }

        private static async Task VerifyDatabaseIdentityAsync(InstalledPostgreSqlState database, string password)
        {
            const string identityQuery =
                "SELECT session_user || '|' || current_user || '|' || current_database() || '|' || " +
                "split_part(current_setting('server_version'), ' ', 1) || '|' || " +
                "pg_catalog.host(pg_catalog.inet_server_addr()) || '|' || " +
                "(SELECT system_identifier::text FROM pg_catalog.pg_control_system());";

            var output = await RunPsqlAsync(
                database,
                password,
                [
                    "-X", "-w",
                    "-h", "127.0.0.1",
                    "-p", database.Port.ToString(System.Globalization.CultureInfo.InvariantCulture),
                    "-U", PostgreSqlMaintenanceUser,
                    "-d", PostgreSqlDatabase,
                    "-t", "-A", "-q",
                    "-c", identityQuery
                ],
                "The local PostgreSQL installation identity check").ConfigureAwait(false);

            var expected =
                $"postgres|postgres|{PostgreSqlDatabase}|{PostgreSqlFullVersion}|127.0.0.1|{database.PostgreSqlSystemIdentifier}";
            if (!string.Equals(output.Trim(), expected, StringComparison.Ordinal))
            {
                throw new PackageVerificationException("The live PostgreSQL server/database/version/loopback/cluster identity tuple does not match the protected Central Setup state.");
            }
        }

        private static async Task<string> RunPsqlAsync(
            InstalledPostgreSqlState database,
            string password,
            IReadOnlyList<string> arguments,
            string operationDescription)
        {
            var startInfo = new ProcessStartInfo
            {
                FileName = database.PsqlPath,
                WorkingDirectory = database.PostgreSqlRoot,
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true
            };

            ClearPostgresEnvironment(startInfo);
            startInfo.Environment["PGPASSWORD"] = password;
            try
            {
                foreach (var argument in arguments)
                {
                    startInfo.ArgumentList.Add(argument);
                }

                using var process = Process.Start(startInfo)
                    ?? throw new InvalidOperationException("The product-managed PostgreSQL client process could not be started.");
                var stdoutTask = process.StandardOutput.ReadToEndAsync();
                var stderrTask = process.StandardError.ReadToEndAsync();
                using var timeout = new CancellationTokenSource(TimeSpan.FromMinutes(10));
                try
                {
                    await process.WaitForExitAsync(timeout.Token).ConfigureAwait(false);
                }
                catch (OperationCanceledException)
                {
                    process.Kill(entireProcessTree: true);
                    throw new PackageVerificationException($"{operationDescription} timed out; no further SQL operation was attempted.");
                }

                var stdout = await stdoutTask.ConfigureAwait(false);
                _ = await stderrTask.ConfigureAwait(false);
                if (process.ExitCode != 0)
                {
                    // Database diagnostics may contain object names or environment
                    // details. Preserve only the exit code in operator-visible output.
                    throw new InvalidOperationException($"{operationDescription} failed with psql exit code {process.ExitCode}; raw diagnostics were discarded.");
                }

                return stdout;
            }
            finally
            {
                // Do not retain the secret in the managed child-process environment block.
                startInfo.Environment.Remove("PGPASSWORD");
            }
        }

        private static void ClearPostgresEnvironment(ProcessStartInfo startInfo)
        {
            foreach (var key in startInfo.Environment.Keys
                         .Where(name => name.StartsWith("PG", StringComparison.OrdinalIgnoreCase)).ToArray())
            {
                startInfo.Environment.Remove(key);
            }
        }

        private static void EnsureApiServiceStopped()
        {
            using var service = new ServiceController(ApiServiceName);
            service.Refresh();
            if (service.Status != ServiceControllerStatus.Stopped)
            {
                throw new PackageVerificationException("Stop the MDGsmApi Windows Service before this mutating O-46 operation.");
            }
        }

        private static void RequireExplicitConfirmation(string operation)
        {
            var expected = $"CONFIRM {operation.ToUpperInvariant()} mdgsm";
            Console.WriteLine("This operation may change the central O-46 PostgreSQL security state.");
            Console.WriteLine($"Type exactly '{expected}' to continue. Any other input aborts.");
            Console.Write("> ");
            var supplied = Console.ReadLine();
            if (!string.Equals(supplied, expected, StringComparison.Ordinal))
            {
                throw new PackageVerificationException("The explicit local maintenance confirmation was not supplied.");
            }
        }
    }

    private sealed record InstalledPostgreSqlState
    {
        public string Status { get; init; } = string.Empty;
        public string DatabaseName { get; init; } = string.Empty;
        public string RuntimeLogin { get; init; } = string.Empty;
        public int PostgreSqlMajor { get; init; }
        public string PostgreSqlFullVersion { get; init; } = string.Empty;
        public string ServiceStartName { get; init; } = string.Empty;
        public int Port { get; init; }
        public string PostgreSqlSystemIdentifier { get; init; } = string.Empty;
        public string InstallationId { get; init; } = string.Empty;
        public string ProvisioningAdminSid { get; init; } = string.Empty;

        public string StatePath { get; init; } = string.Empty;
        public string CredentialPath { get; init; } = string.Empty;
        public string PostgreSqlRoot { get; init; } = string.Empty;
        public string PostgreSqlDataDirectory { get; init; } = string.Empty;
        public string PsqlPath { get; init; } = string.Empty;
        public string PgControlDataPath { get; init; } = string.Empty;
    }
}
