#!/usr/bin/env python3
from __future__ import annotations

import argparse
from pathlib import Path

ACCOUNT_CODES = (
    "1101 1102 1103 110302 1104 110401 110402 110403 110404 1105 1106 110601 110602 "
    "1107 110701 110702 110703 1108 110801 110802 110803 110804 110805 110806 110807 110808 "
    "1109 1110 1201 1202 2101 2102 2103 2104 2105 2106 2107 2108 2109 2110 2111 2112 2113 2114 "
    "3101 3102 3103 3104 3105 3199 4101 4102 4103 4104 4105 4106 4107 4201 4202 4203 "
    "5101 5102 5103 5104 5105 5106 6101 6102 6103 6104 6105 6106 6107 6108 610801 "
    "6201 6202 620201 6203 6204 6205 110809"
).split()

def require(condition: bool, message: str) -> None:
    if not condition:
        raise SystemExit(f"FAIL: {message}")

def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--migration", required=True, type=Path)
    parser.add_argument("--proof", required=True, type=Path)
    parser.add_argument("--domain", required=True, type=Path)
    parser.add_argument("--tests", required=True, type=Path)
    parser.add_argument("--registry", required=True, type=Path)
    parser.add_argument("--windows-runner", required=True, type=Path)
    parser.add_argument("--persons-workflow", required=True, type=Path)
    parser.add_argument("--o20-workflow", required=True, type=Path)
    parser.add_argument("--installer-guard", required=True, type=Path)

    args = parser.parse_args()
    migration = args.migration.read_text(encoding="utf-8")
    proof = args.proof.read_text(encoding="utf-8")
    domain = args.domain.read_text(encoding="utf-8")
    tests = args.tests.read_text(encoding="utf-8")
    registry = args.registry.read_text(encoding="utf-8")
    windows = args.windows_runner.read_text(encoding="utf-8")
    persons = args.persons_workflow.read_text(encoding="utf-8")
    o20 = args.o20_workflow.read_text(encoding="utf-8")
    installer = args.installer_guard.read_text(encoding="utf-8")

    require("Migration 0046" in migration, "Migration identity is missing.")
    require(len(ACCOUNT_CODES) == 82 and len(set(ACCOUNT_CODES)) == 82, "Validator COA coverage list is invalid.")
    seeded = migration[migration.index("INSERT INTO accounting.coa_subledger_contract_versions"):migration.index("DO $verify_seed$")]
    for code in ACCOUNT_CODES:
        require(f"('{code}',1," in seeded, f"Per-account subledger contract seed for {code} is missing.")
    require("coa_subledger_contract_versions" in migration and "coa_current_subledger_contracts" in migration,
            "The immutable versioned contract table/current view are missing.")
    require("FOREIGN KEY (source_ref,source_version)" in migration
            and "FOREIGN KEY (decision_ref,decision_version)" in migration,
            "Source and optional owner decision are not relationally constrained.")
    require("BEFORE UPDATE OR DELETE" in migration and "BEFORE TRUNCATE" in migration,
            "Subledger contracts are not append-only.")
    require("runtime_reconciliation_enabled boolean NOT NULL DEFAULT false CHECK (runtime_reconciliation_enabled IS FALSE)" in migration,
            "Runtime reconciliation must remain disabled in this step.")
    require("posting_eligibility text NOT NULL DEFAULT 'BLOCKED' CHECK (posting_eligibility='BLOCKED')" in migration,
            "Posting must remain globally blocked.")
    require(all(x in migration and x in proof for x in (
        "PSP_SYSTEM_PSP_BANK_THREE_WAY_NO_NETTING",
        "PARTY_INVOICE_ALLOCATION_TO_GL",
        "TECHNICIAN_RECOVERY_CASE_TO_GL",
        "INVENTORY_VALUATION_TO_110801_GL_CONTROL",
        "TAX_MODE_ZERO_BLOCKS_TAX_LINES",
        "OPENING_TRIAL_BALANCE_TO_GL_APPROVAL_AND_CLEARING",
    )), "One or more Step 5 core reconciliation contracts are missing.")
    require("CLASSIFICATION_ROLLUP_TO_110801_ONLY" in migration and "110802" in migration,
            "Inventory classifications must roll up to 110801, not create new GL control accounts.")
    require("MUST_NOT_NET_WITH_2107" in migration and "MUST_NOT_NET_WITH_110703" in migration,
            "Unallocated incoming/outgoing settlement balances must remain distinct.")
    require("110809" in migration and "PROHIBITED" in migration and "2115" in migration,
            "Prohibited/candidate account boundaries are missing.")
    require("SubledgerReconciliationEngine" in domain
            and "DebitDifferenceIrr" in domain and "CreditDifferenceIrr" in domain
            and "checked(gl.DebitBalanceIrr - source.DebitBalanceIrr)" in domain
            and "checked(gl.CreditBalanceIrr - source.CreditBalanceIrr)" in domain,
            "Read-only, separate-sided reconciliation engine is incomplete.")
    require("MDG-COA-GATE-006" in tests and "MDG-FIN-SUBLEDGER-001" in tests
            and "Equal_net_balances_with_opposite_debit_credit_placement_do_not_match" in tests,
            "Fail-closed, debit/credit non-netting tests are missing.")
    require("0046_accounting_coa_subledger_reconciliation.sql" in registry,
            "Migration 0046 is absent from the migration sequence registry.")
    require("test_accounting_coa_0046.sh" in persons and "'40|49'" in persons,
            "Persons Linux/Windows migration history gate is not wired through 0046.")
    require("test_accounting_coa_0046.sh" in o20 and "'40|49'" in o20,
            "O-20 PostgreSQL 18 migration gate is not wired through 0046.")
    require("Test-AccountingCoa0046Checksum.ps1" in windows
            and "chart-of-accounts-0046-subledger-reconciliation-proof.sql" in windows,
            "Windows PostgreSQL runner does not execute the 0046 proof and checksum replay.")
    require("coa_subledger_contract_versions" in installer,
            "First-run installer negative catalog guard does not allow immutable COA metadata.")
    require("| 0046 |" in registry, "Migration 0046 exact row is not registered.")
    print("PASS: COA 0046 82-account subledger ownership, reconciliation contracts, fail-closed source boundaries and CI wiring.")
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
