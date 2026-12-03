\set ON_ERROR_STOP on
\pset pager off

DO $$
BEGIN
    IF current_setting('server_version_num')::integer < 180000
       OR current_setting('server_version_num')::integer >= 190000 THEN
        RAISE EXCEPTION 'This disposable proof requires PostgreSQL 18.x';
    END IF;
    IF current_database() <> 'mdgsm' OR session_user <> 'postgres' OR current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Fixture setup must run as postgres in the disposable postgres database';
    END IF;
END
$$;

CREATE ROLE mdgsm_runtime NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
CREATE ROLE mdgsm_api_runtime LOGIN INHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
CREATE ROLE mdgsm_identity_bootstrap_fn_owner NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
CREATE ROLE mdgsm_bootstrap_executor NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;

GRANT mdgsm_runtime TO mdgsm_api_runtime WITH ADMIN FALSE, INHERIT TRUE, SET FALSE;
GRANT mdgsm_bootstrap_executor TO mdgsm_api_runtime WITH ADMIN FALSE, INHERIT FALSE, SET TRUE;

CREATE SCHEMA identity_bootstrap AUTHORIZATION mdgsm_identity_bootstrap_fn_owner;
GRANT USAGE ON SCHEMA identity_bootstrap TO mdgsm_bootstrap_executor;

SET ROLE mdgsm_identity_bootstrap_fn_owner;

CREATE TABLE identity_bootstrap.bootstrap_state_fixture (
    id integer PRIMARY KEY,
    protected_value text NOT NULL
);

CREATE FUNCTION identity_bootstrap.issue_initial_owner_challenge_v1(
    p_installation_id uuid,
    p_setup_operation_id uuid,
    p_challenge_request_id uuid,
    p_challenge_id uuid,
    p_local_sid text,
    p_purpose text,
    p_verifier bytea,
    p_request_fingerprint bytea
)
RETURNS TABLE(outcome text, challenge_id uuid, expires_at_utc timestamptz)
LANGUAGE sql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $function$
    SELECT session_user::text || '|' || current_user::text,
           p_challenge_id,
           pg_catalog.clock_timestamp()
$function$;

CREATE FUNCTION identity_bootstrap.claim_initial_product_owner_v1(
    p_installation_id uuid,
    p_setup_operation_id uuid,
    p_challenge_id uuid,
    p_local_sid text,
    p_purpose text,
    p_raw_challenge bytea,
    p_account_id uuid,
    p_username text,
    p_password_hash text,
    p_display_name text,
    p_email text,
    p_request_fingerprint bytea
)
RETURNS TABLE(outcome text, account_id uuid, receipt_id uuid)
LANGUAGE sql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $function$
    SELECT session_user::text || '|' || current_user::text,
           p_account_id,
           p_setup_operation_id
$function$;

RESET ROLE;

REVOKE ALL ON FUNCTION identity_bootstrap.issue_initial_owner_challenge_v1(
    uuid, uuid, uuid, uuid, text, text, bytea, bytea
) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION identity_bootstrap.issue_initial_owner_challenge_v1(
    uuid, uuid, uuid, uuid, text, text, bytea, bytea
) TO mdgsm_bootstrap_executor;

REVOKE ALL ON FUNCTION identity_bootstrap.claim_initial_product_owner_v1(
    uuid, uuid, uuid, text, text, bytea, uuid, text, text, text, text, bytea
) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION identity_bootstrap.claim_initial_product_owner_v1(
    uuid, uuid, uuid, text, text, bytea, uuid, text, text, text, text, bytea
) TO mdgsm_bootstrap_executor;

DO $$
DECLARE
    v_memberships integer;
    v_schema_acl_valid boolean;
    v_routine_count integer;
    v_bad_routines integer;
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles
        WHERE rolname='mdgsm_api_runtime' AND rolcanlogin AND NOT rolsuper
          AND NOT rolcreatedb AND NOT rolcreaterole AND NOT rolreplication
          AND NOT rolbypassrls AND rolinherit
    ) THEN RAISE EXCEPTION 'API LOGIN attributes are not exact'; END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles
        WHERE rolname='mdgsm_runtime' AND NOT rolcanlogin AND NOT rolsuper
          AND NOT rolcreatedb AND NOT rolcreaterole AND NOT rolreplication
          AND NOT rolbypassrls AND NOT rolinherit
    ) THEN RAISE EXCEPTION 'Runtime group attributes are not exact'; END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles
        WHERE rolname='mdgsm_identity_bootstrap_fn_owner' AND NOT rolcanlogin
          AND NOT rolsuper AND NOT rolcreatedb AND NOT rolcreaterole
          AND NOT rolreplication AND NOT rolbypassrls AND NOT rolinherit
    ) THEN RAISE EXCEPTION 'Function-owner attributes are not exact'; END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles
        WHERE rolname='mdgsm_bootstrap_executor' AND NOT rolcanlogin
          AND NOT rolsuper AND NOT rolcreatedb AND NOT rolcreaterole
          AND NOT rolreplication AND NOT rolbypassrls AND NOT rolinherit
    ) THEN RAISE EXCEPTION 'Executor attributes are not exact'; END IF;

    SELECT count(*) INTO v_memberships
    FROM pg_catalog.pg_auth_members m
    JOIN pg_catalog.pg_roles member ON member.oid=m.member
    WHERE member.rolname='mdgsm_api_runtime';
    IF v_memberships <> 2 THEN RAISE EXCEPTION 'API LOGIN must have exactly two direct memberships'; END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles member ON member.oid=m.member
        JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
        WHERE member.rolname='mdgsm_api_runtime' AND granted.rolname='mdgsm_runtime'
          AND m.inherit_option AND NOT m.set_option AND NOT m.admin_option
    ) THEN RAISE EXCEPTION 'The existing mdgsm_runtime membership changed'; END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles member ON member.oid=m.member
        JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
        WHERE member.rolname='mdgsm_api_runtime' AND granted.rolname='mdgsm_bootstrap_executor'
          AND NOT m.inherit_option AND m.set_option AND NOT m.admin_option
    ) THEN RAISE EXCEPTION 'The O-46 SET-only membership is not exact'; END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles member ON member.oid=m.member
        WHERE member.rolname IN ('mdgsm_bootstrap_executor','mdgsm_identity_bootstrap_fn_owner')
    ) THEN RAISE EXCEPTION 'An O-46 role has an unexpected nested membership'; END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles member ON member.oid=m.member
        JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
        WHERE granted.rolname IN ('mdgsm_bootstrap_executor','mdgsm_identity_bootstrap_fn_owner')
          AND member.rolname <> 'mdgsm_api_runtime'
    ) THEN RAISE EXCEPTION 'An O-46 role has an unexpected member'; END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
        WHERE granted.rolname='mdgsm_api_runtime'
    ) THEN RAISE EXCEPTION 'Another role was granted the API LOGIN'; END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
        WHERE granted.rolname='mdgsm_identity_bootstrap_fn_owner'
    ) THEN RAISE EXCEPTION 'The function-owner role must have no members'; END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles member ON member.oid=m.member
        WHERE member.rolname='mdgsm_runtime'
    ) THEN RAISE EXCEPTION 'mdgsm_runtime has unexpected parent membership'; END IF;

    IF (SELECT count(*) FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles member ON member.oid=m.member
        JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
        WHERE granted.rolname='mdgsm_runtime' AND member.rolname <> 'mdgsm_api_runtime') <> 0
    THEN RAISE EXCEPTION 'mdgsm_runtime has an unexpected member'; END IF;

    IF (SELECT pg_catalog.pg_get_userbyid(nspowner)
        FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap')
       <> 'mdgsm_identity_bootstrap_fn_owner'
    THEN RAISE EXCEPTION 'identity_bootstrap schema owner mismatch'; END IF;

    IF NOT pg_catalog.has_schema_privilege('mdgsm_bootstrap_executor','identity_bootstrap','USAGE')
       OR pg_catalog.has_schema_privilege('mdgsm_bootstrap_executor','identity_bootstrap','CREATE')
       OR pg_catalog.has_schema_privilege('mdgsm_api_runtime','identity_bootstrap','USAGE')
       OR pg_catalog.has_schema_privilege('mdgsm_runtime','identity_bootstrap','USAGE')
       OR NOT pg_catalog.has_schema_privilege('mdgsm_identity_bootstrap_fn_owner','identity_bootstrap','CREATE')
    THEN RAISE EXCEPTION 'The O-46 schema privilege boundary is not exact'; END IF;

    SELECT NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_namespace n
        CROSS JOIN LATERAL pg_catalog.aclexplode(
            COALESCE(n.nspacl, pg_catalog.acldefault('n', n.nspowner))
        ) a
        WHERE n.nspname='identity_bootstrap'
          AND (
            a.grantee=0
            OR (a.grantee <> n.nspowner AND a.grantee <> (SELECT oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor'))
            OR (a.grantee = (SELECT oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                AND (a.privilege_type <> 'USAGE' OR a.is_grantable))
          )
    ) INTO v_schema_acl_valid;
    IF NOT v_schema_acl_valid THEN RAISE EXCEPTION 'identity_bootstrap schema ACL contains an unexpected grant'; END IF;

    SELECT count(*) INTO v_routine_count
    FROM pg_catalog.pg_proc p
    JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname='identity_bootstrap';
    IF v_routine_count <> 2 THEN RAISE EXCEPTION 'Disposable fixture must contain exactly the two fixed O-46 routines'; END IF;

    SELECT count(*) INTO v_bad_routines
    FROM pg_catalog.pg_proc p
    JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname='identity_bootstrap'
      AND (
        pg_catalog.pg_get_userbyid(p.proowner) <> 'mdgsm_identity_bootstrap_fn_owner'
        OR p.provolatile <> 'v'
        OR NOT p.prosecdef
        OR NOT ('search_path=pg_catalog, pg_temp' = ANY(COALESCE(p.proconfig, ARRAY[]::text[])))
        OR pg_catalog.has_function_privilege('mdgsm_api_runtime',p.oid,'EXECUTE')
        OR NOT pg_catalog.has_function_privilege('mdgsm_bootstrap_executor',p.oid,'EXECUTE')
        OR EXISTS (
            SELECT 1
            FROM pg_catalog.aclexplode(COALESCE(p.proacl,pg_catalog.acldefault('f',p.proowner))) a
            WHERE a.grantee=0 AND a.privilege_type='EXECUTE'
        )
      );
    IF v_bad_routines <> 0 THEN RAISE EXCEPTION 'Routine owner, security, configuration or EXECUTE ACL mismatch'; END IF;

    IF pg_catalog.has_table_privilege('mdgsm_bootstrap_executor','identity_bootstrap.bootstrap_state_fixture','SELECT')
       OR pg_catalog.has_table_privilege('mdgsm_bootstrap_executor','identity_bootstrap.bootstrap_state_fixture','INSERT')
       OR pg_catalog.has_table_privilege('mdgsm_bootstrap_executor','identity_bootstrap.bootstrap_state_fixture','UPDATE')
       OR pg_catalog.has_table_privilege('mdgsm_bootstrap_executor','identity_bootstrap.bootstrap_state_fixture','DELETE')
    THEN RAISE EXCEPTION 'Executor has direct table privilege'; END IF;

    IF pg_catalog.has_table_privilege('mdgsm_api_runtime','identity_bootstrap.bootstrap_state_fixture','SELECT')
    THEN RAISE EXCEPTION 'API LOGIN has direct bootstrap table privilege'; END IF;
END
$$;

\echo 'PASS: O-46 disposable authorization fixture uses the exact NOLOGIN roles and SET-only API edge.'
