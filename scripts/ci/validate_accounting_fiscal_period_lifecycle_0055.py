#!/usr/bin/env python3
"""Static guard for the FiscalPeriod lifecycle and migration/runtime wiring."""
from __future__ import annotations
import hashlib
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

def fail(message: str) -> None:
    print(f"FiscalPeriod lifecycle validation failed: {message}", file=sys.stderr)
    raise SystemExit(1)

def read(path: str) -> str:
    file = ROOT / path
    if not file.is_file():
        fail(f"required file missing: {path}")
    return file.read_text(encoding="utf-8")

migrations = {
    55: "database/migrations/0055_accounting_fiscal_period_lifecycle.sql",
    56: "database/migrations/0056_identityaccess_fiscal_period_create_permission.sql",
}
registry = read("docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md")
manifest = read("SHA256SUMS.txt")
sql = {n: read(p) for n,p in migrations.items()}
proof = read("tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/fiscal-period-lifecycle-0055-proof.sql")

for version, path in migrations.items():
    digest = hashlib.sha256((ROOT / path).read_bytes()).hexdigest()
    row_pattern = rf"^\|\s*{version:04d}\s*\|\s*\x60{re.escape(path)}\x60\s*\|[^\n]*$"
    rows = re.findall(row_pattern, registry, re.MULTILINE)
    if (len(rows) != 1 or "VERIFIED_DISPOSABLE" not in rows[0] or
            "PR #311" not in rows[0] or "NO PRODUCTION APPLY" not in rows[0] or digest not in rows[0]):
        fail(f"Migration {version:04d} registry row must pin exact path/hash and merged disposable verification.")
    hashes = re.findall(rf"^([0-9a-f]{{64}})  {re.escape(path)}$", manifest, re.MULTILINE)
    if hashes != [digest]:
        fail(f"Migration {version:04d} requires one exact SHA256SUMS entry.")

required_0055 = (
    "accounting.period_command_receipts",
    "accounting.period_transition_events",
    "accounting.period_reopen_requests",
    "accounting.period_reopen_request_events",
    "accounting.create_fiscal_period",
    "accounting.close_fiscal_period",
    "accounting.request_fiscal_period_reopen",
    "accounting.approve_fiscal_period_reopen",
    "accounting.reject_fiscal_period_reopen",
    "bank_reconciled",
    "cash_reconciled",
    "party_subledgers_reconciled",
    "inventory_reconciled",
    "tax_reconciled",
    "suspense_accounts_resolved",
    "no_pending_journals",
    "no_pending_approval_manual_journals",
    "FiscalPeriodCreated",
    "FiscalPeriodClosed",
    "FiscalPeriodReopened",
    "identity.has_live_account_permission",
    "FOR KEY SHARE",
    "FOR UPDATE",
)
for token in required_0055:
    if token not in sql[55]:
        fail(f"Migration 0055 is missing required lifecycle invariant: {token}")
if sql[55].count("replace(v_definition,'FOR KEY SHARE','FOR UPDATE')") != 2:
    fail("Both Opening Balance and Journal insert guards must be strengthened from FOR KEY SHARE to FOR UPDATE.")
request_fn = sql[55].split("CREATE FUNCTION accounting.request_fiscal_period_reopen(",1)[1].split(
    "CREATE FUNCTION accounting.approve_fiscal_period_reopen(",1)[0]
if "'finance.period.close'" not in request_fn:
    fail("Reopen request creation must use finance.period.close; final decisions remain Owner-only.")
create_fn = sql[55].split("CREATE FUNCTION accounting.create_fiscal_period(",1)[1].split(
    "CREATE FUNCTION accounting.close_fiscal_period(",1)[0]
close_fn = sql[55].split("CREATE FUNCTION accounting.close_fiscal_period(",1)[1].split(
    "CREATE FUNCTION accounting.request_fiscal_period_reopen(",1)[0]
approve_fn = sql[55].split("CREATE FUNCTION accounting.approve_fiscal_period_reopen(",1)[1].split(
    "CREATE FUNCTION accounting.reject_fiscal_period_reopen(",1)[0]
reject_fn = sql[55].split("CREATE FUNCTION accounting.reject_fiscal_period_reopen(",1)[1].split(
    "ALTER TABLE accounting.period_command_receipts OWNER",1)[0]
for name,fn in (("create",create_fn),("close",close_fn)):
    if "identity.is_product_owner_account" not in fn or "role_key='accountant'" not in fn or "FOR SHARE OF account_role,role_row" not in fn:
        fail(f"FiscalPeriod {name} must enforce and lock the exact Accountant/Owner actor boundary.")
if "identity.is_product_owner_account(p_actor_account_id)" not in request_fn or "role_key='accountant'" not in request_fn:
    fail("Only a non-Owner Accountant may make a reopen request when approval is Owner-only.")
for name,fn in (("approve",approve_fn),("reject",reject_fn)):
    if "identity.is_product_owner_account(p_approver_account_id)" not in fn:
        fail(f"FiscalPeriod reopen {name} must bind decision authority to the immutable Product Owner.")
if (
    "live explicit Allow" not in proof
    or "Viewer User Grant bypassed the Accountant create boundary." not in proof
    or "Viewer User Grant bypassed the Accountant close boundary." not in proof
    or "Viewer User Grant bypassed the Accountant reopen-request boundary." not in proof
    or "Viewer User Grant bypassed the immutable Owner approval boundary." not in proof
    or "Viewer User Grant bypassed the immutable Owner rejection boundary." not in proof
    or "Owner cannot maker-check" not in proof
):
    fail("PostgreSQL proof must reject User Grant role escalation and Owner self-request.");

if "v_request.requested_by_account_id=p_approver_account_id" not in sql[55]:
    fail("Database must reject reopen self-approval.")
update_guard = sql[55].split("CREATE FUNCTION accounting.guard_fiscal_period_update()",1)[1].split(
    "CREATE FUNCTION accounting.guard_period_reopen_request_insert()",1)[0]
if update_guard.count("'last_audit_event_id'") != 2:
    fail("Both FiscalPeriod UPDATE JSON projections must exclude last_audit_event_id symmetrically.")
if "OR NEW.last_audit_event_id IS NOT NULL" not in update_guard:
    fail("A FiscalPeriod state transition must never persist an undelivered/stale AuditEvent identifier.")
if "Additional FiscalPeriods must be created through the live-permission-checked lifecycle command." not in sql[55]:
    fail("Direct Runtime INSERT must be blocked for every FiscalPeriod after the initial first-run row.")
runtime_proof = proof.split("SET ROLE mdgsm_runtime;",1)[1].split("RESET ROLE;",1)[0]
if "initial_fiscal_period_receipts" not in runtime_proof or "v_second_rejected" not in runtime_proof:
    fail("The Runtime proof must commit a real first-run receipt and reject a second same-Organization direct insert.")
if proof.count("DO $runtime_new_org_first_period$") != 1:
    fail("Runtime first-run and second-period insert proof must execute as one top-level PostgreSQL block.")
initial_guard = sql[55].split("CREATE OR REPLACE FUNCTION accounting.guard_initial_fiscal_period_insert()",1)[1].split(
    "-- All draft-creation paths conflict with period closure",1)[0]
if "WHERE organization_id=NEW.organization_id" not in initial_guard:
    fail("The first-run INSERT exception must be scoped per Organization, not globally across the central database.")
if "runtime_new_org_first_period" not in proof:
    fail("PostgreSQL proof must preserve new-Organization first-run creation and deny a second direct Runtime insert.")
if "p_jalali_year IS NULL OR p_jalali_year<=0" not in create_fn:
    fail("FiscalPeriod create must reject NULL/invalid JalaliYear inside SECURITY DEFINER SQL.")
if "p_expected_version IS NULL OR p_expected_version<=0" not in close_fn:
    fail("FiscalPeriod close must reject NULL/invalid ExpectedVersion inside SECURITY DEFINER SQL.")
if "p_expected_version IS NULL OR p_expected_version<=0" not in request_fn:
    fail("FiscalPeriod reopen request must reject NULL/invalid ExpectedVersion inside SECURITY DEFINER SQL.")
for control in (
    "p_bank_reconciled","p_cash_reconciled","p_party_subledgers_reconciled",
    "p_inventory_reconciled","p_tax_reconciled","p_suspense_accounts_resolved",
    "p_no_pending_journals","p_no_pending_approval_manual_journals",
):
    if f"{control} IS DISTINCT FROM TRUE" not in close_fn:
        fail(f"FiscalPeriod close must fail closed for FALSE or NULL {control}.")
for token in (
    "NULL Jalali year must be rejected",
    "FiscalPeriod close accepted a NULL ExpectedVersion.",
    "NULL close control must be rejected",
    "FiscalPeriod reopen request accepted a NULL ExpectedVersion.",
):
    if token not in proof:
        fail(f"PostgreSQL proof is missing direct SQL NULL-boundary evidence: {token}")
if "p_starts_on IS DISTINCT FROM v_last_end+1" not in sql[55] or "MDGSM.ACCOUNTING.FISCALPERIOD.CREATE|" not in sql[55]:
    fail("Subsequent FiscalPeriods must be serialized per Organization and start exactly after the previous range.")
if "CREATE TRIGGER tr_accounting_fiscal_period_transition_event_insert" not in sql[55]:
    fail("Append-only transition insert guard is missing.")
if "CREATE TRIGGER tr_accounting_period_reopen_request_event_insert" not in sql[55]:
    fail("Append-only reopen request decision insert guard is missing.")

if "finance.period.create" not in sql[56] or "role_key IN ('super_admin','accountant')" not in sql[56]:
    fail("Migration 0056 must seed finance.period.create for Accountant and Owner only.")
if "role_key NOT IN ('accountant','super_admin')" not in sql[56]:
    fail("Migration 0056 must reject unapproved role grants.")
if "mdgsm_runtime" in sql[56]:
    fail("Migration 0056 must not activate runtime authorization or broad database grants.")

permissions = json.loads(read("identityaccess-permissions.json"))
if permissions.get("catalogVersion") != "2.2.1":
    fail("IdentityAccess catalog version must be 2.2.1.")
if permissions.get("ownerApprovedExtensionPermissions") != ["finance.period.create"]:
    fail("Only finance.period.create may be listed as the Product Owner-approved extension.")
if len(permissions.get("permissions", [])) != 70 or permissions.get("runtimeAuthorization") is not False:
    fail("IdentityAccess catalog count/runtime gate has changed unexpectedly.")
extension = next((p for p in permissions["permissions"] if p.get("permissionKey") == "finance.period.create"), None)
if extension is None or extension.get("authorizationMode") != "ROLE_GRANTABLE" or extension.get("baseRoleGrants") != ["accountant"] or extension.get("ownerDefaultGrant") is not True or extension.get("runtimeEligible") is not False:
    fail("finance.period.create must be Accountant-grantable, Owner-default and not separately runtime-activated.")

permission_cs = read("src/Modules/IdentityAccess/Domain/PermissionCatalog.cs")
permission_tests = read("tests/MDGsm.Domain.Tests/IdentityAccess/ApprovedPermissionCatalogMatrixTests.cs")
if '"finance.period.create"' not in permission_cs or '"finance.period.create"' not in permission_tests:
    fail("C# IdentityAccess catalog and golden tests must include finance.period.create.")

resolver = sql[55].split("CREATE FUNCTION accounting.resolve_actor_organization_id(",1)[1].split(
    "CREATE FUNCTION accounting.create_fiscal_period(",1)[0]
for token in ("identity.product_owner_bindings","organization.account_branch_assignments",
              "organization.account_warehouse_assignments","FOR SHARE OF assignment,branch,org",
              "FOR SHARE OF assignment,warehouse,branch,org","cardinality(v_organization_ids)<>1"):
    if token not in resolver:
        fail(f"Actor Organization resolver is missing an immutable Owner/active assignment boundary: {token}")
for name,fn in (("create",create_fn),("close",close_fn),("reopen request",request_fn),
                ("reopen approve",approve_fn),("reopen reject",reject_fn)):
    if "resolve_actor_organization_id" not in fn:
        fail(f"FiscalPeriod {name} command does not enforce the caller's Organization scope.")
runtime = read("database/operations/accounting-first-run-runtime-role-grants.sql")
for token in (
    "accounting.period_transition_events",
    "accounting.period_reopen_requests",
    "accounting.period_reopen_request_events",
    "GRANT EXECUTE ON FUNCTION accounting.resolve_actor_organization_id",
"GRANT EXECUTE ON FUNCTION accounting.create_fiscal_period",
    "GRANT EXECUTE ON FUNCTION accounting.close_fiscal_period",
    "GRANT EXECUTE ON FUNCTION accounting.request_fiscal_period_reopen",
    "GRANT EXECUTE ON FUNCTION accounting.approve_fiscal_period_reopen",
    "GRANT EXECUTE ON FUNCTION accounting.reject_fiscal_period_reopen",
):
    if token not in runtime:
        fail(f"Runtime least-privilege script is missing {token}.")
if "GRANT INSERT ON TABLE accounting.period_transition_events" in runtime or "GRANT UPDATE ON TABLE accounting.fiscal_periods" in runtime:
    fail("Runtime must not have direct FiscalPeriod or history DML.")

service = read("src/Modules/Accounting/Application/FiscalPeriodLifecycleService.cs")
store = read("src/Modules/Accounting/Infrastructure/PostgresFiscalPeriodLifecycleStore.cs")
if "resolve_actor_organization_id(@actor)" not in store:
    fail("All FiscalPeriod read projections must be restricted to the caller's active Organization.")
endpoint = read("src/Host/Api/Accounting/AccountingFiscalPeriodEndpoints.cs")
registration = read("src/Modules/Accounting/Infrastructure/AccountingPostgresPersistenceRegistration.cs")
program = read("src/Host/Api/Program.cs")
for token, source, label in (
    ("InitialFiscalPeriodInput.CreateFromPersianYear", service, "Solar Hijri date conversion"),
    ("IFiscalPeriodLifecycleStore", service, "Application persistence port"),
    ("accounting.create_fiscal_period", store, "PostgreSQL create command"),
    ("last_audit_intent_id", store, "AuditIntent read projection"),
    ("t.requested_by_actor_reference,t.approved_by_actor_reference", store, "append-only actor-reference history projection"),
    ("AddScoped<IFiscalPeriodLifecycleService", registration, "DI registration"),
    ("EvaluateCurrentPermissionInTransactionAsync", endpoint, "transaction-bound IdentityAccess authorization"),
    ("app.MapAccountingFiscalPeriods();", program, "API route mapping"),
):
    if token not in source:
        fail(f"{label} is not wired.")

if ("organization.account_branch_assignments" not in proof
        or "identity.product_owner_bindings" not in proof
        or "accounting.resolve_actor_organization_id(v_accountant)" not in proof
        or "Cross-Organization period scope must be rejected" not in proof
        or "An unassigned Viewer resolved an Accounting Organization." not in proof):
    fail("PostgreSQL proof must bind the Accountant/Owner to the actual Organization and deny unassigned/cross-Organization scope.")
if "FOR v_control IN 1..8" not in proof:
    fail("PostgreSQL proof must reject each of the eight close controls independently.")
for token in ("period_transition_events","period_reopen_request_events","FiscalPeriodClosed","FiscalPeriodReopened",
              "opening_balance_guard_document_insert()","opening_balance_guard_journal_insert()"):
    if token not in proof:
        fail(f"PostgreSQL proof is missing {token}.")
for token in ("opening_balance_guard_journal_update()","opening_balance_guard_document_update()",
              "v_period_status IS DISTINCT FROM ''Open''","OLD.status <> ''DRAFT'' OR NEW.status <> ''FINALIZED''",
              "TRUNCATE accounting.period_transition_events",
              "Closed-period journal finalization proof","UPDATE accounting.journals",
              "UPDATE accounting.opening_balance_documents",
              "DISABLE TRIGGER tr_opening_balance_document_insert",
              "DISABLE TRIGGER tr_accounting_journal_insert",
              "FOR UPDATE",
              "DISABLE TRIGGER tr_accounting_journal_update",
              "v_document_finalization_error NOT LIKE",
              "OUT_OF_RANGE_OPEN_PERIOD_DOCUMENT_INSERT",
              "OUT_OF_RANGE_OPEN_PERIOD_DOCUMENT_FINALIZATION",
              "v_document_range_finalization_error NOT LIKE",
              "MDGSM_FP_FINALIZATION_FIXTURE_ROLLBACK",
              "WHEN SQLSTATE 'P0001'"):
    if token not in proof:
        fail(f"PostgreSQL proof is missing closed-period finalization/append-only evidence: {token}.")

document_insert_source = read("database/migrations/0050_accounting_opening_balances.sql")
document_insert = document_insert_source.split(
    "CREATE FUNCTION accounting.opening_balance_guard_document_insert()", 1
)[1].split("CREATE FUNCTION accounting.opening_balance_guard_document_line_insert()", 1)[0]
for token in (
    "NEW.document_date BETWEEN starts_on AND ends_on",
    "Opening-balance document date is outside its FiscalPeriod.",
):
    if token not in document_insert:
        fail(f"Opening-balance document registration must reject dates outside its exact FiscalPeriod: {token}.")

document_update = sql[55].split(
    "CREATE OR REPLACE FUNCTION accounting.opening_balance_guard_document_update()", 1
)[1].split("-- Replace the whole-row immutable trigger", 1)[0]
for token in ("SELECT status INTO v_period_status",
              "NEW.document_date BETWEEN starts_on AND ends_on",
              "FOR UPDATE",
              "v_period_status IS DISTINCT FROM 'Open'",
              "Opening-balance document cannot finalize outside an Open FiscalPeriod."):
    if token not in document_update:
        fail(f"Migration 0055 document finalization must lock and require its exact Open period: {token}.")

linux = read("scripts/ci/test_accounting_fiscal_period_0055.sh")
windows = read("scripts/ci/Test-AccountingFiscalPeriod0055Concurrency.ps1")
for token in ("fp-lifecycle-insert-first","fp-lifecycle-close-first"):
    if token not in linux or token not in windows:
        fail(f"Both two-session lock-order races must run on Linux and Windows: {token}.")

finance = read("scripts/ci/test_accounting_finance_7d.sh")
windows_runner = read("scripts/Invoke-PostgreSQL18WindowsMigrationTest.ps1")
workflow = read(".github/workflows/finance-7d-acceptance.yml")
if "validate_accounting_fiscal_period_lifecycle_0055.py" not in finance or "test_accounting_fiscal_period_0055.sh" not in finance:
    fail("Finance 7D Linux workflow must invoke lifecycle validator and PostgreSQL proof.")
if "Test-AccountingFiscalPeriod0055Concurrency.ps1" not in windows_runner or "fiscal-period-lifecycle-0055-proof.sql" not in windows_runner:
    fail("Windows PostgreSQL runner must execute lifecycle and concurrency proofs.")
if "52|61" not in workflow or not all(path in workflow for path in migrations.values()):
    fail("Finance 7D workflow must include migrations 0055/0056 and the current 47|56 chain.")

print("PASS: FiscalPeriod lifecycle SQL, all eight close controls, append-only transition history, independent reopen approval, IdentityAccess permission, AuditIntent, runtime least privilege, API/DI, registry/checksum and Linux/Windows PostgreSQL race wiring.")
