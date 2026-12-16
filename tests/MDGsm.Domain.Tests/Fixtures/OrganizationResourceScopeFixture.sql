-- TEST ONLY. This fixture validates the real Migration 0019/0020 tables;
-- it deliberately does not create shadow versions of production Organization tables.
-- Harness must verify pg_database comment contains MDGSM_DISPOSABLE_TEST_DB before execution.
CREATE TABLE IF NOT EXISTS organization.__scope_fixture_version (
    singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
    fixture_version integer NOT NULL CHECK (fixture_version > 0)
);

INSERT INTO organization.__scope_fixture_version(singleton, fixture_version)
VALUES (true, 3)
ON CONFLICT (singleton) DO UPDATE SET fixture_version = EXCLUDED.fixture_version;

DO $fixture$
BEGIN
    IF to_regclass('organization.organizations') IS NULL
       OR to_regclass('organization.branches') IS NULL
       OR to_regclass('organization.warehouses') IS NULL
       OR to_regclass('organization.account_branch_assignments') IS NULL
       OR to_regclass('organization.account_warehouse_assignments') IS NULL THEN
        RAISE EXCEPTION 'Organization scope fixture requires Migration 0019/0020 tables';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'organization' AND table_name = 'branches'
           AND column_name = 'branch_name'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'organization' AND table_name = 'warehouses'
           AND column_name = 'warehouse_name'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'organization' AND table_name = 'branches'
           AND column_name = 'organization_id'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'organization' AND table_name = 'warehouses'
           AND column_name = 'organization_id'
    ) THEN
        RAISE EXCEPTION 'Organization scope fixture does not match Migration 0019/0020 resource columns';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'organization' AND table_name = 'account_branch_assignments'
           AND column_name = 'revoked_at_utc'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'organization' AND table_name = 'account_branch_assignments'
           AND column_name = 'assignment_reason'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'organization' AND table_name = 'account_branch_assignments'
           AND column_name = 'correlation_id'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'organization' AND table_name = 'account_branch_assignments'
           AND column_name = 'revoked_by_account_id'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'organization' AND table_name = 'account_branch_assignments'
           AND column_name = 'revocation_reason'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'organization' AND table_name = 'account_warehouse_assignments'
           AND column_name = 'assignment_reason'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'organization' AND table_name = 'account_warehouse_assignments'
           AND column_name = 'correlation_id'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'organization' AND table_name = 'account_warehouse_assignments'
           AND column_name = 'revoked_by_account_id'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'organization' AND table_name = 'account_warehouse_assignments'
           AND column_name = 'revocation_reason'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'organization' AND table_name = 'account_warehouse_assignments'
           AND column_name = 'row_version'
    ) THEN
        RAISE EXCEPTION 'Organization scope fixture does not match Migration 0019 assignment provenance/revocation columns';
    END IF;
END;
$fixture$;
