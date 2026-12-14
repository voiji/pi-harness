#!/usr/bin/env bash
# bin/claude-for-pi: the account decision and the variables it tells the caller
# to remove. extensions/claude-acct.ts removes every "-NAME" line from the env it
# hands pi-claude-bridge, so this list is the only thing between pi's environment
# and the Claude Code child: a credential or billing variable missing from it
# reaches claude.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"   # pins python3 so acct_json resolves regardless of cwd

FIXHOME="$(mktemp -d)"; trap 'pi_harness_rm_wrapdir; rm -rf "$FIXHOME"' EXIT
export HOME="$FIXHOME"
export PI_HARNESS_TEST_AGENT_DIR="$FIXHOME/.pi/agent"
export LIMITSWAP_DISABLE=1   # limitswap is test/unit/limitswap-wiring.test.sh's subject
mkdir -p "$PI_HARNESS_TEST_AGENT_DIR" "$FIXHOME/.claude-work" "$FIXHOME/work/sub"
printf 'work\n' > "$PI_HARNESS_TEST_AGENT_DIR/account"

# Launch from a deliberately polluted environment -- every one of these is a
# real injection vector verified against the claude binary (spec fact 11).
# ANTHROPIC_API_KEY/ANTHROPIC_AUTH_TOKEN and the three CLAUDE_CODE_USE_*
# cloud-provider switches are billing-routing overrides: letting any of
# them through would move traffic off subscription billing even though
# they match the allowed ANTHROPIC_*/CLAUDE_* prefixes. CLAUDE_AGENT_SDK_
# CLIENT_APP and DISABLE_AUTO_COMPACT are the control group: legitimate
# CLAUDE_*/DISABLE_* configuration the child needs, which must not be
# listed -- so the carve-out can't quietly grow into a blanket block of its
# own prefixes. The same run writes the names it exported, for the closed
# allowlist check below.
POLLUTED="$(cd "$FIXHOME/work" && \
  https_proxy=http://127.0.0.1:9801 HTTPS_PROXY=http://127.0.0.1:9801 \
  http_proxy=http://127.0.0.1:9801 NO_PROXY=x ALL_PROXY=socks://y \
  NODE_OPTIONS=--inspect SSL_CERT_FILE=/tmp/x NODE_EXTRA_CA_CERTS=/tmp/ca.pem \
  ANTHROPIC_BASE_URL=http://127.0.0.1:9801 ANTHROPIC_CUSTOM_HEADERS='X-H: 1' \
  ANTHROPIC_API_KEY=sk-ant-leak ANTHROPIC_AUTH_TOKEN=sk-auth-leak \
  CLAUDE_CODE_USE_BEDROCK=1 CLAUDE_CODE_USE_VERTEX=1 CLAUDE_CODE_USE_FOUNDRY=1 \
  CLAUDE_CODE_OAUTH_TOKEN=sk-leak CLAUDE_CONFIG_DIR=/wrong/dir \
  POWERNAP_HOME=/tmp/pn FIGMA_API_TOKEN=secret \
  CLAUDE_AGENT_SDK_CLIENT_APP=pi-harness-test DISABLE_AUTO_COMPACT=1 \
  CLAUDE_CODE_OAUTH_REFRESH_TOKEN=rt-leak CLAUDE_CODE_OAUTH_TOKEN_FILE_DESCRIPTOR=3 \
  CLAUDE_CODE_API_KEY_FILE_DESCRIPTOR=4 ANTHROPIC_FOUNDRY_API_KEY=fk-leak \
  ANTHROPIC_BEDROCK_BASE_URL=http://127.0.0.1:9801 ANTHROPIC_VERTEX_BASE_URL=http://127.0.0.1:9801 \
  CLAUDE_CODE_SKIP_BEDROCK_AUTH=1 \
  CLAUDE_CODE_GATEWAY_TOKEN=gt-leak CLAUDE_CODE_SESSION_ACCESS_TOKEN=st-leak \
  ANTHROPIC_IDENTITY_TOKEN_FILE=/tmp/id CLAUDE_CODE_CLIENT_KEY=/tmp/key \
  CLAUDE_CODE_PROXY_URL=http://127.0.0.1:9801 CLAUDE_CODE_USE_GATEWAY=1 \
  CLAUDE_CODE_USE_ANTHROPIC_AWS=1 CLAUDE_API_KEY=ck-leak \
  MAX_MCP_OUTPUT_TOKENS=25000 CLAUDE_CODE_MAX_OUTPUT_TOKENS=8000 \
  CLAUDE_CODE_USE_POWERSHELL_TOOL=1 \
  bash -c 'compgen -e > "$1"; exec bash "$2"' _ "$FIXHOME/exported" "$ROOT/bin/claude-for-pi")"
removed() { printf '%s\n' "$1" | sed -n 's/^-//p'; }

# The folder line gates every check below: with no shim output, a "-NAME" that is
# expected to be absent would pass with nothing tested.
assert_eq "$(printf '%s\n' "$POLLUTED" | sed -n 1p)" "$FIXHOME/.claude-work" \
  "the resolved folder is line 1, whatever CLAUDE_CONFIG_DIR was inherited (gate)"

for v in https_proxy HTTPS_PROXY http_proxy NO_PROXY ALL_PROXY NODE_OPTIONS \
         SSL_CERT_FILE NODE_EXTRA_CA_CERTS ANTHROPIC_BASE_URL \
         ANTHROPIC_CUSTOM_HEADERS CLAUDE_CODE_OAUTH_TOKEN POWERNAP_HOME \
         FIGMA_API_TOKEN ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN \
         CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX CLAUDE_CODE_USE_FOUNDRY \
         CLAUDE_CODE_OAUTH_REFRESH_TOKEN CLAUDE_CODE_OAUTH_TOKEN_FILE_DESCRIPTOR \
         CLAUDE_CODE_API_KEY_FILE_DESCRIPTOR ANTHROPIC_FOUNDRY_API_KEY \
         ANTHROPIC_BEDROCK_BASE_URL ANTHROPIC_VERTEX_BASE_URL CLAUDE_CODE_SKIP_BEDROCK_AUTH \
         CLAUDE_CODE_GATEWAY_TOKEN CLAUDE_CODE_SESSION_ACCESS_TOKEN ANTHROPIC_IDENTITY_TOKEN_FILE \
         CLAUDE_CODE_CLIENT_KEY CLAUDE_CODE_PROXY_URL CLAUDE_CODE_USE_GATEWAY \
         CLAUDE_CODE_USE_ANTHROPIC_AWS CLAUDE_API_KEY; do
  assert_eq "$(removed "$POLLUTED" | grep -cx "$v" || true)" "1" "the allowlist lists inherited $v for removal"
done
# The resolved folder replaces the inherited one: the caller sets it, so it is not listed.
assert_eq "$(removed "$POLLUTED" | grep -cx CLAUDE_CONFIG_DIR || true)" "0" \
  "CLAUDE_CONFIG_DIR is not listed: the caller sets it to line 1"

# The allowlist must be closed: every exported name outside it is listed. This
# is what catches variables nobody has thought of yet.
UNLISTED="$(grep -vxE 'HOME|PATH|TERM|TMPDIR|USER|SHELL|LANG|LC_.*|PWD|SHLVL|_|CLAUDE_.*|ANTHROPIC_.*|DISABLE_.*|MAX_MCP_.*|MCP_.*' \
  "$FIXHOME/exported" | grep -vxF -f <(removed "$POLLUTED") || true)"
assert_eq "$UNLISTED" "" "every exported name outside the allowlist is listed for removal"

# POSITIVE control: the carve-out must stay a bounded, named exception list.
for v in CLAUDE_AGENT_SDK_CLIENT_APP DISABLE_AUTO_COMPACT MAX_MCP_OUTPUT_TOKENS \
         CLAUDE_CODE_MAX_OUTPUT_TOKENS CLAUDE_CODE_USE_POWERSHELL_TOOL; do
  assert_eq "$(removed "$POLLUTED" | grep -cx "$v" || true)" "0" "a legitimate $v is kept"
done

# Review finding 4: the env walk must enumerate real variable NAMES, not split
# the text of `env` on newlines. CARRIER holds a value whose second line looks
# like an allowed name that is not set. Before the fix, it made `${!k}` abort the
# shim under set -u (measured on bash 3.2: exit 127, "!k: unbound variable").
CARRIER_VAL="$(printf 'line1\nCLAUDE_PI_HARNESS_NOTSET=x')"
ODD_RUN="$(cd "$FIXHOME/work" && env "CARRIER=$CARRIER_VAL" 'MCP_A-B=1' \
  "CLAUDE_PI_HARNESS_MULTI=$(printf 'top\nbottom')" bash "$ROOT/bin/claude-for-pi" 2>&1)"
ODD_RC=$?
assert_status 0 "$ODD_RC" "a multi-line value or an invalid exported name does not kill the shim"
assert_eq "$(printf '%s\n' "$ODD_RUN" | sed -n 1p)" "$FIXHOME/.claude-work" "...and it still decides (gate)"
assert_eq "$(removed "$ODD_RUN" | grep -cx CARRIER || true)" "1" "a multi-line value outside the allowlist is listed"
assert_eq "$(removed "$ODD_RUN" | grep -c 'CLAUDE_PI_HARNESS_NOTSET' || true)" "0" \
  "a line inside another variable's value never becomes a variable of its own"
assert_eq "$(removed "$ODD_RUN" | grep -cx CLAUDE_PI_HARNESS_MULTI || true)" "0" "a multi-line CLAUDE_* value is kept"

# Reached through a symlink or a relative path, the shim still finds lib/ next to bin/.
mkdir -p "$FIXHOME/linkbin"; ln -s "$ROOT/bin/claude-for-pi" "$FIXHOME/linkbin/decide"
assert_eq "$(cd "$FIXHOME/work" && "$FIXHOME/linkbin/decide" | sed -n 1p)" "$FIXHOME/.claude-work" \
  "invoked through a symlink, the shim finds its lib/ and decides"
assert_eq "$(cd "$ROOT/bin" && ./claude-for-pi | sed -n 1p)" "$FIXHOME/.claude-work" \
  "invoked through a relative path, the shim finds its lib/ and decides"

# The shim starts nothing: an argument for claude is refused, not passed on.
cd "$FIXHOME/work" && bash "$ROOT/bin/claude-for-pi" -p hi >/dev/null 2>&1; ARG_RC=$?; cd - >/dev/null
assert_status 2 "$ARG_RC" "an argument it does not know exits 2"

# --- the shim end-to-end from inside a pinned lane (tier 1) -------------------
mkdir -p "$FIXHOME/.claude-personal" "$FIXHOME/pinned-lane/sub/deep"
printf 'export LANE_ACCOUNT=personal\n' > "$FIXHOME/pinned-lane/.lane-env"
# Tier 1 (a valid pinned lane) must beat tier 2's pointer, which is still "work".
PINNED_RUN="$(cd "$FIXHOME/pinned-lane/sub/deep" && bash "$ROOT/bin/claude-for-pi")"
assert_eq "$(printf '%s\n' "$PINNED_RUN" | sed -n 1p)" "$FIXHOME/.claude-personal" \
  "run from a nested subdir of a valid pinned lane, the shim picks THAT lane's account over the pointer"

# Tier 1 with an AMBIGUOUS nearest .lane-env must exit 78 and print no folder.
mkdir -p "$FIXHOME/amb-lane/sub"
printf 'LANE_ACCOUNT=work\nLANE_ACCOUNT=personal\n' > "$FIXHOME/amb-lane/.lane-env"
AMB_STDOUT="$(cd "$FIXHOME/amb-lane/sub" && bash "$ROOT/bin/claude-for-pi" 2>"$FIXHOME/amb.err")"
AMB_RC=$?; AMB_OUT="$(cat "$FIXHOME/amb.err")"
assert_status 78 "$AMB_RC" "run from a lane whose nearest .lane-env is ambiguous, the shim exits 78"
assert_eq "$AMB_STDOUT" "" "...and prints no folder"

# EXIT-78 CAUSE (b): a valid pointer ("work") in place, with an AMBIGUOUS
# nearest .lane-env. The message must name the real file and never suggest
# `pi-acct set`, which cannot fix it (tier 1 always beats tier 2).
assert_eq "$([ "$AMB_RC" -eq 78 ] && \
             printf '%s' "$AMB_OUT" | grep -qF "$FIXHOME/amb-lane/.lane-env" && \
             printf '%s' "$AMB_OUT" | grep -qF 'declares LANE_ACCOUNT more than once' && \
             ! printf '%s' "$AMB_OUT" | grep -qF 'pi-acct set' && \
             echo ok || echo FAIL)" "ok" \
  "cause (b) ambiguous pin: exit 78, message names the real .lane-env file, and never suggests pi-acct set"

# EXIT-78 CAUSE (c): a lane pin naming an account whose ~/.claude-<name> folder does not exist.
mkdir -p "$FIXHOME/ghost-dir-lane/sub"
printf 'LANE_ACCOUNT=ghostacct\n' > "$FIXHOME/ghost-dir-lane/.lane-env"
GHOSTLANE_ERR="$(cd "$FIXHOME/ghost-dir-lane/sub" && bash "$ROOT/bin/claude-for-pi" 2>&1 >/dev/null)"
GHOSTLANE_RC=$?
assert_eq "$([ "$GHOSTLANE_RC" -eq 78 ] && \
             printf '%s' "$GHOSTLANE_ERR" | grep -qF 'tier 1' && \
             printf '%s' "$GHOSTLANE_ERR" | grep -qF 'ghostacct' && \
             printf '%s' "$GHOSTLANE_ERR" | grep -qF "$FIXHOME/.claude-ghostacct" && \
             ! printf '%s' "$GHOSTLANE_ERR" | grep -qF 'pi-acct set' && \
             echo ok || echo FAIL)" "ok" \
  "cause (c) lane pin names a missing account dir: exit 78, message names the account, the missing dir, tier 1, and never suggests pi-acct set"

rm -f "$PI_HARNESS_TEST_AGENT_DIR/account"
NOPIN_WORKDIR="$(cd "$FIXHOME/work" && pwd -P)"
NOPIN_ERR="$(cd "$FIXHOME/work" && bash "$ROOT/bin/claude-for-pi" 2>&1 >/dev/null)"
NOPIN_RC=$?
assert_status 78 "$NOPIN_RC" "an unresolved account exits 78"

# EXIT-78 CAUSE (a): no pin anywhere and no readable pointer.
assert_eq "$([ "$NOPIN_RC" -eq 78 ] && \
             printf '%s' "$NOPIN_ERR" | grep -qF "between $NOPIN_WORKDIR and the home directory" && \
             printf '%s' "$NOPIN_ERR" | grep -qF "no readable $PI_HARNESS_TEST_AGENT_DIR/account" && \
             echo ok || echo FAIL)" "ok" \
  "cause (a) no pin anywhere and no readable pointer: exit 78, message names the dir searched and the absent pointer path"

# EXIT-78 CAUSE (d): a readable pointer naming an account whose folder does not exist.
printf 'ghostptr\n' > "$PI_HARNESS_TEST_AGENT_DIR/account"
GHOSTPTR_ERR="$(cd "$FIXHOME/work" && bash "$ROOT/bin/claude-for-pi" 2>&1 >/dev/null)"
GHOSTPTR_RC=$?
assert_eq "$([ "$GHOSTPTR_RC" -eq 78 ] && \
             printf '%s' "$GHOSTPTR_ERR" | grep -qF 'tier 2' && \
             printf '%s' "$GHOSTPTR_ERR" | grep -qF 'ghostptr' && \
             printf '%s' "$GHOSTPTR_ERR" | grep -qF "$FIXHOME/.claude-ghostptr" && \
             echo ok || echo FAIL)" "ok" \
  "cause (d) pointer names a missing account dir: exit 78, message names the account, the missing dir, and tier 2"

assert_summary
