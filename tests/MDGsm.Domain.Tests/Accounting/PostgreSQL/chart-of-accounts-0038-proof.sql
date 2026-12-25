-- PostgreSQL 18 disposable proof for Accounting Migration 0038.
-- The caller must verify MDGSM_DISPOSABLE_TEST_DB before invoking this file.
BEGIN;

DO $proof$
DECLARE
    v_count integer;
    v_account_count integer;
    v_prohibited_count integer;
    v_parent_count integer;
    v_history_count integer;
    v_source_count integer;
    v_constraint_count integer;
    v_constraint_definition text;
BEGIN
    SELECT count(*),
           count(*) FILTER (WHERE record_kind='ACCOUNT'),
           count(*) FILTER (WHERE record_kind='PROHIBITED_IDENTIFIER')
      INTO v_count,v_account_count,v_prohibited_count
      FROM accounting.coa_account_registry;
    IF (v_count,v_account_count,v_prohibited_count) IS DISTINCT FROM (82,81,1) THEN
        RAISE EXCEPTION '0038 expected 82 identifiers = 81 ACCOUNT + 1 prohibited; found % / % / %',
            v_count,v_account_count,v_prohibited_count;
    END IF;

    IF (SELECT count(*) FROM accounting.coa_account_registry WHERE registry_ordinal BETWEEN 1 AND 78) <> 78
       OR (SELECT min(registry_ordinal) FROM accounting.coa_account_registry) <> 1
       OR (SELECT max(registry_ordinal) FROM accounting.coa_account_registry) <> 82 THEN
        RAISE EXCEPTION '0037 registry ordinals 1..78 must be preserved and 0038 must extend through 82.';
    END IF;

    IF (SELECT account_id::text FROM accounting.coa_account_registry WHERE account_code='1101')
       <> '0f4545be-d9f1-5541-9104-ba8cde58eefc' THEN
        RAISE EXCEPTION 'Existing deterministic AccountId 1101 changed.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM (VALUES
            ('1104','606e74f1-3d2c-5f5a-8cf4-d07ab46317e4',79),
            ('1106','1253be54-00b4-52d1-8b37-ca3263ed1e6a',80),
            ('1107','ea0b68ca-ccfe-5c0f-921d-1198120fb502',81),
            ('1108','cda24116-7827-5ef7-9279-60a50c6f58eb',82)
          ) AS expected(code,id,ordinal)
          LEFT JOIN accounting.coa_account_registry actual
            ON actual.account_code=expected.code
           AND actual.account_id=expected.id::uuid
           AND actual.registry_ordinal=expected.ordinal
           AND actual.record_kind='ACCOUNT'
           AND actual.owner_disposition='DESIGN_ONLY'
           AND actual.release_scope='UNASSIGNED'
         WHERE actual.account_code IS NULL
    ) THEN RAISE EXCEPTION 'The four approved header IDs, UUIDv5 values, ordinals or dispositions differ from the reservation.'; END IF;

    IF EXISTS (
        SELECT 1
          FROM accounting.coa_account_registry
         WHERE account_code IN ('1104','1106','1107','1108')
           AND (account_id IS NULL OR substring(account_id::text,15,1)<>'5'
                OR substring(account_id::text,20,1) NOT IN ('8','9','a','b'))
    ) THEN RAISE EXCEPTION 'A new header AccountId is not RFC 4122 UUIDv5.'; END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.coa_account_registry
         WHERE account_code='110809'
           AND (record_kind<>'PROHIBITED_IDENTIFIER' OR account_id IS NOT NULL)
    ) OR EXISTS (
        SELECT 1 FROM accounting.coa_account_definitions WHERE account_code='110809'
    ) THEN RAISE EXCEPTION '110809 must remain prohibited and undefined.'; END IF;

    IF (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=1) <> 81 THEN
        RAISE EXCEPTION 'Expected 81 initial account definitions after Migration 0038.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM (VALUES ('1104'),('1106'),('1107'),('1108')) expected(code)
          LEFT JOIN accounting.coa_account_definitions d
            ON d.account_code=expected.code AND d.definition_version=1
         WHERE d.account_code IS NULL
            OR d.canonical_title_fa IS NOT NULL
            OR d.canonical_title_en IS NOT NULL
            OR d.parent_account_code IS NOT NULL
            OR d.canonical_level IS NOT NULL
            OR d.account_class IS NOT NULL
            OR d.nature IS NOT NULL
            OR d.normal_balance IS NOT NULL
            OR d.postable IS DISTINCT FROM FALSE
            OR d.direct_posting_allowed IS DISTINCT FROM FALSE
            OR d.subledger_contract IS NOT NULL
            OR d.tax_mode_constraint IS NOT NULL
            OR d.effective_from IS NOT NULL
            OR d.effective_to IS NOT NULL
            OR d.canonical_status<>'DESIGN_ONLY'
            OR d.release_scope<>'UNASSIGNED'
            OR d.posting_eligibility<>'BLOCKED'
    ) THEN RAISE EXCEPTION 'A 0038 header definition is not fail-closed or contains an inferred canonical attribute.'; END IF;

    IF EXISTS (
        SELECT 1
          FROM accounting.coa_current_account_definitions
         WHERE account_code IN ('1104','1106','1107','1108')
           AND (canonical_status<>'DESIGN_ONLY' OR release_scope<>'UNASSIGNED'
                OR posting_eligibility<>'BLOCKED' OR postable IS DISTINCT FROM FALSE
                OR direct_posting_allowed IS DISTINCT FROM FALSE)
    ) OR (SELECT count(*) FROM accounting.coa_current_account_definitions
           WHERE account_code IN ('1104','1106','1107','1108')) <> 4 THEN
        RAISE EXCEPTION 'The current-definition view does not expose all four blocked headers.';
    END IF;

    SELECT count(*) INTO v_history_count
      FROM accounting.coa_account_definition_history
     WHERE account_code IN ('1104','1106','1107','1108') AND definition_version=1;
    IF v_history_count <> 4 OR EXISTS (
        SELECT 1
          FROM accounting.coa_account_definitions d
          LEFT JOIN accounting.coa_account_definition_history h
            USING (account_code,definition_version)
         WHERE d.account_code IN ('1104','1106','1107','1108')
           AND h.definition_snapshot IS DISTINCT FROM (to_jsonb(d) - CASE WHEN d.definition_version<3 THEN ARRAY['dimensions','recognition_rule']::text[] ELSE ARRAY[]::text[] END - CASE WHEN d.definition_version=1 THEN ARRAY['account_status']::text[] ELSE ARRAY[]::text[] END)
    ) THEN RAISE EXCEPTION 'Each new definition must have an exact immutable history snapshot.'; END IF;

    SELECT count(*) INTO v_source_count
      FROM accounting.coa_account_definition_sources
     WHERE account_code IN ('1104','1106','1107','1108') AND definition_version=1;
    IF v_source_count <> 32 THEN RAISE EXCEPTION 'Expected 32 source-lineage facts for four new headers; found %.',v_source_count; END IF;
    IF EXISTS (
        SELECT 1
          FROM (VALUES
            ('1104','606e74f1-3d2c-5f5a-8cf4-d07ab46317e4',79),
            ('1106','1253be54-00b4-52d1-8b37-ca3263ed1e6a',80),
            ('1107','ea0b68ca-ccfe-5c0f-921d-1198120fb502',81),
            ('1108','cda24116-7827-5ef7-9279-60a50c6f58eb',82)
          ) expected(code,id,ordinal)
         WHERE NOT EXISTS (
             SELECT 1 FROM accounting.coa_account_definition_sources src
              WHERE src.account_code=expected.code AND src.definition_version=1
                AND src.attribute_name='account_id'
                AND src.source_ref='COA-HEADERS-0038-RESERVATION'
                AND src.source_value=to_jsonb(expected.id::text)
         )
            OR NOT EXISTS (
             SELECT 1 FROM accounting.coa_account_definition_sources src
              WHERE src.account_code=expected.code AND src.definition_version=1
                AND src.attribute_name='registry_ordinal'
                AND src.source_ref='COA-HEADERS-0038-RESERVATION'
                AND src.source_value=to_jsonb(expected.ordinal)
         )
            OR NOT EXISTS (
             SELECT 1 FROM accounting.coa_account_definition_sources src
              WHERE src.account_code=expected.code AND src.definition_version=1
                AND src.attribute_name='postable'
                AND src.source_ref='COA-HEADERS-OWNER-DECISION-002'
                AND src.source_value='false'::jsonb
                AND src.evidence_status='OWNER_DECISION_REFERENCE'
         )
            OR NOT EXISTS (
             SELECT 1 FROM accounting.coa_account_definition_sources src
              WHERE src.account_code=expected.code AND src.definition_version=1
                AND src.attribute_name='direct_posting_allowed'
                AND src.source_ref='COA-HEADERS-OWNER-DECISION-002'
                AND src.source_value='false'::jsonb
                AND src.evidence_status='OWNER_DECISION_REFERENCE'
         )
    ) OR EXISTS (
        SELECT account_code
          FROM accounting.coa_account_definition_sources
         WHERE account_code IN ('1104','1106','1107','1108') AND definition_version=1
         GROUP BY account_code
        HAVING count(*)<>8
    ) THEN
        RAISE EXCEPTION 'Header definition source lineage does not bind the exact reserved IDs/ordinals and Owner posting prohibitions.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_account_decision_links
         WHERE account_code IN ('1104','1106','1107','1108')
           AND decision_ref='COA-HEADERS-OWNER-DECISION-002' AND decision_version=1) <> 4
       OR (SELECT count(*) FROM accounting.coa_decision_evidence
            WHERE decision_ref IN ('COA-HEADERS-OWNER-DECISION-002','COA-HEADERS-0038-RESERVATION')) <> 2 THEN
        RAISE EXCEPTION 'Owner decision/reservation evidence or account decision links are incomplete.';
    END IF;

    SELECT count(*) INTO v_parent_count
      FROM accounting.coa_account_definitions
     WHERE definition_version=1 AND parent_account_code IS NOT NULL;
    IF v_parent_count <> 3 OR EXISTS (
        SELECT 1
          FROM (VALUES ('110302','1103'),('610801','6108'),('620201','6202')) expected(child,parent)
          LEFT JOIN accounting.coa_account_definitions d
            ON d.account_code=expected.child
           AND d.definition_version=1
           AND d.parent_account_code=expected.parent
         WHERE d.account_code IS NULL
    ) OR EXISTS (
        SELECT 1 FROM accounting.coa_account_definitions
         WHERE account_code IN ('1104','1106','1107','1108') AND parent_account_code IS NOT NULL
    ) THEN RAISE EXCEPTION 'Migration 0038 must not infer or add parent links.'; END IF;

    IF (SELECT count(*) FROM accounting.coa_financial_events) <> 39
       OR (SELECT count(*) FROM accounting.coa_event_account_dispositions) <> 30
       OR EXISTS (SELECT 1 FROM accounting.coa_financial_events WHERE disposition NOT IN ('POSTING_BLOCKED','SCOPE_BLOCKED_R1'))
       OR EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE postable IS TRUE OR direct_posting_allowed IS TRUE OR posting_eligibility<>'BLOCKED') THEN
        RAISE EXCEPTION 'Migration 0038 must not change FE dispositions or enable Posting.';
    END IF;

    SELECT count(*), max(pg_get_constraintdef(oid))
      INTO v_constraint_count,v_constraint_definition
      FROM pg_constraint
     WHERE conrelid='accounting.coa_account_registry'::regclass
       AND contype='c'
       AND conname='ck_coa_account_registry_ordinal_1_82';
    IF v_constraint_count <> 1
       OR v_constraint_definition NOT LIKE '%registry_ordinal >= 1%'
       OR v_constraint_definition NOT LIKE '%registry_ordinal <= 82%'
       OR NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid='accounting.coa_account_registry'::regclass AND conname='ck_coa_account_registry_ordinal_1_82' AND convalidated) THEN
        RAISE EXCEPTION 'Registry ordinal constraint is not the expected validated 1..82 bound.';
    END IF;

    -- Exercise the three independent unique keys. For the first two probes only,
    -- widen the CHECK inside a subtransaction so ordinal 83 is valid and cannot
    -- mask a duplicate code/AccountId failure; the expected exception rolls DDL back.
    BEGIN
        ALTER TABLE accounting.coa_account_registry DROP CONSTRAINT ck_coa_account_registry_ordinal_1_82;
        ALTER TABLE accounting.coa_account_registry
            ADD CONSTRAINT ck_coa_account_registry_ordinal_probe CHECK (registry_ordinal BETWEEN 1 AND 83);
        INSERT INTO accounting.coa_account_registry
            (account_code,account_id,record_kind,registry_ordinal,owner_disposition,release_scope,source_ref,source_version,source_locator)
        VALUES ('1104','01020304-0506-4708-890a-0b0c0d0e0f10','ACCOUNT',83,'DESIGN_ONLY','UNASSIGNED',
                'COA-HEADERS-OWNER-DECISION-002',1,'duplicate code proof');
        RAISE EXCEPTION 'Duplicate account code was unexpectedly accepted.' USING ERRCODE='P0001';
    EXCEPTION WHEN unique_violation THEN NULL;
    END;
    BEGIN
        ALTER TABLE accounting.coa_account_registry DROP CONSTRAINT ck_coa_account_registry_ordinal_1_82;
        ALTER TABLE accounting.coa_account_registry
            ADD CONSTRAINT ck_coa_account_registry_ordinal_probe CHECK (registry_ordinal BETWEEN 1 AND 83);
        INSERT INTO accounting.coa_account_registry
            (account_code,account_id,record_kind,registry_ordinal,owner_disposition,release_scope,source_ref,source_version,source_locator)
        VALUES ('1198','606e74f1-3d2c-5f5a-8cf4-d07ab46317e4','ACCOUNT',83,'DESIGN_ONLY','UNASSIGNED',
                'COA-HEADERS-OWNER-DECISION-002',1,'duplicate AccountId proof');
        RAISE EXCEPTION 'Duplicate AccountId was unexpectedly accepted.' USING ERRCODE='P0001';
    EXCEPTION WHEN unique_violation THEN NULL;
    END;
    BEGIN
        INSERT INTO accounting.coa_account_registry
            (account_code,account_id,record_kind,registry_ordinal,owner_disposition,release_scope,source_ref,source_version,source_locator)
        VALUES ('1199','a36e9f51-e090-4c16-b9f2-4c949cbb44ae','ACCOUNT',82,'DESIGN_ONLY','UNASSIGNED',
                'COA-HEADERS-OWNER-DECISION-002',1,'duplicate ordinal proof');
        RAISE EXCEPTION 'Duplicate registry ordinal was unexpectedly accepted.' USING ERRCODE='P0001';
    EXCEPTION WHEN unique_violation THEN NULL;
    END;

    BEGIN
        UPDATE accounting.coa_account_registry
           SET owner_disposition='UNRESOLVED'
         WHERE account_code='1104';
        RAISE EXCEPTION 'Registry mutation was unexpectedly accepted.' USING ERRCODE='P0001';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;

    -- An identical trigger-written history snapshot is a no-op; conflicting content is rejected.
    INSERT INTO accounting.coa_account_definition_history(account_code,definition_version,definition_snapshot)
    SELECT account_code,definition_version,definition_snapshot
      FROM accounting.coa_account_definition_history
     WHERE account_code='1104' AND definition_version=1;
    BEGIN
        INSERT INTO accounting.coa_account_definition_history(account_code,definition_version,definition_snapshot)
        VALUES ('1104',1,'{}'::jsonb);
        RAISE EXCEPTION 'Conflicting history snapshot was unexpectedly accepted.' USING ERRCODE='P0001';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;

    -- DDL and data changes in a failed migration subtransaction must roll back together.
    BEGIN
        ALTER TABLE accounting.coa_account_registry DROP CONSTRAINT ck_coa_account_registry_ordinal_1_82;
        ALTER TABLE accounting.coa_account_registry
            ADD CONSTRAINT ck_coa_account_registry_ordinal_rollback_probe CHECK (registry_ordinal BETWEEN 1 AND 83);
        INSERT INTO accounting.coa_decision_evidence
            (decision_ref,decision_version,evidence_status,source_ref,evidence_locator)
        VALUES ('ROLLBACK-0038-PROBE',1,'SOURCE_REFERENCE','rollback-probe','disposable rollback only');
        RAISE EXCEPTION 'Intentional rollback boundary.' USING ERRCODE='P0001';
    EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
    END;

    IF EXISTS (SELECT 1 FROM accounting.coa_decision_evidence WHERE decision_ref='ROLLBACK-0038-PROBE')
       OR EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid='accounting.coa_account_registry'::regclass AND conname='ck_coa_account_registry_ordinal_rollback_probe')
       OR NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid='accounting.coa_account_registry'::regclass AND conname='ck_coa_account_registry_ordinal_1_82') THEN
        RAISE EXCEPTION 'Failed DDL/data subtransaction did not roll back atomically.';
    END IF;
END;
$proof$;

ROLLBACK;
