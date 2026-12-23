BEGIN;
INSERT INTO accounting.coa_account_definitions
    (account_code,definition_version,canonical_status,release_scope,posting_eligibility,definition_reason)
VALUES ('1104',2,'DESIGN_ONLY','UNASSIGNED','BLOCKED','Disposable PostgreSQL 18 0038 concurrency proof winner');
SELECT pg_sleep(5);
COMMIT;
