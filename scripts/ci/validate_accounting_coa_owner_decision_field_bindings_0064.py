#!/usr/bin/env python3
"""Static integrity gate for Accounting Migration 0064 exact Owner field bindings."""
from __future__ import annotations

import argparse
import hashlib
import re
from pathlib import Path


def fail(message: str) -> None:
    raise SystemExit(f"Accounting COA Migration 0064 validation failed: {message}")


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

    migration_path = "database/migrations/0064_accounting_coa_owner_decision_field_bindings.sql"
    proof_path = "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-owner-decision-field-bindings-0064-proof.sql"
    runner_path = "scripts/ci/test_accounting_coa_owner_decision_field_bindings_0064.sh"
    migration = read(root, migration_path)
    proof = read(root, proof_path)
    runner = read(root, runner_path)
    runtime_grants = read(root, "database/operations/accounting-first-run-runtime-role-grants.sql")

    if not migration.startswith("-- MD-Gsm Accounting Migration 0064\n-- MDGSM_EXECUTION_SCOPE: DISPOSABLE_ONLY"):
        fail("Migration 0064 must be explicitly disposable-only in its first two lines.")
    for token in (
        "CREATE TABLE accounting.coa_owner_decision_field_bindings",
        "CREATE TABLE accounting.coa_account_class_vocabulary",
        "FOREIGN KEY (account_code,definition_version)",
        "accounting.coa_conflict_resolution_evidence",
        "accounting.coa_decision_evidence",
        "pg_advisory_xact_lock(hashtext(NEW.account_code),370037)",
        "v_current_definition_version IS DISTINCT FROM NEW.definition_version",
        "v_registry_account_id IS DISTINCT FROM NEW.account_id",
        "v_resolution_status NOT IN",
        "v_decision_status<>'OWNER_DECISION_RECORDED'",
        "v_source_locator IS DISTINCT FROM NEW.source_locator",
        "field_status NOT IN ('UNRESOLVED','BLOCKED')",
        "binding_effect='REFERENCE_ONLY'",
        "CREATE TRIGGER tr_coa_owner_decision_field_binding_immutable_0064",
        "CREATE TRIGGER tr_coa_owner_decision_field_binding_no_truncate_0064",
        "CREATE TRIGGER tr_coa_account_class_vocabulary_immutable_0064",
        "CREATE TRIGGER tr_coa_account_class_vocabulary_no_truncate_0064",
        "CREATE VIEW accounting.coa_current_account_class_vocabulary",
        "REVOKE ALL ON TABLE",
        "REVOKE ALL ON FUNCTION accounting.coa_owner_decision_field_binding_reject_mutation_0064() FROM PUBLIC",
        "architecture_decision_ref",
        "v_architecture_status",
        "separate SHA-pinned Architecture decision",
        "ORDER BY class_code,definition_version DESC",
        "NO PRODUCTION APPLY",
    ):
        if token not in migration:
            fail(f"Migration 0064 is missing the required invariant: {token}")

    forbidden_dml = re.compile(
        r"(?im)^\s*(?:INSERT\s+INTO|UPDATE|DELETE\s+FROM|TRUNCATE)\s+"
        r"accounting\.(?:coa_account_canonical_field_evidence|coa_account_definitions|"
        r"coa_owner_decision_field_bindings|coa_account_class_vocabulary)\b"
    )
    if forbidden_dml.search(migration):
        fail("Migration 0064 must not seed evidence, mutate existing Canonical records, or create Owner approvals.")

    # Exercise the guard itself so a future regex regression cannot silently disable it.
    for forbidden_statement in (
        "INSERT INTO accounting.coa_account_canonical_field_evidence (account_code) VALUES ('110701')",
        "UPDATE accounting.coa_account_definitions SET title_fa='changed'",
        "DELETE FROM accounting.coa_owner_decision_field_bindings WHERE binding_id=1",
        "TRUNCATE accounting.coa_account_class_vocabulary",
    ):
        if not forbidden_dml.search(forbidden_statement):
            fail("Forbidden DML guard does not recognize: " + forbidden_statement.split()[0] + " accounting object.")

    for token in (
        "PostgreSQL 18",
        "MDGSM_DISPOSABLE_TEST_DB",
        "110701",
        "AccountClass",
        "REFERENCE_ONLY",
        "latest immutable AccountDefinition version",
        "Source locator is exact",
        "UPDATE",
        "DELETE",
        "TRUNCATE",
        "81 AccountClass rows",
        "39",
        "ROLLBACK",
    ):
        if token not in proof:
            fail(f"PostgreSQL proof is missing required positive/negative case: {token}")

    for token in (
        'history=',
        '55|64',
        "migration_version=64",
        "server_major",
        "validate_accounting_coa_owner_decision_field_bindings_0064.py",
        "name or checksum mismatch",
        "newlyApplied=0;",
    ):
        if token not in runner:
            fail(f"Linux PostgreSQL runner is missing a required migration/replay check: {token}")

    for token in (
        "accounting.coa_current_account_class_vocabulary",
        "GRANT SELECT ON TABLE accounting.coa_current_account_class_vocabulary TO mdgsm_runtime;",
        "has_table_privilege(current_user, 'accounting.coa_current_account_class_vocabulary', 'SELECT')",
        "has_table_privilege(current_user, 'accounting.coa_account_class_vocabulary', 'SELECT')",
        "has_table_privilege(current_user, 'accounting.coa_owner_decision_field_bindings', 'SELECT')",
    ):
        if token not in runtime_grants:
            fail(f"Runtime AccountClass ACL is missing required bounded grant/denial: {token}")
    if re.search(r"(?is)GRANT\s+(?:INSERT|UPDATE|DELETE|TRUNCATE|ALL)\s+ON\s+(?:TABLE\s+)?[^;]*coa_current_account_class_vocabulary", runtime_grants):
        fail("Runtime AccountClass projection must remain SELECT-only.")

    registry = read(root, "docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md")
    manifest = read(root, "SHA256SUMS.txt")
    finance_runner = read(root, "scripts/ci/test_accounting_finance_7d.sh")
    finance_workflow = read(root, ".github/workflows/finance-7d-acceptance.yml")
    o20_workflow = read(root, ".github/workflows/o20-database-security.yml")
    persons_workflow = read(root, ".github/workflows/persons-module-gates.yml")
    windows_runner = read(root, "scripts/Invoke-PostgreSQL18WindowsMigrationTest.ps1")
    windows_checksum = read(root, "scripts/ci/Test-AccountingCoa0064Checksum.ps1")
    statement_tests = read(root, "tests/MDGsm.Domain.Tests/DatabaseMigrationRunnerStatementSplitterTests.cs")
    resource_tests = read(root, "tests/MDGsm.Domain.Tests/Persons/MigrationResourceTests.cs")
    csproj = read(root, "src/BuildingBlocks/MDGsm.Infrastructure/MDGsm.Infrastructure.csproj")

    if runner_path not in finance_runner:
        fail("Finance 7D runner does not execute the Migration 0064 PostgreSQL proof.")
    for content, label in ((finance_workflow, "Finance 7D workflow"), (o20_workflow, "O-20 workflow")):
        for token in (migration_path, proof_path, runner_path,
                      "validate_accounting_coa_owner_decision_field_bindings_0064.py",
                      "Test-AccountingCoa0064Checksum.ps1"):
            if token not in content:
                fail(f"{label} does not trigger on or reference {token}.")
    if "validate_accounting_coa_owner_decision_field_bindings_0064.py" not in persons_workflow:
        fail("Persons Module Gates must run the Migration 0064 static validator.")
    if runner_path not in persons_workflow or proof_path not in runner:
        fail("Persons Module Gates must execute the Migration 0064 PostgreSQL proof through the shared runner.")
    if "accountingCoa0064Validator" not in windows_runner:
        fail("Windows PostgreSQL 18 runner is not wired to Migration 0064.")
    if "Test-AccountingCoa0064Checksum.ps1" not in windows_runner or "55|64" not in windows_checksum:
        fail("Windows PostgreSQL 18 exact checksum/replay proof is missing.")
    if "coa-owner-decision-field-bindings-0064-proof.sql" not in windows_checksum:
        fail("Windows checksum proof does not execute the 0064 PostgreSQL assertion file.")
    if "Migration_0064_is_embedded_with_disposable_only_execution_scope" not in statement_tests:
        fail("Migration runner tests must embed Migration 0064 as disposable-only.")
    if "Migration_0064_is_implemented_as_reference_only_and_preserves_the_owner_approval_boundary" not in resource_tests:
        fail("Migration resource tests must assert the implemented 0064 SQL file and registry checksum.")
    if "..\\..\\..\\database\\migrations\\**\\*.sql" not in csproj:
        fail("The application migrator no longer embeds the database migration wildcard.")
    exclude_part = csproj.split("Exclude=", 1)[-1].split(">", 1)[0] if "Exclude=" in csproj else ""
    if "0064_accounting_coa_owner_decision_field_bindings.sql" in exclude_part:
        fail("Migration 0064 must not be excluded from application migrator resources.")

    registry_rows = [line for line in registry.splitlines() if line.startswith("| 0064 |")]
    if (len(registry_rows) != 1 or digest not in registry_rows[0]
            or "VERIFIED_DISPOSABLE" not in registry_rows[0]
            or "PR #336" not in registry_rows[0]
            or "PR #337" not in registry_rows[0]
            or "mrdeljoe4" not in registry_rows[0]
            or "NO PRODUCTION APPLY" not in registry_rows[0]
            or "6f8f702355e7b54d14a93f18eac8979e091ac317" not in registry_rows[0]):
        fail("Migration registry must contain exact verified-disposable 0064 implementation and AccountClass reader review evidence.")

    manifest_entries: dict[str, str] = {}
    for line in manifest.splitlines():
        match = re.fullmatch(r"([0-9a-f]{64})  (.+)", line)
        if match:
            manifest_entries[match.group(2)] = match.group(1)

    digest = sha256(root / migration_path)
    if manifest_entries.get(migration_path) != digest:
        fail("SHA256SUMS.txt must contain the exact Migration 0064 SQL SHA-256.")
    row_digest = re.search(r"SQL SHA-256 `([0-9a-f]{64})`", registry_rows[0])
    if row_digest is None or row_digest.group(1) != digest:
        fail("Migration registry SHA-256 does not match the current 0064 SQL bytes.")

    print(f"PASS: Migration 0064 exact owner bindings, empty controlled AccountClass vocabulary, immutability, no Canonical promotion and fail-closed boundary; SQL SHA-256 {digest}.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
