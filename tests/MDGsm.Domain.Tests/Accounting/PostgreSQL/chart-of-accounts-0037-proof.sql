-- PostgreSQL 18 disposable proof for Migration 0037 invariants after the additive 0038 extension.
-- 0037 source rows are preserved; four 0038 headers are expected in the fully migrated disposable DB.
-- The caller must verify MDGSM_DISPOSABLE_TEST_DB before invoking this file.
BEGIN;

DO $proof$
DECLARE
    v_count integer;
    v_parent_count integer;
    v_account_count integer;
    v_prohibited_count integer;
    v_history_count integer;
    v_source_count integer;
    v_error text;
    v_current_1101 integer;
    v_current_1103 integer;
BEGIN
    SELECT count(*) INTO v_count
      FROM information_schema.tables
     WHERE table_schema='accounting' AND table_type='BASE TABLE'
       AND table_name IN (
          'coa_decision_evidence','coa_account_registry','coa_account_definitions',
          'coa_account_definition_sources','coa_account_decision_links','coa_account_definition_history',
          'coa_financial_events','coa_event_account_dispositions'
       );
    IF v_count <> 8 THEN RAISE EXCEPTION '0037 must create exactly eight bounded COA tables; found %',v_count; END IF;

    SELECT count(*) INTO v_count FROM accounting.coa_account_registry;
    SELECT count(*) INTO v_account_count FROM accounting.coa_account_registry WHERE record_kind='ACCOUNT';
    SELECT count(*) INTO v_prohibited_count FROM accounting.coa_account_registry WHERE record_kind='PROHIBITED_IDENTIFIER';
    IF (v_count,v_account_count,v_prohibited_count) IS DISTINCT FROM (82,81,1) THEN
        RAISE EXCEPTION 'Expected 82 identifiers = 81 accounts + 1 prohibited; found % / % / %',v_count,v_account_count,v_prohibited_count;
    END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.coa_account_registry
         WHERE record_kind='ACCOUNT'
           AND (account_id IS NULL OR substring(account_id::text,15,1)<>'5'
                OR substring(account_id::text,20,1) NOT IN ('8','9','a','b'))
    ) THEN RAISE EXCEPTION 'Every usable AccountId must be a deterministic RFC 4122 UUIDv5.'; END IF;

    IF (SELECT account_id::text FROM accounting.coa_account_registry WHERE account_code='1101') <> '0f4545be-d9f1-5541-9104-ba8cde58eefc' THEN
        RAISE EXCEPTION 'Stable UUIDv5 identity for 1101 changed.';
    END IF;

    IF EXISTS (SELECT 1 FROM accounting.coa_account_registry WHERE account_code='110809' AND (account_id IS NOT NULL OR record_kind<>'PROHIBITED_IDENTIFIER'))
       OR EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE account_code='110809') THEN
        RAISE EXCEPTION '110809 must remain a prohibited identifier with no AccountId or definition.';
    END IF;

    SELECT count(*) INTO v_parent_count
      FROM accounting.coa_account_definitions
     WHERE definition_version=1 AND parent_account_code IS NOT NULL;
    IF v_parent_count <> 3 OR EXISTS (
        SELECT 1 FROM (VALUES ('110302','1103'),('610801','6108'),('620201','6202')) x(child,parent)
        LEFT JOIN accounting.coa_account_definitions d
          ON d.account_code=x.child AND d.definition_version=1 AND d.parent_account_code=x.parent
        WHERE d.account_code IS NULL
    ) THEN RAISE EXCEPTION 'Only the three source-explicit parent links may be seeded.'; END IF;

    SELECT count(*) INTO v_count FROM accounting.coa_account_definitions WHERE definition_version=1;
    IF v_count <> 81 THEN RAISE EXCEPTION 'Expected 81 initial definitions after additive Migration 0038, found %',v_count; END IF;
    IF EXISTS (
        SELECT 1 FROM accounting.coa_account_definitions
         WHERE definition_version=1 AND (
             canonical_title_fa IS NOT NULL OR canonical_title_en IS NOT NULL OR canonical_level IS NOT NULL
             OR nature IS NOT NULL OR normal_balance IS NOT NULL OR postable IS TRUE
             OR direct_posting_allowed IS TRUE OR subledger_contract IS NOT NULL
             OR effective_from IS NOT NULL OR effective_to IS NOT NULL
             OR posting_eligibility<>'BLOCKED'
         )
    ) THEN RAISE EXCEPTION 'Unverified canonical attributes must remain NULL and posting must remain blocked.'; END IF;

    IF EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE canonical_status='ACTIVE' OR postable IS TRUE OR direct_posting_allowed IS TRUE)
       OR EXISTS (SELECT 1 FROM accounting.coa_financial_events WHERE disposition NOT IN ('POSTING_BLOCKED','SCOPE_BLOCKED_R1')) THEN
        RAISE EXCEPTION 'Migration 0037 must not activate accounts, direct posting or any FE.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_account_definitions WHERE definition_version=1 AND release_scope='R2') <> 4
       OR EXISTS (SELECT 1 FROM (VALUES ('1201'),('1202'),('6103'),('6105')) x(code)
                  LEFT JOIN accounting.coa_account_definitions d ON d.account_code=x.code AND d.definition_version=1 AND d.release_scope='R2'
                  WHERE d.account_code IS NULL)
       OR (SELECT count(*) FROM accounting.coa_account_decision_links WHERE account_code IN ('1201','1202','6103','6105') AND decision_ref='WP06-7B-v0.2') <> 4 THEN
        RAISE EXCEPTION 'R2 scope must be limited to 1201/1202/6103/6105 and backed by 7B scope evidence.';
    END IF;

    IF EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE account_code IN ('110807','110602','2102','2106','620201','6204','6205') AND canonical_status<>'INACTIVE')
       OR EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE account_code='2107' AND canonical_status<>'BLOCKED')
       OR EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE account_code IN ('2114','4107','5106') AND canonical_status<>'DESIGN_ONLY')
       OR EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE account_code='3199' AND canonical_status<>'CONTROL_ONLY')
       OR EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE account_code='110801' AND canonical_status<>'CONTROL_ONLY')
       OR EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE account_code IN ('110701','1109','2109') AND canonical_status<>'BLOCKED')
       OR EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE account_code BETWEEN '110802' AND '110806' AND canonical_status<>'SUBLEDGER_CLASSIFICATION') THEN
        RAISE EXCEPTION 'Owner/source-backed special dispositions have changed.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_financial_events) <> 39
       OR NOT EXISTS (SELECT 1 FROM accounting.coa_financial_events WHERE event_code='FE-10b')
       OR (SELECT count(*) FROM accounting.coa_financial_events WHERE disposition='SCOPE_BLOCKED_R1') <> 6 THEN
        RAISE EXCEPTION 'Expected all 39 7B events including FE-10b, with six R2 events scope-blocked.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.coa_financial_events
         WHERE test_id <> 'MDG-FIN-GATE-' || lpad(
             (CASE WHEN event_code='FE-10b' THEN 11
                   ELSE substring(event_code FROM 4)::integer + CASE WHEN substring(event_code FROM 4)::integer > 10 THEN 1 ELSE 0 END
              END)::text, 3, '0')
    ) THEN RAISE EXCEPTION 'FE-to-Test identifiers are not aligned with the 7D registry.'; END IF;

    SELECT count(*) INTO v_history_count FROM accounting.coa_account_definition_history WHERE definition_version=1;
    IF v_history_count <> 81 THEN RAISE EXCEPTION 'Each initial version-1 definition, including four 0038 headers, must retain its immutable history snapshot; found %',v_history_count; END IF;

    -- Stage 3 appends new immutable definition versions and carries source lineage
    -- forward. Keep this Stage 1/2 proof scoped to the original 0037-0040 evidence
    -- versions instead of counting later Stage 3 copies.
    SELECT count(*) INTO v_source_count
      FROM accounting.coa_account_definition_sources
     WHERE definition_version IN (1,2)
        OR (account_code='5106' AND definition_version=3);
    IF v_source_count <> 350 THEN
        RAISE EXCEPTION 'Expected 234 original 0037 lineage facts + 32 additive 0038 header facts + 81 lifecycle-status lineage facts + 3 bounded 0040 account-5106 lineage facts; found %',v_source_count;
    END IF;
    IF (SELECT count(*) FROM accounting.coa_account_definition_sources
         WHERE account_code='5106' AND definition_version=3
           AND attribute_name IN ('nature','normal_balance','account_status'))<>3 THEN
        RAISE EXCEPTION 'Migration 0040 must add exactly three bounded lineage facts for account 5106 and no other legacy proof assumptions.';
    END IF;

    IF EXISTS (SELECT 1 FROM accounting.coa_decision_evidence WHERE evidence_status NOT IN ('OWNER_DECISION_RECORDED','SOURCE_REFERENCE','PROPOSAL_ONLY'))
       OR EXISTS (SELECT 1 FROM accounting.coa_decision_evidence WHERE evidence_status='PROPOSAL_ONLY' AND decision_ref<>'COA-STAGE1-OWNER-DECISIONS-001') THEN
        RAISE EXCEPTION 'Decision evidence states must preserve proposal-vs-owner-decision distinction.';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM accounting.coa_account_decision_links WHERE account_code='2114' AND decision_ref='COA-STAGE1-OWNER-DECISIONS-001' AND decision_version=1)
       OR NOT EXISTS (SELECT 1 FROM accounting.coa_account_decision_links WHERE account_code='5106' AND decision_ref='COA-STAGE1-OWNER-DECISIONS-001' AND decision_version=1) THEN
        RAISE EXCEPTION 'Owner proposal lineage for 2114 and 5106 must be preserved as proposal-only.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_event_account_dispositions) <> 30 THEN
        RAISE EXCEPTION 'Expected 30 source-backed account/event dispositions.';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM accounting.coa_event_account_dispositions WHERE account_code='2107' AND event_code='FE-12' AND disposition='FORBIDDEN_FOR_REFUND_PAYABLE')
       OR NOT EXISTS (SELECT 1 FROM accounting.coa_event_account_dispositions WHERE account_code='2114' AND event_code='FE-20' AND disposition='DESIGN_ONLY')
       OR NOT EXISTS (SELECT 1 FROM accounting.coa_event_account_dispositions WHERE account_code='110801' AND event_code='FE-08' AND disposition='CANDIDATE_ONLY') THEN
        RAISE EXCEPTION 'Source-backed account/event dispositions are missing or incorrectly authorized.';
    END IF;

    -- Migration 0054 has appended one immutable next version. Exercise the
    -- sequential guard against the current per-account version, not a stale
    -- hard-coded version from the original 0037 baseline.
    SELECT definition_version INTO v_current_1101
      FROM accounting.coa_current_account_definitions WHERE account_code='1101';
    v_error := NULL;
    BEGIN
        INSERT INTO accounting.coa_account_definitions(account_code,definition_version,canonical_status,release_scope,posting_eligibility,definition_reason,account_status)
        VALUES ('1101',v_current_1101-1,'UNRESOLVED','UNASSIGNED','BLOCKED','Disposable proof: forbidden historical version backfill','UNRESOLVED');
    EXCEPTION WHEN SQLSTATE '23514' THEN
        GET STACKED DIAGNOSTICS v_error = MESSAGE_TEXT;
    END;
    IF v_error IS DISTINCT FROM format('COA definition version must advance exactly once; expected %s, received %s.',v_current_1101+1,v_current_1101-1) THEN
        RAISE EXCEPTION 'COA 0037 did not reject a historical version backfill with the exact sequential-version guard: %',COALESCE(v_error,'no error');
    END IF;

    v_error := NULL;
    BEGIN
        INSERT INTO accounting.coa_account_definitions(account_code,definition_version,canonical_status,release_scope,posting_eligibility,definition_reason,account_status)
        VALUES ('1101',v_current_1101+2,'UNRESOLVED','UNASSIGNED','BLOCKED','Invalid skipped version','UNRESOLVED');
    EXCEPTION WHEN SQLSTATE '23514' THEN
        GET STACKED DIAGNOSTICS v_error = MESSAGE_TEXT;
    END;
    IF v_error IS DISTINCT FROM format('COA definition version must advance exactly once; expected %s, received %s.',v_current_1101+1,v_current_1101+2) THEN
        RAISE EXCEPTION 'Skipped COA definition version was not rejected by the exact sequential-version guard: %',COALESCE(v_error,'no error');
    END IF;

    -- The next version for 1103 must still reject a parent relationship that
    -- closes the 1103 -> 110302 -> 1103 cycle, regardless of later migrations.
    SELECT definition_version INTO v_current_1103
      FROM accounting.coa_current_account_definitions WHERE account_code='1103';
    v_error := NULL;
    BEGIN
        INSERT INTO accounting.coa_account_definitions(account_code,definition_version,parent_account_code,canonical_status,release_scope,posting_eligibility,definition_reason,account_status)
        VALUES ('1103',v_current_1103+1,'110302','UNRESOLVED','UNASSIGNED','BLOCKED','Invalid cycle test','ACTIVE');
    EXCEPTION WHEN SQLSTATE '23514' THEN
        GET STACKED DIAGNOSTICS v_error = MESSAGE_TEXT;
    END;
    IF v_error IS DISTINCT FROM 'COA parent relationship creates a cycle.' THEN
        RAISE EXCEPTION 'COA parent cycle was not rejected by the exact hierarchy guard: %',COALESCE(v_error,'no error');
    END IF;

    -- Direct mutation/removal/truncation of evidence and history is rejected.
    BEGIN
        UPDATE accounting.coa_account_definitions SET definition_reason='tamper' WHERE account_code='1101' AND definition_version=1;
        RAISE EXCEPTION 'Definition update was unexpectedly accepted.';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;
    BEGIN
        DELETE FROM accounting.coa_account_definition_history WHERE account_code='1101' AND definition_version=1;
        RAISE EXCEPTION 'History delete was unexpectedly accepted.';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;
    -- A byte-identical restore replay is idempotent; a conflicting snapshot is rejected.
    INSERT INTO accounting.coa_account_definition_history(account_code,definition_version,definition_snapshot)
    SELECT account_code,definition_version,definition_snapshot FROM accounting.coa_account_definition_history
     WHERE account_code='1101' AND definition_version=1;
    BEGIN
        INSERT INTO accounting.coa_account_definition_history(account_code,definition_version,definition_snapshot)
        VALUES ('1101',1,'{}'::jsonb);
        RAISE EXCEPTION 'Conflicting history snapshot was unexpectedly accepted.';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;
    BEGIN
        TRUNCATE accounting.coa_account_definition_sources;
        RAISE EXCEPTION 'Source truncate was unexpectedly accepted.';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;

    IF (SELECT count(*) FROM accounting.coa_account_definition_history WHERE account_code='1101') < 1
       OR (SELECT count(*) FROM accounting.coa_account_definition_history WHERE account_code='1101')
          <> (SELECT max(definition_version) FROM accounting.coa_account_definitions WHERE account_code='1101') THEN
        RAISE EXCEPTION 'Version history is not append-only or complete.';
    END IF;
END;
$proof$;

ROLLBACK;
