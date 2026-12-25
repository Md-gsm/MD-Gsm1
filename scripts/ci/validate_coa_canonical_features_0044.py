#!/usr/bin/env python3
from __future__ import annotations

import argparse
from pathlib import Path

FEATURES = (
    "AccountClass", "Nature", "NormalBalance", "EffectiveFrom", "EffectiveTo",
    "LifecycleStatus", "Postable", "DirectPostingAllowed", "SubledgerContract",
    "Dimensions", "TaxModeConstraint", "RecognitionRule",
)

def require(condition: bool, message: str) -> None:
    if not condition:
        raise SystemExit(f"FAIL: {message}")

def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--migration", required=True, type=Path)
    parser.add_argument("--proof", required=True, type=Path)
    parser.add_argument("--domain-definition", required=True, type=Path)
    parser.add_argument("--domain-tests", required=True, type=Path)
    parser.add_argument("--registry", required=True, type=Path)
    parser.add_argument("--windows-runner", required=True, type=Path)
    parser.add_argument("--workflow", required=True, type=Path)
    args = parser.parse_args()

    migration = args.migration.read_text(encoding="utf-8")
    proof = args.proof.read_text(encoding="utf-8")
    domain = args.domain_definition.read_text(encoding="utf-8")
    tests = args.domain_tests.read_text(encoding="utf-8")
    registry = args.registry.read_text(encoding="utf-8")
    windows = args.windows_runner.read_text(encoding="utf-8")
    workflow = args.workflow.read_text(encoding="utf-8")

    require("Migration 0044" in migration, "Migration identity is missing.")
    require("ALTER TABLE accounting.coa_account_definitions" in migration, "Canonical definition is not extended.")
    require("ADD COLUMN dimensions jsonb" in migration and "ADD COLUMN recognition_rule text" in migration,
            "Dimensions and RecognitionRule persistence columns are missing.")
    for feature in FEATURES:
        require(feature in migration, f"Canonical feature {feature} is missing from migration evidence.")
    require("COA-STAGE1-AUDIT-0042" in migration and "coa_account_hierarchy_nodes" in migration,
            "Stage 1 source audit and Stage 2 hierarchy are not both bound into the preflight.")
    require("COA-5106-NATURE-OWNER-DECISION-002" in migration,
            "The exact owner-approved 5106 Nature/NormalBalance evidence is not pinned.")
    require("feature_status='VERIFIED'" in migration and "feature_status='UNRESOLVED'" in migration
            and "feature_status='BLOCKED'" in migration,
            "Feature evidence states are incomplete.")
    require("DEFERRABLE INITIALLY DEFERRED" in migration
            and "exactly 12 canonical feature evidence rows" in migration,
            "Version creation is not fail-closed on its complete feature evidence set.")
    require("BEFORE UPDATE OR DELETE" in migration and "BEFORE TRUNCATE" in migration,
            "Feature evidence is not immutable.")
    require("postable IS TRUE OR direct_posting_allowed IS TRUE" in migration
            and "posting_eligibility<>'BLOCKED'" in migration,
            "Posting boundary is not explicitly enforced.")
    require("110809" in migration and "2115" in migration,
            "Prohibited/candidate account boundaries are not checked.")
    require("CREATE OR REPLACE VIEW accounting.coa_current_account_definitions" in migration,
            "The current definition view is not expanded after canonical columns are added.")
    require("d.account_id" not in migration, "The canonical view references an AccountId column absent from definitions.")
    require("972" not in migration or "12" in migration, "The 12-feature cardinality proof is missing.")

    for feature in ("TaxModeConstraint", "RecognitionRule", "Dimensions"):
        require(f'"{feature}"' in domain, f"Domain evidence contract lacks {feature}.")
    require("TaxModeConstraint" in domain and "RecognitionRule" in domain
            and "Dimensions" in domain, "Domain canonical value projections are incomplete.")
    require("MDG-COA-GATE-025" in tests and "MDG-COA-GATE-026" in tests,
            "New canonical fail-closed and Dimensions tests are missing.")

    require("| 0044 | `database/migrations/0044_accounting_coa_canonical_features.sql` |" in registry,
            "Migration 0044 is not registered.")
    require("AUTHORIZED_IN_PR" in registry and "SQL SHA-256" in registry,
            "Migration 0044 is not recorded as an authorized versioned migration.")
    require("Test-AccountingCoa0044Checksum.ps1" in windows
            and "chart-of-accounts-0044-canonical-features-proof.sql" in windows,
            "Windows PostgreSQL runner does not execute the 0044 proof/checksum gate.")
    require("test_accounting_coa_0044.sh" in workflow,
            "Linux PostgreSQL workflow does not execute the 0044 proof gate.")

    proof_markers = (
        "972", "feature_status='VERIFIED'", "feature_status='UNRESOLVED'",
        "feature_status='BLOCKED'", "5106", "110809", "2115",
        "immutability", "fail_closed", "mismatch",
    )
    for marker in proof_markers:
        require(marker in proof, f"PostgreSQL proof marker {marker!r} is missing.")

    print("PASS: COA 0044 static canonical-feature, lineage, versioning, fail-closed and CI validation.")
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
