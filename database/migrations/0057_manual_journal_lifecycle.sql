-- Migration 0057: Manual Journal lifecycle on the canonical Accounting General Ledger.
-- Product Owner authorization: conversation direction 2026-12-28 (Stage 3 unified manual/automatic ledger).
-- Scope: Manual Journal command boundary only. No account is authorized by this migration.
-- PostgreSQL 18 required (uuidv7); disposable proofs are mandatory before merge.
-- No production database apply, Posting Release, source-module activation or broad Runtime DML.

DO $preflight$
BEGIN
    IF to_regclass('accounting.journals') IS NULL
       OR to_regclass('accounting.journal_lines') IS NULL
       OR to_regclass('accounting.fiscal_periods') IS NULL
       OR to_regclass('accounting.coa_account_registry') IS NULL
       OR to_regclass('accounting.coa_account_definitions') IS NULL
       OR to_regclass('accounting.coa_current_account_tree') IS NULL
       OR to_regprocedure('identity.has_live_account_permission(uuid,uuid,bigint,text)') IS NULL
       OR to_regprocedure('accounting.resolve_actor_organization_id(uuid)') IS NULL THEN
        RAISE EXCEPTION 'Migration 0057 requires canonical Journal, FiscalPeriod, COA and IdentityAccess foundations.'
            USING ERRCODE='55000';
    END IF;
    IF to_regclass('accounting.manual_journal_command_receipts') IS NOT NULL
       OR to_regclass('accounting.manual_journal_history') IS NOT NULL
       OR to_regclass('accounting.manual_account_authorizations') IS NOT NULL THEN
        RAISE EXCEPTION 'Migration 0057 support objects already exist; do not replay a partially applied migration.'
            USING ERRCODE='55000';
    END IF;
    IF (SELECT count(*) FROM accounting.coa_account_channel_dispositions
         WHERE channel='MANUAL_JOURNAL' AND disposition='BLOCKED')<>81 THEN
        RAISE EXCEPTION 'Migration 0057 requires all 81 canonical Manual Journal dispositions to remain BLOCKED.'
            USING ERRCODE='23514';
    END IF;
    IF EXISTS (SELECT 1 FROM accounting.coa_account_channel_dispositions
                WHERE channel='MANUAL_JOURNAL' AND disposition<>'BLOCKED') THEN
        RAISE EXCEPTION 'Migration 0057 cannot change the immutable COA Manual Journal channel dispositions.'
            USING ERRCODE='23514';
    END IF;
END;
$preflight$;

-- The user has authorized SQL implementation for the already-reserved 0057 scope.
-- This does not imply production apply or runtime privilege activation.

CREATE TABLE accounting.manual_account_authorizations (
    account_code varchar(6) NOT NULL,
    account_definition_version integer NOT NULL CHECK (account_definition_version>0),
    authorization_version integer NOT NULL CHECK (authorization_version>0),
    disposition text NOT NULL CHECK (disposition IN ('ALLOW','BLOCK')),
    effective_from date NOT NULL,
    effective_to date NULL,
    decision_ref text NOT NULL,
    decision_version smallint NOT NULL CHECK (decision_version>0),
    source_ref text NOT NULL CHECK (btrim(source_ref)<>''),
    source_sha256 char(64) NOT NULL CHECK (source_sha256 ~ '^[0-9a-f]{64}$'),
    source_locator text NOT NULL CHECK (btrim(source_locator)<>''),
    rationale text NOT NULL CHECK (length(btrim(rationale)) BETWEEN 3 AND 1000),
    command_id uuid NOT NULL UNIQUE,
    idempotency_key char(64) NOT NULL UNIQUE CHECK (idempotency_key ~ '^[0-9a-f]{64}$'),
    request_sha256 char(64) NOT NULL CHECK (request_sha256 ~ '^[0-9a-f]{64}$'),
    recorded_by_account_id uuid NOT NULL,
    approved_by_account_id uuid NOT NULL,
    audit_intent_id uuid NOT NULL REFERENCES accounting.audit_outbox_events(event_id) ON DELETE RESTRICT,
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (account_code,account_definition_version,authorization_version),
    FOREIGN KEY (account_code,account_definition_version)
        REFERENCES accounting.coa_account_definitions(account_code,definition_version) ON DELETE RESTRICT,
    FOREIGN KEY (decision_ref,decision_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version) ON DELETE RESTRICT,
    CONSTRAINT ck_manual_account_authorization_prohibited CHECK (account_code<>'110809'),
    CONSTRAINT ck_manual_account_authorization_dates CHECK (effective_to IS NULL OR effective_to>=effective_from),
    CONSTRAINT ck_manual_account_authorization_time CHECK (isfinite(effective_from) AND (effective_to IS NULL OR isfinite(effective_to))
        AND isfinite(recorded_at_utc))
);

CREATE INDEX ix_manual_account_authorizations_latest
    ON accounting.manual_account_authorizations(account_code,account_definition_version,authorization_version DESC);

CREATE VIEW accounting.manual_account_authorization_current AS
SELECT DISTINCT ON (a.account_code,a.account_definition_version)
       a.account_code,r.account_id,a.account_definition_version,a.authorization_version,
       a.disposition,a.effective_from,a.effective_to,a.decision_ref,a.decision_version,
       a.source_ref,a.source_sha256,a.source_locator,a.rationale
  FROM accounting.manual_account_authorizations a
  JOIN accounting.coa_account_registry r
    ON r.account_code=a.account_code AND r.record_kind='ACCOUNT'
 WHERE a.authorization_version=(
       SELECT max(latest.authorization_version)
         FROM accounting.manual_account_authorizations latest
        WHERE latest.account_code=a.account_code
          AND latest.account_definition_version=a.account_definition_version)
 ORDER BY a.account_code,a.account_definition_version,a.authorization_version DESC;

CREATE TABLE accounting.manual_journal_command_receipts (
    receipt_id uuid PRIMARY KEY,
    command_id uuid NOT NULL UNIQUE,
    idempotency_key char(64) NOT NULL UNIQUE CHECK (idempotency_key ~ '^[0-9a-f]{64}$'),
    journal_id uuid NOT NULL,
    operation text NOT NULL CHECK (operation IN ('CREATE','DRAFT_UPDATE','FINALIZE','CORRECTION','REVERSAL')),
    request_sha256 char(64) NOT NULL CHECK (request_sha256 ~ '^[0-9a-f]{64}$'),
    expected_version bigint NULL CHECK (expected_version IS NULL OR expected_version>0),
    result_version bigint NOT NULL CHECK (result_version>0),
    actor_account_id uuid NOT NULL,
    actor_reference text NOT NULL CHECK (btrim(actor_reference)<>''),
    reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 3 AND 500),
    request_snapshot jsonb NOT NULL CHECK (jsonb_typeof(request_snapshot)='object'),
    created_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    FOREIGN KEY (journal_id) REFERENCES accounting.journals(journal_id)
        ON DELETE RESTRICT DEFERRABLE INITIALLY DEFERRED,
    CONSTRAINT ck_manual_journal_receipt_versions CHECK (
        (operation IN ('CREATE','CORRECTION','REVERSAL') AND expected_version IS NULL AND result_version=1)
        OR (operation='DRAFT_UPDATE' AND expected_version>0 AND result_version=expected_version+1)
        OR (operation='FINALIZE' AND expected_version>0 AND result_version=expected_version+1)
    ),
    CONSTRAINT ck_manual_journal_receipt_time CHECK (isfinite(created_at_utc))
);

CREATE INDEX ix_manual_journal_receipts_journal
    ON accounting.manual_journal_command_receipts(journal_id,created_at_utc,command_id);

CREATE TABLE accounting.manual_journal_history (
    history_id uuid PRIMARY KEY,
    journal_id uuid NOT NULL REFERENCES accounting.journals(journal_id) ON DELETE RESTRICT,
    event_type text NOT NULL CHECK (event_type IN ('CREATED','DRAFT_UPDATED','FINALIZED','CORRECTED','REVERSED')),
    from_status text NULL CHECK (from_status IS NULL OR from_status IN ('DRAFT','FINALIZED')),
    to_status text NOT NULL CHECK (to_status IN ('DRAFT','FINALIZED')),
    aggregate_version bigint NOT NULL CHECK (aggregate_version>0),
    actor_account_id uuid NOT NULL,
    actor_reference text NOT NULL CHECK (btrim(actor_reference)<>''),
    reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 3 AND 500),
    receipt_id uuid NOT NULL REFERENCES accounting.manual_journal_command_receipts(receipt_id) ON DELETE RESTRICT,
    audit_intent_id uuid NOT NULL REFERENCES accounting.audit_outbox_events(event_id) ON DELETE RESTRICT,
    occurred_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    CONSTRAINT uq_manual_journal_history_version UNIQUE (journal_id,aggregate_version),
    CONSTRAINT ck_manual_journal_history_time CHECK (isfinite(occurred_at_utc))
);

CREATE INDEX ix_manual_journal_history_journal
    ON accounting.manual_journal_history(journal_id,aggregate_version,occurred_at_utc);

-- Add manual fields to the single canonical Journal aggregate; no second ledger is created.
ALTER TABLE accounting.journals
    ADD COLUMN manual_document_reference text NULL,
    ADD COLUMN manual_memo text NULL,
    ADD COLUMN manual_parent_journal_id uuid NULL
        REFERENCES accounting.journals(journal_id) ON DELETE RESTRICT,
    ADD COLUMN manual_last_command_id uuid NULL,
    ADD COLUMN manual_line_count integer NULL;

ALTER TABLE accounting.journals
    DROP CONSTRAINT journals_journal_kind_check,
    ADD CONSTRAINT journals_journal_kind_check
        CHECK (journal_kind IN ('OPENING','CORRECTION','REVERSAL','GENERAL_POSTING','MANUAL_JOURNAL'));

ALTER TABLE accounting.journals
    DROP CONSTRAINT ck_accounting_journal_posting_origin,
    ADD CONSTRAINT ck_accounting_journal_posting_origin CHECK (
        (posting_origin='OPENING_BALANCE'
            AND source_document_id IS NOT NULL
            AND financial_event_id IS NULL AND source_module IS NULL
            AND source_document_reference IS NULL AND source_event_id IS NULL
            AND source_event_type IS NULL AND source_version IS NULL
            AND posting_purpose IS NULL AND posting_rule_version IS NULL
            AND posting_rule_sha256 IS NULL AND posting_rule_snapshot IS NULL
            AND source_event_snapshot IS NULL AND source_event_sha256 IS NULL
            AND tax_policy_snapshot IS NULL AND coa_snapshot IS NULL
            AND posting_identity IS NULL AND posting_line_count IS NULL AND receipt_id IS NULL
            AND manual_document_reference IS NULL AND manual_memo IS NULL
            AND manual_parent_journal_id IS NULL AND manual_last_command_id IS NULL AND manual_line_count IS NULL)
        OR
        (posting_origin='GENERAL_POSTING'
            AND source_document_id IS NULL AND journal_kind='GENERAL_POSTING'
            AND financial_event_id IS NOT NULL
            AND source_module IS NOT NULL AND btrim(source_module)<>''
            AND source_document_reference IS NOT NULL AND btrim(source_document_reference)<>''
            AND source_event_id IS NOT NULL AND btrim(source_event_id)<>''
            AND source_event_type IS NOT NULL AND btrim(source_event_type)<>''
            AND source_version IS NOT NULL AND btrim(source_version)<>''
            AND posting_purpose IS NOT NULL AND btrim(posting_purpose)<>''
            AND posting_rule_version IS NOT NULL AND posting_rule_version>0
            AND posting_rule_sha256 IS NOT NULL AND posting_rule_sha256 ~ '^[0-9a-f]{64}$'
            AND jsonb_typeof(posting_rule_snapshot)='object'
            AND jsonb_typeof(source_event_snapshot)='object'
            AND source_event_sha256 IS NOT NULL AND source_event_sha256 ~ '^[0-9a-f]{64}$'
            AND jsonb_typeof(coa_snapshot)='array'
            AND jsonb_typeof(posting_identity)='object'
            AND posting_line_count IS NOT NULL AND posting_line_count>=2
            AND receipt_id IS NOT NULL
            AND manual_document_reference IS NULL AND manual_memo IS NULL
            AND manual_parent_journal_id IS NULL AND manual_last_command_id IS NULL AND manual_line_count IS NULL)
        OR
        (posting_origin='MANUAL_JOURNAL'
            AND source_document_id IS NULL AND journal_kind IN ('MANUAL_JOURNAL','CORRECTION','REVERSAL')
            AND financial_event_id IS NULL AND source_module IS NULL
            AND source_document_reference IS NULL AND source_event_id IS NULL
            AND source_event_type IS NULL AND source_version IS NULL
            AND posting_purpose IS NULL AND posting_rule_version IS NULL
            AND posting_rule_sha256 IS NULL AND posting_rule_snapshot IS NULL
            AND source_event_snapshot IS NULL AND source_event_sha256 IS NULL
            AND tax_policy_snapshot IS NULL AND coa_snapshot IS NULL
            AND posting_identity IS NULL AND posting_line_count IS NULL AND receipt_id IS NULL
            AND manual_document_reference IS NOT NULL AND length(btrim(manual_document_reference)) BETWEEN 1 AND 120
            AND (manual_memo IS NULL OR length(manual_memo)<=4000)
            AND manual_last_command_id IS NOT NULL
            AND manual_line_count IS NOT NULL AND manual_line_count>=0
            AND ((journal_kind='MANUAL_JOURNAL' AND manual_parent_journal_id IS NULL)
                 OR (journal_kind IN ('CORRECTION','REVERSAL') AND manual_parent_journal_id IS NOT NULL)))
    );

ALTER TABLE accounting.journal_lines
    DROP CONSTRAINT ck_accounting_journal_line_origin,
    ADD CONSTRAINT ck_accounting_journal_line_origin CHECK (
        (source_document_line_id IS NOT NULL
            AND posting_rule_line_sequence IS NULL
            AND posting_rule_line_snapshot IS NULL
            AND amount_basis_snapshot IS NULL)
        OR
        (source_document_line_id IS NULL
            AND posting_rule_line_sequence IS NOT NULL AND posting_rule_line_sequence>0
            AND jsonb_typeof(posting_rule_line_snapshot)='object'
            AND jsonb_typeof(amount_basis_snapshot)='object')
        OR
        (source_document_line_id IS NULL
            AND posting_rule_line_sequence IS NULL
            AND posting_rule_line_snapshot IS NULL
            AND amount_basis_snapshot IS NULL)
    );

CREATE UNIQUE INDEX uq_manual_journal_document_reference
    ON accounting.journals(organization_id,manual_document_reference)
    WHERE posting_origin='MANUAL_JOURNAL';

CREATE UNIQUE INDEX uq_manual_journal_one_reversal_per_source
    ON accounting.journals(manual_parent_journal_id)
    WHERE posting_origin='MANUAL_JOURNAL' AND journal_kind='REVERSAL';

CREATE INDEX ix_manual_journals_period
    ON accounting.journals(organization_id,fiscal_period_id,journal_date,status)
    WHERE posting_origin='MANUAL_JOURNAL';

ALTER TABLE accounting.audit_outbox_events
    DROP CONSTRAINT audit_outbox_events_event_type_check,
    ADD CONSTRAINT audit_outbox_events_event_type_check
    CHECK (event_type IN (
        'OpeningBalanceDocumentCreated','OpeningBalanceDocumentFinalized',
        'OpeningBalanceDocumentCorrected','OpeningBalanceDocumentReversed',
        'GeneralPostingJournalCreated','GeneralPostingJournalFinalized','GeneralPostingJournalReversed',
        'ManualAccountAuthorizationRecorded',
        'ManualJournalCreated','ManualJournalDraftUpdated','ManualJournalFinalized',
        'ManualJournalCorrectionCreated','ManualJournalReversalCreated',
        'FiscalPeriodCreated','FiscalPeriodClosed','FiscalPeriodReopenRequested',
        'FiscalPeriodReopenApproved','FiscalPeriodReopenRejected','FiscalPeriodReopened'
    ));

CREATE FUNCTION accounting.manual_journal_reject_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog,accounting,pg_temp
AS $$
DECLARE
    v_command_id uuid;
    v_journal_id uuid;
BEGIN
    IF TG_TABLE_NAME='manual_account_authorizations'
       OR TG_TABLE_NAME='manual_journal_command_receipts'
       OR TG_TABLE_NAME='manual_journal_history' THEN
        RAISE EXCEPTION 'Manual Journal authorization and evidence are append-only.'
            USING ERRCODE='55000';
    END IF;

    IF TG_TABLE_NAME='journal_lines' AND TG_OP IN ('UPDATE','DELETE') THEN
        BEGIN
            v_command_id:=nullif(current_setting('mdgsm.accounting.manual_command_id',true),'')::uuid;
        EXCEPTION WHEN OTHERS THEN
            v_command_id:=NULL;
        END;
        v_journal_id:=CASE WHEN TG_OP='DELETE' THEN OLD.journal_id ELSE NEW.journal_id END;
        IF current_user='mdgsm_schema_owner'
           AND v_command_id IS NOT NULL
           AND EXISTS (
               SELECT 1 FROM accounting.manual_journal_command_receipts r
               JOIN accounting.journals j ON j.journal_id=r.journal_id
                WHERE r.command_id=v_command_id
                  AND r.journal_id=v_journal_id
                  AND r.operation='DRAFT_UPDATE'
                  AND j.posting_origin='MANUAL_JOURNAL'
                  AND j.status='DRAFT'
           ) THEN
            IF TG_OP='DELETE' THEN
                RETURN OLD;
            END IF;
            RETURN NEW;
        END IF;
    END IF;

    RAISE EXCEPTION 'Accounting financial facts are immutable outside the approved Manual Journal command boundary.'
        USING ERRCODE='55000';
END;
$$;

CREATE FUNCTION accounting.manual_journal_guard_authorization_insert()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,accounting,identity
AS $$
DECLARE
    v_account_id uuid;
    v_kind text;
    v_definition accounting.coa_account_definitions%ROWTYPE;
    v_latest_authorization integer;
    v_evidence_status text;
    v_evidence_source_ref text;
    v_evidence_sha char(64);
    v_evidence_locator text;
    v_has_children boolean;
    v_event accounting.audit_outbox_events%ROWTYPE;
BEGIN
    PERFORM pg_advisory_xact_lock(hashtextextended(
        'MDGSM.ACCOUNTING.MANUAL.ACCOUNT|'||NEW.account_code||'|'||
        NEW.account_definition_version::text,0));

    IF NEW.recorded_by_account_id IS DISTINCT FROM NEW.approved_by_account_id
       OR NOT identity.is_product_owner_account(NEW.approved_by_account_id) THEN
        RAISE EXCEPTION 'Manual account authorization must be explicitly recorded and approved by the immutable Product Owner.'
            USING ERRCODE='42501';
    END IF;

    SELECT r.account_id,r.record_kind
      INTO v_account_id,v_kind
      FROM accounting.coa_account_registry r
     WHERE r.account_code=NEW.account_code
     FOR KEY SHARE OF r;

    IF NOT FOUND OR v_kind IS DISTINCT FROM 'ACCOUNT'
       OR v_account_id IS NULL OR NEW.account_code='110809' THEN
        RAISE EXCEPTION 'Manual authorization requires an exact current ACTIVE usable COA definition.'
            USING ERRCODE='23514';
    END IF;

    SELECT d.*
      INTO v_definition
      FROM accounting.coa_account_definitions d
     WHERE d.account_code=NEW.account_code
       AND d.definition_version=NEW.account_definition_version
       AND d.definition_version=(
            SELECT max(current_definition.definition_version)
              FROM accounting.coa_account_definitions current_definition
             WHERE current_definition.account_code=NEW.account_code)
     FOR KEY SHARE OF d;

    IF NOT FOUND OR v_definition.account_status IS DISTINCT FROM 'ACTIVE'
       OR v_definition.definition_version IS DISTINCT FROM NEW.account_definition_version THEN
        RAISE EXCEPTION 'Manual authorization requires the exact current ACTIVE usable COA definition.'
            USING ERRCODE='23514';
    END IF;

    SELECT coalesce(max(a.authorization_version),0)
      INTO v_latest_authorization
      FROM accounting.manual_account_authorizations a
     WHERE a.account_code=NEW.account_code
       AND a.account_definition_version=NEW.account_definition_version;
    IF NEW.authorization_version IS DISTINCT FROM v_latest_authorization+1 THEN
        RAISE EXCEPTION 'Manual authorization version must advance exactly once.'
            USING ERRCODE='23514';
    END IF;

    SELECT e.evidence_status,e.source_ref,e.source_sha256,e.evidence_locator
      INTO v_evidence_status,v_evidence_source_ref,v_evidence_sha,v_evidence_locator
      FROM accounting.coa_decision_evidence e
     WHERE e.decision_ref=NEW.decision_ref
       AND e.decision_version=NEW.decision_version
     FOR KEY SHARE;
    IF NOT FOUND
       OR v_evidence_status IS DISTINCT FROM 'OWNER_DECISION_RECORDED'
       OR v_evidence_source_ref IS DISTINCT FROM NEW.source_ref
       OR v_evidence_sha IS NULL OR v_evidence_sha IS DISTINCT FROM NEW.source_sha256
       OR v_evidence_locator IS DISTINCT FROM NEW.source_locator THEN
        RAISE EXCEPTION 'Manual authorization requires exact source, locator and digest from recorded Product Owner decision evidence.'
            USING ERRCODE='23514';
    END IF;

    SELECT e.* INTO v_event
      FROM accounting.audit_outbox_events e
      JOIN accounting.audit_outbox_delivery delivery USING(event_id)
     WHERE e.event_id=NEW.audit_intent_id
       AND e.aggregate_id=v_account_id
       AND e.aggregate_version=NEW.authorization_version
       AND e.event_type='ManualAccountAuthorizationRecorded'
       AND e.actor_reference=NEW.recorded_by_account_id::text
       AND delivery.delivery_status='PENDING';
    IF NOT FOUND
       OR v_event.payload->>'accountCode' IS DISTINCT FROM NEW.account_code
       OR v_event.payload->>'accountDefinitionVersion' IS DISTINCT FROM NEW.account_definition_version::text
       OR v_event.payload->>'authorizationVersion' IS DISTINCT FROM NEW.authorization_version::text
       OR v_event.payload->>'disposition' IS DISTINCT FROM NEW.disposition
       OR v_event.payload->>'decisionRef' IS DISTINCT FROM NEW.decision_ref
       OR v_event.payload->>'decisionVersion' IS DISTINCT FROM NEW.decision_version::text
       OR v_event.payload->>'effectiveFrom' IS DISTINCT FROM NEW.effective_from::text
       OR v_event.payload->>'effectiveTo' IS DISTINCT FROM NEW.effective_to::text
       OR v_event.payload->>'sourceRef' IS DISTINCT FROM NEW.source_ref
       OR v_event.payload->>'sourceSha256' IS DISTINCT FROM NEW.source_sha256
       OR v_event.payload->>'sourceLocator' IS DISTINCT FROM NEW.source_locator
       OR v_event.payload->>'rationale' IS DISTINCT FROM NEW.rationale
       OR v_event.payload->>'requestSha256' IS DISTINCT FROM NEW.request_sha256
       OR v_event.payload->>'commandId' IS DISTINCT FROM NEW.command_id::text
       OR v_event.payload->>'idempotencyKey' IS DISTINCT FROM NEW.idempotency_key THEN
        RAISE EXCEPTION 'Manual account authorization must be bound to the exact same-transaction AuditIntent and Outbox.'
            USING ERRCODE='23514';
    END IF;

    IF NEW.disposition='ALLOW' THEN
        SELECT t.has_children INTO v_has_children
          FROM accounting.coa_current_account_tree t
         WHERE t.node_kind='ACCOUNT' AND t.account_code=NEW.account_code;
        IF NOT FOUND OR v_has_children IS DISTINCT FROM FALSE
           OR v_definition.nature IS NULL OR btrim(v_definition.nature)=''
           OR v_definition.normal_balance IS NULL
           OR v_definition.canonical_status IS DISTINCT FROM 'CONTROL_ONLY'
           OR v_definition.subledger_contract IS NOT NULL
           OR v_definition.tax_mode_constraint IS NOT NULL
           OR (v_definition.effective_from IS NOT NULL AND NEW.effective_from<v_definition.effective_from)
           OR (v_definition.effective_to IS NOT NULL
               AND (NEW.effective_to IS NULL OR NEW.effective_to>v_definition.effective_to)) THEN
            RAISE EXCEPTION 'Manual ALLOW requires a current leaf CONTROL_ONLY account with verified Nature/NormalBalance, no unsupported subledger/tax contract and compatible effective dates.'
                USING ERRCODE='23514';
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION accounting.record_manual_account_authorization(
    p_actor_account_id uuid,
    p_session_id uuid,
    p_credential_version bigint,
    p_command_id uuid,
    p_idempotency_key text,
    p_request_sha256 text,
    p_account_code text,
    p_account_definition_version integer,
    p_disposition text,
    p_effective_from date,
    p_effective_to date,
    p_decision_ref text,
    p_decision_version smallint,
    p_rationale text
)
RETURNS TABLE(outcome text,account_code text,account_definition_version integer,
              authorization_version integer,audit_intent_id uuid)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,accounting,identity,pg_temp
AS $$
DECLARE
    v_receipt accounting.manual_account_authorizations%ROWTYPE;
    v_matches integer;
    v_account_id uuid;
    v_authorization_version integer;
    v_source_ref text;
    v_source_sha char(64);
    v_source_locator text;
    v_event_id uuid:=uuidv7();
    v_now timestamptz:=clock_timestamp();
BEGIN
    IF NOT identity.is_product_owner_account(p_actor_account_id)
       OR NOT identity.has_live_account_permission(
            p_actor_account_id,p_session_id,p_credential_version,'finance.voucher.create') THEN
        RAISE EXCEPTION 'Manual account authorization is restricted to the live immutable Product Owner.'
            USING ERRCODE='42501';
    END IF;

    IF p_command_id IS NULL OR p_command_id='00000000-0000-0000-0000-000000000000'::uuid
       OR p_idempotency_key IS NULL OR p_idempotency_key !~ '^[0-9a-f]{64}$'
       OR p_request_sha256 IS NULL OR p_request_sha256 !~ '^[0-9a-f]{64}$'
       OR p_account_code IS NULL OR p_account_code !~ '^[1-9][0-9]{3,5}$'
       OR p_account_definition_version IS NULL OR p_account_definition_version<=0
       OR p_disposition NOT IN ('ALLOW','BLOCK')
       OR p_effective_from IS NULL OR NOT isfinite(p_effective_from)
       OR p_effective_to IS NOT NULL AND (NOT isfinite(p_effective_to) OR p_effective_to<p_effective_from)
       OR p_decision_ref IS NULL OR btrim(p_decision_ref)=''
       OR p_decision_version IS NULL OR p_decision_version<=0
       OR p_rationale IS NULL OR length(btrim(p_rationale)) NOT BETWEEN 3 AND 1000 THEN
        RAISE EXCEPTION 'Manual account authorization command is invalid.'
            USING ERRCODE='22023';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended(
        'MDGSM.ACCOUNTING.MANUAL.AUTH.COMMAND|'||p_command_id::text,0));
    PERFORM pg_advisory_xact_lock(hashtextextended(
        'MDGSM.ACCOUNTING.MANUAL.AUTH.IDEMPOTENCY|'||p_idempotency_key,0));

    SELECT count(*) INTO v_matches
      FROM accounting.manual_account_authorizations a
     WHERE a.command_id=p_command_id OR a.idempotency_key=p_idempotency_key;
    IF v_matches>1 THEN
        RAISE EXCEPTION 'Manual account authorization command and idempotency identities resolve to different receipts.'
            USING ERRCODE='23505';
    ELSIF v_matches=1 THEN
        SELECT * INTO v_receipt
          FROM accounting.manual_account_authorizations a
         WHERE a.command_id=p_command_id OR a.idempotency_key=p_idempotency_key
         FOR UPDATE;
        IF v_receipt.command_id IS DISTINCT FROM p_command_id
           OR v_receipt.idempotency_key IS DISTINCT FROM p_idempotency_key
           OR v_receipt.request_sha256 IS DISTINCT FROM p_request_sha256
           OR v_receipt.recorded_by_account_id IS DISTINCT FROM p_actor_account_id
           OR v_receipt.account_code IS DISTINCT FROM p_account_code
           OR v_receipt.account_definition_version IS DISTINCT FROM p_account_definition_version
           OR v_receipt.disposition IS DISTINCT FROM p_disposition
           OR v_receipt.effective_from IS DISTINCT FROM p_effective_from
           OR v_receipt.effective_to IS DISTINCT FROM p_effective_to
           OR v_receipt.decision_ref IS DISTINCT FROM p_decision_ref
           OR v_receipt.decision_version IS DISTINCT FROM p_decision_version
           OR v_receipt.rationale IS DISTINCT FROM p_rationale THEN
            RAISE EXCEPTION 'Manual account authorization replay changed actor, identity or payload.'
                USING ERRCODE='23505';
        END IF;
        RETURN QUERY SELECT 'REPLAYED'::text,v_receipt.account_code::text,v_receipt.account_definition_version,
                            v_receipt.authorization_version,v_receipt.audit_intent_id;
        RETURN;
    END IF;

    SELECT r.account_id INTO v_account_id
      FROM accounting.coa_account_registry r
      JOIN accounting.coa_account_definitions d
        ON d.account_code=r.account_code
       AND d.definition_version=p_account_definition_version
       AND d.definition_version=(
            SELECT max(x.definition_version) FROM accounting.coa_account_definitions x
             WHERE x.account_code=r.account_code)
     WHERE r.account_code=p_account_code AND r.record_kind='ACCOUNT'
       AND r.account_code<>'110809' AND d.account_status='ACTIVE'
     FOR KEY SHARE OF r,d;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Manual account authorization requires an exact current ACTIVE usable COA account.'
            USING ERRCODE='23514';
    END IF;

    SELECT e.source_ref,e.source_sha256,e.evidence_locator
      INTO v_source_ref,v_source_sha,v_source_locator
      FROM accounting.coa_decision_evidence e
     WHERE e.decision_ref=p_decision_ref
       AND e.decision_version=p_decision_version
       AND e.evidence_status='OWNER_DECISION_RECORDED'
     FOR KEY SHARE;
    IF NOT FOUND OR v_source_sha IS NULL OR v_source_sha !~ '^[0-9a-f]{64}$' THEN
        RAISE EXCEPTION 'Manual account authorization requires a verified Owner decision with a source digest.'
            USING ERRCODE='23514';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended(
        'MDGSM.ACCOUNTING.MANUAL.ACCOUNT|'||p_account_code||'|'||
        p_account_definition_version::text,0));

    SELECT coalesce(max(a.authorization_version),0)+1 INTO v_authorization_version
      FROM accounting.manual_account_authorizations a
     WHERE a.account_code=p_account_code
       AND a.account_definition_version=p_account_definition_version;

    INSERT INTO accounting.audit_outbox_events
        (event_id,event_type,aggregate_id,aggregate_version,actor_reference,correlation_reference,payload,created_at_utc)
    VALUES(v_event_id,'ManualAccountAuthorizationRecorded',v_account_id,v_authorization_version,
        p_actor_account_id::text,p_command_id::text,
        jsonb_build_object('accountCode',p_account_code,
            'accountDefinitionVersion',p_account_definition_version,
            'authorizationVersion',v_authorization_version,
            'disposition',p_disposition,'effectiveFrom',p_effective_from,
            'effectiveTo',p_effective_to,'decisionRef',p_decision_ref,
            'decisionVersion',p_decision_version,'sourceRef',v_source_ref,
            'sourceSha256',v_source_sha,'sourceLocator',v_source_locator,
            'requestSha256',p_request_sha256,'commandId',p_command_id,
            'idempotencyKey',p_idempotency_key,'rationale',p_rationale),v_now);
    INSERT INTO accounting.audit_outbox_delivery(event_id) VALUES(v_event_id);

    INSERT INTO accounting.manual_account_authorizations
        (account_code,account_definition_version,authorization_version,disposition,
         effective_from,effective_to,decision_ref,decision_version,source_ref,source_sha256,
         source_locator,rationale,command_id,idempotency_key,request_sha256,
         recorded_by_account_id,approved_by_account_id,audit_intent_id,recorded_at_utc)
    VALUES(p_account_code,p_account_definition_version,v_authorization_version,p_disposition,
        p_effective_from,p_effective_to,p_decision_ref,p_decision_version,v_source_ref,v_source_sha,
        v_source_locator,p_rationale,p_command_id,p_idempotency_key,p_request_sha256,
        p_actor_account_id,p_actor_account_id,v_event_id,v_now);

    RETURN QUERY SELECT 'RECORDED'::text,p_account_code,p_account_definition_version,
                        v_authorization_version,v_event_id;
END;
$$;

CREATE TRIGGER tr_manual_account_authorization_guard
BEFORE INSERT ON accounting.manual_account_authorizations
FOR EACH ROW EXECUTE FUNCTION accounting.manual_journal_guard_authorization_insert();

CREATE TRIGGER tr_manual_account_authorization_immutable
BEFORE UPDATE OR DELETE ON accounting.manual_account_authorizations
FOR EACH ROW EXECUTE FUNCTION accounting.manual_journal_reject_mutation();

CREATE TRIGGER tr_manual_account_authorization_no_truncate
BEFORE TRUNCATE ON accounting.manual_account_authorizations
FOR EACH STATEMENT EXECUTE FUNCTION accounting.manual_journal_reject_mutation();

CREATE TRIGGER tr_manual_journal_receipts_immutable
BEFORE UPDATE OR DELETE ON accounting.manual_journal_command_receipts
FOR EACH ROW EXECUTE FUNCTION accounting.manual_journal_reject_mutation();

CREATE TRIGGER tr_manual_journal_receipts_no_truncate
BEFORE TRUNCATE ON accounting.manual_journal_command_receipts
FOR EACH STATEMENT EXECUTE FUNCTION accounting.manual_journal_reject_mutation();

CREATE TRIGGER tr_manual_journal_history_immutable
BEFORE UPDATE OR DELETE ON accounting.manual_journal_history
FOR EACH ROW EXECUTE FUNCTION accounting.manual_journal_reject_mutation();

CREATE TRIGGER tr_manual_journal_history_no_truncate
BEFORE TRUNCATE ON accounting.manual_journal_history
FOR EACH STATEMENT EXECUTE FUNCTION accounting.manual_journal_reject_mutation();

CREATE FUNCTION accounting.manual_journal_assert_header_insert(p_journal accounting.journals)
RETURNS void
LANGUAGE plpgsql
SET search_path=pg_catalog,accounting
AS $$
DECLARE
    v_period accounting.fiscal_periods%ROWTYPE;
    v_receipt accounting.manual_journal_command_receipts%ROWTYPE;
    v_event_type text;
    v_parent accounting.journals%ROWTYPE;
BEGIN
    IF p_journal.source_document_id IS NOT NULL
       OR p_journal.financial_event_id IS NOT NULL
       OR p_journal.source_module IS NOT NULL
       OR p_journal.source_document_reference IS NOT NULL
       OR p_journal.source_event_id IS NOT NULL
       OR p_journal.source_event_type IS NOT NULL
       OR p_journal.source_version IS NOT NULL
       OR p_journal.posting_purpose IS NOT NULL
       OR p_journal.posting_rule_version IS NOT NULL
       OR p_journal.posting_rule_sha256 IS NOT NULL
       OR p_journal.posting_rule_snapshot IS NOT NULL
       OR p_journal.source_event_snapshot IS NOT NULL
       OR p_journal.source_event_sha256 IS NOT NULL
       OR p_journal.tax_policy_snapshot IS NOT NULL
       OR p_journal.coa_snapshot IS NOT NULL
       OR p_journal.posting_identity IS NOT NULL
       OR p_journal.posting_line_count IS NOT NULL
       OR p_journal.receipt_id IS NOT NULL
       OR p_journal.status<>'DRAFT'
       OR p_journal.version<>1
       OR p_journal.manual_last_command_id IS NULL
       OR p_journal.manual_line_count<0
       OR p_journal.journal_kind NOT IN ('MANUAL_JOURNAL','CORRECTION','REVERSAL')
       OR btrim(p_journal.manual_document_reference)=''
       OR length(p_journal.manual_document_reference)>120
       OR p_journal.manual_memo IS NOT NULL AND length(p_journal.manual_memo)>4000 THEN
        RAISE EXCEPTION 'Manual Journal header contains invalid source, version, document or Posting-owned fields.'
            USING ERRCODE='23514';
    END IF;

    SELECT * INTO v_period
      FROM accounting.fiscal_periods
     WHERE organization_id=p_journal.organization_id
       AND period_id=p_journal.fiscal_period_id
       AND p_journal.journal_date BETWEEN starts_on AND ends_on
     FOR UPDATE;
    IF NOT FOUND OR v_period.status IS DISTINCT FROM 'Open' THEN
        RAISE EXCEPTION 'Manual Journal requires its exact open Organization FiscalPeriod.'
            USING ERRCODE='23514';
    END IF;

    SELECT * INTO v_receipt
      FROM accounting.manual_journal_command_receipts
     WHERE command_id=p_journal.manual_last_command_id;
    v_event_type:=CASE p_journal.journal_kind
        WHEN 'CORRECTION' THEN 'ManualJournalCorrectionCreated'
        WHEN 'REVERSAL' THEN 'ManualJournalReversalCreated'
        ELSE 'ManualJournalCreated'
    END;
    IF NOT FOUND
       OR v_receipt.journal_id IS DISTINCT FROM p_journal.journal_id
       OR v_receipt.idempotency_key IS DISTINCT FROM p_journal.idempotency_key
       OR v_receipt.request_sha256 IS DISTINCT FROM p_journal.payload_sha256
       OR v_receipt.actor_reference IS DISTINCT FROM p_journal.created_by
       OR v_receipt.actor_account_id::text IS DISTINCT FROM p_journal.created_by
       OR v_receipt.reason IS DISTINCT FROM v_receipt.request_snapshot->>'reason'
       OR v_receipt.result_version<>1
       OR v_receipt.operation IS DISTINCT FROM (CASE p_journal.journal_kind
            WHEN 'CORRECTION' THEN 'CORRECTION'
            WHEN 'REVERSAL' THEN 'REVERSAL'
            ELSE 'CREATE' END)
       OR NOT EXISTS (
            SELECT 1 FROM accounting.audit_outbox_events e
            JOIN accounting.audit_outbox_delivery d USING(event_id)
             WHERE e.event_id=p_journal.created_audit_intent_id
               AND e.aggregate_id=p_journal.journal_id
               AND e.aggregate_version=1 AND e.event_type=v_event_type
               AND d.delivery_status='PENDING'
       ) THEN
        RAISE EXCEPTION 'Manual Journal creation requires its exact durable command receipt and same-transaction AuditIntent/Outbox.'
            USING ERRCODE='23514';
    END IF;

    IF p_journal.journal_kind='MANUAL_JOURNAL' AND p_journal.manual_parent_journal_id IS NOT NULL THEN
        RAISE EXCEPTION 'A base Manual Journal cannot have a parent.'
            USING ERRCODE='23514';
    ELSIF p_journal.journal_kind IN ('CORRECTION','REVERSAL') THEN
        SELECT * INTO v_parent FROM accounting.journals
         WHERE journal_id=p_journal.manual_parent_journal_id
         FOR UPDATE;
        IF NOT FOUND OR v_parent.posting_origin IS DISTINCT FROM 'MANUAL_JOURNAL'
           OR v_parent.status IS DISTINCT FROM 'FINALIZED'
           OR v_parent.organization_id IS DISTINCT FROM p_journal.organization_id
           OR v_parent.manual_parent_journal_id IS NOT DISTINCT FROM p_journal.journal_id
           OR (p_journal.journal_kind='REVERSAL' AND v_parent.journal_kind='REVERSAL') THEN
            RAISE EXCEPTION 'Manual correction/reversal requires a finalized Manual Journal in the same Organization.'
                USING ERRCODE='23514';
        END IF;
    END IF;
END;
$$;

CREATE FUNCTION accounting.manual_journal_assert_line_insert(
    p_line accounting.journal_lines,
    p_journal accounting.journals
)
RETURNS void
LANGUAGE plpgsql
SET search_path=pg_catalog,accounting
AS $$
DECLARE
    v_parent_line accounting.journal_lines%ROWTYPE;
    v_registry_id uuid;
    v_definition accounting.coa_account_definitions%ROWTYPE;
    v_auth accounting.manual_account_authorization_current%ROWTYPE;
    v_children boolean;
BEGIN
    IF p_journal.posting_origin IS DISTINCT FROM 'MANUAL_JOURNAL'
       OR p_journal.status IS DISTINCT FROM 'DRAFT'
       OR p_line.source_document_line_id IS NOT NULL
       OR p_line.posting_rule_line_sequence IS NOT NULL
       OR p_line.posting_rule_line_snapshot IS NOT NULL
       OR p_line.amount_basis_snapshot IS NOT NULL
       OR p_line.account_code='110809'
       OR (p_line.debit_irr>0)=(p_line.credit_irr>0) THEN
        RAISE EXCEPTION 'Manual Journal lines must be draft-only, single-sided positive integer IRR with no source/Posting line identity.'
            USING ERRCODE='23514';
    END IF;

    IF p_journal.journal_kind='REVERSAL' THEN
        SELECT * INTO v_parent_line FROM accounting.journal_lines
         WHERE journal_id=p_journal.manual_parent_journal_id
           AND line_number=p_line.line_number
         FOR KEY SHARE;
        IF NOT FOUND
           OR p_line.account_code IS DISTINCT FROM v_parent_line.account_code
           OR p_line.account_id IS DISTINCT FROM v_parent_line.account_id
           OR p_line.account_definition_version IS DISTINCT FROM v_parent_line.account_definition_version
           OR p_line.account_definition_snapshot IS DISTINCT FROM v_parent_line.account_definition_snapshot
           OR p_line.debit_irr IS DISTINCT FROM v_parent_line.credit_irr
           OR p_line.credit_irr IS DISTINCT FROM v_parent_line.debit_irr
           OR p_line.dimensions IS DISTINCT FROM v_parent_line.dimensions THEN
            RAISE EXCEPTION 'Manual reversal must exactly invert the source line and preserve AccountId, AccountCode, definition version and dimensions.'
                USING ERRCODE='23514';
        END IF;
        RETURN;
    END IF;

    SELECT r.account_id
      INTO v_registry_id
      FROM accounting.coa_account_registry r
     WHERE r.account_code=p_line.account_code
       AND r.account_id=p_line.account_id
       AND r.record_kind='ACCOUNT'
       AND p_line.account_code<>'110809'
     FOR KEY SHARE OF r;
    IF NOT FOUND OR v_registry_id IS DISTINCT FROM p_line.account_id THEN
        RAISE EXCEPTION 'Manual Journal line AccountId/Code must map to a usable COA registry row.'
            USING ERRCODE='23514';
    END IF;

    SELECT d.*
      INTO v_definition
      FROM accounting.coa_account_definitions d
     WHERE d.account_code=p_line.account_code
       AND d.definition_version=p_line.account_definition_version
       AND d.definition_version=(
            SELECT max(current_definition.definition_version)
              FROM accounting.coa_account_definitions current_definition
             WHERE current_definition.account_code=p_line.account_code)
       AND d.account_status='ACTIVE'
       AND d.nature IS NOT NULL AND btrim(d.nature)<>''
       AND d.normal_balance IS NOT NULL
       AND ((d.normal_balance='EITHER')
            OR (d.normal_balance='DEBIT' AND p_line.debit_irr>0)
            OR (d.normal_balance='CREDIT' AND p_line.credit_irr>0))
       AND d.canonical_status='CONTROL_ONLY'
       AND d.subledger_contract IS NULL
       AND d.tax_mode_constraint IS NULL
       AND (d.effective_from IS NULL OR p_journal.journal_date>=d.effective_from)
       AND (d.effective_to IS NULL OR p_journal.journal_date<=d.effective_to)
     FOR KEY SHARE OF d;
    IF NOT FOUND
       OR (v_definition.normal_balance='DEBIT' AND p_line.debit_irr<=0)
       OR (v_definition.normal_balance='CREDIT' AND p_line.credit_irr<=0)
       OR p_line.account_definition_snapshot IS DISTINCT FROM jsonb_build_object(
            'accountId',p_line.account_id::text,
            'accountCode',p_line.account_code,
            'definitionVersion',p_line.account_definition_version,
            'definition',to_jsonb(v_definition)) THEN
        RAISE EXCEPTION 'Manual Journal line must bind the exact current ACTIVE account definition snapshot.'
            USING ERRCODE='23514';
    END IF;

    SELECT t.has_children INTO v_children
      FROM accounting.coa_current_account_tree t
     WHERE t.node_kind='ACCOUNT' AND t.account_code=p_line.account_code;
    IF NOT FOUND OR v_children IS DISTINCT FROM FALSE THEN
        RAISE EXCEPTION 'Manual Journal may use only an evidenced leaf COA account.'
            USING ERRCODE='23514';
    END IF;

    SELECT * INTO v_auth FROM accounting.manual_account_authorization_current a
     WHERE a.account_code=p_line.account_code
       AND a.account_id=p_line.account_id
       AND a.account_definition_version=p_line.account_definition_version
       AND a.disposition='ALLOW'
       AND p_journal.journal_date BETWEEN a.effective_from AND COALESCE(a.effective_to,'infinity'::date);
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Manual Journal account is BLOCKED without a current evidence-backed exact-version Manual authorization.'
            USING ERRCODE='23514';
    END IF;
END;
$$;

CREATE FUNCTION accounting.manual_journal_assert_header_update(
    p_old accounting.journals,
    p_new accounting.journals
)
RETURNS void
LANGUAGE plpgsql
SET search_path=pg_catalog,accounting
AS $$
DECLARE
    v_receipt accounting.manual_journal_command_receipts%ROWTYPE;
    v_event_type text;
    v_audit_intent_id uuid;
    v_period_status text;
    v_line_count integer;
    v_debits numeric;
    v_credits numeric;
BEGIN
    IF p_old.posting_origin IS DISTINCT FROM 'MANUAL_JOURNAL'
       OR p_new.posting_origin IS DISTINCT FROM 'MANUAL_JOURNAL'
       OR p_old.journal_id IS DISTINCT FROM p_new.journal_id THEN
        RAISE EXCEPTION 'Journal posting origin and identity are immutable.'
            USING ERRCODE='55000';
    END IF;

    -- Reject every attempt to mutate a finalized Journal before receipt validation.
    -- Otherwise a stale finalization receipt could mask the intended immutable-state error.
    IF p_old.status IS DISTINCT FROM 'DRAFT' THEN
        RAISE EXCEPTION 'Finalized Manual Journals cannot be edited or transitioned again.'
            USING ERRCODE='55000';
    END IF;

    SELECT * INTO v_receipt FROM accounting.manual_journal_command_receipts
     WHERE command_id=p_new.manual_last_command_id;
    IF NOT FOUND OR v_receipt.journal_id IS DISTINCT FROM p_new.journal_id
       OR v_receipt.result_version IS DISTINCT FROM p_new.version
       OR v_receipt.expected_version IS DISTINCT FROM p_old.version THEN
        RAISE EXCEPTION 'Manual Journal update requires an exact optimistic-version command receipt.'
            USING ERRCODE='23514';
    END IF;

    IF p_old.status='DRAFT' AND p_new.status='DRAFT' THEN
        IF v_receipt.operation IS DISTINCT FROM 'DRAFT_UPDATE'
           OR (to_jsonb(p_new)-ARRAY['journal_date','manual_document_reference','manual_memo',
                'manual_line_count','manual_last_command_id','version'])
              IS DISTINCT FROM
              (to_jsonb(p_old)-ARRAY['journal_date','manual_document_reference','manual_memo',
                'manual_line_count','manual_last_command_id','version']) THEN
            RAISE EXCEPTION 'Draft updates may change only date, reference, memo, lines and aggregate version.'
                USING ERRCODE='55000';
        END IF;
        v_event_type:='ManualJournalDraftUpdated';
    ELSIF p_old.status='DRAFT' AND p_new.status='FINALIZED' THEN
        IF v_receipt.operation IS DISTINCT FROM 'FINALIZE'
           OR (to_jsonb(p_new)-ARRAY['status','finalized_by','finalized_at_utc',
                'finalized_audit_intent_id','manual_last_command_id','version'])
              IS DISTINCT FROM
              (to_jsonb(p_old)-ARRAY['status','finalized_by','finalized_at_utc',
                'finalized_audit_intent_id','manual_last_command_id','version'])
           OR p_new.version<>p_old.version+1
           OR p_new.finalized_by IS NULL OR btrim(p_new.finalized_by)=''
           OR p_new.finalized_at_utc IS NULL OR NOT isfinite(p_new.finalized_at_utc)
           OR p_new.finalized_audit_intent_id IS NULL THEN
            RAISE EXCEPTION 'Manual Journal finalization is a one-way immutable Draft-to-Finalized transition.'
                USING ERRCODE='55000';
        END IF;
        v_event_type:='ManualJournalFinalized';
    ELSE
        RAISE EXCEPTION 'Finalized Manual Journals cannot be edited or transitioned again.'
            USING ERRCODE='55000';
    END IF;

    SELECT status INTO v_period_status FROM accounting.fiscal_periods
     WHERE organization_id=p_new.organization_id AND period_id=p_new.fiscal_period_id
       AND p_new.journal_date BETWEEN starts_on AND ends_on
     FOR UPDATE;
    IF NOT FOUND OR v_period_status IS DISTINCT FROM 'Open' THEN
        RAISE EXCEPTION 'Manual Journal command requires the matching Open FiscalPeriod.'
            USING ERRCODE='23514';
    END IF;

    v_audit_intent_id:=CASE
        WHEN v_event_type='ManualJournalFinalized' THEN p_new.finalized_audit_intent_id
        ELSE nullif(v_receipt.request_snapshot->>'auditIntentId','')::uuid
    END;
    IF v_audit_intent_id IS NULL OR NOT EXISTS (
        SELECT 1 FROM accounting.audit_outbox_events e
        JOIN accounting.audit_outbox_delivery d USING(event_id)
         WHERE e.event_id=v_audit_intent_id
           AND e.aggregate_id=p_new.journal_id
           AND e.aggregate_version=p_new.version
           AND e.event_type=v_event_type
           AND e.actor_reference=v_receipt.actor_reference
           AND e.correlation_reference=v_receipt.command_id::text
           AND d.delivery_status='PENDING'
    ) THEN
        RAISE EXCEPTION 'Manual Journal update/finalize requires its exact same-transaction AuditIntent and pending Outbox.'
            USING ERRCODE='23514';
    END IF;

    SELECT count(*),coalesce(sum(debit_irr::numeric),0),coalesce(sum(credit_irr::numeric),0)
      INTO v_line_count,v_debits,v_credits
      FROM accounting.journal_lines WHERE journal_id=p_new.journal_id;
    IF p_new.manual_line_count IS DISTINCT FROM v_line_count THEN
        RAISE EXCEPTION 'Manual Journal line count snapshot does not match canonical JournalLine rows.'
            USING ERRCODE='23514';
    END IF;

    IF p_new.status='FINALIZED' THEN
        IF v_line_count<2 OR v_debits<=0 OR v_credits<=0
           OR v_debits<>v_credits OR v_debits>9223372036854775807::numeric THEN
            RAISE EXCEPTION 'Manual Journal finalization requires at least two valid balanced integer-IRR lines without overflow.'
                USING ERRCODE='23514';
        END IF;
        IF p_new.journal_kind<>'REVERSAL' AND EXISTS (
            SELECT 1
              FROM accounting.journal_lines l
             WHERE l.journal_id=p_new.journal_id
               AND (
                    NOT EXISTS (
                        SELECT 1
                          FROM accounting.coa_account_registry r
                          JOIN accounting.coa_account_definitions d
                            ON d.account_code=r.account_code
                           AND d.definition_version=l.account_definition_version
                           AND d.definition_version=(
                                SELECT max(current_definition.definition_version)
                                  FROM accounting.coa_account_definitions current_definition
                                 WHERE current_definition.account_code=r.account_code)
                         WHERE r.account_code=l.account_code
                           AND r.account_id=l.account_id
                           AND r.record_kind='ACCOUNT'
                           AND r.account_code<>'110809'
                           AND d.account_status='ACTIVE'
                           AND d.canonical_status='CONTROL_ONLY'
                           AND d.nature IS NOT NULL AND btrim(d.nature)<>''
                           AND d.normal_balance IS NOT NULL
                           AND ((d.normal_balance='EITHER')
                                OR (d.normal_balance='DEBIT' AND l.debit_irr>0)
                                OR (d.normal_balance='CREDIT' AND l.credit_irr>0))
                           AND d.subledger_contract IS NULL
                           AND d.tax_mode_constraint IS NULL
                           AND (d.effective_from IS NULL OR p_new.journal_date>=d.effective_from)
                           AND (d.effective_to IS NULL OR p_new.journal_date<=d.effective_to)
                           AND l.account_definition_snapshot IS NOT DISTINCT FROM jsonb_build_object(
                                'accountId',r.account_id::text,
                                'accountCode',r.account_code,
                                'definitionVersion',d.definition_version,
                                'definition',to_jsonb(d))
                           AND EXISTS (
                                SELECT 1 FROM accounting.coa_current_account_tree t
                                 WHERE t.node_kind='ACCOUNT'
                                   AND t.account_code=l.account_code
                                   AND t.has_children IS FALSE)
                    )
                    OR NOT EXISTS (
                        SELECT 1 FROM accounting.manual_account_authorization_current a
                         WHERE a.account_code=l.account_code
                           AND a.account_id=l.account_id
                           AND a.account_definition_version=l.account_definition_version
                           AND a.disposition='ALLOW'
                           AND p_new.journal_date BETWEEN a.effective_from
                               AND COALESCE(a.effective_to,'infinity'::date))
               )
        ) THEN
            RAISE EXCEPTION 'Manual Journal finalization requires the exact current CONTROL_ONLY leaf definition and effective evidence-backed ALLOW for every line account.'
                USING ERRCODE='23514';
        END IF;
    END IF;
END;
$$;

CREATE FUNCTION accounting.manual_journal_assert_deferred_balance(p_journal_id uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path=pg_catalog,accounting
AS $$
DECLARE
    v_journal accounting.journals%ROWTYPE;
    v_count integer;
    v_debits numeric;
    v_credits numeric;
    v_parent_count integer;
BEGIN
    SELECT * INTO v_journal FROM accounting.journals
     WHERE journal_id=p_journal_id AND posting_origin='MANUAL_JOURNAL';
    IF NOT FOUND OR v_journal.status<>'FINALIZED' THEN
        RETURN;
    END IF;
    SELECT count(*),coalesce(sum(debit_irr::numeric),0),coalesce(sum(credit_irr::numeric),0)
      INTO v_count,v_debits,v_credits
      FROM accounting.journal_lines WHERE journal_id=p_journal_id;
    IF v_count<>v_journal.manual_line_count OR v_count<2
       OR v_debits<=0 OR v_credits<=0 OR v_debits<>v_credits
       OR v_debits>9223372036854775807::numeric THEN
        RAISE EXCEPTION 'Deferred Manual Journal balance and canonical line count must hold at COMMIT.'
            USING ERRCODE='23514';
    END IF;
    IF v_journal.journal_kind='REVERSAL' THEN
        SELECT count(*) INTO v_parent_count FROM accounting.journal_lines
         WHERE journal_id=v_journal.manual_parent_journal_id;
        IF v_count<>v_parent_count OR EXISTS (
            SELECT 1 FROM accounting.journal_lines r
            LEFT JOIN accounting.journal_lines p
              ON p.journal_id=v_journal.manual_parent_journal_id
             AND p.line_number=r.line_number
             AND p.account_code=r.account_code
             AND p.account_id=r.account_id
             AND p.account_definition_version=r.account_definition_version
             AND p.account_definition_snapshot=r.account_definition_snapshot
             AND p.debit_irr=r.credit_irr AND p.credit_irr=r.debit_irr
             AND p.dimensions IS NOT DISTINCT FROM r.dimensions
             WHERE r.journal_id=p_journal_id AND p.journal_line_id IS NULL
        ) THEN
            RAISE EXCEPTION 'Finalized Manual Reversal must exactly invert every source line.'
                USING ERRCODE='23514';
        END IF;
    END IF;
END;
$$;

-- Extend the existing Journal guard functions by adding a Manual branch before
-- the General Posting branch. The Opening Balance and General Posting code is kept byte-for-byte.
DO $guard_extensions$
DECLARE
    v_definition text;
    v_anchor text;
    v_replacement text;
    v_signature regprocedure;
    v_changed integer;
BEGIN
    v_signature:='accounting.opening_balance_guard_journal_insert()'::regprocedure;
    v_definition:=pg_get_functiondef(v_signature);
    v_anchor:='BEGIN'||chr(10)||'    IF NEW.posting_origin=''GENERAL_POSTING'' THEN';
    v_replacement:='BEGIN'||chr(10)||
        '    IF NEW.posting_origin=''MANUAL_JOURNAL'' THEN'||chr(10)||
        '        PERFORM accounting.manual_journal_assert_header_insert(NEW);'||chr(10)||
        '        RETURN NEW;'||chr(10)||
        '    END IF;'||chr(10)||'    IF NEW.posting_origin=''GENERAL_POSTING'' THEN';
    v_changed:=length(v_definition)-length(replace(v_definition,v_anchor,''));
    IF v_changed<>length(v_anchor) THEN
        RAISE EXCEPTION 'Cannot safely extend Journal INSERT guard for Manual Journal (anchor count mismatch).'
            USING ERRCODE='55000';
    END IF;
    EXECUTE replace(v_definition,v_anchor,v_replacement);

    v_signature:='accounting.opening_balance_guard_journal_update()'::regprocedure;
    v_definition:=pg_get_functiondef(v_signature);
    v_anchor:='BEGIN'||chr(10)||'    IF NEW.posting_origin=''GENERAL_POSTING'' THEN';
    v_replacement:='BEGIN'||chr(10)||
        '    IF NEW.posting_origin=''MANUAL_JOURNAL'' THEN'||chr(10)||
        '        PERFORM accounting.manual_journal_assert_header_update(OLD,NEW);'||chr(10)||
        '        RETURN NEW;'||chr(10)||
        '    END IF;'||chr(10)||'    IF NEW.posting_origin=''GENERAL_POSTING'' THEN';
    v_changed:=length(v_definition)-length(replace(v_definition,v_anchor,''));
    IF v_changed<>length(v_anchor) THEN
        RAISE EXCEPTION 'Cannot safely extend Journal UPDATE guard for Manual Journal (anchor count mismatch).'
            USING ERRCODE='55000';
    END IF;
    EXECUTE replace(v_definition,v_anchor,v_replacement);

    v_signature:='accounting.opening_balance_guard_journal_line_insert()'::regprocedure;
    v_definition:=pg_get_functiondef(v_signature);
    v_anchor:='    IF v_journal.posting_origin=''GENERAL_POSTING'' THEN';
    v_replacement:='    IF v_journal.posting_origin=''MANUAL_JOURNAL'' THEN'||chr(10)||
        '        PERFORM accounting.manual_journal_assert_line_insert(NEW,v_journal);'||chr(10)||
        '        RETURN NEW;'||chr(10)||
        '    END IF;'||chr(10)||v_anchor;
    v_changed:=length(v_definition)-length(replace(v_definition,v_anchor,''));
    IF v_changed<>length(v_anchor) THEN
        RAISE EXCEPTION 'Cannot safely extend JournalLine INSERT guard for Manual Journal (anchor count mismatch).'
            USING ERRCODE='55000';
    END IF;
    EXECUTE replace(v_definition,v_anchor,v_replacement);

    -- Migration 0053's deferred JournalLine checker defaults unknown non-General
    -- origins to Opening Balance. Add the Manual branch before that fallback so
    -- the original ledger-wide deferred trigger uses the Manual invariant.
    v_signature:='accounting.opening_balance_check_deferred_journal_balance()'::regprocedure;
    v_definition:=pg_get_functiondef(v_signature);
    v_anchor:='    IF v_journal.posting_origin=''GENERAL_POSTING'' THEN';
    v_replacement:='    IF v_journal.posting_origin=''MANUAL_JOURNAL'' THEN'||chr(10)||
        '        PERFORM accounting.manual_journal_assert_deferred_balance(v_journal_id);'||chr(10)||
        '        RETURN NULL;'||chr(10)||
        '    END IF;'||chr(10)||v_anchor;
    v_changed:=length(v_definition)-length(replace(v_definition,v_anchor,''));
    IF v_changed<>length(v_anchor) THEN
        RAISE EXCEPTION 'Cannot safely extend deferred Journal balance guard for Manual Journal (anchor count mismatch).'
            USING ERRCODE='55000';
    END IF;
    EXECUTE replace(v_definition,v_anchor,v_replacement);
END;
$guard_extensions$;

-- A draft-edit line UPDATE/DELETE exception is limited to the exact current SECURITY DEFINER
-- command receipt. All other financial/evidence UPDATE/DELETE operations remain rejected.
CREATE OR REPLACE FUNCTION accounting.opening_balance_reject_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,accounting,pg_temp
AS $$
DECLARE
    v_command_id uuid;
    v_journal_id uuid;
BEGIN
    IF TG_TABLE_NAME='journal_lines' AND TG_OP IN ('UPDATE','DELETE') THEN
        BEGIN
            v_command_id:=nullif(current_setting('mdgsm.accounting.manual_command_id',true),'')::uuid;
        EXCEPTION WHEN OTHERS THEN
            v_command_id:=NULL;
        END;
        v_journal_id:=CASE WHEN TG_OP='DELETE' THEN OLD.journal_id ELSE NEW.journal_id END;
        IF current_user='mdgsm_schema_owner'
           AND v_command_id IS NOT NULL
           AND EXISTS (
               SELECT 1 FROM accounting.manual_journal_command_receipts r
               JOIN accounting.journals j ON j.journal_id=r.journal_id
                WHERE r.command_id=v_command_id
                  AND r.journal_id=v_journal_id
                  AND r.operation='DRAFT_UPDATE'
                  AND j.posting_origin='MANUAL_JOURNAL'
                  AND j.status='DRAFT'
           ) THEN
            RETURN CASE WHEN TG_OP='DELETE' THEN OLD ELSE NEW END;
        END IF;
    END IF;
    RAISE EXCEPTION 'Accounting financial evidence is append-only; use an authorized Accounting command.'
        USING ERRCODE='55000';
END;
$$;

-- Deferred balance hook is additive and only checks Manual origin.
CREATE FUNCTION accounting.manual_journal_deferred_balance_trigger()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,accounting
AS $$
BEGIN
    PERFORM accounting.manual_journal_assert_deferred_balance(
        CASE WHEN TG_TABLE_NAME='journals' THEN NEW.journal_id
             ELSE CASE WHEN TG_OP='DELETE' THEN OLD.journal_id ELSE NEW.journal_id END END);
    RETURN NULL;
END;
$$;

CREATE CONSTRAINT TRIGGER tr_manual_journal_deferred_balance
AFTER UPDATE OF status ON accounting.journals
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW
WHEN (NEW.posting_origin='MANUAL_JOURNAL' AND NEW.status='FINALIZED')
EXECUTE FUNCTION accounting.manual_journal_deferred_balance_trigger();

CREATE FUNCTION accounting.manual_journal_guard_history_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path=pg_catalog,accounting
AS $$
DECLARE
    v_receipt accounting.manual_journal_command_receipts%ROWTYPE;
    v_event accounting.audit_outbox_events%ROWTYPE;
    v_journal accounting.journals%ROWTYPE;
    v_expected_event text;
    v_expected_from text;
    v_expected_to text;
BEGIN
    SELECT * INTO v_receipt FROM accounting.manual_journal_command_receipts
     WHERE receipt_id=NEW.receipt_id AND journal_id=NEW.journal_id;
    IF NOT FOUND OR v_receipt.result_version<>NEW.aggregate_version
       OR v_receipt.actor_account_id IS DISTINCT FROM NEW.actor_account_id
       OR v_receipt.actor_reference IS DISTINCT FROM NEW.actor_reference
       OR v_receipt.reason IS DISTINCT FROM NEW.reason
       OR (NEW.event_type='CREATED' AND v_receipt.operation<>'CREATE')
       OR (NEW.event_type='DRAFT_UPDATED' AND v_receipt.operation<>'DRAFT_UPDATE')
       OR (NEW.event_type='FINALIZED' AND v_receipt.operation<>'FINALIZE')
       OR (NEW.event_type='CORRECTED' AND v_receipt.operation<>'CORRECTION')
       OR (NEW.event_type='REVERSED' AND v_receipt.operation<>'REVERSAL') THEN
        RAISE EXCEPTION 'Manual Journal history must match the exact immutable command receipt.'
            USING ERRCODE='23514';
    END IF;

    SELECT * INTO v_journal FROM accounting.journals
     WHERE journal_id=NEW.journal_id AND posting_origin='MANUAL_JOURNAL';
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Manual Journal history must reference the canonical Manual Journal aggregate.'
            USING ERRCODE='23514';
    END IF;

    v_expected_event:=CASE NEW.event_type
        WHEN 'CREATED' THEN 'ManualJournalCreated'
        WHEN 'DRAFT_UPDATED' THEN 'ManualJournalDraftUpdated'
        WHEN 'FINALIZED' THEN 'ManualJournalFinalized'
        WHEN 'CORRECTED' THEN 'ManualJournalCorrectionCreated'
        WHEN 'REVERSED' THEN 'ManualJournalReversalCreated'
    END;
    v_expected_from:=CASE NEW.event_type
        WHEN 'CREATED' THEN NULL
        WHEN 'CORRECTED' THEN NULL
        WHEN 'REVERSED' THEN NULL
        WHEN 'DRAFT_UPDATED' THEN 'DRAFT'
        WHEN 'FINALIZED' THEN 'DRAFT'
    END;
    v_expected_to:=CASE WHEN NEW.event_type='FINALIZED' THEN 'FINALIZED' ELSE 'DRAFT' END;

    IF NEW.from_status IS DISTINCT FROM v_expected_from
       OR NEW.to_status IS DISTINCT FROM v_expected_to
       OR NEW.aggregate_version<>v_journal.version
       OR (NEW.event_type='FINALIZED' AND v_journal.status<>'FINALIZED')
       OR (NEW.event_type<>'FINALIZED' AND v_journal.status<>'DRAFT')
       OR (NEW.event_type='CREATED' AND v_journal.journal_kind<>'MANUAL_JOURNAL')
       OR (NEW.event_type='CORRECTED' AND v_journal.journal_kind<>'CORRECTION')
       OR (NEW.event_type='REVERSED' AND v_journal.journal_kind<>'REVERSAL') THEN
        RAISE EXCEPTION 'Manual Journal history lifecycle state does not match the canonical Journal aggregate.'
            USING ERRCODE='23514';
    END IF;

    SELECT * INTO v_event FROM accounting.audit_outbox_events
     WHERE event_id=NEW.audit_intent_id
       AND aggregate_id=NEW.journal_id
       AND aggregate_version=NEW.aggregate_version;
    IF NOT FOUND OR v_event.event_type IS DISTINCT FROM v_expected_event
       OR v_event.aggregate_id IS DISTINCT FROM NEW.journal_id
       OR v_event.aggregate_version IS DISTINCT FROM NEW.aggregate_version
       OR v_event.actor_reference IS DISTINCT FROM NEW.actor_reference
       OR v_event.correlation_reference IS DISTINCT FROM v_receipt.command_id::text
       OR v_event.payload->>'journalId' IS DISTINCT FROM NEW.journal_id::text
       OR v_event.payload->>'reason' IS DISTINCT FROM NEW.reason
       OR NOT EXISTS (SELECT 1 FROM accounting.audit_outbox_delivery d
                       WHERE d.event_id=NEW.audit_intent_id AND d.delivery_status='PENDING') THEN
        RAISE EXCEPTION 'Manual Journal history requires the exact same-transaction Accounting AuditIntent and pending Outbox.'
            USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER tr_manual_journal_history_insert_guard
BEFORE INSERT ON accounting.manual_journal_history
FOR EACH ROW EXECUTE FUNCTION accounting.manual_journal_guard_history_insert();

CREATE FUNCTION accounting.create_manual_journal(
    p_actor_account_id uuid,
    p_session_id uuid,
    p_credential_version bigint,
    p_command_id uuid,
    p_journal_id uuid,
    p_idempotency_key text,
    p_request_sha256 text,
    p_organization_id uuid,
    p_fiscal_period_id uuid,
    p_journal_date date,
    p_journal_kind text,
    p_parent_journal_id uuid,
    p_document_reference text,
    p_memo text,
    p_reason text
)
RETURNS TABLE(outcome text,journal_id uuid,version bigint,receipt_id uuid)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,accounting,identity,pg_temp
AS $$
DECLARE
    v_actor_org uuid;
    v_is_owner boolean;
    v_period accounting.fiscal_periods%ROWTYPE;
    v_parent accounting.journals%ROWTYPE;
    v_receipt accounting.manual_journal_command_receipts%ROWTYPE;
    v_operation text;
    v_event_type text;
    v_event_id uuid:=uuidv7();
    v_receipt_id uuid:=uuidv7();
    v_now timestamptz:=clock_timestamp();
    v_line_count integer:=0;
BEGIN
    IF p_actor_account_id IS NULL OR p_session_id IS NULL OR p_credential_version IS NULL
       OR p_command_id IS NULL OR p_command_id='00000000-0000-0000-0000-000000000000'::uuid
       OR p_journal_id IS NULL OR p_journal_id='00000000-0000-0000-0000-000000000000'::uuid
       OR p_idempotency_key IS NULL OR p_idempotency_key !~ '^[0-9a-f]{64}$'
       OR p_request_sha256 IS NULL OR p_request_sha256 !~ '^[0-9a-f]{64}$'
       OR p_organization_id IS NULL OR p_fiscal_period_id IS NULL OR p_journal_date IS NULL
       OR p_journal_kind NOT IN ('MANUAL_JOURNAL','CORRECTION','REVERSAL')
       OR p_document_reference IS NULL OR length(btrim(p_document_reference)) NOT BETWEEN 1 AND 120
       OR p_memo IS NOT NULL AND length(p_memo)>4000
       OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 3 AND 500 THEN
        RAISE EXCEPTION 'Manual Journal create command contains invalid or missing fields.'
            USING ERRCODE='22023';
    END IF;

    v_operation:=CASE p_journal_kind WHEN 'CORRECTION' THEN 'CORRECTION'
        WHEN 'REVERSAL' THEN 'REVERSAL' ELSE 'CREATE' END;
    IF p_journal_kind='REVERSAL' THEN
        IF NOT identity.has_live_account_permission(p_actor_account_id,p_session_id,p_credential_version,'finance.voucher.reverse') THEN
            RAISE EXCEPTION 'Manual Journal reversal permission denied.' USING ERRCODE='42501';
        END IF;
    ELSE
        IF NOT identity.has_live_account_permission(p_actor_account_id,p_session_id,p_credential_version,'finance.voucher.create') THEN
            RAISE EXCEPTION 'Manual Journal create permission denied.' USING ERRCODE='42501';
        END IF;
    END IF;
    v_is_owner:=identity.is_product_owner_account(p_actor_account_id);
    IF NOT v_is_owner THEN
        PERFORM 1 FROM identity.account_roles ar
        JOIN identity.roles r ON r.role_id=ar.role_id
         WHERE ar.account_id=p_actor_account_id
           AND ((p_journal_kind='REVERSAL' AND r.role_key IN ('accountant','manager'))
             OR (p_journal_kind<>'REVERSAL' AND r.role_key='accountant'))
         FOR SHARE OF ar,r;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Manual Journal command is outside the approved Accountant/Manager role boundary.'
                USING ERRCODE='42501';
        END IF;
    END IF;

    v_actor_org:=accounting.resolve_actor_organization_id(p_actor_account_id);
    IF v_actor_org IS DISTINCT FROM p_organization_id THEN
        RAISE EXCEPTION 'Manual Journal create is outside the actor Organization scope.'
            USING ERRCODE='42501';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended('MDGSM.ACCOUNTING.MANUAL.COMMAND|'||p_command_id::text,0));
    PERFORM pg_advisory_xact_lock(hashtextextended('MDGSM.ACCOUNTING.MANUAL.IDEMPOTENCY|'||p_idempotency_key,0));
    SELECT * INTO v_receipt FROM accounting.manual_journal_command_receipts r
     WHERE r.command_id=p_command_id OR r.idempotency_key=p_idempotency_key
     FOR UPDATE;
    IF FOUND THEN
        IF v_receipt.command_id<>p_command_id OR v_receipt.idempotency_key<>p_idempotency_key
           OR v_receipt.operation<>v_operation OR v_receipt.request_sha256<>p_request_sha256
           OR v_receipt.actor_account_id IS DISTINCT FROM p_actor_account_id THEN
            RAISE EXCEPTION 'Manual Journal command/idempotency identity was reused with a changed payload.'
                USING ERRCODE='23505';
        END IF;
        IF NOT EXISTS (SELECT 1 FROM accounting.journals j
                        WHERE j.journal_id=v_receipt.journal_id AND j.organization_id=v_actor_org
                          AND j.posting_origin='MANUAL_JOURNAL') THEN
            RAISE EXCEPTION 'Manual Journal replay is outside the actor Organization scope.'
                USING ERRCODE='42501';
        END IF;
        RETURN QUERY SELECT 'REPLAYED',v_receipt.journal_id,v_receipt.result_version,v_receipt.receipt_id;
        RETURN;
    END IF;

    SELECT * INTO v_period FROM accounting.fiscal_periods p
     WHERE p.organization_id=v_actor_org AND p.period_id=p_fiscal_period_id
       AND p_journal_date BETWEEN p.starts_on AND p.ends_on
     FOR UPDATE;
    IF NOT FOUND OR v_period.status<>'Open' THEN
        RAISE EXCEPTION 'Manual Journal requires the exact open fiscal period and date.'
            USING ERRCODE='23514';
    END IF;

    IF p_journal_kind IN ('CORRECTION','REVERSAL') THEN
        SELECT * INTO v_parent FROM accounting.journals j
         WHERE j.journal_id=p_parent_journal_id AND j.posting_origin='MANUAL_JOURNAL'
           AND j.status='FINALIZED' AND j.organization_id=v_actor_org
         FOR UPDATE;
        IF NOT FOUND OR (p_journal_kind='REVERSAL' AND v_parent.journal_kind='REVERSAL') THEN
            RAISE EXCEPTION 'Manual correction/reversal target must be a finalized Journal in the same Organization.'
                USING ERRCODE='23514';
        END IF;
        IF p_journal_kind='REVERSAL' THEN
            SELECT count(*) INTO v_line_count FROM accounting.journal_lines WHERE journal_lines.journal_id=v_parent.journal_id;
        END IF;
    ELSIF p_parent_journal_id IS NOT NULL THEN
        RAISE EXCEPTION 'A new base Manual Journal cannot specify a parent.'
            USING ERRCODE='23514';
    END IF;

    v_event_type:=CASE p_journal_kind
        WHEN 'CORRECTION' THEN 'ManualJournalCorrectionCreated'
        WHEN 'REVERSAL' THEN 'ManualJournalReversalCreated'
        ELSE 'ManualJournalCreated'
    END;
    INSERT INTO accounting.audit_outbox_events
        (event_id,event_type,aggregate_id,aggregate_version,actor_reference,correlation_reference,payload,created_at_utc)
    VALUES(v_event_id,v_event_type,p_journal_id,1,p_actor_account_id::text,p_command_id::text,
        jsonb_build_object('journalId',p_journal_id,'journalKind',p_journal_kind,
            'organizationId',v_actor_org,'fiscalPeriodId',p_fiscal_period_id,
            'effectiveDate',p_journal_date,'parentJournalId',p_parent_journal_id,
            'documentReference',p_document_reference,'reason',p_reason,
            'requestSha256',p_request_sha256),v_now);
    INSERT INTO accounting.audit_outbox_delivery(event_id) VALUES(v_event_id);

    INSERT INTO accounting.manual_journal_command_receipts
        (receipt_id,command_id,idempotency_key,journal_id,operation,request_sha256,
         expected_version,result_version,actor_account_id,actor_reference,reason,request_snapshot,created_at_utc)
    VALUES(v_receipt_id,p_command_id,p_idempotency_key,p_journal_id,v_operation,p_request_sha256,
        NULL,1,p_actor_account_id,p_actor_account_id::text,p_reason,
        jsonb_build_object('journalKind',p_journal_kind,'organizationId',v_actor_org,
            'fiscalPeriodId',p_fiscal_period_id,'journalDate',p_journal_date,
            'parentJournalId',p_parent_journal_id,'documentReference',p_document_reference,
            'memo',p_memo,'reason',p_reason,'auditIntentId',v_event_id),v_now);

    INSERT INTO accounting.journals
        (journal_id,source_document_id,organization_id,fiscal_period_id,journal_date,journal_kind,
         idempotency_key,payload_sha256,status,created_by,created_at_utc,created_audit_intent_id,
         finalized_by,finalized_at_utc,finalized_audit_intent_id,version,
         posting_origin,financial_event_id,source_module,source_document_reference,source_event_id,
         source_event_type,source_version,posting_purpose,posting_rule_version,posting_rule_sha256,
         posting_rule_snapshot,source_event_snapshot,source_event_sha256,tax_policy_snapshot,coa_snapshot,
         posting_identity,posting_line_count,receipt_id,manual_document_reference,manual_memo,
         manual_parent_journal_id,manual_last_command_id,manual_line_count)
    VALUES(p_journal_id,NULL,v_actor_org,p_fiscal_period_id,p_journal_date,p_journal_kind,
        p_idempotency_key,p_request_sha256,'DRAFT',p_actor_account_id::text,v_now,v_event_id,
        NULL,NULL,NULL,1,'MANUAL_JOURNAL',NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,
        NULL,NULL,NULL,NULL,NULL,NULL,NULL,p_document_reference,p_memo,
        p_parent_journal_id,p_command_id,v_line_count);

    IF p_journal_kind='REVERSAL' THEN
        INSERT INTO accounting.journal_lines
            (journal_line_id,journal_id,source_document_line_id,line_number,account_code,account_id,
             account_definition_version,account_definition_snapshot,debit_irr,credit_irr,dimensions,
             posting_rule_line_sequence,posting_rule_line_snapshot,amount_basis_snapshot)
        SELECT uuidv7(),p_journal_id,NULL,l.line_number,l.account_code,l.account_id,
               l.account_definition_version,l.account_definition_snapshot,
               l.credit_irr,l.debit_irr,l.dimensions,NULL,NULL,NULL
          FROM accounting.journal_lines l
         WHERE l.journal_id=p_parent_journal_id
         ORDER BY l.line_number;
    END IF;

    INSERT INTO accounting.manual_journal_history
        (history_id,journal_id,event_type,from_status,to_status,aggregate_version,
         actor_account_id,actor_reference,reason,receipt_id,audit_intent_id,occurred_at_utc)
    VALUES(uuidv7(),p_journal_id,CASE p_journal_kind
            WHEN 'CORRECTION' THEN 'CORRECTED'
            WHEN 'REVERSAL' THEN 'REVERSED'
            ELSE 'CREATED' END,
        NULL,'DRAFT',1,p_actor_account_id,p_actor_account_id::text,p_reason,v_receipt_id,v_event_id,v_now);

    RETURN QUERY SELECT 'CREATED'::text,p_journal_id,1::bigint,v_receipt_id;
END;
$$;

CREATE FUNCTION accounting.update_manual_journal_draft(
    p_actor_account_id uuid,p_session_id uuid,p_credential_version bigint,
    p_command_id uuid,p_idempotency_key text,p_request_sha256 text,
    p_journal_id uuid,p_expected_version bigint,p_journal_date date,
    p_document_reference text,p_memo text,p_reason text,p_lines jsonb
)
RETURNS TABLE(outcome text,journal_id uuid,version bigint,receipt_id uuid)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,accounting,identity,pg_temp
AS $$
DECLARE
    v_actor_org uuid;
    v_journal accounting.journals%ROWTYPE;
    v_receipt accounting.manual_journal_command_receipts%ROWTYPE;
    v_period accounting.fiscal_periods%ROWTYPE;
    v_receipt_id uuid:=uuidv7();
    v_event_id uuid:=uuidv7();
    v_now timestamptz:=clock_timestamp();
    v_line jsonb;
    v_ordinal bigint;
    v_account_code varchar(6);
    v_account_id uuid;
    v_def_version integer;
    v_definition accounting.coa_account_definitions%ROWTYPE;
    v_debit_text text;
    v_credit_text text;
    v_debit bigint;
    v_credit bigint;
    v_dimensions jsonb;
    v_snapshot jsonb;
    v_line_count integer:=0;
BEGIN
    IF NOT identity.has_live_account_permission(p_actor_account_id,p_session_id,p_credential_version,'finance.voucher.create') THEN
        RAISE EXCEPTION 'Manual Journal draft update permission denied.' USING ERRCODE='42501';
    END IF;
    IF p_command_id IS NULL OR p_command_id='00000000-0000-0000-0000-000000000000'::uuid
       OR p_idempotency_key IS NULL OR p_idempotency_key !~ '^[0-9a-f]{64}$'
       OR p_request_sha256 IS NULL OR p_request_sha256 !~ '^[0-9a-f]{64}$'
       OR p_journal_id IS NULL OR p_expected_version IS NULL OR p_expected_version<=0
       OR p_journal_date IS NULL OR p_document_reference IS NULL
       OR length(btrim(p_document_reference)) NOT BETWEEN 1 AND 120
       OR p_memo IS NOT NULL AND length(p_memo)>4000
       OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 3 AND 500
       OR jsonb_typeof(p_lines) IS DISTINCT FROM 'array'
       OR jsonb_array_length(p_lines)>500 THEN
        RAISE EXCEPTION 'Manual Journal draft update command contains invalid fields or lines.'
            USING ERRCODE='22023';
    END IF;
    IF NOT identity.is_product_owner_account(p_actor_account_id) THEN
        PERFORM 1 FROM identity.account_roles ar JOIN identity.roles r ON r.role_id=ar.role_id
         WHERE ar.account_id=p_actor_account_id AND r.role_key='accountant'
         FOR SHARE OF ar,r;
        IF NOT FOUND THEN RAISE EXCEPTION 'Draft update is restricted to Accountant and Product Owner.' USING ERRCODE='42501'; END IF;
    END IF;
    v_actor_org:=accounting.resolve_actor_organization_id(p_actor_account_id);

    PERFORM pg_advisory_xact_lock(hashtextextended('MDGSM.ACCOUNTING.MANUAL.COMMAND|'||p_command_id::text,0));
    PERFORM pg_advisory_xact_lock(hashtextextended('MDGSM.ACCOUNTING.MANUAL.IDEMPOTENCY|'||p_idempotency_key,0));
    SELECT * INTO v_receipt FROM accounting.manual_journal_command_receipts
     WHERE command_id=p_command_id OR idempotency_key=p_idempotency_key FOR UPDATE;
    IF FOUND THEN
        IF v_receipt.command_id<>p_command_id OR v_receipt.idempotency_key<>p_idempotency_key
           OR v_receipt.operation<>'DRAFT_UPDATE' OR v_receipt.request_sha256<>p_request_sha256
           OR v_receipt.actor_account_id IS DISTINCT FROM p_actor_account_id THEN
            RAISE EXCEPTION 'Manual Journal draft command identity was reused with a changed payload.' USING ERRCODE='23505';
        END IF;
        IF NOT EXISTS (SELECT 1 FROM accounting.journals j WHERE j.journal_id=v_receipt.journal_id
                        AND j.organization_id=v_actor_org AND j.posting_origin='MANUAL_JOURNAL') THEN
            RAISE EXCEPTION 'Manual Journal draft replay is outside the actor Organization scope.' USING ERRCODE='42501';
        END IF;
        RETURN QUERY SELECT 'REPLAYED',v_receipt.journal_id,v_receipt.result_version,v_receipt.receipt_id;
        RETURN;
    END IF;

    SELECT j.* INTO v_journal FROM accounting.journals AS j
     WHERE j.journal_id=p_journal_id AND j.organization_id=v_actor_org
       AND j.posting_origin='MANUAL_JOURNAL'
     FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Manual Journal was not found in the actor Organization.' USING ERRCODE='P0002'; END IF;
    IF v_journal.status<>'DRAFT' OR v_journal.version<>p_expected_version THEN
        RAISE EXCEPTION 'Manual Journal changed or is finalized; reload the Draft before editing.' USING ERRCODE='40001';
    END IF;
    IF v_journal.journal_kind='REVERSAL' THEN
        RAISE EXCEPTION 'Manual reversal lines are generated as the exact inverse of the source Journal and cannot be edited.'
            USING ERRCODE='23514';
    END IF;

    SELECT * INTO v_period FROM accounting.fiscal_periods
     WHERE period_id=v_journal.fiscal_period_id AND organization_id=v_actor_org
       AND p_journal_date BETWEEN starts_on AND ends_on
     FOR UPDATE;
    IF NOT FOUND OR v_period.status<>'Open' THEN
        RAISE EXCEPTION 'Manual Journal draft update requires an open FiscalPeriod and valid date.' USING ERRCODE='23514';
    END IF;

    INSERT INTO accounting.audit_outbox_events
        (event_id,event_type,aggregate_id,aggregate_version,actor_reference,correlation_reference,payload,created_at_utc)
    VALUES(v_event_id,'ManualJournalDraftUpdated',p_journal_id,v_journal.version+1,
        p_actor_account_id::text,p_command_id::text,
        jsonb_build_object('journalId',p_journal_id,'fromVersion',v_journal.version,
            'toVersion',v_journal.version+1,'journalDate',p_journal_date,
            'documentReference',p_document_reference,'reason',p_reason,'requestSha256',p_request_sha256),v_now);
    INSERT INTO accounting.audit_outbox_delivery(event_id) VALUES(v_event_id);
    INSERT INTO accounting.manual_journal_command_receipts
        (receipt_id,command_id,idempotency_key,journal_id,operation,request_sha256,
         expected_version,result_version,actor_account_id,actor_reference,reason,request_snapshot,created_at_utc)
    VALUES(v_receipt_id,p_command_id,p_idempotency_key,p_journal_id,'DRAFT_UPDATE',p_request_sha256,
        v_journal.version,v_journal.version+1,p_actor_account_id,p_actor_account_id::text,p_reason,
        jsonb_build_object('auditIntentId',v_event_id,'journalDate',p_journal_date,
            'documentReference',p_document_reference,'memo',p_memo,'lines',p_lines),v_now);

    PERFORM set_config('mdgsm.accounting.manual_command_id',p_command_id::text,true);
    DELETE FROM accounting.journal_lines AS jl WHERE jl.journal_id=p_journal_id;

    FOR v_line,v_ordinal IN
        SELECT value,ordinality FROM jsonb_array_elements(p_lines) WITH ORDINALITY
    LOOP
        IF jsonb_typeof(v_line) IS DISTINCT FROM 'object'
           OR v_line - ARRAY['accountCode','debitIrr','creditIrr','dimensions'] <> '{}'::jsonb
           OR NOT (v_line ? 'accountCode')
           OR NOT (v_line ? 'debitIrr')
           OR NOT (v_line ? 'creditIrr') THEN
            RAISE EXCEPTION 'Manual Journal line must contain only accountCode, debitIrr, creditIrr and optional dimensions.'
                USING ERRCODE='22023';
        END IF;
        v_account_code:=v_line->>'accountCode';
        IF v_account_code IS NULL OR v_account_code !~ '^[1-9][0-9]{3,5}$' THEN
            RAISE EXCEPTION 'Manual Journal account code is invalid.' USING ERRCODE='22023';
        END IF;
        v_debit_text:=COALESCE(v_line->>'debitIrr','0');
        v_credit_text:=COALESCE(v_line->>'creditIrr','0');
        IF v_debit_text !~ '^(0|[1-9][0-9]*)$' OR v_credit_text !~ '^(0|[1-9][0-9]*)$'
           OR (v_debit_text::numeric>0)=(v_credit_text::numeric>0)
           OR v_debit_text::numeric>9223372036854775807::numeric
           OR v_credit_text::numeric>9223372036854775807::numeric THEN
            RAISE EXCEPTION 'Manual Journal line requires one positive integer IRR side and one zero side without bigint overflow.'
                USING ERRCODE='23514';
        END IF;
        IF v_line ? 'dimensions'
           AND jsonb_typeof(v_line->'dimensions') NOT IN ('object','null') THEN
            RAISE EXCEPTION 'Manual Journal dimensions must be a JSON object or null.' USING ERRCODE='22023';
        END IF;
        SELECT r.account_id INTO v_account_id
          FROM accounting.coa_account_registry r
         WHERE r.account_code=v_account_code AND r.record_kind='ACCOUNT'
           AND r.account_code<>'110809'
         FOR KEY SHARE OF r;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Manual Journal account is not a usable COA registry account.'
                USING ERRCODE='23514';
        END IF;

        SELECT d.* INTO v_definition
          FROM accounting.coa_account_definitions d
         WHERE d.account_code=v_account_code
           AND d.definition_version=(
                SELECT max(d2.definition_version) FROM accounting.coa_account_definitions d2
                 WHERE d2.account_code=v_account_code)
           AND d.account_status='ACTIVE'
         FOR KEY SHARE OF d;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Manual Journal account does not have a current ACTIVE definition.'
                USING ERRCODE='23514';
        END IF;
        v_def_version:=v_definition.definition_version;
        v_dimensions:=CASE WHEN v_line ? 'dimensions' AND jsonb_typeof(v_line->'dimensions')='object'
                            THEN v_line->'dimensions' ELSE NULL END;
        v_snapshot:=jsonb_build_object('accountId',v_account_id::text,
            'accountCode',v_account_code,'definitionVersion',v_def_version,'definition',to_jsonb(v_definition));
        INSERT INTO accounting.journal_lines
            (journal_line_id,journal_id,source_document_line_id,line_number,
             account_code,account_id,account_definition_version,account_definition_snapshot,
             debit_irr,credit_irr,dimensions,posting_rule_line_sequence,posting_rule_line_snapshot,amount_basis_snapshot)
        VALUES(uuidv7(),p_journal_id,NULL,v_ordinal::integer,v_account_code,v_account_id,v_def_version,v_snapshot,
            v_debit_text::bigint,v_credit_text::bigint,v_dimensions,NULL,NULL,NULL);
        v_line_count:=v_line_count+1;
    END LOOP;

    UPDATE accounting.journals AS j
       SET journal_date=p_journal_date,manual_document_reference=p_document_reference,
           manual_memo=p_memo,manual_line_count=v_line_count,
           manual_last_command_id=p_command_id,version=v_journal.version+1
     WHERE j.journal_id=p_journal_id;

    INSERT INTO accounting.manual_journal_history
        (history_id,journal_id,event_type,from_status,to_status,aggregate_version,
         actor_account_id,actor_reference,reason,receipt_id,audit_intent_id,occurred_at_utc)
    VALUES(uuidv7(),p_journal_id,'DRAFT_UPDATED','DRAFT','DRAFT',v_journal.version+1,
        p_actor_account_id,p_actor_account_id::text,p_reason,v_receipt_id,v_event_id,v_now);

    RETURN QUERY SELECT 'UPDATED',p_journal_id,v_journal.version+1,v_receipt_id;
END;
$$;

CREATE FUNCTION accounting.finalize_manual_journal(
    p_actor_account_id uuid,p_session_id uuid,p_credential_version bigint,
    p_command_id uuid,p_idempotency_key text,p_request_sha256 text,
    p_journal_id uuid,p_expected_version bigint,p_reason text
)
RETURNS TABLE(outcome text,journal_id uuid,version bigint,receipt_id uuid)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,accounting,identity,pg_temp
AS $$
DECLARE
    v_actor_org uuid;
    v_journal accounting.journals%ROWTYPE;
    v_receipt accounting.manual_journal_command_receipts%ROWTYPE;
    v_receipt_id uuid:=uuidv7();
    v_event_id uuid:=uuidv7();
    v_now timestamptz:=clock_timestamp();
BEGIN
    IF NOT identity.has_live_account_permission(p_actor_account_id,p_session_id,p_credential_version,'finance.voucher.post')
       AND NOT identity.has_live_account_permission(p_actor_account_id,p_session_id,p_credential_version,'finance.voucher.reverse') THEN
        RAISE EXCEPTION 'Manual Journal finalize/reversal permission denied.' USING ERRCODE='42501';
    END IF;
    IF p_command_id IS NULL OR p_idempotency_key IS NULL OR p_idempotency_key !~ '^[0-9a-f]{64}$'
       OR p_request_sha256 IS NULL OR p_request_sha256 !~ '^[0-9a-f]{64}$'
       OR p_journal_id IS NULL OR p_expected_version IS NULL OR p_expected_version<=0
       OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 3 AND 500 THEN
        RAISE EXCEPTION 'Manual Journal finalization command is invalid.' USING ERRCODE='22023';
    END IF;
    IF NOT identity.is_product_owner_account(p_actor_account_id) THEN
        PERFORM 1 FROM identity.account_roles ar JOIN identity.roles r ON r.role_id=ar.role_id
         WHERE ar.account_id=p_actor_account_id AND r.role_key IN ('accountant','manager')
         FOR SHARE OF ar,r;
        IF NOT FOUND THEN RAISE EXCEPTION 'Manual Journal finalization is restricted to Accountant/Manager and Product Owner.' USING ERRCODE='42501'; END IF;
    END IF;
    v_actor_org:=accounting.resolve_actor_organization_id(p_actor_account_id);
    PERFORM pg_advisory_xact_lock(hashtextextended('MDGSM.ACCOUNTING.MANUAL.COMMAND|'||p_command_id::text,0));
    PERFORM pg_advisory_xact_lock(hashtextextended('MDGSM.ACCOUNTING.MANUAL.IDEMPOTENCY|'||p_idempotency_key,0));
    SELECT * INTO v_receipt FROM accounting.manual_journal_command_receipts
     WHERE command_id=p_command_id OR idempotency_key=p_idempotency_key FOR UPDATE;
    IF FOUND THEN
        IF v_receipt.command_id<>p_command_id OR v_receipt.idempotency_key<>p_idempotency_key
           OR v_receipt.operation<>'FINALIZE' OR v_receipt.request_sha256<>p_request_sha256
           OR v_receipt.actor_account_id IS DISTINCT FROM p_actor_account_id THEN
            RAISE EXCEPTION 'Manual Journal finalization idempotency payload conflict.' USING ERRCODE='23505';
        END IF;
        IF NOT EXISTS (SELECT 1 FROM accounting.journals j WHERE j.journal_id=v_receipt.journal_id
                        AND j.organization_id=v_actor_org AND j.posting_origin='MANUAL_JOURNAL') THEN
            RAISE EXCEPTION 'Manual Journal finalization replay is outside actor scope.' USING ERRCODE='42501';
        END IF;
        RETURN QUERY SELECT 'REPLAYED',v_receipt.journal_id,v_receipt.result_version,v_receipt.receipt_id;
        RETURN;
    END IF;
    SELECT j.* INTO v_journal FROM accounting.journals AS j
     WHERE j.journal_id=p_journal_id AND j.organization_id=v_actor_org AND j.posting_origin='MANUAL_JOURNAL'
     FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Manual Journal was not found.' USING ERRCODE='P0002'; END IF;
    IF v_journal.journal_kind='REVERSAL' THEN
        IF NOT identity.has_live_account_permission(p_actor_account_id,p_session_id,p_credential_version,'finance.voucher.reverse') THEN
            RAISE EXCEPTION 'Manual Journal reversal requires finance.voucher.reverse.' USING ERRCODE='42501';
        END IF;
    ELSIF NOT identity.has_live_account_permission(p_actor_account_id,p_session_id,p_credential_version,'finance.voucher.post') THEN
        RAISE EXCEPTION 'Manual Journal finalization requires finance.voucher.post.' USING ERRCODE='42501';
    END IF;
    IF v_journal.status<>'DRAFT' OR v_journal.version<>p_expected_version THEN
        RAISE EXCEPTION 'Manual Journal changed or is no longer Draft.' USING ERRCODE='40001';
    END IF;

    INSERT INTO accounting.audit_outbox_events
        (event_id,event_type,aggregate_id,aggregate_version,actor_reference,correlation_reference,payload,created_at_utc)
    VALUES(v_event_id,'ManualJournalFinalized',p_journal_id,v_journal.version+1,
        p_actor_account_id::text,p_command_id::text,
        jsonb_build_object('journalId',p_journal_id,'fromVersion',v_journal.version,
            'toVersion',v_journal.version+1,'reason',p_reason,'requestSha256',p_request_sha256),v_now);
    INSERT INTO accounting.audit_outbox_delivery(event_id) VALUES(v_event_id);
    INSERT INTO accounting.manual_journal_command_receipts
        (receipt_id,command_id,idempotency_key,journal_id,operation,request_sha256,
         expected_version,result_version,actor_account_id,actor_reference,reason,request_snapshot,created_at_utc)
    VALUES(v_receipt_id,p_command_id,p_idempotency_key,p_journal_id,'FINALIZE',p_request_sha256,
        v_journal.version,v_journal.version+1,p_actor_account_id,p_actor_account_id::text,p_reason,
        jsonb_build_object('auditIntentId',v_event_id),v_now);
    UPDATE accounting.journals AS j
       SET status='FINALIZED',finalized_by=p_actor_account_id::text,
           finalized_at_utc=v_now,finalized_audit_intent_id=v_event_id,
           manual_last_command_id=p_command_id,version=v_journal.version+1
     WHERE j.journal_id=p_journal_id;
    INSERT INTO accounting.manual_journal_history
        (history_id,journal_id,event_type,from_status,to_status,aggregate_version,
         actor_account_id,actor_reference,reason,receipt_id,audit_intent_id,occurred_at_utc)
    VALUES(uuidv7(),p_journal_id,'FINALIZED','DRAFT','FINALIZED',v_journal.version+1,
        p_actor_account_id,p_actor_account_id::text,p_reason,v_receipt_id,v_event_id,v_now);
    RETURN QUERY SELECT 'FINALIZED',p_journal_id,v_journal.version+1,v_receipt_id;
END;
$$;

CREATE FUNCTION accounting.list_manual_journal_accounts(
    p_actor_account_id uuid,
    p_session_id uuid,
    p_credential_version bigint,
    p_effective_date date
)
RETURNS TABLE(
    account_id uuid,
    account_code text,
    title_fa text,
    nature text,
    normal_balance text,
    account_definition_version integer,
    authorization_version integer
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,accounting,identity,pg_temp
AS $$
BEGIN
    IF NOT identity.has_live_account_permission(
        p_actor_account_id,p_session_id,p_credential_version,'finance.read') THEN
        RAISE EXCEPTION 'Manual Journal account list permission denied.' USING ERRCODE='42501';
    END IF;
    IF p_effective_date IS NULL OR NOT isfinite(p_effective_date) THEN
        RAISE EXCEPTION 'Manual Journal account list requires a finite effective date.' USING ERRCODE='22023';
    END IF;

    RETURN QUERY
    SELECT r.account_id,r.account_code::text,d.canonical_title_fa,d.nature,d.normal_balance,
           d.definition_version,a.authorization_version
      FROM accounting.manual_account_authorization_current a
      JOIN accounting.coa_account_registry r
        ON r.account_code=a.account_code AND r.account_id=a.account_id
       AND r.record_kind='ACCOUNT' AND r.account_code<>'110809'
      JOIN accounting.coa_account_definitions d
        ON d.account_code=a.account_code
       AND d.definition_version=a.account_definition_version
       AND d.definition_version=(
            SELECT max(current_definition.definition_version)
              FROM accounting.coa_account_definitions current_definition
             WHERE current_definition.account_code=a.account_code)
     WHERE a.disposition='ALLOW'
       AND p_effective_date BETWEEN a.effective_from AND COALESCE(a.effective_to,'infinity'::date)
       AND d.account_status='ACTIVE'
       AND d.canonical_status='CONTROL_ONLY'
       AND d.canonical_title_fa IS NOT NULL AND btrim(d.canonical_title_fa)<>''
       AND d.nature IS NOT NULL AND btrim(d.nature)<>''
       AND d.normal_balance IS NOT NULL
       AND d.subledger_contract IS NULL
       AND d.tax_mode_constraint IS NULL
       AND (d.effective_from IS NULL OR p_effective_date>=d.effective_from)
       AND (d.effective_to IS NULL OR p_effective_date<=d.effective_to)
       AND EXISTS (
            SELECT 1 FROM accounting.coa_current_account_tree t
             WHERE t.node_kind='ACCOUNT' AND t.account_code=a.account_code
               AND t.has_children IS FALSE)
     ORDER BY a.account_code;
END;
$$;

CREATE FUNCTION accounting.get_manual_journal(
    p_actor_account_id uuid,p_session_id uuid,p_credential_version bigint,p_journal_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,accounting,identity,pg_temp
AS $$
DECLARE
    v_actor_org uuid;
    v_result jsonb;
BEGIN
    IF NOT identity.has_live_account_permission(p_actor_account_id,p_session_id,p_credential_version,'finance.read') THEN
        RAISE EXCEPTION 'Manual Journal read permission denied.' USING ERRCODE='42501';
    END IF;
    v_actor_org:=accounting.resolve_actor_organization_id(p_actor_account_id);
    SELECT jsonb_build_object(
        'journal',jsonb_build_object(
            'journalId',j.journal_id,'organizationId',j.organization_id,
            'fiscalPeriodId',j.fiscal_period_id,'journalDate',j.journal_date,
            'journalKind',j.journal_kind,'documentReference',j.manual_document_reference,
            'memo',j.manual_memo,'parentJournalId',j.manual_parent_journal_id,
            'status',j.status,'version',j.version,'lineCount',j.manual_line_count,
            'createdBy',j.created_by,'createdAtUtc',j.created_at_utc,
            'finalizedBy',j.finalized_by,'finalizedAtUtc',j.finalized_at_utc),
        'lines',COALESCE((SELECT jsonb_agg(jsonb_build_object(
            'lineId',l.journal_line_id,'lineNumber',l.line_number,'accountCode',l.account_code,
            'accountId',l.account_id,'accountDefinitionVersion',l.account_definition_version,
            'accountDefinitionSnapshot',l.account_definition_snapshot,'debitIrr',l.debit_irr,
            'creditIrr',l.credit_irr,'dimensions',l.dimensions) ORDER BY l.line_number)
            FROM accounting.journal_lines l WHERE l.journal_id=j.journal_id),'[]'::jsonb),
        'history',COALESCE((SELECT jsonb_agg(jsonb_build_object(
            'eventType',h.event_type,'fromStatus',h.from_status,'toStatus',h.to_status,
            'aggregateVersion',h.aggregate_version,'actorReference',h.actor_reference,
            'reason',h.reason,'occurredAtUtc',h.occurred_at_utc,'auditIntentId',h.audit_intent_id)
            ORDER BY h.aggregate_version) FROM accounting.manual_journal_history h
            WHERE h.journal_id=j.journal_id),'[]'::jsonb))
      INTO v_result
      FROM accounting.journals j
     WHERE j.journal_id=p_journal_id AND j.organization_id=v_actor_org
       AND j.posting_origin='MANUAL_JOURNAL';
    RETURN v_result;
END;
$$;

CREATE FUNCTION accounting.list_manual_journals(
    p_actor_account_id uuid,p_session_id uuid,p_credential_version bigint,
    p_fiscal_period_id uuid,p_status text,p_limit integer,p_before_created_at timestamptz
)
RETURNS TABLE(journal_id uuid,fiscal_period_id uuid,journal_date date,journal_kind text,
              document_reference text,status text,version bigint,created_at_utc timestamptz)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,accounting,identity,pg_temp
AS $$
DECLARE v_actor_org uuid;
BEGIN
    IF NOT identity.has_live_account_permission(p_actor_account_id,p_session_id,p_credential_version,'finance.read') THEN
        RAISE EXCEPTION 'Manual Journal read permission denied.' USING ERRCODE='42501';
    END IF;
    IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 200
       OR p_status IS NOT NULL AND p_status NOT IN ('DRAFT','FINALIZED') THEN
        RAISE EXCEPTION 'Manual Journal list filter is invalid.' USING ERRCODE='22023';
    END IF;
    v_actor_org:=accounting.resolve_actor_organization_id(p_actor_account_id);
    RETURN QUERY
    SELECT j.journal_id,j.fiscal_period_id,j.journal_date,j.journal_kind,
           j.manual_document_reference,j.status,j.version,j.created_at_utc
      FROM accounting.journals j
     WHERE j.organization_id=v_actor_org AND j.posting_origin='MANUAL_JOURNAL'
       AND (p_fiscal_period_id IS NULL OR j.fiscal_period_id=p_fiscal_period_id)
       AND (p_status IS NULL OR j.status=p_status)
       AND (p_before_created_at IS NULL OR j.created_at_utc<p_before_created_at)
     ORDER BY j.created_at_utc DESC,j.journal_id DESC
     LIMIT p_limit;
END;
$$;

-- Migration must preserve the blocked account baseline and must never infer ALLOW.
DO $verify$
BEGIN
    IF (SELECT count(*) FROM accounting.manual_account_authorizations)<>0 THEN
        RAISE EXCEPTION 'Migration 0057 must not seed Manual account authorizations.'
            USING ERRCODE='23514';
    END IF;
    IF EXISTS (SELECT 1 FROM accounting.journals WHERE posting_origin='MANUAL_JOURNAL') THEN
        RAISE EXCEPTION 'Fresh 0057 implementation unexpectedly found pre-existing Manual Journals.'
            USING ERRCODE='23514';
    END IF;
    IF (SELECT count(*) FROM accounting.coa_account_channel_dispositions
         WHERE channel='MANUAL_JOURNAL' AND disposition='BLOCKED')<>81 THEN
        RAISE EXCEPTION 'Migration 0057 must preserve all 81 immutable blocked COA Manual Journal dispositions.'
            USING ERRCODE='23514';
    END IF;
END;
$verify$;

-- Least privilege: command functions are the only Runtime write boundary.
ALTER TABLE accounting.manual_account_authorizations OWNER TO mdgsm_schema_owner;
ALTER TABLE accounting.manual_journal_command_receipts OWNER TO mdgsm_schema_owner;
ALTER TABLE accounting.manual_journal_history OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.manual_journal_reject_mutation() OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.opening_balance_reject_mutation() OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.manual_journal_guard_authorization_insert() OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.record_manual_account_authorization(uuid,uuid,bigint,uuid,text,text,text,integer,text,date,date,text,smallint,text) OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.manual_journal_assert_header_insert(accounting.journals) OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.manual_journal_assert_line_insert(accounting.journal_lines,accounting.journals) OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.manual_journal_assert_header_update(accounting.journals,accounting.journals) OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.manual_journal_assert_deferred_balance(uuid) OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.manual_journal_deferred_balance_trigger() OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.manual_journal_guard_history_insert() OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.create_manual_journal(uuid,uuid,bigint,uuid,uuid,text,text,uuid,uuid,date,text,uuid,text,text,text) OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.update_manual_journal_draft(uuid,uuid,bigint,uuid,text,text,uuid,bigint,date,text,text,text,jsonb) OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.finalize_manual_journal(uuid,uuid,bigint,uuid,text,text,uuid,bigint,text) OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.list_manual_journal_accounts(uuid,uuid,bigint,date) OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.get_manual_journal(uuid,uuid,bigint,uuid) OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.list_manual_journals(uuid,uuid,bigint,uuid,text,integer,timestamptz) OWNER TO mdgsm_schema_owner;

REVOKE ALL ON TABLE accounting.manual_account_authorizations,
    accounting.manual_journal_command_receipts,accounting.manual_journal_history FROM PUBLIC;
-- Runtime is provisioned after all application migrations. The separate
-- accounting-first-run-runtime-role-grants.sql script revokes the whole schema
-- before granting the exact fixed-function surface; do not assume the role exists here.
REVOKE ALL ON FUNCTION accounting.manual_journal_guard_authorization_insert(),
    accounting.record_manual_account_authorization(uuid,uuid,bigint,uuid,text,text,text,integer,text,date,date,text,smallint,text),
    accounting.manual_journal_reject_mutation(),
    accounting.manual_journal_assert_header_insert(accounting.journals),
    accounting.manual_journal_assert_line_insert(accounting.journal_lines,accounting.journals),
    accounting.manual_journal_assert_header_update(accounting.journals,accounting.journals),
    accounting.manual_journal_assert_deferred_balance(uuid),
    accounting.manual_journal_deferred_balance_trigger(),
    accounting.manual_journal_guard_history_insert(),
    accounting.opening_balance_reject_mutation()
FROM PUBLIC;

REVOKE ALL ON FUNCTION
    accounting.record_manual_account_authorization(uuid,uuid,bigint,uuid,text,text,text,integer,text,date,date,text,smallint,text),
    accounting.create_manual_journal(uuid,uuid,bigint,uuid,uuid,text,text,uuid,uuid,date,text,uuid,text,text,text),
    accounting.update_manual_journal_draft(uuid,uuid,bigint,uuid,text,text,uuid,bigint,date,text,text,text,jsonb),
    accounting.finalize_manual_journal(uuid,uuid,bigint,uuid,text,text,uuid,bigint,text),
    accounting.get_manual_journal(uuid,uuid,bigint,uuid),
    accounting.list_manual_journal_accounts(uuid,uuid,bigint,date),
    accounting.list_manual_journals(uuid,uuid,bigint,uuid,text,integer,timestamptz)
FROM PUBLIC;

-- Fixed Runtime grants are intentionally applied only by
-- database/operations/accounting-first-run-runtime-role-grants.sql after the
-- restricted mdgsm_runtime role has been created and verified.

COMMENT ON TABLE accounting.manual_account_authorizations IS
    'Append-only, evidence-backed exact COA definition version authorization for manual Journal entries. Missing or latest BLOCK means blocked; no account is seeded ALLOW. Every authorization is recorded by the live immutable Product Owner and has a same-transaction AuditIntent/Outbox.';
COMMENT ON FUNCTION accounting.record_manual_account_authorization(uuid,uuid,bigint,uuid,text,text,text,integer,text,date,date,text,smallint,text) IS
    'Owner-only, live-session, idempotent command to append an exact-version manual account authorization; it never changes the immutable 0054 channel dispositions.';
COMMENT ON TABLE accounting.manual_journal_command_receipts IS
    'Immutable command, idempotency, payload, actor and committed result receipts for canonical Manual Journal lifecycle commands.';
COMMENT ON TABLE accounting.manual_journal_history IS
    'Append-only Manual Journal lifecycle events with same-transaction AuditIntent and immutable command receipt linkage.';
COMMENT ON COLUMN accounting.journals.posting_origin IS
    'Canonical Journal origin: OPENING_BALANCE, GENERAL_POSTING or MANUAL_JOURNAL. All paths share the same Journal ledger and database guards.';
