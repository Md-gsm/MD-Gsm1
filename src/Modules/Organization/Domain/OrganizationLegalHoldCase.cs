using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Linq;

namespace MDGsm.Organization.Domain;

public enum OrganizationLegalHoldCaseState
{
    Pending = 1,
    Active = 2,
    ReleasePending = 3,
    Rejected = 4,
    Released = 5
}

/// <summary>
/// Immutable evidence that a competent records/legal authority issued a decision.
/// This type records a verified reference; it does not itself establish legal competence.
/// </summary>
public sealed record OrganizationLegalHoldAuthorityEvidence
{
    public OrganizationLegalHoldAuthorityEvidence(
        string authorityCode,
        string decisionReference,
        string evidenceSha256,
        AccountReference verifiedBy,
        DateTimeOffset verifiedAtUtc)
    {
        if (string.IsNullOrWhiteSpace(authorityCode)) throw new ArgumentException("Authority code is required.", nameof(authorityCode));
        if (string.IsNullOrWhiteSpace(decisionReference)) throw new ArgumentException("Decision reference is required.", nameof(decisionReference));
        if (!IsSha256(evidenceSha256)) throw new ArgumentException("Evidence digest must be a lowercase SHA-256 hex value.", nameof(evidenceSha256));
        if (verifiedBy.IsEmpty) throw new ArgumentException("Evidence verifier is required.", nameof(verifiedBy));
        if (verifiedAtUtc.Offset != TimeSpan.Zero) throw new ArgumentException("Evidence verification time must be UTC.", nameof(verifiedAtUtc));
        AuthorityCode = authorityCode.Trim();
        DecisionReference = decisionReference.Trim();
        EvidenceSha256 = evidenceSha256;
        VerifiedBy = verifiedBy;
        VerifiedAtUtc = verifiedAtUtc;
    }

    public string AuthorityCode { get; }
    public string DecisionReference { get; }
    public string EvidenceSha256 { get; }
    public AccountReference VerifiedBy { get; }
    public DateTimeOffset VerifiedAtUtc { get; }

    private static bool IsSha256(string value) =>
        value is { Length: 64 } && value.All(c => c is >= '0' and <= '9' or >= 'a' and <= 'f');
}

/// <summary>An immutable transition record for a resource-scoped Legal Hold case.</summary>
public sealed record OrganizationLegalHoldDecision
{
    public OrganizationLegalHoldDecision(
        Guid decisionId,
        OrganizationLegalHoldCaseState fromState,
        OrganizationLegalHoldCaseState toState,
        AccountReference actor,
        AccountReference? approver,
        string reason,
        string evidenceReference,
        DateTimeOffset occurredAtUtc,
        long caseVersion,
        OrganizationLegalHoldAuthorityEvidence? authorityEvidence = null)
    {
        if (decisionId == Guid.Empty) throw new ArgumentException("Decision ID is required.", nameof(decisionId));
        if (!Enum.IsDefined(fromState) || !Enum.IsDefined(toState)) throw new ArgumentOutOfRangeException(nameof(toState));
        if (actor.IsEmpty) throw new ArgumentException("Actor is required.", nameof(actor));
        if (string.IsNullOrWhiteSpace(reason)) throw new ArgumentException("Reason is required.", nameof(reason));
        if (string.IsNullOrWhiteSpace(evidenceReference)) throw new ArgumentException("Evidence reference is required.", nameof(evidenceReference));
        if (occurredAtUtc.Offset != TimeSpan.Zero) throw new ArgumentException("Decision time must be UTC.", nameof(occurredAtUtc));
        if (caseVersion <= 0) throw new ArgumentOutOfRangeException(nameof(caseVersion));
        DecisionId = decisionId;
        FromState = fromState;
        ToState = toState;
        Actor = actor;
        Approver = approver;
        Reason = reason.Trim();
        EvidenceReference = evidenceReference.Trim();
        OccurredAtUtc = occurredAtUtc;
        CaseVersion = caseVersion;
        AuthorityEvidence = authorityEvidence;
    }

    public Guid DecisionId { get; }
    public OrganizationLegalHoldCaseState FromState { get; }
    public OrganizationLegalHoldCaseState ToState { get; }
    public AccountReference Actor { get; }
    public AccountReference? Approver { get; }
    public string Reason { get; }
    public string EvidenceReference { get; }
    public DateTimeOffset OccurredAtUtc { get; }
    public long CaseVersion { get; }
    public OrganizationLegalHoldAuthorityEvidence? AuthorityEvidence { get; }
}

/// <summary>
/// Resource-scoped Legal Hold lifecycle. Pending and ReleasePending are protective states.
/// Only an independently approved, evidence-backed transition can activate, reject or release.
/// No transition grants permission to dispose data.
/// </summary>
public sealed class OrganizationLegalHoldCase
{
    private readonly List<OrganizationLegalHoldDecision> _decisions;

    private OrganizationLegalHoldCase(
        Guid id,
        OrganizationResourceReference resource,
        AccountReference requestedBy,
        string reason,
        string requestEvidenceReference,
        string idempotencyKey,
        DateTimeOffset requestedAtUtc)
    {
        if (id == Guid.Empty) throw new ArgumentException("Legal Hold ID is required.", nameof(id));
        Resource = resource ?? throw new ArgumentNullException(nameof(resource));
        if (requestedBy.IsEmpty) throw new ArgumentException("Requester is required.", nameof(requestedBy));
        if (string.IsNullOrWhiteSpace(reason)) throw new ArgumentException("Reason is required.", nameof(reason));
        if (string.IsNullOrWhiteSpace(requestEvidenceReference)) throw new ArgumentException("Request evidence reference is required.", nameof(requestEvidenceReference));
        if (string.IsNullOrWhiteSpace(idempotencyKey)) throw new ArgumentException("Idempotency key is required.", nameof(idempotencyKey));
        if (requestedAtUtc.Offset != TimeSpan.Zero) throw new ArgumentException("Request time must be UTC.", nameof(requestedAtUtc));
        Id = id;
        RequestedBy = requestedBy;
        Reason = reason.Trim();
        RequestEvidenceReference = requestEvidenceReference.Trim();
        IdempotencyKey = idempotencyKey.Trim();
        RequestedAtUtc = requestedAtUtc;
        State = OrganizationLegalHoldCaseState.Pending;
        Version = 1;
        _decisions = new List<OrganizationLegalHoldDecision>
        {
            new(Guid.NewGuid(), OrganizationLegalHoldCaseState.Pending, OrganizationLegalHoldCaseState.Pending,
                requestedBy, null, Reason, RequestEvidenceReference, requestedAtUtc, 1)
        };
    }

    public Guid Id { get; }
    public OrganizationResourceReference Resource { get; }
    public AccountReference RequestedBy { get; }
    public string Reason { get; }
    public string RequestEvidenceReference { get; }
    public string IdempotencyKey { get; }
    public DateTimeOffset RequestedAtUtc { get; }
    public OrganizationLegalHoldCaseState State { get; private set; }
    public long Version { get; private set; }
    public IReadOnlyList<OrganizationLegalHoldDecision> Decisions => new ReadOnlyCollection<OrganizationLegalHoldDecision>(_decisions.ToArray());
    public bool BlocksProtectedOperations => State is OrganizationLegalHoldCaseState.Pending or OrganizationLegalHoldCaseState.Active or OrganizationLegalHoldCaseState.ReleasePending;

    public static OrganizationLegalHoldCase Request(
        Guid id,
        OrganizationResourceReference resource,
        AccountReference requestedBy,
        string reason,
        string requestEvidenceReference,
        string idempotencyKey,
        DateTimeOffset requestedAtUtc) =>
        new(id, resource, requestedBy, reason, requestEvidenceReference, idempotencyKey, requestedAtUtc);


    /// <summary>
    /// Rehydrates a persisted case only when its immutable decision ledger is complete,
    /// ordered and consistent with the current snapshot.
    /// </summary>
    public static OrganizationLegalHoldCase Rehydrate(
        Guid id,
        OrganizationResourceReference resource,
        AccountReference requestedBy,
        string reason,
        string requestEvidenceReference,
        string idempotencyKey,
        DateTimeOffset requestedAtUtc,
        OrganizationLegalHoldCaseState state,
        long version,
        IReadOnlyCollection<OrganizationLegalHoldDecision> decisions)
    {
        ArgumentNullException.ThrowIfNull(decisions);
        if (!Enum.IsDefined(state)) throw new ArgumentOutOfRangeException(nameof(state));
        if (version <= 0) throw new ArgumentOutOfRangeException(nameof(version));

        var ordered = decisions.OrderBy(x => x.CaseVersion).ToArray();
        if (ordered.LongLength != version)
            throw new InvalidOperationException("Legal Hold decision ledger length does not match the snapshot version.");

        var aggregate = new OrganizationLegalHoldCase(
            id, resource, requestedBy, reason, requestEvidenceReference, idempotencyKey, requestedAtUtc);

        var previousState = OrganizationLegalHoldCaseState.Pending;
        AccountReference? previousActor = null;
        var seenDecisionIds = new HashSet<Guid>();

        for (var index = 0; index < ordered.Length; index++)
        {
            var decision = ordered[index] ?? throw new InvalidOperationException("Legal Hold decision ledger contains a null entry.");
            if (!seenDecisionIds.Add(decision.DecisionId))
                throw new InvalidOperationException("Legal Hold decision ledger contains a duplicate decision ID.");
            if (decision.CaseVersion != index + 1 || decision.FromState != previousState)
                throw new InvalidOperationException("Legal Hold decision ledger is not a contiguous state-transition chain.");

            if (index == 0)
            {
                if (decision.FromState != OrganizationLegalHoldCaseState.Pending
                    || decision.ToState != OrganizationLegalHoldCaseState.Pending
                    || decision.Actor != requestedBy
                    || decision.Approver is not null
                    || decision.AuthorityEvidence is not null
                    || decision.OccurredAtUtc != requestedAtUtc
                    || !StringComparer.Ordinal.Equals(decision.Reason, reason.Trim())
                    || !StringComparer.Ordinal.Equals(decision.EvidenceReference, requestEvidenceReference.Trim()))
                    throw new InvalidOperationException("Legal Hold initial decision does not match the immutable request snapshot.");
            }
            else
            {
                var validTransition =
                    (decision.FromState == OrganizationLegalHoldCaseState.Pending
                        && decision.ToState is OrganizationLegalHoldCaseState.Active or OrganizationLegalHoldCaseState.Rejected)
                    || (decision.FromState == OrganizationLegalHoldCaseState.Active
                        && decision.ToState == OrganizationLegalHoldCaseState.ReleasePending)
                    || (decision.FromState == OrganizationLegalHoldCaseState.ReleasePending
                        && decision.ToState == OrganizationLegalHoldCaseState.Released);
                if (!validTransition)
                    throw new InvalidOperationException("Legal Hold decision ledger contains an unsupported state transition.");

                if (decision.ToState is OrganizationLegalHoldCaseState.Active
                    or OrganizationLegalHoldCaseState.Rejected
                    or OrganizationLegalHoldCaseState.Released)
                {
                    var authority = decision.AuthorityEvidence;
                    if (authority is null || decision.Approver is null
                        || decision.Approver.Value != authority.VerifiedBy
                        || decision.Actor == requestedBy
                        || authority.VerifiedBy == requestedBy
                        || decision.Actor == authority.VerifiedBy)
                        throw new InvalidOperationException("Legal Hold authority decision has incomplete or non-independent participants.");
                    if (decision.ToState == OrganizationLegalHoldCaseState.Released
                        && (previousActor == decision.Actor || previousActor == authority.VerifiedBy))
                        throw new InvalidOperationException("Legal Hold release participants are not independent from the prior release requester.");
                    if (!StringComparer.Ordinal.Equals(decision.EvidenceReference, authority.DecisionReference))
                        throw new InvalidOperationException("Legal Hold authority evidence reference does not match its decision.");
                }
                else if (decision.Approver is not null || decision.AuthorityEvidence is not null)
                {
                    throw new InvalidOperationException("A non-authority Legal Hold transition must not contain approver evidence.");
                }
            }

            previousState = decision.ToState;
            previousActor = decision.Actor;
        }

        if (previousState != state)
            throw new InvalidOperationException("Legal Hold case snapshot state does not match its final decision.");

        aggregate._decisions.Clear();
        aggregate._decisions.AddRange(ordered);
        aggregate.State = state;
        aggregate.Version = version;
        return aggregate;
    }

    public void Activate(
        OrganizationLegalHoldAuthorityEvidence authorityEvidence,
        AccountReference approver,
        string reason,
        DateTimeOffset occurredAtUtc,
        long expectedVersion)
    {
        EnsureVersion(expectedVersion);
        EnsureState(OrganizationLegalHoldCaseState.Pending);
        ArgumentNullException.ThrowIfNull(authorityEvidence);
        EnsureIndependentApprover(approver, authorityEvidence.VerifiedBy);
        EnsureUtc(occurredAtUtc);
        Transition(OrganizationLegalHoldCaseState.Active, authorityEvidence.DecisionReference, reason,
            approver, authorityEvidence.VerifiedBy, occurredAtUtc, authorityEvidence);
    }

    public void Reject(
        OrganizationLegalHoldAuthorityEvidence authorityEvidence,
        AccountReference approver,
        string reason,
        DateTimeOffset occurredAtUtc,
        long expectedVersion)
    {
        EnsureVersion(expectedVersion);
        EnsureState(OrganizationLegalHoldCaseState.Pending);
        ArgumentNullException.ThrowIfNull(authorityEvidence);
        EnsureIndependentApprover(approver, authorityEvidence.VerifiedBy);
        EnsureUtc(occurredAtUtc);
        Transition(OrganizationLegalHoldCaseState.Rejected, authorityEvidence.DecisionReference, reason,
            approver, authorityEvidence.VerifiedBy, occurredAtUtc, authorityEvidence);
    }

    public void RequestRelease(
        AccountReference requestedBy,
        string reason,
        string evidenceReference,
        DateTimeOffset occurredAtUtc,
        long expectedVersion)
    {
        EnsureVersion(expectedVersion);
        EnsureState(OrganizationLegalHoldCaseState.Active);
        if (requestedBy.IsEmpty) throw new ArgumentException("Release requester is required.", nameof(requestedBy));
        EnsureUtc(occurredAtUtc);
        Transition(OrganizationLegalHoldCaseState.ReleasePending, evidenceReference, reason,
            requestedBy, null, occurredAtUtc);
    }

    public void Release(
        OrganizationLegalHoldAuthorityEvidence authorityEvidence,
        AccountReference approver,
        string reason,
        DateTimeOffset occurredAtUtc,
        long expectedVersion)
    {
        EnsureVersion(expectedVersion);
        EnsureState(OrganizationLegalHoldCaseState.ReleasePending);
        ArgumentNullException.ThrowIfNull(authorityEvidence);
        EnsureIndependentApprover(approver, authorityEvidence.VerifiedBy);
        var releaseRequester = _decisions[^1].Actor;
        if (approver == releaseRequester || authorityEvidence.VerifiedBy == releaseRequester)
            throw new InvalidOperationException("Release requester, evidence verifier and approver must be distinct.");
        EnsureUtc(occurredAtUtc);
        Transition(OrganizationLegalHoldCaseState.Released, authorityEvidence.DecisionReference, reason,
            approver, authorityEvidence.VerifiedBy, occurredAtUtc, authorityEvidence);
    }

    public OrganizationLegalHoldEvaluation Evaluate(
        OrganizationLegalHoldSurface verifiedSurfaces,
        DateTimeOffset evaluatedAtUtc,
        string? policyVersion)
    {
        var state = State switch
        {
            OrganizationLegalHoldCaseState.Pending => OrganizationLegalHoldState.Pending,
            OrganizationLegalHoldCaseState.Active => OrganizationLegalHoldState.Active,
            OrganizationLegalHoldCaseState.ReleasePending => OrganizationLegalHoldState.Pending,
            OrganizationLegalHoldCaseState.Rejected or OrganizationLegalHoldCaseState.Released => OrganizationLegalHoldState.Clear,
            _ => OrganizationLegalHoldState.Unknown
        };
        return OrganizationLegalHoldEvaluation.Create(Resource, state, verifiedSurfaces, evaluatedAtUtc, policyVersion);
    }

    private void Transition(
        OrganizationLegalHoldCaseState next,
        string evidenceReference,
        string reason,
        AccountReference actor,
        AccountReference? approver,
        DateTimeOffset occurredAtUtc,
        OrganizationLegalHoldAuthorityEvidence? authorityEvidence = null)
    {
        if (string.IsNullOrWhiteSpace(evidenceReference)) throw new ArgumentException("Evidence reference is required.", nameof(evidenceReference));
        if (string.IsNullOrWhiteSpace(reason)) throw new ArgumentException("Decision reason is required.", nameof(reason));
        Version = checked(Version + 1);
        State = next;
        _decisions.Add(new OrganizationLegalHoldDecision(Guid.NewGuid(), _decisions[^1].ToState, next,
            actor, approver, reason, evidenceReference, occurredAtUtc, Version, authorityEvidence));
    }

    private void EnsureIndependentApprover(AccountReference approver, AccountReference verifier)
    {
        if (approver.IsEmpty) throw new ArgumentException("Independent approver is required.", nameof(approver));
        if (verifier == RequestedBy || approver == RequestedBy || approver == verifier)
            throw new InvalidOperationException("Requester, evidence verifier and approver must be distinct.");
    }

    private void EnsureVersion(long expectedVersion)
    {
        if (expectedVersion != Version) throw new InvalidOperationException("Legal Hold case version conflict.");
    }

    private void EnsureState(OrganizationLegalHoldCaseState expected)
    {
        if (State != expected) throw new InvalidOperationException($"Legal Hold transition requires state {expected}.");
    }

    private static void EnsureUtc(DateTimeOffset value)
    {
        if (value.Offset != TimeSpan.Zero) throw new ArgumentException("Transition time must be UTC.");
    }
}
