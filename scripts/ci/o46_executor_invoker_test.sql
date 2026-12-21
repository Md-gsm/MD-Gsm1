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
    IF pg_catalog.has_schema_privilege('mdgsm_bootstrap_executor','identity','USAGE')
       OR pg_catalog.pg_has_role('mdgsm_bootstrap_executor','mdgsm_runtime','USAGE') THEN
        RAISE EXCEPTION 'Executor can reach the ordinary IdentityAccess runtime data';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
        WHERE n.nspname='identity_bootstrap'
          AND pg_catalog.has_function_privilege(session_user,p.oid,'EXECUTE')
    ) THEN
        RAISE EXCEPTION 'API LOGIN has direct routine EXECUTE';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
        CROSS JOIN LATERAL pg_catalog.aclexplode(
            COALESCE(p.proacl,pg_catalog.acldefault('f',p.proowner))
        ) a
        WHERE n.nspname='identity_bootstrap'
          AND a.grantee=0 AND a.privilege_type='EXECUTE'
    ) THEN
        RAISE EXCEPTION 'PUBLIC has routine EXECUTE';
    END IF;

    BEGIN
        PERFORM * FROM identity_bootstrap.issue_initial_owner_challenge_v1(
            '00000000-0000-7000-8000-000000000101',
            '00000000-0000-7000-8000-000000000102',
            '00000000-0000-7000-8000-000000000103',
            '00000000-0000-7000-8000-000000000104',
            'S-1-5-21-1-2-3-1001','OWNER_BOOTSTRAP',decode(repeat('11',32),'hex'),decode(repeat('22',32),'hex'));
        RAISE EXCEPTION 'API LOGIN unexpectedly invoked Issue without SET LOCAL ROLE';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END
$$;

-- Prove that a real Issue executes under the function owner, and that rollback
-- removes its write. The administrative post-check in the shell script proves
-- the absence of this Challenge after the ROLLBACK.
BEGIN;
SET LOCAL ROLE mdgsm_bootstrap_executor;
DO $o46$
DECLARE
    v_issue record;
    v_verifier bytea := pg_catalog.decode(pg_catalog.repeat('11',32),'hex');
    v_fp bytea;
    v_installation uuid := '00000000-0000-7000-8000-000000000101';
    v_setup uuid := '00000000-0000-7000-8000-000000000102';
    v_request uuid := '00000000-0000-7000-8000-000000000103';
    v_challenge uuid := '00000000-0000-7000-8000-000000000104';
    v_sid text := 'S-1-5-21-1-2-3-1001';
    v_purpose text := 'OWNER_BOOTSTRAP';
    v_contract text := 'O46-OWNER-BOOTSTRAP-V2';
BEGIN
    IF session_user <> 'mdgsm_api_runtime' OR current_user <> 'mdgsm_bootstrap_executor' THEN
        RAISE EXCEPTION 'SET LOCAL ROLE did not preserve session_user and set current_user';
    END IF;
    IF NOT pg_catalog.has_schema_privilege(current_user,'identity_bootstrap','USAGE')
       OR pg_catalog.has_schema_privilege(current_user,'identity_bootstrap','CREATE')
       OR pg_catalog.has_schema_privilege(current_user,'identity','USAGE')
       OR pg_catalog.pg_has_role(current_user,'mdgsm_runtime','USAGE')
    THEN RAISE EXCEPTION 'Executor schema/role boundary is not exact'; END IF;

    v_fp := pg_catalog.sha256(
        pg_catalog.convert_to('MDGSM-O46-ISSUE-FP','UTF8') ||
        pg_catalog.int2send(1::smallint) ||
        pg_catalog.uuid_send(v_installation) ||
        pg_catalog.uuid_send(v_setup) ||
        pg_catalog.uuid_send(v_request) ||
        pg_catalog.uuid_send(v_challenge) ||
        pg_catalog.int4send(pg_catalog.octet_length(pg_catalog.convert_to(v_sid,'UTF8'))) ||
        pg_catalog.convert_to(v_sid,'UTF8') ||
        pg_catalog.int4send(pg_catalog.octet_length(pg_catalog.convert_to(v_purpose,'UTF8'))) ||
        pg_catalog.convert_to(v_purpose,'UTF8') ||
        pg_catalog.int4send(pg_catalog.octet_length(pg_catalog.convert_to(v_contract,'UTF8'))) ||
        pg_catalog.convert_to(v_contract,'UTF8') ||
        v_verifier
    );

    SELECT * INTO v_issue
    FROM identity_bootstrap.issue_initial_owner_challenge_v1(
        v_installation, v_setup, v_request, v_challenge, v_sid, v_purpose, v_verifier, v_fp);

    IF v_issue.outcome <> 'ISSUED' OR v_issue.challenge_id <> v_challenge OR
       v_issue.expires_at_utc <= pg_catalog.clock_timestamp() THEN
        RAISE EXCEPTION 'Real Issue routine returned an unexpected result';
    END IF;
END
$o46$;
ROLLBACK;

DO $$
BEGIN
    IF session_user <> 'mdgsm_api_runtime' OR current_user <> 'mdgsm_api_runtime' THEN
        RAISE EXCEPTION 'ROLLBACK did not restore the authenticated API identity';
    END IF;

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

-- Exercise a complete real Claim inside a transaction which is then rolled
-- back. This proves Account, Challenge consumption, Owner Binding, Receipt and
-- audit-event writes are one atomic PostgreSQL unit, not merely an Issue rollback.
BEGIN;
SET LOCAL ROLE mdgsm_bootstrap_executor;
DO $o46$
DECLARE
    v_raw bytea := pg_catalog.decode(pg_catalog.repeat('33',32),'hex');
    v_verifier bytea;
    v_issue_fp bytea;
    v_claim_fp bytea;
    v_result record;
    v_installation uuid := '00000000-0000-7000-8000-000000000301';
    v_setup uuid := '00000000-0000-7000-8000-000000000302';
    v_request uuid := '00000000-0000-7000-8000-000000000303';
    v_challenge uuid := '00000000-0000-7000-8000-000000000304';
    v_account uuid := '00000000-0000-7000-8000-000000000305';
    v_sid text := 'S-1-5-21-1-2-3-1001';
    v_purpose text := 'OWNER_BOOTSTRAP';
    v_contract text := 'O46-OWNER-BOOTSTRAP-V2';
    v_username text := 'ROLLBACK';
    v_display text := 'Rollback Fixture';
    v_phone_e164 text := '+989120000000';
    v_password_hash text := 'fixture-rollback-password-hash';
    v_issue record;
BEGIN
    IF session_user <> 'mdgsm_api_runtime' OR current_user <> 'mdgsm_bootstrap_executor' THEN
        RAISE EXCEPTION 'Claim rollback proof did not enter the Executor transaction role';
    END IF;

    v_verifier := pg_catalog.sha256(v_raw);
    v_issue_fp := pg_catalog.sha256(
        pg_catalog.convert_to('MDGSM-O46-ISSUE-FP','UTF8') ||
        pg_catalog.int2send(1::smallint) ||
        pg_catalog.uuid_send(v_installation) ||
        pg_catalog.uuid_send(v_setup) ||
        pg_catalog.uuid_send(v_request) ||
        pg_catalog.uuid_send(v_challenge) ||
        pg_catalog.int4send(pg_catalog.octet_length(pg_catalog.convert_to(v_sid,'UTF8'))) ||
        pg_catalog.convert_to(v_sid,'UTF8') ||
        pg_catalog.int4send(pg_catalog.octet_length(pg_catalog.convert_to(v_purpose,'UTF8'))) ||
        pg_catalog.convert_to(v_purpose,'UTF8') ||
        pg_catalog.int4send(pg_catalog.octet_length(pg_catalog.convert_to(v_contract,'UTF8'))) ||
        pg_catalog.convert_to(v_contract,'UTF8') ||
        v_verifier
    );

    SELECT * INTO v_issue
    FROM identity_bootstrap.issue_initial_owner_challenge_v1(
        v_installation, v_setup, v_request, v_challenge,
        v_sid, v_purpose, v_verifier, v_issue_fp);

    IF v_issue.outcome <> 'ISSUED' OR v_issue.challenge_id <> v_challenge THEN
        RAISE EXCEPTION 'Issue precondition for Claim rollback did not succeed';
    END IF;

    v_claim_fp := pg_catalog.sha256(
        pg_catalog.convert_to('MDGSM-O46-OWNER-CLAIM-FP-V2','UTF8') ||
        pg_catalog.int2send(1::smallint) ||
        pg_catalog.uuid_send(v_installation) ||
        pg_catalog.uuid_send(v_setup) ||
        pg_catalog.uuid_send(v_account) ||
        pg_catalog.int4send(pg_catalog.octet_length(pg_catalog.convert_to(v_username,'UTF8'))) ||
        pg_catalog.convert_to(v_username,'UTF8') ||
        pg_catalog.int4send(pg_catalog.octet_length(pg_catalog.convert_to(v_display,'UTF8'))) ||
        pg_catalog.convert_to(v_display,'UTF8') ||
        pg_catalog.int4send(pg_catalog.octet_length(pg_catalog.convert_to(v_phone_e164,'UTF8'))) ||
        pg_catalog.convert_to(v_phone_e164,'UTF8') ||
        pg_catalog.int4send(pg_catalog.octet_length(pg_catalog.convert_to(v_password_hash,'UTF8'))) ||
        pg_catalog.convert_to(v_password_hash,'UTF8') ||
        pg_catalog.int2send(1::smallint)
    );

    SELECT * INTO v_result
    FROM identity_bootstrap.claim_initial_product_owner_v1(
        v_installation, v_setup, v_challenge, v_sid, v_purpose, v_verifier,
        v_account, v_username, v_password_hash, v_display, v_phone_e164, v_claim_fp);

    IF v_result.outcome <> 'CLAIMED_NOW'
       OR v_result.account_id <> v_account
       OR v_result.receipt_id <> v_setup THEN
        RAISE EXCEPTION 'Real Claim routine did not create its expected transaction-local owner state';
    END IF;

END
$o46$;
ROLLBACK;

DO $claim_rollback$
BEGIN
    IF session_user <> 'mdgsm_api_runtime' OR current_user <> 'mdgsm_api_runtime' THEN
        RAISE EXCEPTION 'Claim ROLLBACK did not restore the authenticated API identity';
    END IF;
END
$claim_rollback$;

\echo 'PASS: real Issue and full Claim transaction rollback, transaction-local role reset, no inherited/direct privileges, no PUBLIC EXECUTE.'
