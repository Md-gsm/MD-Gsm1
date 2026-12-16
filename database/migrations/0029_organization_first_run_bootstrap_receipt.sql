-- Organization Migration 0029
-- Product Owner authorization: 2026-12-15.
-- One immutable installation-wide OrganizationCreated receipt. It is inserted
-- last in the same Organization-owned transaction as the root, SHOP unit, MAIN
-- Branch, DEFAULT Warehouse, both independent Owner assignments and relationship
-- history. No in-progress marker, IdentityAccess consumption row or Outbox exists.

CREATE TABLE organization.first_run_receipts (
    receipt_id uuid PRIMARY KEY,
    installation_id uuid NOT NULL,
    setup_operation_id uuid NOT NULL UNIQUE,
    step_code text NOT NULL,
    contract_version integer NOT NULL,
    organization_id uuid NOT NULL,
    organization_unit_id uuid NOT NULL,
    branch_id uuid NOT NULL,
    warehouse_id uuid NOT NULL,
    owner_account_id uuid NOT NULL,
    account_branch_assignment_id uuid NOT NULL,
    account_warehouse_assignment_id uuid NOT NULL,
    payload_fingerprint bytea NOT NULL,
    committed_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),

    CONSTRAINT ck_organization_first_run_receipt_id
        CHECK (receipt_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_organization_first_run_receipt_installation
        CHECK (installation_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_organization_first_run_receipt_operation
        CHECK (setup_operation_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_organization_first_run_receipt_step
        CHECK (step_code = 'OrganizationCreated'),
    CONSTRAINT ck_organization_first_run_receipt_contract
        CHECK (contract_version = 2),
    CONSTRAINT ck_organization_first_run_receipt_owner
        CHECK (owner_account_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_organization_first_run_receipt_fingerprint
        CHECK (octet_length(payload_fingerprint) = 32),
    CONSTRAINT uq_organization_first_run_installation_step
        UNIQUE (installation_id, step_code),
    CONSTRAINT uq_organization_first_run_receipt_organization
        UNIQUE (organization_id),
    CONSTRAINT fk_organization_first_run_receipt_organization
        FOREIGN KEY (organization_id, installation_id)
        REFERENCES organization.organizations (organization_id, installation_id)
        ON DELETE RESTRICT,
    CONSTRAINT fk_organization_first_run_receipt_unit
        FOREIGN KEY (organization_unit_id, organization_id)
        REFERENCES organization.organization_units (organization_unit_id, organization_id)
        ON DELETE RESTRICT,
    CONSTRAINT fk_organization_first_run_receipt_branch
        FOREIGN KEY (branch_id, organization_id)
        REFERENCES organization.branches (branch_id, organization_id)
        ON DELETE RESTRICT,
    CONSTRAINT fk_organization_first_run_receipt_warehouse
        FOREIGN KEY (warehouse_id, organization_id)
        REFERENCES organization.warehouses (warehouse_id, organization_id)
        ON DELETE RESTRICT,
    CONSTRAINT fk_organization_first_run_receipt_branch_assignment
        FOREIGN KEY (account_branch_assignment_id, owner_account_id, branch_id)
        REFERENCES organization.account_branch_assignments (assignment_id, account_id, branch_id)
        ON DELETE RESTRICT,
    CONSTRAINT fk_organization_first_run_receipt_warehouse_assignment
        FOREIGN KEY (account_warehouse_assignment_id, owner_account_id, warehouse_id)
        REFERENCES organization.account_warehouse_assignments (assignment_id, account_id, warehouse_id)
        ON DELETE RESTRICT
);

CREATE INDEX ix_organization_first_run_receipts_org
    ON organization.first_run_receipts (organization_id, committed_at_utc);

CREATE TRIGGER tr_organization_first_run_receipts_immutable
BEFORE UPDATE OR DELETE ON organization.first_run_receipts
FOR EACH ROW EXECUTE FUNCTION organization.reject_immutable_row_mutation();

CREATE TRIGGER tr_organization_first_run_receipts_no_truncate
BEFORE TRUNCATE ON organization.first_run_receipts
FOR EACH STATEMENT EXECUTE FUNCTION organization.reject_immutable_truncate();

COMMENT ON TABLE organization.first_run_receipts IS
    'Immutable installation-wide OrganizationCreated witness. A successful receipt proves the exact Organization root, SHOP unit, MAIN Branch, DEFAULT Warehouse and the two separate verified-Owner assignments committed together.';
COMMENT ON COLUMN organization.first_run_receipts.owner_account_id IS
    'Opaque AccountId returned by the transaction-scoped IdentityAccess Owner Binding proof. No cross-schema IdentityAccess FK is created.';
COMMENT ON COLUMN organization.first_run_receipts.payload_fingerprint IS
    'SHA-256 of the versioned canonical first-run command, including the verified Owner AccountId and fixed SHOP/MAIN/DEFAULT values.';

REVOKE ALL ON ALL TABLES IN SCHEMA organization FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA organization FROM PUBLIC;
