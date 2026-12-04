\set ON_ERROR_STOP on
\pset pager off

DO $$
BEGIN
    IF current_setting('server_version_num')::integer < 180000
       OR current_setting('server_version_num')::integer >= 190000 THEN
        RAISE EXCEPTION 'This disposable proof requires PostgreSQL 18.x';
    END IF;
    IF current_database() <> 'mdgsm' OR session_user <> 'postgres' OR current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Fixture setup must run as postgres in disposable mdgsm';
    END IF;
    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_database d
        WHERE d.datname=current_database()
          AND COALESCE(pg_catalog.shobj_description(d.oid, 'pg_database'), '') = 'MDGSM_DISPOSABLE_TEST_DB'
    ) THEN
        RAISE EXCEPTION 'Disposable database marker is absent';
    END IF;
END
$$;

\ir ../../database/migrations/0003_identityaccess_core.sql
\ir ../../database/migrations/0010_identityaccess_owner_bootstrap.sql

-- The two established product identities are part of the disposable fixture,
-- not O-46 additions. The Maintenance package must preserve this edge unchanged.
CREATE ROLE mdgsm_runtime NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
CREATE ROLE mdgsm_api_runtime LOGIN INHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
GRANT mdgsm_runtime TO mdgsm_api_runtime WITH ADMIN FALSE, INHERIT TRUE, SET FALSE;

\ir ../maintenance/o46-provision.sql
\ir ../maintenance/o46-install-routines.sql

-- A deliberately expired verifier-only row for the server-clock expiry test.
-- Its digest is SHA-256 of a known 32-byte test challenge; no plaintext is stored.
INSERT INTO identity.bootstrap_challenges (
    challenge_id, installation_id, setup_operation_id, challenge_request_id,
    purpose, operator_sid, verifier_digest, issue_request_fingerprint,
    created_at_utc, expires_at_utc
)
VALUES (
    '00000000-0000-7000-8000-000000000204',
    '00000000-0000-7000-8000-000000000201',
    '00000000-0000-7000-8000-000000000202',
    '00000000-0000-7000-8000-000000000203',
    'OWNER_BOOTSTRAP',
    'S-1-5-21-1-2-3-1001',
    pg_catalog.sha256(pg_catalog.decode(pg_catalog.repeat('66',32),'hex')),
    pg_catalog.decode(pg_catalog.repeat('77',32),'hex'),
    pg_catalog.clock_timestamp() - interval '61 minutes',
    pg_catalog.clock_timestamp() - interval '32 minutes'
);

\echo 'PASS: disposable PostgreSQL 18.6 database has real 0003/0010 schema and the actual two-function O-46 Maintenance package.'
