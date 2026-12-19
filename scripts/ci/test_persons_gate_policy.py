from __future__ import annotations
import contextlib
import io
import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts" / "ci"))
import validate_persons_gates as gates  # noqa: E402
import write_ci_evidence as evidence_writer  # noqa: E402

class PersonsGatePolicyTests(unittest.TestCase):
    def test_implemented_retention_gate_requires_automated_tests(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            gates.run_retention(ROOT)
        self.assertIn("PASS: temporary-data runtime has its required automated test file.", out.getvalue())

    def test_identity_recovery_challenge_expiry_is_not_temporary_workflow_data(self):
        with tempfile.TemporaryDirectory() as tmp:
            dst = Path(tmp) / "repo"
            shutil.copytree(ROOT, dst, ignore=shutil.ignore_patterns(".git", "bin", "obj", "TestResults", "__pycache__"))
            manifest_path = dst / "docs/persons/persons-module-manifest.json"
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            manifest["temporaryDataRuntimeImplemented"] = False
            manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
            for relative in (
                "src/Modules/Persons/Infrastructure/PostgresTemporaryWorkflowStore.cs",
                "src/Modules/Persons/Infrastructure/TemporaryWorkflowRetentionWorker.cs",
                "database/migrations/0007_persons_temporary_workflows.sql",
                "database/migrations/0012_persons_workflow_promotion_results.sql",
                "src/Modules/Persons/Infrastructure/PostgresTemporaryWorkflowPromotionService.cs",
                "src/Modules/Persons/Infrastructure/PersonsInfrastructureRegistration.cs",
            ):
                target = dst / relative
                if target.exists():
                    target.unlink()
            registration = dst / "src/BuildingBlocks/MDGsm.Infrastructure/Persistence/PersistenceRegistration.cs"
            registration_text = registration.read_text(encoding="utf-8")
            registration.write_text(
                "\\n".join(
                    line for line in registration_text.splitlines()
                    if "PostgresTemporaryWorkflowStore" not in line
                    and "PostgresTemporaryWorkflowPromotionService" not in line
                    and "TemporaryWorkflowRetentionWorker" not in line
                ) + "\\n",
                encoding="utf-8",
            )
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                gates.run_retention(dst)
            self.assertIn("PASS-N/A", out.getvalue())
            self.assertIn("no temporary-data runtime", out.getvalue())

    def test_declared_retention_implementation_without_tests_fails_closed(self):
        with tempfile.TemporaryDirectory() as tmp:
            dst = Path(tmp) / "repo"
            shutil.copytree(ROOT, dst, ignore=shutil.ignore_patterns(".git", "bin", "obj", "TestResults"))
            manifest_path = dst / "docs/persons/persons-module-manifest.json"
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            manifest["temporaryDataRuntimeImplemented"] = True
            manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
            marker = dst / "src/Modules/Persons/Infrastructure/TemporaryWorker.cs"
            marker.write_text("public sealed class TemporaryDataRetentionWorker {}", encoding="utf-8")
            retention_test = dst / "tests/MDGsm.Domain.Tests/Persons/PersonsTemporaryDataRetentionTests.cs"
            if retention_test.exists():
                retention_test.unlink()
            with self.assertRaises(gates.GateFailure):
                gates.run_retention(dst)

    def test_undeclared_retention_runtime_marker_fails_closed(self):
        with tempfile.TemporaryDirectory() as tmp:
            dst = Path(tmp) / "repo"
            shutil.copytree(ROOT, dst, ignore=shutil.ignore_patterns(".git", "bin", "obj", "TestResults"))
            manifest_path = dst / "docs/persons/persons-module-manifest.json"
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            manifest["temporaryDataRuntimeImplemented"] = False
            manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
            marker = dst / "src/Modules/Persons/Infrastructure/TemporaryWorker.cs"
            marker.write_text("public sealed class TemporaryDataRetentionWorker {}", encoding="utf-8")
            with self.assertRaises(gates.GateFailure):
                gates.run_retention(dst)

    def test_missing_merge_classification_fails_registry_gate(self):
        with tempfile.TemporaryDirectory() as tmp:
            dst = Path(tmp) / "repo"
            shutil.copytree(ROOT, dst, ignore=shutil.ignore_patterns(".git", "bin", "obj", "TestResults", "__pycache__"))
            registry_path = dst / "docs/persons/consumer-registry.json"
            registry = json.loads(registry_path.read_text(encoding="utf-8"))
            registry["registeredConsumers"][0].pop("mergeClassification", None)
            registry_path.write_text(json.dumps(registry), encoding="utf-8")
            with self.assertRaisesRegex(gates.GateFailure, "mergeClassification"):
                gates.run_registry(dst)

    def test_duplicate_merge_consumer_registration_fails_registry_gate(self):
        with tempfile.TemporaryDirectory() as tmp:
            dst = Path(tmp) / "repo"
            shutil.copytree(ROOT, dst, ignore=shutil.ignore_patterns(".git", "bin", "obj", "TestResults", "__pycache__"))
            registry_path = dst / "docs/persons/consumer-registry.json"
            registry = json.loads(registry_path.read_text(encoding="utf-8"))
            registry["registeredConsumers"].append(dict(registry["registeredConsumers"][0]))
            registry_path.write_text(json.dumps(registry), encoding="utf-8")
            with self.assertRaisesRegex(gates.GateFailure, "Duplicate PartyId consumer registrations"):
                gates.run_registry(dst)

    def test_unknown_partyid_consumer_fails_registry_gate(self):
        with tempfile.TemporaryDirectory() as tmp:
            dst = Path(tmp) / "repo"
            shutil.copytree(ROOT, dst, ignore=shutil.ignore_patterns(".git", "bin", "obj", "TestResults"))
            consumer = dst / "src/BuildingBlocks/MDGsm.Application/Reporting/PersonReportQuery.cs"
            consumer.parent.mkdir(parents=True)
            consumer.write_text("public sealed record PersonReportQuery(Guid PartyId);", encoding="utf-8")
            with self.assertRaises(gates.GateFailure):
                gates.run_registry(dst)


    def test_g1_authorization_without_external_evidence_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            dst = Path(tmp) / "repo"
            shutil.copytree(ROOT, dst, ignore=shutil.ignore_patterns(".git", "bin", "obj", "TestResults", "__pycache__"))
            manifest_path = dst / "docs/persons/persons-module-manifest.json"
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            manifest["repositoryStage"] = "G1_CONTRACTS"
            manifest["g1Authorized"] = True
            manifest["g1Prerequisites"] = {key: True for key in manifest["g1Prerequisites"]}
            manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
            with self.assertRaisesRegex(gates.GateFailure, r"UNMAPPED|evidence\."):
                gates.run_spec(dst)

    def test_unknown_partyid_in_contract_json_fails_registry_gate(self):
        with tempfile.TemporaryDirectory() as tmp:
            dst = Path(tmp) / "repo"
            shutil.copytree(ROOT, dst, ignore=shutil.ignore_patterns(".git", "bin", "obj", "TestResults"))
            contract = dst / "src/BuildingBlocks/MDGsm.Application/Contracts/ExternalConsumer.json"
            contract.write_text('{"PartyId":"example"}', encoding="utf-8")
            with self.assertRaises(gates.GateFailure):
                gates.run_registry(dst)

    def test_required_jobs_are_unconditionally_scheduled(self):
        workflow_path = ROOT / ".github/workflows/persons-module-gates.yml"
        workflow = workflow_path.read_text(encoding="utf-8")
        gates.run_spec(ROOT)
        self.assertNotRegex(workflow, r"(?m)^\s{4}paths(-ignore)?:")
        with tempfile.TemporaryDirectory() as tmp:
            dst = Path(tmp) / "repo"
            shutil.copytree(ROOT, dst, ignore=shutil.ignore_patterns(".git", "bin", "obj", "TestResults", "__pycache__"))
            bad = dst / ".github/workflows/persons-module-gates.yml"
            content = bad.read_text(encoding="utf-8")
            marker = "  persons-security-tests:\n    name: persons-security-tests\n"
            self.assertIn(marker, content)
            bad.write_text(content.replace(marker, marker + "    if: false\n", 1), encoding="utf-8")
            with self.assertRaisesRegex(gates.GateFailure, "job-level condition"):
                gates.run_spec(dst)

    def test_failed_gate_cannot_be_relabelled_pass_na(self):
        needs = {job: {"result": "success"} for job in evidence_writer.UPSTREAM_JOBS}
        needs["persons-security-tests"] = {"result": "failure"}
        with tempfile.TemporaryDirectory() as tmp:
            trx_dir = Path(tmp)
            (trx_dir / "sample.trx").write_text(
                '<TestRun><Results><UnitTestResult outcome="Passed" testName="synthetic_test" /></Results></TestRun>',
                encoding="utf-8",
            )
            env = {"GITHUB_SHA": "b" * 40, "GITHUB_RUN_ID": "124", "GITHUB_RUN_ATTEMPT": "1"}
            report = evidence_writer.build_evidence(ROOT, needs, trx_dir, env)
        failures = evidence_writer.enforce(report)
        self.assertTrue(any("persons-security-tests' result is failure" in x for x in failures))
        self.assertGreater(report["gateOutcomeCounts"]["FAIL"], 0)

    def test_ci_evidence_manifest_is_traceable_and_redacted(self):
        needs = {job: {"result": "success"} for job in evidence_writer.UPSTREAM_JOBS}
        with tempfile.TemporaryDirectory() as tmp:
            trx_dir = Path(tmp)
            (trx_dir / "sample.trx").write_text(
                '<TestRun><Results><UnitTestResult outcome="Passed" testName="synthetic_test" />'
                '<UnitTestResult outcome="Passed" testName="another_synthetic_test" />'
                '<UnitTestResult outcome="Passed" testName="RAW-TEMPORARY-PII-CI-ARTIFACT-SENTINEL">'
                '<Output><StdOut>RAW-TEMPORARY-PII-CI-ARTIFACT-SENTINEL</StdOut></Output>'
                '</UnitTestResult></Results></TestRun>',
                encoding="utf-8",
            )
            env = {"GITHUB_SHA": "a" * 40, "GITHUB_RUN_ID": "123", "GITHUB_RUN_ATTEMPT": "1"}
            report = evidence_writer.build_evidence(ROOT, needs, trx_dir, env)
        self.assertEqual("a" * 40, report["commitSha"])
        self.assertRegex(report["schemaFingerprintSha256"], r"^[0-9a-f]{64}$")
        self.assertEqual(len(evidence_writer.UPSTREAM_JOBS), report["gateOutcomeCounts"]["PASS"])
        self.assertEqual(3, report["testCounts"]["total"])
        self.assertEqual(3, report["testCounts"]["passed"])
        self.assertFalse(report["redaction"]["containsRawPersonalData"])
        self.assertFalse(report["redaction"]["containsRequestPayloads"])
        self.assertFalse(report["redaction"]["containsCredentials"])
        self.assertNotIn("private-person-name", json.dumps(report))
        self.assertNotIn("RAW-TEMPORARY-PII-CI-ARTIFACT-SENTINEL", json.dumps(report))

    def test_persons_api_route_without_contract_fails_closed(self):
        with tempfile.TemporaryDirectory() as tmp:
            dst = Path(tmp) / "repo"
            shutil.copytree(ROOT, dst, ignore=shutil.ignore_patterns(".git", "bin", "obj", "TestResults"))
            manifest_path = dst / "docs/persons/persons-module-manifest.json"
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            manifest["personsApiImplemented"] = True
            manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
            endpoint = dst / "src/Host/Api/Endpoints/Persons/PersonsEndpoints.cs"
            endpoint.write_text('app.MapGroup("/api/v1/persons");', encoding="utf-8")
            contract = dst / "docs/persons/contracts/persons.openapi.yaml"
            contract.unlink()
            with self.assertRaises(gates.GateFailure):
                gates.run_api(dst)

    def test_acceptance_criteria_map_matches_manifest_without_authorizing_g1(self):
        mapping = gates.load_json(ROOT / "docs/persons/acceptance-gate-map.json")
        self.assertEqual(["AC-%02d" % number for number in range(31, 50)],
                         [item["id"] for item in mapping["criteria"]])
        self.assertEqual({"IMPLEMENTED"}, {item["status"] for item in mapping["criteria"]})
        manifest = gates.load_json(ROOT / "docs/persons/persons-module-manifest.json")
        self.assertTrue(manifest["g1Prerequisites"]["acceptanceCriteriaAc31ToAc49Mapped"])
        self.assertFalse(manifest["g1Authorized"])
        for item in mapping["criteria"]:
            primary = list(ROOT.rglob(item["testFile"]))
            self.assertTrue(primary, item["id"])
            self.assertTrue(any(item["automatedTest"] in path.read_text(encoding="utf-8")
                                for path in primary), item["id"])
            for supporting in item.get("supportingTests", []):
                candidates = list(ROOT.rglob(supporting["testFile"]))
                self.assertTrue(candidates, (item["id"], supporting["testFile"]))
                self.assertTrue(any(supporting["automatedTest"] in path.read_text(encoding="utf-8")
                                    for path in candidates),
                                (item["id"], supporting["automatedTest"]))

    def test_g1_cannot_be_authorized_with_unmapped_acceptance_criteria(self):
        with tempfile.TemporaryDirectory() as tmp:
            dst = Path(tmp) / "repo"
            shutil.copytree(ROOT, dst, ignore=shutil.ignore_patterns(".git", "bin", "obj", "TestResults", "__pycache__"))
            manifest_path = dst / "docs/persons/persons-module-manifest.json"
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            manifest["repositoryStage"] = "G1_CONTRACTS"
            manifest["g1Authorized"] = True
            manifest["g1Prerequisites"] = {key: True for key in manifest["g1Prerequisites"]}
            manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
            with self.assertRaisesRegex(gates.GateFailure, "UNMAPPED|evidence"):
                gates.run_spec(dst)

    def test_windows_postgres18_job_is_required(self):
        with tempfile.TemporaryDirectory() as tmp:
            dst = Path(tmp) / "repo"
            shutil.copytree(ROOT, dst, ignore=shutil.ignore_patterns(".git", "bin", "obj", "TestResults", "__pycache__"))
            workflow_path = dst / ".github/workflows/persons-module-gates.yml"
            workflow = workflow_path.read_text(encoding="utf-8")
            workflow = workflow.replace("  persons-postgres-windows-migrations:\n", "  persons-postgres-windows-migrations_disabled:\n", 1)
            workflow_path.write_text(workflow, encoding="utf-8")
            with self.assertRaisesRegex(gates.GateFailure, "persons-postgres-windows-migrations"):
                gates.run_spec(dst)

    def test_module_contract_projects_are_isolated(self):
        with tempfile.TemporaryDirectory() as tmp:
            dst = Path(tmp) / "repo"
            shutil.copytree(ROOT, dst, ignore=shutil.ignore_patterns(".git", "bin", "obj", "TestResults", "__pycache__"))
            project = dst / "src/Modules/Finance/Contracts/MDGsm.Finance.Contracts.csproj"
            text = project.read_text(encoding="utf-8")
            text = text.replace("</Project>", '<ItemGroup><ProjectReference Include="..\\..\\..\\Persons\\Domain\\Persons.csproj" /></ItemGroup></Project>')
            project.write_text(text, encoding="utf-8")
            with self.assertRaisesRegex(gates.GateFailure, "Finance Contracts project must not depend"):
                gates.run_architecture(dst)

    def test_application_migration_runner_is_required(self):
        with tempfile.TemporaryDirectory() as tmp:
            dst = Path(tmp) / "repo"
            shutil.copytree(ROOT, dst, ignore=shutil.ignore_patterns(".git", "bin", "obj", "TestResults", "__pycache__"))
            (dst / "src/BuildingBlocks/MDGsm.Infrastructure/Persistence/DatabaseMigrationRunner.cs").unlink()
            with self.assertRaisesRegex(gates.GateFailure, "DatabaseMigrationRunner"):
                gates.run_spec(dst)

    def test_postgres_image_must_use_the_approved_digest(self):
        with tempfile.TemporaryDirectory() as tmp:
            dst = Path(tmp) / "repo"
            shutil.copytree(ROOT, dst, ignore=shutil.ignore_patterns(".git", "bin", "obj", "TestResults", "__pycache__"))
            bootstrap_path = dst / "scripts/ci/start-postgres18-linux.sh"
            bootstrap = bootstrap_path.read_text(encoding="utf-8")
            bootstrap = bootstrap.replace("@sha256:5c4783a8cc3f0074912164f94dfa1be4e043438f0f707cf968d7af9a0d31a2c8", "", 1)
            bootstrap_path.write_text(bootstrap, encoding="utf-8")
            with self.assertRaisesRegex(gates.GateFailure, "immutable PostgreSQL 18.6 Bookworm digest"):
                gates.run_spec(dst)

    def test_postgres_bootstrap_uses_isolated_docker_config_and_loopback_only(self):
        bootstrap = (ROOT / "scripts/ci/start-postgres18-linux.sh").read_text(encoding="utf-8")
        self.assertIn('docker --config "$docker_config" pull "$POSTGRES_IMAGE"', bootstrap)
        self.assertIn('--publish 127.0.0.1:5432:5432', bootstrap)
        self.assertIn('--health-cmd "pg_isready -U postgres -d postgres"', bootstrap)
        self.assertIn('version_num" != "180006"', bootstrap)
        self.assertIn('docker rm --force mdgsm-postgres18', (ROOT / ".github/workflows/persons-module-gates.yml").read_text(encoding="utf-8"))
        with tempfile.TemporaryDirectory() as tmp:
            dst = Path(tmp) / "repo"
            shutil.copytree(ROOT, dst, ignore=shutil.ignore_patterns(".git", "bin", "obj", "TestResults", "__pycache__"))
            bootstrap_path = dst / "scripts/ci/start-postgres18-linux.sh"
            content = bootstrap_path.read_text(encoding="utf-8").replace(
                "--publish 127.0.0.1:5432:5432", "--publish 0.0.0.0:5432:5432", 1
            )
            bootstrap_path.write_text(content, encoding="utf-8")
            with self.assertRaisesRegex(gates.GateFailure, "isolation, loopback, health or exact-version controls"):
                gates.run_spec(dst)

    def test_windows_postgres_credentials_use_a_protected_option_file(self):
        script_path = ROOT / "scripts/Invoke-PostgreSQL18WindowsMigrationTest.ps1"
        script = script_path.read_text(encoding="utf-8")
        self.assertIn("'--mode', 'unattended'", script)
        self.assertIn("'--optionfile'", script)
        self.assertIn("SetAccessRuleProtection", script)
        self.assertIn("superpassword=$databasePassword", script)
        self.assertIn("servicepassword=$servicePassword", script)
        self.assertNotIn("'--superpassword'", script)
        self.assertNotIn("'--servicepassword'", script)
        with tempfile.TemporaryDirectory() as tmp:
            dst = Path(tmp) / "repo"
            shutil.copytree(ROOT, dst, ignore=shutil.ignore_patterns(".git", "bin", "obj", "TestResults", "__pycache__"))
            bad = dst / "scripts/Invoke-PostgreSQL18WindowsMigrationTest.ps1"
            content = bad.read_text(encoding="utf-8")
            content = content.replace("'--optionfile', $optionFilePath", "'--superpassword', $databasePassword, '--optionfile', $optionFilePath", 1)
            bad.write_text(content, encoding="utf-8")
            with self.assertRaisesRegex(gates.GateFailure, "credentials must not be passed as process command-line"):
                gates.run_spec(dst)

    def test_public_ci_workflow_does_not_embed_a_static_postgres_password(self):
        workflow_path = ROOT / ".github/workflows/persons-module-gates.yml"
        workflow = workflow_path.read_text(encoding="utf-8")
        bootstrap = (ROOT / "scripts/ci/start-postgres18-linux.sh").read_text(encoding="utf-8")
        self.assertIn("--env POSTGRES_HOST_AUTH_METHOD=trust", bootstrap)
        self.assertNotIn("POSTGRES_PASSWORD=", bootstrap)
        self.assertNotIn("PGPASSWORD=", bootstrap)
        self.assertNotRegex(workflow + bootstrap, r"(?i)(?:^|[;\s])Password\s*=")
        with tempfile.TemporaryDirectory() as tmp:
            dst = Path(tmp) / "repo"
            shutil.copytree(ROOT, dst, ignore=shutil.ignore_patterns(".git", "bin", "obj", "TestResults", "__pycache__"))
            bad = dst / ".github/workflows/persons-module-gates.yml"
            content = bad.read_text(encoding="utf-8")
            content = content.replace("      PGUSER: postgres", "      PGUSER: postgres\n      POSTGRES_PASSWORD: static_test_password", 1)
            bad.write_text(content, encoding="utf-8")
            with self.assertRaisesRegex(gates.GateFailure, "must not embed a static PostgreSQL password"):
                gates.run_spec(dst)

    def test_workflow_actions_are_sha_pinned_and_runs_are_serialized(self):
        workflow = (ROOT / ".github/workflows/persons-module-gates.yml").read_text(encoding="utf-8")
        action_lines = [line.strip().split("uses:", 1)[1].strip() for line in workflow.splitlines() if "uses:" in line]
        self.assertTrue(action_lines)
        self.assertTrue(all("@" in action and len(action.rsplit("@", 1)[1]) == 40 for action in action_lines), action_lines)
        self.assertIn("concurrency:", workflow)
        self.assertIn("cancel-in-progress: true", workflow)

if __name__ == "__main__":
    unittest.main(verbosity=2)
