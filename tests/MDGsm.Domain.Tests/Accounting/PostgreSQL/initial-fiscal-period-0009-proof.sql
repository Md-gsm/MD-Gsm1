-- Disposable PostgreSQL 18 proof for Migration 0009.
-- Run only against the CI database already marked MDGSM_DISPOSABLE_TEST_DB.
BEGIN;
-- This legacy migration-slice proof exercises schema-owner setup semantics. Runtime
-- direct inserts for subsequent periods are separately denied by Migration 0055.
SET LOCAL ROLE mdgsm_schema_owner;

DO $proof$
DECLARE
    v_installation uuid := '10000000-0000-7000-8000-000000000001';
    v_organization uuid := '40000000-0000-7000-8000-000000000001';
    v_other_organization uuid := '40000000-0000-7000-8000-000000000002';
    v_operation uuid := '20000000-0000-7000-8000-000000000001';
    v_period uuid := '30000000-0000-7000-8000-000000000001';
    v_following_period uuid := '30000000-0000-7000-8000-000000000002';
    v_rollback_period uuid := '30000000-0000-7000-8000-000000000003';
    v_mismatched_period uuid := '30000000-0000-7000-8000-000000000004';
    v_fingerprint bytea := decode(repeat('ab', 32), 'hex');
    v_stored bytea;
    v_created timestamptz;
BEGIN
    IF (SELECT count(*) FROM information_schema.tables
         WHERE table_schema = 'accounting' AND table_type = 'BASE TABLE' AND table_name IN ('fiscal_periods','initial_fiscal_period_receipts')) <> 2 THEN
        RAISE EXCEPTION 'Migration 0009 must create exactly the two approved Accounting tables.';
    END IF;

    INSERT INTO accounting.fiscal_periods
        (period_id, organization_id, starts_on, ends_on, status, version)
    VALUES
        (v_period, v_organization, DATE '2026-03-21', DATE '2027-03-20', 'Open', 1);

    INSERT INTO accounting.initial_fiscal_period_receipts
        (setup_operation_id, installation_id, organization_id, period_id,
         payload_fingerprint_version, payload_fingerprint)
    VALUES
        (v_operation, v_installation, v_organization, v_period, 1, v_fingerprint);

    SELECT payload_fingerprint, created_at_utc
      INTO v_stored, v_created
      FROM accounting.initial_fiscal_period_receipts
     WHERE installation_id = v_installation
       AND setup_operation_id = v_operation
       AND organization_id = v_organization
       AND period_id = v_period;

    IF v_stored IS DISTINCT FROM v_fingerprint OR v_created IS NULL OR NOT isfinite(v_created) THEN
        RAISE EXCEPTION 'The durable receipt did not preserve the fingerprint and database UTC timestamp.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM accounting.fiscal_periods
         WHERE period_id = v_period AND organization_id = v_organization
           AND starts_on = DATE '2026-03-21'
           AND ends_on = DATE '2027-03-20'
           AND status = 'Open' AND version = 1
           AND last_changed_by IS NULL
           AND last_changed_at_utc IS NULL
           AND last_audit_event_id IS NULL
    ) THEN
        RAISE EXCEPTION 'Initial Jalali-derived FiscalPeriod state is not persisted as Open/version 1.';
    END IF;

    -- Repeating the exact receipt identity must not create another period or receipt.
    INSERT INTO accounting.initial_fiscal_period_receipts
        (setup_operation_id, installation_id, organization_id, period_id,
         payload_fingerprint_version, payload_fingerprint)
    VALUES
        (v_operation, v_installation, v_organization, v_period, 1, v_fingerprint)
    ON CONFLICT (setup_operation_id) DO NOTHING;

    IF (SELECT count(*) FROM accounting.initial_fiscal_period_receipts
         WHERE installation_id = v_installation) <> 1 THEN
        RAISE EXCEPTION 'Exact replay produced a duplicate receipt.';
    END IF;

    -- Same operation identity with a changed payload must conflict and preserve the original receipt.
    BEGIN
        INSERT INTO accounting.initial_fiscal_period_receipts
            (setup_operation_id, installation_id, organization_id, period_id,
             payload_fingerprint_version, payload_fingerprint)
        VALUES
            (v_operation, v_installation, v_organization, v_period, 1, decode(repeat('cd', 32), 'hex'));
        RAISE EXCEPTION 'Expected changed-payload replay to be rejected.';
    EXCEPTION WHEN unique_violation THEN
        NULL;
    END;

    IF (SELECT payload_fingerprint
          FROM accounting.initial_fiscal_period_receipts
         WHERE setup_operation_id = v_operation) IS DISTINCT FROM v_fingerprint THEN
        RAISE EXCEPTION 'Changed-payload replay modified the original immutable receipt.';
    END IF;

    -- A receipt cannot point to a FiscalPeriod that does not exist.
    BEGIN
        INSERT INTO accounting.initial_fiscal_period_receipts
            (setup_operation_id, installation_id, organization_id, period_id,
             payload_fingerprint_version, payload_fingerprint)
        VALUES
            ('20000000-0000-7000-8000-000000000003',
             '10000000-0000-7000-8000-000000000003',
             v_other_organization,
             '30000000-0000-7000-8000-000000000099', 1, v_fingerprint);
        RAISE EXCEPTION 'Expected receipt FiscalPeriod foreign key to be enforced.';
    EXCEPTION WHEN foreign_key_violation THEN
        NULL;
    END;

    -- Inclusive range semantics: next day is allowed; overlap on the end date is rejected.
    INSERT INTO accounting.fiscal_periods
        (period_id, organization_id, starts_on, ends_on, status, version)
    VALUES
        (v_following_period, v_organization, DATE '2027-03-21', DATE '2028-03-20', 'Open', 1);

    BEGIN
        INSERT INTO accounting.fiscal_periods
            (period_id, organization_id, starts_on, ends_on, status, version)
        VALUES
            ('30000000-0000-7000-8000-000000000010', v_organization,
             DATE '2027-03-20', DATE '2028-03-19', 'Open', 1);
        RAISE EXCEPTION 'Expected inclusive overlapping period range to be rejected.';
    EXCEPTION WHEN exclusion_violation THEN
        NULL;
    END;

    BEGIN
        INSERT INTO accounting.fiscal_periods
            (period_id, organization_id, starts_on, ends_on, status, version)
        VALUES
            ('30000000-0000-7000-8000-000000000011', v_organization,
             DATE '2028-03-21', DATE '2028-03-20', 'Open', 1);
        RAISE EXCEPTION 'Expected reversed date range to be rejected.';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;

    BEGIN
        INSERT INTO accounting.fiscal_periods
            (period_id, organization_id, starts_on, ends_on, status, version)
        VALUES
            ('30000000-0000-7000-8000-000000000012', v_organization,
             DATE '2028-03-21', 'infinity'::date, 'Open', 1);
        RAISE EXCEPTION 'Expected infinite date to be rejected.';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;

    -- Period identity and receipt timestamps must be finite and non-empty.
    BEGIN
        INSERT INTO accounting.fiscal_periods
            (period_id, organization_id, starts_on, ends_on, status, version)
        VALUES
            ('00000000-0000-0000-0000-000000000000', v_other_organization,
             DATE '2030-03-21', DATE '2031-03-20', 'Open', 1);
        RAISE EXCEPTION 'Expected an empty FiscalPeriodId to be rejected.';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;

    BEGIN
        INSERT INTO accounting.fiscal_periods
            (period_id, organization_id, starts_on, ends_on, status, version)
        VALUES
            ('30000000-0000-7000-8000-000000000013', v_other_organization,
             DATE '2032-03-21', DATE '2033-03-20', 'Open', 1);
        INSERT INTO accounting.initial_fiscal_period_receipts
            (setup_operation_id, installation_id, organization_id, period_id,
             payload_fingerprint_version, payload_fingerprint, created_at_utc)
        VALUES
            ('20000000-0000-7000-8000-000000000013',
             '10000000-0000-7000-8000-000000000013',
             v_other_organization, '30000000-0000-7000-8000-000000000013',
             1, v_fingerprint, 'infinity'::timestamptz);
        RAISE EXCEPTION 'Expected an infinite Accounting receipt timestamp to be rejected.';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;

    -- The receipt must not bind a different OrganizationId to an existing period.
    BEGIN
        INSERT INTO accounting.fiscal_periods
            (period_id, organization_id, starts_on, ends_on, status, version)
        VALUES
            (v_mismatched_period, v_organization, DATE '2028-03-21', DATE '2029-03-20', 'Open', 1);
        INSERT INTO accounting.initial_fiscal_period_receipts
            (setup_operation_id, installation_id, organization_id, period_id,
             payload_fingerprint_version, payload_fingerprint)
        VALUES
            ('20000000-0000-7000-8000-000000000004',
             '10000000-0000-7000-8000-000000000004',
             v_other_organization, v_mismatched_period, 1, v_fingerprint);
        RAISE EXCEPTION 'Expected mismatched OrganizationId/FiscalPeriod binding to be rejected.';
    EXCEPTION WHEN foreign_key_violation THEN
        NULL;
    END;

    -- One InstallationId can have only one initial period.
    BEGIN
        INSERT INTO accounting.fiscal_periods
            (period_id, organization_id, starts_on, ends_on, status, version)
        VALUES (v_rollback_period, v_organization, DATE '2028-03-21', DATE '2029-03-20', 'Open', 1);
        INSERT INTO accounting.initial_fiscal_period_receipts
            (setup_operation_id, installation_id, organization_id, period_id,
             payload_fingerprint_version, payload_fingerprint)
        VALUES
            ('20000000-0000-7000-8000-000000000002',
             v_installation, v_organization, v_rollback_period, 1, v_fingerprint);
        RAISE EXCEPTION 'Expected duplicate InstallationId to be rejected.';
    EXCEPTION WHEN unique_violation THEN
        NULL;
    END;

    IF EXISTS (SELECT 1 FROM accounting.fiscal_periods WHERE period_id = v_rollback_period) THEN
        RAISE EXCEPTION 'Failed receipt insert did not roll back its FiscalPeriod in the same transaction scope.';
    END IF;

    -- A SetupOperationId cannot be reused under another InstallationId.
    BEGIN
        INSERT INTO accounting.initial_fiscal_period_receipts
            (setup_operation_id, installation_id, organization_id, period_id,
             payload_fingerprint_version, payload_fingerprint)
        VALUES
            (v_operation,
             '10000000-0000-7000-8000-000000000002',
             v_organization, v_following_period, 1, v_fingerprint);
        RAISE EXCEPTION 'Expected duplicate SetupOperationId to be rejected.';
    EXCEPTION WHEN unique_violation THEN
        NULL;
    END;

    -- Receipt and FiscalPeriod records cannot be rewritten or removed.
    BEGIN
        UPDATE accounting.initial_fiscal_period_receipts
           SET payload_fingerprint = decode(repeat('cd', 32), 'hex')
         WHERE setup_operation_id = v_operation;
        RAISE EXCEPTION 'Expected receipt UPDATE to be rejected.';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN
        NULL;
    END;

    BEGIN
        DELETE FROM accounting.initial_fiscal_period_receipts
         WHERE setup_operation_id = v_operation;
        RAISE EXCEPTION 'Expected receipt DELETE to be rejected.';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN
        NULL;
    END;

    BEGIN
        EXECUTE 'TRUNCATE accounting.initial_fiscal_period_receipts';
        RAISE EXCEPTION 'Expected receipt TRUNCATE to be rejected.';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN
        NULL;
    END;

    BEGIN
        UPDATE accounting.fiscal_periods
           SET ends_on = DATE '2027-03-21'
         WHERE period_id = v_period;
        RAISE EXCEPTION 'Expected FiscalPeriod UPDATE to be rejected in this migration slice.';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN
        NULL;
    END;

    BEGIN
        DELETE FROM accounting.fiscal_periods WHERE period_id = v_period;
        RAISE EXCEPTION 'Expected FiscalPeriod DELETE to be rejected.';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN
        NULL;
    END;

    IF NOT EXISTS (
        SELECT 1
          FROM pg_catalog.pg_trigger trigger_row
          JOIN pg_catalog.pg_class relation_row ON relation_row.oid=trigger_row.tgrelid
          JOIN pg_catalog.pg_namespace schema_row ON schema_row.oid=relation_row.relnamespace
         WHERE schema_row.nspname='accounting'
           AND relation_row.relname='fiscal_periods'
           AND trigger_row.tgname='tr_accounting_fiscal_periods_reject_truncate'
           AND NOT trigger_row.tgisinternal
           AND (trigger_row.tgtype & 34)=34
    ) THEN
        RAISE EXCEPTION 'Migration 0009 FiscalPeriod BEFORE TRUNCATE guard is missing.';
    END IF;

    BEGIN
        EXECUTE 'TRUNCATE accounting.initial_fiscal_period_receipts, accounting.fiscal_periods CASCADE';
        RAISE EXCEPTION 'Expected FiscalPeriod/TRUNCATE dependency graph to be rejected.';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN
        NULL;
    END;
END;
$proof$;

ROLLBACK;
