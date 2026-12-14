\set ON_ERROR_STOP on
\pset pager off

BEGIN;
DO $o46$
DECLARE
    v_owner_count integer;
    v_active_challenges integer;
    v_live_api_sessions integer;
    v_api oid;
    v_executor oid;
    v_runtime oid;
BEGIN
    IF current_database() <> 'mdgsm' OR NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r
        WHERE r.rolname=session_user AND r.rolsuper
    ) OR current_user <> session_user THEN
        RAISE EXCEPTION 'O-46 finalization requires local mdgsm cluster-superuser identity';
    END IF;

    SELECT oid INTO v_api FROM pg_catalog.pg_roles WHERE rolname='mdgsm_api_runtime';
    SELECT oid INTO v_executor FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor';
    SELECT oid INTO v_runtime FROM pg_catalog.pg_roles WHERE rolname='mdgsm_runtime';

    SELECT count(*) INTO v_owner_count
    FROM identity.product_owner_bindings b
    JOIN identity.bootstrap_operations o
      ON o.installation_id=b.installation_id
     AND o.account_id=b.account_id
     AND o.setup_operation_id=b.setup_operation_id;
    IF v_owner_count <> 1 THEN
        RAISE EXCEPTION 'O-46 executor revocation requires exactly one matching immutable Owner binding and receipt';
    END IF;

    SELECT count(*) INTO v_active_challenges
    FROM identity.bootstrap_challenges c
    WHERE c.revoked_at_utc IS NULL AND c.consumed_at_utc IS NULL;
    IF v_active_challenges <> 0 THEN
        RAISE EXCEPTION 'An unconsumed Challenge remains; refusing to revoke the bootstrap executor path';
    END IF;

    SELECT count(*) INTO v_live_api_sessions
    FROM pg_catalog.pg_stat_activity a
    WHERE a.usename='mdgsm_api_runtime'
      AND a.pid <> pg_catalog.pg_backend_pid();
    IF v_live_api_sessions <> 0 THEN
        RAISE EXCEPTION 'Stop the API service and drain every API connection before executor-membership revocation';
    END IF;

    IF NOT pg_catalog.pg_has_role(v_api,v_executor,'SET')
       OR pg_catalog.pg_has_role(v_api,v_executor,'USAGE')
       OR NOT pg_catalog.pg_has_role(v_api,v_runtime,'USAGE')
       OR pg_catalog.pg_has_role(v_api,v_runtime,'SET')
    THEN RAISE EXCEPTION 'The pre-revocation API membership graph is not exact'; END IF;
END
$o46$;

REVOKE mdgsm_bootstrap_executor FROM mdgsm_api_runtime;
REVOKE EXECUTE ON FUNCTION identity_bootstrap.issue_initial_owner_challenge_v1(
    uuid, uuid, uuid, uuid, text, text, bytea, bytea
) FROM mdgsm_bootstrap_executor;
REVOKE EXECUTE ON FUNCTION identity_bootstrap.claim_initial_product_owner_v1(
    uuid, uuid, uuid, text, text, bytea, uuid, text, text, text, text, bytea
) FROM mdgsm_bootstrap_executor;
REVOKE USAGE ON SCHEMA identity_bootstrap FROM mdgsm_bootstrap_executor;

DO $o46$
DECLARE
    v_api oid := (SELECT oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_api_runtime');
    v_executor oid := (SELECT oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor');
    v_runtime oid := (SELECT oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_runtime');
BEGIN
    IF pg_catalog.pg_has_role(v_api,v_executor,'SET')
       OR pg_catalog.has_schema_privilege(v_executor,'identity_bootstrap','USAGE')
       OR pg_catalog.has_function_privilege(v_executor,
            'identity_bootstrap.issue_initial_owner_challenge_v1(uuid,uuid,uuid,uuid,text,text,bytea,bytea)','EXECUTE')
       OR pg_catalog.has_function_privilege(v_executor,
            'identity_bootstrap.claim_initial_product_owner_v1(uuid,uuid,uuid,text,text,bytea,uuid,text,text,text,text,bytea)','EXECUTE')
    THEN RAISE EXCEPTION 'O-46 executor capability remains after revocation'; END IF;

    IF NOT pg_catalog.pg_has_role(v_api,v_runtime,'USAGE')
       OR pg_catalog.pg_has_role(v_api,v_runtime,'SET')
    THEN RAISE EXCEPTION 'The pre-existing API-to-runtime membership was unexpectedly changed'; END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        WHERE m.member IN (v_executor)
           OR m.roleid IN (v_executor)
    ) THEN RAISE EXCEPTION 'Executor membership edges remain after revocation'; END IF;
END
$o46$;
COMMIT;

\echo 'PASS: Owner binding and receipt reconciled; API drained; SET-only membership, schema USAGE and routine EXECUTE revoked.'
