-- IdentityAccess Migration 0032: seeded permission catalog, role matrix and owner-managed account overrides.
-- Product Owner authorization is enforced inside fixed SECURITY DEFINER routines.
-- Runtime receives EXECUTE only; it receives no direct write access to accounts,
-- account_roles or account_permission_grants through these routines.

CREATE TABLE identity.account_permission_grants (
    account_permission_grant_id uuid PRIMARY KEY,
    account_id uuid NOT NULL,
    permission_id uuid NOT NULL,
    effect text NOT NULL,
    scope_kind text NOT NULL,
    scope_id uuid NULL,
    granted_by_account_id uuid NOT NULL,
    granted_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    grant_reason text NOT NULL,
    revoked_at_utc timestamptz NULL,
    revoked_by_account_id uuid NULL,
    revoke_reason text NULL,
    CONSTRAINT ck_identity_account_permission_grants_effect
        CHECK (effect IN ('allow', 'deny')),
    CONSTRAINT ck_identity_account_permission_grants_scope
        CHECK (scope_kind IN ('global', 'self', 'assigned', 'branch', 'warehouse')),
    CONSTRAINT ck_identity_account_permission_grants_scope_id
        CHECK (
            (scope_kind IN ('branch', 'warehouse') AND scope_id IS NOT NULL)
            OR (scope_kind IN ('global', 'self', 'assigned') AND scope_id IS NULL)
        ),
    CONSTRAINT ck_identity_account_permission_grants_reason
        CHECK (length(btrim(grant_reason)) BETWEEN 3 AND 500),
    CONSTRAINT ck_identity_account_permission_grants_revoke_state
        CHECK (
            (revoked_at_utc IS NULL AND revoked_by_account_id IS NULL AND revoke_reason IS NULL)
            OR
            (revoked_at_utc IS NOT NULL AND revoked_by_account_id IS NOT NULL
             AND revoke_reason IS NOT NULL AND length(btrim(revoke_reason)) BETWEEN 3 AND 500)
        ),
    CONSTRAINT fk_identity_account_permission_grants_account
        FOREIGN KEY (account_id) REFERENCES identity.accounts(account_id) ON DELETE RESTRICT,
    CONSTRAINT fk_identity_account_permission_grants_permission
        FOREIGN KEY (permission_id) REFERENCES identity.permissions(permission_id) ON DELETE RESTRICT,
    CONSTRAINT fk_identity_account_permission_grants_granted_by
        FOREIGN KEY (granted_by_account_id) REFERENCES identity.accounts(account_id) ON DELETE RESTRICT,
    CONSTRAINT fk_identity_account_permission_grants_revoked_by
        FOREIGN KEY (revoked_by_account_id) REFERENCES identity.accounts(account_id) ON DELETE RESTRICT
);

CREATE UNIQUE INDEX ux_identity_account_permission_grants_active_scope
    ON identity.account_permission_grants
       (account_id, permission_id, scope_kind, scope_id) NULLS NOT DISTINCT
    WHERE revoked_at_utc IS NULL;
CREATE INDEX ix_identity_account_permission_grants_permission_account
    ON identity.account_permission_grants(permission_id, account_id)
    WHERE revoked_at_utc IS NULL;
CREATE INDEX ix_identity_account_permission_grants_actor_time
    ON identity.account_permission_grants(granted_by_account_id, granted_at_utc);

COMMENT ON TABLE identity.account_permission_grants IS
    'IdentityAccess-owned, owner-managed per-account allow/deny decisions. Branch/Warehouse scope IDs are opaque selectors; Organization remains the canonical owner and validator of those resources and assignments.';

-- Seed the complete Domain catalog with stable IDs. Existing rows are preserved:
-- a deliberately disabled Permission is never re-enabled by an application update.
WITH permission_keys(permission_key) AS (
    VALUES
        ('persons.read'), ('persons.create'), ('persons.update'), ('persons.archive'), ('persons.merge'), ('persons.export'),
        ('repairs.read'), ('repairs.create'), ('repairs.update'), ('repairs.assign'), ('repairs.complete'),
        ('repairs.worklog.write'), ('repairs.parts.consume'), ('repairs.deliver'), ('repairs.cancel'), ('repairs.export'),
        ('inventory.read'), ('inventory.item.create'), ('inventory.item.update'), ('inventory.receipt.create'),
        ('inventory.issue.create'), ('inventory.transfer.create'), ('inventory.count.execute'),
        ('inventory.adjust.approve'), ('inventory.export'),
        ('sales.read'), ('sales.create'), ('sales.price.override'), ('sales.discount.approve'), ('sales.refund.approve'),
        ('purchasing.read'), ('purchasing.create'), ('purchasing.approve'),
        ('cash.read'), ('cash.receipt.create'), ('cash.payment.create'), ('cash.reconcile'),
        ('finance.read'), ('finance.voucher.create'), ('finance.voucher.post'), ('finance.voucher.reverse'),
        ('finance.period.close'), ('finance.period.reopen'), ('finance.export'),
        ('dashboard.read'), ('dashboard.configure.self'), ('dashboard.assign'),
        ('reports.read'), ('reports.export'), ('reports.print'),
        ('identity.accounts.read'), ('identity.accounts.create'), ('identity.accounts.update'),
        ('identity.credentials.reset'), ('identity.roles.assign'), ('identity.permissions.manage'),
        ('identity.sessions.revoke'), ('identity.sessions.settings.manage'), ('identity.recovery.execute'),
        ('system.settings.read'), ('system.settings.manage'), ('audit.security.read'), ('audit.read'),
        ('organization.bootstrap.assign_initial_owner_resources')
)
INSERT INTO identity.permissions
    (permission_id, permission_key, display_name, description, risk_level, is_active)
SELECT
    md5('mdgsm.identity.permission:' || permission_key)::uuid,
    permission_key,
    permission_key,
    NULL,
    CASE
        WHEN permission_key LIKE 'identity.%'
          OR permission_key IN ('system.settings.manage', 'sales.refund.approve',
                                'sales.discount.approve', 'purchasing.approve',
                                'inventory.adjust.approve', 'finance.period.reopen')
            THEN 'critical'
        WHEN permission_key LIKE 'audit.%' OR permission_key LIKE '%.export'
            THEN 'sensitive'
        ELSE 'standard'
    END,
    TRUE
FROM permission_keys
ON CONFLICT (permission_key) DO NOTHING;

INSERT INTO identity.roles
    (role_id, role_key, display_name, description, is_system_role, is_assignable)
VALUES
    (md5('mdgsm.identity.role:super_admin')::uuid, 'super_admin', 'مالک اصلی', 'Immutable installation Product Owner projection; never assignable.', TRUE, FALSE),
    (md5('mdgsm.identity.role:manager')::uuid, 'manager', 'مدیر', 'مدیریت عملیات فروشگاه', TRUE, TRUE),
    (md5('mdgsm.identity.role:receptionist')::uuid, 'receptionist', 'پذیرش', 'پذیرش و پیگیری مشتری و تعمیر', TRUE, TRUE),
    (md5('mdgsm.identity.role:technician')::uuid, 'technician', 'تعمیرکار', 'عملیات فنی مجاز', TRUE, TRUE),
    (md5('mdgsm.identity.role:warehouse')::uuid, 'warehouse', 'انباردار', 'عملیات انبار مجاز', TRUE, TRUE),
    (md5('mdgsm.identity.role:salesperson')::uuid, 'salesperson', 'فروشنده', 'عملیات فروش مجاز', TRUE, TRUE),
    (md5('mdgsm.identity.role:purchaser')::uuid, 'purchaser', 'خریدار', 'عملیات خرید مجاز', TRUE, TRUE),
    (md5('mdgsm.identity.role:cashier')::uuid, 'cashier', 'صندوقدار', 'عملیات صندوق مجاز', TRUE, TRUE),
    (md5('mdgsm.identity.role:accountant')::uuid, 'accountant', 'حسابدار', 'عملیات حسابداری مجاز', TRUE, TRUE),
    (md5('mdgsm.identity.role:viewer')::uuid, 'viewer', 'مشاهده‌گر', 'دسترسی فقط‌خواندنی مجاز', TRUE, TRUE)
ON CONFLICT (role_key) DO NOTHING;

WITH role_matrix(role_key, permission_keys) AS (
    VALUES
    ('super_admin', ARRAY[
        'persons.read','persons.create','persons.update','persons.archive','persons.merge','persons.export',
        'repairs.read','repairs.create','repairs.update','repairs.assign','repairs.complete','repairs.worklog.write',
        'repairs.parts.consume','repairs.deliver','repairs.cancel','repairs.export',
        'inventory.read','inventory.item.create','inventory.item.update','inventory.receipt.create','inventory.issue.create',
        'inventory.transfer.create','inventory.count.execute','inventory.adjust.approve','inventory.export',
        'sales.read','sales.create','sales.price.override','sales.discount.approve','sales.refund.approve',
        'purchasing.read','purchasing.create','purchasing.approve',
        'cash.read','cash.receipt.create','cash.payment.create','cash.reconcile',
        'finance.read','finance.voucher.create','finance.voucher.post','finance.voucher.reverse',
        'finance.period.close','finance.period.reopen','finance.export',
        'dashboard.read','dashboard.configure.self','dashboard.assign',
        'reports.read','reports.export','reports.print',
        'identity.accounts.read','identity.accounts.create','identity.accounts.update','identity.credentials.reset',
        'identity.roles.assign','identity.permissions.manage','identity.sessions.revoke',
        'identity.sessions.settings.manage','identity.recovery.execute',
        'system.settings.read','system.settings.manage','audit.security.read','audit.read'
    ]::text[]),
    ('manager', ARRAY[
        'persons.read','persons.create','persons.update','persons.export',
        'repairs.read','repairs.create','repairs.update','repairs.assign','repairs.complete','repairs.worklog.write',
        'repairs.parts.consume','repairs.deliver','repairs.cancel','repairs.export',
        'inventory.read','inventory.item.create','inventory.item.update','inventory.receipt.create','inventory.issue.create',
        'inventory.transfer.create','inventory.count.execute','inventory.adjust.approve','inventory.export',
        'sales.read','sales.create','sales.discount.approve','sales.refund.approve',
        'purchasing.read','purchasing.create','purchasing.approve',
        'cash.read','cash.receipt.create','cash.payment.create','cash.reconcile',
        'finance.read','finance.voucher.post','finance.voucher.reverse','finance.export',
        'dashboard.read','dashboard.configure.self','dashboard.assign',
        'reports.read','reports.export','reports.print','identity.accounts.read','system.settings.read'
    ]::text[]),
    ('receptionist', ARRAY[
        'persons.read','persons.create','persons.update','repairs.read','repairs.create','repairs.update','repairs.deliver',
        'dashboard.read','dashboard.configure.self','reports.read','reports.print'
    ]::text[]),
    ('technician', ARRAY[
        'persons.read','repairs.read','repairs.complete','repairs.worklog.write','repairs.parts.consume','inventory.read',
        'dashboard.read','dashboard.configure.self','reports.read','reports.print'
    ]::text[]),
    ('warehouse', ARRAY[
        'persons.read','inventory.read','inventory.item.create','inventory.item.update','inventory.receipt.create',
        'inventory.issue.create','inventory.transfer.create','inventory.count.execute','inventory.export','purchasing.read',
        'dashboard.read','dashboard.configure.self','reports.read','reports.export','reports.print'
    ]::text[]),
    ('salesperson', ARRAY[
        'persons.read','persons.create','inventory.read','sales.read','sales.create',
        'dashboard.read','dashboard.configure.self','reports.read','reports.print'
    ]::text[]),
    ('purchaser', ARRAY[
        'persons.read','persons.create','inventory.read','inventory.item.create','inventory.item.update',
        'inventory.receipt.create','inventory.export','purchasing.read','purchasing.create',
        'dashboard.read','dashboard.configure.self','reports.read','reports.export','reports.print'
    ]::text[]),
    ('cashier', ARRAY[
        'persons.read','sales.read','cash.read','cash.receipt.create','cash.payment.create',
        'dashboard.read','dashboard.configure.self','reports.read','reports.print'
    ]::text[]),
    ('accountant', ARRAY[
        'persons.read','persons.create','persons.update','persons.export','repairs.read','repairs.export',
        'inventory.read','inventory.export','sales.read','purchasing.read','cash.read','cash.reconcile',
        'finance.read','finance.voucher.create','finance.voucher.post','finance.voucher.reverse','finance.period.close',
        'finance.export','dashboard.read','dashboard.configure.self','reports.read','reports.export','reports.print'
    ]::text[]),
    ('viewer', ARRAY[
        'persons.read','repairs.read','inventory.read','sales.read','purchasing.read','cash.read','finance.read',
        'dashboard.read','dashboard.configure.self','reports.read','reports.print'
    ]::text[])
),
pairs AS (
    SELECT role_key, unnest(permission_keys) AS permission_key
    FROM role_matrix
)
INSERT INTO identity.role_permissions(role_id, permission_id)
SELECT role_row.role_id, permission_row.permission_id
FROM pairs
JOIN identity.roles role_row ON role_row.role_key = pairs.role_key
JOIN identity.permissions permission_row ON permission_row.permission_key = pairs.permission_key
ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION identity.has_account_permission(
    p_account_id uuid,
    p_permission_key text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, identity, pg_temp
AS $function$
DECLARE
    v_permission_id uuid;
    v_effect text;
BEGIN
    IF p_account_id IS NULL
       OR p_account_id = '00000000-0000-0000-0000-000000000000'::uuid
       OR p_permission_key IS NULL
       OR p_permission_key = ''
       OR p_permission_key = 'organization.bootstrap.assign_initial_owner_resources' THEN
        RETURN FALSE;
    END IF;

    SELECT permission.permission_id
      INTO v_permission_id
      FROM identity.accounts AS account
      JOIN identity.permissions AS permission
        ON permission.is_active
     WHERE account.account_id = p_account_id
       AND account.is_enabled
       AND permission.permission_key = p_permission_key;

    IF NOT FOUND THEN
        RETURN FALSE;
    END IF;

    IF identity.is_product_owner_account(p_account_id) THEN
        RETURN TRUE;
    END IF;

    SELECT grant_row.effect
      INTO v_effect
      FROM identity.account_permission_grants AS grant_row
     WHERE grant_row.account_id = p_account_id
       AND grant_row.permission_id = v_permission_id
       AND grant_row.scope_kind = 'global'
       AND grant_row.scope_id IS NULL
       AND grant_row.revoked_at_utc IS NULL;

    IF FOUND THEN
        RETURN v_effect = 'allow';
    END IF;

    RETURN EXISTS (
        SELECT 1
          FROM identity.account_roles AS account_role
          JOIN identity.role_permissions AS role_permission
            ON role_permission.role_id = account_role.role_id
         WHERE account_role.account_id = p_account_id
           AND role_permission.permission_id = v_permission_id
    );
END;
$function$;

CREATE OR REPLACE FUNCTION identity.has_live_account_permission(
    p_account_id uuid,
    p_session_id uuid,
    p_credential_version bigint,
    p_permission_key text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, identity, pg_temp
AS $function$
DECLARE
    v_permission_id uuid;
    v_effect text;
BEGIN
    IF p_account_id IS NULL
       OR p_account_id = '00000000-0000-0000-0000-000000000000'::uuid
       OR p_session_id IS NULL
       OR p_session_id = '00000000-0000-0000-0000-000000000000'::uuid
       OR p_credential_version IS NULL
       OR p_credential_version <= 0
       OR p_permission_key IS NULL
       OR p_permission_key = ''
       OR p_permission_key = 'organization.bootstrap.assign_initial_owner_resources' THEN
        RETURN FALSE;
    END IF;

    IF identity.is_product_owner_account(p_account_id) THEN
        RETURN identity.has_live_product_owner_permission(
            p_account_id, p_session_id, p_credential_version, p_permission_key);
    END IF;

    PERFORM 1
      FROM identity.accounts AS account
     WHERE account.account_id = p_account_id
       AND account.is_enabled
       AND account.credential_version = p_credential_version
     FOR SHARE OF account;
    IF NOT FOUND THEN
        RETURN FALSE;
    END IF;

    PERFORM 1
      FROM identity.sessions AS session
     WHERE session.session_id = p_session_id
       AND session.account_id = p_account_id
       AND session.revoked_at_utc IS NULL
       AND session.lease_expires_at_utc > clock_timestamp()
       AND session.last_seen_at_utc > clock_timestamp() - interval '15 minutes'
       AND session.created_at_utc > clock_timestamp() - interval '12 hours'
       AND session.credential_version_at_issue = p_credential_version
     FOR SHARE OF session;
    IF NOT FOUND THEN
        RETURN FALSE;
    END IF;

    SELECT permission.permission_id
      INTO v_permission_id
      FROM identity.permissions AS permission
     WHERE permission.permission_key = p_permission_key
       AND permission.is_active
     FOR SHARE;
    IF NOT FOUND THEN
        RETURN FALSE;
    END IF;

    PERFORM 1
      FROM identity.account_permission_grants AS grant_row
     WHERE grant_row.account_id = p_account_id
       AND grant_row.permission_id = v_permission_id
       AND grant_row.scope_kind = 'global'
       AND grant_row.scope_id IS NULL
       AND grant_row.revoked_at_utc IS NULL
     FOR SHARE OF grant_row;
    IF FOUND THEN
        SELECT grant_row.effect
          INTO v_effect
          FROM identity.account_permission_grants AS grant_row
         WHERE grant_row.account_id = p_account_id
           AND grant_row.permission_id = v_permission_id
           AND grant_row.scope_kind = 'global'
           AND grant_row.scope_id IS NULL
           AND grant_row.revoked_at_utc IS NULL;
        RETURN v_effect = 'allow';
    END IF;

    PERFORM 1
      FROM identity.account_roles AS account_role
      JOIN identity.roles AS role_row
        ON role_row.role_id = account_role.role_id
      JOIN identity.role_permissions AS role_permission
        ON role_permission.role_id = account_role.role_id
      WHERE account_role.account_id = p_account_id
        AND role_permission.permission_id = v_permission_id
      FOR SHARE OF account_role, role_row, role_permission;

    RETURN FOUND;
END;
$function$;

CREATE OR REPLACE FUNCTION identity.owner_create_account(
    p_actor_account_id uuid,
    p_actor_session_id uuid,
    p_actor_credential_version bigint,
    p_account_id uuid,
    p_login_name text,
    p_login_name_normalized text,
    p_password_hash text,
    p_password_hash_version smallint,
    p_display_name text,
    p_role_key text,
    p_reason text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, identity, pg_temp
AS $function$
DECLARE
    v_role_id uuid;
BEGIN
    IF NOT identity.has_live_product_owner_permission(
        p_actor_account_id, p_actor_session_id, p_actor_credential_version, 'identity.accounts.create') THEN
        RAISE EXCEPTION 'Owner account creation denied' USING ERRCODE = '42501';
    END IF;
    IF p_account_id IS NULL OR substring(p_account_id::text, 15, 1) <> '7'
       OR p_login_name IS NULL OR length(btrim(p_login_name)) = 0
       OR p_login_name_normalized IS NULL OR length(btrim(p_login_name_normalized)) = 0
       OR p_password_hash IS NULL OR length(p_password_hash) = 0 OR p_password_hash_version IS NULL OR p_password_hash_version < 1
       OR p_display_name IS NULL OR length(btrim(p_display_name)) = 0
       OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 3 AND 500 THEN
        RAISE EXCEPTION 'Invalid account creation payload' USING ERRCODE = '22023';
    END IF;

    SELECT role_row.role_id INTO v_role_id
      FROM identity.roles AS role_row
     WHERE role_row.role_key = p_role_key
       AND role_row.is_assignable
       AND role_row.role_key <> 'super_admin'
     FOR SHARE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Role is unknown or not assignable' USING ERRCODE = '22023';
    END IF;

    INSERT INTO identity.accounts
        (account_id, login_name, login_name_normalized, password_hash, password_hash_version,
         must_change_password, is_enabled, is_bootstrap_account, credential_version,
         failed_attempt_count, display_name, created_at_utc, updated_at_utc, created_by_account_id)
    VALUES
        (p_account_id, p_login_name, p_login_name_normalized, p_password_hash, p_password_hash_version,
         TRUE, TRUE, FALSE, 1, 0, p_display_name, clock_timestamp(), clock_timestamp(), p_actor_account_id);

    INSERT INTO identity.account_roles
        (account_id, role_id, assigned_at_utc, assigned_by_account_id, assignment_reason)
    VALUES (p_account_id, v_role_id, clock_timestamp(), p_actor_account_id, p_reason);

    INSERT INTO identity.security_audit_events
        (event_id, occurred_at_utc, actor_account_id, subject_account_id, event_type, outcome, correlation_id, details)
    VALUES
        (uuidv7(), clock_timestamp(), p_actor_account_id, p_account_id,
         'identity.account.created', 'success', 'owner-account-management',
         jsonb_build_object('role_key', p_role_key, 'reason', p_reason));

    RETURN p_account_id;
END;
$function$;

CREATE OR REPLACE FUNCTION identity.owner_assign_account_role(
    p_actor_account_id uuid,
    p_actor_session_id uuid,
    p_actor_credential_version bigint,
    p_target_account_id uuid,
    p_role_key text,
    p_reason text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, identity, pg_temp
AS $function$
DECLARE
    v_role_id uuid;
    v_previous_roles jsonb;
BEGIN
    IF NOT identity.has_live_product_owner_permission(
        p_actor_account_id, p_actor_session_id, p_actor_credential_version, 'identity.roles.assign') THEN
        RAISE EXCEPTION 'Owner role assignment denied' USING ERRCODE = '42501';
    END IF;
    IF p_target_account_id IS NULL OR p_target_account_id = p_actor_account_id
       OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 3 AND 500 THEN
        RAISE EXCEPTION 'Invalid role assignment payload' USING ERRCODE = '22023';
    END IF;
    IF identity.is_product_owner_account(p_target_account_id) THEN
        RAISE EXCEPTION 'The immutable Product Owner role cannot be changed' USING ERRCODE = '42501';
    END IF;

    SELECT role_row.role_id INTO v_role_id
      FROM identity.roles AS role_row
     WHERE role_row.role_key = p_role_key
       AND role_row.is_assignable
       AND role_row.role_key <> 'super_admin'
     FOR SHARE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Role is unknown or not assignable' USING ERRCODE = '22023';
    END IF;

    PERFORM 1 FROM identity.accounts WHERE account_id = p_target_account_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Target account was not found' USING ERRCODE = 'P0002';
    END IF;

    SELECT COALESCE(jsonb_agg(role_row.role_key ORDER BY role_row.role_key), '[]'::jsonb)
      INTO v_previous_roles
      FROM identity.account_roles AS account_role
      JOIN identity.roles AS role_row ON role_row.role_id = account_role.role_id
     WHERE account_role.account_id = p_target_account_id;

    DELETE FROM identity.account_roles WHERE account_id = p_target_account_id;
    INSERT INTO identity.account_roles
        (account_id, role_id, assigned_at_utc, assigned_by_account_id, assignment_reason)
    VALUES (p_target_account_id, v_role_id, clock_timestamp(), p_actor_account_id, p_reason);

    INSERT INTO identity.security_audit_events
        (event_id, occurred_at_utc, actor_account_id, subject_account_id, event_type, outcome, correlation_id, details)
    VALUES
        (uuidv7(), clock_timestamp(), p_actor_account_id, p_target_account_id,
         'identity.account.role_changed', 'success', 'owner-account-management',
         jsonb_build_object('previous_roles', v_previous_roles, 'new_role', p_role_key, 'reason', p_reason));
    RETURN TRUE;
END;
$function$;

CREATE OR REPLACE FUNCTION identity.owner_set_account_permission_grant(
    p_actor_account_id uuid,
    p_actor_session_id uuid,
    p_actor_credential_version bigint,
    p_target_account_id uuid,
    p_permission_key text,
    p_effect text,
    p_scope_kind text,
    p_scope_id uuid,
    p_reason text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, identity, pg_temp
AS $function$
DECLARE
    v_permission_id uuid;
    v_grant_id uuid;
    v_existing_grant_id uuid;
    v_existing_effect text;
    v_existing_reason text;
BEGIN
    IF NOT identity.has_live_product_owner_permission(
        p_actor_account_id, p_actor_session_id, p_actor_credential_version, 'identity.permissions.manage') THEN
        RAISE EXCEPTION 'Owner permission management denied' USING ERRCODE = '42501';
    END IF;
    IF p_target_account_id IS NULL OR p_target_account_id = p_actor_account_id
       OR p_effect NOT IN ('allow', 'deny')
       OR p_scope_kind NOT IN ('global', 'self', 'assigned', 'branch', 'warehouse')
       OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 3 AND 500
       OR ((p_scope_kind IN ('branch', 'warehouse')) <> (p_scope_id IS NOT NULL)) THEN
        RAISE EXCEPTION 'Invalid permission grant payload' USING ERRCODE = '22023';
    END IF;
    IF identity.is_product_owner_account(p_target_account_id) THEN
        RAISE EXCEPTION 'The immutable Product Owner permissions cannot be overridden' USING ERRCODE = '42501';
    END IF;

    SELECT permission.permission_id INTO v_permission_id
      FROM identity.permissions AS permission
     WHERE permission.permission_key = p_permission_key
       AND permission.is_active
       AND permission.permission_key <> 'organization.bootstrap.assign_initial_owner_resources'
     FOR SHARE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Permission is unknown, inactive or bootstrap-only' USING ERRCODE = '22023';
    END IF;
    PERFORM 1 FROM identity.accounts WHERE account_id = p_target_account_id AND is_enabled FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Target account is missing or disabled' USING ERRCODE = 'P0002';
    END IF;

    -- Exact replay returns the same committed grant. A changed effect or reason
    -- never edits the original grant: close its active interval and append a new row.
    SELECT grant_row.account_permission_grant_id,
           grant_row.effect,
           grant_row.grant_reason
      INTO v_existing_grant_id, v_existing_effect, v_existing_reason
      FROM identity.account_permission_grants AS grant_row
     WHERE grant_row.account_id = p_target_account_id
       AND grant_row.permission_id = v_permission_id
       AND grant_row.scope_kind = p_scope_kind
       AND grant_row.scope_id IS NOT DISTINCT FROM p_scope_id
       AND grant_row.revoked_at_utc IS NULL
     FOR UPDATE;
    IF FOUND THEN
        IF v_existing_effect = p_effect AND v_existing_reason = p_reason THEN
            RETURN v_existing_grant_id;
        END IF;

        UPDATE identity.account_permission_grants
           SET revoked_at_utc = clock_timestamp(),
               revoked_by_account_id = p_actor_account_id,
               revoke_reason = 'superseded by a subsequent Owner permission decision'
         WHERE account_permission_grant_id = v_existing_grant_id
           AND revoked_at_utc IS NULL;
    END IF;

    INSERT INTO identity.account_permission_grants
        (account_permission_grant_id, account_id, permission_id, effect, scope_kind, scope_id,
         granted_by_account_id, granted_at_utc, grant_reason)
    VALUES
        (uuidv7(), p_target_account_id, v_permission_id, p_effect, p_scope_kind, p_scope_id,
         p_actor_account_id, clock_timestamp(), p_reason)
    RETURNING account_permission_grant_id INTO v_grant_id;

    INSERT INTO identity.security_audit_events
        (event_id, occurred_at_utc, actor_account_id, subject_account_id, event_type, outcome, correlation_id, details)
    VALUES
        (uuidv7(), clock_timestamp(), p_actor_account_id, p_target_account_id,
         'identity.account.permission_override_set', 'success', 'owner-account-management',
         jsonb_build_object('permission_key', p_permission_key, 'effect', p_effect,
                            'scope_kind', p_scope_kind, 'scope_id', p_scope_id, 'reason', p_reason));

    RETURN v_grant_id;
END;
$function$;

CREATE OR REPLACE FUNCTION identity.owner_revoke_account_permission_grant(
    p_actor_account_id uuid,
    p_actor_session_id uuid,
    p_actor_credential_version bigint,
    p_target_account_id uuid,
    p_grant_id uuid,
    p_reason text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, identity, pg_temp
AS $function$
DECLARE
    v_permission_key text;
    v_scope_kind text;
BEGIN
    IF NOT identity.has_live_product_owner_permission(
        p_actor_account_id, p_actor_session_id, p_actor_credential_version, 'identity.permissions.manage') THEN
        RAISE EXCEPTION 'Owner permission revoke denied' USING ERRCODE = '42501';
    END IF;
    IF p_target_account_id IS NULL OR p_target_account_id = p_actor_account_id
       OR p_grant_id IS NULL
       OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 3 AND 500 THEN
        RAISE EXCEPTION 'Invalid permission revoke payload' USING ERRCODE = '22023';
    END IF;
    IF identity.is_product_owner_account(p_target_account_id) THEN
        RAISE EXCEPTION 'The immutable Product Owner permissions cannot be revoked' USING ERRCODE = '42501';
    END IF;

    UPDATE identity.account_permission_grants AS grant_row
       SET revoked_at_utc = clock_timestamp(),
           revoked_by_account_id = p_actor_account_id,
           revoke_reason = p_reason
      FROM identity.permissions AS permission
     WHERE grant_row.account_permission_grant_id = p_grant_id
       AND grant_row.account_id = p_target_account_id
       AND grant_row.permission_id = permission.permission_id
       AND grant_row.revoked_at_utc IS NULL
    RETURNING permission.permission_key, grant_row.scope_kind
         INTO v_permission_key, v_scope_kind;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Active permission override was not found' USING ERRCODE = 'P0002';
    END IF;

    INSERT INTO identity.security_audit_events
        (event_id, occurred_at_utc, actor_account_id, subject_account_id, event_type, outcome, correlation_id, details)
    VALUES
        (uuidv7(), clock_timestamp(), p_actor_account_id, p_target_account_id,
         'identity.account.permission_override_revoked', 'success', 'owner-account-management',
         jsonb_build_object('permission_key', v_permission_key, 'scope_kind', v_scope_kind, 'reason', p_reason));

    RETURN TRUE;
END;
$function$;

CREATE OR REPLACE FUNCTION identity.owner_revoke_account_sessions(
    p_actor_account_id uuid,
    p_actor_session_id uuid,
    p_actor_credential_version bigint,
    p_target_account_id uuid,
    p_reason text
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, identity, pg_temp
AS $function$
DECLARE
    v_revoked_count integer;
BEGIN
    IF NOT identity.has_live_product_owner_permission(
        p_actor_account_id, p_actor_session_id, p_actor_credential_version, 'identity.sessions.revoke') THEN
        RAISE EXCEPTION 'Owner session revocation denied' USING ERRCODE = '42501';
    END IF;
    IF p_target_account_id IS NULL OR p_target_account_id = p_actor_account_id
       OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 3 AND 500 THEN
        RAISE EXCEPTION 'Invalid session revoke payload' USING ERRCODE = '22023';
    END IF;
    IF identity.is_product_owner_account(p_target_account_id) THEN
        RAISE EXCEPTION 'The immutable Product Owner sessions cannot be revoked through employee administration' USING ERRCODE = '42501';
    END IF;

    UPDATE identity.sessions
       SET revoked_at_utc = clock_timestamp(),
           revoke_reason = 'owner_revoked'
     WHERE account_id = p_target_account_id
       AND revoked_at_utc IS NULL;
    GET DIAGNOSTICS v_revoked_count = ROW_COUNT;

    INSERT INTO identity.security_audit_events
        (event_id, occurred_at_utc, actor_account_id, subject_account_id, event_type, outcome, correlation_id, details)
    VALUES
        (uuidv7(), clock_timestamp(), p_actor_account_id, p_target_account_id,
         'identity.account.sessions_revoked', 'success', 'owner-account-management',
         jsonb_build_object('revoked_count', v_revoked_count, 'reason', p_reason));

    RETURN v_revoked_count;
END;
$function$;

-- The shared schema owner is the only owner of the mutation routines.
ALTER FUNCTION identity.has_account_permission(uuid, text) OWNER TO mdgsm_schema_owner;
ALTER FUNCTION identity.has_live_account_permission(uuid, uuid, bigint, text) OWNER TO mdgsm_schema_owner;
ALTER FUNCTION identity.owner_create_account(uuid, uuid, bigint, uuid, text, text, text, smallint, text, text, text)
    OWNER TO mdgsm_schema_owner;
ALTER FUNCTION identity.owner_assign_account_role(uuid, uuid, bigint, uuid, text, text)
    OWNER TO mdgsm_schema_owner;
ALTER FUNCTION identity.owner_set_account_permission_grant(uuid, uuid, bigint, uuid, text, text, text, uuid, text)
    OWNER TO mdgsm_schema_owner;
ALTER FUNCTION identity.owner_revoke_account_permission_grant(uuid, uuid, bigint, uuid, uuid, text)
    OWNER TO mdgsm_schema_owner;
ALTER FUNCTION identity.owner_revoke_account_sessions(uuid, uuid, bigint, uuid, text)
    OWNER TO mdgsm_schema_owner;

REVOKE ALL ON TABLE identity.account_permission_grants FROM PUBLIC;
REVOKE ALL ON FUNCTION identity.has_account_permission(uuid, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION identity.has_live_account_permission(uuid, uuid, bigint, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION identity.owner_create_account(uuid, uuid, bigint, uuid, text, text, text, smallint, text, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION identity.owner_assign_account_role(uuid, uuid, bigint, uuid, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION identity.owner_set_account_permission_grant(uuid, uuid, bigint, uuid, text, text, text, uuid, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION identity.owner_revoke_account_permission_grant(uuid, uuid, bigint, uuid, uuid, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION identity.owner_revoke_account_sessions(uuid, uuid, bigint, uuid, text) FROM PUBLIC;

GRANT SELECT, INSERT, UPDATE ON identity.account_permission_grants TO mdgsm_schema_owner;
GRANT EXECUTE ON FUNCTION identity.has_account_permission(uuid, text) TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.has_live_account_permission(uuid, uuid, bigint, text) TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.owner_create_account(uuid, uuid, bigint, uuid, text, text, text, smallint, text, text, text) TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.owner_assign_account_role(uuid, uuid, bigint, uuid, text, text) TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.owner_set_account_permission_grant(uuid, uuid, bigint, uuid, text, text, text, uuid, text) TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.owner_revoke_account_permission_grant(uuid, uuid, bigint, uuid, uuid, text) TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.owner_revoke_account_sessions(uuid, uuid, bigint, uuid, text) TO mdgsm_runtime;

COMMENT ON FUNCTION identity.has_live_account_permission(uuid, uuid, bigint, text) IS
    'Current IdentityAccess authorization for ordinary accounts. Exact session and credential version are validated and permission/grant/role rows are locked FOR SHARE; explicit global account override wins over the role baseline. Immutable Product Owner authority delegates to Migration 0031.';
COMMENT ON FUNCTION identity.owner_set_account_permission_grant(uuid, uuid, bigint, uuid, text, text, text, uuid, text) IS
    'Owner-only, live-session checked append-only override replacement. Exact replay returns the same active GrantId; a changed effect/reason closes the prior row and appends a new row. Organization remains authoritative for Branch/Warehouse resource existence and assignment validation; opaque scope IDs never replace that validation.';


-- Owner-only read projections for the management workspace. The API never receives
-- direct SELECT on IdentityAccess account/grant tables.
CREATE OR REPLACE FUNCTION identity.owner_list_accounts(
    p_actor_account_id uuid,
    p_actor_session_id uuid,
    p_actor_credential_version bigint
)
RETURNS TABLE (
    account_id uuid,
    login_name text,
    display_name text,
    is_enabled boolean,
    role_keys text,
    created_at_utc timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, identity, pg_temp
AS $function$
BEGIN
    IF NOT identity.has_live_product_owner_permission(
        p_actor_account_id, p_actor_session_id, p_actor_credential_version, 'identity.accounts.read') THEN
        RAISE EXCEPTION 'Owner account listing denied' USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT account.account_id,
           account.login_name,
           COALESCE(account.display_name, ''),
           account.is_enabled,
           COALESCE(string_agg(role_row.role_key, ',' ORDER BY role_row.role_key), ''),
           account.created_at_utc
      FROM identity.accounts AS account
      LEFT JOIN identity.account_roles AS account_role
        ON account_role.account_id = account.account_id
      LEFT JOIN identity.roles AS role_row
        ON role_row.role_id = account_role.role_id
     WHERE NOT identity.is_product_owner_account(account.account_id)
     GROUP BY account.account_id, account.login_name, account.display_name,
              account.is_enabled, account.created_at_utc
     ORDER BY account.created_at_utc DESC, account.account_id
     LIMIT 250;
END;
$function$;

CREATE OR REPLACE FUNCTION identity.owner_list_assignable_roles(
    p_actor_account_id uuid,
    p_actor_session_id uuid,
    p_actor_credential_version bigint
)
RETURNS TABLE (role_key text, display_name text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, identity, pg_temp
AS $function$
BEGIN
    IF NOT identity.has_live_product_owner_permission(
        p_actor_account_id, p_actor_session_id, p_actor_credential_version, 'identity.roles.assign') THEN
        RAISE EXCEPTION 'Owner role catalog read denied' USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT role_row.role_key, role_row.display_name
      FROM identity.roles AS role_row
     WHERE role_row.is_assignable
       AND role_row.role_key <> 'super_admin'
     ORDER BY role_row.display_name, role_row.role_key;
END;
$function$;

CREATE OR REPLACE FUNCTION identity.owner_list_manageable_permissions(
    p_actor_account_id uuid,
    p_actor_session_id uuid,
    p_actor_credential_version bigint
)
RETURNS TABLE (permission_key text, display_name text, risk_level text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, identity, pg_temp
AS $function$
BEGIN
    IF NOT identity.has_live_product_owner_permission(
        p_actor_account_id, p_actor_session_id, p_actor_credential_version, 'identity.permissions.manage') THEN
        RAISE EXCEPTION 'Owner permission catalog read denied' USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT permission.permission_key, permission.display_name, permission.risk_level
      FROM identity.permissions AS permission
     WHERE permission.is_active
       AND permission.permission_key <> 'organization.bootstrap.assign_initial_owner_resources'
     ORDER BY permission.permission_key;
END;
$function$;

CREATE OR REPLACE FUNCTION identity.owner_list_account_permission_grants(
    p_actor_account_id uuid,
    p_actor_session_id uuid,
    p_actor_credential_version bigint,
    p_target_account_id uuid
)
RETURNS TABLE (
    account_permission_grant_id uuid,
    permission_key text,
    effect text,
    scope_kind text,
    scope_id uuid,
    grant_reason text,
    granted_at_utc timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, identity, pg_temp
AS $function$
BEGIN
    IF NOT identity.has_live_product_owner_permission(
        p_actor_account_id, p_actor_session_id, p_actor_credential_version, 'identity.permissions.manage') THEN
        RAISE EXCEPTION 'Owner account permission listing denied' USING ERRCODE = '42501';
    END IF;
    IF p_target_account_id IS NULL OR p_target_account_id = p_actor_account_id
       OR identity.is_product_owner_account(p_target_account_id) THEN
        RAISE EXCEPTION 'Owner or self permission records are not managed as employee grants' USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT grant_row.account_permission_grant_id,
           permission.permission_key,
           grant_row.effect,
           grant_row.scope_kind,
           grant_row.scope_id,
           grant_row.grant_reason,
           grant_row.granted_at_utc
      FROM identity.account_permission_grants AS grant_row
      JOIN identity.permissions AS permission
        ON permission.permission_id = grant_row.permission_id
     WHERE grant_row.account_id = p_target_account_id
       AND grant_row.revoked_at_utc IS NULL
     ORDER BY grant_row.granted_at_utc DESC, grant_row.account_permission_grant_id;
END;
$function$;

ALTER FUNCTION identity.owner_list_accounts(uuid, uuid, bigint) OWNER TO mdgsm_schema_owner;
ALTER FUNCTION identity.owner_list_assignable_roles(uuid, uuid, bigint) OWNER TO mdgsm_schema_owner;
ALTER FUNCTION identity.owner_list_manageable_permissions(uuid, uuid, bigint) OWNER TO mdgsm_schema_owner;
ALTER FUNCTION identity.owner_list_account_permission_grants(uuid, uuid, bigint, uuid) OWNER TO mdgsm_schema_owner;

REVOKE ALL ON FUNCTION identity.owner_list_accounts(uuid, uuid, bigint) FROM PUBLIC;
REVOKE ALL ON FUNCTION identity.owner_list_assignable_roles(uuid, uuid, bigint) FROM PUBLIC;
REVOKE ALL ON FUNCTION identity.owner_list_manageable_permissions(uuid, uuid, bigint) FROM PUBLIC;
REVOKE ALL ON FUNCTION identity.owner_list_account_permission_grants(uuid, uuid, bigint, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION identity.owner_list_accounts(uuid, uuid, bigint) TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.owner_list_assignable_roles(uuid, uuid, bigint) TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.owner_list_manageable_permissions(uuid, uuid, bigint) TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.owner_list_account_permission_grants(uuid, uuid, bigint, uuid) TO mdgsm_runtime;


-- Source modules call this only after Organization has resolved the exact active
-- Branch/Warehouse and assignment for the current Account. The scope selector is
-- not itself proof that a resource exists or is assigned to the caller.
CREATE OR REPLACE FUNCTION identity.has_live_account_permission_for_scope(
    p_account_id uuid,
    p_session_id uuid,
    p_credential_version bigint,
    p_permission_key text,
    p_scope_kind text,
    p_scope_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, identity, pg_temp
AS $function$
DECLARE
    v_permission_id uuid;
    v_effect text;
BEGIN
    IF p_account_id IS NULL
       OR p_account_id = '00000000-0000-0000-0000-000000000000'::uuid
       OR p_session_id IS NULL
       OR p_session_id = '00000000-0000-0000-0000-000000000000'::uuid
       OR p_credential_version IS NULL
       OR p_credential_version <= 0
       OR p_permission_key IS NULL
       OR p_permission_key = ''
       OR p_permission_key = 'organization.bootstrap.assign_initial_owner_resources'
       OR p_scope_kind NOT IN ('global', 'self', 'assigned', 'branch', 'warehouse')
       OR ((p_scope_kind IN ('branch', 'warehouse')) <> (p_scope_id IS NOT NULL))
       OR (p_scope_kind IN ('global', 'self', 'assigned') AND p_scope_id IS NOT NULL) THEN
        RETURN FALSE;
    END IF;

    IF identity.is_product_owner_account(p_account_id) THEN
        RETURN identity.has_live_product_owner_permission(
            p_account_id, p_session_id, p_credential_version, p_permission_key);
    END IF;

    PERFORM 1
      FROM identity.accounts AS account
     WHERE account.account_id = p_account_id
       AND account.is_enabled
       AND account.credential_version = p_credential_version
     FOR SHARE OF account;
    IF NOT FOUND THEN
        RETURN FALSE;
    END IF;

    PERFORM 1
      FROM identity.sessions AS session
     WHERE session.session_id = p_session_id
       AND session.account_id = p_account_id
       AND session.revoked_at_utc IS NULL
       AND session.lease_expires_at_utc > clock_timestamp()
       AND session.last_seen_at_utc > clock_timestamp() - interval '15 minutes'
       AND session.created_at_utc > clock_timestamp() - interval '12 hours'
       AND session.credential_version_at_issue = p_credential_version
     FOR SHARE OF session;
    IF NOT FOUND THEN
        RETURN FALSE;
    END IF;

    SELECT permission.permission_id
      INTO v_permission_id
      FROM identity.permissions AS permission
     WHERE permission.permission_key = p_permission_key
       AND permission.is_active
     FOR SHARE;
    IF NOT FOUND THEN
        RETURN FALSE;
    END IF;

    -- The most specific account override wins. This permits an explicit
    -- Branch/Warehouse deny to narrow an inherited role grant, and a scoped
    -- allow to expand only that exact Organization-resolved resource.
    PERFORM 1
      FROM identity.account_permission_grants AS grant_row
     WHERE grant_row.account_id = p_account_id
       AND grant_row.permission_id = v_permission_id
       AND grant_row.scope_kind = p_scope_kind
       AND grant_row.scope_id IS NOT DISTINCT FROM p_scope_id
       AND grant_row.revoked_at_utc IS NULL
     FOR SHARE OF grant_row;
    IF FOUND THEN
        SELECT grant_row.effect
          INTO v_effect
          FROM identity.account_permission_grants AS grant_row
         WHERE grant_row.account_id = p_account_id
           AND grant_row.permission_id = v_permission_id
           AND grant_row.scope_kind = p_scope_kind
           AND grant_row.scope_id IS NOT DISTINCT FROM p_scope_id
           AND grant_row.revoked_at_utc IS NULL;
        RETURN v_effect = 'allow';
    END IF;

    IF p_scope_kind <> 'global' THEN
        PERFORM 1
          FROM identity.account_permission_grants AS grant_row
         WHERE grant_row.account_id = p_account_id
           AND grant_row.permission_id = v_permission_id
           AND grant_row.scope_kind = 'global'
           AND grant_row.scope_id IS NULL
           AND grant_row.revoked_at_utc IS NULL
         FOR SHARE OF grant_row;
        IF FOUND THEN
            SELECT grant_row.effect
              INTO v_effect
              FROM identity.account_permission_grants AS grant_row
             WHERE grant_row.account_id = p_account_id
               AND grant_row.permission_id = v_permission_id
               AND grant_row.scope_kind = 'global'
               AND grant_row.scope_id IS NULL
               AND grant_row.revoked_at_utc IS NULL;
            RETURN v_effect = 'allow';
        END IF;
    END IF;

    PERFORM 1
      FROM identity.account_roles AS account_role
      JOIN identity.roles AS role_row
        ON role_row.role_id = account_role.role_id
      JOIN identity.role_permissions AS role_permission
        ON role_permission.role_id = account_role.role_id
     WHERE account_role.account_id = p_account_id
       AND role_permission.permission_id = v_permission_id
     FOR SHARE OF account_role, role_row, role_permission;

    RETURN FOUND;
END;
$function$;

ALTER FUNCTION identity.has_live_account_permission_for_scope(uuid, uuid, bigint, text, text, uuid)
    OWNER TO mdgsm_schema_owner;
REVOKE ALL ON FUNCTION identity.has_live_account_permission_for_scope(uuid, uuid, bigint, text, text, uuid)
    FROM PUBLIC;
GRANT EXECUTE ON FUNCTION identity.has_live_account_permission_for_scope(uuid, uuid, bigint, text, text, uuid)
    TO mdgsm_runtime;

COMMENT ON FUNCTION identity.has_live_account_permission_for_scope(uuid, uuid, bigint, text, text, uuid) IS
    'Live-session permission evaluator with exact account override precedence for global/self/assigned/Branch/Warehouse selectors. Caller must first obtain and retain authoritative Organization resource/assignment validation for Branch/Warehouse scope. All permission/session/grant/role facts are locked FOR SHARE until the caller transaction ends.';


-- Session-bound effective permission list used by Desktop navigation. Permission
-- keys are returned only after the same server-side session and credential checks
-- used by protected domain endpoints. Bootstrap-only permission is never returned.
CREATE OR REPLACE FUNCTION identity.list_live_account_permissions(
    p_account_id uuid,
    p_session_id uuid,
    p_credential_version bigint
)
RETURNS TABLE (permission_key text)
LANGUAGE sql
SECURITY DEFINER
SET search_path = pg_catalog, identity, pg_temp
AS $function$
    SELECT permission.permission_key
      FROM identity.permissions AS permission
     WHERE permission.is_active
       AND permission.permission_key <> 'organization.bootstrap.assign_initial_owner_resources'
       AND identity.has_live_account_permission(
           p_account_id, p_session_id, p_credential_version, permission.permission_key)
     ORDER BY permission.permission_key;
$function$;

ALTER FUNCTION identity.list_live_account_permissions(uuid, uuid, bigint)
    OWNER TO mdgsm_schema_owner;
REVOKE ALL ON FUNCTION identity.list_live_account_permissions(uuid, uuid, bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION identity.list_live_account_permissions(uuid, uuid, bigint) TO mdgsm_runtime;

COMMENT ON FUNCTION identity.list_live_account_permissions(uuid, uuid, bigint) IS
    'Returns only current effective permission keys for this exact live session, including explicit account allow/deny overrides and immutable Owner authority. Bootstrap-only permission is never included. Runtime receives EXECUTE only.';


-- Owner-only employee account status changes. Every actual transition invalidates
-- existing sessions by advancing CredentialVersion and writing session revocations.
CREATE OR REPLACE FUNCTION identity.owner_set_account_enabled(
    p_actor_account_id uuid,
    p_actor_session_id uuid,
    p_actor_credential_version bigint,
    p_target_account_id uuid,
    p_is_enabled boolean,
    p_reason text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, identity, pg_temp
AS $function$
DECLARE
    v_previous_enabled boolean;
BEGIN
    IF NOT identity.has_live_product_owner_permission(
        p_actor_account_id, p_actor_session_id, p_actor_credential_version, 'identity.accounts.update') THEN
        RAISE EXCEPTION 'Owner account status change denied' USING ERRCODE = '42501';
    END IF;
    IF p_target_account_id IS NULL OR p_target_account_id = p_actor_account_id
       OR p_is_enabled IS NULL
       OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 3 AND 500 THEN
        RAISE EXCEPTION 'Invalid account status payload' USING ERRCODE = '22023';
    END IF;
    IF identity.is_product_owner_account(p_target_account_id) THEN
        RAISE EXCEPTION 'The immutable Product Owner account cannot be disabled or edited' USING ERRCODE = '42501';
    END IF;

    SELECT account.is_enabled
      INTO v_previous_enabled
      FROM identity.accounts AS account
     WHERE account.account_id = p_target_account_id
     FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Target account was not found' USING ERRCODE = 'P0002';
    END IF;

    IF v_previous_enabled = p_is_enabled THEN
        RETURN TRUE;
    END IF;

    UPDATE identity.accounts
       SET is_enabled = p_is_enabled,
           credential_version = credential_version + 1,
           failed_attempt_count = 0,
           failure_window_started_at = NULL,
           locked_until = NULL,
           updated_at_utc = clock_timestamp()
     WHERE account_id = p_target_account_id;

    UPDATE identity.sessions
       SET revoked_at_utc = clock_timestamp(),
           revoke_reason = CASE WHEN p_is_enabled THEN 'owner_account_reenabled' ELSE 'owner_account_disabled' END
     WHERE account_id = p_target_account_id
       AND revoked_at_utc IS NULL;

    INSERT INTO identity.security_audit_events
        (event_id, occurred_at_utc, actor_account_id, subject_account_id, event_type, outcome, correlation_id, details)
    VALUES
        (uuidv7(), clock_timestamp(), p_actor_account_id, p_target_account_id,
         'identity.account.enabled_changed', 'success', 'owner-account-management',
         jsonb_build_object('previous_enabled', v_previous_enabled,
                            'new_enabled', p_is_enabled, 'reason', p_reason));

    RETURN TRUE;
END;
$function$;

-- Owner-only password reset for a non-owner account. The caller supplies only
-- an already-hashed password; no raw credential is persisted or placed in audit.
CREATE OR REPLACE FUNCTION identity.owner_reset_account_password(
    p_actor_account_id uuid,
    p_actor_session_id uuid,
    p_actor_credential_version bigint,
    p_target_account_id uuid,
    p_password_hash text,
    p_password_hash_version smallint,
    p_reason text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, identity, pg_temp
AS $function$
BEGIN
    IF NOT identity.has_live_product_owner_permission(
        p_actor_account_id, p_actor_session_id, p_actor_credential_version, 'identity.credentials.reset') THEN
        RAISE EXCEPTION 'Owner credential reset denied' USING ERRCODE = '42501';
    END IF;
    IF p_target_account_id IS NULL OR p_target_account_id = p_actor_account_id
       OR p_password_hash IS NULL OR length(p_password_hash) = 0
       OR p_password_hash_version IS NULL OR p_password_hash_version < 1
       OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 3 AND 500 THEN
        RAISE EXCEPTION 'Invalid account password reset payload' USING ERRCODE = '22023';
    END IF;
    IF identity.is_product_owner_account(p_target_account_id) THEN
        RAISE EXCEPTION 'The immutable Product Owner credential cannot be reset through employee administration' USING ERRCODE = '42501';
    END IF;

    UPDATE identity.accounts
       SET password_hash = p_password_hash,
           password_hash_version = p_password_hash_version,
           must_change_password = TRUE,
           credential_version = credential_version + 1,
           failed_attempt_count = 0,
           failure_window_started_at = NULL,
           locked_until = NULL,
           updated_at_utc = clock_timestamp()
     WHERE account_id = p_target_account_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Target account was not found' USING ERRCODE = 'P0002';
    END IF;

    UPDATE identity.sessions
       SET revoked_at_utc = clock_timestamp(),
           revoke_reason = 'owner_password_reset'
     WHERE account_id = p_target_account_id
       AND revoked_at_utc IS NULL;

    INSERT INTO identity.security_audit_events
        (event_id, occurred_at_utc, actor_account_id, subject_account_id, event_type, outcome, correlation_id, details)
    VALUES
        (uuidv7(), clock_timestamp(), p_actor_account_id, p_target_account_id,
         'identity.account.password_reset', 'success', 'owner-account-management',
         jsonb_build_object('must_change_password', TRUE, 'reason', p_reason));

    RETURN TRUE;
END;
$function$;

ALTER FUNCTION identity.owner_set_account_enabled(uuid, uuid, bigint, uuid, boolean, text)
    OWNER TO mdgsm_schema_owner;
ALTER FUNCTION identity.owner_reset_account_password(uuid, uuid, bigint, uuid, text, smallint, text)
    OWNER TO mdgsm_schema_owner;

REVOKE ALL ON FUNCTION identity.owner_set_account_enabled(uuid, uuid, bigint, uuid, boolean, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION identity.owner_reset_account_password(uuid, uuid, bigint, uuid, text, smallint, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION identity.owner_set_account_enabled(uuid, uuid, bigint, uuid, boolean, text) TO mdgsm_runtime;
GRANT EXECUTE ON FUNCTION identity.owner_reset_account_password(uuid, uuid, bigint, uuid, text, smallint, text) TO mdgsm_runtime;

COMMENT ON FUNCTION identity.owner_set_account_enabled(uuid, uuid, bigint, uuid, boolean, text) IS
    'Owner-only account status transition. Prevents self/Owner targeting; increments CredentialVersion and revokes all target sessions on any real state change. Runtime receives EXECUTE only.';
COMMENT ON FUNCTION identity.owner_reset_account_password(uuid, uuid, bigint, uuid, text, smallint, text) IS
    'Owner-only employee password reset. Accepts only password hash/version, forces change at next login, increments CredentialVersion and revokes all target sessions. Owner credentials remain on separate recovery flow.';
