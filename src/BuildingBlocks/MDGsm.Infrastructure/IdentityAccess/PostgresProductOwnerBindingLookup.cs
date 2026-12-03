using System.Data.Common;
using MDGsm.IdentityAccess.Application;
using MDGsm.IdentityAccess.Domain;
using Npgsql;
using NpgsqlTypes;

namespace MDGsm.Infrastructure.IdentityAccess;

/// <summary>
/// Reads the immutable InstallationId-to-Product-Owner binding from the
/// owner-reserved IdentityAccess schema. Missing schema/table, denied access,
/// or unavailable PostgreSQL is never interpreted as "not bound".
/// </summary>
public sealed class PostgresProductOwnerBindingLookup(NpgsqlDataSource dataSource)
    : IProductOwnerBindingLookup, IProductOwnerBindingReader
{
    private readonly NpgsqlDataSource _dataSource =
        dataSource ?? throw new ArgumentNullException(nameof(dataSource));

    public async Task<ProductOwnerBindingReadResult> FindByInstallationIdAsync(
        Guid installationId,
        CancellationToken cancellationToken)
    {
        if (installationId == Guid.Empty)
        {
            return new ProductOwnerBindingReadResult(
                ProductOwnerBindingReadStatus.Unavailable, null);
        }

        try
        {
            await using var connection = await _dataSource.OpenConnectionAsync(cancellationToken);
            await using var command = new NpgsqlCommand(
                """
                SELECT installation_id, account_id, setup_operation_id, bound_at_utc
                FROM identity.product_owner_bindings
                WHERE installation_id = @installation_id;
                """,
                connection);
            command.Parameters.Add("installation_id", NpgsqlDbType.Uuid).Value = installationId;

            await using var reader = await command.ExecuteReaderAsync(cancellationToken);
            if (!await reader.ReadAsync(cancellationToken))
            {
                return new ProductOwnerBindingReadResult(
                    ProductOwnerBindingReadStatus.NotFound, null);
            }

            var binding = new ProductOwnerBinding(
                reader.GetGuid(0),
                AccountId.From(reader.GetGuid(1)),
                reader.GetGuid(2),
                reader.GetFieldValue<DateTimeOffset>(3));

            // The physical contract makes InstallationId the primary key. More
            // than one row is corruption, not an arbitrary first-match decision.
            if (await reader.ReadAsync(cancellationToken))
            {
                return new ProductOwnerBindingReadResult(
                    ProductOwnerBindingReadStatus.Unavailable, null);
            }

            return new ProductOwnerBindingReadResult(
                ProductOwnerBindingReadStatus.Found, binding);
        }
        catch (Exception exception) when (
            exception is PostgresException or DbException or TimeoutException or NpgsqlException)
        {
            return new ProductOwnerBindingReadResult(
                ProductOwnerBindingReadStatus.Unavailable, null);
        }
    }

    public async Task<ProductOwnerBindingLookupStatus> GetStatusAsync(
        AccountId accountId,
        CancellationToken cancellationToken)
    {
        if (accountId.Value == Guid.Empty)
            return ProductOwnerBindingLookupStatus.Unavailable;

        try
        {
            await using var connection = await _dataSource.OpenConnectionAsync(cancellationToken);
            await using var command = new NpgsqlCommand(
                """
                SELECT EXISTS
                (
                    SELECT 1
                    FROM identity.product_owner_bindings
                    WHERE account_id = @account_id
                );
                """,
                connection);
            command.Parameters.Add("account_id", NpgsqlDbType.Uuid).Value = accountId.Value;

            var result = await command.ExecuteScalarAsync(cancellationToken);
            return result is bool isBound
                ? isBound
                    ? ProductOwnerBindingLookupStatus.BoundOwner
                    : ProductOwnerBindingLookupStatus.NotBound
                : ProductOwnerBindingLookupStatus.Unavailable;
        }
        catch (PostgresException exception) when (
            exception.SqlState is "42P01" or "3F000" or "42501")
        {
            // Migration 0010 remains reserved and SQL is not authorized. The
            // production schema may therefore legitimately be absent; never
            // convert that state into NotBound and permit an administrative reset.
            return ProductOwnerBindingLookupStatus.Unavailable;
        }
        catch (Exception exception) when (
            exception is DbException or TimeoutException)
        {
            return ProductOwnerBindingLookupStatus.Unavailable;
        }
    }
}
