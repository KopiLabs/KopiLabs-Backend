#!/usr/bin/env bash
# Runs every SQL test in supabase/tests against the LOCAL Supabase database (run `supabase start` first).
# Each test is one transaction that rolls back, and prints PASS on the last line if everything held.
# Usage: bash supabase/run_tests.sh [name-fragment]
set -u
CONTAINER="supabase_db_kopilabs"
cd "$(dirname "$0")/tests" || exit 1
fail=0
for f in *.sql; do
  [[ -n "${1:-}" && "$f" != *"$1"* ]] && continue
  out=$(docker exec -i "$CONTAINER" psql -U postgres -d postgres -v ON_ERROR_STOP=1 -tA < "$f" 2>&1)
  if echo "$out" | grep -qx 'PASS'; then
    echo "PASS  $f"
  else
    echo "FAIL  $f"; echo "$out" | tail -5 | sed 's/^/      /'; fail=1
  fi
done
exit $fail
