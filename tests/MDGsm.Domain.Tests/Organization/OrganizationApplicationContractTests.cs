using System;
using MDGsm.Organization.Application;
using MDGsm.Organization.Domain;
using Xunit;

namespace MDGsm.Domain.Tests.Organization;

public sealed class OrganizationApplicationContractTests
{
    [Fact]
    public void RequestContext_requires_nonempty_actor_and_correlation()
    {
        Assert.Throws<ArgumentException>(() => OrganizationRequestContext.Create(default, Guid.NewGuid(), DateTimeOffset.UtcNow));
        Assert.Throws<ArgumentException>(() => OrganizationRequestContext.Create(AccountReference.From(Guid.NewGuid()), Guid.Empty, DateTimeOffset.UtcNow));
    }

    [Fact]
    public void RequestContext_requires_utc_and_nonnegative_expected_version()
    {
        var actor = AccountReference.From(Guid.NewGuid());
        Assert.Throws<ArgumentException>(() => OrganizationRequestContext.Create(actor, Guid.NewGuid(), DateTimeOffset.UtcNow.ToOffset(TimeSpan.FromHours(1))));
        Assert.Throws<ArgumentOutOfRangeException>(() => OrganizationRequestContext.Create(actor, Guid.NewGuid(), DateTimeOffset.UtcNow, -1));
    }

    [Fact]
    public void Command_requires_context_and_payload()
    {
        var context = OrganizationRequestContext.Create(AccountReference.From(Guid.NewGuid()), Guid.NewGuid(), DateTimeOffset.UtcNow);
        Assert.Throws<ArgumentNullException>(() => new OrganizationCommand<CreateBranchCommand>(null!, new CreateBranchCommand(Guid.NewGuid(), "B1", "Branch")));
        Assert.Throws<ArgumentNullException>(() => new OrganizationCommand<CreateBranchCommand>(context, null!));
    }

    [Fact]
    public void Resource_reference_rejects_empty_id_and_unknown_kind()
    {
        Assert.Throws<ArgumentException>(() => new OrganizationResourceReference(OrganizationResourceKind.Branch, Guid.Empty));
        Assert.Throws<ArgumentOutOfRangeException>(() => new OrganizationResourceReference((OrganizationResourceKind)999, Guid.NewGuid()));
    }

    [Fact]
    public void Failure_result_cannot_use_success_status()
    {
        Assert.Throws<ArgumentException>(() => OrganizationOperationResult<Guid>.Failure(OrganizationOperationStatus.Succeeded, "invalid"));
    }
}
