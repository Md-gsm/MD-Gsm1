-- Migration 0039: persist an independent, evidence-backed account lifecycle status.
-- Depends on Accounting COA Migrations 0037 and 0038.
-- No canonical attributes or posting permissions are activated by this migration.

DO $preflight$
DECLARE
    v_accounts integer;
    v_definitions integer;
    v_history integer;
    v_sources integer;
BEGIN
    IF to_regclass('accounting.coa_account_registry') IS NULL
       OR to_regclass('accounting.coa_account_definitions') IS NULL
       OR to_regclass('accounting.coa_account_definition_history') IS NULL
       OR to_regclass('accounting.coa_account_definition_sources') IS NULL
       OR to_regclass('accounting.coa_decision_evidence') IS NULL
       OR to_regclass('accounting.coa_account_decision_links') IS NULL
       OR to_regclass('accounting.coa_current_account_definitions') IS NULL THEN
        RAISE EXCEPTION 'Migration 0039 requires the complete Accounting COA 0037/0038 schema.'
            USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema='accounting' AND table_name='coa_account_definitions'
           AND column_name='account_status'
    ) THEN
        RAISE EXCEPTION 'Migration 0039 account_status column already exists; refusing an ambiguous partial apply.'
            USING ERRCODE='55000';
    END IF;

    SELECT count(*) INTO v_accounts
      FROM accounting.coa_account_registry WHERE record_kind='ACCOUNT';
    SELECT count(*) INTO v_definitions
      FROM accounting.coa_account_definitions WHERE definition_version=1;
    SELECT count(*) INTO v_history
      FROM accounting.coa_account_definition_history WHERE definition_version=1;
    SELECT count(*) INTO v_sources FROM accounting.coa_account_definition_sources;

    IF v_accounts<>81 OR v_definitions<>81 OR v_history<>81 OR v_sources<>266
       OR (SELECT count(*) FROM accounting.coa_account_definitions)<>81
       OR (SELECT count(*) FROM accounting.coa_account_registry WHERE account_code='110809' AND record_kind='PROHIBITED_IDENTIFIER' AND account_id IS NULL)<>1
       OR EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE account_code='110809') THEN
        RAISE EXCEPTION 'Migration 0039 requires the verified 0037/0038 baseline (81 accounts, 81 v1 definitions/history, 266 source facts, prohibited 110809).'
            USING ERRCODE='55000';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_decision_evidence
         WHERE (decision_ref,decision_version) IN (('OWN-7C-043',1),('COA-HEADERS-OWNER-DECISION-002',1)))<>2
       OR EXISTS (
           SELECT 1 FROM (VALUES ('110602'),('110807'),('2102'),('2106'),('620201'),('6204'),('6205'),
                                 ('4201'),('4202'),('4203')) x(code)
            LEFT JOIN accounting.coa_account_registry r ON r.account_code=x.code AND r.record_kind='ACCOUNT'
           WHERE r.account_code IS NULL
       ) THEN
        RAISE EXCEPTION 'Migration 0039 source decisions or bounded lifecycle-status identifiers are missing.'
            USING ERRCODE='55000';
    END IF;
END;
$preflight$;

ALTER TABLE accounting.coa_account_definitions
    ADD COLUMN account_status text;

ALTER TABLE accounting.coa_account_definitions
    ADD CONSTRAINT ck_coa_account_definition_account_status
        CHECK (account_status IS NULL OR account_status IN
            ('UNRESOLVED','DRAFT','ACTIVE','INACTIVE','BLOCKED','RETIRED')),
    ADD CONSTRAINT ck_coa_account_definition_account_status_version
        CHECK (definition_version=1 OR account_status IS NOT NULL);

-- A new version must have lifecycle status. Existing v1 snapshots intentionally
-- remain unchanged and retain NULL in the new physical column.
CREATE OR REPLACE FUNCTION accounting.coa_guard_definition_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path=pg_catalog
AS $$
DECLARE
    previous_version integer;
    registry_kind text;
BEGIN
    PERFORM pg_advisory_xact_lock(hashtext(NEW.account_code),370037);

    SELECT record_kind INTO registry_kind
      FROM accounting.coa_account_registry
     WHERE account_code=NEW.account_code
     FOR KEY SHARE;
    IF registry_kind IS DISTINCT FROM 'ACCOUNT' THEN
        RAISE EXCEPTION 'Only ACCOUNT identifiers can receive definitions.'
            USING ERRCODE='23514';
    END IF;

    SELECT max(definition_version) INTO previous_version
      FROM accounting.coa_account_definitions
     WHERE account_code=NEW.account_code;
    IF previous_version IS NULL AND NEW.definition_version<>1 THEN
        RAISE EXCEPTION 'First COA definition version must be 1.'
            USING ERRCODE='23514';
    ELSIF previous_version IS NOT NULL AND NEW.definition_version<>previous_version+1 THEN
        RAISE EXCEPTION 'COA definition version must advance exactly once; expected %, received %.',
            previous_version+1,NEW.definition_version USING ERRCODE='23514';
    END IF;

    IF NEW.account_status IS NULL OR NEW.account_status NOT IN
       ('UNRESOLVED','DRAFT','ACTIVE','INACTIVE','BLOCKED','RETIRED') THEN
        RAISE EXCEPTION 'Every new COA definition version requires an explicit supported account lifecycle status.'
            USING ERRCODE='23514';
    END IF;

    IF NEW.parent_account_code IS NOT NULL THEN
        IF NOT EXISTS (
            SELECT 1 FROM accounting.coa_account_registry
             WHERE account_code=NEW.parent_account_code AND record_kind='ACCOUNT'
        ) THEN
            RAISE EXCEPTION 'Parent must be a usable ACCOUNT identifier.'
                USING ERRCODE='23514';
        END IF;
        IF NOT EXISTS (
            SELECT 1 FROM accounting.coa_account_definitions
             WHERE account_code=NEW.parent_account_code
        ) THEN
            RAISE EXCEPTION 'Parent must have a definition before it can be referenced.'
                USING ERRCODE='23514';
        END IF;
        IF EXISTS (
            WITH RECURSIVE a(code,parent,path) AS (
                SELECT d.account_code,d.parent_account_code,ARRAY[d.account_code]::varchar[]
                  FROM (
                      SELECT x.account_code,x.parent_account_code
                        FROM accounting.coa_account_definitions x
                       WHERE x.account_code=NEW.parent_account_code
                       ORDER BY x.definition_version DESC LIMIT 1
                  ) d
                UNION ALL
                SELECT p.account_code,p.parent_account_code,a.path||p.account_code
                  FROM a
                  JOIN LATERAL (
                      SELECT x.account_code,x.parent_account_code
                        FROM accounting.coa_account_definitions x
                       WHERE x.account_code=a.parent
                       ORDER BY x.definition_version DESC LIMIT 1
                  ) p ON true
                 WHERE a.parent IS NOT NULL
            )
            SELECT 1 FROM a WHERE code=NEW.account_code
        ) THEN
            RAISE EXCEPTION 'COA parent relationship creates a cycle.'
                USING ERRCODE='23514';
        END IF;
    END IF;

    IF NEW.posting_eligibility<>'BLOCKED'
       OR NEW.postable IS TRUE
       OR NEW.direct_posting_allowed IS TRUE THEN
        RAISE EXCEPTION 'Migration 0039 cannot activate Posting.'
            USING ERRCODE='23514';
    END IF;

    RETURN NEW;
END;
$$;

-- PostgreSQL does not expand an existing SELECT * view when a new table column
-- is added. Recreate it explicitly so consumers see account_status.
CREATE OR REPLACE VIEW accounting.coa_current_account_definitions AS
    SELECT DISTINCT ON(account_code) *
      FROM accounting.coa_account_definitions
     ORDER BY account_code,definition_version DESC;


-- Every newly appended definition version must carry explicit lifecycle-status
-- source evidence in the same transaction. The deferred constraint permits
-- the definition insert and its lineage insert to be atomic in either order.
CREATE OR REPLACE FUNCTION accounting.coa_require_account_status_evidence()
RETURNS trigger
LANGUAGE plpgsql
SET search_path=pg_catalog
AS $$
BEGIN
    IF NEW.account_status IS NULL OR NOT EXISTS (
        SELECT 1
          FROM accounting.coa_account_definition_sources s
         WHERE s.account_code=NEW.account_code
           AND s.definition_version=NEW.definition_version
           AND s.attribute_name='account_status'
           AND s.source_value=to_jsonb(NEW.account_status)
    ) THEN
        RAISE EXCEPTION 'Every new COA definition version requires matching account_status source evidence.'
            USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS tr_coa_definition_account_status_evidence
    ON accounting.coa_account_definitions;
CREATE CONSTRAINT TRIGGER tr_coa_definition_account_status_evidence
AFTER INSERT ON accounting.coa_account_definitions
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW
EXECUTE FUNCTION accounting.coa_require_account_status_evidence();


INSERT INTO accounting.coa_decision_evidence
    (decision_ref,decision_version,evidence_status,source_ref,source_sha256,source_blob_sha,evidence_locator)
VALUES
    ('COA-STATUS-0039-RESERVATION',1,'SOURCE_REFERENCE',
     'docs/modules/accounting/MDG-ACC-COA-OPERATIONAL-STATUS-0039-RESERVATION-001_v0.1.md',
     NULL,'e9a9554cd1450ab6a29b498435951f93c59d880b',
     '§1-§5 — independent lifecycle status, 81-account status matrix, lineage and fail-closed implementation contract');

-- Assign lifecycle status only from the accepted Owner decisions. No inferred
-- ACTIVE status is introduced; all statuses remain separate from Posting gates.
INSERT INTO accounting.coa_account_definitions
    (account_code,definition_version,canonical_title_fa,canonical_title_en,parent_account_code,
     canonical_level,account_class,nature,normal_balance,postable,direct_posting_allowed,
     subledger_contract,tax_mode_constraint,effective_from,effective_to,
     canonical_status,release_scope,posting_eligibility,definition_reason,account_status)
SELECT d.account_code,2,d.canonical_title_fa,d.canonical_title_en,d.parent_account_code,
       d.canonical_level,d.account_class,d.nature,d.normal_balance,d.postable,d.direct_posting_allowed,
       d.subledger_contract,d.tax_mode_constraint,d.effective_from,d.effective_to,
       d.canonical_status,d.release_scope,'BLOCKED',
       'Migration 0039 adds independently versioned account lifecycle status; prior canonical fields and Posting blocks are preserved.',
       CASE
         WHEN d.account_code IN ('110602','110807','2102','2106','620201','6204','6205') THEN 'INACTIVE'
         WHEN d.account_code IN ('4201','4202','4203') THEN 'DRAFT'
         ELSE 'UNRESOLVED'
       END
  FROM accounting.coa_account_definitions d
 WHERE d.definition_version=1
 ORDER BY d.account_code;

-- One explicit lineage fact per account status; UNRESOLVED is an affirmative
-- evidence disposition, not a NULL or an inferred accounting attribute.
INSERT INTO accounting.coa_account_definition_sources
    (account_code,definition_version,attribute_name,source_kind,evidence_status,
     source_ref,source_version,source_locator,source_value,decision_ref,decision_version)
SELECT d.account_code,2,'account_status',
       CASE
         WHEN d.account_status='INACTIVE' THEN 'OWNER_DECISION'
         WHEN d.account_status='DRAFT' THEN 'OWNER_DECISION'
         ELSE 'CONTROLLED_WORKPAPER'
       END,
       CASE
         WHEN d.account_status='UNRESOLVED' THEN 'UNRESOLVED'
         ELSE 'OWNER_DECISION_REFERENCE'
       END,
       CASE
         WHEN d.account_status='INACTIVE' THEN 'OWN-7C-043'
         WHEN d.account_status='DRAFT' THEN 'COA-HEADERS-OWNER-DECISION-002'
         ELSE 'COA-STATUS-0039-RESERVATION'
       END,
       1,
       CASE
         WHEN d.account_status='INACTIVE' THEN '7C v0.4 §5 and §11.2 — owner-approved inactive disposition'
         WHEN d.account_status='DRAFT' THEN 'Owner decision addendum 002 §4 — 4201..4203 Draft'
         ELSE '0039 reservation §3 — no independent lifecycle approval; keep unresolved'
       END,
       to_jsonb(d.account_status),
       CASE WHEN d.account_status='INACTIVE' THEN 'OWN-7C-043'
            WHEN d.account_status='DRAFT' THEN 'COA-HEADERS-OWNER-DECISION-002'
            ELSE NULL END,
       CASE WHEN d.account_status IN ('INACTIVE','DRAFT') THEN 1 ELSE NULL END
  FROM accounting.coa_account_definitions d
 WHERE d.definition_version=2
 ORDER BY d.account_code;

INSERT INTO accounting.coa_account_decision_links
    (account_code,decision_ref,decision_version,link_basis)
SELECT account_code,
       CASE WHEN account_status='INACTIVE' THEN 'OWN-7C-043'
            ELSE 'COA-HEADERS-OWNER-DECISION-002' END,
       1,
       CASE WHEN account_status='INACTIVE'
            THEN 'Owner-approved inactive lifecycle status; Migration 0039.'
            ELSE 'Owner-approved Draft lifecycle status for temporary contra-revenue accounts; Migration 0039.'
       END
  FROM accounting.coa_account_definitions
 WHERE definition_version=2
   AND account_status IN ('INACTIVE','DRAFT')
ON CONFLICT (account_code,decision_ref,decision_version) DO NOTHING;

DO $verification$
DECLARE
    v_count integer;
BEGIN
    SELECT count(*) INTO v_count
      FROM accounting.coa_account_definitions
     WHERE definition_version=2;
    IF v_count<>81
       OR (SELECT count(*) FROM accounting.coa_account_definition_history WHERE definition_version=2)<>81
       OR (SELECT count(*) FROM accounting.coa_account_definition_sources WHERE definition_version=2 AND attribute_name='account_status')<>81
       OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=2 AND account_status='INACTIVE')<>7
       OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=2 AND account_status='DRAFT')<>3
       OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=2 AND account_status='UNRESOLVED')<>71
       OR EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE definition_version=2 AND account_status IN ('ACTIVE','BLOCKED','RETIRED'))
       OR EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE definition_version=2 AND posting_eligibility<>'BLOCKED')
       OR EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE definition_version=2 AND postable IS TRUE)
       OR EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE definition_version=2 AND direct_posting_allowed IS TRUE) THEN
        RAISE EXCEPTION 'Migration 0039 lifecycle status distribution, lineage, or Posting fail-closed verification failed.'
            USING ERRCODE='55000';
    END IF;
END;
$verification$;
