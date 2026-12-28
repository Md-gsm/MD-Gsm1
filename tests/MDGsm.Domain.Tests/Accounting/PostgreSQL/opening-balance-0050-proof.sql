\set ON_ERROR_STOP on
DO $proof$
DECLARE
    v_missing text[];
    v_count integer;
    v_initial_periods bigint;
    v_periods bigint;
    v_create_receipts bigint;
    v_created_transitions bigint;
    v_reopen_requests bigint;
    v_reopen_events bigint;
    v_audit_events bigint;
    v_audit_deliveries bigint;
BEGIN
    SELECT array_agg(required.object_name ORDER BY required.object_name)
      INTO v_missing
      FROM (VALUES
        ('accounting.opening_balance_account_eligibility'),
        ('accounting.opening_balance_documents'),
        ('accounting.opening_balance_document_lines'),
        ('accounting.journals'),
        ('accounting.journal_lines'),
        ('accounting.opening_balance_command_receipts'),
        ('accounting.opening_balance_document_history'),
        ('accounting.audit_outbox_events'),
        ('accounting.audit_outbox_delivery')
      ) AS required(object_name)
     WHERE to_regclass(required.object_name) IS NULL;

    IF v_missing IS NOT NULL THEN
        RAISE EXCEPTION 'Migration 0050 objects are missing: %', array_to_string(v_missing, ', ');
    END IF;

    -- Migration 0055 records exactly one setup-owned FiscalPeriodCreated intent.
    -- It is lifecycle audit metadata, not an opening balance or financial document.
    IF (SELECT count(*) FROM accounting.opening_balance_account_eligibility)<>0
       OR (SELECT count(*) FROM accounting.opening_balance_documents)<>0
       OR (SELECT count(*) FROM accounting.opening_balance_document_lines)<>0
       OR (SELECT count(*) FROM accounting.journals)<>0
       OR (SELECT count(*) FROM accounting.journal_lines)<>0
       OR (SELECT count(*) FROM accounting.opening_balance_command_receipts)<>0
       OR (SELECT count(*) FROM accounting.opening_balance_document_history)<>0 THEN
        RAISE EXCEPTION 'Migration 0050 must leave all opening-balance and Journal operational structures empty.';
    END IF;

    SELECT count(*) INTO v_initial_periods FROM accounting.initial_fiscal_period_receipts;
    SELECT count(*) INTO v_periods FROM accounting.fiscal_periods;
    SELECT count(*) INTO v_create_receipts FROM accounting.period_command_receipts WHERE operation='CREATE';
    SELECT count(*) INTO v_created_transitions FROM accounting.period_transition_events;
    SELECT count(*) INTO v_reopen_requests FROM accounting.period_reopen_requests;
    SELECT count(*) INTO v_reopen_events FROM accounting.period_reopen_request_events;
    SELECT count(*) INTO v_audit_events FROM accounting.audit_outbox_events;
    SELECT count(*) INTO v_audit_deliveries FROM accounting.audit_outbox_delivery;

    IF v_initial_periods=0 OR v_periods<>v_initial_periods
       OR v_create_receipts<>v_initial_periods
       OR v_created_transitions<>v_initial_periods
       OR v_reopen_requests<>0 OR v_reopen_events<>0
       OR v_audit_events<>v_initial_periods OR v_audit_deliveries<>v_initial_periods THEN
        RAISE EXCEPTION
            'Initial FiscalPeriod lifecycle counts do not reconcile. receipts=%, periods=%, createCommands=%, transitions=%, reopenRequests=%, reopenEvents=%, auditEvents=%, deliveries=%',
            v_initial_periods,v_periods,v_create_receipts,v_created_transitions,
            v_reopen_requests,v_reopen_events,v_audit_events,v_audit_deliveries;
    END IF;

    IF EXISTS (
        SELECT 1
          FROM accounting.initial_fiscal_period_receipts i
          LEFT JOIN accounting.fiscal_periods p ON p.period_id=i.period_id
          LEFT JOIN accounting.period_command_receipts r ON r.command_id=i.setup_operation_id
          LEFT JOIN accounting.period_transition_events t ON t.command_id=i.setup_operation_id
          LEFT JOIN accounting.audit_outbox_events e ON e.event_id=t.audit_intent_id
          LEFT JOIN accounting.audit_outbox_delivery d ON d.event_id=e.event_id
         WHERE p.period_id IS NULL OR p.organization_id IS DISTINCT FROM i.organization_id
            OR p.status<>'Open' OR p.version<>1
            OR r.operation IS DISTINCT FROM 'CREATE' OR r.period_id IS DISTINCT FROM i.period_id
            OR r.result_version<>1
            OR t.event_type IS DISTINCT FROM 'CREATED' OR t.from_status IS NOT NULL
            OR t.to_status IS DISTINCT FROM 'Open' OR t.aggregate_version<>1
            OR t.requested_by_actor_reference IS DISTINCT FROM 'system:first-run'
            OR e.event_type IS DISTINCT FROM 'FiscalPeriodCreated'
            OR e.aggregate_id IS DISTINCT FROM i.period_id OR e.aggregate_version<>1
            OR e.actor_reference IS DISTINCT FROM 'system:first-run'
            OR e.payload->>'source' IS DISTINCT FROM 'FIRST_RUN'
            OR e.payload->>'setupOperationId' IS DISTINCT FROM i.setup_operation_id::text
            OR d.event_id IS NULL
    ) OR EXISTS (
        SELECT 1 FROM accounting.period_transition_events t
         WHERE t.event_type<>'CREATED' OR t.to_status<>'Open'
            OR t.requested_by_actor_reference<>'system:first-run'
    ) OR EXISTS (
        SELECT 1 FROM accounting.audit_outbox_events e
         WHERE e.event_type<>'FiscalPeriodCreated' OR e.actor_reference<>'system:first-run'
            OR e.payload->>'source'<>'FIRST_RUN'
    ) THEN
        RAISE EXCEPTION 'Initial FiscalPeriod receipt, Open period, CREATED transition and AuditIntent are not a one-to-one append-only chain.';
    END IF;

    SELECT count(DISTINCT t.tgname) INTO v_count
      FROM pg_catalog.pg_trigger AS t
      JOIN pg_catalog.pg_class AS c ON c.oid=t.tgrelid
      JOIN pg_catalog.pg_namespace AS n ON n.oid=c.relnamespace
     WHERE n.nspname='accounting'
       AND NOT t.tgisinternal
       AND t.tgname IN (
           'tr_opening_balance_eligibility_guard',
           'tr_opening_balance_eligibility_immutable',
           'tr_opening_balance_eligibility_no_truncate',
           'tr_opening_balance_document_insert',
           'tr_opening_balance_document_update',
           'tr_opening_balance_document_immutable',
           'tr_opening_balance_document_no_truncate',
           'tr_opening_balance_document_line_insert',
           'tr_opening_balance_document_line_update_delete',
           'tr_opening_balance_document_lines_no_truncate',
           'tr_accounting_journal_insert',
           'tr_accounting_journal_update',
           'tr_accounting_journal_delete',
           'tr_accounting_journals_no_truncate',
           'tr_accounting_journal_line_insert',
           'tr_accounting_journal_line_update_delete',
           'tr_accounting_journal_lines_no_truncate',
           'tr_accounting_journal_lines_deferred_balance',
           'tr_opening_balance_receipts_immutable',
           'tr_opening_balance_receipts_no_truncate',
           'tr_opening_balance_document_history_insert',
           'tr_opening_balance_document_history_finalize',
           'tr_opening_balance_history_immutable',
           'tr_opening_balance_history_no_truncate',
           'tr_accounting_audit_outbox_immutable',
           'tr_accounting_audit_outbox_no_truncate',
           'tr_accounting_audit_delivery_update',
           'tr_accounting_audit_delivery_no_delete'
       );
    IF v_count<>28 THEN
        RAISE EXCEPTION 'Migration 0050 trigger inventory is incomplete: expected 28, received %.', v_count;
    END IF;

    IF (SELECT count(*) FROM accounting.coa_account_registry
         WHERE record_kind='ACCOUNT' AND account_id IS NOT NULL)<>81
       OR (SELECT count(*) FROM accounting.coa_account_registry
            WHERE account_code='110809' AND record_kind='PROHIBITED_IDENTIFIER' AND account_id IS NULL)<>1 THEN
        RAISE EXCEPTION 'Migration 0050 changed the canonical usable/prohibited COA registry.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_current_account_definitions
         WHERE posting_eligibility<>'BLOCKED' OR postable IS TRUE OR direct_posting_allowed IS TRUE)<>0 THEN
        RAISE EXCEPTION 'Migration 0050 must not enable general COA Posting eligibility.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_current_posting_matrix_design
         WHERE posting_eligibility<>'BLOCKED' OR accepted_positive_posting_rule IS TRUE)<>0 THEN
        RAISE EXCEPTION 'Migration 0050 must not activate any general 7B financial event.';
    END IF;

    IF (SELECT count(*) FROM information_schema.role_table_grants
         WHERE table_schema='accounting'
           AND table_name IN (
             'opening_balance_account_eligibility','opening_balance_documents',
             'opening_balance_document_lines','journals','journal_lines',
             'opening_balance_command_receipts','opening_balance_document_history',
             'audit_outbox_events','audit_outbox_delivery'
           )
           AND grantee='PUBLIC')<>0 THEN
        RAISE EXCEPTION 'Migration 0050 must not grant runtime access to PUBLIC.';
    END IF;

    IF (SELECT count(*) FROM mdgsm_migration_history
         WHERE migration_version=50 AND migration_name='0050_accounting_opening_balances')<>1 THEN
        RAISE EXCEPTION 'Migration 0050 is not recorded exactly once in the application migration history.';
    END IF;
END;
$proof$;

SELECT 'PASS: Migration 0050 schema, guards, empty baseline and unchanged global Posting blocks.' AS result;
