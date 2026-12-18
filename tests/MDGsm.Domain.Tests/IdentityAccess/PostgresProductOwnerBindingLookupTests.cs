using Microsoft.EntityFrameworkCore;
using MDGsm.Infrastructure.Persistence;
using MDGsm.IdentityAccess.Application;
using MDGsm.IdentityAccess.Domain;
using MDGsm.Infrastructure.IdentityAccess;
using Npgsql;
using NpgsqlTypes;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

[Collection("IdentityAccessPostgres")]
public sealed class PostgresProductOwnerBindingLookupTests
{
    [Fact, Trait("Category", "Integration")]
    public async Task Lookup_requires_the_scoped_owner_reader_and_never_reads_runtime_binding_tables_directly()
    {
        var connectionString = Environment.GetEnvironmentVariable("IdentityAccessLookupTestConnectionString");
        Assert.False(string.IsNullOrWhiteSpace(connectionString),
            "Product Owner binding lookup requires the dedicated disposable PostgreSQL database.");

        var builder = new NpgsqlConnectionStringBuilder(connectionString);
        Assert.Contains(builder.Host, new[] { "127.0.0.1", "localhost", "::1" });
        Assert.Matches("^mdgsm_identityaccess_disposable_[0-9]+_[0-9]+$", builder.Database);

        await using var dataSource = NpgsqlDataSource.Create(connectionString);
        await using (var guard = await dataSource.OpenConnectionAsync())
        await using (var marker = new NpgsqlCommand(
            "SELECT shobj_description(oid, 'pg_database') FROM pg_database WHERE datname=current_database();",
            guard))
        {
            var comment = (string?)await marker.ExecuteScalarAsync();
            Assert.StartsWith("MDGSM_DISPOSABLE_TEST_DB; IdentityAccess integration test only", comment);
        }

        // Keep this test independent of xUnit execution order. It provisions
        // only the EF-owned base tables in the dedicated disposable database;
        // it does not apply or alter reserved Migration 0010 or any production DDL.
        var dbOptions = new DbContextOptionsBuilder<MdGsmDbContext>()
            .UseNpgsql(dataSource)
            .Options;
        await using (var identityContext = new MdGsmDbContext(dbOptions))
            await identityContext.Database.EnsureCreatedAsync();

        var lookup = new PostgresProductOwnerBindingLookup(dataSource);
        var unknown = AccountId.New();
        var missingSchemaStatus = await lookup.GetStatusAsync(unknown, CancellationToken.None);
        Assert.Equal(ProductOwnerBindingLookupStatus.Unavailable, missingSchemaStatus);
        var bindingReader = (IProductOwnerBindingReader)lookup;
        var missingReaderStatus = await bindingReader.FindByInstallationIdAsync(
            Guid.CreateVersion7(), CancellationToken.None);
        Assert.Equal(ProductOwnerBindingReadStatus.Unavailable, missingReaderStatus.Status);
        Assert.Null(missingReaderStatus.Binding);

        var installationId = Guid.CreateVersion7();
        var accountId = Guid.CreateVersion7();
        var setupOperationId = Guid.CreateVersion7();
        var createdFixture = false;

        await using (var connection = await dataSource.OpenConnectionAsync())
        {
            await using var exists = new NpgsqlCommand(
                "SELECT to_regclass('identity.product_owner_bindings') IS NOT NULL;",
                connection);
            var existsAlready = (bool)(await exists.ExecuteScalarAsync() ?? false);
            Assert.False(existsAlready,
                "This test owns a disposable schema fixture; it must not mutate a separately installed O-46 binding table.");

            await using var create = new NpgsqlCommand(
                """
                CREATE TABLE identity.product_owner_bindings
                (
                    installation_id uuid PRIMARY KEY,
                    account_id uuid NOT NULL UNIQUE REFERENCES identity.accounts(account_id) ON DELETE RESTRICT,
                    setup_operation_id uuid NOT NULL UNIQUE,
                    bound_at_utc timestamptz NOT NULL,
                    UNIQUE (installation_id, account_id)
                );
                """,
                connection);
            await create.ExecuteNonQueryAsync();
            createdFixture = true;
        }

        try
        {
            await using (var connection = await dataSource.OpenConnectionAsync())
            await using (var transaction = await connection.BeginTransactionAsync())
            {
                await using (var account = new NpgsqlCommand(
                    """
                    INSERT INTO identity.accounts
                      (account_id, login_name, login_name_normalized, password_hash,
                       password_hash_version, is_enabled, is_bootstrap_account,
                       must_change_password, credential_version, failed_attempt_count,
                       email, created_at_utc, updated_at_utc)
                    VALUES
                      (@account_id, @login, @normalized, 'test-only-not-a-real-hash',
                       1, true, false, false, 1, 0, 'owner-binding-test@invalid.example',
                       clock_timestamp(), clock_timestamp());
                    """,
                    connection, transaction))
                {
                    account.Parameters.Add("account_id", NpgsqlDbType.Uuid).Value = accountId;
                    account.Parameters.AddWithValue("login", "ownerbinding-" + accountId.ToString("N"));
                    account.Parameters.AddWithValue("normalized", ("ownerbinding-" + accountId.ToString("N")).ToUpperInvariant());
                    await account.ExecuteNonQueryAsync();
                }

                await using (var binding = new NpgsqlCommand(
                    """
                    INSERT INTO identity.product_owner_bindings
                      (installation_id, account_id, setup_operation_id, bound_at_utc)
                    VALUES (@installation_id, @account_id, @setup_operation_id, clock_timestamp());
                    """,
                    connection, transaction))
                {
                    binding.Parameters.Add("installation_id", NpgsqlDbType.Uuid).Value = installationId;
                    binding.Parameters.Add("account_id", NpgsqlDbType.Uuid).Value = accountId;
                    binding.Parameters.Add("setup_operation_id", NpgsqlDbType.Uuid).Value = setupOperationId;
                    await binding.ExecuteNonQueryAsync();
                }

                await transaction.CommitAsync();
            }

            // A table-only fixture without Migration 0031's SECURITY DEFINER
            // reader must not be interpreted as either a bound or unbound decision.
            // Runtime authority is available only through the fixed function grant.
            Assert.Equal(ProductOwnerBindingLookupStatus.Unavailable,
                await lookup.GetStatusAsync(AccountId.From(accountId), CancellationToken.None));
            Assert.Equal(ProductOwnerBindingLookupStatus.Unavailable,
                await lookup.GetStatusAsync(AccountId.From(unknown.Value), CancellationToken.None));

            var found = await bindingReader.FindByInstallationIdAsync(
                installationId, CancellationToken.None);
            Assert.Equal(ProductOwnerBindingReadStatus.Found, found.Status);
            Assert.NotNull(found.Binding);
            Assert.Equal(installationId, found.Binding!.InstallationId);
            Assert.Equal(accountId, found.Binding.AccountId.Value);
            Assert.Equal(setupOperationId, found.Binding.SetupOperationId);

            var notFound = await bindingReader.FindByInstallationIdAsync(
                Guid.CreateVersion7(), CancellationToken.None);
            Assert.Equal(ProductOwnerBindingReadStatus.NotFound, notFound.Status);
            Assert.Null(notFound.Binding);
        }
        finally
        {
            await using var cleanup = await dataSource.OpenConnectionAsync();
            await using var transaction = await cleanup.BeginTransactionAsync();
            await using (var deleteBinding = new NpgsqlCommand(
                "DELETE FROM identity.product_owner_bindings WHERE account_id=@account_id;",
                cleanup, transaction))
            {
                deleteBinding.Parameters.Add("account_id", NpgsqlDbType.Uuid).Value = accountId;
                await deleteBinding.ExecuteNonQueryAsync();
            }
            await using (var deleteAccount = new NpgsqlCommand(
                "DELETE FROM identity.accounts WHERE account_id=@account_id;",
                cleanup, transaction))
            {
                deleteAccount.Parameters.Add("account_id", NpgsqlDbType.Uuid).Value = accountId;
                await deleteAccount.ExecuteNonQueryAsync();
            }
            await transaction.CommitAsync();

            if (createdFixture)
            {
                await using var drop = new NpgsqlCommand(
                    "DROP TABLE identity.product_owner_bindings;",
                    cleanup);
                await drop.ExecuteNonQueryAsync();
            }

            Assert.Equal(ProductOwnerBindingLookupStatus.Unavailable,
                await lookup.GetStatusAsync(AccountId.From(accountId), CancellationToken.None));
            var unavailableAfterDrop = await bindingReader.FindByInstallationIdAsync(
                installationId, CancellationToken.None);
            Assert.Equal(ProductOwnerBindingReadStatus.Unavailable, unavailableAfterDrop.Status);
            Assert.Null(unavailableAfterDrop.Binding);
        }
    }
}
