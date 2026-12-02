using MDGsm.Organization.Application;
using MDGsm.Organization.Domain;
using Npgsql;
using NpgsqlTypes;

namespace MDGsm.Organization.Infrastructure;

/// <summary>
/// PostgreSQL persistence for resource-scoped Legal Hold cases, immutable decisions,
/// idempotency receipts and evidence coverage. All write/read commands participate in
/// the caller's exact Organization transaction.
/// </summary>
public sealed class PostgresOrganizationLegalHoldStore :
    IOrganizationLegalHoldCaseRepository,
    IOrganizationLegalHoldCaseQueryRepository,
    IOrganizationLegalHoldIdempotencyStore,
    IOrganizationLegalHoldCoverageReader,
    IOrganizationLegalHoldPolicy
{
    private const string CaseColumns = """
        SELECT hold_id, resource_kind, resource_id, requested_by_account_id, reason,
               request_evidence_reference, idempotency_key, requested_at_utc, state, case_version
          FROM organization.legal_hold_cases
        """;

    private const string DecisionColumns = """
        SELECT decision_id, hold_id, from_state, to_state, actor_account_id,
               approver_account_id, reason, evidence_reference, occurred_at_utc,
               case_version, authority_code, authority_decision_reference,
               authority_evidence_sha256, authority_verified_by_account_id,
               authority_verified_at_utc
          FROM organization.legal_hold_decisions
        """;

    private readonly OrganizationLegalHoldPolicy _policy;

    public PostgresOrganizationLegalHoldStore(NpgsqlDataSource dataSource)
    {
        ArgumentNullException.ThrowIfNull(dataSource);
        _policy = new OrganizationLegalHoldPolicy(this, this);
    }

    public async ValueTask<OrganizationLegalHoldCase?> GetAsync(
        Guid id,
        IOrganizationTransaction transaction,
        CancellationToken cancellationToken)
    {
        if (id == Guid.Empty)
            throw new ArgumentException("Legal Hold ID is required.", nameof(id));

        var postgres = PostgresOrganizationTransactionGuard.Require(transaction);
        OrganizationResourceReference? resource;

        // Resource identity is immutable. Discover it before acquiring the resource lock,
        // then re-read and lock the snapshot after the lock is held.
        await using (var lookup = new NpgsqlCommand("""
            SELECT resource_kind, resource_id
              FROM organization.legal_hold_cases
             WHERE hold_id = @hold_id;
            """, postgres.Connection, postgres.Transaction))
        {
            lookup.Parameters.AddWithValue("hold_id", id);
            await using var reader = await lookup.ExecuteReaderAsync(cancellationToken);
            resource = await reader.ReadAsync(cancellationToken)
                ? new OrganizationResourceReference(
                    (OrganizationResourceKind)reader.GetInt16(0), reader.GetGuid(1))
                : null;
        }

        if (resource is null)
            return null;

        await PostgresOrganizationLocks.AcquireHoldResourceAsync(
            postgres, resource, shared: false, cancellationToken);

        var headers = await ReadHeadersAsync(
            postgres.Connection,
            postgres.Transaction,
            $"{CaseColumns} WHERE hold_id = @hold_id FOR UPDATE;",
            command => command.Parameters.AddWithValue("hold_id", id),
            cancellationToken);

        if (headers.Count == 0)
            return null;

        var decisions = await ReadDecisionsAsync(
            postgres.Connection, postgres.Transaction, [id], cancellationToken);
        return CreateCase(headers[0], decisions.TryGetValue(id, out var rows) ? rows : []);
    }

    public async ValueTask AddAsync(
        OrganizationLegalHoldCase hold,
        IOrganizationTransaction transaction,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(hold);
        var postgres = PostgresOrganizationTransactionGuard.Require(transaction);
        await PostgresOrganizationLocks.AcquireHoldResourceAsync(
            postgres, hold.Resource, shared: false, cancellationToken);

        if (hold.Version != 1
            || hold.State != OrganizationLegalHoldCaseState.Pending
            || hold.Decisions.Count != 1)
            throw new InvalidOperationException("A new Legal Hold case must contain exactly its initial Pending decision.");

        await using (var insert = new NpgsqlCommand("""
            INSERT INTO organization.legal_hold_cases
                (hold_id, resource_kind, resource_id, requested_by_account_id, reason,
                 request_evidence_reference, idempotency_key, requested_at_utc, state, case_version)
            VALUES
                (@hold_id, @resource_kind, @resource_id, @requested_by, @reason,
                 @request_evidence, @idempotency_key, @requested_at, @state, @case_version);
            """, postgres.Connection, postgres.Transaction))
        {
            AddCaseParameters(insert, hold);
            await insert.ExecuteNonQueryAsync(cancellationToken);
        }

        await InsertDecisionAsync(postgres, hold.Id, hold.Decisions[0], cancellationToken);
    }

    public async ValueTask UpdateAsync(
        OrganizationLegalHoldCase hold,
        long expectedVersion,
        IOrganizationTransaction transaction,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(hold);
        if (expectedVersion <= 0 || hold.Version != checked(expectedVersion + 1))
            throw new ArgumentOutOfRangeException(nameof(expectedVersion), "Legal Hold update must advance exactly one version.");

        var postgres = PostgresOrganizationTransactionGuard.Require(transaction);
        await PostgresOrganizationLocks.AcquireHoldResourceAsync(
            postgres, hold.Resource, shared: false, cancellationToken);

        var additions = hold.Decisions.Where(x => x.CaseVersion > expectedVersion).ToArray();
        if (additions.Length != 1 || additions[0].CaseVersion != hold.Version)
            throw new InvalidOperationException("A Legal Hold update must append exactly one new immutable decision.");

        await using (var update = new NpgsqlCommand("""
            UPDATE organization.legal_hold_cases
               SET state = @state,
                   case_version = @new_version
             WHERE hold_id = @hold_id
               AND case_version = @expected_version;
            """, postgres.Connection, postgres.Transaction))
        {
            update.Parameters.AddWithValue("state", (short)hold.State);
            update.Parameters.AddWithValue("new_version", hold.Version);
            update.Parameters.AddWithValue("hold_id", hold.Id);
            update.Parameters.AddWithValue("expected_version", expectedVersion);
            var affected = await update.ExecuteNonQueryAsync(cancellationToken);
            if (affected != 1)
                throw new InvalidOperationException("Legal Hold case version conflict.");
        }

        await InsertDecisionAsync(postgres, hold.Id, additions[0], cancellationToken);
    }

    public async ValueTask<IReadOnlyList<OrganizationLegalHoldCase>> ReadByResourceAsync(
        OrganizationResourceReference resource,
        IOrganizationTransaction transaction,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(resource);
        var postgres = PostgresOrganizationTransactionGuard.Require(transaction);
        await PostgresOrganizationLocks.AcquireHoldResourceAsync(
            postgres, resource, shared: true, cancellationToken);

        var headers = await ReadHeadersAsync(
            postgres.Connection,
            postgres.Transaction,
            $"{CaseColumns} WHERE resource_kind = @resource_kind AND resource_id = @resource_id ORDER BY hold_id;",
            command => AddResourceParameters(command, resource),
            cancellationToken);

        if (headers.Count == 0)
            return Array.Empty<OrganizationLegalHoldCase>();

        var decisions = await ReadDecisionsAsync(
            postgres.Connection,
            postgres.Transaction,
            headers.Select(x => x.HoldId).ToArray(),
            cancellationToken);

        return headers.Select(header =>
            CreateCase(header, decisions.TryGetValue(header.HoldId, out var rows) ? rows : [])).ToArray();
    }

    public async ValueTask<OrganizationLegalHoldIdempotencyRecord?> FindAsync(
        OrganizationResourceReference resource,
        string idempotencyKey,
        IOrganizationTransaction transaction,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(resource);
        if (string.IsNullOrWhiteSpace(idempotencyKey))
            throw new ArgumentException("Idempotency key is required.", nameof(idempotencyKey));

        var postgres = PostgresOrganizationTransactionGuard.Require(transaction);
        await PostgresOrganizationLocks.AcquireHoldResourceAsync(
            postgres, resource, shared: false, cancellationToken);

        await using var command = new NpgsqlCommand("""
            SELECT command_fingerprint_sha256, result_id
              FROM organization.legal_hold_idempotency
             WHERE resource_kind = @resource_kind
               AND resource_id = @resource_id
               AND idempotency_key = @idempotency_key;
            """, postgres.Connection, postgres.Transaction);
        AddResourceParameters(command, resource);
        command.Parameters.AddWithValue("idempotency_key", idempotencyKey);

        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        return await reader.ReadAsync(cancellationToken)
            ? new OrganizationLegalHoldIdempotencyRecord(reader.GetString(0), reader.GetGuid(1))
            : null;
    }

    public async ValueTask RecordAsync(
        OrganizationResourceReference resource,
        string idempotencyKey,
        string fingerprint,
        Guid resultId,
        IOrganizationTransaction transaction,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(resource);
        if (string.IsNullOrWhiteSpace(idempotencyKey))
            throw new ArgumentException("Idempotency key is required.", nameof(idempotencyKey));
        if (!IsSha256(fingerprint))
            throw new ArgumentException("Command fingerprint must be lowercase SHA-256 hex.", nameof(fingerprint));
        if (resultId == Guid.Empty)
            throw new ArgumentException("Idempotency result ID is required.", nameof(resultId));

        var postgres = PostgresOrganizationTransactionGuard.Require(transaction);
        await PostgresOrganizationLocks.AcquireHoldResourceAsync(
            postgres, resource, shared: false, cancellationToken);

        await using (var insert = new NpgsqlCommand("""
            INSERT INTO organization.legal_hold_idempotency
                (resource_kind, resource_id, idempotency_key, command_fingerprint_sha256, result_id, recorded_at_utc)
            VALUES
                (@resource_kind, @resource_id, @idempotency_key, @fingerprint, @result_id, @recorded_at)
            ON CONFLICT (resource_kind, resource_id, idempotency_key) DO NOTHING;
            """, postgres.Connection, postgres.Transaction))
        {
            AddResourceParameters(insert, resource);
            insert.Parameters.AddWithValue("idempotency_key", idempotencyKey);
            insert.Parameters.AddWithValue("fingerprint", fingerprint);
            insert.Parameters.AddWithValue("result_id", resultId);
            insert.Parameters.AddWithValue("recorded_at", DateTimeOffset.UtcNow);
            if (await insert.ExecuteNonQueryAsync(cancellationToken) == 1)
                return;
        }

        await using var select = new NpgsqlCommand("""
            SELECT command_fingerprint_sha256, result_id
              FROM organization.legal_hold_idempotency
             WHERE resource_kind = @resource_kind
               AND resource_id = @resource_id
               AND idempotency_key = @idempotency_key;
            """, postgres.Connection, postgres.Transaction);
        AddResourceParameters(select, resource);
        select.Parameters.AddWithValue("idempotency_key", idempotencyKey);

        await using var reader = await select.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken)
            || !StringComparer.Ordinal.Equals(reader.GetString(0), fingerprint)
            || reader.GetGuid(1) != resultId)
            throw new InvalidOperationException("Legal Hold idempotency key was reused with a different command or result.");
    }

    public async ValueTask<OrganizationLegalHoldCoverageEvidence?> ReadAsync(
        OrganizationResourceReference resource,
        IOrganizationTransaction transaction,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(resource);
        var postgres = PostgresOrganizationTransactionGuard.Require(transaction);
        await PostgresOrganizationLocks.AcquireHoldResourceAsync(
            postgres, resource, shared: true, cancellationToken);

        await using var command = new NpgsqlCommand("""
            SELECT verified_surfaces, policy_version, verified_at_utc
              FROM organization.legal_hold_coverage_evidence
             WHERE resource_kind = @resource_kind
               AND resource_id = @resource_id
             ORDER BY coverage_version DESC
             LIMIT 1;
            """, postgres.Connection, postgres.Transaction);
        AddResourceParameters(command, resource);

        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        return await reader.ReadAsync(cancellationToken)
            ? new OrganizationLegalHoldCoverageEvidence(
                resource,
                (OrganizationLegalHoldSurface)reader.GetInt32(0),
                reader.GetString(1),
                reader.GetFieldValue<DateTimeOffset>(2))
            : null;
    }

    public ValueTask<OrganizationLegalHoldEvaluation> EvaluateAsync(
        OrganizationResourceReference resource,
        IOrganizationTransaction transaction,
        CancellationToken cancellationToken) =>
        _policy.EvaluateAsync(resource, transaction, cancellationToken);

    private static void AddCaseParameters(NpgsqlCommand command, OrganizationLegalHoldCase hold)
    {
        command.Parameters.AddWithValue("hold_id", hold.Id);
        command.Parameters.AddWithValue("resource_kind", (short)hold.Resource.Kind);
        command.Parameters.AddWithValue("resource_id", hold.Resource.Id);
        command.Parameters.AddWithValue("requested_by", hold.RequestedBy.Value);
        command.Parameters.AddWithValue("reason", hold.Reason);
        command.Parameters.AddWithValue("request_evidence", hold.RequestEvidenceReference);
        command.Parameters.AddWithValue("idempotency_key", hold.IdempotencyKey);
        command.Parameters.AddWithValue("requested_at", hold.RequestedAtUtc);
        command.Parameters.AddWithValue("state", (short)hold.State);
        command.Parameters.AddWithValue("case_version", hold.Version);
    }

    private static async ValueTask InsertDecisionAsync(
        IPostgresOrganizationTransaction postgres,
        Guid holdId,
        OrganizationLegalHoldDecision decision,
        CancellationToken cancellationToken)
    {
        var evidence = decision.AuthorityEvidence;
        await using var command = new NpgsqlCommand("""
            INSERT INTO organization.legal_hold_decisions
                (decision_id, hold_id, from_state, to_state, actor_account_id, approver_account_id,
                 reason, evidence_reference, occurred_at_utc, case_version, authority_code,
                 authority_decision_reference, authority_evidence_sha256,
                 authority_verified_by_account_id, authority_verified_at_utc)
            VALUES
                (@decision_id, @hold_id, @from_state, @to_state, @actor, @approver,
                 @reason, @evidence_reference, @occurred_at, @case_version, @authority_code,
                 @authority_reference, @authority_sha, @verified_by, @verified_at);
            """, postgres.Connection, postgres.Transaction);

        command.Parameters.AddWithValue("decision_id", decision.DecisionId);
        command.Parameters.AddWithValue("hold_id", holdId);
        command.Parameters.AddWithValue("from_state", (short)decision.FromState);
        command.Parameters.AddWithValue("to_state", (short)decision.ToState);
        command.Parameters.AddWithValue("actor", decision.Actor.Value);
        command.Parameters.Add("approver", NpgsqlDbType.Uuid).Value =
            decision.Approver.HasValue ? decision.Approver.Value.Value : DBNull.Value;
        command.Parameters.AddWithValue("reason", decision.Reason);
        command.Parameters.AddWithValue("evidence_reference", decision.EvidenceReference);
        command.Parameters.AddWithValue("occurred_at", decision.OccurredAtUtc);
        command.Parameters.AddWithValue("case_version", decision.CaseVersion);
        command.Parameters.Add("authority_code", NpgsqlDbType.Text).Value =
            evidence is null ? DBNull.Value : evidence.AuthorityCode;
        command.Parameters.Add("authority_reference", NpgsqlDbType.Text).Value =
            evidence is null ? DBNull.Value : evidence.DecisionReference;
        command.Parameters.Add("authority_sha", NpgsqlDbType.Text).Value =
            evidence is null ? DBNull.Value : evidence.EvidenceSha256;
        command.Parameters.Add("verified_by", NpgsqlDbType.Uuid).Value =
            evidence is null ? DBNull.Value : evidence.VerifiedBy.Value;
        command.Parameters.Add("verified_at", NpgsqlDbType.TimestampTz).Value =
            evidence is null ? DBNull.Value : evidence.VerifiedAtUtc;

        await command.ExecuteNonQueryAsync(cancellationToken);
    }

    private static async ValueTask<List<HoldHeader>> ReadHeadersAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction? transaction,
        string sql,
        Action<NpgsqlCommand> configure,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand(sql, connection, transaction);
        configure(command);

        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        var rows = new List<HoldHeader>();
        while (await reader.ReadAsync(cancellationToken))
        {
            rows.Add(new HoldHeader(
                reader.GetGuid(0),
                reader.GetInt16(1),
                reader.GetGuid(2),
                reader.GetGuid(3),
                reader.GetString(4),
                reader.GetString(5),
                reader.GetString(6),
                reader.GetFieldValue<DateTimeOffset>(7),
                reader.GetInt16(8),
                reader.GetInt64(9)));
        }
        return rows;
    }

    private static async ValueTask<Dictionary<Guid, List<OrganizationLegalHoldDecision>>> ReadDecisionsAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction? transaction,
        Guid[] holdIds,
        CancellationToken cancellationToken)
    {
        var result = new Dictionary<Guid, List<OrganizationLegalHoldDecision>>();
        if (holdIds.Length == 0)
            return result;

        await using var command = new NpgsqlCommand(
            $"{DecisionColumns} WHERE hold_id = ANY(@hold_ids) ORDER BY hold_id, case_version;",
            connection, transaction);
        command.Parameters.AddWithValue("hold_ids", holdIds);

        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        while (await reader.ReadAsync(cancellationToken))
        {
            var holdId = reader.GetGuid(1);
            if (!result.TryGetValue(holdId, out var list))
                result[holdId] = list = [];

            var authorityCode = reader.IsDBNull(10) ? null : reader.GetString(10);
            var authorityReference = reader.IsDBNull(11) ? null : reader.GetString(11);
            var authoritySha = reader.IsDBNull(12) ? null : reader.GetString(12);
            var verifiedBy = reader.IsDBNull(13) ? (Guid?)null : reader.GetGuid(13);
            var verifiedAt = reader.IsDBNull(14) ? (DateTimeOffset?)null : reader.GetFieldValue<DateTimeOffset>(14);

            var hasAnyAuthority = authorityCode is not null || authorityReference is not null
                || authoritySha is not null || verifiedBy.HasValue || verifiedAt.HasValue;
            OrganizationLegalHoldAuthorityEvidence? authority = null;
            if (hasAnyAuthority)
            {
                if (authorityCode is null || authorityReference is null || authoritySha is null
                    || !verifiedBy.HasValue || !verifiedAt.HasValue)
                    throw new InvalidOperationException("Persisted Legal Hold authority evidence is incomplete.");

                authority = new OrganizationLegalHoldAuthorityEvidence(
                    authorityCode,
                    authorityReference,
                    authoritySha,
                    AccountReference.From(verifiedBy.Value),
                    verifiedAt.Value);
            }

            list.Add(new OrganizationLegalHoldDecision(
                reader.GetGuid(0),
                (OrganizationLegalHoldCaseState)reader.GetInt16(2),
                (OrganizationLegalHoldCaseState)reader.GetInt16(3),
                AccountReference.From(reader.GetGuid(4)),
                reader.IsDBNull(5) ? null : AccountReference.From(reader.GetGuid(5)),
                reader.GetString(6),
                reader.GetString(7),
                reader.GetFieldValue<DateTimeOffset>(8),
                reader.GetInt64(9),
                authority));
        }
        return result;
    }

    private static OrganizationLegalHoldCase CreateCase(
        HoldHeader header,
        IReadOnlyCollection<OrganizationLegalHoldDecision> decisions) =>
        OrganizationLegalHoldCase.Rehydrate(
            header.HoldId,
            new OrganizationResourceReference((OrganizationResourceKind)header.ResourceKind, header.ResourceId),
            AccountReference.From(header.RequestedByAccountId),
            header.Reason,
            header.RequestEvidenceReference,
            header.IdempotencyKey,
            header.RequestedAtUtc,
            (OrganizationLegalHoldCaseState)header.State,
            header.CaseVersion,
            decisions);

    private static void AddResourceParameters(NpgsqlCommand command, OrganizationResourceReference resource)
    {
        command.Parameters.AddWithValue("resource_kind", (short)resource.Kind);
        command.Parameters.AddWithValue("resource_id", resource.Id);
    }

    private static bool IsSha256(string value) =>
        value.Length == 64 && value.All(c => c is >= '0' and <= '9' or >= 'a' and <= 'f');

    private sealed record HoldHeader(
        Guid HoldId,
        short ResourceKind,
        Guid ResourceId,
        Guid RequestedByAccountId,
        string Reason,
        string RequestEvidenceReference,
        string IdempotencyKey,
        DateTimeOffset RequestedAtUtc,
        short State,
        long CaseVersion);
}
