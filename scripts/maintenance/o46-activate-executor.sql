\set ON_ERROR_STOP on
\pset pager off

BEGIN;
DO $o46$
DECLARE
    v_api oid;
    v_runtime oid;
    v_executor oid;
    v_fn_owner oid;
    v_memberships integer;
    v_live_api_sessions integer;
    v_routines integer;
    v_bad integer;
BEGIN
    IF current_setting('server_version_num')::integer < 180000
       OR current_setting('server_version_num')::integer >= 190000 THEN
        RAISE EXCEPTION 'O-46 Executor activation requires PostgreSQL 18.x';
    END IF;
    IF current_database()<>'mdgsm' OR NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r
        WHERE r.rolname=session_user AND r.rolsuper
    ) OR current_user<>session_user THEN
        RAISE EXCEPTION 'O-46 activation requires the local mdgsm cluster-superuser Maintenance session';
    END IF;

    SELECT oid INTO v_api FROM pg_catalog.pg_roles WHERE rolname='mdgsm_api_runtime';
    SELECT oid INTO v_runtime FROM pg_catalog.pg_roles WHERE rolname='mdgsm_runtime';
    SELECT oid INTO v_executor FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor';
    SELECT oid INTO v_fn_owner FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner';
    IF v_api IS NULL OR v_runtime IS NULL OR v_executor IS NULL OR v_fn_owner IS NULL THEN
        RAISE EXCEPTION 'O-46 activation requires both existing runtime and both approved O-46 principals';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r
        JOIN pg_catalog.pg_authid a ON a.oid=r.oid
        WHERE r.oid=v_api AND r.rolcanlogin AND r.rolinherit
          AND NOT r.rolsuper AND NOT r.rolcreatedb AND NOT r.rolcreaterole
          AND NOT r.rolreplication AND NOT r.rolbypassrls
    ) OR NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r
        JOIN pg_catalog.pg_authid a ON a.oid=r.oid
        WHERE r.oid=v_executor AND NOT r.rolcanlogin AND NOT r.rolinherit
          AND NOT r.rolsuper AND NOT r.rolcreatedb AND NOT r.rolcreaterole
          AND NOT r.rolreplication AND NOT r.rolbypassrls
          AND a.rolpassword IS NULL AND a.rolvaliduntil IS NULL
    ) OR NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r
        JOIN pg_catalog.pg_authid a ON a.oid=r.oid
        WHERE r.oid=v_fn_owner AND NOT r.rolcanlogin AND NOT r.rolinherit
          AND NOT r.rolsuper AND NOT r.rolcreatedb AND NOT r.rolcreaterole
          AND NOT r.rolreplication AND NOT r.rolbypassrls
          AND a.rolpassword IS NULL AND a.rolvaliduntil IS NULL
    ) THEN RAISE EXCEPTION 'O-46 role flags or secret-free NOLOGIN state are not exact'; END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        WHERE m.member=v_api AND m.roleid=v_runtime
          AND m.inherit_option AND NOT m.set_option AND NOT m.admin_option
    ) THEN RAISE EXCEPTION 'The pre-existing API-to-runtime membership is missing or changed'; END IF;

    SELECT count(*) INTO v_memberships FROM pg_catalog.pg_auth_members WHERE member=v_api;
    IF v_memberships NOT IN (1,2) THEN RAISE EXCEPTION 'API has unexpected direct membership edges'; END IF;
    IF v_memberships=2 AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        WHERE m.member=v_api AND m.roleid=v_executor
          AND NOT m.inherit_option AND m.set_option AND NOT m.admin_option
    ) THEN RAISE EXCEPTION 'Existing API-to-Executor membership differs from the exact approved SET-only edge'; END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        WHERE m.member IN (v_executor,v_fn_owner)
           OR m.roleid=v_fn_owner
           OR (m.roleid=v_executor AND m.member<>v_api)
    ) THEN RAISE EXCEPTION 'Unexpected O-46 or third-party membership edge exists'; END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_namespace n
        WHERE n.nspname='identity_bootstrap' AND n.nspowner=v_fn_owner
    ) OR NOT pg_catalog.has_schema_privilege(v_executor,'identity_bootstrap','USAGE')
       OR pg_catalog.has_schema_privilege(v_executor,'identity_bootstrap','CREATE')
       OR pg_catalog.has_schema_privilege(v_executor,'identity','USAGE')
       OR pg_catalog.pg_has_role(v_executor,v_runtime,'USAGE')
    THEN RAISE EXCEPTION 'Executor isolated schema boundary is not exact'; END IF;

    SELECT count(*) INTO v_routines
    FROM pg_catalog.pg_proc p
    JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname='identity_bootstrap';
    IF v_routines<>2 THEN RAISE EXCEPTION 'Exactly two fixed O-46 routines must be installed before activation'; END IF;

    SELECT count(*) INTO v_bad
    FROM pg_catalog.pg_proc p
    JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname='identity_bootstrap'
      AND (
        pg_catalog.pg_get_userbyid(p.proowner)<>'mdgsm_identity_bootstrap_fn_owner'
        OR NOT p.prosecdef OR p.provolatile<>'v'
        OR NOT ('search_path=pg_catalog, pg_temp'=ANY(COALESCE(p.proconfig,ARRAY[]::text[])))
        OR NOT pg_catalog.has_function_privilege(v_executor,p.oid,'EXECUTE')
        OR pg_catalog.has_function_privilege(v_api,p.oid,'EXECUTE')
        OR EXISTS (
            SELECT 1 FROM pg_catalog.aclexplode(
                COALESCE(p.proacl,pg_catalog.acldefault('f',p.proowner))
            ) a
            WHERE (a.grantee<>p.proowner AND a.grantee<>v_executor)
               OR a.privilege_type<>'EXECUTE' OR a.is_grantable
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
    IF v_bad<>0 THEN RAISE EXCEPTION 'Routine metadata, signatures or EXECUTE ACLs are not exact'; END IF;

    SELECT count(*) INTO v_live_api_sessions
    FROM pg_catalog.pg_stat_activity
    WHERE usename='mdgsm_api_runtime' AND pid<>pg_catalog.pg_backend_pid();
    IF v_live_api_sessions<>0 THEN
        RAISE EXCEPTION 'Stop the API service and drain every API database connection before ActivateExecutor';
    END IF;

    IF EXISTS (SELECT 1 FROM identity.product_owner_bindings)
       OR EXISTS (SELECT 1 FROM identity.bootstrap_operations)
       OR EXISTS (SELECT 1 FROM identity.accounts WHERE is_bootstrap_account)
    THEN RAISE EXCEPTION 'Activation is only valid before the first Owner claim; post-claim activation is forbidden'; END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
        WHERE n.nspname='identity' AND c.relkind IN ('r','p','v','m','f')
          AND (pg_catalog.has_table_privilege(v_executor,c.oid,'SELECT')
            OR pg_catalog.has_table_privilege(v_executor,c.oid,'INSERT')
            OR pg_catalog.has_table_privilege(v_executor,c.oid,'UPDATE')
            OR pg_catalog.has_table_privilege(v_executor,c.oid,'DELETE')
            OR pg_catalog.has_any_column_privilege(v_executor,c.oid,'SELECT')
            OR pg_catalog.has_any_column_privilege(v_executor,c.oid,'INSERT')
            OR pg_catalog.has_any_column_privilege(v_executor,c.oid,'UPDATE'))
    ) OR EXISTS (
        SELECT 1 FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
        WHERE n.nspname='identity' AND c.relkind='S'
          AND (pg_catalog.has_sequence_privilege(v_executor,c.oid,'USAGE')
            OR pg_catalog.has_sequence_privilege(v_executor,c.oid,'SELECT')
            OR pg_catalog.has_sequence_privilege(v_executor,c.oid,'UPDATE'))
    ) THEN RAISE EXCEPTION 'Executor has direct IdentityAccess table/column/sequence privileges'; END IF;
END
$o46$;

-- This is the single Owner-approved activation edge. It is not created by
-- Provision, Install, DbMigrator, API startup or the Named Pipe handler.
DO $o46$
BEGIN
    IF (SELECT count(*) FROM pg_catalog.pg_auth_members
        WHERE member=(SELECT oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_api_runtime'))=1 THEN
        EXECUTE 'GRANT mdgsm_bootstrap_executor TO mdgsm_api_runtime WITH ADMIN FALSE, INHERIT FALSE, SET TRUE';
    END IF;
END
$o46$;

DO $o46$
DECLARE
    v_api oid := (SELECT oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_api_runtime');
    v_runtime oid := (SELECT oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_runtime');
    v_executor oid := (SELECT oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor');
BEGIN
    IF (SELECT count(*) FROM pg_catalog.pg_auth_members WHERE member=v_api)<>2
       OR NOT EXISTS (
           SELECT 1 FROM pg_catalog.pg_auth_members
           WHERE member=v_api AND roleid=v_executor
             AND NOT inherit_option AND set_option AND NOT admin_option
       )
       OR NOT pg_catalog.pg_has_role(v_api,v_executor,'SET')
       OR pg_catalog.pg_has_role(v_api,v_executor,'USAGE')
       OR NOT pg_catalog.pg_has_role(v_api,v_runtime,'USAGE')
       OR pg_catalog.pg_has_role(v_api,v_runtime,'SET')
       OR pg_catalog.has_schema_privilege(v_api,'identity_bootstrap','USAGE')
    THEN RAISE EXCEPTION 'The API-to-Executor SET-only activation edge or unchanged runtime edge failed postcondition'; END IF;
END
$o46$;

COMMIT;

\echo 'PASS: separately authorized O-46 SET-only API-to-Executor capability activated; Executor remains NOLOGIN and non-inheriting.'
