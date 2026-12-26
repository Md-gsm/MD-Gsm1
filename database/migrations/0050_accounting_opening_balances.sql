-- Migration 0050: Accounting opening-balance documents and the first transactional Journal writer boundary.
-- Owner scope: financial opening balances only. General FE Posting, Tax, Inventory opening,
-- runtime grants/principals, credentials and production application are intentionally excluded.
-- Depends on the immutable COA registry/definitions and the Accounting-owned FiscalPeriod from 0009.

DO $preflight$
BEGIN
    IF to_regclass('accounting.fiscal_periods') IS NULL
       OR to_regclass('accounting.coa_account_registry') IS NULL
       OR to_regclass('accounting.coa_account_definitions') IS NULL
       OR to_regclass('accounting.coa_current_account_definitions') IS NULL
       OR to_regclass('accounting.coa_decision_evidence') IS NULL
       OR to_regclass('accounting.coa_current_account_tree') IS NULL THEN
        RAISE EXCEPTION 'Migration 0050 requires Accounting FiscalPeriod and COA 0037-0043 foundations.'
            USING ERRCODE='55000';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_account_registry WHERE record_kind='ACCOUNT' AND account_id IS NOT NULL)<>81
       OR (SELECT count(*) FROM accounting.coa_account_registry
            WHERE account_code='110809' AND record_kind='PROHIBITED_IDENTIFIER' AND account_id IS NULL)<>1
       OR to_regclass('accounting.opening_balance_documents') IS NOT NULL
       OR to_regclass('accounting.journals') IS NOT NULL THEN
        RAISE EXCEPTION 'Migration 0050 requires the exact 81-account COA registry and must not overwrite an existing Journal implementation.'
            USING ERRCODE='23514';
    END IF;
END;
$preflight$;

-- Explicit, version-bound opening-only eligibility. This does not mutate or relax
-- coa_account_definitions.posting_eligibility/postable/direct_posting_allowed.
CREATE TABLE accounting.opening_balance_account_eligibility (
    account_code varchar(6) NOT NULL,
    account_definition_version integer NOT NULL CHECK (account_definition_version > 0),
    eligibility_version integer NOT NULL CHECK (eligibility_version > 0),
    disposition text NOT NULL CHECK (disposition IN ('ALLOW','BLOCK')),
    opening_normal_side text NULL CHECK (opening_normal_side IN ('DEBIT','CREDIT','EITHER')),
    decision_ref text NOT NULL,
    decision_version smallint NOT NULL CHECK (decision_version > 0),
    source_ref text NOT NULL CHECK (btrim(source_ref) <> ''),
    source_sha256 char(64) NOT NULL CHECK (source_sha256 ~ '^[0-9a-f]{64}$'),
    source_locator text NOT NULL CHECK (btrim(source_locator) <> ''),
    rationale text NOT NULL CHECK (btrim(rationale) <> ''),
    recorded_by text NOT NULL CHECK (btrim(recorded_by) <> ''),
    approved_by text NOT NULL CHECK (btrim(approved_by) <> ''),
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (account_code, account_definition_version, eligibility_version),
    FOREIGN KEY (account_code) REFERENCES accounting.coa_account_registry(account_code) ON DELETE RESTRICT,
    FOREIGN KEY (account_code, account_definition_version)
        REFERENCES accounting.coa_account_definitions(account_code, definition_version) ON DELETE RESTRICT,
    FOREIGN KEY (decision_ref, decision_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref, decision_version) ON DELETE RESTRICT,
    CONSTRAINT ck_opening_balance_eligibility_account
        CHECK (account_code <> '110809'),
    CONSTRAINT ck_opening_balance_eligibility_side
        CHECK (
            (disposition='ALLOW' AND opening_normal_side IS NOT NULL)
            OR (disposition='BLOCK' AND opening_normal_side IS NULL)
        ),
    CONSTRAINT ck_opening_balance_eligibility_time
        CHECK (isfinite(recorded_at_utc))
);

CREATE INDEX ix_opening_balance_eligibility_current
    ON accounting.opening_balance_account_eligibility
       (account_code, account_definition_version, eligibility_version DESC);

CREATE FUNCTION accounting.opening_balance_guard_eligibility_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
DECLARE
    v_account_id uuid;
    v_record_kind text;
    v_account_status text;
    v_canonical_status text;
    v_nature text;
    v_normal_balance text;
    v_latest_definition integer;
    v_evidence_status text;
    v_evidence_sha char(64);
    v_previous_version integer;
    v_has_children boolean;
BEGIN
    PERFORM pg_advisory_xact_lock(hashtext(NEW.account_code), 50050);

    SELECT r.account_id, r.record_kind, d.account_status, d.normal_balance, d.definition_version,
           d.nature, d.canonical_status
      INTO v_account_id, v_record_kind, v_account_status, v_normal_balance, v_latest_definition,
           v_nature, v_canonical_status
      FROM accounting.coa_account_registry r
      JOIN accounting.coa_account_definitions d ON d.account_code=r.account_code
     WHERE r.account_code=NEW.account_code
       AND d.definition_version=NEW.account_definition_version
       AND d.definition_version=(
           SELECT max(current_definition.definition_version)
             FROM accounting.coa_account_definitions current_definition
            WHERE current_definition.account_code=NEW.account_code
       )
     FOR KEY SHARE OF r, d;

    IF NOT FOUND OR v_record_kind IS DISTINCT FROM 'ACCOUNT'
       OR v_account_id IS NULL OR v_account_status IS DISTINCT FROM 'ACTIVE'
       OR v_latest_definition IS DISTINCT FROM NEW.account_definition_version THEN
        RAISE EXCEPTION 'Opening-balance eligibility requires the current ACTIVE usable COA account definition.'
            USING ERRCODE='23514';
    END IF;

    IF NEW.disposition='ALLOW' THEN
        SELECT coalesce(t.has_children, true)
          INTO v_has_children
          FROM accounting.coa_current_account_tree t
         WHERE t.node_kind='ACCOUNT' AND t.account_code=NEW.account_code;
        IF NOT FOUND OR v_has_children THEN
            RAISE EXCEPTION 'Opening-balance eligibility is limited to explicit leaf accounts; summary accounts are rejected.'
                USING ERRCODE='23514';
        END IF;

        -- Opening-balance ALLOW is a separate, narrow release. It still requires a
        -- source-backed canonical nature/normal side and a ControlOnly account;
        -- ACTIVE lifecycle alone is never sufficient and DesignOnly/unresolved
        -- classifications cannot be promoted by an opening-balance decision.
        IF v_nature IS NULL OR v_normal_balance IS NULL
           OR v_canonical_status IS DISTINCT FROM 'CONTROL_ONLY' THEN
            RAISE EXCEPTION 'Opening-balance ALLOW requires a ControlOnly leaf with resolved canonical Nature and NormalBalance.'
                USING ERRCODE='23514';
        END IF;
    END IF;

    SELECT evidence_status, source_sha256
      INTO v_evidence_status, v_evidence_sha
      FROM accounting.coa_decision_evidence
     WHERE decision_ref=NEW.decision_ref
       AND decision_version=NEW.decision_version
     FOR KEY SHARE;

    IF NOT FOUND OR v_evidence_status IS DISTINCT FROM 'OWNER_DECISION_RECORDED'
       OR v_evidence_sha IS NULL OR v_evidence_sha !~ '^[0-9a-f]{64}$' THEN
        RAISE EXCEPTION 'Opening-balance eligibility requires recorded owner-decision evidence with a verified source digest.'
            USING ERRCODE='23514';
    END IF;

    IF v_normal_balance IN ('DEBIT','CREDIT')
       AND NEW.disposition='ALLOW'
       AND NEW.opening_normal_side IS DISTINCT FROM v_normal_balance THEN
        RAISE EXCEPTION 'Opening-balance side conflicts with the current canonical NormalBalance; no inference or override is allowed.'
            USING ERRCODE='23514';
    END IF;
    IF v_normal_balance='EITHER'
       AND NEW.disposition='ALLOW'
       AND NEW.opening_normal_side IS DISTINCT FROM 'EITHER' THEN
        RAISE EXCEPTION 'An EITHER canonical balance must remain EITHER in the opening-balance decision.'
            USING ERRCODE='23514';
    END IF;

    SELECT coalesce(max(eligibility_version),0)
      INTO v_previous_version
      FROM accounting.opening_balance_account_eligibility
     WHERE account_code=NEW.account_code
       AND account_definition_version=NEW.account_definition_version;
    IF NEW.eligibility_version <> v_previous_version + 1 THEN
        RAISE EXCEPTION 'Opening-balance eligibility versions must advance exactly once; expected %, received %.',
            v_previous_version + 1, NEW.eligibility_version
            USING ERRCODE='23514';
    END IF;

    IF NEW.source_sha256 IS DISTINCT FROM v_evidence_sha THEN
        RAISE EXCEPTION 'Opening-balance eligibility source digest must match the owner-decision evidence digest.'
            USING ERRCODE='23514';
    END IF;

    RETURN NEW;
END;
$$;

CREATE FUNCTION accounting.opening_balance_reject_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
BEGIN
    RAISE EXCEPTION 'Accounting opening-balance financial facts are append-only; corrections require a linked new document.'
        USING ERRCODE='55000';
END;
$$;

CREATE FUNCTION accounting.opening_balance_reject_truncate()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
BEGIN
    RAISE EXCEPTION 'Accounting opening-balance financial evidence cannot be truncated.'
        USING ERRCODE='55000';
END;
$$;

CREATE TRIGGER tr_opening_balance_eligibility_guard
BEFORE INSERT ON accounting.opening_balance_account_eligibility
FOR EACH ROW EXECUTE FUNCTION accounting.opening_balance_guard_eligibility_insert();

CREATE TRIGGER tr_opening_balance_eligibility_immutable
BEFORE UPDATE OR DELETE ON accounting.opening_balance_account_eligibility
FOR EACH ROW EXECUTE FUNCTION accounting.opening_balance_reject_mutation();

CREATE TRIGGER tr_opening_balance_eligibility_no_truncate
BEFORE TRUNCATE ON accounting.opening_balance_account_eligibility
FOR EACH STATEMENT EXECUTE FUNCTION accounting.opening_balance_reject_truncate();

CREATE VIEW accounting.opening_balance_current_account_eligibility AS
SELECT DISTINCT ON (e.account_code)
       e.account_code, r.account_id, e.account_definition_version, e.eligibility_version,
       e.disposition, e.opening_normal_side, e.decision_ref, e.decision_version,
       e.source_ref, e.source_sha256, e.source_locator
  FROM accounting.opening_balance_account_eligibility e
  JOIN accounting.coa_account_registry r ON r.account_code=e.account_code AND r.record_kind='ACCOUNT'
  JOIN accounting.coa_current_account_definitions d
    ON d.account_code=e.account_code AND d.definition_version=e.account_definition_version
  JOIN accounting.coa_current_account_tree t
    ON t.node_kind='ACCOUNT' AND t.account_code=e.account_code AND t.has_children IS FALSE
 WHERE d.account_status='ACTIVE'
 ORDER BY e.account_code, e.account_definition_version DESC, e.eligibility_version DESC;

CREATE TABLE accounting.opening_balance_documents (
    document_id uuid PRIMARY KEY,
    organization_id uuid NOT NULL,
    fiscal_period_id uuid NOT NULL,
    document_kind text NOT NULL CHECK (document_kind IN ('OPENING','CORRECTION','REVERSAL')),
    document_date date NOT NULL,
    source_document_reference text NOT NULL CHECK (btrim(source_document_reference) <> ''),
    status text NOT NULL CHECK (status IN ('DRAFT','FINALIZED')),
    correction_of_document_id uuid NULL,
    reversal_of_document_id uuid NULL,
    created_by text NOT NULL CHECK (btrim(created_by) <> ''),
    created_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    created_audit_intent_id uuid NOT NULL,
    finalized_by text NULL,
    finalized_at_utc timestamptz NULL,
    finalized_audit_intent_id uuid NULL,
    version bigint NOT NULL DEFAULT 1 CHECK (version > 0),
    CONSTRAINT uq_opening_balance_document_scope UNIQUE (document_id, organization_id, fiscal_period_id),
    CONSTRAINT fk_opening_balance_document_period
        FOREIGN KEY (organization_id, fiscal_period_id)
        REFERENCES accounting.fiscal_periods(organization_id, period_id) ON DELETE RESTRICT,
    CONSTRAINT fk_opening_balance_document_correction
        FOREIGN KEY (correction_of_document_id) REFERENCES accounting.opening_balance_documents(document_id) ON DELETE RESTRICT,
    CONSTRAINT fk_opening_balance_document_reversal
        FOREIGN KEY (reversal_of_document_id) REFERENCES accounting.opening_balance_documents(document_id) ON DELETE RESTRICT,
    CONSTRAINT ck_opening_balance_document_relation
        CHECK (
            (document_kind='OPENING' AND correction_of_document_id IS NULL AND reversal_of_document_id IS NULL)
            OR (document_kind='CORRECTION' AND correction_of_document_id IS NOT NULL AND reversal_of_document_id IS NULL)
            OR (document_kind='REVERSAL' AND correction_of_document_id IS NULL AND reversal_of_document_id IS NOT NULL)
        ),
    CONSTRAINT ck_opening_balance_document_state
        CHECK (
            (status='DRAFT' AND finalized_by IS NULL AND finalized_at_utc IS NULL AND finalized_audit_intent_id IS NULL)
            OR (status='FINALIZED' AND finalized_by IS NOT NULL AND btrim(finalized_by)<>'' AND
                finalized_at_utc IS NOT NULL AND isfinite(finalized_at_utc) AND finalized_audit_intent_id IS NOT NULL)
        ),
    CONSTRAINT ck_opening_balance_document_created_time CHECK (isfinite(created_at_utc)),
    CONSTRAINT ck_opening_balance_document_date CHECK (isfinite(document_date))
);

CREATE UNIQUE INDEX uq_opening_balance_one_opening_per_org_period
    ON accounting.opening_balance_documents(organization_id, fiscal_period_id)
    WHERE document_kind='OPENING';

CREATE UNIQUE INDEX uq_opening_balance_one_reversal_per_document
    ON accounting.opening_balance_documents(reversal_of_document_id)
    WHERE document_kind='REVERSAL';

CREATE INDEX ix_opening_balance_documents_period
    ON accounting.opening_balance_documents(organization_id, fiscal_period_id, document_date);

CREATE TABLE accounting.opening_balance_document_lines (
    document_line_id uuid PRIMARY KEY,
    document_id uuid NOT NULL REFERENCES accounting.opening_balance_documents(document_id) ON DELETE RESTRICT,
    line_number integer NOT NULL CHECK (line_number > 0),
    account_code varchar(6) NOT NULL REFERENCES accounting.coa_account_registry(account_code) ON DELETE RESTRICT,
    account_id uuid NOT NULL,
    account_definition_version integer NOT NULL CHECK (account_definition_version > 0),
    account_definition_snapshot jsonb NOT NULL CHECK (jsonb_typeof(account_definition_snapshot)='object'),
    balance_side text NOT NULL CHECK (balance_side IN ('DEBIT','CREDIT')),
    amount_irr bigint NOT NULL CHECK (amount_irr > 0),
    source_balance_reference text NOT NULL CHECK (btrim(source_balance_reference) <> ''),
    dimensions jsonb NULL CHECK (dimensions IS NULL OR jsonb_typeof(dimensions)='object'),
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    CONSTRAINT uq_opening_balance_document_line_number UNIQUE (document_id, line_number),
    CONSTRAINT fk_opening_balance_line_account_definition
        FOREIGN KEY (account_code, account_definition_version)
        REFERENCES accounting.coa_account_definitions(account_code, definition_version) ON DELETE RESTRICT,
    CONSTRAINT ck_opening_balance_line_not_prohibited CHECK (account_code <> '110809'),
    CONSTRAINT ck_opening_balance_line_time CHECK (isfinite(recorded_at_utc))
);

CREATE INDEX ix_opening_balance_document_lines_account
    ON accounting.opening_balance_document_lines(account_code, account_definition_version);

CREATE TABLE accounting.journals (
    journal_id uuid PRIMARY KEY,
    source_document_id uuid NOT NULL UNIQUE
        REFERENCES accounting.opening_balance_documents(document_id) ON DELETE RESTRICT,
    organization_id uuid NOT NULL,
    fiscal_period_id uuid NOT NULL,
    journal_date date NOT NULL,
    journal_kind text NOT NULL CHECK (journal_kind IN ('OPENING','CORRECTION','REVERSAL')),
    idempotency_key char(64) NOT NULL UNIQUE CHECK (idempotency_key ~ '^[0-9a-f]{64}$'),
    payload_sha256 char(64) NOT NULL CHECK (payload_sha256 ~ '^[0-9a-f]{64}$'),
    status text NOT NULL CHECK (status IN ('DRAFT','FINALIZED')),
    created_by text NOT NULL CHECK (btrim(created_by) <> ''),
    created_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    created_audit_intent_id uuid NOT NULL,
    finalized_by text NULL,
    finalized_at_utc timestamptz NULL,
    finalized_audit_intent_id uuid NULL,
    version bigint NOT NULL DEFAULT 1 CHECK (version > 0),
    CONSTRAINT fk_accounting_journal_period
        FOREIGN KEY (organization_id, fiscal_period_id)
        REFERENCES accounting.fiscal_periods(organization_id, period_id) ON DELETE RESTRICT,
    CONSTRAINT ck_accounting_journal_state
        CHECK (
            (status='DRAFT' AND finalized_by IS NULL AND finalized_at_utc IS NULL AND finalized_audit_intent_id IS NULL)
            OR (status='FINALIZED' AND finalized_by IS NOT NULL AND btrim(finalized_by)<>'' AND
                finalized_at_utc IS NOT NULL AND isfinite(finalized_at_utc) AND finalized_audit_intent_id IS NOT NULL)
        ),
    CONSTRAINT ck_accounting_journal_date CHECK (isfinite(journal_date)),
    CONSTRAINT ck_accounting_journal_created_time CHECK (isfinite(created_at_utc))
);

CREATE INDEX ix_accounting_journals_period_date
    ON accounting.journals(organization_id, fiscal_period_id, journal_date, status);

CREATE TABLE accounting.journal_lines (
    journal_line_id uuid PRIMARY KEY,
    journal_id uuid NOT NULL REFERENCES accounting.journals(journal_id) ON DELETE RESTRICT,
    source_document_line_id uuid NOT NULL UNIQUE
        REFERENCES accounting.opening_balance_document_lines(document_line_id) ON DELETE RESTRICT,
    line_number integer NOT NULL CHECK (line_number > 0),
    account_code varchar(6) NOT NULL REFERENCES accounting.coa_account_registry(account_code) ON DELETE RESTRICT,
    account_id uuid NOT NULL,
    account_definition_version integer NOT NULL CHECK (account_definition_version > 0),
    account_definition_snapshot jsonb NOT NULL CHECK (jsonb_typeof(account_definition_snapshot)='object'),
    debit_irr bigint NOT NULL DEFAULT 0 CHECK (debit_irr >= 0),
    credit_irr bigint NOT NULL DEFAULT 0 CHECK (credit_irr >= 0),
    dimensions jsonb NULL CHECK (dimensions IS NULL OR jsonb_typeof(dimensions)='object'),
    CONSTRAINT uq_accounting_journal_line_number UNIQUE (journal_id, line_number),
    CONSTRAINT fk_accounting_journal_line_definition
        FOREIGN KEY (account_code, account_definition_version)
        REFERENCES accounting.coa_account_definitions(account_code, definition_version) ON DELETE RESTRICT,
    CONSTRAINT ck_accounting_journal_line_not_prohibited CHECK (account_code <> '110809'),
    CONSTRAINT ck_accounting_journal_line_one_side CHECK ((debit_irr > 0 AND credit_irr = 0) OR (credit_irr > 0 AND debit_irr = 0))
);

CREATE INDEX ix_accounting_journal_lines_account
    ON accounting.journal_lines(account_code, journal_id);

CREATE TABLE accounting.opening_balance_command_receipts (
    idempotency_key char(64) PRIMARY KEY CHECK (idempotency_key ~ '^[0-9a-f]{64}$'),
    command_id uuid NOT NULL UNIQUE,
    document_id uuid NOT NULL UNIQUE
        REFERENCES accounting.opening_balance_documents(document_id) ON DELETE RESTRICT,
    payload_sha256 char(64) NOT NULL CHECK (payload_sha256 ~ '^[0-9a-f]{64}$'),
    created_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    CONSTRAINT ck_opening_balance_receipt_time CHECK (isfinite(created_at_utc))
);

CREATE TABLE accounting.opening_balance_document_history (
    history_id uuid PRIMARY KEY,
    document_id uuid NOT NULL REFERENCES accounting.opening_balance_documents(document_id) ON DELETE RESTRICT,
    event_type text NOT NULL CHECK (event_type IN ('CREATED','FINALIZED','CORRECTED','REVERSED')),
    from_status text NULL CHECK (from_status IS NULL OR from_status IN ('DRAFT','FINALIZED')),
    to_status text NOT NULL CHECK (to_status IN ('DRAFT','FINALIZED')),
    actor_reference text NOT NULL CHECK (btrim(actor_reference) <> ''),
    reason text NOT NULL CHECK (btrim(reason) <> ''),
    audit_intent_id uuid NOT NULL,
    occurred_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    CONSTRAINT ck_opening_balance_history_time CHECK (isfinite(occurred_at_utc))
);

CREATE INDEX ix_opening_balance_document_history
    ON accounting.opening_balance_document_history(document_id, occurred_at_utc, history_id);

-- Source-local audit intent/outbox. Delivery state is separate from the immutable event payload.
CREATE TABLE accounting.audit_outbox_events (
    event_id uuid PRIMARY KEY,
    event_type text NOT NULL CHECK (event_type IN (
        'OpeningBalanceDocumentCreated',
        'OpeningBalanceDocumentFinalized',
        'OpeningBalanceDocumentCorrected',
        'OpeningBalanceDocumentReversed'
    )),
    aggregate_id uuid NOT NULL,
    aggregate_version bigint NOT NULL CHECK (aggregate_version > 0),
    actor_reference text NOT NULL CHECK (btrim(actor_reference) <> ''),
    correlation_reference text NOT NULL CHECK (btrim(correlation_reference) <> ''),
    payload jsonb NOT NULL CHECK (jsonb_typeof(payload)='object'),
    created_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    CONSTRAINT uq_accounting_audit_outbox_aggregate_event UNIQUE (aggregate_id, event_type, aggregate_version),
    CONSTRAINT ck_accounting_audit_outbox_time CHECK (isfinite(created_at_utc))
);

CREATE TABLE accounting.audit_outbox_delivery (
    event_id uuid PRIMARY KEY REFERENCES accounting.audit_outbox_events(event_id) ON DELETE RESTRICT,
    delivery_status text NOT NULL DEFAULT 'PENDING'
        CHECK (delivery_status IN ('PENDING','LEASED','ACKNOWLEDGED','DEAD_LETTER')),
    attempt_count integer NOT NULL DEFAULT 0 CHECK (attempt_count >= 0),
    next_attempt_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    lease_owner text NULL,
    lease_expires_at_utc timestamptz NULL,
    acknowledged_at_utc timestamptz NULL,
    audit_event_id text NULL,
    last_error_code text NULL,
    updated_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    CONSTRAINT ck_accounting_audit_delivery_state CHECK (
        (delivery_status='PENDING' AND lease_owner IS NULL AND lease_expires_at_utc IS NULL AND acknowledged_at_utc IS NULL)
        OR (delivery_status='LEASED' AND lease_owner IS NOT NULL AND btrim(lease_owner)<>'' AND
            lease_expires_at_utc IS NOT NULL AND isfinite(lease_expires_at_utc) AND acknowledged_at_utc IS NULL)
        OR (delivery_status='ACKNOWLEDGED' AND lease_owner IS NULL AND lease_expires_at_utc IS NULL AND
            acknowledged_at_utc IS NOT NULL AND isfinite(acknowledged_at_utc) AND audit_event_id IS NOT NULL AND btrim(audit_event_id)<>'')
        OR (delivery_status='DEAD_LETTER' AND lease_owner IS NULL AND lease_expires_at_utc IS NULL AND acknowledged_at_utc IS NULL)
    ),
    CONSTRAINT ck_accounting_audit_delivery_times CHECK (isfinite(next_attempt_at_utc) AND isfinite(updated_at_utc))
);

CREATE INDEX ix_accounting_audit_outbox_pending
    ON accounting.audit_outbox_delivery(next_attempt_at_utc, event_id)
    WHERE delivery_status IN ('PENDING','LEASED');

CREATE FUNCTION accounting.opening_balance_guard_document_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
DECLARE
    v_period_status text;
    v_period_organization uuid;
    v_target_kind text;
BEGIN
    IF NEW.status <> 'DRAFT' OR NEW.version <> 1
       OR NEW.finalized_by IS NOT NULL OR NEW.finalized_at_utc IS NOT NULL
       OR NEW.finalized_audit_intent_id IS NOT NULL THEN
        RAISE EXCEPTION 'Opening-balance documents must be created as Draft; finalization is a separate guarded transition.'
            USING ERRCODE='23514';
    END IF;

    SELECT status, organization_id
      INTO v_period_status, v_period_organization
      FROM accounting.fiscal_periods
     WHERE period_id=NEW.fiscal_period_id
     FOR KEY SHARE;
    IF NOT FOUND OR v_period_organization IS DISTINCT FROM NEW.organization_id
       OR v_period_status IS DISTINCT FROM 'Open' THEN
        RAISE EXCEPTION 'Opening-balance document requires the matching Organization and an Open FiscalPeriod.'
            USING ERRCODE='23514';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM accounting.fiscal_periods
         WHERE period_id=NEW.fiscal_period_id
           AND NEW.document_date BETWEEN starts_on AND ends_on
    ) THEN
        RAISE EXCEPTION 'Opening-balance document date is outside its FiscalPeriod.'
            USING ERRCODE='23514';
    END IF;

    IF NEW.document_kind='CORRECTION' THEN
        SELECT document_kind INTO v_target_kind
          FROM accounting.opening_balance_documents
         WHERE document_id=NEW.correction_of_document_id
           AND organization_id=NEW.organization_id
           AND status='FINALIZED'
         FOR KEY SHARE;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'A correction must link to an existing finalized opening-balance document in the same Organization.'
                USING ERRCODE='23514';
        END IF;
    ELSIF NEW.document_kind='REVERSAL' THEN
        SELECT document_kind INTO v_target_kind
          FROM accounting.opening_balance_documents
         WHERE document_id=NEW.reversal_of_document_id
           AND organization_id=NEW.organization_id
           AND status='FINALIZED'
         FOR KEY SHARE;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'A reversal must link to an existing finalized opening-balance document in the same Organization.'
                USING ERRCODE='23514';
        END IF;
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM accounting.audit_outbox_events event
          JOIN accounting.audit_outbox_delivery delivery USING(event_id)
         WHERE event.event_id=NEW.created_audit_intent_id
           AND event.aggregate_id=NEW.document_id
           AND event.event_type='OpeningBalanceDocumentCreated'
           AND event.aggregate_version=1
           AND delivery.delivery_status='PENDING'
    ) THEN
        RAISE EXCEPTION 'Opening-balance creation requires its source-local AuditIntent and pending Outbox delivery in the same transaction.'
            USING ERRCODE='23514';
    END IF;

    RETURN NEW;
END;
$$;

CREATE FUNCTION accounting.opening_balance_guard_document_line_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
DECLARE
    v_kind text;
    v_status text;
    v_account_id uuid;
    v_definition_version integer;
    v_definition_snapshot jsonb;
    v_normal_side text;
    v_disposition text;
BEGIN
    SELECT document_kind, status
      INTO v_kind, v_status
      FROM accounting.opening_balance_documents
     WHERE document_id=NEW.document_id
     FOR KEY SHARE;
    IF NOT FOUND OR v_status IS DISTINCT FROM 'DRAFT' THEN
        RAISE EXCEPTION 'Opening-balance lines can only be inserted for a Draft document.'
            USING ERRCODE='55000';
    END IF;

    SELECT r.account_id, d.definition_version, to_jsonb(d)
      INTO v_account_id, v_definition_version, v_definition_snapshot
      FROM accounting.coa_account_registry r
      JOIN accounting.coa_current_account_definitions d USING(account_code)
     WHERE r.account_code=NEW.account_code
       AND r.record_kind='ACCOUNT';

    IF v_kind='REVERSAL' THEN
        IF NOT EXISTS (
            SELECT 1
              FROM accounting.opening_balance_documents original
              JOIN accounting.opening_balance_document_lines original_line
                ON original_line.document_id=original.document_id
             WHERE original.document_id=(
                       SELECT reversal_of_document_id
                         FROM accounting.opening_balance_documents
                        WHERE document_id=NEW.document_id
                   )
               AND original.status='FINALIZED'
               AND original_line.account_code=NEW.account_code
               AND original_line.account_id=NEW.account_id
               AND original_line.account_definition_version=NEW.account_definition_version
               AND original_line.account_definition_snapshot=NEW.account_definition_snapshot
               AND original_line.amount_irr=NEW.amount_irr
               AND original_line.balance_side<>NEW.balance_side
               AND original_line.source_balance_reference=NEW.source_balance_reference
        ) THEN
            RAISE EXCEPTION 'Reversal lines must exactly invert the original finalized opening-balance lines and retain their immutable COA snapshots.'
                USING ERRCODE='23514';
        END IF;
    ELSE
        SELECT disposition, opening_normal_side
          INTO v_disposition, v_normal_side
          FROM accounting.opening_balance_current_account_eligibility
         WHERE account_code=NEW.account_code
           AND account_id=NEW.account_id
           AND account_definition_version=NEW.account_definition_version;

        IF NOT FOUND OR v_disposition IS DISTINCT FROM 'ALLOW'
           OR v_definition_version IS DISTINCT FROM NEW.account_definition_version
           OR v_account_id IS DISTINCT FROM NEW.account_id
           OR v_definition_snapshot IS DISTINCT FROM NEW.account_definition_snapshot
           OR (v_normal_side IN ('DEBIT','CREDIT') AND v_normal_side IS DISTINCT FROM NEW.balance_side) THEN
            RAISE EXCEPTION 'Opening-balance line account is not explicitly eligible for this side and current immutable COA definition.'
                USING ERRCODE='23514';
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

CREATE FUNCTION accounting.opening_balance_guard_document_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
DECLARE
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
$$;

CREATE FUNCTION accounting.opening_balance_guard_journal_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
DECLARE
    v_document accounting.opening_balance_documents%ROWTYPE;
BEGIN
    SELECT * INTO v_document
      FROM accounting.opening_balance_documents
     WHERE document_id=NEW.source_document_id
     FOR KEY SHARE;
    IF NOT FOUND OR v_document.status IS DISTINCT FROM 'DRAFT'
       OR NEW.status <> 'DRAFT'
       OR NEW.organization_id IS DISTINCT FROM v_document.organization_id
       OR NEW.fiscal_period_id IS DISTINCT FROM v_document.fiscal_period_id
       OR NEW.journal_date IS DISTINCT FROM v_document.document_date
       OR NEW.journal_kind IS DISTINCT FROM v_document.document_kind
       OR NEW.created_by IS DISTINCT FROM v_document.created_by
       OR NEW.created_audit_intent_id IS DISTINCT FROM v_document.created_audit_intent_id THEN
        RAISE EXCEPTION 'Journal must be created as the exact Accounting-owned Journal for a Draft opening-balance document.'
            USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION accounting.opening_balance_guard_journal_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
DECLARE
    v_period_status text;
    v_line_count integer;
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
        RAISE EXCEPTION 'Journal permits only one-way Draft-to-Finalized transition.'
            USING ERRCODE='55000';
    END IF;

    SELECT status INTO v_period_status
      FROM accounting.fiscal_periods
     WHERE organization_id=NEW.organization_id AND period_id=NEW.fiscal_period_id
       AND NEW.journal_date BETWEEN starts_on AND ends_on
     FOR UPDATE;
    IF NOT FOUND OR v_period_status IS DISTINCT FROM 'Open' THEN
        RAISE EXCEPTION 'Journal cannot finalize outside an Open FiscalPeriod.'
            USING ERRCODE='23514';
    END IF;

    SELECT count(*), coalesce(sum(debit_irr::numeric),0), coalesce(sum(credit_irr::numeric),0)
      INTO v_line_count, v_debits, v_credits
      FROM accounting.journal_lines
     WHERE journal_id=NEW.journal_id;
    IF v_line_count<2 OR v_debits<=0 OR v_debits<>v_credits
       OR v_debits>9223372036854775807::numeric THEN
        RAISE EXCEPTION 'Journal finalization requires at least two balanced integer-IRR lines.'
            USING ERRCODE='23514';
    END IF;

    IF NEW.finalized_audit_intent_id IS DISTINCT FROM NEW.created_audit_intent_id
       AND NOT EXISTS (
            SELECT 1 FROM accounting.audit_outbox_events e
             WHERE e.event_id=NEW.finalized_audit_intent_id
               AND e.aggregate_id=NEW.source_document_id
               AND e.event_type IN ('OpeningBalanceDocumentFinalized','OpeningBalanceDocumentCorrected','OpeningBalanceDocumentReversed')
       ) THEN
        RAISE EXCEPTION 'Journal finalization requires its linked source-local AuditIntent.'
            USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION accounting.opening_balance_guard_journal_line_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
DECLARE
    v_journal_status text;
    v_document_line accounting.opening_balance_document_lines%ROWTYPE;
    v_document_id uuid;
BEGIN
    SELECT j.status, j.source_document_id
      INTO v_journal_status, v_document_id
      FROM accounting.journals j
     WHERE j.journal_id=NEW.journal_id
     FOR KEY SHARE;
    IF NOT FOUND OR v_journal_status IS DISTINCT FROM 'DRAFT' THEN
        RAISE EXCEPTION 'Journal lines can only be inserted while the Journal is Draft.'
            USING ERRCODE='55000';
    END IF;

    SELECT * INTO v_document_line
      FROM accounting.opening_balance_document_lines
     WHERE document_line_id=NEW.source_document_line_id
       AND document_id=v_document_id
     FOR KEY SHARE;
    IF NOT FOUND
       OR NEW.line_number IS DISTINCT FROM v_document_line.line_number
       OR NEW.account_code IS DISTINCT FROM v_document_line.account_code
       OR NEW.account_id IS DISTINCT FROM v_document_line.account_id
       OR NEW.account_definition_version IS DISTINCT FROM v_document_line.account_definition_version
       OR NEW.account_definition_snapshot IS DISTINCT FROM v_document_line.account_definition_snapshot
       OR NEW.debit_irr IS DISTINCT FROM (CASE WHEN v_document_line.balance_side='DEBIT' THEN v_document_line.amount_irr ELSE 0 END)
       OR NEW.credit_irr IS DISTINCT FROM (CASE WHEN v_document_line.balance_side='CREDIT' THEN v_document_line.amount_irr ELSE 0 END)
       OR NEW.dimensions IS DISTINCT FROM v_document_line.dimensions THEN
        RAISE EXCEPTION 'JournalLine must exactly mirror its immutable source opening-balance line and account snapshot.'
            USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION accounting.opening_balance_check_deferred_journal_balance()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
DECLARE
    v_journal_id uuid;
    v_status text;
    v_count integer;
    v_debits numeric;
    v_credits numeric;
    v_document_id uuid;
    v_document_line_count integer;
BEGIN
    v_journal_id := CASE WHEN TG_OP='DELETE' THEN OLD.journal_id ELSE NEW.journal_id END;
    SELECT status, source_document_id INTO v_status, v_document_id
      FROM accounting.journals WHERE journal_id=v_journal_id;
    IF NOT FOUND OR v_status<>'FINALIZED' THEN
        RETURN NULL;
    END IF;
    SELECT count(*), coalesce(sum(debit_irr::numeric),0), coalesce(sum(credit_irr::numeric),0)
      INTO v_count, v_debits, v_credits
      FROM accounting.journal_lines WHERE journal_id=v_journal_id;
    SELECT count(*) INTO v_document_line_count
      FROM accounting.opening_balance_document_lines WHERE document_id=v_document_id;
    IF v_count<2 OR v_count<>v_document_line_count OR v_debits<=0 OR v_debits<>v_credits THEN
        RAISE EXCEPTION 'Deferred Accounting Journal balance or source-line completeness failed at COMMIT.'
            USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;

CREATE FUNCTION accounting.opening_balance_guard_outbox_delivery_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
BEGIN
    IF NEW.event_id IS DISTINCT FROM OLD.event_id
       OR NEW.attempt_count < OLD.attempt_count
       OR NEW.updated_at_utc < OLD.updated_at_utc THEN
        RAISE EXCEPTION 'Audit Outbox delivery identity and attempt history are monotonic.'
            USING ERRCODE='55000';
    END IF;
    IF OLD.delivery_status='ACKNOWLEDGED' AND NEW IS DISTINCT FROM OLD THEN
        RAISE EXCEPTION 'Acknowledged Audit Outbox delivery is immutable.'
            USING ERRCODE='55000';
    END IF;
    IF OLD.delivery_status='DEAD_LETTER' AND NEW.delivery_status NOT IN ('DEAD_LETTER','PENDING') THEN
        RAISE EXCEPTION 'Dead-letter delivery may only be explicitly requeued.'
            USING ERRCODE='55000';
    END IF;
    IF NEW.delivery_status='ACKNOWLEDGED'
       AND (NEW.audit_event_id IS NULL OR btrim(NEW.audit_event_id)=''
            OR NEW.acknowledged_at_utc IS NULL OR NEW.lease_owner IS NOT NULL) THEN
        RAISE EXCEPTION 'Audit Outbox acknowledgement requires a durable AuditSecurity event reference.'
            USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION accounting.opening_balance_record_document_history()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
DECLARE
    v_event_type text;
    v_from_status text;
    v_to_status text;
    v_actor text;
    v_reason text;
    v_audit_intent_id uuid;
BEGIN
    IF TG_OP='INSERT' THEN
        v_event_type := 'CREATED';
        v_from_status := NULL;
        v_to_status := NEW.status;
        v_actor := NEW.created_by;
        v_reason := 'Opening balance document created';
        v_audit_intent_id := NEW.created_audit_intent_id;
    ELSIF TG_OP='UPDATE' AND OLD.status IS DISTINCT FROM NEW.status THEN
        v_from_status := OLD.status;
        v_to_status := NEW.status;
        v_actor := NEW.finalized_by;
        v_audit_intent_id := NEW.finalized_audit_intent_id;
        v_event_type := CASE NEW.document_kind
            WHEN 'CORRECTION' THEN 'CORRECTED'
            WHEN 'REVERSAL' THEN 'REVERSED'
            ELSE 'FINALIZED'
        END;
        v_reason := CASE NEW.document_kind
            WHEN 'CORRECTION' THEN 'Opening balance corrected by a linked immutable document'
            WHEN 'REVERSAL' THEN 'Opening balance reversed by a linked immutable document'
            ELSE 'Opening balance document finalized'
        END;
    ELSE
        RETURN NULL;
    END IF;

    INSERT INTO accounting.opening_balance_document_history
        (history_id,document_id,event_type,from_status,to_status,actor_reference,reason,audit_intent_id)
    VALUES
        (gen_random_uuid(),NEW.document_id,v_event_type,v_from_status,v_to_status,
         v_actor,v_reason,v_audit_intent_id);

    RETURN NULL;
END;
$$;

CREATE TRIGGER tr_opening_balance_document_insert
BEFORE INSERT ON accounting.opening_balance_documents
FOR EACH ROW EXECUTE FUNCTION accounting.opening_balance_guard_document_insert();

CREATE TRIGGER tr_opening_balance_document_update
BEFORE UPDATE ON accounting.opening_balance_documents
FOR EACH ROW EXECUTE FUNCTION accounting.opening_balance_guard_document_update();

CREATE TRIGGER tr_opening_balance_document_immutable
BEFORE DELETE ON accounting.opening_balance_documents
FOR EACH ROW EXECUTE FUNCTION accounting.opening_balance_reject_mutation();

CREATE TRIGGER tr_opening_balance_document_no_truncate
BEFORE TRUNCATE ON accounting.opening_balance_documents
FOR EACH STATEMENT EXECUTE FUNCTION accounting.opening_balance_reject_truncate();

CREATE TRIGGER tr_opening_balance_document_line_insert
BEFORE INSERT ON accounting.opening_balance_document_lines
FOR EACH ROW EXECUTE FUNCTION accounting.opening_balance_guard_document_line_insert();

CREATE TRIGGER tr_opening_balance_document_line_update_delete
BEFORE UPDATE OR DELETE ON accounting.opening_balance_document_lines
FOR EACH ROW EXECUTE FUNCTION accounting.opening_balance_reject_mutation();

CREATE TRIGGER tr_opening_balance_document_lines_no_truncate
BEFORE TRUNCATE ON accounting.opening_balance_document_lines
FOR EACH STATEMENT EXECUTE FUNCTION accounting.opening_balance_reject_truncate();

CREATE TRIGGER tr_accounting_journal_insert
BEFORE INSERT ON accounting.journals
FOR EACH ROW EXECUTE FUNCTION accounting.opening_balance_guard_journal_insert();

CREATE TRIGGER tr_accounting_journal_update
BEFORE UPDATE ON accounting.journals
FOR EACH ROW EXECUTE FUNCTION accounting.opening_balance_guard_journal_update();

CREATE TRIGGER tr_accounting_journal_delete
BEFORE DELETE ON accounting.journals
FOR EACH ROW EXECUTE FUNCTION accounting.opening_balance_reject_mutation();

CREATE TRIGGER tr_accounting_journals_no_truncate
BEFORE TRUNCATE ON accounting.journals
FOR EACH STATEMENT EXECUTE FUNCTION accounting.opening_balance_reject_truncate();

CREATE TRIGGER tr_accounting_journal_line_insert
BEFORE INSERT ON accounting.journal_lines
FOR EACH ROW EXECUTE FUNCTION accounting.opening_balance_guard_journal_line_insert();

CREATE TRIGGER tr_accounting_journal_line_update_delete
BEFORE UPDATE OR DELETE ON accounting.journal_lines
FOR EACH ROW EXECUTE FUNCTION accounting.opening_balance_reject_mutation();

CREATE TRIGGER tr_accounting_journal_lines_no_truncate
BEFORE TRUNCATE ON accounting.journal_lines
FOR EACH STATEMENT EXECUTE FUNCTION accounting.opening_balance_reject_truncate();

CREATE CONSTRAINT TRIGGER tr_accounting_journal_lines_deferred_balance
AFTER INSERT OR UPDATE OR DELETE ON accounting.journal_lines
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION accounting.opening_balance_check_deferred_journal_balance();

CREATE TRIGGER tr_opening_balance_receipts_immutable
BEFORE UPDATE OR DELETE ON accounting.opening_balance_command_receipts
FOR EACH ROW EXECUTE FUNCTION accounting.opening_balance_reject_mutation();

CREATE TRIGGER tr_opening_balance_receipts_no_truncate
BEFORE TRUNCATE ON accounting.opening_balance_command_receipts
FOR EACH STATEMENT EXECUTE FUNCTION accounting.opening_balance_reject_truncate();

CREATE TRIGGER tr_opening_balance_document_history_insert
AFTER INSERT ON accounting.opening_balance_documents
FOR EACH ROW EXECUTE FUNCTION accounting.opening_balance_record_document_history();

CREATE TRIGGER tr_opening_balance_document_history_finalize
AFTER UPDATE OF status ON accounting.opening_balance_documents
FOR EACH ROW EXECUTE FUNCTION accounting.opening_balance_record_document_history();

CREATE TRIGGER tr_opening_balance_history_immutable
BEFORE UPDATE OR DELETE ON accounting.opening_balance_document_history
FOR EACH ROW EXECUTE FUNCTION accounting.opening_balance_reject_mutation();

CREATE TRIGGER tr_opening_balance_history_no_truncate
BEFORE TRUNCATE ON accounting.opening_balance_document_history
FOR EACH STATEMENT EXECUTE FUNCTION accounting.opening_balance_reject_truncate();

CREATE TRIGGER tr_accounting_audit_outbox_immutable
BEFORE UPDATE OR DELETE ON accounting.audit_outbox_events
FOR EACH ROW EXECUTE FUNCTION accounting.opening_balance_reject_mutation();

CREATE TRIGGER tr_accounting_audit_outbox_no_truncate
BEFORE TRUNCATE ON accounting.audit_outbox_events
FOR EACH STATEMENT EXECUTE FUNCTION accounting.opening_balance_reject_truncate();

CREATE TRIGGER tr_accounting_audit_delivery_update
BEFORE UPDATE ON accounting.audit_outbox_delivery
FOR EACH ROW EXECUTE FUNCTION accounting.opening_balance_guard_outbox_delivery_update();

CREATE TRIGGER tr_accounting_audit_delivery_no_delete
BEFORE DELETE OR TRUNCATE ON accounting.audit_outbox_delivery
FOR EACH STATEMENT EXECUTE FUNCTION accounting.opening_balance_reject_mutation();

REVOKE ALL ON TABLE
    accounting.opening_balance_account_eligibility,
    accounting.opening_balance_documents,
    accounting.opening_balance_document_lines,
    accounting.journals,
    accounting.journal_lines,
    accounting.opening_balance_command_receipts,
    accounting.opening_balance_document_history,
    accounting.audit_outbox_events,
    accounting.audit_outbox_delivery
FROM PUBLIC;
REVOKE ALL ON FUNCTION
    accounting.opening_balance_guard_eligibility_insert(),
    accounting.opening_balance_reject_mutation(),
    accounting.opening_balance_reject_truncate(),
    accounting.opening_balance_guard_document_insert(),
    accounting.opening_balance_guard_document_line_insert(),
    accounting.opening_balance_guard_document_update(),
    accounting.opening_balance_guard_journal_insert(),
    accounting.opening_balance_guard_journal_update(),
    accounting.opening_balance_guard_journal_line_insert(),
    accounting.opening_balance_check_deferred_journal_balance(),
    accounting.opening_balance_guard_outbox_delivery_update(),
    accounting.opening_balance_record_document_history()
FROM PUBLIC;

COMMENT ON TABLE accounting.opening_balance_account_eligibility IS
    'Versioned, evidence-linked allow/block decisions for the opening-balance workflow only. This table never enables general FE Posting.';
COMMENT ON TABLE accounting.opening_balance_documents IS
    'Accounting-owned financial opening-balance documents. One OPENING document is permitted per Organization and FiscalPeriod; corrections/reversals are separate linked immutable documents.';
COMMENT ON TABLE accounting.journals IS
    'Accounting Journal headers created only from the opening-balance document workflow in Migration 0050. General automated Posting is not enabled.';
COMMENT ON TABLE accounting.journal_lines IS
    'Balanced integer-IRR Journal lines with immutable account-definition snapshots; each line exactly mirrors one opening-balance source line.';
COMMENT ON TABLE accounting.opening_balance_command_receipts IS
    'Immutable idempotency and payload-digest receipt committed atomically with the finalized opening-balance document and Journal.';
COMMENT ON TABLE accounting.audit_outbox_events IS
    'Accounting-local immutable AuditIntent/Outbox event payloads. AuditSecurity remains canonical AuditEvent owner.';
COMMENT ON TABLE accounting.audit_outbox_delivery IS
    'Mutable delivery state for immutable Accounting AuditIntent/Outbox events; no dispatcher activation or external delivery is implied.';
