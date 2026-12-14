using System.Data;
using MDGsm.IdentityAccess.Contracts;
using MDGsm.IdentityAccess.Domain;
using Npgsql;

namespace MDGsm.Infrastructure.IdentityAccess;

/// <summary>
/// Result of source-backed IdentityAccess RecordAccess. Allowed means the current
/// validated principal held the exact required Permission and the exact source row
/// was resolved in the same caller-owned PostgreSQL transaction. It is not a grant
/// to mutate the resource and does not promote an R1 entry to Runtime.
/// </summary>
public enum IdentityAccessRecordAccessStatus
{
    Allowed = 1,
    Denied = 2,
    Unavailable = 3
}

public sealed record IdentityAccessRecordAccessDecision<T>(
    IdentityAccessRecordAccessStatus Status,
    string PermissionKey,
    T? Resource,
    string ReasonCode) where T : class
{
    public bool IsAllowed => Status == IdentityAccessRecordAccessStatus.Allowed && Resource is not null;
}

/// <summary>
/// Read-only RecordAccess facade for IdentityAccess source facts. The actor is always
/// derived from the validated server-side session. Callers may supply only target
/// selectors and the declared Self/Business scope; they cannot supply an actor ID,
/// role, owner flag, Permission result or a transaction owned by another request.
/// </summary>
public interface IIdentityAccessRecordAccess
{
    Task<IdentityAccessRecordAccessDecision<IdentityAccountResource>> ResolveAccountAsync(
        Guid targetAccountId, IdentityAccessResourceScope scope,
        NpgsqlConnection connection, NpgsqlTransaction transaction, CancellationToken cancellationToken = default);

    Task<IdentityAccessRecordAccessDecision<IdentitySessionResource>> ResolveSessionAsync(
        Guid targetAccountId, Guid sessionId, IdentityAccessResourceScope scope,
        NpgsqlConnection connection, NpgsqlTransaction transaction, CancellationToken cancellationToken = default);

    Task<IdentityAccessRecordAccessDecision<IdentityRecoveryChallengeResource>> ResolveRecoveryChallengeAsync(
        Guid targetAccountId, Guid challengeId, IdentityAccessResourceScope scope,
        NpgsqlConnection connection, NpgsqlTransaction transaction, CancellationToken cancellationToken = default);

    Task<IdentityAccessRecordAccessDecision<IdentityRecoveryCodeResource>> ResolveRecoveryCodeAsync(
        Guid targetAccountId, Guid recoveryCodeId, IdentityAccessResourceScope scope,
        NpgsqlConnection connection, NpgsqlTransaction transaction, CancellationToken cancellationToken = default);

    Task<IdentityAccessRecordAccessDecision<IdentityRoleAssignmentResource>> ResolveRoleAssignmentAsync(
        Guid targetAccountId, Guid roleId, IdentityAccessResourceScope scope,
        NpgsqlConnection connection, NpgsqlTransaction transaction, CancellationToken cancellationToken = default);

    Task<IdentityAccessRecordAccessDecision<IdentityPermissionPolicyResource>> ResolvePermissionPolicyAsync(
        Guid roleId, string permissionKey, IdentityAccessResourceScope scope,
        NpgsqlConnection connection, NpgsqlTransaction transaction, CancellationToken cancellationToken = default);

    Task<IdentityAccessRecordAccessDecision<IdentitySessionPolicyResource>> ResolveSessionPolicyAsync(
        IdentityAccessResourceScope scope,
        NpgsqlConnection connection, NpgsqlTransaction transaction, CancellationToken cancellationToken = default);
}

/// <summary>
/// Combines the public IdentityAccess Permission contract with exact source facts.
/// The Permission statement and subsequent FOR SHARE resource lookup share the same
/// caller transaction, so neither the permission basis nor selected resource can be
/// changed before the caller completes that transaction.
/// </summary>
public sealed class IdentityAccessRecordAccessResolver(
    IIdentityAccessAuthorizationContract authorization,
    PostgresIdentityAccessResourceResolver sourceResolver) : IIdentityAccessRecordAccess
{
    private readonly IIdentityAccessAuthorizationContract _authorization =
        authorization ?? throw new ArgumentNullException(nameof(authorization));
    private readonly PostgresIdentityAccessResourceResolver _source =
        sourceResolver ?? throw new ArgumentNullException(nameof(sourceResolver));

    private sealed record Gate(
        IdentityAccessRecordAccessStatus Status,
        Guid? ActorAccountId,
        Guid? ActorSessionId,
        string ReasonCode);

    public async Task<IdentityAccessRecordAccessDecision<IdentityAccountResource>> ResolveAccountAsync(
        Guid targetAccountId, IdentityAccessResourceScope scope,
        NpgsqlConnection connection, NpgsqlTransaction transaction, CancellationToken cancellationToken = default)
    {
        const string permission = "identity.accounts.read";
        var gate = await AuthorizeAsync(permission, connection, transaction, cancellationToken);
        if (gate.Status != IdentityAccessRecordAccessStatus.Allowed)
            return Decision<IdentityAccountResource>(gate, permission);

        var result = await _source.ResolveAccountAsync(
            gate.ActorAccountId!.Value, targetAccountId, scope, connection, transaction, cancellationToken);
        return Map(permission, result);
    }

    public async Task<IdentityAccessRecordAccessDecision<IdentitySessionResource>> ResolveSessionAsync(
        Guid targetAccountId, Guid sessionId, IdentityAccessResourceScope scope,
        NpgsqlConnection connection, NpgsqlTransaction transaction, CancellationToken cancellationToken = default)
    {
        const string permission = "identity.sessions.revoke";
        var gate = await AuthorizeAsync(permission, connection, transaction, cancellationToken);
        if (gate.Status != IdentityAccessRecordAccessStatus.Allowed)
            return Decision<IdentitySessionResource>(gate, permission);

        var owner = await RequireBoundOwnerAsync(gate, cancellationToken);
        if (owner.Status != IdentityAccessRecordAccessStatus.Allowed)
            return Decision<IdentitySessionResource>(owner, permission);

        var result = await _source.ResolveSessionAsync(
            gate.ActorAccountId!.Value, targetAccountId, sessionId, scope,
            connection, transaction, cancellationToken);
        return Map(permission, result);
    }

    public async Task<IdentityAccessRecordAccessDecision<IdentityRecoveryChallengeResource>> ResolveRecoveryChallengeAsync(
        Guid targetAccountId, Guid challengeId, IdentityAccessResourceScope scope,
        NpgsqlConnection connection, NpgsqlTransaction transaction, CancellationToken cancellationToken = default)
    {
        var permission = scope == IdentityAccessResourceScope.Self
            ? "identity.recovery.execute"
            : "identity.credentials.reset";
        var gate = await AuthorizeAsync(permission, connection, transaction, cancellationToken);
        if (gate.Status != IdentityAccessRecordAccessStatus.Allowed)
            return Decision<IdentityRecoveryChallengeResource>(gate, permission);

        // Both approved recovery permissions are Product-Owner-only. SELF narrows
        // the target selector; it does not replace immutable owner binding.
        var owner = await RequireBoundOwnerAsync(gate, cancellationToken);
        if (owner.Status != IdentityAccessRecordAccessStatus.Allowed)
            return Decision<IdentityRecoveryChallengeResource>(owner, permission);

        var result = await _source.ResolveRecoveryChallengeAsync(
            gate.ActorAccountId!.Value, targetAccountId, challengeId, scope,
            connection, transaction, cancellationToken);
        return Map(permission, result);
    }

    public Task<IdentityAccessRecordAccessDecision<IdentityRecoveryCodeResource>> ResolveRecoveryCodeAsync(
        Guid targetAccountId, Guid recoveryCodeId, IdentityAccessResourceScope scope,
        NpgsqlConnection connection, NpgsqlTransaction transaction, CancellationToken cancellationToken = default)
    {
        cancellationToken.ThrowIfCancellationRequested();
        // Offline recovery-code issuance/consumption is excluded by the current
        // email-only recovery phase. The old table remains dormant for history only.
        return Task.FromResult(new IdentityAccessRecordAccessDecision<IdentityRecoveryCodeResource>(
            IdentityAccessRecordAccessStatus.Denied,
            "identity.recovery.execute",
            null,
            "RECOVERY_CODE_FLOW_DISABLED"));
    }

    public async Task<IdentityAccessRecordAccessDecision<IdentityRoleAssignmentResource>> ResolveRoleAssignmentAsync(
        Guid targetAccountId, Guid roleId, IdentityAccessResourceScope scope,
        NpgsqlConnection connection, NpgsqlTransaction transaction, CancellationToken cancellationToken = default)
    {
        const string permission = "identity.roles.assign";
        if (scope != IdentityAccessResourceScope.Business)
            return Denied<IdentityRoleAssignmentResource>(permission, "ROLE_ASSIGNMENT_SCOPE_DENIED");

        var gate = await AuthorizeAsync(permission, connection, transaction, cancellationToken);
        if (gate.Status != IdentityAccessRecordAccessStatus.Allowed)
            return Decision<IdentityRoleAssignmentResource>(gate, permission);

        var owner = await RequireBoundOwnerAsync(gate, cancellationToken);
        if (owner.Status != IdentityAccessRecordAccessStatus.Allowed)
            return Decision<IdentityRoleAssignmentResource>(owner, permission);

        var result = await _source.ResolveRoleAssignmentAsync(
            gate.ActorAccountId!.Value, targetAccountId, roleId,
            connection, transaction, cancellationToken);
        return Map(permission, result);
    }

    public async Task<IdentityAccessRecordAccessDecision<IdentityPermissionPolicyResource>> ResolvePermissionPolicyAsync(
        Guid roleId, string permissionKey, IdentityAccessResourceScope scope,
        NpgsqlConnection connection, NpgsqlTransaction transaction, CancellationToken cancellationToken = default)
    {
        const string permission = "identity.permissions.manage";
        if (scope != IdentityAccessResourceScope.Business)
            return Denied<IdentityPermissionPolicyResource>(permission, "PERMISSION_POLICY_SCOPE_DENIED");

        var gate = await AuthorizeAsync(permission, connection, transaction, cancellationToken);
        if (gate.Status != IdentityAccessRecordAccessStatus.Allowed)
            return Decision<IdentityPermissionPolicyResource>(gate, permission);

        var owner = await RequireBoundOwnerAsync(gate, cancellationToken);
        if (owner.Status != IdentityAccessRecordAccessStatus.Allowed)
            return Decision<IdentityPermissionPolicyResource>(owner, permission);

        var result = await _source.ResolvePermissionPolicyAsync(
            gate.ActorAccountId!.Value, roleId, permissionKey,
            connection, transaction, cancellationToken);
        return Map(permission, result);
    }

    public async Task<IdentityAccessRecordAccessDecision<IdentitySessionPolicyResource>> ResolveSessionPolicyAsync(
        IdentityAccessResourceScope scope,
        NpgsqlConnection connection, NpgsqlTransaction transaction, CancellationToken cancellationToken = default)
    {
        const string permission = "identity.sessions.settings.manage";
        if (scope != IdentityAccessResourceScope.Business)
            return Denied<IdentitySessionPolicyResource>(permission, "SESSION_POLICY_SCOPE_DENIED");

        var gate = await AuthorizeAsync(permission, connection, transaction, cancellationToken);
        if (gate.Status != IdentityAccessRecordAccessStatus.Allowed)
            return Decision<IdentitySessionPolicyResource>(gate, permission);

        var owner = await RequireBoundOwnerAsync(gate, cancellationToken);
        if (owner.Status != IdentityAccessRecordAccessStatus.Allowed)
            return Decision<IdentitySessionPolicyResource>(owner, permission);

        var result = await _source.ResolveSessionPolicyAsync(
            gate.ActorAccountId!.Value, connection, transaction, cancellationToken);
        return Map(permission, result);
    }

    private async Task<Gate> AuthorizeAsync(
        string permission,
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        if (connection is null || transaction is null ||
            connection.State != ConnectionState.Open ||
            !ReferenceEquals(transaction.Connection, connection))
        {
            return new Gate(
                IdentityAccessRecordAccessStatus.Unavailable, null, null,
                "CALLER_TRANSACTION_UNAVAILABLE");
        }

        if (!PermissionCatalog.IsKnown(permission))
            return new Gate(IdentityAccessRecordAccessStatus.Denied, null, null, "UNKNOWN_PERMISSION_KEY");

        try
        {
            var principal = await _authorization.ResolveCurrentPrincipalAsync(cancellationToken);
            if (!principal.IsAuthenticated ||
                principal.AccountId is not { } accountId ||
                principal.SessionId is not { } sessionId ||
                principal.PrincipalVersion is not { } credentialVersion ||
                principal.ContractVersion != ModuleContractVersion.Current)
            {
                return new Gate(
                    principal.Status == PrincipalDecisionStatus.Unavailable
                        ? IdentityAccessRecordAccessStatus.Unavailable
                        : IdentityAccessRecordAccessStatus.Denied,
                    null, null,
                    principal.Status == PrincipalDecisionStatus.Unavailable
                        ? "PRINCIPAL_UNAVAILABLE"
                        : "NO_VALIDATED_SESSION");
            }

            var decision = await _authorization.EvaluateCurrentPermissionInTransactionAsync(
                permission, connection, transaction, cancellationToken);
            if (decision.Status != PermissionDecisionStatus.Allowed)
            {
                return new Gate(
                    decision.Status == PermissionDecisionStatus.Unavailable
                        ? IdentityAccessRecordAccessStatus.Unavailable
                        : IdentityAccessRecordAccessStatus.Denied,
                    null, null, decision.ReasonCode);
            }

            if (decision.ContractVersion != ModuleContractVersion.Current ||
                decision.PermissionKey != permission ||
                decision.PrincipalAccountId != accountId ||
                decision.PrincipalSessionId != sessionId ||
                decision.PrincipalVersion != credentialVersion)
            {
                return new Gate(
                    IdentityAccessRecordAccessStatus.Unavailable, null, null,
                    "PERMISSION_DECISION_PRINCIPAL_MISMATCH");
            }

            return new Gate(
                IdentityAccessRecordAccessStatus.Allowed, accountId, sessionId,
                "PERMISSION_AND_PRINCIPAL_VERIFIED");
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (Exception)
        {
            return new Gate(
                IdentityAccessRecordAccessStatus.Unavailable, null, null,
                "AUTHORIZATION_SOURCE_UNAVAILABLE");
        }
    }

    private async Task<Gate> RequireBoundOwnerAsync(Gate gate, CancellationToken cancellationToken)
    {
        try
        {
            var owner = await _authorization.ResolveCurrentProductOwnerAuthorityAsync(cancellationToken);
            if (owner.Status == ProductOwnerAuthorityStatus.NotOwner)
                return new Gate(IdentityAccessRecordAccessStatus.Denied, null, null, "BOUND_PRODUCT_OWNER_REQUIRED");

            if (owner.Status == ProductOwnerAuthorityStatus.BoundOwner &&
                owner.IsBoundOwner &&
                owner.ContractVersion == ModuleContractVersion.Current &&
                owner.PrincipalAccountId == gate.ActorAccountId &&
                owner.PrincipalSessionId == gate.ActorSessionId)
            {
                return new Gate(
                    IdentityAccessRecordAccessStatus.Allowed,
                    gate.ActorAccountId,
                    gate.ActorSessionId,
                    "BOUND_PRODUCT_OWNER_VERIFIED");
            }

            return new Gate(IdentityAccessRecordAccessStatus.Unavailable, null, null, "OWNER_BINDING_UNAVAILABLE_OR_MISMATCHED");
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (Exception)
        {
            return new Gate(IdentityAccessRecordAccessStatus.Unavailable, null, null, "OWNER_BINDING_SOURCE_UNAVAILABLE");
        }
    }

    private static IdentityAccessRecordAccessDecision<T> Map<T>(
        string permission, IdentityAccessResourceResolution<T> result) where T : class =>
        new(
            result.Status switch
            {
                IdentityAccessResourceResolutionStatus.Resolved => IdentityAccessRecordAccessStatus.Allowed,
                IdentityAccessResourceResolutionStatus.Denied => IdentityAccessRecordAccessStatus.Denied,
                _ => IdentityAccessRecordAccessStatus.Unavailable
            },
            permission,
            result.Resource,
            result.ReasonCode);

    private static IdentityAccessRecordAccessDecision<T> Decision<T>(Gate gate, string permission) where T : class =>
        new(gate.Status, permission, null, gate.ReasonCode);

    private static IdentityAccessRecordAccessDecision<T> Denied<T>(string permission, string reason) where T : class =>
        new(IdentityAccessRecordAccessStatus.Denied, permission, null, reason);
}
