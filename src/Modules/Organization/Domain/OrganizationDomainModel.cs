namespace MDGsm.Organization.Domain;

internal static class IdValidation
{
    public static Guid Require(Guid value, string name) =>
        value == Guid.Empty ? throw new ArgumentException("Identifier cannot be empty.", name) : value;
}

public readonly record struct BranchId { private BranchId(Guid v) => Value=v; public Guid Value {get;} public bool IsEmpty=>Value==Guid.Empty; public static BranchId From(Guid v)=>new(IdValidation.Require(v,nameof(v))); }
public readonly record struct WarehouseId { private WarehouseId(Guid v) => Value=v; public Guid Value {get;} public bool IsEmpty=>Value==Guid.Empty; public static WarehouseId From(Guid v)=>new(IdValidation.Require(v,nameof(v))); }
public readonly record struct StorageLocationId { private StorageLocationId(Guid v) => Value=v; public Guid Value {get;} public bool IsEmpty=>Value==Guid.Empty; public static StorageLocationId From(Guid v)=>new(IdValidation.Require(v,nameof(v))); }
public readonly record struct OrganizationUnitId { private OrganizationUnitId(Guid v) => Value=v; public Guid Value {get;} public bool IsEmpty=>Value==Guid.Empty; public static OrganizationUnitId From(Guid v)=>new(IdValidation.Require(v,nameof(v))); }
public readonly record struct EmployeeId { private EmployeeId(Guid v) => Value=v; public Guid Value {get;} public bool IsEmpty=>Value==Guid.Empty; public static EmployeeId From(Guid v)=>new(IdValidation.Require(v,nameof(v))); }
public readonly record struct EmploymentId { private EmploymentId(Guid v) => Value=v; public Guid Value {get;} public bool IsEmpty=>Value==Guid.Empty; public static EmploymentId From(Guid v)=>new(IdValidation.Require(v,nameof(v))); }
public readonly record struct AccountBranchAssignmentId { private AccountBranchAssignmentId(Guid v) => Value=v; public Guid Value {get;} public bool IsEmpty=>Value==Guid.Empty; public static AccountBranchAssignmentId From(Guid v)=>new(IdValidation.Require(v,nameof(v))); }
public readonly record struct AccountWarehouseAssignmentId { private AccountWarehouseAssignmentId(Guid v) => Value=v; public Guid Value {get;} public bool IsEmpty=>Value==Guid.Empty; public static AccountWarehouseAssignmentId From(Guid v)=>new(IdValidation.Require(v,nameof(v))); }

/// <summary>Opaque cross-module references. Organization does not own Account or Party records.</summary>
public readonly record struct AccountReference { private AccountReference(Guid v)=>Value=v; public Guid Value {get;} public bool IsEmpty=>Value==Guid.Empty; public static AccountReference From(Guid v)=>new(IdValidation.Require(v,nameof(v))); }
public readonly record struct PartyReference { private PartyReference(Guid v)=>Value=v; public Guid Value {get;} public bool IsEmpty=>Value==Guid.Empty; public static PartyReference From(Guid v)=>new(IdValidation.Require(v,nameof(v))); }

/// <summary>Code shape only; canonical normalization/equivalence is implemented in Stage 2 step 3.</summary>
public sealed record BusinessCode
{
    private BusinessCode(string value)=>Value=value;
    public string Value {get;}
    public static BusinessCode Create(string value)
    {
        ArgumentNullException.ThrowIfNull(value);
        if(string.IsNullOrWhiteSpace(value)) throw new ArgumentException("Business code is required.",nameof(value));
        return new BusinessCode(value);
    }
    public override string ToString()=>Value;
}

internal static class OrganizationText
{
    public static string RequireName(string? value,string name)
    {
        var result=value?.Trim();
        return string.IsNullOrEmpty(result)?throw new ArgumentException("A non-empty name is required.",name):result;
    }
}

public sealed class OrganizationUnit
{
    private OrganizationUnit(OrganizationUnitId id,string name,OrganizationUnitId? parent)
    {
        if(id==default)throw new ArgumentException("Valid OrganizationUnitId required.",nameof(id)); Id=id; Name=OrganizationText.RequireName(name,nameof(name));
        if(parent is { } p && (p==default || p==id)) throw new ArgumentException("Parent OrganizationUnitId must be valid and cannot be self.",nameof(parent));
        ParentId=parent;
    }
    public OrganizationUnitId Id {get;}
    public string Name {get;private set;}
    public OrganizationUnitId? ParentId {get;}
    public void Rename(string name)=>Name=OrganizationText.RequireName(name,nameof(name));
    public static OrganizationUnit Create(OrganizationUnitId id,string name,OrganizationUnitId? parent=null)=>new(id,name,parent);
}

/// <summary>Organization-owned employee master; Party identity remains in Persons.</summary>
public sealed class Employee
{
    private Employee(EmployeeId id,PartyReference party)
    {
        Id=id;
        if(party==default) throw new ArgumentException("A valid opaque Party reference is required.",nameof(party));
        PartyReference=party;
    }
    public EmployeeId Id {get;}
    public PartyReference PartyReference {get;}
    public static Employee Create(EmployeeId id,PartyReference party)=>new(id,party);
}

/// <summary>Employment is workforce data and never grants application access.</summary>
public sealed class Employment
{
    private Employment(EmploymentId id,EmployeeId employee,DateOnly start,DateOnly? end)
    {
        if(id==default)throw new ArgumentException("Valid EmploymentId required.",nameof(id)); if(employee==default)throw new ArgumentException("Valid EmployeeId required.",nameof(employee)); Id=id; EmployeeId=employee;
        if(end is { } e && e<start) throw new ArgumentException("Employment end date cannot precede its start date.",nameof(end));
        StartedOn=start; EndedOn=end;
    }
    public EmploymentId Id {get;}
    public EmployeeId EmployeeId {get;}
    public DateOnly StartedOn {get;}
    public DateOnly? EndedOn {get;}
    public bool IsActive=>EndedOn is null;
    public static Employment Create(EmploymentId id,EmployeeId employee,DateOnly start)=>new(id,employee,start,null);
    public Employment End(DateOnly end)
    {
        if(EndedOn is not null) throw new InvalidOperationException("Ended employment is terminal.");
        if(end<StartedOn) throw new ArgumentOutOfRangeException(nameof(end));
        return new Employment(Id,EmployeeId,StartedOn,end);
    }
}

public enum OrganizationResourceStatus { Active=1, Inactive=2, Archived=3 }
public sealed record BranchArchivePreconditions(bool AllChildWarehousesArchived,bool HasActiveBranchAssignments,bool HasUnresolvedDependentOperations);

public sealed class Branch
{
    private Branch(BranchId id,BusinessCode code,string name)
    {
        if(id==default)throw new ArgumentException("Valid BranchId required.",nameof(id)); Id=id; Code=code??throw new ArgumentNullException(nameof(code)); Name=OrganizationText.RequireName(name,nameof(name)); Status=OrganizationResourceStatus.Active;
    }
    public BranchId Id {get;}
    public BusinessCode Code {get;}
    public string Name {get;private set;}
    public OrganizationResourceStatus Status {get;private set;}
    public bool IsActive=>Status==OrganizationResourceStatus.Active;
    public void Rename(string name)=>Name=OrganizationText.RequireName(name,nameof(name));
    public static Branch Create(BranchId id,BusinessCode code,string name)=>new(id,code,name);
    public void Deactivate(bool childrenInactiveOrArchived)
    {
        EnsureNotArchived();
        if(Status!=OrganizationResourceStatus.Active) throw new InvalidOperationException("Only an active Branch can be deactivated.");
        if(!childrenInactiveOrArchived) throw new InvalidOperationException("All child Warehouses must be inactive or archived first.");
        Status=OrganizationResourceStatus.Inactive;
    }
    public void Reactivate()
    {
        EnsureNotArchived();
        if(Status!=OrganizationResourceStatus.Inactive) throw new InvalidOperationException("Only an inactive Branch can be reactivated.");
        Status=OrganizationResourceStatus.Active;
    }
    public void Archive(BranchArchivePreconditions p)
    {
        ArgumentNullException.ThrowIfNull(p); EnsureNotArchived();
        if(Status!=OrganizationResourceStatus.Inactive) throw new InvalidOperationException("A Branch must be inactive before archive.");
        if(!p.AllChildWarehousesArchived||p.HasActiveBranchAssignments||p.HasUnresolvedDependentOperations)
            throw new InvalidOperationException("Branch archive prerequisites are not satisfied.");
        Status=OrganizationResourceStatus.Archived;
    }
    private void EnsureNotArchived(){if(Status==OrganizationResourceStatus.Archived)throw new InvalidOperationException("Archived Branch is terminal.");}
}

public sealed record WarehouseArchivePreconditions(bool HasActiveWarehouseAssignments,bool HasActiveStorageLocations,bool HasUnresolvedDependentOperations);

/// <summary>Warehouse assignment identity remains WarehouseId across Branch reassignment.</summary>
public sealed class Warehouse
{
    private Warehouse(WarehouseId id,BusinessCode code,string name,BranchId branch)
    {
        if(id==default)throw new ArgumentException("Valid WarehouseId required.",nameof(id)); if(branch==default)throw new ArgumentException("Valid BranchId required.",nameof(branch)); Id=id; Code=code??throw new ArgumentNullException(nameof(code)); Name=OrganizationText.RequireName(name,nameof(name)); BranchId=branch; Status=OrganizationResourceStatus.Active;
    }
    public WarehouseId Id {get;}
    public BusinessCode Code {get;}
    public string Name {get;private set;}
    public BranchId BranchId {get;private set;}
    public void Rename(string name)=>Name=OrganizationText.RequireName(name,nameof(name));
    public OrganizationResourceStatus Status {get;private set;}
    public bool IsActive=>Status==OrganizationResourceStatus.Active;
    public static Warehouse Create(WarehouseId id,BusinessCode code,string name,Branch branch)
    {
        ArgumentNullException.ThrowIfNull(branch);
        if(!branch.IsActive) throw new InvalidOperationException("Warehouse must be created under an active Branch.");
        return new Warehouse(id,code,name,branch.Id);
    }
    public void Deactivate()
    {
        EnsureNotArchived();
        if(Status!=OrganizationResourceStatus.Active) throw new InvalidOperationException("Only an active Warehouse can be deactivated.");
        Status=OrganizationResourceStatus.Inactive;
    }
    public void Reactivate(bool branchActive)
    {
        EnsureNotArchived();
        if(Status!=OrganizationResourceStatus.Inactive) throw new InvalidOperationException("Only an inactive Warehouse can be reactivated.");
        if(!branchActive) throw new InvalidOperationException("Current Branch must be active first.");
        Status=OrganizationResourceStatus.Active;
    }
    public void ReassignBranch(Branch destination)
    {
        ArgumentNullException.ThrowIfNull(destination); EnsureNotArchived();
        if(Status!=OrganizationResourceStatus.Inactive) throw new InvalidOperationException("Reassignment is allowed only while inactive.");
        if(!destination.IsActive) throw new InvalidOperationException("Destination Branch must be active.");
        if(destination.Id==BranchId) throw new InvalidOperationException("Warehouse already belongs to this Branch.");
        BranchId=destination.Id;
    }
    public void Archive(WarehouseArchivePreconditions p)
    {
        ArgumentNullException.ThrowIfNull(p); EnsureNotArchived();
        if(Status!=OrganizationResourceStatus.Inactive) throw new InvalidOperationException("Warehouse must be inactive before archive.");
        if(p.HasActiveWarehouseAssignments||p.HasActiveStorageLocations||p.HasUnresolvedDependentOperations)
            throw new InvalidOperationException("Warehouse archive prerequisites are not satisfied.");
        Status=OrganizationResourceStatus.Archived;
    }
    private void EnsureNotArchived(){if(Status==OrganizationResourceStatus.Archived)throw new InvalidOperationException("Archived Warehouse is terminal.");}
}

public enum StorageLocationKind { Section=1, Shelf=2, Bin=3 }

/// <summary>Organization-owned physical location hierarchy; no stock or movement facts.</summary>
public sealed class StorageLocation
{
    private StorageLocation(StorageLocationId id,WarehouseId warehouse,BusinessCode code,string name,StorageLocationKind kind,StorageLocationId? parent)
    {
        if(id==default)throw new ArgumentException("Valid StorageLocationId required.",nameof(id)); if(warehouse==default)throw new ArgumentException("Valid WarehouseId required.",nameof(warehouse)); Id=id; WarehouseId=warehouse; Code=code??throw new ArgumentNullException(nameof(code)); Name=OrganizationText.RequireName(name,nameof(name));
        if(!Enum.IsDefined(kind)) throw new ArgumentOutOfRangeException(nameof(kind));
        Kind=kind; ParentId=parent;
    }
    public StorageLocationId Id {get;}
    public WarehouseId WarehouseId {get;}
    public BusinessCode Code {get;}
    public string Name {get;private set;}
    public void Rename(string name)=>Name=OrganizationText.RequireName(name,nameof(name));
    public StorageLocationKind Kind {get;}
    public StorageLocationId? ParentId {get;}
    public static StorageLocation Create(StorageLocationId id,Warehouse warehouse,BusinessCode code,string name,StorageLocationKind kind,StorageLocation? parent=null)
    {
        ArgumentNullException.ThrowIfNull(warehouse);
        if(!warehouse.IsActive) throw new InvalidOperationException("Location creation requires an active Warehouse.");
        if(kind==StorageLocationKind.Section && parent is not null) throw new ArgumentException("Section is a root location.",nameof(parent));
        if(kind==StorageLocationKind.Shelf && parent?.Kind!=StorageLocationKind.Section) throw new ArgumentException("Shelf must have a Section parent.",nameof(parent));
        if(kind==StorageLocationKind.Bin && parent?.Kind!=StorageLocationKind.Shelf) throw new ArgumentException("Bin must have a Shelf parent.",nameof(parent));
        if(parent is not null && parent.WarehouseId!=warehouse.Id) throw new ArgumentException("Parent and child must belong to the same Warehouse.",nameof(parent));
        return new StorageLocation(id,warehouse.Id,code,name,kind,parent?.Id);
    }
}

public enum AssignmentStatus { Active=1, Revoked=2 }

public sealed class AccountBranchAssignment
{
    private AccountBranchAssignment(AccountBranchAssignmentId id,AccountReference account,BranchId branch)
    {
        if(id==default)throw new ArgumentException("Valid AccountBranchAssignmentId required.",nameof(id)); Id=id; if(account==default)throw new ArgumentException("Valid opaque Account reference required.",nameof(account));
        Account=account; BranchId=branch; Status=AssignmentStatus.Active;
    }
    public AccountBranchAssignmentId Id {get;}
    public AccountReference Account {get;}
    public BranchId BranchId {get;}
    public AssignmentStatus Status {get;private set;}
    public bool IsActive=>Status==AssignmentStatus.Active;
    public static AccountBranchAssignment Create(AccountBranchAssignmentId id,AccountReference account,Branch branch)
    {
        ArgumentNullException.ThrowIfNull(branch);
        if(!branch.IsActive)throw new InvalidOperationException("Assignment requires an active Branch.");
        return new AccountBranchAssignment(id,account,branch.Id);
    }
    public void Revoke(){if(!IsActive)throw new InvalidOperationException("Revoked assignment is terminal; regrant requires a new ID.");Status=AssignmentStatus.Revoked;}
}

public sealed class AccountWarehouseAssignment
{
    private AccountWarehouseAssignment(AccountWarehouseAssignmentId id,AccountReference account,WarehouseId warehouse)
    {
        if(id==default)throw new ArgumentException("Valid AccountWarehouseAssignmentId required.",nameof(id)); Id=id; if(account==default)throw new ArgumentException("Valid opaque Account reference required.",nameof(account));
        Account=account; WarehouseId=warehouse; Status=AssignmentStatus.Active;
    }
    public AccountWarehouseAssignmentId Id {get;}
    public AccountReference Account {get;}
    public WarehouseId WarehouseId {get;}
    public AssignmentStatus Status {get;private set;}
    public bool IsActive=>Status==AssignmentStatus.Active;
    public static AccountWarehouseAssignment Create(AccountWarehouseAssignmentId id,AccountReference account,Warehouse warehouse,Branch currentBranch)
    {
        ArgumentNullException.ThrowIfNull(warehouse); ArgumentNullException.ThrowIfNull(currentBranch);
        if(!warehouse.IsActive)throw new InvalidOperationException("Assignment requires an active Warehouse.");
        if(!currentBranch.IsActive||currentBranch.Id!=warehouse.BranchId)throw new InvalidOperationException("Warehouse/current Branch must be active and consistent.");
        return new AccountWarehouseAssignment(id,account,warehouse.Id);
    }
    public void Revoke(){if(!IsActive)throw new InvalidOperationException("Revoked assignment is terminal; regrant requires a new ID.");Status=AssignmentStatus.Revoked;}
}
