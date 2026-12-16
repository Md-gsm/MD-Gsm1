-- Migration 0009: Accounting-owned first-run FiscalPeriod and durable receipt.
-- Product Owner authorization: 2026-12-15.
-- Scope is deliberately limited to the initial FiscalPeriod and its receipt.
-- No COA, Journal, Posting, Tax, Outbox, external-module FK, role, grant,
-- credential, runtime registration, or production data is created here.

CREATE SCHEMA accounting;

CREATE TABLE accounting.fiscal_periods (
    period_id uuid PRIMARY KEY,
    organization_id uuid NOT NULL,
    starts_on date NOT NULL,
    ends_on date NOT NULL,
    status text NOT NULL,
    version bigint NOT NULL DEFAULT 1,
    last_changed_by text NULL,
    last_changed_at_utc timestamptz NULL,
    last_audit_event_id text NULL,

    CONSTRAINT ck_accounting_fiscal_periods_period_id
        CHECK (period_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_accounting_fiscal_periods_organization_id
        CHECK (organization_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT uq_accounting_fiscal_periods_organization_period
        UNIQUE (organization_id, period_id),
    CONSTRAINT ck_accounting_fiscal_periods_finite_range
        CHECK (isfinite(starts_on) AND isfinite(ends_on) AND starts_on <= ends_on),
    CONSTRAINT ck_accounting_fiscal_periods_status
        CHECK (status IN ('Open', 'Closed')),
    CONSTRAINT ck_accounting_fiscal_periods_version
        CHECK (version > 0),
    CONSTRAINT ck_accounting_fiscal_periods_change_metadata
        CHECK (
            (
                last_changed_by IS NULL
                AND last_changed_at_utc IS NULL
                AND last_audit_event_id IS NULL
            )
            OR
            (
                last_changed_by IS NOT NULL
                AND btrim(last_changed_by) <> ''
                AND last_changed_at_utc IS NOT NULL
                AND isfinite(last_changed_at_utc)
                AND last_audit_event_id IS NOT NULL
                AND btrim(last_audit_event_id) <> ''
            )
        ),
    CONSTRAINT ex_accounting_fiscal_periods_no_overlap
        EXCLUDE USING gist (daterange(starts_on, ends_on, '[]') WITH &&)
);

CREATE INDEX ix_accounting_fiscal_periods_status_starts_ends
    ON accounting.fiscal_periods (status, starts_on, ends_on);

CREATE TABLE accounting.initial_fiscal_period_receipts (
    setup_operation_id uuid PRIMARY KEY,
    installation_id uuid NOT NULL UNIQUE,
    organization_id uuid NOT NULL UNIQUE,
    period_id uuid NOT NULL UNIQUE,
    payload_fingerprint_version smallint NOT NULL,
    payload_fingerprint bytea NOT NULL,
    created_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),

    CONSTRAINT ck_accounting_initial_period_receipt_period_id
        CHECK (period_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_accounting_initial_period_receipt_organization_id
        CHECK (organization_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_accounting_initial_period_receipt_installation_id
        CHECK (installation_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_accounting_initial_period_receipt_setup_operation_id
        CHECK (setup_operation_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    CONSTRAINT ck_accounting_initial_period_receipt_fingerprint_version
        CHECK (payload_fingerprint_version = 1),
    CONSTRAINT ck_accounting_initial_period_receipt_created_at_finite
        CHECK (isfinite(created_at_utc)),
    CONSTRAINT ck_accounting_initial_period_receipt_fingerprint_length
        CHECK (octet_length(payload_fingerprint) = 32),
    CONSTRAINT fk_accounting_initial_period_receipt_period
        FOREIGN KEY (organization_id, period_id)
        REFERENCES accounting.fiscal_periods (organization_id, period_id)
        ON DELETE RESTRICT
);

COMMENT ON TABLE accounting.fiscal_periods IS
    'Accounting-owned inclusive FiscalPeriod ranges. The first-run period is inserted Open at version 1; overlapping ranges are rejected for both Open and Closed periods.';
COMMENT ON COLUMN accounting.fiscal_periods.last_audit_event_id IS
    'Opaque reference to an AuditSecurity-owned event. NULL is allowed for initial creation; no synthetic AuditEvent is fabricated.';
COMMENT ON TABLE accounting.initial_fiscal_period_receipts IS
    'Immutable Accounting-owned InitialFiscalPeriodCreated receipt. setup_operation_id is the stable receipt identity; installation_id, organization_id and period_id are each one-to-one.';
COMMENT ON COLUMN accounting.initial_fiscal_period_receipts.payload_fingerprint IS
    '32-byte SHA-256 digest of the versioned canonical first-run FiscalPeriod input, including the opaque OrganizationId; same identity with another digest is a conflict.';
COMMENT ON COLUMN accounting.initial_fiscal_period_receipts.created_at_utc IS
    'Database-recorded UTC receipt creation time. The period and receipt must be committed in one Accounting transaction.';

CREATE FUNCTION accounting.reject_immutable_row_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
BEGIN
    RAISE EXCEPTION 'Accounting initial FiscalPeriod and receipt records cannot be updated or deleted in this schema slice.'
        USING ERRCODE = '55000';
END;
$$;

CREATE FUNCTION accounting.reject_immutable_truncate()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
BEGIN
    RAISE EXCEPTION 'Accounting initial FiscalPeriod and receipt records cannot be truncated.'
        USING ERRCODE = '55000';
END;
$$;

CREATE FUNCTION accounting.guard_initial_fiscal_period_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
BEGIN
    IF NEW.status <> 'Open'
       OR NEW.version <> 1
       OR NEW.last_changed_by IS NOT NULL
       OR NEW.last_changed_at_utc IS NOT NULL
       OR NEW.last_audit_event_id IS NOT NULL THEN
        RAISE EXCEPTION 'A first-run FiscalPeriod must start Open at version 1 without a fabricated transition or AuditEvent.'
            USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER tr_accounting_fiscal_periods_initial_state
BEFORE INSERT ON accounting.fiscal_periods
FOR EACH ROW EXECUTE FUNCTION accounting.guard_initial_fiscal_period_insert();

CREATE TRIGGER tr_accounting_fiscal_periods_reject_update_delete
BEFORE UPDATE OR DELETE ON accounting.fiscal_periods
FOR EACH ROW EXECUTE FUNCTION accounting.reject_immutable_row_mutation();

CREATE TRIGGER tr_accounting_fiscal_periods_reject_truncate
BEFORE TRUNCATE ON accounting.fiscal_periods
FOR EACH STATEMENT EXECUTE FUNCTION accounting.reject_immutable_truncate();

CREATE TRIGGER tr_accounting_initial_period_receipts_immutable
BEFORE UPDATE OR DELETE ON accounting.initial_fiscal_period_receipts
FOR EACH ROW EXECUTE FUNCTION accounting.reject_immutable_row_mutation();

CREATE TRIGGER tr_accounting_initial_period_receipts_no_truncate
BEFORE TRUNCATE ON accounting.initial_fiscal_period_receipts
FOR EACH STATEMENT EXECUTE FUNCTION accounting.reject_immutable_truncate();

REVOKE ALL ON SCHEMA accounting FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA accounting FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA accounting FROM PUBLIC;
