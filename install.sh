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

# The package set: policy/pi-packages.json, pinned. The transport reuses its
# live Claude Code process only while the system prompt and the declared tool
# hash stay the same, so an unpinned package that updates itself can drop the
# prompt cache with no error. A manifest entry replaces the settings.json
# entry for the same package (same name, any version or filter); packages the
# owner added stay, in place. Settings under "settings" are only filled in,
# never overwritten. pi installs a configured package on its next start.
python3 - "$AGENT/settings.json" "$ROOT/policy/pi-packages.json" "$ROOT/lib" <<'PY'
import json, os, sys
path, manifest_path = sys.argv[1], sys.argv[2]
sys.path.insert(0, sys.argv[3]); import pispec
manifest = json.load(open(manifest_path))
cfg = {}
if os.path.exists(path):
    try:
        with open(path) as f: cfg = json.load(f)
    except Exception as e:
        sys.exit(f"install: {path} is not valid JSON ({e}); fix or move it, then re-run. Nothing was changed.")
    if not isinstance(cfg, dict):
        sys.exit(f"install: {path} is valid JSON but not an object; fix or move it, then re-run. Nothing was changed.")

name = pispec.key

packages = cfg.get("packages")
if packages is None: packages = []
if not isinstance(packages, list):
    sys.exit(f"install: {path} has a \"packages\" value that is not a list; fix it, then re-run. Nothing was changed.")
wanted = {name(e): e for e in manifest["packages"]}
merged, placed, changes = [], set(), []
for e in packages:
    n = name(e)
    if n in wanted and n not in placed:
        if e != wanted[n]:
            src = pispec.source
            changes.append(f"replaced {src(e)} with {src(wanted[n])}" + ("" if src(e) != src(wanted[n]) else " (filter)"))
        merged.append(wanted[n]); placed.add(n)
    elif n not in wanted:
        merged.append(e)
    else:
        changes.append(f"dropped a second entry for {n}")
for n, e in wanted.items():
    if n not in placed: merged.append(e); changes.append(f"added {n}")
cfg["packages"] = merged

def fill(dst, src, prefix):
    for k, v in src.items():
        if isinstance(v, dict) and isinstance(dst.get(k), dict): fill(dst[k], v, prefix + k + ".")
        elif k not in dst: dst[k] = v; changes.append(f"set {prefix}{k}")
fill(cfg, manifest.get("settings", {}), "")

if changes:
    tmp = path + ".tmp"
    with open(tmp, "w") as f: json.dump(cfg, f, indent=2)
    os.replace(tmp, path)
    for c in changes: print(f"settings.json packages: {c}")
else:
    print("settings.json packages match policy/pi-packages.json")
PY

# The startup model. With no default in settings.json pi picks one
# "automatically", and with a GEMINI_API_KEY in the environment that is a
# Google model: measured, every session opened on google/gemini-4-argon and
# errored, and every child spawned without a model did the same before its
# parent redid the work itself. Only an absent default is filled in -- one
# the owner chose (pi's own Ctrl+S saves here) is never overwritten.
#
# The default must be a model in pi's BUNDLED catalog. Measured: a newer id
# that the claude-sdk extension only learns at runtime (claude-fable-5-2)
# is accepted by --model but, as a settings default, silently falls back to
# automatic selection -- i.e. straight back to Gemini.
DEFAULT_MODEL="${PI_HARNESS_DEFAULT_MODEL:-claude-sdk/claude-opus-5-5}"
python3 - "$AGENT/settings.json" "$DEFAULT_MODEL" <<'PY'
import json, os, sys
path, model = sys.argv[1], sys.argv[2]
provider, _, model_id = model.partition("/")
if not provider or not model_id:
    sys.exit(f"install: PI_HARNESS_DEFAULT_MODEL must be provider/model, got {model!r}. Nothing was changed.")
cfg = {}
if os.path.exists(path):
    try:
        with open(path) as f: cfg = json.load(f)
    except Exception as e:
        sys.exit(f"install: {path} is not valid JSON ({e}); fix or move it, then re-run. Nothing was changed.")
    if not isinstance(cfg, dict):
        sys.exit(f"install: {path} is valid JSON but not an object; fix or move it, then re-run. Nothing was changed.")
if "defaultProvider" in cfg or "defaultModel" in cfg:
    print(f"settings.json keeps its startup model ({cfg.get('defaultProvider')}/{cfg.get('defaultModel')})")
else:
    cfg["defaultProvider"], cfg["defaultModel"] = provider, model_id
    tmp = path + ".tmp"
    with open(tmp, "w") as f: json.dump(cfg, f, indent=2)
    os.replace(tmp, path)
    print(f"settings.json startup model -> {model}")
PY

# The advisor model (@moguw/pi-advisor reads rpiv-advisor/advisor.json).
# Filled in only when no model is set: a choice made with /advisor stays.
python3 - "$ROOT/policy/pi-packages.json" <<'PY'
import json, os, sys
want = {k: v for k, v in json.load(open(sys.argv[1])).get("advisor", {}).items() if not k.startswith("_")}
if not want: sys.exit(0)
xdg = (os.environ.get("XDG_CONFIG_HOME") or "").strip()
xdg = os.path.expanduser(xdg) if xdg in ("~",) or xdg.startswith("~/") else xdg
base = xdg if xdg and os.path.isabs(xdg) else os.path.join(os.path.expanduser("~"), ".config")
path = os.path.join(base, "rpiv-advisor", "advisor.json")
cfg = {}
if os.path.exists(path):
    try:
        with open(path) as f: cfg = json.load(f)
    except Exception as e:
        print(f"WARNING: {path} is not valid JSON ({e}); advisor model left alone.", file=sys.stderr); sys.exit(0)
    if not isinstance(cfg, dict):
        print(f"WARNING: {path} is not a JSON object; advisor model left alone.", file=sys.stderr); sys.exit(0)
if cfg.get("modelKey"):
    print(f"advisor keeps its model ({cfg['modelKey']})"); sys.exit(0)
cfg.update(want)
os.makedirs(os.path.dirname(path), exist_ok=True)
tmp = path + ".tmp"
with open(tmp, "w") as f: json.dump(cfg, f, indent=2)
os.replace(tmp, path)
print(f"advisor model -> {want.get('modelKey')}")
PY

# The destructive-command row in policy/cc-hooks.tsv does nothing until
# cc-safety-net is on PATH. Not installed here: it is a global npm tool.
command -v cc-safety-net >/dev/null 2>&1 || echo "note: cc-safety-net is not installed; the destructive-command guard is off until you run: npm i -g cc-safety-net"

# The provider must never drop the model's own replies. Measured 2026-11-24: a
# message pi-lens adds to one request (it is not in pi's transcript) makes
# pi-claude-subscription miss its newest resume point; it then resumed at an
# older one and sent only the user messages after it, so the model answered
# without having seen three of its own replies. Two settings close it, and both
# are redone here because `pi update` rewrites the package:
#   1. pi-lens re-sends its added messages unchanged (contextInjection.retain),
#      so the newest resume point keeps matching. Only an absent key is set.
#   2. the provider refuses an older resume point when assistant messages would
#      be dropped. Upstream:
#      https://github.com/jkeskikangas/pi-claude-subscription/issues/7
# Remove step 2 once the upstream issue ships in a release.
python3 - "${HOME-}/.pi-lens/config.json" "$AGENT/npm/node_modules/pi-claude-subscription/src/provider.ts" <<'PY'
import json, os, sys
cfg_path, provider = sys.argv[1], sys.argv[2]
cfg = {}
if os.path.exists(cfg_path):
    try:
        with open(cfg_path) as f: cfg = json.load(f)
    except Exception as e:
        sys.exit(f"install: {cfg_path} is not valid JSON ({e}); fix or move it, then re-run. Nothing was changed.")
    if not isinstance(cfg, dict) or not isinstance(cfg.get("contextInjection", {}), dict):
        sys.exit(f"install: {cfg_path} has an unexpected shape; fix or move it, then re-run. Nothing was changed.")
if "retain" not in cfg.get("contextInjection", {}):
    cfg.setdefault("contextInjection", {})["retain"] = True
    os.makedirs(os.path.dirname(cfg_path), exist_ok=True)
    tmp = cfg_path + ".tmp"
    with open(tmp, "w") as f: json.dump(cfg, f, indent=2)
    os.replace(tmp, cfg_path)
    print("pi-lens contextInjection.retain -> true")

if os.path.exists(provider):                      # absent package: nothing to guard
    GUARD = 'if (t.messages.slice(k).some((m) => m.role === "assistant")) break;'
    ANCHOR = 'if (t.messages[k - 1].role !== "assistant") continue;\n'
    with open(provider) as f: src = f.read()
    if GUARD in src:
        pass
    elif src.count(ANCHOR) == 1:
        line = src[:src.index(ANCHOR)].rsplit("\n", 1)[-1] + ANCHOR      # the anchor with its indent
        indent = line[:len(line) - len(line.lstrip())]
        tmp = provider + ".tmp"
        with open(tmp, "w") as f: f.write(src.replace(line, line + indent + "// pi-harness: an older resume point would drop these replies; replay the history.\n" + indent + GUARD + "\n"))
        os.replace(tmp, provider)
        print("pi-claude-subscription resume guard applied")
    else:
        # Not fatal: the package may have fixed it another way. Said out loud so it is checked.
        print(f"WARNING: pi-claude-subscription resume guard NOT applied: {provider} changed shape. See https://github.com/jkeskikangas/pi-claude-subscription/issues/7", file=sys.stderr)
else:
    # policy/pi-packages.json lists the package, and pi installs it on its next
    # start. Pinned to the version this patch was tested on, pi does not reinstall
    # it later (it reinstalls only when the installed version misses the spec).
    print("note: pi-claude-subscription is not installed yet; start pi once, then re-run install.sh to apply the resume guard")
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

# Skills that live in Claude Code's own skills dir and are not in ~/.agents/skills
# (which pi reads by itself). One copy, linked: the two harnesses cannot drift.
for skill in graphify earn-the-green park-with-a-condition one-fact-one-place latent-affordances; do
  SRC="${HOME-}/.claude/skills/$skill"
  [ -d "$SRC" ] && link_symlink "$SRC" "$AGENT/skills/$skill" "$skill"
done

if [ -z "${PI_HARNESS_SKIP_MCP:-}" ]; then
  pi mcp list 2>/dev/null | grep -q jcodemunch || pi mcp add jcodemunch -- uvx jcodemunch-mcp
  echo "jcodemunch registered"
fi

# The docledger Claude Code plugin. Its directory is read from the Claude settings
# (extraKnownMarketplaces["docledger-local"]) in this one place and linked to a stable
# path inside the agent dir; skills, the MCP server and the hook rows in
# policy/cc-hooks.tsv (CLAUDE_PLUGIN_ROOT) all go through that link. Silent when the
# entry or the directory is absent.
DOCLEDGER="$(python3 - "${HOME-}/.claude/settings.json" <<'PY' 2>/dev/null || true
import json, os, sys
try:
    p = json.load(open(sys.argv[1]))["extraKnownMarketplaces"]["docledger-local"]["source"]["path"]
    if isinstance(p, str) and os.path.isdir(p): print(p)
except Exception:
    pass
PY
)"
if [ -n "$DOCLEDGER" ]; then
  mkdir -p "$AGENT/plugins"
  link_symlink "$DOCLEDGER" "$AGENT/plugins/docledger" "docledger plugin"
  for skill in docledger mq-docledger; do
    [ -d "$DOCLEDGER/skills/$skill" ] && link_symlink "$AGENT/plugins/docledger/skills/$skill" "$AGENT/skills/$skill" "$skill"
  done
  # docledger dropped src/cli.ts in its commit 445e39c (see policy/cc-hooks.tsv), so
  # register its MCP server only while that file exists: an entry for a missing
  # file makes pi start a broken server on every launch.
  if [ -z "${PI_HARNESS_SKIP_MCP:-}" ] && [ -f "$DOCLEDGER/src/cli.ts" ]; then
    pi mcp list 2>/dev/null | grep -q '^docledger:' || pi mcp add docledger -- bun run "$AGENT/plugins/docledger/src/cli.ts" mcp
    echo "docledger registered"
  fi
fi

link_symlink "$ROOT/policy/APPEND_SYSTEM.md" "$AGENT/APPEND_SYSTEM.md" "APPEND_SYSTEM.md"

# The spawn guard: pi auto-loads extensions from the agent dir, in every
# session and every child, so a spawn with no model or thinking level is
# refused wherever it is attempted. See extensions/spawn-guard.ts.
mkdir -p "$AGENT/extensions"
link_symlink "$ROOT/extensions/spawn-guard.ts" "$AGENT/extensions/pi-harness-spawn-guard.ts" "spawn guard extension"
# The Claude Code hook bridge: runs the hook commands in policy/cc-hooks.tsv
# (owed-verification block, jCodeMunch steering and reindex, child edit
# snapshots) on pi's tool events. See extensions/cc-hooks.ts.
link_symlink "$ROOT/extensions/cc-hooks.ts" "$AGENT/extensions/pi-harness-cc-hooks.ts" "Claude Code hook bridge extension"
# claude-acct/<account>/<model>: Claude on a chosen account. See extensions/claude-acct.ts.
link_symlink "$ROOT/extensions/claude-acct.ts" "$AGENT/extensions/pi-harness-claude-acct.ts" "claude-acct provider extension"

# Put the commands on PATH. Without this, install.sh's own closing line tells
# the operator to run a command that does not exist -- flagged in review and
# shipped anyway, which is how it reached a real terminal. It then shipped
# AGAIN, three times over, in the sub-project that added lane/board/dispatch:
# only pi-acct was linked here, so `bash bin/lane new auth work` -- step 1 of
# docs/HUB.md's Preparing and Dispatch procedure -- exited 127 and the documented
# workflow did not run at all. Every command the docs name is linked here.
# BIN_DIR is overridable so the suite can point it at a fixture.
PI_HARNESS_COMMANDS='pi-acct lane dispatch parked verdict heartbeat lanes pi-setup'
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
# rows this kit deletes WERE. `bd hooks install` chains a pre-commit hook,
# and the export refresh that keeps the committed record current lives
# INSIDE that tracked hook file (.beads/hooks/pre-commit, outside bd's own
# BEGIN/END markers), not appended here at install time. Appending it here
# used to target $ROOT/.git/hooks/pre-commit, which `bd init` never
# populates -- core.hooksPath points git at .beads/hooks/ instead (git
# stopped reading .git/hooks/ as of 4b16659) -- so that append silently
# never ran, and install.sh printed nothing to say so. This call now only
# installs/upgrades bd's own chained hooks; the refresh block survives
# every run because it sits outside bd's markers (verified: bd hooks
# install preserves non-bd content outside them).
#
# --beads is required, not cosmetic: core.hooksPath is LOCAL git config,
# never cloned. .beads/config.yaml and .beads/metadata.json ARE committed,
# so a fresh clone already has "an active beads workspace" but an UNSET
# core.hooksPath. Measured on a fresh clone of an already-`bd init`ed repo:
# `bd hooks install` with no flag defaults to .git/hooks/, leaves
# core.hooksPath unset, and the committed .beads/hooks/pre-commit (this
# fix's own refresh block) stays inactive -- the exact failure this fix
# exists to close, reproduced on every clone without --beads.
if [ -d "$ROOT/.beads" ] && [ -z "${PI_HARNESS_SKIP_BEADS_HOOKS:-}" ]; then
  ( cd "$ROOT" && bd --actor hub hooks install --beads >/dev/null 2>&1 ) || true
fi

# Package drift. This script is the step to re-run after `pi update` (the
# resume guard above needs it), so it is also where drift shows: a package pi
# installed at a version other than its pin, a changed settings.json entry, or
# tool_search turned on. A package pi has not installed yet shows here until
# pi's next start. Reported, never fatal: the fix is a manifest bump after a
# trial (policy/ADMISSION.md), not an install failure.
DRIFT_RC=0
DRIFT="$(bash "$ROOT/bin/pi-packages-check" "$AGENT" 2>&1)" || DRIFT_RC=$?
case "$DRIFT_RC" in
  0) echo "packages: the installed set matches policy/pi-packages.json" ;;
  1) echo "package drift (bin/pi-packages-check):"; printf '%s\n' "$DRIFT" | sed 's/^/  /' ;;
  *) echo "WARNING: bin/pi-packages-check could not run: $DRIFT" >&2 ;;
esac

if [ -L "$BIN_DIR/pi-acct" ]; then
  echo "install complete. next: pi-acct set <name>, then lane new <name> <account>"
else
  echo "install complete. next: $ROOT/bin/pi-acct set <name>"
fi
