using MDGsm.AuditSecurity.Application;
using MDGsm.AuditSecurity.Contracts;
using MDGsm.Api.AuditSecurity;
using MDGsm.AuditSecurity.Domain;
using MDGsm.Infrastructure.AuditSecurity;
using Npgsql;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace MDGsm.Domain.Tests.Security;

/// <summary>
/// Exercises the actual migrated AuditSecurity schema on a marked disposable PostgreSQL database.
/// The test is explicitly enabled by the Linux/Windows migration workflows and never targets a
/// production connection or provisions a production identity.
/// </summary>
[Collection("IdentityAccessPostgres")]
public sealed class AuditSecurityLedgerMigrationIntegrationTests
{
    [Fact]
    [Trait("Category", "Integration")]
    public async Task Migrations_0011_and_0022_provide_atomic_idempotent_ack_and_immutable_ledger()
    {
        if (!string.Equals(
            Environment.GetEnvironmentVariable("MDGSM_AUDITSECURITY_MIGRATION_PROOF"),
            "true",
            StringComparison.OrdinalIgnoreCase))
            return;

        var connectionString = Environment.GetEnvironmentVariable("IdentityAccessTestConnectionString");
        if (string.IsNullOrWhiteSpace(connectionString))
            throw new InvalidOperationException("The migrated disposable PostgreSQL connection is required.");

        var builder = new NpgsqlConnectionStringBuilder(connectionString);
        Assert.Contains(builder.Host, new[] { "127.0.0.1", "localhost", "::1" });
        Assert.Matches("^mdgsm_(?:ci|identityaccess)_disposable_[0-9]+_[0-9]+$", builder.Database);

        await using var adminDataSource = NpgsqlDataSource.Create(connectionString);
        await VerifyDisposableDatabaseAndMigrationsAsync(adminDataSource);
        await VerifyLeastPrivilegeBoundaryAsync(adminDataSource);
        await VerifyAppendAndDurableReplayAsync(connectionString, adminDataSource);
    }

    private static async Task VerifyDisposableDatabaseAndMigrationsAsync(NpgsqlDataSource dataSource)
    {
        await using var connection = await dataSource.OpenConnectionAsync();
        await using (var marker = new NpgsqlCommand(
            "SELECT shobj_description(oid, 'pg_database') FROM pg_database WHERE datname=current_database();",
            connection))
        {
            var value = await marker.ExecuteScalarAsync() as string;
            Assert.True(value?.StartsWith("MDGSM_DISPOSABLE_TEST_DB;", StringComparison.Ordinal) == true);
        }

        await using (var migrations = new NpgsqlCommand(
            "SELECT count(*) FROM mdgsm_migration_history WHERE migration_version IN (11,22);",
            connection))
        {
            Assert.Equal(2L, (long)(await migrations.ExecuteScalarAsync())!);
        }

        await using (var owner = new NpgsqlCommand(
            """
            SELECT r.rolname
            FROM pg_namespace n
            JOIN pg_roles r ON r.oid=n.nspowner
            WHERE n.nspname='audit_security';
            """,
            connection))
        {
            Assert.Equal("mdgsm_schema_owner", await owner.ExecuteScalarAsync() as string);
        }

        await using (var tables = new NpgsqlCommand(
            """
            SELECT count(*)
            FROM information_schema.tables
            WHERE table_schema='audit_security'
              AND table_type='BASE TABLE'
              AND table_name IN ('stream_heads','events','acknowledgements');
            """,
            connection))
        {
            Assert.Equal(3L, (long)(await tables.ExecuteScalarAsync())!);
        }
    }

    private static async Task VerifyLeastPrivilegeBoundaryAsync(NpgsqlDataSource dataSource)
    {
        await using var connection = await dataSource.OpenConnectionAsync();
        await using var command = new NpgsqlCommand(
            """
            SELECT
                has_schema_privilege('mdgsm_runtime','audit_security','USAGE')
                OR has_table_privilege('mdgsm_runtime','audit_security.stream_heads','SELECT')
                OR has_table_privilege('mdgsm_runtime','audit_security.stream_heads','UPDATE')
                OR has_table_privilege('mdgsm_runtime','audit_security.events','SELECT')
                OR has_table_privilege('mdgsm_runtime','audit_security.events','INSERT')
                OR has_table_privilege('mdgsm_runtime','audit_security.acknowledgements','SELECT')
                OR has_table_privilege('mdgsm_runtime','audit_security.acknowledgements','INSERT');
            """,
            connection);
        Assert.False((bool)(await command.ExecuteScalarAsync())!);
    }

    private static async Task VerifyAppendAndDurableReplayAsync(
        string adminConnectionString,
        NpgsqlDataSource adminDataSource)
    {
        var databaseName = new NpgsqlConnectionStringBuilder(adminConnectionString).Database;
        if (string.IsNullOrWhiteSpace(databaseName))
            throw new InvalidOperationException("The migrated disposable database name is required.");

        var password = Convert.ToHexString(System.Security.Cryptography.RandomNumberGenerator.GetBytes(32));
        await CreateIngestionLoginAsync(adminConnectionString, databaseName, password);

        try
        {
            var ingestionBuilder = new NpgsqlConnectionStringBuilder(adminConnectionString)
            {
                Username = AuditEventIngestionIdentity.PostgreSqlLogin,
                Password = password,
                ApplicationName = "MDGsm.AuditSecurity.MigrationProof"
            };
            await using var ingestionDataSource = NpgsqlDataSource.Create(ingestionBuilder.ConnectionString);
            var privilegeVerifier = new AuditSecurityIngestionDatabasePrivilegeVerifier(
                ingestionDataSource,
                "audit_security",
                databaseName,
                NullLogger<AuditSecurityIngestionDatabasePrivilegeVerifier>.Instance);
            await privilegeVerifier.VerifyAsync(CancellationToken.None);

            var store = new PostgresAuditEventStore(ingestionDataSource);
            var appender = new AuditEventAppender(store, new EmptyOnlyAuditEventMetadataPolicy());
            var eventId = Guid.CreateVersion7();
            var streamId = Guid.CreateVersion7();
            var intent = new AuditEventIntent(
                eventId,
                streamId,
                1,
                1,
                "SHA-256",
                "security.delivery.migration.proof",
                DateTimeOffset.UtcNow,
                "service",
                Guid.CreateVersion7(),
                null,
                null,
                "AuditSecurity",
                Guid.CreateVersion7(),
                Guid.CreateVersion7(),
                null,
                "succeeded",
                new Dictionary<string, string>(StringComparer.Ordinal));

            var first = await appender.AppendAsync(intent, CancellationToken.None);
            Assert.False(first.Duplicate);
            Assert.Equal(1L, first.Sequence);

            var storedReceipt = await ReadAcknowledgementAsync(ingestionDataSource, eventId);
            Assert.Equal(1L, storedReceipt.Count);
            Assert.Equal(first.Sequence, storedReceipt.Sequence);
            Assert.Equal(first.IntentDigestHex, storedReceipt.IntentDigestHex);
            Assert.Equal(first.EventHashHex, storedReceipt.EventHashHex);

            var replay = await appender.AppendAsync(intent, CancellationToken.None);
            Assert.True(replay.Duplicate);
            Assert.Equal(first.Sequence, replay.Sequence);
            Assert.Equal(first.EventHashHex, replay.EventHashHex);
            Assert.Equal(first.IntentDigestHex, replay.IntentDigestHex);

            var afterReplay = await ReadAcknowledgementAsync(ingestionDataSource, eventId);
            Assert.Equal(1L, afterReplay.Count);
            Assert.Equal(storedReceipt.Sequence, afterReplay.Sequence);
            Assert.Equal(storedReceipt.IntentDigestHex, afterReplay.IntentDigestHex);
            Assert.Equal(storedReceipt.EventHashHex, afterReplay.EventHashHex);

            await AssertPermissionDeniedAsync(
                ingestionDataSource,
                "UPDATE audit_security.events SET outcome_code='tampered' WHERE event_id=@event_id;",
                eventId);
            await AssertPermissionDeniedAsync(
                ingestionDataSource,
                "DELETE FROM audit_security.acknowledgements WHERE event_id=@event_id;",
                eventId);
            await AssertPermissionDeniedAsync(
                ingestionDataSource,
                "TRUNCATE TABLE audit_security.events;",
                null);
            await AssertPermissionDeniedAsync(
                ingestionDataSource,
                "TRUNCATE TABLE audit_security.acknowledgements;",
                null);

            // The object-owner test separately proves that immutable triggers still reject
            // mutation even for an administrative connection with broad PostgreSQL privileges.
            await AssertMutationRejectedAsync(
                adminDataSource,
                "UPDATE audit_security.events SET outcome_code='tampered' WHERE event_id=@event_id;",
                eventId);
            await AssertMutationRejectedAsync(
                adminDataSource,
                "DELETE FROM audit_security.acknowledgements WHERE event_id=@event_id;",
                eventId);
            // PostgreSQL checks inbound foreign keys before firing a single-table TRUNCATE.
            // Truncating both referenced ledger tables together reaches the immutable triggers,
            // proving SQLSTATE 55000 rather than accepting the unrelated FK SQLSTATE 0A000.
            await AssertMutationRejectedAsync(
                adminDataSource,
                "TRUNCATE TABLE audit_security.acknowledgements, audit_security.events;",
                null);

            var snapshot = await store.ReadSnapshotAsync(streamId, CancellationToken.None);
            Assert.Single(snapshot.Events);
            Assert.True(AuditHashChainVerifier.Verify(streamId, snapshot.Events, snapshot.Head).IsValid);
        }
        finally
        {
            await CleanupIngestionLoginAsync(adminConnectionString, databaseName);
        }
    }

    private static async Task CreateIngestionLoginAsync(
        string adminConnectionString,
        string databaseName,
        string password)
    {
        await using var connection = new NpgsqlConnection(adminConnectionString);
        await connection.OpenAsync();
        if (password.Length != 64 || password.Any(character =>
            !(character is >= '0' and <= '9' or >= 'A' and <= 'F')))
            throw new InvalidOperationException("The disposable ingestion password must be a random 256-bit HEX value.");
        var quotedDatabase = "\"" + databaseName.Replace("\"", "\"\"", StringComparison.Ordinal) + "\"";
        await using var command = new NpgsqlCommand($"""
            CREATE ROLE mdgsm_audit_security_ingest NOLOGIN NOINHERIT
                NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
            CREATE ROLE audit_security_ingest LOGIN INHERIT
                NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS
                PASSWORD '{password}';
            GRANT mdgsm_audit_security_ingest TO audit_security_ingest
                WITH ADMIN FALSE, INHERIT TRUE, SET TRUE;
            GRANT CONNECT ON DATABASE {quotedDatabase} TO audit_security_ingest;
            GRANT USAGE ON SCHEMA audit_security TO mdgsm_audit_security_ingest;
            GRANT SELECT, INSERT, UPDATE ON audit_security.stream_heads TO mdgsm_audit_security_ingest;
            GRANT SELECT, INSERT ON audit_security.events TO mdgsm_audit_security_ingest;
            GRANT SELECT, INSERT ON audit_security.acknowledgements TO mdgsm_audit_security_ingest;
            """, connection);
        await command.ExecuteNonQueryAsync();
    }

    private static async Task CleanupIngestionLoginAsync(
        string adminConnectionString,
        string databaseName)
    {
        await using var connection = new NpgsqlConnection(adminConnectionString);
        await connection.OpenAsync();
        var quotedDatabase = "\"" + databaseName.Replace("\"", "\"\"", StringComparison.Ordinal) + "\"";
        await using var command = new NpgsqlCommand($"""
            REVOKE ALL ON SCHEMA audit_security FROM mdgsm_audit_security_ingest;
            REVOKE ALL ON ALL TABLES IN SCHEMA audit_security FROM mdgsm_audit_security_ingest;
            REVOKE CONNECT ON DATABASE {quotedDatabase} FROM audit_security_ingest;
            REVOKE mdgsm_audit_security_ingest FROM audit_security_ingest;
            DROP ROLE IF EXISTS audit_security_ingest;
            DROP ROLE IF EXISTS mdgsm_audit_security_ingest;
            """, connection);
        await command.ExecuteNonQueryAsync();
    }

    private static async Task AssertPermissionDeniedAsync(
        NpgsqlDataSource dataSource,
        string sql,
        Guid? eventId)
    {
        await using var connection = await dataSource.OpenConnectionAsync();
        await using var command = new NpgsqlCommand(sql, connection);
        if (eventId.HasValue)
            command.Parameters.AddWithValue("event_id", eventId.Value);
        var exception = await Assert.ThrowsAsync<PostgresException>(
            () => command.ExecuteNonQueryAsync());
        Assert.Equal("42501", exception.SqlState);
    }

    private static async Task<(long Count, long Sequence, string IntentDigestHex, string EventHashHex)>
        ReadAcknowledgementAsync(NpgsqlDataSource dataSource, Guid eventId)
    {
        await using var connection = await dataSource.OpenConnectionAsync();
        await using var command = new NpgsqlCommand(
            """
            SELECT count(*) OVER (),
                   stream_sequence,
                   upper(encode(intent_digest,'hex')),
                   upper(encode(event_hash,'hex'))
            FROM audit_security.acknowledgements
            WHERE event_id=@event_id;
            """,
            connection);
        command.Parameters.AddWithValue("event_id", eventId);
        await using var reader = await command.ExecuteReaderAsync();
        if (!await reader.ReadAsync())
            return (0, 0, string.Empty, string.Empty);
        return (reader.GetInt64(0), reader.GetInt64(1), reader.GetString(2), reader.GetString(3));
    }

    private static async Task AssertMutationRejectedAsync(
        NpgsqlDataSource dataSource,
        string sql,
        Guid? eventId)
    {
        await using var connection = await dataSource.OpenConnectionAsync();
        await using var command = new NpgsqlCommand(sql, connection);
        if (eventId.HasValue)
            command.Parameters.AddWithValue("event_id", eventId.Value);
        var exception = await Assert.ThrowsAsync<PostgresException>(
            () => command.ExecuteNonQueryAsync());
        Assert.Equal("55000", exception.SqlState);
    }
}
