using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Linq;
using MDGsm.Organization.Domain;

namespace MDGsm.Organization.Application;

public enum OrganizationHistoryApprovalMode
{
    NotRequired = 1,
    DistinctSecondApprover = 2,
    ProductOwnerDirect = 3
}

/// <summary>
/// Explicit allow-list of Organization-owned scalar facts suitable for lifecycle history.
/// Identity credentials, sessions, tokens, recovery data and Persons-owned attributes have no field code.
/// </summary>
public enum OrganizationHistoryField
{
    StatusCode = 1,
    BusinessCode = 2,
    Name = 3,
    ParentOrganizationUnitId = 4,
    EmployeeNumber = 5,
    EmployeeStatusCode = 6,
    EmploymentTypeCode = 7,
    EmploymentStatusCode = 8,
    HireDate = 9,
    EmploymentStartDate = 10,
    EmploymentEndDate = 11,
    BranchId = 12,
    WarehouseId = 13,
    StorageLocationId = 14,
    AccountReference = 15,
    AssignmentStatus = 16
}

public sealed record OrganizationHistoryChange
{
    private OrganizationHistoryChange(OrganizationHistoryField field,string? beforeValue,string? afterValue)
    {
        if(!Enum.IsDefined(field)) throw new ArgumentOutOfRangeException(nameof(field));
        if(beforeValue is null && afterValue is null)
            throw new ArgumentException("A history change must contain a before or after value.");
        if(beforeValue is not null && afterValue is not null && StringComparer.Ordinal.Equals(beforeValue,afterValue))
            throw new ArgumentException("A history change must represent a real value transition.");
        Field=field;
        BeforeValue=beforeValue;
        AfterValue=afterValue;
    }

    public OrganizationHistoryField Field {get;}
    public string? BeforeValue {get;}
    public string? AfterValue {get;}

    public static OrganizationHistoryChange Create(OrganizationHistoryField field,string? beforeValue,string? afterValue)=>
        new(field,beforeValue,afterValue);
}

/// <summary>
/// Immutable, append-only transition evidence. Values are limited to Organization-owned
/// scalar fields; callers must not place credentials, tokens, recovery secrets, or copied
/// Persons/IdentityAccess private data in values or reasons.
/// </summary>
public sealed class OrganizationHistoryRecord
{
    private OrganizationHistoryRecord(
        Guid eventId,
        AccountReference actor,
        AccountReference? subject,
        AccountReference? approver,
        OrganizationHistoryApprovalMode approvalMode,
        OrganizationResourceReference resource,
        string operationCode,
        string reason,
        DateTimeOffset occurredAtUtc,
        DateTimeOffset effectiveAtUtc,
        long aggregateVersion,
        string idempotencyKey,
        Guid correlationId,
        IReadOnlyCollection<OrganizationHistoryChange> changes)
    {
        if(eventId==Guid.Empty) throw new ArgumentException("EventId cannot be empty.",nameof(eventId));
        if(actor==default) throw new ArgumentException("Actor Account reference is required.",nameof(actor));
        if(subject is { } s && s==default) throw new ArgumentException("Subject reference must be valid when supplied.",nameof(subject));
        if(approver is { } a && a==default) throw new ArgumentException("Approver reference must be valid when supplied.",nameof(approver));
        if(!Enum.IsDefined(approvalMode)) throw new ArgumentOutOfRangeException(nameof(approvalMode));
        ArgumentNullException.ThrowIfNull(resource);
        if(string.IsNullOrWhiteSpace(operationCode) || !IsCanonicalCode(operationCode))
            throw new ArgumentException("Operation code must be lowercase dot-separated ASCII.",nameof(operationCode));
        if(string.IsNullOrWhiteSpace(reason)) throw new ArgumentException("A non-empty reason is required.",nameof(reason));
        if(occurredAtUtc.Offset!=TimeSpan.Zero) throw new ArgumentException("OccurredAt must be UTC.",nameof(occurredAtUtc));
        if(effectiveAtUtc.Offset!=TimeSpan.Zero) throw new ArgumentException("EffectiveAt must be UTC.",nameof(effectiveAtUtc));
        if(aggregateVersion<=0) throw new ArgumentOutOfRangeException(nameof(aggregateVersion));
        if(string.IsNullOrWhiteSpace(idempotencyKey)) throw new ArgumentException("A non-empty idempotency key is required.",nameof(idempotencyKey));
        if(correlationId==Guid.Empty) throw new ArgumentException("CorrelationId cannot be empty.",nameof(correlationId));
        ArgumentNullException.ThrowIfNull(changes);
        var copied=changes.ToArray();
        if(copied.Length==0) throw new ArgumentException("At least one changed field is required.",nameof(changes));
        if(copied.Any(x=>x is null)) throw new ArgumentException("History changes cannot contain null entries.",nameof(changes));
        if(copied.Select(x=>x.Field).Distinct().Count()!=copied.Length)
            throw new ArgumentException("A field may occur only once in a history record.",nameof(changes));

        switch(approvalMode)
        {
            case OrganizationHistoryApprovalMode.NotRequired:
                if(approver is not null) throw new ArgumentException("This approval mode must not carry a second approver.",nameof(approver));
                break;
            case OrganizationHistoryApprovalMode.ProductOwnerDirect:
                if(approver is not null) throw new ArgumentException("Product Owner direct self-assignment must not carry a second approver.",nameof(approver));
                if(resource.Kind is not OrganizationResourceKind.AccountBranchAssignment and not OrganizationResourceKind.AccountWarehouseAssignment)
                    throw new ArgumentException("Product Owner direct authority is limited to Branch/Warehouse assignments.",nameof(resource));
                if(subject is null || subject.Value!=actor)
                    throw new ArgumentException("Product Owner direct authority is limited to self-assignment.",nameof(subject));
                break;
            case OrganizationHistoryApprovalMode.DistinctSecondApprover:
                if(approver is null || approver.Value==actor || (subject is not null && approver.Value==subject.Value))
                    throw new ArgumentException("Second approver must be distinct from actor and subject.",nameof(approver));
                break;
        }

        EventId=eventId;
        Actor=actor;
        Subject=subject;
        Approver=approver;
        ApprovalMode=approvalMode;
        Resource=resource;
        OperationCode=operationCode;
        Reason=reason.Trim();
        OccurredAtUtc=occurredAtUtc;
        EffectiveAtUtc=effectiveAtUtc;
        AggregateVersion=aggregateVersion;
        IdempotencyKey=idempotencyKey;
        CorrelationId=correlationId;
        Changes=new ReadOnlyCollection<OrganizationHistoryChange>(copied);
    }

    public Guid EventId {get;}
    public AccountReference Actor {get;}
    public AccountReference? Subject {get;}
    public AccountReference? Approver {get;}
    public OrganizationHistoryApprovalMode ApprovalMode {get;}
    public OrganizationResourceReference Resource {get;}
    public string OperationCode {get;}
    public string Reason {get;}
    public DateTimeOffset OccurredAtUtc {get;}
    public DateTimeOffset EffectiveAtUtc {get;}
    public long AggregateVersion {get;}
    public string IdempotencyKey {get;}
    public Guid CorrelationId {get;}
    public IReadOnlyList<OrganizationHistoryChange> Changes {get;}

    public static OrganizationHistoryRecord Create(
        Guid eventId,
        AccountReference actor,
        AccountReference? subject,
        AccountReference? approver,
        OrganizationHistoryApprovalMode approvalMode,
        OrganizationResourceReference resource,
        string operationCode,
        string reason,
        DateTimeOffset occurredAtUtc,
        DateTimeOffset effectiveAtUtc,
        long aggregateVersion,
        string idempotencyKey,
        Guid correlationId,
        IReadOnlyCollection<OrganizationHistoryChange> changes)=>
        new(eventId,actor,subject,approver,approvalMode,resource,operationCode,reason,occurredAtUtc,effectiveAtUtc,aggregateVersion,idempotencyKey,correlationId,changes);

    private static bool IsCanonicalCode(string value)
    {
        var segments=value.Split('.');
        return segments.Length>=2 && segments.All(segment=>
            segment.Length>0 &&
            segment[0] is >= 'a' and <= 'z' &&
            segment.Skip(1).All(c=>(c is >= 'a' and <= 'z') || (c is >= '0' and <= '9')));
    }
}