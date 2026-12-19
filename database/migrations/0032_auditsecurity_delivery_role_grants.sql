-- AuditSecurity Migration 0032: dedicated delivery identities and least-privilege ACLs.
-- Product Owner authorization: 2026-12-19.
-- LOGIN roles and their credentials are provisioned by the elevated installer before DbMigrator.
-- This migration only grants the two exact NOLOGIN capability roles access to their owned tables.

DO $preflight$
DECLARE
    ingestion_login oid;
    ingestion_acl oid;
    worker_login oid;
    worker_acl oid;
BEGIN
    SELECT oid INTO ingestion_login FROM pg_catalog.pg_roles WHERE rolname='audit_ingestion';
    SELECT oid INTO ingestion_acl FROM pg_catalog.pg_roles WHERE rolname='mdgsm_audit_ingestion_writer';
    SELECT oid INTO worker_login FROM pg_catalog.pg_roles WHERE rolname='audit_delivery_worker';
    SELECT oid INTO worker_acl FROM pg_catalog.pg_roles WHERE rolname='mdgsm_audit_delivery_worker';

    IF ingestion_login IS NULL OR ingestion_acl IS NULL
       OR worker_login IS NULL OR worker_acl IS NULL THEN
        RAISE EXCEPTION 'AuditSecurity service LOGIN and NOLOGIN capability roles must be provisioned before Migration 0032';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles
        WHERE oid=ingestion_login AND rolcanlogin AND NOT rolsuper
          AND NOT rolcreatedb AND NOT rolcreaterole AND NOT rolreplication
          AND NOT rolbypassrls AND NOT rolinherit
    ) OR NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles
        WHERE oid=worker_login AND rolcanlogin AND NOT rolsuper
          AND NOT rolcreatedb AND NOT rolcreaterole AND NOT rolreplication
          AND NOT rolbypassrls AND NOT rolinherit
    ) OR NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles
        WHERE oid=ingestion_acl AND NOT rolcanlogin AND NOT rolsuper
          AND NOT rolcreatedb AND NOT rolcreaterole AND NOT rolreplication
          AND NOT rolbypassrls AND NOT rolinherit
    ) OR NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles
        WHERE oid=worker_acl AND NOT rolcanlogin AND NOT rolsuper
          AND NOT rolcreatedb AND NOT rolcreaterole AND NOT rolreplication
          AND NOT rolbypassrls AND NOT rolinherit
    ) THEN
        RAISE EXCEPTION 'AuditSecurity delivery roles have unexpected PostgreSQL attributes';
    END IF;

    IF (SELECT count(*) FROM pg_catalog.pg_auth_members WHERE member=ingestion_login) <> 1
       OR NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_auth_members
            WHERE member=ingestion_login AND roleid=ingestion_acl
              AND NOT admin_option AND NOT inherit_option AND set_option
       )
       OR (SELECT count(*) FROM pg_catalog.pg_auth_members WHERE member=worker_login) <> 1
       OR NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_auth_members
            WHERE member=worker_login AND roleid=worker_acl
              AND NOT admin_option AND NOT inherit_option AND set_option
       )
       OR (SELECT count(*) FROM pg_catalog.pg_auth_members WHERE roleid=ingestion_acl) <> 1
       OR (SELECT count(*) FROM pg_catalog.pg_auth_members WHERE roleid=worker_acl) <> 1
       OR EXISTS (SELECT 1 FROM pg_catalog.pg_auth_members WHERE member=ingestion_acl)
       OR EXISTS (SELECT 1 FROM pg_catalog.pg_auth_members WHERE member=worker_acl) THEN
        RAISE EXCEPTION 'AuditSecurity delivery LOGIN membership must be one exact SET-only capability edge';
    END IF;

    IF has_schema_privilege('audit_ingestion','audit_security','USAGE')
       OR has_schema_privilege('audit_ingestion','organization','USAGE')
       OR has_table_privilege('audit_ingestion','audit_security.events','SELECT')
       OR has_table_privilege('audit_ingestion','audit_security.events','INSERT')
       OR has_table_privilege('audit_ingestion','organization.audit_outbox_delivery','SELECT')
       OR has_schema_privilege('audit_delivery_worker','audit_security','USAGE')
       OR has_schema_privilege('audit_delivery_worker','organization','USAGE')
       OR has_table_privilege('audit_delivery_worker','audit_security.events','SELECT')
       OR has_table_privilege('audit_delivery_worker','organization.audit_outbox_delivery','SELECT') THEN
        RAISE EXCEPTION 'AuditSecurity LOGIN roles must not hold direct table/schema privileges; use only the exact SET-only capability role';
    END IF;

    IF NOT has_database_privilege('audit_ingestion', current_database(), 'CONNECT')
       OR NOT has_database_privilege('audit_delivery_worker', current_database(), 'CONNECT') THEN
        RAISE EXCEPTION 'AuditSecurity delivery LOGINs must have explicit database CONNECT privileges';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname='audit_security')
       OR NOT EXISTS (SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname='organization')
       OR to_regclass('audit_security.stream_heads') IS NULL
       OR to_regclass('audit_security.events') IS NULL
       OR to_regclass('audit_security.acknowledgements') IS NULL
       OR to_regclass('organization.audit_outbox_events') IS NULL
       OR to_regclass('organization.audit_outbox_delivery') IS NULL THEN
        RAISE EXCEPTION 'AuditSecurity canonical Ledger, ACK and Organization Outbox migrations must precede Migration 0032';
    END IF;
END
$preflight$;

REVOKE ALL ON SCHEMA audit_security FROM mdgsm_audit_ingestion_writer;
REVOKE ALL ON ALL TABLES IN SCHEMA audit_security FROM mdgsm_audit_ingestion_writer;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA audit_security FROM mdgsm_audit_ingestion_writer;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA audit_security FROM mdgsm_audit_ingestion_writer;
GRANT USAGE ON SCHEMA audit_security TO mdgsm_audit_ingestion_writer;
GRANT SELECT, INSERT ON TABLE
    audit_security.stream_heads,
    audit_security.events,
    audit_security.acknowledgements
TO mdgsm_audit_ingestion_writer;
GRANT UPDATE (last_sequence, head_hash, updated_at_utc)
    ON TABLE audit_security.stream_heads
    TO mdgsm_audit_ingestion_writer;

REVOKE ALL ON SCHEMA organization FROM mdgsm_audit_delivery_worker;
REVOKE ALL ON ALL TABLES IN SCHEMA organization FROM mdgsm_audit_delivery_worker;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA organization FROM mdgsm_audit_delivery_worker;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA organization FROM mdgsm_audit_delivery_worker;
GRANT USAGE ON SCHEMA organization TO mdgsm_audit_delivery_worker;
GRANT SELECT ON TABLE
    organization.audit_outbox_events,
    organization.audit_outbox_delivery
TO mdgsm_audit_delivery_worker;
GRANT UPDATE (
    state,
    attempts,
    next_attempt_at_utc,
    lease_expires_at_utc,
    lease_token,
    claimed_by,
    ack_reference,
    last_failure_code,
    quarantine_reason,
    quarantined_at_utc,
    updated_at_utc
) ON TABLE organization.audit_outbox_delivery
TO mdgsm_audit_delivery_worker;

DO $verify$
BEGIN
    IF NOT has_schema_privilege('mdgsm_audit_ingestion_writer','audit_security','USAGE')
       OR has_schema_privilege('mdgsm_audit_ingestion_writer','audit_security','CREATE')
       OR NOT has_table_privilege('mdgsm_audit_ingestion_writer','audit_security.stream_heads','SELECT')
       OR NOT has_table_privilege('mdgsm_audit_ingestion_writer','audit_security.stream_heads','INSERT')
       OR NOT has_column_privilege('mdgsm_audit_ingestion_writer','audit_security.stream_heads','head_hash','UPDATE')
       OR NOT has_column_privilege('mdgsm_audit_ingestion_writer','audit_security.stream_heads','last_sequence','UPDATE')
       OR has_column_privilege('mdgsm_audit_ingestion_writer','audit_security.stream_heads','audit_stream_id','UPDATE')
       OR has_table_privilege('mdgsm_audit_ingestion_writer','audit_security.stream_heads','DELETE')
       OR has_table_privilege('mdgsm_audit_ingestion_writer','audit_security.stream_heads','TRUNCATE')
       OR NOT has_column_privilege('mdgsm_audit_ingestion_writer','audit_security.stream_heads','updated_at_utc','UPDATE')
       OR NOT has_table_privilege('mdgsm_audit_ingestion_writer','audit_security.events','SELECT')
       OR NOT has_table_privilege('mdgsm_audit_ingestion_writer','audit_security.events','INSERT')
       OR has_table_privilege('mdgsm_audit_ingestion_writer','audit_security.events','UPDATE')
       OR has_table_privilege('mdgsm_audit_ingestion_writer','audit_security.events','DELETE')
       OR has_table_privilege('mdgsm_audit_ingestion_writer','audit_security.events','TRUNCATE')
       OR has_table_privilege('mdgsm_audit_ingestion_writer','audit_security.events','REFERENCES')
       OR NOT has_table_privilege('mdgsm_audit_ingestion_writer','audit_security.acknowledgements','SELECT')
       OR NOT has_table_privilege('mdgsm_audit_ingestion_writer','audit_security.acknowledgements','INSERT')
       OR has_table_privilege('mdgsm_audit_ingestion_writer','audit_security.acknowledgements','UPDATE')
       OR has_table_privilege('mdgsm_audit_ingestion_writer','audit_security.acknowledgements','DELETE')
       OR has_schema_privilege('mdgsm_audit_delivery_worker','audit_security','USAGE')
       OR NOT has_schema_privilege('mdgsm_audit_delivery_worker','organization','USAGE')
       OR has_schema_privilege('mdgsm_audit_delivery_worker','organization','CREATE')
       OR NOT has_table_privilege('mdgsm_audit_delivery_worker','organization.audit_outbox_events','SELECT')
       OR has_table_privilege('mdgsm_audit_delivery_worker','organization.audit_outbox_events','INSERT')
       OR has_table_privilege('mdgsm_audit_delivery_worker','organization.audit_outbox_events','UPDATE')
       OR has_table_privilege('mdgsm_audit_delivery_worker','organization.audit_outbox_events','DELETE')
       OR has_table_privilege('mdgsm_audit_delivery_worker','organization.audit_outbox_events','TRUNCATE')
       OR has_table_privilege('mdgsm_audit_delivery_worker','organization.audit_outbox_delivery','INSERT')
       OR NOT has_table_privilege('mdgsm_audit_delivery_worker','organization.audit_outbox_delivery','SELECT')
       OR NOT has_column_privilege('mdgsm_audit_delivery_worker','organization.audit_outbox_delivery','state','UPDATE')
       OR NOT has_column_privilege('mdgsm_audit_delivery_worker','organization.audit_outbox_delivery','lease_token','UPDATE')
       OR NOT has_column_privilege('mdgsm_audit_delivery_worker','organization.audit_outbox_delivery','attempts','UPDATE')
       OR NOT has_column_privilege('mdgsm_audit_delivery_worker','organization.audit_outbox_delivery','next_attempt_at_utc','UPDATE')
       OR NOT has_column_privilege('mdgsm_audit_delivery_worker','organization.audit_outbox_delivery','lease_expires_at_utc','UPDATE')
       OR NOT has_column_privilege('mdgsm_audit_delivery_worker','organization.audit_outbox_delivery','claimed_by','UPDATE')
       OR NOT has_column_privilege('mdgsm_audit_delivery_worker','organization.audit_outbox_delivery','ack_reference','UPDATE')
       OR NOT has_column_privilege('mdgsm_audit_delivery_worker','organization.audit_outbox_delivery','last_failure_code','UPDATE')
       OR NOT has_column_privilege('mdgsm_audit_delivery_worker','organization.audit_outbox_delivery','quarantine_reason','UPDATE')
       OR NOT has_column_privilege('mdgsm_audit_delivery_worker','organization.audit_outbox_delivery','quarantined_at_utc','UPDATE')
       OR NOT has_column_privilege('mdgsm_audit_delivery_worker','organization.audit_outbox_delivery','updated_at_utc','UPDATE')
       OR has_column_privilege('mdgsm_audit_delivery_worker','organization.audit_outbox_delivery','event_id','UPDATE')
       OR has_table_privilege('mdgsm_audit_delivery_worker','organization.audit_outbox_delivery','DELETE')
       OR has_table_privilege('mdgsm_audit_delivery_worker','organization.audit_outbox_delivery','TRUNCATE')
       OR has_table_privilege('mdgsm_audit_delivery_worker','organization.organizations','SELECT') THEN
        RAISE EXCEPTION 'AuditSecurity delivery ACL verification failed; refusing to record Migration 0032';
    END IF;
END
$verify$;

