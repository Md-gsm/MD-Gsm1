-- Migration 0038: four owner-approved, non-postable COA headers only.
-- Depends on 0037. Accounting owns the records; WG-0 owns migration custody.
-- No canonical title/hierarchy/nature/effective date is inferred. Posting remains blocked.

DO $preflight$
DECLARE
    v_registry_count integer;
    v_account_count integer;
    v_prohibited_count integer;
    v_definition_count integer;
    v_history_count integer;
    v_source_count integer;
    v_event_count integer;
    v_disposition_count integer;
    v_parent_count integer;
    v_ordinal_check_count integer;
BEGIN
    IF to_regclass('accounting.coa_account_registry') IS NULL
       OR to_regclass('accounting.coa_account_definitions') IS NULL
       OR to_regclass('accounting.coa_account_definition_history') IS NULL
       OR to_regclass('accounting.coa_account_definition_sources') IS NULL
       OR to_regclass('accounting.coa_decision_evidence') IS NULL
       OR to_regclass('accounting.coa_account_decision_links') IS NULL
       OR to_regclass('accounting.coa_financial_events') IS NULL
       OR to_regclass('accounting.coa_event_account_dispositions') IS NULL
       OR to_regclass('accounting.coa_current_account_definitions') IS NULL THEN
        RAISE EXCEPTION 'Migration 0038 requires the complete Accounting COA 0037 schema.' USING ERRCODE='55000';
    END IF;

    SELECT count(*),
           count(*) FILTER (WHERE record_kind='ACCOUNT'),
           count(*) FILTER (WHERE record_kind='PROHIBITED_IDENTIFIER')
      INTO v_registry_count,v_account_count,v_prohibited_count
      FROM accounting.coa_account_registry;
    IF (v_registry_count,v_account_count,v_prohibited_count) IS DISTINCT FROM (78,77,1)
       OR (SELECT min(registry_ordinal) FROM accounting.coa_account_registry) <> 1
       OR (SELECT max(registry_ordinal) FROM accounting.coa_account_registry) <> 78 THEN
        RAISE EXCEPTION 'Migration 0038 baseline mismatch: expected 78 identifiers (77 ACCOUNT + prohibited 110809), ordinals 1..78.' USING ERRCODE='55000';
    END IF;

    SELECT count(*) INTO v_definition_count
      FROM accounting.coa_account_definitions
     WHERE definition_version=1;
    SELECT count(*) INTO v_history_count
      FROM accounting.coa_account_definition_history;
    SELECT count(*) INTO v_source_count
      FROM accounting.coa_account_definition_sources;
    SELECT count(*) INTO v_event_count
      FROM accounting.coa_financial_events;
    SELECT count(*) INTO v_disposition_count
      FROM accounting.coa_event_account_dispositions;
    SELECT count(*) INTO v_parent_count
      FROM accounting.coa_account_definitions
     WHERE definition_version=1 AND parent_account_code IS NOT NULL;

    IF v_definition_count <> 77 OR v_history_count <> 77 OR v_source_count <> 234
       OR v_event_count <> 39 OR v_disposition_count <> 30 OR v_parent_count <> 3 THEN
        RAISE EXCEPTION 'Migration 0038 refuses an unexpected 0037 baseline (definitions %, history %, sources %, events %, dispositions %, parent links %).',
            v_definition_count,v_history_count,v_source_count,v_event_count,v_disposition_count,v_parent_count
            USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM accounting.coa_account_registry
         WHERE account_code IN ('1104','1106','1107','1108')
    ) OR EXISTS (
        SELECT 1
          FROM accounting.coa_account_registry
         WHERE account_id IN (
            '606e74f1-3d2c-5f5a-8cf4-d07ab46317e4'::uuid,
            '1253be54-00b4-52d1-8b37-ca3263ed1e6a'::uuid,
            'ea0b68ca-ccfe-5c0f-921d-1198120fb502'::uuid,
            'cda24116-7827-5ef7-9279-60a50c6f58eb'::uuid
         )
    ) THEN
        RAISE EXCEPTION 'A reserved Migration 0038 AccountCode or AccountId is already present.' USING ERRCODE='23505';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM accounting.coa_decision_evidence
         WHERE decision_ref IN ('COA-HEADERS-OWNER-DECISION-002','COA-HEADERS-0038-RESERVATION')
    ) THEN
        RAISE EXCEPTION 'Migration 0038 evidence key already exists; refusing ambiguous replay.' USING ERRCODE='23505';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM accounting.coa_account_registry
         WHERE account_code='110809'
           AND (record_kind<>'PROHIBITED_IDENTIFIER' OR account_id IS NOT NULL)
    ) OR EXISTS (
        SELECT 1 FROM accounting.coa_account_definitions WHERE account_code='110809'
    ) THEN
        RAISE EXCEPTION 'Migration 0038 requires 110809 to remain prohibited and undefined.' USING ERRCODE='55000';
    END IF;

    SELECT count(*)
      INTO v_ordinal_check_count
      FROM pg_constraint c
     WHERE c.conrelid='accounting.coa_account_registry'::regclass
       AND c.contype='c'
       AND c.conname='coa_account_registry_registry_ordinal_check'
       AND pg_get_constraintdef(c.oid) LIKE '%registry_ordinal >= 1%'
       AND pg_get_constraintdef(c.oid) LIKE '%registry_ordinal <= 78%';

    IF v_ordinal_check_count <> 1 OR (
        SELECT count(*)
          FROM pg_constraint c
         WHERE c.conrelid='accounting.coa_account_registry'::regclass
           AND c.contype='c'
           AND pg_get_constraintdef(c.oid) LIKE '%registry_ordinal%'
    ) <> 1 THEN
        RAISE EXCEPTION 'Migration 0038 cannot prove the exact existing registry ordinal constraint; no schema alteration performed.' USING ERRCODE='55000';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM pg_trigger
         WHERE tgrelid='accounting.coa_account_definitions'::regclass
           AND tgname='tr_coa_definition_insert_guard' AND NOT tgisinternal AND tgenabled<>'D'
    ) OR NOT EXISTS (
        SELECT 1 FROM pg_trigger
         WHERE tgrelid='accounting.coa_account_definitions'::regclass
           AND tgname='tr_coa_definition_history' AND NOT tgisinternal AND tgenabled<>'D'
    ) OR NOT EXISTS (
        SELECT 1 FROM pg_trigger
         WHERE tgrelid='accounting.coa_account_definition_history'::regclass
           AND tgname='tr_coa_history_insert_guard' AND NOT tgisinternal AND tgenabled<>'D'
    ) THEN
        RAISE EXCEPTION 'Migration 0038 requires the 0037 definition/version/history guards to remain enabled.' USING ERRCODE='55000';
    END IF;
END;
$preflight$;

-- Replace only the original 1..78 ordinal boundary; preserve the unique constraint.
ALTER TABLE accounting.coa_account_registry
    DROP CONSTRAINT coa_account_registry_registry_ordinal_check;
ALTER TABLE accounting.coa_account_registry
    ADD CONSTRAINT ck_coa_account_registry_ordinal_1_82
    CHECK (registry_ordinal BETWEEN 1 AND 82);

INSERT INTO accounting.coa_decision_evidence
    (decision_ref,decision_version,evidence_status,source_ref,source_sha256,source_blob_sha,evidence_locator)
VALUES
    ('COA-HEADERS-OWNER-DECISION-002',1,'OWNER_DECISION_RECORDED',
     'docs/modules/accounting/MDG-ACC-COA-STAGE1-OWNER-DECISIONS-002_v0.1.md',
     '1e71b55daa338e6d60a6f007b59f6294bcdd7baf8fc55302986db20e53ad9bc9',
     '5cff17a049894687faecc6e8a4ea3866840a93bf',
     '§2 (approved non-postable headers); §3 (postable=false; direct_posting_allowed=false; no Posting Release)'),
    ('COA-HEADERS-0038-RESERVATION',1,'SOURCE_REFERENCE',
     'docs/modules/accounting/MDG-ACC-COA-HEADERS-0038-RESERVATION-001_v0.1.md',
     '7ed3bc216c88751941a7f231b11b7e1b7820b91dd86ac823b3812c458514bb8d',
     '9be24da9c5d15831471edc5c3c09fcd56ef8464f',
     '§1-§3 (four AccountCode, UUIDv5 AccountId and ordinal assignments; bounded definition contract)');

INSERT INTO accounting.coa_account_registry
    (account_code,account_id,record_kind,registry_ordinal,owner_disposition,release_scope,source_ref,source_version,source_locator)
VALUES
    ('1104','606e74f1-3d2c-5f5a-8cf4-d07ab46317e4','ACCOUNT',79,'DESIGN_ONLY','UNASSIGNED',
     'COA-HEADERS-OWNER-DECISION-002',1,'§2 — non-postable header approved'),
    ('1106','1253be54-00b4-52d1-8b37-ca3263ed1e6a','ACCOUNT',80,'DESIGN_ONLY','UNASSIGNED',
     'COA-HEADERS-OWNER-DECISION-002',1,'§2 — non-postable header approved'),
    ('1107','ea0b68ca-ccfe-5c0f-921d-1198120fb502','ACCOUNT',81,'DESIGN_ONLY','UNASSIGNED',
     'COA-HEADERS-OWNER-DECISION-002',1,'§2 — non-postable header approved'),
    ('1108','cda24116-7827-5ef7-9279-60a50c6f58eb','ACCOUNT',82,'DESIGN_ONLY','UNASSIGNED',
     'COA-HEADERS-OWNER-DECISION-002',1,'§2 — non-postable header approved');

-- Canonical title, parent, level, class, Nature, NormalBalance, dates and contracts
-- intentionally remain NULL. No Parent/Level or naming inference is performed.
INSERT INTO accounting.coa_account_definitions
    (account_code,definition_version,canonical_title_fa,canonical_title_en,parent_account_code,
     canonical_level,account_class,nature,normal_balance,postable,direct_posting_allowed,
     subledger_contract,tax_mode_constraint,effective_from,effective_to,
     canonical_status,release_scope,posting_eligibility,definition_reason)
VALUES
    ('1104',1,NULL,NULL,NULL,NULL,NULL,NULL,NULL,FALSE,FALSE,NULL,NULL,NULL,NULL,
     'DESIGN_ONLY','UNASSIGNED','BLOCKED','Owner-approved header identity only; canonical attributes are unresolved and Posting is not authorized.'),
    ('1106',1,NULL,NULL,NULL,NULL,NULL,NULL,NULL,FALSE,FALSE,NULL,NULL,NULL,NULL,
     'DESIGN_ONLY','UNASSIGNED','BLOCKED','Owner-approved header identity only; canonical attributes are unresolved and Posting is not authorized.'),
    ('1107',1,NULL,NULL,NULL,NULL,NULL,NULL,NULL,FALSE,FALSE,NULL,NULL,NULL,NULL,
     'DESIGN_ONLY','UNASSIGNED','BLOCKED','Owner-approved header identity only; canonical attributes are unresolved and Posting is not authorized.'),
    ('1108',1,NULL,NULL,NULL,NULL,NULL,NULL,NULL,FALSE,FALSE,NULL,NULL,NULL,NULL,
     'DESIGN_ONLY','UNASSIGNED','BLOCKED','Owner-approved header identity only; canonical attributes are unresolved and Posting is not authorized.');

-- Source lineage for the stable ID/ordinal and the six owner-approved disposition
-- attributes. No unresolved canonical attribute is represented as an approved value.
INSERT INTO accounting.coa_account_definition_sources
    (account_code,definition_version,attribute_name,source_kind,evidence_status,
     source_ref,source_version,source_locator,source_value)
SELECT h.account_code,1,v.attribute_name,'SOURCE_REGISTER','SOURCE_SNAPSHOT',
       'COA-HEADERS-0038-RESERVATION',1,
       '§1 — reserved AccountId/ordinal row',
       v.source_value
  FROM (VALUES
        ('1104'::varchar,'606e74f1-3d2c-5f5a-8cf4-d07ab46317e4'::text,79),
        ('1106'::varchar,'1253be54-00b4-52d1-8b37-ca3263ed1e6a'::text,80),
        ('1107'::varchar,'ea0b68ca-ccfe-5c0f-921d-1198120fb502'::text,81),
        ('1108'::varchar,'cda24116-7827-5ef7-9279-60a50c6f58eb'::text,82)
       ) h(account_code,account_id,registry_ordinal)
 CROSS JOIN LATERAL (
        VALUES ('account_id',to_jsonb(h.account_id)),
               ('registry_ordinal',to_jsonb(h.registry_ordinal))
 ) v(attribute_name,source_value);

INSERT INTO accounting.coa_account_definition_sources
    (account_code,definition_version,attribute_name,source_kind,evidence_status,
     source_ref,source_version,source_locator,source_value,decision_ref,decision_version)
SELECT h.account_code,1,v.attribute_name,'OWNER_DECISION','OWNER_DECISION_REFERENCE',
       'COA-HEADERS-OWNER-DECISION-002',1,'§2-§3 — approved disposition and non-postable guard',
       v.source_value,'COA-HEADERS-OWNER-DECISION-002',1
  FROM (VALUES ('1104'::varchar),('1106'::varchar),('1107'::varchar),('1108'::varchar)) h(account_code)
 CROSS JOIN LATERAL (
        VALUES ('owner_disposition',to_jsonb('DESIGN_ONLY'::text)),
               ('release_scope',to_jsonb('UNASSIGNED'::text)),
               ('canonical_status',to_jsonb('DESIGN_ONLY'::text)),
               ('posting_eligibility',to_jsonb('BLOCKED'::text)),
               ('postable',to_jsonb(FALSE)),
               ('direct_posting_allowed',to_jsonb(FALSE))
 ) v(attribute_name,source_value);

INSERT INTO accounting.coa_account_decision_links
    (account_code,decision_ref,decision_version,link_basis)
VALUES
    ('1104','COA-HEADERS-OWNER-DECISION-002',1,'Owner-approved non-postable header; §2-§3.'),
    ('1106','COA-HEADERS-OWNER-DECISION-002',1,'Owner-approved non-postable header; §2-§3.'),
    ('1107','COA-HEADERS-OWNER-DECISION-002',1,'Owner-approved non-postable header; §2-§3.'),
    ('1108','COA-HEADERS-OWNER-DECISION-002',1,'Owner-approved non-postable header; §2-§3.');

COMMENT ON TABLE accounting.coa_account_registry IS
    '82 identifiers: 81 UUIDv5 accounts and prohibited 110809; source values remain snapshots.';
COMMENT ON TABLE accounting.coa_account_definitions IS
    'Append-only canonical definitions; unresolved fields stay NULL and all Posting remains blocked.';
