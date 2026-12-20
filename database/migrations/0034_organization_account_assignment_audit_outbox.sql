-- Organization Migration 0034: Account assignment lifecycle Audit/Outbox.
-- Additive fix-forward only. Migration 0030 remains immutable; First-Run correlation
-- receipts are enforced by the trigger while ordinary assignment operations use their
-- immutable Organization History correlation IDs.

ALTER TABLE organization.audit_outbox_events
    DROP CONSTRAINT audit_outbox_events_event_type_code_check,
    DROP CONSTRAINT fk_organization_audit_outbox_first_run_receipt;

ALTER TABLE organization.audit_outbox_events
    ADD CONSTRAINT ck_organization_audit_outbox_event_type_code CHECK (event_type_code IN (
        'organization.first.run.root.created',
        'organization.first.run.shop.unit.created',
        'organization.first.run.main.branch.created',
        'organization.first.run.default.warehouse.created',
        'organization.first.run.product.owner.direct.branch.assignment.created',
        'organization.first.run.product.owner.direct.warehouse.assignment.created',
        'organization.account.branch.assignment.created',
        'organization.account.branch.assignment.revoked',
        'organization.account.warehouse.assignment.created',
        'organization.account.warehouse.assignment.revoked'
    ));

DROP TRIGGER tr_organization_audit_outbox_events_validate_source
    ON organization.audit_outbox_events;

CREATE FUNCTION organization.guard_organization_audit_outbox_event()
RETURNS trigger LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    source_fact organization.relationship_history%ROWTYPE;
    expected_event_type text;
    expected_resource_kind smallint;
    root_stream_id uuid;
    active_root_count integer;
    recorded_resource_id text;
    branch_assignment organization.account_branch_assignments%ROWTYPE;
    warehouse_assignment organization.account_warehouse_assignments%ROWTYPE;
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
        WHEN 'organization.account.branch.assignment.created' THEN 'organization.account.branch.assignment.created'
        WHEN 'organization.account.branch.assignment.revoked' THEN 'organization.account.branch.assignment.revoked'
        WHEN 'organization.account.warehouse.assignment.created' THEN 'organization.account.warehouse.assignment.created'
        WHEN 'organization.account.warehouse.assignment.revoked' THEN 'organization.account.warehouse.assignment.revoked'
        ELSE NULL END;
    expected_resource_kind := CASE source_fact.operation_code
        WHEN 'organization.first.run.created' THEN 1
        WHEN 'organization.unit.first.run.created' THEN 2
        WHEN 'organization.branch.first.run.created' THEN 5
        WHEN 'organization.warehouse.first.run.created' THEN 6
        WHEN 'organization.assignment.branch.first.run.created' THEN 8
        WHEN 'organization.assignment.warehouse.first.run.created' THEN 9
        WHEN 'organization.account.branch.assignment.created' THEN 8
        WHEN 'organization.account.branch.assignment.revoked' THEN 8
        WHEN 'organization.account.warehouse.assignment.created' THEN 9
        WHEN 'organization.account.warehouse.assignment.revoked' THEN 9
        ELSE NULL END;

    IF expected_event_type IS NULL
       OR NEW.event_type_code IS DISTINCT FROM expected_event_type
       OR source_fact.resource_kind IS DISTINCT FROM expected_resource_kind THEN
        RAISE EXCEPTION 'Organization Outbox event/resource mapping is invalid'
            USING ERRCODE = '23514';
    END IF;

    IF source_fact.operation_code IN (
        'organization.first.run.created',
        'organization.unit.first.run.created',
        'organization.branch.first.run.created',
        'organization.warehouse.first.run.created',
        'organization.assignment.branch.first.run.created',
        'organization.assignment.warehouse.first.run.created'
    ) THEN
        SELECT resource_id INTO root_stream_id
          FROM organization.relationship_history
         WHERE correlation_id = source_fact.correlation_id
           AND operation_code = 'organization.first.run.created'
         ORDER BY event_id LIMIT 1;

        IF root_stream_id IS NULL
           OR NOT EXISTS (
               SELECT 1
                 FROM organization.first_run_receipts
                WHERE setup_operation_id = source_fact.correlation_id
           )
           OR EXISTS (
               SELECT 1 FROM organization.relationship_history
                WHERE correlation_id = source_fact.correlation_id
                  AND operation_code = 'organization.first.run.created'
                  AND resource_id <> root_stream_id
           ) THEN
            RAISE EXCEPTION 'First-Run Outbox facts must reference one completed setup receipt and Organization root'
                USING ERRCODE = '23514';
        END IF;
    ELSE
        SELECT count(*)::integer,
               (array_agg(organization_id ORDER BY organization_id))[1]
          INTO active_root_count, root_stream_id
          FROM organization.organizations
         WHERE status_code = 'ACTIVE';
        IF active_root_count <> 1 OR root_stream_id IS NULL THEN
            RAISE EXCEPTION 'Assignment Outbox facts require exactly one active Organization root'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    IF NEW.audit_stream_id IS DISTINCT FROM root_stream_id
       OR NEW.source_module_code IS DISTINCT FROM 'organization'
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
            RAISE EXCEPTION 'First-Run Product Owner assignment attribution is invalid'
                USING ERRCODE = '23514';
        END IF;
    ELSIF source_fact.operation_code IN (
        'organization.account.branch.assignment.created',
        'organization.account.branch.assignment.revoked',
        'organization.account.warehouse.assignment.created',
        'organization.account.warehouse.assignment.revoked'
    ) THEN
        IF source_fact.subject_account_id IS NULL
           OR NEW.subject_type_code IS DISTINCT FROM 'account'
           OR NEW.subject_id IS DISTINCT FROM source_fact.subject_account_id
           OR NOT (
               (source_fact.approval_mode = 3 AND source_fact.approver_account_id IS NULL)
               OR
               (source_fact.approval_mode = 2
                AND source_fact.approver_account_id IS NOT NULL
                AND source_fact.approver_account_id <> source_fact.actor_account_id
                AND source_fact.approver_account_id <> source_fact.subject_account_id)
           ) THEN
            RAISE EXCEPTION 'Account assignment maker/approver attribution is invalid'
                USING ERRCODE = '23514';
        END IF;

        IF source_fact.operation_code = 'organization.account.branch.assignment.created' THEN
            SELECT after_value INTO recorded_resource_id
              FROM organization.relationship_history_changes
             WHERE event_id = source_fact.event_id AND field_code = 12;
            SELECT * INTO branch_assignment
              FROM organization.account_branch_assignments
             WHERE assignment_id = source_fact.resource_id;
            IF NOT FOUND
               OR branch_assignment.account_id IS DISTINCT FROM source_fact.subject_account_id
               OR branch_assignment.branch_id::text IS DISTINCT FROM recorded_resource_id
               OR branch_assignment.lifecycle_state IS DISTINCT FROM 'ACTIVE'
               OR branch_assignment.row_version <> 1
               OR branch_assignment.assigned_by_account_id IS DISTINCT FROM source_fact.actor_account_id
               OR branch_assignment.assigned_at_utc IS DISTINCT FROM source_fact.occurred_at_utc
               OR branch_assignment.assignment_reason IS DISTINCT FROM source_fact.reason
               OR branch_assignment.correlation_id IS DISTINCT FROM source_fact.correlation_id
               OR source_fact.aggregate_version <> 1 THEN
                RAISE EXCEPTION 'Branch assignment creation Outbox does not match the persisted assignment'
                    USING ERRCODE = '23514';
            END IF;
        ELSIF source_fact.operation_code = 'organization.account.branch.assignment.revoked' THEN
            SELECT * INTO branch_assignment
              FROM organization.account_branch_assignments
             WHERE assignment_id = source_fact.resource_id;
            IF NOT FOUND
               OR branch_assignment.account_id IS DISTINCT FROM source_fact.subject_account_id
               OR branch_assignment.lifecycle_state IS DISTINCT FROM 'REVOKED'
               OR branch_assignment.row_version <> source_fact.aggregate_version
               OR branch_assignment.revoked_by_account_id IS DISTINCT FROM source_fact.actor_account_id
               OR branch_assignment.revoked_at_utc IS DISTINCT FROM source_fact.occurred_at_utc
               OR branch_assignment.revocation_reason IS DISTINCT FROM source_fact.reason
               OR branch_assignment.assigned_by_account_id IS NULL
               OR branch_assignment.assigned_at_utc > source_fact.occurred_at_utc
               OR branch_assignment.correlation_id IS DISTINCT FROM source_fact.correlation_id THEN
                RAISE EXCEPTION 'Branch assignment revocation Outbox does not match the persisted assignment'
                    USING ERRCODE = '23514';
            END IF;
        ELSIF source_fact.operation_code = 'organization.account.warehouse.assignment.created' THEN
            SELECT after_value INTO recorded_resource_id
              FROM organization.relationship_history_changes
             WHERE event_id = source_fact.event_id AND field_code = 13;
            SELECT * INTO warehouse_assignment
              FROM organization.account_warehouse_assignments
             WHERE assignment_id = source_fact.resource_id;
            IF NOT FOUND
               OR warehouse_assignment.account_id IS DISTINCT FROM source_fact.subject_account_id
               OR warehouse_assignment.warehouse_id::text IS DISTINCT FROM recorded_resource_id
               OR warehouse_assignment.lifecycle_state IS DISTINCT FROM 'ACTIVE'
               OR warehouse_assignment.row_version <> 1
               OR warehouse_assignment.assigned_by_account_id IS DISTINCT FROM source_fact.actor_account_id
               OR warehouse_assignment.assigned_at_utc IS DISTINCT FROM source_fact.occurred_at_utc
               OR warehouse_assignment.assignment_reason IS DISTINCT FROM source_fact.reason
               OR warehouse_assignment.correlation_id IS DISTINCT FROM source_fact.correlation_id
               OR source_fact.aggregate_version <> 1 THEN
                RAISE EXCEPTION 'Warehouse assignment creation Outbox does not match the persisted assignment'
                    USING ERRCODE = '23514';
            END IF;
        ELSE
            SELECT * INTO warehouse_assignment
              FROM organization.account_warehouse_assignments
             WHERE assignment_id = source_fact.resource_id;
            IF NOT FOUND
               OR warehouse_assignment.account_id IS DISTINCT FROM source_fact.subject_account_id
               OR warehouse_assignment.lifecycle_state IS DISTINCT FROM 'REVOKED'
               OR warehouse_assignment.row_version <> source_fact.aggregate_version
               OR warehouse_assignment.revoked_by_account_id IS DISTINCT FROM source_fact.actor_account_id
               OR warehouse_assignment.revoked_at_utc IS DISTINCT FROM source_fact.occurred_at_utc
               OR warehouse_assignment.revocation_reason IS DISTINCT FROM source_fact.reason
               OR warehouse_assignment.assigned_by_account_id IS NULL
               OR warehouse_assignment.assigned_at_utc > source_fact.occurred_at_utc
               OR warehouse_assignment.correlation_id IS DISTINCT FROM source_fact.correlation_id THEN
                RAISE EXCEPTION 'Warehouse assignment revocation Outbox does not match the persisted assignment'
                    USING ERRCODE = '23514';
            END IF;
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
FOR EACH ROW EXECUTE FUNCTION organization.guard_organization_audit_outbox_event();

-- First-Run Outbox rows are enqueued before the final OrganizationCreated receipt
-- in the same transaction. Enforce the receipt at commit, not in the BEFORE INSERT
-- trigger, so the accepted atomic insert ordering remains possible.
CREATE FUNCTION organization.assert_first_run_audit_outbox_receipt()
RETURNS trigger LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    source_operation text;
BEGIN
    SELECT operation_code INTO source_operation
      FROM organization.relationship_history
     WHERE event_id = NEW.source_event_id;

    IF source_operation IN (
        'organization.first.run.created',
        'organization.unit.first.run.created',
        'organization.branch.first.run.created',
        'organization.warehouse.first.run.created',
        'organization.assignment.branch.first.run.created',
        'organization.assignment.warehouse.first.run.created'
    )
       AND NOT EXISTS (
           SELECT 1
             FROM organization.first_run_receipts
            WHERE setup_operation_id = NEW.correlation_id
       ) THEN
        RAISE EXCEPTION 'First-Run Audit Outbox event requires the final OrganizationCreated receipt'
            USING ERRCODE = '23503';
    END IF;
    RETURN NULL;
END;
$function$;

CREATE CONSTRAINT TRIGGER tr_organization_audit_outbox_first_run_receipt
AFTER INSERT ON organization.audit_outbox_events
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION organization.assert_first_run_audit_outbox_receipt();

COMMENT ON TABLE organization.audit_outbox_events IS
    'Immutable source AuditIntent for Organization First-Run and account Branch/Warehouse assignment lifecycle facts.';
COMMENT ON COLUMN organization.audit_outbox_events.correlation_id IS
    'The exact CorrelationId of the source Organization History fact. First-Run events additionally prove a SetupOperationId receipt.';

REVOKE ALL ON FUNCTION organization.guard_organization_audit_outbox_event() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_first_run_audit_outbox_receipt() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_first_run_audit_outbox_event() FROM PUBLIC;
