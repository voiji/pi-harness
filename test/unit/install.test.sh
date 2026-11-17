#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"   # pins python3 so it resolves regardless of cwd

FIXHOME="$(mktemp -d)"; trap 'rm -rf "$FIXHOME"' EXIT
export HOME="$FIXHOME"; export PI_AGENT_DIR="$FIXHOME/.pi/agent"
mkdir -p "$PI_AGENT_DIR" "$FIXHOME/.claude/skills/graphify"
printf '{"maxSessions":3,"idleMinutes":20}\n' > "$PI_AGENT_DIR/claude-sdk.json"
export PI_HARNESS_SKIP_MCP=1   # `pi mcp add` is exercised live in smoke, not here

bash "$ROOT/install.sh" >/dev/null
assert_eq "$(python3 -c "import json;print(json.load(open('$PI_AGENT_DIR/claude-sdk.json'))['pathToClaudeCodeExecutable'])")" \
  "$ROOT/bin/claude-for-pi" "install points claude-sdk.json at the shim by absolute path"
assert_eq "$(python3 -c "import json;print(json.load(open('$PI_AGENT_DIR/claude-sdk.json'))['maxSessions'])")" \
  "3" "install preserves existing keys"
assert_eq "$([ -L "$PI_AGENT_DIR/skills/graphify" ] && echo yes || echo no)" "yes" \
  "install symlinks the graphify skill"
assert_eq "$([ -L "$PI_AGENT_DIR/APPEND_SYSTEM.md" ] && echo yes || echo no)" "yes" \
  "install symlinks APPEND_SYSTEM.md"
assert_eq "$(readlink "$PI_AGENT_DIR/APPEND_SYSTEM.md")" "$ROOT/policy/APPEND_SYSTEM.md" \
  "APPEND_SYSTEM.md symlink points at the policy file"

# Capture state after first run
CHECKSUM_AFTER_FIRST=$(python3 -c "import hashlib; print(hashlib.md5(open('$PI_AGENT_DIR/claude-sdk.json', 'rb').read()).hexdigest())")
SYMLINK_TARGET_FIRST=$(readlink "$PI_AGENT_DIR/skills/graphify")
APPEND_TARGET_FIRST=$(readlink "$PI_AGENT_DIR/APPEND_SYSTEM.md")

bash "$ROOT/install.sh" >/dev/null
assert_status 0 $? "install exits 0 on second run"

# Verify idempotence: JSON byte-identical
CHECKSUM_AFTER_SECOND=$(python3 -c "import hashlib; print(hashlib.md5(open('$PI_AGENT_DIR/claude-sdk.json', 'rb').read()).hexdigest())")
assert_eq "$CHECKSUM_AFTER_SECOND" "$CHECKSUM_AFTER_FIRST" "install is idempotent (JSON unchanged)"

# Verify idempotence: symlink unchanged
SYMLINK_TARGET_SECOND=$(readlink "$PI_AGENT_DIR/skills/graphify")
assert_eq "$SYMLINK_TARGET_SECOND" "$SYMLINK_TARGET_FIRST" "install is idempotent (symlink unchanged)"

# Verify APPEND_SYSTEM.md idempotence by reading the real symlink target, not just
# the second run's exit code (an unconditional ln -s on an existing file target can
# still exit nonzero and get masked, or exit 0 via -f and silently repoint the link)
APPEND_TARGET_SECOND=$(readlink "$PI_AGENT_DIR/APPEND_SYSTEM.md")
assert_eq "$APPEND_TARGET_SECOND" "$APPEND_TARGET_FIRST" \
  "install is idempotent (APPEND_SYSTEM.md symlink unchanged)"

# Verify no nested symlink was created by unconditional ln -s
NESTED_EXISTS="$([ -e "$PI_AGENT_DIR/skills/graphify/graphify" ] && echo yes || echo no)"
assert_eq "$NESTED_EXISTS" "no" "install is idempotent (no nested symlink)"

# Verify no temp files left behind
TMPFILES="$(find "$PI_AGENT_DIR" -name "*.tmp*" 2>/dev/null | wc -l | tr -d ' ')"
assert_eq "$TMPFILES" "0" "install is idempotent (no temp files)"

assert_summary
