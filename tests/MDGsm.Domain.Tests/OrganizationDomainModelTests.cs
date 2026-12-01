using System.Xml.Linq;
using MDGsm.Organization.Domain;
using Xunit;

namespace MDGsm.Domain.Tests;

public sealed class OrganizationDomainModelTests
{
    private static Guid G()=>Guid.NewGuid();
    private static BranchId Bid()=>BranchId.From(G());
    private static WarehouseId Wid()=>WarehouseId.From(G());
    private static Branch Branch()=>MDGsm.Organization.Domain.Branch.Create(Bid(),BusinessCode.Create("B-01"),"Main Branch");
    private static Warehouse Warehouse(Branch? b=null)=>MDGsm.Organization.Domain.Warehouse.Create(Wid(),BusinessCode.Create("W-01"),"Main Warehouse",b??Branch());

    [Fact] public void Typed_ids_reject_empty_guids(){Assert.Throws<ArgumentException>(()=>BranchId.From(Guid.Empty));Assert.Throws<ArgumentException>(()=>WarehouseId.From(Guid.Empty));Assert.Throws<ArgumentException>(()=>AccountReference.From(Guid.Empty));Assert.Throws<ArgumentException>(()=>PartyReference.From(Guid.Empty));}
    [Fact] public void Default_struct_ids_cannot_bypass_factory_validation()
    {
        Assert.Throws<ArgumentException>(()=>MDGsm.Organization.Domain.Branch.Create(default,BusinessCode.Create("B"),"Branch"));
        Assert.Throws<ArgumentException>(()=>MDGsm.Organization.Domain.Warehouse.Create(default,BusinessCode.Create("W"),"Warehouse",Branch()));
        Assert.Throws<ArgumentException>(()=>OrganizationUnit.Create(default,"Unit"));
        Assert.Throws<ArgumentException>(()=>Employee.Create(default,PartyReference.From(G())));
        Assert.Throws<ArgumentException>(()=>Employment.Create(default,EmployeeId.From(G()),new DateOnly(2025,1,1)));
        Assert.Throws<ArgumentException>(()=>AccountBranchAssignment.Create(default,AccountReference.From(G()),Branch()));
        var account=AccountReference.From(G());var branch=Branch();var warehouse=Warehouse(branch);
        Assert.Throws<ArgumentException>(()=>AccountWarehouseAssignment.Create(default,account,warehouse,branch));
        Assert.Throws<ArgumentException>(()=>StorageLocation.Create(default,warehouse,BusinessCode.Create("S"),"Section",StorageLocationKind.Section));
    }
    [Fact] public void Master_names_can_be_changed_without_changing_identity()
    {
        var b=Branch();var id=b.Id;b.Rename("  New Branch  ");Assert.Equal(id,b.Id);Assert.Equal("New Branch",b.Name);
        var w=Warehouse();var wid=w.Id;w.Rename("New Warehouse");Assert.Equal(wid,w.Id);Assert.Equal("New Warehouse",w.Name);
    }
    [Fact] public void Business_code_rejects_missing_value(){Assert.Throws<ArgumentException>(()=>BusinessCode.Create(""));Assert.Throws<ArgumentException>(()=>BusinessCode.Create("  "));}
    [Fact] public void Organization_unit_is_optional_grouping_with_renamable_name(){var id=OrganizationUnitId.From(G());var unit=OrganizationUnit.Create(id," Repair ");Assert.Equal("Repair",unit.Name);unit.Rename(" Parts ");Assert.Equal(id,unit.Id);Assert.Equal("Parts",unit.Name);}
    [Fact] public void Employee_keeps_party_reference_opaque(){var party=PartyReference.From(G());Assert.Equal(party,Employee.Create(EmployeeId.From(G()),party).PartyReference);}
    [Fact] public void Employee_party_link_is_optional(){var e=Employee.Create(EmployeeId.From(G()));Assert.Null(e.PartyReference);}
    [Fact] public void Employment_end_is_date_valid_and_terminal(){var e=Employment.Create(EmploymentId.From(G()),EmployeeId.From(G()),new DateOnly(2025,1,1));var ended=e.End(new DateOnly(2025,5,1));Assert.False(ended.IsActive);Assert.Throws<ArgumentOutOfRangeException>(()=>e.End(new DateOnly(2024,12,31)));Assert.Throws<InvalidOperationException>(()=>ended.End(new DateOnly(2025,6,1)));}
    [Fact] public void Branch_deactivation_requires_children_inactive(){var b=Branch();Assert.Throws<InvalidOperationException>(()=>b.Deactivate(false));b.Deactivate(true);Assert.Equal(OrganizationResourceStatus.Inactive,b.Status);b.Reactivate();Assert.True(b.IsActive);}
    [Fact] public void Branch_archive_requires_all_prerequisites_and_is_terminal(){var b=Branch();var p=new BranchArchivePreconditions(true,false,false);Assert.Throws<InvalidOperationException>(()=>b.Archive(p));b.Deactivate(true);Assert.Throws<InvalidOperationException>(()=>b.Archive(new BranchArchivePreconditions(false,false,false)));b.Archive(p);Assert.Equal(OrganizationResourceStatus.Archived,b.Status);Assert.Throws<InvalidOperationException>(()=>b.Reactivate());}
    [Fact] public void Warehouse_creation_requires_active_branch(){var b=Branch();b.Deactivate(true);Assert.Throws<InvalidOperationException>(()=>MDGsm.Organization.Domain.Warehouse.Create(Wid(),BusinessCode.Create("W"),"Warehouse",b));}
    [Fact] public void Warehouse_reassignment_requires_inactive_and_active_destination(){var source=Branch();var dest=Branch();var w=Warehouse(source);Assert.Throws<InvalidOperationException>(()=>w.ReassignBranch(dest));w.Deactivate();w.ReassignBranch(dest);Assert.Equal(dest.Id,w.BranchId);w.Reactivate(true);Assert.True(w.IsActive);}
    [Fact] public void Warehouse_reactivation_requires_active_branch(){var w=Warehouse();w.Deactivate();Assert.Throws<InvalidOperationException>(()=>w.Reactivate(false));}
    [Fact] public void Warehouse_archive_requires_no_active_dependents(){var w=Warehouse();w.Deactivate();Assert.Throws<InvalidOperationException>(()=>w.Archive(new WarehouseArchivePreconditions(true,false,false)));w.Archive(new WarehouseArchivePreconditions(false,false,false));Assert.Equal(OrganizationResourceStatus.Archived,w.Status);Assert.Throws<InvalidOperationException>(()=>w.Reactivate(true));}
    [Fact] public void Storage_location_enforces_section_shelf_bin_chain(){var w=Warehouse();var s=StorageLocation.Create(StorageLocationId.From(G()),w,BusinessCode.Create("S"),"Section",StorageLocationKind.Section);var sh=StorageLocation.Create(StorageLocationId.From(G()),w,BusinessCode.Create("SH"),"Shelf",StorageLocationKind.Shelf,s);var bin=StorageLocation.Create(StorageLocationId.From(G()),w,BusinessCode.Create("BIN"),"Bin",StorageLocationKind.Bin,sh);Assert.Equal(w.Id,bin.WarehouseId);Assert.Equal(sh.Id,bin.ParentId);Assert.Throws<ArgumentException>(()=>StorageLocation.Create(StorageLocationId.From(G()),w,BusinessCode.Create("BAD"),"Shelf",StorageLocationKind.Shelf));}
    [Fact] public void Storage_location_parent_must_be_same_warehouse(){var a=Warehouse();var b=Warehouse();var s=StorageLocation.Create(StorageLocationId.From(G()),a,BusinessCode.Create("S"),"Section",StorageLocationKind.Section);Assert.Throws<ArgumentException>(()=>StorageLocation.Create(StorageLocationId.From(G()),b,BusinessCode.Create("SH"),"Shelf",StorageLocationKind.Shelf,s));}
    [Fact] public void Branch_assignment_is_explicit_and_revocation_terminal(){var account=AccountReference.From(G());var assignment=AccountBranchAssignment.Create(AccountBranchAssignmentId.From(G()),account,Branch());assignment.Revoke();Assert.Equal(AssignmentStatus.Revoked,assignment.Status);Assert.Throws<InvalidOperationException>(()=>assignment.Revoke());}
    [Fact] public void Warehouse_assignment_is_a_separate_exact_grant(){var account=AccountReference.From(G());var b=Branch();var w=Warehouse(b);var branchGrant=AccountBranchAssignment.Create(AccountBranchAssignmentId.From(G()),account,b);Assert.True(branchGrant.IsActive);var warehouseGrant=AccountWarehouseAssignment.Create(AccountWarehouseAssignmentId.From(G()),account,w,b);Assert.Equal(w.Id,warehouseGrant.WarehouseId);}
    [Fact] public void Warehouse_assignment_requires_active_matching_branch(){var account=AccountReference.From(G());var b=Branch();var w=Warehouse(b);Assert.Throws<InvalidOperationException>(()=>AccountWarehouseAssignment.Create(AccountWarehouseAssignmentId.From(G()),account,w,Branch()));b.Deactivate(true);Assert.Throws<InvalidOperationException>(()=>AccountWarehouseAssignment.Create(AccountWarehouseAssignmentId.From(G()),account,w,b));}
    [Fact] public void Warehouse_assignment_remains_bound_to_warehouse_after_branch_change(){var account=AccountReference.From(G());var source=Branch();var dest=Branch();var w=Warehouse(source);var grant=AccountWarehouseAssignment.Create(AccountWarehouseAssignmentId.From(G()),account,w,source);w.Deactivate();w.ReassignBranch(dest);Assert.Equal(w.Id,grant.WarehouseId);Assert.Equal(dest.Id,w.BranchId);}
    [Fact] public void Organization_domain_project_is_isolated_and_in_solution(){var root=FindRoot();var path=Path.Combine(root,"src","Modules","Organization","Domain","MDGsm.Organization.Domain.csproj");Assert.Empty(XDocument.Load(path).Descendants("ProjectReference"));Assert.Contains("src\\Modules\\Organization\\Domain\\MDGsm.Organization.Domain.csproj",File.ReadAllText(Path.Combine(root,"MDGsm.sln")));Assert.Contains("src\\Modules\\Organization\\Domain\\MDGsm.Organization.Domain.csproj",File.ReadAllText(Path.Combine(root,"tests","MDGsm.Domain.Tests","MDGsm.Domain.Tests.csproj")));}
    private static string FindRoot(){var d=new DirectoryInfo(AppContext.BaseDirectory);while(d is not null&&!File.Exists(Path.Combine(d.FullName,"MDGsm.sln")))d=d.Parent;return d?.FullName??throw new DirectoryNotFoundException("Could not locate MDGsm.sln.");}
}
