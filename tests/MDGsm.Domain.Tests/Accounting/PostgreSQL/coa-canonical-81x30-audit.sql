-- Read-only 81 x 30 Canonical audit export.
-- Runs only after the exact mainline migration chain on marked disposable PostgreSQL 18.
\set ON_ERROR_STOP on

DO $guard$
DECLARE
    v_history text;
    v_accounts integer;
    v_rows integer;
BEGIN
    IF COALESCE((SELECT shobj_description(oid,'pg_database')
                   FROM pg_database WHERE datname=current_database()),'')
       NOT LIKE '%MDGSM_DISPOSABLE_TEST_DB%' THEN
        RAISE EXCEPTION 'Refusing Canonical audit outside a marked disposable database.';
    END IF;
    IF current_setting('server_version_num')::integer / 10000 <> 18 THEN
        RAISE EXCEPTION 'Canonical audit requires PostgreSQL 18.';
    END IF;

    SELECT count(*)::text || '|' || max(migration_version)::text
      INTO v_history FROM mdgsm_migration_history;
    IF v_history <> '54|63' THEN
        RAISE EXCEPTION 'Canonical audit requires exact migration history 54|63; found %.',v_history;
    END IF;

    SELECT count(*)::integer INTO v_accounts
      FROM accounting.coa_current_account_definitions d
      JOIN accounting.coa_account_registry r
        ON r.account_code=d.account_code
       AND r.record_kind='ACCOUNT'
       AND r.account_id IS NOT NULL
       AND r.account_code<>'110809';
    SELECT count(*)::integer INTO v_rows
      FROM accounting.coa_current_account_canonical_fields;

    IF v_accounts<>81 OR v_rows<>2430
       OR EXISTS (
           SELECT 1
             FROM accounting.coa_current_account_canonical_fields
            GROUP BY account_code,definition_version
           HAVING count(*)<>30 OR count(DISTINCT field_name)<>30
       )
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_canonical_fields
            WHERE account_code IN ('110809','2115')
       ) THEN
        RAISE EXCEPTION 'Canonical audit baseline mismatch: accounts %, field rows %; expected exactly 81 and 2430.',v_accounts,v_rows;
    END IF;
END;
$guard$;

\copy (SELECT account_code,account_id::text,definition_version,field_name,field_status,canonical_value::text,candidate_value::text,source_kind,source_evidence_status,source_ref,source_version,source_locator,decision_ref,decision_version,rationale,recorded_at_utc FROM accounting.coa_current_account_canonical_fields ORDER BY account_code,field_name) TO 'artifacts/finance-7d/coa-canonical-81x30.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')

\echo '=== CANONICAL AUDIT: FIELD STATUS COUNTS ==='
SELECT field_name,field_status,count(*) AS field_rows,count(DISTINCT account_code) AS accounts
  FROM accounting.coa_current_account_canonical_fields
 GROUP BY field_name,field_status
 ORDER BY field_name,field_status;

\echo '=== CANONICAL AUDIT: ACCOUNT-BY-ACCOUNT STATUS MATRIX ==='
SELECT account_code,account_id::text,definition_version,
       count(*) AS field_count,
       count(*) FILTER (WHERE field_status='VERIFIED') AS verified_count,
       count(*) FILTER (WHERE field_status='NOT_APPLICABLE') AS not_applicable_count,
       count(*) FILTER (WHERE field_status='UNRESOLVED') AS unresolved_count,
       count(*) FILTER (WHERE field_status='BLOCKED') AS blocked_count,
       string_agg(field_name || '=' || field_status, '; ' ORDER BY field_name)
         FILTER (WHERE field_status IN ('UNRESOLVED','BLOCKED')) AS open_fields
  FROM accounting.coa_current_account_canonical_fields
 GROUP BY account_code,account_id,definition_version
 ORDER BY account_code;

\echo '=== CANONICAL AUDIT: EFFECTIVETO NOT_APPLICABLE EVIDENCE ==='
SELECT account_code,definition_version,field_status,canonical_value::text,
       source_kind,source_evidence_status,source_ref,source_version,source_locator,
       decision_ref,decision_version,rationale
  FROM accounting.coa_current_account_canonical_fields
 WHERE field_name='EffectiveTo'
 ORDER BY account_code;

\echo '=== CANONICAL AUDIT: NON-VERIFIED FIELD EVIDENCE ==='
SELECT account_code,field_name,field_status,canonical_value::text,candidate_value::text,
       source_kind,source_evidence_status,source_ref,source_version,source_locator,
       decision_ref,decision_version,rationale
  FROM accounting.coa_current_account_canonical_fields
 WHERE field_status IN ('UNRESOLVED','BLOCKED')
 ORDER BY account_code,field_name;
