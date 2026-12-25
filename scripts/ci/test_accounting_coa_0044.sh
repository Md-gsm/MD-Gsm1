#!/usr/bin/env bash
set -euo pipefail

: "${MDGSM_TEST_DB:?MDGSM_TEST_DB must identify the marked disposable PostgreSQL database}"
if [[ ! "$MDGSM_TEST_DB" =~ ^mdgsm_(ci_disposable|identityaccess_disposable)_[0-9]+_[0-9]+$ ]]; then
  echo "Refusing COA 0044 proof on non-disposable database: $MDGSM_TEST_DB" >&2
  exit 2
fi

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$repo_root"

migration_path="database/migrations/0044_accounting_coa_canonical_features.sql"
proof_path="tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/chart-of-accounts-0044-canonical-features-proof.sql"
domain_path="src/Modules/Accounting/Domain/AccountDefinition.cs"
domain_tests="tests/MDGsm.Domain.Tests/Accounting/AccountCanonicalGateTests.cs"
registry_path="docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md"
windows_runner="scripts/Invoke-PostgreSQL18WindowsMigrationTest.ps1"
workflow=".github/workflows/persons-module-gates.yml"

python3 scripts/ci/validate_coa_canonical_features_0044.py \
  --migration "$migration_path" --proof "$proof_path" \
  --domain-definition "$domain_path" --domain-tests "$domain_tests" \
  --registry "$registry_path" --windows-runner "$windows_runner" --workflow "$workflow"

actual_sha="$(sha256sum "$migration_path" | awk '{print $1}')"
manifest_count="$(awk -v p="$migration_path" '$2==p {count++} END {print count+0}' SHA256SUMS.txt)"
manifest_sha="$(awk -v p="$migration_path" '$2==p {print $1}' SHA256SUMS.txt)"
registry_line="$(grep -F '| 0044 |' "$registry_path" || true)"
registry_count="$(grep -Fc '| 0044 |' "$registry_path" || true)"
registry_sha="$(sed -nE 's/.*SQL SHA-256 `([0-9a-f]{64})`.*/\1/p' <<<"$registry_line")"
registry_status="$(cut -d'|' -f5 <<<"$registry_line" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
if [[ "$manifest_count" != 1 || "$registry_count" != 1 || "$manifest_sha" != "$actual_sha" || "$registry_sha" != "$actual_sha" ]] ||
   [[ "$registry_status" != AUTHORIZED_IN_PR* && "$registry_status" != VERIFIED_DISPOSABLE* ]]; then
  printf 'COA 0044 fingerprint mismatch: actual=%s manifest_count=%s manifest=%s registry_count=%s registry=%s status=%s\n' \
    "$actual_sha" "$manifest_count" "$manifest_sha" "$registry_count" "$registry_sha" "$registry_status" >&2
  exit 1
fi

marker="$(psql -d postgres -tA -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid,'pg_database'),'') FROM pg_database WHERE datname='$MDGSM_TEST_DB';")"
if [[ "$marker" != *MDGSM_DISPOSABLE_TEST_DB* ]]; then
  echo "Refusing COA 0044 proof: disposable marker absent." >&2
  exit 2
fi

psql -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -f "$proof_path"
history="$(psql -d "$MDGSM_TEST_DB" -tA -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(migration_version)::text FROM mdgsm_migration_history;")"
[[ "$history" == "37|46" ]]
stored="$(psql -d "$MDGSM_TEST_DB" -tA -v ON_ERROR_STOP=1 -c "SELECT sha256 FROM mdgsm_migration_history WHERE migration_version=44;")"
[[ "$stored" == "$actual_sha" ]]

: "${ConnectionStrings__MDGsmDatabase:?Application migration runner connection string required}"
replay="$(dotnet run --project tools/MDGsm.DbMigrator/MDGsm.DbMigrator.csproj --configuration Release --no-build --no-restore 2>&1)"
echo "$replay"
grep -q 'newlyApplied=0;' <<<"$replay"

tmp="$(mktemp -d)"
corrupted=0
restore_checksum() {
  if [[ "$corrupted" == 1 ]]; then
    psql -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256='$stored' WHERE migration_version=44;"
  fi
  rm -rf "$tmp"
}
trap restore_checksum EXIT

psql -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256=repeat('0',64) WHERE migration_version=44;"
corrupted=1
set +e
dotnet run --project tools/MDGsm.DbMigrator/MDGsm.DbMigrator.csproj --configuration Release --no-build --no-restore >"$tmp/out" 2>&1
status=$?
set -e
if [[ $status -eq 0 ]] || ! grep -q 'name or checksum mismatch' "$tmp/out"; then
  cat "$tmp/out" >&2
  echo "Changed Migration 0044 checksum was not rejected." >&2
  exit 1
fi
psql -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256='$stored' WHERE migration_version=44;"
corrupted=0
echo "PASS: COA 0044 canonical feature evidence, source lineage, immutable versioning, PostgreSQL replay and changed-checksum rejection."
