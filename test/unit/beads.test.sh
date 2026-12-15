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
#
# Board rows only since ph-yk99: lane steps are written by every project's
# hub and cannot be kept current by this repo's commits (export_board_state
# in test/lib/assert.sh says why).
assert_eq "$(export_board_state "$ROOT")" \
  "identical" "the committed export is byte-identical to the live database for the board (lane steps not gated)"

# --- Critical fix (whole-branch review): the refresh line must live on
# the hooks path git ACTUALLY reads, not merely in a tracked file that
# looks right. `bd init` points core.hooksPath at .beads/hooks/ (git
# stopped reading .git/hooks/ as of 4b16659) -- install.sh used to append
# the refresh into $ROOT/.git/hooks/pre-commit, a file `bd init` never
# creates, guarded by `[ -f "$HOOK" ]`, so the append silently never ran
# and install.sh printed nothing. One assertion here would have caught
# that with no install.sh run at all. Resolve the active path the way
# git itself would: core.hooksPath, falling back to .git/hooks. Ground
# it before trusting a grep on it -- an unset or unreadable path must
# read as a failure, never a vacuous pass.
HOOKS_PATH="$(cd "$ROOT" && git config --get core.hooksPath 2>/dev/null)"
[ -n "$HOOKS_PATH" ] || HOOKS_PATH=".git/hooks"
case "$HOOKS_PATH" in
  /*) ACTIVE_HOOK="$HOOKS_PATH/pre-commit" ;;
  *) ACTIVE_HOOK="$ROOT/$HOOKS_PATH/pre-commit" ;;
esac
# Goes red when: core.hooksPath stops resolving to a real file (e.g. the
# hooks directory moves again without this assertion moving with it) --
# an unreadable/absent path must not be mistaken for "nothing to check".
assert_eq "$([ -n "$HOOKS_PATH" ] && [ -f "$ACTIVE_HOOK" ] && echo resolved || echo "unresolved($HOOKS_PATH)")" \
  "resolved" "the active pre-commit hook path resolves to a real, readable file"

# Goes red when: the export-refresh block is missing from the hook file
# git actually runs on commit -- the exact way this bug shipped silently:
# a correct-looking block existed, just not on the path git reads.
REFRESH_HITS=0
# Not `[ -f X ] && grep ... || echo 0`: grep -c already prints 0 on no
# match AND exits 1, so that chain's `||` fires too and doubles the
# output (measured: "0\n0"). Assign instead of chaining.
[ -f "$ACTIVE_HOOK" ] && REFRESH_HITS="$(grep -cF 'pi-harness export refresh' "$ACTIVE_HOOK" 2>/dev/null)"
assert_eq "$([ "$REFRESH_HITS" -ge 1 ] 2>/dev/null && echo present || echo "absent($REFRESH_HITS)")" \
  "present" "the ACTIVE hook (not a stale .git/hooks/pre-commit) carries the export-refresh block"

# --- Important fix (whole-branch review, I4): the branch built to stop
# ruling-loss is proven on its own history, not just trusted. Spec 2.4's
# whole motivation for this substrate is that 31 rulings were lost once
# already when a scratch ledger was deleted; this branch had repeated it --
# zero provenance events across 27 commits, zero notes on all 25 issues,
# the 25 execution rulings living only in a gitignored progress.md. Fixed
# by writing each ruling as a `bd note` on its task's tracking issue. Ground
# it on the COMMITTED EXPORT, not the live database -- a note that landed
# in bd but never made it into a regenerated, committed export.jsonl would
# still be a lost ruling the next clone cannot see. A floor of 25 (not
# >=1) means a near-empty export cannot pass as "some markers found".
RULING_MARKERS="$(cd "$ROOT" && grep -o 'RULING [0-9]*' .beads/export.jsonl 2>/dev/null | sort -u | wc -l | tr -d ' ')"
# Goes red when: the export is regenerated without the notes (ruling text
# never reached bd), or committed without being regenerated after (notes
# reached bd but not the file git actually carries).
assert_eq "$([ -n "$RULING_MARKERS" ] && [ "$RULING_MARKERS" -ge 25 ] && echo sufficient || echo "insufficient($RULING_MARKERS)")" \
  "sufficient" "the committed export carries at least 25 distinct ruling markers (all 25 execution rulings reached git)"



# ===== lib/beads.sh =====
. "$ROOT/lib/beads.sh"

# --- addressing never falls back to the caller's cwd ---
# Goes red when: beads_dir() starts honouring $PWD. That fallback is the one
# mistake that would write harness state into whatever database a lane
# worktree happens to sit above -- the reason spec 2.1 does not rely on
# bd's own worktree resolution (fact 1) even though it exists.
assert_eq "$(PI_HARNESS_BEADS_DIR="$FIX/elsewhere" beads_dir)" "$FIX/elsewhere" \
  "beads_dir honours the override"
assert_eq "$(cd "$FIX" && unset PI_HARNESS_BEADS_DIR; beads_dir)" "$(kit_db_root "$ROOT")" \
  "beads_dir defaults to the kit root (the main checkout, ph-12xe), NOT the caller's cwd"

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

# --- Critical fix (whole-branch review, caught post-hoc by the advisor):
# install.sh's own `bd hooks install --beads` call is the OTHER half of
# FIX 1. core.hooksPath is LOCAL git config -- never cloned -- while
# .beads/config.yaml and .beads/metadata.json ARE committed, so a fresh
# clone of an already-`bd init`ed repo has "an active beads workspace"
# but an UNSET core.hooksPath. Measured: `bd hooks install` with NO flag
# defaults to .git/hooks/ in that exact state, leaving core.hooksPath
# unset and the committed .beads/hooks/pre-commit (this fix's own
# refresh block) inactive on every fresh clone -- reproducing FIX 1's
# original bug on clone #1. Proven here with a REAL `git clone` of the
# rig, not an in-process assumption.
RIG_CLONE="$FIX/rig-clone"
( cd "$RIG" && git add -A && git commit -q -m "rig snapshot for clone test" >/dev/null 2>&1 ) || true
git clone -q "$RIG" "$RIG_CLONE" >/dev/null 2>&1
HOOKSPATH_BEFORE="$(cd "$RIG_CLONE" && git config --get core.hooksPath 2>/dev/null)"
# Goes red when: a fresh clone somehow already carries a hooksPath --
# the next assertion would then be proving nothing about the --beads fix.
assert_eq "${HOOKSPATH_BEFORE:-unset}" "unset" \
  "a fresh clone of the rig starts with core.hooksPath unset (grounds the next row)"

( cd "$RIG_CLONE" && bd --actor hub hooks install --beads >/dev/null 2>&1 )
HOOKSPATH_AFTER="$(cd "$RIG_CLONE" && git config --get core.hooksPath 2>/dev/null)"
# Goes red when: install.sh's call regresses to bare `bd hooks install`
# (no --beads) -- hooksPath would then stay unset/default to .git/hooks,
# and the committed export-refresh block would go dark on clone #1 again.
assert_eq "$([ "$HOOKSPATH_AFTER" = "$RIG_CLONE/.beads/hooks" ] && echo correct || echo "wrong($HOOKSPATH_AFTER)")" \
  "correct" "install.sh's exact hooks-install call activates .beads/hooks on a fresh clone"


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
# Goes red when: beads_dispatchable itself stops omitting a claimed step
# from ITS OWN output. Measured (Task 2 Step 6 mutation): stripping both
# `continue`s in beads_dispatchable's python reddens nothing here, because
# `bd ready` already excludes the claimed row before that python ever runs
# (fact 20) -- so this pair of assertions exercises bd's behaviour THROUGH
# the filter, not the filter itself. A filter you keep for defense and a
# monitor for bd regressing out from under it cannot be the same
# assertion: if bd stopped excluding the row, this filter would silently
# absorb the regression and these two lines would stay green regardless.
# The actual monitor for that regression is the raw-JSON assertion a few
# lines below ("bd ready itself excludes..."), which reads bd's own output
# directly, bypassing beads_dispatchable entirely. beads_gate_ready's
# identical-looking filter is different in kind, not just in name: fact 12
# measured that bd does NOT exclude a claimed molecule from `mol ready
# --gated`, so that filter IS load-bearing in production, and without it
# the hub would re-dispatch the same audit on every poll. This suite does
# not cover beads_gate_ready directly; that assertion belongs in
# beads-compose.test.sh (Task 10), per the brief.
D1="$(beads_hub q "dispatchable one")"
assert_eq "$(beads_dispatchable | awk -F'\t' -v id="$D1" '$1==id{print "listed"}')" "listed" \
  "an open unassigned step is dispatchable"
beads_hub update "$D1" --status in_progress --assignee lane1 >/dev/null
assert_eq "$(beads_dispatchable | awk -F'\t' -v id="$D1" '$1==id{print "listed"}')" "" \
  "a claimed step is NOT dispatchable"

# Important 3's monitor: reads bd's raw `ready --json` directly, bypassing
# beads_dispatchable's own filter entirely, so it goes red on a genuine bd
# regression (ready stops excluding a claimed step) regardless of which
# way the filter-mediated assertions above go. Production stays protected
# by the filter in lib/beads.sh either way; this is what would catch bd
# changing out from under it.
assert_eq "$(beads_hub ready --json 2>/dev/null | D1="$D1" python3 -c '
import json,os,sys
try: d=json.load(sys.stdin)
except Exception: sys.exit(0)
rows = d if isinstance(d,list) else d.get("issues",[])
ids = set(r.get("id","") for r in rows)
print("absent" if os.environ.get("D1","") not in ids else "present")
')" "absent" \
  "bd ready itself excludes the claimed step from its own output (fact 20, monitored directly)"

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

# --- round 2: an unparseable lease_expires_at must read as stale, not healthy ---
# Goes red when: beads_stale's per-row parse-failure branch reverts to
# `continue` (skip the row) instead of warning and reporting it stale.
# Real bd's lease_expires_at format always parses today (measured:
# `2026-11-19T17:39:18Z`-shaped), so this cannot be exercised against real
# bd -- a stub `bd` is placed first on PATH for this one call, returning a
# single in_progress row with a deliberately garbage lease_expires_at, and
# falling through to the real `bd` binary for every other invocation.
# Same technique test/unit/heartbeat.test.sh will later use with
# test/fixtures/fake-bd; chosen here over, e.g., writing directly into the
# rig's dolt tables because it exercises beads_stale's actual code path
# (a real bd JSON response) rather than the storage layer underneath it.
REALBD="$(command -v bd)"
STUBBIN="$FIX/stubbin"; mkdir -p "$STUBBIN"
cat > "$STUBBIN/bd" <<STUB
#!/usr/bin/env bash
case " \$* " in
  *" list --status in_progress --json "*)
    cat <<'JSON'
[{"id":"badlease-1","assignee":"someone","status":"in_progress","lease_expires_at":"not-a-timestamp"}]
JSON
    ;;
  *) exec "$REALBD" "\$@" ;;
esac
STUB
chmod +x "$STUBBIN/bd"

OLDPATH="$PATH"; export PATH="$STUBBIN:$PATH"
BADLEASE_OUT="$(beads_stale 2>"$FIX/badlease.err")"
BADLEASE_RC=$?
export PATH="$OLDPATH"
BADLEASE_ERR="$(cat "$FIX/badlease.err")"

assert_status 0 "$BADLEASE_RC" \
  "beads_stale still exits 0 for a per-row anomaly (bd answered; this is not a bd failure)"
assert_eq "$(printf '%s\n' "$BADLEASE_OUT" | awk -F'\t' '$1=="badlease-1"{print "listed"}')" "listed" \
  "a row whose lease_expires_at cannot be parsed is reported stale, not silently healthy"
assert_eq "$(printf '%s' "$BADLEASE_ERR" | grep -c 'unparseable')" "1" \
  "beads_stale warns on stderr naming the issue and the unparseable value"

# --- Critical 2: a helper must distinguish "nothing" from "bd didn't answer" ---
# Goes red when: bin/parked (or beads_deferred) goes back to reading an
# unreachable database as an empty, successful result -- the bin/board bug
# bin/parked's own header quotes as its reason to exist, reproduced here on
# purpose against a directory that was never created.
UNREACHABLE="$FIX/does-not-exist"
PARKED_BAD_OUT="$(PI_HARNESS_BEADS_DIR="$UNREACHABLE" bash "$ROOT/bin/parked" 2>&1)"; PARKED_BAD_RC=$?
assert_status 3 "$PARKED_BAD_RC" \
  "bin/parked exits nonzero (not a false-clean 0) when the database is unreachable"
assert_eq "$(printf '%s' "$PARKED_BAD_OUT" | grep -c ' parked, .* without a condition')" "0" \
  "bin/parked prints no 'N parked' summary it could not compute"

(PI_HARNESS_BEADS_DIR="$UNREACHABLE" beads_deferred >/dev/null 2>/dev/null)
BEADS_DEFERRED_BAD_RC=$?
assert_status 3 "$BEADS_DEFERRED_BAD_RC" \
  "beads_deferred itself returns nonzero when bd cannot reach the database, not empty-and-0"

# ===== kit's own parked board =====
# Goes red when: the kit's database holds fewer than 15 ported deferred
# items, or any one of them lacks its CONDITION line. 14 rows across the
# two markdown tables collapsed to 11 distinct items (two were
# byte-identical across both specs; the maxSpawns pair had already
# drifted into two different conditions), plus 4 residual findings that
# exist nowhere on disk -- see spec 2.3. 11 + 4 = 15.
#
# Plus 2 more from the final whole-branch review's fix wave, each with a
# real CONDITION, not a standing fact: the beads-compose.test.sh audit-leg
# coverage gap (too large for one fix wave) and bin/parked's own lint gap
# (checks a CONDITION: line exists, not that its content is a condition --
# needs a second real occurrence before it earns a heuristic). 15 + 2 =
# 17. Following ruling 24's precedent: this count is intentionally
# hardcoded, not floored -- a future legitimate park/unpark SHOULD redden
# this row as a signal to update it deliberately, not slide past silently.
#
# 2026-11-24: 17 - 2 = 15. ph-96i was undeferred on the owner's instruction
# (delivered with ph-99z), and ph-2q3 was closed as obsolete, its condition
# met by bin/board's retirement.
# Same day, + 1 = 16: ph-xkfp parks the third lane-done audit's uncounted
# notes.
# 2026-11-25, + 1 = 17: ph-kf28 parks scoring the brief model override
# against the tier table until bin/lanes routes has enough rounds.
# 2026-11-25, - 1 = 16: ph-xkfp undeferred on the owner's instruction and
# dispatched as lane rm-stamps.
# Same day, - 1 = 15: ph-mzz undeferred on the owner's instruction; its
# measurement is test/stress/builder-load.sh.
# 2026-12-10, + 1 = 16: ph-mb1g parks Gas City Stage C until a gc release
# after 1.5.1 can rerun S12 with an injected limit.
# Same day, + 2 = 18: ph-2utw (change-notes) and ph-of2k (compact-restore),
# each until the session census crosses its threshold.
# 2026-12-11, + 1 = 19: ph-w3rs.8 (move claude-acct onto pi-claude-bridge), until a
# bridge release carries PR #316 or another fix for its issue #57.
# Same day, + 1 = 20: ph-w3rs.9 (pi-code hooks and plugins in the core set), until a
# bridge release has provider.disableAllHooks (PR #317).
# Same day, + 1 = 21: ph-w3rs.10 (kit extensions, lanes and dispatch as goodies),
# until ph-w3rs.8 and ph-w3rs.9 are closed or someone else asks for them.
# 2026-12-14, - 2 = 19: ph-w3rs.8 and ph-w3rs.9 undeferred on the owner's decision to
# take the bridge from the fork with #316 and #317 (test/online/bridge-fork.sh).
# Same day, + 1 = 20: ph-w3rs.11 (owner set's hooks through pi-code), split from
# ph-w3rs.9, until the owner's set loads pi-code's hooks part.
# Same day, + 2 = 22: ph-4d2w.5.1 (focused audit) and ph-4d2w.5.2 (experimenter),
# parked from the CasperCode imports with a condition each.
# Same day, - 1 = 21: ph-w3rs.10 closed.
KIT_PARKED="$(unset PI_HARNESS_BEADS_DIR; bash "$ROOT/bin/parked" 2>&1)"; KIT_RC=$?
assert_status 0 "$KIT_RC" "the kit's parked board passes its own CONDITION lint"
assert_eq "$(printf '%s' "$KIT_PARKED" | sed -n 's/^\([0-9]*\) parked.*/\1/p')" "21" \
  "the kit holds exactly 21 parked items (15 ported + 2 from the fix wave's review - 2 + 1 on 2026-11-24 + 1 - 2 on 2026-11-25 + 3 on 2026-12-10 + 3 on 2026-12-11 - 2 + 1 on 2026-12-14, + 2 ph-4d2w.5.1 and .5.2, - 1 ph-w3rs.10 closed)"

# ===== the hub's context carries the record =====
# The orchestrator's context is the bottleneck, so ~1.4k tokens of prime is a
# deliberate spend: it is how a hub that rotated accounts or lost its session
# still knows the project's measured facts (memories are injected at prime
# time and persist across account rotations).
#
# Goes red when: the append-system policy stops telling an agent how to reach
# the record. Asserted as a positive claim that each of the three verbs an
# agent cannot work without is named AT LEAST once -- not "exactly once": the
# section itself names bin/parked twice (once in the reach-it list, once in
# the deferral rule), so an "== 1" assertion would fail on correct text.
APPEND="$ROOT/policy/APPEND_SYSTEM.md"
# `bin/record` replaced `bd remember` (ph-4d2w.9): a bare bd in a lane reaches
# the repository's database, so facts go through the kit's own command.
for verb in "bd prime" "bin/record" "bin/parked"; do
  VERB_COUNT="$(grep -cF "$verb" "$APPEND")"
  assert_eq "$([ "$VERB_COUNT" -ge 1 ] && echo named || echo "absent($VERB_COUNT)")" "named" \
    "APPEND_SYSTEM.md names '$verb' at least once"
done

# --- the section is delivered to every session, so the RULE (not just the
# role vocabulary) must hold for both sides ---
# install.sh symlinks APPEND_SYSTEM.md into the account-level agent dir, so
# it reaches every pi session via --append-system-prompt -- orchestrator
# and builder alike -- with no delivery-side flag distinguishing them.
#
# An earlier version of this assertion checked only that the trigger words
# "handed a brief" and "orchestrating" occurred somewhere in the file. A
# reviewer rewrote the section to invert the obligation -- "whether you
# were handed a brief or not, feel free to run `bd prime` ... everyone
# benefits from orchestrating-style visibility" -- which keeps both trigger
# words verbatim while saying the opposite of the rule, and that version
# of the assertion stayed green. Presence of a role label is not presence
# of the restriction tied to it.
#
# This checks the actual prohibition/instruction bytes instead: that the
# builder clause carries the literal "Do **not** run `bd prime`." sentence
# (not merely the word "builder" or "handed a brief"), and that the
# orchestrator clause still carries its "run it **once** per session"
# instruction. Both are matched with grep -F against the real file bytes.
#
# Goes red when: the builder-side prohibition on `bd prime` is weakened,
# removed, or inverted into an invitation -- OR the orchestrator-side
# once-per-session instruction is removed. Does NOT go red on a wording
# change elsewhere in the section that leaves both exact sentences intact.
BUILDER_PROHIBITS_PRIME="$(grep -cF 'Do **not** run `bd prime`' "$APPEND")"
ORCH_PRIMES_ONCE="$(grep -cF 'Run it **once** per session' "$APPEND")"
assert_eq "$([ "$BUILDER_PROHIBITS_PRIME" -ge 1 ] && [ "$ORCH_PRIMES_ONCE" -ge 1 ] && echo rule-intact || echo "missing(builder=$BUILDER_PROHIBITS_PRIME,orch=$ORCH_PRIMES_ONCE)")" \
  "rule-intact" "the builder's bd-prime prohibition and the orchestrator's once-per-session rule are both present in the section's actual bytes, not just the role labels"

# Goes red when: a builder's brief starts telling builders to prime. A
# builder that reads the project's whole memory is a builder whose context
# is no longer bounded -- the hub primes once per session, builders never do.
assert_eq "$(grep -ci 'bd prime' "$ROOT/policy/BRIEF-TEMPLATE.md")" "0" \
  "the brief template does NOT instruct a builder to prime"

# --- prime-size baseline lives in a committed file, not bd kv ---
# bd kv writes do not reach `bd export` (bd's own `backup --help` says export
# "writes issue records to JSONL" -- kv is not an issue record), and
# .beads/embeddeddolt/ is gitignored, so a baseline recorded only in kv would
# vanish on a fresh clone restoring from the committed JSONL: every issue
# would survive, every baseline would not. The baseline is therefore one
# fact in one place, .beads/prime.baseline, committed alongside the export
# it sits next to.
#
# Goes red when: bd prime's output grows past the recorded baseline without
# anyone noticing, or the baseline file itself goes missing.
BASELINE_FILE="$ROOT/.beads/prime.baseline"
PRIME_NOW="$(unset PI_HARNESS_BEADS_DIR; bd -C "$(kit_db_root "$ROOT")" --actor hub prime 2>/dev/null | wc -c | tr -d ' ')"
PRIME_BASE="$(grep -E '^[0-9]+$' "$BASELINE_FILE" 2>/dev/null | tail -1)"
assert_eq "$([ -n "$PRIME_BASE" ] && echo recorded || echo missing)" "recorded" \
  "a prime-size baseline is recorded in the committed .beads/prime.baseline"

# Goes red when: `bd prime` itself goes silent (bd missing, the database
# unreachable, or the `prime` subcommand removed) -- without this guard,
# PRIME_NOW would read "0" and the doubling check below would pass
# vacuously ("0 <= baseline*2" is true), reporting "bounded" on a dead
# command instead of catching it.
assert_eq "$([ -n "$PRIME_NOW" ] && [ "$PRIME_NOW" -ge 1 ] && echo measurable || echo "empty($PRIME_NOW)")" \
  "measurable" "bd prime produces output at all (so the doubling check below is not a vacuous compare)"
assert_eq "$([ -n "$PRIME_BASE" ] && [ "$PRIME_NOW" -le $((PRIME_BASE * 2)) ] && echo bounded || echo "grew($PRIME_NOW vs $PRIME_BASE)")" \
  "bounded" "bd prime has not doubled against its recorded baseline"

# ===== bin/verdict =====
export PI_HARNESS_BEADS_DIR="$RIG"
V_RUN() { PI_HARNESS_BEADS_DIR="$RIG" bash "$ROOT/bin/verdict" "$@"; }

# --- counts must carry a denominator at the WRITE boundary ---
# `bd close --reason` takes free text (fact 9), so without this check
# "GREEN" with no denominator closes a step and the board reads as earned.
# This is the one piece of lib/status.sh's validation that had to survive
# its deletion.
G1="$(beads_hub q "verdict green")"
beads_hub update "$G1" --status in_progress --assignee lane1 >/dev/null
V_RUN lane1 "$G1" GREEN "38" >/dev/null 2>&1
assert_status 2 $? "verdict refuses counts with no denominator"
assert_eq "$(beads_issue_status "$G1")" "in_progress" \
  "a refused verdict leaves the step untouched"
V_RUN lane1 "$G1" PASSED "38 of 38" >/dev/null 2>&1
assert_status 2 $? "verdict refuses a word outside the vocabulary"

# --- GREEN closes with the counts in close_reason ---
V_RUN lane1 "$G1" GREEN "38 of 38" >/dev/null 2>&1
assert_status 0 $? "verdict accepts GREEN with a denominator"
assert_eq "$(beads_issue_status "$G1")" "closed" "GREEN closes the step"
assert_eq "$(beads_hub show "$G1" --json 2>/dev/null | python3 -c '
import json,sys
d=json.load(sys.stdin); r=d[0] if isinstance(d,list) else d
print(r.get("close_reason",""))')" "GREEN 38 of 38" \
  "the counts verdict round-trips verbatim into close_reason (fact 9)"

# --- RED returns the step to ready, with the note intact (fact 20) ---
R1="$(beads_hub q "verdict red")"
beads_hub update "$R1" --status in_progress --assignee lane2 >/dev/null
V_RUN lane2 "$R1" RED "12 of 38" "/abs/reports/r.md" >/dev/null 2>&1
assert_status 0 $? "verdict accepts RED"
assert_eq "$(beads_issue_status "$R1")" "open" \
  "RED unclaims the step so it returns to ready (the fix-round loop)"
assert_eq "$(beads_hub show "$R1" 2>/dev/null | grep -c 'RED 12 of 38')" "1" \
  "RED leaves a note carrying the counts"
assert_eq "$(beads_hub show "$R1" 2>/dev/null | grep -c '/abs/reports/r.md')" "1" \
  "RED's note carries the report pointer, not the report"

# --- the RED loop has a breaker ---
# Goes red when: the cap stops holding. The owner's brief said "no endless
# loops"; without this a RED lane re-dispatches forever.
R2="$(beads_hub q "verdict capped")"
beads_hub update "$R2" --status in_progress --assignee lane3 \
  --set-metadata "round=$BEADS_ROUND_CAP" >/dev/null
V_RUN lane3 "$R2" RED "1 of 38" "/abs/reports/c.md" >/dev/null 2>&1
assert_status 3 $? "verdict exits 3 at the round cap"
assert_eq "$(beads_issue_status "$R2")" "deferred" \
  "at the cap the lane is parked for the owner, not re-dispatched"

# --- PARKED-LIMIT defers; the account is never flipped ---
P1="$(beads_hub q "verdict limited")"
beads_hub update "$P1" --status in_progress --assignee lane4 >/dev/null
V_RUN lane4 "$P1" PARKED-LIMIT "0 of 38" "/abs/reports/p.md" >/dev/null 2>&1
assert_status 0 $? "verdict accepts PARKED-LIMIT"
assert_eq "$(beads_issue_status "$P1")" "deferred" \
  "PARKED-LIMIT defers the step (detect, park, ask -- never auto-flip)"

# --- fix round 1, Minor 2: PARKED-LIMIT establishes state before noting ---
# Goes red when: the defer and note swap back to note-first, defer-second --
# a failed defer would then leave a note on the issue claiming a park that
# never happened. Real `bd defer` does not fail on any issue shape this rig
# can construct (it happily defers a closed issue, and a second defer, both
# rc 0), so this uses a stub `bd` on PATH that forwards everything to the
# real binary except one issue's defer call, which it always refuses -- the
# only way available here to exercise the failure path.
REALBD="$(command -v bd)"
STUBBIN="$FIX/stub-bd"; mkdir -p "$STUBBIN"
PF1="$(beads_hub q "verdict limited, defer fails")"
beads_hub update "$PF1" --status in_progress --assignee lane7 >/dev/null
cat > "$STUBBIN/bd" <<STUB
#!/usr/bin/env bash
case " \$* " in
  *"defer $PF1"*) echo "stub: refusing defer on $PF1" >&2; exit 1 ;;
esac
exec "$REALBD" "\$@"
STUB
chmod +x "$STUBBIN/bd"
PATH="$STUBBIN:$PATH" V_RUN lane7 "$PF1" PARKED-LIMIT "0 of 38" "/abs/reports/pf.md" >/dev/null 2>&1
assert_status 2 $? "a failed defer on PARKED-LIMIT surfaces as a nonzero exit"
assert_eq "$(beads_issue_status "$PF1")" "in_progress" \
  "...and the step is not left deferred by a defer that never happened"
assert_eq "$(beads_hub show "$PF1" 2>/dev/null | grep -c 'PARKED-LIMIT 0 of 38')" "0" \
  "...and no note was written before the defer was confirmed (no write-then-refuse)"

# --- fix round 1, Minor 1: LOST surfaces a failed unclaim, never silence ---
# Goes red when: a failed unclaim on LOST goes back to being swallowed
# (`|| true`) -- LOST means "nothing is holding the lease", so a caller
# that gets exit 0 despite the release failing would believe that when it
# is false. Uses a real bd refusal (fact 14: a non-assignee's unclaim is
# refused, rc 1) rather than a stub, since this failure mode is reachable
# on an ordinary issue -- no bd misbehavior needs simulating.
L1="$(beads_hub q "verdict lost, wrong actor")"
beads_hub update "$L1" --status in_progress --assignee lane8 >/dev/null
V_RUN lane9 "$L1" LOST "5 of 38" "/abs/reports/l.md" >/dev/null 2>&1
assert_status 2 $? "LOST surfaces a failed unclaim as a nonzero exit, not a quiet success"
assert_eq "$(beads_issue_status "$L1")" "in_progress" \
  "...and the claim is still visibly held, not silently cleared"

# --- bin/lanes reap: after the report, stop the sidecar; LOST a step left in_progress ---
# Goes red when: reap on a closed step writes anything, reap on an in_progress
# step skips the LOST 0 of 1, or either leaves the sidecar running.
export PI_HARNESS_RUN_DIR="$FIX/run"; mkdir -p "$PI_HARNESS_RUN_DIR"
REAP() { PI_HARNESS_BEADS_DIR="$RIG" bash "$ROOT/bin/lanes" reap "$@"; }
fake_sidecar() { sleep 300 & echo $! > "$PI_HARNESS_RUN_DIR/$1.pid"; FAKE_PID=$!; }
alive() { kill -0 "$1" 2>/dev/null && echo alive || echo dead; }
RC1="$(beads_hub q "reap closed")"
beads_hub update "$RC1" --status in_progress --assignee lane1 >/dev/null
V_RUN lane1 "$RC1" GREEN "1 of 1" >/dev/null 2>&1
fake_sidecar "$RC1"; P1=$FAKE_PID
REAP "$RC1" >/dev/null 2>&1; assert_status 0 $? "reap on a closed step exits 0"
assert_eq "$(alive $P1)" "dead" "...and stops the sidecar"
assert_eq "$(beads_hub show "$RC1" --json 2>/dev/null | python3 -c '
import json,sys
d=json.load(sys.stdin); r=d[0] if isinstance(d,list) else d
print(r.get("close_reason",""))')" "GREEN 1 of 1" "...and leaves the builder's own verdict alone"
RP1="$(beads_hub q "reap in progress")"
beads_hub update "$RP1" --status in_progress --assignee lane2 >/dev/null
fake_sidecar "$RP1"; P2=$FAKE_PID
REAP "$RP1" >/dev/null 2>&1; assert_status 0 $? "reap on an in_progress step exits 0"
assert_eq "$(beads_hub show "$RP1" 2>/dev/null | grep -c 'LOST 0 of 1')" "1" "...writes LOST 0 of 1 as the lane actor"
assert_eq "$(beads_issue_status "$RP1")" "open" "...which releases the claim"
assert_eq "$(alive $P2)" "dead" "...and stops the sidecar"
kill $P1 $P2 2>/dev/null

# --- the assignee check is beads', and verdict does not route around it ---
# Goes red when: verdict starts passing --force or acting as the hub for a
# builder's close. Fact 14: only the assignee may act on a claimed issue.
X1="$(beads_hub q "verdict wrong actor")"
beads_hub update "$X1" --status in_progress --assignee lane5 >/dev/null
V_RUN lane6 "$X1" GREEN "1 of 1" >/dev/null 2>&1
assert_status 2 $? "a non-assignee cannot write a verdict"
assert_eq "$(beads_issue_status "$X1")" "in_progress" \
  "...and the step is untouched by the attempt"

# --- RULING 13: no source file in the kit passes --force to any bd call ---
# Goes red when: any future edit adds --force anywhere under bin/ or lib/.
# Three separate bd refusals are this design's entire enforcement -- a
# blocked issue cannot be closed (fact 8), another actor's claim cannot be
# closed out from under it (fact 14), and a live claim cannot be stolen
# (fact 23) -- and every one of those refusals names --force as its own
# override. So a builder cannot close another lane's step, cannot unclaim
# it, and cannot close a step while its audit gate blocks it, UNLESS one
# --force appears anywhere in the kit's own sources. This lint makes that
# absence mechanical rather than a convention someone has to remember. A
# legitimate future need for --force should delete this assertion as a
# deliberate act, not slip past it unnoticed. Scoped to the literal flag,
# not to "close" specifically: it also catches the equally-forbidden
# `bd init --force` and an `unclaim --force` steal, and a plain substring
# scan avoids the false positives a `-f` short-flag check would invite
# from ordinary `[ -f file ]` tests elsewhere in these same scripts.
#
# Minor: a scan that silently reached nothing -- ROOT wrong, bin/ or lib/
# renamed, grep itself erroring -- would report zero matches and read as a
# pass for the wrong reason (the same "satisfied by silence" shape as the
# baseline check this plan has already caught twice). beads_as is called
# by name in both directories, so finding it first proves this grep -r is
# actually reading real files before its "zero --force" count is trusted.
SCAN_REACHED="$(cd "$ROOT" && grep -rlF -- 'beads_as' bin lib 2>/dev/null | wc -l | tr -d ' ')"
assert_eq "$([ -n "$SCAN_REACHED" ] && [ "$SCAN_REACHED" -ge 1 ] && echo reached || echo "unreached($SCAN_REACHED)")" \
  "reached" "the --force scan's grep actually reaches files under bin/ and lib/ (so its zero count below is not vacuous)"

FORCE_HITS="$(cd "$ROOT" && grep -rlF -- '--force' bin lib 2>/dev/null | wc -l | tr -d ' ')"
assert_eq "$FORCE_HITS" "0" \
  "no source file in the kit passes --force to any bd call (close and bd init forbid it outright)"

# --- RULING 17, round 2: no source file in the kit calls `bd gate`'s
# resolve verb ---
# Goes red when: any future edit adds a call to that verb anywhere under
# bin/ or lib/. Measured (task-8-report.md): it is a SEPARATE code path
# from `bd close` that skips bd's ownership check entirely, and the closer
# is recorded nowhere afterward -- not even close_reason. This kit's own
# beads_gate_ready withholds a molecule whose gate shows the fingerprint of
# that bypass (no valid counts verdict in close_reason); this kit's own
# sources must never use the bypass that withholding exists to defend
# against. Same spirit as the --force lint above, scoped to the literal
# two-word invocation (lowercase, one space) rather than to "gate" alone,
# since "gate" by itself appears throughout this file's own vocabulary
# (gate-ready, audit gate, ...) and would make the scan noisy without
# making it any more honest. Reuses the SCAN_REACHED guard established by
# the --force lint immediately above -- same ROOT, same bin/lib dirs, same
# run, so a second "did this grep even reach anything" assertion here
# would just repeat that one's own fact.
GATE_RESOLVE_HITS="$(cd "$ROOT" && grep -rlF -- 'gate resolve' bin lib 2>/dev/null | wc -l | tr -d ' ')"
assert_eq "$GATE_RESOLVE_HITS" "0" \
  "no source file in the kit calls bd gate's resolve verb (the ownership-check bypass beads_gate_ready defends against)"

# ===== the committed board carries no personal data =====
# Goes red when: the noreply-email clean filter (.gitattributes) is not set up
# in this clone, so the staged export carries a home path or a creator email.
# git skips an unconfigured filter without a word, so this is the only alarm.
# Reads the index copy: it is what the next commit takes.
if git -C "$ROOT" cat-file -e :.beads/export.jsonl 2>/dev/null; then
  LEAK="$(git -C "$ROOT" show :.beads/export.jsonl | python3 -c '
import json, re, sys
bad = set()
for line in sys.stdin:
    if "/Users/" in line or "/home/" in line: bad.add("home path")
    try: owner = json.loads(line).get("owner", "")
    except Exception: continue
    if owner and not owner.endswith("@users.noreply.github.com"): bad.add("owner address")
print(" ".join(sorted(bad)))')"
  assert_eq "$LEAK" "" "the staged board export holds no home path and no owner address outside users.noreply.github.com"
else
  assert_skip "the staged board export holds no personal data" "no .beads/export.jsonl in the index"
fi

assert_summary
