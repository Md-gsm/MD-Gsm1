using System.Net;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using MDGsm.IdentityAccess.Application;
using MDGsm.IdentityAccess.Domain;
using MDGsm.Infrastructure.IdentityAccess;
using Microsoft.Extensions.Configuration;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

[Trait("Category", "SmsDeferred")]
public sealed class IdentityAccessRecoveryHandlerTests
{
    private static readonly AccountId OwnerId =
        AccountId.From(Guid.Parse("018f0000-0000-7000-8000-000000000046"));

    [Fact]
    public async Task Request_sends_only_to_saved_owner_email_and_stores_only_dedicated_hmac_digest()
    {
        var fixture = new Fixture();
        var handler = fixture.CreateRequestHandler();

        await handler.HandleAsync("owner", fixture.SourceDigest, "recovery-request-1", CancellationToken.None);

        Assert.Equal("owner@example.invalid", fixture.Sender.Recipient);
        Assert.NotNull(fixture.Sender.Code);
        Assert.Equal(43, fixture.Sender.Code!.Length);
        Assert.Equal(1, fixture.RecoveryStore.CreateCalls);
        Assert.NotNull(fixture.RecoveryStore.StoredDigest);
        Assert.Equal(32, fixture.RecoveryStore.StoredDigest!.Length);

        var rawCode = DecodeBase64Url(fixture.Sender.Code);
        try
        {
            Assert.Equal(
                fixture.RecoveryCodeDigest.ComputeCodeDigest(rawCode),
                fixture.RecoveryStore.StoredDigest);
            Assert.NotEqual(SHA256.HashData(rawCode), fixture.RecoveryStore.StoredDigest);
            Assert.Equal(fixture.SourceDigest, fixture.RecoveryStore.StoredSourceDigest);
            Assert.Equal(OwnerId, fixture.RecoveryStore.StoredAccountId);
            Assert.Equal("email", fixture.RecoveryStore.StoredChannel);
            Assert.Equal(
                TimeSpan.FromMinutes(10),
                fixture.RecoveryStore.StoredExpiresAt - fixture.Clock.UtcNow);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(rawCode);
        }
    }

    [Theory]
    [InlineData(ProductOwnerBindingLookupStatus.NotBound)]
    [InlineData(ProductOwnerBindingLookupStatus.Unavailable)]
    public async Task Request_does_not_send_or_create_a_challenge_when_account_is_not_confirmed_as_bound_owner(
        ProductOwnerBindingLookupStatus bindingStatus)
    {
        var fixture = new Fixture();
        fixture.Binding.Status = bindingStatus;

        await fixture.CreateRequestHandler().HandleAsync(
            "owner", fixture.SourceDigest, "recovery-request-denied", CancellationToken.None);

        Assert.Equal(0, fixture.RecoveryStore.CreateCalls);
        Assert.Null(fixture.Sender.Code);
    }

    [Fact]
    public async Task Request_returns_without_lookup_when_central_email_sender_is_unavailable()
    {
        var fixture = new Fixture();
        fixture.Sender.IsAvailable = false;

        await fixture.CreateRequestHandler().HandleAsync(
            "owner", fixture.SourceDigest, "recovery-sender-unavailable", CancellationToken.None);

        Assert.Equal(0, fixture.Accounts.FindCalls);
        Assert.Equal(0, fixture.RecoveryStore.CreateCalls);
    }

    [Fact]
    public async Task Request_suppresses_delivery_failure_and_revokes_the_unsent_challenge()
    {
        var fixture = new Fixture();
        fixture.Sender.ThrowOnSend = true;

        await fixture.CreateRequestHandler().HandleAsync(
            "owner", fixture.SourceDigest, "recovery-delivery-failed", CancellationToken.None);

        Assert.Equal(1, fixture.RecoveryStore.CreateCalls);
        Assert.Equal(1, fixture.RecoveryStore.RevokeCalls);
        Assert.True(fixture.RecoveryStore.Revoked);
        Assert.False(fixture.RecoveryStore.Consumed);
    }

    [Fact]
    public async Task Rate_limited_recovery_request_never_sends_a_code()
    {
        var fixture = new Fixture();
        fixture.RecoveryStore.AllowCreate = false;

        await fixture.CreateRequestHandler().HandleAsync(
            "owner", fixture.SourceDigest, "recovery-rate-limited", CancellationToken.None);

        Assert.Equal(1, fixture.RecoveryStore.CreateCalls);
        Assert.Null(fixture.Sender.Code);
    }

    [Fact]
    public async Task Complete_consumes_code_once_changes_same_owner_password_and_revokes_all_sessions()
    {
        var fixture = new Fixture();
        await fixture.CreateRequestHandler().HandleAsync(
            "owner", fixture.SourceDigest, "recovery-request-2", CancellationToken.None);

        var code = fixture.Sender.Code!;
        var previousAccountId = fixture.Accounts.Account!.Id;
        var previousVersion = fixture.Accounts.Account.CredentialVersion;

        var handler = fixture.CreateCompleteHandler();
        var completed = await handler.HandleAsync(
            "owner", code, "New-Owner-Password-2026!", fixture.SourceDigest, "recovery-complete-1", CancellationToken.None);

        Assert.True(completed);
        Assert.Equal(previousAccountId, fixture.Accounts.Account.Id);
        Assert.Equal(previousVersion + 1, fixture.Accounts.Account.CredentialVersion);
        Assert.True(fixture.Hasher.Verify(
            fixture.Accounts.Account.PasswordHash, "New-Owner-Password-2026!"));
        Assert.Equal(1, fixture.Accounts.SaveCalls);
        Assert.Equal(1, fixture.Sessions.RevokeAllCalls);
        Assert.Equal("owner_email_recovery", fixture.Sessions.LastRevokeReason);
        Assert.Contains(fixture.Audit.Events, item =>
            item.EventType == "identity.password.recovered" &&
            item.Actor == previousAccountId &&
            item.Subject == previousAccountId &&
            item.Outcome == "success");
        Assert.True(fixture.RecoveryStore.Consumed);

        var replay = await handler.HandleAsync(
            "owner", code, "Another-Owner-Password-2026!", fixture.SourceDigest, "recovery-complete-replay", CancellationToken.None);

        Assert.False(replay);
        Assert.Equal(1, fixture.Accounts.SaveCalls);
        Assert.Equal(1, fixture.Sessions.RevokeAllCalls);
    }

    [Fact]
    public async Task Complete_fails_closed_when_owner_binding_is_unavailable_without_consuming_code()
    {
        var fixture = new Fixture();
        await fixture.CreateRequestHandler().HandleAsync(
            "owner", fixture.SourceDigest, "recovery-request-3", CancellationToken.None);
        fixture.Binding.Status = ProductOwnerBindingLookupStatus.Unavailable;

        var completed = await fixture.CreateCompleteHandler().HandleAsync(
            "owner", fixture.Sender.Code!, "New-Owner-Password-2026!", fixture.SourceDigest,
            "recovery-complete-unavailable", CancellationToken.None);

        Assert.False(completed);
        Assert.False(fixture.RecoveryStore.Consumed);
        Assert.Equal(0, fixture.Accounts.SaveCalls);
        Assert.Equal(0, fixture.Sessions.RevokeAllCalls);
    }

    [Fact]
    public async Task Complete_rejects_noncanonical_or_wrong_length_recovery_code()
    {
        var fixture = new Fixture();
        var handler = fixture.CreateCompleteHandler();

        Assert.False(await handler.HandleAsync(
            "owner", "not-a-code", "New-Owner-Password-2026!", fixture.SourceDigest, "bad-code", CancellationToken.None));
        Assert.False(await handler.HandleAsync(
            "owner", new string('A', 42) + "!", "New-Owner-Password-2026!", fixture.SourceDigest, "bad-code-2", CancellationToken.None));

        Assert.Equal(0, fixture.RecoveryStore.ConsumeCalls);
        Assert.Equal(0, fixture.Accounts.SaveCalls);
    }

    [Fact]
    public void Recovery_code_digest_requires_a_dedicated_independent_hmac_key()
    {
        using var missing = new HmacRecoveryCodeDigest(new ConfigurationBuilder().Build());
        Assert.False(missing.IsAvailable);
        Assert.Throws<InvalidOperationException>(() =>
            missing.ComputeCodeDigest(new byte[32]));

        var shortKey = Convert.ToBase64String(new byte[16]);
        using var shortKeyDigest = new HmacRecoveryCodeDigest(
            new ConfigurationBuilder().AddInMemoryCollection(
                new Dictionary<string, string?> { [HmacRecoveryCodeDigest.ConfigurationKey] = shortKey }).Build());
        Assert.False(shortKeyDigest.IsAvailable);

        var recoveryKey = Enumerable.Range(1, 32).Select(value => (byte)value).ToArray();
        var privacyKey = Enumerable.Range(65, 32).Select(value => (byte)value).ToArray();
        using var digest = new HmacRecoveryCodeDigest(
            new ConfigurationBuilder().AddInMemoryCollection(
                new Dictionary<string, string?>
                {
                    [HmacRecoveryCodeDigest.ConfigurationKey] = Convert.ToBase64String(recoveryKey),
                    [HmacPrivacyDigest.ConfigurationKey] = Convert.ToBase64String(privacyKey)
                }).Build());
        Assert.True(digest.IsAvailable);

        var rawCode = RandomNumberGenerator.GetBytes(32);
        var actual = digest.ComputeCodeDigest(rawCode);
        Assert.Equal(HMACSHA256.HashData(recoveryKey, rawCode), actual);
        Assert.NotEqual(SHA256.HashData(rawCode), actual);
        Assert.NotEqual(HMACSHA256.HashData(privacyKey, rawCode), actual);
        CryptographicOperations.ZeroMemory(rawCode);

        digest.Dispose();
        Assert.False(digest.IsAvailable);
        Assert.Throws<InvalidOperationException>(() => digest.ComputeCodeDigest(new byte[32]));
    }

    [Fact]
    public async Task Gmail_sender_uses_central_oauth_and_gmail_api_without_customer_smtp_settings()
    {
        var handler = new FakeHttpHandler();
        using var client = new HttpClient(handler);
        var configuration = new ConfigurationBuilder().AddInMemoryCollection(
            new Dictionary<string, string?>
            {
                ["IdentityAccess:RecoveryEmail:Google:OAuthClientId"] = "central-client-id",
                ["IdentityAccess:RecoveryEmail:Google:OAuthClientSecret"] = "central-client-secret",
                ["IdentityAccess:RecoveryEmail:Google:RefreshToken"] = "central-refresh-token",
                ["IdentityAccess:RecoveryEmail:Google:SenderAddress"] = "recovery@example.com"
            }).Build();

        var sender = new GoogleGmailRecoveryEmailSender(client, configuration);
        Assert.True(sender.IsAvailable);

        var rawCode = RandomNumberGenerator.GetBytes(32);
        var code = EncodeBase64Url(rawCode);
        CryptographicOperations.ZeroMemory(rawCode);

        await sender.SendOwnerRecoveryCodeAsync(
            "owner@example.invalid", code, DateTimeOffset.UtcNow.AddMinutes(10), CancellationToken.None);

        Assert.Equal(2, handler.Requests.Count);
        Assert.Equal("https://oauth2.googleapis.com/token", handler.Requests[0].RequestUri!.AbsoluteUri);
        Assert.Equal("https://gmail.googleapis.com/gmail/v1/users/me/messages/send",
            handler.Requests[1].RequestUri!.AbsoluteUri);
        Assert.Equal("Bearer", handler.Requests[1].AuthorizationScheme);
        Assert.Equal("central-access-token", handler.Requests[1].AuthorizationParameter);

        using var payload = JsonDocument.Parse(handler.Requests[1].Body!);
        var rawMime = DecodeBase64Url(payload.RootElement.GetProperty("raw").GetString()!);
        var mime = Encoding.UTF8.GetString(rawMime);
        CryptographicOperations.ZeroMemory(rawMime);

        var separator = mime.IndexOf("\r\n\r\n", StringComparison.Ordinal);
        Assert.True(separator > 0, "The raw Gmail message must contain a header/body separator.");
        var encodedBody = mime[(separator + 4)..].Trim();
        var bodyBytes = Convert.FromBase64String(encodedBody);
        var body = Encoding.UTF8.GetString(bodyBytes);
        CryptographicOperations.ZeroMemory(bodyBytes);

        Assert.Contains("From: recovery@example.com", mime);
        Assert.Contains("To: owner@example.invalid", mime);
        Assert.Contains(code, body);
        Assert.DoesNotContain("central-refresh-token", mime);
        Assert.DoesNotContain("central-client-secret", mime);
    }

    [Fact]
    public void Gmail_sender_is_unavailable_without_central_credentials()
    {
        using var client = new HttpClient(new FakeHttpHandler());
        var configuration = new ConfigurationBuilder().Build();
        var sender = new GoogleGmailRecoveryEmailSender(client, configuration);

        Assert.False(sender.IsAvailable);
    }

    private static byte[] DecodeBase64Url(string value)
    {
        var base64 = value.Replace('-', '+').Replace('_', '/');
        var padding = (4 - (base64.Length % 4)) % 4;
        if (base64.Length % 4 == 1)
            throw new FormatException("Invalid Base64Url length.");
        return Convert.FromBase64String(base64 + new string('=', padding));
    }

    private static string EncodeBase64Url(ReadOnlySpan<byte> bytes) =>
        Convert.ToBase64String(bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_');

    private sealed class Fixture
    {
        public FakeUnitOfWork UnitOfWork { get; } = new();
        public FakeAccounts Accounts { get; } = new();
        public FakeContacts Contacts { get; } = new();
        public FakeRecoveryStore RecoveryStore { get; } = new();
        public FakeRecoveryCodeDigest RecoveryCodeDigest { get; } = new();
        public byte[] SourceDigest { get; } = HMACSHA256.HashData(
            Enumerable.Range(1, 32).Select(value => (byte)value).ToArray(),
            Encoding.UTF8.GetBytes("test-source"));
        public FakeBinding Binding { get; } = new();
        public FakeSender Sender { get; } = new();
        public FakeHasher Hasher { get; } = new();
        public FakeSessions Sessions { get; } = new();
        public FakeAudit Audit { get; } = new();
        public FakeClock Clock { get; } = new();

        public RequestPasswordRecoveryHandler CreateRequestHandler() =>
            new(UnitOfWork, Accounts, Contacts, RecoveryStore, Binding, RecoveryCodeDigest, Sender, Audit, Clock);

        public CompletePasswordRecoveryHandler CreateCompleteHandler() =>
            new(UnitOfWork, Accounts, RecoveryStore, Binding, RecoveryCodeDigest, Hasher, Sessions, Audit, Clock);
    }

    private sealed class FakeUnitOfWork : IIdentityAccessUnitOfWork
    {
        public Task<T> ExecuteAsync<T>(Func<CancellationToken, Task<T>> operation, CancellationToken cancellationToken) =>
            operation(cancellationToken);
    }

    private sealed class FakeAccounts : IAccountStore
    {
        public Account? Account { get; set; } =
            MDGsm.IdentityAccess.Domain.Account.Rehydrate(
                OwnerId,
                Username.Parse("owner"),
                "old-hash",
                1,
                isEnabled: true,
                mustChangePassword: false,
                credentialVersion: 4,
                failedAttemptCount: 0,
                failureWindowStartedAt: null,
                lockedUntil: null);

        public int FindCalls { get; private set; }
        public int SaveCalls { get; private set; }

        public Task<Account?> FindByNormalizedUsernameAsync(string normalizedUsername, CancellationToken ct)
        {
            FindCalls++;
            return Task.FromResult(
                Account?.Username.NormalizedValue == normalizedUsername ? Account : null);
        }

        public Task<Account?> FindByIdAsync(AccountId id, CancellationToken ct) =>
            Task.FromResult(Account?.Id == id ? Account : null);

        public Task SaveAsync(Account account, CancellationToken ct)
        {
            SaveCalls++;
            Account = account;
            return Task.CompletedTask;
        }
    }

    private sealed class FakeContacts : IRecoveryContactStore
    {
        public string? Email { get; set; } = "owner@example.invalid";
        public Task<string?> FindEmailAddressAsync(AccountId accountId, CancellationToken cancellationToken) =>
            Task.FromResult(accountId == OwnerId ? Email : null);
    }

    private sealed class FakeRecoveryStore : IRecoveryStore
    {
        public bool AllowCreate { get; set; } = true;
        public int CreateCalls { get; private set; }
        public int ConsumeCalls { get; private set; }
        public int RevokeCalls { get; private set; }
        public bool Consumed { get; private set; }
        public bool Revoked { get; private set; }
        public byte[]? StoredDigest { get; private set; }
        public AccountId StoredAccountId { get; private set; }
        public string? StoredChannel { get; private set; }
        public DateTimeOffset StoredExpiresAt { get; private set; }
        public byte[]? StoredSourceDigest { get; private set; }

        public Task<bool> TryCreateChallengeAsync(
            AccountId accountId, byte[] challengeDigest, byte[] sourceDigest, string channel,
            DateTimeOffset expiresAt, DateTimeOffset now, CancellationToken cancellationToken)
        {
            CreateCalls++;
            Assert.Equal(32, challengeDigest.Length);
            Assert.Equal(32, sourceDigest.Length);
            if (!AllowCreate)
                return Task.FromResult(false);

            StoredAccountId = accountId;
            StoredChannel = channel;
            StoredExpiresAt = expiresAt;
            StoredDigest = challengeDigest.ToArray();
            StoredSourceDigest = sourceDigest.ToArray();
            return Task.FromResult(true);
        }

        public Task<bool> RevokeChallengeAsync(
            AccountId accountId, byte[] challengeDigest, string channel,
            DateTimeOffset now, CancellationToken ct)
        {
            RevokeCalls++;
            if (Consumed || Revoked || StoredDigest is null || accountId != StoredAccountId ||
                channel != StoredChannel ||
                !CryptographicOperations.FixedTimeEquals(challengeDigest, StoredDigest))
                return Task.FromResult(false);

            Revoked = true;
            return Task.FromResult(true);
        }

        public Task<bool> TryConsumeChallengeAsync(
            AccountId accountId, byte[] challengeDigest, byte[] sourceDigest, string channel,
            DateTimeOffset now, CancellationToken ct)
        {
            Assert.Equal(32, sourceDigest.Length);
            return ConsumeCoreAsync(accountId, challengeDigest, channel);
        }

        private Task<bool> ConsumeCoreAsync(AccountId accountId, byte[] challengeDigest, string channel)
        {
            ConsumeCalls++;
            if (Consumed || Revoked || StoredDigest is null || accountId != StoredAccountId ||
                channel != StoredChannel ||
                !CryptographicOperations.FixedTimeEquals(challengeDigest, StoredDigest))
                return Task.FromResult(false);

            Consumed = true;
            return Task.FromResult(true);
        }
    }

    private sealed class FakeBinding : IProductOwnerBindingLookup
    {
        public ProductOwnerBindingLookupStatus Status { get; set; } =
            ProductOwnerBindingLookupStatus.BoundOwner;

        public Task<ProductOwnerBindingLookupStatus> GetStatusAsync(
            AccountId accountId, CancellationToken cancellationToken) =>
            Task.FromResult(accountId == OwnerId ? Status : ProductOwnerBindingLookupStatus.NotBound);
    }

    private sealed class FakeRecoveryCodeDigest : IRecoveryCodeDigest
    {
        private readonly byte[] _key = Enumerable.Range(101, 32).Select(value => (byte)value).ToArray();
        public bool IsAvailable { get; set; } = true;
        public byte[] ComputeCodeDigest(ReadOnlySpan<byte> rawCode)
        {
            if (!IsAvailable) throw new InvalidOperationException("test recovery HMAC key unavailable");
            return HMACSHA256.HashData(_key, rawCode);
        }
    }

    private sealed class FakeSender : IRecoveryEmailSender
    {
        public bool IsAvailable { get; set; } = true;
        public bool ThrowOnSend { get; set; }
        public string? Recipient { get; private set; }
        public string? Code { get; private set; }

        public Task SendOwnerRecoveryCodeAsync(
            string recipientEmail, string oneTimeCode,
            DateTimeOffset expiresAtUtc, CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            Recipient = recipientEmail;
            Code = oneTimeCode;
            return ThrowOnSend
                ? Task.FromException(new InvalidOperationException("test-only mail failure"))
                : Task.CompletedTask;
        }
    }

    private sealed class FakeHasher : IPasswordHasher
    {
        public short CurrentVersion => 1;
        public string DummyHash => "dummy-hash";
        public string Hash(string password) => "new-hash:" + password;
        public bool Verify(string hash, string password) =>
            string.Equals(hash, "new-hash:" + password, StringComparison.Ordinal);
    }

    private sealed class FakeSessions : ISessionStore
    {
        public int RevokeAllCalls { get; private set; }
        public string? LastRevokeReason { get; private set; }
        public Task<bool> HasActiveSessionAsync(AccountId id, DateTimeOffset now, CancellationToken ct) => Task.FromResult(false);
        public Task<int> CountDistinctActiveAccountsAsync(DateTimeOffset now, CancellationToken ct) => Task.FromResult(0);
        public Task CreateAsync(AccountId id, byte[] tokenDigest, long credentialVersion, Guid clientInstanceId,
            DateTimeOffset createdAt, DateTimeOffset leaseExpiresAt, CancellationToken ct) => Task.CompletedTask;
        public Task RevokeAllForAccountAsync(AccountId id, DateTimeOffset now, string reason, CancellationToken ct)
        {
            RevokeAllCalls++;
            LastRevokeReason = reason;
            return Task.CompletedTask;
        }
        public Task<bool> TryHeartbeatAsync(byte[] tokenDigest, long credentialVersion, DateTimeOffset now,
            DateTimeOffset newLeaseExpiry, CancellationToken ct) => Task.FromResult(false);
        public Task<bool> TryRecordActivityAsync(byte[] tokenDigest, long credentialVersion, DateTimeOffset now,
            DateTimeOffset newLeaseExpiry, CancellationToken ct) => Task.FromResult(false);
        public Task<bool> RevokeByDigestAsync(byte[] tokenDigest, DateTimeOffset now, string reason, CancellationToken ct) =>
            Task.FromResult(false);
    }

    private sealed class FakeAudit : IAuditWriter
    {
        public List<(string EventType, AccountId? Actor, AccountId? Subject, string Outcome)> Events { get; } = [];
        public Task AppendAsync(string eventType, AccountId? actor, AccountId? subject,
            string outcome, string correlationId, CancellationToken ct)
        {
            Events.Add((eventType, actor, subject, outcome));
            return Task.CompletedTask;
        }
    }

    private sealed class FakeClock : IDatabaseClock
    {
        public DateTimeOffset UtcNow { get; } = new(2026, 12, 3, 10, 0, 0, TimeSpan.Zero);
        public Task<DateTimeOffset> GetUtcNowAsync(CancellationToken ct) => Task.FromResult(UtcNow);
    }

    private sealed class FakeHttpHandler : HttpMessageHandler
    {
        public List<(Uri? RequestUri, string? AuthorizationScheme, string? AuthorizationParameter, string? Body)> Requests { get; } = [];

        protected override async Task<HttpResponseMessage> SendAsync(
            HttpRequestMessage request, CancellationToken cancellationToken)
        {
            var body = request.Content is null
                ? null
                : await request.Content.ReadAsStringAsync(cancellationToken);
            Requests.Add((
                request.RequestUri,
                request.Headers.Authorization?.Scheme,
                request.Headers.Authorization?.Parameter,
                body));

            if (request.RequestUri?.AbsoluteUri == "https://oauth2.googleapis.com/token")
            {
                return new HttpResponseMessage(HttpStatusCode.OK)
                {
                    Content = new StringContent("{\"access_token\":\"central-access-token\",\"expires_in\":3600}",
                        Encoding.UTF8, "application/json")
                };
            }

            return new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StringContent("{\"id\":\"test-message\"}", Encoding.UTF8, "application/json")
            };
        }
    }

}
