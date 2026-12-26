-- IdentityAccess Migration 0048: Owner-managed Organization assignment permissions.
-- Adds only exact per-account permission keys. No employee Role defaults are seeded.
-- The Product Owner's direct assignment path remains a separate immutable binding proof.

BEGIN;

WITH approved(permission_key, description) AS (
    VALUES
        ('organization.assignments.read',    'Read account-to-Branch and account-to-Warehouse assignment metadata.'),
        ('organization.assignments.create',  'Request an explicit account-to-Branch or account-to-Warehouse assignment.'),
        ('organization.assignments.change',  'Request a change to an existing explicit account assignment.'),
        ('organization.assignments.revoke',  'Request revocation of an exact account assignment.'),
        ('organization.assignments.approve', 'Approve or reject an immutable Organization assignment request as a distinct second actor.')
)
INSERT INTO identity.permissions
    (permission_id, permission_key, display_name, description, risk_level, is_active)
SELECT
    md5('mdgsm.identity.permission:' || permission_key)::uuid,
    permission_key,
    permission_key,
    description,
    CASE WHEN permission_key = 'organization.assignments.read' THEN 'standard' ELSE 'sensitive' END,
    true
FROM approved
ON CONFLICT (permission_key) DO NOTHING;

DO $proof$
DECLARE
    active_count integer;
BEGIN
    SELECT count(*) INTO active_count
      FROM identity.permissions
     WHERE permission_key IN (
        'organization.assignments.read',
        'organization.assignments.create',
        'organization.assignments.change',
        'organization.assignments.revoke',
        'organization.assignments.approve'
     )
       AND is_active;

    IF active_count <> 5 THEN
        RAISE EXCEPTION 'Migration 0048 requires all five Organization assignment permissions to be active; existing inactive rows are never silently re-enabled';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM identity.role_permissions rp
          JOIN identity.permissions p ON p.permission_id = rp.permission_id
         WHERE p.permission_key IN (
            'organization.assignments.read',
            'organization.assignments.create',
            'organization.assignments.change',
            'organization.assignments.revoke',
            'organization.assignments.approve'
         )
    ) THEN
        RAISE EXCEPTION 'Migration 0048 prohibits every Role default grant for Organization assignment permissions';
    END IF;
END;
$proof$;

-- Narrow transaction-scoped reader. It exposes no Account attributes and locks
-- the exact Account row so enable/disable cannot race an assignment transaction.
CREATE OR REPLACE FUNCTION identity.is_enabled_account(p_account_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, identity, pg_temp
AS $function$
BEGIN
    IF p_account_id IS NULL
       OR p_account_id = '00000000-0000-0000-0000-000000000000'::uuid THEN
        RETURN FALSE;
    END IF;

    PERFORM 1
      FROM identity.accounts AS account
     WHERE account.account_id = p_account_id
       AND account.is_enabled
     FOR SHARE OF account;

    RETURN FOUND;
END;
$function$;

ALTER FUNCTION identity.is_enabled_account(uuid) OWNER TO mdgsm_schema_owner;
REVOKE ALL ON FUNCTION identity.is_enabled_account(uuid) FROM PUBLIC;

COMMENT ON FUNCTION identity.is_enabled_account(uuid) IS
    'Narrow transaction-scoped existence/enabled check for opaque target Account references; returns no Account attributes.';

COMMIT;
