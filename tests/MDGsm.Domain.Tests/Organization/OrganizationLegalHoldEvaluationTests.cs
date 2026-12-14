using System;
using MDGsm.Organization.Domain;
using Xunit;

namespace MDGsm.Domain.Tests.Organization;

public sealed class OrganizationLegalHoldEvaluationTests
{
    private static OrganizationResourceReference Resource()=>new(OrganizationResourceKind.Branch,Guid.NewGuid());
    [Fact]
    public void Clear_requires_complete_evidence_scope_and_versioned_policy()
    {
        var complete=OrganizationLegalHoldEvaluation.Create(
            Resource(),
            OrganizationLegalHoldState.Clear,
            OrganizationLegalHoldSurface.AllRequired,
            DateTimeOffset.UtcNow,
            "hold-policy-v1");
        Assert.True(complete.IsAuthoritativelyClear);
        Assert.False(complete.BlocksArchiveOrDisposal);
    }

    [Fact]
    public void Clear_with_partial_scope_is_not_authoritative()
    {
        var partial=OrganizationLegalHoldEvaluation.Create(
            Resource(),
            OrganizationLegalHoldState.Clear,
            OrganizationLegalHoldSurface.PrimaryRecord | OrganizationLegalHoldSurface.HistoricalVersions,
            DateTimeOffset.UtcNow,
            "hold-policy-v1");
        Assert.False(partial.IsAuthoritativelyClear);
        Assert.True(partial.BlocksArchiveOrDisposal);
    }

    [Theory]
    [InlineData(OrganizationLegalHoldState.Active)]
    [InlineData(OrganizationLegalHoldState.Pending)]
    [InlineData(OrganizationLegalHoldState.Unknown)]
    [InlineData(OrganizationLegalHoldState.Unavailable)]
    public void Non_clear_states_always_block(OrganizationLegalHoldState state)
    {
        var result=OrganizationLegalHoldEvaluation.Create(
            Resource(),
            state,
            OrganizationLegalHoldSurface.AllRequired,
            DateTimeOffset.UtcNow,
            "hold-policy-v1");
        Assert.True(result.BlocksArchiveOrDisposal);
    }

    [Fact]
    public void Evaluation_requires_a_non_null_resource_reference()
    {
        Assert.Throws<ArgumentNullException>(()=>OrganizationLegalHoldEvaluation.Create(
            null!,
            OrganizationLegalHoldState.Clear,
            OrganizationLegalHoldSurface.AllRequired,
            DateTimeOffset.UtcNow,
            "hold-policy-v1"));
    }

    [Fact]
    public void Evaluation_requires_UTC_timestamp()
    {
        Assert.Throws<ArgumentException>(()=>OrganizationLegalHoldEvaluation.Create(
            Resource(),
            OrganizationLegalHoldState.Clear,
            OrganizationLegalHoldSurface.AllRequired,
            DateTimeOffset.UtcNow.ToOffset(TimeSpan.FromHours(1)),
            "hold-policy-v1"));
    }
}