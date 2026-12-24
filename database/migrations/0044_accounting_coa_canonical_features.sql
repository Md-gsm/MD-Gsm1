-- Migration 0044: Stage 3 versioned canonical account features and evidence.
-- One immutable Stage 3 definition per usable account. Unapproved source snapshots remain candidates;
-- missing or unsupported values are explicitly UNRESOLVED/BLOCKED. Posting remains blocked.

DO $preflight$
BEGIN
    IF to_regclass('accounting.coa_account_registry') IS NULL
       OR to_regclass('accounting.coa_account_definitions') IS NULL
       OR to_regclass('accounting.coa_account_definition_sources') IS NULL
       OR to_regclass('accounting.coa_account_definition_history') IS NULL
       OR to_regclass('accounting.coa_stage1_account_audit') IS NULL
       OR to_regclass('accounting.coa_account_hierarchy_nodes') IS NULL
       OR to_regclass('accounting.coa_decision_evidence') IS NULL
       OR to_regclass('accounting.coa_current_account_definitions') IS NULL THEN
        RAISE EXCEPTION 'Migration 0044 requires the complete COA 0037-0043 source, version and hierarchy schema.'
            USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema='accounting' AND table_name='coa_account_definitions'
           AND column_name IN ('dimensions','recognition_rule')
    ) OR to_regclass('accounting.coa_account_canonical_feature_evidence') IS NOT NULL
       OR to_regclass('accounting.coa_current_account_canonical_features') IS NOT NULL THEN
        RAISE EXCEPTION 'Migration 0044 feature columns or evidence objects already exist; refusing ambiguous partial apply.'
            USING ERRCODE='23505';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_account_registry
         WHERE record_kind='ACCOUNT' AND account_id IS NOT NULL)<>81
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions)<>81
       OR (SELECT count(*) FROM accounting.coa_account_definition_history)<>163
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions
            WHERE definition_version=2 AND account_code<>'5106')<>80
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions
            WHERE account_code='5106' AND definition_version=3
              AND nature='Expense' AND normal_balance='DEBIT'
              AND account_status='UNRESOLVED' AND canonical_status='DESIGN_ONLY'
              AND release_scope='UNASSIGNED' AND posting_eligibility='BLOCKED'
              AND postable IS FALSE AND direct_posting_allowed IS FALSE
              AND effective_from IS NULL AND effective_to IS NULL)<>1
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions WHERE account_status='INACTIVE')<>7
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions WHERE account_status='DRAFT')<>3
       OR (SELECT count(*) FROM accounting.coa_current_account_definitions WHERE account_status='UNRESOLVED')<>71
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_definitions
            WHERE posting_eligibility<>'BLOCKED' OR postable IS TRUE OR direct_posting_allowed IS TRUE
       )
       OR (SELECT count(*) FROM accounting.coa_account_hierarchy_nodes
            WHERE hierarchy_version=1)<>81
       OR (SELECT count(*) FROM accounting.coa_decision_evidence
            WHERE (decision_ref,decision_version) IN (
                ('COA-76-SOURCE-REGISTER',1),
                ('WP06-7C-v0.4',1),
                ('COA-HEADERS-OWNER-DECISION-002',1),
                ('COA-STATUS-0039-RESERVATION',1),
                ('COA-5106-NATURE-OWNER-DECISION-002',1)
            ))<>5
       OR EXISTS (SELECT 1 FROM accounting.coa_account_registry
                   WHERE account_code='110809' AND record_kind<>'PROHIBITED_IDENTIFIER')
       OR EXISTS (SELECT 1 FROM accounting.coa_account_definitions WHERE account_code='110809') THEN
        RAISE EXCEPTION 'Migration 0044 requires the exact 81-account Stage 2 baseline, verified 5106 owner decision, preserved lifecycle and globally blocked Posting.'
            USING ERRCODE='55000';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_stage1_account_audit
         WHERE batch_id='COA-STAGE1-AUDIT-0042')<>81 THEN
        RAISE EXCEPTION 'Migration 0044 requires the exact 81-account Stage 1 source-audit snapshot.'
            USING ERRCODE='55000';
    END IF;
END;
$preflight$;

-- Flush deferred checks from migrations 0037-0043 before DDL. Keep subsequent
-- Stage 3 row-level checks deferred until the full v4 evidence set is written.
SET CONSTRAINTS ALL IMMEDIATE;
SET CONSTRAINTS ALL DEFERRED;

ALTER TABLE accounting.coa_account_definitions
    ADD COLUMN dimensions jsonb,
    ADD COLUMN recognition_rule text,
    ADD CONSTRAINT ck_coa_dimensions_array
        CHECK (dimensions IS NULL OR jsonb_typeof(dimensions)='array'),
    ADD CONSTRAINT ck_coa_recognition_rule_nonblank
        CHECK (recognition_rule IS NULL OR btrim(recognition_rule)<>'');

-- Expand the existing SELECT * view after adding the two canonical columns.
CREATE OR REPLACE VIEW accounting.coa_current_account_definitions AS
SELECT DISTINCT ON (account_code) *
  FROM accounting.coa_account_definitions
 ORDER BY account_code,definition_version DESC;

COMMENT ON COLUMN accounting.coa_account_definitions.dimensions IS
    'Canonical named dimensions as a JSON string array. NULL means unresolved; source-register prose is retained only as candidate evidence.';
COMMENT ON COLUMN accounting.coa_account_definitions.recognition_rule IS
    'Canonical recognition rule. NULL means unresolved; narrative source snapshots are not promoted without accepted evidence.';

CREATE TABLE accounting.coa_account_canonical_feature_evidence (
    account_code varchar(6) NOT NULL,
    definition_version integer NOT NULL CHECK (definition_version>=3),
    feature_name text NOT NULL CHECK (feature_name IN (
        'AccountClass','Nature','NormalBalance','EffectiveFrom','EffectiveTo',
        'LifecycleStatus','Postable','DirectPostingAllowed','SubledgerContract',
        'Dimensions','TaxModeConstraint','RecognitionRule'
    )),
    feature_status text NOT NULL CHECK (feature_status IN ('VERIFIED','NOT_APPLICABLE','UNRESOLVED','BLOCKED')),
    canonical_value jsonb NOT NULL,
    candidate_value jsonb,
    source_kind text NOT NULL CHECK (source_kind IN ('SOURCE_REGISTER','OWNER_DECISION','CONTROLLED_WORKPAPER','PROPOSAL')),
    source_evidence_status text NOT NULL CHECK (source_evidence_status IN (
        'SOURCE_SNAPSHOT','VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE','UNRESOLVED','PROPOSAL_ONLY'
    )),
    source_ref text NOT NULL,
    source_version smallint NOT NULL,
    source_locator text NOT NULL CHECK (btrim(source_locator)<>''),
    decision_ref text,
    decision_version smallint,
    rationale text,
    recorded_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (account_code,definition_version,feature_name),
    FOREIGN KEY (account_code,definition_version)
        REFERENCES accounting.coa_account_definitions(account_code,definition_version) ON DELETE RESTRICT,
    FOREIGN KEY (source_ref,source_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version) ON DELETE RESTRICT,
    FOREIGN KEY (decision_ref,decision_version)
        REFERENCES accounting.coa_decision_evidence(decision_ref,decision_version) ON DELETE RESTRICT,
    CHECK ((decision_ref IS NULL)=(decision_version IS NULL)),
    CHECK (
        (feature_status='VERIFIED' AND canonical_value<>'null'::jsonb AND rationale IS NULL)
        OR (feature_status='NOT_APPLICABLE' AND canonical_value='null'::jsonb
            AND candidate_value IS NULL AND rationale IS NOT NULL AND btrim(rationale)<>'')
        OR (feature_status='UNRESOLVED' AND canonical_value='null'::jsonb
            AND rationale IS NOT NULL AND btrim(rationale)<>'')
        OR (feature_status='BLOCKED' AND rationale IS NOT NULL AND btrim(rationale)<>'')
    ),
    CHECK (isfinite(recorded_at_utc))
);

CREATE FUNCTION accounting.coa_reject_canonical_feature_mutation()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
    RAISE EXCEPTION 'Canonical COA feature evidence is append-only; corrections require a new account definition version.'
        USING ERRCODE='55000';
END;
$$;

CREATE FUNCTION accounting.coa_guard_canonical_feature_evidence_insert()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE
    v_expected jsonb;
BEGIN
    SELECT f.canonical_value
      INTO v_expected
      FROM accounting.coa_account_definitions d
      CROSS JOIN LATERAL (
          VALUES
            ('AccountClass',COALESCE(to_jsonb(d.account_class),'null'::jsonb)),
            ('Nature',COALESCE(to_jsonb(d.nature),'null'::jsonb)),
            ('NormalBalance',COALESCE(to_jsonb(d.normal_balance),'null'::jsonb)),
            ('EffectiveFrom',COALESCE(to_jsonb(d.effective_from),'null'::jsonb)),
            ('EffectiveTo',COALESCE(to_jsonb(d.effective_to),'null'::jsonb)),
            ('LifecycleStatus',COALESCE(to_jsonb(d.account_status),'null'::jsonb)),
            ('Postable',COALESCE(to_jsonb(d.postable),'null'::jsonb)),
            ('DirectPostingAllowed',COALESCE(to_jsonb(d.direct_posting_allowed),'null'::jsonb)),
            ('SubledgerContract',COALESCE(to_jsonb(d.subledger_contract),'null'::jsonb)),
            ('Dimensions',COALESCE(d.dimensions,'null'::jsonb)),
            ('TaxModeConstraint',COALESCE(to_jsonb(d.tax_mode_constraint),'null'::jsonb)),
            ('RecognitionRule',COALESCE(to_jsonb(d.recognition_rule),'null'::jsonb))
      ) f(feature_name,canonical_value)
     WHERE d.account_code=NEW.account_code
       AND d.definition_version=NEW.definition_version
       AND f.feature_name=NEW.feature_name;

    IF NOT FOUND OR v_expected IS DISTINCT FROM NEW.canonical_value THEN
        RAISE EXCEPTION 'COA canonical feature evidence must exactly match its immutable definition snapshot (% / % / %).',
            NEW.account_code,NEW.definition_version,NEW.feature_name
            USING ERRCODE='23514';
    END IF;

    IF NEW.feature_status='VERIFIED' AND NOT EXISTS (
        SELECT 1
          FROM accounting.coa_account_definition_sources s
         WHERE s.account_code=NEW.account_code
           AND s.definition_version=NEW.definition_version
           AND s.attribute_name=CASE NEW.feature_name
                WHEN 'AccountClass' THEN 'account_class'
                WHEN 'Nature' THEN 'nature'
                WHEN 'NormalBalance' THEN 'normal_balance'
                WHEN 'EffectiveFrom' THEN 'effective_from'
                WHEN 'EffectiveTo' THEN 'effective_to'
                WHEN 'LifecycleStatus' THEN 'account_status'
                WHEN 'Postable' THEN 'postable'
                WHEN 'DirectPostingAllowed' THEN 'direct_posting_allowed'
                WHEN 'SubledgerContract' THEN 'subledger_contract'
                WHEN 'Dimensions' THEN 'dimensions'
                WHEN 'TaxModeConstraint' THEN 'tax_mode_constraint'
                WHEN 'RecognitionRule' THEN 'recognition_rule'
           END
           AND s.source_ref=NEW.source_ref
           AND s.source_version=NEW.source_version
           AND s.source_value=NEW.canonical_value
           AND s.source_kind=NEW.source_kind
           AND s.evidence_status=NEW.source_evidence_status
           AND s.evidence_status IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE')
    ) THEN
        RAISE EXCEPTION 'VERIFIED canonical feature requires an exact accepted source/evidence row (% / % / %).',
            NEW.account_code,NEW.definition_version,NEW.feature_name
            USING ERRCODE='23514';
    END IF;

    IF NEW.feature_status='NOT_APPLICABLE' AND NEW.candidate_value IS NOT NULL THEN
        RAISE EXCEPTION 'NOT_APPLICABLE canonical feature cannot retain an unreviewed candidate value.'
            USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION accounting.coa_require_canonical_feature_evidence()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE
    v_count integer;
    v_distinct integer;
BEGIN
    IF NEW.definition_version>=3 THEN
        SELECT count(*),count(DISTINCT feature_name)
          INTO v_count,v_distinct
          FROM accounting.coa_account_canonical_feature_evidence
         WHERE account_code=NEW.account_code
           AND definition_version=NEW.definition_version;
        IF v_count<>12 OR v_distinct<>12 THEN
            RAISE EXCEPTION 'COA definition version % for % requires exactly 12 canonical feature evidence rows; found % rows and % features.',
                NEW.definition_version,NEW.account_code,v_count,v_distinct
                USING ERRCODE='23514';
        END IF;
        IF NEW.posting_eligibility<>'BLOCKED' OR NEW.postable IS TRUE OR NEW.direct_posting_allowed IS TRUE THEN
            RAISE EXCEPTION 'COA Stage 3 cannot release Posting or enable direct posting.'
                USING ERRCODE='23514';
        END IF;
    END IF;
    RETURN NULL;
END;
$$;

CREATE TRIGGER tr_coa_canonical_feature_evidence_insert_guard
BEFORE INSERT ON accounting.coa_account_canonical_feature_evidence
FOR EACH ROW EXECUTE FUNCTION accounting.coa_guard_canonical_feature_evidence_insert();
CREATE TRIGGER tr_coa_canonical_feature_evidence_immutable
BEFORE UPDATE OR DELETE ON accounting.coa_account_canonical_feature_evidence
FOR EACH ROW EXECUTE FUNCTION accounting.coa_reject_canonical_feature_mutation();
CREATE TRIGGER tr_coa_canonical_feature_evidence_no_truncate
BEFORE TRUNCATE ON accounting.coa_account_canonical_feature_evidence
FOR EACH STATEMENT EXECUTE FUNCTION accounting.coa_reject_canonical_feature_mutation();
CREATE CONSTRAINT TRIGGER tr_coa_definition_canonical_features_required
AFTER INSERT ON accounting.coa_account_definitions
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION accounting.coa_require_canonical_feature_evidence();

-- Version the full 81-account definition without changing titles, AccountIds,
-- lifecycle, source-backed values or the Stage 2 hierarchy. Parents remain non-postable.
INSERT INTO accounting.coa_account_definitions (
    account_code,definition_version,canonical_title_fa,canonical_title_en,parent_account_code,
    canonical_level,account_class,nature,normal_balance,postable,direct_posting_allowed,
    subledger_contract,tax_mode_constraint,effective_from,effective_to,
    canonical_status,release_scope,posting_eligibility,definition_reason,account_status,
    dimensions,recognition_rule
)
SELECT d.account_code,d.definition_version+1,d.canonical_title_fa,d.canonical_title_en,d.parent_account_code,
       d.canonical_level,d.account_class,d.nature,d.normal_balance,
       CASE WHEN EXISTS (
           SELECT 1 FROM accounting.coa_account_hierarchy_nodes child
            WHERE child.hierarchy_version=1 AND child.parent_account_code=d.account_code
       ) THEN FALSE ELSE d.postable END,
       CASE WHEN EXISTS (
           SELECT 1 FROM accounting.coa_account_hierarchy_nodes child
            WHERE child.hierarchy_version=1 AND child.parent_account_code=d.account_code
       ) THEN FALSE ELSE d.direct_posting_allowed END,
       d.subledger_contract,d.tax_mode_constraint,d.effective_from,d.effective_to,
       d.canonical_status,d.release_scope,'BLOCKED',
       'Migration 0044 Stage 3: immutable versioned canonical features; unsupported values remain unresolved and Posting stays blocked.',
       d.account_status,NULL,NULL
  FROM accounting.coa_current_account_definitions d
 ORDER BY d.account_code;

-- Carry forward all existing attribute lineage into the new immutable definition version.
INSERT INTO accounting.coa_account_definition_sources (
    account_code,definition_version,attribute_name,source_kind,evidence_status,
    source_ref,source_version,source_locator,source_value,decision_ref,decision_version
)
SELECT s.account_code,s.definition_version+1,s.attribute_name,s.source_kind,s.evidence_status,
       s.source_ref,s.source_version,s.source_locator,s.source_value,s.decision_ref,s.decision_version
  FROM accounting.coa_account_definition_sources s
  JOIN accounting.coa_current_account_definitions d
    ON d.account_code=s.account_code AND d.definition_version=s.definition_version+1;

-- For the three controlled-workpaper parent accounts, explicitly persist the Stage 2
-- non-postable/non-direct-postable guard in the versioned account definition.
INSERT INTO accounting.coa_account_definition_sources (
    account_code,definition_version,attribute_name,source_kind,evidence_status,
    source_ref,source_version,source_locator,source_value
)
SELECT p.account_code,d.definition_version,a.attribute_name,'CONTROLLED_WORKPAPER','UNRESOLVED',
       'WP06-7C-v0.4',1,
       '§4 source-backed parent relationship; Stage 2 hierarchy guard requires non-postable parent; retained as blocked structural restriction.',
       'false'::jsonb
  FROM (VALUES ('1103'::varchar),('6108'::varchar),('6202'::varchar)) p(account_code)
  JOIN accounting.coa_current_account_definitions d USING (account_code)
 CROSS JOIN (VALUES ('postable'::text),('direct_posting_allowed'::text)) a(attribute_name)
ON CONFLICT (account_code,definition_version,attribute_name,source_ref) DO NOTHING;

-- Persist the Stage 2 structural no-direct-posting rule in the same Stage 3 definition.
-- Four header guards have exact owner approval; the three historical parents remain
-- BLOCKED because the workpaper proves parentage, not a separate Nature/Posting policy.
INSERT INTO accounting.coa_account_definition_sources (
    account_code,definition_version,attribute_name,source_kind,evidence_status,
    source_ref,source_version,source_locator,source_value,decision_ref,decision_version
)
SELECT p.account_code,d.definition_version,a.attribute_name,p.source_kind,p.evidence_status,
       p.source_ref,1,p.source_locator,'false'::jsonb,
       p.decision_ref,CASE WHEN p.decision_ref IS NOT NULL THEN 1 ELSE NULL END
  FROM (VALUES
        ('1104'::varchar,'OWNER_DECISION'::text,'OWNER_DECISION_REFERENCE'::text,
         'COA-HEADERS-OWNER-DECISION-002'::text,'§2-§3 — owner-approved non-postable header'::text,
         'COA-HEADERS-OWNER-DECISION-002'::text),
        ('1106','OWNER_DECISION','OWNER_DECISION_REFERENCE','COA-HEADERS-OWNER-DECISION-002','§2-§3 — owner-approved non-postable header','COA-HEADERS-OWNER-DECISION-002'),
        ('1107','OWNER_DECISION','OWNER_DECISION_REFERENCE','COA-HEADERS-OWNER-DECISION-002','§2-§3 — owner-approved non-postable header','COA-HEADERS-OWNER-DECISION-002'),
        ('1108','OWNER_DECISION','OWNER_DECISION_REFERENCE','COA-HEADERS-OWNER-DECISION-002','§2-§3 — owner-approved non-postable header','COA-HEADERS-OWNER-DECISION-002'),
        ('1103','CONTROLLED_WORKPAPER','UNRESOLVED','WP06-7C-v0.4','§4 parent fact; Stage 2 structural no-postable guard; canonical approval unresolved',NULL),
        ('6108','CONTROLLED_WORKPAPER','UNRESOLVED','WP06-7C-v0.4','§4 parent fact; Stage 2 structural no-postable guard; canonical approval unresolved',NULL),
        ('6202','CONTROLLED_WORKPAPER','UNRESOLVED','WP06-7C-v0.4','§4 parent fact; Stage 2 structural no-postable guard; canonical approval unresolved',NULL)
       ) p(account_code,source_kind,evidence_status,source_ref,source_locator,decision_ref)
  JOIN accounting.coa_current_account_definitions d USING (account_code)
 CROSS JOIN (VALUES ('postable'::text),('direct_posting_allowed'::text)) a(attribute_name)
ON CONFLICT (account_code,definition_version,attribute_name,source_ref) DO NOTHING;

-- Migration 0039 requires every appended account definition version to carry
-- exact lifecycle-status evidence. Rebind the already owner-approved status decision
-- to the new sequential version rather than treating lifecycle as a fresh inference.
INSERT INTO accounting.coa_account_definition_sources (
    account_code,definition_version,attribute_name,source_kind,evidence_status,
    source_ref,source_version,source_locator,source_value,decision_ref,decision_version
)
SELECT d.account_code,d.definition_version,'account_status',
       'OWNER_DECISION','OWNER_DECISION_REFERENCE',
       'COA-STATUS-0039-RESERVATION',1,
       'Migration 0039 accepted lifecycle owner decision; immutable status carried forward unchanged into Stage 3 definition.',
       to_jsonb(d.account_status),
       'COA-STATUS-0039-RESERVATION',1
  FROM accounting.coa_current_account_definitions d
ON CONFLICT (account_code,definition_version,attribute_name,source_ref) DO NOTHING;

-- Add one source row for every Stage 3 feature not already represented in v4.
-- Raw v1.2/v1.5/source-register values are snapshots only and never auto-promoted.
WITH current_stage3 AS (
    SELECT * FROM accounting.coa_current_account_definitions WHERE definition_version>=3
),
feature_values AS (
    SELECT d.account_code,d.definition_version,d.account_status,
           f.attribute_name,f.canonical_value,f.candidate_value,
           r.source_ref,r.source_version,r.source_locator
      FROM current_stage3 d
      JOIN accounting.coa_account_registry r USING (account_code)
      JOIN accounting.coa_stage1_account_audit a
        ON a.batch_id='COA-STAGE1-AUDIT-0042' AND a.account_code=d.account_code
      CROSS JOIN LATERAL (
          VALUES
            ('account_class',COALESCE(to_jsonb(d.account_class),'null'::jsonb),
                COALESCE(NULLIF(a.source_register_snapshot->'AccountClass','null'::jsonb),NULLIF(a.source_v1_2_snapshot->'AccountClass','null'::jsonb),NULLIF(a.source_v1_5_snapshot->'AccountClass','null'::jsonb))),
            ('nature',COALESCE(to_jsonb(d.nature),'null'::jsonb),
                COALESCE(NULLIF(a.source_register_snapshot->'Nature / ماهیت','null'::jsonb),NULLIF(a.source_v1_2_snapshot->'Nature / ماهیت','null'::jsonb),NULLIF(a.source_v1_5_snapshot->'Nature / ماهیت','null'::jsonb))),
            ('normal_balance',COALESCE(to_jsonb(d.normal_balance),'null'::jsonb),
                COALESCE(NULLIF(a.source_register_snapshot->'NormalBalance','null'::jsonb),NULLIF(a.source_v1_2_snapshot->'NormalBalance','null'::jsonb),NULLIF(a.source_v1_5_snapshot->'NormalBalance','null'::jsonb))),
            ('effective_from',COALESCE(to_jsonb(d.effective_from),'null'::jsonb),
                COALESCE(NULLIF(a.source_register_snapshot->'EffectiveFrom','null'::jsonb),NULLIF(a.source_v1_2_snapshot->'EffectiveFrom','null'::jsonb),NULLIF(a.source_v1_5_snapshot->'EffectiveFrom','null'::jsonb))),
            ('effective_to',COALESCE(to_jsonb(d.effective_to),'null'::jsonb),
                COALESCE(NULLIF(a.source_register_snapshot->'EffectiveTo','null'::jsonb),NULLIF(a.source_v1_2_snapshot->'EffectiveTo','null'::jsonb),NULLIF(a.source_v1_5_snapshot->'EffectiveTo','null'::jsonb))),
            ('account_status',to_jsonb(d.account_status),NULL::jsonb),
            ('postable',COALESCE(to_jsonb(d.postable),'null'::jsonb),
                COALESCE(NULLIF(a.source_register_snapshot->'Postable','null'::jsonb),NULLIF(a.source_v1_2_snapshot->'Postable','null'::jsonb),NULLIF(a.source_v1_5_snapshot->'Postable','null'::jsonb))),
            ('direct_posting_allowed',COALESCE(to_jsonb(d.direct_posting_allowed),'null'::jsonb),
                COALESCE(NULLIF(a.source_register_snapshot->'DirectPostingAllowed','null'::jsonb),NULLIF(a.source_v1_2_snapshot->'DirectPostingAllowed','null'::jsonb),NULLIF(a.source_v1_5_snapshot->'DirectPostingAllowed','null'::jsonb))),
            ('subledger_contract',COALESCE(to_jsonb(d.subledger_contract),'null'::jsonb),
                COALESCE(NULLIF(a.source_register_snapshot->'SubledgerRequired','null'::jsonb),NULLIF(a.source_v1_2_snapshot->'SubledgerRequired','null'::jsonb),NULLIF(a.source_v1_5_snapshot->'SubledgerRequired','null'::jsonb))),
            ('dimensions',COALESCE(d.dimensions,'null'::jsonb),
                COALESCE(NULLIF(a.source_register_snapshot->'Subledger & Dimensions','null'::jsonb),NULLIF(a.source_v1_2_snapshot->'Subledger & Dimensions','null'::jsonb),NULLIF(a.source_v1_5_snapshot->'Subledger & Dimensions','null'::jsonb))),
            ('tax_mode_constraint',COALESCE(to_jsonb(d.tax_mode_constraint),'null'::jsonb),
                COALESCE(NULLIF(a.source_register_snapshot->'TaxModeConstraint','null'::jsonb),NULLIF(a.source_v1_2_snapshot->'TaxModeConstraint','null'::jsonb),NULLIF(a.source_v1_5_snapshot->'TaxModeConstraint','null'::jsonb))),
            ('recognition_rule',COALESCE(to_jsonb(d.recognition_rule),'null'::jsonb),
                COALESCE(NULLIF(a.source_register_snapshot->'RecognitionRule / قاعده شناخت','null'::jsonb),NULLIF(a.source_v1_2_snapshot->'RecognitionRule / قاعده شناخت','null'::jsonb),NULLIF(a.source_v1_5_snapshot->'RecognitionRule / قاعده شناخت','null'::jsonb)))
      ) f(attribute_name,canonical_value,candidate_value)
)
INSERT INTO accounting.coa_account_definition_sources (
    account_code,definition_version,attribute_name,source_kind,evidence_status,
    source_ref,source_version,source_locator,source_value
)
SELECT f.account_code,f.definition_version,f.attribute_name,
       CASE WHEN f.attribute_name IN ('postable','direct_posting_allowed')
                  AND f.account_code IN ('1103','6108','6202')
            THEN 'CONTROLLED_WORKPAPER'
            WHEN f.source_ref='COA-76-SOURCE-REGISTER' THEN 'SOURCE_REGISTER'
            ELSE 'CONTROLLED_WORKPAPER' END,
       CASE WHEN f.canonical_value='null'::jsonb THEN 'UNRESOLVED'
            ELSE 'SOURCE_SNAPSHOT' END,
       f.source_ref,f.source_version,
       CASE WHEN f.candidate_value IS NOT NULL
            THEN f.source_locator || ' — raw feature snapshot; not accepted as canonical'
            ELSE f.source_locator || ' — no accepted feature value in the captured source' END,
       COALESCE(f.candidate_value,'null'::jsonb)
  FROM feature_values f
 WHERE NOT EXISTS (
       SELECT 1 FROM accounting.coa_account_definition_sources s
        WHERE s.account_code=f.account_code
          AND s.definition_version=f.definition_version
          AND s.attribute_name=f.attribute_name
          AND s.source_ref=f.source_ref
 );

CREATE VIEW accounting.coa_current_account_canonical_features AS
SELECT d.account_code,r.account_id,d.definition_version,d.canonical_status,d.release_scope,
       d.account_status,d.posting_eligibility,e.feature_name,e.feature_status,
       e.canonical_value,e.candidate_value,e.source_kind,e.source_evidence_status,
       e.source_ref,e.source_version,e.source_locator,e.decision_ref,e.decision_version,e.rationale
  FROM accounting.coa_current_account_definitions d
  JOIN accounting.coa_account_registry r USING (account_code)
  JOIN accounting.coa_account_canonical_feature_evidence e
    ON e.account_code=d.account_code AND e.definition_version=d.definition_version;

-- One immutable, source-bound evidence row for each of the twelve Stage 3 features.
WITH feature_values AS (
    SELECT d.account_code,d.definition_version,
           f.feature_name,f.attribute_name,f.canonical_value,f.candidate_value
      FROM accounting.coa_current_account_definitions d
      JOIN accounting.coa_stage1_account_audit a
        ON a.batch_id='COA-STAGE1-AUDIT-0042' AND a.account_code=d.account_code
      CROSS JOIN LATERAL (
          VALUES
            ('AccountClass','account_class',COALESCE(to_jsonb(d.account_class),'null'::jsonb),
                COALESCE(NULLIF(a.source_register_snapshot->'AccountClass','null'::jsonb),NULLIF(a.source_v1_2_snapshot->'AccountClass','null'::jsonb),NULLIF(a.source_v1_5_snapshot->'AccountClass','null'::jsonb))),
            ('Nature','nature',COALESCE(to_jsonb(d.nature),'null'::jsonb),
                COALESCE(NULLIF(a.source_register_snapshot->'Nature / ماهیت','null'::jsonb),NULLIF(a.source_v1_2_snapshot->'Nature / ماهیت','null'::jsonb),NULLIF(a.source_v1_5_snapshot->'Nature / ماهیت','null'::jsonb))),
            ('NormalBalance','normal_balance',COALESCE(to_jsonb(d.normal_balance),'null'::jsonb),
                COALESCE(NULLIF(a.source_register_snapshot->'NormalBalance','null'::jsonb),NULLIF(a.source_v1_2_snapshot->'NormalBalance','null'::jsonb),NULLIF(a.source_v1_5_snapshot->'NormalBalance','null'::jsonb))),
            ('EffectiveFrom','effective_from',COALESCE(to_jsonb(d.effective_from),'null'::jsonb),
                COALESCE(NULLIF(a.source_register_snapshot->'EffectiveFrom','null'::jsonb),NULLIF(a.source_v1_2_snapshot->'EffectiveFrom','null'::jsonb),NULLIF(a.source_v1_5_snapshot->'EffectiveFrom','null'::jsonb))),
            ('EffectiveTo','effective_to',COALESCE(to_jsonb(d.effective_to),'null'::jsonb),
                COALESCE(NULLIF(a.source_register_snapshot->'EffectiveTo','null'::jsonb),NULLIF(a.source_v1_2_snapshot->'EffectiveTo','null'::jsonb),NULLIF(a.source_v1_5_snapshot->'EffectiveTo','null'::jsonb))),
            ('LifecycleStatus','account_status',COALESCE(to_jsonb(d.account_status),'null'::jsonb),NULL::jsonb),
            ('Postable','postable',COALESCE(to_jsonb(d.postable),'null'::jsonb),
                COALESCE(NULLIF(a.source_register_snapshot->'Postable','null'::jsonb),NULLIF(a.source_v1_2_snapshot->'Postable','null'::jsonb),NULLIF(a.source_v1_5_snapshot->'Postable','null'::jsonb))),
            ('DirectPostingAllowed','direct_posting_allowed',COALESCE(to_jsonb(d.direct_posting_allowed),'null'::jsonb),
                COALESCE(NULLIF(a.source_register_snapshot->'DirectPostingAllowed','null'::jsonb),NULLIF(a.source_v1_2_snapshot->'DirectPostingAllowed','null'::jsonb),NULLIF(a.source_v1_5_snapshot->'DirectPostingAllowed','null'::jsonb))),
            ('SubledgerContract','subledger_contract',COALESCE(to_jsonb(d.subledger_contract),'null'::jsonb),
                COALESCE(NULLIF(a.source_register_snapshot->'SubledgerRequired','null'::jsonb),NULLIF(a.source_v1_2_snapshot->'SubledgerRequired','null'::jsonb),NULLIF(a.source_v1_5_snapshot->'SubledgerRequired','null'::jsonb))),
            ('Dimensions','dimensions',COALESCE(d.dimensions,'null'::jsonb),
                COALESCE(NULLIF(a.source_register_snapshot->'Subledger & Dimensions','null'::jsonb),NULLIF(a.source_v1_2_snapshot->'Subledger & Dimensions','null'::jsonb),NULLIF(a.source_v1_5_snapshot->'Subledger & Dimensions','null'::jsonb))),
            ('TaxModeConstraint','tax_mode_constraint',COALESCE(to_jsonb(d.tax_mode_constraint),'null'::jsonb),
                COALESCE(NULLIF(a.source_register_snapshot->'TaxModeConstraint','null'::jsonb),NULLIF(a.source_v1_2_snapshot->'TaxModeConstraint','null'::jsonb),NULLIF(a.source_v1_5_snapshot->'TaxModeConstraint','null'::jsonb))),
            ('RecognitionRule','recognition_rule',COALESCE(to_jsonb(d.recognition_rule),'null'::jsonb),
                COALESCE(NULLIF(a.source_register_snapshot->'RecognitionRule / قاعده شناخت','null'::jsonb),NULLIF(a.source_v1_2_snapshot->'RecognitionRule / قاعده شناخت','null'::jsonb),NULLIF(a.source_v1_5_snapshot->'RecognitionRule / قاعده شناخت','null'::jsonb)))
      ) f(feature_name,attribute_name,canonical_value,candidate_value)
),
source_choice AS (
    SELECT f.account_code,f.definition_version,f.feature_name,f.attribute_name,
           f.canonical_value,f.candidate_value,
           x.source_kind,x.evidence_status,x.source_ref,x.source_version,x.source_locator,
           x.source_value,x.decision_ref,x.decision_version,
           (x.source_value=f.canonical_value
             AND f.canonical_value<>'null'::jsonb
             AND x.evidence_status IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE')) AS is_verified_source
      FROM feature_values f
      JOIN LATERAL (
          SELECT s.*
            FROM accounting.coa_account_definition_sources s
           WHERE s.account_code=f.account_code
             AND s.definition_version=f.definition_version
             AND s.attribute_name=f.attribute_name
           ORDER BY
             CASE
               WHEN s.source_value=f.canonical_value
                AND f.canonical_value<>'null'::jsonb
                AND s.evidence_status IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE') THEN 0
               WHEN s.source_value=f.canonical_value THEN 1
               WHEN s.evidence_status='UNRESOLVED' THEN 2
               ELSE 3
             END,
             s.source_ref
           LIMIT 1
      ) x ON true
)
INSERT INTO accounting.coa_account_canonical_feature_evidence (
    account_code,definition_version,feature_name,feature_status,canonical_value,candidate_value,
    source_kind,source_evidence_status,source_ref,source_version,source_locator,
    decision_ref,decision_version,rationale
)
SELECT s.account_code,s.definition_version,s.feature_name,
       CASE
         WHEN s.is_verified_source THEN 'VERIFIED'
         WHEN s.canonical_value='null'::jsonb THEN 'UNRESOLVED'
         ELSE 'BLOCKED'
       END,
       s.canonical_value,
       CASE WHEN s.is_verified_source THEN NULL
            ELSE COALESCE(s.candidate_value,NULLIF(s.source_value,'null'::jsonb))
       END,
       s.source_kind,s.evidence_status,s.source_ref,s.source_version,s.source_locator,
       s.decision_ref,s.decision_version,
       CASE
         WHEN s.is_verified_source THEN NULL
         WHEN s.canonical_value='null'::jsonb
             THEN 'No accepted canonical value exists. The captured source value, when present, is retained only as a candidate; this feature remains unresolved.'
         ELSE 'A value is retained in the immutable definition, but its available lineage is not an accepted canonical fact. The feature remains blocked.'
       END
  FROM source_choice s
 ORDER BY s.account_code,s.feature_name;

CREATE OR REPLACE VIEW accounting.coa_current_account_definitions AS
SELECT DISTINCT ON (account_code) *
  FROM accounting.coa_account_definitions
 ORDER BY account_code,definition_version DESC;

REVOKE ALL ON TABLE accounting.coa_account_canonical_feature_evidence FROM PUBLIC;
REVOKE ALL ON TABLE accounting.coa_current_account_canonical_features FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_reject_canonical_feature_mutation() FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_guard_canonical_feature_evidence_insert() FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.coa_require_canonical_feature_evidence() FROM PUBLIC;

COMMENT ON TABLE accounting.coa_account_canonical_feature_evidence IS
    'Exactly twelve immutable Stage 3 feature-evidence rows per definition version; verified values require an exact accepted source row; unresolved candidates never become canonical.';
COMMENT ON VIEW accounting.coa_current_account_canonical_features IS
    'Current account feature evidence joined to the current immutable definition; UNRESOLVED and BLOCKED remain non-postable.';
