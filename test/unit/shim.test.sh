#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"   # pins python3 so acct_json resolves regardless of cwd
. "$ROOT/test/lib/timeout.sh"  # run_with_timeout; item 8 moved it here (was inlined in this file)
TIMEOUT_SECS=8

FIXHOME="$(mktemp -d)"; trap 'pi_harness_rm_wrapdir; rm -rf "$FIXHOME"' EXIT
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
         CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX CLAUDE_CODE_USE_FOUNDRY \
         CLAUDE_CODE_OAUTH_REFRESH_TOKEN CLAUDE_CODE_OAUTH_TOKEN_FILE_DESCRIPTOR \
         CLAUDE_CODE_API_KEY_FILE_DESCRIPTOR ANTHROPIC_FOUNDRY_API_KEY \
         ANTHROPIC_BEDROCK_BASE_URL ANTHROPIC_VERTEX_BASE_URL CLAUDE_CODE_SKIP_BEDROCK_AUTH \
         CLAUDE_CODE_GATEWAY_TOKEN CLAUDE_CODE_SESSION_ACCESS_TOKEN ANTHROPIC_IDENTITY_TOKEN_FILE \
         CLAUDE_CODE_CLIENT_KEY CLAUDE_CODE_PROXY_URL CLAUDE_CODE_USE_GATEWAY \
         CLAUDE_CODE_USE_ANTHROPIC_AWS CLAUDE_API_KEY; do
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
# Review finding 7 widened the carve-out to credential FAMILIES. These two
# names contain TOKEN but are output limits, not credentials, so they pin
# the families to anchored suffixes instead of a loose *TOKEN* match.
assert_eq "$(printf '%s\n' "$POLLUTED" | grep -c '^MAX_MCP_OUTPUT_TOKENS=25000$' || true)" "1" \
  "MAX_MCP_OUTPUT_TOKENS (an output limit, not a credential) still reaches the child"
assert_eq "$(printf '%s\n' "$POLLUTED" | grep -c '^CLAUDE_CODE_MAX_OUTPUT_TOKENS=8000$' || true)" "1" \
  "CLAUDE_CODE_MAX_OUTPUT_TOKENS (an output limit, not a credential) still reaches the child"
assert_eq "$(printf '%s\n' "$POLLUTED" | grep -c '^CLAUDE_CODE_USE_POWERSHELL_TOOL=1$' || true)" "1" \
  "CLAUDE_CODE_USE_POWERSHELL_TOOL (a feature flag, not a provider switch) still reaches the child"

# Review finding 4: the env walk must enumerate real variable NAMES, not
# split the text of `env` on newlines. CARRIER (outside the allowlist)
# holds a value whose second line looks like an allowed name that is not
# set; MCP_A-B is an exported name that is not a valid identifier. Before
# the fix, either one made `${!k}` abort the shim under set -u (measured
# on bash 3.2: exit 127, "!k: unbound variable"), so pi's spawn failed.
CARRIER_VAL="$(printf 'line1\nCLAUDE_PI_HARNESS_NOTSET=x')"
ODD_RUN="$(cd "$FIXHOME/work" && env "CARRIER=$CARRIER_VAL" 'MCP_A-B=1' \
  "CLAUDE_PI_HARNESS_MULTI=$(printf 'top\nbottom')" bash "$ROOT/bin/claude-for-pi" 2>&1)"
ODD_RC=$?
assert_status 0 "$ODD_RC" "a multi-line value or an invalid exported name does not kill the shim"
assert_eq "$(printf '%s\n' "$ODD_RUN" | grep -c '^PI_HARNESS_SENTINEL=ran$' || true)" "1" \
  "the fake claude ran despite a multi-line value and an invalid name (gate)"
assert_eq "$(printf '%s\n' "$ODD_RUN" | grep -c '^CLAUDE_PI_HARNESS_NOTSET=' || true)" "0" \
  "a line inside another variable's value never becomes a variable of its own"
assert_eq "$(printf '%s\n' "$ODD_RUN" | grep -c '^CLAUDE_PI_HARNESS_MULTI=top$' || true)" "1" \
  "a real multi-line CLAUDE_* value still reaches the child"
# bash 3.2 reads ${!k} for MCP_A-B without error (measured), but later
# bash versions reject it as an invalid name. Dropping it keeps one
# behavior on every bash, and this assertion pins that choice.
assert_eq "$(printf '%s\n' "$ODD_RUN" | grep -c '^MCP_A-B=' || true)" "0" \
  "an exported name that is not a valid identifier is dropped"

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

# EXIT-78 CAUSE (b): the reviewer's exact reproduction -- a readable, valid
# pointer ("work") sitting in place, with an AMBIGUOUS nearest .lane-env.
# Pre-fix, the heredoc printed "no .lane-env declaring LANE_ACCOUNT" (false:
# one is right there) and "fix: pi-acct set <name>" (useless: tier 1 always
# beats tier 2, so repointing the pointer can never un-stick this). Both
# claims must be gone; the message must instead name the real file.
assert_eq "$([ "$AMB_RC" -eq 78 ] && \
             printf '%s' "$AMB_OUT" | grep -qF "$FIXHOME/amb-lane/.lane-env" && \
             printf '%s' "$AMB_OUT" | grep -qF 'declares LANE_ACCOUNT more than once' && \
             ! printf '%s' "$AMB_OUT" | grep -qF 'pi-acct set' && \
             echo ok || echo FAIL)" "ok" \
  "cause (b) ambiguous pin: exit 78, message names the real .lane-env file, and never suggests pi-acct set (the reviewer's loop)"

# EXIT-78 CAUSE (c): a lane pin naming an account whose ~/.claude-<name>
# directory does not exist. Pre-fix, the heredoc's hardcoded "tier 1: no
# .lane-env..." was false here too (there IS one; it names a real but
# nonexistent account), and "pi-acct set <name>" cannot fix it either,
# since tier 1 always wins over tier 2's pointer.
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
assert_status 78 "$NOPIN_RC" "unresolved account exits 78 without exec"

# EXIT-78 CAUSE (a): genuinely no pin anywhere and no readable pointer. The
# pre-fix heredoc's two "tier 1/tier 2" lines happened to already be true
# here -- this pins that down so a future change can't quietly make it
# false while leaving causes (b)/(c)/(d) looking fine.
assert_eq "$([ "$NOPIN_RC" -eq 78 ] && \
             printf '%s' "$NOPIN_ERR" | grep -qF "between $NOPIN_WORKDIR and the home directory" && \
             printf '%s' "$NOPIN_ERR" | grep -qF "no readable $PI_HARNESS_TEST_AGENT_DIR/account" && \
             echo ok || echo FAIL)" "ok" \
  "cause (a) no pin anywhere and no readable pointer: exit 78, message names the dir searched and the absent pointer path"

# EXIT-78 CAUSE (d): a readable pointer naming an account whose
# ~/.claude-<name> directory does not exist (no lane pin in the way).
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
