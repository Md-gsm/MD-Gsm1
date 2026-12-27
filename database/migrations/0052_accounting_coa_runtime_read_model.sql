-- Migration 0052: read-only, evidence-complete Accounting COA projection.
-- Exposes the existing immutable 81-account catalog as one query model for
-- the Accounting API. It does not create/change accounts or enable Posting.

DO $preflight$
DECLARE
    v_accounts integer;
    v_catalog integer;
    v_definitions integer;
    v_groups integer;
    v_hierarchy integer;
    v_features integer;
    v_subledgers integer;
    v_hierarchy_version integer;
BEGIN
    IF to_regclass('accounting.coa_account_registry') IS NULL
       OR to_regclass('accounting.coa_current_account_catalog') IS NULL
       OR to_regclass('accounting.coa_current_account_definitions') IS NULL
       OR to_regclass('accounting.coa_account_groups') IS NULL
       OR to_regclass('accounting.coa_account_hierarchy_versions') IS NULL
       OR to_regclass('accounting.coa_account_hierarchy_nodes') IS NULL
       OR to_regclass('accounting.coa_account_hierarchy_sources') IS NULL
       OR to_regclass('accounting.coa_current_account_canonical_features') IS NULL
       OR to_regclass('accounting.coa_current_subledger_contracts') IS NULL THEN
        RAISE EXCEPTION 'Migration 0052 requires the immutable Accounting COA read sources through Migration 0051.'
            USING ERRCODE='55000';
    END IF;

    SELECT count(*) INTO v_accounts
      FROM accounting.coa_account_registry
     WHERE record_kind='ACCOUNT' AND account_id IS NOT NULL AND account_code<>'110809';
    SELECT count(*) INTO v_catalog FROM accounting.coa_current_account_catalog;
    SELECT count(*) INTO v_definitions FROM accounting.coa_current_account_definitions;
    SELECT count(*) INTO v_groups FROM accounting.coa_account_groups;
    SELECT max(hierarchy_version) INTO v_hierarchy_version
      FROM accounting.coa_account_hierarchy_versions;
    SELECT count(*) INTO v_hierarchy
      FROM accounting.coa_account_hierarchy_nodes
     WHERE hierarchy_version=v_hierarchy_version;
    SELECT count(*) INTO v_features FROM accounting.coa_current_account_canonical_features;
    SELECT count(*) INTO v_subledgers FROM accounting.coa_current_subledger_contracts
     WHERE account_code<>'110809';

    IF v_accounts<>81 OR v_catalog<>81 OR v_definitions<>81 OR v_groups<>6
       OR v_hierarchy_version IS NULL OR v_hierarchy<>81
       OR v_features<>972 OR v_subledgers<>81
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_catalog c
            WHERE c.account_status IS DISTINCT FROM 'ACTIVE'
               OR c.posting_eligibility<>'BLOCKED'
               OR c.postable IS TRUE
               OR c.direct_posting_allowed IS TRUE
       )
       OR EXISTS (
           SELECT 1 FROM accounting.coa_account_registry r
            WHERE r.account_code='110809'
              AND (r.record_kind<>'PROHIBITED_IDENTIFIER' OR r.account_id IS NOT NULL)
       ) THEN
        RAISE EXCEPTION 'Migration 0052 refuses incomplete COA source coverage or changed Posting/lifecycle gates.'
            USING ERRCODE='55000';
    END IF;
END;
$preflight$;

CREATE VIEW accounting.coa_current_chart_of_accounts
WITH (security_barrier=true)
AS
WITH latest_hierarchy AS (
    SELECT max(hierarchy_version) AS hierarchy_version
      FROM accounting.coa_account_hierarchy_versions
),
feature_evidence AS (
    SELECT f.account_code,
           jsonb_agg(
               jsonb_build_object(
                   'featureName',f.feature_name,
                   'featureStatus',f.feature_status,
                   'canonicalValue',f.canonical_value,
                   'candidateValue',f.candidate_value,
                   'sourceKind',f.source_kind,
                   'sourceEvidenceStatus',f.source_evidence_status,
                   'sourceRef',f.source_ref,
                   'sourceVersion',f.source_version,
                   'sourceLocator',f.source_locator,
                   'decisionRef',f.decision_ref,
                   'decisionVersion',f.decision_version,
                   'rationale',f.rationale
               ) ORDER BY f.feature_name
           ) AS items
      FROM accounting.coa_current_account_canonical_features f
     GROUP BY f.account_code
),
definition_sources AS (
    SELECT s.account_code,
           jsonb_agg(
               jsonb_build_object(
                   'attributeName',s.attribute_name,
                   'sourceKind',s.source_kind,
                   'evidenceStatus',s.evidence_status,
                   'sourceRef',s.source_ref,
                   'sourceVersion',s.source_version,
                   'sourceLocator',s.source_locator,
                   'sourceValue',s.source_value,
                   'decisionRef',s.decision_ref,
                   'decisionVersion',s.decision_version
               ) ORDER BY s.attribute_name,s.source_ref
           ) AS items
      FROM accounting.coa_account_definition_sources s
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=s.account_code
       AND d.definition_version=s.definition_version
     GROUP BY s.account_code
),
hierarchy_sources AS (
    SELECT s.account_code,
           jsonb_agg(
               jsonb_build_object(
                   'attributeName',s.attribute_name,
                   'sourceKind',s.source_kind,
                   'evidenceStatus',s.evidence_status,
                   'sourceRef',s.source_ref,
                   'sourceVersion',s.source_version,
                   'sourceLocator',s.source_locator,
                   'sourceValue',s.source_value,
                   'decisionRef',s.decision_ref,
                   'decisionVersion',s.decision_version
               ) ORDER BY s.attribute_name
           ) AS items
      FROM accounting.coa_account_hierarchy_sources s
      JOIN latest_hierarchy h USING (hierarchy_version)
     GROUP BY s.account_code
)
SELECT
    g.group_code,
    g.group_ordinal::integer AS group_ordinal,
    g.title_fa AS group_title_fa,
    g.architecture_section,
    r.account_id,
    c.account_code,
    c.approved_title_fa AS title_fa,
    c.approved_title_en AS title_en,
    c.title_version,
    c.title_decision_ref,
    h.hierarchy_version,
    h.canonical_level,
    h.parent_node_code,
    h.parent_node_kind,
    h.parent_group_code,
    h.parent_account_code,
    c.definition_version,
    c.canonical_status,
    c.account_status,
    c.release_scope,
    c.posting_eligibility,
    c.postable,
    c.direct_posting_allowed,
    c.account_class,
    c.nature,
    c.normal_balance,
    c.effective_from,
    c.effective_to,
    c.subledger_contract,
    c.tax_mode_constraint,
    d.dimensions,
    d.recognition_rule,
    c.definition_reason,
    r.source_ref AS registry_source_ref,
    r.source_version AS registry_source_version,
    r.source_locator AS registry_source_locator,
    hv.source_ref AS hierarchy_source_ref,
    hv.source_version::integer AS hierarchy_source_version,
    hv.decision_ref AS hierarchy_decision_ref,
    hv.decision_version::integer AS hierarchy_decision_version,
    COALESCE(f.items,'[]'::jsonb) AS feature_evidence,
    COALESCE(ds.items,'[]'::jsonb) AS definition_sources,
    COALESCE(hs.items,'[]'::jsonb) AS hierarchy_sources,
    s.contract_version AS subledger_contract_version,
    s.gl_owner_module,
    s.data_owner_module,
    s.source_owner_module,
    s.contract_status AS subledger_contract_status,
    s.subledger_type,
    s.reconciliation_method,
    s.gl_control_account_code,
    s.required_dimensions,
    s.required_source_evidence,
    s.contract_payload AS subledger_contract_payload,
    s.posting_eligibility AS subledger_posting_eligibility,
    s.runtime_reconciliation_enabled
FROM accounting.coa_current_account_catalog c
JOIN accounting.coa_current_account_definitions d
  ON d.account_code=c.account_code
 AND d.definition_version=c.definition_version
JOIN accounting.coa_account_registry r
  ON r.account_code=c.account_code
 AND r.record_kind='ACCOUNT'
 AND r.account_id IS NOT NULL
JOIN accounting.coa_account_groups g
  ON g.group_code=left(c.account_code,1)
CROSS JOIN latest_hierarchy lv
JOIN accounting.coa_account_hierarchy_nodes h
  ON h.hierarchy_version=lv.hierarchy_version
 AND h.account_code=c.account_code
JOIN accounting.coa_account_hierarchy_versions hv
  ON hv.hierarchy_version=h.hierarchy_version
LEFT JOIN feature_evidence f ON f.account_code=c.account_code
LEFT JOIN definition_sources ds ON ds.account_code=c.account_code
LEFT JOIN hierarchy_sources hs ON hs.account_code=c.account_code
LEFT JOIN accounting.coa_current_subledger_contracts s
  ON s.account_code=c.account_code
WHERE c.account_code<>'110809';

REVOKE ALL ON TABLE accounting.coa_current_chart_of_accounts FROM PUBLIC;

COMMENT ON VIEW accounting.coa_current_chart_of_accounts IS
    'Read-only projection of the current immutable 81-account COA: approved titles, definition-source and hierarchy provenance, canonical feature evidence and subledger ownership. This view confers no account mutation or Posting authority.';

DO $verification$
DECLARE
    v_rows integer;
    v_with_features integer;
    v_with_subledger integer;
    v_groups integer;
    v_latest integer;
BEGIN
    SELECT count(*) INTO v_rows
      FROM accounting.coa_current_chart_of_accounts;
    SELECT count(*) INTO v_with_features
      FROM accounting.coa_current_chart_of_accounts
     WHERE jsonb_array_length(feature_evidence)=12
       AND jsonb_typeof(definition_sources)='array'
       AND jsonb_array_length(definition_sources)>0
       AND jsonb_array_length(hierarchy_sources)=3;
    SELECT count(*) INTO v_with_subledger
      FROM accounting.coa_current_chart_of_accounts
     WHERE subledger_contract_version IS NOT NULL
       AND subledger_contract_status IS NOT NULL
       AND subledger_posting_eligibility='BLOCKED'
       AND runtime_reconciliation_enabled IS FALSE;
    SELECT count(DISTINCT group_code) INTO v_groups
      FROM accounting.coa_current_chart_of_accounts;
    SELECT max(hierarchy_version) INTO v_latest
      FROM accounting.coa_current_chart_of_accounts;

    IF v_rows<>81 OR v_with_features<>81 OR v_with_subledger<>81
       OR v_groups<>6 OR v_latest IS NULL
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_chart_of_accounts
            WHERE account_status<>'ACTIVE'
               OR posting_eligibility<>'BLOCKED'
               OR postable IS TRUE
               OR direct_posting_allowed IS TRUE
               OR account_code='110809'
       ) THEN
        RAISE EXCEPTION 'Migration 0052 verification failed: rows %, complete evidence %, subledgers %, groups %, hierarchy version %.',
            v_rows,v_with_features,v_with_subledger,v_groups,v_latest
            USING ERRCODE='55000';
    END IF;
END;
$verification$;
