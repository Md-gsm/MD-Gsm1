-- Organization Migration 0019
-- Product Owner authorization: 2026-12-15.
-- Bounded first-run resource/persistence scope: Branch, Warehouse and explicit
-- Account-to-Branch / Account-to-Warehouse current-state assignments only.
-- Organization roots/units are added separately by 0020; relationship history,
-- Legal Hold and Retention remain owned by 0018. Account UUIDs are opaque;
-- this migration creates no IdentityAccess FK, LOGIN, role, grant or credential.

CREATE TABLE organization.branches (
    branch_id uuid PRIMARY KEY,
    organization_id uuid NOT NULL,
    branch_code text COLLATE "C" NOT NULL,
    branch_name text NOT NULL,
    lifecycle_state text NOT NULL DEFAULT 'ACTIVE',
    row_version bigint NOT NULL DEFAULT 1,
    created_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    created_by_account_id uuid NOT NULL,
    updated_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    updated_by_account_id uuid NOT NULL,

    CONSTRAINT ck_organization_branches_id
        CHECK (branch_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_organization_branches_org
        CHECK (organization_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_organization_branches_code
        CHECK (branch_code <> '' AND btrim(branch_code) = branch_code),
    CONSTRAINT ck_organization_branches_name
        CHECK (btrim(branch_name) <> ''),
    CONSTRAINT ck_organization_branches_state
        CHECK (lifecycle_state IN ('ACTIVE', 'INACTIVE', 'ARCHIVED')),
    CONSTRAINT ck_organization_branches_version
        CHECK (row_version > 0),
    CONSTRAINT ck_organization_branches_actor
        CHECK (created_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid
           AND updated_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT uq_organization_branches_code
        UNIQUE (organization_id, branch_code),
    CONSTRAINT uq_organization_branches_id_org
        UNIQUE (branch_id, organization_id)
);

CREATE INDEX ix_organization_branches_org_state
    ON organization.branches (organization_id, lifecycle_state, branch_code);

-- R1 is a single-branch product: historical inactive/archived branches may be
-- retained, but at most one branch per Organization may be ACTIVE at any time.
CREATE UNIQUE INDEX ux_organization_branches_one_active_per_org
    ON organization.branches (organization_id)
    WHERE lifecycle_state = 'ACTIVE';

CREATE TABLE organization.warehouses (
    warehouse_id uuid PRIMARY KEY,
    organization_id uuid NOT NULL,
    branch_id uuid NOT NULL,
    warehouse_code text COLLATE "C" NOT NULL,
    warehouse_name text NOT NULL,
    lifecycle_state text NOT NULL DEFAULT 'ACTIVE',
    row_version bigint NOT NULL DEFAULT 1,
    created_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    created_by_account_id uuid NOT NULL,
    updated_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    updated_by_account_id uuid NOT NULL,

    CONSTRAINT ck_organization_warehouses_id
        CHECK (warehouse_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_organization_warehouses_org
        CHECK (organization_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_organization_warehouses_branch
        CHECK (branch_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_organization_warehouses_code
        CHECK (warehouse_code <> '' AND btrim(warehouse_code) = warehouse_code),
    CONSTRAINT ck_organization_warehouses_name
        CHECK (btrim(warehouse_name) <> ''),
    CONSTRAINT ck_organization_warehouses_state
        CHECK (lifecycle_state IN ('ACTIVE', 'INACTIVE', 'ARCHIVED')),
    CONSTRAINT ck_organization_warehouses_version
        CHECK (row_version > 0),
    CONSTRAINT ck_organization_warehouses_actor
        CHECK (created_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid
           AND updated_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT uq_organization_warehouses_code
        UNIQUE (organization_id, warehouse_code),
    CONSTRAINT uq_organization_warehouses_id_org
        UNIQUE (warehouse_id, organization_id),
    CONSTRAINT fk_organization_warehouses_branch_org
        FOREIGN KEY (branch_id, organization_id)
        REFERENCES organization.branches (branch_id, organization_id)
        ON DELETE RESTRICT
);

CREATE INDEX ix_organization_warehouses_branch_state
    ON organization.warehouses (branch_id, lifecycle_state, warehouse_code);

CREATE TABLE organization.account_branch_assignments (
    assignment_id uuid PRIMARY KEY,
    account_id uuid NOT NULL,
    branch_id uuid NOT NULL,
    lifecycle_state text NOT NULL DEFAULT 'ACTIVE',
    row_version bigint NOT NULL DEFAULT 1,
    assigned_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    assigned_by_account_id uuid NOT NULL,
    assignment_reason text NOT NULL,
    correlation_id uuid NOT NULL,
    revoked_at_utc timestamptz NULL,
    revoked_by_account_id uuid NULL,
    revocation_reason text NULL,

    CONSTRAINT ck_organization_branch_assignments_id
        CHECK (assignment_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_organization_branch_assignments_account
        CHECK (account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_organization_branch_assignments_actor
        CHECK (assigned_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_organization_branch_assignments_reason
        CHECK (btrim(assignment_reason) <> ''),
    CONSTRAINT ck_organization_branch_assignments_correlation
        CHECK (correlation_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_organization_branch_assignments_revoked_actor
        CHECK (revoked_by_account_id IS NULL
            OR revoked_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_organization_branch_assignments_state
        CHECK (
            (lifecycle_state = 'ACTIVE'
                AND revoked_at_utc IS NULL
                AND revoked_by_account_id IS NULL
                AND revocation_reason IS NULL)
            OR
            (lifecycle_state = 'REVOKED'
                AND revoked_at_utc IS NOT NULL
                AND revoked_at_utc >= assigned_at_utc
                AND revoked_by_account_id IS NOT NULL
                AND revocation_reason IS NOT NULL
                AND btrim(revocation_reason) <> '')
        ),
    CONSTRAINT ck_organization_branch_assignments_version
        CHECK (row_version > 0),
    CONSTRAINT uq_organization_branch_assignment_receipt
        UNIQUE (assignment_id, account_id, branch_id),
    CONSTRAINT fk_organization_branch_assignments_branch
        FOREIGN KEY (branch_id)
        REFERENCES organization.branches (branch_id)
        ON DELETE RESTRICT
);

CREATE UNIQUE INDEX ux_organization_branch_assignments_active
    ON organization.account_branch_assignments (account_id, branch_id)
    WHERE lifecycle_state = 'ACTIVE' AND revoked_at_utc IS NULL;

CREATE INDEX ix_organization_branch_assignments_branch_actor
    ON organization.account_branch_assignments (branch_id, account_id, lifecycle_state);

CREATE TABLE organization.account_warehouse_assignments (
    assignment_id uuid PRIMARY KEY,
    account_id uuid NOT NULL,
    warehouse_id uuid NOT NULL,
    lifecycle_state text NOT NULL DEFAULT 'ACTIVE',
    row_version bigint NOT NULL DEFAULT 1,
    assigned_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    assigned_by_account_id uuid NOT NULL,
    assignment_reason text NOT NULL,
    correlation_id uuid NOT NULL,
    revoked_at_utc timestamptz NULL,
    revoked_by_account_id uuid NULL,
    revocation_reason text NULL,

    CONSTRAINT ck_organization_warehouse_assignments_id
        CHECK (assignment_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_organization_warehouse_assignments_account
        CHECK (account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_organization_warehouse_assignments_actor
        CHECK (assigned_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_organization_warehouse_assignments_reason
        CHECK (btrim(assignment_reason) <> ''),
    CONSTRAINT ck_organization_warehouse_assignments_correlation
        CHECK (correlation_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_organization_warehouse_assignments_revoked_actor
        CHECK (revoked_by_account_id IS NULL
            OR revoked_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_organization_warehouse_assignments_state
        CHECK (
            (lifecycle_state = 'ACTIVE'
                AND revoked_at_utc IS NULL
                AND revoked_by_account_id IS NULL
                AND revocation_reason IS NULL)
            OR
            (lifecycle_state = 'REVOKED'
                AND revoked_at_utc IS NOT NULL
                AND revoked_at_utc >= assigned_at_utc
                AND revoked_by_account_id IS NOT NULL
                AND revocation_reason IS NOT NULL
                AND btrim(revocation_reason) <> '')
        ),
    CONSTRAINT ck_organization_warehouse_assignments_version
        CHECK (row_version > 0),
    CONSTRAINT uq_organization_warehouse_assignment_receipt
        UNIQUE (assignment_id, account_id, warehouse_id),
    CONSTRAINT fk_organization_warehouse_assignments_warehouse
        FOREIGN KEY (warehouse_id)
        REFERENCES organization.warehouses (warehouse_id)
        ON DELETE RESTRICT
);

CREATE UNIQUE INDEX ux_organization_warehouse_assignments_active
    ON organization.account_warehouse_assignments (account_id, warehouse_id)
    WHERE lifecycle_state = 'ACTIVE' AND revoked_at_utc IS NULL;

CREATE INDEX ix_organization_warehouse_assignments_warehouse_actor
    ON organization.account_warehouse_assignments (warehouse_id, account_id, lifecycle_state);

CREATE FUNCTION organization.guard_account_branch_assignment_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
BEGIN
    IF NEW.assignment_id IS DISTINCT FROM OLD.assignment_id
       OR NEW.account_id IS DISTINCT FROM OLD.account_id
       OR NEW.branch_id IS DISTINCT FROM OLD.branch_id
       OR NEW.assigned_at_utc IS DISTINCT FROM OLD.assigned_at_utc
       OR NEW.assigned_by_account_id IS DISTINCT FROM OLD.assigned_by_account_id
       OR NEW.assignment_reason IS DISTINCT FROM OLD.assignment_reason
       OR NEW.correlation_id IS DISTINCT FROM OLD.correlation_id THEN
        RAISE EXCEPTION 'Account-to-Branch assignment identity is immutable'
            USING ERRCODE = '55000';
    END IF;
    IF OLD.lifecycle_state <> 'ACTIVE'
       OR NEW.lifecycle_state <> 'REVOKED'
       OR NEW.row_version <> OLD.row_version + 1
       OR NEW.revoked_at_utc IS NULL
       OR NEW.revoked_by_account_id IS NULL
       OR NEW.revocation_reason IS NULL
       OR btrim(NEW.revocation_reason) = '' THEN
        RAISE EXCEPTION 'An active Account-to-Branch assignment can only be revoked with one version increment'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE FUNCTION organization.guard_account_warehouse_assignment_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, organization
AS $function$
BEGIN
    IF NEW.assignment_id IS DISTINCT FROM OLD.assignment_id
       OR NEW.account_id IS DISTINCT FROM OLD.account_id
       OR NEW.warehouse_id IS DISTINCT FROM OLD.warehouse_id
       OR NEW.assigned_at_utc IS DISTINCT FROM OLD.assigned_at_utc
       OR NEW.assigned_by_account_id IS DISTINCT FROM OLD.assigned_by_account_id
       OR NEW.assignment_reason IS DISTINCT FROM OLD.assignment_reason
       OR NEW.correlation_id IS DISTINCT FROM OLD.correlation_id THEN
        RAISE EXCEPTION 'Account-to-Warehouse assignment identity is immutable'
            USING ERRCODE = '55000';
    END IF;
    IF OLD.lifecycle_state <> 'ACTIVE'
       OR NEW.lifecycle_state <> 'REVOKED'
       OR NEW.row_version <> OLD.row_version + 1
       OR NEW.revoked_at_utc IS NULL
       OR NEW.revoked_by_account_id IS NULL
       OR NEW.revocation_reason IS NULL
       OR btrim(NEW.revocation_reason) = '' THEN
        RAISE EXCEPTION 'An active Account-to-Warehouse assignment can only be revoked with one version increment'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;

CREATE TRIGGER tr_organization_branch_assignments_guard_update
BEFORE UPDATE ON organization.account_branch_assignments
FOR EACH ROW EXECUTE FUNCTION organization.guard_account_branch_assignment_update();

CREATE TRIGGER tr_organization_warehouse_assignments_guard_update
BEFORE UPDATE ON organization.account_warehouse_assignments
FOR EACH ROW EXECUTE FUNCTION organization.guard_account_warehouse_assignment_update();

CREATE TRIGGER tr_organization_branches_no_delete
BEFORE DELETE ON organization.branches
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();

CREATE TRIGGER tr_organization_branches_no_truncate
BEFORE TRUNCATE ON organization.branches
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_warehouses_no_delete
BEFORE DELETE ON organization.warehouses
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();

CREATE TRIGGER tr_organization_warehouses_no_truncate
BEFORE TRUNCATE ON organization.warehouses
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_branch_assignments_no_delete
BEFORE DELETE ON organization.account_branch_assignments
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();

CREATE TRIGGER tr_organization_branch_assignments_no_truncate
BEFORE TRUNCATE ON organization.account_branch_assignments
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_warehouse_assignments_no_delete
BEFORE DELETE ON organization.account_warehouse_assignments
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();

CREATE TRIGGER tr_organization_warehouse_assignments_no_truncate
BEFORE TRUNCATE ON organization.account_warehouse_assignments
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

COMMENT ON TABLE organization.branches IS
    'Organization-owned Branch masters. BranchId is stable; physical deletion is prohibited. Initial Wizard creates exactly one MAIN Branch.';
COMMENT ON TABLE organization.warehouses IS
    'Organization-owned logical Warehouse masters. Every Warehouse is bound to one current Branch; Branch assignment does not imply Warehouse access.';
COMMENT ON TABLE organization.account_branch_assignments IS
    'Explicit current Account-to-Branch assignment. AccountId is opaque; the assignment reason and correlation are immutable, and revocation preserves actor/reason evidence. Re-grant requires a new AssignmentId.';
COMMENT ON TABLE organization.account_warehouse_assignments IS
    'Independent explicit Account-to-Warehouse assignment. Branch assignment never implies Warehouse access; reason/correlation and revocation actor/reason evidence are preserved. Re-grant requires a new AssignmentId.';

REVOKE ALL ON ALL TABLES IN SCHEMA organization FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA organization FROM PUBLIC;
