#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"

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

bash "$ROOT/install.sh" >/dev/null
assert_status 0 $? "install is idempotent"

assert_summary
