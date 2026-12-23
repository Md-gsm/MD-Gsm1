BEGIN;
INSERT INTO accounting.coa_account_definitions
    (account_code,definition_version,canonical_status,release_scope,posting_eligibility,definition_reason,account_status)
VALUES ('2101',3,'UNRESOLVED','UNASSIGNED','BLOCKED','Disposable PostgreSQL 18 0039 concurrency proof winner','UNRESOLVED');
SELECT pg_sleep(5);
COMMIT;
