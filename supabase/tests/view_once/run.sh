#!/usr/bin/env bash
# Runs the view-once cleanup database tests on a throwaway local Postgres
# database (never the Supabase project).
#
#   PGHOST=localhost PGPORT=5432 PGUSER=postgres ./supabase/tests/view_once/run.sh
#
# Needs a local Postgres 15+ server where you can create databases, e.g.
#   docker run -d --name synk-pg -e POSTGRES_PASSWORD=postgres -p 5432:5432 postgres:15
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../../.." && pwd)"
db="synk_view_once_test"
run() { psql -X -q -v ON_ERROR_STOP=1 "$@"; }

run -d postgres -c "drop database if exists $db"
run -d postgres -c "create database $db"
trap 'run -d postgres -c "drop database if exists $db"' EXIT

run -d "$db" -c "do \$\$ begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then create role authenticated nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'service_role') then create role service_role nologin bypassrls; end if;
end \$\$;"
run -d "$db" -f "$here/stub.sql" >/dev/null

# pg_net and pg_cron are stubbed in stub.sql.
migration="$root/supabase/migrations/20261128100000_clear_view_once_files.sql"
grep -v '^create extension' "$migration" | run -d "$db" >/dev/null
grep -v '^create extension' "$migration" | run -d "$db" >/dev/null
echo "ok: migration applies, and again"

if ! output="$(run -d "$db" -f "$here/test_clear_view_once.sql" 2>&1)"; then
  printf '%s\n' "$output" | grep -E 'NOTICE:  ok|ERROR|CONTEXT' | sed 's/.*NOTICE:  //'
  echo "FAILED: test_clear_view_once.sql"
  exit 1
fi
printf '%s\n' "$output" | sed -n 's/.*NOTICE:  \(ok:.*\)/\1/p'
echo "ALL DATABASE TESTS PASSED"
