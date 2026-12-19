using System.Security.Cryptography;
using MDGsm.AuditSecurity.Application;
using MDGsm.AuditSecurity.Contracts;
using MDGsm.AuditSecurity.Domain;
using Xunit;

namespace MDGsm.Domain.Tests;

public sealed class AuditSecurityOperationalCoreTests
{
    [Fact]
    public void Canonical_intent_matches_the_approved_persian_unicode_golden_vector()
    {
        var intent = new AuditEventIntent(
            Guid.Parse("00000000-0000-7000-8000-000000000001"),
            Guid.Parse("00000000-0000-7000-8000-000000000002"),
            1, 1, "SHA-256", "security.test",
            DateTimeOffset.Parse("2026-11-21T12:34:56.123456Z"),
            "operator", Guid.Parse("00000000-0000-7000-8000-000000000003"),
            null, null, "IdentityAccess",
            Guid.Parse("00000000-0000-7000-8000-000000000004"),
            Guid.Parse("00000000-0000-7000-8000-000000000005"),
            null, "succeeded",
            new Dictionary<string, string> { ["z"] = "ک", ["a"] = "e\u0301" });

        var digest = Convert.ToHexString(AuditEventCanonicalizer.ComputeIntentDigest(intent));

        Assert.Equal("E186D866975D3549541AFF549D00433BC18299E2D229A934DCD1667A65B06056", digest);
    }

    [Fact]
    public void Contracts_and_domain_apply_identical_required_code_normalization_and_rejections()
    {
        var streamId = Guid.NewGuid();
        var intent = CreateIntent(streamId, Guid.NewGuid(), "audit.created");
        var submission = ToSubmission(intent);
        const string decomposed = "audit.cre\u0301ated";

        var normalizedDomain = (intent with { EventTypeCode = decomposed }).NormalizeAndValidate();
        var normalizedContract = AuditEventSubmissionCanonicalizer.NormalizeAndValidate(
            submission with { EventTypeCode = decomposed });

        Assert.Equal(normalizedDomain.EventTypeCode, normalizedContract.EventTypeCode);
        Assert.Equal(
            Convert.ToHexString(AuditEventCanonicalizer.ComputeIntentDigest(normalizedDomain)),
            AuditEventSubmissionCanonicalizer.ComputeIntentDigestHex(normalizedContract));

        string[] invalidCodes =
        [
            " audit.created",
            "audit.created ",
            "audit\u0000created",
            new string('x', 129)
        ];

        foreach (var invalid in invalidCodes)
        {
            Assert.Throws<ArgumentException>(() =>
                (intent with { EventTypeCode = invalid }).NormalizeAndValidate());
            Assert.Throws<ArgumentException>(() =>
                AuditEventSubmissionCanonicalizer.NormalizeAndValidate(
                    submission with { EventTypeCode = invalid }));
        }
    }

    [Fact]
    public void Hash_chain_verifier_accepts_a_valid_stream_and_rejects_tampered_payload()
    {
        var streamId = Guid.NewGuid();
        var intent = CreateIntent(streamId, Guid.NewGuid(), "audit.created");
        var first = AuditEventCanonicalizer.CreateRecord(
            intent, 1, DateTimeOffset.Parse("2026-11-24T10:00:00Z"), AuditEventCanonicalizer.GenesisHash);
        var head = new AuditStreamHead(streamId, 1, first.EventHash.Span);

        Assert.True(AuditHashChainVerifier.Verify(streamId, [first], head).IsValid);

        var altered = intent with { OutcomeCode = "tampered" };
        var tampered = AuditEventRecord.Rehydrate(
            altered, first.Sequence, first.RecordedAtUtc, first.IntentDigest.Span,
            first.PreviousEventHash.Span, first.CanonicalPayload.Span, first.EventHash.Span);

        var invalid = AuditHashChainVerifier.Verify(streamId, [tampered], head);
        Assert.False(invalid.IsValid);
        Assert.Equal((long?)1, invalid.FirstInvalidSequence);
        Assert.Equal("event_canonicalization_or_hash_mismatch", invalid.ReasonCode);
    }

    [Fact]
    public void Hash_chain_verifier_rejects_sequence_and_head_mismatches()
    {
        var streamId = Guid.NewGuid();
        var first = AuditEventCanonicalizer.CreateRecord(
            CreateIntent(streamId, Guid.NewGuid(), "audit.created"),
            1, DateTimeOffset.Parse("2026-11-24T10:00:00Z"), AuditEventCanonicalizer.GenesisHash);

        var wrongHead = new AuditStreamHead(streamId, 2, first.EventHash.Span);
        var result = AuditHashChainVerifier.Verify(streamId, [first], wrongHead);

        Assert.False(result.IsValid);
        Assert.Equal("stream_head_sequence_mismatch", result.ReasonCode);
    }

    [Fact]
    public void Checkpoint_signature_requires_the_exact_pinned_key_id_and_rsa3072_key()
    {
        using var key = RSA.Create(3072);
        var payload = new AuditCheckpointPayload(
            Guid.NewGuid(), 12, new string('A', 64), "platform-checkpoint-key-v1",
            DateTimeOffset.Parse("2026-11-24T10:00:00Z"), 1, 1, "SHA-256", null);
        var signature = key.SignData(
            AuditCheckpointCanonicalizer.Serialize(payload),
            HashAlgorithmName.SHA256,
            RSASignaturePadding.Pss);
        var envelope = new AuditCheckpointEnvelope(payload, signature);
        var publicKey = key.ExportSubjectPublicKeyInfo();

        Assert.True(AuditCheckpointVerifier.Verify(envelope, "platform-checkpoint-key-v1", publicKey));
        Assert.False(AuditCheckpointVerifier.Verify(envelope, "another-key-id", publicKey));
        Assert.False(AuditCheckpointVerifier.Verify(
            new AuditCheckpointEnvelope(payload with { HeadHashHex = new string('B', 64) }, signature),
            "platform-checkpoint-key-v1",
            publicKey));
    }

    [Fact]
    public async Task Appender_is_idempotent_and_rejects_reuse_of_event_id_with_changed_intent()
    {
        var store = new InMemoryAuditEventStore();
        var appender = new AuditEventAppender(store, new EmptyOnlyAuditEventMetadataPolicy());
        var intent = CreateIntent(Guid.NewGuid(), Guid.NewGuid(), "identity.login.succeeded");

        var first = await appender.AppendAsync(intent, CancellationToken.None);
        var duplicate = await appender.AppendAsync(intent, CancellationToken.None);

        Assert.False(first.Duplicate);
        Assert.True(duplicate.Duplicate);
        Assert.Equal(first.Sequence, duplicate.Sequence);
        Assert.Equal(first.EventHashHex, duplicate.EventHashHex);
        var durableAcknowledgement = store.FindAcknowledgement(first.EventId);
        Assert.NotNull(durableAcknowledgement);
        Assert.Equal(first.IntentDigestHex, durableAcknowledgement.IntentDigestHex);
        Assert.Equal(first.EventHashHex, durableAcknowledgement.EventHashHex);

        var changed = intent with { OutcomeCode = "denied" };
        await Assert.ThrowsAsync<AuditEventConflictException>(
            () => appender.AppendAsync(changed, CancellationToken.None));

        var snapshot = await store.ReadSnapshotAsync(intent.AuditStreamId, CancellationToken.None);
        Assert.Single(snapshot.Events);
        Assert.True(AuditHashChainVerifier.Verify(intent.AuditStreamId, snapshot.Events, snapshot.Head).IsValid);
    }

    [Fact]
    public async Task Appender_fails_closed_when_idempotent_replay_finds_a_corrupted_record()
    {
        var store = new InMemoryAuditEventStore();
        var appender = new AuditEventAppender(store, new EmptyOnlyAuditEventMetadataPolicy());
        var intent = CreateIntent(Guid.NewGuid(), Guid.NewGuid(), "identity.login.succeeded");

        var first = await appender.AppendAsync(intent, CancellationToken.None);
        Assert.False(first.Duplicate);

        store.CorruptStoredIntent(intent.EventId);

        await Assert.ThrowsAsync<InvalidOperationException>(
            () => appender.AppendAsync(intent, CancellationToken.None));
    }

    [Fact]
    public void Intent_rejects_normalized_metadata_key_collisions_and_unsupported_versions()
    {
        var streamId = Guid.NewGuid();
        var collision = CreateIntent(streamId, Guid.NewGuid(), "audit.created") with
        {
            Metadata = new Dictionary<string, string> { ["é"] = "one", ["e\u0301"] = "two" }
        };
        Assert.Throws<ArgumentException>(() => collision.NormalizeAndValidate());

        var unsupported = CreateIntent(streamId, Guid.NewGuid(), "audit.created") with
        {
            CanonicalizationVersion = 2
        };
        Assert.Throws<NotSupportedException>(() => unsupported.NormalizeAndValidate());
    }

    private static AuditEventSubmission ToSubmission(AuditEventIntent intent) => new(
        intent.EventId, intent.AuditStreamId, intent.SchemaVersion, intent.CanonicalizationVersion,
        intent.HashAlgorithmCode, intent.EventTypeCode, intent.OccurredAtUtc, intent.ActorTypeCode,
        intent.ActorId, intent.SubjectTypeCode, intent.SubjectId, intent.SourceModuleCode,
        intent.SourceEventId, intent.CorrelationId, intent.CausationId, intent.OutcomeCode,
        intent.Metadata, ModuleContractVersion.Current);

    private static AuditEventIntent CreateIntent(Guid streamId, Guid eventId, string eventType) =>
        new(
            eventId, streamId, 1, 1, "SHA-256", eventType,
            DateTimeOffset.Parse("2026-11-24T10:00:00Z"),
            "service", Guid.NewGuid(), null, null, "IdentityAccess",
            Guid.NewGuid(), Guid.NewGuid(), null, "succeeded",
            new Dictionary<string, string>());

    private sealed class InMemoryAuditEventStore : IAuditEventStore
    {
        private static readonly DateTimeOffset DatabaseTime = DateTimeOffset.Parse("2026-11-24T10:00:00Z");
        private readonly SemaphoreSlim _gate = new(1, 1);
        private readonly Dictionary<Guid, AuditStreamHead> _heads = new();
        private readonly Dictionary<Guid, List<AuditEventRecord>> _events = new();
        private readonly Dictionary<Guid, AuditAppendReceipt> _acknowledgements = new();

        public async Task<IAuditAppendTransaction> BeginAppendTransactionAsync(
            Guid auditStreamId, CancellationToken cancellationToken)
        {
            await _gate.WaitAsync(cancellationToken);
            EnsureStream(auditStreamId);
            return new MemoryAppendTransaction(this, auditStreamId);
        }

        public async Task<AuditStreamSnapshot> ReadSnapshotAsync(
            Guid auditStreamId, CancellationToken cancellationToken)
        {
            await _gate.WaitAsync(cancellationToken);
            try
            {
                EnsureStream(auditStreamId);
                return new AuditStreamSnapshot(_heads[auditStreamId], _events[auditStreamId].ToArray());
            }
            finally
            {
                _gate.Release();
            }
        }

        private void EnsureStream(Guid streamId)
        {
            if (streamId == Guid.Empty)
                throw new ArgumentException("Stream ID is required.", nameof(streamId));
            if (!_heads.ContainsKey(streamId))
            {
                _heads.Add(streamId, new AuditStreamHead(
                    streamId, 0, AuditEventCanonicalizer.GenesisHash));
                _events.Add(streamId, new List<AuditEventRecord>());
            }
        }

        private AuditEventRecord? FindEvent(Guid eventId) =>
            _events.Values.SelectMany(items => items).SingleOrDefault(item => item.Intent.EventId == eventId);

        public AuditAppendReceipt? FindAcknowledgement(Guid eventId) =>
            _acknowledgements.GetValueOrDefault(eventId);

        public void CorruptStoredIntent(Guid eventId)
        {
            foreach (var records in _events.Values)
            {
                var index = records.FindIndex(item => item.Intent.EventId == eventId);
                if (index < 0)
                    continue;

                var stored = records[index];
                records[index] = AuditEventRecord.Rehydrate(
                    stored.Intent with { OutcomeCode = "tampered" },
                    stored.Sequence,
                    stored.RecordedAtUtc,
                    stored.IntentDigest.Span,
                    stored.PreviousEventHash.Span,
                    stored.CanonicalPayload.Span,
                    stored.EventHash.Span);
                return;
            }

            throw new InvalidOperationException("Audit event was not found for test corruption.");
        }

        private void Commit(
            Guid streamId,
            AuditEventRecord? newRecord,
            AuditStreamHead? newHead,
            AuditEventRecord? existingRecord,
            AuditAppendReceipt acknowledgement)
        {
            var authoritativeRecord = newRecord ?? existingRecord
                ?? throw new InvalidOperationException("An acknowledgement requires an authoritative committed or staged event.");
            if (acknowledgement.EventId != authoritativeRecord.Intent.EventId
                || acknowledgement.AuditStreamId != streamId
                || acknowledgement.Sequence != authoritativeRecord.Sequence
                || !string.Equals(acknowledgement.ContractVersion, ModuleContractVersion.Current, StringComparison.Ordinal))
                throw new InvalidOperationException("The acknowledgement does not match the AuditSecurity contract or stream.");

            byte[] digest;
            byte[] eventHash;
            try
            {
                digest = Convert.FromHexString(acknowledgement.IntentDigestHex);
                eventHash = Convert.FromHexString(acknowledgement.EventHashHex);
            }
            catch (FormatException exception)
            {
                throw new InvalidOperationException("The acknowledgement contains malformed SHA-256 values.", exception);
            }

            if (digest.Length != 32 || eventHash.Length != 32
                || !CryptographicOperations.FixedTimeEquals(digest, authoritativeRecord.IntentDigest.Span)
                || !CryptographicOperations.FixedTimeEquals(eventHash, authoritativeRecord.EventHash.Span))
                throw new InvalidOperationException("The acknowledgement digest/hash does not match its canonical event.");

            if (newRecord is not null)
            {
                if (FindEvent(newRecord.Intent.EventId) is not null)
                    throw new AuditEventConflictException("Duplicate EventId.");
                if (newHead is null || newHead.AuditStreamId != streamId
                    || newHead.LastSequence != newRecord.Sequence
                    || !CryptographicOperations.FixedTimeEquals(newHead.HeadHash.Span, newRecord.EventHash.Span))
                    throw new InvalidOperationException("Invalid staged stream head.");
                _events[streamId].Add(newRecord);
                _heads[streamId] = newHead;
            }
            else
            {
                var committed = FindEvent(authoritativeRecord.Intent.EventId);
                if (committed is null || newHead is not null
                    || !AuditEventCanonicalizer.VerifyRecord(committed)
                    || !CryptographicOperations.FixedTimeEquals(committed.EventHash.Span, eventHash))
                    throw new InvalidOperationException("An acknowledgement replay must reference the unchanged committed event.");
            }

            if (_acknowledgements.TryGetValue(acknowledgement.EventId, out var existingAcknowledgement))
            {
                // Duplicate describes this HTTP/request attempt, not the durable receipt.
                // A first append and an idempotent replay therefore share one durable ACK.
                if (existingAcknowledgement.EventId != acknowledgement.EventId
                    || existingAcknowledgement.AuditStreamId != acknowledgement.AuditStreamId
                    || existingAcknowledgement.Sequence != acknowledgement.Sequence
                    || !string.Equals(existingAcknowledgement.ContractVersion, acknowledgement.ContractVersion, StringComparison.Ordinal)
                    || !string.Equals(existingAcknowledgement.IntentDigestHex, acknowledgement.IntentDigestHex, StringComparison.Ordinal)
                    || !string.Equals(existingAcknowledgement.EventHashHex, acknowledgement.EventHashHex, StringComparison.Ordinal))
                    throw new AuditEventConflictException("EventId already has a conflicting durable acknowledgement.");
            }
            else
            {
                _acknowledgements.Add(acknowledgement.EventId, acknowledgement with { Duplicate = false });
            }
        }

        private sealed class MemoryAppendTransaction(
            InMemoryAuditEventStore owner,
            Guid streamId) : IAuditAppendTransaction
        {
            private AuditEventRecord? _record;
            private AuditEventRecord? _existingRecord;
            private AuditStreamHead? _newHead;
            private AuditAppendReceipt? _acknowledgement;
            private bool _disposed;

            public Task<AuditAppendState> LockStreamHeadAsync(CancellationToken cancellationToken)
            {
                cancellationToken.ThrowIfCancellationRequested();
                return Task.FromResult(new AuditAppendState(owner._heads[streamId], DatabaseTime));
            }

            public Task<AuditEventRecord?> FindByEventIdAsync(Guid eventId, CancellationToken cancellationToken)
            {
                cancellationToken.ThrowIfCancellationRequested();
                _existingRecord = owner.FindEvent(eventId);
                return Task.FromResult(_existingRecord);
            }

            public Task InsertEventAsync(AuditEventRecord record, CancellationToken cancellationToken)
            {
                cancellationToken.ThrowIfCancellationRequested();
                _record = record;
                return Task.CompletedTask;
            }

            public Task AdvanceStreamHeadAsync(
                Guid requestedStreamId,
                long newSequence,
                ReadOnlyMemory<byte> newHeadHash,
                CancellationToken cancellationToken)
            {
                cancellationToken.ThrowIfCancellationRequested();
                if (requestedStreamId != streamId)
                    throw new InvalidOperationException("Wrong stream.");
                _newHead = new AuditStreamHead(streamId, newSequence, newHeadHash.Span);
                return Task.CompletedTask;
            }

            public Task PersistAcknowledgementAsync(
                AuditAppendReceipt receipt,
                CancellationToken cancellationToken)
            {
                cancellationToken.ThrowIfCancellationRequested();
                if (_acknowledgement is not null)
                    throw new InvalidOperationException("Only one acknowledgement may be staged per append transaction.");
                _acknowledgement = receipt ?? throw new ArgumentNullException(nameof(receipt));
                return Task.CompletedTask;
            }

            public Task CommitAsync(CancellationToken cancellationToken)
            {
                cancellationToken.ThrowIfCancellationRequested();
                if (_acknowledgement is null)
                    throw new InvalidOperationException("A durable acknowledgement must be staged before commit.");
                var newAppend = _record is not null && _newHead is not null && _existingRecord is null;
                var replay = _record is null && _newHead is null && _existingRecord is not null;
                if (!newAppend && !replay)
                    throw new InvalidOperationException("Commit requires either a new event/head or a verified replay.");
                owner.Commit(streamId, _record, _newHead, _existingRecord, _acknowledgement);
                return Task.CompletedTask;
            }

            public ValueTask DisposeAsync()
            {
                if (!_disposed)
                {
                    _disposed = true;
                    owner._gate.Release();
                }
                return ValueTask.CompletedTask;
            }
        }
    }
}
