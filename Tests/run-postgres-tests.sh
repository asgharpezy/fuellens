#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
psql -X -v ON_ERROR_STOP=1 -c BEGIN -f Tests/supabase-test-setup.sql \
  -f Database/Migrations/202612070001_schema.sql \
  -f Database/Migrations/202612070002_security.sql \
  -f Database/Migrations/202612070003_operations.sql \
  -f Database/Migrations/202612070004_reporting.sql \
  -f Tests/security-and-reporting.sql -c ROLLBACK
