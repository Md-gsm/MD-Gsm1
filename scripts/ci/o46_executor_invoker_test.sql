\set ON_ERROR_STOP on
\pset pager off

DO $$
BEGIN
    IF session_user <> 'mdgsm_api_runtime' OR current_user <> 'mdgsm_api_runtime' THEN
        RAISE EXCEPTION 'The test connection did not authenticate as mdgsm_api_runtime';
    END IF;
    IF NOT pg_catalog.pg_has_role(session_user,'mdgsm_bootstrap_executor','SET') THEN
        RAISE EXCEPTION 'API LOGIN lacks the explicitly approved SET capability';
    END IF;
    IF pg_catalog.pg_has_role(session_user,'mdgsm_bootstrap_executor','USAGE') THEN
        RAISE EXCEPTION 'Executor privileges are inherited before the role switch';
    END IF;
    IF pg_catalog.has_schema_privilege(session_user,'identity_bootstrap','USAGE') THEN
        RAISE EXCEPTION 'API LOGIN has direct schema USAGE';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
        WHERE n.nspname='identity_bootstrap'
          AND p.proname='issue_initial_owner_challenge_v1'
          AND pg_catalog.has_function_privilege(session_user,p.oid,'EXECUTE')
    ) THEN
        RAISE EXCEPTION 'API LOGIN has direct routine EXECUTE';
    END IF;

    BEGIN
        PERFORM * FROM identity_bootstrap.issue_initial_owner_challenge_v1(
            '00000000-0000-7000-8000-000000000001',
            '00000000-0000-7000-8000-000000000002',
            '00000000-0000-7000-8000-000000000003',
            '00000000-0000-7000-8000-000000000004',
            'S-1-5-21-1-2-3-1001','OWNER_BOOTSTRAP',decode('01','hex'),decode('02','hex'));
        RAISE EXCEPTION 'API LOGIN unexpectedly invoked Issue without SET LOCAL ROLE';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END
$$;

BEGIN;
SET LOCAL ROLE mdgsm_bootstrap_executor;
DO $$
DECLARE
    v_issue record;
    v_claim record;
BEGIN
    IF session_user <> 'mdgsm_api_runtime' OR current_user <> 'mdgsm_bootstrap_executor' THEN
        RAISE EXCEPTION 'SET LOCAL ROLE did not preserve session_user and set the exact current_user';
    END IF;
    IF NOT pg_catalog.has_schema_privilege(current_user,'identity_bootstrap','USAGE')
       OR pg_catalog.has_schema_privilege(current_user,'identity_bootstrap','CREATE')
    THEN RAISE EXCEPTION 'Executor schema rights are not USAGE-only'; END IF;
    IF pg_catalog.has_table_privilege(current_user,'identity_bootstrap.bootstrap_state_fixture','SELECT')
       OR pg_catalog.has_table_privilege(current_user,'identity_bootstrap.bootstrap_state_fixture','INSERT')
       OR pg_catalog.has_table_privilege(current_user,'identity_bootstrap.bootstrap_state_fixture','UPDATE')
       OR pg_catalog.has_table_privilege(current_user,'identity_bootstrap.bootstrap_state_fixture','DELETE')
    THEN RAISE EXCEPTION 'Executor has direct table access'; END IF;

    SELECT * INTO v_issue
    FROM identity_bootstrap.issue_initial_owner_challenge_v1(
        '00000000-0000-7000-8000-000000000001',
        '00000000-0000-7000-8000-000000000002',
        '00000000-0000-7000-8000-000000000003',
        '00000000-0000-7000-8000-000000000004',
        'S-1-5-21-1-2-3-1001','OWNER_BOOTSTRAP',decode('01','hex'),decode('02','hex'));
    IF v_issue.outcome <> 'mdgsm_api_runtime|mdgsm_identity_bootstrap_fn_owner' THEN
        RAISE EXCEPTION 'SECURITY DEFINER Issue did not execute under the exact function-owner';
    END IF;

    SELECT * INTO v_claim
    FROM identity_bootstrap.claim_initial_product_owner_v1(
        '00000000-0000-7000-8000-000000000001',
        '00000000-0000-7000-8000-000000000002',
        '00000000-0000-7000-8000-000000000004',
        'S-1-5-21-1-2-3-1001','OWNER_BOOTSTRAP',decode('01','hex'),
        '00000000-0000-7000-8000-000000000005',
        'owner','fixture-hash','Owner','owner@example.invalid',decode('03','hex'));
    IF v_claim.outcome <> 'mdgsm_api_runtime|mdgsm_identity_bootstrap_fn_owner' THEN
        RAISE EXCEPTION 'SECURITY DEFINER Claim did not execute under the exact function-owner';
    END IF;
END
$$;
COMMIT;

DO $$
BEGIN
    IF session_user <> 'mdgsm_api_runtime' OR current_user <> 'mdgsm_api_runtime' THEN
        RAISE EXCEPTION 'COMMIT did not restore the authenticated API identity';
    END IF;
END
$$;

BEGIN;
SET LOCAL ROLE mdgsm_bootstrap_executor;
DO $$
BEGIN
    IF current_user <> 'mdgsm_bootstrap_executor' THEN RAISE EXCEPTION 'Rollback precondition failed'; END IF;
END
$$;
ROLLBACK;

DO $$
BEGIN
    IF session_user <> 'mdgsm_api_runtime' OR current_user <> 'mdgsm_api_runtime' THEN
        RAISE EXCEPTION 'ROLLBACK did not restore the authenticated API identity';
    END IF;
END
$$;

DO $$
BEGIN
    BEGIN
        EXECUTE 'SET ROLE mdgsm_runtime';
        RAISE EXCEPTION 'API LOGIN unexpectedly SET ROLE mdgsm_runtime';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    BEGIN
        EXECUTE 'SET ROLE mdgsm_identity_bootstrap_fn_owner';
        RAISE EXCEPTION 'API LOGIN unexpectedly SET ROLE function-owner';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END
$$;

\echo 'PASS: disposable invoker semantics, SECURITY DEFINER identity, non-inherited membership and transaction-local reset verified.'
\echo 'LIMIT: fixture does not test production routines, actual Named Pipe provenance, CNG/TPM, durable Journal, or target-cluster ACLs.'
