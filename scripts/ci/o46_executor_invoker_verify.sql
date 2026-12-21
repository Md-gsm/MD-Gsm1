\set ON_ERROR_STOP on
\pset pager off

DO $o46$
DECLARE
    v_bindings integer;
    v_operations integer;
    v_bootstrap_accounts integer;
    v_audit_events integer;
    v_challenges integer;
    v_active_challenges integer;
    v_consumed integer;
    v_expired integer;
    v_rolled_back integer;
    v_sessions integer;
    v_executor_oid oid;
    v_fn_owner_oid oid;
BEGIN
    IF current_database() <> 'mdgsm' OR session_user <> 'postgres' OR current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Post-test reconciliation must run as postgres in disposable mdgsm';
    END IF;

    SELECT count(*) INTO v_bindings FROM identity.product_owner_bindings;
    SELECT count(*) INTO v_operations FROM identity.bootstrap_operations;
    SELECT count(*) INTO v_bootstrap_accounts FROM identity.accounts WHERE is_bootstrap_account;
    SELECT count(*) INTO v_audit_events
      FROM identity.security_audit_events
     WHERE event_type='ProductOwnerBootstrapClaimed';
    SELECT count(*) INTO v_challenges FROM identity.bootstrap_challenges;
    SELECT count(*) INTO v_active_challenges
      FROM identity.bootstrap_challenges
     WHERE revoked_at_utc IS NULL
       AND consumed_at_utc IS NULL
       AND expires_at_utc > pg_catalog.clock_timestamp();
    SELECT count(*) INTO v_consumed FROM identity.bootstrap_challenges WHERE consumed_at_utc IS NOT NULL;
    SELECT count(*) INTO v_expired FROM identity.bootstrap_challenges
     WHERE challenge_id='00000000-0000-7000-8000-000000000204'
       AND expires_at_utc < pg_catalog.clock_timestamp()
       AND consumed_at_utc IS NULL AND revoked_at_utc IS NULL;
    SELECT count(*) INTO v_rolled_back FROM identity.bootstrap_challenges
     WHERE challenge_request_id='00000000-0000-7000-8000-000000000103';

    IF v_bindings <> 1 OR v_operations <> 1 OR v_bootstrap_accounts <> 1 OR
       v_audit_events <> 1 OR v_challenges <> 4 OR v_active_challenges <> 1 OR v_consumed <> 1 OR
       v_expired <> 1 OR v_rolled_back <> 0 THEN
        RAISE EXCEPTION 'O-46 end-to-end cardinality check failed: bindings %, receipts %, bootstrap accounts %, audit %, challenges %, active %, consumed %, expired %, rolled-back %',
            v_bindings,v_operations,v_bootstrap_accounts,v_audit_events,v_challenges,v_active_challenges,v_consumed,v_expired,v_rolled_back;
    END IF;

    -- The complete in-transaction Claim rollback proof must leave no partial
    -- owner, challenge, binding, receipt or audit row behind.
    IF EXISTS (
        SELECT 1 FROM identity.accounts
        WHERE account_id='00000000-0000-7000-8000-000000000305'
    ) OR EXISTS (
        SELECT 1 FROM identity.bootstrap_challenges
        WHERE installation_id='00000000-0000-7000-8000-000000000301'
           OR challenge_id='00000000-0000-7000-8000-000000000304'
    ) OR EXISTS (
        SELECT 1 FROM identity.product_owner_bindings
        WHERE installation_id='00000000-0000-7000-8000-000000000301'
           OR account_id='00000000-0000-7000-8000-000000000305'
    ) OR EXISTS (
        SELECT 1 FROM identity.bootstrap_operations
        WHERE setup_operation_id='00000000-0000-7000-8000-000000000302'
           OR account_id='00000000-0000-7000-8000-000000000305'
    ) OR EXISTS (
        SELECT 1 FROM identity.security_audit_events
        WHERE correlation_id='00000000-0000-7000-8000-000000000302'::text
    ) THEN
        RAISE EXCEPTION 'Claim ROLLBACK left partial Account/Challenge/Binding/Receipt/Audit state';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM identity.accounts a
        JOIN identity.product_owner_bindings b ON b.account_id=a.account_id
        JOIN identity.bootstrap_operations o ON o.account_id=a.account_id
        WHERE a.account_id='00000000-0000-7000-8000-000000000005'
          AND a.login_name='OWNER'
          AND a.login_name_normalized='OWNER'
          AND a.display_name='Initial Owner'
          AND a.phone_e164='+989120000000'
          AND a.email IS NULL
          AND a.password_hash='fixture-versioned-password-hash'
          AND a.password_hash_version=1
          AND a.must_change_password=FALSE
          AND a.is_enabled=TRUE
          AND b.installation_id='00000000-0000-7000-8000-000000000001'
          AND b.setup_operation_id='00000000-0000-7000-8000-000000000002'
          AND o.challenge_id='00000000-0000-7000-8000-000000000007'
          AND o.payload_fingerprint_version=1
          AND pg_catalog.octet_length(o.payload_fingerprint)=32
    ) THEN RAISE EXCEPTION 'The final Account/Binding/Receipt payload does not match the fixed bootstrap contract'; END IF;

    IF EXISTS (
        SELECT 1 FROM identity.account_roles
        WHERE account_id='00000000-0000-7000-8000-000000000005'
    ) OR EXISTS (
        SELECT 1 FROM identity.sessions
        WHERE account_id='00000000-0000-7000-8000-000000000005'
    ) THEN RAISE EXCEPTION 'O-46 unexpectedly created a role assignment or session'; END IF;

    IF EXISTS (
        SELECT 1 FROM identity.security_audit_events
        WHERE event_type='ProductOwnerBootstrapClaimed'
          AND (details::text ILIKE '%fixture-versioned-password-hash%'
               OR details::text ILIKE '%c3c3c3c3%')
    ) THEN RAISE EXCEPTION 'Audit details contain a credential/challenge sentinel'; END IF;

    SELECT oid INTO v_executor_oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor';
    SELECT oid INTO v_fn_owner_oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner';

    IF pg_catalog.has_table_privilege(v_executor_oid,'identity.bootstrap_challenges','SELECT')
       OR pg_catalog.has_any_column_privilege(v_executor_oid,'identity.bootstrap_challenges','SELECT')
       OR pg_catalog.has_table_privilege(v_executor_oid,'identity.accounts','INSERT')
       OR pg_catalog.has_any_column_privilege(v_executor_oid,'identity.accounts','INSERT')
       OR pg_catalog.has_table_privilege(v_executor_oid,'identity.security_audit_events','INSERT')
       OR pg_catalog.has_any_column_privilege(v_executor_oid,'identity.security_audit_events','INSERT')
       OR pg_catalog.has_schema_privilege(v_executor_oid,'identity','USAGE')
       OR pg_catalog.pg_has_role(v_executor_oid,'mdgsm_runtime','USAGE')
    THEN RAISE EXCEPTION 'Executor has direct IdentityAccess relation/column privilege'; END IF;

    IF pg_catalog.has_table_privilege(v_fn_owner_oid,'identity.bootstrap_challenges','SELECT')
       OR pg_catalog.has_table_privilege(v_fn_owner_oid,'identity.bootstrap_challenges','INSERT')
       OR pg_catalog.has_table_privilege(v_fn_owner_oid,'identity.accounts','INSERT')
       OR pg_catalog.has_table_privilege(v_fn_owner_oid,'identity.security_audit_events','INSERT')
       OR NOT pg_catalog.has_column_privilege(v_fn_owner_oid,'identity.bootstrap_challenges','challenge_id','SELECT')
       OR NOT pg_catalog.has_column_privilege(v_fn_owner_oid,'identity.bootstrap_challenges','consumed_at_utc','UPDATE')
       OR pg_catalog.has_column_privilege(v_fn_owner_oid,'identity.bootstrap_challenges','verifier_digest','UPDATE')
       OR NOT pg_catalog.has_column_privilege(v_fn_owner_oid,'identity.accounts','password_hash','INSERT')
       OR NOT pg_catalog.has_column_privilege(v_fn_owner_oid,'identity.security_audit_events','event_type','INSERT')
    THEN RAISE EXCEPTION 'Function-owner column-level privilege contract is not exact'; END IF;

    IF pg_catalog.has_schema_privilege('mdgsm_api_runtime','identity_bootstrap','USAGE')
       OR pg_catalog.has_schema_privilege('mdgsm_api_runtime','identity_bootstrap','CREATE')
    THEN RAISE EXCEPTION 'API LOGIN has direct bootstrap schema access'; END IF;

    SELECT count(*) INTO v_sessions
    FROM pg_catalog.pg_stat_activity
    WHERE usename='mdgsm_api_runtime' AND pid<>pg_catalog.pg_backend_pid();
    IF v_sessions <> 0 THEN RAISE EXCEPTION 'API connections remain active after disposable integration tests'; END IF;
END
$o46$;

DO $o46$
DECLARE
    v_rows integer;
BEGIN
    -- The preceding assertion proves the concurrency test left exactly one
    -- live Challenge. Retire that disposable proof row before executor revoke.
    UPDATE identity.bootstrap_challenges
       SET revoked_at_utc=pg_catalog.clock_timestamp()
     WHERE revoked_at_utc IS NULL
       AND consumed_at_utc IS NULL
       AND expires_at_utc > pg_catalog.clock_timestamp();
    GET DIAGNOSTICS v_rows=ROW_COUNT;
    IF v_rows<>1 THEN RAISE EXCEPTION 'The single live race-proof Challenge could not be retired exactly once'; END IF;

    -- The expired seed is retained through the assertions above, then retired
    -- here so the strict executor-revocation gate sees no unconsumed Challenge.
    UPDATE identity.bootstrap_challenges
       SET revoked_at_utc=pg_catalog.clock_timestamp()
     WHERE challenge_id='00000000-0000-7000-8000-000000000204'
       AND expires_at_utc<=pg_catalog.clock_timestamp()
       AND consumed_at_utc IS NULL
       AND revoked_at_utc IS NULL;
    GET DIAGNOSTICS v_rows=ROW_COUNT;
    IF v_rows<>1 THEN RAISE EXCEPTION 'The expired CI-only Challenge could not be retired exactly once'; END IF;
END
$o46$;

\ir ../maintenance/o46-verify-deployment.sql
\ir ../maintenance/o46-revoke-executor.sql
\ir ../maintenance/o46-verify-revocation.sql

DO $o46$
BEGIN
    IF pg_catalog.pg_has_role('mdgsm_api_runtime','mdgsm_bootstrap_executor','SET') THEN
        RAISE EXCEPTION 'The one-time SET capability survived post-claim revocation';
    END IF;
    IF NOT pg_catalog.pg_has_role('mdgsm_api_runtime','mdgsm_runtime','USAGE') THEN
        RAISE EXCEPTION 'Pre-existing API runtime membership was altered';
    END IF;
    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles member ON member.oid=m.member
        WHERE member.rolname='mdgsm_api_runtime'
          AND (SELECT count(*) FROM pg_catalog.pg_auth_members WHERE member=m.member)<>1
    ) THEN RAISE EXCEPTION 'An unexpected direct API membership remains'; END IF;
END
$o46$;

\echo 'PASS: immutable Owner state reconciled, only one Account/Binding/Receipt, no role/session seed, post-claim SET membership revoked.'
