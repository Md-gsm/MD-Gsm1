-- Accounting first-run runtime privileges.
-- Apply after the application-owned migrations and after mdgsm_runtime exists.
-- This exposes only the immutable initial FiscalPeriod creation/read path.
-- Later accounting write operations require their own separately scoped grants.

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

GRANT SELECT, INSERT ON TABLE
    accounting.fiscal_periods,
    accounting.initial_fiscal_period_receipts
TO mdgsm_runtime;

SET ROLE mdgsm_runtime;
DO $$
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
        RAISE EXCEPTION 'mdgsm_runtime has an out-of-scope Accounting privilege';
    END IF;
END
$$;
RESET ROLE;

SELECT 'PASS: mdgsm_runtime has Accounting first-run SELECT/INSERT only.' AS result;
