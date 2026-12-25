#!/usr/bin/env bash
set -euo pipefail

: "${MDGSM_TEST_DB:?MDGSM_TEST_DB is required}"
: "${ConnectionStrings__MDGsmDatabase:?Application migration runner connection string is required}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
migration="$root/database/migrations/0047_accounting_coa_posting_matrix_design.sql"
matrix="$root/src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v1.json"
proof="$root/tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/chart-of-accounts-0047-posting-matrix-proof.sql"
manifest="$root/SHA256SUMS.txt"
registry="$root/docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md"
actual_sha="$(sha256sum "$migration" | awk '{print $1}')"
matrix_sha="$(sha256sum "$matrix" | awk '{print $1}')"

marker="$(psql -d postgres -tA -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid,'pg_database'),'') FROM pg_database WHERE datname='$MDGSM_TEST_DB';")"
if [[ "$marker" != *MDGSM_DISPOSABLE_TEST_DB* ]]; then
  echo "Refusing COA 0047 proof: disposable database marker is absent." >&2
  exit 2
fi

grep -Fq "$actual_sha  database/migrations/0047_accounting_coa_posting_matrix_design.sql" "$manifest"
grep -Fq "$matrix_sha  src/Modules/Accounting/Domain/PostingMatrix/coa-7b-v1.json" "$manifest"
grep -Fq 'SQL SHA-256 \\x60'\"$actual_sha\"'\\x60' "$registry"
grep -Fq "$matrix_sha" "$migration"

python "$root/scripts/ci/validate_accounting_posting_matrix_0047.py" \
  --matrix "$matrix" --migration "$migration" --proof "$proof" \
  --domain "$root/src/Modules/Accounting/Domain/PostingMatrixDesign.cs" \
  --domain-project "$root/src/Modules/Accounting/Domain/MDGsm.Accounting.Domain.csproj" \
  --tests "$root/tests/MDGsm.Domain.Tests/Accounting/PostingMatrixDesignTests.cs" \
  --registry "$registry" --manifest "$manifest" \
  --windows-runner "$root/scripts/Invoke-PostgreSQL18WindowsMigrationTest.ps1" \
  --windows-checksum "$root/scripts/ci/Test-AccountingPostingMatrix0047Checksum.ps1" \
  --persons-workflow "$root/.github/workflows/persons-module-gates.yml" \
  --o20-workflow "$root/.github/workflows/o20-database-security.yml" \
  --installer-provision "$root/installer/Provision-MDGsmCentralDatabase.ps1" \
  --installer-apply "$root/installer/Apply-MDGsmApplicationMigrations.ps1" \
  --windows-service-tests "$root/scripts/Test-WindowsServiceInstaller.ps1" \
  --disposable-script "$root/scripts/Start-MDGsm-DisposableTest.ps1" \
  --smoke-script "$root/scripts/Invoke-Stage7-PostgresSmokeTest.ps1" \
  --validator-0043 "$root/scripts/ci/validate_coa_hierarchy_0043.py" \
  --shell-0044 "$root/scripts/ci/test_accounting_coa_0044.sh" \
  --shell-0045 "$root/scripts/ci/test_accounting_coa_0045.sh" \
  --shell-0046 "$root/scripts/ci/test_accounting_coa_0046.sh" \
  --checksum-0045 "$root/scripts/ci/Test-AccountingCoa0045Checksum.ps1" \
  --checksum-0046 "$root/scripts/ci/Test-AccountingCoa0046Checksum.ps1" \
  --organization-tests "$root/tests/MDGsm.Domain.Tests/Organization/FirstRunOrganizationPostgresIntegrationTests.cs"

psql -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -f "$proof"
history="$(psql -d "$MDGSM_TEST_DB" -tA -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;")"
[[ "$history" == "38|47" ]]
stored="$(psql -d "$MDGSM_TEST_DB" -tA -v ON_ERROR_STOP=1 -c "SELECT sha256 FROM mdgsm_migration_history WHERE migration_version=47;")"
[[ "$stored" == "$actual_sha" ]]

replay="$(dotnet run --project "$root/tools/MDGsm.DbMigrator/MDGsm.DbMigrator.csproj" --configuration Release --no-build --no-restore 2>&1)"
echo "$replay"
grep -q 'newlyApplied=0;' <<<"$replay"

tmp="$(mktemp -d)"
corrupted=0
restore_checksum() {
  if [[ "$corrupted" == 1 ]]; then
    psql -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256='$stored' WHERE migration_version=47;"
  fi
  rm -rf "$tmp"
}
trap restore_checksum EXIT

psql -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256=repeat('0',64) WHERE migration_version=47;"
corrupted=1
set +e
dotnet run --project "$root/tools/MDGsm.DbMigrator/MDGsm.DbMigrator.csproj" --configuration Release --no-build --no-restore >"$tmp/replay.log" 2>&1
replay_status=$?
set -e
if [[ "$replay_status" -eq 0 ]] || ! grep -qi 'name or checksum mismatch' "$tmp/replay.log"; then
  cat "$tmp/replay.log"
  echo "Changed Migration 0047 checksum was not rejected." >&2
  exit 1
fi
psql -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256='$stored' WHERE migration_version=47;"
corrupted=0
echo "PASS: Migration 0047 exact replay and changed-checksum rejection."
