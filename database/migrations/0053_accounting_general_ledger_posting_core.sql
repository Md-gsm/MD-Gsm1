-- MD-Gsm Accounting Migration 0053
-- Generic General Ledger / Posting Core.
-- Extends the canonical Journal / JournalLine created by Migration 0050.
-- No parallel ledger, no accepted Rule seed, no active source-module adapter,
-- no runtime grants, no Posting Release and no production activation.

BEGIN;

DO $preflight$
BEGIN
    IF to_regclass('accounting.journals') IS NULL
       OR to_regclass('accounting.journal_lines') IS NULL
       OR to_regclass('accounting.fiscal_periods') IS NULL
       OR to_regclass('accounting.coa_current_chart_of_accounts') IS NULL
       OR to_regclass('accounting.audit_outbox_events') IS NULL
       OR to_regclass('accounting.audit_outbox_delivery') IS NULL
       OR to_regclass('accounting.opening_balance_documents') IS NULL
       OR to_regclass('accounting.opening_balance_document_lines') IS NULL THEN
        RAISE EXCEPTION 'Migration 0053 requires canonical Journal, fiscal-period, COA Read Model, Audit Outbox and Opening Balance foundations.'
            USING ERRCODE='55000';
    END IF;

    IF (SELECT count(*) FROM accounting.journals) <>
       (SELECT count(*) FROM accounting.opening_balance_documents d
         JOIN accounting.journals j ON j.source_document_id=d.document_id)
       OR EXISTS (
           SELECT 1 FROM accounting.journals j
            WHERE j.source_document_id IS NULL
               OR j.posting_origin IS DISTINCT FROM 'OPENING_BALANCE'
       ) THEN
        RAISE EXCEPTION 'Migration 0053 found a non-canonical or incomplete pre-existing Opening Balance Journal population.'
            USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.coa_current_chart_of_accounts
         WHERE posting_eligibility<>'BLOCKED'
            OR postable IS TRUE
            OR direct_posting_allowed IS TRUE
    ) THEN
        RAISE EXCEPTION 'Migration 0053 refuses to alter the current globally blocked COA Posting gate.'
            USING ERRCODE='55000';
    END IF;
END;
$preflight$;

-- Every source module must obtain an explicit, source-owned technical activation record.
-- This table is intentionally empty in this migration.
CREATE TABLE accounting.posting_source_module_registry (
    source_module text NOT NULL CHECK (btrim(source_module)<>'' AND source_module=btrim(source_module)),
    source_event_type text NOT NULL CHECK (btrim(source_event_type)<>'' AND source_event_type=btrim(source_event_type)),
    validator_version integer NOT NULL CHECK (validator_version>0),
    status text NOT NULL DEFAULT 'BLOCKED' CHECK (status IN ('BLOCKED','ACTIVE','RETIRED')),
    source_reference text NOT NULL CHECK (btrim(source_reference)<>''),
    decision_reference text NOT NULL CHECK (btrim(decision_reference)<>''),
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (source_module,source_event_type,validator_version),
    CHECK (isfinite(recorded_at_utc))
);

-- Immutable versioned Rule definitions. Migration 0053 deliberately inserts no rule.
CREATE TABLE accounting.posting_rule_versions (
    financial_event_id varchar(6) NOT NULL
        REFERENCES accounting.coa_financial_events(event_code) ON DELETE RESTRICT,
    rule_version integer NOT NULL CHECK (rule_version>0),
    source_module text NOT NULL,
    source_event_type text NOT NULL,
    status text NOT NULL CHECK (status IN ('DRAFT','BLOCKED','ACCEPTED','INACTIVE')),
    effective_from date NOT NULL,
    effective_to date NULL,
    rule_definition jsonb NOT NULL CHECK (jsonb_typeof(rule_definition)='object'),
    rule_sha256 char(64) NOT NULL CHECK (rule_sha256 ~ '^[0-9a-f]{64}$'),
    source_reference text NOT NULL CHECK (btrim(source_reference)<>''),
    decision_reference text NOT NULL CHECK (btrim(decision_reference)<>''),
    created_by text NOT NULL CHECK (btrim(created_by)<>''),
    created_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    accepted_by text NULL,
    accepted_at_utc timestamptz NULL,
    PRIMARY KEY (financial_event_id,rule_version),
    CHECK (effective_to IS NULL OR effective_to>=effective_from),
    CHECK (isfinite(effective_from)),
    CHECK (effective_to IS NULL OR isfinite(effective_to)),
    CHECK (isfinite(created_at_utc)),
    CHECK (
        (status='ACCEPTED'
            AND accepted_by IS NOT NULL AND btrim(accepted_by)<>''
            AND accepted_at_utc IS NOT NULL AND isfinite(accepted_at_utc))
        OR
        (status<>'ACCEPTED' AND accepted_by IS NULL AND accepted_at_utc IS NULL)
    )
);

CREATE INDEX ix_posting_rule_versions_event_effective
    ON accounting.posting_rule_versions(financial_event_id,status,effective_from,effective_to,rule_version DESC);

CREATE UNIQUE INDEX uq_posting_source_module_one_active_validator
    ON accounting.posting_source_module_registry(source_module,source_event_type)
    WHERE status='ACTIVE';

-- Versioned, organization-specific tax-policy snapshots only; no rate or policy is seeded.
CREATE TABLE accounting.posting_tax_policy_snapshots (
    organization_id uuid NOT NULL,
    version integer NOT NULL CHECK (version>0),
    status text NOT NULL CHECK (status IN ('DRAFT','APPROVED','BLOCKED','RETIRED')),
    tax_mode integer NOT NULL CHECK (tax_mode>=0),
    matrix_version text NOT NULL CHECK (btrim(matrix_version)<>''),
    source_reference text NOT NULL CHECK (btrim(source_reference)<>''),
    effective_from date NOT NULL,
    effective_to date NULL,
    specialist_approved boolean NOT NULL DEFAULT false,
    recorded_by text NOT NULL CHECK (btrim(recorded_by)<>''),
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (organization_id,version),
    CHECK (effective_to IS NULL OR effective_to>=effective_from),
    CHECK (status<>'APPROVED' OR (tax_mode>0 AND specialist_approved IS TRUE)),
    CHECK (isfinite(effective_from)),
    CHECK (effective_to IS NULL OR isfinite(effective_to)),
    CHECK (isfinite(recorded_at_utc))
);

CREATE INDEX ix_posting_tax_policy_current
    ON accounting.posting_tax_policy_snapshots(organization_id,status,effective_from,effective_to,version DESC);

-- Grow the canonical Journal, never create a second ledger.
ALTER TABLE accounting.journals
    ALTER COLUMN source_document_id DROP NOT NULL;

ALTER TABLE accounting.journals
    ADD COLUMN posting_origin text NOT NULL DEFAULT 'OPENING_BALANCE',
    ADD COLUMN financial_event_id varchar(6) NULL
        REFERENCES accounting.coa_financial_events(event_code) ON DELETE RESTRICT,
    ADD COLUMN source_module text NULL,
    ADD COLUMN source_document_reference text NULL,
    ADD COLUMN source_event_id text NULL,
    ADD COLUMN source_event_type text NULL,
    ADD COLUMN source_version text NULL,
    ADD COLUMN posting_purpose text NULL,
    ADD COLUMN source_snapshot_id text NULL,
    ADD COLUMN allocation_id text NULL,
    ADD COLUMN posting_rule_version integer NULL,
    ADD COLUMN posting_rule_sha256 char(64) NULL,
    ADD COLUMN posting_rule_snapshot jsonb NULL,
    ADD COLUMN source_event_snapshot jsonb NULL,
    ADD COLUMN source_event_sha256 char(64) NULL,
    ADD COLUMN tax_policy_snapshot jsonb NULL,
    ADD COLUMN coa_snapshot jsonb NULL,
    ADD COLUMN posting_identity jsonb NULL,
    ADD COLUMN posting_line_count integer NULL,
    ADD COLUMN receipt_id uuid NULL;

ALTER TABLE accounting.journals
    DROP CONSTRAINT journals_journal_kind_check;

ALTER TABLE accounting.journals
    ADD CONSTRAINT journals_journal_kind_check
        CHECK (journal_kind IN ('OPENING','CORRECTION','REVERSAL','GENERAL_POSTING'));

ALTER TABLE accounting.journals
    ADD CONSTRAINT ck_accounting_journal_posting_origin
    CHECK (
        (posting_origin='OPENING_BALANCE'
            AND source_document_id IS NOT NULL
            AND financial_event_id IS NULL
            AND source_module IS NULL
            AND source_document_reference IS NULL
            AND source_event_id IS NULL
            AND source_event_type IS NULL
            AND source_version IS NULL
            AND posting_purpose IS NULL
            AND posting_rule_version IS NULL
            AND posting_rule_sha256 IS NULL
            AND posting_rule_snapshot IS NULL
            AND source_event_snapshot IS NULL
            AND source_event_sha256 IS NULL
            AND tax_policy_snapshot IS NULL
            AND coa_snapshot IS NULL
            AND posting_identity IS NULL
            AND posting_line_count IS NULL
            AND receipt_id IS NULL)
        OR
        (posting_origin='GENERAL_POSTING'
            AND source_document_id IS NULL
            AND journal_kind='GENERAL_POSTING'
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
            AND receipt_id IS NOT NULL)
    );

ALTER TABLE accounting.journal_lines
    ALTER COLUMN source_document_line_id DROP NOT NULL;

ALTER TABLE accounting.journal_lines
    ADD COLUMN posting_rule_line_sequence integer NULL,
    ADD COLUMN posting_rule_line_snapshot jsonb NULL,
    ADD COLUMN amount_basis_snapshot jsonb NULL;

ALTER TABLE accounting.journal_lines
    ADD CONSTRAINT ck_accounting_journal_line_origin
    CHECK (
        (source_document_line_id IS NOT NULL
            AND posting_rule_line_sequence IS NULL
            AND posting_rule_line_snapshot IS NULL
            AND amount_basis_snapshot IS NULL)
        OR
        (source_document_line_id IS NULL
            AND posting_rule_line_sequence IS NOT NULL AND posting_rule_line_sequence>0
            AND jsonb_typeof(posting_rule_line_snapshot)='object'
            AND jsonb_typeof(amount_basis_snapshot)='object')
    );

CREATE UNIQUE INDEX uq_accounting_journal_line_rule_sequence
    ON accounting.journal_lines(journal_id,posting_rule_line_sequence)
    WHERE posting_rule_line_sequence IS NOT NULL;

CREATE TABLE accounting.posting_command_receipts (
    receipt_id uuid NOT NULL UNIQUE,
    idempotency_key char(64) PRIMARY KEY CHECK (idempotency_key ~ '^[0-9a-f]{64}$'),
    journal_id uuid NOT NULL UNIQUE REFERENCES accounting.journals(journal_id) ON DELETE RESTRICT,
    source_module text NOT NULL,
    source_document_reference text NOT NULL,
    source_event_id text NOT NULL,
    source_version text NOT NULL,
    posting_identity jsonb NOT NULL CHECK (jsonb_typeof(posting_identity)='object'),
    payload_sha256 char(64) NOT NULL CHECK (payload_sha256 ~ '^[0-9a-f]{64}$'),
    created_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    CHECK (btrim(source_module)<>''),
    CHECK (btrim(source_document_reference)<>''),
    CHECK (btrim(source_event_id)<>''),
    CHECK (btrim(source_version)<>''),
    CHECK (isfinite(created_at_utc))
);

CREATE INDEX ix_accounting_posting_receipts_source
    ON accounting.posting_command_receipts(source_module,source_document_reference,source_event_id,source_version);

CREATE TABLE accounting.posting_history (
    history_id uuid PRIMARY KEY,
    journal_id uuid NOT NULL REFERENCES accounting.journals(journal_id) ON DELETE RESTRICT,
    event_type text NOT NULL CHECK (event_type IN ('CREATED','FINALIZED','REVERSED')),
    from_status text NULL CHECK (from_status IS NULL OR from_status IN ('DRAFT','FINALIZED')),
    to_status text NOT NULL CHECK (to_status IN ('DRAFT','FINALIZED')),
    aggregate_version bigint NOT NULL CHECK (aggregate_version>0),
    actor_reference text NOT NULL CHECK (btrim(actor_reference)<>''),
    reason text NOT NULL CHECK (btrim(reason)<>''),
    audit_intent_id uuid NOT NULL,
    occurred_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    UNIQUE (journal_id,aggregate_version,event_type),
    CHECK (isfinite(occurred_at_utc))
);

CREATE INDEX ix_accounting_posting_history_journal
    ON accounting.posting_history(journal_id,aggregate_version,occurred_at_utc);

-- Add the generic event vocabulary without weakening the existing Opening Balance events.
ALTER TABLE accounting.audit_outbox_events
    DROP CONSTRAINT audit_outbox_events_event_type_check;

ALTER TABLE accounting.audit_outbox_events
    ADD CONSTRAINT audit_outbox_events_event_type_check
    CHECK (event_type IN (
        'OpeningBalanceDocumentCreated',
        'OpeningBalanceDocumentFinalized',
        'OpeningBalanceDocumentCorrected',
        'OpeningBalanceDocumentReversed',
        'GeneralPostingJournalCreated',
        'GeneralPostingJournalFinalized',
        'GeneralPostingJournalReversed'
    ));

-- Keep the existing Opening Balance guards byte-for-byte in behavior, and branch explicitly
-- for general-origin Journals.
CREATE OR REPLACE FUNCTION accounting.opening_balance_guard_journal_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
DECLARE
    v_document accounting.opening_balance_documents%ROWTYPE;
    v_period_status text;
BEGIN
    IF NEW.posting_origin='GENERAL_POSTING' THEN
        IF NEW.source_document_id IS NOT NULL OR NEW.status<>'DRAFT'
           OR NEW.journal_kind<>'GENERAL_POSTING'
           OR NEW.posting_identity->>'sourceModule' IS DISTINCT FROM NEW.source_module
           OR NEW.posting_identity->>'sourceDocumentId' IS DISTINCT FROM NEW.source_document_reference
           OR NEW.posting_identity->>'sourceEventId' IS DISTINCT FROM NEW.source_event_id
           OR NEW.posting_identity->>'sourceVersion' IS DISTINCT FROM NEW.source_version
           OR NEW.posting_identity->>'idempotencyKey' IS DISTINCT FROM NEW.idempotency_key
           OR NEW.source_event_snapshot->>'sourceModule' IS DISTINCT FROM NEW.source_module
           OR NEW.source_event_snapshot->>'sourceDocumentId' IS DISTINCT FROM NEW.source_document_reference
           OR NEW.source_event_snapshot->>'sourceEventId' IS DISTINCT FROM NEW.source_event_id
           OR NEW.source_event_snapshot->>'sourceEventType' IS DISTINCT FROM NEW.source_event_type
           OR NEW.source_event_snapshot->>'financialEventId' IS DISTINCT FROM NEW.financial_event_id
           OR NEW.source_event_snapshot->>'sourceVersion' IS DISTINCT FROM NEW.source_version
           OR NEW.source_event_snapshot->>'organizationId' IS DISTINCT FROM NEW.organization_id::text
           OR NEW.source_event_snapshot->>'fiscalPeriodId' IS DISTINCT FROM NEW.fiscal_period_id::text
           OR NEW.source_event_snapshot->>'effectiveDate' IS DISTINCT FROM NEW.journal_date::text
           OR NEW.source_event_snapshot->>'payloadSha256' IS DISTINCT FROM NEW.source_event_sha256
           OR NEW.created_audit_intent_id IS NULL
           OR NOT EXISTS (
                SELECT 1 FROM accounting.posting_source_module_registry m
                 WHERE m.source_module=NEW.source_module
                   AND m.source_event_type=NEW.source_event_type
                   AND m.status='ACTIVE'
           )
           OR NOT EXISTS (
                SELECT 1 FROM accounting.posting_rule_versions r
                 WHERE r.financial_event_id=NEW.financial_event_id
                   AND r.rule_version=NEW.posting_rule_version
                   AND r.source_event_type=NEW.source_event_type
                   AND r.status='ACCEPTED'
                   AND r.rule_sha256=NEW.posting_rule_sha256
                   AND r.rule_definition=NEW.posting_rule_snapshot
                   AND r.source_module=NEW.source_module
                   AND r.source_event_type=NEW.source_event_type
                   AND NEW.journal_date BETWEEN r.effective_from AND COALESCE(r.effective_to,'infinity'::date)
           )
           OR NOT EXISTS (
                SELECT 1 FROM accounting.audit_outbox_events e
                 WHERE e.event_id=NEW.created_audit_intent_id
                   AND e.aggregate_id=NEW.journal_id
                   AND e.event_type='GeneralPostingJournalCreated'
           ) THEN
            RAISE EXCEPTION 'General Posting Journal must bind an active module validator, exact Accepted Rule snapshot and its creation AuditIntent.'
                USING ERRCODE='23514';
        END IF;

        IF (NEW.tax_policy_snapshot IS NOT NULL
            AND (jsonb_typeof(NEW.tax_policy_snapshot)<>'object'
                 OR NEW.tax_policy_snapshot->>'specialistApproved'<>'true'))
           OR ((NEW.posting_rule_snapshot->>'createsTaxLine'='true')
               AND NEW.tax_policy_snapshot IS NULL) THEN
            RAISE EXCEPTION 'Tax-sensitive Posting requires an approved server-owned tax-policy snapshot.'
                USING ERRCODE='23514';
        END IF;

        SELECT status INTO v_period_status
          FROM accounting.fiscal_periods
         WHERE organization_id=NEW.organization_id
           AND period_id=NEW.fiscal_period_id
           AND NEW.journal_date BETWEEN starts_on AND ends_on
         FOR KEY SHARE;
        IF NOT FOUND OR v_period_status IS DISTINCT FROM 'Open' THEN
            RAISE EXCEPTION 'General Posting Journal requires its exact open Organization FiscalPeriod.'
                USING ERRCODE='23514';
        END IF;
        RETURN NEW;
    END IF;

    IF NEW.posting_origin<>'OPENING_BALANCE' THEN
        RAISE EXCEPTION 'Unknown Accounting Journal posting origin.'
            USING ERRCODE='23514';
    END IF;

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

CREATE OR REPLACE FUNCTION accounting.opening_balance_guard_journal_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
DECLARE
    v_period_status text;
    v_line_count integer;
    v_debits numeric;
    v_credits numeric;
    v_source_document_id uuid;
BEGIN
    IF NEW.posting_origin='GENERAL_POSTING' THEN
        IF OLD.status<>'DRAFT' OR NEW.status<>'FINALIZED'
           OR (to_jsonb(NEW)-ARRAY['status','finalized_by','finalized_at_utc','finalized_audit_intent_id','version'])
              IS DISTINCT FROM
              (to_jsonb(OLD)-ARRAY['status','finalized_by','finalized_at_utc','finalized_audit_intent_id','version'])
           OR NEW.version<>OLD.version+1
           OR NEW.finalized_by IS NULL OR btrim(NEW.finalized_by)=''
           OR NEW.finalized_at_utc IS NULL OR NOT isfinite(NEW.finalized_at_utc)
           OR NEW.finalized_audit_intent_id IS NULL
           OR NOT EXISTS (
                SELECT 1 FROM accounting.audit_outbox_events e
                 WHERE e.event_id=NEW.finalized_audit_intent_id
                   AND e.aggregate_id=NEW.journal_id
                   AND e.event_type='GeneralPostingJournalFinalized'
           )
           OR NOT EXISTS (
                SELECT 1 FROM accounting.posting_command_receipts r
                 WHERE r.receipt_id=NEW.receipt_id
                   AND r.journal_id=NEW.journal_id
                   AND r.idempotency_key=NEW.idempotency_key
                   AND r.payload_sha256=NEW.payload_sha256
                   AND r.posting_identity=NEW.posting_identity
           ) THEN
            RAISE EXCEPTION 'General Posting Journal only supports an immutable one-way finalization with matching receipt and audit intents.'
                USING ERRCODE='55000';
        END IF;

        SELECT status INTO v_period_status
          FROM accounting.fiscal_periods
         WHERE organization_id=NEW.organization_id
           AND period_id=NEW.fiscal_period_id
           AND NEW.journal_date BETWEEN starts_on AND ends_on
         FOR UPDATE;
        IF NOT FOUND OR v_period_status IS DISTINCT FROM 'Open' THEN
            RAISE EXCEPTION 'General Posting Journal cannot finalize outside its open FiscalPeriod.'
                USING ERRCODE='23514';
        END IF;

        SELECT count(*),coalesce(sum(debit_irr::numeric),0),coalesce(sum(credit_irr::numeric),0)
          INTO v_line_count,v_debits,v_credits
          FROM accounting.journal_lines
         WHERE journal_id=NEW.journal_id;
        IF v_line_count<>NEW.posting_line_count OR v_line_count<2
           OR v_debits<=0 OR v_debits<>v_credits
           OR v_debits>9223372036854775807::numeric THEN
            RAISE EXCEPTION 'General Posting Journal requires its complete, balanced integer-IRR Rule line set.'
                USING ERRCODE='23514';
        END IF;
        RETURN NEW;
    END IF;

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

CREATE OR REPLACE FUNCTION accounting.opening_balance_guard_journal_line_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
DECLARE
    v_journal accounting.journals%ROWTYPE;
    v_document_line accounting.opening_balance_document_lines%ROWTYPE;
BEGIN
    SELECT * INTO v_journal
      FROM accounting.journals
     WHERE journal_id=NEW.journal_id
     FOR KEY SHARE;
    IF NOT FOUND OR v_journal.status IS DISTINCT FROM 'DRAFT' THEN
        RAISE EXCEPTION 'Journal lines can only be inserted while the Journal is Draft.'
            USING ERRCODE='55000';
    END IF;

    IF v_journal.posting_origin='GENERAL_POSTING' THEN
        IF NEW.source_document_line_id IS NOT NULL
           OR NEW.posting_rule_line_sequence IS NULL
           OR NEW.posting_rule_line_snapshot IS NULL
           OR NEW.amount_basis_snapshot IS NULL
           OR NOT EXISTS (
                SELECT 1
                  FROM jsonb_array_elements(v_journal.posting_rule_snapshot->'lines') rule_line
                 WHERE (rule_line->>'sequence')::integer=NEW.posting_rule_line_sequence
                   AND rule_line->>'accountCode'=NEW.account_code
                   AND rule_line->>'side'=CASE WHEN NEW.debit_irr>0 THEN 'debit' ELSE 'credit' END
                   AND rule_line=NEW.posting_rule_line_snapshot
           )
           OR btrim(COALESCE(NEW.amount_basis_snapshot->>'basis',''))=''
           OR COALESCE(NEW.amount_basis_snapshot->>'sourceValue','') !~ '^[1-9][0-9]*
        RETURN NEW;
    END IF;

    SELECT * INTO v_document_line
      FROM accounting.opening_balance_document_lines
     WHERE document_line_id=NEW.source_document_line_id
       AND document_id=v_journal.source_document_id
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

CREATE OR REPLACE FUNCTION accounting.opening_balance_check_deferred_journal_balance()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
DECLARE
    v_journal_id uuid;
    v_journal accounting.journals%ROWTYPE;
    v_count integer;
    v_debits numeric;
    v_credits numeric;
    v_document_line_count integer;
BEGIN
    v_journal_id := CASE WHEN TG_OP='DELETE' THEN OLD.journal_id ELSE NEW.journal_id END;
    SELECT * INTO v_journal FROM accounting.journals WHERE journal_id=v_journal_id;
    IF NOT FOUND OR v_journal.status<>'FINALIZED' THEN
        RETURN NULL;
    END IF;

    SELECT count(*),coalesce(sum(debit_irr::numeric),0),coalesce(sum(credit_irr::numeric),0)
      INTO v_count,v_debits,v_credits
      FROM accounting.journal_lines WHERE journal_id=v_journal_id;

    IF v_journal.posting_origin='GENERAL_POSTING' THEN
        IF v_count<>v_journal.posting_line_count OR v_count<2 OR v_debits<=0 OR v_debits<>v_credits THEN
            RAISE EXCEPTION 'Deferred General Posting Journal balance or Rule line completeness failed at COMMIT.'
                USING ERRCODE='23514';
        END IF;
        RETURN NULL;
    END IF;

    SELECT count(*) INTO v_document_line_count
      FROM accounting.opening_balance_document_lines
     WHERE document_id=v_journal.source_document_id;
    IF v_count<2 OR v_count<>v_document_line_count OR v_debits<=0 OR v_debits<>v_credits THEN
        RAISE EXCEPTION 'Deferred Accounting Journal balance or source-line completeness failed at COMMIT.'
            USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;

-- Immutable event payloads, receipt evidence and append-only Journal history.
CREATE FUNCTION accounting.posting_reject_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path=pg_catalog
AS $$
BEGIN
    RAISE EXCEPTION 'Generic Posting evidence is append-only; corrections require a new version or reversal Journal.'
        USING ERRCODE='55000';
END;
$$;

DO $immutable$
DECLARE
    v_table text;
BEGIN
    FOREACH v_table IN ARRAY ARRAY[
        'posting_source_module_registry',
        'posting_rule_versions',
        'posting_tax_policy_snapshots',
        'posting_command_receipts',
        'posting_history'
    ] LOOP
        EXECUTE format('CREATE TRIGGER %I BEFORE UPDATE OR DELETE ON accounting.%I FOR EACH ROW EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_immutable',v_table);
        EXECUTE format('CREATE TRIGGER %I BEFORE TRUNCATE ON accounting.%I FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_no_truncate',v_table);
    END LOOP;
END;
$immutable$;

CREATE TRIGGER tr_posting_receipts_no_truncate
BEFORE TRUNCATE ON accounting.posting_command_receipts
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

CREATE TRIGGER tr_posting_history_no_truncate
BEFORE TRUNCATE ON accounting.posting_history
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

-- Every existing Opening Balance Journal remains explicitly on the original path.
DO $verify$
DECLARE
    v_opening integer;
    v_general integer;
    v_rules integer;
    v_tax integer;
    v_sources integer;
BEGIN
    SELECT count(*) INTO v_opening
      FROM accounting.journals
     WHERE posting_origin='OPENING_BALANCE'
       AND source_document_id IS NOT NULL
       AND source_module IS NULL;

    SELECT count(*) INTO v_general
      FROM accounting.journals
     WHERE posting_origin='GENERAL_POSTING';

    SELECT count(*) INTO v_rules FROM accounting.posting_rule_versions;
    SELECT count(*) INTO v_tax FROM accounting.posting_tax_policy_snapshots;
    SELECT count(*) INTO v_sources FROM accounting.posting_source_module_registry;

    IF v_opening<>(SELECT count(*) FROM accounting.opening_balance_documents d
                    JOIN accounting.journals j ON j.source_document_id=d.document_id)
       OR v_general<>0
       OR v_rules<>0
       OR v_tax<>0
       OR v_sources<>0
       OR EXISTS (
           SELECT 1 FROM accounting.journals j
            WHERE j.posting_origin<>'OPENING_BALANCE'
               OR j.source_document_id IS NULL
       ) THEN
        RAISE EXCEPTION 'Migration 0053 must preserve every existing Opening Balance Journal and must not seed generic posting authority.'
            USING ERRCODE='23514';
    END IF;
END;
$verify$;

REVOKE ALL ON TABLE
    accounting.posting_source_module_registry,
    accounting.posting_rule_versions,
    accounting.posting_tax_policy_snapshots,
    accounting.posting_command_receipts,
    accounting.posting_history
FROM PUBLIC;
REVOKE ALL ON FUNCTION
    accounting.posting_reject_mutation(),
    accounting.opening_balance_guard_journal_insert(),
    accounting.opening_balance_guard_journal_update(),
    accounting.opening_balance_guard_journal_line_insert(),
    accounting.opening_balance_check_deferred_journal_balance()
FROM PUBLIC;

COMMENT ON TABLE accounting.journals IS
    'Canonical Accounting-owned General Ledger Journal. Migration 0050 Opening Balance origins and Migration 0053 generic source-module origins share this table; no parallel ledger.';
COMMENT ON TABLE accounting.journal_lines IS
    'Canonical immutable JournalLine store shared by Opening Balance and generic Rule-driven Posting; amounts are positive integer IRR and each Journal must balance.';
COMMENT ON TABLE accounting.posting_rule_versions IS
    'Immutable source/decision-backed versioned Posting Rules. No Accepted rule is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_source_module_registry IS
    'Source-owned event validator registry. No module adapter is activated by Migration 0053.';
COMMENT ON TABLE accounting.posting_tax_policy_snapshots IS
    'Organization-scoped approved tax-policy snapshots. No rate or approved Tax Policy is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_command_receipts IS
    'Immutable idempotency and payload digest receipts committed atomically with the canonical General Ledger Journal.';
COMMENT ON TABLE accounting.posting_history IS
    'Append-only generic Posting Journal history; corrections and reversals are new Journal records.';

COMMIT;

           OR (NEW.amount_basis_snapshot->>'sourceValue')::numeric <>
              (NEW.amount_basis_snapshot->>'amountIrr')::numeric
           OR (NEW.amount_basis_snapshot->>'amountIrr')::bigint <>
              CASE WHEN NEW.debit_irr>0 THEN NEW.debit_irr ELSE NEW.credit_irr END THEN
            RAISE EXCEPTION 'General JournalLine must match an exact Rule line and its integer-IRR amount-basis snapshot.'
                USING ERRCODE='23514';
        END IF;
        RETURN NEW;
    END IF;

    SELECT * INTO v_document_line
      FROM accounting.opening_balance_document_lines
     WHERE document_line_id=NEW.source_document_line_id
       AND document_id=v_journal.source_document_id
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

CREATE OR REPLACE FUNCTION accounting.opening_balance_check_deferred_journal_balance()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
DECLARE
    v_journal_id uuid;
    v_journal accounting.journals%ROWTYPE;
    v_count integer;
    v_debits numeric;
    v_credits numeric;
    v_document_line_count integer;
BEGIN
    v_journal_id := CASE WHEN TG_OP='DELETE' THEN OLD.journal_id ELSE NEW.journal_id END;
    SELECT * INTO v_journal FROM accounting.journals WHERE journal_id=v_journal_id;
    IF NOT FOUND OR v_journal.status<>'FINALIZED' THEN
        RETURN NULL;
    END IF;

    SELECT count(*),coalesce(sum(debit_irr::numeric),0),coalesce(sum(credit_irr::numeric),0)
      INTO v_count,v_debits,v_credits
      FROM accounting.journal_lines WHERE journal_id=v_journal_id;

    IF v_journal.posting_origin='GENERAL_POSTING' THEN
        IF v_count<>v_journal.posting_line_count OR v_count<2 OR v_debits<=0 OR v_debits<>v_credits THEN
            RAISE EXCEPTION 'Deferred General Posting Journal balance or Rule line completeness failed at COMMIT.'
                USING ERRCODE='23514';
        END IF;
        RETURN NULL;
    END IF;

    SELECT count(*) INTO v_document_line_count
      FROM accounting.opening_balance_document_lines
     WHERE document_id=v_journal.source_document_id;
    IF v_count<2 OR v_count<>v_document_line_count OR v_debits<=0 OR v_debits<>v_credits THEN
        RAISE EXCEPTION 'Deferred Accounting Journal balance or source-line completeness failed at COMMIT.'
            USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;

-- Immutable event payloads, receipt evidence and append-only Journal history.
CREATE FUNCTION accounting.posting_reject_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path=pg_catalog
AS $$
BEGIN
    RAISE EXCEPTION 'Generic Posting evidence is append-only; corrections require a new version or reversal Journal.'
        USING ERRCODE='55000';
END;
$$;

DO $immutable$
DECLARE
    v_table text;
BEGIN
    FOREACH v_table IN ARRAY ARRAY[
        'posting_source_module_registry',
        'posting_rule_versions',
        'posting_tax_policy_snapshots',
        'posting_command_receipts',
        'posting_history'
    ] LOOP
        EXECUTE format('CREATE TRIGGER %I BEFORE UPDATE OR DELETE ON accounting.%I FOR EACH ROW EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_immutable',v_table);
        EXECUTE format('CREATE TRIGGER %I BEFORE TRUNCATE ON accounting.%I FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_no_truncate',v_table);
    END LOOP;
END;
$immutable$;

CREATE TRIGGER tr_posting_receipts_no_truncate
BEFORE TRUNCATE ON accounting.posting_command_receipts
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

CREATE TRIGGER tr_posting_history_no_truncate
BEFORE TRUNCATE ON accounting.posting_history
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

-- Every existing Opening Balance Journal remains explicitly on the original path.
DO $verify$
DECLARE
    v_opening integer;
    v_general integer;
    v_rules integer;
    v_tax integer;
    v_sources integer;
BEGIN
    SELECT count(*) INTO v_opening
      FROM accounting.journals
     WHERE posting_origin='OPENING_BALANCE'
       AND source_document_id IS NOT NULL
       AND source_module IS NULL;

    SELECT count(*) INTO v_general
      FROM accounting.journals
     WHERE posting_origin='GENERAL_POSTING';

    SELECT count(*) INTO v_rules FROM accounting.posting_rule_versions;
    SELECT count(*) INTO v_tax FROM accounting.posting_tax_policy_snapshots;
    SELECT count(*) INTO v_sources FROM accounting.posting_source_module_registry;

    IF v_opening<>(SELECT count(*) FROM accounting.opening_balance_documents d
                    JOIN accounting.journals j ON j.source_document_id=d.document_id)
       OR v_general<>0
       OR v_rules<>0
       OR v_tax<>0
       OR v_sources<>0
       OR EXISTS (
           SELECT 1 FROM accounting.journals j
            WHERE j.posting_origin<>'OPENING_BALANCE'
               OR j.source_document_id IS NULL
       ) THEN
        RAISE EXCEPTION 'Migration 0053 must preserve every existing Opening Balance Journal and must not seed generic posting authority.'
            USING ERRCODE='23514';
    END IF;
END;
$verify$;

REVOKE ALL ON TABLE
    accounting.posting_source_module_registry,
    accounting.posting_rule_versions,
    accounting.posting_tax_policy_snapshots,
    accounting.posting_command_receipts,
    accounting.posting_history
FROM PUBLIC;
REVOKE ALL ON FUNCTION
    accounting.posting_reject_mutation(),
    accounting.opening_balance_guard_journal_insert(),
    accounting.opening_balance_guard_journal_update(),
    accounting.opening_balance_guard_journal_line_insert(),
    accounting.opening_balance_check_deferred_journal_balance()
FROM PUBLIC;

COMMENT ON TABLE accounting.journals IS
    'Canonical Accounting-owned General Ledger Journal. Migration 0050 Opening Balance origins and Migration 0053 generic source-module origins share this table; no parallel ledger.';
COMMENT ON TABLE accounting.journal_lines IS
    'Canonical immutable JournalLine store shared by Opening Balance and generic Rule-driven Posting; amounts are positive integer IRR and each Journal must balance.';
COMMENT ON TABLE accounting.posting_rule_versions IS
    'Immutable source/decision-backed versioned Posting Rules. No Accepted rule is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_source_module_registry IS
    'Source-owned event validator registry. No module adapter is activated by Migration 0053.';
COMMENT ON TABLE accounting.posting_tax_policy_snapshots IS
    'Organization-scoped approved tax-policy snapshots. No rate or approved Tax Policy is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_command_receipts IS
    'Immutable idempotency and payload digest receipts committed atomically with the canonical General Ledger Journal.';
COMMENT ON TABLE accounting.posting_history IS
    'Append-only generic Posting Journal history; corrections and reversals are new Journal records.';

COMMIT;

           OR (NEW.amount_basis_snapshot->>'sourceValue')::numeric <>
              (NEW.amount_basis_snapshot->>'amountIrr')::numeric
           OR (NEW.amount_basis_snapshot->>'amountIrr')::bigint <>
              CASE WHEN NEW.debit_irr>0 THEN NEW.debit_irr ELSE NEW.credit_irr END THEN
            RAISE EXCEPTION 'General JournalLine must match an exact Rule line and its integer-IRR amount-basis snapshot.'
                USING ERRCODE='23514';
        END IF;
        RETURN NEW;
    END IF;

    SELECT * INTO v_document_line
      FROM accounting.opening_balance_document_lines
     WHERE document_line_id=NEW.source_document_line_id
       AND document_id=v_journal.source_document_id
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

CREATE OR REPLACE FUNCTION accounting.opening_balance_check_deferred_journal_balance()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
DECLARE
    v_journal_id uuid;
    v_journal accounting.journals%ROWTYPE;
    v_count integer;
    v_debits numeric;
    v_credits numeric;
    v_document_line_count integer;
BEGIN
    v_journal_id := CASE WHEN TG_OP='DELETE' THEN OLD.journal_id ELSE NEW.journal_id END;
    SELECT * INTO v_journal FROM accounting.journals WHERE journal_id=v_journal_id;
    IF NOT FOUND OR v_journal.status<>'FINALIZED' THEN
        RETURN NULL;
    END IF;

    SELECT count(*),coalesce(sum(debit_irr::numeric),0),coalesce(sum(credit_irr::numeric),0)
      INTO v_count,v_debits,v_credits
      FROM accounting.journal_lines WHERE journal_id=v_journal_id;

    IF v_journal.posting_origin='GENERAL_POSTING' THEN
        IF v_count<>v_journal.posting_line_count OR v_count<2 OR v_debits<=0 OR v_debits<>v_credits THEN
            RAISE EXCEPTION 'Deferred General Posting Journal balance or Rule line completeness failed at COMMIT.'
                USING ERRCODE='23514';
        END IF;
        RETURN NULL;
    END IF;

    SELECT count(*) INTO v_document_line_count
      FROM accounting.opening_balance_document_lines
     WHERE document_id=v_journal.source_document_id;
    IF v_count<2 OR v_count<>v_document_line_count OR v_debits<=0 OR v_debits<>v_credits THEN
        RAISE EXCEPTION 'Deferred Accounting Journal balance or source-line completeness failed at COMMIT.'
            USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;

-- Immutable event payloads, receipt evidence and append-only Journal history.
CREATE FUNCTION accounting.posting_reject_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path=pg_catalog
AS $$
BEGIN
    RAISE EXCEPTION 'Generic Posting evidence is append-only; corrections require a new version or reversal Journal.'
        USING ERRCODE='55000';
END;
$$;

DO $immutable$
DECLARE
    v_table text;
BEGIN
    FOREACH v_table IN ARRAY ARRAY[
        'posting_source_module_registry',
        'posting_rule_versions',
        'posting_tax_policy_snapshots',
        'posting_command_receipts',
        'posting_history'
    ] LOOP
        EXECUTE format('CREATE TRIGGER %I BEFORE UPDATE OR DELETE ON accounting.%I FOR EACH ROW EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_immutable',v_table);
        EXECUTE format('CREATE TRIGGER %I BEFORE TRUNCATE ON accounting.%I FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_no_truncate',v_table);
    END LOOP;
END;
$immutable$;

CREATE TRIGGER tr_posting_receipts_no_truncate
BEFORE TRUNCATE ON accounting.posting_command_receipts
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

CREATE TRIGGER tr_posting_history_no_truncate
BEFORE TRUNCATE ON accounting.posting_history
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

-- Every existing Opening Balance Journal remains explicitly on the original path.
DO $verify$
DECLARE
    v_opening integer;
    v_general integer;
    v_rules integer;
    v_tax integer;
    v_sources integer;
BEGIN
    SELECT count(*) INTO v_opening
      FROM accounting.journals
     WHERE posting_origin='OPENING_BALANCE'
       AND source_document_id IS NOT NULL
       AND source_module IS NULL;

    SELECT count(*) INTO v_general
      FROM accounting.journals
     WHERE posting_origin='GENERAL_POSTING';

    SELECT count(*) INTO v_rules FROM accounting.posting_rule_versions;
    SELECT count(*) INTO v_tax FROM accounting.posting_tax_policy_snapshots;
    SELECT count(*) INTO v_sources FROM accounting.posting_source_module_registry;

    IF v_opening<>(SELECT count(*) FROM accounting.opening_balance_documents d
                    JOIN accounting.journals j ON j.source_document_id=d.document_id)
       OR v_general<>0
       OR v_rules<>0
       OR v_tax<>0
       OR v_sources<>0
       OR EXISTS (
           SELECT 1 FROM accounting.journals j
            WHERE j.posting_origin<>'OPENING_BALANCE'
               OR j.source_document_id IS NULL
       ) THEN
        RAISE EXCEPTION 'Migration 0053 must preserve every existing Opening Balance Journal and must not seed generic posting authority.'
            USING ERRCODE='23514';
    END IF;
END;
$verify$;

REVOKE ALL ON TABLE
    accounting.posting_source_module_registry,
    accounting.posting_rule_versions,
    accounting.posting_tax_policy_snapshots,
    accounting.posting_command_receipts,
    accounting.posting_history
FROM PUBLIC;
REVOKE ALL ON FUNCTION
    accounting.posting_reject_mutation(),
    accounting.opening_balance_guard_journal_insert(),
    accounting.opening_balance_guard_journal_update(),
    accounting.opening_balance_guard_journal_line_insert(),
    accounting.opening_balance_check_deferred_journal_balance()
FROM PUBLIC;

COMMENT ON TABLE accounting.journals IS
    'Canonical Accounting-owned General Ledger Journal. Migration 0050 Opening Balance origins and Migration 0053 generic source-module origins share this table; no parallel ledger.';
COMMENT ON TABLE accounting.journal_lines IS
    'Canonical immutable JournalLine store shared by Opening Balance and generic Rule-driven Posting; amounts are positive integer IRR and each Journal must balance.';
COMMENT ON TABLE accounting.posting_rule_versions IS
    'Immutable source/decision-backed versioned Posting Rules. No Accepted rule is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_source_module_registry IS
    'Source-owned event validator registry. No module adapter is activated by Migration 0053.';
COMMENT ON TABLE accounting.posting_tax_policy_snapshots IS
    'Organization-scoped approved tax-policy snapshots. No rate or approved Tax Policy is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_command_receipts IS
    'Immutable idempotency and payload digest receipts committed atomically with the canonical General Ledger Journal.';
COMMENT ON TABLE accounting.posting_history IS
    'Append-only generic Posting Journal history; corrections and reversals are new Journal records.';

COMMIT;

           OR (NEW.amount_basis_snapshot->>'sourceValue')::numeric <>
              (NEW.amount_basis_snapshot->>'amountIrr')::numeric
           OR (NEW.amount_basis_snapshot->>'amountIrr')::bigint <>
              CASE WHEN NEW.debit_irr>0 THEN NEW.debit_irr ELSE NEW.credit_irr END THEN
            RAISE EXCEPTION 'General JournalLine must match an exact Rule line and its integer-IRR amount-basis snapshot.'
                USING ERRCODE='23514';
        END IF;
        RETURN NEW;
    END IF;

    SELECT * INTO v_document_line
      FROM accounting.opening_balance_document_lines
     WHERE document_line_id=NEW.source_document_line_id
       AND document_id=v_journal.source_document_id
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

CREATE OR REPLACE FUNCTION accounting.opening_balance_check_deferred_journal_balance()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
DECLARE
    v_journal_id uuid;
    v_journal accounting.journals%ROWTYPE;
    v_count integer;
    v_debits numeric;
    v_credits numeric;
    v_document_line_count integer;
BEGIN
    v_journal_id := CASE WHEN TG_OP='DELETE' THEN OLD.journal_id ELSE NEW.journal_id END;
    SELECT * INTO v_journal FROM accounting.journals WHERE journal_id=v_journal_id;
    IF NOT FOUND OR v_journal.status<>'FINALIZED' THEN
        RETURN NULL;
    END IF;

    SELECT count(*),coalesce(sum(debit_irr::numeric),0),coalesce(sum(credit_irr::numeric),0)
      INTO v_count,v_debits,v_credits
      FROM accounting.journal_lines WHERE journal_id=v_journal_id;

    IF v_journal.posting_origin='GENERAL_POSTING' THEN
        IF v_count<>v_journal.posting_line_count OR v_count<2 OR v_debits<=0 OR v_debits<>v_credits THEN
            RAISE EXCEPTION 'Deferred General Posting Journal balance or Rule line completeness failed at COMMIT.'
                USING ERRCODE='23514';
        END IF;
        RETURN NULL;
    END IF;

    SELECT count(*) INTO v_document_line_count
      FROM accounting.opening_balance_document_lines
     WHERE document_id=v_journal.source_document_id;
    IF v_count<2 OR v_count<>v_document_line_count OR v_debits<=0 OR v_debits<>v_credits THEN
        RAISE EXCEPTION 'Deferred Accounting Journal balance or source-line completeness failed at COMMIT.'
            USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;

-- Immutable event payloads, receipt evidence and append-only Journal history.
CREATE FUNCTION accounting.posting_reject_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path=pg_catalog
AS $$
BEGIN
    RAISE EXCEPTION 'Generic Posting evidence is append-only; corrections require a new version or reversal Journal.'
        USING ERRCODE='55000';
END;
$$;

DO $immutable$
DECLARE
    v_table text;
BEGIN
    FOREACH v_table IN ARRAY ARRAY[
        'posting_source_module_registry',
        'posting_rule_versions',
        'posting_tax_policy_snapshots',
        'posting_command_receipts',
        'posting_history'
    ] LOOP
        EXECUTE format('CREATE TRIGGER %I BEFORE UPDATE OR DELETE ON accounting.%I FOR EACH ROW EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_immutable',v_table);
        EXECUTE format('CREATE TRIGGER %I BEFORE TRUNCATE ON accounting.%I FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_no_truncate',v_table);
    END LOOP;
END;
$immutable$;

CREATE TRIGGER tr_posting_receipts_no_truncate
BEFORE TRUNCATE ON accounting.posting_command_receipts
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

CREATE TRIGGER tr_posting_history_no_truncate
BEFORE TRUNCATE ON accounting.posting_history
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

-- Every existing Opening Balance Journal remains explicitly on the original path.
DO $verify$
DECLARE
    v_opening integer;
    v_general integer;
    v_rules integer;
    v_tax integer;
    v_sources integer;
BEGIN
    SELECT count(*) INTO v_opening
      FROM accounting.journals
     WHERE posting_origin='OPENING_BALANCE'
       AND source_document_id IS NOT NULL
       AND source_module IS NULL;

    SELECT count(*) INTO v_general
      FROM accounting.journals
     WHERE posting_origin='GENERAL_POSTING';

    SELECT count(*) INTO v_rules FROM accounting.posting_rule_versions;
    SELECT count(*) INTO v_tax FROM accounting.posting_tax_policy_snapshots;
    SELECT count(*) INTO v_sources FROM accounting.posting_source_module_registry;

    IF v_opening<>(SELECT count(*) FROM accounting.opening_balance_documents d
                    JOIN accounting.journals j ON j.source_document_id=d.document_id)
       OR v_general<>0
       OR v_rules<>0
       OR v_tax<>0
       OR v_sources<>0
       OR EXISTS (
           SELECT 1 FROM accounting.journals j
            WHERE j.posting_origin<>'OPENING_BALANCE'
               OR j.source_document_id IS NULL
       ) THEN
        RAISE EXCEPTION 'Migration 0053 must preserve every existing Opening Balance Journal and must not seed generic posting authority.'
            USING ERRCODE='23514';
    END IF;
END;
$verify$;

REVOKE ALL ON TABLE
    accounting.posting_source_module_registry,
    accounting.posting_rule_versions,
    accounting.posting_tax_policy_snapshots,
    accounting.posting_command_receipts,
    accounting.posting_history
FROM PUBLIC;
REVOKE ALL ON FUNCTION
    accounting.posting_reject_mutation(),
    accounting.opening_balance_guard_journal_insert(),
    accounting.opening_balance_guard_journal_update(),
    accounting.opening_balance_guard_journal_line_insert(),
    accounting.opening_balance_check_deferred_journal_balance()
FROM PUBLIC;

COMMENT ON TABLE accounting.journals IS
    'Canonical Accounting-owned General Ledger Journal. Migration 0050 Opening Balance origins and Migration 0053 generic source-module origins share this table; no parallel ledger.';
COMMENT ON TABLE accounting.journal_lines IS
    'Canonical immutable JournalLine store shared by Opening Balance and generic Rule-driven Posting; amounts are positive integer IRR and each Journal must balance.';
COMMENT ON TABLE accounting.posting_rule_versions IS
    'Immutable source/decision-backed versioned Posting Rules. No Accepted rule is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_source_module_registry IS
    'Source-owned event validator registry. No module adapter is activated by Migration 0053.';
COMMENT ON TABLE accounting.posting_tax_policy_snapshots IS
    'Organization-scoped approved tax-policy snapshots. No rate or approved Tax Policy is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_command_receipts IS
    'Immutable idempotency and payload digest receipts committed atomically with the canonical General Ledger Journal.';
COMMENT ON TABLE accounting.posting_history IS
    'Append-only generic Posting Journal history; corrections and reversals are new Journal records.';

COMMIT;

           OR (NEW.amount_basis_snapshot->>'sourceValue')::numeric <>
              (NEW.amount_basis_snapshot->>'amountIrr')::numeric
           OR (NEW.amount_basis_snapshot->>'amountIrr')::bigint <>
              CASE WHEN NEW.debit_irr>0 THEN NEW.debit_irr ELSE NEW.credit_irr END THEN
            RAISE EXCEPTION 'General JournalLine must match an exact Rule line and its integer-IRR amount-basis snapshot.'
                USING ERRCODE='23514';
        END IF;
        RETURN NEW;
    END IF;

    SELECT * INTO v_document_line
      FROM accounting.opening_balance_document_lines
     WHERE document_line_id=NEW.source_document_line_id
       AND document_id=v_journal.source_document_id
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

CREATE OR REPLACE FUNCTION accounting.opening_balance_check_deferred_journal_balance()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
DECLARE
    v_journal_id uuid;
    v_journal accounting.journals%ROWTYPE;
    v_count integer;
    v_debits numeric;
    v_credits numeric;
    v_document_line_count integer;
BEGIN
    v_journal_id := CASE WHEN TG_OP='DELETE' THEN OLD.journal_id ELSE NEW.journal_id END;
    SELECT * INTO v_journal FROM accounting.journals WHERE journal_id=v_journal_id;
    IF NOT FOUND OR v_journal.status<>'FINALIZED' THEN
        RETURN NULL;
    END IF;

    SELECT count(*),coalesce(sum(debit_irr::numeric),0),coalesce(sum(credit_irr::numeric),0)
      INTO v_count,v_debits,v_credits
      FROM accounting.journal_lines WHERE journal_id=v_journal_id;

    IF v_journal.posting_origin='GENERAL_POSTING' THEN
        IF v_count<>v_journal.posting_line_count OR v_count<2 OR v_debits<=0 OR v_debits<>v_credits THEN
            RAISE EXCEPTION 'Deferred General Posting Journal balance or Rule line completeness failed at COMMIT.'
                USING ERRCODE='23514';
        END IF;
        RETURN NULL;
    END IF;

    SELECT count(*) INTO v_document_line_count
      FROM accounting.opening_balance_document_lines
     WHERE document_id=v_journal.source_document_id;
    IF v_count<2 OR v_count<>v_document_line_count OR v_debits<=0 OR v_debits<>v_credits THEN
        RAISE EXCEPTION 'Deferred Accounting Journal balance or source-line completeness failed at COMMIT.'
            USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;

-- Immutable event payloads, receipt evidence and append-only Journal history.
CREATE FUNCTION accounting.posting_reject_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path=pg_catalog
AS $$
BEGIN
    RAISE EXCEPTION 'Generic Posting evidence is append-only; corrections require a new version or reversal Journal.'
        USING ERRCODE='55000';
END;
$$;

DO $immutable$
DECLARE
    v_table text;
BEGIN
    FOREACH v_table IN ARRAY ARRAY[
        'posting_source_module_registry',
        'posting_rule_versions',
        'posting_tax_policy_snapshots',
        'posting_command_receipts',
        'posting_history'
    ] LOOP
        EXECUTE format('CREATE TRIGGER %I BEFORE UPDATE OR DELETE ON accounting.%I FOR EACH ROW EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_immutable',v_table);
        EXECUTE format('CREATE TRIGGER %I BEFORE TRUNCATE ON accounting.%I FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_no_truncate',v_table);
    END LOOP;
END;
$immutable$;

CREATE TRIGGER tr_posting_receipts_no_truncate
BEFORE TRUNCATE ON accounting.posting_command_receipts
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

CREATE TRIGGER tr_posting_history_no_truncate
BEFORE TRUNCATE ON accounting.posting_history
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

-- Every existing Opening Balance Journal remains explicitly on the original path.
DO $verify$
DECLARE
    v_opening integer;
    v_general integer;
    v_rules integer;
    v_tax integer;
    v_sources integer;
BEGIN
    SELECT count(*) INTO v_opening
      FROM accounting.journals
     WHERE posting_origin='OPENING_BALANCE'
       AND source_document_id IS NOT NULL
       AND source_module IS NULL;

    SELECT count(*) INTO v_general
      FROM accounting.journals
     WHERE posting_origin='GENERAL_POSTING';

    SELECT count(*) INTO v_rules FROM accounting.posting_rule_versions;
    SELECT count(*) INTO v_tax FROM accounting.posting_tax_policy_snapshots;
    SELECT count(*) INTO v_sources FROM accounting.posting_source_module_registry;

    IF v_opening<>(SELECT count(*) FROM accounting.opening_balance_documents d
                    JOIN accounting.journals j ON j.source_document_id=d.document_id)
       OR v_general<>0
       OR v_rules<>0
       OR v_tax<>0
       OR v_sources<>0
       OR EXISTS (
           SELECT 1 FROM accounting.journals j
            WHERE j.posting_origin<>'OPENING_BALANCE'
               OR j.source_document_id IS NULL
       ) THEN
        RAISE EXCEPTION 'Migration 0053 must preserve every existing Opening Balance Journal and must not seed generic posting authority.'
            USING ERRCODE='23514';
    END IF;
END;
$verify$;

REVOKE ALL ON TABLE
    accounting.posting_source_module_registry,
    accounting.posting_rule_versions,
    accounting.posting_tax_policy_snapshots,
    accounting.posting_command_receipts,
    accounting.posting_history
FROM PUBLIC;
REVOKE ALL ON FUNCTION
    accounting.posting_reject_mutation(),
    accounting.opening_balance_guard_journal_insert(),
    accounting.opening_balance_guard_journal_update(),
    accounting.opening_balance_guard_journal_line_insert(),
    accounting.opening_balance_check_deferred_journal_balance()
FROM PUBLIC;

COMMENT ON TABLE accounting.journals IS
    'Canonical Accounting-owned General Ledger Journal. Migration 0050 Opening Balance origins and Migration 0053 generic source-module origins share this table; no parallel ledger.';
COMMENT ON TABLE accounting.journal_lines IS
    'Canonical immutable JournalLine store shared by Opening Balance and generic Rule-driven Posting; amounts are positive integer IRR and each Journal must balance.';
COMMENT ON TABLE accounting.posting_rule_versions IS
    'Immutable source/decision-backed versioned Posting Rules. No Accepted rule is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_source_module_registry IS
    'Source-owned event validator registry. No module adapter is activated by Migration 0053.';
COMMENT ON TABLE accounting.posting_tax_policy_snapshots IS
    'Organization-scoped approved tax-policy snapshots. No rate or approved Tax Policy is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_command_receipts IS
    'Immutable idempotency and payload digest receipts committed atomically with the canonical General Ledger Journal.';
COMMENT ON TABLE accounting.posting_history IS
    'Append-only generic Posting Journal history; corrections and reversals are new Journal records.';

COMMIT;

           OR (NEW.amount_basis_snapshot->>'sourceValue')::numeric <>
              (NEW.amount_basis_snapshot->>'amountIrr')::numeric
           OR (NEW.amount_basis_snapshot->>'amountIrr')::bigint <>
              CASE WHEN NEW.debit_irr>0 THEN NEW.debit_irr ELSE NEW.credit_irr END THEN
            RAISE EXCEPTION 'General JournalLine must match an exact Rule line and its integer-IRR amount-basis snapshot.'
                USING ERRCODE='23514';
        END IF;
        RETURN NEW;
    END IF;

    SELECT * INTO v_document_line
      FROM accounting.opening_balance_document_lines
     WHERE document_line_id=NEW.source_document_line_id
       AND document_id=v_journal.source_document_id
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

CREATE OR REPLACE FUNCTION accounting.opening_balance_check_deferred_journal_balance()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
DECLARE
    v_journal_id uuid;
    v_journal accounting.journals%ROWTYPE;
    v_count integer;
    v_debits numeric;
    v_credits numeric;
    v_document_line_count integer;
BEGIN
    v_journal_id := CASE WHEN TG_OP='DELETE' THEN OLD.journal_id ELSE NEW.journal_id END;
    SELECT * INTO v_journal FROM accounting.journals WHERE journal_id=v_journal_id;
    IF NOT FOUND OR v_journal.status<>'FINALIZED' THEN
        RETURN NULL;
    END IF;

    SELECT count(*),coalesce(sum(debit_irr::numeric),0),coalesce(sum(credit_irr::numeric),0)
      INTO v_count,v_debits,v_credits
      FROM accounting.journal_lines WHERE journal_id=v_journal_id;

    IF v_journal.posting_origin='GENERAL_POSTING' THEN
        IF v_count<>v_journal.posting_line_count OR v_count<2 OR v_debits<=0 OR v_debits<>v_credits THEN
            RAISE EXCEPTION 'Deferred General Posting Journal balance or Rule line completeness failed at COMMIT.'
                USING ERRCODE='23514';
        END IF;
        RETURN NULL;
    END IF;

    SELECT count(*) INTO v_document_line_count
      FROM accounting.opening_balance_document_lines
     WHERE document_id=v_journal.source_document_id;
    IF v_count<2 OR v_count<>v_document_line_count OR v_debits<=0 OR v_debits<>v_credits THEN
        RAISE EXCEPTION 'Deferred Accounting Journal balance or source-line completeness failed at COMMIT.'
            USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;

-- Immutable event payloads, receipt evidence and append-only Journal history.
CREATE FUNCTION accounting.posting_reject_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path=pg_catalog
AS $$
BEGIN
    RAISE EXCEPTION 'Generic Posting evidence is append-only; corrections require a new version or reversal Journal.'
        USING ERRCODE='55000';
END;
$$;

DO $immutable$
DECLARE
    v_table text;
BEGIN
    FOREACH v_table IN ARRAY ARRAY[
        'posting_source_module_registry',
        'posting_rule_versions',
        'posting_tax_policy_snapshots',
        'posting_command_receipts',
        'posting_history'
    ] LOOP
        EXECUTE format('CREATE TRIGGER %I BEFORE UPDATE OR DELETE ON accounting.%I FOR EACH ROW EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_immutable',v_table);
        EXECUTE format('CREATE TRIGGER %I BEFORE TRUNCATE ON accounting.%I FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_no_truncate',v_table);
    END LOOP;
END;
$immutable$;

CREATE TRIGGER tr_posting_receipts_no_truncate
BEFORE TRUNCATE ON accounting.posting_command_receipts
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

CREATE TRIGGER tr_posting_history_no_truncate
BEFORE TRUNCATE ON accounting.posting_history
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

-- Every existing Opening Balance Journal remains explicitly on the original path.
DO $verify$
DECLARE
    v_opening integer;
    v_general integer;
    v_rules integer;
    v_tax integer;
    v_sources integer;
BEGIN
    SELECT count(*) INTO v_opening
      FROM accounting.journals
     WHERE posting_origin='OPENING_BALANCE'
       AND source_document_id IS NOT NULL
       AND source_module IS NULL;

    SELECT count(*) INTO v_general
      FROM accounting.journals
     WHERE posting_origin='GENERAL_POSTING';

    SELECT count(*) INTO v_rules FROM accounting.posting_rule_versions;
    SELECT count(*) INTO v_tax FROM accounting.posting_tax_policy_snapshots;
    SELECT count(*) INTO v_sources FROM accounting.posting_source_module_registry;

    IF v_opening<>(SELECT count(*) FROM accounting.opening_balance_documents d
                    JOIN accounting.journals j ON j.source_document_id=d.document_id)
       OR v_general<>0
       OR v_rules<>0
       OR v_tax<>0
       OR v_sources<>0
       OR EXISTS (
           SELECT 1 FROM accounting.journals j
            WHERE j.posting_origin<>'OPENING_BALANCE'
               OR j.source_document_id IS NULL
       ) THEN
        RAISE EXCEPTION 'Migration 0053 must preserve every existing Opening Balance Journal and must not seed generic posting authority.'
            USING ERRCODE='23514';
    END IF;
END;
$verify$;

REVOKE ALL ON TABLE
    accounting.posting_source_module_registry,
    accounting.posting_rule_versions,
    accounting.posting_tax_policy_snapshots,
    accounting.posting_command_receipts,
    accounting.posting_history
FROM PUBLIC;
REVOKE ALL ON FUNCTION
    accounting.posting_reject_mutation(),
    accounting.opening_balance_guard_journal_insert(),
    accounting.opening_balance_guard_journal_update(),
    accounting.opening_balance_guard_journal_line_insert(),
    accounting.opening_balance_check_deferred_journal_balance()
FROM PUBLIC;

COMMENT ON TABLE accounting.journals IS
    'Canonical Accounting-owned General Ledger Journal. Migration 0050 Opening Balance origins and Migration 0053 generic source-module origins share this table; no parallel ledger.';
COMMENT ON TABLE accounting.journal_lines IS
    'Canonical immutable JournalLine store shared by Opening Balance and generic Rule-driven Posting; amounts are positive integer IRR and each Journal must balance.';
COMMENT ON TABLE accounting.posting_rule_versions IS
    'Immutable source/decision-backed versioned Posting Rules. No Accepted rule is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_source_module_registry IS
    'Source-owned event validator registry. No module adapter is activated by Migration 0053.';
COMMENT ON TABLE accounting.posting_tax_policy_snapshots IS
    'Organization-scoped approved tax-policy snapshots. No rate or approved Tax Policy is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_command_receipts IS
    'Immutable idempotency and payload digest receipts committed atomically with the canonical General Ledger Journal.';
COMMENT ON TABLE accounting.posting_history IS
    'Append-only generic Posting Journal history; corrections and reversals are new Journal records.';

COMMIT;

           OR (NEW.amount_basis_snapshot->>'sourceValue')::numeric <>
              (NEW.amount_basis_snapshot->>'amountIrr')::numeric
           OR (NEW.amount_basis_snapshot->>'amountIrr')::bigint <>
              CASE WHEN NEW.debit_irr>0 THEN NEW.debit_irr ELSE NEW.credit_irr END THEN
            RAISE EXCEPTION 'General JournalLine must match an exact Rule line and its integer-IRR amount-basis snapshot.'
                USING ERRCODE='23514';
        END IF;
        RETURN NEW;
    END IF;

    SELECT * INTO v_document_line
      FROM accounting.opening_balance_document_lines
     WHERE document_line_id=NEW.source_document_line_id
       AND document_id=v_journal.source_document_id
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

CREATE OR REPLACE FUNCTION accounting.opening_balance_check_deferred_journal_balance()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
DECLARE
    v_journal_id uuid;
    v_journal accounting.journals%ROWTYPE;
    v_count integer;
    v_debits numeric;
    v_credits numeric;
    v_document_line_count integer;
BEGIN
    v_journal_id := CASE WHEN TG_OP='DELETE' THEN OLD.journal_id ELSE NEW.journal_id END;
    SELECT * INTO v_journal FROM accounting.journals WHERE journal_id=v_journal_id;
    IF NOT FOUND OR v_journal.status<>'FINALIZED' THEN
        RETURN NULL;
    END IF;

    SELECT count(*),coalesce(sum(debit_irr::numeric),0),coalesce(sum(credit_irr::numeric),0)
      INTO v_count,v_debits,v_credits
      FROM accounting.journal_lines WHERE journal_id=v_journal_id;

    IF v_journal.posting_origin='GENERAL_POSTING' THEN
        IF v_count<>v_journal.posting_line_count OR v_count<2 OR v_debits<=0 OR v_debits<>v_credits THEN
            RAISE EXCEPTION 'Deferred General Posting Journal balance or Rule line completeness failed at COMMIT.'
                USING ERRCODE='23514';
        END IF;
        RETURN NULL;
    END IF;

    SELECT count(*) INTO v_document_line_count
      FROM accounting.opening_balance_document_lines
     WHERE document_id=v_journal.source_document_id;
    IF v_count<2 OR v_count<>v_document_line_count OR v_debits<=0 OR v_debits<>v_credits THEN
        RAISE EXCEPTION 'Deferred Accounting Journal balance or source-line completeness failed at COMMIT.'
            USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;

-- Immutable event payloads, receipt evidence and append-only Journal history.
CREATE FUNCTION accounting.posting_reject_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path=pg_catalog
AS $$
BEGIN
    RAISE EXCEPTION 'Generic Posting evidence is append-only; corrections require a new version or reversal Journal.'
        USING ERRCODE='55000';
END;
$$;

DO $immutable$
DECLARE
    v_table text;
BEGIN
    FOREACH v_table IN ARRAY ARRAY[
        'posting_source_module_registry',
        'posting_rule_versions',
        'posting_tax_policy_snapshots',
        'posting_command_receipts',
        'posting_history'
    ] LOOP
        EXECUTE format('CREATE TRIGGER %I BEFORE UPDATE OR DELETE ON accounting.%I FOR EACH ROW EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_immutable',v_table);
        EXECUTE format('CREATE TRIGGER %I BEFORE TRUNCATE ON accounting.%I FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_no_truncate',v_table);
    END LOOP;
END;
$immutable$;

CREATE TRIGGER tr_posting_receipts_no_truncate
BEFORE TRUNCATE ON accounting.posting_command_receipts
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

CREATE TRIGGER tr_posting_history_no_truncate
BEFORE TRUNCATE ON accounting.posting_history
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

-- Every existing Opening Balance Journal remains explicitly on the original path.
DO $verify$
DECLARE
    v_opening integer;
    v_general integer;
    v_rules integer;
    v_tax integer;
    v_sources integer;
BEGIN
    SELECT count(*) INTO v_opening
      FROM accounting.journals
     WHERE posting_origin='OPENING_BALANCE'
       AND source_document_id IS NOT NULL
       AND source_module IS NULL;

    SELECT count(*) INTO v_general
      FROM accounting.journals
     WHERE posting_origin='GENERAL_POSTING';

    SELECT count(*) INTO v_rules FROM accounting.posting_rule_versions;
    SELECT count(*) INTO v_tax FROM accounting.posting_tax_policy_snapshots;
    SELECT count(*) INTO v_sources FROM accounting.posting_source_module_registry;

    IF v_opening<>(SELECT count(*) FROM accounting.opening_balance_documents d
                    JOIN accounting.journals j ON j.source_document_id=d.document_id)
       OR v_general<>0
       OR v_rules<>0
       OR v_tax<>0
       OR v_sources<>0
       OR EXISTS (
           SELECT 1 FROM accounting.journals j
            WHERE j.posting_origin<>'OPENING_BALANCE'
               OR j.source_document_id IS NULL
       ) THEN
        RAISE EXCEPTION 'Migration 0053 must preserve every existing Opening Balance Journal and must not seed generic posting authority.'
            USING ERRCODE='23514';
    END IF;
END;
$verify$;

REVOKE ALL ON TABLE
    accounting.posting_source_module_registry,
    accounting.posting_rule_versions,
    accounting.posting_tax_policy_snapshots,
    accounting.posting_command_receipts,
    accounting.posting_history
FROM PUBLIC;
REVOKE ALL ON FUNCTION
    accounting.posting_reject_mutation(),
    accounting.opening_balance_guard_journal_insert(),
    accounting.opening_balance_guard_journal_update(),
    accounting.opening_balance_guard_journal_line_insert(),
    accounting.opening_balance_check_deferred_journal_balance()
FROM PUBLIC;

COMMENT ON TABLE accounting.journals IS
    'Canonical Accounting-owned General Ledger Journal. Migration 0050 Opening Balance origins and Migration 0053 generic source-module origins share this table; no parallel ledger.';
COMMENT ON TABLE accounting.journal_lines IS
    'Canonical immutable JournalLine store shared by Opening Balance and generic Rule-driven Posting; amounts are positive integer IRR and each Journal must balance.';
COMMENT ON TABLE accounting.posting_rule_versions IS
    'Immutable source/decision-backed versioned Posting Rules. No Accepted rule is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_source_module_registry IS
    'Source-owned event validator registry. No module adapter is activated by Migration 0053.';
COMMENT ON TABLE accounting.posting_tax_policy_snapshots IS
    'Organization-scoped approved tax-policy snapshots. No rate or approved Tax Policy is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_command_receipts IS
    'Immutable idempotency and payload digest receipts committed atomically with the canonical General Ledger Journal.';
COMMENT ON TABLE accounting.posting_history IS
    'Append-only generic Posting Journal history; corrections and reversals are new Journal records.';

COMMIT;

           OR (NEW.amount_basis_snapshot->>'sourceValue')::numeric <>
              (NEW.amount_basis_snapshot->>'amountIrr')::numeric
           OR (NEW.amount_basis_snapshot->>'amountIrr')::bigint <>
              CASE WHEN NEW.debit_irr>0 THEN NEW.debit_irr ELSE NEW.credit_irr END THEN
            RAISE EXCEPTION 'General JournalLine must match an exact Rule line and its integer-IRR amount-basis snapshot.'
                USING ERRCODE='23514';
        END IF;
        RETURN NEW;
    END IF;

    SELECT * INTO v_document_line
      FROM accounting.opening_balance_document_lines
     WHERE document_line_id=NEW.source_document_line_id
       AND document_id=v_journal.source_document_id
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

CREATE OR REPLACE FUNCTION accounting.opening_balance_check_deferred_journal_balance()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
DECLARE
    v_journal_id uuid;
    v_journal accounting.journals%ROWTYPE;
    v_count integer;
    v_debits numeric;
    v_credits numeric;
    v_document_line_count integer;
BEGIN
    v_journal_id := CASE WHEN TG_OP='DELETE' THEN OLD.journal_id ELSE NEW.journal_id END;
    SELECT * INTO v_journal FROM accounting.journals WHERE journal_id=v_journal_id;
    IF NOT FOUND OR v_journal.status<>'FINALIZED' THEN
        RETURN NULL;
    END IF;

    SELECT count(*),coalesce(sum(debit_irr::numeric),0),coalesce(sum(credit_irr::numeric),0)
      INTO v_count,v_debits,v_credits
      FROM accounting.journal_lines WHERE journal_id=v_journal_id;

    IF v_journal.posting_origin='GENERAL_POSTING' THEN
        IF v_count<>v_journal.posting_line_count OR v_count<2 OR v_debits<=0 OR v_debits<>v_credits THEN
            RAISE EXCEPTION 'Deferred General Posting Journal balance or Rule line completeness failed at COMMIT.'
                USING ERRCODE='23514';
        END IF;
        RETURN NULL;
    END IF;

    SELECT count(*) INTO v_document_line_count
      FROM accounting.opening_balance_document_lines
     WHERE document_id=v_journal.source_document_id;
    IF v_count<2 OR v_count<>v_document_line_count OR v_debits<=0 OR v_debits<>v_credits THEN
        RAISE EXCEPTION 'Deferred Accounting Journal balance or source-line completeness failed at COMMIT.'
            USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;

-- Immutable event payloads, receipt evidence and append-only Journal history.
CREATE FUNCTION accounting.posting_reject_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path=pg_catalog
AS $$
BEGIN
    RAISE EXCEPTION 'Generic Posting evidence is append-only; corrections require a new version or reversal Journal.'
        USING ERRCODE='55000';
END;
$$;

DO $immutable$
DECLARE
    v_table text;
BEGIN
    FOREACH v_table IN ARRAY ARRAY[
        'posting_source_module_registry',
        'posting_rule_versions',
        'posting_tax_policy_snapshots',
        'posting_command_receipts',
        'posting_history'
    ] LOOP
        EXECUTE format('CREATE TRIGGER %I BEFORE UPDATE OR DELETE ON accounting.%I FOR EACH ROW EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_immutable',v_table);
        EXECUTE format('CREATE TRIGGER %I BEFORE TRUNCATE ON accounting.%I FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_no_truncate',v_table);
    END LOOP;
END;
$immutable$;

CREATE TRIGGER tr_posting_receipts_no_truncate
BEFORE TRUNCATE ON accounting.posting_command_receipts
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

CREATE TRIGGER tr_posting_history_no_truncate
BEFORE TRUNCATE ON accounting.posting_history
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

-- Every existing Opening Balance Journal remains explicitly on the original path.
DO $verify$
DECLARE
    v_opening integer;
    v_general integer;
    v_rules integer;
    v_tax integer;
    v_sources integer;
BEGIN
    SELECT count(*) INTO v_opening
      FROM accounting.journals
     WHERE posting_origin='OPENING_BALANCE'
       AND source_document_id IS NOT NULL
       AND source_module IS NULL;

    SELECT count(*) INTO v_general
      FROM accounting.journals
     WHERE posting_origin='GENERAL_POSTING';

    SELECT count(*) INTO v_rules FROM accounting.posting_rule_versions;
    SELECT count(*) INTO v_tax FROM accounting.posting_tax_policy_snapshots;
    SELECT count(*) INTO v_sources FROM accounting.posting_source_module_registry;

    IF v_opening<>(SELECT count(*) FROM accounting.opening_balance_documents d
                    JOIN accounting.journals j ON j.source_document_id=d.document_id)
       OR v_general<>0
       OR v_rules<>0
       OR v_tax<>0
       OR v_sources<>0
       OR EXISTS (
           SELECT 1 FROM accounting.journals j
            WHERE j.posting_origin<>'OPENING_BALANCE'
               OR j.source_document_id IS NULL
       ) THEN
        RAISE EXCEPTION 'Migration 0053 must preserve every existing Opening Balance Journal and must not seed generic posting authority.'
            USING ERRCODE='23514';
    END IF;
END;
$verify$;

REVOKE ALL ON TABLE
    accounting.posting_source_module_registry,
    accounting.posting_rule_versions,
    accounting.posting_tax_policy_snapshots,
    accounting.posting_command_receipts,
    accounting.posting_history
FROM PUBLIC;
REVOKE ALL ON FUNCTION
    accounting.posting_reject_mutation(),
    accounting.opening_balance_guard_journal_insert(),
    accounting.opening_balance_guard_journal_update(),
    accounting.opening_balance_guard_journal_line_insert(),
    accounting.opening_balance_check_deferred_journal_balance()
FROM PUBLIC;

COMMENT ON TABLE accounting.journals IS
    'Canonical Accounting-owned General Ledger Journal. Migration 0050 Opening Balance origins and Migration 0053 generic source-module origins share this table; no parallel ledger.';
COMMENT ON TABLE accounting.journal_lines IS
    'Canonical immutable JournalLine store shared by Opening Balance and generic Rule-driven Posting; amounts are positive integer IRR and each Journal must balance.';
COMMENT ON TABLE accounting.posting_rule_versions IS
    'Immutable source/decision-backed versioned Posting Rules. No Accepted rule is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_source_module_registry IS
    'Source-owned event validator registry. No module adapter is activated by Migration 0053.';
COMMENT ON TABLE accounting.posting_tax_policy_snapshots IS
    'Organization-scoped approved tax-policy snapshots. No rate or approved Tax Policy is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_command_receipts IS
    'Immutable idempotency and payload digest receipts committed atomically with the canonical General Ledger Journal.';
COMMENT ON TABLE accounting.posting_history IS
    'Append-only generic Posting Journal history; corrections and reversals are new Journal records.';

COMMIT;

           OR (NEW.amount_basis_snapshot->>'sourceValue')::numeric <>
              (NEW.amount_basis_snapshot->>'amountIrr')::numeric
           OR (NEW.amount_basis_snapshot->>'amountIrr')::bigint <>
              CASE WHEN NEW.debit_irr>0 THEN NEW.debit_irr ELSE NEW.credit_irr END
           OR NOT EXISTS (
                SELECT 1
                  FROM accounting.coa_account_registry r
                  JOIN accounting.coa_account_definitions d
                    ON d.account_code=r.account_code
                   AND d.definition_version=NEW.account_definition_version
                 WHERE r.account_code=NEW.account_code
                   AND r.account_id=NEW.account_id
                   AND r.record_kind='ACCOUNT'
                   AND r.account_code<>'110809'
                   AND d.account_status='ACTIVE'
                   AND d.posting_eligibility='ALLOWED'
                   AND d.postable IS TRUE
                   AND NEW.account_definition_snapshot->>'accountId'=r.account_id::text
                   AND NEW.account_definition_snapshot->>'accountCode'=r.account_code
                   AND NEW.account_definition_snapshot->'definition'=to_jsonb(d)
                   AND EXISTS (
                        SELECT 1
                          FROM accounting.coa_event_account_dispositions e
                         WHERE e.account_code=r.account_code
                           AND e.event_code=v_journal.financial_event_id
                           AND e.disposition='ALLOWED')
           ) THEN
            RAISE EXCEPTION 'General JournalLine must match an exact Rule line, current explicitly postable COA account, event disposition and integer-IRR amount-basis snapshot.'
                USING ERRCODE='23514';
        END IF;
        RETURN NEW;
    END IF;

    SELECT * INTO v_document_line
      FROM accounting.opening_balance_document_lines
     WHERE document_line_id=NEW.source_document_line_id
       AND document_id=v_journal.source_document_id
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

CREATE OR REPLACE FUNCTION accounting.opening_balance_check_deferred_journal_balance()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
DECLARE
    v_journal_id uuid;
    v_journal accounting.journals%ROWTYPE;
    v_count integer;
    v_debits numeric;
    v_credits numeric;
    v_document_line_count integer;
BEGIN
    v_journal_id := CASE WHEN TG_OP='DELETE' THEN OLD.journal_id ELSE NEW.journal_id END;
    SELECT * INTO v_journal FROM accounting.journals WHERE journal_id=v_journal_id;
    IF NOT FOUND OR v_journal.status<>'FINALIZED' THEN
        RETURN NULL;
    END IF;

    SELECT count(*),coalesce(sum(debit_irr::numeric),0),coalesce(sum(credit_irr::numeric),0)
      INTO v_count,v_debits,v_credits
      FROM accounting.journal_lines WHERE journal_id=v_journal_id;

    IF v_journal.posting_origin='GENERAL_POSTING' THEN
        IF v_count<>v_journal.posting_line_count OR v_count<2 OR v_debits<=0 OR v_debits<>v_credits THEN
            RAISE EXCEPTION 'Deferred General Posting Journal balance or Rule line completeness failed at COMMIT.'
                USING ERRCODE='23514';
        END IF;
        RETURN NULL;
    END IF;

    SELECT count(*) INTO v_document_line_count
      FROM accounting.opening_balance_document_lines
     WHERE document_id=v_journal.source_document_id;
    IF v_count<2 OR v_count<>v_document_line_count OR v_debits<=0 OR v_debits<>v_credits THEN
        RAISE EXCEPTION 'Deferred Accounting Journal balance or source-line completeness failed at COMMIT.'
            USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;

-- Immutable event payloads, receipt evidence and append-only Journal history.
CREATE FUNCTION accounting.posting_reject_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path=pg_catalog
AS $$
BEGIN
    RAISE EXCEPTION 'Generic Posting evidence is append-only; corrections require a new version or reversal Journal.'
        USING ERRCODE='55000';
END;
$$;

DO $immutable$
DECLARE
    v_table text;
BEGIN
    FOREACH v_table IN ARRAY ARRAY[
        'posting_source_module_registry',
        'posting_rule_versions',
        'posting_tax_policy_snapshots',
        'posting_command_receipts',
        'posting_history'
    ] LOOP
        EXECUTE format('CREATE TRIGGER %I BEFORE UPDATE OR DELETE ON accounting.%I FOR EACH ROW EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_immutable',v_table);
        EXECUTE format('CREATE TRIGGER %I BEFORE TRUNCATE ON accounting.%I FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_no_truncate',v_table);
    END LOOP;
END;
$immutable$;

CREATE TRIGGER tr_posting_receipts_no_truncate
BEFORE TRUNCATE ON accounting.posting_command_receipts
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

CREATE TRIGGER tr_posting_history_no_truncate
BEFORE TRUNCATE ON accounting.posting_history
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

-- Every existing Opening Balance Journal remains explicitly on the original path.
DO $verify$
DECLARE
    v_opening integer;
    v_general integer;
    v_rules integer;
    v_tax integer;
    v_sources integer;
BEGIN
    SELECT count(*) INTO v_opening
      FROM accounting.journals
     WHERE posting_origin='OPENING_BALANCE'
       AND source_document_id IS NOT NULL
       AND source_module IS NULL;

    SELECT count(*) INTO v_general
      FROM accounting.journals
     WHERE posting_origin='GENERAL_POSTING';

    SELECT count(*) INTO v_rules FROM accounting.posting_rule_versions;
    SELECT count(*) INTO v_tax FROM accounting.posting_tax_policy_snapshots;
    SELECT count(*) INTO v_sources FROM accounting.posting_source_module_registry;

    IF v_opening<>(SELECT count(*) FROM accounting.opening_balance_documents d
                    JOIN accounting.journals j ON j.source_document_id=d.document_id)
       OR v_general<>0
       OR v_rules<>0
       OR v_tax<>0
       OR v_sources<>0
       OR EXISTS (
           SELECT 1 FROM accounting.journals j
            WHERE j.posting_origin<>'OPENING_BALANCE'
               OR j.source_document_id IS NULL
       ) THEN
        RAISE EXCEPTION 'Migration 0053 must preserve every existing Opening Balance Journal and must not seed generic posting authority.'
            USING ERRCODE='23514';
    END IF;
END;
$verify$;

REVOKE ALL ON TABLE
    accounting.posting_source_module_registry,
    accounting.posting_rule_versions,
    accounting.posting_tax_policy_snapshots,
    accounting.posting_command_receipts,
    accounting.posting_history
FROM PUBLIC;
REVOKE ALL ON FUNCTION
    accounting.posting_reject_mutation(),
    accounting.opening_balance_guard_journal_insert(),
    accounting.opening_balance_guard_journal_update(),
    accounting.opening_balance_guard_journal_line_insert(),
    accounting.opening_balance_check_deferred_journal_balance()
FROM PUBLIC;

COMMENT ON TABLE accounting.journals IS
    'Canonical Accounting-owned General Ledger Journal. Migration 0050 Opening Balance origins and Migration 0053 generic source-module origins share this table; no parallel ledger.';
COMMENT ON TABLE accounting.journal_lines IS
    'Canonical immutable JournalLine store shared by Opening Balance and generic Rule-driven Posting; amounts are positive integer IRR and each Journal must balance.';
COMMENT ON TABLE accounting.posting_rule_versions IS
    'Immutable source/decision-backed versioned Posting Rules. No Accepted rule is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_source_module_registry IS
    'Source-owned event validator registry. No module adapter is activated by Migration 0053.';
COMMENT ON TABLE accounting.posting_tax_policy_snapshots IS
    'Organization-scoped approved tax-policy snapshots. No rate or approved Tax Policy is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_command_receipts IS
    'Immutable idempotency and payload digest receipts committed atomically with the canonical General Ledger Journal.';
COMMENT ON TABLE accounting.posting_history IS
    'Append-only generic Posting Journal history; corrections and reversals are new Journal records.';

COMMIT;

           OR (NEW.amount_basis_snapshot->>'sourceValue')::numeric <>
              (NEW.amount_basis_snapshot->>'amountIrr')::numeric
           OR (NEW.amount_basis_snapshot->>'amountIrr')::bigint <>
              CASE WHEN NEW.debit_irr>0 THEN NEW.debit_irr ELSE NEW.credit_irr END THEN
            RAISE EXCEPTION 'General JournalLine must match an exact Rule line and its integer-IRR amount-basis snapshot.'
                USING ERRCODE='23514';
        END IF;
        RETURN NEW;
    END IF;

    SELECT * INTO v_document_line
      FROM accounting.opening_balance_document_lines
     WHERE document_line_id=NEW.source_document_line_id
       AND document_id=v_journal.source_document_id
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

CREATE OR REPLACE FUNCTION accounting.opening_balance_check_deferred_journal_balance()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
DECLARE
    v_journal_id uuid;
    v_journal accounting.journals%ROWTYPE;
    v_count integer;
    v_debits numeric;
    v_credits numeric;
    v_document_line_count integer;
BEGIN
    v_journal_id := CASE WHEN TG_OP='DELETE' THEN OLD.journal_id ELSE NEW.journal_id END;
    SELECT * INTO v_journal FROM accounting.journals WHERE journal_id=v_journal_id;
    IF NOT FOUND OR v_journal.status<>'FINALIZED' THEN
        RETURN NULL;
    END IF;

    SELECT count(*),coalesce(sum(debit_irr::numeric),0),coalesce(sum(credit_irr::numeric),0)
      INTO v_count,v_debits,v_credits
      FROM accounting.journal_lines WHERE journal_id=v_journal_id;

    IF v_journal.posting_origin='GENERAL_POSTING' THEN
        IF v_count<>v_journal.posting_line_count OR v_count<2 OR v_debits<=0 OR v_debits<>v_credits THEN
            RAISE EXCEPTION 'Deferred General Posting Journal balance or Rule line completeness failed at COMMIT.'
                USING ERRCODE='23514';
        END IF;
        RETURN NULL;
    END IF;

    SELECT count(*) INTO v_document_line_count
      FROM accounting.opening_balance_document_lines
     WHERE document_id=v_journal.source_document_id;
    IF v_count<2 OR v_count<>v_document_line_count OR v_debits<=0 OR v_debits<>v_credits THEN
        RAISE EXCEPTION 'Deferred Accounting Journal balance or source-line completeness failed at COMMIT.'
            USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;

-- Immutable event payloads, receipt evidence and append-only Journal history.
CREATE FUNCTION accounting.posting_reject_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path=pg_catalog
AS $$
BEGIN
    RAISE EXCEPTION 'Generic Posting evidence is append-only; corrections require a new version or reversal Journal.'
        USING ERRCODE='55000';
END;
$$;

DO $immutable$
DECLARE
    v_table text;
BEGIN
    FOREACH v_table IN ARRAY ARRAY[
        'posting_source_module_registry',
        'posting_rule_versions',
        'posting_tax_policy_snapshots',
        'posting_command_receipts',
        'posting_history'
    ] LOOP
        EXECUTE format('CREATE TRIGGER %I BEFORE UPDATE OR DELETE ON accounting.%I FOR EACH ROW EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_immutable',v_table);
        EXECUTE format('CREATE TRIGGER %I BEFORE TRUNCATE ON accounting.%I FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_no_truncate',v_table);
    END LOOP;
END;
$immutable$;

CREATE TRIGGER tr_posting_receipts_no_truncate
BEFORE TRUNCATE ON accounting.posting_command_receipts
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

CREATE TRIGGER tr_posting_history_no_truncate
BEFORE TRUNCATE ON accounting.posting_history
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

-- Every existing Opening Balance Journal remains explicitly on the original path.
DO $verify$
DECLARE
    v_opening integer;
    v_general integer;
    v_rules integer;
    v_tax integer;
    v_sources integer;
BEGIN
    SELECT count(*) INTO v_opening
      FROM accounting.journals
     WHERE posting_origin='OPENING_BALANCE'
       AND source_document_id IS NOT NULL
       AND source_module IS NULL;

    SELECT count(*) INTO v_general
      FROM accounting.journals
     WHERE posting_origin='GENERAL_POSTING';

    SELECT count(*) INTO v_rules FROM accounting.posting_rule_versions;
    SELECT count(*) INTO v_tax FROM accounting.posting_tax_policy_snapshots;
    SELECT count(*) INTO v_sources FROM accounting.posting_source_module_registry;

    IF v_opening<>(SELECT count(*) FROM accounting.opening_balance_documents d
                    JOIN accounting.journals j ON j.source_document_id=d.document_id)
       OR v_general<>0
       OR v_rules<>0
       OR v_tax<>0
       OR v_sources<>0
       OR EXISTS (
           SELECT 1 FROM accounting.journals j
            WHERE j.posting_origin<>'OPENING_BALANCE'
               OR j.source_document_id IS NULL
       ) THEN
        RAISE EXCEPTION 'Migration 0053 must preserve every existing Opening Balance Journal and must not seed generic posting authority.'
            USING ERRCODE='23514';
    END IF;
END;
$verify$;

REVOKE ALL ON TABLE
    accounting.posting_source_module_registry,
    accounting.posting_rule_versions,
    accounting.posting_tax_policy_snapshots,
    accounting.posting_command_receipts,
    accounting.posting_history
FROM PUBLIC;
REVOKE ALL ON FUNCTION
    accounting.posting_reject_mutation(),
    accounting.opening_balance_guard_journal_insert(),
    accounting.opening_balance_guard_journal_update(),
    accounting.opening_balance_guard_journal_line_insert(),
    accounting.opening_balance_check_deferred_journal_balance()
FROM PUBLIC;

COMMENT ON TABLE accounting.journals IS
    'Canonical Accounting-owned General Ledger Journal. Migration 0050 Opening Balance origins and Migration 0053 generic source-module origins share this table; no parallel ledger.';
COMMENT ON TABLE accounting.journal_lines IS
    'Canonical immutable JournalLine store shared by Opening Balance and generic Rule-driven Posting; amounts are positive integer IRR and each Journal must balance.';
COMMENT ON TABLE accounting.posting_rule_versions IS
    'Immutable source/decision-backed versioned Posting Rules. No Accepted rule is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_source_module_registry IS
    'Source-owned event validator registry. No module adapter is activated by Migration 0053.';
COMMENT ON TABLE accounting.posting_tax_policy_snapshots IS
    'Organization-scoped approved tax-policy snapshots. No rate or approved Tax Policy is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_command_receipts IS
    'Immutable idempotency and payload digest receipts committed atomically with the canonical General Ledger Journal.';
COMMENT ON TABLE accounting.posting_history IS
    'Append-only generic Posting Journal history; corrections and reversals are new Journal records.';

COMMIT;

           OR (NEW.amount_basis_snapshot->>'sourceValue')::numeric <>
              (NEW.amount_basis_snapshot->>'amountIrr')::numeric
           OR (NEW.amount_basis_snapshot->>'amountIrr')::bigint <>
              CASE WHEN NEW.debit_irr>0 THEN NEW.debit_irr ELSE NEW.credit_irr END THEN
            RAISE EXCEPTION 'General JournalLine must match an exact Rule line and its integer-IRR amount-basis snapshot.'
                USING ERRCODE='23514';
        END IF;
        RETURN NEW;
    END IF;

    SELECT * INTO v_document_line
      FROM accounting.opening_balance_document_lines
     WHERE document_line_id=NEW.source_document_line_id
       AND document_id=v_journal.source_document_id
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

CREATE OR REPLACE FUNCTION accounting.opening_balance_check_deferred_journal_balance()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
DECLARE
    v_journal_id uuid;
    v_journal accounting.journals%ROWTYPE;
    v_count integer;
    v_debits numeric;
    v_credits numeric;
    v_document_line_count integer;
BEGIN
    v_journal_id := CASE WHEN TG_OP='DELETE' THEN OLD.journal_id ELSE NEW.journal_id END;
    SELECT * INTO v_journal FROM accounting.journals WHERE journal_id=v_journal_id;
    IF NOT FOUND OR v_journal.status<>'FINALIZED' THEN
        RETURN NULL;
    END IF;

    SELECT count(*),coalesce(sum(debit_irr::numeric),0),coalesce(sum(credit_irr::numeric),0)
      INTO v_count,v_debits,v_credits
      FROM accounting.journal_lines WHERE journal_id=v_journal_id;

    IF v_journal.posting_origin='GENERAL_POSTING' THEN
        IF v_count<>v_journal.posting_line_count OR v_count<2 OR v_debits<=0 OR v_debits<>v_credits THEN
            RAISE EXCEPTION 'Deferred General Posting Journal balance or Rule line completeness failed at COMMIT.'
                USING ERRCODE='23514';
        END IF;
        RETURN NULL;
    END IF;

    SELECT count(*) INTO v_document_line_count
      FROM accounting.opening_balance_document_lines
     WHERE document_id=v_journal.source_document_id;
    IF v_count<2 OR v_count<>v_document_line_count OR v_debits<=0 OR v_debits<>v_credits THEN
        RAISE EXCEPTION 'Deferred Accounting Journal balance or source-line completeness failed at COMMIT.'
            USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;

-- Immutable event payloads, receipt evidence and append-only Journal history.
CREATE FUNCTION accounting.posting_reject_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path=pg_catalog
AS $$
BEGIN
    RAISE EXCEPTION 'Generic Posting evidence is append-only; corrections require a new version or reversal Journal.'
        USING ERRCODE='55000';
END;
$$;

DO $immutable$
DECLARE
    v_table text;
BEGIN
    FOREACH v_table IN ARRAY ARRAY[
        'posting_source_module_registry',
        'posting_rule_versions',
        'posting_tax_policy_snapshots',
        'posting_command_receipts',
        'posting_history'
    ] LOOP
        EXECUTE format('CREATE TRIGGER %I BEFORE UPDATE OR DELETE ON accounting.%I FOR EACH ROW EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_immutable',v_table);
        EXECUTE format('CREATE TRIGGER %I BEFORE TRUNCATE ON accounting.%I FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_no_truncate',v_table);
    END LOOP;
END;
$immutable$;

CREATE TRIGGER tr_posting_receipts_no_truncate
BEFORE TRUNCATE ON accounting.posting_command_receipts
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

CREATE TRIGGER tr_posting_history_no_truncate
BEFORE TRUNCATE ON accounting.posting_history
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

-- Every existing Opening Balance Journal remains explicitly on the original path.
DO $verify$
DECLARE
    v_opening integer;
    v_general integer;
    v_rules integer;
    v_tax integer;
    v_sources integer;
BEGIN
    SELECT count(*) INTO v_opening
      FROM accounting.journals
     WHERE posting_origin='OPENING_BALANCE'
       AND source_document_id IS NOT NULL
       AND source_module IS NULL;

    SELECT count(*) INTO v_general
      FROM accounting.journals
     WHERE posting_origin='GENERAL_POSTING';

    SELECT count(*) INTO v_rules FROM accounting.posting_rule_versions;
    SELECT count(*) INTO v_tax FROM accounting.posting_tax_policy_snapshots;
    SELECT count(*) INTO v_sources FROM accounting.posting_source_module_registry;

    IF v_opening<>(SELECT count(*) FROM accounting.opening_balance_documents d
                    JOIN accounting.journals j ON j.source_document_id=d.document_id)
       OR v_general<>0
       OR v_rules<>0
       OR v_tax<>0
       OR v_sources<>0
       OR EXISTS (
           SELECT 1 FROM accounting.journals j
            WHERE j.posting_origin<>'OPENING_BALANCE'
               OR j.source_document_id IS NULL
       ) THEN
        RAISE EXCEPTION 'Migration 0053 must preserve every existing Opening Balance Journal and must not seed generic posting authority.'
            USING ERRCODE='23514';
    END IF;
END;
$verify$;

REVOKE ALL ON TABLE
    accounting.posting_source_module_registry,
    accounting.posting_rule_versions,
    accounting.posting_tax_policy_snapshots,
    accounting.posting_command_receipts,
    accounting.posting_history
FROM PUBLIC;
REVOKE ALL ON FUNCTION
    accounting.posting_reject_mutation(),
    accounting.opening_balance_guard_journal_insert(),
    accounting.opening_balance_guard_journal_update(),
    accounting.opening_balance_guard_journal_line_insert(),
    accounting.opening_balance_check_deferred_journal_balance()
FROM PUBLIC;

COMMENT ON TABLE accounting.journals IS
    'Canonical Accounting-owned General Ledger Journal. Migration 0050 Opening Balance origins and Migration 0053 generic source-module origins share this table; no parallel ledger.';
COMMENT ON TABLE accounting.journal_lines IS
    'Canonical immutable JournalLine store shared by Opening Balance and generic Rule-driven Posting; amounts are positive integer IRR and each Journal must balance.';
COMMENT ON TABLE accounting.posting_rule_versions IS
    'Immutable source/decision-backed versioned Posting Rules. No Accepted rule is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_source_module_registry IS
    'Source-owned event validator registry. No module adapter is activated by Migration 0053.';
COMMENT ON TABLE accounting.posting_tax_policy_snapshots IS
    'Organization-scoped approved tax-policy snapshots. No rate or approved Tax Policy is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_command_receipts IS
    'Immutable idempotency and payload digest receipts committed atomically with the canonical General Ledger Journal.';
COMMENT ON TABLE accounting.posting_history IS
    'Append-only generic Posting Journal history; corrections and reversals are new Journal records.';

COMMIT;

           OR (NEW.amount_basis_snapshot->>'sourceValue')::numeric <>
              (NEW.amount_basis_snapshot->>'amountIrr')::numeric
           OR (NEW.amount_basis_snapshot->>'amountIrr')::bigint <>
              CASE WHEN NEW.debit_irr>0 THEN NEW.debit_irr ELSE NEW.credit_irr END THEN
            RAISE EXCEPTION 'General JournalLine must match an exact Rule line and its integer-IRR amount-basis snapshot.'
                USING ERRCODE='23514';
        END IF;
        RETURN NEW;
    END IF;

    SELECT * INTO v_document_line
      FROM accounting.opening_balance_document_lines
     WHERE document_line_id=NEW.source_document_line_id
       AND document_id=v_journal.source_document_id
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

CREATE OR REPLACE FUNCTION accounting.opening_balance_check_deferred_journal_balance()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
DECLARE
    v_journal_id uuid;
    v_journal accounting.journals%ROWTYPE;
    v_count integer;
    v_debits numeric;
    v_credits numeric;
    v_document_line_count integer;
BEGIN
    v_journal_id := CASE WHEN TG_OP='DELETE' THEN OLD.journal_id ELSE NEW.journal_id END;
    SELECT * INTO v_journal FROM accounting.journals WHERE journal_id=v_journal_id;
    IF NOT FOUND OR v_journal.status<>'FINALIZED' THEN
        RETURN NULL;
    END IF;

    SELECT count(*),coalesce(sum(debit_irr::numeric),0),coalesce(sum(credit_irr::numeric),0)
      INTO v_count,v_debits,v_credits
      FROM accounting.journal_lines WHERE journal_id=v_journal_id;

    IF v_journal.posting_origin='GENERAL_POSTING' THEN
        IF v_count<>v_journal.posting_line_count OR v_count<2 OR v_debits<=0 OR v_debits<>v_credits THEN
            RAISE EXCEPTION 'Deferred General Posting Journal balance or Rule line completeness failed at COMMIT.'
                USING ERRCODE='23514';
        END IF;
        RETURN NULL;
    END IF;

    SELECT count(*) INTO v_document_line_count
      FROM accounting.opening_balance_document_lines
     WHERE document_id=v_journal.source_document_id;
    IF v_count<2 OR v_count<>v_document_line_count OR v_debits<=0 OR v_debits<>v_credits THEN
        RAISE EXCEPTION 'Deferred Accounting Journal balance or source-line completeness failed at COMMIT.'
            USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;

-- Immutable event payloads, receipt evidence and append-only Journal history.
CREATE FUNCTION accounting.posting_reject_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path=pg_catalog
AS $$
BEGIN
    RAISE EXCEPTION 'Generic Posting evidence is append-only; corrections require a new version or reversal Journal.'
        USING ERRCODE='55000';
END;
$$;

DO $immutable$
DECLARE
    v_table text;
BEGIN
    FOREACH v_table IN ARRAY ARRAY[
        'posting_source_module_registry',
        'posting_rule_versions',
        'posting_tax_policy_snapshots',
        'posting_command_receipts',
        'posting_history'
    ] LOOP
        EXECUTE format('CREATE TRIGGER %I BEFORE UPDATE OR DELETE ON accounting.%I FOR EACH ROW EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_immutable',v_table);
        EXECUTE format('CREATE TRIGGER %I BEFORE TRUNCATE ON accounting.%I FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_no_truncate',v_table);
    END LOOP;
END;
$immutable$;

CREATE TRIGGER tr_posting_receipts_no_truncate
BEFORE TRUNCATE ON accounting.posting_command_receipts
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

CREATE TRIGGER tr_posting_history_no_truncate
BEFORE TRUNCATE ON accounting.posting_history
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

-- Every existing Opening Balance Journal remains explicitly on the original path.
DO $verify$
DECLARE
    v_opening integer;
    v_general integer;
    v_rules integer;
    v_tax integer;
    v_sources integer;
BEGIN
    SELECT count(*) INTO v_opening
      FROM accounting.journals
     WHERE posting_origin='OPENING_BALANCE'
       AND source_document_id IS NOT NULL
       AND source_module IS NULL;

    SELECT count(*) INTO v_general
      FROM accounting.journals
     WHERE posting_origin='GENERAL_POSTING';

    SELECT count(*) INTO v_rules FROM accounting.posting_rule_versions;
    SELECT count(*) INTO v_tax FROM accounting.posting_tax_policy_snapshots;
    SELECT count(*) INTO v_sources FROM accounting.posting_source_module_registry;

    IF v_opening<>(SELECT count(*) FROM accounting.opening_balance_documents d
                    JOIN accounting.journals j ON j.source_document_id=d.document_id)
       OR v_general<>0
       OR v_rules<>0
       OR v_tax<>0
       OR v_sources<>0
       OR EXISTS (
           SELECT 1 FROM accounting.journals j
            WHERE j.posting_origin<>'OPENING_BALANCE'
               OR j.source_document_id IS NULL
       ) THEN
        RAISE EXCEPTION 'Migration 0053 must preserve every existing Opening Balance Journal and must not seed generic posting authority.'
            USING ERRCODE='23514';
    END IF;
END;
$verify$;

REVOKE ALL ON TABLE
    accounting.posting_source_module_registry,
    accounting.posting_rule_versions,
    accounting.posting_tax_policy_snapshots,
    accounting.posting_command_receipts,
    accounting.posting_history
FROM PUBLIC;
REVOKE ALL ON FUNCTION
    accounting.posting_reject_mutation(),
    accounting.opening_balance_guard_journal_insert(),
    accounting.opening_balance_guard_journal_update(),
    accounting.opening_balance_guard_journal_line_insert(),
    accounting.opening_balance_check_deferred_journal_balance()
FROM PUBLIC;

COMMENT ON TABLE accounting.journals IS
    'Canonical Accounting-owned General Ledger Journal. Migration 0050 Opening Balance origins and Migration 0053 generic source-module origins share this table; no parallel ledger.';
COMMENT ON TABLE accounting.journal_lines IS
    'Canonical immutable JournalLine store shared by Opening Balance and generic Rule-driven Posting; amounts are positive integer IRR and each Journal must balance.';
COMMENT ON TABLE accounting.posting_rule_versions IS
    'Immutable source/decision-backed versioned Posting Rules. No Accepted rule is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_source_module_registry IS
    'Source-owned event validator registry. No module adapter is activated by Migration 0053.';
COMMENT ON TABLE accounting.posting_tax_policy_snapshots IS
    'Organization-scoped approved tax-policy snapshots. No rate or approved Tax Policy is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_command_receipts IS
    'Immutable idempotency and payload digest receipts committed atomically with the canonical General Ledger Journal.';
COMMENT ON TABLE accounting.posting_history IS
    'Append-only generic Posting Journal history; corrections and reversals are new Journal records.';

COMMIT;

           OR (NEW.amount_basis_snapshot->>'sourceValue')::numeric <>
              (NEW.amount_basis_snapshot->>'amountIrr')::numeric
           OR (NEW.amount_basis_snapshot->>'amountIrr')::bigint <>
              CASE WHEN NEW.debit_irr>0 THEN NEW.debit_irr ELSE NEW.credit_irr END THEN
            RAISE EXCEPTION 'General JournalLine must match an exact Rule line and its integer-IRR amount-basis snapshot.'
                USING ERRCODE='23514';
        END IF;
        RETURN NEW;
    END IF;

    SELECT * INTO v_document_line
      FROM accounting.opening_balance_document_lines
     WHERE document_line_id=NEW.source_document_line_id
       AND document_id=v_journal.source_document_id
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

CREATE OR REPLACE FUNCTION accounting.opening_balance_check_deferred_journal_balance()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
DECLARE
    v_journal_id uuid;
    v_journal accounting.journals%ROWTYPE;
    v_count integer;
    v_debits numeric;
    v_credits numeric;
    v_document_line_count integer;
BEGIN
    v_journal_id := CASE WHEN TG_OP='DELETE' THEN OLD.journal_id ELSE NEW.journal_id END;
    SELECT * INTO v_journal FROM accounting.journals WHERE journal_id=v_journal_id;
    IF NOT FOUND OR v_journal.status<>'FINALIZED' THEN
        RETURN NULL;
    END IF;

    SELECT count(*),coalesce(sum(debit_irr::numeric),0),coalesce(sum(credit_irr::numeric),0)
      INTO v_count,v_debits,v_credits
      FROM accounting.journal_lines WHERE journal_id=v_journal_id;

    IF v_journal.posting_origin='GENERAL_POSTING' THEN
        IF v_count<>v_journal.posting_line_count OR v_count<2 OR v_debits<=0 OR v_debits<>v_credits THEN
            RAISE EXCEPTION 'Deferred General Posting Journal balance or Rule line completeness failed at COMMIT.'
                USING ERRCODE='23514';
        END IF;
        RETURN NULL;
    END IF;

    SELECT count(*) INTO v_document_line_count
      FROM accounting.opening_balance_document_lines
     WHERE document_id=v_journal.source_document_id;
    IF v_count<2 OR v_count<>v_document_line_count OR v_debits<=0 OR v_debits<>v_credits THEN
        RAISE EXCEPTION 'Deferred Accounting Journal balance or source-line completeness failed at COMMIT.'
            USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;

-- Immutable event payloads, receipt evidence and append-only Journal history.
CREATE FUNCTION accounting.posting_reject_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path=pg_catalog
AS $$
BEGIN
    RAISE EXCEPTION 'Generic Posting evidence is append-only; corrections require a new version or reversal Journal.'
        USING ERRCODE='55000';
END;
$$;

DO $immutable$
DECLARE
    v_table text;
BEGIN
    FOREACH v_table IN ARRAY ARRAY[
        'posting_source_module_registry',
        'posting_rule_versions',
        'posting_tax_policy_snapshots',
        'posting_command_receipts',
        'posting_history'
    ] LOOP
        EXECUTE format('CREATE TRIGGER %I BEFORE UPDATE OR DELETE ON accounting.%I FOR EACH ROW EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_immutable',v_table);
        EXECUTE format('CREATE TRIGGER %I BEFORE TRUNCATE ON accounting.%I FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_no_truncate',v_table);
    END LOOP;
END;
$immutable$;

CREATE TRIGGER tr_posting_receipts_no_truncate
BEFORE TRUNCATE ON accounting.posting_command_receipts
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

CREATE TRIGGER tr_posting_history_no_truncate
BEFORE TRUNCATE ON accounting.posting_history
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

-- Every existing Opening Balance Journal remains explicitly on the original path.
DO $verify$
DECLARE
    v_opening integer;
    v_general integer;
    v_rules integer;
    v_tax integer;
    v_sources integer;
BEGIN
    SELECT count(*) INTO v_opening
      FROM accounting.journals
     WHERE posting_origin='OPENING_BALANCE'
       AND source_document_id IS NOT NULL
       AND source_module IS NULL;

    SELECT count(*) INTO v_general
      FROM accounting.journals
     WHERE posting_origin='GENERAL_POSTING';

    SELECT count(*) INTO v_rules FROM accounting.posting_rule_versions;
    SELECT count(*) INTO v_tax FROM accounting.posting_tax_policy_snapshots;
    SELECT count(*) INTO v_sources FROM accounting.posting_source_module_registry;

    IF v_opening<>(SELECT count(*) FROM accounting.opening_balance_documents d
                    JOIN accounting.journals j ON j.source_document_id=d.document_id)
       OR v_general<>0
       OR v_rules<>0
       OR v_tax<>0
       OR v_sources<>0
       OR EXISTS (
           SELECT 1 FROM accounting.journals j
            WHERE j.posting_origin<>'OPENING_BALANCE'
               OR j.source_document_id IS NULL
       ) THEN
        RAISE EXCEPTION 'Migration 0053 must preserve every existing Opening Balance Journal and must not seed generic posting authority.'
            USING ERRCODE='23514';
    END IF;
END;
$verify$;

REVOKE ALL ON TABLE
    accounting.posting_source_module_registry,
    accounting.posting_rule_versions,
    accounting.posting_tax_policy_snapshots,
    accounting.posting_command_receipts,
    accounting.posting_history
FROM PUBLIC;
REVOKE ALL ON FUNCTION
    accounting.posting_reject_mutation(),
    accounting.opening_balance_guard_journal_insert(),
    accounting.opening_balance_guard_journal_update(),
    accounting.opening_balance_guard_journal_line_insert(),
    accounting.opening_balance_check_deferred_journal_balance()
FROM PUBLIC;

COMMENT ON TABLE accounting.journals IS
    'Canonical Accounting-owned General Ledger Journal. Migration 0050 Opening Balance origins and Migration 0053 generic source-module origins share this table; no parallel ledger.';
COMMENT ON TABLE accounting.journal_lines IS
    'Canonical immutable JournalLine store shared by Opening Balance and generic Rule-driven Posting; amounts are positive integer IRR and each Journal must balance.';
COMMENT ON TABLE accounting.posting_rule_versions IS
    'Immutable source/decision-backed versioned Posting Rules. No Accepted rule is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_source_module_registry IS
    'Source-owned event validator registry. No module adapter is activated by Migration 0053.';
COMMENT ON TABLE accounting.posting_tax_policy_snapshots IS
    'Organization-scoped approved tax-policy snapshots. No rate or approved Tax Policy is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_command_receipts IS
    'Immutable idempotency and payload digest receipts committed atomically with the canonical General Ledger Journal.';
COMMENT ON TABLE accounting.posting_history IS
    'Append-only generic Posting Journal history; corrections and reversals are new Journal records.';

COMMIT;

           OR (NEW.amount_basis_snapshot->>'sourceValue')::numeric <>
              (NEW.amount_basis_snapshot->>'amountIrr')::numeric
           OR (NEW.amount_basis_snapshot->>'amountIrr')::bigint <>
              CASE WHEN NEW.debit_irr>0 THEN NEW.debit_irr ELSE NEW.credit_irr END THEN
            RAISE EXCEPTION 'General JournalLine must match an exact Rule line and its integer-IRR amount-basis snapshot.'
                USING ERRCODE='23514';
        END IF;
        RETURN NEW;
    END IF;

    SELECT * INTO v_document_line
      FROM accounting.opening_balance_document_lines
     WHERE document_line_id=NEW.source_document_line_id
       AND document_id=v_journal.source_document_id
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

CREATE OR REPLACE FUNCTION accounting.opening_balance_check_deferred_journal_balance()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
DECLARE
    v_journal_id uuid;
    v_journal accounting.journals%ROWTYPE;
    v_count integer;
    v_debits numeric;
    v_credits numeric;
    v_document_line_count integer;
BEGIN
    v_journal_id := CASE WHEN TG_OP='DELETE' THEN OLD.journal_id ELSE NEW.journal_id END;
    SELECT * INTO v_journal FROM accounting.journals WHERE journal_id=v_journal_id;
    IF NOT FOUND OR v_journal.status<>'FINALIZED' THEN
        RETURN NULL;
    END IF;

    SELECT count(*),coalesce(sum(debit_irr::numeric),0),coalesce(sum(credit_irr::numeric),0)
      INTO v_count,v_debits,v_credits
      FROM accounting.journal_lines WHERE journal_id=v_journal_id;

    IF v_journal.posting_origin='GENERAL_POSTING' THEN
        IF v_count<>v_journal.posting_line_count OR v_count<2 OR v_debits<=0 OR v_debits<>v_credits THEN
            RAISE EXCEPTION 'Deferred General Posting Journal balance or Rule line completeness failed at COMMIT.'
                USING ERRCODE='23514';
        END IF;
        RETURN NULL;
    END IF;

    SELECT count(*) INTO v_document_line_count
      FROM accounting.opening_balance_document_lines
     WHERE document_id=v_journal.source_document_id;
    IF v_count<2 OR v_count<>v_document_line_count OR v_debits<=0 OR v_debits<>v_credits THEN
        RAISE EXCEPTION 'Deferred Accounting Journal balance or source-line completeness failed at COMMIT.'
            USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;

-- Immutable event payloads, receipt evidence and append-only Journal history.
CREATE FUNCTION accounting.posting_reject_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path=pg_catalog
AS $$
BEGIN
    RAISE EXCEPTION 'Generic Posting evidence is append-only; corrections require a new version or reversal Journal.'
        USING ERRCODE='55000';
END;
$$;

DO $immutable$
DECLARE
    v_table text;
BEGIN
    FOREACH v_table IN ARRAY ARRAY[
        'posting_source_module_registry',
        'posting_rule_versions',
        'posting_tax_policy_snapshots',
        'posting_command_receipts',
        'posting_history'
    ] LOOP
        EXECUTE format('CREATE TRIGGER %I BEFORE UPDATE OR DELETE ON accounting.%I FOR EACH ROW EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_immutable',v_table);
        EXECUTE format('CREATE TRIGGER %I BEFORE TRUNCATE ON accounting.%I FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_no_truncate',v_table);
    END LOOP;
END;
$immutable$;

CREATE TRIGGER tr_posting_receipts_no_truncate
BEFORE TRUNCATE ON accounting.posting_command_receipts
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

CREATE TRIGGER tr_posting_history_no_truncate
BEFORE TRUNCATE ON accounting.posting_history
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

-- Every existing Opening Balance Journal remains explicitly on the original path.
DO $verify$
DECLARE
    v_opening integer;
    v_general integer;
    v_rules integer;
    v_tax integer;
    v_sources integer;
BEGIN
    SELECT count(*) INTO v_opening
      FROM accounting.journals
     WHERE posting_origin='OPENING_BALANCE'
       AND source_document_id IS NOT NULL
       AND source_module IS NULL;

    SELECT count(*) INTO v_general
      FROM accounting.journals
     WHERE posting_origin='GENERAL_POSTING';

    SELECT count(*) INTO v_rules FROM accounting.posting_rule_versions;
    SELECT count(*) INTO v_tax FROM accounting.posting_tax_policy_snapshots;
    SELECT count(*) INTO v_sources FROM accounting.posting_source_module_registry;

    IF v_opening<>(SELECT count(*) FROM accounting.opening_balance_documents d
                    JOIN accounting.journals j ON j.source_document_id=d.document_id)
       OR v_general<>0
       OR v_rules<>0
       OR v_tax<>0
       OR v_sources<>0
       OR EXISTS (
           SELECT 1 FROM accounting.journals j
            WHERE j.posting_origin<>'OPENING_BALANCE'
               OR j.source_document_id IS NULL
       ) THEN
        RAISE EXCEPTION 'Migration 0053 must preserve every existing Opening Balance Journal and must not seed generic posting authority.'
            USING ERRCODE='23514';
    END IF;
END;
$verify$;

REVOKE ALL ON TABLE
    accounting.posting_source_module_registry,
    accounting.posting_rule_versions,
    accounting.posting_tax_policy_snapshots,
    accounting.posting_command_receipts,
    accounting.posting_history
FROM PUBLIC;
REVOKE ALL ON FUNCTION
    accounting.posting_reject_mutation(),
    accounting.opening_balance_guard_journal_insert(),
    accounting.opening_balance_guard_journal_update(),
    accounting.opening_balance_guard_journal_line_insert(),
    accounting.opening_balance_check_deferred_journal_balance()
FROM PUBLIC;

COMMENT ON TABLE accounting.journals IS
    'Canonical Accounting-owned General Ledger Journal. Migration 0050 Opening Balance origins and Migration 0053 generic source-module origins share this table; no parallel ledger.';
COMMENT ON TABLE accounting.journal_lines IS
    'Canonical immutable JournalLine store shared by Opening Balance and generic Rule-driven Posting; amounts are positive integer IRR and each Journal must balance.';
COMMENT ON TABLE accounting.posting_rule_versions IS
    'Immutable source/decision-backed versioned Posting Rules. No Accepted rule is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_source_module_registry IS
    'Source-owned event validator registry. No module adapter is activated by Migration 0053.';
COMMENT ON TABLE accounting.posting_tax_policy_snapshots IS
    'Organization-scoped approved tax-policy snapshots. No rate or approved Tax Policy is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_command_receipts IS
    'Immutable idempotency and payload digest receipts committed atomically with the canonical General Ledger Journal.';
COMMENT ON TABLE accounting.posting_history IS
    'Append-only generic Posting Journal history; corrections and reversals are new Journal records.';

COMMIT;

           OR (NEW.amount_basis_snapshot->>'sourceValue')::numeric <>
              (NEW.amount_basis_snapshot->>'amountIrr')::numeric
           OR (NEW.amount_basis_snapshot->>'amountIrr')::bigint <>
              CASE WHEN NEW.debit_irr>0 THEN NEW.debit_irr ELSE NEW.credit_irr END THEN
            RAISE EXCEPTION 'General JournalLine must match an exact Rule line and its integer-IRR amount-basis snapshot.'
                USING ERRCODE='23514';
        END IF;
        RETURN NEW;
    END IF;

    SELECT * INTO v_document_line
      FROM accounting.opening_balance_document_lines
     WHERE document_line_id=NEW.source_document_line_id
       AND document_id=v_journal.source_document_id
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

CREATE OR REPLACE FUNCTION accounting.opening_balance_check_deferred_journal_balance()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
DECLARE
    v_journal_id uuid;
    v_journal accounting.journals%ROWTYPE;
    v_count integer;
    v_debits numeric;
    v_credits numeric;
    v_document_line_count integer;
BEGIN
    v_journal_id := CASE WHEN TG_OP='DELETE' THEN OLD.journal_id ELSE NEW.journal_id END;
    SELECT * INTO v_journal FROM accounting.journals WHERE journal_id=v_journal_id;
    IF NOT FOUND OR v_journal.status<>'FINALIZED' THEN
        RETURN NULL;
    END IF;

    SELECT count(*),coalesce(sum(debit_irr::numeric),0),coalesce(sum(credit_irr::numeric),0)
      INTO v_count,v_debits,v_credits
      FROM accounting.journal_lines WHERE journal_id=v_journal_id;

    IF v_journal.posting_origin='GENERAL_POSTING' THEN
        IF v_count<>v_journal.posting_line_count OR v_count<2 OR v_debits<=0 OR v_debits<>v_credits THEN
            RAISE EXCEPTION 'Deferred General Posting Journal balance or Rule line completeness failed at COMMIT.'
                USING ERRCODE='23514';
        END IF;
        RETURN NULL;
    END IF;

    SELECT count(*) INTO v_document_line_count
      FROM accounting.opening_balance_document_lines
     WHERE document_id=v_journal.source_document_id;
    IF v_count<2 OR v_count<>v_document_line_count OR v_debits<=0 OR v_debits<>v_credits THEN
        RAISE EXCEPTION 'Deferred Accounting Journal balance or source-line completeness failed at COMMIT.'
            USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;

-- Immutable event payloads, receipt evidence and append-only Journal history.
CREATE FUNCTION accounting.posting_reject_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path=pg_catalog
AS $$
BEGIN
    RAISE EXCEPTION 'Generic Posting evidence is append-only; corrections require a new version or reversal Journal.'
        USING ERRCODE='55000';
END;
$$;

DO $immutable$
DECLARE
    v_table text;
BEGIN
    FOREACH v_table IN ARRAY ARRAY[
        'posting_source_module_registry',
        'posting_rule_versions',
        'posting_tax_policy_snapshots',
        'posting_command_receipts',
        'posting_history'
    ] LOOP
        EXECUTE format('CREATE TRIGGER %I BEFORE UPDATE OR DELETE ON accounting.%I FOR EACH ROW EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_immutable',v_table);
        EXECUTE format('CREATE TRIGGER %I BEFORE TRUNCATE ON accounting.%I FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_no_truncate',v_table);
    END LOOP;
END;
$immutable$;

CREATE TRIGGER tr_posting_receipts_no_truncate
BEFORE TRUNCATE ON accounting.posting_command_receipts
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

CREATE TRIGGER tr_posting_history_no_truncate
BEFORE TRUNCATE ON accounting.posting_history
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

-- Every existing Opening Balance Journal remains explicitly on the original path.
DO $verify$
DECLARE
    v_opening integer;
    v_general integer;
    v_rules integer;
    v_tax integer;
    v_sources integer;
BEGIN
    SELECT count(*) INTO v_opening
      FROM accounting.journals
     WHERE posting_origin='OPENING_BALANCE'
       AND source_document_id IS NOT NULL
       AND source_module IS NULL;

    SELECT count(*) INTO v_general
      FROM accounting.journals
     WHERE posting_origin='GENERAL_POSTING';

    SELECT count(*) INTO v_rules FROM accounting.posting_rule_versions;
    SELECT count(*) INTO v_tax FROM accounting.posting_tax_policy_snapshots;
    SELECT count(*) INTO v_sources FROM accounting.posting_source_module_registry;

    IF v_opening<>(SELECT count(*) FROM accounting.opening_balance_documents d
                    JOIN accounting.journals j ON j.source_document_id=d.document_id)
       OR v_general<>0
       OR v_rules<>0
       OR v_tax<>0
       OR v_sources<>0
       OR EXISTS (
           SELECT 1 FROM accounting.journals j
            WHERE j.posting_origin<>'OPENING_BALANCE'
               OR j.source_document_id IS NULL
       ) THEN
        RAISE EXCEPTION 'Migration 0053 must preserve every existing Opening Balance Journal and must not seed generic posting authority.'
            USING ERRCODE='23514';
    END IF;
END;
$verify$;

REVOKE ALL ON TABLE
    accounting.posting_source_module_registry,
    accounting.posting_rule_versions,
    accounting.posting_tax_policy_snapshots,
    accounting.posting_command_receipts,
    accounting.posting_history
FROM PUBLIC;
REVOKE ALL ON FUNCTION
    accounting.posting_reject_mutation(),
    accounting.opening_balance_guard_journal_insert(),
    accounting.opening_balance_guard_journal_update(),
    accounting.opening_balance_guard_journal_line_insert(),
    accounting.opening_balance_check_deferred_journal_balance()
FROM PUBLIC;

COMMENT ON TABLE accounting.journals IS
    'Canonical Accounting-owned General Ledger Journal. Migration 0050 Opening Balance origins and Migration 0053 generic source-module origins share this table; no parallel ledger.';
COMMENT ON TABLE accounting.journal_lines IS
    'Canonical immutable JournalLine store shared by Opening Balance and generic Rule-driven Posting; amounts are positive integer IRR and each Journal must balance.';
COMMENT ON TABLE accounting.posting_rule_versions IS
    'Immutable source/decision-backed versioned Posting Rules. No Accepted rule is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_source_module_registry IS
    'Source-owned event validator registry. No module adapter is activated by Migration 0053.';
COMMENT ON TABLE accounting.posting_tax_policy_snapshots IS
    'Organization-scoped approved tax-policy snapshots. No rate or approved Tax Policy is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_command_receipts IS
    'Immutable idempotency and payload digest receipts committed atomically with the canonical General Ledger Journal.';
COMMENT ON TABLE accounting.posting_history IS
    'Append-only generic Posting Journal history; corrections and reversals are new Journal records.';

COMMIT;

           OR (NEW.amount_basis_snapshot->>'sourceValue')::numeric <>
              (NEW.amount_basis_snapshot->>'amountIrr')::numeric
           OR (NEW.amount_basis_snapshot->>'amountIrr')::bigint <>
              CASE WHEN NEW.debit_irr>0 THEN NEW.debit_irr ELSE NEW.credit_irr END THEN
            RAISE EXCEPTION 'General JournalLine must match an exact Rule line and its integer-IRR amount-basis snapshot.'
                USING ERRCODE='23514';
        END IF;
        RETURN NEW;
    END IF;

    SELECT * INTO v_document_line
      FROM accounting.opening_balance_document_lines
     WHERE document_line_id=NEW.source_document_line_id
       AND document_id=v_journal.source_document_id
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

CREATE OR REPLACE FUNCTION accounting.opening_balance_check_deferred_journal_balance()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
DECLARE
    v_journal_id uuid;
    v_journal accounting.journals%ROWTYPE;
    v_count integer;
    v_debits numeric;
    v_credits numeric;
    v_document_line_count integer;
BEGIN
    v_journal_id := CASE WHEN TG_OP='DELETE' THEN OLD.journal_id ELSE NEW.journal_id END;
    SELECT * INTO v_journal FROM accounting.journals WHERE journal_id=v_journal_id;
    IF NOT FOUND OR v_journal.status<>'FINALIZED' THEN
        RETURN NULL;
    END IF;

    SELECT count(*),coalesce(sum(debit_irr::numeric),0),coalesce(sum(credit_irr::numeric),0)
      INTO v_count,v_debits,v_credits
      FROM accounting.journal_lines WHERE journal_id=v_journal_id;

    IF v_journal.posting_origin='GENERAL_POSTING' THEN
        IF v_count<>v_journal.posting_line_count OR v_count<2 OR v_debits<=0 OR v_debits<>v_credits THEN
            RAISE EXCEPTION 'Deferred General Posting Journal balance or Rule line completeness failed at COMMIT.'
                USING ERRCODE='23514';
        END IF;
        RETURN NULL;
    END IF;

    SELECT count(*) INTO v_document_line_count
      FROM accounting.opening_balance_document_lines
     WHERE document_id=v_journal.source_document_id;
    IF v_count<2 OR v_count<>v_document_line_count OR v_debits<=0 OR v_debits<>v_credits THEN
        RAISE EXCEPTION 'Deferred Accounting Journal balance or source-line completeness failed at COMMIT.'
            USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;

-- Immutable event payloads, receipt evidence and append-only Journal history.
CREATE FUNCTION accounting.posting_reject_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path=pg_catalog
AS $$
BEGIN
    RAISE EXCEPTION 'Generic Posting evidence is append-only; corrections require a new version or reversal Journal.'
        USING ERRCODE='55000';
END;
$$;

DO $immutable$
DECLARE
    v_table text;
BEGIN
    FOREACH v_table IN ARRAY ARRAY[
        'posting_source_module_registry',
        'posting_rule_versions',
        'posting_tax_policy_snapshots',
        'posting_command_receipts',
        'posting_history'
    ] LOOP
        EXECUTE format('CREATE TRIGGER %I BEFORE UPDATE OR DELETE ON accounting.%I FOR EACH ROW EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_immutable',v_table);
        EXECUTE format('CREATE TRIGGER %I BEFORE TRUNCATE ON accounting.%I FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation()',
            'tr_'||v_table||'_no_truncate',v_table);
    END LOOP;
END;
$immutable$;

CREATE TRIGGER tr_posting_receipts_no_truncate
BEFORE TRUNCATE ON accounting.posting_command_receipts
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

CREATE TRIGGER tr_posting_history_no_truncate
BEFORE TRUNCATE ON accounting.posting_history
FOR EACH STATEMENT EXECUTE FUNCTION accounting.posting_reject_mutation();

-- Every existing Opening Balance Journal remains explicitly on the original path.
DO $verify$
DECLARE
    v_opening integer;
    v_general integer;
    v_rules integer;
    v_tax integer;
    v_sources integer;
BEGIN
    SELECT count(*) INTO v_opening
      FROM accounting.journals
     WHERE posting_origin='OPENING_BALANCE'
       AND source_document_id IS NOT NULL
       AND source_module IS NULL;

    SELECT count(*) INTO v_general
      FROM accounting.journals
     WHERE posting_origin='GENERAL_POSTING';

    SELECT count(*) INTO v_rules FROM accounting.posting_rule_versions;
    SELECT count(*) INTO v_tax FROM accounting.posting_tax_policy_snapshots;
    SELECT count(*) INTO v_sources FROM accounting.posting_source_module_registry;

    IF v_opening<>(SELECT count(*) FROM accounting.opening_balance_documents d
                    JOIN accounting.journals j ON j.source_document_id=d.document_id)
       OR v_general<>0
       OR v_rules<>0
       OR v_tax<>0
       OR v_sources<>0
       OR EXISTS (
           SELECT 1 FROM accounting.journals j
            WHERE j.posting_origin<>'OPENING_BALANCE'
               OR j.source_document_id IS NULL
       ) THEN
        RAISE EXCEPTION 'Migration 0053 must preserve every existing Opening Balance Journal and must not seed generic posting authority.'
            USING ERRCODE='23514';
    END IF;
END;
$verify$;

REVOKE ALL ON TABLE
    accounting.posting_source_module_registry,
    accounting.posting_rule_versions,
    accounting.posting_tax_policy_snapshots,
    accounting.posting_command_receipts,
    accounting.posting_history
FROM PUBLIC;
REVOKE ALL ON FUNCTION
    accounting.posting_reject_mutation(),
    accounting.opening_balance_guard_journal_insert(),
    accounting.opening_balance_guard_journal_update(),
    accounting.opening_balance_guard_journal_line_insert(),
    accounting.opening_balance_check_deferred_journal_balance()
FROM PUBLIC;

COMMENT ON TABLE accounting.journals IS
    'Canonical Accounting-owned General Ledger Journal. Migration 0050 Opening Balance origins and Migration 0053 generic source-module origins share this table; no parallel ledger.';
COMMENT ON TABLE accounting.journal_lines IS
    'Canonical immutable JournalLine store shared by Opening Balance and generic Rule-driven Posting; amounts are positive integer IRR and each Journal must balance.';
COMMENT ON TABLE accounting.posting_rule_versions IS
    'Immutable source/decision-backed versioned Posting Rules. No Accepted rule is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_source_module_registry IS
    'Source-owned event validator registry. No module adapter is activated by Migration 0053.';
COMMENT ON TABLE accounting.posting_tax_policy_snapshots IS
    'Organization-scoped approved tax-policy snapshots. No rate or approved Tax Policy is seeded by Migration 0053.';
COMMENT ON TABLE accounting.posting_command_receipts IS
    'Immutable idempotency and payload digest receipts committed atomically with the canonical General Ledger Journal.';
COMMENT ON TABLE accounting.posting_history IS
    'Append-only generic Posting Journal history; corrections and reversals are new Journal records.';

COMMIT;
