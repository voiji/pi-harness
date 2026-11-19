#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$ROOT/lib/accounts.sh"
AGENT="$(pi_agent_dir)" || { printf 'install: %s\n' "$(pi_agent_dir_error)" >&2; exit 1; }   # review finding 9
mkdir -p "$AGENT/skills"

SHIM="$ROOT/bin/claude-for-pi"
python3 - "$AGENT/claude-sdk.json" "$SHIM" <<'PY'
import json, os, sys
path, shim = sys.argv[1], sys.argv[2]
cfg = {}
# Review finding 8: an existing file that does not parse, or is not a JSON
# object, stops the install and stays untouched. Resetting it to {} would
# silently erase every hand-added key on the next write below.
if os.path.exists(path):
    try:
        with open(path) as f: cfg = json.load(f)
    except Exception as e:
        sys.exit(f"install: {path} is not valid JSON ({e}); fix or move it, then re-run. Nothing was changed.")
    if not isinstance(cfg, dict):
        sys.exit(f"install: {path} is valid JSON but not an object; fix or move it, then re-run. Nothing was changed.")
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

# Put the commands on PATH. Without this, install.sh's own closing line tells
# the operator to run a command that does not exist -- flagged in review and
# shipped anyway, which is how it reached a real terminal. It then shipped
# AGAIN, three times over, in the sub-project that added lane/board/dispatch:
# only pi-acct was linked here, so `bash bin/lane new auth work` -- step 1 of
# docs/HUB.md's Dispatching procedure -- exited 127 and the documented
# workflow did not run at all. Every command the docs name is linked here.
# BIN_DIR is overridable so the suite can point it at a fixture.
PI_HARNESS_COMMANDS='pi-acct lane board dispatch parked verdict heartbeat lanes'
BIN_DIR="${PI_HARNESS_BIN_DIR:-${HOME-}/.local/bin}"
if [ -d "$BIN_DIR" ]; then
  for cmd in $PI_HARNESS_COMMANDS; do
    link_symlink "$ROOT/bin/$cmd" "$BIN_DIR/$cmd" "$cmd on PATH ($BIN_DIR)"
  done
else
  echo "note: $BIN_DIR does not exist; run the commands as $ROOT/bin/<name>"
fi

# The record must stay in git. bd's own .gitignore excludes embeddeddolt/
# (spec fact 26), so the database is NOT committed -- and the 14 markdown
# rows this kit deletes WERE. Without this export the move to beads makes
# the record less durable than the markdown it replaces, which is the one
# way this design could be a regression. `bd hooks install` chains a
# pre-commit hook; the export refresh rides on it.
if [ -d "$ROOT/.beads" ] && [ -z "${PI_HARNESS_SKIP_BEADS_HOOKS:-}" ]; then
  ( cd "$ROOT" && bd --actor hub hooks install >/dev/null 2>&1 ) || true
  HOOK="$ROOT/.git/hooks/pre-commit"
  if [ -f "$HOOK" ] && ! grep -q 'pi-harness export refresh' "$HOOK"; then
    # Review finding (Important 4): swallowing bd's own stderr and falling
    # back to `|| true` let a missing/erroring bd through with a stale
    # export and NO signal. This must stay non-blocking (a repo that
    # cannot be committed without bd installed is worse), but it must be
    # loud: bd's own error text is no longer redirected away, and on
    # failure a warning naming the file is printed to stderr before the
    # commit is let through.
    #
    # Important 5 (round 2): `bd export > "$F"` truncates $F before bd
    # even runs, so a missing/erroring bd destroyed the committed record
    # it exists to protect -- strictly worse than lib/status.sh (the file
    # this plan deletes in Task 9), which always wrote through a
    # temp-plus-mv so a failed write could never destroy the previous
    # value. Write to a temp path in the SAME directory first; move it
    # into place only once bd has actually exited 0; on failure remove
    # the temp file and leave the existing export byte-for-byte untouched.
    cat <<HOOKEOF >> "$HOOK"

# pi-harness export refresh
F="$ROOT/.beads/export.jsonl"
TMP="\$F.tmp.\$\$"
if bd --actor hub export > "\$TMP"; then
  mv "\$TMP" "\$F" && git add "\$F" || echo "warning: pi-harness export refresh: could not update \$F" >&2
else
  RC=\$?
  rm -f "\$TMP"
  echo "warning: pi-harness export refresh failed (bd exited \$RC); \$F left unchanged" >&2
fi
HOOKEOF
    echo "pre-commit export refresh installed"
  fi
fi

if [ -L "$BIN_DIR/pi-acct" ]; then
  echo "install complete. next: pi-acct set <name>, then lane new <name> <account>"
else
  echo "install complete. next: $ROOT/bin/pi-acct set <name>"
fi
