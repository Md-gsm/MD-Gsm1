using System;
using MDGsm.Organization.Domain;
using Xunit;

namespace MDGsm.Domain.Tests.Organization;

public sealed class OrganizationRetentionPolicyEvaluatorTests
{
    private static OrganizationResourceReference Resource()=>new(OrganizationResourceKind.Branch,Guid.NewGuid());

    private static OrganizationLegalHoldEvaluation ClearHold(OrganizationResourceReference resource)=>
        OrganizationLegalHoldEvaluation.Create(
            resource,
            OrganizationLegalHoldState.Clear,
            OrganizationLegalHoldSurface.AllRequired,
            DateTimeOffset.UtcNow,
            "hold-policy-v1");

    private static OrganizationRetentionClassificationEvidence Evidence(
        params OrganizationRetentionClass[] classes)=>
        OrganizationRetentionClassificationEvidence.Create(
            classes,
            OrganizationRetentionPolicyEvaluator.AcceptedScheduleVersion,
            "records-classification-approval-01",
            "records-authority-reference",
            DateTimeOffset.UtcNow,
            legalClassificationConfirmed:true);

    private static OrganizationRetentionEvaluationRequest Request(
        OrganizationRetentionClassificationEvidence? evidence,
        DateTimeOffset now,
        DateTimeOffset? financialYearEnd=null,
        DateTimeOffset? sensitiveChange=null,
        DateTimeOffset? createdAt=null,
        DateTimeOffset? closedAt=null,
        bool linkedToFinancial=false,
        OrganizationLegalHoldEvaluation? hold=null,
        OrganizationResourceReference? resource=null)
    {
        var target=resource??hold?.Resource??Resource();
        return OrganizationRetentionEvaluationRequest.Create(
            target,evidence,financialYearEnd,sensitiveChange,createdAt,closedAt,linkedToFinancial,now,hold??ClearHold(target));
    }

    [Fact]
    public void Organization_history_without_classification_is_retained_and_unclassified()
    {
        var result=OrganizationRetentionPolicyEvaluator.Evaluate(Request(null,DateTimeOffset.UtcNow));
        Assert.Equal(OrganizationRetentionStatus.Unclassified,result.Status);
        Assert.False(result.CanDispose);
    }

    [Fact]
    public void Commercial_financial_evidence_uses_ten_years_from_financial_year_end()
    {
        var yearEnd=new DateTimeOffset(2016,3,20,0,0,0,TimeSpan.Zero);
        var before=OrganizationRetentionPolicyEvaluator.Evaluate(Request(
            Evidence(OrganizationRetentionClass.CommercialFinancialEvidence),
            yearEnd.AddYears(10).AddTicks(-1),
            financialYearEnd:yearEnd));
        var elapsed=OrganizationRetentionPolicyEvaluator.Evaluate(Request(
            Evidence(OrganizationRetentionClass.CommercialFinancialEvidence),
            yearEnd.AddYears(10),
            financialYearEnd:yearEnd));

        Assert.Equal(OrganizationRetentionStatus.PeriodNotElapsed,before.Status);
        Assert.Equal(yearEnd.AddYears(10),before.RetainUntilUtc);
        Assert.Equal(OrganizationRetentionStatus.ReviewRequired,elapsed.Status);
        Assert.Equal(10,elapsed.ApplicableRetentionYears);
        Assert.False(elapsed.CanDispose);
    }

    [Fact]
    public void Sensitive_permission_role_and_ownership_changes_use_ten_years_from_change_time()
    {
        var changeAt=new DateTimeOffset(2018,6,1,12,0,0,TimeSpan.Zero);
        var result=OrganizationRetentionPolicyEvaluator.Evaluate(Request(
            Evidence(OrganizationRetentionClass.SensitivePermissionRoleOwnershipChange),
            changeAt.AddYears(10),
            sensitiveChange:changeAt));

        Assert.Equal(OrganizationRetentionStatus.ReviewRequired,result.Status);
        Assert.Equal(changeAt.AddYears(10),result.RetainUntilUtc);
        Assert.False(result.CanDispose);
    }

    [Fact]
    public void Technical_only_logs_use_two_years_from_later_approved_creation_or_closure_trigger()
    {
        var created=new DateTimeOffset(2020,1,1,0,0,0,TimeSpan.Zero);
        var closed=created.AddYears(1);
        var result=OrganizationRetentionPolicyEvaluator.Evaluate(Request(
            Evidence(OrganizationRetentionClass.TechnicalSecurityLogOnly),
            closed.AddYears(2),
            createdAt:created,
            closedAt:closed));

        Assert.Equal(OrganizationRetentionStatus.ReviewRequired,result.Status);
        Assert.Equal(closed.AddYears(2),result.RetainUntilUtc);
        Assert.Equal(2,result.ApplicableRetentionYears);
    }

    [Fact]
    public void Technical_only_class_is_denied_when_linked_to_financial_evidence()
    {
        var created=new DateTimeOffset(2020,1,1,0,0,0,TimeSpan.Zero);
        var result=OrganizationRetentionPolicyEvaluator.Evaluate(Request(
            Evidence(OrganizationRetentionClass.TechnicalSecurityLogOnly),
            created.AddYears(5),
            createdAt:created,
            linkedToFinancial:true));

        Assert.Equal(OrganizationRetentionStatus.ClassificationConflict,result.Status);
        Assert.False(result.CanDispose);
    }

    [Fact]
    public void Overlapping_classes_use_the_longest_applicable_expiry()
    {
        var financialEnd=new DateTimeOffset(2016,3,20,0,0,0,TimeSpan.Zero);
        var sensitiveChange=new DateTimeOffset(2017,4,1,0,0,0,TimeSpan.Zero);
        var result=OrganizationRetentionPolicyEvaluator.Evaluate(Request(
            Evidence(OrganizationRetentionClass.CommercialFinancialEvidence,OrganizationRetentionClass.SensitivePermissionRoleOwnershipChange),
            new DateTimeOffset(2027,4,1,0,0,0,TimeSpan.Zero),
            financialYearEnd:financialEnd,
            sensitiveChange:sensitiveChange));

        Assert.Equal(OrganizationRetentionStatus.ReviewRequired,result.Status);
        Assert.Equal(sensitiveChange.AddYears(10),result.RetainUntilUtc);
        Assert.Equal(10,result.ApplicableRetentionYears);
    }

    [Theory]
    [InlineData(OrganizationLegalHoldState.Active,OrganizationRetentionStatus.LegalHoldBlocked)]
    [InlineData(OrganizationLegalHoldState.Pending,OrganizationRetentionStatus.LegalHoldUnresolved)]
    [InlineData(OrganizationLegalHoldState.Unknown,OrganizationRetentionStatus.LegalHoldUnresolved)]
    [InlineData(OrganizationLegalHoldState.Unavailable,OrganizationRetentionStatus.LegalHoldUnavailable)]
    public void Hold_precedence_blocks_retention_review(OrganizationLegalHoldState holdState,OrganizationRetentionStatus expected)
    {
        var hold=OrganizationLegalHoldEvaluation.Create(Resource(),holdState,OrganizationLegalHoldSurface.AllRequired,DateTimeOffset.UtcNow,"hold-policy-v1");
        var result=OrganizationRetentionPolicyEvaluator.Evaluate(Request(
            Evidence(OrganizationRetentionClass.CommercialFinancialEvidence),
            DateTimeOffset.UtcNow.AddYears(20),
            financialYearEnd:DateTimeOffset.UtcNow.AddYears(-20),
            hold:hold));

        Assert.Equal(expected,result.Status);
        Assert.False(result.CanDispose);
    }

    [Fact]
    public void Hold_evaluation_for_another_resource_is_unresolved()
    {
        var wrongResource=Resource();
        var target=Resource();
        var hold=ClearHold(wrongResource);
        var result=OrganizationRetentionPolicyEvaluator.Evaluate(Request(
            Evidence(OrganizationRetentionClass.CommercialFinancialEvidence),
            DateTimeOffset.UtcNow.AddYears(20),
            financialYearEnd:DateTimeOffset.UtcNow.AddYears(-20),
            hold:hold,
            resource:target));

        Assert.Equal(OrganizationRetentionStatus.LegalHoldUnresolved,result.Status);
        Assert.Equal("LEGAL_HOLD_RESOURCE_MISMATCH",result.ReasonCode);
        Assert.False(result.CanDispose);
    }

    [Fact]
    public void Incomplete_hold_scope_blocks_even_if_resolver_reports_clear()
    {
        var hold=OrganizationLegalHoldEvaluation.Create(
            Resource(),
            OrganizationLegalHoldState.Clear,
            OrganizationLegalHoldSurface.PrimaryRecord,
            DateTimeOffset.UtcNow,
            "hold-policy-v1");
        var result=OrganizationRetentionPolicyEvaluator.Evaluate(Request(null,DateTimeOffset.UtcNow,hold:hold));
        Assert.Equal(OrganizationRetentionStatus.LegalHoldUnresolved,result.Status);
    }

    [Fact]
    public void Evidence_under_judicial_audit_or_legal_hold_is_retained_until_formal_release()
    {
        var result=OrganizationRetentionPolicyEvaluator.Evaluate(Request(
            Evidence(OrganizationRetentionClass.JudicialAuditOrLegalHoldEvidence),
            DateTimeOffset.UtcNow.AddYears(50)));
        Assert.Equal(OrganizationRetentionStatus.RetainUntilAuthorizedRelease,result.Status);
        Assert.False(result.CanDispose);
    }

    [Fact]
    public void Unknown_schedule_and_missing_triggers_do_not_create_expiry_dates()
    {
        var unapproved=OrganizationRetentionClassificationEvidence.Create(
            new[]{OrganizationRetentionClass.CommercialFinancialEvidence},
            "unrecognized-schedule-v9",
            "approval-ref",
            "records-authority",
            DateTimeOffset.UtcNow,
            legalClassificationConfirmed:true);
        var unknown=OrganizationRetentionPolicyEvaluator.Evaluate(Request(unapproved,DateTimeOffset.UtcNow));
        var missing=OrganizationRetentionPolicyEvaluator.Evaluate(Request(
            Evidence(OrganizationRetentionClass.CommercialFinancialEvidence),DateTimeOffset.UtcNow));

        Assert.Equal(OrganizationRetentionStatus.ScheduleUnavailable,unknown.Status);
        Assert.Equal(OrganizationRetentionStatus.RetentionTriggerMissing,missing.Status);
        Assert.Null(unknown.RetainUntilUtc);
        Assert.Null(missing.RetainUntilUtc);
    }

    [Fact]
    public void Legal_classification_must_be_confirmed_before_applying_internal_baseline()
    {
        var evidence=OrganizationRetentionClassificationEvidence.Create(
            new[]{OrganizationRetentionClass.SensitivePermissionRoleOwnershipChange},
            OrganizationRetentionPolicyEvaluator.AcceptedScheduleVersion,
            "approval-ref",
            "records-authority",
            DateTimeOffset.UtcNow,
            legalClassificationConfirmed:false);
        var result=OrganizationRetentionPolicyEvaluator.Evaluate(Request(
            evidence,DateTimeOffset.UtcNow,sensitiveChange:DateTimeOffset.UtcNow.AddYears(-20)));

        Assert.Equal(OrganizationRetentionStatus.LegalClassificationRequired,result.Status);
        Assert.False(result.CanDispose);
    }
}