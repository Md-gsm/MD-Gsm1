#!/usr/bin/env python3
"""Validate the owner-approved IdentityAccess v2.2 permission source and C# projection."""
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
SOURCE_DOC = ROOT / "docs/security/MDG-IDENTITYACCESS-PERMISSION-MATRIX-001_v2.1.md"
REGISTRY_PATH = ROOT / "docs/security/identityaccess-resource-registry.template.json"
REGISTRY_SCHEMA_PATH = ROOT / "docs/security/identityaccess-resource-registry.schema.json"

def fail(message: str) -> None:
    print(f"IdentityAccess catalog validation failed: {message}", file=sys.stderr)
    raise SystemExit(1)

catalog = json.loads(CATALOG_PATH.read_text(encoding="utf-8"))
permissions = catalog.get("permissions", [])
keys = [item.get("permissionKey") for item in permissions]
BOOTSTRAP_KEY = "organization.bootstrap.assign_initial_owner_resources"
if len(keys) != 70 or len(set(keys)) != len(keys):
    fail(f"expected 70 unique keys (62 base + audit.read + five USER_GRANT_ONLY + one BOOTSTRAP_ONLY + one Owner-approved extension), found {len(keys)}")
if catalog.get("catalogVersion") != "2.2.1" or catalog.get("policySource", {}).get("documentVersion") != "2.1":
    fail("catalog must be 2.2.1 over the unchanged v2.1 policy-source document")
if catalog.get("defaultAuthorizationMode") != "ROLE_GRANTABLE":
    fail("ordinary permission keys must default to ROLE_GRANTABLE")
if catalog.get("basePermissionCount") != 62:
    fail("basePermissionCount must remain 62")
if catalog.get("ownerApprovedExtensionPermissions") != ["finance.period.create"] or catalog.get("ownerApprovedExtensionPermissionCount") != 1:
    fail("the exact Product Owner-approved FiscalPeriod create extension must remain separately enumerated")
period_create = next((item for item in permissions if item.get("permissionKey") == "finance.period.create"), None)
if period_create is None or period_create.get("policyStatus") != "OWNER_APPROVED_EXTENSION" or period_create.get("baseRoleGrants") != ["accountant"] or period_create.get("ownerDefaultGrant") is not True:
    fail("finance.period.create must be an Accountant + Owner-approved role-grantable extension")
if period_create.get("authorizationMode") != "ROLE_GRANTABLE" or period_create.get("runtimeEligible") is not False or period_create.get("decisionStatus") != "OWNER_APPROVED":
    fail("finance.period.create must remain live-session evaluated and not runtime-preactivated")
if catalog.get("runtimeAuthorization") is not False:
    fail("runtimeAuthorization must remain false until all v2.1 gates are met")
if any(item.get("runtimeEligible") is not False for item in permissions):
    fail("no permission may be runtime-eligible while execution metadata is unresolved")
owner_managed_keys = [
    "organization.assignments.read",
    "organization.assignments.create",
    "organization.assignments.change",
    "organization.assignments.revoke",
    "organization.assignments.approve",
]
owner_managed = [item for item in permissions if item.get("authorizationMode") == "USER_GRANT_ONLY"]
if catalog.get("ownerManagedPermissionKeys") != owner_managed_keys or catalog.get("ownerManagedPermissionCount") != 5:
    fail("owner-managed permission projection must contain the exact five reserved keys")
if sorted(item.get("permissionKey") for item in owner_managed) != sorted(owner_managed_keys):
    fail("exactly the five reserved Organization permissions must use USER_GRANT_ONLY")
for item in owner_managed:
    if item.get("baseRoleGrants") != [] or item.get("ownerDefaultGrant") is not False:
        fail(f"{item.get('permissionKey')}: USER_GRANT_ONLY cannot have a Role or default Owner grant")
    if item.get("userOverridePolicy") != "OWNER_EXPLICIT_USER_GRANT_ONLY":
        fail(f"{item.get('permissionKey')}: only explicit Owner User Grants may authorize")
    if item.get("runtimeEligible") is not False or item.get("decisionStatus") != "OWNER_APPROVED":
        fail(f"{item.get('permissionKey')}: reservation is not runtime activation")
bootstrap_only = [item for item in permissions if item.get("authorizationMode") == "BOOTSTRAP_ONLY"]
if len(bootstrap_only) != 1 or bootstrap_only[0].get("permissionKey") != BOOTSTRAP_KEY:
    fail("exactly the approved Organization bootstrap permission must use BOOTSTRAP_ONLY mode")
bootstrap = bootstrap_only[0]
if catalog.get("bootstrapOnlyPermissions") != [BOOTSTRAP_KEY] or catalog.get("bootstrapOnlyPermissionCount") != 1:
    fail("catalog bootstrap-only projection must contain exactly the approved key")
if bootstrap.get("baseRoleGrants") != [] or bootstrap.get("ownerDefaultGrant") is not False:
    fail("BOOTSTRAP_ONLY must have no role grant and ownerDefaultGrant=false")
if catalog.get("bootstrapOnlyScopeTypes") != ["INSTALLATION_SETUP"] or bootstrap.get("scopeTypesAllowed") != ["INSTALLATION_SETUP"]:
    fail("BOOTSTRAP_ONLY must use only the separately declared INSTALLATION_SETUP scope")
if bootstrap.get("resource") != "organization.initial_owner_resource_assignments" or bootstrap.get("operationClass") != "CREATE":
    fail("BOOTSTRAP_ONLY resource/operation must match the exact first-run assignment command")
if bootstrap.get("runtimeEligible") is not False or bootstrap.get("decisionStatus") != "OWNER_APPROVED":
    fail("BOOTSTRAP_ONLY remains owner-approved but not runtime eligible")
if bootstrap.get("userOverridePolicy") != "FORBIDDEN_BOOTSTRAP_ONLY":
    fail("BOOTSTRAP_ONLY must reject User Grant and User Deny")
for item in permissions:
    if item.get("authorizationMode") != "BOOTSTRAP_ONLY" and (item.get("resource") != "UNRESOLVED" or item.get("operationClass") != "UNRESOLVED"):
        fail("ordinary v2.1 permissions must retain unresolved Resource/Operation mappings")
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
    "authorizationMode", "resource", "operationClass", "businessAction", "userOverridePolicy",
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
    if item.get("authorizationMode") not in {"ROLE_GRANTABLE", "BOOTSTRAP_ONLY", "USER_GRANT_ONLY"}:
        fail(f"{item.get('permissionKey')}: authorizationMode must be explicitly classified")
    if item.get("authorizationMode") == "BOOTSTRAP_ONLY" and item["permissionKey"] != BOOTSTRAP_KEY:
        fail(f"{item.get('permissionKey')}: unapproved BOOTSTRAP_ONLY mode")
    if item.get("authorizationMode") in {"ROLE_GRANTABLE", "USER_GRANT_ONLY"} and item["permissionKey"] == BOOTSTRAP_KEY:
        fail("approved bootstrap key must not be classified as an ordinary permission")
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
match = re.search(r"RoleGrantablePermissions\s*=\s*\[([\s\S]*?)\];", cs)
if not match:
    fail("cannot parse C# RoleGrantablePermissions")
cs_keys = re.findall(r'"([^"]+)"', match.group(1))
ordinary_keys = [item["permissionKey"] for item in permissions if item.get("authorizationMode") == "ROLE_GRANTABLE"]
if cs_keys != ordinary_keys:
    fail("C# RoleGrantablePermissions must contain only role-grantable keys and match JSON order")

owner_managed_match = re.search(r"OwnerManagedPermissions\s*=\s*\[([\s\S]*?)\];", cs)
if not owner_managed_match:
    fail("C# OwnerManagedPermissions projection is missing")
cs_owner_managed = re.findall(r'"([^"]+)"', owner_managed_match.group(1))
if cs_owner_managed != owner_managed_keys:
    fail("C# OwnerManagedPermissions must match the exact JSON User-Grant-only projection in order")
if "public static bool IsOwnerManaged(string permission)" not in cs:
    fail("C# PermissionCatalog must expose explicit Owner-managed classification")

bootstrap_constant = re.search(r'BootstrapInitialOwnerResourceAssignments\s*=\s*"([^"]+)"', cs)
if not bootstrap_constant or bootstrap_constant.group(1) != BOOTSTRAP_KEY:
    fail("C# bootstrap permission constant must equal the approved exact key")
bootstrap_match = re.search(r"BootstrapOnlyPermissions\s*=\s*\[([\s\S]*?)\];", cs)
if not bootstrap_match or bootstrap_match.group(1).strip() != "BootstrapInitialOwnerResourceAssignments":
    fail("C# BootstrapOnlyPermissions must contain exactly the approved named constant")
if "public static bool IsBootstrapOnly(string permission)" not in cs:
    fail("C# PermissionCatalog must expose explicit bootstrap-only classification")
if "!IsBootstrapOnly(permission)" not in cs:
    fail("RoleHasPermission must categorically exclude bootstrap-only keys")

for role in employee_roles:
    role_match = re.search(rf"\[RoleCatalog\.{re.escape(role.title())}\]\s*=\s*Set\(([\s\S]*?)\)", cs)
    if not role_match:
        fail(f"cannot parse C# grant set for role {role}")
    actual = sorted(set(re.findall(r'"([^"]+)"', role_match.group(1))))
    expected = sorted(catalog["roleGrants"][role])
    if actual != expected:
        fail(f"C# grant set differs from JSON for role {role}")

if not re.search(r"\[RoleCatalog\.SuperAdmin\]\s*=\s*Set\(RoleGrantablePermissions\)", cs):
    fail("super_admin must be the owner-only projection over all ordinary role-grantable permissions, excluding BOOTSTRAP_ONLY")
role_source = ROLE_PATH.read_text(encoding="utf-8")
if "EmployeeRoles" not in role_source or "IsAssignableEmployeeRole" not in role_source:
    fail("RoleCatalog must expose an explicit employee-assignable role set")
employee_block = re.search(r"EmployeeRoles[\s\S]*?new\[\]\s*\{([\s\S]*?)\}\.ToFrozenSet", role_source)
if not employee_block or "SuperAdmin" in employee_block.group(1):
    fail("super_admin must not be in EmployeeRoles")
store = STORE_PATH.read_text(encoding="utf-8")
bootstrap_deny = re.compile(
    r"if\s*\(\s*PermissionCatalog\.IsBootstrapOnly\(permissionKey\)\s*\)\s*return\s+(?:Task\.FromResult\(false\)|false)\s*;"
)
if len(bootstrap_deny.findall(store)) < 2:
    fail("both persistence-backed permission lookups must hard-deny BOOTSTRAP_ONLY")

unknown_deny = re.compile(
    r"if\s*\(\s*!PermissionCatalog\.IsKnown\(permissionKey\)\s*\)\s*return\s+(?:Task\.FromResult\(false\)|false)\s*;"
)
if len(unknown_deny.findall(store)) < 2:
    fail("both permission persistence paths must deny unknown keys")

adapter = (ROOT / "src/BuildingBlocks/MDGsm.Infrastructure/IdentityAccess/IdentityAccessAuthorizationContractAdapter.cs").read_text(encoding="utf-8")
if adapter.count("PermissionCatalog.IsBootstrapOnly(permissionKey)") < 2:
    fail("both normal IdentityAccess contract evaluators must hard-deny BOOTSTRAP_ONLY")

source_text = SOURCE_DOC.read_text(encoding="utf-8")
if "| `dashboard.assign` | SA, MG |" not in source_text:
    fail("v2.1 policy source must retain dashboard.assign grants for SA and MG")
if catalog["policySource"].get("repositoryCopySha256") != __import__("hashlib").sha256(SOURCE_DOC.read_bytes()).hexdigest():
    fail("registered repository copy hash for the owner-approved v2.1 document is stale")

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

print("PASS: 62 base + audit.read + five USER_GRANT_ONLY + one BOOTSTRAP_ONLY + Owner-approved finance.period.create; normal evaluators hard-deny unknowns; runtime remains gated.")
