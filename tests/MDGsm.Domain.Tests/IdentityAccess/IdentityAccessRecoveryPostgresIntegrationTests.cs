using System.Security.Cryptography;
using MDGsm.Infrastructure.IdentityAccess;
using MDGsm.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;
using Npgsql;
using NpgsqlTypes;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

[Collection("IdentityAccessPostgres")]
public sealed class IdentityAccessRecoveryPostgresIntegrationTests
{
    [Fact, Trait("Category", "Integration")]
    public async Task Email_challenge_is_rate_limited_revoked_consumed_once_and_never_accepts_other_channels()
    {
        var connectionString = Environment.GetEnvironmentVariable("IdentityAccessTestConnectionString");
        Assert.False(string.IsNullOrWhiteSpace(connectionString),
            "Recovery integration proof requires the dedicated disposable PostgreSQL database.");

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

        var options = new DbContextOptionsBuilder<MdGsmDbContext>()
            .UseNpgsql(dataSource)
            .Options;
        await using var db = new MdGsmDbContext(options);
        await db.Database.EnsureCreatedAsync();

        var accountId = Guid.CreateVersion7();
        var login = "recovery-" + accountId.ToString("N");
        await using (var connection = await dataSource.OpenConnectionAsync())
        await using (var insert = new NpgsqlCommand(
            """
            INSERT INTO identity.accounts
              (account_id, login_name, login_name_normalized, password_hash,
               password_hash_version, is_enabled, is_bootstrap_account,
               must_change_password, credential_version, failed_attempt_count,
               email, created_at_utc, updated_at_utc)
            VALUES
              (@account_id, @login, @normalized, 'test-only-not-a-real-hash',
               1, true, false, false, 1, 0, 'recovery-test@invalid.example',
               clock_timestamp(), clock_timestamp());
            """,
            connection))
        {
            insert.Parameters.Add("account_id", NpgsqlDbType.Uuid).Value = accountId;
            insert.Parameters.AddWithValue("login", login);
            insert.Parameters.AddWithValue("normalized", login.ToUpperInvariant());
            await insert.ExecuteNonQueryAsync();
        }

        try
        {
            var stores = new PostgresIdentityAccessStores(db);
            var account = MDGsm.IdentityAccess.Domain.AccountId.From(accountId);
            await using var transaction = await db.Database.BeginTransactionAsync();
            var now = await stores.GetUtcNowAsync(CancellationToken.None);
            var firstDigest = RandomNumberGenerator.GetBytes(32);
            var secondDigest = RandomNumberGenerator.GetBytes(32);
            var thirdDigest = RandomNumberGenerator.GetBytes(32);
            var fourthDigest = RandomNumberGenerator.GetBytes(32);

            try
            {
                Assert.False(await stores.TryCreateChallengeAsync(
                    account, firstDigest, "sms", now.AddMinutes(10), now, CancellationToken.None));
                Assert.False(await stores.TryCreateChallengeAsync(
                    account, firstDigest, "email", now, now, CancellationToken.None));
                Assert.True(await stores.TryCreateChallengeAsync(
                    account, firstDigest, "email", now.AddMinutes(10), now, CancellationToken.None));

                Assert.False(await stores.TryCreateChallengeAsync(
                    account, secondDigest, "email", now.AddMinutes(10), now.AddSeconds(30), CancellationToken.None));

                var afterCooldown = now.AddMinutes(1).AddSeconds(1);
                Assert.True(await stores.TryCreateChallengeAsync(
                    account, secondDigest, "email", afterCooldown.AddMinutes(10), afterCooldown, CancellationToken.None));

                Assert.False(await stores.ConsumeChallengeAsync(
                    account, firstDigest, "email", afterCooldown, CancellationToken.None));

                var thirdAt = now.AddMinutes(2).AddSeconds(2);
                Assert.True(await stores.TryCreateChallengeAsync(
                    account, thirdDigest, "email", thirdAt.AddMinutes(10), thirdAt, CancellationToken.None));

                var fourthAt = now.AddMinutes(3).AddSeconds(3);
                Assert.False(await stores.TryCreateChallengeAsync(
                    account, fourthDigest, "email", fourthAt.AddMinutes(10), fourthAt, CancellationToken.None));

                Assert.True(await stores.ConsumeChallengeAsync(
                    account, thirdDigest, "email", thirdAt.AddSeconds(1), CancellationToken.None));
                Assert.False(await stores.ConsumeChallengeAsync(
                    account, thirdDigest, "email", thirdAt.AddSeconds(2), CancellationToken.None));
                await transaction.CommitAsync();
            }
            finally
            {
                CryptographicOperations.ZeroMemory(firstDigest);
                CryptographicOperations.ZeroMemory(secondDigest);
                CryptographicOperations.ZeroMemory(thirdDigest);
                CryptographicOperations.ZeroMemory(fourthDigest);
            }
        }
        finally
        {
            await using var cleanup = await dataSource.OpenConnectionAsync();
            await using var transaction = await cleanup.BeginTransactionAsync();
            await using (var removeChallenges = new NpgsqlCommand(
                "DELETE FROM identity.recovery_challenges WHERE account_id=@account_id;",
                cleanup, transaction))
            {
                removeChallenges.Parameters.Add("account_id", NpgsqlDbType.Uuid).Value = accountId;
                await removeChallenges.ExecuteNonQueryAsync();
            }
            await using (var removeAccount = new NpgsqlCommand(
                "DELETE FROM identity.accounts WHERE account_id=@account_id;",
                cleanup, transaction))
            {
                removeAccount.Parameters.Add("account_id", NpgsqlDbType.Uuid).Value = accountId;
                await removeAccount.ExecuteNonQueryAsync();
            }
            await transaction.CommitAsync();
        }
    }
}
