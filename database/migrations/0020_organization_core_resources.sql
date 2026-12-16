-- Organization Migration 0020
-- Product Owner authorization: 2026-12-15.
-- Bounded First-Run schema: one installation-bound Organization root and its
-- OrganizationUnit hierarchy. Employee, Employment and StorageLocation rows
-- are not created by this Wizard; no such starter records are seeded here.
-- Branch/Warehouse and account assignments are owned by Migration 0019.
-- History, Legal Hold and Retention remain owned by Migration 0018.

CREATE TABLE organization.organizations (
    organization_id uuid PRIMARY KEY,
    installation_id uuid NOT NULL UNIQUE,
    status_code text NOT NULL,
    row_version bigint NOT NULL DEFAULT 1,
    created_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    created_by_account_id uuid NOT NULL,
    updated_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    updated_by_account_id uuid NOT NULL,

    CONSTRAINT ck_organization_organizations_id
        CHECK (organization_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_organization_organizations_installation
        CHECK (installation_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_organization_organizations_status
        CHECK (btrim(status_code) <> ''),
    CONSTRAINT ck_organization_organizations_version
        CHECK (row_version > 0),
    CONSTRAINT ck_organization_organizations_actor
        CHECK (created_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid
           AND updated_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT uq_organization_organizations_id_installation
        UNIQUE (organization_id, installation_id)
);

-- This database belongs to exactly one installed shop. InstallationId
-- uniqueness alone would still allow a second root under a different id.
-- A constant-expression unique index enforces the accepted database singleton
-- at the PostgreSQL boundary, including under concurrent inserts.
CREATE UNIQUE INDEX ux_organization_singleton
    ON organization.organizations ((true));

CREATE TABLE organization.organization_units (
    organization_unit_id uuid PRIMARY KEY,
    organization_id uuid NOT NULL,
    parent_organization_unit_id uuid NULL,
    unit_code text COLLATE "C" NOT NULL,
    unit_name text NOT NULL,
    status_code text NOT NULL,
    row_version bigint NOT NULL DEFAULT 1,
    created_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    created_by_account_id uuid NOT NULL,
    updated_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
    updated_by_account_id uuid NOT NULL,

    CONSTRAINT ck_organization_units_id
        CHECK (organization_unit_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_organization_units_org
        CHECK (organization_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_organization_units_parent
        CHECK (parent_organization_unit_id IS NULL
            OR parent_organization_unit_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_organization_units_code
        CHECK (unit_code <> '' AND btrim(unit_code) = unit_code),
    CONSTRAINT ck_organization_units_name
        CHECK (btrim(unit_name) <> ''),
    CONSTRAINT ck_organization_units_status
        CHECK (btrim(status_code) <> ''),
    CONSTRAINT ck_organization_units_version
        CHECK (row_version > 0),
    CONSTRAINT ck_organization_units_actor
        CHECK (created_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid
           AND updated_by_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT uq_organization_units_code
        UNIQUE (organization_id, unit_code),
    CONSTRAINT uq_organization_units_id_org
        UNIQUE (organization_unit_id, organization_id),
    CONSTRAINT fk_organization_units_organization
        FOREIGN KEY (organization_id)
        REFERENCES organization.organizations (organization_id)
        ON DELETE RESTRICT,
    CONSTRAINT fk_organization_units_parent_same_org
        FOREIGN KEY (parent_organization_unit_id, organization_id)
        REFERENCES organization.organization_units (organization_unit_id, organization_id)
        ON DELETE RESTRICT
);

CREATE INDEX ix_organization_units_org_status_code
    ON organization.organization_units (organization_id, status_code, unit_code);

ALTER TABLE organization.branches
    ADD CONSTRAINT fk_organization_branches_organization
    FOREIGN KEY (organization_id)
    REFERENCES organization.organizations (organization_id)
    ON DELETE RESTRICT;

ALTER TABLE organization.warehouses
    ADD CONSTRAINT fk_organization_warehouses_organization
    FOREIGN KEY (organization_id)
    REFERENCES organization.organizations (organization_id)
    ON DELETE RESTRICT;

CREATE TRIGGER tr_organization_organizations_no_delete
BEFORE DELETE ON organization.organizations
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();

CREATE TRIGGER tr_organization_organizations_no_truncate
BEFORE TRUNCATE ON organization.organizations
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

CREATE TRIGGER tr_organization_units_no_delete
BEFORE DELETE ON organization.organization_units
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();

CREATE TRIGGER tr_organization_units_no_truncate
BEFORE TRUNCATE ON organization.organization_units
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

COMMENT ON TABLE organization.organizations IS
    'Single Organization root bound uniquely to the trusted installer InstallationId. It is not a tenant collection.';
COMMENT ON TABLE organization.organization_units IS
    'Organization-owned unit hierarchy. First-Run creates exactly one root SHOP unit; no Employee or Employment is implied.';
COMMENT ON COLUMN organization.organizations.installation_id IS
    'Installer-owned stable InstallationId. Unique across this database to prevent a second Organization root for one installation.';

REVOKE ALL ON ALL TABLES IN SCHEMA organization FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA organization FROM PUBLIC;
