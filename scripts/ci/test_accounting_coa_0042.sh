#!/usr/bin/env bash
set -euo pipefail

: "${MDGSM_TEST_DB:?MDGSM_TEST_DB must identify the marked disposable PostgreSQL database}"
if [[ ! "$MDGSM_TEST_DB" =~ ^mdgsm_(ci_disposable|identityaccess_disposable)_[0-9]+_[0-9]+$ ]]; then
  echo "Refusing COA 0042 proof on non-disposable database: $MDGSM_TEST_DB" >&2
  exit 2
fi

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$repo_root"

migration_path="database/migrations/0042_accounting_coa_stage1_audit_register.sql"
proof_path="tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/chart-of-accounts-0042-proof.sql"
python3 scripts/ci/validate_coa_stage1_audit_0042.py --migration "$migration_path" --proof "$proof_path" --first-run-e2e-script scripts/ci/Invoke-O46SetupCompletionE2E.ps1

actual_sha="$(sha256sum "$migration_path" | awk '{print $1}')"
manifest_sha="$(awk -v p="$migration_path" '$2==p {print $1}' SHA256SUMS.txt)"
registry_line="$(grep -F '| 0042 |' docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md || true)"
registry_sha="$(sed -nE 's/.*SQL SHA-256 `([0-9a-f]{64})`.*/\1/p' <<<"$registry_line")"
registry_status="$(cut -d'|' -f5 <<<"$registry_line" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
if [[ "$(wc -l <<<"$manifest_sha" | tr -d ' ')" != 1 || "$manifest_sha" != "$actual_sha" || "$registry_sha" != "$actual_sha" ]] ||
   [[ "$registry_status" != AUTHORIZED_IN_PR* && "$registry_status" != VERIFIED_DISPOSABLE* ]]; then
  echo "COA 0042 checksum/authorization does not match exactly one manifest entry and authorized registry row." >&2
  exit 1
fi

marker="$(psql -d postgres -tA -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid,'pg_database'),'') FROM pg_database WHERE datname='$MDGSM_TEST_DB';")"
if [[ "$marker" != *MDGSM_DISPOSABLE_TEST_DB* ]]; then
  echo "Refusing COA 0042 proof: disposable marker absent." >&2
  exit 2
fi

psql -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -f "$proof_path"
: "${ConnectionStrings__MDGsmDatabase:?Application migration runner connection string required}"
replay="$(dotnet run --project tools/MDGsm.DbMigrator/MDGsm.DbMigrator.csproj --configuration Release --no-build --no-restore 2>&1)"
echo "$replay"
grep -q 'newlyApplied=0;' <<<"$replay"

stored="$(psql -d "$MDGSM_TEST_DB" -tA -v ON_ERROR_STOP=1 -c "SELECT sha256 FROM mdgsm_migration_history WHERE migration_version=42;")"
[[ "$stored" =~ ^[0-9a-f]{64}$ ]]
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
psql -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256=repeat('0',64) WHERE migration_version=42;"
set +e
dotnet run --project tools/MDGsm.DbMigrator/MDGsm.DbMigrator.csproj --configuration Release --no-build --no-restore >"$tmp/out" 2>&1
status=$?
set -e
psql -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256='$stored' WHERE migration_version=42;"
if [[ $status -eq 0 ]] || ! grep -q 'name or checksum mismatch' "$tmp/out"; then
  cat "$tmp/out" >&2
  echo "Changed Migration 0042 checksum was not rejected." >&2
  exit 1
fi

echo "PASS: COA 0042 exact 81-account source/decision audit, 230 source snapshots, exact NULL and conflict registers, immutable lineage, PostgreSQL replay and changed-checksum rejection."
