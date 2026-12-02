-- MD-Gsm Organization Migration 0018
-- Scope: append-only relationship history, resource-scoped Legal Hold evidence,
-- and versioned retention classification/schedule/trigger evidence only.
-- Excludes Organization core resources (0019/0020), source Outbox, grants,
-- production principals, disposal, and runtime activation.

CREATE SCHEMA IF NOT EXISTS organization;
COMMENT ON SCHEMA organization IS
  'Organization-owned records. Migration 0018 installs relationship history, Legal Hold and Retention evidence only.';

CREATE FUNCTION organization.reject_immutable_row_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
BEGIN
    RAISE EXCEPTION 'Organization evidence table %.% is append-only; % is prohibited',
        TG_TABLE_SCHEMA, TG_TABLE_NAME, TG_OP
        USING ERRCODE = '55000';
END;
$function$;

CREATE FUNCTION organization.reject_immutable_truncate()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
BEGIN
    RAISE EXCEPTION 'Organization evidence table %.% is append-only; TRUNCATE is prohibited',
        TG_TABLE_SCHEMA, TG_TABLE_NAME
        USING ERRCODE = '55000';
END;
$function$;

-- ---------------------------------------------------------------------------
-- 1. Append-only relationship history
-- ---------------------------------------------------------------------------

CREATE TABLE organization.relationship_history (
    event_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    actor_account_id uuid NOT NULL CHECK (actor_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    subject_account_id uuid NULL CHECK (subject_account_id IS NULL OR subject_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    approver_account_id uuid NULL CHECK (approver_account_id IS NULL OR approver_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    approval_mode smallint NOT NULL CHECK (approval_mode BETWEEN 1 AND 3),
    operation_code text NOT NULL CHECK (operation_code ~ '^[a-z][a-z0-9]*(\.[a-z][a-z0-9]*)+$'),
    reason text NOT NULL CHECK (btrim(reason) <> ''),
    occurred_at_utc timestamptz NOT NULL,
    effective_at_utc timestamptz NOT NULL,
    aggregate_version bigint NOT NULL CHECK (aggregate_version > 0),
    idempotency_key text NOT NULL CHECK (btrim(idempotency_key) <> ''),
    correlation_id uuid NOT NULL CHECK (correlation_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT uq_organization_history_resource_version
        UNIQUE (resource_kind, resource_id, aggregate_version),
    CONSTRAINT uq_organization_history_resource_idempotency
        UNIQUE (resource_kind, resource_id, idempotency_key),
    CONSTRAINT ck_organization_history_approval
        CHECK (
            (approval_mode = 1 AND approver_account_id IS NULL)
            OR
            (approval_mode = 2 AND approver_account_id IS NOT NULL
                AND approver_account_id <> actor_account_id
                AND (subject_account_id IS NULL OR approver_account_id <> subject_account_id))
            OR
            (approval_mode = 3 AND approver_account_id IS NULL
                AND resource_kind IN (8, 9)
                AND subject_account_id IS NOT NULL)
        )
);

COMMENT ON TABLE organization.relationship_history IS
  'Append-only Organization-owned relationship transitions. Account UUIDs are opaque references; no cross-schema IdentityAccess FK is created.';
COMMENT ON COLUMN organization.relationship_history.approval_mode IS
  '1=NOT_REQUIRED, 2=DISTINCT_SECOND_APPROVER, 3=PRODUCT_OWNER_DIRECT.';
COMMENT ON COLUMN organization.relationship_history.resource_kind IS
  'OrganizationResourceKind: 1 Organization, 2 OrganizationUnit, 3 Employee, 4 Employment, 5 Branch, 6 Warehouse, 7 StorageLocation, 8 AccountBranchAssignment, 9 AccountWarehouseAssignment.';

CREATE INDEX ix_organization_history_resource_version
    ON organization.relationship_history
       (resource_kind, resource_id, aggregate_version DESC, event_id);
CREATE INDEX ix_organization_history_actor_time
    ON organization.relationship_history (actor_account_id, occurred_at_utc DESC, event_id);

CREATE TABLE organization.relationship_history_changes (
    event_id uuid NOT NULL
        REFERENCES organization.relationship_history(event_id) ON DELETE RESTRICT,
    field_code smallint NOT NULL CHECK (field_code BETWEEN 1 AND 16),
    before_value text NULL,
    after_value text NULL,
    PRIMARY KEY (event_id, field_code),
    CONSTRAINT ck_organization_history_change_is_real
        CHECK (
            (before_value IS NOT NULL OR after_value IS NOT NULL)
            AND before_value IS DISTINCT FROM after_value
        )
);

COMMENT ON TABLE organization.relationship_history_changes IS
  'Typed scalar before/after values for one history event. Field codes 1..16 match OrganizationHistoryField.';

CREATE FUNCTION organization.assert_relationship_history_has_changes()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_event_id uuid;
BEGIN
    v_event_id := NEW.event_id;
    IF NOT EXISTS (
        SELECT 1
        FROM organization.relationship_history_changes c
        WHERE c.event_id = v_event_id
    ) THEN
        RAISE EXCEPTION 'Organization history event % requires at least one change row', v_event_id
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$function$;

CREATE CONSTRAINT TRIGGER ct_organization_history_requires_changes
AFTER INSERT ON organization.relationship_history
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION organization.assert_relationship_history_has_changes();

-- ---------------------------------------------------------------------------
-- 2. Resource-scoped Legal Hold case snapshot and immutable decision ledger
-- ---------------------------------------------------------------------------

CREATE TABLE organization.legal_hold_cases (
    hold_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    requested_by_account_id uuid NOT NULL
        CHECK (requested_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    reason text NOT NULL CHECK (btrim(reason) <> ''),
    request_evidence_reference text NOT NULL CHECK (btrim(request_evidence_reference) <> ''),
    idempotency_key text NOT NULL CHECK (btrim(idempotency_key) <> ''),
    requested_at_utc timestamptz NOT NULL,
    state smallint NOT NULL DEFAULT 1 CHECK (state BETWEEN 1 AND 5),
    case_version bigint NOT NULL DEFAULT 1 CHECK (case_version > 0),
    CONSTRAINT uq_organization_legal_hold_idempotency
        UNIQUE (resource_kind, resource_id, idempotency_key),
    CONSTRAINT ck_organization_legal_hold_initial_state
        CHECK (case_version <> 1 OR state = 1)
);

COMMENT ON TABLE organization.legal_hold_cases IS
  'Current optimistic-version snapshot only. Every committed snapshot must have a matching immutable decision row.';
COMMENT ON COLUMN organization.legal_hold_cases.state IS
  '1=PENDING, 2=ACTIVE, 3=RELEASE_PENDING, 4=REJECTED, 5=RELEASED.';

CREATE INDEX ix_organization_legal_hold_resource_state
    ON organization.legal_hold_cases (resource_kind, resource_id, state, case_version DESC);

CREATE TABLE organization.legal_hold_decisions (
    decision_id uuid PRIMARY KEY,
    hold_id uuid NOT NULL
        REFERENCES organization.legal_hold_cases(hold_id) ON DELETE RESTRICT,
    from_state smallint NOT NULL CHECK (from_state BETWEEN 1 AND 5),
    to_state smallint NOT NULL CHECK (to_state BETWEEN 1 AND 5),
    actor_account_id uuid NOT NULL CHECK (actor_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    approver_account_id uuid NULL CHECK (approver_account_id IS NULL OR approver_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    reason text NOT NULL CHECK (btrim(reason) <> ''),
    evidence_reference text NOT NULL CHECK (btrim(evidence_reference) <> ''),
    occurred_at_utc timestamptz NOT NULL,
    case_version bigint NOT NULL CHECK (case_version > 0),
    authority_code text NULL,
    authority_decision_reference text NULL,
    authority_evidence_sha256 text NULL
        CHECK (authority_evidence_sha256 IS NULL OR
            (length(authority_evidence_sha256) = 64 AND authority_evidence_sha256 ~ '^[0-9a-f]{64}
    authority_verified_by_account_id uuid NULL
        CHECK (authority_verified_by_account_id IS NULL OR authority_verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    authority_verified_at_utc timestamptz NULL,
    CONSTRAINT uq_organization_legal_hold_decision_version UNIQUE (hold_id, case_version),
    CONSTRAINT ck_organization_legal_hold_transition_shape CHECK (
        (case_version = 1 AND from_state = 1 AND to_state = 1
            AND approver_account_id IS NULL
            AND authority_code IS NULL AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL AND authority_verified_at_utc IS NULL)
        OR
        (case_version > 1 AND (
            (from_state = 1 AND to_state IN (2, 4))
            OR (from_state = 2 AND to_state = 3)
            OR (from_state = 3 AND to_state = 5)
        ))
    ),
    CONSTRAINT ck_organization_legal_hold_authority_evidence_all_or_none CHECK (
        (authority_code IS NULL AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL AND authority_verified_at_utc IS NULL)
        OR
        (authority_code IS NOT NULL AND btrim(authority_code) <> ''
            AND authority_decision_reference IS NOT NULL AND btrim(authority_decision_reference) <> ''
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL)
    ),
    CONSTRAINT ck_organization_legal_hold_transition_authority CHECK (
        (to_state IN (2, 4, 5)
            AND approver_account_id IS NOT NULL
            AND authority_code IS NOT NULL
            AND authority_decision_reference IS NOT NULL
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL
            AND evidence_reference = authority_decision_reference)
        OR
        (to_state IN (1, 3)
            AND approver_account_id IS NULL
            AND authority_code IS NULL
            AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL
            AND authority_verified_at_utc IS NULL)
    )
);

COMMENT ON TABLE organization.legal_hold_decisions IS
  'Append-only Legal Hold transition ledger. Authority fields contain verified evidence references and SHA-256 digest; this table does not establish legal competence.';

CREATE INDEX ix_organization_legal_hold_decisions_timeline
    ON organization.legal_hold_decisions (hold_id, case_version, decision_id);

CREATE FUNCTION organization.guard_legal_hold_case_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
BEGIN
    IF NEW.hold_id IS DISTINCT FROM OLD.hold_id
       OR NEW.resource_kind IS DISTINCT FROM OLD.resource_kind
       OR NEW.resource_id IS DISTINCT FROM OLD.resource_id
       OR NEW.requested_by_account_id IS DISTINCT FROM OLD.requested_by_account_id
       OR NEW.reason IS DISTINCT FROM OLD.reason
       OR NEW.request_evidence_reference IS DISTINCT FROM OLD.request_evidence_reference
       OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
       OR NEW.requested_at_utc IS DISTINCT FROM OLD.requested_at_utc THEN
        RAISE EXCEPTION 'Legal Hold case request identity and evidence are immutable'
            USING ERRCODE = '55000';
    END IF;

    IF NEW.case_version <> OLD.case_version + 1 THEN
        RAISE EXCEPTION 'Legal Hold case version must increment by exactly one'
            USING ERRCODE = '23514';
    END IF;

    IF NOT (
        (OLD.state = 1 AND NEW.state IN (2, 4))
        OR (OLD.state = 2 AND NEW.state = 3)
        OR (OLD.state = 3 AND NEW.state = 5)
    ) THEN
        RAISE EXCEPTION 'Illegal Legal Hold state transition: % -> %', OLD.state, NEW.state
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE FUNCTION organization.guard_legal_hold_decision_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_requester uuid;
    v_previous_state smallint;
BEGIN
    SELECT requested_by_account_id
      INTO v_requester
      FROM organization.legal_hold_cases
     WHERE hold_id = NEW.hold_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Legal Hold case % does not exist', NEW.hold_id
            USING ERRCODE = '23503';
    END IF;

    IF NEW.case_version = 1 THEN
        IF NEW.actor_account_id <> v_requester
           OR NEW.from_state <> 1 OR NEW.to_state <> 1 THEN
            RAISE EXCEPTION 'Initial Legal Hold decision must be the requester Pending -> Pending record'
                USING ERRCODE = '23514';
        END IF;
    ELSE
        SELECT to_state
          INTO v_previous_state
          FROM organization.legal_hold_decisions
         WHERE hold_id = NEW.hold_id
           AND case_version = NEW.case_version - 1;
        IF NOT FOUND OR v_previous_state <> NEW.from_state THEN
            RAISE EXCEPTION 'Legal Hold decision must continue the immediately preceding case version'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    IF NEW.to_state IN (2, 4, 5) THEN
        IF NEW.actor_account_id = v_requester
           OR NEW.approver_account_id = v_requester
           OR NEW.actor_account_id = NEW.approver_account_id
           OR NEW.authority_verified_by_account_id = v_requester
           OR NEW.authority_verified_by_account_id = NEW.actor_account_id
           OR NEW.authority_verified_by_account_id = NEW.approver_account_id THEN
            RAISE EXCEPTION 'Legal Hold requester, decision maker and evidence verifier must be distinct'
                USING ERRCODE = '23514';
        END IF;
    END IF;
    RETURN NEW;
END;
$function$;

CREATE FUNCTION organization.assert_legal_hold_snapshot_has_decision()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_hold_id uuid;
    v_state smallint;
    v_version bigint;
    v_decision_state smallint;
BEGIN
    v_hold_id := NEW.hold_id;
    SELECT state, case_version
      INTO v_state, v_version
      FROM organization.legal_hold_cases
     WHERE hold_id = v_hold_id;
    IF NOT FOUND THEN
        RETURN NULL;
    END IF;

    IF TG_TABLE_NAME = 'legal_hold_decisions' THEN
        IF v_version < NEW.case_version
           OR (v_version = NEW.case_version AND v_state <> NEW.to_state) THEN
            RAISE EXCEPTION 'Legal Hold decision version % is not represented by the case snapshot', NEW.case_version
                USING ERRCODE = '23514';
        END IF;
        RETURN NULL;
    END IF;

    SELECT to_state
      INTO v_decision_state
      FROM organization.legal_hold_decisions
     WHERE hold_id = v_hold_id
       AND case_version = v_version;
    IF NOT FOUND OR v_decision_state <> v_state THEN
        RAISE EXCEPTION 'Legal Hold case % version % has no matching immutable decision', v_hold_id, v_version
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$function$;

CREATE TRIGGER tr_organization_legal_hold_case_update
BEFORE UPDATE ON organization.legal_hold_cases
FOR EACH ROW EXECUTE FUNCTION organization.guard_legal_hold_case_update();

CREATE TRIGGER tr_organization_legal_hold_case_delete
BEFORE DELETE ON organization.legal_hold_cases
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();

CREATE TRIGGER tr_organization_legal_hold_decision_insert
BEFORE INSERT ON organization.legal_hold_decisions
FOR EACH ROW EXECUTE FUNCTION organization.guard_legal_hold_decision_insert();

CREATE CONSTRAINT TRIGGER ct_organization_legal_hold_snapshot_decision
AFTER INSERT OR UPDATE ON organization.legal_hold_cases
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION organization.assert_legal_hold_snapshot_has_decision();

CREATE CONSTRAINT TRIGGER ct_organization_legal_hold_decision_matches_snapshot
AFTER INSERT ON organization.legal_hold_decisions
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION organization.assert_legal_hold_snapshot_has_decision();

-- ---------------------------------------------------------------------------
-- 3. Idempotency and authoritative coverage evidence
-- ---------------------------------------------------------------------------

CREATE TABLE organization.legal_hold_idempotency (
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    idempotency_key text NOT NULL CHECK (btrim(idempotency_key) <> ''),
    command_fingerprint_sha256 text NOT NULL CHECK (
        length(command_fingerprint_sha256) = 64 AND command_fingerprint_sha256 ~ '^[0-9a-f]{64}
    result_id uuid NOT NULL CHECK (result_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    recorded_at_utc timestamptz NOT NULL,
    PRIMARY KEY (resource_kind, resource_id, idempotency_key)
);

COMMENT ON TABLE organization.legal_hold_idempotency IS
  'Immutable resource-scoped command fingerprint/result records. Replays with changed payload must be rejected by the application.';

CREATE TABLE organization.legal_hold_coverage_evidence (
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    coverage_version bigint NOT NULL CHECK (coverage_version > 0),
    verified_surfaces integer NOT NULL CHECK (verified_surfaces BETWEEN 0 AND 127),
    policy_version text NOT NULL CHECK (btrim(policy_version) <> ''),
    verified_at_utc timestamptz NOT NULL,
    PRIMARY KEY (resource_kind, resource_id, coverage_version)
);

COMMENT ON TABLE organization.legal_hold_coverage_evidence IS
  'Append-only per-resource evidence for the seven Legal Hold surfaces. Clear is authoritative only when the latest evidence proves all 127 bits.';

CREATE INDEX ix_organization_legal_hold_coverage_latest
    ON organization.legal_hold_coverage_evidence
       (resource_kind, resource_id, coverage_version DESC);

-- ---------------------------------------------------------------------------
-- 4. Versioned retention schedule, classification and trusted trigger evidence
-- ---------------------------------------------------------------------------

CREATE TABLE organization.retention_schedules (
    schedule_id uuid PRIMARY KEY,
    schedule_code text NOT NULL CHECK (btrim(schedule_code) <> ''),
    schedule_version text NOT NULL CHECK (btrim(schedule_version) <> ''),
    authority_status text NOT NULL CHECK (authority_status IN ('INTERNAL_BASELINE', 'AUTHORITY_APPROVED')),
    approval_reference text NOT NULL CHECK (btrim(approval_reference) <> ''),
    approved_by_reference text NOT NULL CHECK (btrim(approved_by_reference) <> ''),
    approved_at_utc timestamptz NOT NULL,
    legal_classification_confirmed boolean NOT NULL DEFAULT false,
    authority_code text NULL,
    authority_decision_reference text NULL,
    authority_evidence_sha256 text NULL
        CHECK (authority_evidence_sha256 IS NULL OR
            (length(authority_evidence_sha256) = 64 AND authority_evidence_sha256 ~ '^[0-9a-f]{64}
    authority_verified_by_account_id uuid NULL
        CHECK (authority_verified_by_account_id IS NULL OR authority_verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    authority_verified_at_utc timestamptz NULL,
    CONSTRAINT uq_organization_retention_schedule_version UNIQUE (schedule_code, schedule_version),
    CONSTRAINT uq_organization_retention_schedule_id_version UNIQUE (schedule_id, schedule_version),
    CONSTRAINT ck_organization_retention_schedule_authority CHECK (
        (authority_status = 'INTERNAL_BASELINE'
            AND legal_classification_confirmed = false
            AND authority_code IS NULL
            AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL
            AND authority_verified_at_utc IS NULL)
        OR
        (authority_status = 'AUTHORITY_APPROVED'
            AND legal_classification_confirmed = true
            AND authority_code IS NOT NULL AND btrim(authority_code) <> ''
            AND authority_decision_reference IS NOT NULL AND btrim(authority_decision_reference) <> ''
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL)
    )
);

COMMENT ON TABLE organization.retention_schedules IS
  'Append-only versioned schedule metadata. No legal schedule, jurisdiction or retention duration is seeded by Migration 0018. INTERNAL_BASELINE is not legal authority.';

CREATE TABLE organization.retention_schedule_rules (
    schedule_id uuid NOT NULL
        REFERENCES organization.retention_schedules(schedule_id) ON DELETE RESTRICT,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    trigger_kind text NOT NULL CHECK (trigger_kind IN (
        'FINANCIAL_YEAR_END',
        'SENSITIVE_CHANGE',
        'RECORD_CREATED_OR_APPROVED_CLOSED',
        'AUTHORITY_RELEASE'
    )),
    retention_period_years integer NULL CHECK (retention_period_years IS NULL OR retention_period_years > 0),
    PRIMARY KEY (schedule_id, record_class),
    CONSTRAINT ck_organization_retention_rule_class_trigger CHECK (
        (record_class = 1 AND trigger_kind = 'FINANCIAL_YEAR_END' AND retention_period_years IS NOT NULL)
        OR (record_class = 2 AND trigger_kind = 'SENSITIVE_CHANGE' AND retention_period_years IS NOT NULL)
        OR (record_class = 3 AND trigger_kind = 'RECORD_CREATED_OR_APPROVED_CLOSED' AND retention_period_years IS NOT NULL)
        OR (record_class = 4 AND trigger_kind = 'AUTHORITY_RELEASE' AND retention_period_years IS NULL)
    )
);

COMMENT ON TABLE organization.retention_schedule_rules IS
  'Version-bound rules: 1=commercial/financial, 2=sensitive ownership/permission change, 3=technical security log, 4=judicial/audit/Legal Hold evidence. No duration is seeded.';

CREATE TABLE organization.retention_classification_evidence (
    classification_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    classification_version bigint NOT NULL CHECK (classification_version > 0),
    schedule_id uuid NOT NULL,
    schedule_version text NOT NULL CHECK (btrim(schedule_version) <> ''),
    approval_reference text NOT NULL CHECK (btrim(approval_reference) <> ''),
    approved_by_reference text NOT NULL CHECK (btrim(approved_by_reference) <> ''),
    approved_at_utc timestamptz NOT NULL,
    legal_classification_confirmed boolean NOT NULL,
    CONSTRAINT uq_organization_retention_classification_version
        UNIQUE (resource_kind, resource_id, classification_version),
    CONSTRAINT uq_organization_retention_classification_resource
        UNIQUE (classification_evidence_id, resource_kind, resource_id),
    CONSTRAINT uq_organization_retention_classification_schedule_resource
        UNIQUE (classification_evidence_id, schedule_id, resource_kind, resource_id),
    CONSTRAINT fk_organization_retention_classification_schedule
        FOREIGN KEY (schedule_id, schedule_version)
        REFERENCES organization.retention_schedules(schedule_id, schedule_version)
        ON DELETE RESTRICT
);

CREATE FUNCTION organization.guard_retention_classification_authority()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_authority_status text;
BEGIN
    SELECT authority_status
      INTO v_authority_status
      FROM organization.retention_schedules
     WHERE schedule_id = NEW.schedule_id
       AND schedule_version = NEW.schedule_version;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Retention schedule version is not available'
            USING ERRCODE = '23503';
    END IF;
    IF NEW.legal_classification_confirmed AND v_authority_status <> 'AUTHORITY_APPROVED' THEN
        RAISE EXCEPTION 'Legal classification requires an authority-approved schedule version'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE TRIGGER tr_organization_retention_classification_authority
BEFORE INSERT ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.guard_retention_classification_authority();

CREATE INDEX ix_organization_retention_classification_resource
    ON organization.retention_classification_evidence
       (resource_kind, resource_id, classification_version DESC);

CREATE TABLE organization.retention_classification_classes (
    classification_evidence_id uuid NOT NULL,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    schedule_id uuid NOT NULL,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    PRIMARY KEY (classification_evidence_id, record_class),
    FOREIGN KEY (classification_evidence_id, schedule_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, schedule_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    FOREIGN KEY (schedule_id, record_class)
        REFERENCES organization.retention_schedule_rules(schedule_id, record_class)
        ON DELETE RESTRICT
);

COMMENT ON TABLE organization.retention_classification_classes IS
  'Explicit classified record classes. Class 0 (Unclassified) is represented by absence of approved classification evidence, never by a persisted rule.';

CREATE FUNCTION organization.assert_retention_classification_has_classes()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_evidence_id uuid;
BEGIN
    v_evidence_id := NEW.classification_evidence_id;
    IF NOT EXISTS (
        SELECT 1
          FROM organization.retention_classification_classes c
         WHERE c.classification_evidence_id = v_evidence_id
    ) THEN
        RAISE EXCEPTION 'Retention classification evidence % requires at least one class row', v_evidence_id
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$function$;

CREATE CONSTRAINT TRIGGER ct_organization_retention_classification_requires_classes
AFTER INSERT ON organization.retention_classification_evidence
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION organization.assert_retention_classification_has_classes();

CREATE TABLE organization.retention_trigger_evidence (
    trigger_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    trigger_version bigint NOT NULL CHECK (trigger_version > 0),
    classification_evidence_id uuid NULL,
    financial_year_end_utc timestamptz NULL,
    sensitive_change_recorded_at_utc timestamptz NULL,
    record_created_at_utc timestamptz NULL,
    approved_event_closed_at_utc timestamptz NULL,
    is_linked_to_commercial_financial_evidence boolean NOT NULL DEFAULT false,
    source_module_code text NOT NULL CHECK (source_module_code ~ '^[a-z][a-z0-9]*(\.[a-z][a-z0-9]*)+$'),
    source_record_reference text NOT NULL CHECK (btrim(source_record_reference) <> ''),
    source_evidence_sha256 text NOT NULL CHECK (
        length(source_evidence_sha256) = 64 AND source_evidence_sha256 ~ '^[0-9a-f]{64}
    verified_by_account_id uuid NOT NULL CHECK (verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    verified_at_utc timestamptz NOT NULL,
    CONSTRAINT uq_organization_retention_trigger_version
        UNIQUE (resource_kind, resource_id, trigger_version),
    CONSTRAINT fk_organization_retention_trigger_classification_resource
        FOREIGN KEY (classification_evidence_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    CONSTRAINT ck_organization_retention_trigger_anchor
        CHECK (
            financial_year_end_utc IS NOT NULL
            OR sensitive_change_recorded_at_utc IS NOT NULL
            OR record_created_at_utc IS NOT NULL
            OR approved_event_closed_at_utc IS NOT NULL
        )
);

CREATE INDEX ix_organization_retention_trigger_resource
    ON organization.retention_trigger_evidence
       (resource_kind, resource_id, trigger_version DESC);

COMMENT ON TABLE organization.retention_trigger_evidence IS
  'Append-only trusted timestamp anchors bound to an exact resource and optional classification evidence. Source digest/verifier attribution is required; client timestamps are not trusted by this schema.';

-- ---------------------------------------------------------------------------
-- 5. Append-only and lifecycle enforcement
-- ---------------------------------------------------------------------------



CREATE TRIGGER tr_organization_history_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_no_truncate
BEFORE TRUNCATE ON organization.relationship_history
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_history_changes_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history_changes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_changes_no_truncate
BEFORE TRUNCATE ON organization.relationship_history_changes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_decisions_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_decisions
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_decisions_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_decisions
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_idempotency_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_idempotency
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_idempotency_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_idempotency
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_coverage_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_coverage_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_coverage_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_coverage_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_cases_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_cases
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedule_rules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedule_rules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedule_rules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedule_rules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classification_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classification_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classes_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_classes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classes_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_classes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_trigger_immutable
BEFORE UPDATE OR DELETE ON organization.retention_trigger_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_trigger_no_truncate
BEFORE TRUNCATE ON organization.retention_trigger_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

-- Trigger functions are invoked only by the schema-owned triggers. Do not expose
-- direct function execution to PUBLIC. No schema/table grants are created here.
REVOKE ALL ON FUNCTION organization.assert_relationship_history_has_changes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_case_update() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_decision_insert() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_legal_hold_snapshot_has_decision() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_retention_classification_has_classes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_retention_classification_authority() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_row_mutation() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_truncate() FROM PUBLIC;
)),
    authority_verified_by_account_id uuid NULL
        CHECK (authority_verified_by_account_id IS NULL OR authority_verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    authority_verified_at_utc timestamptz NULL,
    CONSTRAINT uq_organization_legal_hold_decision_version UNIQUE (hold_id, case_version),
    CONSTRAINT ck_organization_legal_hold_transition_shape CHECK (
        (case_version = 1 AND from_state = 1 AND to_state = 1
            AND approver_account_id IS NULL
            AND authority_code IS NULL AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL AND authority_verified_at_utc IS NULL)
        OR
        (case_version > 1 AND (
            (from_state = 1 AND to_state IN (2, 4))
            OR (from_state = 2 AND to_state = 3)
            OR (from_state = 3 AND to_state = 5)
        ))
    ),
    CONSTRAINT ck_organization_legal_hold_authority_evidence_all_or_none CHECK (
        (authority_code IS NULL AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL AND authority_verified_at_utc IS NULL)
        OR
        (btrim(authority_code) <> '' AND btrim(authority_decision_reference) <> ''
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL)
    ),
    CONSTRAINT ck_organization_legal_hold_transition_authority CHECK (
        (to_state IN (2, 4, 5)
            AND approver_account_id IS NOT NULL
            AND authority_code IS NOT NULL
            AND authority_decision_reference IS NOT NULL
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL
            AND evidence_reference = authority_decision_reference)
        OR
        (to_state IN (1, 3)
            AND approver_account_id IS NULL
            AND authority_code IS NULL
            AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL
            AND authority_verified_at_utc IS NULL)
    )
);

COMMENT ON TABLE organization.legal_hold_decisions IS
  'Append-only Legal Hold transition ledger. Authority fields contain verified evidence references and SHA-256 digest; this table does not establish legal competence.';

CREATE INDEX ix_organization_legal_hold_decisions_timeline
    ON organization.legal_hold_decisions (hold_id, case_version, decision_id);

CREATE FUNCTION organization.guard_legal_hold_case_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
BEGIN
    IF NEW.hold_id IS DISTINCT FROM OLD.hold_id
       OR NEW.resource_kind IS DISTINCT FROM OLD.resource_kind
       OR NEW.resource_id IS DISTINCT FROM OLD.resource_id
       OR NEW.requested_by_account_id IS DISTINCT FROM OLD.requested_by_account_id
       OR NEW.reason IS DISTINCT FROM OLD.reason
       OR NEW.request_evidence_reference IS DISTINCT FROM OLD.request_evidence_reference
       OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
       OR NEW.requested_at_utc IS DISTINCT FROM OLD.requested_at_utc THEN
        RAISE EXCEPTION 'Legal Hold case request identity and evidence are immutable'
            USING ERRCODE = '55000';
    END IF;

    IF NEW.case_version <> OLD.case_version + 1 THEN
        RAISE EXCEPTION 'Legal Hold case version must increment by exactly one'
            USING ERRCODE = '23514';
    END IF;

    IF NOT (
        (OLD.state = 1 AND NEW.state IN (2, 4))
        OR (OLD.state = 2 AND NEW.state = 3)
        OR (OLD.state = 3 AND NEW.state = 5)
    ) THEN
        RAISE EXCEPTION 'Illegal Legal Hold state transition: % -> %', OLD.state, NEW.state
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE FUNCTION organization.guard_legal_hold_decision_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_requester uuid;
    v_previous_state smallint;
BEGIN
    SELECT requested_by_account_id
      INTO v_requester
      FROM organization.legal_hold_cases
     WHERE hold_id = NEW.hold_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Legal Hold case % does not exist', NEW.hold_id
            USING ERRCODE = '23503';
    END IF;

    IF NEW.case_version = 1 THEN
        IF NEW.actor_account_id <> v_requester
           OR NEW.from_state <> 1 OR NEW.to_state <> 1 THEN
            RAISE EXCEPTION 'Initial Legal Hold decision must be the requester Pending -> Pending record'
                USING ERRCODE = '23514';
        END IF;
    ELSE
        SELECT to_state
          INTO v_previous_state
          FROM organization.legal_hold_decisions
         WHERE hold_id = NEW.hold_id
           AND case_version = NEW.case_version - 1;
        IF NOT FOUND OR v_previous_state <> NEW.from_state THEN
            RAISE EXCEPTION 'Legal Hold decision must continue the immediately preceding case version'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    IF NEW.to_state IN (2, 4, 5) THEN
        IF NEW.actor_account_id = v_requester
           OR NEW.approver_account_id = v_requester
           OR NEW.actor_account_id = NEW.approver_account_id
           OR NEW.authority_verified_by_account_id = v_requester
           OR NEW.authority_verified_by_account_id = NEW.actor_account_id
           OR NEW.authority_verified_by_account_id = NEW.approver_account_id THEN
            RAISE EXCEPTION 'Legal Hold requester, decision maker and evidence verifier must be distinct'
                USING ERRCODE = '23514';
        END IF;
    END IF;
    RETURN NEW;
END;
$function$;

CREATE FUNCTION organization.assert_legal_hold_snapshot_has_decision()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_hold_id uuid;
    v_state smallint;
    v_version bigint;
    v_decision_state smallint;
BEGIN
    v_hold_id := NEW.hold_id;
    SELECT state, case_version
      INTO v_state, v_version
      FROM organization.legal_hold_cases
     WHERE hold_id = v_hold_id;
    IF NOT FOUND THEN
        RETURN NULL;
    END IF;

    SELECT to_state
      INTO v_decision_state
      FROM organization.legal_hold_decisions
     WHERE hold_id = v_hold_id
       AND case_version = v_version;
    IF NOT FOUND OR v_decision_state <> v_state THEN
        RAISE EXCEPTION 'Legal Hold case % version % has no matching immutable decision', v_hold_id, v_version
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$function$;

CREATE TRIGGER tr_organization_legal_hold_case_update
BEFORE UPDATE ON organization.legal_hold_cases
FOR EACH ROW EXECUTE FUNCTION organization.guard_legal_hold_case_update();

CREATE TRIGGER tr_organization_legal_hold_case_delete
BEFORE DELETE ON organization.legal_hold_cases
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();

CREATE TRIGGER tr_organization_legal_hold_decision_insert
BEFORE INSERT ON organization.legal_hold_decisions
FOR EACH ROW EXECUTE FUNCTION organization.guard_legal_hold_decision_insert();

CREATE CONSTRAINT TRIGGER ct_organization_legal_hold_snapshot_decision
AFTER INSERT OR UPDATE ON organization.legal_hold_cases
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION organization.assert_legal_hold_snapshot_has_decision();

-- ---------------------------------------------------------------------------
-- 3. Idempotency and authoritative coverage evidence
-- ---------------------------------------------------------------------------

CREATE TABLE organization.legal_hold_idempotency (
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    idempotency_key text NOT NULL CHECK (btrim(idempotency_key) <> ''),
    command_fingerprint_sha256 char(64) NOT NULL CHECK (command_fingerprint_sha256 ~ '^[0-9a-f]{64}$'),
    result_id uuid NOT NULL CHECK (result_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    recorded_at_utc timestamptz NOT NULL,
    PRIMARY KEY (resource_kind, resource_id, idempotency_key)
);

COMMENT ON TABLE organization.legal_hold_idempotency IS
  'Immutable resource-scoped command fingerprint/result records. Replays with changed payload must be rejected by the application.';

CREATE TABLE organization.legal_hold_coverage_evidence (
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    coverage_version bigint NOT NULL CHECK (coverage_version > 0),
    verified_surfaces integer NOT NULL CHECK (verified_surfaces BETWEEN 0 AND 127),
    policy_version text NOT NULL CHECK (btrim(policy_version) <> ''),
    verified_at_utc timestamptz NOT NULL,
    PRIMARY KEY (resource_kind, resource_id, coverage_version)
);

COMMENT ON TABLE organization.legal_hold_coverage_evidence IS
  'Append-only per-resource evidence for the seven Legal Hold surfaces. Clear is authoritative only when the latest evidence proves all 127 bits.';

CREATE INDEX ix_organization_legal_hold_coverage_latest
    ON organization.legal_hold_coverage_evidence
       (resource_kind, resource_id, coverage_version DESC);

-- ---------------------------------------------------------------------------
-- 4. Versioned retention schedule, classification and trusted trigger evidence
-- ---------------------------------------------------------------------------

CREATE TABLE organization.retention_schedules (
    schedule_id uuid PRIMARY KEY,
    schedule_code text NOT NULL CHECK (btrim(schedule_code) <> ''),
    schedule_version text NOT NULL CHECK (btrim(schedule_version) <> ''),
    authority_status text NOT NULL CHECK (authority_status IN ('INTERNAL_BASELINE', 'AUTHORITY_APPROVED')),
    approval_reference text NOT NULL CHECK (btrim(approval_reference) <> ''),
    approved_by_reference text NOT NULL CHECK (btrim(approved_by_reference) <> ''),
    approved_at_utc timestamptz NOT NULL,
    legal_classification_confirmed boolean NOT NULL DEFAULT false,
    authority_code text NULL,
    authority_decision_reference text NULL,
    authority_evidence_sha256 char(64) NULL
        CHECK (authority_evidence_sha256 IS NULL OR authority_evidence_sha256 ~ '^[0-9a-f]{64}$'),
    authority_verified_by_account_id uuid NULL
        CHECK (authority_verified_by_account_id IS NULL OR authority_verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    authority_verified_at_utc timestamptz NULL,
    CONSTRAINT uq_organization_retention_schedule_version UNIQUE (schedule_code, schedule_version),
    CONSTRAINT uq_organization_retention_schedule_id_version UNIQUE (schedule_id, schedule_version),
    CONSTRAINT ck_organization_retention_schedule_authority CHECK (
        (authority_status = 'INTERNAL_BASELINE'
            AND legal_classification_confirmed = false
            AND authority_code IS NULL
            AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL
            AND authority_verified_at_utc IS NULL)
        OR
        (authority_status = 'AUTHORITY_APPROVED'
            AND legal_classification_confirmed = true
            AND authority_code IS NOT NULL AND btrim(authority_code) <> ''
            AND authority_decision_reference IS NOT NULL AND btrim(authority_decision_reference) <> ''
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL)
    )
);

COMMENT ON TABLE organization.retention_schedules IS
  'Append-only versioned schedule metadata. No legal schedule, jurisdiction or retention duration is seeded by Migration 0018. INTERNAL_BASELINE is not legal authority.';

CREATE TABLE organization.retention_schedule_rules (
    schedule_id uuid NOT NULL
        REFERENCES organization.retention_schedules(schedule_id) ON DELETE RESTRICT,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    trigger_kind text NOT NULL CHECK (trigger_kind IN (
        'FINANCIAL_YEAR_END',
        'SENSITIVE_CHANGE',
        'RECORD_CREATED_OR_APPROVED_CLOSED',
        'AUTHORITY_RELEASE'
    )),
    retention_period_years integer NULL CHECK (retention_period_years IS NULL OR retention_period_years > 0),
    PRIMARY KEY (schedule_id, record_class),
    CONSTRAINT ck_organization_retention_rule_class_trigger CHECK (
        (record_class = 1 AND trigger_kind = 'FINANCIAL_YEAR_END' AND retention_period_years IS NOT NULL)
        OR (record_class = 2 AND trigger_kind = 'SENSITIVE_CHANGE' AND retention_period_years IS NOT NULL)
        OR (record_class = 3 AND trigger_kind = 'RECORD_CREATED_OR_APPROVED_CLOSED' AND retention_period_years IS NOT NULL)
        OR (record_class = 4 AND trigger_kind = 'AUTHORITY_RELEASE' AND retention_period_years IS NULL)
    )
);

COMMENT ON TABLE organization.retention_schedule_rules IS
  'Version-bound rules: 1=commercial/financial, 2=sensitive ownership/permission change, 3=technical security log, 4=judicial/audit/Legal Hold evidence. No duration is seeded.';

CREATE TABLE organization.retention_classification_evidence (
    classification_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    classification_version bigint NOT NULL CHECK (classification_version > 0),
    schedule_id uuid NOT NULL,
    schedule_version text NOT NULL CHECK (btrim(schedule_version) <> ''),
    approval_reference text NOT NULL CHECK (btrim(approval_reference) <> ''),
    approved_by_reference text NOT NULL CHECK (btrim(approved_by_reference) <> ''),
    approved_at_utc timestamptz NOT NULL,
    legal_classification_confirmed boolean NOT NULL,
    CONSTRAINT uq_organization_retention_classification_version
        UNIQUE (resource_kind, resource_id, classification_version),
    CONSTRAINT uq_organization_retention_classification_resource
        UNIQUE (classification_evidence_id, resource_kind, resource_id),
    CONSTRAINT uq_organization_retention_classification_schedule_resource
        UNIQUE (classification_evidence_id, schedule_id, resource_kind, resource_id),
    CONSTRAINT fk_organization_retention_classification_schedule
        FOREIGN KEY (schedule_id, schedule_version)
        REFERENCES organization.retention_schedules(schedule_id, schedule_version)
        ON DELETE RESTRICT
);

CREATE FUNCTION organization.guard_retention_classification_authority()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_authority_status text;
BEGIN
    SELECT authority_status
      INTO v_authority_status
      FROM organization.retention_schedules
     WHERE schedule_id = NEW.schedule_id
       AND schedule_version = NEW.schedule_version;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Retention schedule version is not available'
            USING ERRCODE = '23503';
    END IF;
    IF NEW.legal_classification_confirmed AND v_authority_status <> 'AUTHORITY_APPROVED' THEN
        RAISE EXCEPTION 'Legal classification requires an authority-approved schedule version'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE TRIGGER tr_organization_retention_classification_authority
BEFORE INSERT ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.guard_retention_classification_authority();

CREATE INDEX ix_organization_retention_classification_resource
    ON organization.retention_classification_evidence
       (resource_kind, resource_id, classification_version DESC);

CREATE TABLE organization.retention_classification_classes (
    classification_evidence_id uuid NOT NULL,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    schedule_id uuid NOT NULL,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    PRIMARY KEY (classification_evidence_id, record_class),
    FOREIGN KEY (classification_evidence_id, schedule_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, schedule_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    FOREIGN KEY (schedule_id, record_class)
        REFERENCES organization.retention_schedule_rules(schedule_id, record_class)
        ON DELETE RESTRICT
);

COMMENT ON TABLE organization.retention_classification_classes IS
  'Explicit classified record classes. Class 0 (Unclassified) is represented by absence of approved classification evidence, never by a persisted rule.';

CREATE FUNCTION organization.assert_retention_classification_has_classes()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_evidence_id uuid;
BEGIN
    v_evidence_id := NEW.classification_evidence_id;
    IF NOT EXISTS (
        SELECT 1
          FROM organization.retention_classification_classes c
         WHERE c.classification_evidence_id = v_evidence_id
    ) THEN
        RAISE EXCEPTION 'Retention classification evidence % requires at least one class row', v_evidence_id
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$function$;

CREATE CONSTRAINT TRIGGER ct_organization_retention_classification_requires_classes
AFTER INSERT ON organization.retention_classification_evidence
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION organization.assert_retention_classification_has_classes();

CREATE TABLE organization.retention_trigger_evidence (
    trigger_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    trigger_version bigint NOT NULL CHECK (trigger_version > 0),
    classification_evidence_id uuid NULL,
    financial_year_end_utc timestamptz NULL,
    sensitive_change_recorded_at_utc timestamptz NULL,
    record_created_at_utc timestamptz NULL,
    approved_event_closed_at_utc timestamptz NULL,
    is_linked_to_commercial_financial_evidence boolean NOT NULL DEFAULT false,
    source_module_code text NOT NULL CHECK (source_module_code ~ '^[a-z][a-z0-9]*(\.[a-z][a-z0-9]*)+$'),
    source_record_reference text NOT NULL CHECK (btrim(source_record_reference) <> ''),
    source_evidence_sha256 char(64) NOT NULL CHECK (source_evidence_sha256 ~ '^[0-9a-f]{64}$'),
    verified_by_account_id uuid NOT NULL CHECK (verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    verified_at_utc timestamptz NOT NULL,
    CONSTRAINT uq_organization_retention_trigger_version
        UNIQUE (resource_kind, resource_id, trigger_version),
    CONSTRAINT fk_organization_retention_trigger_classification_resource
        FOREIGN KEY (classification_evidence_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    CONSTRAINT ck_organization_retention_trigger_anchor
        CHECK (
            financial_year_end_utc IS NOT NULL
            OR sensitive_change_recorded_at_utc IS NOT NULL
            OR record_created_at_utc IS NOT NULL
            OR approved_event_closed_at_utc IS NOT NULL
        )
);

CREATE INDEX ix_organization_retention_trigger_resource
    ON organization.retention_trigger_evidence
       (resource_kind, resource_id, trigger_version DESC);

COMMENT ON TABLE organization.retention_trigger_evidence IS
  'Append-only trusted timestamp anchors bound to an exact resource and optional classification evidence. Source digest/verifier attribution is required; client timestamps are not trusted by this schema.';

-- ---------------------------------------------------------------------------
-- 5. Append-only and lifecycle enforcement
-- ---------------------------------------------------------------------------



CREATE TRIGGER tr_organization_history_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_no_truncate
BEFORE TRUNCATE ON organization.relationship_history
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_history_changes_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history_changes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_changes_no_truncate
BEFORE TRUNCATE ON organization.relationship_history_changes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_decisions_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_decisions
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_decisions_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_decisions
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_idempotency_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_idempotency
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_idempotency_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_idempotency
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_coverage_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_coverage_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_coverage_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_coverage_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_cases_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_cases
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedule_rules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedule_rules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedule_rules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedule_rules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classification_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classification_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classes_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_classes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classes_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_classes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_trigger_immutable
BEFORE UPDATE OR DELETE ON organization.retention_trigger_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_trigger_no_truncate
BEFORE TRUNCATE ON organization.retention_trigger_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

-- Trigger functions are invoked only by the schema-owned triggers. Do not expose
-- direct function execution to PUBLIC. No schema/table grants are created here.
REVOKE ALL ON FUNCTION organization.assert_relationship_history_has_changes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_case_update() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_decision_insert() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_legal_hold_snapshot_has_decision() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_retention_classification_has_classes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_retention_classification_authority() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_row_mutation() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_truncate() FROM PUBLIC;

    ),
    result_id uuid NOT NULL CHECK (result_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    recorded_at_utc timestamptz NOT NULL,
    PRIMARY KEY (resource_kind, resource_id, idempotency_key)
);

COMMENT ON TABLE organization.legal_hold_idempotency IS
  'Immutable resource-scoped command fingerprint/result records. Replays with changed payload must be rejected by the application.';

CREATE TABLE organization.legal_hold_coverage_evidence (
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    coverage_version bigint NOT NULL CHECK (coverage_version > 0),
    verified_surfaces integer NOT NULL CHECK (verified_surfaces BETWEEN 0 AND 127),
    policy_version text NOT NULL CHECK (btrim(policy_version) <> ''),
    verified_at_utc timestamptz NOT NULL,
    PRIMARY KEY (resource_kind, resource_id, coverage_version)
);

COMMENT ON TABLE organization.legal_hold_coverage_evidence IS
  'Append-only per-resource evidence for the seven Legal Hold surfaces. Clear is authoritative only when the latest evidence proves all 127 bits.';

CREATE INDEX ix_organization_legal_hold_coverage_latest
    ON organization.legal_hold_coverage_evidence
       (resource_kind, resource_id, coverage_version DESC);

-- ---------------------------------------------------------------------------
-- 4. Versioned retention schedule, classification and trusted trigger evidence
-- ---------------------------------------------------------------------------

CREATE TABLE organization.retention_schedules (
    schedule_id uuid PRIMARY KEY,
    schedule_code text NOT NULL CHECK (btrim(schedule_code) <> ''),
    schedule_version text NOT NULL CHECK (btrim(schedule_version) <> ''),
    authority_status text NOT NULL CHECK (authority_status IN ('INTERNAL_BASELINE', 'AUTHORITY_APPROVED')),
    approval_reference text NOT NULL CHECK (btrim(approval_reference) <> ''),
    approved_by_reference text NOT NULL CHECK (btrim(approved_by_reference) <> ''),
    approved_at_utc timestamptz NOT NULL,
    legal_classification_confirmed boolean NOT NULL DEFAULT false,
    authority_code text NULL,
    authority_decision_reference text NULL,
    authority_evidence_sha256 char(64) NULL
        CHECK (authority_evidence_sha256 IS NULL OR authority_evidence_sha256 ~ '^[0-9a-f]{64}$'),
    authority_verified_by_account_id uuid NULL
        CHECK (authority_verified_by_account_id IS NULL OR authority_verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    authority_verified_at_utc timestamptz NULL,
    CONSTRAINT uq_organization_retention_schedule_version UNIQUE (schedule_code, schedule_version),
    CONSTRAINT uq_organization_retention_schedule_id_version UNIQUE (schedule_id, schedule_version),
    CONSTRAINT ck_organization_retention_schedule_authority CHECK (
        (authority_status = 'INTERNAL_BASELINE'
            AND legal_classification_confirmed = false
            AND authority_code IS NULL
            AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL
            AND authority_verified_at_utc IS NULL)
        OR
        (authority_status = 'AUTHORITY_APPROVED'
            AND legal_classification_confirmed = true
            AND authority_code IS NOT NULL AND btrim(authority_code) <> ''
            AND authority_decision_reference IS NOT NULL AND btrim(authority_decision_reference) <> ''
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL)
    )
);

COMMENT ON TABLE organization.retention_schedules IS
  'Append-only versioned schedule metadata. No legal schedule, jurisdiction or retention duration is seeded by Migration 0018. INTERNAL_BASELINE is not legal authority.';

CREATE TABLE organization.retention_schedule_rules (
    schedule_id uuid NOT NULL
        REFERENCES organization.retention_schedules(schedule_id) ON DELETE RESTRICT,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    trigger_kind text NOT NULL CHECK (trigger_kind IN (
        'FINANCIAL_YEAR_END',
        'SENSITIVE_CHANGE',
        'RECORD_CREATED_OR_APPROVED_CLOSED',
        'AUTHORITY_RELEASE'
    )),
    retention_period_years integer NULL CHECK (retention_period_years IS NULL OR retention_period_years > 0),
    PRIMARY KEY (schedule_id, record_class),
    CONSTRAINT ck_organization_retention_rule_class_trigger CHECK (
        (record_class = 1 AND trigger_kind = 'FINANCIAL_YEAR_END' AND retention_period_years IS NOT NULL)
        OR (record_class = 2 AND trigger_kind = 'SENSITIVE_CHANGE' AND retention_period_years IS NOT NULL)
        OR (record_class = 3 AND trigger_kind = 'RECORD_CREATED_OR_APPROVED_CLOSED' AND retention_period_years IS NOT NULL)
        OR (record_class = 4 AND trigger_kind = 'AUTHORITY_RELEASE' AND retention_period_years IS NULL)
    )
);

COMMENT ON TABLE organization.retention_schedule_rules IS
  'Version-bound rules: 1=commercial/financial, 2=sensitive ownership/permission change, 3=technical security log, 4=judicial/audit/Legal Hold evidence. No duration is seeded.';

CREATE TABLE organization.retention_classification_evidence (
    classification_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    classification_version bigint NOT NULL CHECK (classification_version > 0),
    schedule_id uuid NOT NULL,
    schedule_version text NOT NULL CHECK (btrim(schedule_version) <> ''),
    approval_reference text NOT NULL CHECK (btrim(approval_reference) <> ''),
    approved_by_reference text NOT NULL CHECK (btrim(approved_by_reference) <> ''),
    approved_at_utc timestamptz NOT NULL,
    legal_classification_confirmed boolean NOT NULL,
    CONSTRAINT uq_organization_retention_classification_version
        UNIQUE (resource_kind, resource_id, classification_version),
    CONSTRAINT uq_organization_retention_classification_resource
        UNIQUE (classification_evidence_id, resource_kind, resource_id),
    CONSTRAINT uq_organization_retention_classification_schedule_resource
        UNIQUE (classification_evidence_id, schedule_id, resource_kind, resource_id),
    CONSTRAINT fk_organization_retention_classification_schedule
        FOREIGN KEY (schedule_id, schedule_version)
        REFERENCES organization.retention_schedules(schedule_id, schedule_version)
        ON DELETE RESTRICT
);

CREATE FUNCTION organization.guard_retention_classification_authority()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_authority_status text;
BEGIN
    SELECT authority_status
      INTO v_authority_status
      FROM organization.retention_schedules
     WHERE schedule_id = NEW.schedule_id
       AND schedule_version = NEW.schedule_version;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Retention schedule version is not available'
            USING ERRCODE = '23503';
    END IF;
    IF NEW.legal_classification_confirmed AND v_authority_status <> 'AUTHORITY_APPROVED' THEN
        RAISE EXCEPTION 'Legal classification requires an authority-approved schedule version'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE TRIGGER tr_organization_retention_classification_authority
BEFORE INSERT ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.guard_retention_classification_authority();

CREATE INDEX ix_organization_retention_classification_resource
    ON organization.retention_classification_evidence
       (resource_kind, resource_id, classification_version DESC);

CREATE TABLE organization.retention_classification_classes (
    classification_evidence_id uuid NOT NULL,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    schedule_id uuid NOT NULL,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    PRIMARY KEY (classification_evidence_id, record_class),
    FOREIGN KEY (classification_evidence_id, schedule_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, schedule_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    FOREIGN KEY (schedule_id, record_class)
        REFERENCES organization.retention_schedule_rules(schedule_id, record_class)
        ON DELETE RESTRICT
);

COMMENT ON TABLE organization.retention_classification_classes IS
  'Explicit classified record classes. Class 0 (Unclassified) is represented by absence of approved classification evidence, never by a persisted rule.';

CREATE FUNCTION organization.assert_retention_classification_has_classes()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_evidence_id uuid;
BEGIN
    v_evidence_id := NEW.classification_evidence_id;
    IF NOT EXISTS (
        SELECT 1
          FROM organization.retention_classification_classes c
         WHERE c.classification_evidence_id = v_evidence_id
    ) THEN
        RAISE EXCEPTION 'Retention classification evidence % requires at least one class row', v_evidence_id
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$function$;

CREATE CONSTRAINT TRIGGER ct_organization_retention_classification_requires_classes
AFTER INSERT ON organization.retention_classification_evidence
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION organization.assert_retention_classification_has_classes();

CREATE TABLE organization.retention_trigger_evidence (
    trigger_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    trigger_version bigint NOT NULL CHECK (trigger_version > 0),
    classification_evidence_id uuid NULL,
    financial_year_end_utc timestamptz NULL,
    sensitive_change_recorded_at_utc timestamptz NULL,
    record_created_at_utc timestamptz NULL,
    approved_event_closed_at_utc timestamptz NULL,
    is_linked_to_commercial_financial_evidence boolean NOT NULL DEFAULT false,
    source_module_code text NOT NULL CHECK (source_module_code ~ '^[a-z][a-z0-9]*(\.[a-z][a-z0-9]*)+$'),
    source_record_reference text NOT NULL CHECK (btrim(source_record_reference) <> ''),
    source_evidence_sha256 char(64) NOT NULL CHECK (source_evidence_sha256 ~ '^[0-9a-f]{64}$'),
    verified_by_account_id uuid NOT NULL CHECK (verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    verified_at_utc timestamptz NOT NULL,
    CONSTRAINT uq_organization_retention_trigger_version
        UNIQUE (resource_kind, resource_id, trigger_version),
    CONSTRAINT fk_organization_retention_trigger_classification_resource
        FOREIGN KEY (classification_evidence_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    CONSTRAINT ck_organization_retention_trigger_anchor
        CHECK (
            financial_year_end_utc IS NOT NULL
            OR sensitive_change_recorded_at_utc IS NOT NULL
            OR record_created_at_utc IS NOT NULL
            OR approved_event_closed_at_utc IS NOT NULL
        )
);

CREATE INDEX ix_organization_retention_trigger_resource
    ON organization.retention_trigger_evidence
       (resource_kind, resource_id, trigger_version DESC);

COMMENT ON TABLE organization.retention_trigger_evidence IS
  'Append-only trusted timestamp anchors bound to an exact resource and optional classification evidence. Source digest/verifier attribution is required; client timestamps are not trusted by this schema.';

-- ---------------------------------------------------------------------------
-- 5. Append-only and lifecycle enforcement
-- ---------------------------------------------------------------------------



CREATE TRIGGER tr_organization_history_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_no_truncate
BEFORE TRUNCATE ON organization.relationship_history
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_history_changes_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history_changes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_changes_no_truncate
BEFORE TRUNCATE ON organization.relationship_history_changes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_decisions_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_decisions
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_decisions_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_decisions
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_idempotency_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_idempotency
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_idempotency_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_idempotency
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_coverage_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_coverage_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_coverage_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_coverage_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_cases_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_cases
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedule_rules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedule_rules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedule_rules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedule_rules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classification_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classification_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classes_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_classes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classes_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_classes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_trigger_immutable
BEFORE UPDATE OR DELETE ON organization.retention_trigger_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_trigger_no_truncate
BEFORE TRUNCATE ON organization.retention_trigger_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

-- Trigger functions are invoked only by the schema-owned triggers. Do not expose
-- direct function execution to PUBLIC. No schema/table grants are created here.
REVOKE ALL ON FUNCTION organization.assert_relationship_history_has_changes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_case_update() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_decision_insert() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_legal_hold_snapshot_has_decision() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_retention_classification_has_classes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_retention_classification_authority() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_row_mutation() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_truncate() FROM PUBLIC;
)),
    authority_verified_by_account_id uuid NULL
        CHECK (authority_verified_by_account_id IS NULL OR authority_verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    authority_verified_at_utc timestamptz NULL,
    CONSTRAINT uq_organization_legal_hold_decision_version UNIQUE (hold_id, case_version),
    CONSTRAINT ck_organization_legal_hold_transition_shape CHECK (
        (case_version = 1 AND from_state = 1 AND to_state = 1
            AND approver_account_id IS NULL
            AND authority_code IS NULL AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL AND authority_verified_at_utc IS NULL)
        OR
        (case_version > 1 AND (
            (from_state = 1 AND to_state IN (2, 4))
            OR (from_state = 2 AND to_state = 3)
            OR (from_state = 3 AND to_state = 5)
        ))
    ),
    CONSTRAINT ck_organization_legal_hold_authority_evidence_all_or_none CHECK (
        (authority_code IS NULL AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL AND authority_verified_at_utc IS NULL)
        OR
        (btrim(authority_code) <> '' AND btrim(authority_decision_reference) <> ''
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL)
    ),
    CONSTRAINT ck_organization_legal_hold_transition_authority CHECK (
        (to_state IN (2, 4, 5)
            AND approver_account_id IS NOT NULL
            AND authority_code IS NOT NULL
            AND authority_decision_reference IS NOT NULL
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL
            AND evidence_reference = authority_decision_reference)
        OR
        (to_state IN (1, 3)
            AND approver_account_id IS NULL
            AND authority_code IS NULL
            AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL
            AND authority_verified_at_utc IS NULL)
    )
);

COMMENT ON TABLE organization.legal_hold_decisions IS
  'Append-only Legal Hold transition ledger. Authority fields contain verified evidence references and SHA-256 digest; this table does not establish legal competence.';

CREATE INDEX ix_organization_legal_hold_decisions_timeline
    ON organization.legal_hold_decisions (hold_id, case_version, decision_id);

CREATE FUNCTION organization.guard_legal_hold_case_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
BEGIN
    IF NEW.hold_id IS DISTINCT FROM OLD.hold_id
       OR NEW.resource_kind IS DISTINCT FROM OLD.resource_kind
       OR NEW.resource_id IS DISTINCT FROM OLD.resource_id
       OR NEW.requested_by_account_id IS DISTINCT FROM OLD.requested_by_account_id
       OR NEW.reason IS DISTINCT FROM OLD.reason
       OR NEW.request_evidence_reference IS DISTINCT FROM OLD.request_evidence_reference
       OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
       OR NEW.requested_at_utc IS DISTINCT FROM OLD.requested_at_utc THEN
        RAISE EXCEPTION 'Legal Hold case request identity and evidence are immutable'
            USING ERRCODE = '55000';
    END IF;

    IF NEW.case_version <> OLD.case_version + 1 THEN
        RAISE EXCEPTION 'Legal Hold case version must increment by exactly one'
            USING ERRCODE = '23514';
    END IF;

    IF NOT (
        (OLD.state = 1 AND NEW.state IN (2, 4))
        OR (OLD.state = 2 AND NEW.state = 3)
        OR (OLD.state = 3 AND NEW.state = 5)
    ) THEN
        RAISE EXCEPTION 'Illegal Legal Hold state transition: % -> %', OLD.state, NEW.state
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE FUNCTION organization.guard_legal_hold_decision_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_requester uuid;
    v_previous_state smallint;
BEGIN
    SELECT requested_by_account_id
      INTO v_requester
      FROM organization.legal_hold_cases
     WHERE hold_id = NEW.hold_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Legal Hold case % does not exist', NEW.hold_id
            USING ERRCODE = '23503';
    END IF;

    IF NEW.case_version = 1 THEN
        IF NEW.actor_account_id <> v_requester
           OR NEW.from_state <> 1 OR NEW.to_state <> 1 THEN
            RAISE EXCEPTION 'Initial Legal Hold decision must be the requester Pending -> Pending record'
                USING ERRCODE = '23514';
        END IF;
    ELSE
        SELECT to_state
          INTO v_previous_state
          FROM organization.legal_hold_decisions
         WHERE hold_id = NEW.hold_id
           AND case_version = NEW.case_version - 1;
        IF NOT FOUND OR v_previous_state <> NEW.from_state THEN
            RAISE EXCEPTION 'Legal Hold decision must continue the immediately preceding case version'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    IF NEW.to_state IN (2, 4, 5) THEN
        IF NEW.actor_account_id = v_requester
           OR NEW.approver_account_id = v_requester
           OR NEW.actor_account_id = NEW.approver_account_id
           OR NEW.authority_verified_by_account_id = v_requester
           OR NEW.authority_verified_by_account_id = NEW.actor_account_id
           OR NEW.authority_verified_by_account_id = NEW.approver_account_id THEN
            RAISE EXCEPTION 'Legal Hold requester, decision maker and evidence verifier must be distinct'
                USING ERRCODE = '23514';
        END IF;
    END IF;
    RETURN NEW;
END;
$function$;

CREATE FUNCTION organization.assert_legal_hold_snapshot_has_decision()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_hold_id uuid;
    v_state smallint;
    v_version bigint;
    v_decision_state smallint;
BEGIN
    v_hold_id := NEW.hold_id;
    SELECT state, case_version
      INTO v_state, v_version
      FROM organization.legal_hold_cases
     WHERE hold_id = v_hold_id;
    IF NOT FOUND THEN
        RETURN NULL;
    END IF;

    SELECT to_state
      INTO v_decision_state
      FROM organization.legal_hold_decisions
     WHERE hold_id = v_hold_id
       AND case_version = v_version;
    IF NOT FOUND OR v_decision_state <> v_state THEN
        RAISE EXCEPTION 'Legal Hold case % version % has no matching immutable decision', v_hold_id, v_version
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$function$;

CREATE TRIGGER tr_organization_legal_hold_case_update
BEFORE UPDATE ON organization.legal_hold_cases
FOR EACH ROW EXECUTE FUNCTION organization.guard_legal_hold_case_update();

CREATE TRIGGER tr_organization_legal_hold_case_delete
BEFORE DELETE ON organization.legal_hold_cases
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();

CREATE TRIGGER tr_organization_legal_hold_decision_insert
BEFORE INSERT ON organization.legal_hold_decisions
FOR EACH ROW EXECUTE FUNCTION organization.guard_legal_hold_decision_insert();

CREATE CONSTRAINT TRIGGER ct_organization_legal_hold_snapshot_decision
AFTER INSERT OR UPDATE ON organization.legal_hold_cases
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION organization.assert_legal_hold_snapshot_has_decision();

-- ---------------------------------------------------------------------------
-- 3. Idempotency and authoritative coverage evidence
-- ---------------------------------------------------------------------------

CREATE TABLE organization.legal_hold_idempotency (
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    idempotency_key text NOT NULL CHECK (btrim(idempotency_key) <> ''),
    command_fingerprint_sha256 char(64) NOT NULL CHECK (command_fingerprint_sha256 ~ '^[0-9a-f]{64}$'),
    result_id uuid NOT NULL CHECK (result_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    recorded_at_utc timestamptz NOT NULL,
    PRIMARY KEY (resource_kind, resource_id, idempotency_key)
);

COMMENT ON TABLE organization.legal_hold_idempotency IS
  'Immutable resource-scoped command fingerprint/result records. Replays with changed payload must be rejected by the application.';

CREATE TABLE organization.legal_hold_coverage_evidence (
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    coverage_version bigint NOT NULL CHECK (coverage_version > 0),
    verified_surfaces integer NOT NULL CHECK (verified_surfaces BETWEEN 0 AND 127),
    policy_version text NOT NULL CHECK (btrim(policy_version) <> ''),
    verified_at_utc timestamptz NOT NULL,
    PRIMARY KEY (resource_kind, resource_id, coverage_version)
);

COMMENT ON TABLE organization.legal_hold_coverage_evidence IS
  'Append-only per-resource evidence for the seven Legal Hold surfaces. Clear is authoritative only when the latest evidence proves all 127 bits.';

CREATE INDEX ix_organization_legal_hold_coverage_latest
    ON organization.legal_hold_coverage_evidence
       (resource_kind, resource_id, coverage_version DESC);

-- ---------------------------------------------------------------------------
-- 4. Versioned retention schedule, classification and trusted trigger evidence
-- ---------------------------------------------------------------------------

CREATE TABLE organization.retention_schedules (
    schedule_id uuid PRIMARY KEY,
    schedule_code text NOT NULL CHECK (btrim(schedule_code) <> ''),
    schedule_version text NOT NULL CHECK (btrim(schedule_version) <> ''),
    authority_status text NOT NULL CHECK (authority_status IN ('INTERNAL_BASELINE', 'AUTHORITY_APPROVED')),
    approval_reference text NOT NULL CHECK (btrim(approval_reference) <> ''),
    approved_by_reference text NOT NULL CHECK (btrim(approved_by_reference) <> ''),
    approved_at_utc timestamptz NOT NULL,
    legal_classification_confirmed boolean NOT NULL DEFAULT false,
    authority_code text NULL,
    authority_decision_reference text NULL,
    authority_evidence_sha256 char(64) NULL
        CHECK (authority_evidence_sha256 IS NULL OR authority_evidence_sha256 ~ '^[0-9a-f]{64}$'),
    authority_verified_by_account_id uuid NULL
        CHECK (authority_verified_by_account_id IS NULL OR authority_verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    authority_verified_at_utc timestamptz NULL,
    CONSTRAINT uq_organization_retention_schedule_version UNIQUE (schedule_code, schedule_version),
    CONSTRAINT uq_organization_retention_schedule_id_version UNIQUE (schedule_id, schedule_version),
    CONSTRAINT ck_organization_retention_schedule_authority CHECK (
        (authority_status = 'INTERNAL_BASELINE'
            AND legal_classification_confirmed = false
            AND authority_code IS NULL
            AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL
            AND authority_verified_at_utc IS NULL)
        OR
        (authority_status = 'AUTHORITY_APPROVED'
            AND legal_classification_confirmed = true
            AND authority_code IS NOT NULL AND btrim(authority_code) <> ''
            AND authority_decision_reference IS NOT NULL AND btrim(authority_decision_reference) <> ''
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL)
    )
);

COMMENT ON TABLE organization.retention_schedules IS
  'Append-only versioned schedule metadata. No legal schedule, jurisdiction or retention duration is seeded by Migration 0018. INTERNAL_BASELINE is not legal authority.';

CREATE TABLE organization.retention_schedule_rules (
    schedule_id uuid NOT NULL
        REFERENCES organization.retention_schedules(schedule_id) ON DELETE RESTRICT,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    trigger_kind text NOT NULL CHECK (trigger_kind IN (
        'FINANCIAL_YEAR_END',
        'SENSITIVE_CHANGE',
        'RECORD_CREATED_OR_APPROVED_CLOSED',
        'AUTHORITY_RELEASE'
    )),
    retention_period_years integer NULL CHECK (retention_period_years IS NULL OR retention_period_years > 0),
    PRIMARY KEY (schedule_id, record_class),
    CONSTRAINT ck_organization_retention_rule_class_trigger CHECK (
        (record_class = 1 AND trigger_kind = 'FINANCIAL_YEAR_END' AND retention_period_years IS NOT NULL)
        OR (record_class = 2 AND trigger_kind = 'SENSITIVE_CHANGE' AND retention_period_years IS NOT NULL)
        OR (record_class = 3 AND trigger_kind = 'RECORD_CREATED_OR_APPROVED_CLOSED' AND retention_period_years IS NOT NULL)
        OR (record_class = 4 AND trigger_kind = 'AUTHORITY_RELEASE' AND retention_period_years IS NULL)
    )
);

COMMENT ON TABLE organization.retention_schedule_rules IS
  'Version-bound rules: 1=commercial/financial, 2=sensitive ownership/permission change, 3=technical security log, 4=judicial/audit/Legal Hold evidence. No duration is seeded.';

CREATE TABLE organization.retention_classification_evidence (
    classification_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    classification_version bigint NOT NULL CHECK (classification_version > 0),
    schedule_id uuid NOT NULL,
    schedule_version text NOT NULL CHECK (btrim(schedule_version) <> ''),
    approval_reference text NOT NULL CHECK (btrim(approval_reference) <> ''),
    approved_by_reference text NOT NULL CHECK (btrim(approved_by_reference) <> ''),
    approved_at_utc timestamptz NOT NULL,
    legal_classification_confirmed boolean NOT NULL,
    CONSTRAINT uq_organization_retention_classification_version
        UNIQUE (resource_kind, resource_id, classification_version),
    CONSTRAINT uq_organization_retention_classification_resource
        UNIQUE (classification_evidence_id, resource_kind, resource_id),
    CONSTRAINT uq_organization_retention_classification_schedule_resource
        UNIQUE (classification_evidence_id, schedule_id, resource_kind, resource_id),
    CONSTRAINT fk_organization_retention_classification_schedule
        FOREIGN KEY (schedule_id, schedule_version)
        REFERENCES organization.retention_schedules(schedule_id, schedule_version)
        ON DELETE RESTRICT
);

CREATE FUNCTION organization.guard_retention_classification_authority()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_authority_status text;
BEGIN
    SELECT authority_status
      INTO v_authority_status
      FROM organization.retention_schedules
     WHERE schedule_id = NEW.schedule_id
       AND schedule_version = NEW.schedule_version;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Retention schedule version is not available'
            USING ERRCODE = '23503';
    END IF;
    IF NEW.legal_classification_confirmed AND v_authority_status <> 'AUTHORITY_APPROVED' THEN
        RAISE EXCEPTION 'Legal classification requires an authority-approved schedule version'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE TRIGGER tr_organization_retention_classification_authority
BEFORE INSERT ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.guard_retention_classification_authority();

CREATE INDEX ix_organization_retention_classification_resource
    ON organization.retention_classification_evidence
       (resource_kind, resource_id, classification_version DESC);

CREATE TABLE organization.retention_classification_classes (
    classification_evidence_id uuid NOT NULL,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    schedule_id uuid NOT NULL,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    PRIMARY KEY (classification_evidence_id, record_class),
    FOREIGN KEY (classification_evidence_id, schedule_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, schedule_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    FOREIGN KEY (schedule_id, record_class)
        REFERENCES organization.retention_schedule_rules(schedule_id, record_class)
        ON DELETE RESTRICT
);

COMMENT ON TABLE organization.retention_classification_classes IS
  'Explicit classified record classes. Class 0 (Unclassified) is represented by absence of approved classification evidence, never by a persisted rule.';

CREATE FUNCTION organization.assert_retention_classification_has_classes()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_evidence_id uuid;
BEGIN
    v_evidence_id := NEW.classification_evidence_id;
    IF NOT EXISTS (
        SELECT 1
          FROM organization.retention_classification_classes c
         WHERE c.classification_evidence_id = v_evidence_id
    ) THEN
        RAISE EXCEPTION 'Retention classification evidence % requires at least one class row', v_evidence_id
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$function$;

CREATE CONSTRAINT TRIGGER ct_organization_retention_classification_requires_classes
AFTER INSERT ON organization.retention_classification_evidence
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION organization.assert_retention_classification_has_classes();

CREATE TABLE organization.retention_trigger_evidence (
    trigger_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    trigger_version bigint NOT NULL CHECK (trigger_version > 0),
    classification_evidence_id uuid NULL,
    financial_year_end_utc timestamptz NULL,
    sensitive_change_recorded_at_utc timestamptz NULL,
    record_created_at_utc timestamptz NULL,
    approved_event_closed_at_utc timestamptz NULL,
    is_linked_to_commercial_financial_evidence boolean NOT NULL DEFAULT false,
    source_module_code text NOT NULL CHECK (source_module_code ~ '^[a-z][a-z0-9]*(\.[a-z][a-z0-9]*)+$'),
    source_record_reference text NOT NULL CHECK (btrim(source_record_reference) <> ''),
    source_evidence_sha256 char(64) NOT NULL CHECK (source_evidence_sha256 ~ '^[0-9a-f]{64}$'),
    verified_by_account_id uuid NOT NULL CHECK (verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    verified_at_utc timestamptz NOT NULL,
    CONSTRAINT uq_organization_retention_trigger_version
        UNIQUE (resource_kind, resource_id, trigger_version),
    CONSTRAINT fk_organization_retention_trigger_classification_resource
        FOREIGN KEY (classification_evidence_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    CONSTRAINT ck_organization_retention_trigger_anchor
        CHECK (
            financial_year_end_utc IS NOT NULL
            OR sensitive_change_recorded_at_utc IS NOT NULL
            OR record_created_at_utc IS NOT NULL
            OR approved_event_closed_at_utc IS NOT NULL
        )
);

CREATE INDEX ix_organization_retention_trigger_resource
    ON organization.retention_trigger_evidence
       (resource_kind, resource_id, trigger_version DESC);

COMMENT ON TABLE organization.retention_trigger_evidence IS
  'Append-only trusted timestamp anchors bound to an exact resource and optional classification evidence. Source digest/verifier attribution is required; client timestamps are not trusted by this schema.';

-- ---------------------------------------------------------------------------
-- 5. Append-only and lifecycle enforcement
-- ---------------------------------------------------------------------------



CREATE TRIGGER tr_organization_history_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_no_truncate
BEFORE TRUNCATE ON organization.relationship_history
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_history_changes_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history_changes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_changes_no_truncate
BEFORE TRUNCATE ON organization.relationship_history_changes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_decisions_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_decisions
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_decisions_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_decisions
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_idempotency_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_idempotency
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_idempotency_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_idempotency
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_coverage_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_coverage_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_coverage_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_coverage_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_cases_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_cases
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedule_rules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedule_rules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedule_rules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedule_rules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classification_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classification_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classes_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_classes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classes_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_classes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_trigger_immutable
BEFORE UPDATE OR DELETE ON organization.retention_trigger_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_trigger_no_truncate
BEFORE TRUNCATE ON organization.retention_trigger_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

-- Trigger functions are invoked only by the schema-owned triggers. Do not expose
-- direct function execution to PUBLIC. No schema/table grants are created here.
REVOKE ALL ON FUNCTION organization.assert_relationship_history_has_changes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_case_update() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_decision_insert() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_legal_hold_snapshot_has_decision() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_retention_classification_has_classes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_retention_classification_authority() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_row_mutation() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_truncate() FROM PUBLIC;
)),
    authority_verified_by_account_id uuid NULL
        CHECK (authority_verified_by_account_id IS NULL OR authority_verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    authority_verified_at_utc timestamptz NULL,
    CONSTRAINT uq_organization_retention_schedule_version UNIQUE (schedule_code, schedule_version),
    CONSTRAINT uq_organization_retention_schedule_id_version UNIQUE (schedule_id, schedule_version),
    CONSTRAINT ck_organization_retention_schedule_authority CHECK (
        (authority_status = 'INTERNAL_BASELINE'
            AND legal_classification_confirmed = false
            AND authority_code IS NULL
            AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL
            AND authority_verified_at_utc IS NULL)
        OR
        (authority_status = 'AUTHORITY_APPROVED'
            AND legal_classification_confirmed = true
            AND authority_code IS NOT NULL AND btrim(authority_code) <> ''
            AND authority_decision_reference IS NOT NULL AND btrim(authority_decision_reference) <> ''
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL)
    )
);

COMMENT ON TABLE organization.retention_schedules IS
  'Append-only versioned schedule metadata. No legal schedule, jurisdiction or retention duration is seeded by Migration 0018. INTERNAL_BASELINE is not legal authority.';

CREATE TABLE organization.retention_schedule_rules (
    schedule_id uuid NOT NULL
        REFERENCES organization.retention_schedules(schedule_id) ON DELETE RESTRICT,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    trigger_kind text NOT NULL CHECK (trigger_kind IN (
        'FINANCIAL_YEAR_END',
        'SENSITIVE_CHANGE',
        'RECORD_CREATED_OR_APPROVED_CLOSED',
        'AUTHORITY_RELEASE'
    )),
    retention_period_years integer NULL CHECK (retention_period_years IS NULL OR retention_period_years > 0),
    PRIMARY KEY (schedule_id, record_class),
    CONSTRAINT ck_organization_retention_rule_class_trigger CHECK (
        (record_class = 1 AND trigger_kind = 'FINANCIAL_YEAR_END' AND retention_period_years IS NOT NULL)
        OR (record_class = 2 AND trigger_kind = 'SENSITIVE_CHANGE' AND retention_period_years IS NOT NULL)
        OR (record_class = 3 AND trigger_kind = 'RECORD_CREATED_OR_APPROVED_CLOSED' AND retention_period_years IS NOT NULL)
        OR (record_class = 4 AND trigger_kind = 'AUTHORITY_RELEASE' AND retention_period_years IS NULL)
    )
);

COMMENT ON TABLE organization.retention_schedule_rules IS
  'Version-bound rules: 1=commercial/financial, 2=sensitive ownership/permission change, 3=technical security log, 4=judicial/audit/Legal Hold evidence. No duration is seeded.';

CREATE TABLE organization.retention_classification_evidence (
    classification_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    classification_version bigint NOT NULL CHECK (classification_version > 0),
    schedule_id uuid NOT NULL,
    schedule_version text NOT NULL CHECK (btrim(schedule_version) <> ''),
    approval_reference text NOT NULL CHECK (btrim(approval_reference) <> ''),
    approved_by_reference text NOT NULL CHECK (btrim(approved_by_reference) <> ''),
    approved_at_utc timestamptz NOT NULL,
    legal_classification_confirmed boolean NOT NULL,
    CONSTRAINT uq_organization_retention_classification_version
        UNIQUE (resource_kind, resource_id, classification_version),
    CONSTRAINT uq_organization_retention_classification_resource
        UNIQUE (classification_evidence_id, resource_kind, resource_id),
    CONSTRAINT uq_organization_retention_classification_schedule_resource
        UNIQUE (classification_evidence_id, schedule_id, resource_kind, resource_id),
    CONSTRAINT fk_organization_retention_classification_schedule
        FOREIGN KEY (schedule_id, schedule_version)
        REFERENCES organization.retention_schedules(schedule_id, schedule_version)
        ON DELETE RESTRICT
);

CREATE FUNCTION organization.guard_retention_classification_authority()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_authority_status text;
BEGIN
    SELECT authority_status
      INTO v_authority_status
      FROM organization.retention_schedules
     WHERE schedule_id = NEW.schedule_id
       AND schedule_version = NEW.schedule_version;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Retention schedule version is not available'
            USING ERRCODE = '23503';
    END IF;
    IF NEW.legal_classification_confirmed AND v_authority_status <> 'AUTHORITY_APPROVED' THEN
        RAISE EXCEPTION 'Legal classification requires an authority-approved schedule version'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE TRIGGER tr_organization_retention_classification_authority
BEFORE INSERT ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.guard_retention_classification_authority();

CREATE INDEX ix_organization_retention_classification_resource
    ON organization.retention_classification_evidence
       (resource_kind, resource_id, classification_version DESC);

CREATE TABLE organization.retention_classification_classes (
    classification_evidence_id uuid NOT NULL,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    schedule_id uuid NOT NULL,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    PRIMARY KEY (classification_evidence_id, record_class),
    FOREIGN KEY (classification_evidence_id, schedule_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, schedule_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    FOREIGN KEY (schedule_id, record_class)
        REFERENCES organization.retention_schedule_rules(schedule_id, record_class)
        ON DELETE RESTRICT
);

COMMENT ON TABLE organization.retention_classification_classes IS
  'Explicit classified record classes. Class 0 (Unclassified) is represented by absence of approved classification evidence, never by a persisted rule.';

CREATE FUNCTION organization.assert_retention_classification_has_classes()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_evidence_id uuid;
BEGIN
    v_evidence_id := NEW.classification_evidence_id;
    IF NOT EXISTS (
        SELECT 1
          FROM organization.retention_classification_classes c
         WHERE c.classification_evidence_id = v_evidence_id
    ) THEN
        RAISE EXCEPTION 'Retention classification evidence % requires at least one class row', v_evidence_id
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$function$;

CREATE CONSTRAINT TRIGGER ct_organization_retention_classification_requires_classes
AFTER INSERT ON organization.retention_classification_evidence
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION organization.assert_retention_classification_has_classes();

CREATE TABLE organization.retention_trigger_evidence (
    trigger_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    trigger_version bigint NOT NULL CHECK (trigger_version > 0),
    classification_evidence_id uuid NULL,
    financial_year_end_utc timestamptz NULL,
    sensitive_change_recorded_at_utc timestamptz NULL,
    record_created_at_utc timestamptz NULL,
    approved_event_closed_at_utc timestamptz NULL,
    is_linked_to_commercial_financial_evidence boolean NOT NULL DEFAULT false,
    source_module_code text NOT NULL CHECK (source_module_code ~ '^[a-z][a-z0-9]*(\.[a-z][a-z0-9]*)+$'),
    source_record_reference text NOT NULL CHECK (btrim(source_record_reference) <> ''),
    source_evidence_sha256 char(64) NOT NULL CHECK (source_evidence_sha256 ~ '^[0-9a-f]{64}$'),
    verified_by_account_id uuid NOT NULL CHECK (verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    verified_at_utc timestamptz NOT NULL,
    CONSTRAINT uq_organization_retention_trigger_version
        UNIQUE (resource_kind, resource_id, trigger_version),
    CONSTRAINT fk_organization_retention_trigger_classification_resource
        FOREIGN KEY (classification_evidence_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    CONSTRAINT ck_organization_retention_trigger_anchor
        CHECK (
            financial_year_end_utc IS NOT NULL
            OR sensitive_change_recorded_at_utc IS NOT NULL
            OR record_created_at_utc IS NOT NULL
            OR approved_event_closed_at_utc IS NOT NULL
        )
);

CREATE INDEX ix_organization_retention_trigger_resource
    ON organization.retention_trigger_evidence
       (resource_kind, resource_id, trigger_version DESC);

COMMENT ON TABLE organization.retention_trigger_evidence IS
  'Append-only trusted timestamp anchors bound to an exact resource and optional classification evidence. Source digest/verifier attribution is required; client timestamps are not trusted by this schema.';

-- ---------------------------------------------------------------------------
-- 5. Append-only and lifecycle enforcement
-- ---------------------------------------------------------------------------



CREATE TRIGGER tr_organization_history_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_no_truncate
BEFORE TRUNCATE ON organization.relationship_history
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_history_changes_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history_changes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_changes_no_truncate
BEFORE TRUNCATE ON organization.relationship_history_changes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_decisions_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_decisions
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_decisions_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_decisions
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_idempotency_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_idempotency
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_idempotency_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_idempotency
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_coverage_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_coverage_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_coverage_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_coverage_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_cases_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_cases
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedule_rules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedule_rules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedule_rules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedule_rules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classification_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classification_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classes_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_classes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classes_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_classes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_trigger_immutable
BEFORE UPDATE OR DELETE ON organization.retention_trigger_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_trigger_no_truncate
BEFORE TRUNCATE ON organization.retention_trigger_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

-- Trigger functions are invoked only by the schema-owned triggers. Do not expose
-- direct function execution to PUBLIC. No schema/table grants are created here.
REVOKE ALL ON FUNCTION organization.assert_relationship_history_has_changes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_case_update() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_decision_insert() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_legal_hold_snapshot_has_decision() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_retention_classification_has_classes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_retention_classification_authority() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_row_mutation() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_truncate() FROM PUBLIC;
)),
    authority_verified_by_account_id uuid NULL
        CHECK (authority_verified_by_account_id IS NULL OR authority_verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    authority_verified_at_utc timestamptz NULL,
    CONSTRAINT uq_organization_legal_hold_decision_version UNIQUE (hold_id, case_version),
    CONSTRAINT ck_organization_legal_hold_transition_shape CHECK (
        (case_version = 1 AND from_state = 1 AND to_state = 1
            AND approver_account_id IS NULL
            AND authority_code IS NULL AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL AND authority_verified_at_utc IS NULL)
        OR
        (case_version > 1 AND (
            (from_state = 1 AND to_state IN (2, 4))
            OR (from_state = 2 AND to_state = 3)
            OR (from_state = 3 AND to_state = 5)
        ))
    ),
    CONSTRAINT ck_organization_legal_hold_authority_evidence_all_or_none CHECK (
        (authority_code IS NULL AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL AND authority_verified_at_utc IS NULL)
        OR
        (btrim(authority_code) <> '' AND btrim(authority_decision_reference) <> ''
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL)
    ),
    CONSTRAINT ck_organization_legal_hold_transition_authority CHECK (
        (to_state IN (2, 4, 5)
            AND approver_account_id IS NOT NULL
            AND authority_code IS NOT NULL
            AND authority_decision_reference IS NOT NULL
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL
            AND evidence_reference = authority_decision_reference)
        OR
        (to_state IN (1, 3)
            AND approver_account_id IS NULL
            AND authority_code IS NULL
            AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL
            AND authority_verified_at_utc IS NULL)
    )
);

COMMENT ON TABLE organization.legal_hold_decisions IS
  'Append-only Legal Hold transition ledger. Authority fields contain verified evidence references and SHA-256 digest; this table does not establish legal competence.';

CREATE INDEX ix_organization_legal_hold_decisions_timeline
    ON organization.legal_hold_decisions (hold_id, case_version, decision_id);

CREATE FUNCTION organization.guard_legal_hold_case_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
BEGIN
    IF NEW.hold_id IS DISTINCT FROM OLD.hold_id
       OR NEW.resource_kind IS DISTINCT FROM OLD.resource_kind
       OR NEW.resource_id IS DISTINCT FROM OLD.resource_id
       OR NEW.requested_by_account_id IS DISTINCT FROM OLD.requested_by_account_id
       OR NEW.reason IS DISTINCT FROM OLD.reason
       OR NEW.request_evidence_reference IS DISTINCT FROM OLD.request_evidence_reference
       OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
       OR NEW.requested_at_utc IS DISTINCT FROM OLD.requested_at_utc THEN
        RAISE EXCEPTION 'Legal Hold case request identity and evidence are immutable'
            USING ERRCODE = '55000';
    END IF;

    IF NEW.case_version <> OLD.case_version + 1 THEN
        RAISE EXCEPTION 'Legal Hold case version must increment by exactly one'
            USING ERRCODE = '23514';
    END IF;

    IF NOT (
        (OLD.state = 1 AND NEW.state IN (2, 4))
        OR (OLD.state = 2 AND NEW.state = 3)
        OR (OLD.state = 3 AND NEW.state = 5)
    ) THEN
        RAISE EXCEPTION 'Illegal Legal Hold state transition: % -> %', OLD.state, NEW.state
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE FUNCTION organization.guard_legal_hold_decision_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_requester uuid;
    v_previous_state smallint;
BEGIN
    SELECT requested_by_account_id
      INTO v_requester
      FROM organization.legal_hold_cases
     WHERE hold_id = NEW.hold_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Legal Hold case % does not exist', NEW.hold_id
            USING ERRCODE = '23503';
    END IF;

    IF NEW.case_version = 1 THEN
        IF NEW.actor_account_id <> v_requester
           OR NEW.from_state <> 1 OR NEW.to_state <> 1 THEN
            RAISE EXCEPTION 'Initial Legal Hold decision must be the requester Pending -> Pending record'
                USING ERRCODE = '23514';
        END IF;
    ELSE
        SELECT to_state
          INTO v_previous_state
          FROM organization.legal_hold_decisions
         WHERE hold_id = NEW.hold_id
           AND case_version = NEW.case_version - 1;
        IF NOT FOUND OR v_previous_state <> NEW.from_state THEN
            RAISE EXCEPTION 'Legal Hold decision must continue the immediately preceding case version'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    IF NEW.to_state IN (2, 4, 5) THEN
        IF NEW.actor_account_id = v_requester
           OR NEW.approver_account_id = v_requester
           OR NEW.actor_account_id = NEW.approver_account_id
           OR NEW.authority_verified_by_account_id = v_requester
           OR NEW.authority_verified_by_account_id = NEW.actor_account_id
           OR NEW.authority_verified_by_account_id = NEW.approver_account_id THEN
            RAISE EXCEPTION 'Legal Hold requester, decision maker and evidence verifier must be distinct'
                USING ERRCODE = '23514';
        END IF;
    END IF;
    RETURN NEW;
END;
$function$;

CREATE FUNCTION organization.assert_legal_hold_snapshot_has_decision()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_hold_id uuid;
    v_state smallint;
    v_version bigint;
    v_decision_state smallint;
BEGIN
    v_hold_id := NEW.hold_id;
    SELECT state, case_version
      INTO v_state, v_version
      FROM organization.legal_hold_cases
     WHERE hold_id = v_hold_id;
    IF NOT FOUND THEN
        RETURN NULL;
    END IF;

    SELECT to_state
      INTO v_decision_state
      FROM organization.legal_hold_decisions
     WHERE hold_id = v_hold_id
       AND case_version = v_version;
    IF NOT FOUND OR v_decision_state <> v_state THEN
        RAISE EXCEPTION 'Legal Hold case % version % has no matching immutable decision', v_hold_id, v_version
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$function$;

CREATE TRIGGER tr_organization_legal_hold_case_update
BEFORE UPDATE ON organization.legal_hold_cases
FOR EACH ROW EXECUTE FUNCTION organization.guard_legal_hold_case_update();

CREATE TRIGGER tr_organization_legal_hold_case_delete
BEFORE DELETE ON organization.legal_hold_cases
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();

CREATE TRIGGER tr_organization_legal_hold_decision_insert
BEFORE INSERT ON organization.legal_hold_decisions
FOR EACH ROW EXECUTE FUNCTION organization.guard_legal_hold_decision_insert();

CREATE CONSTRAINT TRIGGER ct_organization_legal_hold_snapshot_decision
AFTER INSERT OR UPDATE ON organization.legal_hold_cases
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION organization.assert_legal_hold_snapshot_has_decision();

-- ---------------------------------------------------------------------------
-- 3. Idempotency and authoritative coverage evidence
-- ---------------------------------------------------------------------------

CREATE TABLE organization.legal_hold_idempotency (
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    idempotency_key text NOT NULL CHECK (btrim(idempotency_key) <> ''),
    command_fingerprint_sha256 char(64) NOT NULL CHECK (command_fingerprint_sha256 ~ '^[0-9a-f]{64}$'),
    result_id uuid NOT NULL CHECK (result_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    recorded_at_utc timestamptz NOT NULL,
    PRIMARY KEY (resource_kind, resource_id, idempotency_key)
);

COMMENT ON TABLE organization.legal_hold_idempotency IS
  'Immutable resource-scoped command fingerprint/result records. Replays with changed payload must be rejected by the application.';

CREATE TABLE organization.legal_hold_coverage_evidence (
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    coverage_version bigint NOT NULL CHECK (coverage_version > 0),
    verified_surfaces integer NOT NULL CHECK (verified_surfaces BETWEEN 0 AND 127),
    policy_version text NOT NULL CHECK (btrim(policy_version) <> ''),
    verified_at_utc timestamptz NOT NULL,
    PRIMARY KEY (resource_kind, resource_id, coverage_version)
);

COMMENT ON TABLE organization.legal_hold_coverage_evidence IS
  'Append-only per-resource evidence for the seven Legal Hold surfaces. Clear is authoritative only when the latest evidence proves all 127 bits.';

CREATE INDEX ix_organization_legal_hold_coverage_latest
    ON organization.legal_hold_coverage_evidence
       (resource_kind, resource_id, coverage_version DESC);

-- ---------------------------------------------------------------------------
-- 4. Versioned retention schedule, classification and trusted trigger evidence
-- ---------------------------------------------------------------------------

CREATE TABLE organization.retention_schedules (
    schedule_id uuid PRIMARY KEY,
    schedule_code text NOT NULL CHECK (btrim(schedule_code) <> ''),
    schedule_version text NOT NULL CHECK (btrim(schedule_version) <> ''),
    authority_status text NOT NULL CHECK (authority_status IN ('INTERNAL_BASELINE', 'AUTHORITY_APPROVED')),
    approval_reference text NOT NULL CHECK (btrim(approval_reference) <> ''),
    approved_by_reference text NOT NULL CHECK (btrim(approved_by_reference) <> ''),
    approved_at_utc timestamptz NOT NULL,
    legal_classification_confirmed boolean NOT NULL DEFAULT false,
    authority_code text NULL,
    authority_decision_reference text NULL,
    authority_evidence_sha256 char(64) NULL
        CHECK (authority_evidence_sha256 IS NULL OR authority_evidence_sha256 ~ '^[0-9a-f]{64}$'),
    authority_verified_by_account_id uuid NULL
        CHECK (authority_verified_by_account_id IS NULL OR authority_verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    authority_verified_at_utc timestamptz NULL,
    CONSTRAINT uq_organization_retention_schedule_version UNIQUE (schedule_code, schedule_version),
    CONSTRAINT uq_organization_retention_schedule_id_version UNIQUE (schedule_id, schedule_version),
    CONSTRAINT ck_organization_retention_schedule_authority CHECK (
        (authority_status = 'INTERNAL_BASELINE'
            AND legal_classification_confirmed = false
            AND authority_code IS NULL
            AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL
            AND authority_verified_at_utc IS NULL)
        OR
        (authority_status = 'AUTHORITY_APPROVED'
            AND legal_classification_confirmed = true
            AND authority_code IS NOT NULL AND btrim(authority_code) <> ''
            AND authority_decision_reference IS NOT NULL AND btrim(authority_decision_reference) <> ''
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL)
    )
);

COMMENT ON TABLE organization.retention_schedules IS
  'Append-only versioned schedule metadata. No legal schedule, jurisdiction or retention duration is seeded by Migration 0018. INTERNAL_BASELINE is not legal authority.';

CREATE TABLE organization.retention_schedule_rules (
    schedule_id uuid NOT NULL
        REFERENCES organization.retention_schedules(schedule_id) ON DELETE RESTRICT,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    trigger_kind text NOT NULL CHECK (trigger_kind IN (
        'FINANCIAL_YEAR_END',
        'SENSITIVE_CHANGE',
        'RECORD_CREATED_OR_APPROVED_CLOSED',
        'AUTHORITY_RELEASE'
    )),
    retention_period_years integer NULL CHECK (retention_period_years IS NULL OR retention_period_years > 0),
    PRIMARY KEY (schedule_id, record_class),
    CONSTRAINT ck_organization_retention_rule_class_trigger CHECK (
        (record_class = 1 AND trigger_kind = 'FINANCIAL_YEAR_END' AND retention_period_years IS NOT NULL)
        OR (record_class = 2 AND trigger_kind = 'SENSITIVE_CHANGE' AND retention_period_years IS NOT NULL)
        OR (record_class = 3 AND trigger_kind = 'RECORD_CREATED_OR_APPROVED_CLOSED' AND retention_period_years IS NOT NULL)
        OR (record_class = 4 AND trigger_kind = 'AUTHORITY_RELEASE' AND retention_period_years IS NULL)
    )
);

COMMENT ON TABLE organization.retention_schedule_rules IS
  'Version-bound rules: 1=commercial/financial, 2=sensitive ownership/permission change, 3=technical security log, 4=judicial/audit/Legal Hold evidence. No duration is seeded.';

CREATE TABLE organization.retention_classification_evidence (
    classification_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    classification_version bigint NOT NULL CHECK (classification_version > 0),
    schedule_id uuid NOT NULL,
    schedule_version text NOT NULL CHECK (btrim(schedule_version) <> ''),
    approval_reference text NOT NULL CHECK (btrim(approval_reference) <> ''),
    approved_by_reference text NOT NULL CHECK (btrim(approved_by_reference) <> ''),
    approved_at_utc timestamptz NOT NULL,
    legal_classification_confirmed boolean NOT NULL,
    CONSTRAINT uq_organization_retention_classification_version
        UNIQUE (resource_kind, resource_id, classification_version),
    CONSTRAINT uq_organization_retention_classification_resource
        UNIQUE (classification_evidence_id, resource_kind, resource_id),
    CONSTRAINT uq_organization_retention_classification_schedule_resource
        UNIQUE (classification_evidence_id, schedule_id, resource_kind, resource_id),
    CONSTRAINT fk_organization_retention_classification_schedule
        FOREIGN KEY (schedule_id, schedule_version)
        REFERENCES organization.retention_schedules(schedule_id, schedule_version)
        ON DELETE RESTRICT
);

CREATE FUNCTION organization.guard_retention_classification_authority()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_authority_status text;
BEGIN
    SELECT authority_status
      INTO v_authority_status
      FROM organization.retention_schedules
     WHERE schedule_id = NEW.schedule_id
       AND schedule_version = NEW.schedule_version;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Retention schedule version is not available'
            USING ERRCODE = '23503';
    END IF;
    IF NEW.legal_classification_confirmed AND v_authority_status <> 'AUTHORITY_APPROVED' THEN
        RAISE EXCEPTION 'Legal classification requires an authority-approved schedule version'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE TRIGGER tr_organization_retention_classification_authority
BEFORE INSERT ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.guard_retention_classification_authority();

CREATE INDEX ix_organization_retention_classification_resource
    ON organization.retention_classification_evidence
       (resource_kind, resource_id, classification_version DESC);

CREATE TABLE organization.retention_classification_classes (
    classification_evidence_id uuid NOT NULL,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    schedule_id uuid NOT NULL,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    PRIMARY KEY (classification_evidence_id, record_class),
    FOREIGN KEY (classification_evidence_id, schedule_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, schedule_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    FOREIGN KEY (schedule_id, record_class)
        REFERENCES organization.retention_schedule_rules(schedule_id, record_class)
        ON DELETE RESTRICT
);

COMMENT ON TABLE organization.retention_classification_classes IS
  'Explicit classified record classes. Class 0 (Unclassified) is represented by absence of approved classification evidence, never by a persisted rule.';

CREATE FUNCTION organization.assert_retention_classification_has_classes()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_evidence_id uuid;
BEGIN
    v_evidence_id := NEW.classification_evidence_id;
    IF NOT EXISTS (
        SELECT 1
          FROM organization.retention_classification_classes c
         WHERE c.classification_evidence_id = v_evidence_id
    ) THEN
        RAISE EXCEPTION 'Retention classification evidence % requires at least one class row', v_evidence_id
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$function$;

CREATE CONSTRAINT TRIGGER ct_organization_retention_classification_requires_classes
AFTER INSERT ON organization.retention_classification_evidence
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION organization.assert_retention_classification_has_classes();

CREATE TABLE organization.retention_trigger_evidence (
    trigger_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    trigger_version bigint NOT NULL CHECK (trigger_version > 0),
    classification_evidence_id uuid NULL,
    financial_year_end_utc timestamptz NULL,
    sensitive_change_recorded_at_utc timestamptz NULL,
    record_created_at_utc timestamptz NULL,
    approved_event_closed_at_utc timestamptz NULL,
    is_linked_to_commercial_financial_evidence boolean NOT NULL DEFAULT false,
    source_module_code text NOT NULL CHECK (source_module_code ~ '^[a-z][a-z0-9]*(\.[a-z][a-z0-9]*)+$'),
    source_record_reference text NOT NULL CHECK (btrim(source_record_reference) <> ''),
    source_evidence_sha256 char(64) NOT NULL CHECK (source_evidence_sha256 ~ '^[0-9a-f]{64}$'),
    verified_by_account_id uuid NOT NULL CHECK (verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    verified_at_utc timestamptz NOT NULL,
    CONSTRAINT uq_organization_retention_trigger_version
        UNIQUE (resource_kind, resource_id, trigger_version),
    CONSTRAINT fk_organization_retention_trigger_classification_resource
        FOREIGN KEY (classification_evidence_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    CONSTRAINT ck_organization_retention_trigger_anchor
        CHECK (
            financial_year_end_utc IS NOT NULL
            OR sensitive_change_recorded_at_utc IS NOT NULL
            OR record_created_at_utc IS NOT NULL
            OR approved_event_closed_at_utc IS NOT NULL
        )
);

CREATE INDEX ix_organization_retention_trigger_resource
    ON organization.retention_trigger_evidence
       (resource_kind, resource_id, trigger_version DESC);

COMMENT ON TABLE organization.retention_trigger_evidence IS
  'Append-only trusted timestamp anchors bound to an exact resource and optional classification evidence. Source digest/verifier attribution is required; client timestamps are not trusted by this schema.';

-- ---------------------------------------------------------------------------
-- 5. Append-only and lifecycle enforcement
-- ---------------------------------------------------------------------------



CREATE TRIGGER tr_organization_history_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_no_truncate
BEFORE TRUNCATE ON organization.relationship_history
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_history_changes_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history_changes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_changes_no_truncate
BEFORE TRUNCATE ON organization.relationship_history_changes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_decisions_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_decisions
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_decisions_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_decisions
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_idempotency_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_idempotency
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_idempotency_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_idempotency
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_coverage_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_coverage_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_coverage_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_coverage_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_cases_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_cases
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedule_rules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedule_rules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedule_rules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedule_rules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classification_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classification_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classes_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_classes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classes_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_classes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_trigger_immutable
BEFORE UPDATE OR DELETE ON organization.retention_trigger_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_trigger_no_truncate
BEFORE TRUNCATE ON organization.retention_trigger_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

-- Trigger functions are invoked only by the schema-owned triggers. Do not expose
-- direct function execution to PUBLIC. No schema/table grants are created here.
REVOKE ALL ON FUNCTION organization.assert_relationship_history_has_changes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_case_update() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_decision_insert() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_legal_hold_snapshot_has_decision() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_retention_classification_has_classes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_retention_classification_authority() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_row_mutation() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_truncate() FROM PUBLIC;

    ),
    result_id uuid NOT NULL CHECK (result_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    recorded_at_utc timestamptz NOT NULL,
    PRIMARY KEY (resource_kind, resource_id, idempotency_key)
);

COMMENT ON TABLE organization.legal_hold_idempotency IS
  'Immutable resource-scoped command fingerprint/result records. Replays with changed payload must be rejected by the application.';

CREATE TABLE organization.legal_hold_coverage_evidence (
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    coverage_version bigint NOT NULL CHECK (coverage_version > 0),
    verified_surfaces integer NOT NULL CHECK (verified_surfaces BETWEEN 0 AND 127),
    policy_version text NOT NULL CHECK (btrim(policy_version) <> ''),
    verified_at_utc timestamptz NOT NULL,
    PRIMARY KEY (resource_kind, resource_id, coverage_version)
);

COMMENT ON TABLE organization.legal_hold_coverage_evidence IS
  'Append-only per-resource evidence for the seven Legal Hold surfaces. Clear is authoritative only when the latest evidence proves all 127 bits.';

CREATE INDEX ix_organization_legal_hold_coverage_latest
    ON organization.legal_hold_coverage_evidence
       (resource_kind, resource_id, coverage_version DESC);

-- ---------------------------------------------------------------------------
-- 4. Versioned retention schedule, classification and trusted trigger evidence
-- ---------------------------------------------------------------------------

CREATE TABLE organization.retention_schedules (
    schedule_id uuid PRIMARY KEY,
    schedule_code text NOT NULL CHECK (btrim(schedule_code) <> ''),
    schedule_version text NOT NULL CHECK (btrim(schedule_version) <> ''),
    authority_status text NOT NULL CHECK (authority_status IN ('INTERNAL_BASELINE', 'AUTHORITY_APPROVED')),
    approval_reference text NOT NULL CHECK (btrim(approval_reference) <> ''),
    approved_by_reference text NOT NULL CHECK (btrim(approved_by_reference) <> ''),
    approved_at_utc timestamptz NOT NULL,
    legal_classification_confirmed boolean NOT NULL DEFAULT false,
    authority_code text NULL,
    authority_decision_reference text NULL,
    authority_evidence_sha256 char(64) NULL
        CHECK (authority_evidence_sha256 IS NULL OR authority_evidence_sha256 ~ '^[0-9a-f]{64}$'),
    authority_verified_by_account_id uuid NULL
        CHECK (authority_verified_by_account_id IS NULL OR authority_verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    authority_verified_at_utc timestamptz NULL,
    CONSTRAINT uq_organization_retention_schedule_version UNIQUE (schedule_code, schedule_version),
    CONSTRAINT uq_organization_retention_schedule_id_version UNIQUE (schedule_id, schedule_version),
    CONSTRAINT ck_organization_retention_schedule_authority CHECK (
        (authority_status = 'INTERNAL_BASELINE'
            AND legal_classification_confirmed = false
            AND authority_code IS NULL
            AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL
            AND authority_verified_at_utc IS NULL)
        OR
        (authority_status = 'AUTHORITY_APPROVED'
            AND legal_classification_confirmed = true
            AND authority_code IS NOT NULL AND btrim(authority_code) <> ''
            AND authority_decision_reference IS NOT NULL AND btrim(authority_decision_reference) <> ''
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL)
    )
);

COMMENT ON TABLE organization.retention_schedules IS
  'Append-only versioned schedule metadata. No legal schedule, jurisdiction or retention duration is seeded by Migration 0018. INTERNAL_BASELINE is not legal authority.';

CREATE TABLE organization.retention_schedule_rules (
    schedule_id uuid NOT NULL
        REFERENCES organization.retention_schedules(schedule_id) ON DELETE RESTRICT,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    trigger_kind text NOT NULL CHECK (trigger_kind IN (
        'FINANCIAL_YEAR_END',
        'SENSITIVE_CHANGE',
        'RECORD_CREATED_OR_APPROVED_CLOSED',
        'AUTHORITY_RELEASE'
    )),
    retention_period_years integer NULL CHECK (retention_period_years IS NULL OR retention_period_years > 0),
    PRIMARY KEY (schedule_id, record_class),
    CONSTRAINT ck_organization_retention_rule_class_trigger CHECK (
        (record_class = 1 AND trigger_kind = 'FINANCIAL_YEAR_END' AND retention_period_years IS NOT NULL)
        OR (record_class = 2 AND trigger_kind = 'SENSITIVE_CHANGE' AND retention_period_years IS NOT NULL)
        OR (record_class = 3 AND trigger_kind = 'RECORD_CREATED_OR_APPROVED_CLOSED' AND retention_period_years IS NOT NULL)
        OR (record_class = 4 AND trigger_kind = 'AUTHORITY_RELEASE' AND retention_period_years IS NULL)
    )
);

COMMENT ON TABLE organization.retention_schedule_rules IS
  'Version-bound rules: 1=commercial/financial, 2=sensitive ownership/permission change, 3=technical security log, 4=judicial/audit/Legal Hold evidence. No duration is seeded.';

CREATE TABLE organization.retention_classification_evidence (
    classification_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    classification_version bigint NOT NULL CHECK (classification_version > 0),
    schedule_id uuid NOT NULL,
    schedule_version text NOT NULL CHECK (btrim(schedule_version) <> ''),
    approval_reference text NOT NULL CHECK (btrim(approval_reference) <> ''),
    approved_by_reference text NOT NULL CHECK (btrim(approved_by_reference) <> ''),
    approved_at_utc timestamptz NOT NULL,
    legal_classification_confirmed boolean NOT NULL,
    CONSTRAINT uq_organization_retention_classification_version
        UNIQUE (resource_kind, resource_id, classification_version),
    CONSTRAINT uq_organization_retention_classification_resource
        UNIQUE (classification_evidence_id, resource_kind, resource_id),
    CONSTRAINT uq_organization_retention_classification_schedule_resource
        UNIQUE (classification_evidence_id, schedule_id, resource_kind, resource_id),
    CONSTRAINT fk_organization_retention_classification_schedule
        FOREIGN KEY (schedule_id, schedule_version)
        REFERENCES organization.retention_schedules(schedule_id, schedule_version)
        ON DELETE RESTRICT
);

CREATE FUNCTION organization.guard_retention_classification_authority()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_authority_status text;
BEGIN
    SELECT authority_status
      INTO v_authority_status
      FROM organization.retention_schedules
     WHERE schedule_id = NEW.schedule_id
       AND schedule_version = NEW.schedule_version;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Retention schedule version is not available'
            USING ERRCODE = '23503';
    END IF;
    IF NEW.legal_classification_confirmed AND v_authority_status <> 'AUTHORITY_APPROVED' THEN
        RAISE EXCEPTION 'Legal classification requires an authority-approved schedule version'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE TRIGGER tr_organization_retention_classification_authority
BEFORE INSERT ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.guard_retention_classification_authority();

CREATE INDEX ix_organization_retention_classification_resource
    ON organization.retention_classification_evidence
       (resource_kind, resource_id, classification_version DESC);

CREATE TABLE organization.retention_classification_classes (
    classification_evidence_id uuid NOT NULL,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    schedule_id uuid NOT NULL,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    PRIMARY KEY (classification_evidence_id, record_class),
    FOREIGN KEY (classification_evidence_id, schedule_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, schedule_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    FOREIGN KEY (schedule_id, record_class)
        REFERENCES organization.retention_schedule_rules(schedule_id, record_class)
        ON DELETE RESTRICT
);

COMMENT ON TABLE organization.retention_classification_classes IS
  'Explicit classified record classes. Class 0 (Unclassified) is represented by absence of approved classification evidence, never by a persisted rule.';

CREATE FUNCTION organization.assert_retention_classification_has_classes()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_evidence_id uuid;
BEGIN
    v_evidence_id := NEW.classification_evidence_id;
    IF NOT EXISTS (
        SELECT 1
          FROM organization.retention_classification_classes c
         WHERE c.classification_evidence_id = v_evidence_id
    ) THEN
        RAISE EXCEPTION 'Retention classification evidence % requires at least one class row', v_evidence_id
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$function$;

CREATE CONSTRAINT TRIGGER ct_organization_retention_classification_requires_classes
AFTER INSERT ON organization.retention_classification_evidence
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION organization.assert_retention_classification_has_classes();

CREATE TABLE organization.retention_trigger_evidence (
    trigger_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    trigger_version bigint NOT NULL CHECK (trigger_version > 0),
    classification_evidence_id uuid NULL,
    financial_year_end_utc timestamptz NULL,
    sensitive_change_recorded_at_utc timestamptz NULL,
    record_created_at_utc timestamptz NULL,
    approved_event_closed_at_utc timestamptz NULL,
    is_linked_to_commercial_financial_evidence boolean NOT NULL DEFAULT false,
    source_module_code text NOT NULL CHECK (source_module_code ~ '^[a-z][a-z0-9]*(\.[a-z][a-z0-9]*)+$'),
    source_record_reference text NOT NULL CHECK (btrim(source_record_reference) <> ''),
    source_evidence_sha256 char(64) NOT NULL CHECK (source_evidence_sha256 ~ '^[0-9a-f]{64}$'),
    verified_by_account_id uuid NOT NULL CHECK (verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    verified_at_utc timestamptz NOT NULL,
    CONSTRAINT uq_organization_retention_trigger_version
        UNIQUE (resource_kind, resource_id, trigger_version),
    CONSTRAINT fk_organization_retention_trigger_classification_resource
        FOREIGN KEY (classification_evidence_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    CONSTRAINT ck_organization_retention_trigger_anchor
        CHECK (
            financial_year_end_utc IS NOT NULL
            OR sensitive_change_recorded_at_utc IS NOT NULL
            OR record_created_at_utc IS NOT NULL
            OR approved_event_closed_at_utc IS NOT NULL
        )
);

CREATE INDEX ix_organization_retention_trigger_resource
    ON organization.retention_trigger_evidence
       (resource_kind, resource_id, trigger_version DESC);

COMMENT ON TABLE organization.retention_trigger_evidence IS
  'Append-only trusted timestamp anchors bound to an exact resource and optional classification evidence. Source digest/verifier attribution is required; client timestamps are not trusted by this schema.';

-- ---------------------------------------------------------------------------
-- 5. Append-only and lifecycle enforcement
-- ---------------------------------------------------------------------------



CREATE TRIGGER tr_organization_history_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_no_truncate
BEFORE TRUNCATE ON organization.relationship_history
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_history_changes_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history_changes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_changes_no_truncate
BEFORE TRUNCATE ON organization.relationship_history_changes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_decisions_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_decisions
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_decisions_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_decisions
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_idempotency_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_idempotency
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_idempotency_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_idempotency
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_coverage_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_coverage_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_coverage_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_coverage_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_cases_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_cases
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedule_rules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedule_rules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedule_rules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedule_rules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classification_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classification_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classes_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_classes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classes_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_classes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_trigger_immutable
BEFORE UPDATE OR DELETE ON organization.retention_trigger_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_trigger_no_truncate
BEFORE TRUNCATE ON organization.retention_trigger_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

-- Trigger functions are invoked only by the schema-owned triggers. Do not expose
-- direct function execution to PUBLIC. No schema/table grants are created here.
REVOKE ALL ON FUNCTION organization.assert_relationship_history_has_changes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_case_update() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_decision_insert() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_legal_hold_snapshot_has_decision() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_retention_classification_has_classes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_retention_classification_authority() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_row_mutation() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_truncate() FROM PUBLIC;
)),
    authority_verified_by_account_id uuid NULL
        CHECK (authority_verified_by_account_id IS NULL OR authority_verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    authority_verified_at_utc timestamptz NULL,
    CONSTRAINT uq_organization_legal_hold_decision_version UNIQUE (hold_id, case_version),
    CONSTRAINT ck_organization_legal_hold_transition_shape CHECK (
        (case_version = 1 AND from_state = 1 AND to_state = 1
            AND approver_account_id IS NULL
            AND authority_code IS NULL AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL AND authority_verified_at_utc IS NULL)
        OR
        (case_version > 1 AND (
            (from_state = 1 AND to_state IN (2, 4))
            OR (from_state = 2 AND to_state = 3)
            OR (from_state = 3 AND to_state = 5)
        ))
    ),
    CONSTRAINT ck_organization_legal_hold_authority_evidence_all_or_none CHECK (
        (authority_code IS NULL AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL AND authority_verified_at_utc IS NULL)
        OR
        (btrim(authority_code) <> '' AND btrim(authority_decision_reference) <> ''
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL)
    ),
    CONSTRAINT ck_organization_legal_hold_transition_authority CHECK (
        (to_state IN (2, 4, 5)
            AND approver_account_id IS NOT NULL
            AND authority_code IS NOT NULL
            AND authority_decision_reference IS NOT NULL
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL
            AND evidence_reference = authority_decision_reference)
        OR
        (to_state IN (1, 3)
            AND approver_account_id IS NULL
            AND authority_code IS NULL
            AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL
            AND authority_verified_at_utc IS NULL)
    )
);

COMMENT ON TABLE organization.legal_hold_decisions IS
  'Append-only Legal Hold transition ledger. Authority fields contain verified evidence references and SHA-256 digest; this table does not establish legal competence.';

CREATE INDEX ix_organization_legal_hold_decisions_timeline
    ON organization.legal_hold_decisions (hold_id, case_version, decision_id);

CREATE FUNCTION organization.guard_legal_hold_case_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
BEGIN
    IF NEW.hold_id IS DISTINCT FROM OLD.hold_id
       OR NEW.resource_kind IS DISTINCT FROM OLD.resource_kind
       OR NEW.resource_id IS DISTINCT FROM OLD.resource_id
       OR NEW.requested_by_account_id IS DISTINCT FROM OLD.requested_by_account_id
       OR NEW.reason IS DISTINCT FROM OLD.reason
       OR NEW.request_evidence_reference IS DISTINCT FROM OLD.request_evidence_reference
       OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
       OR NEW.requested_at_utc IS DISTINCT FROM OLD.requested_at_utc THEN
        RAISE EXCEPTION 'Legal Hold case request identity and evidence are immutable'
            USING ERRCODE = '55000';
    END IF;

    IF NEW.case_version <> OLD.case_version + 1 THEN
        RAISE EXCEPTION 'Legal Hold case version must increment by exactly one'
            USING ERRCODE = '23514';
    END IF;

    IF NOT (
        (OLD.state = 1 AND NEW.state IN (2, 4))
        OR (OLD.state = 2 AND NEW.state = 3)
        OR (OLD.state = 3 AND NEW.state = 5)
    ) THEN
        RAISE EXCEPTION 'Illegal Legal Hold state transition: % -> %', OLD.state, NEW.state
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE FUNCTION organization.guard_legal_hold_decision_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_requester uuid;
    v_previous_state smallint;
BEGIN
    SELECT requested_by_account_id
      INTO v_requester
      FROM organization.legal_hold_cases
     WHERE hold_id = NEW.hold_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Legal Hold case % does not exist', NEW.hold_id
            USING ERRCODE = '23503';
    END IF;

    IF NEW.case_version = 1 THEN
        IF NEW.actor_account_id <> v_requester
           OR NEW.from_state <> 1 OR NEW.to_state <> 1 THEN
            RAISE EXCEPTION 'Initial Legal Hold decision must be the requester Pending -> Pending record'
                USING ERRCODE = '23514';
        END IF;
    ELSE
        SELECT to_state
          INTO v_previous_state
          FROM organization.legal_hold_decisions
         WHERE hold_id = NEW.hold_id
           AND case_version = NEW.case_version - 1;
        IF NOT FOUND OR v_previous_state <> NEW.from_state THEN
            RAISE EXCEPTION 'Legal Hold decision must continue the immediately preceding case version'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    IF NEW.to_state IN (2, 4, 5) THEN
        IF NEW.actor_account_id = v_requester
           OR NEW.approver_account_id = v_requester
           OR NEW.actor_account_id = NEW.approver_account_id
           OR NEW.authority_verified_by_account_id = v_requester
           OR NEW.authority_verified_by_account_id = NEW.actor_account_id
           OR NEW.authority_verified_by_account_id = NEW.approver_account_id THEN
            RAISE EXCEPTION 'Legal Hold requester, decision maker and evidence verifier must be distinct'
                USING ERRCODE = '23514';
        END IF;
    END IF;
    RETURN NEW;
END;
$function$;

CREATE FUNCTION organization.assert_legal_hold_snapshot_has_decision()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_hold_id uuid;
    v_state smallint;
    v_version bigint;
    v_decision_state smallint;
BEGIN
    v_hold_id := NEW.hold_id;
    SELECT state, case_version
      INTO v_state, v_version
      FROM organization.legal_hold_cases
     WHERE hold_id = v_hold_id;
    IF NOT FOUND THEN
        RETURN NULL;
    END IF;

    SELECT to_state
      INTO v_decision_state
      FROM organization.legal_hold_decisions
     WHERE hold_id = v_hold_id
       AND case_version = v_version;
    IF NOT FOUND OR v_decision_state <> v_state THEN
        RAISE EXCEPTION 'Legal Hold case % version % has no matching immutable decision', v_hold_id, v_version
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$function$;

CREATE TRIGGER tr_organization_legal_hold_case_update
BEFORE UPDATE ON organization.legal_hold_cases
FOR EACH ROW EXECUTE FUNCTION organization.guard_legal_hold_case_update();

CREATE TRIGGER tr_organization_legal_hold_case_delete
BEFORE DELETE ON organization.legal_hold_cases
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();

CREATE TRIGGER tr_organization_legal_hold_decision_insert
BEFORE INSERT ON organization.legal_hold_decisions
FOR EACH ROW EXECUTE FUNCTION organization.guard_legal_hold_decision_insert();

CREATE CONSTRAINT TRIGGER ct_organization_legal_hold_snapshot_decision
AFTER INSERT OR UPDATE ON organization.legal_hold_cases
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION organization.assert_legal_hold_snapshot_has_decision();

-- ---------------------------------------------------------------------------
-- 3. Idempotency and authoritative coverage evidence
-- ---------------------------------------------------------------------------

CREATE TABLE organization.legal_hold_idempotency (
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    idempotency_key text NOT NULL CHECK (btrim(idempotency_key) <> ''),
    command_fingerprint_sha256 char(64) NOT NULL CHECK (command_fingerprint_sha256 ~ '^[0-9a-f]{64}$'),
    result_id uuid NOT NULL CHECK (result_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    recorded_at_utc timestamptz NOT NULL,
    PRIMARY KEY (resource_kind, resource_id, idempotency_key)
);

COMMENT ON TABLE organization.legal_hold_idempotency IS
  'Immutable resource-scoped command fingerprint/result records. Replays with changed payload must be rejected by the application.';

CREATE TABLE organization.legal_hold_coverage_evidence (
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    coverage_version bigint NOT NULL CHECK (coverage_version > 0),
    verified_surfaces integer NOT NULL CHECK (verified_surfaces BETWEEN 0 AND 127),
    policy_version text NOT NULL CHECK (btrim(policy_version) <> ''),
    verified_at_utc timestamptz NOT NULL,
    PRIMARY KEY (resource_kind, resource_id, coverage_version)
);

COMMENT ON TABLE organization.legal_hold_coverage_evidence IS
  'Append-only per-resource evidence for the seven Legal Hold surfaces. Clear is authoritative only when the latest evidence proves all 127 bits.';

CREATE INDEX ix_organization_legal_hold_coverage_latest
    ON organization.legal_hold_coverage_evidence
       (resource_kind, resource_id, coverage_version DESC);

-- ---------------------------------------------------------------------------
-- 4. Versioned retention schedule, classification and trusted trigger evidence
-- ---------------------------------------------------------------------------

CREATE TABLE organization.retention_schedules (
    schedule_id uuid PRIMARY KEY,
    schedule_code text NOT NULL CHECK (btrim(schedule_code) <> ''),
    schedule_version text NOT NULL CHECK (btrim(schedule_version) <> ''),
    authority_status text NOT NULL CHECK (authority_status IN ('INTERNAL_BASELINE', 'AUTHORITY_APPROVED')),
    approval_reference text NOT NULL CHECK (btrim(approval_reference) <> ''),
    approved_by_reference text NOT NULL CHECK (btrim(approved_by_reference) <> ''),
    approved_at_utc timestamptz NOT NULL,
    legal_classification_confirmed boolean NOT NULL DEFAULT false,
    authority_code text NULL,
    authority_decision_reference text NULL,
    authority_evidence_sha256 char(64) NULL
        CHECK (authority_evidence_sha256 IS NULL OR authority_evidence_sha256 ~ '^[0-9a-f]{64}$'),
    authority_verified_by_account_id uuid NULL
        CHECK (authority_verified_by_account_id IS NULL OR authority_verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    authority_verified_at_utc timestamptz NULL,
    CONSTRAINT uq_organization_retention_schedule_version UNIQUE (schedule_code, schedule_version),
    CONSTRAINT uq_organization_retention_schedule_id_version UNIQUE (schedule_id, schedule_version),
    CONSTRAINT ck_organization_retention_schedule_authority CHECK (
        (authority_status = 'INTERNAL_BASELINE'
            AND legal_classification_confirmed = false
            AND authority_code IS NULL
            AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL
            AND authority_verified_at_utc IS NULL)
        OR
        (authority_status = 'AUTHORITY_APPROVED'
            AND legal_classification_confirmed = true
            AND authority_code IS NOT NULL AND btrim(authority_code) <> ''
            AND authority_decision_reference IS NOT NULL AND btrim(authority_decision_reference) <> ''
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL)
    )
);

COMMENT ON TABLE organization.retention_schedules IS
  'Append-only versioned schedule metadata. No legal schedule, jurisdiction or retention duration is seeded by Migration 0018. INTERNAL_BASELINE is not legal authority.';

CREATE TABLE organization.retention_schedule_rules (
    schedule_id uuid NOT NULL
        REFERENCES organization.retention_schedules(schedule_id) ON DELETE RESTRICT,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    trigger_kind text NOT NULL CHECK (trigger_kind IN (
        'FINANCIAL_YEAR_END',
        'SENSITIVE_CHANGE',
        'RECORD_CREATED_OR_APPROVED_CLOSED',
        'AUTHORITY_RELEASE'
    )),
    retention_period_years integer NULL CHECK (retention_period_years IS NULL OR retention_period_years > 0),
    PRIMARY KEY (schedule_id, record_class),
    CONSTRAINT ck_organization_retention_rule_class_trigger CHECK (
        (record_class = 1 AND trigger_kind = 'FINANCIAL_YEAR_END' AND retention_period_years IS NOT NULL)
        OR (record_class = 2 AND trigger_kind = 'SENSITIVE_CHANGE' AND retention_period_years IS NOT NULL)
        OR (record_class = 3 AND trigger_kind = 'RECORD_CREATED_OR_APPROVED_CLOSED' AND retention_period_years IS NOT NULL)
        OR (record_class = 4 AND trigger_kind = 'AUTHORITY_RELEASE' AND retention_period_years IS NULL)
    )
);

COMMENT ON TABLE organization.retention_schedule_rules IS
  'Version-bound rules: 1=commercial/financial, 2=sensitive ownership/permission change, 3=technical security log, 4=judicial/audit/Legal Hold evidence. No duration is seeded.';

CREATE TABLE organization.retention_classification_evidence (
    classification_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    classification_version bigint NOT NULL CHECK (classification_version > 0),
    schedule_id uuid NOT NULL,
    schedule_version text NOT NULL CHECK (btrim(schedule_version) <> ''),
    approval_reference text NOT NULL CHECK (btrim(approval_reference) <> ''),
    approved_by_reference text NOT NULL CHECK (btrim(approved_by_reference) <> ''),
    approved_at_utc timestamptz NOT NULL,
    legal_classification_confirmed boolean NOT NULL,
    CONSTRAINT uq_organization_retention_classification_version
        UNIQUE (resource_kind, resource_id, classification_version),
    CONSTRAINT uq_organization_retention_classification_resource
        UNIQUE (classification_evidence_id, resource_kind, resource_id),
    CONSTRAINT uq_organization_retention_classification_schedule_resource
        UNIQUE (classification_evidence_id, schedule_id, resource_kind, resource_id),
    CONSTRAINT fk_organization_retention_classification_schedule
        FOREIGN KEY (schedule_id, schedule_version)
        REFERENCES organization.retention_schedules(schedule_id, schedule_version)
        ON DELETE RESTRICT
);

CREATE FUNCTION organization.guard_retention_classification_authority()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_authority_status text;
BEGIN
    SELECT authority_status
      INTO v_authority_status
      FROM organization.retention_schedules
     WHERE schedule_id = NEW.schedule_id
       AND schedule_version = NEW.schedule_version;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Retention schedule version is not available'
            USING ERRCODE = '23503';
    END IF;
    IF NEW.legal_classification_confirmed AND v_authority_status <> 'AUTHORITY_APPROVED' THEN
        RAISE EXCEPTION 'Legal classification requires an authority-approved schedule version'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE TRIGGER tr_organization_retention_classification_authority
BEFORE INSERT ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.guard_retention_classification_authority();

CREATE INDEX ix_organization_retention_classification_resource
    ON organization.retention_classification_evidence
       (resource_kind, resource_id, classification_version DESC);

CREATE TABLE organization.retention_classification_classes (
    classification_evidence_id uuid NOT NULL,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    schedule_id uuid NOT NULL,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    PRIMARY KEY (classification_evidence_id, record_class),
    FOREIGN KEY (classification_evidence_id, schedule_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, schedule_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    FOREIGN KEY (schedule_id, record_class)
        REFERENCES organization.retention_schedule_rules(schedule_id, record_class)
        ON DELETE RESTRICT
);

COMMENT ON TABLE organization.retention_classification_classes IS
  'Explicit classified record classes. Class 0 (Unclassified) is represented by absence of approved classification evidence, never by a persisted rule.';

CREATE FUNCTION organization.assert_retention_classification_has_classes()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_evidence_id uuid;
BEGIN
    v_evidence_id := NEW.classification_evidence_id;
    IF NOT EXISTS (
        SELECT 1
          FROM organization.retention_classification_classes c
         WHERE c.classification_evidence_id = v_evidence_id
    ) THEN
        RAISE EXCEPTION 'Retention classification evidence % requires at least one class row', v_evidence_id
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$function$;

CREATE CONSTRAINT TRIGGER ct_organization_retention_classification_requires_classes
AFTER INSERT ON organization.retention_classification_evidence
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION organization.assert_retention_classification_has_classes();

CREATE TABLE organization.retention_trigger_evidence (
    trigger_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    trigger_version bigint NOT NULL CHECK (trigger_version > 0),
    classification_evidence_id uuid NULL,
    financial_year_end_utc timestamptz NULL,
    sensitive_change_recorded_at_utc timestamptz NULL,
    record_created_at_utc timestamptz NULL,
    approved_event_closed_at_utc timestamptz NULL,
    is_linked_to_commercial_financial_evidence boolean NOT NULL DEFAULT false,
    source_module_code text NOT NULL CHECK (source_module_code ~ '^[a-z][a-z0-9]*(\.[a-z][a-z0-9]*)+$'),
    source_record_reference text NOT NULL CHECK (btrim(source_record_reference) <> ''),
    source_evidence_sha256 char(64) NOT NULL CHECK (source_evidence_sha256 ~ '^[0-9a-f]{64}$'),
    verified_by_account_id uuid NOT NULL CHECK (verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    verified_at_utc timestamptz NOT NULL,
    CONSTRAINT uq_organization_retention_trigger_version
        UNIQUE (resource_kind, resource_id, trigger_version),
    CONSTRAINT fk_organization_retention_trigger_classification_resource
        FOREIGN KEY (classification_evidence_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    CONSTRAINT ck_organization_retention_trigger_anchor
        CHECK (
            financial_year_end_utc IS NOT NULL
            OR sensitive_change_recorded_at_utc IS NOT NULL
            OR record_created_at_utc IS NOT NULL
            OR approved_event_closed_at_utc IS NOT NULL
        )
);

CREATE INDEX ix_organization_retention_trigger_resource
    ON organization.retention_trigger_evidence
       (resource_kind, resource_id, trigger_version DESC);

COMMENT ON TABLE organization.retention_trigger_evidence IS
  'Append-only trusted timestamp anchors bound to an exact resource and optional classification evidence. Source digest/verifier attribution is required; client timestamps are not trusted by this schema.';

-- ---------------------------------------------------------------------------
-- 5. Append-only and lifecycle enforcement
-- ---------------------------------------------------------------------------



CREATE TRIGGER tr_organization_history_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_no_truncate
BEFORE TRUNCATE ON organization.relationship_history
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_history_changes_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history_changes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_changes_no_truncate
BEFORE TRUNCATE ON organization.relationship_history_changes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_decisions_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_decisions
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_decisions_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_decisions
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_idempotency_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_idempotency
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_idempotency_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_idempotency
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_coverage_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_coverage_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_coverage_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_coverage_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_cases_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_cases
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedule_rules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedule_rules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedule_rules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedule_rules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classification_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classification_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classes_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_classes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classes_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_classes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_trigger_immutable
BEFORE UPDATE OR DELETE ON organization.retention_trigger_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_trigger_no_truncate
BEFORE TRUNCATE ON organization.retention_trigger_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

-- Trigger functions are invoked only by the schema-owned triggers. Do not expose
-- direct function execution to PUBLIC. No schema/table grants are created here.
REVOKE ALL ON FUNCTION organization.assert_relationship_history_has_changes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_case_update() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_decision_insert() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_legal_hold_snapshot_has_decision() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_retention_classification_has_classes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_retention_classification_authority() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_row_mutation() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_truncate() FROM PUBLIC;

    ),
    verified_by_account_id uuid NOT NULL CHECK (verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    verified_at_utc timestamptz NOT NULL,
    CONSTRAINT uq_organization_retention_trigger_version
        UNIQUE (resource_kind, resource_id, trigger_version),
    CONSTRAINT fk_organization_retention_trigger_classification_resource
        FOREIGN KEY (classification_evidence_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    CONSTRAINT ck_organization_retention_trigger_anchor
        CHECK (
            financial_year_end_utc IS NOT NULL
            OR sensitive_change_recorded_at_utc IS NOT NULL
            OR record_created_at_utc IS NOT NULL
            OR approved_event_closed_at_utc IS NOT NULL
        )
);

CREATE INDEX ix_organization_retention_trigger_resource
    ON organization.retention_trigger_evidence
       (resource_kind, resource_id, trigger_version DESC);

COMMENT ON TABLE organization.retention_trigger_evidence IS
  'Append-only trusted timestamp anchors bound to an exact resource and optional classification evidence. Source digest/verifier attribution is required; client timestamps are not trusted by this schema.';

-- ---------------------------------------------------------------------------
-- 5. Append-only and lifecycle enforcement
-- ---------------------------------------------------------------------------



CREATE TRIGGER tr_organization_history_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_no_truncate
BEFORE TRUNCATE ON organization.relationship_history
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_history_changes_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history_changes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_changes_no_truncate
BEFORE TRUNCATE ON organization.relationship_history_changes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_decisions_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_decisions
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_decisions_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_decisions
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_idempotency_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_idempotency
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_idempotency_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_idempotency
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_coverage_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_coverage_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_coverage_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_coverage_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_cases_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_cases
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedule_rules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedule_rules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedule_rules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedule_rules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classification_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classification_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classes_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_classes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classes_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_classes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_trigger_immutable
BEFORE UPDATE OR DELETE ON organization.retention_trigger_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_trigger_no_truncate
BEFORE TRUNCATE ON organization.retention_trigger_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

-- Trigger functions are invoked only by the schema-owned triggers. Do not expose
-- direct function execution to PUBLIC. No schema/table grants are created here.
REVOKE ALL ON FUNCTION organization.assert_relationship_history_has_changes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_case_update() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_decision_insert() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_legal_hold_snapshot_has_decision() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_retention_classification_has_classes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_retention_classification_authority() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_row_mutation() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_truncate() FROM PUBLIC;
)),
    authority_verified_by_account_id uuid NULL
        CHECK (authority_verified_by_account_id IS NULL OR authority_verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    authority_verified_at_utc timestamptz NULL,
    CONSTRAINT uq_organization_legal_hold_decision_version UNIQUE (hold_id, case_version),
    CONSTRAINT ck_organization_legal_hold_transition_shape CHECK (
        (case_version = 1 AND from_state = 1 AND to_state = 1
            AND approver_account_id IS NULL
            AND authority_code IS NULL AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL AND authority_verified_at_utc IS NULL)
        OR
        (case_version > 1 AND (
            (from_state = 1 AND to_state IN (2, 4))
            OR (from_state = 2 AND to_state = 3)
            OR (from_state = 3 AND to_state = 5)
        ))
    ),
    CONSTRAINT ck_organization_legal_hold_authority_evidence_all_or_none CHECK (
        (authority_code IS NULL AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL AND authority_verified_at_utc IS NULL)
        OR
        (btrim(authority_code) <> '' AND btrim(authority_decision_reference) <> ''
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL)
    ),
    CONSTRAINT ck_organization_legal_hold_transition_authority CHECK (
        (to_state IN (2, 4, 5)
            AND approver_account_id IS NOT NULL
            AND authority_code IS NOT NULL
            AND authority_decision_reference IS NOT NULL
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL
            AND evidence_reference = authority_decision_reference)
        OR
        (to_state IN (1, 3)
            AND approver_account_id IS NULL
            AND authority_code IS NULL
            AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL
            AND authority_verified_at_utc IS NULL)
    )
);

COMMENT ON TABLE organization.legal_hold_decisions IS
  'Append-only Legal Hold transition ledger. Authority fields contain verified evidence references and SHA-256 digest; this table does not establish legal competence.';

CREATE INDEX ix_organization_legal_hold_decisions_timeline
    ON organization.legal_hold_decisions (hold_id, case_version, decision_id);

CREATE FUNCTION organization.guard_legal_hold_case_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
BEGIN
    IF NEW.hold_id IS DISTINCT FROM OLD.hold_id
       OR NEW.resource_kind IS DISTINCT FROM OLD.resource_kind
       OR NEW.resource_id IS DISTINCT FROM OLD.resource_id
       OR NEW.requested_by_account_id IS DISTINCT FROM OLD.requested_by_account_id
       OR NEW.reason IS DISTINCT FROM OLD.reason
       OR NEW.request_evidence_reference IS DISTINCT FROM OLD.request_evidence_reference
       OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
       OR NEW.requested_at_utc IS DISTINCT FROM OLD.requested_at_utc THEN
        RAISE EXCEPTION 'Legal Hold case request identity and evidence are immutable'
            USING ERRCODE = '55000';
    END IF;

    IF NEW.case_version <> OLD.case_version + 1 THEN
        RAISE EXCEPTION 'Legal Hold case version must increment by exactly one'
            USING ERRCODE = '23514';
    END IF;

    IF NOT (
        (OLD.state = 1 AND NEW.state IN (2, 4))
        OR (OLD.state = 2 AND NEW.state = 3)
        OR (OLD.state = 3 AND NEW.state = 5)
    ) THEN
        RAISE EXCEPTION 'Illegal Legal Hold state transition: % -> %', OLD.state, NEW.state
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE FUNCTION organization.guard_legal_hold_decision_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_requester uuid;
    v_previous_state smallint;
BEGIN
    SELECT requested_by_account_id
      INTO v_requester
      FROM organization.legal_hold_cases
     WHERE hold_id = NEW.hold_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Legal Hold case % does not exist', NEW.hold_id
            USING ERRCODE = '23503';
    END IF;

    IF NEW.case_version = 1 THEN
        IF NEW.actor_account_id <> v_requester
           OR NEW.from_state <> 1 OR NEW.to_state <> 1 THEN
            RAISE EXCEPTION 'Initial Legal Hold decision must be the requester Pending -> Pending record'
                USING ERRCODE = '23514';
        END IF;
    ELSE
        SELECT to_state
          INTO v_previous_state
          FROM organization.legal_hold_decisions
         WHERE hold_id = NEW.hold_id
           AND case_version = NEW.case_version - 1;
        IF NOT FOUND OR v_previous_state <> NEW.from_state THEN
            RAISE EXCEPTION 'Legal Hold decision must continue the immediately preceding case version'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    IF NEW.to_state IN (2, 4, 5) THEN
        IF NEW.actor_account_id = v_requester
           OR NEW.approver_account_id = v_requester
           OR NEW.actor_account_id = NEW.approver_account_id
           OR NEW.authority_verified_by_account_id = v_requester
           OR NEW.authority_verified_by_account_id = NEW.actor_account_id
           OR NEW.authority_verified_by_account_id = NEW.approver_account_id THEN
            RAISE EXCEPTION 'Legal Hold requester, decision maker and evidence verifier must be distinct'
                USING ERRCODE = '23514';
        END IF;
    END IF;
    RETURN NEW;
END;
$function$;

CREATE FUNCTION organization.assert_legal_hold_snapshot_has_decision()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_hold_id uuid;
    v_state smallint;
    v_version bigint;
    v_decision_state smallint;
BEGIN
    v_hold_id := NEW.hold_id;
    SELECT state, case_version
      INTO v_state, v_version
      FROM organization.legal_hold_cases
     WHERE hold_id = v_hold_id;
    IF NOT FOUND THEN
        RETURN NULL;
    END IF;

    SELECT to_state
      INTO v_decision_state
      FROM organization.legal_hold_decisions
     WHERE hold_id = v_hold_id
       AND case_version = v_version;
    IF NOT FOUND OR v_decision_state <> v_state THEN
        RAISE EXCEPTION 'Legal Hold case % version % has no matching immutable decision', v_hold_id, v_version
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$function$;

CREATE TRIGGER tr_organization_legal_hold_case_update
BEFORE UPDATE ON organization.legal_hold_cases
FOR EACH ROW EXECUTE FUNCTION organization.guard_legal_hold_case_update();

CREATE TRIGGER tr_organization_legal_hold_case_delete
BEFORE DELETE ON organization.legal_hold_cases
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();

CREATE TRIGGER tr_organization_legal_hold_decision_insert
BEFORE INSERT ON organization.legal_hold_decisions
FOR EACH ROW EXECUTE FUNCTION organization.guard_legal_hold_decision_insert();

CREATE CONSTRAINT TRIGGER ct_organization_legal_hold_snapshot_decision
AFTER INSERT OR UPDATE ON organization.legal_hold_cases
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION organization.assert_legal_hold_snapshot_has_decision();

-- ---------------------------------------------------------------------------
-- 3. Idempotency and authoritative coverage evidence
-- ---------------------------------------------------------------------------

CREATE TABLE organization.legal_hold_idempotency (
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    idempotency_key text NOT NULL CHECK (btrim(idempotency_key) <> ''),
    command_fingerprint_sha256 char(64) NOT NULL CHECK (command_fingerprint_sha256 ~ '^[0-9a-f]{64}$'),
    result_id uuid NOT NULL CHECK (result_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    recorded_at_utc timestamptz NOT NULL,
    PRIMARY KEY (resource_kind, resource_id, idempotency_key)
);

COMMENT ON TABLE organization.legal_hold_idempotency IS
  'Immutable resource-scoped command fingerprint/result records. Replays with changed payload must be rejected by the application.';

CREATE TABLE organization.legal_hold_coverage_evidence (
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    coverage_version bigint NOT NULL CHECK (coverage_version > 0),
    verified_surfaces integer NOT NULL CHECK (verified_surfaces BETWEEN 0 AND 127),
    policy_version text NOT NULL CHECK (btrim(policy_version) <> ''),
    verified_at_utc timestamptz NOT NULL,
    PRIMARY KEY (resource_kind, resource_id, coverage_version)
);

COMMENT ON TABLE organization.legal_hold_coverage_evidence IS
  'Append-only per-resource evidence for the seven Legal Hold surfaces. Clear is authoritative only when the latest evidence proves all 127 bits.';

CREATE INDEX ix_organization_legal_hold_coverage_latest
    ON organization.legal_hold_coverage_evidence
       (resource_kind, resource_id, coverage_version DESC);

-- ---------------------------------------------------------------------------
-- 4. Versioned retention schedule, classification and trusted trigger evidence
-- ---------------------------------------------------------------------------

CREATE TABLE organization.retention_schedules (
    schedule_id uuid PRIMARY KEY,
    schedule_code text NOT NULL CHECK (btrim(schedule_code) <> ''),
    schedule_version text NOT NULL CHECK (btrim(schedule_version) <> ''),
    authority_status text NOT NULL CHECK (authority_status IN ('INTERNAL_BASELINE', 'AUTHORITY_APPROVED')),
    approval_reference text NOT NULL CHECK (btrim(approval_reference) <> ''),
    approved_by_reference text NOT NULL CHECK (btrim(approved_by_reference) <> ''),
    approved_at_utc timestamptz NOT NULL,
    legal_classification_confirmed boolean NOT NULL DEFAULT false,
    authority_code text NULL,
    authority_decision_reference text NULL,
    authority_evidence_sha256 char(64) NULL
        CHECK (authority_evidence_sha256 IS NULL OR authority_evidence_sha256 ~ '^[0-9a-f]{64}$'),
    authority_verified_by_account_id uuid NULL
        CHECK (authority_verified_by_account_id IS NULL OR authority_verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    authority_verified_at_utc timestamptz NULL,
    CONSTRAINT uq_organization_retention_schedule_version UNIQUE (schedule_code, schedule_version),
    CONSTRAINT uq_organization_retention_schedule_id_version UNIQUE (schedule_id, schedule_version),
    CONSTRAINT ck_organization_retention_schedule_authority CHECK (
        (authority_status = 'INTERNAL_BASELINE'
            AND legal_classification_confirmed = false
            AND authority_code IS NULL
            AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL
            AND authority_verified_at_utc IS NULL)
        OR
        (authority_status = 'AUTHORITY_APPROVED'
            AND legal_classification_confirmed = true
            AND authority_code IS NOT NULL AND btrim(authority_code) <> ''
            AND authority_decision_reference IS NOT NULL AND btrim(authority_decision_reference) <> ''
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL)
    )
);

COMMENT ON TABLE organization.retention_schedules IS
  'Append-only versioned schedule metadata. No legal schedule, jurisdiction or retention duration is seeded by Migration 0018. INTERNAL_BASELINE is not legal authority.';

CREATE TABLE organization.retention_schedule_rules (
    schedule_id uuid NOT NULL
        REFERENCES organization.retention_schedules(schedule_id) ON DELETE RESTRICT,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    trigger_kind text NOT NULL CHECK (trigger_kind IN (
        'FINANCIAL_YEAR_END',
        'SENSITIVE_CHANGE',
        'RECORD_CREATED_OR_APPROVED_CLOSED',
        'AUTHORITY_RELEASE'
    )),
    retention_period_years integer NULL CHECK (retention_period_years IS NULL OR retention_period_years > 0),
    PRIMARY KEY (schedule_id, record_class),
    CONSTRAINT ck_organization_retention_rule_class_trigger CHECK (
        (record_class = 1 AND trigger_kind = 'FINANCIAL_YEAR_END' AND retention_period_years IS NOT NULL)
        OR (record_class = 2 AND trigger_kind = 'SENSITIVE_CHANGE' AND retention_period_years IS NOT NULL)
        OR (record_class = 3 AND trigger_kind = 'RECORD_CREATED_OR_APPROVED_CLOSED' AND retention_period_years IS NOT NULL)
        OR (record_class = 4 AND trigger_kind = 'AUTHORITY_RELEASE' AND retention_period_years IS NULL)
    )
);

COMMENT ON TABLE organization.retention_schedule_rules IS
  'Version-bound rules: 1=commercial/financial, 2=sensitive ownership/permission change, 3=technical security log, 4=judicial/audit/Legal Hold evidence. No duration is seeded.';

CREATE TABLE organization.retention_classification_evidence (
    classification_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    classification_version bigint NOT NULL CHECK (classification_version > 0),
    schedule_id uuid NOT NULL,
    schedule_version text NOT NULL CHECK (btrim(schedule_version) <> ''),
    approval_reference text NOT NULL CHECK (btrim(approval_reference) <> ''),
    approved_by_reference text NOT NULL CHECK (btrim(approved_by_reference) <> ''),
    approved_at_utc timestamptz NOT NULL,
    legal_classification_confirmed boolean NOT NULL,
    CONSTRAINT uq_organization_retention_classification_version
        UNIQUE (resource_kind, resource_id, classification_version),
    CONSTRAINT uq_organization_retention_classification_resource
        UNIQUE (classification_evidence_id, resource_kind, resource_id),
    CONSTRAINT uq_organization_retention_classification_schedule_resource
        UNIQUE (classification_evidence_id, schedule_id, resource_kind, resource_id),
    CONSTRAINT fk_organization_retention_classification_schedule
        FOREIGN KEY (schedule_id, schedule_version)
        REFERENCES organization.retention_schedules(schedule_id, schedule_version)
        ON DELETE RESTRICT
);

CREATE FUNCTION organization.guard_retention_classification_authority()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_authority_status text;
BEGIN
    SELECT authority_status
      INTO v_authority_status
      FROM organization.retention_schedules
     WHERE schedule_id = NEW.schedule_id
       AND schedule_version = NEW.schedule_version;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Retention schedule version is not available'
            USING ERRCODE = '23503';
    END IF;
    IF NEW.legal_classification_confirmed AND v_authority_status <> 'AUTHORITY_APPROVED' THEN
        RAISE EXCEPTION 'Legal classification requires an authority-approved schedule version'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE TRIGGER tr_organization_retention_classification_authority
BEFORE INSERT ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.guard_retention_classification_authority();

CREATE INDEX ix_organization_retention_classification_resource
    ON organization.retention_classification_evidence
       (resource_kind, resource_id, classification_version DESC);

CREATE TABLE organization.retention_classification_classes (
    classification_evidence_id uuid NOT NULL,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    schedule_id uuid NOT NULL,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    PRIMARY KEY (classification_evidence_id, record_class),
    FOREIGN KEY (classification_evidence_id, schedule_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, schedule_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    FOREIGN KEY (schedule_id, record_class)
        REFERENCES organization.retention_schedule_rules(schedule_id, record_class)
        ON DELETE RESTRICT
);

COMMENT ON TABLE organization.retention_classification_classes IS
  'Explicit classified record classes. Class 0 (Unclassified) is represented by absence of approved classification evidence, never by a persisted rule.';

CREATE FUNCTION organization.assert_retention_classification_has_classes()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_evidence_id uuid;
BEGIN
    v_evidence_id := NEW.classification_evidence_id;
    IF NOT EXISTS (
        SELECT 1
          FROM organization.retention_classification_classes c
         WHERE c.classification_evidence_id = v_evidence_id
    ) THEN
        RAISE EXCEPTION 'Retention classification evidence % requires at least one class row', v_evidence_id
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$function$;

CREATE CONSTRAINT TRIGGER ct_organization_retention_classification_requires_classes
AFTER INSERT ON organization.retention_classification_evidence
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION organization.assert_retention_classification_has_classes();

CREATE TABLE organization.retention_trigger_evidence (
    trigger_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    trigger_version bigint NOT NULL CHECK (trigger_version > 0),
    classification_evidence_id uuid NULL,
    financial_year_end_utc timestamptz NULL,
    sensitive_change_recorded_at_utc timestamptz NULL,
    record_created_at_utc timestamptz NULL,
    approved_event_closed_at_utc timestamptz NULL,
    is_linked_to_commercial_financial_evidence boolean NOT NULL DEFAULT false,
    source_module_code text NOT NULL CHECK (source_module_code ~ '^[a-z][a-z0-9]*(\.[a-z][a-z0-9]*)+$'),
    source_record_reference text NOT NULL CHECK (btrim(source_record_reference) <> ''),
    source_evidence_sha256 char(64) NOT NULL CHECK (source_evidence_sha256 ~ '^[0-9a-f]{64}$'),
    verified_by_account_id uuid NOT NULL CHECK (verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    verified_at_utc timestamptz NOT NULL,
    CONSTRAINT uq_organization_retention_trigger_version
        UNIQUE (resource_kind, resource_id, trigger_version),
    CONSTRAINT fk_organization_retention_trigger_classification_resource
        FOREIGN KEY (classification_evidence_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    CONSTRAINT ck_organization_retention_trigger_anchor
        CHECK (
            financial_year_end_utc IS NOT NULL
            OR sensitive_change_recorded_at_utc IS NOT NULL
            OR record_created_at_utc IS NOT NULL
            OR approved_event_closed_at_utc IS NOT NULL
        )
);

CREATE INDEX ix_organization_retention_trigger_resource
    ON organization.retention_trigger_evidence
       (resource_kind, resource_id, trigger_version DESC);

COMMENT ON TABLE organization.retention_trigger_evidence IS
  'Append-only trusted timestamp anchors bound to an exact resource and optional classification evidence. Source digest/verifier attribution is required; client timestamps are not trusted by this schema.';

-- ---------------------------------------------------------------------------
-- 5. Append-only and lifecycle enforcement
-- ---------------------------------------------------------------------------



CREATE TRIGGER tr_organization_history_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_no_truncate
BEFORE TRUNCATE ON organization.relationship_history
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_history_changes_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history_changes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_changes_no_truncate
BEFORE TRUNCATE ON organization.relationship_history_changes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_decisions_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_decisions
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_decisions_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_decisions
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_idempotency_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_idempotency
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_idempotency_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_idempotency
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_coverage_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_coverage_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_coverage_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_coverage_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_cases_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_cases
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedule_rules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedule_rules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedule_rules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedule_rules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classification_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classification_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classes_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_classes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classes_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_classes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_trigger_immutable
BEFORE UPDATE OR DELETE ON organization.retention_trigger_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_trigger_no_truncate
BEFORE TRUNCATE ON organization.retention_trigger_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

-- Trigger functions are invoked only by the schema-owned triggers. Do not expose
-- direct function execution to PUBLIC. No schema/table grants are created here.
REVOKE ALL ON FUNCTION organization.assert_relationship_history_has_changes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_case_update() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_decision_insert() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_legal_hold_snapshot_has_decision() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_retention_classification_has_classes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_retention_classification_authority() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_row_mutation() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_truncate() FROM PUBLIC;

    ),
    result_id uuid NOT NULL CHECK (result_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    recorded_at_utc timestamptz NOT NULL,
    PRIMARY KEY (resource_kind, resource_id, idempotency_key)
);

COMMENT ON TABLE organization.legal_hold_idempotency IS
  'Immutable resource-scoped command fingerprint/result records. Replays with changed payload must be rejected by the application.';

CREATE TABLE organization.legal_hold_coverage_evidence (
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    coverage_version bigint NOT NULL CHECK (coverage_version > 0),
    verified_surfaces integer NOT NULL CHECK (verified_surfaces BETWEEN 0 AND 127),
    policy_version text NOT NULL CHECK (btrim(policy_version) <> ''),
    verified_at_utc timestamptz NOT NULL,
    PRIMARY KEY (resource_kind, resource_id, coverage_version)
);

COMMENT ON TABLE organization.legal_hold_coverage_evidence IS
  'Append-only per-resource evidence for the seven Legal Hold surfaces. Clear is authoritative only when the latest evidence proves all 127 bits.';

CREATE INDEX ix_organization_legal_hold_coverage_latest
    ON organization.legal_hold_coverage_evidence
       (resource_kind, resource_id, coverage_version DESC);

-- ---------------------------------------------------------------------------
-- 4. Versioned retention schedule, classification and trusted trigger evidence
-- ---------------------------------------------------------------------------

CREATE TABLE organization.retention_schedules (
    schedule_id uuid PRIMARY KEY,
    schedule_code text NOT NULL CHECK (btrim(schedule_code) <> ''),
    schedule_version text NOT NULL CHECK (btrim(schedule_version) <> ''),
    authority_status text NOT NULL CHECK (authority_status IN ('INTERNAL_BASELINE', 'AUTHORITY_APPROVED')),
    approval_reference text NOT NULL CHECK (btrim(approval_reference) <> ''),
    approved_by_reference text NOT NULL CHECK (btrim(approved_by_reference) <> ''),
    approved_at_utc timestamptz NOT NULL,
    legal_classification_confirmed boolean NOT NULL DEFAULT false,
    authority_code text NULL,
    authority_decision_reference text NULL,
    authority_evidence_sha256 char(64) NULL
        CHECK (authority_evidence_sha256 IS NULL OR authority_evidence_sha256 ~ '^[0-9a-f]{64}$'),
    authority_verified_by_account_id uuid NULL
        CHECK (authority_verified_by_account_id IS NULL OR authority_verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    authority_verified_at_utc timestamptz NULL,
    CONSTRAINT uq_organization_retention_schedule_version UNIQUE (schedule_code, schedule_version),
    CONSTRAINT uq_organization_retention_schedule_id_version UNIQUE (schedule_id, schedule_version),
    CONSTRAINT ck_organization_retention_schedule_authority CHECK (
        (authority_status = 'INTERNAL_BASELINE'
            AND legal_classification_confirmed = false
            AND authority_code IS NULL
            AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL
            AND authority_verified_at_utc IS NULL)
        OR
        (authority_status = 'AUTHORITY_APPROVED'
            AND legal_classification_confirmed = true
            AND authority_code IS NOT NULL AND btrim(authority_code) <> ''
            AND authority_decision_reference IS NOT NULL AND btrim(authority_decision_reference) <> ''
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL)
    )
);

COMMENT ON TABLE organization.retention_schedules IS
  'Append-only versioned schedule metadata. No legal schedule, jurisdiction or retention duration is seeded by Migration 0018. INTERNAL_BASELINE is not legal authority.';

CREATE TABLE organization.retention_schedule_rules (
    schedule_id uuid NOT NULL
        REFERENCES organization.retention_schedules(schedule_id) ON DELETE RESTRICT,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    trigger_kind text NOT NULL CHECK (trigger_kind IN (
        'FINANCIAL_YEAR_END',
        'SENSITIVE_CHANGE',
        'RECORD_CREATED_OR_APPROVED_CLOSED',
        'AUTHORITY_RELEASE'
    )),
    retention_period_years integer NULL CHECK (retention_period_years IS NULL OR retention_period_years > 0),
    PRIMARY KEY (schedule_id, record_class),
    CONSTRAINT ck_organization_retention_rule_class_trigger CHECK (
        (record_class = 1 AND trigger_kind = 'FINANCIAL_YEAR_END' AND retention_period_years IS NOT NULL)
        OR (record_class = 2 AND trigger_kind = 'SENSITIVE_CHANGE' AND retention_period_years IS NOT NULL)
        OR (record_class = 3 AND trigger_kind = 'RECORD_CREATED_OR_APPROVED_CLOSED' AND retention_period_years IS NOT NULL)
        OR (record_class = 4 AND trigger_kind = 'AUTHORITY_RELEASE' AND retention_period_years IS NULL)
    )
);

COMMENT ON TABLE organization.retention_schedule_rules IS
  'Version-bound rules: 1=commercial/financial, 2=sensitive ownership/permission change, 3=technical security log, 4=judicial/audit/Legal Hold evidence. No duration is seeded.';

CREATE TABLE organization.retention_classification_evidence (
    classification_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    classification_version bigint NOT NULL CHECK (classification_version > 0),
    schedule_id uuid NOT NULL,
    schedule_version text NOT NULL CHECK (btrim(schedule_version) <> ''),
    approval_reference text NOT NULL CHECK (btrim(approval_reference) <> ''),
    approved_by_reference text NOT NULL CHECK (btrim(approved_by_reference) <> ''),
    approved_at_utc timestamptz NOT NULL,
    legal_classification_confirmed boolean NOT NULL,
    CONSTRAINT uq_organization_retention_classification_version
        UNIQUE (resource_kind, resource_id, classification_version),
    CONSTRAINT uq_organization_retention_classification_resource
        UNIQUE (classification_evidence_id, resource_kind, resource_id),
    CONSTRAINT uq_organization_retention_classification_schedule_resource
        UNIQUE (classification_evidence_id, schedule_id, resource_kind, resource_id),
    CONSTRAINT fk_organization_retention_classification_schedule
        FOREIGN KEY (schedule_id, schedule_version)
        REFERENCES organization.retention_schedules(schedule_id, schedule_version)
        ON DELETE RESTRICT
);

CREATE FUNCTION organization.guard_retention_classification_authority()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_authority_status text;
BEGIN
    SELECT authority_status
      INTO v_authority_status
      FROM organization.retention_schedules
     WHERE schedule_id = NEW.schedule_id
       AND schedule_version = NEW.schedule_version;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Retention schedule version is not available'
            USING ERRCODE = '23503';
    END IF;
    IF NEW.legal_classification_confirmed AND v_authority_status <> 'AUTHORITY_APPROVED' THEN
        RAISE EXCEPTION 'Legal classification requires an authority-approved schedule version'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE TRIGGER tr_organization_retention_classification_authority
BEFORE INSERT ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.guard_retention_classification_authority();

CREATE INDEX ix_organization_retention_classification_resource
    ON organization.retention_classification_evidence
       (resource_kind, resource_id, classification_version DESC);

CREATE TABLE organization.retention_classification_classes (
    classification_evidence_id uuid NOT NULL,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    schedule_id uuid NOT NULL,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    PRIMARY KEY (classification_evidence_id, record_class),
    FOREIGN KEY (classification_evidence_id, schedule_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, schedule_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    FOREIGN KEY (schedule_id, record_class)
        REFERENCES organization.retention_schedule_rules(schedule_id, record_class)
        ON DELETE RESTRICT
);

COMMENT ON TABLE organization.retention_classification_classes IS
  'Explicit classified record classes. Class 0 (Unclassified) is represented by absence of approved classification evidence, never by a persisted rule.';

CREATE FUNCTION organization.assert_retention_classification_has_classes()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_evidence_id uuid;
BEGIN
    v_evidence_id := NEW.classification_evidence_id;
    IF NOT EXISTS (
        SELECT 1
          FROM organization.retention_classification_classes c
         WHERE c.classification_evidence_id = v_evidence_id
    ) THEN
        RAISE EXCEPTION 'Retention classification evidence % requires at least one class row', v_evidence_id
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$function$;

CREATE CONSTRAINT TRIGGER ct_organization_retention_classification_requires_classes
AFTER INSERT ON organization.retention_classification_evidence
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION organization.assert_retention_classification_has_classes();

CREATE TABLE organization.retention_trigger_evidence (
    trigger_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    trigger_version bigint NOT NULL CHECK (trigger_version > 0),
    classification_evidence_id uuid NULL,
    financial_year_end_utc timestamptz NULL,
    sensitive_change_recorded_at_utc timestamptz NULL,
    record_created_at_utc timestamptz NULL,
    approved_event_closed_at_utc timestamptz NULL,
    is_linked_to_commercial_financial_evidence boolean NOT NULL DEFAULT false,
    source_module_code text NOT NULL CHECK (source_module_code ~ '^[a-z][a-z0-9]*(\.[a-z][a-z0-9]*)+$'),
    source_record_reference text NOT NULL CHECK (btrim(source_record_reference) <> ''),
    source_evidence_sha256 char(64) NOT NULL CHECK (source_evidence_sha256 ~ '^[0-9a-f]{64}$'),
    verified_by_account_id uuid NOT NULL CHECK (verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    verified_at_utc timestamptz NOT NULL,
    CONSTRAINT uq_organization_retention_trigger_version
        UNIQUE (resource_kind, resource_id, trigger_version),
    CONSTRAINT fk_organization_retention_trigger_classification_resource
        FOREIGN KEY (classification_evidence_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    CONSTRAINT ck_organization_retention_trigger_anchor
        CHECK (
            financial_year_end_utc IS NOT NULL
            OR sensitive_change_recorded_at_utc IS NOT NULL
            OR record_created_at_utc IS NOT NULL
            OR approved_event_closed_at_utc IS NOT NULL
        )
);

CREATE INDEX ix_organization_retention_trigger_resource
    ON organization.retention_trigger_evidence
       (resource_kind, resource_id, trigger_version DESC);

COMMENT ON TABLE organization.retention_trigger_evidence IS
  'Append-only trusted timestamp anchors bound to an exact resource and optional classification evidence. Source digest/verifier attribution is required; client timestamps are not trusted by this schema.';

-- ---------------------------------------------------------------------------
-- 5. Append-only and lifecycle enforcement
-- ---------------------------------------------------------------------------



CREATE TRIGGER tr_organization_history_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_no_truncate
BEFORE TRUNCATE ON organization.relationship_history
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_history_changes_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history_changes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_changes_no_truncate
BEFORE TRUNCATE ON organization.relationship_history_changes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_decisions_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_decisions
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_decisions_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_decisions
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_idempotency_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_idempotency
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_idempotency_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_idempotency
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_coverage_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_coverage_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_coverage_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_coverage_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_cases_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_cases
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedule_rules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedule_rules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedule_rules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedule_rules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classification_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classification_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classes_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_classes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classes_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_classes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_trigger_immutable
BEFORE UPDATE OR DELETE ON organization.retention_trigger_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_trigger_no_truncate
BEFORE TRUNCATE ON organization.retention_trigger_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

-- Trigger functions are invoked only by the schema-owned triggers. Do not expose
-- direct function execution to PUBLIC. No schema/table grants are created here.
REVOKE ALL ON FUNCTION organization.assert_relationship_history_has_changes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_case_update() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_decision_insert() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_legal_hold_snapshot_has_decision() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_retention_classification_has_classes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_retention_classification_authority() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_row_mutation() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_truncate() FROM PUBLIC;
)),
    authority_verified_by_account_id uuid NULL
        CHECK (authority_verified_by_account_id IS NULL OR authority_verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    authority_verified_at_utc timestamptz NULL,
    CONSTRAINT uq_organization_legal_hold_decision_version UNIQUE (hold_id, case_version),
    CONSTRAINT ck_organization_legal_hold_transition_shape CHECK (
        (case_version = 1 AND from_state = 1 AND to_state = 1
            AND approver_account_id IS NULL
            AND authority_code IS NULL AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL AND authority_verified_at_utc IS NULL)
        OR
        (case_version > 1 AND (
            (from_state = 1 AND to_state IN (2, 4))
            OR (from_state = 2 AND to_state = 3)
            OR (from_state = 3 AND to_state = 5)
        ))
    ),
    CONSTRAINT ck_organization_legal_hold_authority_evidence_all_or_none CHECK (
        (authority_code IS NULL AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL AND authority_verified_at_utc IS NULL)
        OR
        (btrim(authority_code) <> '' AND btrim(authority_decision_reference) <> ''
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL)
    ),
    CONSTRAINT ck_organization_legal_hold_transition_authority CHECK (
        (to_state IN (2, 4, 5)
            AND approver_account_id IS NOT NULL
            AND authority_code IS NOT NULL
            AND authority_decision_reference IS NOT NULL
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL
            AND evidence_reference = authority_decision_reference)
        OR
        (to_state IN (1, 3)
            AND approver_account_id IS NULL
            AND authority_code IS NULL
            AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL
            AND authority_verified_at_utc IS NULL)
    )
);

COMMENT ON TABLE organization.legal_hold_decisions IS
  'Append-only Legal Hold transition ledger. Authority fields contain verified evidence references and SHA-256 digest; this table does not establish legal competence.';

CREATE INDEX ix_organization_legal_hold_decisions_timeline
    ON organization.legal_hold_decisions (hold_id, case_version, decision_id);

CREATE FUNCTION organization.guard_legal_hold_case_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
BEGIN
    IF NEW.hold_id IS DISTINCT FROM OLD.hold_id
       OR NEW.resource_kind IS DISTINCT FROM OLD.resource_kind
       OR NEW.resource_id IS DISTINCT FROM OLD.resource_id
       OR NEW.requested_by_account_id IS DISTINCT FROM OLD.requested_by_account_id
       OR NEW.reason IS DISTINCT FROM OLD.reason
       OR NEW.request_evidence_reference IS DISTINCT FROM OLD.request_evidence_reference
       OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
       OR NEW.requested_at_utc IS DISTINCT FROM OLD.requested_at_utc THEN
        RAISE EXCEPTION 'Legal Hold case request identity and evidence are immutable'
            USING ERRCODE = '55000';
    END IF;

    IF NEW.case_version <> OLD.case_version + 1 THEN
        RAISE EXCEPTION 'Legal Hold case version must increment by exactly one'
            USING ERRCODE = '23514';
    END IF;

    IF NOT (
        (OLD.state = 1 AND NEW.state IN (2, 4))
        OR (OLD.state = 2 AND NEW.state = 3)
        OR (OLD.state = 3 AND NEW.state = 5)
    ) THEN
        RAISE EXCEPTION 'Illegal Legal Hold state transition: % -> %', OLD.state, NEW.state
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE FUNCTION organization.guard_legal_hold_decision_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_requester uuid;
    v_previous_state smallint;
BEGIN
    SELECT requested_by_account_id
      INTO v_requester
      FROM organization.legal_hold_cases
     WHERE hold_id = NEW.hold_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Legal Hold case % does not exist', NEW.hold_id
            USING ERRCODE = '23503';
    END IF;

    IF NEW.case_version = 1 THEN
        IF NEW.actor_account_id <> v_requester
           OR NEW.from_state <> 1 OR NEW.to_state <> 1 THEN
            RAISE EXCEPTION 'Initial Legal Hold decision must be the requester Pending -> Pending record'
                USING ERRCODE = '23514';
        END IF;
    ELSE
        SELECT to_state
          INTO v_previous_state
          FROM organization.legal_hold_decisions
         WHERE hold_id = NEW.hold_id
           AND case_version = NEW.case_version - 1;
        IF NOT FOUND OR v_previous_state <> NEW.from_state THEN
            RAISE EXCEPTION 'Legal Hold decision must continue the immediately preceding case version'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    IF NEW.to_state IN (2, 4, 5) THEN
        IF NEW.actor_account_id = v_requester
           OR NEW.approver_account_id = v_requester
           OR NEW.actor_account_id = NEW.approver_account_id
           OR NEW.authority_verified_by_account_id = v_requester
           OR NEW.authority_verified_by_account_id = NEW.actor_account_id
           OR NEW.authority_verified_by_account_id = NEW.approver_account_id THEN
            RAISE EXCEPTION 'Legal Hold requester, decision maker and evidence verifier must be distinct'
                USING ERRCODE = '23514';
        END IF;
    END IF;
    RETURN NEW;
END;
$function$;

CREATE FUNCTION organization.assert_legal_hold_snapshot_has_decision()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_hold_id uuid;
    v_state smallint;
    v_version bigint;
    v_decision_state smallint;
BEGIN
    v_hold_id := NEW.hold_id;
    SELECT state, case_version
      INTO v_state, v_version
      FROM organization.legal_hold_cases
     WHERE hold_id = v_hold_id;
    IF NOT FOUND THEN
        RETURN NULL;
    END IF;

    SELECT to_state
      INTO v_decision_state
      FROM organization.legal_hold_decisions
     WHERE hold_id = v_hold_id
       AND case_version = v_version;
    IF NOT FOUND OR v_decision_state <> v_state THEN
        RAISE EXCEPTION 'Legal Hold case % version % has no matching immutable decision', v_hold_id, v_version
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$function$;

CREATE TRIGGER tr_organization_legal_hold_case_update
BEFORE UPDATE ON organization.legal_hold_cases
FOR EACH ROW EXECUTE FUNCTION organization.guard_legal_hold_case_update();

CREATE TRIGGER tr_organization_legal_hold_case_delete
BEFORE DELETE ON organization.legal_hold_cases
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();

CREATE TRIGGER tr_organization_legal_hold_decision_insert
BEFORE INSERT ON organization.legal_hold_decisions
FOR EACH ROW EXECUTE FUNCTION organization.guard_legal_hold_decision_insert();

CREATE CONSTRAINT TRIGGER ct_organization_legal_hold_snapshot_decision
AFTER INSERT OR UPDATE ON organization.legal_hold_cases
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION organization.assert_legal_hold_snapshot_has_decision();

-- ---------------------------------------------------------------------------
-- 3. Idempotency and authoritative coverage evidence
-- ---------------------------------------------------------------------------

CREATE TABLE organization.legal_hold_idempotency (
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    idempotency_key text NOT NULL CHECK (btrim(idempotency_key) <> ''),
    command_fingerprint_sha256 char(64) NOT NULL CHECK (command_fingerprint_sha256 ~ '^[0-9a-f]{64}$'),
    result_id uuid NOT NULL CHECK (result_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    recorded_at_utc timestamptz NOT NULL,
    PRIMARY KEY (resource_kind, resource_id, idempotency_key)
);

COMMENT ON TABLE organization.legal_hold_idempotency IS
  'Immutable resource-scoped command fingerprint/result records. Replays with changed payload must be rejected by the application.';

CREATE TABLE organization.legal_hold_coverage_evidence (
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    coverage_version bigint NOT NULL CHECK (coverage_version > 0),
    verified_surfaces integer NOT NULL CHECK (verified_surfaces BETWEEN 0 AND 127),
    policy_version text NOT NULL CHECK (btrim(policy_version) <> ''),
    verified_at_utc timestamptz NOT NULL,
    PRIMARY KEY (resource_kind, resource_id, coverage_version)
);

COMMENT ON TABLE organization.legal_hold_coverage_evidence IS
  'Append-only per-resource evidence for the seven Legal Hold surfaces. Clear is authoritative only when the latest evidence proves all 127 bits.';

CREATE INDEX ix_organization_legal_hold_coverage_latest
    ON organization.legal_hold_coverage_evidence
       (resource_kind, resource_id, coverage_version DESC);

-- ---------------------------------------------------------------------------
-- 4. Versioned retention schedule, classification and trusted trigger evidence
-- ---------------------------------------------------------------------------

CREATE TABLE organization.retention_schedules (
    schedule_id uuid PRIMARY KEY,
    schedule_code text NOT NULL CHECK (btrim(schedule_code) <> ''),
    schedule_version text NOT NULL CHECK (btrim(schedule_version) <> ''),
    authority_status text NOT NULL CHECK (authority_status IN ('INTERNAL_BASELINE', 'AUTHORITY_APPROVED')),
    approval_reference text NOT NULL CHECK (btrim(approval_reference) <> ''),
    approved_by_reference text NOT NULL CHECK (btrim(approved_by_reference) <> ''),
    approved_at_utc timestamptz NOT NULL,
    legal_classification_confirmed boolean NOT NULL DEFAULT false,
    authority_code text NULL,
    authority_decision_reference text NULL,
    authority_evidence_sha256 char(64) NULL
        CHECK (authority_evidence_sha256 IS NULL OR authority_evidence_sha256 ~ '^[0-9a-f]{64}$'),
    authority_verified_by_account_id uuid NULL
        CHECK (authority_verified_by_account_id IS NULL OR authority_verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    authority_verified_at_utc timestamptz NULL,
    CONSTRAINT uq_organization_retention_schedule_version UNIQUE (schedule_code, schedule_version),
    CONSTRAINT uq_organization_retention_schedule_id_version UNIQUE (schedule_id, schedule_version),
    CONSTRAINT ck_organization_retention_schedule_authority CHECK (
        (authority_status = 'INTERNAL_BASELINE'
            AND legal_classification_confirmed = false
            AND authority_code IS NULL
            AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL
            AND authority_verified_at_utc IS NULL)
        OR
        (authority_status = 'AUTHORITY_APPROVED'
            AND legal_classification_confirmed = true
            AND authority_code IS NOT NULL AND btrim(authority_code) <> ''
            AND authority_decision_reference IS NOT NULL AND btrim(authority_decision_reference) <> ''
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL)
    )
);

COMMENT ON TABLE organization.retention_schedules IS
  'Append-only versioned schedule metadata. No legal schedule, jurisdiction or retention duration is seeded by Migration 0018. INTERNAL_BASELINE is not legal authority.';

CREATE TABLE organization.retention_schedule_rules (
    schedule_id uuid NOT NULL
        REFERENCES organization.retention_schedules(schedule_id) ON DELETE RESTRICT,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    trigger_kind text NOT NULL CHECK (trigger_kind IN (
        'FINANCIAL_YEAR_END',
        'SENSITIVE_CHANGE',
        'RECORD_CREATED_OR_APPROVED_CLOSED',
        'AUTHORITY_RELEASE'
    )),
    retention_period_years integer NULL CHECK (retention_period_years IS NULL OR retention_period_years > 0),
    PRIMARY KEY (schedule_id, record_class),
    CONSTRAINT ck_organization_retention_rule_class_trigger CHECK (
        (record_class = 1 AND trigger_kind = 'FINANCIAL_YEAR_END' AND retention_period_years IS NOT NULL)
        OR (record_class = 2 AND trigger_kind = 'SENSITIVE_CHANGE' AND retention_period_years IS NOT NULL)
        OR (record_class = 3 AND trigger_kind = 'RECORD_CREATED_OR_APPROVED_CLOSED' AND retention_period_years IS NOT NULL)
        OR (record_class = 4 AND trigger_kind = 'AUTHORITY_RELEASE' AND retention_period_years IS NULL)
    )
);

COMMENT ON TABLE organization.retention_schedule_rules IS
  'Version-bound rules: 1=commercial/financial, 2=sensitive ownership/permission change, 3=technical security log, 4=judicial/audit/Legal Hold evidence. No duration is seeded.';

CREATE TABLE organization.retention_classification_evidence (
    classification_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    classification_version bigint NOT NULL CHECK (classification_version > 0),
    schedule_id uuid NOT NULL,
    schedule_version text NOT NULL CHECK (btrim(schedule_version) <> ''),
    approval_reference text NOT NULL CHECK (btrim(approval_reference) <> ''),
    approved_by_reference text NOT NULL CHECK (btrim(approved_by_reference) <> ''),
    approved_at_utc timestamptz NOT NULL,
    legal_classification_confirmed boolean NOT NULL,
    CONSTRAINT uq_organization_retention_classification_version
        UNIQUE (resource_kind, resource_id, classification_version),
    CONSTRAINT uq_organization_retention_classification_resource
        UNIQUE (classification_evidence_id, resource_kind, resource_id),
    CONSTRAINT uq_organization_retention_classification_schedule_resource
        UNIQUE (classification_evidence_id, schedule_id, resource_kind, resource_id),
    CONSTRAINT fk_organization_retention_classification_schedule
        FOREIGN KEY (schedule_id, schedule_version)
        REFERENCES organization.retention_schedules(schedule_id, schedule_version)
        ON DELETE RESTRICT
);

CREATE FUNCTION organization.guard_retention_classification_authority()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_authority_status text;
BEGIN
    SELECT authority_status
      INTO v_authority_status
      FROM organization.retention_schedules
     WHERE schedule_id = NEW.schedule_id
       AND schedule_version = NEW.schedule_version;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Retention schedule version is not available'
            USING ERRCODE = '23503';
    END IF;
    IF NEW.legal_classification_confirmed AND v_authority_status <> 'AUTHORITY_APPROVED' THEN
        RAISE EXCEPTION 'Legal classification requires an authority-approved schedule version'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE TRIGGER tr_organization_retention_classification_authority
BEFORE INSERT ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.guard_retention_classification_authority();

CREATE INDEX ix_organization_retention_classification_resource
    ON organization.retention_classification_evidence
       (resource_kind, resource_id, classification_version DESC);

CREATE TABLE organization.retention_classification_classes (
    classification_evidence_id uuid NOT NULL,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    schedule_id uuid NOT NULL,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    PRIMARY KEY (classification_evidence_id, record_class),
    FOREIGN KEY (classification_evidence_id, schedule_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, schedule_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    FOREIGN KEY (schedule_id, record_class)
        REFERENCES organization.retention_schedule_rules(schedule_id, record_class)
        ON DELETE RESTRICT
);

COMMENT ON TABLE organization.retention_classification_classes IS
  'Explicit classified record classes. Class 0 (Unclassified) is represented by absence of approved classification evidence, never by a persisted rule.';

CREATE FUNCTION organization.assert_retention_classification_has_classes()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_evidence_id uuid;
BEGIN
    v_evidence_id := NEW.classification_evidence_id;
    IF NOT EXISTS (
        SELECT 1
          FROM organization.retention_classification_classes c
         WHERE c.classification_evidence_id = v_evidence_id
    ) THEN
        RAISE EXCEPTION 'Retention classification evidence % requires at least one class row', v_evidence_id
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$function$;

CREATE CONSTRAINT TRIGGER ct_organization_retention_classification_requires_classes
AFTER INSERT ON organization.retention_classification_evidence
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION organization.assert_retention_classification_has_classes();

CREATE TABLE organization.retention_trigger_evidence (
    trigger_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    trigger_version bigint NOT NULL CHECK (trigger_version > 0),
    classification_evidence_id uuid NULL,
    financial_year_end_utc timestamptz NULL,
    sensitive_change_recorded_at_utc timestamptz NULL,
    record_created_at_utc timestamptz NULL,
    approved_event_closed_at_utc timestamptz NULL,
    is_linked_to_commercial_financial_evidence boolean NOT NULL DEFAULT false,
    source_module_code text NOT NULL CHECK (source_module_code ~ '^[a-z][a-z0-9]*(\.[a-z][a-z0-9]*)+$'),
    source_record_reference text NOT NULL CHECK (btrim(source_record_reference) <> ''),
    source_evidence_sha256 char(64) NOT NULL CHECK (source_evidence_sha256 ~ '^[0-9a-f]{64}$'),
    verified_by_account_id uuid NOT NULL CHECK (verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    verified_at_utc timestamptz NOT NULL,
    CONSTRAINT uq_organization_retention_trigger_version
        UNIQUE (resource_kind, resource_id, trigger_version),
    CONSTRAINT fk_organization_retention_trigger_classification_resource
        FOREIGN KEY (classification_evidence_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    CONSTRAINT ck_organization_retention_trigger_anchor
        CHECK (
            financial_year_end_utc IS NOT NULL
            OR sensitive_change_recorded_at_utc IS NOT NULL
            OR record_created_at_utc IS NOT NULL
            OR approved_event_closed_at_utc IS NOT NULL
        )
);

CREATE INDEX ix_organization_retention_trigger_resource
    ON organization.retention_trigger_evidence
       (resource_kind, resource_id, trigger_version DESC);

COMMENT ON TABLE organization.retention_trigger_evidence IS
  'Append-only trusted timestamp anchors bound to an exact resource and optional classification evidence. Source digest/verifier attribution is required; client timestamps are not trusted by this schema.';

-- ---------------------------------------------------------------------------
-- 5. Append-only and lifecycle enforcement
-- ---------------------------------------------------------------------------



CREATE TRIGGER tr_organization_history_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_no_truncate
BEFORE TRUNCATE ON organization.relationship_history
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_history_changes_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history_changes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_changes_no_truncate
BEFORE TRUNCATE ON organization.relationship_history_changes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_decisions_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_decisions
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_decisions_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_decisions
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_idempotency_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_idempotency
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_idempotency_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_idempotency
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_coverage_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_coverage_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_coverage_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_coverage_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_cases_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_cases
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedule_rules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedule_rules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedule_rules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedule_rules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classification_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classification_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classes_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_classes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classes_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_classes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_trigger_immutable
BEFORE UPDATE OR DELETE ON organization.retention_trigger_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_trigger_no_truncate
BEFORE TRUNCATE ON organization.retention_trigger_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

-- Trigger functions are invoked only by the schema-owned triggers. Do not expose
-- direct function execution to PUBLIC. No schema/table grants are created here.
REVOKE ALL ON FUNCTION organization.assert_relationship_history_has_changes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_case_update() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_decision_insert() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_legal_hold_snapshot_has_decision() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_retention_classification_has_classes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_retention_classification_authority() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_row_mutation() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_truncate() FROM PUBLIC;
)),
    authority_verified_by_account_id uuid NULL
        CHECK (authority_verified_by_account_id IS NULL OR authority_verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    authority_verified_at_utc timestamptz NULL,
    CONSTRAINT uq_organization_retention_schedule_version UNIQUE (schedule_code, schedule_version),
    CONSTRAINT uq_organization_retention_schedule_id_version UNIQUE (schedule_id, schedule_version),
    CONSTRAINT ck_organization_retention_schedule_authority CHECK (
        (authority_status = 'INTERNAL_BASELINE'
            AND legal_classification_confirmed = false
            AND authority_code IS NULL
            AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL
            AND authority_verified_at_utc IS NULL)
        OR
        (authority_status = 'AUTHORITY_APPROVED'
            AND legal_classification_confirmed = true
            AND authority_code IS NOT NULL AND btrim(authority_code) <> ''
            AND authority_decision_reference IS NOT NULL AND btrim(authority_decision_reference) <> ''
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL)
    )
);

COMMENT ON TABLE organization.retention_schedules IS
  'Append-only versioned schedule metadata. No legal schedule, jurisdiction or retention duration is seeded by Migration 0018. INTERNAL_BASELINE is not legal authority.';

CREATE TABLE organization.retention_schedule_rules (
    schedule_id uuid NOT NULL
        REFERENCES organization.retention_schedules(schedule_id) ON DELETE RESTRICT,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    trigger_kind text NOT NULL CHECK (trigger_kind IN (
        'FINANCIAL_YEAR_END',
        'SENSITIVE_CHANGE',
        'RECORD_CREATED_OR_APPROVED_CLOSED',
        'AUTHORITY_RELEASE'
    )),
    retention_period_years integer NULL CHECK (retention_period_years IS NULL OR retention_period_years > 0),
    PRIMARY KEY (schedule_id, record_class),
    CONSTRAINT ck_organization_retention_rule_class_trigger CHECK (
        (record_class = 1 AND trigger_kind = 'FINANCIAL_YEAR_END' AND retention_period_years IS NOT NULL)
        OR (record_class = 2 AND trigger_kind = 'SENSITIVE_CHANGE' AND retention_period_years IS NOT NULL)
        OR (record_class = 3 AND trigger_kind = 'RECORD_CREATED_OR_APPROVED_CLOSED' AND retention_period_years IS NOT NULL)
        OR (record_class = 4 AND trigger_kind = 'AUTHORITY_RELEASE' AND retention_period_years IS NULL)
    )
);

COMMENT ON TABLE organization.retention_schedule_rules IS
  'Version-bound rules: 1=commercial/financial, 2=sensitive ownership/permission change, 3=technical security log, 4=judicial/audit/Legal Hold evidence. No duration is seeded.';

CREATE TABLE organization.retention_classification_evidence (
    classification_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    classification_version bigint NOT NULL CHECK (classification_version > 0),
    schedule_id uuid NOT NULL,
    schedule_version text NOT NULL CHECK (btrim(schedule_version) <> ''),
    approval_reference text NOT NULL CHECK (btrim(approval_reference) <> ''),
    approved_by_reference text NOT NULL CHECK (btrim(approved_by_reference) <> ''),
    approved_at_utc timestamptz NOT NULL,
    legal_classification_confirmed boolean NOT NULL,
    CONSTRAINT uq_organization_retention_classification_version
        UNIQUE (resource_kind, resource_id, classification_version),
    CONSTRAINT uq_organization_retention_classification_resource
        UNIQUE (classification_evidence_id, resource_kind, resource_id),
    CONSTRAINT uq_organization_retention_classification_schedule_resource
        UNIQUE (classification_evidence_id, schedule_id, resource_kind, resource_id),
    CONSTRAINT fk_organization_retention_classification_schedule
        FOREIGN KEY (schedule_id, schedule_version)
        REFERENCES organization.retention_schedules(schedule_id, schedule_version)
        ON DELETE RESTRICT
);

CREATE FUNCTION organization.guard_retention_classification_authority()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_authority_status text;
BEGIN
    SELECT authority_status
      INTO v_authority_status
      FROM organization.retention_schedules
     WHERE schedule_id = NEW.schedule_id
       AND schedule_version = NEW.schedule_version;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Retention schedule version is not available'
            USING ERRCODE = '23503';
    END IF;
    IF NEW.legal_classification_confirmed AND v_authority_status <> 'AUTHORITY_APPROVED' THEN
        RAISE EXCEPTION 'Legal classification requires an authority-approved schedule version'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE TRIGGER tr_organization_retention_classification_authority
BEFORE INSERT ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.guard_retention_classification_authority();

CREATE INDEX ix_organization_retention_classification_resource
    ON organization.retention_classification_evidence
       (resource_kind, resource_id, classification_version DESC);

CREATE TABLE organization.retention_classification_classes (
    classification_evidence_id uuid NOT NULL,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    schedule_id uuid NOT NULL,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    PRIMARY KEY (classification_evidence_id, record_class),
    FOREIGN KEY (classification_evidence_id, schedule_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, schedule_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    FOREIGN KEY (schedule_id, record_class)
        REFERENCES organization.retention_schedule_rules(schedule_id, record_class)
        ON DELETE RESTRICT
);

COMMENT ON TABLE organization.retention_classification_classes IS
  'Explicit classified record classes. Class 0 (Unclassified) is represented by absence of approved classification evidence, never by a persisted rule.';

CREATE FUNCTION organization.assert_retention_classification_has_classes()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_evidence_id uuid;
BEGIN
    v_evidence_id := NEW.classification_evidence_id;
    IF NOT EXISTS (
        SELECT 1
          FROM organization.retention_classification_classes c
         WHERE c.classification_evidence_id = v_evidence_id
    ) THEN
        RAISE EXCEPTION 'Retention classification evidence % requires at least one class row', v_evidence_id
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$function$;

CREATE CONSTRAINT TRIGGER ct_organization_retention_classification_requires_classes
AFTER INSERT ON organization.retention_classification_evidence
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION organization.assert_retention_classification_has_classes();

CREATE TABLE organization.retention_trigger_evidence (
    trigger_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    trigger_version bigint NOT NULL CHECK (trigger_version > 0),
    classification_evidence_id uuid NULL,
    financial_year_end_utc timestamptz NULL,
    sensitive_change_recorded_at_utc timestamptz NULL,
    record_created_at_utc timestamptz NULL,
    approved_event_closed_at_utc timestamptz NULL,
    is_linked_to_commercial_financial_evidence boolean NOT NULL DEFAULT false,
    source_module_code text NOT NULL CHECK (source_module_code ~ '^[a-z][a-z0-9]*(\.[a-z][a-z0-9]*)+$'),
    source_record_reference text NOT NULL CHECK (btrim(source_record_reference) <> ''),
    source_evidence_sha256 char(64) NOT NULL CHECK (source_evidence_sha256 ~ '^[0-9a-f]{64}$'),
    verified_by_account_id uuid NOT NULL CHECK (verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    verified_at_utc timestamptz NOT NULL,
    CONSTRAINT uq_organization_retention_trigger_version
        UNIQUE (resource_kind, resource_id, trigger_version),
    CONSTRAINT fk_organization_retention_trigger_classification_resource
        FOREIGN KEY (classification_evidence_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    CONSTRAINT ck_organization_retention_trigger_anchor
        CHECK (
            financial_year_end_utc IS NOT NULL
            OR sensitive_change_recorded_at_utc IS NOT NULL
            OR record_created_at_utc IS NOT NULL
            OR approved_event_closed_at_utc IS NOT NULL
        )
);

CREATE INDEX ix_organization_retention_trigger_resource
    ON organization.retention_trigger_evidence
       (resource_kind, resource_id, trigger_version DESC);

COMMENT ON TABLE organization.retention_trigger_evidence IS
  'Append-only trusted timestamp anchors bound to an exact resource and optional classification evidence. Source digest/verifier attribution is required; client timestamps are not trusted by this schema.';

-- ---------------------------------------------------------------------------
-- 5. Append-only and lifecycle enforcement
-- ---------------------------------------------------------------------------



CREATE TRIGGER tr_organization_history_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_no_truncate
BEFORE TRUNCATE ON organization.relationship_history
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_history_changes_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history_changes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_changes_no_truncate
BEFORE TRUNCATE ON organization.relationship_history_changes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_decisions_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_decisions
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_decisions_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_decisions
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_idempotency_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_idempotency
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_idempotency_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_idempotency
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_coverage_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_coverage_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_coverage_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_coverage_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_cases_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_cases
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedule_rules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedule_rules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedule_rules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedule_rules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classification_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classification_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classes_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_classes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classes_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_classes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_trigger_immutable
BEFORE UPDATE OR DELETE ON organization.retention_trigger_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_trigger_no_truncate
BEFORE TRUNCATE ON organization.retention_trigger_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

-- Trigger functions are invoked only by the schema-owned triggers. Do not expose
-- direct function execution to PUBLIC. No schema/table grants are created here.
REVOKE ALL ON FUNCTION organization.assert_relationship_history_has_changes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_case_update() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_decision_insert() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_legal_hold_snapshot_has_decision() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_retention_classification_has_classes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_retention_classification_authority() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_row_mutation() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_truncate() FROM PUBLIC;
)),
    authority_verified_by_account_id uuid NULL
        CHECK (authority_verified_by_account_id IS NULL OR authority_verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    authority_verified_at_utc timestamptz NULL,
    CONSTRAINT uq_organization_legal_hold_decision_version UNIQUE (hold_id, case_version),
    CONSTRAINT ck_organization_legal_hold_transition_shape CHECK (
        (case_version = 1 AND from_state = 1 AND to_state = 1
            AND approver_account_id IS NULL
            AND authority_code IS NULL AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL AND authority_verified_at_utc IS NULL)
        OR
        (case_version > 1 AND (
            (from_state = 1 AND to_state IN (2, 4))
            OR (from_state = 2 AND to_state = 3)
            OR (from_state = 3 AND to_state = 5)
        ))
    ),
    CONSTRAINT ck_organization_legal_hold_authority_evidence_all_or_none CHECK (
        (authority_code IS NULL AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL AND authority_verified_at_utc IS NULL)
        OR
        (btrim(authority_code) <> '' AND btrim(authority_decision_reference) <> ''
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL)
    ),
    CONSTRAINT ck_organization_legal_hold_transition_authority CHECK (
        (to_state IN (2, 4, 5)
            AND approver_account_id IS NOT NULL
            AND authority_code IS NOT NULL
            AND authority_decision_reference IS NOT NULL
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL
            AND evidence_reference = authority_decision_reference)
        OR
        (to_state IN (1, 3)
            AND approver_account_id IS NULL
            AND authority_code IS NULL
            AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL
            AND authority_verified_at_utc IS NULL)
    )
);

COMMENT ON TABLE organization.legal_hold_decisions IS
  'Append-only Legal Hold transition ledger. Authority fields contain verified evidence references and SHA-256 digest; this table does not establish legal competence.';

CREATE INDEX ix_organization_legal_hold_decisions_timeline
    ON organization.legal_hold_decisions (hold_id, case_version, decision_id);

CREATE FUNCTION organization.guard_legal_hold_case_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
BEGIN
    IF NEW.hold_id IS DISTINCT FROM OLD.hold_id
       OR NEW.resource_kind IS DISTINCT FROM OLD.resource_kind
       OR NEW.resource_id IS DISTINCT FROM OLD.resource_id
       OR NEW.requested_by_account_id IS DISTINCT FROM OLD.requested_by_account_id
       OR NEW.reason IS DISTINCT FROM OLD.reason
       OR NEW.request_evidence_reference IS DISTINCT FROM OLD.request_evidence_reference
       OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
       OR NEW.requested_at_utc IS DISTINCT FROM OLD.requested_at_utc THEN
        RAISE EXCEPTION 'Legal Hold case request identity and evidence are immutable'
            USING ERRCODE = '55000';
    END IF;

    IF NEW.case_version <> OLD.case_version + 1 THEN
        RAISE EXCEPTION 'Legal Hold case version must increment by exactly one'
            USING ERRCODE = '23514';
    END IF;

    IF NOT (
        (OLD.state = 1 AND NEW.state IN (2, 4))
        OR (OLD.state = 2 AND NEW.state = 3)
        OR (OLD.state = 3 AND NEW.state = 5)
    ) THEN
        RAISE EXCEPTION 'Illegal Legal Hold state transition: % -> %', OLD.state, NEW.state
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE FUNCTION organization.guard_legal_hold_decision_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_requester uuid;
    v_previous_state smallint;
BEGIN
    SELECT requested_by_account_id
      INTO v_requester
      FROM organization.legal_hold_cases
     WHERE hold_id = NEW.hold_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Legal Hold case % does not exist', NEW.hold_id
            USING ERRCODE = '23503';
    END IF;

    IF NEW.case_version = 1 THEN
        IF NEW.actor_account_id <> v_requester
           OR NEW.from_state <> 1 OR NEW.to_state <> 1 THEN
            RAISE EXCEPTION 'Initial Legal Hold decision must be the requester Pending -> Pending record'
                USING ERRCODE = '23514';
        END IF;
    ELSE
        SELECT to_state
          INTO v_previous_state
          FROM organization.legal_hold_decisions
         WHERE hold_id = NEW.hold_id
           AND case_version = NEW.case_version - 1;
        IF NOT FOUND OR v_previous_state <> NEW.from_state THEN
            RAISE EXCEPTION 'Legal Hold decision must continue the immediately preceding case version'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    IF NEW.to_state IN (2, 4, 5) THEN
        IF NEW.actor_account_id = v_requester
           OR NEW.approver_account_id = v_requester
           OR NEW.actor_account_id = NEW.approver_account_id
           OR NEW.authority_verified_by_account_id = v_requester
           OR NEW.authority_verified_by_account_id = NEW.actor_account_id
           OR NEW.authority_verified_by_account_id = NEW.approver_account_id THEN
            RAISE EXCEPTION 'Legal Hold requester, decision maker and evidence verifier must be distinct'
                USING ERRCODE = '23514';
        END IF;
    END IF;
    RETURN NEW;
END;
$function$;

CREATE FUNCTION organization.assert_legal_hold_snapshot_has_decision()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_hold_id uuid;
    v_state smallint;
    v_version bigint;
    v_decision_state smallint;
BEGIN
    v_hold_id := NEW.hold_id;
    SELECT state, case_version
      INTO v_state, v_version
      FROM organization.legal_hold_cases
     WHERE hold_id = v_hold_id;
    IF NOT FOUND THEN
        RETURN NULL;
    END IF;

    SELECT to_state
      INTO v_decision_state
      FROM organization.legal_hold_decisions
     WHERE hold_id = v_hold_id
       AND case_version = v_version;
    IF NOT FOUND OR v_decision_state <> v_state THEN
        RAISE EXCEPTION 'Legal Hold case % version % has no matching immutable decision', v_hold_id, v_version
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$function$;

CREATE TRIGGER tr_organization_legal_hold_case_update
BEFORE UPDATE ON organization.legal_hold_cases
FOR EACH ROW EXECUTE FUNCTION organization.guard_legal_hold_case_update();

CREATE TRIGGER tr_organization_legal_hold_case_delete
BEFORE DELETE ON organization.legal_hold_cases
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();

CREATE TRIGGER tr_organization_legal_hold_decision_insert
BEFORE INSERT ON organization.legal_hold_decisions
FOR EACH ROW EXECUTE FUNCTION organization.guard_legal_hold_decision_insert();

CREATE CONSTRAINT TRIGGER ct_organization_legal_hold_snapshot_decision
AFTER INSERT OR UPDATE ON organization.legal_hold_cases
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION organization.assert_legal_hold_snapshot_has_decision();

-- ---------------------------------------------------------------------------
-- 3. Idempotency and authoritative coverage evidence
-- ---------------------------------------------------------------------------

CREATE TABLE organization.legal_hold_idempotency (
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    idempotency_key text NOT NULL CHECK (btrim(idempotency_key) <> ''),
    command_fingerprint_sha256 char(64) NOT NULL CHECK (command_fingerprint_sha256 ~ '^[0-9a-f]{64}$'),
    result_id uuid NOT NULL CHECK (result_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    recorded_at_utc timestamptz NOT NULL,
    PRIMARY KEY (resource_kind, resource_id, idempotency_key)
);

COMMENT ON TABLE organization.legal_hold_idempotency IS
  'Immutable resource-scoped command fingerprint/result records. Replays with changed payload must be rejected by the application.';

CREATE TABLE organization.legal_hold_coverage_evidence (
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    coverage_version bigint NOT NULL CHECK (coverage_version > 0),
    verified_surfaces integer NOT NULL CHECK (verified_surfaces BETWEEN 0 AND 127),
    policy_version text NOT NULL CHECK (btrim(policy_version) <> ''),
    verified_at_utc timestamptz NOT NULL,
    PRIMARY KEY (resource_kind, resource_id, coverage_version)
);

COMMENT ON TABLE organization.legal_hold_coverage_evidence IS
  'Append-only per-resource evidence for the seven Legal Hold surfaces. Clear is authoritative only when the latest evidence proves all 127 bits.';

CREATE INDEX ix_organization_legal_hold_coverage_latest
    ON organization.legal_hold_coverage_evidence
       (resource_kind, resource_id, coverage_version DESC);

-- ---------------------------------------------------------------------------
-- 4. Versioned retention schedule, classification and trusted trigger evidence
-- ---------------------------------------------------------------------------

CREATE TABLE organization.retention_schedules (
    schedule_id uuid PRIMARY KEY,
    schedule_code text NOT NULL CHECK (btrim(schedule_code) <> ''),
    schedule_version text NOT NULL CHECK (btrim(schedule_version) <> ''),
    authority_status text NOT NULL CHECK (authority_status IN ('INTERNAL_BASELINE', 'AUTHORITY_APPROVED')),
    approval_reference text NOT NULL CHECK (btrim(approval_reference) <> ''),
    approved_by_reference text NOT NULL CHECK (btrim(approved_by_reference) <> ''),
    approved_at_utc timestamptz NOT NULL,
    legal_classification_confirmed boolean NOT NULL DEFAULT false,
    authority_code text NULL,
    authority_decision_reference text NULL,
    authority_evidence_sha256 char(64) NULL
        CHECK (authority_evidence_sha256 IS NULL OR authority_evidence_sha256 ~ '^[0-9a-f]{64}$'),
    authority_verified_by_account_id uuid NULL
        CHECK (authority_verified_by_account_id IS NULL OR authority_verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    authority_verified_at_utc timestamptz NULL,
    CONSTRAINT uq_organization_retention_schedule_version UNIQUE (schedule_code, schedule_version),
    CONSTRAINT uq_organization_retention_schedule_id_version UNIQUE (schedule_id, schedule_version),
    CONSTRAINT ck_organization_retention_schedule_authority CHECK (
        (authority_status = 'INTERNAL_BASELINE'
            AND legal_classification_confirmed = false
            AND authority_code IS NULL
            AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL
            AND authority_verified_at_utc IS NULL)
        OR
        (authority_status = 'AUTHORITY_APPROVED'
            AND legal_classification_confirmed = true
            AND authority_code IS NOT NULL AND btrim(authority_code) <> ''
            AND authority_decision_reference IS NOT NULL AND btrim(authority_decision_reference) <> ''
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL)
    )
);

COMMENT ON TABLE organization.retention_schedules IS
  'Append-only versioned schedule metadata. No legal schedule, jurisdiction or retention duration is seeded by Migration 0018. INTERNAL_BASELINE is not legal authority.';

CREATE TABLE organization.retention_schedule_rules (
    schedule_id uuid NOT NULL
        REFERENCES organization.retention_schedules(schedule_id) ON DELETE RESTRICT,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    trigger_kind text NOT NULL CHECK (trigger_kind IN (
        'FINANCIAL_YEAR_END',
        'SENSITIVE_CHANGE',
        'RECORD_CREATED_OR_APPROVED_CLOSED',
        'AUTHORITY_RELEASE'
    )),
    retention_period_years integer NULL CHECK (retention_period_years IS NULL OR retention_period_years > 0),
    PRIMARY KEY (schedule_id, record_class),
    CONSTRAINT ck_organization_retention_rule_class_trigger CHECK (
        (record_class = 1 AND trigger_kind = 'FINANCIAL_YEAR_END' AND retention_period_years IS NOT NULL)
        OR (record_class = 2 AND trigger_kind = 'SENSITIVE_CHANGE' AND retention_period_years IS NOT NULL)
        OR (record_class = 3 AND trigger_kind = 'RECORD_CREATED_OR_APPROVED_CLOSED' AND retention_period_years IS NOT NULL)
        OR (record_class = 4 AND trigger_kind = 'AUTHORITY_RELEASE' AND retention_period_years IS NULL)
    )
);

COMMENT ON TABLE organization.retention_schedule_rules IS
  'Version-bound rules: 1=commercial/financial, 2=sensitive ownership/permission change, 3=technical security log, 4=judicial/audit/Legal Hold evidence. No duration is seeded.';

CREATE TABLE organization.retention_classification_evidence (
    classification_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    classification_version bigint NOT NULL CHECK (classification_version > 0),
    schedule_id uuid NOT NULL,
    schedule_version text NOT NULL CHECK (btrim(schedule_version) <> ''),
    approval_reference text NOT NULL CHECK (btrim(approval_reference) <> ''),
    approved_by_reference text NOT NULL CHECK (btrim(approved_by_reference) <> ''),
    approved_at_utc timestamptz NOT NULL,
    legal_classification_confirmed boolean NOT NULL,
    CONSTRAINT uq_organization_retention_classification_version
        UNIQUE (resource_kind, resource_id, classification_version),
    CONSTRAINT uq_organization_retention_classification_resource
        UNIQUE (classification_evidence_id, resource_kind, resource_id),
    CONSTRAINT uq_organization_retention_classification_schedule_resource
        UNIQUE (classification_evidence_id, schedule_id, resource_kind, resource_id),
    CONSTRAINT fk_organization_retention_classification_schedule
        FOREIGN KEY (schedule_id, schedule_version)
        REFERENCES organization.retention_schedules(schedule_id, schedule_version)
        ON DELETE RESTRICT
);

CREATE FUNCTION organization.guard_retention_classification_authority()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_authority_status text;
BEGIN
    SELECT authority_status
      INTO v_authority_status
      FROM organization.retention_schedules
     WHERE schedule_id = NEW.schedule_id
       AND schedule_version = NEW.schedule_version;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Retention schedule version is not available'
            USING ERRCODE = '23503';
    END IF;
    IF NEW.legal_classification_confirmed AND v_authority_status <> 'AUTHORITY_APPROVED' THEN
        RAISE EXCEPTION 'Legal classification requires an authority-approved schedule version'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE TRIGGER tr_organization_retention_classification_authority
BEFORE INSERT ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.guard_retention_classification_authority();

CREATE INDEX ix_organization_retention_classification_resource
    ON organization.retention_classification_evidence
       (resource_kind, resource_id, classification_version DESC);

CREATE TABLE organization.retention_classification_classes (
    classification_evidence_id uuid NOT NULL,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    schedule_id uuid NOT NULL,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    PRIMARY KEY (classification_evidence_id, record_class),
    FOREIGN KEY (classification_evidence_id, schedule_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, schedule_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    FOREIGN KEY (schedule_id, record_class)
        REFERENCES organization.retention_schedule_rules(schedule_id, record_class)
        ON DELETE RESTRICT
);

COMMENT ON TABLE organization.retention_classification_classes IS
  'Explicit classified record classes. Class 0 (Unclassified) is represented by absence of approved classification evidence, never by a persisted rule.';

CREATE FUNCTION organization.assert_retention_classification_has_classes()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_evidence_id uuid;
BEGIN
    v_evidence_id := NEW.classification_evidence_id;
    IF NOT EXISTS (
        SELECT 1
          FROM organization.retention_classification_classes c
         WHERE c.classification_evidence_id = v_evidence_id
    ) THEN
        RAISE EXCEPTION 'Retention classification evidence % requires at least one class row', v_evidence_id
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$function$;

CREATE CONSTRAINT TRIGGER ct_organization_retention_classification_requires_classes
AFTER INSERT ON organization.retention_classification_evidence
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION organization.assert_retention_classification_has_classes();

CREATE TABLE organization.retention_trigger_evidence (
    trigger_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    trigger_version bigint NOT NULL CHECK (trigger_version > 0),
    classification_evidence_id uuid NULL,
    financial_year_end_utc timestamptz NULL,
    sensitive_change_recorded_at_utc timestamptz NULL,
    record_created_at_utc timestamptz NULL,
    approved_event_closed_at_utc timestamptz NULL,
    is_linked_to_commercial_financial_evidence boolean NOT NULL DEFAULT false,
    source_module_code text NOT NULL CHECK (source_module_code ~ '^[a-z][a-z0-9]*(\.[a-z][a-z0-9]*)+$'),
    source_record_reference text NOT NULL CHECK (btrim(source_record_reference) <> ''),
    source_evidence_sha256 char(64) NOT NULL CHECK (source_evidence_sha256 ~ '^[0-9a-f]{64}$'),
    verified_by_account_id uuid NOT NULL CHECK (verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    verified_at_utc timestamptz NOT NULL,
    CONSTRAINT uq_organization_retention_trigger_version
        UNIQUE (resource_kind, resource_id, trigger_version),
    CONSTRAINT fk_organization_retention_trigger_classification_resource
        FOREIGN KEY (classification_evidence_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    CONSTRAINT ck_organization_retention_trigger_anchor
        CHECK (
            financial_year_end_utc IS NOT NULL
            OR sensitive_change_recorded_at_utc IS NOT NULL
            OR record_created_at_utc IS NOT NULL
            OR approved_event_closed_at_utc IS NOT NULL
        )
);

CREATE INDEX ix_organization_retention_trigger_resource
    ON organization.retention_trigger_evidence
       (resource_kind, resource_id, trigger_version DESC);

COMMENT ON TABLE organization.retention_trigger_evidence IS
  'Append-only trusted timestamp anchors bound to an exact resource and optional classification evidence. Source digest/verifier attribution is required; client timestamps are not trusted by this schema.';

-- ---------------------------------------------------------------------------
-- 5. Append-only and lifecycle enforcement
-- ---------------------------------------------------------------------------



CREATE TRIGGER tr_organization_history_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_no_truncate
BEFORE TRUNCATE ON organization.relationship_history
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_history_changes_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history_changes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_changes_no_truncate
BEFORE TRUNCATE ON organization.relationship_history_changes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_decisions_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_decisions
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_decisions_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_decisions
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_idempotency_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_idempotency
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_idempotency_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_idempotency
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_coverage_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_coverage_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_coverage_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_coverage_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_cases_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_cases
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedule_rules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedule_rules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedule_rules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedule_rules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classification_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classification_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classes_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_classes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classes_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_classes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_trigger_immutable
BEFORE UPDATE OR DELETE ON organization.retention_trigger_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_trigger_no_truncate
BEFORE TRUNCATE ON organization.retention_trigger_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

-- Trigger functions are invoked only by the schema-owned triggers. Do not expose
-- direct function execution to PUBLIC. No schema/table grants are created here.
REVOKE ALL ON FUNCTION organization.assert_relationship_history_has_changes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_case_update() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_decision_insert() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_legal_hold_snapshot_has_decision() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_retention_classification_has_classes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_retention_classification_authority() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_row_mutation() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_truncate() FROM PUBLIC;

    ),
    result_id uuid NOT NULL CHECK (result_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    recorded_at_utc timestamptz NOT NULL,
    PRIMARY KEY (resource_kind, resource_id, idempotency_key)
);

COMMENT ON TABLE organization.legal_hold_idempotency IS
  'Immutable resource-scoped command fingerprint/result records. Replays with changed payload must be rejected by the application.';

CREATE TABLE organization.legal_hold_coverage_evidence (
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    coverage_version bigint NOT NULL CHECK (coverage_version > 0),
    verified_surfaces integer NOT NULL CHECK (verified_surfaces BETWEEN 0 AND 127),
    policy_version text NOT NULL CHECK (btrim(policy_version) <> ''),
    verified_at_utc timestamptz NOT NULL,
    PRIMARY KEY (resource_kind, resource_id, coverage_version)
);

COMMENT ON TABLE organization.legal_hold_coverage_evidence IS
  'Append-only per-resource evidence for the seven Legal Hold surfaces. Clear is authoritative only when the latest evidence proves all 127 bits.';

CREATE INDEX ix_organization_legal_hold_coverage_latest
    ON organization.legal_hold_coverage_evidence
       (resource_kind, resource_id, coverage_version DESC);

-- ---------------------------------------------------------------------------
-- 4. Versioned retention schedule, classification and trusted trigger evidence
-- ---------------------------------------------------------------------------

CREATE TABLE organization.retention_schedules (
    schedule_id uuid PRIMARY KEY,
    schedule_code text NOT NULL CHECK (btrim(schedule_code) <> ''),
    schedule_version text NOT NULL CHECK (btrim(schedule_version) <> ''),
    authority_status text NOT NULL CHECK (authority_status IN ('INTERNAL_BASELINE', 'AUTHORITY_APPROVED')),
    approval_reference text NOT NULL CHECK (btrim(approval_reference) <> ''),
    approved_by_reference text NOT NULL CHECK (btrim(approved_by_reference) <> ''),
    approved_at_utc timestamptz NOT NULL,
    legal_classification_confirmed boolean NOT NULL DEFAULT false,
    authority_code text NULL,
    authority_decision_reference text NULL,
    authority_evidence_sha256 char(64) NULL
        CHECK (authority_evidence_sha256 IS NULL OR authority_evidence_sha256 ~ '^[0-9a-f]{64}$'),
    authority_verified_by_account_id uuid NULL
        CHECK (authority_verified_by_account_id IS NULL OR authority_verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    authority_verified_at_utc timestamptz NULL,
    CONSTRAINT uq_organization_retention_schedule_version UNIQUE (schedule_code, schedule_version),
    CONSTRAINT uq_organization_retention_schedule_id_version UNIQUE (schedule_id, schedule_version),
    CONSTRAINT ck_organization_retention_schedule_authority CHECK (
        (authority_status = 'INTERNAL_BASELINE'
            AND legal_classification_confirmed = false
            AND authority_code IS NULL
            AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL
            AND authority_verified_at_utc IS NULL)
        OR
        (authority_status = 'AUTHORITY_APPROVED'
            AND legal_classification_confirmed = true
            AND authority_code IS NOT NULL AND btrim(authority_code) <> ''
            AND authority_decision_reference IS NOT NULL AND btrim(authority_decision_reference) <> ''
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL)
    )
);

COMMENT ON TABLE organization.retention_schedules IS
  'Append-only versioned schedule metadata. No legal schedule, jurisdiction or retention duration is seeded by Migration 0018. INTERNAL_BASELINE is not legal authority.';

CREATE TABLE organization.retention_schedule_rules (
    schedule_id uuid NOT NULL
        REFERENCES organization.retention_schedules(schedule_id) ON DELETE RESTRICT,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    trigger_kind text NOT NULL CHECK (trigger_kind IN (
        'FINANCIAL_YEAR_END',
        'SENSITIVE_CHANGE',
        'RECORD_CREATED_OR_APPROVED_CLOSED',
        'AUTHORITY_RELEASE'
    )),
    retention_period_years integer NULL CHECK (retention_period_years IS NULL OR retention_period_years > 0),
    PRIMARY KEY (schedule_id, record_class),
    CONSTRAINT ck_organization_retention_rule_class_trigger CHECK (
        (record_class = 1 AND trigger_kind = 'FINANCIAL_YEAR_END' AND retention_period_years IS NOT NULL)
        OR (record_class = 2 AND trigger_kind = 'SENSITIVE_CHANGE' AND retention_period_years IS NOT NULL)
        OR (record_class = 3 AND trigger_kind = 'RECORD_CREATED_OR_APPROVED_CLOSED' AND retention_period_years IS NOT NULL)
        OR (record_class = 4 AND trigger_kind = 'AUTHORITY_RELEASE' AND retention_period_years IS NULL)
    )
);

COMMENT ON TABLE organization.retention_schedule_rules IS
  'Version-bound rules: 1=commercial/financial, 2=sensitive ownership/permission change, 3=technical security log, 4=judicial/audit/Legal Hold evidence. No duration is seeded.';

CREATE TABLE organization.retention_classification_evidence (
    classification_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    classification_version bigint NOT NULL CHECK (classification_version > 0),
    schedule_id uuid NOT NULL,
    schedule_version text NOT NULL CHECK (btrim(schedule_version) <> ''),
    approval_reference text NOT NULL CHECK (btrim(approval_reference) <> ''),
    approved_by_reference text NOT NULL CHECK (btrim(approved_by_reference) <> ''),
    approved_at_utc timestamptz NOT NULL,
    legal_classification_confirmed boolean NOT NULL,
    CONSTRAINT uq_organization_retention_classification_version
        UNIQUE (resource_kind, resource_id, classification_version),
    CONSTRAINT uq_organization_retention_classification_resource
        UNIQUE (classification_evidence_id, resource_kind, resource_id),
    CONSTRAINT uq_organization_retention_classification_schedule_resource
        UNIQUE (classification_evidence_id, schedule_id, resource_kind, resource_id),
    CONSTRAINT fk_organization_retention_classification_schedule
        FOREIGN KEY (schedule_id, schedule_version)
        REFERENCES organization.retention_schedules(schedule_id, schedule_version)
        ON DELETE RESTRICT
);

CREATE FUNCTION organization.guard_retention_classification_authority()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_authority_status text;
BEGIN
    SELECT authority_status
      INTO v_authority_status
      FROM organization.retention_schedules
     WHERE schedule_id = NEW.schedule_id
       AND schedule_version = NEW.schedule_version;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Retention schedule version is not available'
            USING ERRCODE = '23503';
    END IF;
    IF NEW.legal_classification_confirmed AND v_authority_status <> 'AUTHORITY_APPROVED' THEN
        RAISE EXCEPTION 'Legal classification requires an authority-approved schedule version'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE TRIGGER tr_organization_retention_classification_authority
BEFORE INSERT ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.guard_retention_classification_authority();

CREATE INDEX ix_organization_retention_classification_resource
    ON organization.retention_classification_evidence
       (resource_kind, resource_id, classification_version DESC);

CREATE TABLE organization.retention_classification_classes (
    classification_evidence_id uuid NOT NULL,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    schedule_id uuid NOT NULL,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    PRIMARY KEY (classification_evidence_id, record_class),
    FOREIGN KEY (classification_evidence_id, schedule_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, schedule_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    FOREIGN KEY (schedule_id, record_class)
        REFERENCES organization.retention_schedule_rules(schedule_id, record_class)
        ON DELETE RESTRICT
);

COMMENT ON TABLE organization.retention_classification_classes IS
  'Explicit classified record classes. Class 0 (Unclassified) is represented by absence of approved classification evidence, never by a persisted rule.';

CREATE FUNCTION organization.assert_retention_classification_has_classes()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_evidence_id uuid;
BEGIN
    v_evidence_id := NEW.classification_evidence_id;
    IF NOT EXISTS (
        SELECT 1
          FROM organization.retention_classification_classes c
         WHERE c.classification_evidence_id = v_evidence_id
    ) THEN
        RAISE EXCEPTION 'Retention classification evidence % requires at least one class row', v_evidence_id
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$function$;

CREATE CONSTRAINT TRIGGER ct_organization_retention_classification_requires_classes
AFTER INSERT ON organization.retention_classification_evidence
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION organization.assert_retention_classification_has_classes();

CREATE TABLE organization.retention_trigger_evidence (
    trigger_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    trigger_version bigint NOT NULL CHECK (trigger_version > 0),
    classification_evidence_id uuid NULL,
    financial_year_end_utc timestamptz NULL,
    sensitive_change_recorded_at_utc timestamptz NULL,
    record_created_at_utc timestamptz NULL,
    approved_event_closed_at_utc timestamptz NULL,
    is_linked_to_commercial_financial_evidence boolean NOT NULL DEFAULT false,
    source_module_code text NOT NULL CHECK (source_module_code ~ '^[a-z][a-z0-9]*(\.[a-z][a-z0-9]*)+$'),
    source_record_reference text NOT NULL CHECK (btrim(source_record_reference) <> ''),
    source_evidence_sha256 char(64) NOT NULL CHECK (source_evidence_sha256 ~ '^[0-9a-f]{64}$'),
    verified_by_account_id uuid NOT NULL CHECK (verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    verified_at_utc timestamptz NOT NULL,
    CONSTRAINT uq_organization_retention_trigger_version
        UNIQUE (resource_kind, resource_id, trigger_version),
    CONSTRAINT fk_organization_retention_trigger_classification_resource
        FOREIGN KEY (classification_evidence_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    CONSTRAINT ck_organization_retention_trigger_anchor
        CHECK (
            financial_year_end_utc IS NOT NULL
            OR sensitive_change_recorded_at_utc IS NOT NULL
            OR record_created_at_utc IS NOT NULL
            OR approved_event_closed_at_utc IS NOT NULL
        )
);

CREATE INDEX ix_organization_retention_trigger_resource
    ON organization.retention_trigger_evidence
       (resource_kind, resource_id, trigger_version DESC);

COMMENT ON TABLE organization.retention_trigger_evidence IS
  'Append-only trusted timestamp anchors bound to an exact resource and optional classification evidence. Source digest/verifier attribution is required; client timestamps are not trusted by this schema.';

-- ---------------------------------------------------------------------------
-- 5. Append-only and lifecycle enforcement
-- ---------------------------------------------------------------------------



CREATE TRIGGER tr_organization_history_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_no_truncate
BEFORE TRUNCATE ON organization.relationship_history
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_history_changes_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history_changes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_changes_no_truncate
BEFORE TRUNCATE ON organization.relationship_history_changes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_decisions_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_decisions
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_decisions_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_decisions
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_idempotency_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_idempotency
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_idempotency_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_idempotency
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_coverage_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_coverage_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_coverage_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_coverage_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_cases_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_cases
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedule_rules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedule_rules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedule_rules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedule_rules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classification_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classification_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classes_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_classes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classes_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_classes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_trigger_immutable
BEFORE UPDATE OR DELETE ON organization.retention_trigger_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_trigger_no_truncate
BEFORE TRUNCATE ON organization.retention_trigger_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

-- Trigger functions are invoked only by the schema-owned triggers. Do not expose
-- direct function execution to PUBLIC. No schema/table grants are created here.
REVOKE ALL ON FUNCTION organization.assert_relationship_history_has_changes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_case_update() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_decision_insert() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_legal_hold_snapshot_has_decision() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_retention_classification_has_classes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_retention_classification_authority() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_row_mutation() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_truncate() FROM PUBLIC;
)),
    authority_verified_by_account_id uuid NULL
        CHECK (authority_verified_by_account_id IS NULL OR authority_verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    authority_verified_at_utc timestamptz NULL,
    CONSTRAINT uq_organization_legal_hold_decision_version UNIQUE (hold_id, case_version),
    CONSTRAINT ck_organization_legal_hold_transition_shape CHECK (
        (case_version = 1 AND from_state = 1 AND to_state = 1
            AND approver_account_id IS NULL
            AND authority_code IS NULL AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL AND authority_verified_at_utc IS NULL)
        OR
        (case_version > 1 AND (
            (from_state = 1 AND to_state IN (2, 4))
            OR (from_state = 2 AND to_state = 3)
            OR (from_state = 3 AND to_state = 5)
        ))
    ),
    CONSTRAINT ck_organization_legal_hold_authority_evidence_all_or_none CHECK (
        (authority_code IS NULL AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL AND authority_verified_at_utc IS NULL)
        OR
        (btrim(authority_code) <> '' AND btrim(authority_decision_reference) <> ''
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL)
    ),
    CONSTRAINT ck_organization_legal_hold_transition_authority CHECK (
        (to_state IN (2, 4, 5)
            AND approver_account_id IS NOT NULL
            AND authority_code IS NOT NULL
            AND authority_decision_reference IS NOT NULL
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL
            AND evidence_reference = authority_decision_reference)
        OR
        (to_state IN (1, 3)
            AND approver_account_id IS NULL
            AND authority_code IS NULL
            AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL
            AND authority_verified_at_utc IS NULL)
    )
);

COMMENT ON TABLE organization.legal_hold_decisions IS
  'Append-only Legal Hold transition ledger. Authority fields contain verified evidence references and SHA-256 digest; this table does not establish legal competence.';

CREATE INDEX ix_organization_legal_hold_decisions_timeline
    ON organization.legal_hold_decisions (hold_id, case_version, decision_id);

CREATE FUNCTION organization.guard_legal_hold_case_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
BEGIN
    IF NEW.hold_id IS DISTINCT FROM OLD.hold_id
       OR NEW.resource_kind IS DISTINCT FROM OLD.resource_kind
       OR NEW.resource_id IS DISTINCT FROM OLD.resource_id
       OR NEW.requested_by_account_id IS DISTINCT FROM OLD.requested_by_account_id
       OR NEW.reason IS DISTINCT FROM OLD.reason
       OR NEW.request_evidence_reference IS DISTINCT FROM OLD.request_evidence_reference
       OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
       OR NEW.requested_at_utc IS DISTINCT FROM OLD.requested_at_utc THEN
        RAISE EXCEPTION 'Legal Hold case request identity and evidence are immutable'
            USING ERRCODE = '55000';
    END IF;

    IF NEW.case_version <> OLD.case_version + 1 THEN
        RAISE EXCEPTION 'Legal Hold case version must increment by exactly one'
            USING ERRCODE = '23514';
    END IF;

    IF NOT (
        (OLD.state = 1 AND NEW.state IN (2, 4))
        OR (OLD.state = 2 AND NEW.state = 3)
        OR (OLD.state = 3 AND NEW.state = 5)
    ) THEN
        RAISE EXCEPTION 'Illegal Legal Hold state transition: % -> %', OLD.state, NEW.state
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE FUNCTION organization.guard_legal_hold_decision_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_requester uuid;
    v_previous_state smallint;
BEGIN
    SELECT requested_by_account_id
      INTO v_requester
      FROM organization.legal_hold_cases
     WHERE hold_id = NEW.hold_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Legal Hold case % does not exist', NEW.hold_id
            USING ERRCODE = '23503';
    END IF;

    IF NEW.case_version = 1 THEN
        IF NEW.actor_account_id <> v_requester
           OR NEW.from_state <> 1 OR NEW.to_state <> 1 THEN
            RAISE EXCEPTION 'Initial Legal Hold decision must be the requester Pending -> Pending record'
                USING ERRCODE = '23514';
        END IF;
    ELSE
        SELECT to_state
          INTO v_previous_state
          FROM organization.legal_hold_decisions
         WHERE hold_id = NEW.hold_id
           AND case_version = NEW.case_version - 1;
        IF NOT FOUND OR v_previous_state <> NEW.from_state THEN
            RAISE EXCEPTION 'Legal Hold decision must continue the immediately preceding case version'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    IF NEW.to_state IN (2, 4, 5) THEN
        IF NEW.actor_account_id = v_requester
           OR NEW.approver_account_id = v_requester
           OR NEW.actor_account_id = NEW.approver_account_id
           OR NEW.authority_verified_by_account_id = v_requester
           OR NEW.authority_verified_by_account_id = NEW.actor_account_id
           OR NEW.authority_verified_by_account_id = NEW.approver_account_id THEN
            RAISE EXCEPTION 'Legal Hold requester, decision maker and evidence verifier must be distinct'
                USING ERRCODE = '23514';
        END IF;
    END IF;
    RETURN NEW;
END;
$function$;

CREATE FUNCTION organization.assert_legal_hold_snapshot_has_decision()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_hold_id uuid;
    v_state smallint;
    v_version bigint;
    v_decision_state smallint;
BEGIN
    v_hold_id := NEW.hold_id;
    SELECT state, case_version
      INTO v_state, v_version
      FROM organization.legal_hold_cases
     WHERE hold_id = v_hold_id;
    IF NOT FOUND THEN
        RETURN NULL;
    END IF;

    SELECT to_state
      INTO v_decision_state
      FROM organization.legal_hold_decisions
     WHERE hold_id = v_hold_id
       AND case_version = v_version;
    IF NOT FOUND OR v_decision_state <> v_state THEN
        RAISE EXCEPTION 'Legal Hold case % version % has no matching immutable decision', v_hold_id, v_version
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$function$;

CREATE TRIGGER tr_organization_legal_hold_case_update
BEFORE UPDATE ON organization.legal_hold_cases
FOR EACH ROW EXECUTE FUNCTION organization.guard_legal_hold_case_update();

CREATE TRIGGER tr_organization_legal_hold_case_delete
BEFORE DELETE ON organization.legal_hold_cases
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();

CREATE TRIGGER tr_organization_legal_hold_decision_insert
BEFORE INSERT ON organization.legal_hold_decisions
FOR EACH ROW EXECUTE FUNCTION organization.guard_legal_hold_decision_insert();

CREATE CONSTRAINT TRIGGER ct_organization_legal_hold_snapshot_decision
AFTER INSERT OR UPDATE ON organization.legal_hold_cases
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION organization.assert_legal_hold_snapshot_has_decision();

-- ---------------------------------------------------------------------------
-- 3. Idempotency and authoritative coverage evidence
-- ---------------------------------------------------------------------------

CREATE TABLE organization.legal_hold_idempotency (
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    idempotency_key text NOT NULL CHECK (btrim(idempotency_key) <> ''),
    command_fingerprint_sha256 char(64) NOT NULL CHECK (command_fingerprint_sha256 ~ '^[0-9a-f]{64}$'),
    result_id uuid NOT NULL CHECK (result_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    recorded_at_utc timestamptz NOT NULL,
    PRIMARY KEY (resource_kind, resource_id, idempotency_key)
);

COMMENT ON TABLE organization.legal_hold_idempotency IS
  'Immutable resource-scoped command fingerprint/result records. Replays with changed payload must be rejected by the application.';

CREATE TABLE organization.legal_hold_coverage_evidence (
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    coverage_version bigint NOT NULL CHECK (coverage_version > 0),
    verified_surfaces integer NOT NULL CHECK (verified_surfaces BETWEEN 0 AND 127),
    policy_version text NOT NULL CHECK (btrim(policy_version) <> ''),
    verified_at_utc timestamptz NOT NULL,
    PRIMARY KEY (resource_kind, resource_id, coverage_version)
);

COMMENT ON TABLE organization.legal_hold_coverage_evidence IS
  'Append-only per-resource evidence for the seven Legal Hold surfaces. Clear is authoritative only when the latest evidence proves all 127 bits.';

CREATE INDEX ix_organization_legal_hold_coverage_latest
    ON organization.legal_hold_coverage_evidence
       (resource_kind, resource_id, coverage_version DESC);

-- ---------------------------------------------------------------------------
-- 4. Versioned retention schedule, classification and trusted trigger evidence
-- ---------------------------------------------------------------------------

CREATE TABLE organization.retention_schedules (
    schedule_id uuid PRIMARY KEY,
    schedule_code text NOT NULL CHECK (btrim(schedule_code) <> ''),
    schedule_version text NOT NULL CHECK (btrim(schedule_version) <> ''),
    authority_status text NOT NULL CHECK (authority_status IN ('INTERNAL_BASELINE', 'AUTHORITY_APPROVED')),
    approval_reference text NOT NULL CHECK (btrim(approval_reference) <> ''),
    approved_by_reference text NOT NULL CHECK (btrim(approved_by_reference) <> ''),
    approved_at_utc timestamptz NOT NULL,
    legal_classification_confirmed boolean NOT NULL DEFAULT false,
    authority_code text NULL,
    authority_decision_reference text NULL,
    authority_evidence_sha256 char(64) NULL
        CHECK (authority_evidence_sha256 IS NULL OR authority_evidence_sha256 ~ '^[0-9a-f]{64}$'),
    authority_verified_by_account_id uuid NULL
        CHECK (authority_verified_by_account_id IS NULL OR authority_verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    authority_verified_at_utc timestamptz NULL,
    CONSTRAINT uq_organization_retention_schedule_version UNIQUE (schedule_code, schedule_version),
    CONSTRAINT uq_organization_retention_schedule_id_version UNIQUE (schedule_id, schedule_version),
    CONSTRAINT ck_organization_retention_schedule_authority CHECK (
        (authority_status = 'INTERNAL_BASELINE'
            AND legal_classification_confirmed = false
            AND authority_code IS NULL
            AND authority_decision_reference IS NULL
            AND authority_evidence_sha256 IS NULL
            AND authority_verified_by_account_id IS NULL
            AND authority_verified_at_utc IS NULL)
        OR
        (authority_status = 'AUTHORITY_APPROVED'
            AND legal_classification_confirmed = true
            AND authority_code IS NOT NULL AND btrim(authority_code) <> ''
            AND authority_decision_reference IS NOT NULL AND btrim(authority_decision_reference) <> ''
            AND authority_evidence_sha256 IS NOT NULL
            AND authority_verified_by_account_id IS NOT NULL
            AND authority_verified_at_utc IS NOT NULL)
    )
);

COMMENT ON TABLE organization.retention_schedules IS
  'Append-only versioned schedule metadata. No legal schedule, jurisdiction or retention duration is seeded by Migration 0018. INTERNAL_BASELINE is not legal authority.';

CREATE TABLE organization.retention_schedule_rules (
    schedule_id uuid NOT NULL
        REFERENCES organization.retention_schedules(schedule_id) ON DELETE RESTRICT,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    trigger_kind text NOT NULL CHECK (trigger_kind IN (
        'FINANCIAL_YEAR_END',
        'SENSITIVE_CHANGE',
        'RECORD_CREATED_OR_APPROVED_CLOSED',
        'AUTHORITY_RELEASE'
    )),
    retention_period_years integer NULL CHECK (retention_period_years IS NULL OR retention_period_years > 0),
    PRIMARY KEY (schedule_id, record_class),
    CONSTRAINT ck_organization_retention_rule_class_trigger CHECK (
        (record_class = 1 AND trigger_kind = 'FINANCIAL_YEAR_END' AND retention_period_years IS NOT NULL)
        OR (record_class = 2 AND trigger_kind = 'SENSITIVE_CHANGE' AND retention_period_years IS NOT NULL)
        OR (record_class = 3 AND trigger_kind = 'RECORD_CREATED_OR_APPROVED_CLOSED' AND retention_period_years IS NOT NULL)
        OR (record_class = 4 AND trigger_kind = 'AUTHORITY_RELEASE' AND retention_period_years IS NULL)
    )
);

COMMENT ON TABLE organization.retention_schedule_rules IS
  'Version-bound rules: 1=commercial/financial, 2=sensitive ownership/permission change, 3=technical security log, 4=judicial/audit/Legal Hold evidence. No duration is seeded.';

CREATE TABLE organization.retention_classification_evidence (
    classification_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    classification_version bigint NOT NULL CHECK (classification_version > 0),
    schedule_id uuid NOT NULL,
    schedule_version text NOT NULL CHECK (btrim(schedule_version) <> ''),
    approval_reference text NOT NULL CHECK (btrim(approval_reference) <> ''),
    approved_by_reference text NOT NULL CHECK (btrim(approved_by_reference) <> ''),
    approved_at_utc timestamptz NOT NULL,
    legal_classification_confirmed boolean NOT NULL,
    CONSTRAINT uq_organization_retention_classification_version
        UNIQUE (resource_kind, resource_id, classification_version),
    CONSTRAINT uq_organization_retention_classification_resource
        UNIQUE (classification_evidence_id, resource_kind, resource_id),
    CONSTRAINT uq_organization_retention_classification_schedule_resource
        UNIQUE (classification_evidence_id, schedule_id, resource_kind, resource_id),
    CONSTRAINT fk_organization_retention_classification_schedule
        FOREIGN KEY (schedule_id, schedule_version)
        REFERENCES organization.retention_schedules(schedule_id, schedule_version)
        ON DELETE RESTRICT
);

CREATE FUNCTION organization.guard_retention_classification_authority()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_authority_status text;
BEGIN
    SELECT authority_status
      INTO v_authority_status
      FROM organization.retention_schedules
     WHERE schedule_id = NEW.schedule_id
       AND schedule_version = NEW.schedule_version;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Retention schedule version is not available'
            USING ERRCODE = '23503';
    END IF;
    IF NEW.legal_classification_confirmed AND v_authority_status <> 'AUTHORITY_APPROVED' THEN
        RAISE EXCEPTION 'Legal classification requires an authority-approved schedule version'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE TRIGGER tr_organization_retention_classification_authority
BEFORE INSERT ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.guard_retention_classification_authority();

CREATE INDEX ix_organization_retention_classification_resource
    ON organization.retention_classification_evidence
       (resource_kind, resource_id, classification_version DESC);

CREATE TABLE organization.retention_classification_classes (
    classification_evidence_id uuid NOT NULL,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    schedule_id uuid NOT NULL,
    record_class smallint NOT NULL CHECK (record_class BETWEEN 1 AND 4),
    PRIMARY KEY (classification_evidence_id, record_class),
    FOREIGN KEY (classification_evidence_id, schedule_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, schedule_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    FOREIGN KEY (schedule_id, record_class)
        REFERENCES organization.retention_schedule_rules(schedule_id, record_class)
        ON DELETE RESTRICT
);

COMMENT ON TABLE organization.retention_classification_classes IS
  'Explicit classified record classes. Class 0 (Unclassified) is represented by absence of approved classification evidence, never by a persisted rule.';

CREATE FUNCTION organization.assert_retention_classification_has_classes()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
DECLARE
    v_evidence_id uuid;
BEGIN
    v_evidence_id := NEW.classification_evidence_id;
    IF NOT EXISTS (
        SELECT 1
          FROM organization.retention_classification_classes c
         WHERE c.classification_evidence_id = v_evidence_id
    ) THEN
        RAISE EXCEPTION 'Retention classification evidence % requires at least one class row', v_evidence_id
            USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$function$;

CREATE CONSTRAINT TRIGGER ct_organization_retention_classification_requires_classes
AFTER INSERT ON organization.retention_classification_evidence
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION organization.assert_retention_classification_has_classes();

CREATE TABLE organization.retention_trigger_evidence (
    trigger_evidence_id uuid PRIMARY KEY,
    resource_kind smallint NOT NULL CHECK (resource_kind BETWEEN 1 AND 9),
    resource_id uuid NOT NULL CHECK (resource_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    trigger_version bigint NOT NULL CHECK (trigger_version > 0),
    classification_evidence_id uuid NULL,
    financial_year_end_utc timestamptz NULL,
    sensitive_change_recorded_at_utc timestamptz NULL,
    record_created_at_utc timestamptz NULL,
    approved_event_closed_at_utc timestamptz NULL,
    is_linked_to_commercial_financial_evidence boolean NOT NULL DEFAULT false,
    source_module_code text NOT NULL CHECK (source_module_code ~ '^[a-z][a-z0-9]*(\.[a-z][a-z0-9]*)+$'),
    source_record_reference text NOT NULL CHECK (btrim(source_record_reference) <> ''),
    source_evidence_sha256 char(64) NOT NULL CHECK (source_evidence_sha256 ~ '^[0-9a-f]{64}$'),
    verified_by_account_id uuid NOT NULL CHECK (verified_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    verified_at_utc timestamptz NOT NULL,
    CONSTRAINT uq_organization_retention_trigger_version
        UNIQUE (resource_kind, resource_id, trigger_version),
    CONSTRAINT fk_organization_retention_trigger_classification_resource
        FOREIGN KEY (classification_evidence_id, resource_kind, resource_id)
        REFERENCES organization.retention_classification_evidence
            (classification_evidence_id, resource_kind, resource_id)
        ON DELETE RESTRICT,
    CONSTRAINT ck_organization_retention_trigger_anchor
        CHECK (
            financial_year_end_utc IS NOT NULL
            OR sensitive_change_recorded_at_utc IS NOT NULL
            OR record_created_at_utc IS NOT NULL
            OR approved_event_closed_at_utc IS NOT NULL
        )
);

CREATE INDEX ix_organization_retention_trigger_resource
    ON organization.retention_trigger_evidence
       (resource_kind, resource_id, trigger_version DESC);

COMMENT ON TABLE organization.retention_trigger_evidence IS
  'Append-only trusted timestamp anchors bound to an exact resource and optional classification evidence. Source digest/verifier attribution is required; client timestamps are not trusted by this schema.';

-- ---------------------------------------------------------------------------
-- 5. Append-only and lifecycle enforcement
-- ---------------------------------------------------------------------------



CREATE TRIGGER tr_organization_history_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_no_truncate
BEFORE TRUNCATE ON organization.relationship_history
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_history_changes_immutable
BEFORE UPDATE OR DELETE ON organization.relationship_history_changes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_history_changes_no_truncate
BEFORE TRUNCATE ON organization.relationship_history_changes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_decisions_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_decisions
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_decisions_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_decisions
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_idempotency_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_idempotency
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_idempotency_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_idempotency
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_coverage_immutable
BEFORE UPDATE OR DELETE ON organization.legal_hold_coverage_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_legal_hold_coverage_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_coverage_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_legal_hold_cases_no_truncate
BEFORE TRUNCATE ON organization.legal_hold_cases
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_schedule_rules_immutable
BEFORE UPDATE OR DELETE ON organization.retention_schedule_rules
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_schedule_rules_no_truncate
BEFORE TRUNCATE ON organization.retention_schedule_rules
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classification_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classification_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_classes_immutable
BEFORE UPDATE OR DELETE ON organization.retention_classification_classes
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_classes_no_truncate
BEFORE TRUNCATE ON organization.retention_classification_classes
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_retention_trigger_immutable
BEFORE UPDATE OR DELETE ON organization.retention_trigger_evidence
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();
CREATE TRIGGER tr_organization_retention_trigger_no_truncate
BEFORE TRUNCATE ON organization.retention_trigger_evidence
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

-- Trigger functions are invoked only by the schema-owned triggers. Do not expose
-- direct function execution to PUBLIC. No schema/table grants are created here.
REVOKE ALL ON FUNCTION organization.assert_relationship_history_has_changes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_case_update() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_legal_hold_decision_insert() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_legal_hold_snapshot_has_decision() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.assert_retention_classification_has_classes() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.guard_retention_classification_authority() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_row_mutation() FROM PUBLIC;
REVOKE ALL ON FUNCTION organization.reject_immutable_truncate() FROM PUBLIC;
