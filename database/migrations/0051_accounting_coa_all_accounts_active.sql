-- Migration 0051: activate lifecycle status for all 81 usable COA accounts.
-- This is an append-only lifecycle-only version promotion. Canonical decisions and
-- all Posting gates remain unchanged. Prohibited identifier 110809 is excluded.


LOCK TABLE accounting.coa_account_registry,
           accounting.coa_decision_evidence,
           accounting.coa_account_definitions,
           accounting.coa_account_definition_sources,
           accounting.coa_account_definition_history,
           accounting.coa_account_decision_links,
           accounting.coa_account_canonical_feature_evidence
    IN SHARE ROW EXCLUSIVE MODE;

DO $preflight$
DECLARE
    v_accounts integer;
    v_current integer;
    v_features integer;
BEGIN
    IF to_regclass('accounting.coa_account_registry') IS NULL
       OR to_regclass('accounting.coa_account_definitions') IS NULL
       OR to_regclass('accounting.coa_account_definition_sources') IS NULL
       OR to_regclass('accounting.coa_account_definition_history') IS NULL
       OR to_regclass('accounting.coa_account_decision_links') IS NULL
       OR to_regclass('accounting.coa_account_canonical_feature_evidence') IS NULL
       OR to_regclass('accounting.coa_current_account_definitions') IS NULL THEN
        RAISE EXCEPTION 'Migration 0051 requires the complete versioned COA schema through Migration 0047.'
            USING ERRCODE='55000';
    END IF;

    SELECT count(*) INTO v_accounts
      FROM accounting.coa_account_registry
     WHERE record_kind='ACCOUNT' AND account_id IS NOT NULL AND account_code<>'110809';
    SELECT count(*) INTO v_current FROM accounting.coa_current_account_definitions;
    SELECT count(*) INTO v_features
      FROM accounting.coa_current_account_definitions d
      JOIN accounting.coa_account_canonical_feature_evidence f
        ON f.account_code=d.account_code AND f.definition_version=d.definition_version;

    IF v_accounts<>81 OR v_current<>81 OR v_features<>972
       OR (SELECT count(*) FROM accounting.coa_account_registry
            WHERE account_code='110809' AND record_kind='PROHIBITED_IDENTIFIER' AND account_id IS NULL)<>1
       OR EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE account_code='110809')
       OR EXISTS (SELECT 1 FROM accounting.coa_decision_evidence
                   WHERE decision_ref='COA-OWNER-ACTIVATE-ALL-81-20261226' AND decision_version=1)
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_definitions
            WHERE posting_eligibility<>'BLOCKED'
               OR postable IS TRUE
               OR direct_posting_allowed IS TRUE
       )
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_definitions d
            WHERE (SELECT count(*) FROM accounting.coa_account_canonical_feature_evidence f
                    WHERE f.account_code=d.account_code
                      AND f.definition_version=d.definition_version)<>12
       )
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions
            WHERE account_code='5106' AND definition_version=4
              AND nature='Expense' AND normal_balance='DEBIT'
              AND account_status='UNRESOLVED' AND canonical_status='DESIGN_ONLY'
              AND release_scope='UNASSIGNED' AND posting_eligibility='BLOCKED'
              AND postable IS FALSE AND direct_posting_allowed IS FALSE
              AND effective_from IS NULL AND effective_to IS NULL)<>1 THEN
        RAISE EXCEPTION 'Migration 0051 refuses an incomplete or already-modified 81-account COA baseline.'
            USING ERRCODE='55000';
    END IF;
END;
$preflight$;


-- Migration 0040 originally required 5106 to remain UNRESOLVED forever. The
-- Product Owner has now approved only the independent lifecycle-status promotion
-- in Migration 0051. Keep the approved Expense/Debit design evidence and all
-- DESIGN_ONLY / no-Posting restrictions, while allowing ACTIVE only for v5
-- with the exact Migration 0051 Owner decision and the immutable unresolved v4.
CREATE OR REPLACE FUNCTION accounting.coa_require_5106_design_attribute_evidence()
RETURNS trigger
LANGUAGE plpgsql
SET search_path=pg_catalog
AS $function$
BEGIN
    IF NEW.account_code='5106' AND NEW.definition_version >= 3 THEN
        IF NEW.nature IS DISTINCT FROM 'Expense'
           OR NEW.normal_balance IS DISTINCT FROM 'DEBIT'
           OR NOT EXISTS (
               SELECT 1
                 FROM accounting.coa_account_definition_sources s
                WHERE s.account_code=NEW.account_code
                  AND s.definition_version=NEW.definition_version
                  AND s.attribute_name='nature'
                  AND s.source_kind='OWNER_DECISION'
                  AND s.evidence_status='OWNER_DECISION_REFERENCE'
                  AND s.source_ref='COA-5106-NATURE-OWNER-DECISION-002'
                  AND s.source_version=1
                  AND s.decision_version=1
                  AND s.source_value=to_jsonb(NEW.nature)
                  AND s.decision_ref='COA-5106-NATURE-OWNER-DECISION-002'
           )
           OR NOT EXISTS (
               SELECT 1
                 FROM accounting.coa_account_definition_sources s
                WHERE s.account_code=NEW.account_code
                  AND s.definition_version=NEW.definition_version
                  AND s.attribute_name='normal_balance'
                  AND s.source_kind='OWNER_DECISION'
                  AND s.evidence_status='OWNER_DECISION_REFERENCE'
                  AND s.source_ref='COA-5106-NATURE-OWNER-DECISION-002'
                  AND s.source_version=1
                  AND s.decision_version=1
                  AND s.source_value=to_jsonb(NEW.normal_balance)
                  AND s.decision_ref='COA-5106-NATURE-OWNER-DECISION-002'
           ) THEN
            RAISE EXCEPTION 'COA 5106 design attributes require exact owner evidence for Expense/Debit and preserved design values.'
                USING ERRCODE='23514';
        END IF;

        IF NEW.account_status='UNRESOLVED' THEN
            IF NOT EXISTS (
                SELECT 1
                  FROM accounting.coa_account_definition_sources s
                 WHERE s.account_code=NEW.account_code
                   AND s.definition_version=NEW.definition_version
                   AND s.attribute_name='account_status'
                   AND s.source_kind='CONTROLLED_WORKPAPER'
                   AND s.evidence_status='UNRESOLVED'
                   AND s.source_ref='COA-STATUS-0039-RESERVATION'
                   AND s.source_version=1
                   AND s.source_value=to_jsonb(NEW.account_status)
                   AND s.decision_ref IS NULL
                   AND s.decision_version IS NULL
            ) THEN
                RAISE EXCEPTION 'COA 5106 unresolved lifecycle status requires its exact original controlled-workpaper evidence.'
                    USING ERRCODE='23514';
            END IF;
        ELSIF NEW.definition_version=5 AND NEW.account_status='ACTIVE' THEN
            IF NOT EXISTS (
                SELECT 1
                  FROM accounting.coa_decision_evidence e
                 WHERE e.decision_ref='COA-OWNER-ACTIVATE-ALL-81-20261226'
                   AND e.decision_version=1
                   AND e.evidence_status='OWNER_DECISION_RECORDED'
            )
            OR NOT EXISTS (
                SELECT 1
                  FROM accounting.coa_account_definition_sources s
                 WHERE s.account_code=NEW.account_code
                   AND s.definition_version=NEW.definition_version
                   AND s.attribute_name='account_status'
                   AND s.source_kind='OWNER_DECISION'
                   AND s.evidence_status='OWNER_DECISION_REFERENCE'
                   AND s.source_ref='COA-OWNER-ACTIVATE-ALL-81-20261226'
                   AND s.source_version=1
                   AND s.source_value=to_jsonb('ACTIVE'::text)
                   AND s.decision_ref='COA-OWNER-ACTIVATE-ALL-81-20261226'
                   AND s.decision_version=1
            )
            OR NOT EXISTS (
                SELECT 1
                  FROM accounting.coa_account_definitions prior
                 WHERE prior.account_code='5106'
                   AND prior.definition_version=4
                   AND prior.nature='Expense'
                   AND prior.normal_balance='DEBIT'
                   AND prior.account_status='UNRESOLVED'
                   AND prior.canonical_status='DESIGN_ONLY'
                   AND prior.release_scope='UNASSIGNED'
                   AND prior.posting_eligibility='BLOCKED'
                   AND prior.postable IS FALSE
                   AND prior.direct_posting_allowed IS FALSE
                   AND prior.effective_from IS NULL
                   AND prior.effective_to IS NULL
            ) THEN
                RAISE EXCEPTION 'COA 5106 ACTIVE lifecycle promotion requires the exact Migration 0051 Owner decision and preserved immutable v4 design baseline.'
                    USING ERRCODE='23514';
            END IF;
        ELSE
            RAISE EXCEPTION 'COA 5106 lifecycle status is not authorized by the immutable design or Migration 0051 Owner decision.'
                USING ERRCODE='23514';
        END IF;

        IF NEW.canonical_status<>'DESIGN_ONLY'
           OR NEW.release_scope<>'UNASSIGNED'
           OR NEW.posting_eligibility<>'BLOCKED'
           OR NEW.postable IS NOT FALSE
           OR NEW.direct_posting_allowed IS NOT FALSE
           OR NEW.effective_from IS NOT NULL
           OR NEW.effective_to IS NOT NULL THEN
            RAISE EXCEPTION 'COA 5106 design attributes must remain DESIGN_ONLY, unassigned, blocked and without effective dates.'
                USING ERRCODE='23514';
        END IF;
    END IF;
    RETURN NULL;
END;
$function$;


INSERT INTO accounting.coa_decision_evidence
    (decision_ref,decision_version,evidence_status,source_ref,source_sha256,source_blob_sha,evidence_locator)
VALUES
    ('COA-OWNER-ACTIVATE-ALL-81-20261226',1,'OWNER_DECISION_RECORDED',
     'docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md',NULL,NULL,
     'Product Owner explicit implementation authorization, 2026-12-26: set account_status=ACTIVE for all 81 usable ACCOUNT records; preserve canonical status and Posting restrictions; exclude prohibited 110809.');

-- The complete previous immutable row is copied through the table composite type;
-- only version, lifecycle status, reason and creation timestamp are changed.
INSERT INTO accounting.coa_account_definitions
SELECT (jsonb_populate_record(
    NULL::accounting.coa_account_definitions,
    to_jsonb(d) || jsonb_build_object(
        'definition_version',d.definition_version+1,
        'account_status','ACTIVE',
        'definition_reason',
            'Migration 0051: Product Owner authorized lifecycle activation for all 81 usable COA accounts. All canonical attributes, canonical_status, release_scope and Posting blocks are preserved.',
        'created_at_utc',clock_timestamp()
    )
)).*
FROM accounting.coa_current_account_definitions d
JOIN accounting.coa_account_registry r
  ON r.account_code=d.account_code
 AND r.record_kind='ACCOUNT'
 AND r.account_id IS NOT NULL
ORDER BY d.account_code;

-- Preserve all prior source facts at the new immutable definition version.
-- The account_status fact is replaced with the exact owner decision below.
INSERT INTO accounting.coa_account_definition_sources
    (account_code,definition_version,attribute_name,source_kind,evidence_status,
     source_ref,source_version,source_locator,source_value,decision_ref,decision_version)
SELECT s.account_code,d.definition_version,s.attribute_name,s.source_kind,s.evidence_status,
       s.source_ref,s.source_version,s.source_locator,s.source_value,s.decision_ref,s.decision_version
  FROM accounting.coa_account_definition_sources s
  JOIN accounting.coa_current_account_definitions d
    ON d.account_code=s.account_code
   AND d.definition_version=s.definition_version+1
 WHERE s.attribute_name<>'account_status'
 ORDER BY s.account_code,s.attribute_name,s.source_ref;

INSERT INTO accounting.coa_account_definition_sources
    (account_code,definition_version,attribute_name,source_kind,evidence_status,
     source_ref,source_version,source_locator,source_value,decision_ref,decision_version)
SELECT d.account_code,d.definition_version,'account_status','OWNER_DECISION',
       'OWNER_DECISION_REFERENCE','COA-OWNER-ACTIVATE-ALL-81-20261226',1,
       'Product Owner authorization 2026-12-26: all 81 usable ACCOUNT lifecycle statuses ACTIVE',
       to_jsonb('ACTIVE'::text),'COA-OWNER-ACTIVATE-ALL-81-20261226',1
  FROM accounting.coa_current_account_definitions d
 ORDER BY d.account_code;

INSERT INTO accounting.coa_account_decision_links
    (account_code,decision_ref,decision_version,link_basis)
SELECT account_code,'COA-OWNER-ACTIVATE-ALL-81-20261226',1,
       'Product Owner authorized lifecycle-only activation in Migration 0051; canonical attributes and Posting gates remain unchanged.'
  FROM accounting.coa_current_account_definitions
 ORDER BY account_code;

-- Carry forward all immutable canonical feature evidence. LifecycleStatus is
-- replaced with a VERIFIED value backed by the exact new owner-decision source.
INSERT INTO accounting.coa_account_canonical_feature_evidence
    (account_code,definition_version,feature_name,feature_status,canonical_value,candidate_value,
     source_kind,source_evidence_status,source_ref,source_version,source_locator,
     decision_ref,decision_version,rationale)
SELECT f.account_code,d.definition_version,f.feature_name,f.feature_status,
       f.canonical_value,f.candidate_value,f.source_kind,f.source_evidence_status,
       f.source_ref,f.source_version,f.source_locator,f.decision_ref,f.decision_version,f.rationale
  FROM accounting.coa_account_canonical_feature_evidence f
  JOIN accounting.coa_current_account_definitions d
    ON d.account_code=f.account_code
   AND d.definition_version=f.definition_version+1
 WHERE f.feature_name<>'LifecycleStatus'
 ORDER BY f.account_code,f.feature_name;

INSERT INTO accounting.coa_account_canonical_feature_evidence
    (account_code,definition_version,feature_name,feature_status,canonical_value,candidate_value,
     source_kind,source_evidence_status,source_ref,source_version,source_locator,
     decision_ref,decision_version,rationale)
SELECT d.account_code,d.definition_version,'LifecycleStatus','VERIFIED',
       to_jsonb('ACTIVE'::text),NULL,'OWNER_DECISION','OWNER_DECISION_REFERENCE',
       'COA-OWNER-ACTIVATE-ALL-81-20261226',1,
       'Product Owner authorization 2026-12-26: lifecycle status ACTIVE',
       'COA-OWNER-ACTIVATE-ALL-81-20261226',1,NULL
  FROM accounting.coa_current_account_definitions d
 ORDER BY d.account_code;

DO $verification$
DECLARE
    v_active integer;
    v_new_versions integer;
    v_history integer;
    v_status_sources integer;
    v_links integer;
    v_features integer;
BEGIN
    SELECT count(*) INTO v_active
      FROM accounting.coa_current_account_definitions
     WHERE account_status='ACTIVE';
    SELECT count(*) INTO v_new_versions
      FROM accounting.coa_account_definitions d
      JOIN accounting.coa_account_registry r
        ON r.account_code=d.account_code AND r.record_kind='ACCOUNT'
     WHERE d.definition_version=(
         SELECT max(x.definition_version) FROM accounting.coa_account_definitions x
          WHERE x.account_code=d.account_code
     ) AND d.account_status='ACTIVE';
    SELECT count(*) INTO v_history
      FROM accounting.coa_account_definition_history h
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=h.account_code AND d.definition_version=h.definition_version;
    SELECT count(*) INTO v_status_sources
      FROM accounting.coa_current_account_definitions d
      JOIN accounting.coa_account_definition_sources s
        ON s.account_code=d.account_code AND s.definition_version=d.definition_version
     WHERE s.attribute_name='account_status'
       AND s.source_ref='COA-OWNER-ACTIVATE-ALL-81-20261226'
       AND s.source_value=to_jsonb('ACTIVE'::text)
       AND s.decision_ref='COA-OWNER-ACTIVATE-ALL-81-20261226';
    SELECT count(*) INTO v_links
      FROM accounting.coa_account_decision_links
     WHERE decision_ref='COA-OWNER-ACTIVATE-ALL-81-20261226' AND decision_version=1;
    SELECT count(*) INTO v_features
      FROM accounting.coa_account_canonical_feature_evidence f
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=f.account_code AND d.definition_version=f.definition_version
     WHERE f.feature_name='LifecycleStatus' AND f.feature_status='VERIFIED'
       AND f.canonical_value=to_jsonb('ACTIVE'::text)
       AND f.source_ref='COA-OWNER-ACTIVATE-ALL-81-20261226';

    IF v_active<>81 OR v_new_versions<>81 OR v_history<>81
       OR v_status_sources<>81 OR v_links<>81 OR v_features<>81
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_definitions
            WHERE account_status IS DISTINCT FROM 'ACTIVE'
       )
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_definitions
            WHERE posting_eligibility<>'BLOCKED'
               OR postable IS TRUE
               OR direct_posting_allowed IS TRUE
       )
       OR EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE account_code='110809')
       OR (SELECT count(*) FROM accounting.coa_account_registry
            WHERE account_code='110809' AND record_kind='PROHIBITED_IDENTIFIER' AND account_id IS NULL)<>1 THEN
        RAISE EXCEPTION 'Migration 0051 verification failed: active %, latest %, history %, status sources %, decision links %, lifecycle features %.',
            v_active,v_new_versions,v_history,v_status_sources,v_links,v_features
            USING ERRCODE='55000';
    END IF;
END;
$verification$;

