-- Migration 0060: full Domain-level, version-bound Canonical field evidence.
-- Keeps the 12-feature compatibility projection used by 0058/0059 unchanged.
-- All 30 Domain fields are recorded once per exact AccountCode + DefinitionVersion.
-- Incomplete/unsupported facts remain UNRESOLVED or BLOCKED; no Posting is released.

DO $preflight$
BEGIN
    IF to_regclass('accounting.coa_account_registry') IS NULL
       OR to_regclass('accounting.coa_current_account_definitions') IS NULL
       OR to_regclass('accounting.coa_current_account_titles') IS NULL
       OR to_regclass('accounting.coa_current_account_hierarchy_nodes') IS NULL
       OR to_regclass('accounting.coa_current_account_canonical_features') IS NULL
       OR to_regclass('accounting.coa_current_subledger_contracts') IS NULL
       OR to_regclass('accounting.manual_account_authorizations') IS NULL
       OR to_regclass('accounting.coa_stage1_account_audit') IS NULL
       OR to_regclass('accounting.coa_decision_evidence') IS NULL
       OR to_regclass('accounting.coa_event_account_dispositions') IS NULL THEN
        RAISE EXCEPTION 'Migration 0060 requires the complete versioned COA, title, hierarchy, feature, subledger and audit baseline.'
            USING ERRCODE='55000';
    END IF;

    IF to_regclass('accounting.coa_account_canonical_field_evidence') IS NOT NULL
       OR to_regclass('accounting.coa_current_account_canonical_fields') IS NOT NULL
       OR to_regprocedure('accounting.manual_journal_assert_domain_canonical_fields(text,integer)') IS NOT NULL THEN
        RAISE EXCEPTION 'Migration 0060 objects already exist; refusing ambiguous partial application.'
            USING ERRCODE='23505';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_account_registry
         WHERE record_kind='ACCOUNT' AND account_id IS NOT NULL AND account_code<>'110809')<>81
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions)<>81
       OR (SELECT count(*) FROM accounting.coa_current_account_titles)<>81
       OR (SELECT count(*) FROM accounting.coa_current_account_hierarchy_nodes)<>81
       OR (SELECT count(*) FROM accounting.coa_current_account_canonical_features)<>972
       OR (SELECT count(*) FROM accounting.coa_current_subledger_contracts WHERE account_code<>'110809')<>81
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_definitions
            WHERE account_status<>'ACTIVE'
               OR posting_eligibility<>'BLOCKED'
               OR postable IS TRUE
               OR direct_posting_allowed IS TRUE
       )
       OR EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE account_code='110809')
       OR (SELECT count(*) FROM accounting.coa_account_registry
            WHERE account_code='110809'
              AND record_kind='PROHIBITED_IDENTIFIER'
              AND account_id IS NULL)<>1
       OR EXISTS (SELECT 1 FROM accounting.coa_account_registry WHERE account_code='2115')
       OR EXISTS (SELECT 1 FROM accounting.manual_account_authorizations WHERE disposition='ALLOW')
       OR (SELECT count(*) FROM accounting.coa_decision_evidence WHERE decision_ref='WP06-7B-v0.2' AND decision_version=1)<>1 THEN
        RAISE EXCEPTION 'Migration 0060 requires the exact 81-account active-lifecycle baseline, all Posting gates closed, no 110809/2115 Account and no pre-existing Manual ALLOW.'
            USING ERRCODE='55000';
    END IF;
END;
$preflight$;

INSERT INTO accounting.coa_decision_evidence
    (decision_ref,decision_version,evidence_status,source_ref,source_sha256,source_blob_sha,evidence_locator)
VALUES
    ('COA-DOMAIN-FIELD-EVIDENCE-0060',1,'SOURCE_REFERENCE',
     'database/migrations/0060_accounting_coa_domain_field_evidence.sql',NULL,NULL,
     'Migration 0060 — exact 30-field contract copied from MDGsm.Accounting.Domain CanonicalAccountAttributes.RequiredFields; 21 RequiredVerified fields; immutable per-definition field lineage.');

CREATE TABLE accounting.coa_account_canonical_field_evidence (
    account_code varchar(6) NOT NULL,
    definition_version integer NOT NULL CHECK (definition_version>0),
    field_name text NOT NULL CHECK (field_name IN (
        'AccountId','AccountCode','TitleFa','TitleEn','ParentAccountId','Level',
        'AccountClass','Nature','NormalBalance','Postable','DirectPostingAllowed',
        'Status','EffectiveFrom','EffectiveTo','SubledgerType','FinancialEventEligibility',
        'TaxMode','TaxTreatment','RecognitionGate','ReconciliationPolicy','AgingPolicy',
        'StatementMapping','SourceReference','DecisionReference','ChangeRequestReference',
        'DefinitionVersion','AuditReference','TaxModeConstraint','RecognitionRule','Dimensions'
    )),
    field_status text NOT NULL CHECK (field_status IN (
        'VERIFIED','NOT_APPLICABLE','UNRESOLVED','BLOCKED'
    )),
    canonical_value jsonb NOT NULL,
    candidate_value jsonb,
    source_kind text NOT NULL CHECK (source_kind IN (
        'REGISTRY','OWNER_DECISION','APPROVED_TITLE','HIERARCHY','ARCHITECTURE','CANONICAL_FEATURE',
        'SUBLEDGER_CONTRACT','EVENT_DISPOSITION','CONTROLLED_WORKPAPER','SOURCE_REGISTER','PROPOSAL'
    )),
    source_evidence_status text NOT NULL CHECK (source_evidence_status IN (
        'VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE','SOURCE_SNAPSHOT','UNRESOLVED','PROPOSAL_ONLY'
    )),
    source_ref text NOT NULL,
    source_version smallint NOT NULL CHECK (source_version>0),
    source_locator text NOT NULL CHECK (btrim(source_locator)<>''),
    decision_ref text,
    decision_version smallint,
    rationale text,
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (account_code,definition_version,field_name),
    FOREIGN KEY (account_code,definition_version)
        REFERENCES accounting.coa_account_definitions(account_code,definition_version) ON DELETE RESTRICT,
    FOREIGN KEY (source_ref,source_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version) ON DELETE RESTRICT,
    FOREIGN KEY (decision_ref,decision_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version) ON DELETE RESTRICT,
    CHECK ((decision_ref IS NULL)=(decision_version IS NULL)),
    CHECK (
        (field_status='VERIFIED'
            AND canonical_value<>'null'::jsonb
            AND source_evidence_status IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE')
            AND rationale IS NULL)
        OR
        (field_status='NOT_APPLICABLE'
            AND canonical_value='null'::jsonb
            AND candidate_value IS NULL
            AND rationale IS NOT NULL AND btrim(rationale)<>'')
        OR
        (field_status IN ('UNRESOLVED','BLOCKED')
            AND rationale IS NOT NULL AND btrim(rationale)<>'')
    ),
    CHECK (isfinite(recorded_at_utc))
);

CREATE INDEX ix_coa_domain_field_status
    ON accounting.coa_account_canonical_field_evidence(field_status,field_name,account_code);

CREATE FUNCTION accounting.coa_domain_field_reject_mutation()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
    RAISE EXCEPTION 'Domain-level Canonical field evidence is append-only; corrections require a new AccountDefinition version.'
        USING ERRCODE='55000';
END;
$$;

CREATE FUNCTION accounting.coa_domain_field_guard_insert()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,accounting,pg_temp
AS $$
DECLARE
    v_expected jsonb;
    v_is_definition_backed boolean;
    v_registry_kind text;
BEGIN
    -- Serialize with the exact AccountDefinition append lock used by Migration 0037/0059.
    PERFORM pg_advisory_xact_lock(hashtext(NEW.account_code),370037);

    SELECT r.record_kind INTO v_registry_kind
      FROM accounting.coa_account_registry r
     WHERE r.account_code=NEW.account_code
     FOR KEY SHARE;
    IF v_registry_kind IS DISTINCT FROM 'ACCOUNT' THEN
        RAISE EXCEPTION 'Domain Canonical field evidence may reference only a usable ACCOUNT identifier.'
            USING ERRCODE='23514';
    END IF;

    SELECT mapping.expected_value,mapping.is_definition_backed
      INTO v_expected,v_is_definition_backed
      FROM accounting.coa_account_registry r
      JOIN accounting.coa_current_account_definitions d
        ON d.account_code=r.account_code AND d.definition_version=NEW.definition_version
      LEFT JOIN accounting.coa_current_account_titles t
        ON t.account_code=d.account_code
      LEFT JOIN accounting.coa_current_account_hierarchy_nodes h
        ON h.account_code=d.account_code
       AND h.hierarchy_version=(SELECT max(hierarchy_version)
                                  FROM accounting.coa_account_hierarchy_versions)
      LEFT JOIN accounting.coa_account_registry parent
        ON parent.account_code=h.parent_account_code
       AND parent.record_kind='ACCOUNT'
      LEFT JOIN accounting.coa_current_subledger_contracts sl
        ON sl.account_code=d.account_code
      CROSS JOIN LATERAL (
          SELECT CASE NEW.field_name
              WHEN 'AccountId' THEN to_jsonb(r.account_id::text)
              WHEN 'AccountCode' THEN to_jsonb(r.account_code::text)
              WHEN 'TitleFa' THEN to_jsonb(t.title_fa)
              WHEN 'TitleEn' THEN to_jsonb(t.title_en)
              WHEN 'ParentAccountId' THEN COALESCE(to_jsonb(parent.account_id::text),'null'::jsonb)
              WHEN 'Level' THEN to_jsonb(h.canonical_level::text)
              WHEN 'AccountClass' THEN COALESCE(to_jsonb(d.account_class::text),'null'::jsonb)
              WHEN 'Nature' THEN COALESCE(to_jsonb(d.nature::text),'null'::jsonb)
              WHEN 'NormalBalance' THEN CASE WHEN d.normal_balance IS NULL THEN 'null'::jsonb ELSE to_jsonb(initcap(lower(d.normal_balance::text))) END
              WHEN 'Postable' THEN COALESCE(to_jsonb(d.postable::text),'null'::jsonb)
              WHEN 'DirectPostingAllowed' THEN COALESCE(to_jsonb(d.direct_posting_allowed::text),'null'::jsonb)
              WHEN 'Status' THEN to_jsonb(initcap(lower(d.account_status::text)))
              WHEN 'EffectiveFrom' THEN COALESCE(to_jsonb(d.effective_from::text),'null'::jsonb)
              WHEN 'EffectiveTo' THEN COALESCE(to_jsonb(d.effective_to::text),'null'::jsonb)
              WHEN 'SubledgerType' THEN COALESCE(to_jsonb(sl.subledger_type::text),'null'::jsonb)
              WHEN 'FinancialEventEligibility' THEN to_jsonb(
                  'ALLOW[]|FORBID[' ||
                  COALESCE((
                      SELECT string_agg(x.event_code,chr(31) ORDER BY x.event_code)
                        FROM accounting.coa_event_account_dispositions x
                       WHERE x.account_code=d.account_code
                         AND x.disposition='FORBIDDEN'
                  ),'') || ']'
              )
              WHEN 'ReconciliationPolicy' THEN COALESCE(to_jsonb(sl.reconciliation_method::text),'null'::jsonb)
              WHEN 'SourceReference' THEN to_jsonb(r.source_ref::text)
              WHEN 'DefinitionVersion' THEN to_jsonb(d.definition_version::text)
              WHEN 'TaxModeConstraint' THEN COALESCE(to_jsonb(d.tax_mode_constraint::text),'null'::jsonb)
              WHEN 'RecognitionRule' THEN COALESCE(to_jsonb(d.recognition_rule::text),'null'::jsonb)
              WHEN 'Dimensions' THEN COALESCE(
                  (SELECT to_jsonb(string_agg(x.dimension,chr(31) ORDER BY x.dimension))
                     FROM unnest(COALESCE(sl.required_dimensions,ARRAY[]::text[])) x(dimension)),
                  'null'::jsonb
              )
              ELSE 'null'::jsonb
          END AS expected_value,
          (NEW.field_name IN (
              'AccountId','AccountCode','TitleFa','TitleEn','ParentAccountId','Level',
              'AccountClass','Nature','NormalBalance','Postable','DirectPostingAllowed',
              'Status','EffectiveFrom','EffectiveTo','SubledgerType','FinancialEventEligibility',
              'ReconciliationPolicy','SourceReference','DefinitionVersion','TaxModeConstraint',
              'RecognitionRule','Dimensions'
          )) AS is_definition_backed
      ) mapping
     WHERE r.account_code=NEW.account_code;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Domain Canonical field evidence must bind to an exact existing AccountDefinition version.'
            USING ERRCODE='23503';
    END IF;

    -- A non-definition-backed field can become VERIFIED only from an exact,
    -- immutable, field-specific source row bound to this AccountDefinition version.
    -- A generic decision/source reference is deliberately insufficient.
    IF NEW.field_status='VERIFIED' AND NOT v_is_definition_backed AND NOT EXISTS (
        SELECT 1
          FROM accounting.coa_account_definition_sources s
         WHERE s.account_code=NEW.account_code
           AND s.definition_version=NEW.definition_version
           AND s.attribute_name = CASE NEW.field_name
               WHEN 'TaxMode' THEN 'tax_mode'
               WHEN 'TaxTreatment' THEN 'tax_treatment'
               WHEN 'RecognitionGate' THEN 'recognition_gate'
               WHEN 'AgingPolicy' THEN 'aging_policy'
               WHEN 'StatementMapping' THEN 'statement_mapping'
               WHEN 'DecisionReference' THEN 'decision_reference'
               WHEN 'ChangeRequestReference' THEN 'change_request_reference'
               WHEN 'AuditReference' THEN 'audit_reference'
           END
           AND s.source_kind=NEW.source_kind
           AND s.evidence_status=NEW.source_evidence_status
           AND s.source_ref=NEW.source_ref
           AND s.source_version=NEW.source_version
           AND s.source_locator=NEW.source_locator
           AND s.source_value IS NOT DISTINCT FROM NEW.canonical_value
           AND s.decision_ref IS NOT DISTINCT FROM NEW.decision_ref
           AND s.decision_version IS NOT DISTINCT FROM NEW.decision_version
           AND (
               (NEW.source_evidence_status='OWNER_DECISION_REFERENCE'
                AND NEW.source_kind='OWNER_DECISION'
                AND EXISTS (
                    SELECT 1 FROM accounting.coa_decision_evidence owner_evidence
                     WHERE owner_evidence.decision_ref=NEW.decision_ref
                       AND owner_evidence.decision_version=NEW.decision_version
                       AND owner_evidence.evidence_status='OWNER_DECISION_RECORDED'
                ))
               OR
               (NEW.source_evidence_status='VERIFIED_SOURCE_FACT'
                AND NEW.source_kind IN ('SOURCE_REGISTER','CONTROLLED_WORKPAPER')
                AND EXISTS (
                    SELECT 1 FROM accounting.coa_decision_evidence source_evidence
                     WHERE source_evidence.decision_ref=NEW.source_ref
                       AND source_evidence.decision_version=NEW.source_version
                       AND source_evidence.evidence_status='SOURCE_REFERENCE'
                       AND (source_evidence.source_sha256 IS NOT NULL
                            OR source_evidence.source_blob_sha IS NOT NULL)
                ))
           )
    ) THEN
        RAISE EXCEPTION 'VERIFIED Domain field has no exact field-specific authoritative source projection yet; a matching source row for this field, value, version and decision is required (% / %).',
            NEW.account_code,NEW.field_name
            USING ERRCODE='23514';
    END IF;

    IF v_is_definition_backed AND v_expected IS DISTINCT FROM NEW.canonical_value THEN
        RAISE EXCEPTION 'Domain Canonical field value must match the exact immutable AccountDefinition/source projection (% / % / %).',
            NEW.account_code,NEW.definition_version,NEW.field_name
            USING ERRCODE='23514';
    END IF;

    IF NEW.field_status='VERIFIED' THEN
        IF NEW.source_evidence_status NOT IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE')
           OR (NEW.source_evidence_status='OWNER_DECISION_REFERENCE' AND
               (NEW.decision_ref IS NULL OR NOT EXISTS (
                   SELECT 1 FROM accounting.coa_decision_evidence e
                    WHERE e.decision_ref=NEW.decision_ref
                      AND e.decision_version=NEW.decision_version
                      AND e.evidence_status='OWNER_DECISION_RECORDED'
               )))
           OR (NEW.decision_ref IS NOT NULL AND NOT EXISTS (
               SELECT 1 FROM accounting.coa_decision_evidence e
                WHERE e.decision_ref=NEW.decision_ref
                  AND e.decision_version=NEW.decision_version
                  AND e.evidence_status='OWNER_DECISION_RECORDED'
           )) THEN
            RAISE EXCEPTION 'VERIFIED Domain field requires an exact accepted source or Owner decision reference (% / %).',
                NEW.account_code,NEW.field_name
                USING ERRCODE='23514';
        END IF;
    ELSIF NEW.field_status='NOT_APPLICABLE' THEN
        IF NEW.candidate_value IS NOT NULL THEN
            RAISE EXCEPTION 'NOT_APPLICABLE Domain field cannot retain a candidate value (% / %).',
                NEW.account_code,NEW.field_name
                USING ERRCODE='23514';
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

CREATE FUNCTION accounting.coa_domain_field_require_complete_definition()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,accounting,pg_temp
AS $$
DECLARE
    v_count integer;
    v_distinct integer;
BEGIN
    SELECT count(*)::integer,count(DISTINCT field_name)::integer
      INTO v_count,v_distinct
      FROM accounting.coa_account_canonical_field_evidence
     WHERE account_code=NEW.account_code
       AND definition_version=NEW.definition_version;

    IF v_count<>30 OR v_distinct<>30 THEN
        RAISE EXCEPTION 'Every new AccountDefinition version requires exactly 30 Domain Canonical field records; account %, version %, rows %, distinct fields %.',
            NEW.account_code,NEW.definition_version,v_count,v_distinct
            USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;

CREATE TRIGGER tr_coa_domain_field_insert_guard
BEFORE INSERT ON accounting.coa_account_canonical_field_evidence
FOR EACH ROW EXECUTE FUNCTION accounting.coa_domain_field_guard_insert();

CREATE TRIGGER tr_coa_domain_field_immutable
BEFORE UPDATE OR DELETE ON accounting.coa_account_canonical_field_evidence
FOR EACH ROW EXECUTE FUNCTION accounting.coa_domain_field_reject_mutation();

CREATE TRIGGER tr_coa_domain_field_no_truncate
BEFORE TRUNCATE ON accounting.coa_account_canonical_field_evidence
FOR EACH STATEMENT EXECUTE FUNCTION accounting.coa_domain_field_reject_mutation();

CREATE CONSTRAINT TRIGGER tr_coa_definition_requires_domain_fields
AFTER INSERT ON accounting.coa_account_definitions
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION accounting.coa_domain_field_require_complete_definition();

-- One exact 30-field record per current account definition. Candidate text from
-- the source register is retained separately and is never promoted implicitly.
WITH base AS (
    SELECT r.account_code,r.account_id,r.source_ref AS registry_source_ref,
           r.source_version AS registry_source_version,r.source_locator AS registry_source_locator,
           d.definition_version,d.account_class,d.nature,d.normal_balance,
           d.postable,d.direct_posting_allowed,d.account_status,d.effective_from,d.effective_to,
           d.tax_mode_constraint,d.recognition_rule,
           t.title_fa,t.title_en,
           tfs.source_ref AS title_fa_source_ref,tfs.source_version AS title_fa_source_version,
           tfs.source_locator AS title_fa_source_locator,tfs.decision_ref AS title_fa_decision_ref,
           tfs.decision_version AS title_fa_decision_version,
           tes.source_ref AS title_en_source_ref,tes.source_version AS title_en_source_version,
           tes.source_locator AS title_en_source_locator,tes.decision_ref AS title_en_decision_ref,
           tes.decision_version AS title_en_decision_version,
           h.hierarchy_version,h.canonical_level,h.parent_account_code,parent.account_id AS parent_account_id,
           hls.source_ref AS level_source_ref,hls.source_version AS level_source_version,
           hls.source_locator AS level_source_locator,hls.source_kind AS level_source_kind,
           hls.evidence_status AS level_evidence_status,hls.decision_ref AS level_decision_ref,
           hls.decision_version AS level_decision_version,
           hps.source_ref AS parent_source_ref,hps.source_version AS parent_source_version,
           hps.source_locator AS parent_source_locator,hps.source_kind AS parent_source_kind,
           hps.evidence_status AS parent_evidence_status,hps.decision_ref AS parent_decision_ref,
           hps.decision_version AS parent_decision_version,
           sl.contract_version,sl.contract_status,sl.subledger_type,sl.reconciliation_method,
           sl.required_dimensions,sl.source_ref AS subledger_source_ref,
           sl.source_version AS subledger_source_version,sl.decision_ref AS subledger_decision_ref,
           sl.decision_version AS subledger_decision_version,
           features.items AS feature_evidence,
           audit.source_register_snapshot,
           (SELECT jsonb_agg(jsonb_build_object('eventCode',x.event_code,'disposition',x.disposition,
                                               'rationale',x.rationale) ORDER BY x.event_code,x.disposition)
              FROM accounting.coa_event_account_dispositions x
             WHERE x.account_code=r.account_code) AS event_candidates
      FROM accounting.coa_account_registry r
      JOIN accounting.coa_current_account_definitions d USING(account_code)
      JOIN accounting.coa_current_account_titles t USING(account_code)
      JOIN accounting.coa_current_account_hierarchy_nodes h USING(account_code)
      LEFT JOIN accounting.coa_account_registry parent
        ON parent.account_code=h.parent_account_code AND parent.record_kind='ACCOUNT'
      LEFT JOIN accounting.coa_account_title_sources tfs
        ON tfs.account_code=t.account_code AND tfs.title_version=t.title_version
       AND tfs.attribute_name='title_fa'
      LEFT JOIN accounting.coa_account_title_sources tes
        ON tes.account_code=t.account_code AND tes.title_version=t.title_version
       AND tes.attribute_name='title_en'
      LEFT JOIN accounting.coa_account_hierarchy_sources hls
        ON hls.hierarchy_version=h.hierarchy_version AND hls.account_code=h.account_code
       AND hls.attribute_name='canonical_level'
      LEFT JOIN accounting.coa_account_hierarchy_sources hps
        ON hps.hierarchy_version=h.hierarchy_version AND hps.account_code=h.account_code
       AND hps.attribute_name='parent_node_code'
      LEFT JOIN accounting.coa_current_subledger_contracts sl ON sl.account_code=r.account_code
      LEFT JOIN accounting.coa_stage1_account_audit audit
        ON audit.batch_id='COA-STAGE1-AUDIT-0042' AND audit.account_code=r.account_code
      LEFT JOIN LATERAL (
          SELECT jsonb_object_agg(f.feature_name,jsonb_build_object(
                     'featureStatus',f.feature_status,'canonicalValue',f.canonical_value,
                     'candidateValue',f.candidate_value,'sourceKind',f.source_kind,
                     'sourceEvidenceStatus',f.source_evidence_status,'sourceRef',f.source_ref,
                     'sourceVersion',f.source_version,'sourceLocator',f.source_locator,
                     'decisionRef',f.decision_ref,'decisionVersion',f.decision_version,
                     'rationale',f.rationale)) AS items
            FROM accounting.coa_current_account_canonical_features f
           WHERE f.account_code=r.account_code AND f.definition_version=d.definition_version
      ) features ON true
     WHERE r.record_kind='ACCOUNT' AND r.account_code<>'110809'
),
field_rows AS (
    SELECT b.*,
           field.field_name,field.field_status,field.canonical_value,field.candidate_value,
           field.source_kind,field.source_evidence_status,field.source_ref,field.source_version,
           field.source_locator,field.decision_ref,field.decision_version,field.rationale
      FROM base b
      CROSS JOIN LATERAL (
          SELECT
              v.field_name,
              v.field_status,
              v.canonical_value,
              v.candidate_value,
              v.source_kind,
              v.source_evidence_status,
              v.source_ref,
              v.source_version,
              v.source_locator,
              v.decision_ref,
              v.decision_version,
              v.rationale
          FROM (VALUES
              ('AccountId'::text,'VERIFIED'::text,to_jsonb(b.account_id::text),NULL::jsonb,
               'REGISTRY'::text,'VERIFIED_SOURCE_FACT'::text,b.registry_source_ref,b.registry_source_version,b.registry_source_locator,NULL::text,NULL::smallint,NULL::text),
              ('AccountCode','VERIFIED',to_jsonb(b.account_code::text),NULL::jsonb,
               'REGISTRY','VERIFIED_SOURCE_FACT',b.registry_source_ref,b.registry_source_version,b.registry_source_locator,NULL,NULL,NULL),
              ('TitleFa','VERIFIED',to_jsonb(b.title_fa),NULL::jsonb,
               'APPROVED_TITLE','OWNER_DECISION_REFERENCE',COALESCE(b.title_fa_source_ref,b.registry_source_ref),
               COALESCE(b.title_fa_source_version,b.registry_source_version),
               COALESCE(b.title_fa_source_locator,b.registry_source_locator),
               b.title_fa_decision_ref,b.title_fa_decision_version,NULL),
              ('TitleEn','VERIFIED',to_jsonb(b.title_en),NULL::jsonb,
               'APPROVED_TITLE','OWNER_DECISION_REFERENCE',COALESCE(b.title_en_source_ref,b.registry_source_ref),
               COALESCE(b.title_en_source_version,b.registry_source_version),
               COALESCE(b.title_en_source_locator,b.registry_source_locator),
               b.title_en_decision_ref,b.title_en_decision_version,NULL),
              ('ParentAccountId',
               CASE WHEN b.parent_account_code IS NULL THEN 'NOT_APPLICABLE' ELSE 'VERIFIED' END,
               COALESCE(to_jsonb(b.parent_account_id::text),'null'::jsonb),NULL::jsonb,
               COALESCE(b.parent_source_kind,'HIERARCHY'),
               COALESCE(b.parent_evidence_status,'VERIFIED_SOURCE_FACT'),
               COALESCE(b.parent_source_ref,b.registry_source_ref),
               COALESCE(b.parent_source_version,b.registry_source_version),
               COALESCE(b.parent_source_locator,b.registry_source_locator),
               b.parent_decision_ref,b.parent_decision_version,
               CASE WHEN b.parent_account_code IS NULL THEN 'Level-2 account is a child of its one-digit group, not another AccountId.' ELSE NULL END),
              ('Level','VERIFIED',to_jsonb(b.canonical_level::text),NULL::jsonb,
               COALESCE(b.level_source_kind,'HIERARCHY'),COALESCE(b.level_evidence_status,'VERIFIED_SOURCE_FACT'),
               COALESCE(b.level_source_ref,b.registry_source_ref),COALESCE(b.level_source_version,b.registry_source_version),
               COALESCE(b.level_source_locator,b.registry_source_locator),b.level_decision_ref,b.level_decision_version,NULL),
              ('AccountClass',
               CASE
                   WHEN b.feature_evidence->'AccountClass'->>'featureStatus'='VERIFIED'
                    AND b.feature_evidence->'AccountClass'->>'sourceEvidenceStatus'
                        IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE') THEN 'VERIFIED'
                   WHEN b.feature_evidence->'AccountClass'->>'featureStatus'='NOT_APPLICABLE'
                        THEN 'NOT_APPLICABLE'
                   WHEN b.feature_evidence->'AccountClass'->>'featureStatus'='UNRESOLVED'
                     OR b.feature_evidence->'AccountClass'->>'sourceEvidenceStatus'='UNRESOLVED'
                        THEN 'UNRESOLVED'
                   ELSE 'BLOCKED' END,
               COALESCE(b.feature_evidence->'AccountClass'->'canonicalValue','null'::jsonb),
               COALESCE(b.feature_evidence->'AccountClass'->'candidateValue',b.source_register_snapshot->'AccountClass'),
               COALESCE(b.feature_evidence->'AccountClass'->>'sourceKind','SOURCE_REGISTER'),
               COALESCE(b.feature_evidence->'AccountClass'->>'sourceEvidenceStatus','UNRESOLVED'),
               COALESCE(b.feature_evidence->'AccountClass'->>'sourceRef',b.registry_source_ref),
               COALESCE((b.feature_evidence->'AccountClass'->>'sourceVersion')::smallint,b.registry_source_version),
               COALESCE(b.feature_evidence->'AccountClass'->>'sourceLocator',b.registry_source_locator),
               b.feature_evidence->'AccountClass'->>'decisionRef',
               (b.feature_evidence->'AccountClass'->>'decisionVersion')::smallint,
               CASE WHEN b.feature_evidence->'AccountClass'->>'featureStatus'='VERIFIED'
                          AND b.feature_evidence->'AccountClass'->>'sourceEvidenceStatus'
                              IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE') THEN NULL
                    ELSE 'AccountClass source/canonical reconciliation is not accepted for this exact definition version.' END),
              ('Nature',
               CASE
                   WHEN b.feature_evidence->'Nature'->>'featureStatus'='VERIFIED'
                    AND b.feature_evidence->'Nature'->>'sourceEvidenceStatus'
                        IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE') THEN 'VERIFIED'
                   WHEN b.feature_evidence->'Nature'->>'featureStatus'='NOT_APPLICABLE'
                        THEN 'NOT_APPLICABLE'
                   WHEN b.feature_evidence->'Nature'->>'featureStatus'='UNRESOLVED'
                     OR b.feature_evidence->'Nature'->>'sourceEvidenceStatus'='UNRESOLVED'
                        THEN 'UNRESOLVED'
                   ELSE 'BLOCKED' END,
               COALESCE(b.feature_evidence->'Nature'->'canonicalValue','null'::jsonb),
               COALESCE(b.feature_evidence->'Nature'->'candidateValue',b.source_register_snapshot->'Nature / ماهیت'),
               COALESCE(b.feature_evidence->'Nature'->>'sourceKind','SOURCE_REGISTER'),
               COALESCE(b.feature_evidence->'Nature'->>'sourceEvidenceStatus','UNRESOLVED'),
               COALESCE(b.feature_evidence->'Nature'->>'sourceRef',b.registry_source_ref),
               COALESCE((b.feature_evidence->'Nature'->>'sourceVersion')::smallint,b.registry_source_version),
               COALESCE(b.feature_evidence->'Nature'->>'sourceLocator',b.registry_source_locator),
               b.feature_evidence->'Nature'->>'decisionRef',
               (b.feature_evidence->'Nature'->>'decisionVersion')::smallint,
               CASE WHEN b.feature_evidence->'Nature'->>'featureStatus'='VERIFIED'
                          AND b.feature_evidence->'Nature'->>'sourceEvidenceStatus'
                              IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE') THEN NULL
                    ELSE 'Nature remains unresolved/blocked until an exact accepted source or Owner decision binds this definition version.' END),
              ('NormalBalance',
               CASE
                   WHEN b.feature_evidence->'NormalBalance'->>'featureStatus'='VERIFIED'
                    AND b.feature_evidence->'NormalBalance'->>'sourceEvidenceStatus'
                        IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE') THEN 'VERIFIED'
                   WHEN b.feature_evidence->'NormalBalance'->>'featureStatus'='NOT_APPLICABLE'
                        THEN 'NOT_APPLICABLE'
                   WHEN b.feature_evidence->'NormalBalance'->>'featureStatus'='UNRESOLVED'
                     OR b.feature_evidence->'NormalBalance'->>'sourceEvidenceStatus'='UNRESOLVED'
                        THEN 'UNRESOLVED'
                   ELSE 'BLOCKED' END,
               COALESCE(CASE WHEN b.normal_balance IS NULL THEN 'null'::jsonb ELSE to_jsonb(initcap(lower(b.normal_balance::text))) END,'null'::jsonb),
               COALESCE(b.feature_evidence->'NormalBalance'->'candidateValue',b.source_register_snapshot->'NormalBalance'),
               COALESCE(b.feature_evidence->'NormalBalance'->>'sourceKind','SOURCE_REGISTER'),
               COALESCE(b.feature_evidence->'NormalBalance'->>'sourceEvidenceStatus','UNRESOLVED'),
               COALESCE(b.feature_evidence->'NormalBalance'->>'sourceRef',b.registry_source_ref),
               COALESCE((b.feature_evidence->'NormalBalance'->>'sourceVersion')::smallint,b.registry_source_version),
               COALESCE(b.feature_evidence->'NormalBalance'->>'sourceLocator',b.registry_source_locator),
               b.feature_evidence->'NormalBalance'->>'decisionRef',
               (b.feature_evidence->'NormalBalance'->>'decisionVersion')::smallint,
               CASE WHEN b.feature_evidence->'NormalBalance'->>'featureStatus'='VERIFIED'
                          AND b.feature_evidence->'NormalBalance'->>'sourceEvidenceStatus'
                              IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE') THEN NULL
                    ELSE 'NormalBalance remains unresolved/blocked where the accepted source does not establish one exact normal side.' END),
              ('Postable',
               CASE
                   WHEN b.feature_evidence->'Postable'->>'featureStatus'='VERIFIED'
                    AND b.feature_evidence->'Postable'->>'sourceEvidenceStatus'
                        IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE') THEN 'VERIFIED'
                   WHEN b.feature_evidence->'Postable'->>'featureStatus'='NOT_APPLICABLE'
                        THEN 'NOT_APPLICABLE'
                   WHEN b.feature_evidence->'Postable'->>'featureStatus'='UNRESOLVED'
                     OR b.feature_evidence->'Postable'->>'sourceEvidenceStatus'='UNRESOLVED'
                        THEN 'UNRESOLVED'
                   ELSE 'BLOCKED' END,
               COALESCE(to_jsonb(b.postable::text),'null'::jsonb),
               COALESCE(b.feature_evidence->'Postable'->'candidateValue',b.source_register_snapshot->'Postable'),
               COALESCE(b.feature_evidence->'Postable'->>'sourceKind','SOURCE_REGISTER'),
               COALESCE(b.feature_evidence->'Postable'->>'sourceEvidenceStatus','UNRESOLVED'),
               COALESCE(b.feature_evidence->'Postable'->>'sourceRef',b.registry_source_ref),
               COALESCE((b.feature_evidence->'Postable'->>'sourceVersion')::smallint,b.registry_source_version),
               COALESCE(b.feature_evidence->'Postable'->>'sourceLocator',b.registry_source_locator),
               b.feature_evidence->'Postable'->>'decisionRef',
               (b.feature_evidence->'Postable'->>'decisionVersion')::smallint,
               CASE WHEN b.feature_evidence->'Postable'->>'featureStatus'='VERIFIED'
                          AND b.feature_evidence->'Postable'->>'sourceEvidenceStatus'
                              IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE') THEN NULL
                    ELSE 'Posting remains blocked until Postable has exact accepted evidence and independent release authorization.' END),
              ('DirectPostingAllowed',
               CASE
                   WHEN b.feature_evidence->'DirectPostingAllowed'->>'featureStatus'='VERIFIED'
                    AND b.feature_evidence->'DirectPostingAllowed'->>'sourceEvidenceStatus'
                        IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE') THEN 'VERIFIED'
                   WHEN b.feature_evidence->'DirectPostingAllowed'->>'featureStatus'='NOT_APPLICABLE'
                        THEN 'NOT_APPLICABLE'
                   WHEN b.feature_evidence->'DirectPostingAllowed'->>'featureStatus'='UNRESOLVED'
                     OR b.feature_evidence->'DirectPostingAllowed'->>'sourceEvidenceStatus'='UNRESOLVED'
                        THEN 'UNRESOLVED'
                   ELSE 'BLOCKED' END,
               COALESCE(to_jsonb(b.direct_posting_allowed::text),'null'::jsonb),
               COALESCE(b.feature_evidence->'DirectPostingAllowed'->'candidateValue',b.source_register_snapshot->'DirectPostingAllowed'),
               COALESCE(b.feature_evidence->'DirectPostingAllowed'->>'sourceKind','SOURCE_REGISTER'),
               COALESCE(b.feature_evidence->'DirectPostingAllowed'->>'sourceEvidenceStatus','UNRESOLVED'),
               COALESCE(b.feature_evidence->'DirectPostingAllowed'->>'sourceRef',b.registry_source_ref),
               COALESCE((b.feature_evidence->'DirectPostingAllowed'->>'sourceVersion')::smallint,b.registry_source_version),
               COALESCE(b.feature_evidence->'DirectPostingAllowed'->>'sourceLocator',b.registry_source_locator),
               b.feature_evidence->'DirectPostingAllowed'->>'decisionRef',
               (b.feature_evidence->'DirectPostingAllowed'->>'decisionVersion')::smallint,
               CASE WHEN b.feature_evidence->'DirectPostingAllowed'->>'featureStatus'='VERIFIED'
                          AND b.feature_evidence->'DirectPostingAllowed'->>'sourceEvidenceStatus'
                              IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE') THEN NULL
                    ELSE 'Direct/manual posting remains blocked until exact channel-specific evidence and authority are recorded.' END),
              ('Status','VERIFIED',to_jsonb(initcap(lower(b.account_status::text))),NULL::jsonb,
               COALESCE(b.feature_evidence->'LifecycleStatus'->>'sourceKind','OWNER_DECISION'),
               COALESCE(b.feature_evidence->'LifecycleStatus'->>'sourceEvidenceStatus','OWNER_DECISION_REFERENCE'),
               COALESCE(b.feature_evidence->'LifecycleStatus'->>'sourceRef','COA-OWNER-ACTIVATE-ALL-81-20261226'),
               COALESCE((b.feature_evidence->'LifecycleStatus'->>'sourceVersion')::smallint,1::smallint),
               COALESCE(b.feature_evidence->'LifecycleStatus'->>'sourceLocator',
                        'Migration 0051 Product Owner lifecycle decision'),
               b.feature_evidence->'LifecycleStatus'->>'decisionRef',
               (b.feature_evidence->'LifecycleStatus'->>'decisionVersion')::smallint,NULL),
              ('EffectiveFrom',
               CASE
                   WHEN b.effective_from IS NOT NULL
                    AND b.feature_evidence->'EffectiveFrom'->>'featureStatus'='VERIFIED'
                    AND b.feature_evidence->'EffectiveFrom'->>'sourceEvidenceStatus'
                        IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE') THEN 'VERIFIED'
                   WHEN b.feature_evidence->'EffectiveFrom'->>'featureStatus'='NOT_APPLICABLE'
                        THEN 'NOT_APPLICABLE'
                   WHEN b.feature_evidence->'EffectiveFrom'->>'featureStatus'='UNRESOLVED'
                     OR b.feature_evidence->'EffectiveFrom'->>'sourceEvidenceStatus'='UNRESOLVED'
                        THEN 'UNRESOLVED'
                   ELSE 'BLOCKED' END,
               COALESCE(to_jsonb(b.effective_from::text),'null'::jsonb),
               COALESCE(b.feature_evidence->'EffectiveFrom'->'candidateValue',b.source_register_snapshot->'EffectiveFrom'),
               COALESCE(b.feature_evidence->'EffectiveFrom'->>'sourceKind','SOURCE_REGISTER'),
               COALESCE(b.feature_evidence->'EffectiveFrom'->>'sourceEvidenceStatus','UNRESOLVED'),
               COALESCE(b.feature_evidence->'EffectiveFrom'->>'sourceRef',b.registry_source_ref),
               COALESCE((b.feature_evidence->'EffectiveFrom'->>'sourceVersion')::smallint,b.registry_source_version),
               COALESCE(b.feature_evidence->'EffectiveFrom'->>'sourceLocator',b.registry_source_locator),
               b.feature_evidence->'EffectiveFrom'->>'decisionRef',
               (b.feature_evidence->'EffectiveFrom'->>'decisionVersion')::smallint,
               CASE WHEN b.effective_from IS NOT NULL
                          AND b.feature_evidence->'EffectiveFrom'->>'featureStatus'='VERIFIED'
                          AND b.feature_evidence->'EffectiveFrom'->>'sourceEvidenceStatus'
                              IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE') THEN NULL
                    ELSE 'No independently accepted effective start date is present for this account definition.' END),
              ('EffectiveTo',
               CASE WHEN b.effective_to IS NULL THEN 'NOT_APPLICABLE'
                    WHEN b.feature_evidence->'EffectiveTo'->>'featureStatus'='VERIFIED'
                     AND b.feature_evidence->'EffectiveTo'->>'sourceEvidenceStatus'
                         IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE') THEN 'VERIFIED'
                    WHEN b.feature_evidence->'EffectiveTo'->>'featureStatus'='UNRESOLVED'
                      OR b.feature_evidence->'EffectiveTo'->>'sourceEvidenceStatus'='UNRESOLVED' THEN 'UNRESOLVED'
                    ELSE 'BLOCKED' END,
               COALESCE(to_jsonb(b.effective_to::text),'null'::jsonb),
               CASE WHEN b.effective_to IS NULL THEN NULL
                    ELSE COALESCE(b.feature_evidence->'EffectiveTo'->'candidateValue',b.source_register_snapshot->'EffectiveTo') END,
               COALESCE(b.feature_evidence->'EffectiveTo'->>'sourceKind','SOURCE_REGISTER'),
               COALESCE(b.feature_evidence->'EffectiveTo'->>'sourceEvidenceStatus','UNRESOLVED'),
               COALESCE(b.feature_evidence->'EffectiveTo'->>'sourceRef',b.registry_source_ref),
               COALESCE((b.feature_evidence->'EffectiveTo'->>'sourceVersion')::smallint,b.registry_source_version),
               COALESCE(b.feature_evidence->'EffectiveTo'->>'sourceLocator',b.registry_source_locator),
               b.feature_evidence->'EffectiveTo'->>'decisionRef',
               (b.feature_evidence->'EffectiveTo'->>'decisionVersion')::smallint,
               CASE WHEN b.effective_to IS NULL THEN 'No expiry date is defined; the interval remains open until an immutable superseding definition is recorded.'
                    ELSE 'The end date requires an exact accepted source or Owner decision.' END),
              ('SubledgerType',
               CASE WHEN b.contract_status IN ('UNRESOLVED','SCOPE_DEFERRED','PROHIBITED','DESIGN_ONLY','DRAFT')
                    THEN 'BLOCKED' ELSE 'VERIFIED' END,
               COALESCE(to_jsonb(b.subledger_type::text),'null'::jsonb),
               COALESCE(b.source_register_snapshot->'SubledgerRequired',b.source_register_snapshot->'Subledger & Dimensions'),
               'SUBLEDGER_CONTRACT','VERIFIED_SOURCE_FACT',
               COALESCE(b.subledger_source_ref,b.registry_source_ref),
               COALESCE(b.subledger_source_version,b.registry_source_version),
               'Migration 0046 immutable subledger contract '||b.account_code||'/v'||COALESCE(b.contract_version,0)::text,
               b.subledger_decision_ref,b.subledger_decision_version,
               CASE WHEN b.contract_status IN ('UNRESOLVED','SCOPE_DEFERRED','PROHIBITED','DESIGN_ONLY','DRAFT')
                    THEN 'Subledger classification is unresolved, deferred or design-only for this account.'
                    ELSE NULL END),
              ('FinancialEventEligibility','VERIFIED',
               to_jsonb('ALLOW[]|FORBID[' || COALESCE((
                   SELECT string_agg(x.event_code,chr(31) ORDER BY x.event_code)
                     FROM accounting.coa_event_account_dispositions x
                    WHERE x.account_code=b.account_code AND x.disposition='FORBIDDEN'
               ),'') || ']'),
               COALESCE(b.event_candidates,'[]'::jsonb),
               'CONTROLLED_WORKPAPER','VERIFIED_SOURCE_FACT','WP06-7B-v0.2',1,
               '§7B — no positive ALLOW disposition is accepted; only explicit global FORBIDDEN event ids are represented in the Domain forbidden set.',NULL,NULL,NULL),
              ('TaxMode','UNRESOLVED','null'::jsonb,
               COALESCE(b.source_register_snapshot->'TaxModeConstraint','null'::jsonb),
               'SOURCE_REGISTER','UNRESOLVED',b.registry_source_ref,b.registry_source_version,
               b.registry_source_locator,NULL,NULL,
               'TaxMode is event-scoped; the account register does not establish an account-level numeric TaxMode.'),
              ('TaxTreatment','UNRESOLVED','null'::jsonb,
               COALESCE(b.source_register_snapshot->'TaxModeConstraint','null'::jsonb),
               'SOURCE_REGISTER','UNRESOLVED',b.registry_source_ref,b.registry_source_version,
               b.registry_source_locator,NULL,NULL,
               'No independently accepted account-level TaxTreatment is available; tax policy remains event/TaxMode controlled.'),
              ('RecognitionGate','UNRESOLVED','null'::jsonb,
               COALESCE(b.source_register_snapshot->'RecognitionRule / قاعده شناخت','null'::jsonb),
               'SOURCE_REGISTER','UNRESOLVED',b.registry_source_ref,b.registry_source_version,
               b.registry_source_locator,NULL,NULL,
               'The business recognition narrative is not yet a separately accepted executable RecognitionGate contract.'),
              ('ReconciliationPolicy',
               CASE WHEN b.contract_status IN ('UNRESOLVED','SCOPE_DEFERRED','PROHIBITED','DESIGN_ONLY','DRAFT')
                    THEN 'BLOCKED' ELSE 'VERIFIED' END,
               COALESCE(to_jsonb(b.reconciliation_method::text),'null'::jsonb),
               COALESCE(b.source_register_snapshot->'ReconciliationPolicy','null'::jsonb),
               'SUBLEDGER_CONTRACT','VERIFIED_SOURCE_FACT',
               COALESCE(b.subledger_source_ref,b.registry_source_ref),
               COALESCE(b.subledger_source_version,b.registry_source_version),
               'Migration 0046 immutable subledger contract '||b.account_code||'/v'||COALESCE(b.contract_version,0)::text,
               b.subledger_decision_ref,b.subledger_decision_version,
               CASE WHEN b.contract_status IN ('UNRESOLVED','SCOPE_DEFERRED','PROHIBITED','DESIGN_ONLY','DRAFT')
                    THEN 'The account reconciliation method is still unresolved, deferred or design-only.'
                    ELSE NULL END),
              ('AgingPolicy','UNRESOLVED','null'::jsonb,
               COALESCE(b.source_register_snapshot->'ReconciliationPolicy','null'::jsonb),
               'SOURCE_REGISTER','UNRESOLVED',b.registry_source_ref,b.registry_source_version,
               b.registry_source_locator,NULL,NULL,
               'No independently accepted account-specific aging schedule/policy is stored in the canonical definition or subledger contract.'),
              ('StatementMapping','UNRESOLVED','null'::jsonb,
               COALESCE(b.source_register_snapshot->'ReconciliationPolicy','null'::jsonb),
               'SOURCE_REGISTER','UNRESOLVED',b.registry_source_ref,b.registry_source_version,
               b.registry_source_locator,NULL,NULL,
               'No separate statement-line mapping is established for this account; a reconciliation method is not substituted for statement mapping.'),
              ('SourceReference','VERIFIED',to_jsonb(b.registry_source_ref),NULL::jsonb,
               'REGISTRY','VERIFIED_SOURCE_FACT',b.registry_source_ref,b.registry_source_version,
               b.registry_source_locator,NULL,NULL,NULL),
              ('DecisionReference','UNRESOLVED','null'::jsonb,
               COALESCE(b.source_register_snapshot->'OwnerDecisionRef',to_jsonb(b.title_fa_decision_ref)),
               'SOURCE_REGISTER','UNRESOLVED',b.registry_source_ref,b.registry_source_version,
               b.registry_source_locator,NULL,NULL,
               'A title or subledger decision reference does not by itself constitute one canonical-account decision covering the complete 30-field definition.'),
              ('ChangeRequestReference','UNRESOLVED','null'::jsonb,
               COALESCE(b.source_register_snapshot->'OpenCondition / شرط تکمیل','null'::jsonb),
               'SOURCE_REGISTER','UNRESOLVED',b.registry_source_ref,b.registry_source_version,
               b.registry_source_locator,NULL,NULL,
               'No approved ChangeRequestReference is recorded for the complete canonical account definition.'),
              ('DefinitionVersion','VERIFIED',to_jsonb(b.definition_version::text),NULL::jsonb,
               'CONTROLLED_WORKPAPER','VERIFIED_SOURCE_FACT','COA-DOMAIN-FIELD-EVIDENCE-0060',1,
               'Migration 0060 — exact current AccountDefinition version',NULL,NULL,NULL),
              ('AuditReference','UNRESOLVED','null'::jsonb,
               COALESCE(b.source_register_snapshot->'SourceExcelSHA256','null'::jsonb),
               'SOURCE_REGISTER','UNRESOLVED',b.registry_source_ref,b.registry_source_version,
               b.registry_source_locator,NULL,NULL,
               'The source-file hash is provenance for a source register, not an AuditReference to the complete AccountDefinition change.'),
              ('TaxModeConstraint',
               CASE
                   WHEN b.feature_evidence->'TaxModeConstraint'->>'featureStatus'='VERIFIED'
                    AND b.feature_evidence->'TaxModeConstraint'->>'sourceEvidenceStatus'
                        IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE') THEN 'VERIFIED'
                   WHEN b.feature_evidence->'TaxModeConstraint'->>'featureStatus'='NOT_APPLICABLE'
                        THEN 'NOT_APPLICABLE'
                   WHEN b.feature_evidence->'TaxModeConstraint'->>'featureStatus'='UNRESOLVED'
                     OR b.feature_evidence->'TaxModeConstraint'->>'sourceEvidenceStatus'='UNRESOLVED'
                        THEN 'UNRESOLVED'
                   ELSE 'BLOCKED' END,
               COALESCE(b.feature_evidence->'TaxModeConstraint'->'canonicalValue','null'::jsonb),
               COALESCE(b.feature_evidence->'TaxModeConstraint'->'candidateValue',b.source_register_snapshot->'TaxModeConstraint'),
               COALESCE(b.feature_evidence->'TaxModeConstraint'->>'sourceKind','SOURCE_REGISTER'),
               COALESCE(b.feature_evidence->'TaxModeConstraint'->>'sourceEvidenceStatus','UNRESOLVED'),
               COALESCE(b.feature_evidence->'TaxModeConstraint'->>'sourceRef',b.registry_source_ref),
               COALESCE((b.feature_evidence->'TaxModeConstraint'->>'sourceVersion')::smallint,b.registry_source_version),
               COALESCE(b.feature_evidence->'TaxModeConstraint'->>'sourceLocator',b.registry_source_locator),
               b.feature_evidence->'TaxModeConstraint'->>'decisionRef',
               (b.feature_evidence->'TaxModeConstraint'->>'decisionVersion')::smallint,
               CASE WHEN b.feature_evidence->'TaxModeConstraint'->>'featureStatus'='VERIFIED'
                          AND b.feature_evidence->'TaxModeConstraint'->>'sourceEvidenceStatus'
                              IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE') THEN NULL
                    ELSE 'TaxModeConstraint remains unresolved or blocked where its exact source/definition evidence is not accepted.' END),
              ('RecognitionRule',
               CASE
                   WHEN b.feature_evidence->'RecognitionRule'->>'featureStatus'='VERIFIED'
                    AND b.feature_evidence->'RecognitionRule'->>'sourceEvidenceStatus'
                        IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE') THEN 'VERIFIED'
                   WHEN b.feature_evidence->'RecognitionRule'->>'featureStatus'='NOT_APPLICABLE'
                        THEN 'NOT_APPLICABLE'
                   WHEN b.feature_evidence->'RecognitionRule'->>'featureStatus'='UNRESOLVED'
                     OR b.feature_evidence->'RecognitionRule'->>'sourceEvidenceStatus'='UNRESOLVED'
                        THEN 'UNRESOLVED'
                   ELSE 'BLOCKED' END,
               COALESCE(b.feature_evidence->'RecognitionRule'->'canonicalValue','null'::jsonb),
               COALESCE(b.feature_evidence->'RecognitionRule'->'candidateValue',b.source_register_snapshot->'RecognitionRule / قاعده شناخت'),
               COALESCE(b.feature_evidence->'RecognitionRule'->>'sourceKind','SOURCE_REGISTER'),
               COALESCE(b.feature_evidence->'RecognitionRule'->>'sourceEvidenceStatus','UNRESOLVED'),
               COALESCE(b.feature_evidence->'RecognitionRule'->>'sourceRef',b.registry_source_ref),
               COALESCE((b.feature_evidence->'RecognitionRule'->>'sourceVersion')::smallint,b.registry_source_version),
               COALESCE(b.feature_evidence->'RecognitionRule'->>'sourceLocator',b.registry_source_locator),
               b.feature_evidence->'RecognitionRule'->>'decisionRef',
               (b.feature_evidence->'RecognitionRule'->>'decisionVersion')::smallint,
               CASE WHEN b.feature_evidence->'RecognitionRule'->>'featureStatus'='VERIFIED'
                          AND b.feature_evidence->'RecognitionRule'->>'sourceEvidenceStatus'
                              IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE') THEN NULL
                    ELSE 'RecognitionRule remains unresolved or blocked until its exact source and current definition version are accepted.' END),
              ('Dimensions',
               CASE WHEN cardinality(COALESCE(b.required_dimensions,ARRAY[]::text[]))>0
                          AND b.contract_status NOT IN ('UNRESOLVED','SCOPE_DEFERRED','PROHIBITED','DESIGN_ONLY','DRAFT')
                    THEN 'VERIFIED'
                    WHEN cardinality(COALESCE(b.required_dimensions,ARRAY[]::text[]))=0
                         AND b.contract_status='CONTROL_ONLY'
                    THEN 'NOT_APPLICABLE'
                    ELSE 'BLOCKED' END,
               CASE WHEN cardinality(COALESCE(b.required_dimensions,ARRAY[]::text[]))>0
                    THEN to_jsonb((SELECT string_agg(x.dimension,chr(31) ORDER BY x.dimension)
                                     FROM unnest(b.required_dimensions) x(dimension)))
                    ELSE 'null'::jsonb END,
               CASE WHEN cardinality(COALESCE(b.required_dimensions,ARRAY[]::text[]))=0
                         AND b.contract_status='CONTROL_ONLY' THEN NULL
                    ELSE COALESCE(b.source_register_snapshot->'Subledger & Dimensions','null'::jsonb) END,
               'SUBLEDGER_CONTRACT','VERIFIED_SOURCE_FACT',
               COALESCE(b.subledger_source_ref,b.registry_source_ref),
               COALESCE(b.subledger_source_version,b.registry_source_version),
               'Migration 0046 immutable subledger contract '||b.account_code||'/v'||COALESCE(b.contract_version,0)::text,
               b.subledger_decision_ref,b.subledger_decision_version,
               CASE WHEN cardinality(COALESCE(b.required_dimensions,ARRAY[]::text[]))=0
                          AND b.contract_status='CONTROL_ONLY'
                    THEN 'The account is an aggregate/control node and has no independent subledger dimensions.'
                    WHEN cardinality(COALESCE(b.required_dimensions,ARRAY[]::text[]))>0
                         AND b.contract_status NOT IN ('UNRESOLVED','SCOPE_DEFERRED','PROHIBITED','DESIGN_ONLY','DRAFT')
                    THEN NULL
                    ELSE 'The exact dimension contract is unresolved, deferred, design-only or incomplete.' END)
          ) AS v(field_name,field_status,canonical_value,candidate_value,
                 source_kind,source_evidence_status,source_ref,source_version,source_locator,
                 decision_ref,decision_version,rationale)
      ) field
)
INSERT INTO accounting.coa_account_canonical_field_evidence
    (account_code,definition_version,field_name,field_status,canonical_value,candidate_value,
     source_kind,source_evidence_status,source_ref,source_version,source_locator,
     decision_ref,decision_version,rationale)
SELECT account_code,definition_version,field_name,field_status,canonical_value,candidate_value,
       source_kind,source_evidence_status,source_ref,source_version,source_locator,
       decision_ref,decision_version,rationale
  FROM field_rows
 ORDER BY account_code,field_name;

CREATE VIEW accounting.coa_current_account_canonical_fields
WITH (security_barrier=true)
AS
SELECT d.account_code,r.account_id,d.definition_version,
       e.field_name,e.field_status,e.canonical_value,e.candidate_value,
       e.source_kind,e.source_evidence_status,e.source_ref,e.source_version,
       e.source_locator,e.decision_ref,e.decision_version,e.rationale,e.recorded_at_utc
  FROM accounting.coa_current_account_definitions d
  JOIN accounting.coa_account_registry r
    ON r.account_code=d.account_code AND r.record_kind='ACCOUNT' AND r.account_id IS NOT NULL
  JOIN accounting.coa_account_canonical_field_evidence e
    ON e.account_code=d.account_code AND e.definition_version=d.definition_version
 WHERE d.account_code<>'110809';

-- Replace the 0052 read-only COA view atomically, appending the full 30-field evidence payload.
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

CREATE OR REPLACE VIEW accounting.coa_current_chart_of_accounts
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
),
domain_field_evidence AS (
    SELECT e.account_code,
           jsonb_agg(
               jsonb_build_object(
                   'fieldName',e.field_name,
                   'fieldStatus',e.field_status,
                   'canonicalValue',e.canonical_value,
                   'candidateValue',e.candidate_value,
                   'sourceKind',e.source_kind,
                   'sourceEvidenceStatus',e.source_evidence_status,
                   'sourceRef',e.source_ref,
                   'sourceVersion',e.source_version,
                   'sourceLocator',e.source_locator,
                   'decisionRef',e.decision_ref,
                   'decisionVersion',e.decision_version,
                   'rationale',e.rationale
               ) ORDER BY e.field_name
           ) AS items
      FROM accounting.coa_current_account_canonical_fields e
     GROUP BY e.account_code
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
    s.runtime_reconciliation_enabled,
    COALESCE(dfe.items,'[]'::jsonb) AS canonical_field_evidence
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
LEFT JOIN domain_field_evidence dfe
  ON dfe.account_code=c.account_code
WHERE c.account_code<>'110809';

REVOKE ALL ON TABLE accounting.coa_current_chart_of_accounts FROM PUBLIC;

COMMENT ON VIEW accounting.coa_current_chart_of_accounts IS
    'Read-only projection of the current immutable 81-account COA: approved titles, definition-source and hierarchy provenance, 12 compatibility feature evidence records, full 30-field Domain Canonical evidence and subledger ownership. Runtime reads this view only; no account mutation or Posting authority is granted.';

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


CREATE FUNCTION accounting.manual_journal_assert_domain_canonical_fields(
    p_account_code text,p_definition_version integer
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,accounting,pg_temp
AS $$
DECLARE
    v_current_version integer;
    v_postable boolean;
    v_rows integer;
    v_distinct integer;
BEGIN
    IF p_account_code IS NULL OR btrim(p_account_code)='' OR p_definition_version IS NULL OR p_definition_version<=0 THEN
        RAISE EXCEPTION 'Manual ALLOW requires an exact Domain Canonical AccountCode and DefinitionVersion.'
            USING ERRCODE='22023';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtext(p_account_code),370037);

    SELECT d.definition_version,d.postable
      INTO v_current_version,v_postable
      FROM accounting.coa_account_definitions d
      JOIN accounting.coa_account_registry r
        ON r.account_code=d.account_code AND r.record_kind='ACCOUNT'
     WHERE d.account_code=p_account_code
     ORDER BY d.definition_version DESC
     LIMIT 1;

    IF v_current_version IS DISTINCT FROM p_definition_version THEN
        RAISE EXCEPTION 'Domain Canonical field evidence is not bound to the latest exact AccountDefinition version.'
            USING ERRCODE='23514';
    END IF;

    SELECT count(*)::integer,count(DISTINCT e.field_name)::integer
      INTO v_rows,v_distinct
      FROM accounting.coa_account_canonical_field_evidence e
     WHERE e.account_code=p_account_code AND e.definition_version=p_definition_version;

    IF v_rows<>30 OR v_distinct<>30
       OR EXISTS (
           SELECT 1
             FROM (VALUES
                ('AccountId'),('AccountCode'),('TitleFa'),('TitleEn'),('ParentAccountId'),('Level'),
                ('AccountClass'),('Nature'),('NormalBalance'),('Postable'),('DirectPostingAllowed'),
                ('Status'),('EffectiveFrom'),('EffectiveTo'),('SubledgerType'),('FinancialEventEligibility'),
                ('TaxMode'),('TaxTreatment'),('RecognitionGate'),('ReconciliationPolicy'),('AgingPolicy'),
                ('StatementMapping'),('SourceReference'),('DecisionReference'),('ChangeRequestReference'),
                ('DefinitionVersion'),('AuditReference'),('TaxModeConstraint'),('RecognitionRule'),('Dimensions')
             ) required(field_name)
            WHERE NOT EXISTS (
                SELECT 1 FROM accounting.coa_account_canonical_field_evidence e
                 WHERE e.account_code=p_account_code
                   AND e.definition_version=p_definition_version
                   AND e.field_name=required.field_name
            )
       )
       OR EXISTS (
           SELECT 1 FROM accounting.coa_account_canonical_field_evidence e
            WHERE e.account_code=p_account_code AND e.definition_version=p_definition_version
              AND e.field_status NOT IN ('VERIFIED','NOT_APPLICABLE')
       )
       OR EXISTS (
           SELECT 1
             FROM (VALUES
                ('AccountId'),('AccountCode'),('TitleFa'),('Level'),('AccountClass'),
                ('Postable'),('DirectPostingAllowed'),('Status'),('EffectiveFrom'),
                ('SubledgerType'),('FinancialEventEligibility'),('TaxMode'),('TaxTreatment'),
                ('RecognitionGate'),('ReconciliationPolicy'),('AgingPolicy'),('StatementMapping'),
                ('SourceReference'),('DecisionReference'),('DefinitionVersion'),('AuditReference')
             ) required(field_name)
            WHERE NOT EXISTS (
                SELECT 1 FROM accounting.coa_account_canonical_field_evidence e
                 WHERE e.account_code=p_account_code
                   AND e.definition_version=p_definition_version
                   AND e.field_name=required.field_name
                   AND e.field_status='VERIFIED'
            )
       )
       OR (v_postable IS TRUE AND
           (SELECT count(*)::integer
              FROM accounting.coa_account_canonical_field_evidence e
             WHERE e.account_code=p_account_code
               AND e.definition_version=p_definition_version
               AND e.field_name IN ('Nature','NormalBalance','TaxModeConstraint','RecognitionRule')
               AND e.field_status='VERIFIED')<>4) THEN
        RAISE EXCEPTION 'Manual ALLOW requires complete Domain Canonical evidence: exactly 30 Domain fields, all 21 always-required fields VERIFIED, and all four additional posting fields VERIFIED whenever Postable=true.'
            USING ERRCODE='23514';
    END IF;
END;
$$;

CREATE FUNCTION accounting.manual_journal_guard_domain_authorization_insert()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,accounting,pg_temp
AS $$
BEGIN
    IF NEW.disposition='ALLOW' THEN
        PERFORM accounting.manual_journal_assert_domain_canonical_fields(
            NEW.account_code::text,NEW.account_definition_version
        );
    END IF;
    RETURN NEW;
END;
$$;

ALTER FUNCTION accounting.coa_domain_field_guard_insert() OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.coa_domain_field_require_complete_definition() OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.manual_journal_assert_domain_canonical_fields(text,integer)
    OWNER TO mdgsm_schema_owner;
ALTER FUNCTION accounting.manual_journal_guard_domain_authorization_insert()
    OWNER TO mdgsm_schema_owner;

REVOKE ALL ON TABLE accounting.coa_account_canonical_field_evidence FROM PUBLIC;
REVOKE ALL ON TABLE accounting.coa_current_account_canonical_fields FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_domain_field_reject_mutation() FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_domain_field_guard_insert() FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_domain_field_require_complete_definition() FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.manual_journal_assert_domain_canonical_fields(text,integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.manual_journal_guard_domain_authorization_insert() FROM PUBLIC;

GRANT USAGE ON SCHEMA accounting TO mdgsm_schema_owner;
GRANT SELECT ON TABLE
    accounting.coa_account_canonical_field_evidence,
    accounting.coa_current_account_canonical_fields,
    accounting.coa_current_account_definitions,
    accounting.coa_current_account_titles,
    accounting.coa_account_title_sources,
    accounting.coa_current_account_hierarchy_nodes,
    accounting.coa_account_hierarchy_versions,
    accounting.coa_account_hierarchy_sources,
    accounting.coa_current_subledger_contracts,
    accounting.coa_event_account_dispositions,
    accounting.coa_stage1_account_audit
TO mdgsm_schema_owner;

DO $owner_acl$
BEGIN
    IF NOT has_schema_privilege('mdgsm_schema_owner','accounting','USAGE')
       OR NOT has_table_privilege('mdgsm_schema_owner','accounting.coa_account_canonical_field_evidence','SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner','accounting.coa_current_account_canonical_fields','SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner','accounting.coa_current_account_definitions','SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner','accounting.coa_current_account_titles','SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner','accounting.coa_account_title_sources','SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner','accounting.coa_current_account_hierarchy_nodes','SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner','accounting.coa_account_hierarchy_versions','SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner','accounting.coa_account_hierarchy_sources','SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner','accounting.coa_current_subledger_contracts','SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner','accounting.coa_event_account_dispositions','SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner','accounting.coa_stage1_account_audit','SELECT')
 THEN
        RAISE EXCEPTION 'Migration 0060 Canonical evidence Runtime/owner ACL boundary failed.'
            USING ERRCODE='42501';
    END IF;

    -- Runtime may be provisioned after the application-owned migration chain.
    -- Do not make schema migration depend on a deployment principal's existence.
    -- When present, it must never read raw evidence nor call the Manual gate helper.
    IF to_regrole('mdgsm_runtime') IS NOT NULL THEN
        IF has_table_privilege('mdgsm_runtime','accounting.coa_account_canonical_field_evidence','SELECT')
           OR has_table_privilege('mdgsm_runtime','accounting.coa_current_account_canonical_fields','SELECT')
           OR has_function_privilege('mdgsm_runtime','accounting.manual_journal_assert_domain_canonical_fields(text,integer)','EXECUTE') THEN
            RAISE EXCEPTION 'Migration 0060 Runtime ACL must not expose Canonical evidence sources or Manual assertion helpers.'
                USING ERRCODE='42501';
        END IF;
    END IF;
END;
$owner_acl$;

CREATE TRIGGER tr_a_manual_account_authorization_domain_canonical_guard
BEFORE INSERT ON accounting.manual_account_authorizations
FOR EACH ROW EXECUTE FUNCTION accounting.manual_journal_guard_domain_authorization_insert();

DO $verification$
DECLARE
    v_accounts integer;
    v_rows integer;
    v_complete_accounts integer;
    v_manual_blocked integer;
BEGIN
    SELECT count(*)::integer INTO v_accounts
      FROM accounting.coa_current_account_definitions d
      JOIN accounting.coa_account_registry r
        ON r.account_code=d.account_code AND r.record_kind='ACCOUNT' AND r.account_id IS NOT NULL;
    SELECT count(*)::integer INTO v_rows
      FROM accounting.coa_current_account_canonical_fields;

    SELECT count(*)::integer INTO v_complete_accounts
      FROM (
          SELECT account_code,definition_version
            FROM accounting.coa_current_account_canonical_fields
           GROUP BY account_code,definition_version
          HAVING count(*)=30 AND count(DISTINCT field_name)=30
             AND count(*) FILTER (WHERE field_status IN ('UNRESOLVED','BLOCKED'))=0
             AND count(*) FILTER (WHERE field_name IN (
                 'AccountId','AccountCode','TitleFa','Level','AccountClass','Postable',
                 'DirectPostingAllowed','Status','EffectiveFrom','SubledgerType',
                 'FinancialEventEligibility','TaxMode','TaxTreatment','RecognitionGate',
                 'ReconciliationPolicy','AgingPolicy','StatementMapping','SourceReference',
                 'DecisionReference','DefinitionVersion','AuditReference'
             ) AND field_status='VERIFIED')=21
      ) complete;

    SELECT count(*)::integer INTO v_manual_blocked
      FROM accounting.read_effective_coa_account_access(current_date)
     WHERE manual_status='BLOCKED';

    IF v_accounts<>81 OR v_rows<>2430
       OR (SELECT count(*) FROM accounting.coa_account_canonical_field_evidence)<>2430
       OR (SELECT count(*) FROM accounting.coa_account_canonical_field_evidence
            WHERE field_name='FinancialEventEligibility' AND field_status='VERIFIED')<>81
       OR v_complete_accounts<>0
       OR v_manual_blocked<>81
       OR EXISTS (SELECT 1 FROM accounting.coa_account_canonical_field_evidence WHERE account_code='110809')
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_canonical_fields
            GROUP BY account_code,definition_version
           HAVING count(*)<>30 OR count(DISTINCT field_name)<>30
       )
       OR EXISTS (SELECT 1 FROM accounting.coa_account_canonical_field_evidence
                   WHERE field_status IN ('UNRESOLVED','BLOCKED') AND (rationale IS NULL OR btrim(rationale)=''))
       OR EXISTS (SELECT 1 FROM accounting.coa_account_canonical_field_evidence
                   WHERE field_status='VERIFIED'
                     AND (canonical_value='null'::jsonb
                          OR source_evidence_status NOT IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE')))
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_canonical_fields
            WHERE field_name IN ('TaxMode','TaxTreatment','RecognitionGate','AgingPolicy',
                                 'StatementMapping','DecisionReference','ChangeRequestReference','AuditReference')
              AND field_status='VERIFIED'
       ) THEN
        RAISE EXCEPTION 'Migration 0060 failed exact 81x30 Domain evidence, blocker, Manual fail-closed or prohibited-code verification: accounts %, field rows %, complete %, manual blocked %.',
            v_accounts,v_rows,v_complete_accounts,v_manual_blocked
            USING ERRCODE='55000';
    END IF;
END;
$verification$;

COMMENT ON TABLE accounting.coa_account_canonical_field_evidence IS
    'Complete 30-field Domain CanonicalAccountAttributes evidence per immutable AccountDefinition version. Exact source lineage; Unresolved/Blocked values never satisfy Canonical completeness.';
COMMENT ON VIEW accounting.coa_current_account_canonical_fields IS
    'Read-only latest 30-field Domain Canonical evidence, bound to AccountCode + AccountId + exact DefinitionVersion.';
COMMENT ON FUNCTION accounting.manual_journal_assert_domain_canonical_fields(text,integer) IS
    'Manual ALLOW gate: exactly 30 current Domain fields, no unresolved/blocked fields, all 21 always-required fields VERIFIED and, when Postable=true, Nature, NormalBalance, TaxModeConstraint and RecognitionRule VERIFIED. Runs under the Migration 0037 COA append advisory lock.';
