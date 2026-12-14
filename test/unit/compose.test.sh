#!/usr/bin/env bash
# THE COMPOSITION TEST. Walks docs/HUB.md's documented Preparing and Dispatch procedure
# end to end, in a mktemp fixture, using the REAL binaries through the
# symlinks install.sh makes -- with a stub standing in for any real pi/claude
# invocation, so this is offline and hermetic.
#
# Why it exists: seven scoped reviews and 334 assertions missed four Critical
# defects because nothing ever executed the composition. Every piece was
# tested and the pieces did not fit:
#   - the builder could not read its brief (relative path, sibling cwd);
#   - its status file landed where the board never looks (${PWD}/lanes
#     resolved inside the lane);
#   - every HEALTHY lane reported MISMATCH (report path tested against the
#     hub's cwd while the template prescribed a lane-relative one);
#   - nothing told the builder to call status_write at all.
#
# All four defects were in the status/board half of this contract -- the
# status file, bin/board, and the MISMATCH discriminator. That half is
# retired (Task 9): a lane's state is a database row now, which cannot be
# torn and cannot fail to appear, so there is no MISMATCH/MISSING/MALFORMED
# class left to test here. Its replacement composition test is
# test/unit/beads-compose.test.sh. What stays below is the half of the seam
# that is still true after the move: a brief must be readable from where the
# builder actually stands, and a relative Report path must never reach one.
#
# So the assertions below are deliberately about SEAMS, not units: what one
# command hands the next, and whether the thing receiving it can use it from
# where it actually stands. Nothing here sets PI_HARNESS_LANES_DIR -- that
# variable no longer exists; a lane's state lives in bd now.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"

FIX="$(cd "$(mktemp -d)" && pwd -P)"
trap 'pi_harness_rm_wrapdir; rm -rf "$FIX"' EXIT

# --- a throwaway beads rig for this suite ---
# bin/dispatch now claims through the real bd before it ever prints spawn
# args (Task 6), so this suite must NOT resolve to the kit's own .beads --
# that database holds the owner's 10 open + 15 deferred tracking issues, and
# this file must never touch them. PI_HARNESS_SKIP_HEARTBEAT is for suites
# that do not exercise bin/heartbeat.
. "$ROOT/lib/beads.sh"
CDRIG="$FIX/cdrig"; mkdir -p "$CDRIG"
( cd "$CDRIG" && git init -q . && git config user.email c@c.com && git config user.name c \
    && bd init --prefix cdrig >/dev/null 2>&1 )
export PI_HARNESS_BEADS_DIR="$CDRIG"
export PI_HARNESS_SKIP_HEARTBEAT=1
CISSUE="$(beads_hub q "compose smoke")"

export HOME="$FIX/home"; mkdir -p "$HOME/.claude-work"
export PI_HARNESS_TEST_AGENT_DIR="$FIX/home/.pi/agent"; mkdir -p "$PI_HARNESS_TEST_AGENT_DIR"
export PI_HARNESS_SKIP_MCP=1

# bd's one-time first-run notice writes its ack to $HOME/.config/bd and
# otherwise PREPENDS itself to the first bd call's stdout under a fresh
# HOME -- measured: it corrupted the very first captured spawn-args line
# below, smearing banner text across every tab-split field downstream (lane
# name, model, cwd all read back as the banner instead). Pre-seed the
# marker so this hermetic HOME behaves like one that already acknowledged
# it, and disable metrics outright since this suite is meant to run fully
# offline.
mkdir -p "$HOME/.config/bd"
cat > "$HOME/.config/bd/config.yaml" <<'YAML'
metrics:
    disabled: true
    notice_shown: true
YAML

# --- the stub: nothing in this file may reach a real pi or claude ---
# Both record the attempt and fail. CANARY is asserted absent at the end, so
# "offline" is measured rather than assumed.
STUB="$FIX/stub"; mkdir -p "$STUB"
CANARY="$FIX/live-call-attempted"
for prog in pi claude; do
  cat > "$STUB/$prog" <<EOF
#!/usr/bin/env bash
printf '%s %s\n' "$prog" "\$*" >> "$CANARY"
echo "compose.test.sh: refusing a real $prog invocation" >&2
exit 97
EOF
  chmod +x "$STUB/$prog"
done
export PATH="$STUB:$PATH"

# --- step 0: install, so the commands are on PATH exactly as HUB.md says ---
BIN="$FIX/bin"; mkdir -p "$BIN"
PI_HARNESS_BIN_DIR="$BIN" bash "$ROOT/install.sh" >/dev/null 2>&1
export PATH="$BIN:$PATH"
# board is retired (Task 9); the current command set is lane, dispatch,
# lanes, parked, verdict, heartbeat, prepare, record.
assert_eq "$(for c in lane dispatch lanes parked verdict heartbeat prepare record; do
  command -v "$c" >/dev/null 2>&1 || { echo missing; break; }; done; echo ok | tail -1)" \
  "ok" "0. every command docs/HUB.md names is on PATH after install.sh"

# --- the orchestrated repo ---
REPO="$FIX/proj"; mkdir -p "$REPO"
git -C "$REPO" init -q
git -C "$REPO" config user.email t@t; git -C "$REPO" config user.name t
echo one > "$REPO/f.txt"; git -C "$REPO" add f.txt; git -C "$REPO" commit -qm one

# ===== step 1: a lane is created =====
LANE_OUT="$(cd "$REPO" && lane new auth work 2>&1)"
assert_status 0 $? "1. lane new exits 0"
LANE_DIR="$(printf '%s\n' "$LANE_OUT" | sed -nE 's/^[[:space:]]*dir[[:space:]]+(.*)$/\1/p')"
assert_eq "$([ -n "$LANE_DIR" ] && echo yes || echo no)" "yes" \
  "1. lane new prints the lane dir the hub must pass to dispatch"
assert_eq "$([ -d "$LANE_DIR" ] && echo yes || echo no)" "yes" \
  "1. that dir exists on disk"
assert_eq "$(printf '%s' "$LANE_DIR" | cut -c1)" "/" \
  "1. the lane dir is absolute, so it can be handed straight to dispatch"
# the lane really is a SIBLING of the repo, which is what makes every
# relative path in this contract wrong
assert_eq "$(dirname "$LANE_DIR")" "$(dirname "$REPO")" \
  "1. the lane is a sibling of the repo, not inside it"

# ===== step 2: a brief written from the template validates =====
# Built by substituting the SHIPPED template's placeholders, not by writing a
# brief from scratch: a template whose fields cannot be filled into something
# that validates is the defect, and only using the real file catches it.
mkdir -p "$REPO/lanes" "$REPO/docs/lanes"
BRIEF="$REPO/lanes/auth.brief.md"
REPORT_PATH="$REPO/docs/lanes/2026-11-18-auth-report.md"
cp "$ROOT/policy/BRIEF-TEMPLATE.md" "$BRIEF"
fill() { # <field> <value>
  local f="$1" v="$2" tmp="$BRIEF.tmp"
  sed -E "s|^- ${f}:.*$|- ${f}: ${v}|" "$BRIEF" > "$tmp" && mv -f "$tmp" "$BRIEF"
}
fill 'Objective'      'Replace the session cookie parser with the typed reader.'
fill 'Files in scope' 'src/auth/cookie.ts'
fill 'Verify'         'true'
fill 'Report'         "$REPORT_PATH"
fill 'Issue'          "$CISSUE"
fill 'Account'        'work'
fill 'Authorized'     'none'
fill 'Done means'     "the Verify command's counts with denominators."
# Status is no longer a brief field at all (Task 6 retired it from the
# contract; Task 9 retired the file and the board that read it). A lane's
# state is a database row -- the builder closes through bin/verdict, which
# this suite does not simulate; beads-compose.test.sh exercises that half.

# Validated through the real validator, from the hub's cwd.
( cd "$REPO" && . "$ROOT/lib/brief.sh" && brief_validate "$BRIEF" ) >/dev/null 2>&1
assert_status 0 $? "2. a brief filled in from the shipped template validates"
# and the unedited template does NOT -- so step 2 is a real step, not a
# formality a hub could skip by dispatching the template as-is
( . "$ROOT/lib/brief.sh" && brief_validate "$ROOT/policy/BRIEF-TEMPLATE.md" ) >/dev/null 2>&1
assert_status 2 $? "2. the unedited template does not validate, so it cannot be dispatched"

# The three tester templates are briefs too: unedited they are refused, filled
# in they validate, so the hub dispatches them like any other brief.
# Goes red when: a tester template drops a required field, or ships filled in.
for t in TERMINAL WEB API; do
  TB="$REPO/lanes/auth-verify-$t.brief.md"
  cp "$ROOT/policy/VERIFY-$t.md" "$TB"
  ( . "$ROOT/lib/brief.sh" && brief_validate "$TB" ) >/dev/null 2>&1
  assert_status 2 $? "2. the unedited VERIFY-$t.md does not validate"
  for kv in "Objective=Search shows a result count." "Files in scope=$REPO/run" "Verify=bun dev" \
            "Checks=1. a search shows its count" "Report=$REPORT_PATH" "Issue=$CISSUE" \
            "Account=work" "Authorized=service"; do
    sed -E "s|^- ${kv%%=*}:.*$|- ${kv%%=*}: ${kv#*=}|" "$TB" > "$TB.tmp" && mv -f "$TB.tmp" "$TB"
  done
  ( . "$ROOT/lib/brief.sh" && brief_validate "$TB" ) >/dev/null 2>&1
  assert_status 0 $? "2. VERIFY-$t.md filled in validates"
  rm -f "$TB"
done

# A brief whose Report is LANE-RELATIVE -- the exact shape the template used
# to prescribe -- must never reach a builder. This is the Critical-1c defect
# made impossible rather than merely documented: dispatch cannot emit spawn
# args for it at all, so there is no path by which a healthy lane can come
# back MISMATCH because its report path meant two different things at the two
# ends of the contract.
sed -E 's|^- Report:.*|- Report: docs/lanes/2026-11-18-auth-report.md|' "$BRIEF" > "$REPO/lanes/relrep.brief.md"
( cd "$REPO" && dispatch lanes/relrep.brief.md "$LANE_DIR" "$CISSUE" ) >/dev/null 2>&1
assert_status 2 $? "2. dispatch REFUSES a brief whose Report path is lane-relative (Critical 1c)"
rm -f "$REPO/lanes/relrep.brief.md"

# ===== step 3: dispatch emits a brief path readable FROM THE LANE'S CWD =====
ARGS="$(cd "$REPO" && dispatch lanes/auth.brief.md "$LANE_DIR" "$CISSUE" 2>&1)"
assert_status 0 $? "3. dispatch exits 0 on a valid brief"
assert_eq "$(awk -F'\t' 'NR==1{print NF}' <<<"$ARGS")" "5" \
  "3. dispatch emits five tab-separated spawn fields"
SP_LANE="$(cut -f1 <<<"$ARGS")"; SP_MODEL="$(cut -f2 <<<"$ARGS")"
SP_THINK="$(cut -f3 <<<"$ARGS")"
SP_CWD="$(cut -f4 <<<"$ARGS")";  SP_TASK="$(cut -f5 <<<"$ARGS")"
assert_eq "$SP_LANE" "auth" "3. the spawn args name the lane"
assert_eq "$SP_CWD" "$LANE_DIR" "3. the spawn cwd is the lane dir lane new printed"
assert_eq "$(printf '%s' "$SP_MODEL" | grep -cE '^claude-acct/auto/claude-(haiku|sonnet|opus)-5-5$')" "1" \
  "3. the spawn model is a real tiered builder model"
assert_eq "$(printf '%s' "$SP_THINK" | grep -cE '^(low|medium|high)$')" "1" \
  "3. the spawn carries a thinking level alongside the model"

TASK_BRIEF="$(sed -E 's/^Read (.*) and execute it\..*$/\1/' <<<"$SP_TASK")"
assert_eq "$(printf '%s' "$TASK_BRIEF" | cut -c1)" "/" \
  "3. the brief path in the task string is absolute"
# THE seam assertion: readable from the lane, which is where the builder runs.
assert_eq "$( (cd "$LANE_DIR" && [ -r "$TASK_BRIEF" ] && echo readable || echo unreadable) )" \
  "readable" "3. the brief is readable FROM THE LANE'S CWD (Critical 1a)"

# ===== step 3b: HUB.md's Preparing, as one command, then Dispatch =====
# The same template-filled brief, its Issue back to a placeholder, prepared by
# the installed `prepare` from the orchestrated repo and dispatched as printed.
# Goes red when: prepare's output no longer fits dispatch's arguments.
mkdir -p "$CDRIG/.beads/formulas"; cp "$ROOT/.beads/formulas/lane.formula.toml" "$CDRIG/.beads/formulas/"
sed -E 's|^- Issue:.*$|- Issue: <filled in by bin/prepare>|' "$BRIEF" > "$REPO/lanes/pp.brief.md"
PREP="$(cd "$REPO" && prepare - pp work lanes/pp.brief.md 2>/dev/null)"
assert_status 0 $? "3b. prepare exits 0 from the orchestrated repo"
PP_DIR="$(awk -F'\t' '$1=="dir"{print $2}' <<<"$PREP")"; PP_BUILD="$(awk -F'\t' '$1=="build"{print $2}' <<<"$PREP")"
PP_ARGS="$(cd "$REPO" && dispatch lanes/pp.brief.md "$PP_DIR" "$PP_BUILD" 2>&1)"
assert_status 0 $? "3b. dispatch takes the dir and build id prepare printed"
assert_eq "$(cut -f4 <<<"$PP_ARGS")" "$PP_DIR" "3b. the spawn cwd is the lane dir prepare printed"

# ===== nothing above reached a real pi or claude =====
assert_eq "$([ -e "$CANARY" ] && cat "$CANARY" || echo none)" "none" \
  "4. the whole procedure ran offline -- no real pi or claude was invoked"

assert_summary
