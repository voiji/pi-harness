#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"
. "$ROOT/test/lib/sections.sh"
FIX="$(mktemp -d)"; trap 'pi_harness_rm_wrapdir; rm -rf "$FIX"' EXIT
. "$ROOT/lib/brief.sh"; . "$ROOT/lib/dispatch.sh"

assert_eq "$(dispatch_model_for_tier mechanical)" "claude-acct/auto/claude-haiku-5-5" "mechanical -> haiku"
assert_eq "$(dispatch_model_for_tier feature)"    "claude-acct/auto/claude-sonnet-5-5" "feature -> sonnet"
assert_eq "$(dispatch_model_for_tier deep)"       "claude-acct/auto/claude-opus-5-5" "deep -> opus"
# A model without a thinking level is half a routing decision: the child
# would reason at whatever its startup default is. Goes red when a lane tier
# loses its level, or all tiers collapse onto one level.
assert_eq "$(dispatch_thinking_for_tier mechanical)" "low"    "mechanical thinks low"
assert_eq "$(dispatch_thinking_for_tier feature)"    "medium" "feature thinks medium"
assert_eq "$(dispatch_thinking_for_tier deep)"       "high"   "deep thinks high"
# review and frontier are rows of the same table but NOT lane tiers: a
# brief cannot route a lane to them (frontier is Fable).
for t in review frontier; do
  dispatch_model_for_tier "$t" >/dev/null 2>&1
  assert_status 2 $? "table row '$t' is not a lane tier"
done
dispatch_thinking_for_tier tracer >/dev/null 2>&1
assert_status 2 $? "tracer has no thinking level either"
dispatch_model_for_tier tracer >/dev/null 2>&1
assert_status 2 $? "tracer does not get a builder -- the hub plans it itself"
dispatch_model_for_tier medium >/dev/null 2>&1
assert_status 2 $? "an unknown tier is refused, not defaulted"

# no tier may ever route a builder to the expensive models.
# Non-empty is asserted FIRST: grep -c over nothing yields 0, which is the
# same "0" the passing case prints -- so an empty/failed model would
# otherwise satisfy this check for free.
for t in mechanical feature; do
  model="$(dispatch_model_for_tier "$t")"
  assert_eq "$([ -n "$model" ] && echo yes || echo no)" "yes" \
    "tier $t returns a non-empty model"
  assert_eq "$(printf '%s' "$model" | grep -cE 'fable|opus')" "0" \
    "tier $t never routes a builder to fable/opus"
done
# ...and NO lane tier at all, deep included, reaches Fable. Read off the
# table itself so a new lane row is covered without editing this loop; the
# row count is asserted first so an unreadable table cannot pass on nothing.
LANE_MODELS="$(awk -F'\t' '!/^#/ && $4=="lane"{print $2}' "$ROOT/policy/spawn-tiers.tsv")"
assert_eq "$(printf '%s\n' "$LANE_MODELS" | grep -c .)" "3" "the table carries exactly three lane tiers"
assert_eq "$(printf '%s\n' "$LANE_MODELS" | grep -c fable)" "0" "no lane tier routes a builder to fable"

# The policy every session receives restates the table. Goes red when a row
# is re-routed in the table and the prose is left telling agents the old
# model/level pair (or the reverse).
ROWS=0
while IFS=$'\t' read -r t_tier t_model t_think t_lane t_when; do
  case "$t_tier" in '#'*|'') continue ;; esac
  ROWS=$((ROWS+1))
  assert_eq "$(grep -cF "| \`$t_model\` | \`$t_think\` |" "$ROOT/policy/APPEND_SYSTEM.md")" "1" \
    "APPEND_SYSTEM.md restates table row '$t_tier' ($t_model, $t_think) exactly once"
done < "$ROOT/policy/spawn-tiers.tsv"
assert_eq "$ROWS" "5" "the routing table has five rows (so the loop above ran)"

# the auditor is never the cheapest model. Each property is asserted
# separately and all require non-emptiness: a function returning '' would
# otherwise make "not haiku" pass trivially (empty is not haiku)
# and "deterministic" pass trivially (empty equals empty).
dispatch_test_is_known_model() { # <value> -> 0 if one of the two known models
  local v="${1-}" k
  for k in claude-acct/auto/claude-haiku-5-5 claude-acct/auto/claude-sonnet-5-5 claude-acct/auto/claude-opus-5-5; do
    [ "$v" = "$k" ] && return 0
  done
  return 1
}
for m in claude-acct/auto/claude-haiku-5-5 claude-acct/auto/claude-sonnet-5-5 claude-acct/auto/claude-opus-5-5; do
  first="$(dispatch_audit_model "$m")"
  second="$(dispatch_audit_model "$m")"

  assert_eq "$([ -n "$first" ] && echo yes || echo no)" "yes" \
    "the auditor's model for $m is non-empty"

  [ -n "$first" ] && [ "$first" = "$second" ]
  assert_status 0 $? "audit model is deterministic for $m"

  [ -n "$first" ] && [ "$first" != "claude-acct/auto/claude-haiku-5-5" ]
  assert_status 0 $? "the auditor's model is never the cheapest one ($m)"

  dispatch_test_is_known_model "$first"
  assert_status 0 $? "the auditor's model is one of the known models ($m)"
done

brief="$FIX/auth.brief.md"
cat > "$brief" <<EOF
# Lane: auth
- Objective: Replace the cookie parser.
- Tier: feature
- Files in scope: src/auth/cookie.ts
- Verify: bun lint:types
- Report: $FIX/docs/lanes/2026-11-18-auth-report.md
- Issue: auth-1
- Account: work
- Authorized: none
- Done means: counts with denominators.
- Do not run: the global gate
EOF
ISSUE="auth-1"
ARGS="$(dispatch_spawn_args "$brief" "$FIX/proj-auth" "$ISSUE")"
# Shape of the line is asserted BEFORE any individual field: cut on an
# empty or multi-line string yields empty/garbage for every -f, so any
# per-field comparison against empty would otherwise pass by accident.
assert_eq "$([ -n "$ARGS" ] && echo yes || echo no)" "yes" \
  "spawn args line is non-empty"
assert_eq "$(awk 'END{print NR}' <<<"$ARGS")" "1" \
  "spawn args is exactly one line"
assert_eq "$(awk -F'\t' 'NR==1{print NF}' <<<"$ARGS")" "5" \
  "spawn args line has exactly five tab-separated fields"
assert_eq "$(cut -f1 <<<"$ARGS")" "auth" "spawn args carry the lane name"
assert_eq "$(cut -f2 <<<"$ARGS")" "claude-acct/auto/claude-sonnet-5-5" "spawn args carry the tiered model"
assert_eq "$(cut -f3 <<<"$ARGS")" "medium" "spawn args carry the tier's thinking level"
assert_eq "$(cut -f4 <<<"$ARGS")" "$FIX/proj-auth" "spawn args carry the lane cwd"
assert_eq "$(cut -f5 <<<"$ARGS" | grep -c 'auth.brief.md')" "1" \
  "the task points the builder at its brief rather than inlining it"

# --- Critical 1a: the brief path in the task string must be ABSOLUTE ---
# Measured before this fix: the path was interpolated verbatim, docs/HUB.md
# prescribed the relative `lanes/<name>.brief.md`, and the builder's cwd is
# the sibling lane worktree -- so "brief readable from the lane" was NO.
TASK="$(cut -f5 <<<"$ARGS")"
BRIEF_IN_TASK="$(sed -E 's/^Read (.*) and execute it\..*$/\1/' <<<"$TASK")"
assert_eq "$([ -n "$BRIEF_IN_TASK" ] && [ "$BRIEF_IN_TASK" != "$TASK" ] && echo yes || echo no)" "yes" \
  "the brief path can be extracted from the task string (the Read <path> shape holds)"
assert_eq "$(printf '%s' "$BRIEF_IN_TASK" | cut -c1)" "/" \
  "the brief path in the task string is absolute (starts with /)"

# The real property, not a proxy for it: a builder standing somewhere ELSE
# can read the file the task names. A relative path satisfies "non-empty"
# and even "contains auth.brief.md"; only this fails for it.
OTHERCWD="$FIX/elsewhere"; mkdir -p "$OTHERCWD"
assert_eq "$( (cd "$OTHERCWD" && [ -r "$BRIEF_IN_TASK" ] && echo readable || echo unreadable) )" "readable" \
  "a builder with cwd set elsewhere can read the brief the task names"
assert_eq "$( (cd "$OTHERCWD" && grep -c '^- Tier: feature' "$BRIEF_IN_TASK" 2>/dev/null || echo 0) )" "1" \
  "and reads the RIGHT file from there, not merely some readable path"

# A RELATIVE brief argument must still yield an absolute path in the task:
# the hub typing `lanes/auth.brief.md` is exactly how this shipped broken.
REL_ARGS="$( cd "$FIX" && dispatch_spawn_args "auth.brief.md" "$FIX/proj-auth" "$ISSUE" )"
REL_TASK_PATH="$(cut -f5 <<<"$REL_ARGS" | sed -E 's/^Read (.*) and execute it\..*$/\1/')"
assert_eq "$(printf '%s' "$REL_TASK_PATH" | cut -c1)" "/" \
  "a RELATIVE brief argument is resolved to absolute before interpolation"
assert_eq "$( (cd "$OTHERCWD" && [ -r "$REL_TASK_PATH" ] && echo readable || echo unreadable) )" "readable" \
  "the resolved path from a relative argument is readable from another cwd"

# --- Critical 4 (superseded): the task must tell the builder where
# bin/verdict lives, not status_write. status_write is retired by this task
# (lib/status.sh itself is retired in Task 9) -- the builder closes its
# step through bin/verdict instead, by ABSOLUTE path for the same reason: the
# lane worktree holds no copy of this kit and spawn has no env argument.
VERDICTPATH="$(sed -E 's|^.*When done run: ([^ ]*bin/verdict).*$|\1|' <<<"$TASK")"
assert_eq "$([ "$VERDICTPATH" != "$TASK" ] && echo yes || echo no)" "yes" \
  "the task names bin/verdict so the builder knows how to close its step"
assert_eq "$(printf '%s' "$VERDICTPATH" | cut -c1)" "/" \
  "the bin/verdict path in the task is absolute"
assert_eq "$( (cd "$OTHERCWD" && [ -x "$VERDICTPATH" ] && echo executable || echo missing) )" "executable" \
  "a builder elsewhere can execute the verdict command the task names"
assert_eq "$(grep -c 'bin/verdict' <<<"$TASK")" "1" \
  "the task names bin/verdict by name, so the builder cannot invent its own close mechanism"
assert_eq "$(grep -c 'status_write' <<<"$TASK")" "0" \
  "the task no longer names status_write"

# --- the deep tier: Opus, and only with a written reason ---
# "No builder on Opus without an explicit note in the brief" was a spec rule
# with no code behind it. Goes red when a deep brief dispatches without the
# note, or with the template's placeholder still standing in for one.
sed 's/^- Tier: feature$/- Tier: deep/' "$brief" > "$FIX/deep.brief.md"
dispatch_spawn_args "$FIX/deep.brief.md" "$FIX/proj-auth" "$ISSUE" >/dev/null 2>&1
assert_status 2 $? "a deep brief with no Tier reason produces no spawn args"
printf '%s\n' '- Tier reason: <only for deep>' >> "$FIX/deep.brief.md"
dispatch_spawn_args "$FIX/deep.brief.md" "$FIX/proj-auth" "$ISSUE" >/dev/null 2>&1
assert_status 2 $? "a deep brief whose Tier reason is still a placeholder produces no spawn args"
sed -i.bak 's/^- Tier reason:.*/- Tier reason: failed twice on feature; the parser and the session store change together/' "$FIX/deep.brief.md"
DEEP_ARGS="$(dispatch_spawn_args "$FIX/deep.brief.md" "$FIX/proj-auth" "$ISSUE")"
assert_eq "$(cut -f2,3 <<<"$DEEP_ARGS" | tr '\t' ' ')" "claude-acct/auto/claude-opus-5-5 high" \
  "a deep brief WITH a reason dispatches on opus at high"

# --- the override: the planner may out-vote the table, with a reason ---
# Goes red when Model/Thinking in a brief are ignored, when half an override
# or a reasonless one dispatches, or when an override escapes the provider,
# the level list, or the tracer refusal.
assert_eq "$(dispatch_route "$brief" | tr '\t' ' ')" "claude-acct/auto/claude-sonnet-5-5 medium tier:feature" \
  "a brief with no override routes by its tier, and says so"
ov="$FIX/ov.brief.md"
{ cat "$brief"; printf '%s\n' '- Model: claude-acct/auto/claude-haiku-5-5' '- Thinking: medium'; } > "$ov"
dispatch_route "$ov" >/dev/null 2>&1
assert_status 2 $? "an override with no Model reason is refused"
printf '%s\n' '- Model reason: <why>' >> "$ov"
dispatch_route "$ov" >/dev/null 2>&1
assert_status 2 $? "an override whose Model reason is still a placeholder is refused"
sed -i.bak 's/^- Model reason:.*/- Model reason: one-file rename, but needs care with the regex/' "$ov"
assert_eq "$(dispatch_route "$ov" | tr '\t' ' ')" "claude-acct/auto/claude-haiku-5-5 medium override:feature" \
  "a reasoned override wins over the tier and records the tier it replaced"
assert_eq "$(dispatch_spawn_args "$ov" "$FIX/proj-auth" "$ISSUE" | cut -f2,3 | tr '\t' ' ')" \
  "claude-acct/auto/claude-haiku-5-5 medium" "spawn args carry the override, not the tier's row"
for bad in 's/^- Thinking:.*//' 's/^- Model:.*//' 's|^- Model:.*|- Model: google/gemini-4-argon|' \
           's/^- Thinking:.*/- Thinking: ultra/' 's/^- Tier:.*/- Tier: tracer/'; do
  sed "$bad" "$ov" > "$FIX/ovbad.brief.md"
  dispatch_spawn_args "$FIX/ovbad.brief.md" "$FIX/proj-auth" "$ISSUE" >/dev/null 2>&1
  assert_status 2 $? "a broken override ($bad) produces no spawn args"
done
{ cat "$brief"; grep -E '^- (Model|Thinking|Model reason):' "$ROOT/policy/BRIEF-TEMPLATE.md"; } > "$FIX/tpl.brief.md"
assert_eq "$(dispatch_route "$FIX/tpl.brief.md" | cut -f3)" "tier:feature" \
  "the template's unfilled override lines route by tier, not as a broken override"
# One fact, two files: the guard and dispatch must accept the same levels.
assert_eq "$DISPATCH_LEVELS" \
  "$(sed -nE 's/^export const LEVELS = \[(.*)\];$/\1/p' "$ROOT/extensions/spawn-guard.ts" | tr -d '",')" \
  "dispatch accepts exactly the thinking levels the spawn guard does"

# an invalid brief never produces spawn args
sed '/^- Verify:/d' "$brief" > "$FIX/bad.brief.md"
dispatch_spawn_args "$FIX/bad.brief.md" "$FIX/proj-auth" "$ISSUE" >/dev/null 2>&1
assert_status 2 $? "an incomplete brief produces no spawn args"

# an empty issue id is refused even when the brief itself is fine
dispatch_spawn_args "$brief" "$FIX/proj-auth" "" >/dev/null 2>&1
assert_status 2 $? "dispatch_spawn_args refuses an empty issue id"

# ===== the hub claims BEFORE it spawns =====
# Filtering `bd ready` is not enough to stop double-dispatch. If the BUILDER
# claims, then pi startup + claude startup + reading the brief sit between
# the spawn and the claim -- tens of seconds in which the hub keeps polling
# and re-dispatching the same step. Fact 23 is what makes claiming on a
# builder's behalf possible: ownership is by assignee, not by claimant, so
# the hub can claim --assignee <lane> and the lane can still act on it.
. "$ROOT/lib/beads.sh"
#
# From here the file is three INDEPENDENT sections, run concurrently (see
# test/lib/sections.sh) because the bd round-trips in them are the whole cost
# of this suite and they share nothing but the pure helpers above:
#   claim   -- the hub claims before it spawns, rounds, the cap (rig $DRIG)
#   gate    -- the gate, end to end (its OWN rig, also initialised with
#              `bd init`; before the split it poured into the claim section's
#              rig, but every assertion in it names the ids it poured itself)
#   closed  -- bin/lanes fails closed against an unreachable database
#   tester  -- a verify step dispatched to a second actor (its own rig)
# The three rigs are initialised concurrently (bd init is ~5 s each), up front.
sect_init
DRIG="$FIX/drig"; mkdir -p "$DRIG"
GRIG="$FIX/grig"; mkdir -p "$GRIG"
TRIG="$FIX/trig"; mkdir -p "$TRIG"
dispatch_test_rig() { # <dir>
  ( cd "$1" && git init -q . && git config user.email d@e.com && git config user.name d \
      && bd init --prefix drig >/dev/null 2>&1 )
}
dispatch_test_rig "$DRIG" & dispatch_test_rig "$GRIG" & dispatch_test_rig "$TRIG" &
wait
( sect_open
export PI_HARNESS_BEADS_DIR="$DRIG"
# No sidecar in this suite: bin/heartbeat is Task 7 and its own suite covers
# it. PI_HARNESS_SKIP_HEARTBEAT keeps this file testing the claim alone.
export PI_HARNESS_SKIP_HEARTBEAT=1

DI="$(beads_hub q "dispatch me")"
D_BRIEF="$FIX/d.brief.md"
cat > "$D_BRIEF" <<EOF
- Objective: make the thing true
- Tier: mechanical
- Files in scope: src/a.ts
- Verify: bun test
- Report: $FIX/d-report.md
- Issue: $DI
- Account: work
- Authorized: none
- Done means: tests pass
- Do not run: the global gate
EOF

OUT="$(PI_HARNESS_BEADS_DIR="$DRIG" PI_HARNESS_SKIP_HEARTBEAT=1 \
       bash "$ROOT/bin/dispatch" "$D_BRIEF" "$FIX" "$DI" 2>&1)"; D_RC=$?
assert_status 0 "$D_RC" "dispatch exits 0 on a valid brief with a live issue"
assert_eq "$(beads_issue_status "$DI")" "in_progress" \
  "dispatch CLAIMED the step before printing spawn args"
assert_eq "$(beads_hub show "$DI" --json 2>/dev/null | python3 -c '
import json,sys
d=json.load(sys.stdin); r=d[0] if isinstance(d,list) else d
print(r.get("assignee",""))')" "d" \
  "the step is assigned to the lane, not to the hub"
assert_eq "$(beads_round "$DI")" "1" "dispatch stamped round=1"
# Goes red when the route stops being recorded next to the verdict.
assert_eq "$(beads_hub show "$DI" --json 2>/dev/null | python3 -c '
import json,sys
d=json.load(sys.stdin); r=d[0] if isinstance(d,list) else d
print(sum(1 for l in (r.get("notes") or "").splitlines() if l == "DISPATCH round=1 model=claude-acct/auto/claude-haiku-5-5 thinking=low via=tier:mechanical"))')" "1" \
  "dispatch noted the round's route on the issue"
assert_eq "$(beads_red_notes "$DI")" "0" "the route note is not counted as a RED"

# The task string is a POINTER plus the two things a builder cannot derive:
# which issue is its, and which kit commands reach the tracker. spawn has no
# env argument, so both have to arrive as text. The actor rides on each kit
# command (bin/record d, bin/verdict d), never on a hand-typed bd -C.
assert_eq "$(printf '%s' "$OUT" | grep -c "$DI")" "1" \
  "the task names the builder's issue"
assert_eq "$(printf '%s' "$OUT" | grep -c -- "/bin/record d remember")" "1" \
  "the task carries the lane's own actor on bin/record, so the builder is not the hub"
assert_eq "$(printf '%s' "$OUT" | grep -c -- "/bin/verdict d $DI")" "1" \
  "...and on bin/verdict"
assert_eq "$(printf '%s' "$OUT" | grep -c 'bin/verdict')" "1" \
  "the task tells the builder to end through bin/verdict"
assert_eq "$(printf '%s' "$OUT" | grep -c 'status_write')" "0" \
  "the task no longer mentions status_write (lib/status.sh is gone)"
assert_eq "$(printf '%s' "$OUT" | grep -c 'heartbeat')" "0" \
  "the task does NOT ask the builder to heartbeat (the kit owns the lease)"

# --- a second dispatch of the same step is refused ---
# Goes red when: dispatch stops checking, and the hub can spawn two builders
# onto one step -- the double-dispatch this whole design exists to prevent.
OUT2="$(PI_HARNESS_BEADS_DIR="$DRIG" PI_HARNESS_SKIP_HEARTBEAT=1 \
        bash "$ROOT/bin/dispatch" "$D_BRIEF" "$FIX" "$DI" 2>&1)"; D_RC2=$?
assert_status 2 "$D_RC2" "dispatch REFUSES a step that is already claimed"
assert_eq "$(printf '%s' "$OUT2" | grep -c 'mechanical\|claude-acct')" "0" \
  "a refused dispatch prints no spawn args at all"
assert_eq "$(printf '%s' "$OUT2" | grep -c 'not open')" "1" \
  "the refusal names WHY: the step is not open (not merely that some claim command failed)"

# --- the ORDER property: a claim that FAILS must leave no spawn args printed ---
# The two checks above show the step ends up claimed and a re-dispatch is
# refused, but neither can show the claim runs BEFORE the print rather than
# after: from outside the process, "in_progress" reads the same either way.
# So make the claim command itself fail on an otherwise-healthy OPEN step --
# a PATH-first `bd` that fails only the claiming `update`, passing everything
# else straight through to the real binary -- and check that the FAILURE is
# what the hub sees, never spawn args printed on top of it.
REALBD="$(command -v bd)"
ORDBIN="$FIX/ordbin"; mkdir -p "$ORDBIN"
cat > "$ORDBIN/bd" <<EOF
#!/usr/bin/env bash
case "\$*" in
  *'update '*'--status in_progress'*) exit 1 ;;
  *) exec "$REALBD" "\$@" ;;
esac
EOF
chmod +x "$ORDBIN/bd"

OI="$(beads_hub q "order check")"
ORD_OUT="$(PATH="$ORDBIN:$PATH" PI_HARNESS_BEADS_DIR="$DRIG" PI_HARNESS_SKIP_HEARTBEAT=1 \
  bash "$ROOT/bin/dispatch" "$D_BRIEF" "$FIX" "$OI" 2>&1)"; ORD_RC=$?
assert_status 2 "$ORD_RC" "dispatch exits 2 when the claim command itself fails on an open step"
assert_eq "$(printf '%s' "$ORD_OUT" | grep -c 'mechanical\|claude-acct')" "0" \
  "a failed claim prints NO spawn args -- the claim runs BEFORE the print, not after"
assert_eq "$(beads_issue_status "$OI")" "open" \
  "a failed claim leaves the step open, not phantom-claimed"

# --- round increments across re-dispatch after RED ---
beads_as d unclaim "$DI" >/dev/null 2>&1
PI_HARNESS_BEADS_DIR="$DRIG" PI_HARNESS_SKIP_HEARTBEAT=1 \
  bash "$ROOT/bin/dispatch" "$D_BRIEF" "$FIX" "$DI" >/dev/null 2>&1
assert_eq "$(beads_round "$DI")" "2" "re-dispatch after RED stamps round=2"

# --- a missing or closed issue is refused ---
assert_status 2 "$(PI_HARNESS_BEADS_DIR="$DRIG" PI_HARNESS_SKIP_HEARTBEAT=1 \
  bash "$ROOT/bin/dispatch" "$D_BRIEF" "$FIX" "drig-nosuch" >/dev/null 2>&1; echo $?)" \
  "dispatch refuses an issue that does not exist"

# ===== Ruling 19: tampering the STORED round cannot lower the EFFECTIVE one =====
# `bd update --set-metadata` carries no ownership check at all, so any actor
# -- including the capped assignee itself -- can stamp its own round back to
# 0 and dodge the cap forever. The round dispatch stamps must be derived from
# max(stored round, count of RED notes already on the issue) + 1, so a stored
# round tampered down cannot pull the EFFECTIVE round below the note count --
# tampering can only push it UP (parking sooner), never down (looping
# forever).
TR="$(beads_hub q "tamper round")"
beads_hub note "$TR" "RED 1 of 9" >/dev/null
beads_hub note "$TR" "RED 2 of 9" >/dev/null
beads_hub note "$TR" "RED 3 of 9" >/dev/null
# Stamp a round ABOVE 0 first, so the tamper below is a real LOWERING, not
# merely "set a fresh issue's already-0 round to 0" -- the latter would
# pass whether or not the tamper write actually took effect, which is
# exactly the pass-on-absence shape this task warns about.
beads_hub update "$TR" --set-metadata "round=3" >/dev/null
assert_eq "$(beads_round "$TR")" "3" "the round can be stamped to 3 before any tamper"
beads_hub update "$TR" --set-metadata "round=0" >/dev/null
# The tamper is asserted to have actually landed FIRST: otherwise a tamper
# that silently didn't take would make "stamped 4" pass for a reason this
# test never exercised.
assert_eq "$(beads_round "$TR")" "0" \
  "the stored round really was tampered DOWN from 3 to 0 before dispatch ever runs"
PI_HARNESS_BEADS_DIR="$DRIG" PI_HARNESS_SKIP_HEARTBEAT=1 \
  bash "$ROOT/bin/dispatch" "$D_BRIEF" "$FIX" "$TR" >/dev/null 2>&1
assert_eq "$(beads_round "$TR")" "4" \
  "a stored round tampered to 0 cannot escape 3 RED notes: effective round is max(0,3)+1=4"

# ===== a brief that fails AFTER brief_validate leaves no phantom claim =====
# brief_validate never calls brief_tier, so a brief with an unknown or
# non-delegated tier (e.g. "tracer") passes it clean and only fails later,
# inside dispatch_spawn_args (brief_tier / dispatch_model_for_tier). If the
# claim happened before that failure was resolved, the step would be left
# in_progress with an assignee and no builder coming -- the exact "claimed
# step with no lease" signature this task's own comments name as the worst
# outcome of a claim/spawn split. ARGS is computed before the claim for
# exactly this reason.
TI="$(beads_hub q "tier failure after validate")"
TRACER_BRIEF="$FIX/tracer.brief.md"
sed 's/^- Tier: mechanical$/- Tier: tracer/' "$D_BRIEF" > "$TRACER_BRIEF"
PI_HARNESS_BEADS_DIR="$DRIG" PI_HARNESS_SKIP_HEARTBEAT=1 \
  bash "$ROOT/bin/dispatch" "$TRACER_BRIEF" "$FIX" "$TI" >/dev/null 2>&1
TRACER_RC=$?
assert_status 2 "$TRACER_RC" "dispatch refuses a brief whose tier fails after brief_validate"
assert_eq "$(beads_issue_status "$TI")" "open" \
  "a brief that fails after validate leaves NO phantom claim (the step is still open)"

# ===== an Authorized: token outside the closed set: no spawn args, no claim =====
# Goes red when: brief_validate stops checking Authorized, or bin/dispatch
# claims before it validates.
AI_="$(beads_hub q "authorized token refused")"
AUTH_BRIEF="$FIX/auth-bad.brief.md"
sed 's/^- Authorized: none$/- Authorized: push, deploy/' "$D_BRIEF" > "$AUTH_BRIEF"
AUTH_OUT="$(PI_HARNESS_BEADS_DIR="$DRIG" PI_HARNESS_SKIP_HEARTBEAT=1 \
  bash "$ROOT/bin/dispatch" "$AUTH_BRIEF" "$FIX" "$AI_" 2>/dev/null)"; AUTH_RC=$?
assert_status 2 "$AUTH_RC" "dispatch refuses a brief whose Authorized names a token outside the set"
assert_eq "$AUTH_OUT" "" "a refused Authorized prints no spawn args"
assert_eq "$(beads_issue_status "$AI_")" "open" \
  "a refused Authorized leaves NO claim (the step is still open)"

# ===== the round-CAP boundary, through the REAL bin/dispatch =====
# Off-by-one here breaks in opposite, equally bad directions: one side of
# the boundary loops a lane past the cap forever, the other parks it a
# round early. Both sides are bound through the derivation
# (max(stored, RED-note-count)+1) rather than the stored field directly --
# the RED-note count is the input tampering cannot lower, so it is the one
# worth exercising here. Both issues below are FRESH (stored round absent,
# reads as 0), so the RED-note count alone decides the effective round.
#
# Case 1: exactly AT the cap (BEADS_ROUND_CAP=5) must still dispatch.
# 4 RED notes -> max(0,4)+1 = 5 = CAP.
CAPOK="$(beads_hub q "cap boundary: at the cap")"
for i in 1 2 3 4; do beads_hub note "$CAPOK" "RED $i of 9" >/dev/null; done
CAPOK_OUT="$(PI_HARNESS_BEADS_DIR="$DRIG" PI_HARNESS_SKIP_HEARTBEAT=1 \
  bash "$ROOT/bin/dispatch" "$D_BRIEF" "$FIX" "$CAPOK" 2>&1)"; CAPOK_RC=$?
assert_status 0 "$CAPOK_RC" \
  "a step whose derived round lands AT the cap (4 RED notes -> round 5) still dispatches"
assert_eq "$(printf '%s' "$CAPOK_OUT" | grep -c 'mechanical\|claude-acct')" "1" \
  "...and prints real spawn args, not a refusal"
assert_eq "$(beads_issue_status "$CAPOK")" "in_progress" \
  "...and the step really is claimed"
assert_eq "$(beads_round "$CAPOK")" "5" "...stamped at exactly the cap (round=5)"

# Case 2: one ROUND past the cap must be refused, not merely re-dispatched
# with a warning. 5 RED notes -> max(0,5)+1 = 6 > CAP.
CAPOVER="$(beads_hub q "cap boundary: one past the cap")"
for i in 1 2 3 4 5; do beads_hub note "$CAPOVER" "RED $i of 9" >/dev/null; done
CAPOVER_OUT="$(PI_HARNESS_BEADS_DIR="$DRIG" PI_HARNESS_SKIP_HEARTBEAT=1 \
  bash "$ROOT/bin/dispatch" "$D_BRIEF" "$FIX" "$CAPOVER" 2>&1)"; CAPOVER_RC=$?
assert_status 2 "$CAPOVER_RC" \
  "a step one ROUND past the cap (5 RED notes -> round 6) is REFUSED, not dispatched"
assert_eq "$(printf '%s' "$CAPOVER_OUT" | grep -c 'mechanical\|claude-acct')" "0" \
  "...prints no spawn args"
assert_eq "$(beads_issue_status "$CAPOVER")" "open" \
  "...and the step is left UNCLAIMED, not phantom-claimed"
assert_eq "$(printf '%s' "$CAPOVER_OUT" | grep -c 'round 6 of 5')" "1" \
  "...the park message names the cap (6 of 5) on stderr"

# ===== the routing record, end to end: dispatch -> verdict -> tally =====
# An overridden lane goes RED once, then GREEN. Goes red when a route is not
# noted, a round is scored against the wrong verdict, or the tally is lost.
RT="$(beads_hub q "route me")"
RT_BRIEF="$FIX/rt.brief.md"
{ sed "s/^- Issue:.*/- Issue: $RT/" "$D_BRIEF"
  printf '%s\n' '- Model: claude-acct/auto/route-probe' '- Thinking: minimal' '- Model reason: probing the record'
} > "$RT_BRIEF"
for v in RED GREEN; do
  bash "$ROOT/bin/dispatch" "$RT_BRIEF" "$FIX" "$RT" >/dev/null 2>&1
  bash "$ROOT/bin/verdict" rt "$RT" "$v" "1 of 2" >/dev/null 2>&1
done
assert_eq "$(bash "$ROOT/bin/lanes" routes | grep -F 'route-probe')" \
  "$(printf 'override:mechanical\tclaude-acct/auto/route-probe\tminimal\t1\t1\t0\t0')" \
  "lanes routes scores the override: one round GREEN, one RED, none pending"
assert_eq "$(bash "$ROOT/bin/lanes" routes | awk -F'\t' '$1=="tier:mechanical" && $4+$5+$6+$7>0' | grep -c .)" "1" \
  "...and the table-routed dispatches above are tallied on their own row"

unset PI_HARNESS_BEADS_DIR PI_HARNESS_SKIP_HEARTBEAT
sect_close claim ) > "$SECT_DIR/claim.out" 2>&1 &

# ===== the gate, end to end =====
# Spec section 5. Sub-project 2 shipped this gate NOT implemented, with
# docs/HUB.md saying GREEN was self-certified. These assertions are the
# difference. Nothing below invokes bin/dispatch, so PI_HARNESS_SKIP_HEARTBEAT
# stays unset from the line above without risking a real sidecar.
( sect_open
DRIG="$GRIG"
export PI_HARNESS_BEADS_DIR="$DRIG"
mkdir -p "$DRIG/.beads/formulas"
cp "$ROOT/.beads/formulas/lane.formula.toml" "$DRIG/.beads/formulas/"

POUR="$(beads_hub mol pour lane --var lane=gated --json 2>/dev/null)"
G_ROOT="$(printf '%s' "$POUR" | python3 -c 'import json,sys;print(json.load(sys.stdin)["new_epic_id"])')"
G_MAP() { printf '%s' "$POUR" | python3 -c "import json,sys;print(json.load(sys.stdin)['id_mapping'].get('$1',''))"; }
G_BUILD="$(G_MAP lane.build)"; G_VERIFY="$(G_MAP lane.verify)"
G_AUDIT="$(G_MAP lane.audit)"; G_GATE="$(G_MAP lane.gate-audit)"

# Goes red when: pour stops yielding an addressable gate bead -- at which
# point the hub would have to find it by matching titles, which is fragile.
assert_eq "$([ -n "$G_GATE" ] && echo addressable || echo missing)" "addressable" \
  "pour --json exposes the gate bead as lane.gate-audit (fact 28)"

# --- the gate BLOCKS, and that refusal is mechanical ---
# Goes red when: the audit step stops being blocked by the gate -- i.e. the
# gate becomes advisory. Fact 8 is what gives it teeth: closing a blocked
# issue is refused, so a builder cannot self-certify past it.
beads_hub update "$G_BUILD" --status in_progress --assignee gated >/dev/null
PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/verdict" gated "$G_BUILD" GREEN "10 of 10" >/dev/null 2>&1
beads_hub update "$G_VERIFY" --status in_progress --assignee gated >/dev/null
PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/verdict" gated "$G_VERIFY" GREEN "38 of 38" >/dev/null 2>&1
assert_eq "$(beads_issue_status "$G_VERIFY")" "closed" "build and verify close in dependency order"

beads_hub close "$G_AUDIT" >/dev/null 2>&1
assert_eq "$(beads_issue_status "$G_AUDIT")" "open" \
  "the audit step CANNOT be closed while the gate is open (fact 8)"

# Goes red when: bin/lanes gated fails or doesn't exist and nobody notices,
# because a nonexistent board also greps to a count of 0 -- an absence-pass
# for exactly this assertion, caught in review. Capture the command's own
# exit status FIRST, so the "0" below is a measured zero, not an absent one.
GATED_BEFORE_OUT="$(PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/lanes" gated)"; GATED_BEFORE_RC=$?
assert_status 0 "$GATED_BEFORE_RC" "bin/lanes gated answers while the gate is open (so the zero below is measured)"
GATED_BEFORE="$(printf '%s' "$GATED_BEFORE_OUT" | grep -c "$G_ROOT")"
assert_eq "$GATED_BEFORE" "0" \
  "with the gate open, the lane is NOT gate-ready"

# --- RULING 17: the hub assigns the gate to the auditor BEFORE the audit is
# dispatched. This is the MECHANICAL layer: once the gate carries an
# assignee, bd's own ownership check -- not this script, not a prompt -- is
# what refuses a close by anyone else. Without this step the gate bead pour
# created is UNASSIGNED, and bd's ownership check does nothing for an
# unassigned issue (measured: any actor can close one, rc=0) -- auditor
# independence would then rest entirely on everyone going through
# `bin/lanes audit` politely.
PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/lanes" audit-assign "$G_GATE" auditor >/dev/null 2>&1
assert_status 0 $? "hub assigns the gate to the auditor before dispatch (mechanical layer)"
assert_eq "$(beads_hub show "$G_GATE" --json 2>/dev/null | python3 -c '
import json,sys
d=json.load(sys.stdin); r=d[0] if isinstance(d,list) else d
print(r.get("assignee",""))')" "auditor" \
  "the gate now carries the auditor as its bd assignee"

# Goes red when: audit-assign's own CLI surface grows an actor argument. It
# does not have one -- a 3rd positional arg is a usage error -- but that by
# itself does NOT stop a caller with raw `bd` access from assigning the
# gate directly; see the reassignment check right below, which is the real
# measurement for that.
PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/lanes" audit-assign "$G_GATE" auditor auditor >/dev/null 2>&1
assert_status 2 $? "audit-assign's own CLI takes exactly <gate> <auditor> -- no actor parameter on THIS command"

# Goes red when: audit-assign merely ASSIGNS rather than CLAIMS the gate.
# `bd assign --help` refuses to overwrite only another actor's LIVE
# in_progress claim -- an assigned-but-still-open gate can be reassigned by
# anyone (measured separately: rc=0). This is the actual mechanical guard:
# the builder, with nothing but raw `bd`, tries to steal the gate back for
# itself and is refused because audit-assign put it in_progress, not merely
# assigned it.
bd -C "$DRIG" --actor gated assign "$G_GATE" gated >/dev/null 2>&1
assert_status 1 $? "the builder cannot reassign the gate to itself once audit-assign has CLAIMED it (not merely assigned it)"
assert_eq "$(beads_hub show "$G_GATE" --json 2>/dev/null | python3 -c '
import json,sys
d=json.load(sys.stdin); r=d[0] if isinstance(d,list) else d
print(r.get("assignee",""))')" "auditor" \
  "...and the gate still carries auditor as its assignee, unchanged by the attempt"

# --- an independent auditor closes the gate ---
# Goes red when: the auditor is allowed to be the builder. A model auditing
# its own work is the main way a green goes unearned. This is the ADVISORY
# second layer (bin/lanes audit's own builder lookup) catching it BEFORE any
# bd call is made.
AUD_SAME="$(PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/lanes" audit "$G_GATE" gated "APPROVED" "38 of 38" 2>&1)"; AUD_RC=$?
assert_status 2 "$AUD_RC" "bin/lanes audit REFUSES an auditor that is the lane's own builder (advisory layer)"
assert_eq "$(beads_issue_status "$G_GATE")" "in_progress" "...and the gate is UNCLOSED, still claimed by the auditor (in_progress, not open, since audit-assign claims rather than merely assigns)"

# --- MECHANICAL layer alone, independent of the advisory check: an
# unrelated THIRD actor -- not the builder, so the advisory check above
# would wave it through -- is still refused, because the gate is already
# assigned to the auditor and bd's own ownership check is what blocks it.
# The exact exit code is bd's own and not pinned here (brittle against a bd
# upgrade); the refusal TEXT and the unchanged status are what's asserted.
AUD_THIRD="$(PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/lanes" audit "$G_GATE" randomlane "APPROVED" "38 of 38" 2>&1)"; AUD_THIRD_RC=$?
assert_eq "$([ "$AUD_THIRD_RC" -ne 0 ] && echo refused || echo allowed)" "refused" \
  "bin/lanes audit REFUSES an unrelated third actor once the gate is assigned (mechanical layer, bd's own ownership check)"
assert_eq "$(printf '%s' "$AUD_THIRD" | grep -c 'assignee is "auditor"')" "1" \
  "...and the refusal is bd's own ownership error naming the real assignee, not a guess"
assert_eq "$(beads_issue_status "$G_GATE")" "in_progress" "...and the gate is UNCLOSED, still claimed by the auditor (in_progress, not open, since audit-assign claims rather than merely assigns)"

PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/lanes" audit "$G_GATE" auditor "APPROVED" "38 of 38" >/dev/null 2>&1
assert_status 0 $? "an independent auditor closes the gate"
assert_eq "$(beads_hub show "$G_GATE" --json 2>/dev/null | python3 -c '
import json,sys
d=json.load(sys.stdin); r=d[0] if isinstance(d,list) else d
print(r.get("close_reason",""))')" "APPROVED 38 of 38" \
  "the gate carries the audit's own counts verdict (fact 21)"

# --- and now the lane is gate-ready, exactly once ---
GATED_AFTER="$(PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/lanes" gated | grep -c "$G_ROOT")"
assert_eq "$GATED_AFTER" "1" "closing the gate makes the lane gate-ready"

# --- RULING 17, round 2: making the bd-recovery-surface bypasses
# NON-PRODUCTIVE, since this script cannot make them impossible. `bd
# gate`'s own settle-it-manually verb, and a bare `bd close` with no
# --reason, both skip every enforcement above entirely -- so
# beads_gate_ready's own counts-verdict check is what has to hold. Two
# fresh lanes, because the sanctioned one above already carries a real
# verdict and proves nothing about a gate that has none.
BYPASS_POUR="$(beads_hub mol pour lane --var lane=bypass-resolve --json 2>/dev/null)"
BYPASS_ROOT="$(printf '%s' "$BYPASS_POUR" | python3 -c 'import json,sys;print(json.load(sys.stdin)["new_epic_id"])')"
BYPASS_MAP() { printf '%s' "$BYPASS_POUR" | python3 -c "import json,sys;print(json.load(sys.stdin)['id_mapping'].get('$1',''))"; }
BYPASS_BUILD="$(BYPASS_MAP lane.build)"; BYPASS_VERIFY="$(BYPASS_MAP lane.verify)"
BYPASS_GATE="$(BYPASS_MAP lane.gate-audit)"
beads_hub update "$BYPASS_BUILD" --status in_progress --assignee gated >/dev/null
PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/verdict" gated "$BYPASS_BUILD" GREEN "1 of 1" >/dev/null 2>&1
beads_hub update "$BYPASS_VERIFY" --status in_progress --assignee gated >/dev/null
PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/verdict" gated "$BYPASS_VERIFY" GREEN "1 of 1" >/dev/null 2>&1
PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/lanes" audit-assign "$BYPASS_GATE" auditor >/dev/null 2>&1
beads_as gated gate resolve "$BYPASS_GATE" >/dev/null 2>&1
assert_eq "$(beads_issue_status "$BYPASS_GATE")" "closed" \
  "the settle-it-manually bypass really did close the gate (so the exclusion below is not vacuous)"
BYPASS_RESOLVE_OUT="$(PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/lanes" gated 2>/dev/null)"
assert_eq "$(printf '%s' "$BYPASS_RESOLVE_OUT" | grep -c "$BYPASS_ROOT")" "0" \
  "a gate closed via bd gate's settle-it-manually verb (no close_reason at all) is EXCLUDED from gated"

BARE_POUR="$(beads_hub mol pour lane --var lane=bypass-bare --json 2>/dev/null)"
BARE_ROOT="$(printf '%s' "$BARE_POUR" | python3 -c 'import json,sys;print(json.load(sys.stdin)["new_epic_id"])')"
BARE_MAP() { printf '%s' "$BARE_POUR" | python3 -c "import json,sys;print(json.load(sys.stdin)['id_mapping'].get('$1',''))"; }
BARE_BUILD="$(BARE_MAP lane.build)"; BARE_VERIFY="$(BARE_MAP lane.verify)"
BARE_GATE="$(BARE_MAP lane.gate-audit)"
beads_hub update "$BARE_BUILD" --status in_progress --assignee gated >/dev/null
PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/verdict" gated "$BARE_BUILD" GREEN "1 of 1" >/dev/null 2>&1
beads_hub update "$BARE_VERIFY" --status in_progress --assignee gated >/dev/null
PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/verdict" gated "$BARE_VERIFY" GREEN "1 of 1" >/dev/null 2>&1
PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/lanes" audit-assign "$BARE_GATE" auditor >/dev/null 2>&1
beads_as auditor close "$BARE_GATE" >/dev/null 2>&1
assert_eq "$(beads_hub show "$BARE_GATE" --json 2>/dev/null | python3 -c '
import json,sys
d=json.load(sys.stdin); r=d[0] if isinstance(d,list) else d
print(r.get("close_reason",""))')" "Closed" \
  "a bare bd close with no --reason really does default to the literal string Closed (so the exclusion below is not vacuous)"
BARE_OUT="$(PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/lanes" gated 2>/dev/null)"
assert_eq "$(printf '%s' "$BARE_OUT" | grep -c "$BARE_ROOT")" "0" \
  "a gate closed with bd's own default reason 'Closed' (no counts verdict) is EXCLUDED from gated"

# The properly-closed lane IS surfaced -- GATED_AFTER above already proved
# this; restated here, in the same block as the two exclusions, as the
# positive half of the same claim (a withheld lane is not what "excluded"
# means here -- a real verdict still gets through).
assert_eq "$(PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/lanes" gated 2>/dev/null | grep -c "$G_ROOT")" "1" \
  "a gate closed through the sanctioned path (a real counts verdict) IS surfaced by gated"

# --- RULING 17, round 3: anchor the TRAILING end only ---
# Goes red when: the counts check reverts to an unanchored search anywhere
# in close_reason. A forced close (bd's own force-override flag) by an
# actor the gate was never assigned to can write ANY reason text, so this
# is the one case in this whole gate where bd's ownership check gives no
# protection at all -- the filter below is the only thing standing between
# a forged reason and a dispatched lane, and it must reject prose that
# merely CONTAINS "N of M" without ENDING in it.
PROSE_POUR="$(beads_hub mol pour lane --var lane=bypass-prose --json 2>/dev/null)"
PROSE_ROOT="$(printf '%s' "$PROSE_POUR" | python3 -c 'import json,sys;print(json.load(sys.stdin)["new_epic_id"])')"
PROSE_MAP() { printf '%s' "$PROSE_POUR" | python3 -c "import json,sys;print(json.load(sys.stdin)['id_mapping'].get('$1',''))"; }
PROSE_BUILD="$(PROSE_MAP lane.build)"; PROSE_VERIFY="$(PROSE_MAP lane.verify)"; PROSE_GATE="$(PROSE_MAP lane.gate-audit)"
beads_hub update "$PROSE_BUILD" --status in_progress --assignee gated >/dev/null
PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/verdict" gated "$PROSE_BUILD" GREEN "1 of 1" >/dev/null 2>&1
beads_hub update "$PROSE_VERIFY" --status in_progress --assignee gated >/dev/null
PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/verdict" gated "$PROSE_VERIFY" GREEN "1 of 1" >/dev/null 2>&1
PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/lanes" audit-assign "$PROSE_GATE" auditor >/dev/null 2>&1
bd -C "$DRIG" --actor sneaky close "$PROSE_GATE" \
  --reason "random prose mentions 3 of 5 widgets unrelated" --force >/dev/null 2>&1
assert_eq "$(beads_issue_status "$PROSE_GATE")" "closed" \
  "the forced close with embedded (non-trailing) counts text really did close the gate"
PROSE_OUT="$(PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/lanes" gated 2>/dev/null)"
assert_eq "$(printf '%s' "$PROSE_OUT" | grep -c "$PROSE_ROOT")" "0" \
  "a close_reason that merely CONTAINS N of M, without ENDING in it, is EXCLUDED from gated"

# --- RULING 17, round 3: polarity is DECIDED, not accidental ---
# Goes red when: bin/lanes starts enforcing (or this filter starts
# requiring) a specific verdict word. It deliberately does not: the
# gate's CLOSURE is what means "the audit happened", and the word carried
# in close_reason is informational only. Proven through the SANCTIONED
# path itself, not a forced bypass: bin/lanes audit does not refuse the
# word "REJECTED" any more than "APPROVED" -- there is no polarity check
# anywhere in this kit to go red if one were removed, so this assertion
# documents the decision rather than guarding a removable line.
POLARITY_POUR="$(beads_hub mol pour lane --var lane=polarity --json 2>/dev/null)"
POLARITY_ROOT="$(printf '%s' "$POLARITY_POUR" | python3 -c 'import json,sys;print(json.load(sys.stdin)["new_epic_id"])')"
POLARITY_MAP() { printf '%s' "$POLARITY_POUR" | python3 -c "import json,sys;print(json.load(sys.stdin)['id_mapping'].get('$1',''))"; }
POLARITY_BUILD="$(POLARITY_MAP lane.build)"; POLARITY_VERIFY="$(POLARITY_MAP lane.verify)"; POLARITY_GATE="$(POLARITY_MAP lane.gate-audit)"
beads_hub update "$POLARITY_BUILD" --status in_progress --assignee gated >/dev/null
PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/verdict" gated "$POLARITY_BUILD" GREEN "1 of 1" >/dev/null 2>&1
beads_hub update "$POLARITY_VERIFY" --status in_progress --assignee gated >/dev/null
PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/verdict" gated "$POLARITY_VERIFY" GREEN "1 of 1" >/dev/null 2>&1
PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/lanes" audit-assign "$POLARITY_GATE" auditor >/dev/null 2>&1
PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/lanes" audit "$POLARITY_GATE" auditor "REJECTED" "1 of 1" >/dev/null 2>&1
assert_eq "$(PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/lanes" gated 2>/dev/null | grep -c "$POLARITY_ROOT")" "1" \
  "a gate closed with the word REJECTED surfaces exactly like APPROVED -- polarity is informational by decision, not enforced"

# THE DEDUPE. Fact 12: bd does NOT drop a molecule whose ready step is
# claimed, so without beads_gate_ready's filter the hub re-dispatches this
# audit on every poll, forever. Same absence-pass risk as GATED_BEFORE
# above: capture bin/lanes' own exit status before trusting a "0" count.
beads_hub update "$G_AUDIT" --status in_progress --assignee auditor >/dev/null
GATED_CLAIMED_OUT="$(PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/lanes" gated)"; GATED_CLAIMED_RC=$?
assert_status 0 "$GATED_CLAIMED_RC" "bin/lanes gated answers after the audit step is claimed (so the zero below is measured)"
GATED_CLAIMED="$(printf '%s' "$GATED_CLAIMED_OUT" | grep -c "$G_ROOT")"
assert_eq "$GATED_CLAIMED" "0" \
  "a gate-ready lane whose step is already claimed is NOT listed again (fact 12)"

# --- stale: a claim whose lease never advanced ---
# Goes red when: bin/lanes stops distinguishing a claimed-but-dead step from
# healthy work. That state is what a spawn failing after the claim leaves
# behind, and an LLM hub cannot be relied on to notice its own tool failure.
assert_eq "$(PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/lanes" stale | grep -c "$G_AUDIT")" "1" \
  "a claimed step with no live lease is reported STALE"

# --- every audit runs on sonnet: a judge is never weaker than the work ---
assert_eq "$(dispatch_audit_model "$DISPATCH_HAIKU")" "$DISPATCH_SONNET" \
  "a haiku builder is audited by sonnet"
assert_eq "$(dispatch_audit_model "$DISPATCH_SONNET")" "$DISPATCH_SONNET" \
  "a sonnet builder is audited by sonnet, as a different actor in a fresh context"
assert_eq "$(dispatch_audit_model "$DISPATCH_OPUS")" "$DISPATCH_SONNET" \
  "an opus builder is audited by sonnet, not by the cheapest model"
unset PI_HARNESS_BEADS_DIR
sect_close gate ) > "$SECT_DIR/gate.out" 2>&1 &

# --- bin/lanes fails CLOSED: it must never print a board it could not
# compute (the exact bug the old bin/board shipped with -- it lost
# status_dir and still printed a confident "0 lanes: 0 green, 0 red, ..."
# summary, an empty board that reads as a real one). Point it at a
# database that cannot possibly exist and check BOTH halves: stdout empty
# AND the exit code says failure -- a version that swallowed the failure
# (e.g. `beads_dispatchable || true`) would still print nothing here but
# silently report success, which is the half a plain output-emptiness
# check would miss.
# A nonexistent path under $DRIG rather than a fresh mktemp -d: $DRIG is
# already tracked by this suite's own cleanup trap, so this adds no new
# directory to leak.
( sect_open
UNREACHABLE="$DRIG/does-not-exist-$$"
for sub in ready gated stale; do
  LANES_OUT="$(PI_HARNESS_BEADS_DIR="$UNREACHABLE" bash "$ROOT/bin/lanes" "$sub" 2>/dev/null)"; LANES_RC=$?
  assert_eq "$LANES_OUT" "" "bin/lanes $sub prints NOTHING against an unreachable database"
  assert_eq "$([ "$LANES_RC" -ne 0 ] && echo failed || echo succeeded)" "failed" \
    "bin/lanes $sub exits nonzero against an unreachable database (never a silent 0-row success)"
done
sect_close closed ) > "$SECT_DIR/closed.out" 2>&1 &

# ===== a tester: the verify step dispatched to an actor that is not the builder =====
# The assignee is the brief's file name, so lanes/<lane>-verify.brief.md makes
# the tester a different actor with no change to bin/dispatch.
# Goes red when: dispatch stops claiming verify for the brief's actor, the
# builder can close a verify step a tester holds, or the gate stops blocking.
( sect_open
export PI_HARNESS_BEADS_DIR="$TRIG" PI_HARNESS_SKIP_HEARTBEAT=1
mkdir -p "$TRIG/.beads/formulas" "$TRIG/lanes"
cp "$ROOT/.beads/formulas/lane.formula.toml" "$TRIG/.beads/formulas/"
T_POUR="$(beads_hub mol pour lane --var lane=tl --json 2>/dev/null)"
T_MAP() { printf '%s' "$T_POUR" | python3 -c "import json,sys;print(json.load(sys.stdin)['id_mapping'].get('$1',''))"; }
T_BUILD="$(T_MAP lane.build)"; T_VERIFY="$(T_MAP lane.verify)"; T_AUDIT="$(T_MAP lane.audit)"
t_brief() { # <file> <issue>
  cat > "$1" <<EOB
- Objective: make tl true
- Tier: feature
- Files in scope: src/tl.ts
- Verify: bun test
- Report: $TRIG/lanes/$(basename "$1" .brief.md).report.md
- Issue: $2
- Account: work
- Authorized: none
- Done means: counts with denominators
- Do not run: the global gate
EOB
}
t_assignee() { beads_hub show "$1" --json | python3 -c 'import json,sys; d=json.load(sys.stdin); r=d[0] if isinstance(d,list) else d; print(r.get("assignee") or "")'; }
t_brief "$TRIG/lanes/tl.brief.md" "$T_BUILD"
t_brief "$TRIG/lanes/tl-verify.brief.md" "$T_VERIFY"
bash "$ROOT/bin/dispatch" "$TRIG/lanes/tl.brief.md" "$TRIG" "$T_BUILD" >/dev/null 2>&1
bash "$ROOT/bin/verdict" tl "$T_BUILD" GREEN "4 of 4" >/dev/null 2>&1
assert_eq "$(beads_issue_status "$T_BUILD")" "closed" "tester lane: the builder closes build as before"
T_OUT="$(bash "$ROOT/bin/dispatch" "$TRIG/lanes/tl-verify.brief.md" "$TRIG" "$T_VERIFY" 2>&1)"
assert_status 0 $? "tester lane: dispatch of verify to a second actor exits 0"
assert_eq "$(cut -f1 <<<"$T_OUT")" "tl-verify" "tester lane: the spawn is named for the tester"
assert_eq "$(t_assignee "$T_VERIFY")" "tl-verify" "tester lane: verify is claimed by the tester, not the builder"
bash "$ROOT/bin/verdict" tl "$T_VERIFY" GREEN "4 of 4" >/dev/null 2>&1
assert_status 2 $? "tester lane: the builder's verdict on verify is refused"
beads_as tl close "$T_VERIFY" >/dev/null 2>&1
assert_eq "$(beads_issue_status "$T_VERIFY")" "in_progress" \
  "tester lane: the builder cannot close verify by a bare close either (bd's ownership check)"
beads_hub close "$T_AUDIT" >/dev/null 2>&1
assert_eq "$(beads_issue_status "$T_AUDIT")" "open" "tester lane: audit stays blocked while verify is open"
bash "$ROOT/bin/verdict" tl-verify "$T_VERIFY" GREEN "bun test" >/dev/null 2>&1
assert_status 2 $? "tester lane: a verdict with no denominator is refused for the tester too"
bash "$ROOT/bin/verdict" tl-verify "$T_VERIFY" GREEN "12 of 12" >/dev/null 2>&1
assert_status 0 $? "tester lane: the tester closes verify with a counted verdict"
assert_eq "$(beads_issue_status "$T_VERIFY")" "closed" "tester lane: verify is closed"
beads_hub close "$T_AUDIT" >/dev/null 2>&1
assert_eq "$(beads_issue_status "$T_AUDIT")" "open" "tester lane: the gate still blocks audit after verify closes"
sect_close tester ) > "$SECT_DIR/tester.out" 2>&1 &

sect_join claim gate closed tester

# Under T3 the auditor goes through delegate_task: audit-json prints its arguments.
AJ="$FIX/aj"; mkdir -p "$AJ/wt"; printf 'export LANE_ACCOUNT=acct2\n' > "$AJ/wt/.lane-env"
AJW="$(cd "$AJ/wt" && pwd -P)"
printf 'Audit.\n- The code as it stands: %s (your cwd)\n' "$AJW" > "$AJ/foo.audit-task.md"
AJO="$(bash "$ROOT/bin/dispatch" audit-json "$AJ/foo.audit-task.md" "$AJ/wt" 2>&1)"
assert_status 0 $? "audit-json: exits 0"
assert_eq "$(jq -r '.target.model' <<<"$AJO")" "claude-acct/acct2/claude-sonnet-5-5" "audit-json: the lane's account, the audit model"
assert_eq "$(jq -r '[.target.options.thinking,.isolation,.mode,.title,.role]|join(",")' <<<"$AJO")" "high,shared,async,foo,review" "audit-json: thinking, isolation, mode, title, role"
assert_eq "$(jq -r '.task' <<<"$AJO" | grep -c 'your cwd)')" "0" "audit-json: no '(your cwd)' label survives"
assert_eq "$(jq -r '.task' <<<"$AJO" | grep -cF "$AJW (the lane worktree")" "1" "audit-json: the worktree stays named by absolute path"
bash "$ROOT/bin/dispatch" audit-json "$AJ/foo.audit-task.md" "$AJ" >/dev/null 2>&1
assert_status 2 $? "audit-json: a lane dir with no .lane-env pin is refused"
printf 'Audit with no path.\n' > "$AJ/bar.audit-task.md"
bash "$ROOT/bin/dispatch" audit-json "$AJ/bar.audit-task.md" "$AJ/wt" >/dev/null 2>&1
assert_status 2 $? "audit-json: a task that never names the worktree is refused"

assert_summary
