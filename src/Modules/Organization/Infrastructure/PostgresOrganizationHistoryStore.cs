using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using MDGsm.Organization.Application;
using MDGsm.Organization.Domain;
using Npgsql;
using NpgsqlTypes;

namespace MDGsm.Organization.Infrastructure;

/// <summary>
/// PostgreSQL implementation of the append-only Organization history ports.
/// Writes use the exact caller transaction; immutable reads use a short-lived
/// connection and deterministic aggregate-version paging.
/// </summary>
public sealed class PostgresOrganizationHistoryStore(NpgsqlDataSource dataSource)
    : IOrganizationHistoryWriter, IOrganizationHistoryReader
{
    private const string InsertHeaderSql = """
        INSERT INTO organization.relationship_history
            (event_id, resource_kind, resource_id, actor_account_id, subject_account_id,
             approver_account_id, approval_mode, operation_code, reason, occurred_at_utc,
             effective_at_utc, aggregate_version, idempotency_key, correlation_id)
        VALUES
            (@event_id, @resource_kind, @resource_id, @actor, @subject, @approver,
             @approval_mode, @operation_code, @reason, @occurred_at, @effective_at,
             @aggregate_version, @idempotency_key, @correlation_id)
        ON CONFLICT ON CONSTRAINT uq_organization_history_resource_idempotency DO NOTHING
        RETURNING event_id;
        """;

    private const string SelectHeaderColumns = """
        SELECT event_id, actor_account_id, subject_account_id, approver_account_id,
               approval_mode, resource_kind, resource_id, operation_code, reason,
               occurred_at_utc, effective_at_utc, aggregate_version, idempotency_key,
               correlation_id
          FROM organization.relationship_history
        """;

    public async ValueTask AppendAsync(
        OrganizationHistoryRecord record,
        IOrganizationTransaction transaction,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(record);
        var postgres = PostgresOrganizationTransactionGuard.Require(transaction);
        await PostgresOrganizationLocks.AcquireHistoryIdempotencyAsync(
            postgres, record.Resource, record.IdempotencyKey, cancellationToken);

        var prior = await ReadExistingByIdempotencyAsync(
            postgres, record.Resource, record.IdempotencyKey, cancellationToken);
        if (prior is not null)
        {
            if (StringComparer.Ordinal.Equals(Fingerprint(prior), Fingerprint(record)))
                return;
            throw new InvalidOperationException("Organization history idempotency key was already used for a different transition.");
        }

        await using var insert = new NpgsqlCommand(InsertHeaderSql, postgres.Connection, postgres.Transaction);
        AddHeaderParameters(insert, record);
        var inserted = await insert.ExecuteScalarAsync(cancellationToken);
        if (inserted is null || inserted is DBNull)
        {
            var competing = await ReadExistingByIdempotencyAsync(
                postgres, record.Resource, record.IdempotencyKey, cancellationToken);
            if (competing is not null && StringComparer.Ordinal.Equals(Fingerprint(competing), Fingerprint(record)))
                return;
            throw new InvalidOperationException("Organization history idempotency key was already used for a different transition.");
        }

        foreach (var change in record.Changes.OrderBy(x => x.Field))
        {
            await using var child = new NpgsqlCommand("""
                INSERT INTO organization.relationship_history_changes
                    (event_id, field_code, before_value, after_value)
                VALUES (@event_id, @field_code, @before_value, @after_value);
                """, postgres.Connection, postgres.Transaction);
            child.Parameters.AddWithValue("event_id", record.EventId);
            child.Parameters.AddWithValue("field_code", (short)change.Field);
            child.Parameters.Add("before_value", NpgsqlDbType.Text).Value =
                change.BeforeValue is null ? DBNull.Value : change.BeforeValue;
            child.Parameters.Add("after_value", NpgsqlDbType.Text).Value =
                change.AfterValue is null ? DBNull.Value : change.AfterValue;
            await child.ExecuteNonQueryAsync(cancellationToken);
        }
    }

    public async ValueTask<IReadOnlyList<OrganizationHistoryRecord>> ReadByResourceAsync(
        OrganizationResourceReference resource,
        long? beforeAggregateVersion,
        int pageSize,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(resource);
        if (beforeAggregateVersion is <= 0)
            throw new ArgumentOutOfRangeException(nameof(beforeAggregateVersion));
        if (pageSize is < 1 or > 500)
            throw new ArgumentOutOfRangeException(nameof(pageSize));

        await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
        var headers = await ReadHeadersAsync(connection, null, $"""
            {SelectHeaderColumns}
             WHERE resource_kind = @resource_kind
               AND resource_id = @resource_id
               AND (@before_version IS NULL OR aggregate_version < @before_version)
             ORDER BY aggregate_version DESC, event_id DESC
             LIMIT @page_size;
            """, command =>
        {
            command.Parameters.AddWithValue("resource_kind", (short)resource.Kind);
            command.Parameters.AddWithValue("resource_id", resource.Id);
            command.Parameters.Add("before_version", NpgsqlDbType.Bigint).Value =
                beforeAggregateVersion.HasValue ? beforeAggregateVersion.Value : DBNull.Value;
            command.Parameters.AddWithValue("page_size", pageSize);
        }, cancellationToken);

        if (headers.Count == 0)
            return Array.Empty<OrganizationHistoryRecord>();

        var changes = await ReadChangesAsync(
            connection, null, headers.Select(x => x.EventId).ToArray(), cancellationToken);

        return headers.Select(header => CreateRecord(
            header,
            changes.TryGetValue(header.EventId, out var values)
                ? values
                : Array.Empty<OrganizationHistoryChange>()))
            .ToArray();
    }

    private static void AddHeaderParameters(NpgsqlCommand command, OrganizationHistoryRecord record)
    {
        command.Parameters.AddWithValue("event_id", record.EventId);
        command.Parameters.AddWithValue("resource_kind", (short)record.Resource.Kind);
        command.Parameters.AddWithValue("resource_id", record.Resource.Id);
        command.Parameters.AddWithValue("actor", record.Actor.Value);
        command.Parameters.Add("subject", NpgsqlDbType.Uuid).Value =
            record.Subject.HasValue ? record.Subject.Value.Value : DBNull.Value;
        command.Parameters.Add("approver", NpgsqlDbType.Uuid).Value =
            record.Approver.HasValue ? record.Approver.Value.Value : DBNull.Value;
        command.Parameters.AddWithValue("approval_mode", (short)record.ApprovalMode);
        command.Parameters.AddWithValue("operation_code", record.OperationCode);
        command.Parameters.AddWithValue("reason", record.Reason);
        command.Parameters.AddWithValue("occurred_at", record.OccurredAtUtc);
        command.Parameters.AddWithValue("effective_at", record.EffectiveAtUtc);
        command.Parameters.AddWithValue("aggregate_version", record.AggregateVersion);
        command.Parameters.AddWithValue("idempotency_key", record.IdempotencyKey);
        command.Parameters.AddWithValue("correlation_id", record.CorrelationId);
    }

    private static async ValueTask<OrganizationHistoryRecord?> ReadExistingByIdempotencyAsync(
        IPostgresOrganizationTransaction transaction,
        OrganizationResourceReference resource,
        string idempotencyKey,
        CancellationToken cancellationToken)
    {
        var headers = await ReadHeadersAsync(
            transaction.Connection,
            transaction.Transaction,
            $"""
            {SelectHeaderColumns}
             WHERE resource_kind = @resource_kind
               AND resource_id = @resource_id
               AND idempotency_key = @idempotency_key
             LIMIT 1;
            """,
            command =>
            {
                command.Parameters.AddWithValue("resource_kind", (short)resource.Kind);
                command.Parameters.AddWithValue("resource_id", resource.Id);
                command.Parameters.AddWithValue("idempotency_key", idempotencyKey);
            },
            cancellationToken);

        if (headers.Count == 0)
            return null;

        var changes = await ReadChangesAsync(
            transaction.Connection,
            transaction.Transaction,
            [headers[0].EventId],
            cancellationToken);
        return CreateRecord(
            headers[0],
            changes.TryGetValue(headers[0].EventId, out var values)
                ? values
                : Array.Empty<OrganizationHistoryChange>());
    }

    private static async ValueTask<List<HistoryHeader>> ReadHeadersAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction? transaction,
        string sql,
        Action<NpgsqlCommand> configure,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand(sql, connection, transaction);
        configure(command);
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        var rows = new List<HistoryHeader>();
        while (await reader.ReadAsync(cancellationToken))
        {
            rows.Add(new HistoryHeader(
                reader.GetGuid(0),
                reader.GetGuid(1),
                reader.IsDBNull(2) ? null : reader.GetGuid(2),
                reader.IsDBNull(3) ? null : reader.GetGuid(3),
                reader.GetInt16(4),
                reader.GetInt16(5),
                reader.GetGuid(6),
                reader.GetString(7),
                reader.GetString(8),
                reader.GetFieldValue<DateTimeOffset>(9),
                reader.GetFieldValue<DateTimeOffset>(10),
                reader.GetInt64(11),
                reader.GetString(12),
                reader.GetGuid(13)));
        }
        return rows;
    }

    private static async ValueTask<Dictionary<Guid, List<OrganizationHistoryChange>>> ReadChangesAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction? transaction,
        Guid[] eventIds,
        CancellationToken cancellationToken)
    {
        var result = new Dictionary<Guid, List<OrganizationHistoryChange>>();
        if (eventIds.Length == 0)
            return result;

        await using var command = new NpgsqlCommand("""
            SELECT event_id, field_code, before_value, after_value
              FROM organization.relationship_history_changes
             WHERE event_id = ANY(@event_ids)
             ORDER BY event_id, field_code;
            """, connection, transaction);
        command.Parameters.AddWithValue("event_ids", eventIds);

        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        while (await reader.ReadAsync(cancellationToken))
        {
            var id = reader.GetGuid(0);
            if (!result.TryGetValue(id, out var values))
                result[id] = values = [];

            values.Add(OrganizationHistoryChange.Create(
                (OrganizationHistoryField)reader.GetInt16(1),
                reader.IsDBNull(2) ? null : reader.GetString(2),
                reader.IsDBNull(3) ? null : reader.GetString(3)));
        }
        return result;
    }

    private static OrganizationHistoryRecord CreateRecord(
        HistoryHeader header,
        IReadOnlyCollection<OrganizationHistoryChange> changes) =>
        OrganizationHistoryRecord.Create(
            header.EventId,
            AccountReference.From(header.ActorAccountId),
            header.SubjectAccountId.HasValue ? AccountReference.From(header.SubjectAccountId.Value) : null,
            header.ApproverAccountId.HasValue ? AccountReference.From(header.ApproverAccountId.Value) : null,
            (OrganizationHistoryApprovalMode)header.ApprovalMode,
            new OrganizationResourceReference((OrganizationResourceKind)header.ResourceKind, header.ResourceId),
            header.OperationCode,
            header.Reason,
            header.OccurredAtUtc,
            header.EffectiveAtUtc,
            header.AggregateVersion,
            header.IdempotencyKey,
            header.CorrelationId,
            changes);

    private static string Fingerprint(OrganizationHistoryRecord record)
    {
        var canonical = JsonSerializer.Serialize(new
        {
            record.EventId,
            actor = record.Actor.Value,
            subject = record.Subject?.Value,
            approver = record.Approver?.Value,
            approvalMode = (short)record.ApprovalMode,
            resourceKind = (short)record.Resource.Kind,
            resourceId = record.Resource.Id,
            record.OperationCode,
            record.Reason,
            occurredAtUtc = ToPostgresPrecision(record.OccurredAtUtc),
            effectiveAtUtc = ToPostgresPrecision(record.EffectiveAtUtc),
            record.AggregateVersion,
            record.IdempotencyKey,
            record.CorrelationId,
            changes = record.Changes.OrderBy(x => x.Field).Select(x => new
            {
                field = (short)x.Field,
                x.BeforeValue,
                x.AfterValue
            }).ToArray()
        });
        return Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(canonical)));
    }

    // PostgreSQL timestamptz stores microseconds. Normalize before hashing so a
    // value read back from PostgreSQL has the same canonical representation.
    private static DateTimeOffset ToPostgresPrecision(DateTimeOffset value)
    {
        var utcTicks = value.UtcDateTime.Ticks;
        return new DateTimeOffset(utcTicks - utcTicks % 10, TimeSpan.Zero);
    }

    private sealed record HistoryHeader(
        Guid EventId,
        Guid ActorAccountId,
        Guid? SubjectAccountId,
        Guid? ApproverAccountId,
        short ApprovalMode,
        short ResourceKind,
        Guid ResourceId,
        string OperationCode,
        string Reason,
        DateTimeOffset OccurredAtUtc,
        DateTimeOffset EffectiveAtUtc,
        long AggregateVersion,
        string IdempotencyKey,
        Guid CorrelationId);
}
