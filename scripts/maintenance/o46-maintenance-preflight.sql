\set ON_ERROR_STOP on
\pset pager off

DO $o46$
BEGIN
    IF current_setting('server_version_num')::integer < 180000
       OR current_setting('server_version_num')::integer >= 190000 THEN
        RAISE EXCEPTION 'O-46 maintenance requires PostgreSQL 18.x';
    END IF;
    IF current_database() <> 'mdgsm' OR NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r
        WHERE r.rolname=session_user AND r.rolsuper
    ) OR current_user <> session_user THEN
        RAISE EXCEPTION 'O-46 maintenance preflight requires local cluster-superuser identity in database mdgsm';
    END IF;
    IF pg_catalog.to_regclass('identity.bootstrap_challenges') IS NULL OR
       pg_catalog.to_regclass('identity.product_owner_bindings') IS NULL OR
       pg_catalog.to_regclass('identity.bootstrap_operations') IS NULL THEN
        RAISE EXCEPTION 'Migrations 0003 and 0010 are not present';
    END IF;
    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles
        WHERE rolname IN ('mdgsm_identity_bootstrap_fn_owner','mdgsm_bootstrap_executor')
    ) AND (
        SELECT count(*) FROM pg_catalog.pg_roles
        WHERE rolname IN ('mdgsm_identity_bootstrap_fn_owner','mdgsm_bootstrap_executor')
    ) <> 2 THEN
        RAISE EXCEPTION 'Partial O-46 principal state detected';
    END IF;
END
$o46$;

SELECT
    current_database() AS database_name,
    current_setting('server_version') AS postgres_version,
    session_user AS maintenance_session,
    CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner')
         THEN 'present' ELSE 'absent' END AS function_owner_state,
    CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
         THEN 'present' ELSE 'absent' END AS executor_state,
    CASE WHEN EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles member ON member.oid=m.member
        JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
        WHERE member.rolname='mdgsm_api_runtime'
          AND granted.rolname='mdgsm_bootstrap_executor'
          AND NOT m.inherit_option AND m.set_option AND NOT m.admin_option
    ) THEN 'SET-only present' ELSE 'not provisioned' END AS executor_membership_state,
    (SELECT count(*) FROM pg_catalog.pg_proc p
     JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
     WHERE n.nspname='identity_bootstrap') AS routine_count;
