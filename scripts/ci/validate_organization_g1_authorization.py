#!/usr/bin/env python3
"""Fail-closed validator for the Product Owner's bounded Organization G1 grant.

The grant enables implementation and marked-disposable PostgreSQL execution.
It must never be interpreted as technical G1 acceptance or production permission.
"""
from __future__ import annotations

import json
from pathlib import Path

AUTH_PATH = Path("docs/security/organization-g1-implementation-authorization.json")
AUTH_DOC = Path("docs/security/MDG-SECURITY-O20E-IMPLEMENTATION-AUTHORIZATION-001_v0.1.md")
PHYSICAL_DESIGN = Path("docs/architecture/MDG-ORGANIZATION-ASSIGNMENT-SCOPE-PHYSICAL-DESIGN-001_v1.8.md")
REGISTRY = Path("docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md")
WORKFLOW = Path(".github/workflows/persons-module-gates.yml")
EXPECTED_RESOURCES = {
    "organization.branches",
    "organization.warehouses",
    "organization.account_branch_assignments",
    "organization.account_warehouse_assignments",
}
EXPECTED_WORK = {
    "Domain",
    "ApplicationHandlersAndRepositories",
    "PostgreSQLInfrastructure",
    "IdentityAccessPermissionAndOwnerBindingIntegration",
    "APIContractsAndHostComposition",
    "RuntimeImplementation",
    "MigrationRunnerImplementation",
    "PostgreSQL18DisposableMigrationAndIntegrationProof",
}
REQUIRED_TRUE = (
    "ownerAuthorizedG1Implementation",
    "organizationImplementationAuthorized",
    "runtimeHostCompositionAuthorized",
    "nonProductionRuntimeExecutionAuthorized",
    "ddlAuthoringWithinReservedScopeAuthorized",
    "migrationRunnerImplementationAuthorized",
    "disposableMigrationApplyAuthorized",
)
REQUIRED_FALSE = (
    "g1Authorized",
    "runtimeEnabled",
    "runtimeServingEnabled",
    "productionRuntimeActivationAuthorized",
    "productionMigrationApplyAuthorized",
    "productionCredentialsOrPrivilegeExpansionAuthorized",
    "goLiveAuthorized",
)


class AuthorizationGateError(RuntimeError):
    """The repository authorization record is missing, inconsistent, or unsafe."""


def validate(root: Path) -> list[str]:
    errors: list[str] = []

    def require(condition: bool, message: str) -> None:
        if not condition:
            errors.append(message)

    try:
        record = json.loads((root / AUTH_PATH).read_text(encoding="utf-8"))
    except FileNotFoundError:
        raise AuthorizationGateError(f"Missing owner authorization record: {AUTH_PATH}")
    except json.JSONDecodeError as exc:
        raise AuthorizationGateError(f"Invalid authorization JSON: {exc}") from exc

    require(record.get("schemaVersion") == 1, "schemaVersion must equal 1")
    require(record.get("authorizationId") == "MDG-SECURITY-O20E-IMPLEMENTATION-AUTHORIZATION-001", "authorizationId is not canonical")
    require(record.get("version") == "0.1", "unexpected authorization version")
    require(record.get("decisionDate") == "2026-12-20", "unexpected Product Owner decision date")
    require(record.get("status") == "OWNER_IMPLEMENTATION_AUTHORIZED", "owner implementation authorization is not active")
    require(record.get("owner") == "Md-gsm", "only the recorded Product Owner may authorize this scope")
    require("not an independent reviewer approval" in str(record.get("decisionSource", "")), "decision source must distinguish owner authorization from independent review")

    scope = record.get("scope", {})
    require(scope.get("module") == "Organization", "scope must be Organization-owned")
    require(set(scope.get("resources", [])) == EXPECTED_RESOURCES, "resource scope must be exactly the four reserved Branch/Warehouse tables")
    require(scope.get("migrationSlots") == ["0019", "0020"], "migration scope must be exactly reserved slots 0019 and 0020")
    require(set(scope.get("allowedWork", [])) == EXPECTED_WORK, "allowed implementation work is incomplete or expanded")
    ddl_rule = str(scope.get("ddlRule", ""))
    require("Never edit a migration already merged to main or applied" in ddl_rule, "DDL rule must preserve migration immutability")
    require("separately reserved slot" in ddl_rule, "additive migrations must require a separate reservation")
    assignment_rules = scope.get("assignmentRules", [])
    require(len(assignment_rules) == 5, "all five accepted assignment invariants must be explicit")
    rules_text = " ".join(str(x) for x in assignment_rules)
    require("does not imply Warehouse access" in rules_text, "Branch must not imply Warehouse access")
    require("conjunctive" in rules_text and "denies" in rules_text, "IdentityAccess and Organization authorization must be conjunctive and fail closed")
    require("maker-checker" in rules_text and "non-owner" in rules_text, "non-owner maker-checker approval must remain required")

    authorization = record.get("authorization", {})
    for key in REQUIRED_TRUE:
        require(authorization.get(key) is True, f"authorization.{key} must be true")
    for key in REQUIRED_FALSE:
        require(authorization.get(key) is False, f"authorization.{key} must remain false until independent release")

    release_gates = record.get("releaseGates", {})
    for gate, status in release_gates.items():
        require(status in {"PENDING", "NOT_IMPLEMENTED", "PASS"}, f"invalid release gate status: {gate}={status}")
    require(release_gates.get("independentArchitectureSecurityDbaReview") == "PENDING", "independent exact-head review must remain pending at authorization time")
    require(release_gates.get("organizationAssignmentHandlersAndPersistence") == "NOT_IMPLEMENTED", "the grant must not claim assignment implementation already exists")

    for path in (AUTH_DOC, PHYSICAL_DESIGN, REGISTRY, WORKFLOW):
        require((root / path).is_file(), f"required controlling artifact is missing: {path}")
    for migration in ("0019_organization_branch_warehouse_assignments.sql", "0020_organization_core_resources.sql"):
        require((root / "database/migrations" / migration).is_file(), f"authorized reserved migration is missing: {migration}")

    if (root / REGISTRY).is_file():
        registry = (root / REGISTRY).read_text(encoding="utf-8")
        for number in ("0019", "0020"):
            require(f"| {number} |" in registry, f"Migration {number} is not registered")
            row = next((line for line in registry.splitlines() if line.startswith(f"| {number} |")), "")
            require("AUTHORIZED_IN_PR" in row or "VERIFIED_DISPOSABLE" in row, f"Migration {number} is not in an authorized implementation state")
    if (root / WORKFLOW).is_file():
        workflow = (root / WORKFLOW).read_text(encoding="utf-8")
        require("python scripts/ci/validate_organization_g1_authorization.py" in workflow, "the authorization validator is not enforced by CI")

    if errors:
        raise AuthorizationGateError("; ".join(errors))
    return [
        "Owner authorization active for bounded Organization implementation (0019/0020).",
        "Runtime Host composition and non-production execution are authorized; production serving remains disabled.",
        "DDL/migration-runner implementation and marked-disposable PostgreSQL 18 execution are authorized.",
        "Technical G1, production migration apply, production privileges/credentials, and Go-Live remain denied.",
    ]


def main() -> int:
    root = Path(__file__).resolve().parents[2]
    try:
        for line in validate(root):
            print(f"PASS: {line}")
    except AuthorizationGateError as exc:
        print(f"FAIL: {exc}")
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
