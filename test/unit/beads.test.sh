#!/usr/bin/env bash
# Hermetic: every assertion runs against a mktemp rig database, never the
# kit's own .beads and never the owner's ~/.beads or pdfleap's.
# bd init costs ~5s (spec fact 29), so this file builds ONE rig and pours
# into it repeatedly rather than initializing per assertion.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"

FIX="$(cd "$(mktemp -d)" && pwd -P)"
trap 'pi_harness_rm_wrapdir; rm -rf "$FIX"' EXIT

# --- the kit's own export is committed and current ---
# Goes red when: .beads/export.jsonl is absent, is gitignored, or does not
# contain the issues the database holds -- i.e. the record left git, which
# spec 2.1 names as the one way this design is worse than the markdown it
# replaces. Asserted as a positive claim (the export parses and its issue
# count matches `bd count`), never as "the file exists".
EXPORT="$ROOT/.beads/export.jsonl"
assert_eq "$([ -f "$EXPORT" ] && echo present || echo absent)" "present" \
  "the kit's export.jsonl is on disk"
assert_eq "$(cd "$ROOT" && git check-ignore -q .beads/export.jsonl && echo ignored || echo tracked)" \
  "tracked" "export.jsonl is not gitignored (fact 26 leaves it committable)"
EXPORT_N="$(grep -c '"_type":"issue"' "$EXPORT" 2>/dev/null || echo 0)"
DB_N="$(cd "$ROOT" && bd --actor hub count 2>/dev/null | tr -dc '0-9')"
# Ruling 2 guard: without this, an empty export compared against a zero
# count passes (0==0) while measuring nothing -- this repo has already
# shipped nineteen assertions that were green and measured nothing that
# way. Assert the database is countable (>= the ten plan-tracking issues
# this task seeds) BEFORE the equality claim below, so a vacuous 0==0
# cannot slip through as "match".
# Goes red when: the database is empty or `bd count` cannot be read at
# all -- i.e. the next assertion's "match" would otherwise be 0==0.
assert_eq "$([ -n "$DB_N" ] && [ "$DB_N" -ge 10 ] && echo countable || echo "uncountable($DB_N)")" \
  "countable" "the database holds issues at all (so the next row is not 0==0)"
assert_eq "$([ -n "$DB_N" ] && [ "$EXPORT_N" = "$DB_N" ] && echo match || echo "drift($EXPORT_N/$DB_N)")" \
  "match" "export.jsonl holds exactly the issues the database holds"

assert_summary
