#!/usr/bin/env bash
# bin/pi-packages-check against fixture agent dirs. Each fixture starts as an
# exact copy of what policy/pi-packages.json asks for, then one mutation makes
# one kind of mismatch. The real manifest is used on purpose: it has scoped
# names and extension filters, so the parser meets the real shapes.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"   # pins python3 before HOME moves

FIX="$(mktemp -d)"; trap 'pi_harness_rm_wrapdir; rm -rf "$FIX"' EXIT
export HOME="$FIX/home"; mkdir -p "$HOME"
CHECK="$ROOT/bin/pi-packages-check"
MANIFEST="$ROOT/policy/pi-packages.json"

# fresh <dir>: an agent dir that matches the manifest exactly.
fresh() {
  rm -rf "$1"; mkdir -p "$1"
  python3 - "$MANIFEST" "$1" <<'PY'
import json, os, subprocess, sys
manifest, agent = json.load(open(sys.argv[1]))["packages"], sys.argv[2]
json.dump({"packages": manifest, "defaultModel": "x"}, open(os.path.join(agent, "settings.json"), "w"), indent=2)
json.dump({"mcpServers": {"jcodemunch": {"command": "jcodemunch-mcp"}}}, open(os.path.join(agent, "mcp.json"), "w"))
for e in manifest:
    src = e["source"] if isinstance(e, dict) else e
    if src.startswith("git:"):
        # pi clones a git package and checks out the pin: a detached HEAD at it.
        path, _, sha = src[4:].partition("@")
        d = os.path.join(agent, "git", path)
        subprocess.run(["git", "init", "-q", d], check=True)
        open(os.path.join(d, ".git", "HEAD"), "w").write(sha + "\n")
        continue
    spec = src[4:]
    at = spec.find("@", 1)
    d = os.path.join(agent, "npm", "node_modules", spec[:at])
    os.makedirs(d)
    json.dump({"name": spec[:at], "version": spec[at + 1:]}, open(os.path.join(d, "package.json"), "w"))
PY
}
# edit <dir> <file> <python statement on d>: change one JSON file in place.
edit() {
  python3 - "$1/$2" "$3" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); exec(sys.argv[2]); json.dump(d, open(sys.argv[1], "w"))
PY
}
# run <dir>: the checker's output, then "rc=<exit>" on the last line.
run() { "$CHECK" "$1" 2>&1; echo "rc=$?"; }
# verdict <dir> <pattern>: "red+named" when the check exits 1 and its output
# carries the pattern, so a red for a different reason does not count.
verdict() {
  local out; out="$(run "$1")"
  case "$out" in *"rc=1") ;; *) echo "not red: $out"; return ;; esac
  printf '%s\n' "$out" | grep -qF -- "$2" && echo "red+named" || echo "red, other reason: $out"
}

A="$FIX/agent"

# Goes red when: the checker reports a mismatch on an agent dir that matches
# the manifest exactly, for example because it misparses a scoped name.
fresh "$A"
assert_eq "$(run "$A")" "rc=0" "a matching agent dir is green with no output"

# Goes red when: the checker writes to the agent dir it checks.
before="$(cd "$A" && find . -type f -exec shasum {} + | sort)"
run "$A" >/dev/null
assert_eq "$(cd "$A" && find . -type f -exec shasum {} + | sort)" "$before" "the checker writes nothing"

# Goes red when: a manifest package that settings.json lacks is not reported.
fresh "$A"; edit "$A" settings.json 'd["packages"] = [p for p in d["packages"] if p != "npm:pi-lens@4.5.3"]'
assert_eq "$(verdict "$A" "pi-lens: not in settings.json")" "red+named" "a package missing from settings.json is red"

# Goes red when: settings.json pins another version and that passes.
fresh "$A"; edit "$A" settings.json 'd["packages"] = [("npm:@cc-mem/pi@0.2.3" if p == "npm:@cc-mem/pi@0.2.2" else p) for p in d["packages"]]'
assert_eq "$(verdict "$A" "@cc-mem/pi: settings.json has")" "red+named" "a settings.json version other than the pin is red"

# Goes red when: an unpinned spec ("npm:pi-actors" with no version) passes.
fresh "$A"; edit "$A" settings.json 'd["packages"] = [("npm:pi-actors" if p == "npm:pi-actors@0.2.10" else p) for p in d["packages"]]'
assert_eq "$(verdict "$A" "pi-actors: settings.json has")" "red+named" "an unpinned settings.json spec is red"

# Goes red when: the extensions filter in settings.json differs and that passes.
fresh "$A"; edit "$A" settings.json '[p for p in d["packages"] if isinstance(p, dict) and p["source"].startswith("npm:pi-code@")][0]["extensions"].pop()'
assert_eq "$(verdict "$A" "pi-code: settings.json has")" "red+named" "a different extensions filter is red"

# Goes red when: a package with no package.json under npm/node_modules passes.
fresh "$A"; rm -rf "$A/npm/node_modules/@moguw/pi-advisor"
assert_eq "$(verdict "$A" "@moguw/pi-advisor: not installed")" "red+named" "a package that is not installed is red"

# Goes red when: the installed version differs from the pin and that passes.
# This is the self-update case: settings.json is right, the disk is not.
fresh "$A"; edit "$A" npm/node_modules/pi-lens/package.json 'd["version"] = "4.5.4"'
assert_eq "$(verdict "$A" "pi-lens: installed 4.5.4, manifest pins 4.5.3")" "red+named" \
  "an installed version other than the pin is red"

# Goes red when: a git package checked out at another commit passes. pi does
# not move an existing checkout when the pinned ref changes (measured on 1.9.1),
# so this is the drift a pin bump leaves behind.
BRIDGE="$A/git/github.com/voiji/pi-claude-bridge"
fresh "$A"; echo 64a0a1c446ee563e7a3700992629aadac2861b06 > "$BRIDGE/.git/HEAD"
assert_eq "$(verdict "$A" "pi-claude-bridge: installed 64a0a1c446ee563e7a3700992629aadac2861b06, manifest pins")" "red+named" \
  "a git package at a commit other than the pin is red"
# Goes red when: a git package that pi never cloned passes.
fresh "$A"; rm -rf "$BRIDGE"
assert_eq "$(verdict "$A" "pi-claude-bridge: not installed (no git checkout")" "red+named" \
  "a git package with no checkout is red"

# Goes red when: "+tool_search" in defaultTools is not seen.
fresh "$A"; edit "$A" settings.json 'd["defaultTools"] = ["+tool_search"]'
assert_eq "$(verdict "$A" "tool_search: on (settings.json")" "red+named" "defaultTools +tool_search is red"

# Goes red when: a plain "tool_search" name in defaultTools is not seen.
fresh "$A"; edit "$A" settings.json 'd["defaultTools"] = ["read", "bash", "tool_search"]'
assert_eq "$(verdict "$A" "tool_search: on (settings.json")" "red+named" "defaultTools naming tool_search is red"

# Goes red when: a later "-tool_search" does not cancel an earlier "+tool_search",
# or "+codemode" reads as tool_search. pi applies +name and -name in order.
fresh "$A"; edit "$A" settings.json 'd["defaultTools"] = ["+tool_search", "+codemode", "-tool_search"]'
assert_eq "$(run "$A")" "rc=0" "defaultTools that add then remove tool_search stay green"

# Goes red when: a server with "exposure": "deferred" in mcp.json is not seen.
fresh "$A"; edit "$A" mcp.json 'd["mcpServers"]["jcodemunch"]["exposure"] = "deferred"'
assert_eq "$(verdict "$A" "tool_search: on (mcp.json server jcodemunch")" "red+named" "a deferred MCP server is red"

# Goes red when: one deferred tool in toolExposure is not seen.
fresh "$A"; edit "$A" mcp.json 'd["mcpServers"]["jcodemunch"]["toolExposure"] = {"order": "deferred"}'
assert_eq "$(verdict "$A" "tool_search: on (mcp.json server jcodemunch")" "red+named" "a deferred MCP tool is red"

# Goes red when: a disabled server, or the alias "codemode-deferred", reads as
# tool_search. pi skips disabled servers and maps the alias to codemode.
fresh "$A"; edit "$A" mcp.json 'd["mcpServers"]["jcodemunch"]["exposure"] = "codemode-deferred"; d["mcpServers"]["off"] = {"command": "x", "exposure": "deferred", "enabled": False}'
assert_eq "$(run "$A")" "rc=0" "a disabled deferred server and codemode-deferred stay green"

# Goes red when: two mismatches print fewer than two lines.
fresh "$A"; rm -rf "$A/npm/node_modules/pi-goal-x"; edit "$A" mcp.json 'd["mcpServers"]["jcodemunch"]["exposure"] = "deferred"'
assert_eq "$(run "$A" | grep -c ': ')" "2" "each mismatch gets its own line"

# Goes red when: an unreadable settings.json reads as a match.
fresh "$A"; printf '{not json' > "$A/settings.json"
assert_eq "$(verdict "$A" "settings.json is not valid JSON")" "red+named" "invalid settings.json is red"

# Goes red when: a missing agent dir reads as a match instead of exit 2.
"$CHECK" "$FIX/none" >/dev/null 2>&1
assert_status 2 $? "a missing agent dir exits 2"

assert_summary
