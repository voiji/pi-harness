#!/usr/bin/env bash
# THE COMPOSITION TEST. Walks docs/HUB.md's documented Dispatching procedure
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
# So the assertions below are deliberately about SEAMS, not units: what one
# command hands the next, and whether the thing receiving it can use it from
# where it actually stands. Nothing here sets PI_HARNESS_LANES_DIR -- the
# production path is the hub's cwd-derived one, and overriding it would hide
# exactly the defect this file exists to catch.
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
# that do not exercise bin/heartbeat (Task 7, not yet added under bin/).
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
assert_eq "$(command -v lane >/dev/null 2>&1 && command -v board >/dev/null 2>&1 \
  && command -v dispatch >/dev/null 2>&1 && echo all || echo missing)" "all" \
  "0. lane, board and dispatch are all on PATH after install.sh"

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
STATUS_PATH="$REPO/lanes/auth.status"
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
fill 'Done means'     "the Verify command's counts with denominators."
# Status is no longer a brief field (Task 6 retired it; the builder closes
# through bin/verdict now). board.sh and lib/status.sh are not in this
# task's scope -- they are retired in a later task -- so step 4 below still
# simulates a builder calling status_write, and needs a Status PATH to call
# it with. brief_validate only walks brief_required_fields, so an extra,
# non-required field is silently ignored rather than refused.
printf '%s\n' "- Status: $STATUS_PATH" >> "$BRIEF"

# Validated through the real validator, from the hub's cwd.
( cd "$REPO" && . "$ROOT/lib/brief.sh" && brief_validate "$BRIEF" ) >/dev/null 2>&1
assert_status 0 $? "2. a brief filled in from the shipped template validates"
# and the unedited template does NOT -- so step 2 is a real step, not a
# formality a hub could skip by dispatching the template as-is
( . "$ROOT/lib/brief.sh" && brief_validate "$ROOT/policy/BRIEF-TEMPLATE.md" ) >/dev/null 2>&1
assert_status 2 $? "2. the unedited template does not validate, so it cannot be dispatched"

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
assert_eq "$(awk -F'\t' 'NR==1{print NF}' <<<"$ARGS")" "4" \
  "3. dispatch emits four tab-separated spawn fields"
SP_LANE="$(cut -f1 <<<"$ARGS")"; SP_MODEL="$(cut -f2 <<<"$ARGS")"
SP_CWD="$(cut -f3 <<<"$ARGS")";  SP_TASK="$(cut -f4 <<<"$ARGS")"
assert_eq "$SP_LANE" "auth" "3. the spawn args name the lane"
assert_eq "$SP_CWD" "$LANE_DIR" "3. the spawn cwd is the lane dir lane new printed"
assert_eq "$(printf '%s' "$SP_MODEL" | grep -cE '^claude-sdk/claude-(haiku|sonnet)-5-5$')" "1" \
  "3. the spawn model is a real tiered builder model"

TASK_BRIEF="$(sed -E 's/^Read (.*) and execute it\..*$/\1/' <<<"$SP_TASK")"
assert_eq "$(printf '%s' "$TASK_BRIEF" | cut -c1)" "/" \
  "3. the brief path in the task string is absolute"
# THE seam assertion: readable from the lane, which is where the builder runs.
assert_eq "$( (cd "$LANE_DIR" && [ -r "$TASK_BRIEF" ] && echo readable || echo unreadable) )" \
  "readable" "3. the brief is readable FROM THE LANE'S CWD (Critical 1a)"

# ===== step 4: a builder at the lane's cwd does what the brief tells it =====
# Everything below runs with cwd = the lane and knows ONLY the task string.
# It may not reach back into the repo or this kit by any other route: that
# restriction is the contract, and breaking it is what hid the defects.
BUILD_LOG="$FIX/builder.log"
(
  cd "$LANE_DIR" || exit 9
  set -u
  brief="$TASK_BRIEF"
  [ -r "$brief" ] || { echo "builder: cannot read brief" >&2; exit 1; }

  # the builder learns both paths from the brief it was pointed at
  report="$(sed -nE 's/^- Report:[[:space:]]*(.*)$/\1/p' "$brief" | head -1)"
  status="$(sed -nE 's/^- Status:[[:space:]]*(.*)$/\1/p' "$brief" | head -1)"
  [ -n "$report" ] && [ -n "$status" ] || { echo "builder: brief names no Report/Status" >&2; exit 2; }
  printf 'report=%s\nstatus=%s\n' "$report" "$status" > "$BUILD_LOG"

  # The task string no longer names lib/status.sh (Task 6 retires
  # status_write from the builder contract -- the real task now points the
  # builder at bin/verdict instead). board.sh still reads a status FILE
  # though, and migrating that is a later task's job, not this one's, so
  # this simulated builder keeps writing one by hand -- pointing straight at
  # the real lib/status.sh rather than parsing it out of a task string that
  # no longer carries it.
  lib="$ROOT/lib/status.sh"
  [ -r "$lib" ] || { echo "builder: cannot read $lib" >&2; exit 3; }

  mkdir -p "$(dirname "$report")" || exit 4
  printf '# auth lane report\n\nSeam surprises: none.\nMeasured: 43 of 43.\n' > "$report" || exit 5

  . "$lib" || exit 6
  status_write auth GREEN "43 of 43" "$report" "$SP_MODEL" work "$status" || exit 7
) 2>"$FIX/builder.err"
BUILDER_RC=$?
assert_status 0 "$BUILDER_RC" \
  "4. a builder at the lane's cwd completes the whole brief-to-status sequence"
assert_eq "$(sed -n 's/^report=//p' "$BUILD_LOG" 2>/dev/null)" "$REPORT_PATH" \
  "4. the builder read the absolute Report path out of its brief"
assert_eq "$(sed -n 's/^status=//p' "$BUILD_LOG" 2>/dev/null)" "$STATUS_PATH" \
  "4. the builder read the absolute Status path out of its brief"
assert_eq "$([ -f "$REPORT_PATH" ] && echo yes || echo no)" "yes" \
  "4. the report exists at the brief's Report path"
# Critical 1b: the status file is where the HUB's board looks, written from a
# cwd where ${PWD}/lanes would have resolved somewhere else entirely.
assert_eq "$([ -f "$STATUS_PATH" ] && echo yes || echo no)" "yes" \
  "4. the status file exists at the brief's Status path (Critical 1b)"
assert_eq "$STATUS_PATH" "$REPO/lanes/auth.status" \
  "4. ...which is the directory the hub's board reads (\$PWD/lanes at the repo root)"
assert_eq "$([ -e "$LANE_DIR/lanes/auth.status" ] && echo yes || echo no)" "no" \
  "4. and NOT inside the lane, where a cwd-derived path would have put it"

# ===== step 5: the board shows a NORMAL GREEN ROW, not MISMATCH =====
BOARD="$(cd "$REPO" && board --expect auth 2>&1)"
assert_eq "$([ -n "$BOARD" ] && echo nonempty || echo empty)" "nonempty" \
  "5. the board produced output at all"
assert_eq "$(grep -c '^auth[[:space:]]' <<<"$BOARD")" "1" \
  "5. the lane appears as one row keyed by its own name"
assert_eq "$(awk '$1=="auth"{print $2}' <<<"$BOARD")" "GREEN" \
  "5. that row's verdict column is GREEN"
# Critical 1c: a healthy lane used to produce MISMATCH -- the one row shape
# the spec names as the trust hazard was what SUCCESS looked like.
assert_eq "$(grep -c '^MISMATCH' <<<"$BOARD")" "0" \
  "5. a healthy lane produces NO MISMATCH row (Critical 1c)"
assert_eq "$(grep -cE '^(MISSING|MALFORMED)' <<<"$BOARD")" "0" \
  "5. and no MISSING or MALFORMED row either"
assert_eq "$(grep -cE ' 1 green,' <<<"$BOARD")" "1" \
  "5. the summary counts the lane as green"
assert_eq "$(grep -cE ' 0 mismatch$' <<<"$BOARD")" "1" \
  "5. the summary's mismatch count is zero"

# ===== step 6: the summary's total equals its category sum =====
SUMLINE="$(grep ' lanes: ' <<<"$BOARD")"
TOTAL="$(sed -E 's/^([0-9]+) lanes:.*/\1/' <<<"$SUMLINE")"
CATSUM="$(sed -E 's/^[0-9]+ lanes: //' <<<"$SUMLINE" | tr ',' '\n' | awk '{s+=$1} END{print s+0}')"
assert_eq "$([ -n "$TOTAL" ] && [ "$TOTAL" = "1" ] && echo one || echo "$TOTAL")" "one" \
  "6. the summary's total is 1 for this one-lane run (so the sum below is a real check)"
assert_eq "$CATSUM" "$TOTAL" \
  "6. the summary's category counts sum to exactly its stated total"

# ===== the MISMATCH discriminator: delete the report, re-read the board =====
# Without this, "no MISMATCH row" could be satisfied by a board that never
# produces one. The cross-check must work in BOTH directions, which is the
# half that carried no information before: bin/board tested the report path
# against the hub's cwd while the template prescribed a lane-relative one.
rm -f "$REPORT_PATH"
BOARD2="$(cd "$REPO" && board --expect auth 2>&1)"
assert_eq "$(grep -c '^MISMATCH auth' <<<"$BOARD2")" "1" \
  "7. deleting the report turns the same lane into MISMATCH"
assert_eq "$(grep -c "^MISMATCH auth $REPORT_PATH\$" <<<"$BOARD2")" "1" \
  "7. the MISMATCH row names the absolute report path it could not find"
assert_eq "$(grep -cE ' 1 mismatch$' <<<"$BOARD2")" "1" \
  "7. the summary's mismatch count rises to 1"
assert_eq "$(grep -cE ' 0 green,' <<<"$BOARD2")" "1" \
  "7. and the mismatched lane is no longer counted green"
SUMLINE2="$(grep ' lanes: ' <<<"$BOARD2")"
TOTAL2="$(sed -E 's/^([0-9]+) lanes:.*/\1/' <<<"$SUMLINE2")"
CATSUM2="$(sed -E 's/^[0-9]+ lanes: //' <<<"$SUMLINE2" | tr ',' '\n' | awk '{s+=$1} END{print s+0}')"
assert_eq "$CATSUM2" "$TOTAL2" \
  "7. totals and categories still reconcile on a MISMATCH row"

# ===== nothing above reached a real pi or claude =====
assert_eq "$([ -e "$CANARY" ] && cat "$CANARY" || echo none)" "none" \
  "8. the whole procedure ran offline -- no real pi or claude was invoked"

assert_summary
