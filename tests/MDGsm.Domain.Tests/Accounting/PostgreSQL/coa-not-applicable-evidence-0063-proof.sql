-- Migration 0063: PostgreSQL 18 proof for exact NOT_APPLICABLE evidence guards.
-- Run only against the CI-marked disposable database after application migrations.
\set ON_ERROR_STOP on

DO $marker$
BEGIN
    IF COALESCE((SELECT shobj_description(oid,'pg_database')
                   FROM pg_database WHERE datname=current_database()),'')
       NOT LIKE '%MDGSM_DISPOSABLE_TEST_DB%' THEN
        RAISE EXCEPTION 'Refusing Migration 0063 proof outside a marked disposable database.';
    END IF;
    IF current_setting('server_version_num')::integer / 10000 <> 18 THEN
        RAISE EXCEPTION 'Migration 0063 proof requires PostgreSQL 18.';
    END IF;
END;
$marker$;

BEGIN;

DO $baseline$
DECLARE
    v_accounts integer;
    v_rows integer;
    v_raw_na integer;
    v_parent_na integer;
    v_dimensions_na integer;
    v_header_na integer;
    v_effective_to_na integer;
    v_valid_parent integer;
    v_valid_dimensions integer;
    v_valid_header integer;
    v_invalid_effective_to integer;
    v_projected_blocked integer;
    v_projected_na integer;
    v_blocked_accounts integer;
    v_blocked_events integer;
    v_unblocked_channels integer;
BEGIN
    SELECT count(*)::integer INTO v_accounts
      FROM accounting.coa_current_account_definitions;
    SELECT count(*)::integer INTO v_rows
      FROM accounting.coa_current_account_canonical_fields;
    SELECT count(*)::integer INTO v_raw_na
      FROM accounting.coa_account_canonical_field_evidence e
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=e.account_code AND d.definition_version=e.definition_version
     WHERE e.field_status='NOT_APPLICABLE';
    SELECT count(*)::integer INTO v_parent_na
      FROM accounting.coa_account_canonical_field_evidence e
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=e.account_code AND d.definition_version=e.definition_version
     WHERE e.field_status='NOT_APPLICABLE' AND e.field_name='ParentAccountId';
    SELECT count(*)::integer INTO v_dimensions_na
      FROM accounting.coa_account_canonical_field_evidence e
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=e.account_code AND d.definition_version=e.definition_version
     WHERE e.field_status='NOT_APPLICABLE' AND e.field_name='Dimensions';
    SELECT count(*)::integer INTO v_header_na
      FROM accounting.coa_account_canonical_field_evidence e
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=e.account_code AND d.definition_version=e.definition_version
     WHERE e.field_status='NOT_APPLICABLE' AND e.field_name IN ('Nature','NormalBalance');
    SELECT count(*)::integer INTO v_effective_to_na
      FROM accounting.coa_account_canonical_field_evidence e
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=e.account_code AND d.definition_version=e.definition_version
     WHERE e.field_status='NOT_APPLICABLE' AND e.field_name='EffectiveTo';

    SELECT count(*)::integer INTO v_valid_parent
      FROM accounting.coa_account_canonical_field_evidence e
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=e.account_code AND d.definition_version=e.definition_version
     WHERE e.field_status='NOT_APPLICABLE' AND e.field_name='ParentAccountId'
       AND accounting.coa_domain_na_evidence_is_authoritative_0063(
           e.account_code,e.definition_version,e.field_name,e.canonical_value,e.source_kind,
           e.source_evidence_status,e.source_ref,e.source_version,e.source_locator,e.decision_ref,e.decision_version);

    SELECT count(*)::integer INTO v_valid_dimensions
      FROM accounting.coa_account_canonical_field_evidence e
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=e.account_code AND d.definition_version=e.definition_version
     WHERE e.field_status='NOT_APPLICABLE' AND e.field_name='Dimensions'
       AND accounting.coa_domain_na_evidence_is_authoritative_0063(
           e.account_code,e.definition_version,e.field_name,e.canonical_value,e.source_kind,
           e.source_evidence_status,e.source_ref,e.source_version,e.source_locator,e.decision_ref,e.decision_version);

    SELECT count(*)::integer INTO v_valid_header
      FROM accounting.coa_account_canonical_field_evidence e
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=e.account_code AND d.definition_version=e.definition_version
     WHERE e.field_status='NOT_APPLICABLE' AND e.field_name IN ('Nature','NormalBalance')
       AND accounting.coa_domain_na_evidence_is_authoritative_0063(
           e.account_code,e.definition_version,e.field_name,e.canonical_value,e.source_kind,
           e.source_evidence_status,e.source_ref,e.source_version,e.source_locator,e.decision_ref,e.decision_version);

    SELECT count(*)::integer INTO v_invalid_effective_to
      FROM accounting.coa_account_canonical_field_evidence e
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=e.account_code AND d.definition_version=e.definition_version
     WHERE e.field_status='NOT_APPLICABLE' AND e.field_name='EffectiveTo'
       AND NOT accounting.coa_domain_na_evidence_is_authoritative_0063(
           e.account_code,e.definition_version,e.field_name,e.canonical_value,e.source_kind,
           e.source_evidence_status,e.source_ref,e.source_version,e.source_locator,e.decision_ref,e.decision_version);

    SELECT count(*)::integer INTO v_projected_blocked
      FROM accounting.coa_current_account_canonical_fields
     WHERE field_name='EffectiveTo' AND field_status='BLOCKED'
       AND rationale LIKE 'Migration 0063:%';
    SELECT count(*)::integer INTO v_projected_na
      FROM accounting.coa_current_account_canonical_fields
     WHERE field_status='NOT_APPLICABLE';

    SELECT count(*)::integer INTO v_blocked_accounts
      FROM accounting.coa_current_account_definitions
     WHERE posting_eligibility='BLOCKED';
    SELECT count(*)::integer INTO v_blocked_events
      FROM accounting.coa_financial_events
     WHERE disposition IN ('POSTING_BLOCKED','SCOPE_BLOCKED_R1');
    SELECT count(*)::integer INTO v_unblocked_channels
      FROM accounting.coa_account_channel_dispositions
     WHERE channel IN ('MANUAL_JOURNAL','AUTOMATIC_POSTING') AND disposition<>'BLOCKED';

    IF v_accounts<>81 OR v_rows<>2268 OR v_raw_na<>157
       OR v_parent_na<>61 OR v_dimensions_na<>7 OR v_header_na<>8 OR v_effective_to_na<>81
       OR v_valid_parent<>61 OR v_valid_dimensions<>7 OR v_valid_header<>8
       OR v_invalid_effective_to<>81 OR v_projected_blocked<>81 OR v_projected_na<>76
       OR v_blocked_accounts<>81 OR v_blocked_events<>39 OR v_unblocked_channels<>0
       OR EXISTS (SELECT 1 FROM accounting.coa_current_account_definitions WHERE postable IS TRUE OR direct_posting_allowed IS TRUE) THEN
        RAISE EXCEPTION 'Migration 0063 evidence baseline under current Canonical v2 failed: accounts %, rows %, raw N/A %, Parent %, Dimensions %, header %, EffectiveTo %, valid Parent %, valid Dimensions %, valid header %, invalid EffectiveTo %, projected blocked %, projected N/A %, blocked accounts %, events %, channels %.',
            v_accounts,v_rows,v_raw_na,v_parent_na,v_dimensions_na,v_header_na,v_effective_to_na,
            v_valid_parent,v_valid_dimensions,v_valid_header,v_invalid_effective_to,
            v_projected_blocked,v_projected_na,v_blocked_accounts,v_blocked_events,v_unblocked_channels;
    END IF;

    IF EXISTS (SELECT 1 FROM accounting.posting_rule_versions WHERE status='ACCEPTED')
       OR EXISTS (SELECT 1 FROM accounting.posting_source_module_registry WHERE status='ACTIVE')
       OR EXISTS (SELECT 1 FROM accounting.manual_account_authorizations WHERE disposition='ALLOW') THEN
        RAISE EXCEPTION 'Migration 0063 proof found an unexpected Posting, validator or Manual authorization release.';
    END IF;
END;
$baseline$;

-- A valid N/A insert must pass the 0063 guard and then fail only at the existing
-- immutable primary key. If the 0063 guard rejects it, the intended unique_violation
-- is never observed and the proof fails.
DO $positive_routes$
DECLARE
    v_ok boolean;
BEGIN
    v_ok:=false;
    BEGIN
        INSERT INTO accounting.coa_account_canonical_field_evidence
        SELECT * FROM accounting.coa_account_canonical_field_evidence
         WHERE account_code='1101' AND field_name='ParentAccountId'
           AND definition_version=(SELECT definition_version FROM accounting.coa_current_account_definitions WHERE account_code='1101');
        RAISE EXCEPTION 'Migration 0063 duplicate ParentAccountId fixture unexpectedly inserted.' USING ERRCODE='P0001';
    EXCEPTION WHEN unique_violation THEN v_ok:=true;
    END;
    IF NOT v_ok THEN RAISE EXCEPTION 'Migration 0063 did not accept the exact hierarchy-backed ParentAccountId N/A route.'; END IF;

    v_ok:=false;
    BEGIN
        INSERT INTO accounting.coa_account_canonical_field_evidence
        SELECT * FROM accounting.coa_account_canonical_field_evidence
         WHERE account_code='1103' AND field_name='Dimensions'
           AND definition_version=(SELECT definition_version FROM accounting.coa_current_account_definitions WHERE account_code='1103');
        RAISE EXCEPTION 'Migration 0063 duplicate Dimensions fixture unexpectedly inserted.' USING ERRCODE='P0001';
    EXCEPTION WHEN unique_violation THEN v_ok:=true;
    END;
    IF NOT v_ok THEN RAISE EXCEPTION 'Migration 0063 did not accept the exact empty-subledger Dimensions N/A route.'; END IF;

    v_ok:=false;
    BEGIN
        INSERT INTO accounting.coa_account_canonical_field_evidence
        SELECT * FROM accounting.coa_account_canonical_field_evidence
         WHERE account_code='1104' AND field_name='Nature'
           AND definition_version=(SELECT definition_version FROM accounting.coa_current_account_definitions WHERE account_code='1104');
        RAISE EXCEPTION 'Migration 0063 duplicate header Nature fixture unexpectedly inserted.' USING ERRCODE='P0001';
    EXCEPTION WHEN unique_violation THEN v_ok:=true;
    END;
    IF NOT v_ok THEN RAISE EXCEPTION 'Migration 0063 did not accept the narrowly corroborated Migration 0061 header Nature N/A route.'; END IF;

    v_ok:=false;
    BEGIN
        INSERT INTO accounting.coa_account_canonical_field_evidence
        SELECT * FROM accounting.coa_account_canonical_field_evidence
         WHERE account_code='1104' AND field_name='NormalBalance'
           AND definition_version=(SELECT definition_version FROM accounting.coa_current_account_definitions WHERE account_code='1104');
        RAISE EXCEPTION 'Migration 0063 duplicate header NormalBalance fixture unexpectedly inserted.' USING ERRCODE='P0001';
    EXCEPTION WHEN unique_violation THEN v_ok:=true;
    END;
    IF NOT v_ok THEN RAISE EXCEPTION 'Migration 0063 did not accept the narrowly corroborated Migration 0061 header NormalBalance N/A route.'; END IF;
END;
$positive_routes$;

DO $negative_routes$
DECLARE
    v_seed accounting.coa_account_canonical_field_evidence%ROWTYPE;
    v_rejected boolean;
    v_error text;
BEGIN
    SELECT * INTO v_seed
      FROM accounting.coa_account_canonical_field_evidence
     WHERE account_code='1101'
       AND field_name='EffectiveTo'
       AND definition_version=(SELECT definition_version FROM accounting.coa_current_account_definitions WHERE account_code='1101');
    IF NOT FOUND THEN RAISE EXCEPTION 'Migration 0063 EffectiveTo negative fixture is missing.'; END IF;

    -- The current 81 UNRESOLVED EffectiveTo N/A records must never be accepted again.
    v_rejected:=false;
    BEGIN
        INSERT INTO accounting.coa_account_canonical_field_evidence
        VALUES (v_seed.account_code,v_seed.definition_version,v_seed.field_name,v_seed.field_status,
                v_seed.canonical_value,v_seed.candidate_value,v_seed.source_kind,v_seed.source_evidence_status,
                v_seed.source_ref,v_seed.source_version,v_seed.source_locator,v_seed.decision_ref,
                v_seed.decision_version,v_seed.rationale,v_seed.recorded_at_utc);
        RAISE EXCEPTION 'Migration 0063 accepted unsupported UNRESOLVED EffectiveTo N/A.' USING ERRCODE='P0001';
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_error=MESSAGE_TEXT;
        v_rejected:=position('exact authoritative evidence' IN v_error)>0;
    END;
    IF NOT v_rejected THEN RAISE EXCEPTION 'Migration 0063 did not reject UNRESOLVED EffectiveTo N/A: %.',COALESCE(v_error,'no guard error'); END IF;

    -- A source snapshot cannot establish a leaf-account EffectiveTo N/A.
    v_rejected:=false;
    BEGIN
        INSERT INTO accounting.coa_account_canonical_field_evidence
            (account_code,definition_version,field_name,field_status,canonical_value,candidate_value,
             source_kind,source_evidence_status,source_ref,source_version,source_locator,
             decision_ref,decision_version,rationale)
        VALUES
            (v_seed.account_code,v_seed.definition_version,'EffectiveTo','NOT_APPLICABLE','null'::jsonb,NULL,
             'SOURCE_REGISTER','SOURCE_SNAPSHOT','COA-76-SOURCE-REGISTER',1,
             'negative proof: unsupported snapshot is not an authoritative EffectiveTo source',
             NULL,NULL,'Negative proof: SOURCE_SNAPSHOT cannot establish an EffectiveTo N/A.');
        RAISE EXCEPTION 'Migration 0063 accepted SOURCE_SNAPSHOT EffectiveTo N/A.' USING ERRCODE='P0001';
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_error=MESSAGE_TEXT;
        v_rejected:=position('exact authoritative evidence' IN v_error)>0;
    END;
    IF NOT v_rejected THEN RAISE EXCEPTION 'Migration 0063 did not reject SOURCE_SNAPSHOT N/A: %.',COALESCE(v_error,'no guard error'); END IF;

    -- PROPOSAL_ONLY cannot be promoted to N/A.
    v_rejected:=false;
    BEGIN
        INSERT INTO accounting.coa_account_canonical_field_evidence
            (account_code,definition_version,field_name,field_status,canonical_value,candidate_value,
             source_kind,source_evidence_status,source_ref,source_version,source_locator,
             decision_ref,decision_version,rationale)
        VALUES
            (v_seed.account_code,v_seed.definition_version,'EffectiveTo','NOT_APPLICABLE','null'::jsonb,NULL,
             'PROPOSAL','PROPOSAL_ONLY','COA-76-SOURCE-REGISTER',1,
             'negative proof: proposal is not an accepted EffectiveTo source',
             NULL,NULL,'Negative proof: proposal-only evidence cannot establish N/A.');
        RAISE EXCEPTION 'Migration 0063 accepted PROPOSAL_ONLY EffectiveTo N/A.' USING ERRCODE='P0001';
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_error=MESSAGE_TEXT;
        v_rejected:=position('exact authoritative evidence' IN v_error)>0;
    END;
    IF NOT v_rejected THEN RAISE EXCEPTION 'Migration 0063 did not reject PROPOSAL_ONLY N/A: %.',COALESCE(v_error,'no guard error'); END IF;

    -- An Owner Decision reference is insufficient unless it is exact for this field/version.
    v_rejected:=false;
    BEGIN
        INSERT INTO accounting.coa_account_canonical_field_evidence
            (account_code,definition_version,field_name,field_status,canonical_value,candidate_value,
             source_kind,source_evidence_status,source_ref,source_version,source_locator,
             decision_ref,decision_version,rationale)
        VALUES
            (v_seed.account_code,v_seed.definition_version,'EffectiveTo','NOT_APPLICABLE','null'::jsonb,NULL,
             'OWNER_DECISION','OWNER_DECISION_REFERENCE','COA-HEADERS-OWNER-DECISION-002',1,
             'negative proof: unrelated Owner decision does not decide EffectiveTo',
             'COA-HEADERS-OWNER-DECISION-002',1,
             'Negative proof: an unrelated Owner decision cannot establish EffectiveTo N/A.');
        RAISE EXCEPTION 'Migration 0063 accepted an unrelated Owner Decision for EffectiveTo N/A.' USING ERRCODE='P0001';
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_error=MESSAGE_TEXT;
        v_rejected:=position('exact authoritative evidence' IN v_error)>0;
    END;
    IF NOT v_rejected THEN RAISE EXCEPTION 'Migration 0063 did not reject unrelated Owner Decision N/A: %.',COALESCE(v_error,'no guard error'); END IF;

    -- A valid hierarchy source copied from another account cannot be rebound to this account.
    v_rejected:=false;
    BEGIN
        INSERT INTO accounting.coa_account_canonical_field_evidence
            (account_code,definition_version,field_name,field_status,canonical_value,candidate_value,
             source_kind,source_evidence_status,source_ref,source_version,source_locator,
             decision_ref,decision_version,rationale)
        SELECT '1101',v_seed.definition_version,'ParentAccountId','NOT_APPLICABLE','null'::jsonb,NULL,
               'ARCHITECTURE','VERIFIED_SOURCE_FACT',s.source_ref,s.source_version,s.source_locator,
               NULL,NULL,'Negative proof: exact hierarchy source for 1102 cannot be rebound to 1101.'
          FROM accounting.coa_account_hierarchy_sources s
         WHERE s.hierarchy_version=(SELECT max(hierarchy_version) FROM accounting.coa_account_hierarchy_versions)
           AND s.account_code='1102' AND s.attribute_name='parent_node_code';
        RAISE EXCEPTION 'Migration 0063 accepted a mismatched account/source hierarchy N/A.' USING ERRCODE='P0001';
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_error=MESSAGE_TEXT;
        v_rejected:=position('exact authoritative evidence' IN v_error)>0;
    END;
    IF NOT v_rejected THEN RAISE EXCEPTION 'Migration 0063 did not reject cross-account hierarchy N/A: %.',COALESCE(v_error,'no guard error'); END IF;
END;
$negative_routes$;

DO $immutability_and_acl$
DECLARE
    v_rejected boolean:=false;
BEGIN
    BEGIN
        UPDATE accounting.coa_account_canonical_field_evidence
           SET rationale='tamper'
         WHERE account_code='1101'
           AND definition_version=(SELECT definition_version FROM accounting.coa_current_account_definitions WHERE account_code='1101')
           AND field_name='EffectiveTo';
    EXCEPTION WHEN SQLSTATE '55000' THEN v_rejected:=true;
    END;
    IF NOT v_rejected THEN RAISE EXCEPTION 'Migration 0063 accepted UPDATE of immutable Domain field evidence.'; END IF;

    v_rejected:=false;
    BEGIN
        DELETE FROM accounting.coa_account_canonical_field_evidence
         WHERE account_code='1101'
           AND definition_version=(SELECT definition_version FROM accounting.coa_current_account_definitions WHERE account_code='1101')
           AND field_name='EffectiveTo';
    EXCEPTION WHEN SQLSTATE '55000' THEN v_rejected:=true;
    END;
    IF NOT v_rejected THEN RAISE EXCEPTION 'Migration 0063 accepted DELETE of immutable Domain field evidence.'; END IF;

    v_rejected:=false;
    BEGIN
        TRUNCATE accounting.coa_account_canonical_field_evidence;
    EXCEPTION WHEN SQLSTATE '55000' THEN v_rejected:=true;
    END;
    IF NOT v_rejected THEN RAISE EXCEPTION 'Migration 0063 accepted TRUNCATE of immutable Domain field evidence.'; END IF;

    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='mdgsm_runtime') THEN
        IF has_table_privilege('mdgsm_runtime','accounting.coa_account_canonical_field_evidence','SELECT')
           OR has_function_privilege('mdgsm_runtime',
              'accounting.coa_domain_na_evidence_is_authoritative_0063(varchar,integer,text,jsonb,text,text,text,smallint,text,text,smallint)','EXECUTE')
           OR has_function_privilege('mdgsm_runtime','accounting.coa_domain_na_field_guard_0063()','EXECUTE')
           THEN
            RAISE EXCEPTION 'Migration 0063 Runtime least-privilege boundary failed.';
        END IF;
    ELSE
        IF EXISTS (
            SELECT 1
              FROM pg_proc p
              CROSS JOIN LATERAL aclexplode(COALESCE(p.proacl,acldefault('f',p.proowner))) a
             WHERE p.oid IN (
                 'accounting.coa_domain_na_evidence_is_authoritative_0063(varchar,integer,text,jsonb,text,text,text,smallint,text,text,smallint)'::regprocedure,
                 'accounting.coa_domain_na_field_guard_0063()'::regprocedure
             )
               AND a.grantee=0 AND a.privilege_type='EXECUTE'
        ) THEN
            RAISE EXCEPTION 'Migration 0063 public function execution must remain revoked when Runtime role is not provisioned.';
        END IF;
    END IF;

    IF (SELECT count(*) FROM accounting.coa_account_canonical_field_evidence e
          JOIN accounting.coa_current_account_definitions d
            ON d.account_code=e.account_code AND d.definition_version=e.definition_version
           WHERE e.field_status='NOT_APPLICABLE')<>157
       OR (SELECT count(*) FROM accounting.coa_current_account_canonical_fields WHERE field_status='NOT_APPLICABLE')<>76
       OR (SELECT count(*) FROM accounting.coa_current_account_canonical_fields WHERE field_name='EffectiveTo' AND field_status='BLOCKED')<>81 THEN
        RAISE EXCEPTION 'Migration 0063 must preserve all raw immutable N/A rows and quarantine exactly the 81 unsupported EffectiveTo N/A rows; four pre-existing UNRESOLVED EffectiveTo rows remain unchanged in the current projection.';
    END IF;
END;
$immutability_and_acl$;

ROLLBACK;

SELECT 'PASS: Migration 0063 exact field/account/definition-version N/A evidence; root hierarchy, empty subledger Dimensions and corroborated header exceptions; unsupported UNRESOLVED/SNAPSHOT/PROPOSAL/foreign decision rejection; legacy EffectiveTo quarantine; immutable history; Runtime ACL and Posting fail-closed proof.' AS result;
