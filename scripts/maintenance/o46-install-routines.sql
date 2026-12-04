\set ON_ERROR_STOP on
\pset pager off

BEGIN;
DO $o46$
DECLARE
    v_count integer;
    v_api oid;
    v_runtime oid;
    v_executor oid;
    v_fn_owner oid;
    v_schema_owner oid;
    v_memberships integer;
BEGIN
    IF current_setting('server_version_num')::integer < 180000
       OR current_setting('server_version_num')::integer >= 190000 THEN
        RAISE EXCEPTION 'O-46 routine installation requires PostgreSQL 18.x';
    END IF;
    IF current_database() <> 'mdgsm' OR NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r WHERE r.rolname=session_user AND r.rolsuper
    ) OR current_user <> session_user THEN
        RAISE EXCEPTION 'O-46 routine installation requires the local mdgsm cluster-superuser session';
    END IF;
    IF pg_catalog.to_regclass('identity.bootstrap_challenges') IS NULL OR
       pg_catalog.to_regclass('identity.product_owner_bindings') IS NULL OR
       pg_catalog.to_regclass('identity.bootstrap_operations') IS NULL THEN
        RAISE EXCEPTION 'IdentityAccess migrations 0003 and 0010 must be applied before installing O-46 routines';
    END IF;

    IF EXISTS (SELECT 1 FROM identity.product_owner_bindings)
       OR EXISTS (SELECT 1 FROM identity.bootstrap_operations)
       OR EXISTS (SELECT 1 FROM identity.bootstrap_challenges)
       OR EXISTS (SELECT 1 FROM identity.accounts WHERE is_bootstrap_account)
    THEN
        RAISE EXCEPTION 'Install is permitted only before any O-46 Challenge, receipt or Owner state exists';
    END IF;

    SELECT oid INTO v_api FROM pg_catalog.pg_roles WHERE rolname='mdgsm_api_runtime';
    SELECT oid INTO v_runtime FROM pg_catalog.pg_roles WHERE rolname='mdgsm_runtime';
    SELECT oid INTO v_executor FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor';
    SELECT oid INTO v_fn_owner FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner';
    IF v_api IS NULL OR v_runtime IS NULL OR v_executor IS NULL OR v_fn_owner IS NULL THEN
        RAISE EXCEPTION 'All four existing runtime/O-46 principals must be present';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r WHERE r.oid=v_api
          AND r.rolcanlogin AND r.rolinherit AND NOT r.rolsuper
          AND NOT r.rolcreatedb AND NOT r.rolcreaterole
          AND NOT r.rolreplication AND NOT r.rolbypassrls
    ) OR NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r WHERE r.oid=v_runtime
          AND NOT r.rolcanlogin AND NOT r.rolinherit AND NOT r.rolsuper
          AND NOT r.rolcreatedb AND NOT r.rolcreaterole
          AND NOT r.rolreplication AND NOT r.rolbypassrls
    ) OR NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r WHERE r.oid=v_executor
          AND NOT r.rolcanlogin AND NOT r.rolinherit AND NOT r.rolsuper
          AND NOT r.rolcreatedb AND NOT r.rolcreaterole
          AND NOT r.rolreplication AND NOT r.rolbypassrls
    ) OR NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r WHERE r.oid=v_fn_owner
          AND NOT r.rolcanlogin AND NOT r.rolinherit AND NOT r.rolsuper
          AND NOT r.rolcreatedb AND NOT r.rolcreaterole
          AND NOT r.rolreplication AND NOT r.rolbypassrls
    ) THEN
        RAISE EXCEPTION 'Role flags do not match the fixed O-46 deployment contract';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        WHERE m.member=v_api AND m.roleid=v_runtime
          AND m.inherit_option AND NOT m.set_option AND NOT m.admin_option
    ) THEN RAISE EXCEPTION 'The existing API-to-runtime membership is missing or changed'; END IF;

    SELECT count(*) INTO v_memberships
    FROM pg_catalog.pg_auth_members m WHERE m.member=v_api;
    IF v_memberships NOT IN (1,2) THEN
        RAISE EXCEPTION 'API role has unexpected direct membership edges';
    END IF;
    IF v_memberships=2 AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        WHERE m.member=v_api AND m.roleid=v_executor
          AND NOT m.inherit_option AND m.set_option AND NOT m.admin_option
    ) THEN
        RAISE EXCEPTION 'Existing API-to-Executor membership is not the approved SET-only edge';
    END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        WHERE m.member IN (v_executor,v_fn_owner)
           OR m.roleid=v_fn_owner
           OR (m.roleid=v_executor AND m.member<>v_api)
    ) THEN
        RAISE EXCEPTION 'Unexpected nested/third-party O-46 role membership detected';
    END IF;

    SELECT n.nspowner INTO v_schema_owner
    FROM pg_catalog.pg_namespace n WHERE n.nspname='identity_bootstrap';
    IF v_schema_owner IS NULL OR v_schema_owner<>v_fn_owner THEN
        RAISE EXCEPTION 'The isolated identity_bootstrap schema must be owned by the function-owner';
    END IF;

    SELECT count(*) INTO v_count
    FROM pg_catalog.pg_proc p
    JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname='identity_bootstrap';
    IF v_count NOT IN (0,2) THEN
        RAISE EXCEPTION 'Partial or unexpected identity_bootstrap routine set; refusing replacement';
    END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
        WHERE n.nspname='identity_bootstrap' AND c.relkind IN ('r','p','v','m','f','S')
    ) THEN
        RAISE EXCEPTION 'identity_bootstrap must contain no relation, view or sequence objects';
    END IF;

    IF v_count=2 AND (
        SELECT count(*) FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
        WHERE n.nspname='identity_bootstrap'
          AND (
            (p.proname='issue_initial_owner_challenge_v1'
             AND pg_catalog.oidvectortypes(p.proargtypes)='uuid, uuid, uuid, uuid, text, text, bytea, bytea')
            OR
            (p.proname='claim_initial_product_owner_v1'
             AND pg_catalog.oidvectortypes(p.proargtypes)='uuid, uuid, uuid, text, text, bytea, uuid, text, text, text, text, bytea')
          )
    ) <> 2 THEN
        RAISE EXCEPTION 'Existing routine signatures differ from the two fixed O-46 signatures';
    END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_namespace n
        CROSS JOIN LATERAL pg_catalog.aclexplode(
            COALESCE(n.nspacl,pg_catalog.acldefault('n',n.nspowner))
        ) a
        WHERE n.nspname='identity_bootstrap'
          AND (
            a.grantee=0 OR
            (a.grantee<>n.nspowner AND a.grantee<>v_executor) OR
            (a.grantee=v_executor AND (a.privilege_type<>'USAGE' OR a.is_grantable)) OR
            (a.grantee=n.nspowner AND (a.privilege_type NOT IN ('USAGE','CREATE') OR a.is_grantable))
          )
    ) THEN
        RAISE EXCEPTION 'Unexpected identity_bootstrap schema ACL exists before routine installation';
    END IF;
END
$o46$;

-- Install/upgrade the pair and activate only the reviewed, SET-only route in
-- the same transaction. ProvisionPrincipals alone never grants this capability.
SET LOCAL ROLE mdgsm_identity_bootstrap_fn_owner;
\ir ../../database/migrations/0017_identityaccess_o46_bootstrap_routines.sql
RESET ROLE;

REVOKE ALL ON SCHEMA identity_bootstrap
    FROM PUBLIC, mdgsm_api_runtime, mdgsm_runtime, mdgsm_bootstrap_executor;
GRANT USAGE ON SCHEMA identity_bootstrap TO mdgsm_bootstrap_executor;

REVOKE ALL ON FUNCTION identity_bootstrap.issue_initial_owner_challenge_v1(
    uuid, uuid, uuid, uuid, text, text, bytea, bytea
) FROM PUBLIC, mdgsm_api_runtime, mdgsm_runtime, mdgsm_bootstrap_executor;
GRANT EXECUTE ON FUNCTION identity_bootstrap.issue_initial_owner_challenge_v1(
    uuid, uuid, uuid, uuid, text, text, bytea, bytea
) TO mdgsm_bootstrap_executor;

REVOKE ALL ON FUNCTION identity_bootstrap.claim_initial_product_owner_v1(
    uuid, uuid, uuid, text, text, bytea, uuid, text, text, text, text, bytea
) FROM PUBLIC, mdgsm_api_runtime, mdgsm_runtime, mdgsm_bootstrap_executor;
GRANT EXECUTE ON FUNCTION identity_bootstrap.claim_initial_product_owner_v1(
    uuid, uuid, uuid, text, text, bytea, uuid, text, text, text, text, bytea
) TO mdgsm_bootstrap_executor;

DO $o46$
DECLARE
    v_api oid := (SELECT oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_api_runtime');
    v_runtime oid := (SELECT oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_runtime');
    v_executor oid := (SELECT oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor');
    v_fn_owner oid := (SELECT oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner');
    v_memberships integer;
    v_bad integer;
BEGIN
    SELECT count(*) INTO v_memberships FROM pg_catalog.pg_auth_members WHERE member=v_api;
    IF v_memberships=1 THEN
        EXECUTE 'GRANT mdgsm_bootstrap_executor TO mdgsm_api_runtime WITH ADMIN FALSE, INHERIT FALSE, SET TRUE';
    ELSIF v_memberships=2 AND EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members
        WHERE member=v_api AND roleid=v_executor
          AND NOT inherit_option AND set_option AND NOT admin_option
    ) THEN
        NULL;
    ELSE
        RAISE EXCEPTION 'API membership graph changed during routine installation';
    END IF;

    SELECT count(*) INTO v_bad
    FROM pg_catalog.pg_proc p
    JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname='identity_bootstrap'
      AND (
        pg_catalog.pg_get_userbyid(p.proowner)<>'mdgsm_identity_bootstrap_fn_owner'
        OR NOT p.prosecdef OR p.provolatile<>'v'
        OR NOT ('search_path=pg_catalog, pg_temp'=ANY(COALESCE(p.proconfig,ARRAY[]::text[])))
        OR pg_catalog.has_function_privilege(v_api,p.oid,'EXECUTE')
        OR NOT pg_catalog.has_function_privilege(v_executor,p.oid,'EXECUTE')
        OR NOT pg_catalog.has_function_privilege(v_fn_owner,p.oid,'EXECUTE')
        OR EXISTS (
            SELECT 1 FROM pg_catalog.aclexplode(
                COALESCE(p.proacl,pg_catalog.acldefault('f',p.proowner))
            ) a
            WHERE (a.grantee<>p.proowner AND a.grantee<>v_executor)
               OR a.privilege_type<>'EXECUTE'
               OR a.is_grantable
        )
        OR EXISTS (
            SELECT 1 FROM pg_catalog.aclexplode(
                COALESCE(p.proacl,pg_catalog.acldefault('f',p.proowner))
            ) a WHERE a.grantee=0 AND a.privilege_type='EXECUTE'
        )
        OR pg_catalog.oidvectortypes(p.proargtypes) <>
            CASE p.proname
              WHEN 'issue_initial_owner_challenge_v1'
              THEN 'uuid, uuid, uuid, uuid, text, text, bytea, bytea'
              WHEN 'claim_initial_product_owner_v1'
              THEN 'uuid, uuid, uuid, text, text, bytea, uuid, text, text, text, text, bytea'
              ELSE ''
            END
      );
    IF (SELECT count(*) FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
        WHERE n.nspname='identity_bootstrap')<>2 OR v_bad<>0
    THEN RAISE EXCEPTION 'The installed O-46 routine pair failed its atomic metadata/ACL postcondition'; END IF;

    IF NOT pg_catalog.pg_has_role(v_api,v_executor,'SET')
       OR pg_catalog.pg_has_role(v_api,v_executor,'USAGE')
       OR pg_catalog.pg_has_role(v_api,v_runtime,'SET')
       OR NOT pg_catalog.pg_has_role(v_api,v_runtime,'USAGE')
       OR pg_catalog.has_schema_privilege(v_api,'identity_bootstrap','USAGE')
       OR NOT pg_catalog.has_schema_privilege(v_executor,'identity_bootstrap','USAGE')
       OR pg_catalog.has_schema_privilege(v_executor,'identity_bootstrap','CREATE')
       OR pg_catalog.has_schema_privilege(v_executor,'identity','USAGE')
       OR pg_catalog.pg_has_role(v_executor,v_runtime,'USAGE')
    THEN RAISE EXCEPTION 'The effective O-46 role/schema boundary is not exact'; END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        WHERE m.member IN (v_executor,v_fn_owner)
           OR m.roleid=v_fn_owner
           OR (m.roleid=v_executor AND m.member<>v_api)
    ) THEN RAISE EXCEPTION 'Unexpected O-46 membership graph after routine installation'; END IF;

    IF EXISTS (SELECT 1 FROM pg_catalog.pg_class c WHERE c.relowner=v_executor)
       OR EXISTS (SELECT 1 FROM pg_catalog.pg_proc p WHERE p.proowner=v_executor)
       OR EXISTS (SELECT 1 FROM pg_catalog.pg_class c WHERE c.relowner=v_fn_owner)
       OR (SELECT count(*) FROM pg_catalog.pg_proc p
           WHERE p.proowner=v_fn_owner
             AND p.pronamespace=(SELECT oid FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap'))<>2
       OR (SELECT count(*) FROM pg_catalog.pg_namespace n WHERE n.nspowner=v_fn_owner
             AND n.nspname='identity_bootstrap')<>1
       OR EXISTS (SELECT 1 FROM pg_catalog.pg_namespace n
                  WHERE n.nspowner=v_fn_owner AND n.nspname<>'identity_bootstrap')
    THEN RAISE EXCEPTION 'O-46 roles own objects outside the exact isolated schema and two fixed functions'; END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_namespace n
        CROSS JOIN LATERAL pg_catalog.aclexplode(
            COALESCE(n.nspacl,pg_catalog.acldefault('n',n.nspowner))
        ) a
        WHERE n.nspname='identity_bootstrap'
          AND (a.grantee=0 OR
               (a.grantee<>n.nspowner AND a.grantee<>v_executor) OR
               (a.grantee=v_executor AND (a.privilege_type<>'USAGE' OR a.is_grantable)) OR
               (a.grantee=n.nspowner AND (a.privilege_type NOT IN ('USAGE','CREATE') OR a.is_grantable))
          )
    ) THEN RAISE EXCEPTION 'Post-install identity_bootstrap schema ACL is not exact'; END IF;
END
$o46$;

COMMIT;

\echo 'PASS: exactly two fixed SECURITY DEFINER routines installed and exact SET-only API-to-Executor path activated atomically; Executor remains NOLOGIN.'
