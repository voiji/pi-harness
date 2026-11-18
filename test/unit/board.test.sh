#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"
FIX="$(mktemp -d)"; trap 'pi_harness_rm_wrapdir; rm -rf "$FIX"' EXIT
export PI_HARNESS_LANES_DIR="$FIX/lanes"; mkdir -p "$PI_HARNESS_LANES_DIR" "$FIX/docs/lanes"
. "$ROOT/lib/status.sh"
cd "$FIX"   # report paths in a status line are relative to the hub's cwd

: > "$FIX/docs/lanes/auth.md"
status_write auth GREEN "43 of 43" docs/lanes/auth.md sonnet-5-5 work
: > "$FIX/docs/lanes/parse.md"
status_write parse RED "7 of 13" docs/lanes/parse.md haiku-5-5 personal
status_write ghost GREEN "9 of 9" docs/lanes/absent.md haiku-5-5 work   # report missing
printf 'torn\tGREEN\n' > "$PI_HARNESS_LANES_DIR/torn.status"
# A PARKED-LIMIT lane and a LOST lane in the fixture. Before this, the suite
# asserted "0 parked, 0 lost" against a fixture containing NEITHER -- absence
# satisfying the assertion -- so deleting either `case` arm in bin/board left
# 26 of 26 green, and `LOST` appeared in 0 of 334 assertions repo-wide.
: > "$FIX/docs/lanes/park.md"
status_write park PARKED-LIMIT "4 of 11" docs/lanes/park.md haiku-5-5 work
: > "$FIX/docs/lanes/gone.md"
status_write gone LOST "0 of 6" docs/lanes/gone.md haiku-5-5 personal

OUT="$(bash "$ROOT/bin/board" --expect auth,parse,ghost,torn,park,gone,neverran 2>&1)"

# Guard against a vacuous board: a crash, a wrong status_dir, or an empty
# glob would print nothing, and every grep -c count below would then
# silently read 0 and pass any assertion that expects 0. Check there IS
# output and a summary line before trusting any individual count.
assert_eq "$([ -n "$OUT" ] && echo nonempty || echo empty)" "nonempty" \
  "the board produced output at all"
assert_eq "$(grep -c ' lanes: ' <<<"$OUT")" "1" "the summary line is present"

assert_eq "$(grep -c '^auth[[:space:]].*GREEN' <<<"$OUT")" "1" "a valid green lane shows its row"
assert_eq "$(grep -c '^parse[[:space:]].*RED' <<<"$OUT")"  "1" "a red lane shows its row"
assert_eq "$(grep -c '^MISSING neverran' <<<"$OUT")" "1" \
  "a lane with no status file is MISSING, not green"
assert_eq "$(grep -c '^MALFORMED torn' <<<"$OUT")" "1" \
  "a torn status file is MALFORMED, distinct from missing"
assert_eq "$(grep -c '^MISMATCH ghost' <<<"$OUT")" "1" \
  "a green status naming a report that does not exist is MISMATCH, not trusted"
assert_eq "$(grep -c '^MISMATCH ghost docs/lanes/absent.md$' <<<"$OUT")" "1" \
  "the MISMATCH row names the lane and report path exactly, not loosely"
assert_eq "$(grep -c 'GREEN' <<<"$OUT")" "1" \
  "the mismatched lane does NOT also appear as green"

# --- the parked and lost rows and counters, on a fixture that HAS them ---
assert_eq "$(grep -c '^park[[:space:]].*PARKED-LIMIT' <<<"$OUT")" "1" \
  "a parked lane shows its row"
assert_eq "$(grep -c '^gone[[:space:]].*LOST' <<<"$OUT")" "1" \
  "a lost lane shows its row"
assert_eq "$(grep -cE ' 1 parked,' <<<"$OUT")" "1" \
  "the summary counts the parked lane (1, not 0 by absence)"
assert_eq "$(grep -cE ' 1 lost,' <<<"$OUT")" "1" \
  "the summary counts the lost lane (1, not 0 by absence)"
assert_eq "$(grep -cE ' 1 green,' <<<"$OUT")" "1" "the summary counts the green lane"
assert_eq "$(grep -cE ' 1 red,' <<<"$OUT")" "1" "the summary counts the red lane"

# mismatch is a NAMED category now, not a silent contributor to the total.
assert_eq "$(grep -cE ' 1 mismatch$' <<<"$OUT")" "1" \
  "the summary names the mismatch count instead of only folding it into the total"
assert_eq "$(grep -cE '^7 lanes: 1 green, 1 red, 1 parked, 1 lost, 1 missing, 1 malformed, 1 mismatch$' <<<"$OUT")" "1" \
  "the summary line counts every category, exactly"

# ...and totals and categories RECONCILE. Computed from the line rather than
# compared to a literal, so this stays a real arithmetic check if the fixture
# grows: before mismatch was named, the total included it and no category did,
# so this subtraction was off by one on every healthy lane.
SUMLINE="$(grep ' lanes: ' <<<"$OUT")"
SUM_TOTAL="$(sed -E 's/^([0-9]+) lanes:.*/\1/' <<<"$SUMLINE")"
SUM_CATS="$(sed -E 's/^[0-9]+ lanes: //' <<<"$SUMLINE" | tr ',' '\n' \
  | awk '{s+=$1} END{print s+0}')"
assert_eq "$([ -n "$SUM_TOTAL" ] && [ "$SUM_TOTAL" -gt 0 ] && echo ok || echo bad)" "ok" \
  "the summary total parsed to a positive number (so the comparison below is real)"
assert_eq "$SUM_CATS" "$SUM_TOTAL" \
  "the summary's category counts sum to exactly its stated total"

# --- one fact, one place: STATUS_VERDICTS and bin/board's case must agree ---
# The vocabulary lives in lib/status.sh; bin/board's arms are the same fact a
# second time. A verdict added to the list with no arm here would print its
# row and be counted in nothing at all.
ARMS="$(sed -n '/BOARD_VERDICT_ARMS_BEGIN/,/BOARD_VERDICT_ARMS_END/p' "$ROOT/bin/board" \
  | sed -nE 's/^[[:space:]]*([A-Z-]+)\).*/\1/p' | sort | tr '\n' ' ')"
VERDICTS="$(printf '%s\n' $STATUS_VERDICTS | sort | tr '\n' ' ')"
assert_eq "$([ -n "$ARMS" ] && echo found || echo none)" "found" \
  "bin/board's verdict arms could be located at all (the markers are intact)"
assert_eq "$ARMS" "$VERDICTS" \
  "bin/board counts exactly the verdicts in lib/status.sh's STATUS_VERDICTS, no more, no fewer"

# FINDING 2: pin the valid row's field ORDER, not just that the values
# appear somewhere on the line. The earlier assertions above all use an
# unanchored .* between lane and verdict, so a column swap in bin/board's
# awk print (e.g. $1,$3,$2,... instead of $1,$2,$3,...) would leave every
# one of them green. Extract fields positionally instead.
ROW_AUTH="$(grep '^auth[[:space:]]' <<<"$OUT" | head -1)"
assert_eq "$(awk '{print $1}' <<<"$ROW_AUTH")" "auth" \
  "the valid row's lane name is in column 1, not shifted"
assert_eq "$(awk '{print $2}' <<<"$ROW_AUTH")" "GREEN" \
  "the valid row's verdict is in column 2, not shifted"
assert_eq "$(awk '{print $6}' <<<"$ROW_AUTH")" "docs/lanes/auth.md" \
  "the valid row's report path is in its own column, not shifted"
assert_eq "$(awk '{print $7}' <<<"$ROW_AUTH")" "sonnet-5-5" \
  "the valid row's model is in its own column, not shifted"
assert_eq "$(awk '{print $8}' <<<"$ROW_AUTH")" "work" \
  "the valid row's account is in its own column, not shifted"

# the board is a report, not a gate
bash "$ROOT/bin/board" --expect neverran >/dev/null 2>&1
assert_status 0 $? "the board exits 0 even with missing lanes"

# a --expect list naming TWO absent lanes must report both -- a quoting
# slip that collapses the comma-separated list into one element would
# silently check only one lane and still look green.
OUT3="$(bash "$ROOT/bin/board" --expect neverran,alsonever 2>&1)"
assert_eq "$(grep -c '^MISSING' <<<"$OUT3")" "2" \
  "a two-lane --expect list reports both lanes as missing"
assert_eq "$(grep -cE ' 2 missing,' <<<"$OUT3")" "1" \
  "the summary line counts both missing lanes"

# FINDING 3: --expect given twice must accumulate, not silently drop
# everything after the first occurrence.
OUT5="$(bash "$ROOT/bin/board" --expect foo --expect bar 2>&1)"
assert_eq "$(grep -c '^MISSING foo' <<<"$OUT5")" "1" \
  "the first --expect's lane is still reported"
assert_eq "$(grep -c '^MISSING bar' <<<"$OUT5")" "1" \
  "a second --expect accumulates rather than being silently dropped"

# FINDING 1: a directory or a dangling symlink named *.status is a status
# file candidate that status_parse's own [ -f ] check already rejects
# (rc=1, absent) -- it must become a MISSING row, not vanish with zero
# trace. And a dotfile named ".status" (empty lane name) is a deliberate,
# documented non-match: bash's *.status glob does not reach dotfiles.
mkdir -p "$PI_HARNESS_LANES_DIR/adir.status"
ln -s "$PI_HARNESS_LANES_DIR/no-such-target" "$PI_HARNESS_LANES_DIR/dangling.status"
printf 'dotlane\tGREEN\t1 of 1\tdocs/lanes/auth.md\tsonnet-5-5\twork\n' > "$PI_HARNESS_LANES_DIR/.status"
OUT4="$(bash "$ROOT/bin/board" 2>&1)"
assert_eq "$(grep -c '^MISSING adir' <<<"$OUT4")" "1" \
  "a directory named *.status is MISSING, not silently dropped"
# FINDING 4: pin the EXACT row text, not just a substring match. Shelling
# out to `ls -t` for ordering made `ls` print a directory-listing header
# ("adir.status:") for a *.status match that is itself a directory,
# which became the lane name with the suffix unstripped -- the loose
# '^MISSING adir' assertion above would still pass on "MISSING
# adir.status:". Only an exact match catches the mangled name.
assert_eq "$(grep -cx 'MISSING adir' <<<"$OUT4")" "1" \
  "the directory's row is the exact text \"MISSING adir\" -- no .status suffix, no colon"
assert_eq "$(grep -c '^MISSING dangling' <<<"$OUT4")" "1" \
  "a dangling symlink named *.status is MISSING, not silently dropped"
assert_eq "$(grep -c 'dotlane' <<<"$OUT4")" "0" \
  "a dotfile named .status is out of contract and never reaches the glob"

# FINDING 4 (ordering): the switch away from `ls -t` must not lose
# newest-first ordering. No prior assertion in this file checked row
# order at all -- added here, not merely re-confirmed.
status_write old_lane GREEN "1 of 1" docs/lanes/auth.md sonnet-5-5 work
status_write new_lane GREEN "1 of 1" docs/lanes/auth.md sonnet-5-5 work
touch -t 202001010000 "$PI_HARNESS_LANES_DIR/old_lane.status"
touch -t 202501010000 "$PI_HARNESS_LANES_DIR/new_lane.status"
OUT6="$(bash "$ROOT/bin/board" 2>&1)"
NEW_AT="$(grep -n '^new_lane' <<<"$OUT6" | cut -d: -f1)"
OLD_AT="$(grep -n '^old_lane' <<<"$OUT6" | cut -d: -f1)"
assert_eq "$([ -n "$NEW_AT" ] && [ -n "$OLD_AT" ] && [ "$NEW_AT" -lt "$OLD_AT" ] && echo yes || echo no)" "yes" \
  "rows are ordered newest-first by mtime"

# a parked lane is reported as parked, with its account visible
status_write slow PARKED-LIMIT "0 of 0" docs/lanes/auth.md sonnet-5-5 work
OUT2="$(bash "$ROOT/bin/board" 2>&1)"
assert_eq "$(grep -c '^slow[[:space:]].*PARKED-LIMIT.*work' <<<"$OUT2")" "1" \
  "a parked lane names the exhausted account"

assert_summary
