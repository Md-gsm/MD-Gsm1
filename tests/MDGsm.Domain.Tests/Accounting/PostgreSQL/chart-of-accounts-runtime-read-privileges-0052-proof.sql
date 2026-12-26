-- PostgreSQL 18 disposable proof for the bounded runtime COA read grant.
-- Apply only after creating the restricted mdgsm_runtime role and the Accounting grant script.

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
    IF to_regclass('accounting.coa_account_groups') IS NULL
       OR to_regclass('accounting.coa_account_hierarchy_versions') IS NULL
       OR to_regclass('accounting.coa_account_hierarchy_nodes') IS NULL
       OR to_regclass('accounting.coa_account_registry') IS NULL
       OR to_regclass('accounting.coa_current_account_catalog') IS NULL
       OR to_regclass('accounting.coa_current_account_canonical_features') IS NULL
       OR to_regclass('accounting.coa_current_subledger_contracts') IS NULL THEN
        RAISE EXCEPTION 'The complete immutable COA read model is required.';
    END IF;
END
$preflight$;

SET ROLE mdgsm_runtime;
DO $proof$
DECLARE
    object_name text;
    group_count integer;
    account_count integer;
    feature_count integer;
BEGIN
    IF NOT has_schema_privilege(current_user,'accounting','USAGE')
       OR has_schema_privilege(current_user,'accounting','CREATE') THEN
        RAISE EXCEPTION 'Runtime schema capability boundary failed.';
    END IF;

    FOREACH object_name IN ARRAY ARRAY[
        'accounting.coa_account_groups',
        'accounting.coa_account_hierarchy_versions',
        'accounting.coa_account_hierarchy_nodes',
        'accounting.coa_account_registry',
        'accounting.coa_current_account_catalog',
        'accounting.coa_current_account_canonical_features',
        'accounting.coa_current_subledger_contracts'
    ] LOOP
        IF NOT has_table_privilege(current_user,object_name,'SELECT')
           OR has_table_privilege(current_user,object_name,'INSERT')
           OR has_table_privilege(current_user,object_name,'UPDATE')
           OR has_table_privilege(current_user,object_name,'DELETE')
           OR has_table_privilege(current_user,object_name,'TRUNCATE')
           OR has_table_privilege(current_user,object_name,'REFERENCES')
           OR has_table_privilege(current_user,object_name,'TRIGGER') THEN
            RAISE EXCEPTION 'COA read-only ACL proof failed for %.',object_name;
        END IF;
    END LOOP;

    SELECT count(*) INTO group_count FROM accounting.coa_account_groups;
    SELECT count(*) INTO account_count FROM accounting.coa_current_account_catalog;
    SELECT count(*) INTO feature_count FROM accounting.coa_current_account_canonical_features;

    IF group_count<>6 OR account_count<>81 OR feature_count<>972
       OR EXISTS (
           SELECT 1 FROM accounting.coa_current_account_catalog
            WHERE account_code='110809'
       ) THEN
        RAISE EXCEPTION 'Runtime COA read returned an incomplete or prohibited canonical catalog.';
    END IF;

    IF has_table_privilege(current_user,'accounting.fiscal_periods','UPDATE')
       OR has_table_privilege(current_user,'accounting.initial_fiscal_period_receipts','DELETE')
       OR has_table_privilege(current_user,'accounting.journals','INSERT')
       OR has_table_privilege(current_user,'accounting.journal_lines','INSERT') THEN
        RAISE EXCEPTION 'COA browse grant widened unrelated Accounting write access.';
    END IF;
END
$proof$;
RESET ROLE;

SELECT 'PASS: mdgsm_runtime can read all 81 COA accounts and 972 feature rows with no COA write privileges.' AS result;
