#!/usr/bin/env python3
"""Fail-closed structural validator for the IdentityAccess Resource Registry."""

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


def main() -> None:
    schema_path = "docs/security/identityaccess-resource-registry.schema.json"
    registry_path = "docs/security/identityaccess-resource-registry.json"
    schema = load_json(schema_path)
    registry = load_json(registry_path)
    permissions = load_json("identityaccess-permissions.json")

    required_root = set(schema.get("required", []))
    if not required_root.issubset(registry):
        fail(f"registry missing root fields: {sorted(required_root - set(registry))}")
    status_values = set(schema["properties"]["status"]["enum"])
    if registry["status"] not in status_values:
        fail("registry status is not defined by the schema")
    if registry["status"] != "IMPLEMENTATION_PENDING":
        fail("this partial registry must remain IMPLEMENTATION_PENDING until all R1 resources are accepted")

    required_fields = set(registry["requiredFields"])
    if required_fields != set(schema["properties"]["resources"]["items"]["required"]):
        fail("registry requiredFields do not match the controlled schema")
    resources = registry["resources"]
    if not resources:
        fail("resource registry must contain the source-backed Party mapping")
    keys = [item.get("resourceKey") for item in resources]
    if len(keys) != len(set(keys)):
        fail("duplicate resourceKey in registry")
    if keys != ["persons.party"]:
        fail("unaccepted or unimplemented resource mappings must not be added")

    expected = resources[0]
    required_values = {
        "resourceKey": "persons.party",
        "ownerModule": "Persons",
        "accessRelationshipOwner": "Persons",
        "scopeResolver": "MDGsm.Persons.Infrastructure.PostgresPartyResourceResolver",
        "failurePolicy": "DEFAULT_DENY",
        "decisionStatus": "MAPPED",
    }
    for field, value in required_values.items():
        if expected.get(field) != value:
            fail(f"persons.party {field} must equal {value!r}")
    if expected.get("permissionKeys") != ["persons.read"]:
        fail("persons.party must map only the implemented persons.read path")
    if expected.get("allowedScopeTypes") != ["BUSINESS"]:
        fail("persons.party scope must remain the explicit current BUSINESS read path")
    if expected.get("runtimeEligible") is not False:
        fail("persons.party must not be runtime eligible")
    if not expected.get("recordAccessPolicy") or not expected.get("auditPolicy"):
        fail("record access and audit policies must be explicit")
    if PartyRegistryStatusNotAccepted(expected):
        fail("registry must not assert owner acceptance or test acceptance without the corresponding gate")

    source_contract = expected.get("sourceContract", "")
    if not (ROOT / source_contract).is_file():
        fail(f"source contract reference does not exist: {source_contract}")
    test_refs = expected.get("testReferences", [])
    if not test_refs:
        fail("testReferences must not be empty")
    for reference in test_refs:
        if not (ROOT / reference).is_file():
            fail(f"test reference does not exist: {reference}")

    schema_scope_types = set(
        schema["properties"]["resources"]["items"]["properties"]["allowedScopeTypes"]["items"]["enum"]
    )
    if not set(expected["allowedScopeTypes"]).issubset(schema_scope_types):
        fail("registry contains an unsupported Scope type")

    permission_rows = permissions.get("permissions", [])
    if len(permission_rows) != 63:
        fail("the owner-approved permission projection must contain 63 entries")
    if any(row.get("runtimeEligible") is not False for row in permission_rows):
        fail("no permission may become runtime eligible through IA-G3")
    permission_keys = {row.get("permissionKey") for row in permission_rows}
    if not set(expected["permissionKeys"]).issubset(permission_keys):
        fail("registry references a key absent from the owner-approved permission projection")

    resolver_path = ROOT / "src/Modules/Persons/Infrastructure/PostgresPartyResourceResolver.cs"
    resolver = resolver_path.read_text(encoding="utf-8")
    if "FOR SHARE" not in resolver or "PartyResourceResolutionStatus.Unavailable" not in resolver:
        fail("source resolver must hold a row-share lock and expose Unavailable")
    if "ReferenceEquals(postgresTransaction.Connection, postgresConnection)" not in resolver:
        fail("source resolver must reject a mismatched caller transaction")

    program_path = ROOT / "src/Host/Api/Program.cs"
    program = program_path.read_text(encoding="utf-8")
    order = [
        program.find("EvaluateCurrentPermissionInTransactionAsync"),
        program.find("resourceResolver.ResolveAsync"),
        program.find("parties.GetAsync(\n            partyGuid"),
    ]
    if any(index < 0 for index in order) or order != sorted(order):
        fail("Party detail route must evaluate permission, resolve resource and materialize in that order")
    if "PartyResourceResolutionStatus.Unavailable" not in program:
        fail("API must map unavailable resource resolution to a fail-closed response")
    if "RoleCatalog.Technician" not in program:
        fail("Technician must remain denied until RepairOperations assignment evidence exists")

    print(
        "PASS: IdentityAccess Resource Registry schema, source-backed Persons Party mapping, "
        "owner/test references, same-transaction resolver boundary, and non-runtime authorization."
    )
    print(
        "PASS: Organization, RepairAssignment and all unmapped resources remain absent/blocked; "
        "all 63 permission entries remain runtimeEligible=false."
    )


def PartyRegistryStatusNotAccepted(resource: dict) -> bool:
    return resource.get("decisionStatus") not in {"MAPPED"} or resource.get("runtimeEligible") is True


if __name__ == "__main__":
    main()
