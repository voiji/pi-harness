#!/usr/bin/env bash
# The pi package admission gate (policy/ADMISSION.md). Scans the installed
# source of every package in policy/pi-packages.json for the rule's signals
# and fails on a hit that policy/pi-admission-exceptions.tsv does not name.
# A package that is not installed is skipped with a NOTE line, not failed.
# The fixture half proves the scan goes red, on a temp agent dir.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"   # pins python3 so it resolves regardless of cwd
. "$ROOT/lib/accounts.sh"   # pi_agent_dir
. "$ROOT/lib/admission.sh"

FIX="$(mktemp -d)"; trap 'pi_harness_rm_wrapdir; rm -rf "$FIX"' EXIT
MANIFEST="$ROOT/policy/pi-packages.json"
CORE="$ROOT/policy/pi-packages.core.json"
ALLOW="$ROOT/policy/pi-admission-exceptions.tsv"
TAB="	"

# --- the real packages -----------------------------------------------------
AGENT="$(pi_agent_dir)" || { echo "NOTE agent dir: $(pi_agent_dir_error)"; AGENT="$FIX/no-agent"; }
# Three sets share one allowlist: the owner's set, the core set a new user
# installs, and the two composed (core on top of the owner's goodies). A hit
# in any of them needs a row; a row is stale only when no set uses it.
admission_compose "$MANIFEST" "$CORE" > "$FIX/composed.json"
OUT="$(admission_scan "$MANIFEST" "$AGENT" "$ALLOW")"
OUT_CORE="$(admission_scan "$CORE" "$AGENT" "$ALLOW")"
OUT_COMPOSED="$(admission_scan "$FIX/composed.json" "$AGENT" "$ALLOW")"
ALL="$(printf '%s\n%s\n%s\n' "$OUT" "$OUT_CORE" "$OUT_COMPOSED")"
scanned="$(printf '%s\n' "$OUT" | grep -c '^SCANNED')"
absent="$(printf '%s\n' "$OUT" | grep -c '^ABSENT')"
echo "  scanned $scanned manifest packages under $AGENT/npm/node_modules, $absent absent"
printf '%s\n' "$ALL" | awk -F'\t' '$1=="ABSENT" {print "  NOTE skipped " $2 ": not installed at " $3}' | sort -u
printf '%s\n' "$ALL" | awk -F'\t' '$1=="SCANNED" && $3!=$4 {print "  NOTE " $2 ": installed " $3 ", manifest pins " $4 " (the scan read the installed copy)"}' | sort -u
printf '%s\n' "$ALL" | awk -F'\t' '$1=="UNRESOLVED" {print "  NOTE " $2 ": a " $3 " name the scan cannot read: " $4}' | sort -u

# Goes red when: an installed package of any of the three sets returns a
# systemPrompt, calls setActiveTools, adds a context or context_with_system
# handler, calls pi-ai complete, or registers a tool or command that another
# package of the same set also registers (signal 1, a duplicate-tool:<name> or
# duplicate-command:<name> hit), and policy/pi-admission-exceptions.tsv has no
# row for it.
violations="$(printf '%s\n' "$ALL" | awk -F'\t' '$1=="VIOLATION" {print "    " $2 " " $3 " at " $4}' | sort -u)"
assert_eq "$violations" "" "every signal hit in an installed package of the owner, core or composed set has an allowlist row"

# Goes red when: an allowlist row matches no hit in any of the three sets (the
# package fixed it, or left every manifest). A row with nothing to excuse must
# be removed, so the list cannot grow stale.
stale="$(printf '%s\n' "$ALL" | awk -F'\t' '$1=="STALE" {print $2 "\t" $3}' | sort | uniq -c | awk '$1==3 {print "    " $2 " " $3}')"
assert_eq "$stale" "" "every allowlist row still matches a hit in some set"

# Goes red when: composing drops a package or a filter entry of either set.
composed_check="$(python3 - "$MANIFEST" "$CORE" "$FIX/composed.json" "$ROOT/lib" <<'PY'
import json, sys
sys.path.insert(0, sys.argv[4]); from pispec import source, split
def table(f):
    out = {}
    for p in json.load(open(f))["packages"]:
        name = split(source(p))[0]
        out[name] = set(p.get("extensions", [])) if isinstance(p, dict) else None
    return out
o, c, m = table(sys.argv[1]), table(sys.argv[2]), table(sys.argv[3])
bad = [n for n in list(o) + list(c) if n not in m]
for n in m:
    want = set()
    for t in (o, c):
        if n in t and t[n] is not None: want |= t[n]
    if want and m[n] != want: bad.append(n)
print(" ".join(sorted(set(bad))))
PY
)"
assert_eq "$composed_check" "" "the composed set keeps every package and filter entry of both sets"

# --- the fixture: the gate goes red on a planted signal --------------------
FAGENT="$FIX/agent"; NM="$FAGENT/npm/node_modules"
mkdir -p "$NM/fake-planted/src" "$NM/fake-clean" "$NM/@scope/fake-dup" "$NM/fake-leaf/lib"
printf '{"name":"fake-planted","version":"1.0.0"}\n' > "$NM/fake-planted/package.json"
cat > "$NM/fake-planted/src/index.ts" <<'TS'
export default function (pi) {
  // setActiveTools(names) in a comment is prose, not a call.
  if (typeof pi.setActiveTools !== "function") return;
  pi.setActiveTools(["read"]);
  pi.registerTool({ name: "shared_tool", label: "x" });
}
TS
printf '{"name":"fake-clean","version":"1.0.0"}\n' > "$NM/fake-clean/package.json"
cat > "$NM/fake-clean/index.ts" <<'TS'
import { Type } from "@earendil-works/pi-ai";
export default function (pi) {
  const timer = { complete() { return 1; } };
  pi.registerCommand("clean-cmd", { handler() {} });
  pi.on("before_agent_start", () => undefined);
}
TS
printf '{"name":"@scope/fake-dup","version":"2.0.0"}\n' > "$NM/@scope/fake-dup/package.json"
cat > "$NM/@scope/fake-dup/index.js" <<'JS'
const TOOL = "shared_tool";
export default function (pi) {
  pi.registerTool({
    name: TOOL,
    label: "y",
  });
  pi.on("context", async (event) => ({ messages: event.messages }));
}
JS
# A filtered package: only lib/leaf.ts loads. It imports ./a.ts, then
# ./helper.ts, which holds the signal: a leaf with two imports must have both
# followed.
printf '{"name":"fake-leaf","version":"1.0.0"}\n' > "$NM/fake-leaf/package.json"
printf 'import { a } from "./a.ts";\nimport { h } from "./helper.ts";\nexport default function (pi) { a(); h(pi); }\n' > "$NM/fake-leaf/lib/leaf.ts"
printf 'export function a() { return 1; }\n' > "$NM/fake-leaf/lib/a.ts"
printf 'import { complete } from "@earendil-works/pi-ai/compat";\nexport function h(pi) { return complete(1, 2); }\n' > "$NM/fake-leaf/lib/helper.ts"
printf 'export default function (pi) { return { systemPrompt: "x" }; }\n' > "$NM/fake-leaf/unloaded.ts"

# The returned systemPrompt forms: key with a value, shorthand after a
# spread, and the arrow form. The `systemPrompt` read on line 1 is no hit.
mkdir -p "$NM/fake-prompt"
printf '{"name":"fake-prompt","version":"1.0.0"}\n' > "$NM/fake-prompt/package.json"
cat > "$NM/fake-prompt/index.ts" <<'TS'
export default function (pi) { const s = pi.systemPrompt;
  pi.on("before_agent_start", (e) => { return { systemPrompt: "x" }; });
  pi.on("before_agent_start", (e) => { const systemPrompt = "y"; return { ...e, systemPrompt }; });
  pi.on("before_agent_start", (e) => ({
    systemPrompt: e.systemPrompt + "z",
  }));
}
TS
# The systemPromptOptions write forms: an assignment, a delete, and a local
# bound to the sections object and written through. Lines 2 and 3 only read
# the options and are no hit.
mkdir -p "$NM/fake-spo"
printf '{"name":"fake-spo","version":"1.0.0"}\n' > "$NM/fake-spo/package.json"
cat > "$NM/fake-spo/index.ts" <<'TS'
export default function (pi) { pi.on("before_agent_start", (e) => {
  if (e.systemPromptOptions.customPrompt) return;
  const cwd = e.systemPromptOptions?.cwd ?? ".";
  e.systemPromptOptions.customPrompt = "x";
  delete e.systemPromptOptions.sections.old;
  const sections = e?.systemPromptOptions?.sections;
  sections.mine = "y";
}); }
TS
cat > "$FIX/manifest.json" <<'JSON'
{ "packages": [
  "npm:fake-planted@1.0.0",
  "npm:fake-clean@1.0.0",
  "npm:@scope/fake-dup@2.0.0",
  { "source": "npm:fake-leaf@1.0.0", "extensions": ["lib/leaf.ts"] },
  "npm:fake-prompt@1.0.0",
  "npm:fake-spo@1.0.0",
  "npm:fake-missing@9.9.9"
] }
JSON
: > "$FIX/empty.tsv"
F="$(admission_scan "$FIX/manifest.json" "$FAGENT" "$FIX/empty.tsv")"
viol() { printf '%s\n' "$1" | awk -F'\t' '$1=="VIOLATION" {print $2 " " $3 " " $4}' | sort | tr '\n' ';'; }

# Goes red when: the scan stops catching a planted setActiveTools call,
# catches the typeof probe or the comment as calls, or stops naming the
# package and signal (and file:line) of a hit.
assert_eq "$(printf '%s\n' "$F" | awk -F'\t' '$1=="VIOLATION" && $2=="fake-planted" && $3=="set-active-tools" {print $4}')" \
  "fake-planted/src/index.ts:4" "fixture: a planted setActiveTools call goes red, named by package, signal and line"
# Goes red when: the scan flags a clean package: a method named complete,
# a registerCommand, or a before_agent_start handler with no returned prompt.
assert_eq "$(printf '%s\n' "$F" | awk -F'\t' '$1=="VIOLATION" && $2=="fake-clean"')" "" \
  "fixture: a clean package raises nothing"
# Goes red when: signal 1 misses a tool name given by a same-package constant
# (TOOL = "shared_tool") or a multi-line registerTool, or the context handler
# signal misses a `pi.on("context", ...)`.
assert_eq "$(viol "$F" | tr ';' '\n' | grep -c 'duplicate-tool:shared_tool')" "2" \
  "fixture: two packages that register one tool name both go red"
assert_eq "$(viol "$F" | tr ';' '\n' | grep -c '^@scope/fake-dup context-handler')" "1" \
  "fixture: a context handler goes red"
# Goes red when: a filtered package is scanned beyond its loaded leaf files
# (unloaded.ts), or the scan stops following the leaf's relative import
# (helper.ts) and misses the pi-ai complete call there.
assert_eq "$(viol "$F" | tr ';' '\n' | grep '^fake-leaf' | cut -d' ' -f1-3)" \
  "fake-leaf pi-ai-complete fake-leaf/lib/helper.ts:2" \
  "fixture: a filtered package is scanned through its leaf files and their imports only"
# Goes red when: signal 2 misses a returned systemPrompt written as a key
# with a value, as a shorthand after a spread, or in an arrow function body.
assert_eq "$(printf '%s\n' "$F" | awk -F'\t' '$1=="VIOLATION" && $2=="fake-prompt" && $3=="system-prompt" {print $4}' | tr '\n' ' ')" \
  "fake-prompt/index.ts:2 fake-prompt/index.ts:3 fake-prompt/index.ts:4 " \
  "fixture: the returned systemPrompt forms go red (value, shorthand, arrow)"
# Goes red when: signal 6 misses an assignment to, a delete from, or a local
# bound to systemPromptOptions, or flags a plain read of it.
assert_eq "$(printf '%s\n' "$F" | awk -F'\t' '$1=="VIOLATION" && $2=="fake-spo" && $3=="system-prompt-options" {print $4}' | tr '\n' ' ')" \
  "fake-spo/index.ts:4 fake-spo/index.ts:5 fake-spo/index.ts:6 " \
  "fixture: the systemPromptOptions write forms go red, a read does not"
# Goes red when: a missing package fails the run or vanishes from the output
# instead of showing as ABSENT.
assert_eq "$(printf '%s\n' "$F" | awk -F'\t' '$1=="ABSENT" {print $2}')" "fake-missing" \
  "fixture: a package that is not installed is reported absent, not failed"

# The same plants with allowlist rows go green, and a row for a package
# with no such hit shows as stale.
{
  printf 'fake-planted\tset-active-tools\ttest\n'
  printf 'fake-planted\tduplicate-tool:shared_tool\ttest\n'
  printf '@scope/fake-dup\tduplicate-tool:shared_tool\ttest\n'
  printf '@scope/fake-dup\tcontext-handler\ttest\n'
  printf 'fake-leaf\tpi-ai-complete\ttest\n'
  printf 'fake-prompt\tsystem-prompt\ttest\n'
  printf 'fake-spo\tsystem-prompt-options\ttest\n'
  printf 'fake-clean\tset-active-tools\tno such hit\n'
} > "$FIX/allow.tsv"
G="$(admission_scan "$FIX/manifest.json" "$FAGENT" "$FIX/allow.tsv")"
# Goes red when: an allowlist row stops excusing its (package, signal) hit.
assert_eq "$(viol "$G")" "" "fixture: the same plants with allowlist rows go green"
# Goes red when: a row that matches no hit is not reported stale.
assert_eq "$(printf '%s\n' "$G" | awk -F'\t' '$1=="STALE" {print $2 " " $3}')" "fake-clean set-active-tools" \
  "fixture: an allowlist row with no hit is reported stale"

# --- a git package: pi clones it to <agent>/git/<host>/<path> ----------------
# Goes red when: the scan skips git sources (the core set's transport is one), looks
# for them under npm/node_modules, or reports a checkout at the pin as drift.
# Its checkout also holds files pi never loads (dev/), so the scan starts from the
# extensions package.json declares and follows "./x.js" to x.ts.
GD="$FAGENT/git/github.com/someone/fake-git"; mkdir -p "$GD/src" "$GD/dev"
printf '{"name":"fake-git","version":"1.0.0","pi":{"extensions":["./src/index.ts"]}}\n' > "$GD/package.json"
printf 'import { go } from "./x.js";\nexport default function (pi) { go(pi); }\n' > "$GD/src/index.ts"
printf 'export function go(pi) { pi.setActiveTools([]); }\n' > "$GD/src/x.ts"
printf 'export default function (pi) { pi.on("context", () => {}); }\n' > "$GD/dev/probe.ts"
git -C "$GD" init -q && git -C "$GD" add -A &&
  git -C "$GD" -c user.name=t -c user.email=t@example.invalid commit -qm fixture
GSHA="$(git -C "$GD" rev-parse HEAD)"
printf '{"packages": ["git:github.com/someone/fake-git@%s"]}\n' "${GSHA:0:12}" > "$FIX/git.json"
GOUT="$(admission_scan "$FIX/git.json" "$FAGENT" "$FIX/empty.tsv")"
assert_eq "$(printf '%s\n' "$GOUT" | awk -F'\t' '$1=="SCANNED" {print $2 " " ($3==$4 ? "at-pin" : $3 " vs " $4)}')" "fake-git at-pin" \
  "fixture: a git package checked out at its pinned commit is scanned, with no drift"
assert_eq "$(viol "$GOUT")" "fake-git set-active-tools fake-git/src/x.ts:1;" \
  "fixture: a git package is scanned from its declared extensions and their .js imports, not its dev files"

# --- a local package: pi loads it in place (the kit's own goodies) ------------
# Goes red when: the scan skips a local path source, looks for it under the agent
# dir, or scans files its package.json does not declare.
LD="$FIX/fake-local"; mkdir -p "$LD/extensions"
printf '{"name":"fake-local","pi":{"extensions":["./extensions/a.ts"]}}\n' > "$LD/package.json"
printf 'export default function (pi) { pi.setActiveTools([]); }\n' > "$LD/extensions/a.ts"
printf 'export default function (pi) { pi.on("context", () => {}); }\n' > "$LD/extensions/undeclared.ts"
printf '{"packages": ["%s"]}\n' "$LD" > "$FIX/local.json"
LOUT="$(admission_scan "$FIX/local.json" "$FAGENT" "$FIX/empty.tsv")"
assert_eq "$(printf '%s\n' "$LOUT" | awk -F'\t' '$1=="SCANNED" {print $2, $3}')" "fake-local local" "fixture: a local package is scanned where it is"
assert_eq "$(viol "$LOUT")" "fake-local set-active-tools fake-local/extensions/a.ts:1;" \
  "fixture: a local package is scanned from its declared extensions only"
# The kit's own goodies pass the rule as they are.
printf '{"packages": [{"source": "%s", "extensions": ["extensions/spawn-guard.ts", "extensions/claude-acct.ts"]}]}\n' "$ROOT" > "$FIX/kit.json"
KOUT="$(admission_scan "$FIX/kit.json" "$FAGENT" "$ROOT/policy/pi-admission-exceptions.tsv")"
assert_eq "$(printf '%s\n' "$KOUT" | awk -F'\t' '$1=="SCANNED" {print $2}')$(printf '%s\n' "$KOUT" | grep -c '^VIOLATION\|^HIT')" "pi-harness-kit0" \
  "the kit's goodie extensions are scanned and hit no signal"

assert_summary
