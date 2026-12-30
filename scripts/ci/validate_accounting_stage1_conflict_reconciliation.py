#!/usr/bin/env python3
from __future__ import annotations

import hashlib
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def require(condition: bool, message: str) -> None:
    if not condition:
        raise SystemExit(f"FAIL: {message}")


def read(path: str) -> str:
    return (ROOT / path).read_text(encoding="utf-8")


def load_json(path: str):
    return json.loads(read(path))


def event(matrix, code):
    matches = [item for item in matrix["events"] if item.get("eventCode") == code]
    require(len(matches) == 1, f"{code} must exist exactly once.")
    return matches[0]


def candidate(item, code):
    matches = [value for value in item.get("accountCandidates", [])
               if value.get("accountCode") == code]
    require(len(matches) == 1, f"{item['eventCode']}/{code} candidate must exist exactly once.")
    return matches[0]


def main() -> int:
    v1_path = "src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v1.json"
    v2_path = "src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json"
    v1_bytes = (ROOT / v1_path).read_bytes()
    v1 = json.loads(v1_bytes)
    v2 = load_json(v2_path)
    migration_0047 = read("database/migrations/0047_accounting_coa_posting_matrix_design.sql")

    require(v1.get("version") == 1, "Historical 7B v1 must remain version 1.")
    require(hashlib.sha256(v1_bytes).hexdigest() in migration_0047,
            "Migration 0047 must continue to pin the untouched 7B v1 bytes.")
    require(v2.get("version") == 2, "Current 7B matrix must be version 2.")
    require(v2.get("matrixId") == v1.get("matrixId") and
            v2.get("expectedEventCount") == 39 and len(v2.get("events", [])) == 39,
            "7B v2 must preserve the canonical 39-event matrix identity.")
    require(v2.get("requiredFields") == v1.get("requiredFields"),
            "7B v2 must preserve the complete 31-field contract.")
    require(v2.get("postingRelease") == "NOT_GRANTED" and
            v2.get("runtimePostingEnabled") is False and
            v2.get("acceptedPositivePostingRules") == 0,
            "7B v2 must preserve the fail-closed Posting boundary.")

    evidence = {item.get("reference"): item for item in v2.get("sourceEvidence", [])}
    for ref in ("COA-STAGE1-CONFLICT-RESOLUTION-OWNER-001",
                "COA-STAGE1-REMAINING-ACTIVATION-OWNER-001"):
        require(ref in evidence and evidence[ref].get("status") == "OWNER_APPROVED_POLICY_ONLY",
                f"Owner decision evidence {ref} is missing or incorrectly promoted.")

    for item in v2["events"]:
        require(item.get("postingEligibility") == "BLOCKED" and
                item.get("postingRuleId") is None and
                item.get("acceptedPositivePostingRule") is False,
                f"{item['eventCode']} must remain Posting-blocked.")
        require(len(item.get("fields", {})) == 31 and
                set(item["fields"]) == set(v2["requiredFields"]),
                f"{item['eventCode']} must retain all 31 field dispositions.")
        require(len(item.get("lines", [])) == 2 and
                all(line.get("status") == "BLOCKED" and line.get("accountCode") is None and
                    line.get("candidateAccountCodes") == [] for line in item["lines"]),
                f"{item['eventCode']} must have two blocked, unmapped lines.")
        require(all(c.get("mappingSide") == "UNASSIGNED" and
                    c.get("postingEligible") is False
                    for c in item.get("accountCandidates", [])),
                f"{item['eventCode']} contains an assigned or eligible candidate.")

    candidates = [c for item in v2["events"] for c in item.get("accountCandidates", [])]
    require(not any(c.get("disposition") in {"INACTIVE", "INACTIVE_R1"} for c in candidates),
            "ACTIVE Migration 0051 accounts must not be described as lifecycle-INACTIVE.")

    fe13 = event(v2, "FE-13")
    for code in ("4201", "4202", "4203"):
        item = candidate(fe13, code)
        require(item.get("disposition") == "DRAFT" and
                "design" in item.get("rationale", "").lower() and
                item.get("mappingSide") == "UNASSIGNED" and item.get("postingEligible") is False,
                f"FE-13/{code} must show accepted design role without Canonical/Posting promotion.")
    require("COA-STAGE1-REMAINING-ACTIVATION-OWNER-001" in fe13["decisionRefs"],
            "FE-13 supplemental owner decision lineage is missing.")

    for code, account in (("FE-09", "110807"), ("FE-16", "620201"),
                          ("FE-20", "2102"), ("FE-32", "110807")):
        item = candidate(event(v2, code), account)
        require(item.get("disposition") == "CANONICAL_BLOCKED" and
                "account_status=ACTIVE" in item.get("rationale", "") and
                item.get("postingEligible") is False,
                f"{code}/{account} must separate ACTIVE lifecycle from Canonical/No Posting.")

    fe38 = event(v2, "FE-38")
    for code in ("3101", "3102", "3103", "3104", "3105"):
        item = candidate(fe38, code)
        require(item.get("disposition") == "UNRESOLVED" and
                "owner-approved role" in item.get("rationale", "").lower() and
                item.get("mappingSide") == "UNASSIGNED" and item.get("postingEligible") is False,
                f"FE-38/{code} must distinguish accepted equity design from unresolved event mapping.")

    domain = read("src/Modules/Accounting/Domain/CoaStage1ConflictResolution.cs")
    require("حل مستند نقش 110701" not in domain and
            "انتخاب دقیق GL کنترل ورودی" not in domain,
            "The resolved input-tax control role must not remain a Domain blocker.")
    require("TaxLine identity" in domain and "Tax Matrix نسخه‌دار/تاریخ‌دار" in domain,
            "Tax execution blockers must remain explicit.")
    posting_domain = read("src/Modules/Accounting/Domain/PostingMatrixDesign.cs")
    require("coa-7b-v2.json" in posting_domain and "document.Version != 2" in posting_domain,
            "The executable Domain catalog must load and validate 7B v2.")
    project = read("src/Modules/Accounting/Domain/MDGsm.Accounting.Domain.csproj")
    require("coa-7b-v1.json" in project and "coa-7b-v2.json" in project,
            "Both historical v1 and current v2 resources must remain embedded.")
    consumers = load_json("docs/persons/consumer-registry.json").get("registeredConsumers", [])
    v2_consumers = [item for item in consumers
                    if item.get("path") == "src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v2.json"]
    require(len(v2_consumers) == 1 and
            v2_consumers[0].get("mergeClassification") == "CONTRACT_ONLY_REFERENCE" and
            v2_consumers[0].get("mergeParticipant") is False,
            "7B v2 must be registered as a contract-only, non-merge-participant PartyId reference.")
    conflict_tests = read("tests/MDGsm.Domain.Tests/Accounting/CoaStage1ConflictResolutionTests.cs")
    require("Tax_control_roles_are_owner_resolved_while_tax_execution_remains_blocked" in conflict_tests,
            "Tax regression test must assert the new resolved-role boundary.")
    matrix_tests = read("tests/MDGsm.Domain.Tests/Accounting/PostingMatrixDesignTests.cs")
    for marker in ("Active_matrix_v2_reconciles_owner_decisions",
                   "Migration_0051_active_lifecycle_is_never_described_as_inactive",
                   "Contra_revenue_design_roles_are_accepted",
                   "Equity_roles_are_design_accepted_but_fe38_mapping_remains_unassigned",
                   "Input_tax_roles_are_distinct"):
        require(marker in matrix_tests, f"Required Stage 1 regression test {marker} is missing.")

    owner_v2 = read("docs/modules/accounting/MDG-ACC-COA-CONFLICT-RESOLUTIONS-OWNER-001_v0.2.md")
    reconciliation = read("docs/modules/accounting/MDG-ACC-COA-CONFLICT-RECONCILIATION-ADDENDUM-001_v0.1.md")
    require("1109" in owner_v2 and "110701" in owner_v2 and
            "2109" in owner_v2 and "حل نشده" not in owner_v2,
            "Corrected owner decision document must state the three tax roles.")
    require("Canonical/No Posting" in reconciliation and "Migration 0051" in reconciliation and
            "Posting Release" in reconciliation,
            "Reconciliation addendum must preserve lifecycle/Canonical/Posting boundaries.")

    print("PASS: Stage 1 COA conflict reconciliation, lifecycle semantics, owner-decision lineage, 39 blocked events, immutable 0047/v1 source and v2 anti-regression rules.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
