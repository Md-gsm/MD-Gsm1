-- Safe only on a runner-created, explicitly marked disposable database.
DO $guard$
BEGIN
    IF COALESCE((
        SELECT pg_catalog.shobj_description(oid, 'pg_database')
          FROM pg_catalog.pg_database
         WHERE datname = current_database()
    ), '') NOT LIKE '%MDGSM_DISPOSABLE_TEST_DB%' THEN
        RAISE EXCEPTION 'Refusing IdentityAccess Migration 0035 proof on an unmarked database';
    END IF;
END;
$guard$;

BEGIN;

DO $proof$
DECLARE
    v_account_id uuid := uuidv7();
    v_legacy_account_id uuid := uuidv7();
    v_phone text;
    v_email text;
    v_constraint_exists boolean;
BEGIN
    SELECT EXISTS (
        SELECT 1
          FROM pg_catalog.pg_constraint
         WHERE conrelid = 'identity.accounts'::regclass
           AND conname = 'ck_identity_accounts_bootstrap_profile'
           AND contype = 'c'
    ) INTO v_constraint_exists;
    IF NOT v_constraint_exists THEN
        RAISE EXCEPTION '0035 assertion 1: bootstrap mobile profile constraint is missing';
    END IF;

    INSERT INTO identity.accounts (
        account_id, login_name, login_name_normalized, password_hash,
        password_hash_version, is_bootstrap_account, display_name,
        email, phone_e164
    )
    VALUES (
        v_account_id, 'OWNER0035PROOF', 'OWNER0035PROOF',
        'test-only-password-hash', 1, TRUE, 'Owner 0035 Proof',
        NULL, '+989120000000'
    );

    SELECT phone_e164, email
      INTO v_phone, v_email
      FROM identity.accounts
     WHERE account_id = v_account_id;

    IF v_phone <> '+989120000000' OR v_email IS NOT NULL THEN
        RAISE EXCEPTION '0035 assertion 2: bootstrap Owner did not persist phone_e164 with a nullable email';
    END IF;

    -- Existing email-only bootstrap Owners remain valid during upgrades.
    UPDATE identity.accounts
       SET phone_e164 = NULL,
           email = 'legacy@example.invalid'
     WHERE account_id = v_account_id;
    IF NOT EXISTS (
        SELECT 1 FROM identity.accounts
         WHERE account_id = v_account_id
           AND phone_e164 IS NULL
           AND email = 'legacy@example.invalid'
    ) THEN
        RAISE EXCEPTION '0035 assertion 3: legacy email-only Owner compatibility was not preserved';
    END IF;

    -- Restore the new mobile-only profile: new claims leave email NULL.
    UPDATE identity.accounts
       SET phone_e164 = '+989120000000',
           email = NULL
     WHERE account_id = v_account_id;

    -- A new mobile-only Owner cannot omit both contact methods.
    BEGIN
        UPDATE identity.accounts
           SET phone_e164 = NULL,
               email = NULL
         WHERE account_id = v_account_id;
        RAISE EXCEPTION '0035 assertion 4: bootstrap Owner accepted a profile with no contact method';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;

    -- Only Iranian E.164 mobile values are accepted when no legacy email is present.
    BEGIN
        UPDATE identity.accounts
           SET phone_e164 = '+441234567890',
               email = NULL
         WHERE account_id = v_account_id;
        RAISE EXCEPTION '0035 assertion 5: bootstrap Owner accepted a non-Iranian mobile';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;

    BEGIN
        UPDATE identity.accounts
           SET phone_e164 = '09120000000',
               email = NULL
         WHERE account_id = v_account_id;
        RAISE EXCEPTION '0035 assertion 6: bootstrap Owner accepted a non-canonical national number';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;

    -- Existing non-bootstrap accounts remain compatible: contact fields are optional.
    INSERT INTO identity.accounts (
        account_id, login_name, login_name_normalized, password_hash,
        password_hash_version, is_bootstrap_account, display_name,
        email, phone_e164
    )
    VALUES (
        v_legacy_account_id, 'LEGACY0035PROOF', 'LEGACY0035PROOF',
        'test-only-password-hash', 1, FALSE, NULL, NULL, NULL
    );

    IF NOT EXISTS (
        SELECT 1 FROM identity.accounts
         WHERE account_id = v_legacy_account_id
           AND is_bootstrap_account = FALSE
           AND phone_e164 IS NULL
           AND email IS NULL
    ) THEN
        RAISE EXCEPTION '0035 assertion 7: legacy non-bootstrap account compatibility was not preserved';
    END IF;

    IF (SELECT count(*) FROM identity.accounts WHERE account_id = v_account_id AND is_bootstrap_account) <> 1
       OR (SELECT phone_e164 FROM identity.accounts WHERE account_id = v_account_id) !~ '^[+]989[0-9]{9}$' THEN
        RAISE EXCEPTION '0035 assertion 8: bootstrap profile invariant did not remain true';
    END IF;
END;
$proof$;

ROLLBACK;
