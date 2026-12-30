BEGIN;
-- Migration 0051 already owns current version 4. Exercise the next legal append (version 5)
-- while retaining every canonical value and the fail-closed Posting boundary.
INSERT INTO accounting.coa_account_definitions
    (account_code,definition_version,canonical_title_fa,canonical_title_en,parent_account_code,
     canonical_level,account_class,nature,normal_balance,postable,direct_posting_allowed,
     subledger_contract,tax_mode_constraint,effective_from,effective_to,
     canonical_status,release_scope,posting_eligibility,definition_reason,account_status,
     dimensions,recognition_rule)
SELECT account_code,definition_version+1,canonical_title_fa,canonical_title_en,parent_account_code,
       canonical_level,account_class,nature,normal_balance,postable,direct_posting_allowed,
       subledger_contract,tax_mode_constraint,effective_from,effective_to,
       canonical_status,release_scope,'BLOCKED',
       'Disposable PostgreSQL 18 concurrency proof winner',account_status,
       dimensions,recognition_rule
  FROM accounting.coa_current_account_definitions
 WHERE account_code='1104';

INSERT INTO accounting.coa_account_definition_sources
    (account_code,definition_version,attribute_name,source_kind,evidence_status,
     source_ref,source_version,source_locator,source_value,decision_ref,decision_version)
SELECT '1104',definition_version,'account_status','OWNER_DECISION','OWNER_DECISION_REFERENCE',
       'COA-OWNER-ACTIVATE-ALL-81-20261226',1,
       'Disposable concurrency fixture; lifecycle status copied unchanged as ACTIVE',
       to_jsonb(d.account_status),'COA-OWNER-ACTIVATE-ALL-81-20261226',1
  FROM accounting.coa_current_account_definitions d
 WHERE d.account_code='1104';

-- The deferred Stage 3 guard requires the complete twelve-feature evidence set
-- before commit. These fixture rows are deliberately BLOCKED, not promoted.
INSERT INTO accounting.coa_account_canonical_feature_evidence
    (account_code,definition_version,feature_name,feature_status,canonical_value,
     source_kind,source_evidence_status,source_ref,source_version,source_locator,rationale)
SELECT d.account_code,d.definition_version,f.feature_name,'BLOCKED',f.canonical_value,
       'SOURCE_REGISTER','UNRESOLVED','COA-76-SOURCE-REGISTER',1,
       'Disposable PostgreSQL 18 concurrency fixture',
       'Concurrency-only version; no canonical approval or Posting release is asserted.'
  FROM accounting.coa_current_account_definitions d
 CROSS JOIN LATERAL (VALUES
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
 WHERE d.account_code='1104';

-- Every new definition version must also carry its exact 30-field Domain evidence.
-- Values are copied from the preceding immutable version; only DefinitionVersion advances.
INSERT INTO accounting.coa_account_canonical_field_evidence
    (account_code,definition_version,field_name,field_status,canonical_value,candidate_value,
     source_kind,source_evidence_status,source_ref,source_version,source_locator,
     decision_ref,decision_version,rationale)
SELECT d.account_code,d.definition_version,e.field_name,e.field_status,
       CASE WHEN e.field_name='DefinitionVersion'
            THEN to_jsonb(d.definition_version::text) ELSE e.canonical_value END,
       e.candidate_value,e.source_kind,e.source_evidence_status,e.source_ref,e.source_version,
       e.source_locator,e.decision_ref,e.decision_version,e.rationale
  FROM accounting.coa_current_account_definitions d
  JOIN accounting.coa_account_canonical_field_evidence e
    ON e.account_code=d.account_code
   AND e.definition_version=d.definition_version-1
 WHERE d.account_code='1104';

SELECT pg_sleep(5);
COMMIT;
