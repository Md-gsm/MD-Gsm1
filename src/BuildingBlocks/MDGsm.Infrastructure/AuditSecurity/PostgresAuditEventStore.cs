using System.Data;
using System.Security.Cryptography;
using System.Text.Json;
using MDGsm.AuditSecurity.Application;
using MDGsm.AuditSecurity.Domain;
using MDGsm.AuditSecurity.Contracts;
using Npgsql;
using NpgsqlTypes;

namespace MDGsm.Infrastructure.AuditSecurity;

/// <summary>
/// PostgreSQL implementation of the AuditSecurity append/read port.
/// The configured schema must already exist. This adapter never creates schemas, roles or grants.
/// </summary>
public sealed class PostgresAuditEventStore : IAuditEventStore
{
    private const string EventColumns = """
        event_id, audit_stream_id, schema_version, canonicalization_version,
        hash_algorithm_code, event_type_code, occurred_at_utc, actor_type_code, actor_id,
        subject_type_code, subject_id, source_module_code, source_event_id, correlation_id,
        causation_id, outcome_code, metadata_json::text, stream_sequence, recorded_at_utc,
        intent_digest, previous_event_hash, canonical_payload, event_hash
        """;

    private readonly NpgsqlDataSource _dataSource;
    private readonly string _schema;
    private readonly string? _loginName;
    private readonly string? _aclRoleName;

    public PostgresAuditEventStore(
        NpgsqlDataSource dataSource,
        string schemaName = "audit_security",
        string? loginName = null,
        string? aclRoleName = null)
    {
        _dataSource = dataSource ?? throw new ArgumentNullException(nameof(dataSource));
        _schema = QuoteSchema(schemaName);
        if (string.IsNullOrWhiteSpace(loginName) != string.IsNullOrWhiteSpace(aclRoleName))
            throw new ArgumentException("Ingestion LOGIN and ACL role must be supplied together.");
        _loginName = loginName is null ? null : ValidateRoleName(loginName, nameof(loginName));
        _aclRoleName = aclRoleName is null ? null : ValidateRoleName(aclRoleName, nameof(aclRoleName));
    }

    public async Task<IAuditAppendTransaction> BeginAppendTransactionAsync(
        Guid auditStreamId,
        CancellationToken cancellationToken)
    {
        if (auditStreamId == Guid.Empty)
            throw new ArgumentException("Audit stream ID is required.", nameof(auditStreamId));

        var connection = await OpenIngestionConnectionAsync(cancellationToken);
        NpgsqlTransaction? transaction = null;
        try
        {
            transaction = await connection.BeginTransactionAsync(IsolationLevel.ReadCommitted, cancellationToken);
            await using var ensure = new NpgsqlCommand($"""
                INSERT INTO {_schema}.stream_heads (audit_stream_id, last_sequence, head_hash)
                VALUES (@stream_id, 0, @genesis_hash)
                ON CONFLICT (audit_stream_id) DO NOTHING;
                """, connection, transaction);
            ensure.Parameters.AddWithValue("stream_id", auditStreamId);
            ensure.Parameters.AddWithValue("genesis_hash", AuditEventCanonicalizer.GenesisHash);
            await ensure.ExecuteNonQueryAsync(cancellationToken);
            return new AppendTransaction(connection, transaction, _schema, auditStreamId, _aclRoleName);
        }
        catch
        {
            if (transaction is not null)
                await transaction.DisposeAsync();
            await ResetIngestionRoleAndDisposeAsync(connection, cancellationToken);
            throw;
        }
    }

    public async Task<AuditStreamSnapshot> ReadSnapshotAsync(
        Guid auditStreamId,
        CancellationToken cancellationToken)
    {
        if (auditStreamId == Guid.Empty)
            throw new ArgumentException("Audit stream ID is required.", nameof(auditStreamId));

        await using var connection = await OpenIngestionConnectionAsync(cancellationToken);
        await using var transaction = await connection.BeginTransactionAsync(
            IsolationLevel.RepeatableRead, cancellationToken);

        AuditStreamHead head;
        await using (var readHead = new NpgsqlCommand($"""
            SELECT last_sequence, head_hash
            FROM {_schema}.stream_heads
            WHERE audit_stream_id=@stream_id;
            """, connection, transaction))
        {
            readHead.Parameters.AddWithValue("stream_id", auditStreamId);
            await using var reader = await readHead.ExecuteReaderAsync(cancellationToken);
            if (await reader.ReadAsync(cancellationToken))
                head = new AuditStreamHead(auditStreamId, reader.GetInt64(0), reader.GetFieldValue<byte[]>(1));
            else
                head = new AuditStreamHead(auditStreamId, 0, AuditEventCanonicalizer.GenesisHash);
        }

        var events = new List<AuditEventRecord>();
        await using (var readEvents = new NpgsqlCommand($"""
            SELECT {EventColumns}
            FROM {_schema}.events
            WHERE audit_stream_id=@stream_id
            ORDER BY stream_sequence;
            """, connection, transaction))
        {
            readEvents.Parameters.AddWithValue("stream_id", auditStreamId);
            await using var reader = await readEvents.ExecuteReaderAsync(cancellationToken);
            while (await reader.ReadAsync(cancellationToken))
                events.Add(ReadRecord(reader));
        }

        await transaction.CommitAsync(cancellationToken);
        if (_aclRoleName is not null)
            await ResetIngestionRoleAsync(connection, cancellationToken);
        return new AuditStreamSnapshot(head, events);
    }

    private async Task<NpgsqlConnection> OpenIngestionConnectionAsync(CancellationToken cancellationToken)
    {
        var connection = await _dataSource.OpenConnectionAsync(cancellationToken);
        if (_loginName is null || _aclRoleName is null)
            return connection;

        try
        {
            var initial = await ReadDatabaseIdentityAsync(connection, cancellationToken);
            if (!string.Equals(initial.SessionUser, _loginName, StringComparison.Ordinal)
                || !string.Equals(initial.CurrentUser, _loginName, StringComparison.Ordinal))
                throw new UnauthorizedAccessException(
                    "Audit ingestion connection pool returned an unexpected PostgreSQL identity or contaminated role state.");

            await using (var setRole = new NpgsqlCommand(
                $"SET ROLE {QuoteRole(_aclRoleName)};", connection))
            {
                await setRole.ExecuteNonQueryAsync(cancellationToken);
            }

            var active = await ReadDatabaseIdentityAsync(connection, cancellationToken);
            if (!string.Equals(active.SessionUser, _loginName, StringComparison.Ordinal)
                || !string.Equals(active.CurrentUser, _aclRoleName, StringComparison.Ordinal))
                throw new UnauthorizedAccessException(
                    "Audit ingestion PostgreSQL session_user/current_user did not match the approved SET ROLE boundary.");

            return connection;
        }
        catch
        {
            await connection.DisposeAsync();
            throw;
        }
    }

    private static async Task<(string SessionUser, string CurrentUser)> ReadDatabaseIdentityAsync(
        NpgsqlConnection connection,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("SELECT session_user, current_user;", connection);
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            throw new UnauthorizedAccessException("PostgreSQL did not return the active Audit ingestion identity.");
        return (reader.GetString(0), reader.GetString(1));
    }

    private static async Task ResetIngestionRoleAsync(
        NpgsqlConnection connection,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand("RESET ROLE;", connection);
        await command.ExecuteNonQueryAsync(cancellationToken);
        await using var verify = new NpgsqlCommand("SELECT session_user, current_user;", connection);
        await using var reader = await verify.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken)
            || !string.Equals(reader.GetString(0), reader.GetString(1), StringComparison.Ordinal))
            throw new UnauthorizedAccessException("Audit ingestion PostgreSQL role did not reset to its LOGIN identity.");
    }

    private async Task ResetIngestionRoleAndDisposeAsync(
        NpgsqlConnection connection,
        CancellationToken cancellationToken)
    {
        try
        {
            if (_aclRoleName is not null)
                await ResetIngestionRoleAsync(connection, cancellationToken);
        }
        catch
        {
            await connection.CloseAsync();
        }
        finally
        {
            await connection.DisposeAsync();
        }
    }

    private static string ValidateRoleName(string roleName, string parameterName)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(roleName);
        if (roleName.Length > 63 || roleName[0] is >= '0' and <= '9'
            || roleName.Any(character =>
                !(character is >= 'a' and <= 'z' or >= '0' and <= '9' or '_')))
            throw new ArgumentException("PostgreSQL role names must be canonical lowercase identifiers.", parameterName);
        return roleName;
    }

    private static string QuoteRole(string roleName) => "\"" + roleName + "\"";

    private static AuditEventRecord ReadRecord(NpgsqlDataReader reader)
    {
        var metadata = JsonSerializer.Deserialize<Dictionary<string, string>>(reader.GetString(16))
            ?? throw new InvalidOperationException("Stored audit metadata JSON is invalid.");
        var intent = new AuditEventIntent(
            reader.GetGuid(0), reader.GetGuid(1), reader.GetInt16(2), reader.GetInt16(3),
            reader.GetString(4), reader.GetString(5), reader.GetFieldValue<DateTimeOffset>(6),
            reader.GetString(7), reader.GetGuid(8),
            reader.IsDBNull(9) ? null : reader.GetString(9),
            reader.IsDBNull(10) ? null : reader.GetGuid(10),
            reader.GetString(11), reader.GetGuid(12), reader.GetGuid(13),
            reader.IsDBNull(14) ? null : reader.GetGuid(14), reader.GetString(15), metadata);
        return AuditEventRecord.Rehydrate(
            intent,
            reader.GetInt64(17),
            reader.GetFieldValue<DateTimeOffset>(18),
            reader.GetFieldValue<byte[]>(19),
            reader.GetFieldValue<byte[]>(20),
            reader.GetFieldValue<byte[]>(21),
            reader.GetFieldValue<byte[]>(22));
    }

    private static string QuoteSchema(string schemaName)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(schemaName);
        if (schemaName.Length > 63 || schemaName.Any(character =>
            !(character is >= 'a' and <= 'z' or >= '0' and <= '9' or '_'))
            || schemaName[0] is >= '0' and <= '9')
            throw new ArgumentException("Schema name must be a canonical lowercase PostgreSQL identifier.", nameof(schemaName));
        return "\"" + schemaName + "\"";
    }

    private sealed class AppendTransaction(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        string schema,
        Guid streamId,
        string? aclRoleName) : IAuditAppendTransaction
    {
        private AuditAppendState? _lockedState;
        private bool _eventInserted;
        private bool _eventFound;
        private bool _headAdvanced;
        private bool _acknowledgementPersisted;
        private bool _committed;
        private bool _disposed;

        public async Task<AuditAppendState> LockStreamHeadAsync(CancellationToken cancellationToken)
        {
            EnsureActive();
            if (_lockedState is not null)
                throw new InvalidOperationException("The audit stream head has already been locked.");

            long sequence;
            byte[] headHash;
            await using (var command = new NpgsqlCommand($"""
                SELECT last_sequence, head_hash
                FROM {schema}.stream_heads
                WHERE audit_stream_id=@stream_id
                FOR UPDATE;
                """, connection, transaction))
            {
                command.Parameters.AddWithValue("stream_id", streamId);
                await using var reader = await command.ExecuteReaderAsync(cancellationToken);
                if (!await reader.ReadAsync(cancellationToken))
                    throw new InvalidOperationException("The audit stream head row disappeared before it could be locked.");
                sequence = reader.GetInt64(0);
                headHash = reader.GetFieldValue<byte[]>(1);
            }

            await using var clock = new NpgsqlCommand("SELECT clock_timestamp();", connection, transaction);
            await using var clockReader = await clock.ExecuteReaderAsync(cancellationToken);
            if (!await clockReader.ReadAsync(cancellationToken))
                throw new InvalidOperationException("PostgreSQL did not return a database timestamp.");
            var databaseTime = clockReader.GetDateTime(0);
            if (databaseTime.Kind != DateTimeKind.Utc)
                throw new InvalidOperationException("PostgreSQL clock_timestamp() was not returned as UTC.");

            _lockedState = new AuditAppendState(
                new AuditStreamHead(streamId, sequence, headHash),
                AuditEventCanonicalizer.NormalizeTimestamp(new DateTimeOffset(databaseTime)));
            return _lockedState;
        }

        public async Task<AuditEventRecord?> FindByEventIdAsync(
            Guid eventId,
            CancellationToken cancellationToken)
        {
            EnsureLocked();
            if (eventId == Guid.Empty)
                throw new ArgumentException("EventId is required.", nameof(eventId));

            await using var command = new NpgsqlCommand($"""
                SELECT {EventColumns}
                FROM {schema}.events
                WHERE event_id=@event_id;
                """, connection, transaction);
            command.Parameters.AddWithValue("event_id", eventId);
            await using var reader = await command.ExecuteReaderAsync(cancellationToken);
            var found = await reader.ReadAsync(cancellationToken);
            _eventFound = found;
            return found ? ReadRecord(reader) : null;
        }

        public async Task InsertEventAsync(AuditEventRecord record, CancellationToken cancellationToken)
        {
            EnsureLocked();
            ArgumentNullException.ThrowIfNull(record);
            if (_eventInserted || record.Intent.AuditStreamId != streamId
                || record.Sequence != checked(_lockedState!.Head.LastSequence + 1)
                || record.RecordedAtUtc != _lockedState.DatabaseRecordedAtUtc
                || !AuditEventCanonicalizer.VerifyRecord(record))
                throw new InvalidOperationException("Audit event does not match the locked PostgreSQL append state.");

            await using var command = new NpgsqlCommand($"""
                INSERT INTO {schema}.events
                (
                    event_id,audit_stream_id,schema_version,canonicalization_version,
                    hash_algorithm_code,event_type_code,occurred_at_utc,actor_type_code,actor_id,
                    subject_type_code,subject_id,source_module_code,source_event_id,correlation_id,
                    causation_id,outcome_code,metadata_json,stream_sequence,recorded_at_utc,
                    intent_digest,previous_event_hash,canonical_payload,event_hash
                )
                VALUES
                (
                    @event_id,@stream_id,@schema_version,@canonicalization_version,
                    @hash_algorithm,@event_type,@occurred_at,@actor_type,@actor_id,
                    @subject_type,@subject_id,@source_module,@source_event,@correlation_id,
                    @causation_id,@outcome,@metadata_json,@sequence,@recorded_at,
                    @intent_digest,@previous_hash,@canonical_payload,@event_hash
                );
                """, connection, transaction);
            var intent = record.Intent;
            command.Parameters.AddWithValue("event_id", intent.EventId);
            command.Parameters.AddWithValue("stream_id", intent.AuditStreamId);
            command.Parameters.AddWithValue("schema_version", intent.SchemaVersion);
            command.Parameters.AddWithValue("canonicalization_version", intent.CanonicalizationVersion);
            command.Parameters.AddWithValue("hash_algorithm", intent.HashAlgorithmCode);
            command.Parameters.AddWithValue("event_type", intent.EventTypeCode);
            command.Parameters.AddWithValue("occurred_at", intent.OccurredAtUtc);
            command.Parameters.AddWithValue("actor_type", intent.ActorTypeCode);
            command.Parameters.AddWithValue("actor_id", intent.ActorId);
            command.Parameters.AddWithValue("subject_type", (object?)intent.SubjectTypeCode ?? DBNull.Value);
            command.Parameters.AddWithValue("subject_id", (object?)intent.SubjectId ?? DBNull.Value);
            command.Parameters.AddWithValue("source_module", intent.SourceModuleCode);
            command.Parameters.AddWithValue("source_event", intent.SourceEventId);
            command.Parameters.AddWithValue("correlation_id", intent.CorrelationId);
            command.Parameters.AddWithValue("causation_id", (object?)intent.CausationId ?? DBNull.Value);
            command.Parameters.AddWithValue("outcome", intent.OutcomeCode);
            command.Parameters.Add(new NpgsqlParameter("metadata_json", NpgsqlDbType.Jsonb)
            {
                Value = JsonSerializer.Serialize(intent.Metadata)
            });
            command.Parameters.AddWithValue("sequence", record.Sequence);
            command.Parameters.AddWithValue("recorded_at", record.RecordedAtUtc);
            command.Parameters.AddWithValue("intent_digest", record.IntentDigest.ToArray());
            command.Parameters.AddWithValue("previous_hash", record.PreviousEventHash.ToArray());
            command.Parameters.AddWithValue("canonical_payload", record.CanonicalPayload.ToArray());
            command.Parameters.AddWithValue("event_hash", record.EventHash.ToArray());
            await command.ExecuteNonQueryAsync(cancellationToken);
            _eventInserted = true;
        }

        public async Task AdvanceStreamHeadAsync(
            Guid auditStreamId,
            long newSequence,
            ReadOnlyMemory<byte> newHeadHash,
            CancellationToken cancellationToken)
        {
            EnsureLocked();
            if (!_eventInserted || _headAdvanced || auditStreamId != streamId
                || newSequence != checked(_lockedState!.Head.LastSequence + 1)
                || newHeadHash.Length != 32)
                throw new InvalidOperationException("Audit stream head advancement does not match the inserted event.");

            await using var command = new NpgsqlCommand($"""
                UPDATE {schema}.stream_heads
                SET last_sequence=@new_sequence, head_hash=@new_head_hash, updated_at_utc=clock_timestamp()
                WHERE audit_stream_id=@stream_id AND last_sequence=@old_sequence;
                """, connection, transaction);
            command.Parameters.AddWithValue("new_sequence", newSequence);
            command.Parameters.AddWithValue("new_head_hash", newHeadHash.ToArray());
            command.Parameters.AddWithValue("stream_id", streamId);
            command.Parameters.AddWithValue("old_sequence", _lockedState.Head.LastSequence);
            var changed = await command.ExecuteNonQueryAsync(cancellationToken);
            if (changed != 1)
                throw new InvalidOperationException("Audit stream head compare-and-swap failed.");
            _headAdvanced = true;
        }

        public async Task PersistAcknowledgementAsync(
            AuditAppendReceipt receipt,
            CancellationToken cancellationToken)
        {
            EnsureLocked();
            ArgumentNullException.ThrowIfNull(receipt);
            if (_acknowledgementPersisted)
                throw new InvalidOperationException("A durable acknowledgement has already been persisted in this transaction.");
            if (receipt.EventId == Guid.Empty || receipt.AuditStreamId != streamId || receipt.Sequence < 1
                || !string.Equals(receipt.ContractVersion, ModuleContractVersion.Current, StringComparison.Ordinal))
                throw new ArgumentException("The acknowledgement does not match the active AuditSecurity contract or stream.", nameof(receipt));

            byte[] digest;
            byte[] eventHash;
            try
            {
                digest = Convert.FromHexString(receipt.IntentDigestHex);
                eventHash = Convert.FromHexString(receipt.EventHashHex);
            }
            catch (FormatException exception)
            {
                throw new ArgumentException("The acknowledgement digest or event hash is malformed.", nameof(receipt), exception);
            }
            if (digest.Length != 32 || eventHash.Length != 32)
                throw new ArgumentException("The acknowledgement digest and event hash must be SHA-256 values.", nameof(receipt));

            await using (var insert = new NpgsqlCommand($"""
                INSERT INTO {schema}.acknowledgements
                (
                    event_id,audit_stream_id,stream_sequence,contract_version,
                    intent_digest,event_hash
                )
                SELECT e.event_id,e.audit_stream_id,e.stream_sequence,@contract_version,
                       @intent_digest,@event_hash
                FROM {schema}.events e
                WHERE e.event_id=@event_id
                  AND e.audit_stream_id=@stream_id
                  AND e.stream_sequence=@sequence
                  AND e.intent_digest=@intent_digest
                  AND e.event_hash=@event_hash
                ON CONFLICT (event_id) DO NOTHING;
                """, connection, transaction))
            {
                insert.Parameters.AddWithValue("event_id", receipt.EventId);
                insert.Parameters.AddWithValue("stream_id", receipt.AuditStreamId);
                insert.Parameters.AddWithValue("sequence", receipt.Sequence);
                insert.Parameters.AddWithValue("contract_version", receipt.ContractVersion);
                insert.Parameters.AddWithValue("intent_digest", digest);
                insert.Parameters.AddWithValue("event_hash", eventHash);
                await insert.ExecuteNonQueryAsync(cancellationToken);
            }

            await using (var verify = new NpgsqlCommand($"""
                SELECT audit_stream_id,stream_sequence,contract_version,intent_digest,event_hash
                FROM {schema}.acknowledgements
                WHERE event_id=@event_id;
                """, connection, transaction))
            {
                verify.Parameters.AddWithValue("event_id", receipt.EventId);
                await using var reader = await verify.ExecuteReaderAsync(cancellationToken);
                if (!await reader.ReadAsync(cancellationToken)
                    || reader.GetGuid(0) != receipt.AuditStreamId
                    || reader.GetInt64(1) != receipt.Sequence
                    || !string.Equals(reader.GetString(2), receipt.ContractVersion, StringComparison.Ordinal)
                    || !CryptographicOperations.FixedTimeEquals(reader.GetFieldValue<byte[]>(3), digest)
                    || !CryptographicOperations.FixedTimeEquals(reader.GetFieldValue<byte[]>(4), eventHash))
                    throw new InvalidOperationException(
                        "The central durable acknowledgement is missing or conflicts with the committed event.");
            }

            _acknowledgementPersisted = true;
        }

        public async Task CommitAsync(CancellationToken cancellationToken)
        {
            EnsureLocked();
            var isNewAppend = _eventInserted && _headAdvanced;
            var isVerifiedReplay = _eventFound && !_eventInserted && !_headAdvanced;
            if ((!isNewAppend && !isVerifiedReplay) || !_acknowledgementPersisted)
                throw new InvalidOperationException(
                    "An append transaction can commit only after a new event/head or verified replay and its durable acknowledgement.");
            await transaction.CommitAsync(cancellationToken);
            _committed = true;
        }

        public async ValueTask DisposeAsync()
        {
            if (_disposed)
                return;
            _disposed = true;
            await transaction.DisposeAsync();
            if (aclRoleName is not null)
            {
                try
                {
                    await ResetIngestionRoleAsync(connection, CancellationToken.None);
                }
                catch
                {
                    await connection.CloseAsync();
                }
            }
            await connection.DisposeAsync();
        }

        private void EnsureActive()
        {
            if (_disposed || _committed)
                throw new ObjectDisposedException(nameof(AppendTransaction));
        }

        private void EnsureLocked()
        {
            EnsureActive();
            if (_lockedState is null)
                throw new InvalidOperationException("The stream head must be locked before this operation.");
        }
    }
}
