#!/usr/bin/env python3
from __future__ import annotations

import argparse
import hashlib
import json
import re
from pathlib import Path

PRIMARY = "src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs"
SUPPLEMENTAL = "src/Modules/Accounting/Domain/CoaStage1RemainingActivationDecisionCatalog.cs"
REGISTRY = "docs/modules/accounting/MDG-ACC-CONFLICT-REGISTRY-001_v0.1.md"
MATRIX = "src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json"
TEST_REGISTRY = "docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md"
INTEGRATED = "docs/finance/workpapers/p4h/integration/MDG-WP06-7B-7C-7D-INTEGRATED-001_v0.7.md"
MIGRATIONS = "docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md"

REQUIRED_FIELDS = (
    "**حساب/رویداد مرتبط:**",
    "**منبع اول:**",
    "**منبع دوم:**",
    "**تصمیم معتبر:**",
    "**اصلاح موردنیاز:**",
    "**فایل‌های متأثر:**",
    "**Migrationهای متأثر/مرجع:**",
    "**آزمون اثبات رفع:**",
    "**وضعیت نهایی:**",
)


def fail(message: str) -> None:
    raise SystemExit(f"FAIL: {message}")


def read(root: Path, relative: str) -> str:
    path = root / relative
    if not path.is_file():
        fail(f"Required audit source is missing: {relative}")
    return path.read_text(encoding="utf-8")


def catalog_ids(text: str) -> list[str]:
    return re.findall(r'\bEntry\(\s*"([^"]+)"', text)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--repo-root", type=Path, default=Path.cwd())
    args = parser.parse_args()
    root = args.repo_root.resolve()

    primary = catalog_ids(read(root, PRIMARY))
    supplemental = catalog_ids(read(root, SUPPLEMENTAL))
    source_ids = primary + supplemental
    if len(primary) != 21 or len(supplemental) != 12 or len(source_ids) != 33:
        fail(f"Domain catalog counts drifted: primary={len(primary)}, supplemental={len(supplemental)}; expected 21+12=33.")
    if len(set(source_ids)) != 33:
        fail("Domain catalog contains duplicate ConflictIds.")

    registry = read(root, REGISTRY)
    headings = re.findall(r"^### ([A-Z0-9][A-Z0-9-]+)\s*$", registry, re.M)
    if len(headings) != 40 or len(set(headings)) != 40:
        fail(f"Conflict Registry must contain exactly 40 unique records (33 Domain + 7 cross-layer); found {len(headings)}.")
    missing = sorted(set(source_ids) - set(headings))
    unexpected = sorted(set(headings) - set(source_ids))
    if missing:
        fail("Registry omits Domain catalog ConflictIds: " + ", ".join(missing))
    required_external = {
        "COA-ACCOUNTCLASS-VOCAB-330",
        "COA-TAX-SCOPE-OWNERSHIP-331",
        "FIN-CROSSMODULE-ACCEPTANCE-332",
        "FIN-DOC-STALE-0062-STATUS",
        "FIN-SCOPE-7C-81-001",
        "FIN-7D-EVIDENCE-67-001",
        "FIN-MIGRATION-STATUS-0063-0064",
    }
    if not required_external.issubset(set(headings)):
        fail("Registry is missing required cross-layer findings: " + ", ".join(sorted(required_external - set(headings))))
    if unexpected != sorted(required_external):
        fail("Registry has unclassified records beyond the 33 Domain IDs and seven controlled cross-layer findings: " + ", ".join(unexpected))

    for index, record_id in enumerate(headings):
        start = registry.index(f"### {record_id}")
        end = registry.find("\n### ", start + 5)
        section = registry[start:] if end < 0 else registry[start:end]
        for field in REQUIRED_FIELDS:
            if field not in section:
                fail(f"{record_id} is missing required Registry field {field}")

    matrix = json.loads(read(root, MATRIX))
    events = matrix.get("events", [])
    required_fields = matrix.get("requiredFields", [])
    if matrix.get("expectedEventCount") != 39 or len(events) != 39:
        fail("7B must contain exactly 39 Financial Events.")
    if len(required_fields) != 31:
        fail("7B must preserve exactly 31 required event fields.")
    for event in events:
        if event.get("postingEligibility") != "BLOCKED":
            fail(f"{event.get('eventCode')} is not Posting-blocked.")
        if event.get("acceptedPositivePostingRule") is not False or event.get("postingRuleId") is not None:
            fail(f"{event.get('eventCode')} unexpectedly has a positive Posting Rule.")
        if len(event.get("fields", {})) != 31:
            fail(f"{event.get('eventCode')} does not contain 31 field dispositions.")
        lines = event.get("lines", [])
        if len(lines) != 2 or any(line.get("status") != "BLOCKED" or line.get("accountCode") is not None for line in lines):
            fail(f"{event.get('eventCode')} has an assigned/unblocked Debit/Credit line.")

    test_registry = read(root, TEST_REGISTRY)
    test_ids = re.findall(r'^\|\s*((?:MDG-FIN-GATE|MDG-COA-GATE)-\d{3}|MDG-FIN-(?:ATOMIC|IDEM|REV|PERIOD|COA|TAX|SUBLEDGER|IMEI)-\d{3})\s*\|', test_registry, re.M)
    if len(test_ids) != 67 or len(set(test_ids)) != 67:
        fail(f"7D registry must contain exactly 67 unique Test IDs; found {len(test_ids)}.")

    integrated = read(root, INTEGRATED)
    if "Migration 0062 remains PROPOSED pending formal WG-0 reservation" not in integrated:
        fail("Expected historical stale 0062 statement was not found; re-audit the supersession check.")
    if "FIN-DOC-STALE-0062-STATUS" not in registry:
        fail("Registry must explicitly supersede the stale integrated-workpaper 0062 status.")

    migration_registry = read(root, MIGRATIONS)
    for version in ("0062", "0063", "0064"):
        if not re.search(rf"^\| {version} \|", migration_registry, re.M):
            fail(f"Migration registry row {version} is missing.")
    for version, pr_number in (("0062", None), ("0063", "#333"), ("0064", "#336")):
        row_match = re.search(rf"^\| {version} \|([^\n]+)", migration_registry, re.M)
        if row_match is None:
            fail(f"Migration registry row {version} is missing.")
        row = row_match.group(1)
        if "VERIFIED_DISPOSABLE" not in row or "NO PRODUCTION APPLY" not in row:
            fail(f"Migration {version} must be VERIFIED_DISPOSABLE and explicitly non-production.")
        if pr_number and (pr_number not in row or "mrdeljoe4" not in row):
            fail(f"Migration {version} must cite its merged PR and independent reviewer evidence.")

    required_runs = {
        "0063": ("#11736", "#9989", "#8205", "#3884", "#4081", "#2848", "#3754", "#1856", "#7911"),
        "0064": ("#8254", "#4125", "#3875", "#3928", "#1955", "#2892", "#7958", "#10165", "#11818", "#337", "#8269", "#4137", "#2904", "#1980", "#3940", "#3899", "#7971", "#10190", "#11839"),
    }
    for version, run_ids in required_runs.items():
        row = re.search(rf"^\| {version} \|([^\n]+)", migration_registry, re.M).group(1)
        if any(run_id not in row for run_id in run_ids):
            fail(f"Migration {version} exact-head Linux/Windows/Finance 7D proof references are incomplete.")
    row_64 = re.search(r"^\| 0064 \|([^\n]+)", migration_registry, re.M).group(1)
    if "fbdf2a37da53bd54ceed571228514dac38fdc505" not in row_64 or "mrdeljoe4" not in row_64:
        fail("PR #337 AccountClass reader exact-head independent review evidence is missing.")

    backup_path = "docs/data/backups/MIGRATION_SEQUENCE_REGISTRY_FA_20270101T194453Z_PRE-0063-0064-STATUS-RECONCILIATION.txt"
    backup_meta_path = backup_path + ".meta.md"
    backup = read(root, backup_path)
    backup_meta = read(root, backup_meta_path)
    source_digest = re.search(r"Source SHA-256: `([0-9a-f]{64})`", backup_meta)
    if source_digest is None or hashlib.sha256(backup.encode("utf-8")).hexdigest() != source_digest.group(1):
        fail("The immutable pre-change migration registry backup does not match its provenance SHA-256.")
    if "RESOLVED — Migration Sequence Registry rows 0063/0064" not in registry:
        fail("The Registry must close the 0063/0064 status finding only after exact-head evidence.")

    sql_0064 = read(root, "database/migrations/0064_accounting_coa_owner_decision_field_bindings.sql")
    proof_0064 = read(root, "tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-owner-decision-field-bindings-0064-proof.sql")
    if "coa_current_account_class_vocabulary" not in sql_0064 or "UNRESOLVED" not in proof_0064:
        fail("Migration 0064 must keep AccountClass evidence and empty/unresolved proof in the audit baseline.")
    if "AccountClass" not in registry or "81" not in registry:
        fail("Registry must retain the 81-row AccountClass unresolved finding.")

    for path in (
        "database/migrations/0062_accounting_coa_conflict_resolution_evidence.sql",
        "database/migrations/0063_accounting_coa_not_applicable_evidence_guard.sql",
        "database/migrations/0064_accounting_coa_owner_decision_field_bindings.sql",
        "scripts/ci/validate_accounting_stage1_conflict_reconciliation.py",
        "scripts/ci/validate_accounting_coa_conflict_resolution_0062.py",
        "scripts/ci/validate_accounting_coa_not_applicable_evidence_0063.py",
        "scripts/ci/validate_accounting_coa_owner_decision_field_bindings_0064.py",
        "tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs",
        "tests/MDGsm.Domain.Tests/Accounting/CoaStage1RemainingActivationDecisionTests.cs",
        "docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md",
        "docs/modules/accounting/MDG-ACC-COA-CONFLICT-RECONCILIATION-ADDENDUM-001_v0.1.md",
        "docs/architecture/MDG-ARCH-BASELINE-REGISTRATION-001_v1.3.md",
        "docs/finance/workpapers/p4h/MDG-WP06-DOCUMENT-REGISTER-001_v2.1.md",
        "docs/finance/workpapers/p4h/7b/WP06-P4H-7B-POSTING-MATRIX-001_v0.2.md",
        "docs/finance/workpapers/p4h/7c/WP06-P4H-7C-COA-RECONCILIATION-001_v0.5.md",
        "docs/finance/workpapers/p4h/7d/WP06-P4H-7D-TEST-REGISTRY-001_v0.2.md",
        "docs/finance/workpapers/p4h/integration/MDG-WP06-7B-7C-7D-INTEGRATED-001_v0.7.md",
        "src/Modules/Accounting/Contracts/ChartOfAccountsContracts.cs",
        "src/Modules/Accounting/Application/ChartOfAccountsQueryService.cs",
        "src/Modules/Accounting/Infrastructure/PostgresChartOfAccountsQueryStore.cs",
        "src/Modules/Accounting/Contracts/AccountClassVocabularyContracts.cs",
        "src/Modules/Accounting/Application/AccountClassVocabularyService.cs",
        "src/Modules/Accounting/Infrastructure/PostgresAccountClassVocabularyQueryStore.cs",
        "src/Modules/Accounting/Application/GenericPostingWriter.cs",
        "src/Modules/Accounting/Application/PostingPreflightService.cs",
        "src/Modules/Accounting/Infrastructure/PostgresGenericPostingPersistenceStore.cs",
        "src/Modules/Accounting/Infrastructure/PostgresPostingCatalogs.cs",
        "src/Modules/Accounting/Infrastructure/AccountingPostgresPersistenceRegistration.cs",
        "tests/MDGsm.Domain.Tests/Accounting/AccountClassVocabularyServiceTests.cs",
        "tests/MDGsm.Domain.Tests/Accounting/AccountClassVocabularyPostgresIntegrationTests.cs",
        "tests/MDGsm.Domain.Tests/Accounting/PostingPreflightServiceTests.cs",
        "tests/MDGsm.Domain.Tests/Accounting/GenericPostingWriterTests.cs",
        "tests/MDGsm.Domain.Tests/Persons/MigrationResourceTests.cs",
        "src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json",
    ):
        read(root, path)

    print("PASS: Stage 1/2 Conflict Registry — 33/33 Domain IDs + 7 cross-layer findings; complete required fields; 39 fail-closed 7B events × 31 fields; 67 unique 7D IDs; 0062–0064 supersession and AccountClass unresolved boundary.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
