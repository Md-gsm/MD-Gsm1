using System.Buffers.Binary;
using System.Diagnostics;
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

            var firstPid = await GetBackendPidAsync(first);
            var secondPid = await GetBackendPidAsync(second);
            var waitClock = Stopwatch.StartNew();
            var wait = AcquireLockAsync(second, secondTx, key);
            await WaitUntilBlockedByAsync(observer, secondPid, firstPid);

            await using (var beforeCommit = new NpgsqlCommand($"SELECT EXISTS (SELECT 1 FROM public.{table} WHERE marker = 'committed-by-winner');", observer))
                Assert.False((bool)(await beforeCommit.ExecuteScalarAsync())!);

            Assert.False(wait.IsCompleted);
            await firstTx.CommitAsync();
            await wait;
            waitClock.Stop();

            await using var read = new NpgsqlCommand($"SELECT EXISTS (SELECT 1 FROM public.{table} WHERE marker = 'committed-by-winner');", second, secondTx);
            var markerAfterCommit = (bool)(await read.ExecuteScalarAsync())!;
            Assert.True(markerAfterCommit);
            await secondTx.CommitAsync();
            Console.WriteLine($"FIRST_RUN_ENGINE_READ_COMMITTED owner_pid={firstPid}; waiter_pid={secondPid}; marker_before_commit=False; marker_after_commit={markerAfterCommit}; elapsed_ms={waitClock.ElapsedMilliseconds}");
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
        var ownerPid = await GetBackendPidAsync(first);
        var waiterPid = await GetBackendPidAsync(second);
        await using (var timeout = new NpgsqlCommand("SET LOCAL lock_timeout = '250ms';", second, secondTx))
            await timeout.ExecuteNonQueryAsync();

        var timeoutClock = Stopwatch.StartNew();
        var error = await Assert.ThrowsAsync<PostgresException>(() => AcquireLockAsync(second, secondTx, key));
        timeoutClock.Stop();
        Assert.Equal("55P03", error.SqlState);

        await secondTx.RollbackAsync();
        await firstTx.RollbackAsync();
        Console.WriteLine($"FIRST_RUN_ENGINE_LOCK_TIMEOUT sqlstate={error.SqlState}; owner_pid={ownerPid}; waiter_pid={waiterPid}; elapsed_ms={timeoutClock.ElapsedMilliseconds}; rollback=True");
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Different_installation_keys_do_not_block_each_other()
    {
        await using var dataSource = await OpenMarkedDataSourceAsync();
        await using var first = await dataSource.OpenConnectionAsync();
        await using var second = await dataSource.OpenConnectionAsync();
        await using var firstTx = await first.BeginTransactionAsync();
        await using var secondTx = await second.BeginTransactionAsync();

        var keyA = GetInstallationLockKey(Guid.CreateVersion7());
        var keyB = GetInstallationLockKey(Guid.CreateVersion7());
        Assert.NotEqual(keyA, keyB);
        var firstPid = await GetBackendPidAsync(first);
        var secondPid = await GetBackendPidAsync(second);

        await using (var timeout = new NpgsqlCommand("SET LOCAL lock_timeout = '2s';", second, secondTx))
            await timeout.ExecuteNonQueryAsync();
        await AcquireLockAsync(first, firstTx, keyA);
        var distinctClock = Stopwatch.StartNew();
        await AcquireLockAsync(second, secondTx, keyB);
        distinctClock.Stop();
        await secondTx.CommitAsync();
        await firstTx.RollbackAsync();
        Console.WriteLine($"FIRST_RUN_ENGINE_DISTINCT_KEYS non_blocking=True; first_pid={firstPid}; second_pid={secondPid}; elapsed_ms={distinctClock.ElapsedMilliseconds}");
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Transaction_lock_is_released_when_owner_commits()
    {
        await AssertWaiterResumesAfterOwnerEndsTransactionAsync(commit: true);
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Transaction_lock_is_released_when_owner_rolls_back()
    {
        await AssertWaiterResumesAfterOwnerEndsTransactionAsync(commit: false);
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Transaction_lock_is_released_when_owner_connection_terminates()
    {
        await using var dataSource = await OpenMarkedDataSourceAsync();
        await using var owner = await dataSource.OpenConnectionAsync();
        await using var waiter = await dataSource.OpenConnectionAsync();
        await using var observer = await dataSource.OpenConnectionAsync();
        var key = GetInstallationLockKey(Guid.CreateVersion7());
        var ownerTx = await owner.BeginTransactionAsync();
        await AcquireLockAsync(owner, ownerTx, key);
        await using var waiterTx = await waiter.BeginTransactionAsync();
        var waiterPid = await GetBackendPidAsync(waiter);
        var ownerPid = await GetBackendPidAsync(owner);
        var releaseClock = Stopwatch.StartNew();
        var waiting = AcquireLockAsync(waiter, waiterTx, key);

        await WaitUntilBlockedByAsync(observer, waiterPid, ownerPid);
        await owner.DisposeAsync();
        await waiting.WaitAsync(TimeSpan.FromSeconds(8));
        releaseClock.Stop();
        await waiterTx.CommitAsync();
        await ownerTx.DisposeAsync();
        Console.WriteLine($"FIRST_RUN_ENGINE_CONNECTION_TERMINATION owner_pid={ownerPid}; waiter_pid={waiterPid}; waiter_resumed=True; elapsed_ms={releaseClock.ElapsedMilliseconds}");
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Deadlock_is_detected_as_40P01_and_victim_transaction_is_aborted()
    {
        await using var dataSource = await OpenMarkedDataSourceAsync();
        await using var first = await dataSource.OpenConnectionAsync();
        await using var second = await dataSource.OpenConnectionAsync();
        await using var observer = await dataSource.OpenConnectionAsync();
        await using var firstTx = await first.BeginTransactionAsync();
        await using var secondTx = await second.BeginTransactionAsync();
        var keyA = GetInstallationLockKey(Guid.CreateVersion7());
        var keyB = GetInstallationLockKey(Guid.CreateVersion7());

        await AcquireLockAsync(first, firstTx, keyA);
        await AcquireLockAsync(second, secondTx, keyB);
        var firstPid = await GetBackendPidAsync(first);
        var secondPid = await GetBackendPidAsync(second);

        var deadlockClock = Stopwatch.StartNew();
        var firstWait = CapturePostgresErrorAsync(() => AcquireLockAsync(first, firstTx, keyB));
        var secondWait = CapturePostgresErrorAsync(() => AcquireLockAsync(second, secondTx, keyA));
        await WaitUntilBlockedByAsync(observer, firstPid, secondPid);
        await WaitUntilBlockedByAsync(observer, secondPid, firstPid);

        var errors = await Task.WhenAll(firstWait, secondWait).WaitAsync(TimeSpan.FromSeconds(10));
        deadlockClock.Stop();
        var victimIndex = Array.FindIndex(errors, x => x is not null);
        Assert.InRange(victimIndex, 0, 1);
        var deadlock = Assert.Single(errors, x => x is not null)!;
        Assert.Equal("40P01", deadlock.SqlState);

        var victimConnection = victimIndex == 0 ? first : second;
        var victimTransaction = victimIndex == 0 ? firstTx : secondTx;
        var victimPid = victimIndex == 0 ? firstPid : secondPid;
        var survivorTransaction = victimIndex == 0 ? secondTx : firstTx;

        var aborted = await Assert.ThrowsAsync<PostgresException>(async () =>
        {
            await using var check = new NpgsqlCommand("SELECT 1;", victimConnection, victimTransaction);
            await check.ExecuteScalarAsync();
        });
        Assert.Equal("25P02", aborted.SqlState);

        await using (var lockCheck = new NpgsqlCommand(
            "SELECT count(*) FROM pg_catalog.pg_locks WHERE pid = @pid AND locktype = 'advisory';", observer))
        {
            lockCheck.Parameters.AddWithValue("pid", victimPid);
            var victimAdvisoryLocks = Convert.ToInt32(await lockCheck.ExecuteScalarAsync());
            Assert.Equal(0, victimAdvisoryLocks);
        }

        await victimTransaction.RollbackAsync();
        await survivorTransaction.CommitAsync();
        Console.WriteLine($"FIRST_RUN_ENGINE_DEADLOCK sqlstate={deadlock.SqlState}; victim_aborted_sqlstate={aborted.SqlState}; victim_advisory_locks=0; victim_pid={victimPid}; backend_pids={firstPid},{secondPid}; barrier_order=first_blocked_then_second_blocked; elapsed_ms={deadlockClock.ElapsedMilliseconds}");
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Repeatable_read_retains_pre_wait_snapshot_after_lock_wait()
    {
        await using var dataSource = await OpenMarkedDataSourceAsync();
        var table = "mdgsm_first_run_snapshot_" + Guid.NewGuid().ToString("N");
        await using (var setup = await dataSource.OpenConnectionAsync())
        await using (var create = new NpgsqlCommand($"CREATE TABLE public.{table} (marker text PRIMARY KEY);", setup))
            await create.ExecuteNonQueryAsync();

        try
        {
            await using var owner = await dataSource.OpenConnectionAsync();
            await using var waiter = await dataSource.OpenConnectionAsync();
            await using var observer = await dataSource.OpenConnectionAsync();
            await using var ownerTx = await owner.BeginTransactionAsync(System.Data.IsolationLevel.ReadCommitted);
            await using var waiterTx = await waiter.BeginTransactionAsync(System.Data.IsolationLevel.RepeatableRead);
            var key = GetInstallationLockKey(Guid.CreateVersion7());

            await AcquireLockAsync(owner, ownerTx, key);
            await using (var before = new NpgsqlCommand($"SELECT EXISTS (SELECT 1 FROM public.{table} WHERE marker='winner');", waiter, waiterTx))
                Assert.False((bool)(await before.ExecuteScalarAsync())!);

            await using (var insert = new NpgsqlCommand($"INSERT INTO public.{table}(marker) VALUES ('winner');", owner, ownerTx))
                await insert.ExecuteNonQueryAsync();

            var waiterPid = await GetBackendPidAsync(waiter);
            var ownerPid = await GetBackendPidAsync(owner);
            var waitClock = Stopwatch.StartNew();
            var waiting = AcquireLockAsync(waiter, waiterTx, key);
            await WaitUntilBlockedByAsync(observer, waiterPid, ownerPid);
            await ownerTx.CommitAsync();
            await waiting.WaitAsync(TimeSpan.FromSeconds(8));
            waitClock.Stop();

            await using var after = new NpgsqlCommand($"SELECT EXISTS (SELECT 1 FROM public.{table} WHERE marker='winner');", waiter, waiterTx);
            var markerAfterWait = (bool)(await after.ExecuteScalarAsync())!;
            Assert.False(markerAfterWait);
            await waiterTx.CommitAsync();
            Console.WriteLine($"FIRST_RUN_ENGINE_REPEATABLE_READ owner_pid={ownerPid}; waiter_pid={waiterPid}; marker_before_wait=False; marker_after_wait={markerAfterWait}; stale_snapshot=True; elapsed_ms={waitClock.ElapsedMilliseconds}");
        }
        finally
        {
            await using var cleanup = await dataSource.OpenConnectionAsync();
            await using var drop = new NpgsqlCommand($"DROP TABLE IF EXISTS public.{table};", cleanup);
            await drop.ExecuteNonQueryAsync();
        }
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Explicit_command_cancellation_returns_57014_requires_rollback_and_leaves_no_marker()
    {
        await using var dataSource = await OpenMarkedDataSourceAsync();
        var table = "mdgsm_first_run_cancel_" + Guid.NewGuid().ToString("N");
        await using (var setup = await dataSource.OpenConnectionAsync())
        await using (var create = new NpgsqlCommand($"CREATE TABLE public.{table} (marker text PRIMARY KEY);", setup))
            await create.ExecuteNonQueryAsync();

        try
        {
            await using var connection = await dataSource.OpenConnectionAsync();
            await using var observer = await dataSource.OpenConnectionAsync();
            await using var transaction = await connection.BeginTransactionAsync();
            var pid = await GetBackendPidAsync(connection);

            await using (var insert = new NpgsqlCommand($"INSERT INTO public.{table}(marker) VALUES ('cancelled-before-commit');", connection, transaction))
                await insert.ExecuteNonQueryAsync();

            await using (var beforeCancel = new NpgsqlCommand($"SELECT EXISTS (SELECT 1 FROM public.{table} WHERE marker='cancelled-before-commit');", observer))
                Assert.False((bool)(await beforeCancel.ExecuteScalarAsync())!);

            await using var sleep = new NpgsqlCommand("SELECT pg_catalog.pg_sleep(10);", connection, transaction);
            var cancellationClock = Stopwatch.StartNew();
            var running = sleep.ExecuteNonQueryAsync();

            await WaitUntilQueryActiveAsync(observer, pid, "pg_sleep");
            sleep.Cancel();
            var cancellation = await Assert.ThrowsAnyAsync<OperationCanceledException>(() => running.WaitAsync(TimeSpan.FromSeconds(8)));
            cancellationClock.Stop();
            var error = Assert.IsType<PostgresException>(cancellation.InnerException);
            Assert.Equal("57014", error.SqlState);

            var aborted = await Assert.ThrowsAsync<PostgresException>(async () =>
            {
                await using var afterCancel = new NpgsqlCommand("SELECT 1;", connection, transaction);
                await afterCancel.ExecuteScalarAsync();
            });
            Assert.Equal("25P02", aborted.SqlState);

            await transaction.RollbackAsync();
            await using (var recoveredTransaction = await connection.BeginTransactionAsync())
            {
                await using var reuse = new NpgsqlCommand("SELECT 1;", connection, recoveredTransaction);
                Assert.Equal(1, Convert.ToInt32(await reuse.ExecuteScalarAsync()));
                await recoveredTransaction.CommitAsync();
            }

            await using var afterRollback = new NpgsqlCommand($"SELECT EXISTS (SELECT 1 FROM public.{table} WHERE marker='cancelled-before-commit');", observer);
            var markerAfterRollback = (bool)(await afterRollback.ExecuteScalarAsync())!;
            Assert.False(markerAfterRollback);
            Console.WriteLine($"FIRST_RUN_ENGINE_CANCEL sqlstate={error.SqlState}; aborted_sqlstate={aborted.SqlState}; backend_pid={pid}; marker_visible_after_rollback={markerAfterRollback}; connection_reusable_after_rollback=True; elapsed_ms={cancellationClock.ElapsedMilliseconds}");
        }
        finally
        {
            await using var cleanup = await dataSource.OpenConnectionAsync();
            await using var drop = new NpgsqlCommand($"DROP TABLE IF EXISTS public.{table};", cleanup);
            await drop.ExecuteNonQueryAsync();
        }
    }

    private static async Task AssertWaiterResumesAfterOwnerEndsTransactionAsync(bool commit)
    {
        await using var dataSource = await OpenMarkedDataSourceAsync();
        await using var owner = await dataSource.OpenConnectionAsync();
        await using var waiter = await dataSource.OpenConnectionAsync();
        await using var observer = await dataSource.OpenConnectionAsync();
        await using var ownerTx = await owner.BeginTransactionAsync();
        await using var waiterTx = await waiter.BeginTransactionAsync();
        var key = GetInstallationLockKey(Guid.CreateVersion7());
        await AcquireLockAsync(owner, ownerTx, key);

        var waiterPid = await GetBackendPidAsync(waiter);
        var ownerPid = await GetBackendPidAsync(owner);
        var releaseClock = Stopwatch.StartNew();
        var waiting = AcquireLockAsync(waiter, waiterTx, key);
        await WaitUntilBlockedByAsync(observer, waiterPid, ownerPid);

        if (commit)
            await ownerTx.CommitAsync();
        else
            await ownerTx.RollbackAsync();

        await waiting.WaitAsync(TimeSpan.FromSeconds(8));
        releaseClock.Stop();
        await waiterTx.CommitAsync();
        Console.WriteLine($"FIRST_RUN_ENGINE_RELEASE path={(commit ? "COMMIT" : "ROLLBACK")}; owner_pid={ownerPid}; waiter_pid={waiterPid}; waiter_resumed=True; elapsed_ms={releaseClock.ElapsedMilliseconds}");
    }

    private static async Task<PostgresException?> CapturePostgresErrorAsync(Func<Task> action)
    {
        try
        {
            await action();
            return null;
        }
        catch (PostgresException exception)
        {
            return exception;
        }
    }

    private static async Task WaitUntilQueryActiveAsync(NpgsqlConnection observer, int backendPid, string queryPart)
    {
        var barrierClock = Stopwatch.StartNew();
        while (barrierClock.Elapsed < TimeSpan.FromSeconds(8))
        {
            await using var command = new NpgsqlCommand("""
                SELECT EXISTS (
                    SELECT 1 FROM pg_catalog.pg_stat_activity
                     WHERE pid = @pid AND state = 'active' AND query ILIKE @query
                );
                """, observer);
            command.Parameters.AddWithValue("pid", backendPid);
            command.Parameters.AddWithValue("query", "%" + queryPart + "%");
            if ((bool)(await command.ExecuteScalarAsync())!)
            {
                Console.WriteLine($"FIRST_RUN_ENGINE_QUERY_ACTIVE backend_pid={backendPid}; query_contains={queryPart}; barrier_elapsed_ms={barrierClock.ElapsedMilliseconds}");
                return;
            }
            await Task.Delay(25);
        }

        throw new TimeoutException($"Backend {backendPid} did not enter the expected active query within {barrierClock.ElapsedMilliseconds}ms.");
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
                       'EXECUTE'),
                       pg_catalog.pg_backend_pid()
              FROM pg_catalog.pg_roles AS r
             WHERE r.rolname = current_user;
            """, connection);
        await using var reader = await command.ExecuteReaderAsync();
        Assert.True(await reader.ReadAsync());
        var sessionUser = reader.GetString(0);
        var currentUser = reader.GetString(1);
        var isSuperuser = reader.GetBoolean(2);
        var canExecute = reader.GetBoolean(3);
        var backendPid = reader.GetInt32(4);

        Assert.Equal(sessionUser, currentUser);
        Assert.False(isSuperuser);
        Assert.True(canExecute);
        Console.WriteLine($"FIRST_RUN_ENGINE_ACL session_user={sessionUser}; current_user={currentUser}; superuser={isSuperuser}; advisory_execute={canExecute}; backend_pid={backendPid}");
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Statement_timeout_returns_57014_and_aborts_the_transaction()
    {
        await using var dataSource = await OpenMarkedDataSourceAsync();
        await using var connection = await dataSource.OpenConnectionAsync();
        await using var transaction = await connection.BeginTransactionAsync();

        await using (var setTimeout = new NpgsqlCommand("SET LOCAL statement_timeout = '250ms';", connection, transaction))
            await setTimeout.ExecuteNonQueryAsync();

        var backendPid = await GetBackendPidAsync(connection);
        var timeoutClock = Stopwatch.StartNew();
        var error = await Assert.ThrowsAsync<PostgresException>(async () =>
        {
            await using var sleep = new NpgsqlCommand("SELECT pg_catalog.pg_sleep(5);", connection, transaction);
            await sleep.ExecuteNonQueryAsync();
        });
        timeoutClock.Stop();
        Assert.Equal("57014", error.SqlState);
        await transaction.RollbackAsync();
        Console.WriteLine($"FIRST_RUN_ENGINE_STATEMENT_TIMEOUT sqlstate={error.SqlState}; backend_pid={backendPid}; elapsed_ms={timeoutClock.ElapsedMilliseconds}; rollback=True");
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
        var barrierClock = Stopwatch.StartNew();
        while (barrierClock.Elapsed < TimeSpan.FromSeconds(8))
        {
            await using var command = new NpgsqlCommand(
                "SELECT pg_catalog.pg_blocking_pids(@pid);", observer);
            command.Parameters.AddWithValue("pid", blockedPid);
            var blockers = (int[])(await command.ExecuteScalarAsync())!;
            if (blockers.Contains(blockerPid))
            {
                Console.WriteLine($"FIRST_RUN_ENGINE_BLOCKED blocked_pid={blockedPid}; blocker_pid={blockerPid}; barrier_elapsed_ms={barrierClock.ElapsedMilliseconds}");
                return;
            }
            await Task.Delay(25);
        }

        throw new TimeoutException(
            $"PostgreSQL did not report backend {blockedPid} blocked by {blockerPid} through pg_blocking_pids() within {barrierClock.ElapsedMilliseconds}ms.");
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
                var runnerOs = Environment.GetEnvironmentVariable("RUNNER_OS") ?? Environment.OSVersion.Platform.ToString();
                var workflowSha = Environment.GetEnvironmentVariable("MDGSM_PR_HEAD_SHA") ?? Environment.GetEnvironmentVariable("GITHUB_SHA") ?? "local";
                Console.WriteLine($"FIRST_RUN_ENGINE_SERVER version={reader.GetString(1)}; os={runnerOs}; workflow_sha={workflowSha}");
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
