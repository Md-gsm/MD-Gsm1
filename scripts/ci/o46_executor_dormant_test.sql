\set ON_ERROR_STOP on
\pset pager off

DO $o46$
DECLARE
    v_api oid;
    v_runtime oid;
    v_executor oid;
BEGIN
    IF current_database()<>'mdgsm' OR session_user<>'mdgsm_api_runtime'
       OR current_user<>'mdgsm_api_runtime' THEN
        RAISE EXCEPTION 'Dormant-state proof must connect as the existing API LOGIN';
    END IF;
    SELECT oid INTO v_api FROM pg_catalog.pg_roles WHERE rolname='mdgsm_api_runtime';
    SELECT oid INTO v_runtime FROM pg_catalog.pg_roles WHERE rolname='mdgsm_runtime';
    SELECT oid INTO v_executor FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor';

    IF (SELECT count(*) FROM pg_catalog.pg_auth_members WHERE member=v_api)<>1
       OR NOT EXISTS (
           SELECT 1 FROM pg_catalog.pg_auth_members
           WHERE member=v_api AND roleid=v_runtime
             AND inherit_option AND NOT set_option AND NOT admin_option
       ) THEN RAISE EXCEPTION 'Provision/Install changed the pre-existing API membership graph'; END IF;

    IF pg_catalog.pg_has_role(v_api,v_executor,'SET')
       OR pg_catalog.pg_has_role(v_api,v_executor,'USAGE')
       OR pg_catalog.has_schema_privilege(v_api,'identity_bootstrap','USAGE')
       OR EXISTS (
           SELECT 1 FROM pg_catalog.pg_proc p
           JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
           WHERE n.nspname='identity_bootstrap'
             AND pg_catalog.has_function_privilege(v_api,p.oid,'EXECUTE')
       ) THEN RAISE EXCEPTION 'Executor is not dormant after InstallRoutinePair'; END IF;

    BEGIN
        EXECUTE 'SET ROLE mdgsm_bootstrap_executor';
        RAISE EXCEPTION 'API unexpectedly assumed Executor before ActivateExecutor';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    BEGIN
        EXECUTE $sql$
            SELECT * FROM identity_bootstrap.issue_initial_owner_challenge_v1(
                '00000000-0000-7000-8000-000000000101',
                '00000000-0000-7000-8000-000000000102',
                '00000000-0000-7000-8000-000000000103',
                '00000000-0000-7000-8000-000000000104',
                'S-1-5-21-1-2-3-1001','OWNER_BOOTSTRAP',
                decode(repeat('11',32),'hex'),decode(repeat('22',32),'hex'))
        $sql$;
        RAISE EXCEPTION 'API unexpectedly executed Issue before ActivateExecutor';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    IF current_user<>'mdgsm_api_runtime' OR session_user<>'mdgsm_api_runtime' THEN
        RAISE EXCEPTION 'The dormant-state negative test changed the authenticated database identity';
    END IF;
END
$o46$;

\echo 'PASS: Provision + Install leave Executor NOLOGIN and unreachable; API has only its pre-existing Runtime membership before ActivateExecutor.'
