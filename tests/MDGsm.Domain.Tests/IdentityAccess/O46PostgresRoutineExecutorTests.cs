using System.Security.Cryptography;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

public sealed class O46PostgresRoutineExecutorTests
{
    private const string ConnectionStringVariable = "MDGSM_O46_TEST_CONNECTION_STRING";
    private const string RequireConnectionVariable = "MDGSM_O46_REQUIRE_POSTGRES_TESTS";
    private const string LocalSid = "S-1-5-21-1-2-3-1001";

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Dedicated_executor_calls_real_routines_and_concurrent_exact_replays_create_one_owner_binding()
    {
        var connectionString = GetRequiredConnectionString();
        if (string.IsNullOrEmpty(connectionString)) return;

        var installationId = Guid.Parse("00000000-0000-7000-8000-000000000001");
        var setupOperationId = Guid.Parse("00000000-0000-7000-8000-000000000002");
        var challengeRequestId = Guid.Parse("00000000-0000-7000-8000-000000000003");
        var challengeId = Guid.Parse("00000000-0000-7000-8000-000000000004");
        var accountId = Guid.Parse("00000000-0000-7000-8000-000000000005");
        var rawChallenge = Enumerable.Repeat((byte)0xC3, 32).ToArray();
        var verifier = SHA256.HashData(rawChallenge);
        var issueFingerprint = Convert.FromHexString(O46RequestFingerprint.CreateIssue(
            installationId, setupOperationId, challengeRequestId, challengeId, LocalSid,
            O46PostgresRoutineExecutor.BootstrapPurpose, verifier, O46JournalPayload.CurrentContractVersion));
        var claimFingerprint = Convert.FromHexString(O46RequestFingerprint.CreateClaim(
            installationId, setupOperationId, accountId, "OWNER", "Initial Owner",
            "owner@example.invalid", "fixture-versioned-password-hash",
            O46JournalPayload.CurrentPasswordHashVersion));

        try
        {
            await using var executorA = O46PostgresRoutineExecutor.CreateDedicated(connectionString);
            await using var executorB = O46PostgresRoutineExecutor.CreateDedicated(connectionString);

            var issueRequest = new O46IssueChallengeRequest(
                installationId, setupOperationId, challengeRequestId, challengeId,
                LocalSid, O46PostgresRoutineExecutor.BootstrapPurpose, verifier, issueFingerprint);

            var alteredIssueFingerprint = issueFingerprint.ToArray();
            alteredIssueFingerprint[0] ^= 0x01;
            try
            {
                await Assert.ThrowsAnyAsync<Exception>(() =>
                    executorA.IssueAsync(issueRequest with { RequestFingerprint = alteredIssueFingerprint }));
            }
            finally
            {
                CryptographicOperations.ZeroMemory(alteredIssueFingerprint);
            }

            // Two independent one-connection pools contend on the same
            // InstallationId/request identifier. Both must observe one exact Issue.
            var issueResults = await Task.WhenAll(
                executorA.IssueAsync(issueRequest),
                executorB.IssueAsync(issueRequest));

            Assert.All(issueResults, result =>
            {
                Assert.Equal("ISSUED", result.Outcome);
                Assert.Equal(challengeId, result.ChallengeId);
                Assert.Equal(DateTimeKind.Utc, result.ExpiresAtUtc.Kind);
            });
            Assert.Equal(issueResults[0].ExpiresAtUtc, issueResults[1].ExpiresAtUtc);

            var claimRequestA = new O46ClaimOwnerRequest(
                installationId, setupOperationId, challengeId, LocalSid,
                O46PostgresRoutineExecutor.BootstrapPurpose, rawChallenge.ToArray(),
                accountId, "OWNER", "fixture-versioned-password-hash",
                "Initial Owner", "owner@example.invalid", claimFingerprint);
            var claimRequestB = claimRequestA with { RawChallenge = rawChallenge.ToArray() };

            // Concurrent Claim is serialized in PostgreSQL. Exactly one call
            // creates the owner; the other is an immutable COMMITTED_MATCH replay.
            var claimResults = await Task.WhenAll(
                executorA.ClaimAsync(claimRequestA),
                executorB.ClaimAsync(claimRequestB));

            Assert.Equal(1, claimResults.Count(result => result.Outcome == "CLAIMED_NOW"));
            Assert.Equal(1, claimResults.Count(result => result.Outcome == "COMMITTED_MATCH"));
            Assert.All(claimResults, result =>
            {
                Assert.Equal(accountId, result.AccountId);
                Assert.Equal(setupOperationId, result.ReceiptId);
            });

            var exactReplay = await executorA.ClaimAsync(
                claimRequestA with { RawChallenge = rawChallenge.ToArray() });
            Assert.Equal("COMMITTED_MATCH", exactReplay.Outcome);
            Assert.Equal(accountId, exactReplay.AccountId);
            Assert.Equal(setupOperationId, exactReplay.ReceiptId);

            var alteredChallenge = rawChallenge.ToArray();
            alteredChallenge[0] ^= 0x01;
            try
            {
                await Assert.ThrowsAnyAsync<Exception>(() =>
                    executorA.ClaimAsync(claimRequestA with { RawChallenge = alteredChallenge }));
            }
            finally
            {
                CryptographicOperations.ZeroMemory(alteredChallenge);
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(rawChallenge);
            CryptographicOperations.ZeroMemory(verifier);
            CryptographicOperations.ZeroMemory(issueFingerprint);
            CryptographicOperations.ZeroMemory(claimFingerprint);
        }
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Claim_rejects_a_database_seeded_expired_challenge_using_the_server_clock()
    {
        var connectionString = GetRequiredConnectionString();
        if (string.IsNullOrEmpty(connectionString)) return;

        var installationId = Guid.Parse("00000000-0000-7000-8000-000000000201");
        var setupOperationId = Guid.Parse("00000000-0000-7000-8000-000000000202");
        var challengeId = Guid.Parse("00000000-0000-7000-8000-000000000204");
        var accountId = Guid.Parse("00000000-0000-7000-8000-000000000205");
        var rawChallenge = Enumerable.Repeat((byte)0x66, 32).ToArray();
        var fingerprint = Convert.FromHexString(O46RequestFingerprint.CreateClaim(
            installationId, setupOperationId, accountId, "EXPIRED", "Expired Fixture",
            "expired@example.invalid", "fixture-expired-password-hash",
            O46JournalPayload.CurrentPasswordHashVersion));

        try
        {
            await using var executor = O46PostgresRoutineExecutor.CreateDedicated(connectionString);
            var request = new O46ClaimOwnerRequest(
                installationId, setupOperationId, challengeId, LocalSid,
                O46PostgresRoutineExecutor.BootstrapPurpose, rawChallenge,
                accountId, "EXPIRED", "fixture-expired-password-hash",
                "Expired Fixture", "expired@example.invalid", fingerprint);

            await Assert.ThrowsAnyAsync<Exception>(() => executor.ClaimAsync(request));
        }
        finally
        {
            CryptographicOperations.ZeroMemory(rawChallenge);
            CryptographicOperations.ZeroMemory(fingerprint);
        }
    }

    [Fact]
    public void Executor_rejects_non_local_or_non_api_connection_strings()
    {
        Assert.Throws<ArgumentException>(() => O46PostgresRoutineExecutor.CreateDedicated(
            "Host=example.invalid;Database=mdgsm;Username=mdgsm_api_runtime;Password=not-a-secret;Pooling=true"));

        Assert.Throws<ArgumentException>(() => O46PostgresRoutineExecutor.CreateDedicated(
            "Host=127.0.0.1;Database=postgres;Username=mdgsm_api_runtime;Password=not-a-secret;Pooling=true"));

        Assert.Throws<ArgumentException>(() => O46PostgresRoutineExecutor.CreateDedicated(
            "Host=127.0.0.1;Database=mdgsm;Username=postgres;Password=not-a-secret;Pooling=true"));
    }

    [Fact]
    public void Issue_payload_requires_fixed_purpose_and_32_byte_verifier_and_fingerprint()
    {
        var installationId = Guid.NewGuid();
        var setupOperationId = Guid.NewGuid();
        var challengeRequestId = Guid.NewGuid();
        var challengeId = Guid.NewGuid();
        var verifier = new byte[32];
        var fingerprint = Convert.FromHexString(O46RequestFingerprint.CreateIssue(
            installationId, setupOperationId, challengeRequestId, challengeId, LocalSid,
            O46PostgresRoutineExecutor.BootstrapPurpose, verifier, O46JournalPayload.CurrentContractVersion));
        var request = new O46IssueChallengeRequest(
            installationId, setupOperationId, challengeRequestId, challengeId,
            LocalSid, O46PostgresRoutineExecutor.BootstrapPurpose, verifier, fingerprint);

        request.Validate();

        Assert.Throws<ArgumentException>(() => (request with { Purpose = "OTHER" }).Validate());
        Assert.Throws<ArgumentException>(() => (request with { Verifier = new byte[31] }).Validate());
        Assert.Throws<ArgumentException>(() => (request with { RequestFingerprint = new byte[33] }).Validate());
        Assert.Throws<ArgumentException>(() => (request with { LocalSid = "owner" }).Validate());
        CryptographicOperations.ZeroMemory(verifier);
        CryptographicOperations.ZeroMemory(fingerprint);
    }

    [Fact]
    public void Claim_payload_requires_ephemeral_32_byte_challenge_and_final_credential_hash()
    {
        var installationId = Guid.NewGuid();
        var setupOperationId = Guid.NewGuid();
        var challengeId = Guid.NewGuid();
        var accountId = Guid.NewGuid();
        var challengeDigest = new byte[32];
        var username = "OWNER";
        var passwordHash = "versioned-hash";
        var displayName = "Owner";
        var email = "owner@example.invalid";
        var fingerprint = Convert.FromHexString(O46RequestFingerprint.CreateClaim(
            installationId, setupOperationId, accountId, username, displayName, email,
            passwordHash, O46JournalPayload.CurrentPasswordHashVersion));
        var request = new O46ClaimOwnerRequest(
            installationId, setupOperationId, challengeId, LocalSid,
            O46PostgresRoutineExecutor.BootstrapPurpose, challengeDigest, accountId,
            username, passwordHash, displayName, email, fingerprint);

        request.Validate();

        Assert.Throws<ArgumentException>(() => (request with { RawChallenge = new byte[31] }).Validate());
        Assert.Throws<ArgumentException>(() => (request with { PasswordHash = "" }).Validate());
        CryptographicOperations.ZeroMemory(challengeDigest);
        CryptographicOperations.ZeroMemory(fingerprint);
    }

    private static string GetRequiredConnectionString()
    {
        var connectionString = Environment.GetEnvironmentVariable(ConnectionStringVariable);
        if (!string.IsNullOrWhiteSpace(connectionString))
            return connectionString;

        if (string.Equals(
                Environment.GetEnvironmentVariable(RequireConnectionVariable),
                "true",
                StringComparison.OrdinalIgnoreCase))
        {
            throw new InvalidOperationException(
                $"{ConnectionStringVariable} is required when {RequireConnectionVariable}=true.");
        }

        // Local runs do not silently connect to a developer or production database.
        return string.Empty;
    }
}