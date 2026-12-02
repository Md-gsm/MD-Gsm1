using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.Organization.Domain;

namespace MDGsm.Organization.Application;

public sealed record OrganizationLegalHoldCoverageEvidence
{
    public OrganizationLegalHoldCoverageEvidence(
        OrganizationResourceReference resource,
        OrganizationLegalHoldSurface verifiedSurfaces,
        string policyVersion,
        DateTimeOffset verifiedAtUtc)
    {
        Resource = resource ?? throw new ArgumentNullException(nameof(resource));
        if ((verifiedSurfaces & ~OrganizationLegalHoldSurface.AllRequired) != 0)
            throw new ArgumentOutOfRangeException(nameof(verifiedSurfaces));
        if (string.IsNullOrWhiteSpace(policyVersion))
            throw new ArgumentException("Legal Hold coverage policy version is required.", nameof(policyVersion));
        if (verifiedAtUtc.Offset != TimeSpan.Zero)
            throw new ArgumentException("Coverage verification time must be UTC.", nameof(verifiedAtUtc));
        VerifiedSurfaces = verifiedSurfaces;
        PolicyVersion = policyVersion;
        VerifiedAtUtc = verifiedAtUtc;
    }

    public OrganizationResourceReference Resource { get; }
    public OrganizationLegalHoldSurface VerifiedSurfaces { get; }
    public string PolicyVersion { get; }
    public DateTimeOffset VerifiedAtUtc { get; }
}

public interface IOrganizationLegalHoldCaseQueryRepository
{
    ValueTask<IReadOnlyList<OrganizationLegalHoldCase>> ReadByResourceAsync(
        OrganizationResourceReference resource,
        IOrganizationTransaction transaction,
        CancellationToken cancellationToken);
}

/// <summary>
/// Returns fresh, authoritative coverage evidence across every required storage/media
/// surface. Missing or unavailable evidence must return null or throw; it must never
/// synthesize complete coverage.
/// </summary>
public interface IOrganizationLegalHoldCoverageReader
{
    ValueTask<OrganizationLegalHoldCoverageEvidence?> ReadAsync(
        OrganizationResourceReference resource,
        IOrganizationTransaction transaction,
        CancellationToken cancellationToken);
}

/// <summary>
/// Concrete fail-closed evaluator used by Retention and protected archive operations.
/// It aggregates every case for the exact resource and verifies coverage in the same
/// caller transaction. No case is Clear only when complete current coverage is proven.
/// </summary>
public sealed class OrganizationLegalHoldPolicy : IOrganizationLegalHoldPolicy
{
    private readonly IOrganizationLegalHoldCaseQueryRepository _cases;
    private readonly IOrganizationLegalHoldCoverageReader _coverage;

    public OrganizationLegalHoldPolicy(
        IOrganizationLegalHoldCaseQueryRepository cases,
        IOrganizationLegalHoldCoverageReader coverage)
    {
        _cases = cases ?? throw new ArgumentNullException(nameof(cases));
        _coverage = coverage ?? throw new ArgumentNullException(nameof(coverage));
    }

    public async ValueTask<OrganizationLegalHoldEvaluation> EvaluateAsync(
        OrganizationResourceReference resource,
        IOrganizationTransaction transaction,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(resource);
        ArgumentNullException.ThrowIfNull(transaction);

        var cases = await _cases.ReadByResourceAsync(resource, transaction, cancellationToken);
        if (cases is null)
            return OrganizationLegalHoldEvaluation.Create(resource, OrganizationLegalHoldState.Unavailable,
                OrganizationLegalHoldSurface.None, DateTimeOffset.UtcNow);

        foreach (var hold in cases)
        {
            if (hold is null || hold.Resource != resource)
                return OrganizationLegalHoldEvaluation.Create(resource, OrganizationLegalHoldState.Unknown,
                    OrganizationLegalHoldSurface.None, DateTimeOffset.UtcNow);
        }

        var state = cases.Any(x => x.State == OrganizationLegalHoldCaseState.Active)
            ? OrganizationLegalHoldState.Active
            : cases.Any(x => x.State is OrganizationLegalHoldCaseState.Pending or OrganizationLegalHoldCaseState.ReleasePending)
                ? OrganizationLegalHoldState.Pending
                : OrganizationLegalHoldState.Clear;

        var evidence = await _coverage.ReadAsync(resource, transaction, cancellationToken);
        if (evidence is null || evidence.Resource != resource)
            return OrganizationLegalHoldEvaluation.Create(resource,
                state == OrganizationLegalHoldState.Active ? state :
                state == OrganizationLegalHoldState.Pending ? state : OrganizationLegalHoldState.Unavailable,
                OrganizationLegalHoldSurface.None, DateTimeOffset.UtcNow);

        return OrganizationLegalHoldEvaluation.Create(
            resource,
            state,
            evidence.VerifiedSurfaces,
            DateTimeOffset.UtcNow,
            evidence.PolicyVersion);
    }
}
