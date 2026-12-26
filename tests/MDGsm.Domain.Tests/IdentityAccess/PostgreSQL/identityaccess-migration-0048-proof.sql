\set ON_ERROR_STOP on
DO $proof$
DECLARE
    marker text;
    permission_count bigint;
    role_grant_count bigint;
    has_enabled_reader boolean;
BEGIN
    SELECT COALESCE(shobj_description(oid, 'pg_database'), '') INTO marker
      FROM pg_database WHERE datname=current_database();
    IF marker NOT LIKE '%MDGSM_DISPOSABLE_TEST_DB%' THEN
        RAISE EXCEPTION 'Migration 0048 proof requires a marked disposable database';
    END IF;

    SELECT count(*) INTO permission_count
      FROM identity.permissions
     WHERE permission_key IN (
        'organization.assignments.read',
        'organization.assignments.create',
        'organization.assignments.change',
        'organization.assignments.revoke',
        'organization.assignments.approve'
     ) AND is_active;
    IF permission_count <> 5 THEN
        RAISE EXCEPTION 'Migration 0048 must seed exactly five active Owner-managed assignment permission keys';
    END IF;

    SELECT count(*) INTO role_grant_count
      FROM identity.role_permissions rp
      JOIN identity.permissions p ON p.permission_id=rp.permission_id
     WHERE p.permission_key LIKE 'organization.assignments.%';
    IF role_grant_count <> 0 THEN
        RAISE EXCEPTION 'Migration 0048 must not create employee or super_admin Role grants';
    END IF;

    IF to_regprocedure('identity.is_enabled_account(uuid)') IS NULL THEN
        RAISE EXCEPTION 'Migration 0048 target Account enabled-state reader is missing';
    END IF;

    SELECT has_function_privilege('mdgsm_runtime',
        'identity.is_enabled_account(uuid)', 'EXECUTE') INTO has_enabled_reader;
    IF NOT has_enabled_reader THEN
        RAISE EXCEPTION 'mdgsm_runtime must have the fixed enabled Account reader capability';
    END IF;
END;
$proof$;
SELECT 'PASS: Migration 0048 exact User-Grant-only permission keys and narrow target-account reader verified.' AS result;
