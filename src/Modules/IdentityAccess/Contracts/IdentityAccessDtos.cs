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


/// <summary>Owner-only account administration request/response contracts.</summary>
public sealed record OwnerCreateAccountRequest(
    string Username,
    string TemporaryPassword,
    string DisplayName,
    string RoleKey,
    string Reason);

public sealed record OwnerAssignAccountRoleRequest(Guid AccountId, string RoleKey, string Reason);

public sealed record OwnerSetAccountPermissionGrantRequest(
    Guid AccountId,
    string PermissionKey,
    string Effect,
    string ScopeKind,
    Guid? ScopeId,
    string Reason);

public sealed record OwnerRevokeAccountPermissionGrantRequest(Guid AccountId, Guid GrantId, string Reason);
public sealed record OwnerRevokeAccountSessionsRequest(Guid AccountId, string Reason);

public sealed record OwnerManagedAccount(
    Guid AccountId,
    string LoginName,
    string DisplayName,
    bool IsEnabled,
    string RoleKeys,
    DateTimeOffset CreatedAtUtc);

public sealed record OwnerAssignableRole(string RoleKey, string DisplayName);

public sealed record OwnerManageablePermission(string PermissionKey, string DisplayName, string RiskLevel);

public sealed record OwnerAccountPermissionGrant(
    Guid AccountPermissionGrantId,
    string PermissionKey,
    string Effect,
    string ScopeKind,
    Guid? ScopeId,
    string GrantReason,
    DateTimeOffset GrantedAtUtc);

public sealed record OwnerAccountMutationResponse(Guid AccountId);
public sealed record OwnerPermissionGrantMutationResponse(Guid GrantId);
public sealed record OwnerSessionRevocationResponse(int RevokedSessionCount);

public sealed record IdentityAccessPermissionContext(
    Guid AccountId,
    Guid SessionId,
    long CredentialVersion,
    bool IsProductOwner,
    string ContractVersion,
    IReadOnlyList<string> PermissionKeys);

public sealed record OwnerSetAccountEnabledRequest(Guid AccountId, bool IsEnabled, string Reason);
public sealed record OwnerResetAccountPasswordRequest(Guid AccountId, string TemporaryPassword, string Reason);
