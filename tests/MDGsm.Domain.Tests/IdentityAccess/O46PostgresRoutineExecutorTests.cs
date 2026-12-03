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
    public async Task Dedicated_executor_calls_only_the_two_fixed_routines_and_resets_role_between_transactions()
    {
        var connectionString = Environment.GetEnvironmentVariable(ConnectionStringVariable);
        if (string.IsNullOrWhiteSpace(connectionString))
        {
            if (string.Equals(
                    Environment.GetEnvironmentVariable(RequireConnectionVariable),
                    "true",
                    StringComparison.OrdinalIgnoreCase))
            {
                throw new InvalidOperationException(
                    $"{ConnectionStringVariable} is required when {RequireConnectionVariable}=true.");
            }

            return; // Local runs do not silently connect to a developer or production database.
        }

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
            await using var executor = O46PostgresRoutineExecutor.CreateDedicated(connectionString);

            var issue = await executor.IssueAsync(new O46IssueChallengeRequest(
                installationId,
                setupOperationId,
                challengeRequestId,
                challengeId,
                LocalSid,
                O46PostgresRoutineExecutor.BootstrapPurpose,
                verifier,
                issueFingerprint));

            Assert.Equal("mdgsm_api_runtime|mdgsm_identity_bootstrap_fn_owner", issue.Outcome);
            Assert.Equal(challengeId, issue.ChallengeId);
            Assert.Equal(DateTimeKind.Utc, issue.ExpiresAtUtc.Kind);

            // Claim receives the exact raw challenge; only Issue receives its verifier.
            // A second transaction on the isolated pool proves SET LOCAL ROLE reset.
            var claim = await executor.ClaimAsync(new O46ClaimOwnerRequest(
                installationId,
                setupOperationId,
                challengeId,
                LocalSid,
                O46PostgresRoutineExecutor.BootstrapPurpose,
                rawChallenge,
                accountId,
                "OWNER",
                "fixture-versioned-password-hash",
                "Initial Owner",
                "owner@example.invalid",
                claimFingerprint));

            Assert.Equal("mdgsm_api_runtime|mdgsm_identity_bootstrap_fn_owner", claim.Outcome);
            Assert.Equal(accountId, claim.AccountId);
            Assert.Equal(setupOperationId, claim.ReceiptId);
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
    }

    [Fact]
    public void Claim_payload_requires_ephemeral_32_byte_raw_challenge_and_final_credential_hash()
    {
        var installationId = Guid.NewGuid();
        var setupOperationId = Guid.NewGuid();
        var challengeId = Guid.NewGuid();
        var accountId = Guid.NewGuid();
        var rawChallenge = new byte[32];
        var username = "OWNER";
        var passwordHash = "versioned-hash";
        var displayName = "Owner";
        var email = "owner@example.invalid";
        var fingerprint = Convert.FromHexString(O46RequestFingerprint.CreateClaim(
            installationId, setupOperationId, accountId, username, displayName, email,
            passwordHash, O46JournalPayload.CurrentPasswordHashVersion));
        var request = new O46ClaimOwnerRequest(
            installationId, setupOperationId, challengeId, LocalSid,
            O46PostgresRoutineExecutor.BootstrapPurpose, rawChallenge, accountId,
            username, passwordHash, displayName, email, fingerprint);

        request.Validate();

        Assert.Throws<ArgumentException>(() => (request with { RawChallenge = new byte[31] }).Validate());
        Assert.Throws<ArgumentException>(() => (request with { PasswordHash = "" }).Validate());
    }
}
