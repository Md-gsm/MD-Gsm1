-- PostgreSQL 18 disposable proof for Accounting Migration 0064.
-- This entire proof rolls back; no owner decision, class, or binding is seeded.

BEGIN;

DO $proof$
DECLARE
    v_account_id uuid;
    v_version integer;
    v_catalog_version smallint;
    v_source_id text;
    v_conflict_id text;
    v_decision_ref text;
    v_decision_version smallint;
    v_source_locator text;
    v_before_field jsonb;
    v_after_field jsonb;
    v_binding_count integer;
    v_rejected boolean;
    v_error text;
BEGIN
    IF current_setting('server_version_num')::integer / 10000 <> 18 THEN
        RAISE EXCEPTION 'Migration 0064 proof requires PostgreSQL 18.';
    END IF;
    IF COALESCE(shobj_description((SELECT oid FROM pg_database WHERE datname=current_database()),'pg_database'),'')
       NOT LIKE 'MDGSM_DISPOSABLE_TEST_DB;%' THEN
        RAISE EXCEPTION 'Migration 0064 proof requires a marked disposable database.';
    END IF;

    SELECT r.account_id,d.definition_version
      INTO v_account_id,v_version
      FROM accounting.coa_account_registry r
      JOIN accounting.coa_current_account_definitions d USING(account_code)
     WHERE r.account_code='110701'
       AND r.record_kind='ACCOUNT'
       AND r.account_id IS NOT NULL;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Migration 0064 fixture requires existing account 110701.';
    END IF;

    SELECT l.catalog_version,l.source_id,l.conflict_id,l.decision_ref,l.decision_version
      INTO v_catalog_version,v_source_id,v_conflict_id,v_decision_ref,v_decision_version
      FROM accounting.coa_conflict_resolution_evidence l
     WHERE l.account_code='110701'
       AND l.account_id=v_account_id
       AND l.definition_version=v_version
       AND l.conflict_id='COA-110701-TAX-ROLE'
       AND l.resolution_status IN (
           'PolicyResolvedCanonicalBlocked',
           'RoleResolvedLifecycleBlocked',
           'DesignAcceptedBlocked',
           'PartiallyResolvedBlocked'
       )
     ORDER BY l.catalog_version,l.conflict_id
     LIMIT 1;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Migration 0064 fixture requires exact current conflict evidence for account 110701.';
    END IF;

    SELECT e.evidence_locator INTO v_source_locator
      FROM accounting.coa_decision_evidence e
     WHERE e.decision_ref=v_decision_ref
       AND e.decision_version=v_decision_version
       AND e.evidence_status='OWNER_DECISION_RECORDED'
       AND e.source_sha256 IS NOT NULL
       AND e.source_blob_sha IS NOT NULL;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Migration 0064 fixture requires SHA-pinned Owner Decision evidence.';
    END IF;

    SELECT to_jsonb(e) INTO v_before_field
      FROM accounting.coa_account_canonical_field_evidence e
     WHERE e.account_code='110701'
       AND e.definition_version=v_version
       AND e.field_name='AccountClass'
       AND e.field_status IN ('UNRESOLVED','BLOCKED');
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Migration 0064 fixture requires AccountClass to remain UNRESOLVED/BLOCKED.';
    END IF;

    INSERT INTO accounting.coa_owner_decision_field_bindings
        (catalog_version,source_id,conflict_id,account_code,account_id,definition_version,
         field_name,expected_value,decision_ref,decision_version,source_ref,source_version,source_locator)
    VALUES
        (v_catalog_version,v_source_id,v_conflict_id,'110701',v_account_id,v_version,
         'AccountClass',jsonb_build_object('proof_only',true),
         v_decision_ref,v_decision_version,v_decision_ref,v_decision_version,v_source_locator);

    SELECT count(*)::integer INTO v_binding_count
      FROM accounting.coa_owner_decision_field_bindings
     WHERE account_code='110701' AND account_id=v_account_id
       AND definition_version=v_version AND field_name='AccountClass'
       AND binding_effect='REFERENCE_ONLY';
    IF v_binding_count<>1 THEN
        RAISE EXCEPTION 'Migration 0064 did not persist exactly one reference-only binding.';
    END IF;

    SELECT to_jsonb(e) INTO v_after_field
      FROM accounting.coa_account_canonical_field_evidence e
     WHERE e.account_code='110701'
       AND e.definition_version=v_version
       AND e.field_name='AccountClass';
    IF v_after_field IS DISTINCT FROM v_before_field THEN
        RAISE EXCEPTION 'Migration 0064 binding modified Canonical field evidence or promoted AccountClass.';
    END IF;

    -- Wrong AccountId is rejected even when AccountCode and current version are correct.
    v_rejected:=false;
    BEGIN
        INSERT INTO accounting.coa_owner_decision_field_bindings
            (catalog_version,source_id,conflict_id,account_code,account_id,definition_version,
             field_name,expected_value,decision_ref,decision_version,source_ref,source_version,source_locator)
        VALUES
            (v_catalog_version,v_source_id,v_conflict_id,'110701',
             '00000000-0000-0000-0000-000000000001'::uuid,v_version,
             'AccountClass','"WRONG-ID"'::jsonb,
             v_decision_ref,v_decision_version,v_decision_ref,v_decision_version,v_source_locator);
    EXCEPTION WHEN check_violation THEN
        v_rejected:=position('AccountId must match' IN SQLERRM)>0;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'Migration 0064 accepted an incorrect AccountId.';
    END IF;

    -- Stale definition versions cannot be bound.
    v_rejected:=false;
    BEGIN
        INSERT INTO accounting.coa_owner_decision_field_bindings
            (catalog_version,source_id,conflict_id,account_code,account_id,definition_version,
             field_name,expected_value,decision_ref,decision_version,source_ref,source_version,source_locator)
        VALUES
            (v_catalog_version,v_source_id,v_conflict_id,'110701',v_account_id,v_version-1,
             'AccountClass','"STALE"'::jsonb,
             v_decision_ref,v_decision_version,v_decision_ref,v_decision_version,v_source_locator);
    EXCEPTION WHEN check_violation THEN
        v_rejected:=position('latest immutable AccountDefinition version' IN SQLERRM)>0;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'Migration 0064 accepted a stale AccountDefinition version.';
    END IF;

    -- Source locator is exact; a caller cannot substitute a nearby paragraph or path.
    v_rejected:=false;
    BEGIN
        INSERT INTO accounting.coa_owner_decision_field_bindings
            (catalog_version,source_id,conflict_id,account_code,account_id,definition_version,
             field_name,expected_value,decision_ref,decision_version,source_ref,source_version,source_locator)
        VALUES
            (v_catalog_version,v_source_id,v_conflict_id,'110701',v_account_id,v_version,
             'AccountClass','"BAD-LOCATOR"'::jsonb,
             v_decision_ref,v_decision_version,v_decision_ref,v_decision_version,v_source_locator||'/altered');
    EXCEPTION WHEN check_violation THEN
        v_rejected:=position('exact SHA-pinned immutable source and locator' IN SQLERRM)>0;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'Migration 0064 accepted a changed source locator.';
    END IF;

    -- A decision without the exact current ConflictId × AccountCode binding is rejected.
    v_rejected:=false;
    BEGIN
        INSERT INTO accounting.coa_owner_decision_field_bindings
            (catalog_version,source_id,conflict_id,account_code,account_id,definition_version,
             field_name,expected_value,decision_ref,decision_version,source_ref,source_version,source_locator)
        VALUES
            (v_catalog_version,v_source_id,'NOT-A-REAL-CONFLICT','110701',v_account_id,v_version,
             'AccountClass','"UNALLOWLISTED"'::jsonb,
             v_decision_ref,v_decision_version,v_decision_ref,v_decision_version,v_source_locator);
    EXCEPTION WHEN check_violation THEN
        v_rejected:=position('conflict evidence row is missing' IN SQLERRM)>0;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'Migration 0064 did not reject the non-allowlisted ConflictId through the exact conflict-evidence guard.';
    END IF;

    -- UPDATE, DELETE and TRUNCATE are rejected by database triggers.
    v_rejected:=false;
    BEGIN
        UPDATE accounting.coa_owner_decision_field_bindings
           SET expected_value='"MUTATED"'::jsonb
         WHERE account_code='110701' AND definition_version=v_version AND field_name='AccountClass';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN
        v_rejected:=position('append-only' IN SQLERRM)>0;
    END;
    IF NOT v_rejected THEN RAISE EXCEPTION 'Migration 0064 accepted UPDATE.'; END IF;

    v_rejected:=false;
    BEGIN
        DELETE FROM accounting.coa_owner_decision_field_bindings
         WHERE account_code='110701' AND definition_version=v_version AND field_name='AccountClass';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN
        v_rejected:=position('append-only' IN SQLERRM)>0;
    END;
    IF NOT v_rejected THEN RAISE EXCEPTION 'Migration 0064 accepted DELETE.'; END IF;

    v_rejected:=false;
    BEGIN
        TRUNCATE accounting.coa_owner_decision_field_bindings;
    EXCEPTION WHEN object_not_in_prerequisite_state THEN
        v_rejected:=position('append-only' IN SQLERRM)>0;
    END;
    IF NOT v_rejected THEN RAISE EXCEPTION 'Migration 0064 accepted TRUNCATE.'; END IF;

    IF (SELECT count(*) FROM accounting.coa_account_class_vocabulary)<>0
       OR (SELECT count(*) FROM accounting.coa_current_account_class_vocabulary)<>0 THEN
        RAISE EXCEPTION 'Migration 0064 must not seed or infer AccountClass vocabulary values.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_account_canonical_field_evidence e
         JOIN accounting.coa_current_account_definitions d
           ON d.account_code=e.account_code AND d.definition_version=e.definition_version
        WHERE e.field_name='AccountClass' AND e.field_status='UNRESOLVED')<>81 THEN
        RAISE EXCEPTION 'All 81 AccountClass rows must remain UNRESOLVED until explicit Owner + Architecture approval.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_current_account_definitions
         WHERE posting_eligibility='BLOCKED' AND postable IS NOT TRUE AND direct_posting_allowed IS NOT TRUE)<>81
       OR (SELECT count(*) FROM accounting.coa_financial_events
            WHERE disposition IN ('POSTING_BLOCKED','SCOPE_BLOCKED_R1'))<>39
       OR EXISTS (SELECT 1 FROM accounting.posting_rule_versions WHERE status='ACCEPTED')
       OR EXISTS (SELECT 1 FROM accounting.posting_source_module_registry WHERE status='ACTIVE') THEN
        RAISE EXCEPTION 'Migration 0064 changed the fail-closed 81-account/39-event Posting boundary.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM pg_class c
          JOIN pg_namespace n ON n.oid=c.relnamespace
          CROSS JOIN LATERAL aclexplode(COALESCE(c.relacl,acldefault('r',c.relowner))) a
         WHERE n.nspname='accounting'
           AND c.relname IN ('coa_owner_decision_field_bindings','coa_account_class_vocabulary')
           AND a.grantee=0
           AND a.privilege_type IN ('SELECT','INSERT','UPDATE','DELETE','TRUNCATE')
    ) THEN
        RAISE EXCEPTION 'Migration 0064 must not grant PUBLIC access to owner evidence or the class vocabulary.';
    END IF;
END;
$proof$;

ROLLBACK;
