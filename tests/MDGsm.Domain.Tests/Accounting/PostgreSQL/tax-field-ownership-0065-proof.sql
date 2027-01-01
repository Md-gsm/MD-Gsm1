-- Migration 0065: exact PostgreSQL 18 proof for tax-field ownership and Canonical v2.
-- Read-only against the migration baseline; temporary matrix rows and negative writes are rolled back.
\set ON_ERROR_STOP on

DO $marker$
BEGIN
    IF COALESCE((SELECT shobj_description(oid,'pg_database')
                   FROM pg_database WHERE datname=current_database()),'')
       NOT LIKE '%MDGSM_DISPOSABLE_TEST_DB%' THEN
        RAISE EXCEPTION 'Refusing Migration 0065 proof outside a marked disposable database.';
    END IF;
    IF current_setting('server_version_num')::integer / 10000 <> 18 THEN
        RAISE EXCEPTION 'Migration 0065 proof requires PostgreSQL 18.';
    END IF;
END;
$marker$;

BEGIN;

DO $baseline$
DECLARE
    v_accounts integer;
    v_current_fields integer;
    v_historical_fields integer;
    v_current_definition_fields integer;
    v_bindings integer;
    v_tax_history integer;
    v_events integer;
    v_manual_blocked integer;
    v_bad_contracts integer;
    v_bad_groups integer;
BEGIN
    SELECT count(*) INTO v_accounts FROM accounting.coa_current_account_definitions;
    SELECT count(*) INTO v_current_fields FROM accounting.coa_current_account_canonical_fields;
    SELECT count(*) INTO v_historical_fields FROM accounting.coa_account_canonical_field_evidence;
    SELECT count(*) INTO v_current_definition_fields
      FROM accounting.coa_current_account_definitions d
      JOIN accounting.coa_account_canonical_field_evidence e
        ON e.account_code=d.account_code AND e.definition_version=d.definition_version;
    SELECT count(*) INTO v_bindings FROM accounting.coa_account_canonical_contract_bindings;
    SELECT count(*) INTO v_tax_history FROM accounting.coa_account_canonical_field_evidence
     WHERE field_name IN ('TaxMode','TaxTreatment');
    SELECT count(*) INTO v_events FROM accounting.coa_financial_events WHERE tax_mode=0;
    SELECT count(*) INTO v_manual_blocked
      FROM accounting.read_effective_coa_account_access(current_date)
     WHERE manual_status='BLOCKED';

    SELECT count(*) INTO v_bad_contracts
      FROM accounting.coa_canonical_contract_versions
     WHERE (contract_version=1 AND cardinality(field_names)<>30)
        OR (contract_version=2 AND cardinality(field_names)<>28)
        OR (contract_version=2 AND cardinality(required_verified_fields)<>19)
        OR (contract_version=2 AND (field_names && ARRAY['TaxMode','TaxTreatment']::text[]));

    SELECT count(*) INTO v_bad_groups
      FROM (
          SELECT account_code,definition_version
            FROM accounting.coa_current_account_canonical_fields
           GROUP BY account_code,definition_version
          HAVING count(*)<>28 OR count(DISTINCT field_name)<>28
      ) malformed;

    IF v_accounts<>81 OR v_current_fields<>2268 OR v_historical_fields<>2550
       OR v_current_definition_fields<>2430 OR v_bindings<>81 OR v_tax_history<>170 OR v_events<>39
       OR v_manual_blocked<>81 OR v_bad_contracts<>0 OR v_bad_groups<>0
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_canonical_fields
            WHERE field_name IN ('TaxMode','TaxTreatment')
       )
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_canonical_fields
            WHERE field_status IN ('UNRESOLVED','BLOCKED')
              AND (rationale IS NULL OR btrim(rationale)='')
       )
       OR EXISTS (
           SELECT 1 FROM accounting.coa_financial_events WHERE tax_mode<>0
       )
       OR EXISTS (SELECT 1 FROM accounting.tax_matrix_versions)
       OR EXISTS (SELECT 1 FROM accounting.tax_matrix_entries)
       OR EXISTS (SELECT 1 FROM accounting.posting_rule_versions WHERE status='ACCEPTED')
       OR EXISTS (SELECT 1 FROM accounting.posting_source_module_registry WHERE status='ACTIVE')
       OR EXISTS (SELECT 1 FROM accounting.manual_account_authorizations WHERE disposition='ALLOW')
       OR EXISTS (SELECT 1 FROM accounting.coa_account_canonical_contract_bindings WHERE account_code='110809') THEN
        RAISE EXCEPTION 'Migration 0065 baseline failed: accounts %, current fields %, historical fields %, current-definition fields %, bindings %, historical tax rows %, zero-mode events %, Manual blocked %, bad contracts %, bad groups %.',
            v_accounts,v_current_fields,v_historical_fields,v_current_definition_fields,v_bindings,v_tax_history,v_events,
            v_manual_blocked,v_bad_contracts,v_bad_groups
            USING ERRCODE='23514';
    END IF;

    IF (SELECT count(*) FROM accounting.coa_current_chart_of_accounts)<>81
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_chart_of_accounts
            WHERE jsonb_array_length(canonical_field_evidence)<>28
       ) THEN
        RAISE EXCEPTION 'The current read-only COA projection must expose exactly 81 accounts x 28 Canonical v2 fields.';
    END IF;

    BEGIN
        PERFORM accounting.manual_journal_assert_domain_canonical_fields(
            '1101',
            (SELECT definition_version FROM accounting.coa_current_account_definitions WHERE account_code='1101')
        );
        RAISE EXCEPTION 'Migration 0065 incorrectly accepted Manual ALLOW with incomplete current Canonical evidence.';
    EXCEPTION WHEN check_violation THEN
        IF position('complete Domain Canonical evidence' IN SQLERRM)=0 THEN
            RAISE;
        END IF;
    END;
END;
$baseline$;

-- Tax Matrix records are append-only and legal-source pinned. Exercise both guards
-- in a savepoint so the database returns to the exact empty baseline.
SAVEPOINT tax_matrix_append_only;
INSERT INTO accounting.tax_matrix_versions
    (organization_id,matrix_version,version,status,effective_from,effective_to,
     legal_source_reference,legal_source_sha256,legal_source_blob_sha,source_locator,
     recorded_by)
VALUES
    ('00000000-0000-7000-8000-000000000065','TEST-MATRIX-0065',1,'DRAFT',
     DATE '2027-01-01',NULL,'test-only legal source',
     repeat('a',64),repeat('b',40),'disposable proof only','migration-0065-proof');

INSERT INTO accounting.tax_matrix_entries
    (organization_id,matrix_version,matrix_version_number,entry_version,
     item_service_classification,taxpayer_status,jurisdiction_code,tax_treatment,
     rate_numerator,rate_denominator,exemption_code,tax_line_required,calculation_base,rounding_mode,
     effective_from,effective_to,legal_source_reference,legal_source_sha256,legal_source_blob_sha,
     source_locator,entry_status)
VALUES
    ('00000000-0000-7000-8000-000000000065','TEST-MATRIX-0065',1,1,
     'TEST-CLASSIFICATION','TEST-TAXPAYER','TEST-JURISDICTION','TEST-TREATMENT',
     NULL,NULL,'TEST-EXEMPTION',FALSE,NULL,NULL,DATE '2027-01-01',NULL,
     'test-only legal source',repeat('a',64),repeat('b',40),'disposable proof only','DRAFT');

DO $append_only$
BEGIN
    BEGIN
        UPDATE accounting.tax_matrix_versions
           SET status='APPROVED'
         WHERE organization_id='00000000-0000-7000-8000-000000000065'
           AND matrix_version='TEST-MATRIX-0065' AND version=1;
        RAISE EXCEPTION 'Tax Matrix version UPDATE was unexpectedly accepted.';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;

    BEGIN
        DELETE FROM accounting.tax_matrix_entries
         WHERE organization_id='00000000-0000-7000-8000-000000000065'
           AND matrix_version='TEST-MATRIX-0065';
        RAISE EXCEPTION 'Tax Matrix entry DELETE was unexpectedly accepted.';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;
END;
$append_only$;

ROLLBACK TO SAVEPOINT tax_matrix_append_only;
RELEASE SAVEPOINT tax_matrix_append_only;

ROLLBACK;

SELECT 'PASS: Migration 0065 preserves 2,550 historical evidence rows (including current 81x30 definition evidence), exposes 81x28 current Canonical v2, binds all 81 accounts, enforces FinancialEvent.TaxMode=0 and keeps Tax Matrix empty/append-only.' AS result;
