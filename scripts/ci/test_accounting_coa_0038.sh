#!/usr/bin/env bash
set -euo pipefail

: "${MDGSM_TEST_DB:?MDGSM_TEST_DB must identify the marked disposable PostgreSQL database}"
if [[ ! "$MDGSM_TEST_DB" =~ ^mdgsm_(ci_disposable|identityaccess_disposable)_[0-9]+_[0-9]+$ ]]; then
  echo "Refusing COA 0038 proof on non-disposable database name: $MDGSM_TEST_DB" >&2
  exit 2
fi

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$repo_root"
migration_path="database/migrations/0038_accounting_coa_headers.sql"
manifest_path="SHA256SUMS.txt"
registry_path="docs/data/MIGRATION_SEQUENCE_REGISTRY_FA.md"
actual_sha="$(sha256sum "$migration_path" | awk '{print $1}')"
manifest_sha_lines="$(awk -v path="$migration_path" '$2 == path { print $1 }' "$manifest_path")"
registry_lines="$(grep -F '| 0038 |' "$registry_path" || true)"
registry_sha="$(sed -nE 's/.*SQL SHA-256 `([0-9a-f]{64})`.*/\1/p' <<<"$registry_lines")"
if [[ "$(wc -l <<<"$manifest_sha_lines" | tr -d ' ')" != "1" || "$manifest_sha_lines" != "$actual_sha" ]]; then
  echo "COA 0038 SQL SHA-256 does not match exactly one SHA256SUMS.txt entry." >&2
  exit 1
fi
registry_status="$(cut -d'|' -f5 <<<"$registry_lines" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
if [[ "$(wc -l <<<"$registry_lines" | tr -d ' ')" != "1" || "$registry_sha" != "$actual_sha" || "$registry_status" != VERIFIED_DISPOSABLE* ]]; then
  echo "COA 0038 migration registry state/checksum is missing, stale, or inconsistent with the SQL file." >&2
  exit 1
fi
echo "PASS: COA 0038 SQL checksum matches both SHA256SUMS.txt and VERIFIED_DISPOSABLE migration registry."
marker="$(psql -d postgres -tA -v ON_ERROR_STOP=1 -c "SELECT COALESCE(shobj_description(oid,'pg_database'),'') FROM pg_database WHERE datname='$MDGSM_TEST_DB';")"
if [[ "$marker" != *MDGSM_DISPOSABLE_TEST_DB* ]]; then
  echo "Refusing COA 0038 proof: database marker is absent." >&2
  exit 2
fi

psql -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -f tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/chart-of-accounts-0038-proof.sql

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
psql -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -f tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-0038-concurrency-first.sql >"$tmp/first.out" 2>"$tmp/first.err" &
first_pid=$!
ready=false
for _ in $(seq 1 50); do
  active="$(psql -d "$MDGSM_TEST_DB" -tA -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pg_stat_activity WHERE datname=current_database() AND state='active' AND query LIKE 'SELECT pg_sleep(5)%';")"
  if [[ "$active" == '1' ]]; then ready=true; break; fi
  sleep 0.1
done
if [[ "$ready" != true ]]; then
  kill "$first_pid" || true
  echo 'First COA 0038 concurrent writer did not reach its lock-holding phase.' >&2
  exit 1
fi
set +e
psql -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -f tests/MDGsm.Domain.Tests/Accounting/PostgreSQL/coa-0038-concurrency-second.sql >"$tmp/second.out" 2>"$tmp/second.err"
second_status=$?
wait "$first_pid"
first_status=$?
set -e
if [[ "$first_status" -ne 0 ]]; then cat "$tmp/first.err" >&2; echo 'First COA 0038 writer unexpectedly failed.' >&2; exit 1; fi
if [[ "$second_status" -eq 0 ]]; then echo 'Concurrent duplicate COA 0038 definition version was unexpectedly accepted.' >&2; exit 1; fi
if ! grep -q 'definition version must advance exactly once' "$tmp/second.err"; then
  cat "$tmp/second.err" >&2
  echo 'Second COA 0038 writer failed for an unexpected reason.' >&2
  exit 1
fi
state="$(psql -d "$MDGSM_TEST_DB" -tA -v ON_ERROR_STOP=1 -c "SELECT count(*)::text || '|' || max(definition_version)::text FROM accounting.coa_account_definitions WHERE account_code='1104';")"
expected_state="$(psql -d "$MDGSM_TEST_DB" -tA -v ON_ERROR_STOP=1 -c "SELECT max(definition_version)::text || '|' || max(definition_version)::text FROM accounting.coa_account_definitions WHERE account_code='1104';")"
if [[ "$state" != "$expected_state" ]]; then echo "COA 0038 concurrent definition state mismatch: expected $expected_state, found $state" >&2; exit 1; fi
header_integrity="$(psql -d "$MDGSM_TEST_DB" -tA -v ON_ERROR_STOP=1 -c "
SELECT
 (SELECT count(*) FROM accounting.coa_current_account_canonical_features
   WHERE account_code IN ('1104','1106','1107','1108')
     AND feature_name IN ('Nature','NormalBalance')
     AND feature_status='NOT_APPLICABLE'
     AND canonical_value='null'::jsonb
     AND source_kind='CONTROLLED_WORKPAPER'
     AND source_evidence_status='SOURCE_SNAPSHOT'
     AND source_ref='COA-HEADER-NA-DOMAIN-RULE-0061'
     AND source_locator LIKE '%MDG-COA-GATE-017%'
     AND decision_ref IS NULL AND decision_version IS NULL)::text
 || '|' ||
 (SELECT count(*) FROM accounting.coa_current_account_canonical_fields
   WHERE account_code IN ('1104','1106','1107','1108')
     AND field_name IN ('Nature','NormalBalance')
     AND field_status='NOT_APPLICABLE'
     AND canonical_value='null'::jsonb
     AND source_kind='CONTROLLED_WORKPAPER'
     AND source_evidence_status='SOURCE_SNAPSHOT'
     AND source_ref='COA-HEADER-NA-DOMAIN-RULE-0061'
     AND source_locator LIKE '%MDG-COA-GATE-017%'
     AND decision_ref IS NULL AND decision_version IS NULL)::text
 || '|' ||
 (SELECT count(*) FROM accounting.coa_account_definition_sources s
   JOIN accounting.coa_current_account_definitions d
     ON d.account_code=s.account_code AND d.definition_version=s.definition_version
   WHERE d.account_code IN ('1104','1106','1107','1108')
     AND s.attribute_name IN ('nature','normal_balance')
     AND s.source_ref='COA-HEADER-NA-DOMAIN-RULE-0061'
     AND s.source_kind='CONTROLLED_WORKPAPER'
     AND s.evidence_status='SOURCE_SNAPSHOT'
     AND s.source_value='null'::jsonb)::text
 || '|' ||
 (SELECT count(*) FROM accounting.coa_account_channel_dispositions c
   JOIN accounting.coa_current_account_definitions d
     ON d.account_code=c.account_code AND d.definition_version=c.definition_version
   WHERE d.account_code IN ('1104','1106','1107','1108')
     AND c.channel IN ('MANUAL_JOURNAL','AUTOMATIC_POSTING'))::text
 || '|' ||
 (SELECT count(*) FROM accounting.coa_account_channel_dispositions c
   JOIN accounting.coa_current_account_definitions d
     ON d.account_code=c.account_code AND d.definition_version=c.definition_version
   WHERE d.account_code IN ('1104','1106','1107','1108')
     AND c.channel IN ('MANUAL_JOURNAL','AUTOMATIC_POSTING')
     AND c.disposition='BLOCKED')::text;
")"
if [[ "$header_integrity" != "8|8|8|8|8" ]]; then
  echo "COA 0038 carry-forward corrupted Migration 0061 header invariants; expected 8|8|8|8|8, found $header_integrity" >&2
  exit 1
fi

current_channels="$(psql -d "$MDGSM_TEST_DB" -tA -v ON_ERROR_STOP=1 -c "
SELECT
 count(*) FILTER (WHERE c.channel='MANUAL_JOURNAL' AND c.disposition='BLOCKED')::text
 || '|' ||
 count(*) FILTER (WHERE c.channel='AUTOMATIC_POSTING' AND c.disposition='BLOCKED')::text
 || '|' || count(c.account_code)::text
FROM accounting.coa_current_account_definitions d
JOIN accounting.coa_account_registry r
  ON r.account_code=d.account_code
 AND r.record_kind='ACCOUNT'
 AND r.account_id IS NOT NULL
 AND r.account_code<>'110809'
LEFT JOIN accounting.coa_account_channel_dispositions c
  ON c.account_code=d.account_code
 AND c.definition_version=d.definition_version
 AND c.channel IN ('MANUAL_JOURNAL','AUTOMATIC_POSTING');
")"
if [[ "$current_channels" != "81|81|162" ]]; then
  echo "Current COA channel dispositions must remain 81 Manual + 81 Automatic BLOCKED (162 rows); found $current_channels" >&2
  exit 1
fi
if [[ "$(psql -d "$MDGSM_TEST_DB" -tA -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM accounting.coa_account_channel_dispositions WHERE disposition<>'BLOCKED';")" != "0" ]]; then
  echo "Historical channel dispositions must all remain BLOCKED." >&2
  exit 1
fi


: "${ConnectionStrings__MDGsmDatabase:?The application migration runner connection string is required for checksum proof}"
: "${MDGSM_MIGRATION_LOGIN_ROLE:?Migration LOGIN role is required for checksum proof}"
: "${MDGSM_MIGRATION_OWNER_ROLE:?Schema-owner role is required for checksum proof}"
replay_output="$(dotnet run --project tools/MDGsm.DbMigrator/MDGsm.DbMigrator.csproj --configuration Release --no-build --no-restore 2>&1)"
echo "$replay_output"
if ! grep -q 'newlyApplied=0;' <<<"$replay_output"; then
  echo 'Migration 0038 exact replay did not report newlyApplied=0.' >&2
  exit 1
fi

original_sha="$(psql -d "$MDGSM_TEST_DB" -tA -v ON_ERROR_STOP=1 -c "SELECT sha256 FROM mdgsm_migration_history WHERE migration_version=38;")"
if [[ ! "$original_sha" =~ ^[0-9a-f]{64}$ ]]; then echo 'Migration 0038 checksum witness is missing or malformed.' >&2; exit 1; fi
psql -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256=repeat('0',64) WHERE migration_version=38;"
set +e
dotnet run --project tools/MDGsm.DbMigrator/MDGsm.DbMigrator.csproj --configuration Release --no-build --no-restore >"$tmp/checksum.out" 2>&1
checksum_status=$?
set -e
psql -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 -c "UPDATE mdgsm_migration_history SET sha256='$original_sha' WHERE migration_version=38;"
if [[ "$checksum_status" -eq 0 ]] || ! grep -q 'name or checksum mismatch' "$tmp/checksum.out"; then
  cat "$tmp/checksum.out" >&2
  echo 'Migration runner did not reject a changed applied Migration 0038 checksum.' >&2
  exit 1
fi

echo 'PASS: COA 0038 PostgreSQL 18 headers, fail-closed definitions, lineage, history, uniqueness, rollback, concurrency, replay and changed-checksum proofs.'
