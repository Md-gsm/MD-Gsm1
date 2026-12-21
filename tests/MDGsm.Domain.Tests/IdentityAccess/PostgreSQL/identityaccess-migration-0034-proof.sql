-- Safe only on a runner-created, explicitly marked disposable database.
DO $guard$
BEGIN
    IF COALESCE((
        SELECT pg_catalog.shobj_description(oid, 'pg_database')
          FROM pg_catalog.pg_database
         WHERE datname = current_database()
    ), '') NOT LIKE '%MDGSM_DISPOSABLE_TEST_DB%' THEN
        RAISE EXCEPTION 'Refusing IdentityAccess Migration 0034 proof on an unmarked database';
    END IF;
END;
$guard$;

BEGIN;

CREATE TEMP TABLE assertion_bootstrap (id integer) ON COMMIT DROP;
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

SELECT uuidv7()::text AS owner_id \gset
SELECT uuidv7()::text AS installation_id \gset
SELECT uuidv7()::text AS setup_operation_id \gset
SELECT uuidv7()::text AS owner_session_id \gset
SELECT uuidv7()::text AS owner_session2_id \gset
SELECT uuidv7()::text AS owner_session3_id \gset
SELECT uuidv7()::text AS support_request_id \gset
SELECT uuidv7()::text AS support_request_before_key_recovery_id \gset

INSERT INTO identity.accounts
    (account_id, login_name, login_name_normalized, password_hash, password_hash_version,
     must_change_password, is_enabled, is_bootstrap_account, credential_version,
     failed_attempt_count, display_name, created_at_utc, updated_at_utc)
VALUES
    (:'owner_id'::uuid, 'ownerproof0034', 'OWNERPROOF0034', 'initial-proof-hash', 1,
     FALSE, TRUE, FALSE, 1, 0, 'Owner 0034 proof', clock_timestamp(), clock_timestamp());

INSERT INTO identity.product_owner_bindings(installation_id, account_id, setup_operation_id)
VALUES (:'installation_id'::uuid, :'owner_id'::uuid, :'setup_operation_id'::uuid);

INSERT INTO identity.sessions
    (session_id, account_id, token_digest, created_at_utc, last_seen_at_utc,
     lease_expires_at_utc, credential_version_at_issue, client_instance_id)
VALUES
    (:'owner_session_id'::uuid, :'owner_id'::uuid, decode(repeat('41',32),'hex'),
     clock_timestamp(), clock_timestamp(), clock_timestamp()+interval '10 minutes',
     1, uuidv7());

-- Owner recovery enrollment and key-only recovery.
SET ROLE mdgsm_runtime;
SELECT pg_temp.assert_true((NOT identity.owner_offline_recovery_key_status(
    :'owner_id'::uuid, :'owner_session_id'::uuid, 1)), '0034 assertion 1: key absent initially');

SELECT pg_temp.assert_true((identity.owner_enroll_offline_recovery_key(
    :'owner_id'::uuid, :'owner_session_id'::uuid, 1, decode(repeat('44',32),'hex'))),
    '0034 assertion 2: enroll first key');
SELECT pg_temp.assert_true((identity.owner_enroll_offline_recovery_key(
    :'owner_id'::uuid, :'owner_session_id'::uuid, 1, decode(repeat('44',32),'hex'))),
    '0034 assertion 3: exact enrollment retry is idempotent');
SELECT pg_temp.assert_true((NOT identity.owner_enroll_offline_recovery_key(
    :'owner_id'::uuid, :'owner_session_id'::uuid, 1, decode(repeat('45',32),'hex'))),
    '0034 assertion 4: a different key cannot silently replace existing key');
SELECT pg_temp.assert_true((identity.owner_offline_recovery_key_status(
    :'owner_id'::uuid, :'owner_session_id'::uuid, 1)), '0034 assertion 5: registered key visible to bound Owner');

-- Keep an unconsumed Support challenge outstanding before the offline-key reset.
SELECT count(*)::integer AS pre_key_support_request_count
  FROM identity.owner_issue_support_recovery_request(
      'OWNERPROOF0034', :'support_request_before_key_recovery_id'::uuid,
      decode(repeat('53',32),'hex')
  ) \gset
SELECT pg_temp.assert_true((:'pre_key_support_request_count'::integer = 1),
    '0034 assertion 5a: a pending Support request exists before offline-key recovery');

-- Runtime must not SELECT the raw recovery tables; all paths are fixed routines.
DO $direct_table_denial$
DECLARE
    denied boolean := false;
BEGIN
    BEGIN
        PERFORM 1 FROM identity.owner_offline_recovery_keys;
    EXCEPTION WHEN insufficient_privilege THEN
        denied := true;
    END;
    IF NOT denied THEN
        RAISE EXCEPTION '0034 assertion 6: mdgsm_runtime unexpectedly has direct SELECT on offline key table';
    END IF;

    denied := false;
    BEGIN
        PERFORM 1 FROM identity.owner_support_recovery_requests;
    EXCEPTION WHEN insufficient_privilege THEN
        denied := true;
    END;
    IF NOT denied THEN
        RAISE EXCEPTION '0034 assertion 7: mdgsm_runtime unexpectedly has direct SELECT on support request table';
    END IF;
END;
$direct_table_denial$;

SELECT pg_temp.assert_true((identity.owner_recover_password_with_offline_key(
    'OWNERPROOF0034', decode(repeat('44',32),'hex'),
    'key-recovered-password-hash', 1::smallint,
    'migration-0034-owner-key-proof')),
    '0034 assertion 8: Owner offline key recovery succeeds');

RESET ROLE;
SELECT pg_temp.assert_true(((
    SELECT password_hash = 'key-recovered-password-hash'
       AND password_hash_version = 1
       AND credential_version = 2
       AND failed_attempt_count = 0
       AND locked_until IS NULL
      FROM identity.accounts
     WHERE account_id = :'owner_id'::uuid
)), '0034 assertion 9: key recovery changes only the bound Owner credentials and increments version');
SELECT pg_temp.assert_true(((
    SELECT revoked_at_utc IS NOT NULL AND last_used_at_utc IS NOT NULL
      FROM identity.owner_offline_recovery_keys
     WHERE account_id = :'owner_id'::uuid
)), '0034 assertion 10: successful key is consumed and revoked');
SELECT pg_temp.assert_true(((
    SELECT revoked_at_utc IS NOT NULL
      FROM identity.sessions
     WHERE session_id = :'owner_session_id'::uuid
)), '0034 assertion 11: old Owner session revoked');
SELECT pg_temp.assert_true(((
    SELECT revoked_at_utc IS NOT NULL
       AND consumed_at_utc IS NULL
      FROM identity.owner_support_recovery_requests
     WHERE request_id = :'support_request_before_key_recovery_id'::uuid
)), '0034 assertion 11a: offline-key recovery revokes any previously issued pending Support request');

SET ROLE mdgsm_runtime;
SELECT pg_temp.assert_true((NOT identity.owner_recover_password_with_support(
    'OWNERPROOF0034',
    :'support_request_before_key_recovery_id'::uuid,
    :'installation_id'::uuid,
    :'owner_id'::uuid,
    decode(repeat('53',32),'hex'),
    'SUPPORT-KEY-A',
    'CASE-STALE-KEY-001',
    'stale-support-must-not-change-password',
    1::smallint,
    'migration-0034-stale-support-proof')),
    '0034 assertion 11b: previously issued Support proof is rejected after offline-key recovery');
RESET ROLE;
SELECT pg_temp.assert_true(((
    SELECT password_hash = 'key-recovered-password-hash'
       AND credential_version = 2
      FROM identity.accounts
     WHERE account_id = :'owner_id'::uuid
)), '0034 assertion 11c: stale Support proof cannot mutate recovered Owner password');
SELECT pg_temp.assert_true(((
    SELECT event_type = 'identity.password.recovered'
       AND outcome = 'success'
       AND details->>'proof_type' = 'owner_offline_key'
      FROM identity.security_audit_events
     WHERE correlation_id = 'migration-0034-owner-key-proof'
)), '0034 assertion 12: owner key recovery audit written');

-- The next successful Owner login must enroll a new offline key.
INSERT INTO identity.sessions
    (session_id, account_id, token_digest, created_at_utc, last_seen_at_utc,
     lease_expires_at_utc, credential_version_at_issue, client_instance_id)
VALUES
    (:'owner_session2_id'::uuid, :'owner_id'::uuid, decode(repeat('42',32),'hex'),
     clock_timestamp(), clock_timestamp(), clock_timestamp()+interval '10 minutes',
     2, uuidv7());

SET ROLE mdgsm_runtime;
SELECT pg_temp.assert_true((NOT identity.owner_offline_recovery_key_status(
    :'owner_id'::uuid, :'owner_session2_id'::uuid, 2)), '0034 assertion 13: previous key absent after one-time use');
SELECT pg_temp.assert_true((identity.owner_enroll_offline_recovery_key(
    :'owner_id'::uuid, :'owner_session2_id'::uuid, 2, decode(repeat('66',32),'hex'))),
    '0034 assertion 14: Owner can enroll replacement key after login');

-- Support challenge is generated for the immutable bound Owner only.
SELECT account_id::text AS support_account_id,
       installation_id::text AS support_installation_id,
       issued_at_utc::text AS support_issued_at,
       expires_at_utc::text AS support_expires_at
  FROM identity.owner_issue_support_recovery_request(
      'OWNERPROOF0034', :'support_request_id'::uuid, decode(repeat('55',32),'hex')
  ) \gset

SELECT pg_temp.assert_true((:'support_account_id'::uuid = :'owner_id'::uuid),
    '0034 assertion 15: support challenge binds to immutable Owner account');
SELECT pg_temp.assert_true((:'support_installation_id'::uuid = :'installation_id'::uuid),
    '0034 assertion 16: support challenge binds to exact installation');

-- Unknown/non-owner login must not produce a durable Support request.
SELECT count(*)::integer AS unknown_support_count
  FROM identity.owner_issue_support_recovery_request(
      'NO-SUCH-OWNER-0034', uuidv7(), decode(repeat('77',32),'hex')
  ) \gset
SELECT pg_temp.assert_true((:'unknown_support_count'::integer = 0),
    '0034 assertion 17: unknown login does not create support request');

-- Support response signature is verified by API against the pinned key ring;
-- here we prove the database's atomic binding/consumption/credential transition.
SELECT pg_temp.assert_true((identity.owner_recover_password_with_support(
    'OWNERPROOF0034',
    :'support_request_id'::uuid,
    :'support_installation_id'::uuid,
    :'owner_id'::uuid,
    decode(repeat('55',32),'hex'),
    'SUPPORT-KEY-A',
    'CASE-0034-001',
    'support-recovered-password-hash',
    1::smallint,
    'migration-0034-support-proof')),
    '0034 assertion 18: exact pending Support challenge changes Owner password');

RESET ROLE;
SELECT pg_temp.assert_true(((
    SELECT password_hash = 'support-recovered-password-hash'
       AND credential_version = 3
      FROM identity.accounts
     WHERE account_id = :'owner_id'::uuid
)), '0034 assertion 19: support recovery changes bound Owner credentials');
SELECT pg_temp.assert_true(((
    SELECT consumed_at_utc IS NOT NULL
       AND support_key_id = 'SUPPORT-KEY-A'
       AND support_case_id = 'CASE-0034-001'
      FROM identity.owner_support_recovery_requests
     WHERE request_id = :'support_request_id'::uuid
)), '0034 assertion 20: support request consumed with case metadata');
SELECT pg_temp.assert_true(((
    SELECT revoked_at_utc IS NOT NULL
      FROM identity.owner_offline_recovery_keys
     WHERE account_id = :'owner_id'::uuid AND key_digest = decode(repeat('66',32),'hex')
)), '0034 assertion 21: support recovery invalidates any prior customer key');
SELECT pg_temp.assert_true(((
    SELECT revoked_at_utc IS NOT NULL
      FROM identity.sessions
     WHERE session_id = :'owner_session2_id'::uuid
)), '0034 assertion 22: support recovery revokes previous Owner session');

SET ROLE mdgsm_runtime;
SELECT pg_temp.assert_true((NOT identity.owner_recover_password_with_support(
    'OWNERPROOF0034',
    :'support_request_id'::uuid,
    :'support_installation_id'::uuid,
    :'owner_id'::uuid,
    decode(repeat('55',32),'hex'),
    'SUPPORT-KEY-A',
    'CASE-0034-001',
    'replay-must-not-change-password',
    1::smallint,
    'migration-0034-support-replay-proof')),
    '0034 assertion 23: Support response cannot be replayed');
SELECT pg_temp.assert_true((NOT identity.owner_recover_password_with_offline_key(
    'OWNERPROOF0034',
    decode(repeat('66',32),'hex'),
    'replay-must-not-change-password',
    1::smallint,
    'migration-0034-key-replay-proof')),
    '0034 assertion 24: consumed offline key cannot be replayed');

RESET ROLE;
SELECT pg_temp.assert_true(((
    SELECT password_hash = 'support-recovered-password-hash'
       AND credential_version = 3
      FROM identity.accounts
     WHERE account_id = :'owner_id'::uuid
)), '0034 assertion 25: rejected replays cannot mutate Owner password');

ROLLBACK;
