using System.Buffers.Binary;
using System.Security.Cryptography;
using System.Text;
using Npgsql;
using Xunit;

namespace MDGsm.Domain.Tests.Organization;

/// <summary>
/// PostgreSQL engine-mechanics only. These tests do not model or create MD-Gsm
/// Organization tables, receipts, evaluators, migrations or application writers.
/// They run only against a marker-verified disposable PostgreSQL 18 database.
/// </summary>
public sealed class PostgresFirstRunEngineMechanicsTests
{
    [Fact]
    public void Installation_lock_key_matches_the_cross_platform_v1_vector()
    {
        var installationId = Guid.Parse("00000000-0000-7000-8000-000000000001");
        Assert.Equal(2540567020273093303L, GetInstallationLockKey(installationId));
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Advisory_lock_wait_then_read_committed_statement_sees_winner_commit()
    {
        await using var dataSource = await OpenMarkedDataSourceAsync();
        var table = "mdgsm_first_run_probe_" + Guid.NewGuid().ToString("N");
        var key = GetInstallationLockKey(Guid.CreateVersion7());

        await using (var setup = await dataSource.OpenConnectionAsync())
        await using (var create = new NpgsqlCommand($"CREATE TABLE public.{table} (marker text PRIMARY KEY);", setup))
            await create.ExecuteNonQueryAsync();

        try
        {
            await using var first = await dataSource.OpenConnectionAsync();
            await using var second = await dataSource.OpenConnectionAsync();
            await using var observer = await dataSource.OpenConnectionAsync();
            await using var firstTx = await first.BeginTransactionAsync(System.Data.IsolationLevel.ReadCommitted);
            await using var secondTx = await second.BeginTransactionAsync(System.Data.IsolationLevel.ReadCommitted);

            await AcquireLockAsync(first, firstTx, key);
            await using (var insert = new NpgsqlCommand($"INSERT INTO public.{table}(marker) VALUES ('committed-by-winner');", first, firstTx))
                await insert.ExecuteNonQueryAsync();

            var secondPid = await GetBackendPidAsync(second);
            var wait = AcquireLockAsync(second, secondTx, key);
            await WaitUntilBlockedByAsync(observer, secondPid, await GetBackendPidAsync(first));

            Assert.False(wait.IsCompleted);
            await firstTx.CommitAsync();
            await wait;

            await using var read = new NpgsqlCommand($"SELECT EXISTS (SELECT 1 FROM public.{table} WHERE marker = 'committed-by-winner');", second, secondTx);
            Assert.True((bool)(await read.ExecuteScalarAsync())!);
            await secondTx.CommitAsync();
        }
        finally
        {
            await using var cleanup = await dataSource.OpenConnectionAsync();
            await using var drop = new NpgsqlCommand($"DROP TABLE IF EXISTS public.{table};", cleanup);
            await drop.ExecuteNonQueryAsync();
        }
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Advisory_lock_timeout_returns_55P03_and_transaction_is_rolled_back()
    {
        await using var dataSource = await OpenMarkedDataSourceAsync();
        var key = GetInstallationLockKey(Guid.CreateVersion7());
        await using var first = await dataSource.OpenConnectionAsync();
        await using var second = await dataSource.OpenConnectionAsync();
        await using var firstTx = await first.BeginTransactionAsync();
        await using var secondTx = await second.BeginTransactionAsync();

        await AcquireLockAsync(first, firstTx, key);
        await using (var timeout = new NpgsqlCommand("SET LOCAL lock_timeout = '250ms';", second, secondTx))
            await timeout.ExecuteNonQueryAsync();

        var error = await Assert.ThrowsAsync<PostgresException>(() => AcquireLockAsync(second, secondTx, key));
        Assert.Equal("55P03", error.SqlState);

        await secondTx.RollbackAsync();
        await firstTx.RollbackAsync();
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Configured_non_superuser_test_identity_can_execute_builtin_advisory_lock_without_extra_grants()
    {
        var connectionString = Environment.GetEnvironmentVariable("MDGSM_FIRST_RUN_ACL_CONNECTION_STRING");
        Assert.False(string.IsNullOrWhiteSpace(connectionString),
            "The disposable least-privilege ACL connection string must be supplied by the CI runner.");

        await using var connection = new NpgsqlConnection(connectionString);
        await connection.OpenAsync();
        await using var command = new NpgsqlCommand("""
            SELECT session_user,
                   current_user,
                   r.rolsuper,
                   pg_catalog.has_function_privilege(
                       current_user,
                       'pg_catalog.pg_advisory_xact_lock(bigint)'::pg_catalog.regprocedure,
                       'EXECUTE')
              FROM pg_catalog.pg_roles AS r
             WHERE r.rolname = current_user;
            """, connection);
        await using var reader = await command.ExecuteReaderAsync();
        Assert.True(await reader.ReadAsync());
        var sessionUser = reader.GetString(0);
        var currentUser = reader.GetString(1);
        var isSuperuser = reader.GetBoolean(2);
        var canExecute = reader.GetBoolean(3);

        Assert.Equal(sessionUser, currentUser);
        Assert.False(isSuperuser);
        Assert.True(canExecute);
        Console.WriteLine($"FIRST_RUN_ENGINE_ACL session_user={sessionUser}; current_user={currentUser}; superuser={isSuperuser}; advisory_execute={canExecute}");
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Statement_timeout_returns_57014_and_aborts_the_transaction()
    {
        await using var dataSource = await OpenMarkedDataSourceAsync();
        await using var connection = await dataSource.OpenConnectionAsync();
        await using var transaction = await connection.BeginTransactionAsync();

        await using (var setTimeout = new NpgsqlCommand("SET LOCAL statement_timeout = '250ms';", connection, transaction))
            await setTimeout.ExecuteNonQueryAsync();

        var error = await Assert.ThrowsAsync<PostgresException>(async () =>
        {
            await using var sleep = new NpgsqlCommand("SELECT pg_catalog.pg_sleep(5);", connection, transaction);
            await sleep.ExecuteNonQueryAsync();
        });
        Assert.Equal("57014", error.SqlState);
        await transaction.RollbackAsync();
    }

    private static long GetInstallationLockKey(Guid installationId)
    {
        var canonical = installationId.ToString("D").ToLowerInvariant();
        var digest = SHA256.HashData(Encoding.UTF8.GetBytes(
            "mdgsm:organization:first-run:v1:" + canonical));
        return BinaryPrimitives.ReadInt64BigEndian(digest);
    }

    private static async Task AcquireLockAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        long key)
    {
        await using var command = new NpgsqlCommand(
            "SELECT pg_catalog.pg_advisory_xact_lock(@key);", connection, transaction);
        command.Parameters.AddWithValue("key", key);
        await command.ExecuteNonQueryAsync();
    }

    private static async Task<int> GetBackendPidAsync(NpgsqlConnection connection)
    {
        await using var command = new NpgsqlCommand("SELECT pg_catalog.pg_backend_pid();", connection);
        return Convert.ToInt32(await command.ExecuteScalarAsync());
    }

    private static async Task WaitUntilBlockedByAsync(
        NpgsqlConnection observer,
        int blockedPid,
        int blockerPid)
    {
        var deadline = DateTime.UtcNow.AddSeconds(8);
        while (DateTime.UtcNow < deadline)
        {
            await using var command = new NpgsqlCommand(
                "SELECT pg_catalog.pg_blocking_pids(@pid);", observer);
            command.Parameters.AddWithValue("pid", blockedPid);
            var blockers = (int[])(await command.ExecuteScalarAsync())!;
            if (blockers.Contains(blockerPid))
            {
                Console.WriteLine($"FIRST_RUN_ENGINE_BLOCKED blocked_pid={blockedPid}; blocker_pid={blockerPid}");
                return;
            }
            await Task.Delay(25);
        }

        throw new TimeoutException(
            $"PostgreSQL did not report backend {blockedPid} blocked by {blockerPid} through pg_blocking_pids().");
    }

    private static async Task<NpgsqlDataSource> OpenMarkedDataSourceAsync()
    {
        var connectionString = Environment.GetEnvironmentVariable("ConnectionStrings__MDGsmDatabase");
        if (string.IsNullOrWhiteSpace(connectionString))
            throw new InvalidOperationException("Engine-mechanics proof requires the runner-created disposable PostgreSQL connection.");

        var dataSource = NpgsqlDataSource.Create(connectionString);
        try
        {
            await using var connection = await dataSource.OpenConnectionAsync();
            await using (var marker = new NpgsqlCommand("""
                SELECT COALESCE(pg_catalog.shobj_description(oid, 'pg_database'), ''),
                       current_setting('server_version')
                  FROM pg_catalog.pg_database
                 WHERE datname = current_database();
                """, connection))
            await using (var reader = await marker.ExecuteReaderAsync())
            {
                Assert.True(await reader.ReadAsync());
                Assert.Contains("MDGSM_DISPOSABLE_TEST_DB", reader.GetString(0));
                Assert.StartsWith("18.", reader.GetString(1));
                Console.WriteLine($"FIRST_RUN_ENGINE_SERVER version={reader.GetString(1)}");
            }

            return dataSource;
        }
        catch
        {
            await dataSource.DisposeAsync();
            throw;
        }
    }
}
