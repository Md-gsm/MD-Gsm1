DO $coa_0051$
DECLARE
    v_accounts integer;
    v_active integer;
    v_history integer;
    v_sources integer;
    v_links integer;
    v_features integer;
BEGIN
    SELECT count(*) INTO v_accounts FROM accounting.coa_account_registry
     WHERE record_kind='ACCOUNT' AND account_id IS NOT NULL;
    SELECT count(*) INTO v_active FROM accounting.coa_current_account_definitions
     WHERE account_status='ACTIVE';
    SELECT count(*) INTO v_history FROM accounting.coa_account_definition_history h
     JOIN accounting.coa_current_account_definitions d
       ON d.account_code=h.account_code AND d.definition_version=h.definition_version;
    SELECT count(*) INTO v_sources FROM accounting.coa_current_account_definitions d
     JOIN accounting.coa_account_definition_sources s
       ON s.account_code=d.account_code AND s.definition_version=d.definition_version
     WHERE s.attribute_name='account_status'
       AND s.source_ref='COA-OWNER-ACTIVATE-ALL-81-20261226'
       AND s.source_value=to_jsonb('ACTIVE'::text)
       AND s.decision_ref='COA-OWNER-ACTIVATE-ALL-81-20261226';
    SELECT count(*) INTO v_links FROM accounting.coa_account_decision_links
     WHERE decision_ref='COA-OWNER-ACTIVATE-ALL-81-20261226' AND decision_version=1;
    -- Count immutable Migration 0051 evidence across all versions. Later concurrency
    -- fixtures may append BLOCKED evidence snapshots, but cannot rewrite the
    -- original verified ACTIVE lifecycle activation evidence.
    SELECT count(DISTINCT f.account_code) INTO v_features
      FROM accounting.coa_account_canonical_feature_evidence f
      JOIN accounting.coa_account_definition_sources s
        ON s.account_code=f.account_code
       AND s.definition_version=f.definition_version
       AND s.attribute_name='account_status'
       AND s.source_ref='COA-OWNER-ACTIVATE-ALL-81-20261226'
       AND s.source_value=to_jsonb('ACTIVE'::text)
       AND s.decision_ref='COA-OWNER-ACTIVATE-ALL-81-20261226'
       AND s.decision_version=1
     WHERE f.feature_name='LifecycleStatus' AND f.feature_status='VERIFIED'
       AND f.canonical_value=to_jsonb('ACTIVE'::text)
       AND f.source_ref='COA-OWNER-ACTIVATE-ALL-81-20261226';

    IF v_accounts<>81 OR v_active<>81 OR v_history<>81 OR v_sources<>81 OR v_links<>81 OR v_features<>81 THEN
        RAISE EXCEPTION 'COA 0051 counts mismatch: accounts %, active %, history %, sources %, links %, lifecycle features %.',
            v_accounts,v_active,v_history,v_sources,v_links,v_features;
    END IF;

    IF EXISTS (
        SELECT 1
          FROM accounting.coa_current_account_definitions d
          JOIN accounting.coa_account_definitions prior
            ON prior.account_code=d.account_code
           AND prior.definition_version=d.definition_version-1
         WHERE (to_jsonb(d) - ARRAY['definition_version','account_status','definition_reason','created_at_utc'])
               IS DISTINCT FROM
               (to_jsonb(prior) - ARRAY['definition_version','account_status','definition_reason','created_at_utc'])
    ) THEN
        RAISE EXCEPTION 'COA 0051 changed a canonical or operational field other than lifecycle status.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.coa_current_account_definitions
         WHERE posting_eligibility<>'BLOCKED'
            OR postable IS TRUE
            OR direct_posting_allowed IS TRUE
    ) THEN
        RAISE EXCEPTION 'COA 0051 must not release Posting or direct-posting flags.';
    END IF;

    IF EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE account_code='110809')
       OR (SELECT count(*) FROM accounting.coa_account_registry
            WHERE account_code='110809' AND record_kind='PROHIBITED_IDENTIFIER' AND account_id IS NULL)<>1 THEN
        RAISE EXCEPTION 'Prohibited identifier 110809 was changed or received an account definition.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_account_definitions
         WHERE account_status='INACTIVE' AND definition_version<3)<>7
       OR (SELECT count(*) FROM accounting.coa_account_definitions
            WHERE account_status='DRAFT' AND definition_version<3)<>3
       OR (SELECT count(*) FROM accounting.coa_account_definitions
            WHERE account_status='UNRESOLVED' AND definition_version<3)<>71 THEN
        RAISE EXCEPTION 'COA 0051 did not preserve the immutable pre-activation lifecycle history.';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_current_account_definitions
         WHERE account_code='5106' AND definition_version=5
           AND account_status='ACTIVE' AND nature='Expense' AND normal_balance='DEBIT'
           AND canonical_status='DESIGN_ONLY' AND release_scope='UNASSIGNED'
           AND posting_eligibility='BLOCKED' AND postable IS FALSE
           AND direct_posting_allowed IS FALSE
           AND effective_from IS NULL AND effective_to IS NULL)<>1
       OR (SELECT count(*) FROM accounting.coa_account_definitions
            WHERE account_code='5106' AND definition_version=4
              AND account_status='UNRESOLVED' AND nature='Expense'
              AND normal_balance='DEBIT' AND canonical_status='DESIGN_ONLY'
              AND posting_eligibility='BLOCKED' AND postable IS FALSE
              AND direct_posting_allowed IS FALSE)<>1
       OR (SELECT count(*) FROM accounting.coa_account_definition_sources
            WHERE account_code='5106' AND definition_version=5
              AND attribute_name='account_status' AND source_kind='OWNER_DECISION'
              AND evidence_status='OWNER_DECISION_REFERENCE'
              AND source_ref='COA-OWNER-ACTIVATE-ALL-81-20261226'
              AND source_value=to_jsonb('ACTIVE'::text)
              AND decision_ref='COA-OWNER-ACTIVATE-ALL-81-20261226'
              AND decision_version=1)<>1
       OR (SELECT count(*) FROM accounting.coa_account_definition_sources
            WHERE account_code='5106' AND definition_version=5
              AND attribute_name IN ('nature','normal_balance')
              AND source_ref='COA-5106-NATURE-OWNER-DECISION-002'
              AND evidence_status='OWNER_DECISION_REFERENCE')<>2 THEN
        RAISE EXCEPTION 'COA 5106 lifecycle activation did not preserve its design-only Expense/Debit baseline and bounded owner-decision lineage.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.coa_current_account_definitions d
         WHERE (SELECT count(*) FROM accounting.coa_account_canonical_feature_evidence f
                 WHERE f.account_code=d.account_code AND f.definition_version=d.definition_version)<>12
    ) THEN
        RAISE EXCEPTION 'COA 0051 failed to carry forward the complete 12-feature evidence set.';
    END IF;

    BEGIN
        UPDATE accounting.coa_account_definitions
           SET account_status='INACTIVE'
         WHERE account_code=(SELECT min(account_code) FROM accounting.coa_current_account_definitions)
           AND definition_version=(SELECT max(definition_version) FROM accounting.coa_account_definitions
                                    WHERE account_code=(SELECT min(account_code) FROM accounting.coa_current_account_definitions));
        RAISE EXCEPTION 'COA 0051 accepted mutation of an immutable definition.';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;

    RAISE NOTICE 'PASS: COA 0051 all 81 usable accounts ACTIVE; 81 immutable prior versions retained; complete source and feature lineage; canonical attributes unchanged; Posting blocked; 110809 excluded.';
END;
$coa_0051$;
