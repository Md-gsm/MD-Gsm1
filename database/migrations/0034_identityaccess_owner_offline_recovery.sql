-- Owner-only offline recovery.
-- Migration 0034 adds two independent proofs:
--   1) a customer-held 256-bit offline key, stored only as a SHA-256 verifier;
--   2) a 24-hour support request, consumed only after API-side ECDSA verification.
-- Runtime receives EXECUTE on fixed routines only. It receives no direct table ACL.

CREATE TABLE identity.owner_offline_recovery_keys (
    recovery_key_id uuid PRIMARY KEY,
    account_id uuid NOT NULL,
    key_digest bytea NOT NULL,
    created_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    last_used_at_utc timestamptz,
    revoked_at_utc timestamptz,
    CONSTRAINT ck_identity_owner_offline_recovery_key_digest
        CHECK (octet_length(key_digest) = 32),
    CONSTRAINT fk_identity_owner_offline_recovery_key_account
        FOREIGN KEY (account_id) REFERENCES identity.accounts(account_id) ON DELETE RESTRICT,
    CONSTRAINT uq_identity_owner_offline_recovery_key_digest UNIQUE (key_digest)
);

CREATE UNIQUE INDEX ux_identity_owner_offline_recovery_one_active_key
    ON identity.owner_offline_recovery_keys(account_id)
    WHERE revoked_at_utc IS NULL;

CREATE TABLE identity.owner_support_recovery_requests (
    request_id uuid PRIMARY KEY,
    installation_id uuid NOT NULL,
    account_id uuid NOT NULL,
    nonce_digest bytea NOT NULL,
    issued_at_utc timestamptz NOT NULL,
    expires_at_utc timestamptz NOT NULL,
    consumed_at_utc timestamptz,
    revoked_at_utc timestamptz,
    support_key_id text,
    support_case_id text,
    CONSTRAINT ck_identity_owner_support_nonce_digest
        CHECK (octet_length(nonce_digest) = 32),
    CONSTRAINT ck_identity_owner_support_expiry
        CHECK (expires_at_utc > issued_at_utc
            AND expires_at_utc <= issued_at_utc + interval '24 hours'),
    CONSTRAINT ck_identity_owner_support_terminal_state
        CHECK (NOT (consumed_at_utc IS NOT NULL AND revoked_at_utc IS NOT NULL)),
    CONSTRAINT ck_identity_owner_support_consumption_metadata
        CHECK (
            (consumed_at_utc IS NULL AND support_key_id IS NULL AND support_case_id IS NULL)
            OR
            (consumed_at_utc IS NOT NULL AND support_key_id IS NOT NULL AND support_case_id IS NOT NULL)
        ),
    CONSTRAINT fk_identity_owner_support_owner_binding
        FOREIGN KEY (installation_id, account_id)
        REFERENCES identity.product_owner_bindings(installation_id, account_id)
        ON DELETE RESTRICT,
    CONSTRAINT uq_identity_owner_support_nonce UNIQUE (nonce_digest)
);

CREATE UNIQUE INDEX ux_identity_owner_support_one_pending_request
    ON identity.owner_support_recovery_requests(account_id)
    WHERE consumed_at_utc IS NULL AND revoked_at_utc IS NULL;

CREATE INDEX ix_identity_owner_support_expiry
    ON identity.owner_support_recovery_requests(expires_at_utc)
    WHERE consumed_at_utc IS NULL AND revoked_at_utc IS NULL;

COMMENT ON TABLE identity.owner_offline_recovery_keys IS
    'Customer-held 256-bit Product Owner recovery key verifiers. Each registered key is consumed at most once; raw key material is never stored.';
COMMENT ON TABLE identity.owner_support_recovery_requests IS
    'Short-lived, installation/account-bound support challenges. API verifies the support signature before calling the atomic consume/reset routine.';

-- Status is available only to the same live, bound Owner session.
CREATE FUNCTION identity.owner_offline_recovery_key_status(
    p_actor_account_id uuid,
    p_session_id uuid,
    p_credential_version bigint
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, identity, pg_temp
AS $function$
BEGIN
    IF p_actor_account_id IS NULL OR p_session_id IS NULL OR p_credential_version IS NULL
       OR p_actor_account_id = '00000000-0000-0000-0000-000000000000'::uuid
       OR p_session_id = '00000000-0000-0000-0000-000000000000'::uuid
       OR p_credential_version < 1
       OR NOT identity.has_live_product_owner_permission(
            p_actor_account_id, p_session_id, p_credential_version, 'identity.recovery.execute') THEN
        RETURN FALSE;
    END IF;

    RETURN EXISTS (
        SELECT 1
          FROM identity.owner_offline_recovery_keys AS recovery_key
         WHERE recovery_key.account_id = p_actor_account_id
           AND recovery_key.revoked_at_utc IS NULL
    );
END;
$function$;

-- First enrollment is idempotent for the exact same digest, but never silently
-- replaces a previously active key. Rotation is a separate authenticated action.
CREATE FUNCTION identity.owner_enroll_offline_recovery_key(
    p_actor_account_id uuid,
    p_session_id uuid,
    p_credential_version bigint,
    p_key_digest bytea
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, identity, pg_temp
AS $function$
DECLARE
    v_existing_digest bytea;
BEGIN
    IF p_key_digest IS NULL OR octet_length(p_key_digest) <> 32
       OR p_actor_account_id IS NULL OR p_session_id IS NULL
       OR p_credential_version IS NULL OR p_credential_version < 1
       OR NOT identity.has_live_product_owner_permission(
            p_actor_account_id, p_session_id, p_credential_version, 'identity.recovery.execute') THEN
        RETURN FALSE;
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended('identity.owner.offline-key:' || p_actor_account_id::text, 0));

    SELECT recovery_key.key_digest
      INTO v_existing_digest
      FROM identity.owner_offline_recovery_keys AS recovery_key
     WHERE recovery_key.account_id = p_actor_account_id
       AND recovery_key.revoked_at_utc IS NULL
     FOR UPDATE;

    IF FOUND THEN
        RETURN v_existing_digest = p_key_digest;
    END IF;

    INSERT INTO identity.owner_offline_recovery_keys (
        recovery_key_id, account_id, key_digest, created_at_utc)
    VALUES (
        pg_catalog.gen_random_uuid(), p_actor_account_id, p_key_digest, pg_catalog.clock_timestamp());

    RETURN TRUE;
END;
$function$;

-- Support tool requests are non-enumerating at the API boundary. This routine
-- returns a row only for an existing, enabled, immutable Product Owner binding.
-- The API returns a same-shape decoy request when no row is returned.
CREATE FUNCTION identity.owner_issue_support_recovery_request(
    p_normalized_login_name text,
    p_request_id uuid,
    p_nonce_digest bytea
)
RETURNS TABLE (
    account_id uuid,
    installation_id uuid,
    issued_at_utc timestamptz,
    expires_at_utc timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, identity, pg_temp
AS $function$
DECLARE
    v_account_id uuid;
    v_installation_id uuid;
    v_now timestamptz;
BEGIN
    IF p_normalized_login_name IS NULL OR length(p_normalized_login_name) NOT BETWEEN 3 AND 256
       OR p_request_id IS NULL OR p_request_id = '00000000-0000-0000-0000-000000000000'::uuid
       OR p_nonce_digest IS NULL OR octet_length(p_nonce_digest) <> 32 THEN
        RETURN;
    END IF;

    SELECT account.account_id, binding.installation_id
      INTO v_account_id, v_installation_id
      FROM identity.accounts AS account
      JOIN identity.product_owner_bindings AS binding
        ON binding.account_id = account.account_id
     WHERE account.login_name_normalized = p_normalized_login_name
       AND account.is_enabled = TRUE
     FOR SHARE OF account, binding;

    IF NOT FOUND OR NOT identity.is_product_owner_account(v_account_id) THEN
        RETURN;
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended('identity.owner.support-recovery:' || v_account_id::text, 0));

    v_now := pg_catalog.clock_timestamp();

    UPDATE identity.owner_support_recovery_requests AS previous
       SET revoked_at_utc = v_now
     WHERE previous.account_id = v_account_id
       AND previous.consumed_at_utc IS NULL
       AND previous.revoked_at_utc IS NULL;

    INSERT INTO identity.owner_support_recovery_requests (
        request_id, installation_id, account_id, nonce_digest,
        issued_at_utc, expires_at_utc)
    VALUES (
        p_request_id, v_installation_id, v_account_id, p_nonce_digest,
        v_now, v_now + interval '24 hours');

    RETURN QUERY SELECT v_account_id, v_installation_id, v_now, v_now + interval '24 hours';
END;
$function$;

-- Owner offline-key recovery changes only the bound Product Owner's password.
-- The long-lived recovery key remains active until the Owner explicitly rotates it.
CREATE FUNCTION identity.owner_recover_password_with_offline_key(
    p_normalized_login_name text,
    p_key_digest bytea,
    p_password_hash text,
    p_password_hash_version smallint,
    p_correlation_id text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, identity, pg_temp
AS $function$
DECLARE
    v_account_id uuid;
    v_now timestamptz;
BEGIN
    IF p_normalized_login_name IS NULL OR length(p_normalized_login_name) NOT BETWEEN 3 AND 256
       OR p_key_digest IS NULL OR octet_length(p_key_digest) <> 32
       OR p_password_hash IS NULL OR length(p_password_hash) NOT BETWEEN 1 AND 2048
       OR p_password_hash_version IS NULL OR p_password_hash_version < 1
       OR p_correlation_id IS NULL OR length(p_correlation_id) NOT BETWEEN 1 AND 128 THEN
        RETURN FALSE;
    END IF;

    SELECT account.account_id
      INTO v_account_id
      FROM identity.accounts AS account
      JOIN identity.product_owner_bindings AS binding
        ON binding.account_id = account.account_id
      JOIN identity.owner_offline_recovery_keys AS recovery_key
        ON recovery_key.account_id = account.account_id
     WHERE account.login_name_normalized = p_normalized_login_name
       AND account.is_enabled = TRUE
       AND recovery_key.key_digest = p_key_digest
       AND recovery_key.revoked_at_utc IS NULL
     FOR UPDATE OF account, recovery_key;

    IF NOT FOUND OR NOT identity.is_product_owner_account(v_account_id) THEN
        RETURN FALSE;
    END IF;

    v_now := pg_catalog.clock_timestamp();

    -- A valid Owner-key recovery invalidates every other pending recovery proof.
    -- In particular, a previously issued Support response must not be usable
    -- after this password transition, even if its 24-hour challenge is unexpired.
    UPDATE identity.owner_support_recovery_requests
       SET revoked_at_utc = v_now
     WHERE account_id = v_account_id
       AND consumed_at_utc IS NULL
       AND revoked_at_utc IS NULL;

    -- The customer-held code is a one-time recovery credential. After it
    -- successfully resets the password, revoke it; the next authenticated
    -- Owner Login must enroll a newly generated offline key before Dashboard.
    UPDATE identity.owner_offline_recovery_keys
       SET last_used_at_utc = v_now,
           revoked_at_utc = v_now
     WHERE account_id = v_account_id
       AND key_digest = p_key_digest
       AND revoked_at_utc IS NULL;

    UPDATE identity.accounts
       SET password_hash = p_password_hash,
           password_hash_version = p_password_hash_version,
           must_change_password = FALSE,
           credential_version = credential_version + 1,
           failed_attempt_count = 0,
           failure_window_started_at = NULL,
           locked_until = NULL,
           updated_at_utc = v_now
     WHERE account_id = v_account_id;

    UPDATE identity.sessions
       SET revoked_at_utc = COALESCE(revoked_at_utc, v_now),
           revoke_reason = CASE WHEN revoked_at_utc IS NULL THEN 'owner_offline_recovery' ELSE revoke_reason END
     WHERE account_id = v_account_id
       AND revoked_at_utc IS NULL;

    INSERT INTO identity.security_audit_events (
        event_id, occurred_at_utc, actor_account_id, subject_account_id,
        event_type, outcome, correlation_id, details)
    VALUES (
        pg_catalog.gen_random_uuid(), v_now, NULL, v_account_id,
        'identity.password.recovered', 'success', p_correlation_id,
        pg_catalog.jsonb_build_object('proof_type', 'owner_offline_key'));

    RETURN TRUE;
END;
$function$;

-- Support signature verification is performed by the API using the pinned
-- support public-key ring. This function independently binds and consumes the
-- exact pending request before it mutates the Owner credential.
CREATE FUNCTION identity.owner_recover_password_with_support(
    p_normalized_login_name text,
    p_request_id uuid,
    p_installation_id uuid,
    p_account_id uuid,
    p_nonce_digest bytea,
    p_support_key_id text,
    p_support_case_id text,
    p_password_hash text,
    p_password_hash_version smallint,
    p_correlation_id text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, identity, pg_temp
AS $function$
DECLARE
    v_account_id uuid;
    v_now timestamptz;
BEGIN
    IF p_normalized_login_name IS NULL OR length(p_normalized_login_name) NOT BETWEEN 3 AND 256
       OR p_request_id IS NULL OR p_installation_id IS NULL OR p_account_id IS NULL
       OR p_nonce_digest IS NULL OR octet_length(p_nonce_digest) <> 32
       OR p_support_key_id IS NULL OR length(p_support_key_id) NOT BETWEEN 1 AND 32
       OR p_support_case_id IS NULL OR length(p_support_case_id) NOT BETWEEN 3 AND 64
       OR p_password_hash IS NULL OR length(p_password_hash) NOT BETWEEN 1 AND 2048
       OR p_password_hash_version IS NULL OR p_password_hash_version < 1
       OR p_correlation_id IS NULL OR length(p_correlation_id) NOT BETWEEN 1 AND 128 THEN
        RETURN FALSE;
    END IF;

    SELECT account.account_id
      INTO v_account_id
      FROM identity.accounts AS account
      JOIN identity.product_owner_bindings AS binding
        ON binding.account_id = account.account_id
      JOIN identity.owner_support_recovery_requests AS recovery_request
        ON recovery_request.account_id = account.account_id
       AND recovery_request.installation_id = binding.installation_id
     WHERE account.login_name_normalized = p_normalized_login_name
       AND account.account_id = p_account_id
       AND binding.installation_id = p_installation_id
       AND account.is_enabled = TRUE
       AND recovery_request.request_id = p_request_id
       AND recovery_request.nonce_digest = p_nonce_digest
       AND recovery_request.expires_at_utc > pg_catalog.clock_timestamp()
       AND recovery_request.consumed_at_utc IS NULL
       AND recovery_request.revoked_at_utc IS NULL
     FOR UPDATE OF account, recovery_request;

    IF NOT FOUND OR NOT identity.is_product_owner_account(v_account_id) THEN
        RETURN FALSE;
    END IF;

    v_now := pg_catalog.clock_timestamp();

    UPDATE identity.owner_support_recovery_requests
       SET consumed_at_utc = v_now,
           support_key_id = p_support_key_id,
           support_case_id = p_support_case_id
     WHERE request_id = p_request_id
       AND account_id = v_account_id
       AND installation_id = p_installation_id
       AND nonce_digest = p_nonce_digest
       AND expires_at_utc > v_now
       AND consumed_at_utc IS NULL
       AND revoked_at_utc IS NULL;

    IF NOT FOUND THEN
        RETURN FALSE;
    END IF;

    -- Support recovery also invalidates any possibly lost/stolen customer
    -- recovery key. The next Owner Login must enroll a new key.
    UPDATE identity.owner_offline_recovery_keys
       SET revoked_at_utc = v_now
     WHERE account_id = v_account_id
       AND revoked_at_utc IS NULL;

    UPDATE identity.accounts
       SET password_hash = p_password_hash,
           password_hash_version = p_password_hash_version,
           must_change_password = FALSE,
           credential_version = credential_version + 1,
           failed_attempt_count = 0,
           failure_window_started_at = NULL,
           locked_until = NULL,
           updated_at_utc = v_now
     WHERE account_id = v_account_id;

    UPDATE identity.sessions
       SET revoked_at_utc = COALESCE(revoked_at_utc, v_now),
           revoke_reason = CASE WHEN revoked_at_utc IS NULL THEN 'owner_support_recovery' ELSE revoke_reason END
     WHERE account_id = v_account_id
       AND revoked_at_utc IS NULL;

    INSERT INTO identity.security_audit_events (
        event_id, occurred_at_utc, actor_account_id, subject_account_id,
        event_type, outcome, correlation_id, details)
    VALUES (
        pg_catalog.gen_random_uuid(), v_now, NULL, v_account_id,
        'identity.password.recovered', 'success', p_correlation_id,
        pg_catalog.jsonb_build_object(
            'proof_type', 'support_signed_request',
            'support_key_id', p_support_key_id,
            'support_case_id', p_support_case_id));

    RETURN TRUE;
END;
$function$;

ALTER FUNCTION identity.owner_offline_recovery_key_status(uuid, uuid, bigint)
    OWNER TO mdgsm_schema_owner;
ALTER FUNCTION identity.owner_enroll_offline_recovery_key(uuid, uuid, bigint, bytea)
    OWNER TO mdgsm_schema_owner;
ALTER FUNCTION identity.owner_issue_support_recovery_request(text, uuid, bytea)
    OWNER TO mdgsm_schema_owner;
ALTER FUNCTION identity.owner_recover_password_with_offline_key(text, bytea, text, smallint, text)
    OWNER TO mdgsm_schema_owner;
ALTER FUNCTION identity.owner_recover_password_with_support(text, uuid, uuid, uuid, bytea, text, text, text, smallint, text)
    OWNER TO mdgsm_schema_owner;

REVOKE ALL ON FUNCTION identity.owner_offline_recovery_key_status(uuid, uuid, bigint) FROM PUBLIC;
REVOKE ALL ON FUNCTION identity.owner_enroll_offline_recovery_key(uuid, uuid, bigint, bytea) FROM PUBLIC;
REVOKE ALL ON FUNCTION identity.owner_issue_support_recovery_request(text, uuid, bytea) FROM PUBLIC;
REVOKE ALL ON FUNCTION identity.owner_recover_password_with_offline_key(text, bytea, text, smallint, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION identity.owner_recover_password_with_support(text, uuid, uuid, uuid, bytea, text, text, text, smallint, text) FROM PUBLIC;
