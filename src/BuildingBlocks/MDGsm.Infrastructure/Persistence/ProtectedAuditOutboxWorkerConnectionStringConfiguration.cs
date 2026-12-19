using System.Security.Cryptography;
using System.Text;
using MDGsm.AuditSecurity.Contracts;
using Microsoft.Extensions.Configuration;
using Npgsql;

namespace MDGsm.Infrastructure.Persistence;

/// <summary>
/// Loads only the source Outbox worker credential from a DPAPI LocalMachine-protected file.
/// The file ACL must grant read access only to SYSTEM, Administrators and the exact MDGsmApi
/// service SID. DPAPI LocalMachine does not replace the file ACL.
/// </summary>
public static class ProtectedAuditOutboxWorkerConnectionStringConfiguration
{
    public const string ProtectedFileConfigurationKey =
        "AuditSecurity:OutboxWorker:ProtectedConnectionFile";
    public const string ConnectionStringKey =
        "AuditSecurity:OutboxWorker:ConnectionString";

    public static IConfigurationBuilder AddProtectedAuditOutboxWorkerConnectionString(
        this IConfigurationBuilder builder,
        string protectedFilePath)
    {
        ArgumentNullException.ThrowIfNull(builder);
        ArgumentException.ThrowIfNullOrWhiteSpace(protectedFilePath);
        builder.Add(new ProtectedConnectionSource(Path.GetFullPath(protectedFilePath)));
        return builder;
    }

    private sealed class ProtectedConnectionSource(string path) : IConfigurationSource
    {
        public IConfigurationProvider Build(IConfigurationBuilder builder) =>
            new ProtectedConnectionProvider(path);
    }

    private sealed class ProtectedConnectionProvider(string path) : ConfigurationProvider
    {
        public override void Load()
        {
            if (!OperatingSystem.IsWindows())
                throw new PlatformNotSupportedException(
                    "The protected AuditSecurity Outbox worker connection is Windows-only.");
            if (!File.Exists(path))
                throw new InvalidOperationException(
                    "The protected AuditSecurity Outbox worker connection file is missing.");

            byte[]? ciphertext = null;
            byte[]? plaintext = null;
            try
            {
                ciphertext = File.ReadAllBytes(path);
                if (ciphertext.Length is < 32 or > 16384)
                    throw new InvalidOperationException(
                        "The protected AuditSecurity Outbox worker connection file has an invalid size.");

                plaintext = ProtectedData.Unprotect(
                    ciphertext, optionalEntropy: null, DataProtectionScope.LocalMachine);
                var connectionString = new UTF8Encoding(false, true).GetString(plaintext);
                var parsed = new NpgsqlConnectionStringBuilder(connectionString);

                if (parsed.Host is not ("127.0.0.1" or "::1" or "localhost")
                    || parsed.Port is < 1 or > 65535
                    || !string.Equals(parsed.Database, "mdgsm", StringComparison.Ordinal)
                    || !string.Equals(
                        parsed.Username,
                        AuditEventOutboxWorkerIdentity.PostgreSqlLogin,
                        StringComparison.Ordinal)
                    || string.IsNullOrWhiteSpace(parsed.Password)
                    || parsed.Pooling is false
                    || parsed.MaxPoolSize > 20)
                {
                    throw new InvalidOperationException(
                        "The protected connection does not match the dedicated local Audit delivery worker identity.");
                }

                parsed.ApplicationName = "MDGsm.AuditSecurity.OutboxWorker";
                Data[ConnectionStringKey] = parsed.ConnectionString;
            }
            catch (CryptographicException)
            {
                throw new InvalidOperationException(
                    "The protected AuditSecurity Outbox worker connection cannot be decrypted by this machine.");
            }
            finally
            {
                if (ciphertext is not null)
                    CryptographicOperations.ZeroMemory(ciphertext);
                if (plaintext is not null)
                    CryptographicOperations.ZeroMemory(plaintext);
            }
        }
    }
}
