#!/usr/bin/env bash
set -euo pipefail

if [[ -z "$MDGSM_TEST_DB" ]]; then
  echo "MDGSM_TEST_DB must identify the runner-created disposable PostgreSQL database" >&2
  exit 2
fi
psql -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 \
  -f tests/MDGsm.Domain.Tests/IdentityAccess/PostgreSQL/identityaccess-migration-0034-proof.sql
echo "PASS: IdentityAccess Migration 0034 Owner offline key, signed Support challenge binding, one-time consumption, password/session revocation, audit and Runtime ACL verified on PostgreSQL 18."
