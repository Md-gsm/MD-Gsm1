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
lifecycle_proof_path = "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/chart-of-accounts-0039-proof.sql"
lifecycle_proof = read(lifecycle_proof_path)
coa0040_proof_path = "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/chart-of-accounts-0040-proof.sql"
coa0040_proof = read(coa0040_proof_path)
coa0044_proof_path = "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/chart-of-accounts-0044-canonical-features-proof.sql"
coa0044_proof = read(coa0044_proof_path)
coa0038_fixture = read("tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-0038-concurrency-first.sql")
coa0038_runner = read("scripts/ci/test_accounting_coa_0038.sh")
domain_gate_path = ROOT / "docs/modules/accounting/sources/MDG-COA-DOMAIN-GATE-017-ACCOUNT-CANONICAL-GATE-TESTS-001_v1.0.cs.txt"
domain_gate = read("docs/modules/accounting/sources/MDG-COA-DOMAIN-GATE-017-ACCOUNT-CANONICAL-GATE-TESTS-001_v1.0.cs.txt")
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
    "GRANT UPDATE (account_code) ON TABLE accounting.coa_account_registry TO mdgsm_schema_owner;",
    "evidence_status='OWNER_DECISION_RECORDED'",
    "COA-HEADER-NA-DOMAIN-RULE-0061",
    "('COA-HEADER-NA-DOMAIN-RULE-0061',1,'SOURCE_REFERENCE',",
    "MDG-COA-GATE-017",
    "d.postable IS FALSE",
    "d.direct_posting_allowed IS FALSE",
    "d.nature IS NULL",
    "d.normal_balance IS NULL",
    "CREATE TEMP TABLE _coa_header_0061_versions",
    "to_jsonb(d) || jsonb_build_object(",
    "s.source_ref='COA-HEADER-NA-DOMAIN-RULE-0061'",
    "s.source_kind='CONTROLLED_WORKPAPER'",
    "s.evidence_status='SOURCE_SNAPSHOT'",
    "'Nature','NormalBalance'",
    "'NOT_APPLICABLE','null'::jsonb,NULL",
    "accounting.coa_account_canonical_feature_evidence",
    "accounting.coa_account_canonical_field_evidence",
    "accounting.coa_account_channel_dispositions",
    "v_all_manual_blocked<>81",
    "v_all_auto_blocked<>81",
    "v_all_posting_blocked<>81",
    "v_definition_source_rows<>8",
    "v_feature_na_rows<>8",
    "v_domain_na_rows<>8",
):
    if token not in migration:
        raise SystemExit(f"Migration 0061 is missing required guard/invariant: {token}")

if "Nature/NormalBalance" not in migration or "No other Canonical attribute" not in migration:
    raise SystemExit("Migration 0061 must clearly bound its only Canonical semantic change.")
if "Under the separate executable Domain rule MDG-COA-GATE-017" not in migration:
    raise SystemExit("Migration 0061 must attribute Nature/NormalBalance N/A semantics to Domain Gate 017.")
if "Product Owner decision COA-HEADERS-OWNER-DECISION-002 §3 explicitly permits Nature and NormalBalance NOT_APPLICABLE" in migration:
    raise SystemExit("Migration 0061 definition_reason must not overstate the structural Owner Decision as N/A semantics.")

if "MDG-COA-GATE-017" not in domain_gate or "Active_nonpostable_header_can_mark_nature_and_normal_balance_not_applicable" not in domain_gate:
    raise SystemExit("Migration 0061 must use the existing executable Domain Gate 017 rule for N/A semantics.")

source_bytes = domain_gate_path.read_bytes()
source_sha256 = hashlib.sha256(source_bytes).hexdigest()
if f"'{source_sha256}',NULL," not in migration:
    raise SystemExit(f"Migration 0061 Domain Gate 017 source SHA-256 mismatch; exact working-tree SHA-256 is {source_sha256}.")
if "source_blob_sha IS NULL" not in proof:
    raise SystemExit("Migration 0061 Domain Gate 017 evidence must not rely on an unverified Git blob fingerprint.")

na_field_region = proof.split("SELECT count(*) INTO v_na_fields", 1)[1].split(
    "SELECT count(*) INTO v_na_features", 1
)[0]
na_feature_region = proof.split("SELECT count(*) INTO v_na_features", 1)[1].split(
    "SELECT count(*) INTO v_source_rows", 1
)[0]
for evidence_region, label in ((na_field_region, "Domain field"), (na_feature_region, "legacy feature")):
    for token in (
        "source_kind='CONTROLLED_WORKPAPER'",
        "source_evidence_status='SOURCE_SNAPSHOT'",
        "source_ref='COA-HEADER-NA-DOMAIN-RULE-0061'",
        "source_locator LIKE '%MDG-COA-GATE-017%'",
        "decision_ref IS NULL",
        "decision_version IS NULL",
    ):
        if token not in evidence_region:
            raise SystemExit(f"Migration 0061 {label} N/A proof does not match the Domain Gate 017 source contract: {token}")
if "source_ref='COA-HEADERS-OWNER-DECISION-002'" in na_feature_region or "source_locator LIKE '%§3%'" in na_field_region:
    raise SystemExit("Migration 0061 N/A proof must not attribute semantic N/A to the structural-header Owner Decision.")

header_posting_region = proof.split(
    "WHERE account_code IN ('1104','1106','1107','1108')", 2
)[-1].split("OR EXISTS (", 1)[0]
if "canonical_value IS DISTINCT FROM to_jsonb('false'::text)" not in proof:
    raise SystemExit("Migration 0061 must compare Boolean Canonical fields using the persisted JSON text contract.")
if "canonical_value<>'false'::jsonb" in proof:
    raise SystemExit("Migration 0061 proof must not compare a JSON string false as a JSON Boolean false.")

if "source_blob_sha IS NULL" not in proof or "decision_ref IS NULL" not in migration or "decision_version IS NULL" not in migration:
    raise SystemExit("Domain N/A evidence must not falsely attribute the N/A decision to COA-HEADERS-OWNER-DECISION-002.")
raise_diagnostic = re.search(
    r"RAISE EXCEPTION 'Migration 0061 proof failed:([^']*)',\s*(.*?)\s+USING ERRCODE='23514';",
    proof,
    re.DOTALL,
)
if raise_diagnostic is None:
    raise SystemExit("Migration 0061 baseline proof must retain its diagnostic RAISE statement.")
raise_arguments = [item.strip() for item in raise_diagnostic.group(2).split(",")]
if raise_diagnostic.group(1).count("%") != len(raise_arguments):
    raise SystemExit(
        "Migration 0061 diagnostic RAISE placeholder count must equal its argument count "
        f"({raise_diagnostic.group(1).count('%')} placeholders, {len(raise_arguments)} arguments)."
    )
if "v_source_decision" not in raise_arguments or "Domain-rule source references %" not in raise_diagnostic.group(1):
    raise SystemExit("Migration 0061 diagnostic must report the separate Domain Gate 017 source-reference count.")

for token in (
    "v_accounts<>81",
    "v_domain_rows<>2430",
    "v_feature_rows<>972",
    "v_targets<>4",
    "v_na_fields<>8",
    "v_na_features<>8",
    "v_source_rows<>8",
    "v_source_decision<>1",
    "v_current_channels<>162",
    "v_manual_blocked<>81",
    "v_auto_blocked<>81",
    "v_all_posting_blocked<>81",
    "v_manual_access_blocked<>81",
    "v_auto_access_blocked<>81",
    "RETURNED_SQLSTATE",
    "UPDATE accounting.coa_account_canonical_field_evidence",
    "DELETE FROM accounting.coa_account_canonical_feature_evidence",
    "pg_get_userbyid(p.proowner)",
    "accounting.coa_domain_field_guard_insert()",
    "has_column_privilege('mdgsm_schema_owner','accounting.coa_account_registry','account_code','UPDATE')",
    "tr_coa_account_registry_immutable",
    "has_column_privilege(\n                      'mdgsm_runtime','accounting.coa_account_registry',a.attname,'UPDATE')",
):
    if token not in proof:
        raise SystemExit(f"Migration 0061 PostgreSQL proof is missing invariant: {token}")

for token in (
    "CREATE FUNCTION accounting.coa_guard_header_na_feature_insert_0061()",
    "CREATE TRIGGER tr_coa_header_na_feature_insert_guard_0061",
    "CREATE FUNCTION accounting.coa_require_header_na_version_integrity_0061()",
    "CREATE CONSTRAINT TRIGGER tr_coa_header_na_version_integrity_0061",
    "SECURITY DEFINER",
    "NEW.feature_status IS DISTINCT FROM 'NOT_APPLICABLE'",
    "Summary-header Nature/NormalBalance must preserve Migration 0061 Domain Gate 017 NOT_APPLICABLE evidence.",
    "v_features<>12",
    "v_domain_fields<>30",
    "v_na_features<>2",
    "v_na_domain_fields<>2",
    "v_channels<>2",
    "v_blocked_channels<>2",
):
    if token not in migration:
        raise SystemExit(f"Migration 0061 is missing the persistent header N/A invariant: {token}")

for token in (
    "DO $header_na_downgrade$",
    "Summary-header Nature/NormalBalance must preserve Migration 0061 Domain Gate 017 NOT_APPLICABLE evidence.",
    "DO $header_na_missing_channel$",
    "SET CONSTRAINTS ALL IMMEDIATE",
):
    if token not in proof:
        raise SystemExit(f"Migration 0061 PostgreSQL proof is missing its negative append test: {token}")

for token in (
    "JOIN accounting.coa_account_definition_sources s",
    "JOIN accounting.coa_account_canonical_feature_evidence e",
    "JOIN accounting.coa_account_canonical_field_evidence e",
    "JOIN accounting.coa_account_channel_dispositions c",
    "e.feature_status,e.canonical_value",
    "e.source_ref,e.source_version,e.source_locator",
):
    if token not in coa0038_fixture:
        raise SystemExit(f"COA 0038 concurrency fixture does not carry forward complete immutable evidence: {token}")
if '"8|8|8|8|8"' not in coa0038_runner:
    raise SystemExit("COA 0038 runner must assert all current header N/A feature/Domain/source/channel invariants after commit.")


target_proof_region = proof.split("SELECT count(*) INTO v_targets", 1)[1].split(
    "SELECT count(*) INTO v_na_fields", 1
)[0]
if "definition_reason LIKE 'Migration 0061:%'" in target_proof_region:
    raise SystemExit("Migration 0061 current-state target proof must not depend on mutable definition_reason text.")
for token in (
    "n.definition_version=d.definition_version",
    "n.field_name='Nature'",
    "b.definition_version=d.definition_version",
    "b.field_name='NormalBalance'",
    "n.source_ref='COA-HEADER-NA-DOMAIN-RULE-0061'",
    "b.source_ref='COA-HEADER-NA-DOMAIN-RULE-0061'",
    "DO $domain_guard_acl$",
    "has_table_privilege('mdgsm_schema_owner','accounting.coa_account_registry','SELECT')",
    "has_column_privilege('mdgsm_schema_owner','accounting.coa_account_registry','account_code','UPDATE')",
    "tr_coa_account_registry_immutable",
    "has_table_privilege('mdgsm_runtime','accounting.coa_account_registry','UPDATE')",
):
    if token not in proof:
        raise SystemExit(f"Migration 0061 proof is missing the root-cause regression assertion: {token}")


if "DO $registry_update_immutability$" not in proof:
    raise SystemExit("Migration 0061 proof must exercise the registry immutability trigger after granting the narrow row-lock ACL.")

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
if ("VERIFIED_DISPOSABLE" not in registry_rows[0] or "PR #319" not in registry_rows[0] or
        "c9c0d2feb5fc5d357e3c6d76289615d9fbac9a5a" not in registry_rows[0] or "NO PRODUCTION APPLY" not in registry_rows[0]):
    raise SystemExit("Migration 0061 registry must reflect its merged, disposable-verified state without production apply.")

for path in (
    migration_path,
    proof_path,
    "scripts/ci/validate_accounting_coa_header_attributes_0061.py",
    "scripts/ci/test_accounting_coa_header_attributes_0061.sh",
    "scripts/ci/Test-AccountingCoa0061Checksum.ps1",
):
    if path not in finance_workflow:
        raise SystemExit(f"Finance 7D workflow must trigger on {path}.")

history_invariants = (
    "definition_version=6)<>6",
    "definition_version=7)<>1",
    "definition_version=5)<>75",
    "definition_version=6)<>5",
    "definition_version=7)<>1",
    "definitions)<>412",
    "definition_history)<>412",
    "IN (2,3,4,5,6,7)",
    "('1104'::varchar(6),7)",
    "('1106'::varchar(6),6)",
    "('1107'::varchar(6),6)",
    "('1108'::varchar(6),6)",
)
for token in history_invariants:
    if token not in lifecycle_proof:
        raise SystemExit(f"COA 0039 lifecycle proof misses final post-0061 history invariant: {token}")
if "<>408" in lifecycle_proof or "definition_version=6)<>3" in lifecycle_proof:
    raise SystemExit("COA 0039 proof still asserts the pre-0061 408-row / three-v6 history.")

coa0040_history_invariants = (
    "definition_version=6)<>7",
    "definition_version=7)<>1",
    "definitions)<>413",
    "definition_history)<>413",
    "definition_version=5)<>74",
    "definition_version=6)<>6",
    "definition_version=7)<>1",
    "('1101','1106','1107','1108','2101','5106')",
    "account_code='1104' AND definition_version<>7",
)
for token in coa0040_history_invariants:
    if token not in coa0040_proof:
        raise SystemExit(f"COA 0040 proof misses final post-0061 history invariant: {token}")
if "<>409" in coa0040_proof or "definition_version=6)<>4" in coa0040_proof or "definition_version=7)<>0" in coa0040_proof:
    raise SystemExit("COA 0040 proof still asserts the pre-0061 409-row/four-v6/no-v7 history.")
for token in (
    "definitions)<>413",
    "definition_history)<>413",
    "definition_version=6)<>7",
    "definition_version=7)<>1",
    "definition_version=5)<>74",
    "('1101','1106','1107','1108','2101','5106')",
):
    if token not in coa0040_proof:
        raise SystemExit(f"COA 0040 proof misses post-0039-concurrency history invariant: {token}")
if "post-0039-concurrency" not in coa0040_proof:
    raise SystemExit("COA 0040 proof must explain the additional committed 2101 concurrency version.")

for token in (
    "v_definitions<>251",
    "v_history<>413",
    "v_feature_rows<>3000",
    "v_feature_sets<>250",
    "v_migration61_feature_rows<>48",
    "v_migration61_feature_sets<>4",
    "v_migration61_feature_accounts<>4",
    "d.definition_reason LIKE 'Migration 0061:%'",
    "v_current_feature_rows<>972",
    "feature_status='NOT_APPLICABLE'",
    "source_ref='COA-HEADER-NA-DOMAIN-RULE-0061'",
    "source_locator LIKE '%MDG-COA-GATE-017%'",
    "v_5106_nature_verified<>1",
    "v_5106_normal_balance_verified<>1",
    "v_5106_lifecycle_active<>1",
    "COA 5106 diagnostic",
    "v_current_feature_rows<>972",
    "v_header_na_features<>8",
    "v_header_na_domain_rows<>8",
    "v_header_na_source_rows<>8",
    "v_header_channel_rows<>8",
    "v_header_blocked_channel_rows<>8",
    "v_unexpected_na_features<>0",
    "COA 0044 current-feature diagnostics",
):
    if token not in coa0044_proof:
        raise SystemExit(f"COA 0044 proof misses post-0061 history/feature invariant: {token}")
if "v_feature_rows<>3012" in coa0044_proof or "v_feature_sets<>251" in coa0044_proof:
    raise SystemExit("COA 0044 proof must not double-count the 0039 concurrency definition as a second Migration 0061 feature set.")
if "<>409" in coa0044_proof or "<>247" in coa0044_proof or "<>2952" in coa0044_proof or "<>246" in coa0044_proof:
    raise SystemExit("COA 0044 proof still contains pre-0061 cardinality assertions.")
if "v_definitions<>251" not in coa0044_proof or "v_history<>413" not in coa0044_proof:
    raise SystemExit("COA 0044 must retain the final immutable-definition and history cardinalities.")

if "validate_accounting_coa_header_attributes_0061.py" not in persons_workflow:
    raise SystemExit("Persons Module Gates must execute the Migration 0061 static validator.")

for content, label in ((runner, "Linux runner"), (windows, "Windows migration runner")):
    if "56|65" not in content or "coa-header-nature-balance-0061-proof.sql" not in content:
        raise SystemExit(f"{label} must use the final 56|65 migration chain and execute the exact PostgreSQL proof.")

if "test_accounting_coa_header_attributes_0061.sh" not in linux_finance:
    raise SystemExit("Finance Linux workflow must execute the Migration 0061 PostgreSQL proof.")
if "Test-AccountingCoa0061Checksum.ps1" not in windows:
    raise SystemExit("Windows migration workflow must run Migration 0061 checksum/replay rejection proof.")
if "56|65" not in windows_checksum or "migration_version=61" not in windows_checksum:
    raise SystemExit("Windows checksum proof must pin the exact Migration 0061 ledger row and final history.")

print("PASS: Migration 0061 Domain Gate 017 provenance, four-header N/A semantics, immutable source/definition evidence, 81-account channel fail-closed guards and Linux/Windows proof wiring.")
