#!/usr/bin/env bash
# Hermetic: everything lives under a mktemp fixture; no real lane is touched.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"

FIX="$(mktemp -d)"; trap 'rm -rf "$FIX"' EXIT
export PI_HARNESS_LANES_DIR="$FIX/lanes"; mkdir -p "$PI_HARNESS_LANES_DIR"
. "$ROOT/lib/status.sh"

# --- the vocabulary is closed ---
status_valid_verdict GREEN;        assert_status 0 $? "GREEN is a verdict"
status_valid_verdict PARKED-LIMIT; assert_status 0 $? "PARKED-LIMIT is a verdict"
status_valid_verdict ok;           assert_status 1 $? "lowercase 'ok' is not a verdict"
status_valid_verdict PASSED;       assert_status 1 $? "PASSED is not in the vocabulary"

# --- counts must carry a denominator ---
status_valid_counts "43 of 43"; assert_status 0 $? "counts with a denominator are valid"
status_valid_counts "43";       assert_status 1 $? "a bare count is refused (no denominator)"
status_valid_counts "all";      assert_status 1 $? "a word is not counts"
status_valid_counts "exit 0";   assert_status 1 $? "an exit code is not a verdict"

# --- write then parse round-trips all six fields ---
status_write auth GREEN "43 of 43" docs/lanes/x-auth-report.md sonnet-5-5 work
assert_status 0 $? "status_write accepts a well-formed line"
assert_eq "$(status_parse "$PI_HARNESS_LANES_DIR/auth.status" | tr '\t' '|')" \
  "auth|GREEN|43 of 43|docs/lanes/x-auth-report.md|sonnet-5-5|work" \
  "write/parse round-trips all six fields"

# --- bad input is refused at the WRITE boundary, not discovered at read time ---
status_write bad GREEN "43" r.md m a
assert_status 2 $? "write refuses counts with no denominator"
assert_eq "$([ -e "$PI_HARNESS_LANES_DIR/bad.status" ] && echo yes || echo no)" "no" \
  "a refused write leaves no file behind"

# --- absence and corruption are DIFFERENT, and neither is success ---
status_parse "$PI_HARNESS_LANES_DIR/nosuch.status" >/dev/null 2>&1
assert_status 1 $? "an absent status file returns 1 (absent), not 0"
printf 'auth\tGREEN\n' > "$PI_HARNESS_LANES_DIR/torn.status"
status_parse "$PI_HARNESS_LANES_DIR/torn.status" >/dev/null 2>&1
assert_status 2 $? "a truncated line returns 2 (malformed), distinct from absent"

# --- one writer per file: a second write replaces, never appends ---
status_write auth RED "7 of 13" docs/lanes/x-auth-report.md haiku-5-5 personal
assert_eq "$(wc -l < "$PI_HARNESS_LANES_DIR/auth.status" | tr -d ' ')" "1" \
  "re-writing a status replaces the line rather than appending"

assert_summary
