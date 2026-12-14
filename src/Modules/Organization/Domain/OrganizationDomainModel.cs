using System.Buffers;
using System.Globalization;
using System.Text;

namespace MDGsm.Organization.Domain;

public enum OrganizationResourceKind
{
    Organization = 1,
    OrganizationUnit = 2,
    Employee = 3,
    Employment = 4,
    Branch = 5,
    Warehouse = 6,
    StorageLocation = 7,
    AccountBranchAssignment = 8,
    AccountWarehouseAssignment = 9
}

public sealed record OrganizationResourceReference
{
    public OrganizationResourceReference(OrganizationResourceKind kind, Guid id)
    {
        if (!Enum.IsDefined(kind)) throw new ArgumentOutOfRangeException(nameof(kind));
        if (id == Guid.Empty) throw new ArgumentException("Resource identifier cannot be empty.", nameof(id));
        Kind = kind;
        Id = id;
    }
    public OrganizationResourceKind Kind { get; }
    public Guid Id { get; }
}

internal static class IdValidation
{
    public static Guid Require(Guid value, string name) =>
        value == Guid.Empty ? throw new ArgumentException("Identifier cannot be empty.", name) : value;
}

public readonly record struct OrganizationId { private OrganizationId(Guid v)=>Value=v; public Guid Value {get;} public bool IsEmpty=>Value==Guid.Empty; public static OrganizationId From(Guid v)=>new(IdValidation.Require(v,nameof(v))); }
public readonly record struct BranchId { private BranchId(Guid v) => Value=v; public Guid Value {get;} public bool IsEmpty=>Value==Guid.Empty; public static BranchId From(Guid v)=>new(IdValidation.Require(v,nameof(v))); }
public readonly record struct WarehouseId { private WarehouseId(Guid v) => Value=v; public Guid Value {get;} public bool IsEmpty=>Value==Guid.Empty; public static WarehouseId From(Guid v)=>new(IdValidation.Require(v,nameof(v))); }
public readonly record struct StorageLocationId { private StorageLocationId(Guid v) => Value=v; public Guid Value {get;} public bool IsEmpty=>Value==Guid.Empty; public static StorageLocationId From(Guid v)=>new(IdValidation.Require(v,nameof(v))); }
public readonly record struct OrganizationUnitId { private OrganizationUnitId(Guid v) => Value=v; public Guid Value {get;} public bool IsEmpty=>Value==Guid.Empty; public static OrganizationUnitId From(Guid v)=>new(IdValidation.Require(v,nameof(v))); }
public readonly record struct EmployeeId { private EmployeeId(Guid v) => Value=v; public Guid Value {get;} public bool IsEmpty=>Value==Guid.Empty; public static EmployeeId From(Guid v)=>new(IdValidation.Require(v,nameof(v))); }
public readonly record struct PublicEmployeeId { private PublicEmployeeId(Guid v)=>Value=v; public Guid Value {get;} public bool IsEmpty=>Value==Guid.Empty; public static PublicEmployeeId From(Guid v)=>new(IdValidation.Require(v,nameof(v))); }
public readonly record struct EmploymentId { private EmploymentId(Guid v) => Value=v; public Guid Value {get;} public bool IsEmpty=>Value==Guid.Empty; public static EmploymentId From(Guid v)=>new(IdValidation.Require(v,nameof(v))); }
public readonly record struct AccountBranchAssignmentId { private AccountBranchAssignmentId(Guid v) => Value=v; public Guid Value {get;} public bool IsEmpty=>Value==Guid.Empty; public static AccountBranchAssignmentId From(Guid v)=>new(IdValidation.Require(v,nameof(v))); }
public readonly record struct AccountWarehouseAssignmentId { private AccountWarehouseAssignmentId(Guid v) => Value=v; public Guid Value {get;} public bool IsEmpty=>Value==Guid.Empty; public static AccountWarehouseAssignmentId From(Guid v)=>new(IdValidation.Require(v,nameof(v))); }

/// <summary>Opaque cross-module references. Organization does not own Account or Party records.</summary>
public readonly record struct AccountReference { private AccountReference(Guid v)=>Value=v; public Guid Value {get;} public bool IsEmpty=>Value==Guid.Empty; public static AccountReference From(Guid v)=>new(IdValidation.Require(v,nameof(v))); }
public readonly record struct PartyReference { private PartyReference(Guid v)=>Value=v; public Guid Value {get;} public bool IsEmpty=>Value==Guid.Empty; public static PartyReference From(Guid v)=>new(IdValidation.Require(v,nameof(v))); }

/// <summary>
/// Canonical business code. Rules: Unicode NFC, trim outer Unicode whitespace,
/// reject all Control/Format runes and all remaining whitespace, preserve case,
/// punctuation and non-ASCII characters. Equality is exact ordinal equality.
/// </summary>
public sealed record BusinessCode
{
    private BusinessCode(string value)=>Value=value;
    public string Value {get;}

    public static BusinessCode Create(string value)
    {
        ArgumentNullException.ThrowIfNull(value);
        ValidateUnicode(value, rejectWhitespace:false);
        var normalized=value.Normalize(NormalizationForm.FormC).Trim();
        if(normalized.Length==0) throw new ArgumentException("Business code is required.",nameof(value));
        ValidateUnicode(normalized, rejectWhitespace:true);
        return new BusinessCode(normalized);
    }

    private static void ValidateUnicode(string value,bool rejectWhitespace)
    {
        var remaining=value.AsSpan();
        while(!remaining.IsEmpty)
        {
            var status=Rune.DecodeFromUtf16(remaining,out var rune,out var consumed);
            if(status!=OperationStatus.Done)
                throw new ArgumentException("Business code must contain valid Unicode scalar values.",nameof(value));
            var category=Rune.GetUnicodeCategory(rune);
            if(category is UnicodeCategory.Control or UnicodeCategory.Format)
                throw new ArgumentException("Control and format characters are not allowed in business codes.",nameof(value));
            if(rejectWhitespace && Rune.IsWhiteSpace(rune))
                throw new ArgumentException("Whitespace is allowed only at the outer edges of a business code.",nameof(value));
            remaining=remaining[consumed..];
        }
    }

    public override string ToString()=>Value;
}

/// <summary>
/// Compares normalized business codes using PostgreSQL UTF-8 C-collation byte order.
/// Equal values have identical UTF-8 bytes; no culture-sensitive comparison is used.
/// </summary>
public sealed class BusinessCodeUtf8Comparer : IComparer<BusinessCode>, IEqualityComparer<BusinessCode>
{
    public static BusinessCodeUtf8Comparer Instance {get;}=new();
    private BusinessCodeUtf8Comparer(){}

    public int Compare(BusinessCode? x,BusinessCode? y)
    {
        if(ReferenceEquals(x,y)) return 0;
        if(x is null) return -1;
        if(y is null) return 1;
        var left=Encoding.UTF8.GetBytes(x.Value);
        var right=Encoding.UTF8.GetBytes(y.Value);
        return left.AsSpan().SequenceCompareTo(right);
    }

    public bool Equals(BusinessCode? x,BusinessCode? y)=>
        ReferenceEquals(x,y) || (x is not null && y is not null && StringComparer.Ordinal.Equals(x.Value,y.Value));

    public int GetHashCode(BusinessCode obj)
    {
        ArgumentNullException.ThrowIfNull(obj);
        return StringComparer.Ordinal.GetHashCode(obj.Value);
    }
}

internal static class OrganizationText
{
    public static string RequireName(string? value,string name)
    {
        var result=value?.Trim();
        return string.IsNullOrEmpty(result)?throw new ArgumentException("A non-empty name is required.",name):result;
    }
}

public sealed record OrganizationStatus
{
    private OrganizationStatus(string code)=>Code=code;
    public string Code {get;}
    // Workpaper 06 does not define the allowed Organization status values.
    public static OrganizationStatus Create(string code)=>new(OrganizationText.RequireName(code,nameof(code)));
}

/// <summary>Single Organization root for this installation; it is not a tenant collection.</summary>
public sealed class Organization
{
    private Organization(OrganizationId id,OrganizationStatus status)
    {
        if(id==default)throw new ArgumentException("Valid OrganizationId required.",nameof(id));
        Id=id; Status=status??throw new ArgumentNullException(nameof(status));
    }
    public OrganizationId Id {get;}
    public OrganizationStatus Status {get;private set;}
    public void ChangeStatus(OrganizationStatus status)=>Status=status??throw new ArgumentNullException(nameof(status));
    public static Organization Create(OrganizationId id,OrganizationStatus status)=>new(id,status);
}

public sealed record OrganizationUnitStatus
{
    private OrganizationUnitStatus(string code)=>Code=code;
    public string Code {get;}
    public static OrganizationUnitStatus Create(string code)=>new(OrganizationText.RequireName(code,nameof(code)));
}

public sealed class OrganizationUnit
{
    private OrganizationUnit(OrganizationUnitId id,BusinessCode unitCode,string unitName,OrganizationUnitStatus status)
    {
        if(id==default)throw new ArgumentException("Valid OrganizationUnitId required.",nameof(id));
        Id=id; UnitCode=unitCode??throw new ArgumentNullException(nameof(unitCode));
        UnitName=OrganizationText.RequireName(unitName,nameof(unitName)); Status=status??throw new ArgumentNullException(nameof(status));
    }
    public OrganizationUnitId Id {get;}
    public OrganizationUnitId? ParentOrganizationUnitId {get;private set;}
    public BusinessCode UnitCode {get;}
    public string UnitName {get;private set;}
    public OrganizationUnitStatus Status {get;private set;}
    public void Rename(string name)=>UnitName=OrganizationText.RequireName(name,nameof(name));
    public void ChangeStatus(OrganizationUnitStatus status)=>Status=status??throw new ArgumentNullException(nameof(status));
    public void SetParent(OrganizationUnitId? parentId,IReadOnlyCollection<OrganizationUnitId> parentChain)
    {
        ArgumentNullException.ThrowIfNull(parentChain);
        if(parentId is { } p && (p==default || p==Id))throw new ArgumentException("Parent OrganizationUnitId must be valid and cannot be self.",nameof(parentId));
        if(parentId is { } requested && !parentChain.Contains(requested))throw new ArgumentException("The supplied parent must appear in its validated ancestor chain.",nameof(parentChain));
        if(parentChain.Contains(Id))throw new InvalidOperationException("OrganizationUnit hierarchy cycle detected.");
        ParentOrganizationUnitId=parentId;
    }
    public static OrganizationUnit Create(OrganizationUnitId id,BusinessCode unitCode,string unitName,OrganizationUnitStatus status)=>new(id,unitCode,unitName,status);
}

/// <summary>Organization-owned employee master; Party identity remains in Persons.</summary>
public sealed record EmployeeNumber
{
    private EmployeeNumber(string value)=>Value=value;
    public string Value {get;}
    public static EmployeeNumber Create(string value)=>new(OrganizationText.RequireName(value,nameof(value)));
}

public sealed record EmployeeStatus
{
    private EmployeeStatus(string code)=>Code=code;
    public string Code {get;}
    // Workpaper 06 does not define enum members; allowed status codes remain owner-controlled.
    public static EmployeeStatus Create(string code)=>new(OrganizationText.RequireName(code,nameof(code)));
}

public sealed class EmployeeProfile
{
    private EmployeeProfile(EmployeeNumber number,EmployeeStatus status,DateOnly hireDate,DateOnly? endDate,DateTimeOffset createdAtUtc)
    {
        EmployeeNumber=number??throw new ArgumentNullException(nameof(number));
        Status=status??throw new ArgumentNullException(nameof(status));
        if(endDate is { } end && end<hireDate)throw new ArgumentException("Employee end date cannot precede hire date.",nameof(endDate));
        if(createdAtUtc.Offset!=TimeSpan.Zero)throw new ArgumentException("CreatedAt must be UTC.",nameof(createdAtUtc));
        HireDate=hireDate; EndDate=endDate; CreatedAtUtc=createdAtUtc;
    }
    public EmployeeNumber EmployeeNumber {get;}
    public EmployeeStatus Status {get;}
    public DateOnly HireDate {get;}
    public DateOnly? EndDate {get;}
    public DateTimeOffset CreatedAtUtc {get;}
    public EmployeeProfile ChangeStatus(EmployeeStatus status)=>new(EmployeeNumber,status,HireDate,EndDate,CreatedAtUtc);
    public EmployeeProfile End(DateOnly endDate)
    {
        if(EndDate is not null)throw new InvalidOperationException("Employee profile end date is terminal.");
        if(endDate<HireDate)throw new ArgumentOutOfRangeException(nameof(endDate));
        return new EmployeeProfile(EmployeeNumber,Status,HireDate,endDate,CreatedAtUtc);
    }
    public static EmployeeProfile Create(EmployeeNumber number,EmployeeStatus status,DateOnly hireDate,DateTimeOffset createdAtUtc)=>new(number,status,hireDate,null,createdAtUtc);
}

/// <summary>Organization-owned employee master; Party identity remains in Persons and is optional.</summary>
public sealed class Employee
{
    private Employee(EmployeeId id,PublicEmployeeId publicId,PartyReference? party,EmployeeProfile profile)
    {
        if(id==default)throw new ArgumentException("Valid EmployeeId required.",nameof(id));
        if(publicId==default)throw new ArgumentException("Valid PublicEmployeeId required.",nameof(publicId));
        if(party is { } p && p==default)throw new ArgumentException("Party reference must be valid when supplied.",nameof(party));
        Id=id; PublicId=publicId; PartyReference=party; Profile=profile??throw new ArgumentNullException(nameof(profile));
    }
    public EmployeeId Id {get;}
    public PublicEmployeeId PublicId {get;}
    public PartyReference? PartyReference {get;}
    public EmployeeProfile Profile {get;private set;}
    public void UpdateProfile(EmployeeProfile profile)=>Profile=profile??throw new ArgumentNullException(nameof(profile));
    public static Employee Create(EmployeeId id,PublicEmployeeId publicId,PartyReference? party,EmployeeProfile profile)=>new(id,publicId,party,profile);
}

/// <summary>Employment is workforce data and never grants application access.</summary>
public sealed record EmploymentType
{
    private EmploymentType(string code)=>Code=code;
    public string Code {get;}
    public static EmploymentType Create(string code)=>new(OrganizationText.RequireName(code,nameof(code)));
}
public sealed record EmploymentStatus
{
    private EmploymentStatus(string code)=>Code=code;
    public string Code {get;}
    public static EmploymentStatus Create(string code)=>new(OrganizationText.RequireName(code,nameof(code)));
}
public readonly record struct PositionReference
{
    private PositionReference(Guid value)=>Value=value;
    public Guid Value {get;}
    public static PositionReference From(Guid value)=>new(IdValidation.Require(value,nameof(value)));
}

/// <summary>Employment history is 1:N per Employee; Department/Position are references, not owned entities.</summary>
public sealed class Employment
{
    private Employment(EmploymentId id,EmployeeId employee,EmploymentType type,DateOnly start,DateOnly? end,OrganizationUnitId? department,PositionReference? position,EmploymentStatus status)
    {
        if(id==default)throw new ArgumentException("Valid EmploymentId required.",nameof(id));
        if(employee==default)throw new ArgumentException("Valid EmployeeId required.",nameof(employee));
        if(department is { } dept && dept==default)throw new ArgumentException("Department reference must be valid when supplied.",nameof(department));
        if(position is { } pos && pos==default)throw new ArgumentException("Position reference must be valid when supplied.",nameof(position));
        if(end is { } e && e<start)throw new ArgumentException("Employment end date cannot precede start date.",nameof(end));
        Id=id; EmployeeId=employee; Type=type??throw new ArgumentNullException(nameof(type)); StartDate=start; EndDate=end;
        DepartmentId=department; PositionId=position; Status=status??throw new ArgumentNullException(nameof(status));
    }
    public EmploymentId Id {get;}
    public EmployeeId EmployeeId {get;}
    public EmploymentType Type {get;}
    public DateOnly StartDate {get;}
    public DateOnly? EndDate {get;}
    public OrganizationUnitId? DepartmentId {get;}
    public PositionReference? PositionId {get;}
    public EmploymentStatus Status {get;}
    public bool IsActive=>EndDate is null;
    public Employment ChangeStatus(EmploymentStatus status)=>new(Id,EmployeeId,Type,StartDate,EndDate,DepartmentId,PositionId,status);
    public Employment End(DateOnly endDate)
    {
        if(EndDate is not null)throw new InvalidOperationException("Ended Employment is terminal.");
        if(endDate<StartDate)throw new ArgumentOutOfRangeException(nameof(endDate));
        return new Employment(Id,EmployeeId,Type,StartDate,endDate,DepartmentId,PositionId,Status);
    }
    public static Employment Create(EmploymentId id,EmployeeId employee,EmploymentType type,DateOnly start,OrganizationUnitId? department,PositionReference? position,EmploymentStatus status)=>new(id,employee,type,start,null,department,position,status);
}

public enum OrganizationResourceStatus { Active=1, Inactive=2, Archived=3 }
[Flags]
public enum OrganizationLegalHoldSurface
{
    None = 0,
    PrimaryRecord = 1,
    HistoricalVersions = 2,
    LocalOutbox = 4,
    Replicas = 8,
    Exports = 16,
    BackupMedia = 32,
    ExternalImmutableEvidence = 64,
    AllRequired = PrimaryRecord | HistoricalVersions | LocalOutbox | Replicas | Exports | BackupMedia | ExternalImmutableEvidence
}

public enum OrganizationLegalHoldState
{
    Clear = 1,
    Active = 2,
    Pending = 3,
    Unknown = 4,
    Unavailable = 5
}

/// <summary>
/// A Legal Hold answer is safe for archive/disposal only when the resolver proves
/// a clear state across every required evidence surface under a versioned policy.
/// Missing, partial, stale or unavailable scope is fail-closed.
/// </summary>
public sealed record OrganizationLegalHoldEvaluation
{
    private OrganizationLegalHoldEvaluation(
        OrganizationResourceReference resource,
        OrganizationLegalHoldState state,
        OrganizationLegalHoldSurface verifiedSurfaces,
        DateTimeOffset evaluatedAtUtc,
        string? policyVersion)
    {
        Resource=resource??throw new ArgumentNullException(nameof(resource));
        if(!Enum.IsDefined(state)) throw new ArgumentOutOfRangeException(nameof(state));
        if(evaluatedAtUtc.Offset!=TimeSpan.Zero) throw new ArgumentException("Legal Hold evaluation time must be UTC.",nameof(evaluatedAtUtc));
        if((verifiedSurfaces & ~OrganizationLegalHoldSurface.AllRequired)!=0)
            throw new ArgumentOutOfRangeException(nameof(verifiedSurfaces));
        if(policyVersion is not null && string.IsNullOrWhiteSpace(policyVersion))
            throw new ArgumentException("Policy version must be null or non-empty.",nameof(policyVersion));
        State=state;
        VerifiedSurfaces=verifiedSurfaces;
        EvaluatedAtUtc=evaluatedAtUtc;
        PolicyVersion=policyVersion;
    }

    /// <summary>The exact resource whose Legal Hold state and evidence surfaces were evaluated.</summary>
    public OrganizationResourceReference Resource {get;}
    public OrganizationLegalHoldState State {get;}
    public OrganizationLegalHoldSurface VerifiedSurfaces {get;}
    public DateTimeOffset EvaluatedAtUtc {get;}
    public string? PolicyVersion {get;}
    public bool HasCompleteScope=>(VerifiedSurfaces & OrganizationLegalHoldSurface.AllRequired)==OrganizationLegalHoldSurface.AllRequired;
    public bool IsAuthoritativelyClear=>State==OrganizationLegalHoldState.Clear && HasCompleteScope && !string.IsNullOrWhiteSpace(PolicyVersion);
    public bool BlocksArchiveOrDisposal=>!IsAuthoritativelyClear;

    public static OrganizationLegalHoldEvaluation Create(
        OrganizationResourceReference resource,
        OrganizationLegalHoldState state,
        OrganizationLegalHoldSurface verifiedSurfaces,
        DateTimeOffset evaluatedAtUtc,
        string? policyVersion=null)=>
        new(resource,state,verifiedSurfaces,evaluatedAtUtc,policyVersion);
}
 
public sealed record BranchArchivePreconditions(bool AllChildWarehousesArchived,bool HasActiveBranchAssignments,bool HasUnresolvedDependentOperations,OrganizationLegalHoldEvaluation LegalHold);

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
        var archiveResource=new OrganizationResourceReference(OrganizationResourceKind.Branch,Id.Value);
        if(p.LegalHold is null || p.LegalHold.Resource!=archiveResource || p.LegalHold.BlocksArchiveOrDisposal)
            throw new InvalidOperationException("A resource-matched, authoritatively clear Legal Hold evaluation is required before Branch archive.");
        if(!p.AllChildWarehousesArchived||p.HasActiveBranchAssignments||p.HasUnresolvedDependentOperations)
            throw new InvalidOperationException("Branch archive prerequisites are not satisfied.");
        Status=OrganizationResourceStatus.Archived;
    }
    private void EnsureNotArchived(){if(Status==OrganizationResourceStatus.Archived)throw new InvalidOperationException("Archived Branch is terminal.");}
}

public sealed record WarehouseArchivePreconditions(bool HasActiveWarehouseAssignments,bool HasActiveStorageLocations,bool HasUnresolvedDependentOperations,OrganizationLegalHoldEvaluation LegalHold);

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
        var archiveResource=new OrganizationResourceReference(OrganizationResourceKind.Warehouse,Id.Value);
        if(p.LegalHold is null || p.LegalHold.Resource!=archiveResource || p.LegalHold.BlocksArchiveOrDisposal)
            throw new InvalidOperationException("A resource-matched, authoritatively clear Legal Hold evaluation is required before Warehouse archive.");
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
