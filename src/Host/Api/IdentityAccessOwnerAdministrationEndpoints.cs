using System.Data;
using MDGsm.Api.Security;
using MDGsm.IdentityAccess.Application;
using MDGsm.IdentityAccess.Contracts;
using MDGsm.IdentityAccess.Domain;
using MDGsm.Organization.Application;
using MDGsm.Organization.Contracts;
using Microsoft.Extensions.Configuration;
using Npgsql;
using NpgsqlTypes;

namespace MDGsm.Api;

/// <summary>
/// Owner-only account and access administration. Every read/write goes through
/// fixed IdentityAccess SECURITY DEFINER functions; the HTTP Runtime never gets
/// direct account, role-assignment or permission-override table DML.
/// </summary>
public static class IdentityAccessOwnerAdministrationEndpoints
{
    public static IEndpointRouteBuilder MapIdentityAccessOwnerAdministration(
        this IEndpointRouteBuilder endpoints)
    {
        ArgumentNullException.ThrowIfNull(endpoints);

        endpoints.MapGet("/api/v1/identity/owner/accounts", ListAccountsAsync);
        endpoints.MapGet("/api/v1/identity/owner/roles", ListRolesAsync);
        endpoints.MapGet("/api/v1/identity/owner/permissions", ListPermissionsAsync);
        endpoints.MapGet(
            "/api/v1/identity/owner/accounts/{accountId:guid}/permission-grants",
            ListAccountGrantsAsync);
        endpoints.MapGet(
            "/api/v1/identity/owner/accounts/{accountId:guid}/organization-access",
            ReadOrganizationAccessAsync);
        endpoints.MapPost(
            "/api/v1/identity/owner/accounts/{accountId:guid}/organization-access/defaults/restore",
            RestoreDefaultOrganizationAccessAsync);
        endpoints.MapPost(
            "/api/v1/identity/owner/accounts/{accountId:guid}/organization-access/branch/grant",
            GrantOrganizationBranchAccessAsync);
        endpoints.MapPost(
            "/api/v1/identity/owner/accounts/{accountId:guid}/organization-access/warehouse/grant",
            GrantOrganizationWarehouseAccessAsync);
        endpoints.MapPost(
            "/api/v1/identity/owner/accounts/{accountId:guid}/organization-access/branch/revoke",
            RevokeOrganizationBranchAccessAsync);
        endpoints.MapPost(
            "/api/v1/identity/owner/accounts/{accountId:guid}/organization-access/warehouse/revoke",
            RevokeOrganizationWarehouseAccessAsync);
        endpoints.MapPost("/api/v1/identity/owner/accounts", CreateAccountAsync);
        endpoints.MapPost("/api/v1/identity/owner/accounts/{accountId:guid}/status", SetAccountEnabledAsync);
        endpoints.MapPost("/api/v1/identity/owner/accounts/{accountId:guid}/password/reset", ResetAccountPasswordAsync);
        endpoints.MapPut("/api/v1/identity/owner/accounts/{accountId:guid}/role", AssignRoleAsync);
        endpoints.MapPut(
            "/api/v1/identity/owner/accounts/{accountId:guid}/permission-grants",
            SetPermissionGrantAsync);
        endpoints.MapPost(
            "/api/v1/identity/owner/accounts/{accountId:guid}/permission-grants/{grantId:guid}/revoke",
            RevokePermissionGrantAsync);
        endpoints.MapPost(
            "/api/v1/identity/owner/accounts/{accountId:guid}/sessions/revoke",
            RevokeSessionsAsync);
        return endpoints;
    }

    private static async Task<IResult> ListAccountsAsync(
        NpgsqlDataSource dataSource,
        IAuthenticatedActorContext actor,
        CancellationToken cancellationToken)
    {
        try
        {
            await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
            await using var command = new NpgsqlCommand(
                "SELECT account_id, login_name, display_name, is_enabled, role_keys, created_at_utc " +
                "FROM identity.owner_list_accounts(@actor, @session, @credential_version);",
                connection);
            AddActor(command, actor);
            await using var reader = await command.ExecuteReaderAsync(cancellationToken);
            var results = new List<OwnerManagedAccount>();
            while (await reader.ReadAsync(cancellationToken))
            {
                results.Add(new OwnerManagedAccount(
                    reader.GetGuid(0),
                    reader.GetString(1),
                    reader.GetString(2),
                    reader.GetBoolean(3),
                    reader.GetString(4),
                    new DateTimeOffset(DateTime.SpecifyKind(reader.GetDateTime(5), DateTimeKind.Utc))));
            }
            return Results.Ok(results);
        }
        catch (PostgresException exception)
        {
            return MapDatabaseFailure(exception);
        }
        catch (NpgsqlException)
        {
            return Results.Json(new { error = "identity_owner_management_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
    }

    private static async Task<IResult> ListRolesAsync(
        NpgsqlDataSource dataSource,
        IAuthenticatedActorContext actor,
        CancellationToken cancellationToken)
    {
        try
        {
            await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
            await using var command = new NpgsqlCommand(
                "SELECT role_key, display_name " +
                "FROM identity.owner_list_assignable_roles(@actor, @session, @credential_version);",
                connection);
            AddActor(command, actor);
            await using var reader = await command.ExecuteReaderAsync(cancellationToken);
            var results = new List<OwnerAssignableRole>();
            while (await reader.ReadAsync(cancellationToken))
                results.Add(new OwnerAssignableRole(reader.GetString(0), reader.GetString(1)));
            return Results.Ok(results);
        }
        catch (PostgresException exception)
        {
            return MapDatabaseFailure(exception);
        }
        catch (NpgsqlException)
        {
            return Results.Json(new { error = "identity_owner_management_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
    }

    private static async Task<IResult> ListPermissionsAsync(
        NpgsqlDataSource dataSource,
        IAuthenticatedActorContext actor,
        CancellationToken cancellationToken)
    {
        try
        {
            await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
            await using var command = new NpgsqlCommand(
                "SELECT permission_key, display_name, risk_level " +
                "FROM identity.owner_list_manageable_permissions(@actor, @session, @credential_version);",
                connection);
            AddActor(command, actor);
            await using var reader = await command.ExecuteReaderAsync(cancellationToken);
            var results = new List<OwnerManageablePermission>();
            while (await reader.ReadAsync(cancellationToken))
                results.Add(new OwnerManageablePermission(
                    reader.GetString(0), reader.GetString(1), reader.GetString(2)));
            return Results.Ok(results);
        }
        catch (PostgresException exception)
        {
            return MapDatabaseFailure(exception);
        }
        catch (NpgsqlException)
        {
            return Results.Json(new { error = "identity_owner_management_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
    }

    private static async Task<IResult> ListAccountGrantsAsync(
        Guid accountId,
        NpgsqlDataSource dataSource,
        IAuthenticatedActorContext actor,
        CancellationToken cancellationToken)
    {
        if (accountId == Guid.Empty)
            return Results.BadRequest(new { error = "account_id_required" });
        try
        {
            await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
            await using var command = new NpgsqlCommand(
                "SELECT account_permission_grant_id, permission_key, effect, scope_kind, scope_id, grant_reason, granted_at_utc " +
                "FROM identity.owner_list_account_permission_grants(@actor, @session, @credential_version, @target);",
                connection);
            AddActor(command, actor);
            command.Parameters.AddWithValue("target", accountId);
            await using var reader = await command.ExecuteReaderAsync(cancellationToken);
            var results = new List<OwnerAccountPermissionGrant>();
            while (await reader.ReadAsync(cancellationToken))
            {
                results.Add(new OwnerAccountPermissionGrant(
                    reader.GetGuid(0),
                    reader.GetString(1),
                    reader.GetString(2),
                    reader.GetString(3),
                    reader.IsDBNull(4) ? null : reader.GetGuid(4),
                    reader.GetString(5),
                    new DateTimeOffset(DateTime.SpecifyKind(reader.GetDateTime(6), DateTimeKind.Utc))));
            }
            return Results.Ok(results);
        }
        catch (PostgresException exception)
        {
            return MapDatabaseFailure(exception);
        }
        catch (NpgsqlException)
        {
            return Results.Json(new { error = "identity_owner_management_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
    }

    private static async Task<IResult> CreateAccountAsync(
        OwnerCreateAccountRequest request,
        NpgsqlDataSource dataSource,
        IAuthenticatedActorContext actor,
        IPasswordHasher passwordHasher,
        IIdentityAccessAuthorizationContract authorization,
        IOrganizationAccountAccessAdministration organizationAccess,
        IConfiguration configuration,
        CancellationToken cancellationToken)
    {
        if (!IsOrganizationAccountAccessRuntimeEnabled(configuration))
            return OrganizationAccountAccessUnavailable();
        if (request is null || string.IsNullOrWhiteSpace(request.DisplayName)
            || request.DisplayName.Trim().Length > 120 || !ReasonIsValid(request.Reason))
            return Results.BadRequest(new { error = "owner_account_payload_invalid" });

        Username username;
        try
        {
            username = Username.Parse(request.Username);
        }
        catch (Exception exception) when (exception is FormatException or ArgumentNullException)
        {
            return Results.BadRequest(new { error = "username_policy_failed" });
        }
        if (!PasswordPolicy.IsValid(request.TemporaryPassword))
            return Results.BadRequest(new { error = "password_policy_failed" });
        if (!RoleCatalog.IsAssignableEmployeeRole(request.RoleKey))
            return Results.BadRequest(new { error = "role_not_assignable" });

        try
        {
            var accountId = AccountId.New().Value;
            var passwordHash = passwordHasher.Hash(request.TemporaryPassword);
            await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
            await using var transaction = await connection.BeginTransactionAsync(cancellationToken);

            // Acquire and retain the current Owner permission/session locks before the
            // IdentityAccess account write, then enter Organization. The Organization
            // service rechecks the same permission on this same transaction.
            var permission = await authorization.EvaluateCurrentPermissionInTransactionAsync(
                "identity.accounts.create", connection, transaction, cancellationToken);
            var owner = await authorization.ResolveCurrentProductOwnerAuthorityAsync(cancellationToken);
            if (permission.Status == PermissionDecisionStatus.Unavailable
                || owner.Status == ProductOwnerAuthorityStatus.Unavailable)
            {
                return Results.Json(new { error = "identity_owner_management_unavailable" },
                    statusCode: StatusCodes.Status503ServiceUnavailable);
            }
            if (!permission.IsAllowed
                || !owner.IsBoundOwner
                || permission.PrincipalAccountId is not { } principalAccountId
                || permission.PrincipalSessionId is not { } principalSessionId
                || owner.PrincipalAccountId != principalAccountId
                || owner.PrincipalSessionId != principalSessionId
                || principalAccountId != actor.AccountId
                || principalSessionId != actor.SessionId)
            {
                return Results.StatusCode(StatusCodes.Status403Forbidden);
            }

            await using var command = new NpgsqlCommand(
                "SELECT identity.owner_create_account(" +
                "@actor, @session, @credential_version, @account, @login, @normalized, " +
                "@password_hash, @password_hash_version, @display_name, @role_key, @reason);",
                connection,
                transaction);
            AddActor(command, actor);
            command.Parameters.AddWithValue("account", accountId);
            command.Parameters.AddWithValue("login", username.DisplayValue);
            command.Parameters.AddWithValue("normalized", username.NormalizedValue);
            command.Parameters.AddWithValue("password_hash", passwordHash);
            command.Parameters.AddWithValue("password_hash_version", passwordHasher.CurrentVersion);
            command.Parameters.AddWithValue("display_name", request.DisplayName.Trim());
            command.Parameters.AddWithValue("role_key", request.RoleKey);
            command.Parameters.AddWithValue("reason", request.Reason.Trim());
            var createdId = await command.ExecuteScalarAsync(cancellationToken);
            if (createdId is not Guid returnedId || returnedId != accountId)
                throw new InvalidDataException("IdentityAccess account creation returned an inconsistent identifier.");

            // This call creates explicit Branch and Warehouse assignments plus immutable
            // Organization History through the same transaction. A failure rolls back the
            // IdentityAccess account and role membership as well.
            await organizationAccess.EnsureDefaultAccessForNewAccountAsync(
                accountId,
                request.Reason.Trim(),
                Guid.CreateVersion7(),
                connection,
                transaction,
                cancellationToken);

            await transaction.CommitAsync(cancellationToken);
            return Results.Created($"/api/v1/identity/owner/accounts/{accountId:D}",
                new OwnerAccountMutationResponse(accountId));
        }
        catch (PostgresException exception)
        {
            return MapDatabaseFailure(exception);
        }
        catch (NpgsqlException)
        {
            return Results.Json(new { error = "identity_owner_management_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
        catch (InvalidDataException)
        {
            return Results.Json(new { error = "identity_owner_management_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
        catch (UnauthorizedAccessException)
        {
            return Results.StatusCode(StatusCodes.Status403Forbidden);
        }
        catch (OrganizationAccountAccessUnavailableException)
        {
            return Results.Json(new { error = "organization_account_default_access_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
        catch (InvalidOperationException)
        {
            return Results.Json(new { error = "organization_account_default_access_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
    }

    private static async Task<IResult> ReadOrganizationAccessAsync(
        Guid accountId,
        NpgsqlDataSource dataSource,
        IAuthenticatedActorContext actor,
        IAccountStore accounts,
        IOrganizationAccountAccessAdministration organizationAccess,
        IConfiguration configuration,
        CancellationToken cancellationToken)
    {
        if (!IsOrganizationAccountAccessRuntimeEnabled(configuration))
            return OrganizationAccountAccessUnavailable();
        if (accountId == Guid.Empty)
            return Results.BadRequest(new { error = "account_id_required" });

        try
        {
            await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
            await using var transaction = await connection.BeginTransactionAsync(cancellationToken);
            var snapshot = await organizationAccess.ReadAsync(
                accountId, connection, transaction, cancellationToken);
            var target = await accounts.FindByIdAsync(AccountId.From(accountId), cancellationToken);
            if (target is null)
                return Results.NotFound(new { error = "identity_owner_target_not_found" });
            await transaction.CommitAsync(cancellationToken);
            return Results.Ok(snapshot);
        }
        catch (PostgresException exception) { return MapDatabaseFailure(exception); }
        catch (UnauthorizedAccessException) { return Results.StatusCode(StatusCodes.Status403Forbidden); }
        catch (NpgsqlException)
        {
            return Results.Json(new { error = "organization_account_access_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
        catch (OrganizationAccountAccessUnavailableException)
        {
            return Results.Json(new { error = "organization_account_access_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
        catch (InvalidOperationException)
        {
            return Results.Json(new { error = "organization_account_access_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
    }

    private static Task<IResult> RestoreDefaultOrganizationAccessAsync(
        Guid accountId,
        OwnerOrganizationAccountAccessChangeRequest request,
        NpgsqlDataSource dataSource,
        IAuthenticatedActorContext actor,
        IAccountStore accounts,
        IOrganizationAccountAccessAdministration organizationAccess,
        IConfiguration configuration,
        CancellationToken cancellationToken) =>
        ChangeOrganizationAccessAsync(
            accountId, request, dataSource, actor, accounts, organizationAccess, configuration,
            requireEnabledTarget: true,
            (target, reason, correlation, connection, transaction, token) =>
                organizationAccess.RestoreDefaultAccessAsync(
                    target, reason, correlation, connection, transaction, token),
            cancellationToken);

    private static Task<IResult> GrantOrganizationBranchAccessAsync(
        Guid accountId,
        OwnerOrganizationBranchAccessGrantRequest request,
        NpgsqlDataSource dataSource,
        IAccountStore accounts,
        IOrganizationAccountAccessAdministration organizationAccess,
        IConfiguration configuration,
        CancellationToken cancellationToken) =>
        ChangeOrganizationAssignmentAsync(
            accountId,
            request?.BranchId ?? Guid.Empty,
            request?.CorrelationId ?? Guid.Empty,
            request?.Reason,
            dataSource,
            accounts,
            organizationAccess,
            configuration,
            (target, resourceId, reason, correlation, connection, transaction, token) =>
                organizationAccess.GrantBranchAccessAsync(
                    target, resourceId, reason, correlation, connection, transaction, token),
            cancellationToken);

    private static Task<IResult> GrantOrganizationWarehouseAccessAsync(
        Guid accountId,
        OwnerOrganizationWarehouseAccessGrantRequest request,
        NpgsqlDataSource dataSource,
        IAccountStore accounts,
        IOrganizationAccountAccessAdministration organizationAccess,
        IConfiguration configuration,
        CancellationToken cancellationToken) =>
        ChangeOrganizationAssignmentAsync(
            accountId,
            request?.WarehouseId ?? Guid.Empty,
            request?.CorrelationId ?? Guid.Empty,
            request?.Reason,
            dataSource,
            accounts,
            organizationAccess,
            configuration,
            (target, resourceId, reason, correlation, connection, transaction, token) =>
                organizationAccess.GrantWarehouseAccessAsync(
                    target, resourceId, reason, correlation, connection, transaction, token),
            cancellationToken);

    private static async Task<IResult> ChangeOrganizationAssignmentAsync(
        Guid accountId,
        Guid resourceId,
        Guid correlationId,
        string? reason,
        NpgsqlDataSource dataSource,
        IAccountStore accounts,
        IOrganizationAccountAccessAdministration organizationAccess,
        IConfiguration configuration,
        Func<Guid, Guid, string, Guid, NpgsqlConnection, NpgsqlTransaction, CancellationToken,
            Task<OrganizationAccountAccessSnapshot>> grant,
        CancellationToken cancellationToken)
    {
        if (!IsOrganizationAccountAccessRuntimeEnabled(configuration))
            return OrganizationAccountAccessUnavailable();
        if (accountId == Guid.Empty || resourceId == Guid.Empty || correlationId == Guid.Empty
            || !ReasonIsValid(reason))
            return Results.BadRequest(new { error = "organization_account_assignment_grant_payload_invalid" });

        try
        {
            await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
            await using var transaction = await connection.BeginTransactionAsync(cancellationToken);
            var snapshot = await grant(
                accountId, resourceId, reason!.Trim(), correlationId, connection, transaction, cancellationToken);

            var target = await accounts.FindByIdAsync(AccountId.From(accountId), cancellationToken);
            if (target is null)
                return Results.NotFound(new { error = "identity_owner_target_not_found" });
            if (!target.IsEnabled)
                return Results.Conflict(new { error = "identity_owner_target_disabled" });

            await transaction.CommitAsync(cancellationToken);
            return Results.Ok(snapshot);
        }
        catch (PostgresException exception) { return MapDatabaseFailure(exception); }
        catch (UnauthorizedAccessException) { return Results.StatusCode(StatusCodes.Status403Forbidden); }
        catch (NpgsqlException)
        {
            return Results.Json(new { error = "organization_account_access_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
        catch (OrganizationAccountAccessUnavailableException)
        {
            return Results.Json(new { error = "organization_account_access_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
        catch (InvalidOperationException)
        {
            return Results.Conflict(new { error = "organization_account_assignment_conflict" });
        }
    }

    private static Task<IResult> RevokeOrganizationBranchAccessAsync(
        Guid accountId,
        OwnerOrganizationAccountAccessChangeRequest request,
        NpgsqlDataSource dataSource,
        IAuthenticatedActorContext actor,
        IAccountStore accounts,
        IOrganizationAccountAccessAdministration organizationAccess,
        IConfiguration configuration,
        CancellationToken cancellationToken) =>
        ChangeOrganizationAccessAsync(
            accountId, request, dataSource, actor, accounts, organizationAccess, configuration,
            requireEnabledTarget: false,
            (target, reason, correlation, connection, transaction, token) =>
                organizationAccess.RevokeBranchAccessAsync(
                    target, reason, correlation, connection, transaction, token),
            cancellationToken);

    private static Task<IResult> RevokeOrganizationWarehouseAccessAsync(
        Guid accountId,
        OwnerOrganizationAccountAccessChangeRequest request,
        NpgsqlDataSource dataSource,
        IAuthenticatedActorContext actor,
        IAccountStore accounts,
        IOrganizationAccountAccessAdministration organizationAccess,
        IConfiguration configuration,
        CancellationToken cancellationToken) =>
        ChangeOrganizationAccessAsync(
            accountId, request, dataSource, actor, accounts, organizationAccess, configuration,
            requireEnabledTarget: false,
            (target, reason, correlation, connection, transaction, token) =>
                organizationAccess.RevokeWarehouseAccessAsync(
                    target, reason, correlation, connection, transaction, token),
            cancellationToken);

    private static async Task<IResult> ChangeOrganizationAccessAsync(
        Guid accountId,
        OwnerOrganizationAccountAccessChangeRequest request,
        NpgsqlDataSource dataSource,
        IAuthenticatedActorContext actor,
        IAccountStore accounts,
        IOrganizationAccountAccessAdministration organizationAccess,
        IConfiguration configuration,
        bool requireEnabledTarget,
        Func<Guid, string, Guid, NpgsqlConnection, NpgsqlTransaction, CancellationToken,
            Task<OrganizationAccountAccessSnapshot>> change,
        CancellationToken cancellationToken)
    {
        if (!IsOrganizationAccountAccessRuntimeEnabled(configuration))
            return OrganizationAccountAccessUnavailable();
        if (accountId == Guid.Empty || request is null
            || request.CorrelationId == Guid.Empty || !ReasonIsValid(request.Reason))
            return Results.BadRequest(new { error = "organization_account_access_payload_invalid" });

        try
        {
            await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
            await using var transaction = await connection.BeginTransactionAsync(cancellationToken);
            var snapshot = await change(
                accountId,
                request.Reason.Trim(),
                request.CorrelationId,
                connection,
                transaction,
                cancellationToken);
            var target = await accounts.FindByIdAsync(AccountId.From(accountId), cancellationToken);
            if (target is null)
                return Results.NotFound(new { error = "identity_owner_target_not_found" });
            if (requireEnabledTarget && !target.IsEnabled)
                return Results.Conflict(new { error = "identity_owner_target_disabled" });
            await transaction.CommitAsync(cancellationToken);
            return Results.Ok(snapshot);
        }
        catch (PostgresException exception) { return MapDatabaseFailure(exception); }
        catch (UnauthorizedAccessException) { return Results.StatusCode(StatusCodes.Status403Forbidden); }
        catch (NpgsqlException)
        {
            return Results.Json(new { error = "organization_account_access_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
        catch (OrganizationAccountAccessUnavailableException)
        {
            return Results.Json(new { error = "organization_account_access_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
        catch (InvalidOperationException)
        {
            return Results.Conflict(new { error = "organization_account_assignment_conflict" });
        }
    }

    private static bool IsOrganizationAccountAccessRuntimeEnabled(IConfiguration configuration) =>
        configuration.GetValue<bool>("Organization:AccountAccessRuntimeEnabled");

    private static IResult OrganizationAccountAccessUnavailable() =>
        Results.Json(new { error = "organization_account_access_runtime_disabled" },
            statusCode: StatusCodes.Status503ServiceUnavailable);

    private static async Task<IResult> AssignRoleAsync(
        Guid accountId,
        OwnerAssignAccountRoleRequest request,
        NpgsqlDataSource dataSource,
        IAuthenticatedActorContext actor,
        CancellationToken cancellationToken)
    {
        if (accountId == Guid.Empty || request.AccountId != accountId
            || !RoleCatalog.IsAssignableEmployeeRole(request.RoleKey)
            || !ReasonIsValid(request.Reason))
            return Results.BadRequest(new { error = "owner_role_assignment_payload_invalid" });
        try
        {
            await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
            await using var command = new NpgsqlCommand(
                "SELECT identity.owner_assign_account_role(" +
                "@actor, @session, @credential_version, @target, @role_key, @reason);",
                connection);
            AddActor(command, actor);
            command.Parameters.AddWithValue("target", accountId);
            command.Parameters.AddWithValue("role_key", request.RoleKey);
            command.Parameters.AddWithValue("reason", request.Reason.Trim());
            var changed = await command.ExecuteScalarAsync(cancellationToken);
            return changed is true
                ? Results.NoContent()
                : Results.StatusCode(StatusCodes.Status403Forbidden);
        }
        catch (PostgresException exception)
        {
            return MapDatabaseFailure(exception);
        }
        catch (NpgsqlException)
        {
            return Results.Json(new { error = "identity_owner_management_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
    }

    private static async Task<IResult> SetPermissionGrantAsync(
        Guid accountId,
        OwnerSetAccountPermissionGrantRequest request,
        NpgsqlDataSource dataSource,
        IAuthenticatedActorContext actor,
        CancellationToken cancellationToken)
    {
        if (accountId == Guid.Empty || request.AccountId != accountId
            || string.IsNullOrWhiteSpace(request.PermissionKey)
            || request.PermissionKey.Length > 160
            || request.Effect is not ("allow" or "deny")
            || request.ScopeKind is not ("global" or "branch" or "warehouse")
            || ((request.ScopeKind is "branch" or "warehouse") != request.ScopeId.HasValue)
            || (request.ScopeId == Guid.Empty)
            || !ReasonIsValid(request.Reason))
            return Results.BadRequest(new { error = "owner_permission_grant_payload_invalid" });

        try
        {
            await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
            await using var command = new NpgsqlCommand(
                "SELECT identity.owner_set_account_permission_grant(" +
                "@actor, @session, @credential_version, @target, @permission, @effect, @scope_kind, @scope_id, @reason);",
                connection);
            AddActor(command, actor);
            command.Parameters.AddWithValue("target", accountId);
            command.Parameters.AddWithValue("permission", request.PermissionKey);
            command.Parameters.AddWithValue("effect", request.Effect);
            command.Parameters.AddWithValue("scope_kind", request.ScopeKind);
            command.Parameters.Add(new NpgsqlParameter("scope_id", NpgsqlDbType.Uuid)
            {
                Value = request.ScopeId is null ? DBNull.Value : request.ScopeId.Value
            });
            command.Parameters.AddWithValue("reason", request.Reason.Trim());
            var result = await command.ExecuteScalarAsync(cancellationToken);
            if (result is not Guid grantId || grantId == Guid.Empty)
                throw new InvalidDataException("IdentityAccess permission grant returned an invalid identifier.");
            return Results.Ok(new OwnerPermissionGrantMutationResponse(grantId));
        }
        catch (PostgresException exception)
        {
            return MapDatabaseFailure(exception);
        }
        catch (NpgsqlException)
        {
            return Results.Json(new { error = "identity_owner_management_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
        catch (InvalidDataException)
        {
            return Results.Json(new { error = "identity_owner_management_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
    }

    private static async Task<IResult> RevokePermissionGrantAsync(
        Guid accountId,
        Guid grantId,
        OwnerRevokeAccountPermissionGrantRequest request,
        NpgsqlDataSource dataSource,
        IAuthenticatedActorContext actor,
        CancellationToken cancellationToken)
    {
        if (accountId == Guid.Empty || grantId == Guid.Empty
            || request.AccountId != accountId || !ReasonIsValid(request.Reason))
            return Results.BadRequest(new { error = "owner_permission_revoke_payload_invalid" });
        try
        {
            await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
            await using var command = new NpgsqlCommand(
                "SELECT identity.owner_revoke_account_permission_grant(" +
                "@actor, @session, @credential_version, @target, @grant, @reason);",
                connection);
            AddActor(command, actor);
            command.Parameters.AddWithValue("target", accountId);
            command.Parameters.AddWithValue("grant", grantId);
            command.Parameters.AddWithValue("reason", request.Reason.Trim());
            var revoked = await command.ExecuteScalarAsync(cancellationToken);
            return revoked is true
                ? Results.NoContent()
                : Results.NotFound();
        }
        catch (PostgresException exception)
        {
            return MapDatabaseFailure(exception);
        }
        catch (NpgsqlException)
        {
            return Results.Json(new { error = "identity_owner_management_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
    }

    private static async Task<IResult> RevokeSessionsAsync(
        Guid accountId,
        OwnerRevokeAccountSessionsRequest request,
        NpgsqlDataSource dataSource,
        IAuthenticatedActorContext actor,
        CancellationToken cancellationToken)
    {
        if (accountId == Guid.Empty || request.AccountId != accountId || !ReasonIsValid(request.Reason))
            return Results.BadRequest(new { error = "owner_session_revoke_payload_invalid" });
        try
        {
            await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
            await using var command = new NpgsqlCommand(
                "SELECT identity.owner_revoke_account_sessions(" +
                "@actor, @session, @credential_version, @target, @reason);",
                connection);
            AddActor(command, actor);
            command.Parameters.AddWithValue("target", accountId);
            command.Parameters.AddWithValue("reason", request.Reason.Trim());
            var revoked = await command.ExecuteScalarAsync(cancellationToken);
            if (revoked is int count)
                return Results.Ok(new OwnerSessionRevocationResponse(count));
            if (revoked is long longCount)
                return Results.Ok(new OwnerSessionRevocationResponse(checked((int)longCount)));
            return Results.StatusCode(StatusCodes.Status503ServiceUnavailable);
        }
        catch (PostgresException exception)
        {
            return MapDatabaseFailure(exception);
        }
        catch (NpgsqlException)
        {
            return Results.Json(new { error = "identity_owner_management_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
    }

    private static async Task<IResult> SetAccountEnabledAsync(
        Guid accountId,
        OwnerSetAccountEnabledRequest request,
        NpgsqlDataSource dataSource,
        IAuthenticatedActorContext actor,
        CancellationToken cancellationToken)
    {
        if (accountId == Guid.Empty || request.AccountId != accountId || !ReasonIsValid(request.Reason))
            return Results.BadRequest(new { error = "owner_account_status_payload_invalid" });

        try
        {
            await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
            await using var command = new NpgsqlCommand(
                "SELECT identity.owner_set_account_enabled(" +
                "@actor, @session, @credential_version, @target, @is_enabled, @reason);",
                connection);
            AddActor(command, actor);
            command.Parameters.AddWithValue("target", accountId);
            command.Parameters.AddWithValue("is_enabled", request.IsEnabled);
            command.Parameters.AddWithValue("reason", request.Reason.Trim());
            var changed = await command.ExecuteScalarAsync(cancellationToken);
            return changed is true
                ? Results.NoContent()
                : Results.StatusCode(StatusCodes.Status403Forbidden);
        }
        catch (PostgresException exception)
        {
            return MapDatabaseFailure(exception);
        }
        catch (NpgsqlException)
        {
            return Results.Json(new { error = "identity_owner_management_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
    }

    private static async Task<IResult> ResetAccountPasswordAsync(
        Guid accountId,
        OwnerResetAccountPasswordRequest request,
        NpgsqlDataSource dataSource,
        IAuthenticatedActorContext actor,
        IPasswordHasher passwordHasher,
        CancellationToken cancellationToken)
    {
        if (accountId == Guid.Empty || request.AccountId != accountId || !ReasonIsValid(request.Reason))
            return Results.BadRequest(new { error = "owner_password_reset_payload_invalid" });
        if (!PasswordPolicy.IsValid(request.TemporaryPassword))
            return Results.BadRequest(new { error = "password_policy_failed" });

        try
        {
            var passwordHash = passwordHasher.Hash(request.TemporaryPassword);
            await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
            await using var command = new NpgsqlCommand(
                "SELECT identity.owner_reset_account_password(" +
                "@actor, @session, @credential_version, @target, @password_hash, @password_hash_version, @reason);",
                connection);
            AddActor(command, actor);
            command.Parameters.AddWithValue("target", accountId);
            command.Parameters.AddWithValue("password_hash", passwordHash);
            command.Parameters.AddWithValue("password_hash_version", passwordHasher.CurrentVersion);
            command.Parameters.AddWithValue("reason", request.Reason.Trim());
            var reset = await command.ExecuteScalarAsync(cancellationToken);
            return reset is true
                ? Results.NoContent()
                : Results.StatusCode(StatusCodes.Status403Forbidden);
        }
        catch (PostgresException exception)
        {
            return MapDatabaseFailure(exception);
        }
        catch (NpgsqlException)
        {
            return Results.Json(new { error = "identity_owner_management_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
        catch (InvalidOperationException)
        {
            return Results.Json(new { error = "identity_owner_password_reset_unavailable" },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }
    }

    private static void AddActor(NpgsqlCommand command, IAuthenticatedActorContext actor)
    {
        command.Parameters.AddWithValue("actor", actor.AccountId);
        command.Parameters.AddWithValue("session", actor.SessionId);
        command.Parameters.AddWithValue("credential_version", actor.CredentialVersion);
    }

    private static bool ReasonIsValid(string? reason) =>
        reason is not null && reason.Trim().Length is >= 3 and <= 500;

    private static IResult MapDatabaseFailure(PostgresException exception)
    {
        var status = exception.SqlState switch
        {
            "42501" => StatusCodes.Status403Forbidden,
            "P0002" => StatusCodes.Status404NotFound,
            "23505" => StatusCodes.Status409Conflict,
            "22023" or "23514" => StatusCodes.Status400BadRequest,
            _ => StatusCodes.Status503ServiceUnavailable
        };
        var code = status switch
        {
            StatusCodes.Status403Forbidden => "identity_owner_action_denied",
            StatusCodes.Status404NotFound => "identity_owner_target_not_found",
            StatusCodes.Status409Conflict => "identity_owner_conflict",
            StatusCodes.Status400BadRequest => "identity_owner_payload_rejected",
            _ => "identity_owner_management_unavailable"
        };
        return Results.Json(new { error = code }, statusCode: status);
    }

    public sealed record OwnerOrganizationAccountAccessChangeRequest(Guid CorrelationId, string Reason);
    public sealed record OwnerOrganizationBranchAccessGrantRequest(Guid BranchId, Guid CorrelationId, string Reason);
    public sealed record OwnerOrganizationWarehouseAccessGrantRequest(Guid WarehouseId, Guid CorrelationId, string Reason);
}
