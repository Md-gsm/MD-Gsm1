-- This psql proof is safe only on a runner-created, explicitly marked database.
DO $guard$
BEGIN
    IF COALESCE((
        SELECT pg_catalog.shobj_description(oid, 'pg_database')
          FROM pg_catalog.pg_database
         WHERE datname = current_database()
    ), '') NOT LIKE '%MDGSM_DISPOSABLE_TEST_DB%' THEN
        RAISE EXCEPTION 'Refusing IdentityAccess Migration 0033 proof on an unmarked database';
    END IF;
END;
$guard$;

BEGIN;

-- Materialize this session's temporary schema before creating its assertion helper.
CREATE TEMP TABLE assertion_bootstrap (id integer) ON COMMIT DROP;

-- Do not use a constant 1/0 as an assertion failure: PostgreSQL may constant-fold
-- that branch and raise division-by-zero even when the predicate is TRUE.
CREATE FUNCTION pg_temp.assert_true(p_condition boolean, p_message text)
RETURNS integer
LANGUAGE plpgsql
AS $assert$
BEGIN
    IF p_condition IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION '%', p_message USING ERRCODE = 'P0001';
    END IF;
    RETURN 1;
END;
$assert$;

DO $grant_assertion$
DECLARE
    v_temp_schema name;
BEGIN
    SELECT nspname INTO STRICT v_temp_schema
      FROM pg_catalog.pg_namespace
     WHERE oid = pg_catalog.pg_my_temp_schema();
    EXECUTE pg_catalog.format('GRANT USAGE ON SCHEMA %I TO mdgsm_runtime', v_temp_schema);
    EXECUTE pg_catalog.format(
        'GRANT EXECUTE ON FUNCTION %I.assert_true(boolean, text) TO mdgsm_runtime',
        v_temp_schema);
END;
$grant_assertion$;

-- Stable, fresh UUIDv7 identities exist only inside this disposable proof transaction.
SELECT uuidv7()::text AS owner_id \gset
SELECT uuidv7()::text AS worker_id \gset
SELECT uuidv7()::text AS installation_id \gset
SELECT uuidv7()::text AS setup_operation_id \gset
SELECT uuidv7()::text AS owner_session_id \gset
SELECT uuidv7()::text AS worker_session_id \gset
SELECT uuidv7()::text AS worker_session2_id \gset
SELECT uuidv7()::text AS branch_scope_id \gset

INSERT INTO identity.accounts
    (account_id, login_name, login_name_normalized, password_hash, password_hash_version,
     must_change_password, is_enabled, is_bootstrap_account, credential_version,
     failed_attempt_count, display_name, created_at_utc, updated_at_utc)
VALUES
    (:'owner_id'::uuid, 'ownerproof2026', 'OWNERPROOF2026', 'proof-hash', 1,
     FALSE, TRUE, FALSE, 1, 0, 'Owner proof', clock_timestamp(), clock_timestamp());

INSERT INTO identity.product_owner_bindings(installation_id, account_id, setup_operation_id)
VALUES (:'installation_id'::uuid, :'owner_id'::uuid, :'setup_operation_id'::uuid);

INSERT INTO identity.sessions
    (session_id, account_id, token_digest, created_at_utc, last_seen_at_utc,
     lease_expires_at_utc, credential_version_at_issue, client_instance_id)
VALUES
    (:'owner_session_id'::uuid, :'owner_id'::uuid, decode(repeat('11',32),'hex'),
     clock_timestamp(), clock_timestamp(), clock_timestamp()+interval '10 minutes',
     1, uuidv7());

-- Owner creation uses only the fixed SECURITY DEFINER boundary. It creates a new
-- account, assigns exactly one employee role and forces a password change at next Login.
SET ROLE mdgsm_runtime;
SELECT identity.owner_create_account(
    :'owner_id'::uuid,  :'owner_session_id'::uuid, 1::bigint,
    :'worker_id'::uuid, 'workerproof2026', 'WORKERPROOF2026',
    'test-only-password-hash', 1::smallint, 'Worker proof', 'viewer',
    'migration 0033 disposable owner proof'
) AS created_worker_id \gset

SELECT pg_temp.assert_true((:'created_worker_id'::uuid = :'worker_id'::uuid), 'IdentityAccess Migration 0033 assertion 1 failed');

-- Verify the new employee bootstrap flags as the marked disposable database owner.
-- The Runtime's row-level policies intentionally restrict direct account enumeration;
-- the owner-only projection is tested separately below through the Runtime function.
RESET ROLE;
SELECT COALESCE((
    SELECT must_change_password::text || '|' || is_enabled::text || '|' || is_bootstrap_account::text
      FROM identity.accounts WHERE account_id = :'worker_id'::uuid
), 'MISSING') AS worker_flags \gset
\echo IDENTITYACCESS_WORKER_FLAGS=:worker_flags
SELECT pg_temp.assert_true((:'worker_flags' = 'true|true|false'), 'IdentityAccess Migration 0033 assertion 2 failed');

SET ROLE mdgsm_runtime;
SELECT identity.is_product_owner_account(:'worker_id'::uuid)::text AS worker_is_bound_owner \gset
\echo IDENTITYACCESS_WORKER_BOUND_OWNER=:worker_is_bound_owner
SELECT count(*)::text AS owner_account_list_count
  FROM identity.owner_list_accounts(
      :'owner_id'::uuid, :'owner_session_id'::uuid, 1::bigint
  ) \gset
\echo IDENTITYACCESS_OWNER_ACCOUNT_LIST_COUNT=:owner_account_list_count
\echo IDENTITYACCESS_EXPECTED_WORKER_ID=:worker_id
SELECT COALESCE(string_agg(account_id::text, ',' ORDER BY account_id), 'EMPTY') AS owner_account_list_ids
  FROM identity.owner_list_accounts(
      :'owner_id'::uuid, :'owner_session_id'::uuid, 1::bigint
  ) \gset
\echo IDENTITYACCESS_OWNER_ACCOUNT_LIST_IDS=:owner_account_list_ids
SELECT pg_temp.assert_true((:'owner_account_list_count'::integer > 0), 'IdentityAccess Migration 0033 assertion 3 failed');
SELECT pg_temp.assert_true((NOT identity.is_product_owner_account(:'worker_id'::uuid)), 'IdentityAccess Migration 0033 assertion 4 failed');
SELECT pg_temp.assert_true((EXISTS (
    SELECT 1 FROM identity.owner_list_accounts(
        :'owner_id'::uuid, :'owner_session_id'::uuid, 1::bigint
    ) WHERE account_id = :'worker_id'::uuid
)), 'IdentityAccess Migration 0033 assertion 5 failed');
SELECT pg_temp.assert_true((EXISTS (
    SELECT 1 FROM identity.owner_list_assignable_roles(
        :'owner_id'::uuid,  :'owner_session_id'::uuid, 1::bigint
    ) WHERE role_key = 'viewer'
)), 'IdentityAccess Migration 0033 assertion 6 failed');
SELECT pg_temp.assert_true((EXISTS (
    SELECT 1 FROM identity.owner_list_manageable_permissions(
        :'owner_id'::uuid,  :'owner_session_id'::uuid, 1::bigint
    ) WHERE permission_key = 'reports.read'
)), 'IdentityAccess Migration 0033 assertion 7 failed');

RESET ROLE;

INSERT INTO identity.sessions
    (session_id, account_id, token_digest, created_at_utc, last_seen_at_utc,
     lease_expires_at_utc, credential_version_at_issue, client_instance_id)
VALUES
    (:'worker_session_id'::uuid, :'worker_id'::uuid, decode(repeat('22',32),'hex'),
     clock_timestamp(), clock_timestamp(), clock_timestamp()+interval '10 minutes',
     1, uuidv7());

SET ROLE mdgsm_runtime;

-- Seeded role grants are the baseline. The global account override wins over
-- the role; scoped Branch selectors do not become global permission grants.
SELECT pg_temp.assert_true((identity.has_live_account_permission(
    :'worker_id'::uuid,  :'worker_session_id'::uuid, 1::bigint, 'reports.read'
)), 'IdentityAccess Migration 0033 assertion 8 failed');
SELECT pg_temp.assert_true((NOT identity.has_live_account_permission(
    :'worker_id'::uuid,  :'worker_session_id'::uuid, 1::bigint, 'finance.voucher.post'
)), 'IdentityAccess Migration 0033 assertion 9 failed');

SELECT pg_temp.assert_true(((
    SELECT count(*) FROM identity.list_live_account_permissions(
        :'worker_id'::uuid,  :'worker_session_id'::uuid, 1::bigint
    ) WHERE permission_key IN ('dashboard.read', 'reports.read')
) = 2), 'IdentityAccess Migration 0033 assertion 10 failed');
SELECT pg_temp.assert_true((NOT EXISTS (
    SELECT 1 FROM identity.list_live_account_permissions(
        :'worker_id'::uuid,  :'worker_session_id'::uuid, 1::bigint
    ) WHERE permission_key = 'finance.voucher.post'
)), 'IdentityAccess Migration 0033 assertion 11 failed');

SELECT identity.owner_set_account_permission_grant(
    :'owner_id'::uuid,  :'owner_session_id'::uuid, 1::bigint,
    :'worker_id'::uuid, 'finance.voucher.post', 'allow', 'global', NULL,
    'temporary accountant access for disposable proof'
) AS allow_grant_id \gset
SELECT pg_temp.assert_true((identity.has_live_account_permission(
    :'worker_id'::uuid,  :'worker_session_id'::uuid, 1::bigint, 'finance.voucher.post'
)), 'IdentityAccess Migration 0033 assertion 12 failed');

-- Exact command replay must return the original grant ID and leave its history intact.
SELECT identity.owner_set_account_permission_grant(
    :'owner_id'::uuid,  :'owner_session_id'::uuid, 1::bigint,
    :'worker_id'::uuid, 'finance.voucher.post', 'allow', 'global', NULL,
    'temporary accountant access for disposable proof'
) AS allow_replay_id \gset
SELECT pg_temp.assert_true((:'allow_replay_id'::uuid = :'allow_grant_id'::uuid), 'IdentityAccess Migration 0033 assertion 13 failed');

-- A changed decision closes the old row and appends a new grant instead of
-- mutating the committed decision in place.
SELECT identity.owner_set_account_permission_grant(
    :'owner_id'::uuid,  :'owner_session_id'::uuid, 1::bigint,
    :'worker_id'::uuid, 'finance.voucher.post', 'deny', 'global', NULL,
    'replace temporary finance permission with explicit deny'
) AS finance_deny_grant_id \gset
SELECT pg_temp.assert_true((NOT identity.has_live_account_permission(
    :'worker_id'::uuid,  :'worker_session_id'::uuid, 1::bigint, 'finance.voucher.post'
)), 'IdentityAccess Migration 0033 assertion 14 failed');
RESET ROLE;
SELECT pg_temp.assert_true(((
    SELECT revoked_at_utc IS NOT NULL
       AND revoked_by_account_id = :'owner_id'::uuid
       AND revoke_reason = 'superseded by a subsequent Owner permission decision'
      FROM identity.account_permission_grants
     WHERE account_permission_grant_id = :'allow_grant_id'::uuid
)), 'IdentityAccess Migration 0033 assertion 15 failed');
SELECT pg_temp.assert_true((:'finance_deny_grant_id'::uuid <> :'allow_grant_id'::uuid), 'IdentityAccess Migration 0033 assertion 16 failed');
SET ROLE mdgsm_runtime;

SELECT identity.owner_set_account_permission_grant(
    :'owner_id'::uuid,  :'owner_session_id'::uuid, 1::bigint,
    :'worker_id'::uuid, 'finance.voucher.post', 'allow', 'global', NULL,
    'restore temporary accountant access for disposable proof'
) AS finance_allow_grant_id \gset
SELECT pg_temp.assert_true((identity.has_live_account_permission(
    :'worker_id'::uuid,  :'worker_session_id'::uuid, 1::bigint, 'finance.voucher.post'
)), 'IdentityAccess Migration 0033 assertion 17 failed');
RESET ROLE;
SELECT pg_temp.assert_true(((
    SELECT revoked_at_utc IS NOT NULL
      FROM identity.account_permission_grants
     WHERE account_permission_grant_id = :'finance_deny_grant_id'::uuid
)), 'IdentityAccess Migration 0033 assertion 18 failed');
SELECT pg_temp.assert_true(((
    SELECT count(*) = 1
      FROM identity.account_permission_grants
     WHERE account_id = :'worker_id'::uuid
       AND permission_id = (SELECT permission_id FROM identity.permissions WHERE permission_key='finance.voucher.post')
       AND scope_kind = 'global'
       AND scope_id IS NULL
       AND revoked_at_utc IS NULL
)), 'IdentityAccess Migration 0033 assertion 19 failed');
SET ROLE mdgsm_runtime;

SELECT identity.owner_set_account_permission_grant(
    :'owner_id'::uuid,  :'owner_session_id'::uuid, 1::bigint,
    :'worker_id'::uuid, 'reports.read', 'deny', 'global', NULL,
    'explicit report denial for disposable proof'
) AS deny_grant_id \gset
SELECT pg_temp.assert_true((NOT identity.has_live_account_permission(
    :'worker_id'::uuid,  :'worker_session_id'::uuid, 1::bigint, 'reports.read'
)), 'IdentityAccess Migration 0033 assertion 20 failed');

SELECT pg_temp.assert_true((NOT EXISTS (
    SELECT 1 FROM identity.list_live_account_permissions(
        :'worker_id'::uuid,  :'worker_session_id'::uuid, 1::bigint
    ) WHERE permission_key = 'reports.read'
)), 'IdentityAccess Migration 0033 assertion 21 failed');

SELECT identity.owner_set_account_permission_grant(
    :'owner_id'::uuid,  :'owner_session_id'::uuid, 1::bigint,
    :'worker_id'::uuid, 'repairs.create', 'allow', 'branch', :'branch_scope_id'::uuid,
    'branch selector only; Organization must still validate access'
);
SELECT pg_temp.assert_true((NOT identity.has_live_account_permission(
    :'worker_id'::uuid,  :'worker_session_id'::uuid, 1::bigint, 'repairs.create'
)), 'IdentityAccess Migration 0033 assertion 22 failed');
SELECT pg_temp.assert_true((identity.has_live_account_permission_for_scope(
    :'worker_id'::uuid,  :'worker_session_id'::uuid, 1::bigint, 'repairs.create', 'branch', :'branch_scope_id'::uuid
)), 'IdentityAccess Migration 0033 assertion 23 failed');
SELECT pg_temp.assert_true((NOT identity.has_live_account_permission_for_scope(
    :'worker_id'::uuid,  :'worker_session_id'::uuid, 1::bigint, 'repairs.create', 'branch', uuidv7()
)), 'IdentityAccess Migration 0033 assertion 24 failed');

-- A global deny must override a narrower Branch allow; a branch grant must not
-- be able to bypass an account-wide security restriction.
SELECT identity.owner_set_account_permission_grant(
    :'owner_id'::uuid,  :'owner_session_id'::uuid, 1::bigint,
    :'worker_id'::uuid, 'repairs.create', 'deny', 'global', NULL,
    'global deny must override branch allow in disposable proof'
);
SELECT pg_temp.assert_true((NOT identity.has_live_account_permission_for_scope(
    :'worker_id'::uuid,  :'worker_session_id'::uuid, 1::bigint, 'repairs.create', 'branch', :'branch_scope_id'::uuid
)), 'IdentityAccess Migration 0033 assertion 25 failed');

-- Owner cannot create another Owner, mutate the bound Owner or operate on its own
-- account through employee administration. Direct runtime table access is absent.
SELECT pg_temp.assert_true((NOT has_table_privilege(current_user, 'identity.account_permission_grants', 'SELECT')
                 AND NOT has_table_privilege(current_user, 'identity.account_permission_grants', 'INSERT')
                 AND NOT has_table_privilege(current_user, 'identity.account_permission_grants', 'UPDATE')
                 AND NOT has_table_privilege(current_user, 'identity.account_permission_grants', 'DELETE')), 'IdentityAccess Migration 0033 assertion 26 failed');

SELECT identity.owner_revoke_account_permission_grant(
    :'owner_id'::uuid,  :'owner_session_id'::uuid, 1::bigint,
    :'worker_id'::uuid, :'finance_allow_grant_id'::uuid,
    'remove temporary accountant access after disposable proof'
);

RESET ROLE;

-- Role changes are audited and cannot target the immutable Product Owner.
SET ROLE mdgsm_runtime;
SELECT identity.owner_assign_account_role(
    :'owner_id'::uuid,  :'owner_session_id'::uuid, 1::bigint,
    :'worker_id'::uuid, 'accountant',
    'verify replacement of the prior employee role'
);
SELECT pg_temp.assert_true((identity.has_live_account_permission(
    :'worker_id'::uuid,  :'worker_session_id'::uuid, 1::bigint, 'finance.voucher.post'
)), 'IdentityAccess Migration 0033 assertion 27 failed');

SELECT identity.owner_revoke_account_sessions(
    :'owner_id'::uuid,  :'owner_session_id'::uuid, 1::bigint,
    :'worker_id'::uuid, 'revoke employee sessions after access administration proof'
);
SELECT pg_temp.assert_true((NOT identity.has_live_account_permission(
    :'worker_id'::uuid,  :'worker_session_id'::uuid, 1::bigint, 'finance.voucher.post'
)), 'IdentityAccess Migration 0033 assertion 28 failed');

-- Disable and re-enable must each increment CredentialVersion and revoke all
-- pre-existing sessions. Re-enable does not resurrect the old bearer token.
SELECT identity.owner_set_account_enabled(
    :'owner_id'::uuid,  :'owner_session_id'::uuid, 1::bigint,
    :'worker_id'::uuid, FALSE, 'disable worker for disposable status proof'
);
RESET ROLE;
SELECT pg_temp.assert_true(((SELECT NOT is_enabled AND credential_version = 2
                    FROM identity.accounts WHERE account_id = :'worker_id'::uuid)), 'IdentityAccess Migration 0033 assertion 29 failed');
SET ROLE mdgsm_runtime;
SELECT identity.owner_set_account_enabled(
    :'owner_id'::uuid,  :'owner_session_id'::uuid, 1::bigint,
    :'worker_id'::uuid, TRUE, 're-enable worker for disposable status proof'
);
RESET ROLE;
SELECT pg_temp.assert_true(((SELECT is_enabled AND credential_version = 3
                    FROM identity.accounts WHERE account_id = :'worker_id'::uuid)), 'IdentityAccess Migration 0033 assertion 30 failed');

INSERT INTO identity.sessions
    (session_id, account_id, token_digest, created_at_utc, last_seen_at_utc,
     lease_expires_at_utc, credential_version_at_issue, client_instance_id)
VALUES
    (:'worker_session2_id'::uuid, :'worker_id'::uuid, decode(repeat('33',32),'hex'),
     clock_timestamp(), clock_timestamp(), clock_timestamp()+interval '10 minutes',
     3, uuidv7());

SET ROLE mdgsm_runtime;
SELECT pg_temp.assert_true((identity.has_live_account_permission(
    :'worker_id'::uuid, :'worker_session2_id'::uuid, 3, 'finance.voucher.post'
)), 'IdentityAccess Migration 0033 assertion 31 failed');
SELECT identity.owner_reset_account_password(
    :'owner_id'::uuid,  :'owner_session_id'::uuid, 1::bigint,
    :'worker_id'::uuid, 'test-only-new-password-hash', 1::smallint,
    'reset worker password for disposable password proof'
);
RESET ROLE;
SELECT pg_temp.assert_true(((SELECT must_change_password AND credential_version = 4
                    FROM identity.accounts WHERE account_id = :'worker_id'::uuid)), 'IdentityAccess Migration 0033 assertion 32 failed');
SET ROLE mdgsm_runtime;
SELECT pg_temp.assert_true((NOT identity.has_live_account_permission(
    :'worker_id'::uuid, :'worker_session2_id'::uuid, 3, 'finance.voucher.post'
)), 'IdentityAccess Migration 0033 assertion 33 failed');

RESET ROLE;
ROLLBACK;
