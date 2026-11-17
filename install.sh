#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$ROOT/lib/accounts.sh"
AGENT="$(pi_agent_dir)"
mkdir -p "$AGENT/skills"

SHIM="$ROOT/bin/claude-for-pi"
python3 - "$AGENT/claude-sdk.json" "$SHIM" <<'PY'
import json, os, sys
path, shim = sys.argv[1], sys.argv[2]
cfg = {}
if os.path.exists(path):
    try: cfg = json.load(open(path))
    except Exception: cfg = {}
cfg.setdefault("maxSessions", 3); cfg.setdefault("idleMinutes", 20)
cfg["pathToClaudeCodeExecutable"] = shim          # absolute: pi resolves no relative paths here
tmp = path + ".tmp"
json.dump(cfg, open(tmp, "w"), indent=2); os.replace(tmp, path)
print(f"claude-sdk.json -> {shim}")
PY

SRC="${HOME-}/.claude/skills/graphify"
if [ -d "$SRC" ] && [ ! -e "$AGENT/skills/graphify" ]; then
  ln -s "$SRC" "$AGENT/skills/graphify"; echo "linked graphify"
fi

if [ -z "${PI_HARNESS_SKIP_MCP:-}" ]; then
  pi mcp list 2>/dev/null | grep -q jcodemunch || pi mcp add jcodemunch -- uvx jcodemunch-mcp
  echo "jcodemunch registered"
fi

if [ ! -e "$AGENT/APPEND_SYSTEM.md" ]; then
  ln -s "$ROOT/policy/APPEND_SYSTEM.md" "$AGENT/APPEND_SYSTEM.md"; echo "linked APPEND_SYSTEM.md"
fi

echo "install complete. next: pi-acct set <name>"
