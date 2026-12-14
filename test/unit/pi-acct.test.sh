#!/usr/bin/env bash
# Hermetic: HOME is redirected to a fixture tree, so no real account is touched.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"   # pins python3 so acct_json resolves regardless of cwd

FIXHOME="$(mktemp -d)"; trap 'pi_harness_rm_wrapdir; rm -rf "$FIXHOME"' EXIT
export HOME="$FIXHOME"; export PI_HARNESS_TEST_AGENT_DIR="$FIXHOME/.pi/agent"
mkdir -p "$PI_HARNESS_TEST_AGENT_DIR" "$FIXHOME/.claude-work" "$FIXHOME/physical/lane/sub"
# The lane tree is reached only through this symlink, so the logical vs
# physical divergence lane_pin_find's `pwd -P` must resolve is built by
# this test, not borrowed from whatever mktemp -d happens to hand back on
# this platform (macOS: /var -> /private/var; elsewhere: no divergence at
# all, which would make the assertion below pass by accident, not by
# testing anything). See test/unit/resolve.test.sh for the same concern.
ln -s "$FIXHOME/physical" "$FIXHOME/linked"

# Stub the login probe so this test stays offline and deterministic. Same
# technique as test/unit/accounts.test.sh: a fake `claude` placed first on
# PATH, never the real binary.
STUB="$FIXHOME/stub"; mkdir -p "$STUB"
cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
if [ -n "${CLAUDE_CODE_OAUTH_TOKEN-}" ]; then
  echo '{"loggedIn":true,"orgName":"TOKEN","projectsDirectory":""}'; exit 0
fi
case "$CLAUDE_CONFIG_DIR" in
  *-work) echo '{"loggedIn":true,"orgName":"Acme","projectsDirectory":"/shared/projects"}';;
  *)      echo '{"loggedIn":false,"orgName":"","projectsDirectory":""}';;
esac
EOF
chmod +x "$STUB/claude"

# Decoy claude placed earlier than the rest of the inherited PATH (but
# after the stub). If pi-acct ever stopped putting the stub unambiguously
# first -- e.g. a future edit appends instead of prepends -- this decoy
# would answer instead and every assertion below that expects "Acme" (not
# "DECOY") would go red, rather than the test quietly depending on whether
# a real `claude` happens to exist elsewhere on this machine's PATH.
DECOY="$FIXHOME/decoy"; mkdir -p "$DECOY"
cat > "$DECOY/claude" <<'EOF'
#!/usr/bin/env bash
echo '{"loggedIn":true,"orgName":"DECOY","projectsDirectory":"/decoy"}'
EOF
chmod +x "$DECOY/claude"
export PATH="$STUB:$DECOY:$PATH"

bash "$ROOT/bin/pi-acct" set work
assert_status 0 $? "set accepts a logged-in account"
assert_eq "$(cat "$PI_HARNESS_TEST_AGENT_DIR/account")" "work" "set writes the pointer"

mkdir -p "$FIXHOME/.claude-stale"
bash "$ROOT/bin/pi-acct" set stale >/dev/null 2>&1
assert_status 1 $? "set refuses an account whose directory exists but is logged out"
assert_eq "$(cat "$PI_HARNESS_TEST_AGENT_DIR/account")" "work" "a refused set leaves the pointer untouched"

# Review finding 1b, end to end: an exported token must not get a
# logged-out account past the gate, because the shim strips that token.
CLAUDE_CODE_OAUTH_TOKEN=sk-leak bash "$ROOT/bin/pi-acct" set stale >/dev/null 2>&1
assert_status 1 $? "set refuses a logged-out account even with CLAUDE_CODE_OAUTH_TOKEN exported"
assert_eq "$(cat "$PI_HARNESS_TEST_AGENT_DIR/account")" "work" "the token-assisted set leaves the pointer untouched"

# Restore a known-good pointer directly (bypassing cmd_set, so this does
# not depend on `set` working correctly) so that a mutation corrupting
# the pointer during the refusal path above is caught by the assertion
# right above, alone -- not smeared across "get reports the resolved
# name" below. Without this, nothing re-establishes the pointer between
# the two checks, so any corruption the first one sees is still there
# when the second one reads it, and a single red run can't say which
# property actually broke.
printf 'work\n' > "$PI_HARNESS_TEST_AGENT_DIR/account"

# Review finding 2: a pointer write that fails must not print success or
# exit 0. Case A: the agent dir cannot be created (parent read-only).
ROPARENT="$FIXHOME/roparent"; mkdir -p "$ROPARENT"; chmod 555 "$ROPARENT"
RO_OUT="$(PI_HARNESS_TEST_AGENT_DIR="$ROPARENT/agent" bash "$ROOT/bin/pi-acct" set work 2>/dev/null)"
RO_RC=$?
assert_eq "$([ "$RO_RC" -ne 0 ] && echo nonzero || echo zero)" "nonzero" \
  "set exits nonzero when the agent dir cannot be created"
assert_eq "$(printf '%s\n' "$RO_OUT" | grep -c '^active account:' || true)" "0" \
  "set prints no success line when the agent dir cannot be created"
# Case B: the agent dir exists but is read-only; the old pointer stays.
ROAGENT="$FIXHOME/roagent"; mkdir -p "$ROAGENT"; printf 'personal\n' > "$ROAGENT/account"; chmod 555 "$ROAGENT"
RO_OUT="$(PI_HARNESS_TEST_AGENT_DIR="$ROAGENT" bash "$ROOT/bin/pi-acct" set work 2>/dev/null)"
RO_RC=$?
assert_eq "$([ "$RO_RC" -ne 0 ] && echo nonzero || echo zero)" "nonzero" \
  "set exits nonzero when the pointer cannot be written"
assert_eq "$(printf '%s\n' "$RO_OUT" | grep -c '^active account:' || true)" "0" \
  "set prints no success line when the pointer cannot be written"
assert_eq "$(cat "$ROAGENT/account")" "personal" "a failed write leaves the old pointer in place"
chmod 755 "$ROPARENT" "$ROAGENT"   # let the EXIT trap remove them

bash "$ROOT/bin/pi-acct" set default >/dev/null 2>&1
assert_status 1 $? "set refuses the name 'default'"

assert_eq "$(cd "$FIXHOME/linked/lane" && bash "$ROOT/bin/pi-acct" get | cut -d' ' -f1)" "work" \
  "get reports the resolved name"
assert_eq "$(cd "$FIXHOME/linked/lane" && bash "$ROOT/bin/pi-acct" get | grep -c 'tier: pointer')" "1" \
  "get names the tier that decided"

printf 'export LANE_ACCOUNT=work\n' > "$FIXHOME/linked/lane/.lane-env"
# lane_pin_find resolves with pwd -P (physical); the expected side is
# resolved through the physical tree directly (never through the
# "linked" symlink, and with its own pwd -P in case $FIXHOME itself sits
# under a further symlink) so the comparison is exact regardless of
# platform (see test/unit/resolve.test.sh for the same technique).
assert_eq "$(cd "$FIXHOME/linked/lane/sub" && bash "$ROOT/bin/pi-acct" get | grep -c "$(cd "$FIXHOME/physical/lane" && pwd -P)/.lane-env")" "1" \
  "get prints the .lane-env path it used, so a stale parent pin is visible"

assert_eq "$(bash "$ROOT/bin/pi-acct" status | grep -c '^work .*Acme')" "1" \
  "status reports org per account"

# cmd_get must share claude-for-pi's cause/fix composer (one fact, one
# place) rather than its own hardcoded "try: pi-acct set <name>" guess --
# that guess is exactly what sent the reviewer in a circle on an
# ambiguous pin (tier 1 always beats tier 2, so repointing never helps).
mkdir -p "$FIXHOME/linked/amb/sub"
printf 'LANE_ACCOUNT=work\nLANE_ACCOUNT=personal\n' > "$FIXHOME/linked/amb/.lane-env"
AMBGET_ERR="$(cd "$FIXHOME/linked/amb/sub" && bash "$ROOT/bin/pi-acct" get 2>&1 >/dev/null)"
AMBGET_RC=$?
assert_eq "$([ "$AMBGET_RC" -eq 78 ] && \
             printf '%s' "$AMBGET_ERR" | grep -qF "$(cd "$FIXHOME/physical/amb" && pwd -P)/.lane-env" && \
             printf '%s' "$AMBGET_ERR" | grep -qF 'declares LANE_ACCOUNT more than once' && \
             ! printf '%s' "$AMBGET_ERR" | grep -qF 'pi-acct set' && \
             echo ok || echo FAIL)" "ok" \
  "cause (b) via pi-acct get: exit 78, message names the real .lane-env file through the shared composer, never suggests pi-acct set"

# pi-acct run <name>: one pi session on claude-acct/<name>/<model>. A fake pi
# on PATH writes its arguments, one per line, so each case sees exactly what
# would start, and a refused run is proven by the file not existing.
cat > "$STUB/pi" <<'EOF2'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$PI_ARGS"
EOF2
chmod +x "$STUB/pi"
export PI_ARGS="$FIXHOME/pi-args"
SETTINGS="$PI_HARNESS_TEST_AGENT_DIR/settings.json"
printf '{"defaultProvider":"claude-acct","defaultModel":"auto/claude-sonnet-5-5"}\n' > "$SETTINGS"
printf 'personal\n' > "$PI_HARNESS_TEST_AGENT_DIR/account"
runacct() { rm -f "$PI_ARGS"; (cd "${RUNDIR:-$FIXHOME}" && bash "$ROOT/bin/pi-acct" run "$@"); }
started() { [ -f "$PI_ARGS" ] && echo started || echo "not started"; }

runacct work --thinking high "two words" >/dev/null 2>&1
assert_status 0 $? "run starts pi for a logged-in account"
assert_eq "$(cat "$PI_ARGS" 2>/dev/null)" "$(printf '%s\n' --model claude-acct/work/claude-sonnet-5-5 --thinking high 'two words')" \
  "run passes the startup model on the named account, then the other arguments unchanged"
assert_eq "$(cat "$PI_HARNESS_TEST_AGENT_DIR/account")" "personal" "run leaves the pointer unchanged"

runacct work >/dev/null 2>&1
assert_eq "$(cat "$PI_ARGS" 2>/dev/null)" "$(printf '%s\n' --model claude-acct/work/claude-sonnet-5-5)" \
  "run with no further arguments starts pi with the model alone"

runacct work --model claude-haiku-5-5 -p hi >/dev/null 2>&1
assert_eq "$(cat "$PI_ARGS" 2>/dev/null)" "$(printf '%s\n' --model claude-acct/work/claude-haiku-5-5 -p hi)" \
  "run --model <id> picks the model on the named account"
runacct work --model=claude-haiku-5-5 >/dev/null 2>&1
assert_eq "$(head -2 "$PI_ARGS" 2>/dev/null | tail -1)" "claude-acct/work/claude-haiku-5-5" "run accepts --model=<id> too"

runacct work --model claude-acct/personal/claude-haiku-5-5 >/dev/null 2>&1
assert_status 2 $? "run refuses a model that names a provider or an account"
assert_eq "$(started)" "not started" "the refused model starts no pi"

runacct stale >/dev/null 2>&1
assert_status 1 $? "run refuses a logged-out account"
assert_eq "$(started)" "not started" "the logged-out account starts no pi"
runacct nosuch >/dev/null 2>&1
assert_status 1 $? "run refuses an account with no folder"
assert_eq "$(started)" "not started" "the unknown account starts no pi"

mkdir -p "$FIXHOME/linked/plane/sub"
printf 'export LANE_ACCOUNT=personal\n' > "$FIXHOME/linked/plane/.lane-env"
PIN_ERR="$(RUNDIR="$FIXHOME/linked/plane/sub" runacct work 2>&1 >/dev/null)"
assert_status 78 $? "run refuses an account that the folder's lane pin contradicts"
assert_eq "$(started)" "not started" "the contradicted pin starts no pi"
assert_eq "$(printf '%s' "$PIN_ERR" | grep -cF "$(cd "$FIXHOME/physical/plane" && pwd -P)/.lane-env")" "1" \
  "the refusal names the pin file that contradicts the account"
RUNDIR="$FIXHOME/linked/lane/sub" runacct work >/dev/null 2>&1
assert_eq "$(started)" "started" "run starts pi in a lane pinned to the same account"

printf '{"defaultProvider":"google","defaultModel":"gemini-4-argon"}\n' > "$SETTINGS"
runacct work >/dev/null 2>&1
assert_status 2 $? "run with no --model refuses when the startup model is not a Claude model"
assert_eq "$(started)" "not started" "the non-Claude startup model starts no pi"
runacct work --model claude-opus-5-5 >/dev/null 2>&1
assert_eq "$(head -2 "$PI_ARGS" 2>/dev/null | tail -1)" "claude-acct/work/claude-opus-5-5" \
  "run --model works whatever the startup model is"

# Review finding 6: pi-acct must work when it is symlinked onto PATH
# (e.g. ~/.local/bin/pi-acct), the way claude-for-pi already does. Both a
# relative and an absolute symlink, through a second symlink hop.
LINKBIN="$FIXHOME/linkbin"; mkdir -p "$LINKBIN" "$FIXHOME/hop"
ln -s "$ROOT/bin/pi-acct" "$FIXHOME/hop/pi-acct"
ln -s ../hop/pi-acct "$LINKBIN/pi-acct"
printf 'work\n' > "$PI_HARNESS_TEST_AGENT_DIR/account"
assert_eq "$(cd "$FIXHOME" && "$LINKBIN/pi-acct" get 2>&1 | cut -d' ' -f1)" "work" \
  "pi-acct reached through a chain of symlinks still finds lib/"

# The block that locates lib/ cannot live in lib/ (it is what finds lib/),
# so it is the one copy kept in both commands. Keep the two identical.
selfblock() { sed -n '/^SELF="\${BASH_SOURCE\[0\]}"$/,/^HERE=/p' "$1"; }
assert_eq "$([ -n "$(selfblock "$ROOT/bin/pi-acct")" ] && \
  [ "$(selfblock "$ROOT/bin/pi-acct")" = "$(selfblock "$ROOT/bin/claude-for-pi")" ] && echo same || echo differ)" \
  "same" "pi-acct and claude-for-pi locate lib/ with the identical block"

# The list of commands carrying this block is derived from bin/'s own
# contents, not hand-kept: every later task (verdict, heartbeat, lanes, ...)
# adds a new file under bin/, and that file is pinned by this loop the
# moment it exists -- without anyone having to remember to extend a list
# here. One fact, N places: pin every copy, or the next command to be
# symlinked gets a hand-written variant that is subtly wrong -- which is
# how bin/lane, bin/board and bin/dispatch shipped with no resolution at
# all while pi-acct had it, and how bin/parked would have shipped unpinned
# if this loop had stayed a hand-typed list. Non-emptiness is asserted
# first: selfblock on a file with no block returns "", and "" = "" would
# otherwise read as agreement.
REF="$(selfblock "$ROOT/bin/pi-acct")"
for f in "$ROOT"/bin/*; do
  b="$(basename "$f")"
  [ "$b" = "pi-acct" ] && continue
  assert_eq "$([ -n "$(selfblock "$f")" ] && echo present || echo absent)" "present" \
    "bin/$b carries a lib-locating SELF block at all"
  assert_eq "$([ "$(selfblock "$f")" = "$REF" ] && echo same || echo differ)" "same" \
    "bin/$b locates lib/ with the same block as pi-acct"
done

assert_summary
