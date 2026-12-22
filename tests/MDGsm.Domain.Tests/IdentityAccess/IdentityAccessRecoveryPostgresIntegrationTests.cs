using System.Security.Cryptography;
using MDGsm.IdentityAccess.Domain;
using MDGsm.Infrastructure.IdentityAccess;
using MDGsm.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Storage;
using Npgsql;
using NpgsqlTypes;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

[Collection("IdentityAccessPostgres")]
[Trait("Category", "SmsDeferred")]
public sealed class IdentityAccessRecoveryPostgresIntegrationTests
{
    [Fact(Skip = "SMS recovery is deferred until the user-management and acceptance milestone."), Trait("Category", "Integration")]
    public async Task Sms_recovery_enforces_account_source_and_failed_proof_budgets_with_24_hour_locks()
    {
        var connectionString = Environment.GetEnvironmentVariable("IdentityAccessTestConnectionString");
        Assert.False(string.IsNullOrWhiteSpace(connectionString),
            "Recovery integration proof requires the dedicated disposable PostgreSQL database.");

        var builder = new NpgsqlConnectionStringBuilder(connectionString);
        Assert.Contains(builder.Host, new[] { "127.0.0.1", "localhost", "::1" });
        Assert.Matches("^mdgsm_identityaccess_disposable_[0-9]+_[0-9]+$", builder.Database);

        await using var dataSource = NpgsqlDataSource.Create(connectionString);
        await using var connection = await dataSource.OpenConnectionAsync();
        await using (var marker = new NpgsqlCommand(
            "SELECT shobj_description(oid, 'pg_database') FROM pg_database WHERE datname=current_database();",
            connection))
        {
            var comment = (string?)await marker.ExecuteScalarAsync();
            Assert.StartsWith("MDGSM_DISPOSABLE_TEST_DB; IdentityAccess integration test only", comment);
        }

        var options = new DbContextOptionsBuilder<MdGsmDbContext>()
            .UseNpgsql(dataSource)
            .Options;
        await using var db = new MdGsmDbContext(options);
        await db.Database.EnsureCreatedAsync();
        await db.Database.OpenConnectionAsync();
        await using var transaction = await db.Database.BeginTransactionAsync();
        var npgsqlTransaction = (NpgsqlTransaction)transaction.GetDbTransaction();
        var stores = new PostgresIdentityAccessStores(db);
        var now = await stores.GetUtcNowAsync(CancellationToken.None);

        var onePerHourAccount = Guid.CreateVersion7();
        var sourceAccountA = Guid.CreateVersion7();
        var sourceAccountB = Guid.CreateVersion7();
        var fivePerDayAccount = Guid.CreateVersion7();
        var failedProofAccount = Guid.CreateVersion7();
        var sourceProofAccounts = Enumerable.Range(0, 6).Select(_ => Guid.CreateVersion7()).ToArray();

        await SeedAccount(connection, npgsqlTransaction, onePerHourAccount, "recovery-hourly");
        await SeedAccount(connection, npgsqlTransaction, sourceAccountA, "recovery-source-a");
        await SeedAccount(connection, npgsqlTransaction, sourceAccountB, "recovery-source-b");
        await SeedAccount(connection, npgsqlTransaction, fivePerDayAccount, "recovery-daily");
        await SeedAccount(connection, npgsqlTransaction, failedProofAccount, "recovery-proof-lock");
        for (var i = 0; i < sourceProofAccounts.Length; i++)
            await SeedAccount(connection, npgsqlTransaction, sourceProofAccounts[i], "recovery-source-proof-" + i);

        // A delivery failure must revoke the unsent challenge, not mark it as a
        // successful proof consumption in the persisted PostgreSQL lifecycle state.
        var undeliveredAccount = AccountId.From(sourceProofAccounts[0]);
        var undeliveredDigest = RandomNumberGenerator.GetBytes(32);
        Assert.True(await stores.TryCreateChallengeAsync(
            undeliveredAccount, undeliveredDigest, RandomNumberGenerator.GetBytes(32),
            "sms", now.AddMinutes(10), now, CancellationToken.None));
        Assert.True(await stores.RevokeChallengeAsync(
            undeliveredAccount, undeliveredDigest, "sms", now.AddSeconds(1), CancellationToken.None));
        var revokedChallenge = await db.IdentityRecoveryChallenges.AsNoTracking()
            .SingleAsync(x => x.AccountId == undeliveredAccount.Value && x.ChallengeDigest == undeliveredDigest);
        Assert.NotNull(revokedChallenge.RevokedAtUtc);
        Assert.Null(revokedChallenge.ConsumedAtUtc);

        async Task<bool> Send(AccountId account, byte[] source, DateTimeOffset at) =>
            await stores.TryCreateChallengeAsync(
                account,
                RandomNumberGenerator.GetBytes(32),
                source,
                "sms",
                at.AddMinutes(10),
                at,
                CancellationToken.None);

        // Account send policy: a second request in the rolling hour creates an
        // account-only 24-hour lock. Changing the source address cannot bypass it.
        var hourlyAccount = AccountId.From(onePerHourAccount);
        Assert.True(await Send(hourlyAccount, RandomNumberGenerator.GetBytes(32), now));
        Assert.False(await Send(hourlyAccount, RandomNumberGenerator.GetBytes(32), now.AddSeconds(30)));
        Assert.False(await Send(hourlyAccount, RandomNumberGenerator.GetBytes(32), now.AddHours(1).AddSeconds(1)));
        Assert.True(await Send(hourlyAccount, RandomNumberGenerator.GetBytes(32), now.AddHours(24).AddSeconds(31)));

        // Source send policy: a source quota breach blocks that source only; it
        // does not lock a different account using another source address.
        var sharedSendSource = RandomNumberGenerator.GetBytes(32);
        var sourceWindow = now.AddDays(2);
        Assert.True(await Send(AccountId.From(sourceAccountA), sharedSendSource, sourceWindow));
        Assert.False(await Send(AccountId.From(sourceAccountB), sharedSendSource, sourceWindow.AddSeconds(30)));
        Assert.True(await Send(AccountId.From(sourceAccountB), RandomNumberGenerator.GetBytes(32), sourceWindow.AddSeconds(31)));

        // Account rolling-24-hour send quota: five distinct hourly sends are
        // admitted; the sixth creates a 24-hour lock, which expires after 24h.
        var dailyAccount = AccountId.From(fivePerDayAccount);
        var dayStart = now.AddDays(4);
        for (var i = 0; i < 5; i++)
        {
            var at = dayStart.AddHours(i).AddSeconds(i + 1);
            Assert.True(await Send(dailyAccount, RandomNumberGenerator.GetBytes(32), at));
        }
        var sixthSendAt = dayStart.AddHours(5).AddSeconds(6);
        Assert.False(await Send(dailyAccount, RandomNumberGenerator.GetBytes(32), sixthSendAt));
        Assert.False(await Send(dailyAccount, RandomNumberGenerator.GetBytes(32), sixthSendAt.AddSeconds(1)));
        Assert.True(await Send(dailyAccount, RandomNumberGenerator.GetBytes(32), sixthSendAt.AddHours(24).AddSeconds(1)));

        // Five failed proofs across different sources lock the bound account and
        // its challenge. A new source cannot bypass that account lockout.
        var proofAccount = AccountId.From(failedProofAccount);
        var proofStart = now.AddDays(7);
        var correctDigest = RandomNumberGenerator.GetBytes(32);
        Assert.True(await stores.TryCreateChallengeAsync(
            proofAccount, correctDigest, RandomNumberGenerator.GetBytes(32),
            "sms", proofStart.AddMinutes(10), proofStart, CancellationToken.None));
        var wrongDigest = RandomNumberGenerator.GetBytes(32);
        for (var i = 0; i < 5; i++)
        {
            Assert.False(await stores.TryConsumeChallengeAsync(
                proofAccount, wrongDigest, RandomNumberGenerator.GetBytes(32),
                "sms", proofStart.AddSeconds(i + 1), CancellationToken.None));
        }
        Assert.False(await stores.TryConsumeChallengeAsync(
            proofAccount, correctDigest, RandomNumberGenerator.GetBytes(32),
            "sms", proofStart.AddSeconds(6), CancellationToken.None));

        // The account lock expires after 24 hours. Issuing a fresh challenge and
        // presenting its exact digest then succeeds once.
        var afterProofLock = proofStart.AddHours(24).AddSeconds(7);
        var freshDigest = RandomNumberGenerator.GetBytes(32);
        Assert.True(await stores.TryCreateChallengeAsync(
            proofAccount, freshDigest, RandomNumberGenerator.GetBytes(32),
            "sms", afterProofLock.AddMinutes(10), afterProofLock, CancellationToken.None));
        Assert.True(await stores.TryConsumeChallengeAsync(
            proofAccount, freshDigest, RandomNumberGenerator.GetBytes(32),
            "sms", afterProofLock.AddSeconds(1), CancellationToken.None));
        Assert.False(await stores.TryConsumeChallengeAsync(
            proofAccount, freshDigest, RandomNumberGenerator.GetBytes(32),
            "sms", afterProofLock.AddSeconds(2), CancellationToken.None));

        // Five failed proofs from one source across five different accounts lock
        // only that source. A sixth account can still prove its code from a new source.
        var sharedProofSource = RandomNumberGenerator.GetBytes(32);
        var sourceProofStart = now.AddDays(10);
        var sourceProofDigests = new byte[sourceProofAccounts.Length][];
        for (var i = 0; i < sourceProofAccounts.Length; i++)
        {
            sourceProofDigests[i] = RandomNumberGenerator.GetBytes(32);
            Assert.True(await stores.TryCreateChallengeAsync(
                AccountId.From(sourceProofAccounts[i]),
                sourceProofDigests[i],
                RandomNumberGenerator.GetBytes(32),
                "sms",
                sourceProofStart.AddMinutes(10),
                sourceProofStart,
                CancellationToken.None));
        }

        var wrongSourceProof = RandomNumberGenerator.GetBytes(32);
        for (var i = 0; i < 5; i++)
        {
            Assert.False(await stores.TryConsumeChallengeAsync(
                AccountId.From(sourceProofAccounts[i]),
                wrongSourceProof,
                sharedProofSource,
                "sms",
                sourceProofStart.AddSeconds(i + 1),
                CancellationToken.None));
        }

        var sixthAccount = AccountId.From(sourceProofAccounts[5]);
        Assert.False(await stores.TryConsumeChallengeAsync(
            sixthAccount,
            sourceProofDigests[5],
            sharedProofSource,
            "sms",
            sourceProofStart.AddSeconds(6),
            CancellationToken.None));
        Assert.True(await stores.TryConsumeChallengeAsync(
            sixthAccount,
            sourceProofDigests[5],
            RandomNumberGenerator.GetBytes(32),
            "sms",
            sourceProofStart.AddSeconds(7),
            CancellationToken.None));

        await transaction.RollbackAsync();
    }

    private static async Task SeedAccount(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        Guid accountId,
        string login)
    {
        await using var insert = new NpgsqlCommand(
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
            connection,
            transaction);
        insert.Parameters.Add("account_id", NpgsqlDbType.Uuid).Value = accountId;
        insert.Parameters.AddWithValue("login", login);
        insert.Parameters.AddWithValue("normalized", login.ToUpperInvariant());
        await insert.ExecuteNonQueryAsync();
    }
}
