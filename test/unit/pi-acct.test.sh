#!/usr/bin/env bash
# Hermetic: HOME is redirected to a fixture tree, so no real account is touched.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"

FIXHOME="$(mktemp -d)"; trap 'rm -rf "$FIXHOME"' EXIT
export HOME="$FIXHOME"; export PI_AGENT_DIR="$FIXHOME/.pi/agent"
mkdir -p "$PI_AGENT_DIR" "$FIXHOME/.claude-work" "$FIXHOME/lane/sub"

# Stub the login probe so this test stays offline and deterministic. Same
# technique as test/unit/accounts.test.sh: a fake `claude` placed first on
# PATH, never the real binary.
STUB="$FIXHOME/stub"; mkdir -p "$STUB"
cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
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
assert_eq "$(cat "$PI_AGENT_DIR/account")" "work" "set writes the pointer"

mkdir -p "$FIXHOME/.claude-stale"
bash "$ROOT/bin/pi-acct" set stale >/dev/null 2>&1
assert_status 1 $? "set refuses an account whose directory exists but is logged out"
assert_eq "$(cat "$PI_AGENT_DIR/account")" "work" "a refused set leaves the pointer untouched"

bash "$ROOT/bin/pi-acct" set default >/dev/null 2>&1
assert_status 1 $? "set refuses the name 'default'"

assert_eq "$(cd "$FIXHOME/lane" && bash "$ROOT/bin/pi-acct" get | cut -d' ' -f1)" "work" \
  "get reports the resolved name"
assert_eq "$(cd "$FIXHOME/lane" && bash "$ROOT/bin/pi-acct" get | grep -c 'tier: pointer')" "1" \
  "get names the tier that decided"

printf 'export LANE_ACCOUNT=work\n' > "$FIXHOME/lane/.lane-env"
# lane_pin_find resolves with pwd -P (physical); mktemp -d can hand back a
# logical path (e.g. /var -> /private/var on macOS), so the expected side
# is resolved the same way instead of compared against $FIXHOME verbatim
# (see test/unit/resolve.test.sh for the same technique).
assert_eq "$(cd "$FIXHOME/lane/sub" && bash "$ROOT/bin/pi-acct" get | grep -c "$(cd "$FIXHOME/lane" && pwd -P)/.lane-env")" "1" \
  "get prints the .lane-env path it used, so a stale parent pin is visible"

assert_eq "$(bash "$ROOT/bin/pi-acct" status | grep -c '^work .*Acme')" "1" \
  "status reports org per account"

assert_summary
