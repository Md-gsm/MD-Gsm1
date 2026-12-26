-- Accounting runtime privileges.
-- Apply after the application-owned migrations and after mdgsm_runtime exists.
-- Allows the immutable initial FiscalPeriod bootstrap and read-only COA browsing.
-- No canonical COA import/edit, journal, posting, subledger write or migration grant is added.

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'mdgsm_runtime')
       OR NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'mdgsm_schema_owner') THEN
        RAISE EXCEPTION 'mdgsm_runtime and mdgsm_schema_owner must exist before Accounting runtime grants';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_roles
        WHERE rolname = 'mdgsm_runtime'
          AND NOT rolcanlogin AND NOT rolsuper AND NOT rolcreatedb
          AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls
          AND NOT rolinherit
    ) THEN
        RAISE EXCEPTION 'mdgsm_runtime must remain a restricted NOLOGIN non-inheriting role';
    END IF;
END
$$;

REVOKE ALL ON SCHEMA accounting FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA accounting FROM PUBLIC;
REVOKE ALL ON SCHEMA accounting FROM mdgsm_runtime;
REVOKE ALL ON ALL TABLES IN SCHEMA accounting FROM mdgsm_runtime;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA accounting FROM mdgsm_runtime;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA accounting FROM mdgsm_runtime;
GRANT USAGE ON SCHEMA accounting TO mdgsm_runtime;

-- Existing first-run capability: only the fiscal period and its immutable receipt.
GRANT SELECT, INSERT ON TABLE
    accounting.fiscal_periods,
    accounting.initial_fiscal_period_receipts
TO mdgsm_runtime;

-- Bounded read-only capability for the versioned Chart of Accounts.
-- Views expose the current approved projection; source tables expose exact evidence.
GRANT SELECT ON TABLE
    accounting.coa_account_groups,
    accounting.coa_account_hierarchy_versions,
    accounting.coa_account_hierarchy_nodes,
    accounting.coa_account_registry,
    accounting.coa_current_account_catalog,
    accounting.coa_current_account_canonical_features,
    accounting.coa_current_subledger_contracts
TO mdgsm_runtime;

SET ROLE mdgsm_runtime;
DO $$
DECLARE
    object_name text;
BEGIN
    IF NOT has_schema_privilege(current_user, 'accounting', 'USAGE') THEN
        RAISE EXCEPTION 'mdgsm_runtime lacks Accounting schema USAGE';
    END IF;
    IF has_schema_privilege(current_user, 'accounting', 'CREATE') THEN
        RAISE EXCEPTION 'mdgsm_runtime must not have Accounting schema CREATE';
    END IF;

    IF NOT has_table_privilege(current_user, 'accounting.fiscal_periods', 'SELECT')
       OR NOT has_table_privilege(current_user, 'accounting.fiscal_periods', 'INSERT')
       OR NOT has_table_privilege(current_user, 'accounting.initial_fiscal_period_receipts', 'SELECT')
       OR NOT has_table_privilege(current_user, 'accounting.initial_fiscal_period_receipts', 'INSERT') THEN
        RAISE EXCEPTION 'mdgsm_runtime is missing Accounting first-run SELECT/INSERT';
    END IF;

    IF has_table_privilege(current_user, 'accounting.fiscal_periods', 'UPDATE')
       OR has_table_privilege(current_user, 'accounting.fiscal_periods', 'DELETE')
       OR has_table_privilege(current_user, 'accounting.fiscal_periods', 'TRUNCATE')
       OR has_table_privilege(current_user, 'accounting.initial_fiscal_period_receipts', 'UPDATE')
       OR has_table_privilege(current_user, 'accounting.initial_fiscal_period_receipts', 'DELETE')
       OR has_table_privilege(current_user, 'accounting.initial_fiscal_period_receipts', 'TRUNCATE') THEN
        RAISE EXCEPTION 'mdgsm_runtime has an out-of-scope first-run Accounting privilege';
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
        IF NOT has_table_privilege(current_user, object_name, 'SELECT') THEN
            RAISE EXCEPTION 'mdgsm_runtime lacks required read access to %', object_name;
        END IF;
        IF has_table_privilege(current_user, object_name, 'INSERT')
           OR has_table_privilege(current_user, object_name, 'UPDATE')
           OR has_table_privilege(current_user, object_name, 'DELETE')
           OR has_table_privilege(current_user, object_name, 'TRUNCATE')
           OR has_table_privilege(current_user, object_name, 'REFERENCES')
           OR has_table_privilege(current_user, object_name, 'TRIGGER') THEN
            RAISE EXCEPTION 'mdgsm_runtime has a forbidden write/DDL-adjacent privilege on %', object_name;
        END IF;
    END LOOP;

    IF has_table_privilege(current_user, 'accounting.journals', 'INSERT')
       OR has_table_privilege(current_user, 'accounting.journal_lines', 'INSERT')
       OR has_table_privilege(current_user, 'accounting.opening_balance_documents', 'INSERT') THEN
        RAISE EXCEPTION 'COA browsing must not imply Journal or opening-balance write access';
    END IF;
END
$$;
RESET ROLE;

SELECT 'PASS: mdgsm_runtime has first-run FiscalPeriod SELECT/INSERT and COA SELECT-only access.' AS result;
