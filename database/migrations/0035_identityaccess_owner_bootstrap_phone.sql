-- Owner bootstrap contact contract V2.
-- The six-field First-Run form collects a mobile number instead of a recovery email.
-- New O-46 Claims write the canonical Iranian mobile to phone_e164 and leave email NULL.
-- Existing email-only bootstrap Owners remain valid during application upgrades.
ALTER TABLE identity.accounts
    DROP CONSTRAINT ck_identity_accounts_bootstrap_profile;

ALTER TABLE identity.accounts
    ADD CONSTRAINT ck_identity_accounts_bootstrap_profile
    CHECK (
        NOT is_bootstrap_account
        OR (
            display_name IS NOT NULL
            AND display_name <> ''
            AND (
                (email IS NOT NULL AND email <> '')
                OR (
                    phone_e164 IS NOT NULL
                    AND phone_e164 ~ '^[+]989[0-9]{9}$'
                )
            )
        )
    );

COMMENT ON CONSTRAINT ck_identity_accounts_bootstrap_profile
    ON identity.accounts IS
    'A bootstrap Owner must have a non-empty display name and either a legacy non-empty email or a canonical Iranian mobile number in E.164 format. New O-46 claims persist mobile in phone_e164 and leave email NULL; legacy email-only Owners remain valid during upgrades.';
