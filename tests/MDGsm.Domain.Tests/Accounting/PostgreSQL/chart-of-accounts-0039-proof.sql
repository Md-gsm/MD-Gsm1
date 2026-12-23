-- PostgreSQL 18 disposable proof for Accounting Migration 0039.
-- The caller must verify the database marker and exact migration checksum.
BEGIN;

DO $proof$
DECLARE
    v_status_count integer;
    v_history_count integer;
    v_source_count integer;
    v_decision_link_count integer;
    v_account_count integer;
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema='accounting'
           AND table_name='coa_account_definitions'
           AND column_name='account_status'
           AND data_type='text'
    ) THEN
        RAISE EXCEPTION 'Migration 0039 did not add the independent account_status field.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema='accounting'
           AND table_name='coa_current_account_definitions'
           AND column_name='account_status'
    ) THEN
        RAISE EXCEPTION 'The current account definition view does not expose account_status.';
    END IF;

    SELECT count(*) INTO v_account_count
      FROM accounting.coa_account_registry
     WHERE record_kind='ACCOUNT';
    IF v_account_count<>81
       OR (SELECT count(*) FROM accounting.coa_account_registry)<>82
       OR EXISTS (
           SELECT 1 FROM accounting.coa_account_registry
            WHERE account_code='110809'
              AND (record_kind<>'PROHIBITED_IDENTIFIER' OR account_id IS NOT NULL)
       ) THEN
        RAISE EXCEPTION 'Migration 0039 changed the 0037/0038 identifier registry or the 110809 prohibition.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=1)<>81
       OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=2)<>81
       OR (SELECT count(*) FROM accounting.coa_account_definitions)<>162 THEN
        RAISE EXCEPTION 'Migration 0039 must retain all 81 v1 definitions and append exactly 81 v2 definitions.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_account_definition_history WHERE definition_version=1)<>81
       OR (SELECT count(*) FROM accounting.coa_account_definition_history WHERE definition_version=2)<>81
       OR (SELECT count(*) FROM accounting.coa_account_definition_history)<>162 THEN
        RAISE EXCEPTION 'Migration 0039 must preserve all immutable v1 history and record exactly 81 v2 snapshots.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_current_account_definitions)<>81
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_definitions
            WHERE definition_version<>2 OR account_status IS NULL
       ) THEN
        RAISE EXCEPTION 'The current definition view must expose all 81 lifecycle-status version-2 rows.';
    END IF;

    SELECT count(*) INTO v_status_count
      FROM accounting.coa_account_definitions
     WHERE definition_version=2 AND account_status='INACTIVE';
    IF v_status_count<>7
       OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=2 AND account_status='DRAFT')<>3
       OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=2 AND account_status='UNRESOLVED')<>71
       OR EXISTS (
           SELECT 1 FROM accounting.coa_account_definitions
            WHERE definition_version=2 AND account_status IN ('ACTIVE','BLOCKED','RETIRED')
       ) THEN
        RAISE EXCEPTION 'Lifecycle status distribution must be 7 INACTIVE + 3 DRAFT + 71 UNRESOLVED and no ACTIVE/BLOCKED/RETIRED.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM (VALUES
            ('110602','INACTIVE'),('110807','INACTIVE'),('2102','INACTIVE'),
            ('2106','INACTIVE'),('620201','INACTIVE'),('6204','INACTIVE'),('6205','INACTIVE'),
            ('4201','DRAFT'),('4202','DRAFT'),('4203','DRAFT')
          ) expected(code,status)
          LEFT JOIN accounting.coa_account_definitions d
            ON d.account_code=expected.code AND d.definition_version=2
         WHERE d.account_status IS DISTINCT FROM expected.status
    ) THEN
        RAISE EXCEPTION 'Owner-approved inactive or Draft account lifecycle status was not applied to the exact code.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.coa_account_definitions
         WHERE definition_version=2
           AND (posting_eligibility<>'BLOCKED' OR postable IS TRUE OR direct_posting_allowed IS TRUE)
    ) THEN
        RAISE EXCEPTION 'Migration 0039 must not enable any automated or direct Posting.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM accounting.coa_account_definitions v1
          JOIN accounting.coa_account_definitions v2 USING (account_code)
         WHERE v1.definition_version=1 AND v2.definition_version=2
           AND (to_jsonb(v1)-ARRAY['account_status','definition_version','created_at_utc','definition_reason']::text[])
               IS DISTINCT FROM
               (to_jsonb(v2)-ARRAY['account_status','definition_version','created_at_utc','definition_reason']::text[])
    ) THEN
        RAISE EXCEPTION 'Migration 0039 changed canonical v1 fields instead of creating a status-only definition version.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM accounting.coa_account_definitions d
          JOIN accounting.coa_account_definition_history h USING(account_code,definition_version)
         WHERE d.definition_version=1
           AND h.definition_snapshot IS DISTINCT FROM (to_jsonb(d)-'account_status')
    ) OR EXISTS (
        SELECT 1
          FROM accounting.coa_account_definitions d
          JOIN accounting.coa_account_definition_history h USING(account_code,definition_version)
         WHERE d.definition_version=2
           AND h.definition_snapshot IS DISTINCT FROM to_jsonb(d)
    ) THEN
        RAISE EXCEPTION 'Versioned history snapshots do not exactly preserve v1 and v2 definition states.';
    END IF;

    SELECT count(*) INTO v_source_count
      FROM accounting.coa_account_definition_sources
     WHERE definition_version=2 AND attribute_name='account_status';
    IF v_source_count<>81 THEN
        RAISE EXCEPTION 'Each v2 account must have one account_status lineage fact; found %.',v_source_count;
    END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.coa_account_definitions d
         WHERE d.definition_version=2
           AND NOT EXISTS (
               SELECT 1 FROM accounting.coa_account_definition_sources s
                WHERE s.account_code=d.account_code
                  AND s.definition_version=2
                  AND s.attribute_name='account_status'
                  AND s.source_value=to_jsonb(d.account_status)
                  AND (
                    (d.account_status='INACTIVE' AND s.source_ref='OWN-7C-043'
                        AND s.evidence_status='OWNER_DECISION_REFERENCE'
                        AND s.decision_ref='OWN-7C-043')
                    OR
                    (d.account_status='DRAFT' AND s.source_ref='COA-HEADERS-OWNER-DECISION-002'
                        AND s.evidence_status='OWNER_DECISION_REFERENCE'
                        AND s.decision_ref='COA-HEADERS-OWNER-DECISION-002')
                    OR
                    (d.account_status='UNRESOLVED' AND s.source_ref='COA-STATUS-0039-RESERVATION'
                        AND s.evidence_status='UNRESOLVED' AND s.decision_ref IS NULL)
                  )
           )
    ) THEN
        RAISE EXCEPTION 'Lifecycle account_status evidence is missing, mismatched or falsely labeled as approved.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_decision_evidence
         WHERE decision_ref='COA-STATUS-0039-RESERVATION' AND decision_version=1
           AND evidence_status='SOURCE_REFERENCE')<>1 THEN
        RAISE EXCEPTION 'Migration 0039 reservation source evidence is missing.';
    END IF;

    SELECT count(*) INTO v_decision_link_count
      FROM accounting.coa_account_decision_links
     WHERE (decision_ref='OWN-7C-043' AND account_code IN ('110602','110807','2102','2106','620201','6204','6205'))
        OR (decision_ref='COA-HEADERS-OWNER-DECISION-002' AND account_code IN ('4201','4202','4203'));
    IF v_decision_link_count<>10 THEN
        RAISE EXCEPTION 'Expected 10 lifecycle-status owner-decision links; found %.',v_decision_link_count;
    END IF;

    -- All v1 lifecycle columns remain NULL; no historical version is rewritten.
    IF EXISTS (
        SELECT 1 FROM accounting.coa_account_definitions
         WHERE definition_version=1 AND account_status IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'Existing v1 definitions must retain NULL lifecycle status.';
    END IF;

    -- A new definition cannot omit or invent a lifecycle status.
    BEGIN
        INSERT INTO accounting.coa_account_definitions
            (account_code,definition_version,canonical_status,release_scope,posting_eligibility,definition_reason,account_status)
        VALUES ('2101',3,'UNRESOLVED','UNASSIGNED','BLOCKED','Missing status negative proof',NULL);
        RAISE EXCEPTION 'A new definition without account_status was unexpectedly accepted.';
    EXCEPTION WHEN SQLSTATE '23514' THEN NULL;
    END;
    BEGIN
        INSERT INTO accounting.coa_account_definitions
            (account_code,definition_version,canonical_status,release_scope,posting_eligibility,definition_reason,account_status)
        VALUES ('2101',3,'UNRESOLVED','UNASSIGNED','BLOCKED','Invalid status negative proof','UNKNOWN');
        RAISE EXCEPTION 'An unsupported account_status was unexpectedly accepted.';
    EXCEPTION WHEN SQLSTATE '23514' THEN NULL;
    END;

    -- Definition and status evidence remain append-only.
    BEGIN
        UPDATE accounting.coa_account_definitions
           SET account_status='ACTIVE'
         WHERE account_code='1101' AND definition_version=2;
        RAISE EXCEPTION 'A lifecycle definition update was unexpectedly accepted.';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;
    BEGIN
        UPDATE accounting.coa_account_definition_sources
           SET source_value='"ACTIVE"'::jsonb
         WHERE account_code='1101' AND definition_version=2 AND attribute_name='account_status';
        RAISE EXCEPTION 'A lifecycle source-evidence update was unexpectedly accepted.';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;
END;
$proof$;

ROLLBACK;
