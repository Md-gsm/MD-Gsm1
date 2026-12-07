using System.Xml.Linq;
using MDGsm.Organization.Domain;
using Xunit;

namespace MDGsm.Domain.Tests;

public sealed class OrganizationDomainModelTests
{
    private static Guid G()=>Guid.NewGuid();
    private static OrganizationLegalHoldEvaluation ClearHold(OrganizationResourceKind kind,Guid id)=>OrganizationLegalHoldEvaluation.Create(new OrganizationResourceReference(kind,id),OrganizationLegalHoldState.Clear,OrganizationLegalHoldSurface.AllRequired,DateTimeOffset.UtcNow,"hold-scope-test-v1");
    private static BranchId Bid()=>BranchId.From(G());
    private static WarehouseId Wid()=>WarehouseId.From(G());
    private static Branch Branch()=>MDGsm.Organization.Domain.Branch.Create(Bid(),BusinessCode.Create("B-01"),"Main Branch");
    private static Warehouse Warehouse(Branch? b=null)=>MDGsm.Organization.Domain.Warehouse.Create(Wid(),BusinessCode.Create("W-01"),"Main Warehouse",b??Branch());
    private static EmployeeProfile Profile(string number="EMP-01")=>EmployeeProfile.Create(EmployeeNumber.Create(number),EmployeeStatus.Create("ACTIVE"),new DateOnly(2025,1,1),DateTimeOffset.UtcNow);
    private static Employment MakeEmployment(EmploymentId id,EmployeeId employee,OrganizationUnitId? department=null,PositionReference? position=null)=>Employment.Create(id,employee,EmploymentType.Create("FULL_TIME"),new DateOnly(2025,1,1),department,position,EmploymentStatus.Create("ACTIVE"));

    [Fact] public void Typed_ids_reject_empty_guids(){Assert.Throws<ArgumentException>(()=>BranchId.From(Guid.Empty));Assert.Throws<ArgumentException>(()=>WarehouseId.From(Guid.Empty));Assert.Throws<ArgumentException>(()=>AccountReference.From(Guid.Empty));Assert.Throws<ArgumentException>(()=>PartyReference.From(Guid.Empty));Assert.Throws<ArgumentException>(()=>PublicEmployeeId.From(Guid.Empty));}
    [Fact] public void Default_struct_ids_cannot_bypass_factory_validation()
    {
        Assert.Throws<ArgumentException>(()=>MDGsm.Organization.Domain.Organization.Create(default,OrganizationStatus.Create("ACTIVE")));
        Assert.Throws<ArgumentException>(()=>MDGsm.Organization.Domain.Branch.Create(default,BusinessCode.Create("B"),"Branch"));
        Assert.Throws<ArgumentException>(()=>MDGsm.Organization.Domain.Warehouse.Create(default,BusinessCode.Create("W"),"Warehouse",Branch()));
        Assert.Throws<ArgumentException>(()=>OrganizationUnit.Create(default,BusinessCode.Create("OU"),"Unit",OrganizationUnitStatus.Create("ACTIVE")));
        Assert.Throws<ArgumentException>(()=>Employee.Create(default,PublicEmployeeId.From(G()),null,Profile()));
        Assert.Throws<ArgumentException>(()=>MakeEmployment(default,EmployeeId.From(G())));
        Assert.Throws<ArgumentException>(()=>AccountBranchAssignment.Create(default,AccountReference.From(G()),Branch()));
        var account=AccountReference.From(G());var branch=Branch();var warehouse=Warehouse(branch);
        Assert.Throws<ArgumentException>(()=>AccountWarehouseAssignment.Create(default,account,warehouse,branch));
        Assert.Throws<ArgumentException>(()=>StorageLocation.Create(default,warehouse,BusinessCode.Create("S"),"Section",StorageLocationKind.Section));
    }
    [Fact] public void Business_code_and_employee_number_reject_missing_values(){Assert.Throws<ArgumentException>(()=>BusinessCode.Create(""));Assert.Throws<ArgumentException>(()=>BusinessCode.Create("  "));Assert.Throws<ArgumentException>(()=>EmployeeNumber.Create(" "));}
    [Fact] public void Organization_root_has_stable_id_and_status_without_multi_company_scope(){var id=OrganizationId.From(G());var org=MDGsm.Organization.Domain.Organization.Create(id,OrganizationStatus.Create("ACTIVE"));org.ChangeStatus(OrganizationStatus.Create("INACTIVE"));Assert.Equal(id,org.Id);Assert.Equal("INACTIVE",org.Status.Code);}
    [Fact] public void Organization_unit_has_code_status_and_self_hierarchy()
    {
        var id=OrganizationUnitId.From(G());var unit=OrganizationUnit.Create(id,BusinessCode.Create("OU-01")," Repair ",OrganizationUnitStatus.Create("ACTIVE"));
        Assert.Equal("Repair",unit.UnitName);unit.Rename(" Parts ");Assert.Equal("Parts",unit.UnitName);
        var parent=OrganizationUnitId.From(G());unit.SetParent(parent,new[]{parent});Assert.Equal(parent,unit.ParentOrganizationUnitId);
        Assert.Throws<InvalidOperationException>(()=>unit.SetParent(parent,new[]{parent,id}));
        unit.ChangeStatus(OrganizationUnitStatus.Create("INACTIVE"));Assert.Equal("INACTIVE",unit.Status.Code);
    }
    [Fact] public void Employee_keeps_party_reference_opaque_and_optional()
    {
        var party=PartyReference.From(G());var e=Employee.Create(EmployeeId.From(G()),PublicEmployeeId.From(G()),party,Profile());
        Assert.Equal(party,e.PartyReference);Assert.Equal("EMP-01",e.Profile.EmployeeNumber.Value);
        var noParty=Employee.Create(EmployeeId.From(G()),PublicEmployeeId.From(G()),null,Profile("EMP-02"));Assert.Null(noParty.PartyReference);
    }
    [Fact] public void Employee_profile_validates_dates_and_status_change_preserves_identity()
    {
        var profile=Profile();var changed=profile.ChangeStatus(EmployeeStatus.Create("INACTIVE"));
        Assert.Equal(profile.EmployeeNumber,changed.EmployeeNumber);Assert.Equal(profile.CreatedAtUtc,changed.CreatedAtUtc);Assert.Equal("INACTIVE",changed.Status.Code);
        var ended=profile.End(new DateOnly(2025,5,1));Assert.Equal(new DateOnly(2025,5,1),ended.EndDate);
        Assert.Throws<ArgumentOutOfRangeException>(()=>profile.End(new DateOnly(2024,12,31)));
        Assert.Throws<ArgumentException>(()=>EmployeeProfile.Create(EmployeeNumber.Create("E"),EmployeeStatus.Create("ACTIVE"),new DateOnly(2025,1,1),new DateTimeOffset(2025,1,1,0,0,0,TimeSpan.FromHours(3))));
    }
    [Fact] public void Employment_is_one_to_many_history_with_optional_department_and_position()
    {
        var employee=EmployeeId.From(G());var first=MakeEmployment(EmploymentId.From(G()),employee);var second=MakeEmployment(EmploymentId.From(G()),employee,OrganizationUnitId.From(G()),PositionReference.From(G()));
        Assert.Equal(employee,first.EmployeeId);Assert.Equal(employee,second.EmployeeId);Assert.Null(first.DepartmentId);Assert.NotNull(second.DepartmentId);Assert.NotNull(second.PositionId);
        var ended=first.End(new DateOnly(2025,5,1));Assert.False(ended.IsActive);Assert.Throws<ArgumentOutOfRangeException>(()=>first.End(new DateOnly(2024,12,31)));Assert.Throws<InvalidOperationException>(()=>ended.End(new DateOnly(2025,6,1)));
        Assert.Equal("INACTIVE",second.ChangeStatus(EmploymentStatus.Create("INACTIVE")).Status.Code);
    }
    [Fact] public void Branch_deactivation_requires_children_inactive(){var b=Branch();Assert.Throws<InvalidOperationException>(()=>b.Deactivate(false));b.Deactivate(true);Assert.Equal(OrganizationResourceStatus.Inactive,b.Status);b.Reactivate();Assert.True(b.IsActive);}
    [Fact] public void Branch_archive_requires_all_prerequisites_and_is_terminal(){var b=Branch();var p=new BranchArchivePreconditions(true,false,false,ClearHold(OrganizationResourceKind.Branch,b.Id.Value));Assert.Throws<InvalidOperationException>(()=>b.Archive(p));b.Deactivate(true);Assert.Throws<InvalidOperationException>(()=>b.Archive(new BranchArchivePreconditions(false,false,false,ClearHold(OrganizationResourceKind.Branch,b.Id.Value))));b.Archive(p);Assert.Equal(OrganizationResourceStatus.Archived,b.Status);Assert.Throws<InvalidOperationException>(()=>b.Reactivate());}
    [Fact] public void Warehouse_creation_requires_active_branch(){var b=Branch();b.Deactivate(true);Assert.Throws<InvalidOperationException>(()=>MDGsm.Organization.Domain.Warehouse.Create(Wid(),BusinessCode.Create("W"),"Warehouse",b));}
    [Fact] public void Warehouse_reassignment_requires_inactive_and_active_destination(){var source=Branch();var dest=Branch();var w=Warehouse(source);Assert.Throws<InvalidOperationException>(()=>w.ReassignBranch(dest));w.Deactivate();w.ReassignBranch(dest);Assert.Equal(dest.Id,w.BranchId);w.Reactivate(true);Assert.True(w.IsActive);}
    [Fact] public void Warehouse_reactivation_requires_active_branch(){var w=Warehouse();w.Deactivate();Assert.Throws<InvalidOperationException>(()=>w.Reactivate(false));}
    [Fact] public void Warehouse_archive_requires_no_active_dependents(){var w=Warehouse();w.Deactivate();Assert.Throws<InvalidOperationException>(()=>w.Archive(new WarehouseArchivePreconditions(true,false,false,ClearHold(OrganizationResourceKind.Warehouse,w.Id.Value))));w.Archive(new WarehouseArchivePreconditions(false,false,false,ClearHold(OrganizationResourceKind.Warehouse,w.Id.Value)));Assert.Equal(OrganizationResourceStatus.Archived,w.Status);Assert.Throws<InvalidOperationException>(()=>w.Reactivate(true));}
    [Fact] public void Storage_location_enforces_section_shelf_bin_chain(){var w=Warehouse();var s=StorageLocation.Create(StorageLocationId.From(G()),w,BusinessCode.Create("S"),"Section",StorageLocationKind.Section);var sh=StorageLocation.Create(StorageLocationId.From(G()),w,BusinessCode.Create("SH"),"Shelf",StorageLocationKind.Shelf,s);var bin=StorageLocation.Create(StorageLocationId.From(G()),w,BusinessCode.Create("BIN"),"Bin",StorageLocationKind.Bin,sh);Assert.Equal(w.Id,bin.WarehouseId);Assert.Equal(sh.Id,bin.ParentId);Assert.Throws<ArgumentException>(()=>StorageLocation.Create(StorageLocationId.From(G()),w,BusinessCode.Create("BAD"),"Shelf",StorageLocationKind.Shelf));}
    [Fact] public void Storage_location_parent_must_be_same_warehouse(){var a=Warehouse();var b=Warehouse();var s=StorageLocation.Create(StorageLocationId.From(G()),a,BusinessCode.Create("S"),"Section",StorageLocationKind.Section);Assert.Throws<ArgumentException>(()=>StorageLocation.Create(StorageLocationId.From(G()),b,BusinessCode.Create("SH"),"Shelf",StorageLocationKind.Shelf,s));}
    [Fact] public void Branch_assignment_is_explicit_and_revocation_terminal(){var account=AccountReference.From(G());var assignment=AccountBranchAssignment.Create(AccountBranchAssignmentId.From(G()),account,Branch());assignment.Revoke();Assert.Equal(AssignmentStatus.Revoked,assignment.Status);Assert.Throws<InvalidOperationException>(()=>assignment.Revoke());}
    [Fact] public void Warehouse_assignment_is_a_separate_exact_grant(){var account=AccountReference.From(G());var b=Branch();var w=Warehouse(b);var branchGrant=AccountBranchAssignment.Create(AccountBranchAssignmentId.From(G()),account,b);Assert.True(branchGrant.IsActive);var warehouseGrant=AccountWarehouseAssignment.Create(AccountWarehouseAssignmentId.From(G()),account,w,b);Assert.Equal(w.Id,warehouseGrant.WarehouseId);}
    [Fact] public void Warehouse_assignment_requires_active_matching_branch(){var account=AccountReference.From(G());var b=Branch();var w=Warehouse(b);Assert.Throws<InvalidOperationException>(()=>AccountWarehouseAssignment.Create(AccountWarehouseAssignmentId.From(G()),account,w,Branch()));b.Deactivate(true);Assert.Throws<InvalidOperationException>(()=>AccountWarehouseAssignment.Create(AccountWarehouseAssignmentId.From(G()),account,w,b));}
    [Fact] public void Warehouse_assignment_remains_bound_to_warehouse_after_branch_change(){var account=AccountReference.From(G());var source=Branch();var dest=Branch();var w=Warehouse(source);var grant=AccountWarehouseAssignment.Create(AccountWarehouseAssignmentId.From(G()),account,w,source);w.Deactivate();w.ReassignBranch(dest);Assert.Equal(w.Id,grant.WarehouseId);Assert.Equal(dest.Id,w.BranchId);}
    [Fact] public void Organization_domain_project_is_isolated_and_in_solution(){var root=FindRoot();var path=Path.Combine(root,"src","Modules","Organization","Domain","MDGsm.Organization.Domain.csproj");Assert.Empty(XDocument.Load(path).Descendants("ProjectReference"));Assert.Contains("src\\Modules\\Organization\\Domain\\MDGsm.Organization.Domain.csproj",File.ReadAllText(Path.Combine(root,"MDGsm.sln")));Assert.Contains("src\\Modules\\Organization\\Domain\\MDGsm.Organization.Domain.csproj",File.ReadAllText(Path.Combine(root,"tests","MDGsm.Domain.Tests","MDGsm.Domain.Tests.csproj")));}
    [Fact]
    public void Branch_archive_rejects_clear_hold_evaluated_for_a_different_resource()
    {
        var b=Branch();
        b.Deactivate(true);
        var unrelated=OrganizationLegalHoldEvaluation.Create(
            new OrganizationResourceReference(OrganizationResourceKind.Branch,G()),
            OrganizationLegalHoldState.Clear,
            OrganizationLegalHoldSurface.AllRequired,
            DateTimeOffset.UtcNow,
            "hold-scope-test-v1");
        Assert.Throws<InvalidOperationException>(()=>b.Archive(new BranchArchivePreconditions(true,false,false,unrelated)));
    }

    [Theory]
    [InlineData(OrganizationLegalHoldState.Active)]
    [InlineData(OrganizationLegalHoldState.Pending)]
    [InlineData(OrganizationLegalHoldState.Unknown)]
    [InlineData(OrganizationLegalHoldState.Unavailable)]
    public void Branch_archive_fails_closed_when_hold_is_not_authoritatively_clear(OrganizationLegalHoldState state)
    {
        var b=Branch();
        b.Deactivate(true);
        var hold=OrganizationLegalHoldEvaluation.Create(new OrganizationResourceReference(OrganizationResourceKind.Branch,b.Id.Value),state,OrganizationLegalHoldSurface.AllRequired,DateTimeOffset.UtcNow,"hold-scope-test-v1");
        var p=new BranchArchivePreconditions(true,false,false,hold);
        Assert.Throws<InvalidOperationException>(()=>b.Archive(p));
    }

    [Fact]
    public void Warehouse_archive_fails_closed_when_hold_coverage_is_incomplete()
    {
        var w=Warehouse();
        w.Deactivate();
        var partial=OrganizationLegalHoldEvaluation.Create(new OrganizationResourceReference(OrganizationResourceKind.Warehouse,w.Id.Value),OrganizationLegalHoldState.Clear,OrganizationLegalHoldSurface.PrimaryRecord,DateTimeOffset.UtcNow,"hold-scope-test-v1");
        Assert.Throws<InvalidOperationException>(()=>w.Archive(new WarehouseArchivePreconditions(false,false,false,partial)));
    }

    private static string FindRoot(){var d=new DirectoryInfo(AppContext.BaseDirectory);while(d is not null&&!File.Exists(Path.Combine(d.FullName,"MDGsm.sln")))d=d.Parent;return d?.FullName??throw new DirectoryNotFoundException("Could not locate MDGsm.sln.");}
}
