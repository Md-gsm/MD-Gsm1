\set ON_ERROR_STOP on
\pset pager off
\pset null '[NULL]'
\if :{?o46_allow_disposable_remote}
\else
\set o46_allow_disposable_remote false
\endif
SELECT pg_catalog.set_config('o46.allow_disposable_remote', :'o46_allow_disposable_remote', false);

-- Read-only O-46 Maintenance inventory. No DDL, role, ACL, key, credential,
-- migration or owner operation is performed by this file.
DO $o46$
DECLARE
    v_client inet := pg_catalog.inet_client_addr();
    v_server inet := pg_catalog.inet_server_addr();
    v_allow_disposable_remote boolean := current_setting('o46.allow_disposable_remote')::boolean;
    v_database_marker text := COALESCE(
        pg_catalog.shobj_description(
            (SELECT oid FROM pg_catalog.pg_database WHERE datname=current_database()),
            'pg_database'
        ), ''
    );
    v_principal_count integer;
    v_routine_count integer;
BEGIN
    IF current_setting('server_version_num')::integer < 180000
       OR current_setting('server_version_num')::integer >= 190000 THEN
        RAISE EXCEPTION 'O-46 maintenance requires PostgreSQL 18.x';
    END IF;

    IF current_database() <> 'mdgsm'
       OR NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_roles r
            WHERE r.rolname=session_user AND r.rolsuper
       )
       OR current_user <> session_user THEN
        RAISE EXCEPTION 'O-46 Maintenance preflight requires the local mdgsm cluster-superuser identity';
    END IF;

    IF v_allow_disposable_remote THEN
        IF v_database_marker <> 'MDGSM_DISPOSABLE_TEST_DB' THEN
            RAISE EXCEPTION 'The non-loopback preflight override is permitted only for an explicitly marked disposable database';
        END IF;
    ELSIF v_client IS NULL OR v_server IS NULL
       OR pg_catalog.host(v_client) NOT IN ('127.0.0.1','::1')
       OR pg_catalog.host(v_server) NOT IN ('127.0.0.1','::1') THEN
        RAISE EXCEPTION 'O-46 Maintenance preflight accepts only a TCP connection to a loopback PostgreSQL listener';
    END IF;

    IF pg_catalog.pg_is_in_recovery() THEN
        RAISE EXCEPTION 'O-46 Maintenance preflight refuses a PostgreSQL standby';
    END IF;

    IF pg_catalog.to_regclass('identity.accounts') IS NULL
       OR pg_catalog.to_regclass('identity.bootstrap_challenges') IS NULL
       OR pg_catalog.to_regclass('identity.product_owner_bindings') IS NULL
       OR pg_catalog.to_regclass('identity.bootstrap_operations') IS NULL
       OR pg_catalog.to_regclass('identity.security_audit_events') IS NULL THEN
        RAISE EXCEPTION 'IdentityAccess migrations 0003/0010 are not present; refusing O-46 Maintenance';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='identity' AND table_name='accounts'
          AND column_name='display_name'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='identity' AND table_name='accounts'
          AND column_name='is_bootstrap_account'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='identity' AND table_name='accounts'
          AND column_name='must_change_password'
    ) THEN
        RAISE EXCEPTION 'IdentityAccess Owner profile columns do not match Migration 0010';
    END IF;

    SELECT count(*) INTO v_principal_count
    FROM pg_catalog.pg_roles
    WHERE rolname IN ('mdgsm_identity_bootstrap_fn_owner','mdgsm_bootstrap_executor');

    IF v_principal_count NOT IN (0,2) THEN
        RAISE EXCEPTION 'Partial O-46 principal state detected; no automatic repair is permitted';
    END IF;

    SELECT count(*) INTO v_routine_count
    FROM pg_catalog.pg_proc p
    JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname='identity_bootstrap';

    IF v_routine_count NOT IN (0,2) THEN
        RAISE EXCEPTION 'Partial or unexpected O-46 routine state detected; no automatic repair is permitted';
    END IF;

    IF v_routine_count=2 AND (
        SELECT count(*)
        FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
        WHERE n.nspname='identity_bootstrap'
          AND (
            (p.proname='issue_initial_owner_challenge_v1'
             AND pg_catalog.oidvectortypes(p.proargtypes)='uuid, uuid, uuid, uuid, text, text, bytea, bytea')
            OR
            (p.proname='claim_initial_product_owner_v1'
             AND pg_catalog.oidvectortypes(p.proargtypes)='uuid, uuid, uuid, text, text, bytea, uuid, text, text, text, text, bytea')
          )
    ) <> 2 THEN
        RAISE EXCEPTION 'The installed O-46 routine signatures are unexpected';
    END IF;
END
$o46$;

\echo 'O-46 PREFLIGHT — server and database identity (read only)'
SELECT pg_catalog.jsonb_build_object(
    'database', current_database(),
    'databaseOid', (SELECT oid FROM pg_catalog.pg_database WHERE datname=current_database()),
    'postgresVersion', current_setting('server_version'),
    'postgresVersionNumber', current_setting('server_version_num'),
    'systemIdentifier', (SELECT system_identifier::text FROM pg_catalog.pg_control_system()),
    'sessionUser', session_user,
    'currentUser', current_user,
    'clientAddress', pg_catalog.inet_client_addr()::text,
    'serverAddress', pg_catalog.inet_server_addr()::text,
    'isInRecovery', pg_catalog.pg_is_in_recovery()
) AS server_identity;

\echo 'O-46 PREFLIGHT — migration history (hashes only; no migration SQL)'
SELECT (pg_catalog.to_regclass('public.mdgsm_migration_history') IS NOT NULL)::text
    AS migration_history_present
\gset
\if :migration_history_present
SELECT COALESCE(
    pg_catalog.jsonb_agg(
        pg_catalog.jsonb_build_object(
            'version', migration_version,
            'name', migration_name,
            'sha256', sha256,
            'appliedAtUtc', applied_at_utc
        ) ORDER BY migration_version
    ),
    '[]'::jsonb
) AS migration_history
FROM public.mdgsm_migration_history;
\else
\echo 'NOTICE: mdgsm_migration_history is absent in this database; object presence is verified, but migrator history is unavailable.'
\endif

\echo 'O-46 PREFLIGHT — fixed and adjacent principal attributes'
SELECT COALESCE(
    pg_catalog.jsonb_agg(
        pg_catalog.jsonb_build_object(
            'role', rolname,
            'canLogin', rolcanlogin,
            'inherit', rolinherit,
            'superuser', rolsuper,
            'createDatabase', rolcreatedb,
            'createRole', rolcreaterole,
            'replication', rolreplication,
            'bypassRls', rolbypassrls,
            'connectionLimit', rolconnlimit,
            'validUntil', rolvaliduntil
        ) ORDER BY rolname
    ),
    '[]'::jsonb
) AS role_inventory
FROM pg_catalog.pg_roles
WHERE rolname IN (
    'postgres',
    'mdgsm_api_runtime',
    'mdgsm_runtime',
    'migration_runner',
    'mdgsm_schema_owner',
    'mdgsm_identity_bootstrap_fn_owner',
    'mdgsm_bootstrap_executor'
);

\echo 'O-46 PREFLIGHT — direct membership graph touching O-46/runtime principals'
SELECT COALESCE(
    pg_catalog.jsonb_agg(
        pg_catalog.jsonb_build_object(
            'member', member.rolname,
            'grantedRole', granted.rolname,
            'grantor', grantor.rolname,
            'admin', membership.admin_option,
            'inherit', membership.inherit_option,
            'set', membership.set_option
        ) ORDER BY member.rolname, granted.rolname
    ),
    '[]'::jsonb
) AS membership_inventory
FROM pg_catalog.pg_auth_members membership
JOIN pg_catalog.pg_roles member ON member.oid=membership.member
JOIN pg_catalog.pg_roles granted ON granted.oid=membership.roleid
JOIN pg_catalog.pg_roles grantor ON grantor.oid=membership.grantor
WHERE member.rolname IN (
        'mdgsm_api_runtime','mdgsm_runtime','migration_runner',
        'mdgsm_schema_owner','mdgsm_identity_bootstrap_fn_owner','mdgsm_bootstrap_executor'
    )
   OR granted.rolname IN (
        'mdgsm_api_runtime','mdgsm_runtime','migration_runner',
        'mdgsm_schema_owner','mdgsm_identity_bootstrap_fn_owner','mdgsm_bootstrap_executor'
    );

\echo 'O-46 PREFLIGHT — schema owners and namespace ACLs'
SELECT COALESCE(
    pg_catalog.jsonb_agg(
        pg_catalog.jsonb_build_object(
            'schema', n.nspname,
            'owner', pg_catalog.pg_get_userbyid(n.nspowner),
            'acl', n.nspacl::text,
            'publicUsage', EXISTS (
                SELECT 1 FROM pg_catalog.aclexplode(
                    COALESCE(n.nspacl,pg_catalog.acldefault('n',n.nspowner))
                ) a WHERE a.grantee=0 AND a.privilege_type='USAGE'
            ),
            'publicCreate', EXISTS (
                SELECT 1 FROM pg_catalog.aclexplode(
                    COALESCE(n.nspacl,pg_catalog.acldefault('n',n.nspowner))
                ) a WHERE a.grantee=0 AND a.privilege_type='CREATE'
            )
        ) ORDER BY n.nspname
    ),
    '[]'::jsonb
) AS schema_inventory
FROM pg_catalog.pg_namespace n
WHERE n.nspname IN ('identity','identity_bootstrap','public');

\echo 'O-46 PREFLIGHT — IdentityAccess relation owners, kinds, RLS and relation ACLs'
SELECT COALESCE(
    pg_catalog.jsonb_agg(
        pg_catalog.jsonb_build_object(
            'schema', n.nspname,
            'relation', c.relname,
            'kind', c.relkind,
            'owner', pg_catalog.pg_get_userbyid(c.relowner),
            'rowSecurity', c.relrowsecurity,
            'forceRowSecurity', c.relforcerowsecurity,
            'acl', c.relacl::text
        ) ORDER BY n.nspname,c.relname
    ),
    '[]'::jsonb
) AS relation_inventory
FROM pg_catalog.pg_class c
JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname IN ('identity','identity_bootstrap')
  AND c.relkind IN ('r','p','v','m','f','S');

\echo 'O-46 PREFLIGHT — explicit column ACLs (no column values)'
SELECT COALESCE(
    pg_catalog.jsonb_agg(
        pg_catalog.jsonb_build_object(
            'schema', n.nspname,
            'relation', c.relname,
            'column', a.attname,
            'acl', a.attacl::text
        ) ORDER BY n.nspname,c.relname,a.attnum
    ),
    '[]'::jsonb
) AS column_acl_inventory
FROM pg_catalog.pg_attribute a
JOIN pg_catalog.pg_class c ON c.oid=a.attrelid
JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname='identity'
  AND a.attnum>0 AND NOT a.attisdropped
  AND a.attacl IS NOT NULL;

\echo 'O-46 PREFLIGHT — default privileges'
SELECT COALESCE(
    pg_catalog.jsonb_agg(
        pg_catalog.jsonb_build_object(
            'ownerRole', owner_role.rolname,
            'schema', schema_name.nspname,
            'objectType', d.defaclobjtype,
            'acl', d.defaclacl::text
        ) ORDER BY owner_role.rolname,schema_name.nspname,d.defaclobjtype
    ),
    '[]'::jsonb
) AS default_acl_inventory
FROM pg_catalog.pg_default_acl d
JOIN pg_catalog.pg_roles owner_role ON owner_role.oid=d.defaclrole
LEFT JOIN pg_catalog.pg_namespace schema_name ON schema_name.oid=d.defaclnamespace;

\echo 'O-46 PREFLIGHT — routine ownership, fixed signatures, SECURITY DEFINER and definition fingerprints'
SELECT COALESCE(
    pg_catalog.jsonb_agg(
        pg_catalog.jsonb_build_object(
            'signature', p.oid::regprocedure::text,
            'owner', pg_catalog.pg_get_userbyid(p.proowner),
            'language', l.lanname,
            'securityDefiner', p.prosecdef,
            'volatility', p.provolatile,
            'configuration', p.proconfig,
            'acl', p.proacl::text,
            'definitionSha256', pg_catalog.encode(
                pg_catalog.sha256(pg_catalog.convert_to(pg_catalog.pg_get_functiondef(p.oid),'UTF8')),
                'hex'
            )
        ) ORDER BY p.proname
    ),
    '[]'::jsonb
) AS routine_inventory
FROM pg_catalog.pg_proc p
JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
JOIN pg_catalog.pg_language l ON l.oid=p.prolang
WHERE n.nspname='identity_bootstrap';

\echo 'O-46 PREFLIGHT — row-level-security policy metadata (expressions intentionally omitted)'
SELECT COALESCE(
    pg_catalog.jsonb_agg(
        pg_catalog.jsonb_build_object(
            'schema', schemaname,
            'table', tablename,
            'policy', policyname,
            'permissive', permissive,
            'roles', roles,
            'command', cmd,
            'hasUsingPredicate', qual IS NOT NULL,
            'hasCheckPredicate', with_check IS NOT NULL
        ) ORDER BY schemaname,tablename,policyname
    ),
    '[]'::jsonb
) AS rls_policy_inventory
FROM pg_catalog.pg_policies
WHERE schemaname='identity';

\echo 'O-46 PREFLIGHT — effective privilege matrix for existing fixed identities'
SELECT COALESCE(
    pg_catalog.jsonb_agg(
        pg_catalog.jsonb_build_object(
            'role', role_row.rolname,
            'identitySchemaUsage',
                pg_catalog.has_schema_privilege(role_row.oid,'identity','USAGE'),
            'bootstrapSchemaUsage',
                COALESCE((
                    SELECT pg_catalog.has_schema_privilege(role_row.oid,n.oid,'USAGE')
                    FROM pg_catalog.pg_namespace n WHERE n.nspname='identity_bootstrap'
                ),false),
            'bootstrapSchemaCreate',
                COALESCE((
                    SELECT pg_catalog.has_schema_privilege(role_row.oid,n.oid,'CREATE')
                    FROM pg_catalog.pg_namespace n WHERE n.nspname='identity_bootstrap'
                ),false),
            'bootstrapChallengeSelect',
                pg_catalog.has_table_privilege(role_row.oid,'identity.bootstrap_challenges','SELECT'),
            'bootstrapChallengeColumnSelect',
                pg_catalog.has_any_column_privilege(role_row.oid,'identity.bootstrap_challenges','SELECT'),
            'accountInsert',
                pg_catalog.has_table_privilege(role_row.oid,'identity.accounts','INSERT'),
            'accountColumnInsert',
                pg_catalog.has_any_column_privilege(role_row.oid,'identity.accounts','INSERT'),
            'auditEventInsert',
                pg_catalog.has_table_privilege(role_row.oid,'identity.security_audit_events','INSERT'),
            'executorSet',
                CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles x WHERE x.rolname='mdgsm_bootstrap_executor')
                     THEN pg_catalog.pg_has_role(role_row.oid,'mdgsm_bootstrap_executor','SET') ELSE false END,
            'executorUsage',
                CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles x WHERE x.rolname='mdgsm_bootstrap_executor')
                     THEN pg_catalog.pg_has_role(role_row.oid,'mdgsm_bootstrap_executor','USAGE') ELSE false END,
            'issueExecute',
                COALESCE((
                    SELECT pg_catalog.has_function_privilege(role_row.oid,p.oid,'EXECUTE')
                    FROM pg_catalog.pg_proc p
                    JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
                    WHERE n.nspname='identity_bootstrap' AND p.proname='issue_initial_owner_challenge_v1'
                ),false),
            'claimExecute',
                COALESCE((
                    SELECT pg_catalog.has_function_privilege(role_row.oid,p.oid,'EXECUTE')
                    FROM pg_catalog.pg_proc p
                    JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
                    WHERE n.nspname='identity_bootstrap' AND p.proname='claim_initial_product_owner_v1'
                ),false)
        ) ORDER BY role_row.rolname
    ),
    '[]'::jsonb
) AS effective_privilege_inventory
FROM pg_catalog.pg_roles role_row
WHERE role_row.rolname IN (
    'mdgsm_api_runtime',
    'mdgsm_runtime',
    'migration_runner',
    'mdgsm_schema_owner',
    'mdgsm_identity_bootstrap_fn_owner',
    'mdgsm_bootstrap_executor'
);

\echo 'O-46 PREFLIGHT — bootstrap counts and service-session state (no account/challenge payloads)'
SELECT pg_catalog.jsonb_build_object(
    'challengeCount', (SELECT count(*) FROM identity.bootstrap_challenges),
    'unconsumedUnrevokedChallengeCount', (
        SELECT count(*) FROM identity.bootstrap_challenges
        WHERE consumed_at_utc IS NULL AND revoked_at_utc IS NULL
    ),
    'ownerBindingCount', (SELECT count(*) FROM identity.product_owner_bindings),
    'operationReceiptCount', (SELECT count(*) FROM identity.bootstrap_operations),
    'bootstrapAccountCount', (SELECT count(*) FROM identity.accounts WHERE is_bootstrap_account),
    'activeApiDatabaseSessions', (
        SELECT count(*) FROM pg_catalog.pg_stat_activity
        WHERE usename='mdgsm_api_runtime' AND pid<>pg_catalog.pg_backend_pid()
    ),
    'distinctInstallationCount', (
        SELECT count(DISTINCT installation_id)
        FROM identity.bootstrap_operations
    )
) AS bootstrap_state_summary;

\echo 'PASS: O-46 read-only local PostgreSQL 18 preflight and catalog inventory completed.'
