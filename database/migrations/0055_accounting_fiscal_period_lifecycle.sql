-- Migration 0055: Accounting-owned FiscalPeriod lifecycle.
-- Product Owner authorization: 2026-12-28 (single implementation PR; WG-0 reservation waiver explicitly approved).
-- Scope: create additional periods, close, independently approve reopen, append-only history,
-- immutable command receipts, source-local AuditIntent and serialization against all journal writers.
-- No Posting Release, accepted Posting Rules, source adapters, tax activation or production apply.

DO $preflight$
BEGIN
    IF to_regclass('accounting.fiscal_periods') IS NULL
       OR to_regclass('accounting.initial_fiscal_period_receipts') IS NULL
       OR to_regclass('accounting.audit_outbox_events') IS NULL
       OR to_regclass('accounting.audit_outbox_delivery') IS NULL
       OR to_regclass('accounting.journals') IS NULL
       OR to_regclass('accounting.opening_balance_documents') IS NULL
       OR to_regprocedure('identity.has_live_account_permission(uuid,uuid,bigint,text)') IS NULL THEN
        RAISE EXCEPTION 'Migration 0055 requires Accounting 0009/0050/0053 and IdentityAccess 0033 foundations.'
            USING ERRCODE='55000';
    END IF;
    IF EXISTS (
        SELECT 1
          FROM accounting.fiscal_periods p
          LEFT JOIN accounting.initial_fiscal_period_receipts r
            ON r.organization_id=p.organization_id AND r.period_id=p.period_id
         WHERE r.period_id IS NULL
    ) THEN
        RAISE EXCEPTION 'Every pre-existing FiscalPeriod must be backed by its immutable first-run receipt before lifecycle history is enabled.'
            USING ERRCODE='55000';
    END IF;
END;
$preflight$;

ALTER TABLE accounting.fiscal_periods
    ADD COLUMN last_audit_intent_id uuid NULL
        REFERENCES accounting.audit_outbox_events(event_id) ON DELETE RESTRICT;

ALTER TABLE accounting.fiscal_periods
    DROP CONSTRAINT ck_accounting_fiscal_periods_change_metadata;
ALTER TABLE accounting.fiscal_periods
    ADD CONSTRAINT ck_accounting_fiscal_periods_change_metadata
    CHECK (
        (
            last_changed_by IS NULL
            AND last_changed_at_utc IS NULL
            AND last_audit_event_id IS NULL
            AND last_audit_intent_id IS NULL
        )
        OR
        (
            last_changed_by IS NOT NULL AND btrim(last_changed_by)<>''
            AND last_changed_at_utc IS NOT NULL AND isfinite(last_changed_at_utc)
            AND last_audit_intent_id IS NOT NULL
            AND (last_audit_event_id IS NULL OR btrim(last_audit_event_id)<>'')
        )
    );

CREATE TABLE accounting.period_command_receipts (
    command_id uuid PRIMARY KEY,
    operation text NOT NULL CHECK (operation IN ('CREATE','CLOSE','REOPEN_REQUEST','REOPEN_APPROVAL','REOPEN_REJECTION')),
    period_id uuid NOT NULL REFERENCES accounting.fiscal_periods(period_id) ON DELETE RESTRICT,
    request_sha256 char(64) NOT NULL CHECK (request_sha256 ~ '^[0-9a-f]{64}$'),
    result_version bigint NOT NULL CHECK (result_version > 0),
    created_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    CONSTRAINT ck_accounting_period_command_time CHECK (isfinite(created_at_utc))
);

CREATE TABLE accounting.period_transition_events (
    transition_id uuid PRIMARY KEY,
    command_id uuid NOT NULL UNIQUE
        REFERENCES accounting.period_command_receipts(command_id) ON DELETE RESTRICT,
    period_id uuid NOT NULL REFERENCES accounting.fiscal_periods(period_id) ON DELETE RESTRICT,
    reopen_request_id uuid NULL,
    event_type text NOT NULL CHECK (event_type IN ('CREATED','CLOSED','REOPENED')),
    from_status text NULL CHECK (from_status IS NULL OR from_status IN ('Open','Closed')),
    to_status text NOT NULL CHECK (to_status IN ('Open','Closed')),
    aggregate_version bigint NOT NULL CHECK (aggregate_version > 0),
    requested_by_actor_reference text NOT NULL CHECK (btrim(requested_by_actor_reference)<>''),
    approved_by_actor_reference text NULL,
    reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 3 AND 500),
    occurred_at_utc timestamptz NOT NULL,
    bank_reconciled boolean NULL,
    cash_reconciled boolean NULL,
    party_subledgers_reconciled boolean NULL,
    inventory_reconciled boolean NULL,
    tax_reconciled boolean NULL,
    suspense_accounts_resolved boolean NULL,
    no_pending_journals boolean NULL,
    no_pending_approval_manual_journals boolean NULL,
    audit_intent_id uuid NOT NULL
        REFERENCES accounting.audit_outbox_events(event_id) ON DELETE RESTRICT,
    CONSTRAINT uq_accounting_period_transition_version UNIQUE (period_id, aggregate_version),
    CONSTRAINT ck_accounting_period_transition_time CHECK (isfinite(occurred_at_utc)),
    CONSTRAINT ck_accounting_period_transition_actor_separation CHECK (
        (event_type <> 'REOPENED' AND approved_by_actor_reference IS NULL)
        OR
        (event_type = 'REOPENED' AND approved_by_actor_reference IS NOT NULL
            AND approved_by_actor_reference <> requested_by_actor_reference)
    ),
    CONSTRAINT ck_accounting_period_transition_controls CHECK (
        (event_type='CLOSED'
            AND bank_reconciled IS TRUE
            AND cash_reconciled IS TRUE
            AND party_subledgers_reconciled IS TRUE
            AND inventory_reconciled IS TRUE
            AND tax_reconciled IS TRUE
            AND suspense_accounts_resolved IS TRUE
            AND no_pending_journals IS TRUE
            AND no_pending_approval_manual_journals IS TRUE)
        OR
        (event_type IN ('CREATED','REOPENED')
            AND bank_reconciled IS NULL
            AND cash_reconciled IS NULL
            AND party_subledgers_reconciled IS NULL
            AND inventory_reconciled IS NULL
            AND tax_reconciled IS NULL
            AND suspense_accounts_resolved IS NULL
            AND no_pending_journals IS NULL
            AND no_pending_approval_manual_journals IS NULL)
    ),
    CONSTRAINT ck_accounting_period_transition_state CHECK (
        (event_type='CREATED' AND reopen_request_id IS NULL
            AND from_status IS NULL AND to_status='Open' AND aggregate_version=1)
        OR (event_type='CLOSED' AND reopen_request_id IS NULL
            AND from_status='Open' AND to_status='Closed' AND aggregate_version>1)
        OR (event_type='REOPENED' AND reopen_request_id IS NOT NULL
            AND from_status='Closed' AND to_status='Open' AND aggregate_version>1)
    )
);

CREATE INDEX ix_accounting_period_transition_history
    ON accounting.period_transition_events(period_id, aggregate_version, occurred_at_utc);

CREATE TABLE accounting.period_reopen_requests (
    request_id uuid PRIMARY KEY,
    command_id uuid NOT NULL UNIQUE
        REFERENCES accounting.period_command_receipts(command_id) ON DELETE RESTRICT,
    period_id uuid NOT NULL REFERENCES accounting.fiscal_periods(period_id) ON DELETE RESTRICT,
    expected_period_version bigint NOT NULL CHECK (expected_period_version > 0),
    requested_by_account_id uuid NOT NULL,
    reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 3 AND 500),
    created_at_utc timestamptz NOT NULL,
    audit_intent_id uuid NOT NULL
        REFERENCES accounting.audit_outbox_events(event_id) ON DELETE RESTRICT,
    CONSTRAINT ck_accounting_period_reopen_request_time CHECK (isfinite(created_at_utc))
);

CREATE INDEX ix_accounting_period_reopen_requests_period
    ON accounting.period_reopen_requests(period_id, created_at_utc DESC);

ALTER TABLE accounting.period_transition_events
    ADD CONSTRAINT fk_accounting_period_transition_reopen_request
    FOREIGN KEY (reopen_request_id) REFERENCES accounting.period_reopen_requests(request_id) ON DELETE RESTRICT;

CREATE TABLE accounting.period_reopen_request_events (
    event_id uuid PRIMARY KEY,
    request_id uuid NOT NULL REFERENCES accounting.period_reopen_requests(request_id) ON DELETE RESTRICT,
    command_id uuid NOT NULL UNIQUE
        REFERENCES accounting.period_command_receipts(command_id) ON DELETE RESTRICT,
    event_type text NOT NULL CHECK (event_type IN ('REQUESTED','APPROVED','REJECTED')),
    actor_account_id uuid NOT NULL,
    reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 3 AND 500),
    occurred_at_utc timestamptz NOT NULL,
    audit_intent_id uuid NOT NULL
        REFERENCES accounting.audit_outbox_events(event_id) ON DELETE RESTRICT,
    CONSTRAINT uq_accounting_period_reopen_request_event UNIQUE (request_id, event_type),
    CONSTRAINT ck_accounting_period_reopen_request_event_time CHECK (isfinite(occurred_at_utc))
);
CREATE INDEX ix_accounting_period_reopen_request_events
    ON accounting.period_reopen_request_events(request_id, occurred_at_utc);

ALTER TABLE accounting.audit_outbox_events
    DROP CONSTRAINT audit_outbox_events_event_type_check;
ALTER TABLE accounting.audit_outbox_events
    ADD CONSTRAINT audit_outbox_events_event_type_check
    CHECK (event_type IN (
        'OpeningBalanceDocumentCreated','OpeningBalanceDocumentFinalized',
        'OpeningBalanceDocumentCorrected','OpeningBalanceDocumentReversed',
        'GeneralPostingJournalCreated','GeneralPostingJournalFinalized','GeneralPostingJournalReversed',
        'FiscalPeriodCreated','FiscalPeriodClosed','FiscalPeriodReopenRequested',
        'FiscalPeriodReopenApproved','FiscalPeriodReopenRejected','FiscalPeriodReopened'
    ));

-- First-run setup creates the period and receipt in one transaction. This helper
-- adds a durable Accounting-local AuditIntent/history fact without fabricating a human actor.
CREATE FUNCTION accounting.record_initial_fiscal_period_history(p_setup_operation_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, accounting, pg_temp
AS $$
DECLARE
    v_receipt accounting.initial_fiscal_period_receipts%ROWTYPE;
    v_period accounting.fiscal_periods%ROWTYPE;
    v_event_id uuid;
    v_digest text;
    v_reason text := 'Initial FiscalPeriod committed by the first-run setup workflow.';
BEGIN
    SELECT * INTO v_receipt
      FROM accounting.initial_fiscal_period_receipts
     WHERE setup_operation_id=p_setup_operation_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Initial FiscalPeriod receipt was not found.' USING ERRCODE='P0002';
    END IF;
    SELECT * INTO v_period
      FROM accounting.fiscal_periods
     WHERE period_id=v_receipt.period_id;
    IF NOT FOUND OR v_period.organization_id IS DISTINCT FROM v_receipt.organization_id
       OR v_period.status<>'Open' OR v_period.version<>1 THEN
        RAISE EXCEPTION 'Initial FiscalPeriod receipt does not match the initial Open period.' USING ERRCODE='23514';
    END IF;

    v_event_id := md5('mdgsm.accounting.fiscal-period.initial-created:'||p_setup_operation_id::text)::uuid;
    v_digest := encode(v_receipt.payload_fingerprint,'hex');

    INSERT INTO accounting.period_command_receipts
        (command_id,operation,period_id,request_sha256,result_version,created_at_utc)
    VALUES
        (p_setup_operation_id,'CREATE',v_receipt.period_id,v_digest,1,v_receipt.created_at_utc)
    ON CONFLICT (command_id) DO NOTHING;

    INSERT INTO accounting.audit_outbox_events
        (event_id,event_type,aggregate_id,aggregate_version,actor_reference,correlation_reference,payload,created_at_utc)
    VALUES
        (v_event_id,'FiscalPeriodCreated',v_receipt.period_id,1,'system:first-run',
         p_setup_operation_id::text,
         jsonb_build_object('periodId',v_receipt.period_id,'organizationId',v_receipt.organization_id,
                            'installationId',v_receipt.installation_id,
                            'setupOperationId',p_setup_operation_id,'source','FIRST_RUN',
                            'payloadFingerprintSha256',v_digest,'version',1),
         v_receipt.created_at_utc)
    ON CONFLICT (event_id) DO NOTHING;

    INSERT INTO accounting.audit_outbox_delivery(event_id)
    VALUES(v_event_id) ON CONFLICT (event_id) DO NOTHING;

    INSERT INTO accounting.period_transition_events
        (transition_id,command_id,period_id,event_type,from_status,to_status,aggregate_version,
         requested_by_actor_reference,reason,occurred_at_utc,audit_intent_id)
    VALUES
        (md5('mdgsm.accounting.fiscal-period.initial-transition:'||p_setup_operation_id::text)::uuid,
         p_setup_operation_id,v_receipt.period_id,'CREATED',NULL,'Open',1,
         'system:first-run',v_reason,v_receipt.created_at_utc,v_event_id)
    ON CONFLICT (command_id) DO NOTHING;
END;
$$;

-- Backfill already-committed first-run periods before installing validation triggers.
SELECT accounting.record_initial_fiscal_period_history(setup_operation_id)
  FROM accounting.initial_fiscal_period_receipts
 ORDER BY created_at_utc, setup_operation_id;

CREATE FUNCTION accounting.record_initial_fiscal_period_history_after_receipt()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, accounting
AS $$
BEGIN
    PERFORM accounting.record_initial_fiscal_period_history(NEW.setup_operation_id);
    RETURN NEW;
END;
$$;

CREATE FUNCTION accounting.guard_fiscal_period_transition_event_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, accounting
AS $$
DECLARE
    v_period_status text;
    v_period_version bigint;
    v_receipt_operation text;
    v_receipt_period uuid;
    v_receipt_version bigint;
    v_expected_outbox_type text;
    v_actual_outbox_type text;
    v_outbox_aggregate uuid;
    v_outbox_version bigint;
    v_requester uuid;
    v_approver_event_actor uuid;
BEGIN
    SELECT status,version INTO v_period_status,v_period_version
      FROM accounting.fiscal_periods
     WHERE period_id=NEW.period_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'FiscalPeriod transition refers to an unknown period.' USING ERRCODE='23503';
    END IF;

    SELECT operation,period_id,result_version
      INTO v_receipt_operation,v_receipt_period,v_receipt_version
      FROM accounting.period_command_receipts
     WHERE command_id=NEW.command_id FOR KEY SHARE;
    IF NOT FOUND OR v_receipt_period IS DISTINCT FROM NEW.period_id
       OR v_receipt_version IS DISTINCT FROM NEW.aggregate_version THEN
        RAISE EXCEPTION 'FiscalPeriod transition requires its exact immutable command receipt.' USING ERRCODE='23514';
    END IF;

    v_expected_outbox_type := CASE NEW.event_type
        WHEN 'CREATED' THEN 'FiscalPeriodCreated'
        WHEN 'CLOSED' THEN 'FiscalPeriodClosed'
        WHEN 'REOPENED' THEN 'FiscalPeriodReopened'
    END;
    SELECT event_type,aggregate_id,aggregate_version
      INTO v_actual_outbox_type,v_outbox_aggregate,v_outbox_version
      FROM accounting.audit_outbox_events
     WHERE event_id=NEW.audit_intent_id FOR KEY SHARE;
    IF NOT FOUND OR v_actual_outbox_type IS DISTINCT FROM v_expected_outbox_type
       OR v_outbox_aggregate IS DISTINCT FROM NEW.period_id
       OR v_outbox_version IS DISTINCT FROM NEW.aggregate_version THEN
        RAISE EXCEPTION 'FiscalPeriod transition requires its matching same-transaction AuditIntent.' USING ERRCODE='23514';
    END IF;

    IF NEW.event_type='CREATED' THEN
        IF v_receipt_operation IS DISTINCT FROM 'CREATE'
           OR v_period_status IS DISTINCT FROM 'Open' OR v_period_version<>1
           OR NEW.from_status IS NOT NULL OR NEW.to_status<>'Open'
           OR NEW.approved_by_actor_reference IS NOT NULL THEN
            RAISE EXCEPTION 'FiscalPeriod creation history must describe the initial Open version exactly.' USING ERRCODE='23514';
        END IF;
    ELSE
        IF NEW.aggregate_version<>v_period_version+1
           OR NEW.from_status IS DISTINCT FROM v_period_status THEN
            RAISE EXCEPTION 'FiscalPeriod transition history does not match the locked current version/status.' USING ERRCODE='40001';
        END IF;

        IF NEW.event_type='CLOSED' THEN
            IF v_receipt_operation IS DISTINCT FROM 'CLOSE'
               OR v_period_status IS DISTINCT FROM 'Open' OR NEW.to_status IS DISTINCT FROM 'Closed'
               OR NEW.approved_by_actor_reference IS NOT NULL
               OR NOT (NEW.bank_reconciled AND NEW.cash_reconciled
                   AND NEW.party_subledgers_reconciled AND NEW.inventory_reconciled
                   AND NEW.tax_reconciled AND NEW.suspense_accounts_resolved
                   AND NEW.no_pending_journals AND NEW.no_pending_approval_manual_journals) THEN
                RAISE EXCEPTION 'FiscalPeriod close requires all eight positive controls and Open-to-Closed transition.' USING ERRCODE='23514';
            END IF;
        ELSIF NEW.event_type='REOPENED' THEN
            IF v_receipt_operation IS DISTINCT FROM 'REOPEN_APPROVAL'
               OR v_period_status IS DISTINCT FROM 'Closed' OR NEW.to_status IS DISTINCT FROM 'Open'
               OR NEW.approved_by_actor_reference IS NULL
               OR NEW.approved_by_actor_reference=NEW.requested_by_actor_reference THEN
                RAISE EXCEPTION 'FiscalPeriod reopen requires a Closed-to-Open transition with a distinct approver.' USING ERRCODE='23514';
            END IF;
            SELECT r.requested_by_account_id,e.actor_account_id
              INTO v_requester,v_approver_event_actor
              FROM accounting.period_reopen_requests r
              JOIN accounting.period_reopen_request_events e
                ON e.request_id=r.request_id AND e.event_type='APPROVED'
             WHERE r.request_id=NEW.reopen_request_id
               AND r.period_id=NEW.period_id;
            IF NOT FOUND
               OR v_requester::text IS DISTINCT FROM NEW.requested_by_actor_reference
               OR v_approver_event_actor::text IS DISTINCT FROM NEW.approved_by_actor_reference THEN
                RAISE EXCEPTION 'FiscalPeriod reopen history must bind the independently approved request.' USING ERRCODE='23514';
            END IF;
        END IF;

        IF EXISTS (
            SELECT 1 FROM accounting.journals
             WHERE fiscal_period_id=NEW.period_id AND status='DRAFT'
        ) OR EXISTS (
            SELECT 1 FROM accounting.opening_balance_documents
             WHERE fiscal_period_id=NEW.period_id AND status='DRAFT'
        ) THEN
            RAISE EXCEPTION 'FiscalPeriod transition is blocked while draft Journals or opening-balance documents remain.' USING ERRCODE='23514';
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION accounting.guard_fiscal_period_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, accounting
AS $$
DECLARE
    v_expected_actor text;
BEGIN
    IF NEW.status IS NOT DISTINCT FROM OLD.status
       OR NEW.version<>OLD.version+1
       OR (to_jsonb(NEW)-ARRAY['status','version','last_changed_by','last_changed_at_utc','last_audit_event_id','last_audit_intent_id'])
          IS DISTINCT FROM
          (to_jsonb(OLD)-ARRAY['status','version','last_changed_by','last_changed_at_utc','last_audit_event_id','last_audit_intent_id'])
       OR NEW.last_changed_by IS NULL OR btrim(NEW.last_changed_by)=''
       OR NEW.last_changed_at_utc IS NULL OR NOT isfinite(NEW.last_changed_at_utc)
       OR NEW.last_audit_event_id IS NOT NULL
       OR NEW.last_audit_intent_id IS NULL THEN
        RAISE EXCEPTION 'FiscalPeriod permits only a versioned status transition with immutable AuditIntent metadata.' USING ERRCODE='55000';
    END IF;

    SELECT COALESCE(approved_by_actor_reference,requested_by_actor_reference)
      INTO v_expected_actor
      FROM accounting.period_transition_events
     WHERE period_id=OLD.period_id AND aggregate_version=NEW.version
       AND from_status=OLD.status AND to_status=NEW.status
       AND audit_intent_id=NEW.last_audit_intent_id;
    IF NOT FOUND OR NEW.last_changed_by IS DISTINCT FROM v_expected_actor THEN
        RAISE EXCEPTION 'FiscalPeriod UPDATE requires its exact append-only transition event.' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION accounting.guard_period_reopen_request_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, accounting
AS $$
DECLARE
    v_status text;
    v_version bigint;
    v_operation text;
    v_receipt_period uuid;
    v_event_type text;
    v_aggregate uuid;
BEGIN
    SELECT status,version INTO v_status,v_version
      FROM accounting.fiscal_periods
     WHERE period_id=NEW.period_id FOR UPDATE;
    SELECT operation,period_id INTO v_operation,v_receipt_period
      FROM accounting.period_command_receipts
     WHERE command_id=NEW.command_id FOR KEY SHARE;
    SELECT event_type,aggregate_id INTO v_event_type,v_aggregate
      FROM accounting.audit_outbox_events
     WHERE event_id=NEW.audit_intent_id FOR KEY SHARE;
    IF v_status IS DISTINCT FROM 'Closed'
       OR v_version IS DISTINCT FROM NEW.expected_period_version
       OR v_operation IS DISTINCT FROM 'REOPEN_REQUEST'
       OR v_receipt_period IS DISTINCT FROM NEW.period_id
       OR v_event_type IS DISTINCT FROM 'FiscalPeriodReopenRequested'
       OR v_aggregate IS DISTINCT FROM NEW.request_id THEN
        RAISE EXCEPTION 'Reopen request must reference the exact current Closed period and its AuditIntent.' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION accounting.guard_period_reopen_request_event_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, accounting
AS $$
DECLARE
    v_requester uuid;
    v_request_audit_intent uuid;
    v_event_type text;
    v_aggregate uuid;
    v_aggregate_version bigint;
    v_receipt_operation text;
BEGIN
    SELECT requested_by_account_id,audit_intent_id
      INTO v_requester,v_request_audit_intent
      FROM accounting.period_reopen_requests
     WHERE request_id=NEW.request_id FOR KEY SHARE;
    SELECT operation INTO v_receipt_operation
      FROM accounting.period_command_receipts
     WHERE command_id=NEW.command_id FOR KEY SHARE;
    SELECT event_type,aggregate_id,aggregate_version
      INTO v_event_type,v_aggregate,v_aggregate_version
      FROM accounting.audit_outbox_events
     WHERE event_id=NEW.audit_intent_id FOR KEY SHARE;

    IF v_requester IS NULL
       OR (NEW.event_type='REQUESTED' AND (
            NEW.actor_account_id IS DISTINCT FROM v_requester
            OR NEW.audit_intent_id IS DISTINCT FROM v_request_audit_intent
            OR v_receipt_operation IS DISTINCT FROM 'REOPEN_REQUEST'
            OR v_event_type IS DISTINCT FROM 'FiscalPeriodReopenRequested'
            OR v_aggregate IS DISTINCT FROM NEW.request_id OR v_aggregate_version<>1))
       OR (NEW.event_type='APPROVED' AND (
            NEW.actor_account_id=v_requester
            OR v_receipt_operation IS DISTINCT FROM 'REOPEN_APPROVAL'
            OR v_event_type IS DISTINCT FROM 'FiscalPeriodReopenApproved'
            OR v_aggregate IS DISTINCT FROM NEW.request_id OR v_aggregate_version<>2))
       OR (NEW.event_type='REJECTED' AND (
            NEW.actor_account_id=v_requester
            OR v_receipt_operation IS DISTINCT FROM 'REOPEN_REJECTION'
            OR v_event_type IS DISTINCT FROM 'FiscalPeriodReopenRejected'
            OR v_aggregate IS DISTINCT FROM NEW.request_id OR v_aggregate_version<>2)) THEN
        RAISE EXCEPTION 'Reopen request history has invalid actor separation, command receipt or AuditIntent.' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.guard_initial_fiscal_period_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM accounting.fiscal_periods
         WHERE organization_id=NEW.organization_id
    ) AND current_user <> 'mdgsm_schema_owner' THEN
        RAISE EXCEPTION 'Additional FiscalPeriods must be created through the live-permission-checked lifecycle command.'
            USING ERRCODE='42501';
    END IF;
    IF NEW.status<>'Open' OR NEW.version<>1
       OR NEW.last_changed_by IS NOT NULL OR NEW.last_changed_at_utc IS NOT NULL
       OR NEW.last_audit_event_id IS NOT NULL OR NEW.last_audit_intent_id IS NOT NULL THEN
        RAISE EXCEPTION 'A first-run FiscalPeriod must start Open at version 1 without fabricated transition metadata.' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;

-- All draft-creation paths conflict with period closure on the same row lock.
-- This is deliberately a forward-only replacement of the already-applied trigger functions.
DO $locks$
DECLARE
    v_definition text;
BEGIN
    v_definition := pg_get_functiondef(
        'accounting.opening_balance_guard_document_insert()'::regprocedure);
    IF position('FOR KEY SHARE' IN upper(v_definition))=0 THEN
        RAISE EXCEPTION 'Opening Balance document insert period-lock implementation drifted.' USING ERRCODE='55000';
    END IF;
    EXECUTE replace(v_definition,'FOR KEY SHARE','FOR UPDATE');

    v_definition := pg_get_functiondef(
        'accounting.opening_balance_guard_journal_insert()'::regprocedure);
    IF position('FOR KEY SHARE' IN upper(v_definition))=0 THEN
        RAISE EXCEPTION 'General Posting Journal insert period-lock implementation drifted.' USING ERRCODE='55000';
    END IF;
    EXECUTE replace(v_definition,'FOR KEY SHARE','FOR UPDATE');
END;
$locks$;

-- Document finalization independently rechecks and locks the exact Open period.
-- This is intentionally redundant with Journal finalization: no caller or legacy
-- path may finalize an Opening Balance document against a Closed/out-of-range period.
CREATE OR REPLACE FUNCTION accounting.opening_balance_guard_document_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $document_finalization$
DECLARE
    v_period_status text;
    v_journal_status text;
    v_line_count integer;
    v_journal_line_count integer;
    v_debits numeric;
    v_credits numeric;
BEGIN
    IF OLD.status <> 'DRAFT' OR NEW.status <> 'FINALIZED'
       OR (to_jsonb(NEW) - ARRAY['status','finalized_by','finalized_at_utc','finalized_audit_intent_id','version'])
          IS DISTINCT FROM
          (to_jsonb(OLD) - ARRAY['status','finalized_by','finalized_at_utc','finalized_audit_intent_id','version'])
       OR NEW.version <> OLD.version + 1
       OR NEW.finalized_by IS NULL OR btrim(NEW.finalized_by)=''
       OR NEW.finalized_at_utc IS NULL OR NOT isfinite(NEW.finalized_at_utc)
       OR NEW.finalized_audit_intent_id IS NULL THEN
        RAISE EXCEPTION 'Opening-balance document permits only the one-way Draft-to-Finalized transition with complete evidence.'
            USING ERRCODE='55000';
    END IF;

    SELECT status INTO v_period_status
      FROM accounting.fiscal_periods
     WHERE period_id=NEW.fiscal_period_id
       AND organization_id=NEW.organization_id
       AND NEW.document_date BETWEEN starts_on AND ends_on
     FOR UPDATE;
    IF NOT FOUND OR v_period_status IS DISTINCT FROM 'Open' THEN
        RAISE EXCEPTION 'Opening-balance document cannot finalize outside an Open FiscalPeriod.'
            USING ERRCODE='23514';
    END IF;

    SELECT status INTO v_journal_status
      FROM accounting.journals
     WHERE source_document_id=NEW.document_id
     FOR KEY SHARE;
    IF v_journal_status IS DISTINCT FROM 'FINALIZED' THEN
        RAISE EXCEPTION 'Opening-balance document cannot finalize before its balanced Journal is finalized.'
            USING ERRCODE='23514';
    END IF;

    SELECT count(*) INTO v_line_count
      FROM accounting.opening_balance_document_lines
     WHERE document_id=NEW.document_id;
    SELECT count(*), coalesce(sum(debit_irr::numeric),0), coalesce(sum(credit_irr::numeric),0)
      INTO v_journal_line_count, v_debits, v_credits
      FROM accounting.journal_lines jl
      JOIN accounting.journals j USING(journal_id)
     WHERE j.source_document_id=NEW.document_id;

    IF v_line_count<2 OR v_line_count<>v_journal_line_count
       OR v_debits<=0 OR v_debits<>v_credits
       OR v_debits>9223372036854775807::numeric THEN
        RAISE EXCEPTION 'Opening-balance finalization requires at least two matching Journal lines and exact integer-IRR balance.'
            USING ERRCODE='23514';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM accounting.audit_outbox_events
         WHERE event_id=NEW.finalized_audit_intent_id
           AND aggregate_id=NEW.document_id
           AND event_type IN ('OpeningBalanceDocumentFinalized','OpeningBalanceDocumentCorrected','OpeningBalanceDocumentReversed')
    ) OR NOT EXISTS (
        SELECT 1 FROM accounting.audit_outbox_delivery
         WHERE event_id=NEW.finalized_audit_intent_id AND delivery_status='PENDING'
    ) THEN
        RAISE EXCEPTION 'Finalization requires a source-local AuditIntent and pending Outbox delivery row in the same transaction.'
            USING ERRCODE='23514';
    END IF;

    RETURN NEW;
END;
$document_finalization$;

-- Replace the whole-row immutable trigger with delete-only protection; UPDATE is
-- now possible solely through the guarded state/version transition above.
DROP TRIGGER tr_accounting_fiscal_periods_reject_update_delete ON accounting.fiscal_periods;
CREATE TRIGGER tr_accounting_fiscal_periods_reject_delete
BEFORE DELETE ON accounting.fiscal_periods
FOR EACH ROW EXECUTE FUNCTION accounting.reject_immutable_row_mutation();

CREATE TRIGGER tr_accounting_fiscal_period_transition_event_insert
BEFORE INSERT ON accounting.period_transition_events
FOR EACH ROW EXECUTE FUNCTION accounting.guard_fiscal_period_transition_event_insert();
CREATE TRIGGER tr_accounting_fiscal_period_update
BEFORE UPDATE ON accounting.fiscal_periods
FOR EACH ROW EXECUTE FUNCTION accounting.guard_fiscal_period_update();
CREATE TRIGGER tr_accounting_period_reopen_request_insert
BEFORE INSERT ON accounting.period_reopen_requests
FOR EACH ROW EXECUTE FUNCTION accounting.guard_period_reopen_request_insert();
CREATE TRIGGER tr_accounting_period_reopen_request_event_insert
BEFORE INSERT ON accounting.period_reopen_request_events
FOR EACH ROW EXECUTE FUNCTION accounting.guard_period_reopen_request_event_insert();
CREATE TRIGGER tr_accounting_initial_period_history_after_receipt
AFTER INSERT ON accounting.initial_fiscal_period_receipts
FOR EACH ROW EXECUTE FUNCTION accounting.record_initial_fiscal_period_history_after_receipt();

-- Command and history records are never mutable or truncatable.
DO $immutable$
DECLARE v_table text;
BEGIN
    FOREACH v_table IN ARRAY ARRAY[
        'period_command_receipts','period_transition_events',
        'period_reopen_requests','period_reopen_request_events'
    ] LOOP
        EXECUTE format(
            'CREATE TRIGGER %I BEFORE UPDATE OR DELETE ON accounting.%I FOR EACH ROW EXECUTE FUNCTION accounting.opening_balance_reject_mutation()',
            'tr_'||v_table||'_immutable',v_table);
        EXECUTE format(
            'CREATE TRIGGER %I BEFORE TRUNCATE ON accounting.%I FOR EACH STATEMENT EXECUTE FUNCTION accounting.opening_balance_reject_truncate()',
            'tr_'||v_table||'_no_truncate',v_table);
    END LOOP;
END;
$immutable$;

-- Resolve Organization through the immutable Owner installation binding or the
-- active Branch/Warehouse assignment of a non-owner. The row locks serialize this
-- decision with assignment revocation and organization/resource deactivation.
CREATE FUNCTION accounting.resolve_actor_organization_id(p_actor_account_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog,identity,organization,accounting,pg_temp
AS $$
DECLARE
    v_organization_ids uuid[] := ARRAY[]::uuid[];
    v_candidate uuid;
BEGIN
    IF p_actor_account_id IS NULL
       OR p_actor_account_id='00000000-0000-0000-0000-000000000000'::uuid THEN
        RAISE EXCEPTION 'A FiscalPeriod Organization scope requires a non-empty account.' USING ERRCODE='42501';
    END IF;

    IF identity.is_product_owner_account(p_actor_account_id) THEN
        FOR v_candidate IN
            SELECT org.organization_id
              FROM identity.product_owner_bindings AS binding
              JOIN organization.organizations AS org
                ON org.installation_id=binding.installation_id
             WHERE binding.account_id=p_actor_account_id
               AND org.status_code='ACTIVE'
             FOR SHARE OF binding,org
        LOOP
            IF NOT v_candidate=ANY(v_organization_ids) THEN
                v_organization_ids:=array_append(v_organization_ids,v_candidate);
            END IF;
        END LOOP;
    ELSE
        FOR v_candidate IN
            SELECT org.organization_id
              FROM organization.account_branch_assignments AS assignment
              JOIN organization.branches AS branch
                ON branch.branch_id=assignment.branch_id
              JOIN organization.organizations AS org
                ON org.organization_id=branch.organization_id
             WHERE assignment.account_id=p_actor_account_id
               AND assignment.lifecycle_state='ACTIVE'
               AND assignment.revoked_at_utc IS NULL
               AND branch.lifecycle_state='ACTIVE'
               AND org.status_code='ACTIVE'
             FOR SHARE OF assignment,branch,org
        LOOP
            IF NOT v_candidate=ANY(v_organization_ids) THEN
                v_organization_ids:=array_append(v_organization_ids,v_candidate);
            END IF;
        END LOOP;

        FOR v_candidate IN
            SELECT org.organization_id
              FROM organization.account_warehouse_assignments AS assignment
              JOIN organization.warehouses AS warehouse
                ON warehouse.warehouse_id=assignment.warehouse_id
              JOIN organization.branches AS branch
                ON branch.branch_id=warehouse.branch_id
               AND branch.organization_id=warehouse.organization_id
              JOIN organization.organizations AS org
                ON org.organization_id=warehouse.organization_id
             WHERE assignment.account_id=p_actor_account_id
               AND assignment.lifecycle_state='ACTIVE'
               AND assignment.revoked_at_utc IS NULL
               AND warehouse.lifecycle_state='ACTIVE'
               AND branch.lifecycle_state='ACTIVE'
               AND org.status_code='ACTIVE'
             FOR SHARE OF assignment,warehouse,branch,org
        LOOP
            IF NOT v_candidate=ANY(v_organization_ids) THEN
                v_organization_ids:=array_append(v_organization_ids,v_candidate);
            END IF;
        END LOOP;
    END IF;

    IF cardinality(v_organization_ids)<>1 THEN
        RAISE EXCEPTION 'FiscalPeriod access requires exactly one active Organization assignment or immutable Owner binding.'
            USING ERRCODE='42501';
    END IF;
    RETURN v_organization_ids[1];
END;
$$;

CREATE FUNCTION accounting.create_fiscal_period(
    p_actor_account_id uuid,p_session_id uuid,p_credential_version bigint,
    p_command_id uuid,p_period_id uuid,p_jalali_year integer,
    p_starts_on date,p_ends_on date,p_request_sha256 text,p_reason text
)
RETURNS TABLE(outcome text,period_id uuid,organization_id uuid,status text,version bigint)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog,accounting,identity,pg_temp
AS $$
DECLARE
    v_org_id uuid; v_last_end date;
    v_receipt accounting.period_command_receipts%ROWTYPE;
    v_event_id uuid:=uuidv7(); v_now timestamptz:=clock_timestamp();
BEGIN
    IF NOT identity.has_live_account_permission(p_actor_account_id,p_session_id,p_credential_version,'finance.period.create') THEN
        RAISE EXCEPTION 'FiscalPeriod create permission denied.' USING ERRCODE='42501';
    END IF;
    -- The catalog evaluator also supports account-level grants. This command is
    -- intentionally restricted to the approved Accountant Role or immutable Owner.
    IF NOT identity.is_product_owner_account(p_actor_account_id) THEN
        PERFORM 1
          FROM identity.account_roles AS account_role
          JOIN identity.roles AS role_row ON role_row.role_id=account_role.role_id
         WHERE account_role.account_id=p_actor_account_id
           AND role_row.role_key='accountant'
         FOR SHARE OF account_role,role_row;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'FiscalPeriod create is restricted to Accountant and Product Owner.' USING ERRCODE='42501';
        END IF;
    END IF;
    v_org_id:=accounting.resolve_actor_organization_id(p_actor_account_id);
    IF p_command_id IS NULL OR p_command_id='00000000-0000-0000-0000-000000000000'::uuid
       OR p_period_id IS NULL OR p_period_id='00000000-0000-0000-0000-000000000000'::uuid
       OR p_jalali_year IS NULL OR p_jalali_year<=0
       OR p_starts_on IS NULL OR p_ends_on IS NULL
       OR p_ends_on-p_starts_on NOT IN (364,365)
       OR p_request_sha256 IS NULL OR p_request_sha256 !~ '^[0-9a-f]{64}$'
       OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 3 AND 500 THEN
        RAISE EXCEPTION 'FiscalPeriod create command is invalid.' USING ERRCODE='22023';
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended('MDGSM.ACCOUNTING.PERIOD.COMMAND|'||p_command_id::text,0));
    SELECT * INTO v_receipt FROM accounting.period_command_receipts WHERE command_id=p_command_id FOR UPDATE;
    IF FOUND THEN
        IF v_receipt.operation<>'CREATE' OR v_receipt.request_sha256<>p_request_sha256
           OR v_receipt.period_id<>p_period_id THEN
            RAISE EXCEPTION 'FiscalPeriod command id was reused with a changed payload.' USING ERRCODE='23505';
        END IF;
        IF NOT EXISTS (
            SELECT 1 FROM accounting.fiscal_periods p
             WHERE p.period_id=v_receipt.period_id AND p.organization_id=v_org_id
        ) THEN
            RAISE EXCEPTION 'FiscalPeriod create replay is outside the caller Organization scope.' USING ERRCODE='42501';
        END IF;
        RETURN QUERY SELECT 'REPLAYED',p.period_id,p.organization_id,p.status,p.version
          FROM accounting.fiscal_periods p
         WHERE p.period_id=v_receipt.period_id AND p.organization_id=v_org_id;
        RETURN;
    END IF;

    -- Serialize all next-period decisions for this Organization. A later-year
    -- insert cannot race a concurrent creator and leave a permanent date gap.
    PERFORM pg_advisory_xact_lock(
        hashtextextended('MDGSM.ACCOUNTING.FISCALPERIOD.CREATE|'||v_org_id::text,0));
    SELECT max(fp.ends_on) INTO v_last_end
      FROM accounting.fiscal_periods AS fp
     WHERE fp.organization_id=v_org_id;
    IF v_last_end IS NULL OR p_starts_on IS DISTINCT FROM v_last_end+1 THEN
        RAISE EXCEPTION 'A new FiscalPeriod must start on the day immediately after the latest period ends.' USING ERRCODE='23514';
    END IF;

    INSERT INTO accounting.fiscal_periods(period_id,organization_id,starts_on,ends_on,status,version)
    VALUES(p_period_id,v_org_id,p_starts_on,p_ends_on,'Open',1);
    INSERT INTO accounting.period_command_receipts(command_id,operation,period_id,request_sha256,result_version)
    VALUES(p_command_id,'CREATE',p_period_id,p_request_sha256,1);
    INSERT INTO accounting.audit_outbox_events
        (event_id,event_type,aggregate_id,aggregate_version,actor_reference,correlation_reference,payload,created_at_utc)
    VALUES(v_event_id,'FiscalPeriodCreated',p_period_id,1,p_actor_account_id::text,p_command_id::text,
        jsonb_build_object('periodId',p_period_id,'organizationId',v_org_id,'jalaliYear',p_jalali_year,
                           'startsOn',p_starts_on,'endsOn',p_ends_on,'reason',p_reason,'version',1),v_now);
    INSERT INTO accounting.audit_outbox_delivery(event_id) VALUES(v_event_id);
    INSERT INTO accounting.period_transition_events
        (transition_id,command_id,period_id,event_type,from_status,to_status,aggregate_version,
         requested_by_actor_reference,reason,occurred_at_utc,audit_intent_id)
    VALUES(uuidv7(),p_command_id,p_period_id,'CREATED',NULL,'Open',1,
           p_actor_account_id::text,p_reason,v_now,v_event_id);
    RETURN QUERY SELECT 'CREATED',p_period_id,v_org_id,'Open'::text,1::bigint;
END;
$$;

CREATE FUNCTION accounting.close_fiscal_period(
    p_actor_account_id uuid,p_session_id uuid,p_credential_version bigint,
    p_command_id uuid,p_period_id uuid,p_expected_version bigint,
    p_request_sha256 text,p_reason text,
    p_bank_reconciled boolean,p_cash_reconciled boolean,
    p_party_subledgers_reconciled boolean,p_inventory_reconciled boolean,
    p_tax_reconciled boolean,p_suspense_accounts_resolved boolean,
    p_no_pending_journals boolean,p_no_pending_approval_manual_journals boolean
)
RETURNS TABLE(outcome text,period_id uuid,status text,version bigint)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog,accounting,identity,pg_temp
AS $$
DECLARE
    v_period accounting.fiscal_periods%ROWTYPE;
    v_receipt accounting.period_command_receipts%ROWTYPE;
    v_actor_org_id uuid;
    v_event_id uuid:=uuidv7(); v_now timestamptz:=clock_timestamp();
    v_pending boolean:=false;
BEGIN
    IF NOT identity.has_live_account_permission(p_actor_account_id,p_session_id,p_credential_version,'finance.period.close') THEN
        RAISE EXCEPTION 'FiscalPeriod close permission denied.' USING ERRCODE='42501';
    END IF;
    -- Role membership is independently revalidated and share-locked; an ad-hoc
    -- User Grant cannot widen period close to an unapproved employee Role.
    IF NOT identity.is_product_owner_account(p_actor_account_id) THEN
        PERFORM 1
          FROM identity.account_roles AS account_role
          JOIN identity.roles AS role_row ON role_row.role_id=account_role.role_id
         WHERE account_role.account_id=p_actor_account_id
           AND role_row.role_key='accountant'
         FOR SHARE OF account_role,role_row;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'FiscalPeriod close is restricted to Accountant and Product Owner.' USING ERRCODE='42501';
        END IF;
    END IF;
    v_actor_org_id:=accounting.resolve_actor_organization_id(p_actor_account_id);
    IF p_command_id IS NULL OR p_command_id='00000000-0000-0000-0000-000000000000'::uuid
       OR p_period_id IS NULL OR p_period_id='00000000-0000-0000-0000-000000000000'::uuid
       OR p_expected_version IS NULL OR p_expected_version<=0
       OR p_request_sha256 IS NULL OR p_request_sha256 !~ '^[0-9a-f]{64}$'
       OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 3 AND 500
       OR p_bank_reconciled IS DISTINCT FROM TRUE
       OR p_cash_reconciled IS DISTINCT FROM TRUE
       OR p_party_subledgers_reconciled IS DISTINCT FROM TRUE
       OR p_inventory_reconciled IS DISTINCT FROM TRUE
       OR p_tax_reconciled IS DISTINCT FROM TRUE
       OR p_suspense_accounts_resolved IS DISTINCT FROM TRUE
       OR p_no_pending_journals IS DISTINCT FROM TRUE
       OR p_no_pending_approval_manual_journals IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'FiscalPeriod close requires eight positive controls and valid reason/version.' USING ERRCODE='23514';
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended('MDGSM.ACCOUNTING.PERIOD.COMMAND|'||p_command_id::text,0));
    SELECT * INTO v_receipt FROM accounting.period_command_receipts WHERE command_id=p_command_id FOR UPDATE;
    IF FOUND THEN
        IF v_receipt.operation<>'CLOSE' OR v_receipt.period_id<>p_period_id
           OR v_receipt.request_sha256<>p_request_sha256 THEN
            RAISE EXCEPTION 'FiscalPeriod command id was reused with a changed payload.' USING ERRCODE='23505';
        END IF;
        IF NOT EXISTS (
            SELECT 1 FROM accounting.fiscal_periods p
             WHERE p.period_id=p_period_id AND p.organization_id=v_actor_org_id
        ) THEN
            RAISE EXCEPTION 'FiscalPeriod close replay is outside the caller Organization scope.' USING ERRCODE='42501';
        END IF;
        RETURN QUERY SELECT 'REPLAYED',p.period_id,p.status,p.version
          FROM accounting.fiscal_periods p
         WHERE p.period_id=p_period_id AND p.organization_id=v_actor_org_id;
        RETURN;
    END IF;

    SELECT * INTO v_period FROM accounting.fiscal_periods WHERE fiscal_periods.period_id=p_period_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'FiscalPeriod was not found.' USING ERRCODE='P0002'; END IF;
    IF v_period.organization_id IS DISTINCT FROM v_actor_org_id THEN
        RAISE EXCEPTION 'FiscalPeriod close is outside the caller Organization scope.' USING ERRCODE='42501';
    END IF;
    IF v_period.status<>'Open' OR v_period.version<>p_expected_version THEN
        RAISE EXCEPTION 'FiscalPeriod status/version changed; reload before closing.' USING ERRCODE='40001';
    END IF;
    IF EXISTS (SELECT 1 FROM accounting.journals AS j WHERE j.fiscal_period_id=p_period_id AND j.status='DRAFT')
       OR EXISTS (SELECT 1 FROM accounting.opening_balance_documents AS d WHERE d.fiscal_period_id=p_period_id AND d.status='DRAFT') THEN
        RAISE EXCEPTION 'FiscalPeriod cannot close while draft Journals or opening-balance documents remain.' USING ERRCODE='23514';
    END IF;
    IF to_regclass('accounting.manual_journal_approval_requests') IS NOT NULL THEN
        EXECUTE 'SELECT EXISTS (SELECT 1 FROM accounting.manual_journal_approval_requests WHERE fiscal_period_id=$1 AND status IN (''PENDING'',''PENDING_APPROVAL'',''SUBMITTED''))'
           INTO v_pending USING p_period_id;
        IF v_pending THEN RAISE EXCEPTION 'FiscalPeriod cannot close while manual-journal approval is pending.' USING ERRCODE='23514'; END IF;
    END IF;

    INSERT INTO accounting.period_command_receipts(command_id,operation,period_id,request_sha256,result_version)
    VALUES(p_command_id,'CLOSE',p_period_id,p_request_sha256,v_period.version+1);
    INSERT INTO accounting.audit_outbox_events
        (event_id,event_type,aggregate_id,aggregate_version,actor_reference,correlation_reference,payload,created_at_utc)
    VALUES(v_event_id,'FiscalPeriodClosed',p_period_id,v_period.version+1,p_actor_account_id::text,p_command_id::text,
        jsonb_build_object('periodId',p_period_id,'fromStatus','Open','toStatus','Closed',
           'reason',p_reason,'version',v_period.version+1,
           'controls',jsonb_build_object('bankReconciled',p_bank_reconciled,'cashReconciled',p_cash_reconciled,
             'partySubledgersReconciled',p_party_subledgers_reconciled,'inventoryReconciled',p_inventory_reconciled,
             'taxReconciled',p_tax_reconciled,'suspenseAccountsResolved',p_suspense_accounts_resolved,
             'noPendingJournals',p_no_pending_journals,
             'noPendingApprovalManualJournals',p_no_pending_approval_manual_journals)),v_now);
    INSERT INTO accounting.audit_outbox_delivery(event_id) VALUES(v_event_id);
    INSERT INTO accounting.period_transition_events
        (transition_id,command_id,period_id,event_type,from_status,to_status,aggregate_version,
         requested_by_actor_reference,reason,occurred_at_utc,
         bank_reconciled,cash_reconciled,party_subledgers_reconciled,inventory_reconciled,
         tax_reconciled,suspense_accounts_resolved,no_pending_journals,no_pending_approval_manual_journals,
         audit_intent_id)
    VALUES(uuidv7(),p_command_id,p_period_id,'CLOSED','Open','Closed',v_period.version+1,
        p_actor_account_id::text,p_reason,v_now,p_bank_reconciled,p_cash_reconciled,p_party_subledgers_reconciled,
        p_inventory_reconciled,p_tax_reconciled,p_suspense_accounts_resolved,p_no_pending_journals,
        p_no_pending_approval_manual_journals,v_event_id);
    UPDATE accounting.fiscal_periods
       SET status='Closed',version=v_period.version+1,last_audit_event_id=NULL,
           last_changed_by=p_actor_account_id::text,last_changed_at_utc=v_now,last_audit_intent_id=v_event_id
     WHERE fiscal_periods.period_id=p_period_id;
    RETURN QUERY SELECT 'CLOSED',p_period_id,'Closed'::text,v_period.version+1;
END;
$$;

-- Requester must be a live Accountant/Owner with period-close authority; approval
-- is separately restricted to finance.period.reopen (Owner-only in the approved matrix).
CREATE FUNCTION accounting.request_fiscal_period_reopen(
    p_actor_account_id uuid,p_session_id uuid,p_credential_version bigint,
    p_command_id uuid,p_request_id uuid,p_period_id uuid,p_expected_version bigint,
    p_request_sha256 text,p_reason text
)
RETURNS TABLE(outcome text,request_id uuid,period_id uuid,version bigint)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog,accounting,identity,pg_temp
AS $$
DECLARE
    v_period accounting.fiscal_periods%ROWTYPE;
    v_receipt accounting.period_command_receipts%ROWTYPE;
    v_actor_org_id uuid;
    v_event_id uuid:=uuidv7(); v_now timestamptz:=clock_timestamp();
BEGIN
    IF NOT identity.has_live_account_permission(p_actor_account_id,p_session_id,p_credential_version,'finance.period.close') THEN
        RAISE EXCEPTION 'FiscalPeriod reopen request requires close/request authority.' USING ERRCODE='42501';
    END IF;
    -- finance.period.reopen is Owner-only. Therefore the only viable maker is an
    -- Accountant; allowing the single immutable Owner to make a request would
    -- create an approval that the same Owner is forbidden to perform.
    IF identity.is_product_owner_account(p_actor_account_id) THEN
        RAISE EXCEPTION 'The Product Owner cannot request a reopen that only the Product Owner may approve.' USING ERRCODE='42501';
    END IF;
    PERFORM 1
      FROM identity.account_roles AS account_role
      JOIN identity.roles AS role_row ON role_row.role_id=account_role.role_id
     WHERE account_role.account_id=p_actor_account_id
       AND role_row.role_key='accountant'
     FOR SHARE OF account_role,role_row;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'FiscalPeriod reopen request is restricted to Accountant makers.' USING ERRCODE='42501';
    END IF;
    v_actor_org_id:=accounting.resolve_actor_organization_id(p_actor_account_id);
    IF p_command_id IS NULL OR p_command_id='00000000-0000-0000-0000-000000000000'::uuid
       OR p_request_id IS NULL OR p_request_id='00000000-0000-0000-0000-000000000000'::uuid
       OR p_period_id IS NULL OR p_period_id='00000000-0000-0000-0000-000000000000'::uuid
       OR p_expected_version IS NULL OR p_expected_version<=0
       OR p_request_sha256 IS NULL OR p_request_sha256 !~ '^[0-9a-f]{64}$'
       OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 3 AND 500 THEN
        RAISE EXCEPTION 'FiscalPeriod reopen request is invalid.' USING ERRCODE='22023';
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended('MDGSM.ACCOUNTING.PERIOD.COMMAND|'||p_command_id::text,0));
    SELECT * INTO v_receipt FROM accounting.period_command_receipts WHERE command_id=p_command_id FOR UPDATE;
    IF FOUND THEN
        IF v_receipt.operation<>'REOPEN_REQUEST' OR v_receipt.period_id<>p_period_id
           OR v_receipt.request_sha256<>p_request_sha256
           OR NOT EXISTS (SELECT 1 FROM accounting.period_reopen_requests AS rr
                           WHERE rr.command_id=p_command_id AND rr.request_id=p_request_id
                             AND EXISTS (SELECT 1 FROM accounting.fiscal_periods fp
                                          WHERE fp.period_id=rr.period_id
                                            AND fp.organization_id=v_actor_org_id)) THEN
            RAISE EXCEPTION 'FiscalPeriod request command id was reused with a changed payload.' USING ERRCODE='23505';
        END IF;
        RETURN QUERY SELECT 'REPLAYED',r.request_id,r.period_id,r.expected_period_version
          FROM accounting.period_reopen_requests r
          JOIN accounting.fiscal_periods fp ON fp.period_id=r.period_id
         WHERE r.command_id=p_command_id AND fp.organization_id=v_actor_org_id;
        RETURN;
    END IF;

    SELECT * INTO v_period FROM accounting.fiscal_periods WHERE fiscal_periods.period_id=p_period_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'FiscalPeriod was not found.' USING ERRCODE='P0002'; END IF;
    IF v_period.organization_id IS DISTINCT FROM v_actor_org_id THEN
        RAISE EXCEPTION 'FiscalPeriod reopen request is outside the caller Organization scope.' USING ERRCODE='42501';
    END IF;
    IF v_period.status<>'Closed' OR v_period.version<>p_expected_version THEN
        RAISE EXCEPTION 'Only the exact current Closed period can be submitted for reopening.' USING ERRCODE='40001';
    END IF;
    IF EXISTS (
        SELECT 1 FROM accounting.period_reopen_requests r
         WHERE r.period_id=p_period_id
           AND r.expected_period_version=p_expected_version
           AND NOT EXISTS (
               SELECT 1 FROM accounting.period_reopen_request_events e
                WHERE e.request_id=r.request_id AND e.event_type IN ('APPROVED','REJECTED')
           )
    ) THEN
        RAISE EXCEPTION 'An undecided FiscalPeriod reopen request already exists for this exact version.' USING ERRCODE='23505';
    END IF;

    INSERT INTO accounting.period_command_receipts(command_id,operation,period_id,request_sha256,result_version)
    VALUES(p_command_id,'REOPEN_REQUEST',p_period_id,p_request_sha256,v_period.version);
    INSERT INTO accounting.audit_outbox_events
        (event_id,event_type,aggregate_id,aggregate_version,actor_reference,correlation_reference,payload,created_at_utc)
    VALUES(v_event_id,'FiscalPeriodReopenRequested',p_request_id,1,p_actor_account_id::text,p_command_id::text,
        jsonb_build_object('requestId',p_request_id,'periodId',p_period_id,'expectedVersion',p_expected_version,
                           'requestedBy',p_actor_account_id,'reason',p_reason),v_now);
    INSERT INTO accounting.audit_outbox_delivery(event_id) VALUES(v_event_id);
    INSERT INTO accounting.period_reopen_requests
        (request_id,command_id,period_id,expected_period_version,requested_by_account_id,reason,created_at_utc,audit_intent_id)
    VALUES(p_request_id,p_command_id,p_period_id,p_expected_version,p_actor_account_id,p_reason,v_now,v_event_id);
    INSERT INTO accounting.period_reopen_request_events
        (event_id,request_id,command_id,event_type,actor_account_id,reason,occurred_at_utc,audit_intent_id)
    VALUES(uuidv7(),p_request_id,p_command_id,'REQUESTED',p_actor_account_id,p_reason,v_now,v_event_id);
    RETURN QUERY SELECT 'REQUESTED',p_request_id,p_period_id,v_period.version;
END;
$$;

CREATE FUNCTION accounting.approve_fiscal_period_reopen(
    p_approver_account_id uuid,p_session_id uuid,p_credential_version bigint,
    p_command_id uuid,p_request_id uuid,p_request_sha256 text,p_reason text
)
RETURNS TABLE(outcome text,period_id uuid,status text,version bigint)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog,accounting,identity,pg_temp
AS $$
DECLARE
    v_request accounting.period_reopen_requests%ROWTYPE;
    v_period accounting.fiscal_periods%ROWTYPE;
    v_receipt accounting.period_command_receipts%ROWTYPE;
    v_actor_org_id uuid;
    v_approval_event_id uuid:=uuidv7(); v_reopened_event_id uuid:=uuidv7();
    v_now timestamptz:=clock_timestamp();
BEGIN
    IF NOT identity.is_product_owner_account(p_approver_account_id)
       OR NOT identity.has_live_account_permission(p_approver_account_id,p_session_id,p_credential_version,'finance.period.reopen') THEN
        RAISE EXCEPTION 'FiscalPeriod reopen approval is restricted to the live immutable Product Owner.' USING ERRCODE='42501';
    END IF;
    v_actor_org_id:=accounting.resolve_actor_organization_id(p_approver_account_id);
    IF p_command_id IS NULL OR p_command_id='00000000-0000-0000-0000-000000000000'::uuid
       OR p_request_id IS NULL OR p_request_id='00000000-0000-0000-0000-000000000000'::uuid
       OR p_request_sha256 IS NULL OR p_request_sha256 !~ '^[0-9a-f]{64}$'
       OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 3 AND 500 THEN
        RAISE EXCEPTION 'FiscalPeriod reopen approval is invalid.' USING ERRCODE='22023';
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended('MDGSM.ACCOUNTING.PERIOD.COMMAND|'||p_command_id::text,0));
    SELECT * INTO v_receipt FROM accounting.period_command_receipts WHERE command_id=p_command_id FOR UPDATE;
    IF FOUND THEN
        IF v_receipt.operation<>'REOPEN_APPROVAL' OR v_receipt.request_sha256<>p_request_sha256
           OR NOT EXISTS (SELECT 1 FROM accounting.period_reopen_request_events
                           WHERE command_id=p_command_id AND request_id=p_request_id AND event_type='APPROVED') THEN
            RAISE EXCEPTION 'FiscalPeriod approval command id was reused with a changed payload.' USING ERRCODE='23505';
        END IF;
        IF NOT EXISTS (
            SELECT 1 FROM accounting.fiscal_periods p
             WHERE p.period_id=v_receipt.period_id AND p.organization_id=v_actor_org_id
        ) THEN
            RAISE EXCEPTION 'FiscalPeriod reopen approval replay is outside the Owner Organization scope.' USING ERRCODE='42501';
        END IF;
        RETURN QUERY SELECT 'REPLAYED',p.period_id,p.status,p.version
          FROM accounting.fiscal_periods p
         WHERE p.period_id=v_receipt.period_id AND p.organization_id=v_actor_org_id;
        RETURN;
    END IF;

    SELECT * INTO v_request FROM accounting.period_reopen_requests WHERE request_id=p_request_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'FiscalPeriod reopen request was not found.' USING ERRCODE='P0002'; END IF;
    SELECT * INTO v_period FROM accounting.fiscal_periods WHERE fiscal_periods.period_id=v_request.period_id FOR UPDATE;
    IF NOT FOUND OR v_period.organization_id IS DISTINCT FROM v_actor_org_id THEN
        RAISE EXCEPTION 'FiscalPeriod reopen approval is outside the Owner Organization scope.' USING ERRCODE='42501';
    END IF;
    SELECT * INTO v_request FROM accounting.period_reopen_requests WHERE request_id=p_request_id FOR UPDATE;
    IF v_request.requested_by_account_id=p_approver_account_id THEN
        RAISE EXCEPTION 'Reopen requester cannot approve their own request.' USING ERRCODE='23514';
    END IF;
    IF EXISTS (SELECT 1 FROM accounting.period_reopen_request_events
                WHERE request_id=p_request_id AND event_type IN ('APPROVED','REJECTED')) THEN
        RAISE EXCEPTION 'FiscalPeriod reopen request has already been decided.' USING ERRCODE='40001';
    END IF;
    IF v_period.status<>'Closed' OR v_period.version<>v_request.expected_period_version THEN
        RAISE EXCEPTION 'FiscalPeriod changed after reopen request; submit a new request.' USING ERRCODE='40001';
    END IF;

    INSERT INTO accounting.period_command_receipts(command_id,operation,period_id,request_sha256,result_version)
    VALUES(p_command_id,'REOPEN_APPROVAL',v_period.period_id,p_request_sha256,v_period.version+1);
    INSERT INTO accounting.audit_outbox_events
        (event_id,event_type,aggregate_id,aggregate_version,actor_reference,correlation_reference,payload,created_at_utc)
    VALUES(v_approval_event_id,'FiscalPeriodReopenApproved',p_request_id,2,p_approver_account_id::text,p_command_id::text,
        jsonb_build_object('requestId',p_request_id,'periodId',v_period.period_id,
                           'requestedBy',v_request.requested_by_account_id,'approvedBy',p_approver_account_id,'reason',p_reason),v_now);
    INSERT INTO accounting.audit_outbox_delivery(event_id) VALUES(v_approval_event_id);
    INSERT INTO accounting.period_reopen_request_events
        (event_id,request_id,command_id,event_type,actor_account_id,reason,occurred_at_utc,audit_intent_id)
    VALUES(uuidv7(),p_request_id,p_command_id,'APPROVED',p_approver_account_id,p_reason,v_now,v_approval_event_id);

    INSERT INTO accounting.audit_outbox_events
        (event_id,event_type,aggregate_id,aggregate_version,actor_reference,correlation_reference,payload,created_at_utc)
    VALUES(v_reopened_event_id,'FiscalPeriodReopened',v_period.period_id,v_period.version+1,
        p_approver_account_id::text,p_command_id::text,
        jsonb_build_object('periodId',v_period.period_id,'requestId',p_request_id,
                           'fromStatus','Closed','toStatus','Open','requestedBy',v_request.requested_by_account_id,
                           'approvedBy',p_approver_account_id,'reason',p_reason,'version',v_period.version+1),v_now);
    INSERT INTO accounting.audit_outbox_delivery(event_id) VALUES(v_reopened_event_id);
    INSERT INTO accounting.period_transition_events
        (transition_id,command_id,period_id,reopen_request_id,event_type,from_status,to_status,aggregate_version,
         requested_by_actor_reference,approved_by_actor_reference,reason,occurred_at_utc,audit_intent_id)
    VALUES(uuidv7(),p_command_id,v_period.period_id,p_request_id,'REOPENED','Closed','Open',
        v_period.version+1,v_request.requested_by_account_id::text,p_approver_account_id::text,p_reason,v_now,v_reopened_event_id);
    UPDATE accounting.fiscal_periods
       SET status='Open',version=v_period.version+1,last_audit_event_id=NULL,
           last_changed_by=p_approver_account_id::text,last_changed_at_utc=v_now,last_audit_intent_id=v_reopened_event_id
     WHERE fiscal_periods.period_id=v_period.period_id;
    RETURN QUERY SELECT 'REOPENED',v_period.period_id,'Open'::text,v_period.version+1;
END;
$$;

CREATE FUNCTION accounting.reject_fiscal_period_reopen(
    p_approver_account_id uuid,p_session_id uuid,p_credential_version bigint,
    p_command_id uuid,p_request_id uuid,p_request_sha256 text,p_reason text
)
RETURNS TABLE(outcome text,request_id uuid,period_id uuid,version bigint)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog,accounting,identity,pg_temp
AS $$
DECLARE v_request accounting.period_reopen_requests%ROWTYPE;
        v_receipt accounting.period_command_receipts%ROWTYPE;
        v_actor_org_id uuid;
        v_event_id uuid:=uuidv7(); v_now timestamptz:=clock_timestamp();
BEGIN
    IF NOT identity.is_product_owner_account(p_approver_account_id)
       OR NOT identity.has_live_account_permission(p_approver_account_id,p_session_id,p_credential_version,'finance.period.reopen') THEN
        RAISE EXCEPTION 'FiscalPeriod reopen rejection is restricted to the live immutable Product Owner.' USING ERRCODE='42501';
    END IF;
    v_actor_org_id:=accounting.resolve_actor_organization_id(p_approver_account_id);
    IF p_command_id IS NULL OR p_command_id='00000000-0000-0000-0000-000000000000'::uuid
       OR p_request_id IS NULL OR p_request_id='00000000-0000-0000-0000-000000000000'::uuid
       OR p_request_sha256 IS NULL OR p_request_sha256 !~ '^[0-9a-f]{64}$'
       OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 3 AND 500 THEN
        RAISE EXCEPTION 'FiscalPeriod reopen rejection is invalid.' USING ERRCODE='22023';
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended('MDGSM.ACCOUNTING.PERIOD.COMMAND|'||p_command_id::text,0));
    SELECT * INTO v_receipt FROM accounting.period_command_receipts WHERE command_id=p_command_id FOR UPDATE;
    IF FOUND THEN
        IF v_receipt.operation<>'REOPEN_REJECTION' OR v_receipt.request_sha256<>p_request_sha256
           OR NOT EXISTS (SELECT 1 FROM accounting.period_reopen_request_events AS re
                           WHERE re.command_id=p_command_id AND re.request_id=p_request_id AND re.event_type='REJECTED') THEN
            RAISE EXCEPTION 'FiscalPeriod rejection command id was reused with a changed payload.' USING ERRCODE='23505';
        END IF;
        IF NOT EXISTS (
            SELECT 1
              FROM accounting.period_reopen_request_events e
              JOIN accounting.period_reopen_requests r USING(request_id)
              JOIN accounting.fiscal_periods p ON p.period_id=r.period_id
             WHERE e.command_id=p_command_id AND r.request_id=p_request_id
               AND p.organization_id=v_actor_org_id
        ) THEN
            RAISE EXCEPTION 'FiscalPeriod reopen rejection replay is outside the Owner Organization scope.' USING ERRCODE='42501';
        END IF;
        RETURN QUERY SELECT 'REPLAYED',e.request_id,r.period_id,v_receipt.result_version
          FROM accounting.period_reopen_request_events e
          JOIN accounting.period_reopen_requests r USING(request_id)
          JOIN accounting.fiscal_periods p ON p.period_id=r.period_id
         WHERE e.command_id=p_command_id AND p.organization_id=v_actor_org_id;
        RETURN;
    END IF;
    SELECT * INTO v_request FROM accounting.period_reopen_requests AS rr WHERE rr.request_id=p_request_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'FiscalPeriod reopen request was not found.' USING ERRCODE='P0002'; END IF;
    IF NOT EXISTS (
        SELECT 1 FROM accounting.fiscal_periods p
         WHERE p.period_id=v_request.period_id AND p.organization_id=v_actor_org_id
    ) THEN
        RAISE EXCEPTION 'FiscalPeriod reopen rejection is outside the Owner Organization scope.' USING ERRCODE='42501';
    END IF;
    IF v_request.requested_by_account_id=p_approver_account_id THEN
        RAISE EXCEPTION 'Reopen requester cannot reject their own request.' USING ERRCODE='23514';
    END IF;
    IF EXISTS (SELECT 1 FROM accounting.period_reopen_request_events AS re
                WHERE re.request_id=p_request_id AND re.event_type IN ('APPROVED','REJECTED')) THEN
        RAISE EXCEPTION 'FiscalPeriod reopen request has already been decided.' USING ERRCODE='40001';
    END IF;
    INSERT INTO accounting.period_command_receipts(command_id,operation,period_id,request_sha256,result_version)
    VALUES(p_command_id,'REOPEN_REJECTION',v_request.period_id,p_request_sha256,v_request.expected_period_version);
    INSERT INTO accounting.audit_outbox_events
        (event_id,event_type,aggregate_id,aggregate_version,actor_reference,correlation_reference,payload,created_at_utc)
    VALUES(v_event_id,'FiscalPeriodReopenRejected',p_request_id,2,p_approver_account_id::text,p_command_id::text,
        jsonb_build_object('requestId',p_request_id,'periodId',v_request.period_id,
                           'requestedBy',v_request.requested_by_account_id,'rejectedBy',p_approver_account_id,'reason',p_reason),v_now);
    INSERT INTO accounting.audit_outbox_delivery(event_id) VALUES(v_event_id);
    INSERT INTO accounting.period_reopen_request_events
        (event_id,request_id,command_id,event_type,actor_account_id,reason,occurred_at_utc,audit_intent_id)
    VALUES(uuidv7(),p_request_id,p_command_id,'REJECTED',p_approver_account_id,p_reason,v_now,v_event_id);
    RETURN QUERY SELECT 'REJECTED',p_request_id,v_request.period_id,v_request.expected_period_version;
END;
$$;

ALTER TABLE accounting.period_command_receipts OWNER TO mdgsm_schema_owner;
ALTER TABLE accounting.period_transition_events OWNER TO mdgsm_schema_owner;
ALTER TABLE accounting.period_reopen_requests OWNER TO mdgsm_schema_owner;
ALTER TABLE accounting.period_reopen_request_events OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.resolve_actor_organization_id(uuid) OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.record_initial_fiscal_period_history(uuid) OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.record_initial_fiscal_period_history_after_receipt() OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.guard_fiscal_period_transition_event_insert() OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.guard_fiscal_period_update() OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.guard_period_reopen_request_insert() OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.guard_period_reopen_request_event_insert() OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.create_fiscal_period(uuid,uuid,bigint,uuid,uuid,integer,date,date,text,text) OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.close_fiscal_period(uuid,uuid,bigint,uuid,uuid,bigint,text,text,boolean,boolean,boolean,boolean,boolean,boolean,boolean,boolean) OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.request_fiscal_period_reopen(uuid,uuid,bigint,uuid,uuid,uuid,bigint,text,text) OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.approve_fiscal_period_reopen(uuid,uuid,bigint,uuid,uuid,text,text) OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.reject_fiscal_period_reopen(uuid,uuid,bigint,uuid,uuid,text,text) OWNER TO mdgsm_schema_owner;

REVOKE ALL ON TABLE accounting.period_command_receipts,accounting.period_transition_events,
    accounting.period_reopen_requests,accounting.period_reopen_request_events FROM PUBLIC;
REVOKE ALL ON FUNCTION
    accounting.resolve_actor_organization_id(uuid),
    accounting.record_initial_fiscal_period_history(uuid),
    accounting.record_initial_fiscal_period_history_after_receipt(),
    accounting.guard_fiscal_period_transition_event_insert(),
    accounting.guard_fiscal_period_update(),
    accounting.guard_period_reopen_request_insert(),
    accounting.guard_period_reopen_request_event_insert(),
    accounting.create_fiscal_period(uuid,uuid,bigint,uuid,uuid,integer,date,date,text,text),
    accounting.close_fiscal_period(uuid,uuid,bigint,uuid,uuid,bigint,text,text,boolean,boolean,boolean,boolean,boolean,boolean,boolean,boolean),
    accounting.request_fiscal_period_reopen(uuid,uuid,bigint,uuid,uuid,uuid,bigint,text,text),
    accounting.approve_fiscal_period_reopen(uuid,uuid,bigint,uuid,uuid,text,text),
    accounting.reject_fiscal_period_reopen(uuid,uuid,bigint,uuid,uuid,text,text)
FROM PUBLIC;

REVOKE UPDATE,DELETE,TRUNCATE ON TABLE accounting.fiscal_periods FROM PUBLIC;

COMMENT ON TABLE accounting.period_transition_events IS
    'Accounting-owned append-only FiscalPeriod lifecycle history; every transition is linked to an immutable receipt and same-transaction AuditIntent.';
COMMENT ON TABLE accounting.period_reopen_requests IS
    'Immutable FiscalPeriod reopen requests; the requester cannot approve or reject their own request.';
COMMENT ON TABLE accounting.period_reopen_request_events IS
    'Append-only reopen request, approval and rejection decision history.';
COMMENT ON COLUMN accounting.fiscal_periods.last_audit_intent_id IS
    'Accounting-local immutable Outbox AuditIntent for the latest status transition; canonical AuditSecurity AuditEvent remains a separately delivered fact.';
