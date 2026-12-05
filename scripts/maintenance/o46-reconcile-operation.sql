\set ON_ERROR_STOP on
\pset pager off

DO $o46$
BEGIN
    IF current_database() <> 'mdgsm' OR NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r WHERE r.rolname=session_user AND r.rolsuper
    ) OR current_user <> session_user THEN
        RAISE EXCEPTION 'O-46 operation reconciliation requires local mdgsm cluster-superuser identity';
    END IF;
END
$o46$;

-- Read-only and deliberately secret-free. This is the recovery evidence after
-- an unknown COMMIT outcome or service restart; it never exposes password hashes,
-- Challenge verifier digests, raw Challenges, emails or credential material.
SELECT
    o.setup_operation_id,
    o.installation_id,
    o.account_id,
    o.challenge_id,
    o.payload_fingerprint_version,
    o.completed_at_utc,
    CASE
        WHEN b.installation_id IS NOT NULL
         AND b.account_id=o.account_id
         AND b.setup_operation_id=o.setup_operation_id
         AND c.consumed_at_utc IS NOT NULL
         AND c.revoked_at_utc IS NULL
        THEN 'COMMITTED_AND_BOUND'
        ELSE 'INCONSISTENT_REQUIRES_MANUAL_REVIEW'
    END AS reconciliation_state
FROM identity.bootstrap_operations o
LEFT JOIN identity.product_owner_bindings b
  ON b.installation_id=o.installation_id
 AND b.account_id=o.account_id
 AND b.setup_operation_id=o.setup_operation_id
LEFT JOIN identity.bootstrap_challenges c
  ON c.challenge_id=o.challenge_id
 AND c.installation_id=o.installation_id
 AND c.setup_operation_id=o.setup_operation_id
ORDER BY o.completed_at_utc, o.setup_operation_id;
