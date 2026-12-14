using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.Organization.Application;
using MDGsm.Organization.Domain;
using Xunit;

namespace MDGsm.Domain.Tests.Organization;

public sealed class OrganizationLegalHoldPolicyTests
{
    private static readonly DateTimeOffset Now = new(2026, 12, 2, 10, 0, 0, TimeSpan.Zero);
    private static OrganizationResourceReference Resource() =>
        new(OrganizationResourceKind.Branch, Guid.NewGuid());
    private static AccountReference Account() => AccountReference.From(Guid.NewGuid());

    [Fact]
    public async Task Pending_case_blocks_even_when_all_surfaces_are_reported_covered()
    {
        var resource = Resource();
        var hold = OrganizationLegalHoldCase.Request(Guid.NewGuid(), resource, Account(), "reason",
            "request-evidence", "idem", Now);
        var tx = new TestTransaction();
        var cases = new CaseReader(new[] { hold });
        var coverage = new CoverageReader(new OrganizationLegalHoldCoverageEvidence(
            resource, OrganizationLegalHoldSurface.AllRequired, "hold-policy-v1", Now));
        var policy = new OrganizationLegalHoldPolicy(cases, coverage);

        var result = await policy.EvaluateAsync(resource, tx, CancellationToken.None);

        Assert.Equal(OrganizationLegalHoldState.Pending, result.State);
        Assert.True(result.BlocksArchiveOrDisposal);
        Assert.Same(tx, cases.Transaction);
        Assert.Same(tx, coverage.Transaction);
    }

    [Fact]
    public async Task No_cases_with_partial_coverage_is_not_authoritatively_clear()
    {
        var resource = Resource();
        var policy = new OrganizationLegalHoldPolicy(
            new CaseReader(Array.Empty<OrganizationLegalHoldCase>()),
            new CoverageReader(new OrganizationLegalHoldCoverageEvidence(
                resource, OrganizationLegalHoldSurface.PrimaryRecord, "hold-policy-v1", Now)));

        var result = await policy.EvaluateAsync(resource, new TestTransaction(), CancellationToken.None);

        Assert.Equal(OrganizationLegalHoldState.Clear, result.State);
        Assert.False(result.IsAuthoritativelyClear);
        Assert.True(result.BlocksArchiveOrDisposal);
    }

    [Fact]
    public async Task Coverage_for_another_resource_is_unavailable_not_clear()
    {
        var resource = Resource();
        var policy = new OrganizationLegalHoldPolicy(
            new CaseReader(Array.Empty<OrganizationLegalHoldCase>()),
            new CoverageReader(new OrganizationLegalHoldCoverageEvidence(
                Resource(), OrganizationLegalHoldSurface.AllRequired, "hold-policy-v1", Now)));

        var result = await policy.EvaluateAsync(resource, new TestTransaction(), CancellationToken.None);

        Assert.Equal(OrganizationLegalHoldState.Unavailable, result.State);
        Assert.True(result.BlocksArchiveOrDisposal);
    }

    [Fact]
    public async Task Missing_coverage_fails_closed()
    {
        var resource = Resource();
        var policy = new OrganizationLegalHoldPolicy(
            new CaseReader(Array.Empty<OrganizationLegalHoldCase>()),
            new CoverageReader(null));

        var result = await policy.EvaluateAsync(resource, new TestTransaction(), CancellationToken.None);

        Assert.Equal(OrganizationLegalHoldState.Unavailable, result.State);
        Assert.True(result.BlocksArchiveOrDisposal);
    }

    private sealed class TestTransaction : IOrganizationTransaction
    {
        public ValueTask CommitAsync(CancellationToken cancellationToken) => ValueTask.CompletedTask;
        public ValueTask RollbackAsync(CancellationToken cancellationToken) => ValueTask.CompletedTask;
        public ValueTask DisposeAsync() => ValueTask.CompletedTask;
    }

    private sealed class CaseReader(IReadOnlyList<OrganizationLegalHoldCase> result) : IOrganizationLegalHoldCaseQueryRepository
    {
        public IOrganizationTransaction? Transaction { get; private set; }
        public ValueTask<IReadOnlyList<OrganizationLegalHoldCase>> ReadByResourceAsync(
            OrganizationResourceReference resource, IOrganizationTransaction transaction, CancellationToken cancellationToken)
        {
            Transaction = transaction;
            return ValueTask.FromResult(result);
        }
    }

    private sealed class CoverageReader(OrganizationLegalHoldCoverageEvidence? result) : IOrganizationLegalHoldCoverageReader
    {
        public IOrganizationTransaction? Transaction { get; private set; }
        public ValueTask<OrganizationLegalHoldCoverageEvidence?> ReadAsync(
            OrganizationResourceReference resource, IOrganizationTransaction transaction, CancellationToken cancellationToken)
        {
            Transaction = transaction;
            return ValueTask.FromResult(result);
        }
    }
}
