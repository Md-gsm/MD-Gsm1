using System.Security.Cryptography;
using System.Text;
using Microsoft.Extensions.Configuration;
using MDGsm.AuditSecurity.Contracts;
using Npgsql;

namespace MDGsm.Infrastructure.Persistence;

/// <summary>
/// Loads the central AuditSecurity ingestion credential from a DPAPI LocalMachine-protected file.
/// This credential is distinct from API runtime, migration, bootstrap and source Outbox worker
/// identities. File ACLs remain mandatory; DPAPI LocalMachine is not an ACL substitute.
/// </summary>
public static class ProtectedAuditLedgerIngestionConnectionStringConfiguration
{
    public const string ProtectedFileConfigurationKey =
        "AuditSecurity:Ingestion:ProtectedConnectionFile";
    public const string ConnectionStringKey =
        "AuditSecurity:Ingestion:ConnectionString";

    private static readonly HashSet<string> ProhibitedLogins = new(StringComparer.OrdinalIgnoreCase)
    {
        "postgres",
        "mdgsm_api_runtime",
        "mdgsm_runtime",
        "migration_runner",
        "mdgsm_schema_owner",
        "audit_delivery_worker"
    };

    public static IConfigurationBuilder AddProtectedAuditLedgerIngestionConnectionString(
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
                    "The protected AuditSecurity ingestion connection is Windows-only.");
            if (!File.Exists(path))
                throw new InvalidOperationException(
                    "The protected AuditSecurity ingestion connection file is missing.");

            byte[]? ciphertext = null;
            byte[]? plaintext = null;
            try
            {
                ciphertext = File.ReadAllBytes(path);
                if (ciphertext.Length is < 32 or > 16384)
                    throw new InvalidOperationException(
                        "The protected AuditSecurity ingestion connection file has an invalid size.");

                plaintext = ProtectedData.Unprotect(
                    ciphertext, optionalEntropy: null, DataProtectionScope.LocalMachine);
                var connectionString = new UTF8Encoding(false, true).GetString(plaintext);
                var parsed = new NpgsqlConnectionStringBuilder(connectionString);

                if (parsed.Host is not ("127.0.0.1" or "::1" or "localhost")
                    || parsed.Port is < 1 or > 65535
                    || !string.Equals(parsed.Database, "mdgsm", StringComparison.Ordinal)
                    || string.IsNullOrWhiteSpace(parsed.Username)
                    || !string.Equals(
                        parsed.Username,
                        AuditEventIngestionIdentity.PostgreSqlLogin,
                        StringComparison.Ordinal)
                    || ProhibitedLogins.Contains(parsed.Username)
                    || string.IsNullOrWhiteSpace(parsed.Password)
                    || parsed.Pooling is false
                    || parsed.MaxPoolSize > 20)
                {
                    throw new InvalidOperationException(
                        "The protected AuditSecurity ingestion connection does not match the dedicated local ingestion identity contract.");
                }

                parsed.ApplicationName = "MDGsm.AuditSecurity.Ingestion";
                Data[ConnectionStringKey] = parsed.ConnectionString;
            }
            catch (CryptographicException)
            {
                throw new InvalidOperationException(
                    "The protected AuditSecurity ingestion connection cannot be decrypted by this machine.");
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
