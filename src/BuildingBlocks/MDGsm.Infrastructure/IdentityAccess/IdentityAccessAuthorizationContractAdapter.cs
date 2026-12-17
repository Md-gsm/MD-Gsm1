using System.Data.Common;
using MDGsm.IdentityAccess.Application;
using MDGsm.IdentityAccess.Contracts;
using MDGsm.IdentityAccess.Domain;

namespace MDGsm.Infrastructure.IdentityAccess;

/// <summary>
/// IdentityAccess-owned implementation of the public authorization contract.
/// It consumes a host-supplied accessor whose values come only from session middleware,
/// and uses IdentityAccess-owned persistence for live permission/session evaluation.
/// </summary>
public sealed class IdentityAccessAuthorizationContractAdapter(
    IValidatedRequestPrincipalAccessor principalAccessor,
    IRequestAuthorizationStore authorizationStore,
    IProductOwnerBindingLookup? ownerBindingLookup = null) : IIdentityAccessAuthorizationContract, IIdentityAccessBootstrapOwnerBindingContract
{
    private readonly IProductOwnerBindingLookup _ownerBindingLookup =
        ownerBindingLookup ?? new UnavailableProductOwnerBindingLookup();

    public Task<CurrentPrincipalDecision> ResolveCurrentPrincipalAsync(CancellationToken cancellationToken)
    {
        cancellationToken.ThrowIfCancellationRequested();
        try
        {
            var accountId = principalAccessor.AccountId;
            var sessionId = principalAccessor.SessionId;
            var credentialVersion = principalAccessor.CredentialVersion;
            var authenticatedAt = principalAccessor.AuthenticatedAtUtc;

            if (accountId == Guid.Empty || sessionId == Guid.Empty || credentialVersion <= 0)
            {
                return Task.FromResult(new CurrentPrincipalDecision(
                    PrincipalDecisionStatus.Unauthenticated, null, null, null, null, null, null,
                    ModuleContractVersion.Current, "invalid_authenticated_principal"));
            }

            return Task.FromResult(new CurrentPrincipalDecision(
                PrincipalDecisionStatus.Authenticated,
                accountId,
                sessionId,
                credentialVersion,
                "ENABLED",
                "ACTIVE",
                authenticatedAt,
                ModuleContractVersion.Current,
                "validated_server_session"));
        }
        catch (UnauthorizedAccessException)
        {
            return Task.FromResult(new CurrentPrincipalDecision(
                PrincipalDecisionStatus.Unauthenticated, null, null, null, null, null, null,
                ModuleContractVersion.Current, "no_validated_session"));
        }
        catch (Exception) when (!cancellationToken.IsCancellationRequested)
        {
            return Task.FromResult(new CurrentPrincipalDecision(
                PrincipalDecisionStatus.Unavailable, null, null, null, null, null, null,
                ModuleContractVersion.Current, "principal_resolution_unavailable"));
        }
    }

    public async Task<PermissionDecision> EvaluateCurrentPermissionAsync(
        string permissionKey,
        CancellationToken cancellationToken)
    {
        if (string.IsNullOrWhiteSpace(permissionKey) || !PermissionCatalog.IsKnown(permissionKey))
        {
            return new PermissionDecision(
                PermissionDecisionStatus.Denied, permissionKey ?? string.Empty, null, null, null,
                ModuleContractVersion.Current, "unknown_permission_key");
        }
        if (PermissionCatalog.IsBootstrapOnly(permissionKey))
        {
            return new PermissionDecision(
                PermissionDecisionStatus.Denied, permissionKey, null, null, null,
                ModuleContractVersion.Current, "bootstrap_only_requires_dedicated_prelogin_evaluator");
        }

        var principal = await ResolveCurrentPrincipalAsync(cancellationToken);
        if (!principal.IsAuthenticated
            || principal.AccountId is not { } accountId
            || principal.SessionId is not { } sessionId
            || principal.PrincipalVersion is not { } credentialVersion)
        {
            var status = principal.Status == PrincipalDecisionStatus.Unavailable
                ? PermissionDecisionStatus.Unavailable
                : PermissionDecisionStatus.Denied;
            return new PermissionDecision(
                status, permissionKey, principal.AccountId, principal.SessionId, principal.PrincipalVersion,
                ModuleContractVersion.Current,
                principal.Status == PrincipalDecisionStatus.Unavailable
                    ? "principal_resolution_unavailable"
                    : "no_validated_session");
        }

        try
        {
            var allowed = await authorizationStore.HasPermissionForLiveSessionAsync(
                AccountId.From(accountId), sessionId, credentialVersion, permissionKey, cancellationToken);
            return new PermissionDecision(
                allowed ? PermissionDecisionStatus.Allowed : PermissionDecisionStatus.Denied,
                permissionKey, accountId, sessionId, credentialVersion, ModuleContractVersion.Current,
                allowed ? "live_session_and_active_permission_grant" : "session_or_permission_not_active");
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (Exception)
        {
            return new PermissionDecision(
                PermissionDecisionStatus.Unavailable, permissionKey, accountId, sessionId, credentialVersion,
                ModuleContractVersion.Current, "authorization_store_unavailable");
        }
    }

    public async Task<PermissionDecision> EvaluateCurrentPermissionInTransactionAsync(
        string permissionKey,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(connection);
        ArgumentNullException.ThrowIfNull(transaction);
        cancellationToken.ThrowIfCancellationRequested();

        if (string.IsNullOrWhiteSpace(permissionKey) || !PermissionCatalog.IsKnown(permissionKey))
        {
            return new PermissionDecision(
                PermissionDecisionStatus.Denied, permissionKey ?? string.Empty, null, null, null,
                ModuleContractVersion.Current, "unknown_permission_key");
        }
        if (PermissionCatalog.IsBootstrapOnly(permissionKey))
        {
            return new PermissionDecision(
                PermissionDecisionStatus.Denied, permissionKey, null, null, null,
                ModuleContractVersion.Current, "bootstrap_only_requires_dedicated_prelogin_evaluator");
        }

        if (connection.State != System.Data.ConnectionState.Open
            || !ReferenceEquals(transaction.Connection, connection))
        {
            return new PermissionDecision(
                PermissionDecisionStatus.Unavailable, permissionKey, null, null, null,
                ModuleContractVersion.Current, "transaction_connection_mismatch");
        }

        var principal = await ResolveCurrentPrincipalAsync(cancellationToken);
        if (!principal.IsAuthenticated
            || principal.AccountId is not { } accountId
            || principal.SessionId is not { } sessionId
            || principal.PrincipalVersion is not { } credentialVersion)
        {
            var status = principal.Status == PrincipalDecisionStatus.Unavailable
                ? PermissionDecisionStatus.Unavailable
                : PermissionDecisionStatus.Denied;
            return new PermissionDecision(
                status, permissionKey, principal.AccountId, principal.SessionId, principal.PrincipalVersion,
                ModuleContractVersion.Current,
                principal.Status == PrincipalDecisionStatus.Unavailable
                    ? "principal_resolution_unavailable"
                    : "no_validated_session");
        }

        try
        {
            // Bounded legacy/test databases may intentionally omit Migration 0010.
            // Only the immutable-owner path is unavailable there; ordinary explicit role
            // grants remain evaluable and never inherit Owner privileges.
            bool ownerBindingTableAvailable;
            await using (var availabilityCommand = connection.CreateCommand())
            {
                availabilityCommand.Transaction = transaction;
                availabilityCommand.CommandText =
                    "SELECT pg_catalog.to_regclass('identity.product_owner_bindings') IS NOT NULL;";
                ownerBindingTableAvailable = Convert.ToBoolean(
                    await availabilityCommand.ExecuteScalarAsync(cancellationToken));
            }

            if (ownerBindingTableAvailable)
            {
                // Product Owner is an immutable installation binding, not a role grant.
                // Lock the binding, account and exact live session on the caller transaction.
                await using var ownerCommand = connection.CreateCommand();
                ownerCommand.Transaction = transaction;
                ownerCommand.CommandText = """
                    SELECT b.account_id, s.session_id, p.permission_id
                    FROM identity.product_owner_bindings AS b
                    JOIN identity.accounts AS a ON a.account_id = b.account_id
                    JOIN identity.sessions AS s ON s.account_id = a.account_id
                    JOIN identity.permissions AS p
                      ON p.permission_key = @permission_key AND p.is_active
                    WHERE b.account_id = @account_id
                      AND a.is_enabled
                      AND a.credential_version = @credential_version
                      AND s.session_id = @session_id
                      AND s.revoked_at_utc IS NULL
                      AND s.lease_expires_at_utc > clock_timestamp()
                      AND s.last_seen_at_utc > clock_timestamp() - interval '15 minutes'
                      AND s.created_at_utc > clock_timestamp() - interval '12 hours'
                      AND s.credential_version_at_issue = @credential_version
                    FOR SHARE OF b, a, s, p;
                    """;
                AddParameter(ownerCommand, "@account_id", accountId);
                AddParameter(ownerCommand, "@permission_key", permissionKey);
                AddParameter(ownerCommand, "@session_id", sessionId);
                AddParameter(ownerCommand, "@credential_version", credentialVersion);

                await using var ownerReader = await ownerCommand.ExecuteReaderAsync(cancellationToken);
                if (await ownerReader.ReadAsync(cancellationToken))
                {
                    if (ownerReader.GetGuid(0) != accountId || ownerReader.GetGuid(1) != sessionId
                        || ownerReader.GetGuid(2) == Guid.Empty
                        || await ownerReader.ReadAsync(cancellationToken))
                    {
                        return new PermissionDecision(
                            PermissionDecisionStatus.Unavailable, permissionKey, accountId, sessionId,
                            credentialVersion, ModuleContractVersion.Current,
                            "owner_binding_cardinality_or_identity_invalid");
                    }

                    return new PermissionDecision(
                        PermissionDecisionStatus.Allowed, permissionKey, accountId, sessionId,
                        credentialVersion, ModuleContractVersion.Current,
                        "immutable_installation_owner_binding");
                }
            }

            await using var command = connection.CreateCommand();
            command.Transaction = transaction;
            command.CommandText = """
                SELECT a.account_id, s.session_id, ar.role_id, rp.permission_id, p.permission_key
                FROM identity.accounts AS a
                JOIN identity.sessions AS s ON s.account_id = a.account_id
                JOIN identity.account_roles AS ar ON ar.account_id = a.account_id
                JOIN identity.roles AS r ON r.role_id = ar.role_id
                JOIN identity.role_permissions AS rp ON rp.role_id = r.role_id
                JOIN identity.permissions AS p ON p.permission_id = rp.permission_id
                WHERE a.account_id = @account_id
                  AND s.session_id = @session_id
                  AND a.is_enabled
                  AND a.credential_version = @credential_version
                  AND s.credential_version_at_issue = @credential_version
                  AND s.revoked_at_utc IS NULL
                  AND s.lease_expires_at_utc > clock_timestamp()
                  AND s.last_seen_at_utc > clock_timestamp() - interval '15 minutes'
                  AND s.created_at_utc > clock_timestamp() - interval '12 hours'
                  AND p.permission_key = @permission_key
                  AND p.is_active
                ORDER BY ar.role_id, rp.permission_id
                FOR SHARE OF a, s, ar, r, rp, p;
                """;

            AddParameter(command, "@account_id", accountId);
            AddParameter(command, "@session_id", sessionId);
            AddParameter(command, "@credential_version", credentialVersion);
            AddParameter(command, "@permission_key", permissionKey);

            await using var reader = await command.ExecuteReaderAsync(cancellationToken);
            long authorizedGrantRows = 0;
            while (await reader.ReadAsync(cancellationToken))
            {
                // Drain the complete permission-grant result. PostgreSQL acquires FOR SHARE
                // row locks as result rows are visited; reading only the first row would leave
                // additional role/membership/grant paths unlocked and allow a concurrent revoke
                // to race a union-of-roles Allow decision.
                if (reader.GetGuid(0) != accountId
                    || reader.GetGuid(1) != sessionId
                    || !string.Equals(reader.GetString(4), permissionKey, StringComparison.Ordinal))
                {
                    return new PermissionDecision(
                        PermissionDecisionStatus.Unavailable, permissionKey, accountId, sessionId,
                        credentialVersion, ModuleContractVersion.Current, "authorization_row_identity_mismatch");
                }

                authorizedGrantRows++;
            }

            var allowed = authorizedGrantRows > 0;
            return new PermissionDecision(
                allowed ? PermissionDecisionStatus.Allowed : PermissionDecisionStatus.Denied,
                permissionKey, accountId, sessionId, credentialVersion, ModuleContractVersion.Current,
                allowed
                    ? "all_matching_permission_grants_locked_until_transaction_end"
                    : "session_or_permission_not_active");
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (Exception)
        {
            return new PermissionDecision(
                PermissionDecisionStatus.Unavailable, permissionKey, accountId, sessionId,
                credentialVersion, ModuleContractVersion.Current, "transaction_authorization_unavailable");
        }
    }

    public async Task<BootstrapOwnerBindingDecision> ResolveInitialOwnerBindingInTransactionAsync(
        Guid installationId,
        Guid setupOperationId,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(connection);
        ArgumentNullException.ThrowIfNull(transaction);
        cancellationToken.ThrowIfCancellationRequested();

        if (installationId == Guid.Empty || setupOperationId == Guid.Empty)
        {
            return BootstrapDecision(BootstrapOwnerBindingStatus.Denied, null, null, null,
                "invalid_bootstrap_scope");
        }

        if (connection.State != System.Data.ConnectionState.Open
            || !ReferenceEquals(transaction.Connection, connection))
        {
            return BootstrapDecision(BootstrapOwnerBindingStatus.Unavailable, null, null, null,
                "transaction_connection_mismatch");
        }

        try
        {
            Guid accountId;
            Guid boundSetupOperationId;
            int claimFingerprintVersion;
            string claimFingerprint;
            DateTimeOffset claimCommittedAtUtc;

            // Lock the canonical immutable installation binding first. A local
            // OwnerBound file or a caller-provided AccountId is never consulted.
            await using (var bindingCommand = connection.CreateCommand())
            {
                bindingCommand.Transaction = transaction;
                bindingCommand.CommandText = """
                    SELECT installation_id, account_id, setup_operation_id
                    FROM identity.product_owner_bindings
                    WHERE installation_id = @installation_id
                    FOR SHARE;
                    """;
                AddParameter(bindingCommand, "@installation_id", installationId);

                await using var reader = await bindingCommand.ExecuteReaderAsync(cancellationToken);
                if (!await reader.ReadAsync(cancellationToken))
                {
                    return BootstrapDecision(BootstrapOwnerBindingStatus.NotBound, null, null, null,
                        "installation_owner_binding_not_found");
                }

                if (reader.GetGuid(0) != installationId)
                {
                    return BootstrapDecision(BootstrapOwnerBindingStatus.Unavailable, null, null, null,
                        "installation_binding_identity_mismatch");
                }

                accountId = reader.GetGuid(1);
                boundSetupOperationId = reader.GetGuid(2);
                if (accountId == Guid.Empty || boundSetupOperationId == Guid.Empty
                    || await reader.ReadAsync(cancellationToken))
                {
                    return BootstrapDecision(BootstrapOwnerBindingStatus.Unavailable, null, null, null,
                        "installation_binding_cardinality_or_identity_invalid");
                }
            }

            if (boundSetupOperationId != setupOperationId)
            {
                return BootstrapDecision(BootstrapOwnerBindingStatus.Denied, null, null, null,
                    "setup_operation_mismatch");
            }

            // The account row is locked independently. A missing row is inconsistent
            // with the binding's FK and is therefore Unavailable, never NotBound.
            await using (var accountCommand = connection.CreateCommand())
            {
                accountCommand.Transaction = transaction;
                accountCommand.CommandText = """
                    SELECT is_enabled
                    FROM identity.accounts
                    WHERE account_id = @account_id
                    FOR SHARE;
                    """;
                AddParameter(accountCommand, "@account_id", accountId);

                await using var reader = await accountCommand.ExecuteReaderAsync(cancellationToken);
                if (!await reader.ReadAsync(cancellationToken))
                {
                    return BootstrapDecision(BootstrapOwnerBindingStatus.Unavailable, null, null, null,
                        "bound_owner_account_missing");
                }

                var isEnabled = reader.GetBoolean(0);
                if (await reader.ReadAsync(cancellationToken))
                {
                    return BootstrapDecision(BootstrapOwnerBindingStatus.Unavailable, null, null, null,
                        "bound_owner_account_cardinality_invalid");
                }

                if (!isEnabled)
                {
                    return BootstrapDecision(BootstrapOwnerBindingStatus.Denied, null, null, null,
                        "bound_owner_account_disabled");
                }
            }

            // The append-only claim receipt and the exact consumed challenge must
            // agree with both IDs and the AccountId from the locked binding row.
            await using (var claimCommand = connection.CreateCommand())
            {
                claimCommand.Transaction = transaction;
                claimCommand.CommandText = """
                    SELECT o.challenge_id,
                           o.payload_fingerprint_version,
                           o.payload_fingerprint,
                           c.purpose,
                           c.consumed_at_utc,
                           c.revoked_at_utc,
                           o.completed_at_utc
                    FROM identity.bootstrap_operations AS o
                    JOIN identity.bootstrap_challenges AS c
                      ON c.challenge_id = o.challenge_id
                     AND c.installation_id = o.installation_id
                     AND c.setup_operation_id = o.setup_operation_id
                    WHERE o.installation_id = @installation_id
                      AND o.setup_operation_id = @setup_operation_id
                      AND o.account_id = @account_id
                    FOR SHARE OF o, c;
                    """;
                AddParameter(claimCommand, "@installation_id", installationId);
                AddParameter(claimCommand, "@setup_operation_id", setupOperationId);
                AddParameter(claimCommand, "@account_id", accountId);

                await using var reader = await claimCommand.ExecuteReaderAsync(cancellationToken);
                if (!await reader.ReadAsync(cancellationToken))
                {
                    return BootstrapDecision(BootstrapOwnerBindingStatus.Unavailable, null, null, null,
                        "matching_owner_claim_receipt_or_challenge_missing");
                }

                var challengeId = reader.GetGuid(0);
                var fingerprintVersion = reader.GetInt16(1);
                var fingerprint = reader.GetFieldValue<byte[]>(2);
                var purpose = reader.GetString(3);
                var challengeConsumed = !reader.IsDBNull(4);
                var challengeRevoked = !reader.IsDBNull(5);
                var completedAtUtc = reader.GetFieldValue<DateTimeOffset>(6);
                var hasAnotherReceipt = await reader.ReadAsync(cancellationToken);

                if (challengeId == Guid.Empty || fingerprintVersion != 1 || fingerprint.Length != 32
                    || purpose != "OWNER_BOOTSTRAP" || !challengeConsumed || challengeRevoked
                    || completedAtUtc.Offset != TimeSpan.Zero || hasAnotherReceipt)
                {
                    return BootstrapDecision(BootstrapOwnerBindingStatus.Unavailable, null, null, null,
                        "owner_claim_receipt_or_challenge_inconsistent");
                }

                claimFingerprintVersion = fingerprintVersion;
                claimFingerprint = Convert.ToHexString(fingerprint).ToLowerInvariant();
                claimCommittedAtUtc = completedAtUtc;
            }

            return BootstrapDecision(BootstrapOwnerBindingStatus.BoundOwner,
                installationId, setupOperationId, accountId, "durable_binding_and_claim_verified",
                claimFingerprintVersion, claimFingerprint, claimCommittedAtUtc);
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (Exception) when (!cancellationToken.IsCancellationRequested)
        {
            // Missing schema, denied access, corrupt evidence, timeout and provider
            // failure all fail closed. None is converted to NotBound or BoundOwner.
            return BootstrapDecision(BootstrapOwnerBindingStatus.Unavailable, null, null, null,
                "bootstrap_owner_binding_unavailable");
        }
    }

    private static BootstrapOwnerBindingDecision BootstrapDecision(
        BootstrapOwnerBindingStatus status,
        Guid? installationId,
        Guid? setupOperationId,
        Guid? accountId,
        string reasonCode,
        int? claimPayloadFingerprintVersion = null,
        string? claimPayloadFingerprint = null,
        DateTimeOffset? claimCommittedAtUtc = null) =>
        new(status, installationId, setupOperationId, accountId,
            BootstrapOwnerBindingContractVersion.Current, reasonCode,
            claimPayloadFingerprintVersion, claimPayloadFingerprint, claimCommittedAtUtc);

    private static void AddParameter(DbCommand command, string name, object value)
    {
        var parameter = command.CreateParameter();
        parameter.ParameterName = name;
        parameter.Value = value;
        command.Parameters.Add(parameter);
    }

    public async Task<ProductOwnerAuthorityDecision> ResolveCurrentProductOwnerAuthorityAsync(
        CancellationToken cancellationToken)
    {
        cancellationToken.ThrowIfCancellationRequested();

        var principal = await ResolveCurrentPrincipalAsync(cancellationToken);
        if (!principal.IsAuthenticated
            || principal.AccountId is not { } accountId
            || principal.SessionId is not { } sessionId
            || principal.PrincipalVersion is not > 0)
        {
            return new ProductOwnerAuthorityDecision(
                ProductOwnerAuthorityStatus.Unavailable, principal.AccountId, principal.SessionId, null,
                ModuleContractVersion.Current, "validated_session_required");
        }

        try
        {
            var status = await _ownerBindingLookup.GetStatusAsync(
                AccountId.From(accountId), cancellationToken);

            return status switch
            {
                ProductOwnerBindingLookupStatus.BoundOwner => new ProductOwnerAuthorityDecision(
                    ProductOwnerAuthorityStatus.BoundOwner, accountId, sessionId, 1L,
                    ModuleContractVersion.Current, "immutable_installation_owner_binding_v1"),
                ProductOwnerBindingLookupStatus.NotBound => new ProductOwnerAuthorityDecision(
                    ProductOwnerAuthorityStatus.NotOwner, accountId, sessionId, null,
                    ModuleContractVersion.Current, "no_installation_owner_binding"),
                _ => new ProductOwnerAuthorityDecision(
                    ProductOwnerAuthorityStatus.Unavailable, accountId, sessionId, null,
                    ModuleContractVersion.Current, "owner_binding_unavailable")
            };
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (Exception)
        {
            return new ProductOwnerAuthorityDecision(
                ProductOwnerAuthorityStatus.Unavailable, accountId, sessionId, null,
                ModuleContractVersion.Current, "owner_binding_unavailable");
        }
    }
}
