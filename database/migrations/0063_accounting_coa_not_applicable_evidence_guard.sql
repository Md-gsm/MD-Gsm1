-- MD-Gsm Accounting Migration 0063
-- MDGSM_EXECUTION_SCOPE: DISPOSABLE_ONLY
-- Enforce exact, authoritative, field/account/definition-version evidence for NOT_APPLICABLE.
-- Preserve the immutable 0060/0061/0062 evidence rows; quarantine unsupported legacy EffectiveTo N/A
-- only in the current read projection. No Posting, tax, Manual, Opening or Runtime authority is granted.

DO $execution_scope_gate$
DECLARE
    v_database_marker text;
BEGIN
    SELECT COALESCE(pg_catalog.shobj_description(d.oid,'pg_database'),'')
      INTO v_database_marker
      FROM pg_catalog.pg_database d
     WHERE d.datname=pg_catalog.current_database();

    IF v_database_marker NOT LIKE 'MDGSM_DISPOSABLE_TEST_DB;%'
       AND NOT (
           pg_catalog.current_database()='mdgsm'
           AND v_database_marker ~ '^MDGSM_DISPOSABLE_TEST_DB;windows-preview-installer-ci;[0-9]+;[0-9]+$'
       ) THEN
        RAISE EXCEPTION 'Migration 0063 is authorized only for explicitly marked run-scoped disposable databases; NO PRODUCTION APPLY.'
            USING ERRCODE='55000';
    END IF;
END;
$execution_scope_gate$;

DO $preflight$
DECLARE
    v_accounts integer;
    v_field_rows integer;
    v_na_total integer;
    v_na_parent integer;
    v_na_dimensions integer;
    v_na_effective_to integer;
    v_na_header integer;
BEGIN
    SELECT count(*)::integer INTO v_accounts FROM accounting.coa_current_account_definitions;
    SELECT count(*)::integer INTO v_field_rows FROM accounting.coa_current_account_canonical_fields;
    SELECT count(*)::integer INTO v_na_total
      FROM accounting.coa_account_canonical_field_evidence e
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=e.account_code AND d.definition_version=e.definition_version
     WHERE e.field_status='NOT_APPLICABLE';
    SELECT count(*)::integer INTO v_na_parent
      FROM accounting.coa_account_canonical_field_evidence e
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=e.account_code AND d.definition_version=e.definition_version
     WHERE e.field_status='NOT_APPLICABLE' AND e.field_name='ParentAccountId';
    SELECT count(*)::integer INTO v_na_dimensions
      FROM accounting.coa_account_canonical_field_evidence e
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=e.account_code AND d.definition_version=e.definition_version
     WHERE e.field_status='NOT_APPLICABLE' AND e.field_name='Dimensions';
    SELECT count(*)::integer INTO v_na_effective_to
      FROM accounting.coa_account_canonical_field_evidence e
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=e.account_code AND d.definition_version=e.definition_version
     WHERE e.field_status='NOT_APPLICABLE' AND e.field_name='EffectiveTo';
    SELECT count(*)::integer INTO v_na_header
      FROM accounting.coa_account_canonical_field_evidence e
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=e.account_code AND d.definition_version=e.definition_version
     WHERE e.field_status='NOT_APPLICABLE' AND e.field_name IN ('Nature','NormalBalance');
    IF to_regclass('accounting.coa_account_canonical_field_evidence') IS NULL
       OR to_regclass('accounting.coa_current_account_canonical_fields') IS NULL
       OR to_regclass('accounting.coa_account_definition_sources') IS NULL
       OR to_regclass('accounting.coa_account_hierarchy_sources') IS NULL
       OR to_regclass('accounting.coa_current_subledger_contracts') IS NULL
       OR to_regclass('accounting.coa_decision_evidence') IS NULL THEN
        RAISE EXCEPTION 'Migration 0063 requires the exact 0060/0061/0062 COA evidence foundations.'
            USING ERRCODE='55000';
    END IF;

    IF to_regprocedure('accounting.coa_domain_na_evidence_is_authoritative_0063(varchar,integer,text,jsonb,text,text,text,smallint,text,text,smallint)') IS NOT NULL
       OR to_regprocedure('accounting.coa_domain_na_field_guard_0063()') IS NOT NULL
       OR EXISTS (
           SELECT 1 FROM pg_trigger
            WHERE tgrelid='accounting.coa_account_canonical_field_evidence'::regclass
              AND tgname='tr_coa_domain_field_na_guard_0063'
              AND NOT tgisinternal
       ) THEN
        RAISE EXCEPTION 'Migration 0063 objects already exist; refusing ambiguous partial application.'
            USING ERRCODE='23505';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_current_account_definitions)<>81
       OR (SELECT count(*) FROM accounting.coa_current_account_canonical_fields)<>2430
       OR (SELECT count(*) FROM accounting.coa_account_canonical_field_evidence e
            JOIN accounting.coa_current_account_definitions d
              ON d.account_code=e.account_code AND d.definition_version=e.definition_version
            WHERE e.field_status='NOT_APPLICABLE')<>153
       OR (SELECT count(*) FROM accounting.coa_account_canonical_field_evidence e
            JOIN accounting.coa_current_account_definitions d
              ON d.account_code=e.account_code AND d.definition_version=e.definition_version
            WHERE e.field_status='NOT_APPLICABLE' AND e.field_name='ParentAccountId')<>61
       OR (SELECT count(*) FROM accounting.coa_account_canonical_field_evidence e
            JOIN accounting.coa_current_account_definitions d
              ON d.account_code=e.account_code AND d.definition_version=e.definition_version
            WHERE e.field_status='NOT_APPLICABLE' AND e.field_name='Dimensions')<>7
       OR (SELECT count(*) FROM accounting.coa_account_canonical_field_evidence e
            JOIN accounting.coa_current_account_definitions d
              ON d.account_code=e.account_code AND d.definition_version=e.definition_version
            WHERE e.field_status='NOT_APPLICABLE' AND e.field_name='EffectiveTo')<>77
       OR (SELECT count(*) FROM accounting.coa_account_canonical_field_evidence e
            JOIN accounting.coa_current_account_definitions d
              ON d.account_code=e.account_code AND d.definition_version=e.definition_version
            WHERE e.field_status='NOT_APPLICABLE' AND e.field_name IN ('Nature','NormalBalance'))<>8 THEN
        RAISE EXCEPTION 'Migration 0063 baseline mismatch: accounts %, fields %, N/A total %, ParentAccountId %, Dimensions %, EffectiveTo %, header Nature/NormalBalance %; expected 81|2430|153|61|7|77|8.',
            v_accounts,v_field_rows,v_na_total,v_na_parent,v_na_dimensions,v_na_effective_to,v_na_header
            USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.coa_current_account_definitions
         WHERE posting_eligibility<>'BLOCKED'
            OR postable IS TRUE
            OR direct_posting_allowed IS TRUE
    ) OR (SELECT count(*) FROM accounting.coa_financial_events
           WHERE disposition IN ('POSTING_BLOCKED','SCOPE_BLOCKED_R1'))<>39
      OR EXISTS (SELECT 1 FROM accounting.posting_rule_versions WHERE status='ACCEPTED')
      OR EXISTS (SELECT 1 FROM accounting.posting_source_module_registry WHERE status='ACTIVE') THEN
        RAISE EXCEPTION 'Migration 0063 refuses a changed Posting fail-closed baseline.'
            USING ERRCODE='55000';
    END IF;
END;
$preflight$;

CREATE FUNCTION accounting.coa_domain_na_evidence_is_authoritative_0063(
    p_account_code varchar(6),
    p_definition_version integer,
    p_field_name text,
    p_canonical_value jsonb,
    p_source_kind text,
    p_source_evidence_status text,
    p_source_ref text,
    p_source_version smallint,
    p_source_locator text,
    p_decision_ref text,
    p_decision_version smallint
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,accounting,pg_temp
AS $function$
DECLARE
    v_definition accounting.coa_account_definitions%ROWTYPE;
    v_attribute_name text;
BEGIN
    IF p_account_code IS NULL OR p_definition_version IS NULL OR p_field_name IS NULL
       OR p_canonical_value IS DISTINCT FROM 'null'::jsonb
       OR p_source_ref IS NULL OR p_source_version IS NULL OR p_source_version<=0
       OR p_source_locator IS NULL OR btrim(p_source_locator)=''
       OR ((p_decision_ref IS NULL)<>(p_decision_version IS NULL)) THEN
        RETURN false;
    END IF;

    SELECT d.* INTO v_definition
      FROM accounting.coa_current_account_definitions d
      JOIN accounting.coa_account_registry r
        ON r.account_code=d.account_code
       AND r.record_kind='ACCOUNT'
       AND r.account_id IS NOT NULL
     WHERE d.account_code=p_account_code
       AND d.definition_version=p_definition_version;
    IF NOT FOUND THEN
        RETURN false;
    END IF;

    -- A Level-2 account is a child of a one-digit GROUP node, not another AccountId.
    -- The exact hierarchy node/source tuple is the authority for this N/A.
    IF p_field_name='ParentAccountId' THEN
        RETURN p_source_kind='ARCHITECTURE'
           AND p_source_evidence_status='VERIFIED_SOURCE_FACT'
           AND p_decision_ref IS NULL
           AND p_decision_version IS NULL
           AND EXISTS (
               SELECT 1
                 FROM accounting.coa_account_hierarchy_versions hv
                 JOIN accounting.coa_account_hierarchy_nodes h
                   ON h.hierarchy_version=hv.hierarchy_version
                 JOIN accounting.coa_account_hierarchy_sources hs
                   ON hs.hierarchy_version=h.hierarchy_version
                  AND hs.account_code=h.account_code
                  AND hs.attribute_name='parent_node_code'
                 JOIN accounting.coa_decision_evidence se
                   ON se.decision_ref=hs.source_ref
                  AND se.decision_version=hs.source_version
                WHERE hv.hierarchy_version=(SELECT max(x.hierarchy_version)
                                              FROM accounting.coa_account_hierarchy_versions x)
                  AND h.account_code=p_account_code
                  AND h.canonical_level=2
                  AND h.parent_node_kind='GROUP'
                  AND h.parent_account_code IS NULL
                  AND h.parent_group_code IS NOT NULL
                  AND hs.source_kind='ARCHITECTURE'
                  AND hs.evidence_status='VERIFIED_SOURCE_FACT'
                  AND hs.source_ref=p_source_ref
                  AND hs.source_version=p_source_version
                  AND hs.source_locator=p_source_locator
                  AND hs.source_value=to_jsonb(h.parent_node_code)
                  AND hs.decision_ref IS NULL
                  AND hs.decision_version IS NULL
                  AND se.evidence_status='SOURCE_REFERENCE'
                  AND (se.source_sha256 IS NOT NULL OR se.source_blob_sha IS NOT NULL)
           );
    END IF;

    -- Empty required_dimensions on an exact immutable subledger contract is the
    -- field-specific source for a Dimensions N/A; a generic COA source is not enough.
    IF p_field_name='Dimensions' THEN
        RETURN p_source_kind='SUBLEDGER_CONTRACT'
           AND p_source_evidence_status='VERIFIED_SOURCE_FACT'
           AND EXISTS (
               SELECT 1
                 FROM accounting.coa_current_subledger_contracts sl
                 JOIN accounting.coa_decision_evidence se
                   ON se.decision_ref=sl.source_ref
                  AND se.decision_version=sl.source_version
                WHERE sl.account_code=p_account_code
                  AND sl.contract_status='CONTROL_ONLY'
                  AND sl.subledger_type='AGGREGATE_CONTROL'
                  AND sl.reconciliation_method='AGGREGATE_ONLY_NO_DIRECT_SUBLEDGER'
                  AND cardinality(COALESCE(sl.required_dimensions,ARRAY[]::text[]))=0
                  AND sl.source_ref=p_source_ref
                  AND sl.source_version=p_source_version
                  AND p_source_locator='Migration 0046 immutable subledger contract '
                      || sl.account_code || '/v' || sl.contract_version::text
                  AND sl.decision_ref IS NOT DISTINCT FROM p_decision_ref
                  AND sl.decision_version IS NOT DISTINCT FROM p_decision_version
                  AND (
                      (sl.decision_ref IS NULL
                       AND se.evidence_status='SOURCE_REFERENCE'
                       AND (se.source_sha256 IS NOT NULL OR se.source_blob_sha IS NOT NULL))
                      OR
                      (sl.decision_ref IS NOT NULL
                       AND sl.decision_ref=sl.source_ref
                       AND sl.decision_version=sl.source_version
                       AND se.evidence_status='OWNER_DECISION_RECORDED')
                  )
           );
    END IF;

    -- Narrow, composite exception for Migration 0061: the source snapshot is
    -- corroborated by the exact Owner decision, exact executable Domain rule,
    -- immutable definition sources, active structural-header facts and child nodes.
    IF p_field_name IN ('Nature','NormalBalance')
       AND p_source_kind='CONTROLLED_WORKPAPER'
       AND p_source_evidence_status='SOURCE_SNAPSHOT'
       AND p_source_ref='COA-HEADER-NA-DOMAIN-RULE-0061'
       AND p_source_version=1
       AND p_source_locator='MDG-COA-GATE-017; combined with the exact owner-approved structural/non-postable header designation.'
       AND p_decision_ref IS NULL
       AND p_decision_version IS NULL THEN
        RETURN p_account_code IN ('1104','1106','1107','1108')
           AND v_definition.account_status='ACTIVE'
           AND v_definition.posting_eligibility='BLOCKED'
           AND v_definition.postable IS FALSE
           AND v_definition.direct_posting_allowed IS FALSE
           AND v_definition.nature IS NULL
           AND v_definition.normal_balance IS NULL
           AND v_definition.effective_from IS NULL
           AND v_definition.effective_to IS NULL
           AND EXISTS (
               SELECT 1 FROM accounting.coa_current_account_hierarchy_nodes child
                WHERE child.parent_account_code=p_account_code
           )
           AND EXISTS (
               SELECT 1 FROM accounting.coa_decision_evidence owner_evidence
                WHERE owner_evidence.decision_ref='COA-HEADERS-OWNER-DECISION-002'
                  AND owner_evidence.decision_version=1
                  AND owner_evidence.evidence_status='OWNER_DECISION_RECORDED'
           )
           AND EXISTS (
               SELECT 1 FROM accounting.coa_decision_evidence rule_evidence
                WHERE rule_evidence.decision_ref='COA-HEADER-NA-DOMAIN-RULE-0061'
                  AND rule_evidence.decision_version=1
                  AND rule_evidence.evidence_status='SOURCE_REFERENCE'
                  AND rule_evidence.source_ref='tests/MDGsm.Domain.Tests/Accounting/AccountCanonicalGateTests.cs'
                  AND rule_evidence.source_sha256='684f9a380d667e25bca6679b0df046b3fad07c85d946938ab39ed95807a3ce5e'
           )
           AND EXISTS (
               SELECT 1 FROM accounting.coa_account_definition_sources s
                WHERE s.account_code=p_account_code
                  AND s.definition_version=p_definition_version
                  AND s.attribute_name=CASE p_field_name WHEN 'Nature' THEN 'nature' WHEN 'NormalBalance' THEN 'normal_balance' END
                  AND s.source_kind='CONTROLLED_WORKPAPER'
                  AND s.evidence_status='SOURCE_SNAPSHOT'
                  AND s.source_ref=p_source_ref
                  AND s.source_version=p_source_version
                  AND s.source_locator='MDG-COA-GATE-017 plus COA-HEADERS-OWNER-DECISION-002 structural/non-postable header guard; no Nature or NormalBalance side is inferred.'
                  AND s.source_value='null'::jsonb
                  AND s.decision_ref IS NULL
                  AND s.decision_version IS NULL
           )
           AND (
               SELECT count(*)=2
                 FROM accounting.coa_account_definition_sources s
                WHERE s.account_code=p_account_code
                  AND s.definition_version=p_definition_version
                  AND s.attribute_name IN ('postable','direct_posting_allowed')
                  AND s.source_kind='OWNER_DECISION'
                  AND s.evidence_status='OWNER_DECISION_REFERENCE'
                  AND s.source_ref='COA-HEADERS-OWNER-DECISION-002'
                  AND s.source_version=1
                  AND s.source_value='false'::jsonb
                  AND s.decision_ref='COA-HEADERS-OWNER-DECISION-002'
                  AND s.decision_version=1
           );
    END IF;

    -- Other N/A values need an exact, field-specific immutable definition source.
    -- Only explicit null-capable attributes are mapped; unrecognized fields fail closed.
    v_attribute_name := CASE p_field_name
        WHEN 'AccountClass' THEN 'account_class'
        WHEN 'Nature' THEN 'nature'
        WHEN 'NormalBalance' THEN 'normal_balance'
        WHEN 'Postable' THEN 'postable'
        WHEN 'DirectPostingAllowed' THEN 'direct_posting_allowed'
        WHEN 'Status' THEN 'account_status'
        WHEN 'EffectiveFrom' THEN 'effective_from'
        WHEN 'EffectiveTo' THEN 'effective_to'
        WHEN 'TaxMode' THEN 'tax_mode'
        WHEN 'TaxTreatment' THEN 'tax_treatment'
        WHEN 'RecognitionGate' THEN 'recognition_gate'
        WHEN 'ReconciliationPolicy' THEN 'reconciliation_policy'
        WHEN 'AgingPolicy' THEN 'aging_policy'
        WHEN 'StatementMapping' THEN 'statement_mapping'
        WHEN 'SourceReference' THEN 'source_reference'
        WHEN 'DecisionReference' THEN 'decision_reference'
        WHEN 'ChangeRequestReference' THEN 'change_request_reference'
        WHEN 'AuditReference' THEN 'audit_reference'
        WHEN 'TaxModeConstraint' THEN 'tax_mode_constraint'
        WHEN 'RecognitionRule' THEN 'recognition_rule'
        ELSE NULL
    END;

    IF v_attribute_name IS NULL
       OR p_source_evidence_status NOT IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE') THEN
        RETURN false;
    END IF;

    IF (p_field_name='AccountClass' AND v_definition.account_class IS NOT NULL)
       OR (p_field_name='Nature' AND v_definition.nature IS NOT NULL)
       OR (p_field_name='NormalBalance' AND v_definition.normal_balance IS NOT NULL)
       OR (p_field_name='Postable' AND v_definition.postable IS NOT NULL)
       OR (p_field_name='DirectPostingAllowed' AND v_definition.direct_posting_allowed IS NOT NULL)
       OR (p_field_name='Status' AND v_definition.account_status IS NOT NULL)
       OR (p_field_name='EffectiveFrom' AND v_definition.effective_from IS NOT NULL)
       OR (p_field_name='EffectiveTo' AND v_definition.effective_to IS NOT NULL)
       OR (p_field_name='TaxModeConstraint' AND v_definition.tax_mode_constraint IS NOT NULL)
       OR (p_field_name='RecognitionRule' AND v_definition.recognition_rule IS NOT NULL) THEN
        RETURN false;
    END IF;

    RETURN EXISTS (
        SELECT 1
          FROM accounting.coa_account_definition_sources s
          JOIN accounting.coa_decision_evidence se
            ON se.decision_ref=s.source_ref
           AND se.decision_version=s.source_version
         WHERE s.account_code=p_account_code
           AND s.definition_version=p_definition_version
           AND s.attribute_name=v_attribute_name
           AND s.source_kind=p_source_kind
           AND s.evidence_status=p_source_evidence_status
           AND s.source_ref=p_source_ref
           AND s.source_version=p_source_version
           AND s.source_locator=p_source_locator
           AND s.source_value='null'::jsonb
           AND s.decision_ref IS NOT DISTINCT FROM p_decision_ref
           AND s.decision_version IS NOT DISTINCT FROM p_decision_version
           AND (
               (p_source_evidence_status='VERIFIED_SOURCE_FACT'
                AND p_source_kind IN ('SOURCE_REGISTER','CONTROLLED_WORKPAPER')
                AND se.evidence_status='SOURCE_REFERENCE'
                AND (se.source_sha256 IS NOT NULL OR se.source_blob_sha IS NOT NULL)
                AND p_decision_ref IS NULL)
               OR
               (p_source_evidence_status='OWNER_DECISION_REFERENCE'
                AND p_source_kind='OWNER_DECISION'
                AND p_decision_ref IS NOT NULL
                AND se.evidence_status='OWNER_DECISION_RECORDED'
                AND se.decision_ref=p_decision_ref
                AND se.decision_version=p_decision_version)
           )
    );
END;
$function$;

CREATE FUNCTION accounting.coa_domain_na_field_guard_0063()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,accounting,pg_temp
AS $function$
BEGIN
    IF NEW.field_status<>'NOT_APPLICABLE' THEN
        RETURN NEW;
    END IF;

    PERFORM pg_advisory_xact_lock(hashtext(NEW.account_code),370037);

    IF NOT accounting.coa_domain_na_evidence_is_authoritative_0063(
        NEW.account_code,NEW.definition_version,NEW.field_name,NEW.canonical_value,
        NEW.source_kind,NEW.source_evidence_status,NEW.source_ref,NEW.source_version,
        NEW.source_locator,NEW.decision_ref,NEW.decision_version
    ) THEN
        RAISE EXCEPTION 'NOT_APPLICABLE Domain field requires exact authoritative evidence for the same AccountCode, FieldName and DefinitionVersion; UNRESOLVED, PROPOSAL_ONLY and unsupported SOURCE_SNAPSHOT evidence are rejected (% / % / %).',
            NEW.account_code,NEW.field_name,NEW.definition_version
            USING ERRCODE='23514';
    END IF;

    RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION accounting.coa_domain_na_evidence_is_authoritative_0063(varchar,integer,text,jsonb,text,text,text,smallint,text,text,smallint) FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_domain_na_field_guard_0063() FROM PUBLIC;
DO $runtime_acl$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_runtime') THEN
        EXECUTE 'REVOKE ALL ON FUNCTION accounting.coa_domain_na_evidence_is_authoritative_0063(varchar,integer,text,jsonb,text,text,text,smallint,text,text,smallint) FROM mdgsm_runtime';
        EXECUTE 'REVOKE ALL ON FUNCTION accounting.coa_domain_na_field_guard_0063() FROM mdgsm_runtime';
    END IF;
END;
$runtime_acl$;

CREATE TRIGGER tr_coa_domain_field_na_guard_0063
BEFORE INSERT ON accounting.coa_account_canonical_field_evidence
FOR EACH ROW EXECUTE FUNCTION accounting.coa_domain_na_field_guard_0063();

-- The 77 historical EffectiveTo N/A rows are not rewritten. Their raw immutable
-- evidence remains available, but the current read model reports them as BLOCKED.
-- Four other EffectiveTo rows are already UNRESOLVED in Migration 0060 and remain so;
-- they are not relabeled as N/A or rewritten by this migration.
CREATE OR REPLACE VIEW accounting.coa_current_account_canonical_fields
WITH (security_barrier=true)
AS
SELECT d.account_code,r.account_id,d.definition_version,
       e.field_name,
       CASE
           WHEN e.field_name='EffectiveTo'
            AND e.field_status='NOT_APPLICABLE'
            AND e.source_evidence_status IN ('UNRESOLVED','PROPOSAL_ONLY','SOURCE_SNAPSHOT')
               THEN 'BLOCKED'
           ELSE e.field_status
       END AS field_status,
       e.canonical_value,e.candidate_value,
       e.source_kind,e.source_evidence_status,e.source_ref,e.source_version,
       e.source_locator,e.decision_ref,e.decision_version,
       CASE
           WHEN e.field_name='EffectiveTo'
            AND e.field_status='NOT_APPLICABLE'
            AND e.source_evidence_status IN ('UNRESOLVED','PROPOSAL_ONLY','SOURCE_SNAPSHOT')
               THEN 'Migration 0063: historical NOT_APPLICABLE is unsupported because no exact authoritative EffectiveTo source is recorded; original append-only evidence is preserved.'
           ELSE e.rationale
       END AS rationale,
       e.recorded_at_utc
  FROM accounting.coa_current_account_definitions d
  JOIN accounting.coa_account_registry r
    ON r.account_code=d.account_code AND r.record_kind='ACCOUNT' AND r.account_id IS NOT NULL
  JOIN accounting.coa_account_canonical_field_evidence e
    ON e.account_code=d.account_code AND e.definition_version=d.definition_version
 WHERE d.account_code<>'110809';

REVOKE ALL ON TABLE accounting.coa_current_account_canonical_fields FROM PUBLIC;

COMMENT ON FUNCTION accounting.coa_domain_na_evidence_is_authoritative_0063(varchar,integer,text,jsonb,text,text,text,smallint,text,text,smallint) IS
    'Migration 0063 field-specific N/A evidence verifier. Exact account/version/field source is required; special routes cover root hierarchy ParentAccountId, empty subledger Dimensions, and the narrowly corroborated Migration 0061 structural-header Nature/NormalBalance rule.';

COMMENT ON VIEW accounting.coa_current_account_canonical_fields IS
    'Current 81x30 Domain Canonical read model. Migration 0063 projects unsupported legacy EffectiveTo NOT_APPLICABLE rows as BLOCKED without rewriting immutable evidence history.';

DO $runtime_acl_final$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_runtime') THEN
        EXECUTE 'REVOKE ALL ON TABLE accounting.coa_account_canonical_field_evidence FROM mdgsm_runtime';
        EXECUTE 'REVOKE ALL ON FUNCTION accounting.coa_domain_na_evidence_is_authoritative_0063(varchar,integer,text,jsonb,text,text,text,smallint,text,text,smallint) FROM mdgsm_runtime';
        EXECUTE 'REVOKE ALL ON FUNCTION accounting.coa_domain_na_field_guard_0063() FROM mdgsm_runtime';
    END IF;
END;
$runtime_acl_final$;

DO $verification$
DECLARE
    v_accounts integer;
    v_rows integer;
    v_raw_na integer;
    v_valid_parent integer;
    v_valid_dimensions integer;
    v_dimensions_diagnostic jsonb;
    v_valid_header integer;
    v_unsupported_effective_to integer;
    v_projected_blocked_effective_to integer;
    v_projected_na integer;
    v_blocked_accounts integer;
    v_events integer;
    v_triggers integer;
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

    SELECT count(*)::integer INTO v_valid_parent
      FROM accounting.coa_account_canonical_field_evidence e
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=e.account_code AND d.definition_version=e.definition_version
     WHERE e.field_status='NOT_APPLICABLE'
       AND e.field_name='ParentAccountId'
       AND accounting.coa_domain_na_evidence_is_authoritative_0063(
           e.account_code,e.definition_version,e.field_name,e.canonical_value,e.source_kind,
           e.source_evidence_status,e.source_ref,e.source_version,e.source_locator,e.decision_ref,e.decision_version);

    SELECT count(*)::integer INTO v_valid_dimensions
      FROM accounting.coa_account_canonical_field_evidence e
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=e.account_code AND d.definition_version=e.definition_version
     WHERE e.field_status='NOT_APPLICABLE'
       AND e.field_name='Dimensions'
       AND accounting.coa_domain_na_evidence_is_authoritative_0063(
           e.account_code,e.definition_version,e.field_name,e.canonical_value,e.source_kind,
           e.source_evidence_status,e.source_ref,e.source_version,e.source_locator,e.decision_ref,e.decision_version);

    SELECT jsonb_agg(jsonb_build_object(
               'account_code',e.account_code,
               'field_source_ref',e.source_ref,
               'field_source_version',e.source_version,
               'field_decision_ref',e.decision_ref,
               'field_decision_version',e.decision_version,
               'field_source_kind',e.source_kind,
               'field_evidence_status',e.source_evidence_status,
               'field_source_locator',e.source_locator,
               'contract_version',sl.contract_version,
               'contract_required_dimensions',sl.required_dimensions,
               'contract_source_ref',sl.source_ref,
               'contract_source_version',sl.source_version,
               'contract_decision_ref',sl.decision_ref,
               'contract_decision_version',sl.decision_version,
               'ledger_decision_ref',se.decision_ref,
               'ledger_decision_version',se.decision_version,
               'ledger_status',se.evidence_status,
               'ledger_sha256_present',se.source_sha256 IS NOT NULL,
               'ledger_blob_sha_present',se.source_blob_sha IS NOT NULL,
               'empty_dimensions',cardinality(COALESCE(sl.required_dimensions,ARRAY[]::text[]))=0,
               'source_ref_match',sl.source_ref=e.source_ref,
               'source_version_match',sl.source_version=e.source_version,
               'decision_ref_match',sl.decision_ref IS NOT DISTINCT FROM e.decision_ref,
               'decision_version_match',sl.decision_version IS NOT DISTINCT FROM e.decision_version,
               'locator_match',e.source_locator='Migration 0046 immutable subledger contract ' || e.account_code || '/v' || sl.contract_version::text
           ) ORDER BY e.account_code)
      INTO v_dimensions_diagnostic
      FROM accounting.coa_account_canonical_field_evidence e
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=e.account_code AND d.definition_version=e.definition_version
      LEFT JOIN accounting.coa_current_subledger_contracts sl
        ON sl.account_code=e.account_code
      LEFT JOIN accounting.coa_decision_evidence se
        ON se.decision_ref=sl.source_ref AND se.decision_version=sl.source_version
     WHERE e.field_status='NOT_APPLICABLE' AND e.field_name='Dimensions';

    IF v_valid_dimensions<>7 THEN
        RAISE EXCEPTION 'Migration 0063 Dimensions evidence diagnostic: %',v_dimensions_diagnostic
            USING ERRCODE='55000';
    END IF;

    SELECT count(*)::integer INTO v_valid_header
      FROM accounting.coa_account_canonical_field_evidence e
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=e.account_code AND d.definition_version=e.definition_version
     WHERE e.field_status='NOT_APPLICABLE'
       AND e.field_name IN ('Nature','NormalBalance')
       AND accounting.coa_domain_na_evidence_is_authoritative_0063(
           e.account_code,e.definition_version,e.field_name,e.canonical_value,e.source_kind,
           e.source_evidence_status,e.source_ref,e.source_version,e.source_locator,e.decision_ref,e.decision_version);

    SELECT count(*)::integer INTO v_unsupported_effective_to
      FROM accounting.coa_account_canonical_field_evidence e
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=e.account_code AND d.definition_version=e.definition_version
     WHERE e.field_status='NOT_APPLICABLE'
       AND e.field_name='EffectiveTo'
       AND NOT accounting.coa_domain_na_evidence_is_authoritative_0063(
           e.account_code,e.definition_version,e.field_name,e.canonical_value,e.source_kind,
           e.source_evidence_status,e.source_ref,e.source_version,e.source_locator,e.decision_ref,e.decision_version);

    SELECT count(*)::integer INTO v_projected_blocked_effective_to
      FROM accounting.coa_current_account_canonical_fields
     WHERE field_name='EffectiveTo' AND field_status='BLOCKED'
       AND rationale LIKE 'Migration 0063:%';

    SELECT count(*)::integer INTO v_projected_na
      FROM accounting.coa_current_account_canonical_fields
     WHERE field_status='NOT_APPLICABLE';

    SELECT count(*)::integer INTO v_blocked_accounts
      FROM accounting.coa_current_account_definitions
     WHERE posting_eligibility='BLOCKED'
       AND postable IS NOT TRUE
       AND direct_posting_allowed IS NOT TRUE;

    SELECT count(*)::integer INTO v_events
      FROM accounting.coa_financial_events
     WHERE disposition IN ('POSTING_BLOCKED','SCOPE_BLOCKED_R1');

    SELECT count(*)::integer INTO v_triggers
      FROM pg_trigger t
     WHERE NOT t.tgisinternal
       AND t.tgrelid='accounting.coa_account_canonical_field_evidence'::regclass
       AND t.tgname IN ('tr_coa_domain_field_insert_guard','tr_coa_domain_field_na_guard_0063');

    IF v_accounts<>81 OR v_rows<>2430 OR v_raw_na<>153
       OR v_valid_parent<>61 OR v_valid_dimensions<>7 OR v_valid_header<>8
       OR v_unsupported_effective_to<>77 OR v_projected_blocked_effective_to<>77
       OR v_projected_na<>76 OR v_blocked_accounts<>81 OR v_events<>39 OR v_triggers<>2
       OR EXISTS (SELECT 1 FROM accounting.posting_rule_versions WHERE status='ACCEPTED')
       OR EXISTS (SELECT 1 FROM accounting.posting_source_module_registry WHERE status='ACTIVE') THEN
        RAISE EXCEPTION 'Migration 0063 verification failed: accounts %, fields %, raw N/A %, valid ParentAccountId %, valid Dimensions %, valid header N/A %, unsupported EffectiveTo %, projected EffectiveTo BLOCKED %, projected N/A %, blocked accounts %, blocked events %, field triggers %.',
            v_accounts,v_rows,v_raw_na,v_valid_parent,v_valid_dimensions,v_valid_header,
            v_unsupported_effective_to,v_projected_blocked_effective_to,v_projected_na,
            v_blocked_accounts,v_events,v_triggers
            USING ERRCODE='55000';
    END IF;

    IF EXISTS (SELECT 1 FROM accounting.coa_current_account_definitions
                WHERE posting_eligibility<>'BLOCKED' OR postable IS TRUE OR direct_posting_allowed IS TRUE)
       OR EXISTS (
           SELECT 1 FROM accounting.coa_account_channel_dispositions
            WHERE channel IN ('MANUAL_JOURNAL','AUTOMATIC_POSTING')
              AND disposition<>'BLOCKED'
       ) THEN
        RAISE EXCEPTION 'Migration 0063 changed an account or channel Posting boundary.'
            USING ERRCODE='55000';
    END IF;

    IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_runtime') THEN
        IF has_table_privilege('mdgsm_runtime','accounting.coa_account_canonical_field_evidence','SELECT')
           OR has_function_privilege('mdgsm_runtime',
              'accounting.coa_domain_na_evidence_is_authoritative_0063(varchar,integer,text,jsonb,text,text,text,smallint,text,text,smallint)','EXECUTE')
           OR has_function_privilege('mdgsm_runtime','accounting.coa_domain_na_field_guard_0063()','EXECUTE')
           THEN
            RAISE EXCEPTION 'Migration 0063 Runtime ACL mismatch: raw_evidence_select %, helper_execute %, trigger_execute %, chart_projection_select %.',
                has_table_privilege('mdgsm_runtime','accounting.coa_account_canonical_field_evidence','SELECT'),
                has_function_privilege('mdgsm_runtime','accounting.coa_domain_na_evidence_is_authoritative_0063(varchar,integer,text,jsonb,text,text,text,smallint,text,text,smallint)','EXECUTE'),
                has_function_privilege('mdgsm_runtime','accounting.coa_domain_na_field_guard_0063()','EXECUTE'),
                has_table_privilege('mdgsm_runtime','accounting.coa_current_chart_of_accounts','SELECT')
                USING ERRCODE='55000';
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
            RAISE EXCEPTION 'Migration 0063 public function execution must remain revoked when Runtime role is not provisioned.'
                USING ERRCODE='55000';
        END IF;
    END IF;
END;
$verification$;
