#!/usr/bin/env bash
# bin/record: a builder's facts and rulings land in the kit's database, from a
# cwd inside another repository that has a database of its own.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"
FIX="$(mktemp -d)"; trap 'pi_harness_rm_wrapdir; rm -rf "$FIX"' EXIT

rig() { # <dir> <prefix>
  mkdir -p "$1" && ( cd "$1" && git init -q . && git config user.email r@e.com && git config user.name r \
    && bd init --prefix "$2" >/dev/null 2>&1 )
}
rig "$FIX/kit" kit & rig "$FIX/proj" proj & wait
export PI_HARNESS_BEADS_DIR="$FIX/kit"
. "$ROOT/lib/beads.sh"
ISSUE="$(beads_hub q "a lane step")"

# Goes red when: bin/record follows the cwd (bd walks up from it) instead of
# the kit's database, or stops passing the actor.
cd "$FIX/proj" || exit 1
bash "$ROOT/bin/record" builder remember --key lane-fact "measured: 7 of 9 on the slow path" >/dev/null 2>&1
assert_status 0 $? "record remember exits 0 from a cwd inside another repository"
assert_eq "$(bash "$ROOT/bin/record" builder recall lane-fact 2>/dev/null)" "measured: 7 of 9 on the slow path" \
  "the fact is recalled from the kit's database"
assert_eq "$(bd recall lane-fact 2>/dev/null | grep -c 'slow path')" "0" \
  "a bare bd in that cwd (the repository's database) does not hold the fact"
bash "$ROOT/bin/record" builder note "$ISSUE" "ruling: the slow path stays, see report" >/dev/null 2>&1
assert_status 0 $? "record note exits 0 on a kit issue from the other repository"
assert_eq "$(beads_hub show "$ISSUE" --json | python3 -c 'import json,sys; d=json.load(sys.stdin); r=d[0] if isinstance(d,list) else d; print(r.get("notes") or "")')" \
  "ruling: the slow path stays, see report" "the note lands on the kit's issue"

# Goes red when: record turns into a general bd door (close, update, defer).
bash "$ROOT/bin/record" builder close "$ISSUE" >/dev/null 2>&1
assert_status 2 $? "record refuses a verb outside remember, recall, memories, note"
assert_eq "$(beads_issue_status "$ISSUE")" "open" "...and the issue is untouched"
bash "$ROOT/bin/record" "" remember x >/dev/null 2>&1
assert_eq "$([ $? -ne 0 ] && echo refused || echo ran)" "refused" "record refuses an empty actor"

assert_summary
