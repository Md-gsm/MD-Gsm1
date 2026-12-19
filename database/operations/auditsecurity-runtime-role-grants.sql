-- Provision only the two runtime capability boundaries used by the AuditSecurity
-- central ingestion API and source-local Outbox delivery worker.
-- LOGIN passwords and memberships are created by the elevated installer, never here.
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_audit_delivery_worker')
       THEN
        CREATE ROLE mdgsm_audit_delivery_worker
            NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;
    ELSIF EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles
        WHERE rolname='mdgsm_audit_delivery_worker'
          AND (rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole
               OR rolreplication OR rolbypassrls OR rolinherit)
    ) THEN
        RAISE EXCEPTION 'mdgsm_audit_delivery_worker has unexpected role attributes';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='audit_security_ingest') THEN
        RAISE EXCEPTION 'The exact audit_security_ingest LOGIN must be provisioned before AuditSecurity grants';
    END IF;
    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles
        WHERE rolname='audit_security_ingest'
          AND (NOT rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole
               OR rolreplication OR rolbypassrls OR rolinherit)
    ) THEN
        RAISE EXCEPTION 'audit_security_ingest has unexpected role attributes';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='audit_delivery_worker') THEN
        RAISE EXCEPTION 'The exact audit_delivery_worker LOGIN must be provisioned before Outbox grants';
    END IF;
    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles
        WHERE rolname='audit_delivery_worker'
          AND (NOT rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole
               OR rolreplication OR rolbypassrls OR rolinherit)
    ) THEN
        RAISE EXCEPTION 'audit_delivery_worker has unexpected role attributes';
    END IF;
END
$$;

GRANT CONNECT ON DATABASE mdgsm TO audit_security_ingest, audit_delivery_worker;

REVOKE ALL ON SCHEMA audit_security FROM audit_security_ingest, audit_delivery_worker, mdgsm_audit_delivery_worker;
REVOKE ALL ON ALL TABLES IN SCHEMA audit_security FROM audit_security_ingest, audit_delivery_worker, mdgsm_audit_delivery_worker;
REVOKE ALL ON SCHEMA organization FROM audit_security_ingest, audit_delivery_worker, mdgsm_audit_delivery_worker;
REVOKE ALL ON ALL TABLES IN SCHEMA organization FROM audit_security_ingest, audit_delivery_worker, mdgsm_audit_delivery_worker;

GRANT USAGE ON SCHEMA audit_security TO audit_security_ingest;
GRANT SELECT, INSERT ON audit_security.stream_heads TO audit_security_ingest;
GRANT UPDATE (last_sequence, head_hash, updated_at_utc)
    ON audit_security.stream_heads TO audit_security_ingest;
GRANT SELECT, INSERT ON audit_security.events TO audit_security_ingest;
GRANT SELECT, INSERT ON audit_security.acknowledgements TO audit_security_ingest;

GRANT USAGE ON SCHEMA organization TO mdgsm_audit_delivery_worker;
GRANT SELECT ON organization.audit_outbox_events TO mdgsm_audit_delivery_worker;
GRANT SELECT ON organization.audit_outbox_delivery TO mdgsm_audit_delivery_worker;
REVOKE UPDATE ON organization.audit_outbox_delivery FROM audit_delivery_worker, mdgsm_audit_delivery_worker;
REVOKE UPDATE (
    event_id, state, attempts, next_attempt_at_utc, lease_expires_at_utc,
    lease_token, claimed_by, ack_reference, last_failure_code,
    quarantine_reason, quarantined_at_utc, updated_at_utc
) ON organization.audit_outbox_delivery FROM audit_delivery_worker, mdgsm_audit_delivery_worker;
GRANT UPDATE (
    state, attempts, next_attempt_at_utc, lease_expires_at_utc,
    lease_token, claimed_by, ack_reference, last_failure_code,
    quarantine_reason, quarantined_at_utc, updated_at_utc
) ON organization.audit_outbox_delivery TO mdgsm_audit_delivery_worker;

-- The source worker must never access the central canonical ledger. The central
-- ingestion identity must never access source-module Outbox tables.
REVOKE ALL ON SCHEMA audit_security FROM audit_delivery_worker, mdgsm_audit_delivery_worker;
REVOKE ALL ON ALL TABLES IN SCHEMA audit_security FROM audit_delivery_worker, mdgsm_audit_delivery_worker;
REVOKE ALL ON SCHEMA organization FROM audit_security_ingest;
REVOKE ALL ON ALL TABLES IN SCHEMA organization FROM audit_security_ingest;
