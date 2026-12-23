BEGIN;
-- Append a true copy of the current definition, changing only version/audit reason.
-- This keeps canonical attributes and the lifecycle status stable in the concurrency fixture.
INSERT INTO accounting.coa_account_definitions
    (account_code,definition_version,canonical_title_fa,canonical_title_en,parent_account_code,
     canonical_level,account_class,nature,normal_balance,postable,direct_posting_allowed,
     subledger_contract,tax_mode_constraint,effective_from,effective_to,
     canonical_status,release_scope,posting_eligibility,definition_reason,account_status)
SELECT account_code,3,canonical_title_fa,canonical_title_en,parent_account_code,
       canonical_level,account_class,nature,normal_balance,postable,direct_posting_allowed,
       subledger_contract,tax_mode_constraint,effective_from,effective_to,
       canonical_status,release_scope,posting_eligibility,
       'Disposable PostgreSQL 18 0039 concurrency proof winner',account_status
  FROM accounting.coa_current_account_definitions
 WHERE account_code='2101';

-- New versions require explicit status provenance before transaction commit.
INSERT INTO accounting.coa_account_definition_sources
    (account_code,definition_version,attribute_name,source_kind,evidence_status,
     source_ref,source_version,source_locator,source_value,decision_ref,decision_version)
VALUES ('2101',3,'account_status','CONTROLLED_WORKPAPER','UNRESOLVED',
        'COA-STATUS-0039-RESERVATION',1,
        '§3 — disposable concurrency fixture; lifecycle status copied unchanged from current definition',
        '"UNRESOLVED"'::jsonb,NULL,NULL);

SELECT pg_sleep(5);
COMMIT;
