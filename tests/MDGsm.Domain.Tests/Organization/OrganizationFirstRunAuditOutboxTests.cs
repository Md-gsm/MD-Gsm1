using System;
using System.Collections.Generic;
using System.Data;
using System.Data.Common;
using System.Diagnostics.CodeAnalysis;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.AuditSecurity.Contracts;
using MDGsm.Infrastructure.AuditSecurity;
using MDGsm.Organization.Application;
using MDGsm.Organization.Domain;
using Xunit;

namespace MDGsm.Domain.Tests.Organization;

public sealed class OrganizationFirstRunAuditOutboxTests
{
    private static readonly string[] Operations =
    [
        "organization.first.run.created",
        "organization.unit.first.run.created",
        "organization.branch.first.run.created",
        "organization.warehouse.first.run.created",
        "organization.assignment.branch.first.run.created",
        "organization.assignment.warehouse.first.run.created"
    ];

    private static readonly IReadOnlyDictionary<string, string> CandidateEventTypes =
        new Dictionary<string, string>(StringComparer.Ordinal)
        {
            [Operations[0]] = "organization.first.run.root.created",
            [Operations[1]] = "organization.first.run.shop.unit.created",
            [Operations[2]] = "organization.first.run.main.branch.created",
            [Operations[3]] = "organization.first.run.default.warehouse.created",
            [Operations[4]] = "organization.first.run.product.owner.direct.branch.assignment.created",
            [Operations[5]] = "organization.first.run.product.owner.direct.warehouse.assignment.created"
        };

    [Fact]
    public async Task Enqueue_maps_exact_six_history_facts_using_the_callers_transaction()
    {
        var writer = new CapturingWriter();
        var sut = new OrganizationFirstRunAuditOutbox(writer, CreateOptions());
        using var connection = new TestDbConnection();
        using var transaction = new TestDbTransaction(connection);
        var history = CreateHistoryFacts();

        await sut.EnqueueAsync(connection, transaction, history, CancellationToken.None);

        Assert.Equal(6, writer.Submissions.Count);
        Assert.Equal(
            Operations.Select(operation => CandidateEventTypes[operation]),
            writer.Submissions.Select(submission => submission.EventTypeCode));
        Assert.Same(connection, writer.LastConnection);
        Assert.Same(transaction, writer.LastTransaction);
        Assert.Equal(6, writer.Submissions.Select(x => x.EventId).Distinct().Count());

        var bySourceEvent = writer.Submissions.ToDictionary(x => x.SourceEventId);
        foreach (var record in history)
        {
            var submission = Assert.IsType<AuditEventSubmission>(bySourceEvent[record.EventId]);
            Assert.Equal(StreamId, submission.AuditStreamId);
            Assert.Equal("organization", submission.SourceModuleCode);
            Assert.Equal("succeeded", submission.OutcomeCode);
            Assert.Equal(record.EventId, submission.SourceEventId);
            Assert.Equal(record.CorrelationId, submission.CorrelationId);
            Assert.Equal(record.Actor.Value, submission.ActorId);
            Assert.Equal("account", submission.ActorTypeCode);
            Assert.Equal(ModuleContractVersion.Current, submission.ContractVersion);
            Assert.Equal(1, submission.SchemaVersion);
            Assert.Equal(1, submission.CanonicalizationVersion);
            Assert.Equal(CandidateEventTypes[record.OperationCode], submission.EventTypeCode);
            Assert.Equal("SHA-256", submission.HashAlgorithmCode);
            Assert.Empty(submission.Metadata);

            var isAssignment = record.ApprovalMode == OrganizationHistoryApprovalMode.ProductOwnerDirect;
            Assert.Equal(isAssignment ? "account" : null, submission.SubjectTypeCode);
            Assert.Equal(isAssignment ? record.Subject!.Value.Value : null, submission.SubjectId);
            Assert.Null(submission.CausationId);
        }

        Assert.Equal(Operations.Length, bySourceEvent.Count);
    }

    [Fact]
    public async Task Enqueue_rejects_a_history_operation_with_the_wrong_resource_kind()
    {
        var writer = new CapturingWriter();
        var sut = new OrganizationFirstRunAuditOutbox(writer, CreateOptions());
        using var connection = new TestDbConnection();
        using var transaction = new TestDbTransaction(connection);
        var history = CreateHistoryFacts();
        history[0] = CreateHistory(
            Operations[0],
            OrganizationResourceKind.Branch,
            OrganizationHistoryApprovalMode.NotRequired,
            OwnerId,
            OwnerId,
            CorrelationId);

        await Assert.ThrowsAsync<InvalidOperationException>(
            () => sut.EnqueueAsync(connection, transaction, history, CancellationToken.None));
        Assert.Empty(writer.Submissions);
    }

    [Fact]
    public async Task Enqueue_rejects_non_owner_self_assignment_even_when_history_record_is_valid()
    {
        var writer = new CapturingWriter();
        var sut = new OrganizationFirstRunAuditOutbox(writer, CreateOptions());
        using var connection = new TestDbConnection();
        using var transaction = new TestDbTransaction(connection);
        var history = CreateHistoryFacts();
        history[4] = CreateHistory(
            Operations[4],
            OrganizationResourceKind.AccountBranchAssignment,
            OrganizationHistoryApprovalMode.ProductOwnerDirect,
            OwnerId,
            Guid.CreateVersion7(),
            CorrelationId);

        await Assert.ThrowsAsync<InvalidOperationException>(
            () => sut.EnqueueAsync(connection, transaction, history, CancellationToken.None));
        Assert.Empty(writer.Submissions);
    }

    [Fact]
    public async Task Enqueue_rejects_a_mixed_owner_or_setup_operation_correlation()
    {
        var writer = new CapturingWriter();
        var sut = new OrganizationFirstRunAuditOutbox(writer, CreateOptions());
        using var connection = new TestDbConnection();
        using var transaction = new TestDbTransaction(connection);
        var history = CreateHistoryFacts();
        history[3] = CreateHistory(
            Operations[3],
            OrganizationResourceKind.Warehouse,
            OrganizationHistoryApprovalMode.NotRequired,
            Guid.CreateVersion7(),
            null,
            CorrelationId);

        await Assert.ThrowsAsync<InvalidOperationException>(
            () => sut.EnqueueAsync(connection, transaction, history, CancellationToken.None));
        Assert.Empty(writer.Submissions);
    }

    [Fact]
    public async Task Enqueue_rejects_incomplete_or_duplicate_history_identity_before_any_write()
    {
        var writer = new CapturingWriter();
        var sut = new OrganizationFirstRunAuditOutbox(writer, CreateOptions());
        using var connection = new TestDbConnection();
        using var transaction = new TestDbTransaction(connection);
        var history = CreateHistoryFacts();
        history[5] = CreateHistory(
            Operations[4],
            OrganizationResourceKind.AccountBranchAssignment,
            OrganizationHistoryApprovalMode.ProductOwnerDirect,
            OwnerId,
            OwnerId,
            CorrelationId);

        await Assert.ThrowsAsync<InvalidOperationException>(
            () => sut.EnqueueAsync(connection, transaction, history, CancellationToken.None));
        Assert.Empty(writer.Submissions);
    }

    [Fact]
    public async Task Enqueue_requires_an_explicit_accepted_registration_for_every_history_operation()
    {
        var writer = new CapturingWriter();
        var incomplete = new OrganizationFirstRunAuditOutboxOptions
        {
            AuditStreamId = StreamId,
            SourceModuleCode = "organization",
            AcceptedRegistrationsByHistoryOperation = new Dictionary<string, OrganizationFirstRunAuditEventRegistration>
            {
                [Operations[0]] = RegistrationFor(Operations[0])
            }
        };
        var sut = new OrganizationFirstRunAuditOutbox(writer, incomplete);
        using var connection = new TestDbConnection();
        using var transaction = new TestDbTransaction(connection);

        await Assert.ThrowsAsync<InvalidOperationException>(
            () => sut.EnqueueAsync(connection, transaction, CreateHistoryFacts(), CancellationToken.None));
        Assert.Empty(writer.Submissions);
    }

    [Fact]
    public async Task Enqueue_rejects_an_event_type_that_does_not_match_the_accepted_first_run_fact_mapping()
    {
        var registrations = CreateRegistrations();
        registrations[Operations[2]] = registrations[Operations[2]] with
        {
            EventTypeCode = "organization.branch.created"
        };
        var options = new OrganizationFirstRunAuditOutboxOptions
        {
            AuditStreamId = StreamId,
            SourceModuleCode = "organization",
            AcceptedRegistrationsByHistoryOperation = registrations
        };
        var writer = new CapturingWriter();
        var sut = new OrganizationFirstRunAuditOutbox(writer, options);
        using var connection = new TestDbConnection();
        using var transaction = new TestDbTransaction(connection);

        await Assert.ThrowsAsync<InvalidOperationException>(
            () => sut.EnqueueAsync(connection, transaction, CreateHistoryFacts(), CancellationToken.None));
        Assert.Empty(writer.Submissions);
    }

    [Fact]
    public async Task Enqueue_rejects_unaccepted_schema_version_and_non_success_outcomes()
    {
        var registrations = CreateRegistrations();
        registrations[Operations[1]] = registrations[Operations[1]] with
        {
            SchemaVersion = 0
        };
        var invalidSchema = new OrganizationFirstRunAuditOutboxOptions
        {
            AuditStreamId = StreamId,
            SourceModuleCode = "organization",
            AcceptedRegistrationsByHistoryOperation = registrations
        };
        var writer = new CapturingWriter();
        var sut = new OrganizationFirstRunAuditOutbox(writer, invalidSchema);
        using var connection = new TestDbConnection();
        using var transaction = new TestDbTransaction(connection);

        await Assert.ThrowsAsync<InvalidOperationException>(
            () => sut.EnqueueAsync(connection, transaction, CreateHistoryFacts(), CancellationToken.None));
        Assert.Empty(writer.Submissions);

        registrations = CreateRegistrations();
        registrations[Operations[1]] = registrations[Operations[1]] with
        {
            OutcomeCode = " "
        };
        var missingOutcome = new OrganizationFirstRunAuditOutboxOptions
        {
            AuditStreamId = StreamId,
            SourceModuleCode = "organization",
            AcceptedRegistrationsByHistoryOperation = registrations
        };
        sut = new OrganizationFirstRunAuditOutbox(writer, missingOutcome);

        await Assert.ThrowsAsync<InvalidOperationException>(
            () => sut.EnqueueAsync(connection, transaction, CreateHistoryFacts(), CancellationToken.None));
        Assert.Empty(writer.Submissions);

        registrations = CreateRegistrations();
        registrations[Operations[1]] = registrations[Operations[1]] with
        {
            OutcomeCode = "denied"
        };
        var deniedOutcome = new OrganizationFirstRunAuditOutboxOptions
        {
            AuditStreamId = StreamId,
            SourceModuleCode = "organization",
            AcceptedRegistrationsByHistoryOperation = registrations
        };
        sut = new OrganizationFirstRunAuditOutbox(writer, deniedOutcome);

        await Assert.ThrowsAsync<InvalidOperationException>(
            () => sut.EnqueueAsync(connection, transaction, CreateHistoryFacts(), CancellationToken.None));
        Assert.Empty(writer.Submissions);
    }

    [Fact]
    public async Task Enqueue_rejects_a_non_Organization_source_module_code()
    {
        var options = new OrganizationFirstRunAuditOutboxOptions
        {
            AuditStreamId = StreamId,
            SourceModuleCode = "IdentityAccess",
            AcceptedRegistrationsByHistoryOperation = CreateRegistrations()
        };
        var writer = new CapturingWriter();
        var sut = new OrganizationFirstRunAuditOutbox(writer, options);
        using var connection = new TestDbConnection();
        using var transaction = new TestDbTransaction(connection);

        await Assert.ThrowsAsync<InvalidOperationException>(
            () => sut.EnqueueAsync(connection, transaction, CreateHistoryFacts(), CancellationToken.None));
        Assert.Empty(writer.Submissions);
    }

    [Fact]
    public async Task Enqueue_uses_an_immutable_ordinal_snapshot_of_accepted_registrations()
    {
        var registrations = CreateRegistrations();
        var options = new OrganizationFirstRunAuditOutboxOptions
        {
            AuditStreamId = StreamId,
            SourceModuleCode = "organization",
            AcceptedRegistrationsByHistoryOperation = registrations
        };
        var writer = new CapturingWriter();
        var sut = new OrganizationFirstRunAuditOutbox(writer, options);
        registrations[Operations[2]] = registrations[Operations[2]] with
        {
            EventTypeCode = "organization.branch.created"
        };
        using var connection = new TestDbConnection();
        using var transaction = new TestDbTransaction(connection);

        await sut.EnqueueAsync(connection, transaction, CreateHistoryFacts(), CancellationToken.None);

        Assert.Equal(6, writer.Submissions.Count);
        Assert.Equal(CandidateEventTypes[Operations[2]], writer.Submissions[2].EventTypeCode);
    }

    [Fact]
    public async Task Enqueue_rejects_case_insensitive_registration_keys_when_exact_codes_are_missing()
    {
        var caseInsensitive = CreateRegistrations().ToDictionary(
            item => item.Key.ToUpperInvariant(),
            item => item.Value,
            StringComparer.OrdinalIgnoreCase);
        var options = new OrganizationFirstRunAuditOutboxOptions
        {
            AuditStreamId = StreamId,
            SourceModuleCode = "organization",
            AcceptedRegistrationsByHistoryOperation = caseInsensitive
        };
        var writer = new CapturingWriter();
        var sut = new OrganizationFirstRunAuditOutbox(writer, options);
        using var connection = new TestDbConnection();
        using var transaction = new TestDbTransaction(connection);

        await Assert.ThrowsAsync<InvalidOperationException>(
            () => sut.EnqueueAsync(connection, transaction, CreateHistoryFacts(), CancellationToken.None));
        Assert.Empty(writer.Submissions);
    }

    [Fact]
    public async Task Enqueue_rejects_an_empty_non_null_causation_identifier()
    {
        var registrations = CreateRegistrations();
        registrations[Operations[0]] = registrations[Operations[0]] with
        {
            CausationId = Guid.Empty
        };
        var options = new OrganizationFirstRunAuditOutboxOptions
        {
            AuditStreamId = StreamId,
            SourceModuleCode = "organization",
            AcceptedRegistrationsByHistoryOperation = registrations
        };
        var writer = new CapturingWriter();
        var sut = new OrganizationFirstRunAuditOutbox(writer, options);
        using var connection = new TestDbConnection();
        using var transaction = new TestDbTransaction(connection);

        await Assert.ThrowsAsync<InvalidOperationException>(
            () => sut.EnqueueAsync(connection, transaction, CreateHistoryFacts(), CancellationToken.None));
        Assert.Empty(writer.Submissions);
    }

    [Fact]
    public async Task Enqueue_rejects_a_transaction_that_does_not_belong_to_the_supplied_connection()
    {
        var writer = new CapturingWriter();
        var sut = new OrganizationFirstRunAuditOutbox(writer, CreateOptions());
        using var connection = new TestDbConnection();
        using var otherConnection = new TestDbConnection();
        using var transaction = new TestDbTransaction(otherConnection);

        await Assert.ThrowsAsync<InvalidOperationException>(
            () => sut.EnqueueAsync(connection, transaction, CreateHistoryFacts(), CancellationToken.None));
        Assert.Empty(writer.Submissions);
    }

    private static readonly Guid StreamId = Guid.CreateVersion7();
    private static readonly Guid OwnerId = Guid.CreateVersion7();
    private static readonly Guid CorrelationId = Guid.CreateVersion7();

    private static OrganizationFirstRunAuditEventRegistration RegistrationFor(string operation) => new()
    {
        EventTypeCode = CandidateEventTypes[operation],
        SchemaVersion = 1,
        CanonicalizationVersion = 1,
        OutcomeCode = "succeeded",
        CausationId = null
    };

    private static Dictionary<string, OrganizationFirstRunAuditEventRegistration> CreateRegistrations() =>
        Operations.ToDictionary(operation => operation, RegistrationFor, StringComparer.Ordinal);

    private static OrganizationFirstRunAuditOutboxOptions CreateOptions() => new()
    {
        AuditStreamId = StreamId,
        SourceModuleCode = "organization",
        AcceptedRegistrationsByHistoryOperation = CreateRegistrations()
    };

    private static List<OrganizationHistoryRecord> CreateHistoryFacts()
    {
        var facts = new List<OrganizationHistoryRecord>(6)
        {
            CreateHistory(Operations[0], OrganizationResourceKind.Organization,
                OrganizationHistoryApprovalMode.NotRequired, OwnerId, null, CorrelationId),
            CreateHistory(Operations[1], OrganizationResourceKind.OrganizationUnit,
                OrganizationHistoryApprovalMode.NotRequired, OwnerId, null, CorrelationId),
            CreateHistory(Operations[2], OrganizationResourceKind.Branch,
                OrganizationHistoryApprovalMode.NotRequired, OwnerId, null, CorrelationId),
            CreateHistory(Operations[3], OrganizationResourceKind.Warehouse,
                OrganizationHistoryApprovalMode.NotRequired, OwnerId, null, CorrelationId),
            CreateHistory(Operations[4], OrganizationResourceKind.AccountBranchAssignment,
                OrganizationHistoryApprovalMode.ProductOwnerDirect, OwnerId, OwnerId, CorrelationId),
            CreateHistory(Operations[5], OrganizationResourceKind.AccountWarehouseAssignment,
                OrganizationHistoryApprovalMode.ProductOwnerDirect, OwnerId, OwnerId, CorrelationId)
        };
        return facts;
    }

    private static OrganizationHistoryRecord CreateHistory(
        string operation,
        OrganizationResourceKind resourceKind,
        OrganizationHistoryApprovalMode approvalMode,
        Guid actorId,
        Guid? subjectId,
        Guid correlationId)
    {
        var actor = AccountReference.From(actorId);
        AccountReference? subject = subjectId.HasValue ? AccountReference.From(subjectId.Value) : null;
        return OrganizationHistoryRecord.Create(
            Guid.CreateVersion7(),
            actor,
            subject,
            null,
            approvalMode,
            new OrganizationResourceReference(resourceKind, Guid.CreateVersion7()),
            operation,
            "Initial first-run Organization bootstrap",
            DateTimeOffset.UtcNow,
            DateTimeOffset.UtcNow,
            1,
            "first-run:" + operation + ":" + Guid.NewGuid().ToString("N"),
            correlationId,
            [OrganizationHistoryChange.Create(OrganizationHistoryField.StatusCode, null, "ACTIVE")]);
    }

    private sealed class CapturingWriter : IAuditEventOutboxWriter
    {
        public List<AuditEventSubmission> Submissions { get; } = [];
        public DbConnection? LastConnection { get; private set; }
        public DbTransaction? LastTransaction { get; private set; }

        public Task EnqueueAsync(
            DbConnection sourceConnection,
            DbTransaction sourceTransaction,
            AuditEventSubmission submission,
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            LastConnection = sourceConnection;
            LastTransaction = sourceTransaction;
            Submissions.Add(submission);
            return Task.CompletedTask;
        }
    }

    private sealed class TestDbConnection : DbConnection
    {
        [AllowNull]
        public override string ConnectionString { get; set; } = "in-memory";
        public override string Database => "outbox-tests";
        public override string DataSource => "in-memory";
        public override string ServerVersion => "1";
        public override int ConnectionTimeout => 0;
        public override ConnectionState State => ConnectionState.Open;
        public override void ChangeDatabase(string databaseName) => throw new NotSupportedException();
        public override void Close() { }
        public override void Open() { }
        protected override DbTransaction BeginDbTransaction(IsolationLevel isolationLevel) =>
            new TestDbTransaction(this);
        protected override DbCommand CreateDbCommand() => throw new NotSupportedException();
    }

    private sealed class TestDbTransaction(DbConnection connection) : DbTransaction
    {
        public override IsolationLevel IsolationLevel => IsolationLevel.ReadCommitted;
        protected override DbConnection? DbConnection => connection;
        public override void Commit() => throw new NotSupportedException();
        public override void Rollback() => throw new NotSupportedException();
    }
}
