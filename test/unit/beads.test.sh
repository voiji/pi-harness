#!/usr/bin/env bash
# Task 1's four assertions below deliberately read the KIT'S OWN .beads
# database and its committed .beads/export.jsonl -- not a mktemp rig. The
# committed export is itself the thing under test (spec 2.1: does the
# record stay in git, byte-identical to what the live database holds), so
# reading the live kit state here is the point of this task, not a
# hermeticity lapse.
#
# FIX is still built and cleaned up here for later tasks: Task 2 adds
# rig-based assertions to this same file and pours into FIX (bd init costs
# ~5s per spec fact 29, so this file builds ONE rig and reuses it rather
# than initializing per assertion). Task 1's own four assertions below do
# not use it.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"

FIX="$(cd "$(mktemp -d)" && pwd -P)"
trap 'pi_harness_rm_wrapdir; rm -rf "$FIX"' EXIT

# --- the kit's own export is committed and current ---
# Goes red when: .beads/export.jsonl is absent, is gitignored, or does not
# match the issues the database holds -- i.e. the record left git, which
# spec 2.1 names as the one way this design is worse than the markdown it
# replaces.
EXPORT="$ROOT/.beads/export.jsonl"
assert_eq "$([ -f "$EXPORT" ] && echo present || echo absent)" "present" \
  "the kit's export.jsonl is on disk"

# Minor 2: a bare `&& echo X || echo Y` on git check-ignore folds its
# fatal-error exit (anything other than 0 "ignored" or 1 "not ignored",
# e.g. git itself failing) into the same branch as "not ignored" -- a
# broken git invocation could silently read as a pass. Distinguish all
# three exit codes explicitly; "not-ignored" (not "tracked") names the
# actual property being checked -- untracked-but-committable still
# satisfies it.
GI_RC=0
( cd "$ROOT" && git check-ignore -q .beads/export.jsonl ) >/dev/null 2>&1 || GI_RC=$?
case "$GI_RC" in
  0) GI_STATE=ignored ;;
  1) GI_STATE=not-ignored ;;
  *) GI_STATE="git-error($GI_RC)" ;;
esac
# Goes red when: export.jsonl is actually gitignored, or git check-ignore
# itself fails (misconfigured git, not run from inside a repo, etc.) --
# either way this must not read as a pass.
assert_eq "$GI_STATE" "not-ignored" \
  "export.jsonl is not gitignored (fact 26 leaves it committable)"

# Minor 1: this guard's only job is proving the comparison below is not
# running against an empty database (which would let a stale/identical
# check pass vacuously against nothing). >=1 proves exactly that without
# coupling to today's issue count -- binding it to 10 would fail for
# unrelated reasons as the count grows past this task's ten tracking
# issues.
DB_N="$(cd "$ROOT" && bd --actor hub count 2>/dev/null | tr -dc '0-9')"
# Goes red when: the database is empty or `bd count` cannot be read at
# all -- i.e. the next assertion's "identical" would otherwise be a
# comparison against nothing.
assert_eq "$([ -n "$DB_N" ] && [ "$DB_N" -ge 1 ] && echo countable || echo "uncountable($DB_N)")" \
  "countable" "the database holds issues at all (so the next row is not a vacuous compare)"

# Important 3: a row-count comparison goes red on add/delete but NOT on a
# status or title edit to an existing issue -- the count stays unchanged
# while the committed export silently goes stale, which is exactly the
# "record left git" regression spec 2.1 names as the one way this design
# could be worse than the markdown it replaces. Compare content instead.
# Measured: `bd export` is stable byte-for-byte across consecutive runs,
# so a plain `diff` against the committed file is safe and needs no
# sorting or normalization; `bd count` tracks the same population as
# `bd export` (both include closed and deferred issues), so this does not
# need a separate population check.
#
# Goes red when: any issue is created, deleted, OR EDITED without the
# export being regenerated -- a count comparison misses the edit case,
# which is the one that silently rots the committed record while the
# number stays right.
assert_eq "$(cd "$ROOT" && bd --actor hub export 2>/dev/null | diff -q - .beads/export.jsonl >/dev/null && echo identical || echo stale)" \
  "identical" "the committed export is byte-identical to the live database"

# ===== lib/beads.sh =====
. "$ROOT/lib/beads.sh"

# --- addressing never falls back to the caller's cwd ---
# Goes red when: beads_dir() starts honouring $PWD. That fallback is the one
# mistake that would write harness state into whatever database a lane
# worktree happens to sit above -- the reason spec 2.1 does not rely on
# bd's own worktree resolution (fact 1) even though it exists.
assert_eq "$(PI_HARNESS_BEADS_DIR="$FIX/elsewhere" beads_dir)" "$FIX/elsewhere" \
  "beads_dir honours the override"
assert_eq "$(cd "$FIX" && unset PI_HARNESS_BEADS_DIR; beads_dir)" "$ROOT" \
  "beads_dir defaults to the kit root, NOT the caller's cwd"

# --- the vocabulary is closed, and counts carry a denominator ---
beads_valid_verdict GREEN;        assert_status 0 $? "GREEN is a verdict"
beads_valid_verdict PARKED-LIMIT; assert_status 0 $? "PARKED-LIMIT is a verdict"
beads_valid_verdict PASSED;       assert_status 1 $? "PASSED is not in the vocabulary"
beads_valid_counts "38 of 38";    assert_status 0 $? "counts with a denominator are valid"
beads_valid_counts "38";          assert_status 1 $? "a bare count is refused (no denominator)"
beads_valid_counts "38/38";       assert_status 1 $? "the slash form is refused"
beads_valid_counts "exit 0";      assert_status 1 $? "an exit code is not counts"

# --- one rig, reused: bd init costs ~5s (fact 29) ---
RIG="$FIX/rig"; mkdir -p "$RIG"
( cd "$RIG" && git init -q . && git config user.email r@e.com && git config user.name rig \
    && bd init --prefix rig >/dev/null 2>&1 )
mkdir -p "$RIG/.beads/formulas"
cp "$ROOT/.beads/formulas/lane.formula.toml" "$RIG/.beads/formulas/"
export PI_HARNESS_BEADS_DIR="$RIG"
assert_eq "$(beads_hub count 2>/dev/null | tr -dc '0-9')" "0" \
  "the rig starts empty (so later counts measure this file's own writes)"

# --- deferred rows, and the CONDITION lint ---
WITH="$(beads_hub q "parked with a condition")"
beads_hub update "$WITH" --description "CONDITION: a measured run shows X" >/dev/null
beads_hub defer "$WITH" >/dev/null
WITHOUT="$(beads_hub q "parked with no condition")"
beads_hub defer "$WITHOUT" >/dev/null

assert_eq "$(beads_deferred | wc -l | tr -d ' ')" "2" \
  "beads_deferred lists both deferred issues"
assert_eq "$(beads_deferred | awk -F'\t' -v id="$WITH" '$1==id{print ($3!="" ? "has" : "none")}')" \
  "has" "beads_deferred carries the condition text for a conditioned issue"
assert_eq "$(beads_deferred | awk -F'\t' -v id="$WITHOUT" '$1==id{print ($3!="" ? "has" : "none")}')" \
  "none" "beads_deferred reports no condition for an unconditioned issue"

# Goes red when: bin/parked stops failing on an issue parked without a
# CONDITION. A deferral with no condition is a plan in disguise -- it has no
# way to come back -- so the lint is what makes park-with-a-condition
# mechanical instead of a habit.
PARKED_OUT="$(PI_HARNESS_BEADS_DIR="$RIG" bash "$ROOT/bin/parked" 2>&1)"; PARKED_RC=$?
assert_status 1 "$PARKED_RC" "bin/parked exits 1 when a deferred issue has no CONDITION"
assert_eq "$(printf '%s' "$PARKED_OUT" | grep -c "$WITHOUT")" "1" \
  "bin/parked names the offending issue"

beads_hub update "$WITHOUT" --description "CONDITION: the other thing happens" >/dev/null
PARKED_OUT2="$(PI_HARNESS_BEADS_DIR="$RIG" bash "$ROOT/bin/parked" 2>&1)"; PARKED_RC2=$?
assert_status 0 "$PARKED_RC2" "bin/parked exits 0 once every deferred issue has a CONDITION"
assert_eq "$(printf '%s\n' "$PARKED_OUT2" | awk -F'\t' 'NF==3' | wc -l | tr -d ' ')" "2" \
  "bin/parked prints one row per deferred issue"

# --- the dedupe filters ---
# Goes red when: bd ready stops excluding a claimed step from its OWN
# output (fact 20). Measured (Task 2 Step 6 mutation): this assertion does
# NOT exercise beads_dispatchable's own status/assignee filter -- bd ready
# already removes the row before that python ever runs, so stripping both
# `continue`s there reddens nothing. beads_gate_ready's identical-looking
# filter is different: fact 12 measured that bd does NOT exclude a claimed
# molecule from `mol ready --gated`, so that filter IS load-bearing and
# without it the hub would re-dispatch the same audit on every poll. This
# suite does not cover beads_gate_ready directly; that assertion belongs in
# beads-compose.test.sh (Task 10), per the brief.
D1="$(beads_hub q "dispatchable one")"
assert_eq "$(beads_dispatchable | awk -F'\t' -v id="$D1" '$1==id{print "listed"}')" "listed" \
  "an open unassigned step is dispatchable"
beads_hub update "$D1" --status in_progress --assignee lane1 >/dev/null
assert_eq "$(beads_dispatchable | awk -F'\t' -v id="$D1" '$1==id{print "listed"}')" "" \
  "a claimed step is NOT dispatchable"
assert_eq "$(beads_issue_status "$D1")" "in_progress" \
  "beads_issue_status reports the claimed status"
assert_eq "$(beads_round "$D1")" "0" "an unstamped step reports round 0"
beads_hub update "$D1" --set-metadata round=2 >/dev/null
assert_eq "$(beads_round "$D1")" "2" "beads_round reads the stamped round"

# --- ruling 10: an in_progress row with NO LEASE AT ALL is stale ---
# Goes red when: beads_stale stops reporting a step the hub claimed with
# `bd update --status in_progress` where the spawn then failed before any
# sidecar ever ran `bd heartbeat`. Measured: a lease exists only after
# heartbeat runs, so `bd update --status in_progress` alone grants NO
# lease -- lease_expires_at is absent. A no-lease row and an expired-lease
# row are the same fact: nothing is holding the lease. The no-lease case
# is the exact spawn-failure state spec 4.3.1 requires to be visible; a
# version of this function that required a lease to exist before checking
# whether it expired would read that case as healthy work.
NOLEASE="$(beads_hub q "claimed but never heartbeated")"
beads_hub update "$NOLEASE" --status in_progress --assignee staleactor >/dev/null
assert_eq "$(beads_stale | awk -F'\t' -v id="$NOLEASE" '$1==id{print "listed"}')" "listed" \
  "an in_progress step with no lease at all is reported stale"
beads_as staleactor heartbeat "$NOLEASE" >/dev/null 2>&1
assert_status 0 $? "staleactor's heartbeat call itself succeeds (else the next line proves nothing)"
assert_eq "$(beads_stale | awk -F'\t' -v id="$NOLEASE" '$1==id{print "listed"}')" "" \
  "the same step is no longer stale once its holder has heartbeated"

assert_summary
