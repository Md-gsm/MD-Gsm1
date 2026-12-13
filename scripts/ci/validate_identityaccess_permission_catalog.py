#!/usr/bin/env python3
"""Validate the owner-approved IdentityAccess v2.0 permission source and C# projection."""
from __future__ import annotations

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CATALOG_PATH = ROOT / "identityaccess-permissions.json"
CS_PATH = ROOT / "src/Modules/IdentityAccess/Domain/PermissionCatalog.cs"
ROLE_PATH = ROOT / "src/Modules/IdentityAccess/Domain/IdentityAccessPrimitives.cs"
STORE_PATH = ROOT / "src/BuildingBlocks/MDGsm.Infrastructure/IdentityAccess/PostgresIdentityAccessStores.cs"
SOURCE_DOC = ROOT / "docs/security/MDG-IDENTITYACCESS-PERMISSION-MATRIX-001_v2.0_ARCHIVE_20261213.md"
REGISTRY_PATH = ROOT / "docs/security/identityaccess-resource-registry.template.json"
REGISTRY_SCHEMA_PATH = ROOT / "docs/security/identityaccess-resource-registry.schema.json"

def fail(message: str) -> None:
    print(f"IdentityAccess catalog validation failed: {message}", file=sys.stderr)
    raise SystemExit(1)

catalog = json.loads(CATALOG_PATH.read_text(encoding="utf-8"))
permissions = catalog.get("permissions", [])
keys = [item.get("permissionKey") for item in permissions]
if len(keys) != 63 or len(set(keys)) != len(keys):
    fail(f"expected 63 unique keys (62 base + audit.read extension), found {len(keys)}")
if catalog.get("basePermissionCount") != 62:
    fail("basePermissionCount must remain 62")
if catalog.get("runtimeAuthorization") is not False:
    fail("runtimeAuthorization must remain false until all v2.0 gates are met")
if any(item.get("runtimeEligible") is not False for item in permissions):
    fail("no permission may be runtime-eligible while execution metadata is unresolved")
if any(item.get("resource") != "UNRESOLVED" or item.get("operationClass") != "UNRESOLVED" for item in permissions):
    fail("this baseline must not invent unresolved Resource/Operation mappings")
if "audit.read" not in keys:
    fail("approved audit.read extension is missing")
audit = next(item for item in permissions if item["permissionKey"] == "audit.read")
if audit.get("policyStatus") != "OWNER_APPROVED_EXTENSION" or audit.get("baseRoleGrants") != []:
    fail("audit.read must remain an owner-only extension with no employee base grants")
for candidate in catalog.get("unapprovedCandidates", []):
    if candidate in keys:
        fail(f"unapproved candidate was activated: {candidate}")
for code_only in catalog.get("inactiveCodeOnlyKeys", []):
    if code_only in keys:
        fail(f"inactive code-only key was activated: {code_only}")
required_fields = {
    "resource", "operationClass", "businessAction", "userOverridePolicy",
    "scopeTypesAllowed", "scopeOwnerModule", "scopeResolver",
    "recordAccessPolicy", "approvalPolicy", "approverPermission",
    "thresholdPolicy", "sodPolicy", "ownerException", "sessionRestriction",
    "sensitiveDataClass", "failurePolicy", "auditPolicy", "sourceReference",
    "decisionStatus", "testCases",
}
for item in permissions:
    missing = required_fields - item.keys()
    if missing:
        fail(f"{item.get('permissionKey')}: missing metadata fields {sorted(missing)}")
    if item.get("decisionStatus") != "OWNER_APPROVED":
        fail(f"{item.get('permissionKey')}: decisionStatus must be OWNER_APPROVED")

employee_roles = catalog.get("employeeRoles", [])
if len(employee_roles) != 9 or "super_admin" in employee_roles:
    fail("exactly nine employee roles are permitted; super_admin is the owner identity")
if set(employee_roles) != set(catalog.get("roleGrants", {})):
    fail("roleGrants must cover exactly the employeeRoles")

# The per-permission role grants and role-level projection must be identical.
for role in employee_roles:
    row_grants = sorted(
        item["permissionKey"]
        for item in permissions
        if role in item.get("baseRoleGrants", [])
    )
    role_grants = sorted(catalog["roleGrants"][role])
    if row_grants != role_grants:
        fail(f"permission rows and roleGrants projection differ for role {role}")

cs = CS_PATH.read_text(encoding="utf-8")
match = re.search(r"AllPermissions\s*=\s*\[([\s\S]*?)\];", cs)
if not match:
    fail("cannot parse C# AllPermissions")
cs_keys = re.findall(r'"([^"]+)"', match.group(1))
if cs_keys != keys:
    fail("C# PermissionCatalog keys/order differ from identityaccess-permissions.json")

for role in employee_roles:
    role_match = re.search(rf"\[RoleCatalog\.{re.escape(role.title())}\]\s*=\s*Set\(([\s\S]*?)\)", cs)
    if not role_match:
        fail(f"cannot parse C# grant set for role {role}")
    actual = sorted(set(re.findall(r'"([^"]+)"', role_match.group(1))))
    expected = sorted(catalog["roleGrants"][role])
    if actual != expected:
        fail(f"C# grant set differs from JSON for role {role}")

if not re.search(r"\[RoleCatalog\.SuperAdmin\]\s*=\s*Set\(AllPermissions\)", cs):
    fail("super_admin must be the owner-only projection over all defined permissions")
role_source = ROLE_PATH.read_text(encoding="utf-8")
if "EmployeeRoles" not in role_source or "IsAssignableEmployeeRole" not in role_source:
    fail("RoleCatalog must expose an explicit employee-assignable role set")
employee_block = re.search(r"EmployeeRoles[\s\S]*?new\[\]\s*\{([\s\S]*?)\}\.ToFrozenSet", role_source)
if not employee_block or "SuperAdmin" in employee_block.group(1):
    fail("super_admin must not be in EmployeeRoles")
store = STORE_PATH.read_text(encoding="utf-8")
if store.count("if(!PermissionCatalog.IsKnown(permissionKey)) return Task.FromResult(false);") < 2:
    fail("both permission persistence paths must deny unknown keys")

source_text = SOURCE_DOC.read_text(encoding="utf-8")
if "| `dashboard.assign` | SA, MG |" not in source_text:
    fail("v2.0 policy source must retain dashboard.assign grants for SA and MG")
if catalog["policySource"].get("repositoryCopySha256") != __import__("hashlib").sha256(SOURCE_DOC.read_bytes()).hexdigest():
    fail("registered repository copy hash for the owner-approved v2.0 document is stale")

registry = json.loads(REGISTRY_PATH.read_text(encoding="utf-8"))
registry_schema = json.loads(REGISTRY_SCHEMA_PATH.read_text(encoding="utf-8"))
if registry.get("registryId") != "MDG-IDENTITYACCESS-RESOURCE-REGISTRY-001":
    fail("resource registry template identity is invalid")
if registry.get("status") != "EMPTY_TEMPLATE_NOT_RUNTIME_AUTHORIZED" or registry.get("resources") != []:
    fail("resource registry must remain empty and non-runtime-authorized until owner mapping is accepted")
item_schema = registry_schema.get("properties", {}).get("resources", {}).get("items", {})
if set(registry.get("requiredFields", [])) != set(item_schema.get("required", [])):
    fail("resource registry requiredFields and schema item requirements differ")
if registry_schema.get("properties", {}).get("status", {}).get("enum", [None])[0] != "EMPTY_TEMPLATE_NOT_RUNTIME_AUTHORIZED":
    fail("resource registry schema does not preserve the non-runtime baseline state")

print("PASS: 62 owner-approved base keys + owner-only audit.read; nine employee roles; unknown-key fail-closed; runtime remains gated.")
