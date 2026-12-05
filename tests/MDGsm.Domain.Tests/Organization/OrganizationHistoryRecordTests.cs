using System;
using System.Collections.Generic;
using System.Linq;
using MDGsm.Organization.Application;
using MDGsm.Organization.Domain;
using Xunit;

namespace MDGsm.Domain.Tests.Organization;

public sealed class OrganizationHistoryRecordTests
{
    private static AccountReference Account()=>AccountReference.From(Guid.NewGuid());
    private static OrganizationHistoryChange Change()=>OrganizationHistoryChange.Create(OrganizationHistoryField.Name,"Old","New");
    private static OrganizationHistoryRecord Create(
        AccountReference? actor=null,
        AccountReference? subject=null,
        AccountReference? approver=null,
        OrganizationHistoryApprovalMode mode=OrganizationHistoryApprovalMode.NotRequired,
        IReadOnlyCollection<OrganizationHistoryChange>? changes=null,
        OrganizationResourceKind resourceKind=OrganizationResourceKind.Branch)=>
        OrganizationHistoryRecord.Create(
            Guid.NewGuid(),
            actor??Account(),
            subject,
            approver,
            mode,
            new OrganizationResourceReference(resourceKind,Guid.NewGuid()),
            "branch.renamed",
            "Owner requested branch rename",
            DateTimeOffset.UtcNow,
            DateTimeOffset.UtcNow,
            2,
            "org-branch-rename-01",
            Guid.NewGuid(),
            changes??new[]{Change()});

    [Fact]
    public void History_record_keeps_complete_attribution_and_transition_metadata()
    {
        var actor=Account();
        var subject=Account();
        var approver=Account();
        var record=Create(actor,subject,approver,OrganizationHistoryApprovalMode.DistinctSecondApprover);

        Assert.Equal(actor,record.Actor);
        Assert.Equal(subject,record.Subject);
        Assert.Equal(approver,record.Approver);
        Assert.Equal(OrganizationHistoryApprovalMode.DistinctSecondApprover,record.ApprovalMode);
        Assert.Equal(2,record.AggregateVersion);
        Assert.Equal("branch.renamed",record.OperationCode);
        Assert.Single(record.Changes);
    }

    [Fact]
    public void History_changes_are_copied_and_exposed_read_only()
    {
        var changes=new List<OrganizationHistoryChange>{Change()};
        var record=Create(changes:changes);
        changes.Add(OrganizationHistoryChange.Create(OrganizationHistoryField.StatusCode,null,"ACTIVE"));

        Assert.Single(record.Changes);
        var view=Assert.IsAssignableFrom<IList<OrganizationHistoryChange>>(record.Changes);
        Assert.Throws<NotSupportedException>(()=>view.Add(Change()));
    }

    [Fact]
    public void Second_approver_must_be_distinct_from_actor_and_subject()
    {
        var actor=Account();
        var subject=Account();
        Assert.Throws<ArgumentException>(()=>Create(actor,subject,actor,OrganizationHistoryApprovalMode.DistinctSecondApprover));
        Assert.Throws<ArgumentException>(()=>Create(actor,subject,subject,OrganizationHistoryApprovalMode.DistinctSecondApprover));
    }

    [Fact]
    public void Product_owner_direct_path_allows_actor_equal_subject_without_second_approver()
    {
        var owner=Account();
        var record=Create(owner,owner,null,OrganizationHistoryApprovalMode.ProductOwnerDirect,resourceKind:OrganizationResourceKind.AccountBranchAssignment);
        Assert.Equal(owner,record.Actor);
        Assert.Equal(owner,record.Subject);
        Assert.Null(record.Approver);
    }

    [Fact]
    public void Product_owner_direct_path_allows_self_or_other_account_branch_and_warehouse_assignments()
    {
        var owner=Account();
        var otherAccount=Account();

        Assert.Throws<ArgumentException>(()=>Create(owner,owner,null,OrganizationHistoryApprovalMode.ProductOwnerDirect));

        var ownBranch=Create(owner,owner,null,OrganizationHistoryApprovalMode.ProductOwnerDirect,
            resourceKind:OrganizationResourceKind.AccountBranchAssignment);
        var otherBranch=Create(owner,otherAccount,null,OrganizationHistoryApprovalMode.ProductOwnerDirect,
            resourceKind:OrganizationResourceKind.AccountBranchAssignment);
        var otherWarehouse=Create(owner,otherAccount,null,OrganizationHistoryApprovalMode.ProductOwnerDirect,
            resourceKind:OrganizationResourceKind.AccountWarehouseAssignment);

        Assert.Equal(owner,ownBranch.Subject);
        Assert.Equal(otherAccount,otherBranch.Subject);
        Assert.Equal(otherAccount,otherWarehouse.Subject);
        Assert.Null(otherBranch.Approver);
        Assert.Null(otherWarehouse.Approver);
    }

    [Fact]
    public void History_record_rejects_noncanonical_operation_and_invalid_version_or_time()
    {
        Assert.Throws<ArgumentException>(()=>OrganizationHistoryRecord.Create(
            Guid.NewGuid(),Account(),null,null,OrganizationHistoryApprovalMode.NotRequired,
            new OrganizationResourceReference(OrganizationResourceKind.Branch,Guid.NewGuid()),
            "Branch.Renamed","reason",DateTimeOffset.UtcNow,DateTimeOffset.UtcNow,1,
            "key",Guid.NewGuid(),new[]{Change()}));
        Assert.Throws<ArgumentOutOfRangeException>(()=>CreateWithVersion(0));
        Assert.Throws<ArgumentException>(()=>CreateWithNonUtcTime());
    }

    private static OrganizationHistoryRecord CreateWithVersion(long version)=>
        OrganizationHistoryRecord.Create(
            Guid.NewGuid(),Account(),null,null,OrganizationHistoryApprovalMode.NotRequired,
            new OrganizationResourceReference(OrganizationResourceKind.Branch,Guid.NewGuid()),
            "branch.renamed","reason",DateTimeOffset.UtcNow,DateTimeOffset.UtcNow,version,
            "key",Guid.NewGuid(),new[]{Change()});

    private static OrganizationHistoryRecord CreateWithNonUtcTime()=>
        OrganizationHistoryRecord.Create(
            Guid.NewGuid(),Account(),null,null,OrganizationHistoryApprovalMode.NotRequired,
            new OrganizationResourceReference(OrganizationResourceKind.Branch,Guid.NewGuid()),
            "branch.renamed","reason",DateTimeOffset.UtcNow.ToOffset(TimeSpan.FromHours(1)),DateTimeOffset.UtcNow,1,
            "key",Guid.NewGuid(),new[]{Change()});
}