#!/usr/bin/env bash
# bin/pi-setup against fixture agent dirs: add-only setup of the core set, the
# record, undo, and doctor. Never touches the real agent dir: every run sets
# PI_HARNESS_TEST_AGENT_DIR, and HOME points into the fixture.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"   # pins python3 before HOME moves

FIX="$(mktemp -d)"; trap 'pi_harness_rm_wrapdir; rm -rf "$FIX"' EXIT
export HOME="$FIX/home"; mkdir -p "$HOME"
unset PI_CODING_AGENT_DIR
SETUP="$ROOT/bin/pi-setup"
CORE="$ROOT/policy/pi-packages.core.json"

setup() { PI_HARNESS_TEST_AGENT_DIR="$1" bash "$SETUP" "${@:2}" 2>&1; }
# same <a.json> <b.json>: "same" when the two files hold equal JSON.
same() { python3 -c 'import json,sys; print("same" if json.load(open(sys.argv[1]))==json.load(open(sys.argv[2])) else "differ")' "$1" "$2"; }
# json_get <file> <expr>: the expressions are written in this file, never read from input.
json_get() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(json.dumps(eval(sys.argv[2], {"d": d})))' "$1" "$2"; }
core_count="$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["packages"]))' "$CORE")"

# --- a fresh agent dir: setup creates settings.json, undo removes it ---------
A="$FIX/fresh"; mkdir -p "$A"
OUT="$(setup "$A")"
assert_eq "$(json_get "$A/settings.json" 'len(d["packages"])')" "$core_count" \
  "fresh dir: every core package is added"
assert_eq "$(json_get "$A/settings.json" 'd["defaultProvider"] + "/" + d["defaultModel"]')" '"claude-bridge/claude-opus-5-5"' \
  "fresh dir: the startup model is set to the core set's bridge model"
assert_eq "$([ -f "$A/pi-harness-setup.json" ] && echo yes || echo no)" "yes" "fresh dir: a record is written"
# Goes red when: setup leaves the bridge's Claude Code child running the hooks that
# pi-code's hooks part also runs.
assert_eq "$(json_get "$A/claude-bridge.json" 'd')" '{"provider": {"disableAllHooks": true}}' \
  "fresh dir: claude-bridge.json turns the bridge child's hooks off"
OUT="$(setup "$A" undo)"
assert_eq "$([ -e "$A/settings.json" ] || [ -e "$A/pi-harness-setup.json" ] || [ -e "$A/claude-bridge.json" ] && echo left || echo gone)" "gone" \
  "fresh dir: undo removes the settings.json and claude-bridge.json setup created, and the record"

# --- a claude-bridge.json the user has: add the key, undo restores it ---------
# Goes red when: setup overwrites the user's bridge config or its own value, or undo
# removes a key the user had or leaves the one setup added.
CB="$FIX/bridge-config"; mkdir -p "$CB"
printf '{"provider": {"strictMcpConfig": false}, "askClaude": {"enabled": false}}\n' > "$CB/claude-bridge.json"
cp "$CB/claude-bridge.json" "$FIX/cb-before.json"
setup "$CB" >/dev/null
assert_eq "$(json_get "$CB/claude-bridge.json" 'd["provider"]')" '{"strictMcpConfig": false, "disableAllHooks": true}' \
  "bridge config: setup adds disableAllHooks next to the user's provider keys"
setup "$CB" undo >/dev/null
assert_eq "$(same "$CB/claude-bridge.json" "$FIX/cb-before.json")" "same" "bridge config: undo restores the user's file"
CB2="$FIX/bridge-config-own"; mkdir -p "$CB2"
printf '{"provider": {"disableAllHooks": false}}\n' > "$CB2/claude-bridge.json"
OUT="$(setup "$CB2")"
assert_eq "$(json_get "$CB2/claude-bridge.json" 'd["provider"]["disableAllHooks"]')" "false" "bridge config: the user's own value stays"
assert_eq "$(printf '%s' "$OUT" | grep -c 'kept your claude-bridge.json provider.disableAllHooks = false')" "1" \
  "bridge config: setup says it kept the user's value"

# --- an existing setup: only additions, undo restores it exactly ------------
# Goes red when: setup replaces or reorders a package the user has, overwrites
# their startup model, or undo leaves or removes anything else.
B="$FIX/existing"; mkdir -p "$B"
cat > "$B/settings.json" <<'JSON'
{
  "packages": [
    "npm:pi-lens@4.5.3",
    "npm:pi-code@1.9.0",
    "git:github.com/someone/their-ext"
  ],
  "defaultModel": "claude-sonnet-5-5",
  "theme": "dark"
}
JSON
cp "$B/settings.json" "$FIX/before.json"
OUT="$(setup "$B")"
assert_eq "$(json_get "$B/settings.json" 'd["packages"][:3]')" "$(json_get "$FIX/before.json" 'd["packages"]')" \
  "existing: the user's packages stay first, unchanged and in order"
assert_eq "$(json_get "$B/settings.json" '[p for p in d["packages"] if "pi-code" in (p if isinstance(p,str) else p["source"])]')" '["npm:pi-code@1.9.0"]' \
  "existing: the user's pi-code entry is kept, not replaced by the core filter"
assert_eq "$(printf '%s' "$OUT" | grep -c 'kept your npm:pi-code@1.9.0')" "1" "existing: setup says it kept the user's pi-code"
assert_eq "$(json_get "$B/settings.json" '"defaultProvider" in d')" "false" \
  "existing: with defaultModel set, setup writes neither half of the startup model"
assert_eq "$(json_get "$B/settings.json" 'd["theme"]')" '"dark"' "existing: other settings stay"

# A second run adds nothing and keeps the record.
cp "$B/pi-harness-setup.json" "$FIX/record1.json"
OUT="$(setup "$B")"
assert_eq "$(printf '%s' "$OUT" | grep -c '^nothing to add')" "1" "rerun: nothing to add"
assert_eq "$(same "$B/pi-harness-setup.json" "$FIX/record1.json")" "same" "rerun: the record is unchanged"

OUT="$(setup "$B" undo)"
assert_eq "$(same "$B/settings.json" "$FIX/before.json")" "same" "existing: undo restores settings.json to its JSON before setup"
assert_eq "$([ -e "$B/pi-harness-setup.json" ] && echo left || echo gone)" "gone" "existing: undo removes the record"

# --- a package the user already had in the same form is not recorded ---------
# Goes red when: undo removes something the user had before setup.
C="$FIX/had-bridge"; mkdir -p "$C"
printf '{"packages": ["npm:pi-claude-bridge@0.13.3"]}\n' > "$C/settings.json"
cp "$C/settings.json" "$FIX/before-c.json"
setup "$C" >/dev/null; setup "$C" undo >/dev/null
assert_eq "$(same "$C/settings.json" "$FIX/before-c.json")" "same" \
  "a package the user already had identically survives setup then undo"
# Goes red when: setup adds the fork next to the user's npm bridge, so two packages
# register the claude-bridge provider (pispec.SAME_PACKAGE makes them one package).
OUT="$(setup "$C")"
assert_eq "$(json_get "$C/settings.json" '[p for p in d["packages"] if "pi-claude-bridge" in str(p)]')" '["npm:pi-claude-bridge@0.13.3"]' \
  "a user on the npm bridge keeps it and gets no second bridge from the fork"
assert_eq "$(printf '%s' "$OUT" | grep -c 'npm:pi-claude-bridge')" "1" "the run names the bridge entry it left as the user's"
setup "$C" undo >/dev/null

# --- a user edit between setup and undo is left alone ------------------------
D="$FIX/edited"; mkdir -p "$D"
printf '{"packages": []}\n' > "$D/settings.json"
setup "$D" >/dev/null
python3 - "$D/settings.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d["packages"] = ["git:github.com/voiji/pi-claude-bridge@main" if isinstance(p, str) and p.startswith("git:github.com/voiji/pi-claude-bridge@") else p for p in d["packages"]]
d["defaultModel"] = "claude-haiku-5-5"
json.dump(d, open(sys.argv[1], "w"))
PY
OUT="$(setup "$D" undo)"
assert_eq "$(json_get "$D/settings.json" 'd["packages"]')" '["git:github.com/voiji/pi-claude-bridge@main"]' \
  "edited: undo leaves the bridge entry the user changed and removes the untouched pi-code entry"
assert_eq "$(json_get "$D/settings.json" '[d.get("defaultProvider"), d.get("defaultModel")]')" '[null, "claude-haiku-5-5"]' \
  "edited: undo removes the untouched defaultProvider and leaves the changed defaultModel"
assert_eq "$(printf '%s' "$OUT" | grep -c '^left ')" "2" "edited: undo names both items it left"

# --- bad input changes nothing ----------------------------------------------
E="$FIX/bad"; mkdir -p "$E"
printf '{"packages": [' > "$E/settings.json"; cp "$E/settings.json" "$FIX/bad-before"
OUT="$(setup "$E")"; rc=$?
assert_status 1 "$rc" "invalid settings.json: setup exits 1"
assert_eq "$(cmp -s "$E/settings.json" "$FIX/bad-before" && [ ! -e "$E/pi-harness-setup.json" ] && echo untouched || echo touched)" \
  "untouched" "invalid settings.json: the file stays byte-identical and no record is written"

F="$FIX/dry"; mkdir -p "$F"
OUT="$(setup "$F" --dry-run)"
assert_eq "$(ls -A "$F")" "" "dry run writes nothing"
assert_eq "$(printf '%s' "$OUT" | grep -c '^added package')" "$core_count" "dry run still lists what it would add"

# --- doctor ------------------------------------------------------------------
# A fixture agent dir with installed packages in npm/node_modules.
G="$FIX/doctor"; NM="$G/npm/node_modules"; mkdir -p "$NM/ext-a" "$NM/ext-b"
printf '{"name":"ext-a","version":"1.0.0"}\n' > "$NM/ext-a/package.json"
printf '{"name":"ext-b","version":"1.0.0"}\n' > "$NM/ext-b/package.json"
printf 'export default function (pi) { pi.registerTool({ name: "shared_tool" }); }\n' > "$NM/ext-a/index.ts"
printf 'export default function (pi) { pi.registerTool({ name: "other_tool" }); }\n' > "$NM/ext-b/index.ts"
cat > "$G/settings.json" <<'JSON'
{"packages": ["npm:ext-a@1.0.0", "npm:ext-b@1.0.0", "npm:pi-claude-bridge@0.13.3", "git:github.com/someone/their-ext"],
 "defaultProvider": "claude-bridge", "defaultModel": "claude-opus-5-5"}
JSON
OUT="$(setup "$G" doctor)"; rc=$?
assert_status 0 "$rc" "doctor: two packages with different tools and a transport exit 0"
assert_eq "$(printf '%s' "$OUT" | grep -c 'not scanned: their-ext (not installed yet')" "1" \
  "doctor: a git source pi has not cloned is reported as not scanned, not as clean"
assert_eq "$(printf '%s' "$OUT" | grep -c 'not scanned: pi-claude-bridge (not installed yet')" "1" \
  "doctor: a package pi has not installed is reported as not scanned"

# Goes red when: two of the user's packages register one tool and doctor stays quiet.
printf 'export default function (pi) { pi.registerTool({ name: "shared_tool" }); }\n' > "$NM/ext-b/index.ts"
OUT="$(setup "$G" doctor)"; rc=$?
assert_status 1 "$rc" "doctor: two packages that register one tool exit 1"
assert_eq "$(printf '%s' "$OUT" | grep -c 'conflict: ext-[ab] duplicate-tool:shared_tool')" "2" \
  "doctor: the conflict names both packages and the tool"

python3 - "$G/settings.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); d["packages"] = ["npm:ext-a@1.0.0"]; json.dump(d, open(sys.argv[1], "w"))
PY
OUT="$(setup "$G" doctor)"; rc=$?
assert_status 1 "$rc" "doctor: no Claude transport exits 1"
assert_eq "$(printf '%s' "$OUT" | grep -c 'problem: no Claude transport')" "1" "doctor: says the transport is missing"

# --- doctor: Claude Code hooks run in exactly one place ------------------------
# Goes red when: doctor stays quiet while hooks run twice (pi-code and the bridge
# child) or never (the child off, pi-code's hooks part not loaded).
HK="$FIX/hooks"; BS="$HK/npm/node_modules/pi-claude-bridge/src"; mkdir -p "$BS"
printf '{"name":"pi-claude-bridge","version":"0.13.3"}\n' > "$BS/../package.json"
printf 'export const x = { autoMemoryEnabled: false };\n' > "$BS/config.ts"
hk_settings() { printf '{"packages": ["npm:pi-claude-bridge@0.13.3", {"source": "npm:pi-code@1.10.2", "extensions": [%s]}], "defaultProvider": "claude-bridge", "defaultModel": "claude-opus-5-5"}\n' "$1" > "$HK/settings.json"; }
hk_settings '"extensions/hooks/index.ts"'
printf '{"provider": {"disableAllHooks": true}}\n' > "$HK/claude-bridge.json"
OUT="$(setup "$HK" doctor)"; rc=$?
assert_status 1 "$rc" "doctor hooks: a bridge that ignores disableAllHooks exits 1"
assert_eq "$(printf '%s' "$OUT" | grep -c 'does not read provider.disableAllHooks')" "1" "doctor hooks: says the bridge ignores the switch"
printf 'export const x = { disableAllHooks: true };\n' > "$BS/config.ts"
OUT="$(setup "$HK" doctor)"; rc=$?
assert_status 0 "$rc" "doctor hooks: pi-code's hooks part with the child's hooks off exits 0"
assert_eq "$(printf '%s' "$OUT" | grep -c '^  hooks: run by pi-code$')" "1" "doctor hooks: says pi-code runs them"
rm "$HK/claude-bridge.json"
OUT="$(setup "$HK" doctor)"; rc=$?
assert_status 1 "$rc" "doctor hooks: hooks part with the child's hooks on exits 1"
assert_eq "$(printf '%s' "$OUT" | grep -c 'both run your Claude Code hooks')" "1" "doctor hooks: says they run twice"
printf '{"provider": {"disableAllHooks": true}}\n' > "$HK/claude-bridge.json"; hk_settings '"extensions/skills.ts"'
OUT="$(setup "$HK" doctor)"; rc=$?
assert_status 1 "$rc" "doctor hooks: the child's hooks off with no hooks part exits 1"
assert_eq "$(printf '%s' "$OUT" | grep -c 'your hooks never run')" "1" "doctor hooks: says they never run"
# Goes red when: the owner set (hooks through the kit's extensions/cc-hooks.ts, not
# pi-code) reads as "hooks never run", or that runner with the child's hooks on passes.
mkdir -p "$HK/extensions"; touch "$HK/extensions/pi-harness-cc-hooks.ts"
OUT="$(setup "$HK" doctor)"; rc=$?
assert_status 0 "$rc" "doctor hooks: the kit's hook bridge with the child's hooks off exits 0"
assert_eq "$(printf '%s' "$OUT" | grep -c '^  hooks: run by extensions/cc-hooks.ts$')" "1" "doctor hooks: says the kit's bridge runs them"
rm "$HK/claude-bridge.json"
OUT="$(setup "$HK" doctor)"; rc=$?
assert_status 1 "$rc" "doctor hooks: the kit's hook bridge with the child's hooks on exits 1"
assert_eq "$(printf '%s' "$OUT" | grep -c 'extensions/cc-hooks.ts and the bridge both run')" "1" "doctor hooks: says they run twice"

OUT="$(setup "$FIX/nowhere" doctor)"; rc=$?
assert_status 2 "$rc" "doctor: a missing settings.json exits 2"

# --- goodies: names resolve to the owner's pins, one place for each pin ------
# Goes red when: a goodie names a package the owner set does not pin, the owner
# profile plus ownerOnly drifts from policy/pi-packages.json, or add writes an
# entry other than the pinned one (version or filter).
GOODIES="$ROOT/policy/goodies.json"; PINS="$ROOT/policy/pi-packages.json"
assert_eq "$(python3 - "$GOODIES" "$PINS" "$ROOT/lib" "$CORE" <<'PY2'
import json, sys
sys.path.insert(0, sys.argv[3]); from pispec import key
g, pins = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
core = {key(e) for e in json.load(open(sys.argv[4]))["packages"]}
pinned = {key(e) for e in pins["packages"]}
named = ["npm:" + p for spec in g["goodies"].values() for p in spec["packages"]]
profile = ["npm:" + p for n in g["profiles"]["owner"] for p in g["goodies"][n]["packages"]]
owner_only = {"npm:" + p for p in g["ownerOnly"]}
bad = [n for n in named if n not in pinned]
dups = sorted({n for n in named if named.count(n) > 1})
# The owner set is the owner profile, ownerOnly, and the core packages it shares (pi-code).
drift = sorted(pinned ^ (set(profile) | owner_only | (core & pinned)))
print("ok" if not (bad or dups or drift) else f"unpinned={bad} in-two-goodies={dups} profile-drift={drift}")
PY2
)" "ok" "goodies: every goodie package is pinned once; owner profile + ownerOnly + shared core packages = the owner set"

G="$FIX/goodies"; mkdir -p "$G"
OUT="$(setup "$G" add web status)"
assert_eq "$(json_get "$G/settings.json" 'd["packages"]')" "$(python3 -c 'import json,sys; p=json.load(open(sys.argv[1]))["packages"]; f=lambda n: [e for e in p if (e if isinstance(e,str) else e["source"]).split("@")[0]==n]; print(json.dumps(f("npm:pi-web-access")+f("npm:pi-extensions")))' "$PINS")" \
  "goodies: add writes the pinned entries, the pi-extensions filter included"
OUT="$(setup "$G" add nope)"; rc=$?
assert_status 1 "$rc" "goodies: an unknown name exits 1"
assert_eq "$(json_get "$G/settings.json" 'len(d["packages"])')" "2" "goodies: an unknown name writes nothing"
OUT="$(setup "$G" add owner)"
assert_eq "$(json_get "$G/settings.json" 'len(d["packages"])')" "$(python3 -c 'import json,sys; g=json.load(open(sys.argv[1])); print(sum(len(g["goodies"][n]["packages"]) for n in g["profiles"]["owner"]))' "$GOODIES")" \
  "goodies: the owner profile adds every goodie once, keeping the two already there"
OUT="$(setup "$G" list)"
assert_eq "$(printf '%s\n' "$OUT" | awk '$2=="added"' | wc -l | tr -d ' ')" "$(json_get "$GOODIES" 'len(d["profiles"]["owner"])')" "goodies: list marks every added goodie"
OUT="$(setup "$G" undo)"
assert_eq "$([ -e "$G/settings.json" ] && echo left || echo gone)" "gone" "goodies: undo removes all of them"

# --- kit goodies: the kit's own extensions, loaded from the kit checkout -------
# Goes red when: a kit part is written as anything but one local-package entry with
# a filter, two kit goodies make two entries (pi would key them as one), a part that
# install.sh already links is added again (loaded twice), or undo takes out more or
# less than setup added.
KITROOT="$(cd "$ROOT" && pwd -P)"
K="$FIX/kit"; mkdir -p "$K"
OUT="$(setup "$K" add guard)"
assert_eq "$(json_get "$K/settings.json" 'd["packages"]')" "[{\"source\": \"$KITROOT\", \"extensions\": [\"extensions/spawn-guard.ts\"]}]" \
  "kit goodies: add writes the kit checkout as a local package, filtered to the part"
OUT="$(setup "$K" add accounts guard)"
assert_eq "$(json_get "$K/settings.json" 'd["packages"]')" "[{\"source\": \"$KITROOT\", \"extensions\": [\"extensions/spawn-guard.ts\", \"extensions/claude-acct.ts\"]}]" \
  "kit goodies: a second kit goodie joins the same entry, a part already there is not repeated"
OUT="$(setup "$K" list)"
assert_eq "$(printf '%s\n' "$OUT" | awk '$1=="guard" || $1=="accounts" {print $1, $2}' | sort | tr '\n' ' ')" "accounts added guard added " "kit goodies: list marks both added"
python3 -c "import json,sys;p=sys.argv[1];d=json.load(open(p));d['packages'].append('npm:mine@1.0.0');json.dump(d,open(p,'w'))" "$K/settings.json"
OUT="$(setup "$K" undo)"
assert_eq "$(json_get "$K/settings.json" 'd["packages"]')" "[\"npm:mine@1.0.0\"]" "kit goodies: undo takes out the parts and the entry it made, and nothing else"
K2="$FIX/kit2"; mkdir -p "$K2/extensions"; ln -s "$ROOT/extensions/spawn-guard.ts" "$K2/extensions/pi-harness-spawn-guard.ts"
OUT="$(setup "$K2" add guard accounts)"
assert_eq "$(json_get "$K2/settings.json" 'd["packages"][0]["extensions"]')" "[\"extensions/claude-acct.ts\"]" \
  "kit goodies: a part install.sh already links is skipped"
assert_eq "$(printf '%s\n' "$OUT" | grep -c 'skipped extensions/spawn-guard.ts (guard): install.sh already loads it')" "1" "...and the run says why"
OUT="$(setup "$K2" doctor)"
assert_eq "$(printf '%s\n' "$OUT" | grep -c "not scanned: $KITROOT")" "0" "kit goodies: doctor scans the kit's local package entry"

assert_summary
