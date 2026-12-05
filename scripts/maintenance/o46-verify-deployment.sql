\set ON_ERROR_STOP on
\pset pager off

DO $o46$
DECLARE
    v_executor oid;
    v_fn_owner oid;
    v_api oid;
    v_runtime oid;
    v_routine_count integer;
    v_bad boolean;
BEGIN
    IF current_database() <> 'mdgsm' OR NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r WHERE r.rolname=session_user AND r.rolsuper
    ) OR current_user <> session_user THEN
        RAISE EXCEPTION 'O-46 deployment verification requires local mdgsm cluster-superuser identity';
    END IF;

    SELECT oid INTO v_executor FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor';
    SELECT oid INTO v_fn_owner FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner';
    SELECT oid INTO v_api FROM pg_catalog.pg_roles WHERE rolname='mdgsm_api_runtime';
    SELECT oid INTO v_runtime FROM pg_catalog.pg_roles WHERE rolname='mdgsm_runtime';

    IF v_executor IS NULL OR v_fn_owner IS NULL OR v_api IS NULL OR v_runtime IS NULL THEN
        RAISE EXCEPTION 'One or more fixed O-46 or runtime principals are absent';
    END IF;

    SELECT count(*) INTO v_routine_count
    FROM pg_catalog.pg_proc p
    JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname='identity_bootstrap';

    IF v_routine_count <> 2 OR EXISTS (
        SELECT 1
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
          )
    ) THEN RAISE EXCEPTION 'Installed routine pair/signatures/owner/ACL/search_path are not exact'; END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        WHERE m.member=v_api AND m.roleid=v_runtime
          AND m.inherit_option AND NOT m.set_option AND NOT m.admin_option
    ) OR NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        WHERE m.member=v_api AND m.roleid=v_executor
          AND NOT m.inherit_option AND m.set_option AND NOT m.admin_option
    ) OR (SELECT count(*) FROM pg_catalog.pg_auth_members WHERE member=v_api)<>2 THEN
        RAISE EXCEPTION 'API membership edges are not exactly Runtime INHERIT and Executor SET-only';
    END IF;

    IF pg_catalog.has_schema_privilege(v_api,'identity_bootstrap','USAGE')
       OR NOT pg_catalog.has_schema_privilege(v_executor,'identity_bootstrap','USAGE')
       OR pg_catalog.has_schema_privilege(v_executor,'identity','USAGE')
       OR pg_catalog.pg_has_role(v_executor,v_runtime,'USAGE')
       OR pg_catalog.has_schema_privilege(v_executor,'identity_bootstrap','CREATE')
       OR pg_catalog.has_table_privilege(v_executor,'identity.bootstrap_challenges','SELECT')
       OR pg_catalog.has_any_column_privilege(v_executor,'identity.bootstrap_challenges','SELECT')
       OR pg_catalog.has_table_privilege(v_executor,'identity.accounts','INSERT')
       OR pg_catalog.has_any_column_privilege(v_executor,'identity.accounts','INSERT')
       OR pg_catalog.has_table_privilege(v_executor,'identity.security_audit_events','INSERT')
       OR pg_catalog.has_any_column_privilege(v_executor,'identity.security_audit_events','INSERT')
    THEN RAISE EXCEPTION 'Executor/API effective privilege boundary is not exact'; END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_namespace n
        CROSS JOIN LATERAL pg_catalog.aclexplode(
            COALESCE(n.nspacl,pg_catalog.acldefault('n',n.nspowner))
        ) a
        WHERE n.nspname='identity_bootstrap'
          AND (
            a.grantee=0
            OR (a.grantee<>n.nspowner AND a.grantee<>v_executor)
            OR (a.grantee=v_executor AND (a.privilege_type<>'USAGE' OR a.is_grantable))
          )
    ) THEN RAISE EXCEPTION 'identity_bootstrap schema ACL has unexpected grants'; END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        WHERE m.member IN (v_executor,v_fn_owner)
           OR m.roleid=v_fn_owner
           OR (m.roleid=v_executor AND m.member<>v_api)
    ) THEN RAISE EXCEPTION 'O-46 roles have unexpected membership edges'; END IF;

    IF NOT EXISTS (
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

    IF (SELECT nspowner FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap')<>v_fn_owner
       OR (SELECT count(*) FROM pg_catalog.pg_namespace WHERE nspowner=v_fn_owner AND nspname='identity_bootstrap')<>1
       OR EXISTS (SELECT 1 FROM pg_catalog.pg_namespace WHERE nspowner=v_fn_owner AND nspname<>'identity_bootstrap')
       OR EXISTS (SELECT 1 FROM pg_catalog.pg_class WHERE relowner IN (v_executor,v_fn_owner))
       OR EXISTS (SELECT 1 FROM pg_catalog.pg_proc WHERE proowner=v_executor)
       OR (SELECT count(*) FROM pg_catalog.pg_proc
           WHERE proowner=v_fn_owner AND pronamespace=(SELECT oid FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap'))<>2
    THEN RAISE EXCEPTION 'O-46 principals do not own exactly the isolated schema and two fixed functions'; END IF;

    IF EXISTS (
        SELECT 1
        FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
        WHERE n.nspname='identity' AND c.relkind IN ('r','p','v','m','f')
          AND (pg_catalog.has_table_privilege(v_executor,c.oid,'SELECT')
            OR pg_catalog.has_table_privilege(v_executor,c.oid,'INSERT')
            OR pg_catalog.has_table_privilege(v_executor,c.oid,'UPDATE')
            OR pg_catalog.has_table_privilege(v_executor,c.oid,'DELETE')
            OR pg_catalog.has_table_privilege(v_executor,c.oid,'REFERENCES')
            OR pg_catalog.has_table_privilege(v_executor,c.oid,'TRIGGER')
            OR pg_catalog.has_any_column_privilege(v_executor,c.oid,'SELECT')
            OR pg_catalog.has_any_column_privilege(v_executor,c.oid,'INSERT')
            OR pg_catalog.has_any_column_privilege(v_executor,c.oid,'UPDATE')
            OR pg_catalog.has_any_column_privilege(v_executor,c.oid,'REFERENCES'))
    ) OR EXISTS (
        SELECT 1
        FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
        WHERE n.nspname='identity' AND c.relkind='S'
          AND (pg_catalog.has_sequence_privilege(v_executor,c.oid,'USAGE')
            OR pg_catalog.has_sequence_privilege(v_executor,c.oid,'SELECT')
            OR pg_catalog.has_sequence_privilege(v_executor,c.oid,'UPDATE'))
    ) THEN RAISE EXCEPTION 'Executor has an effective direct or inherited IdentityAccess object privilege'; END IF;

    SELECT EXISTS (
        SELECT 1 FROM pg_catalog.pg_default_acl d
        WHERE d.defaclrole IN (v_executor,v_fn_owner)
          AND (d.defaclnamespace=0 OR d.defaclnamespace=(
              SELECT oid FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap'))
    ) INTO v_bad;
    IF v_bad THEN RAISE EXCEPTION 'O-46 principal has unexpected default privileges'; END IF;
END
$o46$;

\echo 'PASS: O-46 deployment verified; no PUBLIC/API direct EXECUTE, no table access, only the approved SET-only membership.'
