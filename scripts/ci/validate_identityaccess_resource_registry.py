#!/usr/bin/env python3
"""Fail-closed structural validator for the IdentityAccess R1 Resource Registry."""
from __future__ import annotations
import json
from pathlib import Path
ROOT = Path(__file__).resolve().parents[2]

def fail(message: str) -> None:
    raise SystemExit(f"FAIL: {message}")

def load_json(path: str) -> dict:
    file_path = ROOT / path
    if not file_path.is_file():
        fail(f"required file missing: {path}")
    try:
        return json.loads(file_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        fail(f"cannot read {path}: {error}")

def require_reference(path: str, owner: str) -> None:
    if not (ROOT / path).is_file():
        fail(f"{owner} references missing source evidence: {path}")

def main() -> None:
    schema = load_json("docs/security/identityaccess-resource-registry.schema.json")
    registry = load_json("docs/security/identityaccess-resource-registry.json")
    permissions = load_json("identityaccess-permissions.json")

    required_root = set(schema.get("required", []))
    if not required_root.issubset(registry):
        fail(f"registry missing root fields: {sorted(required_root - set(registry))}")
    if registry["status"] != "OWNER_DIRECTED_IMPLEMENTATION_PENDING":
        fail("inventory status must not imply resolver/runtime completion")
    required_fields = set(registry["requiredFields"])
    if required_fields != set(schema["properties"]["resources"]["items"]["required"]):
        fail("registry requiredFields do not match executable-resource schema")

    executable = registry["resources"]
    if len(executable) != 1 or executable[0].get("resourceKey") != "persons.party":
        fail("only source-backed Persons Party Resolver may appear in resources[]")
    party = executable[0]
    expected_party = {
        "ownerModule": "Persons",
        "accessRelationshipOwner": "Persons",
        "scopeResolver": "MDGsm.Persons.Infrastructure.PostgresPartyResourceResolver",
        "failurePolicy": "DEFAULT_DENY",
        "decisionStatus": "MAPPED",
    }
    for field, value in expected_party.items():
        if party.get(field) != value:
            fail(f"persons.party {field} must equal {value!r}")
    if party.get("runtimeEligible") is not False:
        fail("persons.party must remain non-runtime-eligible")
    if party.get("permissionKeys") != ["persons.read"] or party.get("allowedScopeTypes") != ["BUSINESS"]:
        fail("Party executable mapping must remain limited to implemented BUSINESS read path")
    if "persons.sensitive.read" in party.get("permissionKeys", []):
        fail("unapproved persons.sensitive.read cannot be activated")
    if party.get("decisionStatus") != "MAPPED":
        fail("Party entry must not overstate acceptance/test status")
    for path in [party.get("sourceContract", "")] + party.get("testReferences", []):
        require_reference(path, "persons.party")
    if not party.get("testReferences"):
        fail("Party must retain PostgreSQL and registry contract test references")

    scope_types = set(schema["properties"]["resources"]["items"]["properties"]["allowedScopeTypes"]["items"]["enum"])
    inventory_scope_types = set(schema["properties"]["r1Inventory"]["items"]["properties"]["allowedScopeTypes"]["items"]["enum"])
    if scope_types != inventory_scope_types:
        fail("executable resources and R1 inventory must use one Scope vocabulary")

    inventory = registry["r1Inventory"]
    if len(inventory) != 42:
        fail("R1 owner inventory must contain exactly 42 entries")
    inventory_keys = [row.get("resourceKey") for row in inventory]
    if len(inventory_keys) != len(set(inventory_keys)):
        fail("duplicate resourceKey")

    permission_rows = permissions.get("permissions", [])
    if len(permission_rows) != 63:
        fail("owner-approved Permission projection must contain exactly 63 entries")
    if any(row.get("runtimeEligible") is not False for row in permission_rows):
        fail("no Permission may become runtime eligible through IA-G3")
    permission_keys = {row.get("permissionKey") for row in permission_rows}
    covered: set[str] = set()
    for row in inventory:
        for field in ("resourceKey", "ownerModule", "accessRelationshipOwner", "recordAccessPolicy"):
            if not isinstance(row.get(field), str) or not row[field].strip():
                fail(f"empty {field}: {row.get('resourceKey')}")
        if row.get("runtimeEligible") is not False:
            fail(f"R1 entry must remain non-runtime eligible: {row.get('resourceKey')}")
        if row.get("r1Disposition") not in schema["properties"]["r1Inventory"]["items"]["properties"]["r1Disposition"]["enum"]:
            fail(f"invalid R1 disposition: {row.get('resourceKey')}")
        if row.get("resolverStatus") not in schema["properties"]["r1Inventory"]["items"]["properties"]["resolverStatus"]["enum"]:
            fail(f"invalid Resolver status: {row.get('resourceKey')}")
        if not row.get("sourceReferences"):
            fail(f"missing sourceReferences: {row.get('resourceKey')}")
        for ref in row["sourceReferences"]:
            require_reference(ref, row["resourceKey"])
        for key in row.get("permissionKeys", []):
            if key not in permission_keys:
                fail(f"unknown Permission {key}")
            covered.add(key)
        for scope in row.get("allowedScopeTypes", []):
            if scope not in inventory_scope_types:
                fail(f"unsupported Scope {scope}")
        if row.get("resolverStatus") == "IMPLEMENTED_TESTED":
            if row.get("blockingReasons"):
                fail(f"implemented Resolver has blockers: {row.get('resourceKey')}")
        elif not row.get("blockingReasons"):
            fail(f"unimplemented/gated entry lacks blockers: {row.get('resourceKey')}")

    for policy in registry["crossCuttingPermissionPolicies"]:
        if not policy.get("permissionKeys") or not policy.get("policy"):
            fail("cross-cutting permission policy is incomplete")
        for key in policy["permissionKeys"]:
            if key not in permission_keys:
                fail(f"unknown cross-cutting Permission {key}")
            covered.add(key)
    if covered != permission_keys:
        fail(f"Permission coverage mismatch; missing={sorted(permission_keys-covered)}")

    by_key = {row["resourceKey"]: row for row in inventory}
    if by_key["organization.warehouse"]["resolverStatus"] != "BLOCKED_SCHEMA_AUTHORIZATION":
        fail("Organization Warehouse must remain blocked pending schema/SQL authorization")
    if by_key["repairs.technician_assignment"]["resolverStatus"] != "DISABLED_R1":
        fail("RepairOperations assignment must remain disabled while R1 intake is disabled")
    if registry["ownerDirection"]["decisionStatus"] != "OWNER_DIRECTED_PREPARED_PENDING_OWNER_SIGNOFF":
        fail("acceptance scope must be limited to inventory/design")
    if "reviewer does not accept" not in registry["ownerAcceptance"]["reviewerRole"].lower():
        fail("reviewer authority must be review-only")

    resolver = (ROOT / "src/Modules/Persons/Infrastructure/PostgresPartyResourceResolver.cs").read_text(encoding="utf-8")
    if "FOR SHARE" not in resolver or "PartyResourceResolutionStatus.Unavailable" not in resolver:
        fail("Persons Resolver must hold row-share lock and expose Unavailable")
    if "ReferenceEquals(postgresTransaction.Connection, postgresConnection)" not in resolver:
        fail("Persons Resolver must reject mismatched caller transaction")

    print(f"PASS: {len(inventory)} R1 Resource entries cover all {len(permission_keys)} Permission keys; missing sources fail closed.")
    print("PASS: only persons.party is executable; Organization, RepairOperations and other sources remain blocked/disabled/pending.")

if __name__ == "__main__":
    main()
