-- O-46 fixed Issue/Claim routine pair.
-- This file is a Maintenance-only routine resource. It is intentionally excluded
-- from the normal DbMigrator; the signed local Maintenance operation executes it
-- inside one transaction after SET LOCAL ROLE mdgsm_identity_bootstrap_fn_owner.
-- It creates exactly two SECURITY DEFINER functions and no roles, grants, tables,
-- views, sequences, triggers, helpers, or other database objects.

CREATE OR REPLACE FUNCTION identity_bootstrap.issue_initial_owner_challenge_v1(
    p_installation_id uuid,
    p_setup_operation_id uuid,
    p_challenge_request_id uuid,
    p_challenge_id uuid,
    p_local_sid text,
    p_purpose text,
    p_verifier bytea,
    p_request_fingerprint bytea
)
RETURNS TABLE (
    outcome text,
    challenge_id uuid,
    expires_at_utc timestamptz
)
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $o46$
DECLARE
    v_now timestamptz;
    v_expires_at timestamptz;
    v_payload bytea;
    v_computed_fingerprint bytea;
    v_existing_challenge_id uuid;
    v_existing_local_sid text;
    v_existing_purpose text;
    v_existing_verifier bytea;
    v_existing_fingerprint bytea;
    v_existing_revoked_at timestamptz;
    v_existing_consumed_at timestamptz;
    v_existing_expires_at timestamptz;
    v_active_setup_operation_id uuid;
BEGIN
    IF p_installation_id IS NULL OR
       p_installation_id = '00000000-0000-0000-0000-000000000000'::uuid OR
       p_setup_operation_id IS NULL OR
       p_setup_operation_id = '00000000-0000-0000-0000-000000000000'::uuid OR
       p_challenge_request_id IS NULL OR
       p_challenge_request_id = '00000000-0000-0000-0000-000000000000'::uuid OR
       p_challenge_id IS NULL OR
       p_challenge_id = '00000000-0000-0000-0000-000000000000'::uuid THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'O46_INVALID_IDENTIFIER';
    END IF;

    IF p_local_sid IS NULL OR
       p_local_sid !~ '^S-1-5-([0-9]+-)+[0-9]+$' THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'O46_INVALID_LOCAL_SID';
    END IF;

    IF p_purpose IS DISTINCT FROM 'OWNER_BOOTSTRAP' OR
       p_verifier IS NULL OR pg_catalog.octet_length(p_verifier) <> 32 OR
       p_request_fingerprint IS NULL OR pg_catalog.octet_length(p_request_fingerprint) <> 32 THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'O46_INVALID_ISSUE_PAYLOAD';
    END IF;

    -- One deterministic transaction-level serialization key is shared by
    -- Issue and Claim. A 64-bit hash collision can only over-serialize distinct
    -- installations; the same InstallationId always maps to the same key.
    v_payload :=
        pg_catalog.convert_to('MDGSM-O46-ISSUE-FP', 'UTF8') ||
        pg_catalog.int2send(1::smallint) ||
        pg_catalog.uuid_send(p_installation_id) ||
        pg_catalog.uuid_send(p_setup_operation_id) ||
        pg_catalog.uuid_send(p_challenge_request_id) ||
        pg_catalog.uuid_send(p_challenge_id) ||
        pg_catalog.int4send(pg_catalog.octet_length(pg_catalog.convert_to(p_local_sid, 'UTF8'))) ||
        pg_catalog.convert_to(p_local_sid, 'UTF8') ||
        pg_catalog.int4send(pg_catalog.octet_length(pg_catalog.convert_to(p_purpose, 'UTF8'))) ||
        pg_catalog.convert_to(p_purpose, 'UTF8') ||
        pg_catalog.int4send(pg_catalog.octet_length(pg_catalog.convert_to('O46-OWNER-BOOTSTRAP-V1', 'UTF8'))) ||
        pg_catalog.convert_to('O46-OWNER-BOOTSTRAP-V1', 'UTF8') ||
        p_verifier;

    v_computed_fingerprint := pg_catalog.sha256(v_payload);
    IF v_computed_fingerprint IS DISTINCT FROM p_request_fingerprint THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'O46_ISSUE_FINGERPRINT_MISMATCH';
    END IF;

        PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(
            'MDGSM-O46-BOOTSTRAP-V1:' || p_installation_id::text,
            0
        )
    );

    v_now := pg_catalog.clock_timestamp();

    -- SetupOperationId is part of the Challenge binding, not the uniqueness
    -- boundary. A live Challenge for this installation must block a second
    -- setup operation instead of allowing parallel bootstrap attempts.
    SELECT c.setup_operation_id
      INTO v_active_setup_operation_id
      FROM identity.bootstrap_challenges AS c
     WHERE c.installation_id = p_installation_id
       AND c.purpose = p_purpose
       AND c.revoked_at_utc IS NULL
       AND c.consumed_at_utc IS NULL
       AND c.expires_at_utc > v_now
     FOR UPDATE;

    IF FOUND AND v_active_setup_operation_id IS DISTINCT FROM p_setup_operation_id THEN
        RAISE EXCEPTION USING ERRCODE = '23505',
            MESSAGE = 'O46_ACTIVE_CHALLENGE_SETUP_OPERATION_CONFLICT';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM identity.product_owner_bindings AS b
        WHERE b.installation_id = p_installation_id
    ) THEN
        RAISE EXCEPTION USING ERRCODE = '23505', MESSAGE = 'O46_INSTALLATION_ALREADY_BOUND';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM identity.bootstrap_operations AS o
        WHERE o.setup_operation_id = p_setup_operation_id
          AND o.installation_id <> p_installation_id
    ) THEN
        RAISE EXCEPTION USING ERRCODE = '23505', MESSAGE = 'O46_SETUP_OPERATION_ID_CONFLICT';
    END IF;

    SELECT
        c.challenge_id,
        c.operator_sid,
        c.purpose,
        c.verifier_digest,
        c.issue_request_fingerprint,
        c.revoked_at_utc,
        c.consumed_at_utc,
        c.expires_at_utc
    INTO
        v_existing_challenge_id,
        v_existing_local_sid,
        v_existing_purpose,
        v_existing_verifier,
        v_existing_fingerprint,
        v_existing_revoked_at,
        v_existing_consumed_at,
        v_existing_expires_at
    FROM identity.bootstrap_challenges AS c
    WHERE c.installation_id = p_installation_id
      AND c.setup_operation_id = p_setup_operation_id
      AND c.challenge_request_id = p_challenge_request_id
    FOR UPDATE;

    IF FOUND THEN
        IF v_existing_challenge_id IS DISTINCT FROM p_challenge_id OR
           v_existing_local_sid IS DISTINCT FROM p_local_sid OR
           v_existing_purpose IS DISTINCT FROM p_purpose OR
           v_existing_verifier IS DISTINCT FROM p_verifier OR
           v_existing_fingerprint IS DISTINCT FROM p_request_fingerprint OR
           v_existing_revoked_at IS NOT NULL OR
           v_existing_consumed_at IS NOT NULL THEN
            RAISE EXCEPTION USING ERRCODE = '23505', MESSAGE = 'O46_ISSUE_REQUEST_ID_REPLAY_CONFLICT';
        END IF;

        IF v_existing_expires_at <= v_now THEN
            RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'O46_ISSUE_CHALLENGE_EXPIRED';
        END IF;

        RETURN QUERY
        SELECT 'ISSUED'::text, v_existing_challenge_id, v_existing_expires_at;
        RETURN;
    END IF;

    v_expires_at := v_now + interval '30 minutes';

    -- A new ChallengeRequestId may replace only an earlier unconsumed,
    -- unrevoked challenge for this exact installation/setup/purpose.
    UPDATE identity.bootstrap_challenges AS c
       SET revoked_at_utc = v_now
     WHERE c.installation_id = p_installation_id
       AND c.purpose = 'OWNER_BOOTSTRAP'
       AND c.revoked_at_utc IS NULL
       AND c.consumed_at_utc IS NULL
       AND (
           c.setup_operation_id = p_setup_operation_id
           OR c.expires_at_utc <= v_now
       );

    INSERT INTO identity.bootstrap_challenges (
        challenge_id,
        installation_id,
        setup_operation_id,
        challenge_request_id,
        purpose,
        operator_sid,
        verifier_digest,
        issue_request_fingerprint,
        expires_at_utc
    )
    VALUES (
        p_challenge_id,
        p_installation_id,
        p_setup_operation_id,
        p_challenge_request_id,
        'OWNER_BOOTSTRAP',
        p_local_sid,
        p_verifier,
        p_request_fingerprint,
        v_expires_at
    );

    RETURN QUERY
    SELECT 'ISSUED'::text, p_challenge_id, v_expires_at;
END;
$o46$;

-- Replace the former email-based Owner profile routine with the mobile-contact
-- contract. The SQL type signature is unchanged; the named parameter is not.
DROP FUNCTION IF EXISTS identity_bootstrap.claim_initial_product_owner_v1(
    uuid, uuid, uuid, text, text, bytea, uuid, text, text, text, text, bytea
);

CREATE OR REPLACE FUNCTION identity_bootstrap.claim_initial_product_owner_v1(
    p_installation_id uuid,
    p_setup_operation_id uuid,
    p_challenge_id uuid,
    p_local_sid text,
    p_purpose text,
    p_challenge_digest bytea,
    p_account_id uuid,
    p_username text,
    p_password_hash text,
    p_display_name text,
    p_phone_e164 text,
    p_request_fingerprint bytea
)
RETURNS TABLE (
    outcome text,
    account_id uuid,
    receipt_id uuid
)
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $o46$
DECLARE
    v_now timestamptz;
    v_payload bytea;
    v_computed_fingerprint bytea;
    v_existing_receipt_installation_id uuid;
    v_existing_receipt_account_id uuid;
    v_existing_receipt_challenge_id uuid;
    v_existing_receipt_fingerprint_version smallint;
    v_existing_receipt_fingerprint bytea;
    v_challenge_operator_sid text;
    v_challenge_purpose text;
    v_challenge_verifier bytea;
    v_challenge_expires_at timestamptz;
    v_challenge_revoked_at timestamptz;
    v_challenge_consumed_at timestamptz;
    v_rows integer;
BEGIN
    IF p_installation_id IS NULL OR
       p_installation_id = '00000000-0000-0000-0000-000000000000'::uuid OR
       p_setup_operation_id IS NULL OR
       p_setup_operation_id = '00000000-0000-0000-0000-000000000000'::uuid OR
       p_challenge_id IS NULL OR
       p_challenge_id = '00000000-0000-0000-0000-000000000000'::uuid OR
       p_account_id IS NULL OR
       p_account_id = '00000000-0000-0000-0000-000000000000'::uuid THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'O46_INVALID_IDENTIFIER';
    END IF;

    IF p_local_sid IS NULL OR
       p_local_sid !~ '^S-1-5-([0-9]+-)+[0-9]+$' THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'O46_INVALID_LOCAL_SID';
    END IF;

    IF p_purpose IS DISTINCT FROM 'OWNER_BOOTSTRAP' OR
       (p_challenge_digest IS NOT NULL AND pg_catalog.octet_length(p_challenge_digest) <> 32) OR
       p_request_fingerprint IS NULL OR pg_catalog.octet_length(p_request_fingerprint) <> 32 THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'O46_INVALID_CLAIM_PROOF';
    END IF;

    IF p_username IS NULL OR p_username = '' OR
       pg_catalog.octet_length(pg_catalog.convert_to(p_username, 'UTF8')) > 256 OR
       p_password_hash IS NULL OR p_password_hash = '' OR
       pg_catalog.octet_length(pg_catalog.convert_to(p_password_hash, 'UTF8')) > 4096 OR
       p_display_name IS NULL OR p_display_name = '' OR
       pg_catalog.octet_length(pg_catalog.convert_to(p_display_name, 'UTF8')) > 800 OR
       p_phone_e164 IS NULL OR
       pg_catalog.octet_length(pg_catalog.convert_to(p_phone_e164, 'UTF8')) > 16 OR
       p_phone_e164 !~ '^[+]989[0-9]{9}
    END IF;

    -- Recompute the v2 fingerprint in PostgreSQL 18 from the exact stored
    -- username, display name, canonical E.164 mobile and password hash.
    -- UUIDs use RFC 4122 wire order;
    -- text lengths and the version fields are unsigned big-endian.
    v_payload :=
        pg_catalog.convert_to('MDGSM-O46-OWNER-CLAIM-FP-V2', 'UTF8') ||
        pg_catalog.int2send(1::smallint) ||
        pg_catalog.uuid_send(p_installation_id) ||
        pg_catalog.uuid_send(p_setup_operation_id) ||
        pg_catalog.uuid_send(p_account_id) ||
        pg_catalog.int4send(pg_catalog.octet_length(pg_catalog.convert_to(p_username, 'UTF8'))) ||
        pg_catalog.convert_to(p_username, 'UTF8') ||
        pg_catalog.int4send(pg_catalog.octet_length(pg_catalog.convert_to(p_display_name, 'UTF8'))) ||
        pg_catalog.convert_to(p_display_name, 'UTF8') ||
        pg_catalog.int4send(pg_catalog.octet_length(pg_catalog.convert_to(p_phone_e164, 'UTF8'))) ||
        pg_catalog.convert_to(p_phone_e164, 'UTF8') ||
        pg_catalog.int4send(pg_catalog.octet_length(pg_catalog.convert_to(p_password_hash, 'UTF8'))) ||
        pg_catalog.convert_to(p_password_hash, 'UTF8') ||
        pg_catalog.int2send(1::smallint);

    v_computed_fingerprint := pg_catalog.sha256(v_payload);
    IF v_computed_fingerprint IS DISTINCT FROM p_request_fingerprint THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'O46_CLAIM_FINGERPRINT_MISMATCH';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(
            'MDGSM-O46-BOOTSTRAP-V1:' || p_installation_id::text,
            0
        )
    );

    v_now := pg_catalog.clock_timestamp();

    -- Lock and validate the exact Challenge for both first-claim and replay.
    SELECT
        c.operator_sid,
        c.purpose,
        c.verifier_digest,
        c.expires_at_utc,
        c.revoked_at_utc,
        c.consumed_at_utc
    INTO
        v_challenge_operator_sid,
        v_challenge_purpose,
        v_challenge_verifier,
        v_challenge_expires_at,
        v_challenge_revoked_at,
        v_challenge_consumed_at
    FROM identity.bootstrap_challenges AS c
    WHERE c.challenge_id = p_challenge_id
      AND c.installation_id = p_installation_id
      AND c.setup_operation_id = p_setup_operation_id
    FOR UPDATE;

    IF NOT FOUND OR
       v_challenge_operator_sid IS DISTINCT FROM p_local_sid OR
       v_challenge_purpose IS DISTINCT FROM 'OWNER_BOOTSTRAP' THEN
        RAISE EXCEPTION USING ERRCODE = '28000', MESSAGE = 'O46_CHALLENGE_BINDING_INVALID';
    END IF;

    SELECT
        o.installation_id,
        o.account_id,
        o.challenge_id,
        o.payload_fingerprint_version,
        o.payload_fingerprint
    INTO
        v_existing_receipt_installation_id,
        v_existing_receipt_account_id,
        v_existing_receipt_challenge_id,
        v_existing_receipt_fingerprint_version,
        v_existing_receipt_fingerprint
    FROM identity.bootstrap_operations AS o
    WHERE o.setup_operation_id = p_setup_operation_id;

    IF p_challenge_digest IS NULL THEN
        -- A NULL digest is a recovery-only marker. It is never a challenge
        -- proof and cannot create an Owner. This branch is serialized by the
        -- same InstallationId advisory lock as Issue and normal Claim.
        IF FOUND THEN
            IF v_existing_receipt_installation_id IS DISTINCT FROM p_installation_id OR
               v_existing_receipt_account_id IS DISTINCT FROM p_account_id OR
               v_existing_receipt_challenge_id IS DISTINCT FROM p_challenge_id OR
               v_existing_receipt_fingerprint_version IS DISTINCT FROM 1 OR
               v_existing_receipt_fingerprint IS DISTINCT FROM v_computed_fingerprint OR
               v_challenge_consumed_at IS NULL OR
               v_challenge_revoked_at IS NOT NULL THEN
                RAISE EXCEPTION USING ERRCODE = '23505', MESSAGE = 'O46_COLD_RECOVERY_RECEIPT_CONFLICT';
            END IF;

            IF NOT EXISTS (
                SELECT 1 FROM identity.product_owner_bindings AS b
                WHERE b.installation_id = p_installation_id
                  AND b.account_id = p_account_id
                  AND b.setup_operation_id = p_setup_operation_id
            ) THEN
                RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'O46_COLD_RECOVERY_BINDING_MISSING';
            END IF;

            RETURN QUERY
            SELECT 'COMMITTED_MATCH'::text, p_account_id, p_setup_operation_id;
            RETURN;
        END IF;

        -- Account, receipt, challenge consumption and binding are atomic.
        -- Any partial trace is a conflict, never evidence of a safe retry.
        IF v_challenge_consumed_at IS NOT NULL OR EXISTS (
            SELECT 1 FROM identity.product_owner_bindings AS b
            WHERE b.installation_id = p_installation_id
               OR b.account_id = p_account_id
               OR b.setup_operation_id = p_setup_operation_id
        ) OR EXISTS (
            SELECT 1 FROM identity.accounts AS a
            WHERE a.is_bootstrap_account = TRUE
        ) THEN
            RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'O46_COLD_RECOVERY_PARTIAL_OR_CONFLICTING_STATE';
        END IF;

        UPDATE identity.bootstrap_challenges AS c
           SET revoked_at_utc = COALESCE(c.revoked_at_utc, v_now)
         WHERE c.challenge_id = p_challenge_id
           AND c.installation_id = p_installation_id
           AND c.setup_operation_id = p_setup_operation_id
           AND c.operator_sid = p_local_sid
           AND c.purpose = 'OWNER_BOOTSTRAP'
           AND c.consumed_at_utc IS NULL;

        GET DIAGNOSTICS v_rows = ROW_COUNT;
        IF v_rows <> 1 THEN
            RAISE EXCEPTION USING ERRCODE = '40001', MESSAGE = 'O46_COLD_RECOVERY_CHALLENGE_REVOCATION_RACE';
        END IF;

        RETURN QUERY
        SELECT 'NOT_COMMITTED_REVOKED'::text, p_account_id, NULL::uuid;
        RETURN;
    END IF;

    IF v_challenge_verifier IS DISTINCT FROM p_challenge_digest OR
       v_challenge_revoked_at IS NOT NULL THEN
        RAISE EXCEPTION USING ERRCODE = '28000', MESSAGE = 'O46_CHALLENGE_BINDING_INVALID';
    END IF;

    IF FOUND THEN
        IF v_existing_receipt_installation_id IS DISTINCT FROM p_installation_id OR
           v_existing_receipt_account_id IS DISTINCT FROM p_account_id OR
           v_existing_receipt_challenge_id IS DISTINCT FROM p_challenge_id OR
           v_existing_receipt_fingerprint_version IS DISTINCT FROM 1 OR
           v_existing_receipt_fingerprint IS DISTINCT FROM v_computed_fingerprint OR
           v_challenge_consumed_at IS NULL THEN
            RAISE EXCEPTION USING ERRCODE = '23505', MESSAGE = 'O46_CLAIM_REPLAY_CONFLICT';
        END IF;

        IF NOT EXISTS (
            SELECT 1
            FROM identity.product_owner_bindings AS b
            WHERE b.installation_id = p_installation_id
              AND b.account_id = p_account_id
              AND b.setup_operation_id = p_setup_operation_id
        ) THEN
            RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'O46_CLAIM_RECEIPT_BINDING_INCONSISTENT';
        END IF;

        RETURN QUERY
        SELECT 'COMMITTED_MATCH'::text, p_account_id, p_setup_operation_id;
        RETURN;
    END IF;

    IF v_challenge_consumed_at IS NOT NULL OR v_challenge_expires_at <= v_now THEN
        RAISE EXCEPTION USING ERRCODE = '28000', MESSAGE = 'O46_CHALLENGE_EXPIRED_OR_CONSUMED';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM identity.product_owner_bindings AS b
        WHERE b.installation_id = p_installation_id
           OR b.account_id = p_account_id
           OR b.setup_operation_id = p_setup_operation_id
    ) THEN
        RAISE EXCEPTION USING ERRCODE = '23505', MESSAGE = 'O46_OWNER_BINDING_ALREADY_EXISTS';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM identity.accounts AS a
        WHERE a.is_bootstrap_account = TRUE
    ) THEN
        RAISE EXCEPTION USING ERRCODE = '23505', MESSAGE = 'O46_BOOTSTRAP_ACCOUNT_ALREADY_EXISTS';
    END IF;

    -- The following writes are one PostgreSQL transaction: Account,
    -- challenge consumption, immutable binding, append-only receipt, audit.
    INSERT INTO identity.accounts (
        account_id,
        login_name,
        login_name_normalized,
        password_hash,
        password_hash_version,
        must_change_password,
        is_enabled,
        is_bootstrap_account,
        email,
        phone_e164,
        display_name
    )
    VALUES (
        p_account_id,
        p_username,
        p_username,
        p_password_hash,
        1,
        FALSE,
        TRUE,
        TRUE,
        NULL,
        p_phone_e164,
        p_display_name
    );

    UPDATE identity.bootstrap_challenges AS c
       SET consumed_at_utc = v_now
     WHERE c.challenge_id = p_challenge_id
       AND c.installation_id = p_installation_id
       AND c.setup_operation_id = p_setup_operation_id
       AND c.operator_sid = p_local_sid
       AND c.purpose = 'OWNER_BOOTSTRAP'
       AND c.verifier_digest = p_challenge_digest
       AND c.revoked_at_utc IS NULL
       AND c.consumed_at_utc IS NULL
       AND c.expires_at_utc > v_now;

    GET DIAGNOSTICS v_rows = ROW_COUNT;
    IF v_rows <> 1 THEN
        RAISE EXCEPTION USING ERRCODE = '40001', MESSAGE = 'O46_CHALLENGE_CONSUMPTION_RACE';
    END IF;

    INSERT INTO identity.product_owner_bindings (
        installation_id,
        account_id,
        setup_operation_id
    )
    VALUES (
        p_installation_id,
        p_account_id,
        p_setup_operation_id
    );

    INSERT INTO identity.bootstrap_operations (
        setup_operation_id,
        installation_id,
        account_id,
        challenge_id,
        payload_fingerprint_version,
        payload_fingerprint
    )
    VALUES (
        p_setup_operation_id,
        p_installation_id,
        p_account_id,
        p_challenge_id,
        1,
        v_computed_fingerprint
    );

    INSERT INTO identity.security_audit_events (
        event_id,
        occurred_at_utc,
        actor_account_id,
        subject_account_id,
        event_type,
        outcome,
        correlation_id,
        details
    )
    VALUES (
        pg_catalog.gen_random_uuid(),
        v_now,
        NULL,
        p_account_id,
        'ProductOwnerBootstrapClaimed',
        'SUCCESS',
        p_setup_operation_id::text,
        pg_catalog.jsonb_build_object(
            'installationId', p_installation_id::text,
            'setupOperationId', p_setup_operation_id::text,
            'challengeId', p_challenge_id::text,
            'payloadFingerprintVersion', 1
        )
    );

    RETURN QUERY
    SELECT 'CLAIMED_NOW'::text, p_account_id, p_setup_operation_id;
END;
$o46$;
 THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'O46_INVALID_OWNER_PROFILE';
    END IF;

    -- Recompute the v1 fingerprint in PostgreSQL 18 from the exact stored
    -- username/profile/password-hash values. UUIDs use RFC 4122 wire order;
    -- text lengths and the version fields are unsigned big-endian.
    v_payload :=
        pg_catalog.convert_to('MDGSM-O46-OWNER-CLAIM-FP', 'UTF8') ||
        pg_catalog.int2send(1::smallint) ||
        pg_catalog.uuid_send(p_installation_id) ||
        pg_catalog.uuid_send(p_setup_operation_id) ||
        pg_catalog.uuid_send(p_account_id) ||
        pg_catalog.int4send(pg_catalog.octet_length(pg_catalog.convert_to(p_username, 'UTF8'))) ||
        pg_catalog.convert_to(p_username, 'UTF8') ||
        pg_catalog.int4send(pg_catalog.octet_length(pg_catalog.convert_to(p_display_name, 'UTF8'))) ||
        pg_catalog.convert_to(p_display_name, 'UTF8') ||
        pg_catalog.int4send(pg_catalog.octet_length(pg_catalog.convert_to(p_phone_e164, 'UTF8'))) ||
        pg_catalog.convert_to(p_phone_e164, 'UTF8') ||
        pg_catalog.int4send(pg_catalog.octet_length(pg_catalog.convert_to(p_password_hash, 'UTF8'))) ||
        pg_catalog.convert_to(p_password_hash, 'UTF8') ||
        pg_catalog.int2send(1::smallint);

    v_computed_fingerprint := pg_catalog.sha256(v_payload);
    IF v_computed_fingerprint IS DISTINCT FROM p_request_fingerprint THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'O46_CLAIM_FINGERPRINT_MISMATCH';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(
            'MDGSM-O46-BOOTSTRAP-V1:' || p_installation_id::text,
            0
        )
    );

    v_now := pg_catalog.clock_timestamp();

    -- Lock and validate the exact Challenge for both first-claim and replay.
    SELECT
        c.operator_sid,
        c.purpose,
        c.verifier_digest,
        c.expires_at_utc,
        c.revoked_at_utc,
        c.consumed_at_utc
    INTO
        v_challenge_operator_sid,
        v_challenge_purpose,
        v_challenge_verifier,
        v_challenge_expires_at,
        v_challenge_revoked_at,
        v_challenge_consumed_at
    FROM identity.bootstrap_challenges AS c
    WHERE c.challenge_id = p_challenge_id
      AND c.installation_id = p_installation_id
      AND c.setup_operation_id = p_setup_operation_id
    FOR UPDATE;

    IF NOT FOUND OR
       v_challenge_operator_sid IS DISTINCT FROM p_local_sid OR
       v_challenge_purpose IS DISTINCT FROM 'OWNER_BOOTSTRAP' THEN
        RAISE EXCEPTION USING ERRCODE = '28000', MESSAGE = 'O46_CHALLENGE_BINDING_INVALID';
    END IF;

    SELECT
        o.installation_id,
        o.account_id,
        o.challenge_id,
        o.payload_fingerprint_version,
        o.payload_fingerprint
    INTO
        v_existing_receipt_installation_id,
        v_existing_receipt_account_id,
        v_existing_receipt_challenge_id,
        v_existing_receipt_fingerprint_version,
        v_existing_receipt_fingerprint
    FROM identity.bootstrap_operations AS o
    WHERE o.setup_operation_id = p_setup_operation_id;

    IF p_challenge_digest IS NULL THEN
        -- A NULL digest is a recovery-only marker. It is never a challenge
        -- proof and cannot create an Owner. This branch is serialized by the
        -- same InstallationId advisory lock as Issue and normal Claim.
        IF FOUND THEN
            IF v_existing_receipt_installation_id IS DISTINCT FROM p_installation_id OR
               v_existing_receipt_account_id IS DISTINCT FROM p_account_id OR
               v_existing_receipt_challenge_id IS DISTINCT FROM p_challenge_id OR
               v_existing_receipt_fingerprint_version IS DISTINCT FROM 1 OR
               v_existing_receipt_fingerprint IS DISTINCT FROM v_computed_fingerprint OR
               v_challenge_consumed_at IS NULL OR
               v_challenge_revoked_at IS NOT NULL THEN
                RAISE EXCEPTION USING ERRCODE = '23505', MESSAGE = 'O46_COLD_RECOVERY_RECEIPT_CONFLICT';
            END IF;

            IF NOT EXISTS (
                SELECT 1 FROM identity.product_owner_bindings AS b
                WHERE b.installation_id = p_installation_id
                  AND b.account_id = p_account_id
                  AND b.setup_operation_id = p_setup_operation_id
            ) THEN
                RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'O46_COLD_RECOVERY_BINDING_MISSING';
            END IF;

            RETURN QUERY
            SELECT 'COMMITTED_MATCH'::text, p_account_id, p_setup_operation_id;
            RETURN;
        END IF;

        -- Account, receipt, challenge consumption and binding are atomic.
        -- Any partial trace is a conflict, never evidence of a safe retry.
        IF v_challenge_consumed_at IS NOT NULL OR EXISTS (
            SELECT 1 FROM identity.product_owner_bindings AS b
            WHERE b.installation_id = p_installation_id
               OR b.account_id = p_account_id
               OR b.setup_operation_id = p_setup_operation_id
        ) OR EXISTS (
            SELECT 1 FROM identity.accounts AS a
            WHERE a.is_bootstrap_account = TRUE
        ) THEN
            RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'O46_COLD_RECOVERY_PARTIAL_OR_CONFLICTING_STATE';
        END IF;

        UPDATE identity.bootstrap_challenges AS c
           SET revoked_at_utc = COALESCE(c.revoked_at_utc, v_now)
         WHERE c.challenge_id = p_challenge_id
           AND c.installation_id = p_installation_id
           AND c.setup_operation_id = p_setup_operation_id
           AND c.operator_sid = p_local_sid
           AND c.purpose = 'OWNER_BOOTSTRAP'
           AND c.consumed_at_utc IS NULL;

        GET DIAGNOSTICS v_rows = ROW_COUNT;
        IF v_rows <> 1 THEN
            RAISE EXCEPTION USING ERRCODE = '40001', MESSAGE = 'O46_COLD_RECOVERY_CHALLENGE_REVOCATION_RACE';
        END IF;

        RETURN QUERY
        SELECT 'NOT_COMMITTED_REVOKED'::text, p_account_id, NULL::uuid;
        RETURN;
    END IF;

    IF v_challenge_verifier IS DISTINCT FROM p_challenge_digest OR
       v_challenge_revoked_at IS NOT NULL THEN
        RAISE EXCEPTION USING ERRCODE = '28000', MESSAGE = 'O46_CHALLENGE_BINDING_INVALID';
    END IF;

    IF FOUND THEN
        IF v_existing_receipt_installation_id IS DISTINCT FROM p_installation_id OR
           v_existing_receipt_account_id IS DISTINCT FROM p_account_id OR
           v_existing_receipt_challenge_id IS DISTINCT FROM p_challenge_id OR
           v_existing_receipt_fingerprint_version IS DISTINCT FROM 1 OR
           v_existing_receipt_fingerprint IS DISTINCT FROM v_computed_fingerprint OR
           v_challenge_consumed_at IS NULL THEN
            RAISE EXCEPTION USING ERRCODE = '23505', MESSAGE = 'O46_CLAIM_REPLAY_CONFLICT';
        END IF;

        IF NOT EXISTS (
            SELECT 1
            FROM identity.product_owner_bindings AS b
            WHERE b.installation_id = p_installation_id
              AND b.account_id = p_account_id
              AND b.setup_operation_id = p_setup_operation_id
        ) THEN
            RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'O46_CLAIM_RECEIPT_BINDING_INCONSISTENT';
        END IF;

        RETURN QUERY
        SELECT 'COMMITTED_MATCH'::text, p_account_id, p_setup_operation_id;
        RETURN;
    END IF;

    IF v_challenge_consumed_at IS NOT NULL OR v_challenge_expires_at <= v_now THEN
        RAISE EXCEPTION USING ERRCODE = '28000', MESSAGE = 'O46_CHALLENGE_EXPIRED_OR_CONSUMED';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM identity.product_owner_bindings AS b
        WHERE b.installation_id = p_installation_id
           OR b.account_id = p_account_id
           OR b.setup_operation_id = p_setup_operation_id
    ) THEN
        RAISE EXCEPTION USING ERRCODE = '23505', MESSAGE = 'O46_OWNER_BINDING_ALREADY_EXISTS';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM identity.accounts AS a
        WHERE a.is_bootstrap_account = TRUE
    ) THEN
        RAISE EXCEPTION USING ERRCODE = '23505', MESSAGE = 'O46_BOOTSTRAP_ACCOUNT_ALREADY_EXISTS';
    END IF;

    -- The following writes are one PostgreSQL transaction: Account,
    -- challenge consumption, immutable binding, append-only receipt, audit.
    INSERT INTO identity.accounts (
        account_id,
        login_name,
        login_name_normalized,
        password_hash,
        password_hash_version,
        must_change_password,
        is_enabled,
        is_bootstrap_account,
        email,
        display_name
    )
    VALUES (
        p_account_id,
        p_username,
        p_username,
        p_password_hash,
        1,
        FALSE,
        TRUE,
        TRUE,
        p_phone_e164,
        p_display_name
    );

    UPDATE identity.bootstrap_challenges AS c
       SET consumed_at_utc = v_now
     WHERE c.challenge_id = p_challenge_id
       AND c.installation_id = p_installation_id
       AND c.setup_operation_id = p_setup_operation_id
       AND c.operator_sid = p_local_sid
       AND c.purpose = 'OWNER_BOOTSTRAP'
       AND c.verifier_digest = p_challenge_digest
       AND c.revoked_at_utc IS NULL
       AND c.consumed_at_utc IS NULL
       AND c.expires_at_utc > v_now;

    GET DIAGNOSTICS v_rows = ROW_COUNT;
    IF v_rows <> 1 THEN
        RAISE EXCEPTION USING ERRCODE = '40001', MESSAGE = 'O46_CHALLENGE_CONSUMPTION_RACE';
    END IF;

    INSERT INTO identity.product_owner_bindings (
        installation_id,
        account_id,
        setup_operation_id
    )
    VALUES (
        p_installation_id,
        p_account_id,
        p_setup_operation_id
    );

    INSERT INTO identity.bootstrap_operations (
        setup_operation_id,
        installation_id,
        account_id,
        challenge_id,
        payload_fingerprint_version,
        payload_fingerprint
    )
    VALUES (
        p_setup_operation_id,
        p_installation_id,
        p_account_id,
        p_challenge_id,
        1,
        v_computed_fingerprint
    );

    INSERT INTO identity.security_audit_events (
        event_id,
        occurred_at_utc,
        actor_account_id,
        subject_account_id,
        event_type,
        outcome,
        correlation_id,
        details
    )
    VALUES (
        pg_catalog.gen_random_uuid(),
        v_now,
        NULL,
        p_account_id,
        'ProductOwnerBootstrapClaimed',
        'SUCCESS',
        p_setup_operation_id::text,
        pg_catalog.jsonb_build_object(
            'installationId', p_installation_id::text,
            'setupOperationId', p_setup_operation_id::text,
            'challengeId', p_challenge_id::text,
            'payloadFingerprintVersion', 1
        )
    );

    RETURN QUERY
    SELECT 'CLAIMED_NOW'::text, p_account_id, p_setup_operation_id;
END;
$o46$;
 THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'O46_INVALID_OWNER_PROFILE';
    END IF;

    -- Recompute the v2 fingerprint in PostgreSQL 18 from the exact stored
    -- username, display name, canonical E.164 mobile and password hash.
    -- UUIDs use RFC 4122 wire order;
    -- text lengths and the version fields are unsigned big-endian.
    v_payload :=
        pg_catalog.convert_to('MDGSM-O46-OWNER-CLAIM-FP-V2', 'UTF8') ||
        pg_catalog.int2send(1::smallint) ||
        pg_catalog.uuid_send(p_installation_id) ||
        pg_catalog.uuid_send(p_setup_operation_id) ||
        pg_catalog.uuid_send(p_account_id) ||
        pg_catalog.int4send(pg_catalog.octet_length(pg_catalog.convert_to(p_username, 'UTF8'))) ||
        pg_catalog.convert_to(p_username, 'UTF8') ||
        pg_catalog.int4send(pg_catalog.octet_length(pg_catalog.convert_to(p_display_name, 'UTF8'))) ||
        pg_catalog.convert_to(p_display_name, 'UTF8') ||
        pg_catalog.int4send(pg_catalog.octet_length(pg_catalog.convert_to(p_phone_e164, 'UTF8'))) ||
        pg_catalog.convert_to(p_phone_e164, 'UTF8') ||
        pg_catalog.int4send(pg_catalog.octet_length(pg_catalog.convert_to(p_password_hash, 'UTF8'))) ||
        pg_catalog.convert_to(p_password_hash, 'UTF8') ||
        pg_catalog.int2send(1::smallint);

    v_computed_fingerprint := pg_catalog.sha256(v_payload);
    IF v_computed_fingerprint IS DISTINCT FROM p_request_fingerprint THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'O46_CLAIM_FINGERPRINT_MISMATCH';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(
            'MDGSM-O46-BOOTSTRAP-V1:' || p_installation_id::text,
            0
        )
    );

    v_now := pg_catalog.clock_timestamp();

    -- Lock and validate the exact Challenge for both first-claim and replay.
    SELECT
        c.operator_sid,
        c.purpose,
        c.verifier_digest,
        c.expires_at_utc,
        c.revoked_at_utc,
        c.consumed_at_utc
    INTO
        v_challenge_operator_sid,
        v_challenge_purpose,
        v_challenge_verifier,
        v_challenge_expires_at,
        v_challenge_revoked_at,
        v_challenge_consumed_at
    FROM identity.bootstrap_challenges AS c
    WHERE c.challenge_id = p_challenge_id
      AND c.installation_id = p_installation_id
      AND c.setup_operation_id = p_setup_operation_id
    FOR UPDATE;

    IF NOT FOUND OR
       v_challenge_operator_sid IS DISTINCT FROM p_local_sid OR
       v_challenge_purpose IS DISTINCT FROM 'OWNER_BOOTSTRAP' THEN
        RAISE EXCEPTION USING ERRCODE = '28000', MESSAGE = 'O46_CHALLENGE_BINDING_INVALID';
    END IF;

    SELECT
        o.installation_id,
        o.account_id,
        o.challenge_id,
        o.payload_fingerprint_version,
        o.payload_fingerprint
    INTO
        v_existing_receipt_installation_id,
        v_existing_receipt_account_id,
        v_existing_receipt_challenge_id,
        v_existing_receipt_fingerprint_version,
        v_existing_receipt_fingerprint
    FROM identity.bootstrap_operations AS o
    WHERE o.setup_operation_id = p_setup_operation_id;

    IF p_challenge_digest IS NULL THEN
        -- A NULL digest is a recovery-only marker. It is never a challenge
        -- proof and cannot create an Owner. This branch is serialized by the
        -- same InstallationId advisory lock as Issue and normal Claim.
        IF FOUND THEN
            IF v_existing_receipt_installation_id IS DISTINCT FROM p_installation_id OR
               v_existing_receipt_account_id IS DISTINCT FROM p_account_id OR
               v_existing_receipt_challenge_id IS DISTINCT FROM p_challenge_id OR
               v_existing_receipt_fingerprint_version IS DISTINCT FROM 1 OR
               v_existing_receipt_fingerprint IS DISTINCT FROM v_computed_fingerprint OR
               v_challenge_consumed_at IS NULL OR
               v_challenge_revoked_at IS NOT NULL THEN
                RAISE EXCEPTION USING ERRCODE = '23505', MESSAGE = 'O46_COLD_RECOVERY_RECEIPT_CONFLICT';
            END IF;

            IF NOT EXISTS (
                SELECT 1 FROM identity.product_owner_bindings AS b
                WHERE b.installation_id = p_installation_id
                  AND b.account_id = p_account_id
                  AND b.setup_operation_id = p_setup_operation_id
            ) THEN
                RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'O46_COLD_RECOVERY_BINDING_MISSING';
            END IF;

            RETURN QUERY
            SELECT 'COMMITTED_MATCH'::text, p_account_id, p_setup_operation_id;
            RETURN;
        END IF;

        -- Account, receipt, challenge consumption and binding are atomic.
        -- Any partial trace is a conflict, never evidence of a safe retry.
        IF v_challenge_consumed_at IS NOT NULL OR EXISTS (
            SELECT 1 FROM identity.product_owner_bindings AS b
            WHERE b.installation_id = p_installation_id
               OR b.account_id = p_account_id
               OR b.setup_operation_id = p_setup_operation_id
        ) OR EXISTS (
            SELECT 1 FROM identity.accounts AS a
            WHERE a.is_bootstrap_account = TRUE
        ) THEN
            RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'O46_COLD_RECOVERY_PARTIAL_OR_CONFLICTING_STATE';
        END IF;

        UPDATE identity.bootstrap_challenges AS c
           SET revoked_at_utc = COALESCE(c.revoked_at_utc, v_now)
         WHERE c.challenge_id = p_challenge_id
           AND c.installation_id = p_installation_id
           AND c.setup_operation_id = p_setup_operation_id
           AND c.operator_sid = p_local_sid
           AND c.purpose = 'OWNER_BOOTSTRAP'
           AND c.consumed_at_utc IS NULL;

        GET DIAGNOSTICS v_rows = ROW_COUNT;
        IF v_rows <> 1 THEN
            RAISE EXCEPTION USING ERRCODE = '40001', MESSAGE = 'O46_COLD_RECOVERY_CHALLENGE_REVOCATION_RACE';
        END IF;

        RETURN QUERY
        SELECT 'NOT_COMMITTED_REVOKED'::text, p_account_id, NULL::uuid;
        RETURN;
    END IF;

    IF v_challenge_verifier IS DISTINCT FROM p_challenge_digest OR
       v_challenge_revoked_at IS NOT NULL THEN
        RAISE EXCEPTION USING ERRCODE = '28000', MESSAGE = 'O46_CHALLENGE_BINDING_INVALID';
    END IF;

    IF FOUND THEN
        IF v_existing_receipt_installation_id IS DISTINCT FROM p_installation_id OR
           v_existing_receipt_account_id IS DISTINCT FROM p_account_id OR
           v_existing_receipt_challenge_id IS DISTINCT FROM p_challenge_id OR
           v_existing_receipt_fingerprint_version IS DISTINCT FROM 1 OR
           v_existing_receipt_fingerprint IS DISTINCT FROM v_computed_fingerprint OR
           v_challenge_consumed_at IS NULL THEN
            RAISE EXCEPTION USING ERRCODE = '23505', MESSAGE = 'O46_CLAIM_REPLAY_CONFLICT';
        END IF;

        IF NOT EXISTS (
            SELECT 1
            FROM identity.product_owner_bindings AS b
            WHERE b.installation_id = p_installation_id
              AND b.account_id = p_account_id
              AND b.setup_operation_id = p_setup_operation_id
        ) THEN
            RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'O46_CLAIM_RECEIPT_BINDING_INCONSISTENT';
        END IF;

        RETURN QUERY
        SELECT 'COMMITTED_MATCH'::text, p_account_id, p_setup_operation_id;
        RETURN;
    END IF;

    IF v_challenge_consumed_at IS NOT NULL OR v_challenge_expires_at <= v_now THEN
        RAISE EXCEPTION USING ERRCODE = '28000', MESSAGE = 'O46_CHALLENGE_EXPIRED_OR_CONSUMED';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM identity.product_owner_bindings AS b
        WHERE b.installation_id = p_installation_id
           OR b.account_id = p_account_id
           OR b.setup_operation_id = p_setup_operation_id
    ) THEN
        RAISE EXCEPTION USING ERRCODE = '23505', MESSAGE = 'O46_OWNER_BINDING_ALREADY_EXISTS';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM identity.accounts AS a
        WHERE a.is_bootstrap_account = TRUE
    ) THEN
        RAISE EXCEPTION USING ERRCODE = '23505', MESSAGE = 'O46_BOOTSTRAP_ACCOUNT_ALREADY_EXISTS';
    END IF;

    -- The following writes are one PostgreSQL transaction: Account,
    -- challenge consumption, immutable binding, append-only receipt, audit.
    INSERT INTO identity.accounts (
        account_id,
        login_name,
        login_name_normalized,
        password_hash,
        password_hash_version,
        must_change_password,
        is_enabled,
        is_bootstrap_account,
        email,
        phone_e164,
        display_name
    )
    VALUES (
        p_account_id,
        p_username,
        p_username,
        p_password_hash,
        1,
        FALSE,
        TRUE,
        TRUE,
        NULL,
        p_phone_e164,
        p_display_name
    );

    UPDATE identity.bootstrap_challenges AS c
       SET consumed_at_utc = v_now
     WHERE c.challenge_id = p_challenge_id
       AND c.installation_id = p_installation_id
       AND c.setup_operation_id = p_setup_operation_id
       AND c.operator_sid = p_local_sid
       AND c.purpose = 'OWNER_BOOTSTRAP'
       AND c.verifier_digest = p_challenge_digest
       AND c.revoked_at_utc IS NULL
       AND c.consumed_at_utc IS NULL
       AND c.expires_at_utc > v_now;

    GET DIAGNOSTICS v_rows = ROW_COUNT;
    IF v_rows <> 1 THEN
        RAISE EXCEPTION USING ERRCODE = '40001', MESSAGE = 'O46_CHALLENGE_CONSUMPTION_RACE';
    END IF;

    INSERT INTO identity.product_owner_bindings (
        installation_id,
        account_id,
        setup_operation_id
    )
    VALUES (
        p_installation_id,
        p_account_id,
        p_setup_operation_id
    );

    INSERT INTO identity.bootstrap_operations (
        setup_operation_id,
        installation_id,
        account_id,
        challenge_id,
        payload_fingerprint_version,
        payload_fingerprint
    )
    VALUES (
        p_setup_operation_id,
        p_installation_id,
        p_account_id,
        p_challenge_id,
        1,
        v_computed_fingerprint
    );

    INSERT INTO identity.security_audit_events (
        event_id,
        occurred_at_utc,
        actor_account_id,
        subject_account_id,
        event_type,
        outcome,
        correlation_id,
        details
    )
    VALUES (
        pg_catalog.gen_random_uuid(),
        v_now,
        NULL,
        p_account_id,
        'ProductOwnerBootstrapClaimed',
        'SUCCESS',
        p_setup_operation_id::text,
        pg_catalog.jsonb_build_object(
            'installationId', p_installation_id::text,
            'setupOperationId', p_setup_operation_id::text,
            'challengeId', p_challenge_id::text,
            'payloadFingerprintVersion', 1
        )
    );

    RETURN QUERY
    SELECT 'CLAIMED_NOW'::text, p_account_id, p_setup_operation_id;
END;
$o46$;
 THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'O46_INVALID_OWNER_PROFILE';
    END IF;

    -- Recompute the v1 fingerprint in PostgreSQL 18 from the exact stored
    -- username/profile/password-hash values. UUIDs use RFC 4122 wire order;
    -- text lengths and the version fields are unsigned big-endian.
    v_payload :=
        pg_catalog.convert_to('MDGSM-O46-OWNER-CLAIM-FP', 'UTF8') ||
        pg_catalog.int2send(1::smallint) ||
        pg_catalog.uuid_send(p_installation_id) ||
        pg_catalog.uuid_send(p_setup_operation_id) ||
        pg_catalog.uuid_send(p_account_id) ||
        pg_catalog.int4send(pg_catalog.octet_length(pg_catalog.convert_to(p_username, 'UTF8'))) ||
        pg_catalog.convert_to(p_username, 'UTF8') ||
        pg_catalog.int4send(pg_catalog.octet_length(pg_catalog.convert_to(p_display_name, 'UTF8'))) ||
        pg_catalog.convert_to(p_display_name, 'UTF8') ||
        pg_catalog.int4send(pg_catalog.octet_length(pg_catalog.convert_to(p_phone_e164, 'UTF8'))) ||
        pg_catalog.convert_to(p_phone_e164, 'UTF8') ||
        pg_catalog.int4send(pg_catalog.octet_length(pg_catalog.convert_to(p_password_hash, 'UTF8'))) ||
        pg_catalog.convert_to(p_password_hash, 'UTF8') ||
        pg_catalog.int2send(1::smallint);

    v_computed_fingerprint := pg_catalog.sha256(v_payload);
    IF v_computed_fingerprint IS DISTINCT FROM p_request_fingerprint THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'O46_CLAIM_FINGERPRINT_MISMATCH';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(
            'MDGSM-O46-BOOTSTRAP-V1:' || p_installation_id::text,
            0
        )
    );

    v_now := pg_catalog.clock_timestamp();

    -- Lock and validate the exact Challenge for both first-claim and replay.
    SELECT
        c.operator_sid,
        c.purpose,
        c.verifier_digest,
        c.expires_at_utc,
        c.revoked_at_utc,
        c.consumed_at_utc
    INTO
        v_challenge_operator_sid,
        v_challenge_purpose,
        v_challenge_verifier,
        v_challenge_expires_at,
        v_challenge_revoked_at,
        v_challenge_consumed_at
    FROM identity.bootstrap_challenges AS c
    WHERE c.challenge_id = p_challenge_id
      AND c.installation_id = p_installation_id
      AND c.setup_operation_id = p_setup_operation_id
    FOR UPDATE;

    IF NOT FOUND OR
       v_challenge_operator_sid IS DISTINCT FROM p_local_sid OR
       v_challenge_purpose IS DISTINCT FROM 'OWNER_BOOTSTRAP' THEN
        RAISE EXCEPTION USING ERRCODE = '28000', MESSAGE = 'O46_CHALLENGE_BINDING_INVALID';
    END IF;

    SELECT
        o.installation_id,
        o.account_id,
        o.challenge_id,
        o.payload_fingerprint_version,
        o.payload_fingerprint
    INTO
        v_existing_receipt_installation_id,
        v_existing_receipt_account_id,
        v_existing_receipt_challenge_id,
        v_existing_receipt_fingerprint_version,
        v_existing_receipt_fingerprint
    FROM identity.bootstrap_operations AS o
    WHERE o.setup_operation_id = p_setup_operation_id;

    IF p_challenge_digest IS NULL THEN
        -- A NULL digest is a recovery-only marker. It is never a challenge
        -- proof and cannot create an Owner. This branch is serialized by the
        -- same InstallationId advisory lock as Issue and normal Claim.
        IF FOUND THEN
            IF v_existing_receipt_installation_id IS DISTINCT FROM p_installation_id OR
               v_existing_receipt_account_id IS DISTINCT FROM p_account_id OR
               v_existing_receipt_challenge_id IS DISTINCT FROM p_challenge_id OR
               v_existing_receipt_fingerprint_version IS DISTINCT FROM 1 OR
               v_existing_receipt_fingerprint IS DISTINCT FROM v_computed_fingerprint OR
               v_challenge_consumed_at IS NULL OR
               v_challenge_revoked_at IS NOT NULL THEN
                RAISE EXCEPTION USING ERRCODE = '23505', MESSAGE = 'O46_COLD_RECOVERY_RECEIPT_CONFLICT';
            END IF;

            IF NOT EXISTS (
                SELECT 1 FROM identity.product_owner_bindings AS b
                WHERE b.installation_id = p_installation_id
                  AND b.account_id = p_account_id
                  AND b.setup_operation_id = p_setup_operation_id
            ) THEN
                RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'O46_COLD_RECOVERY_BINDING_MISSING';
            END IF;

            RETURN QUERY
            SELECT 'COMMITTED_MATCH'::text, p_account_id, p_setup_operation_id;
            RETURN;
        END IF;

        -- Account, receipt, challenge consumption and binding are atomic.
        -- Any partial trace is a conflict, never evidence of a safe retry.
        IF v_challenge_consumed_at IS NOT NULL OR EXISTS (
            SELECT 1 FROM identity.product_owner_bindings AS b
            WHERE b.installation_id = p_installation_id
               OR b.account_id = p_account_id
               OR b.setup_operation_id = p_setup_operation_id
        ) OR EXISTS (
            SELECT 1 FROM identity.accounts AS a
            WHERE a.is_bootstrap_account = TRUE
        ) THEN
            RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'O46_COLD_RECOVERY_PARTIAL_OR_CONFLICTING_STATE';
        END IF;

        UPDATE identity.bootstrap_challenges AS c
           SET revoked_at_utc = COALESCE(c.revoked_at_utc, v_now)
         WHERE c.challenge_id = p_challenge_id
           AND c.installation_id = p_installation_id
           AND c.setup_operation_id = p_setup_operation_id
           AND c.operator_sid = p_local_sid
           AND c.purpose = 'OWNER_BOOTSTRAP'
           AND c.consumed_at_utc IS NULL;

        GET DIAGNOSTICS v_rows = ROW_COUNT;
        IF v_rows <> 1 THEN
            RAISE EXCEPTION USING ERRCODE = '40001', MESSAGE = 'O46_COLD_RECOVERY_CHALLENGE_REVOCATION_RACE';
        END IF;

        RETURN QUERY
        SELECT 'NOT_COMMITTED_REVOKED'::text, p_account_id, NULL::uuid;
        RETURN;
    END IF;

    IF v_challenge_verifier IS DISTINCT FROM p_challenge_digest OR
       v_challenge_revoked_at IS NOT NULL THEN
        RAISE EXCEPTION USING ERRCODE = '28000', MESSAGE = 'O46_CHALLENGE_BINDING_INVALID';
    END IF;

    IF FOUND THEN
        IF v_existing_receipt_installation_id IS DISTINCT FROM p_installation_id OR
           v_existing_receipt_account_id IS DISTINCT FROM p_account_id OR
           v_existing_receipt_challenge_id IS DISTINCT FROM p_challenge_id OR
           v_existing_receipt_fingerprint_version IS DISTINCT FROM 1 OR
           v_existing_receipt_fingerprint IS DISTINCT FROM v_computed_fingerprint OR
           v_challenge_consumed_at IS NULL THEN
            RAISE EXCEPTION USING ERRCODE = '23505', MESSAGE = 'O46_CLAIM_REPLAY_CONFLICT';
        END IF;

        IF NOT EXISTS (
            SELECT 1
            FROM identity.product_owner_bindings AS b
            WHERE b.installation_id = p_installation_id
              AND b.account_id = p_account_id
              AND b.setup_operation_id = p_setup_operation_id
        ) THEN
            RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'O46_CLAIM_RECEIPT_BINDING_INCONSISTENT';
        END IF;

        RETURN QUERY
        SELECT 'COMMITTED_MATCH'::text, p_account_id, p_setup_operation_id;
        RETURN;
    END IF;

    IF v_challenge_consumed_at IS NOT NULL OR v_challenge_expires_at <= v_now THEN
        RAISE EXCEPTION USING ERRCODE = '28000', MESSAGE = 'O46_CHALLENGE_EXPIRED_OR_CONSUMED';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM identity.product_owner_bindings AS b
        WHERE b.installation_id = p_installation_id
           OR b.account_id = p_account_id
           OR b.setup_operation_id = p_setup_operation_id
    ) THEN
        RAISE EXCEPTION USING ERRCODE = '23505', MESSAGE = 'O46_OWNER_BINDING_ALREADY_EXISTS';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM identity.accounts AS a
        WHERE a.is_bootstrap_account = TRUE
    ) THEN
        RAISE EXCEPTION USING ERRCODE = '23505', MESSAGE = 'O46_BOOTSTRAP_ACCOUNT_ALREADY_EXISTS';
    END IF;

    -- The following writes are one PostgreSQL transaction: Account,
    -- challenge consumption, immutable binding, append-only receipt, audit.
    INSERT INTO identity.accounts (
        account_id,
        login_name,
        login_name_normalized,
        password_hash,
        password_hash_version,
        must_change_password,
        is_enabled,
        is_bootstrap_account,
        email,
        display_name
    )
    VALUES (
        p_account_id,
        p_username,
        p_username,
        p_password_hash,
        1,
        FALSE,
        TRUE,
        TRUE,
        p_phone_e164,
        p_display_name
    );

    UPDATE identity.bootstrap_challenges AS c
       SET consumed_at_utc = v_now
     WHERE c.challenge_id = p_challenge_id
       AND c.installation_id = p_installation_id
       AND c.setup_operation_id = p_setup_operation_id
       AND c.operator_sid = p_local_sid
       AND c.purpose = 'OWNER_BOOTSTRAP'
       AND c.verifier_digest = p_challenge_digest
       AND c.revoked_at_utc IS NULL
       AND c.consumed_at_utc IS NULL
       AND c.expires_at_utc > v_now;

    GET DIAGNOSTICS v_rows = ROW_COUNT;
    IF v_rows <> 1 THEN
        RAISE EXCEPTION USING ERRCODE = '40001', MESSAGE = 'O46_CHALLENGE_CONSUMPTION_RACE';
    END IF;

    INSERT INTO identity.product_owner_bindings (
        installation_id,
        account_id,
        setup_operation_id
    )
    VALUES (
        p_installation_id,
        p_account_id,
        p_setup_operation_id
    );

    INSERT INTO identity.bootstrap_operations (
        setup_operation_id,
        installation_id,
        account_id,
        challenge_id,
        payload_fingerprint_version,
        payload_fingerprint
    )
    VALUES (
        p_setup_operation_id,
        p_installation_id,
        p_account_id,
        p_challenge_id,
        1,
        v_computed_fingerprint
    );

    INSERT INTO identity.security_audit_events (
        event_id,
        occurred_at_utc,
        actor_account_id,
        subject_account_id,
        event_type,
        outcome,
        correlation_id,
        details
    )
    VALUES (
        pg_catalog.gen_random_uuid(),
        v_now,
        NULL,
        p_account_id,
        'ProductOwnerBootstrapClaimed',
        'SUCCESS',
        p_setup_operation_id::text,
        pg_catalog.jsonb_build_object(
            'installationId', p_installation_id::text,
            'setupOperationId', p_setup_operation_id::text,
            'challengeId', p_challenge_id::text,
            'payloadFingerprintVersion', 1
        )
    );

    RETURN QUERY
    SELECT 'CLAIMED_NOW'::text, p_account_id, p_setup_operation_id;
END;
$o46$;
