#!/usr/bin/env bash
# Applies every core migration to a throwaway Postgres and runs supabase/tests/*.sql.
# Uses DATABASE_URL when set (CI), otherwise starts a temporary local cluster.
set -euo pipefail
cd "$(dirname "$0")/.."
if [ -z "${DATABASE_URL:-}" ]; then
  BIN=$(ls -d /usr/lib/postgresql/*/bin 2>/dev/null | sort -V | tail -1)
  export PATH="$BIN:$PATH"
  TMP=$(mktemp -d)
  initdb -D "$TMP/data" -U postgres -A trust >/dev/null
  pg_ctl -D "$TMP/data" -o "-k $TMP -p 54329 -c listen_addresses=''" -l "$TMP/log" -w start >/dev/null
  trap 'pg_ctl -D "$TMP/data" -m immediate stop >/dev/null; rm -rf "$TMP"' EXIT
  DATABASE_URL="postgresql://postgres@/postgres?host=$TMP&port=54329"
fi
run() { psql "$DATABASE_URL" -X -q -v ON_ERROR_STOP=1 -f "$1"; }
run supabase/tests/00_supabase_stub.sql
for f in supabase/migrations/*.sql; do echo "migrate $(basename "$f")"; run "$f"; done
for f in supabase/tests/[1-9]*.sql; do echo "test    $(basename "$f")"; run "$f" >/dev/null 2>"$f.log.tmp" || { cat "$f.log.tmp"; rm -f "$f.log.tmp"; exit 1; }; grep -c "NOTICE:  ok" "$f.log.tmp" | sed "s/^/        checks passed: /"; rm -f "$f.log.tmp"; done
echo "all migrations and tests passed"
