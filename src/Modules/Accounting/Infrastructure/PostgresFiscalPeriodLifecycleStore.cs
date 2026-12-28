using System.Data;
using System.Data.Common;
using MDGsm.Accounting.Application;
using MDGsm.Accounting.Contracts;
using Npgsql;
using NpgsqlTypes;

namespace MDGsm.Accounting.Infrastructure;

public sealed class PostgresFiscalPeriodLifecycleStore : IFiscalPeriodLifecycleStore
{
    public async Task<FiscalPeriodCommandResult> CreateAsync(
        DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor,
        CreateFiscalPeriodCommand command, InitialFiscalPeriodInput input, string requestSha256,
        CancellationToken cancellationToken)
    {
        await using var db = CreateCommand(connection, transaction, """
            SELECT outcome,period_id,organization_id,status,version
              FROM accounting.create_fiscal_period(
                @actor,@session,@credential,@command,@period,@jalali_year,
                @starts_on,@ends_on,@digest,@reason);
            """);
        AddActor(db, actor);
        Add(db, "command", NpgsqlDbType.Uuid, command.CommandId);
        Add(db, "period", NpgsqlDbType.Uuid, command.PeriodId);
        Add(db, "jalali_year", NpgsqlDbType.Integer, input.JalaliYear);
        Add(db, "starts_on", NpgsqlDbType.Date, input.StartsOn);
        Add(db, "ends_on", NpgsqlDbType.Date, input.EndsOn);
        Add(db, "digest", NpgsqlDbType.Text, requestSha256);
        Add(db, "reason", NpgsqlDbType.Text, command.Reason);
        await using var reader = await db.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            throw new InvalidDataException("FiscalPeriod create returned no authoritative receipt.");
        return new FiscalPeriodCommandResult(reader.GetString(0), reader.GetGuid(1), reader.GetGuid(2),
            null, reader.GetString(3), reader.GetInt64(4));
    }

    public async Task<FiscalPeriodCommandResult> CloseAsync(
        DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor,
        CloseFiscalPeriodCommand command, string requestSha256, CancellationToken cancellationToken)
    {
        await using var db = CreateCommand(connection, transaction, """
            SELECT outcome,period_id,status,version
              FROM accounting.close_fiscal_period(
                @actor,@session,@credential,@command,@period,@expected_version,@digest,@reason,
                @bank,@cash,@parties,@inventory,@tax,@suspense,@no_journals,@no_manual_approvals);
            """);
        AddActor(db, actor);
        Add(db, "command", NpgsqlDbType.Uuid, command.CommandId);
        Add(db, "period", NpgsqlDbType.Uuid, command.PeriodId);
        Add(db, "expected_version", NpgsqlDbType.Bigint, command.ExpectedVersion);
        Add(db, "digest", NpgsqlDbType.Text, requestSha256);
        Add(db, "reason", NpgsqlDbType.Text, command.Reason);
        Add(db, "bank", NpgsqlDbType.Boolean, command.Evidence.BankReconciled);
        Add(db, "cash", NpgsqlDbType.Boolean, command.Evidence.CashReconciled);
        Add(db, "parties", NpgsqlDbType.Boolean, command.Evidence.PartySubledgersReconciled);
        Add(db, "inventory", NpgsqlDbType.Boolean, command.Evidence.InventoryReconciled);
        Add(db, "tax", NpgsqlDbType.Boolean, command.Evidence.TaxReconciled);
        Add(db, "suspense", NpgsqlDbType.Boolean, command.Evidence.SuspenseAccountsResolved);
        Add(db, "no_journals", NpgsqlDbType.Boolean, command.Evidence.NoPendingJournals);
        Add(db, "no_manual_approvals", NpgsqlDbType.Boolean, command.Evidence.NoPendingApprovalManualJournals);
        await using var reader = await db.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            throw new InvalidDataException("FiscalPeriod close returned no authoritative result.");
        return new FiscalPeriodCommandResult(reader.GetString(0), reader.GetGuid(1), null, null,
            reader.GetString(2), reader.GetInt64(3));
    }

    public async Task<FiscalPeriodCommandResult> RequestReopenAsync(
        DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor,
        RequestFiscalPeriodReopenCommand command, string requestSha256, CancellationToken cancellationToken)
    {
        await using var db = CreateCommand(connection, transaction, """
            SELECT outcome,request_id,period_id,version
              FROM accounting.request_fiscal_period_reopen(
                @actor,@session,@credential,@command,@request,@period,@expected_version,@digest,@reason);
            """);
        AddActor(db, actor);
        Add(db, "command", NpgsqlDbType.Uuid, command.CommandId);
        Add(db, "request", NpgsqlDbType.Uuid, command.RequestId);
        Add(db, "period", NpgsqlDbType.Uuid, command.PeriodId);
        Add(db, "expected_version", NpgsqlDbType.Bigint, command.ExpectedVersion);
        Add(db, "digest", NpgsqlDbType.Text, requestSha256);
        Add(db, "reason", NpgsqlDbType.Text, command.Reason);
        await using var reader = await db.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            throw new InvalidDataException("FiscalPeriod reopen request returned no authoritative receipt.");
        return new FiscalPeriodCommandResult(reader.GetString(0), reader.GetGuid(2), null,
            reader.GetGuid(1), "Closed", reader.GetInt64(3));
    }

    public Task<FiscalPeriodCommandResult> ApproveReopenAsync(
        DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor,
        DecideFiscalPeriodReopenCommand command, string requestSha256, CancellationToken cancellationToken) =>
        ExecuteDecisionAsync(connection, transaction, actor, command, requestSha256,
            "accounting.approve_fiscal_period_reopen", cancellationToken);

    public Task<FiscalPeriodCommandResult> RejectReopenAsync(
        DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor,
        DecideFiscalPeriodReopenCommand command, string requestSha256, CancellationToken cancellationToken) =>
        ExecuteDecisionAsync(connection, transaction, actor, command, requestSha256,
            "accounting.reject_fiscal_period_reopen", cancellationToken);

    private static async Task<FiscalPeriodCommandResult> ExecuteDecisionAsync(
        DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor,
        DecideFiscalPeriodReopenCommand command, string requestSha256, string function,
        CancellationToken cancellationToken)
    {
        var isApproval = function.EndsWith("approve_fiscal_period_reopen", StringComparison.Ordinal);
        var sql = isApproval
            ? $"SELECT outcome,period_id,status,version FROM {function}(@actor,@session,@credential,@command,@request,@digest,@reason);"
            : $"SELECT outcome,request_id,period_id,version FROM {function}(@actor,@session,@credential,@command,@request,@digest,@reason);";
        await using var db = CreateCommand(connection, transaction, sql);
        AddActor(db, actor);
        Add(db, "command", NpgsqlDbType.Uuid, command.CommandId);
        Add(db, "request", NpgsqlDbType.Uuid, command.RequestId);
        Add(db, "digest", NpgsqlDbType.Text, requestSha256);
        Add(db, "reason", NpgsqlDbType.Text, command.Reason);
        await using var reader = await db.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            throw new InvalidDataException("FiscalPeriod reopen decision returned no authoritative receipt.");
        return isApproval
            ? new FiscalPeriodCommandResult(reader.GetString(0), reader.GetGuid(1), null, command.RequestId,
                reader.GetString(2), reader.GetInt64(3))
            : new FiscalPeriodCommandResult(reader.GetString(0), reader.GetGuid(2), null, reader.GetGuid(1),
                "Closed", reader.GetInt64(3));
    }

    public async Task<IReadOnlyList<FiscalPeriodDto>> ReadPeriodsAsync(
        DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor, CancellationToken cancellationToken)
    {
        await using var db = CreateCommand(connection, transaction, """
            SELECT period_id,organization_id,starts_on,ends_on,status,version,last_changed_by,
                   last_changed_at_utc,last_audit_event_id,last_audit_intent_id
              FROM accounting.fiscal_periods
             WHERE organization_id=accounting.resolve_actor_organization_id(@actor)
             ORDER BY starts_on,period_id;
            """);
        Add(db,"actor",NpgsqlDbType.Uuid,actor.AccountId);
        await using var reader = await db.ExecuteReaderAsync(cancellationToken);
        var rows = new List<FiscalPeriodDto>();
        while (await reader.ReadAsync(cancellationToken))
        {
            rows.Add(new FiscalPeriodDto(reader.GetGuid(0),reader.GetGuid(1),
                reader.GetFieldValue<DateOnly>(2),reader.GetFieldValue<DateOnly>(3),
                reader.GetString(4),reader.GetInt64(5),
                reader.IsDBNull(6)?null:reader.GetString(6),
                reader.IsDBNull(7)?null:reader.GetFieldValue<DateTimeOffset>(7),
                reader.IsDBNull(8)?null:reader.GetString(8),
                reader.IsDBNull(9)?null:reader.GetGuid(9).ToString("D")));
        }
        return rows;
    }

    public async Task<IReadOnlyList<FiscalPeriodTransitionDto>> ReadHistoryAsync(
        DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor, Guid periodId, CancellationToken cancellationToken)
    {
        await using var db = CreateCommand(connection, transaction, """
            SELECT t.transition_id,t.period_id,t.event_type,t.from_status,t.to_status,t.aggregate_version,
                   t.requested_by_actor_reference,t.approved_by_actor_reference,t.reason,t.occurred_at_utc,
                   t.bank_reconciled,t.cash_reconciled,t.party_subledgers_reconciled,t.inventory_reconciled,
                   t.tax_reconciled,t.suspense_accounts_resolved,t.no_pending_journals,
                   t.no_pending_approval_manual_journals,t.audit_intent_id
              FROM accounting.period_transition_events t
              JOIN accounting.fiscal_periods p ON p.period_id=t.period_id
             WHERE t.period_id=@period
               AND p.organization_id=accounting.resolve_actor_organization_id(@actor)
             ORDER BY t.aggregate_version,t.occurred_at_utc,t.transition_id;
            """);
        Add(db,"period",NpgsqlDbType.Uuid,periodId);
        Add(db,"actor",NpgsqlDbType.Uuid,actor.AccountId);
        await using var reader = await db.ExecuteReaderAsync(cancellationToken);
        var rows = new List<FiscalPeriodTransitionDto>();
        while (await reader.ReadAsync(cancellationToken))
        {
            rows.Add(new FiscalPeriodTransitionDto(
                reader.GetGuid(0),reader.GetGuid(1),reader.GetString(2),
                reader.IsDBNull(3)?null:reader.GetString(3),reader.GetString(4),reader.GetInt64(5),
                reader.GetString(6),reader.IsDBNull(7)?null:reader.GetString(7),
                reader.GetString(8),reader.GetFieldValue<DateTimeOffset>(9),
                NullableBool(reader,10),NullableBool(reader,11),NullableBool(reader,12),NullableBool(reader,13),
                NullableBool(reader,14),NullableBool(reader,15),NullableBool(reader,16),NullableBool(reader,17),
                reader.GetGuid(18)));
        }
        return rows;
    }

    public async Task<IReadOnlyList<FiscalPeriodReopenRequestDto>> ReadPendingReopenRequestsAsync(
        DbConnection connection, DbTransaction transaction, FiscalPeriodActor actor, CancellationToken cancellationToken)
    {
        await using var db = CreateCommand(connection, transaction, """
            SELECT r.request_id,r.period_id,r.expected_period_version,r.requested_by_account_id,
                   r.reason,r.created_at_utc,e.event_type,e.actor_account_id,e.occurred_at_utc
              FROM accounting.period_reopen_requests r
              JOIN accounting.fiscal_periods p ON p.period_id=r.period_id
              LEFT JOIN accounting.period_reopen_request_events e
                ON e.request_id=r.request_id AND e.event_type IN ('APPROVED','REJECTED')
             WHERE p.organization_id=accounting.resolve_actor_organization_id(@actor)
               AND e.event_id IS NULL
             ORDER BY r.created_at_utc,r.request_id;
            """);
        Add(db,"actor",NpgsqlDbType.Uuid,actor.AccountId);
        await using var reader = await db.ExecuteReaderAsync(cancellationToken);
        var rows = new List<FiscalPeriodReopenRequestDto>();
        while (await reader.ReadAsync(cancellationToken))
        {
            rows.Add(new FiscalPeriodReopenRequestDto(
                reader.GetGuid(0),reader.GetGuid(1),reader.GetInt64(2),reader.GetGuid(3),
                reader.GetString(4),reader.GetFieldValue<DateTimeOffset>(5),
                reader.IsDBNull(6)?null:reader.GetString(6),
                reader.IsDBNull(7)?null:reader.GetGuid(7),
                reader.IsDBNull(8)?null:reader.GetFieldValue<DateTimeOffset>(8)));
        }
        return rows;
    }

    private static NpgsqlCommand CreateCommand(DbConnection connection, DbTransaction transaction, string sql)
    {
        if (connection is not NpgsqlConnection npgsqlConnection ||
            transaction is not NpgsqlTransaction npgsqlTransaction ||
            connection.State != ConnectionState.Open ||
            !ReferenceEquals(transaction.Connection, connection))
            throw new ArgumentException("FiscalPeriod persistence requires the caller's open Npgsql local transaction.");
        return new NpgsqlCommand(sql,npgsqlConnection,npgsqlTransaction);
    }

    private static void AddActor(NpgsqlCommand command, FiscalPeriodActor actor)
    {
        Add(command,"actor",NpgsqlDbType.Uuid,actor.AccountId);
        Add(command,"session",NpgsqlDbType.Uuid,actor.SessionId);
        Add(command,"credential",NpgsqlDbType.Bigint,actor.CredentialVersion);
    }

    private static void Add(NpgsqlCommand command,string name,NpgsqlDbType type,object value) =>
        command.Parameters.Add(new NpgsqlParameter(name,type){Value=value});

    private static bool? NullableBool(NpgsqlDataReader reader,int ordinal) =>
        reader.IsDBNull(ordinal)?null:reader.GetBoolean(ordinal);
}
