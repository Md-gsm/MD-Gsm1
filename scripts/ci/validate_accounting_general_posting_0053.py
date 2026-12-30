#!/usr/bin/env python3
"""Static release-gate validation for Accounting Migration 0053 generic Posting custody."""
from __future__ import annotations

import argparse
import hashlib
import re
from pathlib import Path

def require(condition: bool, message: str) -> None:
    if not condition:
        raise ValueError(message)

def read(root: Path, relative: str) -> str:
    path = root / relative
    if not path.is_file():
        raise ValueError(f"Required Migration 0053 file is missing: {relative}")
    return path.read_text(encoding="utf-8")

def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--repo-root", type=Path, default=Path.cwd())
    args = parser.parse_args()
    root = args.repo_root.resolve()
    migration_path = "database/migrations/0053_accounting_general_ledger_posting_core.sql"
    migration = read(root, migration_path)
    opening_migration = read(root, "database/migrations/0050_accounting_opening_balances.sql")
    manifest = read(root, "SHA256SUMS.txt")
    registry = read(root, "docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md")
    linux = read(root, "scripts/ci/test_accounting_finance_7d.sh")
    windows = read(root, "scripts/Invoke-PostgreSQL18WindowsMigrationTest.ps1")
    registration = read(root, "src/Modules/Accounting/Infrastructure/AccountingPostgresPersistenceRegistration.cs")
    catalogs = read(root, "src/Modules/Accounting/Infrastructure/PostgresPostingCatalogs.cs")
    writer = read(root, "src/Modules/Accounting/Application/GenericPostingWriter.cs")
    pg_test = read(root, "tests/MDGsm.Domain.Tests/Accounting/GenericPostingPostgresIntegrationTests.cs")

    digest = hashlib.sha256((root / migration_path).read_bytes()).hexdigest()
    require(f"{digest}  {migration_path}" in manifest, "SHA256SUMS does not pin the exact Migration 0053 SQL bytes.")
    rows = [line for line in registry.splitlines() if line.startswith("| 0053 |")]
    require(len(rows) == 1, "The migration registry must contain exactly one Migration 0053 row.")
    require(f"SQL SHA-256 {chr(96)}{digest}{chr(96)}" in rows[0], "Migration 0053 registry digest does not match the SQL bytes.")
    require("VERIFIED_DISPOSABLE" in rows[0] and "PR #305" in rows[0] and "68a00bd3acb2abaa8647c8fb3a07c14d2f404300" in rows[0] and "NO PRODUCTION APPLY" in rows[0],
            "Migration 0053 must reflect its merged, verified disposable state without production apply.")

    preflight = re.search(r"DO \$preflight\$(.*?)\$preflight\$;", migration, re.DOTALL | re.IGNORECASE)
    require(preflight is not None, "Migration 0053 preflight block is missing.")
    require("posting_origin" not in preflight.group(1).lower(),
            "Preflight references posting_origin before Migration 0053 adds that column.")
    require(migration.index("ADD COLUMN posting_origin") > migration.index("DO $preflight$"),
            "Migration 0053 must preserve the preflight-before-DDL ordering without referencing new columns.")

    for marker in (
        "CREATE TABLE accounting.posting_source_module_registry",
        "CREATE TABLE accounting.posting_rule_versions",
        "CREATE TABLE accounting.posting_tax_policy_snapshots",
        "CREATE TABLE accounting.posting_command_receipts",
        "CREATE TABLE accounting.posting_history",
        "accounting.journals",
        "accounting.journal_lines",
        "GeneralPostingJournalCreated",
        "GeneralPostingJournalFinalized",
        "CREATE OR REPLACE FUNCTION accounting.opening_balance_check_deferred_journal_balance()",
        "REVOKE ALL ON TABLE",
    ):
        require(marker in migration, f"Migration 0053 is missing required shared-ledger custody: {marker}.")

    require(re.search(r"CREATE CONSTRAINT TRIGGER tr_accounting_journal_lines_deferred_balance\b.*?DEFERRABLE INITIALLY DEFERRED.*?EXECUTE FUNCTION accounting\.opening_balance_check_deferred_journal_balance\(\)", opening_migration, re.DOTALL) is not None,
            "Migration 0050 must own the deferred JournalLine balance trigger that Migration 0053 extends.")

    upper = migration.upper()
    for forbidden in (
        "INSERT INTO ACCOUNTING.POSTING_SOURCE_MODULE_REGISTRY",
        "INSERT INTO ACCOUNTING.POSTING_RULE_VERSIONS",
        "INSERT INTO ACCOUNTING.POSTING_TAX_POLICY_SNAPSHOTS",
        "POSTING_RELEASE_GRANTED",
    ):
        require(forbidden not in upper, f"Migration 0053 must not seed or activate Posting authority: {forbidden}.")
    require("DEFAULT 'BLOCKED'" in migration and "posting_eligibility<>'BLOCKED'" in migration,
            "Migration 0053 must preserve fail-closed source and COA gates.")

    require("validate_accounting_general_posting_0053.py" in linux and
            "GenericPostingWriterTests" in linux and
            "GenericPostingPostgresIntegrationTests" in linux,
            "Linux Finance 7D runner does not execute Migration 0053 static and integration tests.")
    require("Test-AccountingPostingCore0053Checksum.ps1" in windows and
            "GenericPostingWriterTests" in windows and
            "GenericPostingPostgresIntegrationTests" in windows,
            "Windows PostgreSQL 18 runner does not execute Migration 0053 checksum and writer tests.")
    require("IChartOfAccountsQueryService, ChartOfAccountsQueryService" in registration and
            "IGenericPostingPersistenceStore, PostgresGenericPostingPersistenceStore" in registration and
            "IPostingSourceModuleCatalog, PostgresPostingSourceModuleCatalog" in registration and
            "IGenericPostingWriter" not in registration,
            "Accounting DI must retain the 0052 Read Model, register only the fail-closed source registry catalog, and must not expose/activate the generic writer.")
    require("CREATE TABLE accounting.posting_source_module_registry" in migration and
            "FindActiveValidatorVersionAsync" in catalogs and "status='ACTIVE'" in catalogs and
            "source_module=@source_module" in catalogs and "source_event_type=@source_event_type" in catalogs,
            "The source catalog must query the exact active module/event registry tuple.")
    require("validator.SourceEventType" in writer and "validator.ValidatorVersion" in writer and
            "sourceModules.FindActiveValidatorVersionAsync" in writer,
            "Generic Posting must resolve validators by exact module, event type and database-owned validator version.")
    for marker in ("ActiveSourceValidators", "PostingRules", "ApprovedTaxPolicies", "AccountsNotBlocked", "MDGSM_DISPOSABLE_TEST_DB"):
        require(marker in pg_test, f"Migration 0053 PostgreSQL integration proof is missing {marker}.")
    require("System.Data.IsolationLevel.RepeatableRead" in pg_test and
            "SET TRANSACTION READ ONLY;" in pg_test and
            pg_test.count("ReadCoreCountsAsync(connection, snapshotTransaction)") == 2 and
            "ReadCoreCountsAsync(\n        NpgsqlConnection connection,\n        NpgsqlTransaction transaction)" in pg_test and
            "ScalarStringAsync(\n        NpgsqlConnection connection,\n        NpgsqlTransaction transaction," in pg_test and
            "ReadFirstFiscalPeriodAsync(\n        NpgsqlConnection connection,\n        NpgsqlTransaction transaction)" in pg_test,
            "The Migration 0053 integration test must compare counts on one read-only repeatable-read snapshot; shared Opening Balance fixtures must not create parallel-test false positives.")

    print(f"PASS: Migration 0053 static custody and exact SQL SHA-256 {digest}.")
    return 0

if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:
        print(f"FAIL: Migration 0053 contract validation: {exc}")
        raise SystemExit(1)
