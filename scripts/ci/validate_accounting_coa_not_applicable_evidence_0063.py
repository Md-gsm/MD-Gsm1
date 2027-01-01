#!/usr/bin/env python3
"""Static integrity gate for Accounting Migration 0063 NOT_APPLICABLE evidence."""
from __future__ import annotations

import argparse
import hashlib
import re
from pathlib import Path


def fail(message: str) -> None:
    raise SystemExit(f"Accounting COA Migration 0063 validation failed: {message}")


def read(root: Path, relative: str) -> str:
    path = root / relative
    if not path.is_file():
        fail(f"required file missing: {relative}")
    return path.read_text(encoding="utf-8")


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--repo-root", type=Path, default=Path(__file__).resolve().parents[2])
    args = parser.parse_args()
    root = args.repo_root.resolve()

    migration_path = "database/migrations/0063_accounting_coa_not_applicable_evidence_guard.sql"
    proof_path = "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-not-applicable-evidence-0063-proof.sql"
    header_proof_path = "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-header-nature-balance-0061-proof.sql"
    runner_path = "scripts/ci/test_accounting_coa_not_applicable_evidence_0063.sh"
    migration = read(root, migration_path)
    proof = read(root, proof_path)
    header_proof = read(root, header_proof_path)
    manual_proof = read(root, "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/manual-journal-lifecycle-0057-proof.sql")
    for token in (
        "field=EffectiveTo",
        "field=ChangeRequestReference",
        "field=TaxModeConstraint",
        "field=RecognitionRule",
        "hierarchy_source_ref",
        "subledger_source_ref",
        "Migration 0046 immutable subledger contract ",
    ):
        if token not in manual_proof:
            fail(f"Manual Journal 0057 disposable fixture is missing exact 0063 N/A source lineage: {token}")
    carry_forward_proofs = [
        "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-0037-concurrency-first.sql",
        "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-0038-concurrency-first.sql",
        "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-0039-concurrency-first.sql",
        "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-conflict-resolution-0062-concurrency-first.sql",
        "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-conflict-resolution-evidence-0062-proof.sql",
        "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/chart-of-accounts-0040-proof.sql",
        header_proof_path,
    ]
    for carry_path in carry_forward_proofs:
        if "Migration 0063 projection: unsupported legacy EffectiveTo N/A remains blocked." not in read(root, carry_path):
            fail(f"{carry_path} must carry unsupported legacy EffectiveTo N/A forward as BLOCKED.")
    runner = read(root, runner_path)
    manifest = read(root, "SHA256SUMS.txt")
    registry = read(root, "docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md")
    finance_runner = read(root, "scripts/ci/test_accounting_finance_7d.sh")
    windows_runner = read(root, "scripts/Invoke-PostgreSQL18WindowsMigrationTest.ps1")
    finance_workflow = read(root, ".github/workflows/finance-7d-acceptance.yml")
    o20_workflow = read(root, ".github/workflows/o20-database-security.yml")
    persons_workflow = read(root, ".github/workflows/persons-module-gates.yml")
    csproj = read(root, "src/BuildingBlocks/MDGsm.Infrastructure/MDGsm.Infrastructure.csproj")
    statement_tests = read(root, "tests/MDGsm.Domain.Tests/DatabaseMigrationRunnerStatementSplitterTests.cs")

    if not migration.startswith("-- MD-Gsm Accounting Migration 0063\n-- MDGSM_EXECUTION_SCOPE: DISPOSABLE_ONLY"):
        fail("Migration 0063 must be explicitly disposable-only in its first two lines.")
    if "CREATE FUNCTION accounting.coa_domain_na_evidence_is_authoritative_0063(" not in migration:
        fail("The exact field/account/version N/A verifier is missing.")
    if "CREATE FUNCTION accounting.coa_domain_na_field_guard_0063()" not in migration:
        fail("The BEFORE INSERT N/A guard function is missing.")
    if "CREATE TRIGGER tr_coa_domain_field_na_guard_0063" not in migration:
        fail("The N/A guard trigger is not attached to immutable Domain evidence.")
    if "pg_advisory_xact_lock(hashtext(NEW.account_code),370037)" not in migration:
        fail("The new guard must share the exact AccountDefinition advisory lock.")
    for token in (
        "p_account_code", "p_definition_version", "p_field_name",
        "coa_account_hierarchy_sources", "parent_node_kind='GROUP'",
        "coa_current_subledger_contracts", "sl.contract_status='CONTROL_ONLY'",
        "sl.subledger_type='AGGREGATE_CONTROL'",
        "sl.reconciliation_method='AGGREGATE_ONLY_NO_DIRECT_SUBLEDGER'",
        "cardinality(COALESCE(sl.required_dimensions,ARRAY[]::text[]))=0",
        "|| sl.account_code || '/v' || sl.contract_version::text",
        "COA-HEADER-NA-DOMAIN-RULE-0061", "COA-HEADERS-OWNER-DECISION-002",
        "evidence_status='OWNER_DECISION_RECORDED'",
        "p_source_evidence_status NOT IN ('VERIFIED_SOURCE_FACT','OWNER_DECISION_REFERENCE')",
        "p_source_evidence_status='SOURCE_SNAPSHOT'",
        "CREATE OR REPLACE VIEW accounting.coa_current_account_canonical_fields",
        "e.source_evidence_status IN ('UNRESOLVED','PROPOSAL_ONLY','SOURCE_SNAPSHOT')",
        "field_status='BLOCKED'",
        "No Posting", "NO PRODUCTION APPLY",
    ):
        if token not in migration:
            fail(f"Migration is missing required N/A evidence invariant: {token}")
    if re.search(r"(?im)^\s*(INSERT|UPDATE|DELETE|TRUNCATE)\s+INTO?\b", migration):
        fail("Migration 0063 must not backfill or rewrite immutable 0060/0062 evidence.")
    if re.search(r"(?im)^\s*GRANT\s+", migration):
        fail("Migration 0063 must not widen Runtime privileges.")
    if "posting_eligibility<>'BLOCKED'" not in migration or "postable IS TRUE" not in migration or "direct_posting_allowed IS TRUE" not in migration:
        fail("Migration 0063 must preserve the Posting fail-closed boundary.")

    for token in (
        "v_raw_na<>157", "v_valid_parent<>61", "v_valid_dimensions<>7",
        "v_valid_header<>8", "v_unsupported_effective_to<>81",
        "v_projected_blocked_effective_to<>81", "v_projected_na<>76",
        "v_blocked_accounts<>81", "v_events<>39", "v_triggers<>2",
    ):
        if token not in migration:
            fail(f"Migration verification is missing baseline count: {token}")

    for token in (
        "PostgreSQL 18", "MDGSM_DISPOSABLE_TEST_DB", "positive_routes",
        "negative_routes", "ParentAccountId", "Dimensions", "EffectiveTo",
        "SOURCE_SNAPSHOT", "PROPOSAL_ONLY", "OWNER_DECISION_REFERENCE",
        "unique_violation", "exact authoritative evidence",
        "Migration 0063:", "TRUNCATE", "Runtime least-privilege",
        "ROLLBACK",
    ):
        if token not in proof:
            fail(f"PostgreSQL proof is missing required positive/negative case: {token}")

    if '"55|65"' not in runner or "migration_version=63" not in runner or proof_path not in runner:
        fail("Linux runner must pin exact disposable history 55|65, migration 63 checksum and the PostgreSQL proof.")
    if "validate_accounting_coa_not_applicable_evidence_0063.py" not in runner:
        fail("Linux runner must execute the static Migration 0063 validator.")
    if runner_path not in finance_runner:
        fail("Finance 7D runner does not execute Migration 0063 PostgreSQL proof.")
    if (finance_runner.index(runner_path) > finance_runner.index("bash scripts/ci/test_accounting_manual_journal_0057.sh")
            or finance_runner.index(runner_path) > finance_runner.index("bash scripts/ci/test_accounting_coa_conflict_resolution_0062.sh")):
        fail("Migration 0063 baseline proof must run before stateful Manual/0062 fixtures append new account-definition versions.")
    if migration_path not in finance_workflow or proof_path not in finance_workflow:
        fail("Finance 7D workflow does not trigger on Migration 0063 SQL and proof.")
    if migration_path not in o20_workflow or proof_path not in o20_workflow:
        fail("O-20 workflow does not trigger on Migration 0063 SQL and proof.")
    if "validate_accounting_coa_not_applicable_evidence_0063.py" not in persons_workflow or "test_accounting_coa_not_applicable_evidence_0063.sh" not in persons_workflow:
        fail("Persons Module Gates do not execute the Migration 0063 validator and PostgreSQL proof.")
    if ("Test-AccountingCoa0063Checksum.ps1" not in windows_runner
            or (proof_path not in windows_runner and proof_path.replace("/", chr(92)) not in windows_runner)):
        fail("Windows PostgreSQL 18 runner does not execute Migration 0063 checksum/replay and proof.")
    if "EmbeddedResource Include=" not in csproj or "migrations" not in csproj or "0063_accounting_coa_not_applicable_evidence_guard.sql" in csproj.split("Exclude=",1)[-1].split(">",1)[0]:
        fail("Migration 0063 must be embedded in the application migration runner.")
    if "Migration_0063_is_embedded_with_disposable_only_execution_scope" not in statement_tests:
        fail("Migration runner statement-splitter tests must pin 0063 as disposable-only.")

    manifest_entries: dict[str, str] = {}
    for line in manifest.splitlines():
        match = re.fullmatch(r"([0-9a-f]{64})  (.+)", line)
        if match:
            manifest_entries[match.group(2)] = match.group(1)

    for line in registry.splitlines():
        if not line.startswith("|"):
            continue
        path_match = re.search(r"`(database/migrations/[^`]+\.sql)`", line)
        digest_match = re.search(r"SQL SHA-256 `([0-9a-f]{64})`", line)
        if not path_match or not digest_match:
            continue
        registered_path = path_match.group(1)
        manifest_digest = manifest_entries.get(registered_path)
        if manifest_digest is None or manifest_digest != digest_match.group(1):
            fail(f"Migration registry SHA-256 is not pinned to the source manifest: {registered_path}")

    digest = sha256(root / migration_path)
    rows = re.findall(r"^([0-9a-f]{64})  " + re.escape(migration_path) + r"$", manifest, re.MULTILINE)
    if rows != [digest]:
        fail("SHA256SUMS must contain exactly the current Migration 0063 SQL digest.")
    registry_rows = [line for line in registry.splitlines() if line.startswith("| 0063 |")]
    if (len(registry_rows) != 1 or digest not in registry_rows[0]
            or "VERIFIED_DISPOSABLE" not in registry_rows[0]
            or "PR #333" not in registry_rows[0]
            or "mrdeljoe4" not in registry_rows[0]
            or "NO PRODUCTION APPLY" not in registry_rows[0]
            or "fd0ddd69f31f69fc799f422b87d565e154db2859" not in registry_rows[0]):
        fail("Migration registry must contain the exact verified-disposable 0063 SQL digest, merged PR #333, independent review and non-production boundary.")

    for path, expected in (
        ("database/migrations/0060_accounting_coa_domain_field_evidence.sql",
         "0aa67c899ad1e27207b7e9d74a0030a7ba73ffa6b6a7b96af43aab266ddf7dd5"),
        ("database/migrations/0062_accounting_coa_conflict_resolution_evidence.sql",
         "23624d6ec6a070c897e54d68fb6b6d5c8e759c1d34b575f974bc30550defd381"),
    ):
        actual = sha256(root / path)
        if actual != expected:
            fail(f"Previously accepted migration source changed: {path}")

    print(f"PASS: Migration 0063 SQL SHA-256 {digest}; exact N/A guard routes, legacy projection quarantine, PostgreSQL 18 proof and Linux/Windows/Finance/O-20/Persons wiring.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
