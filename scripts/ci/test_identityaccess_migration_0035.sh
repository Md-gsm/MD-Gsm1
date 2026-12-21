#!/usr/bin/env bash
set -euo pipefail

if [[ -z "$MDGSM_TEST_DB" ]]; then
  echo "MDGSM_TEST_DB must identify the runner-created disposable PostgreSQL database" >&2
  exit 2
fi
server_version_num="$(psql -d "$MDGSM_TEST_DB" -tA -v ON_ERROR_STOP=1 -c "SHOW server_version_num;")"
if [[ ! "$server_version_num" =~ ^[0-9]+$ ]] || (( server_version_num < 180000 || server_version_num >= 190000 )); then
  echo "Migration 0035 proof requires PostgreSQL 18.x; found server_version_num=$server_version_num" >&2
  exit 2
fi
psql -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 \
  -f tests/MDGsm.Domain.Tests/IdentityAccess/PostgreSQL/identityaccess-migration-0035-proof.sql
echo "PASS: IdentityAccess Migration 0035 requires canonical Owner phone_e164, keeps email optional, and preserves non-bootstrap Account compatibility."
