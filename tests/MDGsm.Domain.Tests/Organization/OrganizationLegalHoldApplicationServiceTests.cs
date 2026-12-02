using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.Organization.Application;
using MDGsm.Organization.Domain;
using Xunit;

namespace MDGsm.Domain.Tests.Organization;

public sealed class OrganizationLegalHoldApplicationServiceTests
{
    private static readonly DateTimeOffset Now = new(2026, 12, 2, 10, 0, 0, TimeSpan.Zero);
    private static AccountReference Account() => AccountReference.From(Guid.NewGuid());
    private static OrganizationResourceReference Resource() =>
        new(OrganizationResourceKind.Warehouse, Guid.NewGuid());
    private static OrganizationRequestContext Context(AccountReference actor, string key, long? version = null) =>
        OrganizationRequestContext.Create(actor, Guid.NewGuid(), Now, version, key);

    [Fact]
    public async Task Request_is_transactional_and_same_payload_replay_returns_original_case()
    {
        var actor = Account();
        var resource = Resource();
        var tx = new TestTransaction();
        var repository = new TestRepository();
        var idempotency = new TestIdempotencyStore();
        var service = CreateService(tx, repository, idempotency, new TestAuthorizer(), new TestEvidenceVerifier());
        var context = Context(actor, "request-1");
        var holdId = Guid.NewGuid();

        var first = await service.RequestAsync(context, holdId, resource, "court notice", "evidence-1", CancellationToken.None);
        var replay = await service.RequestAsync(context, holdId, resource, "court notice", "evidence-1", CancellationToken.None);

        Assert.True(first.IsSuccess);
        Assert.True(replay.IsSuccess);
        Assert.Equal(holdId, first.Value);
        Assert.Equal(first.Value, replay.Value);
        Assert.Equal(1, repository.AddCount);
        Assert.Equal(1, idempotency.RecordCount);
        Assert.Equal(1, tx.CommitCount);
        Assert.True(tx.RollbackCount >= 1);
    }

    [Fact]
    public async Task Existing_case_authorization_uses_the_exact_case_resource()
    {
        var actor = Account();
        var resource = Resource();
        var hold = OrganizationLegalHoldCase.Request(Guid.NewGuid(), resource, actor, "reason",
            "evidence-request", "initial-key", Now);
        var repository = new TestRepository();
        repository.Items.Add(hold.Id, hold);
        var authorizer = new TestAuthorizer { Decision = OrganizationAuthorizationDecision.Deny("not_allowed") };
        var service = CreateService(new TestTransaction(), repository, new TestIdempotencyStore(), authorizer, new TestEvidenceVerifier());

        var result = await service.RequestReleaseAsync(Context(actor, "release-1", 1), hold.Id,
            "release-request-evidence", "release requested", CancellationToken.None);

        Assert.Equal(OrganizationOperationStatus.Forbidden, result.Status);
        Assert.Equal(resource, authorizer.LastResource);
        Assert.Equal(OrganizationLegalHoldCaseState.Pending, hold.State);
    }

    [Fact]
    public async Task Activation_requires_verified_authority_evidence_for_current_actor()
    {
        var requester = Account();
        var actor = Account();
        var resource = Resource();
        var hold = OrganizationLegalHoldCase.Request(Guid.NewGuid(), resource, requester, "reason",
            "evidence-request", "initial-key", Now);
        var repository = new TestRepository();
        repository.Items.Add(hold.Id, hold);
        var verifier = new TestEvidenceVerifier
        {
            Evidence = new OrganizationLegalHoldAuthorityEvidence("records-authority", "decision-1",
                new string('b', 64), Account(), Now)
        };
        var service = CreateService(new TestTransaction(), repository, new TestIdempotencyStore(), new TestAuthorizer(), verifier);

        var result = await service.ActivateAsync(Context(actor, "activate-1", 1), hold.Id,
            "decision-1", "activate", CancellationToken.None);

        Assert.Equal(OrganizationOperationStatus.Forbidden, result.Status);
        Assert.Equal(OrganizationLegalHoldCaseState.Pending, hold.State);
    }


    [Fact]
    public async Task Activation_commits_when_authority_evidence_is_verified_by_an_independent_actor()
    {
        var requester = Account();
        var actor = Account();
        var verifierAccount = Account();
        var resource = Resource();
        var hold = OrganizationLegalHoldCase.Request(Guid.NewGuid(), resource, requester, "reason",
            "evidence-request", "initial-key", Now);
        var repository = new TestRepository();
        repository.Items.Add(hold.Id, hold);
        var verifier = new TestEvidenceVerifier
        {
            Evidence = new OrganizationLegalHoldAuthorityEvidence("records-authority", "decision-1",
                new string('d', 64), verifierAccount, Now)
        };
        var tx = new TestTransaction();
        var service = CreateService(tx, repository, new TestIdempotencyStore(), new TestAuthorizer(), verifier);

        var result = await service.ActivateAsync(Context(actor, "activate-success", 1), hold.Id,
            "decision-1", "activate", CancellationToken.None);

        Assert.True(result.IsSuccess);
        Assert.Equal(OrganizationLegalHoldCaseState.Active, hold.State);
        Assert.Equal(1, tx.CommitCount);
        Assert.Equal(actor, hold.Decisions[1].Actor);
        Assert.Equal(verifierAccount, hold.Decisions[1].Approver);
    }

    private static OrganizationLegalHoldApplicationService CreateService(
        TestTransaction tx,
        TestRepository repository,
        TestIdempotencyStore idempotency,
        TestAuthorizer authorizer,
        TestEvidenceVerifier verifier) =>
        new(new TestUnitOfWork(tx), authorizer, verifier, repository, idempotency);

    private sealed class TestTransaction : IOrganizationTransaction
    {
        public int CommitCount { get; private set; }
        public int RollbackCount { get; private set; }
        public ValueTask CommitAsync(CancellationToken cancellationToken) { CommitCount++; return ValueTask.CompletedTask; }
        public ValueTask RollbackAsync(CancellationToken cancellationToken) { RollbackCount++; return ValueTask.CompletedTask; }
        public ValueTask DisposeAsync() => ValueTask.CompletedTask;
    }

    private sealed class TestUnitOfWork(TestTransaction transaction) : IOrganizationUnitOfWork
    {
        public ValueTask<IOrganizationTransaction> BeginAsync(CancellationToken cancellationToken) =>
            ValueTask.FromResult<IOrganizationTransaction>(transaction);
    }

    private sealed class TestAuthorizer : IOrganizationLegalHoldCommandAuthorizer
    {
        public OrganizationAuthorizationDecision Decision { get; init; } = OrganizationAuthorizationDecision.Allow();
        public OrganizationResourceReference? LastResource { get; private set; }
        public ValueTask<OrganizationAuthorizationDecision> AuthorizeAsync(
            OrganizationRequestContext context,
            OrganizationLegalHoldCommand command,
            OrganizationResourceReference resource,
            IOrganizationTransaction transaction,
            CancellationToken cancellationToken)
        {
            LastResource = resource;
            return ValueTask.FromResult(Decision);
        }
    }

    private sealed class TestEvidenceVerifier : IOrganizationLegalHoldEvidenceVerifier
    {
        public OrganizationLegalHoldAuthorityEvidence? Evidence { get; init; }
        public ValueTask<OrganizationLegalHoldAuthorityEvidence?> VerifyAsync(
            OrganizationRequestContext context,
            OrganizationResourceReference resource,
            string evidenceReference,
            IOrganizationTransaction transaction,
            CancellationToken cancellationToken) =>
            ValueTask.FromResult<OrganizationLegalHoldAuthorityEvidence?>(Evidence ?? new OrganizationLegalHoldAuthorityEvidence(
                "records-authority", evidenceReference, new string('c', 64), context.Actor, Now));
    }

    private sealed class TestRepository : IOrganizationLegalHoldCaseRepository
    {
        public Dictionary<Guid, OrganizationLegalHoldCase> Items { get; } = new();
        public int AddCount { get; private set; }
        public ValueTask<OrganizationLegalHoldCase?> GetAsync(Guid id, IOrganizationTransaction transaction, CancellationToken cancellationToken) =>
            ValueTask.FromResult(Items.TryGetValue(id, out var item) ? item : null);
        public ValueTask AddAsync(OrganizationLegalHoldCase hold, IOrganizationTransaction transaction, CancellationToken cancellationToken)
        {
            AddCount++;
            Items.Add(hold.Id, hold);
            return ValueTask.CompletedTask;
        }
        public ValueTask UpdateAsync(OrganizationLegalHoldCase hold, long expectedVersion, IOrganizationTransaction transaction, CancellationToken cancellationToken)
        {
            if (!Items.ContainsKey(hold.Id) || expectedVersion + 1 != hold.Version)
                throw new InvalidOperationException("optimistic concurrency conflict");
            Items[hold.Id] = hold;
            return ValueTask.CompletedTask;
        }
    }

    private sealed class TestIdempotencyStore : IOrganizationLegalHoldIdempotencyStore
    {
        private readonly Dictionary<(Guid ResourceId, string Key), OrganizationLegalHoldIdempotencyRecord> _items = new();
        public int RecordCount { get; private set; }
        public ValueTask<OrganizationLegalHoldIdempotencyRecord?> FindAsync(
            OrganizationResourceReference resource, string idempotencyKey, IOrganizationTransaction transaction, CancellationToken cancellationToken) =>
            ValueTask.FromResult(_items.TryGetValue((resource.Id, idempotencyKey), out var item) ? item : null);
        public ValueTask RecordAsync(
            OrganizationResourceReference resource, string idempotencyKey, string fingerprint, Guid resultId,
            IOrganizationTransaction transaction, CancellationToken cancellationToken)
        {
            _items.Add((resource.Id, idempotencyKey), new OrganizationLegalHoldIdempotencyRecord(fingerprint, resultId));
            RecordCount++;
            return ValueTask.CompletedTask;
        }
    }
}
