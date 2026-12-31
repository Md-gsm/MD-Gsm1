BEGIN;
-- Append a true copy of the current definition, changing only version/audit reason.
-- This keeps canonical attributes and the lifecycle status stable in the concurrency fixture.
INSERT INTO accounting.coa_account_definitions
    (account_code,definition_version,canonical_title_fa,canonical_title_en,parent_account_code,
     canonical_level,account_class,nature,normal_balance,postable,direct_posting_allowed,
     subledger_contract,tax_mode_constraint,effective_from,effective_to,
     canonical_status,release_scope,posting_eligibility,definition_reason,account_status,
     dimensions,recognition_rule)
SELECT account_code,definition_version+1,canonical_title_fa,canonical_title_en,parent_account_code,
       canonical_level,account_class,nature,normal_balance,postable,direct_posting_allowed,
       subledger_contract,tax_mode_constraint,effective_from,effective_to,
       canonical_status,release_scope,posting_eligibility,
       'Disposable PostgreSQL 18 concurrency proof winner',account_status,
       dimensions,recognition_rule
  FROM accounting.coa_current_account_definitions
 WHERE account_code='110701';

-- New versions require explicit status provenance before transaction commit.
INSERT INTO accounting.coa_account_definition_sources
    (account_code,definition_version,attribute_name,source_kind,evidence_status,
     source_ref,source_version,source_locator,source_value,decision_ref,decision_version)
SELECT account_code,definition_version,'account_status','OWNER_DECISION','OWNER_DECISION_REFERENCE',
       'COA-OWNER-ACTIVATE-ALL-81-20261226',1,
       'Disposable concurrency fixture; lifecycle status copied unchanged as ACTIVE',
       '"ACTIVE"'::jsonb,'COA-OWNER-ACTIVATE-ALL-81-20261226',1
  FROM accounting.coa_current_account_definitions WHERE account_code='110701';


-- Every Stage 3+ definition is transactionally bound to exactly twelve immutable
-- feature records. The disposable concurrency fixture deliberately marks them
-- BLOCKED rather than inventing canonical values or accepted source facts.
INSERT INTO accounting.coa_account_canonical_feature_evidence (
    account_code,definition_version,feature_name,feature_status,canonical_value,
    source_kind,source_evidence_status,source_ref,source_version,source_locator,rationale
)
SELECT d.account_code,d.definition_version,f.feature_name,'BLOCKED',f.canonical_value,
       'SOURCE_REGISTER','UNRESOLVED','COA-76-SOURCE-REGISTER',1,
       'Disposable PostgreSQL 18 concurrency fixture',
       'Concurrency-only definition version; no canonical approval is asserted.'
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
 WHERE d.account_code='110701';

-- Every new definition version must also carry its exact 30-field Domain evidence.
-- Values are copied from the preceding immutable version; only DefinitionVersion advances.
INSERT INTO accounting.coa_account_canonical_field_evidence
    (account_code,definition_version,field_name,field_status,canonical_value,candidate_value,
     source_kind,source_evidence_status,source_ref,source_version,source_locator,
     decision_ref,decision_version,rationale)
SELECT d.account_code,d.definition_version,e.field_name,CASE WHEN e.field_name='EffectiveTo' AND e.field_status='NOT_APPLICABLE' THEN 'BLOCKED' ELSE e.field_status END,
       CASE WHEN e.field_name='DefinitionVersion'
            THEN to_jsonb(d.definition_version::text) ELSE e.canonical_value END,
       e.candidate_value,e.source_kind,e.source_evidence_status,e.source_ref,e.source_version,
       e.source_locator,e.decision_ref,e.decision_version,
       CASE WHEN e.field_name='EffectiveTo' AND e.field_status='NOT_APPLICABLE'
            THEN 'Migration 0063 projection: unsupported legacy EffectiveTo N/A remains blocked.'
            ELSE e.rationale END
  FROM accounting.coa_current_account_definitions d
  JOIN accounting.coa_account_canonical_field_evidence e
    ON e.account_code=d.account_code
   AND e.definition_version=d.definition_version-1
 WHERE d.account_code='110701';

-- Dispositions are immutable and version-bound. Every concurrency winner
-- must append the two existing BLOCKED channel decisions to its new definition.
INSERT INTO accounting.coa_account_channel_dispositions
    (account_code,definition_version,channel,disposition,blocker_code,rationale,evidence_ref,evidence_locator)
SELECT d.account_code,d.definition_version,c.channel,c.disposition,c.blocker_code,
       c.rationale,c.evidence_ref,c.evidence_locator
  FROM accounting.coa_current_account_definitions d
  JOIN accounting.coa_account_channel_dispositions c
    ON c.account_code=d.account_code
   AND c.definition_version=d.definition_version-1
 WHERE d.account_code='110701'
 ORDER BY c.channel;

SELECT pg_sleep(5);
COMMIT;
