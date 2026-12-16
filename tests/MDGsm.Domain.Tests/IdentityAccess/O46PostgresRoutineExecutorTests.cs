using System.Buffers.Binary;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using Npgsql;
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
    public async Task Issue_serializes_concurrent_setup_operations_for_the_same_installation()
    {
        var connectionString = GetRequiredConnectionString();
        if (string.IsNullOrEmpty(connectionString)) return;

        var installationId = Guid.NewGuid();
        var setupOperationA = Guid.NewGuid();
        var setupOperationB = Guid.NewGuid();
        var challengeRequestA = Guid.NewGuid();
        var challengeRequestB = Guid.NewGuid();
        var challengeIdA = Guid.NewGuid();
        var challengeIdB = Guid.NewGuid();
        var verifierA = RandomNumberGenerator.GetBytes(32);
        var verifierB = RandomNumberGenerator.GetBytes(32);
        var fingerprintA = Convert.FromHexString(O46RequestFingerprint.CreateIssue(
            installationId, setupOperationA, challengeRequestA, challengeIdA,
            LocalSid, O46PostgresRoutineExecutor.BootstrapPurpose,
            verifierA, O46JournalPayload.CurrentContractVersion));
        var fingerprintB = Convert.FromHexString(O46RequestFingerprint.CreateIssue(
            installationId, setupOperationB, challengeRequestB, challengeIdB,
            LocalSid, O46PostgresRoutineExecutor.BootstrapPurpose,
            verifierB, O46JournalPayload.CurrentContractVersion));

        try
        {
            await using var executorA = O46PostgresRoutineExecutor.CreateDedicatedForDisposableTests(connectionString);
            await using var executorB = O46PostgresRoutineExecutor.CreateDedicatedForDisposableTests(connectionString);

            var requestA = new O46IssueChallengeRequest(
                installationId, setupOperationA, challengeRequestA, challengeIdA,
                LocalSid, O46PostgresRoutineExecutor.BootstrapPurpose, verifierA, fingerprintA);
            var requestB = new O46IssueChallengeRequest(
                installationId, setupOperationB, challengeRequestB, challengeIdB,
                LocalSid, O46PostgresRoutineExecutor.BootstrapPurpose, verifierB, fingerprintB);

            async Task<(Guid? ChallengeId, Exception? Error)> AttemptIssueAsync(
                O46PostgresRoutineExecutor executor,
                O46IssueChallengeRequest request)
            {
                try
                {
                    var issued = await executor.IssueAsync(request);
                    return (issued.ChallengeId, null);
                }
                catch (Exception exception)
                {
                    return (null, exception);
                }
            }

            // Both requests target one installation but carry different
            // SetupOperationIds. The shared transaction lock must serialize
            // them so one Issue wins and the other fails closed.
            var attempts = await Task.WhenAll(
                AttemptIssueAsync(executorA, requestA),
                AttemptIssueAsync(executorB, requestB));

            Assert.Single(attempts, attempt => attempt.Error is null);
            Assert.Single(attempts, attempt => attempt.Error is not null);

            var winnerIndex = attempts[0].Error is null ? 0 : 1;
            var winner = attempts[winnerIndex];
            var loser = attempts[1 - winnerIndex];
            var winnerExecutor = winnerIndex == 0 ? executorA : executorB;
            var loserExecutor = winnerIndex == 0 ? executorB : executorA;
            var winnerRequest = winnerIndex == 0 ? requestA : requestB;
            var loserRequest = winnerIndex == 0 ? requestB : requestA;

            Assert.NotNull(winner.ChallengeId);
            Assert.NotNull(loser.Error);
            Assert.Contains(
                "O46_ACTIVE_CHALLENGE_SETUP_OPERATION_CONFLICT",
                loser.Error!.ToString());

            // Exact replay of the winner remains idempotent; retrying the
            // losing SetupOperationId remains blocked while that Challenge lives.
            var replay = await winnerExecutor.IssueAsync(winnerRequest);
            Assert.Equal(winner.ChallengeId, replay.ChallengeId);

            var repeatedConflict = await Assert.ThrowsAnyAsync<Exception>(
                () => loserExecutor.IssueAsync(loserRequest));
            Assert.Contains(
                "O46_ACTIVE_CHALLENGE_SETUP_OPERATION_CONFLICT",
                repeatedConflict.ToString());
        }
        finally
        {
            CryptographicOperations.ZeroMemory(verifierA);
            CryptographicOperations.ZeroMemory(verifierB);
            CryptographicOperations.ZeroMemory(fingerprintA);
            CryptographicOperations.ZeroMemory(fingerprintB);
        }
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Dedicated_executor_proves_cold_recovery_and_concurrent_exact_claim_replay()
    {
        var connectionString = GetRequiredConnectionString();
        if (string.IsNullOrEmpty(connectionString)) return;

        var installationId = Guid.Parse("00000000-0000-7000-8000-000000000001");
        var setupOperationId = Guid.Parse("00000000-0000-7000-8000-000000000002");
        var challengeRequestId = Guid.Parse("00000000-0000-7000-8000-000000000003");
        var challengeId = Guid.Parse("00000000-0000-7000-8000-000000000004");
        var accountId = Guid.Parse("00000000-0000-7000-8000-000000000005");
        var replacementChallengeRequestId = Guid.Parse("00000000-0000-7000-8000-000000000006");
        var replacementChallengeId = Guid.Parse("00000000-0000-7000-8000-000000000007");
        var rawChallenge = Enumerable.Repeat((byte)0xC3, 32).ToArray();
        var replacementRawChallenge = RandomNumberGenerator.GetBytes(32);
        var verifier = SHA256.HashData(rawChallenge);
        var replacementVerifier = SHA256.HashData(replacementRawChallenge);
        var issueFingerprint = Convert.FromHexString(O46RequestFingerprint.CreateIssue(
            installationId, setupOperationId, challengeRequestId, challengeId, LocalSid,
            O46PostgresRoutineExecutor.BootstrapPurpose, verifier, O46JournalPayload.CurrentContractVersion));
        var replacementIssueFingerprint = Convert.FromHexString(O46RequestFingerprint.CreateIssue(
            installationId, setupOperationId, replacementChallengeRequestId, replacementChallengeId, LocalSid,
            O46PostgresRoutineExecutor.BootstrapPurpose, replacementVerifier, O46JournalPayload.CurrentContractVersion));
        var claimFingerprint = Convert.FromHexString(O46RequestFingerprint.CreateClaim(
            installationId, setupOperationId, accountId, "OWNER", "Initial Owner",
            "owner@example.invalid", "fixture-versioned-password-hash",
            O46JournalPayload.CurrentPasswordHashVersion));
        byte[]? claimRawChallengeA = null;
        byte[]? claimRawChallengeB = null;
        byte[]? exactReplayChallenge = null;

        try
        {
            await using var executorA = O46PostgresRoutineExecutor.CreateDedicatedForDisposableTests(connectionString);
            await using var executorB = O46PostgresRoutineExecutor.CreateDedicatedForDisposableTests(connectionString);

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

            // First Issue has an unknown acknowledgement. Exact replay must
            // recover the same persisted Challenge before cold-recovery testing.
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

            var coldProbe = new O46ClaimOwnerRequest(
                installationId, setupOperationId, challengeId, LocalSid,
                O46PostgresRoutineExecutor.BootstrapPurpose, null, accountId,
                "OWNER", "fixture-versioned-password-hash",
                "Initial Owner", "owner@example.invalid", claimFingerprint);

            var notCommitted = await executorA.ClaimAsync(coldProbe);
            Assert.Equal("NOT_COMMITTED_REVOKED", notCommitted.Outcome);
            Assert.Equal(accountId, notCommitted.AccountId);
            Assert.Null(notCommitted.ReceiptId);

            var staleClaimChallenge = rawChallenge.ToArray();
            try
            {
                var staleClaim = new O46ClaimOwnerRequest(
                    installationId, setupOperationId, challengeId, LocalSid,
                    O46PostgresRoutineExecutor.BootstrapPurpose, staleClaimChallenge,
                    accountId, "OWNER", "fixture-versioned-password-hash",
                    "Initial Owner", "owner@example.invalid", claimFingerprint);
                await Assert.ThrowsAnyAsync<Exception>(() => executorA.ClaimAsync(staleClaim));
            }
            finally
            {
                CryptographicOperations.ZeroMemory(staleClaimChallenge);
            }

            // The same SetupOperationId and AccountId continue with a new,
            // one-time Challenge after the previous Challenge is revoked.
            var replacementIssue = await executorA.IssueAsync(new O46IssueChallengeRequest(
                installationId, setupOperationId, replacementChallengeRequestId,
                replacementChallengeId, LocalSid,
                O46PostgresRoutineExecutor.BootstrapPurpose,
                replacementVerifier, replacementIssueFingerprint));
            Assert.Equal("ISSUED", replacementIssue.Outcome);
            Assert.Equal(replacementChallengeId, replacementIssue.ChallengeId);

            var claimRequestA = new O46ClaimOwnerRequest(
                installationId, setupOperationId, replacementChallengeId, LocalSid,
                O46PostgresRoutineExecutor.BootstrapPurpose,
                claimRawChallengeA = replacementRawChallenge.ToArray(),
                accountId, "OWNER", "fixture-versioned-password-hash",
                "Initial Owner", "owner@example.invalid", claimFingerprint);
            var claimRequestB = claimRequestA with
            {
                RawChallenge = claimRawChallengeB = replacementRawChallenge.ToArray()
            };

            // Force a real transport loss after PostgreSQL has emitted
            // CommandComplete(COMMIT). The proxy drops that server response,
            // so the executor cannot know whether the atomic Claim committed.
            var directSettings = new NpgsqlConnectionStringBuilder(connectionString)
            {
                SslMode = SslMode.Disable
            };
            var upstreamPort = directSettings.Port;
            await using var commitAckProxy = new PostgresCommitAckDroppingProxy(upstreamPort);
            var proxiedSettings = new NpgsqlConnectionStringBuilder(directSettings.ConnectionString)
            {
                Port = commitAckProxy.Port
            };

            await using (var proxiedExecutor =
                O46PostgresRoutineExecutor.CreateDedicatedForDisposableTests(
                    proxiedSettings.ConnectionString,
                    expectedServerPort: upstreamPort))
            {
                await Assert.ThrowsAsync<O46CommitOutcomeUnknownException>(
                    () => proxiedExecutor.ClaimAsync(claimRequestA));
            }

            Assert.True(commitAckProxy.CommitAcknowledgementDropped,
                "The TCP proxy did not intercept the PostgreSQL CommandComplete(COMMIT) response.");

            // Exact concurrent replay through the normal direct connection must
            // reconcile the already-committed Account/Binding/Receipt unchanged.
            exactReplayChallenge = replacementRawChallenge.ToArray();
            var replayResults = await Task.WhenAll(
                executorA.ClaimAsync(claimRequestA with { RawChallenge = exactReplayChallenge }),
                executorB.ClaimAsync(claimRequestB));
            Assert.All(replayResults, result => Assert.Equal("COMMITTED_MATCH", result.Outcome));
            var exactReplay = replayResults[0];
            Assert.Equal(accountId, exactReplay.AccountId);
            Assert.Equal(setupOperationId, exactReplay.ReceiptId);
            Assert.Equal(Convert.ToHexString(claimFingerprint).ToLowerInvariant(), exactReplay.PayloadFingerprint);

            var committedMatch = await executorA.ClaimAsync(
                coldProbe with { ChallengeId = replacementChallengeId });
            Assert.Equal("COMMITTED_MATCH", committedMatch.Outcome);
            Assert.Equal(accountId, committedMatch.AccountId);
            Assert.Equal(setupOperationId, committedMatch.ReceiptId);
            Assert.Equal(Convert.ToHexString(claimFingerprint).ToLowerInvariant(), committedMatch.PayloadFingerprint);

            // A completed InstallationId is terminal: a second SetupOperationId
            // cannot obtain another Owner-bootstrap Challenge for this installation.
            var secondSetupOperationId = Guid.Parse("00000000-0000-7000-8000-000000000008");
            var secondChallengeRequestId = Guid.Parse("00000000-0000-7000-8000-000000000009");
            var secondChallengeId = Guid.Parse("00000000-0000-7000-8000-00000000000a");
            var secondVerifier = RandomNumberGenerator.GetBytes(32);
            var secondIssueFingerprint = Convert.FromHexString(O46RequestFingerprint.CreateIssue(
                installationId, secondSetupOperationId, secondChallengeRequestId, secondChallengeId,
                LocalSid, O46PostgresRoutineExecutor.BootstrapPurpose,
                secondVerifier, O46JournalPayload.CurrentContractVersion));
            try
            {
                var secondOwnerAttempt = await Assert.ThrowsAnyAsync<Exception>(() =>
                    executorA.IssueAsync(new O46IssueChallengeRequest(
                        installationId, secondSetupOperationId, secondChallengeRequestId,
                        secondChallengeId, LocalSid, O46PostgresRoutineExecutor.BootstrapPurpose,
                        secondVerifier, secondIssueFingerprint)));
                Assert.Contains("O46_INSTALLATION_ALREADY_BOUND", secondOwnerAttempt.ToString());
            }
            finally
            {
                CryptographicOperations.ZeroMemory(secondVerifier);
                CryptographicOperations.ZeroMemory(secondIssueFingerprint);
            }

            var alteredChallenge = replacementRawChallenge.ToArray();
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
            CryptographicOperations.ZeroMemory(replacementRawChallenge);
            CryptographicOperations.ZeroMemory(verifier);
            CryptographicOperations.ZeroMemory(replacementVerifier);
            CryptographicOperations.ZeroMemory(issueFingerprint);
            CryptographicOperations.ZeroMemory(replacementIssueFingerprint);
            CryptographicOperations.ZeroMemory(claimFingerprint);
            if (claimRawChallengeA is not null) CryptographicOperations.ZeroMemory(claimRawChallengeA);
            if (claimRawChallengeB is not null) CryptographicOperations.ZeroMemory(claimRawChallengeB);
            if (exactReplayChallenge is not null) CryptographicOperations.ZeroMemory(exactReplayChallenge);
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
            await using var executor = O46PostgresRoutineExecutor.CreateDedicatedForDisposableTests(connectionString);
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
    [Trait("Category", "Integration")]
    public async Task Production_executor_rejects_loopback_proxy_to_a_non_loopback_PostgreSql_server()
    {
        var connectionString = GetRequiredConnectionString();
        if (string.IsNullOrEmpty(connectionString)) return;

        // A genuine local PostgreSQL installation resolves to a loopback server
        // address. The hosted disposable PostgreSQL service resolves to its
        // container address even though the runner connects through 127.0.0.1.
        await using (var probe = new NpgsqlConnection(connectionString))
        {
            await probe.OpenAsync();
            await using var addressCommand = new NpgsqlCommand(
                "SELECT pg_catalog.host(pg_catalog.inet_server_addr())", probe);
            var serverAddress = IPAddress.Parse((string)(await addressCommand.ExecuteScalarAsync())!);
            if (IPAddress.IsLoopback(serverAddress)) return;
        }

        var installationId = Guid.NewGuid();
        var setupOperationId = Guid.NewGuid();
        var challengeRequestId = Guid.NewGuid();
        var challengeId = Guid.NewGuid();
        var verifier = RandomNumberGenerator.GetBytes(32);
        var fingerprint = Convert.FromHexString(O46RequestFingerprint.CreateIssue(
            installationId, setupOperationId, challengeRequestId, challengeId,
            LocalSid, O46PostgresRoutineExecutor.BootstrapPurpose,
            verifier, O46JournalPayload.CurrentContractVersion));

        try
        {
            await using var productionExecutor = O46PostgresRoutineExecutor.CreateDedicated(connectionString);
            var request = new O46IssueChallengeRequest(
                installationId, setupOperationId, challengeRequestId, challengeId,
                LocalSid, O46PostgresRoutineExecutor.BootstrapPurpose, verifier, fingerprint);

            var exception = await Assert.ThrowsAsync<UnauthorizedAccessException>(
                () => productionExecutor.IssueAsync(request));
            Assert.Contains("database_server_is_loopback_or_marked_disposable_for_tests", exception.Message);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(verifier);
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

    private sealed class PostgresCommitAckDroppingProxy : IAsyncDisposable
    {
        private readonly TcpListener _listener;
        private readonly CancellationTokenSource _stop = new();
        private readonly Task _runTask;
        private int _commitAcknowledgementDropped;

        public PostgresCommitAckDroppingProxy(int upstreamPort)
        {
            if (upstreamPort is < 1 or > 65535)
                throw new ArgumentOutOfRangeException(nameof(upstreamPort));

            _listener = new TcpListener(IPAddress.Loopback, 0);
            _listener.Start();
            Port = ((IPEndPoint)_listener.LocalEndpoint).Port;
            _runTask = RunAsync(upstreamPort, _stop.Token);
        }

        public int Port { get; }

        public bool CommitAcknowledgementDropped =>
            Volatile.Read(ref _commitAcknowledgementDropped) != 0;

        private async Task RunAsync(int upstreamPort, CancellationToken cancellationToken)
        {
            try
            {
                using var client = await _listener.AcceptTcpClientAsync(cancellationToken);
                using var upstream = new TcpClient();
                await upstream.ConnectAsync(IPAddress.Loopback, upstreamPort, cancellationToken);

                var clientStream = client.GetStream();
                var upstreamStream = upstream.GetStream();
                var clientToServer = clientStream.CopyToAsync(upstreamStream, cancellationToken);

                try
                {
                    await ForwardBackendMessagesUntilCommitAsync(
                        upstreamStream, clientStream, cancellationToken);
                }
                finally
                {
                    client.Close();
                    upstream.Close();
                }

                try { await clientToServer; }
                catch (Exception) when (cancellationToken.IsCancellationRequested || CommitAcknowledgementDropped) { }
                catch (IOException) when (CommitAcknowledgementDropped) { }
            }
            catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested) { }
            finally
            {
                _listener.Stop();
            }
        }

        private async Task ForwardBackendMessagesUntilCommitAsync(
            NetworkStream backend,
            NetworkStream frontend,
            CancellationToken cancellationToken)
        {
            var header = new byte[5];
            while (true)
            {
                await backend.ReadExactlyAsync(header.AsMemory(), cancellationToken);
                var length = BinaryPrimitives.ReadInt32BigEndian(header.AsSpan(1, sizeof(int)));
                if (length is < sizeof(int) or > 16 * 1024 * 1024)
                    throw new InvalidDataException("PostgreSQL backend sent an invalid protocol message length.");

                var payload = new byte[length - sizeof(int)];
                if (payload.Length > 0)
                    await backend.ReadExactlyAsync(payload.AsMemory(), cancellationToken);

                if (header[0] == (byte)'C' &&
                    payload.Length > 0 &&
                    payload[^1] == 0 &&
                    string.Equals(
                        Encoding.ASCII.GetString(payload, 0, payload.Length - 1),
                        "COMMIT",
                        StringComparison.Ordinal))
                {
                    // PostgreSQL emits CommandComplete(COMMIT) only after the
                    // transaction has committed. Drop this response and close
                    // the TCP stream so Npgsql must report an unknown outcome.
                    Interlocked.Exchange(ref _commitAcknowledgementDropped, 1);
                    return;
                }

                await frontend.WriteAsync(header.AsMemory(), cancellationToken);
                if (payload.Length > 0)
                    await frontend.WriteAsync(payload.AsMemory(), cancellationToken);
            }
        }

        public async ValueTask DisposeAsync()
        {
            _listener.Stop();
            _stop.Cancel();
            try { await _runTask; }
            finally { _stop.Dispose(); }
        }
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