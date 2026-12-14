-- TEST ONLY. Harness must verify pg_database comment contains MDGSM_DISPOSABLE_TEST_DB before execution.
CREATE SCHEMA IF NOT EXISTS organization;
CREATE TABLE IF NOT EXISTS organization.__scope_fixture_version(singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),fixture_version int NOT NULL CHECK(fixture_version>0));
INSERT INTO organization.__scope_fixture_version(singleton,fixture_version) VALUES(true,1) ON CONFLICT(singleton) DO NOTHING;
CREATE TABLE IF NOT EXISTS organization.branches(
 branch_id uuid PRIMARY KEY,branch_code text COLLATE "C" NOT NULL UNIQUE,display_name text NOT NULL,
 lifecycle_state text NOT NULL CHECK(lifecycle_state IN('ACTIVE','INACTIVE','ARCHIVED')),
 row_version bigint NOT NULL DEFAULT 1 CHECK(row_version>0),created_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
 created_by_account_id uuid NOT NULL,updated_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),updated_by_account_id uuid NOT NULL,
 CHECK(length(btrim(branch_code))>0),CHECK(branch_code=normalize(branch_code,NFC)),CHECK(branch_code !~ '[[:space:][:cntrl:]]'),CHECK(length(btrim(display_name))>0));
CREATE UNIQUE INDEX IF NOT EXISTS ux_org_branches_one_active_r1 ON organization.branches((true)) WHERE lifecycle_state='ACTIVE';
CREATE TABLE IF NOT EXISTS organization.warehouses(
 warehouse_id uuid PRIMARY KEY,branch_id uuid NOT NULL REFERENCES organization.branches(branch_id) ON DELETE RESTRICT,
 warehouse_code text COLLATE "C" NOT NULL,display_name text NOT NULL,lifecycle_state text NOT NULL CHECK(lifecycle_state IN('ACTIVE','INACTIVE','ARCHIVED')),
 row_version bigint NOT NULL DEFAULT 1 CHECK(row_version>0),created_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
 created_by_account_id uuid NOT NULL,updated_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),updated_by_account_id uuid NOT NULL,
 CHECK(length(btrim(warehouse_code))>0),CHECK(warehouse_code=normalize(warehouse_code,NFC)),CHECK(warehouse_code !~ '[[:space:][:cntrl:]]'),CHECK(length(btrim(display_name))>0));
CREATE UNIQUE INDEX IF NOT EXISTS ux_org_warehouses_branch_code ON organization.warehouses(branch_id,warehouse_code);
CREATE TABLE IF NOT EXISTS organization.account_branch_assignments(
 assignment_id uuid PRIMARY KEY,account_id uuid NOT NULL,branch_id uuid NOT NULL REFERENCES organization.branches(branch_id) ON DELETE RESTRICT,
 lifecycle_state text NOT NULL CHECK(lifecycle_state IN('ACTIVE','REVOKED')),assigned_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
 assigned_by_account_id uuid NOT NULL,assignment_reason text NOT NULL CHECK(length(btrim(assignment_reason))>0),
 revoked_at_utc timestamptz NULL,revoked_by_account_id uuid NULL,revocation_reason text NULL,
 row_version bigint NOT NULL DEFAULT 1 CHECK(row_version>0),correlation_id uuid NOT NULL,
 CHECK((lifecycle_state='ACTIVE' AND revoked_at_utc IS NULL AND revoked_by_account_id IS NULL AND revocation_reason IS NULL)
 OR (lifecycle_state='REVOKED' AND revoked_at_utc IS NOT NULL AND revoked_by_account_id IS NOT NULL AND length(btrim(revocation_reason))>0)));
CREATE UNIQUE INDEX IF NOT EXISTS ux_org_branch_assignment_one_active ON organization.account_branch_assignments(account_id,branch_id) WHERE lifecycle_state='ACTIVE';
CREATE INDEX IF NOT EXISTS ix_org_branch_assignment_account_active ON organization.account_branch_assignments(account_id,branch_id) WHERE lifecycle_state='ACTIVE' AND revoked_at_utc IS NULL;
CREATE TABLE IF NOT EXISTS organization.account_warehouse_assignments(
 assignment_id uuid PRIMARY KEY,account_id uuid NOT NULL,warehouse_id uuid NOT NULL REFERENCES organization.warehouses(warehouse_id) ON DELETE RESTRICT,
 lifecycle_state text NOT NULL CHECK(lifecycle_state IN('ACTIVE','REVOKED')),assigned_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
 assigned_by_account_id uuid NOT NULL,assignment_reason text NOT NULL CHECK(length(btrim(assignment_reason))>0),
 revoked_at_utc timestamptz NULL,revoked_by_account_id uuid NULL,revocation_reason text NULL,
 row_version bigint NOT NULL DEFAULT 1 CHECK(row_version>0),correlation_id uuid NOT NULL,
 CHECK((lifecycle_state='ACTIVE' AND revoked_at_utc IS NULL AND revoked_by_account_id IS NULL AND revocation_reason IS NULL)
 OR (lifecycle_state='REVOKED' AND revoked_at_utc IS NOT NULL AND revoked_by_account_id IS NOT NULL AND length(btrim(revocation_reason))>0)));
CREATE UNIQUE INDEX IF NOT EXISTS ux_org_warehouse_assignment_one_active ON organization.account_warehouse_assignments(account_id,warehouse_id) WHERE lifecycle_state='ACTIVE';
CREATE INDEX IF NOT EXISTS ix_org_warehouse_assignment_account_active ON organization.account_warehouse_assignments(account_id,warehouse_id) WHERE lifecycle_state='ACTIVE' AND revoked_at_utc IS NULL;
CREATE OR REPLACE FUNCTION organization.reject_core_resource_physical_delete() RETURNS trigger LANGUAGE plpgsql AS $f$
BEGIN RAISE EXCEPTION 'Organization core rows are not physically deletable.' USING ERRCODE='55000'; RETURN OLD; END;$f$;
DROP TRIGGER IF EXISTS tr_org_branches_no_delete ON organization.branches;
CREATE TRIGGER tr_org_branches_no_delete BEFORE DELETE ON organization.branches FOR EACH ROW EXECUTE FUNCTION organization.reject_core_resource_physical_delete();
DROP TRIGGER IF EXISTS tr_org_warehouses_no_delete ON organization.warehouses;
CREATE TRIGGER tr_org_warehouses_no_delete BEFORE DELETE ON organization.warehouses FOR EACH ROW EXECUTE FUNCTION organization.reject_core_resource_physical_delete();
DROP TRIGGER IF EXISTS tr_org_branch_assignments_no_delete ON organization.account_branch_assignments;
CREATE TRIGGER tr_org_branch_assignments_no_delete BEFORE DELETE ON organization.account_branch_assignments FOR EACH ROW EXECUTE FUNCTION organization.reject_core_resource_physical_delete();
DROP TRIGGER IF EXISTS tr_org_warehouse_assignments_no_delete ON organization.account_warehouse_assignments;
CREATE TRIGGER tr_org_warehouse_assignments_no_delete BEFORE DELETE ON organization.account_warehouse_assignments FOR EACH ROW EXECUTE FUNCTION organization.reject_core_resource_physical_delete();
