-- PostgreSQL 18 disposable proof for Migration 0058 effective COA account access.
-- Apply after Migration 0058 and the Accounting Runtime least-privilege grant script.
DO $preflight$
BEGIN
    IF to_regprocedure('accounting.read_effective_coa_account_access(date)') IS NULL
       OR to_regclass('accounting.coa_current_chart_of_accounts') IS NULL
       OR to_regclass('accounting.manual_account_authorizations') IS NULL
       OR to_regclass('accounting.opening_balance_account_eligibility') IS NULL
       OR to_regclass('accounting.posting_rule_versions') IS NULL
       OR to_regclass('accounting.posting_source_module_registry') IS NULL THEN
        RAISE EXCEPTION 'Migration 0058 proof requires the complete 0050-0058 read authorities.';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM pg_roles WHERE rolname='mdgsm_runtime'
          AND NOT rolcanlogin AND NOT rolsuper AND NOT rolcreatedb
          AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls AND NOT rolinherit
    ) THEN
        RAISE EXCEPTION 'Migration 0058 proof requires restricted mdgsm_runtime.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_roles WHERE rolname='mdgsm_schema_owner'
          AND NOT rolcanlogin AND NOT rolsuper AND NOT rolcreatedb
          AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls
    ) OR NOT has_schema_privilege('mdgsm_schema_owner','accounting','USAGE') THEN
        RAISE EXCEPTION 'Migration 0058 SECURITY DEFINER owner requires NOLOGIN and schema accounting USAGE.';
    END IF;
END;
$preflight$;

SET ROLE mdgsm_runtime;
DO $proof$
DECLARE
    v_rows integer;
    v_unique_accounts integer;
    v_exact_current_versions integer;
    v_manual_allowed integer;
    v_opening_allowed integer;
    v_opening_fixture_allowed integer;
    v_opening_fixture_accounts integer;
    v_automatic_rows integer;
BEGIN
    IF NOT has_function_privilege(current_user,
          'accounting.read_effective_coa_account_access(date)','EXECUTE') THEN
        RAISE EXCEPTION 'Runtime lacks the fixed Migration 0058 read function EXECUTE grant.';
    END IF;
    IF has_table_privilege(current_user,'accounting.manual_account_authorizations','SELECT')
       OR has_table_privilege(current_user,'accounting.opening_balance_account_eligibility','SELECT')
       OR has_table_privilege(current_user,'accounting.posting_rule_versions','SELECT')
       OR has_table_privilege(current_user,'accounting.posting_source_module_registry','SELECT')
       OR has_table_privilege(current_user,'accounting.coa_account_canonical_feature_evidence','SELECT')
       OR has_table_privilege(current_user,'accounting.coa_account_decision_links','SELECT')
       OR has_table_privilege(current_user,'accounting.coa_decision_evidence','SELECT')
       OR has_table_privilege(current_user,'accounting.coa_account_registry','SELECT')
       OR has_table_privilege(current_user,'accounting.coa_current_account_definitions','SELECT') THEN
        RAISE EXCEPTION 'Runtime has direct SELECT on an effective-access source authority.';
    END IF;

    SELECT count(*)::integer,
           count(DISTINCT access.account_id)::integer,
           count(*) FILTER (
               WHERE access.account_id=chart.account_id
                 AND access.account_code=chart.account_code
                 AND access.definition_version=chart.definition_version
           )::integer,
           count(*) FILTER (WHERE access.manual_status='ALLOW')::integer,
           count(*) FILTER (WHERE access.opening_status='ALLOW')::integer,
           count(*) FILTER (
               WHERE access.opening_status='ALLOW'
                 AND access.account_code IN ('1101','2101')
                 AND access.opening_account_definition_version=access.definition_version
                 AND access.opening_eligibility_version=1
                 AND access.opening_disposition='ALLOW'
                 AND access.opening_source_ref='MDGSM-TEST-ONLY-OPENING'
                 AND access.opening_source_sha256=repeat('a',64)
                 AND access.opening_source_locator='disposable PostgreSQL 18 integration fixture'
           )::integer,
           count(DISTINCT access.account_code) FILTER (
               WHERE access.opening_status='ALLOW'
                 AND access.account_code IN ('1101','2101')
                 AND access.opening_account_definition_version=access.definition_version
                 AND access.opening_eligibility_version=1
                 AND access.opening_disposition='ALLOW'
                 AND access.opening_source_ref='MDGSM-TEST-ONLY-OPENING'
                 AND access.opening_source_sha256=repeat('a',64)
                 AND access.opening_source_locator='disposable PostgreSQL 18 integration fixture'
           )::integer,
           count(*) FILTER (WHERE access.automatic_status IN ('BLOCKED','EVENT_SCOPED'))::integer
      INTO v_rows,v_unique_accounts,v_exact_current_versions,
           v_manual_allowed,v_opening_allowed,v_opening_fixture_allowed,
           v_opening_fixture_accounts,v_automatic_rows
      FROM accounting.read_effective_coa_account_access(current_date) access
      JOIN accounting.coa_current_chart_of_accounts chart
        ON chart.account_id=access.account_id
       AND chart.account_code=access.account_code
       AND chart.definition_version=access.definition_version;

    -- The ordered Finance/Persons proof pipeline may already have run the
    -- OpeningBalance integration fixture, which deliberately seeds only 1101
    -- and 2101 with the exact synthetic source below. Accept either no fixture
    -- (Finance 7D runs this proof before the suite) or both exact test rows;
    -- any partial, extra, stale, differently sourced or arbitrary Opening ALLOW fails.
    IF v_rows<>81 OR v_unique_accounts<>81 OR v_exact_current_versions<>81
       OR v_manual_allowed<>0 OR v_opening_allowed NOT IN (0,2)
       OR v_opening_fixture_allowed<>v_opening_allowed
       OR v_opening_fixture_accounts<>v_opening_allowed
       OR v_automatic_rows<>81 THEN
        RAISE EXCEPTION 'Migration 0058 Runtime proof mismatch: rows %, unique %, exact-current joins %, Manual ALLOW %, Opening ALLOW %, exact disposable Opening fixtures %, distinct fixture accounts %, Automatic non-account-ALLOW %.',
            v_rows,v_unique_accounts,v_exact_current_versions,
            v_manual_allowed,v_opening_allowed,v_opening_fixture_allowed,
            v_opening_fixture_accounts,v_automatic_rows;
    END IF;

    IF EXISTS (
        SELECT 1 FROM accounting.read_effective_coa_account_access(current_date)
         WHERE account_code='110809' OR definition_version<=0
            OR evaluated_on<>current_date
            OR manual_status NOT IN ('ALLOW','BLOCKED')
            OR opening_status NOT IN ('ALLOW','BLOCKED')
            OR automatic_status NOT IN ('BLOCKED','EVENT_SCOPED')
            OR (manual_status='BLOCKED' AND coalesce(manual_blocker_code,'')='')
            OR (opening_status='BLOCKED' AND coalesce(opening_blocker_code,'')='')
            OR (automatic_status='BLOCKED' AND coalesce(automatic_blocker_code,'')='')
            OR (automatic_status='EVENT_SCOPED' AND
                (automatic_candidate_event_count<=0 OR automatic_active_validator_count<=0
                 OR automatic_accepted_rule_count<=0 OR automatic_blocker_code IS NOT NULL))
    ) THEN
        RAISE EXCEPTION 'Migration 0058 returned a malformed, stale, prohibited or non-fail-closed channel state.';
    END IF;

    IF has_table_privilege(current_user,'accounting.coa_current_chart_of_accounts','INSERT')
       OR has_table_privilege(current_user,'accounting.coa_current_chart_of_accounts','UPDATE')
       OR has_table_privilege(current_user,'accounting.coa_current_chart_of_accounts','DELETE')
       OR has_table_privilege(current_user,'accounting.coa_current_chart_of_accounts','TRUNCATE')
       OR has_table_privilege(current_user,'accounting.journals','INSERT')
       OR has_table_privilege(current_user,'accounting.journal_lines','INSERT') THEN
        RAISE EXCEPTION 'Migration 0058 read access widened Runtime write privileges.';
    END IF;
END;
$proof$;
RESET ROLE;

SELECT 'PASS: Migration 0058 exposes exactly 81 exact-version channel projections through EXECUTE only; source authorities remain hidden and Automatic never returns account-wide ALLOW.' AS result;
