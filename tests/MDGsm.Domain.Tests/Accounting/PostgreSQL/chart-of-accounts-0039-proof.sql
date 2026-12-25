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
    v_missing_status_rejected boolean := false;
    v_invalid_status_rejected boolean := false;
    v_missing_lineage_rejected boolean := false;
    v_definition_update_rejected boolean := false;
    v_source_update_rejected boolean := false;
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

    -- Migration 0044 appends one immutable Stage 3 version for each of the 81
    -- accounts. The 0037/0038 concurrency proofs then append v4 for 1101/1104;
    -- 5106 is also v4 because its approved design-only v3 is carried forward.
    IF (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=1)<>81
       OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=2)<>81
       OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=3)<>81
       OR (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=4)<>3
       OR (SELECT count(*) FROM accounting.coa_account_definitions)<>246
       OR EXISTS (
           SELECT 1 FROM accounting.coa_account_definitions
            WHERE definition_version=4 AND account_code NOT IN ('1101','1104','5106')
       ) THEN
        RAISE EXCEPTION 'Expected 81 v1 + 81 v2 + 81 Stage 3 v3 + 3 bounded/concurrency v4 definitions.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_account_definition_history WHERE definition_version=1)<>81
       OR (SELECT count(*) FROM accounting.coa_account_definition_history WHERE definition_version=2)<>81
       OR (SELECT count(*) FROM accounting.coa_account_definition_history WHERE definition_version=3)<>81
       OR (SELECT count(*) FROM accounting.coa_account_definition_history WHERE definition_version=4)<>3
       OR (SELECT count(*) FROM accounting.coa_account_definition_history)<>246 THEN
        RAISE EXCEPTION 'Immutable COA history must retain all 81 v1/v2/v3 and three v4 snapshots.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_current_account_definitions)<>81
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions WHERE definition_version=4)<>3
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_definitions
            WHERE account_status IS NULL
               OR posting_eligibility<>'BLOCKED'
               OR postable IS TRUE
               OR direct_posting_allowed IS TRUE
               OR (account_code IN ('1101','1104','5106') AND definition_version<>4)
               OR (account_code NOT IN ('1101','1104','5106') AND definition_version<>3)
       ) THEN
        RAISE EXCEPTION 'Current COA view must expose all 81 Stage 3 definitions, with v4 for 1101/1104/5106 and Posting blocked.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM accounting.coa_current_account_definitions latest
          JOIN accounting.coa_account_definitions previous
            ON previous.account_code=latest.account_code
           AND previous.definition_version=3
         WHERE latest.definition_version=4 AND latest.account_code IN ('1101','1104')
           AND (
               (to_jsonb(latest)-ARRAY['definition_version','created_at_utc','definition_reason']::text[])
               IS DISTINCT FROM
               (to_jsonb(previous)-ARRAY['definition_version','created_at_utc','definition_reason']::text[])
           )
    ) THEN
        RAISE EXCEPTION 'Concurrency test v4 copies must preserve all Stage 3 canonical attributes and lifecycle status.';
    END IF;

    SELECT count(*) INTO v_status_count
      FROM accounting.coa_current_account_definitions
     WHERE account_status='INACTIVE';
    IF v_status_count<>7
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions WHERE account_status='DRAFT')<>3
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions WHERE account_status='UNRESOLVED')<>71
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_definitions
            WHERE account_status IN ('ACTIVE','BLOCKED','RETIRED')
       ) THEN
        RAISE EXCEPTION 'Current lifecycle status distribution must be 7 INACTIVE + 3 DRAFT + 71 UNRESOLVED and no ACTIVE/BLOCKED/RETIRED.';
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
           AND h.definition_snapshot IS DISTINCT FROM (
               to_jsonb(d)-ARRAY['account_status','dimensions','recognition_rule']::text[]
           )
    ) OR EXISTS (
        SELECT 1
          FROM accounting.coa_account_definitions d
          JOIN accounting.coa_account_definition_history h USING(account_code,definition_version)
         WHERE d.definition_version IN (2,3,4)
           AND h.definition_snapshot IS DISTINCT FROM (
               to_jsonb(d)
               - CASE WHEN d.definition_version<3 OR (d.account_code='5106' AND d.definition_version=3)
                      THEN ARRAY['dimensions','recognition_rule']::text[]
                      ELSE ARRAY[]::text[] END
           )
    ) THEN
        RAISE EXCEPTION 'Versioned history snapshots do not exactly preserve v1, v2 and v3 definition states.';
    END IF;

    SELECT count(*) INTO v_source_count
      FROM accounting.coa_account_definition_sources
     WHERE definition_version=2 AND attribute_name='account_status';
    IF v_source_count<>81
       OR (SELECT count(*) FROM accounting.coa_account_definition_sources
            WHERE definition_version=3 AND attribute_name='account_status')<>81
       OR (SELECT count(*) FROM accounting.coa_account_definition_sources
            WHERE definition_version=4 AND attribute_name='account_status')<>3 THEN
        RAISE EXCEPTION 'Lifecycle status lineage must retain 81 v2 facts, 81 exact carried-forward v3 facts and three v4 facts; found % v2.',v_source_count;
    END IF;

    -- Stage 3 must preserve the exact status authority already recorded in v2:
    -- INACTIVE uses OWN-7C-043, DRAFT uses the header decision, and UNRESOLVED
    -- remains a controlled-workpaper reservation. No generic reservation row
    -- may be synthesized over an owner-approved lifecycle decision.
    IF EXISTS (
        SELECT 1
          FROM accounting.coa_account_definitions d
         WHERE d.definition_version=3
           AND NOT EXISTS (
               SELECT 1
                 FROM accounting.coa_account_definition_sources s
                WHERE s.account_code=d.account_code
                  AND s.definition_version=3
                  AND s.attribute_name='account_status'
                  AND s.source_value=to_jsonb(d.account_status)
                  AND s.source_version=1
                  AND (
                    (d.account_status='INACTIVE'
                     AND s.source_ref='OWN-7C-043'
                     AND s.evidence_status='OWNER_DECISION_REFERENCE'
                     AND s.decision_ref='OWN-7C-043')
                    OR
                    (d.account_status='DRAFT'
                     AND s.source_ref='COA-HEADERS-OWNER-DECISION-002'
                     AND s.evidence_status='OWNER_DECISION_REFERENCE'
                     AND s.decision_ref='COA-HEADERS-OWNER-DECISION-002')
                    OR
                    (d.account_status='UNRESOLVED'
                     AND s.source_ref='COA-STATUS-0039-RESERVATION'
                     AND s.evidence_status='UNRESOLVED'
                     AND s.decision_ref IS NULL)
                  )
           )
    ) OR EXISTS (
        SELECT 1
          FROM accounting.coa_account_definitions d
         WHERE d.definition_version=4
           AND d.account_code IN ('1101','1104','5106')
           AND (d.account_status<>'UNRESOLVED' OR NOT EXISTS (
               SELECT 1
                 FROM accounting.coa_account_definition_sources s
                WHERE s.account_code=d.account_code
                  AND s.definition_version=4
                  AND s.attribute_name='account_status'
                  AND s.source_ref='COA-STATUS-0039-RESERVATION'
                  AND s.evidence_status='UNRESOLVED'
                  AND s.source_version=1
                  AND s.source_value=to_jsonb(d.account_status)
                  AND s.decision_ref IS NULL
           ))
    ) THEN
        RAISE EXCEPTION 'Stage 3 or concurrency versions changed the exact lifecycle status source or decision authority.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM accounting.coa_account_definitions d
         WHERE d.definition_version=3
           AND NOT EXISTS (
               SELECT 1 FROM accounting.coa_account_definition_sources s
                WHERE s.account_code=d.account_code
                  AND s.definition_version=3
                  AND s.attribute_name='account_status'
                  AND s.source_ref='COA-STATUS-0039-RESERVATION'
                  AND s.source_value=to_jsonb(d.account_status)
                  AND s.evidence_status IN ('UNRESOLVED','OWNER_DECISION_REFERENCE')
           )
    ) OR EXISTS (
        SELECT 1 FROM accounting.coa_account_definitions d
         WHERE d.definition_version=4 AND d.account_code IN ('1101','1104')
           AND NOT EXISTS (
               SELECT 1 FROM accounting.coa_account_definition_sources s
                WHERE s.account_code=d.account_code
                  AND s.definition_version=4
                  AND s.attribute_name='account_status'
                  AND s.source_ref='COA-STATUS-0039-RESERVATION'
                  AND s.evidence_status='UNRESOLVED'
                  AND s.source_value=to_jsonb(d.account_status)
                  AND s.decision_ref IS NULL
           )
    ) OR EXISTS (
        SELECT 1 FROM accounting.coa_account_definitions d
         WHERE d.account_code='5106' AND d.definition_version=4
           AND NOT EXISTS (
               SELECT 1 FROM accounting.coa_account_definition_sources s
                WHERE s.account_code=d.account_code
                  AND s.definition_version=4
                  AND s.attribute_name='account_status'
                  AND s.source_ref='COA-STATUS-0039-RESERVATION'
                  AND s.evidence_status='UNRESOLVED'
                  AND s.source_value=to_jsonb(d.account_status)
                  AND s.decision_ref IS NULL
           )
    ) THEN
        RAISE EXCEPTION 'Stage 3 and concurrency versions must preserve lifecycle status lineage.';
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

    -- Negative proofs distinguish a database rejection from the proof's own
    -- failure exception; otherwise a successful write could be misreported PASS.
    BEGIN
        INSERT INTO accounting.coa_account_definitions
            (account_code,definition_version,canonical_status,release_scope,posting_eligibility,definition_reason,account_status)
        VALUES ('2101',4,'UNRESOLVED','UNASSIGNED','BLOCKED','Missing status negative proof',NULL);
    EXCEPTION WHEN SQLSTATE '23514' THEN
        v_missing_status_rejected := true;
    END;
    IF NOT v_missing_status_rejected THEN
        RAISE EXCEPTION 'A new definition without account_status was unexpectedly accepted.';
    END IF;

    BEGIN
        INSERT INTO accounting.coa_account_definitions
            (account_code,definition_version,canonical_status,release_scope,posting_eligibility,definition_reason,account_status)
        VALUES ('2101',4,'UNRESOLVED','UNASSIGNED','BLOCKED','Invalid status negative proof','UNKNOWN');
    EXCEPTION WHEN SQLSTATE '23514' THEN
        v_invalid_status_rejected := true;
    END;
    IF NOT v_invalid_status_rejected THEN
        RAISE EXCEPTION 'An unsupported account_status was unexpectedly accepted.';
    END IF;

    -- The database rejects a definition version whose lifecycle status has no
    -- matching source fact, even when the status value itself is valid.
    BEGIN
        INSERT INTO accounting.coa_account_definitions
            (account_code,definition_version,canonical_status,release_scope,posting_eligibility,definition_reason,account_status)
        VALUES ('2101',4,'UNRESOLVED','UNASSIGNED','BLOCKED','Missing status lineage negative proof','UNRESOLVED');
        -- Satisfy the independent Stage 3 completeness guard with twelve
        -- BLOCKED, value-matching rows. This negative proof must fail only
        -- because the lifecycle status has no matching source fact.
        INSERT INTO accounting.coa_account_canonical_feature_evidence
            (account_code,definition_version,feature_name,feature_status,canonical_value,
             source_kind,source_evidence_status,source_ref,source_version,source_locator,rationale)
        SELECT d.account_code,4,f.feature_name,'BLOCKED',f.canonical_value,
               'SOURCE_REGISTER','UNRESOLVED','COA-76-SOURCE-REGISTER',1,
               '0039 missing-lifecycle-lineage negative proof',
               'Blocked fixture satisfies Stage 3 completeness without supplying lifecycle authority.'
          FROM accounting.coa_account_definitions d
         CROSS JOIN LATERAL (VALUES
            ('AccountClass',COALESCE(to_jsonb(d.account_class),'null'::jsonb)),
            ('Nature',COALESCE(to_jsonb(d.nature),'null'::jsonb)),
            ('NormalBalance',COALESCE(to_jsonb(d.normal_balance),'null'::jsonb)),
            ('EffectiveFrom',COALESCE(to_jsonb(d.effective_from),'null'::jsonb)),
            ('EffectiveTo',COALESCE(to_jsonb(d.effective_to),'null'::jsonb)),
            ('LifecycleStatus',COALESCE(to_jsonb(d.account_status),'null'::jsonb)),
            ('Postable',COALESCE(to_jsonb(d.postable),'null'::jsonb)),
            ('DirectPostingAllowed',COALESCE(to_jsonb(d.direct_posting_allowed),'null'::jsonb)),
            ('SubledgerContract',COALESCE(to_jsonb(d.subledger_contract),'null'::jsonb)),
            ('Dimensions',COALESCE(d.dimensions,'null'::jsonb)),
            ('TaxModeConstraint',COALESCE(to_jsonb(d.tax_mode_constraint),'null'::jsonb)),
            ('RecognitionRule',COALESCE(to_jsonb(d.recognition_rule),'null'::jsonb))
         ) f(feature_name,canonical_value)
         WHERE d.account_code='2101' AND d.definition_version=4;
        -- Constraint triggers are deferred trigger objects, not pg_constraint
        -- rows; ALL is the supported SET CONSTRAINTS selector for this proof.
        SET CONSTRAINTS ALL IMMEDIATE;
    EXCEPTION WHEN SQLSTATE '23514' THEN
        v_missing_lineage_rejected := true;
    END;
    IF NOT v_missing_lineage_rejected THEN
        RAISE EXCEPTION 'A definition without account_status source evidence was unexpectedly accepted.';
    END IF;

    -- Definition and status evidence remain append-only.
    BEGIN
        UPDATE accounting.coa_account_definitions
           SET account_status='ACTIVE'
         WHERE account_code='1101' AND definition_version=2;
    EXCEPTION WHEN SQLSTATE '55000' THEN
        v_definition_update_rejected := true;
    END;
    IF NOT v_definition_update_rejected THEN
        RAISE EXCEPTION 'A lifecycle definition update was unexpectedly accepted.';
    END IF;

    BEGIN
        UPDATE accounting.coa_account_definition_sources
           SET source_value='"ACTIVE"'::jsonb
         WHERE account_code='1101' AND definition_version=2 AND attribute_name='account_status';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        v_source_update_rejected := true;
    END;
    IF NOT v_source_update_rejected THEN
        RAISE EXCEPTION 'A lifecycle source-evidence update was unexpectedly accepted.';
    END IF;
END;
$proof$;

ROLLBACK;
