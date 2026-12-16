namespace MDGsm.IdentityAccess.Contracts;
public sealed record LoginRequest(string Username,string Password,Guid ClientInstanceId);
public sealed record LoginResponse(string AccessToken,DateTimeOffset ExpiresAtUtc,bool MustChangePassword);
public sealed record ChangePasswordRequest(string CurrentPassword,string NewPassword);
public sealed record AdminResetPasswordRequest(Guid AccountId,string TemporaryPassword);
public sealed record SetAccountEnabledRequest(Guid AccountId,bool IsEnabled);
public sealed record SessionSummary(Guid SessionId,DateTimeOffset CreatedAtUtc,DateTimeOffset LastSeenAtUtc,DateTimeOffset LeaseExpiresAtUtc);

/// <summary>HTTP response metadata names shared by IdentityAccess API and clients.</summary>
public static class IdentityAccessHttpHeaders
{
    /// <summary>Database-clock expiry of the transport lease after a successful heartbeat.</summary>
    public const string SessionLeaseExpiresAtUtc = "X-MDGsm-Session-Lease-Expires-At";
}
