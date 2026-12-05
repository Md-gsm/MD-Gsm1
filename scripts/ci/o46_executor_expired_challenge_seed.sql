\set ON_ERROR_STOP on
\pset pager off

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

\echo 'PASS: expired verifier-only Challenge seeded using database clock; plaintext Challenge not stored.'
