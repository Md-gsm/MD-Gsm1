#!/usr/bin/env python3
"""Static integrity gate for Accounting COA Migration 0061."""
from __future__ import annotations

import argparse
import hashlib
import re
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("--repo-root", type=Path, default=Path(__file__).resolve().parents[2])
ROOT = parser.parse_args().repo_root.resolve()


def read(path: str) -> str:
    target = ROOT / path
    if not target.is_file():
        raise SystemExit(f"Migration 0061 validation failed: required file missing: {path}")
    return target.read_text(encoding="utf-8")


migration_path = "database/migrations/0061_accounting_coa_header_attributes.sql"
proof_path = "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-header-nature-balance-0061-proof.sql"
migration_file = ROOT / migration_path
migration = read(migration_path)
proof = read(proof_path)
runner = read("scripts/ci/test_accounting_coa_header_attributes_0061.sh")
windows = read("scripts/Invoke-PostgreSQL18WindowsMigrationTest.ps1")
windows_checksum = read("scripts/ci/Test-AccountingCoa0061Checksum.ps1")
linux_finance = read("scripts/ci/test_accounting_finance_7d.sh")
finance_workflow = read(".github/workflows/finance-7d-acceptance.yml")
persons_workflow = read(".github/workflows/persons-module-gates.yml")
registry = read("docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md")
manifest = read("SHA256SUMS.txt")

expected_accounts = ["1104", "1106", "1107", "1108"]
for code in expected_accounts:
    if f"'{code}'" not in migration:
        raise SystemExit(f"Migration 0061 is missing approved header {code}.")

for token in (
    "COA-HEADERS-OWNER-DECISION-002",
    "evidence_status='OWNER_DECISION_RECORDED'",
    "d.postable IS FALSE",
    "d.direct_posting_allowed IS FALSE",
    "d.nature IS NULL",
    "d.normal_balance IS NULL",
    "CREATE TEMP TABLE _coa_header_0061_versions",
    "to_jsonb(d) || jsonb_build_object(",
    "s.attribute_name IN ('nature','normal_balance')",
    "s.source_ref='COA-HEADERS-OWNER-DECISION-002'",
    "WHERE NOT (",
    "'Nature','NormalBalance'",
    "'NOT_APPLICABLE','null'::jsonb,NULL",
    "accounting.coa_account_canonical_feature_evidence",
    "accounting.coa_account_canonical_field_evidence",
    "accounting.coa_account_channel_dispositions",
    "v_all_manual_blocked<>81",
    "v_all_auto_blocked<>81",
    "v_all_posting_blocked<>81",
    "ON CONFLICT DO NOTHING",
):
    if token not in migration:
        raise SystemExit(f"Migration 0061 is missing required guard/invariant: {token}")

if "Nature/NormalBalance" not in migration or "No other Canonical attribute" not in migration:
    raise SystemExit("Migration 0061 must clearly bound its only Canonical semantic change.")

for token in (
    "v_accounts<>81",
    "v_domain_rows<>2430",
    "v_feature_rows<>972",
    "v_targets<>4",
    "v_na_fields<>8",
    "v_na_features<>8",
    "v_source_rows<>8",
    "v_current_channels<>162",
    "v_manual_blocked<>81",
    "v_auto_blocked<>81",
    "v_all_posting_blocked<>81",
    "v_manual_access_blocked<>81",
    "v_auto_access_blocked<>81",
    "RETURNED_SQLSTATE",
    "UPDATE accounting.coa_account_canonical_field_evidence",
    "DELETE FROM accounting.coa_account_canonical_feature_evidence",
):
    if token not in proof:
        raise SystemExit(f"Migration 0061 PostgreSQL proof is missing invariant: {token}")

digest = hashlib.sha256(migration_file.read_bytes()).hexdigest()
manifest_rows = re.findall(
    r"^([0-9a-f]{64})  " + re.escape(migration_path) + r"$",
    manifest,
    flags=re.MULTILINE,
)
registry_rows = [line for line in registry.splitlines() if line.startswith("| 0061 |")]
if manifest_rows != [digest]:
    raise SystemExit("Migration 0061 must have exactly one matching SHA256SUMS.txt entry.")
if len(registry_rows) != 1 or f"SQL SHA-256 `{digest}`" not in registry_rows[0]:
    raise SystemExit("Migration 0061 registry must have exactly one matching SHA-256 row.")
if "AUTHORIZED_IN_PR" not in registry_rows[0]:
    raise SystemExit("Migration 0061 registry must remain AUTHORIZED_IN_PR until exact-head proof and review pass.")

for path in (
    migration_path,
    proof_path,
    "scripts/ci/validate_accounting_coa_header_attributes_0061.py",
    "scripts/ci/test_accounting_coa_header_attributes_0061.sh",
    "scripts/ci/Test-AccountingCoa0061Checksum.ps1",
):
    if path not in finance_workflow:
        raise SystemExit(f"Finance 7D workflow must trigger on {path}.")

if "validate_accounting_coa_header_attributes_0061.py" not in persons_workflow:
    raise SystemExit("Persons Module Gates must execute the Migration 0061 static validator.")

for content, label in ((runner, "Linux runner"), (windows, "Windows migration runner")):
    if "52|61" not in content or "coa-header-nature-balance-0061-proof.sql" not in content:
        raise SystemExit(f"{label} must use the final 52|61 migration chain and execute the exact PostgreSQL proof.")

if "test_accounting_coa_header_attributes_0061.sh" not in linux_finance:
    raise SystemExit("Finance Linux workflow must execute the Migration 0061 PostgreSQL proof.")
if "Test-AccountingCoa0061Checksum.ps1" not in windows:
    raise SystemExit("Windows migration workflow must run Migration 0061 checksum/replay rejection proof.")
if "52|61" not in windows_checksum or "migration_version=61" not in windows_checksum:
    raise SystemExit("Windows checksum proof must pin the exact Migration 0061 ledger row and final history.")

print("PASS: Migration 0061 four-header N/A semantics, immutable source/definition evidence, 81-account channel fail-closed guards and Linux/Windows proof wiring.")
