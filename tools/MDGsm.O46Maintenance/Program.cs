using System.Diagnostics;
using System.ServiceProcess;
using Microsoft.Win32;
using System.Runtime.Versioning;

namespace MDGsm.O46Maintenance;

[SupportedOSPlatform("windows")]
internal static class Program
{
    private const string ArchiveFileName = "O46-Maintenance.package.zip";
    private const string ApiServiceName = "MDGsmApi";
    private const int PostgreSqlPort = 5432;
    private const string PostgreSqlDatabase = "mdgsm";
    private const string PostgreSqlMaintenanceUser = "postgres";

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

    public static async Task<int> Main(string[] args)
    {
        if (args.Length != 1 || !OperationSqlFiles.ContainsKey(args[0]))
        {
            Console.Error.WriteLine("REFUSED: exactly one fixed O-46 operation is required. No other arguments are accepted.");
            return 64;
        }

        try
        {
            var installDirectory = GetAndValidateInstallDirectory();
            var packageArchive = Path.Combine(installDirectory, ArchiveFileName);
            var executablePath = Environment.ProcessPath
                ?? throw new PackageVerificationException("The running executable path is unavailable.");

            // This verification occurs before Windows host checks that could
            // lead to a DBA prompt, before service inspection for mutations,
            // and before any PostgreSQL process or connection is opened.
            var verifier = new MaintenancePackageVerifier(new WindowsRegistryTrustPolicyProvider());
            var verifiedPackage = verifier.Verify(packageArchive, executablePath);

            EnsureSupportedWindowsServer(verifiedPackage);
            var runner = new FixedOperationRunner();
            await runner.RunAsync(args[0], verifiedPackage).ConfigureAwait(false);
            return 0;
        }
        catch (PackageVerificationException ex)
        {
            Console.Error.WriteLine($"REFUSED: {ex.Message}");
            return 20;
        }
        catch (Exception ex) when (ex is InvalidOperationException or IOException or
                                   UnauthorizedAccessException or System.ComponentModel.Win32Exception)
        {
            Console.Error.WriteLine($"FAILED CLOSED: {ex.Message}");
            return 21;
        }
    }

    private static string GetAndValidateInstallDirectory()
    {
        if (!OperatingSystem.IsWindows() || !Environment.Is64BitOperatingSystem || !Environment.UserInteractive)
        {
            throw new PackageVerificationException("O-46 Maintenance requires an interactive x64 Windows Server session.");
        }

        var programFiles = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
        if (string.IsNullOrWhiteSpace(programFiles))
        {
            throw new PackageVerificationException("The Windows Program Files directory is unavailable.");
        }

        var expected = Path.GetFullPath(Path.Combine(programFiles, "MD-Gsm", "Maintenance"));
        var actual = Path.GetFullPath(AppContext.BaseDirectory.TrimEnd(Path.DirectorySeparatorChar));
        if (!string.Equals(actual, expected, StringComparison.OrdinalIgnoreCase))
        {
            throw new PackageVerificationException("O-46 Maintenance must run from its fixed Program Files installation directory.");
        }

        var cursor = new DirectoryInfo(actual);
        while (cursor is not null)
        {
            if (cursor.Exists && (cursor.Attributes & FileAttributes.ReparsePoint) != 0)
            {
                throw new PackageVerificationException("The fixed O-46 installation path contains a reparse point.");
            }

            cursor = cursor.Parent;
        }

        return actual;
    }

    private static void EnsureSupportedWindowsServer(VerifiedMaintenancePackage package)
    {
        using var key = Registry.LocalMachine.OpenSubKey(
            @"SOFTWARE\Microsoft\Windows NT\CurrentVersion", writable: false)
            ?? throw new PackageVerificationException("The Windows version registry metadata is unavailable.");

        var productName = key.GetValue("ProductName") as string;
        var buildText = key.GetValue("CurrentBuildNumber") as string;
        if (productName is null ||
            !productName.Contains("Windows Server", StringComparison.OrdinalIgnoreCase) ||
            !int.TryParse(buildText, out var build) ||
            build < package.Manifest.MinimumWindowsServerBuild ||
            !package.Manifest.SupportedWindowsServerBuilds.Contains(build))
        {
            throw new PackageVerificationException("This Windows Server edition/build is not in the signed package compatibility allow-list.");
        }
    }

    private sealed class FixedOperationRunner
    {
        public async Task RunAsync(string operation, VerifiedMaintenancePackage package)
        {
            var psqlPath = GetFixedPsqlPath();
            await VerifyPsqlClientVersionAsync(psqlPath).ConfigureAwait(false);

            if (operation is "Provision" or "Install" or "Activate" or "Revoke")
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

            Console.WriteLine($"O-46 package {package.PackageVersion} verified.");
            Console.WriteLine($"Source commit: {package.SourceCommitSha}");
            Console.WriteLine($"Package SHA-256: {package.PackageSha256}");
            Console.WriteLine($"Signer certificate SHA-256: {package.SignerCertificateSha256}");
            Console.WriteLine($"Starting fixed operation {operation} against local PostgreSQL 18.");
            Console.WriteLine("The PostgreSQL cluster-superuser password is entered only in the interactive psql prompt and is not passed as an argument or environment value.");

            var startInfo = new ProcessStartInfo
            {
                FileName = psqlPath,
                WorkingDirectory = package.InstallDirectory,
                UseShellExecute = false,
                CreateNoWindow = false
            };

            foreach (var key in startInfo.Environment.Keys
                         .Where(name => name.StartsWith("PG", StringComparison.OrdinalIgnoreCase)).ToArray())
            {
                startInfo.Environment.Remove(key);
            }

            startInfo.ArgumentList.Add("-X");
            startInfo.ArgumentList.Add("-h");
            startInfo.ArgumentList.Add("127.0.0.1");
            startInfo.ArgumentList.Add("-p");
            startInfo.ArgumentList.Add(PostgreSqlPort.ToString(System.Globalization.CultureInfo.InvariantCulture));
            startInfo.ArgumentList.Add("-U");
            startInfo.ArgumentList.Add(PostgreSqlMaintenanceUser);
            startInfo.ArgumentList.Add("-d");
            startInfo.ArgumentList.Add(PostgreSqlDatabase);
            startInfo.ArgumentList.Add("-W");
            startInfo.ArgumentList.Add("-v");
            startInfo.ArgumentList.Add("ON_ERROR_STOP=1");
            startInfo.ArgumentList.Add("-f");
            startInfo.ArgumentList.Add(sqlPath);

            using var process = Process.Start(startInfo)
                ?? throw new InvalidOperationException("The fixed PostgreSQL client process could not be started.");
            await process.WaitForExitAsync().ConfigureAwait(false);
            if (process.ExitCode != 0)
            {
                throw new InvalidOperationException($"The fixed O-46 PostgreSQL operation failed with exit code {process.ExitCode}.");
            }

            Console.WriteLine($"PASS: fixed O-46 operation {operation} completed.");
        }

        private static string GetFixedPsqlPath()
        {
            var programFiles = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
            var path = Path.Combine(programFiles, "PostgreSQL", "18", "bin", "psql.exe");
            if (!File.Exists(path) || (File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0)
            {
                throw new PackageVerificationException("The fixed PostgreSQL 18 client is missing from Program Files.");
            }

            return path;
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

            foreach (var key in startInfo.Environment.Keys
                         .Where(name => name.StartsWith("PG", StringComparison.OrdinalIgnoreCase)).ToArray())
            {
                startInfo.Environment.Remove(key);
            }

            startInfo.ArgumentList.Add("--version");
            using var process = Process.Start(startInfo)
                ?? throw new PackageVerificationException("The fixed PostgreSQL client version could not be queried.");

            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(10));
            try
            {
                await process.WaitForExitAsync(timeout.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                process.Kill(entireProcessTree: true);
                throw new PackageVerificationException("The fixed PostgreSQL client version check timed out.");
            }

            var output = await process.StandardOutput.ReadToEndAsync().ConfigureAwait(false);
            if (process.ExitCode != 0 ||
                !output.Trim().StartsWith("psql (PostgreSQL) 18.", StringComparison.Ordinal))
            {
                throw new PackageVerificationException("Only the fixed PostgreSQL 18 psql client is supported.");
            }
        }

        private static void EnsureApiServiceStopped()
        {
            var service = ServiceController.GetServices()
                .FirstOrDefault(candidate => string.Equals(candidate.ServiceName, ApiServiceName, StringComparison.OrdinalIgnoreCase));
            if (service is null)
            {
                return;
            }

            using (service)
            {
                if (service.Status != ServiceControllerStatus.Stopped)
                {
                    throw new PackageVerificationException("Stop the MDGsmApi Windows Service before this mutating O-46 operation.");
                }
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
}
