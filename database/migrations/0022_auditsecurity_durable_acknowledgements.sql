-- AuditSecurity Migration 0022: durable central acknowledgement receipts.
-- Product Owner implementation authorization: 2026-12-19.
-- Receipts are bound to canonical event bytes and ordering in Migration 0011.
-- This migration does not provision roles, grants, credentials or delivery workers.

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_namespace n
        JOIN pg_roles r ON r.oid = n.nspowner
        WHERE n.nspname = 'audit_security' AND r.rolname = 'mdgsm_schema_owner'
    ) THEN
        RAISE EXCEPTION 'Migration 0011 must create audit_security owned by mdgsm_schema_owner before 0022';
    END IF;
END
$$;

CREATE TABLE audit_security.acknowledgements
(
    event_id uuid PRIMARY KEY,
    audit_stream_id uuid NOT NULL,
    stream_sequence bigint NOT NULL CHECK (stream_sequence > 0),
    contract_version varchar(32) NOT NULL CHECK (btrim(contract_version) <> ''),
    intent_digest bytea NOT NULL CHECK (octet_length(intent_digest) = 32),
    event_hash bytea NOT NULL CHECK (octet_length(event_hash) = 32),
    acknowledged_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    CONSTRAINT uq_audit_acknowledgements_stream_sequence
        UNIQUE (audit_stream_id, stream_sequence),
    CONSTRAINT fk_audit_acknowledgements_event
        FOREIGN KEY (event_id, audit_stream_id, stream_sequence)
        REFERENCES audit_security.events(event_id, audit_stream_id, stream_sequence)
        ON DELETE RESTRICT
);

CREATE FUNCTION audit_security.guard_acknowledgement_matches_event()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, audit_security, pg_temp
AS $function$
DECLARE
    source_event audit_security.events%ROWTYPE;
BEGIN
    SELECT * INTO source_event
      FROM audit_security.events
     WHERE event_id = NEW.event_id;
    IF NOT FOUND
       OR NEW.audit_stream_id IS DISTINCT FROM source_event.audit_stream_id
       OR NEW.stream_sequence IS DISTINCT FROM source_event.stream_sequence
       OR NEW.intent_digest IS DISTINCT FROM source_event.intent_digest
       OR NEW.event_hash IS DISTINCT FROM source_event.event_hash
       OR NEW.contract_version IS DISTINCT FROM '1.0' THEN
        RAISE EXCEPTION 'AuditSecurity acknowledgement does not match the canonical event'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE TRIGGER tr_audit_acknowledgements_validate_event
BEFORE INSERT ON audit_security.acknowledgements
FOR EACH ROW EXECUTE FUNCTION audit_security.guard_acknowledgement_matches_event();

CREATE TRIGGER tr_audit_acknowledgements_immutable
BEFORE UPDATE OR DELETE ON audit_security.acknowledgements
FOR EACH ROW EXECUTE FUNCTION audit_security.reject_immutable_row_mutation();

CREATE TRIGGER tr_audit_acknowledgements_no_truncate
BEFORE TRUNCATE ON audit_security.acknowledgements
FOR EACH STATEMENT EXECUTE FUNCTION audit_security.reject_immutable_truncate();

ALTER TABLE audit_security.acknowledgements OWNER TO mdgsm_schema_owner;
ALTER FUNCTION audit_security.guard_acknowledgement_matches_event() OWNER TO mdgsm_schema_owner;

REVOKE ALL ON TABLE audit_security.acknowledgements FROM PUBLIC;
REVOKE ALL ON FUNCTION audit_security.guard_acknowledgement_matches_event() FROM PUBLIC;

COMMENT ON TABLE audit_security.acknowledgements IS
    'Immutable durable acknowledgement returned only after canonical event and stream-head transaction commits.';
COMMENT ON COLUMN audit_security.acknowledgements.intent_digest IS
    'Exact source AuditEventSubmission digest; identical EventId replay returns the same receipt and conflicting payload is rejected.';
