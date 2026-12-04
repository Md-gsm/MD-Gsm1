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
        byte[]? claimRawChallengeA = null;
        byte[]? claimRawChallengeB = null;
        byte[]? exactReplayChallenge = null;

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
            // InstallationId/request identifier. The first DB call commits but
            // its client acknowledgement is dropped; the second exact request
            // races it and the subsequent retry must resolve the same Issue.
            var lostIssueAckTask = CommitAndLoseAcknowledgementAsync(
                () => executorA.IssueAsync(issueRequest));
            var concurrentIssueTask = executorB.IssueAsync(issueRequest);

            await Assert.ThrowsAsync<O46CommitOutcomeUnknownException>(async () =>
                await lostIssueAckTask);
            var concurrentIssue = await concurrentIssueTask;
            Assert.Equal("ISSUED", concurrentIssue.Outcome);
            Assert.Equal(challengeId, concurrentIssue.ChallengeId);
            Assert.Equal(DateTimeKind.Utc, concurrentIssue.ExpiresAtUtc.Kind);

            var recoveredIssue = await executorA.IssueAsync(issueRequest);
            Assert.Equal("ISSUED", recoveredIssue.Outcome);
            Assert.Equal(challengeId, recoveredIssue.ChallengeId);
            Assert.Equal(concurrentIssue.ExpiresAtUtc, recoveredIssue.ExpiresAtUtc);

            var claimRequestA = new O46ClaimOwnerRequest(
                installationId, setupOperationId, challengeId, LocalSid,
                O46PostgresRoutineExecutor.BootstrapPurpose, claimRawChallengeA = rawChallenge.ToArray(),
                accountId, "OWNER", "fixture-versioned-password-hash",
                "Initial Owner", "owner@example.invalid", claimFingerprint);
            var claimRequestB = claimRequestA with { RawChallenge = claimRawChallengeB = rawChallenge.ToArray() };

            // One call really commits in PostgreSQL, but its acknowledgement
            // is dropped at the client boundary. In parallel, a second executor
            // attempts the same claim; serialization permits one immutable owner.
            var lostAckTask = CommitAndLoseAcknowledgementAsync(
                () => executorA.ClaimAsync(claimRequestA));
            var concurrentClaimTask = executorB.ClaimAsync(claimRequestB);

            await Assert.ThrowsAsync<O46CommitOutcomeUnknownException>(async () =>
                await lostAckTask);
            var concurrentClaim = await concurrentClaimTask;
            Assert.Contains(concurrentClaim.Outcome, new[] { "CLAIMED_NOW", "COMMITTED_MATCH" });

            // Reconcile the uncertain first call by the exact same immutable
            // request. PostgreSQL must return COMMITTED_MATCH without a second
            // Account or Owner Binding.
            exactReplayChallenge = rawChallenge.ToArray();
            var exactReplay = await executorA.ClaimAsync(
                claimRequestA with { RawChallenge = exactReplayChallenge });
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
            if (claimRawChallengeA is not null) CryptographicOperations.ZeroMemory(claimRawChallengeA);
            if (claimRawChallengeB is not null) CryptographicOperations.ZeroMemory(claimRawChallengeB);
            if (exactReplayChallenge is not null) CryptographicOperations.ZeroMemory(exactReplayChallenge);
            CryptographicOperations.ZeroMemory(verifier);
            CryptographicOperations.ZeroMemory(issueFingerprint);
            CryptographicOperations.ZeroMemory(claimFingerprint);
        }
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Cold_recovery_revokes_uncommitted_challenge_and_recognizes_exact_committed_binding()
    {
        var connectionString = GetRequiredConnectionString();
        if (string.IsNullOrEmpty(connectionString)) return;

        var installationId = Guid.CreateVersion7();
        var setupOperationId = Guid.CreateVersion7();
        var accountId = Guid.CreateVersion7();
        var oldChallengeRequestId = Guid.CreateVersion7();
        var oldChallengeId = Guid.CreateVersion7();
        var newChallengeRequestId = Guid.CreateVersion7();
        var newChallengeId = Guid.CreateVersion7();
        var oldRawChallenge = RandomNumberGenerator.GetBytes(32);
        var newRawChallenge = RandomNumberGenerator.GetBytes(32);
        var oldVerifier = SHA256.HashData(oldRawChallenge);
        var newVerifier = SHA256.HashData(newRawChallenge);
        var claimFingerprint = Convert.FromHexString(O46RequestFingerprint.CreateClaim(
            installationId, setupOperationId, accountId, "COLD_OWNER",
            "Cold Recovery Owner", "cold-owner@example.invalid",
            "fixture-cold-recovery-password-hash",
            O46JournalPayload.CurrentPasswordHashVersion));
        var oldIssueFingerprint = Convert.FromHexString(O46RequestFingerprint.CreateIssue(
            installationId, setupOperationId, oldChallengeRequestId, oldChallengeId,
            LocalSid, O46PostgresRoutineExecutor.BootstrapPurpose, oldVerifier,
            O46JournalPayload.CurrentContractVersion));
        var newIssueFingerprint = Convert.FromHexString(O46RequestFingerprint.CreateIssue(
            installationId, setupOperationId, newChallengeRequestId, newChallengeId,
            LocalSid, O46PostgresRoutineExecutor.BootstrapPurpose, newVerifier,
            O46JournalPayload.CurrentContractVersion));

        try
        {
            await using var executor = O46PostgresRoutineExecutor.CreateDedicated(connectionString);
            var oldIssue = await executor.IssueAsync(new O46IssueChallengeRequest(
                installationId, setupOperationId, oldChallengeRequestId, oldChallengeId,
                LocalSid, O46PostgresRoutineExecutor.BootstrapPurpose,
                oldVerifier, oldIssueFingerprint));
            Assert.Equal("ISSUED", oldIssue.Outcome);

            var coldProbe = new O46ClaimOwnerRequest(
                installationId, setupOperationId, oldChallengeId, LocalSid,
                O46PostgresRoutineExecutor.BootstrapPurpose, null, accountId,
                "COLD_OWNER", "fixture-cold-recovery-password-hash",
                "Cold Recovery Owner", "cold-owner@example.invalid", claimFingerprint);

            var notCommitted = await executor.ClaimAsync(coldProbe);
            Assert.Equal("NOT_COMMITTED_REVOKED", notCommitted.Outcome);
            Assert.Equal(accountId, notCommitted.AccountId);
            Assert.Null(notCommitted.ReceiptId);

            var replacementIssue = await executor.IssueAsync(new O46IssueChallengeRequest(
                installationId, setupOperationId, newChallengeRequestId, newChallengeId,
                LocalSid, O46PostgresRoutineExecutor.BootstrapPurpose,
                newVerifier, newIssueFingerprint));
            Assert.Equal("ISSUED", replacementIssue.Outcome);

            var committed = await executor.ClaimAsync(new O46ClaimOwnerRequest(
                installationId, setupOperationId, newChallengeId, LocalSid,
                O46PostgresRoutineExecutor.BootstrapPurpose, newRawChallenge, accountId,
                "COLD_OWNER", "fixture-cold-recovery-password-hash",
                "Cold Recovery Owner", "cold-owner@example.invalid", claimFingerprint));
            Assert.Equal("CLAIMED_NOW", committed.Outcome);
            Assert.Equal(setupOperationId, committed.ReceiptId);

            var committedMatch = await executor.ClaimAsync(coldProbe with { ChallengeId = newChallengeId });
            Assert.Equal("COMMITTED_MATCH", committedMatch.Outcome);
            Assert.Equal(accountId, committedMatch.AccountId);
            Assert.Equal(setupOperationId, committedMatch.ReceiptId);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(oldRawChallenge);
            CryptographicOperations.ZeroMemory(newRawChallenge);
            CryptographicOperations.ZeroMemory(oldVerifier);
            CryptographicOperations.ZeroMemory(newVerifier);
            CryptographicOperations.ZeroMemory(claimFingerprint);
            CryptographicOperations.ZeroMemory(oldIssueFingerprint);
            CryptographicOperations.ZeroMemory(newIssueFingerprint);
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
        (request with { RawChallenge = null }).Validate();

        Assert.Throws<ArgumentException>(() => (request with { RawChallenge = new byte[31] }).Validate());
        Assert.Throws<ArgumentException>(() => (request with { PasswordHash = "" }).Validate());
        CryptographicOperations.ZeroMemory(challengeDigest);
        CryptographicOperations.ZeroMemory(fingerprint);
    }

    private static async Task<T> CommitAndLoseAcknowledgementAsync<T>(Func<Task<T>> commit)
    {
        _ = await commit();
        throw new O46CommitOutcomeUnknownException(
            "Integration-test fault injection: the database commit succeeded, but the client acknowledgement was discarded.");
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