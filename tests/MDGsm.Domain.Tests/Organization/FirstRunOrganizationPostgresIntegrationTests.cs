using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.AuditSecurity.Contracts;
using MDGsm.IdentityAccess.Application;
using MDGsm.IdentityAccess.Contracts;
using MDGsm.IdentityAccess.Domain;
using MDGsm.Infrastructure.AuditSecurity;
using MDGsm.Infrastructure.IdentityAccess;
using MDGsm.Infrastructure.Persistence;
using MDGsm.Organization.Application;
using MDGsm.Organization.Contracts;
using MDGsm.Organization.Domain;
using MDGsm.Organization.Infrastructure;
using MDGsm.Setup.Contracts;
using Npgsql;
using NpgsqlTypes;
using Xunit;

namespace MDGsm.Domain.Tests.Organization;

[Collection("IdentityAccessPostgres")]
public sealed partial class FirstRunOrganizationPostgresIntegrationTests
{
    [Fact]
    [Trait("Category", "Integration")]
    public async Task First_run_creates_exact_resources_assignments_history_and_receipt_once_then_replays()
    {
        await using var database = await TestDatabase.CreateAsync();
        var firstMigrationRun = await database.ApplyMigrationsAsync();
        Assert.Equal(56, firstMigrationRun.NewlyAppliedVersions.Count);
        Assert.Contains(61, firstMigrationRun.NewlyAppliedVersions);
        Assert.Contains(65, firstMigrationRun.NewlyAppliedVersions);
        Assert.Equal(65, firstMigrationRun.NewlyAppliedVersions.Max());

        var secondMigrationRun = await database.ApplyMigrationsAsync();
        Assert.Empty(secondMigrationRun.NewlyAppliedVersions);

        var seed = await SeedOwnerAsync(database.ConnectionString, bindOwner: true);

        // Diagnose the IdentityAccess reader independently before exercising the
        // Organization bridge. Keep the failing decision's bounded reason code in
        // the assertion so a future migration/contract regression is actionable.
        var bindingAdapter = new IdentityAccessAuthorizationContractAdapter(
            new TestPrincipalAccessor(seed.AccountId),
            new TestAuthorizationStore());
        await using (var bindingConnection = new NpgsqlConnection(database.ConnectionString))
        {
            await bindingConnection.OpenAsync();
            await using var bindingTransaction = await bindingConnection.BeginTransactionAsync();
            var bindingDecision = await bindingAdapter.ResolveInitialOwnerBindingInTransactionAsync(
                seed.InstallationId,
                seed.SetupOperationId,
                bindingConnection,
                bindingTransaction,
                CancellationToken.None);
            Assert.True(
                bindingDecision.IsBoundOwner,
                "IdentityAccess Owner evidence rejected the valid seeded claim: " +
                bindingDecision.Status + "/" + bindingDecision.ReasonCode +
                "; contract=" + bindingDecision.BindingContractVersion);
            await bindingTransaction.RollbackAsync();
        }

        await using var dataSource = NpgsqlDataSource.Create(database.ConnectionString);
        var auditOutbox = CreatePostgresFirstRunAuditOutbox(dataSource);

        var command = CreateCommand(seed.InstallationId, seed.SetupOperationId, seed.AccountId, "فروشگاه اصلی");

        // Exercise the exact BOOTSTRAP_ONLY request/capability boundary independently
        // so failures distinguish invalid IdentityAccess evidence from a command
        // contract or one-use capability mismatch.
        var authorizationRequest = new BootstrapOnlyTransactionAuthorizationRequest(
            seed.InstallationId,
            seed.SetupOperationId,
            command.Payload.StepCode,
            command.Payload.ContractVersion,
            FirstRunOrganizationBootstrapValues.BootstrapPermissionKey,
            FirstRunOrganizationBootstrapValues.AuthorizationMode,
            command.Payload.ComputePayloadFingerprint(seed.AccountId));
        var evaluator = new BootstrapOnlyTransactionAuthorizationEvaluator(bindingAdapter);
        await using (var authorizationConnection = new NpgsqlConnection(database.ConnectionString))
        {
            await authorizationConnection.OpenAsync();
            await using var authorizationTransaction = await authorizationConnection.BeginTransactionAsync();
            var capability = await evaluator.EvaluateAsync(
                authorizationRequest,
                CreateLocalProof(seed),
                authorizationConnection,
                authorizationTransaction,
                CancellationToken.None);
            Assert.NotNull(capability);
            Assert.True(capability!.TryConsumeFor(
                authorizationConnection,
                authorizationTransaction,
                authorizationRequest.InstallationId,
                authorizationRequest.SetupOperationId,
                seed.AccountId,
                authorizationRequest.StepCode,
                authorizationRequest.ContractVersion,
                authorizationRequest.PermissionKey,
                authorizationRequest.AuthorizationMode,
                authorizationRequest.PayloadFingerprint));
            await authorizationTransaction.RollbackAsync();
        }

        // Each concurrent request owns a distinct scoped UnitOfWork instance,
        // but both use the same connection pool and server-side installation lock.
        // Both invoke the real Organization mapper and source-local PostgreSQL writer.
        var firstService = CreateService(dataSource, seed.AccountId, firstRunAuditOutbox: auditOutbox);
        var secondService = CreateService(dataSource, seed.AccountId, firstRunAuditOutbox: auditOutbox);
        var firstTask = firstService.ExecuteAsync(
            command, CreateLocalProof(seed), CancellationToken.None).AsTask();
        var secondTask = secondService.ExecuteAsync(
            command, CreateLocalProof(seed), CancellationToken.None).AsTask();

        var concurrentResults = await Task.WhenAll(firstTask, secondTask);
        var concurrentSummary = string.Join(
            "; ",
            concurrentResults.Select((result, index) =>
                $"attempt-{index + 1}={result.Outcome}/{result.ReasonCode ?? "none"}"));
        Assert.True(
            concurrentResults.Count(x => x.Outcome == FirstRunOrganizationOutcome.Created) == 1,
            "Concurrent first-run attempts did not produce exactly one Created result. " + concurrentSummary);
        Assert.True(
            concurrentResults.Count(x => x.Outcome == FirstRunOrganizationOutcome.Replayed) == 1,
            "Concurrent first-run attempts did not produce exactly one Replayed result. " + concurrentSummary);

        var created = Assert.Single(concurrentResults,
            x => x.Outcome == FirstRunOrganizationOutcome.Created);
        var replayed = Assert.Single(concurrentResults,
            x => x.Outcome == FirstRunOrganizationOutcome.Replayed);
        Assert.NotNull(created.Receipt);
        Assert.NotNull(replayed.Receipt);
        Assert.Equal(created.Receipt!.ReceiptId, replayed.Receipt!.ReceiptId);
        Assert.Equal(created.Receipt.OrganizationId, replayed.Receipt.OrganizationId);
        Assert.Equal(created.Receipt.OrganizationUnitId, replayed.Receipt.OrganizationUnitId);
        Assert.Equal(created.Receipt.BranchId, replayed.Receipt.BranchId);
        Assert.Equal(created.Receipt.WarehouseId, replayed.Receipt.WarehouseId);
        Assert.Equal(created.Receipt.AccountBranchAssignmentId, replayed.Receipt.AccountBranchAssignmentId);
        Assert.Equal(created.Receipt.AccountWarehouseAssignmentId, replayed.Receipt.AccountWarehouseAssignmentId);
        Assert.Equal(seed.AccountId, created.Receipt.OwnerAccountId);

        var committedReceipt = await firstService.ReadCommittedReceiptAsync(
            seed.InstallationId, CancellationToken.None);
        Assert.NotNull(committedReceipt);
        Assert.Equal(created.Receipt.ReceiptId, committedReceipt!.ReceiptId);

        await AssertPersistedResourceSetAsync(
            database.ConnectionString, seed, created.Receipt!);
        await AssertPersistedFirstRunAuditOutboxAsync(database.ConnectionString);
        await AssertOrganizationAuditOutboxAppendOnlyAsync(database.ConnectionString);

        // A separate exact retry after the first two requests must return the
        // same database receipt and must not create another resource or assignment.
        var laterReplay = await CreateService(
            dataSource, seed.AccountId, firstRunAuditOutbox: auditOutbox).ExecuteAsync(
                command, CreateLocalProof(seed), CancellationToken.None);
        Assert.Equal(FirstRunOrganizationOutcome.Replayed, laterReplay.Outcome);
        Assert.Equal(created.Receipt.ReceiptId, laterReplay.Receipt!.ReceiptId);
        await AssertPersistedFirstRunAuditOutboxAsync(database.ConnectionString);

        // A changed shop name under the same SetupOperationId is a conflict,
        // not an update and not an invitation to create a second Organization.
        var changedCommand = CreateCommand(
            seed.InstallationId, seed.SetupOperationId, seed.AccountId, "فروشگاه با نام متفاوت");
        var changed = await CreateService(
            dataSource, seed.AccountId, firstRunAuditOutbox: auditOutbox).ExecuteAsync(
                changedCommand, CreateLocalProof(seed), CancellationToken.None);
        Assert.Equal(FirstRunOrganizationOutcome.IdempotencyConflict, changed.Outcome);
        Assert.Null(changed.Receipt);
        Assert.NotNull(changed.ExistingReceipt);
        Assert.Equal(created.Receipt.ReceiptId, changed.ExistingReceipt!.ReceiptId);

        // A new operation cannot initialize this installation a second time.
        var secondSetupOperationId = Guid.CreateVersion7();
        var secondOperation = CreateCommand(
            seed.InstallationId, secondSetupOperationId, seed.AccountId, "فروشگاه دوم");
        var secondOperationProof = new InitialSetupLocalContinuationProof(
            seed.InstallationId,
            secondSetupOperationId,
            seed.AccountId,
            secondSetupOperationId,
            Guid.CreateVersion7(),
            InitialSetupLocalContinuationContractVersion.Current);
        var alreadyInitialized = await CreateService(
            dataSource, seed.AccountId, firstRunAuditOutbox: auditOutbox).ExecuteAsync(
                secondOperation, secondOperationProof, CancellationToken.None);
        Assert.Equal(FirstRunOrganizationOutcome.AlreadyInitialized, alreadyInitialized.Outcome);
        Assert.Null(alreadyInitialized.Receipt);
        Assert.NotNull(alreadyInitialized.ExistingReceipt);
        Assert.Equal(created.Receipt.ReceiptId, alreadyInitialized.ExistingReceipt!.ReceiptId);

        await AssertPersistedResourceSetAsync(
            database.ConnectionString, seed, created.Receipt!);
        await AssertPersistedFirstRunAuditOutboxAsync(database.ConnectionString);

        await AssertDatabaseErrorAsync(
            database.ConnectionString,
            "UPDATE organization.first_run_receipts SET contract_version = contract_version WHERE receipt_id = @id;",
            "55000",
            ("id", created.Receipt.ReceiptId));
        await AssertDatabaseErrorAsync(
            database.ConnectionString,
            "DELETE FROM organization.branches WHERE branch_id = @id;",
            "55000",
            ("id", created.Receipt.BranchId));
        await AssertDatabaseErrorAsync(
            database.ConnectionString,
            "UPDATE organization.account_branch_assignments SET assignment_reason = 'changed' WHERE assignment_id = @id;",
            "55000",
            ("id", created.Receipt.AccountBranchAssignmentId));
        await AssertDatabaseErrorAsync(
            database.ConnectionString,
            "UPDATE organization.account_warehouse_assignments SET correlation_id = @correlation WHERE assignment_id = @id;",
            "55000",
            ("id", created.Receipt.AccountWarehouseAssignmentId),
            ("correlation", Guid.CreateVersion7()));
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Commit_acknowledgement_lost_after_database_commit_reconciles_the_original_receipt()
    {
        await using var database = await TestDatabase.CreateAsync();
        await database.ApplyMigrationsAsync();
        var seed = await SeedOwnerAsync(database.ConnectionString, bindOwner: true);
        await using var dataSource = NpgsqlDataSource.Create(database.ConnectionString);
        var auditOutbox = CreatePostgresFirstRunAuditOutbox(dataSource);

        var command = CreateCommand(
            seed.InstallationId, seed.SetupOperationId, seed.AccountId, "فروشگاه بازیابی COMMIT");
        var unitOfWork = new CommitAcknowledgementLostUnitOfWork(
            new PostgresOrganizationUnitOfWork(dataSource));
        var service = CreateService(dataSource, seed.AccountId, unitOfWork, auditOutbox);

        // The wrapped UoW commits to PostgreSQL, then suppresses the successful
        // return at the application boundary. The service must open a fresh UoW
        // and use the authoritative receipt rather than retrying any INSERT.
        var recovered = await service.ExecuteAsync(
            command, CreateLocalProof(seed), CancellationToken.None);

        Assert.Equal(FirstRunOrganizationOutcome.Replayed, recovered.Outcome);
        Assert.True(recovered.CanAdvanceWizard);
        Assert.NotNull(recovered.Receipt);
        Assert.Equal(command.Payload.SetupOperationId, recovered.Receipt!.SetupOperationId);
        Assert.Equal(seed.InstallationId, recovered.Receipt.InstallationId);

        var committed = await service.ReadCommittedReceiptAsync(seed.InstallationId, CancellationToken.None);
        Assert.NotNull(committed);
        Assert.Equal(recovered.Receipt.ReceiptId, committed!.ReceiptId);
        await AssertPersistedResourceSetAsync(
            database.ConnectionString, seed, recovered.Receipt, "فروشگاه بازیابی COMMIT");
        await AssertPersistedFirstRunAuditOutboxAsync(database.ConnectionString);

        var exactRetry = await CreateService(
            dataSource, seed.AccountId, firstRunAuditOutbox: auditOutbox).ExecuteAsync(
                command, CreateLocalProof(seed), CancellationToken.None);
        Assert.Equal(FirstRunOrganizationOutcome.Replayed, exactRetry.Outcome);
        Assert.Equal(recovered.Receipt.ReceiptId, exactRetry.Receipt!.ReceiptId);
        await AssertPersistedResourceSetAsync(
            database.ConnectionString, seed, recovered.Receipt, "فروشگاه بازیابی COMMIT");
        await AssertPersistedFirstRunAuditOutboxAsync(database.ConnectionString);
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Failure_after_partial_source_outbox_inserts_rolls_back_all_Organization_and_Outbox_writes()
    {
        await using var database = await TestDatabase.CreateAsync();
        await database.ApplyMigrationsAsync();
        var seed = await SeedOwnerAsync(database.ConnectionString, bindOwner: true);
        await using var dataSource = NpgsqlDataSource.Create(database.ConnectionString);

        var postgresWriter = new PostgresAuditEventOutboxStore(dataSource, "organization");
        var failingWriter = new FailAfterNOrganizationAuditEventOutboxWriter(postgresWriter, failOnCall: 3);
        var auditOutbox = CreatePostgresFirstRunAuditOutbox(dataSource, failingWriter);
        var command = CreateCommand(
            seed.InstallationId, seed.SetupOperationId, seed.AccountId, "فروشگاه Outbox ناموفق");

        var result = await CreateService(
            dataSource, seed.AccountId, firstRunAuditOutbox: auditOutbox).ExecuteAsync(
                command, CreateLocalProof(seed), CancellationToken.None);

        Assert.Equal(FirstRunOrganizationOutcome.Unavailable, result.Outcome);
        Assert.Null(result.Receipt);
        Assert.Null(result.ExistingReceipt);
        await AssertNoFirstRunWritesAsync(database.ConnectionString, seed.InstallationId);
        await AssertNoFirstRunAuditOutboxRowsAsync(database.ConnectionString);
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Failure_while_inserting_the_final_receipt_rolls_back_every_Organization_fact_and_history_event()
    {
        await using var database = await TestDatabase.CreateAsync();
        await database.ApplyMigrationsAsync();
        var seed = await SeedOwnerAsync(database.ConnectionString, bindOwner: true);
        await using var dataSource = NpgsqlDataSource.Create(database.ConnectionString);
        var auditOutbox = CreatePostgresFirstRunAuditOutbox(dataSource);

        await using (var connection = new NpgsqlConnection(database.ConnectionString))
        {
            await connection.OpenAsync();
            await using var trigger = new NpgsqlCommand("""
                CREATE FUNCTION organization.test_reject_first_run_receipt()
                RETURNS trigger LANGUAGE plpgsql
                SET search_path = pg_catalog, organization
                AS $function$
                BEGIN
                    RAISE EXCEPTION 'intentional first-run receipt failure'
                        USING ERRCODE = 'P0001';
                END;
                $function$;
                CREATE TRIGGER tr_test_reject_first_run_receipt
                BEFORE INSERT ON organization.first_run_receipts
                FOR EACH ROW EXECUTE FUNCTION organization.test_reject_first_run_receipt();
                """, connection);
            await trigger.ExecuteNonQueryAsync();
        }

        var command = CreateCommand(
            seed.InstallationId, seed.SetupOperationId, seed.AccountId, "فروشگاه آزمایش بازگشت");
        var result = await CreateService(
            dataSource, seed.AccountId, firstRunAuditOutbox: auditOutbox).ExecuteAsync(
                command, CreateLocalProof(seed), CancellationToken.None);

        Assert.Equal(FirstRunOrganizationOutcome.Unavailable, result.Outcome);
        Assert.Null(result.Receipt);
        await AssertNoFirstRunWritesAsync(database.ConnectionString, seed.InstallationId);
        await AssertNoFirstRunAuditOutboxRowsAsync(database.ConnectionString);
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Local_owner_proof_must_match_the_identityaccess_binding_account()
    {
        await using var database = await TestDatabase.CreateAsync();
        await database.ApplyMigrationsAsync();
        var seed = await SeedOwnerAsync(database.ConnectionString, bindOwner: true);
        await using var dataSource = NpgsqlDataSource.Create(database.ConnectionString);

        var command = CreateCommand(
            seed.InstallationId, seed.SetupOperationId, seed.AccountId, "فروشگاه مالک نامنطبق");
        var mismatchedProof = new InitialSetupLocalContinuationProof(
            seed.InstallationId,
            seed.SetupOperationId,
            Guid.CreateVersion7(),
            seed.SetupOperationId,
            Guid.CreateVersion7(),
            InitialSetupLocalContinuationContractVersion.Current);

        var result = await CreateService(dataSource, seed.AccountId).ExecuteAsync(
            command, mismatchedProof, CancellationToken.None);

        Assert.Equal(FirstRunOrganizationOutcome.RecoveryRequired, result.Outcome);
        await AssertNoFirstRunWritesAsync(database.ConnectionString, seed.InstallationId);
    }

    [Fact]
    [Trait("Category", "Integration")]
    public async Task Missing_database_owner_binding_fails_closed_without_creating_any_Organization_resource()
    {
        await using var database = await TestDatabase.CreateAsync();
        var migrationRunner = new DatabaseMigrationRunner();
        await database.ApplyMigrationsAsync();

        var seed = await SeedOwnerAsync(database.ConnectionString, bindOwner: false);
        await using var dataSource = NpgsqlDataSource.Create(database.ConnectionString);
        var command = CreateCommand(seed.InstallationId, seed.SetupOperationId, seed.AccountId, "فروشگاه بدون اتصال مالک");

        var result = await CreateService(dataSource, seed.AccountId).ExecuteAsync(
            command, CreateLocalProof(seed), CancellationToken.None);

        Assert.Equal(FirstRunOrganizationOutcome.RecoveryRequired, result.Outcome);
        Assert.Null(result.Receipt);
        Assert.Null(result.ExistingReceipt);

        await using var connection = new NpgsqlConnection(database.ConnectionString);
        await connection.OpenAsync();
        await using var check = new NpgsqlCommand("""
            SELECT
                (SELECT count(*) FROM organization.organizations WHERE installation_id = @installation),
                (SELECT count(*) FROM organization.organization_units),
                (SELECT count(*) FROM organization.branches),
                (SELECT count(*) FROM organization.warehouses),
                (SELECT count(*) FROM organization.account_branch_assignments),
                (SELECT count(*) FROM organization.account_warehouse_assignments),
                (SELECT count(*) FROM organization.first_run_receipts),
                (SELECT count(*) FROM organization.relationship_history);
            """, connection);
        check.Parameters.AddWithValue("installation", seed.InstallationId);
        await using var reader = await check.ExecuteReaderAsync();
        Assert.True(await reader.ReadAsync());
        for (var index = 0; index < 8; index++)
            Assert.Equal(0L, reader.GetInt64(index));
    }

    private static PostgresFirstRunOrganizationBootstrapService CreateService(
        NpgsqlDataSource dataSource,
        Guid accountId,
        IOrganizationUnitOfWork? unitOfWork = null,
        IOrganizationFirstRunAuditOutbox? firstRunAuditOutbox = null)
    {
        var adapter = new IdentityAccessAuthorizationContractAdapter(
            new TestPrincipalAccessor(accountId),
            new TestAuthorizationStore());
        var evaluator = new BootstrapOnlyTransactionAuthorizationEvaluator(adapter);
        var bootstrapAuthorization = new OrganizationFirstRunBootstrapAuthorizationBridge(evaluator);
        return new PostgresFirstRunOrganizationBootstrapService(
            unitOfWork ?? new PostgresOrganizationUnitOfWork(dataSource),
            new PostgresOrganizationHistoryStore(dataSource),
            bootstrapAuthorization,
            firstRunAuditOutbox ?? new RecordingFirstRunAuditOutbox(),
            dataSource);
    }

    private static OrganizationFirstRunAuditOutbox CreatePostgresFirstRunAuditOutbox(
        NpgsqlDataSource dataSource,
        IAuditEventOutboxWriter? writer = null)
    {
        var eventTypes = new Dictionary<string, string>(StringComparer.Ordinal)
        {
            ["organization.first.run.created"] = "organization.first.run.root.created",
            ["organization.unit.first.run.created"] = "organization.first.run.shop.unit.created",
            ["organization.branch.first.run.created"] = "organization.first.run.main.branch.created",
            ["organization.warehouse.first.run.created"] = "organization.first.run.default.warehouse.created",
            ["organization.assignment.branch.first.run.created"] = "organization.first.run.product.owner.direct.branch.assignment.created",
            ["organization.assignment.warehouse.first.run.created"] = "organization.first.run.product.owner.direct.warehouse.assignment.created"
        };
        var registrations = eventTypes.ToDictionary(
            item => item.Key,
            item => new OrganizationFirstRunAuditEventRegistration
            {
                EventTypeCode = item.Value,
                SchemaVersion = 1,
                CanonicalizationVersion = 1,
                OutcomeCode = "succeeded",
                CausationId = null
            },
            StringComparer.Ordinal);
        return new OrganizationFirstRunAuditOutbox(
            writer ?? new PostgresAuditEventOutboxStore(dataSource, "organization"),
            new OrganizationFirstRunAuditOutboxOptions
            {
                AuditStreamId = Guid.Empty,
                AuditStreamIdResolver = records => records.Single(record =>
                    StringComparer.Ordinal.Equals(record.OperationCode, "organization.first.run.created"))
                    .Resource.Id,
                SourceModuleCode = "organization",
                AcceptedRegistrationsByHistoryOperation = registrations
            });
    }

    private static async Task AssertPersistedFirstRunAuditOutboxAsync(string connectionString)
    {
        await using var connection = new NpgsqlConnection(connectionString);
        await connection.OpenAsync();
        await using var command = new NpgsqlCommand(
            """
            SELECT
                (SELECT count(*) FROM organization.audit_outbox_events WHERE source_module_code='organization'),
                (SELECT count(*) FROM organization.audit_outbox_delivery d
                    JOIN organization.audit_outbox_events e USING(event_id)
                    WHERE e.source_module_code='organization' AND d.state='PENDING'),
                (SELECT count(DISTINCT e.source_event_id)
                    FROM organization.audit_outbox_events e
                    JOIN organization.relationship_history h ON h.event_id=e.source_event_id
                    WHERE e.source_module_code='organization'),
                (SELECT count(*)
                    FROM organization.audit_outbox_events e
                    JOIN organization.relationship_history h ON h.event_id=e.source_event_id
                    WHERE e.source_module_code='organization'
                      AND e.source_event_id=h.event_id
                      AND e.correlation_id=h.correlation_id
                      AND e.actor_id=h.actor_account_id
                      AND e.audit_stream_id=(
                          SELECT root.resource_id
                            FROM organization.relationship_history root
                           WHERE root.correlation_id=h.correlation_id
                             AND root.operation_code='organization.first.run.created'
                           ORDER BY root.event_id
                           LIMIT 1)
                      AND (get_byte(uuid_send(e.event_id), 6) >> 4)=7
                      AND e.schema_version=1
                      AND e.canonicalization_version=1
                      AND e.hash_algorithm_code='SHA-256'
                      AND e.contract_version='1.0'
                      AND e.event_type_code=CASE h.operation_code
                          WHEN 'organization.first.run.created' THEN 'organization.first.run.root.created'
                          WHEN 'organization.unit.first.run.created' THEN 'organization.first.run.shop.unit.created'
                          WHEN 'organization.branch.first.run.created' THEN 'organization.first.run.main.branch.created'
                          WHEN 'organization.warehouse.first.run.created' THEN 'organization.first.run.default.warehouse.created'
                          WHEN 'organization.assignment.branch.first.run.created' THEN 'organization.first.run.product.owner.direct.branch.assignment.created'
                          WHEN 'organization.assignment.warehouse.first.run.created' THEN 'organization.first.run.product.owner.direct.warehouse.assignment.created'
                          ELSE ''
                      END
                      AND (
                          (h.approval_mode=3 AND e.subject_type_code='account' AND e.subject_id=h.subject_account_id)
                          OR (h.approval_mode=1 AND e.subject_type_code IS NULL AND e.subject_id IS NULL)
                      )
                      AND e.metadata_json='{}'::jsonb
                      AND e.causation_id IS NULL
                      AND e.outcome_code='succeeded'),
                (SELECT count(*) FROM organization.relationship_history
                    WHERE correlation_id=(SELECT correlation_id FROM organization.audit_outbox_events
                                           WHERE source_module_code='organization' LIMIT 1))
            """,
            connection);
        await using var reader = await command.ExecuteReaderAsync();
        Assert.True(await reader.ReadAsync());
        Assert.Equal(6L, reader.GetInt64(0));
        Assert.Equal(6L, reader.GetInt64(1));
        Assert.Equal(6L, reader.GetInt64(2));
        Assert.Equal(6L, reader.GetInt64(3));
        Assert.Equal(6L, reader.GetInt64(4));
    }

    private static async Task AssertOrganizationAuditOutboxAppendOnlyAsync(string connectionString)
    {
        Guid eventId;
        await using (var connection = new NpgsqlConnection(connectionString))
        {
            await connection.OpenAsync();
            await using var read = new NpgsqlCommand(
                "SELECT event_id FROM organization.audit_outbox_events ORDER BY event_id LIMIT 1;",
                connection);
            eventId = (Guid)(await read.ExecuteScalarAsync()
                ?? throw new InvalidOperationException("The migrated Organization Outbox contains no event."));
        }

        await AssertDatabaseErrorAsync(
            connectionString,
            "UPDATE organization.audit_outbox_events SET outcome_code='tampered' WHERE event_id=@id;",
            "55000",
            ("id", eventId));
        await AssertDatabaseErrorAsync(
            connectionString,
            "DELETE FROM organization.audit_outbox_events WHERE event_id=@id;",
            "55000",
            ("id", eventId));
        await AssertDatabaseErrorAsync(
            connectionString,
            "DELETE FROM organization.audit_outbox_delivery WHERE event_id=@id;",
            "55000",
            ("id", eventId));
        // PostgreSQL rejects truncating the immutable event parent before trigger execution
        // because audit_outbox_delivery has an FK to it. SQLSTATE 0A000 is the expected
        // native FK protection; no rows are removed.
        await AssertDatabaseErrorAsync(connectionString, "TRUNCATE organization.audit_outbox_events;", "0A000");
        await using (var verifyOutboxAfterRejectedTruncate = new NpgsqlConnection(connectionString))
        {
            await verifyOutboxAfterRejectedTruncate.OpenAsync();
            await using var verifyEventCount = new NpgsqlCommand(
                "SELECT count(*) FROM organization.audit_outbox_events;",
                verifyOutboxAfterRejectedTruncate);
            Assert.Equal(6L, (long)(await verifyEventCount.ExecuteScalarAsync()
                ?? throw new InvalidOperationException("The Organization Outbox event count could not be read.")));
        }
        await AssertDatabaseErrorAsync(connectionString, "TRUNCATE organization.audit_outbox_delivery;", "55000");
        await AssertDatabaseErrorAsync(
            connectionString,
            "UPDATE organization.audit_outbox_delivery SET state='ACKNOWLEDGED', ack_reference='forged' WHERE event_id=@id;",
            // PENDING -> ACKNOWLEDGED is rejected by the delivery-state transition trigger.
            "55000",
            ("id", eventId));
    }

    private static async Task AssertNoFirstRunAuditOutboxRowsAsync(string connectionString)
    {
        await using var connection = new NpgsqlConnection(connectionString);
        await connection.OpenAsync();
        await using var command = new NpgsqlCommand(
            """
            SELECT
                (SELECT count(*) FROM organization.audit_outbox_events),
                (SELECT count(*) FROM organization.audit_outbox_delivery);
            """,
            connection);
        await using var reader = await command.ExecuteReaderAsync();
        Assert.True(await reader.ReadAsync());
        Assert.Equal(0L, reader.GetInt64(0));
        Assert.Equal(0L, reader.GetInt64(1));
    }

    // Tests that do not construct test Outbox custody retain a recording port to verify
    // the Application boundary without claiming PostgreSQL Outbox persistence.
    private sealed class FailAfterNOrganizationAuditEventOutboxWriter(
        IAuditEventOutboxWriter inner,
        int failOnCall) : IAuditEventOutboxWriter
    {
        private int _callCount;

        public Task EnqueueAsync(
            System.Data.Common.DbConnection sourceConnection,
            System.Data.Common.DbTransaction sourceTransaction,
            AuditEventSubmission submission,
            CancellationToken cancellationToken)
        {
            if (Interlocked.Increment(ref _callCount) == failOnCall)
                throw new InvalidOperationException("Intentional PostgreSQL source Outbox writer failure after partial inserts.");
            return inner.EnqueueAsync(
                sourceConnection, sourceTransaction, submission, cancellationToken);
        }
    }

    private sealed class RecordingFirstRunAuditOutbox : IOrganizationFirstRunAuditOutbox
    {
        public Task EnqueueAsync(
            System.Data.Common.DbConnection connection,
            System.Data.Common.DbTransaction transaction,
            IReadOnlyList<OrganizationHistoryRecord> historyRecords,
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            Assert.Equal(System.Data.ConnectionState.Open, connection.State);
            Assert.Same(connection, transaction.Connection);
            Assert.Equal(6, historyRecords.Count);
            Assert.Equal(6, historyRecords.Select(x => x.EventId).Distinct().Count());
            Assert.All(historyRecords, record => Assert.NotEqual(Guid.Empty, record.CorrelationId));
            return Task.CompletedTask;
        }
    }

    private static OrganizationCommand<CreateFirstRunOrganizationCommand> CreateCommand(
        Guid installationId,
        Guid setupOperationId,
        Guid actorAccountId,
        string shopName)
    {
        var payload = CreateFirstRunOrganizationCommand.Create(
            installationId,
            setupOperationId,
            FirstRunOrganizationInput.Create(shopName));
        var context = OrganizationRequestContext.Create(
            AccountReference.From(actorAccountId),
            setupOperationId,
            DateTimeOffset.UtcNow,
            idempotencyKey: payload.IdempotencyKey);
        return new OrganizationCommand<CreateFirstRunOrganizationCommand>(context, payload);
    }

    private static InitialSetupLocalContinuationProof CreateLocalProof(OwnerSeed seed) =>
        new(
            seed.InstallationId,
            seed.SetupOperationId,
            seed.AccountId,
            seed.SetupOperationId,
            Guid.CreateVersion7(),
            InitialSetupLocalContinuationContractVersion.Current);

    private static async Task<OwnerSeed> SeedOwnerAsync(
        string connectionString,
        bool bindOwner)
    {
        var accountId = Guid.CreateVersion7();
        var installationId = Guid.CreateVersion7();
        var setupOperationId = Guid.CreateVersion7();
        var username = "first_run_owner_" + Guid.NewGuid().ToString("N")[..12];
        var now = DateTimeOffset.UtcNow;

        await using var connection = new NpgsqlConnection(connectionString);
        await connection.OpenAsync();

        await using (var account = new NpgsqlCommand("""
            INSERT INTO identity.accounts
                (account_id, login_name, login_name_normalized, display_name, password_hash,
                 password_hash_version, must_change_password, is_enabled, is_bootstrap_account,
                 credential_version, failed_attempt_count, email, created_at_utc, updated_at_utc)
            VALUES
                (@account, @username, @normalized, 'First-run Test Owner', 'test-only-password-hash',
                 1, false, true, true, 1, 0, 'owner@example.invalid', @created, @updated);
            """, connection))
        {
            account.Parameters.AddWithValue("account", accountId);
            account.Parameters.AddWithValue("username", username);
            account.Parameters.AddWithValue("normalized", username.ToUpperInvariant());
            account.Parameters.Add("created", NpgsqlDbType.TimestampTz).Value = now;
            account.Parameters.Add("updated", NpgsqlDbType.TimestampTz).Value = now;
            await account.ExecuteNonQueryAsync();
        }

        if (bindOwner)
        {
            var challengeId = Guid.CreateVersion7();
            var challengeRequestId = Guid.CreateVersion7();
            var verifier = RandomNumberGenerator.GetBytes(32);
            var issueFingerprint = RandomNumberGenerator.GetBytes(32);
            var claimFingerprint = RandomNumberGenerator.GetBytes(32);
            var createdAt = now.AddMinutes(-2);
            var expiresAt = now.AddMinutes(10);

            await using (var binding = new NpgsqlCommand("""
                INSERT INTO identity.product_owner_bindings
                    (installation_id, account_id, setup_operation_id, bound_at_utc)
                VALUES (@installation, @account, @operation, @bound_at);
                """, connection))
            {
                binding.Parameters.AddWithValue("installation", installationId);
                binding.Parameters.AddWithValue("account", accountId);
                binding.Parameters.AddWithValue("operation", setupOperationId);
                binding.Parameters.Add("bound_at", NpgsqlDbType.TimestampTz).Value = now.AddMinutes(-1);
                await binding.ExecuteNonQueryAsync();
            }

            await using (var challenge = new NpgsqlCommand("""
                INSERT INTO identity.bootstrap_challenges
                    (challenge_id, installation_id, setup_operation_id, challenge_request_id,
                     purpose, operator_sid, verifier_digest, issue_request_fingerprint,
                     created_at_utc, expires_at_utc, consumed_at_utc, revoked_at_utc)
                VALUES
                    (@challenge, @installation, @operation, @request,
                     'OWNER_BOOTSTRAP', 'S-1-5-21-1000', @verifier, @issue_fingerprint,
                     @created, @expires, @consumed, NULL);
                """, connection))
            {
                challenge.Parameters.AddWithValue("challenge", challengeId);
                challenge.Parameters.AddWithValue("installation", installationId);
                challenge.Parameters.AddWithValue("operation", setupOperationId);
                challenge.Parameters.AddWithValue("request", challengeRequestId);
                challenge.Parameters.Add("verifier", NpgsqlDbType.Bytea).Value = verifier;
                challenge.Parameters.Add("issue_fingerprint", NpgsqlDbType.Bytea).Value = issueFingerprint;
                challenge.Parameters.Add("created", NpgsqlDbType.TimestampTz).Value = createdAt;
                challenge.Parameters.Add("expires", NpgsqlDbType.TimestampTz).Value = expiresAt;
                challenge.Parameters.Add("consumed", NpgsqlDbType.TimestampTz).Value = now.AddSeconds(-30);
                await challenge.ExecuteNonQueryAsync();
            }

            await using (var claim = new NpgsqlCommand("""
                INSERT INTO identity.bootstrap_operations
                    (setup_operation_id, installation_id, account_id, challenge_id,
                     payload_fingerprint_version, payload_fingerprint, completed_at_utc)
                VALUES
                    (@operation, @installation, @account, @challenge, 1, @fingerprint, @completed);
                """, connection))
            {
                claim.Parameters.AddWithValue("operation", setupOperationId);
                claim.Parameters.AddWithValue("installation", installationId);
                claim.Parameters.AddWithValue("account", accountId);
                claim.Parameters.AddWithValue("challenge", challengeId);
                claim.Parameters.Add("fingerprint", NpgsqlDbType.Bytea).Value = claimFingerprint;
                claim.Parameters.Add("completed", NpgsqlDbType.TimestampTz).Value = now;
                await claim.ExecuteNonQueryAsync();
            }

            CryptographicOperations.ZeroMemory(verifier);
            CryptographicOperations.ZeroMemory(issueFingerprint);
            CryptographicOperations.ZeroMemory(claimFingerprint);
        }

        return new OwnerSeed(installationId, setupOperationId, accountId);
    }

    private static async Task AssertDatabaseErrorAsync(
        string connectionString,
        string sql,
        string expectedSqlState,
        params (string Name, object Value)[] parameters)
    {
        await using var connection = new NpgsqlConnection(connectionString);
        await connection.OpenAsync();
        await using var transaction = await connection.BeginTransactionAsync();
        await using var command = new NpgsqlCommand(sql, connection, transaction);
        foreach (var parameter in parameters)
            command.Parameters.AddWithValue(parameter.Name, parameter.Value);
        var exception = await Assert.ThrowsAsync<PostgresException>(
            () => command.ExecuteNonQueryAsync());
        Assert.Equal(expectedSqlState, exception.SqlState);
        await transaction.RollbackAsync();
    }

    private static async Task AssertPersistedResourceSetAsync(
        string connectionString,
        OwnerSeed seed,
        FirstRunOrganizationReceipt receipt,
        string shopName = "فروشگاه اصلی")
    {
        await using var connection = new NpgsqlConnection(connectionString);
        await connection.OpenAsync();

        await using (var resources = new NpgsqlCommand("""
            SELECT
                (SELECT count(*) FROM organization.organizations WHERE installation_id = @installation),
                (SELECT count(*) FROM organization.organization_units WHERE organization_id = @organization),
                (SELECT count(*) FROM organization.branches WHERE organization_id = @organization),
                (SELECT count(*) FROM organization.warehouses WHERE organization_id = @organization),
                (SELECT count(*) FROM organization.account_branch_assignments
                    WHERE account_id = @owner AND branch_id = @branch AND lifecycle_state = 'ACTIVE'
                      AND assigned_by_account_id = @owner
                      AND assignment_reason = @assignment_reason
                      AND correlation_id = @operation
                      AND revoked_at_utc IS NULL AND revoked_by_account_id IS NULL AND revocation_reason IS NULL),
                (SELECT count(*) FROM organization.account_warehouse_assignments
                    WHERE account_id = @owner AND warehouse_id = @warehouse AND lifecycle_state = 'ACTIVE'
                      AND assigned_by_account_id = @owner
                      AND assignment_reason = @assignment_reason
                      AND correlation_id = @operation
                      AND revoked_at_utc IS NULL AND revoked_by_account_id IS NULL AND revocation_reason IS NULL),
                (SELECT count(*) FROM organization.first_run_receipts
                    WHERE installation_id = @installation AND step_code = 'OrganizationCreated'),
                (SELECT count(*) FROM organization.relationship_history
                    WHERE correlation_id = @operation);
            """, connection))
        {
            resources.Parameters.AddWithValue("installation", seed.InstallationId);
            resources.Parameters.AddWithValue("organization", receipt.OrganizationId);
            resources.Parameters.AddWithValue("owner", seed.AccountId);
            resources.Parameters.AddWithValue("branch", receipt.BranchId);
            resources.Parameters.AddWithValue("warehouse", receipt.WarehouseId);
            resources.Parameters.AddWithValue("operation", seed.SetupOperationId);
            resources.Parameters.AddWithValue("assignment_reason", "Initial first-run Organization bootstrap");
            await using var reader = await resources.ExecuteReaderAsync();
            Assert.True(await reader.ReadAsync());
            for (var index = 0; index < 7; index++)
                Assert.Equal(1L, reader.GetInt64(index));
            Assert.Equal(6L, reader.GetInt64(7));
        }

        // The receipt must be bound to the same InstallationId as its root,
        // and there can be only one OrganizationCreated receipt per root.
        // R1 permits at most one ACTIVE Branch for the Organization.
        await AssertDatabaseErrorAsync(
            connectionString,
            """
            INSERT INTO organization.branches
                (branch_id, organization_id, branch_code, branch_name, lifecycle_state,
                 created_by_account_id, updated_by_account_id)
            VALUES (@branch, @organization, 'SECOND', 'Second active branch', 'ACTIVE', @owner, @owner);
            """,
            PostgresErrorCodes.UniqueViolation,
            new (string Name, object Value)[]
            {
                ("branch", Guid.CreateVersion7()),
                ("organization", receipt.OrganizationId),
                ("owner", seed.AccountId)
            });

        await using (var branchIndex = new NpgsqlCommand("""
            SELECT pg_get_indexdef(indexrelid)
              FROM pg_index
             WHERE indrelid = 'organization.branches'::regclass
               AND indexrelid = 'organization.ux_organization_branches_one_active_per_org'::regclass;
            """, connection))
        {
            var definition = (string?)await branchIndex.ExecuteScalarAsync();
            Assert.Equal(
                "CREATE UNIQUE INDEX ux_organization_branches_one_active_per_org ON organization.branches USING btree (organization_id) WHERE (lifecycle_state = 'ACTIVE'::text)",
                definition);
        }

        // The entire installation database is a single-shop database:
        // a different InstallationId must not allow a second Organization root.
        await AssertDatabaseErrorAsync(
            connectionString,
            """
            INSERT INTO organization.organizations
                (organization_id, installation_id, status_code,
                 created_by_account_id, updated_by_account_id)
            VALUES (@organization, @installation, 'ACTIVE', @owner, @owner);
            """,
            PostgresErrorCodes.UniqueViolation,
            new (string Name, object Value)[]
            {
                ("organization", Guid.CreateVersion7()),
                ("installation", Guid.CreateVersion7()),
                ("owner", seed.AccountId)
            });

        await using (var singletonIndex = new NpgsqlCommand("""
            SELECT pg_get_indexdef(indexrelid)
              FROM pg_index
             WHERE indrelid = 'organization.organizations'::regclass
               AND indexrelid = 'organization.ux_organization_singleton'::regclass;
            """, connection))
        {
            var definition = (string?)await singletonIndex.ExecuteScalarAsync();
            Assert.Equal(
                "CREATE UNIQUE INDEX ux_organization_singleton ON organization.organizations USING btree ((true))",
                definition);
        }

        await using (var organizationBinding = new NpgsqlCommand("""
            SELECT pg_get_constraintdef(oid)
              FROM pg_constraint
             WHERE conrelid = 'organization.first_run_receipts'::regclass
               AND conname = 'fk_organization_first_run_receipt_organization';
            """, connection))
        {
            var definition = (string?)await organizationBinding.ExecuteScalarAsync();
            Assert.Equal(
                "FOREIGN KEY (organization_id, installation_id) REFERENCES organization.organizations(organization_id, installation_id) ON DELETE RESTRICT",
                definition);
        }

        await using (var rootReceiptUniqueness = new NpgsqlCommand("""
            SELECT pg_get_constraintdef(oid)
              FROM pg_constraint
             WHERE conrelid = 'organization.first_run_receipts'::regclass
               AND conname = 'uq_organization_first_run_receipt_organization';
            """, connection))
        {
            var definition = (string?)await rootReceiptUniqueness.ExecuteScalarAsync();
            Assert.Equal("UNIQUE (organization_id)", definition);
        }

        await using (var names = new NpgsqlCommand("""
            SELECT o.status_code,
                   u.unit_code, u.unit_name, u.status_code,
                   b.branch_code, b.branch_name, b.lifecycle_state,
                   w.warehouse_code, w.warehouse_name, w.lifecycle_state,
                   r.owner_account_id, r.organization_id, r.organization_unit_id,
                   r.branch_id, r.warehouse_id,
                   (SELECT count(*) FROM organization.relationship_history_changes c
                     JOIN organization.relationship_history h ON h.event_id = c.event_id
                    WHERE h.correlation_id = @operation),
                   to_regclass('organization.employees') IS NULL,
                   to_regclass('organization.employments') IS NULL,
                   to_regclass('organization.storage_locations') IS NULL,
                   (SELECT array_agg(operation_code ORDER BY operation_code)
                      FROM organization.relationship_history
                     WHERE correlation_id = @operation)
              FROM organization.first_run_receipts r
              JOIN organization.organizations o ON o.organization_id = r.organization_id
              JOIN organization.organization_units u ON u.organization_unit_id = r.organization_unit_id
              JOIN organization.branches b ON b.branch_id = r.branch_id
              JOIN organization.warehouses w ON w.warehouse_id = r.warehouse_id
             WHERE r.installation_id = @installation;
            """, connection))
        {
            names.Parameters.AddWithValue("operation", seed.SetupOperationId);
            names.Parameters.AddWithValue("installation", seed.InstallationId);
            await using var reader = await names.ExecuteReaderAsync();
            Assert.True(await reader.ReadAsync());
            Assert.Equal("ACTIVE", reader.GetString(0));
            Assert.Equal("SHOP", reader.GetString(1));
            Assert.Equal(shopName, reader.GetString(2));
            Assert.Equal("ACTIVE", reader.GetString(3));
            Assert.Equal("MAIN", reader.GetString(4));
            Assert.Equal("شعبه اصلی", reader.GetString(5));
            Assert.Equal("ACTIVE", reader.GetString(6));
            Assert.Equal("DEFAULT", reader.GetString(7));
            Assert.Equal("انبار پیش‌فرض", reader.GetString(8));
            Assert.Equal("ACTIVE", reader.GetString(9));
            Assert.Equal(seed.AccountId, reader.GetGuid(10));
            Assert.Equal(receipt.OrganizationId, reader.GetGuid(11));
            Assert.Equal(receipt.OrganizationUnitId, reader.GetGuid(12));
            Assert.Equal(receipt.BranchId, reader.GetGuid(13));
            Assert.Equal(receipt.WarehouseId, reader.GetGuid(14));
            Assert.Equal(15L, reader.GetInt64(15));
            Assert.True(reader.GetBoolean(16));
            Assert.True(reader.GetBoolean(17));
            Assert.True(reader.GetBoolean(18));
            Assert.Equal(
                new[]
                {
                    "organization.assignment.branch.first.run.created",
                    "organization.assignment.warehouse.first.run.created",
                    "organization.branch.first.run.created",
                    "organization.first.run.created",
                    "organization.unit.first.run.created",
                    "organization.warehouse.first.run.created"
                },
                reader.GetFieldValue<string[]>(19));
        }
    }

    private static async Task AssertNoFirstRunWritesAsync(
        string connectionString,
        Guid installationId)
    {
        await using var connection = new NpgsqlConnection(connectionString);
        await connection.OpenAsync();
        await using var command = new NpgsqlCommand("""
            SELECT
                (SELECT count(*) FROM organization.organizations WHERE installation_id = @installation),
                (SELECT count(*) FROM organization.organization_units),
                (SELECT count(*) FROM organization.branches),
                (SELECT count(*) FROM organization.warehouses),
                (SELECT count(*) FROM organization.account_branch_assignments),
                (SELECT count(*) FROM organization.account_warehouse_assignments),
                (SELECT count(*) FROM organization.first_run_receipts),
                (SELECT count(*) FROM organization.relationship_history);
            """, connection);
        command.Parameters.AddWithValue("installation", installationId);
        await using var reader = await command.ExecuteReaderAsync();
        Assert.True(await reader.ReadAsync());
        for (var index = 0; index < 8; index++)
            Assert.Equal(0L, reader.GetInt64(index));
    }

    // Commits to PostgreSQL first, then injects the caller-visible loss of the
    // acknowledgement. This exercises the service's real fresh-UoW reconciliation
    // path without claiming to simulate a TCP packet drop.
    private sealed class CommitAcknowledgementLostUnitOfWork(IOrganizationUnitOfWork inner)
        : IOrganizationUnitOfWork
    {
        public async ValueTask<IOrganizationTransaction> BeginAsync(CancellationToken cancellationToken)
        {
            var transaction = await inner.BeginAsync(cancellationToken);
            if (transaction is not IPostgresOrganizationTransaction postgres)
                throw new InvalidOperationException("The Organization integration proof requires the PostgreSQL transaction adapter.");
            return new CommitAcknowledgementLostTransaction(postgres);
        }
    }

    private sealed class CommitAcknowledgementLostTransaction(IPostgresOrganizationTransaction inner)
        : IPostgresOrganizationTransaction
    {
        public NpgsqlConnection Connection => inner.Connection;
        public NpgsqlTransaction Transaction => inner.Transaction;
        public bool IsCompleted => inner.IsCompleted;

        public async ValueTask CommitAsync(CancellationToken cancellationToken)
        {
            await inner.CommitAsync(cancellationToken);
            throw new IOException(
                "Integration-test fault injection: PostgreSQL committed, but the client did not receive the successful COMMIT acknowledgement.");
        }

        public ValueTask RollbackAsync(CancellationToken cancellationToken) =>
            inner.RollbackAsync(cancellationToken);

        public ValueTask DisposeAsync() => inner.DisposeAsync();
    }

    private sealed class TestDatabase(
        string adminConnectionString,
        string databaseName,
        string connectionString,
        string migrationConnectionString) : IAsyncDisposable
    {
        public string ConnectionString { get; } = connectionString;

        public Task<MigrationRunResult> ApplyMigrationsAsync() =>
            new DatabaseMigrationRunner().ApplyPendingAsync(
                migrationConnectionString,
                requireDisposableMarker: true,
                migrationLoginRole: "migration_runner",
                schemaOwnerRole: "mdgsm_schema_owner");

        public static async Task<TestDatabase> CreateAsync()
        {
            var sourceConnectionString = Environment.GetEnvironmentVariable("IdentityAccessTestConnectionString");
            Assert.False(string.IsNullOrWhiteSpace(sourceConnectionString),
                "First-run Organization PostgreSQL proof requires the marked IdentityAccess disposable database connection.");
            var migrationSourceConnectionString = Environment.GetEnvironmentVariable("MDGSM_FIRST_RUN_ACL_CONNECTION_STRING");
            Assert.False(string.IsNullOrWhiteSpace(migrationSourceConnectionString),
                "First-run Organization PostgreSQL proof requires the dedicated migration_runner connection for disposable migrations.");

            var source = new NpgsqlConnectionStringBuilder(sourceConnectionString);
            Assert.Contains(source.Host, new[] { "127.0.0.1", "localhost", "::1" });
            var migrationSource = new NpgsqlConnectionStringBuilder(migrationSourceConnectionString);
            Assert.Contains(migrationSource.Host, new[] { "127.0.0.1", "localhost", "::1" });
            Assert.Equal(source.Host, migrationSource.Host);
            Assert.Equal(source.Port, migrationSource.Port);
            Assert.Equal("migration_runner", migrationSource.Username);

            await using (var sourceConnection = new NpgsqlConnection(source.ConnectionString))
            {
                await sourceConnection.OpenAsync();
                await using var marker = new NpgsqlCommand(
                    "SELECT COALESCE(shobj_description(oid, 'pg_database'), '') FROM pg_database WHERE datname=current_database();",
                    sourceConnection);
                var comment = (string?)await marker.ExecuteScalarAsync();
                Assert.StartsWith("MDGSM_DISPOSABLE_TEST_DB;", comment);
            }

            var disposableRunId = Guid.NewGuid().ToString("N");
            var databaseName = $"mdgsm_first_run_org_{Environment.ProcessId}_{disposableRunId}";
            var disposableMarker =
                $"MDGSM_DISPOSABLE_TEST_DB;first-run-organization-integration;{Environment.ProcessId};{disposableRunId}";
            var admin = new NpgsqlConnectionStringBuilder(source.ConnectionString) { Database = "postgres" };
            await using (var adminConnection = new NpgsqlConnection(admin.ConnectionString))
            {
                await adminConnection.OpenAsync();
                await using var create = new NpgsqlCommand($"CREATE DATABASE \"{databaseName}\";", adminConnection);
                await create.ExecuteNonQueryAsync();
                await using var comment = new NpgsqlCommand(
                    $"COMMENT ON DATABASE \"{databaseName}\" IS '{disposableMarker}';",
                    adminConnection);
                await comment.ExecuteNonQueryAsync();
                await using var grantDatabase = new NpgsqlCommand(
                    $"GRANT CONNECT ON DATABASE \"{databaseName}\" TO migration_runner; GRANT CREATE ON DATABASE \"{databaseName}\" TO mdgsm_schema_owner;",
                    adminConnection);
                await grantDatabase.ExecuteNonQueryAsync();
            }

            source.Database = databaseName;
            await using (var markerConnection = new NpgsqlConnection(source.ConnectionString))
            {
                await markerConnection.OpenAsync();
                await using var verifyMarker = new NpgsqlCommand(
                    "SELECT COALESCE(shobj_description(oid, 'pg_database'), '') FROM pg_database WHERE datname=current_database();",
                    markerConnection);
                Assert.Equal(disposableMarker, (string?)await verifyMarker.ExecuteScalarAsync());
            }
            source.ApplicationName = "MDGsm.FirstRun.Organization.Integration";
            migrationSource.Database = databaseName;
            migrationSource.ApplicationName = "MDGsm.FirstRun.Organization.Migrations";
            await using (var ownerGrantConnection = new NpgsqlConnection(source.ConnectionString))
            {
                await ownerGrantConnection.OpenAsync();
                await using var grantPublicSchema = new NpgsqlCommand(
                    "GRANT CREATE ON SCHEMA public TO mdgsm_schema_owner;",
                    ownerGrantConnection);
                await grantPublicSchema.ExecuteNonQueryAsync();
            }

            return new TestDatabase(
                admin.ConnectionString,
                databaseName,
                source.ConnectionString,
                migrationSource.ConnectionString);
        }

        public async ValueTask DisposeAsync()
        {
            await using var connection = new NpgsqlConnection(adminConnectionString);
            await connection.OpenAsync();
            await using var drop = new NpgsqlCommand(
                $"DROP DATABASE IF EXISTS \"{databaseName}\" WITH (FORCE);", connection);
            await drop.ExecuteNonQueryAsync();
        }
    }

    private sealed record OwnerSeed(Guid InstallationId, Guid SetupOperationId, Guid AccountId);

    private sealed class TestPrincipalAccessor(Guid accountId) : IValidatedRequestPrincipalAccessor
    {
        public Guid AccountId { get; } = accountId;
        public Guid SessionId { get; } = Guid.CreateVersion7();
        public long CredentialVersion => 1;
        public DateTimeOffset AuthenticatedAtUtc => DateTimeOffset.UtcNow;
    }

    private sealed class TestAuthorizationStore : IRequestAuthorizationStore
    {
        public Task<bool> HasPermissionForLiveSessionAsync(
            AccountId accountId,
            Guid sessionId,
            long credentialVersion,
            string permissionKey,
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            return Task.FromResult(false);
        }
    }
}
