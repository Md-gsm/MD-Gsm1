-- IdentityAccess runtime-role grants.
-- Run as the owner/deployment identity AFTER applying reviewed migrations.
-- The application login must be explicitly granted membership in mdgsm_runtime by the DBA.
-- This script creates no LOGIN role and stores no password/secret.
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'mdgsm_runtime') THEN
        EXECUTE 'CREATE ROLE mdgsm_runtime NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT';
    END IF;
END
$$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'mdgsm_schema_owner') THEN
        RAISE EXCEPTION 'mdgsm_schema_owner must exist before applying IdentityAccess runtime grants';
    END IF;
END
$$;

-- Future functions created by the shared MDGsm schema owner must not inherit
-- PostgreSQL's default PUBLIC EXECUTE privilege. Reviewed callers receive
-- explicit grants in their own controlled migration/operations.
ALTER DEFAULT PRIVILEGES FOR ROLE mdgsm_schema_owner
    REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;

REVOKE ALL ON SCHEMA identity FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA identity FROM PUBLIC;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA identity FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA identity FROM PUBLIC;
REVOKE ALL ON SCHEMA identity FROM mdgsm_runtime;
REVOKE ALL ON ALL TABLES IN SCHEMA identity FROM mdgsm_runtime;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA identity FROM mdgsm_runtime;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA identity FROM mdgsm_runtime;
GRANT USAGE ON SCHEMA identity TO mdgsm_runtime;

-- Read-only authorization catalog and assignments; grants/role assignments remain owner-controlled.
GRANT SELECT ON identity.roles, identity.permissions,
    identity.account_roles, identity.role_permissions TO mdgsm_runtime;

-- Existing-account login and password/lockout updates only.
-- No account INSERT is granted: bootstrap/account provisioning is a separate reviewed operation.
GRANT SELECT ON identity.accounts TO mdgsm_runtime;
GRANT UPDATE (
    login_name, login_name_normalized, password_hash, password_hash_version,
    must_change_password, is_enabled, credential_version, failed_attempt_count,
    failure_window_started_at, locked_until, updated_at_utc
) ON identity.accounts TO mdgsm_runtime;

-- Session lifecycle; no delete/truncate or table ownership.
GRANT SELECT, INSERT ON identity.sessions TO mdgsm_runtime;
GRANT UPDATE (last_seen_at_utc, lease_expires_at_utc, revoked_at_utc, revoke_reason)
    ON identity.sessions TO mdgsm_runtime;

-- Rate-limit evidence is append-only from the application perspective.
GRANT SELECT, INSERT ON identity.login_attempts TO mdgsm_runtime;

-- Online SMS Owner recovery is explicitly deferred until the accepted
-- user-management milestone. Migration 0036 removes historical email challenges
-- and constrains the reserved table to channel='sms'. No active handler/provider
-- reads, issues, consumes or revokes challenges in this release.
-- Clear prior table-level and column-level grants, including inherited PUBLIC ACLs.
REVOKE UPDATE (consumed_at_utc, revoked_at_utc)
    ON identity.recovery_challenges FROM PUBLIC, mdgsm_runtime;
REVOKE ALL PRIVILEGES ON identity.recovery_challenges FROM PUBLIC, mdgsm_runtime;

-- The legacy recovery-code table is also dormant and unavailable to Runtime.
REVOKE ALL PRIVILEGES ON identity.recovery_codes FROM PUBLIC, mdgsm_runtime;

-- Append-only security evidence.
GRANT INSERT ON identity.security_audit_events TO mdgsm_runtime;

-- The UoW takes a row lock with a no-op update. Only that one column is writable.
GRANT SELECT ON identity.system_settings TO mdgsm_runtime;
GRANT UPDATE (updated_at_utc) ON identity.system_settings TO mdgsm_runtime;

-- The SECURITY DEFINER functions below are owned by mdgsm_schema_owner.
-- Give that NOLOGIN role only the SELECT access required by the fixed readers;
-- the API Runtime itself receives EXECUTE only and no direct binding-table ACL.
-- SECURITY DEFINER owner needs schema USAGE as well as exact table reads.
-- This remains a NOLOGIN migration/schema identity; no Runtime schema access is widened.
GRANT USAGE ON SCHEMA identity TO mdgsm_schema_owner;
GRANT SELECT ON identity.accounts, identity.product_owner_bindings,
    identity.bootstrap_operations, identity.bootstrap_challenges,
    identity.sessions, identity.permissions,
    identity.roles, identity.account_roles, identity.role_permissions
    TO mdgsm_schema_owner;

-- PostgreSQL requires UPDATE privilege on at least one column of each relation
-- participating in SELECT ... FOR SHARE. Add only the metadata-column grants
-- needed when these functions run against relations not owned by the function
-- owner (notably disposable compatibility fixtures). In the product database,
-- mdgsm_schema_owner is itself the trusted NOLOGIN owner of IdentityAccess
-- relations and therefore has the inherent rights of an object owner. This is
-- not a claim that those ownership rights are narrowed by column grants:
-- the security boundary is that mdgsm_runtime receives EXECUTE-only access
-- to fixed read/lock functions and no direct table privileges.
GRANT UPDATE (updated_at_utc) ON identity.accounts TO mdgsm_schema_owner;
GRANT UPDATE (updated_at_utc) ON identity.roles TO mdgsm_schema_owner;
GRANT UPDATE (assignment_reason) ON identity.account_roles TO mdgsm_schema_owner;
GRANT UPDATE (permission_id) ON identity.role_permissions TO mdgsm_schema_owner;
GRANT UPDATE (bound_at_utc) ON identity.product_owner_bindings TO mdgsm_schema_owner;
GRANT UPDATE (completed_at_utc) ON identity.bootstrap_operations TO mdgsm_schema_owner;
GRANT UPDATE (created_at_utc) ON identity.bootstrap_challenges TO mdgsm_schema_owner;
GRANT UPDATE (last_seen_at_utc) ON identity.sessions TO mdgsm_schema_owner;
GRANT UPDATE (display_name) ON identity.permissions TO mdgsm_schema_owner;

-- Immutable O-46 evidence and normal-session Owner authority are read/locked
-- only through fixed IdentityAccess-owned functions.
GRANT EXECUTE ON FUNCTION identity.resolve_initial_owner_binding_evidence(uuid, uuid)
    TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.is_product_owner_account(uuid)
    TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.has_live_product_owner_permission(uuid, uuid, bigint, text)
    TO mdgsm_runtime;

-- Normal permission decisions and owner account administration are exposed only
-- through fixed SECURITY DEFINER routines; the Runtime receives no table DML.
GRANT SELECT, INSERT, UPDATE ON identity.account_permission_grants TO mdgsm_schema_owner;

-- Migration 0034 Owner offline recovery tables are owned/managed only by the
-- fixed IdentityAccess SECURITY DEFINER functions below. The API Runtime
-- receives no direct SELECT/INSERT/UPDATE path to either recovery table.
GRANT SELECT, INSERT, UPDATE ON identity.owner_offline_recovery_keys,
    identity.owner_support_recovery_requests TO mdgsm_schema_owner;
REVOKE ALL PRIVILEGES ON identity.owner_offline_recovery_keys,
    identity.owner_support_recovery_requests FROM PUBLIC, mdgsm_runtime;

GRANT EXECUTE ON FUNCTION identity.owner_offline_recovery_key_status(uuid, uuid, bigint)
    TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.owner_enroll_offline_recovery_key(uuid, uuid, bigint, bytea)
    TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.owner_issue_support_recovery_request(text, uuid, bytea)
    TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.owner_recover_password_with_offline_key(text, bytea, text, smallint, text)
    TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.owner_recover_password_with_support(text, uuid, uuid, uuid, bytea, text, text, text, smallint, text)
    TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.has_account_permission(uuid, text) TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.has_live_account_permission(uuid, uuid, bigint, text) TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.has_live_account_permission_for_scope(uuid, uuid, bigint, text, text, uuid) TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.list_live_account_permissions(uuid, uuid, bigint) TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.is_enabled_account(uuid) TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.owner_create_account(uuid, uuid, bigint, uuid, text, text, text, smallint, text, text, text)
    TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.owner_assign_account_role(uuid, uuid, bigint, uuid, text, text)
    TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.owner_set_account_permission_grant(uuid, uuid, bigint, uuid, text, text, text, uuid, text)
    TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.owner_revoke_account_permission_grant(uuid, uuid, bigint, uuid, uuid, text)
    TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.owner_revoke_account_sessions(uuid, uuid, bigint, uuid, text)
    TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.owner_set_account_enabled(uuid, uuid, bigint, uuid, boolean, text)
    TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.owner_reset_account_password(uuid, uuid, bigint, uuid, text, smallint, text)
    TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.owner_list_accounts(uuid, uuid, bigint) TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.owner_list_assignable_roles(uuid, uuid, bigint) TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.owner_list_manageable_permissions(uuid, uuid, bigint) TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.owner_list_account_permission_grants(uuid, uuid, bigint, uuid) TO mdgsm_runtime;

-- Verify the function owner can resolve the IdentityAccess schema and read
-- only the exact rows needed by these SECURITY DEFINER functions.
DO $$
BEGIN
    IF NOT has_schema_privilege('mdgsm_schema_owner', 'identity', 'USAGE') THEN
        RAISE EXCEPTION 'mdgsm_schema_owner requires USAGE on the IdentityAccess schema for fixed SECURITY DEFINER readers';
    END IF;
    IF NOT has_table_privilege('mdgsm_schema_owner', 'identity.product_owner_bindings', 'SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner', 'identity.accounts', 'SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner', 'identity.bootstrap_operations', 'SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner', 'identity.bootstrap_challenges', 'SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner', 'identity.sessions', 'SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner', 'identity.permissions', 'SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner', 'identity.roles', 'SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner', 'identity.account_roles', 'SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner', 'identity.role_permissions', 'SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner', 'identity.account_permission_grants', 'SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner', 'identity.account_permission_grants', 'INSERT')
       OR NOT has_table_privilege('mdgsm_schema_owner', 'identity.account_permission_grants', 'UPDATE')
       OR NOT has_table_privilege('mdgsm_schema_owner', 'identity.owner_offline_recovery_keys', 'SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner', 'identity.owner_offline_recovery_keys', 'INSERT')
       OR NOT has_table_privilege('mdgsm_schema_owner', 'identity.owner_offline_recovery_keys', 'UPDATE')
       OR NOT has_table_privilege('mdgsm_schema_owner', 'identity.owner_support_recovery_requests', 'SELECT')
       OR NOT has_table_privilege('mdgsm_schema_owner', 'identity.owner_support_recovery_requests', 'INSERT')
       OR NOT has_table_privilege('mdgsm_schema_owner', 'identity.owner_support_recovery_requests', 'UPDATE') THEN
        RAISE EXCEPTION 'mdgsm_schema_owner lacks one or more exact SELECT/DML privileges required by Owner readers and grant history';
    END IF;

    IF NOT has_column_privilege('mdgsm_schema_owner', 'identity.accounts', 'updated_at_utc', 'UPDATE')
       OR NOT has_column_privilege('mdgsm_schema_owner', 'identity.product_owner_bindings', 'bound_at_utc', 'UPDATE')
       OR NOT has_column_privilege('mdgsm_schema_owner', 'identity.bootstrap_operations', 'completed_at_utc', 'UPDATE')
       OR NOT has_column_privilege('mdgsm_schema_owner', 'identity.bootstrap_challenges', 'created_at_utc', 'UPDATE')
       OR NOT has_column_privilege('mdgsm_schema_owner', 'identity.sessions', 'last_seen_at_utc', 'UPDATE')
       OR NOT has_column_privilege('mdgsm_schema_owner', 'identity.roles', 'updated_at_utc', 'UPDATE')
       OR NOT has_column_privilege('mdgsm_schema_owner', 'identity.account_roles', 'assignment_reason', 'UPDATE')
       OR NOT has_column_privilege('mdgsm_schema_owner', 'identity.role_permissions', 'permission_id', 'UPDATE')
       OR NOT has_column_privilege('mdgsm_schema_owner', 'identity.permissions', 'display_name', 'UPDATE') THEN
        RAISE EXCEPTION 'mdgsm_schema_owner lacks the minimal column UPDATE grants required by FOR SHARE row locks';
    END IF;
END
$$;

-- Verify the actual Runtime boundary after all grants, not only the SQL intent.
SET ROLE mdgsm_runtime;
DO $$
DECLARE
    object_name text;
BEGIN
    IF NOT has_function_privilege(
        current_user,
        'identity.resolve_initial_owner_binding_evidence(uuid, uuid)',
        'EXECUTE')
       OR NOT has_function_privilege(
        current_user,
        'identity.is_product_owner_account(uuid)',
        'EXECUTE')
       OR NOT has_function_privilege(
        current_user,
        'identity.has_live_product_owner_permission(uuid, uuid, bigint, text)',
        'EXECUTE')
       OR NOT has_function_privilege(current_user, 'identity.has_account_permission(uuid, text)', 'EXECUTE')
       OR NOT has_function_privilege(current_user, 'identity.has_live_account_permission(uuid, uuid, bigint, text)', 'EXECUTE')
       OR NOT has_function_privilege(current_user, 'identity.has_live_account_permission_for_scope(uuid, uuid, bigint, text, text, uuid)', 'EXECUTE')
       OR NOT has_function_privilege(current_user, 'identity.list_live_account_permissions(uuid, uuid, bigint)', 'EXECUTE')
       OR NOT has_function_privilege(current_user, 'identity.is_enabled_account(uuid)', 'EXECUTE')
       OR NOT has_function_privilege(current_user, 'identity.owner_create_account(uuid, uuid, bigint, uuid, text, text, text, smallint, text, text, text)', 'EXECUTE')
       OR NOT has_function_privilege(current_user, 'identity.owner_assign_account_role(uuid, uuid, bigint, uuid, text, text)', 'EXECUTE')
       OR NOT has_function_privilege(current_user, 'identity.owner_set_account_permission_grant(uuid, uuid, bigint, uuid, text, text, text, uuid, text)', 'EXECUTE')
       OR NOT has_function_privilege(current_user, 'identity.owner_revoke_account_permission_grant(uuid, uuid, bigint, uuid, uuid, text)', 'EXECUTE')
       OR NOT has_function_privilege(current_user, 'identity.owner_revoke_account_sessions(uuid, uuid, bigint, uuid, text)', 'EXECUTE')
       OR NOT has_function_privilege(current_user, 'identity.owner_set_account_enabled(uuid, uuid, bigint, uuid, boolean, text)', 'EXECUTE')
       OR NOT has_function_privilege(current_user, 'identity.owner_reset_account_password(uuid, uuid, bigint, uuid, text, smallint, text)', 'EXECUTE')
       OR NOT has_function_privilege(current_user, 'identity.owner_list_accounts(uuid, uuid, bigint)', 'EXECUTE')
       OR NOT has_function_privilege(current_user, 'identity.owner_list_assignable_roles(uuid, uuid, bigint)', 'EXECUTE')
       OR NOT has_function_privilege(current_user, 'identity.owner_list_manageable_permissions(uuid, uuid, bigint)', 'EXECUTE')
       OR NOT has_function_privilege(current_user, 'identity.owner_list_account_permission_grants(uuid, uuid, bigint, uuid)', 'EXECUTE')
       OR NOT has_function_privilege(current_user, 'identity.owner_offline_recovery_key_status(uuid, uuid, bigint)', 'EXECUTE')
       OR NOT has_function_privilege(current_user, 'identity.owner_enroll_offline_recovery_key(uuid, uuid, bigint, bytea)', 'EXECUTE')
       OR NOT has_function_privilege(current_user, 'identity.owner_issue_support_recovery_request(text, uuid, bytea)', 'EXECUTE')
       OR NOT has_function_privilege(current_user, 'identity.owner_recover_password_with_offline_key(text, bytea, text, smallint, text)', 'EXECUTE')
       OR NOT has_function_privilege(current_user, 'identity.owner_recover_password_with_support(text, uuid, uuid, uuid, bytea, text, text, text, smallint, text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'mdgsm_runtime lacks one or more fixed IdentityAccess Owner/permission functions';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM pg_catalog.pg_proc AS function
        WHERE function.oid IN (
            'identity.resolve_initial_owner_binding_evidence(uuid, uuid)'::regprocedure,
            'identity.is_product_owner_account(uuid)'::regprocedure,
            'identity.has_live_product_owner_permission(uuid, uuid, bigint, text)'::regprocedure
        )
          AND pg_catalog.pg_get_userbyid(function.proowner) <> 'mdgsm_schema_owner'
    ) THEN
        RAISE EXCEPTION 'All IdentityAccess Owner reader functions must be owned by mdgsm_schema_owner';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM pg_catalog.pg_proc AS function
        WHERE function.oid IN (
            'identity.has_account_permission(uuid, text)'::regprocedure,
            'identity.has_live_account_permission(uuid, uuid, bigint, text)'::regprocedure,
            'identity.is_enabled_account(uuid)'::regprocedure,
            'identity.has_live_account_permission_for_scope(uuid, uuid, bigint, text, text, uuid)'::regprocedure,
            'identity.list_live_account_permissions(uuid, uuid, bigint)'::regprocedure,
            'identity.owner_create_account(uuid, uuid, bigint, uuid, text, text, text, smallint, text, text, text)'::regprocedure,
            'identity.owner_assign_account_role(uuid, uuid, bigint, uuid, text, text)'::regprocedure,
            'identity.owner_set_account_permission_grant(uuid, uuid, bigint, uuid, text, text, text, uuid, text)'::regprocedure,
            'identity.owner_revoke_account_permission_grant(uuid, uuid, bigint, uuid, uuid, text)'::regprocedure,
            'identity.owner_revoke_account_sessions(uuid, uuid, bigint, uuid, text)'::regprocedure,
            'identity.owner_set_account_enabled(uuid, uuid, bigint, uuid, boolean, text)'::regprocedure,
            'identity.owner_reset_account_password(uuid, uuid, bigint, uuid, text, smallint, text)'::regprocedure,
            'identity.owner_list_accounts(uuid, uuid, bigint)'::regprocedure,
            'identity.owner_list_assignable_roles(uuid, uuid, bigint)'::regprocedure,
            'identity.owner_list_manageable_permissions(uuid, uuid, bigint)'::regprocedure,
            'identity.owner_list_account_permission_grants(uuid, uuid, bigint, uuid)'::regprocedure,
            'identity.owner_offline_recovery_key_status(uuid, uuid, bigint)'::regprocedure,
            'identity.owner_enroll_offline_recovery_key(uuid, uuid, bigint, bytea)'::regprocedure,
            'identity.owner_issue_support_recovery_request(text, uuid, bytea)'::regprocedure,
            'identity.owner_recover_password_with_offline_key(text, bytea, text, smallint, text)'::regprocedure,
            'identity.owner_recover_password_with_support(text, uuid, uuid, uuid, bytea, text, text, text, smallint, text)'::regprocedure
        )
          AND pg_catalog.pg_get_userbyid(function.proowner) <> 'mdgsm_schema_owner'
    ) THEN
        RAISE EXCEPTION 'All IdentityAccess permission, Owner administration and offline recovery functions must be owned by mdgsm_schema_owner';
    END IF;

    FOREACH object_name IN ARRAY ARRAY[
        'identity.product_owner_bindings',
        'identity.bootstrap_operations',
        'identity.bootstrap_challenges',
        'identity.account_permission_grants',
        'identity.owner_offline_recovery_keys',
        'identity.owner_support_recovery_requests'
    ]
    LOOP
        IF has_table_privilege(current_user, object_name, 'SELECT')
           OR has_table_privilege(current_user, object_name, 'INSERT')
           OR has_table_privilege(current_user, object_name, 'UPDATE')
           OR has_table_privilege(current_user, object_name, 'DELETE')
           OR has_table_privilege(current_user, object_name, 'TRUNCATE')
           OR has_table_privilege(current_user, object_name, 'REFERENCES')
           OR has_table_privilege(current_user, object_name, 'TRIGGER') THEN
            RAISE EXCEPTION 'mdgsm_runtime must not have direct table privileges on %', object_name;
        END IF;
    END LOOP;
END
$$;
RESET ROLE;

-- Intentionally absent from the Runtime: direct account/role/permission/grant
-- table mutations, DELETE/TRUNCATE, DDL, table ownership, schema CREATE and
-- sequence grants. Owner mutations are routed through the fixed functions above.
