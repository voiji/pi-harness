#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"   # pins python3 so it resolves regardless of cwd

FIXHOME="$(mktemp -d)"; trap 'pi_harness_rm_wrapdir; rm -rf "$FIXHOME"' EXIT
unset XDG_CONFIG_HOME; export HOME="$FIXHOME"; export PI_HARNESS_TEST_AGENT_DIR="$FIXHOME/.pi/agent"
mkdir -p "$PI_HARNESS_TEST_AGENT_DIR" "$FIXHOME/.claude/skills/graphify" "$FIXHOME/.claude/skills/earn-the-green"
# Item 4: the fixture holds keys install never writes, beside and inside the
# "provider" object it fills, so their survival can only be explained by the
# file actually being read and merged, never by a coincidence of defaults.
printf '{"provider":{"appendSystemPrompt":false},"customKey":"keepme"}\n' > "$PI_HARNESS_TEST_AGENT_DIR/claude-bridge.json"
# The retired transport's file stays as it was: install no longer writes it.
printf '{"maxSessions":7}\n' > "$PI_HARNESS_TEST_AGENT_DIR/claude-sdk.json"
export PI_HARNESS_SKIP_MCP=1   # `pi mcp add` is exercised live in smoke, not here

bash "$ROOT/install.sh" >/dev/null
bridge_cfg() { python3 -c "import json;d=json.load(open('$PI_HARNESS_TEST_AGENT_DIR/claude-bridge.json'));print($1)"; }
# Goes red when: install stops turning off the bridge child's Claude Code hooks.
# extensions/cc-hooks.ts runs them on pi's events, so the child would run them twice.
assert_eq "$(bridge_cfg "d['provider']['disableAllHooks']")" "True" \
  "install sets provider.disableAllHooks in claude-bridge.json"
assert_eq "$(bridge_cfg "d['provider']['appendSystemPrompt']")" "False" \
  "install preserves an existing key in the object it fills"
assert_eq "$(bridge_cfg "d['customKey']")" "keepme" \
  "install preserves an unrelated custom key that has no default at all"
assert_eq "$(cat "$PI_HARNESS_TEST_AGENT_DIR/claude-sdk.json")" '{"maxSessions":7}' \
  "install leaves the retired claude-sdk.json as it was"
assert_eq "$([ -L "$PI_HARNESS_TEST_AGENT_DIR/skills/graphify" ] && echo yes || echo no)" "yes" \
  "install symlinks the graphify skill"
assert_eq "$([ -L "$PI_HARNESS_TEST_AGENT_DIR/APPEND_SYSTEM.md" ] && echo yes || echo no)" "yes" \
  "install symlinks APPEND_SYSTEM.md"
assert_eq "$(readlink "$PI_HARNESS_TEST_AGENT_DIR/APPEND_SYSTEM.md")" "$ROOT/policy/APPEND_SYSTEM.md" \
  "APPEND_SYSTEM.md symlink points at the policy file"

# --- the startup model ---
# Goes red when: install stops giving pi a startup model. With none, pi
# selects "automatically" -- measured as google/gemini-4-argon on a machine
# with a GEMINI_API_KEY -- for the session AND for every child spawned
# without a model.
SETTINGS="$PI_HARNESS_TEST_AGENT_DIR/settings.json"
setting() { python3 -c "import json;print(json.load(open('$SETTINGS')).get('$1','ABSENT'))"; }
assert_eq "$(setting defaultProvider)/$(setting defaultModel)" "claude-acct/auto/claude-opus-5-5" \
  "install gives a settings.json with no startup model a claude-acct/auto one"
# Goes red when: the guard stops being installed where pi auto-loads it.
assert_eq "$(readlink "$PI_HARNESS_TEST_AGENT_DIR/extensions/pi-harness-spawn-guard.ts")" \
  "$ROOT/extensions/spawn-guard.ts" "install links the spawn guard into the agent dir's extensions"
assert_eq "$(readlink "$PI_HARNESS_TEST_AGENT_DIR/extensions/pi-harness-cc-hooks.ts")" \
  "$ROOT/extensions/cc-hooks.ts" "install links the Claude Code hook bridge into the agent dir's extensions"
assert_eq "$([ -L "$PI_HARNESS_TEST_AGENT_DIR/skills/earn-the-green" ] && echo yes || echo no)" "yes" \
  "install symlinks a Claude-only skill that exists (earn-the-green)"
assert_eq "$([ -e "$PI_HARNESS_TEST_AGENT_DIR/skills/latent-affordances" ] || [ -L "$PI_HARNESS_TEST_AGENT_DIR/skills/latent-affordances" ] && echo yes || echo no)" "no" \
  "install links no skill whose source directory is absent (latent-affordances)"

# An owner's own choice survives, along with every other key. The values
# differ from what install would write, so survival is not a coincidence.
OWN_AGENT="$FIXHOME/own-agent"; mkdir -p "$OWN_AGENT"
printf '{"defaultProvider":"claude-acct","defaultModel":"b/claude-sonnet-5-5","packages":["npm:x"]}\n' > "$OWN_AGENT/settings.json"
PI_HARNESS_TEST_AGENT_DIR="$OWN_AGENT" bash "$ROOT/install.sh" >/dev/null
assert_eq "$(python3 -c "import json;c=json.load(open('$OWN_AGENT/settings.json'));print(c['defaultProvider'],c['defaultModel'],c['packages'][0])")" \
  "claude-acct b/claude-sonnet-5-5 npm:x" "install never overwrites a startup model the owner already chose"
# Goes red when: a startup model on the retired claude-sdk provider survives an
# install. That provider no longer exists, so pi would fall back to picking a
# model itself (measured: google/gemini-4-argon). The model id is kept.
printf '{"defaultProvider":"claude-sdk","defaultModel":"claude-sonnet-5-5","packages":["npm:x"]}\n' > "$OWN_AGENT/settings.json"
MV_OUT="$(PI_HARNESS_TEST_AGENT_DIR="$OWN_AGENT" bash "$ROOT/install.sh" 2>&1)"
assert_eq "$(python3 -c "import json;c=json.load(open('$OWN_AGENT/settings.json'));print(c['defaultProvider'],c['defaultModel'],c['packages'][0])")" \
  "claude-acct auto/claude-sonnet-5-5 npm:x" "install moves a claude-sdk startup model to claude-acct/auto, same model"
assert_eq "$(printf '%s\n' "$MV_OUT" | grep -c 'startup model moved: claude-sdk/claude-sonnet-5-5 -> claude-acct/auto/claude-sonnet-5-5')" "1" \
  "...and says so"
# A settings.json holding other keys but no default gains one and loses nothing.
printf '{"packages":["npm:y"]}\n' > "$OWN_AGENT/settings.json"
PI_HARNESS_TEST_AGENT_DIR="$OWN_AGENT" PI_HARNESS_DEFAULT_MODEL=claude-acct/auto/claude-haiku-5-5 bash "$ROOT/install.sh" >/dev/null
assert_eq "$(python3 -c "import json;c=json.load(open('$OWN_AGENT/settings.json'));print(c['defaultProvider'],c['defaultModel'],c['packages'][0])")" \
  "claude-acct auto/claude-haiku-5-5 npm:y" "install adds the (overridable) startup model beside existing keys"
# Goes red when: install keeps the retired transport package beside the bridge.
printf '{"packages":["npm:y","npm:pi-claude-subscription@0.2.4"]}\n' > "$OWN_AGENT/settings.json"
RT_OUT="$(PI_HARNESS_TEST_AGENT_DIR="$OWN_AGENT" bash "$ROOT/install.sh" 2>&1)"
assert_eq "$(python3 -c "import json;c=json.load(open('$OWN_AGENT/settings.json'));print(sum(1 for p in c['packages'] if 'pi-claude-subscription' in str(p)), c['packages'][0])")" \
  "0 npm:y" "install removes the retired pi-claude-subscription package and keeps the owner's others"
assert_eq "$(printf '%s\n' "$RT_OUT" | grep -c 'removed npm:pi-claude-subscription@0.2.4 (retired)')" "1" "...and says so"
# Unparseable settings stop the install untouched.
printf '{not json\n' > "$OWN_AGENT/settings.json"
PI_HARNESS_TEST_AGENT_DIR="$OWN_AGENT" bash "$ROOT/install.sh" >/dev/null 2>&1
assert_eq "$([ $? -ne 0 ] && echo stopped || echo continued)" "stopped" "install stops on an unparseable settings.json"
assert_eq "$(cat "$OWN_AGENT/settings.json")" "{not json" "...and leaves that file untouched"

# Capture state after first run
CHECKSUM_AFTER_FIRST=$(python3 -c "import hashlib; print(hashlib.md5(open('$PI_HARNESS_TEST_AGENT_DIR/claude-bridge.json', 'rb').read()).hexdigest())")
SYMLINK_TARGET_FIRST=$(readlink "$PI_HARNESS_TEST_AGENT_DIR/skills/graphify")
APPEND_TARGET_FIRST=$(readlink "$PI_HARNESS_TEST_AGENT_DIR/APPEND_SYSTEM.md")

bash "$ROOT/install.sh" >/dev/null
assert_status 0 $? "install exits 0 on second run"

# Verify idempotence: JSON byte-identical
CHECKSUM_AFTER_SECOND=$(python3 -c "import hashlib; print(hashlib.md5(open('$PI_HARNESS_TEST_AGENT_DIR/claude-bridge.json', 'rb').read()).hexdigest())")
assert_eq "$CHECKSUM_AFTER_SECOND" "$CHECKSUM_AFTER_FIRST" "install is idempotent (JSON unchanged)"

# Verify idempotence: symlink unchanged
SYMLINK_TARGET_SECOND=$(readlink "$PI_HARNESS_TEST_AGENT_DIR/skills/graphify")
assert_eq "$SYMLINK_TARGET_SECOND" "$SYMLINK_TARGET_FIRST" "install is idempotent (symlink unchanged)"

# Verify APPEND_SYSTEM.md idempotence by reading the real symlink target, not just
# the second run's exit code (an unconditional ln -s on an existing file target can
# still exit nonzero and get masked, or exit 0 via -f and silently repoint the link)
APPEND_TARGET_SECOND=$(readlink "$PI_HARNESS_TEST_AGENT_DIR/APPEND_SYSTEM.md")
assert_eq "$APPEND_TARGET_SECOND" "$APPEND_TARGET_FIRST" \
  "install is idempotent (APPEND_SYSTEM.md symlink unchanged)"

# Verify no nested symlink was created by unconditional ln -s
NESTED_EXISTS="$([ -e "$PI_HARNESS_TEST_AGENT_DIR/skills/graphify/graphify" ] && echo yes || echo no)"
assert_eq "$NESTED_EXISTS" "no" "install is idempotent (no nested symlink)"

# Verify no temp files left behind
TMPFILES="$(find "$PI_HARNESS_TEST_AGENT_DIR" -name "*.tmp*" 2>/dev/null | wc -l | tr -d ' ')"
assert_eq "$TMPFILES" "0" "install is idempotent (no temp files)"

# --- Fix round 1, Finding 1: with PI_HARNESS_TEST_AGENT_DIR unset, install, pi-acct and
# the shim must all write/read the SAME directory pi itself would use --
# PI_CODING_AGENT_DIR (pi --help's real override), not just this kit's own
# ~/.pi/agent default. Reproduced by the reviewer: install wrote config
# into $HOME/.pi/agent while PI_CODING_AGENT_DIR pointed pi somewhere else
# entirely, and nothing errored. ---
CODING_DIR="$FIXHOME/custom-coding-agent-dir"
mkdir -p "$CODING_DIR" "$FIXHOME/.claude-work"
# Remove $PI_HARNESS_TEST_AGENT_DIR/claude-bridge.json first: the merge-and-rewrite is
# idempotent, so a checksum-before/after comparison can't tell "rewrote the
# same content" apart from "never touched it" -- only absence does.
rm -f "$PI_HARNESS_TEST_AGENT_DIR/claude-bridge.json"

(
  unset PI_HARNESS_TEST_AGENT_DIR
  export PI_CODING_AGENT_DIR="$CODING_DIR"
  bash "$ROOT/install.sh" >/dev/null
)
assert_eq "$([ -f "$CODING_DIR/claude-bridge.json" ] && echo yes || echo no)" "yes" \
  "PI_HARNESS_TEST_AGENT_DIR unset: install writes claude-bridge.json into PI_CODING_AGENT_DIR"
assert_eq "$([ -L "$CODING_DIR/APPEND_SYSTEM.md" ] && echo yes || echo no)" "yes" \
  "PI_HARNESS_TEST_AGENT_DIR unset: install links APPEND_SYSTEM.md into PI_CODING_AGENT_DIR"
assert_eq "$([ -e "$PI_HARNESS_TEST_AGENT_DIR/claude-bridge.json" ] && echo yes || echo no)" "no" \
  "PI_HARNESS_TEST_AGENT_DIR unset: install does NOT also write to \$HOME/.pi/agent"

printf 'work\n' > "$CODING_DIR/account"
GET_OUT="$(
  unset PI_HARNESS_TEST_AGENT_DIR
  export PI_CODING_AGENT_DIR="$CODING_DIR"
  cd "$FIXHOME" && bash "$ROOT/bin/pi-acct" get
)"
assert_eq "$(printf '%s\n' "$GET_OUT" | grep -c '^work ')" "1" \
  "PI_HARNESS_TEST_AGENT_DIR unset: pi-acct get resolves the pointer from PI_CODING_AGENT_DIR"

chmod +x "$ROOT/test/fixtures/fake-claude"
SHIM_OUT="$(
  unset PI_HARNESS_TEST_AGENT_DIR
  export PI_CODING_AGENT_DIR="$CODING_DIR"
  export PI_HARNESS_CLAUDE_BIN="$ROOT/test/fixtures/fake-claude"
  cd "$FIXHOME" && bash "$ROOT/bin/claude-for-pi"
)"
assert_eq "$(printf '%s\n' "$SHIM_OUT" | sed -n 's/^CLAUDE_CONFIG_DIR=//p')" \
  "$FIXHOME/.claude-work" \
  "PI_HARNESS_TEST_AGENT_DIR unset: the shim also resolves CLAUDE_CONFIG_DIR via PI_CODING_AGENT_DIR"

# The exit-78 diagnostic must name the directory it ACTUALLY consulted
# (PI_CODING_AGENT_DIR here), or it lies to the next person debugging a
# fail-closed exit -- the coordinator's explicit concern about this heredoc.
rm "$CODING_DIR/account"
DIAG_ERR="$(
  unset PI_HARNESS_TEST_AGENT_DIR
  export PI_CODING_AGENT_DIR="$CODING_DIR"
  cd "$FIXHOME" && bash "$ROOT/bin/claude-for-pi" 2>&1 >/dev/null
)"
assert_eq "$(printf '%s\n' "$DIAG_ERR" | grep -c "$CODING_DIR/account")" "1" \
  "PI_HARNESS_TEST_AGENT_DIR unset: the exit-78 diagnostic names PI_CODING_AGENT_DIR's account file, not \$HOME/.pi/agent's"

# Item 5: a DANGLING symlink at either destination (`-e` follows
# symlinks, so a dangling one reads as absent) must be detected and
# REPAIRED, never left to abort the whole script with "File exists"
# under `set -e`. A fresh agent dir, not the one already populated
# above: a checksum/readlink comparison can't tell "repaired from a
# dangling link" apart from "first run as usual" starting from an
# already-installed fixture.
DANGLE_AGENT="$FIXHOME/dangling-agent"
mkdir -p "$DANGLE_AGENT/skills"
ln -s "$FIXHOME/.claude/skills/graphify-GONE" "$DANGLE_AGENT/skills/graphify"
ln -s "$ROOT/policy/APPEND_SYSTEM-GONE.md" "$DANGLE_AGENT/APPEND_SYSTEM.md"
assert_eq "$([ -L "$DANGLE_AGENT/skills/graphify" ] && [ ! -e "$DANGLE_AGENT/skills/graphify" ] && echo yes || echo no)" "yes" \
  "fixture sanity: the planted graphify link is actually dangling"
assert_eq "$([ -L "$DANGLE_AGENT/APPEND_SYSTEM.md" ] && [ ! -e "$DANGLE_AGENT/APPEND_SYSTEM.md" ] && echo yes || echo no)" "yes" \
  "fixture sanity: the planted APPEND_SYSTEM.md link is actually dangling"

DANGLE_OUT="$(
  unset PI_CODING_AGENT_DIR
  export PI_HARNESS_TEST_AGENT_DIR="$DANGLE_AGENT"
  bash "$ROOT/install.sh" 2>&1
)"
DANGLE_RC=$?
assert_status 0 "$DANGLE_RC" "install repairs dangling symlinks instead of aborting"
assert_eq "$(printf '%s\n' "$DANGLE_OUT" | grep -c '^install complete')" "1" \
  "install still reaches \"install complete\" with dangling links present"
assert_eq "$(readlink "$DANGLE_AGENT/skills/graphify")" "$FIXHOME/.claude/skills/graphify" \
  "the repaired graphify symlink now points at the real target"
assert_eq "$(readlink "$DANGLE_AGENT/APPEND_SYSTEM.md")" "$ROOT/policy/APPEND_SYSTEM.md" \
  "the repaired APPEND_SYSTEM.md symlink now points at the real target"

# Review finding 8: an existing claude-bridge.json that does not parse, or is
# not a JSON object, must stop the install and stay byte-identical. The
# old code reset it to {} and overwrote it, erasing every hand-added key.
BADJSON_AGENT="$FIXHOME/badjson-agent"; mkdir -p "$BADJSON_AGENT"
printf '{"customKey":"keepme",}\n' > "$BADJSON_AGENT/claude-bridge.json"   # trailing comma
cp "$BADJSON_AGENT/claude-bridge.json" "$FIXHOME/badjson.orig"
BADJSON_ERR="$(PI_HARNESS_TEST_AGENT_DIR="$BADJSON_AGENT" bash "$ROOT/install.sh" 2>&1 >/dev/null)"
BADJSON_RC=$?
assert_eq "$([ "$BADJSON_RC" -ne 0 ] && echo nonzero || echo zero)" "nonzero" \
  "install stops when the existing claude-bridge.json does not parse"
assert_eq "$(cmp -s "$BADJSON_AGENT/claude-bridge.json" "$FIXHOME/badjson.orig" && echo same || echo changed)" "same" \
  "install leaves an unparseable claude-bridge.json byte-identical"
assert_eq "$(printf '%s' "$BADJSON_ERR" | grep -cF "$BADJSON_AGENT/claude-bridge.json" || true)" "1" \
  "the error names the file that did not parse"
printf '[]\n' > "$BADJSON_AGENT/claude-bridge.json"
PI_HARNESS_TEST_AGENT_DIR="$BADJSON_AGENT" bash "$ROOT/install.sh" >/dev/null 2>&1
assert_eq "$(cat "$BADJSON_AGENT/claude-bridge.json")" "[]" \
  "install leaves a claude-bridge.json that is valid JSON but not an object unchanged"

# Review finding 9, end to end: a tilde value lands where pi reads it, and
# a relative value stops the install before it writes anything.
TILDE_CWD="$FIXHOME/tilde-cwd"; mkdir -p "$TILDE_CWD"
(
  unset PI_HARNESS_TEST_AGENT_DIR
  export PI_CODING_AGENT_DIR='~/.pi/tilde-agent'
  cd "$TILDE_CWD" && bash "$ROOT/install.sh" >/dev/null 2>&1
)
assert_eq "$([ -f "$FIXHOME/.pi/tilde-agent/claude-bridge.json" ] && echo yes || echo no)" "yes" \
  "PI_CODING_AGENT_DIR='~/...': install writes claude-bridge.json under \$HOME, where pi reads it"
assert_eq "$([ -e "$TILDE_CWD/~" ] && echo yes || echo no)" "no" \
  "PI_CODING_AGENT_DIR='~/...': install never creates a literal ~ directory in its cwd"
REL_ERR="$(
  unset PI_HARNESS_TEST_AGENT_DIR
  export PI_CODING_AGENT_DIR='rel/agent'
  cd "$TILDE_CWD" && bash "$ROOT/install.sh" 2>&1 >/dev/null
)"
REL_RC=$?
assert_eq "$([ "$REL_RC" -ne 0 ] && echo nonzero || echo zero)" "nonzero" \
  "a relative PI_CODING_AGENT_DIR stops the install"
assert_eq "$([ -e "$TILDE_CWD/rel" ] && echo yes || echo no)" "no" \
  "a relative PI_CODING_AGENT_DIR creates nothing in the install's cwd"
assert_eq "$(printf '%s' "$REL_ERR" | grep -c 'PI_CODING_AGENT_DIR' || true)" "1" \
  "the refusal names PI_CODING_AGENT_DIR"

# pi-acct must land on PATH. install.sh's closing line names `pi-acct`, so if the
# symlink is missing the installer prescribes a command that does not exist --
# which is exactly what reached a real terminal before this assertion existed.
BIN_FIX="$FIXHOME/localbin"; mkdir -p "$BIN_FIX"
PI_HARNESS_BIN_DIR="$BIN_FIX" bash "$ROOT/install.sh" >/dev/null 2>&1
# (the link-exists and link-target halves for pi-acct are asserted in the
# four-command loop below, together with lane/lanes/dispatch -- asserting
# them twice would inflate the denominator while testing nothing new.)
# The symlinked copy must actually run -- a link to a script that cannot
# find its own lib/ is worse than no link, because it fails quietly
assert_eq "$(PI_HARNESS_BIN_DIR="$BIN_FIX" "$BIN_FIX/pi-acct" status 2>&1 | head -1 | grep -c 'NAME')" "1" \
  "pi-acct runs through the symlink and finds lib/"

# --- Critical 2: EVERY command the docs name must be installed ---
# Only pi-acct was linked, so `bin/lane new auth work` -- step 1 of HUB.md's
# Preparing and Dispatch procedure -- exited 127 and the documented workflow could not
# run. Assert each of the four, individually, both as a link into THIS
# checkout and as something that actually executes through that link.
for cmd in pi-acct lane lanes dispatch; do
  assert_eq "$([ -L "$BIN_FIX/$cmd" ] && echo yes || echo no)" "yes" \
    "install puts $cmd on PATH"
  assert_eq "$(readlink "$BIN_FIX/$cmd")" "$ROOT/bin/$cmd" \
    "the $cmd link points at this checkout"
done

# Running through the link is a SEPARATE property from the link existing:
# all three new commands computed HERE from ${BASH_SOURCE[0]} without
# resolving the link, so $HERE/../lib did not exist. Measured before the
# fix: lane and dispatch printed "No such file or directory" for every lib
# they source, and the retired bin/board (Task 9) was worse -- it lost
# status_dir yet still printed a confident "0 lanes: 0 green, ..." -- an
# empty board that reads as a real one. So each assertion below checks the
# command's real output AND that no lib-sourcing error appears; the
# no-error half is what a link to a script that cannot find its own lib/
# fails.
# bin/lane resolves its repo root before parsing arguments, so it needs a
# real repo to reach its own usage line at all.
LANE_REPO="$FIXHOME/lanerepo"; mkdir -p "$LANE_REPO"; git -C "$LANE_REPO" init -q
LANE_OUT="$(cd "$LANE_REPO" && "$BIN_FIX/lane" 2>&1)"
assert_eq "$(printf '%s\n' "$LANE_OUT" | grep -c 'usage: lane')" "1" \
  "lane runs through the symlink and prints its own usage"
assert_eq "$(printf '%s\n' "$LANE_OUT" | grep -cE 'lib/(accounts|resolve)\.sh')" "0" \
  "lane finds lib/ through the symlink (no lib-sourcing error)"

# lanes is bin/board's replacement (Task 9): with no subcommand it falls
# through to its own usage, exit 2, which never touches the beads database
# -- no rig/isolation needed here, same shape as dispatch's bare-usage call
# below.
LANES_OUT="$("$BIN_FIX/lanes" 2>&1)"
assert_eq "$(printf '%s\n' "$LANES_OUT" | grep -c 'usage: lanes')" "1" \
  "lanes runs through the symlink and prints its own usage"
assert_eq "$(printf '%s\n' "$LANES_OUT" | grep -cE 'lib/beads\.sh')" "0" \
  "lanes finds lib/ through the symlink (no lib-sourcing error)"

DISPATCH_OUT="$(cd "$FIXHOME" && "$BIN_FIX/dispatch" 2>&1)"
assert_eq "$(printf '%s\n' "$DISPATCH_OUT" | grep -c 'usage: dispatch')" "1" \
  "dispatch runs through the symlink and prints its own usage"
assert_eq "$(printf '%s\n' "$DISPATCH_OUT" | grep -cE 'lib/(brief|dispatch)\.sh')" "0" \
  "dispatch finds lib/ through the symlink (no lib-sourcing error)"

# A stale link is repaired, not left pointing at nothing -- the same
# idempotence property already asserted for pi-acct, now for all four.
for cmd in pi-acct lane lanes dispatch; do
  rm -f "$BIN_FIX/$cmd"; ln -s "/nonexistent/stale/$cmd" "$BIN_FIX/$cmd"
done
PI_HARNESS_BIN_DIR="$BIN_FIX" bash "$ROOT/install.sh" >/dev/null 2>&1
STALE_REPAIRED=0
for cmd in pi-acct lane lanes dispatch; do
  [ "$(readlink "$BIN_FIX/$cmd")" = "$ROOT/bin/$cmd" ] && STALE_REPAIRED=$((STALE_REPAIRED+1))
done
assert_eq "$STALE_REPAIRED" "4" \
  "install repairs a stale link for all four commands (link_symlink stays idempotent)"

# --- the docledger plugin: found in the Claude settings, linked once, reached only through that link ---
DL_PLUG="$FIXHOME/plugsrc/docledger"; mkdir -p "$DL_PLUG/skills/docledger" "$DL_PLUG/skills/mq-docledger" "$DL_PLUG/src"
DL_AGENT="$FIXHOME/dl-agent"
mkdir -p "$FIXHOME/.claude"
printf '{"extraKnownMarketplaces":{"docledger-local":{"source":{"source":"directory","path":"%s"}}}}\n' "$DL_PLUG" > "$FIXHOME/.claude/settings.json"
PI_HARNESS_TEST_AGENT_DIR="$DL_AGENT" bash "$ROOT/install.sh" >/dev/null 2>&1
assert_eq "$(readlink "$DL_AGENT/plugins/docledger")" "$DL_PLUG" "install links the docledger plugin dir into the agent dir"
assert_eq "$(readlink "$DL_AGENT/skills/docledger")" "$DL_AGENT/plugins/docledger/skills/docledger" "the docledger skill goes through that link"
assert_eq "$(readlink "$DL_AGENT/skills/mq-docledger")" "$DL_AGENT/plugins/docledger/skills/mq-docledger" "the mq-docledger skill goes through that link"
assert_eq "$(grep -c "$DL_PLUG" "$ROOT/policy/cc-hooks.tsv")" "0" "the hook table never names the plugin's real location"
# docledger has no hook since its commit 445e39c, so the table has no docledger row.
# Goes red when: a row that calls a docledger script comes back while that script is gone.
assert_eq "$(grep -v '^#' "$ROOT/policy/cc-hooks.tsv" | grep -c 'docledger')" "0" "the hook table has no docledger row (docledger ships no hook)"
PI_HARNESS_TEST_AGENT_DIR="$DL_AGENT" bash "$ROOT/install.sh" 2>&1 | grep -c "docledger" | { read n; assert_eq "$n" "0" "a second install says nothing about docledger links (idempotent)"; }
ln -sfn /nonexistent/stale "$DL_AGENT/plugins/docledger"
PI_HARNESS_TEST_AGENT_DIR="$DL_AGENT" bash "$ROOT/install.sh" >/dev/null 2>&1
assert_eq "$(readlink "$DL_AGENT/plugins/docledger")" "$DL_PLUG" "a stale plugin link is repointed"
# Absent entry, or a directory that does not exist: silent, nothing created.
DL_AGENT2="$FIXHOME/dl-agent2"
printf '{"extraKnownMarketplaces":{"docledger-local":{"source":{"path":"%s/nope"}}}}\n' "$FIXHOME" > "$FIXHOME/.claude/settings.json"
PI_HARNESS_TEST_AGENT_DIR="$DL_AGENT2" bash "$ROOT/install.sh" >/dev/null 2>&1; RC=$?
assert_status 0 "$RC" "install succeeds when the docledger directory does not exist"
assert_eq "$([ -e "$DL_AGENT2/plugins" ] || [ -e "$DL_AGENT2/skills/docledger" ] && echo yes || echo no)" "no" "...and creates nothing docledger-related"
rm -f "$FIXHOME/.claude/settings.json"
PI_HARNESS_TEST_AGENT_DIR="$DL_AGENT2" bash "$ROOT/install.sh" >/dev/null 2>&1; RC=$?
assert_status 0 "$RC" "install succeeds with no Claude settings at all"
assert_eq "$([ -e "$DL_AGENT2/plugins" ] && echo yes || echo no)" "no" "...and creates no plugins dir"

# --- the model's own replies are never dropped (pi-lens retain) ---
# Goes red when: install stops making pi-lens re-send its added messages, or
# overwrites an owner's own choice.
RG_AGENT="$FIXHOME/rg-agent"; mkdir -p "$RG_AGENT"
lens_retain() { python3 -c "import json;print(json.load(open('$FIXHOME/.pi-lens/config.json'))['contextInjection']['retain'])"; }
assert_eq "$(lens_retain)" "True" "install turns on pi-lens contextInjection.retain where it was unset"
printf '{"contextInjection":{"retain":false},"lsp":{"enabled":false}}\n' > "$FIXHOME/.pi-lens/config.json"
PI_HARNESS_TEST_AGENT_DIR="$RG_AGENT" bash "$ROOT/install.sh" >/dev/null 2>&1
assert_eq "$(lens_retain)$(python3 -c "import json;print(json.load(open('$FIXHOME/.pi-lens/config.json'))['lsp']['enabled'])")" "FalseFalse" "install keeps an owner's own retain choice and every other pi-lens key"

# --- the package set (policy/pi-packages.json) ---
# Goes red when: install stops pinning the package set, so a package can update
# itself and change the system prompt or tool hash the transport reuses its
# process on. Fixture values differ from the manifest on purpose.
PK_AGENT="$FIXHOME/pkg-agent"; mkdir -p "$PK_AGENT"
printf '%s\n' '{"packages":["npm:mine@1.0.0","npm:pi-lens",{"source":"npm:pi-code@1.0.0","extensions":["extensions/all.ts"]},"npm:pi-lens@9.9.9"],"notices":{"cacheMisses":false,"other":1}}' > "$PK_AGENT/settings.json"
PK_OUT="$(PI_HARNESS_TEST_AGENT_DIR="$PK_AGENT" bash "$ROOT/install.sh" 2>&1)"
pk() { python3 -c "import json;c=json.load(open('$PK_AGENT/settings.json'));$1"; }
assert_eq "$(pk "print(c['packages'][0])")" "npm:mine@1.0.0" "install keeps an owner's own package, first, as it was"
assert_eq "$(pk "print(c['packages'][1])")" "npm:pi-lens@4.5.3" "install pins an unpinned package in its own place"
assert_eq "$(pk "print(c['packages'][2])")" "$(python3 -c "import json;print([e for e in json.load(open('$ROOT/policy/pi-packages.json'))['packages'] if isinstance(e,dict) and e['source'].startswith('npm:pi-code@')][0])")" \
  "install replaces an entry with a different version and filter by the manifest's"
assert_eq "$(pk "print(sum(1 for e in c['packages'] if (e if isinstance(e,str) else e['source']).startswith('npm:pi-lens')))")" "1" \
  "install drops a second entry for the same package"
assert_eq "$(pk "print(len(c['packages']))")" "$(python3 -c "import json;print(len(json.load(open('$ROOT/policy/pi-packages.json'))['packages'])+1)")" \
  "install adds every manifest package that was missing"
assert_eq "$(pk "print(all('@' in (e if isinstance(e,str) else e['source'])[5:] for e in c['packages'][1:]))")" "True" \
  "every package from the manifest carries an exact version"
assert_eq "$(pk "print(c['notices'])")" "{'cacheMisses': False, 'other': 1}" "install never overwrites an owner's notice setting"
assert_eq "$(printf '%s' "$PK_OUT" | grep -c 'settings.json packages: replaced npm:pi-lens with npm:pi-lens@4.5.3')" "1" "install says which entry it replaced, with both versions"
PK_SUM="$(md5 -q "$PK_AGENT/settings.json" 2>/dev/null || md5sum "$PK_AGENT/settings.json")"
PK_OUT2="$(PI_HARNESS_TEST_AGENT_DIR="$PK_AGENT" bash "$ROOT/install.sh" 2>&1)"
assert_eq "$(md5 -q "$PK_AGENT/settings.json" 2>/dev/null || md5sum "$PK_AGENT/settings.json")" "$PK_SUM" "a second install leaves settings.json unchanged"
assert_eq "$(printf '%s' "$PK_OUT2" | grep -c 'settings.json packages match')" "1" "...and says the packages match"
printf '{"packages":"npm:x"}\n' > "$PK_AGENT/settings.json"
PI_HARNESS_TEST_AGENT_DIR="$PK_AGENT" bash "$ROOT/install.sh" >/dev/null 2>&1
assert_eq "$([ $? -ne 0 ] && echo stopped || echo continued)$(cat "$PK_AGENT/settings.json")" 'stopped{"packages":"npm:x"}' \
  "install stops, file untouched, when packages is not a list"
assert_eq "$(python3 -c "import json;print(json.load(open('$SETTINGS'))['notices']['cacheMisses'])")" "True" \
  "install turns on cache-miss notices where nothing was set"

# --- the advisor model ---
ADV="$FIXHOME/.config/rpiv-advisor/advisor.json"
assert_eq "$(python3 -c "import json;print(json.load(open('$ADV'))['modelKey'])")" \
  "$(python3 -c "import json;print(json.load(open('$ROOT/policy/pi-packages.json'))['advisor']['modelKey'])")" "install sets the advisor model where none was set"
assert_eq "$(python3 -c "import json;print('_comment' in json.load(open('$ADV')))")" "False" "...without the manifest's comment"
printf '{"modelKey":"claude-acct/b/claude-haiku-5-5","x":1}\n' > "$ADV"
bash "$ROOT/install.sh" >/dev/null 2>&1
assert_eq "$(cat "$ADV")" '{"modelKey":"claude-acct/b/claude-haiku-5-5","x":1}' "install never overwrites an advisor model the owner chose"
# Goes red when: an advisor model on the retired claude-sdk provider survives.
printf '{"modelKey":"claude-sdk/claude-haiku-5-5","x":1}\n' > "$ADV"
bash "$ROOT/install.sh" >/dev/null 2>&1
assert_eq "$(python3 -c "import json;d=json.load(open('$ADV'));print(d['modelKey'],d['x'])")" "claude-acct/auto/claude-haiku-5-5 1" \
  "install moves a claude-sdk advisor model to claude-acct/auto, same model, other keys kept"
# --- package drift, reported at the end of every install ---
# Goes red when: install stops running bin/pi-packages-check, so drift after
# `pi update` stays unseen, or a drift stops the install instead of being reported.
DR_AGENT="$FIXHOME/drift-agent"; mkdir -p "$DR_AGENT"
DR_OUT="$(PI_HARNESS_TEST_AGENT_DIR="$DR_AGENT" bash "$ROOT/install.sh" 2>&1)"; DR_RC=$?
assert_status 0 "$DR_RC" "install succeeds when packages are not installed yet"
assert_eq "$(printf '%s\n' "$DR_OUT" | grep -c '^package drift (bin/pi-packages-check):')$(printf '%s\n' "$DR_OUT" | grep -c '^  pi-lens: not installed')" "11" \
  "install reports each package pi has not installed, as drift"
# The same agent dir with every package installed at its pin reports a match.
python3 - "$ROOT/policy/pi-packages.json" "$DR_AGENT/npm/node_modules" "$ROOT/lib" <<'PYX'
import json, os, subprocess, sys
sys.path.insert(0, sys.argv[3]); from pispec import source, split
for e in json.load(open(sys.argv[1]))["packages"]:
    name, ver = split(source(e))
    if source(e).startswith("git:"):
        # pi clones a git package and checks out the pin: a detached HEAD at it.
        d = os.path.join(os.path.dirname(os.path.dirname(sys.argv[2])), "git", source(e)[4:].partition("@")[0])
        subprocess.run(["git", "init", "-q", d], check=True)
        open(os.path.join(d, ".git", "HEAD"), "w").write(ver + "\n")
        continue
    d = os.path.join(sys.argv[2], name); os.makedirs(d, exist_ok=True)
    json.dump({"name": name, "version": ver}, open(os.path.join(d, "package.json"), "w"))
PYX
DR_OUT="$(PI_HARNESS_TEST_AGENT_DIR="$DR_AGENT" bash "$ROOT/install.sh" 2>&1)"
assert_eq "$(printf '%s\n' "$DR_OUT" | grep -c '^packages: the installed set matches policy/pi-packages.json')$(printf '%s\n' "$DR_OUT" | grep -c 'package drift')" "10" \
  "install reports a match once every package is installed at its pin"
# One package at another version is drift again, named with both versions.
python3 -c "import json;p='$DR_AGENT/npm/node_modules/pi-lens/package.json';d=json.load(open(p));d['version']='9.9.9';json.dump(d,open(p,'w'))"
DR_OUT="$(PI_HARNESS_TEST_AGENT_DIR="$DR_AGENT" bash "$ROOT/install.sh" 2>&1)"
assert_eq "$(printf '%s\n' "$DR_OUT" | grep '^  pi-lens:' | grep -c '9.9.9')" "1" \
  "install reports a package installed at a version other than its pin"

# --- docledger's MCP server is registered only while its src/cli.ts exists ---
# Goes red when: install registers an MCP server for a docledger checkout with
# no src/cli.ts (pi then starts a broken server on every launch), or stops
# registering it when the file is there. A fake pi records the calls, so this
# runs with the MCP step on.
FAKEPI="$FIXHOME/fakepi"; mkdir -p "$FAKEPI"
cat > "$FAKEPI/pi" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_PI_LOG"
exit 0
SH
chmod +x "$FAKEPI/pi"
DLM_AGENT="$FIXHOME/dlm-agent"; mkdir -p "$DLM_AGENT"
export FAKE_PI_LOG="$FIXHOME/fakepi.log"; : > "$FAKE_PI_LOG"
printf '{"extraKnownMarketplaces":{"docledger-local":{"source":{"source":"directory","path":"%s"}}}}\n' "$DL_PLUG" > "$FIXHOME/.claude/settings.json"
rm -f "$DL_PLUG/src/cli.ts"
( unset PI_HARNESS_SKIP_MCP; PATH="$FAKEPI:$PATH" PI_HARNESS_TEST_AGENT_DIR="$DLM_AGENT" bash "$ROOT/install.sh" >/dev/null 2>&1 )
# The docledger block ran (its plugin link exists), so the missing add is the guard at work.
assert_eq "$(readlink "$DLM_AGENT/plugins/docledger")" "$DL_PLUG" "fixture sanity: install found docledger and linked it"
assert_eq "$(grep -c '^mcp add jcodemunch' "$FAKE_PI_LOG")$(grep -c '^mcp add docledger' "$FAKE_PI_LOG")" "10" \
  "with no docledger src/cli.ts, install registers jcodemunch and not docledger"
: > "$FAKE_PI_LOG"; touch "$DL_PLUG/src/cli.ts"
( unset PI_HARNESS_SKIP_MCP; PATH="$FAKEPI:$PATH" PI_HARNESS_TEST_AGENT_DIR="$DLM_AGENT" bash "$ROOT/install.sh" >/dev/null 2>&1 )
assert_eq "$(grep -c "^mcp add docledger -- bun run $DLM_AGENT/plugins/docledger/src/cli.ts mcp" "$FAKE_PI_LOG")" "1" \
  "with src/cli.ts present, install registers docledger through the agent-dir link"
rm -f "$DL_PLUG/src/cli.ts" "$FIXHOME/.claude/settings.json"

assert_summary
