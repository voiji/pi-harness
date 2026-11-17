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

# Item 5: `[ ! -e dest ]` follows symlinks, so a DANGLING link (the kit
# itself moved or was renamed, e.g.) reads as absent -- `ln -s` then
# fails "File exists" under `set -e` and this script aborts, silently
# never reaching "install complete" and never repairing anything. `-L`
# does not follow, so it catches a dangling link whether or not its
# target exists; a link whose target has simply changed is repointed
# the same way. A real file or directory sitting at dest is left alone.
link_symlink() { # <target> <dest> <label>
  local target="$1" dest="$2" label="$3"
  if [ -L "$dest" ]; then
    if [ "$(readlink "$dest")" != "$target" ]; then
      rm -f "$dest"; ln -s "$target" "$dest"; echo "relinked $label"
    fi
  elif [ ! -e "$dest" ]; then
    ln -s "$target" "$dest"; echo "linked $label"
  fi
  return 0   # "nothing needed doing" (a real file at dest, or an
             # already-correct link) is success, never a set -e abort
}

SRC="${HOME-}/.claude/skills/graphify"
[ -d "$SRC" ] && link_symlink "$SRC" "$AGENT/skills/graphify" "graphify"

if [ -z "${PI_HARNESS_SKIP_MCP:-}" ]; then
  pi mcp list 2>/dev/null | grep -q jcodemunch || pi mcp add jcodemunch -- uvx jcodemunch-mcp
  echo "jcodemunch registered"
fi

link_symlink "$ROOT/policy/APPEND_SYSTEM.md" "$AGENT/APPEND_SYSTEM.md" "APPEND_SYSTEM.md"

echo "install complete. next: pi-acct set <name>"
