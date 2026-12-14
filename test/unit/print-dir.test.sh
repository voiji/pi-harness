#!/usr/bin/env bash
# claude-for-pi --print-dir: the account decision without starting claude.
# extensions/claude-acct.ts calls it for each request on pi-claude-bridge and
# passes line 1 as CLAUDE_CONFIG_DIR and each "-NAME" line as a removed variable.
# limitswap is a stub here; its own tests live in the limitswap repo.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"

FIX="$(mktemp -d)"; trap 'pi_harness_rm_wrapdir; rm -rf "$FIX"' EXIT
H="$FIX/home"; mkdir -p "$FIX/bin" "$H/.pi/agent" "$H/.claude-work" "$H/.claude-personal" "$H/work"
printf 'work\n' > "$H/.pi/agent/account"
chmod +x "$ROOT/test/fixtures/fake-claude"
# The stub records its arguments and answers with $LIMITSWAP_PICK (or the folder it got).
cat > "$FIX/bin/limitswap" <<'STUB'
#!/bin/sh
printf '%s\n' "$@" > "$LIMITSWAP_ARGS"
dir=""; prev=""
for a in "$@"; do [ "$prev" = "--config-dir" ] && dir="$a"; prev="$a"; done
printf '%s\n' "${LIMITSWAP_PICK:-$dir}"
STUB
chmod +x "$FIX/bin/limitswap"

pd() { (cd "$H/work" && env HOME="$H" PI_HARNESS_TEST_AGENT_DIR="$H/.pi/agent" \
  PI_HARNESS_CLAUDE_BIN="$ROOT/test/fixtures/fake-claude" LIMITSWAP_ARGS="$FIX/args" \
  PATH="$FIX/bin:$PATH" "$@" bash "$ROOT/bin/claude-for-pi" --print-dir ${PD_ARGS:-}); }

# Goes red when: --print-dir starts claude, resolves another folder than the shim
# would, or drops the Pi process ID limitswap's Pi hooks need.
OUT="$(PD_ARGS="--record-pid 4242" pd)"; rc=$?
assert_status 0 "$rc" "print-dir: exits 0 for a resolved account"
assert_eq "$(printf '%s\n' "$OUT" | head -1)" "$H/.claude-work" "print-dir: line 1 is the resolved account's folder"
assert_eq "$(printf '%s\n' "$OUT" | grep -c 'PI_HARNESS_SENTINEL')" "0" "print-dir: claude is not started"
assert_eq "$(grep -A1 -x -- '--record-pid' "$FIX/args" | tail -1)" "4242" "print-dir: limitswap records the given Pi process ID"

# Goes red when: a limitswap switch does not reach the caller.
OUT="$(PD_ARGS="--record-pid 4242" pd LIMITSWAP_PICK="$H/.claude-personal")"
assert_eq "$(printf '%s\n' "$OUT" | head -1)" "$H/.claude-personal" "print-dir: the folder limitswap picks is printed"

# Goes red when: a fixed account can move, or an unknown one falls back.
OUT="$(PD_ARGS="--account personal --record-pid 4242" pd LIMITSWAP_PICK="$H/.claude-work")"
assert_eq "$(printf '%s\n' "$OUT" | head -1)" "$H/.claude-personal" "print-dir --account: a fixed account stays"
assert_eq "$(grep -cx -- '--keep' "$FIX/args")" "1" "print-dir --account: limitswap only records it (--keep)"
OUT="$(PD_ARGS="--account ghost" pd 2>&1)"; rc=$?
assert_status 78 "$rc" "print-dir --account: an account with no folder exits 78"
OUT="$(PD_ARGS="--bogus" pd 2>&1)"; rc=$?
assert_status 2 "$rc" "print-dir: an unknown option exits 2"

# Goes red when: a credential or billing variable is not listed for removal, or
# configuration the child needs is.
OUT="$(PD_ARGS="--record-pid 4242" pd ANTHROPIC_API_KEY=sk-leak CLAUDE_CODE_OAUTH_TOKEN=t NODE_OPTIONS=--inspect \
  CLAUDE_AGENT_SDK_CLIENT_APP=x MAX_MCP_OUTPUT_TOKENS=1 CLAUDE_CONFIG_DIR=/wrong)"
removed="$(printf '%s\n' "$OUT" | sed -n 's/^-//p' | sort | tr '\n' ' ')"
for v in ANTHROPIC_API_KEY CLAUDE_CODE_OAUTH_TOKEN NODE_OPTIONS; do
  assert_eq "$(printf ' %s' "$removed" | grep -c " $v ")" "1" "print-dir: $v is listed for removal"
done
for v in CLAUDE_AGENT_SDK_CLIENT_APP MAX_MCP_OUTPUT_TOKENS HOME PATH CLAUDE_CONFIG_DIR; do
  assert_eq "$(printf ' %s' "$removed" | grep -c " $v ")" "0" "print-dir: $v is kept"
done
assert_eq "$(printf '%s\n' "$OUT" | head -1)" "$H/.claude-work" "print-dir: an inherited CLAUDE_CONFIG_DIR does not pick the account"

assert_summary
