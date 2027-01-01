-- Accounting runtime privileges.
-- Apply after the application-owned migrations and after mdgsm_runtime exists.
-- Allows immutable first-run FiscalPeriod bootstrap, read-only COA browsing and
-- controlled Manual Journal commands through fixed SECURITY DEFINER functions.
-- No direct Journal/JournalLine/receipt/history DML, broad Runtime DML, source Posting,
-- COA edit, subledger write or migration privilege is added.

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

-- FiscalPeriod lifecycle writes are exposed only through fixed, permission-checking
-- SECURITY DEFINER functions. Runtime receives read-only history/request projections.
GRANT SELECT ON TABLE
    accounting.period_transition_events,
    accounting.period_reopen_requests,
    accounting.period_reopen_request_events
TO mdgsm_runtime;

GRANT EXECUTE ON FUNCTION accounting.resolve_actor_organization_id(uuid)
    TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION accounting.create_fiscal_period(uuid,uuid,bigint,uuid,uuid,integer,date,date,text,text)
    TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION accounting.close_fiscal_period(uuid,uuid,bigint,uuid,uuid,bigint,text,text,boolean,boolean,boolean,boolean,boolean,boolean,boolean,boolean)
    TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION accounting.request_fiscal_period_reopen(uuid,uuid,bigint,uuid,uuid,uuid,bigint,text,text)
    TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION accounting.approve_fiscal_period_reopen(uuid,uuid,bigint,uuid,uuid,text,text)
    TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION accounting.reject_fiscal_period_reopen(uuid,uuid,bigint,uuid,uuid,text,text)
    TO mdgsm_runtime;

-- Bounded read-only capability: one owner-secured COA projection only.
-- Underlying registry, title, hierarchy, feature and subledger sources remain private.
GRANT SELECT ON TABLE accounting.coa_current_chart_of_accounts TO mdgsm_runtime;
GRANT SELECT ON TABLE accounting.coa_current_account_class_vocabulary TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION accounting.read_effective_coa_account_access(date) TO mdgsm_runtime;

-- Manual Journal is available only through the Accounting command boundary.
-- Runtime receives EXECUTE, never direct Journal, JournalLine, receipt or History DML.
GRANT EXECUTE ON FUNCTION accounting.record_manual_account_authorization(uuid,uuid,bigint,uuid,text,text,text,integer,text,date,date,text,smallint,text)
    TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION accounting.create_manual_journal(uuid,uuid,bigint,uuid,uuid,text,text,uuid,uuid,date,text,uuid,text,text,text)
    TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION accounting.update_manual_journal_draft(uuid,uuid,bigint,uuid,text,text,uuid,bigint,date,text,text,text,jsonb)
    TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION accounting.finalize_manual_journal(uuid,uuid,bigint,uuid,text,text,uuid,bigint,text)
    TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION accounting.list_manual_journal_accounts(uuid,uuid,bigint,date)
    TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION accounting.get_manual_journal(uuid,uuid,bigint,uuid)
    TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION accounting.list_manual_journals(uuid,uuid,bigint,uuid,text,integer,timestamptz)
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

    IF NOT has_table_privilege(current_user, 'accounting.period_transition_events', 'SELECT')
       OR NOT has_table_privilege(current_user, 'accounting.period_reopen_requests', 'SELECT')
       OR NOT has_table_privilege(current_user, 'accounting.period_reopen_request_events', 'SELECT')
       OR has_table_privilege(current_user, 'accounting.period_transition_events', 'INSERT')
       OR has_table_privilege(current_user, 'accounting.period_transition_events', 'UPDATE')
       OR has_table_privilege(current_user, 'accounting.period_transition_events', 'DELETE')
       OR has_table_privilege(current_user, 'accounting.period_command_receipts', 'SELECT')
       OR has_table_privilege(current_user, 'accounting.period_command_receipts', 'INSERT') THEN
        RAISE EXCEPTION 'FiscalPeriod transition history must be read-only and command receipts must remain private to SECURITY DEFINER routines';
    END IF;

    IF NOT has_function_privilege(current_user,
          'accounting.resolve_actor_organization_id(uuid)', 'EXECUTE')
       OR NOT has_function_privilege(current_user,
          'accounting.create_fiscal_period(uuid,uuid,bigint,uuid,uuid,integer,date,date,text,text)', 'EXECUTE')
       OR NOT has_function_privilege(current_user,
          'accounting.close_fiscal_period(uuid,uuid,bigint,uuid,uuid,bigint,text,text,boolean,boolean,boolean,boolean,boolean,boolean,boolean,boolean)', 'EXECUTE')
       OR NOT has_function_privilege(current_user,
          'accounting.request_fiscal_period_reopen(uuid,uuid,bigint,uuid,uuid,uuid,bigint,text,text)', 'EXECUTE')
       OR NOT has_function_privilege(current_user,
          'accounting.approve_fiscal_period_reopen(uuid,uuid,bigint,uuid,uuid,text,text)', 'EXECUTE')
       OR NOT has_function_privilege(current_user,
          'accounting.reject_fiscal_period_reopen(uuid,uuid,bigint,uuid,uuid,text,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'FiscalPeriod SECURITY DEFINER command functions are not available to the restricted Runtime';
    END IF;

    IF has_table_privilege(current_user, 'accounting.fiscal_periods', 'UPDATE')
       OR has_table_privilege(current_user, 'accounting.fiscal_periods', 'DELETE')
       OR has_table_privilege(current_user, 'accounting.fiscal_periods', 'TRUNCATE')
       OR has_table_privilege(current_user, 'accounting.initial_fiscal_period_receipts', 'UPDATE')
       OR has_table_privilege(current_user, 'accounting.initial_fiscal_period_receipts', 'DELETE')
       OR has_table_privilege(current_user, 'accounting.initial_fiscal_period_receipts', 'TRUNCATE') THEN
        RAISE EXCEPTION 'mdgsm_runtime has an out-of-scope first-run Accounting privilege';
    END IF;

    IF NOT has_table_privilege(current_user, 'accounting.coa_current_chart_of_accounts', 'SELECT')
       OR NOT has_table_privilege(current_user, 'accounting.coa_current_account_class_vocabulary', 'SELECT')
       OR has_table_privilege(current_user, 'accounting.coa_current_account_class_vocabulary', 'INSERT')
       OR has_table_privilege(current_user, 'accounting.coa_current_account_class_vocabulary', 'UPDATE')
       OR has_table_privilege(current_user, 'accounting.coa_current_account_class_vocabulary', 'DELETE')
       OR has_table_privilege(current_user, 'accounting.coa_current_account_class_vocabulary', 'TRUNCATE')
       OR has_table_privilege(current_user, 'accounting.coa_current_chart_of_accounts', 'INSERT')
       OR has_table_privilege(current_user, 'accounting.coa_current_chart_of_accounts', 'UPDATE')
       OR has_table_privilege(current_user, 'accounting.coa_current_chart_of_accounts', 'DELETE')
       OR has_table_privilege(current_user, 'accounting.coa_current_chart_of_accounts', 'TRUNCATE')
       OR has_table_privilege(current_user, 'accounting.coa_account_registry', 'SELECT')
       OR has_table_privilege(current_user, 'accounting.coa_account_groups', 'SELECT')
       OR has_table_privilege(current_user, 'accounting.coa_account_hierarchy_versions', 'SELECT')
       OR has_table_privilege(current_user, 'accounting.coa_account_hierarchy_nodes', 'SELECT')
       OR has_table_privilege(current_user, 'accounting.coa_current_account_catalog', 'SELECT')
       OR has_table_privilege(current_user, 'accounting.coa_current_account_canonical_features', 'SELECT')
       OR has_table_privilege(current_user, 'accounting.coa_account_definition_sources', 'SELECT')
       OR has_table_privilege(current_user, 'accounting.coa_current_subledger_contracts', 'SELECT')
       OR has_table_privilege(current_user, 'accounting.coa_account_class_vocabulary', 'SELECT')
       OR has_table_privilege(current_user, 'accounting.coa_owner_decision_field_bindings', 'SELECT') THEN
        RAISE EXCEPTION 'Runtime COA/AccountClass access must be SELECT-only on the two approved projections, with all source/evidence objects hidden';
    END IF;

    IF NOT has_function_privilege(current_user,
          'accounting.record_manual_account_authorization(uuid,uuid,bigint,uuid,text,text,text,integer,text,date,date,text,smallint,text)', 'EXECUTE')
       OR NOT has_function_privilege(current_user,
          'accounting.create_manual_journal(uuid,uuid,bigint,uuid,uuid,text,text,uuid,uuid,date,text,uuid,text,text,text)', 'EXECUTE')
       OR NOT has_function_privilege(current_user,
          'accounting.update_manual_journal_draft(uuid,uuid,bigint,uuid,text,text,uuid,bigint,date,text,text,text,jsonb)', 'EXECUTE')
       OR NOT has_function_privilege(current_user,
          'accounting.finalize_manual_journal(uuid,uuid,bigint,uuid,text,text,uuid,bigint,text)', 'EXECUTE')
       OR NOT has_function_privilege(current_user,
          'accounting.list_manual_journal_accounts(uuid,uuid,bigint,date)', 'EXECUTE')
       OR NOT has_function_privilege(current_user,
          'accounting.get_manual_journal(uuid,uuid,bigint,uuid)', 'EXECUTE')
       OR NOT has_function_privilege(current_user,
          'accounting.list_manual_journals(uuid,uuid,bigint,uuid,text,integer,timestamptz)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Manual Journal SECURITY DEFINER command/query boundary is unavailable to Runtime';
    END IF;

    IF has_table_privilege(current_user, 'accounting.manual_account_authorizations', 'SELECT')
       OR has_table_privilege(current_user, 'accounting.manual_account_authorizations', 'INSERT')
       OR has_table_privilege(current_user, 'accounting.manual_journal_command_receipts', 'SELECT')
       OR has_table_privilege(current_user, 'accounting.manual_journal_command_receipts', 'INSERT')
       OR has_table_privilege(current_user, 'accounting.manual_journal_history', 'SELECT')
       OR has_table_privilege(current_user, 'accounting.manual_journal_history', 'INSERT')
       OR has_table_privilege(current_user, 'accounting.journals', 'INSERT')
       OR has_table_privilege(current_user, 'accounting.journals', 'UPDATE')
       OR has_table_privilege(current_user, 'accounting.journals', 'DELETE')
       OR has_table_privilege(current_user, 'accounting.journal_lines', 'INSERT')
       OR has_table_privilege(current_user, 'accounting.journal_lines', 'UPDATE')
       OR has_table_privilege(current_user, 'accounting.journal_lines', 'DELETE') THEN
        RAISE EXCEPTION 'Runtime must not receive direct Manual Journal or JournalLine table access';
    END IF;
END
$$;
RESET ROLE;

SELECT 'PASS: mdgsm_runtime has first-run FiscalPeriod access, read-only COA and approved AccountClass projections, and SECURITY DEFINER Manual Journal commands without direct ledger/evidence DML.' AS result;


DO $coa_effective_access_0058_runtime_acl$
BEGIN
    IF NOT has_function_privilege('mdgsm_runtime',
          'accounting.read_effective_coa_account_access(date)','EXECUTE') THEN
        RAISE EXCEPTION 'Runtime must receive EXECUTE on the fixed 0058 effective-access projection.';
    END IF;
    IF has_table_privilege('mdgsm_runtime','accounting.manual_account_authorizations','SELECT')
       OR has_table_privilege('mdgsm_runtime','accounting.opening_balance_account_eligibility','SELECT')
       OR has_table_privilege('mdgsm_runtime','accounting.posting_rule_versions','SELECT')
       OR has_table_privilege('mdgsm_runtime','accounting.posting_source_module_registry','SELECT')
       OR has_table_privilege('mdgsm_runtime','accounting.coa_account_canonical_feature_evidence','SELECT')
       OR has_table_privilege('mdgsm_runtime','accounting.coa_account_decision_links','SELECT')
       OR has_table_privilege('mdgsm_runtime','accounting.coa_decision_evidence','SELECT') THEN
        RAISE EXCEPTION 'Runtime direct SELECT on an Accounting channel-access authority is forbidden.';
    END IF;
END;
$coa_effective_access_0058_runtime_acl$;
