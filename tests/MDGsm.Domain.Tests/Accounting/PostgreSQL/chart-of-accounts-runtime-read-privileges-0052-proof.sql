-- PostgreSQL 18 disposable proof for the bounded runtime COA read grant.
-- Apply only after Migration 0052 and the Accounting runtime grant script.

DO $preflight$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_roles
         WHERE rolname='mdgsm_runtime'
           AND NOT rolcanlogin AND NOT rolsuper AND NOT rolcreatedb
           AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls
           AND NOT rolinherit
    ) THEN
        RAISE EXCEPTION 'The COA runtime proof requires restricted mdgsm_runtime.';
    END IF;
    IF to_regclass('accounting.coa_current_chart_of_accounts') IS NULL THEN
        RAISE EXCEPTION 'The Migration 0052 current chart-of-accounts projection is missing.';
    END IF;
END
$preflight$;

SET ROLE mdgsm_runtime;
DO $proof$
DECLARE
    v_accounts integer;
    v_features integer;
    v_definition_sources integer;
    v_hierarchy_sources integer;
    v_subledger_contracts integer;
    v_groups integer;
BEGIN
    IF NOT has_schema_privilege(current_user,'accounting','USAGE')
       OR has_schema_privilege(current_user,'accounting','CREATE') THEN
        RAISE EXCEPTION 'Runtime schema capability boundary failed.';
    END IF;

    IF NOT has_table_privilege(current_user,'accounting.coa_current_chart_of_accounts','SELECT')
       OR has_table_privilege(current_user,'accounting.coa_current_chart_of_accounts','INSERT')
       OR has_table_privilege(current_user,'accounting.coa_current_chart_of_accounts','UPDATE')
       OR has_table_privilege(current_user,'accounting.coa_current_chart_of_accounts','DELETE')
       OR has_table_privilege(current_user,'accounting.coa_current_chart_of_accounts','TRUNCATE')
       OR has_table_privilege(current_user,'accounting.coa_current_chart_of_accounts','REFERENCES')
       OR has_table_privilege(current_user,'accounting.coa_current_chart_of_accounts','TRIGGER') THEN
        RAISE EXCEPTION 'Runtime must receive SELECT only on the current COA projection.';
    END IF;

    -- The API does not expose the source tables/views directly to Runtime.
    IF has_table_privilege(current_user,'accounting.coa_account_registry','SELECT')
       OR has_table_privilege(current_user,'accounting.coa_account_groups','SELECT')
       OR has_table_privilege(current_user,'accounting.coa_account_hierarchy_versions','SELECT')
       OR has_table_privilege(current_user,'accounting.coa_account_hierarchy_nodes','SELECT')
       OR has_table_privilege(current_user,'accounting.coa_current_account_catalog','SELECT')
       OR has_table_privilege(current_user,'accounting.coa_current_account_canonical_features','SELECT')
       OR has_table_privilege(current_user,'accounting.coa_account_definition_sources','SELECT')
       OR has_table_privilege(current_user,'accounting.coa_current_subledger_contracts','SELECT') THEN
        RAISE EXCEPTION 'Runtime has direct SELECT on an underlying immutable COA source object.';
    END IF;

    SELECT count(*)::integer,
           COALESCE(sum(jsonb_array_length(feature_evidence)),0)::integer,
           COALESCE(sum(jsonb_array_length(definition_sources)),0)::integer,
           COALESCE(sum(jsonb_array_length(hierarchy_sources)),0)::integer,
           count(*) FILTER (WHERE subledger_contract_version IS NOT NULL)::integer,
           count(DISTINCT group_code)::integer
      INTO v_accounts,v_features,v_definition_sources,v_hierarchy_sources,v_subledger_contracts,v_groups
      FROM accounting.coa_current_chart_of_accounts;

    IF v_accounts<>81 OR v_features<>972 OR v_definition_sources<81 OR v_hierarchy_sources<>243
       OR v_subledger_contracts<>81 OR v_groups<>6
       OR EXISTS (SELECT 1 FROM accounting.coa_current_chart_of_accounts
                   WHERE jsonb_typeof(definition_sources)<>'array'
                      OR jsonb_array_length(definition_sources)=0)
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_chart_of_accounts
            WHERE account_code='110809'
               OR account_status<>'ACTIVE'
               OR posting_eligibility<>'BLOCKED'
               OR postable IS TRUE
               OR direct_posting_allowed IS TRUE
               OR subledger_posting_eligibility<>'BLOCKED'
               OR runtime_reconciliation_enabled IS TRUE
       ) THEN
        RAISE EXCEPTION 'Runtime COA projection returned incomplete or unsafe data: accounts %, features %, definition-source evidence %, hierarchy evidence %, subledgers %, groups %.',
            v_accounts,v_features,v_definition_sources,v_hierarchy_sources,v_subledger_contracts,v_groups;
    END IF;

    IF has_table_privilege(current_user,'accounting.fiscal_periods','UPDATE')
       OR has_table_privilege(current_user,'accounting.initial_fiscal_period_receipts','DELETE')
       OR has_table_privilege(current_user,'accounting.journals','INSERT')
       OR has_table_privilege(current_user,'accounting.journal_lines','INSERT')
       OR has_table_privilege(current_user,'accounting.opening_balance_documents','INSERT') THEN
        RAISE EXCEPTION 'COA browsing grant widened unrelated Accounting write access.';
    END IF;
END
$proof$;
RESET ROLE;

SELECT 'PASS: mdgsm_runtime reads all 81 accounts, all feature and definition-source evidence, and 243 hierarchy evidence records through one SELECT-only view; underlying COA sources remain hidden.' AS result;
