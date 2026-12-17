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
    public async Task Enqueue_requires_explicit_complete_unique_event_type_registration()
    {
        var writer = new CapturingWriter();
        var incomplete = new OrganizationFirstRunAuditOutboxOptions
        {
            AuditStreamId = StreamId,
            SourceModuleCode = "organization",
            OutcomeCode = "succeeded",
            RegisteredEventTypesByHistoryOperation = new Dictionary<string, string>
            {
                [Operations[0]] = "organization.first.run.root.created"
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

    private static OrganizationFirstRunAuditOutboxOptions CreateOptions() => new()
    {
        AuditStreamId = StreamId,
        SourceModuleCode = "organization",
        OutcomeCode = "succeeded",
        RegisteredEventTypesByHistoryOperation = Operations.ToDictionary(
            operation => operation,
            operation => operation.Replace(".created", ".audit.created", StringComparison.Ordinal),
            StringComparer.Ordinal)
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
