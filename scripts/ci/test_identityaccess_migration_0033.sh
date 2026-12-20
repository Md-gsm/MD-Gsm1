#!/usr/bin/env bash
set -euo pipefail

: "${MDGSM_TEST_DB:?MDGSM_TEST_DB must identify the runner-created disposable PostgreSQL database}"
psql -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 \
  -f tests/MDGsm.Domain.Tests/IdentityAccess/PostgreSQL/identityaccess-migration-0033-proof.sql
echo "PASS: IdentityAccess Migration 0033 owner administration, immutable override history, effective permissions, scope precedence, account status, password reset and Runtime ACL verified on PostgreSQL 18."
