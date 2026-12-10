#!/usr/bin/env bash
# A fixed account: the claude-acct provider starts the shim as claude-for-pi@<name>.
# resolve_fixed_account checks the name against a lane pin (the pointer is not
# used), and the shim asks limitswap only to record the account (--keep).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"

FIXHOME="$(cd "$(mktemp -d)" && pwd -P)"; trap 'pi_harness_rm_wrapdir; rm -rf "$FIXHOME"' EXIT
export HOME="$FIXHOME"
export PI_HARNESS_TEST_AGENT_DIR="$FIXHOME/.pi/agent"
mkdir -p "$PI_HARNESS_TEST_AGENT_DIR" "$FIXHOME/.claude-work" "$FIXHOME/.claude-personal" \
  "$FIXHOME/free" "$FIXHOME/workpin/sub" "$FIXHOME/bin"
printf 'personal\n' > "$PI_HARNESS_TEST_AGENT_DIR/account"
printf 'LANE_ACCOUNT=work\n' > "$FIXHOME/workpin/.lane-env"
. "$ROOT/lib/accounts.sh"; . "$ROOT/lib/resolve.sh"

# 1. resolve_fixed_account
out() { resolve_fixed_account "$@"; echo "rc=$?"; }
assert_eq "$(out "$FIXHOME/free" work)" "$(printf 'work\tfixed\t-\nrc=0')" \
  "no pin: the fixed account wins over the pointer (personal)"
assert_eq "$(out "$FIXHOME/workpin/sub" work | tail -1)" "rc=0" "a pin to the same account is fine"
assert_eq "$(out "$FIXHOME/workpin/sub" personal)" \
  "$(printf 'FIXED_PIN_CONFLICT\tpersonal\twork\t%s\nrc=78' "$FIXHOME/workpin/.lane-env")" \
  "a pin to another account refuses with exit 78"
assert_eq "$(out "$FIXHOME/free" ghost | cut -f1)" "$(printf 'FIXED_ACCOUNT_MISSING_DIR\nrc=78')" \
  "a fixed account with no folder refuses with exit 78"
assert_eq "$(resolve_failure_cause "$(printf 'FIXED_PIN_CONFLICT\tpersonal\twork\t/p/.lane-env')" | grep -c 'personal.*work')" "1" \
  "the cause line names both accounts"
assert_eq "$(resolve_failure_fix "$(printf 'FIXED_PIN_CONFLICT\tpersonal\twork\t/p/.lane-env')" | grep -c 'claude-acct/work/')" "1" \
  "the fix line names the model form for the pinned account"
assert_eq "$(resolve_failure_fix "$(printf 'FIXED_ACCOUNT_MISSING_DIR\tghost\t/h/.claude-ghost')" | grep -c '"ghost"')" "1" \
  "the fix line for a missing account names it"

# 2. The shim, started through a claude-for-pi@<name> link
cat > "$FIXHOME/bin/limitswap" <<'STUB'
#!/bin/sh
printf '%s\n' "$@" > "$LIMITSWAP_ARGS"
STUB
chmod +x "$FIXHOME/bin/limitswap" "$ROOT/test/fixtures/fake-claude"
ln -s "$ROOT/bin/claude-for-pi" "$FIXHOME/bin/claude-for-pi@work"
shim() { # <cwd> <shim path> -> the fake claude's environment on stdout
  (cd "$1" && PI_HARNESS_CLAUDE_BIN="$ROOT/test/fixtures/fake-claude" LIMITSWAP_ARGS="$FIXHOME/args" \
    PATH="$FIXHOME/bin:$PATH" bash "$2" 2>"$FIXHOME/stderr"; echo "rc=$?")
}
rm -f "$FIXHOME/args"
OUT="$(shim "$FIXHOME/free" "$FIXHOME/bin/claude-for-pi@work")"
assert_eq "$(printf '%s\n' "$OUT" | grep -c "^CLAUDE_CONFIG_DIR=$FIXHOME/.claude-work\$")" "1" \
  "claude-for-pi@work runs claude on ~/.claude-work (the pointer says personal)"
assert_eq "$(grep -cx -- '--keep' "$FIXHOME/args" 2>/dev/null)" "1" "...and passes --keep to limitswap pick"
assert_eq "$(grep -A1 -x -- '--config-dir' "$FIXHOME/args" 2>/dev/null | tail -1)" "$FIXHOME/.claude-work" \
  "...with the folder of the fixed account"

rm -f "$FIXHOME/args"
OUT="$(shim "$FIXHOME/free" "$ROOT/bin/claude-for-pi")"
assert_eq "$(grep -cx -- '--keep' "$FIXHOME/args" 2>/dev/null)" "0" "plain claude-for-pi passes no --keep"
assert_eq "$(printf '%s\n' "$OUT" | grep -c "^CLAUDE_CONFIG_DIR=$FIXHOME/.claude-personal\$")" "1" \
  "...and still follows the pointer"

rm -f "$FIXHOME/args"
ln -s "$ROOT/bin/claude-for-pi" "$FIXHOME/bin/claude-for-pi@personal"
OUT="$(shim "$FIXHOME/workpin/sub" "$FIXHOME/bin/claude-for-pi@personal")"
assert_eq "$(printf '%s\n' "$OUT" | tail -1)" "rc=78" "claude-for-pi@personal in a folder pinned to work exits 78"
assert_eq "$(grep -c 'claude-acct/work/' "$FIXHOME/stderr")" "1" \
  "...and its fix line names the model form for the pinned account"
assert_eq "$([ -e "$FIXHOME/args" ] && echo called || echo not-called)" "not-called" "...without asking limitswap"

assert_summary
