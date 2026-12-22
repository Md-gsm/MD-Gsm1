\set ON_ERROR_STOP on
\pset pager off

DO $$
BEGIN
    IF current_setting('server_version_num')::integer < 180000
       OR current_setting('server_version_num')::integer >= 190000 THEN
        RAISE EXCEPTION 'This disposable proof requires PostgreSQL 18.x';
    END IF;
    IF current_database() <> 'mdgsm' OR session_user <> 'postgres' OR current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Fixture setup must run as postgres in disposable mdgsm';
    END IF;
    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_database d
        WHERE d.datname=current_database()
          AND COALESCE(pg_catalog.shobj_description(d.oid, 'pg_database'), '') = 'MDGSM_DISPOSABLE_TEST_DB'
    ) THEN
        RAISE EXCEPTION 'Disposable database marker is absent';
    END IF;
END
$$;

\ir ../../database/migrations/0003_identityaccess_core.sql
\ir ../../database/migrations/0010_identityaccess_owner_bootstrap.sql
\ir ../../database/migrations/0035_identityaccess_owner_bootstrap_phone.sql

-- The two established product identities are part of the disposable fixture,
-- not O-46 additions. The Maintenance package must preserve this edge unchanged.
CREATE ROLE mdgsm_runtime NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
CREATE ROLE mdgsm_api_runtime LOGIN INHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
GRANT mdgsm_runtime TO mdgsm_api_runtime WITH ADMIN FALSE, INHERIT TRUE, SET FALSE;

\ir ../maintenance/o46-provision.sql

\echo 'PASS: disposable PostgreSQL 18.6 schema and initial O-46 ProvisionPrincipals stage completed; Install remains a separate step.'
