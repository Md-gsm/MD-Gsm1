-- Fail-closed O20-G assertions; only the marked disposable CI database is eligible.
DO $o20g$
DECLARE runtime_oid oid; migration_oid oid; owner_oid oid;
        db_oid oid := (SELECT oid FROM pg_database WHERE datname = current_database());
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_database d WHERE d.oid = db_oid
       AND shobj_description(d.oid, 'pg_database') LIKE 'MDGSM_DISPOSABLE_TEST_DB;%') THEN
        RAISE EXCEPTION 'O20-G refused: current database is not marked disposable';
    END IF;
    IF NOT (SELECT rolsuper FROM pg_roles WHERE rolname = current_user) THEN
        RAISE EXCEPTION 'O20-G requires catalog-audit authority in disposable CI';
    END IF;
    SELECT oid INTO runtime_oid FROM pg_roles WHERE rolname = 'mdgsm_runtime';
    SELECT oid INTO migration_oid FROM pg_roles WHERE rolname = 'migration_runner';
    SELECT oid INTO owner_oid FROM pg_roles WHERE rolname = 'mdgsm_schema_owner';
    IF runtime_oid IS NULL OR migration_oid IS NULL OR owner_oid IS NULL THEN
        RAISE EXCEPTION 'O20-G expected runtime, migration LOGIN and NOLOGIN schema owner roles';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname NOT LIKE 'pg\_%' ESCAPE '\'
       AND rolname <> 'postgres'
       AND (rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls)) THEN
        RAISE EXCEPTION 'O20-G found an unexpected elevated non-system role';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_roles
       WHERE rolname IN ('mdgsm_runtime', 'mdgsm_schema_owner')
       AND (rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls OR rolinherit)) THEN
        RAISE EXCEPTION 'O20-G runtime or schema-owner role attributes violate least privilege';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'migration_runner'
       AND (NOT rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls OR rolinherit)) THEN
        RAISE EXCEPTION 'O20-G migration_runner attributes violate least privilege';
    END IF;
    IF (SELECT count(*) FROM pg_auth_members WHERE member = migration_oid) <> 1
       OR NOT EXISTS (SELECT 1 FROM pg_auth_members WHERE member = migration_oid AND roleid = owner_oid
             AND NOT admin_option AND NOT inherit_option AND set_option) THEN
        RAISE EXCEPTION 'O20-G migration_runner must have exactly one non-admin, non-inheriting SET ROLE edge to mdgsm_schema_owner';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_auth_members WHERE member = runtime_oid OR roleid = runtime_oid) THEN
        RAISE EXCEPTION 'O20-G mdgsm_runtime has unexpected role membership edges';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_shdepend d WHERE d.refclassid = 'pg_authid'::regclass
       AND d.refobjid IN (runtime_oid, migration_oid) AND d.deptype = 'o'
       AND (d.dbid = db_oid OR d.dbid = 0)) THEN
        RAISE EXCEPTION 'O20-G runtime or migration LOGIN unexpectedly owns database objects';
    END IF;
    IF has_database_privilege('migration_runner', current_database(), 'CREATE')
       OR has_schema_privilege('migration_runner', 'public', 'CREATE')
       OR NOT pg_has_role('migration_runner', 'mdgsm_schema_owner', 'SET') THEN
        RAISE EXCEPTION 'O20-G migration effective privilege/SET ROLE boundary is invalid';
    END IF;
    IF has_database_privilege('mdgsm_runtime', current_database(), 'CREATE')
       OR EXISTS (SELECT 1 FROM pg_namespace n WHERE has_schema_privilege('mdgsm_runtime', n.oid, 'CREATE')) THEN
        RAISE EXCEPTION 'O20-G runtime has unexpected database or schema CREATE privilege';
    END IF;
    IF has_table_privilege('mdgsm_runtime', 'identity.accounts', 'INSERT')
       OR has_table_privilege('mdgsm_runtime', 'identity.security_audit_events', 'UPDATE')
       OR has_table_privilege('mdgsm_runtime', 'identity.security_audit_events', 'DELETE')
       OR has_table_privilege('mdgsm_runtime', 'identity.security_audit_events', 'TRUNCATE')
       OR has_table_privilege('mdgsm_runtime', 'identity.recovery_codes', 'SELECT')
       OR has_table_privilege('mdgsm_runtime', 'identity.recovery_codes', 'INSERT')
       OR has_table_privilege('mdgsm_runtime', 'identity.recovery_codes', 'UPDATE')
       OR has_table_privilege('mdgsm_runtime', 'identity.recovery_codes', 'DELETE')
       OR has_table_privilege('mdgsm_runtime', 'identity.recovery_codes', 'TRUNCATE') THEN
        RAISE EXCEPTION 'O20-G runtime has an unauthorized IdentityAccess table privilege';
    END IF;
    IF NOT has_table_privilege('mdgsm_runtime', 'identity.sessions', 'SELECT')
       OR NOT has_table_privilege('mdgsm_runtime', 'identity.sessions', 'INSERT')
       OR NOT has_table_privilege('mdgsm_runtime', 'identity.security_audit_events', 'INSERT')
       OR has_table_privilege('mdgsm_runtime', 'identity.roles', 'INSERT')
       OR has_table_privilege('mdgsm_runtime', 'identity.permissions', 'INSERT')
       OR has_table_privilege('mdgsm_runtime', 'identity.account_roles', 'INSERT')
       OR has_table_privilege('mdgsm_runtime', 'identity.role_permissions', 'INSERT') THEN
        RAISE EXCEPTION 'O20-G runtime grant contract differs from reviewed IdentityAccess grants';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_proc p WHERE p.prosecdef AND p.proowner = runtime_oid) THEN
        RAISE EXCEPTION 'O20-G runtime unexpectedly owns SECURITY DEFINER routines';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_default_acl d WHERE d.defaclrole IN (runtime_oid, migration_oid)) THEN
        RAISE EXCEPTION 'O20-G runtime or migration LOGIN has unexpected default ACL ownership';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname IN (
        'backup_operator', 'reporting_ro', 'emergency_operator',
        'mdgsm_audit_delivery_worker',
        'mdgsm_bootstrap_executor', 'mdgsm_identity_bootstrap_fn_owner'
    )) THEN
        RAISE EXCEPTION 'O20-G found an unapproved support, worker or bootstrap principal in disposable CI';
    END IF;

    -- The only approved new service LOGINs are the dedicated AuditSecurity
    -- ingestion and Outbox delivery identities. Their NOLOGIN capability roles
    -- remain separate, and the memberships are SET-only (not inherited/admin).
    IF (SELECT count(*) FROM pg_roles WHERE rolname IN (
            'audit_ingestion', 'mdgsm_audit_ingestion_writer',
            'audit_delivery_worker', 'mdgsm_audit_delivery_worker'
        )) <> 4 THEN
        RAISE EXCEPTION 'O20-G expected the four exact AuditSecurity delivery roles';
    END IF;
    IF EXISTS (
        SELECT 1
          FROM pg_roles
         WHERE rolname IN (
             'audit_ingestion', 'audit_delivery_worker',
             'mdgsm_audit_ingestion_writer', 'mdgsm_audit_delivery_worker'
         )
           AND (
               rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls
               OR (rolname IN ('audit_ingestion', 'audit_delivery_worker') AND NOT rolcanlogin)
               OR (rolname IN ('mdgsm_audit_ingestion_writer', 'mdgsm_audit_delivery_worker') AND rolcanlogin)
           )
    ) THEN
        RAISE EXCEPTION 'O20-G found an AuditSecurity delivery role with excessive LOGIN or cluster privileges';
    END IF;
    IF (
        SELECT count(*)
          FROM pg_auth_members m
          JOIN pg_roles member_role ON member_role.oid = m.member
          JOIN pg_roles granted_role ON granted_role.oid = m.roleid
         WHERE (member_role.rolname, granted_role.rolname) IN (
             ('audit_ingestion', 'mdgsm_audit_ingestion_writer'),
             ('audit_delivery_worker', 'mdgsm_audit_delivery_worker')
         )
           AND NOT m.admin_option
           AND NOT m.inherit_option
           AND m.set_option
    ) <> 2 THEN
        RAISE EXCEPTION 'O20-G found missing or excessive AuditSecurity SET-only capability-role membership';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_namespace WHERE nspname = 'identity_bootstrap')
       OR EXISTS (
            SELECT 1
              FROM pg_proc p
              JOIN pg_namespace n ON n.oid = p.pronamespace
             WHERE n.nspname = 'identity_bootstrap'
               AND p.proname IN ('issue_initial_owner_challenge_v1', 'claim_initial_product_owner_v1')
       ) THEN
        RAISE EXCEPTION 'O20-G found bootstrap schema/routines before their separate implementation and deployment gates';
    END IF;

    -- PUBLIC must not have a usable route into IdentityAccess schema objects.
    IF EXISTS (
        SELECT 1
          FROM pg_namespace n
          CROSS JOIN LATERAL aclexplode(COALESCE(n.nspacl, acldefault('n', n.nspowner))) acl
         WHERE n.nspname = 'identity'
           AND acl.grantee = 0
    ) THEN
        RAISE EXCEPTION 'O20-G found PUBLIC schema privileges on IdentityAccess';
    END IF;
    IF EXISTS (
        SELECT 1
          FROM pg_class c
          JOIN pg_namespace n ON n.oid = c.relnamespace
          CROSS JOIN LATERAL aclexplode(COALESCE(c.relacl, acldefault('r', c.relowner))) acl
         WHERE n.nspname = 'identity'
           AND c.relkind <> 'S'
           AND acl.grantee = 0
    ) OR EXISTS (
        SELECT 1
          FROM pg_class c
          JOIN pg_namespace n ON n.oid = c.relnamespace
          CROSS JOIN LATERAL aclexplode(COALESCE(c.relacl, acldefault('S', c.relowner))) acl
         WHERE n.nspname = 'identity'
           AND c.relkind = 'S'
           AND acl.grantee = 0
    ) THEN
        RAISE EXCEPTION 'O20-G found PUBLIC table or sequence privileges on IdentityAccess';
    END IF;
    IF EXISTS (
        SELECT 1
          FROM pg_proc p
          JOIN pg_namespace n ON n.oid = p.pronamespace
          CROSS JOIN LATERAL aclexplode(COALESCE(p.proacl, acldefault('f', p.proowner))) acl
         WHERE n.nspname = 'identity'
           AND acl.grantee = 0
    ) THEN
        RAISE EXCEPTION 'O20-G found PUBLIC routine EXECUTE on IdentityAccess';
    END IF;
    IF EXISTS (
        SELECT 1
          FROM pg_default_acl d
          CROSS JOIN LATERAL aclexplode(d.defaclacl) acl
         WHERE (d.defaclnamespace = 0 OR d.defaclnamespace = 'identity'::regnamespace)
           AND acl.grantee = 0
    ) THEN
        RAISE EXCEPTION 'O20-G found PUBLIC default privileges that could expose IdentityAccess objects';
    END IF;
END
$o20g$;
