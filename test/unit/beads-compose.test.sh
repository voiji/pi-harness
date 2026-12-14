#!/usr/bin/env bash
# THE COMPOSITION TEST for the beads record. Walks the whole documented loop
# end to end against a rig database, with the real binaries.
#
# Why it exists: its predecessor, test/unit/compose.test.sh, caught four
# Critical defects that seven scoped reviews and 334 assertions missed --
# because every piece was tested and nothing executed the composition. The
# assertions below are therefore about SEAMS: what one command hands the
# next, and whether the thing receiving it can use it from where it stands.
#
# One rig per run: bd init costs ~5s (spec fact 29), so every lane below is
# poured into the same database rather than initializing per assertion.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"
. "$ROOT/test/lib/wait.sh"
. "$ROOT/lib/beads.sh"

FIX="$(cd "$(mktemp -d)" && pwd -P)"

# A sidecar is a LIVE PROCESS, not a pidfile. We capture every pid this
# suite starts, BY VALUE, at the moment we read it -- never by re-reading a
# pidfile later, because a pidfile going absent is evidence the FILE was
# removed (by the sidecar itself, on exit), not evidence the PROCESS died.
# `kill -0 ""` on an empty/absent value would silently read as "dead"
# either way, which is exactly the false-positive a pidfile-absence check
# would produce (and which a previous task's leak check mistook for proof).
SIDECAR_PIDS=""
cleanup() {
  local p pid
  for p in "$FIX/run"/*.pid; do
    [ -f "$p" ] && kill "$(cat "$p" 2>/dev/null)" 2>/dev/null
  done
  for pid in $SIDECAR_PIDS; do
    kill "$pid" 2>/dev/null
  done
  pi_harness_rm_wrapdir
  rm -rf "$FIX"
}
trap cleanup EXIT

# --- the kit's own database must never be touched by this file ---
# Both the BEFORE and the AFTER (near assert_summary, below) captures are
# GROUNDED before being trusted: an unreadable database prints nothing on
# both ends of this pipeline (set -o pipefail makes the capture's own exit
# status the rightmost failure), and an untrusted "" compared to another
# untrusted "" with assert_eq passes -- a guard against the kit's database
# being touched that would go quietly green precisely when it cannot read
# the kit's database at all. Measured against the kit's own known contents
# rather than merely "non-empty": >= 300 closed and >= 15 deferred. The
# closed floor is the anchor because closed only grows; the open count can
# legitimately reach 0 (it did on 2026-12-10), so it is only required to be
# a number read with rc 0.
kit_count() { # <status> -> count | nonzero rc on any failure, never ""
  bd -C "$(kit_db_root "$ROOT")" --actor hub list --status "$1" --json 2>/dev/null | python3 -c 'import json,sys
d=json.load(sys.stdin); print(len(d if isinstance(d,list) else d.get("issues",[])))' 2>/dev/null
}
kit_count_grounded() { # <label> <count> <minimum> -> prints "measurable" or "unmeasurable(<value>)"
  [[ "$2" =~ ^[0-9]+$ ]] && [ "$2" -ge "$3" ] && echo measurable || echo "unmeasurable($2)"
}

KIT_OPEN_BEFORE="$(kit_count open)"; KIT_OPEN_BEFORE_RC=$?
KIT_DEFERRED_BEFORE="$(kit_count deferred)"; KIT_DEFERRED_BEFORE_RC=$?
KIT_CLOSED_BEFORE="$(kit_count closed)"; KIT_CLOSED_BEFORE_RC=$?
assert_eq "$([ "$KIT_CLOSED_BEFORE_RC" -eq 0 ] && kit_count_grounded closed "$KIT_CLOSED_BEFORE" 300 || echo "unmeasurable(rc=$KIT_CLOSED_BEFORE_RC)")" "measurable" \
  "the kit's own closed-issue count is measurable before this suite starts (>= 300: the kit's real database, not an empty one)"
assert_eq "$([ "$KIT_OPEN_BEFORE_RC" -eq 0 ] && kit_count_grounded open "$KIT_OPEN_BEFORE" 0 || echo "unmeasurable(rc=$KIT_OPEN_BEFORE_RC)")" "measurable" \
  "the kit's own open-issue count is measurable before this suite starts (a number read with rc 0)"
assert_eq "$([ "$KIT_DEFERRED_BEFORE_RC" -eq 0 ] && kit_count_grounded deferred "$KIT_DEFERRED_BEFORE" 15 || echo "unmeasurable(rc=$KIT_DEFERRED_BEFORE_RC)")" "measurable" \
  "the kit's own deferred-issue count is measurable before this suite starts (>= 15, not a guess against an unreadable database)"

RIG="$FIX/rig"; mkdir -p "$RIG"
( cd "$RIG" && git init -q . && git config user.email c@e.com && git config user.name c \
    && bd init --prefix cmp >/dev/null 2>&1 )
mkdir -p "$RIG/.beads/formulas"
cp "$ROOT/.beads/formulas/lane.formula.toml" "$RIG/.beads/formulas/"
export PI_HARNESS_BEADS_DIR="$RIG"
export PI_HARNESS_RUN_DIR="$FIX/run"
export PI_HARNESS_HEARTBEAT_INTERVAL=1
export PI_HARNESS_HEARTBEAT_MAX=60

L() { PI_HARNESS_BEADS_DIR="$RIG" bash "$ROOT/bin/lanes" "$@"; }
V() { PI_HARNESS_BEADS_DIR="$RIG" bash "$ROOT/bin/verdict" "$@"; }

# ===== 1. pour, and address every step and the gate by id =====
POUR="$(beads_hub mol pour lane --var lane=auth --json 2>/dev/null)"
MAP() { printf '%s' "$POUR" | python3 -c "import json,sys;print(json.load(sys.stdin)['id_mapping'].get('$1',''))"; }
ROOT_ID="$(printf '%s' "$POUR" | python3 -c 'import json,sys;print(json.load(sys.stdin)["new_epic_id"])')"
BUILD="$(MAP lane.build)"; VERIFY="$(MAP lane.verify)"; AUDIT="$(MAP lane.audit)"; GATE="$(MAP lane.gate-audit)"
for pair in "root:$ROOT_ID" "build:$BUILD" "verify:$VERIFY" "audit:$AUDIT" "gate:$GATE"; do
  assert_eq "$([ -n "${pair#*:}" ] && echo addressable || echo missing)" "addressable" \
    "1. pour exposes ${pair%%:*} by id"
done

# ===== 2. only build is dispatchable; the rest are blocked =====
assert_eq "$(L ready | awk -F'\t' -v i="$BUILD" '$1==i{print "listed"}')" "listed" \
  "2. build is dispatchable"
assert_eq "$(L ready | awk -F'\t' -v i="$VERIFY" '$1==i{print "listed"}')" "" \
  "2. verify is NOT dispatchable while build is open"
assert_eq "$(L ready | awk -F'\t' -v i="$AUDIT" '$1==i{print "listed"}')" "" \
  "2. audit is NOT dispatchable (gate + verify both block it)"

# ===== 3. stamp paths, write a brief, dispatch =====
beads_hub update "$BUILD" --set-metadata "report=$FIX/auth-report.md" \
                          --set-metadata "brief=$FIX/auth.brief.md" >/dev/null
assert_eq "$(beads_hub show "$BUILD" --json 2>/dev/null | python3 -c '
import json,sys
d=json.load(sys.stdin); r=d[0] if isinstance(d,list) else d
print((r.get("metadata") or {}).get("report",""))')" "$FIX/auth-report.md" \
  "3. the hub stamped an absolute report path (metadata is not substituted at pour)"

cat > "$FIX/auth.brief.md" <<EOF
- Objective: make auth true
- Tier: mechanical
- Files in scope: src/auth.ts
- Verify: bun test
- Report: $FIX/auth-report.md
- Issue: $BUILD
- Account: work
- Authorized: none
- Done means: tests pass
- Do not run: the global gate
EOF

SPAWN="$(PI_HARNESS_BEADS_DIR="$RIG" PI_HARNESS_RUN_DIR="$FIX/run" \
         PI_HARNESS_HEARTBEAT_INTERVAL=1 PI_HARNESS_HEARTBEAT_MAX=60 \
         bash "$ROOT/bin/dispatch" "$FIX/auth.brief.md" "$FIX" "$BUILD" 2>&1)"
SPAWN_RC=$?
assert_status 0 "$SPAWN_RC" "3. dispatch exits 0"
assert_eq "$(beads_issue_status "$BUILD")" "in_progress" "3. dispatch claimed the step"
assert_eq "$(L ready | awk -F'\t' -v i="$BUILD" '$1==i{print "listed"}')" "" \
  "3. a dispatched step is no longer dispatchable (no double-dispatch)"

# the builder learns everything it needs from the task string alone, and
# nothing it must NOT have (status_write is gone; the builder never gets a
# heartbeat instruction -- the lease is the kit's job, not the builder's)
TASK="$(printf '%s' "$SPAWN" | cut -f5)"
assert_eq "$(printf '%s' "$TASK" | grep -c "$FIX/auth.brief.md")" "1" \
  "3. the task names the brief by absolute path"
assert_eq "$(printf '%s' "$TASK" | grep -c "$ROOT/bin/record auth ")" "1" \
  "3. the task names the kit's own record command, with the lane's own actor"
assert_eq "$(printf '%s' "$TASK" | grep -c "bd -C")" "0" \
  "3. the task asks the builder to type no bd -C (the kit's commands find the database)"
assert_eq "$(printf '%s' "$TASK" | grep -c "$BUILD")" "1" "3. the task names the issue"
assert_eq "$(printf '%s' "$TASK" | grep -c "bin/verdict")" "1" \
  "3. bin/verdict is the task's only sanctioned close path"
assert_eq "$(printf '%s' "$TASK" | grep -c "status_write")" "0" \
  "3. the task carries no status_write (lib/status.sh is retired from the builder contract)"
assert_eq "$(printf '%s' "$TASK" | grep -c "heartbeat")" "0" \
  "3. the task carries no heartbeat instruction (the lease is the kit's job, not the builder's)"

# ===== 4. the lease is held by the kit, not the builder =====
# No sleep here: bin/heartbeat writes its pidfile synchronously right after
# backgrounding (the first beat runs before start() returns, and the pidfile
# write follows immediately), so there is no race to wait out -- measured by
# tracing bin/heartbeat, not assumed.
PIDFILE="$FIX/run/$BUILD.pid"
assert_eq "$([ -f "$PIDFILE" ] && echo held || echo absent)" "held" \
  "4. a sidecar holds the lease with no builder action"
# Captured BY VALUE, once, now -- never re-read from the pidfile later.
HB_PID="$(cat "$PIDFILE" 2>/dev/null)"
SIDECAR_PIDS="$SIDECAR_PIDS $HB_PID"
assert_eq "$(kill -0 "$HB_PID" 2>/dev/null && echo alive || echo dead)" "alive" \
  "4. the sidecar process is actually running (not just a pidfile)"

# ===== 4.5. a close attempted out of dependency order is refused =====
# bd permits CLAIMING a dependency-blocked step (measured: `update --status
# in_progress` on verify succeeds while build is still open) but refuses to
# CLOSE it -- "cannot close blocked issue ... (use --force to override)".
# bin/verdict's GREEN path is a bare `close`, so it inherits that refusal
# without ever naming --force itself. Restored afterward so the rest of the
# walk proceeds through the real build->verify order.
beads_hub update "$VERIFY" --status in_progress --assignee auth >/dev/null
VERIFY_CLAIM_RC=$?
assert_status 0 "$VERIFY_CLAIM_RC" \
  "4.5. precondition: bd lets a blocked step be claimed (so the refusal below is bd's close check, not its claim check)"
V auth "$VERIFY" GREEN "1 of 1" >/dev/null 2>&1
assert_status 2 $? "4.5. verdict refuses to close verify out of dependency order (build still open)"
assert_eq "$(beads_issue_status "$VERIFY")" "in_progress" \
  "4.5. the refused close leaves verify untouched, not silently closed"
beads_as auth unclaim "$VERIFY" >/dev/null
assert_eq "$(beads_issue_status "$VERIFY")" "open" "4.5. verify is restored to open for the real walk"

# ===== 5. RED returns the step to ready; tampering cannot lower the round =====
: > "$FIX/auth-report.md"
V auth "$BUILD" RED "12 of 38" "$FIX/auth-report.md" >/dev/null 2>&1
assert_status 0 $? "5. RED is accepted"
assert_eq "$(beads_issue_status "$BUILD")" "open" "5. RED returns the step to ready"
assert_eq "$(L ready | awk -F'\t' -v i="$BUILD" '$1==i{print "listed"}')" "listed" \
  "5. ...so it is dispatchable again (the fix-round loop)"
assert_eq "$(beads_round "$BUILD")" "1" "5. the round counter survived the RED"

# the sidecar bin/dispatch started is bound by the issue's status (bound 1
# of lib/heartbeat.sh), not by the builder choosing to stop it -- RED's
# unclaim just made this true, and the sidecar's own next tick should see it
# and exit on its own, dropping the lease as the seam between bin/verdict
# and the heartbeat loop promises. Measured: a 2s margin against the 1s
# INTERVAL flaked once under load (exited slightly late); widened to 4s and
# reconfirmed stable across repeated runs -- and flaked again once this file
# ran alongside the other suites, where each tick's bd call is slower. So it
# is polled now (returns the moment the sidecar is gone, usually 1-2 s) with
# a 15 s deadline. HEARTBEAT_MAX is 60, not 20, so the deadline stays far
# below the sidecar's OTHER bound: only the status check can end it here.
wait_until_dead "$HB_PID" 15
assert_eq "$(kill -0 "$HB_PID" 2>/dev/null && echo alive || echo exited)" "exited" \
  "5. the sidecar started by dispatch exits on its own once RED unclaims the step"

# A builder can lower its own stored round (`bd update --set-metadata` has
# no ownership check) -- simulate that tamper, then confirm the floor under
# it (the RED-note count) still forces the EFFECTIVE round up, never down.
beads_hub update "$BUILD" --set-metadata "round=0" >/dev/null
assert_eq "$(beads_round "$BUILD")" "0" "5. the tamper itself landed (stored round reads back as 0)"

PI_HARNESS_BEADS_DIR="$RIG" PI_HARNESS_SKIP_HEARTBEAT=1 \
  bash "$ROOT/bin/dispatch" "$FIX/auth.brief.md" "$FIX" "$BUILD" >/dev/null 2>&1
assert_eq "$(beads_round "$BUILD")" "2" \
  "5. re-dispatch derives round=max(tampered stored=0, RED notes=1)+1=2, not stored+1=1"

# ===== 6. GREEN closes with counts, in dependency order =====
V auth "$BUILD" GREEN "38 of 38" >/dev/null 2>&1
assert_eq "$(beads_issue_status "$BUILD")" "closed" "6. GREEN closes build"
assert_eq "$(L ready | awk -F'\t' -v i="$VERIFY" '$1==i{print "listed"}')" "listed" \
  "6. closing build makes verify dispatchable"

beads_hub update "$VERIFY" --status in_progress --assignee auth >/dev/null
V auth "$VERIFY" GREEN "38 of 38" >/dev/null 2>&1
assert_eq "$(beads_issue_status "$VERIFY")" "closed" "6. GREEN closes verify"

# ===== 7. THE GATE =====
beads_hub close "$AUDIT" >/dev/null 2>&1
assert_eq "$(beads_issue_status "$AUDIT")" "open" \
  "7. the audit step cannot be closed while the gate is open"
assert_eq "$(L gated | grep -c "$ROOT_ID")" "0" "7. the lane is not gate-ready yet"

# 7a. ADVISORY layer: the lane's own builder, via bin/lanes audit, is
# refused BEFORE audit-assign ever runs -- the gate is still unassigned at
# this point, so this exercises audit's own builder-lookup check in
# isolation from bd's ownership check (which has nothing to grip yet).
L audit "$GATE" auth APPROVED "38 of 38" >/dev/null 2>&1
assert_status 2 $? "7a. the advisory layer refuses the lane's own builder before audit-assign"
assert_eq "$(beads_issue_status "$GATE")" "open" "7a. ...and the gate stays open"

# 7b. MECHANICAL layer: audit-assign CLAIMS the gate (status in_progress,
# not a bare assignee) for an independent auditor before the audit is ever
# dispatched -- this is the step the brief's original draft omitted.
L audit-assign "$GATE" auditor >/dev/null 2>&1
assert_status 0 $? "7b. audit-assign claims the gate for the auditor"
assert_eq "$(beads_hub show "$GATE" --json 2>/dev/null | python3 -c '
import json,sys
d=json.load(sys.stdin); r=d[0] if isinstance(d,list) else d
print(r.get("status"))')" "in_progress" "7b. the gate is CLAIMED, not merely assigned"

# Once claimed, the gate cannot be reassigned (stolen) by anyone else --
# this is the row that catches a skipped/weakened audit-assign: a bare
# `--assignee` with no `--status in_progress` leaves the gate open, and an
# open-but-assigned issue CAN still be reassigned by anyone (measured).
beads_hub assign "$GATE" thief >/dev/null 2>&1
REASSIGN_RC=$?
assert_status 1 "$REASSIGN_RC" "7b. the hub's own reassign attempt is refused (exit captured, not assumed)"
assert_eq "$(beads_hub show "$GATE" --json 2>/dev/null | python3 -c '
import json,sys
d=json.load(sys.stdin); r=d[0] if isinstance(d,list) else d
print(r.get("assignee"))')" "auditor" \
  "7b. a claimed gate cannot be stolen by reassignment (bd refused the thief's claim)"

# the lane's own builder cannot close its gate via the mechanical layer
# either, now that the gate carries a live claim
beads_as auth close "$GATE" --reason "APPROVED 38 of 38" >/dev/null 2>&1
BUILDER_CLOSE_RC=$?
assert_eq "$([ "$BUILDER_CLOSE_RC" -ne 0 ] && echo refused || echo allowed)" "refused" \
  "7b. the lane's own builder cannot close its gate (mechanical layer, bd's ownership check)"
assert_eq "$(beads_issue_status "$GATE")" "in_progress" "7b. ...and the gate stays claimed, not closed"

# 7c. the auditor -- an independent actor -- closes the gate with a counts verdict
L audit "$GATE" auditor APPROVED "38 of 38" >/dev/null 2>&1
assert_status 0 $? "7c. an independent auditor closes the gate"
assert_eq "$(L gated | grep -c "$ROOT_ID")" "1" "7c. the lane is now gate-ready, exactly once"

beads_hub update "$AUDIT" --status in_progress --assignee auditor >/dev/null
assert_eq "$(L gated | grep -c "$ROOT_ID")" "0" \
  "7c. a gate-ready lane whose step is claimed is not offered twice"

# ===== 8. a gate closed by other means is withheld, with a diagnostic on
# stderr and nothing on stdout -- and the precondition that makes this a
# real test (skipping audit-assign really does leave the gate closable by
# anyone) is asserted BEFORE the exclusion, not assumed =====
PROBE_POUR="$(beads_hub mol pour lane --var lane=probe --json 2>/dev/null)"
PMAP() { printf '%s' "$PROBE_POUR" | python3 -c "import json,sys;print(json.load(sys.stdin)['id_mapping'].get('$1',''))"; }
PROBE_ROOT="$(printf '%s' "$PROBE_POUR" | python3 -c 'import json,sys;print(json.load(sys.stdin)["new_epic_id"])')"
PROBE_BUILD="$(PMAP lane.build)"; PROBE_VERIFY="$(PMAP lane.verify)"; PROBE_GATE="$(PMAP lane.gate-audit)"

beads_hub update "$PROBE_BUILD" --status in_progress --assignee probe >/dev/null
beads_as probe close "$PROBE_BUILD" --reason "GREEN 1 of 1" >/dev/null 2>&1
beads_hub update "$PROBE_VERIFY" --status in_progress --assignee probe >/dev/null
beads_as probe close "$PROBE_VERIFY" --reason "GREEN 1 of 1" >/dev/null 2>&1

# audit-assign is DELIBERATELY never called on this probe -- the gate stays
# exactly as `bd mol pour` left it: open, unassigned.
assert_eq "$(beads_hub show "$PROBE_GATE" --json 2>/dev/null | python3 -c '
import json,sys
d=json.load(sys.stdin); r=d[0] if isinstance(d,list) else d
print(r.get("status"), r.get("assignee") or "none")')" "open none" \
  "8. skipping audit-assign leaves the gate exactly as pour made it (open, unassigned)"

beads_as randomactor close "$PROBE_GATE" --reason "bogus" >/dev/null 2>&1
CLOSE_BY_ANYONE_RC=$?
assert_status 0 "$CLOSE_BY_ANYONE_RC" \
  "8. an unassigned gate (audit-assign skipped) is closable by ANY actor, not just the builder"
# the precondition of the negative below: the bypass must have REALLY
# closed the gate, not merely exited 0 while doing nothing.
assert_eq "$(beads_issue_status "$PROBE_GATE")" "closed" \
  "8. ...and it really is closed now (precondition of the exclusion check below)"

L gated >"$FIX/gated.out" 2>"$FIX/gated.err"
assert_eq "$(cat "$FIX/gated.out")" "" \
  "8. a gate closed with no valid counts verdict produces NOTHING on stdout"
assert_eq "$(grep -c "$PROBE_GATE" "$FIX/gated.err")" "1" \
  "8. ...and a diagnostic naming the gate on stderr instead"
assert_eq "$(grep -c "$PROBE_ROOT" "$FIX/gated.err")" "1" \
  "8. ...naming the withheld molecule too"


# ===== the kit's own database was not touched by any of the above =====
# Every bd call above is pinned to $RIG via PI_HARNESS_BEADS_DIR; this is
# the seam check that the pin actually held, not merely declared. Compares
# against the BEFORE counts captured at the top of this file, and checks
# the committed export the same way test/unit/beads.test.sh does -- content,
# not a row count, so an edit-in-place to an existing issue (which leaves
# the count unchanged) still goes red here.
#
# The AFTER values are grounded the same way the BEFORE values are (same
# kit_count/kit_count_grounded helpers, same >=300 closed / >=15 deferred floor): an unreadable
# database here must fail LOUDLY, not compare "" equal to an equally-
# unreadable BEFORE and pass. Grounding both ends is what makes this an
# assertion about the database being reachable AND unchanged, rather than
# just "whatever came back twice matched."
KIT_OPEN_AFTER="$(kit_count open)"; KIT_OPEN_AFTER_RC=$?
KIT_DEFERRED_AFTER="$(kit_count deferred)"; KIT_DEFERRED_AFTER_RC=$?
KIT_CLOSED_AFTER="$(kit_count closed)"; KIT_CLOSED_AFTER_RC=$?
assert_eq "$([ "$KIT_CLOSED_AFTER_RC" -eq 0 ] && kit_count_grounded closed "$KIT_CLOSED_AFTER" 300 || echo "unmeasurable(rc=$KIT_CLOSED_AFTER_RC)")" "measurable" \
  "the kit's own closed-issue count is still measurable after this suite (>= 300, not a silent-empty pass)"
assert_eq "$([ "$KIT_OPEN_AFTER_RC" -eq 0 ] && kit_count_grounded open "$KIT_OPEN_AFTER" 0 || echo "unmeasurable(rc=$KIT_OPEN_AFTER_RC)")" "measurable" \
  "the kit's own open-issue count is still measurable after this suite (a number read with rc 0)"
assert_eq "$KIT_CLOSED_AFTER" "$KIT_CLOSED_BEFORE" \
  "the kit's own closed-issue count is unchanged by this suite"
assert_eq "$([ "$KIT_DEFERRED_AFTER_RC" -eq 0 ] && kit_count_grounded deferred "$KIT_DEFERRED_AFTER" 15 || echo "unmeasurable(rc=$KIT_DEFERRED_AFTER_RC)")" "measurable" \
  "the kit's own deferred-issue count is still measurable after this suite (>= 15, not a silent-empty pass)"
assert_eq "$KIT_OPEN_AFTER" "$KIT_OPEN_BEFORE" \
  "the kit's own open-issue count is unchanged by this suite"
assert_eq "$KIT_DEFERRED_AFTER" "$KIT_DEFERRED_BEFORE" \
  "the kit's own deferred-issue count is unchanged by this suite"
assert_eq "$(export_board_state "$ROOT")" \
  "identical" "the kit's committed export is still byte-identical to its live database for the board (lane steps not gated)"

assert_summary
