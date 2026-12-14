#!/usr/bin/env bash
# Checks 1-5 are offline and gate every change. 6-11 need the real accounts.
# A skip counts against the denominator; it is never a pass.
#
# Every row below carries a one-line "goes red when" comment immediately
# above its run_unit/assert_* call. If that sentence can't be filled in,
# the row isn't a check -- see task-6-report.md for the mutation proofs.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"   # pin python3 before anything redirects HOME
# This file creates the wrapdir the 12 child suites then inherit and reuse,
# so it is the OWNER and the only process that may remove it. The offline
# path exits without ever reaching the live half's trap, so register the
# cleanup here rather than only there -- otherwise `--offline` leaks exactly
# one wrapdir per sweep, which is what measurement showed after the per-suite
# leak was fixed. The live half's trap calls the same function.
trap 'pi_harness_rm_wrapdir' EXIT
. "$ROOT/lib/accounts.sh"
OFFLINE=0; [ "${1-}" = "--offline" ] && OFFLINE=1
SENTINEL="${PI_HARNESS_SENTINEL_MODEL:-claude-haiku-4-5}"
# Overridable so a mutation test can point this at a fixture log without
# touching the real headroom install. See task-6-report.md mutation #2.
HRLOG="${PI_HARNESS_HEADROOM_LOG:-${HOME-}/.headroom/logs/proxy.log}"

# --- the parallel runner ---------------------------------------------------
# run_unit REGISTERS a suite; smoke_run_units (called once, after the last
# row) runs them concurrently and reports them in REGISTRATION order, so the
# printed rows and the verdict do not depend on which suite finishes first.
#
#   run_unit <label> <file> [<weight> [<after-file>]]
#     weight      start priority (larger starts first; roughly the seconds the
#                 suite, or the chain it heads, takes alone). It never changes
#                 what runs or what is reported.
#     after-file  a suite that must have FINISHED before this one starts --
#                 an ordering edge, used only where two suites really share
#                 state (see the one edge below).
#
# A suite that exits nonzero, or dies, is reported exactly as before: a FAIL
# row followed by its whole captured output. Nothing is left in a background
# job unreported: the runner does not return until every started suite has
# been collected, and an INT/TERM kills the lot.
#
# Concurrency is capped (PI_HARNESS_SMOKE_JOBS, default 8) because several
# suites are timing-sensitive (heartbeat intervals, hook timeouts, lane
# waits) and an unbounded stampede on a busy machine makes them flaky for
# reasons that have nothing to do with the code under test.
SMOKE_N=0; SMOKE_LABEL=(); SMOKE_FILE=(); SMOKE_WEIGHT=(); SMOKE_AFTER=()
SMOKE_T0=(); SMOKE_PID=(); SMOKE_LOG=(); SMOKE_STATE=(); SMOKE_RC=()   # STATE: wait|run|done
SMOKE_LOGDIR="$(mktemp -d)"
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$SMOKE_LOGDIR"; exit 130' INT TERM

run_unit() { # <label> <file> [<weight> [<after-file>]]
  SMOKE_LABEL[$SMOKE_N]="$1"; SMOKE_FILE[$SMOKE_N]="$2"
  SMOKE_WEIGHT[$SMOKE_N]="${3:-1}"; SMOKE_AFTER[$SMOKE_N]="${4-}"
  SMOKE_STATE[$SMOKE_N]=wait; SMOKE_LOG[$SMOKE_N]="$SMOKE_LOGDIR/$SMOKE_N.log"
  SMOKE_N=$((SMOKE_N+1))
}

smoke_report_unit() { # <index> : the same accounting + output run_unit always did
  local i="$1"
  if [ "${SMOKE_RC[$i]}" = "0" ]; then
    ASSERT_PASS=$((ASSERT_PASS+1))
    printf '  ok   %s (%s)\n' "${SMOKE_LABEL[$i]}" "$(tail -1 "${SMOKE_LOG[$i]}")"
  else
    ASSERT_FAIL=$((ASSERT_FAIL+1))
    printf '  FAIL %s\n' "${SMOKE_LABEL[$i]}"
    sed 's/^/       /' "${SMOKE_LOG[$i]}"
  fi
}

smoke_run_units() {
  local max="${PI_HARNESS_SMOKE_JOBS:-8}" running=0 finished=0 printed=0 SMOKE_EPOCH=$SECONDS
  local i j best bestw dep ready
  while [ "$finished" -lt "$SMOKE_N" ]; do
    # reap: a job is finished once its pid is gone (bash reaps it itself, so
    # `wait` then returns the saved exit status).
    for ((i=0; i<SMOKE_N; i++)); do
      [ "${SMOKE_STATE[$i]}" = run ] || continue
      kill -0 "${SMOKE_PID[$i]}" 2>/dev/null && continue
      wait "${SMOKE_PID[$i]}"; SMOKE_RC[$i]=$?
      SMOKE_STATE[$i]=done; running=$((running-1)); finished=$((finished+1))
      [ -n "${PI_HARNESS_SMOKE_TIMES-}" ] && \
        printf '[times] %3ss start +%ss  %s\n' "$((SECONDS-SMOKE_T0[i]))" "$((SMOKE_T0[i]-SMOKE_EPOCH))" "${SMOKE_FILE[$i]##*/}" >&2
    done
    # start: heaviest ready suite first, until the cap
    while [ "$running" -lt "$max" ]; do
      best=-1; bestw=-1
      for ((i=0; i<SMOKE_N; i++)); do
        [ "${SMOKE_STATE[$i]}" = wait ] || continue
        ready=1; dep="${SMOKE_AFTER[$i]}"
        if [ -n "$dep" ]; then
          for ((j=0; j<SMOKE_N; j++)); do
            [ "${SMOKE_FILE[$j]}" = "$dep" ] && [ "${SMOKE_STATE[$j]}" != done ] && ready=0
          done
        fi
        [ "$ready" = 1 ] && [ "${SMOKE_WEIGHT[$i]}" -gt "$bestw" ] && { best=$i; bestw="${SMOKE_WEIGHT[$i]}"; }
      done
      [ "$best" -ge 0 ] || break
      bash "${SMOKE_FILE[$best]}" >"${SMOKE_LOG[$best]}" 2>&1 &
      SMOKE_PID[$best]=$!; SMOKE_STATE[$best]=run; running=$((running+1)); SMOKE_T0[$best]=$SECONDS
    done
    # print every row whose predecessors have all been printed
    while [ "$printed" -lt "$SMOKE_N" ] && [ "${SMOKE_STATE[$printed]}" = done ]; do
      smoke_report_unit "$printed"; printed=$((printed+1))
    done
    [ "$finished" -lt "$SMOKE_N" ] && sleep 0.2
  done
  while [ "$printed" -lt "$SMOKE_N" ]; do smoke_report_unit "$printed"; printed=$((printed+1)); done
  rm -rf "$SMOKE_LOGDIR"
}

pi_harness_resolve_dir() { # <path> -> prints the realpath (cd + pwd -P); empty + nonzero if <path> is empty or doesn't exist
  local p="${1-}"
  [ -n "$p" ] || return 1
  ( cd "$p" 2>/dev/null && pwd -P )
}

echo "offline checks"
# One row per test FILE. Running resolve.test.sh twice (once as "tiers", once as
# "grammar") would inflate the denominator by one while testing nothing new --
# exactly the unearned green the spec's verdict discipline forbids.
#
# Goes red when: any assertion inside the named suite file fails, OR the
# suite's own interpreter/sourcing blows up (nonzero exit either way). The
# printed "(N of M passed)" is the suite's own count, so a suite that loses
# assertions internally while still exiting 0 is visible in this row too,
# not just a bare "ok".
#
# What is serialised, and why (everything else runs concurrently): install.sh
# ends in `bd hooks install --beads` run against THIS kit's own checkout, which
# (re)writes .beads/hooks/* and the local git config core.hooksPath.
# install.test.sh and compose.test.sh both run install.sh; beads.test.sh then
# asserts on exactly that state (core.hooksPath resolves, the active
# pre-commit hook carries the export-refresh block, a clone of the checkout
# activates its hooks). Sequentially the writers always ran first. So there
# are two explicit edges: compose after install (two writers never overlap),
# and beads after install (the reader starts once the state is installed;
# compose's install.sh then re-runs the same call on the same state, which
# measured as a no-op -- same inode, same mtime, same config -- so it does not
# have to be waited for). The two beads suites otherwise only READ the kit's
# database (measured: concurrent bd readers of it agree), and every other
# suite works in its own mktemp fixture.
run_unit "1-3  resolution, walk-up, .lane-env grammar" "$ROOT/test/unit/resolve.test.sh" 1
run_unit "4-5  allowlist env and fail-closed"       "$ROOT/test/unit/shim.test.sh" 2
run_unit "     account enumeration"                 "$ROOT/test/unit/accounts.test.sh" 1
run_unit "     pi-acct behaviour"                   "$ROOT/test/unit/pi-acct.test.sh" 2
run_unit "     install idempotence"                 "$ROOT/test/unit/install.test.sh" 60
run_unit "     brief contract"                       "$ROOT/test/unit/brief.test.sh" 2
run_unit "     usage-limit matcher"                  "$ROOT/test/unit/limits.test.sh" 1
run_unit "     lane create/pin/rm"                   "$ROOT/test/unit/lane.test.sh" 4
run_unit "     dispatch guardrails"                  "$ROOT/test/unit/dispatch.test.sh" 80
# Goes red when: the spawn guard lets through a spawn with no model, no
# thinking level, or a non-claude-sdk model -- or refuses a well-formed one.
run_unit "     spawn guard"                          "$ROOT/test/unit/spawn-guard.test.sh" 1
# Goes red when: the Claude Code hook bridge stops blocking on exit 2 / deny,
# stops appending additionalContext, mis-maps a tool, or fails closed on a hook bug.
run_unit "     cc-hooks bridge"                      "$ROOT/test/unit/cc-hooks.test.sh" 4
# Goes red when: claude-for-pi stops passing its parent's process ID to
# limitswap pick --record-pid, or the limitswap rows in policy/cc-hooks.tsv
# stop passing --harness pi with that same process ID.
run_unit "     limitswap wiring"                     "$ROOT/test/unit/limitswap-wiring.test.sh" 1
# Goes red when: claude-for-pi@<name> stops fixing the account, lets the pointer
# win over it, runs against a lane pin to another account, or stops passing --keep.
run_unit "     fixed account (claude-acct)"          "$ROOT/test/unit/fixed-account.test.sh" 1
# Goes red when: claude-for-pi --print-dir starts claude, prints another folder than
# the shim would use, lets a fixed account move, or stops listing the variables its
# allowlist drops (extensions/claude-acct.ts removes them on the bridge route).
run_unit "     account decision (--print-dir)"       "$ROOT/test/unit/print-dir.test.sh" 1
# Goes red when: claude-acct stops registering one model per account, streams
# through the wrong account link, or stops applying the Claude preamble.
run_unit "     claude-acct provider"                 "$ROOT/test/unit/claude-acct.test.sh" 3
# Goes red when: the package checker misses a package that is absent, unpinned,
# filtered differently or installed at another version, or misses tool_search.
run_unit "     pi package pins and tool_search"      "$ROOT/test/unit/pi-packages.test.sh" 2
# Goes red when: an installed manifest package trips an admission signal with
# no row in policy/pi-admission-exceptions.tsv, two packages own one tool or
# command, a row goes stale, or the scan stops catching a planted setActiveTools.
run_unit "     pi package admission"                 "$ROOT/test/unit/admission.test.sh" 5
# Goes red when: pi-setup replaces or reorders a package the user has, writes
# half of a startup-model pair, undo removes an item the user changed, or
# doctor reports a conflict, an unscannable source or a missing transport wrong.
run_unit "     pi-setup (core, undo, doctor)"        "$ROOT/test/unit/pi-setup.test.sh" 4
# Goes red when: bootstrap.sh skips pi's installer when pi is missing, runs it
# when pi is there, overwrites a git checkout at the kit path, writes anything
# before its python3 check, or skips the start that downloads the packages.
run_unit "     bootstrap (one command, offline)"     "$ROOT/test/unit/bootstrap.test.sh" 4
run_unit "     HUB.md end to end (composition)"  "$ROOT/test/unit/compose.test.sh" 55 "$ROOT/test/unit/install.test.sh"

# beads record: a lane's state is a database row now, not a status file --
# bd init costs ~5s (spec fact 29), so each of these three carries that cost.
# Goes red when: any assertion inside beads.test.sh fails -- the kit's own
# .beads database or its committed export.jsonl no longer agree, or a
# rig-based assertion (round derivation, gate filtering, etc.) breaks.
run_unit "     beads record contract"                "$ROOT/test/unit/beads.test.sh" 46 "$ROOT/test/unit/install.test.sh"
# Goes red when: the heartbeat sidecar fails to take the lease, fails to
# refresh it, does not stop on `heartbeat stop`, or does not stop on its own
# once the issue it is leasing leaves in_progress underneath it.
run_unit "     heartbeat sidecar"                    "$ROOT/test/unit/heartbeat.test.sh" 17
# Goes red when: the documented hub loop -- lane new, dispatch's claim and
# round derivation, bin/verdict's write boundary, audit-assign's claim,
# bin/lanes gated's close_reason filter -- breaks at any seam, or this
# suite's own after-run checks find the kit's committed export/open/deferred
# counts disturbed by running it.
run_unit "     beads record composition (HUB.md loop)" "$ROOT/test/unit/beads-compose.test.sh" 70

# Item 11: a suite must not leak its python3 wrapdir. test/lib/env.sh made
# one with mktemp -d and nothing ever removed it -- measured at one per suite
# run, 11 per full offline sweep, with 1307 already accumulated on this
# machine. Counted as wrapdirs (a tmp dir holding a `python3` symlink) rather
# than as "entries under TMPDIR", which drifts under us for unrelated reasons
# and would make this row unfalsifiable.
#
# Goes red when: running one suite as a subprocess leaves behind more
# python3-wrapdirs than it started with -- i.e. env.sh stopped cleaning up,
# or a suite's EXIT trap stopped calling pi_harness_rm_wrapdir. The
# before-count is asserted reachable first, so a find that silently returns
# nothing (wrong TMPDIR) cannot make "no growth" true by measuring nothing.
# The child is run with the inherited wrapdir UNSET, which is the whole
# point: a child that adopts this file's wrapdir creates nothing and so can
# leak nothing, and measuring that configuration is an assertion that cannot
# fail. Measured: with the variable inherited, deleting the cleanup outright
# left this row green. Unset, the child must make its own and clean it up.
#
# The child moved from status.test.sh (retired in Task 9) to brief.test.sh:
# both source test/lib/env.sh with the matching trap, but brief.test.sh does
# not pay bd init's ~5s, so this row measures wrapdir cleanup, not beads --
# and it remains the only assertion in this repo that exercises env.sh's
# cleanup through a subprocess.
#
# MEASURED IN A PRIVATE TMPDIR. This used to `find` the whole shared TMPDIR
# twice; on this machine that directory holds ~44,000 entries (other tools'
# leaked scratch dirs, ~1,300 of them python3 wrapdirs), and each find cost
# ~20 s -- 40 of the 247 s this sweep took. It was also not a clean
# measurement: any other process on the machine making or removing a wrapdir
# between the two counts moved the number. The child is now run with TMPDIR
# pointing at a fresh directory of our own, so the only wrapdir that can
# appear in it is the child's. That directory is seeded with one canary
# wrapdir (a tmp dir holding a `python3` symlink) so the "before" count is
# >= 1 for a real reason -- the find demonstrably sees a wrapdir of exactly
# the shape env.sh makes -- and the child must leave the count unchanged.
# Deleting pi_harness_rm_wrapdir's rm (or a suite's call to it) leaves the
# child's wrapdir behind: before=1, after=2, red.
smoke_wrapdirs() { find "$1" -maxdepth 2 -name python3 -type l 2>/dev/null | wc -l | tr -d ' '; }
SMOKE_HYG="$(mktemp -d)"
mkdir "$SMOKE_HYG/canary" && ln -s "$(command -v python3)" "$SMOKE_HYG/canary/python3"
WRAP_BEFORE="$(smoke_wrapdirs "$SMOKE_HYG")"
# Started now, collected after the suites: it costs ~1 s and need not be
# on the critical path.
(
  unset PI_HARNESS_PY_WRAPDIR PI_HARNESS_PY_WRAPDIR_OWNER
  TMPDIR="$SMOKE_HYG" bash "$ROOT/test/unit/brief.test.sh"
) >/dev/null 2>&1 &
SMOKE_HYG_PID=$!

smoke_run_units
wait "$SMOKE_HYG_PID" 2>/dev/null
WRAP_AFTER="$(smoke_wrapdirs "$SMOKE_HYG")"
rm -rf "$SMOKE_HYG"
assert_eq "$([ -n "$WRAP_BEFORE" ] && [ "$WRAP_BEFORE" -ge 1 ] && echo countable || echo uncountable)" \
  "countable" "     tmp hygiene: the wrapdir count is measurable at all"
assert_eq "$WRAP_AFTER" "$WRAP_BEFORE" \
  "     tmp hygiene: a suite run leaks no python3 wrapdir"

if [ "$OFFLINE" = "1" ]; then assert_summary; exit $?; fi

echo "live checks"

# Goes red when: the real agent dir drifts from policy/pi-packages.json (a
# package self-updated, was removed, or settings.json lost a pin) or something
# turned tool_search on. The checker prints one line per mismatch.
PKG_OUT="$("$ROOT/bin/pi-packages-check" 2>&1)"; PKG_RC=$?
assert_eq "$PKG_RC:$PKG_OUT" "0:" "   pi packages match their pins and tool_search is off"

# acct_list returns every directory matching the naming convention,
# including a stale/never-logged-in one on this machine
# (.claude-nonexistentprobe). That is not an account the kit would ever
# select (acct_logged_in is the kit's own gate, used by pi-acct set) so
# check 6 is filtered to logged-in accounts the same way -- otherwise it
# would go red for a leaked directory that has nothing to do with the
# kit's own correctness. See task-6-report.md "surprising". Check 6
# compares orgName, which needs real logins to be meaningful.
ACCTS=()
while IFS= read -r a; do
  acct_logged_in "$a" && ACCTS+=("$a")
done < <(acct_list)

if [ "${#ACCTS[@]}" -lt 2 ]; then
  assert_skip "6 org differs between accounts" "need 2 logged-in accounts, found ${#ACCTS[@]}"
else
  o1="$(acct_json "${ACCTS[0]}" orgName)"; o2="$(acct_json "${ACCTS[1]}" orgName)"
  # Goes red when: orgName is empty for either account (acct_json/claude
  # broke) or the two logged-in accounts report the same org -- not just
  # when the strings happen to differ by accident of being empty.
  assert_eq "$([ -n "$o1" ] && [ -n "$o2" ] && [ "$o1" != "$o2" ] && echo differ || echo same)" "differ" \
    "6 orgName differs between ${ACCTS[0]} and ${ACCTS[1]}"
fi

# Item 7: check 7's invariant (spec fact 4) is about the shared STORE,
# and `projectsDirectory` is reported for logged-OUT accounts too --
# measured directly on this machine: a logged-out "work" still reports
# it, identically to logged-in "personal". Gating check 7 behind the
# same two-logged-in-accounts filter as check 6 was over-gating: it
# would SKIP for a reason that has nothing to do with the property this
# check actually tests. Gate instead on two accounts EXISTING with a
# projectsDirectory that actually RESOLVES on disk -- independent of
# login. This also naturally excludes a leaked/phantom directory like
# .claude-nonexistentprobe: measured, its reported projectsDirectory
# string does not resolve to anything real, so it is never counted here
# even though acct_list lists the directory.
PROJ_ACCTS=()
while IFS= read -r a; do
  p="$(acct_json "$a" projectsDirectory)"
  [ -n "$(pi_harness_resolve_dir "$p")" ] && PROJ_ACCTS+=("$a")
done < <(acct_list)

if [ "${#PROJ_ACCTS[@]}" -lt 2 ]; then
  assert_skip "7 shared projects store" "need 2 accounts with a resolvable projectsDirectory, found ${#PROJ_ACCTS[@]}"
else
  p1="$(acct_json "${PROJ_ACCTS[0]}" projectsDirectory)"; p2="$(acct_json "${PROJ_ACCTS[1]}" projectsDirectory)"
  # The invariant (spec fact 4) is about the shared STORE, not the string
  # `claude auth status --json` happens to report: each account's
  # projectsDirectory is normally a symlink (~/.claude-*/projects ->
  # ~/.claude/projects), so the reported strings legitimately differ
  # per-account while both resolve to the one real directory that makes
  # the extension's cross-account resume/fork/synthesize routes work.
  # Comparing the reported strings tests claude's output formatting, not
  # the invariant -- a false red here would get "fixed" by someone
  # replacing the symlink with a real directory, which is the exact
  # regression this check exists to catch. So resolve both to their real
  # path (cd + pwd -P, same idiom lib/resolve.sh already uses for the
  # same reason) and compare those. Both are non-empty and resolvable by
  # construction (PROJ_ACCTS was filtered on exactly that above).
  r1="$(pi_harness_resolve_dir "$p1")"; r2="$(pi_harness_resolve_dir "$p2")"
  # Goes red when: the two accounts' projectsDirectory values resolve
  # (after following symlinks) to different real directories -- the day
  # the shared-store symlink is replaced by a real directory and the
  # two accounts silently stop sharing sessions.
  assert_eq "$([ "$r1" = "$r2" ] && echo identical || echo differ)" "identical" \
    "7 projectsDirectory resolves identically (shared-store invariant, spec fact 4): ${PROJ_ACCTS[0]}=$p1 -> $r1 | ${PROJ_ACCTS[1]}=$p2 -> $r2"
fi

# Check 8's account loop in the original template never varied by account
# ($a was unused inside the command) so it could not go red for a wrong
# account -- a vacuous repeat, not three checks. It is also moot here:
# claude-sdk.json's pathToClaudeCodeExecutable is not pointed at
# bin/claude-for-pi on this machine (install.sh has not been run, per the
# constraint against running it against the real ~/.pi), so pi never
# dispatches through our shim regardless of which account is "selected".
# One honestly-labeled call against whatever pi resolves today exercises
# the live path without claiming to test per-account routing it cannot
# reach. HR_BEFORE is captured right before this call so check 9 can look
# only at rows this call could plausibly have produced.
HR_OK=0; HR_BEFORE=0
if pgrep -f 'headroom.*proxy' >/dev/null 2>&1 && [ -r "$HRLOG" ]; then
  HR_OK=1; HR_BEFORE="$(wc -l < "$HRLOG")"
fi

LIVE_CALL_OK=0
# Goes red when: pi/claude does not produce the exact literal text
# SMOKEOK -- wrong binary, broken auth, no resolvable account, or an
# output format change. A command that silently produces no output
# yields out="" here, which still fails this comparison, never passes.
out="$(cd "$ROOT" && PI_ACCOUNT_UNUSED=1 pi -p --no-session --model "claude-sdk/$SENTINEL" \
      "Reply with exactly SMOKEOK and nothing else." </dev/null 2>&1 | tail -1)"  # pi -p waits for stdin EOF
assert_eq "$out" "SMOKEOK" "8 live call returns the expected text"
[ "$out" = "SMOKEOK" ] && LIVE_CALL_OK=1

# Goes red when: proxy is down (no rows to find -- SKIP, never a vacuous
# pass), OR the host session's own traffic already used the sentinel
# heavily (SKIP -- rows can't be attributed to pi vs. the host), OR
# check 8 never actually ran a call (SKIP -- nothing to attribute), OR a
# headroom row DOES carry the sentinel model in the delta (RED -- would
# mean pi's traffic leaked into headroom's client=claude-code accounting,
# the exact billing-routing leak the shim's allowlist exists to close).
#
# The match is anchored on the trailing space ("model=$SENTINEL ") rather
# than a bare substring: headroom logs the bare alias pi requests
# (model=claude-haiku-4-5) AND, separately, a dated snapshot string for
# unrelated host/background calls (model=claude-haiku-4-5-20251001) --
# an unanchored grep treats the bare alias as a prefix of the dated one
# and conflates host rows into pi's count, which is the exact
# mis-attribution this check exists to prevent.
if [ "$LIVE_CALL_OK" = "0" ]; then
  assert_skip "9 headroom attribution" "check 8's live call did not succeed; nothing to attribute"
elif [ "$HR_OK" = "1" ]; then
  HR_AFTER="$(wc -l < "$HRLOG")"
  if [ "$HR_AFTER" -lt "$HR_BEFORE" ]; then
    assert_skip "9 headroom attribution" "log shrank/rotated between before and after; delta unreadable"
  else
    delta="$(tail -n "+$((HR_BEFORE+1))" "$HRLOG")"
    hits="$(printf '%s\n' "$delta" | grep -c "model=$SENTINEL " || true)"
    if printf '%s\n' "$delta" | grep -q "model=$SENTINEL msgs=[0-9]\{3,\}"; then
      assert_skip "9 headroom attribution" "host session also used $SENTINEL; cannot attribute"
    else
      assert_eq "$hits" "0" "9 no headroom rows for sentinel model $SENTINEL"
    fi
  fi
else
  assert_skip "9 headroom attribution" "headroom proxy not running; 'no rows' would be vacuous"
fi

# Goes red when: jcodemunch is not registered exactly once in `pi mcp
# list`. Counts the server's own `jcodemunch:` row only: pi lists the
# launch command (`uvx jcodemunch-mcp`) under it, so a bare match counted 2 -- not run via install.sh here (forbidden against the real ~/.pi),
# so this is expected to be red on an uninstalled machine; see report.
assert_eq "$(pi mcp list 2>/dev/null | grep -c '^jcodemunch:' || true)" "1" "10 jcodemunch registered"

# Live: two lanes, two accounts, each resolving its own pinned account, and
# each lane's step dispatchable through the real bd mechanism. bin/board is
# retired (Task 9); its replacement read surface is bin/lanes.
#
# Asserts the MECHANISM (account pinning + bd's own dispatchable-step
# record), never a model's answer.
#
# Goes red when: `bin/lane new` for two different real accounts does not
# pin EACH lane's .lane-env to its own account, OR two issues poured into an
# isolated rig database (never the kit's own .beads) do not both appear in
# `bin/lanes ready` -- i.e. lane new's pinning, or bd ready's own routing
# as bin/lanes reads it, broke.
if [ "${#ACCTS[@]}" -lt 2 ]; then
  assert_skip "11 two-lane dispatch" "need 2 logged-in accounts, found ${#ACCTS[@]}"
else
  LTMP="$(mktemp -d)"; trap 'pi_harness_rm_wrapdir; rm -rf "$LTMP"' EXIT
  LREPO="$LTMP/repo"; mkdir -p "$LREPO"
  git -C "$LREPO" init -q
  git -C "$LREPO" config user.email l@l; git -C "$LREPO" config user.name l
  echo one > "$LREPO/f.txt"; git -C "$LREPO" add f.txt; git -C "$LREPO" commit -qm one

  pin_ok=1
  for i in 0 1; do
    a="${ACCTS[$i]}"
    out="$(cd "$LREPO" && bash "$ROOT/bin/lane" new "l$i" "$a" 2>&1)" || pin_ok=0
    ldir="$(printf '%s\n' "$out" | sed -nE 's/^[[:space:]]*dir[[:space:]]+(.*)$/\1/p')"
    [ -n "$ldir" ] && [ -f "$ldir/.lane-env" ] && grep -qxF "export LANE_ACCOUNT=$a" "$ldir/.lane-env" || pin_ok=0
  done
  assert_eq "$pin_ok" "1" "11 lane new pins each of two lanes to its own real account"

  RIG="$LTMP/rig"; mkdir -p "$RIG"
  ( cd "$RIG" && git init -q . && git config user.email r@r.com && git config user.name r \
      && bd init --prefix smokerig >/dev/null 2>&1 )
  I0="$(bd -C "$RIG" --actor hub q "l0 dispatchable" 2>/dev/null)"
  I1="$(bd -C "$RIG" --actor hub q "l1 dispatchable" 2>/dev/null)"
  rows="$(PI_HARNESS_BEADS_DIR="$RIG" bash "$ROOT/bin/lanes" ready 2>/dev/null | grep -cE "^($I0|$I1)[[:space:]]")"
  assert_eq "$rows" "2" "11 bin/lanes ready lists both issues poured into the rig"
fi

assert_summary
