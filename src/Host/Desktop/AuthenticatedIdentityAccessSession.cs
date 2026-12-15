using System.IO;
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
        ExpiresAtUtc = expiresAtUtc;
        AccountId = accountId;
        SessionId = sessionId;
        IsProductOwner = ownerAuthority.IsBoundOwner;
    }

    internal DesktopApiConnection Connection { get; }

    internal string AccessToken =>
        Volatile.Read(ref _accessToken) ?? throw new ObjectDisposedException(nameof(AuthenticatedIdentityAccessSession));

    internal string Username { get; }

    internal DateTimeOffset ExpiresAtUtc { get; }

    internal Guid AccountId { get; }

    internal Guid SessionId { get; }

    internal bool IsProductOwner { get; }

    internal bool IsUsable =>
        Volatile.Read(ref _closed) == 0 &&
        !string.IsNullOrWhiteSpace(Volatile.Read(ref _accessToken)) &&
        ExpiresAtUtc > DateTimeOffset.UtcNow;

    internal async Task CloseAsync()
    {
        if (Interlocked.Exchange(ref _closed, 1) != 0)
            return;

        var token = Interlocked.Exchange(ref _accessToken, null);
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
        }
    }
}
