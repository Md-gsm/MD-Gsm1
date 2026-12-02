using System.Data;
using System.Security.Cryptography;
using System.Text;
using MDGsm.Organization.Application;
using MDGsm.Organization.Domain;
using Npgsql;

namespace MDGsm.Organization.Infrastructure;

/// <summary>
/// Provider-specific transaction view used by infrastructure composition to share the
/// exact PostgreSQL connection and transaction across participating module adapters.
/// </summary>
public interface IPostgresOrganizationTransaction : IOrganizationTransaction
{
    NpgsqlConnection Connection { get; }
    NpgsqlTransaction Transaction { get; }
    bool IsCompleted { get; }
}

/// <summary>
/// Owns one connection and one READ COMMITTED transaction. Automatic retries are
/// intentionally disabled: an unknown commit outcome is reconciled by idempotency.
/// </summary>
public sealed class PostgresOrganizationUnitOfWork : IOrganizationUnitOfWork
{
    private readonly NpgsqlDataSource _dataSource;
    private int _active;

    public PostgresOrganizationUnitOfWork(NpgsqlDataSource dataSource) =>
        _dataSource = dataSource ?? throw new ArgumentNullException(nameof(dataSource));

    public async ValueTask<IOrganizationTransaction> BeginAsync(CancellationToken cancellationToken)
    {
        if (Interlocked.CompareExchange(ref _active, 1, 0) != 0)
            throw new InvalidOperationException("Nested Organization units of work are not supported.");

        NpgsqlConnection? connection = null;
        try
        {
            connection = await _dataSource.OpenConnectionAsync(cancellationToken);
            var transaction = await connection.BeginTransactionAsync(IsolationLevel.ReadCommitted, cancellationToken);
            return new PostgresOrganizationTransaction(
                connection,
                transaction,
                () => Volatile.Write(ref _active, 0));
        }
        catch
        {
            if (connection is not null)
                await connection.DisposeAsync();
            Volatile.Write(ref _active, 0);
            throw;
        }
    }
}

internal sealed class PostgresOrganizationTransaction(
    NpgsqlConnection connection,
    NpgsqlTransaction transaction,
    Action completed) : IPostgresOrganizationTransaction
{
    private int _state;

    public NpgsqlConnection Connection { get; } = connection;
    public NpgsqlTransaction Transaction { get; } = transaction;
    public bool IsCompleted => Volatile.Read(ref _state) != 0;

    public async ValueTask CommitAsync(CancellationToken cancellationToken)
    {
        EnsureActive();
        try
        {
            await Transaction.CommitAsync(cancellationToken);
            Complete();
        }
        catch
        {
            // The server may have committed even if the response was lost. Never retry
            // this transaction implicitly; a new request must reconcile by idempotency.
            Complete();
            throw;
        }
    }

    public async ValueTask RollbackAsync(CancellationToken cancellationToken)
    {
        if (Interlocked.CompareExchange(ref _state, 1, 0) != 0)
            return;
        try
        {
            await Transaction.RollbackAsync(cancellationToken);
        }
        finally
        {
            completed();
        }
    }

    public async ValueTask DisposeAsync()
    {
        try
        {
            if (!IsCompleted)
                await RollbackAsync(CancellationToken.None);
        }
        finally
        {
            try
            {
                await Transaction.DisposeAsync();
            }
            finally
            {
                await Connection.DisposeAsync();
                Complete();
            }
        }
    }

    private void EnsureActive()
    {
        if (IsCompleted)
            throw new InvalidOperationException("Organization transaction has already completed.");
        if (!ReferenceEquals(Transaction.Connection, Connection) || Connection.State != ConnectionState.Open)
            throw new InvalidOperationException("Organization transaction connection is no longer valid.");
    }

    private void Complete()
    {
        if (Interlocked.Exchange(ref _state, 1) == 0)
            completed();
    }
}

internal static class PostgresOrganizationTransactionGuard
{
    public static IPostgresOrganizationTransaction Require(IOrganizationTransaction transaction)
    {
        ArgumentNullException.ThrowIfNull(transaction);
        if (transaction is not IPostgresOrganizationTransaction postgres || postgres.IsCompleted)
            throw new InvalidOperationException("A live PostgreSQL Organization transaction is required.");
        if (postgres.Connection.State != ConnectionState.Open
            || !ReferenceEquals(postgres.Transaction.Connection, postgres.Connection))
            throw new InvalidOperationException("Organization connection and transaction do not match.");
        return postgres;
    }
}

internal static class PostgresOrganizationLocks
{
    public static ValueTask AcquireHoldResourceAsync(
        IPostgresOrganizationTransaction transaction,
        OrganizationResourceReference resource,
        bool shared,
        CancellationToken cancellationToken) =>
        AcquireAsync(
            transaction,
            $"MDGsm.Organization.LegalHold.Resource.v1|{(short)resource.Kind}|{resource.Id:D}",
            shared,
            cancellationToken);

    public static ValueTask AcquireHistoryIdempotencyAsync(
        IPostgresOrganizationTransaction transaction,
        OrganizationResourceReference resource,
        string idempotencyKey,
        CancellationToken cancellationToken) =>
        AcquireAsync(
            transaction,
            $"MDGsm.Organization.History.Idempotency.v1|{(short)resource.Kind}|{resource.Id:D}|{idempotencyKey}",
            shared: false,
            cancellationToken);

    private static async ValueTask AcquireAsync(
        IPostgresOrganizationTransaction transaction,
        string lockName,
        bool shared,
        CancellationToken cancellationToken)
    {
        var digest = SHA256.HashData(Encoding.UTF8.GetBytes(lockName));
        var lockKey = System.Buffers.Binary.BinaryPrimitives.ReadInt64BigEndian(digest);
        var function = shared ? "pg_advisory_xact_lock_shared" : "pg_advisory_xact_lock";
        await using var command = new NpgsqlCommand(
            $"SELECT {function}(@lock_key);", transaction.Connection, transaction.Transaction);
        command.Parameters.AddWithValue("lock_key", lockKey);
        await command.ExecuteScalarAsync(cancellationToken);
    }
}
