-- Migration 0062 stale-evidence race loser.
-- The shell starts this psql session while concurrency-first holds the shared
-- (hashtext('110701'),370037) transaction lock after appending DefinitionVersion+1.
-- This session captures the current version and exact allowlisted tuple before
-- waiting on that lock; MVCC keeps the winner's uncommitted append invisible here.

CREATE TEMP TABLE coa_0062_stale_evidence_snapshot ON COMMIT PRESERVE ROWS AS
SELECT l.catalog_version,l.source_id,l.conflict_id,l.account_code,l.account_id,
       d.definition_version,l.decision_ref,l.decision_version,l.resolution_status,
       l.entry_snapshot AS resolution_snapshot,
       (SELECT count(*)::integer FROM accounting.coa_conflict_resolution_evidence e
         WHERE e.catalog_version=l.catalog_version AND e.source_id=l.source_id
           AND e.conflict_id=l.conflict_id AND e.account_code=l.account_code
           AND e.decision_ref=l.decision_ref AND e.decision_version=l.decision_version) AS prior_evidence_count,
       (SELECT max(e.definition_version) FROM accounting.coa_conflict_resolution_evidence e
         WHERE e.catalog_version=l.catalog_version AND e.source_id=l.source_id
           AND e.conflict_id=l.conflict_id AND e.account_code=l.account_code
           AND e.decision_ref=l.decision_ref AND e.decision_version=l.decision_version) AS prior_max_evidence_version
  FROM accounting.coa_conflict_catalog_account_links l
  JOIN accounting.coa_current_account_definitions d ON d.account_code=l.account_code
 WHERE l.catalog_version=1 AND l.conflict_id='COA-110701-TAX-ROLE'
   AND l.account_code='110701'
 LIMIT 1;

DO $stale_evidence_race$
DECLARE
    v_seed record;
    v_current_version integer;
    v_evidence_count integer;
    v_evidence_max integer;
BEGIN
    SELECT * INTO v_seed FROM pg_temp.coa_0062_stale_evidence_snapshot;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Migration 0062 concurrency fixture could not capture pre-append current DefinitionVersion and allowlist tuple.';
    END IF;
    BEGIN
        INSERT INTO accounting.coa_conflict_resolution_evidence
            (catalog_version,source_id,conflict_id,account_code,account_id,definition_version,
             decision_ref,decision_version,resolution_status,resolution_snapshot)
        VALUES
            (v_seed.catalog_version,v_seed.source_id,v_seed.conflict_id,v_seed.account_code,
             v_seed.account_id,v_seed.definition_version,v_seed.decision_ref,v_seed.decision_version,
             v_seed.resolution_status,v_seed.resolution_snapshot);
        RAISE EXCEPTION 'Migration 0062 race accepted stale evidence after a concurrent AccountDefinition append.' USING ERRCODE='P0001';
    EXCEPTION WHEN SQLSTATE '23514' THEN
        IF position('exact latest immutable AccountDefinition version' IN SQLERRM)=0 THEN RAISE; END IF;
    END;
    SELECT definition_version INTO v_current_version
      FROM accounting.coa_current_account_definitions WHERE account_code='110701';
    SELECT count(*)::integer,max(definition_version)
      INTO v_evidence_count,v_evidence_max
      FROM accounting.coa_conflict_resolution_evidence
     WHERE catalog_version=v_seed.catalog_version AND source_id=v_seed.source_id
       AND conflict_id=v_seed.conflict_id AND account_code=v_seed.account_code
       AND decision_ref=v_seed.decision_ref AND decision_version=v_seed.decision_version;
    IF v_current_version<>v_seed.definition_version+1
       OR v_evidence_count<>v_seed.prior_evidence_count
       OR v_evidence_max IS DISTINCT FROM v_seed.prior_max_evidence_version
       OR EXISTS (
           SELECT 1 FROM accounting.coa_conflict_resolution_evidence
            WHERE catalog_version=v_seed.catalog_version AND source_id=v_seed.source_id
              AND conflict_id=v_seed.conflict_id AND account_code=v_seed.account_code
              AND decision_ref=v_seed.decision_ref AND decision_version=v_seed.decision_version
              AND definition_version=v_current_version
       ) THEN
        RAISE EXCEPTION 'Migration 0062 concurrency proof did not serialize AccountDefinition append and stale evidence rejection.';
    END IF;
    RAISE NOTICE 'PASS: Migration 0062 stale evidence waited for the shared account lock and was rejected after DefinitionVersion advanced.';
END;
$stale_evidence_race$;
