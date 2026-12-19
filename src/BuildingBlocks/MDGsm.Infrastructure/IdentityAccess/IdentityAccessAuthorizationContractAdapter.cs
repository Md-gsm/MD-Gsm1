using System.Data.Common;
using Npgsql;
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
    IProductOwnerBindingLookup? ownerBindingLookup = null) : IIdentityAccessAuthorizationContract, IIdentityAccessScopedAuthorizationContract, IIdentityAccessBootstrapOwnerBindingContract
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

    public async Task<PermissionDecision> EvaluateCurrentPermissionForScopeAsync(
        string permissionKey,
        string scopeKind,
        Guid? scopeId,
        CancellationToken cancellationToken)
    {
        if (string.IsNullOrWhiteSpace(permissionKey) || !PermissionCatalog.IsKnown(permissionKey)
            || PermissionCatalog.IsBootstrapOnly(permissionKey))
        {
            return new PermissionDecision(
                PermissionDecisionStatus.Denied, permissionKey ?? string.Empty, null, null, null,
                ModuleContractVersion.Current, "unknown_or_bootstrap_only_permission");
        }
        if (!IsValidScope(scopeKind, scopeId))
        {
            return new PermissionDecision(
                PermissionDecisionStatus.Denied, permissionKey, null, null, null,
                ModuleContractVersion.Current, "invalid_scope_selector");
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
            var allowed = await authorizationStore.HasPermissionForLiveSessionInScopeAsync(
                AccountId.From(accountId), sessionId, credentialVersion,
                permissionKey, scopeKind, scopeId, cancellationToken);
            return new PermissionDecision(
                allowed ? PermissionDecisionStatus.Allowed : PermissionDecisionStatus.Denied,
                permissionKey, accountId, sessionId, credentialVersion,
                ModuleContractVersion.Current,
                allowed ? "live_session_and_exact_account_scope_grant"
                        : "session_permission_or_scope_not_active");
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (Exception)
        {
            return new PermissionDecision(
                PermissionDecisionStatus.Unavailable, permissionKey, accountId, sessionId, credentialVersion,
                ModuleContractVersion.Current, "scoped_authorization_store_unavailable");
        }
    }

    public async Task<PermissionDecision> EvaluateCurrentPermissionForScopeInTransactionAsync(
        string permissionKey,
        string scopeKind,
        Guid? scopeId,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(connection);
        ArgumentNullException.ThrowIfNull(transaction);
        cancellationToken.ThrowIfCancellationRequested();

        if (string.IsNullOrWhiteSpace(permissionKey) || !PermissionCatalog.IsKnown(permissionKey)
            || PermissionCatalog.IsBootstrapOnly(permissionKey))
        {
            return new PermissionDecision(
                PermissionDecisionStatus.Denied, permissionKey ?? string.Empty, null, null, null,
                ModuleContractVersion.Current, "unknown_or_bootstrap_only_permission");
        }
        if (!IsValidScope(scopeKind, scopeId))
        {
            return new PermissionDecision(
                PermissionDecisionStatus.Denied, permissionKey, null, null, null,
                ModuleContractVersion.Current, "invalid_scope_selector");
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
            await using var command = connection.CreateCommand();
            command.Transaction = transaction;
            command.CommandText = """
                SELECT identity.has_live_account_permission_for_scope(
                    @account_id, @session_id, @credential_version,
                    @permission_key, @scope_kind, @scope_id);
                """;
            AddParameter(command, "@account_id", accountId);
            AddParameter(command, "@session_id", sessionId);
            AddParameter(command, "@credential_version", credentialVersion);
            AddParameter(command, "@permission_key", permissionKey);
            AddParameter(command, "@scope_kind", scopeKind);
            AddParameter(command, "@scope_id", scopeId is null ? DBNull.Value : scopeId.Value);
            var allowed = Convert.ToBoolean(await command.ExecuteScalarAsync(cancellationToken));
            return new PermissionDecision(
                allowed ? PermissionDecisionStatus.Allowed : PermissionDecisionStatus.Denied,
                permissionKey, accountId, sessionId, credentialVersion,
                ModuleContractVersion.Current,
                allowed ? "scoped_permission_and_organization_resolution_locked_until_transaction_end"
                        : "session_permission_or_scope_not_active");
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (Exception)
        {
            return new PermissionDecision(
                PermissionDecisionStatus.Unavailable, permissionKey, accountId, sessionId, credentialVersion,
                ModuleContractVersion.Current, "scoped_authorization_transaction_unavailable");
        }
    }

    private static bool IsValidScope(string scopeKind, Guid? scopeId)
    {
        if (scopeKind is not ("global" or "self" or "assigned" or "branch" or "warehouse"))
            return false;
        if (scopeKind is "branch" or "warehouse")
            return scopeId is { } id && id != Guid.Empty;
        return scopeId is null;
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
            // Resolve immutable Owner identity first on this same transaction.
            // If the current principal is the bound Owner, its decision is final:
            // a disabled account, invalid session or inactive permission returns
            // Denied and must never fall through to ordinary role grants.
            bool ownerAccountReaderAvailable;
            await using (var availabilityCommand = connection.CreateCommand())
            {
                availabilityCommand.Transaction = transaction;
                availabilityCommand.CommandText =
                    "SELECT pg_catalog.to_regprocedure('identity.is_product_owner_account(uuid)') IS NOT NULL;";
                ownerAccountReaderAvailable = Convert.ToBoolean(
                    await availabilityCommand.ExecuteScalarAsync(cancellationToken));
            }

            if (ownerAccountReaderAvailable)
            {
                await using var ownerIdentityCommand = connection.CreateCommand();
                ownerIdentityCommand.Transaction = transaction;
                ownerIdentityCommand.CommandText =
                    "SELECT identity.is_product_owner_account(@account_id);";
                AddParameter(ownerIdentityCommand, "@account_id", accountId);
                var isBoundOwner = Convert.ToBoolean(
                    await ownerIdentityCommand.ExecuteScalarAsync(cancellationToken));

                if (isBoundOwner)
                {
                    bool ownerPermissionReaderAvailable;
                    await using (var availabilityCommand = connection.CreateCommand())
                    {
                        availabilityCommand.Transaction = transaction;
                        availabilityCommand.CommandText =
                            "SELECT pg_catalog.to_regprocedure('identity.has_live_product_owner_permission(uuid,uuid,bigint,text)') IS NOT NULL;";
                        ownerPermissionReaderAvailable = Convert.ToBoolean(
                            await availabilityCommand.ExecuteScalarAsync(cancellationToken));
                    }

                    if (!ownerPermissionReaderAvailable)
                    {
                        return new PermissionDecision(
                            PermissionDecisionStatus.Unavailable, permissionKey, accountId, sessionId,
                            credentialVersion, ModuleContractVersion.Current,
                            "immutable_owner_permission_reader_unavailable");
                    }

                    await using var ownerCommand = connection.CreateCommand();
                    ownerCommand.Transaction = transaction;
                    ownerCommand.CommandText =
                        "SELECT identity.has_live_product_owner_permission(@account_id, @session_id, @credential_version, @permission_key);";
                    AddParameter(ownerCommand, "@account_id", accountId);
                    AddParameter(ownerCommand, "@session_id", sessionId);
                    AddParameter(ownerCommand, "@credential_version", credentialVersion);
                    AddParameter(ownerCommand, "@permission_key", permissionKey);

                    var ownerAllowed = Convert.ToBoolean(
                        await ownerCommand.ExecuteScalarAsync(cancellationToken));
                    return new PermissionDecision(
                        ownerAllowed ? PermissionDecisionStatus.Allowed : PermissionDecisionStatus.Denied,
                        permissionKey, accountId, sessionId, credentialVersion,
                        ModuleContractVersion.Current,
                        ownerAllowed
                            ? "immutable_installation_owner_binding"
                            : "immutable_owner_session_or_permission_not_active");
                }
            }

            await using var command = connection.CreateCommand();
            command.Transaction = transaction;
            command.CommandText =
                "SELECT identity.has_live_account_permission(@account_id, @session_id, @credential_version, @permission_key);";
            AddParameter(command, "@account_id", accountId);
            AddParameter(command, "@session_id", sessionId);
            AddParameter(command, "@credential_version", credentialVersion);
            AddParameter(command, "@permission_key", permissionKey);

            // The IdentityAccess-owned fixed reader locks the exact session,
            // account, permission, per-account override and role-grant facts
            // until this caller's transaction commits or rolls back. The API
            // Runtime receives EXECUTE only; no direct role/grant table reads.
            var allowed = Convert.ToBoolean(await command.ExecuteScalarAsync(cancellationToken));
            return new PermissionDecision(
                allowed ? PermissionDecisionStatus.Allowed : PermissionDecisionStatus.Denied,
                permissionKey, accountId, sessionId, credentialVersion, ModuleContractVersion.Current,
                allowed
                    ? "live_account_permission_override_or_role_locked_until_transaction_end"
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
            // Runtime cannot SELECT or UPDATE the O-46 binding/Claim/Challenge tables.
            // IdentityAccess owns this fixed SECURITY DEFINER function; it takes the
            // original FOR SHARE locks as mdgsm_schema_owner on this caller transaction.
            await using var command = connection.CreateCommand();
            command.Transaction = transaction;
            command.CommandText = """
                SELECT status_code,
                       resolved_installation_id,
                       resolved_setup_operation_id,
                       resolved_account_id,
                       claim_payload_fingerprint_version,
                       claim_payload_fingerprint,
                       claim_committed_at_utc,
                       reason_code
                FROM identity.resolve_initial_owner_binding_evidence(
                    @installation_id, @setup_operation_id);
                """;
            AddParameter(command, "@installation_id", installationId);
            AddParameter(command, "@setup_operation_id", setupOperationId);

            await using var reader = await command.ExecuteReaderAsync(cancellationToken);
            if (!await reader.ReadAsync(cancellationToken))
            {
                return BootstrapDecision(BootstrapOwnerBindingStatus.Unavailable, null, null, null,
                    "bootstrap_owner_binding_reader_returned_no_row");
            }

            var statusCode = reader.GetString(0);
            Guid? resolvedInstallationId = reader.IsDBNull(1) ? null : reader.GetGuid(1);
            Guid? resolvedSetupOperationId = reader.IsDBNull(2) ? null : reader.GetGuid(2);
            Guid? resolvedAccountId = reader.IsDBNull(3) ? null : reader.GetGuid(3);
            int? fingerprintVersion = reader.IsDBNull(4) ? null : reader.GetInt16(4);
            var fingerprint = reader.IsDBNull(5) ? null : reader.GetString(5);
            DateTimeOffset? committedAtUtc = reader.IsDBNull(6)
                ? null
                : reader.GetFieldValue<DateTimeOffset>(6);
            var reasonCode = reader.GetString(7);

            if (await reader.ReadAsync(cancellationToken))
            {
                return BootstrapDecision(BootstrapOwnerBindingStatus.Unavailable, null, null, null,
                    "bootstrap_owner_binding_reader_returned_multiple_rows");
            }

            var status = statusCode switch
            {
                "BoundOwner" => BootstrapOwnerBindingStatus.BoundOwner,
                "NotBound" => BootstrapOwnerBindingStatus.NotBound,
                "Denied" => BootstrapOwnerBindingStatus.Denied,
                "Unavailable" => BootstrapOwnerBindingStatus.Unavailable,
                _ => BootstrapOwnerBindingStatus.Unavailable
            };

            if (status == BootstrapOwnerBindingStatus.BoundOwner)
            {
                if (resolvedInstallationId != installationId
                    || resolvedSetupOperationId != setupOperationId
                    || resolvedAccountId is not { } accountId
                    || accountId == Guid.Empty
                    || fingerprintVersion != 1
                    || !IsSha256Fingerprint(fingerprint)
                    || committedAtUtc is not { } committed
                    || committed.Offset != TimeSpan.Zero
                    || !StringComparer.Ordinal.Equals(reasonCode, "durable_binding_and_claim_verified"))
                {
                    return BootstrapDecision(BootstrapOwnerBindingStatus.Unavailable, null, null, null,
                        "bootstrap_owner_binding_reader_result_invalid");
                }
            }

            return BootstrapDecision(
                status,
                resolvedInstallationId,
                resolvedSetupOperationId,
                resolvedAccountId,
                reasonCode,
                fingerprintVersion,
                fingerprint,
                committedAtUtc);
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (PostgresException exception) when (!cancellationToken.IsCancellationRequested)
        {
            // SQLSTATE is a bounded provider diagnostic. Never include SQL text,
            // server messages, parameter values or credentials in the decision.
            return BootstrapDecision(BootstrapOwnerBindingStatus.Unavailable, null, null, null,
                "bootstrap_owner_binding_postgres_" + exception.SqlState);
        }
        catch (NpgsqlException) when (!cancellationToken.IsCancellationRequested)
        {
            return BootstrapDecision(BootstrapOwnerBindingStatus.Unavailable, null, null, null,
                "bootstrap_owner_binding_provider_unavailable");
        }
        catch (DbException) when (!cancellationToken.IsCancellationRequested)
        {
            return BootstrapDecision(BootstrapOwnerBindingStatus.Unavailable, null, null, null,
                "bootstrap_owner_binding_database_unavailable");
        }
        catch (Exception exception) when (!cancellationToken.IsCancellationRequested)
        {
            var typeName = exception.GetType().Name;
            if (string.IsNullOrWhiteSpace(typeName) || typeName.Length > 48 ||
                typeName.Any(character => !char.IsAsciiLetterOrDigit(character)))
                typeName = "unknown";
            return BootstrapDecision(BootstrapOwnerBindingStatus.Unavailable, null, null, null,
                "bootstrap_owner_binding_unexpected_" + typeName.ToLowerInvariant());
        }
    }

    private static bool IsSha256Fingerprint(string? fingerprint)
    {
        if (fingerprint is not { Length: 64 })
            return false;

        foreach (var character in fingerprint)
        {
            if (!Uri.IsHexDigit(character))
                return false;
        }

        return true;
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
