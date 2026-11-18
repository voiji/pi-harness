#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"   # pins python3 so acct_json resolves regardless of cwd

# Canonicalized (cd + pwd -P), not the bare mktemp(1) output: on macOS,
# mktemp -d hands back a path under /var, itself a symlink to
# /private/var, which would otherwise be the ONLY logical/physical
# divergence in this file -- an accident of this platform, absent on
# Linux CI with a physical /tmp, where the assertions below would then
# pass vacuously no matter what lane_pin_find's `pwd -P` does. Removing
# that accident here means the symlink built just below is the only
# divergence left, on every platform.
FIXHOME="$(cd "$(mktemp -d)" && pwd -P)"; trap 'pi_harness_rm_wrapdir; rm -rf "$FIXHOME"' EXIT
export HOME="$FIXHOME"
export PI_HARNESS_TEST_AGENT_DIR="$FIXHOME/.pi/agent"
mkdir -p "$PI_HARNESS_TEST_AGENT_DIR" "$FIXHOME/.claude-work" "$FIXHOME/.claude-personal"
. "$ROOT/lib/accounts.sh"; . "$ROOT/lib/resolve.sh"

# Built by this test, not borrowed from the platform (see above): every
# lane that a pwd-P-sensitive assertion below reaches is created under
# "physical" and accessed only through "linked", so lane_pin_find's own
# `pwd -P` is what collapses the two -- exactly as
# test/unit/pi-acct.test.sh already does for the same reason.
mkdir -p "$FIXHOME/physical"
ln -s "$FIXHOME/physical" "$FIXHOME/linked"

# pdfleap-shaped lane file: 'export' prefix, and a sourced guard on the last
# line that must never execute. See spec fact 7.
LANE="$FIXHOME/linked/proj-lanea"; mkdir -p "$LANE/src/deep"
cat > "$LANE/.lane-env" <<EOF
export LANE=lanea
export E2E_PORT=3217
export LANE_ACCOUNT=work
export PS1="[lanea] \${PS1-}"
. $LANE/boom.sh
EOF
echo 'echo DETONATED > "$FIXHOME/boom.marker"' > "$LANE/boom.sh"

assert_eq "$(lane_pin_parse "$LANE/.lane-env")" "work" "parses the pdfleap 'export LANE_ACCOUNT=' form"
assert_eq "$([ -e "$FIXHOME/boom.marker" ] && echo yes || echo no)" "no" \
  "the lane file is parsed, never sourced"

printf 'LANE_ACCOUNT=personal\n' > "$FIXHOME/bare.env"
assert_eq "$(lane_pin_parse "$FIXHOME/bare.env")" "personal" "parses the bare form too"

printf 'LANE_ACCOUNT=../../etc\n' > "$FIXHOME/bad.env"
lane_pin_parse "$FIXHOME/bad.env" >/dev/null 2>&1
assert_status 2 $? "refuses path traversal in the pin"

printf 'LANE_ACCOUNT=work\nexport LANE_ACCOUNT=personal\n' > "$FIXHOME/dup.env"
lane_pin_parse "$FIXHOME/dup.env" >/dev/null 2>&1
assert_status 2 $? "two LANE_ACCOUNT lines is an error, not a coin flip"

# CRITICAL 1: an ambiguous nearest .lane-env must not let the walk fall
# through to a valid PARENT pin. Measured pre-fix: lane_pin_parse's rc=2
# (duplicate/malformed) was swallowed by `if lane_pin_parse ... ; then`
# in lib/resolve.sh, which only distinguishes "truthy" from "falsy" --
# rc=1 (absent) and rc=2 (ambiguous) both land in the else branch, so the
# walk kept climbing and resolved the parent's "work" pin instead:
# sentinel-shaped success for what spec lines 138, 139 and 229 all
# require to be a refusal.
mkdir -p "$FIXHOME/parent-pin/amb-lane/sub"
printf 'LANE_ACCOUNT=work\n' > "$FIXHOME/parent-pin/.lane-env"
printf 'LANE_ACCOUNT=work\nLANE_ACCOUNT=personal\n' > "$FIXHOME/parent-pin/amb-lane/.lane-env"
lane_pin_find "$FIXHOME/parent-pin/amb-lane/sub" >/dev/null 2>&1
assert_status 2 $? "an ambiguous nearest .lane-env propagates rc=2, never falls through to a parent pin"
resolve_account "$FIXHOME/parent-pin/amb-lane/sub" >/dev/null 2>&1
assert_status 78 $? "resolve_account maps an ambiguous nearest pin to exit 78, never the parent's account"

# Compared against the physical path: macOS mktemp hands back a path under
# /var, which is itself a symlink to /private/var, so $LANE is logical while
# lane_pin_find (pwd -P) returns physical. Resolving only the expected side
# keeps HOME itself unresolved-vs-physical, which is what makes the "stops
# before $HOME" assertion below able to fail if that walk bound regresses.
assert_eq "$(lane_pin_find "$LANE/src/deep")" "$(cd "$LANE" && pwd -P)/.lane-env" \
  "walks up from a nested subdirectory to the lane root"

# $HOME is an exclusive bound: a stray pin there must pin nothing.
printf 'LANE_ACCOUNT=work\n' > "$FIXHOME/.lane-env"
mkdir -p "$FIXHOME/loose"
lane_pin_find "$FIXHOME/loose" >/dev/null 2>&1
assert_status 1 $? "stops before \$HOME, so a stray home pin pins nothing"

printf 'personal\n' > "$PI_HARNESS_TEST_AGENT_DIR/account"
assert_eq "$(resolve_account "$LANE/src/deep" | cut -f1-2 | tr '\t' ' ')" "work lane" \
  "tier 1 beats tier 2"
assert_eq "$(resolve_account "$FIXHOME/loose" | cut -f1-2 | tr '\t' ' ')" "personal pointer" \
  "tier 2 wins when no pin applies"

# CRITICAL 2: the shim must validate the account DIRECTORY exists, not
# just that the name is well-formed. Measured pre-fix: a pointer or a
# lane pin naming a nonexistent account resolved successfully (sentinel
# ran, exit 0) -- spec:222 ("validates the directory") and spec:233
# ("fails closed") both require refusal. On the owner's real disk this
# caused `claude` to CREATE the ghost account directory.
mkdir -p "$FIXHOME/ghost-lane/sub"
printf 'LANE_ACCOUNT=ghost\n' > "$FIXHOME/ghost-lane/.lane-env"
resolve_account "$FIXHOME/ghost-lane/sub" >/dev/null 2>&1
assert_status 78 $? "tier 1 lane pin naming a nonexistent account directory fails closed"

printf 'typo\n' > "$PI_HARNESS_TEST_AGENT_DIR/account"
resolve_account "$FIXHOME/loose" >/dev/null 2>&1
assert_status 78 $? "tier 2 pointer naming a nonexistent account directory fails closed"

rm -f "$PI_HARNESS_TEST_AGENT_DIR/account"
resolve_account "$FIXHOME/loose" >/dev/null 2>&1
assert_status 78 $? "fails closed with EX_CONFIG, never falls back to ~/.claude"

# HOME unset entirely (not just unreachable) must still fail closed under
# set -u, never crash the caller. Drop the stray home pin first so an
# unbounded walk can't accidentally resolve through it.
rm -f "$FIXHOME/.lane-env"

# Buggy code aborts lane_pin_find at the $HOME line, before the walk ever
# runs; on this bash/platform the abort's exit status collapses to 1,
# indistinguishable by status alone from a clean "not found" (see fix
# report). What IS distinguishable: whether a pin sitting right there at
# $LANE actually gets found. With HOME unset, the walk bound is now the
# empty string (fix round 2, Finding 6), never equal to a physical path,
# so this is unaffected by wherever this script happens to be run from.
assert_eq "$(unset HOME; lane_pin_find "$LANE/src/deep" 2>/dev/null)" \
  "$(cd "$LANE" && pwd -P)/.lane-env" \
  "HOME unset: the walk still runs and finds the lane pin, rather than aborting before it"

# Finding 6: a pin placed ABOVE the current working directory must still be
# found when HOME is unset. Before the fix, "home" became whatever cwd
# was (cd "" is a no-op), so if cwd itself was the start directory, the
# walk's very first comparison (d != home) was already false and the loop
# never ran even once -- silently missing a pin one level up. Exercise
# this by actually cd-ing into the start directory for the call.
# lane_pin_find directly, not resolve_account: Finding 5's acct_dir guard
# makes resolve_account return 78 regardless of whether the walk itself
# works, which would mask this bug.
mkdir -p "$FIXHOME/linked/proj-laneb/nested"
printf 'LANE_ACCOUNT=personal\n' > "$FIXHOME/linked/proj-laneb/.lane-env"
FOUND="$(cd "$FIXHOME/linked/proj-laneb/nested" && unset HOME && lane_pin_find)"
assert_eq "$FOUND" "$(cd "$FIXHOME/linked/proj-laneb" && pwd -P)/.lane-env" \
  "HOME unset: a pin above cwd is found and the walk terminates, not masked by a cwd coincidence"

# resolve_account always reaches lane_pin_find through "pin=\$(lane_pin_find
# ...)", so a nounset abort inside it is already contained by that command
# substitution's own subshell boundary -- this assertion is a survival/
# fail-closed check, not a guard-discriminating one. See fix report.
( unset HOME; resolve_account "$FIXHOME/loose" >/dev/null 2>&1 )
assert_status 78 $? "HOME unset still fails closed with EX_CONFIG, never crashes the caller"

# Finding 5: an unset HOME must not let acct_dir hand back a root-anchored
# path (e.g. /.claude-work) that resolve_account would then accept as a
# real account. With a VALID pointer file present (so tier 2 would
# otherwise succeed), it must still fail closed.
printf 'work\n' > "$PI_HARNESS_TEST_AGENT_DIR/account"
( unset HOME; resolve_account "$FIXHOME/loose" >/dev/null 2>&1 )
assert_status 78 $? "HOME unset + valid pointer file: still fails closed, never a root-anchored dir"

# Finding 7: tier 2's default, ${PI_HARNESS_TEST_AGENT_DIR:-$HOME/.pi/agent}, only
# dereferences $HOME when PI_HARNESS_TEST_AGENT_DIR is unset -- the normal production
# case. With HOME also unset this must not throw a bash internal error; it
# must still exit exactly 78, with no "unbound variable" text reaching
# stderr.
ERR="$(unset HOME PI_HARNESS_TEST_AGENT_DIR; resolve_account "$FIXHOME/loose" 2>&1 >/dev/null)"
RC=$?
assert_status 78 "$RC" "HOME and PI_HARNESS_TEST_AGENT_DIR both unset: resolve_account exits 78, not a bash internal error"
assert_eq "$(printf '%s' "$ERR" | grep -c 'unbound variable')" "0" \
  "HOME and PI_HARNESS_TEST_AGENT_DIR both unset: no 'unbound variable' text on stderr"

# Fix round 1, Finding 1: PI_CODING_AGENT_DIR is pi's own real, documented
# override (`pi --help`: "Config directory, default ~/.pi/agent"). Before
# the fix, tier 2 only ever consulted this kit's own PI_HARNESS_TEST_AGENT_DIR or the
# ~/.pi/agent default -- so an operator who had set PI_CODING_AGENT_DIR to
# point pi somewhere else got a pointer file resolve_account read from a
# directory pi itself never opens. No error anywhere; just the wrong
# account, silently, exactly the shape of bug this kit exists to prevent.
CODING_DIR="$FIXHOME/custom-coding-agent-dir"; mkdir -p "$CODING_DIR"
printf 'work\n' > "$CODING_DIR/account"
# $PI_HARNESS_TEST_AGENT_DIR/account is deliberately set to a DIFFERENT account ("personal",
# left over from tier-1 setup, is wrong here too -- pin explicitly) than
# CODING_DIR's "work", so a buggy fallback that ignores PI_CODING_AGENT_DIR
# and reads $HOME/.pi/agent instead resolves a different name and this
# assertion goes red, rather than passing by coincidence on a stale pointer.
printf 'personal\n' > "$PI_HARNESS_TEST_AGENT_DIR/account"
assert_eq "$(unset PI_HARNESS_TEST_AGENT_DIR; export PI_CODING_AGENT_DIR="$CODING_DIR"; \
  resolve_account "$FIXHOME/loose" | cut -f1-2 | tr '\t' ' ')" \
  "work pointer" \
  "PI_HARNESS_TEST_AGENT_DIR unset: tier 2 reads the pointer from PI_CODING_AGENT_DIR, pi's own override"

# PI_HARNESS_TEST_AGENT_DIR, this kit's own test-only override, must still win when both
# are set -- the existing suites above all depend on this precedence.
assert_eq "$(PI_CODING_AGENT_DIR="$CODING_DIR" resolve_account "$FIXHOME/loose" | cut -f1-2 | tr '\t' ' ')" \
  "personal pointer" \
  "PI_HARNESS_TEST_AGENT_DIR wins over PI_CODING_AGENT_DIR when both are set"

# Item 6: PI_AGENT_DIR was this kit's OLD test-only override name, and
# nothing gated it to tests -- any operator or parent process with a
# stray PI_AGENT_DIR in its environment would have silently won over
# pi's own PI_CODING_AGENT_DIR (the same shape of bug the spec rejected
# for PI_ACCOUNT at lines 114-118). After the rename, a bare PI_AGENT_DIR
# must be completely inert: resolution proceeds via PI_CODING_AGENT_DIR
# (pi's real override) as if it were never set at all.
assert_eq "$(unset PI_HARNESS_TEST_AGENT_DIR; PI_AGENT_DIR=/nonexistent/bogus \
  PI_CODING_AGENT_DIR="$CODING_DIR" resolve_account "$FIXHOME/loose" | cut -f1-2 | tr '\t' ' ')" \
  "work pointer" \
  "stray PI_AGENT_DIR (the old override name) is inert; PI_CODING_AGENT_DIR still wins"

# Review finding 3: an unusable nearest pin, or a cwd the walk cannot
# start from, is a refusal (exit 78), never "no pin, try tier 2". The
# pointer below names a valid account, so the old code resolved it.
printf 'work\n' > "$PI_HARNESS_TEST_AGENT_DIR/account"
mkdir -p "$FIXHOME/locked-lane/sub"
printf 'LANE_ACCOUNT=personal\n' > "$FIXHOME/locked-lane/.lane-env"; chmod 000 "$FIXHOME/locked-lane/.lane-env"
lane_pin_parse "$FIXHOME/locked-lane/.lane-env" >/dev/null 2>&1
assert_status 2 $? "an unreadable .lane-env is an error (rc 2), not absent"
LOCKED="$(resolve_account "$FIXHOME/locked-lane/sub")"; LOCKED_RC=$?
assert_status 78 "$LOCKED_RC" "an unreadable nearest .lane-env exits 78, never falls through to the pointer"
assert_eq "$(resolve_failure_cause "$LOCKED" | grep -c 'cannot be read' || true)" "1" \
  "the cause names the unreadable pin, not 'malformed'"
assert_eq "$(resolve_failure_fix "$LOCKED" | grep -c 'readable' || true)" "1" \
  "the fix tells the operator to make the pin readable"
chmod 644 "$FIXHOME/locked-lane/.lane-env"

GONE="$FIXHOME/deleted-cwd/sub"
GONE_OUT="$(resolve_account "$GONE")"; GONE_RC=$?
assert_status 78 "$GONE_RC" "a cwd that cannot be resolved exits 78, never falls through to the pointer"
assert_eq "$(resolve_failure_cause "$GONE_OUT" | grep -cF "$GONE" || true)" "1" \
  "the cause names the unresolvable working directory"
rm -f "$PI_HARNESS_TEST_AGENT_DIR/account"

# Review finding 5: outside HOME the walk used to climb to just below /,
# reading .lane-env from directories other users can write (such as /tmp).
# It now stops at the first directory that is not ours or that others can
# write to. SHARED (mode 777) stands in for /tmp; a foreign OWNER cannot be
# built without root, so only the "others can write" half is fixtured.
OUTSIDE="$(mktemp -d)"; trap 'pi_harness_rm_wrapdir; rm -rf "$FIXHOME" "$OUTSIDE"' EXIT
SHARED="$OUTSIDE/shared"; mkdir -p "$SHARED/mylane/sub"; chmod 777 "$SHARED"
printf 'personal\n' > "$PI_HARNESS_TEST_AGENT_DIR/account"
printf 'LANE_ACCOUNT=work\n' > "$SHARED/.lane-env"          # planted by "another user"
assert_eq "$(resolve_account "$SHARED/mylane/sub" | cut -f1-2 | tr '\t' ' ')" "personal pointer" \
  "a pin planted in a directory others can write never switches the account"
printf 'LANE_ACCOUNT=work\nLANE_ACCOUNT=personal\n' > "$SHARED/.lane-env"
assert_eq "$(resolve_account "$SHARED/mylane/sub" | cut -f1-2 | tr '\t' ' ')" "personal pointer" \
  "an ambiguous pin planted in a directory others can write never blocks the lane"
# Positive control: our own lane inside the shared directory still pins.
printf 'LANE_ACCOUNT=work\n' > "$SHARED/mylane/.lane-env"
assert_eq "$(resolve_account "$SHARED/mylane/sub" | cut -f1-2 | tr '\t' ' ')" "work lane" \
  "a pin in our own directory below a shared one still applies"
chmod 755 "$SHARED"
# Group-writable counts as "others can write" too: a group member could
# plant the pin. (umask 022 makes lanes 755, so own lanes are unaffected.)
GSHARED="$OUTSIDE/gshared"; mkdir -p "$GSHARED/mylane/sub"; chmod 775 "$GSHARED"
printf 'LANE_ACCOUNT=work\n' > "$GSHARED/.lane-env"
assert_eq "$(resolve_account "$GSHARED/mylane/sub" | cut -f1-2 | tr '\t' ' ')" "personal pointer" \
  "a pin planted in a group-writable directory never switches the account"
chmod 755 "$GSHARED"
rm -f "$PI_HARNESS_TEST_AGENT_DIR/account"

# Review finding 9: the shim must refuse (exit 78) when PI_CODING_AGENT_DIR
# is relative, and name the variable, instead of reading a pointer from a
# directory relative to the lane.
# A valid pointer sits at the relative path under the caller's cwd, so
# the old code (which read it relative to cwd) returned 0, not 78.
mkdir -p "$FIXHOME/relcwd/rel/agent"; printf 'work\n' > "$FIXHOME/relcwd/rel/agent/account"
RELAGENT_OUT="$(cd "$FIXHOME/relcwd" && unset PI_HARNESS_TEST_AGENT_DIR; PI_CODING_AGENT_DIR='rel/agent' resolve_account "$FIXHOME/loose")"
RELAGENT_RC=$?
assert_status 78 "$RELAGENT_RC" "a relative PI_CODING_AGENT_DIR makes resolve_account exit 78"
assert_eq "$(resolve_failure_cause "$RELAGENT_OUT" | grep -c 'PI_CODING_AGENT_DIR' || true)" "1" \
  "the cause names PI_CODING_AGENT_DIR"
mkdir -p "$FIXHOME/.pi/tilde-res"; printf 'work\n' > "$FIXHOME/.pi/tilde-res/account"
assert_eq "$(unset PI_HARNESS_TEST_AGENT_DIR; PI_CODING_AGENT_DIR='~/.pi/tilde-res' resolve_account "$FIXHOME/loose" | cut -f1-2 | tr '\t' ' ')" \
  "work pointer" "a ~/ PI_CODING_AGENT_DIR finds the pointer where pi keeps it"

assert_summary
