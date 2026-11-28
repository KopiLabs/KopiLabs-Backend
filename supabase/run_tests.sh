#!/usr/bin/env bash
# Runs every SQL test in supabase/tests against the LOCAL Supabase database (run `supabase start` first).
# Each test is one transaction that rolls back, and prints PASS on its last line if everything held.
# The seed data is cleared INSIDE each test's transaction (so tests do not depend on it) and comes back after the
# rollback; nothing is changed permanently.
# Usage: bash supabase/run_tests.sh [name-fragment]
set -u
CONTAINER="supabase_db_kopilabs"
cd "$(dirname "$0")/tests" || exit 1
fail=0
for f in *.sql; do
  [[ -n "${1:-}" && "$f" != *"$1"* ]] && continue
  out=$({
    echo "begin;"
    echo "delete from public.workspaces; delete from public.channels; delete from vault.secrets; delete from auth.users;"
    cat "$f"
  } | docker exec -i "$CONTAINER" psql -U postgres -d postgres -v ON_ERROR_STOP=1 -tA 2>&1)
  if echo "$out" | grep -qx 'PASS'; then
    echo "PASS  $f"
  else
    echo "FAIL  $f"; echo "$out" | tail -6 | sed 's/^/      /'; fail=1
  fi
done
exit $fail
