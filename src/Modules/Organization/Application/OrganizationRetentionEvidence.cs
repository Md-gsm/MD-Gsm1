using System;
using MDGsm.Organization.Domain;

namespace MDGsm.Organization.Application;

/// <summary>
/// Per-resource retention facts loaded from Organization-owned persistence.
/// Classification and trigger timestamps are evidence, not client input; the reader
/// must source them from owner-controlled records and the caller's transaction.
/// </summary>
public sealed record OrganizationRetentionEvidence
{
    private OrganizationRetentionEvidence(
        OrganizationResourceReference resource,
        OrganizationRetentionClassificationEvidence? classification,
        DateTimeOffset? financialYearEndUtc,
        DateTimeOffset? sensitiveChangeRecordedAtUtc,
        DateTimeOffset? recordCreatedAtUtc,
        DateTimeOffset? approvedEventClosedAtUtc,
        bool isLinkedToCommercialFinancialEvidence)
    {
        Resource = resource ?? throw new ArgumentNullException(nameof(resource));
        ValidateUtc(financialYearEndUtc, nameof(financialYearEndUtc));
        ValidateUtc(sensitiveChangeRecordedAtUtc, nameof(sensitiveChangeRecordedAtUtc));
        ValidateUtc(recordCreatedAtUtc, nameof(recordCreatedAtUtc));
        ValidateUtc(approvedEventClosedAtUtc, nameof(approvedEventClosedAtUtc));

        Classification = classification;
        FinancialYearEndUtc = financialYearEndUtc;
        SensitiveChangeRecordedAtUtc = sensitiveChangeRecordedAtUtc;
        RecordCreatedAtUtc = recordCreatedAtUtc;
        ApprovedEventClosedAtUtc = approvedEventClosedAtUtc;
        IsLinkedToCommercialFinancialEvidence = isLinkedToCommercialFinancialEvidence;
    }

    public OrganizationResourceReference Resource { get; }
    public OrganizationRetentionClassificationEvidence? Classification { get; }
    public DateTimeOffset? FinancialYearEndUtc { get; }
    public DateTimeOffset? SensitiveChangeRecordedAtUtc { get; }
    public DateTimeOffset? RecordCreatedAtUtc { get; }
    public DateTimeOffset? ApprovedEventClosedAtUtc { get; }
    public bool IsLinkedToCommercialFinancialEvidence { get; }

    public static OrganizationRetentionEvidence Create(
        OrganizationResourceReference resource,
        OrganizationRetentionClassificationEvidence? classification,
        DateTimeOffset? financialYearEndUtc,
        DateTimeOffset? sensitiveChangeRecordedAtUtc,
        DateTimeOffset? recordCreatedAtUtc,
        DateTimeOffset? approvedEventClosedAtUtc,
        bool isLinkedToCommercialFinancialEvidence) =>
        new(
            resource,
            classification,
            financialYearEndUtc,
            sensitiveChangeRecordedAtUtc,
            recordCreatedAtUtc,
            approvedEventClosedAtUtc,
            isLinkedToCommercialFinancialEvidence);

    private static void ValidateUtc(DateTimeOffset? value, string name)
    {
        if (value is { } time && time.Offset != TimeSpan.Zero)
        {
            throw new ArgumentException("Retention evidence timestamps must be UTC.", name);
        }
    }
}
