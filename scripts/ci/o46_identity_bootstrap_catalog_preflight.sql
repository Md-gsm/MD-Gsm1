-- O-46 exact-replay PostgreSQL 18.6 catalog/ownership/ACL preflight.
-- READ ONLY. This is a catalog evidence collector, not a provisioner.
-- Run only against the explicitly marked disposable CI database or an
-- explicitly authorized target; never pass credentials through this script.

BEGIN TRANSACTION READ ONLY;
SET LOCAL statement_timeout = '15s';

WITH facts AS (
    SELECT
        current_setting('server_version') AS server_version,
        current_setting('server_version_num') AS server_version_num,
        current_setting('transaction_read_only') = 'on' AS transaction_read_only,
        session_user::text AS session_user,
        current_user::text AS current_user,
        current_database() AS database_name,
        shobj_description(d.oid, 'pg_database') AS database_marker,
        EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'mdgsm_identity_bootstrap_fn_owner') AS function_owner_exists,
        EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'mdgsm_bootstrap_executor') AS executor_exists,
        EXISTS (SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname = 'identity_bootstrap') AS routine_schema_exists,
        (SELECT count(*) = 2
           FROM pg_catalog.pg_proc p
           JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
          WHERE n.nspname = 'identity_bootstrap'
            AND p.proname IN ('issue_initial_owner_challenge_v1', 'claim_initial_product_owner_v1')) AS both_routines_exist,
        (SELECT count(*) = 3
           FROM (VALUES
             ('identity','product_owner_bindings'),
             ('identity','bootstrap_challenges'),
             ('identity','bootstrap_operations')
           ) expected(schema_name, relation_name)
           JOIN pg_catalog.pg_namespace n ON n.nspname = expected.schema_name
           JOIN pg_catalog.pg_class c ON c.relnamespace = n.oid AND c.relname = expected.relation_name
        ) AS three_reserved_0010_tables_exist,
        EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'migration_runner') AS migration_runner_exists,
        EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'mdgsm_schema_owner') AS schema_owner_exists
    FROM pg_catalog.pg_database d
    WHERE d.datname = current_database()
)
SELECT pg_catalog.jsonb_pretty(pg_catalog.jsonb_build_object(
    'evidenceScope', 'CI_DISPOSABLE_POSTGRESQL_18_6_ONLY',
    'targetClusterVerified', false,
    'warning', 'This report describes this isolated CI database only. It is not evidence about the central production PostgreSQL target or its service connection identity.',
    'facts', pg_catalog.to_jsonb(f),
    'preflightOutcome',
       CASE
         WHEN NOT f.function_owner_exists OR NOT f.executor_exists
           THEN 'BLOCKED_MISSING_O46_POSTGRESQL_PRINCIPALS'
         WHEN NOT f.routine_schema_exists
           THEN 'BLOCKED_IDENTITY_BOOTSTRAP_SCHEMA_ABSENT'
         WHEN NOT f.three_reserved_0010_tables_exist
           THEN 'BLOCKED_RESERVED_0010_STATE_TABLES_ABSENT'
         WHEN NOT f.both_routines_exist
           THEN 'BLOCKED_O46_ROUTINE_DEFINITIONS_ABSENT'
         ELSE 'PRESENT_REQUIRES_INDEPENDENT_OWNERSHIP_AND_ACL_REVIEW'
       END,
    'targetRoles', (
        SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'name', r.rolname,
            'canLogin', r.rolcanlogin,
            'superuser', r.rolsuper,
            'createDatabase', r.rolcreatedb,
            'createRole', r.rolcreaterole,
            'replication', r.rolreplication,
            'bypassRls', r.rolbypassrls,
            'inherit', r.rolinherit
        ) ORDER BY r.rolname), '[]'::jsonb)
        FROM pg_catalog.pg_roles r
        WHERE r.rolname IN (
            'mdgsm_identity_bootstrap_fn_owner',
            'mdgsm_bootstrap_executor',
            'migration_runner',
            'mdgsm_schema_owner',
            'mdgsm_runtime'
        )
    ),
    'roleMembershipEdges', (
        SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'member', m.rolname,
            'grantedRole', g.rolname,
            'adminOption', am.admin_option,
            'inheritOption', am.inherit_option,
            'setOption', am.set_option
        ) ORDER BY m.rolname, g.rolname), '[]'::jsonb)
        FROM pg_catalog.pg_auth_members am
        JOIN pg_catalog.pg_roles m ON m.oid = am.member
        JOIN pg_catalog.pg_roles g ON g.oid = am.roleid
        WHERE m.rolname IN ('mdgsm_identity_bootstrap_fn_owner','mdgsm_bootstrap_executor','migration_runner','mdgsm_schema_owner','mdgsm_runtime')
           OR g.rolname IN ('mdgsm_identity_bootstrap_fn_owner','mdgsm_bootstrap_executor','migration_runner','mdgsm_schema_owner','mdgsm_runtime')
    ),
    'roleOwnedObjectDependencies', (
        SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'role', r.rolname,
            'dependencyType', d.deptype,
            'databaseOid', d.dbid,
            'object', pg_catalog.pg_describe_object(d.classid, d.objid, d.objsubid)
        ) ORDER BY r.rolname, d.classid, d.objid, d.objsubid), '[]'::jsonb)
        FROM pg_catalog.pg_shdepend d
        JOIN pg_catalog.pg_roles r ON r.oid = d.refobjid
        WHERE d.refclassid = 'pg_catalog.pg_authid'::regclass
          AND d.deptype = 'o'
          AND (d.dbid = (SELECT oid FROM pg_catalog.pg_database WHERE datname = current_database()) OR d.dbid = 0)
          AND r.rolname IN ('mdgsm_identity_bootstrap_fn_owner','mdgsm_bootstrap_executor','mdgsm_schema_owner','migration_runner','mdgsm_runtime')
    ),
    'relevantSchemas', (
        SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'name', n.nspname,
            'owner', pg_catalog.pg_get_userbyid(n.nspowner),
            'acl', COALESCE(n.nspacl::text, '<default ACL>'),
            'functionOwnerUsage', CASE WHEN f.function_owner_exists
                 THEN pg_catalog.has_schema_privilege('mdgsm_identity_bootstrap_fn_owner', n.oid, 'USAGE') ELSE NULL END,
            'executorUsage', CASE WHEN f.executor_exists
                 THEN pg_catalog.has_schema_privilege('mdgsm_bootstrap_executor', n.oid, 'USAGE') ELSE NULL END
        ) ORDER BY n.nspname), '[]'::jsonb)
        FROM pg_catalog.pg_namespace n
        WHERE n.nspname IN ('identity', 'identity_bootstrap')
    ),
    'identityRelations', (
        SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'name', n.nspname || '.' || c.relname,
            'kind', c.relkind,
            'owner', pg_catalog.pg_get_userbyid(c.relowner),
            'acl', COALESCE(c.relacl::text, '<default ACL>'),
            'executorSelect', CASE WHEN f.executor_exists AND c.relkind IN ('r','p','v','m','f')
                 THEN pg_catalog.has_table_privilege('mdgsm_bootstrap_executor', c.oid, 'SELECT') ELSE NULL END,
            'functionOwnerSelect', CASE WHEN f.function_owner_exists AND c.relkind IN ('r','p','v','m','f')
                 THEN pg_catalog.has_table_privilege('mdgsm_identity_bootstrap_fn_owner', c.oid, 'SELECT') ELSE NULL END,
            'functionOwnerInsert', CASE WHEN f.function_owner_exists AND c.relkind IN ('r','p','v','m','f')
                 THEN pg_catalog.has_table_privilege('mdgsm_identity_bootstrap_fn_owner', c.oid, 'INSERT') ELSE NULL END,
            'functionOwnerUpdate', CASE WHEN f.function_owner_exists AND c.relkind IN ('r','p','v','m','f')
                 THEN pg_catalog.has_table_privilege('mdgsm_identity_bootstrap_fn_owner', c.oid, 'UPDATE') ELSE NULL END
        ) ORDER BY c.relname), '[]'::jsonb)
        FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = 'identity'
          AND c.relkind IN ('r','p','v','m','f','S')
    ),
    'reserved0010Relations', (
        SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'name', expected.schema_name || '.' || expected.relation_name,
            'exists', c.oid IS NOT NULL,
            'owner', CASE WHEN c.oid IS NOT NULL THEN pg_catalog.pg_get_userbyid(c.relowner) ELSE NULL END,
            'acl', CASE WHEN c.oid IS NOT NULL THEN COALESCE(c.relacl::text, '<default ACL>') ELSE NULL END
        ) ORDER BY expected.relation_name), '[]'::jsonb)
        FROM (VALUES
            ('identity','product_owner_bindings'),
            ('identity','bootstrap_challenges'),
            ('identity','bootstrap_operations')
        ) expected(schema_name, relation_name)
        LEFT JOIN pg_catalog.pg_namespace n ON n.nspname = expected.schema_name
        LEFT JOIN pg_catalog.pg_class c ON c.relnamespace = n.oid AND c.relname = expected.relation_name
    ),
    'accountsColumnPrivileges', (
        SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'column', a.attname,
            'functionOwnerSelect', CASE WHEN f.function_owner_exists
                 THEN pg_catalog.has_column_privilege('mdgsm_identity_bootstrap_fn_owner', c.oid, a.attnum, 'SELECT') ELSE NULL END,
            'functionOwnerInsert', CASE WHEN f.function_owner_exists
                 THEN pg_catalog.has_column_privilege('mdgsm_identity_bootstrap_fn_owner', c.oid, a.attnum, 'INSERT') ELSE NULL END,
            'functionOwnerUpdate', CASE WHEN f.function_owner_exists
                 THEN pg_catalog.has_column_privilege('mdgsm_identity_bootstrap_fn_owner', c.oid, a.attnum, 'UPDATE') ELSE NULL END
        ) ORDER BY a.attnum), '[]'::jsonb)
        FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        JOIN pg_catalog.pg_attribute a ON a.attrelid = c.oid
        WHERE n.nspname = 'identity' AND c.relname = 'accounts'
          AND a.attnum > 0 AND NOT a.attisdropped
    ),
    'routineDefinitions', (
        SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'signature', p.oid::pg_catalog.regprocedure::text,
            'owner', pg_catalog.pg_get_userbyid(p.proowner),
            'volatility', p.provolatile,
            'securityDefiner', p.prosecdef,
            'configuration', p.proconfig,
            'acl', COALESCE(p.proacl::text, '<default ACL>'),
            'publicExecute', EXISTS (
                SELECT 1
                FROM pg_catalog.aclexplode(COALESCE(p.proacl, pg_catalog.acldefault('f', p.proowner))) acl
                WHERE acl.grantee = 0 AND acl.privilege_type = 'EXECUTE'
            ),
            'executorExecute', CASE WHEN f.executor_exists
                THEN pg_catalog.has_function_privilege('mdgsm_bootstrap_executor', p.oid, 'EXECUTE') ELSE NULL END
        ) ORDER BY p.proname), '[]'::jsonb)
        FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'identity_bootstrap'
          AND p.proname IN ('issue_initial_owner_challenge_v1','claim_initial_product_owner_v1')
    ),
    'advisoryLockPrimitiveAcl', (
        SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'signature', p.oid::pg_catalog.regprocedure::text,
            'owner', pg_catalog.pg_get_userbyid(p.proowner),
            'acl', COALESCE(p.proacl::text, '<default ACL>'),
            'publicExecute', EXISTS (
                SELECT 1
                FROM pg_catalog.aclexplode(COALESCE(p.proacl, pg_catalog.acldefault('f', p.proowner))) acl
                WHERE acl.grantee = 0 AND acl.privilege_type = 'EXECUTE'
            ),
            'executorExecute', CASE WHEN f.executor_exists
                THEN pg_catalog.has_function_privilege('mdgsm_bootstrap_executor', p.oid, 'EXECUTE') ELSE NULL END,
            'migrationRunnerExecute', CASE WHEN f.migration_runner_exists
                THEN pg_catalog.has_function_privilege('migration_runner', p.oid, 'EXECUTE') ELSE NULL END,
            'runtimeExecute', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_runtime')
                THEN pg_catalog.has_function_privilege('mdgsm_runtime', p.oid, 'EXECUTE') ELSE NULL END
        ) ORDER BY p.oid::pg_catalog.regprocedure::text), '[]'::jsonb)
        FROM pg_catalog.pg_proc p
        WHERE p.oid IN (
            'pg_catalog.hashtextextended(text,bigint)'::pg_catalog.regprocedure,
            'pg_catalog.pg_advisory_xact_lock(bigint)'::pg_catalog.regprocedure
        )
    ),
    'defaultAclRows', (
        SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'ownerRole', r.rolname,
            'schema', COALESCE(n.nspname, '<global>'),
            'objectType', d.defaclobjtype,
            'acl', d.defaclacl::text
        ) ORDER BY r.rolname, n.nspname, d.defaclobjtype), '[]'::jsonb)
        FROM pg_catalog.pg_default_acl d
        JOIN pg_catalog.pg_roles r ON r.oid = d.defaclrole
        LEFT JOIN pg_catalog.pg_namespace n ON n.oid = d.defaclnamespace
        WHERE r.rolname IN ('mdgsm_identity_bootstrap_fn_owner','mdgsm_bootstrap_executor')
    )
))
FROM facts f;

COMMIT;
