using System.Data;
using System.Data.Common;
using System.Text.Json;
using System.Text.Json.Nodes;
using MDGsm.Accounting.Application;
using MDGsm.Accounting.Contracts;
using Npgsql;
using NpgsqlTypes;

namespace MDGsm.Accounting.Infrastructure;

/// <summary>
/// Executes only Accounting-owned SECURITY DEFINER commands. It never writes Journal,
/// JournalLine, account authorization, receipt or history tables directly.
/// </summary>
public sealed class PostgresManualJournalPersistenceStore : IManualJournalPersistenceStore
{
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web);
    
    public async Task<ManualJournalCommandResponse> CreateAsync(
        DbConnection connection, DbTransaction transaction, ManualJournalActor actor,
        ManualJournalCreatePersistenceRequest request, CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(request);
        await using var command = CreateCommand(connection, transaction, """
            SELECT outcome,journal_id,version,receipt_id
              FROM accounting.create_manual_journal(
                @actor,@session,@credential,@command,@journal,@idempotency,@digest,
                @organization,@period,@journal_date,@journal_kind,@parent,
                @document_reference,@memo,@reason);
            """);
        AddActor(command, actor);
        Add(command,"command",NpgsqlDbType.Uuid,request.CommandId);
        Add(command,"journal",NpgsqlDbType.Uuid,request.JournalId);
        Add(command,"idempotency",NpgsqlDbType.Text,request.IdempotencyKey);
        Add(command,"digest",NpgsqlDbType.Text,request.RequestSha256);
        Add(command,"organization",NpgsqlDbType.Uuid,request.OrganizationId);
        Add(command,"period",NpgsqlDbType.Uuid,request.FiscalPeriodId);
        Add(command,"journal_date",NpgsqlDbType.Date,request.JournalDate);
        Add(command,"journal_kind",NpgsqlDbType.Text,request.JournalKind);
        Add(command,"parent",NpgsqlDbType.Uuid,request.ParentJournalId is null ? DBNull.Value : request.ParentJournalId.Value);
        Add(command,"document_reference",NpgsqlDbType.Text,request.DocumentReference);
        Add(command,"memo",NpgsqlDbType.Text,request.Memo is null ? DBNull.Value : request.Memo);
        Add(command,"reason",NpgsqlDbType.Text,request.Reason);
        await using var reader=await command.ExecuteReaderAsync(cancellationToken);
        if(!await reader.ReadAsync(cancellationToken))
            throw new InvalidDataException("Manual Journal create returned no authoritative command receipt.");
        return new ManualJournalCommandResponse(reader.GetString(0),reader.GetGuid(1),reader.GetInt64(2),reader.GetGuid(3));
    }

    public async Task<ManualJournalCommandResponse> UpdateDraftAsync(
        DbConnection connection, DbTransaction transaction, ManualJournalActor actor,
        ManualJournalDraftUpdatePersistenceRequest request, CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(request);
        var linePayload=request.Lines.Select(line => new
        {
            accountCode=line.AccountCode,
            debitIrr=line.DebitIrr,
            creditIrr=line.CreditIrr,
            dimensions=line.DimensionsJson is null ? null : JsonNode.Parse(line.DimensionsJson)
        }).ToArray();
        var linesJson=JsonSerializer.Serialize(linePayload,JsonOptions);

        await using var command=CreateCommand(connection,transaction,"""
            SELECT outcome,journal_id,version,receipt_id
              FROM accounting.update_manual_journal_draft(
                @actor,@session,@credential,@command,@idempotency,@digest,
                @journal,@expected_version,@journal_date,@document_reference,@memo,@reason,@lines);
            """);
        AddActor(command,actor);
        Add(command,"command",NpgsqlDbType.Uuid,request.CommandId);
        Add(command,"idempotency",NpgsqlDbType.Text,request.IdempotencyKey);
        Add(command,"digest",NpgsqlDbType.Text,request.RequestSha256);
        Add(command,"journal",NpgsqlDbType.Uuid,request.JournalId);
        Add(command,"expected_version",NpgsqlDbType.Bigint,request.ExpectedVersion);
        Add(command,"journal_date",NpgsqlDbType.Date,request.JournalDate);
        Add(command,"document_reference",NpgsqlDbType.Text,request.DocumentReference);
        Add(command,"memo",NpgsqlDbType.Text,request.Memo is null?DBNull.Value:request.Memo);
        Add(command,"reason",NpgsqlDbType.Text,request.Reason);
        Add(command,"lines",NpgsqlDbType.Jsonb,linesJson);
        await using var reader=await command.ExecuteReaderAsync(cancellationToken);
        if(!await reader.ReadAsync(cancellationToken))
            throw new InvalidDataException("Manual Journal draft update returned no authoritative command receipt.");
        return new ManualJournalCommandResponse(reader.GetString(0),reader.GetGuid(1),reader.GetInt64(2),reader.GetGuid(3));
    }

    public async Task<ManualJournalCommandResponse> FinalizeAsync(
        DbConnection connection, DbTransaction transaction, ManualJournalActor actor,
        ManualJournalFinalizePersistenceRequest request, CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(request);
        await using var command=CreateCommand(connection,transaction,"""
            SELECT outcome,journal_id,version,receipt_id
              FROM accounting.finalize_manual_journal(
                @actor,@session,@credential,@command,@idempotency,@digest,
                @journal,@expected_version,@reason);
            """);
        AddActor(command,actor);
        Add(command,"command",NpgsqlDbType.Uuid,request.CommandId);
        Add(command,"idempotency",NpgsqlDbType.Text,request.IdempotencyKey);
        Add(command,"digest",NpgsqlDbType.Text,request.RequestSha256);
        Add(command,"journal",NpgsqlDbType.Uuid,request.JournalId);
        Add(command,"expected_version",NpgsqlDbType.Bigint,request.ExpectedVersion);
        Add(command,"reason",NpgsqlDbType.Text,request.Reason);
        await using var reader=await command.ExecuteReaderAsync(cancellationToken);
        if(!await reader.ReadAsync(cancellationToken))
            throw new InvalidDataException("Manual Journal finalization returned no authoritative command receipt.");
        return new ManualJournalCommandResponse(reader.GetString(0),reader.GetGuid(1),reader.GetInt64(2),reader.GetGuid(3));
    }

    public async Task<ManualJournalReadResponse?> ReadAsync(
        DbConnection connection, DbTransaction transaction, ManualJournalActor actor,
        Guid journalId, CancellationToken cancellationToken)
    {
        await using var command=CreateCommand(connection,transaction,
            "SELECT accounting.get_manual_journal(@actor,@session,@credential,@journal);");
        AddActor(command,actor);
        Add(command,"journal",NpgsqlDbType.Uuid,journalId);
        var value=await command.ExecuteScalarAsync(cancellationToken);
        if(value is null or DBNull) return null;
        using var document=JsonDocument.Parse(Convert.ToString(value,System.Globalization.CultureInfo.InvariantCulture)
            ?? throw new InvalidDataException("Manual Journal read returned a non-JSON value."));
        return new ManualJournalReadResponse(document.RootElement.Clone());
    }

    public async Task<IReadOnlyList<ManualJournalListItem>> ListAsync(
        DbConnection connection, DbTransaction transaction, ManualJournalActor actor,
        Guid? fiscalPeriodId, string? status, int limit, DateTimeOffset? beforeCreatedAtUtc,
        CancellationToken cancellationToken)
    {
        await using var command=CreateCommand(connection,transaction,"""
            SELECT journal_id,fiscal_period_id,journal_date,journal_kind,document_reference,
                   status,version,created_at_utc
              FROM accounting.list_manual_journals(
                @actor,@session,@credential,@period,@status,@limit,@before);
            """);
        AddActor(command,actor);
        Add(command,"period",NpgsqlDbType.Uuid,fiscalPeriodId is null?DBNull.Value:fiscalPeriodId.Value);
        Add(command,"status",NpgsqlDbType.Text,status is null?DBNull.Value:status);
        Add(command,"limit",NpgsqlDbType.Integer,limit);
        Add(command,"before",NpgsqlDbType.TimestampTz,beforeCreatedAtUtc is null?DBNull.Value:beforeCreatedAtUtc.Value);
        await using var reader=await command.ExecuteReaderAsync(cancellationToken);
        var rows=new List<ManualJournalListItem>();
        while(await reader.ReadAsync(cancellationToken))
        {
            rows.Add(new ManualJournalListItem(
                reader.GetGuid(0),reader.GetGuid(1),reader.GetFieldValue<DateOnly>(2),
                reader.GetString(3),reader.GetString(4),reader.GetString(5),
                reader.GetInt64(6),reader.GetFieldValue<DateTimeOffset>(7)));
        }
        return rows;
    }

    public async Task<ManualAccountAuthorizationResponse> RecordAccountAuthorizationAsync(
        DbConnection connection, DbTransaction transaction, ManualJournalActor actor,
        ManualAccountAuthorizationPersistenceRequest request, CancellationToken cancellationToken)
    {
        await using var command=CreateCommand(connection,transaction,"""
            SELECT outcome,account_code,account_definition_version,authorization_version,audit_intent_id
              FROM accounting.record_manual_account_authorization(
                @actor,@session,@credential,@command,@idempotency,@digest,
                @account_code,@definition_version,@disposition,@effective_from,@effective_to,
                @decision_ref,@decision_version,@rationale);
            """);
        AddActor(command,actor);
        Add(command,"command",NpgsqlDbType.Uuid,request.CommandId);
        Add(command,"idempotency",NpgsqlDbType.Text,request.IdempotencyKey);
        Add(command,"digest",NpgsqlDbType.Text,request.RequestSha256);
        Add(command,"account_code",NpgsqlDbType.Text,request.AccountCode);
        Add(command,"definition_version",NpgsqlDbType.Integer,request.AccountDefinitionVersion);
        Add(command,"disposition",NpgsqlDbType.Text,request.Disposition);
        Add(command,"effective_from",NpgsqlDbType.Date,request.EffectiveFrom);
        Add(command,"effective_to",NpgsqlDbType.Date,request.EffectiveTo is null?DBNull.Value:request.EffectiveTo.Value);
        Add(command,"decision_ref",NpgsqlDbType.Text,request.DecisionRef);
        Add(command,"decision_version",NpgsqlDbType.Smallint,request.DecisionVersion);
        Add(command,"rationale",NpgsqlDbType.Text,request.Rationale);
        await using var reader=await command.ExecuteReaderAsync(cancellationToken);
        if(!await reader.ReadAsync(cancellationToken))
            throw new InvalidDataException("Manual account authorization returned no authoritative decision receipt.");
        return new ManualAccountAuthorizationResponse(
            reader.GetString(0),reader.GetString(1),reader.GetInt32(2),reader.GetInt32(3),reader.GetGuid(4));
    }

    public async Task<IReadOnlyList<ManualJournalAccountOption>> ListAuthorizedAccountsAsync(
        DbConnection connection, DbTransaction transaction, ManualJournalActor actor,
        DateOnly effectiveDate, CancellationToken cancellationToken)
    {
        await using var command=CreateCommand(connection,transaction,"""
            SELECT account_id,account_code,title_fa,nature,normal_balance,
                   account_definition_version,authorization_version
              FROM accounting.list_manual_journal_accounts(@actor,@session,@credential,@effective_date);
            """);
        AddActor(command,actor);
        Add(command,"effective_date",NpgsqlDbType.Date,effectiveDate);
        await using var reader=await command.ExecuteReaderAsync(cancellationToken);
        var rows=new List<ManualJournalAccountOption>();
        while(await reader.ReadAsync(cancellationToken))
        {
            rows.Add(new ManualJournalAccountOption(
                reader.GetGuid(0),reader.GetString(1),reader.GetString(2),
                reader.GetString(3),reader.GetString(4),reader.GetInt32(5),reader.GetInt32(6)));
        }
        return rows;
    }

    private static NpgsqlCommand CreateCommand(DbConnection connection,DbTransaction transaction,string sql)
    {
        if(connection is not NpgsqlConnection npgsqlConnection ||
           transaction is not NpgsqlTransaction npgsqlTransaction ||
           connection.State!=ConnectionState.Open ||
           !ReferenceEquals(transaction.Connection,connection))
            throw new ArgumentException("Manual Journal persistence requires the caller's open Npgsql local transaction.");
        return new NpgsqlCommand(sql,npgsqlConnection,npgsqlTransaction);
    }

    private static void AddActor(NpgsqlCommand command,ManualJournalActor actor)
    {
        Add(command,"actor",NpgsqlDbType.Uuid,actor.AccountId);
        Add(command,"session",NpgsqlDbType.Uuid,actor.SessionId);
        Add(command,"credential",NpgsqlDbType.Bigint,actor.CredentialVersion);
    }

    private static void Add(NpgsqlCommand command,string name,NpgsqlDbType type,object value) =>
        command.Parameters.Add(new NpgsqlParameter(name,type){Value=value});
}
