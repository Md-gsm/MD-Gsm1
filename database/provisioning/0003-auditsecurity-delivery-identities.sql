-- Installer-only AuditSecurity delivery identity provisioning.
-- Invoke only after verifying that all four roles are absent on a fresh product cluster.
-- Passwords are read from the psql process environment, never command-line arguments or logs.
\getenv audit_ingestion_password MDGSM_AUDIT_INGESTION_PASSWORD
\getenv audit_worker_password MDGSM_AUDIT_WORKER_PASSWORD

\if :{?audit_ingestion_password}
\else
  \echo 'FAIL: MDGSM_AUDIT_INGESTION_PASSWORD is not set.'
  \quit 3
\endif
\if :{?audit_worker_password}
\else
  \echo 'FAIL: MDGSM_AUDIT_WORKER_PASSWORD is not set.'
  \quit 3
\endif

BEGIN;

CREATE ROLE mdgsm_audit_ingestion_writer
    NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
CREATE ROLE audit_ingestion
    LOGIN PASSWORD :'audit_ingestion_password'
    NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
GRANT mdgsm_audit_ingestion_writer TO audit_ingestion
    WITH ADMIN FALSE, INHERIT FALSE, SET TRUE;

CREATE ROLE mdgsm_audit_delivery_worker
    NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
CREATE ROLE audit_delivery_worker
    LOGIN PASSWORD :'audit_worker_password'
    NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
GRANT mdgsm_audit_delivery_worker TO audit_delivery_worker
    WITH ADMIN FALSE, INHERIT FALSE, SET TRUE;

GRANT CONNECT ON DATABASE mdgsm TO audit_ingestion, audit_delivery_worker;

SELECT 'PASS: dedicated AuditSecurity ingestion and Outbox worker LOGINs are provisioned with SET-only NOLOGIN capability roles.' AS result;

COMMIT;
