-- Organization Migration 0030: First-Run source-local AuditIntent/Outbox.
-- Owner implementation authorization: 2026-12-17.
-- This migration does not provision a delivery worker or activate remote delivery.

CREATE TABLE organization.audit_outbox_events (
    event_id uuid PRIMARY KEY,
    audit_stream_id uuid NOT NULL,
    schema_version smallint NOT NULL CHECK (schema_version = 1),
    canonicalization_version smallint NOT NULL CHECK (canonicalization_version = 1),
    hash_algorithm_code text NOT NULL CHECK (hash_algorithm_code = 'SHA-256'),
    event_type_code varchar(160) NOT NULL CHECK (event_type_code IN (
        'organization.first.run.root.created',
        'organization.first.run.shop.unit.created',
        'organization.first.run.main.branch.created',
        'organization.first.run.default.warehouse.created',
        'organization.first.run.product.owner.direct.branch.assignment.created',
        'organization.first.run.product.owner.direct.warehouse.assignment.created'
    )),
    occurred_at_utc timestamptz NOT NULL,
    actor_type_code text NOT NULL CHECK (actor_type_code = 'account'),
    actor_id uuid NOT NULL,
    subject_type_code text NULL,
    subject_id uuid NULL,
    source_module_code text NOT NULL CHECK (source_module_code = 'organization'),
    source_event_id uuid NOT NULL,
    correlation_id uuid NOT NULL,
    causation_id uuid NULL CHECK (causation_id IS NULL),
    outcome_code text NOT NULL CHECK (outcome_code = 'succeeded'),
    metadata_json jsonb NOT NULL CHECK (
        jsonb_typeof(metadata_json) = 'object' AND metadata_json = '{}'::jsonb),
    contract_version varchar(32) NOT NULL CHECK (contract_version = '1.0'),
    intent_digest bytea NOT NULL CHECK (octet_length(intent_digest) = 32),
    created_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    CONSTRAINT ck_organization_audit_outbox_event_uuidv7
        CHECK (event_id <> '00000000-0000-0000-0000-000000000000'::uuid
            AND (get_byte(uuid_send(event_id), 6) >> 4) = 7),
    CONSTRAINT ck_organization_audit_outbox_stream_id
        CHECK (audit_stream_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_organization_audit_outbox_actor
        CHECK (actor_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_organization_audit_outbox_subject
        CHECK ((subject_type_code IS NULL AND subject_id IS NULL)
            OR (subject_type_code = 'account' AND subject_id IS NOT NULL
                AND subject_id <> '00000000-0000-0000-0000-000000000000'::uuid)),
    CONSTRAINT ck_organization_audit_outbox_source_event
        CHECK (source_event_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_organization_audit_outbox_correlation
        CHECK (correlation_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT uq_organization_audit_outbox_source_event UNIQUE (source_event_id),
    CONSTRAINT fk_organization_audit_outbox_stream
        FOREIGN KEY (audit_stream_id)
        REFERENCES organization.organizations (organization_id) ON DELETE RESTRICT,
    CONSTRAINT fk_organization_audit_outbox_source_history
        FOREIGN KEY (source_event_id)
        REFERENCES organization.relationship_history (event_id) ON DELETE RESTRICT,
    CONSTRAINT fk_organization_audit_outbox_first_run_receipt
        FOREIGN KEY (correlation_id)
        REFERENCES organization.first_run_receipts (setup_operation_id)
        ON DELETE RESTRICT DEFERRABLE INITIALLY DEFERRED
);

CREATE FUNCTION organization.guard_first_run_audit_outbox_event()
RETURNS trigger LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    source_fact organization.relationship_history%ROWTYPE;
    expected_event_type text;
    expected_resource_kind smallint;
    root_stream_id uuid;
BEGIN
    SELECT * INTO source_fact
      FROM organization.relationship_history
     WHERE event_id = NEW.source_event_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Organization Outbox source History fact does not exist'
            USING ERRCODE = '23503';
    END IF;

    expected_event_type := CASE source_fact.operation_code
        WHEN 'organization.first.run.created' THEN 'organization.first.run.root.created'
        WHEN 'organization.unit.first.run.created' THEN 'organization.first.run.shop.unit.created'
        WHEN 'organization.branch.first.run.created' THEN 'organization.first.run.main.branch.created'
        WHEN 'organization.warehouse.first.run.created' THEN 'organization.first.run.default.warehouse.created'
        WHEN 'organization.assignment.branch.first.run.created' THEN 'organization.first.run.product.owner.direct.branch.assignment.created'
        WHEN 'organization.assignment.warehouse.first.run.created' THEN 'organization.first.run.product.owner.direct.warehouse.assignment.created'
        ELSE NULL END;
    expected_resource_kind := CASE source_fact.operation_code
        WHEN 'organization.first.run.created' THEN 1
        WHEN 'organization.unit.first.run.created' THEN 2
        WHEN 'organization.branch.first.run.created' THEN 5
        WHEN 'organization.warehouse.first.run.created' THEN 6
        WHEN 'organization.assignment.branch.first.run.created' THEN 8
        WHEN 'organization.assignment.warehouse.first.run.created' THEN 9
        ELSE NULL END;

    IF expected_event_type IS NULL
       OR NEW.event_type_code IS DISTINCT FROM expected_event_type
       OR source_fact.resource_kind IS DISTINCT FROM expected_resource_kind THEN
        RAISE EXCEPTION 'Organization Outbox event/resource mapping is invalid'
            USING ERRCODE = '23514';
    END IF;

    SELECT resource_id INTO root_stream_id
      FROM organization.relationship_history
     WHERE correlation_id = source_fact.correlation_id
       AND operation_code = 'organization.first.run.created'
     ORDER BY event_id LIMIT 1;

    IF root_stream_id IS NULL OR NEW.audit_stream_id IS DISTINCT FROM root_stream_id
       OR EXISTS (
           SELECT 1 FROM organization.relationship_history
            WHERE correlation_id = source_fact.correlation_id
              AND operation_code = 'organization.first.run.created'
              AND resource_id <> root_stream_id
       ) THEN
        RAISE EXCEPTION 'AuditStreamId must equal the Organization root ID'
            USING ERRCODE = '23514';
    END IF;

    IF NEW.source_module_code IS DISTINCT FROM 'organization'
       OR NEW.actor_type_code IS DISTINCT FROM 'account'
       OR NEW.actor_id IS DISTINCT FROM source_fact.actor_account_id
       OR NEW.correlation_id IS DISTINCT FROM source_fact.correlation_id
       OR NEW.occurred_at_utc IS DISTINCT FROM source_fact.occurred_at_utc
       OR NEW.outcome_code IS DISTINCT FROM 'succeeded'
       OR NEW.causation_id IS NOT NULL
       OR NEW.metadata_json IS DISTINCT FROM '{}'::jsonb
       OR NEW.contract_version IS DISTINCT FROM '1.0'
       OR NEW.schema_version <> 1
       OR NEW.canonicalization_version <> 1
       OR NEW.hash_algorithm_code IS DISTINCT FROM 'SHA-256' THEN
        RAISE EXCEPTION 'Organization Outbox envelope does not match History evidence'
            USING ERRCODE = '23514';
    END IF;

    IF source_fact.operation_code IN (
        'organization.assignment.branch.first.run.created',
        'organization.assignment.warehouse.first.run.created'
    ) THEN
        IF source_fact.approval_mode <> 3
           OR source_fact.subject_account_id IS DISTINCT FROM source_fact.actor_account_id
           OR source_fact.approver_account_id IS NOT NULL
           OR NEW.subject_type_code IS DISTINCT FROM 'account'
           OR NEW.subject_id IS DISTINCT FROM source_fact.subject_account_id THEN
            RAISE EXCEPTION 'Product Owner assignment attribution is invalid'
                USING ERRCODE = '23514';
        END IF;
    ELSE
        IF source_fact.approval_mode <> 1
           OR source_fact.subject_account_id IS NOT NULL
           OR source_fact.approver_account_id IS NOT NULL
           OR NEW.subject_type_code IS NOT NULL
           OR NEW.subject_id IS NOT NULL THEN
            RAISE EXCEPTION 'Non-assignment facts cannot carry subject/approver attribution'
                USING ERRCODE = '23514';
        END IF;
    END IF;
    RETURN NEW;
END;
$function$;

CREATE TRIGGER tr_organization_audit_outbox_events_validate_source
BEFORE INSERT ON organization.audit_outbox_events
FOR EACH ROW EXECUTE FUNCTION organization.guard_first_run_audit_outbox_event();
CREATE TRIGGER tr_organization_audit_outbox_events_immutable
BEFORE UPDATE OR DELETE ON organization.audit_outbox_events
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_audit_outbox_events_no_truncate
BEFORE TRUNCATE ON organization.audit_outbox_events
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TABLE organization.audit_outbox_delivery (
    event_id uuid PRIMARY KEY
        REFERENCES organization.audit_outbox_events(event_id) ON DELETE RESTRICT,
    state varchar(16) NOT NULL DEFAULT 'PENDING'
        CHECK (state IN ('PENDING','IN_FLIGHT','ACKNOWLEDGED','QUARANTINED')),
    attempts integer NOT NULL DEFAULT 0 CHECK (attempts >= 0),
    next_attempt_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    lease_expires_at_utc timestamptz NULL,
    lease_token uuid NULL,
    claimed_by varchar(128) NULL,
    ack_reference varchar(512) NULL,
    last_failure_code varchar(64) NULL,
    quarantine_reason varchar(64) NULL,
    quarantined_at_utc timestamptz NULL,
    updated_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    CONSTRAINT ck_organization_audit_outbox_delivery_failure
        CHECK ((last_failure_code IS NULL OR last_failure_code ~ '^[a-z0-9_]{1,64}$')
            AND (quarantine_reason IS NULL OR quarantine_reason ~ '^[a-z0-9_]{1,64}$')),
    CONSTRAINT ck_organization_audit_outbox_delivery_state_shape CHECK (
        (state = 'PENDING' AND lease_expires_at_utc IS NULL AND lease_token IS NULL
            AND claimed_by IS NULL AND ack_reference IS NULL
            AND quarantine_reason IS NULL AND quarantined_at_utc IS NULL)
        OR
        (state = 'IN_FLIGHT' AND lease_expires_at_utc IS NOT NULL
            AND lease_token IS NOT NULL
            AND lease_token <> '00000000-0000-0000-0000-000000000000'::uuid
            AND claimed_by IS NOT NULL AND btrim(claimed_by) <> ''
            AND ack_reference IS NULL AND quarantine_reason IS NULL
            AND quarantined_at_utc IS NULL)
        OR
        (state = 'ACKNOWLEDGED' AND lease_expires_at_utc IS NULL
            AND lease_token IS NULL AND claimed_by IS NULL
            AND ack_reference IS NOT NULL AND btrim(ack_reference) <> ''
            AND last_failure_code IS NULL AND quarantine_reason IS NULL
            AND quarantined_at_utc IS NULL)
        OR
        (state = 'QUARANTINED' AND lease_expires_at_utc IS NULL
            AND lease_token IS NULL AND claimed_by IS NULL
            AND ack_reference IS NULL
            AND quarantine_reason IS NOT NULL AND btrim(quarantine_reason) <> ''
            AND last_failure_code = quarantine_reason
            AND quarantined_at_utc IS NOT NULL)
    )
);
CREATE INDEX ix_organization_audit_outbox_delivery_pending
    ON organization.audit_outbox_delivery (next_attempt_at_utc, event_id)
    WHERE state = 'PENDING';
CREATE INDEX ix_organization_audit_outbox_delivery_lease_expiry
    ON organization.audit_outbox_delivery (lease_expires_at_utc, event_id)
    WHERE state = 'IN_FLIGHT';

CREATE FUNCTION organization.guard_audit_outbox_delivery_insert()
RETURNS trigger LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
BEGIN
    IF NEW.state <> 'PENDING' OR NEW.attempts <> 0
       OR NEW.lease_expires_at_utc IS NOT NULL OR NEW.lease_token IS NOT NULL
       OR NEW.claimed_by IS NOT NULL OR NEW.ack_reference IS NOT NULL
       OR NEW.last_failure_code IS NOT NULL OR NEW.quarantine_reason IS NOT NULL
       OR NEW.quarantined_at_utc IS NOT NULL THEN
        RAISE EXCEPTION 'Organization Outbox delivery rows must begin PENDING'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;
CREATE TRIGGER tr_organization_audit_outbox_delivery_initial_state
BEFORE INSERT ON organization.audit_outbox_delivery
FOR EACH ROW EXECUTE FUNCTION organization.guard_audit_outbox_delivery_insert();

CREATE FUNCTION organization.guard_audit_outbox_delivery_update()
RETURNS trigger LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
BEGIN
    IF NEW.event_id IS DISTINCT FROM OLD.event_id THEN
        RAISE EXCEPTION 'Organization Outbox delivery EventId is immutable'
            USING ERRCODE = '55000';
    END IF;

    IF OLD.state = 'PENDING' AND NEW.state = 'IN_FLIGHT' THEN
        IF NEW.attempts <> OLD.attempts + 1 OR NEW.lease_token IS NULL
           OR NEW.lease_token = OLD.lease_token
           OR NEW.lease_expires_at_utc IS NULL OR NEW.lease_expires_at_utc <= clock_timestamp()
           OR NEW.claimed_by IS NULL OR btrim(NEW.claimed_by) = '' THEN
            RAISE EXCEPTION 'Organization Outbox initial lease claim is invalid'
                USING ERRCODE = '23514';
        END IF;
    ELSIF OLD.state = 'IN_FLIGHT' AND NEW.state = 'IN_FLIGHT' THEN
        IF OLD.lease_expires_at_utc > clock_timestamp()
           OR NEW.attempts <> OLD.attempts + 1 OR NEW.lease_token IS NULL
           OR NEW.lease_token = OLD.lease_token
           OR NEW.lease_expires_at_utc IS NULL OR NEW.lease_expires_at_utc <= clock_timestamp()
           OR NEW.claimed_by IS NULL OR btrim(NEW.claimed_by) = '' THEN
            RAISE EXCEPTION 'Organization Outbox expired lease reclaim is invalid'
                USING ERRCODE = '23514';
        END IF;
    ELSIF OLD.state = 'IN_FLIGHT' AND NEW.state = 'PENDING' THEN
        IF NEW.attempts <> OLD.attempts OR NEW.lease_token IS NOT NULL
           OR NEW.lease_expires_at_utc IS NOT NULL OR NEW.claimed_by IS NOT NULL
           OR NEW.last_failure_code IS NULL OR NEW.ack_reference IS NOT NULL
           OR NEW.quarantine_reason IS NOT NULL OR NEW.quarantined_at_utc IS NOT NULL THEN
            RAISE EXCEPTION 'Organization Outbox retry transition is invalid'
                USING ERRCODE = '23514';
        END IF;
    ELSIF OLD.state = 'IN_FLIGHT' AND NEW.state = 'ACKNOWLEDGED' THEN
        IF OLD.lease_expires_at_utc <= clock_timestamp()
           OR NEW.attempts <> OLD.attempts OR NEW.lease_token IS NOT NULL
           OR NEW.lease_expires_at_utc IS NOT NULL OR NEW.claimed_by IS NOT NULL
           OR NEW.ack_reference IS NULL OR btrim(NEW.ack_reference) = ''
           OR NEW.last_failure_code IS NOT NULL OR NEW.quarantine_reason IS NOT NULL
           OR NEW.quarantined_at_utc IS NOT NULL THEN
            RAISE EXCEPTION 'Organization Outbox acknowledgement transition is invalid'
                USING ERRCODE = '23514';
        END IF;
    ELSIF OLD.state = 'IN_FLIGHT' AND NEW.state = 'QUARANTINED' THEN
        IF OLD.lease_expires_at_utc <= clock_timestamp()
           OR NEW.attempts <> OLD.attempts OR NEW.lease_token IS NOT NULL
           OR NEW.lease_expires_at_utc IS NOT NULL OR NEW.claimed_by IS NOT NULL
           OR NEW.ack_reference IS NOT NULL OR NEW.quarantine_reason IS NULL
           OR btrim(NEW.quarantine_reason) = ''
           OR NEW.last_failure_code IS DISTINCT FROM NEW.quarantine_reason
           OR NEW.quarantined_at_utc IS NULL THEN
            RAISE EXCEPTION 'Organization Outbox quarantine transition is invalid'
                USING ERRCODE = '23514';
        END IF;
    ELSE
        RAISE EXCEPTION 'Organization Outbox delivery state transition is not permitted'
            USING ERRCODE = '55000';
    END IF;
    NEW.updated_at_utc := clock_timestamp();
    RETURN NEW;
END;
$function$;
CREATE TRIGGER tr_organization_audit_outbox_delivery_guard_update
BEFORE UPDATE ON organization.audit_outbox_delivery
FOR EACH ROW EXECUTE FUNCTION organization.guard_audit_outbox_delivery_update();
CREATE TRIGGER tr_organization_audit_outbox_delivery_no_delete
BEFORE DELETE ON organization.audit_outbox_delivery
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_audit_outbox_delivery_no_truncate
BEFORE TRUNCATE ON organization.audit_outbox_delivery
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

COMMENT ON TABLE organization.audit_outbox_events IS
    'Immutable source AuditIntent; every First-Run event points to one Migration 0018 History fact.';
COMMENT ON TABLE organization.audit_outbox_delivery IS
    'Mutable at-least-once delivery state; source payload and digest stay immutable.';
COMMENT ON COLUMN organization.audit_outbox_events.audit_stream_id IS
    'Stable Organization AuditStreamId: the Organization root ID.';
COMMENT ON COLUMN organization.audit_outbox_events.correlation_id IS
    'Trusted SetupOperationId from the same first-run operation.';
COMMENT ON COLUMN organization.audit_outbox_events.causation_id IS
    'Explicitly null for these six facts; SetupOperationId is represented by CorrelationId.';
COMMENT ON COLUMN organization.audit_outbox_events.intent_digest IS
    'SHA-256 of canonical AuditEventSubmission ContractVersion 1.0 intent bytes.';

REVOKE ALL ON organization.audit_outbox_events FROM PUBLIC;
REVOKE ALL ON organization.audit_outbox_delivery FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_first_run_audit_outbox_event() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_audit_outbox_delivery_insert() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_audit_outbox_delivery_update() FROM PUBLIC;
