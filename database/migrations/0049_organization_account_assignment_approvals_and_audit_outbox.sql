-- Organization Migration 0049: account assignment maker-checker, command receipts and ordinary AuditIntent/Outbox.
-- Depends on reserved WG-0 slots 0048/0049 (PR #296). No production database is modified by this source migration.
-- Source event payloads remain immutable; only separate delivery state is mutable by the dedicated worker.

-- Migration 0030 bound every Outbox CorrelationId to a first-run SetupOperationId.
-- Ordinary assignment commands use their own CorrelationId, so remove only that
-- setup-only FK. SourceEventId continues to FK immutable Organization History.
ALTER TABLE organization.audit_outbox_events
    DROP CONSTRAINT fk_organization_audit_outbox_first_run_receipt;

DO $drop_existing_event_type_check$
DECLARE
    existing_check_name text;
BEGIN
    SELECT constraint_row.conname
      INTO existing_check_name
      FROM pg_constraint AS constraint_row
     WHERE constraint_row.conrelid = 'organization.audit_outbox_events'::regclass
       AND constraint_row.contype = 'c'
       AND pg_get_constraintdef(constraint_row.oid)
            ILIKE '%event_type_code%'
       AND pg_get_constraintdef(constraint_row.oid)
            ILIKE '%organization.first.run.root.created%'
     ORDER BY length(pg_get_constraintdef(constraint_row.oid)) DESC
     LIMIT 1;

    IF existing_check_name IS NULL THEN
        RAISE EXCEPTION 'Migration 0049 could not identify the Migration 0030 event_type_code allow-list check';
    END IF;

    EXECUTE format(
        'ALTER TABLE organization.audit_outbox_events DROP CONSTRAINT %I',
        existing_check_name);
END;
$drop_existing_event_type_check$;

ALTER TABLE organization.audit_outbox_events
    ADD CONSTRAINT ck_organization_audit_outbox_event_type
    CHECK (event_type_code IN (
        'organization.first.run.root.created',
        'organization.first.run.shop.unit.created',
        'organization.first.run.main.branch.created',
        'organization.first.run.default.warehouse.created',
        'organization.first.run.product.owner.direct.branch.assignment.created',
        'organization.first.run.product.owner.direct.warehouse.assignment.created',
        'organization.account.assignment.approval.requested',
        'organization.account.assignment.approval.approved',
        'organization.account.assignment.approval.rejected',
        'organization.account.assignment.approval.expired',
        'organization.account.branch.assignment.created',
        'organization.account.branch.assignment.changed',
        'organization.account.branch.assignment.revoked',
        'organization.account.warehouse.assignment.created',
        'organization.account.warehouse.assignment.changed',
        'organization.account.warehouse.assignment.revoked'
    ));

-- Migration 0030 intentionally allowed empty metadata only. Ordinary assignment
-- mutations carry one exact approver_account_id when they were second-approved;
-- Product Owner direct mutations and non-decision facts remain empty-metadata.
ALTER TABLE organization.audit_outbox_events
    DROP CONSTRAINT audit_outbox_events_metadata_json_check;

ALTER TABLE organization.audit_outbox_events
    ADD CONSTRAINT ck_organization_audit_outbox_metadata
    CHECK (
        jsonb_typeof(metadata_json) = 'object'
        AND (
            metadata_json = '{}'::jsonb
            OR (
                event_type_code IN (
                    'organization.account.assignment.approval.approved',
                    'organization.account.assignment.approval.rejected',
                    'organization.account.branch.assignment.created',
                    'organization.account.branch.assignment.changed',
                    'organization.account.branch.assignment.revoked',
                    'organization.account.warehouse.assignment.created',
                    'organization.account.warehouse.assignment.changed',
                    'organization.account.warehouse.assignment.revoked'
                )
                AND (metadata_json - 'approver_account_id') = '{}'::jsonb
                AND metadata_json ? 'approver_account_id'
                AND jsonb_typeof(metadata_json -> 'approver_account_id') = 'string'
                AND (metadata_json ->> 'approver_account_id')
                    ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
                AND replace(metadata_json ->> 'approver_account_id', '-', '')
                    <> '00000000000000000000000000000000'
            )
        )
    );

CREATE TABLE organization.account_assignment_approval_requests (
    request_id uuid PRIMARY KEY,
    organization_id uuid NOT NULL
        REFERENCES organization.organizations(organization_id) ON DELETE RESTRICT,
    target_account_id uuid NOT NULL
        CHECK (target_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    assignment_kind text NOT NULL
        CHECK (assignment_kind IN ('BRANCH','WAREHOUSE')),
    action_code text NOT NULL
        CHECK (action_code IN ('GRANT','CHANGE','REVOKE')),
    resource_id uuid NOT NULL
        CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    current_assignment_id uuid NULL
        CHECK (current_assignment_id IS NULL OR current_assignment_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    expected_resource_id uuid NULL
        CHECK (expected_resource_id IS NULL OR expected_resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    requested_by_account_id uuid NOT NULL
        CHECK (requested_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    requested_by_session_id uuid NOT NULL
        CHECK (requested_by_session_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    requested_by_credential_version bigint NOT NULL CHECK (requested_by_credential_version > 0),
    requested_permission_key text NOT NULL
        CHECK (requested_permission_key IN (
            'organization.assignments.create',
            'organization.assignments.change',
            'organization.assignments.revoke'
        )),
    reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 3 AND 500),
    request_correlation_id uuid NOT NULL UNIQUE
        CHECK (request_correlation_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    request_payload_digest bytea NOT NULL CHECK (octet_length(request_payload_digest) = 32),
    status_code text NOT NULL DEFAULT 'PENDING'
        CHECK (status_code IN ('PENDING','APPROVED','REJECTED','EXPIRED')),
    requested_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    expires_at_utc timestamptz NOT NULL,
    decided_by_account_id uuid NULL
        CHECK (decided_by_account_id IS NULL OR decided_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    decision_reason text NULL,
    decision_correlation_id uuid NULL UNIQUE
        CHECK (decision_correlation_id IS NULL OR decision_correlation_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    decision_payload_digest bytea NULL
        CHECK (decision_payload_digest IS NULL OR octet_length(decision_payload_digest) = 32),
    decided_at_utc timestamptz NULL,
    result_assignment_id uuid NULL
        CHECK (result_assignment_id IS NULL OR result_assignment_id <> '00000000-0000-0000-0000-000000000000'::uuid),

    CONSTRAINT ck_organization_assignment_approval_sod
        CHECK (requested_by_account_id <> target_account_id
            AND (decided_by_account_id IS NULL
                OR (decided_by_account_id <> requested_by_account_id
                    AND decided_by_account_id <> target_account_id))),
    CONSTRAINT ck_organization_assignment_approval_expected_state
        CHECK (
            (action_code = 'GRANT'
                AND current_assignment_id IS NULL
                AND expected_resource_id IS NULL)
            OR
            (action_code = 'CHANGE'
                AND current_assignment_id IS NOT NULL
                AND expected_resource_id IS NOT NULL
                AND expected_resource_id <> resource_id)
            OR
            (action_code = 'REVOKE'
                AND current_assignment_id IS NOT NULL
                AND expected_resource_id IS NOT NULL
                AND expected_resource_id = resource_id)
        ),
    CONSTRAINT ck_organization_assignment_approval_permission
        CHECK (
            (action_code = 'GRANT' AND requested_permission_key = 'organization.assignments.create')
            OR (action_code = 'CHANGE' AND requested_permission_key = 'organization.assignments.change')
            OR (action_code = 'REVOKE' AND requested_permission_key = 'organization.assignments.revoke')
        ),
    CONSTRAINT ck_organization_assignment_approval_state_shape
        CHECK (
            (status_code = 'PENDING'
                AND decided_by_account_id IS NULL
                AND decision_reason IS NULL
                AND decision_correlation_id IS NULL
                AND decision_payload_digest IS NULL
                AND decided_at_utc IS NULL
                AND result_assignment_id IS NULL)
            OR
            (status_code = 'APPROVED'
                AND decided_by_account_id IS NOT NULL
                AND decision_reason IS NOT NULL AND length(btrim(decision_reason)) BETWEEN 3 AND 500
                AND decision_correlation_id IS NOT NULL
                AND decision_payload_digest IS NOT NULL
                AND decided_at_utc IS NOT NULL)
            OR
            (status_code = 'REJECTED'
                AND decided_by_account_id IS NOT NULL
                AND decision_reason IS NOT NULL AND length(btrim(decision_reason)) BETWEEN 3 AND 500
                AND decision_correlation_id IS NOT NULL
                AND decision_payload_digest IS NOT NULL
                AND decided_at_utc IS NOT NULL
                AND result_assignment_id IS NULL)
            OR
            (status_code = 'EXPIRED'
                AND decided_by_account_id IS NULL
                AND decision_reason IS NOT NULL AND length(btrim(decision_reason)) BETWEEN 3 AND 500
                AND decision_correlation_id IS NOT NULL
                AND decision_payload_digest IS NOT NULL
                AND decided_at_utc IS NOT NULL
                AND result_assignment_id IS NULL)
        ),
    CONSTRAINT ck_organization_assignment_approval_expiry
        CHECK (expires_at_utc > requested_at_utc)
);

CREATE UNIQUE INDEX ux_organization_assignment_approval_one_pending_kind
    ON organization.account_assignment_approval_requests(target_account_id, assignment_kind)
    WHERE status_code = 'PENDING';
CREATE INDEX ix_organization_assignment_approval_requester
    ON organization.account_assignment_approval_requests(requested_by_account_id, requested_at_utc DESC);
CREATE INDEX ix_organization_assignment_approval_pending
    ON organization.account_assignment_approval_requests(requested_at_utc, request_id)
    WHERE status_code = 'PENDING';

COMMENT ON TABLE organization.account_assignment_approval_requests IS
    'Mutable request state with immutable request identity/payload. A non-Owner maker cannot approve; the approver must differ from both maker and target Account.';

CREATE FUNCTION organization.guard_account_assignment_approval_request()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    expected_resource_active boolean;
    expected_assignment_active boolean;
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'Organization assignment approval requests cannot be physically deleted'
            USING ERRCODE = '55000';
    END IF;

    IF TG_OP = 'INSERT' THEN
        IF NEW.status_code <> 'PENDING'
           OR NEW.decided_by_account_id IS NOT NULL
           OR NEW.decision_reason IS NOT NULL
           OR NEW.decision_correlation_id IS NOT NULL
           OR NEW.decision_payload_digest IS NOT NULL
           OR NEW.decided_at_utc IS NOT NULL
           OR NEW.result_assignment_id IS NOT NULL
           OR NEW.requested_by_account_id = NEW.target_account_id THEN
            RAISE EXCEPTION 'Organization assignment approval request must start as a non-self PENDING request'
                USING ERRCODE = '23514';
        END IF;

        IF NEW.assignment_kind = 'BRANCH' THEN
            SELECT EXISTS (
                SELECT 1 FROM organization.branches branch
                 WHERE branch.branch_id = NEW.resource_id
                   AND branch.organization_id = NEW.organization_id
                   AND branch.lifecycle_state = 'ACTIVE'
            ) INTO expected_resource_active;

            IF NEW.action_code IN ('CHANGE','REVOKE') THEN
                SELECT EXISTS (
                    SELECT 1 FROM organization.account_branch_assignments assignment
                     WHERE assignment.assignment_id = NEW.current_assignment_id
                       AND assignment.account_id = NEW.target_account_id
                       AND assignment.branch_id = NEW.expected_resource_id
                       AND assignment.lifecycle_state = 'ACTIVE'
                       AND assignment.revoked_at_utc IS NULL
                ) INTO expected_assignment_active;
            ELSE
                expected_assignment_active := true;
            END IF;
        ELSE
            SELECT EXISTS (
                SELECT 1
                  FROM organization.warehouses warehouse
                  JOIN organization.branches branch
                    ON branch.branch_id = warehouse.branch_id
                 WHERE warehouse.warehouse_id = NEW.resource_id
                   AND warehouse.organization_id = NEW.organization_id
                   AND warehouse.lifecycle_state = 'ACTIVE'
                   AND branch.organization_id = NEW.organization_id
                   AND branch.lifecycle_state = 'ACTIVE'
            ) INTO expected_resource_active;

            IF NEW.action_code IN ('CHANGE','REVOKE') THEN
                SELECT EXISTS (
                    SELECT 1
                      FROM organization.account_warehouse_assignments assignment
                      JOIN organization.warehouses warehouse
                        ON warehouse.warehouse_id = assignment.warehouse_id
                      JOIN organization.branches branch
                        ON branch.branch_id = warehouse.branch_id
                     WHERE assignment.assignment_id = NEW.current_assignment_id
                       AND assignment.account_id = NEW.target_account_id
                       AND assignment.warehouse_id = NEW.expected_resource_id
                       AND assignment.lifecycle_state = 'ACTIVE'
                       AND assignment.revoked_at_utc IS NULL
                       AND warehouse.lifecycle_state = 'ACTIVE'
                       AND branch.lifecycle_state = 'ACTIVE'
                ) INTO expected_assignment_active;
            ELSE
                expected_assignment_active := true;
            END IF;
        END IF;

        IF NOT expected_resource_active OR NOT expected_assignment_active THEN
            RAISE EXCEPTION 'Organization assignment request resource or expected current assignment is not active and exact'
                USING ERRCODE = '23514';
        END IF;
        RETURN NEW;
    END IF;

    IF NEW.request_id IS DISTINCT FROM OLD.request_id
       OR NEW.organization_id IS DISTINCT FROM OLD.organization_id
       OR NEW.target_account_id IS DISTINCT FROM OLD.target_account_id
       OR NEW.assignment_kind IS DISTINCT FROM OLD.assignment_kind
       OR NEW.action_code IS DISTINCT FROM OLD.action_code
       OR NEW.resource_id IS DISTINCT FROM OLD.resource_id
       OR NEW.current_assignment_id IS DISTINCT FROM OLD.current_assignment_id
       OR NEW.expected_resource_id IS DISTINCT FROM OLD.expected_resource_id
       OR NEW.requested_by_account_id IS DISTINCT FROM OLD.requested_by_account_id
       OR NEW.requested_by_session_id IS DISTINCT FROM OLD.requested_by_session_id
       OR NEW.requested_by_credential_version IS DISTINCT FROM OLD.requested_by_credential_version
       OR NEW.requested_permission_key IS DISTINCT FROM OLD.requested_permission_key
       OR NEW.reason IS DISTINCT FROM OLD.reason
       OR NEW.request_correlation_id IS DISTINCT FROM OLD.request_correlation_id
       OR NEW.request_payload_digest IS DISTINCT FROM OLD.request_payload_digest
       OR NEW.requested_at_utc IS DISTINCT FROM OLD.requested_at_utc
       OR NEW.expires_at_utc IS DISTINCT FROM OLD.expires_at_utc THEN
        RAISE EXCEPTION 'Organization assignment approval request identity and payload are immutable'
            USING ERRCODE = '55000';
    END IF;

    IF OLD.status_code <> 'PENDING'
       OR NEW.status_code NOT IN ('APPROVED','REJECTED','EXPIRED')
       OR NEW.status_code = OLD.status_code THEN
        RAISE EXCEPTION 'Organization assignment approval request permits only one terminal transition from PENDING'
            USING ERRCODE = '55000';
    END IF;

    IF NEW.status_code IN ('APPROVED','REJECTED')
       AND (NEW.decided_by_account_id IS NULL
            OR NEW.decided_by_account_id = NEW.requested_by_account_id
            OR NEW.decided_by_account_id = NEW.target_account_id) THEN
        RAISE EXCEPTION 'Second approver must differ from the request maker and target Account'
            USING ERRCODE = '23514';
    END IF;

    IF NEW.decision_reason IS NULL
       OR length(btrim(NEW.decision_reason)) NOT BETWEEN 3 AND 500
       OR NEW.decision_correlation_id IS NULL
       OR NEW.decision_payload_digest IS NULL
       OR NEW.decided_at_utc IS NULL THEN
        RAISE EXCEPTION 'Organization assignment decision requires reason, idempotency evidence and UTC timestamp'
            USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
END;
$function$;

CREATE TRIGGER tr_organization_assignment_approval_request_guard
BEFORE INSERT OR UPDATE OR DELETE ON organization.account_assignment_approval_requests
FOR EACH ROW EXECUTE FUNCTION organization.guard_account_assignment_approval_request();
CREATE TRIGGER tr_organization_assignment_approval_request_no_truncate
BEFORE TRUNCATE ON organization.account_assignment_approval_requests
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TABLE organization.account_assignment_command_receipts (
    correlation_id uuid PRIMARY KEY
        CHECK (correlation_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    request_id uuid NOT NULL
        REFERENCES organization.account_assignment_approval_requests(request_id) ON DELETE RESTRICT,
    actor_account_id uuid NOT NULL
        CHECK (actor_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    command_code text NOT NULL CHECK (command_code IN ('REQUEST','APPROVE','REJECT')),
    payload_digest bytea NOT NULL CHECK (octet_length(payload_digest) = 32),
    result_status_code text NOT NULL CHECK (result_status_code IN ('PENDING','APPROVED','REJECTED','EXPIRED')),
    created_at_utc timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE INDEX ix_organization_assignment_command_receipts_request
    ON organization.account_assignment_command_receipts(request_id, created_at_utc);

CREATE FUNCTION organization.guard_account_assignment_command_receipt()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
BEGIN
    IF TG_OP <> 'INSERT' THEN
        RAISE EXCEPTION 'Organization assignment command receipts are append-only'
            USING ERRCODE = '55000';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE TRIGGER tr_organization_assignment_command_receipts_immutable
BEFORE UPDATE OR DELETE ON organization.account_assignment_command_receipts
FOR EACH ROW EXECUTE FUNCTION organization.guard_account_assignment_command_receipt();
CREATE TRIGGER tr_organization_assignment_command_receipts_no_truncate
BEFORE TRUNCATE ON organization.account_assignment_command_receipts
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

-- Migration 0030 allowed only six first-run EventTypes and required empty metadata.
-- This replacement accepts the separately reserved ordinary assignment EventTypes
-- and binds the second approver identity into the minimal approved metadata envelope.
CREATE OR REPLACE FUNCTION organization.guard_first_run_audit_outbox_event()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    source_fact organization.relationship_history%ROWTYPE;
    expected_event_type text;
    expected_resource_kind smallint;
    root_stream_id uuid;
    active_organization_ids uuid[];
    is_first_run boolean;
    expected_metadata jsonb;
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
        WHEN 'organization.account.assignment.approval.requested' THEN 'organization.account.assignment.approval.requested'
        WHEN 'organization.account.assignment.approval.approved' THEN 'organization.account.assignment.approval.approved'
        WHEN 'organization.account.assignment.approval.rejected' THEN 'organization.account.assignment.approval.rejected'
        WHEN 'organization.account.assignment.approval.expired' THEN 'organization.account.assignment.approval.expired'
        WHEN 'organization.account.branch.assignment.created' THEN 'organization.account.branch.assignment.created'
        WHEN 'organization.account.branch.assignment.changed' THEN 'organization.account.branch.assignment.changed'
        WHEN 'organization.account.branch.assignment.revoked' THEN 'organization.account.branch.assignment.revoked'
        WHEN 'organization.account.warehouse.assignment.created' THEN 'organization.account.warehouse.assignment.created'
        WHEN 'organization.account.warehouse.assignment.changed' THEN 'organization.account.warehouse.assignment.changed'
        WHEN 'organization.account.warehouse.assignment.revoked' THEN 'organization.account.warehouse.assignment.revoked'
        ELSE NULL END;

    expected_resource_kind := CASE source_fact.operation_code
        WHEN 'organization.first.run.created' THEN 1
        WHEN 'organization.unit.first.run.created' THEN 2
        WHEN 'organization.branch.first.run.created' THEN 5
        WHEN 'organization.warehouse.first.run.created' THEN 6
        WHEN 'organization.assignment.branch.first.run.created' THEN 8
        WHEN 'organization.assignment.warehouse.first.run.created' THEN 9
        WHEN 'organization.account.assignment.approval.requested' THEN 1
        WHEN 'organization.account.assignment.approval.approved' THEN 1
        WHEN 'organization.account.assignment.approval.rejected' THEN 1
        WHEN 'organization.account.assignment.approval.expired' THEN 1
        WHEN 'organization.account.branch.assignment.created' THEN 8
        WHEN 'organization.account.branch.assignment.changed' THEN 8
        WHEN 'organization.account.branch.assignment.revoked' THEN 8
        WHEN 'organization.account.warehouse.assignment.created' THEN 9
        WHEN 'organization.account.warehouse.assignment.changed' THEN 9
        WHEN 'organization.account.warehouse.assignment.revoked' THEN 9
        ELSE NULL END;

    IF expected_event_type IS NULL
       OR NEW.event_type_code IS DISTINCT FROM expected_event_type
       OR source_fact.resource_kind IS DISTINCT FROM expected_resource_kind THEN
        RAISE EXCEPTION 'Organization Outbox event/resource mapping is invalid'
            USING ERRCODE = '23514';
    END IF;

    is_first_run := source_fact.operation_code IN (
        'organization.first.run.created',
        'organization.unit.first.run.created',
        'organization.branch.first.run.created',
        'organization.warehouse.first.run.created',
        'organization.assignment.branch.first.run.created',
        'organization.assignment.warehouse.first.run.created'
    );

    IF is_first_run THEN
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
            RAISE EXCEPTION 'First-run AuditStreamId must equal its exact Organization root ID'
                USING ERRCODE = '23514';
        END IF;
    ELSE
        SELECT array_agg(organization_id ORDER BY organization_id)
          INTO active_organization_ids
          FROM (
              SELECT organization_id
                FROM organization.organizations
               WHERE status_code = 'ACTIVE'
               ORDER BY organization_id
               FOR SHARE
          ) locked_organizations;

        IF COALESCE(cardinality(active_organization_ids), 0) <> 1
           OR NEW.audit_stream_id IS DISTINCT FROM active_organization_ids[1] THEN
            RAISE EXCEPTION 'Ordinary Organization Outbox requires the single active Organization stream'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    IF NEW.source_module_code IS DISTINCT FROM 'organization'
       OR NEW.actor_type_code IS DISTINCT FROM 'account'
       OR NEW.actor_id IS DISTINCT FROM source_fact.actor_account_id
       OR NEW.correlation_id IS DISTINCT FROM source_fact.correlation_id
       OR NEW.occurred_at_utc IS DISTINCT FROM source_fact.occurred_at_utc
       OR NEW.outcome_code IS DISTINCT FROM 'succeeded'
       OR NEW.causation_id IS NOT NULL
       OR NEW.contract_version IS DISTINCT FROM '1.0'
       OR NEW.schema_version <> 1
       OR NEW.canonicalization_version <> 1
       OR NEW.hash_algorithm_code IS DISTINCT FROM 'SHA-256' THEN
        RAISE EXCEPTION 'Organization Outbox envelope does not match History evidence'
            USING ERRCODE = '23514';
    END IF;

    IF source_fact.subject_account_id IS NULL THEN
        IF NEW.subject_type_code IS NOT NULL OR NEW.subject_id IS NOT NULL THEN
            RAISE EXCEPTION 'Organization Outbox subject must match its History fact'
                USING ERRCODE = '23514';
        END IF;
    ELSE
        IF NEW.subject_type_code IS DISTINCT FROM 'account'
           OR NEW.subject_id IS DISTINCT FROM source_fact.subject_account_id THEN
            RAISE EXCEPTION 'Organization Outbox Account subject must match its History fact'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    IF source_fact.approver_account_id IS NULL THEN
        expected_metadata := '{}'::jsonb;
    ELSE
        expected_metadata := jsonb_build_object(
            'approver_account_id', source_fact.approver_account_id::text);
    END IF;
    IF NEW.metadata_json IS DISTINCT FROM expected_metadata THEN
        RAISE EXCEPTION 'Organization Outbox metadata must match the minimal History approver attribution'
            USING ERRCODE = '23514';
    END IF;

    IF source_fact.operation_code IN (
        'organization.assignment.branch.first.run.created',
        'organization.assignment.warehouse.first.run.created'
    ) THEN
        IF source_fact.approval_mode <> 3
           OR source_fact.subject_account_id IS DISTINCT FROM source_fact.actor_account_id
           OR source_fact.approver_account_id IS NOT NULL THEN
            RAISE EXCEPTION 'First-run Product Owner assignment attribution is invalid'
                USING ERRCODE = '23514';
        END IF;
    ELSIF source_fact.operation_code IN (
        'organization.first.run.created',
        'organization.unit.first.run.created',
        'organization.branch.first.run.created',
        'organization.warehouse.first.run.created'
    ) THEN
        IF source_fact.approval_mode <> 1
           OR source_fact.subject_account_id IS NOT NULL
           OR source_fact.approver_account_id IS NOT NULL THEN
            RAISE EXCEPTION 'First-run resource facts cannot carry subject or approver attribution'
                USING ERRCODE = '23514';
        END IF;
    ELSIF source_fact.operation_code = 'organization.account.assignment.approval.requested' THEN
        IF source_fact.approval_mode <> 1
           OR source_fact.subject_account_id IS NULL
           OR source_fact.approver_account_id IS NOT NULL THEN
            RAISE EXCEPTION 'Assignment approval request must carry target subject and no second approver'
                USING ERRCODE = '23514';
        END IF;
    ELSIF source_fact.operation_code = 'organization.account.assignment.approval.expired' THEN
        IF source_fact.approval_mode <> 1
           OR source_fact.subject_account_id IS NULL
           OR source_fact.approver_account_id IS NOT NULL THEN
            RAISE EXCEPTION 'Expired assignment request must carry its target subject and no second approver'
                USING ERRCODE = '23514';
        END IF;
    ELSIF source_fact.operation_code IN (
        'organization.account.assignment.approval.approved',
        'organization.account.assignment.approval.rejected'
    ) THEN
        IF source_fact.approval_mode <> 2
           OR source_fact.subject_account_id IS NULL
           OR source_fact.approver_account_id IS NULL
           OR source_fact.approver_account_id IN (
               source_fact.actor_account_id, source_fact.subject_account_id)
            OR NEW.metadata_json IS DISTINCT FROM jsonb_build_object(
                'approver_account_id', source_fact.approver_account_id::text) THEN
            RAISE EXCEPTION 'Assignment approval decision must carry a distinct second approver'
                USING ERRCODE = '23514';
        END IF;
    ELSE
        IF NOT (
            (source_fact.approval_mode = 2
                AND source_fact.approver_account_id IS NOT NULL
                AND source_fact.approver_account_id <> source_fact.actor_account_id
                AND source_fact.approver_account_id <> source_fact.subject_account_id)
            OR
            (source_fact.approval_mode = 3
                AND source_fact.approver_account_id IS NULL)
        ) OR source_fact.subject_account_id IS NULL THEN
            RAISE EXCEPTION 'Organization assignment operation requires Product Owner direct or distinct second-approver evidence'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    RETURN NEW;
END;
$function$;

ALTER TABLE organization.account_assignment_approval_requests OWNER TO mdgsm_schema_owner;
ALTER TABLE organization.account_assignment_command_receipts OWNER TO mdgsm_schema_owner;
ALTER FUNCTION organization.guard_account_assignment_approval_request() OWNER TO mdgsm_schema_owner;
ALTER FUNCTION organization.guard_account_assignment_command_receipt() OWNER TO mdgsm_schema_owner;
ALTER FUNCTION organization.guard_first_run_audit_outbox_event() OWNER TO mdgsm_schema_owner;

REVOKE ALL ON TABLE
    organization.account_assignment_approval_requests,
    organization.account_assignment_command_receipts
FROM PUBLIC;

REVOKE ALL ON FUNCTION organization.guard_account_assignment_approval_request() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_account_assignment_command_receipt() FROM PUBLIC;

