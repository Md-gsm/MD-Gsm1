-- AuditSecurity Migration 0011: canonical append-only audit ledger.
-- Product Owner implementation authorization: 2026-12-19.
-- This migration creates only the canonical stream heads and immutable event ledger.
-- It does not create service identities, roles, grants, credentials, ACK receipts,
-- checkpoint/anchor storage, workers or runtime activation.

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'mdgsm_schema_owner')
       OR NOT EXISTS (
            SELECT 1 FROM pg_roles
            WHERE rolname = 'mdgsm_schema_owner'
              AND NOT rolcanlogin AND NOT rolsuper AND NOT rolcreatedb
              AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls
       ) THEN
        RAISE EXCEPTION 'The restricted mdgsm_schema_owner must exist before AuditSecurity migration 0011';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_namespace WHERE nspname = 'audit_security') THEN
        RAISE EXCEPTION 'AuditSecurity schema already exists; migration 0011 refuses to adopt an unverified schema';
    END IF;
END
$$;

CREATE SCHEMA audit_security AUTHORIZATION mdgsm_schema_owner;

CREATE TABLE audit_security.stream_heads
(
    audit_stream_id uuid PRIMARY KEY,
    last_sequence bigint NOT NULL DEFAULT 0 CHECK (last_sequence >= 0),
    head_hash bytea NOT NULL CHECK (octet_length(head_hash) = 32),
    updated_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    CONSTRAINT ck_audit_stream_heads_id_nonzero
        CHECK (audit_stream_id <> '00000000-0000-0000-0000-000000000000'::uuid)
);

CREATE TABLE audit_security.events
(
    event_id uuid PRIMARY KEY,
    audit_stream_id uuid NOT NULL,
    schema_version smallint NOT NULL CHECK (schema_version = 1),
    canonicalization_version smallint NOT NULL CHECK (canonicalization_version = 1),
    hash_algorithm_code varchar(16) NOT NULL CHECK (hash_algorithm_code = 'SHA-256'),
    event_type_code varchar(160) NOT NULL CHECK (btrim(event_type_code) <> ''),
    occurred_at_utc timestamptz NOT NULL,
    actor_type_code varchar(64) NOT NULL CHECK (btrim(actor_type_code) <> ''),
    actor_id uuid NOT NULL,
    subject_type_code varchar(64) NULL,
    subject_id uuid NULL,
    source_module_code varchar(64) NOT NULL CHECK (btrim(source_module_code) <> ''),
    source_event_id uuid NOT NULL,
    correlation_id uuid NOT NULL,
    causation_id uuid NULL,
    outcome_code varchar(64) NOT NULL CHECK (btrim(outcome_code) <> ''),
    metadata_json jsonb NOT NULL CHECK (
        jsonb_typeof(metadata_json) = 'object' AND metadata_json = '{}'::jsonb
    ),
    stream_sequence bigint NOT NULL CHECK (stream_sequence > 0),
    recorded_at_utc timestamptz NOT NULL,
    intent_digest bytea NOT NULL CHECK (octet_length(intent_digest) = 32),
    previous_event_hash bytea NOT NULL CHECK (octet_length(previous_event_hash) = 32),
    canonical_payload bytea NOT NULL CHECK (octet_length(canonical_payload) > 0),
    event_hash bytea NOT NULL CHECK (octet_length(event_hash) = 32),
    CONSTRAINT ck_audit_events_event_id_nonzero
        CHECK (event_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_audit_events_actor_id_nonzero
        CHECK (actor_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_audit_events_subject_pair
        CHECK (
            (subject_type_code IS NULL AND subject_id IS NULL)
            OR (subject_type_code IS NOT NULL AND btrim(subject_type_code) <> ''
                AND subject_id IS NOT NULL
                AND subject_id <> '00000000-0000-0000-0000-000000000000'::uuid)
        ),
    CONSTRAINT ck_audit_events_source_event_nonzero
        CHECK (source_event_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_audit_events_correlation_nonzero
        CHECK (correlation_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT fk_audit_events_stream_head
        FOREIGN KEY (audit_stream_id)
        REFERENCES audit_security.stream_heads(audit_stream_id)
        ON DELETE RESTRICT,
    CONSTRAINT uq_audit_events_stream_sequence
        UNIQUE (audit_stream_id, stream_sequence),
    CONSTRAINT uq_audit_events_event_stream_sequence
        UNIQUE (event_id, audit_stream_id, stream_sequence)
);

CREATE INDEX ix_audit_events_correlation
    ON audit_security.events (correlation_id, recorded_at_utc, event_id);
CREATE INDEX ix_audit_events_source_event
    ON audit_security.events (source_module_code, source_event_id);

CREATE FUNCTION audit_security.reject_immutable_row_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, audit_security, pg_temp
AS $function$
BEGIN
    RAISE EXCEPTION 'AuditSecurity canonical events are immutable'
        USING ERRCODE = '55000';
END;
$function$;

CREATE FUNCTION audit_security.reject_immutable_truncate()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, audit_security, pg_temp
AS $function$
BEGIN
    RAISE EXCEPTION 'AuditSecurity canonical events cannot be truncated'
        USING ERRCODE = '55000';
END;
$function$;

CREATE TRIGGER tr_audit_events_immutable
BEFORE UPDATE OR DELETE ON audit_security.events
FOR EACH ROW EXECUTE FUNCTION audit_security.reject_immutable_row_mutation();

CREATE TRIGGER tr_audit_events_no_truncate
BEFORE TRUNCATE ON audit_security.events
FOR EACH STATEMENT EXECUTE FUNCTION audit_security.reject_immutable_truncate();

ALTER TABLE audit_security.stream_heads OWNER TO mdgsm_schema_owner;
ALTER TABLE audit_security.events OWNER TO mdgsm_schema_owner;
ALTER FUNCTION audit_security.reject_immutable_row_mutation() OWNER TO mdgsm_schema_owner;
ALTER FUNCTION audit_security.reject_immutable_truncate() OWNER TO mdgsm_schema_owner;

REVOKE ALL ON SCHEMA audit_security FROM PUBLIC;
REVOKE ALL ON TABLE audit_security.stream_heads FROM PUBLIC;
REVOKE ALL ON TABLE audit_security.events FROM PUBLIC;
REVOKE ALL ON FUNCTION audit_security.reject_immutable_row_mutation() FROM PUBLIC;
REVOKE ALL ON FUNCTION audit_security.reject_immutable_truncate() FROM PUBLIC;

COMMENT ON SCHEMA audit_security IS
    'AuditSecurity-owned canonical append-only audit ledger. No source business data or worker credentials.';
COMMENT ON TABLE audit_security.stream_heads IS
    'Mutable per-stream serialization/head state; advanced atomically with the immutable canonical event.';
COMMENT ON TABLE audit_security.events IS
    'Immutable canonical AuditEvent ledger with globally unique EventId and per-stream ordered hash-chain.';
COMMENT ON COLUMN audit_security.events.intent_digest IS
    'SHA-256 digest of the exact canonical source intent accepted under AuditSecurity ContractVersion 1.0.';
COMMENT ON COLUMN audit_security.events.recorded_at_utc IS
    'Trusted PostgreSQL clock_timestamp() sampled while the stream-head row is locked.';
