-- Migration 0058: read-only effective account access projection for all 81 usable COA accounts.
-- Manual = latest exact-version Product Owner manual_auth (0057).
-- Opening = the sole current eligibility authority (0050).
-- Automatic = matching candidate event + Accepted rule + Active source validator (0053).
-- No account, permission, Posting Rule, source validator, Journal or financial document is created.

DO $preflight$
DECLARE v_accounts integer;
BEGIN
    IF to_regclass('accounting.coa_account_registry') IS NULL
       OR to_regclass('accounting.coa_current_account_definitions') IS NULL
       OR to_regclass('accounting.coa_current_account_tree') IS NULL
       OR to_regclass('accounting.coa_current_account_canonical_features') IS NULL
       OR to_regclass('accounting.manual_account_authorizations') IS NULL
       OR to_regclass('accounting.opening_balance_account_eligibility') IS NULL
       OR to_regclass('accounting.opening_balance_current_account_eligibility') IS NULL
       OR to_regclass('accounting.coa_event_account_dispositions') IS NULL
       OR to_regclass('accounting.posting_rule_versions') IS NULL
       OR to_regclass('accounting.posting_source_module_registry') IS NULL THEN
        RAISE EXCEPTION 'Migration 0058 requires the complete Accounting 0037-0057 COA, Manual, Opening and Posting authorities.'
            USING ERRCODE='55000';
    END IF;
    IF to_regprocedure('accounting.read_effective_coa_account_access(date)') IS NOT NULL THEN
        RAISE EXCEPTION 'Migration 0058 read function already exists; refusing ambiguous partial application.'
            USING ERRCODE='23505';
    END IF;
    SELECT count(*)::integer INTO v_accounts
      FROM accounting.coa_account_registry r
      JOIN accounting.coa_current_account_definitions d ON d.account_code=r.account_code
     WHERE r.record_kind='ACCOUNT' AND r.account_id IS NOT NULL AND r.account_code<>'110809';
    IF v_accounts<>81
       OR EXISTS (SELECT 1 FROM accounting.coa_account_registry r
                   WHERE r.account_code='110809'
                     AND (r.record_kind<>'PROHIBITED_IDENTIFIER' OR r.account_id IS NOT NULL)) THEN
        RAISE EXCEPTION 'Migration 0058 requires exactly 81 current usable COA accounts and the prohibited 110809 sentinel.'
            USING ERRCODE='55000';
    END IF;
END;
$preflight$;

-- The fixed SECURITY DEFINER projection executes as mdgsm_schema_owner.
-- Make its schema-only capability explicit in minimal bootstrap/test databases.
-- This does not grant Runtime any access to the underlying accounting tables.
GRANT USAGE ON SCHEMA accounting TO mdgsm_schema_owner;
GRANT SELECT ON TABLE
    accounting.coa_account_registry,
    accounting.coa_current_account_definitions,
    accounting.coa_current_account_tree,
    accounting.manual_account_authorizations,
    accounting.coa_decision_evidence,
    accounting.coa_account_decision_links,
    accounting.coa_current_account_canonical_features,
    accounting.opening_balance_account_eligibility,
    accounting.opening_balance_current_account_eligibility,
    accounting.coa_event_account_dispositions,
    accounting.posting_rule_versions,
    accounting.posting_source_module_registry
TO mdgsm_schema_owner;

DO $owner_acl$
BEGIN
    IF NOT has_schema_privilege('mdgsm_schema_owner','accounting','USAGE') THEN
        RAISE EXCEPTION 'Migration 0058 SECURITY DEFINER owner lacks USAGE on schema accounting.'
            USING ERRCODE='42501';
    END IF;
    IF NOT has_table_privilege('mdgsm_schema_owner','accounting.coa_account_registry','SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner','accounting.coa_current_account_definitions','SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner','accounting.coa_current_account_tree','SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner','accounting.manual_account_authorizations','SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner','accounting.coa_decision_evidence','SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner','accounting.coa_account_decision_links','SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner','accounting.coa_current_account_canonical_features','SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner','accounting.opening_balance_account_eligibility','SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner','accounting.opening_balance_current_account_eligibility','SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner','accounting.coa_event_account_dispositions','SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner','accounting.posting_rule_versions','SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner','accounting.posting_source_module_registry','SELECT') THEN
        RAISE EXCEPTION 'Migration 0058 SECURITY DEFINER owner lacks SELECT on one or more exact read authorities.'
            USING ERRCODE='42501';
    END IF;
END;
$owner_acl$;

CREATE FUNCTION accounting.read_effective_coa_account_access(p_effective_date date)
RETURNS TABLE(
    account_id uuid,
    account_code text,
    definition_version integer,
    evaluated_on date,

    manual_status text,
    manual_authorization_definition_version integer,
    manual_authorization_version integer,
    manual_disposition text,
    manual_effective_from date,
    manual_effective_to date,
    manual_decision_ref text,
    manual_decision_version smallint,
    manual_source_ref text,
    manual_source_sha256 text,
    manual_source_locator text,
    manual_blocker_code text,

    opening_status text,
    opening_account_definition_version integer,
    opening_eligibility_version integer,
    opening_disposition text,
    opening_normal_side text,
    opening_decision_ref text,
    opening_decision_version smallint,
    opening_source_ref text,
    opening_source_sha256 text,
    opening_source_locator text,
    opening_blocker_code text,

    automatic_status text,
    automatic_candidate_event_count integer,
    automatic_active_validator_count integer,
    automatic_accepted_rule_count integer,
    automatic_blocker_code text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path=pg_catalog,accounting,pg_temp
AS $$
DECLARE v_accounts integer;
BEGIN
    IF p_effective_date IS NULL OR NOT isfinite(p_effective_date) THEN
        RAISE EXCEPTION 'COA effective-access read requires a finite evaluation date.'
            USING ERRCODE='22023';
    END IF;

    SELECT count(*)::integer INTO v_accounts
      FROM accounting.coa_current_account_definitions d
      JOIN accounting.coa_account_registry r
        ON r.account_code=d.account_code
       AND r.record_kind='ACCOUNT'
       AND r.account_id IS NOT NULL
     WHERE r.account_code<>'110809';
    IF v_accounts<>81 THEN
        RAISE EXCEPTION 'COA effective-access read requires exactly 81 current usable accounts; found %.',v_accounts
            USING ERRCODE='55000';
    END IF;

    RETURN QUERY
    WITH current_accounts AS MATERIALIZED (
        SELECT r.account_id,r.account_code,d.definition_version,d.account_status,
               d.canonical_status,d.effective_from,d.effective_to,
               d.subledger_contract,d.tax_mode_constraint,tree.has_children
          FROM accounting.coa_account_registry r
          JOIN accounting.coa_current_account_definitions d
            ON d.account_code=r.account_code
          LEFT JOIN accounting.coa_current_account_tree tree
            ON tree.node_kind='ACCOUNT' AND tree.account_code=r.account_code
         WHERE r.record_kind='ACCOUNT' AND r.account_id IS NOT NULL
           AND r.account_code<>'110809'
    ),
    assessed AS (
        SELECT c.*,
               ma.account_definition_version AS manual_exact_definition_version,
               ma.authorization_version AS manual_exact_authorization_version,
               ma.disposition AS manual_exact_disposition,
               ma.effective_from AS manual_exact_effective_from,
               ma.effective_to AS manual_exact_effective_to,
               ma.decision_ref AS manual_exact_decision_ref,
               ma.decision_version AS manual_exact_decision_version,
               ma.source_ref AS manual_exact_source_ref,
               ma.source_sha256 AS manual_exact_source_sha256,
               ma.source_locator AS manual_exact_source_locator,
               ms.account_definition_version AS manual_stale_definition_version,
               ms.authorization_version AS manual_stale_authorization_version,
               ms.disposition AS manual_stale_disposition,
               ms.effective_from AS manual_stale_effective_from,
               ms.effective_to AS manual_stale_effective_to,
               ms.decision_ref AS manual_stale_decision_ref,
               ms.decision_version AS manual_stale_decision_version,
               ms.source_ref AS manual_stale_source_ref,
               ms.source_sha256 AS manual_stale_source_sha256,
               ms.source_locator AS manual_stale_source_locator,
               ob.account_definition_version AS opening_exact_definition_version,
               ob.eligibility_version AS opening_exact_eligibility_version,
               ob.disposition AS opening_exact_disposition,
               ob.opening_normal_side AS opening_exact_normal_side,
               ob.decision_ref AS opening_exact_decision_ref,
               ob.decision_version AS opening_exact_decision_version,
               ob.source_ref AS opening_exact_source_ref,
               ob.source_sha256 AS opening_exact_source_sha256,
               ob.source_locator AS opening_exact_source_locator,
               autom.candidate_event_count,
               autom.active_validator_count,
               autom.accepted_rule_count,
               autom.matched_event_rule_count,

               CASE
                 WHEN ma.account_code IS NULL AND ms.account_code IS NOT NULL
                   THEN 'MANUAL_AUTHORIZATION_STALE_VERSION'
                 WHEN ma.account_code IS NULL
                   THEN 'MANUAL_AUTHORIZATION_MISSING'
                 WHEN ma.disposition='BLOCK'
                   THEN 'MANUAL_LATEST_OWNER_DECISION_BLOCK'
                 WHEN p_effective_date<ma.effective_from
                   OR (ma.effective_to IS NOT NULL AND p_effective_date>ma.effective_to)
                   THEN 'MANUAL_AUTHORIZATION_OUTSIDE_EFFECTIVE_WINDOW'
                 WHEN c.account_status IS DISTINCT FROM 'ACTIVE'
                   THEN 'MANUAL_ACCOUNT_NOT_ACTIVE'
                 WHEN c.canonical_status IS DISTINCT FROM 'CONTROL_ONLY'
                   THEN 'MANUAL_ACCOUNT_NOT_CONTROL_ONLY'
                 WHEN c.has_children IS DISTINCT FROM FALSE
                   THEN 'MANUAL_ACCOUNT_NOT_A_LEAF'
                 WHEN c.subledger_contract IS NOT NULL OR c.tax_mode_constraint IS NOT NULL
                   THEN 'MANUAL_UNSUPPORTED_SUBLEDGER_OR_TAX_CONSTRAINT'
                 WHEN (c.effective_from IS NOT NULL AND p_effective_date<c.effective_from)
                   OR (c.effective_to IS NOT NULL AND p_effective_date>c.effective_to)
                   THEN 'MANUAL_ACCOUNT_OUTSIDE_CANONICAL_EFFECTIVE_WINDOW'
                 WHEN NOT EXISTS (
                     SELECT 1 FROM accounting.coa_decision_evidence decision
                      WHERE decision.decision_ref=ma.decision_ref
                        AND decision.decision_version=ma.decision_version
                        AND decision.evidence_status='OWNER_DECISION_RECORDED'
                        AND decision.source_ref=ma.source_ref
                        AND decision.source_sha256=ma.source_sha256
                        AND decision.evidence_locator=ma.source_locator
                        AND decision.source_sha256 IS NOT NULL
                   )
                   THEN 'MANUAL_OWNER_DECISION_EVIDENCE_MISMATCH'
                 WHEN NOT EXISTS (
                     SELECT 1 FROM accounting.coa_account_decision_links link
                      WHERE link.account_code=c.account_code
                        AND link.decision_ref=ma.decision_ref
                        AND link.decision_version=ma.decision_version
                   )
                   THEN 'MANUAL_ACCOUNT_DECISION_LINK_MISSING'
                 WHEN EXISTS (
                     SELECT 1
                       FROM (VALUES
                           ('AccountClass'),('Nature'),('NormalBalance'),
                           ('EffectiveFrom'),('EffectiveTo'),
                           ('SubledgerContract'),('TaxModeConstraint')
                       ) required(feature_name)
                       LEFT JOIN accounting.coa_current_account_canonical_features feature
                         ON feature.account_code=c.account_code
                        AND feature.definition_version=c.definition_version
                        AND feature.feature_name=required.feature_name
                      WHERE feature.account_code IS NULL
                         OR feature.source_evidence_status NOT IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE')
                         OR feature.source_ref IS NULL OR btrim(feature.source_ref)=''
                         OR feature.source_locator IS NULL OR btrim(feature.source_locator)=''
                         OR (required.feature_name IN ('AccountClass','Nature','NormalBalance')
                             AND feature.feature_status<>'VERIFIED')
                         OR (required.feature_name IN ('EffectiveFrom','EffectiveTo')
                             AND feature.feature_status NOT IN ('VERIFIED','NOT_APPLICABLE'))
                         OR (required.feature_name IN ('SubledgerContract','TaxModeConstraint')
                             AND feature.feature_status<>'NOT_APPLICABLE')
                   )
                   THEN 'MANUAL_CANONICAL_FEATURE_EVIDENCE_INCOMPLETE'
                 ELSE NULL
               END AS manual_blocker,

               CASE
                 WHEN ob.account_code IS NULL AND EXISTS (
                      SELECT 1 FROM accounting.opening_balance_account_eligibility stale
                       WHERE stale.account_code=c.account_code
                         AND stale.account_definition_version<>c.definition_version
                    ) THEN 'OPENING_ELIGIBILITY_STALE_DEFINITION_VERSION'
                 WHEN ob.account_code IS NULL AND EXISTS (
                      SELECT 1 FROM accounting.opening_balance_account_eligibility existing
                       WHERE existing.account_code=c.account_code
                         AND existing.account_definition_version=c.definition_version
                    ) THEN 'OPENING_ELIGIBILITY_NOT_CURRENT_ACTIVE_LEAF'
                 WHEN ob.account_code IS NULL THEN 'OPENING_ELIGIBILITY_MISSING'
                 WHEN ob.disposition='BLOCK' THEN 'OPENING_OWNER_DECISION_BLOCK'
                 WHEN (c.effective_from IS NOT NULL AND p_effective_date<c.effective_from)
                   OR (c.effective_to IS NOT NULL AND p_effective_date>c.effective_to)
                   THEN 'OPENING_ACCOUNT_OUTSIDE_CANONICAL_EFFECTIVE_WINDOW'
                 ELSE NULL
               END AS opening_blocker,

               CASE
                 WHEN autom.matched_event_rule_count>0 THEN NULL
                 WHEN autom.candidate_event_count=0 THEN 'AUTOMATIC_ACCOUNT_EVENT_ASSOCIATION_MISSING'
                 WHEN autom.active_validator_count=0 THEN 'AUTOMATIC_SOURCE_VALIDATOR_NOT_ACTIVE'
                 WHEN autom.accepted_rule_count=0 THEN 'AUTOMATIC_ACCEPTED_RULE_NOT_AVAILABLE'
                 ELSE 'AUTOMATIC_EVENT_RULE_VALIDATOR_PAIR_MISMATCH'
               END AS automatic_blocker

          FROM current_accounts c
          LEFT JOIN LATERAL (
              SELECT manual_auth.*
                FROM accounting.manual_account_authorizations manual_auth
               WHERE manual_auth.account_code=c.account_code
                 AND manual_auth.account_definition_version=c.definition_version
               ORDER BY manual_auth.authorization_version DESC
               LIMIT 1
          ) ma ON TRUE
          LEFT JOIN LATERAL (
              SELECT manual_auth.*
                FROM accounting.manual_account_authorizations manual_auth
               WHERE manual_auth.account_code=c.account_code
                 AND manual_auth.account_definition_version<>c.definition_version
               ORDER BY manual_auth.account_definition_version DESC,
                        manual_auth.authorization_version DESC
               LIMIT 1
          ) ms ON ma.account_code IS NULL
          LEFT JOIN accounting.opening_balance_current_account_eligibility ob
            ON ob.account_code=c.account_code
           AND ob.account_id=c.account_id
           AND ob.account_definition_version=c.definition_version
          CROSS JOIN LATERAL (
              SELECT
                  (SELECT count(*)::integer
                     FROM accounting.coa_event_account_dispositions event_account
                    WHERE event_account.account_code=c.account_code
                      AND event_account.disposition='CANDIDATE_ONLY') AS candidate_event_count,
                  (SELECT count(DISTINCT
                              source.source_module || '/' || source.source_event_type || '/' || source.validator_version::text)::integer
                     FROM accounting.coa_event_account_dispositions candidate
                     JOIN accounting.posting_rule_versions rule
                       ON rule.financial_event_id=candidate.event_code
                     JOIN accounting.posting_source_module_registry source
                       ON source.source_module=rule.source_module
                      AND source.source_event_type=rule.source_event_type
                      AND source.validator_version=rule.validator_version
                      AND source.status='ACTIVE'
                    WHERE candidate.account_code=c.account_code
                      AND candidate.disposition='CANDIDATE_ONLY') AS active_validator_count,
                  (SELECT count(DISTINCT
                              rule.financial_event_id || '/' || rule.rule_version::text)::integer
                     FROM accounting.coa_event_account_dispositions candidate
                     JOIN accounting.posting_rule_versions rule
                       ON rule.financial_event_id=candidate.event_code
                      AND rule.status='ACCEPTED'
                      AND p_effective_date>=rule.effective_from
                      AND (rule.effective_to IS NULL OR p_effective_date<=rule.effective_to)
                    WHERE candidate.account_code=c.account_code
                      AND candidate.disposition='CANDIDATE_ONLY') AS accepted_rule_count,
                  (SELECT count(DISTINCT event_account.event_code)::integer
                     FROM accounting.coa_event_account_dispositions event_account
                     JOIN accounting.posting_rule_versions rule
                       ON rule.financial_event_id=event_account.event_code
                      AND rule.status='ACCEPTED'
                      AND p_effective_date>=rule.effective_from
                      AND (rule.effective_to IS NULL OR p_effective_date<=rule.effective_to)
                     JOIN accounting.posting_source_module_registry source
                       ON source.source_module=rule.source_module
                      AND source.source_event_type=rule.source_event_type
                      AND source.validator_version=rule.validator_version
                      AND source.status='ACTIVE'
                    WHERE event_account.account_code=c.account_code
                      AND event_account.disposition='CANDIDATE_ONLY') AS matched_event_rule_count
          ) autom
    )
    SELECT assessed.account_id,assessed.account_code::text,assessed.definition_version,p_effective_date,
           CASE WHEN assessed.manual_blocker IS NULL THEN 'ALLOW' ELSE 'BLOCKED' END,
           COALESCE(assessed.manual_exact_definition_version,assessed.manual_stale_definition_version),
           COALESCE(assessed.manual_exact_authorization_version,assessed.manual_stale_authorization_version),
           COALESCE(assessed.manual_exact_disposition,assessed.manual_stale_disposition),
           COALESCE(assessed.manual_exact_effective_from,assessed.manual_stale_effective_from),
           COALESCE(assessed.manual_exact_effective_to,assessed.manual_stale_effective_to),
           COALESCE(assessed.manual_exact_decision_ref,assessed.manual_stale_decision_ref),
           COALESCE(assessed.manual_exact_decision_version,assessed.manual_stale_decision_version),
           COALESCE(assessed.manual_exact_source_ref,assessed.manual_stale_source_ref),
           btrim(COALESCE(assessed.manual_exact_source_sha256::text,assessed.manual_stale_source_sha256::text)),
           COALESCE(assessed.manual_exact_source_locator,assessed.manual_stale_source_locator),
           assessed.manual_blocker,
           CASE WHEN assessed.opening_blocker IS NULL THEN 'ALLOW' ELSE 'BLOCKED' END,
           assessed.opening_exact_definition_version,assessed.opening_exact_eligibility_version,
           assessed.opening_exact_disposition,assessed.opening_exact_normal_side,
           assessed.opening_exact_decision_ref,assessed.opening_exact_decision_version,
           assessed.opening_exact_source_ref,btrim(assessed.opening_exact_source_sha256::text),
           assessed.opening_exact_source_locator,assessed.opening_blocker,
           CASE WHEN assessed.automatic_blocker IS NULL THEN 'EVENT_SCOPED' ELSE 'BLOCKED' END,
           assessed.candidate_event_count,assessed.active_validator_count,assessed.accepted_rule_count,
           assessed.automatic_blocker
      FROM assessed
     ORDER BY assessed.account_code;
END;
$$;

ALTER FUNCTION accounting.read_effective_coa_account_access(date) OWNER TO mdgsm_schema_owner;
REVOKE ALL ON FUNCTION accounting.read_effective_coa_account_access(date) FROM PUBLIC;

COMMENT ON FUNCTION accounting.read_effective_coa_account_access(date) IS
    'Read-only exact-definition access projection for all 81 usable COA accounts. Manual requires latest exact-version Owner manual_auth plus linked verified evidence; Opening reads only Migration 0050 current eligibility; Automatic is never account-wide ALLOW and can only be EVENT_SCOPED after a matching candidate event, Accepted Rule and Active source validator.';

DO $verification$
DECLARE v_rows integer; v_distinct integer;
BEGIN
    SELECT count(*)::integer,count(DISTINCT account_id)::integer
      INTO v_rows,v_distinct
      FROM accounting.read_effective_coa_account_access(current_date);
    IF v_rows<>81 OR v_distinct<>81
       OR EXISTS (
           SELECT 1 FROM accounting.read_effective_coa_account_access(current_date)
            WHERE evaluated_on<>current_date
               OR manual_status NOT IN ('ALLOW','BLOCKED')
               OR opening_status NOT IN ('ALLOW','BLOCKED')
               OR automatic_status NOT IN ('BLOCKED','EVENT_SCOPED')
               OR (manual_status='BLOCKED' AND manual_blocker_code IS NULL)
               OR (opening_status='BLOCKED' AND opening_blocker_code IS NULL)
               OR (automatic_status='BLOCKED' AND automatic_blocker_code IS NULL)
               OR (automatic_status='EVENT_SCOPED' AND
                   (automatic_candidate_event_count<=0 OR automatic_active_validator_count<=0
                    OR automatic_accepted_rule_count<=0 OR automatic_blocker_code IS NOT NULL))
       ) THEN
        RAISE EXCEPTION 'Migration 0058 effective-access projection failed its 81-account and fail-closed verification.'
            USING ERRCODE='23514';
    END IF;
END;
$verification$;
