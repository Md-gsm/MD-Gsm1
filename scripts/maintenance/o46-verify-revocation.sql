\set ON_ERROR_STOP on
\pset pager off

DO $o46$
DECLARE
    v_api oid;
    v_runtime oid;
    v_executor oid;
    v_fn_owner oid;
    v_binding_count integer;
    v_receipt_count integer;
    v_live_api_sessions integer;
BEGIN
    IF current_database() <> 'mdgsm' OR NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r
        WHERE r.rolname=session_user AND r.rolsuper
    ) OR current_user <> session_user THEN
        RAISE EXCEPTION 'O-46 revocation verification requires local mdgsm cluster-superuser identity';
    END IF;

    SELECT oid INTO v_api FROM pg_catalog.pg_roles WHERE rolname='mdgsm_api_runtime';
    SELECT oid INTO v_runtime FROM pg_catalog.pg_roles WHERE rolname='mdgsm_runtime';
    SELECT oid INTO v_executor FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor';
    SELECT oid INTO v_fn_owner FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner';
    IF v_api IS NULL OR v_runtime IS NULL OR v_executor IS NULL OR v_fn_owner IS NULL THEN
        RAISE EXCEPTION 'The fixed runtime/O-46 principals are incomplete';
    END IF;

    SELECT count(*) INTO v_binding_count
    FROM identity.product_owner_bindings b
    JOIN identity.accounts a ON a.account_id=b.account_id AND a.is_bootstrap_account;
    SELECT count(*) INTO v_receipt_count
    FROM identity.bootstrap_operations o
    JOIN identity.product_owner_bindings b
      ON b.installation_id=o.installation_id
     AND b.account_id=o.account_id
     AND b.setup_operation_id=o.setup_operation_id;
    IF v_binding_count<>1 OR v_receipt_count<>1 THEN
        RAISE EXCEPTION 'The immutable Owner binding and receipt do not reconcile to exactly one claim';
    END IF;

    SELECT count(*) INTO v_live_api_sessions
    FROM pg_catalog.pg_stat_activity
    WHERE usename='mdgsm_api_runtime' AND pid<>pg_catalog.pg_backend_pid();
    IF v_live_api_sessions<>0 THEN
        RAISE EXCEPTION 'API database sessions remain after executor revocation';
    END IF;

    IF pg_catalog.pg_has_role(v_api,v_executor,'SET')
       OR pg_catalog.pg_has_role(v_api,v_executor,'USAGE')
       OR pg_catalog.has_schema_privilege(v_executor,'identity_bootstrap','USAGE')
       OR pg_catalog.has_function_privilege(v_executor,
           'identity_bootstrap.issue_initial_owner_challenge_v1(uuid,uuid,uuid,uuid,text,text,bytea,bytea)','EXECUTE')
       OR pg_catalog.has_function_privilege(v_executor,
           'identity_bootstrap.claim_initial_product_owner_v1(uuid,uuid,uuid,text,text,bytea,uuid,text,text,text,text,bytea)','EXECUTE')
    THEN RAISE EXCEPTION 'Executor retains a membership, schema or routine capability'; END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        WHERE m.member=v_executor OR m.roleid=v_executor
           OR m.member=v_fn_owner OR m.roleid=v_fn_owner
    ) THEN RAISE EXCEPTION 'Executor or function-owner membership edges remain'; END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        WHERE m.member=v_api AND m.roleid=v_runtime
          AND m.inherit_option AND NOT m.set_option AND NOT m.admin_option
    ) OR (SELECT count(*) FROM pg_catalog.pg_auth_members WHERE member=v_api)<>1 THEN
        RAISE EXCEPTION 'The existing API-to-runtime membership is not preserved exactly';
    END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
        CROSS JOIN LATERAL pg_catalog.aclexplode(
            COALESCE(p.proacl,pg_catalog.acldefault('f',p.proowner))
        ) a
        WHERE n.nspname='identity_bootstrap'
          AND (a.grantee=0 OR a.grantee=v_api OR a.grantee=v_runtime OR
               (a.grantee=v_executor AND a.privilege_type='EXECUTE'))
    ) THEN RAISE EXCEPTION 'PUBLIC/API/runtime/Executor routine ACL residue remains'; END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_namespace n
        CROSS JOIN LATERAL pg_catalog.aclexplode(
            COALESCE(n.nspacl,pg_catalog.acldefault('n',n.nspowner))
        ) a
        WHERE n.nspname='identity_bootstrap'
          AND (a.grantee=0 OR a.grantee=v_api OR a.grantee=v_runtime OR a.grantee=v_executor)
    ) THEN RAISE EXCEPTION 'PUBLIC/API/runtime/Executor schema ACL residue remains'; END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
        WHERE n.nspname='identity_bootstrap'
          AND p.proname='issue_initial_owner_challenge_v1'
          AND pg_catalog.pg_get_userbyid(p.proowner)='mdgsm_identity_bootstrap_fn_owner'
          AND p.prosecdef
    ) OR NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
        WHERE n.nspname='identity_bootstrap'
          AND p.proname='claim_initial_product_owner_v1'
          AND pg_catalog.pg_get_userbyid(p.proowner)='mdgsm_identity_bootstrap_fn_owner'
          AND p.prosecdef
    ) THEN RAISE EXCEPTION 'The fixed routine pair is not retained under the function-owner'; END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
        WHERE c.relowner=v_executor
    ) OR EXISTS (
        SELECT 1 FROM pg_catalog.pg_proc p
        WHERE p.proowner=v_executor
    ) THEN RAISE EXCEPTION 'Executor owns a database object after revocation'; END IF;
END
$o46$;

\echo 'PASS: O-46 revocation independently verified; owner state retained, executor unreachable, original runtime edge preserved.'
