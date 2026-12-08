-- IdentityAccess O-46 immutable initial Product Owner binding state.
-- Scope is schema-only: no role, membership, grant, routine, credential,
-- account seed, challenge seed, or runtime activation is created here.
--
-- Issue request fingerprints are persisted so a repeated ChallengeRequestId
-- can be compared byte-for-byte against the original immutable request.
-- ReceiptId is the SetupOperationId: one setup operation has exactly one
-- append-only receipt row, keyed by setup_operation_id.

ALTER TABLE identity.accounts
    ADD COLUMN display_name text NULL;

ALTER TABLE identity.accounts
    ADD CONSTRAINT ck_identity_accounts_bootstrap_profile
    CHECK (
        NOT is_bootstrap_account
        OR (
            display_name IS NOT NULL
            AND display_name <> ''
            AND email IS NOT NULL
            AND email <> ''
        )
    );

CREATE TABLE identity.product_owner_bindings (
    installation_id uuid PRIMARY KEY,
    account_id uuid NOT NULL UNIQUE,
    setup_operation_id uuid NOT NULL UNIQUE,
    bound_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),

    CONSTRAINT uq_identity_product_owner_binding_installation_account
        UNIQUE (installation_id, account_id),
    CONSTRAINT fk_identity_product_owner_binding_account
        FOREIGN KEY (account_id)
        REFERENCES identity.accounts(account_id)
        ON DELETE RESTRICT
);

CREATE TABLE identity.bootstrap_challenges (
    challenge_id uuid PRIMARY KEY,
    installation_id uuid NOT NULL,
    setup_operation_id uuid NOT NULL,
    challenge_request_id uuid NOT NULL,
    purpose text NOT NULL,
    operator_sid text NOT NULL,
    verifier_digest bytea NOT NULL,
    issue_request_fingerprint bytea NOT NULL,
    created_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    expires_at_utc timestamptz NOT NULL,
    revoked_at_utc timestamptz NULL,
    consumed_at_utc timestamptz NULL,

    CONSTRAINT ck_identity_bootstrap_challenges_purpose
        CHECK (purpose = 'OWNER_BOOTSTRAP'),
    CONSTRAINT ck_identity_bootstrap_challenges_operator_sid
        CHECK (operator_sid <> ''),
    CONSTRAINT ck_identity_bootstrap_challenges_verifier_length
        CHECK (octet_length(verifier_digest) = 32),
    CONSTRAINT ck_identity_bootstrap_challenges_issue_fingerprint_length
        CHECK (octet_length(issue_request_fingerprint) = 32),
    CONSTRAINT ck_identity_bootstrap_challenges_expiry_order
        CHECK (expires_at_utc > created_at_utc),
    CONSTRAINT ck_identity_bootstrap_challenges_expiry_window
        CHECK (expires_at_utc <= created_at_utc + interval '30 minutes'),
    CONSTRAINT ck_identity_bootstrap_challenges_single_terminal_state
        CHECK (NOT (revoked_at_utc IS NOT NULL AND consumed_at_utc IS NOT NULL)),
    CONSTRAINT uq_identity_bootstrap_challenges_verifier
        UNIQUE (verifier_digest),
    CONSTRAINT uq_identity_bootstrap_challenges_request
        UNIQUE (installation_id, setup_operation_id, challenge_request_id),
    CONSTRAINT uq_identity_bootstrap_challenges_receipt_fk
        UNIQUE (challenge_id, installation_id, setup_operation_id)
);

CREATE UNIQUE INDEX ux_identity_bootstrap_challenges_one_active_installation
    ON identity.bootstrap_challenges (installation_id, purpose)
    WHERE revoked_at_utc IS NULL AND consumed_at_utc IS NULL;

COMMENT ON INDEX identity.ux_identity_bootstrap_challenges_one_active_installation IS
    'At most one unrevoked, unconsumed O-46 Challenge per installation and purpose, regardless of SetupOperationId.';

CREATE INDEX ix_identity_bootstrap_challenges_installation_expiry
    ON identity.bootstrap_challenges (installation_id, expires_at_utc);

CREATE TABLE identity.bootstrap_operations (
    setup_operation_id uuid PRIMARY KEY,
    installation_id uuid NOT NULL,
    account_id uuid NOT NULL,
    challenge_id uuid NOT NULL UNIQUE,
    payload_fingerprint_version smallint NOT NULL,
    payload_fingerprint bytea NOT NULL,
    completed_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),

    CONSTRAINT ck_identity_bootstrap_operations_fingerprint_version
        CHECK (payload_fingerprint_version = 1),
    CONSTRAINT ck_identity_bootstrap_operations_fingerprint_length
        CHECK (octet_length(payload_fingerprint) = 32),
    CONSTRAINT fk_identity_bootstrap_operations_owner_binding
        FOREIGN KEY (installation_id, account_id)
        REFERENCES identity.product_owner_bindings (installation_id, account_id)
        ON DELETE RESTRICT,
    CONSTRAINT fk_identity_bootstrap_operations_consumed_challenge
        FOREIGN KEY (challenge_id, installation_id, setup_operation_id)
        REFERENCES identity.bootstrap_challenges (challenge_id, installation_id, setup_operation_id)
        ON DELETE RESTRICT
);

CREATE INDEX ix_identity_bootstrap_operations_installation_completed
    ON identity.bootstrap_operations (installation_id, completed_at_utc);

COMMENT ON TABLE identity.product_owner_bindings IS
    'Immutable installation-to-original-Product-Owner binding. The binding row, not bootstrap_completed_at_utc, is authoritative.';
COMMENT ON TABLE identity.bootstrap_challenges IS
    'Verifier-only, single-use O-46 initial-owner challenges. Raw challenge bytes are never stored.';
COMMENT ON COLUMN identity.bootstrap_challenges.issue_request_fingerprint IS
    'SHA-256 fingerprint of the exact immutable Issue request; used to reject altered replay of a ChallengeRequestId.';
COMMENT ON TABLE identity.bootstrap_operations IS
    'Append-only O-46 claim receipt. setup_operation_id is also the stable ReceiptId.';
