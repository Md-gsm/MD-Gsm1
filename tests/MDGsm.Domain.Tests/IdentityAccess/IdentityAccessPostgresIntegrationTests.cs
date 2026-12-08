using System.Collections.Concurrent;
using System.Security.Cryptography;
using MDGsm.IdentityAccess.Application;
using MDGsm.IdentityAccess.Domain;
using MDGsm.Infrastructure.IdentityAccess;
using MDGsm.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Npgsql;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

[Collection("IdentityAccessPostgres")]
public sealed class IdentityAccessPostgresIntegrationTests
{
    [Fact]
    [Trait("Category", "Integration")]
    public async Task Lockout_heartbeat_revocation_and_concurrent_login_capacity_are_enforced_by_postgresql()
    {
        var connectionString = Environment.GetEnvironmentVariable("IdentityAccessTestConnectionString");
        Assert.False(string.IsNullOrWhiteSpace(connectionString),
            "IdentityAccess integration tests require a dedicated disposable PostgreSQL database.");

        var builder = new NpgsqlConnectionStringBuilder(connectionString);
        Assert.Contains(builder.Host, new[] { "127.0.0.1", "localhost", "::1" });
        Assert.Matches("^mdgsm_identityaccess_disposable_[0-9]+_[0-9]+$", builder.Database);

        await using (var guard = new NpgsqlConnection(connectionString))
        {
            await guard.OpenAsync();
            await using var marker = new NpgsqlCommand(
                "SELECT shobj_description(oid, 'pg_database') FROM pg_database WHERE datname = current_database();",
                guard);
            var comment = (string?)await marker.ExecuteScalarAsync();
            Assert.StartsWith("MDGSM_DISPOSABLE_TEST_DB; IdentityAccess integration test only", comment);
        }

        // This marked disposable database is shared by the serialized IdentityAccess
        // PostgreSQL collection. Other HTTP proof tests may leave successful sessions
        // behind, so the capacity assertion must begin from an explicitly empty active
        // session set instead of assuming collection execution order.
        await using (var isolation = new NpgsqlConnection(connectionString))
        {
            await isolation.OpenAsync();
            await using var revokeLeftovers = new NpgsqlCommand(
                """
                UPDATE identity.sessions
                SET revoked_at_utc = clock_timestamp(),
                    revoke_reason = 'integration_test_cleanup'
                WHERE revoked_at_utc IS NULL;
                """,
                isolation);
            await revokeLeftovers.ExecuteNonQueryAsync();
        }

        var clock = new ManualTimeProvider(new DateTimeOffset(2026, 11, 4, 12, 0, 0, TimeSpan.Zero));
        var services = new ServiceCollection();
        var configuration = new ConfigurationBuilder()
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["IdentityAccess:PrivacyHmacKey"] = Convert.ToBase64String(Enumerable.Range(1, 32).Select(x => (byte)x).ToArray()),
                ["ConnectionStrings:MDGsmDatabase"] = connectionString
            })
            .Build();

        services.AddMdGsmPersistence(configuration);
        services.AddIdentityAccessSecurity(configuration);
        services.AddSingleton<TimeProvider>(clock);
        services.AddScoped<IDatabaseClock>(_ => new ManualDatabaseClock(clock));
        services.AddScoped<LoginHandler>();
        services.AddScoped<SessionHeartbeatHandler>();
        services.AddScoped<ChangeOwnPasswordHandler>();
        await using var provider = services.BuildServiceProvider(validateScopes: true);

        var hasher = provider.GetRequiredService<IPasswordHasher>();
        var tokenFactory = provider.GetRequiredService<IAccessTokenFactory>();
        var digest = provider.GetRequiredService<IPrivacyDigest>();
        var sharedPasswordHash = hasher.Hash("Correct-Password-2026!");
        var createdBootstrapOwner = false;

        await using (var setup = provider.CreateAsyncScope())
        {
            var db = setup.ServiceProvider.GetRequiredService<MdGsmDbContext>();
            await db.Database.EnsureCreatedAsync();
            if (!await db.IdentitySystemSettings.AnyAsync(x => x.SettingsId == 1))
            {
                db.IdentitySystemSettings.Add(new IdentitySystemSettingsRow
                {
                    SettingsId = 1,
                    MaxActiveUsers = 5,
                    HeartbeatIntervalSeconds = 30,
                    SessionLeaseSeconds = 180,
                    UpdatedAtUtc = clock.GetUtcNow()
                });
            }

            if (!await db.IdentityAccounts.AnyAsync(x => x.LoginNameNormalized == "LOCKOUTUSER"))
                db.IdentityAccounts.Add(CreateAccount("lockoutuser", sharedPasswordHash, clock.GetUtcNow()));
            for (var i = 1; i <= 8; i++)
            {
                var normalized = $"CAPACITY{i}";
                if (!await db.IdentityAccounts.AnyAsync(x => x.LoginNameNormalized == normalized))
                    db.IdentityAccounts.Add(CreateAccount($"capacity{i}", sharedPasswordHash, clock.GetUtcNow()));
            }
            if (!await db.IdentityAccounts.AnyAsync(x => x.IsBootstrapAccount))
            {
                var owner = CreateAccount("capacityowner", sharedPasswordHash, clock.GetUtcNow());
                owner.DisplayName = "Product Owner";
                owner.Email = "owner@mdgsm.invalid";
                owner.IsBootstrapAccount = true;
                db.IdentityAccounts.Add(owner);
                createdBootstrapOwner = true;
            }
            await db.SaveChangesAsync();
        }

        var lockoutSource = Digest(digest, "lockout-source");
        for (var attempt = 0; attempt < Account.FailedAttemptLimit; attempt++)
        {
            using var scope = provider.CreateScope();
            var handler = scope.ServiceProvider.GetRequiredService<LoginHandler>();
            var result = await handler.HandleAsync(
                new LoginCommand("lockoutuser", "wrong-password", Guid.CreateVersion7(),
                    lockoutSource, $"lockout-{attempt}"), CancellationToken.None);
            Assert.False(result.Succeeded);
            Assert.Equal(LoginFailure.InvalidCredentials, result.Failure);

            // Read back through a fresh scope after every attempt. This proves that
            // the counter is committed to PostgreSQL, not merely changed in memory.
            await AssertFailedAttemptCountPersistedAsync(provider, "LOCKOUTUSER", attempt + 1, clock);
        }

        clock.Advance(Account.LockDuration + TimeSpan.FromMinutes(1));
        LoginOutcome successful;
        using (var scope = provider.CreateScope())
        {
            successful = await scope.ServiceProvider.GetRequiredService<LoginHandler>()
                .HandleAsync(new LoginCommand("lockoutuser", "Correct-Password-2026!", Guid.CreateVersion7(),
                    Digest(digest, "lockout-source-after-window"), "lockout-recovery"), CancellationToken.None);
        }
        Assert.True(successful.Succeeded);
        Assert.NotNull(successful.AccessToken);
        Assert.NotNull(successful.LeaseExpiresAtUtc);

        var accountId = await ReadAccountId(provider, "LOCKOUTUSER");
        var token = successful.AccessToken!;
        var tokenDigest = tokenFactory.ComputeDigest(token);
        clock.Advance(TimeSpan.FromMinutes(1));
        using (var scope = provider.CreateScope())
        {
            var heartbeat = scope.ServiceProvider.GetRequiredService<SessionHeartbeatHandler>();
            Assert.True(await heartbeat.HandleAsync(token, 1, CancellationToken.None));
        }

        await using (var verifyHeartbeat = provider.CreateAsyncScope())
        {
            var db = verifyHeartbeat.ServiceProvider.GetRequiredService<MdGsmDbContext>();
            var session = await db.IdentitySessions.SingleAsync(x => x.TokenDigest == tokenDigest);
            Assert.Equal(clock.GetUtcNow().Add(TimeSpan.FromSeconds(180)), session.LeaseExpiresAtUtc);
            Assert.Equal(session.CreatedAtUtc, session.LastSeenAtUtc);
        }

        using (var scope = provider.CreateScope())
        {
            var sessions = scope.ServiceProvider.GetRequiredService<ISessionStore>();
            Assert.True(await sessions.TryRecordActivityAsync(
                tokenDigest, 1, clock.GetUtcNow(), clock.GetUtcNow().Add(TimeSpan.FromSeconds(180)), CancellationToken.None));
        }
        await using (var verifyActivity = provider.CreateAsyncScope())
        {
            var db = verifyActivity.ServiceProvider.GetRequiredService<MdGsmDbContext>();
            var session = await db.IdentitySessions.SingleAsync(x => x.TokenDigest == tokenDigest);
            Assert.Equal(clock.GetUtcNow(), session.LastSeenAtUtc);
        }

        using (var scope = provider.CreateScope())
        {
            var changePassword = scope.ServiceProvider.GetRequiredService<ChangeOwnPasswordHandler>();
            Assert.True(await changePassword.HandleAsync(accountId, "Correct-Password-2026!",
                "Changed-Password-2026!", "password-change-integration", CancellationToken.None));
        }

        using (var scope = provider.CreateScope())
        {
            var heartbeat = scope.ServiceProvider.GetRequiredService<SessionHeartbeatHandler>();
            Assert.False(await heartbeat.HandleAsync(token, 1, CancellationToken.None));
        }

        await using (var configureCapacity = provider.CreateAsyncScope())
        {
            var db = configureCapacity.ServiceProvider.GetRequiredService<MdGsmDbContext>();
            await db.IdentitySystemSettings.Where(x => x.SettingsId == 1)
                .ExecuteUpdateAsync(s => s.SetProperty(x => x.MaxActiveUsers, 5));
        }

        var outcomes = new ConcurrentBag<(string Username, LoginOutcome Outcome)>();
        var tasks = Enumerable.Range(1, 8).Select(async i =>
        {
            using var scope = provider.CreateScope();
            var handler = scope.ServiceProvider.GetRequiredService<LoginHandler>();
            var username = $"capacity{i}";
            var outcome = await handler.HandleAsync(
                new LoginCommand(username, "Correct-Password-2026!", Guid.CreateVersion7(),
                    Digest(digest, $"capacity-source-{i}"), $"capacity-login-{i}"),
                CancellationToken.None);
            outcomes.Add((username, outcome));
        });
        await Task.WhenAll(tasks);

        Assert.Equal(5, outcomes.Count(x => x.Outcome.Succeeded));
        Assert.Equal(3, outcomes.Count(x => x.Outcome.Failure == LoginFailure.SessionCapacityReached));

        var activeDistinctAccounts = 0;
        await using (var verifyCapacity = provider.CreateAsyncScope())
        {
            var sessions = verifyCapacity.ServiceProvider.GetRequiredService<ISessionStore>();
            activeDistinctAccounts = await sessions.CountDistinctActiveAccountsAsync(
                clock.GetUtcNow(), CancellationToken.None);
        }
        Assert.Equal(5, activeDistinctAccounts);

        if (createdBootstrapOwner)
        {
            using var ownerScope = provider.CreateScope();
            var ownerLogin = await ownerScope.ServiceProvider.GetRequiredService<LoginHandler>()
                .HandleAsync(new LoginCommand("capacityowner", "Correct-Password-2026!", Guid.CreateVersion7(),
                    Digest(digest, "bootstrap-owner-at-capacity"), "bootstrap-owner-at-capacity"), CancellationToken.None);
            Assert.True(ownerLogin.Succeeded);
            await using var verifyOwnerSeat = provider.CreateAsyncScope();
            var sessions = verifyOwnerSeat.ServiceProvider.GetRequiredService<ISessionStore>();
            Assert.Equal(5, await sessions.CountDistinctActiveAccountsAsync(clock.GetUtcNow(), CancellationToken.None));
        }

        var activeUsername = outcomes
            .Where(x => x.Outcome.Succeeded)
            .Select(x => x.Username)
            .OrderBy(x => x, StringComparer.Ordinal)
            .First();
        var activeAccountId = await ReadAccountId(provider, activeUsername.ToUpperInvariant());
        using (var secondClient = provider.CreateScope())
        {
            var result = await secondClient.ServiceProvider.GetRequiredService<LoginHandler>()
                .HandleAsync(new LoginCommand(activeUsername, "Correct-Password-2026!", Guid.CreateVersion7(),
                    Digest(digest, "same-account-second-client"), "same-account-second-client"),
                    CancellationToken.None);
            Assert.False(result.Succeeded);
            Assert.Equal(LoginFailure.SessionCapacityReached, result.Failure);
        }

        await using (var finalCheck = provider.CreateAsyncScope())
        {
            var db = finalCheck.ServiceProvider.GetRequiredService<MdGsmDbContext>();
            var now = clock.GetUtcNow();
            var sessions = finalCheck.ServiceProvider.GetRequiredService<ISessionStore>();
            var sameAccountSessions = await db.IdentitySessions
                .CountAsync(x => x.AccountId == activeAccountId.Value && x.RevokedAtUtc == null && x.LeaseExpiresAtUtc > now);
            Assert.Equal(5, await sessions.CountDistinctActiveAccountsAsync(now, CancellationToken.None));
            Assert.Equal(1, sameAccountSessions);
        }

        // Keep this shared disposable database deterministic for the other integration tests.
        await using (var cleanup = provider.CreateAsyncScope())
        {
            var db = cleanup.ServiceProvider.GetRequiredService<MdGsmDbContext>();
            var cleanupAt = clock.GetUtcNow();
            await db.IdentitySessions.Where(x => x.RevokedAtUtc == null)
                .ExecuteUpdateAsync(s => s.SetProperty(x => x.RevokedAtUtc, cleanupAt)
                    .SetProperty(x => x.RevokeReason, "integration_test_cleanup"));
            await db.IdentitySystemSettings.Where(x => x.SettingsId == 1)
                .ExecuteUpdateAsync(s => s.SetProperty(x => x.MaxActiveUsers, 5));
        }
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Failed_login_attempt_counter_is_committed_and_read_back_from_postgresql()
    {
        var connectionString = Environment.GetEnvironmentVariable("IdentityAccessTestConnectionString");
        Assert.False(string.IsNullOrWhiteSpace(connectionString));
        var builder = new NpgsqlConnectionStringBuilder(connectionString);
        Assert.Contains(builder.Host, new[] { "127.0.0.1", "localhost", "::1" });
        Assert.Matches("^mdgsm_identityaccess_disposable_[0-9]+_[0-9]+$", builder.Database);

        await using (var guard = new NpgsqlConnection(connectionString))
        {
            await guard.OpenAsync();
            await using var marker = new NpgsqlCommand(
                "SELECT shobj_description(oid, 'pg_database') FROM pg_database WHERE datname = current_database();",
                guard);
            var comment = (string?)await marker.ExecuteScalarAsync();
            Assert.StartsWith("MDGSM_DISPOSABLE_TEST_DB; IdentityAccess integration test only", comment);
        }

        var clock = new ManualTimeProvider(new DateTimeOffset(2026, 11, 4, 12, 0, 0, TimeSpan.Zero));
        var services = new ServiceCollection();
        var configuration = new ConfigurationBuilder()
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["IdentityAccess:PrivacyHmacKey"] = Convert.ToBase64String(Enumerable.Range(1, 32).Select(x => (byte)x).ToArray()),
                ["ConnectionStrings:MDGsmDatabase"] = connectionString
            })
            .Build();
        services.AddMdGsmPersistence(configuration);
        services.AddIdentityAccessSecurity(configuration);
        services.AddSingleton<TimeProvider>(clock);
        services.AddScoped<IDatabaseClock>(_ => new ManualDatabaseClock(clock));
        services.AddScoped<LoginHandler>();
        await using var provider = services.BuildServiceProvider(validateScopes: true);

        var hasher = provider.GetRequiredService<IPasswordHasher>();
        var digest = provider.GetRequiredService<IPrivacyDigest>();
        var passwordHash = hasher.Hash("Correct-Password-2026!");
        await using (var setup = provider.CreateAsyncScope())
        {
            var db = setup.ServiceProvider.GetRequiredService<MdGsmDbContext>();
            await db.Database.EnsureCreatedAsync();
            if (!await db.IdentitySystemSettings.AnyAsync(x => x.SettingsId == 1))
                db.IdentitySystemSettings.Add(new IdentitySystemSettingsRow
                {
                    SettingsId = 1,
                    MaxActiveUsers = 5,
                    HeartbeatIntervalSeconds = 30,
                    SessionLeaseSeconds = 180,
                    UpdatedAtUtc = clock.GetUtcNow()
                });
            if (!await db.IdentityAccounts.AnyAsync(x => x.LoginNameNormalized == "PERSISTCOUNTER"))
                db.IdentityAccounts.Add(CreateAccount("persistcounter", passwordHash, clock.GetUtcNow()));
            await db.SaveChangesAsync();
        }

        var sourceDigest = Digest(digest, "persist-counter-source");
        for (var attempt = 1; attempt <= Account.FailedAttemptLimit; attempt++)
        {
            using var scope = provider.CreateScope();
            var outcome = await scope.ServiceProvider.GetRequiredService<LoginHandler>().HandleAsync(
                new LoginCommand("persistcounter", "wrong-password", Guid.CreateVersion7(),
                    sourceDigest, $"persist-counter-{attempt}"), CancellationToken.None);
            Assert.False(outcome.Succeeded);
            Assert.Equal(LoginFailure.InvalidCredentials, outcome.Failure);
            await AssertFailedAttemptCountPersistedAsync(provider, "PERSISTCOUNTER", attempt, clock);
        }
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Login_capacity_ignores_sessions_with_disabled_accounts_or_stale_credential_versions()
    {
        var connectionString = Environment.GetEnvironmentVariable("IdentityAccessTestConnectionString");
        Assert.False(string.IsNullOrWhiteSpace(connectionString),
            "Session-capacity integration test requires a dedicated disposable PostgreSQL database.");
        var builder = new NpgsqlConnectionStringBuilder(connectionString);
        Assert.Contains(builder.Host, new[] { "127.0.0.1", "localhost", "::1" });
        Assert.Matches("^mdgsm_identityaccess_disposable_[0-9]+_[0-9]+$", builder.Database);

        await using (var guard = new NpgsqlConnection(connectionString))
        {
            await guard.OpenAsync();
            await using var marker = new NpgsqlCommand(
                "SELECT shobj_description(oid, 'pg_database') FROM pg_database WHERE datname = current_database();",
                guard);
            var comment = (string?)await marker.ExecuteScalarAsync();
            Assert.StartsWith("MDGSM_DISPOSABLE_TEST_DB; IdentityAccess integration test only", comment);
        }

        var options = new DbContextOptionsBuilder<MdGsmDbContext>()
            .UseNpgsql(connectionString)
            .Options;
        await using var db = new MdGsmDbContext(options);
        await db.Database.EnsureCreatedAsync();

        var now = DateTimeOffset.UtcNow;
        var accountId = Guid.CreateVersion7();
        var account = CreateAccount(
            "capacityversion" + Guid.CreateVersion7().ToString("N")[..10],
            "integration-only-placeholder",
            now);
        account.AccountId = accountId;
        account.CredentialVersion = 2;

        var session = new IdentitySessionRow
        {
            SessionId = Guid.CreateVersion7(),
            AccountId = accountId,
            TokenDigest = SHA256.HashData(Guid.CreateVersion7().ToByteArray()),
            CreatedAtUtc = now,
            LastSeenAtUtc = now,
            LeaseExpiresAtUtc = now.AddMinutes(3),
            CredentialVersionAtIssue = 1,
            ClientInstanceId = Guid.CreateVersion7()
        };

        var store = new PostgresIdentityAccessStores(db);
        var baselineActiveAccounts = await store.CountDistinctActiveAccountsAsync(
            now, CancellationToken.None);

        try
        {
            db.IdentityAccounts.Add(account);
            db.IdentitySessions.Add(session);
            await db.SaveChangesAsync();

            // The token has a future lease, but its credential version predates the
            // account's current password/credential version.
            Assert.False(await store.HasActiveSessionAsync(
                AccountId.From(accountId), now, CancellationToken.None));
            Assert.Equal(baselineActiveAccounts,
                await store.CountDistinctActiveAccountsAsync(now, CancellationToken.None));

            // The account is represented by an old session (13 hours since creation,
            // 20 minutes since user activity) whose PostgreSQL lease is still valid.
            // Neither age nor LastSeenAtUtc is an independent expiration policy.
            session.CredentialVersionAtIssue = account.CredentialVersion;
            await db.SaveChangesAsync();
            Assert.True(await store.HasActiveSessionAsync(
                AccountId.From(accountId), now, CancellationToken.None));
            Assert.Equal(baselineActiveAccounts + 1,
                await store.CountDistinctActiveAccountsAsync(now, CancellationToken.None));
            Assert.True(await store.TryHeartbeatAsync(
                session.TokenDigest, account.CredentialVersion, now, now.AddMinutes(3), CancellationToken.None));
            Assert.True(await store.TryRecordActivityAsync(
                session.TokenDigest, account.CredentialVersion, now, now.AddMinutes(3), CancellationToken.None));

            // More than fifteen minutes without user activity expires a session even
            // when its transport lease has been renewed by background heartbeat.
            session.LastSeenAtUtc = now.AddMinutes(-16);
            await db.SaveChangesAsync();
            Assert.False(await store.HasActiveSessionAsync(AccountId.From(accountId), now, CancellationToken.None));
            Assert.False(await store.TryHeartbeatAsync(
                session.TokenDigest, account.CredentialVersion, now, now.AddMinutes(3), CancellationToken.None));
            Assert.False(await store.TryRecordActivityAsync(
                session.TokenDigest, account.CredentialVersion, now, now.AddMinutes(3), CancellationToken.None));
            Assert.Equal(baselineActiveAccounts,
                await store.CountDistinctActiveAccountsAsync(now, CancellationToken.None));

            // Recent user activity cannot extend the twelve-hour absolute session lifetime.
            session.LastSeenAtUtc = now;
            session.CreatedAtUtc = now.AddHours(-13);
            await db.SaveChangesAsync();
            Assert.False(await store.HasActiveSessionAsync(AccountId.From(accountId), now, CancellationToken.None));
            Assert.False(await store.TryHeartbeatAsync(
                session.TokenDigest, account.CredentialVersion, now, now.AddMinutes(3), CancellationToken.None));
            Assert.False(await store.TryRecordActivityAsync(
                session.TokenDigest, account.CredentialVersion, now, now.AddMinutes(3), CancellationToken.None));
            Assert.Equal(baselineActiveAccounts,
                await store.CountDistinctActiveAccountsAsync(now, CancellationToken.None));

            session.CreatedAtUtc = now;
            await db.SaveChangesAsync();

            // A lease that has already expired cannot be resurrected by heartbeat/activity.
            session.LeaseExpiresAtUtc = now.AddSeconds(-1);
            await db.SaveChangesAsync();
            Assert.False(await store.TryHeartbeatAsync(
                session.TokenDigest, account.CredentialVersion, now, now.AddMinutes(3), CancellationToken.None));
            Assert.False(await store.TryRecordActivityAsync(
                session.TokenDigest, account.CredentialVersion, now, now.AddMinutes(3), CancellationToken.None));
            Assert.False(await store.HasActiveSessionAsync(
                AccountId.From(accountId), now, CancellationToken.None));
            Assert.Equal(baselineActiveAccounts,
                await store.CountDistinctActiveAccountsAsync(now, CancellationToken.None));

            session.LeaseExpiresAtUtc = now.AddMinutes(3);
            await db.SaveChangesAsync();

            // A disabled account cannot consume either per-account or global capacity.
            account.IsEnabled = false;
            await db.SaveChangesAsync();
            Assert.False(await store.HasActiveSessionAsync(
                AccountId.From(accountId), now, CancellationToken.None));
            Assert.Equal(baselineActiveAccounts,
                await store.CountDistinctActiveAccountsAsync(now, CancellationToken.None));
        }
        finally
        {
            await db.IdentitySessions
                .Where(x => x.SessionId == session.SessionId)
                .ExecuteDeleteAsync();
            await db.IdentityAccounts
                .Where(x => x.AccountId == accountId)
                .ExecuteDeleteAsync();
        }
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Session_identity_resolution_rejects_expired_revoked_disabled_stale_credentials_and_mandatory_password_change()
    {
        var connectionString = Environment.GetEnvironmentVariable("IdentityAccessTestConnectionString");
        Assert.False(string.IsNullOrWhiteSpace(connectionString),
            "Session resolver integration test requires a dedicated disposable PostgreSQL database.");
        var builder = new NpgsqlConnectionStringBuilder(connectionString);
        Assert.Contains(builder.Host, new[] { "127.0.0.1", "localhost", "::1" });
        Assert.Matches("^mdgsm_identityaccess_disposable_[0-9]+_[0-9]+$", builder.Database);

        await using (var guard = new NpgsqlConnection(connectionString))
        {
            await guard.OpenAsync();
            await using var marker = new NpgsqlCommand(
                "SELECT shobj_description(oid, 'pg_database') FROM pg_database WHERE datname = current_database();",
                guard);
            var comment = (string?)await marker.ExecuteScalarAsync();
            Assert.StartsWith("MDGSM_DISPOSABLE_TEST_DB; IdentityAccess integration test only", comment);
        }

        var options = new DbContextOptionsBuilder<MdGsmDbContext>()
            .UseNpgsql(connectionString)
            .Options;
        await using var db = new MdGsmDbContext(options);
        await db.Database.EnsureCreatedAsync();

        var now = DateTimeOffset.UtcNow;
        var accountId = Guid.CreateVersion7();
        var username = "sessionresolver" + Guid.NewGuid().ToString("N")[..12];
        var account = CreateAccount(username, "integration-only-placeholder", now);
        account.AccountId = accountId;
        var digest = SHA256.HashData(Guid.NewGuid().ToByteArray());
        var session = new IdentitySessionRow
        {
            SessionId = Guid.CreateVersion7(),
            AccountId = accountId,
            TokenDigest = digest,
            CreatedAtUtc = now,
            LastSeenAtUtc = now,
            LeaseExpiresAtUtc = now.AddMinutes(3),
            CredentialVersionAtIssue = 1,
            ClientInstanceId = Guid.CreateVersion7()
        };
        db.IdentityAccounts.Add(account);
        db.IdentitySessions.Add(session);
        await db.SaveChangesAsync();

        var resolver = new PostgresSessionIdentityResolver(db);
        var valid = await resolver.ResolveAsync(digest, now, CancellationToken.None);
        Assert.NotNull(valid);
        Assert.Equal(AccountId.From(accountId), valid!.AccountId);
        Assert.Equal(1L, valid!.CredentialVersion);

        // Idle sessions expire even when their transport lease is still valid.
        session.LastSeenAtUtc = now.AddMinutes(-16);
        await db.SaveChangesAsync();
        Assert.Null(await resolver.ResolveAsync(digest, now, CancellationToken.None));

        // User activity cannot extend the absolute twelve-hour lifetime.
        session.LastSeenAtUtc = now;
        session.CreatedAtUtc = now.AddHours(-13);
        await db.SaveChangesAsync();
        Assert.Null(await resolver.ResolveAsync(digest, now, CancellationToken.None));

        session.CreatedAtUtc = now;
        await db.SaveChangesAsync();
        Assert.NotNull(await resolver.ResolveAsync(digest, now, CancellationToken.None));

        // Expiration is also determined by the PostgreSQL transport lease.
        session.LeaseExpiresAtUtc = now.AddSeconds(-1);
        await db.SaveChangesAsync();
        Assert.Null(await resolver.ResolveAsync(digest, now, CancellationToken.None));

        session.LeaseExpiresAtUtc = now.AddMinutes(3);
        session.RevokedAtUtc = now;
        await db.SaveChangesAsync();
        Assert.Null(await resolver.ResolveAsync(digest, now, CancellationToken.None));

        session.RevokedAtUtc = null;
        account.IsEnabled = false;
        await db.SaveChangesAsync();
        Assert.Null(await resolver.ResolveAsync(digest, now, CancellationToken.None));

        account.IsEnabled = true;
        account.CredentialVersion = 2;
        await db.SaveChangesAsync();
        Assert.Null(await resolver.ResolveAsync(digest, now, CancellationToken.None));

        session.CredentialVersionAtIssue = 2;
        account.MustChangePassword = true;
        await db.SaveChangesAsync();
        var restricted = await resolver.ResolveAsync(digest, now, CancellationToken.None);
        Assert.NotNull(restricted);
        Assert.True(restricted!.MustChangePassword);

        session.RevokedAtUtc = now;
        await db.SaveChangesAsync();
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Persons_read_permission_is_live_and_denies_revoked_or_disabled_access()
    {
        var connectionString = Environment.GetEnvironmentVariable("IdentityAccessTestConnectionString");
        Assert.False(string.IsNullOrWhiteSpace(connectionString),
            "Permission-store integration test requires a dedicated disposable PostgreSQL database.");
        var builder = new NpgsqlConnectionStringBuilder(connectionString);
        Assert.Contains(builder.Host, new[] { "127.0.0.1", "localhost", "::1" });
        Assert.Matches("^mdgsm_identityaccess_disposable_[0-9]+_[0-9]+$", builder.Database);

        await using (var guard = new NpgsqlConnection(connectionString))
        {
            await guard.OpenAsync();
            await using var marker = new NpgsqlCommand(
                "SELECT shobj_description(oid, 'pg_database') FROM pg_database WHERE datname = current_database();",
                guard);
            var comment = (string?)await marker.ExecuteScalarAsync();
            Assert.StartsWith("MDGSM_DISPOSABLE_TEST_DB; IdentityAccess integration test only", comment);
        }

        var configuration = new ConfigurationBuilder()
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["ConnectionStrings:MDGsmDatabase"] = connectionString
            })
            .Build();
        var services = new ServiceCollection();
        services.AddMdGsmPersistence(configuration);
        services.AddSingleton<TimeProvider>(TimeProvider.System);
        await using var provider = services.BuildServiceProvider(validateScopes: true);

        var now = DateTimeOffset.UtcNow;
        var username = "personsread" + Guid.NewGuid().ToString("N")[..10];
        var account = CreateAccount(username, "integration-only-placeholder", now);
        var roleId = Guid.CreateVersion7();
        var permissionId = Guid.Empty;
        var unapprovedPermissionId = Guid.Empty;
        var createdReadPermission = false;
        var readPermissionWasActive = true;
        var createdUnapprovedPermission = false;
        await using (var setup = provider.CreateAsyncScope())
        {
            var db = setup.ServiceProvider.GetRequiredService<MdGsmDbContext>();
            await db.Database.EnsureCreatedAsync();
            db.IdentityAccounts.Add(account);
            db.IdentityRoles.Add(new IdentityRoleRow
            {
                RoleId = roleId,
                RoleKey = "integration_persons_reader_" + Guid.NewGuid().ToString("N")[..8],
                DisplayName = "Integration Persons Reader",
                Description = "Disposable integration test role",
                IsSystemRole = false,
                IsAssignable = true,
                CreatedAtUtc = now,
                UpdatedAtUtc = now
            });
            var readPermission = await db.IdentityPermissions
                .SingleOrDefaultAsync(x => x.PermissionKey == "persons.read");
            if (readPermission is null)
            {
                permissionId = Guid.CreateVersion7();
                createdReadPermission = true;
                readPermission = new IdentityPermissionRow
                {
                    PermissionId = permissionId,
                    PermissionKey = "persons.read",
                    DisplayName = "Read Persons",
                    Description = "Read Persons records",
                    RiskLevel = "standard",
                    IsActive = true
                };
                db.IdentityPermissions.Add(readPermission);
            }
            else
            {
                permissionId = readPermission.PermissionId;
                readPermissionWasActive = readPermission.IsActive;
                readPermission.IsActive = true;
            }
            db.IdentityAccountRoles.Add(new IdentityAccountRoleRow
            {
                AccountId = account.AccountId,
                RoleId = roleId,
                AssignedAtUtc = now,
                AssignmentReason = "integration-test"
            });
            db.IdentityRolePermissions.Add(new IdentityRolePermissionRow
            {
                RoleId = roleId,
                PermissionId = permissionId
            });

            var unapprovedPermission = await db.IdentityPermissions
                .SingleOrDefaultAsync(x => x.PermissionKey == "persons.workflow.promote");
            if (unapprovedPermission is null)
            {
                unapprovedPermissionId = Guid.CreateVersion7();
                createdUnapprovedPermission = true;
                unapprovedPermission = new IdentityPermissionRow
                {
                    PermissionId = unapprovedPermissionId,
                    PermissionKey = "persons.workflow.promote",
                    DisplayName = "Unapproved workflow promotion",
                    Description = "Negative test only; not an approved catalog key",
                    RiskLevel = "standard",
                    IsActive = true
                };
                db.IdentityPermissions.Add(unapprovedPermission);
            }
            else
            {
                unapprovedPermissionId = unapprovedPermission.PermissionId;
                unapprovedPermission.IsActive = true;
            }
            db.IdentityRolePermissions.Add(new IdentityRolePermissionRow
            {
                RoleId = roleId,
                PermissionId = unapprovedPermissionId
            });
            await db.SaveChangesAsync();
        }

        using (var scope = provider.CreateScope())
        {
            var permissions = scope.ServiceProvider.GetRequiredService<IRolePermissionStore>();
            Assert.True(await permissions.HasPermissionAsync(
                AccountId.From(account.AccountId), "persons.read", CancellationToken.None));
            Assert.False(await permissions.HasPermissionAsync(
                AccountId.From(account.AccountId), "persons.workflow.promote", CancellationToken.None),
                "An active database grant for a key outside the owner-approved catalog must still deny.");
        }

        await using (var revoke = provider.CreateAsyncScope())
        {
            var db = revoke.ServiceProvider.GetRequiredService<MdGsmDbContext>();
            await db.IdentityPermissions.Where(x => x.PermissionId == permissionId)
                .ExecuteUpdateAsync(s => s.SetProperty(x => x.IsActive, false));
        }

        using (var scope = provider.CreateScope())
        {
            var permissions = scope.ServiceProvider.GetRequiredService<IRolePermissionStore>();
            Assert.False(await permissions.HasPermissionAsync(
                AccountId.From(account.AccountId), "persons.read", CancellationToken.None));
        }

        await using (var disable = provider.CreateAsyncScope())
        {
            var db = disable.ServiceProvider.GetRequiredService<MdGsmDbContext>();
            await db.IdentityAccounts.Where(x => x.AccountId == account.AccountId)
                .ExecuteUpdateAsync(s => s.SetProperty(x => x.IsEnabled, false));
        }

        using (var scope = provider.CreateScope())
        {
            var permissions = scope.ServiceProvider.GetRequiredService<IRolePermissionStore>();
            Assert.False(await permissions.HasPermissionAsync(
                AccountId.From(account.AccountId), "persons.read", CancellationToken.None));
        }

        await using (var cleanup = provider.CreateAsyncScope())
        {
            var db = cleanup.ServiceProvider.GetRequiredService<MdGsmDbContext>();
            await db.IdentityRolePermissions.Where(x => x.RoleId == roleId).ExecuteDeleteAsync();
            if (createdUnapprovedPermission)
                await db.IdentityPermissions.Where(x => x.PermissionId == unapprovedPermissionId).ExecuteDeleteAsync();
            if (createdReadPermission)
                await db.IdentityPermissions.Where(x => x.PermissionId == permissionId).ExecuteDeleteAsync();
            else
                await db.IdentityPermissions.Where(x => x.PermissionId == permissionId)
                    .ExecuteUpdateAsync(s => s.SetProperty(x => x.IsActive, readPermissionWasActive));
        }
    }

    private static IdentityAccountRow CreateAccount(string username, string passwordHash, DateTimeOffset now)
    {
        var parsed = Username.Parse(username);
        return new IdentityAccountRow
        {
        AccountId = Guid.CreateVersion7(),
        LoginName = parsed.DisplayValue,
        LoginNameNormalized = parsed.NormalizedValue,
        PasswordHash = passwordHash,
        PasswordHashVersion = 1,
        MustChangePassword = false,
        IsEnabled = true,
        IsBootstrapAccount = false,
        CredentialVersion = 1,
        FailedAttemptCount = 0,
        CreatedAtUtc = now,
        UpdatedAtUtc = now
        };
    }

    private static async Task AssertFailedAttemptCountPersistedAsync(
        ServiceProvider provider, string normalizedUsername, int expectedCount, TimeProvider clock)
    {
        await using var scope = provider.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<MdGsmDbContext>();
        var row = await db.IdentityAccounts.SingleAsync(x => x.LoginNameNormalized == normalizedUsername);
        Assert.Equal(expectedCount, row.FailedAttemptCount);

        if (expectedCount == Account.FailedAttemptLimit)
            Assert.True(row.LockedUntil > clock.GetUtcNow());
        else
            Assert.Null(row.LockedUntil);
    }

    private static async Task<AccountId> ReadAccountId(ServiceProvider provider, string normalizedUsername)
    {
        await using var scope = provider.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<MdGsmDbContext>();
        var id = await db.IdentityAccounts.Where(x => x.LoginNameNormalized == normalizedUsername)
            .Select(x => x.AccountId).SingleAsync();
        return AccountId.From(id);
    }

    private static string Digest(IPrivacyDigest digest, string value) =>
        Convert.ToHexString(digest.ComputeSha256(value));

    private sealed class ManualDatabaseClock(TimeProvider clock) : IDatabaseClock
    {
        public Task<DateTimeOffset> GetUtcNowAsync(CancellationToken ct) => Task.FromResult(clock.GetUtcNow());
    }

    private sealed class ManualTimeProvider(DateTimeOffset initial) : TimeProvider
    {
        private DateTimeOffset _now = initial;
        public override DateTimeOffset GetUtcNow() => _now;
        public void Advance(TimeSpan amount) => _now = _now.Add(amount);
    }
}
