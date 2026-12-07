#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
migration_args=()
for migration in Database/Migrations/*.sql; do
  migration_args+=(-f "$migration")
done
psql -X -v ON_ERROR_STOP=1 -c BEGIN -f Tests/supabase-test-setup.sql \
  "${migration_args[@]}" -f Tests/security-and-reporting.sql -c ROLLBACK
