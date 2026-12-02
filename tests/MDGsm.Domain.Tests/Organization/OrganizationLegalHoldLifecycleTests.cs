using System;
using MDGsm.Organization.Domain;
using Xunit;

namespace MDGsm.Domain.Tests.Organization;

public sealed class OrganizationLegalHoldLifecycleTests
{
    private static readonly DateTimeOffset Now = new(2026, 12, 2, 10, 0, 0, TimeSpan.Zero);
    private static OrganizationResourceReference Resource() =>
        new(OrganizationResourceKind.Branch, Guid.NewGuid());
    private static AccountReference Account() => AccountReference.From(Guid.NewGuid());
    private static OrganizationLegalHoldAuthorityEvidence Evidence(AccountReference verifier, string reference = "AUTH-DECISION-1") =>
        new("records-authority", reference, new string('a', 64), verifier, Now);

    [Fact]
    public void Request_is_immediately_protective_and_records_initial_decision()
    {
        var hold = OrganizationLegalHoldCase.Request(Guid.NewGuid(), Resource(), Account(), "litigation notice",
            "evidence/request-1", "idem-1", Now);

        Assert.Equal(OrganizationLegalHoldCaseState.Pending, hold.State);
        Assert.True(hold.BlocksProtectedOperations);
        Assert.Single(hold.Decisions);
        Assert.True(hold.Evaluate(OrganizationLegalHoldSurface.AllRequired, Now, "hold-v1").BlocksArchiveOrDisposal);
    }

    [Fact]
    public void Activation_requires_distinct_requester_verifier_and_approver()
    {
        var requester = Account();
        var verifier = Account();
        var approver = Account();
        var hold = OrganizationLegalHoldCase.Request(Guid.NewGuid(), Resource(), requester, "reason",
            "evidence/request", "idem", Now);

        hold.Activate(Evidence(verifier), approver, "authority confirmed", Now.AddMinutes(1), 1);

        Assert.Equal(OrganizationLegalHoldCaseState.Active, hold.State);
        Assert.Equal(2, hold.Version);
        Assert.Equal(2, hold.Decisions.Count);
        Assert.True(hold.BlocksProtectedOperations);
    }

    [Fact]
    public void Requester_cannot_approve_own_hold()
    {
        var requester = Account();
        var verifier = Account();
        var hold = OrganizationLegalHoldCase.Request(Guid.NewGuid(), Resource(), requester, "reason",
            "evidence/request", "idem", Now);

        Assert.Throws<InvalidOperationException>(() =>
            hold.Activate(Evidence(verifier), requester, "approve", Now.AddMinutes(1), 1));
    }

    [Fact]
    public void Evidence_verifier_cannot_approve_own_evidence()
    {
        var requester = Account();
        var verifier = Account();
        var hold = OrganizationLegalHoldCase.Request(Guid.NewGuid(), Resource(), requester, "reason",
            "evidence/request", "idem", Now);

        Assert.Throws<InvalidOperationException>(() =>
            hold.Activate(Evidence(verifier), verifier, "approve", Now.AddMinutes(1), 1));
    }

    [Fact]
    public void Release_is_two_phase_and_remains_protective_until_approved()
    {
        var requester = Account();
        var verifier = Account();
        var approver = Account();
        var releaseRequester = Account();
        var releaseVerifier = Account();
        var releaseApprover = Account();
        var hold = OrganizationLegalHoldCase.Request(Guid.NewGuid(), Resource(), requester, "reason",
            "evidence/request", "idem", Now);
        hold.Activate(Evidence(verifier), approver, "authority confirmed", Now.AddMinutes(1), 1);

        hold.RequestRelease(releaseRequester, "release requested", "evidence/release-request", Now.AddMinutes(2), 2);

        Assert.Equal(OrganizationLegalHoldCaseState.ReleasePending, hold.State);
        Assert.True(hold.BlocksProtectedOperations);
        Assert.True(hold.Evaluate(OrganizationLegalHoldSurface.AllRequired, Now.AddMinutes(2), "hold-v1").BlocksArchiveOrDisposal);

        hold.Release(Evidence(releaseVerifier, "AUTH-RELEASE-1"), releaseApprover,
            "formal release accepted", Now.AddMinutes(3), 3);

        Assert.Equal(OrganizationLegalHoldCaseState.Released, hold.State);
        Assert.False(hold.BlocksProtectedOperations);
        Assert.True(hold.Evaluate(OrganizationLegalHoldSurface.AllRequired, Now.AddMinutes(3), "hold-v1").IsAuthoritativelyClear);
    }

    [Fact]
    public void Release_requires_three_distinct_release_participants()
    {
        var requester = Account();
        var verifier = Account();
        var approver = Account();
        var releaseRequester = Account();
        var hold = OrganizationLegalHoldCase.Request(Guid.NewGuid(), Resource(), requester, "reason",
            "evidence/request", "idem", Now);
        hold.Activate(Evidence(verifier), approver, "authority confirmed", Now.AddMinutes(1), 1);
        hold.RequestRelease(releaseRequester, "release", "evidence/release", Now.AddMinutes(2), 2);

        Assert.Throws<InvalidOperationException>(() =>
            hold.Release(Evidence(releaseRequester, "AUTH-RELEASE-1"), approver,
                "release", Now.AddMinutes(3), 3));
    }

    [Fact]
    public void Stale_version_and_illegal_transition_are_rejected()
    {
        var hold = OrganizationLegalHoldCase.Request(Guid.NewGuid(), Resource(), Account(), "reason",
            "evidence/request", "idem", Now);
        Assert.Throws<InvalidOperationException>(() =>
            hold.Activate(Evidence(Account()), Account(), "stale", Now.AddMinutes(1), 9));
        Assert.Throws<InvalidOperationException>(() =>
            hold.Release(Evidence(Account()), Account(), "not active", Now.AddMinutes(1), 1));
    }

    [Fact]
    public void Evidence_digest_must_be_lowercase_sha256()
    {
        Assert.Throws<ArgumentException>(() =>
            new OrganizationLegalHoldAuthorityEvidence("authority", "ref", "not-a-digest", Account(), Now));
    }


    [Fact]
    public void Authority_decision_persists_verification_digest_and_participant_attribution()
    {
        var requester = Account();
        var verifier = Account();
        var approver = Account();
        var hold = OrganizationLegalHoldCase.Request(Guid.NewGuid(), Resource(), requester, "reason",
            "evidence/request", "idem", Now);
        var evidence = Evidence(verifier);

        hold.Activate(evidence, approver, "authority confirmed", Now.AddMinutes(1), 1);

        var decision = hold.Decisions[1];
        Assert.Equal(approver, decision.Actor);
        Assert.Equal(verifier, decision.Approver);
        Assert.NotNull(decision.AuthorityEvidence);
        Assert.Equal(evidence.AuthorityCode, decision.AuthorityEvidence!.AuthorityCode);
        Assert.Equal(evidence.EvidenceSha256, decision.AuthorityEvidence.EvidenceSha256);
        Assert.Equal(evidence.VerifiedAtUtc, decision.AuthorityEvidence.VerifiedAtUtc);
    }

    [Fact]
    public void Requester_cannot_verify_their_own_authority_evidence()
    {
        var requester = Account();
        var approver = Account();
        var hold = OrganizationLegalHoldCase.Request(Guid.NewGuid(), Resource(), requester, "reason",
            "evidence/request", "idem", Now);

        Assert.Throws<InvalidOperationException>(() =>
            hold.Activate(Evidence(requester), approver, "approve", Now.AddMinutes(1), 1));
    }

    [Fact]
    public void Evaluation_requires_complete_surfaces_after_release_or_rejection()
    {
        var requester = Account();
        var verifier = Account();
        var approver = Account();
        var hold = OrganizationLegalHoldCase.Request(Guid.NewGuid(), Resource(), requester, "reason",
            "evidence/request", "idem", Now);
        hold.Activate(Evidence(verifier), approver, "active", Now.AddMinutes(1), 1);
        var releaseRequester = Account();
        hold.RequestRelease(releaseRequester, "release", "evidence/release", Now.AddMinutes(2), 2);
        hold.Release(Evidence(Account(), "AUTH-RELEASE"), Account(), "released", Now.AddMinutes(3), 3);

        var partial = hold.Evaluate(OrganizationLegalHoldSurface.PrimaryRecord, Now.AddMinutes(4), "hold-v1");
        Assert.False(partial.IsAuthoritativelyClear);
        Assert.True(partial.BlocksArchiveOrDisposal);
    }
}
