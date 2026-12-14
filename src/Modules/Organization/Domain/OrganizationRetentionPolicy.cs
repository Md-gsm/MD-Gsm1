using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Linq;

namespace MDGsm.Organization.Domain;

public enum OrganizationRetentionClass
{
    Unclassified = 0,
    CommercialFinancialEvidence = 1,
    SensitivePermissionRoleOwnershipChange = 2,
    TechnicalSecurityLogOnly = 3,
    JudicialAuditOrLegalHoldEvidence = 4
}

public enum OrganizationRetentionStatus
{
    Unclassified = 1,
    LegalClassificationRequired = 2,
    ScheduleUnavailable = 3,
    ClassificationConflict = 4,
    LegalHoldBlocked = 5,
    LegalHoldUnresolved = 6,
    LegalHoldUnavailable = 7,
    RetentionTriggerMissing = 8,
    PeriodNotElapsed = 9,
    ReviewRequired = 10,
    RetainUntilAuthorizedRelease = 11,
    RetentionEvidenceUnavailable = 12
}

/// <summary>
/// Evidence that a records authority assigned one or more classes to a record.
/// A class alone is insufficient: the classification, schedule version and legal
/// applicability must be approved and attributable.
/// </summary>
public sealed class OrganizationRetentionClassificationEvidence
{
    private OrganizationRetentionClassificationEvidence(
        IReadOnlyCollection<OrganizationRetentionClass> recordClasses,
        string scheduleVersion,
        string approvalReference,
        string approvedBy,
        DateTimeOffset approvedAtUtc,
        bool legalClassificationConfirmed)
    {
        ArgumentNullException.ThrowIfNull(recordClasses);
        var copied=recordClasses.Distinct().ToArray();
        if(copied.Length==0) throw new ArgumentException("At least one retention class is required.",nameof(recordClasses));
        if(copied.Any(x=>!Enum.IsDefined(x))) throw new ArgumentOutOfRangeException(nameof(recordClasses));
        if(string.IsNullOrWhiteSpace(scheduleVersion)) throw new ArgumentException("Schedule version is required.",nameof(scheduleVersion));
        if(string.IsNullOrWhiteSpace(approvalReference)) throw new ArgumentException("Classification approval reference is required.",nameof(approvalReference));
        if(string.IsNullOrWhiteSpace(approvedBy)) throw new ArgumentException("Classification approver is required.",nameof(approvedBy));
        if(approvedAtUtc.Offset!=TimeSpan.Zero) throw new ArgumentException("Classification approval time must be UTC.",nameof(approvedAtUtc));
        RecordClasses=new ReadOnlyCollection<OrganizationRetentionClass>(copied);
        ScheduleVersion=scheduleVersion;
        ApprovalReference=approvalReference;
        ApprovedBy=approvedBy;
        ApprovedAtUtc=approvedAtUtc;
        LegalClassificationConfirmed=legalClassificationConfirmed;
    }

    public IReadOnlyCollection<OrganizationRetentionClass> RecordClasses {get;}
    public string ScheduleVersion {get;}
    public string ApprovalReference {get;}
    public string ApprovedBy {get;}
    public DateTimeOffset ApprovedAtUtc {get;}
    public bool LegalClassificationConfirmed {get;}

    public static OrganizationRetentionClassificationEvidence Create(
        IReadOnlyCollection<OrganizationRetentionClass> recordClasses,
        string scheduleVersion,
        string approvalReference,
        string approvedBy,
        DateTimeOffset approvedAtUtc,
        bool legalClassificationConfirmed)=>
        new(recordClasses,scheduleVersion,approvalReference,approvedBy,approvedAtUtc,legalClassificationConfirmed);
}

/// <summary>
/// Trusted, source-supplied time anchors. FinancialYearEndUtc must come from the
/// accepted financial-year calendar; ApprovedEventClosedAtUtc must be an approved
/// closure trigger. Missing or untrusted anchors never default to "now".
/// </summary>
public sealed class OrganizationRetentionEvaluationRequest
{
    private OrganizationRetentionEvaluationRequest(
        OrganizationResourceReference resource,
        OrganizationRetentionClassificationEvidence? classification,
        DateTimeOffset? financialYearEndUtc,
        DateTimeOffset? sensitiveChangeRecordedAtUtc,
        DateTimeOffset? recordCreatedAtUtc,
        DateTimeOffset? approvedEventClosedAtUtc,
        bool isLinkedToCommercialFinancialEvidence,
        DateTimeOffset evaluatedAtUtc,
        OrganizationLegalHoldEvaluation legalHold)
    {
        Resource=resource??throw new ArgumentNullException(nameof(resource));
        ValidateUtc(financialYearEndUtc,nameof(financialYearEndUtc));
        ValidateUtc(sensitiveChangeRecordedAtUtc,nameof(sensitiveChangeRecordedAtUtc));
        ValidateUtc(recordCreatedAtUtc,nameof(recordCreatedAtUtc));
        ValidateUtc(approvedEventClosedAtUtc,nameof(approvedEventClosedAtUtc));
        if(evaluatedAtUtc.Offset!=TimeSpan.Zero) throw new ArgumentException("Evaluation time must be UTC.",nameof(evaluatedAtUtc));
        Classification=classification;
        FinancialYearEndUtc=financialYearEndUtc;
        SensitiveChangeRecordedAtUtc=sensitiveChangeRecordedAtUtc;
        RecordCreatedAtUtc=recordCreatedAtUtc;
        ApprovedEventClosedAtUtc=approvedEventClosedAtUtc;
        IsLinkedToCommercialFinancialEvidence=isLinkedToCommercialFinancialEvidence;
        EvaluatedAtUtc=evaluatedAtUtc;
        LegalHold=legalHold??throw new ArgumentNullException(nameof(legalHold));
    }

    public OrganizationResourceReference Resource {get;}
    public OrganizationRetentionClassificationEvidence? Classification {get;}
    public DateTimeOffset? FinancialYearEndUtc {get;}
    public DateTimeOffset? SensitiveChangeRecordedAtUtc {get;}
    public DateTimeOffset? RecordCreatedAtUtc {get;}
    public DateTimeOffset? ApprovedEventClosedAtUtc {get;}
    public bool IsLinkedToCommercialFinancialEvidence {get;}
    public DateTimeOffset EvaluatedAtUtc {get;}
    public OrganizationLegalHoldEvaluation LegalHold {get;}

    public static OrganizationRetentionEvaluationRequest Create(
        OrganizationResourceReference resource,
        OrganizationRetentionClassificationEvidence? classification,
        DateTimeOffset? financialYearEndUtc,
        DateTimeOffset? sensitiveChangeRecordedAtUtc,
        DateTimeOffset? recordCreatedAtUtc,
        DateTimeOffset? approvedEventClosedAtUtc,
        bool isLinkedToCommercialFinancialEvidence,
        DateTimeOffset evaluatedAtUtc,
        OrganizationLegalHoldEvaluation legalHold)=>
        new(resource,classification,financialYearEndUtc,sensitiveChangeRecordedAtUtc,recordCreatedAtUtc,approvedEventClosedAtUtc,isLinkedToCommercialFinancialEvidence,evaluatedAtUtc,legalHold);

    private static void ValidateUtc(DateTimeOffset? value,string name)
    {
        if(value is { } time && time.Offset!=TimeSpan.Zero)
            throw new ArgumentException("Retention time anchors must be UTC.",name);
    }
}

/// <summary>
/// Result of a retention evaluation. ReviewRequired permits only a documented human/legal
/// review; it is never permission to delete. CanDispose is intentionally always false:
/// no production disposal authority, worker or destructive path is approved.
/// </summary>
public sealed record OrganizationRetentionEvaluation(
    OrganizationRetentionStatus Status,
    DateTimeOffset? RetainUntilUtc,
    int? ApplicableRetentionYears,
    string ReasonCode)
{
    public bool IsReviewRequired=>Status==OrganizationRetentionStatus.ReviewRequired;
    public bool CanDispose=>false;
}

/// <summary>
/// Evaluates the owner-approved internal baselines from O20E Records Retention v0.7.
/// This evaluator does not classify records or supply Iranian legal advice. In particular,
/// Organization Branch/Warehouse/assignment history remains Unclassified unless a separate
/// accountable records/legal authority supplies approved classification evidence.
/// </summary>
public static class OrganizationRetentionPolicyEvaluator
{
    public const string AcceptedScheduleVersion="MDG-SECURITY-O20E-RECORDS-RETENTION-001@0.7";
    public const int CommercialFinancialEvidenceYears=10;
    public const int SensitiveOwnershipChangeYears=10;
    public const int TechnicalOnlyLogYears=2;

    public static OrganizationRetentionEvaluation Evaluate(OrganizationRetentionEvaluationRequest request)
    {
        ArgumentNullException.ThrowIfNull(request);

        var hold=request.LegalHold;
        if(hold.Resource!=request.Resource)
            return Result(OrganizationRetentionStatus.LegalHoldUnresolved,"LEGAL_HOLD_RESOURCE_MISMATCH");
        if(hold.State==OrganizationLegalHoldState.Active)
            return Result(OrganizationRetentionStatus.LegalHoldBlocked,"LEGAL_HOLD_ACTIVE");
        if(hold.State==OrganizationLegalHoldState.Unavailable)
            return Result(OrganizationRetentionStatus.LegalHoldUnavailable,"LEGAL_HOLD_RESOLVER_UNAVAILABLE");
        if(hold.State!=OrganizationLegalHoldState.Clear || !hold.IsAuthoritativelyClear)
            return Result(OrganizationRetentionStatus.LegalHoldUnresolved,"LEGAL_HOLD_NOT_PROVEN_CLEAR");

        var evidence=request.Classification;
        if(evidence is null || evidence.RecordClasses.Contains(OrganizationRetentionClass.Unclassified))
            return Result(OrganizationRetentionStatus.Unclassified,"RECORD_CLASS_UNRESOLVED");
        if(!evidence.LegalClassificationConfirmed)
            return Result(OrganizationRetentionStatus.LegalClassificationRequired,"LEGAL_CLASSIFICATION_NOT_CONFIRMED");
        if(!StringComparer.Ordinal.Equals(evidence.ScheduleVersion,AcceptedScheduleVersion))
            return Result(OrganizationRetentionStatus.ScheduleUnavailable,"RETENTION_SCHEDULE_VERSION_NOT_RECOGNIZED");

        var classes=evidence.RecordClasses;
        if(classes.Contains(OrganizationRetentionClass.JudicialAuditOrLegalHoldEvidence))
            return Result(OrganizationRetentionStatus.RetainUntilAuthorizedRelease,"FORMAL_HOLD_RELEASE_REQUIRED");
        if(classes.Contains(OrganizationRetentionClass.TechnicalSecurityLogOnly) && request.IsLinkedToCommercialFinancialEvidence)
            return Result(OrganizationRetentionStatus.ClassificationConflict,"TECHNICAL_ONLY_CLASS_CANNOT_LINK_TO_FINANCIAL_EVIDENCE");

        DateTimeOffset? retainUntil=null;
        int? maxYears=null;

        if(classes.Contains(OrganizationRetentionClass.CommercialFinancialEvidence))
        {
            if(request.FinancialYearEndUtc is not { } financialYearEnd)
                return Result(OrganizationRetentionStatus.RetentionTriggerMissing,"FINANCIAL_YEAR_END_ANCHOR_REQUIRED");
            retainUntil=Max(retainUntil,financialYearEnd.AddYears(CommercialFinancialEvidenceYears));
            maxYears=Math.Max(maxYears??0,CommercialFinancialEvidenceYears);
        }

        if(classes.Contains(OrganizationRetentionClass.SensitivePermissionRoleOwnershipChange))
        {
            if(request.SensitiveChangeRecordedAtUtc is not { } changeAt)
                return Result(OrganizationRetentionStatus.RetentionTriggerMissing,"SENSITIVE_CHANGE_TIME_REQUIRED");
            retainUntil=Max(retainUntil,changeAt.AddYears(SensitiveOwnershipChangeYears));
            maxYears=Math.Max(maxYears??0,SensitiveOwnershipChangeYears);
        }

        if(classes.Contains(OrganizationRetentionClass.TechnicalSecurityLogOnly))
        {
            if(request.RecordCreatedAtUtc is not { } createdAt)
                return Result(OrganizationRetentionStatus.RetentionTriggerMissing,"TECHNICAL_LOG_CREATION_TIME_REQUIRED");
            var trigger=request.ApprovedEventClosedAtUtc is { } closedAt && closedAt>createdAt ? closedAt : createdAt;
            retainUntil=Max(retainUntil,trigger.AddYears(TechnicalOnlyLogYears));
            maxYears=Math.Max(maxYears??0,TechnicalOnlyLogYears);
        }

        if(retainUntil is null)
            return Result(OrganizationRetentionStatus.Unclassified,"NO_APPLICABLE_RETENTION_RULE");

        if(request.EvaluatedAtUtc<retainUntil.Value)
            return new OrganizationRetentionEvaluation(OrganizationRetentionStatus.PeriodNotElapsed,retainUntil,maxYears,"RETENTION_PERIOD_NOT_ELAPSED");

        return new OrganizationRetentionEvaluation(OrganizationRetentionStatus.ReviewRequired,retainUntil,maxYears,"HUMAN_LEGAL_REVIEW_REQUIRED_NO_DISPOSAL_AUTHORIZED");
    }

    private static OrganizationRetentionEvaluation Result(OrganizationRetentionStatus status,string code)=>
        new(status,null,null,code);

    private static DateTimeOffset Max(DateTimeOffset? current,DateTimeOffset candidate)=>
        current is null || candidate>current.Value ? candidate : current.Value;
}