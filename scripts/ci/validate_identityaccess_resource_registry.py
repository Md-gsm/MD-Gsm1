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
    if "PRODUCT_OWNER_APPROVED_TO_COMPLETE_IA_G3_STAGES_1_TO_4" not in registry["ownerDirection"].get("continuationAuthorization", ""):
        fail("Product Owner continuation authorization for IA-G3 stages 1–4 must be recorded explicitly")
    required_fields = set(registry["requiredFields"])
    if required_fields != set(schema["properties"]["resources"]["items"]["required"]):
        fail("registry requiredFields do not match executable-resource schema")

    executable = registry["resources"]
    if len(executable) != 1 or executable[0].get("resourceKey") != "persons.party":
        fail("only source-backed Persons Party Resolver may appear in resources[]")
    bootstrap_key = "organization.bootstrap.assign_initial_owner_resources"
    if any(bootstrap_key in row.get("permissionKeys", []) for row in executable):
        fail("BOOTSTRAP_ONLY must never be published as an executable Resource Resolver permission")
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
    if len(permission_rows) != 69:
        fail("owner-approved Permission projection must contain 69 entries: 63 role-grantable + five USER_GRANT_ONLY + one BOOTSTRAP_ONLY")
    bootstrap_key = "organization.bootstrap.assign_initial_owner_resources"
    bootstrap_rows = [row for row in permission_rows if row.get("authorizationMode") == "BOOTSTRAP_ONLY"]
    if len(bootstrap_rows) != 1 or bootstrap_rows[0].get("permissionKey") != bootstrap_key:
        fail("permission projection must contain exactly the approved BOOTSTRAP_ONLY key")
    bootstrap = bootstrap_rows[0]
    if bootstrap.get("baseRoleGrants") != [] or bootstrap.get("ownerDefaultGrant") is not False:
        fail("BOOTSTRAP_ONLY must not enter any ordinary Role or Owner default grant")
    if bootstrap.get("runtimeEligible") is not False or bootstrap.get("scopeTypesAllowed") != ["INSTALLATION_SETUP"]:
        fail("BOOTSTRAP_ONLY must remain pre-login setup-only and non-runtime")

    if any(row.get("runtimeEligible") is not False for row in permission_rows):
        fail("no Permission may become runtime eligible through IA-G3")
    permission_keys = {row.get("permissionKey") for row in permission_rows}
    covered: set[str] = set()
    bootstrap_policies = [
        policy for policy in registry["crossCuttingPermissionPolicies"]
        if bootstrap_key in policy.get("permissionKeys", [])
    ]
    if len(bootstrap_policies) != 1:
        fail("exactly one cross-cutting policy must account for the BOOTSTRAP_ONLY Permission")
    bootstrap_policy = bootstrap_policies[0]
    if "BOOTSTRAP_ONLY" not in bootstrap_policy.get("policy", "") or "INSTALLATION_SETUP" not in bootstrap_policy.get("policy", ""):
        fail("Bootstrap policy must preserve BOOTSTRAP_ONLY and INSTALLATION_SETUP boundaries")
    if "atomic same-transaction consumption" not in bootstrap_policy.get("policy", ""):
        fail("Bootstrap policy must require atomic same-transaction consumption")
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
    disposable_scope_keys = {
        "organization.branch": "MDGsm.Organization.Infrastructure.PostgresOrganizationScopeResolver.ResolveBranchAsync",
        "organization.warehouse": "MDGsm.Organization.Infrastructure.PostgresOrganizationScopeResolver.ResolveWarehouseAsync",
        "organization.account_branch_assignment": "MDGsm.Organization.Infrastructure.PostgresOrganizationScopeResolver.ResolveBranchAsync",
        "organization.account_warehouse_assignment": "MDGsm.Organization.Infrastructure.PostgresOrganizationScopeResolver.ResolveWarehouseAsync",
    }
    for key, expected_resolver in disposable_scope_keys.items():
        row = by_key[key]
        if row["resolverStatus"] != "TESTED_DISPOSABLE_ONLY":
            fail(f"{key} must remain TESTED_DISPOSABLE_ONLY, never production-ready")
        if row.get("scopeResolver") != expected_resolver:
            fail(f"{key} must identify the exact tested source Resolver")
        if row.get("runtimeEligible") is not False or not row.get("blockingReasons"):
            fail(f"{key} must retain production blockers and runtimeEligible=false")
        required_proof_refs = {
            "src/Modules/Organization/Infrastructure/PostgresOrganizationScopeResolver.cs",
            "tests/MDGsm.Domain.Tests/Organization/OrganizationScopeResolverPostgresTests.cs",
            "tests/MDGsm.Domain.Tests/Fixtures/OrganizationResourceScopeFixture.sql",
        }
        if not required_proof_refs.issubset(set(row["sourceReferences"])):
            fail(f"{key} must cite the exact source adapter, integration test, and disposable fixture")
    if any(by_key[key]["resolverStatus"] != "BLOCKED_SCHEMA_AUTHORIZATION" for key in
           ("organization.organization", "organization.organization_unit", "organization.employee",
            "organization.employment", "organization.storage_location")):
        fail("Migration 0019 must not be generalized to Organization aggregates outside its reserved Branch/Warehouse slice")
    finance_subaccount = by_key["finance.party_subaccount"]
    if finance_subaccount["resolverStatus"] != "SOURCE_PRESENT_NO_RESOLVER":
        fail("Finance Party subaccount must not claim a Resolver that is absent from source")
    if finance_subaccount.get("scopeResolver") is not None:
        fail("Finance Party subaccount must not publish a missing Resolver as a source contract")
    if finance_subaccount.get("runtimeEligible") is not False or not finance_subaccount.get("blockingReasons"):
        fail("Finance Party subaccount must retain production blockers and runtimeEligible=false")
    finance_proof_refs = {
        "database/migrations/0006_finance_party_accounts.sql",
        "src/Modules/Finance/Infrastructure/Accounts/PostgresPartyAccountProvisioner.cs",
        "src/Modules/Persons/Infrastructure/PostgresPartyReferenceValidator.cs",
        "tests/MDGsm.Domain.Tests/FinancePartyAccountIntegrationTests.cs",
        "docs/persons/consumer-registry.json",
    }
    if not finance_proof_refs.issubset(set(finance_subaccount["sourceReferences"])):
        fail("Finance Party subaccount must cite its exact schema, provisioner, PartyId validator and integration tests")
    identity_resolvers = {
        "identity.account": "ResolveAccountAsync",
        "identity.credential_recovery": "ResolveRecoveryChallengeAsync",
        "identity.role_assignment": "ResolveRoleAssignmentAsync",
        "identity.permission_policy": "ResolvePermissionPolicyAsync",
        "identity.session": "ResolveSessionAsync",
        "identity.session_policy": "ResolveSessionPolicyAsync",
    }
    for key, method in identity_resolvers.items():
        row = by_key[key]
        if row["resolverStatus"] != "TESTED_DISPOSABLE_ONLY":
            fail(f"{key} must remain TESTED_DISPOSABLE_ONLY: disposable PostgreSQL evidence does not grant production or Runtime authorization")
        if row.get("scopeResolver") != f"MDGsm.Infrastructure.IdentityAccess.PostgresIdentityAccessResourceResolver.{method}":
            fail(f"{key} must identify the exact source-owned IdentityAccess Resolver method")
        if row.get("runtimeEligible") is not False or not row.get("blockingReasons"):
            fail(f"{key} must remain fail-closed and runtime-ineligible")
        required_identity_refs = {
            "database/migrations/0003_identityaccess_core.sql",
            "src/BuildingBlocks/MDGsm.Infrastructure/IdentityAccess/PostgresIdentityAccessStores.cs",
            "src/BuildingBlocks/MDGsm.Infrastructure/IdentityAccess/PostgresIdentityAccessResourceResolver.cs",
            "tests/MDGsm.Domain.Tests/IdentityAccess/IdentityAccessResourceResolverPostgresTests.cs",
            "docs/security/MDG-IDENTITYACCESS-RESOURCE-RESOLVER-CONTRACT-001_v0.1.md",
        }
        if not required_identity_refs.issubset(set(row["sourceReferences"])):
            fail(f"{key} must cite its migration, owner adapter, Resolver, PostgreSQL proof and contract")
        for ref in required_identity_refs:
            require_reference(ref, key)

    if by_key["repairs.technician_assignment"]["resolverStatus"] != "DISABLED_R1":
        fail("RepairOperations assignment must remain disabled while R1 intake is disabled")
    if registry["ownerDirection"]["decisionStatus"] != "OWNER_DIRECTED_PREPARED_PENDING_OWNER_SIGNOFF":
        fail("acceptance scope must be limited to inventory/design")
    if "reviewer does not accept" not in registry["ownerDirection"]["reviewerRole"].lower():
        fail("reviewer authority must be review-only")

    resolver = (ROOT / "src/Modules/Persons/Infrastructure/PostgresPartyResourceResolver.cs").read_text(encoding="utf-8")
    if "FOR SHARE" not in resolver or "PartyResourceResolutionStatus.Unavailable" not in resolver:
        fail("Persons Resolver must hold row-share lock and expose Unavailable")
    if "ReferenceEquals(postgresTransaction.Connection, postgresConnection)" not in resolver:
        fail("Persons Resolver must reject mismatched caller transaction")

    print(f"PASS: {len(inventory)} R1 Resource entries cover all {len(permission_keys)} Permission keys; missing sources fail closed.")
    print("PASS: persons.party remains the only Permission-enabled resource mapping; Organization/Finance and six IdentityAccess resolvers are TESTED_DISPOSABLE_ONLY and production-blocked.")
    print("PASS: RepairOperations remains disabled in R1; other source-owned Resolver families remain blocked/disabled/pending.")

if __name__ == "__main__":
    main()
