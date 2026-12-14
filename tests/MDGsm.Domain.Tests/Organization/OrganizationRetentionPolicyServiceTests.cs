using System;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.Organization.Application;
using MDGsm.Organization.Domain;
using Xunit;

namespace MDGsm.Domain.Tests.Organization;

public sealed class OrganizationRetentionPolicyServiceTests
{
    [Fact]
    public async Task Evaluation_loads_evidence_and_hold_with_the_same_caller_transaction()
    {
        var resource = Resource();
        var transaction = new TestTransaction();
        var changedAt = new DateTimeOffset(2015, 4, 1, 0, 0, 0, TimeSpan.Zero);
        var evaluatedAt = changedAt.AddYears(10);
        var evidenceReader = new EvidenceReader(StoredEvidence(resource,
            OrganizationRetentionClass.SensitivePermissionRoleOwnershipChange,
            sensitiveChange: changedAt));
        var holdPolicy = new HoldPolicy(ClearHold(resource));
        var service = new OrganizationRetentionPolicyService(evidenceReader, holdPolicy);

        var result = await service.EvaluateAsync(resource, evaluatedAt, transaction, CancellationToken.None);

        Assert.Equal(OrganizationRetentionStatus.ReviewRequired, result.Status);
        Assert.Equal(changedAt.AddYears(10), result.RetainUntilUtc);
        Assert.Equal(10, result.ApplicableRetentionYears);
        Assert.False(result.CanDispose);
        Assert.Same(transaction, evidenceReader.Transaction);
        Assert.Same(transaction, holdPolicy.Transaction);
        Assert.Equal(resource, evidenceReader.Resource);
        Assert.Equal(resource, holdPolicy.Resource);
    }

    [Fact]
    public async Task Missing_stored_classification_remains_unclassified_and_never_disposable()
    {
        var resource = Resource();
        var service = new OrganizationRetentionPolicyService(
            new EvidenceReader(null),
            new HoldPolicy(ClearHold(resource)));

        var result = await service.EvaluateAsync(resource, UtcNow(), new TestTransaction(), CancellationToken.None);

        Assert.Equal(OrganizationRetentionStatus.Unclassified, result.Status);
        Assert.Null(result.RetainUntilUtc);
        Assert.False(result.CanDispose);
    }

    [Fact]
    public async Task Evidence_for_another_resource_is_rejected()
    {
        var resource = Resource();
        var foreignEvidence = StoredEvidence(Resource(),
            OrganizationRetentionClass.SensitivePermissionRoleOwnershipChange,
            sensitiveChange: UtcNow().AddYears(-20));
        var service = new OrganizationRetentionPolicyService(
            new EvidenceReader(foreignEvidence),
            new HoldPolicy(ClearHold(resource)));

        var result = await service.EvaluateAsync(resource, UtcNow(), new TestTransaction(), CancellationToken.None);

        Assert.Equal(OrganizationRetentionStatus.RetentionEvidenceUnavailable, result.Status);
        Assert.Equal("RETENTION_EVIDENCE_RESOURCE_MISMATCH", result.ReasonCode);
        Assert.False(result.CanDispose);
    }

    [Fact]
    public async Task Unavailable_hold_blocks_even_when_stored_retention_period_has_elapsed()
    {
        var resource = Resource();
        var changedAt = UtcNow().AddYears(-20);
        var unavailable = OrganizationLegalHoldEvaluation.Create(
            resource,
            OrganizationLegalHoldState.Unavailable,
            OrganizationLegalHoldSurface.None,
            UtcNow());
        var service = new OrganizationRetentionPolicyService(
            new EvidenceReader(StoredEvidence(resource,
                OrganizationRetentionClass.SensitivePermissionRoleOwnershipChange,
                sensitiveChange: changedAt)),
            new HoldPolicy(unavailable));

        var result = await service.EvaluateAsync(resource, UtcNow(), new TestTransaction(), CancellationToken.None);

        Assert.Equal(OrganizationRetentionStatus.LegalHoldUnavailable, result.Status);
        Assert.False(result.CanDispose);
    }

    [Fact]
    public async Task Evidence_storage_failure_propagates_instead_of_defaulting_to_unclassified()
    {
        var resource = Resource();
        var reader = new EvidenceReader(null) { Failure = new InvalidOperationException("storage unavailable") };
        var service = new OrganizationRetentionPolicyService(reader, new HoldPolicy(ClearHold(resource)));

        await Assert.ThrowsAsync<InvalidOperationException>(async () =>
            await service.EvaluateAsync(resource, UtcNow(), new TestTransaction(), CancellationToken.None));
    }

    [Fact]
    public async Task Hold_storage_failure_propagates_instead_of_defaulting_to_clear()
    {
        var resource = Resource();
        var holdPolicy = new HoldPolicy(ClearHold(resource)) { Failure = new InvalidOperationException("hold store unavailable") };
        var service = new OrganizationRetentionPolicyService(new EvidenceReader(null), holdPolicy);

        await Assert.ThrowsAsync<InvalidOperationException>(async () =>
            await service.EvaluateAsync(resource, UtcNow(), new TestTransaction(), CancellationToken.None));
    }

    [Fact]
    public async Task Evaluation_time_must_be_utc()
    {
        var resource = Resource();
        var service = new OrganizationRetentionPolicyService(
            new EvidenceReader(null), new HoldPolicy(ClearHold(resource)));

        await Assert.ThrowsAsync<ArgumentException>(async () =>
            await service.EvaluateAsync(
                resource,
                UtcNow().ToOffset(TimeSpan.FromHours(1)),
                new TestTransaction(),
                CancellationToken.None));
    }

    private static OrganizationResourceReference Resource() =>
        new(OrganizationResourceKind.Branch, Guid.NewGuid());

    private static DateTimeOffset UtcNow() =>
        new(2026, 12, 1, 0, 0, 0, TimeSpan.Zero);

    private static OrganizationLegalHoldEvaluation ClearHold(OrganizationResourceReference resource) =>
        OrganizationLegalHoldEvaluation.Create(
            resource,
            OrganizationLegalHoldState.Clear,
            OrganizationLegalHoldSurface.AllRequired,
            UtcNow(),
            "hold-policy-test-v1");

    private static OrganizationRetentionEvidence StoredEvidence(
        OrganizationResourceReference resource,
        OrganizationRetentionClass recordClass,
        DateTimeOffset? sensitiveChange = null) =>
        OrganizationRetentionEvidence.Create(
            resource,
            OrganizationRetentionClassificationEvidence.Create(
                new[] { recordClass },
                OrganizationRetentionPolicyEvaluator.AcceptedScheduleVersion,
                "test-classification-approval",
                "test-records-authority",
                UtcNow(),
                legalClassificationConfirmed: true),
            financialYearEndUtc: null,
            sensitiveChangeRecordedAtUtc: sensitiveChange,
            recordCreatedAtUtc: null,
            approvedEventClosedAtUtc: null,
            isLinkedToCommercialFinancialEvidence: false);

    private sealed class EvidenceReader : IOrganizationRetentionEvidenceReader
    {
        private readonly OrganizationRetentionEvidence? _evidence;
        public EvidenceReader(OrganizationRetentionEvidence? evidence) => _evidence = evidence;
        public IOrganizationTransaction? Transaction { get; private set; }
        public OrganizationResourceReference? Resource { get; private set; }
        public Exception? Failure { get; init; }

        public ValueTask<OrganizationRetentionEvidence?> ReadAsync(
            OrganizationResourceReference resource,
            IOrganizationTransaction transaction,
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            Transaction = transaction;
            Resource = resource;
            if (Failure is not null) throw Failure;
            return ValueTask.FromResult(_evidence);
        }
    }

    private sealed class HoldPolicy : IOrganizationLegalHoldPolicy
    {
        private readonly OrganizationLegalHoldEvaluation _hold;
        public HoldPolicy(OrganizationLegalHoldEvaluation hold) => _hold = hold;
        public IOrganizationTransaction? Transaction { get; private set; }
        public OrganizationResourceReference? Resource { get; private set; }
        public Exception? Failure { get; init; }

        public ValueTask<OrganizationLegalHoldEvaluation> EvaluateAsync(
            OrganizationResourceReference resource,
            IOrganizationTransaction transaction,
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            Transaction = transaction;
            Resource = resource;
            if (Failure is not null) throw Failure;
            return ValueTask.FromResult(_hold);
        }
    }

    private sealed class TestTransaction : IOrganizationTransaction
    {
        public ValueTask CommitAsync(CancellationToken cancellationToken) => ValueTask.CompletedTask;
        public ValueTask RollbackAsync(CancellationToken cancellationToken) => ValueTask.CompletedTask;
        public ValueTask DisposeAsync() => ValueTask.CompletedTask;
    }
}
