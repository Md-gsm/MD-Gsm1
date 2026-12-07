using MDGsm.Organization.Application;
using MDGsm.Organization.Domain;
using MDGsm.Organization.Infrastructure;
using Npgsql;
using Xunit;

namespace MDGsm.Domain.Tests.Organization;

public sealed class PostgresOrganizationAdaptersIntegrationTests
{
    [Fact, Trait("Category", "Integration")]
    public async Task History_writer_reader_rollback_and_idempotent_replay_use_the_caller_transaction()
    {
        await using var dataSource = await OpenMarkedDataSourceAsync();
        var unitOfWork = new PostgresOrganizationUnitOfWork(dataSource);
        var history = new PostgresOrganizationHistoryStore(dataSource);
        var resource = NewResource();
        var idempotencyKey = "history-" + Guid.CreateVersion7().ToString("N");
        var record = NewHistoryRecord(resource, idempotencyKey, "Old branch", "New branch");

        await using (var transaction = await unitOfWork.BeginAsync(CancellationToken.None))
        {
            var postgres = Assert.IsAssignableFrom<IPostgresOrganizationTransaction>(transaction);
            Assert.Same(postgres.Connection, postgres.Transaction.Connection);
            await history.AppendAsync(record, transaction, CancellationToken.None);
            await transaction.RollbackAsync(CancellationToken.None);
        }

        Assert.Empty(await history.ReadByResourceAsync(resource, null, 20, CancellationToken.None));

        await using (var transaction = await unitOfWork.BeginAsync(CancellationToken.None))
        {
            await history.AppendAsync(record, transaction, CancellationToken.None);
            await transaction.CommitAsync(CancellationToken.None);
        }

        await using (var transaction = await unitOfWork.BeginAsync(CancellationToken.None))
        {
            // Exact replay is a no-op; it cannot create a second header or changeset.
            await history.AppendAsync(record, transaction, CancellationToken.None);
            await transaction.CommitAsync(CancellationToken.None);
        }

        var rows = await history.ReadByResourceAsync(resource, null, 20, CancellationToken.None);
        var single = Assert.Single(rows);
        Assert.Equal(record.EventId, single.EventId);
        Assert.Equal(record.AggregateVersion, single.AggregateVersion);
        Assert.Equal(record.Changes[0].BeforeValue, single.Changes[0].BeforeValue);
        Assert.Equal(record.Changes[0].AfterValue, single.Changes[0].AfterValue);

        var changedPayload = NewHistoryRecord(resource, idempotencyKey, "Old branch", "Conflicting branch");
        await using (var transaction = await unitOfWork.BeginAsync(CancellationToken.None))
        {
            await Assert.ThrowsAsync<InvalidOperationException>(async () =>
                await history.AppendAsync(changedPayload, transaction, CancellationToken.None));
            await transaction.RollbackAsync(CancellationToken.None);
        }
        Assert.Single(await history.ReadByResourceAsync(resource, null, 20, CancellationToken.None));
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Legal_hold_store_round_trips_decision_chain_idempotency_and_protective_evaluation()
    {
        await using var dataSource = await OpenMarkedDataSourceAsync();
        var unitOfWork = new PostgresOrganizationUnitOfWork(dataSource);
        var store = new PostgresOrganizationLegalHoldStore(dataSource);
        var resource = NewResource();
        var now = UtcNow();
        var requester = NewAccount();
        var idempotencyKey = "request-" + Guid.CreateVersion7().ToString("N");
        var hold = OrganizationLegalHoldCase.Request(
            Guid.CreateVersion7(), resource, requester, "integration hold",
            "test/request/" + Guid.CreateVersion7().ToString("N"), idempotencyKey, now);

        await using (var transaction = await unitOfWork.BeginAsync(CancellationToken.None))
        {
            await store.AddAsync(hold, transaction, CancellationToken.None);
            await store.RecordAsync(resource, idempotencyKey, new string('a', 64),
                hold.Id, transaction, CancellationToken.None);
            await InsertCompleteCoverageAsync(transaction, resource, now);
            await transaction.CommitAsync(CancellationToken.None);
        }

        var verifier = NewAccount();
        var decisionActor = NewAccount();
        await using (var transaction = await unitOfWork.BeginAsync(CancellationToken.None))
        {
            var persisted = await store.GetAsync(hold.Id, transaction, CancellationToken.None);
            Assert.NotNull(persisted);
            Assert.Equal(OrganizationLegalHoldCaseState.Pending, persisted!.State);
            Assert.Single(persisted.Decisions);

            var replay = await store.FindAsync(resource, idempotencyKey, transaction, CancellationToken.None);
            Assert.NotNull(replay);
            Assert.Equal(hold.Id, replay!.ResultId);
            Assert.Equal(new string('a', 64), replay.Fingerprint);

            persisted.Activate(
                new OrganizationLegalHoldAuthorityEvidence(
                    "integration-only-authority",
                    "test/authority/" + Guid.CreateVersion7().ToString("N"),
                    new string('b', 64),
                    verifier,
                    now.AddMinutes(1)),
                decisionActor,
                "integration authority confirmation",
                now.AddMinutes(1),
                expectedVersion: 1);

            await store.UpdateAsync(persisted, 1, transaction, CancellationToken.None);
            await store.RecordAsync(resource,
                "activate-" + Guid.CreateVersion7().ToString("N"),
                new string('c', 64), hold.Id, transaction, CancellationToken.None);
            await transaction.CommitAsync(CancellationToken.None);
        }

        await using (var transaction = await unitOfWork.BeginAsync(CancellationToken.None))
        {
            var cases = await store.ReadByResourceAsync(resource, transaction, CancellationToken.None);
            var active = Assert.Single(cases);
            Assert.Equal(OrganizationLegalHoldCaseState.Active, active.State);
            Assert.Equal(2, active.Version);
            Assert.Equal(2, active.Decisions.Count);
            Assert.NotNull(active.Decisions[1].AuthorityEvidence);

            var evaluation = await store.EvaluateAsync(resource, transaction, CancellationToken.None);
            Assert.Equal(OrganizationLegalHoldState.Active, evaluation.State);
            Assert.False(evaluation.IsAuthoritativelyClear);
        }
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Retention_reader_loads_exact_resource_evidence_on_the_same_transaction()
    {
        await using var dataSource = await OpenMarkedDataSourceAsync();
        var unitOfWork = new PostgresOrganizationUnitOfWork(dataSource);
        var retentionReader = new PostgresOrganizationRetentionEvidenceReader();
        var holdStore = new PostgresOrganizationLegalHoldStore(dataSource);
        var resource = NewResource();
        var scheduleId = Guid.CreateVersion7();
        var classificationId = Guid.CreateVersion7();
        var triggerId = Guid.CreateVersion7();
        var verifier = NewAccount();
        var now = UtcNow();
        var changedAt = new DateTimeOffset(2015, 4, 1, 0, 0, 0, TimeSpan.Zero);
        var scheduleVersion = OrganizationRetentionPolicyEvaluator.AcceptedScheduleVersion;
        var scheduleCode = "integration-" + resource.Id.ToString("N");

        await using (var transaction = await unitOfWork.BeginAsync(CancellationToken.None))
        {
            var postgres = Assert.IsAssignableFrom<IPostgresOrganizationTransaction>(transaction);

            await using (var schedule = new NpgsqlCommand("""
                INSERT INTO organization.retention_schedules
                    (schedule_id, schedule_code, schedule_version, authority_status,
                     approval_reference, approved_by_reference, approved_at_utc,
                     legal_classification_confirmed)
                VALUES
                    (@id, @code, @version, 'INTERNAL_BASELINE',
                     'test-only', 'test-records-owner', @approved_at, false);
                """, postgres.Connection, postgres.Transaction))
            {
                schedule.Parameters.AddWithValue("id", scheduleId);
                schedule.Parameters.AddWithValue("code", scheduleCode);
                schedule.Parameters.AddWithValue("version", scheduleVersion);
                schedule.Parameters.AddWithValue("approved_at", now);
                await schedule.ExecuteNonQueryAsync();
            }

            await using (var rule = new NpgsqlCommand("""
                INSERT INTO organization.retention_schedule_rules
                    (schedule_id, record_class, trigger_kind, retention_period_years)
                VALUES (@schedule_id, 2, 'SENSITIVE_CHANGE', 10);
                """, postgres.Connection, postgres.Transaction))
            {
                rule.Parameters.AddWithValue("schedule_id", scheduleId);
                await rule.ExecuteNonQueryAsync();
            }

            await using (var classification = new NpgsqlCommand("""
                INSERT INTO organization.retention_classification_evidence
                    (classification_evidence_id, resource_kind, resource_id, classification_version,
                     schedule_id, schedule_version, approval_reference, approved_by_reference,
                     approved_at_utc, legal_classification_confirmed)
                VALUES
                    (@id, @kind, @resource, 1, @schedule_id, @schedule_version,
                     'test-only-classification', 'test-records-owner', @approved_at, false);
                """, postgres.Connection, postgres.Transaction))
            {
                classification.Parameters.AddWithValue("id", classificationId);
                classification.Parameters.AddWithValue("kind", (short)resource.Kind);
                classification.Parameters.AddWithValue("resource", resource.Id);
                classification.Parameters.AddWithValue("schedule_id", scheduleId);
                classification.Parameters.AddWithValue("schedule_version", scheduleVersion);
                classification.Parameters.AddWithValue("approved_at", now);
                await classification.ExecuteNonQueryAsync();
            }

            await using (var classRow = new NpgsqlCommand("""
                INSERT INTO organization.retention_classification_classes
                    (classification_evidence_id, resource_kind, resource_id, schedule_id, record_class)
                VALUES (@classification_id, @kind, @resource, @schedule_id, 2);
                """, postgres.Connection, postgres.Transaction))
            {
                classRow.Parameters.AddWithValue("classification_id", classificationId);
                classRow.Parameters.AddWithValue("kind", (short)resource.Kind);
                classRow.Parameters.AddWithValue("resource", resource.Id);
                classRow.Parameters.AddWithValue("schedule_id", scheduleId);
                await classRow.ExecuteNonQueryAsync();
            }

            await using (var trigger = new NpgsqlCommand("""
                INSERT INTO organization.retention_trigger_evidence
                    (trigger_evidence_id, resource_kind, resource_id, trigger_version,
                     classification_evidence_id, sensitive_change_recorded_at_utc,
                     is_linked_to_commercial_financial_evidence, source_module_code,
                     source_record_reference, source_evidence_sha256,
                     verified_by_account_id, verified_at_utc)
                VALUES
                    (@id, @kind, @resource, 1, @classification_id, @changed_at,
                     false, 'organization.integration', @source_ref, @digest, @verifier, @verified_at);
                """, postgres.Connection, postgres.Transaction))
            {
                trigger.Parameters.AddWithValue("id", triggerId);
                trigger.Parameters.AddWithValue("kind", (short)resource.Kind);
                trigger.Parameters.AddWithValue("resource", resource.Id);
                trigger.Parameters.AddWithValue("classification_id", classificationId);
                trigger.Parameters.AddWithValue("changed_at", changedAt);
                trigger.Parameters.AddWithValue("source_ref", "test-trigger/" + triggerId.ToString("N"));
                trigger.Parameters.AddWithValue("digest", new string('d', 64));
                trigger.Parameters.AddWithValue("verifier", verifier.Value);
                trigger.Parameters.AddWithValue("verified_at", now);
                await trigger.ExecuteNonQueryAsync();
            }

            await InsertCompleteCoverageAsync(transaction, resource, now);
            await transaction.CommitAsync(CancellationToken.None);
        }

        await using (var transaction = await unitOfWork.BeginAsync(CancellationToken.None))
        {
            var evidence = await retentionReader.ReadAsync(resource, transaction, CancellationToken.None);
            Assert.NotNull(evidence);
            Assert.NotNull(evidence!.Classification);
            Assert.Contains(OrganizationRetentionClass.SensitivePermissionRoleOwnershipChange,
                evidence.Classification!.RecordClasses);
            Assert.Equal(scheduleVersion, evidence.Classification.ScheduleVersion);
            Assert.Equal(changedAt, evidence.SensitiveChangeRecordedAtUtc);
            Assert.False(evidence.Classification.LegalClassificationConfirmed);

            var service = new OrganizationRetentionPolicyService(retentionReader, holdStore);
            var result = await service.EvaluateAsync(resource, now, transaction, CancellationToken.None);
            Assert.Equal(OrganizationRetentionStatus.LegalClassificationRequired, result.Status);
            Assert.False(result.CanDispose);
        }
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Atomic_operation_commits_history_hold_retention_and_idempotency_on_one_transaction()
    {
        await using var dataSource = await OpenMarkedDataSourceAsync();
        var resource = NewResource();
        var now = UtcNow();
        var operationKey = "atomic-commit-" + Guid.CreateVersion7().ToString("N");
        var context = NewOperationContext(operationKey, now);

        await using (var seedTransaction = await new PostgresOrganizationUnitOfWork(dataSource).BeginAsync(CancellationToken.None))
        {
            await InsertCompleteCoverageAsync(seedTransaction, resource, now);
            await seedTransaction.CommitAsync(CancellationToken.None);
        }

        var store = new PostgresOrganizationLegalHoldStore(dataSource);
        var historyStore = new PostgresOrganizationHistoryStore(dataSource);
        var unitOfWork = new CapturingUnitOfWork(new PostgresOrganizationUnitOfWork(dataSource));
        var evidenceReader = new CapturingRetentionEvidenceReader(new PostgresOrganizationRetentionEvidenceReader());
        var holdPolicy = new CapturingLegalHoldPolicy(store);
        var retention = new OrganizationRetentionPolicyService(evidenceReader, holdPolicy);
        var historyWriter = new CapturingHistoryWriter(historyStore);
        var operation = new OrganizationAtomicOperationService(unitOfWork, store, retention, historyWriter);

        IOrganizationTransaction? mutationTransaction = null;
        var holdId = Guid.CreateVersion7();
        var holdKey = "hold-" + Guid.CreateVersion7().ToString("N");
        var result = await operation.ExecuteAsync(
            context,
            resource,
            "branch.renamed",
            "before=Old branch;after=New branch",
            requiresDisposalAuthorization: false,
            async (transaction, cancellationToken) =>
            {
                mutationTransaction = transaction;
                var hold = OrganizationLegalHoldCase.Request(
                    holdId, resource, NewAccount(), "atomic operation hold",
                    "test/atomic/" + Guid.CreateVersion7().ToString("N"), holdKey, now);
                await store.AddAsync(hold, transaction, cancellationToken);
                return NewOperationHistoryRecord(context, resource, "branch.renamed", "Old branch", "New branch");
            },
            CancellationToken.None);

        Assert.Equal(OrganizationAtomicOperationStatus.Committed, result.Status);
        Assert.True(result.IsSuccess);
        Assert.NotNull(result.ResultId);
        Assert.NotNull(result.Retention);
        Assert.Equal(OrganizationRetentionStatus.Unclassified, result.Retention!.Status);
        Assert.Equal(1, unitOfWork.BeginCount);
        Assert.NotNull(unitOfWork.LastTransaction);
        Assert.Same(unitOfWork.LastTransaction, mutationTransaction);
        Assert.Same(unitOfWork.LastTransaction, evidenceReader.LastTransaction);
        Assert.Same(unitOfWork.LastTransaction, holdPolicy.LastTransaction);
        Assert.Same(unitOfWork.LastTransaction, historyWriter.LastTransaction);

        var postgres = Assert.IsAssignableFrom<IPostgresOrganizationTransaction>(unitOfWork.LastTransaction);
        Assert.Same(unitOfWork.LastConnection, unitOfWork.LastTransactionConnection);

        await using (var verify = await new PostgresOrganizationUnitOfWork(dataSource).BeginAsync(CancellationToken.None))
        {
            var persistedHold = await store.GetAsync(holdId, verify, CancellationToken.None);
            Assert.NotNull(persistedHold);
            Assert.Equal(OrganizationLegalHoldCaseState.Pending, persistedHold!.State);
            var receipt = await store.FindAsync(resource, operationKey, verify, CancellationToken.None);
            Assert.NotNull(receipt);
            Assert.Equal(result.ResultId, receipt!.ResultId);
            Assert.Single(await store.ReadByResourceAsync(resource, verify, CancellationToken.None));
        }

        var rows = await historyStore.ReadByResourceAsync(resource, null, 20, CancellationToken.None);
        var single = Assert.Single(rows);
        Assert.Equal(single.EventId, result.ResultId!.Value);
        Assert.Equal(operationKey, single.IdempotencyKey);
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Atomic_operation_rolls_back_history_hold_and_idempotency_when_any_participant_fails()
    {
        await using var dataSource = await OpenMarkedDataSourceAsync();
        var resource = NewResource();
        var now = UtcNow();
        var operationKey = "atomic-rollback-" + Guid.CreateVersion7().ToString("N");
        var context = NewOperationContext(operationKey, now);

        await using (var seedTransaction = await new PostgresOrganizationUnitOfWork(dataSource).BeginAsync(CancellationToken.None))
        {
            await InsertCompleteCoverageAsync(seedTransaction, resource, now);
            await seedTransaction.CommitAsync(CancellationToken.None);
        }

        var store = new PostgresOrganizationLegalHoldStore(dataSource);
        var historyStore = new PostgresOrganizationHistoryStore(dataSource);
        var failAfterReceipt = new FailAfterRecordIdempotencyStore(store);
        var retention = new OrganizationRetentionPolicyService(
            new PostgresOrganizationRetentionEvidenceReader(), store);
        var operation = new OrganizationAtomicOperationService(
            new PostgresOrganizationUnitOfWork(dataSource), failAfterReceipt, retention, historyStore);
        var holdId = Guid.CreateVersion7();

        await Assert.ThrowsAsync<InvalidOperationException>(async () =>
        {
            await operation.ExecuteAsync(
                context,
                resource,
                "branch.renamed",
                "before=Old branch;after=Rollback branch",
                requiresDisposalAuthorization: false,
                async (transaction, cancellationToken) =>
                {
                    var hold = OrganizationLegalHoldCase.Request(
                        holdId, resource, NewAccount(), "rollback hold",
                        "test/rollback/" + Guid.CreateVersion7().ToString("N"),
                        "hold-" + Guid.CreateVersion7().ToString("N"), now);
                    await store.AddAsync(hold, transaction, cancellationToken);
                    return NewOperationHistoryRecord(context, resource, "branch.renamed", "Old branch", "Rollback branch");
                },
                CancellationToken.None);
        });

        await using (var verify = await new PostgresOrganizationUnitOfWork(dataSource).BeginAsync(CancellationToken.None))
        {
            Assert.Null(await store.GetAsync(holdId, verify, CancellationToken.None));
            Assert.Null(await store.FindAsync(resource, operationKey, verify, CancellationToken.None));
            await verify.RollbackAsync(CancellationToken.None);
        }
        Assert.Empty(await historyStore.ReadByResourceAsync(resource, null, 20, CancellationToken.None));
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Atomic_operation_replay_returns_original_result_and_changed_payload_is_rejected_before_mutation()
    {
        await using var dataSource = await OpenMarkedDataSourceAsync();
        var resource = NewResource();
        var now = UtcNow();
        var operationKey = "atomic-replay-" + Guid.CreateVersion7().ToString("N");
        var context = NewOperationContext(operationKey, now);

        await using (var seedTransaction = await new PostgresOrganizationUnitOfWork(dataSource).BeginAsync(CancellationToken.None))
        {
            await InsertCompleteCoverageAsync(seedTransaction, resource, now);
            await seedTransaction.CommitAsync(CancellationToken.None);
        }

        var store = new PostgresOrganizationLegalHoldStore(dataSource);
        var historyStore = new PostgresOrganizationHistoryStore(dataSource);
        var operation = new OrganizationAtomicOperationService(
            new PostgresOrganizationUnitOfWork(dataSource),
            store,
            new OrganizationRetentionPolicyService(new PostgresOrganizationRetentionEvidenceReader(), store),
            historyStore);

        var mutationCount = 0;
        var holdId = Guid.CreateVersion7();
        async ValueTask<OrganizationHistoryRecord> Mutation(
            IOrganizationTransaction transaction,
            CancellationToken cancellationToken)
        {
            mutationCount++;
            var hold = OrganizationLegalHoldCase.Request(
                holdId, resource, NewAccount(), "replay hold",
                "test/replay/" + Guid.CreateVersion7().ToString("N"),
                "hold-" + Guid.CreateVersion7().ToString("N"), now);
            await store.AddAsync(hold, transaction, cancellationToken);
            return NewOperationHistoryRecord(context, resource, "branch.renamed", "Old branch", "Replay branch");
        }

        var first = await operation.ExecuteAsync(
            context, resource, "branch.renamed", "before=Old branch;after=Replay branch",
            false, Mutation, CancellationToken.None);
        var replay = await operation.ExecuteAsync(
            context, resource, "branch.renamed", "before=Old branch;after=Replay branch",
            false,
            (_, _) => throw new InvalidOperationException("Replay must not invoke the mutation callback."),
            CancellationToken.None);
        var conflict = await operation.ExecuteAsync(
            context, resource, "branch.renamed", "before=Old branch;after=Conflicting branch",
            false,
            (_, _) => throw new InvalidOperationException("Idempotency conflict must not invoke the mutation callback."),
            CancellationToken.None);

        Assert.Equal(OrganizationAtomicOperationStatus.Committed, first.Status);
        Assert.Equal(OrganizationAtomicOperationStatus.Replayed, replay.Status);
        Assert.Equal(first.ResultId, replay.ResultId);
        Assert.Equal(OrganizationAtomicOperationStatus.IdempotencyConflict, conflict.Status);
        Assert.Equal(1, mutationCount);

        var rows = await historyStore.ReadByResourceAsync(resource, null, 20, CancellationToken.None);
        Assert.Single(rows);
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Concurrent_updates_from_the_same_legal_hold_version_allow_only_one_winner()
    {
        await using var dataSource = await OpenMarkedDataSourceAsync();
        var resource = NewResource();
        var now = UtcNow();
        var holdId = Guid.CreateVersion7();
        var requester = NewAccount();
        const string reason = "concurrent version test";
        const string requestEvidence = "test/concurrent/request";

        var store = new PostgresOrganizationLegalHoldStore(dataSource);
        var original = OrganizationLegalHoldCase.Request(
            holdId, resource, requester, reason, requestEvidence,
            "hold-concurrency-" + Guid.CreateVersion7().ToString("N"), now);

        await using (var transaction = await new PostgresOrganizationUnitOfWork(dataSource).BeginAsync(CancellationToken.None))
        {
            await store.AddAsync(original, transaction, CancellationToken.None);
            await transaction.CommitAsync(CancellationToken.None);
        }

        var staleA = OrganizationLegalHoldCase.Request(
            holdId, resource, requester, reason, requestEvidence, original.IdempotencyKey, now);
        var staleB = OrganizationLegalHoldCase.Request(
            holdId, resource, requester, reason, requestEvidence, original.IdempotencyKey, now);
        ActivateStaleCase(staleA, now.AddMinutes(1));
        ActivateStaleCase(staleB, now.AddMinutes(2));

        async Task<bool> TryUpdateAsync(OrganizationLegalHoldCase stale)
        {
            await using var transaction = await new PostgresOrganizationUnitOfWork(dataSource).BeginAsync(CancellationToken.None);
            try
            {
                await store.UpdateAsync(stale, expectedVersion: 1, transaction, CancellationToken.None);
                await transaction.CommitAsync(CancellationToken.None);
                return true;
            }
            catch (InvalidOperationException)
            {
                await transaction.RollbackAsync(CancellationToken.None);
                return false;
            }
        }

        var outcomes = await Task.WhenAll(TryUpdateAsync(staleA), TryUpdateAsync(staleB));
        Assert.True(Assert.Single(outcomes, outcome => outcome));
        Assert.False(Assert.Single(outcomes, outcome => !outcome));

        await using (var verify = await new PostgresOrganizationUnitOfWork(dataSource).BeginAsync(CancellationToken.None))
        {
            var persisted = await store.GetAsync(holdId, verify, CancellationToken.None);
            Assert.NotNull(persisted);
            Assert.Equal(2, persisted!.Version);
            Assert.Equal(OrganizationLegalHoldCaseState.Active, persisted.State);
            Assert.Equal(2, persisted.Decisions.Count);
        }
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Missing_or_partial_legal_hold_coverage_blocks_disposal_before_mutation()
    {
        await using var dataSource = await OpenMarkedDataSourceAsync();
        var store = new PostgresOrganizationLegalHoldStore(dataSource);
        var operation = new OrganizationAtomicOperationService(
            new PostgresOrganizationUnitOfWork(dataSource),
            store,
            new OrganizationRetentionPolicyService(new PostgresOrganizationRetentionEvidenceReader(), store),
            new PostgresOrganizationHistoryStore(dataSource));
        var now = UtcNow();

        var missingResource = NewResource();
        var missingMutationCalled = false;
        var missing = await operation.ExecuteAsync(
            NewOperationContext("missing-coverage-" + Guid.CreateVersion7().ToString("N"), now),
            missingResource,
            "branch.archived",
            "missing coverage test",
            requiresDisposalAuthorization: true,
            (_, _) =>
            {
                missingMutationCalled = true;
                throw new InvalidOperationException("Missing coverage must prevent mutation.");
            },
            CancellationToken.None);

        Assert.Equal(OrganizationAtomicOperationStatus.RetentionBlocked, missing.Status);
        Assert.Equal(OrganizationRetentionStatus.LegalHoldUnavailable, missing.Retention!.Status);
        Assert.False(missing.Retention.CanDispose);
        Assert.False(missingMutationCalled);

        var partialResource = NewResource();
        await using (var seed = await new PostgresOrganizationUnitOfWork(dataSource).BeginAsync(CancellationToken.None))
        {
            await InsertCoverageAsync(seed, partialResource, verifiedSurfaces: 63, verifiedAtUtc: now);
            await seed.CommitAsync(CancellationToken.None);
        }

        var partialMutationCalled = false;
        var partial = await operation.ExecuteAsync(
            NewOperationContext("partial-coverage-" + Guid.CreateVersion7().ToString("N"), now),
            partialResource,
            "branch.archived",
            "partial coverage test",
            requiresDisposalAuthorization: true,
            (_, _) =>
            {
                partialMutationCalled = true;
                throw new InvalidOperationException("Partial coverage must prevent mutation.");
            },
            CancellationToken.None);

        Assert.Equal(OrganizationAtomicOperationStatus.RetentionBlocked, partial.Status);
        Assert.Equal(OrganizationRetentionStatus.LegalHoldUnresolved, partial.Retention!.Status);
        Assert.False(partial.Retention.CanDispose);
        Assert.False(partialMutationCalled);
    }

    [Fact, Trait("Category", "Integration")]
    public async Task Corrupt_retention_schedule_evidence_aborts_operation_before_mutation()
    {
        await using var dataSource = await OpenMarkedDataSourceAsync();
        var resource = NewResource();
        var now = UtcNow();
        await using (var seed = await new PostgresOrganizationUnitOfWork(dataSource).BeginAsync(CancellationToken.None))
        {
            await InsertCompleteCoverageAsync(seed, resource, now);
            await InsertCorruptRetentionEvidenceAsync(seed, resource, now);
            await seed.CommitAsync(CancellationToken.None);
        }

        var store = new PostgresOrganizationLegalHoldStore(dataSource);
        var operation = new OrganizationAtomicOperationService(
            new PostgresOrganizationUnitOfWork(dataSource),
            store,
            new OrganizationRetentionPolicyService(new PostgresOrganizationRetentionEvidenceReader(), store),
            new PostgresOrganizationHistoryStore(dataSource));
        var mutationCalled = false;

        await Assert.ThrowsAsync<InvalidOperationException>(async () =>
        {
            await operation.ExecuteAsync(
                NewOperationContext("corrupt-evidence-" + Guid.CreateVersion7().ToString("N"), now),
                resource,
                "branch.archived",
                "corrupt schedule evidence test",
                requiresDisposalAuthorization: true,
                (_, _) =>
                {
                    mutationCalled = true;
                    throw new InvalidOperationException("Corrupt evidence must prevent mutation.");
                },
                CancellationToken.None);
        });

        Assert.False(mutationCalled);
    }

    private static void ActivateStaleCase(OrganizationLegalHoldCase hold, DateTimeOffset now)
    {
        var verifier = NewAccount();
        var approver = NewAccount();
        var evidence = new OrganizationLegalHoldAuthorityEvidence(
            "integration-only-authority",
            "test/concurrency/decision-" + Guid.CreateVersion7().ToString("N"),
            new string('e', 64),
            verifier,
            now);
        hold.Activate(evidence, approver, "concurrent activation", now, expectedVersion: 1);
    }

    private static OrganizationRequestContext NewOperationContext(string idempotencyKey, DateTimeOffset now) =>
        OrganizationRequestContext.Create(NewAccount(), Guid.CreateVersion7(), now,
            expectedVersion: 1, idempotencyKey: idempotencyKey);

    private static OrganizationHistoryRecord NewOperationHistoryRecord(
        OrganizationRequestContext context,
        OrganizationResourceReference resource,
        string operationCode,
        string before,
        string after) =>
        OrganizationHistoryRecord.Create(
            Guid.CreateVersion7(),
            context.Actor,
            subject: null,
            approver: null,
            OrganizationHistoryApprovalMode.NotRequired,
            resource,
            operationCode,
            "atomic PostgreSQL integration operation",
            context.RequestedAtUtc,
            context.RequestedAtUtc,
            aggregateVersion: 1,
            context.IdempotencyKey!,
            context.CorrelationId,
            [OrganizationHistoryChange.Create(OrganizationHistoryField.Name, before, after)]);

    private static async Task InsertCoverageAsync(
        IOrganizationTransaction transaction,
        OrganizationResourceReference resource,
        int verifiedSurfaces,
        DateTimeOffset verifiedAtUtc)
    {
        var postgres = Assert.IsAssignableFrom<IPostgresOrganizationTransaction>(transaction);
        await using var command = new NpgsqlCommand("""
            INSERT INTO organization.legal_hold_coverage_evidence
                (resource_kind, resource_id, coverage_version, verified_surfaces, policy_version, verified_at_utc)
            VALUES
                (@kind, @resource, 1, @surfaces, 'integration-only-coverage-v1', @verified_at);
            """, postgres.Connection, postgres.Transaction);
        command.Parameters.AddWithValue("kind", (short)resource.Kind);
        command.Parameters.AddWithValue("resource", resource.Id);
        command.Parameters.AddWithValue("surfaces", verifiedSurfaces);
        command.Parameters.AddWithValue("verified_at", verifiedAtUtc);
        await command.ExecuteNonQueryAsync();
    }

    private static async Task InsertCorruptRetentionEvidenceAsync(
        IOrganizationTransaction transaction,
        OrganizationResourceReference resource,
        DateTimeOffset approvedAtUtc)
    {
        var postgres = Assert.IsAssignableFrom<IPostgresOrganizationTransaction>(transaction);
        var scheduleId = Guid.CreateVersion7();
        var classificationId = Guid.CreateVersion7();
        var scheduleVersion = OrganizationRetentionPolicyEvaluator.AcceptedScheduleVersion;

        await using (var schedule = new NpgsqlCommand("""
            INSERT INTO organization.retention_schedules
                (schedule_id, schedule_code, schedule_version, authority_status,
                 approval_reference, approved_by_reference, approved_at_utc,
                 legal_classification_confirmed)
            VALUES
                (@id, @code, @version, 'INTERNAL_BASELINE',
                 'test-only', 'test-records-owner', @approved_at, false);
            """, postgres.Connection, postgres.Transaction))
        {
            schedule.Parameters.AddWithValue("id", scheduleId);
            schedule.Parameters.AddWithValue("code", "corrupt-" + resource.Id.ToString("N"));
            schedule.Parameters.AddWithValue("version", scheduleVersion);
            schedule.Parameters.AddWithValue("approved_at", approvedAtUtc);
            await schedule.ExecuteNonQueryAsync();
        }

        // A syntactically valid but semantically wrong period for class 2. The reader
        // must detect that the persisted rules do not match the accepted evaluator.
        await using (var rule = new NpgsqlCommand("""
            INSERT INTO organization.retention_schedule_rules
                (schedule_id, record_class, trigger_kind, retention_period_years)
            VALUES (@schedule_id, 2, 'SENSITIVE_CHANGE', 9);
            """, postgres.Connection, postgres.Transaction))
        {
            rule.Parameters.AddWithValue("schedule_id", scheduleId);
            await rule.ExecuteNonQueryAsync();
        }

        await using (var classification = new NpgsqlCommand("""
            INSERT INTO organization.retention_classification_evidence
                (classification_evidence_id, resource_kind, resource_id, classification_version,
                 schedule_id, schedule_version, approval_reference, approved_by_reference,
                 approved_at_utc, legal_classification_confirmed)
            VALUES
                (@id, @kind, @resource, 1, @schedule_id, @schedule_version,
                 'test-only-classification', 'test-records-owner', @approved_at, false);
            """, postgres.Connection, postgres.Transaction))
        {
            classification.Parameters.AddWithValue("id", classificationId);
            classification.Parameters.AddWithValue("kind", (short)resource.Kind);
            classification.Parameters.AddWithValue("resource", resource.Id);
            classification.Parameters.AddWithValue("schedule_id", scheduleId);
            classification.Parameters.AddWithValue("schedule_version", scheduleVersion);
            classification.Parameters.AddWithValue("approved_at", approvedAtUtc);
            await classification.ExecuteNonQueryAsync();
        }

        await using (var classRow = new NpgsqlCommand("""
            INSERT INTO organization.retention_classification_classes
                (classification_evidence_id, resource_kind, resource_id, schedule_id, record_class)
            VALUES (@classification_id, @kind, @resource, @schedule_id, 2);
            """, postgres.Connection, postgres.Transaction))
        {
            classRow.Parameters.AddWithValue("classification_id", classificationId);
            classRow.Parameters.AddWithValue("kind", (short)resource.Kind);
            classRow.Parameters.AddWithValue("resource", resource.Id);
            classRow.Parameters.AddWithValue("schedule_id", scheduleId);
            await classRow.ExecuteNonQueryAsync();
        }
    }

    private sealed class CapturingUnitOfWork(IOrganizationUnitOfWork inner) : IOrganizationUnitOfWork
    {
        public int BeginCount { get; private set; }
        public IOrganizationTransaction? LastTransaction { get; private set; }
        public NpgsqlConnection? LastConnection { get; private set; }
        public NpgsqlConnection? LastTransactionConnection { get; private set; }

        public async ValueTask<IOrganizationTransaction> BeginAsync(CancellationToken cancellationToken)
        {
            BeginCount++;
            LastTransaction = await inner.BeginAsync(cancellationToken);
            if (LastTransaction is IPostgresOrganizationTransaction postgres)
            {
                // Capture identity while the transaction is live; the operation
                // disposes it on return, as required by the Unit of Work contract.
                LastConnection = postgres.Connection;
                LastTransactionConnection = postgres.Transaction.Connection;
            }
            return LastTransaction;
        }
    }

    private sealed class CapturingRetentionEvidenceReader(IOrganizationRetentionEvidenceReader inner)
        : IOrganizationRetentionEvidenceReader
    {
        public IOrganizationTransaction? LastTransaction { get; private set; }

        public ValueTask<OrganizationRetentionEvidence?> ReadAsync(
            OrganizationResourceReference resource,
            IOrganizationTransaction transaction,
            CancellationToken cancellationToken)
        {
            LastTransaction = transaction;
            return inner.ReadAsync(resource, transaction, cancellationToken);
        }
    }

    private sealed class CapturingLegalHoldPolicy(IOrganizationLegalHoldPolicy inner)
        : IOrganizationLegalHoldPolicy
    {
        public IOrganizationTransaction? LastTransaction { get; private set; }

        public ValueTask<OrganizationLegalHoldEvaluation> EvaluateAsync(
            OrganizationResourceReference resource,
            IOrganizationTransaction transaction,
            CancellationToken cancellationToken)
        {
            LastTransaction = transaction;
            return inner.EvaluateAsync(resource, transaction, cancellationToken);
        }
    }

    private sealed class CapturingHistoryWriter(IOrganizationHistoryWriter inner) : IOrganizationHistoryWriter
    {
        public IOrganizationTransaction? LastTransaction { get; private set; }

        public ValueTask AppendAsync(
            OrganizationHistoryRecord record,
            IOrganizationTransaction transaction,
            CancellationToken cancellationToken)
        {
            LastTransaction = transaction;
            return inner.AppendAsync(record, transaction, cancellationToken);
        }
    }

    private sealed class FailAfterRecordIdempotencyStore(IOrganizationResourceIdempotencyStore inner)
        : IOrganizationResourceIdempotencyStore
    {
        public ValueTask<OrganizationLegalHoldIdempotencyRecord?> FindAsync(
            OrganizationResourceReference resource,
            string idempotencyKey,
            IOrganizationTransaction transaction,
            CancellationToken cancellationToken) =>
            inner.FindAsync(resource, idempotencyKey, transaction, cancellationToken);

        public async ValueTask RecordAsync(
            OrganizationResourceReference resource,
            string idempotencyKey,
            string fingerprint,
            Guid resultId,
            IOrganizationTransaction transaction,
            CancellationToken cancellationToken)
        {
            await inner.RecordAsync(resource, idempotencyKey, fingerprint, resultId, transaction, cancellationToken);
            throw new InvalidOperationException("Injected failure after idempotency receipt insert.");
        }
    }

    private static OrganizationHistoryRecord NewHistoryRecord(
        OrganizationResourceReference resource,
        string idempotencyKey,
        string before,
        string after)
    {
        var now = UtcNow();
        return OrganizationHistoryRecord.Create(
            Guid.CreateVersion7(),
            NewAccount(),
            subject: null,
            approver: null,
            OrganizationHistoryApprovalMode.NotRequired,
            resource,
            "branch.renamed",
            "integration history proof",
            now,
            now,
            aggregateVersion: 1,
            idempotencyKey,
            Guid.CreateVersion7(),
            [OrganizationHistoryChange.Create(OrganizationHistoryField.Name, before, after)]);
    }

    private static OrganizationResourceReference NewResource() =>
        new(OrganizationResourceKind.Branch, Guid.CreateVersion7());

    private static AccountReference NewAccount() => AccountReference.From(Guid.CreateVersion7());

    private static DateTimeOffset UtcNow() => DateTimeOffset.UtcNow;

    private static async Task<NpgsqlDataSource> OpenMarkedDataSourceAsync()
    {
        var connectionString = Environment.GetEnvironmentVariable("ConnectionStrings__MDGsmDatabase");
        if (string.IsNullOrWhiteSpace(connectionString))
            throw new InvalidOperationException("Integration proof requires the runner-created disposable PostgreSQL connection.");

        var dataSource = NpgsqlDataSource.Create(connectionString);
        try
        {
            await using var connection = await dataSource.OpenConnectionAsync();
            await using (var marker = new NpgsqlCommand("""
                SELECT COALESCE(shobj_description(oid, 'pg_database'), '')
                  FROM pg_database
                 WHERE datname = current_database();
                """, connection))
            {
                var value = (string?)await marker.ExecuteScalarAsync();
                if (value?.Contains("MDGSM_DISPOSABLE_TEST_DB", StringComparison.Ordinal) != true)
                    throw new InvalidOperationException("Refusing Organization adapter proof: disposable database marker is absent.");
            }

            await using (var schema = new NpgsqlCommand("""
                SELECT to_regclass('organization.relationship_history') IS NOT NULL
                   AND to_regclass('organization.legal_hold_cases') IS NOT NULL
                   AND to_regclass('organization.retention_trigger_evidence') IS NOT NULL;
                """, connection))
            {
                if ((bool?)await schema.ExecuteScalarAsync() != true)
                    throw new InvalidOperationException("Migration 0018 tables are not present in the marked disposable database.");
            }
            return dataSource;
        }
        catch
        {
            await dataSource.DisposeAsync();
            throw;
        }
    }

    private static async Task InsertCompleteCoverageAsync(
        IOrganizationTransaction transaction,
        OrganizationResourceReference resource,
        DateTimeOffset verifiedAtUtc)
    {
        var postgres = Assert.IsAssignableFrom<IPostgresOrganizationTransaction>(transaction);
        await using var command = new NpgsqlCommand("""
            INSERT INTO organization.legal_hold_coverage_evidence
                (resource_kind, resource_id, coverage_version, verified_surfaces, policy_version, verified_at_utc)
            VALUES
                (@kind, @resource, 1, 127, 'integration-only-coverage-v1', @verified_at);
            """, postgres.Connection, postgres.Transaction);
        command.Parameters.AddWithValue("kind", (short)resource.Kind);
        command.Parameters.AddWithValue("resource", resource.Id);
        command.Parameters.AddWithValue("verified_at", verifiedAtUtc);
        await command.ExecuteNonQueryAsync();
    }

}
