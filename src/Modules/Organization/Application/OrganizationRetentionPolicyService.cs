using System;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.Organization.Domain;

namespace MDGsm.Organization.Application;

/// <summary>
/// Loads retention evidence and Legal Hold state from the owning sources in the
/// caller's transaction, then delegates the deterministic decision to the Domain.
/// This service has no disposal or mutation capability.
/// </summary>
public sealed class OrganizationRetentionPolicyService : IOrganizationRetentionPolicy
{
    private readonly IOrganizationRetentionEvidenceReader _evidenceReader;
    private readonly IOrganizationLegalHoldPolicy _legalHoldPolicy;

    public OrganizationRetentionPolicyService(
        IOrganizationRetentionEvidenceReader evidenceReader,
        IOrganizationLegalHoldPolicy legalHoldPolicy)
    {
        _evidenceReader = evidenceReader ?? throw new ArgumentNullException(nameof(evidenceReader));
        _legalHoldPolicy = legalHoldPolicy ?? throw new ArgumentNullException(nameof(legalHoldPolicy));
    }

    public async ValueTask<OrganizationRetentionEvaluation> EvaluateAsync(
        OrganizationResourceReference resource,
        DateTimeOffset evaluatedAtUtc,
        IOrganizationTransaction transaction,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(resource);
        ArgumentNullException.ThrowIfNull(transaction);
        if (evaluatedAtUtc.Offset != TimeSpan.Zero)
        {
            throw new ArgumentException("Retention evaluation time must be UTC.", nameof(evaluatedAtUtc));
        }

        // Read failures deliberately propagate to the caller. They must abort the
        // protected operation; they are never converted into a permissive default.
        var storedEvidence = await _evidenceReader.ReadAsync(resource, transaction, cancellationToken);
        var hold = await _legalHoldPolicy.EvaluateAsync(resource, transaction, cancellationToken);
        ArgumentNullException.ThrowIfNull(hold);

        if (storedEvidence is not null && storedEvidence.Resource != resource)
        {
            return new OrganizationRetentionEvaluation(
                OrganizationRetentionStatus.RetentionEvidenceUnavailable,
                RetainUntilUtc: null,
                ApplicableRetentionYears: null,
                ReasonCode: "RETENTION_EVIDENCE_RESOURCE_MISMATCH");
        }

        var request = OrganizationRetentionEvaluationRequest.Create(
            resource,
            storedEvidence?.Classification,
            storedEvidence?.FinancialYearEndUtc,
            storedEvidence?.SensitiveChangeRecordedAtUtc,
            storedEvidence?.RecordCreatedAtUtc,
            storedEvidence?.ApprovedEventClosedAtUtc,
            storedEvidence?.IsLinkedToCommercialFinancialEvidence ?? false,
            evaluatedAtUtc,
            hold);

        return OrganizationRetentionPolicyEvaluator.Evaluate(request);
    }
}
