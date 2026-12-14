#!/usr/bin/env bash
# Compares the pinned package set (policy/pi-packages.json) with one pi agent
# dir. It reads settings.json, mcp.json, npm/node_modules/*/package.json and
# the checked-out commit of each git package, and writes nothing. It prints one line per mismatch. bin/pi-packages-check
# is the command, and test/unit/pi-packages.test.sh holds the fixtures.
#
# Why the pins matter: a package that updates itself can change the system
# prompt or the declared tool set, and either one drops the prompt cache with
# no error. The transport (pi-claude-bridge, from the owner's fork) is pinned
# by commit, because the account switching in extensions/claude-acct.ts
# depends on two of its changes that upstream has not released.
#
# Why tool_search counts: each schema that tool_search loads changes the
# declared tool set, and so the tool hash. pi 1.8.0 turns it on in two ways
# (docs/cli.md "Tools", docs/mcp.md "Control tool exposure", and
# dist/extensions/mcp/index.js ensureDiscoveryActive):
#   1. settings.json "defaultTools" selects it ("tool_search" or "+tool_search").
#   2. mcp.json has an enabled server (enabled is not false) whose "exposure"
#      or any "toolExposure" value is "deferred". The MCP extension then
#      activates tool_search by itself. The default exposure "codemode" and
#      its alias "codemode-deferred" do not.
# A "--tools" flag or a project .pi/ file can also turn it on for one run or
# one project. This check reads the agent dir only, so it cannot see those.

pi_packages_check() { # <manifest> <agent dir> -> mismatch lines; 0 all match | 1 mismatch | 2 cannot read the manifest
  python3 - "$1" "$2" "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" <<'PY'
import json, os, subprocess, sys
manifest_path, agent = sys.argv[1], sys.argv[2]
sys.path.insert(0, sys.argv[3]); from pispec import source, split, install_dir
try:
    manifest = json.load(open(manifest_path))["packages"]
except Exception as e:
    print(f"pi-packages-check: cannot read {manifest_path} ({e})", file=sys.stderr)
    sys.exit(2)

def load(name):
    path = os.path.join(agent, name)
    if not os.path.exists(path): return {}
    try:
        data = json.load(open(path))
    except Exception as e:
        return f"{name} is not valid JSON ({e})"
    return data if isinstance(data, dict) else f"{name} is not a JSON object"

out = []
settings = load("settings.json")
if isinstance(settings, str):
    out.append(settings); settings = {}
configured = {}
packages = settings.get("packages") or []
if not isinstance(packages, list):
    out.append('settings.json "packages" is not a list'); packages = []
for e in packages:
    configured.setdefault(split(source(e))[0], e)

for want in manifest:
    name, pin = split(source(want))
    have = configured.get(name)
    if have is None:
        out.append(f"{name}: not in settings.json (manifest pins {source(want)})")
    elif have != want:
        out.append(f"{name}: settings.json has {json.dumps(have, sort_keys=True)}, manifest has {json.dumps(want, sort_keys=True)}")
    if pin is None: continue
    if source(want).startswith("git:"):
        # pi clones a git package to <agent>/git/<host>/<path> and checks out the pin.
        d = os.path.join(agent, install_dir(source(want)))
        r = subprocess.run(["git", "-C", d, "rev-parse", "HEAD"], capture_output=True, text=True)
        if not os.path.isdir(d) or r.returncode != 0:
            out.append(f"{name}: not installed (no git checkout at {d})")
        elif r.stdout.strip() != pin:
            out.append(f"{name}: installed {r.stdout.strip()}, manifest pins {pin}")
        continue
    pkg = os.path.join(agent, "npm", "node_modules", name, "package.json")
    if not os.path.exists(pkg):
        out.append(f"{name}: not installed (no {pkg})")
        continue
    try:
        installed = json.load(open(pkg)).get("version")
    except Exception as e:
        installed = f"unreadable ({e})"
    if installed != pin:
        out.append(f"{name}: installed {installed}, manifest pins {pin}")

# tool_search, way 1: defaultTools. Plain names form the selection (the
# default selection has no tool_search), then +name and -name apply in order.
tools = settings.get("defaultTools")
if isinstance(tools, list):
    plain = [t for t in tools if isinstance(t, str) and t[:1] not in "+-"]
    selected = set(plain)
    for t in tools:
        if isinstance(t, str) and t[:1] == "+": selected.add(t[1:])
        if isinstance(t, str) and t[:1] == "-": selected.discard(t[1:])
    if "tool_search" in selected:
        out.append(f"tool_search: on (settings.json defaultTools {json.dumps(tools)})")

# tool_search, way 2: a deferred MCP server or tool.
mcp = load("mcp.json")
if isinstance(mcp, str):
    out.append(mcp); mcp = {}
servers = mcp.get("mcpServers") or {}
for sname, cfg in (servers.items() if isinstance(servers, dict) else []):
    if not isinstance(cfg, dict) or cfg.get("enabled") is False: continue
    exposures = {cfg.get("exposure", "codemode")}
    te = cfg.get("toolExposure")
    if isinstance(te, dict): exposures.update(te.values())
    if "deferred" in exposures:
        out.append(f"tool_search: on (mcp.json server {sname} has deferred exposure)")

for line in out: print(line)
sys.exit(1 if out else 0)
PY
}
