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

-- Carry every exact source fact to the appended version. This includes the
-- separate Domain Gate 017 N/A snapshots, the structural Owner Decision evidence,
-- and the version-bound ACTIVE lifecycle source; no source is re-labelled.
INSERT INTO accounting.coa_account_definition_sources
    (account_code,definition_version,attribute_name,source_kind,evidence_status,
     source_ref,source_version,source_locator,source_value,decision_ref,decision_version)
SELECT d.account_code,d.definition_version,s.attribute_name,s.source_kind,s.evidence_status,
       s.source_ref,s.source_version,s.source_locator,s.source_value,s.decision_ref,s.decision_version
  FROM accounting.coa_current_account_definitions d
  JOIN accounting.coa_account_definition_sources s
    ON s.account_code=d.account_code
   AND s.definition_version=d.definition_version-1
 WHERE d.account_code='1104'
 ORDER BY s.attribute_name,s.source_ref;

-- Copy all twelve immutable feature records exactly. In particular, the two
-- Domain Gate 017 NOT_APPLICABLE facts remain N/A; they are not downgraded to
-- generic BLOCKED/SOURCE_REGISTER evidence by a concurrency fixture.
INSERT INTO accounting.coa_account_canonical_feature_evidence
    (account_code,definition_version,feature_name,feature_status,canonical_value,candidate_value,
     source_kind,source_evidence_status,source_ref,source_version,source_locator,
     decision_ref,decision_version,rationale)
SELECT d.account_code,d.definition_version,e.feature_name,e.feature_status,e.canonical_value,e.candidate_value,
       e.source_kind,e.source_evidence_status,e.source_ref,e.source_version,e.source_locator,
       e.decision_ref,e.decision_version,e.rationale
  FROM accounting.coa_current_account_definitions d
  JOIN accounting.coa_account_canonical_feature_evidence e
    ON e.account_code=d.account_code
   AND e.definition_version=d.definition_version-1
 WHERE d.account_code='1104'
 ORDER BY e.feature_name;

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
 WHERE d.account_code='1104';

-- Channel dispositions are also version-bound. Carry both existing BLOCKED
-- dispositions forward so the new current definition cannot lose either gate.
INSERT INTO accounting.coa_account_channel_dispositions
    (account_code,definition_version,channel,disposition,blocker_code,rationale,evidence_ref,evidence_locator)
SELECT d.account_code,d.definition_version,c.channel,c.disposition,c.blocker_code,
       c.rationale,c.evidence_ref,c.evidence_locator
  FROM accounting.coa_current_account_definitions d
  JOIN accounting.coa_account_channel_dispositions c
    ON c.account_code=d.account_code
   AND c.definition_version=d.definition_version-1
 WHERE d.account_code='1104'
 ORDER BY c.channel;

SELECT pg_sleep(5);
COMMIT;
