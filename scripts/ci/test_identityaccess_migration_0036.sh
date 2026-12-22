#!/usr/bin/env bash
set -euo pipefail
: "${MDGSM_TEST_DB:?MDGSM_TEST_DB must identify the runner-created disposable PostgreSQL database}"
psql -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 \
  -f tests/MDGsm.Domain.Tests/IdentityAccess/PostgreSQL/identityaccess-migration-0036-proof.sql
echo "PASS: Migration 0036 removes legacy email challenges and enforces SMS-only recovery."
