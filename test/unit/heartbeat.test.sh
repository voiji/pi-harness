#!/usr/bin/env bash
# The sidecar is a TIMER, so this suite measures it with a fake bd and a
# 1-second interval rather than waiting on the real 300s lease TTL. What it
# asserts is the mechanism: that something other than the builder refreshes
# the lease, that it stops when told, and that it stops on its own when the
# issue leaves in_progress underneath it.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"
. "$ROOT/test/lib/wait.sh"

FIX="$(cd "$(mktemp -d)" && pwd -P)"
# A sidecar is a LIVE PROCESS holding a lease, worse to leak than a bare
# temp dir (test/lib/env.sh's own precedent: one leaked wrapdir per run,
# 1307 accumulated before anyone noticed). This trap does not trust timing
# or any single call to clean up -- it walks every pidfile this run dir
# ever held and kills whatever is still there, whether or not the suite
# got that far, then asserts (below, before assert_summary) that nothing
# survived -- a positive claim, not a hope.
HB_PIDS=""   # every pid this run started, captured at start time -- not
             # re-read from a pidfile later, because a pidfile going absent
             # (removed by stop, or by the sidecar itself on exit) is not
             # evidence the process is dead; it is evidence the FILE is gone.
cleanup_sidecars() {
  local pf pid
  for pf in "$FIX"/run/*.pid; do
    [ -f "$pf" ] || continue
    kill "$(cat "$pf" 2>/dev/null)" 2>/dev/null
    rm -f "$pf"
  done
  for pid in $HB_PIDS; do
    kill "$pid" 2>/dev/null
  done
}
trap 'cleanup_sidecars; pi_harness_rm_wrapdir; rm -rf "$FIX"' EXIT

# Put the fake bd first on PATH so lib/beads.sh's `bd` resolves to it.
BINDIR="$FIX/bin"; mkdir -p "$BINDIR"
cp "$ROOT/test/fixtures/fake-bd" "$BINDIR/bd"; chmod +x "$BINDIR/bd"
export PATH="$BINDIR:$PATH"
export FAKE_BD_LOG="$FIX/bd.log"
export FAKE_BD_STATUS="$FIX/status"
echo in_progress > "$FAKE_BD_STATUS"
export PI_HARNESS_RUN_DIR="$FIX/run"
export PI_HARNESS_HEARTBEAT_INTERVAL=1
export PI_HARNESS_HEARTBEAT_MAX=30

hb_count() { grep -c 'heartbeat' "$FAKE_BD_LOG" 2>/dev/null || echo 0; }

# --- the interval is inside the measured TTL ---
# Goes red when: the default interval creeps to or past the 300s lease TTL
# (fact 24), at which point the lease expires between refreshes and LOST
# fires on healthy work -- the pdfleap watchdog failure in a new costume.
. "$ROOT/lib/heartbeat.sh"
assert_eq "$([ "$HEARTBEAT_INTERVAL_DEFAULT" -lt 300 ] && echo inside || echo "outside($HEARTBEAT_INTERVAL_DEFAULT)")" \
  "inside" "the default heartbeat interval is inside the 300s lease TTL"

# --- the first heartbeat is immediate and synchronous ---
# Goes red when: start() backgrounds everything. The claim and the spawn are
# not atomic, so a step claimed for a spawn that then failed must have a
# lease that never advances -- which only works if the FIRST refresh happens
# before start() returns and any later one needs a live sidecar.
bash "$ROOT/bin/heartbeat" start hb-1 lane1 >/dev/null 2>&1
assert_status 0 $? "heartbeat start exits 0"
assert_eq "$([ "$(hb_count)" -ge 1 ] && echo beat || echo "none($(hb_count))")" "beat" \
  "start() heartbeats once immediately, before returning"
PIDFILE="$FIX/run/hb-1.pid"
assert_eq "$([ -f "$PIDFILE" ] && echo present || echo absent)" "present" \
  "start() records a pidfile"
HB1_PID="$(cat "$PIDFILE" 2>/dev/null)"; HB_PIDS="$HB_PIDS $HB1_PID"
assert_eq "$(kill -0 "$HB1_PID" 2>/dev/null && echo alive || echo dead)" "alive" \
  "the sidecar process is running"

# --- it keeps refreshing with no builder action ---
BEFORE="$(hb_count)"
wait_until_grows hb_count "$BEFORE" 10   # was a fixed `sleep 3`; returns at the first refresh
AFTER="$(hb_count)"
assert_eq "$([ "$AFTER" -gt "$BEFORE" ] && echo refreshed || echo "stalled($BEFORE->$AFTER)")" \
  "refreshed" "the sidecar refreshes the lease with no builder action"

# --- stop() stops it ---
bash "$ROOT/bin/heartbeat" stop hb-1 >/dev/null 2>&1
assert_status 0 $? "heartbeat stop exits 0"
sleep 2
S1="$(hb_count)"; sleep 2; S2="$(hb_count)"
assert_eq "$([ "$S1" = "$S2" ] && echo stopped || echo "still-beating($S1->$S2)")" \
  "stopped" "no heartbeats continue after stop"
assert_eq "$([ -f "$PIDFILE" ] && echo present || echo absent)" "absent" \
  "stop() removes the pidfile"
assert_status 0 "$(bash "$ROOT/bin/heartbeat" stop hb-nosuch >/dev/null 2>&1; echo $?)" \
  "stopping an absent sidecar is success, not an error"

# --- THE ORPHAN PATH: it exits on its own when the issue leaves in_progress ---
# Goes red when: the sidecar stops checking the issue's status. Without that
# check an orphaned sidecar -- one whose hub died, or whose issue another
# actor closed -- keeps a dead builder's lease alive indefinitely, and LOST
# can never fire.
echo in_progress > "$FAKE_BD_STATUS"
bash "$ROOT/bin/heartbeat" start hb-2 lane2 >/dev/null 2>&1
P2="$FIX/run/hb-2.pid"
HB2_PID="$(cat "$P2" 2>/dev/null)"; HB_PIDS="$HB_PIDS $HB2_PID"
assert_eq "$(kill -0 "$HB2_PID" 2>/dev/null && echo alive || echo dead)" "alive" \
  "the second sidecar is running"
echo closed > "$FAKE_BD_STATUS"   # another actor closes the issue underneath it
wait_until_dead "$HB2_PID" 10      # was a fixed `sleep 3`; MAX is 30, so only the status check can end it
assert_eq "$(kill -0 "$HB2_PID" 2>/dev/null && echo alive || echo exited)" \
  "exited" "the sidecar exits on its own once the issue leaves in_progress"

# --- THE WATCHDOG BOUND: it exits at HEARTBEAT_MAX even though the issue
# stays in_progress and bd keeps answering normally throughout ---
# Goes red when: the elapsed-time bound is removed or weakened. This is
# bound 2 from this file's own header, and it guards a DIFFERENT failure
# than bound 1 above: a builder that HANGS while its step's status never
# changes. Bound 1 cannot see this case at all, by design -- nothing here
# ever leaves in_progress -- which is exactly the production shape the
# pdfleap incident measured (a lane whose step silently ran long under
# load, with no status change for anything to catch). The status file is
# set once here and never touched again in this section, so a failure
# here can only be the timer, never a status flip.
echo in_progress > "$FAKE_BD_STATUS"
PI_HARNESS_HEARTBEAT_MAX=4 bash "$ROOT/bin/heartbeat" start hb-4 lane4 >/dev/null 2>&1
P4="$FIX/run/hb-4.pid"
HB4_PID="$(cat "$P4" 2>/dev/null)"; HB_PIDS="$HB_PIDS $HB4_PID"
sleep 1.5
assert_eq "$(kill -0 "$HB4_PID" 2>/dev/null && echo alive || echo dead)" "alive" \
  "the watchdog sidecar is still alive well before MAX, issue still in_progress"
wait_until_dead "$HB4_PID" 10   # was a fixed `sleep 4.5` (~6s since start); HEARTBEAT_MAX=4
            # with INTERVAL=1 ends it at ~4s. The suite-wide MAX is 30, so a
            # sidecar that ignored the MAX=4 override would still be alive at
            # this 10s deadline and the row would stay red.
assert_eq "$(kill -0 "$HB4_PID" 2>/dev/null && echo alive || echo exited)" \
  "exited" "the sidecar exits at HEARTBEAT_MAX even though the issue stayed in_progress throughout"
assert_eq "$(cat "$FAKE_BD_STATUS")" "in_progress" \
  "the status never changed during the watchdog window -- confirms MAX, not the status check, ended it"

# --- a refused first heartbeat is a hard failure ---
# Goes red when: start() swallows the refusal. Only the assignee may
# heartbeat (fact 14), so a refusal means this actor does not hold the lease
# -- dispatch must learn that and unclaim rather than spawn a phantom lane.
echo in_progress > "$FAKE_BD_STATUS"
FAKE_BD_HEARTBEAT_FAILS=1 bash "$ROOT/bin/heartbeat" start hb-3 lane3 >/dev/null 2>&1
assert_status 2 $? "start() exits 2 when the first heartbeat is refused"
assert_eq "$([ -f "$FIX/run/hb-3.pid" ] && echo present || echo absent)" "absent" \
  "a refused start leaves no sidecar behind"

# --- no sidecar or pidfile survives this suite ---
# A positive claim, not a hope: checked against the ACTUAL pids this run
# captured at start time (HB1_PID, HB2_PID), never against a re-read of the
# pidfile -- a pidfile being gone is evidence the FILE was removed (by
# stop(), or by the sidecar itself on exit), not evidence the PROCESS died.
# `kill -0 ""` on an absent pidfile would silently read as "dead" either
# way, which is exactly the false-positive this pair exists to rule out.
assert_eq "$(kill -0 "$HB1_PID" 2>/dev/null && echo alive || echo dead)" "dead" \
  "hb-1's sidecar process is not running by suite end"
assert_eq "$(kill -0 "$HB2_PID" 2>/dev/null && echo alive || echo dead)" "dead" \
  "hb-2's sidecar process is not running by suite end"
assert_eq "$(kill -0 "$HB4_PID" 2>/dev/null && echo alive || echo dead)" "dead" \
  "hb-4's watchdog-bound sidecar is not running by suite end"
assert_eq "$(ls "$FIX/run"/*.pid 2>/dev/null | wc -l | tr -d ' ')" "0" \
  "no heartbeat pidfile remains in the run dir"

assert_summary
