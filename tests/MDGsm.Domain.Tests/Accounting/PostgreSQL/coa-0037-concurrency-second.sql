INSERT INTO accounting.coa_account_definitions
    (account_code,definition_version,canonical_status,release_scope,posting_eligibility,definition_reason,account_status)
SELECT '1101',definition_version,'UNRESOLVED','UNASSIGNED','BLOCKED','Disposable PostgreSQL 18 concurrency proof loser','UNRESOLVED'
  FROM accounting.coa_current_account_definitions WHERE account_code='1101';
