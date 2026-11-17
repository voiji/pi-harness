#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"   # pins python3 so acct_json resolves regardless of cwd

# A self-exclusion regression in the shim can make it `exec` into itself
# through a symlink, recursing forever without ever forking a new process
# (exec replaces the image in place) -- a bash 3.2/macOS-portable timeout
# with no dependency on `timeout`/`gtimeout` (coreutils is not guaranteed
# present), so that failure mode becomes a legible FAIL instead of a hang
# that needs an external watchdog to notice.
#
# MARKER only gets created if the watchdog actually fires its kill --
# i.e. the command was still running when the deadline hit. If the
# command finishes first, the watchdog is killed while still asleep and
# MARKER is never created, so its presence afterward is an unambiguous
# "this is why not" for a captured timeout.
run_with_timeout() { # <seconds> <code-string> -> stdout+stderr of code; return 124 on timeout, else code's own exit status
  local secs="$1" code="$2" out marker rc
  out="$(mktemp)"; marker="$(mktemp)"; rm -f "$marker"
  ( eval "$code" ) > "$out" 2>&1 &
  local cmd_pid=$!
  # The watchdog's own stdout/stderr must be redirected away explicitly:
  # left inherited, it (and, if it fires, the orphaned `sleep` left behind
  # by killing it) holds the *caller's* $(...) pipe open, so a fast,
  # successful command still blocks for the full timeout waiting on that
  # pipe to reach EOF -- measured directly: without this redirect, a
  # command finishing in under 20ms still made the enclosing capture take
  # the entire timeout window.
  ( sleep "$secs" && kill -9 "$cmd_pid" 2>/dev/null && : > "$marker" ) >/dev/null 2>&1 &
  local watchdog_pid=$!
  wait "$cmd_pid" 2>/dev/null
  rc=$?
  kill "$watchdog_pid" 2>/dev/null; wait "$watchdog_pid" 2>/dev/null
  cat "$out"; rm -f "$out"
  if [ -e "$marker" ]; then rm -f "$marker"; return 124; fi
  return "$rc"
}
TIMEOUT_SECS=8

FIXHOME="$(mktemp -d)"; trap 'rm -rf "$FIXHOME"' EXIT
export HOME="$FIXHOME"
export PI_HARNESS_TEST_AGENT_DIR="$FIXHOME/.pi/agent"
mkdir -p "$PI_HARNESS_TEST_AGENT_DIR" "$FIXHOME/.claude-work" "$FIXHOME/work/sub"
printf 'work\n' > "$PI_HARNESS_TEST_AGENT_DIR/account"
chmod +x "$ROOT/test/fixtures/fake-claude"
export PI_HARNESS_CLAUDE_BIN="$ROOT/test/fixtures/fake-claude"

# Launch from a deliberately polluted environment — every one of these is a
# real injection vector verified against the claude binary (spec fact 11).
# ANTHROPIC_API_KEY/ANTHROPIC_AUTH_TOKEN and the three CLAUDE_CODE_USE_*
# cloud-provider switches are billing-routing overrides: letting any of
# them through would move traffic off subscription billing even though
# they match the allowed ANTHROPIC_*/CLAUDE_* prefixes. CLAUDE_AGENT_SDK_
# CLIENT_APP and DISABLE_AUTO_COMPACT are the control group: legitimate
# CLAUDE_*/DISABLE_* configuration the extension sets and the child needs,
# which must still arrive -- so the carve-out below can't be allowed to
# quietly grow into a blanket block of its own prefixes.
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
  bash "$ROOT/bin/claude-for-pi")"

# GATE: every assertion below is an ABSENCE assertion, and absence proves nothing
# unless the scan itself is citable. With the shim missing, $POLLUTED is empty and
# all of them pass vacuously (measured: 14 of 16 green with no implementation).
# So prove the child actually ran before trusting what is not in its environment.
assert_eq "$(printf '%s\n' "$POLLUTED" | grep -c '^PI_HARNESS_SENTINEL=ran$' || true)" "1" \
  "the fake claude actually ran (gates every absence assertion below)"

for v in https_proxy HTTPS_PROXY http_proxy NO_PROXY ALL_PROXY NODE_OPTIONS \
         SSL_CERT_FILE NODE_EXTRA_CA_CERTS ANTHROPIC_BASE_URL \
         ANTHROPIC_CUSTOM_HEADERS CLAUDE_CODE_OAUTH_TOKEN POWERNAP_HOME \
         FIGMA_API_TOKEN ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN \
         CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX CLAUDE_CODE_USE_FOUNDRY; do
  assert_eq "$(printf '%s\n' "$POLLUTED" | grep -c "^$v=" || true)" "0" \
    "allowlist drops inherited $v"
done

assert_eq "$(printf '%s\n' "$POLLUTED" | sed -n 's/^CLAUDE_CONFIG_DIR=//p')" \
  "$FIXHOME/.claude-work" "resolved CLAUDE_CONFIG_DIR replaces the inherited one"

# The allowlist must be closed: nothing outside it may appear. This is what
# makes the check catch variables nobody has thought of yet.
#
# The leading sentinel line ("PI_HARNESS_SENTINEL=ran", from fake-claude's
# own `echo`, not from `env`) has to be excluded here: it is fixture stdout,
# not a child-process environment variable, and matches none of the
# allowlist alternatives below -- left in, this assertion could never pass
# regardless of implementation correctness.
UNEXPECTED="$(printf '%s\n' "$POLLUTED" | grep -v '^PI_HARNESS_SENTINEL=ran$' | cut -d= -f1 | grep -vxE \
  'HOME|PATH|TERM|TMPDIR|USER|SHELL|LANG|LC_.*|PWD|SHLVL|_|CLAUDE_.*|ANTHROPIC_.*|DISABLE_.*|MAX_MCP_.*|MCP_.*' || true)"
assert_eq "$UNEXPECTED" "" "child env is a subset of the allowlist"

# POSITIVE control: the carve-out above must stay a bounded, named
# exception list, never a blanket block of its own prefixes. These two
# legitimate CLAUDE_*/DISABLE_* variables are exactly what the extension
# sets and the child needs -- if either of these goes missing, the
# carve-out has grown too wide.
assert_eq "$(printf '%s\n' "$POLLUTED" | grep -c '^CLAUDE_AGENT_SDK_CLIENT_APP=pi-harness-test$' || true)" "1" \
  "a legitimate CLAUDE_* variable still reaches the child"
assert_eq "$(printf '%s\n' "$POLLUTED" | grep -c '^DISABLE_AUTO_COMPACT=1$' || true)" "1" \
  "a legitimate DISABLE_* variable still reaches the child"

# Also check the stderr warning fires for the mismatched inherited
# CLAUDE_CONFIG_DIR, naming the winning tier -- without changing the
# decision (already proven above: the winner is .claude-work, not
# /wrong/dir). This is cheap to check since we already made the call.
WARN="$(cd "$FIXHOME/work" && CLAUDE_CONFIG_DIR=/wrong/dir bash "$ROOT/bin/claude-for-pi" 2>&1 >/dev/null)"
assert_eq "$(printf '%s\n' "$WARN" | grep -c 'tier: pointer' || true)" "1" \
  "stderr warns about the ignored inherited CLAUDE_CONFIG_DIR, naming the winning tier"

# --- Additional coverage: PI_HARNESS_CLAUDE_BIN must win outright, even
# with a decoy `claude` sitting earlier on PATH. Without this, "we always
# use PI_HARNESS_CLAUDE_BIN when set" is only ever exercised with nothing
# else on PATH to tempt the fallback logic. ---
DECOYBIN="$FIXHOME/decoybin"; mkdir -p "$DECOYBIN"
cat > "$DECOYBIN/claude" <<'DECOY_EOF'
#!/usr/bin/env bash
echo "DECOY=hit"
DECOY_EOF
chmod +x "$DECOYBIN/claude"

DECOY_RUN="$(cd "$FIXHOME/work" && PATH="$DECOYBIN:$PATH" \
  PI_HARNESS_CLAUDE_BIN="$ROOT/test/fixtures/fake-claude" bash "$ROOT/bin/claude-for-pi")"
assert_eq "$(printf '%s\n' "$DECOY_RUN" | grep -c '^PI_HARNESS_SENTINEL=ran$' || true)" "1" \
  "PI_HARNESS_CLAUDE_BIN wins even with a decoy claude earlier on PATH (gate)"
assert_eq "$(printf '%s\n' "$DECOY_RUN" | grep -c '^DECOY=hit$' || true)" "0" \
  "the decoy claude on PATH never runs when PI_HARNESS_CLAUDE_BIN is set"

# --- Additional coverage: with PI_HARNESS_CLAUDE_BIN unset, the `type -ap
# claude` fallback must find a DIFFERENT real claude on PATH and must never
# select the shim itself -- even when the shim is reached through a
# symlink (a PATH entry literally named `claude`) or a relative path. Each
# scenario gets its own sentinel gate: a wrong self-selection here would
# exec the shim recursively or exec fake-claude under the wrong identity,
# and without the gate that failure mode could look like empty-but-passing
# output, the exact trap this whole test exists to avoid. ---
FALLBACK="$FIXHOME/fallback"
mkdir -p "$FALLBACK/shimbin" "$FALLBACK/realbin"
ln -s "$ROOT/bin/claude-for-pi" "$FALLBACK/shimbin/claude"
ln -s "$ROOT/test/fixtures/fake-claude" "$FALLBACK/realbin/claude"
FBPATH="$FALLBACK/shimbin:$FALLBACK/realbin:/usr/bin:/bin"

# Both invocations below are wrapped in run_with_timeout: a self-exclusion
# regression here execs the shim into itself and never returns, so an
# unwrapped $(...) would hang the whole suite rather than fail it (see
# Finding 3). A timeout is reported as its own FAIL naming what timed out;
# the sentinel-gate check that would otherwise follow is reported as a
# SKIP (never a silent pass) since there is no output to check.
SYMLINK_RUN="$(run_with_timeout "$TIMEOUT_SECS" "cd '$FIXHOME/work' && unset PI_HARNESS_CLAUDE_BIN && PATH='$FBPATH' '$FALLBACK/shimbin/claude'")"
SYMLINK_RC=$?
assert_eq "$([ "$SYMLINK_RC" -eq 124 ] && echo TIMED_OUT || echo ok)" "ok" \
  "type -ap fallback invoked via a symlink does not hang (self-exclusion regression would recurse forever; ${TIMEOUT_SECS}s budget)"
if [ "$SYMLINK_RC" -eq 124 ]; then
  assert_skip "type -ap fallback finds the real claude, not itself, invoked via a symlink (gate)" \
    "prior invocation timed out after ${TIMEOUT_SECS}s -- no output to check"
else
  assert_eq "$(printf '%s\n' "$SYMLINK_RUN" | grep -c '^PI_HARNESS_SENTINEL=ran$' || true)" "1" \
    "type -ap fallback finds the real claude, not itself, invoked via a symlink (gate)"
fi

RELPATH_RUN="$(run_with_timeout "$TIMEOUT_SECS" "cd '$ROOT/bin' && unset PI_HARNESS_CLAUDE_BIN && PATH='$FBPATH' ./claude-for-pi")"
RELPATH_RC=$?
assert_eq "$([ "$RELPATH_RC" -eq 124 ] && echo TIMED_OUT || echo ok)" "ok" \
  "type -ap fallback invoked via a relative path does not hang (self-exclusion regression would recurse forever; ${TIMEOUT_SECS}s budget)"
if [ "$RELPATH_RC" -eq 124 ]; then
  assert_skip "type -ap fallback finds the real claude, not itself, invoked via a relative path (gate)" \
    "prior invocation timed out after ${TIMEOUT_SECS}s -- no output to check"
else
  assert_eq "$(printf '%s\n' "$RELPATH_RUN" | grep -c '^PI_HARNESS_SENTINEL=ran$' || true)" "1" \
    "type -ap fallback finds the real claude, not itself, invoked via a relative path (gate)"
fi

# --- Coverage gap this plan's review flagged: no test ran
# bin/claude-for-pi end-to-end from inside a pinned lane -- resolve.test.sh
# exercises resolve_account directly, and everything above here exercises
# tier 2 only. That gap is exactly why Critical 1 (an ambiguous .lane-env
# falling through to a parent pin) survived seven prior tasks. ---
mkdir -p "$FIXHOME/.claude-personal" "$FIXHOME/pinned-lane/sub/deep"
printf 'export LANE_ACCOUNT=personal\n' > "$FIXHOME/pinned-lane/.lane-env"

# Tier 1 (a valid pinned lane) must beat tier 2's pointer, which is still
# "work" here -- a DIFFERENT account -- so a wrong precedence would
# resolve "work" instead and this assertion would catch it.
PINNED_RUN="$(cd "$FIXHOME/pinned-lane/sub/deep" && bash "$ROOT/bin/claude-for-pi")"
assert_eq "$(printf '%s\n' "$PINNED_RUN" | grep -c '^PI_HARNESS_SENTINEL=ran$' || true)" "1" \
  "shim run from a nested subdir of a valid pinned lane resolves and execs (gate)"
assert_eq "$(printf '%s\n' "$PINNED_RUN" | sed -n 's/^CLAUDE_CONFIG_DIR=//p')" \
  "$FIXHOME/.claude-personal" \
  "shim run from a nested subdir of a valid pinned lane resolves THAT lane's account, beating tier 2's different pointer"

# Tier 1 with an AMBIGUOUS nearest .lane-env must exit 78 and never exec
# -- Critical 1's exact shape, now exercised through the real shim entry
# point rather than resolve_account called directly.
mkdir -p "$FIXHOME/amb-lane/sub"
printf 'LANE_ACCOUNT=work\nLANE_ACCOUNT=personal\n' > "$FIXHOME/amb-lane/.lane-env"
AMB_OUT="$(cd "$FIXHOME/amb-lane/sub" && bash "$ROOT/bin/claude-for-pi" 2>&1)"
AMB_RC=$?
assert_status 78 "$AMB_RC" "shim run from a lane whose nearest .lane-env is ambiguous exits 78"
assert_eq "$(printf '%s\n' "$AMB_OUT" | grep -c '^PI_HARNESS_SENTINEL=ran$' || true)" "0" \
  "shim run from an ambiguous lane never fires the sentinel (no exec happened)"

rm -f "$PI_HARNESS_TEST_AGENT_DIR/account"
( cd "$FIXHOME/work" && bash "$ROOT/bin/claude-for-pi" >/dev/null 2>&1 )
assert_status 78 $? "unresolved account exits 78 without exec"

assert_summary
