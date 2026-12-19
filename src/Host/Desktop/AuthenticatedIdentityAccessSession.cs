using System.Collections.Frozen;\nusing System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.Http;
using MDGsm.Client;
using MDGsm.IdentityAccess.Contracts;\nusing MDGsm.IdentityAccess.Domain;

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
        ProductOwnerAuthorityDecision ownerAuthority,
        IdentityAccessPermissionContext permissionContext)
    {
        ArgumentNullException.ThrowIfNull(connection);
        ArgumentException.ThrowIfNullOrWhiteSpace(accessToken);
        ArgumentException.ThrowIfNullOrWhiteSpace(username);
        ArgumentNullException.ThrowIfNull(ownerAuthority);
        ArgumentNullException.ThrowIfNull(permissionContext);

        if (expiresAtUtc <= DateTimeOffset.UtcNow)
            throw new InvalidDataException("IdentityAccess returned an expired session.");
        if (ownerAuthority.PrincipalAccountId is not { } accountId || accountId == Guid.Empty ||
            ownerAuthority.PrincipalSessionId is not { } sessionId || sessionId == Guid.Empty ||
            ownerAuthority.Status is not (ProductOwnerAuthorityStatus.BoundOwner or ProductOwnerAuthorityStatus.NotOwner))
            throw new InvalidDataException("IdentityAccess did not return a valid access context for this session.");
        if (ownerAuthority.IsBoundOwner && ownerAuthority.BindingVersion is not > 0)
            throw new InvalidDataException("IdentityAccess returned an invalid Owner binding.");
        if (permissionContext.AccountId != accountId
            || permissionContext.SessionId != sessionId
            || permissionContext.ContractVersion != ModuleContractVersion.Current
            || permissionContext.IsProductOwner != ownerAuthority.IsBoundOwner
            || permissionContext.PermissionKeys is null
            || permissionContext.PermissionKeys.Any(string.IsNullOrWhiteSpace)
            || permissionContext.PermissionKeys.Contains(PermissionCatalog.BootstrapInitialOwnerResourceAssignments))
            throw new InvalidDataException("IdentityAccess permission context does not match the authenticated session.");

        Connection = connection;
        _accessToken = accessToken;
        Username = username;
        _leaseExpiresAtUtcTicks = expiresAtUtc.UtcDateTime.Ticks;
        AccountId = accountId;
        SessionId = sessionId;
        IsProductOwner = ownerAuthority.IsBoundOwner;
        PermissionKeys = permissionContext.PermissionKeys.ToFrozenSet(StringComparer.Ordinal);
    }

    internal DesktopApiConnection Connection { get; }

    internal string AccessToken =>
        Volatile.Read(ref _accessToken) ?? throw new ObjectDisposedException(nameof(AuthenticatedIdentityAccessSession));

    internal string Username { get; }

    internal DateTimeOffset LeaseExpiresAtUtc => new(Interlocked.Read(ref _leaseExpiresAtUtcTicks), TimeSpan.Zero);

    internal Guid AccountId { get; }

    internal Guid SessionId { get; }

    internal bool IsProductOwner { get; }

    internal IReadOnlySet<string> PermissionKeys { get; }

    internal bool HasPermission(string permissionKey) =>
        IsUsable && PermissionKeys.Contains(permissionKey);

    /// <summary>
    /// True only when the server subsequently rejects a heartbeat for this exact
    /// token with 401 after the logout request. Logout's privacy-preserving 204
    /// response alone is deliberately not treated as proof of revocation.
    /// </summary>
    internal bool ServerRevocationConfirmed { get; private set; }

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

        // Remove the token from the UI/session object immediately. Keep the local
        // variable only for this bounded, idempotent server-revocation handshake.
        var token = Interlocked.Exchange(ref _accessToken, null);
        await _heartbeatGate.WaitAsync();
        try
        {
            if (!string.IsNullOrWhiteSpace(token))
                ServerRevocationConfirmed = await LogoutAndConfirmRevocationAsync(token);
        }
        finally
        {
            // Local credentials are discarded regardless of transport outcome.
            // When the server is unreachable, PostgreSQL's lease expiry remains
            // the fallback; callers can distinguish this from confirmed revocation.
            Connection.Dispose();
            _heartbeatGate.Release();
        }
    }

    private async Task<bool> LogoutAndConfirmRevocationAsync(string token)
    {
        var lastFailureType = "not_attempted";
        for (var attempt = 0; attempt < 2; attempt++)
        {
            try
            {
                await Connection.IdentityAccessClient.LogoutAsync(token);
            }
            catch (Exception exception) when (
                exception is ApiClientException or HttpRequestException
                    or TaskCanceledException or InvalidDataException)
            {
                // A failed Logout response does not prove that the server left the
                // session active; the authoritative heartbeat check below decides.
                lastFailureType = exception.GetType().Name;
            }

            try
            {
                // Logout deliberately returns the same 204 for unknown and already
                // revoked tokens. A heartbeat using this exact token is the proof:
                // 401 means PostgreSQL no longer accepts the session.
                _ = await Connection.IdentityAccessClient.HeartbeatAsync(token);
                lastFailureType = "session_still_live_after_logout";
            }
            catch (ApiClientException exception) when (
                exception.StatusCode == HttpStatusCode.Unauthorized)
            {
                return true;
            }
            catch (Exception exception) when (
                exception is ApiClientException or HttpRequestException
                    or TaskCanceledException or InvalidDataException)
            {
                lastFailureType = exception.GetType().Name;
            }

            if (attempt == 0)
                await Task.Delay(TimeSpan.FromMilliseconds(200));
        }

        // Do not write the token, request body, account identifier or server response.
        Trace.TraceWarning(
            "IdentityAccess session revocation could not be confirmed during Desktop shutdown. FailureType={0}.",
            lastFailureType);
        return false;
    }
}
