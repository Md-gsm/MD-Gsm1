-- Organization first-run runtime privileges.
-- Apply after the application-owned migrations and after mdgsm_runtime exists.
-- This grants the API runtime only the read/insert capabilities required by the
-- initial Organization bootstrap. The source event and delivery payloads are
-- never updateable by the application runtime; a future delivery worker requires
-- a separate reviewed principal and exact delivery-column grants.

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'mdgsm_runtime')
       OR NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'mdgsm_schema_owner') THEN
        RAISE EXCEPTION 'mdgsm_runtime and mdgsm_schema_owner must exist before Organization runtime grants';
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

REVOKE ALL ON SCHEMA organization FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA organization FROM PUBLIC;
GRANT USAGE ON SCHEMA organization TO mdgsm_runtime;

REVOKE ALL PRIVILEGES ON TABLE
    organization.organizations,
    organization.organization_units,
    organization.branches,
    organization.warehouses,
    organization.account_branch_assignments,
    organization.account_warehouse_assignments,
    organization.relationship_history,
    organization.relationship_history_changes,
    organization.first_run_receipts,
    organization.audit_outbox_events,
    organization.audit_outbox_delivery
FROM mdgsm_runtime;

GRANT SELECT, INSERT ON TABLE
    organization.organizations,
    organization.organization_units,
    organization.branches,
    organization.warehouses,
    organization.account_branch_assignments,
    organization.account_warehouse_assignments,
    organization.relationship_history,
    organization.relationship_history_changes,
    organization.first_run_receipts,
    organization.audit_outbox_events,
    organization.audit_outbox_delivery
TO mdgsm_runtime;

-- Verify the effective capability boundary, not just the intended GRANT text.
SET ROLE mdgsm_runtime;
DO $$
DECLARE
    object_name text;
BEGIN
    IF NOT has_schema_privilege(current_user, 'organization', 'USAGE') THEN
        RAISE EXCEPTION 'mdgsm_runtime lacks Organization schema USAGE';
    END IF;

    FOREACH object_name IN ARRAY ARRAY[
        'organization.organizations',
        'organization.organization_units',
        'organization.branches',
        'organization.warehouses',
        'organization.account_branch_assignments',
        'organization.account_warehouse_assignments',
        'organization.relationship_history',
        'organization.relationship_history_changes',
        'organization.first_run_receipts',
        'organization.audit_outbox_events',
        'organization.audit_outbox_delivery'
    ]
    LOOP
        IF NOT has_table_privilege(current_user, object_name, 'SELECT')
           OR NOT has_table_privilege(current_user, object_name, 'INSERT') THEN
            RAISE EXCEPTION 'mdgsm_runtime is missing SELECT/INSERT on %', object_name;
        END IF;

        IF has_table_privilege(current_user, object_name, 'UPDATE')
           OR has_table_privilege(current_user, object_name, 'DELETE')
           OR has_table_privilege(current_user, object_name, 'TRUNCATE')
           OR has_table_privilege(current_user, object_name, 'REFERENCES')
           OR has_table_privilege(current_user, object_name, 'TRIGGER') THEN
            RAISE EXCEPTION 'mdgsm_runtime has an out-of-scope privilege on %', object_name;
        END IF;
    END LOOP;
END
$$;
RESET ROLE;

SELECT 'PASS: mdgsm_runtime has Organization first-run SELECT/INSERT only; no UPDATE/DELETE/TRUNCATE/REFERENCES/TRIGGER.' AS result;
