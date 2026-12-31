-- Migration 0062 stale-evidence race loser.
-- The shell starts this psql session while concurrency-first holds the shared
-- (hashtext('110701'),370037) transaction lock after appending DefinitionVersion+1.
-- This session captures the prior exact evidence identity before waiting on that lock.

CREATE TEMP TABLE coa_0062_stale_evidence_snapshot ON COMMIT PRESERVE ROWS AS
SELECT evidence_id,catalog_version,source_id,conflict_id,account_code,account_id,
       definition_version,decision_ref,decision_version,resolution_status,resolution_snapshot
  FROM accounting.coa_conflict_resolution_evidence
 WHERE catalog_version=1
   AND conflict_id='COA-110701-TAX-ROLE'
   AND account_code='110701'
 ORDER BY definition_version DESC
 LIMIT 1;

DO $stale_evidence_race$
DECLARE
    v_seed record;
    v_current_version integer;
    v_evidence_version integer;
BEGIN
    SELECT * INTO v_seed FROM pg_temp.coa_0062_stale_evidence_snapshot;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Migration 0062 concurrency fixture could not capture the pre-append evidence version.';
    END IF;

    BEGIN
        INSERT INTO accounting.coa_conflict_resolution_evidence
            (catalog_version,source_id,conflict_id,account_code,account_id,definition_version,
             decision_ref,decision_version,resolution_status,resolution_snapshot)
        VALUES
            (v_seed.catalog_version,v_seed.source_id,v_seed.conflict_id,v_seed.account_code,
             v_seed.account_id,v_seed.definition_version,
             v_seed.decision_ref,v_seed.decision_version,v_seed.resolution_status,v_seed.resolution_snapshot);

        RAISE EXCEPTION 'Migration 0062 race accepted stale evidence after a concurrent AccountDefinition append.' USING ERRCODE='P0001';
    EXCEPTION WHEN SQLSTATE '23514' THEN
        IF position('exact latest immutable AccountDefinition version' IN SQLERRM)=0 THEN
            RAISE;
        END IF;
    END;

    SELECT definition_version INTO v_current_version
      FROM accounting.coa_current_account_definitions
     WHERE account_code='110701';
    SELECT max(definition_version) INTO v_evidence_version
      FROM accounting.coa_conflict_resolution_evidence
     WHERE catalog_version=1
       AND conflict_id='COA-110701-TAX-ROLE'
       AND account_code='110701';

    IF v_current_version<>v_seed.definition_version+1
       OR v_evidence_version<>v_seed.definition_version
       OR EXISTS (
           SELECT 1 FROM accounting.coa_conflict_resolution_evidence
            WHERE catalog_version=1
              AND conflict_id='COA-110701-TAX-ROLE'
              AND account_code='110701'
              AND definition_version=v_current_version
       ) THEN
        RAISE EXCEPTION 'Migration 0062 concurrency proof did not serialize the AccountDefinition append and stale evidence rejection.';
    END IF;

    RAISE NOTICE 'PASS: Migration 0062 stale evidence waited for the shared account lock and was rejected after DefinitionVersion advanced.';
END;
$stale_evidence_race$;
