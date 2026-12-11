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
OUT="$(setup "$A" undo)"
assert_eq "$([ -e "$A/settings.json" ] || [ -e "$A/pi-harness-setup.json" ] && echo left || echo gone)" "gone" \
  "fresh dir: undo removes the settings.json setup created, and the record"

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

# --- a user edit between setup and undo is left alone ------------------------
D="$FIX/edited"; mkdir -p "$D"
printf '{"packages": []}\n' > "$D/settings.json"
setup "$D" >/dev/null
python3 - "$D/settings.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d["packages"] = ["npm:pi-claude-bridge@0.14.0" if p == "npm:pi-claude-bridge@0.13.3" else p for p in d["packages"]]
d["defaultModel"] = "claude-haiku-5-5"
json.dump(d, open(sys.argv[1], "w"))
PY
OUT="$(setup "$D" undo)"
assert_eq "$(json_get "$D/settings.json" 'd["packages"]')" '["npm:pi-claude-bridge@0.14.0"]' \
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
assert_eq "$(printf '%s' "$OUT" | grep -c 'not scanned: git:github.com/someone/their-ext')" "1" \
  "doctor: a git source is reported as not scanned, not as clean"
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

OUT="$(setup "$FIX/nowhere" doctor)"; rc=$?
assert_status 2 "$rc" "doctor: a missing settings.json exits 2"

assert_summary
