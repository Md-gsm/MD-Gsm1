using System;
using System.Collections.Generic;
using System.Buffers.Binary;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.Organization.Application;
using MDGsm.Organization.Contracts;
using MDGsm.Organization.Domain;
using Npgsql;
using NpgsqlTypes;

namespace MDGsm.Organization.Infrastructure;

/// <summary>
/// PostgreSQL implementation of the bounded first-run Organization command.
/// The caller supplies only an opaque, server-minted local-continuation proof;
/// Owner identity and the one-shot BOOTSTRAP_ONLY capability are verified on
/// the exact transaction that writes the masters, two assignments, history
/// and final immutable receipt. This adapter is not registered in the API host.
/// </summary>
public sealed class PostgresFirstRunOrganizationBootstrapService : IFirstRunOrganizationBootstrapService
{
    private const string LockNamespace = "MDGSM.ORGANIZATION.FIRST_RUN.ORGANIZATION_CREATED|v2|";
    private const string InitialAssignmentReason = "Initial first-run Organization bootstrap";
    private readonly IOrganizationUnitOfWork _unitOfWork;
    private readonly IOrganizationHistoryWriter _history;
    private readonly IOrganizationFirstRunBootstrapAuthorization _bootstrapAuthorization;
    private readonly IOrganizationFirstRunAuditOutbox _firstRunAuditOutbox;
    private readonly NpgsqlDataSource _dataSource;

    public PostgresFirstRunOrganizationBootstrapService(
        IOrganizationUnitOfWork unitOfWork,
        IOrganizationHistoryWriter history,
        IOrganizationFirstRunBootstrapAuthorization bootstrapAuthorization,
        IOrganizationFirstRunAuditOutbox firstRunAuditOutbox,
        NpgsqlDataSource dataSource)
    {
        _unitOfWork = unitOfWork ?? throw new ArgumentNullException(nameof(unitOfWork));
        _history = history ?? throw new ArgumentNullException(nameof(history));
        _bootstrapAuthorization = bootstrapAuthorization ?? throw new ArgumentNullException(nameof(bootstrapAuthorization));
        _firstRunAuditOutbox = firstRunAuditOutbox ?? throw new ArgumentNullException(nameof(firstRunAuditOutbox));
        _dataSource = dataSource ?? throw new ArgumentNullException(nameof(dataSource));
    }

    public async ValueTask<FirstRunOrganizationResult> ExecuteAsync(
        OrganizationCommand<CreateFirstRunOrganizationCommand> command,
        MDGsm.Setup.Contracts.InitialSetupLocalContinuationProof localContinuationProof,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(command);
        ArgumentNullException.ThrowIfNull(localContinuationProof);
        var payload = command.Payload;
        var proof = localContinuationProof;

        try
        {
            payload.ValidateRequestContext(command.Context);
            ValidateTrustedContext(command, proof);
        }
        catch (Exception exception) when (exception is ArgumentException or InvalidOperationException)
        {
            return FirstRunOrganizationResult.Failure(
                FirstRunOrganizationOutcome.RecoveryRequired,
                "organization_first_run_context_invalid");
        }

        var ownerAccountId = proof.AccountId;
        var fingerprint = payload.ComputePayloadFingerprint(ownerAccountId);
        var commitAttempted = false;

        try
        {
            await using (var transaction = await _unitOfWork.BeginAsync(cancellationToken))
            {
                var postgres = PostgresOrganizationTransactionGuard.Require(transaction);
                await AcquireInstallationLockAsync(
                    postgres.Connection, postgres.Transaction, payload.InstallationId, cancellationToken);

                // Installation-wide reconciliation precedes any new resource write.
                // Exact replay is read-only and consumes this fresh local proof.
                var existing = await ReadReceiptAsync(
                    postgres.Connection, postgres.Transaction, payload.InstallationId, cancellationToken);
                if (existing is not null)
                {
                    if (!proof.TryConsume())
                        return FirstRunOrganizationResult.Failure(
                            FirstRunOrganizationOutcome.RecoveryRequired,
                            "organization_local_continuation_reused");
                    return FirstRunOrganizationResult.ReconcileCommittedReceipt(
                        payload, ownerAccountId, existing);
                }

                if (await HasOrganizationRootAsync(
                        postgres.Connection, postgres.Transaction, payload.InstallationId, cancellationToken))
                {
                    _ = proof.TryConsume();
                    return FirstRunOrganizationResult.Failure(
                        FirstRunOrganizationOutcome.RecoveryRequired,
                        "organization_root_exists_without_first_run_receipt");
                }

                var request = new OrganizationFirstRunBootstrapAuthorizationRequest(
                    payload.InstallationId,
                    payload.SetupOperationId,
                    payload.StepCode,
                    payload.ContractVersion,
                    FirstRunOrganizationBootstrapValues.BootstrapPermissionKey,
                    FirstRunOrganizationBootstrapValues.AuthorizationMode,
                    fingerprint);

                // IdentityAccess checks the immutable installation binding, enabled
                // Owner account, exact O-46 Claim receipt and consumed Challenge on
                // this same connection/transaction, then mints a one-use capability.
                var authorized = await _bootstrapAuthorization.AuthorizeAndConsumeAsync(
                    request, proof, postgres.Connection, postgres.Transaction, cancellationToken);

                if (!authorized)
                {
                    return FirstRunOrganizationResult.Failure(
                        FirstRunOrganizationOutcome.RecoveryRequired,
                        "organization_bootstrap_owner_binding_or_one_shot_authorization_failed");
                }

                var createdAtUtc = await GetDatabaseUtcNowAsync(
                    postgres.Connection, postgres.Transaction, cancellationToken);
                var organizationId = Guid.CreateVersion7();
                var organizationUnitId = Guid.CreateVersion7();
                var branchId = Guid.CreateVersion7();
                var warehouseId = Guid.CreateVersion7();
                var branchAssignmentId = Guid.CreateVersion7();
                var warehouseAssignmentId = Guid.CreateVersion7();
                var receiptId = Guid.CreateVersion7();

                var organization = MDGsm.Organization.Domain.Organization.Create(
                    OrganizationId.From(organizationId),
                    OrganizationStatus.Create("ACTIVE"));
                var shopUnit = OrganizationUnit.Create(
                    OrganizationUnitId.From(organizationUnitId),
                    BusinessCode.Create(FirstRunOrganizationBootstrapValues.ShopOrganizationUnitCode),
                    payload.Organization.ShopDisplayName,
                    OrganizationUnitStatus.Create("ACTIVE"));
                var branch = Branch.Create(
                    BranchId.From(branchId),
                    BusinessCode.Create(FirstRunOrganizationBootstrapValues.MainBranchCode),
                    FirstRunOrganizationBootstrapValues.MainBranchName);
                var warehouse = Warehouse.Create(
                    WarehouseId.From(warehouseId),
                    BusinessCode.Create(FirstRunOrganizationBootstrapValues.DefaultWarehouseCode),
                    FirstRunOrganizationBootstrapValues.DefaultWarehouseName,
                    branch);
                var owner = AccountReference.From(ownerAccountId);
                var branchAssignment = AccountBranchAssignment.Create(
                    AccountBranchAssignmentId.From(branchAssignmentId), owner, branch);
                var warehouseAssignment = AccountWarehouseAssignment.Create(
                    AccountWarehouseAssignmentId.From(warehouseAssignmentId), owner, warehouse, branch);

                await InsertOrganizationAsync(
                    postgres.Connection, postgres.Transaction, organization, payload.InstallationId,
                    ownerAccountId, createdAtUtc, cancellationToken);
                await InsertOrganizationUnitAsync(
                    postgres.Connection, postgres.Transaction, shopUnit, organizationId,
                    ownerAccountId, createdAtUtc, cancellationToken);
                await InsertBranchAsync(
                    postgres.Connection, postgres.Transaction, branch, organizationId,
                    ownerAccountId, createdAtUtc, cancellationToken);
                await InsertWarehouseAsync(
                    postgres.Connection, postgres.Transaction, warehouse, organizationId,
                    ownerAccountId, createdAtUtc, cancellationToken);
                await InsertBranchAssignmentAsync(
                    postgres.Connection, postgres.Transaction, branchAssignment,
                    ownerAccountId, InitialAssignmentReason, payload.SetupOperationId,
                    createdAtUtc, cancellationToken);
                await InsertWarehouseAssignmentAsync(
                    postgres.Connection, postgres.Transaction, warehouseAssignment,
                    ownerAccountId, InitialAssignmentReason, payload.SetupOperationId,
                    createdAtUtc, cancellationToken);

                var initialHistory = await AppendInitialHistoryAsync(
                    transaction, command, organization, shopUnit, branch, warehouse,
                    branchAssignment, warehouseAssignment, ownerAccountId,
                    createdAtUtc, cancellationToken);

                // All six source-local audit intents and their initial delivery rows are
                // part of this exact transaction; no remote delivery occurs here.
                await _firstRunAuditOutbox.EnqueueAsync(
                    postgres.Connection, postgres.Transaction, initialHistory, cancellationToken);

                // The receipt is deliberately the final INSERT in this transaction.
                var receipt = await InsertReceiptAsync(
                    postgres.Connection, postgres.Transaction, receiptId, payload,
                    organizationId, organizationUnitId, branchId, warehouseId,
                    ownerAccountId, branchAssignmentId, warehouseAssignmentId,
                    fingerprint, cancellationToken);

                commitAttempted = true;
                await transaction.CommitAsync(cancellationToken);
                return FirstRunOrganizationResult.Success(
                    payload, ownerAccountId, FirstRunOrganizationOutcome.Created, receipt);
            }
        }
        catch (OperationCanceledException) when (!commitAttempted)
        {
            throw;
        }
        catch (Exception) when (commitAttempted)
        {
            return await ReconcileAfterUnknownCommitAsync(
                payload, ownerAccountId, CancellationToken.None);
        }
        catch (Exception exception)
        {
            // Keep the response PII-free and provider-neutral while preserving a
            // bounded diagnostic class for CI and operational evidence. Never
            // return raw SQL, connection strings or exception messages.
            var reasonCode = exception switch
            {
                PostgresException postgres =>
                    "organization_first_run_postgres_write_unavailable_" + postgres.SqlState,
                NpgsqlException =>
                    "organization_first_run_postgres_write_unavailable_provider",
                InvalidOperationException =>
                    "organization_first_run_postgres_write_unavailable_invalid_operation",
                TimeoutException =>
                    "organization_first_run_postgres_write_unavailable_timeout",
                _ =>
                    "organization_first_run_postgres_write_unavailable_unexpected_" +
                    SanitizeExceptionType(exception.GetType().Name)
            };
            return FirstRunOrganizationResult.Failure(
                FirstRunOrganizationOutcome.Unavailable,
                reasonCode);
        }
    }

    public async ValueTask<FirstRunOrganizationReceipt?> ReadCommittedReceiptAsync(
        Guid installationId,
        CancellationToken cancellationToken)
    {
        if (installationId == Guid.Empty)
            throw new ArgumentException("InstallationId is required.", nameof(installationId));

        await using var connection = await _dataSource.OpenConnectionAsync(cancellationToken);
        return await ReadReceiptAsync(connection, null, installationId, cancellationToken);
    }

    private async ValueTask<FirstRunOrganizationResult> ReconcileAfterUnknownCommitAsync(
        CreateFirstRunOrganizationCommand command,
        Guid ownerAccountId,
        CancellationToken cancellationToken)
    {
        try
        {
            await using var transaction = await _unitOfWork.BeginAsync(cancellationToken);
            var postgres = PostgresOrganizationTransactionGuard.Require(transaction);
            await AcquireInstallationLockAsync(
                postgres.Connection, postgres.Transaction, command.InstallationId, cancellationToken);

            var existing = await ReadReceiptAsync(
                postgres.Connection, postgres.Transaction, command.InstallationId, cancellationToken);
            if (existing is not null)
                return FirstRunOrganizationResult.ReconcileCommittedReceipt(
                    command, ownerAccountId, existing);

            if (await HasOrganizationRootAsync(
                    postgres.Connection, postgres.Transaction, command.InstallationId, cancellationToken))
            {
                return FirstRunOrganizationResult.Failure(
                    FirstRunOrganizationOutcome.RecoveryRequired,
                    "organization_unknown_commit_root_without_receipt");
            }

            return FirstRunOrganizationResult.Failure(
                FirstRunOrganizationOutcome.RecoveryRequired,
                "organization_unknown_commit_not_proven");
        }
        catch (Exception)
        {
            return FirstRunOrganizationResult.Failure(
                FirstRunOrganizationOutcome.RecoveryRequired,
                "organization_unknown_commit_receipt_unavailable");
        }
    }

    private static string SanitizeExceptionType(string value)
    {
        if (string.IsNullOrWhiteSpace(value) || value.Length > 48 ||
            value.Any(character => !char.IsAsciiLetterOrDigit(character)))
            return "unknown";
        return value.ToLowerInvariant();
    }

    private static void ValidateTrustedContext(
        OrganizationCommand<CreateFirstRunOrganizationCommand> command,
        MDGsm.Setup.Contracts.InitialSetupLocalContinuationProof proof)
    {
        if (proof.InstallationId != command.Payload.InstallationId ||
            proof.SetupOperationId != command.Payload.SetupOperationId ||
            proof.AccountId == Guid.Empty ||
            proof.OwnerReceiptId != command.Payload.SetupOperationId ||
            proof.CurrentServiceInstanceId == Guid.Empty ||
            !StringComparer.Ordinal.Equals(
                proof.BindingContractVersion,
                MDGsm.Setup.Contracts.InitialSetupLocalContinuationContractVersion.Current) ||
            command.Context.Actor.Value != proof.AccountId ||
            command.Context.CorrelationId != command.Payload.SetupOperationId)
        {
            throw new InvalidOperationException(
                "First-run command context is not bound to the exact authenticated local Owner continuation.");
        }
    }

    private static async ValueTask AcquireInstallationLockAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        Guid installationId,
        CancellationToken cancellationToken)
    {
        var canonical = LockNamespace + installationId.ToString("D").ToLowerInvariant();
        var digest = SHA256.HashData(Encoding.UTF8.GetBytes(canonical));
        var lockKey = BinaryPrimitives.ReadInt64BigEndian(digest);
        CryptographicOperations.ZeroMemory(digest);
        await using var command = new NpgsqlCommand(
            "SELECT pg_advisory_xact_lock(@lock_key);", connection, transaction);
        command.Parameters.Add("lock_key", NpgsqlDbType.Bigint).Value = lockKey;
        await command.ExecuteScalarAsync(cancellationToken);
    }

    private static async ValueTask<bool> HasOrganizationRootAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        Guid installationId,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            SELECT EXISTS (
                SELECT 1 FROM organization.organizations WHERE installation_id = @installation_id
            );
            """, connection, transaction);
        command.Parameters.Add("installation_id", NpgsqlDbType.Uuid).Value = installationId;
        return (bool)(await command.ExecuteScalarAsync(cancellationToken) ?? false);
    }

    private static async ValueTask<DateTimeOffset> GetDatabaseUtcNowAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand(
            "SELECT clock_timestamp();", connection, transaction);
        var value = (DateTime)(await command.ExecuteScalarAsync(cancellationToken)
            ?? throw new InvalidOperationException("PostgreSQL did not return clock_timestamp()."));
        return new DateTimeOffset(DateTime.SpecifyKind(value, DateTimeKind.Utc));
    }

    private static async ValueTask InsertOrganizationAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        MDGsm.Organization.Domain.Organization organization,
        Guid installationId,
        Guid ownerAccountId,
        DateTimeOffset now,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            INSERT INTO organization.organizations
                (organization_id, installation_id, status_code, row_version,
                 created_at_utc, created_by_account_id, updated_at_utc, updated_by_account_id)
            VALUES (@id, @installation, @status, 1, @created, @actor, @updated, @updated_by);
            """, connection, transaction);
        command.Parameters.Add("id", NpgsqlDbType.Uuid).Value = organization.Id.Value;
        command.Parameters.Add("installation", NpgsqlDbType.Uuid).Value = installationId;
        command.Parameters.Add("status", NpgsqlDbType.Text).Value = organization.Status.Code;
        AddAuditParameters(command, ownerAccountId, now);
        await command.ExecuteNonQueryAsync(cancellationToken);
    }

    private static async ValueTask InsertOrganizationUnitAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        OrganizationUnit unit,
        Guid organizationId,
        Guid ownerAccountId,
        DateTimeOffset now,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            INSERT INTO organization.organization_units
                (organization_unit_id, organization_id, parent_organization_unit_id,
                 unit_code, unit_name, status_code, row_version,
                 created_at_utc, created_by_account_id, updated_at_utc, updated_by_account_id)
            VALUES (@id, @organization, @parent, @code, @name, @status, 1,
                    @created, @actor, @updated, @updated_by);
            """, connection, transaction);
        command.Parameters.Add("id", NpgsqlDbType.Uuid).Value = unit.Id.Value;
        command.Parameters.Add("organization", NpgsqlDbType.Uuid).Value = organizationId;
        command.Parameters.Add("parent", NpgsqlDbType.Uuid).Value =
            unit.ParentOrganizationUnitId is { } parent ? (object)parent.Value : DBNull.Value;
        command.Parameters.Add("code", NpgsqlDbType.Text).Value = unit.UnitCode.Value;
        command.Parameters.Add("name", NpgsqlDbType.Text).Value = unit.UnitName;
        command.Parameters.Add("status", NpgsqlDbType.Text).Value = unit.Status.Code;
        AddAuditParameters(command, ownerAccountId, now);
        await command.ExecuteNonQueryAsync(cancellationToken);
    }

    private static async ValueTask InsertBranchAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        Branch branch,
        Guid organizationId,
        Guid ownerAccountId,
        DateTimeOffset now,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            INSERT INTO organization.branches
                (branch_id, organization_id, branch_code, branch_name, lifecycle_state, row_version,
                 created_at_utc, created_by_account_id, updated_at_utc, updated_by_account_id)
            VALUES (@id, @organization, @code, @name, @state, 1,
                    @created, @actor, @updated, @updated_by);
            """, connection, transaction);
        command.Parameters.Add("id", NpgsqlDbType.Uuid).Value = branch.Id.Value;
        command.Parameters.Add("organization", NpgsqlDbType.Uuid).Value = organizationId;
        command.Parameters.Add("code", NpgsqlDbType.Text).Value = branch.Code.Value;
        command.Parameters.Add("name", NpgsqlDbType.Text).Value = branch.Name;
        command.Parameters.Add("state", NpgsqlDbType.Text).Value = branch.Status.ToString().ToUpperInvariant();
        AddAuditParameters(command, ownerAccountId, now);
        await command.ExecuteNonQueryAsync(cancellationToken);
    }

    private static async ValueTask InsertWarehouseAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        Warehouse warehouse,
        Guid organizationId,
        Guid ownerAccountId,
        DateTimeOffset now,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            INSERT INTO organization.warehouses
                (warehouse_id, organization_id, branch_id, warehouse_code, warehouse_name,
                 lifecycle_state, row_version, created_at_utc, created_by_account_id,
                 updated_at_utc, updated_by_account_id)
            VALUES (@id, @organization, @branch, @code, @name, @state, 1,
                    @created, @actor, @updated, @updated_by);
            """, connection, transaction);
        command.Parameters.Add("id", NpgsqlDbType.Uuid).Value = warehouse.Id.Value;
        command.Parameters.Add("organization", NpgsqlDbType.Uuid).Value = organizationId;
        command.Parameters.Add("branch", NpgsqlDbType.Uuid).Value = warehouse.BranchId.Value;
        command.Parameters.Add("code", NpgsqlDbType.Text).Value = warehouse.Code.Value;
        command.Parameters.Add("name", NpgsqlDbType.Text).Value = warehouse.Name;
        command.Parameters.Add("state", NpgsqlDbType.Text).Value = warehouse.Status.ToString().ToUpperInvariant();
        AddAuditParameters(command, ownerAccountId, now);
        await command.ExecuteNonQueryAsync(cancellationToken);
    }

    private static async ValueTask InsertBranchAssignmentAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        AccountBranchAssignment assignment,
        Guid ownerAccountId,
        string assignmentReason,
        Guid correlationId,
        DateTimeOffset now,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            INSERT INTO organization.account_branch_assignments
                (assignment_id, account_id, branch_id, lifecycle_state, row_version,
                 assigned_at_utc, assigned_by_account_id, assignment_reason, correlation_id,
                 revoked_at_utc, revoked_by_account_id, revocation_reason)
            VALUES (@id, @account, @branch, @state, 1, @assigned, @actor, @reason, @correlation,
                    NULL, NULL, NULL);
            """, connection, transaction);
        command.Parameters.Add("id", NpgsqlDbType.Uuid).Value = assignment.Id.Value;
        command.Parameters.Add("account", NpgsqlDbType.Uuid).Value = assignment.Account.Value;
        command.Parameters.Add("branch", NpgsqlDbType.Uuid).Value = assignment.BranchId.Value;
        command.Parameters.Add("state", NpgsqlDbType.Text).Value = assignment.Status.ToString().ToUpperInvariant();
        command.Parameters.Add("assigned", NpgsqlDbType.TimestampTz).Value = now;
        command.Parameters.Add("actor", NpgsqlDbType.Uuid).Value = ownerAccountId;
        command.Parameters.Add("reason", NpgsqlDbType.Text).Value = assignmentReason;
        command.Parameters.Add("correlation", NpgsqlDbType.Uuid).Value = correlationId;
        await command.ExecuteNonQueryAsync(cancellationToken);
    }

    private static async ValueTask InsertWarehouseAssignmentAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        AccountWarehouseAssignment assignment,
        Guid ownerAccountId,
        string assignmentReason,
        Guid correlationId,
        DateTimeOffset now,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            INSERT INTO organization.account_warehouse_assignments
                (assignment_id, account_id, warehouse_id, lifecycle_state, row_version,
                 assigned_at_utc, assigned_by_account_id, assignment_reason, correlation_id,
                 revoked_at_utc, revoked_by_account_id, revocation_reason)
            VALUES (@id, @account, @warehouse, @state, 1, @assigned, @actor, @reason, @correlation,
                    NULL, NULL, NULL);
            """, connection, transaction);
        command.Parameters.Add("id", NpgsqlDbType.Uuid).Value = assignment.Id.Value;
        command.Parameters.Add("account", NpgsqlDbType.Uuid).Value = assignment.Account.Value;
        command.Parameters.Add("warehouse", NpgsqlDbType.Uuid).Value = assignment.WarehouseId.Value;
        command.Parameters.Add("state", NpgsqlDbType.Text).Value = assignment.Status.ToString().ToUpperInvariant();
        command.Parameters.Add("assigned", NpgsqlDbType.TimestampTz).Value = now;
        command.Parameters.Add("actor", NpgsqlDbType.Uuid).Value = ownerAccountId;
        command.Parameters.Add("reason", NpgsqlDbType.Text).Value = assignmentReason;
        command.Parameters.Add("correlation", NpgsqlDbType.Uuid).Value = correlationId;
        await command.ExecuteNonQueryAsync(cancellationToken);
    }

    private async ValueTask<IReadOnlyList<OrganizationHistoryRecord>> AppendInitialHistoryAsync(
        IOrganizationTransaction transaction,
        OrganizationCommand<CreateFirstRunOrganizationCommand> command,
        MDGsm.Organization.Domain.Organization organization,
        OrganizationUnit unit,
        Branch branch,
        Warehouse warehouse,
        AccountBranchAssignment branchAssignment,
        AccountWarehouseAssignment warehouseAssignment,
        Guid ownerAccountId,
        DateTimeOffset occurredAtUtc,
        CancellationToken cancellationToken)
    {
        var actor = AccountReference.From(ownerAccountId);
        var reason = InitialAssignmentReason;
        var correlation = command.Payload.SetupOperationId;
        var key = command.Payload.IdempotencyKey;
        var effectiveAtUtc = command.Context.RequestedAtUtc;
        var records = new List<OrganizationHistoryRecord>(6);

        async ValueTask AppendAsync(OrganizationHistoryRecord record)
        {
            records.Add(record);
            await _history.AppendAsync(record, transaction, cancellationToken);
        }

        await AppendAsync(HistoryRecord(
            actor, null, OrganizationHistoryApprovalMode.NotRequired,
            new OrganizationResourceReference(OrganizationResourceKind.Organization, organization.Id.Value),
            "organization.first.run.created", reason, occurredAtUtc, effectiveAtUtc, key + ":organization", correlation,
            OrganizationHistoryChange.Create(OrganizationHistoryField.StatusCode, null, organization.Status.Code)));

        await AppendAsync(HistoryRecord(
            actor, null, OrganizationHistoryApprovalMode.NotRequired,
            new OrganizationResourceReference(OrganizationResourceKind.OrganizationUnit, unit.Id.Value),
            "organization.unit.first.run.created", reason, occurredAtUtc, effectiveAtUtc, key + ":unit", correlation,
            OrganizationHistoryChange.Create(OrganizationHistoryField.BusinessCode, null, unit.UnitCode.Value),
            OrganizationHistoryChange.Create(OrganizationHistoryField.Name, null, unit.UnitName),
            OrganizationHistoryChange.Create(OrganizationHistoryField.StatusCode, null, unit.Status.Code)));

        await AppendAsync(HistoryRecord(
            actor, null, OrganizationHistoryApprovalMode.NotRequired,
            new OrganizationResourceReference(OrganizationResourceKind.Branch, branch.Id.Value),
            "organization.branch.first.run.created", reason, occurredAtUtc, effectiveAtUtc, key + ":branch", correlation,
            OrganizationHistoryChange.Create(OrganizationHistoryField.BusinessCode, null, branch.Code.Value),
            OrganizationHistoryChange.Create(OrganizationHistoryField.Name, null, branch.Name),
            OrganizationHistoryChange.Create(OrganizationHistoryField.StatusCode, null, branch.Status.ToString().ToUpperInvariant())));

        await AppendAsync(HistoryRecord(
            actor, null, OrganizationHistoryApprovalMode.NotRequired,
            new OrganizationResourceReference(OrganizationResourceKind.Warehouse, warehouse.Id.Value),
            "organization.warehouse.first.run.created", reason, occurredAtUtc, effectiveAtUtc, key + ":warehouse", correlation,
            OrganizationHistoryChange.Create(OrganizationHistoryField.BusinessCode, null, warehouse.Code.Value),
            OrganizationHistoryChange.Create(OrganizationHistoryField.Name, null, warehouse.Name),
            OrganizationHistoryChange.Create(OrganizationHistoryField.BranchId, null, warehouse.BranchId.Value.ToString("D")),
            OrganizationHistoryChange.Create(OrganizationHistoryField.StatusCode, null, warehouse.Status.ToString().ToUpperInvariant())));

        await AppendAsync(HistoryRecord(
            actor, actor, OrganizationHistoryApprovalMode.ProductOwnerDirect,
            new OrganizationResourceReference(OrganizationResourceKind.AccountBranchAssignment, branchAssignment.Id.Value),
            "organization.assignment.branch.first.run.created", reason, occurredAtUtc, effectiveAtUtc,
            key + ":branch-assignment", correlation,
            OrganizationHistoryChange.Create(OrganizationHistoryField.AccountReference, null, ownerAccountId.ToString("D")),
            OrganizationHistoryChange.Create(OrganizationHistoryField.AssignmentStatus, null, branchAssignment.Status.ToString().ToUpperInvariant())));

        await AppendAsync(HistoryRecord(
            actor, actor, OrganizationHistoryApprovalMode.ProductOwnerDirect,
            new OrganizationResourceReference(OrganizationResourceKind.AccountWarehouseAssignment, warehouseAssignment.Id.Value),
            "organization.assignment.warehouse.first.run.created", reason, occurredAtUtc, effectiveAtUtc,
            key + ":warehouse-assignment", correlation,
            OrganizationHistoryChange.Create(OrganizationHistoryField.AccountReference, null, ownerAccountId.ToString("D")),
            OrganizationHistoryChange.Create(OrganizationHistoryField.AssignmentStatus, null, warehouseAssignment.Status.ToString().ToUpperInvariant())));
        return records;
    }

    private static OrganizationHistoryRecord HistoryRecord(
        AccountReference actor,
        AccountReference? subject,
        OrganizationHistoryApprovalMode approvalMode,
        OrganizationResourceReference resource,
        string operationCode,
        string reason,
        DateTimeOffset occurredAtUtc,
        DateTimeOffset effectiveAtUtc,
        string idempotencyKey,
        Guid correlationId,
        params OrganizationHistoryChange[] changes) =>
        OrganizationHistoryRecord.Create(
            Guid.CreateVersion7(), actor, subject, null, approvalMode, resource,
            operationCode, reason, occurredAtUtc, effectiveAtUtc, 1,
            idempotencyKey, correlationId, changes);

    private static async ValueTask<FirstRunOrganizationReceipt> InsertReceiptAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        Guid receiptId,
        CreateFirstRunOrganizationCommand command,
        Guid organizationId,
        Guid organizationUnitId,
        Guid branchId,
        Guid warehouseId,
        Guid ownerAccountId,
        Guid branchAssignmentId,
        Guid warehouseAssignmentId,
        string fingerprint,
        CancellationToken cancellationToken)
    {
        var digest = Convert.FromHexString(fingerprint);
        try
        {
            await using var insert = new NpgsqlCommand("""
                INSERT INTO organization.first_run_receipts
                    (receipt_id, installation_id, setup_operation_id, step_code, contract_version,
                     organization_id, organization_unit_id, branch_id, warehouse_id, owner_account_id,
                     account_branch_assignment_id, account_warehouse_assignment_id, payload_fingerprint)
                VALUES
                    (@receipt, @installation, @operation, @step, @version,
                     @organization, @unit, @branch, @warehouse, @owner,
                     @branch_assignment, @warehouse_assignment, @fingerprint)
                RETURNING committed_at_utc;
                """, connection, transaction);
            insert.Parameters.Add("receipt", NpgsqlDbType.Uuid).Value = receiptId;
            insert.Parameters.Add("installation", NpgsqlDbType.Uuid).Value = command.InstallationId;
            insert.Parameters.Add("operation", NpgsqlDbType.Uuid).Value = command.SetupOperationId;
            insert.Parameters.Add("step", NpgsqlDbType.Text).Value = command.StepCode;
            insert.Parameters.Add("version", NpgsqlDbType.Integer).Value = command.ContractVersion;
            insert.Parameters.Add("organization", NpgsqlDbType.Uuid).Value = organizationId;
            insert.Parameters.Add("unit", NpgsqlDbType.Uuid).Value = organizationUnitId;
            insert.Parameters.Add("branch", NpgsqlDbType.Uuid).Value = branchId;
            insert.Parameters.Add("warehouse", NpgsqlDbType.Uuid).Value = warehouseId;
            insert.Parameters.Add("owner", NpgsqlDbType.Uuid).Value = ownerAccountId;
            insert.Parameters.Add("branch_assignment", NpgsqlDbType.Uuid).Value = branchAssignmentId;
            insert.Parameters.Add("warehouse_assignment", NpgsqlDbType.Uuid).Value = warehouseAssignmentId;
            insert.Parameters.Add("fingerprint", NpgsqlDbType.Bytea).Value = digest;
            var committedAt = (DateTime)(await insert.ExecuteScalarAsync(cancellationToken)
                ?? throw new InvalidOperationException("Organization receipt INSERT returned no timestamp."));
            if (committedAt.Kind != DateTimeKind.Utc)
                throw new InvalidOperationException("Organization receipt timestamp is not UTC.");

            return FirstRunOrganizationReceipt.Create(
                receiptId, command.InstallationId, command.SetupOperationId, organizationId,
                organizationUnitId, branchId, warehouseId, ownerAccountId, branchAssignmentId,
                warehouseAssignmentId, fingerprint, new DateTimeOffset(committedAt));
        }
        finally
        {
            CryptographicOperations.ZeroMemory(digest);
        }
    }

    private static async ValueTask<FirstRunOrganizationReceipt?> ReadReceiptAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction? transaction,
        Guid installationId,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("""
            SELECT receipt_id, installation_id, setup_operation_id, step_code, contract_version,
                   organization_id, organization_unit_id, branch_id, warehouse_id, owner_account_id,
                   account_branch_assignment_id, account_warehouse_assignment_id,
                   payload_fingerprint, committed_at_utc
              FROM organization.first_run_receipts
             WHERE installation_id = @installation
               AND step_code = 'OrganizationCreated';
            """, connection, transaction);
        command.Parameters.Add("installation", NpgsqlDbType.Uuid).Value = installationId;
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            return null;

        var receipt = FirstRunOrganizationReceipt.Create(
            reader.GetGuid(0), reader.GetGuid(1), reader.GetGuid(2), reader.GetGuid(5),
            reader.GetGuid(6), reader.GetGuid(7), reader.GetGuid(8), reader.GetGuid(9),
            reader.GetGuid(10), reader.GetGuid(11),
            Convert.ToHexString(reader.GetFieldValue<byte[]>(12)).ToLowerInvariant(),
            reader.GetFieldValue<DateTimeOffset>(13),
            reader.GetString(3), reader.GetInt32(4));
        if (await reader.ReadAsync(cancellationToken))
            throw new InvalidOperationException("More than one first-run receipt exists for this InstallationId.");
        return receipt;
    }

    private static void AddAuditParameters(NpgsqlCommand command, Guid ownerAccountId, DateTimeOffset now)
    {
        command.Parameters.Add("created", NpgsqlDbType.TimestampTz).Value = now;
        command.Parameters.Add("actor", NpgsqlDbType.Uuid).Value = ownerAccountId;
        command.Parameters.Add("updated", NpgsqlDbType.TimestampTz).Value = now;
        command.Parameters.Add("updated_by", NpgsqlDbType.Uuid).Value = ownerAccountId;
    }
}
