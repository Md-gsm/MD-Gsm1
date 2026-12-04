\set ON_ERROR_STOP on
\pset pager off

BEGIN;

DO $o46$
DECLARE
    v_o46_role_count integer;
    v_api_membership_count integer;
    v_api_oid oid;
    v_executor_oid oid;
    v_owner_oid oid;
    v_runtime_oid oid;
    v_schema_owner oid;
    v_routine_count integer;
BEGIN
    IF current_setting('server_version_num')::integer < 180000
       OR current_setting('server_version_num')::integer >= 190000 THEN
        RAISE EXCEPTION 'O-46 maintenance requires PostgreSQL 18.x';
    END IF;
    IF current_database() <> 'mdgsm' OR NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r
        WHERE r.rolname=session_user AND r.rolsuper
    ) OR current_user <> session_user THEN
        RAISE EXCEPTION 'O-46 maintenance requires the local mdgsm cluster-superuser session';
    END IF;
    IF pg_catalog.to_regclass('identity.accounts') IS NULL OR
       pg_catalog.to_regclass('identity.bootstrap_challenges') IS NULL OR
       pg_catalog.to_regclass('identity.product_owner_bindings') IS NULL OR
       pg_catalog.to_regclass('identity.bootstrap_operations') IS NULL OR
       pg_catalog.to_regclass('identity.security_audit_events') IS NULL THEN
        RAISE EXCEPTION 'O-46 requires IdentityAccess migrations 0003 and 0010 to be applied first';
    END IF;

    SELECT count(*) INTO v_o46_role_count
    FROM pg_catalog.pg_roles
    WHERE rolname IN ('mdgsm_identity_bootstrap_fn_owner','mdgsm_bootstrap_executor');

    IF v_o46_role_count = 0 THEN
        EXECUTE 'CREATE ROLE mdgsm_identity_bootstrap_fn_owner NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS';
        EXECUTE 'CREATE ROLE mdgsm_bootstrap_executor NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS';
    ELSIF v_o46_role_count <> 2 THEN
        RAISE EXCEPTION 'Partial O-46 principal state detected; refusing automatic repair';
    END IF;

    SELECT oid INTO v_api_oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_api_runtime';
    SELECT oid INTO v_runtime_oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_runtime';
    SELECT oid INTO v_executor_oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor';
    SELECT oid INTO v_owner_oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner';

    IF v_api_oid IS NULL OR v_runtime_oid IS NULL THEN
        RAISE EXCEPTION 'Existing mdgsm_api_runtime and mdgsm_runtime principals are required';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r
        WHERE r.oid=v_api_oid AND r.rolcanlogin AND r.rolinherit
          AND NOT r.rolsuper AND NOT r.rolcreatedb AND NOT r.rolcreaterole
          AND NOT r.rolreplication AND NOT r.rolbypassrls
    ) THEN RAISE EXCEPTION 'Existing API LOGIN attributes do not match the O-46 contract'; END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r
        WHERE r.oid=v_runtime_oid AND NOT r.rolcanlogin AND NOT r.rolinherit
          AND NOT r.rolsuper AND NOT r.rolcreatedb AND NOT r.rolcreaterole
          AND NOT r.rolreplication AND NOT r.rolbypassrls
    ) THEN RAISE EXCEPTION 'Existing runtime group attributes do not match the O-46 contract'; END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r
        JOIN pg_catalog.pg_authid a ON a.oid=r.oid
        WHERE r.oid=v_executor_oid AND NOT r.rolcanlogin AND NOT r.rolinherit
          AND NOT r.rolsuper AND NOT r.rolcreatedb AND NOT r.rolcreaterole
          AND NOT r.rolreplication AND NOT r.rolbypassrls
          AND a.rolpassword IS NULL AND a.rolvaliduntil IS NULL
    ) OR NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r
        JOIN pg_catalog.pg_authid a ON a.oid=r.oid
        WHERE r.oid=v_owner_oid AND NOT r.rolcanlogin AND NOT r.rolinherit
          AND NOT r.rolsuper AND NOT r.rolcreatedb AND NOT r.rolcreaterole
          AND NOT r.rolreplication AND NOT r.rolbypassrls
          AND a.rolpassword IS NULL AND a.rolvaliduntil IS NULL
    ) THEN
        RAISE EXCEPTION 'O-46 principal attributes drifted; refusing to continue';
    END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        WHERE m.member IN (v_executor_oid,v_owner_oid)
           OR (m.roleid IN (v_executor_oid,v_owner_oid) AND m.member <> v_api_oid)
    ) THEN RAISE EXCEPTION 'Unexpected nested/third-party membership involving an O-46 principal'; END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        WHERE m.member=v_api_oid AND m.roleid=v_runtime_oid
          AND m.inherit_option AND NOT m.set_option AND NOT m.admin_option
    ) THEN
        RAISE EXCEPTION 'The existing API-to-runtime membership is absent or not exact';
    END IF;

    SELECT count(*) INTO v_api_membership_count
    FROM pg_catalog.pg_auth_members m WHERE m.member=v_api_oid;

    IF v_api_membership_count NOT IN (1,2) THEN
        RAISE EXCEPTION 'API role has unexpected direct membership edges';
    END IF;
    IF v_api_membership_count = 2 AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        WHERE m.member=v_api_oid AND m.roleid=v_executor_oid
          AND NOT m.inherit_option AND m.set_option AND NOT m.admin_option
    ) THEN
        RAISE EXCEPTION 'Existing API-to-Executor membership is not the approved SET-only edge';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_namespace n
        WHERE n.nspname='identity_bootstrap'
    ) THEN
        EXECUTE 'CREATE SCHEMA identity_bootstrap AUTHORIZATION mdgsm_identity_bootstrap_fn_owner';
    END IF;

    SELECT n.nspowner INTO v_schema_owner
    FROM pg_catalog.pg_namespace n
    WHERE n.nspname='identity_bootstrap';

    IF v_schema_owner IS DISTINCT FROM v_owner_oid THEN
        RAISE EXCEPTION 'identity_bootstrap schema owner is not the approved function-owner';
    END IF;

    SELECT count(*) INTO v_routine_count
    FROM pg_catalog.pg_proc p
    JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname='identity_bootstrap';
    IF v_routine_count<>0 THEN
        RAISE EXCEPTION 'Provision must run before Install; existing O-46 routines require Verify/Install, not Provision';
    END IF;

    IF EXISTS (SELECT 1 FROM identity.product_owner_bindings)
       OR EXISTS (SELECT 1 FROM identity.bootstrap_operations)
       OR EXISTS (SELECT 1 FROM identity.bootstrap_challenges)
       OR EXISTS (SELECT 1 FROM identity.accounts WHERE is_bootstrap_account)
    THEN
        RAISE EXCEPTION 'Provision is allowed only before any O-46 Challenge, receipt or Owner state exists';
    END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        WHERE m.member=v_owner_oid OR m.roleid=v_owner_oid
    ) THEN RAISE EXCEPTION 'Function-owner role must have no membership edge'; END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_class c WHERE c.relowner=v_executor_oid
    ) OR EXISTS (
        SELECT 1 FROM pg_catalog.pg_proc p WHERE p.proowner=v_executor_oid
    ) THEN RAISE EXCEPTION 'Executor must not own database objects'; END IF;
    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_class c WHERE c.relowner=v_owner_oid
    ) OR EXISTS (
        SELECT 1 FROM pg_catalog.pg_proc p
        WHERE p.proowner=v_owner_oid
          AND NOT (
            p.pronamespace=(SELECT oid FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap')
            AND (
              (p.proname='issue_initial_owner_challenge_v1'
               AND pg_catalog.oidvectortypes(p.proargtypes)='uuid, uuid, uuid, uuid, text, text, bytea, bytea')
              OR
              (p.proname='claim_initial_product_owner_v1'
               AND pg_catalog.oidvectortypes(p.proargtypes)='uuid, uuid, uuid, text, text, bytea, uuid, text, text, text, text, bytea')
            )
          )
    ) THEN RAISE EXCEPTION 'Function-owner owns an object outside the isolated schema and two fixed routines'; END IF;
END
$o46$;

-- O-46 roles are dedicated. Remove table/sequence-level grants and apply only
-- the exact function-owner column ACLs. Other principals are never modified.
REVOKE ALL PRIVILEGES ON ALL TABLES IN SCHEMA identity, identity_bootstrap
    FROM mdgsm_identity_bootstrap_fn_owner, mdgsm_bootstrap_executor;
REVOKE ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA identity, identity_bootstrap
    FROM mdgsm_identity_bootstrap_fn_owner, mdgsm_bootstrap_executor;
REVOKE ALL PRIVILEGES ON SCHEMA identity_bootstrap
    FROM PUBLIC, mdgsm_api_runtime, mdgsm_runtime, mdgsm_bootstrap_executor;
GRANT USAGE ON SCHEMA identity TO mdgsm_identity_bootstrap_fn_owner;

GRANT SELECT (
    challenge_id, installation_id, setup_operation_id, challenge_request_id,
    purpose, operator_sid, verifier_digest, issue_request_fingerprint,
    expires_at_utc, revoked_at_utc, consumed_at_utc
) ON identity.bootstrap_challenges TO mdgsm_identity_bootstrap_fn_owner;
GRANT INSERT (
    challenge_id, installation_id, setup_operation_id, challenge_request_id,
    purpose, operator_sid, verifier_digest, issue_request_fingerprint,
    expires_at_utc
) ON identity.bootstrap_challenges TO mdgsm_identity_bootstrap_fn_owner;
GRANT UPDATE (revoked_at_utc, consumed_at_utc)
    ON identity.bootstrap_challenges TO mdgsm_identity_bootstrap_fn_owner;

GRANT SELECT (installation_id, account_id, setup_operation_id)
    ON identity.product_owner_bindings TO mdgsm_identity_bootstrap_fn_owner;
GRANT INSERT (installation_id, account_id, setup_operation_id)
    ON identity.product_owner_bindings TO mdgsm_identity_bootstrap_fn_owner;

GRANT SELECT (
    setup_operation_id, installation_id, account_id, challenge_id,
    payload_fingerprint_version, payload_fingerprint
) ON identity.bootstrap_operations TO mdgsm_identity_bootstrap_fn_owner;
GRANT INSERT (
    setup_operation_id, installation_id, account_id, challenge_id,
    payload_fingerprint_version, payload_fingerprint
) ON identity.bootstrap_operations TO mdgsm_identity_bootstrap_fn_owner;

GRANT SELECT (is_bootstrap_account)
    ON identity.accounts TO mdgsm_identity_bootstrap_fn_owner;
GRANT INSERT (
    account_id, login_name, login_name_normalized, password_hash,
    password_hash_version, must_change_password, is_enabled,
    is_bootstrap_account, email, display_name
) ON identity.accounts TO mdgsm_identity_bootstrap_fn_owner;

GRANT INSERT (
    event_id, occurred_at_utc, actor_account_id, subject_account_id,
    event_type, outcome, correlation_id, details
) ON identity.security_audit_events TO mdgsm_identity_bootstrap_fn_owner;

DO $o46$
DECLARE
    v_fn_owner oid := (SELECT oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner');
    v_executor oid := (SELECT oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor');
    v_bad_columns boolean;
BEGIN
    IF EXISTS (
        SELECT 1
        FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
        CROSS JOIN LATERAL pg_catalog.aclexplode(
            COALESCE(c.relacl,pg_catalog.acldefault('r',c.relowner))
        ) a
        WHERE n.nspname IN ('identity','identity_bootstrap')
          AND c.relkind IN ('r','p','v','m','f')
          AND a.grantee IN (0,v_fn_owner,v_executor)
    ) THEN
        RAISE EXCEPTION 'Unexpected PUBLIC or O-46 table-level privilege exists';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
        CROSS JOIN LATERAL pg_catalog.aclexplode(
            COALESCE(c.relacl,pg_catalog.acldefault('S',c.relowner))
        ) a
        WHERE n.nspname IN ('identity','identity_bootstrap')
          AND c.relkind='S'
          AND a.grantee IN (0,v_fn_owner,v_executor)
    ) THEN
        RAISE EXCEPTION 'An O-46 role has sequence privileges';
    END IF;

    WITH expected(relname,attname,privilege_type) AS (
        VALUES
        ('bootstrap_challenges','challenge_id','SELECT'),('bootstrap_challenges','installation_id','SELECT'),
        ('bootstrap_challenges','setup_operation_id','SELECT'),('bootstrap_challenges','challenge_request_id','SELECT'),
        ('bootstrap_challenges','purpose','SELECT'),('bootstrap_challenges','operator_sid','SELECT'),
        ('bootstrap_challenges','verifier_digest','SELECT'),('bootstrap_challenges','issue_request_fingerprint','SELECT'),
        ('bootstrap_challenges','expires_at_utc','SELECT'),('bootstrap_challenges','revoked_at_utc','SELECT'),
        ('bootstrap_challenges','consumed_at_utc','SELECT'),
        ('bootstrap_challenges','challenge_id','INSERT'),('bootstrap_challenges','installation_id','INSERT'),
        ('bootstrap_challenges','setup_operation_id','INSERT'),('bootstrap_challenges','challenge_request_id','INSERT'),
        ('bootstrap_challenges','purpose','INSERT'),('bootstrap_challenges','operator_sid','INSERT'),
        ('bootstrap_challenges','verifier_digest','INSERT'),('bootstrap_challenges','issue_request_fingerprint','INSERT'),
        ('bootstrap_challenges','expires_at_utc','INSERT'),
        ('bootstrap_challenges','revoked_at_utc','UPDATE'),('bootstrap_challenges','consumed_at_utc','UPDATE'),
        ('product_owner_bindings','installation_id','SELECT'),('product_owner_bindings','account_id','SELECT'),
        ('product_owner_bindings','setup_operation_id','SELECT'),
        ('product_owner_bindings','installation_id','INSERT'),('product_owner_bindings','account_id','INSERT'),
        ('product_owner_bindings','setup_operation_id','INSERT'),
        ('bootstrap_operations','setup_operation_id','SELECT'),('bootstrap_operations','installation_id','SELECT'),
        ('bootstrap_operations','account_id','SELECT'),('bootstrap_operations','challenge_id','SELECT'),
        ('bootstrap_operations','payload_fingerprint_version','SELECT'),('bootstrap_operations','payload_fingerprint','SELECT'),
        ('bootstrap_operations','setup_operation_id','INSERT'),('bootstrap_operations','installation_id','INSERT'),
        ('bootstrap_operations','account_id','INSERT'),('bootstrap_operations','challenge_id','INSERT'),
        ('bootstrap_operations','payload_fingerprint_version','INSERT'),('bootstrap_operations','payload_fingerprint','INSERT'),
        ('accounts','is_bootstrap_account','SELECT'),
        ('accounts','account_id','INSERT'),('accounts','login_name','INSERT'),('accounts','login_name_normalized','INSERT'),
        ('accounts','password_hash','INSERT'),('accounts','password_hash_version','INSERT'),
        ('accounts','must_change_password','INSERT'),('accounts','is_enabled','INSERT'),
        ('accounts','is_bootstrap_account','INSERT'),('accounts','email','INSERT'),('accounts','display_name','INSERT'),
        ('security_audit_events','event_id','INSERT'),('security_audit_events','occurred_at_utc','INSERT'),
        ('security_audit_events','actor_account_id','INSERT'),('security_audit_events','subject_account_id','INSERT'),
        ('security_audit_events','event_type','INSERT'),('security_audit_events','outcome','INSERT'),
        ('security_audit_events','correlation_id','INSERT'),('security_audit_events','details','INSERT')
    ),
    actual AS (
        SELECT c.relname, a.attname, acl.privilege_type
        FROM pg_catalog.pg_attribute a
        JOIN pg_catalog.pg_class c ON c.oid=a.attrelid
        JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
        CROSS JOIN LATERAL pg_catalog.aclexplode(
            COALESCE(a.attacl, ARRAY[]::pg_catalog.aclitem[])
        ) acl
        WHERE n.nspname='identity'
          AND a.attnum > 0 AND NOT a.attisdropped
          AND acl.grantee=v_fn_owner
    )
    SELECT EXISTS (SELECT 1 FROM actual EXCEPT SELECT 1 FROM expected)
        OR EXISTS (SELECT 1 FROM expected EXCEPT SELECT 1 FROM actual)
    INTO v_bad_columns;

    IF v_bad_columns THEN
        RAISE EXCEPTION 'Function-owner column ACL set differs from the exact approved grant matrix';
    END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_attribute a
        JOIN pg_catalog.pg_class c ON c.oid=a.attrelid
        JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
        CROSS JOIN LATERAL pg_catalog.aclexplode(
            COALESCE(a.attacl, ARRAY[]::pg_catalog.aclitem[])
        ) acl
        WHERE n.nspname='identity'
          AND a.attnum>0 AND NOT a.attisdropped
          AND acl.grantee=v_fn_owner AND acl.is_grantable
    ) THEN RAISE EXCEPTION 'Function-owner column privileges must not be grantable'; END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_namespace n
        CROSS JOIN LATERAL pg_catalog.aclexplode(
            COALESCE(n.nspacl,pg_catalog.acldefault('n',n.nspowner))
        ) acl
        WHERE n.nspname='identity_bootstrap'
          AND (acl.grantee=0 OR
               (acl.grantee<>n.nspowner AND acl.grantee<>v_executor) OR
               (acl.grantee=v_executor AND (acl.privilege_type<>'USAGE' OR acl.is_grantable)) OR
               (acl.grantee=n.nspowner AND (acl.privilege_type NOT IN ('USAGE','CREATE') OR acl.is_grantable)))
    ) THEN RAISE EXCEPTION 'Provision stage must leave the isolated schema accessible only to its function owner'; END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_attribute a
        JOIN pg_catalog.pg_class c ON c.oid=a.attrelid
        JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
        CROSS JOIN LATERAL pg_catalog.aclexplode(
            COALESCE(a.attacl, ARRAY[]::pg_catalog.aclitem[])
        ) acl
        WHERE n.nspname IN ('identity','identity_bootstrap')
          AND a.attnum > 0 AND NOT a.attisdropped
          AND acl.grantee IN (0,v_executor)
    ) THEN RAISE EXCEPTION 'PUBLIC or Executor has an unexpected column-level privilege'; END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_attribute a
        JOIN pg_catalog.pg_class c ON c.oid=a.attrelid
        JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
        CROSS JOIN LATERAL pg_catalog.aclexplode(
            COALESCE(a.attacl, ARRAY[]::pg_catalog.aclitem[])
        ) acl
        WHERE n.nspname='identity'
          AND a.attnum > 0 AND NOT a.attisdropped
          AND acl.grantee=v_fn_owner AND acl.is_grantable
    ) THEN RAISE EXCEPTION 'Function-owner column privileges must not be grantable'; END IF;
END
$o46$;

COMMIT;

\echo 'PASS: O-46 NOLOGIN principals and exact function-owner column grants provisioned; Executor remains dormant pending Install.'
