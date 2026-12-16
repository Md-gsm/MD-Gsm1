using System.IO;
using System.Net;
using System.Net.Http;
using MDGsm.Client;
using MDGsm.IdentityAccess.Contracts;

namespace MDGsm.Desktop;

/// <summary>
/// In-memory proof of the exact server-authenticated account and session.
/// Its constructor is internal; it can only be issued by the global Login flow.
/// </summary>
internal sealed class AuthenticatedIdentityAccessSession
{
    private string? _accessToken;
    private readonly SemaphoreSlim _heartbeatGate = new(1, 1);
    private long _leaseExpiresAtUtcTicks;
    private int _closed;

    internal AuthenticatedIdentityAccessSession(
        DesktopApiConnection connection,
        string accessToken,
        string username,
        DateTimeOffset expiresAtUtc,
        ProductOwnerAuthorityDecision ownerAuthority)
    {
        ArgumentNullException.ThrowIfNull(connection);
        ArgumentException.ThrowIfNullOrWhiteSpace(accessToken);
        ArgumentException.ThrowIfNullOrWhiteSpace(username);
        ArgumentNullException.ThrowIfNull(ownerAuthority);

        if (expiresAtUtc <= DateTimeOffset.UtcNow)
            throw new InvalidDataException("IdentityAccess returned an expired session.");
        if (ownerAuthority.PrincipalAccountId is not { } accountId || accountId == Guid.Empty ||
            ownerAuthority.PrincipalSessionId is not { } sessionId || sessionId == Guid.Empty ||
            ownerAuthority.Status is not (ProductOwnerAuthorityStatus.BoundOwner or ProductOwnerAuthorityStatus.NotOwner))
            throw new InvalidDataException("IdentityAccess did not return a valid access context for this session.");
        if (ownerAuthority.IsBoundOwner && ownerAuthority.BindingVersion is not > 0)
            throw new InvalidDataException("IdentityAccess returned an invalid Owner binding.");

        Connection = connection;
        _accessToken = accessToken;
        Username = username;
        _leaseExpiresAtUtcTicks = expiresAtUtc.UtcDateTime.Ticks;
        AccountId = accountId;
        SessionId = sessionId;
        IsProductOwner = ownerAuthority.IsBoundOwner;
    }

    internal DesktopApiConnection Connection { get; }

    internal string AccessToken =>
        Volatile.Read(ref _accessToken) ?? throw new ObjectDisposedException(nameof(AuthenticatedIdentityAccessSession));

    internal string Username { get; }

    internal DateTimeOffset LeaseExpiresAtUtc => new(Interlocked.Read(ref _leaseExpiresAtUtcTicks), TimeSpan.Zero);

    internal Guid AccountId { get; }

    internal Guid SessionId { get; }

    internal bool IsProductOwner { get; }

    internal bool IsUsable =>
        Volatile.Read(ref _closed) == 0 &&
        !string.IsNullOrWhiteSpace(Volatile.Read(ref _accessToken)) &&
        LeaseExpiresAtUtc > DateTimeOffset.UtcNow;

    internal async Task<bool> RefreshLeaseAsync()
    {
        if (!IsUsable || !await _heartbeatGate.WaitAsync(0))
            return IsUsable;

        try
        {
            if (!IsUsable)
                return false;

            var token = AccessToken;
            try
            {
                var renewedLeaseExpiry = await Connection.IdentityAccessClient.HeartbeatAsync(token);
                if (Volatile.Read(ref _closed) != 0 || renewedLeaseExpiry <= DateTimeOffset.UtcNow)
                    return false;

                Interlocked.Exchange(ref _leaseExpiresAtUtcTicks, renewedLeaseExpiry.UtcDateTime.Ticks);
                return IsUsable;
            }
            catch (ApiClientException exception) when (
                exception.StatusCode is HttpStatusCode.Unauthorized or HttpStatusCode.Forbidden)
            {
                // The server is authoritative for inactivity, absolute lifetime and revocation.
                Interlocked.Exchange(ref _leaseExpiresAtUtcTicks, DateTimeOffset.MinValue.UtcDateTime.Ticks);
                return false;
            }
            catch (Exception exception) when (
                exception is ApiClientException or HttpRequestException or TaskCanceledException or InvalidDataException)
            {
                // A transient transport/availability failure does not fabricate a new lease.
                // The last server-issued lease remains the local fail-closed deadline.
                return false;
            }
        }
        finally
        {
            _heartbeatGate.Release();
        }
    }

    internal async Task CloseAsync()
    {
        if (Interlocked.Exchange(ref _closed, 1) != 0)
            return;

        var token = Interlocked.Exchange(ref _accessToken, null);
        await _heartbeatGate.WaitAsync();
        try
        {
            if (!string.IsNullOrWhiteSpace(token))
                await Connection.IdentityAccessClient.LogoutAsync(token);
        }
        catch (Exception)
        {
            // Local credentials are always discarded; the server's lease expiry is the fallback
            // when a revoke request cannot be confirmed during app shutdown.
        }
        finally
        {
            Connection.Dispose();
            _heartbeatGate.Release();
        }
    }
}
