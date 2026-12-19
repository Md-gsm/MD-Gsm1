using System.Security.Cryptography;
using System.Net;
using System.Net.Http.Json;
using System.Text;
using MDGsm.AuditSecurity.Application;
using MDGsm.AuditSecurity.Contracts;
using MDGsm.AuditSecurity.Domain;
using MDGsm.Infrastructure.AuditSecurity;
using MDGsm.Api.AuditSecurity;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.TestHost;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging.Abstractions;
using MDGsm.Organization.Application;
using MDGsm.Organization.Domain;
using Npgsql;
using Xunit;

namespace MDGsm.Domain.Tests.Security;

/// <summary>
/// Disposable PostgreSQL 18 integration proof for the real Npgsql AuditSecurity append adapter
/// and source-local Outbox adapter. It creates only unique test schemas and never applies a
/// production migration or provisions a production role/credential/grant.
/// </summary>
[Collection("IdentityAccessPostgres")]
public sealed class AuditSecurityPostgresAdapterTests
{
    [Fact]
    [Trait("Category", "Integration")]
    public async Task Postgres_append_and_source_outbox_are_atomic_idempotent_and_verifiable()
    {
        var connectionString = Environment.GetEnvironmentVariable("IdentityAccessTestConnectionString");
        if (string.IsNullOrWhiteSpace(connectionString))
            throw new InvalidOperationException("The marked disposable PostgreSQL integration connection string is required.");
        var builder = new NpgsqlConnectionStringBuilder(connectionString);
        Assert.Contains(builder.Host, new[] { "127.0.0.1", "localhost", "::1" });
        var databaseName = builder.Database;
        if (string.IsNullOrWhiteSpace(databaseName))
            throw new InvalidOperationException("The disposable PostgreSQL database name is required.");
        Assert.Matches("^mdgsm_identityaccess_disposable_[0-9]+_[0-9]+$", databaseName);

        await using (var guard = new NpgsqlConnection(connectionString))
        {
            await guard.OpenAsync();
            await using var marker = new NpgsqlCommand(
                "SELECT shobj_description(oid, 'pg_database') FROM pg_database WHERE datname=current_database();",
                guard);
            Assert.StartsWith("MDGSM_DISPOSABLE_TEST_DB;", (string?)await marker.ExecuteScalarAsync());
        }

        var suffix = Guid.NewGuid().ToString("N")[..12];
        var auditSchema = "audit_adapter_" + suffix;
        var sourceSchema = "source_outbox_" + suffix;
        var ingestionLogin = AuditEventIngestionIdentity.PostgreSqlLogin;
        var ingestionAclRole = AuditEventIngestionIdentity.PostgreSqlAclRole;
        var ingestionPassword = Convert.ToHexString(RandomNumberGenerator.GetBytes(32));
        var workerLogin = "audit_delivery_worker_" + suffix;
        var workerAclRole = "mdgsm_audit_delivery_worker_" + suffix;
        var workerPassword = Convert.ToHexString(RandomNumberGenerator.GetBytes(32));
        try
        {
            await CreateAuditSchemaAsync(connectionString, auditSchema);
            await CreateSourceOutboxSchemaAsync(connectionString, sourceSchema);
            await CreateIngestionRoleAsync(
                connectionString, auditSchema, ingestionLogin, ingestionAclRole, ingestionPassword);
            var ingestionConnectionBuilder = new NpgsqlConnectionStringBuilder(connectionString)
            {
                Username = ingestionLogin,
                Password = ingestionPassword
            };
            await using var dataSource = NpgsqlDataSource.Create(ingestionConnectionBuilder.ConnectionString);
            var privilegeVerifier = new AuditSecurityIngestionDatabasePrivilegeVerifier(
                dataSource,
                auditSchema,
                ingestionConnectionBuilder.Database,
                NullLogger<AuditSecurityIngestionDatabasePrivilegeVerifier>.Instance);
            await privilegeVerifier.VerifyAsync(CancellationToken.None);
            await AssertIngestionLeastPrivilegeAsync(
                ingestionConnectionBuilder.ConnectionString, auditSchema, sourceSchema);
            await CreateWorkerRoleAsync(connectionString, sourceSchema, workerLogin, workerAclRole, workerPassword);
            var workerBuilder = new NpgsqlConnectionStringBuilder(connectionString)
            {
                Username = workerLogin,
                Password = workerPassword
            };
            await using var workerDataSource = NpgsqlDataSource.Create(workerBuilder.ConnectionString);
            await using (var noRole = new NpgsqlConnection(workerBuilder.ConnectionString))
            {
                await noRole.OpenAsync();
                await using var forbidden = new NpgsqlCommand(
                    $"SELECT state FROM {Q(sourceSchema)}.audit_outbox_delivery LIMIT 1;", noRole);
                await Assert.ThrowsAsync<PostgresException>(() => forbidden.ExecuteScalarAsync());
            }
            await using (var roleBoundary = new NpgsqlConnection(workerBuilder.ConnectionString))
            {
                await roleBoundary.OpenAsync();
                await using (var setRole = new NpgsqlCommand($"SET ROLE {Q(workerAclRole)};", roleBoundary))
                    await setRole.ExecuteNonQueryAsync();
                await using var forbiddenLedger = new NpgsqlCommand(
                    $"SELECT event_id FROM {Q(auditSchema)}.events LIMIT 1;", roleBoundary);
                await Assert.ThrowsAsync<PostgresException>(() => forbiddenLedger.ExecuteScalarAsync());
                await using var resetRole = new NpgsqlCommand("RESET ROLE;", roleBoundary);
                await resetRole.ExecuteNonQueryAsync();
            }

            var auditStore = new PostgresAuditEventStore(dataSource, auditSchema);
            var appender = new AuditEventAppender(auditStore, new EmptyOnlyAuditEventMetadataPolicy());
            var streamId = Guid.NewGuid();
            var firstIntent = CreateIntent(streamId, Guid.NewGuid(), "audit.adapter.first");

            // A partially staged event + head update must both roll back when the transaction is disposed.
            var rollbackStream = Guid.NewGuid();
            await using (var staged = await auditStore.BeginAppendTransactionAsync(rollbackStream, CancellationToken.None))
            {
                var state = await staged.LockStreamHeadAsync(CancellationToken.None);
                var stagedIntent = CreateIntent(rollbackStream, Guid.NewGuid(), "audit.adapter.rollback");
                var stagedRecord = AuditEventCanonicalizer.CreateRecord(
                    stagedIntent, 1, state.DatabaseRecordedAtUtc, state.Head.HeadHash.Span);
                await staged.InsertEventAsync(stagedRecord, CancellationToken.None);
                await staged.AdvanceStreamHeadAsync(
                    rollbackStream, 1, stagedRecord.EventHash, CancellationToken.None);
                // Deliberately omit CommitAsync.
            }
            var rolledBack = await auditStore.ReadSnapshotAsync(rollbackStream, CancellationToken.None);
            Assert.Empty(rolledBack.Events);
            Assert.Equal(0L, rolledBack.Head.LastSequence);

            var first = await appender.AppendAsync(firstIntent, CancellationToken.None);
            var duplicate = await appender.AppendAsync(firstIntent, CancellationToken.None);
            Assert.False(first.Duplicate);
            Assert.True(duplicate.Duplicate);
            Assert.Equal(first.Sequence, duplicate.Sequence);
            Assert.Equal(first.IntentDigestHex, duplicate.IntentDigestHex);
            Assert.Equal(AuditEventSubmissionCanonicalizer.ComputeIntentDigestHex(
                ToSubmission(firstIntent)), first.IntentDigestHex);
            Assert.Equal(1L, await ScalarAsync(connectionString,
                $"SELECT count(*) FROM {Q(auditSchema)}.acknowledgements WHERE event_id=@id;", first.EventId));
            var durableEventHash = await ScalarTextAsync(connectionString,
                $"SELECT encode(event_hash,'hex') FROM {Q(auditSchema)}.acknowledgements WHERE event_id=@id;", first.EventId);
            Assert.Equal(first.EventHashHex, durableEventHash.ToUpperInvariant());

            var changedIntent = firstIntent with { OutcomeCode = "denied" };
            await Assert.ThrowsAsync<AuditEventConflictException>(
                () => appender.AppendAsync(changedIntent, CancellationToken.None));

            var writerA = appender.AppendAsync(
                CreateIntent(streamId, Guid.NewGuid(), "audit.adapter.concurrent.a"), CancellationToken.None);
            var writerB = appender.AppendAsync(
                CreateIntent(streamId, Guid.NewGuid(), "audit.adapter.concurrent.b"), CancellationToken.None);
            var concurrent = await Task.WhenAll(writerA, writerB);
            Assert.Equal(2, concurrent.Select(receipt => receipt.Sequence).Distinct().Count());

            var verifier = new AuditChainVerificationService(auditStore);
            Assert.True((await verifier.VerifyAsync(streamId, CancellationToken.None)).IsValid);

            var outboxStore = new PostgresAuditEventOutboxStore(
                workerDataSource, sourceSchema, workerLogin, workerAclRole);
            var sourceEvent = CreateSubmission(Guid.NewGuid(), streamId, "IdentityAccess");
            await using (var rollbackConnection = new NpgsqlConnection(connectionString))
            {
                await rollbackConnection.OpenAsync();
                await using var rollback = await rollbackConnection.BeginTransactionAsync();
                await InsertSourceFactAsync(rollbackConnection, rollback, sourceSchema, sourceEvent.EventId);
                await outboxStore.EnqueueAsync(rollbackConnection, rollback, sourceEvent, CancellationToken.None);
                await rollback.RollbackAsync();
            }
            Assert.Equal(0L, await ScalarAsync(connectionString,
                $"SELECT count(*) FROM {Q(sourceSchema)}.audit_outbox_events WHERE event_id=@id;", sourceEvent.EventId));

            await using (var sourceConnection = new NpgsqlConnection(connectionString))
            {
                await sourceConnection.OpenAsync();
                await using var transaction = await sourceConnection.BeginTransactionAsync();
                await InsertSourceFactAsync(sourceConnection, transaction, sourceSchema, sourceEvent.EventId);
                await outboxStore.EnqueueAsync(sourceConnection, transaction, sourceEvent, CancellationToken.None);
                await transaction.CommitAsync();
            }
            Assert.Equal(1L, await ScalarAsync(connectionString,
                $"SELECT count(*) FROM {Q(sourceSchema)}.audit_outbox_events WHERE event_id=@id;", sourceEvent.EventId));

            // After SET ROLE, the worker may SELECT immutable envelopes but cannot update them or EventId.
            await using (var immutableGuard = new NpgsqlConnection(workerBuilder.ConnectionString))
            {
                await immutableGuard.OpenAsync();
                await using (var setRole = new NpgsqlCommand($"SET ROLE {Q(workerAclRole)};", immutableGuard))
                    await setRole.ExecuteNonQueryAsync();
                await using var mutateEnvelope = new NpgsqlCommand(
                    $"UPDATE {Q(sourceSchema)}.audit_outbox_events SET outcome_code='tampered' WHERE event_id=@id;",
                    immutableGuard);
                mutateEnvelope.Parameters.AddWithValue("id", sourceEvent.EventId);
                await Assert.ThrowsAsync<PostgresException>(() => mutateEnvelope.ExecuteNonQueryAsync());
                await using var mutateDeliveryIdentity = new NpgsqlCommand(
                    $"UPDATE {Q(sourceSchema)}.audit_outbox_delivery SET event_id=@other WHERE event_id=@id;",
                    immutableGuard);
                mutateDeliveryIdentity.Parameters.AddWithValue("other", Guid.NewGuid());
                mutateDeliveryIdentity.Parameters.AddWithValue("id", sourceEvent.EventId);
                await Assert.ThrowsAsync<PostgresException>(() => mutateDeliveryIdentity.ExecuteNonQueryAsync());
                await using var resetRole = new NpgsqlCommand("RESET ROLE;", immutableGuard);
                await resetRole.ExecuteNonQueryAsync();
            }

            await using (var duplicateConnection = new NpgsqlConnection(connectionString))
            {
                await duplicateConnection.OpenAsync();
                await using var transaction = await duplicateConnection.BeginTransactionAsync();
                await outboxStore.EnqueueAsync(duplicateConnection, transaction, sourceEvent, CancellationToken.None);
                await transaction.CommitAsync();
            }

            var changedSubmission = sourceEvent with { OutcomeCode = "denied" };
            await using (var conflictConnection = new NpgsqlConnection(connectionString))
            {
                await conflictConnection.OpenAsync();
                await using var transaction = await conflictConnection.BeginTransactionAsync();
                await Assert.ThrowsAsync<AuditEventOutboxConflictException>(
                    () => outboxStore.EnqueueAsync(conflictConnection, transaction, changedSubmission, CancellationToken.None));
                await transaction.RollbackAsync();
            }

            var unexpectedWorkerRole = "audit_delivery_worker_extra_" + suffix;
            await ExecuteAsync(connectionString,
                $"CREATE ROLE {Q(unexpectedWorkerRole)} NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;");
            await ExecuteAsync(connectionString,
                $"GRANT {Q(unexpectedWorkerRole)} TO {Q(workerLogin)} WITH ADMIN FALSE, INHERIT FALSE, SET TRUE;");
            await Assert.ThrowsAsync<UnauthorizedAccessException>(() =>
                outboxStore.ClaimBatchAsync(
                    AuditEventOutboxWorkerIdentity.LogicalIdentity,
                    10,
                    TimeSpan.FromMinutes(1),
                    CancellationToken.None));
            await ExecuteAsync(connectionString,
                $"REVOKE {Q(unexpectedWorkerRole)} FROM {Q(workerLogin)};");
            await ExecuteAsync(connectionString, $"DROP ROLE {Q(unexpectedWorkerRole)};");

            var unexpectedWorkerLogin = "audit_delivery_worker_shadow_" + suffix;
            await ExecuteAsync(connectionString,
                $"CREATE ROLE {Q(unexpectedWorkerLogin)} LOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;");
            await ExecuteAsync(connectionString,
                $"GRANT {Q(workerAclRole)} TO {Q(unexpectedWorkerLogin)} WITH ADMIN FALSE, INHERIT FALSE, SET TRUE;");
            await Assert.ThrowsAsync<UnauthorizedAccessException>(() =>
                outboxStore.ClaimBatchAsync(
                    AuditEventOutboxWorkerIdentity.LogicalIdentity,
                    10,
                    TimeSpan.FromMinutes(1),
                    CancellationToken.None));
            await ExecuteAsync(connectionString,
                $"REVOKE {Q(workerAclRole)} FROM {Q(unexpectedWorkerLogin)};");
            await ExecuteAsync(connectionString, $"DROP ROLE {Q(unexpectedWorkerLogin)};");

            var ingestion = new AuditEventIngestionContractAdapter(appender);
            var ingestionBuilder = WebApplication.CreateBuilder();
            ingestionBuilder.WebHost.UseTestServer();
            ingestionBuilder.Configuration.AddInMemoryCollection(
                new Dictionary<string, string?>
                {
                    ["AuditSecurity:Ingestion:Enabled"] = "true"
                });
            ingestionBuilder.Services.AddSingleton<IAuditEventIngestionContract>(ingestion);

            await using var ingestionApp = ingestionBuilder.Build();
            // Record the endpoint result for useful diagnostics if the source cannot persist ACK.
            var lastIngestionStatusCode = 0;
            // The test-only marker stands in for a successful Kestrel mTLS handshake.
            // Production middleware sets this item only after validating the peer leaf/root
            // SHA-256 fingerprints, Client Authentication EKU and certificate chain.
            ingestionApp.Use(async (context, next) =>
            {
                var authenticated = context.Request.IsHttps
                    && string.Equals(
                        context.Request.Headers["X-Test-Machine-Authenticated"],
                        "test-only",
                        StringComparison.Ordinal);
                if (!authenticated)
                {
                    // Simulate the production certificate middleware's pre-endpoint rejection.
                    // This must short-circuit before the endpoint attempts to read any body bytes.
                    context.Response.StatusCode = StatusCodes.Status401Unauthorized;
                    await context.Response.WriteAsJsonAsync(
                        new { error = "machine_authentication_required" },
                        context.RequestAborted);
                    return;
                }

                context.Items[AuditSecurityMachineAuthenticationMiddleware.AuthenticatedItemKey] = true;
                await next(context);
                lastIngestionStatusCode = context.Response.StatusCode;
            });
            ingestionApp.MapAuditSecurityIngestion();
            await ingestionApp.StartAsync();

            // The real machine-auth middleware is independently tested to reject HTTPS
            // requests without a pinned client certificate before reading the body. Here we
            // exercise the authenticated HTTP route and end-to-end durable ACK path.
            using var ingestionHttpClient = ingestionApp.GetTestClient();
            ingestionHttpClient.BaseAddress = new Uri("https://audit.test/");
            ingestionHttpClient.DefaultRequestHeaders.Add("X-Test-Machine-Authenticated", "test-only");

            var dispatcher = new AuditEventOutboxDispatcher(
                outboxStore,
                new HttpAuditEventIngestionClient(ingestionHttpClient),
                TimeProvider.System,
                new AuditOutboxWorkerOptions(
                    BatchSize: 10,
                    LeaseDuration: TimeSpan.FromMinutes(1),
                    MaximumAttempts: 5,
                    MaximumEventAge: TimeSpan.FromDays(1),
                    InitialRetryDelay: TimeSpan.FromSeconds(1),
                    MaximumRetryDelay: TimeSpan.FromMinutes(1)));

            var dispatchResult = await dispatcher.DispatchBatchAsync(CancellationToken.None);
            var deliveryDiagnostic = await ScalarTextAsync(connectionString, $"""
                SELECT state || '|' || COALESCE(last_failure_code,'') || '|' || COALESCE(quarantine_reason,'')
                FROM {Q(sourceSchema)}.audit_outbox_delivery
                WHERE event_id=@id;
                """, sourceEvent.EventId);
            var centralEventCount = await ScalarAsync(connectionString,
                $"SELECT count(*) FROM {Q(auditSchema)}.events WHERE event_id=@id;", sourceEvent.EventId);
            var centralAcknowledgementCount = await ScalarAsync(connectionString,
                $"SELECT count(*) FROM {Q(auditSchema)}.acknowledgements WHERE event_id=@id;", sourceEvent.EventId);
            Assert.Equal(1, dispatchResult.Claimed);
            Assert.True(
                dispatchResult.Acknowledged == 1,
                $"Expected one durable ACK. Claimed={dispatchResult.Claimed}; Acknowledged={dispatchResult.Acknowledged}; Retried={dispatchResult.Retried}; Quarantined={dispatchResult.Quarantined}; HttpStatus={lastIngestionStatusCode}; SourceDelivery={deliveryDiagnostic}; CentralEvents={centralEventCount}; CentralAcknowledgements={centralAcknowledgementCount}.");
            Assert.Equal(0, dispatchResult.Retried);
            Assert.Equal(0, dispatchResult.Quarantined);
            Assert.Equal("ACKNOWLEDGED", await ScalarTextAsync(connectionString,
                $"SELECT state FROM {Q(sourceSchema)}.audit_outbox_delivery WHERE event_id=@id;", sourceEvent.EventId));
            Assert.Equal(1L, await ScalarAsync(connectionString,
                $"SELECT count(*) FROM {Q(auditSchema)}.events WHERE event_id=@id;", sourceEvent.EventId));
            Assert.Equal(1L, await ScalarAsync(connectionString,
                $"SELECT count(*) FROM {Q(auditSchema)}.acknowledgements WHERE event_id=@id;", sourceEvent.EventId));

            var noFurtherClaims = await outboxStore.ClaimBatchAsync(
                AuditEventOutboxWorkerIdentity.LogicalIdentity, 10, TimeSpan.FromMinutes(1), CancellationToken.None);
            Assert.Empty(noFurtherClaims);

            var expiringEvent = CreateSubmission(Guid.NewGuid(), streamId, "IdentityAccess");
            await using (var sourceConnection = new NpgsqlConnection(connectionString))
            {
                await sourceConnection.OpenAsync();
                await using var transaction = await sourceConnection.BeginTransactionAsync();
                await InsertSourceFactAsync(sourceConnection, transaction, sourceSchema, expiringEvent.EventId);
                await outboxStore.EnqueueAsync(sourceConnection, transaction, expiringEvent, CancellationToken.None);
                await transaction.CommitAsync();
            }

            var expiringLease = Assert.Single(await outboxStore.ClaimBatchAsync(
                AuditEventOutboxWorkerIdentity.LogicalIdentity, 10, TimeSpan.FromMilliseconds(100), CancellationToken.None));
            var expiringReceipt = await ingestion.AppendAsync(expiringLease.Submission, CancellationToken.None);
            await Task.Delay(TimeSpan.FromMilliseconds(250));
            await Assert.ThrowsAsync<AuditEventOutboxLeaseLostException>(
                () => outboxStore.MarkAcknowledgedAsync(expiringLease, expiringReceipt, CancellationToken.None));

            var reclaimedLease = Assert.Single(await outboxStore.ClaimBatchAsync(
                AuditEventOutboxWorkerIdentity.LogicalIdentity, 10, TimeSpan.FromMinutes(1), CancellationToken.None));
            await Assert.ThrowsAsync<AuditEventOutboxLeaseLostException>(
                () => outboxStore.MarkAcknowledgedAsync(expiringLease, expiringReceipt, CancellationToken.None));
            await outboxStore.MarkAcknowledgedAsync(reclaimedLease, expiringReceipt, CancellationToken.None);

            Assert.True((await verifier.VerifyAsync(streamId, CancellationToken.None)).IsValid);

            // Exercise the real Organization History-to-Audit mapper against the published
            // source-local Npgsql writer. These are isolated disposable test schemas and
            // synthetic accepted-registration fixtures, not production event registrations.
            var organizationHistory = CreateOrganizationFirstRunHistoryFacts();
            var historyIds = organizationHistory.Select(record => record.EventId).ToArray();
            var registrations = CreateOrganizationFirstRunAuditRegistrations();
            var organizationOutbox = new OrganizationFirstRunAuditOutbox(
                outboxStore,
                new OrganizationFirstRunAuditOutboxOptions
                {
                    AuditStreamId = streamId,
                    SourceModuleCode = "organization",
                    AcceptedRegistrationsByHistoryOperation = registrations
                });

            await using (var organizationRollbackConnection = new NpgsqlConnection(connectionString))
            {
                await organizationRollbackConnection.OpenAsync();
                await using var organizationRollback = await organizationRollbackConnection.BeginTransactionAsync();
                foreach (var record in organizationHistory)
                    await InsertSourceFactAsync(organizationRollbackConnection, organizationRollback, sourceSchema, record.EventId);
                await organizationOutbox.EnqueueAsync(
                    organizationRollbackConnection, organizationRollback, organizationHistory, CancellationToken.None);
                await organizationRollback.RollbackAsync();
            }

            Assert.Equal(0L, await ScalarAsync(connectionString,
                $"SELECT count(*) FROM {Q(sourceSchema)}.audit_outbox_events WHERE source_event_id=ANY(@ids);",
                historyIds));

            await using (var organizationConnection = new NpgsqlConnection(connectionString))
            {
                await organizationConnection.OpenAsync();
                await using var organizationTransaction = await organizationConnection.BeginTransactionAsync();
                foreach (var record in organizationHistory)
                    await InsertSourceFactAsync(organizationConnection, organizationTransaction, sourceSchema, record.EventId);
                await organizationOutbox.EnqueueAsync(
                    organizationConnection, organizationTransaction, organizationHistory, CancellationToken.None);
                await organizationTransaction.CommitAsync();
            }

            Assert.Equal(6L, await ScalarAsync(connectionString,
                $"SELECT count(*) FROM {Q(sourceSchema)}.audit_outbox_events WHERE source_event_id=ANY(@ids);",
                historyIds));
            Assert.Equal(6L, await ScalarAsync(connectionString,
                $"""
                SELECT count(*)
                FROM {Q(sourceSchema)}.audit_outbox_events e
                JOIN {Q(sourceSchema)}.audit_outbox_delivery d ON d.event_id=e.event_id
                WHERE e.source_event_id=ANY(@ids)
                  AND d.state='PENDING'
                  AND e.source_module_code='organization'
                  AND jsonb_typeof(e.metadata_json)='object'
                  AND NOT EXISTS (SELECT 1 FROM jsonb_each(e.metadata_json))
                  AND e.causation_id IS NULL;
                """,
                historyIds));

            var storedEventTypes = new Dictionary<Guid, string>();
            await using (var verifyOrganizationOutbox = new NpgsqlConnection(connectionString))
            {
                await verifyOrganizationOutbox.OpenAsync();
                await using var verify = new NpgsqlCommand(
                    $"""
                    SELECT source_event_id,event_type_code,actor_id,subject_id,metadata_json::text
                    FROM {Q(sourceSchema)}.audit_outbox_events
                    WHERE source_event_id=ANY(@ids);
                    """,
                    verifyOrganizationOutbox);
                verify.Parameters.AddWithValue("ids", historyIds);
                await using var reader = await verify.ExecuteReaderAsync();
                while (await reader.ReadAsync())
                {
                    var sourceEventId = reader.GetGuid(0);
                    var record = organizationHistory.Single(item => item.EventId == sourceEventId);
                    Assert.Equal(record.Actor.Value, reader.GetGuid(2));
                    var isOwnerAssignment = record.ApprovalMode == OrganizationHistoryApprovalMode.ProductOwnerDirect;
                    Assert.Equal(isOwnerAssignment, !reader.IsDBNull(3));
                    if (isOwnerAssignment)
                        Assert.Equal(record.Subject!.Value.Value, reader.GetGuid(3));
                    Assert.Equal("{}", reader.GetString(4));
                    storedEventTypes.Add(sourceEventId, reader.GetString(1));
                }
            }

            var expectedEventTypes = CreateOrganizationFirstRunEventTypes();
            Assert.Equal(6, storedEventTypes.Count);
            foreach (var record in organizationHistory)
                Assert.Equal(expectedEventTypes[record.OperationCode], storedEventTypes[record.EventId]);
        }
        finally
        {
            await using var cleanup = new NpgsqlConnection(connectionString);
            await cleanup.OpenAsync();
            await using var command = new NpgsqlCommand(
                $"DROP SCHEMA IF EXISTS {Q(sourceSchema)} CASCADE; DROP SCHEMA IF EXISTS {Q(auditSchema)} CASCADE; " +
                $"REVOKE CONNECT ON DATABASE {Q(databaseName)} FROM {Q(ingestionLogin)}, {Q(workerLogin)}; " +
                $"REVOKE {Q(ingestionAclRole)} FROM {Q(ingestionLogin)}; " +
                $"REVOKE {Q(workerAclRole)} FROM {Q(workerLogin)}; " +
                $"DROP ROLE IF EXISTS {Q(ingestionLogin)}; DROP ROLE IF EXISTS {Q(ingestionAclRole)}; " +
                $"DROP ROLE IF EXISTS {Q(workerLogin)}; DROP ROLE IF EXISTS {Q(workerAclRole)};", cleanup);
            await command.ExecuteNonQueryAsync();
        }
    }

    private static IReadOnlyDictionary<string, string> CreateOrganizationFirstRunEventTypes() =>
        new Dictionary<string, string>(StringComparer.Ordinal)
        {
            ["organization.first.run.created"] = "organization.first.run.root.created",
            ["organization.unit.first.run.created"] = "organization.first.run.shop.unit.created",
            ["organization.branch.first.run.created"] = "organization.first.run.main.branch.created",
            ["organization.warehouse.first.run.created"] = "organization.first.run.default.warehouse.created",
            ["organization.assignment.branch.first.run.created"] = "organization.first.run.product.owner.direct.branch.assignment.created",
            ["organization.assignment.warehouse.first.run.created"] = "organization.first.run.product.owner.direct.warehouse.assignment.created"
        };

    private static IReadOnlyDictionary<string, OrganizationFirstRunAuditEventRegistration>
        CreateOrganizationFirstRunAuditRegistrations()
    {
        var eventTypes = CreateOrganizationFirstRunEventTypes();
        return eventTypes.ToDictionary(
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
    }

    private static List<OrganizationHistoryRecord> CreateOrganizationFirstRunHistoryFacts()
    {
        var owner = AccountReference.From(Guid.CreateVersion7());
        var correlation = Guid.CreateVersion7();
        var facts = new (string Operation, OrganizationResourceKind Kind, OrganizationHistoryApprovalMode Mode, bool OwnerSubject)[]
        {
            ("organization.first.run.created", OrganizationResourceKind.Organization, OrganizationHistoryApprovalMode.NotRequired, false),
            ("organization.unit.first.run.created", OrganizationResourceKind.OrganizationUnit, OrganizationHistoryApprovalMode.NotRequired, false),
            ("organization.branch.first.run.created", OrganizationResourceKind.Branch, OrganizationHistoryApprovalMode.NotRequired, false),
            ("organization.warehouse.first.run.created", OrganizationResourceKind.Warehouse, OrganizationHistoryApprovalMode.NotRequired, false),
            ("organization.assignment.branch.first.run.created", OrganizationResourceKind.AccountBranchAssignment, OrganizationHistoryApprovalMode.ProductOwnerDirect, true),
            ("organization.assignment.warehouse.first.run.created", OrganizationResourceKind.AccountWarehouseAssignment, OrganizationHistoryApprovalMode.ProductOwnerDirect, true)
        };

        return facts.Select(fact =>
        {
            AccountReference? subject = fact.OwnerSubject ? owner : null;
            return OrganizationHistoryRecord.Create(
                Guid.CreateVersion7(),
                owner,
                subject,
                null,
                fact.Mode,
                new OrganizationResourceReference(fact.Kind, Guid.CreateVersion7()),
                fact.Operation,
                "Disposable Organization Outbox integration proof",
                DateTimeOffset.UtcNow,
                DateTimeOffset.UtcNow,
                1,
                "organization-first-run:" + fact.Operation + ":" + Guid.NewGuid().ToString("N"),
                correlation,
                [OrganizationHistoryChange.Create(OrganizationHistoryField.StatusCode, null, "ACTIVE")]);
        }).ToList();
    }

    private static async Task CreateAuditSchemaAsync(string cs, string schema)
    {
        await ExecuteAsync(cs, $"CREATE SCHEMA {Q(schema)};");
        await ExecuteAsync(cs, $"""
            CREATE TABLE {Q(schema)}.stream_heads
            (
                audit_stream_id uuid PRIMARY KEY,
                last_sequence bigint NOT NULL DEFAULT 0 CHECK(last_sequence>=0),
                head_hash bytea NOT NULL CHECK(octet_length(head_hash)=32),
                updated_at_utc timestamptz NOT NULL DEFAULT clock_timestamp()
            );
            """);
        await ExecuteAsync(cs, $"""
            CREATE TABLE {Q(schema)}.events
            (
                event_id uuid PRIMARY KEY,
                audit_stream_id uuid NOT NULL,
                schema_version smallint NOT NULL,
                canonicalization_version smallint NOT NULL,
                hash_algorithm_code text NOT NULL,
                event_type_code text NOT NULL,
                occurred_at_utc timestamptz NOT NULL,
                actor_type_code text NOT NULL,
                actor_id uuid NOT NULL,
                subject_type_code text NULL,
                subject_id uuid NULL,
                source_module_code text NOT NULL,
                source_event_id uuid NOT NULL,
                correlation_id uuid NOT NULL,
                causation_id uuid NULL,
                outcome_code text NOT NULL,
                metadata_json jsonb NOT NULL,
                stream_sequence bigint NOT NULL CHECK(stream_sequence>0),
                recorded_at_utc timestamptz NOT NULL,
                intent_digest bytea NOT NULL CHECK(octet_length(intent_digest)=32),
                previous_event_hash bytea NOT NULL CHECK(octet_length(previous_event_hash)=32),
                canonical_payload bytea NOT NULL,
                event_hash bytea NOT NULL CHECK(octet_length(event_hash)=32),
                CONSTRAINT uq_events_stream_sequence UNIQUE(audit_stream_id,stream_sequence),
                CONSTRAINT uq_events_event_stream_sequence UNIQUE(event_id,audit_stream_id,stream_sequence),
                CONSTRAINT fk_events_stream FOREIGN KEY(audit_stream_id) REFERENCES {Q(schema)}.stream_heads(audit_stream_id)
            );
            """);
        await ExecuteAsync(cs, $"""
            CREATE TABLE {Q(schema)}.acknowledgements
            (
                event_id uuid PRIMARY KEY,
                audit_stream_id uuid NOT NULL,
                stream_sequence bigint NOT NULL CHECK(stream_sequence>0),
                contract_version varchar(32) NOT NULL,
                intent_digest bytea NOT NULL CHECK(octet_length(intent_digest)=32),
                event_hash bytea NOT NULL CHECK(octet_length(event_hash)=32),
                acknowledged_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
                CONSTRAINT uq_acknowledgements_stream_sequence UNIQUE(audit_stream_id,stream_sequence),
                CONSTRAINT fk_acknowledgements_event
                    FOREIGN KEY(event_id,audit_stream_id,stream_sequence)
                    REFERENCES {Q(schema)}.events(event_id,audit_stream_id,stream_sequence)
            );
            """);
    }

    private static async Task CreateSourceOutboxSchemaAsync(string cs, string schema)
    {
        await ExecuteAsync(cs, $"CREATE SCHEMA {Q(schema)};");
        await ExecuteAsync(cs, $"""
            CREATE TABLE {Q(schema)}.source_fact(event_id uuid PRIMARY KEY);
            """);
        await ExecuteAsync(cs, $"""
            CREATE TABLE {Q(schema)}.audit_outbox_events
            (
                event_id uuid PRIMARY KEY,
                audit_stream_id uuid NOT NULL,
                schema_version smallint NOT NULL,
                canonicalization_version smallint NOT NULL,
                hash_algorithm_code text NOT NULL,
                event_type_code text NOT NULL,
                occurred_at_utc timestamptz NOT NULL,
                actor_type_code text NOT NULL,
                actor_id uuid NOT NULL,
                subject_type_code text NULL,
                subject_id uuid NULL,
                source_module_code text NOT NULL,
                source_event_id uuid NOT NULL,
                correlation_id uuid NOT NULL,
                causation_id uuid NULL,
                outcome_code text NOT NULL,
                metadata_json jsonb NOT NULL,
                contract_version text NOT NULL,
                intent_digest bytea NOT NULL CHECK(octet_length(intent_digest)=32),
                created_at_utc timestamptz NOT NULL DEFAULT clock_timestamp()
            );
            """);
        await ExecuteAsync(cs, $"""
            CREATE TABLE {Q(schema)}.audit_outbox_delivery
            (
                event_id uuid PRIMARY KEY REFERENCES {Q(schema)}.audit_outbox_events(event_id),
                state text NOT NULL DEFAULT 'PENDING' CHECK(state IN ('PENDING','IN_FLIGHT','ACKNOWLEDGED','QUARANTINED')),
                attempts integer NOT NULL DEFAULT 0 CHECK(attempts>=0),
                next_attempt_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
                lease_expires_at_utc timestamptz NULL,
                lease_token uuid NULL,
                claimed_by text NULL,
                ack_reference text NULL,
                last_failure_code text NULL,
                quarantine_reason text NULL,
                quarantined_at_utc timestamptz NULL,
                updated_at_utc timestamptz NOT NULL DEFAULT clock_timestamp()
            );
            """);
    }

    private static async Task CreateIngestionRoleAsync(
        string cs,
        string auditSchema,
        string login,
        string aclRole,
        string password)
    {
        await ExecuteAsync(cs, $"""
            CREATE ROLE {Q(aclRole)} NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
            """);
        await ExecuteAsync(cs, $"""
            CREATE ROLE {Q(login)} LOGIN INHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS
            PASSWORD '{password}';
            """);
        await ExecuteAsync(cs, $"GRANT {Q(aclRole)} TO {Q(login)} WITH ADMIN FALSE, INHERIT TRUE, SET TRUE;");
        var databaseName = new NpgsqlConnectionStringBuilder(cs).Database;
        if (string.IsNullOrWhiteSpace(databaseName))
            throw new InvalidOperationException("The disposable PostgreSQL database name is required.");
        await ExecuteAsync(cs, $"GRANT CONNECT ON DATABASE {Q(databaseName)} TO {Q(login)};");
        await ExecuteAsync(cs, $"GRANT USAGE ON SCHEMA {Q(auditSchema)} TO {Q(aclRole)};");
        await ExecuteAsync(cs, $"GRANT SELECT, INSERT, UPDATE ON {Q(auditSchema)}.stream_heads TO {Q(aclRole)};");
        await ExecuteAsync(cs, $"GRANT SELECT, INSERT ON {Q(auditSchema)}.events TO {Q(aclRole)};");
        await ExecuteAsync(cs, $"GRANT SELECT, INSERT ON {Q(auditSchema)}.acknowledgements TO {Q(aclRole)};");
    }

    private static async Task AssertIngestionLeastPrivilegeAsync(
        string connectionString,
        string auditSchema,
        string sourceSchema)
    {
        await using var connection = new NpgsqlConnection(connectionString);
        await connection.OpenAsync();
        await using var command = new NpgsqlCommand(
            """
            SELECT
                session_user = 'audit_security_ingest'
                AND NOT r.rolsuper
                AND NOT r.rolcreatedb
                AND NOT r.rolcreaterole
                AND NOT r.rolreplication
                AND NOT r.rolbypassrls
                AND has_schema_privilege(session_user, @audit_schema, 'USAGE')
                AND NOT has_schema_privilege(session_user, @audit_schema, 'CREATE')
                AND has_table_privilege(session_user, @stream_heads, 'SELECT')
                AND has_table_privilege(session_user, @stream_heads, 'INSERT')
                AND has_table_privilege(session_user, @stream_heads, 'UPDATE')
                AND NOT has_table_privilege(session_user, @stream_heads, 'DELETE')
                AND has_table_privilege(session_user, @events, 'SELECT')
                AND has_table_privilege(session_user, @events, 'INSERT')
                AND NOT has_table_privilege(session_user, @events, 'UPDATE')
                AND NOT has_table_privilege(session_user, @events, 'DELETE')
                AND has_table_privilege(session_user, @acknowledgements, 'SELECT')
                AND has_table_privilege(session_user, @acknowledgements, 'INSERT')
                AND NOT has_table_privilege(session_user, @acknowledgements, 'UPDATE')
                AND NOT has_table_privilege(session_user, @acknowledgements, 'DELETE')
                AND NOT has_schema_privilege(session_user, @source_schema, 'USAGE')
            FROM pg_roles r
            WHERE r.rolname = session_user;
            """,
            connection);
        command.Parameters.AddWithValue("audit_schema", auditSchema);
        command.Parameters.AddWithValue("source_schema", sourceSchema);
        command.Parameters.AddWithValue("stream_heads", $"{auditSchema}.stream_heads");
        command.Parameters.AddWithValue("events", $"{auditSchema}.events");
        command.Parameters.AddWithValue("acknowledgements", $"{auditSchema}.acknowledgements");
        Assert.True((bool)(await command.ExecuteScalarAsync())!);

        await using var cannotReadOutbox = new NpgsqlCommand(
            $"SELECT state FROM {Q(sourceSchema)}.audit_outbox_delivery LIMIT 1;",
            connection);
        var outboxDenied = await Assert.ThrowsAsync<PostgresException>(
            () => cannotReadOutbox.ExecuteScalarAsync());
        Assert.Equal("42501", outboxDenied.SqlState);

        await using var cannotMutateEvents = new NpgsqlCommand(
            $"UPDATE {Q(auditSchema)}.events SET outcome_code='tampered' WHERE false;",
            connection);
        var eventUpdateDenied = await Assert.ThrowsAsync<PostgresException>(
            () => cannotMutateEvents.ExecuteNonQueryAsync());
        Assert.Equal("42501", eventUpdateDenied.SqlState);

        await using var cannotDeleteAcknowledgements = new NpgsqlCommand(
            $"DELETE FROM {Q(auditSchema)}.acknowledgements WHERE false;",
            connection);
        var acknowledgementDeleteDenied = await Assert.ThrowsAsync<PostgresException>(
            () => cannotDeleteAcknowledgements.ExecuteNonQueryAsync());
        Assert.Equal("42501", acknowledgementDeleteDenied.SqlState);
    }

    private static async Task CreateWorkerRoleAsync(
        string cs, string schema, string login, string aclRole, string password)
    {
        await ExecuteAsync(cs, $"""
            CREATE ROLE {Q(aclRole)} NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
            """);
        await ExecuteAsync(cs, $"""
            CREATE ROLE {Q(login)} LOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS
            PASSWORD '{password}';
            """);
        await ExecuteAsync(cs, $"GRANT {Q(aclRole)} TO {Q(login)} WITH ADMIN FALSE, INHERIT FALSE, SET TRUE;");
        var databaseName = new NpgsqlConnectionStringBuilder(cs).Database;
        if (string.IsNullOrWhiteSpace(databaseName))
            throw new InvalidOperationException("The disposable PostgreSQL database name is required.");
        await ExecuteAsync(cs, $"GRANT CONNECT ON DATABASE {Q(databaseName)} TO {Q(login)};");
        await ExecuteAsync(cs, $"GRANT USAGE ON SCHEMA {Q(schema)} TO {Q(aclRole)};");
        await ExecuteAsync(cs, $"GRANT SELECT ON {Q(schema)}.audit_outbox_events TO {Q(aclRole)};");
        await ExecuteAsync(cs, $"GRANT SELECT ON {Q(schema)}.audit_outbox_delivery TO {Q(aclRole)};");
        await ExecuteAsync(cs, $"""
            GRANT UPDATE
            (
                state, attempts, next_attempt_at_utc, lease_expires_at_utc, lease_token,
                claimed_by, ack_reference, last_failure_code, quarantine_reason,
                quarantined_at_utc, updated_at_utc
            )
            ON {Q(schema)}.audit_outbox_delivery TO {Q(aclRole)};
            """);
    }

    private static async Task InsertSourceFactAsync(
        NpgsqlConnection connection, NpgsqlTransaction transaction, string schema, Guid eventId)
    {
        await using var command = new NpgsqlCommand(
            $"INSERT INTO {Q(schema)}.source_fact(event_id) VALUES (@id);", connection, transaction);
        command.Parameters.AddWithValue("id", eventId);
        await command.ExecuteNonQueryAsync();
    }

    private static AuditEventSubmission ToSubmission(AuditEventIntent intent) => new(
        intent.EventId, intent.AuditStreamId, intent.SchemaVersion, intent.CanonicalizationVersion,
        intent.HashAlgorithmCode, intent.EventTypeCode, intent.OccurredAtUtc, intent.ActorTypeCode,
        intent.ActorId, intent.SubjectTypeCode, intent.SubjectId, intent.SourceModuleCode,
        intent.SourceEventId, intent.CorrelationId, intent.CausationId, intent.OutcomeCode,
        intent.Metadata, ModuleContractVersion.Current);

    private static AuditEventIntent CreateIntent(Guid streamId, Guid eventId, string eventType) => new(
        eventId, streamId, 1, 1, "SHA-256", eventType,
        DateTimeOffset.UtcNow, "service", Guid.NewGuid(), null, null,
        "AuditSecurityTest", Guid.NewGuid(), Guid.NewGuid(), null, "succeeded",
        new Dictionary<string, string>());

    private static AuditEventSubmission CreateSubmission(Guid eventId, Guid streamId, string sourceModule) => new(
        eventId, streamId, 1, 1, "SHA-256", "identity.login.succeeded",
        DateTimeOffset.UtcNow, "account", Guid.NewGuid(), null, null,
        sourceModule, Guid.NewGuid(), Guid.NewGuid(), null, "succeeded",
        new Dictionary<string, string>(), ModuleContractVersion.Current);

    private static async Task ExecuteAsync(string cs, string sql)
    {
        await using var connection = new NpgsqlConnection(cs);
        await connection.OpenAsync();
        await using var command = new NpgsqlCommand(sql, connection);
        await command.ExecuteNonQueryAsync();
    }

    private static async Task<long> ScalarAsync(string cs, string sql, Guid id)
    {
        await using var connection = new NpgsqlConnection(cs);
        await connection.OpenAsync();
        await using var command = new NpgsqlCommand(sql, connection);
        command.Parameters.AddWithValue("id", id);
        return Convert.ToInt64(await command.ExecuteScalarAsync());
    }

    private static async Task<long> ScalarAsync(string cs, string sql, Guid[] ids)
    {
        await using var connection = new NpgsqlConnection(cs);
        await connection.OpenAsync();
        await using var command = new NpgsqlCommand(sql, connection);
        command.Parameters.AddWithValue("ids", ids);
        return Convert.ToInt64(await command.ExecuteScalarAsync());
    }

    private static async Task<string> ScalarTextAsync(string cs, string sql, Guid id)
    {
        await using var connection = new NpgsqlConnection(cs);
        await connection.OpenAsync();
        await using var command = new NpgsqlCommand(sql, connection);
        command.Parameters.AddWithValue("id", id);
        return (string)(await command.ExecuteScalarAsync()
            ?? throw new InvalidOperationException("Expected scalar row was not found."));
    }

    private static string Q(string identifier) => "\"" + identifier + "\"";

}
