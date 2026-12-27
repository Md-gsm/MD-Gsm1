-- Migration 0054: version the 81-account Canonical baseline and expose fail-closed channel dispositions.
-- This migration records only evidence-backed values already present in immutable v5.
-- It does not infer missing attributes, create Posting authority, or copy Opening Balance ALLOW.
-- Opening eligibility remains solely owned by opening_balance_account_eligibility (Migration 0050).

LOCK TABLE accounting.coa_account_registry,
           accounting.coa_decision_evidence,
           accounting.coa_account_definitions,
           accounting.coa_account_definition_sources,
           accounting.coa_account_definition_history,
           accounting.coa_account_canonical_feature_evidence,
           accounting.opening_balance_account_eligibility,
           accounting.posting_rule_versions,
           accounting.posting_source_module_registry
    IN SHARE ROW EXCLUSIVE MODE;

DO $preflight$
BEGIN
    IF to_regclass('accounting.coa_account_registry') IS NULL
       OR to_regclass('accounting.coa_account_definitions') IS NULL
       OR to_regclass('accounting.coa_current_account_definitions') IS NULL
       OR to_regclass('accounting.coa_account_definition_sources') IS NULL
       OR to_regclass('accounting.coa_account_definition_history') IS NULL
       OR to_regclass('accounting.coa_account_canonical_feature_evidence') IS NULL
       OR to_regclass('accounting.coa_current_account_canonical_features') IS NULL
       OR to_regclass('accounting.coa_account_hierarchy_nodes') IS NULL
       OR to_regclass('accounting.opening_balance_account_eligibility') IS NULL
       OR to_regclass('accounting.posting_rule_versions') IS NULL
       OR to_regclass('accounting.posting_source_module_registry') IS NULL THEN
        RAISE EXCEPTION 'Migration 0054 requires Accounting COA 0037-0053 and the single Opening Balance eligibility authority.'
            USING ERRCODE='55000';
    END IF;

    IF to_regclass('accounting.coa_account_channel_dispositions') IS NOT NULL
       OR to_regclass('accounting.coa_current_account_canonical_completion') IS NOT NULL THEN
        RAISE EXCEPTION 'Migration 0054 objects already exist; refusing ambiguous partial application.'
            USING ERRCODE='23505';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_account_registry
         WHERE record_kind='ACCOUNT' AND account_id IS NOT NULL AND account_code<>'110809')<>81 THEN
        RAISE EXCEPTION '0054 baseline mismatch: usable account registry count is not 81.' USING ERRCODE='55000';
    END IF;
    IF (SELECT count(*) FROM accounting.coa_current_account_definitions)<>81 THEN
        RAISE EXCEPTION '0054 baseline mismatch: current definition count is not 81.' USING ERRCODE='55000';
    END IF;
    IF (SELECT count(*) FROM accounting.coa_current_account_definitions
         WHERE account_status='ACTIVE'
           AND posting_eligibility='BLOCKED' AND postable IS NOT TRUE
           AND direct_posting_allowed IS NOT TRUE)<>81 THEN
        RAISE EXCEPTION '0054 baseline mismatch: current definitions are not all ACTIVE and globally blocked.' USING ERRCODE='55000';
    END IF;
    IF (SELECT count(*) FROM accounting.coa_account_canonical_feature_evidence f
         JOIN accounting.coa_current_account_definitions d
           ON d.account_code=f.account_code AND d.definition_version=f.definition_version)<>972 THEN
        RAISE EXCEPTION '0054 baseline mismatch: current feature evidence count is not 972.' USING ERRCODE='55000';
    END IF;
    IF (SELECT count(*) FROM accounting.coa_current_account_definitions d
         WHERE (SELECT count(*) FROM accounting.coa_account_canonical_feature_evidence f
                 WHERE f.account_code=d.account_code
                   AND f.definition_version=d.definition_version)<>12)<>0 THEN
        RAISE EXCEPTION '0054 baseline mismatch: one or more accounts do not have exactly twelve feature evidence rows.' USING ERRCODE='55000';
    END IF;
    IF EXISTS (SELECT 1 FROM accounting.coa_account_registry
                WHERE account_code='110809' AND record_kind<>'PROHIBITED_IDENTIFIER') THEN
        RAISE EXCEPTION '0054 baseline mismatch: 110809 is not marked prohibited.' USING ERRCODE='55000';
    END IF;
    IF EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE account_code IN ('110809','2115'))
       OR EXISTS (SELECT 1 FROM accounting.coa_account_registry WHERE account_code='2115') THEN
        RAISE EXCEPTION '0054 baseline mismatch: prohibited 110809 or unapproved 2115 exists.' USING ERRCODE='55000';
    END IF;
    IF EXISTS (SELECT 1 FROM accounting.coa_current_account_definitions
                WHERE posting_eligibility<>'BLOCKED' OR postable IS TRUE OR direct_posting_allowed IS TRUE) THEN
        RAISE EXCEPTION '0054 baseline mismatch: one or more accounts have an open Posting gate.' USING ERRCODE='55000';
    END IF;
    IF EXISTS (SELECT 1 FROM accounting.coa_account_canonical_feature_evidence f
                JOIN accounting.coa_current_account_definitions d
                  ON d.account_code=f.account_code AND d.definition_version=f.definition_version
               WHERE f.account_code='5106' AND f.feature_name='Nature'
                 AND (f.feature_status<>'VERIFIED' OR f.canonical_value<>'"Expense"'::jsonb)) THEN
        RAISE EXCEPTION '0054 baseline mismatch: 5106 Nature is not verified Expense.' USING ERRCODE='55000';
    END IF;
    IF EXISTS (SELECT 1 FROM accounting.coa_account_canonical_feature_evidence f
                JOIN accounting.coa_current_account_definitions d
                  ON d.account_code=f.account_code AND d.definition_version=f.definition_version
               WHERE f.account_code='5106' AND f.feature_name='NormalBalance'
                 AND (f.feature_status<>'VERIFIED' OR f.canonical_value<>'"DEBIT"'::jsonb)) THEN
        RAISE EXCEPTION '0054 baseline mismatch: 5106 NormalBalance is not verified DEBIT.' USING ERRCODE='55000';
    END IF;
    IF EXISTS (SELECT 1 FROM accounting.coa_account_canonical_feature_evidence f
                JOIN accounting.coa_current_account_definitions d
                  ON d.account_code=f.account_code AND d.definition_version=f.definition_version
               WHERE f.account_code='110701' AND f.feature_name IN ('Nature','NormalBalance')
                 AND f.feature_status='VERIFIED') THEN
        RAISE EXCEPTION '0054 baseline mismatch: 110701 has a verified Nature/NormalBalance despite unresolved conflict.' USING ERRCODE='55000';
    END IF;
    IF EXISTS (SELECT 1 FROM accounting.posting_rule_versions WHERE status='ACCEPTED') THEN
        RAISE EXCEPTION '0054 baseline mismatch: an ACCEPTED Posting Rule exists.' USING ERRCODE='55000';
    END IF;
    IF EXISTS (SELECT 1 FROM accounting.posting_source_module_registry WHERE status='ACTIVE') THEN
        RAISE EXCEPTION '0054 baseline mismatch: an ACTIVE Posting source validator exists.' USING ERRCODE='55000';
    END IF;
END;
$preflight$;

-- Channel-level evidence is deliberately separate from Canonical attributes.
-- Only Manual and Automatic receive rows here. Opening Balance remains derived
-- from Migration 0050's single, version-bound eligibility table.
CREATE TABLE accounting.coa_account_channel_dispositions (
    account_code varchar(6) NOT NULL,
    definition_version integer NOT NULL CHECK (definition_version>0),
    channel text NOT NULL CHECK (channel IN ('MANUAL_JOURNAL','AUTOMATIC_POSTING')),
    disposition text NOT NULL CHECK (disposition='BLOCKED'),
    blocker_code text NOT NULL CHECK (btrim(blocker_code)<>''),
    rationale text NOT NULL CHECK (btrim(rationale)<>''),
    evidence_ref text NOT NULL CHECK (btrim(evidence_ref)<>''),
    evidence_locator text NOT NULL CHECK (btrim(evidence_locator)<>''),
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (account_code,definition_version,channel),
    FOREIGN KEY (account_code,definition_version)
        REFERENCES accounting.coa_account_definitions(account_code,definition_version) ON DELETE RESTRICT,
    CHECK (isfinite(recorded_at_utc))
);

CREATE FUNCTION accounting.coa_reject_channel_disposition_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path=pg_catalog
AS $$
BEGIN
    RAISE EXCEPTION 'COA channel dispositions are append-only; corrections require a new account definition version.'
        USING ERRCODE='55000';
END;
$$;

CREATE TRIGGER tr_coa_account_channel_dispositions_immutable
BEFORE UPDATE OR DELETE ON accounting.coa_account_channel_dispositions
FOR EACH ROW EXECUTE FUNCTION accounting.coa_reject_channel_disposition_mutation();

CREATE TRIGGER tr_coa_account_channel_dispositions_no_truncate
BEFORE TRUNCATE ON accounting.coa_account_channel_dispositions
FOR EACH STATEMENT EXECUTE FUNCTION accounting.coa_reject_channel_disposition_mutation();

-- Migration 0051's 5106 guard intentionally admitted ACTIVE only at v5.
-- Version 6 is an exact carry-forward of that same owner decision, not a new
-- lifecycle decision; preserve the exact source evidence and all DESIGN_ONLY blocks.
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
               SELECT 1 FROM accounting.coa_account_definition_sources s
                WHERE s.account_code=NEW.account_code
                  AND s.definition_version=NEW.definition_version
                  AND s.attribute_name='nature'
                  AND s.source_kind='OWNER_DECISION'
                  AND s.evidence_status='OWNER_DECISION_REFERENCE'
                  AND s.source_ref='COA-5106-NATURE-OWNER-DECISION-002'
                  AND s.source_version=1 AND s.decision_version=1
                  AND s.source_value=to_jsonb(NEW.nature)
                  AND s.decision_ref='COA-5106-NATURE-OWNER-DECISION-002'
           )
           OR NOT EXISTS (
               SELECT 1 FROM accounting.coa_account_definition_sources s
                WHERE s.account_code=NEW.account_code
                  AND s.definition_version=NEW.definition_version
                  AND s.attribute_name='normal_balance'
                  AND s.source_kind='OWNER_DECISION'
                  AND s.evidence_status='OWNER_DECISION_REFERENCE'
                  AND s.source_ref='COA-5106-NATURE-OWNER-DECISION-002'
                  AND s.source_version=1 AND s.decision_version=1
                  AND s.source_value=to_jsonb(NEW.normal_balance)
                  AND s.decision_ref='COA-5106-NATURE-OWNER-DECISION-002'
           ) THEN
            RAISE EXCEPTION 'COA 5106 design attributes require exact owner evidence for Expense/Debit.'
                USING ERRCODE='23514';
        END IF;

        IF NEW.account_status='UNRESOLVED' THEN
            IF NOT EXISTS (
                SELECT 1 FROM accounting.coa_account_definition_sources s
                 WHERE s.account_code=NEW.account_code
                   AND s.definition_version=NEW.definition_version
                   AND s.attribute_name='account_status'
                   AND s.source_kind='CONTROLLED_WORKPAPER'
                   AND s.evidence_status='UNRESOLVED'
                   AND s.source_ref='COA-STATUS-0039-RESERVATION'
                   AND s.source_version=1
                   AND s.source_value=to_jsonb(NEW.account_status)
                   AND s.decision_ref IS NULL AND s.decision_version IS NULL
            ) THEN
                RAISE EXCEPTION 'COA 5106 unresolved lifecycle status requires its exact controlled-workpaper evidence.'
                    USING ERRCODE='23514';
            END IF;
        ELSIF NEW.definition_version IN (5,6) AND NEW.account_status='ACTIVE' THEN
            IF NOT EXISTS (
                SELECT 1 FROM accounting.coa_decision_evidence e
                 WHERE e.decision_ref='COA-OWNER-ACTIVATE-ALL-81-20261226'
                   AND e.decision_version=1
                   AND e.evidence_status='OWNER_DECISION_RECORDED'
            )
            OR NOT EXISTS (
                SELECT 1 FROM accounting.coa_account_definition_sources s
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
                SELECT 1 FROM accounting.coa_account_definitions prior
                 WHERE prior.account_code='5106'
                   AND prior.definition_version=4
                   AND prior.nature='Expense' AND prior.normal_balance='DEBIT'
                   AND prior.account_status='UNRESOLVED'
                   AND prior.canonical_status='DESIGN_ONLY'
                   AND prior.release_scope='UNASSIGNED'
                   AND prior.posting_eligibility='BLOCKED'
                   AND prior.postable IS FALSE AND prior.direct_posting_allowed IS FALSE
                   AND prior.effective_from IS NULL AND prior.effective_to IS NULL
            ) THEN
                RAISE EXCEPTION 'COA 5106 ACTIVE lifecycle must retain the exact Migration 0051 Owner decision and immutable v4 design baseline.'
                    USING ERRCODE='23514';
            END IF;
        ELSE
            RAISE EXCEPTION 'COA 5106 lifecycle status is not authorized by immutable design or the exact Migration 0051 decision.'
                USING ERRCODE='23514';
        END IF;

        IF NEW.canonical_status<>'DESIGN_ONLY'
           OR NEW.release_scope<>'UNASSIGNED'
           OR NEW.posting_eligibility<>'BLOCKED'
           OR NEW.postable IS NOT FALSE
           OR NEW.direct_posting_allowed IS NOT FALSE
           OR NEW.effective_from IS NOT NULL
           OR NEW.effective_to IS NOT NULL THEN
            RAISE EXCEPTION 'COA 5106 must remain DESIGN_ONLY, unassigned, blocked and without effective dates.'
                USING ERRCODE='23514';
        END IF;
    END IF;
    RETURN NULL;
END;
$function$;

-- Append exactly one new definition version per usable account. No Canonical
-- value, lifecycle status, title, hierarchy, or Posting gate is inferred or changed.
INSERT INTO accounting.coa_account_definitions
SELECT (jsonb_populate_record(
    NULL::accounting.coa_account_definitions,
    to_jsonb(d) || jsonb_build_object(
        'definition_version',d.definition_version+1,
        'definition_reason',
            'Migration 0054: immutable Canonical evidence re-versioning and explicit fail-closed channel dispositions. Existing values and unresolved blockers are preserved without inference.',
        'created_at_utc',clock_timestamp()
    )
)).*
FROM accounting.coa_current_account_definitions d
JOIN accounting.coa_account_registry r
  ON r.account_code=d.account_code
 AND r.record_kind='ACCOUNT'
 AND r.account_id IS NOT NULL
 AND r.account_code<>'110809'
ORDER BY d.account_code;

-- A successful 0054 history row is not sufficient evidence of completion.
-- Fail the migration transaction unless the insert produced one new immutable
-- version for every usable account and the current view exposes those exact rows.
DO $versioned_definitions$
DECLARE
    v_new_rows integer;
    v_new_accounts integer;
    v_current_rows integer;
    v_wrong_next_version integer;
BEGIN
    SELECT count(*) INTO v_new_rows
      FROM accounting.coa_account_definitions
     WHERE definition_reason LIKE 'Migration 0054:%';

    SELECT count(DISTINCT account_code) INTO v_new_accounts
      FROM accounting.coa_account_definitions
     WHERE definition_reason LIKE 'Migration 0054:%';

    SELECT count(*) INTO v_current_rows
      FROM accounting.coa_current_account_definitions
     WHERE definition_reason LIKE 'Migration 0054:%';

    SELECT count(*) INTO v_wrong_next_version
      FROM accounting.coa_account_definitions d
      LEFT JOIN LATERAL (
          SELECT max(prior.definition_version) AS previous_version
            FROM accounting.coa_account_definitions prior
           WHERE prior.account_code=d.account_code
             AND prior.definition_version<d.definition_version
      ) prior ON true
     WHERE d.definition_reason LIKE 'Migration 0054:%'
       AND (prior.previous_version IS NULL
            OR d.definition_version<>prior.previous_version+1);

    IF v_new_rows<>81 OR v_new_accounts<>81 OR v_current_rows<>81 OR v_wrong_next_version<>0 THEN
        RAISE EXCEPTION
            'Migration 0054 must append one next-version definition for each of 81 accounts and expose all 81 as current; rows/accounts/current/invalid = %/%/%/%.',
            v_new_rows,v_new_accounts,v_current_rows,v_wrong_next_version
            USING ERRCODE='55000';
    END IF;
END;
$versioned_definitions$;

-- Copy every source fact byte/value-for-value to the new definition version.
INSERT INTO accounting.coa_account_definition_sources
    (account_code,definition_version,attribute_name,source_kind,evidence_status,
     source_ref,source_version,source_locator,source_value,decision_ref,decision_version)
SELECT s.account_code,d.definition_version,s.attribute_name,s.source_kind,s.evidence_status,
       s.source_ref,s.source_version,s.source_locator,s.source_value,s.decision_ref,s.decision_version
  FROM accounting.coa_account_definition_sources s
  JOIN accounting.coa_current_account_definitions d
    ON d.account_code=s.account_code
   AND d.definition_version=s.definition_version+1
 ORDER BY s.account_code,s.attribute_name,s.source_ref;

-- Carry forward all twelve canonical feature-evidence rows exactly. No candidate
-- snapshot is promoted to VERIFIED by this migration.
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
 ORDER BY f.account_code,f.feature_name;

-- Every account is explicitly blocked for manual entry absent an account-specific
-- owner decision and all direct-posting/SoD prerequisites.
INSERT INTO accounting.coa_account_channel_dispositions
    (account_code,definition_version,channel,disposition,blocker_code,rationale,evidence_ref,evidence_locator)
SELECT d.account_code,d.definition_version,'MANUAL_JOURNAL','BLOCKED',
       'NO_ACCOUNT_SPECIFIC_MANUAL_POSTING_AUTHORIZATION',
       'No accepted account-specific owner decision authorizes manual journal entry. Lifecycle ACTIVE and Canonical presence do not grant manual posting; account must remain blocked until an explicit, version-bound authorization and all leaf/Nature/NormalBalance/permission/SoD guards are proven.',
       'MDG-ACC-COA-81-CANONICAL-BASELINE-AUDIT-001',
       'v0.1 §1 and §3: Manual Journal eligibility is BLOCKED for all 81 accounts at the audited baseline.'
  FROM accounting.coa_current_account_definitions d
 ORDER BY d.account_code;

-- Automatic posting is not an account-wide permission. At this baseline there
-- are no ACCEPTED rules or ACTIVE source validators; every account is therefore
-- explicitly blocked until a particular event/line has all Migration 0053 gates.
INSERT INTO accounting.coa_account_channel_dispositions
    (account_code,definition_version,channel,disposition,blocker_code,rationale,evidence_ref,evidence_locator)
SELECT d.account_code,d.definition_version,'AUTOMATIC_POSTING','BLOCKED',
       'NO_ACCEPTED_RULE_OR_ACTIVE_SOURCE_VALIDATOR',
       'No ACCEPTED versioned Posting Rule and ACTIVE source validator exist in the baseline. Automatic eligibility is event/line-specific and cannot be granted at account level; all Migration 0053 source, rule, date, tax, COA and guard checks remain mandatory.',
       'MDG-ACC-COA-81-CANONICAL-BASELINE-AUDIT-001',
       'v0.1 §1: 0 Accepted Rules, 0 active source validators and 39 blocked FinancialEvents.'
  FROM accounting.coa_current_account_definitions d
 ORDER BY d.account_code;

-- The existing SELECT * definition view already resolves the newest immutable version.
-- Opening eligibility is projected only when the Migration 0050 row binds to that
-- exact current definition version; no duplicate Opening ALLOW table is created.
CREATE VIEW accounting.coa_current_account_canonical_completion AS
SELECT d.account_code,
       d.definition_version,
       d.account_status,
       d.canonical_status,
       d.account_class,
       d.nature,
       d.normal_balance,
       d.effective_from,
       d.effective_to,
       d.postable,
       d.direct_posting_allowed,
       d.subledger_contract,
       d.dimensions,
       d.tax_mode_constraint,
       d.recognition_rule,
       COALESCE(f.feature_evidence,'[]'::jsonb) AS feature_evidence,
       COALESCE(m.disposition,'BLOCKED') AS manual_journal_disposition,
       COALESCE(m.blocker_code,'NO_ACCOUNT_SPECIFIC_MANUAL_POSTING_AUTHORIZATION') AS manual_journal_blocker,
       COALESCE(o.disposition,'BLOCK') AS opening_balance_disposition,
       CASE WHEN o.disposition='ALLOW' THEN NULL
            WHEN o.disposition='BLOCK' THEN o.rationale
            ELSE 'No Migration 0050 eligibility row binds to the current account definition version.' END AS opening_balance_blocker,
       COALESCE(a.disposition,'BLOCKED') AS automatic_posting_disposition,
       COALESCE(a.blocker_code,'NO_ACCEPTED_RULE_OR_ACTIVE_SOURCE_VALIDATOR') AS automatic_posting_blocker,
       d.posting_eligibility,
       d.release_scope
  FROM accounting.coa_current_account_definitions d
  JOIN accounting.coa_account_registry r
    ON r.account_code=d.account_code
   AND r.record_kind='ACCOUNT'
   AND r.account_id IS NOT NULL
  LEFT JOIN LATERAL (
      SELECT jsonb_agg(jsonb_build_object(
          'featureName',e.feature_name,
          'featureStatus',e.feature_status,
          'canonicalValue',e.canonical_value,
          'candidateValue',e.candidate_value,
          'sourceRef',e.source_ref,
          'sourceVersion',e.source_version,
          'sourceLocator',e.source_locator,
          'decisionRef',e.decision_ref,
          'decisionVersion',e.decision_version,
          'rationale',e.rationale
      ) ORDER BY e.feature_name) AS feature_evidence
        FROM accounting.coa_account_canonical_feature_evidence e
       WHERE e.account_code=d.account_code
         AND e.definition_version=d.definition_version
  ) f ON true
  LEFT JOIN accounting.coa_account_channel_dispositions m
    ON m.account_code=d.account_code
   AND m.definition_version=d.definition_version
   AND m.channel='MANUAL_JOURNAL'
  LEFT JOIN LATERAL (
      SELECT e.disposition,e.rationale
        FROM accounting.opening_balance_account_eligibility e
       WHERE e.account_code=d.account_code
         AND e.account_definition_version=d.definition_version
       ORDER BY e.eligibility_version DESC
       LIMIT 1
  ) o ON true
  LEFT JOIN accounting.coa_account_channel_dispositions a
    ON a.account_code=d.account_code
   AND a.definition_version=d.definition_version
   AND a.channel='AUTOMATIC_POSTING'
 WHERE d.account_code<>'110809';

REVOKE ALL ON TABLE accounting.coa_account_channel_dispositions FROM PUBLIC;
REVOKE ALL ON TABLE accounting.coa_current_account_canonical_completion FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_reject_channel_disposition_mutation() FROM PUBLIC;

COMMENT ON TABLE accounting.coa_account_channel_dispositions IS
    'Immutable, definition-version-bound Manual Journal and Automatic Posting dispositions. This table cannot ALLOW either channel; opening eligibility remains solely in Migration 0050.';
COMMENT ON VIEW accounting.coa_current_account_canonical_completion IS
    'Read-only 81-account Canonical completion projection: twelve feature evidence rows, manual and automatic fail-closed dispositions, and Opening Balance eligibility from the single exact-version Migration 0050 authority.';

DO $verification$
DECLARE
    v_accounts integer;
    v_definitions integer;
    v_new_definitions integer;
    v_prior_preserved integer;
    v_features integer;
    v_channels integer;
    v_manual_blocked integer;
    v_automatic_blocked integer;
    v_projection integer;
BEGIN
    SELECT count(*) INTO v_accounts
      FROM accounting.coa_current_account_definitions;
    SELECT count(*) INTO v_definitions
      FROM accounting.coa_current_account_definitions
     WHERE account_status='ACTIVE' AND posting_eligibility='BLOCKED'
       AND postable IS NOT TRUE AND direct_posting_allowed IS NOT TRUE;
    SELECT count(*) INTO v_new_definitions
      FROM accounting.coa_current_account_definitions
     WHERE definition_reason LIKE 'Migration 0054:%';
    SELECT count(*) INTO v_prior_preserved
      FROM accounting.coa_current_account_definitions d
      JOIN accounting.coa_account_definitions prior
        ON prior.account_code=d.account_code
       AND prior.definition_version=d.definition_version-1
     WHERE (to_jsonb(d)-ARRAY['definition_version','definition_reason','created_at_utc'])
           IS NOT DISTINCT FROM
           (to_jsonb(prior)-ARRAY['definition_version','definition_reason','created_at_utc']);
    SELECT count(*) INTO v_features
      FROM accounting.coa_current_account_canonical_features f
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=f.account_code AND d.definition_version=f.definition_version;
    SELECT count(*) INTO v_channels
      FROM accounting.coa_account_channel_dispositions c
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=c.account_code AND d.definition_version=c.definition_version;
    SELECT count(*) INTO v_manual_blocked
      FROM accounting.coa_account_channel_dispositions
     WHERE channel='MANUAL_JOURNAL' AND disposition='BLOCKED'
       AND EXISTS (SELECT 1 FROM accounting.coa_current_account_definitions d
                    WHERE d.account_code=accounting.coa_account_channel_dispositions.account_code
                      AND d.definition_version=accounting.coa_account_channel_dispositions.definition_version);
    SELECT count(*) INTO v_automatic_blocked
      FROM accounting.coa_account_channel_dispositions
     WHERE channel='AUTOMATIC_POSTING' AND disposition='BLOCKED'
       AND EXISTS (SELECT 1 FROM accounting.coa_current_account_definitions d
                    WHERE d.account_code=accounting.coa_account_channel_dispositions.account_code
                      AND d.definition_version=accounting.coa_account_channel_dispositions.definition_version);
    SELECT count(*) INTO v_projection
      FROM accounting.coa_current_account_canonical_completion;

    IF v_accounts<>81 OR v_definitions<>81 OR v_new_definitions<>81 OR v_prior_preserved<>81 OR v_features<>972
       OR v_channels<>162 OR v_manual_blocked<>81
       OR v_automatic_blocked<>81 OR v_projection<>81
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_canonical_completion
            WHERE jsonb_array_length(feature_evidence)<>12
               OR manual_journal_disposition<>'BLOCKED'
               OR automatic_posting_disposition<>'BLOCKED'
               OR posting_eligibility<>'BLOCKED'
               OR postable IS TRUE OR direct_posting_allowed IS TRUE
       )
       OR EXISTS (
           SELECT 1 FROM accounting.coa_account_canonical_feature_evidence
            WHERE account_code='110701' AND definition_version=(SELECT definition_version FROM accounting.coa_current_account_definitions WHERE account_code='110701')
              AND feature_name IN ('Nature','NormalBalance')
              AND feature_status='VERIFIED'
       )
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_canonical_completion
            WHERE account_code='5106'
              AND (nature IS DISTINCT FROM 'Expense'
                   OR normal_balance IS DISTINCT FROM 'DEBIT'
                   OR canonical_status<>'DESIGN_ONLY'
                   OR release_scope<>'UNASSIGNED'
                   OR effective_from IS NOT NULL
                   OR postable IS TRUE
                   OR direct_posting_allowed IS TRUE)
       )
       OR EXISTS (SELECT 1 FROM accounting.coa_current_account_canonical_completion WHERE account_code='110809')
       OR EXISTS (SELECT 1 FROM accounting.coa_account_channel_dispositions
                   WHERE disposition<>'BLOCKED') THEN
        RAISE EXCEPTION 'Migration 0054 verification failed: accounts %, current blocked definitions %, current 0054 versions %, preserved prior snapshots %, feature evidence %, current channel dispositions %, manual blocked %, automatic blocked %, projection %.',
            v_accounts,v_definitions,v_new_definitions,v_prior_preserved,v_features,v_channels,v_manual_blocked,v_automatic_blocked,v_projection
            USING ERRCODE='55000';
    END IF;
END;
$verification$;
