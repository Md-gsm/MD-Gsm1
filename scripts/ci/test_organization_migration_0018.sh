#!/usr/bin/env bash
set -euo pipefail

: "\${MDGSM_TEST_DB:?MDGSM_TEST_DB must identify the runner-created disposable PostgreSQL database}"

marker="$(psql -d "$MDGSM_TEST_DB" -tA -v ON_ERROR_STOP=1 -c \
  "SELECT COALESCE(shobj_description(oid, 'pg_database'), '') FROM pg_database WHERE datname = current_database();")"
if [[ "$marker" != *"MDGSM_DISPOSABLE_TEST_DB"* ]]; then
  echo "Refusing Migration 0018 proof: database is not marked MDGSM_DISPOSABLE_TEST_DB." >&2
  exit 2
fi

psql -d "$MDGSM_TEST_DB" -v ON_ERROR_STOP=1 \
  -f tests/MDGsm.Domain.Tests/Organization/PostgreSQL/organization_migration_0018_proof.sql

echo "PASS: Organization Migration 0018 schema, lifecycle, append-only, authority evidence, retention evidence, privilege boundary and rollback proof passed."
