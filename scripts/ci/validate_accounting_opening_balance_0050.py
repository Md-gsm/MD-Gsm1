#!/usr/bin/env python3
"""Static contract validation for Accounting Migration 0050 and its opening-only writer."""
from __future__ import annotations

import argparse
import hashlib
import json
import re
from pathlib import Path


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ValueError(message)


def read(root: Path, relative: str) -> str:
    path = root / relative
    if not path.is_file():
        raise ValueError(f"Required Migration 0050 file is missing: {relative}")
    return path.read_text(encoding="utf-8")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--repo-root", type=Path, default=Path.cwd())
    args = parser.parse_args()
    root = args.repo_root.resolve()

    migration_path = "database/migrations/0050_accounting_opening_balances.sql"
    migration = read(root, migration_path)
    application = read(root, "src/Modules/Accounting/Application/OpeningBalancePosting.cs")
    writer = read(root, "src/Modules/Accounting/Infrastructure/PostgresOpeningBalancePersistenceStore.cs")
    registration = read(root, "src/Modules/Accounting/Infrastructure/AccountingPostgresPersistenceRegistration.cs")
    integration = read(root, "tests/MDGsm.Domain.Tests/Accounting/OpeningBalancePostgresIntegrationTests.cs")
    proof = read(root, "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/opening-balance-0050-proof.sql")
    shell = read(root, "scripts/ci/test_accounting_finance_7d.sh")
    workflow = read(root, ".github/workflows/finance-7d-acceptance.yml")
    windows_migration = read(root, "scripts/Invoke-PostgreSQL18WindowsMigrationTest.ps1")
    registry = read(root, "docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md")
    manifest = read(root, "SHA256SUMS.txt")

    expected_tables = (
        "opening_balance_account_eligibility",
        "opening_balance_documents",
        "opening_balance_document_lines",
        "journals",
        "journal_lines",
        "opening_balance_command_receipts",
        "opening_balance_document_history",
        "audit_outbox_events",
        "audit_outbox_delivery",
    )
    for table in expected_tables:
        require(f"CREATE TABLE accounting.{table}" in migration, f"Migration 0050 does not create {table}.")

    for marker in (
        "pg_advisory_xact_lock",
        "DEFERRABLE INITIALLY DEFERRED",
        "opening_balance_guard_document_update",
        "opening_balance_guard_journal_update",
        "opening_balance_record_document_history",
        "opening_balance_guard_eligibility_insert",
        "opening_balance_reject_mutation",
        "opening_balance_reject_truncate",
        "REVOKE ALL ON TABLE",
    ):
        require(marker in migration, f"Migration 0050 is missing required guard: {marker}.")

    require("UPDATE accounting.coa_account_definitions" not in migration and
            "INSERT INTO accounting.coa_current_posting_matrix_design" not in migration,
            "Migration 0050 must not mutate canonical COA definitions or the global Posting Matrix.")
    require("110809" in migration, "Migration 0050 must exclude prohibited account 110809.")
    require("accepted_positive_posting_rule" not in migration,
            "Migration 0050 must not update or seed accepted positive 7B rules.")
    require("PostingPreflightService" not in application and "PostingMatrixDesignCatalog" not in application,
            "Opening balance command must not bypass or alter the general Posting preflight.")
    require("PostingIdentity.Create" in application and "BigInteger" in application and "SHA256.HashData" in application,
            "Opening balance application contract lacks stable identity, checked balance totals or payload fingerprint.")
    for marker in (
        "BeginTransactionAsync", "pg_advisory_xact_lock", "ReadReceiptAsync",
        "ReadEligibleAccountAsync", "InsertJournalAsync", "InsertJournalLineAsync",
        "FinalizeJournalAsync", "FinalizeDocumentAsync", "InsertReceiptAsync",
        "ReconcileAsync", "transaction.CommitAsync",
    ):
        require(marker in writer, f"PostgreSQL opening writer is missing {marker}.")
    require("IOpeningBalancePostingService, OpeningBalancePostingService" in registration,
            "Opening balance service is not registered in Accounting persistence composition.")

    for marker in (
        "PostgreSql18_opening_writer_is_balanced_idempotent_atomic_and_audited",
        "OpeningBalancePostingOutcome.Created",
        "OpeningBalancePostingOutcome.Replayed",
        "OpeningBalancePostingOutcome.IdempotencyConflict",
        "OpeningBalancePostingOutcome.OpeningAlreadyExists",
        "OpeningBalancePostingOutcome.PeriodUnavailable",
        "OpeningBalancePostingOutcome.AccountNotEligible",
        "TEST_INJECTED_OPENING_WRITE_FAILURE",
        "Task.WhenAll",
        "MDGSM_DISPOSABLE_TEST_DB",
    ):
        require(marker in integration, f"PostgreSQL 18 integration proof is missing {marker}.")
    for marker in (
        "opening_balance_documents",
        "opening_balance_account_eligibility",
        "migration_version=50",
        "posting_eligibility<>'BLOCKED'",
    ):
        require(marker in proof, f"Migration 0050 SQL proof is missing {marker}.")
    require("opening-balance-0050-proof.sql" in shell and "OpeningBalancePostgresIntegrationTests" in shell,
            "Finance 7D shell does not execute Migration 0050 SQL and writer proofs.")
    require("opening-balance-0050-proof.sql" in windows_migration and
            "OpeningBalancePostgresIntegrationTests" in windows_migration and
            "MDGSM_ACCOUNTING_TEST_CONNECTION_STRING" in windows_migration,
            "Windows PostgreSQL 18 migration runner does not execute the Migration 0050 schema and writer proofs.")
    require("MDGSM_ACCOUNTING_TEST_CONNECTION_STRING" in workflow and '"43|52"' in workflow,
            "PostgreSQL 18 Finance workflow lacks disposable integration connection or Migration 0050 history count.")
    require(migration_path in workflow, "Finance workflow does not trigger on Migration 0050 SQL changes.")

    row = next((line for line in registry.splitlines() if line.startswith("| 0050 |")), "")
    require("VERIFIED_DISPOSABLE" in row and "POSTGRESQL 18 LINUX + WINDOWS PASSED" in row and
            "PR #302" in row and "0724cff809c6ddad89d1d182eda02faaae6e54fc" in row,
            "Migration 0050 registry status is not synchronized with verified implementation state.")

    digest = hashlib.sha256((root / migration_path).read_bytes()).hexdigest()
    require(f"{digest}  {migration_path}" in manifest,
            "SHA256SUMS does not pin the exact Migration 0050 SQL bytes.")
    require(f"SQL SHA-256 `{digest}`" in row,
            "Migration registry does not pin the exact Migration 0050 SQL digest.")

    matrix = json.loads(read(root, "src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v1.json"))
    require(matrix.get("postingRelease") == "NOT_GRANTED" and
            matrix.get("runtimePostingEnabled") is False and
            matrix.get("acceptedPositivePostingRules") == 0,
            "Migration 0050 must not silently activate the global 7B Posting Release.")

    print(f"PASS: Migration 0050 opening-only contract and source checksum {digest}.")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:
        print(f"FAIL: Migration 0050 contract validation: {exc}")
        raise SystemExit(1)
