using System.Data.Common;
using MDGsm.Organization.Domain;

namespace MDGsm.Organization.Application;

public enum OrganizationScopeKind { Site=1, Warehouse=2 }
public enum OrganizationScopeResolutionStatus { Resolved=1, Denied=2, Unavailable=3 }

public sealed record OrganizationScopeResolution
{
    private OrganizationScopeResolution(OrganizationScopeKind kind, OrganizationScopeResolutionStatus status,
        Guid? resourceId, Guid? assignmentId, Guid? branchId, long? resourceVersion,
        long? parentResourceVersion, long? assignmentVersion, string reasonCode)
    {
        if(!Enum.IsDefined(kind)) throw new ArgumentOutOfRangeException(nameof(kind));
        if(!Enum.IsDefined(status)) throw new ArgumentOutOfRangeException(nameof(status));
        if(string.IsNullOrWhiteSpace(reasonCode)) throw new ArgumentException("Reason required.",nameof(reasonCode));
        if(status==OrganizationScopeResolutionStatus.Resolved)
        {
            if(!resourceId.HasValue||resourceId.Value==Guid.Empty||!assignmentId.HasValue||assignmentId.Value==Guid.Empty
                ||!branchId.HasValue||branchId.Value==Guid.Empty||!resourceVersion.HasValue||resourceVersion.Value<=0
                ||!assignmentVersion.HasValue||assignmentVersion.Value<=0)
                throw new ArgumentException("Resolved scope requires identifiers and positive versions.");
            if(kind==OrganizationScopeKind.Site&&parentResourceVersion.HasValue) throw new ArgumentException("Site has no parent version.");
            if(kind==OrganizationScopeKind.Warehouse&&(!parentResourceVersion.HasValue||parentResourceVersion.Value<=0))
                throw new ArgumentException("Warehouse requires current Branch version.");
        }
        else if(resourceId.HasValue||assignmentId.HasValue||branchId.HasValue||resourceVersion.HasValue
            ||parentResourceVersion.HasValue||assignmentVersion.HasValue)
            throw new ArgumentException("Denied/Unavailable may not disclose identifiers or versions.");
        ScopeKind=kind;Status=status;ResourceId=resourceId;AssignmentId=assignmentId;BranchId=branchId;
        ResourceVersion=resourceVersion;ParentResourceVersion=parentResourceVersion;AssignmentVersion=assignmentVersion;ReasonCode=reasonCode;
    }
    public OrganizationScopeKind ScopeKind{get;}
    public OrganizationScopeResolutionStatus Status{get;}
    public Guid? ResourceId{get;}
    public Guid? AssignmentId{get;}
    public Guid? BranchId{get;}
    public long? ResourceVersion{get;}
    public long? ParentResourceVersion{get;}
    public long? AssignmentVersion{get;}
    public string ReasonCode{get;}
    public bool IsResolved=>Status==OrganizationScopeResolutionStatus.Resolved;
    public static OrganizationScopeResolution ResolvedSite(Guid branch,Guid assignment,long branchVersion,long assignmentVersion)=>
        new(OrganizationScopeKind.Site,OrganizationScopeResolutionStatus.Resolved,branch,assignment,branch,branchVersion,null,assignmentVersion,"branch_assignment_resolved");
    public static OrganizationScopeResolution ResolvedWarehouse(Guid warehouse,Guid branch,Guid assignment,long warehouseVersion,long branchVersion,long assignmentVersion)=>
        new(OrganizationScopeKind.Warehouse,OrganizationScopeResolutionStatus.Resolved,warehouse,assignment,branch,warehouseVersion,branchVersion,assignmentVersion,"warehouse_assignment_resolved");
    public static OrganizationScopeResolution Denied(OrganizationScopeKind kind,string reason)=>
        new(kind,OrganizationScopeResolutionStatus.Denied,null,null,null,null,null,null,reason);
    public static OrganizationScopeResolution Unavailable(OrganizationScopeKind kind,string reason)=>
        new(kind,OrganizationScopeResolutionStatus.Unavailable,null,null,null,null,null,null,reason);
}

/// <summary>Source-owned scope facts only. AccountReference must come from the validated IdentityAccess principal; this is not a Permission decision.</summary>
public interface IOrganizationScopeResolver
{
    ValueTask<OrganizationScopeResolution> ResolveBranchAsync(AccountReference account,BranchId branch,DbConnection connection,DbTransaction transaction,CancellationToken cancellationToken);
    ValueTask<OrganizationScopeResolution> ResolveWarehouseAsync(AccountReference account,WarehouseId warehouse,DbConnection connection,DbTransaction transaction,CancellationToken cancellationToken);
}
