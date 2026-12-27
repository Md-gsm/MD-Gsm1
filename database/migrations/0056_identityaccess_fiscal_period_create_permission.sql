-- Migration 0056: IdentityAccess-owned FiscalPeriod create authorization.
-- Product Owner authorization: 2026-12-28. This adds one exact role-grantable permission.
-- Runtime authorization remains subject to live session evaluation; no direct Account grant is inserted.
DO $preflight$
BEGIN
    IF to_regclass('identity.permissions') IS NULL OR to_regclass('identity.roles') IS NULL
       OR to_regclass('identity.role_permissions') IS NULL
       OR to_regprocedure('identity.has_live_account_permission(uuid,uuid,bigint,text)') IS NULL THEN
        RAISE EXCEPTION 'Migration 0056 requires IdentityAccess Migration 0033.' USING ERRCODE='55000';
    END IF;
END;
$preflight$;

INSERT INTO identity.permissions
    (permission_id,permission_key,display_name,description,risk_level,is_active)
VALUES
    (md5('mdgsm.identity.permission:finance.period.create')::uuid,
     'finance.period.create','ایجاد دوره مالی',
     'Creates an additional non-overlapping Accounting-owned FiscalPeriod through the guarded lifecycle command.',
     'critical',TRUE)
ON CONFLICT (permission_key) DO NOTHING;

DO $validate$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM identity.permissions
         WHERE permission_key='finance.period.create'
           AND permission_id=md5('mdgsm.identity.permission:finance.period.create')::uuid
           AND is_active IS TRUE
    ) THEN
        RAISE EXCEPTION 'finance.period.create has an unexpected identity or inactive state; refusing to reactivate or replace it.'
            USING ERRCODE='55000';
    END IF;
END;
$validate$;

INSERT INTO identity.role_permissions(role_id,permission_id)
SELECT role_row.role_id,permission_row.permission_id
  FROM identity.roles role_row
  JOIN identity.permissions permission_row ON permission_row.permission_key='finance.period.create'
 WHERE role_row.role_key IN ('super_admin','accountant')
ON CONFLICT DO NOTHING;

DO $proof$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM identity.role_permissions rp
        JOIN identity.roles r ON r.role_id=rp.role_id AND r.role_key='accountant'
        JOIN identity.permissions p ON p.permission_id=rp.permission_id AND p.permission_key='finance.period.create'
    ) OR NOT EXISTS (
        SELECT 1 FROM identity.role_permissions rp
        JOIN identity.roles r ON r.role_id=rp.role_id AND r.role_key='super_admin'
        JOIN identity.permissions p ON p.permission_id=rp.permission_id AND p.permission_key='finance.period.create'
    ) THEN
        RAISE EXCEPTION 'finance.period.create must be available to Accountant and the immutable Owner projection.' USING ERRCODE='23514';
    END IF;
    IF EXISTS (
        SELECT 1 FROM identity.role_permissions rp
        JOIN identity.roles r ON r.role_id=rp.role_id AND r.role_key NOT IN ('accountant','super_admin')
        JOIN identity.permissions p ON p.permission_id=rp.permission_id AND p.permission_key='finance.period.create'
    ) THEN
        RAISE EXCEPTION 'finance.period.create was granted to an unapproved role.' USING ERRCODE='23514';
    END IF;
END;
$proof$;

