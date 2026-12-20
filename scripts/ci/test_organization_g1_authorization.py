from __future__ import annotations

import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts" / "ci"))
from validate_organization_g1_authorization import AUTH_PATH, AuthorizationGateError, validate  # noqa: E402


class OrganizationG1AuthorizationTests(unittest.TestCase):
    def _fixture(self) -> tuple[tempfile.TemporaryDirectory, Path, dict]:
        temp = tempfile.TemporaryDirectory()
        root = Path(temp.name)
        for relative in (
            AUTH_PATH,
            "docs/security/MDG-SECURITY-O20E-IMPLEMENTATION-AUTHORIZATION-001_v0.1.md",
            "docs/architecture/MDG-ORGANIZATION-ASSIGNMENT-SCOPE-PHYSICAL-DESIGN-001_v1.8.md",
            "docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md",
            ".github/workflows/persons-module-gates.yml",
            "database/migrations/0019_organization_branch_warehouse_assignments.sql",
            "database/migrations/0020_organization_core_resources.sql",
        ):
            source = ROOT / relative
            target = root / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            if source.is_file():
                shutil.copy2(source, target)
        record = json.loads((root / AUTH_PATH).read_text(encoding="utf-8"))
        return temp, root, record

    def test_owner_implementation_authorization_passes_but_production_remains_disabled(self):
        temp, root, _ = self._fixture()
        with temp:
            results = validate(root)
        self.assertTrue(any("bounded Organization implementation" in item for item in results))
        self.assertTrue(any("production serving remains disabled" in item for item in results))

    def test_g1_cannot_be_enabled_by_owner_implementation_record(self):
        temp, root, record = self._fixture()
        with temp:
            record["authorization"]["g1Authorized"] = True
            (root / AUTH_PATH).write_text(json.dumps(record), encoding="utf-8")
            with self.assertRaisesRegex(AuthorizationGateError, "authorization.g1Authorized"):
                validate(root)

    def test_runtime_serving_cannot_be_enabled_by_owner_implementation_authorization(self):
        temp, root, record = self._fixture()
        with temp:
            record["authorization"]["runtimeEnabled"] = True
            (root / AUTH_PATH).write_text(json.dumps(record), encoding="utf-8")
            with self.assertRaisesRegex(AuthorizationGateError, "authorization.runtimeEnabled"):
                validate(root)

    def test_production_migration_apply_cannot_be_enabled_by_this_record(self):
        temp, root, record = self._fixture()
        with temp:
            record["authorization"]["productionMigrationApplyAuthorized"] = True
            (root / AUTH_PATH).write_text(json.dumps(record), encoding="utf-8")
            with self.assertRaisesRegex(AuthorizationGateError, "productionMigrationApplyAuthorized"):
                validate(root)

    def test_migration_scope_cannot_expand_to_identityaccess_or_new_slot(self):
        temp, root, record = self._fixture()
        with temp:
            record["scope"]["migrationSlots"].append("0034")
            (root / AUTH_PATH).write_text(json.dumps(record), encoding="utf-8")
            with self.assertRaisesRegex(AuthorizationGateError, "migration scope must be exactly"):
                validate(root)

    def test_branch_assignment_cannot_be_used_as_warehouse_access(self):
        temp, root, record = self._fixture()
        with temp:
            record["scope"]["assignmentRules"][0] = "Branch assignment implies Warehouse access."
            (root / AUTH_PATH).write_text(json.dumps(record), encoding="utf-8")
            with self.assertRaisesRegex(AuthorizationGateError, "Branch must not imply Warehouse access"):
                validate(root)

    def test_missing_reserved_migration_fails_closed(self):
        temp, root, _ = self._fixture()
        with temp:
            (root / "database/migrations/0019_organization_branch_warehouse_assignments.sql").unlink()
            with self.assertRaisesRegex(AuthorizationGateError, "authorized reserved migration is missing"):
                validate(root)


if __name__ == "__main__":
    unittest.main()
