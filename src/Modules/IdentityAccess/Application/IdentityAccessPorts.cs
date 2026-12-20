using MDGsm.IdentityAccess.Domain;
using MDGsm.IdentityAccess.Contracts;
namespace MDGsm.IdentityAccess.Application;
public interface IDatabaseClock { Task<DateTimeOffset> GetUtcNowAsync(CancellationToken ct); }
public interface IAccountStore { Task<Account?> FindByNormalizedUsernameAsync(string normalizedUsername,CancellationToken ct); Task<Account?> FindByIdAsync(AccountId id,CancellationToken ct); Task SaveAsync(Account account,CancellationToken ct); }
/// <summary>Executes one IdentityAccess unit of work and serializes login-capacity checks by locking the singleton policy row.</summary>
public interface IIdentityAccessUnitOfWork
{
    Task<T> ExecuteAsync<T>(Func<CancellationToken, Task<T>> operation, CancellationToken cancellationToken);
}
public interface IPrivacyDigest { byte[] ComputeSha256(string value); }
public interface IPasswordHasher { short CurrentVersion { get; } string DummyHash { get; } string Hash(string password); bool Verify(string hash,string password); }
public interface IAccessTokenFactory { string CreateOpaqueToken(); byte[] ComputeDigest(string token); }
public interface ISessionStore
{
    Task<bool> HasActiveSessionAsync(AccountId id, DateTimeOffset now, CancellationToken ct);
    Task<int> CountDistinctActiveAccountsAsync(DateTimeOffset now, CancellationToken ct);
    Task CreateAsync(AccountId id, byte[] tokenDigest, long credentialVersion, Guid clientInstanceId,
        DateTimeOffset createdAt, DateTimeOffset leaseExpiresAt, CancellationToken ct);
    Task RevokeAllForAccountAsync(AccountId id, DateTimeOffset now, string reason, CancellationToken ct);
    /// <summary>Renews only the transport lease; it must not refresh user activity.</summary>
    Task<bool> TryHeartbeatAsync(byte[] tokenDigest, long credentialVersion, DateTimeOffset now,
        DateTimeOffset newLeaseExpiry, CancellationToken ct);
    /// <summary>Records a user-initiated protected API request as session activity.</summary>
    Task<bool> TryRecordActivityAsync(byte[] tokenDigest, long credentialVersion, DateTimeOffset now,
        DateTimeOffset newLeaseExpiry, CancellationToken ct);
    Task<bool> RevokeByDigestAsync(byte[] tokenDigest, DateTimeOffset now, string reason, CancellationToken ct);
}
/// <summary>Identity returned only after the opaque token digest is matched to a live, non-revoked session and current enabled account version.</summary>
public sealed record ValidatedSessionIdentity(AccountId AccountId, long CredentialVersion, bool MustChangePassword = false, Guid SessionId = default);
public interface ISessionIdentityResolver
{
    Task<ValidatedSessionIdentity?> ResolveAsync(byte[] tokenDigest, DateTimeOffset now, CancellationToken ct);
}

/// <summary>
/// Host-supplied request principal accessor. The host implementation may return these
/// values only from claims created by IdentityAccess session middleware after PostgreSQL
/// token-digest resolution and lease renewal.
/// </summary>
public interface IValidatedRequestPrincipalAccessor
{
    Guid AccountId { get; }
    Guid SessionId { get; }
    long CredentialVersion { get; }
    DateTimeOffset AuthenticatedAtUtc { get; }
}

public interface ILoginAttemptStore { Task RecordAsync(string loginDigest,string sourceDigest,string outcome,DateTimeOffset at,CancellationToken ct); Task<bool> IsSourceRateLimitedAsync(string sourceDigest,DateTimeOffset now,CancellationToken ct); }
public interface IRolePermissionStore { Task<bool> HasPermissionAsync(AccountId id,string permissionKey,CancellationToken ct); Task<bool> HasRoleAsync(AccountId id,string roleKey,CancellationToken ct); }
public interface IAuditWriter { Task AppendAsync(string eventType,AccountId? actor,AccountId? subject,string outcome,string correlationId,CancellationToken ct); }
public interface ISystemPolicyStore { Task<SessionPolicy> GetSessionPolicyAsync(CancellationToken ct); }

/// <summary>
/// Authoritative lookup for the immutable InstallationId-to-Product-Owner binding.
/// This is intentionally separate from role membership: a bound Product Owner
/// must never be treated as an ordinary resettable SuperAdmin/employee account.
/// </summary>
public enum ProductOwnerBindingLookupStatus
{
    NotBound = 1,
    BoundOwner = 2,
    Unavailable = 3
}

public sealed record ProductOwnerBinding(
    Guid InstallationId,
    AccountId AccountId,
    Guid SetupOperationId,
    DateTimeOffset BoundAtUtc);

public enum ProductOwnerBindingReadStatus
{
    Found = 1,
    NotFound = 2,
    Unavailable = 3
}

public sealed record ProductOwnerBindingReadResult(
    ProductOwnerBindingReadStatus Status,
    ProductOwnerBinding? Binding);

/// <summary>
/// Read-only access to the immutable original InstallationId-to-AccountId
/// binding. This port cannot create, replace, transfer or delete owner authority.
/// </summary>
public interface IProductOwnerBindingReader
{
    Task<ProductOwnerBindingReadResult> FindByInstallationIdAsync(
        Guid installationId,
        CancellationToken cancellationToken);
}

public interface IProductOwnerBindingLookup
{
    Task<ProductOwnerBindingLookupStatus> GetStatusAsync(
        AccountId accountId,
        CancellationToken cancellationToken);
}

public interface IRecoveryCodeDigest
{
    /// <summary>True only when the separate recovery-code HMAC key is valid and available.</summary>
    bool IsAvailable { get; }

    /// <summary>Returns HMAC-SHA-256 of the raw one-time code using the recovery-only key.</summary>
    byte[] ComputeCodeDigest(ReadOnlySpan<byte> rawCode);
}

public sealed record OwnerSupportRecoveryIssueResult(
    Guid AccountId,
    Guid InstallationId,
    DateTimeOffset IssuedAtUtc,
    DateTimeOffset ExpiresAtUtc);

/// <summary>
/// Narrow persistence boundary for Product Owner offline recovery. Implementations
/// may invoke only the fixed PostgreSQL routines reserved by Migration 0034.
/// </summary>
public interface IOwnerOfflineRecoveryStore
{
    Task<bool> IsRecoveryKeyRegisteredAsync(
        Guid accountId, Guid sessionId, long credentialVersion, CancellationToken cancellationToken);
    Task<bool> EnrollRecoveryKeyAsync(
        Guid accountId, Guid sessionId, long credentialVersion, byte[] keyDigest, CancellationToken cancellationToken);
    Task<OwnerSupportRecoveryIssueResult?> IssueSupportRequestAsync(
        string normalizedLoginName, Guid requestId, byte[] nonceDigest, CancellationToken cancellationToken);
    Task<bool> CompleteWithOfflineKeyAsync(
        string normalizedLoginName, byte[] keyDigest, string passwordHash, short passwordHashVersion,
        string correlationId, CancellationToken cancellationToken);
    Task<bool> CompleteWithSupportAsync(
        string normalizedLoginName, VerifiedSupportRecoveryProof proof, string passwordHash,
        short passwordHashVersion, string correlationId, CancellationToken cancellationToken);
}

public interface IRecoveryStore
{
    /// <summary>
    /// Atomically issues an email-only challenge under account and source limits.
    /// Both digests must be 32 bytes. The code digest is already HMACed with the
    /// dedicated recovery key; the source digest is keyed by the privacy HMAC.
    /// Implementations store neither raw code nor source address.
    /// </summary>
    Task<bool> TryCreateChallengeAsync(
        AccountId accountId,
        byte[] challengeDigest,
        byte[] sourceDigest,
        string channel,
        DateTimeOffset expiresAt,
        DateTimeOffset now,
        CancellationToken cancellationToken);

    /// <summary>Revokes a delivery-failed challenge without counting a user proof attempt.</summary>
    Task<bool> RevokeChallengeAsync(AccountId accountId, byte[] challengeDigest, string channel,
        DateTimeOffset now, CancellationToken ct);

    /// <summary>
    /// Verifies and consumes the latest account-bound email challenge atomically.
    /// Failed proofs are counted per account, challenge and source; crossing the
    /// approved attempt threshold creates a 24-hour lock in append-only attempt evidence.
    /// </summary>
    Task<bool> TryConsumeChallengeAsync(
        AccountId accountId,
        byte[] challengeDigest,
        byte[] sourceDigest,
        string channel,
        DateTimeOffset now,
        CancellationToken cancellationToken);
}

/// <summary>Reads only the server-stored recovery destination; email is never a login identifier.</summary>
public interface IRecoveryContactStore
{
    Task<string?> FindEmailAddressAsync(AccountId accountId, CancellationToken cancellationToken);
}

/// <summary>
/// Central software-owned email sender. Implementations must never accept
/// customer SMTP settings or expose credentials to the caller.
/// </summary>
public interface IRecoveryEmailSender
{
    bool IsAvailable { get; }
    Task SendOwnerRecoveryCodeAsync(
        string recipientEmail,
        string oneTimeCode,
        DateTimeOffset expiresAtUtc,
        CancellationToken cancellationToken);
}


/// <summary>
/// Evaluates one exact permission in the same database statement that validates the
/// current session ID, account enabled state, credential version and lease. This is a
/// request-time authorization decision; mutating consumers still need commit-time
/// revalidation/linearization in their own accepted unit-of-work contract.
/// </summary>
public interface IRequestAuthorizationStore
{
    Task<bool> HasPermissionForLiveSessionAsync(
        AccountId accountId,
        Guid sessionId,
        long credentialVersion,
        string permissionKey,
        CancellationToken cancellationToken);

    /// <summary>
    /// Evaluates a server-resolved resource scope. Branch/Warehouse selectors are
    /// valid only after the resource-owning module has independently resolved the
    /// exact active resource and caller assignment in the same request context.
    /// Implementations that cannot evaluate scoped grants must deny.
    /// </summary>
    Task<bool> HasPermissionForLiveSessionInScopeAsync(
        AccountId accountId,
        Guid sessionId,
        long credentialVersion,
        string permissionKey,
        string scopeKind,
        Guid? scopeId,
        CancellationToken cancellationToken) => Task.FromResult(false);
}
